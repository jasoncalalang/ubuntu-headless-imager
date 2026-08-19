#!/usr/bin/env bash
#
# Build the cloud-init NoCloud seed: a small FAT32 filesystem labelled CIDATA
# containing user-data / meta-data / network-config.
#
# cloud-init looks for a volume with exactly that label on first boot, so the
# label is not cosmetic -- get it wrong and the image boots with no user, no
# key and no network config, which on a headless box means a reflash.
#
# Usage: bin/build-seed.sh [-c config.sh] [-o cidata.img]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
source "$REPO/lib/common.sh"

CONFIG="$REPO/config.sh"
OUT="$REPO/build/cidata.img"
SEED_MB=64

while getopts "c:o:h" opt; do
  case "$opt" in
    c) CONFIG="$OPTARG" ;;
    o) OUT="$OPTARG" ;;
    h) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) exit 2 ;;
  esac
done

[ -f "$CONFIG" ] || { echo "ABORT: no config at $CONFIG (copy config.example.sh and edit it)" >&2; exit 1; }
# shellcheck source=/dev/null
source "$CONFIG"

: "${HOSTNAME_:?set HOSTNAME_ in $CONFIG}"
: "${USERNAME_:?set USERNAME_ in $CONFIG}"
: "${SSH_PUBKEY_FILE:?set SSH_PUBKEY_FILE in $CONFIG}"
TIMEZONE_="${TIMEZONE_:-Etc/UTC}"

# Expand a leading ~ without eval.
SSH_PUBKEY_FILE="${SSH_PUBKEY_FILE/#\~/$HOME}"
[ -r "$SSH_PUBKEY_FILE" ] || { echo "ABORT: cannot read SSH_PUBKEY_FILE: $SSH_PUBKEY_FILE" >&2; exit 1; }
PUBKEY="$(tr -d '\r\n' < "$SSH_PUBKEY_FILE")"

step "Rendering seed files"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
render_user_data      "$HOSTNAME_" "$USERNAME_" "$PUBKEY" "$TIMEZONE_" > "$STAGE/user-data"
render_meta_data      "$HOSTNAME_"                                     > "$STAGE/meta-data"
render_network_config                                                  > "$STAGE/network-config"
info "hostname=$HOSTNAME_  user=$USERNAME_  tz=$TIMEZONE_"
info "key=$(basename "$SSH_PUBKEY_FILE") ($(printf '%s' "$PUBKEY" | awk '{print $1}'))"

step "Creating ${SEED_MB} MiB FAT32 image labelled CIDATA"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
dd if=/dev/zero of="$OUT" bs=1m count="$SEED_MB" status=none

# -nomount first so newfs_msdos can format the raw node, then reattach to copy.
DEV="$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$OUT" | awk 'NR==1{print $1}')"
[ -n "$DEV" ] || { echo "ABORT: hdiutil attach failed" >&2; exit 1; }
cleanup_dev() { hdiutil detach "$DEV" >/dev/null 2>&1 || true; }
trap 'cleanup_dev; rm -rf "$STAGE"' EXIT

newfs_msdos -F 32 -v CIDATA "${DEV/disk/rdisk}" >/dev/null 2>&1
hdiutil detach "$DEV" >/dev/null

DEV="$(hdiutil attach -imagekey diskimage-class=CRawDiskImage "$OUT" | awk 'NR==1{print $1}')"
MNT="$(hdiutil info | awk -v d="$DEV" '$1==d {for(i=1;i<=NF;i++) if($i ~ /^\/Volumes\//){print $i; exit}}')"
[ -n "$MNT" ] || MNT="/Volumes/CIDATA"
cp "$STAGE"/user-data "$STAGE"/meta-data "$STAGE"/network-config "$MNT/"
sync
hdiutil detach "$DEV" >/dev/null
trap 'rm -rf "$STAGE"' EXIT

step "Done"
info "seed image: $OUT"
info "verify with: bin/build-seed.sh -h  |  hdiutil attach $OUT && ls /Volumes/CIDATA"
