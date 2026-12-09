#!/bin/sh
# Xcode "Rust core" 빌드 단계: $ARCHS의 모든 아키텍처용 libnotch_core.a를
# $DERIVED_FILE_DIR/rust에 빌드하고(OTHER_LDFLAGS로 링크) UniFFI Swift 바인딩을 갱신한다.
set -eu
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v cargo >/dev/null || {
    echo "error: cargo not found — brew install rustup && rustup default stable && rustup target add aarch64-apple-darwin x86_64-apple-darwin"
    exit 1
}
cd "$SRCROOT/core"

profile=debug
flag=""
if [ "$CONFIGURATION" = Release ]; then
    profile=release
    flag=--release
fi

out="$DERIVED_FILE_DIR/rust"
mkdir -p "$out/gen"
libs=""
first=""
for a in $ARCHS; do
    case "$a" in
        arm64) t=aarch64-apple-darwin ;;
        x86_64) t=x86_64-apple-darwin ;;
        *) echo "error: unsupported arch: $a"; exit 1 ;;
    esac
    # MACOSX_DEPLOYMENT_TARGET은 Xcode 환경에서 오며, rustc는 그것을 그대로 읽는다.
    cargo build --lib $flag --target "$t"
    libs="$libs target/$t/$profile/libnotch_core.a"
    [ -n "$first" ] || first="target/$t/$profile/libnotch_core.dylib"
done
lipo -create $libs -output "$out/libnotch_core.a"

cargo run -q --bin uniffi-bindgen -- generate --library "$first" --language swift --out-dir "$out/gen"
# 바뀐 경우에만 복사해, 바뀌지 않은 API가 Swift 재컴파일을 일으키지 않게 한다.
put() { cmp -s "$1" "$2" || cp "$1" "$2"; }
mkdir -p "$SRCROOT/ClangNotch/RustCore" "$SRCROOT/core/bindings"
put "$out/gen/notch_core.swift" "$SRCROOT/ClangNotch/RustCore/notch_core.swift"
put "$out/gen/notch_coreFFI.h" "$SRCROOT/core/bindings/notch_coreFFI.h"
put "$out/gen/notch_coreFFI.modulemap" "$SRCROOT/core/bindings/notch_coreFFI.modulemap"
