import CoreVideo
import Foundation
import simd
import Testing
@testable import NoMakeUpKit

// 1280×720, 눈 사이 200px. 합성 입술: 바깥 타원 반높이 0.10 iod, 안쪽 0.04 iod (입 중심 = 눈 중점 + 0.85 iod 아래)
private let eyeMid = Vec2(640, 300)
private let iod: Float = 200
private let rig = RigBuilder.build(from: SyntheticFace.landmarks(eyeMid: eyeMid, iod: iod))!
private let mouthCenter = eyeMid + Vec2(0, 0.85 * iod)
/// 윗입술 띠 가운데 (바깥 경계·안쪽 경계에서 각각 0.03 iod = 6px, 전이 폭의 절반 3.5px 보다 멀다)
private let upperLip = eyeMid + Vec2(0, 0.78 * iod)
private let cheek = eyeMid + Vec2(-0.5, 0.5) * iod

/// 입술·눈·피부가 구별되지 않는 한 가지 색 (부위 색이 마스크만으로 결정되는지 본다)
private func flatImage() throws -> CVPixelBuffer {
    try #require(PixelBufferFactory.make(width: 1280, height: 720) { _, _ in (110, 120, 170, 255) })
}

private func rgb(_ p: SIMD4<UInt8>) -> SIMD3<Float> { SIMD3(Float(p.z), Float(p.y), Float(p.x)) }

@Suite("부위 색 계획·마스크 (CPU 기준 구현)")
struct FeatureColorPlanTests {
    @Test("입술·눈 슬라이더가 0 이거나 세기 0 이면 계획 없음")
    func identity() {
        #expect(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(skinSmooth: 1)) == nil)
        #expect(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(lipColor: 1), strength: 0) == nil)
        #expect(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(eyeBrightness: -0.5)) != nil)
    }

    @Test("입술 마스크: 입술 띠는 1, 입 안·볼·눈은 0")
    func lipMask() throws {
        let plan = try #require(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(lipColor: 1)))
        #expect(plan.lipMask(at: upperLip) > 0.99)
        #expect(plan.lipMask(at: mouthCenter) == 0, "입 안쪽(치아)은 빠진다")
        #expect(plan.lipMask(at: cheek) == 0)
        // 윤곽선 위는 0.5 — 경계가 선으로 끊기지 않고 안팎으로 번진다
        let top = mouthCenter - Vec2(0, 0.10 * iod)
        #expect(abs(plan.lipMask(at: top) - 0.5) < 0.05)
        #expect(plan.lipMask(at: top - Vec2(0, 2)) > 0.05, "윤곽 바로 바깥도 조금 바뀐다")
        #expect(plan.lipMask(at: top - Vec2(0, 5)) == 0)
        #expect(plan.lipMask(at: rig.leftEye.center) == 0)
        #expect(plan.eyeMask(at: rig.leftEye.center) == 0, "눈 슬라이더 0 이면 눈 영역은 비어 있다")
    }

    @Test("눈 마스크: 두 눈 안은 1, 눈 바깥·입술은 0")
    func eyeMask() throws {
        let plan = try #require(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(eyeBrightness: 1)))
        #expect(plan.eyeMask(at: rig.leftEye.center) > 0.99)
        #expect(plan.eyeMask(at: rig.rightEye.center) > 0.99)
        #expect(plan.eyeMask(at: rig.leftEye.center + Vec2(0, 0.15 * iod)) == 0)
        #expect(plan.eyeMask(at: eyeMid) == 0, "미간")
        #expect(plan.lipMask(at: upperLip) == 0)
    }

    @Test("색 연산: 입술 + 는 붉고 진하게, − 는 옅게 / 눈 + 는 밝게")
    func colorDirection() {
        let lip = SIMD3<Float>(0.70, 0.40, 0.40)
        func chroma(_ c: SIMD3<Float>) -> Float { simd_reduce_max(c) - simd_reduce_min(c) }
        func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.299, 0.587, 0.114)) }
        func ycc(_ c: SIMD3<Float>) -> Float {
            let y = luma(c)
            return simd_length(SIMD2((c.z - y) * 0.564, (c.x - y) * 0.713))
        }
        // + 는 주로 어둡게. 채도는 바이브런스 — 옅은 입술은 크게, 이미 진한 입술은 조금만 오른다 (형광 방지)
        #expect(luma(FeatureColor.lip(lip, mask: 1, amount: 1)) < luma(lip) * 0.9)
        let pale = SIMD3<Float>(0.62, 0.50, 0.50), vivid = SIMD3<Float>(0.85, 0.35, 0.30)
        let paleGain = ycc(FeatureColor.lip(pale, mask: 1, amount: 1)) / ycc(pale)
        let vividGain = ycc(FeatureColor.lip(vivid, mask: 1, amount: 1)) / ycc(vivid)
        #expect(paleGain > 1.2)
        #expect(vividGain < 1.08, "이미 진한 입술의 채도 배율 \(vividGain)")
        #expect(chroma(FeatureColor.lip(lip, mask: 1, amount: -1)) < chroma(lip) - 0.05)
        // 색상은 그대로 (YCbCr 색차 각도) — 진하게 해도 분홍·주황으로 돌지 않는다
        func hue(_ c: SIMD3<Float>) -> Float {
            let y = simd_dot(c, SIMD3(0.299, 0.587, 0.114))
            return atan2((c.x - y) * 0.713, (c.z - y) * 0.564) * 180 / .pi
        }
        for sample in [lip, SIMD3<Float>(0.75, 0.50, 0.52), SIMD3<Float>(0.55, 0.30, 0.33)] {
            for s: Float in [-1, 1] {
                #expect(abs(hue(FeatureColor.lip(sample, mask: 1, amount: s)) - hue(sample)) < 1.5, "\(sample) \(s)")
            }
        }
        // YCbCr 계수 왕복 오차 (1e-4) 만 남는다. 셰이더는 마스크 0.002 이하면 이 연산을 부르지도 않는다
        #expect(simd_reduce_max(simd_abs(FeatureColor.lip(lip, mask: 0, amount: 1) - lip)) < 1e-3)
        let eye = SIMD3<Float>(0.4, 0.4, 0.4)
        #expect(FeatureColor.eye(eye, mask: 1, amount: 1).x > 0.45)
        #expect(FeatureColor.eye(eye, mask: 1, amount: -1).x < 0.35)
        #expect(FeatureColor.eye(SIMD3(0, 0, 0), mask: 1, amount: 1) == SIMD3(0, 0, 0), "검은 동공은 그대로")
    }

    @Test("GPU 구조체 크기가 셰이더와 같다")
    func uniformLayout() {
        #expect(MemoryLayout<GPUFeatureUniforms>.stride == 80)
    }
}

@Suite("부위 색 GPU")
struct FeatureColorRendererTests {
    @Test("입술·눈: CPU 기준 색과 같고, 볼·입 안·배경은 그대로")
    func matchesReference() throws {
        let renderer = try WarpRenderer()
        let source = try flatImage()
        let plan = try #require(FeatureColorPlanner.plan(rig: rig, params: BeautyParams(lipColor: 1, eyeBrightness: 1)))
        let (output, _) = try renderer.render(source, ops: [], features: plan)
        let original = rgb(PixelBufferFactory.pixel(source, x: 0, y: 0)) / 255

        func check(_ p: Vec2, _ expected: SIMD3<Float>, _ label: String) {
            let got = rgb(PixelBufferFactory.pixel(output, x: Int(p.x), y: Int(p.y)))
            #expect(simd_reduce_max(simd_abs(got - expected * 255)) <= 2, "\(label) \(got) 기대 \(expected * 255)")
        }
        let lipExpected = FeatureColor.lip(original, mask: 1, amount: 1)
        #expect(simd_length(lipExpected - original) * 255 > 10, "연산이 실제로 색을 바꿔야 의미가 있다")
        check(upperLip, lipExpected, "윗입술")
        check(rig.leftEye.center, FeatureColor.eye(original, mask: 1, amount: 1), "왼눈")
        check(rig.rightEye.center, FeatureColor.eye(original, mask: 1, amount: 1), "오른눈")
        for p in [mouthCenter, cheek, Vec2(10, 10), eyeMid] {
            #expect(PixelBufferFactory.pixel(output, x: Int(p.x), y: Int(p.y))
                    == PixelBufferFactory.pixel(source, x: Int(p.x), y: Int(p.y)), "\(p) 는 그대로")
        }
    }

    @Test("계획이 없으면 결과가 원본과 픽셀 단위로 같다")
    func noPlanIsIdentity() throws {
        let renderer = try WarpRenderer()
        let source = try flatImage()
        let (output, _) = try renderer.render(source, ops: [], features: nil)
        for p in [upperLip, rig.leftEye.center, Vec2(10, 10)] {
            #expect(PixelBufferFactory.pixel(output, x: Int(p.x), y: Int(p.y))
                    == PixelBufferFactory.pixel(source, x: Int(p.x), y: Int(p.y)))
        }
    }

    @Test("눈 크기 변형과 함께: 커진 눈의 중심도 밝아진다 (원본 좌표에서 판정)")
    func withEyeScale() throws {
        let renderer = try WarpRenderer()
        let source = try flatImage()
        let params = BeautyParams(eyeSize: 1, eyeBrightness: 1)
        let ops = WarpPlanner.plan(rig: rig, params: params)
        let plan = try #require(FeatureColorPlanner.plan(rig: rig, params: params))
        let (output, _) = try renderer.render(source, ops: ops, features: plan)
        let original = rgb(PixelBufferFactory.pixel(source, x: 0, y: 0)) / 255
        let expected = FeatureColor.eye(original, mask: 1, amount: 1) * 255
        let c = rig.leftEye.center
        let got = rgb(PixelBufferFactory.pixel(output, x: Int(c.x), y: Int(c.y)))
        #expect(simd_reduce_max(simd_abs(got - expected)) <= 2)
    }
}
