// Metal 변형 렌더러: 원본 CVPixelBuffer + 연산 목록 (+ 피부 계획) → 출력 CVPixelBuffer (BGRA, IOSurface).
// 피부 단계가 있으면 같은 명령 버퍼에서 1/4 해상도 준비 5단계를 먼저 돌리고, 변형 커널이 적용까지 한다.
// 출력 버퍼는 IOSurface 기반이라 Phase 1 에서 그대로 카메라 확장으로 넘길 수 있다.
// 한 처리 큐에서만 호출한다.

import CoreVideo
import Foundation
import Metal

public struct GPUTiming: Sendable {
    /// GPU 에서 커널이 실제로 돈 시간 (ms).
    public var gpuMs: Double
    /// 인코딩 시작 ~ 완료 대기 끝 (ms). CPU 쪽 오버헤드 포함.
    public var wallMs: Double
}

public enum WarpRendererError: Error, CustomStringConvertible {
    case noMetalDevice
    case shaderCompile(String)
    case textureCache(CVReturn)
    case pixelBufferPool(CVReturn)
    case unsupportedPixelFormat(OSType)
    case commandBuffer(String)

    public var description: String {
        switch self {
        case .noMetalDevice: "Metal 장치를 찾지 못했습니다"
        case .shaderCompile(let message): "셰이더 컴파일 실패: \(message)"
        case .textureCache(let code): "텍스처 캐시 오류 (\(code))"
        case .pixelBufferPool(let code): "출력 버퍼 풀 오류 (\(code))"
        case .unsupportedPixelFormat(let format): "지원하지 않는 픽셀 형식 (\(format)) — BGRA 만 지원"
        case .commandBuffer(let message): "GPU 명령 실패: \(message)"
        }
    }
}

/// 셰이더의 WarpOp 와 같은 배치 (float4 × 2 = 32바이트).
struct GPUWarpOp {
    var a: SIMD4<Float>
    var b: SIMD4<Float>
}

/// 셰이더의 WarpUniforms 와 같은 배치 (56바이트).
struct GPUWarpUniforms {
    var size: SIMD2<Float>
    var boundsMin: SIMD2<Float>
    var boundsMax: SIMD2<Float>
    var sequentialCount: UInt32
    var moveCount: UInt32
    var skinEnabled: UInt32 = 0
    var smoothAmount: Float = 0
    var brightness: Float = 0
    var tone: Float = 0
    var redness: Float = 0
}

/// 셰이더의 FeatureUniforms 와 같은 배치 (80바이트).
struct GPUFeatureUniforms {
    var lipMin = SIMD2<Float>(1, 1), lipMax = SIMD2<Float>(0, 0)
    var eyeMin = SIMD2<Float>(1, 1), eyeMax = SIMD2<Float>(0, 0)
    var lipFeather: Float = 1, eyeFeather: Float = 1
    var lipAmount: Float = 0, eyeAmount: Float = 0
    var lips = SIMD4<UInt32>.zero
    var eyes = SIMD4<UInt32>.zero
}

/// 셰이더의 SkinUniforms 와 같은 배치 (176바이트).
struct GPUSkinUniforms {
    var size: SIMD2<Float>
    var lowSize: SIMD2<Float>
    var boundsMin: SIMD2<Float>
    var boundsMax: SIMD2<Float>
    var feather: Float
    var holeMargin: Float
    var browHalfWidth: Float
    var epsilon: Float
    var radius: Int32
    var pad0: UInt32 = 0, pad1: UInt32 = 0, pad2: UInt32 = 0
    var regionA: SIMD4<UInt32>
    var regionB: SIMD4<UInt32>
    var regionC: SIMD4<UInt32>
    var regionD: SIMD4<UInt32>
    var gateA: SIMD4<Float>
    var gateB: SIMD4<Float>
    var refChroma: SIMD2<Float>
    var pad3 = SIMD2<Float>.zero
}

public final class WarpRenderer {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let skinPrepare: MTLComputePipelineState
    private let skinBoxH: MTLComputePipelineState
    private let skinBoxVCoef: MTLComputePipelineState
    private let skinBoxV: MTLComputePipelineState
    /// 1/4 해상도 작업 텍스처 T0 T1 U0 U1 (rgba16Float). 크기가 바뀌면 다시 만든다.
    private var lowTextures: [MTLTexture] = []
    /// 피부 단계가 없을 때 계수 자리에 묶는 1×1 텍스처.
    private let dummyTexture: MTLTexture
    private var textureCache: CVMetalTextureCache
    private var pool: CVPixelBufferPool?
    private var poolSize: (Int, Int) = (0, 0)

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw WarpRendererError.noMetalDevice }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: WarpShaderSource.source, options: nil)
            func make(_ name: String) throws -> MTLComputePipelineState {
                guard let function = library.makeFunction(name: name) else {
                    throw WarpRendererError.shaderCompile("함수 \(name) 없음")
                }
                return try device.makeComputePipelineState(function: function)
            }
            pipeline = try make(WarpShaderSource.kernelName)
            skinPrepare = try make(SkinShaderSource.prepareKernel)
            skinBoxH = try make(SkinShaderSource.boxHKernel)
            skinBoxVCoef = try make(SkinShaderSource.boxVCoefKernel)
            skinBoxV = try make(SkinShaderSource.boxVKernel)
        } catch let error as WarpRendererError {
            throw error
        } catch {
            throw WarpRendererError.shaderCompile(String(describing: error))
        }
        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else { throw WarpRendererError.textureCache(status) }
        textureCache = cache

        let dummyDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        dummyDescriptor.usage = .shaderRead
        guard let dummy = device.makeTexture(descriptor: dummyDescriptor) else {
            throw WarpRendererError.commandBuffer("텍스처 생성 실패")
        }
        dummyTexture = dummy
    }

    /// 입력과 같은 크기의 출력 버퍼를 풀에서 꺼내 변형 결과를 쓴다. GPU 완료까지 기다린다.
    /// - Parameter skin: nil 이면 피부 단계 없이 변형만 한다 (출력은 변형만 한 것과 픽셀 단위로 같다).
    /// - Parameter features: nil 이면 입술·눈 색을 건드리지 않는다.
    public func render(_ source: CVPixelBuffer, ops: [WarpOp], skin: SkinPlan? = nil,
                       features: FeatureColorPlan? = nil) throws -> (output: CVPixelBuffer, timing: GPUTiming) {
        let start = DispatchTime.now().uptimeNanoseconds
        guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else {
            throw WarpRendererError.unsupportedPixelFormat(CVPixelBufferGetPixelFormatType(source))
        }
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let output = try makeOutputBuffer(width: width, height: height)

        // CVMetalTexture 는 GPU 완료까지 살아 있어야 한다 (아래 waitUntilCompleted 까지 지역 변수로 유지)
        let sourceTexture = try texture(for: source, usage: .shaderRead)
        let outputTexture = try texture(for: output, usage: [.shaderRead, .shaderWrite])
        guard
            let srcTex = CVMetalTextureGetTexture(sourceTexture),
            let dstTex = CVMetalTextureGetTexture(outputTexture),
            let commandBuffer = queue.makeCommandBuffer(),
            let encoder = commandBuffer.makeComputeCommandEncoder()
        else { throw WarpRendererError.commandBuffer("인코더 생성 실패") }

        let field = WarpField(ops: ops) // 같은 분류·순서를 셰이더에 그대로 넘긴다
        let sequential = field.sequential
        let moves = field.moves
        var gpuOps = (sequential + moves).map {
            GPUWarpOp(a: SIMD4($0.center.x, $0.center.y, $0.radius, Float($0.kind.rawValue)),
                      b: SIMD4($0.vector.x, $0.vector.y, $0.stretch.x, $0.stretch.y))
        }
        if gpuOps.isEmpty { gpuOps = [GPUWarpOp(a: .zero, b: .zero)] } // 빈 버퍼는 바인딩할 수 없다
        let bounds = WarpField.bounds(of: ops)
        var uniforms = GPUWarpUniforms(
            size: SIMD2(Float(width), Float(height)),
            boundsMin: bounds?.min ?? SIMD2(1, 1),
            boundsMax: bounds?.max ?? SIMD2(0, 0), // min > max 면 모든 픽셀이 항등
            sequentialCount: UInt32(sequential.count),
            moveCount: UInt32(moves.count))

        var coefA = dummyTexture, coefB = dummyTexture
        if let skin, !skin.face.isEmpty {
            let (a, b) = try encodeSkin(skin, source: srcTex, width: width, height: height, encoder: encoder)
            coefA = a
            coefB = b
            uniforms.skinEnabled = 1
            uniforms.smoothAmount = skin.smoothAmount
            uniforms.brightness = skin.brightness
            uniforms.tone = skin.tone
            uniforms.redness = skin.redness
        }

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(srcTex, index: 0)
        encoder.setTexture(dstTex, index: 1)
        encoder.setTexture(coefA, index: 2)
        encoder.setTexture(coefB, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUWarpUniforms>.stride, index: 0)
        gpuOps.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        var (featureUniforms, featurePoints) = Self.featureData(features)
        encoder.setBytes(&featureUniforms, length: MemoryLayout<GPUFeatureUniforms>.stride, index: 2)
        featurePoints.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 3) }
        let threadsPerGroup = MTLSize(width: 16, height: 16, depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error { throw WarpRendererError.commandBuffer(String(describing: error)) }
        withExtendedLifetime((sourceTexture, outputTexture)) {}

        let end = DispatchTime.now().uptimeNanoseconds
        let gpuMs = max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
        return (output, GPUTiming(gpuMs: gpuMs, wallMs: Double(end - start) / 1e6))
    }

    /// 부위 색 계획 → 셰이더 구조체와 점 배열. 계획이 없으면 양이 0 인 구조체 (아무것도 안 바뀐다).
    static func featureData(_ plan: FeatureColorPlan?) -> (GPUFeatureUniforms, [Vec2]) {
        var uniforms = GPUFeatureUniforms()
        var points: [Vec2] = []
        guard let plan else { return (uniforms, [.zero]) } // 빈 버퍼는 바인딩할 수 없다
        func append(_ shape: [Vec2]) -> SIMD2<UInt32> {
            let range = SIMD2(UInt32(points.count), UInt32(shape.count))
            points += shape
            return range
        }
        let outer = append(plan.outerLips), inner = append(plan.innerLips)
        let left = append(plan.leftEye), right = append(plan.rightEye)
        uniforms.lips = SIMD4(outer.x, outer.y, inner.x, inner.y)
        uniforms.eyes = SIMD4(left.x, left.y, right.x, right.y)
        uniforms.lipMin = plan.lipBounds.min; uniforms.lipMax = plan.lipBounds.max
        uniforms.eyeMin = plan.eyeBounds.min; uniforms.eyeMax = plan.eyeBounds.max
        uniforms.lipFeather = max(plan.lipFeather, 1e-3); uniforms.eyeFeather = max(plan.eyeFeather, 1e-3)
        uniforms.lipAmount = plan.lipAmount; uniforms.eyeAmount = plan.eyeAmount
        if points.isEmpty { points = [.zero] }
        return (uniforms, points)
    }

    /// 1/4 해상도 준비 5단계를 인코딩하고 (평균 a + 마스크, 평균 b) 텍스처를 돌려준다.
    private func encodeSkin(_ skin: SkinPlan, source: MTLTexture, width: Int, height: Int,
                            encoder: MTLComputeCommandEncoder) throws -> (MTLTexture, MTLTexture) {
        let factor = SkinPlan.downsample
        let lowWidth = (width + factor - 1) / factor, lowHeight = (height + factor - 1) / factor
        if lowTextures.first.map({ $0.width != lowWidth || $0.height != lowHeight }) ?? true {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: lowWidth, height: lowHeight, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            lowTextures = try (0..<4).map { _ in
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw WarpRendererError.commandBuffer("작업 텍스처 생성 실패")
                }
                return texture
            }
        }
        let t0 = lowTextures[0], t1 = lowTextures[1], u0 = lowTextures[2], u1 = lowTextures[3]

        // 도형 점을 한 배열에 이어 붙이고 (시작, 개수) 로 구간을 넘긴다
        var points: [Vec2] = []
        func append(_ shape: [Vec2]) -> SIMD2<UInt32> {
            let range = SIMD2(UInt32(points.count), UInt32(shape.count))
            points += shape
            return range
        }
        let face = append(skin.face)
        let holes = (0..<SkinPlan.maxHoles).map { i in i < skin.holes.count ? append(skin.holes[i]) : .zero }
        let brows = (0..<SkinPlan.maxBrows).map { i in i < skin.brows.count ? append(skin.brows[i]) : .zero }
        // 기준색이 없으면 확장 구역을 넘기지 않는다 (셰이더는 기준 밝기 0 으로 끈다)
        let extended = skin.reference == nil ? SIMD2<UInt32>.zero : append(skin.extendedFace)
        let neck = skin.reference == nil ? SIMD2<UInt32>.zero : append(skin.neck)
        let gate = skin.gate
        var uniforms = GPUSkinUniforms(
            size: SIMD2(Float(width), Float(height)),
            lowSize: SIMD2(Float(lowWidth), Float(lowHeight)),
            boundsMin: skin.bounds.min, boundsMax: skin.bounds.max,
            feather: skin.feather, holeMargin: skin.holeMargin, browHalfWidth: skin.browHalfWidth,
            epsilon: skin.epsilon, radius: Int32(skin.lowResRadius),
            regionA: SIMD4(face.x, face.y, holes[0].x, holes[0].y),
            regionB: SIMD4(holes[1].x, holes[1].y, holes[2].x, holes[2].y),
            regionC: SIMD4(brows[0].x, brows[0].y, brows[1].x, brows[1].y),
            regionD: SIMD4(extended.x, extended.y, neck.x, neck.y),
            gateA: SIMD4(gate.chromaLow, gate.chromaHigh, gate.darkLow, gate.darkHigh),
            gateB: SIMD4(gate.brightLow, gate.brightHigh, skin.extendedFeather, skin.reference?.luma ?? 0),
            refChroma: skin.reference?.chroma ?? .zero)

        let grid = MTLSize(width: lowWidth, height: lowHeight, depth: 1)
        let group = MTLSize(width: 16, height: 16, depth: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUSkinUniforms>.stride, index: 0)

        encoder.setComputePipelineState(skinPrepare)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(t0, index: 1)
        encoder.setTexture(t1, index: 2)
        points.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.dispatchThreads(grid, threadsPerThreadgroup: group)

        for (state, input, output) in [(skinBoxH, (t0, t1), (u0, u1)), (skinBoxVCoef, (u0, u1), (t0, t1)),
                                       (skinBoxH, (t0, t1), (u0, u1)), (skinBoxV, (u0, u1), (t0, t1))] {
            encoder.setComputePipelineState(state)
            encoder.setTexture(input.0, index: 0)
            encoder.setTexture(input.1, index: 1)
            encoder.setTexture(output.0, index: 2)
            encoder.setTexture(output.1, index: 3)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
        }
        return (t0, t1)
    }

    private func makeOutputBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        if pool == nil || poolSize != (width, height) {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var newPool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
            guard status == kCVReturnSuccess, let newPool else { throw WarpRendererError.pixelBufferPool(status) }
            pool = newPool
            poolSize = (width, height)
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw WarpRendererError.pixelBufferPool(status) }
        return buffer
    }

    private func texture(for buffer: CVPixelBuffer, usage: MTLTextureUsage) throws -> CVMetalTexture {
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, buffer, attributes, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        guard status == kCVReturnSuccess, let texture else { throw WarpRendererError.textureCache(status) }
        return texture
    }
}

// MARK: - 테스트·측정용 버퍼 도우미

public enum PixelBufferFactory {
    /// IOSurface·Metal 호환 BGRA 버퍼를 만들고 픽셀마다 `fill(x, y)` 로 채운다 (B, G, R, A).
    public static func make(width: Int, height: Int,
                            fill: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CVPixelBuffer? {
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let (b, g, r, a) = fill(x, y)
                row[x * 4] = b; row[x * 4 + 1] = g; row[x * 4 + 2] = r; row[x * 4 + 3] = a
            }
        }
        return buffer
    }

    /// 픽셀 읽기 (B, G, R, A). 테스트용.
    public static func pixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> SIMD4<UInt8> {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!
        let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
        return SIMD4(row[x * 4], row[x * 4 + 1], row[x * 4 + 2], row[x * 4 + 3])
    }
}
