#!/usr/bin/env bats

setup() {
  load 'helpers'
  source "$REPO_ROOT/linux/lib/common.sh"
  source "$REPO_ROOT/linux/lib/preflight.sh"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}

@test "help exits cleanly and unknown flags are usage errors" {
  run "$REPO_ROOT/linux/install.sh" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]

  run "$REPO_ROOT/linux/install.sh" --bogus
  [ "$status" -eq 2 ]
}

@test "dry-run prints the plan and makes no changes" {
  setup_fake_docker_ss_and_curl
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Dry run"* ]]
  [[ "$output" == *"http://localhost:2283"* ]]
  [ ! -e "$HOME/immich" ]
  [ ! -s "$FAKE_CURL_LOG" ]
  ! grep -Eq '^compose (config|pull|up)' "$FAKE_DOCKER_LOG"
  [[ "$output" != *"DB_PASSWORD="* ]]
}

@test "fresh non-interactive install writes protected config and starts containers" {
  setup_fake_docker_ss_and_curl
  run "$REPO_ROOT/linux/install.sh" --non-interactive
  [ "$status" -eq 0 ]

  [ -f "$HOME/immich/.env" ]
  [ "$(stat -c '%a' "$HOME/immich/.env")" = "600" ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_VERSION)" = "v4.0.1" ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_WEB_PORT)" = "2283" ]
  [ "$(env_get "$HOME/immich/.env" UPLOAD_LOCATION)" = "$HOME/immich/library" ]
  [ "$(env_get "$HOME/immich/.env" DB_DATA_LOCATION)" = "$HOME/immich/postgres" ]
  [[ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" =~ ^[A-Za-z0-9]{32}$ ]]
  cmp -s "$HOME/immich/docker-compose.yml" "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml"
  grep -q 'ports: !override' "$HOME/immich/docker-compose.override.yml"
  [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]

  grep -q '/v4.0.1/docker-compose.yml' "$FAKE_CURL_LOG"
  grep -q '/v4.0.1/example.env' "$FAKE_CURL_LOG"
  grep -q '^compose config --quiet$' "$FAKE_DOCKER_LOG"
  grep -q '^compose pull$' "$FAKE_DOCKER_LOG"
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"

  password="$(env_get "$HOME/immich/.env" DB_PASSWORD)"
  [[ "$output" != *"$password"* ]]
}

@test "reconfigure keeps DB_PASSWORD and accepts the current port even when busy" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker
  setup_fake_busy_ss 2283
  before="$(env_get "$HOME/immich/.env" DB_PASSWORD)"

  run "$REPO_ROOT/linux/install.sh" --reconfigure --non-interactive
  [ "$status" -eq 0 ]
  [ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" = "$before" ]
  [ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" = "KeepThisPassword123" ]
  [[ "$output" != *"KeepThisPassword123"* ]]
  grep -q '^compose config --quiet$' "$FAKE_DOCKER_LOG"
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q '^compose pull$' "$FAKE_DOCKER_LOG"
}

@test "reconfigure keeps the installed IMMICH_VERSION from .env" {
  create_existing_install "KeepThisPassword123"
  env_set_file "$HOME/immich/.env" "$HOME/immich/.env" IMMICH_VERSION "v3.9.0"
  setup_fake_docker
  setup_fake_busy_ss 2283

  run "$REPO_ROOT/linux/install.sh" --reconfigure --non-interactive
  [ "$status" -eq 0 ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_VERSION)" = "v3.9.0" ]
  [[ "$output" != *"v4.0.1"* ]]
}

@test "fresh install refuses existing database data without .env" {
  setup_fake_docker_and_ss
  mkdir -p "$HOME/immich/postgres"
  echo data > "$HOME/immich/postgres/PG_VERSION"
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"existing database"* ]]
  [ ! -e "$HOME/immich/.env" ]
}

@test "fresh install refuses an unreadable existing database directory" {
  setup_fake_docker_and_ss
  if [ "${EUID:-$(id -u)}" -eq 0 ]; then
    skip "permission check is bypassed when running as root"
  fi
  mkdir -p "$HOME/immich/postgres"
  echo data > "$HOME/immich/postgres/PG_VERSION"
  chmod 000 "$HOME/immich/postgres"

  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  rc=$status
  chmod 700 "$HOME/immich/postgres"

  [ "$rc" -ne 0 ]
  [[ "$output" == *"cannot inspect"* ]]
  [ ! -e "$HOME/immich/.env" ]
}

@test "existing .env without --reconfigure is refused" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker_and_ss
  before="$(cat "$HOME/immich/.env")"
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"reconfigure"* ]]
  [ "$(cat "$HOME/immich/.env")" = "$before" ]
}

@test "reconfigure without an existing .env is refused" {
  setup_fake_docker_and_ss
  run "$REPO_ROOT/linux/install.sh" --reconfigure --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"No existing"* ]]
  [ ! -e "$HOME/immich/.env" ]
}

@test "old Compose and a stopped daemon fail before writes" {
  setup_fake_docker_and_ss
  FAKE_COMPOSE_VERSION=2.24.3 run "$REPO_ROOT/linux/install.sh" --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"2.24.4"* ]]
  [ ! -e "$HOME/immich" ]

  export FAKE_COMPOSE_VERSION=2.29.7
  FAKE_DOCKER_DOWN=1 run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"Docker"* ]]
  [ ! -e "$HOME/immich" ]
}

@test "non-interactive busy port fails without prompting or writing" {
  setup_fake_docker
  setup_fake_busy_ss 2283
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"already in use"* ]]
  [ ! -e "$HOME/immich" ]
}

@test "IMMICH_INSTALL_DIR override is respected by dry-run" {
  setup_fake_docker_and_ss
  export IMMICH_INSTALL_DIR="$BATS_TEST_TMPDIR/custom-install"
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"$IMMICH_INSTALL_DIR"* ]]
  [ ! -e "$IMMICH_INSTALL_DIR" ]
}

@test "invalid downloaded compose stops the install before writing files" {
  setup_fake_docker_ss_and_curl
  export FAKE_CURL_COMPOSE_FIXTURE="$REPO_ROOT/tests/fixtures/docker-compose.missing-restart.yml"
  run "$REPO_ROOT/linux/install.sh" --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"restart"* ]]
  [ ! -e "$HOME/immich" ]
}
