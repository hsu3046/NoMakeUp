# ✨ NoMakeUp

## Tagline-en

Rolled out of bed five minutes before the call? NoMakeUp gently reshapes and freshens your face in real time on your Mac — no makeup, no filters that scream "filter."

## Tagline-ko

회의 5분 전에 일어났어도 괜찮아요. NoMakeUp 은 Mac 카메라에 비친 얼굴을 실시간으로 살짝 다듬어 줍니다 — 얼굴 윤곽과 눈·코·입, 피부결과 혈색까지, 티 나지 않게 자연스러운 정도로만.

## Tagline-ja

会議の5分前に起きても大丈夫。NoMakeUp は Mac のカメラに映る顔を、リアルタイムでそっと整えます。輪郭や目・鼻・口、肌の質感や血色まで、「加工っぽさ」が出ない自然な範囲で。

---

## Summary-en

Video calls have a way of catching you at your worst — tired eyes, a puffy jaw, skin that looked fine in the mirror but not under office lights. Most "beauty filters" fix that by painting over your face, and everyone can tell. NoMakeUp takes a quieter route: it finds your face landmarks every frame and nudges the shapes themselves — face width, jawline, eyes, nose, mouth — while smoothing skin only inside your face and leaving the background untouched. Everything runs on your Mac's GPU in about a millisecond, and your favorite settings are saved as presets so tomorrow's call starts exactly where you left off.

## Summary-ko

화상 회의 화면 속 내 얼굴은 왜 늘 거울보다 피곤해 보일까요. 부은 턱선, 작아 보이는 눈, 사무실 조명 아래 칙칙한 피부. 흔한 뷰티 필터는 얼굴 위에 색을 덧칠해서 상대가 바로 알아챕니다. NoMakeUp 은 다르게 접근합니다. 매 프레임 얼굴의 랜드마크를 찾아 얼굴 폭과 턱선, 눈·코·입의 형태 자체를 조금씩 옮기고, 피부 보정은 얼굴 영역 안에서만 해서 배경은 한 픽셀도 바뀌지 않습니다. 입술은 본인 입술색 그대로 진하게, 눈은 흰자위까지 맑게. 이 모든 처리가 Mac 의 GPU 에서 1ms 안팎에 끝나고, 마음에 드는 설정은 프리셋으로 저장돼 다음 회의도 그대로 시작할 수 있어요.

## Summary-ja

ビデオ会議の画面に映る自分は、なぜか鏡よりも疲れて見えるもの。むくんだフェイスライン、小さく見える目、オフィスの照明でくすんだ肌。よくある美顔フィルターは顔の上に色を塗り重ねるので、相手にもすぐ気づかれてしまいます。NoMakeUp のアプローチは控えめです。毎フレーム顔のランドマークを見つけ、顔幅やフェイスライン、目・鼻・口の形そのものを少しずつ動かし、肌の補正は顔の内側だけ。背景は1ピクセルも変わりません。唇は自分の色のまま深みを足し、目は白目まで明るく。すべて Mac の GPU で約1ミリ秒、お気に入りの設定はプリセットに保存して次の会議もそのまま始められます。

---

> **Status — Phase 1 in progress.** The correction pipeline, preview app, presets and the **virtual camera "NoMakeUp Camera"** work (verified in Google Meet on macOS 27.2). The virtual camera needs a build signed with a **paid Apple Developer team**. Not yet: turning the real camera on only while a call app uses it, menu-bar mode. See the [Roadmap](#-roadmap).

---

## ✨ What It Does

- **Reshapes your face, not just its colors** — face size, face width, chin length, an angular (not V-shaped) jawline, eye size, nose width and length, mouth width and size — 9 sliders that move the actual geometry around your landmarks.
- **Keeps the background perfectly still** — every adjustment has a limited radius around facial features, so walls, door frames and anything outside that area stay pixel-identical.
- **Smooths skin only where your skin is** — an edge-preserving filter inside a face mask that excludes eyes, brows and lips, so blemishes fade while eyebrows and outlines stay crisp.
- **Adjusts brightness, tone and flush** — brighten or darken, warm or cool, reduce redness or add a healthy flush, limited to the face area.
- **Deepens your own lip color** — lips get richer (mainly darker, with gentle saturation for pale lips) without shifting hue toward pink or orange; teeth and the inside of the mouth are excluded.
- **Brightens the whole eye** — iris and whites together, while pupils stay dark so the eyes look clear rather than glowing.
- **Saves named presets and remembers your last look** — save "Meeting", "Casual" and so on; your last slider values are restored on the next launch.
- **Fades out gracefully** — when you turn your head too far or the face is lost, corrections ease to zero instead of glitching.
- **Runs in about a millisecond on the GPU** — one Metal compute pass at 1080p (all corrections on: GPU p50 0.65 ms / p95 1.54 ms on an M1 Pro).
- **Ships with measurement tools** — a live HUD and a command-line benchmark report landmark latency, GPU time, jitter and dropped frames, in Release builds only.

---

## 🛠 Tech Stack

| Layer | Technology |
|-------|------------|
| Platform | macOS 15+ · Apple Silicon |
| Language | Swift 6 (strict concurrency) |
| UI | SwiftUI (preview app), AppKit hosting |
| Face landmarks | Apple Vision (`VNDetectFaceLandmarksRequest` revision 3, 76-point constellation) behind a swappable `FaceRig` boundary |
| Image processing | Metal compute shaders (warp, guided-filter skin smoothing, lip/eye color) with CPU reference implementations |
| Capture | AVFoundation (`AVCaptureSession`, IOSurface-backed `CVPixelBuffer`) |
| Smoothing | One-Euro filter per landmark |
| Persistence | `UserDefaults` (JSON presets, schema-tolerant) |
| Project | XcodeGen (`project.yml`) + Swift Package (`NoMakeUpKit`) |
| Tests | Swift Testing — 42 tests incl. GPU-vs-CPU golden tests |

---

## 📦 Installation

Requirements: Apple Silicon Mac, macOS 15 or later, Xcode 27+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
git clone https://github.com/hsu3046/NoMakeUp.git
cd NoMakeUp
xcodegen generate
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH xcodebuild -project NoMakeUp.xcodeproj -scheme NoMakeUp \
  -configuration Release -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/NoMakeUp.app
```

- Allow camera access on first launch.
- The default build is ad-hoc signed: macOS asks for camera permission again after every rebuild, and the **virtual camera cannot be installed**. To sign with your own (paid) team, copy `Support/Signing.local.xcconfig.example` to `Support/Signing.local.xcconfig` and set `DEVELOPMENT_TEAM` (that file is git-ignored), then build with `-allowProvisioningUpdates`.
- **Virtual camera:** run `scripts/install.sh` (build → copy to `/Applications` → launch), click **가상 카메라 설치** in the panel, allow the extension in System Settings → Privacy & Security → Extensions, relaunch the app, then pick **NoMakeUp Camera** in Meet / Zoom / FaceTime.
- The `PATH=…` prefix avoids a known Xcode issue when MacPorts/Homebrew `rsync` shadows the system one.

Run the tests and the benchmark:

```bash
cd Packages/NoMakeUpKit
swift test
swift run -c release nomakeup-bench --synthetic
```

Full build, measurement and troubleshooting notes (Korean): [docs/SETUP.md](docs/SETUP.md). How to use each slider and preset (Korean): [docs/USAGE.md](docs/USAGE.md).

---

## 📁 Project Structure

```
├── App/                          # Preview app (SwiftUI)
│   ├── NoMakeUpApp.swift         # App entry
│   ├── ContentView.swift         # Preview + control panel + developer tools (collapsed)
│   ├── PreviewController.swift   # Camera ↔ pipeline ↔ UI, presets
│   └── PreviewView.swift         # AVSampleBufferDisplayLayer preview, landmark overlay
├── Packages/NoMakeUpKit/         # The whole correction pipeline (shared by app and bench)
│   ├── Sources/NoMakeUpKit/
│   │   ├── Capture/              # Camera and video-file sources
│   │   ├── Landmarks/            # Vision provider (only place that converts Vision coordinates)
│   │   ├── Rig/                  # FaceRig: engine-independent face geometry, One-Euro smoothing
│   │   ├── Warp/                 # Planner (sliders → ops), CPU field, Metal shader & renderer
│   │   ├── Skin/                 # Face mask + 1/4-res guided filter, skin color
│   │   ├── Feature/              # Lip color & eye brightness (full-res polygon masks)
│   │   ├── Presets/              # PresetStore (UserDefaults JSON)
│   │   ├── Pipeline/             # FacePipeline: frame → landmarks → rig → plans → GPU
│   │   └── Metrics/              # Rolling percentiles, jitter, HUD report
│   ├── Sources/NoMakeUpBench/    # `nomakeup-bench` CLI (synthetic & recorded-video runs)
│   └── Tests/NoMakeUpKitTests/   # Rig, warp math, fold test, GPU golden, skin, feature color, presets
├── Support/                      # Info.plist, entitlements, signing xcconfig
├── assets/icon.icon/             # App icon (Icon Composer)
├── docs/                         # Design, decisions, setup, usage, measurement log (Korean)
├── project.yml                   # XcodeGen project definition
└── LICENSE                       # GPL-3.0
```

Design notes worth knowing before you change code:

- **Shader = CPU reference.** Every Metal function has a Swift twin (`WarpField`, `SkinPlan`, `FeatureColorPlan`); golden tests fail if only one side changes.
- **Coordinates** are pixels, origin top-left, pixel centers at +0.5, everywhere in the package.
- **Engine boundary.** Warp code only sees `FaceRig`; swapping Vision for another landmark engine should not touch the planner.
- **Performance numbers come from Release builds only.**

Details: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) · [docs/DECISIONS.md](docs/DECISIONS.md) · [docs/PHASE0.md](docs/PHASE0.md)

---

## 🗺 Roadmap

- [x] Phase 0 — preview app, Vision landmarks, One-Euro smoothing, Metal warp
- [x] Shape sliders: face size/width, chin length, angular jawline, eyes, nose width/length, mouth width/size
- [x] Skin smoothing, brightness, tone, flush (face mask only)
- [x] Lip color and eye brightness
- [x] Named presets + restore last values
- [ ] Phase 0 sign-off on real faces — landmark p95, jitter, "natural at 50%" check ([docs/PHASE0.md](docs/PHASE0.md))
- [x] Phase 1 — CoreMediaIO camera extension ("NoMakeUp Camera"), verified in Google Meet
- [ ] Phase 1 — camera on only while a call app uses it; check Zoom, FaceTime, Teams
- [ ] Phase 2 — head-turn compensation polish, occlusion handling (hands, glasses)
- [ ] Phase 3 — menu-bar UI, onboarding, Developer ID signing & notarization, DMG

---

## 🤝 Contributing

Contributions are welcome! Please follow these steps:

1. Fork the repository
2. Create a feature branch (`git checkout -b feat/amazing-feature`)
3. Commit your changes (`git commit -m 'feat(scope): add amazing feature'`)
4. Push to the branch (`git push origin feat/amazing-feature`)
5. Open a Pull Request

Please run `swift test` in `Packages/NoMakeUpKit` before opening a PR, and never commit face recordings (`samples/`, `*.mov`, `*.mp4` are git-ignored for that reason).

---

## 📄 License

This project is licensed under the [GNU General Public License v3.0](https://www.gnu.org/licenses/gpl-3.0.html).

---

*Built by [AIB Inc.](https://www.aib.vote) · © 2026 AIB Inc.*
