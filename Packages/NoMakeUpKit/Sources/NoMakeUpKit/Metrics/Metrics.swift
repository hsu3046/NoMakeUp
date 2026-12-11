// 단계별 시간·떨림·검출률 측정 (설계 7장). 앱 HUD 와 nomakeup-bench 가 같은 수치를 쓴다.
// 처리 큐 하나에서만 쓴다.

import Foundation
import os
import simd

/// 최근 N 개 값의 백분위.
public struct RollingStat: Sendable {
    private var values: [Double]
    private var next = 0
    private var filled = 0

    public init(capacity: Int = 300) {
        values = Array(repeating: 0, count: max(1, capacity))
    }

    public mutating func add(_ value: Double) {
        values[next] = value
        next = (next + 1) % values.count
        filled = min(filled + 1, values.count)
    }

    public mutating func reset() {
        next = 0
        filled = 0
    }

    public var count: Int { filled }

    public func percentile(_ p: Double) -> Double? {
        guard filled > 0 else { return nil }
        let sorted = values[0..<filled].sorted()
        let index = min(filled - 1, max(0, Int((p * Double(filled - 1)).rounded())))
        return sorted[index]
    }

    public var mean: Double? {
        filled > 0 ? values[0..<filled].reduce(0, +) / Double(filled) : nil
    }
}

/// 떨림: 2차 차분 p[t] − 2p[t−1] + p[t−2] 로 고주파 성분만 본다.
/// 등속 움직임은 0 이 되므로 천천히 움직여도 측정이 크게 흔들리지 않는다.
/// 백색 잡음 σ(축당)이면 E|Δ²p|² = 12σ² 이므로 σ = sqrt(평균 / 12). 눈 사이 거리 대비 % 로 낸다.
///
/// 표본 간격이 고르지 않을 때(랜드마크 비동기에서 결과가 2프레임 만에 오는 경우)는 시각을 넘긴다:
/// 나눗셈 차분 h·[(p2−p1)/h2 − (p1−p0)/h1] (h = 두 간격 평균) 으로 바꿔 등속 움직임이 계속 0 이 되게 한다.
/// 간격이 같으면 p2 − 2p1 + p0 과 똑같다. 가중치가 바뀌면 백색 잡음 증폭(Σw² = 6 이 기준)도 바뀌므로
/// 표본마다 6/Σw² 를 곱해 잡음 추정이 간격에 따라 부풀지 않게 한다 (1·2 프레임 간격이면 그대로 두면 σ 가 ~15% 커진다).
public struct JitterMeter: Sendable {
    private var history: [[Vec2]] = []
    private var times: [Double?] = []
    private var stat = RollingStat(capacity: 90)

    public init() {}

    public mutating func add(_ points: [Vec2], iod: Float, time: Double? = nil) {
        guard iod > 1 else { return }
        let normalized = points.map { $0 / iod }
        if let last = history.last, last.count != normalized.count { reset() }
        history.append(normalized)
        times.append(time)
        if history.count > 3 { history.removeFirst(); times.removeFirst() }
        guard history.count == 3 else { return }
        // 간격 가중치 (w0, w1, w2): 고르면 (1, −2, 1)
        var w = SIMD3<Float>(1, -2, 1)
        if let t0 = times[0], let t1 = times[1], let t2 = times[2], t1 > t0, t2 > t1 {
            let h1 = Float(t1 - t0), h2 = Float(t2 - t1), h = (h1 + h2) / 2
            w = SIMD3(h / h1, -h / h1 - h / h2, h / h2)
        }
        var sum: Float = 0
        for i in normalized.indices {
            sum += simd_length_squared(w.z * history[2][i] + w.y * history[1][i] + w.x * history[0][i])
        }
        let noiseGain = (w.x * w.x + w.y * w.y + w.z * w.z) / 6
        stat.add(Double(sum / Float(normalized.count) / noiseGain))
    }

    public mutating func reset() { history.removeAll(); times.removeAll() }

    /// 눈 사이 거리 대비 % (축당 표준편차 추정).
    public var percentOfIOD: Double? {
        stat.mean.map { sqrt($0 / 12) * 100 }
    }
}

public struct StageTimings: Sendable {
    public var landmarkMs: Double = 0
    /// 평활 + 리그 + 변형 계획 (CPU)
    public var rigMs: Double = 0
    public var gpuMs: Double = 0
    /// 변형 인코딩 ~ GPU 완료 대기 (CPU 시계)
    public var warpWallMs: Double = 0
    public var totalMs: Double = 0
    public var landmarkSkipped = false
    public var usedDetection = false
    public var faceFound = false
}

public struct Percentiles: Sendable {
    public var p50: Double
    public var p95: Double
    public var max: Double
}

public struct MetricsSnapshot: Sendable {
    public var frames: Int
    public var fps: Double?
    public var landmark: Percentiles?
    public var rig: Percentiles?
    public var gpu: Percentiles?
    public var warpWall: Percentiles?
    public var total: Percentiles?
    public var latency: Percentiles?
    /// 캡처 타임스탬프 → 앱 콜백 도착 (카메라·OS 쪽 지연)
    public var arrival: Percentiles?
    /// 가상 카메라로 넘기는 데 든 시간
    public var send: Percentiles?
    /// 랜드마크를 실제로 돌린 프레임 중 얼굴을 찾은 비율
    public var faceRate: Double?
    public var jitterRawPercent: Double?
    public var jitterSmoothedPercent: Double?
    public var droppedFrames: Int
    /// 지금 자세 (스냅숏 순간 값, 얼굴이 없으면 nil)
    public var pose: PoseReading?
}

/// 고개 돌림 측정값. 옆얼굴 보정 기준을 정하려고 HUD 에 띄운다.
public struct PoseReading: Sendable {
    /// 리그 추정: (오른쪽 폭 − 왼쪽 폭) / 합. 코끝 ↔ 양쪽 윤곽 끝. 보정 감쇠가 이 값을 본다.
    public var rigYaw: Float
    /// 엔진(Vision) 추정 각도, 도. 없을 수 있다.
    public var engineYawDegrees: Float?
    /// 형태 보정 세기 0~1 (고개 돌림 감쇠 × 얼굴 등장 페이드)
    public var shapeGain: Float

    /// 넓은 쪽 폭 ÷ 좁은 쪽 폭
    public var widthRatio: Float {
        let a = min(abs(rigYaw), 0.999)
        return (1 + a) / (1 - a)
    }
}

public final class MetricsCollector {
    private var landmark = RollingStat()
    private var rig = RollingStat()
    private var gpu = RollingStat()
    private var warpWall = RollingStat()
    private var total = RollingStat()
    private var latency = RollingStat()
    private var arrival = RollingStat()
    private var send = RollingStat()
    private var frameTimes = RollingStat(capacity: 60)
    private var landmarkRuns = 0
    private var faceHits = 0
    private var frames = 0
    private var dropped = 0
    private var pose: PoseReading?
    private var lastFrameTime: Double?
    private var lastSnapshotTime: Double = 0

    public var jitterRaw = JitterMeter()
    public var jitterSmoothed = JitterMeter()

    static let signposter = OSSignposter(subsystem: "app.nomakeup", category: "pipeline")

    public init() {}

    public func record(_ t: StageTimings, frameTime: Double) {
        frames += 1
        if !t.landmarkSkipped {
            landmark.add(t.landmarkMs)
            landmarkRuns += 1
            if t.faceFound { faceHits += 1 }
        }
        rig.add(t.rigMs)
        gpu.add(t.gpuMs)
        warpWall.add(t.warpWallMs)
        total.add(t.totalMs)
        if let lastFrameTime, frameTime > lastFrameTime { frameTimes.add(frameTime - lastFrameTime) }
        lastFrameTime = frameTime
    }

    public func recordLatency(ms: Double) { latency.add(ms) }
    public func recordArrival(ms: Double) { arrival.add(ms) }
    public func recordSend(ms: Double) { send.add(ms) }
    public func recordDrop() { dropped += 1 }
    public func recordPose(_ pose: PoseReading?) { self.pose = pose }

    public func reset() {
        self.landmark.reset(); rig.reset(); gpu.reset(); warpWall.reset(); total.reset(); latency.reset()
        arrival.reset(); send.reset()
        frameTimes.reset()
        landmarkRuns = 0; faceHits = 0; frames = 0; dropped = 0; lastFrameTime = nil; pose = nil
        jitterRaw = JitterMeter(); jitterSmoothed = JitterMeter()
    }

    /// `interval` 초마다 한 번만 스냅숏을 준다 (UI 갱신을 초당 몇 번으로 묶기 위해).
    public func snapshotIfDue(now: Double, interval: Double = 0.5) -> MetricsSnapshot? {
        guard now - lastSnapshotTime >= interval || now < lastSnapshotTime else { return nil }
        lastSnapshotTime = now
        return snapshot()
    }

    public func snapshot() -> MetricsSnapshot {
        func pct(_ s: RollingStat) -> Percentiles? {
            guard let p50 = s.percentile(0.5), let p95 = s.percentile(0.95), let mx = s.percentile(1) else { return nil }
            return Percentiles(p50: p50, p95: p95, max: mx)
        }
        return MetricsSnapshot(
            frames: frames,
            fps: frameTimes.mean.map { 1 / $0 },
            landmark: pct(landmark), rig: pct(rig), gpu: pct(gpu), warpWall: pct(warpWall),
            total: pct(total), latency: pct(latency), arrival: pct(arrival), send: pct(send),
            faceRate: landmarkRuns > 0 ? Double(faceHits) / Double(landmarkRuns) : nil,
            jitterRawPercent: jitterRaw.percentOfIOD,
            jitterSmoothedPercent: jitterSmoothed.percentOfIOD,
            droppedFrames: dropped,
            pose: pose)
    }
}

extension MetricsSnapshot {
    /// 사람이 읽고 붙여 넣기 좋은 요약 (HUD "복사", bench 출력).
    public func report(title: String) -> String {
        func row(_ name: String, _ p: Percentiles?, target: String) -> String {
            guard let p else { return String(format: "%-18@ -", name as NSString) }
            return String(format: "%-18@ p50 %6.2f  p95 %6.2f  max %6.2f ms   (목표 %@)",
                          name as NSString, p.p50, p.p95, p.max, target as NSString)
        }
        var lines = [title]
        lines.append(row("랜드마크", landmark, target: "p95 ≤ 10, 한계 20"))
        lines.append(row("평활·리그·계획", rig, target: "-"))
        lines.append(row("GPU (변형·색)", gpu, target: "≤ 2, 한계 5"))
        lines.append(row("변형 (대기 포함)", warpWall, target: "-"))
        lines.append(row("프레임 전체", total, target: "p95 ≤ 16, 한계 33"))
        if arrival != nil { lines.append(row("캡처→도착 (카메라)", arrival, target: "참고")) }
        if send != nil { lines.append(row("가상 카메라 전달", send, target: "참고")) }
        if latency != nil { lines.append(row("캡처→출력", latency, target: "참고")) }
        lines.append(String(format: "프레임 %d  ·  fps %@  ·  폐기 %d  ·  얼굴 검출률 %@",
                            frames, fps.map { String(format: "%.1f", $0) } ?? "-", droppedFrames,
                            faceRate.map { String(format: "%.1f%%", $0 * 100) } ?? "-"))
        lines.append(String(format: "떨림 (눈 사이 거리 대비)  원시 %@  ·  평활 후 %@   (목표 ≤ 0.3%%, 한계 0.6%%)",
                            jitterRawPercent.map { String(format: "%.3f%%", $0) } ?? "-",
                            jitterSmoothedPercent.map { String(format: "%.3f%%", $0) } ?? "-"))
        return lines.joined(separator: "\n")
    }
}
