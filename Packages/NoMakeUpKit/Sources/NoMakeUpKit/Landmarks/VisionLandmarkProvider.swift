// Apple Vision 기반 랜드마크 제공자 (설계 D-002 의 A안).
//
// 동기식 VN API 를 쓴다: 프레임 처리 큐에서 한 프레임씩 순서대로 부르고 시간을 재기 쉽다.
// 76점 배치(constellation)는 Revision3 에서만 지원한다 (SDK 헤더 VNDetectFaceLandmarksRequest.h).
//
// 얼굴 찾기 생략(redetectInterval > 1):
//   얼굴 찾기 프레임에서 "얼굴 상자 ↔ 랜드마크 외곽 사각형" 관계를 기록해 두고,
//   그 사이 프레임은 직전 랜드마크로 상자를 다시 만들어 inputFaceObservations 로 넘긴다.
//   (입력 관측이 있으면 Vision 은 얼굴 찾기를 건너뛴다 — 헤더 설명)

import CoreGraphics
import CoreVideo
import VideoToolbox
import Vision

/// 상태(추적 상자 등)가 있어 한 번에 한 스레드에서만 써야 한다. FacePipeline 은 landmarkQueue 하나에 가둔다.
public final class VisionLandmarkProvider: LandmarkProvider, @unchecked Sendable {
    /// 1 이면 매 프레임 얼굴 찾기. N 이면 N 프레임에 한 번 찾고 사이는 추적.
    public var redetectInterval: Int
    /// 추적 프레임에서 이 신뢰도 미만이면 놓친 것으로 보고 다음 프레임에 다시 찾는다.
    public var trackingMinConfidence: Float = 0.5

    public private(set) var lastRunUsedDetection = true
    /// Vision 에 넘기는 영상 배율 (1 = 원본). 결과는 정규화 좌표라 원본 픽셀로 그대로 바꾼다.
    /// 0.5 면 1080p → 540p 로 줄여 넘긴다 (VTPixelTransferSession, 프레임당 버퍼 하나 재사용).
    public var inputScale: Float = 1

    private var transferSession: VTPixelTransferSession?
    private var scaledPool: CVPixelBufferPool?
    private var scaledSize: (width: Int, height: Int) = (0, 0)

    private let sequenceHandler = VNSequenceRequestHandler()
    /// 추적 중인 얼굴 상자 (Vision 정규화 좌표, 원점 왼쪽 아래).
    private var trackedBox: CGRect?
    private var trackedAngles: (roll: NSNumber?, yaw: NSNumber?, pitch: NSNumber?) = (nil, nil, nil)
    /// 얼굴 상자 = 랜드마크 사각형 중심 + offset × 크기, 크기 × scale
    private var boxRelation: (offset: CGPoint, scale: CGSize)?
    private var framesSinceDetection = 0

    public init(redetectInterval: Int = 1) {
        self.redetectInterval = max(1, redetectInterval)
    }

    public func reset() {
        trackedBox = nil
        boxRelation = nil
        framesSinceDetection = 0
    }

    public func detect(in pixelBuffer: CVPixelBuffer) throws -> RawLandmarks? {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        request.constellation = .constellation76Points

        let interval = max(1, redetectInterval)
        let tracking = interval > 1 && trackedBox != nil && boxRelation != nil
            && framesSinceDetection < interval - 1
        if tracking, let box = trackedBox {
            request.inputFaceObservations = [
                VNFaceObservation(
                    requestRevision: VNDetectFaceRectanglesRequestRevision3,
                    boundingBox: box,
                    roll: trackedAngles.roll, yaw: trackedAngles.yaw, pitch: trackedAngles.pitch)
            ]
            framesSinceDetection += 1
        } else {
            framesSinceDetection = 0
        }
        lastRunUsedDetection = !tracking

        try sequenceHandler.perform([request], on: visionInput(pixelBuffer), orientation: .up)

        guard
            let face = request.results?.max(by: { area($0.boundingBox) < area($1.boundingBox) }),
            let landmarks = face.landmarks
        else {
            trackedBox = nil
            return nil
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let imageSize = CGSize(width: width, height: height)

        // 추적 상자 갱신: 랜드마크 외곽 사각형(정규화, 원점 왼쪽 아래)
        if let all = landmarks.allPoints?.pointsInImage(imageSize: imageSize), !all.isEmpty {
            let rect = boundingRect(all, imageSize: imageSize)
            if !tracking {
                boxRelation = (
                    offset: CGPoint(
                        x: (face.boundingBox.midX - rect.midX) / rect.width,
                        y: (face.boundingBox.midY - rect.midY) / rect.height),
                    scale: CGSize(
                        width: face.boundingBox.width / rect.width,
                        height: face.boundingBox.height / rect.height))
                trackedAngles = (face.roll, face.yaw, face.pitch)
            }
            if let relation = boxRelation {
                let size = CGSize(width: rect.width * relation.scale.width, height: rect.height * relation.scale.height)
                let center = CGPoint(
                    x: rect.midX + relation.offset.x * rect.width,
                    y: rect.midY + relation.offset.y * rect.height)
                trackedBox = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                    width: size.width, height: size.height)
            }
        }
        if tracking && landmarks.confidence < trackingMinConfidence {
            trackedBox = nil // 다음 프레임에 얼굴 찾기부터
        }

        // Vision(원점 왼쪽 아래) → 픽셀(원점 왼쪽 위)
        let h = Float(height)
        func convert(_ region: VNFaceLandmarkRegion2D?) -> [Vec2]? {
            guard let region, region.pointCount > 0 else { return nil }
            return region.pointsInImage(imageSize: imageSize).map { Vec2(Float($0.x), h - Float($0.y)) }
        }
        var regions: [LandmarkRegion: [Vec2]] = [:]
        regions[.faceContour] = convert(landmarks.faceContour)
        regions[.leftEye] = convert(landmarks.leftEye)
        regions[.rightEye] = convert(landmarks.rightEye)
        regions[.leftEyebrow] = convert(landmarks.leftEyebrow)
        regions[.rightEyebrow] = convert(landmarks.rightEyebrow)
        regions[.nose] = convert(landmarks.nose)
        regions[.noseCrest] = convert(landmarks.noseCrest)
        regions[.medianLine] = convert(landmarks.medianLine)
        regions[.outerLips] = convert(landmarks.outerLips)
        regions[.innerLips] = convert(landmarks.innerLips)
        regions[.leftPupil] = convert(landmarks.leftPupil)
        regions[.rightPupil] = convert(landmarks.rightPupil)
        return RawLandmarks(regions: regions, confidence: landmarks.confidence,
                            engineYaw: (face.yaw ?? trackedAngles.yaw)?.floatValue)
    }

    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    /// inputScale < 1 이면 줄인 사본, 아니면 원본. 줄이기에 실패하면 원본을 쓴다.
    private func visionInput(_ pixelBuffer: CVPixelBuffer) -> CVPixelBuffer {
        let scale = min(1, max(0.25, inputScale))
        guard scale < 1 else { return pixelBuffer }
        let width = max(2, Int((Float(CVPixelBufferGetWidth(pixelBuffer)) * scale).rounded()) & ~1)
        let height = max(2, Int((Float(CVPixelBufferGetHeight(pixelBuffer)) * scale).rounded()) & ~1)
        if scaledPool == nil || scaledSize != (width, height) {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(pixelBuffer),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            scaledPool = pool
            scaledSize = (width, height)
        }
        if transferSession == nil {
            var session: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
            transferSession = session
        }
        guard let pool = scaledPool, let session = transferSession else { return pixelBuffer }
        var scaled: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &scaled) == kCVReturnSuccess, let scaled,
              VTPixelTransferSessionTransferImage(session, from: pixelBuffer, to: scaled) == noErr
        else { return pixelBuffer }
        return scaled
    }

    /// 이미지 좌표(원점 왼쪽 아래) 점들의 외곽 사각형을 정규화해서 돌려준다.
    private func boundingRect(_ points: [CGPoint], imageSize: CGSize) -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(
            x: minX / imageSize.width, y: minY / imageSize.height,
            width: max(maxX - minX, 1) / imageSize.width, height: max(maxY - minY, 1) / imageSize.height)
    }
}
