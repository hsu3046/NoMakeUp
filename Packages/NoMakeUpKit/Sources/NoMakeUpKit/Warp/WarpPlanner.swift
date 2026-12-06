// 슬라이더 값 + 얼굴 리그 → 변형 연산 목록 (설계 4.2).
//
// 연산은 두 종류뿐이다.
//   - move:  중심 근처 내용을 vector 만큼 옮긴다. 여러 move 는 가중 평균으로 합쳐
//            연산이 촘촘해도 이동량이 겹쳐 커지지 않는다.
//   - scale: 중심 기준 확대·축소 (눈).
// 모두 반경 밖에서는 정확히 0 이라 배경은 바뀌지 않는다.

import simd

/// 보정 슬라이더. 0 이 원본, -1 ~ 1.
public struct BeautyParams: Sendable, Equatable, Codable {
    /// 음수: 얼굴을 좁게, 양수: 넓게.
    public var faceWidth: Float = 0
    /// 양수: 눈을 크게, 음수: 작게.
    public var eyeSize: Float = 0

    public init(faceWidth: Float = 0, eyeSize: Float = 0) {
        self.faceWidth = faceWidth
        self.eyeSize = eyeSize
    }

    public var isIdentity: Bool { faceWidth == 0 && eyeSize == 0 }
}

/// 세기·반경 조율값. 모두 눈 사이 거리(iod)에 대한 비율.
public struct WarpTuning: Sendable, Equatable {
    /// 슬라이더 ±1 에서 윤곽점의 최대 이동량.
    public var maxContourMove: Float = 0.10
    /// 윤곽점 연산의 영향 반경.
    public var contourRadius: Float = 0.50
    /// 슬라이더 +1 에서 눈 중심 배율 증가분 (0.22 → ×1.22).
    public var maxEyeScale: Float = 0.22
    /// 눈 연산의 영향 반경.
    public var eyeRadius: Float = 0.40
    /// |yaw| 가 start 부터 줄기 시작해 end 에서 보정이 0 이 된다.
    public var yawFadeStart: Float = 0.35
    public var yawFadeEnd: Float = 0.65

    public init() {}
}

public struct WarpOp: Sendable, Equatable {
    public enum Kind: UInt32, Sendable { case move = 0, scale = 1 }
    public var kind: Kind
    public var center: Vec2
    public var radius: Float
    /// move: 이동 벡터(픽셀). scale: (배율, 0).
    public var vector: Vec2

    public init(kind: Kind, center: Vec2, radius: Float, vector: Vec2) {
        self.kind = kind
        self.center = center
        self.radius = radius
        self.vector = vector
    }
}

public enum WarpPlanner {
    /// - Parameter strength: 0~1. 얼굴을 놓쳤다 찾을 때 서서히 넣고 빼는 데 쓴다.
    public static func plan(rig: FaceRig, params: BeautyParams, strength: Float = 1,
                            tuning: WarpTuning = WarpTuning()) -> [WarpOp] {
        let strength = clamp01(strength)
        guard strength > 0, !params.isIdentity else { return [] }

        let yawFade = 1 - smoothstep(tuning.yawFadeStart, tuning.yawFadeEnd, abs(rig.yaw))
        let gain = strength * yawFade
        guard gain > 0 else { return [] }

        var ops: [WarpOp] = []
        let iod = rig.iod

        // 눈 크기
        let eyeFactor = 1 + max(-1, min(1, params.eyeSize)) * tuning.maxEyeScale * gain
        if abs(eyeFactor - 1) > 1e-3 {
            for eye in [rig.leftEye, rig.rightEye] {
                ops.append(WarpOp(kind: .scale, center: eye.center, radius: tuning.eyeRadius * iod,
                                  vector: Vec2(eyeFactor, 0)))
            }
        }

        // 얼굴 폭: 볼 구간 윤곽점을 얼굴 중심선 쪽(또는 바깥쪽)으로
        let inward = -max(-1, min(1, params.faceWidth)) // +1 = 최대로 좁힘
        if inward != 0 {
            let chinDepth = max(simd_dot(rig.chin - rig.eyeMid, rig.downAxis), 1)
            let sides = rig.sideWidths
            let averageSide = max((sides.left + sides.right) / 2, 1)
            for point in rig.contour {
                let t = simd_dot(point - rig.eyeMid, rig.downAxis) / chinDepth
                // 눈높이 아래에서 시작해 턱 끝 직전에서 사라지는 띠 (턱 끝은 움직이지 않는다)
                let band = smoothstep(0.0, 0.3, t) * (1 - smoothstep(0.75, 1.0, t))
                let lateral = simd_dot(point - rig.eyeMid, rig.eyeAxis)
                // 고개를 돌려 덜 보이는 쪽은 약하게
                let visibility = min(1, (lateral < 0 ? sides.left : sides.right) / averageSide)
                let amount = inward * tuning.maxContourMove * iod * band * max(visibility, 0) * gain
                guard abs(amount) > 0.05 else { continue }
                let towardCenter = lateral < 0 ? rig.eyeAxis : -rig.eyeAxis
                ops.append(WarpOp(kind: .move, center: point, radius: tuning.contourRadius * iod,
                                  vector: towardCenter * amount))
            }
        }
        return ops
    }
}
