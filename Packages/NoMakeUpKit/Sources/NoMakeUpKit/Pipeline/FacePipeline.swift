// 프레임 하나를 처리하는 파이프라인 (설계 4장):
//   랜드마크 → (원시 리그로 떨림 측정) → 평활 → 리그 → 변형·피부·부위 색 계획 → Metal (피부 준비 + 변형·색 적용)
//
// 동시성: process(…) 와 metrics 는 호출하는 처리 큐 하나에서만 쓴다.
// settings 만 잠금으로 보호해 UI(메인 스레드)에서 바꿀 수 있다.

import CoreVideo
import Foundation
import os

public struct PipelineSettings: Sendable, Equatable {
    public var params = BeautyParams()
    /// false 면 보정 없이 그대로 통과 (원본 비교용). 측정은 계속한다.
    public var correctionEnabled = true
    public var smoothingEnabled = true
    public var smoothing = OneEuroParams()
    /// 1 = 매 프레임 얼굴 찾기, N = N 프레임에 한 번 찾고 사이는 추적.
    /// 기본 5: 얼굴 찾기를 건너뛰면 랜드마크 비용이 줄고, 놓치면 다음 프레임에 바로 다시 찾는다.
    public var redetectInterval = 5
    /// Vision 입력 배율 (1 = 원본, 0.5 = 1080p → 540p). 측정: 얼굴 찾기는 배율과 무관 (9.4ms 동일,
    /// Vision 이 안에서 줄인다) → 기본은 원본. 랜드마크 단계 비교용으로 개발자 기능에 남긴다.
    public var visionScale: Float = 1
    /// 1 = 매 프레임 랜드마크, 2 = 2 프레임에 한 번 (사이 프레임은 직전 리그)
    public var landmarkEveryNFrames = 1
    public var tuning = WarpTuning()
    public var skinTuning = SkinTuning()
    public var featureTuning = FeatureColorTuning()
    /// 얼굴을 놓치거나 찾을 때 보정을 넣고 빼는 시간 (초)
    public var fadeSeconds: Double = 0.2

    public init() {}
}

public struct FrameResult {
    public let output: CVPixelBuffer
    public let rig: FaceRig?
    /// 표시용 평활 후 랜드마크 (픽셀, 원점 왼쪽 위). 이번 프레임에 랜드마크를 안 돌렸으면 직전 값.
    public let landmarks: [Vec2]
    public let timings: StageTimings
    /// 보정 세기 0~1 (얼굴 소실·복귀 시 서서히 변한다)
    public let presence: Float
}

public final class FacePipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var _settings = PipelineSettings()
    public var settings: PipelineSettings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }

    public let metrics = MetricsCollector()
    private let provider: VisionLandmarkProvider
    private let smoother = LandmarkSmoother()
    private let renderer: WarpRenderer

    private var frameIndex = 0
    private var lastRig: FaceRig?
    private var lastLandmarks: [Vec2] = []
    private var presence: Float = 0
    /// 볼에서 잰 피부 기준색 (프레임 사이 평활). 얼굴을 놓치면 비운다.
    private var skinReference: SkinReference?
    private var lastTime: Double?
    private var lastProcessedFrameTime: Double?

    public init() throws {
        provider = VisionLandmarkProvider()
        renderer = try WarpRenderer()
    }

    /// 입력이 바뀌었을 때 (카메라 전환, 영상 처음부터) 상태를 버린다.
    public func reset() {
        provider.reset()
        smoother.reset()
        frameIndex = 0
        lastRig = nil
        lastLandmarks = []
        presence = 0
        lastTime = nil
        skinReference = nil
        metrics.reset()
    }

    /// - Parameter time: 프레임 타임스탬프 (초). 평활과 페이드에 쓴다.
    public func process(_ pixelBuffer: CVPixelBuffer, time: Double) throws -> FrameResult {
        let s = settings
        let clock = ContinuousClock()
        let frameStart = clock.now
        var timings = StageTimings()
        let signpost = MetricsCollector.signposter.beginInterval("frame")
        defer { MetricsCollector.signposter.endInterval("frame", signpost) }

        // 1) 랜드마크
        let skip = s.landmarkEveryNFrames > 1 && frameIndex % s.landmarkEveryNFrames != 0 && lastRig != nil
        frameIndex += 1
        timings.landmarkSkipped = skip
        var raw: RawLandmarks?
        if !skip {
            provider.redetectInterval = s.redetectInterval
            provider.inputScale = s.visionScale
            let start = clock.now
            raw = try provider.detect(in: pixelBuffer)
            timings.landmarkMs = (clock.now - start).milliseconds
            timings.usedDetection = provider.lastRunUsedDetection
        }

        // 2) 평활 + 리그
        let rigStart = clock.now
        var faceVisible = skip && lastRig != nil
        if !skip {
            if let raw, raw.confidence >= 0.3, let rawRig = RigBuilder.build(from: raw) {
                metrics.jitterRaw.add(rawRig.keyPoints, iod: rawRig.iod)
                var smoothed = raw
                if s.smoothingEnabled {
                    smoother.params = s.smoothing
                    smoothed = smoother.smooth(raw, time: time, scale: rawRig.iod)
                } else {
                    smoother.reset()
                }
                let rig = RigBuilder.build(from: smoothed) ?? rawRig
                metrics.jitterSmoothed.add(rig.keyPoints, iod: rig.iod)
                lastRig = rig
                lastLandmarks = smoothed.allPoints
                faceVisible = true
                timings.faceFound = true
            } else {
                smoother.reset()
                metrics.jitterRaw.reset()
                metrics.jitterSmoothed.reset()
            }
        }

        // 3) 페이드: 얼굴을 놓치면 fadeSeconds 에 걸쳐 0 으로, 찾으면 1 로
        let dt = lastTime.map { Float(max(0, min(time - $0, 0.1))) } ?? 0
        lastTime = time
        let step = s.fadeSeconds > 0 ? dt / Float(s.fadeSeconds) : 1
        presence = faceVisible ? min(1, presence + step) : max(0, presence - step)
        if presence == 0 && !faceVisible {
            lastRig = nil
            lastLandmarks = []
            skinReference = nil
        }

        // 4) 변형·피부·부위 색 계획
        var ops: [WarpOp] = []
        var skin: SkinPlan?
        var features: FeatureColorPlan?
        if s.correctionEnabled, let rig = lastRig {
            ops = WarpPlanner.plan(rig: rig, params: s.params, strength: presence, tuning: s.tuning)
            skin = SkinPlanner.plan(rig: rig, params: s.params, strength: presence, tuning: s.skinTuning)
            if skin != nil {
                // 목·높은 이마 구역의 피부색 관문 기준 (D-015). 볼에서 재고 프레임 사이 평활
                if let sampled = SkinReferenceSampler.sample(pixelBuffer, rig: rig) {
                    skinReference = skinReference.map { $0.blended(toward: sampled, amount: 0.2) } ?? sampled
                }
                skin?.reference = skinReference
            }
            features = FeatureColorPlanner.plan(rig: rig, params: s.params, strength: presence, tuning: s.featureTuning)
        }
        timings.rigMs = (clock.now - rigStart).milliseconds

        // 5) Metal: 피부 준비(1/4 해상도) + 변형·피부·부위 색 적용, 명령 버퍼 하나
        let (output, gpuTiming) = try renderer.render(pixelBuffer, ops: ops, skin: skin, features: features)
        timings.gpuMs = gpuTiming.gpuMs
        timings.warpWallMs = gpuTiming.wallMs
        timings.totalMs = (clock.now - frameStart).milliseconds

        metrics.record(timings, frameTime: time)
        return FrameResult(output: output, rig: lastRig, landmarks: lastLandmarks,
                           timings: timings, presence: presence)
    }
}

extension Duration {
    var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
