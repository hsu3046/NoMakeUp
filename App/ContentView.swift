// 미리보기 + 조절 패널 + 측정 HUD.

import AppKit
import NoMakeUpKit
import SwiftUI

struct ContentView: View {
    @Bindable var controller: PreviewController
    @State private var showingSavePreset = false
    @State private var presetToDelete: Preset?

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                PreviewView(controller: controller, mirrored: controller.mirrorPreview)
                statusOverlay
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    presetSection
                    correctionSection
                    displaySection
                    measurementOptionsSection
                    MetricsPanel(controller: controller)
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
            messageCard("카메라 권한을 확인하는 중입니다", detail: "권한 창이 떠 있으면 허용해 주세요.")
        case .denied:
            messageCard("카메라 권한이 없습니다",
                        detail: "시스템 설정 → 개인정보 보호 및 보안 → 카메라에서 NoMakeUp 을 켠 뒤 다시 시도하세요.") {
                Button("시스템 설정 열기") { controller.openCameraPrivacySettings() }
                Button("다시 시도") { Task { await controller.start() } }
            }
        case .noCamera:
            messageCard("카메라를 찾지 못했습니다", detail: "카메라를 연결한 뒤 다시 시도하세요.") {
                Button("다시 시도") { Task { await controller.start() } }
            }
        case .failed(let message):
            messageCard("처리 중 오류가 났습니다", detail: message) {
                Button("다시 시도") { Task { await controller.start() } }
            }
        case .running:
            if let rate = controller.metrics?.faceRate, rate < 0.05, (controller.metrics?.frames ?? 0) > 30 {
                Text("얼굴을 찾지 못했습니다 — 화면 가운데에 얼굴을 맞춰 주세요")
                    .font(.callout)
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 16)
            }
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
            HStack {
                Menu("불러오기") {
                    ForEach(controller.presets) { preset in
                        Button(preset.name) { controller.applyPreset(preset) }
                    }
                }
                .disabled(controller.presets.isEmpty)
                Button("현재 값 저장…") { showingSavePreset = true }
                Menu("삭제") {
                    ForEach(controller.presets) { preset in
                        Button(preset.name, role: .destructive) { presetToDelete = preset }
                    }
                }
                .disabled(controller.presets.isEmpty)
            }
            .controlSize(.small)
            if controller.presets.isEmpty {
                Text("저장한 프리셋이 없습니다. 슬라이더 값은 저장하지 않아도 다음 실행에 그대로 복원됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = controller.presetMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .sheet(isPresented: $showingSavePreset) {
            SavePresetSheet(controller: controller, initialName: controller.activePresetName ?? "")
        }
        .confirmationDialog(
            "'\(presetToDelete?.name ?? "")' 프리셋을 삭제할까요?",
            isPresented: Binding(get: { presetToDelete != nil }, set: { if !$0 { presetToDelete = nil } }),
            presenting: presetToDelete
        ) { preset in
            Button("삭제", role: .destructive) { controller.deletePreset(preset) }
        } message: { _ in
            Text("되돌릴 수 없습니다. 지금 슬라이더 값은 바뀌지 않습니다.")
        }
    }

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("보정").font(.headline)
                Spacer()
                Toggle("켜기", isOn: $controller.settings.correctionEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Text("형태").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            SliderRow(title: "얼굴 크기", hint: "− 작게 · + 크게 (이목구비 포함)", value: $controller.settings.params.faceSize)
            SliderRow(title: "얼굴 폭", hint: "− 좁게 · + 넓게", value: $controller.settings.params.faceWidth)
            SliderRow(title: "턱 길이", hint: "− 짧게 · + 길게", value: $controller.settings.params.chinLength)
            SliderRow(title: "턱선", hint: "− 갸름하게 (각 유지) · + 넓게 (각진 턱)", value: $controller.settings.params.jawline)
            SliderRow(title: "눈 크기", hint: "− 작게 · + 크게", value: $controller.settings.params.eyeSize)
            SliderRow(title: "코 폭", hint: "− 좁게 · + 넓게 (콧볼)", value: $controller.settings.params.noseWidth)
            SliderRow(title: "코 길이", hint: "− 짧게 · + 길게 (코끝)", value: $controller.settings.params.noseLength)
            SliderRow(title: "입 폭", hint: "− 좁게 · + 넓게", value: $controller.settings.params.mouthWidth)
            SliderRow(title: "입 크기", hint: "− 작게 · + 크게", value: $controller.settings.params.mouthSize)

            Text("피부 (얼굴 영역만)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 4)
            SliderRow(title: "피부 보정", hint: "잡티·모공을 매끈하게 (눈·눈썹·입술 제외)",
                      value: $controller.settings.params.skinSmooth, range: 0...1)
            SliderRow(title: "밝기", hint: "− 어둡게 · + 밝게", value: $controller.settings.params.skinBrightness)
            SliderRow(title: "톤", hint: "− 차갑게 · + 따뜻하게", value: $controller.settings.params.skinTone)
            SliderRow(title: "혈색", hint: "− 붉은기 줄이기 · + 혈색 더하기", value: $controller.settings.params.skinRedness)

            Text("부위 색").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 4)
            SliderRow(title: "입술 색", hint: "− 연하게 · + 진하게 (입 안·치아 제외)", value: $controller.settings.params.lipColor)
            SliderRow(title: "눈 밝기", hint: "− 어둡게 · + 밝고 또렷하게 (눈동자+흰자위)", value: $controller.settings.params.eyeBrightness)
            Button("슬라이더 초기화") { controller.resetCorrection() }
                .controlSize(.small)
        }
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("표시").font(.headline)
            Toggle("좌우 반전 (미리보기만)", isOn: $controller.mirrorPreview)
            Toggle("랜드마크 점 표시", isOn: $controller.showLandmarks)
            if controller.devices.count > 1 {
                Picker("카메라", selection: Binding(
                    get: { controller.selectedDeviceID ?? "" },
                    set: { controller.selectDevice($0) })) {
                    ForEach(controller.devices) { Text($0.name).tag($0.id) }
                }
            }
        }
    }

    private var measurementOptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("측정 옵션").font(.headline)
            Picker("얼굴 찾기", selection: $controller.settings.redetectInterval) {
                Text("매 프레임").tag(1)
                Text("5프레임마다").tag(5)
                Text("15프레임마다").tag(15)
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
            Text("옵션을 바꾼 뒤에는 아래 '측정 초기화' 로 이전 수치를 비우세요.")
                .font(.caption).foregroundStyle(.secondary)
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
            TextField("이름 (예: 회의용)", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if overwriting {
                Text("같은 이름의 프리셋이 있습니다. 저장하면 그 값을 지금 값으로 바꿉니다.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(overwriting ? "덮어쓰기" : "저장", action: save)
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
                Text("측정").font(.headline)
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
                Text("떨림은 얼굴을 가만히 둔 상태에서 봐야 의미가 있습니다 (눈 사이 거리 대비 %).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("측정 중…").foregroundStyle(.secondary)
            }
            HStack {
                Button("측정 초기화") { controller.resetMetrics() }
                Button("측정값 복사") { copyReport() }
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
