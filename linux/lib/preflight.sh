#!/usr/bin/env bash
# Linux preflight checks for immich-easy-install. This file is sourced.

version_ge() {
  local actual="${1#v}" required="${2#v}"
  local a1 a2 a3 r1 r2 r3

  if [[ ! $actual =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! $required =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    return 1
  fi

  IFS='.' read -r a1 a2 a3 <<< "$actual"
  IFS='.' read -r r1 r2 r3 <<< "$required"
  a1=$((10#$a1)); a2=$((10#$a2)); a3=$((10#$a3))
  r1=$((10#$r1)); r2=$((10#$r2)); r3=$((10#$r3))

  if (( a1 != r1 )); then
    (( a1 > r1 ))
    return
  fi
  if (( a2 != r2 )); then
    (( a2 > r2 ))
    return
  fi
  (( a3 >= r3 ))
}

get_compose_version() {
  local output="" version=""

  if ! command -v docker >/dev/null 2>&1; then
    return 1
  fi
  if ! output="$(docker compose version 2>/dev/null)"; then
    return 1
  fi
  if [[ $output =~ v?([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
    version="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
    printf '%s\n' "$version"
    return 0
  fi
  return 1
}

require_docker() {
  local version=""

  if ! command -v docker >/dev/null 2>&1; then
    error "Docker CLI was not found. Install Docker Engine and the Compose v2 plugin, then run the installer again."
    return 1
  fi
  if ! docker info >/dev/null 2>&1; then
    error "Docker daemon is not reachable. Start Docker and make sure your user can run 'docker info'."
    return 1
  fi
  if ! docker compose version >/dev/null 2>&1; then
    error "The 'docker compose' plugin is not available. Install Docker Compose v2.24.4 or newer."
    return 1
  fi
  if ! version="$(get_compose_version)"; then
    error "Could not determine the Docker Compose version. Version 2.24.4 or newer is required."
    return 1
  fi
  if ! version_ge "$version" "2.24.4"; then
    error "Docker Compose $version is too old. Version 2.24.4 or newer is required."
    return 1
  fi
  return 0
}

ram_total_kb() {
  local kb=""

  if [[ ! -r /proc/meminfo ]]; then
    return 1
  fi
  kb="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo)"
  if [[ ! $kb =~ ^[0-9]+$ ]]; then
    return 1
  fi
  printf '%s\n' "$kb"
}

check_memory() {
  local kb=""

  if ! kb="$(ram_total_kb)"; then
    error "Could not determine total memory from /proc/meminfo."
    return 1
  fi
  if (( kb < 6291456 )); then
    error "At least 6 GB of RAM is required; this system reports $((kb / 1024)) MB."
    return 1
  fi
  return 0
}

normalize_port() {
  local raw="${1:-}" digits=""

  if [[ ! $raw =~ ^[0-9]+$ ]]; then
    error "Port must be a number between 1 and 65535."
    return 1
  fi

  digits="${raw#"${raw%%[!0]*}"}"
  if [[ -z $digits ]]; then
    digits="0"
  fi

  if (( ${#digits} > 5 )) || (( 10#$digits < 1 || 10#$digits > 65535 )); then
    error "Port must be a number between 1 and 65535."
    return 1
  fi

  printf '%s\n' "$((10#$digits))"
}

port_in_use() {
  local port="${1:-}" output=""

  if [[ ! $port =~ ^[0-9]+$ ]]; then
    return 1
  fi

  if command -v ss >/dev/null 2>&1; then
    if output="$(ss -H -ltn "sport = :$port" 2>/dev/null)"; then
      [[ -n $output ]]
      return
    fi
  fi

  if command -v timeout >/dev/null 2>&1; then
    timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port" >/dev/null 2>&1
  else
    (exec 3<>"/dev/tcp/127.0.0.1/$port") >/dev/null 2>&1
  fi
}

validate_port_value() {
  local value="${1:-}" allow_busy="${2:-0}" canonical=""

  canonical="$(normalize_port "$value")" || return 1
  if [[ $allow_busy != "1" ]] && port_in_use "$canonical"; then
    error "Web port $canonical is already in use. Choose a free port or stop the program using it."
    return 1
  fi
  printf '%s\n' "$canonical"
}

detect_timezone() {
  local tz=""

  if [[ -n ${TZ:-} ]]; then
    printf '%s\n' "$TZ"
    return 0
  fi

  if [[ -r /etc/timezone ]]; then
    tz="$(head -n 1 /etc/timezone 2>/dev/null || true)"
    tz="${tz%$'\r'}"
    if [[ -n $tz ]]; then
      printf '%s\n' "$tz"
      return 0
    fi
  fi

  if command -v timedatectl >/dev/null 2>&1; then
    tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    if [[ -n $tz ]]; then
      printf '%s\n' "$tz"
      return 0
    fi
  fi

  if [[ -L /etc/localtime ]]; then
    tz="$(readlink -f /etc/localtime 2>/dev/null || readlink /etc/localtime 2>/dev/null || true)"
    if [[ $tz == */zoneinfo/* ]]; then
      tz="${tz#*/zoneinfo/}"
      if [[ -n $tz ]]; then
        printf '%s\n' "$tz"
        return 0
      fi
    fi
  fi

  printf 'Etc/UTC\n'
}

is_valid_timezone() {
  local tz="${1:-}"

  if [[ -z $tz || ${#tz} -gt 100 ]]; then
    return 1
  fi
  if [[ ! $tz =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]]; then
    return 1
  fi
  if [[ $tz == *".."* ]]; then
    return 1
  fi
  if [[ -d /usr/share/zoneinfo && ! -f "/usr/share/zoneinfo/$tz" ]]; then
    return 1
  fi
  return 0
}

_nearest_existing_ancestor() {
  local target="${1:-}" current=""

  [[ -n $target ]] || return 1
  current="$target"
  while [[ ! -e $current && ! -L $current ]]; do
    local parent="${current%/*}"
    if [[ -z $parent ]]; then
      parent="/"
    fi
    if [[ $parent == "$current" ]]; then
      break
    fi
    current="$parent"
  done
  printf '%s\n' "$current"
}

filesystem_type_for_path() {
  local target="${1:-}" dir="" fstype=""

  [[ -n $target ]] || return 1
  dir="$(_nearest_existing_ancestor "$target")" || return 1
  if [[ ! -d $dir ]]; then
    dir="$(dirname -- "$dir")"
  fi

  if command -v findmnt >/dev/null 2>&1; then
    fstype="$(findmnt -n -o FSTYPE -T "$dir" 2>/dev/null | head -n 1 || true)"
    if [[ -n $fstype ]]; then
      printf '%s\n' "$fstype"
      return 0
    fi
  fi

  if [[ -r /proc/mounts ]]; then
    if fstype="$(awk -v target="$dir" '
      function unescape(s) {
        gsub(/\\040/, " ", s)
        gsub(/\\011/, "\t", s)
        gsub(/\\012/, "\n", s)
        return s
      }
      {
        mp = unescape($2)
        prefix = (mp == "/") ? "/" : mp "/"
        if (target == mp || index(target, prefix) == 1) {
          if (length(mp) >= bestlen) {
            bestlen = length(mp)
            fstype = $3
          }
        }
      }
      END {
        if (fstype != "") print fstype
        else exit 1
      }
    ' /proc/mounts)"; then
      printf '%s\n' "$fstype"
      return 0
    fi
  fi

  return 1
}

is_network_fs_type() {
  case "${1:-}" in
    nfs | nfs4 | cifs | smb3 | smbfs | davfs | fuse.sshfs | fuse.rclone | fuse.davfs | fuse.s3fs | ceph | glusterfs | fuse.glusterfs | 9p)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

validate_target_path() {
  local path="${1:-}" install="${2:-}" label="${3:-Path}" forbid_network="${4:-0}"
  local ancestor="" fstype=""

  if [[ -z $path || $path != /* ]]; then
    error "$label must be an absolute path."
    return 1
  fi
  if ! path_is_safe_target "$path" "$install"; then
    error "$label cannot be /, the install folder, or one of its parents: $path"
    return 1
  fi
  if [[ -L $path ]]; then
    error "$label must not be a symbolic link: $path"
    return 1
  fi
  if [[ -e $path && ! -d $path ]]; then
    error "$label exists and is not a directory: $path"
    return 1
  fi

  ancestor="$(_nearest_existing_ancestor "$path")" || {
    error "Could not resolve a parent directory for $label: $path"
    return 1
  }
  if [[ ! -d $ancestor ]]; then
    error "$label has a parent that is not a directory: $ancestor"
    return 1
  fi
  if [[ ! -w $ancestor ]]; then
    error "$label parent directory is not writable: $ancestor"
    return 1
  fi

  if [[ $forbid_network == "1" ]]; then
    if ! fstype="$(filesystem_type_for_path "$path" 2>/dev/null)"; then
      error "Could not determine the filesystem type for $label: $path"
      return 1
    fi
    if is_network_fs_type "$fstype"; then
      error "Network filesystems are not supported for $label ($fstype): $path"
      return 1
    fi
  fi
  return 0
}

list_disks() {
  df -PTk 2>/dev/null | awk '
    BEGIN {
      split("tmpfs devtmpfs squashfs proc sysfs devpts mqueue cgroup cgroup2 securityfs debugfs tracefs pstore bpf autofs fusectl configfs", pseudo, " ")
      for (i in pseudo) skip[pseudo[i]] = 1
      printf "%-24s %-12s %12s %12s  %s\n", "Filesystem", "Type", "Total(KiB)", "Available", "Mounted on"
    }
    NR == 1 { next }
    {
      type = $2
      if (type in skip) next
      mount = $7
      for (i = 8; i <= NF; i++) mount = mount " " $i
      printf "%-24s %-12s %12s %12s  %s\n", $1, type, $3, $5, mount
    }
  '
}

disk_free_kb_for_path() {
  local path="${1:-}" ancestor=""

  [[ -n $path ]] || return 1
  ancestor="$(_nearest_existing_ancestor "$path")" || return 1
  if [[ ! -d $ancestor ]]; then
    ancestor="$(dirname -- "$ancestor")"
  fi
  df -Pk "$ancestor" 2>/dev/null | awk 'NR == 2 { print $4 }'
}

disk_is_low() {
  local available="${1:-}"

  if [[ ! $available =~ ^[0-9]+$ ]]; then
    return 1
  fi
  (( 10#$available < 20971520 ))
}

warn_if_low_disk() {
  local path="${1:-}" label="${2:-Path}" free_kb=""

  if free_kb="$(disk_free_kb_for_path "$path" 2>/dev/null)" && disk_is_low "$free_kb"; then
    warn "$label is on a disk with less than 20 GiB free ($((free_kb / 1024)) MiB available). You can continue, but Immich needs room for photos, database growth, and upgrades."
  fi
  return 0
}
