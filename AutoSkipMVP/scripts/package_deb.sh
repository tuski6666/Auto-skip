#!/usr/bin/env bash
set -euo pipefail

export COPYFILE_DISABLE=1
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
DYLIB_PATH="${1:-${BUILD_DIR}/AutoSkipMVP.dylib}"
OUT_DEB="${2:-${BUILD_DIR}/AutoSkipMVP.deb}"
VERSION="${3:-${AUTOSKIP_VERSION:-0.3.0}}"
VERSION="${VERSION#v}"

if [[ ! -f "${DYLIB_PATH}" ]]; then
  echo "ERROR: AutoSkipMVP.dylib not found at ${DYLIB_PATH}" >&2
  exit 1
fi

mkdir -p "$(dirname "${OUT_DEB}")"
OUT_DEB_ABS="$(cd "$(dirname "${OUT_DEB}")" && pwd)/$(basename "${OUT_DEB}")"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/autoskip-deb.XXXXXX")"
trap 'rm -rf "${STAGE_DIR}"' EXIT

CONTROL_DIR="${STAGE_DIR}/control"
DATA_DIR="${STAGE_DIR}/data"
SUBSTRATE_DIR="${DATA_DIR}/Library/MobileSubstrate/DynamicLibraries"

mkdir -p "${CONTROL_DIR}" "${SUBSTRATE_DIR}"
chmod 0755 "${DATA_DIR}/Library" \
           "${DATA_DIR}/Library/MobileSubstrate" \
           "${SUBSTRATE_DIR}"

cp "${DYLIB_PATH}" "${SUBSTRATE_DIR}/AutoSkipMVP.dylib"
chmod 0755 "${SUBSTRATE_DIR}/AutoSkipMVP.dylib"

cat > "${SUBSTRATE_DIR}/AutoSkipMVP.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Filter</key>
	<dict>
		<key>Bundles</key>
		<array>
			<string>com.apple.UIKit</string>
		</array>
	</dict>
</dict>
</plist>
EOF
chmod 0644 "${SUBSTRATE_DIR}/AutoSkipMVP.plist"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "${SUBSTRATE_DIR}/AutoSkipMVP.plist"
fi

INSTALLED_SIZE="$(du -sk "${DATA_DIR}" | awk '{print $1}')"

cat > "${CONTROL_DIR}/control" <<EOF
Package: com.tuski6666.autoskipmvp
Name: AutoSkipMVP
Version: ${VERSION}
Architecture: iphoneos-arm64
Description: Non-jailbreak iOS in-process splash ad mute (L2) and auto-skip (L3) tweak
Maintainer: tuski6666 <352594963+tuski6666@users.noreply.github.com>
Author: tuski6666
Section: Tweaks
Depends: mobilesubstrate
Installed-Size: ${INSTALLED_SIZE}
EOF
chmod 0644 "${CONTROL_DIR}/control"

printf '2.0\n' > "${STAGE_DIR}/debian-binary"
chmod 0644 "${STAGE_DIR}/debian-binary"

TAR_OWNER_ARGS=()
if tar --version 2>&1 | grep -qi 'bsdtar'; then
  TAR_OWNER_ARGS=(--uid 0 --gid 0 --uname root --gname wheel --no-xattrs --no-mac-metadata)
else
  TAR_OWNER_ARGS=(--owner=0 --group=0 --numeric-owner)
fi

COPYFILE_DISABLE=1 tar -C "${CONTROL_DIR}" "${TAR_OWNER_ARGS[@]}" -cf - . | gzip -n -9 > "${STAGE_DIR}/control.tar.gz"
COPYFILE_DISABLE=1 tar -C "${DATA_DIR}" "${TAR_OWNER_ARGS[@]}" -cf - . | gzip -n -9 > "${STAGE_DIR}/data.tar.gz"

rm -f "${OUT_DEB_ABS}"
(
  cd "${STAGE_DIR}"
  ar -rc "${OUT_DEB_ABS}" debian-binary control.tar.gz data.tar.gz
)

echo "==> Packaged .deb: ${OUT_DEB_ABS}"
ar -t "${OUT_DEB_ABS}"

CONTROL_LIST="$(tar -ztf "${STAGE_DIR}/control.tar.gz")"
DATA_LIST="$(tar -ztf "${STAGE_DIR}/data.tar.gz")"

echo "==> control.tar.gz contents:"
tar -ztvf "${STAGE_DIR}/control.tar.gz"
echo "==> data.tar.gz contents:"
tar -ztvf "${STAGE_DIR}/data.tar.gz"

if printf '%s\n%s\n' "${CONTROL_LIST}" "${DATA_LIST}" | grep -qE '(^|/)\._'; then
  echo "ERROR: AppleDouble (._*) metadata leaked into tar archive!" >&2
  exit 1
fi

for expected in "./control"; do
  if ! printf '%s\n' "${CONTROL_LIST}" | grep -qxF "${expected}"; then
    echo "ERROR: Missing expected control entry: ${expected}" >&2
    exit 1
  fi
done

for expected in "./Library/MobileSubstrate/DynamicLibraries/AutoSkipMVP.dylib" "./Library/MobileSubstrate/DynamicLibraries/AutoSkipMVP.plist"; do
  if ! printf '%s\n' "${DATA_LIST}" | grep -qxF "${expected}"; then
    echo "ERROR: Missing expected data entry: ${expected}" >&2
    exit 1
  fi
done

ls -lh "${OUT_DEB_ABS}"
