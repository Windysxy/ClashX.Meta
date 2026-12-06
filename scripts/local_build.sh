#!/bin/bash
set -euo pipefail

# Safe offline arm64 local build script (ad-hoc signed, never launches app or modifies system proxy).
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="Debug"
if [[ "${1:-}" == "--release" ]]; then
  CONFIG="Release"
fi

cd "$ROOT_DIR"

CORE_GZ="ClashX/Resources/com.metacubex.ClashX.ProxyConfigHelper.meta.gz"
if [ ! -f "$CORE_GZ" ]; then
  echo "Missing bundled mihomo core: $CORE_GZ" >&2
  exit 1
fi

RESTORE_MD5=0
if [[ "$CONFIG" == "Release" ]]; then
  CORE_MD5="$(gzip -dc "$CORE_GZ" | md5 -q)"
  if grep -q "WOSHIZIDONGSHENGCHENGDEA" ClashX/General/ClashProcess.swift; then
    sed -i '' "s/WOSHIZIDONGSHENGCHENGDEA/${CORE_MD5}/g" ClashX/General/ClashProcess.swift
    RESTORE_MD5=1
  fi
fi

cleanup() {
  if [[ "$RESTORE_MD5" == "1" ]]; then
    git checkout -- ClashX/General/ClashProcess.swift 2>/dev/null || true
  fi
}
trap cleanup EXIT

xcodebuild build \
  -project ClashX.xcodeproj \
  -scheme "ClashX Meta" \
  -configuration "$CONFIG" \
  -arch arm64 \
  -derivedDataPath .build-derived \
  -clonedSourcePackagesDirPath .spm-packages \
  CODE_SIGN_IDENTITY="-" \
  DEVELOPMENT_TEAM="" \
  CODE_SIGN_STYLE=Manual \
  OTHER_CODE_SIGN_FLAGS=""

# Unregister the build-derived widget extension so it never shadows /Applications/ClashX Meta.app in WidgetKit.
APPEX_PATH="$ROOT_DIR/.build-derived/Build/Products/$CONFIG/ClashX Meta.app/Contents/PlugIns/ClashXWidgets.appex"
if [ -d "$APPEX_PATH" ]; then
  pluginkit -r "$APPEX_PATH" >/dev/null 2>&1 || true
fi

echo "Built: $ROOT_DIR/.build-derived/Build/Products/$CONFIG/ClashX Meta.app"
