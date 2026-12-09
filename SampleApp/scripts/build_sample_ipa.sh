#!/usr/bin/env bash
set -euo pipefail

export COPYFILE_DISABLE=1
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${ROOT_DIR}/src"
RES_DIR="${ROOT_DIR}/resources"
BUILD_DIR="${ROOT_DIR}/build"
STAGE_DIR="${BUILD_DIR}/stage"
PAYLOAD_DIR="${STAGE_DIR}/Payload"
APP_DIR="${PAYLOAD_DIR}/AutoSkipSample.app"
BIN_PATH="${APP_DIR}/AutoSkipSample"
OUT_IPA="${1:-${BUILD_DIR}/AutoSkipSample.ipa}"

for f in \
  "${SRC_DIR}/main.m" \
  "${SRC_DIR}/AppDelegate.h" \
  "${SRC_DIR}/AppDelegate.m" \
  "${SRC_DIR}/SceneDelegate.h" \
  "${SRC_DIR}/SceneDelegate.m" \
  "${SRC_DIR}/SplashTestViewController.h" \
  "${SRC_DIR}/SplashTestViewController.m" \
  "${RES_DIR}/Info.plist"
do
  if [[ ! -f "${f}" ]]; then
    echo "ERROR: Required file not found: ${f}" >&2
    exit 1
  fi
done

rm -rf "${STAGE_DIR}"
mkdir -p "${APP_DIR}" "$(dirname "${OUT_IPA}")"
OUT_IPA_ABS="$(cd "$(dirname "${OUT_IPA}")" && pwd)/$(basename "${OUT_IPA}")"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "==> Compiling AutoSkipSample (arm64, iOS 15.0+, pure Objective-C + UIKit)"
xcrun --sdk iphoneos clang \
  -target arm64-apple-ios15.0 \
  -isysroot "${SDK_PATH}" \
  -fobjc-arc \
  -I"${SRC_DIR}" \
  -Wall \
  -Wextra \
  -Werror=implicit-function-declaration \
  -O2 \
  -framework Foundation \
  -framework UIKit \
  "${SRC_DIR}/main.m" \
  "${SRC_DIR}/AppDelegate.m" \
  "${SRC_DIR}/SceneDelegate.m" \
  "${SRC_DIR}/SplashTestViewController.m" \
  -o "${BIN_PATH}"

chmod 0755 "${BIN_PATH}"
cp "${RES_DIR}/Info.plist" "${APP_DIR}/Info.plist"
chmod 0644 "${APP_DIR}/Info.plist"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "${APP_DIR}/Info.plist"
  plutil -convert binary1 "${APP_DIR}/Info.plist"
fi

echo "==> Verifying Mach-O architecture and encryption state"
file "${BIN_PATH}"
ARCHS="$(xcrun lipo -archs "${BIN_PATH}" | xargs)"
if [[ "${ARCHS}" != "arm64" ]]; then
  echo "ERROR: Expected arm64 architecture, got '${ARCHS}'" >&2
  exit 1
fi

if otool -l "${BIN_PATH}" | grep -A 4 "LC_ENCRYPTION_INFO" | grep -qE "cryptid[[:space:]]+[1-9]"; then
  echo "ERROR: Unexpected non-zero cryptid in AutoSkipSample binary!" >&2
  exit 1
fi

echo "==> Ad-hoc signing AutoSkipSample.app (unsigned/unencrypted sample for sideloading)"
codesign --force --sign - --timestamp=none "${APP_DIR}"
codesign --verify --strict "${APP_DIR}"

echo "==> Packaging ${OUT_IPA_ABS}"
rm -f "${OUT_IPA_ABS}"
(
  cd "${STAGE_DIR}"
  ditto -c -k --norsrc --keepParent Payload "${OUT_IPA_ABS}"
)

echo "==> Inspecting packaged IPA entries"
IPA_LIST="$(unzip -l "${OUT_IPA_ABS}")"
printf '%s\n' "${IPA_LIST}"

if printf '%s\n' "${IPA_LIST}" | grep -qE '(^|/)\._'; then
  echo "ERROR: AppleDouble (._*) metadata leaked into IPA!" >&2
  exit 1
fi

for expected in "Payload/AutoSkipSample.app/AutoSkipSample" "Payload/AutoSkipSample.app/Info.plist"; do
  if ! printf '%s\n' "${IPA_LIST}" | grep -qF "${expected}"; then
    echo "ERROR: Missing expected IPA entry: ${expected}" >&2
    exit 1
  fi
done

echo "==> Build succeeded: ${OUT_IPA_ABS}"
ls -lh "${OUT_IPA_ABS}"
