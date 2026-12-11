// NoMakeUp Camera 시스템 확장의 설치(활성화)·상태 확인.
//
// - 앱이 /Applications 에 있어야 활성화할 수 있다 (Apple 문서).
// - 처음 설치하면 사용자가 시스템 설정에서 허용해야 한다. macOS 26 이후로는
//   "개인정보 보호 및 보안 → 확장 프로그램" 쪽에 있다 (OBS 포럼 보고). 이 앱은 허용을 대신 누르지 않는다.
// - 요청 콜백은 메인 큐로 받는다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import AppKit
import Observation
import SystemExtensions

@MainActor
@Observable
final class VirtualCameraInstaller {
    enum State: Equatable {
        case checking
        case notInstalled
        /// 앱이 /Applications 밖에서 실행 중이라 설치할 수 없다
        case needsApplicationsFolder
        case installing
        /// 설치 요청은 됐고 사용자가 시스템 설정에서 허용해야 한다
        case awaitingApproval
        case installed
        /// 확장 교체가 끝나려면 재시동이 필요하다
        case needsReboot
        case failed(String)
    }

    private(set) var state: State = .checking
    /// 이 실행 중에 설치를 마쳤는지. 실행 중인 앱은 새로 생긴 장치를 보지 못해 다시 실행해야 연결된다 (실측 2026-12-11).
    private(set) var installedDuringSession = false
    @ObservationIgnored private var delegate: RequestDelegate?

    var isInApplicationsFolder: Bool {
        Bundle.main.bundleURL.path.hasPrefix("/Applications/")
    }

    /// 실행 시 한 번: 설치 여부만 묻는다 (아무것도 바꾸지 않는다).
    func refresh() {
        submit(OSSystemExtensionRequest.propertiesRequest(
            forExtensionWithIdentifier: VirtualCameraIDs.extensionBundleID, queue: .main), deactivation: false)
    }

    /// 설치 또는 같은 확장의 새 버전으로 교체.
    func install() {
        guard isInApplicationsFolder else {
            state = .needsApplicationsFolder
            return
        }
        state = .installing
        submit(OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: VirtualCameraIDs.extensionBundleID, queue: .main), deactivation: false)
    }

    func uninstall() {
        state = .checking
        submit(OSSystemExtensionRequest.deactivationRequest(
            forExtensionWithIdentifier: VirtualCameraIDs.extensionBundleID, queue: .main), deactivation: true)
    }

    func openExtensionSettings() {
        // 확장 허용 화면. 열리지 않는 버전이면 개인정보 보호 및 보안으로.
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
            "x-apple.systempreferences:com.apple.preference.security",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    /// 같은 앱을 새로 띄우고 이 앱은 끝낸다.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func submit(_ request: OSSystemExtensionRequest, deactivation: Bool) {
        let delegate = RequestDelegate(owner: self, deactivation: deactivation)
        self.delegate = delegate
        request.delegate = delegate
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: 콜백 (메인 큐)

    fileprivate func didFindProperties(enabled: Bool, awaitingApproval: Bool) {
        if enabled {
            state = .installed
        } else if awaitingApproval {
            state = .awaitingApproval
        } else {
            state = isInApplicationsFolder ? .notInstalled : .needsApplicationsFolder
        }
    }

    fileprivate func needsUserApproval() {
        state = .awaitingApproval
    }

    fileprivate func didFinish(_ result: OSSystemExtensionRequest.Result, wasDeactivation: Bool) {
        switch result {
        case .completed:
            state = wasDeactivation ? .notInstalled : .installed
            if !wasDeactivation { installedDuringSession = true }
        case .willCompleteAfterReboot: state = .needsReboot
        @unknown default: state = .installed
        }
    }

    fileprivate func didFail(_ error: Error) {
        let code = (error as NSError).code
        // 사용자에게 보일 문구. 원래 코드도 함께 남긴다.
        let message: String
        switch OSSystemExtensionError.Code(rawValue: code) {
        case .extensionNotFound:
            message = "앱 안에서 카메라 확장을 찾지 못했습니다 (\(code))"
        case .unsupportedParentBundleLocation:
            state = .needsApplicationsFolder
            return
        case .codeSignatureInvalid:
            message = "확장 서명이 올바르지 않습니다 (\(code)). 개발 팀 서명으로 다시 빌드해 주십시오."
        case .requestCanceled:
            message = "설치가 취소되었습니다"
        case .authorizationRequired:
            message = "설치 권한이 필요합니다 (\(code))"
        default:
            message = "\(error.localizedDescription) (\(code))"
        }
        state = .failed(message)
    }
}

/// OSSystemExtensionRequestDelegate 는 NSObject 여야 해서 따로 둔다. 콜백은 요청에 준 메인 큐에서 온다.
private final class RequestDelegate: NSObject, OSSystemExtensionRequestDelegate, @unchecked Sendable {
    private weak var owner: VirtualCameraInstaller?
    private let deactivation: Bool

    @MainActor init(owner: VirtualCameraInstaller, deactivation: Bool) {
        self.owner = owner
        self.deactivation = deactivation
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // 같은 버전이어도 교체한다 (개발 중 빌드마다 바뀐 확장을 반영)
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        MainActor.assumeIsolated { owner?.needsUserApproval() }
    }

    func request(_ request: OSSystemExtensionRequest,
                 didFinishWithResult result: OSSystemExtensionRequest.Result) {
        MainActor.assumeIsolated { owner?.didFinish(result, wasDeactivation: deactivation) }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        MainActor.assumeIsolated { owner?.didFail(error) }
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        // 제거 중인 항목은 빼고, 메인으로는 판정 결과(Bool)만 넘긴다
        let current = properties.filter { !$0.isUninstalling }
        let enabled = current.contains { $0.isEnabled }
        let awaiting = current.contains { $0.isAwaitingUserApproval }
        MainActor.assumeIsolated { owner?.didFindProperties(enabled: enabled, awaitingApproval: awaiting) }
    }
}
