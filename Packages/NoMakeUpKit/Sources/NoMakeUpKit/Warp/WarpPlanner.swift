// 슬라이더 값 + 얼굴 리그 → 변형 연산 목록 (설계 4.2).
//
// 연산은 세 종류다.
//   - move:  중심 근처 내용을 vector 만큼 옮긴다. 여러 move 는 가중 평균으로 합쳐
//            연산이 촘촘해도 이동량이 겹쳐 커지지 않는다 (윤곽: 얼굴 폭·턱선·턱 길이).
//   - scale: 중심 기준 확대·축소 (얼굴 전체, 눈, 입).
//   - shift: move 와 같은 이동이지만 가중 평균에 섞지 않고 하나씩 차례로 적용한다 (입꼬리, 콧볼, 코끝).
//            윤곽 move 와 반대 방향일 때 평균하면 짧은 거리에서 방향이 뒤집혀 압축이 커진다 (D-009).
// 모두 반경 밖에서는 정확히 0 이라 배경은 바뀌지 않는다.

import simd

/// 보정 슬라이더. 0 이 원본. 피부 보정(skinSmooth)만 0 ~ 1, 나머지는 -1 ~ 1.
/// 프리셋으로 저장된다. 저장본에 없는 값(나중에 추가된 슬라이더)은 0 으로 읽는다.
public struct BeautyParams: Sendable, Equatable, Codable {
    // MARK: 형태 (변형)
    /// 음수: 얼굴 전체(이목구비 포함)를 작게, 양수: 크게.
    public var faceSize: Float = 0
    /// 음수: 얼굴을 좁게, 양수: 넓게.
    public var faceWidth: Float = 0
    /// 양수: 턱을 길게(아래로), 음수: 짧게.
    public var chinLength: Float = 0
    /// 음수: 턱 모서리를 안으로 넣고 모서리~턱 끝을 곧게 펴 갸름하게 (각은 살린다),
    /// 양수: 턱 모서리를 밖으로 (각진 넓은 턱). 턱 끝 폭은 어느 쪽이든 그대로다.
    public var jawline: Float = 0
    /// 양수: 눈을 크게, 음수: 작게.
    public var eyeSize: Float = 0
    /// 음수: 콧볼을 중심선 쪽으로 (코 폭 좁게), 양수: 넓게.
    public var noseWidth: Float = 0
    /// 음수: 코끝을 위로 (코 짧게), 양수: 아래로 (길게).
    public var noseLength: Float = 0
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

    // MARK: 부위 색 (입술·눈 윤곽 안에서만)
    /// 양수: 입술 혈색·채도를 진하게, 음수: 연하게. 입 안쪽(이)은 빠진다.
    public var lipColor: Float = 0
    /// 양수: 눈(눈동자+흰자위)을 밝게, 음수: 어둡게.
    public var eyeBrightness: Float = 0

    public init(faceSize: Float = 0, faceWidth: Float = 0, chinLength: Float = 0, jawline: Float = 0, eyeSize: Float = 0,
                noseWidth: Float = 0, noseLength: Float = 0, mouthWidth: Float = 0, mouthSize: Float = 0,
                skinSmooth: Float = 0, skinBrightness: Float = 0, skinTone: Float = 0, skinRedness: Float = 0,
                lipColor: Float = 0, eyeBrightness: Float = 0) {
        self.faceSize = faceSize
        self.faceWidth = faceWidth
        self.chinLength = chinLength
        self.jawline = jawline
        self.eyeSize = eyeSize
        self.noseWidth = noseWidth
        self.noseLength = noseLength
        self.mouthWidth = mouthWidth
        self.mouthSize = mouthSize
        self.skinSmooth = skinSmooth
        self.skinBrightness = skinBrightness
        self.skinTone = skinTone
        self.skinRedness = skinRedness
        self.lipColor = lipColor
        self.eyeBrightness = eyeBrightness
    }

    /// 저장본에 없는 키는 0 (기본값) 으로 읽는다. 슬라이더를 추가해도 예전 프리셋이 깨지지 않는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) throws -> Float { try c.decodeIfPresent(Float.self, forKey: key) ?? 0 }
        self.init(
            faceSize: try value(.faceSize), faceWidth: try value(.faceWidth), chinLength: try value(.chinLength),
            jawline: try value(.jawline), eyeSize: try value(.eyeSize),
            noseWidth: try value(.noseWidth), noseLength: try value(.noseLength),
            mouthWidth: try value(.mouthWidth), mouthSize: try value(.mouthSize),
            skinSmooth: try value(.skinSmooth), skinBrightness: try value(.skinBrightness),
            skinTone: try value(.skinTone), skinRedness: try value(.skinRedness),
            lipColor: try value(.lipColor), eyeBrightness: try value(.eyeBrightness))
    }

    public var isShapeIdentity: Bool {
        faceSize == 0 && faceWidth == 0 && chinLength == 0 && jawline == 0 && eyeSize == 0
            && noseWidth == 0 && noseLength == 0 && mouthWidth == 0 && mouthSize == 0
    }

    public var isSkinIdentity: Bool {
        skinSmooth == 0 && skinBrightness == 0 && skinTone == 0 && skinRedness == 0
    }

    public var isFeatureColorIdentity: Bool { lipColor == 0 && eyeBrightness == 0 }

    public var isIdentity: Bool { isShapeIdentity && isSkinIdentity && isFeatureColorIdentity }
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
    /// 턱선 ±1 에서 턱 모서리의 이동량.
    public var maxJawCornerMove: Float = 0.07
    /// 턱 모서리·턱 끝 옆 점의 깊이 (눈높이 0 → 턱 끝 1). 둘 사이 윤곽을 곧게 편다.
    public var jawCornerDepth: Float = 0.62
    public var jawChinDepth: Float = 0.93
    /// 얼굴 크기 ±1 에서 배율 변화 (0.10 → ×0.90 ~ ×1.10).
    public var maxFaceScale: Float = 0.10
    /// 얼굴 크기 연산의 반경. 얼굴(이마~턱)을 넉넉히 덮어야 얼굴이 고르게 줄고 는다.
    public var faceScaleRadius: Float = 2.2
    /// 얼굴 크기의 중심: 추정 이마 꼭대기(눈높이 위 이만큼)와 턱 끝의 가운데.
    public var foreheadHeight: Float = 0.75
    /// 한 윤곽점 연산의 이동량 상한 (반경 대비). 여러 슬라이더를 함께 올려도 접히지 않게.
    public var maxMoveToRadius: Float = 0.40
    /// 눈 크기 +1 에서 눈 중심 배율 증가분 (0.22 → ×1.22).
    public var maxEyeScale: Float = 0.22
    /// 눈 연산의 영향 반경.
    public var eyeRadius: Float = 0.40
    /// 코 폭 ±1 에서 콧볼 이동량.
    public var maxNoseWidthMove: Float = 0.045
    /// 콧볼 연산의 반경. 두 콧볼 원이 가운데서 거의 겹치지 않을 만큼.
    public var noseWidthRadius: Float = 0.20
    /// 코 길이 ±1 에서 코끝 이동량.
    public var maxNoseLengthMove: Float = 0.05
    /// 코끝 연산의 세로 반경. 윗입술이 끌려가지 않을 만큼.
    public var noseLengthRadius: Float = 0.22
    /// 코끝 연산의 가로 반경 = 콧볼 반폭 × 이 값 (세로 반경 ~ 0.5 iod 로 제한).
    /// 콧볼이 코끝의 60% 이상 함께 움직이도록 (원이면 콧볼은 8% 만 움직여 코끝만 늘어났다).
    public var noseLengthWidthRatio: Float = 2.4
    /// 입 폭 ±1 에서 입꼬리 이동량.
    public var maxMouthMove: Float = 0.06
    /// 입꼬리 연산의 영향 반경. 두 입꼬리 연산이 서로 겹치지 않을 만큼.
    public var mouthCornerRadius: Float = 0.28
    /// 입 크기 +1 에서 배율 증가분.
    public var maxMouthScale: Float = 0.15
    /// 입 크기 연산의 반경 = 입 반폭 × 이 값 (최소 0.3 iod).
    public var mouthScaleRadiusRatio: Float = 1.7
    /// |yaw| 가 start 부터 줄기 시작해 end 에서 보정이 0 이 된다 (D-018).
    /// 실측상 0.35/0.65 는 약 12°~25° 라 30° 에서 보정이 꺼졌다. 30°(≈0.8) 에서도 턱선 점은 얼굴을 따라가고
    /// 끝까지 올려도 일그러짐이 안 보여, 완전한 옆얼굴(≈1)에서만 끄는 안전장치로 둔다.
    public var yawFadeStart: Float = 0.95
    public var yawFadeEnd: Float = 1.0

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
    /// 차례로 적용하는 연산의 타원 영향 범위 (기본 0 = 원).
    /// 단위 가로축 e 와 가로 반경 rx 에 대해 e·√(1 − (radius/rx)²). 이때 u² = (|d|² − (d·stretch)²) / radius²
    /// 이라 e 방향 반경은 rx, 수직 방향 반경은 radius 가 된다.
    public var stretch: Vec2

    public init(kind: Kind, center: Vec2, radius: Float, vector: Vec2, stretch: Vec2 = .zero) {
        self.kind = kind
        self.center = center
        self.radius = radius
        self.vector = vector
        self.stretch = stretch
    }

    /// 가로축 axis(단위), 가로 반경 rx, 세로 반경 ry 인 타원 shift.
    public static func ellipticShift(center: Vec2, axis: Vec2, rx: Float, ry: Float, vector: Vec2) -> WarpOp {
        let rx = max(rx, ry)
        return WarpOp(kind: .shift, center: center, radius: ry, vector: vector,
                      stretch: axis * (1 - (ry * ry) / (rx * rx)).squareRoot())
    }

    /// 영향 범위의 가장 긴 반경 (바깥 사각형 계산용).
    public var outerRadius: Float {
        radius / max(1 - simd_length_squared(stretch), 1e-6).squareRoot()
    }
}

public enum WarpPlanner {
    /// 고개 돌림에 따른 형태 보정 배율 (1 = 그대로, 0 = 끔). HUD 표시도 이 함수를 쓴다.
    public static func yawGain(_ yaw: Float, tuning: WarpTuning = WarpTuning()) -> Float {
        let a = abs(yaw)
        // 시작 ≥ 끝 (슬라이더로 맞붙인 경우) 은 계단: 0 으로 나누지 않는다
        guard tuning.yawFadeEnd > tuning.yawFadeStart + 1e-4 else { return a < tuning.yawFadeStart ? 1 : 0 }
        return 1 - smoothstep(tuning.yawFadeStart, tuning.yawFadeEnd, a)
    }

    /// - Parameter strength: 0~1. 얼굴을 놓쳤다 찾을 때 서서히 넣고 빼는 데 쓴다.
    public static func plan(rig: FaceRig, params: BeautyParams, strength: Float = 1,
                            tuning: WarpTuning = WarpTuning()) -> [WarpOp] {
        let strength = clamp01(strength)
        guard strength > 0, !params.isShapeIdentity else { return [] }

        let gain = strength * yawGain(rig.yaw, tuning: tuning)
        guard gain > 0 else { return [] }

        func slider(_ v: Float) -> Float { max(-1, min(1, v)) }
        var ops: [WarpOp] = []
        let iod = rig.iod
        let chinDepth = max(simd_dot(rig.chin - rig.eyeMid, rig.downAxis), 1)

        // 얼굴 전체 크기: 차례로 적용하는 연산 중 맨 앞.
        // 역방향 매핑에서 먼저 되돌려야 뒤 연산들이 원래 랜드마크 자리에서 계산된다.
        let faceFactor = 1 + slider(params.faceSize) * tuning.maxFaceScale * gain
        if abs(faceFactor - 1) > 1e-3 {
            let center = rig.eyeMid + rig.downAxis * ((chinDepth - tuning.foreheadHeight * iod) / 2)
            ops.append(WarpOp(kind: .scale, center: center, radius: tuning.faceScaleRadius * iod,
                              vector: Vec2(faceFactor, 0)))
        }

        // 눈 크기
        let eyeFactor = 1 + slider(params.eyeSize) * tuning.maxEyeScale * gain
        if abs(eyeFactor - 1) > 1e-3 {
            for eye in [rig.leftEye, rig.rightEye] {
                ops.append(WarpOp(kind: .scale, center: eye.center, radius: tuning.eyeRadius * iod,
                                  vector: Vec2(eyeFactor, 0)))
            }
        }

        // 코: 길이(코끝 위아래) → 폭(콧볼 좌우), 모두 shift
        let noseLength = slider(params.noseLength) * tuning.maxNoseLengthMove * iod * gain
        if abs(noseLength) > 0.05 {
            // 좌우 중심은 두 콧볼의 가운데 (콧등 선의 끝은 코 가운데라는 보장이 없다), 높이는 코끝.
            // 가로로 넓은 타원이라 콧볼까지 함께 오르내리고, 세로 반경은 그대로라 윗입술은 거의 그대로다.
            let alaMid = (rig.noseLeft + rig.noseRight) / 2
            let center = alaMid + rig.downAxis * simd_dot(rig.noseTip - alaMid, rig.downAxis)
            let ry = tuning.noseLengthRadius * iod
            let alaHalf = abs(simd_dot(rig.noseRight - rig.noseLeft, rig.eyeAxis)) / 2
            let rx = min(max(ry, alaHalf * tuning.noseLengthWidthRatio), 0.5 * iod)
            ops.append(.ellipticShift(center: center, axis: rig.eyeAxis, rx: rx, ry: ry,
                                      vector: rig.downAxis * noseLength))
        }
        let alarMove = slider(params.noseWidth) * tuning.maxNoseWidthMove * iod * gain // 양수 = 바깥으로
        if abs(alarMove) > 0.05 {
            let radius = tuning.noseWidthRadius * iod
            ops.append(WarpOp(kind: .shift, center: rig.noseLeft, radius: radius, vector: -rig.eyeAxis * alarMove))
            ops.append(WarpOp(kind: .shift, center: rig.noseRight, radius: radius, vector: rig.eyeAxis * alarMove))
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
        let jaw = slider(params.jawline)       // -1 = 갸름, +1 = 넓게
        let chin = slider(params.chinLength)   // +1 = 최대로 길게
        if inward != 0 || jaw != 0 || chin != 0 {
            let jawShifts = jawLateralShifts(rig: rig, jaw: jaw, chinDepth: chinDepth, tuning: tuning)
            let sides = rig.sideWidths
            let averageSide = max((sides.left + sides.right) / 2, 1)
            for (index, point) in rig.contour.enumerated() {
                // t: 눈높이 0 → 턱 끝 1
                let t = simd_dot(point - rig.eyeMid, rig.downAxis) / chinDepth
                let lateral = simd_dot(point - rig.eyeMid, rig.eyeAxis)
                // 고개를 돌려 덜 보이는 쪽은 약하게
                let visibility = max(0, min(1, (lateral < 0 ? sides.left : sides.right) / averageSide))
                let towardCenter = lateral < 0 ? rig.eyeAxis : -rig.eyeAxis

                // 얼굴 폭: 눈높이 아래에서 시작해 턱 끝 직전에서 사라지는 띠 (턱 끝은 움직이지 않는다)
                let widthBand = smoothstep(0.0, 0.3, t) * (1 - smoothstep(0.75, 1.0, t))
                // 턱 길이: 턱 끝 근처만
                let chinBand = smoothstep(0.82, 0.97, t)

                var vector = towardCenter * (inward * tuning.maxContourMove * widthBand) * visibility
                vector += rig.downAxis * (chin * tuning.maxChinMove * chinBand)
                vector *= iod
                // 턱선: 픽셀 단위로 미리 계산한 가로 이동
                vector += rig.eyeAxis * (jawShifts[index] * visibility)
                vector *= gain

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

    /// 턱선: 윤곽점마다의 가로(눈 축 방향) 이동량, 픽셀. 양수 = 화면 오른쪽.
    ///
    /// 단순히 아래턱을 안으로 당기면 턱 끝으로 모이는 V 가 된다. 대신 각 쪽에서
    ///   G = 턱 모서리 (깊이 jawCornerDepth), C = 턱 끝 옆 (깊이 jawChinDepth)
    /// 를 잡고, G 를 안(−)·밖(+)으로 옮긴 G' 에서 C 까지 윤곽을 곧은 선(현)으로 편다.
    /// G 위쪽은 G 의 이동을 따라 서서히, C 아래(턱 끝)는 움직이지 않는다.
    /// 그래서 모서리 각과 턱 끝 폭이 남은 "각 있는" 턱선이 된다.
    static func jawLateralShifts(rig: FaceRig, jaw: Float, chinDepth: Float, tuning: WarpTuning) -> [Float] {
        var shifts = [Float](repeating: 0, count: rig.contour.count)
        guard jaw != 0, rig.contour.count >= 5 else { return shifts }
        func depth(_ p: Vec2) -> Float { simd_dot(p - rig.eyeMid, rig.downAxis) / chinDepth }
        func lateral(_ p: Vec2) -> Float { simd_dot(p - rig.eyeMid, rig.eyeAxis) }
        let chinIndex = rig.contour.indices.max { depth(rig.contour[$0]) < depth(rig.contour[$1]) }!

        // 각 쪽: 위(관자놀이) → 턱 끝 순서의 인덱스
        let sides = [Array((0...chinIndex)), Array((chinIndex..<rig.contour.count).reversed())]
        for side in sides where side.count >= 3 {
            /// 깊이 target 에서의 윤곽 가로 위치 (이웃 두 점 보간). 깊이가 단조가 아니면 처음 넘는 구간.
            func lateralAt(_ target: Float) -> Float? {
                for k in 1..<side.count {
                    let a = rig.contour[side[k - 1]], b = rig.contour[side[k]]
                    let da = depth(a), db = depth(b)
                    if da <= target && target <= db && db > da {
                        let f = (target - da) / (db - da)
                        return lateral(a) + (lateral(b) - lateral(a)) * f
                    }
                }
                return nil
            }
            guard let gLat = lateralAt(tuning.jawCornerDepth), let cLat = lateralAt(tuning.jawChinDepth) else { continue }
            let outward: Float = gLat < 0 ? -1 : 1
            let cornerShift = (jaw < 0 ? -1 : 1) * outward * tuning.maxJawCornerMove * rig.iod
            let gTarget = gLat + cornerShift
            let amount = abs(jaw)
            for index in side {
                let p = rig.contour[index]
                let t = depth(p)
                let lat = lateral(p)
                var target = lat
                if t <= tuning.jawCornerDepth {
                    target = lat + cornerShift * smoothstep(0.35, tuning.jawCornerDepth, t)
                } else if t < tuning.jawChinDepth {
                    let f = (t - tuning.jawCornerDepth) / (tuning.jawChinDepth - tuning.jawCornerDepth)
                    target = gTarget + (cLat - gTarget) * f
                }
                shifts[index] = (target - lat) * amount
            }
        }
        return shifts
    }
}
