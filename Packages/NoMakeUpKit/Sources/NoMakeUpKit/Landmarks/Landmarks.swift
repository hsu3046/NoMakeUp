// 랜드마크 엔진의 출력과 엔진 교체 경계.
// 엔진(Vision, 나중에 MediaPipe 등)은 이 형식으로만 결과를 내고,
// 그 뒤 단계(평활·리그·변형)는 엔진을 모른다. (설계 D-002)

import CoreVideo

/// 얼굴 부위. 이름은 Vision 의 영역 이름을 따르되, 다른 엔진도 같은 부위로 채운다.
public enum LandmarkRegion: String, CaseIterable, Sendable {
    case faceContour, leftEye, rightEye, leftEyebrow, rightEyebrow
    case nose, noseCrest, medianLine, outerLips, innerLips, leftPupil, rightPupil
}

/// 한 얼굴의 원시 랜드마크. 좌표는 픽셀, 원점 왼쪽 위.
/// 같은 엔진·같은 설정이면 부위별 점 개수와 순서가 프레임마다 같아야 한다 (평활이 점 번호로 짝을 맞춘다).
public struct RawLandmarks: Sendable {
    public var regions: [LandmarkRegion: [Vec2]]
    /// 0~1. 엔진이 주는 신뢰도.
    public var confidence: Float
    /// 엔진이 따로 추정한 고개 좌우 각도 (라디안). 측정 표시용 — 보정은 리그의 yaw 를 쓴다.
    /// Vision 은 얼굴 찾기 프레임에서만 새로 낸다 (추적 프레임은 직전 값).
    public var engineYaw: Float?

    public init(regions: [LandmarkRegion: [Vec2]], confidence: Float, engineYaw: Float? = nil) {
        self.regions = regions
        self.confidence = confidence
        self.engineYaw = engineYaw
    }

    /// 표시용: 모든 부위의 점을 고정 순서로 이어 붙인다.
    public var allPoints: [Vec2] {
        LandmarkRegion.allCases.flatMap { regions[$0] ?? [] }
    }
}

/// 랜드마크 엔진. 한 처리 큐에서만 호출한다 (스레드 안전하지 않아도 된다).
public protocol LandmarkProvider: AnyObject {
    /// 가장 큰 얼굴 하나의 랜드마크. 얼굴이 없으면 nil.
    func detect(in pixelBuffer: CVPixelBuffer) throws -> RawLandmarks?
    /// 추적 상태를 버린다 (입력이 바뀌었을 때).
    func reset()
    /// 직전 호출에서 얼굴 찾기를 새로 했는지 (추적만 했으면 false). 측정용.
    var lastRunUsedDetection: Bool { get }
}
