#!/usr/bin/env bash
#
# Cross-compiles Tsnet/cmd/tsnetproxy into a C archive for tvOS device and
# simulator, then packages the slices into TsnetProxy.xcframework.
#
# `gomobile bind` only targets iOS/Android, so this builds the archive
# directly with `go build -buildmode=c-archive` against the Apple TV SDK,
# the same way you'd cross-compile any cgo package for an unsupported
# gomobile target.
#
# Requirements (macOS only — this cannot run in a Linux CI/dev container):
#   - Xcode with the appletvos/appletvsimulator SDKs installed
#   - Go 1.24+ (a newer toolchain will be fetched automatically per
#     Tsnet/go.mod's `go` directive if GOTOOLCHAIN=auto, the default)
#
# Usage:
#   Scripts/build-tsnet-xcframework.sh [output-dir]
#
# Output:
#   <output-dir>/TsnetProxy.xcframework (default: Tsnet/build)

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: this script cross-compiles against Apple SDKs and must run on macOS with Xcode installed." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TSNET_DIR="$REPO_ROOT/Tsnet"
OUT_DIR="${1:-$TSNET_DIR/build}"
WORK_DIR="$OUT_DIR/intermediate"
FRAMEWORK_NAME="TsnetProxy"
MIN_TVOS_VERSION="17.0"
PKG="./cmd/tsnetproxy"

command -v go >/dev/null 2>&1 || { echo "error: go is not installed (or not on PATH)." >&2; exit 1; }
command -v xcrun >/dev/null 2>&1 || { echo "error: xcrun is not available; install Xcode command line tools." >&2; exit 1; }
command -v lipo >/dev/null 2>&1 || { echo "error: lipo is not available; install Xcode command line tools." >&2; exit 1; }

rm -rf "$OUT_DIR"
mkdir -p "$WORK_DIR"

# build_slice <sdk> <goarch> <output-basename>
build_slice() {
  local sdk="$1"
  local goarch="$2"
  local out_base="$3"

  local sysroot cc
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  cc="$(xcrun --sdk "$sdk" -f clang)"

  local version_flag="-mtvos-version-min=$MIN_TVOS_VERSION"
  if [[ "$sdk" == "appletvsimulator" ]]; then
    version_flag="-mtvos-simulator-version-min=$MIN_TVOS_VERSION"
  fi

  echo "==> building $out_base ($sdk/$goarch)"
  (
    cd "$TSNET_DIR"
    CGO_ENABLED=1 \
    GOOS=darwin \
    GOARCH="$goarch" \
    CC="$cc" \
    CGO_CFLAGS="-isysroot $sysroot $version_flag" \
    CGO_LDFLAGS="-isysroot $sysroot $version_flag" \
    go build -buildmode=c-archive -trimpath \
      -o "$WORK_DIR/$out_base.a" "$PKG"
  )
}

build_slice appletvos arm64 tvos-arm64
build_slice appletvsimulator arm64 tvsimulator-arm64
build_slice appletvsimulator x86_64 tvsimulator-x86_64

# All three slices share an identical generated header (it's derived purely
# from the //export comments in proxy.go, not from arch/SDK), so any one of
# them can be used for every -headers argument below.
HEADERS_DIR="$WORK_DIR/headers"
mkdir -p "$HEADERS_DIR"
cp "$WORK_DIR/tvos-arm64.h" "$HEADERS_DIR/tsnetproxy.h"

echo "==> lipo-ing simulator slices into a fat archive"
lipo -create \
  "$WORK_DIR/tvsimulator-arm64.a" \
  "$WORK_DIR/tvsimulator-x86_64.a" \
  -output "$WORK_DIR/tvsimulator-fat.a"

echo "==> creating $FRAMEWORK_NAME.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK_DIR/tvos-arm64.a" -headers "$HEADERS_DIR" \
  -library "$WORK_DIR/tvsimulator-fat.a" -headers "$HEADERS_DIR" \
  -output "$OUT_DIR/$FRAMEWORK_NAME.xcframework"

rm -rf "$WORK_DIR"

echo "==> done: $OUT_DIR/$FRAMEWORK_NAME.xcframework"
echo "    Add it to Swiftfin.xcodeproj (Swiftfin tvOS target) and embed it as a framework."
