// 실제 카메라 캡처. 프레임은 전용 직렬 큐(queue)에서 onFrame 으로 넘긴다.
// 늦은 프레임은 쌓지 않고 버린다 (설계 4.3) — 버린 횟수는 onDrop 으로 알린다.

@preconcurrency import AVFoundation
import CoreMedia

public struct CameraDeviceInfo: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
}

public enum CameraSourceError: Error, CustomStringConvertible {
    case noCamera
    case cannotAddInput(String)
    case cannotAddOutput

    public var description: String {
        switch self {
        case .noCamera: "사용할 수 있는 카메라가 없습니다"
        case .cannotAddInput(let reason): "카메라를 열 수 없습니다: \(reason)"
        case .cannotAddOutput: "카메라 출력을 만들 수 없습니다"
        }
    }
}

public final class CameraSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// 프레임 콜백이 도는 직렬 큐. 파이프라인도 이 큐에서만 돈다.
    public let queue = DispatchQueue(label: "app.nomakeup.capture", qos: .userInteractive)
    /// 세션 시작·정지는 시간이 걸릴 수 있어 별도 큐에서 한다.
    private let sessionQueue = DispatchQueue(label: "app.nomakeup.session")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()

    public var onFrame: (@Sendable (CMSampleBuffer) -> Void)?
    public var onDrop: (@Sendable () -> Void)?

    public override init() {
        super.init()
    }

    public static var authorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    public static func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    public static func availableDevices() -> [CameraDeviceInfo] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.map { CameraDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// 카메라를 고른다 (nil 이면 기본 카메라). 1080p 를 지원하면 1080p.
    /// - Returns: 실제 프레임 크기
    @discardableResult
    public func configure(deviceID: String?) throws -> (width: Int, height: Int) {
        let device = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
        guard let device else { throw CameraSourceError.noCamera }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw CameraSourceError.cannotAddInput(error.localizedDescription)
        }
        guard session.canAddInput(input) else { throw CameraSourceError.cannotAddInput("세션에 추가 불가") }
        session.addInput(input)

        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high

        if session.outputs.isEmpty {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw CameraSourceError.cannotAddOutput }
            session.addOutput(output)
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return (Int(dimensions.width), Int(dimensions.height))
    }

    public func start() {
        sessionQueue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
    }

    public func stop() {
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        onFrame?(sampleBuffer)
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        onDrop?()
    }
}
