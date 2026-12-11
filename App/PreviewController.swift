// 카메라·파이프라인을 묶고 결과를 미리보기와 HUD 로 넘긴다.
//
// 스레드: 프레임 처리는 CameraSource.queue (직렬) 에서만 돈다.
// 화면 갱신은 메인 스레드로 넘기되, 측정 수치(@Observable)는 0.5초마다만 바꿔 SwiftUI 재계산을 줄인다.
// 미리보기 프레임·랜드마크는 관찰 대상이 아닌 경로(PreviewSink)로 직접 넘긴다.

import AVFoundation
import AppKit
import CoreMedia
import NoMakeUpKit
import Observation

@MainActor
protocol PreviewSink: AnyObject {
    func display(_ pixelBuffer: CVPixelBuffer, landmarks: [Vec2])
}

/// Sendable 이 아닌 값(CVPixelBuffer 등)을 메인 큐로 넘길 때만 쓴다. 넘긴 뒤 보낸 쪽은 다시 만지지 않는다.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
}

@MainActor
@Observable
final class PreviewController {
    enum Status: Equatable {
        case idle
        case requestingPermission
        case denied
        case noCamera
        case running
        case failed(String)
    }

    var status: Status = .idle
    var metrics: MetricsSnapshot?
    var devices: [CameraDeviceInfo] = []
    var selectedDeviceID: String?

    /// 보정 설정. 바뀌면 파이프라인에 바로 반영한다 (다른 객체에 대입하므로 didSet 재진입 없음).
    /// 슬라이더 값은 바뀔 때마다 저장해 다음 실행에 복원한다.
    var settings = PipelineSettings() {
        didSet {
            pipeline?.settings = settings
            if settings.params != oldValue.params { presetStore.saveLast(settings.params) }
            if settings.tuning.yawFadeStart != oldValue.tuning.yawFadeStart
                || settings.tuning.yawFadeEnd != oldValue.tuning.yawFadeEnd {
                UserDefaults.standard.set([settings.tuning.yawFadeStart, settings.tuning.yawFadeEnd],
                                          forKey: Self.yawFadeKey)
            }
        }
    }
    /// 이름 순. presetStore 를 바꾼 뒤 다시 읽어 화면에 알린다.
    private(set) var presets: [Preset] = []
    /// 프리셋 읽기 실패 안내 (원본은 백업 키에 보관됨).
    private(set) var presetMessage: String?
    var mirrorPreview = true
    /// 카메라를 30fps 로 고정 (어두우면 15fps 로 떨어지는 것을 막는다). 다음 실행에도 유지.
    var lockFrameRate = UserDefaults.standard.object(forKey: PreviewController.lockFrameRateKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(lockFrameRate, forKey: Self.lockFrameRateKey)
            camera?.lockFrameRate = lockFrameRate
        }
    }
    private static let lockFrameRateKey = "lockFrameRate"
    /// 옆얼굴 감쇠 기준 [시작, 끝] — 개발자 기능 슬라이더 값을 다음 실행에도 유지 (D-018)
    private static let yawFadeKey = "yawFade"
    /// 가상 카메라 설치 상태 (시스템 확장)
    let installer = VirtualCameraInstaller()
    /// 확장의 싱크 스트림에 연결되어 프레임을 보내는 중인지. 바뀔 때만 대입한다.
    private(set) var virtualCameraStatus: VirtualCameraOutput.Status = .notFound
    var showLandmarks = false

    @ObservationIgnored weak var sink: PreviewSink?
    @ObservationIgnored private var camera: CameraSource?
    @ObservationIgnored private var pipeline: FacePipeline?
    @ObservationIgnored private let presetStore = PresetStore()
    /// 보정 결과를 NoMakeUp Camera 로 보낸다. send 는 캡처 큐에서만 부른다.
    @ObservationIgnored let virtualCamera = VirtualCameraOutput()

    init() {
        // init 안의 대입은 didSet 을 부르지 않는다 (파이프라인은 start 에서 settings 를 받는다)
        if let last = presetStore.lastParams { settings.params = last }
        if let fade = UserDefaults.standard.array(forKey: Self.yawFadeKey) as? [Float], fade.count == 2,
           fade.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) {
            settings.tuning.yawFadeStart = fade[0]
            settings.tuning.yawFadeEnd = max(fade[1], fade[0])
        }
        presets = presetStore.presets
        presetMessage = presetStore.loadError
    }

    var buildConfiguration: String {
        #if DEBUG
        "Debug — 수치 신뢰 불가"
        #else
        "Release"
        #endif
    }

    func start() async {
        guard status == .idle || status == .denied || status == .noCamera || isFailed else { return }
        switch CameraSource.authorizationStatus {
        case .authorized:
            break
        case .notDetermined:
            status = .requestingPermission
            guard await CameraSource.requestAccess() else {
                status = .denied
                return
            }
        default:
            status = .denied
            return
        }

        devices = Self.inputDevices()
        guard !devices.isEmpty else {
            status = .noCamera
            return
        }
        if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = devices.first?.id
        }

        do {
            let pipeline = try self.pipeline ?? FacePipeline()
            pipeline.settings = settings
            self.pipeline = pipeline

            let camera = self.camera ?? CameraSource()
            camera.lockFrameRate = lockFrameRate
            try camera.configure(deviceID: selectedDeviceID)
            self.camera = camera

            let forwarder = FrameForwarder(controller: self)
            let virtualCamera = self.virtualCamera
            camera.onDrop = { pipeline.metrics.recordDrop() } // 캡처 큐에서 불린다
            camera.onFrame = { sampleBuffer in
                // 캡처 큐 (직렬)
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                let hostClock = CMClockGetHostTimeClock()
                // 지연 내역: 캡처 → 도착 (카메라·OS) / 처리 (파이프라인) / 전달 (가상 카메라)
                pipeline.metrics.recordArrival(ms: (CMClockGetTime(hostClock).seconds - pts) * 1000)
                do {
                    let result = try pipeline.process(pixelBuffer, time: pts)
                    // 통화 앱으로 가는 영상은 반전하지 않는다 (통화 앱이 자기 화면만 반전한다)
                    let sendStart = CMClockGetTime(hostClock).seconds
                    virtualCamera.send(result.output)
                    let now = CMClockGetTime(hostClock).seconds
                    pipeline.metrics.recordSend(ms: (now - sendStart) * 1000)
                    pipeline.metrics.recordLatency(ms: (now - pts) * 1000)
                    forwarder.deliver(result, snapshot: pipeline.metrics.snapshotIfDue(now: pts))
                } catch {
                    forwarder.fail(error)
                }
            }
            camera.start()
            status = .running
        } catch {
            status = .failed(String(describing: error))
        }
    }

    /// 입력 카메라 목록. 우리 가상 카메라는 뺀다 (고르면 자기 출력을 다시 입력받는 고리가 된다).
    private static func inputDevices() -> [CameraDeviceInfo] {
        CameraSource.availableDevices().filter { $0.id != VirtualCameraIDs.deviceUUID.uuidString
            && $0.name != VirtualCameraIDs.deviceName }
    }

    private var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }

    func selectDevice(_ id: String) {
        guard id != selectedDeviceID, let camera else { return }
        selectedDeviceID = id
        do {
            try camera.configure(deviceID: id)
            resetMetrics()
        } catch {
            status = .failed(String(describing: error))
        }
    }

    /// 측정값만 비운다 (평활·추적 상태는 유지). 처리 큐에서 실행한다.
    func resetMetrics() {
        guard let camera, let pipeline else { return }
        camera.queue.async { pipeline.metrics.reset() }
        metrics = nil
    }

    func resetCorrection() {
        settings.params = BeautyParams()
    }

    // MARK: 프리셋

    /// 지금 슬라이더 값과 똑같은 프리셋 이름.
    var activePresetName: String? {
        presets.first { $0.params == settings.params }?.name
    }

    func applyPreset(_ preset: Preset) {
        settings.params = preset.params
    }

    func presetExists(named name: String) -> Bool {
        presetStore.contains(name: name)
    }

    /// 같은 이름이 있으면 덮어쓴다. 이름이 비었거나 너무 길면 PresetError.
    func savePreset(named name: String) throws {
        try presetStore.save(name: name, params: settings.params)
        presets = presetStore.presets
        presetMessage = nil
    }

    func deletePreset(_ preset: Preset) {
        presetStore.delete(id: preset.id)
        presets = presetStore.presets
    }

    func openCameraPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 처리 큐 → 메인

    fileprivate func didProduce(_ result: FrameResult, snapshot: MetricsSnapshot?) {
        sink?.display(result.output, landmarks: showLandmarks ? result.landmarks : [])
        let cameraStatus = virtualCamera.status
        if cameraStatus != virtualCameraStatus { virtualCameraStatus = cameraStatus }
        if let snapshot { metrics = snapshot }
    }

    fileprivate func didFail(_ error: Error) {
        status = .failed(String(describing: error))
        camera?.stop()
    }
}

/// 캡처 큐에서 만든 결과를 메인 스레드의 컨트롤러로 넘긴다.
private final class FrameForwarder: @unchecked Sendable {
    // 메인 큐 클로저 안에서만 읽는다
    private weak var controller: PreviewController?
    private let failed = Atomic(false)

    init(controller: PreviewController) {
        self.controller = controller
    }

    func deliver(_ result: FrameResult, snapshot: MetricsSnapshot?) {
        let box = UncheckedBox(value: result)
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                controller?.didProduce(box.value, snapshot: snapshot)
            }
        }
    }

    func fail(_ error: Error) {
        guard !failed.swap(true) else { return } // 같은 오류를 프레임마다 올리지 않는다
        let box = UncheckedBox(value: error)
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                controller?.didFail(box.value)
            }
        }
    }
}

/// 아주 작은 잠금 기반 원자 값.
private final class Atomic<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func swap(_ newValue: Value) -> Value {
        lock.withLock {
            let old = value
            value = newValue
            return old
        }
    }
}
