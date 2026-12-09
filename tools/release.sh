#!/bin/bash
# 공증된 ClangNotch 릴리스를 ~/Desktop/ClangNotch/ClangNotch.dmg에 만든다($OUT으로 변경 가능).
#
# 한 번만 필요한 것:
#   - 키체인의 "Developer ID Application" 인증서(Apple Developer Program;
#     Xcode > Settings > Accounts > Manage Certificates > + > Developer ID Application)
#   - "clangnotch" 프로필(또는 $NOTARY_PROFILE) 아래 저장된 notarytool 자격 증명:
#       xcrun notarytool store-credentials clangnotch --apple-id <Apple ID> --team-id <team ID>
#
# 버전은 프로젝트(MARKETING_VERSION / CURRENT_PROJECT_VERSION)에서 가져오므로 실행 전에
# 올려 둔다. 앱과 디스크 이미지는 각각 공증하고 스테이플링하므로, 앱은 오프라인에서도
# 경고 없이 열리고 앱 내 업데이터가 받아들인다.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${NOTARY_PROFILE:-clangnotch}"
OUT="${OUT:-$HOME/Desktop/ClangNotch/ClangNotch.dmg}"

identity_line=$(security find-identity -v -p codesigning | grep '"Developer ID Application: ' | head -1 || true)
if [ -z "$identity_line" ]; then
    echo "No Developer ID Application certificate in the keychain." >&2
    exit 1
fi
identity=$(sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' <<<"$identity_line")
# 해시로 지정한다: 같은 이름의 인증서가 둘(갱신) 있으면 codesign에서 이름이 모호해진다.
identity_hash=$(awk '{print $2}' <<<"$identity_line")
team=$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<<"$identity")
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "No notarytool credentials under \"$PROFILE\". Run once in a terminal:" >&2
    echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id $team" >&2
    exit 1
fi
echo "Signing as: $identity"

for check in "$ROOT"/tests/*.py; do
    python3 "$check" >/dev/null || { echo "Check failed: $check" >&2; exit 1; }
done

work=$(mktemp -d)
# 여기에 만든 앱 복사본은 LaunchServices에 등록된다. 폴더를 지울 때 함께 없앤다.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
    find "$work" -name "*.app" -type d -prune -exec "$lsregister" -u {} \; 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

# 상태가 어떻게 끝났는지 알려 준다: notarytool은 거부된 제출에도 0으로 종료할 수 있고,
# 로그를 볼 가치가 있는 제출에는 0이 아닌 값으로 종료할 수 있다.
notarize() {
    local result status id
    result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json) || true
    status=$(plutil -extract status raw - <<<"$result" 2>/dev/null) || true
    if [ "$status" != "Accepted" ]; then
        echo "Notarizing $(basename "$1") came back \"$status\":" >&2
        echo "$result" >&2
        id=$(plutil -extract id raw - <<<"$result" 2>/dev/null) || true
        [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2
        exit 1
    fi
    echo "Notarized: $(basename "$1")"
}

# 파생 데이터를 작업 폴더 안에 둔다: 아카이브 중간 산출물에 LaunchServices가 등록하는 앱
# 복사본이 들어 있는데, 공유 DerivedData에서는 실행이 끝난 뒤에도 남았다.
xcodebuild -project "$ROOT/ClangNotch.xcodeproj" -scheme ClangNotch -configuration Release \
    -archivePath "$work/ClangNotch.xcarchive" -derivedDataPath "$work/dd" DEVELOPMENT_TEAM="$team" \
    -allowProvisioningUpdates -quiet archive

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>teamID</key><string>$team</string>
    <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST
# Developer ID, 보안 타임스탬프, get-task-allow 없음으로 다시 서명한다.
xcodebuild -exportArchive -archivePath "$work/ClangNotch.xcarchive" -exportPath "$work/export" \
    -exportOptionsPlist "$work/export.plist" -allowProvisioningUpdates -quiet
app="$work/export/ClangNotch.app"

ditto -c -k --keepParent "$app" "$work/ClangNotch.zip"
notarize "$work/ClangNotch.zip"
xcrun stapler staple -q "$app"

# 작업 폴더에서 만들고 통과한 뒤에만 옮겨, 실패한 실행이 공증되지 않은 이미지를
# 릴리스 이름으로 남기지 않게 한다.
image="$work/ClangNotch.dmg"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/ClangNotch.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -volname ClangNotch -srcfolder "$work/dmg" -format UDZO "$image" -quiet
codesign --sign "$identity_hash" --timestamp "$image"
notarize "$image"
xcrun stapler staple -q "$image"

spctl --assess --type execute -vv "$app"
spctl --assess --type open --context context:primary-signature -vv "$image"
mkdir -p "$(dirname "$OUT")"
mv -f "$image" "$OUT"
version=$(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString)
build=$(defaults read "$app/Contents/Info.plist" CFBundleVersion)
echo "Ready: $OUT ($version, build $build)"
