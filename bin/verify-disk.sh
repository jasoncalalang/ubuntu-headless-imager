#!/usr/bin/env bash
#
# Write/readback health check for a target disk. Run this BEFORE flashing.
#
# Why this exists: a failing drive does not necessarily report errors. It can
# ACK every write at full speed and silently discard them. `dd` reports success,
# the flash "works", and the machine then fails to boot with no clue why. The
# only reliable check is to write a known pattern and read it back.
#
# Two traps this is written around:
#   1. Reading back through the SAME buffered device can be served from the
#      unified buffer cache -- a PASS that never touched the platter. So the
#      readback goes through the raw node (/dev/rdiskN), plus `purge`.
#   2. Writes must still go through the BUFFERED node: macOS refuses raw
#      whole-disk writes while partition children are published (see README).
#
# Usage: sudo bin/verify-disk.sh <diskN>
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

DISK="${1:-}"
require_root         || exit 1
validate_disk_name "$DISK" || exit 1
assert_external_disk "$DISK" || exit 1

DEV="/dev/$DISK"; RDEV="/dev/r$DISK"
step "Target"
info "write via $DEV (buffered)   readback via $RDEV (raw)"
diskutil info "$DISK" | grep -E "Device / Media Name|Disk Size|Media Read-Only|Protocol" | sed 's/^ */  /'

# Probe 512 MiB in: inside the data area, clear of any GPT structures.
SEC=$((512 * 2048))
PAT="$(mktemp)"; ORIG="$(mktemp)"; BACK="$(mktemp)"
trap 'rm -f "$PAT" "$ORIG" "$BACK"' EXIT
head -c 65536 /dev/urandom > "$PAT"

step "Saving original contents of the probe region"
dd if="$RDEV" of="$ORIG" bs=512 skip=$SEC count=128 2>/dev/null

step "Writing 64 KiB test pattern"
diskutil unmountDisk force "$DEV" >/dev/null 2>&1
dd if="$PAT" of="$DEV" bs=512 seek=$SEC count=128 2>&1 | tail -1
sync

step "Evicting cache so the readback cannot be served from RAM"
purge 2>/dev/null || info "(purge unavailable -- relying on the raw node)"
diskutil unmountDisk force "$DEV" >/dev/null 2>&1

step "Reading back via the raw device"
dd if="$RDEV" of="$BACK" bs=512 skip=$SEC count=128 2>&1 | tail -1

step "Verdict"
if cmp -s "$PAT" "$BACK"; then
  info "PASS -- data verified on the physical media, not cache"
  info "restoring the original bytes"
  dd if="$ORIG" of="$DEV" bs=512 seek=$SEC count=128 2>/dev/null; sync
  info "next: bin/capacity-test.sh $DISK  (checks fake capacity / bridge LBA limits)"
  exit 0
fi

if cmp -s "$ORIG" "$BACK"; then
  info "FAIL -- the write was discarded; original bytes are unchanged."
  info "The device is refusing writes while reporting success."
  info "Typical cause: drive in firmware read-only mode (NAND wear/fault)."
  info "This CANNOT be cleared by any software tool -- a wipe is itself a write."
elif [ ! -s "$BACK" ]; then
  info "FAIL -- the raw read returned nothing (device error)."
else
  info "FAIL -- readback matches neither the pattern nor the original."
  info "Usually an unstable controller mid-transfer (dying drive or bad cable)."
fi
info "Next: try a different USB-SATA enclosure/cable, or a native SATA port,"
info "to tell a bad bridge from a bad drive."
exit 1
