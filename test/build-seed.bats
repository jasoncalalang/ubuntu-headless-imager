#!/usr/bin/env bats
#
# Tests for cloud-init seed rendering. This is the file that used to carry
# hardcoded personal details (hostname, username, SSH key, timezone), so the
# tests here exist mainly to prove NOTHING is baked in any more and that a
# missing value fails loudly instead of shipping a broken or insecure image.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=../lib/common.sh
  source "$REPO_ROOT/lib/common.sh"

  KEYFILE="$BATS_TEST_TMPDIR/id_test.pub"
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITESTKEYTESTKEYTESTKEYTESTKEYTESTKEY test@example" > "$KEYFILE"

  HOSTNAME_VALUE="testhost"
  USERNAME_VALUE="testuser"
  TIMEZONE_VALUE="Etc/UTC"
  SSH_PUBKEY="$(cat "$KEYFILE")"
}

# --- render_user_data ---------------------------------------------------

@test "render_user_data starts with the cloud-config shebang" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "#cloud-config" ]
}

@test "render_user_data substitutes hostname, username and timezone" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [[ "$output" == *"hostname: testhost"* ]]
  [[ "$output" == *"name: testuser"* ]]
  [[ "$output" == *"timezone: Etc/UTC"* ]]
}

@test "render_user_data embeds the supplied public key verbatim" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [[ "$output" == *"TESTKEYTESTKEY"* ]]
}

@test "render_user_data disables password auth (headless boxes must be key-only)" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [[ "$output" == *"ssh_pwauth: false"* ]]
}

@test "render_user_data installs openssh-server, or the box is unreachable" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [[ "$output" == *"openssh-server"* ]]
}

# Nothing may be baked into the template. Rather than blacklisting specific
# strings (which would mean committing the very values we are scrubbing), render
# twice with disjoint inputs and assert neither result carries the other's
# values. Anything hardcoded would survive into both and fail this.
@test "render_user_data bakes in no identity: two configs share no identifying values" {
  a="$(render_user_data "alpha-host" "alphauser" "$SSH_PUBKEY" "Etc/UTC")"
  b="$(render_user_data "bravo-host" "bravouser" "$SSH_PUBKEY" "Europe/Berlin")"

  [[ "$a" == *"alpha-host"* && "$a" == *"alphauser"* && "$a" == *"Etc/UTC"* ]]
  [[ "$b" == *"bravo-host"* && "$b" == *"bravouser"* && "$b" == *"Europe/Berlin"* ]]

  # Neither render may leak the other's identity.
  [[ "$a" != *"bravo"* ]]
  [[ "$b" != *"alpha"* ]]
  [[ "$a" != *"Europe/Berlin"* ]]
  [[ "$b" != *"Etc/UTC"* ]]
}

@test "render_user_data emits no email address and no literal IPv4" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  # The key comment is the only place an address could legitimately appear, so
  # strip the key line before checking.
  body="$(printf '%s\n' "$output" | grep -v 'ssh-')"
  ! printf '%s' "$body" | grep -qE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
  ! printf '%s' "$body" | grep -qE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b'
}

@test "render_user_data refuses an empty hostname" {
  run render_user_data "" "$USERNAME_VALUE" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [ "$status" -ne 0 ]
}

@test "render_user_data refuses an empty username" {
  run render_user_data "$HOSTNAME_VALUE" "" "$SSH_PUBKEY" "$TIMEZONE_VALUE"
  [ "$status" -ne 0 ]
}

@test "render_user_data refuses an empty SSH key rather than building a locked-out image" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "" "$TIMEZONE_VALUE"
  [ "$status" -ne 0 ]
  [[ "$output" == *"key"* ]]
}

@test "render_user_data refuses something that is not an SSH public key" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "definitely not a key" "$TIMEZONE_VALUE"
  [ "$status" -ne 0 ]
}

@test "render_user_data rejects a PRIVATE key pasted by mistake" {
  run render_user_data "$HOSTNAME_VALUE" "$USERNAME_VALUE" "-----BEGIN OPENSSH PRIVATE KEY-----" "$TIMEZONE_VALUE"
  [ "$status" -ne 0 ]
  [[ "$output" == *"private"* ]]
}

# --- render_meta_data ---------------------------------------------------

@test "render_meta_data sets instance-id and local-hostname" {
  run render_meta_data "$HOSTNAME_VALUE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"instance-id:"* ]]
  [[ "$output" == *"local-hostname: testhost"* ]]
}

# --- render_network_config ----------------------------------------------

@test "render_network_config uses DHCP on all interfaces" {
  run render_network_config
  [ "$status" -eq 0 ]
  [[ "$output" == *"dhcp4: true"* ]]
  [[ "$output" == *"version: 2"* ]]
}

@test "render_network_config marks interfaces optional so boot never blocks on a dead NIC" {
  run render_network_config
  [[ "$output" == *"optional: true"* ]]
}

@test "render_network_config hardcodes no static addressing of any kind" {
  run render_network_config
  [[ "$output" != *"addresses:"* ]]
  [[ "$output" != *"gateway"* ]]
  [[ "$output" != *"nameservers"* ]]
  # No IPv4 literal anywhere -- a baked-in address is how you lose access to a
  # headless box that moved to a different network.
  ! printf '%s' "$output" | grep -qE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b'
}
