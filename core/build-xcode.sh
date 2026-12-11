#!/bin/sh
# Xcode "Rust core" build phase: builds libnotch_core.a for every arch in $ARCHS into
# $DERIVED_FILE_DIR/rust (linked through OTHER_LDFLAGS) and refreshes the UniFFI Swift bindings.
set -eu
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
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
    # MACOSX_DEPLOYMENT_TARGET comes from Xcode's environment; rustc reads it as is.
    cargo build --lib $flag --target "$t"
    libs="$libs target/$t/$profile/libnotch_core.a"
    [ -n "$first" ] || first="target/$t/$profile/libnotch_core.dylib"
done
lipo -create $libs -output "$out/libnotch_core.a"

cargo run -q --bin uniffi-bindgen -- generate --library "$first" --language swift --out-dir "$out/gen"
# Copy only on change so an unchanged API does not trigger a Swift recompile.
put() { cmp -s "$1" "$2" || cp "$1" "$2"; }
mkdir -p "$SRCROOT/ClangNotch/RustCore" "$SRCROOT/core/bindings"
put "$out/gen/notch_core.swift" "$SRCROOT/ClangNotch/RustCore/notch_core.swift"
put "$out/gen/notch_coreFFI.h" "$SRCROOT/core/bindings/notch_coreFFI.h"
put "$out/gen/notch_coreFFI.modulemap" "$SRCROOT/core/bindings/notch_coreFFI.modulemap"
