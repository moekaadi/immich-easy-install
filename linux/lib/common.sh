#!/usr/bin/env bash
# Shared helpers for the Linux installer scripts. This file is sourced.

error() { printf 'Error: %s\n' "$*" >&2; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
info() { printf '==> %s\n' "$*"; }
die() { error "$*"; exit 1; }

load_pinned_version() {
  local config="${1:-}" line value="" count=0

  if [[ -z $config || ! -r $config ]]; then
    error "Cannot read version config: ${config:-<empty>}"
    return 1
  fi

  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%$'\r'}"
    if [[ $line =~ ^[[:space:]]*IMMICH_VERSION=(.*)$ ]]; then
      value="${BASH_REMATCH[1]}"
      value="${value#"${value%%[![:space:]]*}"}"
      value="${value%"${value##*[![:space:]]}"}"
      count=$((count + 1))
    fi
  done < "$config"

  if (( count != 1 )); then
    error "Version config must contain exactly one IMMICH_VERSION line: $config"
    return 1
  fi

  if [[ ! $value =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    error "IMMICH_VERSION must be an exact vX.Y.Z release tag (got: ${value:-<empty>})"
    return 1
  fi

  printf '%s\n' "$value"
}

release_asset_url() {
  local tag="${1:-}" asset="${2:-}"

  if [[ ! $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    error "Invalid Immich release tag: ${tag:-<empty>}"
    return 1
  fi

  case "$asset" in
    docker-compose.yml | example.env) ;;
    *)
      error "Unsupported Immich release asset: ${asset:-<empty>}"
      return 1
      ;;
  esac

  printf 'https://github.com/immich-app/immich/releases/download/%s/%s\n' "$tag" "$asset"
}

generate_password() {
  local password="" chunk="" length=32

  while (( ${#password} < length )); do
    chunk="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 64 || true)"
    password+="$chunk"
  done

  printf '%s\n' "${password:0:length}"
}

env_value_quote() {
  local value="${1-}" out="" ch i

  if [[ $value == *$'\n'* || $value == *$'\r'* ]]; then
    error "Env values cannot contain newline or carriage return characters"
    return 1
  fi

  if [[ $value =~ ^[A-Za-z0-9_./:@%+=,~-]+$ ]]; then
    printf '%s\n' "$value"
    return 0
  fi

  if [[ $value != *"'"* ]]; then
    printf "'%s'\n" "$value"
    return 0
  fi

  for ((i = 0; i < ${#value}; i++)); do
    ch="${value:i:1}"
    case "$ch" in
      \\ ) out+="\\\\" ;;
      '"') out+='\"' ;;
      '$') out+='\$' ;;
      *) out+="$ch" ;;
    esac
  done
  printf '"%s"\n' "$out"
}

env_get() {
  local file="${1:-}" key="${2:-}" line raw="" value="" ch i found=0

  if [[ ! $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    error "Invalid env key: ${key:-<empty>}"
    return 1
  fi
  if [[ -z $file || ! -r $file ]]; then
    return 1
  fi

  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%$'\r'}"
    if [[ $line =~ ^[[:space:]]*${key}=(.*)$ ]]; then
      raw="${BASH_REMATCH[1]}"
      found=1
      break
    fi
  done < "$file"

  if (( found == 0 )); then
    return 1
  fi

  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"

  if [[ ${#raw} -ge 2 && $raw == \'*\' ]]; then
    printf '%s\n' "${raw:1:${#raw}-2}"
    return 0
  fi

  if [[ ${#raw} -ge 2 && $raw == \"*\" ]]; then
    value="${raw:1:${#raw}-2}"
    raw=""
    for ((i = 0; i < ${#value}; i++)); do
      ch="${value:i:1}"
      if [[ $ch == \\ && $((i + 1)) -lt ${#value} ]]; then
        i=$((i + 1))
        ch="${value:i:1}"
        case "$ch" in
          \\ | '"' | '$') raw+="$ch" ;;
          *) raw+="\\$ch" ;;
        esac
      else
        raw+="$ch"
      fi
    done
    printf '%s\n' "$raw"
    return 0
  fi

  raw="${raw%%[[:space:]]#*}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  printf '%s\n' "$raw"
  return 0
}

env_set_file() {
  local template="${1:-}" dest="${2:-}" key="${3:-}" value="${4-}"
  local quoted="" tmp="" dir=""

  if [[ ! $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    error "Invalid env key: ${key:-<empty>}"
    return 1
  fi
  if [[ -z $template || ! -r $template ]]; then
    error "Cannot read env template: ${template:-<empty>}"
    return 1
  fi
  if [[ -z $dest ]]; then
    error "Destination env path is required"
    return 1
  fi

  quoted="$(env_value_quote "$value")" || return 1
  dir="$(dirname -- "$dest")"
  if [[ ! -d $dir || ! -w $dir ]]; then
    error "Cannot write env file in directory: $dir"
    return 1
  fi

  tmp="$(mktemp "$dir/.env.tmp.XXXXXX")" || {
    error "Could not create a temporary env file in $dir"
    return 1
  }

  if ! ENV_KEY="$key" ENV_VAL="$quoted" awk '
    BEGIN { key = ENVIRON["ENV_KEY"]; val = ENVIRON["ENV_VAL"]; done = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      if (line ~ ("^[[:space:]]*#?[[:space:]]*" key "=")) {
        if (!done) {
          print key "=" val
          done = 1
        }
        next
      }
      print line
    }
    END {
      if (!done) {
        print key "=" val
      }
    }
  ' "$template" > "$tmp"; then
    rm -f -- "$tmp"
    error "Failed to update $dest"
    return 1
  fi

  chmod 600 "$tmp" || {
    rm -f -- "$tmp"
    error "Failed to set permissions on $dest"
    return 1
  }

  if ! mv -f -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    error "Failed to replace $dest"
    return 1
  fi
}

normalize_path() {
  local raw="${1-}" base="${2-}" path="" part
  local -a parts=() stack=()

  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"

  if [[ -z $raw || $raw == *$'\n'* || $raw == *$'\r'* ]]; then
    error "Path cannot be empty or contain line breaks"
    return 1
  fi

  if [[ -z $base ]]; then
    error "A base directory is required to resolve paths"
    return 1
  fi

  if [[ $raw == \~ ]]; then
    if [[ -z ${HOME:-} ]]; then
      error "Cannot expand ~ because HOME is not set"
      return 1
    fi
    raw="$HOME"
  elif [[ $raw == \~/* ]]; then
    if [[ -z ${HOME:-} ]]; then
      error "Cannot expand ~ because HOME is not set"
      return 1
    fi
    raw="$HOME/${raw:2}"
  elif [[ $raw != /* ]]; then
    raw="${base%/}/$raw"
  fi

  IFS='/' read -r -a parts <<< "$raw"
  for part in "${parts[@]}"; do
    case "$part" in
      '' | '.') ;;
      '..')
        if (( ${#stack[@]} > 0 )); then
          unset 'stack[${#stack[@]}-1]'
        fi
        ;;
      *) stack+=("$part") ;;
    esac
  done

  if (( ${#stack[@]} == 0 )); then
    printf '/\n'
  else
    local IFS='/'
    printf '/%s\n' "${stack[*]}"
  fi
}

path_is_safe_target() {
  local path="${1:-}" install="${2:-}"

  [[ -n $path && $path == /* ]] || return 1
  [[ -n $install && $install == /* ]] || return 1

  path="${path%/}"
  install="${install%/}"

  [[ -n $path ]] || return 1
  [[ $path == '/' ]] && return 1
  [[ $path == "$install" ]] && return 1
  [[ $install == "$path"/* ]] && return 1
  return 0
}

paths_overlap() {
  local a="${1%/}" b="${2%/}"

  [[ -n $a && -n $b ]] || return 1
  [[ $a == "$b" || $a == "$b"/* || $b == "$a"/* ]]
}

safe_remove_path() {
  local path="${1:-}" install="${2:-}" normalized=""

  if [[ -z $path || $path != /* ]]; then
    error "Refusing to remove unsafe path: ${path:-<empty>}"
    return 1
  fi
  if ! normalized="$(normalize_path "$path" "$install")"; then
    error "Refusing to remove unsafe path: $path"
    return 1
  fi
  if ! path_is_safe_target "$normalized" "$install"; then
    error "Refusing to remove unsafe path: $path"
    return 1
  fi
  if [[ ! -e $normalized && ! -L $normalized ]]; then
    return 0
  fi

  if ! rm -rf -- "$normalized"; then
    error "Failed to remove $normalized"
    return 1
  fi
}

render_compose_override() {
  local platform="${1:-}"

  case "$platform" in
    linux | windows) ;;
    *)
      error "Unsupported platform for compose override: ${platform:-<empty>}"
      return 1
      ;;
  esac

  cat <<'EOF'
# Generated by immich-easy-install. Local changes will be overwritten.
services:
  immich-server:
    ports: !override
      - "127.0.0.1:${IMMICH_WEB_PORT}:2283"
EOF

  if [[ $platform == "windows" ]]; then
    cat <<'EOF'
  database:
    volumes: !override
      - "${DB_DATA_LOCATION}:/var/lib/postgresql/data"
volumes:
  immich_postgres:
    name: immich_postgres
EOF
  fi
}

write_override_file() {
  local platform="${1:-}" dest="${2:-}" dir="" tmp=""

  if [[ -z $dest ]]; then
    error "Destination override path is required"
    return 1
  fi
  dir="$(dirname -- "$dest")"
  if [[ ! -d $dir || ! -w $dir ]]; then
    error "Cannot write override file in directory: $dir"
    return 1
  fi

  tmp="$(mktemp "$dir/.override.tmp.XXXXXX")" || {
    error "Could not create a temporary override file in $dir"
    return 1
  }

  if ! render_compose_override "$platform" > "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  chmod 644 "$tmp" || {
    rm -f -- "$tmp"
    return 1
  }
  if ! mv -f -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    error "Failed to replace $dest"
    return 1
  fi
}

verify_compose_file() {
  local file="${1:-}"

  if [[ -z $file || ! -r $file ]]; then
    return 1
  fi

  awk '
    BEGIN {
      n = split("immich-server immich-machine-learning redis database", req, " ")
      for (i = 1; i <= n; i++) required[req[i]] = 1
      in_services = 0
      current = ""
    }
    {
      line = $0
      sub(/\r$/, "", line)
      if (line ~ /^[[:space:]]*#/ || line ~ /^[[:space:]]*$/) next

      if (line ~ /^services:[[:space:]]*$/) {
        in_services = 1
        current = ""
        next
      }
      if (!in_services) next

      if (line ~ /^[^[:space:]]/) {
        in_services = 0
        current = ""
        next
      }

      if (line ~ /^  [A-Za-z0-9_.-]+:[[:space:]]*$/) {
        svc = line
        sub(/^  /, "", svc)
        sub(/:[[:space:]]*$/, "", svc)
        current = svc
        if (svc in required) found[svc] = 1
        next
      }

      if (current != "" && line ~ /^    restart:[[:space:]]*/) {
        val = line
        sub(/^    restart:[[:space:]]*/, "", val)
        sub(/[[:space:]]*#.*$/, "", val)
        gsub(/"/, "", val)
        gsub(/\047/, "", val)
        sub(/[[:space:]]+$/, "", val)
        if (val == "always" || val == "unless-stopped" || val ~ /^on-failure(:[0-9]+)?$/) {
          restart[current] = 1
        }
      }
    }
    END {
      for (i = 1; i <= n; i++) {
        if (!(req[i] in found) || !(req[i] in restart)) exit 1
      }
    }
  ' "$file"
}

verify_env_template() {
  local file="${1:-}" key value

  if [[ -z $file || ! -r $file ]]; then
    return 1
  fi

  for key in UPLOAD_LOCATION DB_DATA_LOCATION DB_PASSWORD DB_USERNAME DB_DATABASE_NAME; do
    value="$(env_get "$file" "$key" 2>/dev/null)" || return 1
    [[ -n $value ]] || return 1
  done
  return 0
}

download_file() {
  local url="${1:-}" dest="${2:-}"

  if [[ -z $url || -z $dest ]]; then
    error "download_file requires a URL and destination"
    return 1
  fi

  if command -v curl >/dev/null 2>&1; then
    if curl -fsSL -o "$dest" "$url"; then
      return 0
    fi
  elif command -v wget >/dev/null 2>&1; then
    if wget -q -O "$dest" "$url"; then
      return 0
    fi
  else
    error "Neither curl nor wget is available to download Immich files"
    return 1
  fi

  rm -f -- "$dest"
  error "Failed to download $url"
  return 1
}

compose_cmd() {
  local dir="${1:-}"
  shift || true

  if [[ -z $dir || ! -d $dir ]]; then
    error "Compose directory does not exist: ${dir:-<empty>}"
    return 1
  fi
  (cd "$dir" && docker compose "$@")
}

read_prompt() {
  local label="$1" default="${2-}" answer=""

  printf '%s [%s]: ' "$label" "$default" >&2
  if ! IFS= read -r answer; then
    printf '\n' >&2
    answer=""
  fi
  if [[ -z $answer ]]; then
    printf '%s\n' "$default"
  else
    printf '%s\n' "$answer"
  fi
}

read_secret_prompt() {
  local label="$1" answer=""

  printf '%s' "$label" >&2
  if [[ -t 0 ]]; then
    if ! IFS= read -rs answer; then
      answer=""
    fi
    printf '\n' >&2
  else
    if ! IFS= read -r answer; then
      answer=""
    fi
  fi
  printf '%s\n' "$answer"
}
