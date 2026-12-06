// 슬라이더 값 + 얼굴 리그 → 변형 연산 목록 (설계 4.2).
//
// 연산은 세 종류다.
//   - move:  중심 근처 내용을 vector 만큼 옮긴다. 여러 move 는 가중 평균으로 합쳐
//            연산이 촘촘해도 이동량이 겹쳐 커지지 않는다 (윤곽: 얼굴 폭·턱선·턱 길이).
//   - scale: 중심 기준 확대·축소 (눈, 입).
//   - shift: move 와 같은 이동이지만 가중 평균에 섞지 않고 하나씩 차례로 적용한다 (입꼬리).
//            윤곽 move 와 반대 방향일 때 평균하면 짧은 거리에서 방향이 뒤집혀 압축이 커진다 (D-009).
// 모두 반경 밖에서는 정확히 0 이라 배경은 바뀌지 않는다.

import simd

/// 보정 슬라이더. 0 이 원본. 피부 보정(skinSmooth)만 0 ~ 1, 나머지는 -1 ~ 1.
public struct BeautyParams: Sendable, Equatable, Codable {
    // MARK: 형태 (변형)
    /// 음수: 얼굴을 좁게, 양수: 넓게.
    public var faceWidth: Float = 0
    /// 양수: 턱을 길게(아래로), 음수: 짧게.
    public var chinLength: Float = 0
    /// 양수: 아래턱을 턱 끝 쪽으로 모아 갸름하게(V라인), 음수: 넓게.
    public var jawline: Float = 0
    /// 양수: 눈을 크게, 음수: 작게.
    public var eyeSize: Float = 0
    /// 양수: 입꼬리를 바깥으로(입 폭 넓게), 음수: 좁게.
    public var mouthWidth: Float = 0
    /// 양수: 입 전체를 크게, 음수: 작게.
    public var mouthSize: Float = 0

    // MARK: 피부 (얼굴 마스크 안에서만)
    /// 0 ~ 1. 가장자리 보존 스무딩 세기.
    public var skinSmooth: Float = 0
    /// 양수: 밝게, 음수: 어둡게.
    public var skinBrightness: Float = 0
    /// 양수: 따뜻하게(노랑·주황 쪽), 음수: 차갑게.
    public var skinTone: Float = 0
    /// 양수: 혈색을 더한다, 음수: 붉은기를 줄인다.
    public var skinRedness: Float = 0

    public init(faceWidth: Float = 0, chinLength: Float = 0, jawline: Float = 0, eyeSize: Float = 0,
                mouthWidth: Float = 0, mouthSize: Float = 0,
                skinSmooth: Float = 0, skinBrightness: Float = 0, skinTone: Float = 0, skinRedness: Float = 0) {
        self.faceWidth = faceWidth
        self.chinLength = chinLength
        self.jawline = jawline
        self.eyeSize = eyeSize
        self.mouthWidth = mouthWidth
        self.mouthSize = mouthSize
        self.skinSmooth = skinSmooth
        self.skinBrightness = skinBrightness
        self.skinTone = skinTone
        self.skinRedness = skinRedness
    }

    public var isShapeIdentity: Bool {
        faceWidth == 0 && chinLength == 0 && jawline == 0 && eyeSize == 0 && mouthWidth == 0 && mouthSize == 0
    }

    public var isSkinIdentity: Bool {
        skinSmooth == 0 && skinBrightness == 0 && skinTone == 0 && skinRedness == 0
    }

    public var isIdentity: Bool { isShapeIdentity && isSkinIdentity }
}

/// 세기·반경 조율값. 길이는 모두 눈 사이 거리(iod)에 대한 비율.
public struct WarpTuning: Sendable, Equatable {
    /// 얼굴 폭 ±1 에서 볼 윤곽점의 최대 이동량.
    public var maxContourMove: Float = 0.10
    /// 윤곽점 연산의 영향 반경.
    public var contourRadius: Float = 0.50
    /// 턱 길이 ±1 에서 턱 끝의 최대 이동량.
    public var maxChinMove: Float = 0.12
    /// 턱 끝 주변 연산의 영향 반경. 작게 잡아 입술이 같이 끌려가지 않게 한다.
    public var chinRadius: Float = 0.40
    /// 턱선 ±1 에서 아래턱 윤곽점의 최대 이동량.
    public var maxJawMove: Float = 0.08
    /// 한 윤곽점 연산의 이동량 상한 (반경 대비). 여러 슬라이더를 함께 올려도 접히지 않게.
    public var maxMoveToRadius: Float = 0.40
    /// 눈 크기 +1 에서 눈 중심 배율 증가분 (0.22 → ×1.22).
    public var maxEyeScale: Float = 0.22
    /// 눈 연산의 영향 반경.
    public var eyeRadius: Float = 0.40
    /// 입 폭 ±1 에서 입꼬리 이동량.
    public var maxMouthMove: Float = 0.06
    /// 입꼬리 연산의 영향 반경. 두 입꼬리 연산이 서로 겹치지 않을 만큼.
    public var mouthCornerRadius: Float = 0.28
    /// 입 크기 +1 에서 배율 증가분.
    public var maxMouthScale: Float = 0.15
    /// 입 크기 연산의 반경 = 입 반폭 × 이 값 (최소 0.3 iod).
    public var mouthScaleRadiusRatio: Float = 1.7
    /// |yaw| 가 start 부터 줄기 시작해 end 에서 보정이 0 이 된다.
    public var yawFadeStart: Float = 0.35
    public var yawFadeEnd: Float = 0.65

    public init() {}
}

public struct WarpOp: Sendable, Equatable {
    public enum Kind: UInt32, Sendable {
        /// 가중 평균으로 합쳐지는 이동 (윤곽)
        case move = 0
        /// 확대·축소. vector = (배율, 0)
        case scale = 1
        /// 차례로 적용하는 단독 이동 (입꼬리)
        case shift = 2
        /// 차례로 적용하는 연산인가 (scale, shift)
        public var isSequential: Bool { self != .move }
    }
    public var kind: Kind
    public var center: Vec2
    public var radius: Float
    /// move·shift: 이동 벡터(픽셀). scale: (배율, 0).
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
        guard strength > 0, !params.isShapeIdentity else { return [] }

        let yawFade = 1 - smoothstep(tuning.yawFadeStart, tuning.yawFadeEnd, abs(rig.yaw))
        let gain = strength * yawFade
        guard gain > 0 else { return [] }

        func slider(_ v: Float) -> Float { max(-1, min(1, v)) }
        var ops: [WarpOp] = []
        let iod = rig.iod

        // 눈 크기
        let eyeFactor = 1 + slider(params.eyeSize) * tuning.maxEyeScale * gain
        if abs(eyeFactor - 1) > 1e-3 {
            for eye in [rig.leftEye, rig.rightEye] {
                ops.append(WarpOp(kind: .scale, center: eye.center, radius: tuning.eyeRadius * iod,
                                  vector: Vec2(eyeFactor, 0)))
            }
        }

        // 입 크기·폭
        if let mouth = rig.mouth {
            let mouthFactor = 1 + slider(params.mouthSize) * tuning.maxMouthScale * gain
            if abs(mouthFactor - 1) > 1e-3 {
                let radius = max(tuning.mouthScaleRadiusRatio * mouth.halfWidth, 0.3 * iod)
                ops.append(WarpOp(kind: .scale, center: mouth.center, radius: radius,
                                  vector: Vec2(mouthFactor, 0)))
            }
            let cornerMove = slider(params.mouthWidth) * tuning.maxMouthMove * iod * gain
            if abs(cornerMove) > 0.05 {
                let radius = tuning.mouthCornerRadius * iod
                ops.append(WarpOp(kind: .shift, center: mouth.leftCorner, radius: radius,
                                  vector: -rig.eyeAxis * cornerMove))
                ops.append(WarpOp(kind: .shift, center: mouth.rightCorner, radius: radius,
                                  vector: rig.eyeAxis * cornerMove))
            }
        }

        // 윤곽: 얼굴 폭·턱선·턱 길이를 윤곽점 하나당 연산 하나로 합친다.
        // (같은 자리에 연산을 따로 두면 move 합성이 가중 평균이라 서로 효과를 깎는다)
        let inward = -slider(params.faceWidth) // +1 = 최대로 좁힘
        let jaw = slider(params.jawline)       // +1 = 최대로 갸름
        let chin = slider(params.chinLength)   // +1 = 최대로 길게
        if inward != 0 || jaw != 0 || chin != 0 {
            let chinDepth = max(simd_dot(rig.chin - rig.eyeMid, rig.downAxis), 1)
            let sides = rig.sideWidths
            let averageSide = max((sides.left + sides.right) / 2, 1)
            for point in rig.contour {
                // t: 눈높이 0 → 턱 끝 1
                let t = simd_dot(point - rig.eyeMid, rig.downAxis) / chinDepth
                let lateral = simd_dot(point - rig.eyeMid, rig.eyeAxis)
                // 고개를 돌려 덜 보이는 쪽은 약하게
                let visibility = max(0, min(1, (lateral < 0 ? sides.left : sides.right) / averageSide))
                let towardCenter = lateral < 0 ? rig.eyeAxis : -rig.eyeAxis

                // 얼굴 폭: 눈높이 아래에서 시작해 턱 끝 직전에서 사라지는 띠 (턱 끝은 움직이지 않는다)
                let widthBand = smoothstep(0.0, 0.3, t) * (1 - smoothstep(0.75, 1.0, t))
                // 턱선: 턱 모서리(아래턱 옆면) 띠. 턱 끝 직전에서 사라진다
                let jawBand = smoothstep(0.4, 0.65, t) * (1 - smoothstep(0.8, 0.97, t))
                // 턱 길이: 턱 끝 근처만
                let chinBand = smoothstep(0.82, 0.97, t)

                var vector = towardCenter * (inward * tuning.maxContourMove * widthBand
                                             + jaw * tuning.maxJawMove * jawBand) * visibility
                vector += rig.downAxis * (chin * tuning.maxChinMove * chinBand)
                vector *= iod * gain

                let radius = (tuning.contourRadius + (tuning.chinRadius - tuning.contourRadius) * chinBand) * iod
                let length = simd_length(vector)
                guard length > 0.05 else { continue }
                let limit = tuning.maxMoveToRadius * radius
                if length > limit { vector *= limit / length }
                ops.append(WarpOp(kind: .move, center: point, radius: radius, vector: vector))
            }
        }
        return ops
    }
}
