#!/bin/zsh
# NoMakeUp 을 Release 로 빌드해 /Applications 에 설치하고 실행한다.
# 가상 카메라(시스템 확장)는 앱이 /Applications 에 있어야 활성화된다.
# 확장을 고쳤으면 앱의 "다시 설치" 를 눌러야 새 확장으로 교체된다.
#
# 사용: scripts/install.sh            (빌드 + 설치 + 실행)
#       scripts/install.sh --no-build (마지막 빌드를 설치만)
set -euo pipefail
cd "$(dirname "$0")/.."

# MacPorts/Homebrew rsync 가 PATH 앞에 있으면 Xcode 복사가 실패한다
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

PRODUCT=build/DerivedData/Build/Products/Release/NoMakeUp.app
TARGET=/Applications/NoMakeUp.app

if [[ "${1:-}" != "--no-build" ]]; then
  xcodegen generate --quiet
  # 자동 서명이면 프로파일을 만들거나 갱신한다 (Xcode 에 계정 로그인 필요). ad-hoc 이면 영향 없음
  xcodebuild -project NoMakeUp.xcodeproj -scheme NoMakeUp -configuration Release \
    -derivedDataPath build/DerivedData -allowProvisioningUpdates build -quiet
fi

[[ -d "$PRODUCT" ]] || { echo "빌드 결과가 없습니다: $PRODUCT" >&2; exit 1; }

# 실행 중이면 끝낸다 (이 경로의 앱만)
pkill -f "$TARGET/Contents/MacOS/NoMakeUp" 2>/dev/null || true
sleep 0.5

rm -rf "$TARGET"
ditto "$PRODUCT" "$TARGET"
codesign --verify --deep --strict "$TARGET"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET"
open "$TARGET"
echo "설치됨: $TARGET"
