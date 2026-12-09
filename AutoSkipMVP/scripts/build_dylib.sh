#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_FILE="${ROOT_DIR}/src/AutoSkipEngine.m"
BUILD_DIR="${ROOT_DIR}/build"
OUT_FILE="${BUILD_DIR}/AutoSkipMVP.dylib"

if [[ ! -f "${SRC_FILE}" ]]; then
  echo "ERROR: Source file not found: ${SRC_FILE}" >&2
  exit 1
fi

mkdir -p "${BUILD_DIR}"

echo "==> Compiling AutoSkipMVP.dylib (arm64, iOS 15.0+, ARC)"
xcrun --sdk iphoneos clang \
  -dynamiclib \
  -fobjc-arc \
  -arch arm64 \
  -miphoneos-version-min=15.0 \
  -install_name @rpath/AutoSkipMVP.dylib \
  -Wall \
  -Wextra \
  -Werror=implicit-function-declaration \
  -O2 \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  "${SRC_FILE}" \
  -o "${OUT_FILE}"

echo "==> Verifying Mach-O architecture and dependencies"
file "${OUT_FILE}"
otool -D "${OUT_FILE}"
otool -L "${OUT_FILE}"

if ! file "${OUT_FILE}" | grep -q "arm64"; then
  echo "ERROR: Output binary does not contain arm64 slice" >&2
  exit 1
fi

if ! otool -D "${OUT_FILE}" | grep -q "@rpath/AutoSkipMVP.dylib"; then
  echo "ERROR: install_name is not @rpath/AutoSkipMVP.dylib" >&2
  exit 1
fi

echo "==> Build succeeded: ${OUT_FILE}"
ls -lh "${OUT_FILE}"
