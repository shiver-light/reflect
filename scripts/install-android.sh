#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANDROID_DIR="$ROOT_DIR/android"

MODE="${1:-debug}"
DEVICE_SERIAL="${2:-${ANDROID_SERIAL:-}}"

if [[ "$MODE" == "-h" || "$MODE" == "--help" ]]; then
  cat <<EOF
Usage: $(basename "$0") [debug|release] [device_serial]

Builds the Reflect Android APK and installs it onto a connected device via adb.
Environment overrides:
  JAVA_HOME       Default: /Applications/GoLand.app/Contents/jbr/Contents/Home
  ANDROID_HOME    Default: \$HOME/Library/Android/sdk
  ANDROID_SERIAL  Target adb device serial (optional)
EOF
  exit 0
fi

export JAVA_HOME="${JAVA_HOME:-/Applications/GoLand.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"

case "$MODE" in
  debug|Debug)
    TASK="assembleDebug"
    APK_PATH="$ANDROID_DIR/app/build/outputs/apk/debug/app-debug.apk"
    ;;
  release|Release)
    TASK="assembleRelease"
    APK_PATH="$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk"
    UNSIGNED_APK_PATH="$ANDROID_DIR/app/build/outputs/apk/release/app-release-unsigned.apk"
    ;;
  *)
    echo "Error: invalid mode '$MODE'. Expected 'debug' or 'release'." >&2
    exit 1
    ;;
esac

ADB_BIN="${ANDROID_HOME}/platform-tools/adb"
if [[ ! -x "$ADB_BIN" ]]; then
  ADB_BIN="$(command -v adb || true)"
fi
if [[ -z "$ADB_BIN" ]]; then
  echo "Error: adb not found. Check ANDROID_HOME=$ANDROID_HOME" >&2
  exit 1
fi

echo "==> Building Android ($MODE)..."
cd "$ANDROID_DIR"
./gradlew "$TASK" --no-daemon --console=plain

if [[ "$MODE" == "release" || "$MODE" == "Release" ]]; then
  if [[ ! -f "$APK_PATH" && -f "${UNSIGNED_APK_PATH:-}" ]]; then
    echo "Error: release APK is unsigned ($UNSIGNED_APK_PATH)." >&2
    echo "Configure signingConfigs.release in android/app/build.gradle.kts before installing a release build." >&2
    exit 1
  fi
fi

if [[ ! -f "$APK_PATH" ]]; then
  echo "Error: APK not found at $APK_PATH" >&2
  exit 1
fi

ADB_ARGS=()
if [[ -n "$DEVICE_SERIAL" ]]; then
  ADB_ARGS=(-s "$DEVICE_SERIAL")
else
  DEVICES=$("$ADB_BIN" devices | awk 'NR>1 && $2=="device" {print $1}')
  COUNT=$(echo "$DEVICES" | sed '/^$/d' | wc -l | tr -d ' ')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "Error: no Android device connected (check USB debugging / adb devices)." >&2
    exit 1
  elif [[ "$COUNT" -gt 1 ]]; then
    echo "Error: multiple Android devices connected. Pass device serial as 2nd argument:" >&2
    echo "$DEVICES" >&2
    exit 1
  fi
fi

echo "==> Installing $APK_PATH..."
"$ADB_BIN" ${ADB_ARGS[@]+"${ADB_ARGS[@]}"} install -r "$APK_PATH"

echo "==> Launching com.reflect.app/.MainActivity..."
"$ADB_BIN" ${ADB_ARGS[@]+"${ADB_ARGS[@]}"} shell am start -n com.reflect.app/.MainActivity
