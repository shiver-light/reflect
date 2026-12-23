#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT_DIR/ios"

MODE="${1:-debug}"
DEVICE_UDID="${2:-${REFLECT_IOS_UDID:-}}"

if [[ "$MODE" == "-h" || "$MODE" == "--help" ]]; then
  cat <<EOF
Usage: $(basename "$0") [debug|release] [device_udid]

Generates the Xcode project (if xcodegen is available), builds Reflect for a physical iPhone,
and installs + launches it via xcrun devicectl.
Environment overrides:
  DEVELOPER_DIR     Default: /Applications/Xcode.app/Contents/Developer
  REFLECT_IOS_UDID  Target physical device UDID (auto-detected if omitted)
  REFLECT_BUNDLE_ID Default: com.p5xp9mkcp2.reflect
EOF
  exit 0
fi

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUNDLE_ID="${REFLECT_BUNDLE_ID:-com.p5xp9mkcp2.reflect}"

case "$MODE" in
  debug|Debug)
    CONFIG="Debug"
    ;;
  release|Release)
    CONFIG="Release"
    ;;
  *)
    echo "Error: invalid mode '$MODE'. Expected 'debug' or 'release'." >&2
    exit 1
    ;;
esac

if [[ -z "$DEVICE_UDID" ]]; then
  DEVICE_UDID=$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -n 1 || true)
fi

if [[ -z "$DEVICE_UDID" ]]; then
  echo "Error: no connected physical iOS device found. Pass UDID as 2nd argument or set REFLECT_IOS_UDID." >&2
  xcrun devicectl list devices 2>/dev/null || true
  exit 1
fi

cd "$IOS_DIR"
if command -v xcodegen >/dev/null 2>&1; then
  echo "==> Generating Xcode project..."
  xcodegen generate >/dev/null
fi

echo "==> Building iOS ($CONFIG) for device $DEVICE_UDID..."
xcodebuild \
  -project Reflect.xcodeproj \
  -scheme Reflect \
  -configuration "$CONFIG" \
  -destination "id=$DEVICE_UDID" \
  -derivedDataPath build \
  -allowProvisioningUpdates \
  build

APP_PATH="$IOS_DIR/build/Build/Products/${CONFIG}-iphoneos/Reflect.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: built app not found at $APP_PATH" >&2
  exit 1
fi

echo "==> Installing $APP_PATH..."
xcrun devicectl device install app --device "$DEVICE_UDID" "$APP_PATH"

echo "==> Launching $BUNDLE_ID..."
xcrun devicectl device process launch --device "$DEVICE_UDID" "$BUNDLE_ID"
