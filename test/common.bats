#!/usr/bin/env bats
#
# Unit tests for lib/common.sh -- the pure, hardware-independent helpers.
# Anything that touches a real disk is mocked; these must pass on any machine.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=../lib/common.sh
  source "$REPO_ROOT/lib/common.sh"
  MOCK_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$MOCK_BIN"
  PATH="$MOCK_BIN:$PATH"
}

# --- validate_disk_name -------------------------------------------------

@test "validate_disk_name accepts a plain diskN identifier" {
  run validate_disk_name "disk4"
  [ "$status" -eq 0 ]
}

@test "validate_disk_name accepts multi-digit identifiers" {
  run validate_disk_name "disk12"
  [ "$status" -eq 0 ]
}

@test "validate_disk_name rejects a full device path" {
  run validate_disk_name "/dev/disk4"
  [ "$status" -ne 0 ]
  [[ "$output" == *"diskN"* ]]
}

@test "validate_disk_name rejects a partition, not a whole disk" {
  run validate_disk_name "disk4s1"
  [ "$status" -ne 0 ]
}

@test "validate_disk_name rejects the raw device form" {
  run validate_disk_name "rdisk4"
  [ "$status" -ne 0 ]
}

@test "validate_disk_name rejects empty input" {
  run validate_disk_name ""
  [ "$status" -ne 0 ]
}

@test "validate_disk_name rejects disk0 outright as an internal-disk tripwire" {
  run validate_disk_name "disk0"
  [ "$status" -ne 0 ]
  [[ "$output" == *"disk0"* ]]
}

# --- assert_external_disk (diskutil mocked) -----------------------------

mock_diskutil() {
  cat > "$MOCK_BIN/diskutil" <<EOF
#!/usr/bin/env bash
cat <<'OUT'
$1
OUT
EOF
  chmod +x "$MOCK_BIN/diskutil"
}

@test "assert_external_disk passes when diskutil reports External" {
  mock_diskutil "   Device Location:          External"
  run assert_external_disk "disk4"
  [ "$status" -eq 0 ]
}

@test "assert_external_disk FAILS when diskutil reports Internal" {
  mock_diskutil "   Device Location:          Internal"
  run assert_external_disk "disk4"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not external"* ]]
}

@test "assert_external_disk fails closed when diskutil says nothing useful" {
  mock_diskutil "some unrelated output"
  run assert_external_disk "disk4"
  [ "$status" -ne 0 ]
}

# --- disk_size_bytes / sector math --------------------------------------

@test "disk_size_bytes extracts the byte count from diskutil output" {
  mock_diskutil "   Disk Size:                500.1 GB (500107862016 Bytes) (exactly 976773168 512-Byte-Units)"
  run disk_size_bytes "disk4"
  [ "$status" -eq 0 ]
  [ "$output" = "500107862016" ]
}

@test "bytes_to_sectors divides by 512" {
  run bytes_to_sectors 500107862016
  [ "$status" -eq 0 ]
  [ "$output" = "976773168" ]
}

@test "bytes_to_sectors rejects non-numeric input" {
  run bytes_to_sectors "not-a-number"
  [ "$status" -ne 0 ]
}

# --- require_root -------------------------------------------------------

@test "require_root fails when not uid 0" {
  run require_root 1000
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo"* ]]
}

@test "require_root passes for uid 0" {
  run require_root 0
  [ "$status" -eq 0 ]
}
