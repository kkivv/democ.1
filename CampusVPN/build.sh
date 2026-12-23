#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"
command -v go >/dev/null || { echo 'error: GDAG CampusVPN requires Go 1.24 or newer'; exit 1; }
cd "$SRCROOT/../CampusVPN/native/vpncore"
out="$DERIVED_FILE_DIR/CampusVPN"
mkdir -p "$out"
sdk="$(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)"
export CC="$(xcrun --sdk "$PLATFORM_NAME" --find clang)"
export CGO_ENABLED=1 GOOS=ios
libs=()
for arch in $ARCHS; do
  case "$arch" in
    arm64) export GOARCH=arm64 ;;
    x86_64) export GOARCH=amd64 ;;
    *) exit 2 ;;
  esac
  target="$arch-apple-ios$IPHONEOS_DEPLOYMENT_TARGET"
  if [[ "$PLATFORM_NAME" == iphonesimulator ]]; then target="$target-simulator"; fi
  export CGO_CFLAGS="-target $target -isysroot $sdk" CGO_LDFLAGS="-target $target -isysroot $sdk"
  go build -trimpath -buildvcs=false -buildmode=c-archive -o "$out/$arch.a" .
  libs+=("$out/$arch.a")
done
xcrun lipo -create "${libs[@]}" -output "$out/libCampusVPN.a"
