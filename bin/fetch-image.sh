#!/usr/bin/env bash
#
# Download an Ubuntu cloud image, verify its checksum, and convert QCOW2 -> raw.
#
# The checksum step is not ceremony: a truncated download still flashes
# "successfully" and produces a machine that fails to boot with no useful error.
#
# Usage: bin/fetch-image.sh [-r release] [-c config.sh]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

CONFIG="$REPO/config.sh"
RELEASE=""
while getopts "r:c:h" opt; do
  case "$opt" in
    r) RELEASE="$OPTARG" ;;
    c) CONFIG="$OPTARG" ;;
    h) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) exit 2 ;;
  esac
done

if [ -z "$RELEASE" ] && [ -f "$CONFIG" ]; then
  # shellcheck source=/dev/null
  source "$CONFIG"
  RELEASE="${UBUNTU_RELEASE:-}"
fi
RELEASE="${RELEASE:-noble}"

BUILD="$REPO/build"; mkdir -p "$BUILD"
BASE="https://cloud-images.ubuntu.com/${RELEASE}/current"
IMG="${RELEASE}-server-cloudimg-amd64.img"
QCOW="$BUILD/$IMG"
RAW="$BUILD/ubuntu.raw"

step "Fetching $IMG"
info "from $BASE"
curl -fL --progress-bar -o "$QCOW" "$BASE/$IMG"

step "Verifying checksum"
SUMS="$BUILD/SHA256SUMS.$RELEASE"
curl -fsSL -o "$SUMS" "$BASE/SHA256SUMS"
EXPECTED="$(awk -v f="$IMG" '$2 == "*"f || $2 == f {print $1}' "$SUMS" | head -1)"
[ -n "$EXPECTED" ] || { echo "ABORT: $IMG not listed in SHA256SUMS" >&2; exit 1; }
ACTUAL="$(shasum -a 256 "$QCOW" | awk '{print $1}')"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "ABORT: checksum mismatch -- download is corrupt" >&2
  echo "  expected $EXPECTED" >&2
  echo "  actual   $ACTUAL" >&2
  exit 1
fi
info "sha256 OK"

step "Converting QCOW2 -> raw"
command -v qemu-img >/dev/null 2>&1 || { echo "ABORT: qemu-img not found (brew install qemu)" >&2; exit 1; }
qemu-img convert -O raw "$QCOW" "$RAW"
info "raw image: $RAW ($(du -h "$RAW" | cut -f1))"

step "Next"
info "bin/build-seed.sh          # render cloud-init seed from config.sh"
info "sudo bin/verify-disk.sh diskN   # ALWAYS check the target first"
info "sudo bin/flash.sh diskN"
