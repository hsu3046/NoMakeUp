// 얼굴 리그: 엔진별 점 번호 대신 "의미 좌표" 로 얼굴을 표현한다 (설계 4.1).
// 변형 코드는 이 구조체만 본다. 엔진을 바꾸면 RigBuilder 만 고치면 된다.

import simd

public struct EyeInfo: Sendable, Equatable {
    public var center: Vec2
    /// 눈 윤곽 점들의 중심에서 가장 먼 점까지의 거리 (픽셀).
    public var halfWidth: Float
    /// 눈 윤곽 (닫힌 다각형). 피부 마스크에서 뺀다.
    public var outline: [Vec2] = []
}

public struct MouthInfo: Sendable, Equatable {
    /// 바깥 입술 윤곽의 무게중심.
    public var center: Vec2
    /// 화면 왼쪽 / 오른쪽 입꼬리 (눈 축 방향 양 끝 점).
    public var leftCorner: Vec2
    public var rightCorner: Vec2
    /// 입꼬리 사이 거리의 절반 (눈 축 방향).
    public var halfWidth: Float
    /// 바깥 입술 윤곽 (닫힌 다각형).
    public var outline: [Vec2]
    /// 안쪽 입술 윤곽 (입을 벌리면 보이는 입 안·이). 없으면 빈 배열.
    public var innerOutline: [Vec2] = []
}

public struct FaceRig: Sendable {
    /// 두 눈 중심의 중점.
    public var eyeMid: Vec2
    /// 화면 왼쪽 눈 → 오른쪽 눈 방향 단위 벡터 (roll 반영).
    public var eyeAxis: Vec2
    /// 눈 축에 수직, 턱 쪽을 향하는 단위 벡터.
    public var downAxis: Vec2
    /// 두 눈 중심 사이 거리 (픽셀). 모든 반경·세기의 단위.
    public var iod: Float
    /// 얼굴 윤곽. 화면 왼쪽 끝 → 턱 → 오른쪽 끝, 항상 `RigBuilder.contourSamples` 개.
    public var contour: [Vec2]
    /// 화면 왼쪽 / 오른쪽 눈 (Vision 의 left/right 명명과 무관하게 x 로 정한다).
    public var leftEye: EyeInfo
    public var rightEye: EyeInfo
    public var noseLeft: Vec2
    public var noseRight: Vec2
    public var noseTip: Vec2
    public var chin: Vec2
    /// 입. 랜드마크에 입술이 없으면 nil.
    public var mouth: MouthInfo?
    /// 화면 왼쪽 / 오른쪽 눈썹 (열린 선). 없으면 빈 배열.
    public var leftBrow: [Vec2] = []
    public var rightBrow: [Vec2] = []
    /// -1 ~ 1. 코끝이 윤곽 좌우 끝 중 어느 쪽에 가까운지. 0 이면 정면.
    /// 양수면 화면 왼쪽 윤곽이 코에 가깝다(그쪽이 덜 보인다).
    public var yaw: Float
    public var confidence: Float

    /// 화면 왼쪽 윤곽 끝에서 코끝까지, 코끝에서 오른쪽 끝까지 (눈 축 방향 거리).
    public var sideWidths: (left: Float, right: Float) {
        guard let first = contour.first, let last = contour.last else { return (0, 0) }
        return (simd_dot(noseTip - first, eyeAxis), simd_dot(last - noseTip, eyeAxis))
    }

    /// 떨림 측정용 대표점.
    public var keyPoints: [Vec2] {
        [leftEye.center, rightEye.center, noseTip, chin] + contour
    }
}

public enum RigBuilder {
    public static let contourSamples = 21

    public static func build(from raw: RawLandmarks) -> FaceRig? {
        guard
            let leftRaw = raw.regions[.leftEye], leftRaw.count >= 3,
            let rightRaw = raw.regions[.rightEye], rightRaw.count >= 3,
            let contourRaw = raw.regions[.faceContour], contourRaw.count >= 5
        else { return nil }

        var left = eyeInfo(leftRaw)
        var right = eyeInfo(rightRaw)
        if left.center.x > right.center.x { swap(&left, &right) }

        let axisVector = right.center - left.center
        let iod = simd_length(axisVector)
        guard iod > 4 else { return nil }
        let eyeAxis = axisVector / iod
        var downAxis = perpendicular(eyeAxis)
        if downAxis.y < 0 { downAxis = -downAxis }
        let eyeMid = (left.center + right.center) / 2

        var contour = contourRaw
        if simd_dot(contour[0] - eyeMid, eyeAxis) > simd_dot(contour[contour.count - 1] - eyeMid, eyeAxis) {
            contour.reverse()
        }
        contour = resamplePolyline(contour, count: contourSamples)

        func depth(_ p: Vec2) -> Float { simd_dot(p - eyeMid, downAxis) }
        func lateral(_ p: Vec2) -> Float { simd_dot(p - eyeMid, eyeAxis) }

        let chin = contour.max { depth($0) < depth($1) } ?? eyeMid + downAxis * iod * 1.3

        let nose = raw.regions[.nose] ?? []
        let crest = raw.regions[.noseCrest] ?? []
        let tipCandidates = crest.isEmpty ? nose : crest
        let noseTip = tipCandidates.max { depth($0) < depth($1) } ?? eyeMid + downAxis * iod * 0.6
        let noseLeft = nose.min { lateral($0) < lateral($1) } ?? noseTip - eyeAxis * iod * 0.18
        let noseRight = nose.max { lateral($0) < lateral($1) } ?? noseTip + eyeAxis * iod * 0.18

        var mouth: MouthInfo?
        if let lips = raw.regions[.outerLips], lips.count >= 4 {
            let left = lips.min { lateral($0) < lateral($1) }!
            let right = lips.max { lateral($0) < lateral($1) }!
            mouth = MouthInfo(center: lips.centroid, leftCorner: left, rightCorner: right,
                              halfWidth: simd_dot(right - left, eyeAxis) / 2, outline: lips,
                              innerOutline: raw.regions[.innerLips] ?? [])
        }

        // 눈썹: Vision 의 left/right 명명 대신 화면 x 로 정한다
        var leftBrow = raw.regions[.leftEyebrow] ?? []
        var rightBrow = raw.regions[.rightEyebrow] ?? []
        if !leftBrow.isEmpty, !rightBrow.isEmpty, lateral(leftBrow.centroid) > lateral(rightBrow.centroid) {
            swap(&leftBrow, &rightBrow)
        }

        let leftWidth = simd_dot(noseTip - contour[0], eyeAxis)
        let rightWidth = simd_dot(contour[contour.count - 1] - noseTip, eyeAxis)
        let yaw = (rightWidth - leftWidth) / max(rightWidth + leftWidth, 1e-3)

        return FaceRig(
            eyeMid: eyeMid, eyeAxis: eyeAxis, downAxis: downAxis, iod: iod,
            contour: contour, leftEye: left, rightEye: right,
            noseLeft: noseLeft, noseRight: noseRight, noseTip: noseTip, chin: chin,
            mouth: mouth, leftBrow: leftBrow, rightBrow: rightBrow,
            yaw: max(-1, min(1, yaw)), confidence: raw.confidence)
    }

    static func eyeInfo(_ points: [Vec2]) -> EyeInfo {
        let center = points.centroid
        let halfWidth = points.map { simd_distance($0, center) }.max() ?? 0
        return EyeInfo(center: center, halfWidth: halfWidth, outline: points)
    }
}
