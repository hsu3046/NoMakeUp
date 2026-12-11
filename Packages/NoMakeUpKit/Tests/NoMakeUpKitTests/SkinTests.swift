import CoreVideo
import Foundation
import simd
import Testing
@testable import NoMakeUpKit

// 1280×720, 눈 사이 200px. 볼·이마는 마스크 안쪽 깊숙이 (feather·박스 번짐보다 멀다)
private let eyeMid = Vec2(640, 300)
private let iod: Float = 200
private let rig = RigBuilder.build(from: SyntheticFace.landmarks(eyeMid: eyeMid, iod: iod))!
private let cheek = eyeMid + Vec2(-0.5, 0.5) * iod
private let forehead = eyeMid + Vec2(0, -0.5) * iod

/// 피부색 + 결정적 잡음 (±amplitude). 잡음은 좌표 해시라 매번 같다.
private func skinImage(noise amplitude: Int) throws -> CVPixelBuffer {
    try #require(PixelBufferFactory.make(width: 1280, height: 720) { x, y in
        var h = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663)
        h = (h ^ (h >> 13)) &* 0x5bd1_e995
        let n = amplitude == 0 ? 0 : Int(h % UInt32(2 * amplitude + 1)) - amplitude
        return (UInt8(140 + n), UInt8(160 + n), UInt8(200 + n), 255)
    })
}

private func rgb(_ p: SIMD4<UInt8>) -> SIMD3<Float> { SIMD3(Float(p.z), Float(p.y), Float(p.x)) }

// 확장 구역 시험용 색 (0~1 RGB). skinImage 의 피부색과 같은 값
private let skinRGB = SIMD3<Float>(200, 160, 140) / 255
private let grayRGB = SIMD3<Float>(repeating: 0.5)      // 회색 스웨터
private let hairRGB = SIMD3<Float>(30, 25, 20) / 255    // 검은 머리카락
private let wallRGB = SIMD3<Float>(240, 238, 232) / 255 // 흰 벽
private let skinReference: SkinReference = {
    let (luma, chroma) = SkinReference.components(skinRGB)
    return SkinReference(luma: luma, chroma: chroma)
}()
/// 목 (턱 끝 아래) 과 핵심 이마 호보다 높은 이마
private let neckPoint = rig.chin + rig.downAxis * (0.4 * iod)
private let highForehead = eyeMid - rig.downAxis * (1.05 * iod)

@Suite("피부 계획·마스크 (CPU 기준 구현)")
struct SkinPlanTests {
    @Test("피부 슬라이더가 0 이거나 세기 0 이면 계획 없음")
    func identity() {
        #expect(SkinPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1)) == nil)
        #expect(SkinPlanner.plan(rig: rig, params: BeautyParams(skinSmooth: 1), strength: 0) == nil)
        #expect(SkinPlanner.plan(rig: rig, params: BeautyParams(skinBrightness: 0.5)) != nil)
    }

    @Test("마스크: 볼·이마는 1, 눈·입술·눈썹·배경은 0")
    func maskRegions() throws {
        let plan = try #require(SkinPlanner.plan(rig: rig, params: BeautyParams(skinSmooth: 1)))
        #expect(plan.mask(at: cheek) > 0.99)
        #expect(plan.mask(at: forehead) > 0.99)
        #expect(plan.mask(at: rig.leftEye.center) == 0)
        #expect(plan.mask(at: try #require(rig.mouth).center) == 0)
        #expect(plan.mask(at: rig.leftBrow[2]) == 0)
        #expect(plan.mask(at: Vec2(50, 50)) == 0)
        #expect(plan.mask(at: rig.chin + Vec2(0, 30)) == 0, "턱 아래(목)는 빠진다")
        // 경계에서 부드럽게: 볼 → 윤곽 바깥으로 가며 1 → 0 사이 값을 거친다
        let edge = rig.contour[4]
        let samples = stride(from: Float(-40), through: 10, by: 2).map { plan.mask(at: edge + Vec2($0, 0) * -1) }
        #expect(samples.contains { $0 > 0.05 && $0 < 0.95 })
    }

    @Test("확장: 기준색이 없으면 목·높은 이마는 빠진다 (기존 동작)")
    func extendedOffWithoutReference() throws {
        let plan = try #require(SkinPlanner.plan(rig: rig, params: BeautyParams(skinBrightness: 1)))
        #expect(plan.reference == nil)
        #expect(plan.mask(at: neckPoint, color: skinRGB) == 0)
        #expect(plan.mask(at: highForehead, color: skinRGB) == 0)
    }

    @Test("확장: 피부색이면 목·높은 이마가 들어오고, 회색 옷·검은 머리·흰 벽은 빠진다")
    func extendedGate() throws {
        var plan = try #require(SkinPlanner.plan(rig: rig, params: BeautyParams(skinBrightness: 1)))
        plan.reference = skinReference
        for point in [neckPoint, highForehead] {
            #expect(plan.mask(at: point, color: skinRGB) > 0.99, "피부색 \(point)")
            #expect(plan.mask(at: point, color: skinRGB * 0.6) > 0.99, "그늘진 피부 \(point)")
            for other in [grayRGB, hairRGB, wallRGB] {
                #expect(plan.mask(at: point, color: other) == 0, "\(other) at \(point)")
            }
        }
        // 핵심 구역은 색과 무관하다 (D-010 그대로)
        #expect(plan.mask(at: cheek, color: grayRGB) > 0.99)
        // 눈·입술 구멍은 확장보다 우선
        #expect(plan.mask(at: rig.leftEye.center, color: skinRGB) == 0)
        // 목 구역 바깥(어깨 옆 배경)은 피부색이어도 0
        #expect(plan.mask(at: rig.chin + rig.downAxis * (0.4 * iod) + rig.eyeAxis * (2 * iod), color: skinRGB) == 0)
    }

    @Test("기준색 측정: 균일한 피부 영상이면 그 색, 한 칸이 가려져도 중앙값이라 그대로")
    func referenceSampler() throws {
        let uniform = try skinImage(noise: 0)
        let measured = try #require(SkinReferenceSampler.sample(uniform, rig: rig))
        #expect(abs(measured.luma - skinReference.luma) < 0.003)
        #expect(simd_length(measured.chroma - skinReference.chroma) < 0.005)

        // 첫 번째 점(왼쪽 볼)만 검게 가린 영상
        let blocked = SkinReferenceSampler.samplePoints(rig: rig)[0]
        let occluded = try #require(PixelBufferFactory.make(width: 1280, height: 720) { x, y in
            abs(Float(x) - blocked.x) < 10 && abs(Float(y) - blocked.y) < 10 ? (20, 20, 20, 255) : (140, 160, 200, 255)
        })
        let robust = try #require(SkinReferenceSampler.sample(occluded, rig: rig))
        #expect(abs(robust.luma - skinReference.luma) < 0.003)
    }

    @Test("GPU 구조체 크기가 셰이더와 같다")
    func uniformLayout() {
        #expect(MemoryLayout<GPUWarpUniforms>.stride == 56)
        #expect(MemoryLayout<GPUSkinUniforms>.stride == 176)
    }
}

@Suite("피부 GPU")
struct SkinRendererTests {
    @Test("밝기·톤: 볼은 CPU 기준 색 연산과 같고, 배경은 그대로, 눈은 거의 그대로")
    func colorMatchesReference() throws {
        let renderer = try WarpRenderer()
        let source = try skinImage(noise: 0)
        let params = BeautyParams(skinBrightness: 1, skinTone: 1, skinRedness: -1)
        let plan = try #require(SkinPlanner.plan(rig: rig, params: params))
        let (output, _) = try renderer.render(source, ops: [], skin: plan)

        let original = rgb(PixelBufferFactory.pixel(source, x: Int(cheek.x), y: Int(cheek.y))) / 255
        let expected = SkinColor.apply(original, mask: 1, brightness: 1, tone: 1, redness: -1) * 255
        let got = rgb(PixelBufferFactory.pixel(output, x: Int(cheek.x), y: Int(cheek.y)))
        #expect(simd_reduce_max(simd_abs(got - expected)) <= 2, "볼 \(got) 기대 \(expected)")
        #expect(simd_length(expected - original * 255) > 10, "연산이 실제로 색을 바꿔야 의미가 있다")

        for (x, y) in [(10, 10), (1270, 700), (100, 400)] {
            #expect(PixelBufferFactory.pixel(output, x: x, y: y) == PixelBufferFactory.pixel(source, x: x, y: y))
        }
        let eye = rig.leftEye.center
        let eyeDiff = rgb(PixelBufferFactory.pixel(output, x: Int(eye.x), y: Int(eye.y)))
            - rgb(PixelBufferFactory.pixel(source, x: Int(eye.x), y: Int(eye.y)))
        #expect(simd_reduce_max(simd_abs(eyeDiff)) <= 3, "눈 중심 변화 \(eyeDiff)")
    }

    @Test("스무딩: 볼의 잡음이 줄고 배경 잡음은 그대로")
    func smoothingReducesNoise() throws {
        let renderer = try WarpRenderer()
        let source = try skinImage(noise: 10)
        let plan = try #require(SkinPlanner.plan(rig: rig, params: BeautyParams(skinSmooth: 1)))
        let (output, _) = try renderer.render(source, ops: [], skin: plan)

        func variance(_ buffer: CVPixelBuffer, around c: Vec2) -> Float {
            var values: [Float] = []
            for dy in -10...10 { for dx in -10...10 {
                values.append(Float(PixelBufferFactory.pixel(buffer, x: Int(c.x) + dx, y: Int(c.y) + dy).y))
            } }
            let mean = values.reduce(0, +) / Float(values.count)
            return values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)
        }
        let before = variance(source, around: cheek)
        let after = variance(output, around: cheek)
        #expect(after < before * 0.3, "볼 분산 \(before) → \(after)")
        let background = Vec2(100, 100)
        #expect(variance(output, around: background) == variance(source, around: background))
    }

    @Test("확장 GPU: 목 피부는 CPU 기준 색 연산과 같고, 아래 회색 옷은 그대로")
    func extendedNeckOnGPU() throws {
        let renderer = try WarpRenderer()
        // 피부색 영상에 턱 끝 0.6 iod 아래부터 회색 옷 (턱 끝 y=560, 영상 높이 720)
        let collar = rig.chin.y + 0.6 * iod
        let source = try #require(PixelBufferFactory.make(width: 1280, height: 720) { _, y in
            Float(y) >= collar ? (128, 128, 128, 255) : (140, 160, 200, 255)
        })
        let params = BeautyParams(skinBrightness: 1, skinTone: 1, skinRedness: -1)
        var plan = try #require(SkinPlanner.plan(rig: rig, params: params))
        plan.reference = skinReference
        let (output, _) = try renderer.render(source, ops: [], skin: plan)

        let original = rgb(PixelBufferFactory.pixel(source, x: Int(neckPoint.x), y: Int(neckPoint.y))) / 255
        let expected = SkinColor.apply(original, mask: 1, brightness: 1, tone: 1, redness: -1) * 255
        let got = rgb(PixelBufferFactory.pixel(output, x: Int(neckPoint.x), y: Int(neckPoint.y)))
        #expect(simd_reduce_max(simd_abs(got - expected)) <= 2, "목 \(got) 기대 \(expected)")

        let sweater = rig.chin + rig.downAxis * (0.75 * iod)
        let sweaterDiff = rgb(PixelBufferFactory.pixel(output, x: Int(sweater.x), y: Int(sweater.y)))
            - rgb(PixelBufferFactory.pixel(source, x: Int(sweater.x), y: Int(sweater.y)))
        #expect(simd_reduce_max(simd_abs(sweaterDiff)) <= 1, "옷 변화 \(sweaterDiff)")

        // 기준색 없이 그리면 목은 그대로 (확장이 꺼짐)
        plan.reference = nil
        let (plain, _) = try renderer.render(source, ops: [], skin: plan)
        #expect(PixelBufferFactory.pixel(plain, x: Int(neckPoint.x), y: Int(neckPoint.y))
                == PixelBufferFactory.pixel(source, x: Int(neckPoint.x), y: Int(neckPoint.y)))
    }

    @Test("변형과 함께: 피부 단계가 변형 결과를 망가뜨리지 않는다 (마스크 밖은 변형만 한 것과 같다)")
    func combinedWithWarp() throws {
        let renderer = try WarpRenderer()
        let source = try skinImage(noise: 10)
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1, chinLength: 1, eyeSize: 1))
        let plan = try #require(SkinPlanner.plan(rig: rig, params: BeautyParams(skinSmooth: 1, skinBrightness: 0.5)))
        let (warpOnly, _) = try renderer.render(source, ops: ops)
        let (both, timing) = try renderer.render(source, ops: ops, skin: plan)
        #expect(timing.gpuMs > 0)
        // 얼굴 다각형 바깥 (목·배경) 은 같다
        for p in [Vec2(100, 100), rig.chin + Vec2(0, 80), Vec2(1200, 600)] {
            #expect(PixelBufferFactory.pixel(both, x: Int(p.x), y: Int(p.y))
                    == PixelBufferFactory.pixel(warpOnly, x: Int(p.x), y: Int(p.y)))
        }
    }
}
