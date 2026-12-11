// 피부 기준색 측정: 볼·턱의 작은 칸 몇 개를 CPU 로 읽어 중앙값을 낸다 (D-015).
//
// 점은 눈 아래 볼(안경 아래 테보다 낮게)과 입~턱 사이. 수염·안경·그림자가 한두 칸을 망쳐도
// 중앙값이라 흔들리지 않는다. 비용: 7칸 × 7×7 픽셀 ≈ 350 픽셀 읽기 — 프레임당 무시할 수준.

import CoreVideo
import simd

public enum SkinReferenceSampler {
    /// 칸 한 변 (픽셀). 홀수.
    static let patchSize = 7

    /// 기준색을 잴 점들 (원본 픽셀 좌표).
    public static func samplePoints(rig: FaceRig) -> [Vec2] {
        let iod = rig.iod
        var points: [Vec2] = []
        for (eye, outward) in [(rig.leftEye, -rig.eyeAxis), (rig.rightEye, rig.eyeAxis)] {
            points.append(eye.center + rig.downAxis * (0.6 * iod))
            points.append(eye.center + rig.downAxis * (0.6 * iod) + outward * (0.15 * iod))
            points.append(eye.center + rig.downAxis * (0.85 * iod) + outward * (0.05 * iod))
        }
        if let mouth = rig.mouth {
            points.append((mouth.center + rig.chin) / 2)
        }
        return points
    }

    /// BGRA 영상에서 기준색을 잰다. 형식이 다르거나 영상 안의 칸이 3개 미만이면 nil.
    public static func sample(_ pixelBuffer: CVPixelBuffer, rig: FaceRig) -> SkinReference? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let half = patchSize / 2

        var lumas: [Float] = [], cbs: [Float] = [], crs: [Float] = []
        for point in samplePoints(rig: rig) {
            let cx = Int(point.x), cy = Int(point.y)
            guard cx - half >= 0, cy - half >= 0, cx + half < width, cy + half < height else { continue }
            var sum = SIMD3<Float>.zero
            for y in (cy - half)...(cy + half) {
                let row = bytes + y * rowBytes
                for x in (cx - half)...(cx + half) {
                    let px = row + x * 4 // B G R A
                    sum += SIMD3(Float(px[2]), Float(px[1]), Float(px[0]))
                }
            }
            let rgb = sum / Float(patchSize * patchSize * 255)
            let (luma, chroma) = SkinReference.components(rgb)
            lumas.append(luma)
            cbs.append(chroma.x)
            crs.append(chroma.y)
        }
        guard lumas.count >= 3 else { return nil }
        return SkinReference(luma: median(lumas), chroma: SIMD2(median(cbs), median(crs)))
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}
