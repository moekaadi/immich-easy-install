#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/preflight.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/preflight.sh"

usage() {
  cat <<'EOF'
Usage: ./linux/uninstall.sh [OPTIONS]

Stop and remove the Immich containers and Compose network.
Data is kept by default. To delete your library, database, and settings,
run interactively and type DELETE when prompted.

Options:
  --non-interactive  Never prompt and never delete data.
  --dry-run          Show what would happen and exit without changes.
  --help             Show this help.

Environment:
  IMMICH_INSTALL_DIR  Override the install folder (default: ~/immich).
EOF
}

NON_INTERACTIVE=0
DRY_RUN=0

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
      *)
        error "Unknown option: $arg"
        printf 'Use --help for usage.\n' >&2
        return 2
        ;;
    esac
  done
  return 0
}

main() {
  local arg="" install_input="" answer="" delete_confirmed=0
  local library_raw="" db_raw="" library_path="" db_path=""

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

  if [[ -z ${HOME:-} ]]; then
    die "HOME is not set; cannot determine the default install directory."
  fi

  install_input="${IMMICH_INSTALL_DIR:-$HOME/immich}"
  INSTALL_DIR="$(normalize_path "$install_input" "$HOME")" || exit 1
  if [[ $INSTALL_DIR == "/" ]]; then
    die "Install directory cannot be /."
  fi
  ENV_FILE="$INSTALL_DIR/.env"
  COMPOSE_FILE="$INSTALL_DIR/docker-compose.yml"
  OVERRIDE_FILE="$INSTALL_DIR/docker-compose.override.yml"

  if [[ ! -f $ENV_FILE ]]; then
    die "No existing install found at $INSTALL_DIR (missing .env)."
  fi
  if [[ ! -f $COMPOSE_FILE ]]; then
    die "Existing install is missing docker-compose.yml: $COMPOSE_FILE"
  fi

  library_raw="$(env_get "$ENV_FILE" UPLOAD_LOCATION 2>/dev/null || true)"
  db_raw="$(env_get "$ENV_FILE" DB_DATA_LOCATION 2>/dev/null || true)"

  if (( DRY_RUN )); then
    info "Install directory: $INSTALL_DIR"
    info "Would run: docker compose down --remove-orphans (without -v)"
    info "Data kept by default: library, database, .env, and named volumes."
    info "Only an interactive response of exactly DELETE would add -v and remove the library, database, .env, compose files, and cache."
    info "Dry run: no Docker commands were run and no files were removed."
    return 0
  fi

  if (( ! NON_INTERACTIVE )); then
    answer="$(read_prompt "Type DELETE to also permanently delete your library, database, and settings; press Enter to remove containers only and keep data" "")"
    if [[ $answer == "DELETE" ]]; then
      delete_confirmed=1
    fi
  fi

  if (( delete_confirmed )); then
    if [[ -z $library_raw || -z $db_raw ]]; then
      die "Cannot delete data: .env is missing UPLOAD_LOCATION or DB_DATA_LOCATION."
    fi

    library_path="$(normalize_path "$library_raw" "$INSTALL_DIR")" || exit 1
    db_path="$(normalize_path "$db_raw" "$INSTALL_DIR")" || exit 1

    if ! path_is_safe_target "$library_path" "$INSTALL_DIR"; then
      die "Refusing to delete unsafe library path: $library_path"
    fi
    if ! path_is_safe_target "$db_path" "$INSTALL_DIR"; then
      die "Refusing to delete unsafe database path: $db_path"
    fi
    validate_target_path "$library_path" "$INSTALL_DIR" "Library path" 0 || exit 1
    validate_target_path "$db_path" "$INSTALL_DIR" "Database path" 1 || exit 1
    if paths_overlap "$library_path" "$db_path"; then
      die "Refusing to delete overlapping library and database paths: $library_path and $db_path"
    fi

    if ! compose_cmd "$INSTALL_DIR" down --remove-orphans -v; then
      error "Command failed: docker compose down --remove-orphans -v (in $INSTALL_DIR)"
      error "No data was deleted."
      exit 1
    fi

    safe_remove_path "$library_path" "$INSTALL_DIR" || exit 1
    safe_remove_path "$db_path" "$INSTALL_DIR" || exit 1
    safe_remove_path "$ENV_FILE" "$INSTALL_DIR" || exit 1
    safe_remove_path "$COMPOSE_FILE" "$INSTALL_DIR" || exit 1
    safe_remove_path "$OVERRIDE_FILE" "$INSTALL_DIR" || exit 1
    safe_remove_path "$INSTALL_DIR/cache" "$INSTALL_DIR" || exit 1

    rmdir -- "$INSTALL_DIR" 2>/dev/null || true

    info "Immich containers, network, and selected data were removed."
    return 0
  fi

  if ! compose_cmd "$INSTALL_DIR" down --remove-orphans; then
    error "Command failed: docker compose down --remove-orphans (in $INSTALL_DIR)"
    error "Your data and settings were kept."
    exit 1
  fi

  info "Immich containers and network were removed. Your data was kept:"
  info "  Library:  ${library_raw:-<unknown>}"
  info "  Database: ${db_raw:-<unknown>}"
  info "  Settings: $ENV_FILE"
  info "Named Docker volumes were kept because -v was not used."
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
