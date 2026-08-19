#!/usr/bin/env bash
#
# Flash an Ubuntu cloud image + cloud-init seed onto an external disk, producing
# a disk that boots straight into a configured, SSH-reachable system.
#
# Why a cloud image and not the installer ISO: the ISO is a live *installer*
# that needs a display to drive. A cloud image is an already-installed system,
# so you flash it the same way you would a Raspberry Pi .img. Ubuntu cloud
# images are hybrid-boot (both a BIOS-boot and an EFI System partition), so the
# result boots on legacy BIOS and UEFI without anyone choosing a mode.
#
# Layout produced:
#   [ cloud image partitions ... ][ free space ][ CIDATA ]
# CIDATA is placed at the END so the root filesystem can grow into the gap on
# first boot (cloud-init growpart), instead of being fenced in by the seed.
#
# Usage: sudo bin/flash.sh <diskN> [-i image.raw] [-s cidata.img]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

SGDISK="${SGDISK:-$(command -v sgdisk || echo /opt/homebrew/bin/sgdisk)}"
DISK="${1:-}"; shift || true
IMAGE="$REPO/build/ubuntu.raw"
SEED="$REPO/build/cidata.img"

while getopts "i:s:h" opt; do
  case "$opt" in
    i) IMAGE="$OPTARG" ;;
    s) SEED="$OPTARG" ;;
    h) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) exit 2 ;;
  esac
done

require_root         || exit 1
validate_disk_name "$DISK" || exit 1
assert_external_disk "$DISK" || exit 1
[ -x "$SGDISK" ] || { echo "ABORT: sgdisk not found (brew install gptfdisk)" >&2; exit 1; }
for f in "$IMAGE" "$SEED"; do
  [ -f "$f" ] || { echo "ABORT: missing $f" >&2; exit 1; }
done

DEV="/dev/$DISK"
SIZE_BYTES="$(disk_size_bytes "$DISK")" || exit 1
SECTORS="$(bytes_to_sectors "$SIZE_BYTES")" || exit 1

step "Target"
info "$DEV -- $SIZE_BYTES bytes, $SECTORS sectors"
info "image: $IMAGE"
info "seed : $SEED"
diskutil list "$DISK" | sed 's/^/  /'

u() { diskutil unmountDisk force "$DEV" >/dev/null 2>&1; }

# All writes go to the BUFFERED node. The raw node /dev/rdiskN returns
# "Resource busy" whenever partition children are published -- even as root,
# with Full Disk Access granted and nothing mounted. See README.
step "STEP 1/5: end-of-disk write+readback (capacity sanity)"
PROBE="$(mktemp)"; RB="$(mktemp)"
trap 'rm -f "$PROBE" "$RB"' EXIT
head -c 1048576 /dev/urandom > "$PROBE"
PROBE_SEEK=$(( SECTORS - 2048 ))
u
dd if="$PROBE" of="$DEV" bs=512 seek=$PROBE_SEEK count=2048 2>&1 | tail -1
sync; purge 2>/dev/null || true
dd if="/dev/r$DISK" of="$RB" bs=512 skip=$PROBE_SEEK count=2048 2>/dev/null
if cmp -s "$PROBE" "$RB"; then
  info "OK -- the device honours writes at its full stated capacity"
else
  echo "ABORT: end-of-disk mismatch -- capacity is not real, or the drive is failing." >&2
  echo "       Run bin/capacity-test.sh $DISK for a full picture." >&2
  exit 1
fi

step "STEP 2/5: writing the Ubuntu image"
u
T0=$(date +%s)
dd if="$IMAGE" of="$DEV" bs=1m 2>&1 | tail -2
rc=${PIPESTATUS[0]}
sync
info "dd exit=$rc, elapsed $(( $(date +%s) - T0 ))s"
[ "$rc" = "0" ] || { echo "ABORT: image write failed" >&2; exit 1; }

# The image is smaller than the disk, so its backup GPT header lands mid-disk.
# Move it to the true end or every later partition operation is refused.
step "STEP 3/5: relocating the backup GPT to the end of the disk"
u; "$SGDISK" -e "$DEV" 2>&1 | tail -3

step "STEP 4/5: creating the CIDATA partition (64 MiB, at the end)"
u; "$SGDISK" -n 16:-64M:0 -t 16:0700 -c 16:CIDATA "$DEV" 2>&1 | tail -3
START="$("$SGDISK" -i 16 "$DEV" 2>/dev/null | awk '/First sector/{print $3}')"
case "$START" in ''|*[!0-9]*) echo "ABORT: could not read CIDATA start sector" >&2; "$SGDISK" -p "$DEV"; exit 1 ;; esac
info "CIDATA first sector: $START"

step "STEP 5/5: writing the seed filesystem into that partition"
u; dd if="$SEED" of="$DEV" bs=512 seek="$START" 2>&1 | tail -1
sync

step "Verify"
LABEL="$(dd if="$DEV" bs=512 skip="$START" count=1 2>/dev/null | strings | grep -i cidata | head -1)"
if [ -n "$LABEL" ]; then
  info "CIDATA label present in the partition's boot sector"
else
  info "WARNING: could not read the CIDATA label back -- inspect before booting"
fi
"$SGDISK" -p "$DEV" 2>&1 | tail -10 | sed 's/^/  /'

step "Done"
info "Eject with: diskutil eject $DISK"
info "On first boot the machine takes a DHCP lease; find it on your router,"
info "then: ssh <username>@<address>"
