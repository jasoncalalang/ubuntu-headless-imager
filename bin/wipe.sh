#!/usr/bin/env bash
#
# Destroy all partitioning on a disk, leaving a genuinely blank device.
#
# Removes the primary AND backup GPT plus the protective MBR, then zeroes the
# first and last 10 MiB. The ends matter: a leftover backup GPT at the tail is
# the usual reason a "wiped" disk still shows ghost partitions, and some tools
# will happily resurrect the table from it.
#
# DESTRUCTIVE. There is no undo.
#
# Usage: sudo bin/wipe.sh <diskN>
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

SGDISK="${SGDISK:-$(command -v sgdisk || echo /opt/homebrew/bin/sgdisk)}"
DISK="${1:-}"

require_root         || exit 1
validate_disk_name "$DISK" || exit 1
assert_external_disk "$DISK" || exit 1
[ -x "$SGDISK" ] || { echo "ABORT: sgdisk not found (brew install gptfdisk)" >&2; exit 1; }

DEV="/dev/$DISK"; RDEV="/dev/r$DISK"
SIZE_BYTES="$(disk_size_bytes "$DISK")" || exit 1
SECTORS="$(bytes_to_sectors "$SIZE_BYTES")" || exit 1

step "Target -- THIS WILL DESTROY ALL DATA"
info "$DEV -- $SIZE_BYTES bytes, $SECTORS sectors"
diskutil list "$DISK" | sed 's/^/  /'

if [ "${ASSUME_YES:-}" != "1" ]; then
  printf '\nType the disk identifier again to confirm (%s): ' "$DISK"
  read -r confirm
  [ "$confirm" = "$DISK" ] || { echo "aborted"; exit 1; }
fi

u() { diskutil unmountDisk force "$DEV" >/dev/null 2>&1; }

step "1/4: sgdisk --zap-all (GPT + protective MBR)"
u; "$SGDISK" --zap-all "$DEV" 2>&1 | tail -4
sync

step "2/4: zeroing the first 10 MiB"
u; dd if=/dev/zero of="$DEV" bs=1m count=10 2>&1 | tail -1
sync

step "3/4: zeroing the last 10 MiB (backup GPT lives here)"
u
dd if=/dev/zero of="$DEV" bs=1m seek=$(( (SECTORS * 512 / 1048576) - 10 )) count=10 2>&1 | tail -1
sync

step "4/4: verifying via the raw device with the cache evicted"
u; purge 2>/dev/null || true
FIRST="$(dd if="$RDEV" bs=1m count=1 2>/dev/null | xxd | head -3)"
if printf '%s' "$FIRST" | grep -qE '^[0-9a-f]+: (0000 ){8}'; then
  info "first megabyte reads back as zeros"
else
  info "WARNING: first megabyte is not zero:"
  printf '%s\n' "$FIRST" | sed 's/^/    /'
fi

step "Final state"
diskutil list "$DISK" | sed 's/^/  /'
info "expect a single unformatted block with no partition scheme"
