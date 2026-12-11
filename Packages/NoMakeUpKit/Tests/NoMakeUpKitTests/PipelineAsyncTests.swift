import CoreVideo
import Foundation
import Testing
@testable import NoMakeUpKit

// 랜드마크 비동기 (D-017): 프레임은 Vision 을 기다리지 않고, 결과는 다음 프레임에 반영된다.
// 얼굴 없는 영상이라 Vision 결과는 항상 "얼굴 없음" — 여기서는 주고받기 순서만 본다.

private func blankFrame() throws -> CVPixelBuffer {
    try #require(PixelBufferFactory.make(width: 640, height: 360) { _, _ in (90, 110, 130, 255) })
}

/// 작업자가 결과를 낼 시간을 준다 (Vision 얼굴 찾기 ≈ 10ms, 디버그 빌드는 더 느리다).
private func waitForWorker() { Thread.sleep(forTimeInterval: 0.5) }

@Suite("파이프라인 랜드마크 비동기", .serialized)
struct PipelineAsyncTests {
    @Test("첫 프레임은 기다리지 않고, 결과는 다음 프레임에 반영된다")
    func resultArrivesNextFrame() throws {
        let pipeline = try FacePipeline()
        let frame = try blankFrame()

        let first = try pipeline.process(frame, time: 0)
        #expect(first.timings.landmarkSkipped, "첫 프레임은 작업만 걸고 바로 그린다")
        #expect(first.timings.landmarkMs == 0)

        waitForWorker()
        let second = try pipeline.process(frame, time: 1.0 / 30)
        #expect(!second.timings.landmarkSkipped, "끝난 결과를 이번 프레임에 반영")
        #expect(second.timings.landmarkMs > 0)
        #expect(!second.timings.faceFound)
    }

    @Test("reset 하면 진행 중이던 결과는 버려진다")
    func resetDiscardsInFlightResult() throws {
        let pipeline = try FacePipeline()
        let frame = try blankFrame()

        _ = try pipeline.process(frame, time: 0) // 작업 걸림
        pipeline.reset()                         // 그 결과는 옛 세대
        waitForWorker()
        let next = try pipeline.process(frame, time: 1.0 / 30)
        #expect(next.timings.landmarkSkipped, "옛 세대 결과는 반영하지 않는다")

        waitForWorker()
        let after = try pipeline.process(frame, time: 2.0 / 30)
        #expect(!after.timings.landmarkSkipped, "reset 뒤에 건 작업의 결과는 반영한다")
    }

    @Test("동기식(asyncLandmarks = false)은 매 프레임 바로 결과를 쓴다")
    func synchronousMode() throws {
        let pipeline = try FacePipeline()
        var settings = PipelineSettings()
        settings.asyncLandmarks = false
        pipeline.settings = settings
        let frame = try blankFrame()

        let result = try pipeline.process(frame, time: 0)
        #expect(!result.timings.landmarkSkipped)
        #expect(result.timings.landmarkMs > 0)
    }
}

@Suite("떨림 측정 — 고르지 않은 간격")
struct JitterMeterSpacingTests {
    /// 등속으로 움직이는 점 하나를 주어진 시각들에서 찍는다 (눈 사이 거리 100px, 초당 1 iod).
    private func meter(times: [Double], passTime: Bool) -> Double? {
        var m = JitterMeter()
        for t in times {
            let p = Vec2(Float(t * 100), 50)
            m.add([p], iod: 100, time: passTime ? t : nil)
        }
        return m.percentOfIOD
    }

    // 1·2·1·2… 프레임 간격 (비동기에서 얼굴 찾기 프레임마다 결과가 한 프레임 늦는 모양)
    private let uneven: [Double] = [0, 1, 3, 4, 6, 7, 9, 10].map { $0 / 30 }

    @Test("시각을 주면 고르지 않은 간격의 등속 움직임은 떨림 0")
    func constantVelocityIsZero() throws {
        let value = try #require(meter(times: uneven, passTime: true))
        #expect(value < 1e-3)
    }

    @Test("시각 없이(옛 방식) 같은 움직임을 재면 떨림으로 잘못 잡힌다")
    func withoutTimeIsArtifact() throws {
        let value = try #require(meter(times: uneven, passTime: false))
        #expect(value > 0.5, "간격 차이가 떨림으로 보였다 → 시각 보정이 필요한 이유")
    }

    @Test("간격이 고르면 시각을 줘도 옛 2차 차분과 같다")
    func uniformMatchesClassic() throws {
        var a = JitterMeter(), b = JitterMeter()
        let ys: [Float] = [0, 1, -1, 2, 0, 1, -2, 0]
        for (i, y) in ys.enumerated() {
            a.add([Vec2(10, 50 + y)], iod: 100)
            b.add([Vec2(10, 50 + y)], iod: 100, time: Double(i) / 30)
        }
        let va = try #require(a.percentOfIOD), vb = try #require(b.percentOfIOD)
        #expect(abs(va - vb) < 1e-6)
    }
}

@Suite("떨림 측정 — 잡음 추정은 간격에 무관")
struct JitterMeterNoiseTests {
    /// 같은 잡음(축당 σ = 1% iod)을 고른 간격과 1·2 프레임 간격에서 재면 같은 값이 나와야 한다.
    @Test("백색 잡음의 떨림 추정이 고르지 않은 간격에서 부풀지 않는다")
    func unevenSpacingDoesNotInflateNoise() throws {
        var rng = SplitMix(seed: 7)
        func run(_ frameOf: (Int) -> Int) -> Double? {
            var m = JitterMeter()
            for i in 0..<4000 {
                let p = Vec2(50 + rng.gaussian(), 50 + rng.gaussian())
                m.add([p], iod: 100, time: Double(frameOf(i)) / 30)
            }
            return m.percentOfIOD
        }
        let even = try #require(run { $0 })
        let uneven = try #require(run { $0 + $0 / 2 }) // 간격 1,2,1,2…
        #expect(abs(even - 1) < 0.15, "고른 간격: σ ≈ 1%")
        #expect(abs(uneven - even) / even < 0.08, "간격이 달라도 같은 잡음이면 같은 값 (\(even) vs \(uneven))")
    }
}

/// 테스트용 결정적 난수 (Box–Muller 정규분포)
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Float { Float(next() >> 40) / Float(1 << 24) + 1e-7 }
    mutating func gaussian() -> Float { sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform()) }
}

@Suite("옆얼굴 감쇠 배율")
struct YawGainTests {
    @Test("시작 전 1, 끝 뒤 0, 가운데는 사이 값")
    func ramp() {
        var t = WarpTuning()
        t.yawFadeStart = 0.6; t.yawFadeEnd = 0.9
        #expect(WarpPlanner.yawGain(0.5, tuning: t) == 1)
        #expect(WarpPlanner.yawGain(-0.95, tuning: t) == 0)
        let mid = WarpPlanner.yawGain(0.75, tuning: t)
        #expect(mid > 0.4 && mid < 0.6)
    }

    @Test("시작 = 끝 이면 계단 (0 으로 나누지 않는다)")
    func stepWhenEqual() {
        var t = WarpTuning()
        t.yawFadeStart = 0.8; t.yawFadeEnd = 0.8
        #expect(WarpPlanner.yawGain(0.79, tuning: t) == 1)
        #expect(WarpPlanner.yawGain(0.81, tuning: t) == 0)
        #expect(!WarpPlanner.yawGain(0.8, tuning: t).isNaN)
    }
}
