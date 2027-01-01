#!/usr/bin/env bats

setup() {
  load 'helpers'
  source "$REPO_ROOT/linux/lib/common.sh"
  source "$REPO_ROOT/linux/lib/preflight.sh"
}

@test "compose versions below 2.24.4 are rejected" {
  version_ge 2.24.4 2.24.4
  version_ge 2.25.0 2.24.4
  version_ge 3.0.0 2.24.4
  ! version_ge 2.24.3 2.24.4
  ! version_ge 1.29.2 2.24.4
}

@test "require_docker rejects old Compose and a stopped daemon" {
  setup_fake_docker
  FAKE_COMPOSE_VERSION=2.24.3 run require_docker
  [ "$status" -ne 0 ]
  [[ "$output" == *"2.24.4"* ]]

  export FAKE_COMPOSE_VERSION=2.29.7
  FAKE_DOCKER_DOWN=1 run require_docker
  [ "$status" -ne 0 ]
  [[ "$output" == *"Docker"* ]]

  FAKE_DOCKER_DOWN=0 run require_docker
  [ "$status" -eq 0 ]
}

@test "get_compose_version parses the Compose CLI output" {
  setup_fake_docker
  [ "$(get_compose_version)" = "2.29.7" ]
  export FAKE_COMPOSE_VERSION=2.24.4
  [ "$(get_compose_version)" = "2.24.4" ]
}

@test "busy port is refused unless explicitly allowed" {
  port_in_use() { [ "$1" = "2283" ]; }
  run validate_port_value 2283 0
  [ "$status" -ne 0 ]
  [[ "$output" == *"already in use"* ]]
  run validate_port_value 2283 1
  [ "$status" -eq 0 ]
  [ "$output" = "2283" ]
}

@test "port values are normalized and bounded" {
  [ "$(normalize_port 2283)" = "2283" ]
  [ "$(normalize_port 02283)" = "2283" ]
  run normalize_port 0
  [ "$status" -ne 0 ]
  run normalize_port 65536
  [ "$status" -ne 0 ]
  run normalize_port abc
  [ "$status" -ne 0 ]
  run normalize_port ''
  [ "$status" -ne 0 ]
}

@test "real listening socket is detected" {
  python3 - "$BATS_TEST_TMPDIR/port" <<'PY' &
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
time.sleep(15)
PY
  pid=$!
  for _ in $(seq 1 50); do [ -s "$BATS_TEST_TMPDIR/port" ] && break; sleep 0.1; done
  [ -s "$BATS_TEST_TMPDIR/port" ] || { kill "$pid" 2>/dev/null || true; false; }
  port="$(cat "$BATS_TEST_TMPDIR/port")"
  run port_in_use "$port"
  rc=$status
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [ "$rc" -eq 0 ]
  run port_in_use "$port"
  [ "$status" -ne 0 ]
}

@test "memory check enforces 6 GiB" {
  ram_total_kb() { echo 6291456; }
  check_memory
  ram_total_kb() { echo 6291455; }
  run check_memory
  [ "$status" -ne 0 ]
  [[ "$output" == *"6 GB"* || "$output" == *"6 GiB"* ]]
}

@test "timezone defaults and validation work" {
  TZ=Europe/Stockholm detect_timezone > "$BATS_TEST_TMPDIR/tz"
  [ "$(cat "$BATS_TEST_TMPDIR/tz")" = "Europe/Stockholm" ]
  is_valid_timezone Etc/UTC
  is_valid_timezone Europe/Stockholm
  ! is_valid_timezone '../etc/passwd'
  ! is_valid_timezone '/etc/passwd'
  ! is_valid_timezone 'bad zone'
  ! is_valid_timezone 'Europe/'
}

@test "network filesystem types are refused" {
  ! is_network_fs_type ext4
  ! is_network_fs_type xfs
  for fs in nfs nfs4 cifs smb3 smbfs davfs fuse.sshfs fuse.rclone fuse.davfs fuse.s3fs ceph glusterfs fuse.glusterfs 9p; do
    is_network_fs_type "$fs"
  done
}

@test "network filesystems are refused for the database path" {
  mkdir -p "$BATS_TEST_TMPDIR/immich"
  filesystem_type_for_path() { echo nfs; }
  run validate_target_path "$BATS_TEST_TMPDIR/immich/postgres" "$BATS_TEST_TMPDIR/immich" "Database path" 1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Network"* ]]

  filesystem_type_for_path() { echo ext4; }
  validate_target_path "$BATS_TEST_TMPDIR/immich/postgres" "$BATS_TEST_TMPDIR/immich" "Database path" 1
}

@test "target paths reject files, symlinks, roots, ancestors, and unwritable parents" {
  mkdir -p "$BATS_TEST_TMPDIR/immich"
  touch "$BATS_TEST_TMPDIR/immich/file"
  run validate_target_path "$BATS_TEST_TMPDIR/immich/file" "$BATS_TEST_TMPDIR/immich" "Library path" 0
  [ "$status" -ne 0 ]

  ln -s "$BATS_TEST_TMPDIR/immich" "$BATS_TEST_TMPDIR/immich/link"
  run validate_target_path "$BATS_TEST_TMPDIR/immich/link" "$BATS_TEST_TMPDIR/immich" "Library path" 0
  [ "$status" -ne 0 ]

  run validate_target_path / "$BATS_TEST_TMPDIR/immich" "Library path" 0
  [ "$status" -ne 0 ]
  run validate_target_path "$BATS_TEST_TMPDIR/immich" "$BATS_TEST_TMPDIR/immich" "Library path" 0
  [ "$status" -ne 0 ]
  run validate_target_path "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/immich" "Library path" 0
  [ "$status" -ne 0 ]

  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    mkdir -p "$BATS_TEST_TMPDIR/readonly"
    chmod 555 "$BATS_TEST_TMPDIR/readonly"
    run validate_target_path "$BATS_TEST_TMPDIR/readonly/library" "$BATS_TEST_TMPDIR/immich" "Library path" 0
    rc=$status
    chmod 755 "$BATS_TEST_TMPDIR/readonly"
    [ "$rc" -ne 0 ]
  fi

  validate_target_path "$BATS_TEST_TMPDIR/immich/library" "$BATS_TEST_TMPDIR/immich" "Library path" 0
}

@test "disk checks list filesystems and warn below 20 GiB" {
  run list_disks
  [ "$status" -eq 0 ]
  [[ "$output" == *"Filesystem"* ]]
  [[ "$output" == *"Available"* ]]

  free_kb="$(disk_free_kb_for_path "$BATS_TEST_TMPDIR")"
  [[ "$free_kb" =~ ^[0-9]+$ ]]
  [ "$free_kb" -gt 0 ]

  disk_is_low 20971519
  ! disk_is_low 20971520
  ! disk_is_low 30000000

  disk_free_kb_for_path() { echo 1024; }
  run warn_if_low_disk "$BATS_TEST_TMPDIR" "Library path"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Warning"* ]]
}
