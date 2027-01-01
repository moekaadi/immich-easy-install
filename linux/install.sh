#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/preflight.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/preflight.sh"

usage() {
  cat <<'EOF'
Usage: ./linux/install.sh [OPTIONS]

Install or reconfigure Immich using the official Immich release files.

Options:
  --non-interactive  Accept all defaults; fail instead of prompting.
  --dry-run          Run checks, print the plan, and exit without writing.
  --reconfigure      Change settings using an existing install's .env.
  --help             Show this help.

Environment:
  IMMICH_INSTALL_DIR  Override the install folder (default: ~/immich).
EOF
}

NON_INTERACTIVE=0
DRY_RUN=0
RECONFIGURE=0

parse_args() {
  local arg

  for arg in "$@"; do
    case "$arg" in
      --help | -h)
        usage
        return 10
        ;;
      --non-interactive) NON_INTERACTIVE=1 ;;
      --dry-run) DRY_RUN=1 ;;
      --reconfigure) RECONFIGURE=1 ;;
      *)
        error "Unknown option: $arg"
        printf 'Use --help for usage.\n' >&2
        return 2
        ;;
    esac
  done
  return 0
}

STAGING_DIR=""
cleanup() {
  if [[ -n ${STAGING_DIR:-} && -d $STAGING_DIR ]]; then
    rm -rf -- "$STAGING_DIR"
  fi
}

collect_port() {
  local default_port="$1" current_port="$2" allow_busy=0 candidate="" canonical="" raw=""

  if (( NON_INTERACTIVE )); then
    candidate="$(normalize_port "$default_port")" || return 1
    if (( RECONFIGURE )) && [[ $candidate == "$current_port" ]]; then
      allow_busy=1
    fi
    validate_port_value "$candidate" "$allow_busy"
    return $?
  fi

  while true; do
    raw="$(read_prompt "Web port" "$default_port")"
    if ! candidate="$(normalize_port "$raw")"; then
      warn "Please enter a whole number between 1 and 65535."
      continue
    fi
    allow_busy=0
    if (( RECONFIGURE )) && [[ $candidate == "$current_port" ]]; then
      allow_busy=1
    fi
    if canonical="$(validate_port_value "$candidate" "$allow_busy")"; then
      printf '%s\n' "$canonical"
      return 0
    fi
    warn "Please try another port."
  done
}

collect_path() {
  local label="$1" default_path="$2" install_dir="$3" forbid_network="$4"
  local other_path="${5:-}" require_disjoint="${6:-0}"
  local raw="" candidate=""

  if (( NON_INTERACTIVE )); then
    candidate="$(normalize_path "$default_path" "$install_dir")" || return 1
    validate_target_path "$candidate" "$install_dir" "$label" "$forbid_network" || return 1
    if [[ $require_disjoint == "1" ]] && paths_overlap "$candidate" "$other_path"; then
      error "$label must not overlap the library path: $candidate"
      return 1
    fi
    printf '%s\n' "$candidate"
    return 0
  fi

  while true; do
    raw="$(read_prompt "$label" "$default_path")"
    if ! candidate="$(normalize_path "$raw" "$install_dir")"; then
      warn "Please enter a valid path."
      continue
    fi
    if ! validate_target_path "$candidate" "$install_dir" "$label" "$forbid_network"; then
      warn "Please try another path."
      continue
    fi
    if [[ $require_disjoint == "1" ]] && paths_overlap "$candidate" "$other_path"; then
      warn "$label must not overlap $other_path. Please try another path."
      continue
    fi
    printf '%s\n' "$candidate"
    return 0
  done
}

collect_timezone() {
  local default_tz="$1" raw="" candidate=""

  if (( NON_INTERACTIVE )); then
    if ! is_valid_timezone "$default_tz"; then
      error "Invalid timezone: ${default_tz:-<empty>}. Use an IANA name such as Europe/Stockholm."
      return 1
    fi
    printf '%s\n' "$default_tz"
    return 0
  fi

  while true; do
    raw="$(read_prompt "Timezone" "$default_tz")"
    candidate="$raw"
    if is_valid_timezone "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
    warn "Use an IANA timezone name such as Europe/Stockholm or Etc/UTC."
  done
}

collect_password() {
  local generated="" answer=""

  generated="$(generate_password)"
  if (( NON_INTERACTIVE )); then
    printf '%s\n' "$generated"
    return 0
  fi

  while true; do
    answer="$(read_secret_prompt "Database password [press Enter to accept the generated value]: ")"
    if [[ -z $answer ]]; then
      printf '%s\n' "$generated"
      return 0
    fi
    if [[ $answer =~ ^[A-Za-z0-9]+$ ]]; then
      printf '%s\n' "$answer"
      return 0
    fi
    warn "Use only the characters A-Z, a-z, and 0-9."
  done
}

print_plan() {
  info "Install directory: $INSTALL_DIR"
  info "Web UI: http://localhost:$WEB_PORT (published on 127.0.0.1 only)"
  info "Library path: $LIBRARY_PATH"
  info "Database path: $DB_DATA_LOCATION"
  info "Timezone: $TZ_VALUE"
  if (( RECONFIGURE )); then
    info "Installed Immich version: ${existing_version:-<unset>} (unchanged; use update.sh to change)"
    info "Mode: reconfigure existing install; DB_PASSWORD is kept unchanged"
    info "Actions: update .env and docker-compose.override.yml, validate Compose, recreate containers"
  else
    local compose_url="" env_url=""

    compose_url="$(release_asset_url "$VERSION" docker-compose.yml)" || return 1
    env_url="$(release_asset_url "$VERSION" example.env)" || return 1
    info "Immich version: $VERSION"
    info "Official release assets: $compose_url and $env_url"
    info "Mode: fresh install"
    info "Actions: download official files, write .env and docker-compose.override.yml, pull images, start containers"
  fi
  info "Dry run: no files were written and no containers were changed."
}

apply_fresh() {
  local compose_url="" env_url=""

  compose_url="$(release_asset_url "$VERSION" docker-compose.yml)" || return 1
  env_url="$(release_asset_url "$VERSION" example.env)" || return 1

  info "Downloading official Immich files for $VERSION"
  download_file "$compose_url" "$STAGING_DIR/docker-compose.yml" || return 1
  download_file "$env_url" "$STAGING_DIR/example.env" || return 1

  if ! verify_compose_file "$STAGING_DIR/docker-compose.yml"; then
    error "Downloaded official docker-compose.yml failed validation: required services or restart policies are missing."
    return 1
  fi
  if ! verify_env_template "$STAGING_DIR/example.env"; then
    error "Downloaded official example.env is missing required variables."
    return 1
  fi

  cp "$STAGING_DIR/example.env" "$STAGING_DIR/.env"
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" IMMICH_VERSION "$VERSION" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" IMMICH_WEB_PORT "$WEB_PORT" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" UPLOAD_LOCATION "$LIBRARY_PATH" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" DB_DATA_LOCATION "$DB_DATA_LOCATION" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" TZ "$TZ_VALUE" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" DB_PASSWORD "$PASSWORD_VALUE" || return 1
  write_override_file linux "$STAGING_DIR/docker-compose.override.yml" || return 1
  return 0
}

apply_reconfigure() {
  local before_version="" after_version=""

  if [[ ! -f "$INSTALL_DIR/docker-compose.yml" ]]; then
    error "Existing install is missing docker-compose.yml: $INSTALL_DIR/docker-compose.yml"
    return 1
  fi
  if ! verify_compose_file "$INSTALL_DIR/docker-compose.yml"; then
    error "Existing docker-compose.yml failed validation: required services or restart policies are missing."
    return 1
  fi

  before_version="$(env_get "$ENV_FILE" IMMICH_VERSION 2>/dev/null || true)"
  cp "$ENV_FILE" "$STAGING_DIR/.env"
  chmod 600 "$STAGING_DIR/.env"
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" IMMICH_WEB_PORT "$WEB_PORT" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" UPLOAD_LOCATION "$LIBRARY_PATH" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" DB_DATA_LOCATION "$DB_DATA_LOCATION" || return 1
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" TZ "$TZ_VALUE" || return 1

  after_version="$(env_get "$STAGING_DIR/.env" IMMICH_VERSION 2>/dev/null || true)"
  if [[ $before_version != "$after_version" ]]; then
    error "Refusing to continue: IMMICH_VERSION would change during reconfigure. Use update.sh to change versions."
    return 1
  fi

  if [[ "$(env_get "$STAGING_DIR/.env" DB_PASSWORD)" != "$PASSWORD_VALUE" ]]; then
    error "Refusing to continue: DB_PASSWORD would change during reconfigure."
    return 1
  fi
  write_override_file linux "$STAGING_DIR/docker-compose.override.yml" || return 1
  return 0
}

run_compose_checked() {
  if ! compose_cmd "$INSTALL_DIR" "$@"; then
    error "Command failed: docker compose $* (in $INSTALL_DIR)"
    error "Check the output above, then inspect logs with: cd \"$INSTALL_DIR\" && docker compose logs"
    exit 1
  fi
}

main() {
  local arg=""
  local install_input="" default_port="" current_port="" default_library="" default_db=""
  local default_tz="" existing_password="" existing_version="" old_library="" old_db=""

  for arg in "$@"; do
    if [[ $arg == "--help" || $arg == "-h" ]]; then
      usage
      return 0
    fi
  done
  parse_args "$@" || {
    local rc=$?
    if (( rc == 2 )); then
      return 2
    fi
    return 0
  }

  trap cleanup EXIT

  if [[ -z ${HOME:-} ]]; then
    die "HOME is not set; cannot determine the default install directory."
  fi
  if ! command -v awk >/dev/null 2>&1 || ! command -v sed >/dev/null 2>&1; then
    die "Required basic tools (awk, sed) are missing."
  fi

  install_input="${IMMICH_INSTALL_DIR:-$HOME/immich}"
  INSTALL_DIR="$(normalize_path "$install_input" "$HOME")" || exit 1
  if [[ $INSTALL_DIR == "/" ]]; then
    die "Install directory cannot be /."
  fi
  ENV_FILE="$INSTALL_DIR/.env"

  if (( RECONFIGURE )); then
    if [[ ! -f $ENV_FILE ]]; then
      die "No existing install found at $INSTALL_DIR (missing .env). Run install.sh first."
    fi
    existing_password="$(env_get "$ENV_FILE" DB_PASSWORD 2>/dev/null || true)"
    if [[ -z $existing_password ]]; then
      die "Existing .env has no DB_PASSWORD. Refusing to generate a new password for an existing install."
    fi
    existing_version="$(env_get "$ENV_FILE" IMMICH_VERSION 2>/dev/null || true)"
    PASSWORD_VALUE="$existing_password"
  else
    VERSION="$(load_pinned_version "$REPO_ROOT/config/immich-version.conf")" || exit 1
    if [[ -e $ENV_FILE || -L $ENV_FILE ]]; then
      die "Existing install found at $INSTALL_DIR (.env exists). Use --reconfigure to change settings or update.sh to update."
    fi
    if [[ -d "$INSTALL_DIR/postgres" ]]; then
      local postgres_entries=""
      if ! postgres_entries="$(ls -A "$INSTALL_DIR/postgres" 2>/dev/null)"; then
        die "Refusing to continue: cannot inspect existing database directory $INSTALL_DIR/postgres without .env. Fix permissions or choose another install folder."
      fi
      if [[ -n $postgres_entries ]]; then
        die "Refusing to continue: existing database data found in $INSTALL_DIR/postgres without .env. Restore .env or choose another install folder."
      fi
    fi
  fi

  require_docker || exit 1
  check_memory || exit 1
  info "Available disks:"
  list_disks || warn "Could not list disks."

  if (( RECONFIGURE )); then
    default_port="$(env_get "$ENV_FILE" IMMICH_WEB_PORT 2>/dev/null || true)"
    default_port="${default_port:-2283}"
    current_port="$(normalize_port "$default_port")" || exit 1
    default_library="$(env_get "$ENV_FILE" UPLOAD_LOCATION 2>/dev/null || true)"
    default_db="$(env_get "$ENV_FILE" DB_DATA_LOCATION 2>/dev/null || true)"
    default_tz="$(env_get "$ENV_FILE" TZ 2>/dev/null || true)"
    if [[ -z $default_library ]]; then
      die "Existing .env is missing UPLOAD_LOCATION."
    fi
    if [[ -z $default_db ]]; then
      die "Existing .env is missing DB_DATA_LOCATION."
    fi
    if [[ -z $default_tz ]]; then
      default_tz="$(detect_timezone)"
    fi
    old_library="$(normalize_path "$default_library" "$INSTALL_DIR" 2>/dev/null || true)"
    old_db="$(normalize_path "$default_db" "$INSTALL_DIR" 2>/dev/null || true)"
  else
    default_port="2283"
    current_port=""
    default_library="$INSTALL_DIR/library"
    default_db="$INSTALL_DIR/postgres"
    default_tz="$(detect_timezone)"
  fi

  WEB_PORT="$(collect_port "$default_port" "$current_port")" || exit 1
  LIBRARY_PATH="$(collect_path "Library path" "$default_library" "$INSTALL_DIR" 0)" || exit 1
  DB_DATA_LOCATION="$(collect_path "Database path" "$default_db" "$INSTALL_DIR" 1 "$LIBRARY_PATH" 1)" || exit 1
  TZ_VALUE="$(collect_timezone "$default_tz")" || exit 1

  if (( RECONFIGURE )); then
    PASSWORD_VALUE="$existing_password"
    if [[ $LIBRARY_PATH != "$old_library" || $DB_DATA_LOCATION != "$old_db" ]]; then
      warn "Changing a data path does not move existing files. Move your library or database data manually if needed."
    fi
  else
    PASSWORD_VALUE="$(collect_password)" || exit 1
  fi

  warn_if_low_disk "$LIBRARY_PATH" "Library path"
  if [[ $DB_DATA_LOCATION != "$LIBRARY_PATH" ]]; then
    warn_if_low_disk "$DB_DATA_LOCATION" "Database path"
  fi

  if (( DRY_RUN )); then
    print_plan || exit 1
    return 0
  fi

  STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/immich-easy-install.XXXXXX")" || die "Could not create a staging directory."
  if (( RECONFIGURE )); then
    apply_reconfigure || exit 1
  else
    apply_fresh || exit 1
  fi

  mkdir -p -- "$INSTALL_DIR" || die "Could not create install directory: $INSTALL_DIR"
  mkdir -p -- "$LIBRARY_PATH" || die "Could not create library directory: $LIBRARY_PATH"
  mkdir -p -- "$DB_DATA_LOCATION" || die "Could not create database directory: $DB_DATA_LOCATION"

  if (( ! RECONFIGURE )); then
    mv -f -- "$STAGING_DIR/docker-compose.yml" "$INSTALL_DIR/docker-compose.yml" || die "Could not install docker-compose.yml."
  fi
  mv -f -- "$STAGING_DIR/docker-compose.override.yml" "$INSTALL_DIR/docker-compose.override.yml" || die "Could not install docker-compose.override.yml."
  mv -f -- "$STAGING_DIR/.env" "$ENV_FILE" || die "Could not install .env."
  chmod 600 "$ENV_FILE" || die "Could not set permissions on .env."

  run_compose_checked config --quiet
  if (( ! RECONFIGURE )); then
    run_compose_checked pull
  fi
  run_compose_checked up -d --remove-orphans

  info "Immich is starting at http://localhost:$WEB_PORT"
  info "Open it in your browser and create the first admin account."
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
