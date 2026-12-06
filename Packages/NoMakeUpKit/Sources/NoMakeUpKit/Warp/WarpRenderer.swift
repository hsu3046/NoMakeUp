// Metal 변형 렌더러: 원본 CVPixelBuffer + 연산 목록 → 출력 CVPixelBuffer (BGRA, IOSurface).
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

/// 셰이더의 WarpUniforms 와 같은 배치 (32바이트).
struct GPUWarpUniforms {
    var size: SIMD2<Float>
    var boundsMin: SIMD2<Float>
    var boundsMax: SIMD2<Float>
    var scaleCount: UInt32
    var moveCount: UInt32
}

public final class WarpRenderer {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache
    private var pool: CVPixelBufferPool?
    private var poolSize: (Int, Int) = (0, 0)

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw WarpRendererError.noMetalDevice }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: WarpShaderSource.source, options: nil)
            guard let function = library.makeFunction(name: WarpShaderSource.kernelName) else {
                throw WarpRendererError.shaderCompile("함수 \(WarpShaderSource.kernelName) 없음")
            }
            pipeline = try device.makeComputePipelineState(function: function)
        } catch let error as WarpRendererError {
            throw error
        } catch {
            throw WarpRendererError.shaderCompile(String(describing: error))
        }
        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else { throw WarpRendererError.textureCache(status) }
        textureCache = cache
    }

    /// 입력과 같은 크기의 출력 버퍼를 풀에서 꺼내 변형 결과를 쓴다. GPU 완료까지 기다린다.
    public func render(_ source: CVPixelBuffer, ops: [WarpOp]) throws -> (output: CVPixelBuffer, timing: GPUTiming) {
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

        let scales = ops.filter { $0.kind == .scale }
        let moves = ops.filter { $0.kind == .move }
        var gpuOps = (scales + moves).map {
            GPUWarpOp(a: SIMD4($0.center.x, $0.center.y, $0.radius, Float($0.kind.rawValue)),
                      b: SIMD4($0.vector.x, $0.vector.y, 0, 0))
        }
        if gpuOps.isEmpty { gpuOps = [GPUWarpOp(a: .zero, b: .zero)] } // 빈 버퍼는 바인딩할 수 없다
        let bounds = WarpField.bounds(of: ops)
        var uniforms = GPUWarpUniforms(
            size: SIMD2(Float(width), Float(height)),
            boundsMin: bounds?.min ?? SIMD2(1, 1),
            boundsMax: bounds?.max ?? SIMD2(0, 0), // min > max 면 모든 픽셀이 항등
            scaleCount: UInt32(scales.count),
            moveCount: UInt32(moves.count))

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(srcTex, index: 0)
        encoder.setTexture(dstTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUWarpUniforms>.stride, index: 0)
        gpuOps.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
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
