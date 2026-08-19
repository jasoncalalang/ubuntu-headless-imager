#!/usr/bin/env bash
#
# Multi-offset write/readback across the whole device. Detects three failures a
# single-point test cannot:
#
#   * counterfeit capacity  -- a "2TB" stick that is really 32GB, wrapping
#     writes back over earlier data. Detected by writing a UNIQUE pattern per
#     offset: if offset A reads back offset B's pattern, addresses wrapped.
#   * 28-bit LBA cliff      -- cheap USB-SATA bridges that address only 2^28
#     sectors. Everything below 131072 MiB (137.4 GB) passes, everything above
#     fails. That is an ENCLOSURE fault; the drive is usually fine.
#   * silent write loss     -- fails everywhere, original data intact.
#
# Same cache discipline as verify-disk.sh: buffered write, raw readback, purge.
#
# Usage: sudo bin/capacity-test.sh <diskN>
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
SIZE_BYTES="$(disk_size_bytes "$DISK")" || exit 1
SIZE_MIB=$(( SIZE_BYTES / 1048576 ))

step "Target"
info "$DEV (buffered write) / $RDEV (raw readback) -- ${SIZE_MIB} MiB"

# Offsets: near start, 25%, both sides of the 28-bit cliff if the device is
# big enough to cross it, 50%, 75%, and near the true end.
OFFSETS="1024"
add() { [ "$1" -gt 0 ] && [ "$1" -lt "$SIZE_MIB" ] && OFFSETS="$OFFSETS $1"; return 0; }
add $(( SIZE_MIB / 4 ))
if [ "$SIZE_MIB" -gt 131200 ]; then add 131000; add 131200; fi
add $(( SIZE_MIB / 2 ))
add $(( SIZE_MIB * 3 / 4 ))
add $(( SIZE_MIB - 64 ))
# Word-splitting is intentional here: OFFSETS is a space-separated list and we
# want one value per line for sort -un. Quoting would emit a single line.
# shellcheck disable=SC2086
OFFSETS="$(printf '%s\n' $OFFSETS | sort -un | tr '\n' ' ')"
info "offsets (MiB): $OFFSETS"

PATDIR="$(mktemp -d)"; trap 'rm -rf "$PATDIR"' EXIT
for off in $OFFSETS; do
  yes "CAPTEST-${off}MiB-" 2>/dev/null | head -c 65536 > "$PATDIR/pat_$off.bin"
done

step "Writing a unique pattern at each offset"
diskutil unmountDisk force "$DEV" >/dev/null 2>&1
for off in $OFFSETS; do
  dd if="$PATDIR/pat_$off.bin" of="$DEV" bs=512 seek=$(( off * 2048 )) count=128 2>/dev/null
  info "wrote ${off} MiB (rc=$?)"
done
sync
purge 2>/dev/null || true
diskutil unmountDisk force "$DEV" >/dev/null 2>&1

step "Reading back via the raw device"
PASS=0; FAIL=0; WRAP=0
for off in $OFFSETS; do
  dd if="$RDEV" of="$PATDIR/rb_$off.bin" bs=512 skip=$(( off * 2048 )) count=128 2>/dev/null
  if cmp -s "$PATDIR/pat_$off.bin" "$PATDIR/rb_$off.bin"; then
    info "${off} MiB : PASS"; PASS=$((PASS+1)); continue
  fi
  FAIL=$((FAIL+1))
  got="$(strings "$PATDIR/rb_$off.bin" 2>/dev/null | grep -oE 'CAPTEST-[0-9]+MiB' | head -1)"
  if [ -n "$got" ] && [ "$got" != "CAPTEST-${off}MiB" ]; then
    info "${off} MiB : FAIL  <-- contains $got  (ADDRESS WRAP)"; WRAP=1
  elif [ ! -s "$PATDIR/rb_$off.bin" ]; then
    info "${off} MiB : FAIL  <-- raw read returned nothing"
  else
    nz="$(xxd -c1 -p "$PATDIR/rb_$off.bin" | grep -cv '^00$')"
    info "${off} MiB : FAIL  <-- $nz/65536 non-zero bytes (not retained)"
  fi
done

step "Verdict"
info "pass=$PASS fail=$FAIL   (raw readback, cache evicted)"
if [ "$WRAP" = "1" ]; then
  info "=> COUNTERFEIT / fake-capacity device. Do not use."
  exit 1
elif [ "$FAIL" = "0" ]; then
  info "=> Device honours writes across its full range. Safe to flash."
  exit 0
elif [ "$SIZE_MIB" -gt 131200 ]; then
  info "=> If every failure is above 131072 MiB, that is the 28-bit LBA limit"
  info "   of the USB-SATA bridge -- swap the ENCLOSURE, the drive is likely fine."
  exit 1
else
  info "=> Writes are not reaching the media. Suspect the drive."
  exit 1
fi
