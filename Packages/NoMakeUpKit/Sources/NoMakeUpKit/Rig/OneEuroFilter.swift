// One-Euro 필터: 정지 시에는 떨림을 강하게 누르고, 움직일 때는 지연을 줄인다.
// Casiez, Roussel, Vogel (CHI 2012). 속도를 "눈 사이 거리 / 초" 로 정규화해
// 카메라와의 거리에 상관없이 같은 매개변수가 같은 느낌을 내게 했다.

import simd

public struct OneEuroParams: Sendable, Equatable, Codable {
    /// 정지 상태의 차단 주파수(Hz). 낮을수록 떨림이 적고 느리게 따라온다.
    public var minCutoff: Float = 1.0
    /// 속도에 따른 차단 주파수 증가량. 높을수록 빠른 움직임에 덜 늦는다.
    public var beta: Float = 1.5
    /// 속도 추정용 차단 주파수(Hz).
    public var derivativeCutoff: Float = 1.0

    public init(minCutoff: Float = 1.0, beta: Float = 1.5, derivativeCutoff: Float = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }
}

struct OneEuroFilter2D {
    private var previous: Vec2?
    private var derivative = Vec2.zero
    private var previousTime: Double = 0

    /// - Parameters:
    ///   - time: 초 단위 타임스탬프 (단조 증가)
    ///   - scale: 속도 정규화 단위 (픽셀). 보통 눈 사이 거리.
    mutating func filter(_ value: Vec2, time: Double, params: OneEuroParams, scale: Float) -> Vec2 {
        guard let previous else {
            self.previous = value
            previousTime = time
            return value
        }
        let dt = Float(max(time - previousTime, 1e-3))
        previousTime = time

        let rawDerivative = (value - previous) / dt
        derivative += Self.alpha(cutoff: params.derivativeCutoff, dt: dt) * (rawDerivative - derivative)

        let speed = simd_length(derivative) / max(scale, 1e-3)
        let cutoff = params.minCutoff + params.beta * speed
        let filtered = previous + Self.alpha(cutoff: cutoff, dt: dt) * (value - previous)
        self.previous = filtered
        return filtered
    }

    static func alpha(cutoff: Float, dt: Float) -> Float {
        let tau = 1 / (2 * Float.pi * max(cutoff, 1e-4))
        return 1 / (1 + tau / dt)
    }
}

/// 부위별 점마다 One-Euro 필터를 건다. 처리 큐 하나에서만 쓴다.
public final class LandmarkSmoother {
    public var params: OneEuroParams
    /// 프레임 간격이 이보다 벌어지면 (얼굴을 놓쳤다 다시 찾음 등) 필터를 새로 시작한다.
    public var resetGap: Double = 0.5

    private var filters: [LandmarkRegion: [OneEuroFilter2D]] = [:]
    private var lastTime: Double?

    public init(params: OneEuroParams = OneEuroParams()) {
        self.params = params
    }

    public func reset() {
        filters.removeAll()
        lastTime = nil
    }

    public func smooth(_ raw: RawLandmarks, time: Double, scale: Float) -> RawLandmarks {
        if let lastTime, time - lastTime > resetGap || time < lastTime { filters.removeAll() }
        lastTime = time

        var output = raw
        for (region, points) in raw.regions {
            var regionFilters = filters[region] ?? []
            if regionFilters.count != points.count {
                regionFilters = Array(repeating: OneEuroFilter2D(), count: points.count)
            }
            var smoothed = points
            for i in points.indices {
                smoothed[i] = regionFilters[i].filter(points[i], time: time, params: params, scale: scale)
            }
            filters[region] = regionFilters
            output.regions[region] = smoothed
        }
        return output
    }
}
