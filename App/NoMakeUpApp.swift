// NoMakeUp — Phase 0 스파이크: 미리보기 전용 앱
// 카메라 → Vision 랜드마크 → 평활 → 리그 → Metal 변형 을 실시간으로 보고 단계별 시간·떨림을 잰다.
// Copyright (C) 2026 AIB Inc. (https://www.aib.vote) — GPL-3.0

import SwiftUI

@main
struct NoMakeUpApp: App {
    @State private var controller = PreviewController()

    var body: some Scene {
        WindowGroup("NoMakeUp") {
            ContentView(controller: controller)
                .frame(minWidth: 1040, minHeight: 640)
                .task { await controller.start() }
        }
        .windowResizability(.contentMinSize)
    }
}
