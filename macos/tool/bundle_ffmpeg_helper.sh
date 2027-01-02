#!/bin/bash
# Bundles and signs a self-contained static FFmpeg helper into
# `Elysium Player.app/Contents/Helpers/ffmpeg` so macOS App Sandbox builds can
# run FFmpeg for KTV WAV mixing and desktop media tasks without hitting EPERM
# (`Operation not permitted`) on external Homebrew binaries (#623).
#
# Modes:
#   1. Xcode Run Script Build Phase (uses TARGET_BUILD_DIR / CONTENTS_FOLDER_PATH / SRCROOT)
#   2. Standalone CLI:
#        ./macos/tool/bundle_ffmpeg_helper.sh --app "build/macos/Build/Products/Release/Elysium Player.app"
#
# Environment knobs:
#   ELYSIUM_SKIP_FFMPEG_HELPER=1     Skip bundling (useful for offline/test-only builds)
#   ELYSIUM_REQUIRE_FFMPEG_HELPER=1  Fail build if helper cannot be obtained
#   ELYSIUM_FFMPEG_HELPER_PATH=...   Use a pre-provided static ffmpeg binary
#   ELYSIUM_FFPROBE_HELPER_PATH=...  Optional pre-provided static ffprobe binary

set -euo pipefail

if [ "${ELYSIUM_SKIP_FFMPEG_HELPER:-0}" = "1" ]; then
  echo "[bundle_ffmpeg_helper] Skipped via ELYSIUM_SKIP_FFMPEG_HELPER=1"
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="${SRCROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
ENTITLEMENTS="${MACOS_DIR}/Runner/FfmpegHelper.entitlements"

APP_CONTENTS_DIR=""
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --app)
      APP_CONTENTS_DIR="$2/Contents"
      shift 2
      ;;
    --sign)
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    *)
      echo "[bundle_ffmpeg_helper] Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [ -z "$APP_CONTENTS_DIR" ]; then
  if [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${CONTENTS_FOLDER_PATH:-}" ]; then
    APP_CONTENTS_DIR="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}"
  else
    echo "[bundle_ffmpeg_helper] Missing TARGET_BUILD_DIR/CONTENTS_FOLDER_PATH or --app <path>" >&2
    exit 1
  fi
fi

if [ ! -f "$ENTITLEMENTS" ]; then
  echo "[bundle_ffmpeg_helper] Missing helper entitlements: $ENTITLEMENTS" >&2
  exit 1
fi

# Determine target architecture (arm64 vs x86_64)
RAW_ARCH="${ARCHS:-$(uname -m)}"
case "$RAW_ARCH" in
  *arm64*)
    TARGET_ARCH="arm64"
    FFMPEG_URL="https://github.com/boul2gom/ffmpeg-build/releases/download/v9.0.2/ffmpeg-osx-arm64.zip"
    FFMPEG_SHA256="1e935c8d5231c75907347ba7b860ff35018466ce1f9f5d44509f5e82bc504e77"
    ;;
  *x86_64*)
    TARGET_ARCH="x86_64"
    FFMPEG_URL="https://github.com/boul2gom/ffmpeg-build/releases/download/v9.0.2/ffmpeg-osx-x64.zip"
    FFMPEG_SHA256="bc6a726fcd237ecae0a3303acb747fe782075dcc069a0f889586821403f9e788"
    ;;
  *)
    echo "[bundle_ffmpeg_helper] Unsupported macOS arch: $RAW_ARCH" >&2
    exit 1
    ;;
esac

CACHE_DIR="${MACOS_DIR}/build_cache/ffmpeg/${TARGET_ARCH}"
CACHED_FFMPEG="${CACHE_DIR}/ffmpeg"
CACHED_FFPROBE="${CACHE_DIR}/ffprobe"
SOURCE_FFMPEG="${ELYSIUM_FFMPEG_HELPER_PATH:-}"
SOURCE_FFPROBE="${ELYSIUM_FFPROBE_HELPER_PATH:-}"

if [ -z "$SOURCE_FFMPEG" ] && [ -x "$CACHED_FFMPEG" ]; then
  SOURCE_FFMPEG="$CACHED_FFMPEG"
fi
if [ -z "$SOURCE_FFPROBE" ] && [ -x "$CACHED_FFPROBE" ]; then
  SOURCE_FFPROBE="$CACHED_FFPROBE"
fi

# Download pinned static FFmpeg release into macos/build_cache/ when absent.
if [ -z "$SOURCE_FFMPEG" ]; then
  mkdir -p "$CACHE_DIR"
  TMP_ZIP="${CACHE_DIR}/ffmpeg-osx-${TARGET_ARCH}.zip.tmp"
  TMP_UNPACK="${CACHE_DIR}/unpack"
  rm -rf "$TMP_ZIP" "$TMP_UNPACK"
  echo "[bundle_ffmpeg_helper] Downloading pinned static FFmpeg (${TARGET_ARCH})..."
  if curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$TMP_ZIP" "$FFMPEG_URL"; then
    ACTUAL_SHA="$(shasum -a 256 "$TMP_ZIP" | awk '{print $1}')"
    if [ "$ACTUAL_SHA" != "$FFMPEG_SHA256" ]; then
      echo "[bundle_ffmpeg_helper] SHA-256 mismatch! expected=${FFMPEG_SHA256} actual=${ACTUAL_SHA}" >&2
      rm -f "$TMP_ZIP"
      if [ "${ELYSIUM_REQUIRE_FFMPEG_HELPER:-0}" = "1" ]; then
        exit 1
      fi
      exit 0
    fi
    mkdir -p "$TMP_UNPACK"
    unzip -qo "$TMP_ZIP" -d "$TMP_UNPACK"
    FOUND_FFMPEG="$(find "$TMP_UNPACK" -type f -name ffmpeg | head -n 1 || true)"
    FOUND_FFPROBE="$(find "$TMP_UNPACK" -type f -name ffprobe | head -n 1 || true)"
    if [ -n "$FOUND_FFMPEG" ]; then
      cp -f "$FOUND_FFMPEG" "$CACHED_FFMPEG"
      chmod 755 "$CACHED_FFMPEG"
      SOURCE_FFMPEG="$CACHED_FFMPEG"
    fi
    if [ -n "$FOUND_FFPROBE" ]; then
      cp -f "$FOUND_FFPROBE" "$CACHED_FFPROBE"
      chmod 755 "$CACHED_FFPROBE"
      SOURCE_FFPROBE="$CACHED_FFPROBE"
    fi
    rm -rf "$TMP_ZIP" "$TMP_UNPACK"
  else
    rm -f "$TMP_ZIP"
    echo "[bundle_ffmpeg_helper] Warning: unable to download static FFmpeg helper (offline or unreachable)." >&2
    if [ "${ELYSIUM_REQUIRE_FFMPEG_HELPER:-0}" = "1" ]; then
      exit 1
    fi
    exit 0
  fi
fi

if [ -z "$SOURCE_FFMPEG" ] || [ ! -f "$SOURCE_FFMPEG" ]; then
  echo "[bundle_ffmpeg_helper] Warning: FFmpeg helper binary not available." >&2
  if [ "${ELYSIUM_REQUIRE_FFMPEG_HELPER:-0}" = "1" ]; then
    exit 1
  fi
  exit 0
fi

HELPERS_DIR="${APP_CONTENTS_DIR}/Helpers"
mkdir -p "$HELPERS_DIR"

sign_helper() {
  local binary_path="$1"
  chmod 755 "$binary_path"
  xattr -cr "$binary_path" 2>/dev/null || true

  local identity="${SIGN_IDENTITY}"
  if [ -z "$identity" ]; then
    identity="-"
  fi

  if [ "$identity" = "-" ]; then
    /usr/bin/codesign --force --sign - --entitlements "$ENTITLEMENTS" "$binary_path"
  else
    local extra_flags=()
    if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = "YES" ]; then
      extra_flags+=(--options runtime)
    fi
    /usr/bin/codesign --force --sign "$identity" --timestamp=none "${extra_flags[@]}" --entitlements "$ENTITLEMENTS" "$binary_path"
  fi
}

cp -f "$SOURCE_FFMPEG" "${HELPERS_DIR}/ffmpeg"
sign_helper "${HELPERS_DIR}/ffmpeg"
echo "[bundle_ffmpeg_helper] Bundled & signed ${HELPERS_DIR}/ffmpeg"

if [ -n "$SOURCE_FFPROBE" ] && [ -f "$SOURCE_FFPROBE" ]; then
  cp -f "$SOURCE_FFPROBE" "${HELPERS_DIR}/ffprobe"
  sign_helper "${HELPERS_DIR}/ffprobe"
  echo "[bundle_ffmpeg_helper] Bundled & signed ${HELPERS_DIR}/ffprobe"
fi
