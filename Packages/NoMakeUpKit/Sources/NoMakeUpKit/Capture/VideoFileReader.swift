// 녹화된 영상을 카메라 대신 입력한다 (재생 벤치마크, 설계 8장).
// 같은 영상으로 설정을 바꿔 가며 비교할 수 있다.

@preconcurrency import AVFoundation
import CoreVideo

public enum VideoFileReaderError: Error, CustomStringConvertible {
    case noVideoTrack
    case cannotRead(String)

    public var description: String {
        switch self {
        case .noVideoTrack: "영상 트랙이 없습니다"
        case .cannotRead(let reason): "영상을 읽을 수 없습니다: \(reason)"
        }
    }
}

public final class VideoFileReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    public let width: Int
    public let height: Int
    public let nominalFrameRate: Float
    /// 회전 정보가 있는 영상(휴대폰 세로 촬영 등)이면 false. 파이프라인은 회전 없는 영상만 가정한다.
    public let isUpright: Bool

    public init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoFileReaderError.noVideoTrack
        }
        let (size, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        width = Int(size.width)
        height = Int(size.height)
        nominalFrameRate = frameRate
        isUpright = transform.isIdentity

        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw VideoFileReaderError.cannotRead(error.localizedDescription)
        }
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw VideoFileReaderError.cannotRead(reader.error?.localizedDescription ?? "알 수 없음")
        }
    }

    /// 다음 프레임과 타임스탬프(초). 끝이면 nil.
    public func next() -> (CVPixelBuffer, Double)? {
        while let sample = output.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                return (buffer, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            }
        }
        return nil
    }
}
