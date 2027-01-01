#!/usr/bin/env bats

setup() {
  load 'helpers'
  source "$REPO_ROOT/linux/lib/common.sh"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}

@test "update refreshes compose and version while preserving DB_PASSWORD and paths" {
  create_existing_install "KeepThisPassword123"
  env_set_file "$HOME/immich/.env" "$HOME/immich/.env" IMMICH_VERSION "v3.9.0"
  setup_fake_docker_ss_and_curl
  before_library="$(env_get "$HOME/immich/.env" UPLOAD_LOCATION)"
  before_database="$(env_get "$HOME/immich/.env" DB_DATA_LOCATION)"

  run "$REPO_ROOT/linux/update.sh"
  [ "$status" -eq 0 ]
  [ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" = "KeepThisPassword123" ]
  [ "$(env_get "$HOME/immich/.env" UPLOAD_LOCATION)" = "$before_library" ]
  [ "$(env_get "$HOME/immich/.env" DB_DATA_LOCATION)" = "$before_database" ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_VERSION)" = "v4.0.1" ]
  cmp -s "$HOME/immich/docker-compose.yml" "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml"
  grep -q '/v4.0.1/docker-compose.yml' "$FAKE_CURL_LOG"
  grep -q '/v4.0.1/example.env' "$FAKE_CURL_LOG"
  grep -q '^compose config --quiet$' "$FAKE_DOCKER_LOG"
  grep -q '^compose pull$' "$FAKE_DOCKER_LOG"
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"
  [[ "$output" != *"KeepThisPassword123"* ]]
  ! grep -q '^compose down' "$FAKE_DOCKER_LOG"
}

@test "update dry-run writes nothing and makes no network or container changes" {
  create_existing_install "KeepThisPassword123"
  printf 'old compose\n' > "$HOME/immich/docker-compose.yml"
  before_env="$(cat "$HOME/immich/.env")"
  before_compose="$(cat "$HOME/immich/docker-compose.yml")"
  setup_fake_docker_ss_and_curl

  run "$REPO_ROOT/linux/update.sh" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Dry run"* ]]
  [ "$(cat "$HOME/immich/.env")" = "$before_env" ]
  [ "$(cat "$HOME/immich/docker-compose.yml")" = "$before_compose" ]
  [ ! -s "$FAKE_CURL_LOG" ]
  ! grep -Eq '^compose (config|pull|up)' "$FAKE_DOCKER_LOG"
  [[ "$output" != *"KeepThisPassword123"* ]]
}

@test "update leaves existing files alone when the downloaded compose is invalid" {
  create_existing_install "KeepThisPassword123"
  printf 'old compose\n' > "$HOME/immich/docker-compose.yml"
  cp "$HOME/immich/.env" "$BATS_TEST_TMPDIR/env.before"
  cp "$HOME/immich/docker-compose.override.yml" "$BATS_TEST_TMPDIR/override.before"
  setup_fake_docker_and_ss
  setup_fake_curl_with_compose "$REPO_ROOT/tests/fixtures/docker-compose.missing-restart.yml"

  run "$REPO_ROOT/linux/update.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"restart"* ]]
  [ "$(cat "$HOME/immich/docker-compose.yml")" = "old compose" ]
  cmp -s "$HOME/immich/.env" "$BATS_TEST_TMPDIR/env.before"
  cmp -s "$HOME/immich/docker-compose.override.yml" "$BATS_TEST_TMPDIR/override.before"
  ! grep -Eq '^compose (config|pull|up)' "$FAKE_DOCKER_LOG"
}

@test "update refuses an install without .env" {
  setup_fake_docker_and_ss
  run "$REPO_ROOT/linux/update.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"No existing install"* ]]
  [ ! -e "$HOME/immich" ]
}

@test "non-interactive uninstall stops containers without deleting data" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker

  run "$REPO_ROOT/linux/uninstall.sh" --non-interactive
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q -- '-v' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
  [ -f "$HOME/immich/docker-compose.yml" ] && [ -f "$HOME/immich/docker-compose.override.yml" ]
}

@test "non-interactive uninstall never deletes data even if DELETE is piped" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker

  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh" --non-interactive' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q -- '-v' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}

@test "typing DELETE removes containers and data" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker

  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans -v$' "$FAKE_DOCKER_LOG"
  [ ! -e "$HOME/immich/library" ] && [ ! -e "$HOME/immich/postgres" ] && [ ! -e "$HOME/immich/.env" ]
  [ ! -e "$HOME/immich/docker-compose.yml" ] && [ ! -e "$HOME/immich/docker-compose.override.yml" ]
  [ ! -e "$HOME/immich" ]
}

@test "Enter or EOF during uninstall keeps data" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker

  run bash -c 'printf "\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q -- '-v' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]

  : > "$FAKE_DOCKER_LOG"
  run bash -c '"$1/linux/uninstall.sh" </dev/null' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q -- '-v' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ]
}

@test "unsafe paths in .env abort confirmed deletion before removing anything" {
  create_existing_install "KeepThisPassword123"
  sed -i 's|^UPLOAD_LOCATION=.*|UPLOAD_LOCATION=/|' "$HOME/immich/.env"
  setup_fake_docker

  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unsafe"* || "$output" == *"unsafe"* || "$output" == *"cannot be"* ]]
  ! grep -q '^compose down' "$FAKE_DOCKER_LOG"
  [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}

@test "database path equal to an install ancestor aborts confirmed deletion" {
  create_existing_install "KeepThisPassword123"
  sed -i "s|^DB_DATA_LOCATION=.*|DB_DATA_LOCATION=$HOME|" "$HOME/immich/.env"
  setup_fake_docker

  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -ne 0 ]
  ! grep -q '^compose down' "$FAKE_DOCKER_LOG"
  [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
  [ -f "$HOME/immich/.env" ]
}

@test "uninstall dry-run does not call Docker, prompt, or delete" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker

  run "$REPO_ROOT/linux/uninstall.sh" --dry-run --non-interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Dry run"* ]]
  [ ! -s "$FAKE_DOCKER_LOG" ]
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}

@test "Compose down failure leaves data even when DELETE is typed" {
  create_existing_install "KeepThisPassword123"
  setup_fake_docker
  export FAKE_DOCKER_DOWN_FAIL=1

  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -ne 0 ]
  grep -q '^compose down --remove-orphans -v$' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}

@test "uninstall without .env fails without touching Docker" {
  setup_fake_docker
  mkdir -p "$HOME/immich"
  cp "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml" "$HOME/immich/docker-compose.yml"

  run "$REPO_ROOT/linux/uninstall.sh" --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *".env"* ]]
  [ ! -s "$FAKE_DOCKER_LOG" ]
  [ -f "$HOME/immich/docker-compose.yml" ]
}
