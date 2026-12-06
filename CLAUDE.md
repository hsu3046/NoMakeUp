# NoMakeUp — 작업 규칙

Mac 카메라 영상의 얼굴 형태(얼굴 폭·눈 크기 등)를 실시간 보정해 가상 카메라로 내보내는 앱.
설계는 `docs/ARCHITECTURE.md`, 결정 근거는 `docs/DECISIONS.md`, 빌드·측정은 `docs/SETUP.md`.

## 구조

- `Packages/NoMakeUpKit` — 파이프라인 전부 (Landmarks → Rig → Warp → Pipeline, Metrics, Capture) + `nomakeup-bench` 측정 도구 + 테스트
- `App/` — Phase 0 미리보기 앱 (SwiftUI). `project.yml` 로 `xcodegen generate` (xcodeproj 는 커밋 안 함)
- 카메라 확장(Phase 1)은 아직 없다

## 모르면 틀리는 것

- **좌표**: 패키지 전체가 픽셀·원점 왼쪽 위·픽셀 중심 +0.5. Vision 좌표 변환은 `VisionLandmarkProvider` 한 곳에서만.
- **셰이더 = CPU 기준 구현**: `WarpShaderSource.swift` 와 `WarpField.swift` 는 같은 수식이어야 한다. 한쪽만 고치면 골든 테스트가 실패한다 (의도된 장치).
- **move 합성 공식**: 단순 합으로 되돌리지 말 것 (D-008). 접힘 테스트(행렬식 > 0.3)가 지킨다.
- **성능 수치는 Release 로만**: `swift run -c release nomakeup-bench …`, 앱 scheme 의 Run 도 Release. HUD 에 빌드 종류 표시.
- **엔진 교체 경계**: 변형 코드는 `FaceRig` 만 본다. 엔진별 점 번호를 WarpPlanner 에 넣지 말 것.
- **스레드**: 프레임 처리는 `CameraSource.queue` 직렬 큐 하나. `FacePipeline.settings` 만 잠금으로 보호. UI 관찰 값(`metrics`)은 0.5초마다만 갱신.
- **얼굴 영상**: `samples/` 와 `*.mov`/`*.mp4` 는 커밋 금지 (.gitignore).
- **xcodebuild**: `PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH` 를 앞에 둔다 (MacPorts rsync 함정).

## 검증

```bash
cd Packages/NoMakeUpKit && swift test
```
