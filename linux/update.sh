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
Usage: ./linux/update.sh [OPTIONS]

Refresh the official Immich files and containers for the pinned release.
DB_PASSWORD, data paths, and your data are left unchanged.

Options:
  --dry-run  Show what would happen and exit without writing.
  --help     Show this help.

The pinned release tag comes from config/immich-version.conf.
EOF
}

DRY_RUN=0
STAGING_DIR=""

parse_args() {
  local arg

  for arg in "$@"; do
    case "$arg" in
      --help | -h)
        usage
        return 10
        ;;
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

cleanup() {
  if [[ -n ${STAGING_DIR:-} && -d $STAGING_DIR ]]; then
    rm -rf -- "$STAGING_DIR"
  fi
}

run_compose_checked() {
  if ! compose_cmd "$INSTALL_DIR" "$@"; then
    error "Command failed: docker compose $* (in $INSTALL_DIR)"
    error "Check the output above, then inspect logs with: cd \"$INSTALL_DIR\" && docker compose logs"
    exit 1
  fi
}

main() {
  local arg="" version="" old_version="" compose_url="" env_url=""
  local install_input="" before_password="" after_password=""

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

  version="$(load_pinned_version "$REPO_ROOT/config/immich-version.conf")" || exit 1
  install_input="${IMMICH_INSTALL_DIR:-$HOME/immich}"
  INSTALL_DIR="$(normalize_path "$install_input" "$HOME")" || exit 1
  if [[ $INSTALL_DIR == "/" ]]; then
    die "Install directory cannot be /."
  fi
  ENV_FILE="$INSTALL_DIR/.env"

  if [[ ! -f $ENV_FILE ]]; then
    die "No existing install found at $INSTALL_DIR (missing .env). Run install.sh first."
  fi
  if [[ ! -f "$INSTALL_DIR/docker-compose.yml" ]]; then
    die "Existing install is missing docker-compose.yml: $INSTALL_DIR/docker-compose.yml"
  fi

  old_version="$(env_get "$ENV_FILE" IMMICH_VERSION 2>/dev/null || true)"
  compose_url="$(release_asset_url "$version" docker-compose.yml)" || exit 1
  env_url="$(release_asset_url "$version" example.env)" || exit 1

  if (( DRY_RUN )); then
    info "Install directory: $INSTALL_DIR"
    info "Pinned Immich version: $version"
    info "Current IMMICH_VERSION: ${old_version:-<unset>}"
    info "Official release assets: $compose_url and $env_url"
    info "Actions: download official files, validate compose and env, replace docker-compose.yml and docker-compose.override.yml, set IMMICH_VERSION in .env, pull images, recreate containers"
    info "DB_PASSWORD, data paths, and database/library data are left unchanged."
    info "Dry run: no files were written and no containers were changed."
    return 0
  fi

  require_docker || exit 1

  STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/immich-update.XXXXXX")" || die "Could not create a staging directory."

  info "Downloading official Immich files for $version"
  download_file "$compose_url" "$STAGING_DIR/docker-compose.yml" || exit 1
  download_file "$env_url" "$STAGING_DIR/example.env" || exit 1

  if ! verify_compose_file "$STAGING_DIR/docker-compose.yml"; then
    error "Downloaded official docker-compose.yml failed validation: required services or restart policies are missing."
    exit 1
  fi
  if ! verify_env_template "$STAGING_DIR/example.env"; then
    error "Downloaded official example.env is missing required variables."
    exit 1
  fi

  before_password="$(env_get "$ENV_FILE" DB_PASSWORD 2>/dev/null || true)"
  cp "$ENV_FILE" "$STAGING_DIR/.env"
  chmod 600 "$STAGING_DIR/.env"
  env_set_file "$STAGING_DIR/.env" "$STAGING_DIR/.env" IMMICH_VERSION "$version" || exit 1
  after_password="$(env_get "$STAGING_DIR/.env" DB_PASSWORD 2>/dev/null || true)"
  if [[ $before_password != "$after_password" ]]; then
    die "Refusing to continue: DB_PASSWORD would change during update."
  fi
  write_override_file linux "$STAGING_DIR/docker-compose.override.yml" || exit 1

  mv -f -- "$STAGING_DIR/docker-compose.yml" "$INSTALL_DIR/docker-compose.yml" || die "Could not replace docker-compose.yml."
  mv -f -- "$STAGING_DIR/docker-compose.override.yml" "$INSTALL_DIR/docker-compose.override.yml" || die "Could not replace docker-compose.override.yml."
  mv -f -- "$STAGING_DIR/.env" "$ENV_FILE" || die "Could not replace .env."
  chmod 600 "$ENV_FILE" || die "Could not set permissions on .env."

  run_compose_checked config --quiet
  run_compose_checked pull
  run_compose_checked up -d --remove-orphans

  info "Immich has been refreshed to $version."
  info "Open http://localhost:$(env_get "$ENV_FILE" IMMICH_WEB_PORT 2>/dev/null || echo 2283) when the containers are healthy."
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
