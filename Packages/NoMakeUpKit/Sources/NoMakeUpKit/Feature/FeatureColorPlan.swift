// 부위 색 계획: 입술 혈색·채도, 눈(눈동자+흰자위) 밝기 (설계 4.5).
//
// 피부 마스크와 달리 경계가 가늘어 1/4 해상도로 만들면 색이 주변 피부로 번진다.
// 그래서 변형 커널이 입술·눈을 감싸는 작은 사각형 안의 픽셀에서만 다각형 거리를 직접 계산한다 (전체 해상도).
// 좌표는 원본(변형 전) 좌표 — 변형 커널이 구한 원본 좌표 p 에서 판정하므로 눈·입 크기 변형과 맞는다.
//
// lipMask(at:)·eyeMask(at:)·FeatureColor 는 셰이더(FeatureShaderSource)와 같은 수식의 CPU 기준 구현이다.

import simd

public struct FeatureColorTuning: Sendable, Equatable {
    /// 입술 가장자리 전이 폭 (iod 비율). 윤곽선을 가운데에 두고 안팎으로 절반씩 —
    /// Vision 의 입술 윤곽은 실제 입술 경계와 몇 픽셀씩 어긋나므로 경계가 선으로 보이지 않게 한다.
    public var lipFeather: Float = 0.035
    /// 눈 윤곽 안쪽으로 줄이는 폭.
    public var eyeFeather: Float = 0.015

    public init() {}
}

public struct FeatureColorPlan: Sendable {
    /// -1 ~ 1 (세기 반영). 0 이면 입술은 건드리지 않는다.
    public var lipAmount: Float
    public var eyeAmount: Float
    public var outerLips: [Vec2]
    /// 입 안쪽 (빼는 영역). 비어 있을 수 있다.
    public var innerLips: [Vec2]
    public var leftEye: [Vec2]
    public var rightEye: [Vec2]
    public var lipFeather: Float
    public var eyeFeather: Float
    /// 이 사각형 밖은 마스크 0 (min > max 면 빈 영역).
    public var lipBounds: (min: Vec2, max: Vec2)
    public var eyeBounds: (min: Vec2, max: Vec2)

    static let emptyBounds = (min: Vec2(1, 1), max: Vec2(0, 0))
}

public enum FeatureColorPlanner {
    public static func plan(rig: FaceRig, params: BeautyParams, strength: Float = 1,
                            tuning: FeatureColorTuning = FeatureColorTuning()) -> FeatureColorPlan? {
        let strength = clamp01(strength)
        guard strength > 0, !params.isFeatureColorIdentity else { return nil }
        func slider(_ v: Float) -> Float { max(-1, min(1, v)) }
        func bounds(_ shapes: [[Vec2]]) -> (min: Vec2, max: Vec2) {
            let points = shapes.filter { $0.count >= 3 }.flatMap { $0 }
            guard !points.isEmpty else { return FeatureColorPlan.emptyBounds }
            return (points.reduce(points[0], simd_min), points.reduce(points[0], simd_max))
        }
        func expand(_ b: (min: Vec2, max: Vec2), by m: Float) -> (min: Vec2, max: Vec2) {
            b.min.x > b.max.x ? b : (b.min - m, b.max + m)
        }
        let outer = rig.mouth?.outline ?? []
        let lipAmount = outer.count >= 3 ? slider(params.lipColor) * strength : 0
        let eyeAmount = slider(params.eyeBrightness) * strength
        guard lipAmount != 0 || eyeAmount != 0 else { return nil }
        return FeatureColorPlan(
            lipAmount: lipAmount, eyeAmount: eyeAmount,
            outerLips: outer, innerLips: rig.mouth?.innerOutline ?? [],
            leftEye: rig.leftEye.outline, rightEye: rig.rightEye.outline,
            lipFeather: tuning.lipFeather * rig.iod, eyeFeather: tuning.eyeFeather * rig.iod,
            lipBounds: lipAmount != 0 ? expand(bounds([outer]), by: tuning.lipFeather * rig.iod / 2) : FeatureColorPlan.emptyBounds,
            eyeBounds: eyeAmount != 0 ? bounds([rig.leftEye.outline, rig.rightEye.outline]) : FeatureColorPlan.emptyBounds)
    }
}

// MARK: - CPU 기준 구현 (셰이더와 같은 수식)

extension FeatureColorPlan {
    /// 입술 마스크: 바깥 입술 안쪽 − 입 안쪽. 0~1. 두 윤곽선 위에서 0.5 (안팎으로 feather/2 씩 전이).
    public func lipMask(at p: Vec2) -> Float {
        guard outerLips.count >= 3, all(p .>= lipBounds.min), all(p .<= lipBounds.max) else { return 0 }
        let h = lipFeather / 2
        var m = smoothstep(-h, h, -SkinGeometry.signedDistance(p, polygon: outerLips))
        if m > 0, innerLips.count >= 3 {
            m *= smoothstep(-h, h, SkinGeometry.signedDistance(p, polygon: innerLips))
        }
        return m
    }

    /// 눈 마스크: 두 눈 윤곽 안쪽. 0~1.
    public func eyeMask(at p: Vec2) -> Float {
        guard all(p .>= eyeBounds.min), all(p .<= eyeBounds.max) else { return 0 }
        var m: Float = 0
        for eye in [leftEye, rightEye] where eye.count >= 3 {
            m = max(m, smoothstep(0, eyeFeather, -SkinGeometry.signedDistance(p, polygon: eye)))
        }
        return m
    }
}

public enum FeatureColor {
    /// 입술: 색상(YCbCr 색차 각도)은 본인 입술 그대로 두고
    ///  + (진하게): 주로 어둡게 (Y −12%), 채도는 바이브런스처럼 — 옅은 입술만 올리고 이미 진한 입술은 거의 그대로
    ///  − (연하게): 채도를 절반까지 줄이고 조금 밝게
    /// 채도만 올리면 이미 채도가 높은 입술이 형광 주황으로 떠 보였다 (사용자 피드백 2회).
    public static func lip(_ rgb: SIMD3<Float>, mask m: Float, amount s: Float) -> SIMD3<Float> {
        let c = simd_max(rgb, .zero)
        let k = s * m
        let y0 = simd_dot(c, SIMD3(0.299, 0.587, 0.114))
        let cb0 = (c.z - y0) * 0.564
        let cr0 = (c.x - y0) * 0.713
        let gain: Float
        let y: Float
        if k > 0 {
            let chroma = (cb0 * cb0 + cr0 * cr0).squareRoot()
            gain = 1 + 0.35 * k * max(0, 1 - chroma / 0.25)
            y = y0 * (1 - 0.12 * k)
        } else {
            gain = 1 + 0.5 * k
            y = y0 * (1 - 0.04 * k)
        }
        return fromYCbCr(y, cb0 * gain, cr0 * gain)
    }

    /// 눈: 감마로 밝게/어둡게 (검정 동공·흰자 끝은 그대로, 중간 밝기가 움직인다).
    public static func eye(_ rgb: SIMD3<Float>, mask m: Float, amount s: Float) -> SIMD3<Float> {
        let c = simd_max(rgb, .zero)
        let g = exp2(-0.6 * s * m)
        return simd_clamp(SIMD3(pow(c.x, g), pow(c.y, g), pow(c.z, g)), .zero, SIMD3(repeating: 1))
    }

    static func fromYCbCr(_ y: Float, _ cb: Float, _ cr: Float) -> SIMD3<Float> {
        let r = y + 1.403 * cr
        let b = y + 1.773 * cb
        let g = (y - 0.299 * r - 0.114 * b) / 0.587
        return simd_clamp(SIMD3(r, g, b), .zero, SIMD3(repeating: 1))
    }
}
