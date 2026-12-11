// 미리보기 + 조절 패널 + 개발자 기능(측정 옵션·HUD, 기본 접힘).

import AppKit
import NoMakeUpKit
import SwiftUI

struct ContentView: View {
    @Bindable var controller: PreviewController
    @State private var showingSavePreset = false
    @State private var presetToDelete: Preset?
    @State private var showingDeveloper = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                PreviewView(controller: controller, mirrored: controller.mirrorPreview)
                statusOverlay
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 32) { // 섹션 사이
                    virtualCameraSection
                    presetSection
                    correctionSection
                    displaySection
                    developerSection
                }
                .padding(16)
            }
            .frame(width: 360)
        }
    }

    // MARK: 상태 안내

    @ViewBuilder
    private var statusOverlay: some View {
        switch controller.status {
        case .idle, .requestingPermission:
            messageCard("카메라 권한을 확인하고 있습니다", detail: "권한 요청 창이 표시되면 허용해 주십시오.")
        case .denied:
            messageCard("카메라 접근 권한이 없습니다",
                        detail: "시스템 설정 → 개인정보 보호 및 보안 → 카메라에서 NoMakeUp 을 허용한 후 다시 시도해 주십시오.") {
                Button { controller.openCameraPrivacySettings() } label: {
                    Label("시스템 설정 열기", systemImage: "gearshape")
                }
                retryButton
            }
        case .noCamera:
            messageCard("카메라를 찾을 수 없습니다", detail: "카메라를 연결한 후 다시 시도해 주십시오.") {
                retryButton
            }
        case .failed(let message):
            messageCard("처리 중 오류가 발생했습니다", detail: message) {
                retryButton
            }
        case .running:
            if let rate = controller.metrics?.faceRate, rate < 0.05, (controller.metrics?.frames ?? 0) > 30 {
                Label("얼굴이 감지되지 않습니다. 화면 중앙에 얼굴을 맞춰 주십시오.", systemImage: "face.dashed")
                    .font(.callout)
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 16)
            }
        }
    }

    private var retryButton: some View {
        Button { Task { await controller.start() } } label: {
            Label("다시 시도", systemImage: "arrow.clockwise")
        }
    }

    private func messageCard<Actions: View>(_ title: String, detail: String,
                                            @ViewBuilder actions: () -> Actions = { EmptyView() }) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack { actions() }
        }
        .padding(20)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 가상 카메라

    private var virtualCameraSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("가상 카메라").font(.headline)
            virtualCameraBody
                .buttonStyle(PanelButtonStyle())
        }
        .task { controller.installer.refresh() }
    }

    @ViewBuilder
    private var virtualCameraBody: some View {
        let installer = controller.installer
        switch installer.state {
        case .checking:
            Text("설치 상태를 확인하고 있습니다…").font(.callout).foregroundStyle(.secondary)
        case .installing:
            Text("설치를 요청하고 있습니다…").font(.callout).foregroundStyle(.secondary)
        case .notInstalled:
            Text("Google Meet·Zoom 등 통화 앱에 보정된 영상을 보내려면 가상 카메라를 설치해 주십시오.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button { installer.install() } label: {
                Label("가상 카메라 설치", systemImage: "video.badge.plus")
            }
        case .needsApplicationsFolder:
            Text("가상 카메라는 앱이 응용 프로그램 폴더에 있을 때만 설치할 수 있습니다. NoMakeUp 을 응용 프로그램 폴더로 옮긴 후 다시 실행해 주십시오.")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .awaitingApproval:
            Text("시스템 설정 → 개인정보 보호 및 보안 → 확장 프로그램에서 NoMakeUp 의 카메라 확장을 허용해 주십시오.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { installer.openExtensionSettings() } label: {
                    Label("시스템 설정 열기", systemImage: "gearshape")
                }
                Button { installer.refresh() } label: {
                    Label("다시 확인", systemImage: "arrow.clockwise")
                }
                .fixedSize()
            }
        case .needsReboot:
            Text("Mac 을 재시동한 후 사용할 수 있습니다.").font(.callout).foregroundStyle(.orange)
        case .failed(let message):
            Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            Button { installer.install() } label: {
                Label("다시 설치", systemImage: "arrow.clockwise")
            }
        case .installed:
            switch controller.virtualCameraStatus {
            case .sending:
                Label("통화 앱의 카메라 목록에서 'NoMakeUp Camera' 를 선택해 주십시오.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            case .notFound where installer.installedDuringSession:
                // 실행 중인 앱은 설치 뒤에 생긴 카메라 장치를 보지 못한다 → 다시 실행해야 연결된다
                Label("설치가 완료되었습니다. 앱을 다시 실행하면 가상 카메라에 연결됩니다.", systemImage: "arrow.clockwise.circle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button { installer.relaunch() } label: {
                    Label("앱 다시 실행", systemImage: "arrow.clockwise")
                }
            case .notFound:
                Label("설치되었습니다. 카메라 확장 연결을 기다리고 있습니다.", systemImage: "hourglass")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Button { installer.install() } label: {
                Label("다시 설치", systemImage: "arrow.clockwise")
            }
        }
    }

    // MARK: 조절

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("프리셋").font(.headline)
                Spacer()
                if let name = controller.activePresetName {
                    Text("적용 중: \(name)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            // 세 버튼이 행 폭을 정확히 채운다 (간격 8pt 통일). 불러오기가 남는 폭을 모두 차지하고 나머지는 내용 폭.
            // macOS 기본 Menu 는 배경이 내용 폭에 고정돼 frame 을 늘려도 빈 여백만 생기므로 공통 스타일로 그린다.
            HStack(spacing: 8) {
                Menu {
                    ForEach(controller.presets) { preset in
                        Button(preset.name) { controller.applyPreset(preset) }
                    }
                } label: {
                    MenuButtonLabel(title: "불러오기", systemImage: "tray.and.arrow.up")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .disabled(controller.presets.isEmpty)

                Button { showingSavePreset = true } label: {
                    Label("저장…", systemImage: "square.and.arrow.down")
                }
                .fixedSize()

                Menu {
                    ForEach(controller.presets) { preset in
                        Button(preset.name, role: .destructive) { presetToDelete = preset }
                    }
                } label: {
                    MenuButtonLabel(title: "삭제", systemImage: "trash")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(controller.presets.isEmpty)
            }
            .buttonStyle(PanelButtonStyle())
            if let message = controller.presetMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .sheet(isPresented: $showingSavePreset) {
            SavePresetSheet(controller: controller, initialName: controller.activePresetName ?? "")
        }
        .confirmationDialog(
            "'\(presetToDelete?.name ?? "")' 프리셋을 삭제하시겠습니까?",
            isPresented: Binding(get: { presetToDelete != nil }, set: { if !$0 { presetToDelete = nil } }),
            presenting: presetToDelete
        ) { preset in
            Button("삭제", role: .destructive) { controller.deletePreset(preset) }
        } message: { _ in
            Text("삭제한 프리셋은 복구할 수 없습니다. 현재 슬라이더 값은 변경되지 않습니다.")
        }
    }

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("얼굴 보정").font(.headline)
                Spacer()
                Toggle("켜기", isOn: $controller.settings.correctionEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Text("형태").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 6)
            SliderRow(title: "얼굴 크기", hint: "이목구비를 포함한 얼굴 전체를 축소(−)하거나 확대(+)합니다.",
                      value: $controller.settings.params.faceSize)
            SliderRow(title: "얼굴 폭", hint: "볼과 턱의 윤곽을 좁히거나(−) 넓힙니다(+).",
                      value: $controller.settings.params.faceWidth)
            SliderRow(title: "턱 길이", hint: "턱 끝을 올려 짧게(−) 하거나 내려 길게(+) 합니다.",
                      value: $controller.settings.params.chinLength)
            SliderRow(title: "턱선", hint: "턱 모서리를 안으로 넣어 갸름하게(−) 하거나 밖으로 내어 각지게(+) 합니다.",
                      value: $controller.settings.params.jawline)
            SliderRow(title: "눈 크기", hint: "두 눈을 축소(−)하거나 확대(+)합니다.",
                      value: $controller.settings.params.eyeSize)
            SliderRow(title: "코 폭", hint: "콧볼을 좁히거나(−) 넓힙니다(+).",
                      value: $controller.settings.params.noseWidth)
            SliderRow(title: "코 길이", hint: "코끝을 올려 짧게(−) 하거나 내려 길게(+) 합니다.",
                      value: $controller.settings.params.noseLength)
            SliderRow(title: "입 폭", hint: "입꼬리를 안쪽(−) 또는 바깥쪽(+)으로 이동합니다.",
                      value: $controller.settings.params.mouthWidth)
            SliderRow(title: "입 크기", hint: "입 전체를 축소(−)하거나 확대(+)합니다.",
                      value: $controller.settings.params.mouthSize)

            Text("피부").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 16)
            SliderRow(title: "피부 보정", hint: "눈·눈썹·입술을 제외한 얼굴 피부의 잡티와 모공을 정돈합니다.",
                      value: $controller.settings.params.skinSmooth, range: 0...1)
            SliderRow(title: "밝기", hint: "얼굴 피부를 어둡게(−) 또는 밝게(+) 조정합니다.",
                      value: $controller.settings.params.skinBrightness)
            SliderRow(title: "톤", hint: "피부 톤을 차갑게(−) 또는 따뜻하게(+) 조정합니다.",
                      value: $controller.settings.params.skinTone)
            SliderRow(title: "혈색", hint: "붉은기를 줄이거나(−) 혈색을 더합니다(+).",
                      value: $controller.settings.params.skinRedness)

            Text("부위 색").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 16)
            SliderRow(title: "입술 색", hint: "입술 본래의 색을 연하게(−) 또는 진하게(+) 조정합니다. 입안과 치아는 제외됩니다.",
                      value: $controller.settings.params.lipColor)
            SliderRow(title: "눈 밝기", hint: "눈동자와 흰자위를 어둡게(−) 또는 밝고 또렷하게(+) 조정합니다.",
                      value: $controller.settings.params.eyeBrightness)
            HStack {
                Spacer()
                Button { controller.resetCorrection() } label: {
                    Label("슬라이더 초기화", systemImage: "arrow.counterclockwise")
                }
                .controlSize(.small)
            }
            .padding(.top, 4)
        }
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("표시").font(.headline)
            Toggle("좌우 반전 (미리보기에만 적용)", isOn: $controller.mirrorPreview)
            Toggle("카메라 30fps 고정", isOn: $controller.lockFrameRate)
            Text("끄면 어두운 곳에서 카메라가 15fps 로 내려가 통화 화면이 끊겨 보일 수 있습니다. 켜면 매끄럽지만 어두운 곳에서는 화면이 어두워질 수 있습니다 (밝기 슬라이더로 보완).")
                .font(.caption).foregroundStyle(.secondary)
            if controller.devices.count > 1 {
                Picker("카메라", selection: Binding(
                    get: { controller.selectedDeviceID ?? "" },
                    set: { controller.selectDevice($0) })) {
                    ForEach(controller.devices) { Text($0.name).tag($0.id) }
                }
            }
        }
    }

    // MARK: 개발자 기능 (기본 접힘)

    private var developerSection: some View {
        DisclosureGroup(isExpanded: $showingDeveloper) {
            VStack(alignment: .leading, spacing: 24) {
                Toggle("랜드마크 점 표시", isOn: $controller.showLandmarks)
                measurementOptionsSection
                MetricsPanel(controller: controller)
            }
            .padding(.top, 10)
        } label: {
            Label("개발자 기능", systemImage: "hammer")
                .font(.headline)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation { showingDeveloper.toggle() } } // 제목을 눌러도 펼친다
        }
    }

    private var measurementOptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("측정 옵션").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Toggle("랜드마크 비동기 (프레임이 Vision 을 기다리지 않음)", isOn: $controller.settings.asyncLandmarks)
            Picker("얼굴 찾기", selection: $controller.settings.redetectInterval) {
                Text("매 프레임").tag(1)
                Text("5프레임마다").tag(5)
                Text("15프레임마다").tag(15)
            }
            Picker("Vision 입력", selection: $controller.settings.visionScale) {
                Text("원본").tag(Float(1))
                Text("절반 크기").tag(Float(0.5))
            }
            Picker("랜드마크", selection: $controller.settings.landmarkEveryNFrames) {
                Text("매 프레임").tag(1)
                Text("2프레임마다").tag(2)
            }
            Toggle("평활 (One-Euro)", isOn: $controller.settings.smoothingEnabled)
            if controller.settings.smoothingEnabled {
                LabeledSlider(title: "정지 차단 주파수", value: $controller.settings.smoothing.minCutoff,
                              range: 0.1...5, format: "%.1f Hz")
                LabeledSlider(title: "속도 계수 (beta)", value: $controller.settings.smoothing.beta,
                              range: 0...6, format: "%.1f")
            }
            Text("옵션을 변경한 후에는 아래의 '측정 초기화'로 이전 수치를 지워 주십시오.")
                .font(.caption).foregroundStyle(.secondary)

            YawFadeControls(tuning: $controller.settings.tuning)
        }
    }
}

/// 옆얼굴 형태 보정 감쇠 기준 (D-018 조정용). 값은 리그 yaw — 폭 비(넓은 쪽 ÷ 좁은 쪽)를 같이 보여 준다.
/// 시작을 끝 위로 올리면 끝을 같이 밀어 올린다.
private struct YawFadeControls: View {
    @Binding var tuning: WarpTuning
    private let defaults = WarpTuning()

    private func ratio(_ yaw: Float) -> String {
        let a = min(abs(yaw), 0.999)
        return String(format: "%.2f · 폭 비 %.1f배", yaw, (1 + a) / (1 - a))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("옆얼굴 보정 (형태)").font(.callout.weight(.semibold)).padding(.top, 6)
            row("줄기 시작", value: Binding(
                get: { tuning.yawFadeStart },
                set: { v in
                    tuning.yawFadeStart = v
                    if tuning.yawFadeEnd < v + 0.05 { tuning.yawFadeEnd = min(1, v + 0.05) }
                }), range: 0.2...0.95)
            row("0 이 되는 곳", value: Binding(
                get: { tuning.yawFadeEnd },
                set: { v in tuning.yawFadeEnd = max(v, min(1, tuning.yawFadeStart + 0.05)) }),
                range: 0.25...1)
            HStack {
                Text("아래 HUD 의 '고개 돌림'·'형태 보정 세기'를 보며 고개를 돌려 맞춥니다. 1.00 = 완전 옆얼굴.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("기본값") {
                    tuning.yawFadeStart = defaults.yawFadeStart
                    tuning.yawFadeEnd = defaults.yawFadeEnd
                }
                .controlSize(.small)
            }
        }
    }

    private func row(_ title: String, value: Binding<Float>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(ratio(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }),
                   in: range)
        }
    }
}

/// 패널의 꽉 찬 버튼: 배경이 주어진 폭을 모두 채운다 (Menu 에도 .menuStyle(.button) 으로 적용).
private struct PanelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.10)))
                .foregroundStyle(isEnabled ? .primary : .tertiary)
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// 메뉴 버튼 라벨: 아이콘 + 제목 + 아래 화살표 (기본 화살표는 스타일과 함께 숨긴다).
private struct MenuButtonLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
            Image(systemName: "chevron.down").font(.caption2)
        }
    }
}

/// 내부 값 × 100 으로 표시 (기본 -1 ~ 1 → -100 ~ 100).
private struct SliderRow: View {
    let title: String
    let hint: String
    @Binding var value: Float
    var range: ClosedRange<Double> = -1...1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value * 100).rounded()))").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value) }, set: { value = Float($0) }), in: range)
            Text(hint).font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: format, value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value) }, set: { value = Float($0) }), in: range)
        }
    }
}

/// 프리셋 이름 입력. 같은 이름이 있으면 버튼이 '덮어쓰기' 로 바뀐다 (확인을 따로 묻지 않는다).
private struct SavePresetSheet: View {
    let controller: PreviewController
    @State var name: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(controller: PreviewController, initialName: String) {
        self.controller = controller
        _name = State(initialValue: initialName)
    }

    var body: some View {
        let overwriting = controller.presetExists(named: name)
        VStack(alignment: .leading, spacing: 12) {
            Text("현재 값을 프리셋으로 저장").font(.headline)
            TextField("프리셋 이름 (예: 회의용)", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if overwriting {
                Text("같은 이름의 프리셋이 있습니다. 저장하면 해당 프리셋이 현재 값으로 대체됩니다.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    Label(overwriting ? "덮어쓰기" : "저장", systemImage: "square.and.arrow.down")
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func save() {
        do {
            try controller.savePreset(named: name)
            dismiss()
        } catch {
            self.error = String(describing: error)
        }
    }
}

// MARK: - 측정 HUD

private struct MetricsPanel: View {
    let controller: PreviewController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("측정").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(controller.buildConfiguration).font(.caption).foregroundStyle(.secondary)
            }
            if let m = controller.metrics {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        Text("p50").foregroundStyle(.secondary)
                        Text("p95").foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    timingRow("랜드마크", m.landmark, target: 10, limit: 20)
                    timingRow("평활·리그", m.rig, target: nil, limit: nil)
                    timingRow("GPU (변형·색)", m.gpu, target: 2, limit: 5)
                    timingRow("프레임 전체", m.total, target: 16, limit: 33)
                    timingRow("캡처→도착 (카메라)", m.arrival, target: nil, limit: nil)
                    timingRow("가상 카메라 전달", m.send, target: nil, limit: nil)
                    timingRow("캡처→출력", m.latency, target: nil, limit: nil)
                }
                .font(.callout.monospacedDigit())

                Divider()
                valueRow("떨림 (원시)", m.jitterRawPercent.map { String(format: "%.3f%%", $0) },
                         color: nil)
                valueRow("떨림 (평활 후)", m.jitterSmoothedPercent.map { String(format: "%.3f%%", $0) },
                         color: m.jitterSmoothedPercent.map { grade($0, target: 0.3, limit: 0.6) })
                valueRow("얼굴 검출률", m.faceRate.map { String(format: "%.0f%%", $0 * 100) }, color: nil)
                valueRow("fps · 폐기", "\(m.fps.map { String(format: "%.1f", $0) } ?? "-") · \(m.droppedFrames)",
                         color: m.droppedFrames > 0 ? .orange : nil)
                Divider()
                // 옆얼굴 보정 기준을 정하기 위한 순간 값 (0.5초마다 갱신)
                valueRow("고개 돌림 (폭 비)", m.pose.map { String(format: "%+.2f · %.1f배", $0.rigYaw, $0.widthRatio) },
                         color: nil)
                valueRow("Vision 각도", m.pose.flatMap { $0.engineYawDegrees }.map { String(format: "%+.0f°", $0) },
                         color: nil)
                valueRow("형태 보정 세기", m.pose.map { String(format: "%.0f%%", $0.shapeGain * 100) },
                         color: m.pose.map { $0.shapeGain > 0.99 ? .green : ($0.shapeGain > 0.01 ? .orange : .red) })
                Text("떨림 수치는 얼굴을 움직이지 않은 상태에서 확인해 주십시오 (눈 사이 거리 대비 %).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("측정하고 있습니다…").foregroundStyle(.secondary)
            }
            HStack {
                Button { controller.resetMetrics() } label: {
                    Label("측정 초기화", systemImage: "arrow.counterclockwise")
                }
                Button { copyReport() } label: {
                    Label("측정값 복사", systemImage: "doc.on.doc")
                }
                    .disabled(controller.metrics == nil)
            }
            .controlSize(.small)
        }
    }

    private func timingRow(_ name: String, _ p: Percentiles?, target: Double?, limit: Double?) -> some View {
        GridRow {
            Text(name)
            Text(p.map { String(format: "%.2f", $0.p50) } ?? "-")
            Text(p.map { String(format: "%.2f", $0.p95) } ?? "-")
                .foregroundStyle(p.flatMap { value in
                    target.flatMap { t in limit.map { l in grade(value.p95, target: t, limit: l) } }
                } ?? .primary)
        }
    }

    private func valueRow(_ name: String, _ value: String?, color: Color?) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(value ?? "-").monospacedDigit().foregroundStyle(color ?? .primary)
        }
        .font(.callout)
    }

    private func grade(_ value: Double, target: Double, limit: Double) -> Color {
        value <= target ? .green : (value <= limit ? .orange : .red)
    }

    private func copyReport() {
        guard let m = controller.metrics else { return }
        let s = controller.settings
        let p = s.params
        func v(_ x: Float) -> Int { Int((x * 100).rounded()) }
        let title = String(
            format: "NoMakeUp 측정 (%@) — 얼굴 찾기 %d프레임마다 · 랜드마크 %d프레임마다 · 평활 %@ (%.1fHz, beta %.1f)",
            controller.buildConfiguration, s.redetectInterval, s.landmarkEveryNFrames,
            s.smoothingEnabled ? "켬" : "끔", s.smoothing.minCutoff, s.smoothing.beta)
            + "\n형태: 얼굴 크기 \(v(p.faceSize)) · 얼굴 폭 \(v(p.faceWidth)) · 턱 길이 \(v(p.chinLength)) · 턱선 \(v(p.jawline)) · 눈 \(v(p.eyeSize))"
            + " · 코 폭 \(v(p.noseWidth)) · 코 길이 \(v(p.noseLength)) · 입 폭 \(v(p.mouthWidth)) · 입 크기 \(v(p.mouthSize))"
            + "\n피부: 보정 \(v(p.skinSmooth)) · 밝기 \(v(p.skinBrightness)) · 톤 \(v(p.skinTone)) · 혈색 \(v(p.skinRedness))"
            + "\n부위 색: 입술 \(v(p.lipColor)) · 눈 밝기 \(v(p.eyeBrightness))"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(m.report(title: title), forType: .string)
    }
}
