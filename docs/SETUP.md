# NoMakeUp — 개발 환경과 Phase 0 측정 방법

## 준비물

- Apple Silicon Mac, macOS 15 이상 (개발 기기: M1 Pro, macOS 27.2.1)
- Xcode 27 이상, XcodeGen (`brew install xcodegen`)
- (선택) 개발 팀 서명: `Support/Signing.local.xcconfig.example` 을 `Support/Signing.local.xcconfig` 로 복사하고 팀 ID 를 넣는다.
  ad-hoc 서명이면 빌드할 때마다 카메라 권한을 다시 묻고, **가상 카메라는 설치되지 않는다**.
- 가상 카메라까지 쓰려면: **유료 Apple Developer 팀** + Xcode 에 그 계정 로그인. 팀 서명은 자동 서명이라 `xcodebuild` 에 `-allowProvisioningUpdates` 를 붙인다 (시스템 확장 설치 권한은 프로비저닝 프로파일이 있어야 서명된다).

## 빌드와 실행

```bash
xcodegen generate
```

```bash
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH xcodebuild -project NoMakeUp.xcodeproj -scheme NoMakeUp -configuration Release -derivedDataPath build/DerivedData build
```

```bash
open build/DerivedData/Build/Products/Release/NoMakeUp.app
```

- **성능 수치는 Release 빌드에서만 믿는다.** Debug 는 직접 작성한 Swift 루프만 수십 배 느려져 병목을 잘못 짚게 된다. Xcode 의 Run 도 이 프로젝트에서는 Release 로 설정해 두었다 (`project.yml` 의 scheme). HUD 오른쪽 위에 빌드 종류가 표시된다.
- **아이콘이 안 보이거나 예전 것으로 보이면** 번들은 정상이고 시스템 아이콘 캐시 문제다. 다시 빌드해도 `.app` 폴더 자체의 수정 시각은 안 바뀌어 캐시가 갱신되지 않는다. 앱을 종료하고 아래를 실행한 뒤 다시 연다.

```bash
touch build/DerivedData/Build/Products/Release/NoMakeUp.app && /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f build/DerivedData/Build/Products/Release/NoMakeUp.app
```

- `PATH` 를 앞에 두는 이유: MacPorts/Homebrew 의 rsync 가 PATH 앞에 있으면 Xcode 의 일부 단계가 실패한다 (현재 빌드에는 영향 없음, 아카이브 시 필요).

## 가상 카메라 개발 루프

확장은 앱이 `/Applications` 에 있어야 활성화되고, Xcode 의 Run 으로는 갱신되지 않는다.

```bash
scripts/install.sh
```

- 빌드(팀 서명이면 프로파일 자동 갱신) → `/Applications/NoMakeUp.app` 교체 → 실행.
- **확장 코드를 고쳤으면** 앱의 **다시 설치**를 눌러 새 확장으로 교체한다 (같은 버전이어도 교체하도록 해 두었다). 앱 코드만 고쳤으면 필요 없다.
- 상태 확인과 로그 (`log` 는 zsh 내장 명령과 겹치므로 전체 경로로):

```bash
systemextensionsctl list
```

```bash
/usr/bin/log show --last 5m --info --predicate 'process == "space.knowai.nomakeup.camera"'
```

- 확장이 보내는 주요 로그: `소스 스트림 시작`(통화 앱이 카메라를 켬), `싱크 스트림 시작`(앱이 연결됨).
- 앱 쪽 확인: 패널의 가상 카메라 상태가 "선택해 주십시오"(초록)면 싱크 스트림에 프레임을 넣고 있다.

## 테스트

```bash
cd Packages/NoMakeUpKit && swift test
```

| 테스트 | 지키는 것 |
|---|---|
| 얼굴 리그 | 축·눈 사이 거리·턱 끝, 윤곽 순서, roll, yaw 추정 |
| 변형 계획 | 슬라이더 0 이면 연산 없음, 좁히기 방향, 턱 끝 고정, 얼굴 크기, 턱 길이, 턱선(모서리 이동·모서리~턱 끝 곧게·턱 끝 고정), 코 폭·코 길이(윗입술 1px 미만), 입 폭·입 크기 방향, 고개 돌림 시 꺼짐 |
| 변형 수식 | 영향 범위 밖 정확히 항등, 형태 슬라이더 9개 극단값 조합에서도 국소 압축 3배 이내 (행렬식 > 0.3) |
| Metal 골든 | 연산 없음 = 원본과 픽셀 동일, GPU 출력 = CPU 기준 구현 ±2 단계 |
| 피부 마스크 | 볼·이마 1, 눈·입술·눈썹·목·배경 0, 가장자리는 중간값을 거친다 |
| 피부 GPU | 밝기·톤·혈색 = CPU 기준 색 연산 ±2 단계, 스무딩이 볼 잡음 분산을 70% 이상 줄임, 마스크 밖은 변형만 한 결과와 픽셀 동일 |
| 부위 색 마스크 | 입술 띠 1, 입 안·볼·눈 0 / 두 눈 안 1, 미간·눈 아래 0, 색 연산 방향 |
| 부위 색 GPU | 입술·눈 = CPU 기준 ±2 단계, 입 안·볼·배경 픽셀 동일, 눈 크기 변형과 함께여도 같은 색 |
| 프리셋 저장소 | 저장·재열기·삭제, 같은 이름 덮어쓰기(id 유지), 빈·긴 이름 거절, 마지막 값 복원, 옛 스키마, 깨진 데이터 백업 |
| 평활 | 정지 잡음 75% 이상 감소, 등속 이동 지연 3프레임 이동량 이내 |

셰이더(`WarpShaderSource.swift`)와 CPU 기준 구현(`WarpField.swift`)은 같은 수식이어야 한다. 하나만 고치면 골든 테스트가 실패한다.
피부도 같다: `SkinShaderSource.swift` 의 `skinMaskAt`·`skinColor` ↔ `SkinPlan.swift` 의 `mask(at:)`·`SkinColor.apply`.
부위 색도 같다: `FeatureShaderSource.swift` 의 `lipMaskAt`·`eyeMaskAt`·`lipColor`·`eyeColor` ↔ `FeatureColorPlan.swift`.

## Phase 0 측정 절차

### 1. 앱에서 실시간 측정

1. 앱을 실행하고 카메라 권한을 허용한다.
2. 오른쪽 패널의 "측정 옵션" 을 고르고 **측정 초기화** 를 누른다.
3. 아래 상황을 각각 10초 이상 유지한 뒤 **측정값 복사** 로 결과를 남긴다.

| 상황 | 보는 수치 |
|---|---|
| 얼굴을 가만히 둠 | 떨림 (평활 후), 랜드마크 p95 |
| 천천히 고개를 좌우로 | 보정이 따라오는지(눈으로), 프레임 전체 p95 |
| 화면 밖으로 나갔다 들어옴 | 보정이 튀지 않고 서서히 빠지고 들어오는지 |

옵션 조합은 최소 아래 네 가지를 비교한다: 얼굴 찾기 매 프레임 / 5프레임 / 15프레임, 그리고 5프레임 + 랜드마크 2프레임마다.

### 2. 녹화 영상으로 같은 조건 비교

실시간 측정은 매번 조건이 달라진다. 같은 영상으로 설정만 바꿔 비교하려면:

1. QuickTime Player → 파일 → 새로운 동영상 녹화 → FaceTime HD 카메라로 20~30초 녹화 (가만히 10초, 고개 돌리기 10초, 화면 밖 나갔다 들어오기).
2. `samples/` 폴더에 저장한다 (저장소에 올라가지 않는다).
3. 실행:

```bash
cd Packages/NoMakeUpKit && swift run -c release nomakeup-bench ../../samples/face.mov --sweep
```

얼굴 없이 GPU 변형과 Vision 호출의 바닥 비용만 볼 때:

```bash
cd Packages/NoMakeUpKit && swift run -c release nomakeup-bench --synthetic
```

### 3. 통과 기준 (설계 9장)

| 지표 | 목표 | 한계 |
|---|---|---|
| 랜드마크 p95 | ≤ 10ms | 20ms |
| 변형 GPU | ≤ 2ms | 5ms |
| 프레임 전체 p95 | ≤ 16ms | 33ms |
| 떨림 (평활 후, 정지) | ≤ 0.3% | 0.6% |
| 슬라이더 50% | 눈으로 자연스러움 | — |

한계를 넘으면 설계 7장의 순서(얼굴 찾기 생략 → 랜드마크 격 프레임 → 720p → MediaPipe)로 대응한다. 결과는 `docs/PHASE0.md` 에 기록한다.
