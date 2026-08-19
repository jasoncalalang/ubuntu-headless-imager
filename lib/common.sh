#!/usr/bin/env bash
# Shared helpers. Sourced by everything in bin/ and unit-tested by test/common.bats.
#
# Deliberately pure where possible: the functions that touch hardware do so
# through `diskutil` only, so they can be mocked in tests.

# --- output -------------------------------------------------------------

info()  { printf '  %s\n' "$*"; }
step()  { printf '\n########## %s ##########\n' "$*"; }
die()   { printf 'ABORT: %s\n' "$*" >&2; return 1; }

# --- guards -------------------------------------------------------------

# Reject anything that is not a bare whole-disk identifier.
#
# Rejecting `/dev/...`, `rdiskN` and `diskNsM` is not pedantry: the scripts
# build device paths themselves, and a partition or raw-node passed in here
# would silently retarget the write. disk0 is refused outright because on macOS
# it is virtually always the internal system disk.
validate_disk_name() {
  local d="${1:-}"
  [ -n "$d" ] || { die "no disk given (expected a bare identifier like: diskN)"; return 1; }
  case "$d" in
    disk0) die "refusing disk0 -- on macOS that is almost always the internal system disk"; return 1 ;;
  esac
  if ! printf '%s' "$d" | grep -qE '^disk[0-9]+$'; then
    die "invalid disk '$d' -- expected a bare whole-disk identifier like: diskN (not /dev/..., not rdiskN, not diskNsM)"
    return 1
  fi
  return 0
}

# Fail CLOSED: anything other than an explicit "External" is treated as unsafe.
assert_external_disk() {
  local d="${1:?disk required}"
  if diskutil info "$d" 2>/dev/null | grep -qE 'Device Location: *External'; then
    return 0
  fi
  die "$d is not external (or diskutil could not read it) -- refusing to touch it"
  return 1
}

require_root() {
  local uid="${1:-$(id -u)}"
  [ "$uid" = "0" ] || { die "must run under sudo"; return 1; }
  return 0
}

# --- geometry -----------------------------------------------------------

disk_size_bytes() {
  local d="${1:?disk required}" bytes
  bytes=$(diskutil info "$d" 2>/dev/null | awk -F'[()]' '/Disk Size/{print $2}' | awk '{print $1}')
  [ -n "$bytes" ] || { die "could not read size of $d"; return 1; }
  printf '%s' "$bytes"
}

bytes_to_sectors() {
  local b="${1:-}"
  printf '%s' "$b" | grep -qE '^[0-9]+$' || { die "not a byte count: '$b'"; return 1; }
  printf '%s' $(( b / 512 ))
}

# --- cloud-init seed rendering -----------------------------------------

# A public SSH key, not a private one, and not arbitrary text. Getting this
# wrong produces an image you cannot log into -- which on a headless box with
# no display means a full reflash.
validate_ssh_pubkey() {
  local k="${1:-}"
  [ -n "$k" ] || { die "no SSH public key given -- a headless image with no key is unreachable"; return 1; }
  case "$k" in
    *"PRIVATE KEY"*) die "that is a private key -- pass the .pub file instead"; return 1 ;;
  esac
  if ! printf '%s' "$k" | grep -qE '^(ssh-(rsa|ed25519|dss)|ecdsa-sha2-nistp[0-9]+|sk-(ssh-ed25519|ecdsa-sha2-nistp[0-9]+)@openssh\.com) '; then
    die "does not look like an SSH public key: '${k:0:40}...'"
    return 1
  fi
  return 0
}

render_user_data() {
  local host="${1:-}" user="${2:-}" pubkey="${3:-}" tz="${4:-Etc/UTC}"
  [ -n "$host" ] || { die "hostname is required"; return 1; }
  [ -n "$user" ] || { die "username is required"; return 1; }
  validate_ssh_pubkey "$pubkey" || return 1

  cat <<EOF
#cloud-config
hostname: ${host}
manage_etc_hosts: true
users:
  - name: ${user}
    groups: [sudo]
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ${pubkey}
ssh_pwauth: false
package_update: true
packages:
  - openssh-server
timezone: ${tz}
EOF
}

render_meta_data() {
  local host="${1:?hostname required}"
  cat <<EOF
instance-id: ${host}-001
local-hostname: ${host}
EOF
}

# DHCP on every interface, by glob, because the NIC name on the target board is
# not knowable from here (enp6s0, eno1, eth0 ...). `optional: true` stops
# systemd-networkd-wait-online blocking boot for 2 minutes on an unplugged port.
render_network_config() {
  cat <<'EOF'
version: 2
ethernets:
  all-en:
    match:
      name: "en*"
    dhcp4: true
    optional: true
  all-eth:
    match:
      name: "eth*"
    dhcp4: true
    optional: true
EOF
}
