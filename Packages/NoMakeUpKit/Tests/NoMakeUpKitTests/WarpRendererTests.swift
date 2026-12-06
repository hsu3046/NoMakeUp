import CoreVideo
import Foundation
import simd
import Testing
@testable import NoMakeUpKit

/// 매끈한 테스트 패턴: 선형 보간으로 정확히 재현되도록 좌표의 1차 함수로 만든다.
/// (체커보드처럼 불연속이면 GPU·CPU 의 보간 반올림 차이가 크게 보인다)
private func pattern(_ x: Float, _ y: Float, width: Float, height: Float) -> SIMD3<Float> {
    SIMD3(x / width * 255, y / height * 255, 128)
}

@Suite("Metal 변형 렌더러 (골든)")
struct WarpRendererTests {
    let width = 640
    let height = 360

    func makeSource() throws -> CVPixelBuffer {
        let w = Float(width), h = Float(height)
        return try #require(PixelBufferFactory.make(width: width, height: height) { x, y in
            let c = pattern(Float(x) + 0.5, Float(y) + 0.5, width: w, height: h)
            return (UInt8(c.x.rounded()), UInt8(c.y.rounded()), UInt8(c.z), 255)
        })
    }

    @Test("연산이 없으면 원본과 픽셀 단위로 같다")
    func identityCopy() throws {
        let renderer = try WarpRenderer()
        let source = try makeSource()
        let (output, _) = try renderer.render(source, ops: [])
        for (x, y) in [(0, 0), (639, 359), (123, 45), (320, 180)] {
            #expect(PixelBufferFactory.pixel(output, x: x, y: y) == PixelBufferFactory.pixel(source, x: x, y: y))
        }
    }

    @Test("GPU 출력이 CPU 기준 구현과 일치한다")
    func matchesCPUReference() throws {
        let renderer = try WarpRenderer()
        let source = try makeSource()
        // 이 크기에 맞춘 합성 얼굴, 극단값
        let rig = try #require(RigBuilder.build(from:
            SyntheticFace.landmarks(eyeMid: Vec2(320, 140), iod: 90, roll: 0.2)))
        let ops = WarpPlanner.plan(rig: rig, params: BeautyParams(faceWidth: -1, eyeSize: 1, noseLength: -1))
        #expect(ops.count > 4)
        let (output, timing) = try renderer.render(source, ops: ops)
        #expect(timing.gpuMs >= 0)

        let field = WarpField(ops: ops)
        let w = Float(width), h = Float(height)
        var worst: Float = 0
        var compared = 0
        for y in stride(from: 0, to: height, by: 3) {
            for x in stride(from: 0, to: width, by: 3) {
                let s = field.sourcePoint(for: Vec2(Float(x) + 0.5, Float(y) + 0.5))
                // 가장자리 clamp 영역은 비교에서 뺀다
                guard s.x > 1, s.y > 1, s.x < w - 1, s.y < h - 1 else { continue }
                let expected = pattern(s.x, s.y, width: w, height: h)
                let got = PixelBufferFactory.pixel(output, x: x, y: y)
                worst = max(worst, abs(Float(got.x) - expected.x), abs(Float(got.y) - expected.y))
                compared += 1
            }
        }
        #expect(compared > 20_000)
        #expect(worst <= 2.0, "최대 차이 \(worst) (8비트 단계)")
    }
}
