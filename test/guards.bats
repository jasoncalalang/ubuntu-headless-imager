#!/usr/bin/env bats
#
# Every script in bin/ is destructive. These tests prove the safety rails fire
# BEFORE anything touches a device -- with diskutil/sgdisk mocked so a bug here
# can never reach real hardware.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  MOCK_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$MOCK_BIN"

  # Mocks that record they were called but do nothing.
  for tool in diskutil sgdisk dd purge sync xxd strings; do
    cat > "$MOCK_BIN/$tool" <<EOF
#!/usr/bin/env bash
echo "MOCK-$tool-CALLED" >> "$BATS_TEST_TMPDIR/calls.log"
exit 0
EOF
    chmod +x "$MOCK_BIN/$tool"
  done
  PATH="$MOCK_BIN:$PATH"
}

called() { grep -q "MOCK-$1-CALLED" "$BATS_TEST_TMPDIR/calls.log" 2>/dev/null; }

# --- refuse to run without root ----------------------------------------

@test "flash.sh refuses to run without sudo" {
  run bash "$REPO_ROOT/bin/flash.sh" disk9
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo"* ]]
}

@test "wipe.sh refuses to run without sudo" {
  run bash "$REPO_ROOT/bin/wipe.sh" disk9
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo"* ]]
}

@test "verify-disk.sh refuses to run without sudo" {
  run bash "$REPO_ROOT/bin/verify-disk.sh" disk9
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo"* ]]
}

@test "capacity-test.sh refuses to run without sudo" {
  run bash "$REPO_ROOT/bin/capacity-test.sh" disk9
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo"* ]]
}

# --- no destructive tool runs before the guards pass -------------------

@test "wipe.sh calls neither sgdisk nor dd when the root check fails" {
  run bash "$REPO_ROOT/bin/wipe.sh" disk9
  [ "$status" -ne 0 ]
  ! called sgdisk
  ! called dd
}

@test "flash.sh calls neither sgdisk nor dd when the root check fails" {
  run bash "$REPO_ROOT/bin/flash.sh" disk9
  [ "$status" -ne 0 ]
  ! called sgdisk
  ! called dd
}

# --- disk identifier validation ----------------------------------------

@test "wipe.sh rejects disk0 even with a valid-looking invocation" {
  run env FAKE_UID=0 bash -c "source '$REPO_ROOT/lib/common.sh'; validate_disk_name disk0"
  [ "$status" -ne 0 ]
  [[ "$output" == *"disk0"* ]]
}

@test "scripts reject a partition identifier rather than a whole disk" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; validate_disk_name disk4s2"
  [ "$status" -ne 0 ]
}

@test "scripts reject a /dev path that would bypass device construction" {
  run bash -c "source '$REPO_ROOT/lib/common.sh'; validate_disk_name /dev/disk4"
  [ "$status" -ne 0 ]
}

# --- external-only enforcement -----------------------------------------

@test "an Internal disk is refused even when everything else is valid" {
  cat > "$MOCK_BIN/diskutil" <<'EOF'
#!/usr/bin/env bash
echo "   Device Location:          Internal"
EOF
  chmod +x "$MOCK_BIN/diskutil"
  run bash -c "source '$REPO_ROOT/lib/common.sh'; assert_external_disk disk4"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not external"* ]]
}

# --- shellcheck cleanliness --------------------------------------------

@test "all shell sources pass shellcheck" {
  if ! command -v shellcheck >/dev/null 2>&1; then skip "shellcheck not installed"; fi
  run shellcheck -x "$REPO_ROOT/lib/common.sh" "$REPO_ROOT"/bin/*.sh
  [ "$status" -eq 0 ]
}
