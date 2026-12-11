# NoMakeUp — 결정 기록

각 결정의 상태는 **제안**(사용자 승인 전) / **확정** / **폐기** 중 하나다.
조사 일자: 2026-12-06. 출처 링크는 맨 아래.

---

## D-001. 가상 카메라는 CMIO 카메라 확장으로 만든다 — 확정 (2026-12-11)

- **결정**: Core Media I/O 카메라 확장(시스템 확장)으로 "NoMakeUp Camera" 장치를 제공한다.
- **이유**: Apple 이 문서화한 현행 방식이고 Xcode 에 전용 템플릿이 있다. 통화 앱마다 플러그인을 만들 필요 없이 카메라를 고르는 모든 앱에서 동작한다.
- **대안**: 통화 앱별 SDK·플러그인(Zoom Apps 등) — 앱마다 따로 만들어야 하고 Meet 에는 해당 경로가 없다.
- **확인한 사실**: 활성화는 `OSSystemExtensionRequest.activationRequest`, 앱은 `/Applications` 에 있어야 하고 사용자가 시스템 설정에서 승인해야 한다 (Apple 문서).
- **확인한 사실 (2026-12-11)**: macOS 27.2.1 에서 활성화 성공(`systemextensionsctl list` → `[activated enabled]`), AVFoundation 카메라 목록에 "NoMakeUp Camera" 표시, Google Meet 에서 보정 영상 송출 확인 (사용자 확인).

## D-002. 얼굴 랜드마크는 Apple Vision 으로 시작하고 교체 가능하게 둔다 — 제안

- **결정**: `DetectFaceLandmarksRequest` 를 쓰되, "얼굴 리그"라는 엔진 중립 구조체 뒤에 둔다.
- **이유**: 외부 의존성이 없어 가장 빨리 측정까지 갈 수 있다. 얼굴 폭·눈 크기에 필요한 영역(윤곽, 눈, 동공, 코, 중심선)을 모두 제공한다.
- **대안과 기각 이유**

| 대안 | 장점 | 기각·보류 이유 |
|---|---|---|
| MediaPipe Face Landmarker (478점) | 정밀, 눈동자 포함 | 공식 Swift 패키지가 iOS 15 전용(`Package.swift` 확인). Mac 에서는 CoreML 변환과 후처리를 직접 해야 함. **Vision 이 Phase 0 기준 미달이면 채택** |
| GPUPixel 래핑 | 슬리밍·큰 눈 필터가 이미 있음 | OpenGL 기반(macOS 에서 폐기 예정), 자체 검출기에 묶여 있어 교체가 어렵다는 제3자 분석 |

- **모르는 것**: Vision 의 프레임당 처리 시간과 떨림. 공개 벤치마크를 찾지 못했다. Phase 0 에서 실측한다.
- **확인한 사실 (2026-12-06, Phase 0)**
  - 점 개수: Revision 1~3 은 65점, Revision 3 은 76점 배치도 지원 (macOS SDK 27.2 헤더 `VNDetectFaceLandmarksRequest.h`). 76점을 쓴다.
  - 구현은 Swift async API 대신 동기식 `VNDetectFaceLandmarksRequest` + `VNSequenceRequestHandler` 로 했다. 프레임 처리 큐에서 순서대로 부르고 단계 시간을 재기 쉽기 때문이다. 같은 모델이다.
  - 얼굴 찾기만의 비용이 M1 Pro Release 에서 p50 약 7.7ms (얼굴 없는 영상). 그래서 얼굴 찾기를 N 프레임에 한 번만 하고 사이는 직전 랜드마크로 상자를 만들어 넘기는 추적 모드를 넣었다 (`inputFaceObservations` 가 있으면 Vision 이 얼굴 찾기를 건너뛴다 — 헤더 설명).

## D-003. 보정 파이프라인은 호스트 앱에서 돌리고 확장은 전달만 한다 — 확정 (2026-12-11)

- **결정**: 호스트 앱이 실제 카메라를 캡처·보정해 확장의 싱크 스트림에 넣는다.
- **이유**
  - 공개 샘플(ldenoue/cameraextension)로 검증된 구조다.
  - 설정이 앱 안에만 있어 앱과 확장 사이의 설정 동기화가 필요 없다.
  - 미리보기와 송출이 같은 파이프라인을 써서 카메라 세션이 하나다.
  - 디버깅이 쉽다. 확장은 빌드마다 재설치해야 하고 디버거를 붙이기 번거롭다.
- **대안**: 확장 안에서 캡처와 보정을 모두 수행. 앱이 꺼져 있어도 동작하는 장점이 있고, macOS 13 이상에서 된다는 개발자 보고가 있다. 다만 Apple 의 공식 확인을 찾지 못했다.
- **대가**: 호스트 앱이 실행 중이어야 한다. 메뉴바 상주와 로그인 시 자동 실행으로 보완하고, 앱이 꺼져 있으면 확장이 안내 화면을 내보낸다.
- **되돌릴 수 있는가**: 파이프라인이 `NoMakeUpKit` 패키지에 있으므로 확장 안으로 옮기는 비용은 작다.

## D-004. 변형은 Metal 프래그먼트 셰이더의 역방향 매핑으로 한다 — 제안

- **결정**: 출력 픽셀마다 원본 좌표를 계산하는 1패스 셰이더. 연산은 "국소 이동"과 "국소 확대" 두 가지, 프레임당 20개 안팎.
- **이유**: 수식이 단순하고 연산마다 영향 반경이 명확해 배경 왜곡을 공간적으로 가둘 수 있다. 1080p 에서 부담이 작을 것으로 예상한다 (미측정).
- **대안**: 격자 메시를 CPU 에서 움직여 GPU 가 래스터화 — 연산이 아주 많아지면 유리하지만 격자 밀도가 정밀도를 제한한다. 연산 수가 크게 늘면 재검토한다.

## D-008. 여러 move 연산은 "가중 평균 방향 × 가장 가까운 연산의 감쇠" 로 합성한다 — 확정 (2026-12-06)

- **문제**: 처음에는 Σ f_i·d_i / max(Σ f_i, 1) 로 합쳤다. 영상이 접히지는 않았지만, 윤곽점 20개의 영향 원이 겹치는 가장자리에서 기울기가 연산 수만큼 더해져 국소적으로 7~10배 압축됐다 (야코비안 행렬식 최소 0.10~0.15). 테스트 "슬라이더 극단값에서도 접힘 없음" 이 잡았다.
- **결정**: D(x) = (Σ f_i·d_i / Σ f_i) · max_i f_i. 기울기가 연산 하나 수준(|d|·1.54/반경)으로 묶인다. 수정 후 행렬식 최소 > 0.3 (테스트 기준).
- **영향**: 셰이더와 CPU 기준 구현 모두 이 식. 골든 테스트가 둘의 일치를 지킨다.

## D-009. 입꼬리처럼 윤곽과 반대로 움직일 수 있는 이동은 shift(차례로 적용)로 둔다 — 확정 (2026-12-06)

- **문제**: 입 폭을 move 로 넣자 "얼굴 넓게 + 입 좁게" 같은 반대 방향 조합에서 입꼬리 바깥(0.5, 0.81 iod)의 행렬식이 0.28 로 기준(0.3) 아래였다. 가중 평균은 반대 방향 벡터 사이에서 가중치가 바뀌는 짧은 구간에 방향이 뒤집혀 기울기가 커진다.
- **결정**: 연산 종류 shift 를 추가한다. scale 과 함께 목록 순서대로 하나씩 적용하고, move 의 가중 평균에는 섞지 않는다. 차례로 합성한 변형의 행렬식은 각 행렬식의 곱이라 하나씩의 한계(1 − 1.54·|d|/반경)가 유지된다. 수정 후 최소 0.346.
- **기준**: 같은 자리에 겹쳐 윤곽을 이루는 연산은 move (D-008), 서로 떨어진 독립 부위는 scale·shift.

## D-010. 피부 보정은 얼굴 마스크 + 1/4 해상도 가이드 필터, 적용은 변형 커널 안에서 — 확정 (2026-12-06)

- **결정**: 랜드마크로 만든 얼굴 다각형(이마는 추정 호)에서 눈·입술·눈썹을 뺀 마스크 안에서만 가이드 필터 스무딩과 밝기·톤·혈색을 적용한다. 마스크·계수는 원본 좌표, 1/4 해상도에서 구하고, 변형 커널이 원본 좌표 p 를 구한 김에 읽어 적용한다.
- **이유**: 사용자 선택 (피부색 마스크는 벽·옷이 같이 뭉개질 수 있음, 주파수 분리는 연산 2~3배). 원본 좌표에서 처리하면 랜드마크를 변형 후 좌표로 옮기는 역산이 필요 없고, 전체 해상도 중간 버퍼·추가 패스가 없다.
- **측정**: 반 해상도로 시작했더니 박스 필터 대역폭 때문에 GPU +1.1ms (p50) 였다. 마스크 계산은 무시할 수준이었고 반경을 1 로 줄여도 +0.55ms → 패스 수 × 픽셀 수가 원인. 1/4 해상도로 바꿔 +0.3ms (docs/PHASE0.md 측정 4).
- **한계**: 목·귀는 보정되지 않는다. 이마 높이는 추정이라 앞머리가 마스크에 들 수 있다 (가이드 필터가 머리카락 경계는 대체로 보존). → 목·이마 위쪽은 D-015 로 보완.

## D-011. 턱선은 "턱 모서리 이동 + 모서리~턱 끝 곧게 펴기" 로 한다 — 확정 (2026-12-06)

- **문제**: 처음 턱선은 아래턱 띠의 윤곽점을 고르게 안으로 당겼다. 턱 끝으로 모이는 V 가 되어 각이 사라졌고, 방향도 얼굴 폭과 반대(+ = 갸름)라 헷갈렸다 (사용자 피드백).
- **결정**: 방향은 얼굴 폭과 같이 − 갸름 · + 넓게. 모양은 각 쪽 턱 모서리 G 를 옮긴 G' 와 턱 끝 옆 C 를 잇는 곧은 선(현)으로 그 사이 윤곽을 편다. 턱 끝 폭은 그대로라 V 가 아니라 모서리 각·턱 끝 각이 남는다.
- **검증**: 합성 윤곽(둥근 반타원)에서 펴기 전 현과의 최대 차이 > 3px → 편 뒤 < 0.5px. 펴기를 단순 감쇠로 바꾸면 이 테스트가 실패하는 것을 확인했다.
- **한계**: 실제 턱이 이미 곧으면 펴는 효과는 작고 모서리 이동(0.07 iod)이 주된 효과다. 실제 얼굴로 세기를 다시 본다.

## D-012. 입술·눈 색은 준비 패스 없이 변형 커널에서 전체 해상도 다각형 거리로 — 확정 (2026-12-06)

- **결정**: 입술 색(혈색·채도)과 눈 밝기는 피부처럼 1/4 해상도 마스크를 만들지 않고, 변형 커널이 원본 좌표 p 에서 입술·눈 다각형까지의 부호 거리를 바로 계산한다. 입술·눈을 감싼 사각형 안 픽셀만 계산한다.
- **이유**: 입술 띠와 눈은 1/4 해상도로 몇 픽셀뿐이라 쌍선형으로 키우면 색이 피부로 번진다. 사각형 밖은 비교 두 번이라 비용이 측정 잡음 수준이다.
- **사용자 선택**: 입술은 "본인 입술색을 진하게/연하게" (색 바꾸기 아님, 입 안·치아 제외), 눈은 "눈동자+흰자위 함께" 밝게.
- **검증**: GPU = CPU 기준 ±2 단계, 입 안·볼·미간은 픽셀 동일. 셰이더에서 입 안 제외를 끄거나 계수 하나만 바꾸면 테스트가 실패하는 것을 확인했다.
- **수정 (같은 날)**: 실제 얼굴에서 입술 색조가 부자연스러웠다. 원인은 Cb·Cr 를 다른 배율로 키우고 Cr 에 상수를 더한 것 → 색상이 돌았다. 두 색차를 같은 배율로 바꾸고 "색상 각도 1.5° 이내" 테스트를 더했다 (옛 수식은 6건 실패). 경계 전이도 윤곽선 가운데로 넓혔다 (0.02 → 0.035 iod).
- **수정 2**: 그래도 +83 에서 채도가 떠 보였다 (형광 주황). 실제 "진한 입술"은 주로 어두워지고 채도는 조금만 오른다 → + 는 Y −12% 가 주효과, 채도는 바이브런스(이미 진하면 거의 그대로). 옛 수식으로 되돌리면 "어둡게"·"진한 입술 채도 배율 < 1.08" 테스트가 실패한다.

## D-013. 프리셋은 UserDefaults JSON, 없는 키는 0 으로 읽는다 — 확정 (2026-12-06)

- **결정**: 이름 붙인 프리셋 여러 개 + 마지막 값 자동 복원 (사용자 선택). 저장소는 UserDefaults (파일 관리·동기화 불필요한 수 KB). 카메라 확장(Phase 1)이 생겨도 보정은 호스트 앱에서 하므로(D-003) 앱 그룹 공유는 아직 필요 없다.
- **호환**: `BeautyParams` 의 디코딩은 키가 없으면 0 → 새 슬라이더가 생겨도 옛 프리셋은 "그 항목 보정 없음"으로 열린다. 읽기 실패한 데이터는 백업 키로 옮겨 다음 저장이 덮어쓰지 않게 한다.

## D-005. 최소 macOS 15, Apple Silicon 전용 — 제안

- **이유**: Swift 6 동시성과 최신 AVFoundation·Metal API 를 그대로 쓸 수 있다. 개발 기기는 macOS 27.2.1. (Vision 은 동기식 VN API 를 써서 OS 제약 요인이 아니게 됐다 — D-002)
- **대가**: macOS 14 이하 사용자 제외.

## D-006. 성능 판정은 Release 빌드의 단계별 측정으로만 한다 — 확정

- **이유**: Debug 빌드는 직접 작성한 Swift 루프만 수십 배 느려져 병목을 오진한다 (다른 프로젝트에서 겪은 사례). Xcode 의 Run 기본값이 Debug 이므로 SETUP 문서에 명시한다.

## D-007. 개발 중 서명은 Apple Development 인증서 + 자동 서명 — 확정 (2026-12-11)

- **이유**: ad-hoc 서명은 빌드마다 서명이 바뀌어 카메라 권한을 매번 다시 묻는다. 시스템 확장 설치 권한(`com.apple.developer.system-extension.install`)은 제한된 권한이라 프로비저닝 프로파일이 있어야 하고, 수동 서명 + 프로파일 없음으로는 앱이 실행되지 않는다.
- **결정**: `Support/Signing.local.xcconfig`(커밋 안 함) 에서 팀·`CODE_SIGN_STYLE = Automatic`·팀용 권한 파일을 고른다. 빌드는 `-allowProvisioningUpdates`. 기본값(팀 없음)은 ad-hoc + 확장 설치 권한 없는 권한 파일이라 누구나 빌드는 된다.
- **번들 ID**: `space.knowai.nomakeup` 유지. 바꾸면 샌드박스 컨테이너가 바뀌어 저장된 프리셋과 카메라 권한이 사라진다.

## D-014. 가상 카메라 구현 세부 — 확정 (2026-12-11)

- **장치 식별**: 장치·스트림 UUID 를 고정(`Shared/VirtualCameraIDs.swift`). 앱은 CMIO 장치 UID 와 스트림 이름("NoMakeUp Camera.sink")으로 싱크를 찾는다 — 스트림 순서에 기대지 않는다. 입력 카메라 목록에서는 자기 장치를 뺀다 (자기 출력을 다시 받는 고리 방지).
- **지연**: 확장은 싱크에서 받은 즉시 소스로 보낸다 (받을 것이 없으면 5ms 뒤 다시). 앱은 싱크 큐에 빈 칸이 있을 때만 넣는다.
- **겪은 실패 1 — 오류 9 "does not appear to belong to any extension categories"**: 원인은 확장 Info.plist 의 `CFBundlePackageType` 누락 (XcodeGen 의 `info:` 는 이 키를 넣지 않는다. Apple 템플릿은 `$(PRODUCT_BUNDLE_PACKAGE_TYPE)` = SYSX). 키 추가로 해결.
- **겪은 실패 2 — 설치는 됐는데 앱이 장치를 못 찾음**: 같은 CMIO 조회 코드를 별도 프로세스로 돌리면 장치·싱크가 보였고, 앱을 다시 실행하자 연결됐다. 실행 중인 프로세스는 설치 뒤 생긴 확장 장치를 보지 못한다(정확한 내부 원인은 미확인). 설치 완료 직후 "앱 다시 실행" 버튼으로 대응.
- **미구현**: 사용 중 통지(통화 앱이 쓸 때만 실제 카메라 켜기), 메뉴바 상주. 지금은 앱이 켜져 있는 동안 계속 보낸다.

---

## D-015. 목·이마 위쪽은 "확장 도형 × 피부색 관문" 으로 넣는다 — 확정 (2026-12-11)

- **문제**: 사용자 보고 — 밝기·톤·혈색·스무딩이 목과 이마 위쪽에 안 걸려 턱선·이마에 색 경계가 생긴다. 원인은 설계: 마스크가 윤곽에서 끝나고(목 없음), 이마는 눈 위 0.75 iod 반타원 추정 + 안쪽 feather 라 실제 이마(≈1.1 iod)의 위쪽이 빠졌다.
- **결정**: 마스크 = max(핵심, 확장 × 관문) × 구멍.
  - 핵심 = 기존 D-010 도형 그대로 (색 무관).
  - 확장 = 같은 폭의 더 높은 이마 호(눈 위 1.3 iod) + 목 사다리꼴(윤곽 1/5·4/5 지점 → 턱 끝 아래 1.4 iod, 아래 반폭 0.8 iod), feather 0.2 iod.
  - 관문 = 볼에서 잰 기준색과 색 방향((Cb, Cr)/Y) 의 상대 차이 0.35→0.7 에서 1→0, 밝기 비 0.3→0.5 (머리카락 제외)·1.4→1.7 (흰 벽·셔츠 제외).
  - 기준색 = 눈 아래 볼 6칸 + 입~턱 1칸 (7×7 픽셀) 의 중앙값, 프레임 사이 20% 평활. 얼굴을 놓치면 비운다. 기준색이 없으면 확장은 꺼진다 (기존 동작).
- **이유**: 사용자 선택 (옵션 B). 도형만 키우면(A) 앞머리·옷깃·스웨터까지 색이 바뀌고, 전체 화면 색 보정(C)은 배경을 바꾼다. 피부색 판정은 새로 넣는 구역에만 써서, D-010 이 피하려던 "벽·옷이 같이 뭉개짐" 이 얼굴 본체에는 생기지 않는다.
- **측정**: GPU p50 +0.01~0.02ms (잡음 수준), 기준색 측정 CPU 0.002ms (PHASE0 측정 6).
- **한계**: 목 사다리꼴 안의 피부색 비슷한 배경(베이지 벽·나무)은 일부 보정될 수 있다. 귀는 여전히 밖. 관문 문턱은 합성 색으로만 맞췄다 — 실제 얼굴에서 목 그늘이 빠지거나 머리카락이 들면 `SkinGate` 값을 조정.

## D-016. 통화 랙 1차 대응: 얼굴 찾기 5프레임마다(추적) + 30fps 고정 옵션 + 지연 내역 HUD — 확정 (2026-12-11)

- **근거**: PHASE0 측정 7 — 프레임 처리의 90% 이상이 Vision(28/62ms), fps 15.9, 캡처→출력 243ms 중 앱 처리 ~30ms.
- **결정**: `redetectInterval` 기본 1 → 5 (얼굴 찾기를 건너뛰는 프레임은 직전 상자로 랜드마크만, 놓치면 바로 다시 찾기). 카메라 30fps 고정 토글(기본 켬, UserDefaults 저장). HUD 에 캡처→도착·가상 카메라 전달.
- **기각**: Vision 입력 절반 크기 — 얼굴 찾기 비용이 원본과 같았다(9.44ms). 옵션으로만 남김.
- **결과** (PHASE0 측정 7, 실제 얼굴): 랜드마크 p50 33 → 18ms, 캡처→출력 p50 142 → 105ms, fps 26.5 → 30. 떨림 악화 없음. 남은 지연은 카메라 쪽 ~84ms + 처리 ~20ms (p95 42ms).
- **다음 후보**: Vision 을 별도 큐로 분리 → D-017 에서 진행.

## D-017. 랜드마크 비동기 — Vision 을 전용 큐로, 프레임은 기다리지 않음 — 확정 (2026-12-11)

- **근거**: D-016 뒤에도 프레임 처리 p50 20 / p95 42ms 중 Vision 이 17 / 39ms. p95 가 프레임 간격(33ms)을 넘는다.
- **결정**: `FacePipeline` 이 Vision 을 `landmarkQueue`(직렬)에서 돌린다. 처리 큐는 ① 끝난 결과를 꺼내 평활·리그 갱신 ② 작업자가 쉬면 이번 프레임 제출 ③ 최근 리그로 즉시 그림. 잠금 슬롯(바쁨·결과·세대), `reset()` 은 세대 증가로 늦게 온 결과를 버림. 평활은 결과를 만든 프레임의 시각으로.
- **대가**: 보정이 1~2 프레임(33~67ms) 전 얼굴 위치를 쓴다. 빠르게 움직이면 보정이 살짝 따라온다.
- **함께 고침**: 떨림 측정이 고른 간격을 가정 → 결과가 2프레임 만에 오면 등속 움직임도 떨림으로 잡혔다. 시각을 쓰는 나눗셈 차분으로 (고른 간격에선 기존과 동일, 테스트로 박제).
- **옵션**: 개발자 기능 "랜드마크 비동기" (기본 켬). 벤치 파일 측정은 동기식.
- **결과** (PHASE0 측정 8): 프레임 처리 p50 19.3 → 1.6ms, p95 40 → 5.8ms. 캡처→출력 p50 102 → 82ms, p95 133 → 93ms.
- **떨림**: 정지 상태 비교 시도 (PHASE0 측정 8) — 두 모드 모두 순간 튐이 있어 HUD(3초 제곱 평균)로는 판정 불가. 조용한 구간 한 쌍은 동기 0.34% / 비동기 0.51%. 측정기 잡음 정규화(간격 가중치 6/Σw²)도 같이 고쳤다.
- **남은 확인**: 통화에서 눈에 보이는 떨림 차이가 있는지. 지표로 가르려면 녹화 영상 실시간 재생 비교 또는 중앙값 지표.

## 조사 요약

### 기존 제품

| 제품 | 확인된 기능 | 얼굴 변형 |
|---|---|---|
| Zoom / Meet / Teams 내장 | 피부 보정 | 확인 안 됨 |
| WarmCam (Mac) | 피부 스무딩, 조명, 배경 흐림 | 언급 없음 |
| CosmeCam (Mac) | 메이크업, NDI Tools 필요 | 언급 없음 |
| Filter On Me (Mac/Win) | 얼굴 슬리밍, 턱선, 눈 크기, 월 $7.99 (판매사·제3자 목록 기준) | 있음. "Mac 실시간에는 부적합" 리뷰와 엇갈림 |
| Streamfog | AR·뷰티 효과 | 슬리밍 언급 없음 |

### 기존 리포 (2026-12-06 `gh api` 조회)

| 리포 | 별 | 최근 푸시 | 라이선스 | 쓸모 |
|---|---|---|---|---|
| ldenoue/cameraextension | 90 | 2022-07 | MIT | 소스+싱크 스트림 뼈대, 사용 여부 조회 |
| noppefoxwolf/CIFilterCam | 20 | 2024-03 | MIT | 필터형 가상 카메라 예제 |
| Halle/OffcutsCam | 8 | 2022-09 | 없음 | 블로그 3부작 참고 (코드 복사 불가) |
| pixpark/gpupixel | 2,524 | 2026-09 | Apache-2.0 | 슬리밍·큰 눈 수식 참고 |
| MetalPetal/MetalPetal | 2,203 | 2024-04 | MIT | Metal 파이프라인 참고 (도입 안 함) |
| gouthamvgk/facemesh_coreml_tf | 79 | 2022-04 | Apache-2.0 | B안의 모델 변환 출발점 (구버전 468점) |
| google-ai-edge/mediapipe | 38,038 | 2026-12 | Apache-2.0 | B안의 모델 원본 (478점, 256×256 입력) |

얼굴 변형까지 갖춘 Mac 가상 카메라 오픈소스는 GitHub 검색과 웹 검색에서 찾지 못했다.

### 확장 설치 관련 포럼 보고

- 2026-08: macOS 26.5.2 에서 Developer ID 서명·공증된 카메라 확장 활성화 실패 보고. Apple DTS 는 확장 이름이 번들 ID 와 다를 때 나는 증상이라고 답했고, sysextd 의 "no policy" 로그는 무시해도 되는 잡음이라고 했다. macOS 27 에서의 동작은 그 글에서 확인되지 않았다.
- 2022-07: 확장 안에서 `AVCaptureDevice` 권한 요청이 macOS 13 에서는 동작(로그인 사용자로 실행), 12.4 에서는 불가(`_cmiodalassistants` 로 실행)라는 개발자 보고. Apple 직원의 답은 없다.
- 2023-07: 확장이 카메라를 쓰려면 확장의 샌드박스 설정에 카메라 권한과 사용 설명 문자열이 필요했다는 개발자 보고.

---

## 출처

- Apple: [Creating a camera extension with Core Media I/O](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o) · [WWDC22 세션](https://developer.apple.com/videos/play/wwdc2022-10022) · [DetectFaceLandmarksRequest](https://developer.apple.com/documentation/vision/detectfacelandmarksrequest) · [Analyzing a selfie and visualizing its content](https://developer.apple.com/documentation/vision/analyzing-a-selfie-and-visualizing-its-content)
- Apple 포럼: [840312 확장 활성화 실패](https://developer.apple.com/forums/thread/840312) · [708293 확장 안 카메라 접근](https://developer.apple.com/forums/thread/708293) · [733269 확장 사용자 경험](https://developer.apple.com/forums/thread/733269) · [710046 서명 오류](https://developer.apple.com/forums/thread/710046) · [707665 CIFilterCam](https://developer.apple.com/forums/thread/707665)
- 리포: [ldenoue/cameraextension](https://github.com/ldenoue/cameraextension) · [noppefoxwolf/CIFilterCam](https://github.com/noppefoxwolf/cifiltercam) · [Halle/OffcutsCam](https://www.github.com/Halle/OffcutsCam) · [pixpark/gpupixel](https://www.github.com/pixpark/gpupixel) · [MetalPetal](https://github.com/MetalPetal/MetalPetal) · [gouthamvgk/facemesh_coreml_tf](https://github.com/gouthamvgk/facemesh_coreml_tf)
- MediaPipe: [Face Landmarker](https://developers.google.com/edge/mediapipe/solutions/vision/face_landmarker)
- 제품: [WarmCam](https://apps.apple.com/app/id6778601602) · [CosmeCam](https://apps.apple.com/jp/app/cosmecam/id1598762752?l=en-US) · [Filter On Me](https://www.filteronme.com/webcam-filters) · [AlternativeTo: FilterOnMe](https://alternativeto.net/software/filteronme/about) · [Streamfog](https://streamfog.com/beauty/)
- 글: [DEV Community 리뷰](https://dev.to/rajeshkumaryadavdotcom/developers-can-also-look-better-on-ms-teams-ag3) · [HackerNoon: beauty filters](https://hackernoon.com/beauty-filters-are-a-computer-vision-problem-not-a-makeup-problem) · [Syndicode: face morphing with Metal](https://syndicode.com/blog/computer-vision-on-mobile/) · [TechCrunch: Meet portrait touch-up](https://techcrunch.com/2023/10/19/google-meet-now-lets-you-apply-a-skin-smoothing-effect-with-its-new-portrait-touch-up-mode)
