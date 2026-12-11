# NoMakeUp — 작업 규칙

Mac 카메라 영상의 얼굴 형태(얼굴 폭·눈 크기 등)를 실시간 보정해 가상 카메라로 내보내는 앱.
설계는 `docs/ARCHITECTURE.md`, 결정 근거는 `docs/DECISIONS.md`, 빌드·측정은 `docs/SETUP.md`.

## 구조

- `Packages/NoMakeUpKit` — 파이프라인 전부 (Landmarks → Rig → Warp·Skin → Pipeline, Metrics, Capture) + `nomakeup-bench` 측정 도구 + 테스트
- `App/` — Phase 0 미리보기 앱 (SwiftUI). `project.yml` 로 `xcodegen generate` (xcodeproj 는 커밋 안 함)
- `CameraExtension/` — 가상 카메라 "NoMakeUp Camera" (CMIO 시스템 확장). 보정은 안 하고 앱이 싱크에 넣은 프레임을 통화 앱에 전달만 한다 (D-003)
- `Shared/` — 앱·확장 공용 ID (번들 ID·장치/스트림 UUID·형식). 장치 UUID 를 바꾸면 통화 앱의 카메라 선택이 풀린다

## 모르면 틀리는 것

- **좌표**: 패키지 전체가 픽셀·원점 왼쪽 위·픽셀 중심 +0.5. Vision 좌표 변환은 `VisionLandmarkProvider` 한 곳에서만.
- **셰이더 = CPU 기준 구현**: `WarpShaderSource.swift` 와 `WarpField.swift` 는 같은 수식이어야 한다. 한쪽만 고치면 골든 테스트가 실패한다 (의도된 장치).
- **피부 셰이더 = CPU 기준 구현**: `SkinShaderSource.swift` 의 마스크·관문·색 함수와 `SkinPlan.swift` 의 `mask(at:color:)`·`SkinGate.value`·`SkinReference.components`·`SkinColor.apply` 는 같은 수식. 목·높은 이마(확장)는 `reference`(볼 기준색)가 있을 때만 켜진다 — 테스트에서 `SkinPlanner.plan` 만 부르면 확장은 꺼진 상태 (D-015). `SkinPlan.downsample`(4) 은 셰이더의 4×4 블록 평균(±1픽셀 쌍선형 4점)과 묶여 있다.
- **부위 색 셰이더 = CPU 기준 구현**: `FeatureShaderSource.swift` ↔ `FeatureColorPlan.swift`. 입술·눈 마스크는 경계가 가늘어 1/4 해상도로 만들면 번진다 — 피부 준비 패스에 합치지 말 것 (D-012). 변형 커널 버퍼 2·3 번이 부위 색 (계획 없으면 양 0 더미).
- **프리셋 호환**: `BeautyParams` 에 필드를 더할 때 `init(from:)` 의 `decodeIfPresent ?? 0` 목록에도 넣는다. 빠지면 옛 프리셋을 못 연다.
- **move 합성 공식**: 단순 합으로 되돌리지 말 것 (D-008). 접힘 테스트(행렬식 > 0.3)가 지킨다.
- **연산 종류 고르기**: 윤곽처럼 겹쳐 하나의 띠를 이루는 이동은 move(가중 평균), 떨어진 독립 부위(입꼬리)는 shift(차례로). 윤곽과 반대로 움직일 수 있는 것을 move 로 두면 압축이 커진다 (D-009). 같은 윤곽점에 여러 슬라이더가 걸리면 연산을 따로 두지 말고 벡터를 합친다.
- **성능 수치는 Release 로만**: `swift run -c release nomakeup-bench …`, 앱 scheme 의 Run 도 Release. HUD 에 빌드 종류 표시.
- **엔진 교체 경계**: 변형 코드는 `FaceRig` 만 본다. 엔진별 점 번호를 WarpPlanner 에 넣지 말 것.
- **스레드**: 프레임 처리는 `CameraSource.queue` 직렬 큐 하나. Vision 만 `FacePipeline.landmarkQueue` 에서 비동기(D-017) — provider 는 그 큐 밖에서 만지지 말 것, 결과는 세대가 맞을 때만 반영. `FacePipeline.settings` 만 잠금으로 보호. UI 관찰 값(`metrics`)은 0.5초마다만 갱신.
- **떨림 측정**: 비동기에선 결과 간격이 고르지 않다 → `JitterMeter.add(…, time:)` 로 시각을 넘긴다. 빼면 등속 움직임도 떨림으로 잡힌다. 벤치(파일)는 동기식(`asyncLandmarks = false`).
- **얼굴 영상**: `samples/` 와 `*.mov`/`*.mp4` 는 커밋 금지 (.gitignore).
- **xcodebuild**: `PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH` 를 앞에 둔다 (MacPorts rsync 함정).
- **가상 카메라 확장**: 번들 이름 = 번들 ID, Info.plist 에 `CFBundlePackageType` SYSX 필수 (XcodeGen 이 안 넣음 → 오류 9). 앱이 `/Applications` 에 있어야 활성화. 확장을 고치면 `scripts/install.sh` 후 앱의 "다시 설치". 실행 중인 앱은 새로 설치된 장치를 못 봐 재실행 필요 (D-014).
- **서명**: 시스템 확장 설치 권한은 프로파일이 필요 → 팀 서명은 자동 서명 + `-allowProvisioningUpdates`. 권한 파일은 xcconfig 의 `NMU_APP_ENTITLEMENTS` 가 고른다 (ad-hoc 은 확장 권한 없는 파일). 번들 ID 를 바꾸면 프리셋·카메라 권한이 사라진다.
- **로그**: zsh 에서 `log` 는 내장 명령과 겹친다 → `/usr/bin/log show …`.

## 검증

```bash
cd Packages/NoMakeUpKit && swift test
```
