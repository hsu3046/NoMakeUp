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

    @Test("GPU 구조체 크기가 셰이더와 같다")
    func uniformLayout() {
        #expect(MemoryLayout<GPUWarpUniforms>.stride == 56)
        #expect(MemoryLayout<GPUSkinUniforms>.stride == 112)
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
