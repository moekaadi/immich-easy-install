#!/usr/bin/env bash
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT

setup_fake_docker() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$REPO_ROOT/tests/helpers/docker" "$BATS_TEST_TMPDIR/bin/docker"
  chmod +x "$BATS_TEST_TMPDIR/bin/docker"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export FAKE_DOCKER_LOG="$BATS_TEST_TMPDIR/docker.log"
  : > "$FAKE_DOCKER_LOG"
  unset FAKE_COMPOSE_VERSION FAKE_DOCKER_DOWN FAKE_DOCKER_UP_FAIL FAKE_DOCKER_DOWN_FAIL FAKE_DOCKER_VOLUME_EXISTS
}

setup_fake_ss() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$REPO_ROOT/tests/helpers/ss" "$BATS_TEST_TMPDIR/bin/ss"
  chmod +x "$BATS_TEST_TMPDIR/bin/ss"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

setup_fake_busy_ss() {
  local port="$1"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/ss" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *":${port}"*) printf 'LISTEN 0 4096 0.0.0.0:${port} 0.0.0.0:*\n' ;;
esac
exit 0
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/ss"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

setup_fake_curl() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$REPO_ROOT/tests/helpers/curl" "$BATS_TEST_TMPDIR/bin/curl"
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export FAKE_CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  export FAKE_FIXTURES_DIR="$REPO_ROOT/tests/fixtures"
  : > "$FAKE_CURL_LOG"
  unset FAKE_CURL_COMPOSE_FIXTURE
}

setup_fake_curl_with_compose() {
  setup_fake_curl
  export FAKE_CURL_COMPOSE_FIXTURE="$1"
}

setup_fake_docker_and_ss() {
  setup_fake_docker
  setup_fake_ss
}

setup_fake_docker_ss_and_curl() {
  setup_fake_docker_and_ss
  setup_fake_curl
}

create_existing_install() {
  local password="$1"
  local install_dir="${HOME:?HOME must be set}/immich"

  mkdir -p "$install_dir/library" "$install_dir/postgres"
  cp "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml" "$install_dir/docker-compose.yml"
  cp "$REPO_ROOT/tests/fixtures/example.env" "$install_dir/.env"
  env_set_file "$install_dir/.env" "$install_dir/.env" UPLOAD_LOCATION "$install_dir/library"
  env_set_file "$install_dir/.env" "$install_dir/.env" DB_DATA_LOCATION "$install_dir/postgres"
  env_set_file "$install_dir/.env" "$install_dir/.env" TZ "Etc/UTC"
  env_set_file "$install_dir/.env" "$install_dir/.env" IMMICH_VERSION "v4.0.1"
  env_set_file "$install_dir/.env" "$install_dir/.env" IMMICH_WEB_PORT "2283"
  env_set_file "$install_dir/.env" "$install_dir/.env" DB_PASSWORD "$password"
  write_override_file linux "$install_dir/docker-compose.override.yml"
}
