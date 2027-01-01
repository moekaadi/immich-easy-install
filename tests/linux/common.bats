#!/usr/bin/env bats

setup() {
  load 'helpers'
  source "$REPO_ROOT/linux/lib/common.sh"
}

@test "pinned version loads and invalid tags are rejected" {
  [ "$(load_pinned_version "$REPO_ROOT/config/immich-version.conf")" = "v4.0.1" ]

  printf 'IMMICH_VERSION=v4\n' > "$BATS_TEST_TMPDIR/bad.conf"
  run load_pinned_version "$BATS_TEST_TMPDIR/bad.conf"
  [ "$status" -ne 0 ]

  printf 'IMMICH_VERSION=\n' > "$BATS_TEST_TMPDIR/empty.conf"
  run load_pinned_version "$BATS_TEST_TMPDIR/empty.conf"
  [ "$status" -ne 0 ]

  printf 'OTHER=value\n' > "$BATS_TEST_TMPDIR/missing.conf"
  run load_pinned_version "$BATS_TEST_TMPDIR/missing.conf"
  [ "$status" -ne 0 ]
}

@test "release asset URLs are exact and unknown assets are rejected" {
  [ "$(release_asset_url v4.0.1 docker-compose.yml)" = "https://github.com/immich-app/immich/releases/download/v4.0.1/docker-compose.yml" ]
  [ "$(release_asset_url v4.0.1 example.env)" = "https://github.com/immich-app/immich/releases/download/v4.0.1/example.env" ]
  run release_asset_url v4.0.1 evil.sh
  [ "$status" -ne 0 ]
}

@test "generated passwords use only A-Za-z0-9 and differ" {
  first="$(generate_password)"
  second="$(generate_password)"
  [[ "$first" =~ ^[A-Za-z0-9]{32}$ ]]
  [[ "$second" =~ ^[A-Za-z0-9]{32}$ ]]
  [ "$first" != "$second" ]
}

@test "env values round-trip spaces, apostrophes, dollar signs, and quotes" {
  for value in "/home/moe/My Photos" "/home/moe/O'Brien" '/home/moe/$HOME' '/tmp/a#b' '/tmp/O'"'"'Brien/$HOME/"q"/back\slash'; do
    quoted="$(env_value_quote "$value")"
    printf 'UPLOAD_LOCATION=%s\n' "$quoted" > "$BATS_TEST_TMPDIR/env"
    [ "$(env_get "$BATS_TEST_TMPDIR/env" UPLOAD_LOCATION)" = "$value" ]
  done
}

@test "env quoting rejects newlines" {
  run env_value_quote $'bad\nvalue'
  [ "$status" -ne 0 ]
}

@test "env_get ignores commented and missing keys" {
  run env_get "$REPO_ROOT/tests/fixtures/example.env" TZ
  [ "$status" -ne 0 ]
  run env_get "$REPO_ROOT/tests/fixtures/example.env" NOT_A_KEY
  [ "$status" -ne 0 ]
}

@test "env_set_file updates commented TZ, preserves comments, and avoids duplicates" {
  cp "$REPO_ROOT/tests/fixtures/example.env" "$BATS_TEST_TMPDIR/.env"
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" TZ Europe/Stockholm
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" UPLOAD_LOCATION "/home/moe/My Photos"
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" IMMICH_WEB_PORT 2283
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" IMMICH_WEB_PORT 2284

  [ "$(grep -c '^TZ=' "$BATS_TEST_TMPDIR/.env")" -eq 1 ]
  [ "$(grep -c '^# TZ=' "$BATS_TEST_TMPDIR/.env")" -eq 0 ]
  [ "$(grep -c '^IMMICH_WEB_PORT=' "$BATS_TEST_TMPDIR/.env")" -eq 1 ]
  grep -q '^# Connection secret for postgres$' "$BATS_TEST_TMPDIR/.env"
  [ "$(env_get "$BATS_TEST_TMPDIR/.env" UPLOAD_LOCATION)" = "/home/moe/My Photos" ]
  [ "$(env_get "$BATS_TEST_TMPDIR/.env" IMMICH_WEB_PORT)" = "2284" ]
  [ "$(stat -c '%a' "$BATS_TEST_TMPDIR/.env")" = "600" ]
}

@test "env_set_file supports separate template and destination" {
  cp "$REPO_ROOT/tests/fixtures/example.env" "$BATS_TEST_TMPDIR/template.env"
  env_set_file "$BATS_TEST_TMPDIR/template.env" "$BATS_TEST_TMPDIR/.env" DB_PASSWORD "Secret123"
  [ "$(env_get "$BATS_TEST_TMPDIR/.env" DB_PASSWORD)" = "Secret123" ]
  [ "$(env_get "$BATS_TEST_TMPDIR/template.env" DB_PASSWORD)" = "postgres" ]
}

@test "paths normalize relative, tilde, parent, and root segments" {
  [ "$(normalize_path 'photos' '/srv/immich')" = "/srv/immich/photos" ]
  [ "$(normalize_path '~/pics' '/srv/immich')" = "$HOME/pics" ]
  [ "$(normalize_path '/a/b/../c/./d' '/x')" = "/a/c/d" ]
  [ "$(normalize_path '../../etc' '/srv/immich')" = "/etc" ]
  [ "$(normalize_path '/../../' '/x')" = "/" ]
}

@test "normalize_path rejects empty, whitespace, and newline input" {
  run normalize_path '' '/srv/immich'
  [ "$status" -ne 0 ]
  run normalize_path '   ' '/srv/immich'
  [ "$status" -ne 0 ]
  run normalize_path $'/tmp/a\nb' '/srv/immich'
  [ "$status" -ne 0 ]
}

@test "unsafe or overlapping targets are detected" {
  ! path_is_safe_target / /srv/immich
  ! path_is_safe_target /srv /srv/immich
  ! path_is_safe_target /srv/immich /srv/immich
  ! path_is_safe_target /srv/immich/ /srv/immich
  path_is_safe_target /srv/immich/library /srv/immich
  paths_overlap /srv/immich/library /srv/immich/library/sub
  paths_overlap /srv/immich/library /srv/immich/library
  ! paths_overlap /srv/immich/library /srv/immich/library2
}

@test "compose validation catches missing and disabled restart policies" {
  verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml"
  ! verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.missing-restart.yml"
  ! verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.no-restart.yml"
}

@test "compose validation rejects a missing required service" {
  sed '/^  redis:/,/^$/d' "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml" > "$BATS_TEST_TMPDIR/no-redis.yml"
  ! verify_compose_file "$BATS_TEST_TMPDIR/no-redis.yml"
}

@test "override keeps the official file and replaces only local mappings" {
  run render_compose_override linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"ports: !override"* ]]
  [[ "$output" == *'127.0.0.1:${IMMICH_WEB_PORT}:2283'* ]]
  [[ "$output" != *"immich_postgres"* ]]

  run render_compose_override windows
  [ "$status" -eq 0 ]
  [[ "$output" == *"volumes: !override"* ]]
  [[ "$output" == *'${DB_DATA_LOCATION}:/var/lib/postgresql/data'* ]]
  [[ "$output" == *"name: immich_postgres"* ]]

  run render_compose_override freebsd
  [ "$status" -ne 0 ]
}

@test "write_override_file writes LF-only YAML" {
  write_override_file linux "$BATS_TEST_TMPDIR/docker-compose.override.yml"
  [ -s "$BATS_TEST_TMPDIR/docker-compose.override.yml" ]
  ! grep -q $'\r' "$BATS_TEST_TMPDIR/docker-compose.override.yml"
  grep -q 'ports: !override' "$BATS_TEST_TMPDIR/docker-compose.override.yml"
}

@test "env template requires all official base keys" {
  verify_env_template "$REPO_ROOT/tests/fixtures/example.env"
  grep -v '^DB_PASSWORD=' "$REPO_ROOT/tests/fixtures/example.env" > "$BATS_TEST_TMPDIR/missing.env"
  ! verify_env_template "$BATS_TEST_TMPDIR/missing.env"
}

@test "download_file uses curl and returns failure from curl" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf 'downloaded\n' > "$out"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" download_file "https://example.invalid/file" "$BATS_TEST_TMPDIR/file"
  [ "$(cat "$BATS_TEST_TMPDIR/file")" = "downloaded" ]

  cat > "$BATS_TEST_TMPDIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
exit 22
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" "$BASH" -c 'source "$1"; download_file "https://example.invalid/file" "$2"' _ "$REPO_ROOT/linux/lib/common.sh" "$BATS_TEST_TMPDIR/missing"
  [ "$status" -ne 0 ]
}

@test "safe_remove_path refuses unsafe targets and removes safe ones" {
  mkdir -p "$BATS_TEST_TMPDIR/install/library" "$BATS_TEST_TMPDIR/install/postgres"
  echo data > "$BATS_TEST_TMPDIR/install/postgres/PG_VERSION"

  ! safe_remove_path / "$BATS_TEST_TMPDIR/install"
  ! safe_remove_path '' "$BATS_TEST_TMPDIR/install"
  ! safe_remove_path "$BATS_TEST_TMPDIR/install" "$BATS_TEST_TMPDIR/install"
  ! safe_remove_path "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/install"
  ! safe_remove_path 'relative/path' "$BATS_TEST_TMPDIR/install"

  [ -d "$BATS_TEST_TMPDIR/install/library" ]
  safe_remove_path "$BATS_TEST_TMPDIR/install/library" "$BATS_TEST_TMPDIR/install"
  [ ! -e "$BATS_TEST_TMPDIR/install/library" ]
  [ -d "$BATS_TEST_TMPDIR/install/postgres" ]

  safe_remove_path "$BATS_TEST_TMPDIR/install/missing" "$BATS_TEST_TMPDIR/install"
}

@test "prompts return defaults for empty input and custom values otherwise" {
  [ "$(printf '\n' | read_prompt 'Web port' '2283' 2>/dev/null)" = "2283" ]
  [ "$(printf '2284\n' | read_prompt 'Web port' '2283' 2>/dev/null)" = "2284" ]
  [ "$(printf 'secret\n' | read_secret_prompt 'Password: ' 2>/dev/null)" = "secret" ]
}
