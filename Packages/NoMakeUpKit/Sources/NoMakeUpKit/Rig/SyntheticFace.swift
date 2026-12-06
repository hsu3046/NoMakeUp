// 테스트·측정용 합성 얼굴. Vision 76점 배치와 부위 구성이 비슷한 랜드마크를 만든다.
// 실제 얼굴 영상 없이 리그·변형·GPU 시간을 검증하는 데 쓴다.

import Foundation
import simd

public enum SyntheticFace {
    /// - Parameters:
    ///   - eyeMid: 두 눈 중점 (픽셀, 원점 왼쪽 위)
    ///   - iod: 눈 사이 거리
    ///   - roll: 라디안, 화면상 시계 방향이 양수 (y 아래 좌표계)
    ///   - noseShift: 코를 눈 축 방향으로 iod 비율만큼 옮겨 고개 돌림을 흉내 낸다
    public static func landmarks(eyeMid: Vec2, iod: Float, roll: Float = 0,
                                 noseShift: Float = 0, confidence: Float = 0.9) -> RawLandmarks {
        // 정면·roll 0 기준 좌표 (eyeMid 원점, x 오른쪽, y 아래)
        func ellipse(center: Vec2, rx: Float, ry: Float, count: Int) -> [Vec2] {
            (0..<count).map { i in
                let a = Float(i) / Float(count) * 2 * .pi
                return center + Vec2(rx * cos(a), ry * sin(a))
            }
        }
        // 윤곽: 왼쪽 관자놀이 → 턱 → 오른쪽 관자놀이 (아래쪽 반타원)
        let contour: [Vec2] = (0...16).map { i in
            let theta = Float.pi - Float(i) / 16 * Float.pi // π → 0
            return Vec2(0.95 * iod * cos(theta), 0.05 * iod + 1.25 * iod * sin(theta))
        }
        let leftEyeCenter = Vec2(-iod / 2, 0)
        let rightEyeCenter = Vec2(iod / 2, 0)
        let shift = Vec2(noseShift * iod, 0)
        let crest: [Vec2] = (0..<6).map { i in Vec2(0, (0.1 + 0.09 * Float(i)) * iod) + shift }
        let nose: [Vec2] = [
            Vec2(-0.18, 0.50), Vec2(-0.12, 0.58), Vec2(0, 0.62), Vec2(0.12, 0.58), Vec2(0.18, 0.50),
            Vec2(-0.08, 0.40), Vec2(0.08, 0.40), Vec2(0, 0.30),
        ].map { $0 * iod + shift }
        let median: [Vec2] = (0..<10).map { i in Vec2(0, (-0.3 + 0.17 * Float(i)) * iod) }

        var regions: [LandmarkRegion: [Vec2]] = [
            .faceContour: contour,
            .leftEye: ellipse(center: leftEyeCenter, rx: 0.22 * iod, ry: 0.08 * iod, count: 8),
            .rightEye: ellipse(center: rightEyeCenter, rx: 0.22 * iod, ry: 0.08 * iod, count: 8),
            .leftPupil: [leftEyeCenter],
            .rightPupil: [rightEyeCenter],
            .leftEyebrow: (0..<6).map { i in Vec2((-0.75 + 0.1 * Float(i)) * iod, -0.25 * iod) },
            .rightEyebrow: (0..<6).map { i in Vec2((0.25 + 0.1 * Float(i)) * iod, -0.25 * iod) },
            .nose: nose,
            .noseCrest: crest,
            .medianLine: median,
            .outerLips: ellipse(center: Vec2(0, 0.85 * iod), rx: 0.32 * iod, ry: 0.10 * iod, count: 12),
            .innerLips: ellipse(center: Vec2(0, 0.85 * iod), rx: 0.22 * iod, ry: 0.04 * iod, count: 8),
        ]

        let c = cos(roll), s = sin(roll)
        for (region, points) in regions {
            regions[region] = points.map { p in eyeMid + Vec2(c * p.x - s * p.y, s * p.x + c * p.y) }
        }
        return RawLandmarks(regions: regions, confidence: confidence)
    }
}
