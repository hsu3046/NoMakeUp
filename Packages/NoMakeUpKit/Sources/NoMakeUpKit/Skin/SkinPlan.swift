// 피부 보정 계획: 슬라이더 + 리그 → 얼굴 마스크 도형과 색·스무딩 세기 (설계 4.4).
//
// 마스크는 원본(변형 전) 좌표의 도형이다. GPU 는 1/4 해상도에서 마스크와 가이드 필터 계수를 만들고,
// 변형 커널이 출력 픽셀마다 이미 계산하는 원본 좌표에서 그 값을 읽어 적용한다.
// 그래서 랜드마크를 변형 후 좌표로 옮길 필요가 없고, 전체 해상도 중간 버퍼도 없다.
//
// 마스크 = max(핵심, 확장 × 피부색 관문) × 구멍(눈·입술·눈썹)
//   핵심: 윤곽 + 추정 이마 호 (도형만, 색 무관 — D-010)
//   확장: 더 높은 이마 호 + 턱 아래 목 사다리꼴. 이 구역은 머리카락·옷·벽이 섞이므로
//         볼에서 잰 피부색(SkinReference)과 가까운 픽셀만 넣는다 (D-015). 기준색이 없으면 확장은 꺼진다.
//
// 이 파일의 mask(at:color:)·SkinColor.apply·SkinGate.value 는 셰이더(SkinShaderSource)와 같은 수식의 CPU 기준 구현이다.

import simd

public struct SkinTuning: Sendable, Equatable {
    /// 가이드 필터 반경 (전체 해상도, iod 비율). GPU 는 1/4 해상도라 픽셀 수로는 1/4 이 된다.
    public var filterRadius: Float = 0.06
    /// 마스크 가장자리를 부드럽게 줄이는 폭.
    public var feather: Float = 0.08
    /// 눈·입술 윤곽 바깥으로 더 비워 두는 폭.
    public var holeMargin: Float = 0.03
    /// 눈썹 선에서 이 거리 안은 보정하지 않는다.
    public var browHalfWidth: Float = 0.06
    /// 이마 추정: 눈 높이에서 위로 이만큼 (Vision 윤곽은 이마를 주지 않는다).
    public var foreheadHeight: Float = 0.75
    /// 스무딩 1 에서의 가이드 필터 ε 의 제곱근 (0~1 밝기 단위). 이보다 작은 명암 차이를 지운다.
    public var maxEpsilonRoot: Float = 0.10

    // 확장 구역 (피부색 관문을 거친다)
    /// 확장 이마: 눈 높이에서 위로 이만큼 (실제 이마는 대략 1.1 iod). 머리카락은 관문이 뺀다.
    public var extendedForeheadHeight: Float = 1.3
    /// 목: 턱 끝에서 아래로 이만큼, 아래 끝의 반폭.
    public var neckLength: Float = 1.4
    public var neckHalfWidth: Float = 0.8
    /// 확장 구역 가장자리를 줄이는 폭 (핵심보다 넓게 — 목 아래 끝이 선으로 보이지 않게).
    public var extendedFeather: Float = 0.2
    /// 피부색 관문 기준.
    public var gate = SkinGate()

    public init() {}
}

public struct SkinPlan: Sendable {
    /// 0~1. 스무딩 결과를 섞는 비율 (마스크와 곱한다).
    public var smoothAmount: Float
    /// 가이드 필터 ε (0~1 밝기 제곱 단위).
    public var epsilon: Float
    public var brightness: Float
    public var tone: Float
    public var redness: Float
    /// 1/4 해상도 박스 필터 반경 (픽셀).
    public var lowResRadius: Int
    public var feather: Float
    public var holeMargin: Float
    public var browHalfWidth: Float
    /// 얼굴 영역 (닫힌 다각형): 윤곽 + 추정 이마 호.
    public var face: [Vec2]
    /// 뺄 영역 (닫힌 다각형): 두 눈, 입술. 최대 3개.
    public var holes: [[Vec2]]
    /// 뺄 선: 두 눈썹. 최대 2개.
    public var brows: [[Vec2]]
    /// 확장 구역 (닫힌 다각형): 윤곽 + 높은 이마 호, 목 사다리꼴.
    public var extendedFace: [Vec2]
    public var neck: [Vec2]
    public var extendedFeather: Float
    public var gate: SkinGate
    /// 볼에서 잰 피부색. 파이프라인이 프레임마다 채운다. nil 이면 확장 구역은 쓰지 않는다.
    public var reference: SkinReference?
    /// 마스크가 0 이 아닐 수 있는 사각형 (원본 픽셀 좌표). 확장 구역 포함.
    public var bounds: (min: Vec2, max: Vec2)

    /// GPU 준비 단계의 축소 배율 (셰이더의 4×4 블록 평균과 맞춰야 한다).
    public static let downsample = 4
    public static let maxHoles = 3
    public static let maxBrows = 2
}

public enum SkinPlanner {
    public static func plan(rig: FaceRig, params: BeautyParams, strength: Float = 1,
                            tuning: SkinTuning = SkinTuning()) -> SkinPlan? {
        let strength = clamp01(strength)
        guard strength > 0, !params.isSkinIdentity, rig.contour.count >= 3 else { return nil }
        func slider(_ v: Float) -> Float { max(-1, min(1, v)) }
        let iod = rig.iod
        let smooth = clamp01(params.skinSmooth)

        // 이마: 윤곽 양 끝(관자놀이)을 잇는 반타원. 꼭대기는 눈 높이에서 foreheadHeight 위
        let first = rig.contour[0], last = rig.contour[rig.contour.count - 1]
        let center = (first + last) / 2
        let halfWidth = max(simd_dot(last - first, rig.eyeAxis) / 2, 1)
        let height = simd_dot(center - rig.eyeMid, rig.downAxis) + tuning.foreheadHeight * iod
        let arcSamples = 10
        let arc: [Vec2] = (1..<arcSamples).map { k in
            let phi = Float(k) / Float(arcSamples) * .pi // 오른쪽 → 꼭대기 → 왼쪽
            return center + rig.eyeAxis * (halfWidth * cos(phi)) - rig.downAxis * (height * sin(phi))
        }
        let face = rig.contour + arc

        // 확장 이마: 같은 폭, 더 높은 호
        let extendedHeight = simd_dot(center - rig.eyeMid, rig.downAxis) + tuning.extendedForeheadHeight * iod
        let extendedArc: [Vec2] = (1..<arcSamples).map { k in
            let phi = Float(k) / Float(arcSamples) * .pi
            return center + rig.eyeAxis * (halfWidth * cos(phi)) - rig.downAxis * (extendedHeight * sin(phi))
        }
        let extendedFace = rig.contour + extendedArc

        // 목: 양쪽 턱(윤곽의 1/5·4/5 지점)에서 턱 끝 아래 neckLength 까지의 사다리꼴
        let n = rig.contour.count
        let jawLeft = rig.contour[n / 5], jawRight = rig.contour[n - 1 - n / 5]
        let neckBottom = rig.chin + rig.downAxis * (tuning.neckLength * iod)
        let neck = [jawLeft, jawRight,
                    neckBottom + rig.eyeAxis * (tuning.neckHalfWidth * iod),
                    neckBottom - rig.eyeAxis * (tuning.neckHalfWidth * iod)]

        var holes: [[Vec2]] = [rig.leftEye.outline, rig.rightEye.outline].filter { $0.count >= 3 }
        if let mouth = rig.mouth, mouth.outline.count >= 3 { holes.append(mouth.outline) }
        let brows = [rig.leftBrow, rig.rightBrow].filter { $0.count >= 2 }

        let feather = tuning.feather * iod
        var lo = Vec2(repeating: .greatestFiniteMagnitude), hi = Vec2(repeating: -.greatestFiniteMagnitude)
        for p in face + extendedFace + neck {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }

        let epsilonRoot = 0.01 + (tuning.maxEpsilonRoot - 0.01) * smooth
        return SkinPlan(
            smoothAmount: min(1, 1.5 * smooth) * strength,
            epsilon: epsilonRoot * epsilonRoot,
            brightness: slider(params.skinBrightness) * strength,
            tone: slider(params.skinTone) * strength,
            redness: slider(params.skinRedness) * strength,
            lowResRadius: max(1, min(16, Int((tuning.filterRadius * iod / Float(SkinPlan.downsample)).rounded()))),
            feather: feather,
            holeMargin: tuning.holeMargin * iod,
            browHalfWidth: tuning.browHalfWidth * iod,
            face: face,
            holes: Array(holes.prefix(SkinPlan.maxHoles)),
            brows: Array(brows.prefix(SkinPlan.maxBrows)),
            extendedFace: extendedFace,
            neck: neck,
            extendedFeather: tuning.extendedFeather * iod,
            gate: tuning.gate,
            reference: nil,
            // 다각형 안쪽만 0 이 아니다 (가장자리 feather 는 안쪽으로 줄어든다)
            bounds: (lo, hi))
    }
}

// MARK: - CPU 기준 구현 (셰이더와 같은 수식)

extension SkinPlan {
    /// 박스 필터로 번지기 전의 마스크 값 0~1.
    /// - Parameter color: 그 자리의 색 (0~1 RGB). 확장 구역의 피부색 관문에만 쓴다.
    public func mask(at p: Vec2, color: SIMD3<Float> = .zero) -> Float {
        guard face.count >= 3, all(p .>= bounds.min), all(p .<= bounds.max) else { return 0 }
        var m = smoothstep(0, feather, -SkinGeometry.signedDistance(p, polygon: face))
        if m < 1, let reference {
            let inExtended = max(
                smoothstep(0, extendedFeather, -SkinGeometry.signedDistance(p, polygon: extendedFace)),
                smoothstep(0, extendedFeather, -SkinGeometry.signedDistance(p, polygon: neck)))
            if inExtended > 0 {
                m = max(m, inExtended * gate.value(color, reference: reference))
            }
        }
        guard m > 0 else { return 0 }
        for hole in holes where hole.count >= 3 {
            m *= smoothstep(holeMargin, holeMargin + feather, SkinGeometry.signedDistance(p, polygon: hole))
        }
        for brow in brows where brow.count >= 2 {
            m *= smoothstep(browHalfWidth, browHalfWidth + feather, SkinGeometry.distance(p, polyline: brow))
        }
        return m
    }
}

enum SkinGeometry {
    /// 다각형까지의 부호 거리. 안쪽이 음수 (짝홀 규칙이라 감은 방향과 무관).
    static func signedDistance(_ p: Vec2, polygon v: [Vec2]) -> Float {
        var d = simd_length_squared(p - v[0])
        var s: Float = 1
        var j = v.count - 1
        for i in 0..<v.count {
            let e = v[j] - v[i]
            let w = p - v[i]
            let ee = simd_dot(e, e)
            let b = w - e * (ee > 0 ? clamp01(simd_dot(w, e) / ee) : 0)
            d = min(d, simd_dot(b, b))
            let c0 = p.y >= v[i].y, c1 = p.y < v[j].y, c2 = e.x * w.y > e.y * w.x
            if (c0 && c1 && c2) || (!c0 && !c1 && !c2) { s = -s }
            j = i
        }
        return s * d.squareRoot()
    }

    static func distance(_ p: Vec2, polyline v: [Vec2]) -> Float {
        var d = simd_length_squared(p - v[0])
        for i in 1..<v.count {
            let e = v[i] - v[i - 1]
            let w = p - v[i - 1]
            let ee = simd_dot(e, e)
            let b = w - e * (ee > 0 ? clamp01(simd_dot(w, e) / ee) : 0)
            d = min(d, simd_dot(b, b))
        }
        return d.squareRoot()
    }
}

/// 볼에서 잰 피부색. luma 는 Y, chroma 는 (Cb, Cr) / Y (밝기에 덜 흔들리는 색 방향).
public struct SkinReference: Sendable, Equatable {
    public var luma: Float
    public var chroma: SIMD2<Float>

    public init(luma: Float, chroma: SIMD2<Float>) {
        self.luma = luma
        self.chroma = chroma
    }

    /// 0~1 RGB 한 색의 (Y, 정규화 색차). 셰이더 skinYC 와 같은 수식.
    public static func components(_ rgb: SIMD3<Float>) -> (luma: Float, chroma: SIMD2<Float>) {
        let y = simd_dot(rgb, SIMD3(0.299, 0.587, 0.114))
        let cb = (rgb.z - y) * 0.564
        let cr = (rgb.x - y) * 0.713
        return (y, SIMD2(cb, cr) / max(y, 0.05))
    }

    /// 프레임 사이 평활 (기준색이 깜빡이면 목·이마 경계가 깜빡인다).
    public func blended(toward other: SkinReference, amount t: Float) -> SkinReference {
        SkinReference(luma: luma + (other.luma - luma) * t, chroma: chroma + (other.chroma - chroma) * t)
    }
}

/// 확장 구역의 피부색 관문: 색 방향이 기준과 가깝고, 기준보다 너무 어둡거나(머리카락) 밝지(벽·흰 셔츠) 않은 곳만 1.
/// 셰이더 skinGate 와 같은 수식.
public struct SkinGate: Sendable, Equatable {
    /// |색 방향 차이| / |기준 색 방향| 이 lo 이하면 1, hi 이상이면 0.
    public var chromaLow: Float = 0.35
    public var chromaHigh: Float = 0.7
    /// 밝기 / 기준 밝기. darkLow 이하 0 → darkHigh 이상 1, brightLow 이하 1 → brightHigh 이상 0.
    public var darkLow: Float = 0.3
    public var darkHigh: Float = 0.5
    public var brightLow: Float = 1.4
    public var brightHigh: Float = 1.7

    public init() {}

    public func value(_ rgb: SIMD3<Float>, reference: SkinReference) -> Float {
        guard reference.luma > 0 else { return 0 }
        let (y, chroma) = SkinReference.components(simd_max(rgb, .zero))
        let relative = simd_length(chroma - reference.chroma) / max(simd_length(reference.chroma), 0.05)
        var g = 1 - smoothstep(chromaLow, chromaHigh, relative)
        g *= smoothstep(darkLow * reference.luma, darkHigh * reference.luma, y)
        g *= 1 - smoothstep(brightLow * reference.luma, brightHigh * reference.luma, y)
        return g
    }
}

/// 마스크 안 색 연산 (0~1 sRGB 부호화 값 그대로). 셰이더 skinColor 와 같은 수식.
public enum SkinColor {
    public static func apply(_ rgb: SIMD3<Float>, mask m: Float,
                             brightness: Float, tone: Float, redness: Float) -> SIMD3<Float> {
        var c = simd_max(rgb, .zero)
        if brightness != 0 {
            // 감마: 검정·흰색은 그대로 두고 중간 밝기만 올리거나 내린다
            let g = exp2(-0.5 * brightness * m)
            c = SIMD3(pow(c.x, g), pow(c.y, g), pow(c.z, g))
        }
        if tone != 0 || redness != 0 {
            // YCbCr 에서 밝기(Y)는 두고 색차만 바꾼다
            let y = simd_dot(c, SIMD3(0.299, 0.587, 0.114))
            var cb = (c.z - y) * 0.564
            var cr = (c.x - y) * 0.713
            cr *= 1 + 0.45 * redness * m
            cb -= 0.035 * tone * m
            cr += 0.02 * tone * m
            let r = y + 1.403 * cr
            let b = y + 1.773 * cb
            let g = (y - 0.299 * r - 0.114 * b) / 0.587
            c = SIMD3(r, g, b)
        }
        return simd_clamp(c, .zero, SIMD3(repeating: 1))
    }
}
