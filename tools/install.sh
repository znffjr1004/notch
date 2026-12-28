#!/bin/bash
# 받아 둔 이 저장소를 빌드해 /Applications 에 넣고 실행한다. 새 버전을 쓸 때도 `git pull` 뒤에 다시 돌린다.
# 빌드가 실패하면 쓰던 앱은 그대로다. 바꿀 때 이전 앱은 휴지통으로 간다.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "$1" >&2; exit 1; }

# xcode-select 가 명령줄 도구를 가리키고 있으면 앱을 빌드하지 못한다.
if ! xcodebuild -version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    xcodebuild -version >/dev/null 2>&1 || fail "Xcode 가 필요합니다. 설치하고 한 번 연 뒤에 다시 실행하세요."
fi
# core/build-xcode.sh 가 찾는 곳과 같다.
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
cargo --version >/dev/null 2>&1 || fail "Rust 가 필요합니다. 이렇게 설치하고 다시 실행하세요:
  brew install rustup && rustup default stable"

commit=$(git rev-parse --short HEAD 2>/dev/null || echo "git 없음")
echo "빌드 중 ($commit). 처음에는 몇 분 걸립니다."
# 이 Mac 의 아키텍처만: 다른 쪽 Rust 타깃을 받지 않아도 된다.
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release -derivedDataPath build \
    ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO -quiet build
app=build/Build/Products/Release/ClangNotch.app

# macOS 는 권한을 서명한 인증서로 기억한다. 직접 만든 "ClangNotch Local" 이 있으면 그것으로, 없으면 ad-hoc 으로.
identity="ClangNotch Local"
security find-identity -p codesigning | grep -qF "\"$identity\"" || identity=-
codesign --force --sign "$identity" "$app"/Contents/Frameworks/*.dylib
codesign --force --sign "$identity" --entitlements ClangNotch.entitlements "$app"
codesign --verify --deep --strict "$app"

target=/Applications/ClangNotch.app
# 설치한 앱뿐 아니라 켜져 있는 것은 모두: 같은 버전이 떠 있으면 새 앱이 스스로 꺼져 이전 화면이 남는다.
pkill -x ClangNotch || true
for _ in $(seq 50); do pgrep -x ClangNotch >/dev/null || break; sleep 0.1; done
if [ -e "$target" ]; then
    mv "$target" "$HOME/.Trash/ClangNotch $(date +%Y-%m-%d-%H%M%S).app" || {
        open "$target"
        fail "앱을 바꾸지 못했습니다. 시스템 설정 > 개인정보 보호 및 보안 > 앱 관리에서 터미널을 허용하고 다시 실행하세요."
    }
fi
ditto "$app" "$target"
rm -rf "$app"  # 남겨 두면 Spotlight 에 앱이 둘로 보인다
open "$target"
echo "설치했습니다: $(defaults read "$target/Contents/Info.plist" CFBundleShortVersionString) ($commit)"
if [ "$identity" = - ]; then
    echo "고정된 인증서가 없어 손쉬운 사용 같은 권한을 설치할 때마다 다시 줘야 합니다. README 의 설치 항목을 보세요."
fi
