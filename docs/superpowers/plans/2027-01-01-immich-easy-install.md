# Immich Easy Install Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the tested Linux and Windows installers, update/uninstall scripts, CI, and documentation described by the approved README.

**Architecture:** Each platform has three thin entry scripts and two focused libraries (common helpers and preflight checks). Both download the pinned official Immich compose/env files, keep the official compose file untouched, layer a generated `docker-compose.override.yml` for the localhost port and Windows database volume, and store runtime files outside the repository. Linux uses Bash; Windows uses PowerShell 5.1-compatible code.

**Tech Stack:** Bash, Docker Compose v2.24.4+, PowerShell 5.1+, ShellCheck, Bats, PSScriptAnalyzer, Pester 5, GitHub Actions.

**Spec:** `docs/superpowers/specs/2027-01-01-immich-easy-install-design.md` and the approved `README.md`.

## Global Constraints

- Official `docker-compose.yml` and `example.env` come from `https://github.com/immich-app/immich/releases/download/<tag>/<asset>`; the only tag source is `config/immich-version.conf` (`vX.Y.Z`, initially `v4.0.1`).
- Never hardcode a secret, never commit `.env`, and never print a password in dry-run output or logs.
- Runtime install root: `IMMICH_INSTALL_DIR`, else `$HOME/immich` (Linux) or `%USERPROFILE%\immich` (Windows).
- Linux database is a bind mount; Windows database is named volume `immich_postgres` or a `\\wsl$\...` / `\\wsl.localhost\...` path only.
- Minimum Docker Compose version is `2.24.4`; minimum RAM is 6 GiB; low-disk warning threshold is 20 GiB.
- Flags: Linux `--non-interactive`, `--dry-run`, `--reconfigure`; Windows `-NonInteractive`, `-DryRun`, `-Reconfigure`.
- `.env` uses UTF-8 without BOM and LF line endings; `DB_PASSWORD` is never written by update or reconfigure.
- Uninstall keeps data unless the user interactively types `DELETE`; non-interactive/dry-run never deletes data.
- Use only tools already required above plus Python 3 for tests; do not add runtime dependencies.

## Tooling Note

The current container is Alpine without bash, shellcheck, bats, or pwsh on `PATH`. CI is authoritative. For local verification, install tools outside the repo (for example under `/tmp/opencode/tools`) without writing under `~/.config` or `~/.local`; if PowerShell/Pester cannot run locally, report that clearly and rely on the Windows CI job.

## Review Focus

1. Reconfigure or update changing `DB_PASSWORD` — Task 3, 4, 6, 7 tests compare the password before and after.
2. Existing data without `.env` being paired with a fresh password — Task 3 and 6 tests expect refusal.
3. Deletion following tampered/unsafe `.env` paths — Task 4 and 7 tests use `/`, install-root, and ancestor paths and expect refusal before removal.
4. Compose below 2.24.4 or a service without a valid restart policy — Task 2, 3, 5, 6 tests cover both.
5. Env quoting and path safety — Task 2 and 5 round-trip spaces, apostrophes, `$`, and Windows slashes; Task 2, 3, 5, 6 cover network-share database paths.

---

### Task 1: Repository foundation and pinned release config

**Files:**
- Create: `.gitignore`, `LICENSE`, `config/immich-version.conf`
- Create: `tests/fixtures/docker-compose.valid.yml`, `tests/fixtures/docker-compose.missing-restart.yml`, `tests/fixtures/docker-compose.no-restart.yml`, `tests/fixtures/example.env`
- Create: `tests/helpers/docker`, `tests/helpers/docker.cmd`, `tests/helpers/ss`

**Interfaces:**
- Produces: config file consumed by `load_pinned_version` / `Get-PinnedVersion`; fixtures consumed by all test suites; fake CLIs consumed by integration tests and CI.

- [ ] **Step 1: Create the ignore rules and license**

`.gitignore` (root-anchored so test fixtures stay tracked):
```gitignore
/.env
/library/
/postgres/
/cache/
/docker-compose.yml
/docker-compose.override.yml
/example.env
```

`LICENSE`: MIT License, `Copyright (c) 2027 moekaadi`.

- [ ] **Step 2: Create the pinned config and fixtures**

`config/immich-version.conf`:
```ini
# Immich release tag used for release asset downloads and image pins.
IMMICH_VERSION=v4.0.1
```

`tests/fixtures/docker-compose.valid.yml`: four services (`immich-server`, `immich-machine-learning`, `redis`, `database`), each with `restart: always`; `immich-server` has `ports: - '2283:2283'`; `database` has `volumes: - ${DB_DATA_LOCATION}:/var/lib/postgresql/data`.

`tests/fixtures/docker-compose.missing-restart.yml`: same, with the `restart:` line removed from `database`.
`tests/fixtures/docker-compose.no-restart.yml`: same, with `restart: "no"` for `redis`.
`tests/fixtures/example.env`: official-shaped env fixture:
```dotenv
# The location where your uploaded files are stored
UPLOAD_LOCATION=./library
# The location where your database files are stored
DB_DATA_LOCATION=./postgres
# To set a timezone, uncomment the next line
# TZ=Etc/UTC
# The Immich version to use
IMMICH_VERSION=v4
# Connection secret for postgres
DB_PASSWORD=postgres
DB_USERNAME=postgres
DB_DATABASE_NAME=immich
```

- [ ] **Step 3: Create fake CLI helpers**

`tests/helpers/docker` (executable Bash): log `$*` to `$FAKE_DOCKER_LOG` when set; print `Docker version 27.0.0, build fake` for `--version`; print `Docker Compose version v${FAKE_COMPOSE_VERSION:-2.29.7}` for `compose version`; fail `info` when `FAKE_DOCKER_DOWN=1`; for `volume inspect immich_postgres` exit 0 with `[{}]` only when `FAKE_DOCKER_VOLUME_EXISTS=1`; fail `compose up ...` when `FAKE_DOCKER_UP_FAIL=1`; otherwise exit 0.

`tests/helpers/docker.cmd`: same behavior for PowerShell/CI using `%FAKE_DOCKER_LOG%`, `%FAKE_COMPOSE_VERSION%`, `%FAKE_DOCKER_DOWN%`, `%FAKE_DOCKER_VOLUME_EXISTS%`, `%FAKE_DOCKER_UP_FAIL%`.

`tests/helpers/ss` (executable): exits 0 with no output so Linux dry-run tests see port 2283 as free.

- [ ] **Step 4: Verify foundation files**

Run:
```bash
test "$(sed -n 's/^IMMICH_VERSION=//p' config/immich-version.conf)" = "v4.0.1"
git check-ignore -q .env && git check-ignore -q library/x && git check-ignore -q postgres/x
! git check-ignore -q tests/fixtures/docker-compose.valid.yml
test -x tests/helpers/docker && test -x tests/helpers/ss
```
Expected: all commands exit 0.

- [ ] **Step 5: Commit**

```bash
chmod +x tests/helpers/docker tests/helpers/ss
git add .gitignore LICENSE config tests/fixtures tests/helpers
git commit -m "chore: add pinned config, fixtures, and test helpers"
```

---

### Task 2: Linux common library and Bats tests

**Files:**
- Create: `linux/lib/common.sh`
- Create: `tests/linux/helpers.bash`, `tests/linux/common.bats`

**Interfaces:**
- Consumes: `config/immich-version.conf`, fixtures from Task 1.
- Produces (all in `linux/lib/common.sh`; `0` means success):
  - `error MSG`, `warn MSG`, `info MSG`, `die MSG`
  - `load_pinned_version CONFIG_PATH` → stdout `vX.Y.Z`; returns 1 with stderr diagnostic on missing/invalid tag
  - `release_asset_url TAG ASSET` → stdout URL; returns 1 for an asset other than `docker-compose.yml` or `example.env`
  - `generate_password` → stdout 32 chars matching `^[A-Za-z0-9]{32}$`
  - `env_value_quote VALUE` → stdout encoded value; returns 1 for newline/CR
  - `env_get FILE KEY` → stdout decoded value; returns 1 if the active key is absent
  - `env_set_file TEMPLATE DEST KEY VALUE` → writes `DEST` atomically, mode 600, replacing an active or commented assignment for `KEY`, appending if absent, preserving all other lines
  - `normalize_path RAW BASE` → stdout lexical absolute path; returns 1 for empty/whitespace/newline input
  - `path_is_safe_target PATH INSTALL_DIR` → returns 0 only if `PATH` is not `/`, not equal to `INSTALL_DIR`, and not an ancestor of `INSTALL_DIR`
  - `paths_overlap PATH_A PATH_B` → returns 0 when equal or one contains the other
  - `render_compose_override linux|windows` → stdout YAML; `write_override_file linux|windows DEST` writes it with LF
  - `verify_compose_file FILE` → 0 only when the four required services exist and each has `restart:` set to `always`, `unless-stopped`, or `on-failure` (optional `:N`)
  - `verify_env_template FILE` → 0 only when active `UPLOAD_LOCATION`, `DB_DATA_LOCATION`, `DB_PASSWORD`, `DB_USERNAME`, `DB_DATABASE_NAME` exist
  - `download_file URL DEST` → uses `curl -fsSL -o DEST URL` when `curl` exists, else `wget -q -O DEST URL`; returns nonzero on failure
  - `compose_cmd INSTALL_DIR ARGS...` → runs `(cd "$INSTALL_DIR" && docker compose "$@")`
  - `read_prompt LABEL DEFAULT` → stdout answer, empty input returns `DEFAULT`
  - `read_secret_prompt LABEL` → stdout answer without echo on a TTY

- [ ] **Step 1: Write the failing Bats tests**

`tests/linux/helpers.bash` sets `REPO_ROOT` by resolving its own directory to `../..`. `tests/linux/common.bats` sources it and `linux/lib/common.sh` in `setup()`.

Include these tests (and similar edge cases for each function):
```bash
@test "pinned version loads and invalid tags are rejected" {
  [ "$(load_pinned_version "$REPO_ROOT/config/immich-version.conf")" = "v4.0.1" ]
  printf 'IMMICH_VERSION=v4\n' > "$BATS_TEST_TMPDIR/bad.conf"
  run load_pinned_version "$BATS_TEST_TMPDIR/bad.conf"
  [ "$status" -ne 0 ]
}

@test "env values round-trip spaces, apostrophes, and dollar signs" {
  for value in "/home/moe/My Photos" "/home/moe/O'Brien" '/home/moe/$HOME' '/tmp/a#b'; do
    quoted="$(env_value_quote "$value")"
    printf 'UPLOAD_LOCATION=%s\n' "$quoted" > "$BATS_TEST_TMPDIR/env"
    [ "$(env_get "$BATS_TEST_TMPDIR/env" UPLOAD_LOCATION)" = "$value" ]
  done
}

@test "env_set_file updates commented TZ, preserves comments, and avoids duplicates" {
  cp "$REPO_ROOT/tests/fixtures/example.env" "$BATS_TEST_TMPDIR/.env"
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" TZ Europe/Stockholm
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" UPLOAD_LOCATION "/home/moe/My Photos"
  env_set_file "$BATS_TEST_TMPDIR/.env" "$BATS_TEST_TMPDIR/.env" IMMICH_WEB_PORT 2283
  [ "$(grep -c '^TZ=' "$BATS_TEST_TMPDIR/.env")" -eq 1 ]
  [ "$(grep -c '^# TZ=' "$BATS_TEST_TMPDIR/.env")" -eq 0 ]
  grep -q '^# Connection secret for postgres$' "$BATS_TEST_TMPDIR/.env"
  [ "$(env_get "$BATS_TEST_TMPDIR/.env" UPLOAD_LOCATION)" = "/home/moe/My Photos" ]
  [ "$(stat -c '%a' "$BATS_TEST_TMPDIR/.env")" = "600" ]
}

@test "paths normalize and unsafe or overlapping targets are detected" {
  [ "$(normalize_path 'photos' '/srv/immich')" = "/srv/immich/photos" ]
  [ "$(normalize_path '~/pics' '/srv/immich')" = "$HOME/pics" ]
  [ "$(normalize_path '/a/b/../c/./d' '/x')" = "/a/c/d" ]
  ! path_is_safe_target / /srv/immich
  ! path_is_safe_target /srv /srv/immich
  ! path_is_safe_target /srv/immich /srv/immich
  path_is_safe_target /srv/immich/library /srv/immich
  paths_overlap /srv/immich/library /srv/immich/library/sub
  ! paths_overlap /srv/immich/library /srv/immich/library2
}

@test "compose validation catches missing and disabled restart policies" {
  verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.valid.yml"
  ! verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.missing-restart.yml"
  ! verify_compose_file "$REPO_ROOT/tests/fixtures/docker-compose.no-restart.yml"
}

@test "override keeps the official file and replaces only local mappings" {
  run render_compose_override linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"ports: !override"* ]]
  [[ "$output" == *'127.0.0.1:${IMMICH_WEB_PORT}:2283'* ]]
  [[ "$output" != *"immich_postgres"* ]]
  run render_compose_override windows
  [[ "$output" == *"volumes: !override"* ]]
  [[ "$output" == *'${DB_DATA_LOCATION}:/var/lib/postgresql/data'* ]]
  [[ "$output" == *"name: immich_postgres"* ]]
}
```
Add tests for: asset URL exactness, password pattern and two calls differing, `env_value_quote` rejecting a newline, `env_get` missing key, `normalize_path` rejecting empty, `download_file` with a fake `curl` that writes the `-o` argument, and `verify_env_template` on the fixture.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bats tests/linux/common.bats`
Expected: FAIL because `linux/lib/common.sh` does not exist.

- [ ] **Step 3: Implement `linux/lib/common.sh`**

Implement the functions with the exact signatures above. Key rules:
- `env_value_quote`: unquoted for `^[A-Za-z0-9_./:@%+=,~-]+$`; single-quoted when the value has no `'`; otherwise double-quoted with `\` → `\\`, `"` → `\"`, `$` → `\$`. Reject CR/LF.
- `env_get`: read only active `KEY=` lines, strip CR, decode the same quoting rules, ignore inline comments only for unquoted values.
- `env_set_file`: use `awk` with `ENVIRON` for key/value, replace the first line matching `^[[:space:]]*#?[[:space:]]*KEY=`, drop later matches, append if none; write with `mktemp` in the destination directory, `chmod 600`, then `mv`.
- `render_compose_override` writes exactly:
```yaml
# Generated by immich-easy-install. Local changes will be overwritten.
services:
  immich-server:
    ports: !override
      - "127.0.0.1:${IMMICH_WEB_PORT}:2283"
```
and for `windows` adds:
```yaml
  database:
    volumes: !override
      - "${DB_DATA_LOCATION}:/var/lib/postgresql/data"
volumes:
  immich_postgres:
    name: immich_postgres
```
- `verify_compose_file`: line-based `awk` parser (no YAML dependency) matching services at two-space indent and their four-space `restart:` line; strip optional quotes/comments.
- `load_pinned_version`: accept only one `IMMICH_VERSION=v[0-9]+.[0-9]+.[0-9]+` line; reject missing, globbed major tags like `v4`, and empty values.

- [ ] **Step 4: Run tests and ShellCheck**

Run:
```bash
bats tests/linux/common.bats
shellcheck linux/lib/common.sh
```
Expected: all tests pass and ShellCheck exits 0 with no findings.

- [ ] **Step 5: Commit**

```bash
git add linux/lib/common.sh tests/linux/helpers.bash tests/linux/common.bats
git commit -m "feat(linux): add shared config, env, path, and compose helpers"
```

---

### Task 3: Linux preflight checks and installer

**Files:**
- Create: `linux/lib/preflight.sh`, `linux/install.sh`
- Create: `tests/linux/preflight.bats`, `tests/linux/install.bats`
- Modify: `tests/linux/helpers.bash` (add fake-docker/fake-downloader setup helpers)

**Interfaces:**
- Consumes: Task 2 functions, fixtures, and the fake CLI helpers; `tests/linux/helpers.bash` adds `setup_fake_docker`, `setup_fake_ss`, `setup_fake_curl`, `setup_fake_busy_ss`, `setup_fake_docker_and_ss`, `setup_fake_docker_ss_and_curl`, and `create_existing_install PASSWORD` for integration tests.
- Produces in `linux/lib/preflight.sh`:
  - `version_ge ACTUAL REQUIRED` → 0 when numeric `X.Y.Z` `ACTUAL >= REQUIRED`
  - `get_compose_version` → stdout `X.Y.Z` from `docker compose version`; 1 if unparseable
  - `require_docker` → 0 only if Docker CLI exists, `docker info` succeeds, and Compose ≥ 2.24.4; prints `error` diagnostics
  - `ram_total_kb`, `check_memory` → MemTotal and ≥ 6,291,456 kB check
  - `normalize_port VALUE` → stdout integer without leading zeros; 1 if not 1–65535
  - `port_in_use PORT` → 0 if listening (use `ss -H -ltn "sport = :PORT"` when `ss` exists and succeeds, otherwise bash `/dev/tcp/127.0.0.1/PORT` with `timeout 1` when available)
  - `validate_port_value VALUE ALLOW_BUSY` → stdout canonical port; 1 with error when invalid or busy and `ALLOW_BUSY=0`
  - `detect_timezone` (checks `$TZ`, `/etc/timezone`, `timedatectl`, `/etc/localtime`, then `Etc/UTC`), `is_valid_timezone VALUE`
  - `filesystem_type_for_path PATH` (nearest existing ancestor; `findmnt` or `/proc/mounts`), `is_network_fs_type FSTYPE`
  - `validate_target_path PATH INSTALL_DIR LABEL FORBID_NETWORK` → 1 with error if unsafe, existing non-directory/symlink, nearest existing ancestor not a writable directory, or (when `FORBID_NETWORK=1`) network filesystem
  - `list_disks`, `disk_free_kb_for_path PATH`, `disk_is_low AVAILABLE_KB`, `warn_if_low_disk PATH LABEL`
- `linux/install.sh` entry behavior: parse Linux flags; compute install root; run `require_docker` and `check_memory`; list disks; collect settings; dry-run or apply exactly as the design specifies.

- [ ] **Step 1: Write failing preflight and installer tests**

`tests/linux/preflight.bats` sources both libraries and includes:
```bash
@test "compose versions below 2.24.4 are rejected" {
  version_ge 2.24.4 2.24.4
  ! version_ge 2.24.3 2.24.4
  ! version_ge 1.29.2 2.24.4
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

@test "real listening socket is detected" {
  python3 - "$BATS_TEST_TMPDIR/port" <<'PY' &
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
time.sleep(15)
PY
  pid=$!
  for _ in $(seq 1 50); do [ -s "$BATS_TEST_TMPDIR/port" ] && break; sleep 0.1; done
  port="$(cat "$BATS_TEST_TMPDIR/port")"
  run port_in_use "$port"
  kill "$pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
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
```
Add tests for: `check_memory` with overridden `ram_total_kb`; `validate_target_path` rejecting an existing file, a non-writable parent, `/`, and install-root/ancestor; `is_network_fs_type` accepting `ext4` and refusing `nfs4`, `cifs`, `smb3`, `fuse.sshfs`, `9p`; `detect_timezone` with `TZ=Europe/Stockholm`; `disk_is_low` at 20 GiB minus/at threshold; `require_docker` failure with a fake `docker` returning old compose version and with daemon down.

`tests/linux/install.bats` runs the real scripts with `HOME=$BATS_TEST_TMPDIR/home`, a temp `PATH` containing `tests/helpers/docker`, fake `ss`, and (when needed) a fake `curl` that copies fixtures based on URL and logs URLs. It includes:
```bash
@test "dry-run prints the plan and makes no changes" {
  if port_in_use 2283; then skip "port 2283 is in use on this host"; fi
  setup_fake_docker_and_ss
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Dry run"* ]]
  [ ! -e "$HOME/immich" ]
  ! grep -Eq 'compose (config|pull|up)' "$FAKE_DOCKER_LOG"
  [[ "$output" != *"DB_PASSWORD="* ]]
}

@test "fresh non-interactive install writes protected config and starts containers" {
  if port_in_use 2283; then skip "port 2283 is in use on this host"; fi
  setup_fake_docker_ss_and_curl
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  run "$REPO_ROOT/linux/install.sh" --non-interactive
  [ "$status" -eq 0 ]
  [ -f "$HOME/immich/.env" ]
  [ "$(stat -c '%a' "$HOME/immich/.env")" = "600" ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_VERSION)" = "v4.0.1" ]
  [[ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" =~ ^[A-Za-z0-9]{32}$ ]]
  grep -q '/v4.0.1/docker-compose.yml' "$FAKE_CURL_LOG"
  grep -q '/v4.0.1/example.env' "$FAKE_CURL_LOG"
  [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
  grep -q '^compose pull$' "$FAKE_DOCKER_LOG"
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"
}

@test "reconfigure keeps DB_PASSWORD and accepts the current port even when busy" {
  create_existing_install "KeepThisPassword123"
  export HOME="$BATS_TEST_TMPDIR/home"
  setup_fake_docker
  setup_fake_busy_ss 2283
  run "$REPO_ROOT/linux/install.sh" --reconfigure --non-interactive
  [ "$status" -eq 0 ]
  [ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" = "KeepThisPassword123" ]
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"
}

@test "fresh install refuses existing database data without .env" {
  mkdir -p "$HOME/immich/postgres"; echo data > "$HOME/immich/postgres/PG_VERSION"
  run "$REPO_ROOT/linux/install.sh" --dry-run --non-interactive
  [ "$status" -ne 0 ]
  [[ "$output" == *"existing"* ]]
}
```
Fake-downloader helpers must copy `tests/fixtures/docker-compose.valid.yml` for a URL ending `/docker-compose.yml` and `example.env` for `/example.env`; `FAKE_CURL_LOG` records each URL. `create_existing_install` writes a complete `.env` (with `UPLOAD_LOCATION`, `DB_DATA_LOCATION`, `TZ`, `IMMICH_VERSION`, `IMMICH_WEB_PORT=2283`, `DB_PASSWORD`, `DB_USERNAME=postgres`, `DB_DATABASE_NAME=immich`), copies the valid compose fixture, and creates `library/` and `postgres/`. `setup_fake_busy_ss PORT` installs a fake `ss` that prints a LISTEN line only when the requested filter contains `:PORT`, so a fresh install still reports the port busy while reconfigure's current-port exception succeeds.

Also test: `.env` already present without `--reconfigure` fails; missing/old Docker fails before any writes; `--reconfigure` without `.env` fails; dry-run with an overridden `IMMICH_INSTALL_DIR` does not create it.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bats tests/linux/preflight.bats tests/linux/install.bats`
Expected: FAIL because `linux/lib/preflight.sh` and `linux/install.sh` do not exist.

- [ ] **Step 3: Implement `linux/lib/preflight.sh`**

Implement the functions with the exact signatures above:
- `version_ge` splits on `.` and compares numerically, tolerating a leading `v`.
- `require_docker` distinguishes missing CLI, unreachable daemon (`docker info`), missing `docker compose`, unparseable version, and too-old Compose.
- `validate_target_path` walks up from a non-existent path to the nearest existing ancestor for writability and filesystem checks; treats an existing symlink or regular file as invalid.
- `is_network_fs_type` refuses `nfs`, `nfs4`, `cifs`, `smb3`, `smbfs`, `davfs`, `fuse.sshfs`, `fuse.rclone`, `fuse.davfs`, `fuse.s3fs`, `ceph`, `glusterfs`, `fuse.glusterfs`, and `9p`.
- `list_disks` uses `df -PTk`, skips pseudo filesystem types (`tmpfs`, `devtmpfs`, `squashfs`, `proc`, `sysfs`, `devpts`, `mqueue`, `cgroup`, `cgroup2`, `securityfs`, `debugfs`, `tracefs`, `pstore`, `bpf`, `autofs`, `fusectl`, `configfs`), and prints filesystem, type, mount point, total, and available columns.
- `disk_is_low` returns 0 when available KiB is below `20971520`; `warn_if_low_disk` prints a warning but returns 0.
- Use no `set -e` inside the library; callers run scripts with `set -Eeuo pipefail`.

- [ ] **Step 4: Implement `linux/install.sh`**

Entry flow:
1. `set -Eeuo pipefail`; resolve `REPO_ROOT`; source both libraries; parse flags with `--help`; unknown flags exit 2.
2. Load `VERSION` and normalize `INSTALL_DIR` from `IMMICH_INSTALL_DIR` or `$HOME/immich`.
3. If fresh and `$INSTALL_DIR/.env` exists → `die` (use `--reconfigure` or `update.sh`). If reconfigure and `.env` is missing → `die`. If reconfigure and `DB_PASSWORD` is missing/empty → `die` without generating one. If fresh, `.env` missing, and `$INSTALL_DIR/postgres` exists and is non-empty (or install dir has a non-empty database directory) → `die "Existing database data found without .env..."`.
4. Run `require_docker`, `check_memory`, and `list_disks` before prompts. On failure exit 1.
5. Collect settings. In non-interactive mode use defaults and fail if invalid; never re-prompt. In interactive mode re-prompt on invalid port/path/timezone and print warnings.
   - Web port: default `2283` fresh, current `IMMICH_WEB_PORT` reconfigure. Reconfigure skips the busy check only when the normalized value equals the current port.
   - Library path: default fresh `$INSTALL_DIR/library`, reconfigure existing `UPLOAD_LOCATION`. Normalize, validate target, then set.
   - Database path: default fresh `$INSTALL_DIR/postgres`, reconfigure existing `DB_DATA_LOCATION`. Normalize, validate with network-filesystem refusal, and reject overlap with the library path.
   - Timezone: default `detect_timezone` fresh, existing `TZ` reconfigure; validate.
   - Password: fresh generates 32 chars, prompts with empty input accepting the generated value, accepts a custom value only if it matches `^[A-Za-z0-9]+$`; reconfigure keeps the existing value without prompting.
   - Warn if the library path or database path has low disk space. Warn when reconfigure changes a path that existing data is not moved.
6. Dry-run prints install dir, version, web URL bound to `127.0.0.1`, library path, database path, timezone, asset URLs, and the actions that would run. Never print the password. Exit 0 before `mkdir`, downloads, or file writes.
7. Stage in a temp directory: `download_file` both assets for `VERSION`; `verify_compose_file` and `verify_env_template`; create the env copy from the downloaded `example.env` using `env_set_file` for `IMMICH_VERSION`, `IMMICH_WEB_PORT`, `UPLOAD_LOCATION`, `DB_DATA_LOCATION`, `TZ`, and (fresh only) `DB_PASSWORD`; render override. Any failure removes the temp directory and leaves the install dir unchanged.
8. Create install dir, library dir, database dir; move `docker-compose.yml`, `.env` (chmod 600), and `docker-compose.override.yml` into place.
9. Reconfigure just validates the existing `docker-compose.yml` restart policies; fresh install has already validated the download. Then `compose_cmd "$INSTALL_DIR" config --quiet`, `compose_cmd "$INSTALL_DIR" pull` (fresh only), and `compose_cmd "$INSTALL_DIR" up -d --remove-orphans`. On failure, print the failing command and a logs hint; exit 1.
10. Print success URL and the first-admin-account instruction. Trap cleanup of the staging directory.

`--dry-run --reconfigure` prints the plan and does not write even if paths would change.

- [ ] **Step 5: Run tests and lint**

Run:
```bash
bats tests/linux/preflight.bats tests/linux/install.bats tests/linux/common.bats
shellcheck linux/lib/common.sh linux/lib/preflight.sh linux/install.sh
```
Expected: all tests pass; ShellCheck exits 0.

- [ ] **Step 6: Commit**

```bash
git add linux/lib/preflight.sh linux/install.sh tests/linux/helpers.bash tests/linux/preflight.bats tests/linux/install.bats
git commit -m "feat(linux): add preflight checks and interactive installer"
```

---

### Task 4: Linux update and uninstall scripts

**Files:**
- Create: `linux/update.sh`, `linux/uninstall.sh`
- Create: `tests/linux/scripts.bats`

**Interfaces:**
- Consumes: Tasks 2–3 functions.
- Produces:
  - `linux/update.sh` flags `--dry-run`, `--help`. Requires an existing `.env` and `docker-compose.yml`.
  - `linux/uninstall.sh` flags `--non-interactive`, `--dry-run`, `--help`.
  - `linux/lib/common.sh` additions: `safe_remove_path PATH INSTALL_DIR` returns 1 before removing anything unless `PATH` is non-empty, absolute, and passes `path_is_safe_target`; a missing path is a successful no-op; on success it removes the directory/file with `rm -rf --`.

- [ ] **Step 1: Write failing script tests**

`tests/linux/scripts.bats` sources common helpers and uses fake docker/curl. Include:
```bash
@test "update refreshes compose and version while preserving DB_PASSWORD and paths" {
  create_existing_install "KeepThisPassword123"
  export HOME="$BATS_TEST_TMPDIR/home"
  setup_fake_docker_ss_and_curl
  run "$REPO_ROOT/linux/update.sh"
  [ "$status" -eq 0 ]
  [ "$(env_get "$HOME/immich/.env" DB_PASSWORD)" = "KeepThisPassword123" ]
  [ "$(env_get "$HOME/immich/.env" UPLOAD_LOCATION)" = "$HOME/immich/library" ]
  [ "$(env_get "$HOME/immich/.env" IMMICH_VERSION)" = "v4.0.1" ]
  grep -q '^compose pull$' "$FAKE_DOCKER_LOG"
  grep -q '^compose up -d --remove-orphans$' "$FAKE_DOCKER_LOG"
}

@test "update leaves existing files alone when the downloaded compose is invalid" {
  create_existing_install "KeepThisPassword123"
  printf 'old compose\n' > "$HOME/immich/docker-compose.yml"
  cp "$HOME/immich/.env" "$BATS_TEST_TMPDIR/env.before"
  setup_fake_docker_and_ss
  setup_fake_curl_with_compose "$REPO_ROOT/tests/fixtures/docker-compose.missing-restart.yml"
  run "$REPO_ROOT/linux/update.sh"
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/immich/docker-compose.yml")" = "old compose" ]
  cmp -s "$HOME/immich/.env" "$BATS_TEST_TMPDIR/env.before"
}

@test "non-interactive uninstall stops containers without deleting data" {
  create_existing_install "KeepThisPassword123"
  export HOME="$BATS_TEST_TMPDIR/home"
  setup_fake_docker
  run "$REPO_ROOT/linux/uninstall.sh" --non-interactive
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans$' "$FAKE_DOCKER_LOG"
  ! grep -q -- '-v' "$FAKE_DOCKER_LOG"
  [ -f "$HOME/immich/.env" ] && [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}

@test "typing DELETE removes containers and data" {
  create_existing_install "KeepThisPassword123"
  export HOME="$BATS_TEST_TMPDIR/home"
  setup_fake_docker
  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -q '^compose down --remove-orphans -v$' "$FAKE_DOCKER_LOG"
  [ ! -e "$HOME/immich/library" ] && [ ! -e "$HOME/immich/postgres" ] && [ ! -e "$HOME/immich/.env" ]
}

@test "unsafe paths in .env abort confirmed deletion before removing anything" {
  create_existing_install "KeepThisPassword123"
  sed -i 's|^UPLOAD_LOCATION=.*|UPLOAD_LOCATION=/|' "$HOME/immich/.env"
  export HOME="$BATS_TEST_TMPDIR/home"
  setup_fake_docker
  run bash -c 'printf "DELETE\n" | "$1/linux/uninstall.sh"' _ "$REPO_ROOT"
  [ "$status" -ne 0 ]
  ! grep -q '^compose down' "$FAKE_DOCKER_LOG"
  [ -d "$HOME/immich/library" ] && [ -d "$HOME/immich/postgres" ]
}
```
Add tests for: update `--dry-run` writes nothing; uninstall Enter/EOF keeps data (no `-v`); dry-run makes no docker call and no deletion; Compose down failure exits nonzero and leaves data even when DELETE is typed; uninstall with missing `.env` fails.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bats tests/linux/scripts.bats`
Expected: FAIL because `linux/update.sh` and `linux/uninstall.sh` do not exist.

- [ ] **Step 3: Implement `linux/update.sh`**

Flow: parse `--dry-run`/`--help`; load version and existing install; require `.env` and compose; read old `IMMICH_VERSION`; dry-run prints asset URLs, version change, override refresh, `pull`, and `up -d --remove-orphans` without writing. Real run: download both assets to a temp dir; validate compose and env template; render override from the existing `.env`; copy existing `.env` to temp and run `env_set_file` only for `IMMICH_VERSION`; then move compose, override, and env into place atomically (chmod 600 for env); `compose_cmd` `config --quiet`, `pull`, `up -d --remove-orphans`; print success. Never call `env_set_file` for `DB_PASSWORD`.

- [ ] **Step 4: Implement `linux/uninstall.sh`**

Flow: parse flags; resolve install root; require the install dir and `.env`/compose; dry-run prints what would be stopped/kept/deleted and exits 0. Real run: determine `delete_confirmed=0`; unless non-interactive, read one answer with `read_prompt` and set it only when the answer is exactly `DELETE`.

When confirmed, first read `UPLOAD_LOCATION` and `DB_DATA_LOCATION` from `.env` and validate both (non-empty, absolute, `path_is_safe_target`, not root; database also passes `validate_target_path` with network refusal). If any validation fails, exit 1 without calling Docker and without removing anything. Only after validation passes, run `compose_cmd "$INSTALL_DIR" down --remove-orphans -v`. If that fails, exit 1 before any filesystem removal. Then call `safe_remove_path` for both data paths, remove `.env`, compose files, and `cache/`, and `rmdir "$INSTALL_DIR"` only if empty.

When not confirmed (including non-interactive), run `compose_cmd "$INSTALL_DIR" down --remove-orphans` without `-v` and print the kept paths. Add the `safe_remove_path` function to `linux/lib/common.sh` with its own Bats tests in `common.bats`.

- [ ] **Step 5: Run tests and lint**

Run:
```bash
bats tests/linux
shellcheck linux/install.sh linux/update.sh linux/uninstall.sh linux/lib/common.sh linux/lib/preflight.sh
```
Expected: all tests pass; ShellCheck exits 0.

- [ ] **Step 6: Commit**

```bash
git add linux/update.sh linux/uninstall.sh linux/lib/common.sh tests/linux/common.bats tests/linux/scripts.bats
git commit -m "feat(linux): add update and safe uninstall flows"
```

---

### Task 5: Windows shared library, timezone map, and Pester unit tests

**Files:**
- Create: `windows/lib/TimeZones.ps1`, `windows/lib/Common.ps1`
- Create: `tests/windows/TestHelpers.ps1`, `tests/windows/Common.Tests.ps1`
- Create: `PSScriptAnalyzerSettings.psd1`

**Interfaces:**
- Consumes: Task 1 fixtures/config.
- Produces in `TimeZones.ps1`: `Convert-WindowsTimeZoneToIana([string]$WindowsId) -> [string]` using a committed CLDR `windowsZones.xml` territory-001 map; IANA-looking IDs pass through; unknown IDs return `Etc/UTC`.
- Produces in `Common.ps1`:
  - `Write-Info([string]$Message)` (host UI; excluded analyzer rule)
  - `Get-PinnedVersion([string]$ConfigPath) -> [string]`
  - `Get-ReleaseAssetUrl([string]$Tag, [string]$AssetName) -> [string]`
  - `New-RandomPassword([int]$Length = 32) -> [string]` (crypto RNG, rejection sampling for 62-character alphabet)
  - `ConvertTo-EnvValue([string]$Value) -> [string]`, `ConvertFrom-EnvValue([string]$Raw) -> [string]`
  - `Get-EnvValue([string]$Path, [string]$Key) -> [string]` (returns `$null` if absent)
  - `Set-EnvFileValues([string]$TemplatePath, [string]$DestinationPath, [System.Collections.IDictionary]$Values) -> [void]`
  - `Write-TextFile([string]$Path, [string]$Content) -> [void]` (UTF-8 no BOM, unchanged content)
  - `Resolve-NormalizedPath([string]$Path, [string]$BasePath) -> [string]` (Windows absolute path; rejects empty/control/invalid characters)
  - `Test-PathIsSafeTarget([string]$Path, [string]$InstallDir) -> [bool]` (false for root, install root, or ancestor)
  - `Assert-SafeDirectoryTarget([string]$Path, [string]$InstallDir, [string]$Label) -> [void]`
  - `Test-PathsOverlap([string]$PathA, [string]$PathB) -> [bool]`
  - `Resolve-DatabaseLocation([string]$Value) -> [pscustomobject]@{ Kind = 'Volume' | 'Wsl'; Value = [string] }`
  - `ConvertTo-ComposePath([string]$Path) -> [string]` (forward slashes for non-WSL paths)
  - `New-ComposeOverrideContent() -> [string]` (Windows override: port + named/DB volume + explicit volume name)
  - `Test-ComposeRestartPolicies([string]$Path) -> [bool]`
  - `Test-EnvTemplate([string]$Path) -> [bool]`
  - `Invoke-FileDownload([string]$Url, [string]$DestinationPath) -> [void]`

- [ ] **Step 1: Create analyzer settings and failing Pester tests**

`PSScriptAnalyzerSettings.psd1`:
```powershell
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSUseShouldProcessForStateChangingFunctions' # plain installer helpers, not cmdlets
        'PSAvoidUsingWriteHost'                       # interactive console UI
    )
}
```

`tests/windows/TestHelpers.ps1` defines `$script:RepoRoot`, imports Pester if needed, and provides helpers to copy fake docker files into a temp `bin` folder, prepend it to `PATH`, and restore `PATH`/environment variables in `AfterEach`.

`tests/windows/Common.Tests.ps1` uses Pester 5 (`BeforeAll`, `Describe`, `It`, `Should`). Include these assertions:
```powershell
It 'loads the pinned tag and rejects non-exact tags' {
    Get-PinnedVersion "$RepoRoot/config/immich-version.conf" | Should -Be 'v4.0.1'
    $bad = Join-Path $TestDrive 'bad.conf'
    Set-Content -LiteralPath $bad -Value 'IMMICH_VERSION=v4'
    { Get-PinnedVersion $bad } | Should -Throw
}

It 'round-trips env values with spaces, apostrophes, and dollar signs' {
    foreach ($value in @("$TestDrive\My Photos", "$TestDrive\O'Brien", '$HOME\photos', 'C:/Users/Moe/My Photos')) {
        $quoted = ConvertTo-EnvValue $value
        $path = Join-Path $TestDrive 'env'
        Set-Content -LiteralPath $path -Value "UPLOAD_LOCATION=$quoted" -Encoding ASCII
        Get-EnvValue $path 'UPLOAD_LOCATION' | Should -Be $value
    }
}

It 'updates commented TZ, preserves comments, and writes LF without BOM' {
    $envPath = Join-Path $TestDrive '.env'
    Copy-Item "$RepoRoot/tests/fixtures/example.env" $envPath
    Set-EnvFileValues $envPath $envPath ([ordered]@{ TZ = 'Europe/Stockholm'; UPLOAD_LOCATION = "$TestDrive\My Photos"; IMMICH_WEB_PORT = '2283' })
    $text = [System.IO.File]::ReadAllText($envPath)
    $text | Should -Match '(?m)^TZ=Europe/Stockholm$'
    $text | Should -Not -Match '(?m)^# TZ='
    $text | Should -Match '(?m)^# Connection secret for postgres$'
    $text | Should -Not -Match "`r"
    $bytes = [System.IO.File]::ReadAllBytes($envPath)
    ($bytes.Length -lt 3 -or -not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) | Should -BeTrue
}

It 'accepts only the named volume or WSL UNC database locations' {
    (Resolve-DatabaseLocation 'immich_postgres').Kind | Should -Be 'Volume'
    (Resolve-DatabaseLocation '\\wsl$\Ubuntu\home\moe\immich\postgres').Kind | Should -Be 'Wsl'
    (Resolve-DatabaseLocation '\\wsl.localhost\Ubuntu\home\moe\immich\postgres').Kind | Should -Be 'Wsl'
    { Resolve-DatabaseLocation 'C:\immich\postgres' } | Should -Throw
    { Resolve-DatabaseLocation '\\server\share\postgres' } | Should -Throw
    { Resolve-DatabaseLocation '\\wsl$\Ubuntu' } | Should -Throw
}

It 'rejects unsafe, file, and overlapping data paths' {
    Test-PathIsSafeTarget 'C:\' 'C:\Users\Moe\immich' | Should -BeFalse
    Test-PathIsSafeTarget 'C:\Users\Moe' 'C:\Users\Moe\immich' | Should -BeFalse
    Test-PathIsSafeTarget 'C:\Users\Moe\immich\library' 'C:\Users\Moe\immich' | Should -BeTrue
    { Assert-SafeDirectoryTarget (Join-Path $TestDrive 'file') $TestDrive 'Library path' } | Should -Throw
    Test-PathsOverlap 'C:\immich\library' 'C:\immich\library\sub' | Should -BeTrue
}

It 'validates restart policies and renders the Windows-only override' {
    Test-ComposeRestartPolicies "$RepoRoot/tests/fixtures/docker-compose.valid.yml" | Should -BeTrue
    Test-ComposeRestartPolicies "$RepoRoot/tests/fixtures/docker-compose.missing-restart.yml" | Should -BeFalse
    Test-ComposeRestartPolicies "$RepoRoot/tests/fixtures/docker-compose.no-restart.yml" | Should -BeFalse
    $yaml = New-ComposeOverrideContent
    $yaml | Should -Match 'ports: !override'
    $yaml | Should -Match '\$\{IMMICH_WEB_PORT\}'
    $yaml | Should -Match 'volumes: !override'
    $yaml | Should -Match 'name: immich_postgres'
}
```
Add tests for: URL exactness, password pattern/uniqueness, newline rejection, missing env key, template validation, `Write-TextFile` no BOM, Windows path normalization with `..`, `Test-PathIsSafeTarget` case-insensitivity, file target validation, `Convert-WindowsTimeZoneToIana` for `W. Europe Standard Time` → `Europe/Berlin`, `Central Standard Time` → `America/Chicago`, `Tokyo Standard Time` → `Asia/Tokyo`, `UTC` → `Etc/UTC`, unknown → `Etc/UTC`; `Test-PathIsSafeTarget` and Windows-path tests may be skipped on non-Windows local PowerShell by checking OS, but must run on the Windows CI runner.

- [ ] **Step 2: Run tests and confirm they fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester -Path ./tests/windows/Common.Tests.ps1 -Output Detailed"`
Expected: FAIL because the library files do not exist.

- [ ] **Step 3: Generate `windows/lib/TimeZones.ps1` from CLDR**

Fetch Unicode CLDR `common/supplemental/windowsZones.xml`, select the `territory="001"` mapping for each Windows zone, and commit a static `$script:WindowsToIana` hashtable plus `Convert-WindowsTimeZoneToIana`. Do not fetch at runtime. Keep the source URL and retrieval date in a comment.

- [ ] **Step 4: Implement `windows/lib/Common.ps1`**

Match the Bash semantics: unquoted safe regex `^[A-Za-z0-9_./:@%+=,~-]+$`, single quotes when no `'`, else double quotes with `\\`, `\"`, `\$`; reject CR/LF. `Get-EnvValue` reads the first active key, decodes quoting. `Set-EnvFileValues` replaces active/commented key assignments, drops duplicates, appends missing keys in dictionary order, and writes UTF-8 no BOM with LF. `Resolve-DatabaseLocation` normalizes WSL UNC paths to backslashes and returns `Kind='Volume'` only for exact `immich_postgres`. `New-ComposeOverrideContent` returns the Windows override shown in the design. Use `[System.IO.File]::ReadAllLines`, `[System.IO.File]::WriteAllText`, and `New-Object System.Text.UTF8Encoding($false)`.

- [ ] **Step 5: Run Pester and PSScriptAnalyzer**

Run:
```powershell
Invoke-ScriptAnalyzer -Path ./windows -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
Invoke-Pester -Path ./tests/windows/Common.Tests.ps1 -Output Detailed
```
Expected: zero analyzer findings; all Common tests pass.

- [ ] **Step 6: Commit**

```bash
git add windows/lib/TimeZones.ps1 windows/lib/Common.ps1 tests/windows/TestHelpers.ps1 tests/windows/Common.Tests.ps1 PSScriptAnalyzerSettings.psd1
git commit -m "feat(windows): add shared config, env, path, and timezone helpers"
```

---

### Task 6: Windows preflight checks and installer

**Files:**
- Create: `windows/lib/Preflight.ps1`, `windows/install.ps1`
- Create: `tests/windows/Preflight.Tests.ps1`, `tests/windows/Install.Tests.ps1`

**Interfaces:**
- Consumes: Task 5 functions and fixtures.
- Produces in `Preflight.ps1`:
  - `Test-MemorySufficient([uint64]$Bytes) -> [bool]` (≥ 6 GiB)
  - `Get-TotalMemoryBytes() -> [uint64]` (CIM `Win32_ComputerSystem.TotalPhysicalMemory`)
  - `Test-DockerPrerequisites() -> [void]` (CLI, daemon, Compose ≥ 2.24.4; throws with a clear message)
  - `Get-ComposeVersion() -> [version]`
  - `Test-PortInUse([int]$Port) -> [bool]` (`IPGlobalProperties.GetActiveTcpListeners()`)
  - `ConvertTo-PortNumber([string]$Value) -> [int]`
  - `Resolve-PortChoice([string]$Value, [int]$CurrentPort = 0, [switch]$Reconfigure) -> [int]` (throws for invalid, or busy when not keeping the current reconfigure port)
  - `Get-DetectedTimeZone() -> [string]`, `Test-ValidTimeZoneId([string]$Value) -> [bool]`
  - `Get-DiskSpaceInfo() -> [object[]]`, `Get-FreeBytesForPath([string]$Path) -> [uint64]`, `Test-LowDiskFreeBytes([uint64]$Bytes) -> [bool]`, `Write-Disks()`, `Write-LowDiskWarning([string]$Path, [string]$Label)`
  - `Read-PromptValue([string]$Label, [string]$Default) -> [string]`
- `windows/install.ps1` entry behavior mirrors `linux/install.sh`.

- [ ] **Step 1: Write failing tests**

`tests/windows/Preflight.Tests.ps1` covers:
```powershell
It 'accepts a free port and rejects a listening port' {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try {
        $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
        Test-PortInUse $port | Should -BeTrue
        { Resolve-PortChoice "$port" } | Should -Throw
        Resolve-PortChoice "$port" -CurrentPort $port -Reconfigure | Should -Be $port
    } finally { $listener.Stop() }
    $free = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $free.Start(); $freePort = ([System.Net.IPEndPoint]$free.LocalEndpoint).Port; $free.Stop()
    Resolve-PortChoice "$freePort" | Should -Be $freePort
}

It 'rejects invalid port values' {
    { ConvertTo-PortNumber '0' } | Should -Throw
    { ConvertTo-PortNumber '65536' } | Should -Throw
    { ConvertTo-PortNumber 'abc' } | Should -Throw
}

It 'rejects Compose older than 2.24.4 and a stopped daemon' {
    $env:FAKE_COMPOSE_VERSION = '2.24.3'; $env:PATH = "$fakeBin;$originalPath"
    { Test-DockerPrerequisites } | Should -Throw
    $env:FAKE_COMPOSE_VERSION = '2.29.7'; $env:FAKE_DOCKER_DOWN = '1'
    { Test-DockerPrerequisites } | Should -Throw
    $env:FAKE_DOCKER_DOWN = '0'
    Test-DockerPrerequisites
}

It 'flags low disk space at 20 GiB' {
    Test-LowDiskFreeBytes (20GB - 1) | Should -BeTrue
    Test-LowDiskFreeBytes 20GB | Should -BeFalse
}
```
Add tests for memory threshold (6 GiB - 1 false, 6 GiB true), timezone regex and `Get-DetectedTimeZone` returning a non-empty IANA-looking string, and `Read-PromptValue` default behavior (optional/mock).

`tests/windows/Install.Tests.ps1` runs scripts as child processes via `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ...` (use `pwsh` only when `powershell.exe` is unavailable) with temp `PATH`, `HOME`/`USERPROFILE`, `IMMICH_INSTALL_DIR`, and `FAKE_DOCKER_LOG`. Include:
```powershell
It 'dry-run prints a plan and writes nothing' {
    $install = Join-Path $TestDrive 'home\immich'
    $env:IMMICH_INSTALL_DIR = $install
    $env:FAKE_DOCKER_LOG = Join-Path $TestDrive 'docker.log'
    $output = & $script:PowerShellExe -NoProfile -ExecutionPolicy Bypass -File "$RepoRoot/windows/install.ps1" -DryRun -NonInteractive 2>&1
    $LASTEXITCODE | Should -Be 0
    ($output | Out-String) | Should -Match 'Dry run'
    Test-Path -LiteralPath $install | Should -BeFalse
    $log = Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw
    $log | Should -Not -Match '(?m)^compose (config|pull|up)'
}

It 'refuses an existing .env without -Reconfigure' {
    # create $install\.env; run -DryRun -NonInteractive; expect non-zero and message
}

It 'reconfigure keeps DB_PASSWORD and starts containers without downloading' {
    # create existing install with DB_PASSWORD KeepThisPassword123, fixture compose, library, postgres
    $env:IMMICH_INSTALL_DIR = $install
    # replace fake docker with one that reports port 2283 busy via a real Python listener? Use a fake "ss" equivalent hook:
    # Windows script port check uses Resolve-PortChoice with current port, so 2283 need not be free when kept.
    & $PowerShellExe ... -Reconfigure -NonInteractive
    $LASTEXITCODE | Should -Be 0
    Get-EnvValue "$install\.env" 'DB_PASSWORD' | Should -Be 'KeepThisPassword123'
    Get-Content $env:FAKE_DOCKER_LOG -Raw | Should -Match '(?m)^compose up -d --remove-orphans$'
}

It 'fresh install refuses existing database data without .env' {
    # create $install\postgres with a file or set FAKE_DOCKER_VOLUME_EXISTS=1
    # run -DryRun -NonInteractive; expect non-zero and message
}
```
On Windows, fake docker.cmd logs arguments line-by-line; tests assert the commands. For a fresh non-dry-run start test, use local HTTP? No: unit tests cover downloads via `Invoke-FileDownload` with a mock; the CI dry-run covers the entry script. Do not add a network dependency to Pester.

- [ ] **Step 2: Run tests and confirm they fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester -Path ./tests/windows/Preflight.Tests.ps1,./tests/windows/Install.Tests.ps1 -Output Detailed"`
Expected: FAIL because `Preflight.ps1` and `install.ps1` do not exist.

- [ ] **Step 3: Implement `windows/lib/Preflight.ps1`**

Use `[version]` parsing for Compose. `Test-DockerPrerequisites` calls `docker --version`, `docker info`, and `docker compose version` with output captured; throw specific messages for missing CLI, stopped daemon, missing Compose plugin, and version below 2.24.4. `Get-DetectedTimeZone` uses `[System.TimeZoneInfo]::Local.Id` (or `Get-TimeZone` when available) and passes it through `Convert-WindowsTimeZoneToIana`. `Get-DiskSpaceInfo` wraps `Get-PSDrive -PSProvider FileSystem` in try/catch per drive. `Get-FreeBytesForPath` finds the nearest existing ancestor and uses `New-Object System.IO.DriveInfo($root)`; throw if no space can be read. `Write-Disks` prints name, free GiB, total GiB. `Write-LowDiskWarning` calls `Write-Warning`; it never throws.

- [ ] **Step 4: Implement `windows/install.ps1`**

Use `[CmdletBinding()] param([switch]$NonInteractive, [switch]$DryRun, [switch]$Reconfigure, [switch]$Help)`; set `$ErrorActionPreference = 'Stop'` and StrictMode. Wrap the body in try/catch that prints `Error: <message>` and exits 1; exit 2 for usage errors if handled manually. Mirror every step of `linux/install.sh`:
- resolve repo/config/install paths; enforce existing `.env` vs `-Reconfigure`; refuse empty existing `DB_PASSWORD`; for fresh without `.env`, refuse when a non-empty `postgres` folder or `docker volume inspect immich_postgres` indicates existing DB data (fake docker returns nonzero unless configured);
- preflight Docker/memory/disks, collect settings with `Read-PromptValue` loops, fresh password with default generated and alphanumeric validation, reconfigure keeps password;
- prompt defaults: port `2283`, library `<install>\library`, database `immich_postgres` (WSL UNC accepted only), timezone from `Get-DetectedTimeZone`;
- path normalization, `Assert-SafeDirectoryTarget`, overlap check, low-disk warning, and a reconfigure path-change warning;
- dry-run plan without password;
- fresh staging in `[System.IO.Path]::GetTempPath()`: `Invoke-FileDownload` both assets, validate `Test-ComposeRestartPolicies` and `Test-EnvTemplate`, create env copy with `Set-EnvFileValues` (Windows `UPLOAD_LOCATION` uses `ConvertTo-ComposePath`, fresh `DB_DATA_LOCATION` is `Resolve-DatabaseLocation(...).Value`, fresh `DB_PASSWORD`), write override with `New-ComposeOverrideContent`, then create dirs and move files; reconfigure validates existing compose and rewrites only env + override;
- compose helper `Invoke-Compose` runs `docker compose @Arguments` from `InstallDir`, throws on nonzero `$LASTEXITCODE`; run `config --quiet`, fresh `pull`, then `up -d --remove-orphans`;
- print success and admin URL; clean temp staging in `finally`.

- [ ] **Step 5: Run tests and analyzer**

Run:
```powershell
Invoke-ScriptAnalyzer -Path ./windows -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
Invoke-Pester -Path ./tests/windows -Output Detailed
```
Expected: zero analyzer findings; all tests pass.

- [ ] **Step 6: Commit**

```bash
git add windows/lib/Preflight.ps1 windows/install.ps1 tests/windows/Preflight.Tests.ps1 tests/windows/Install.Tests.ps1
git commit -m "feat(windows): add preflight checks and installer"
```

---

### Task 7: Windows update and uninstall scripts

**Files:**
- Create: `windows/update.ps1`, `windows/uninstall.ps1`
- Create: `tests/windows/Scripts.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 5–6 functions.
- Produces: `windows/update.ps1` flags `-DryRun`, `-Help`; `windows/uninstall.ps1` flags `-NonInteractive`, `-DryRun`, `-Help`.

- [ ] **Step 1: Write failing script tests**

`tests/windows/Scripts.Tests.ps1` uses the same child-process/fake-docker helpers. Include:
- update `-DryRun` with existing install prints version/asset plan and leaves `.env`/compose mtimes and contents unchanged;
- update's env refresh behavior is covered by a helper test: copying `.env` and applying `Set-EnvFileValues` only for `IMMICH_VERSION` leaves `DB_PASSWORD` and paths unchanged;
- non-interactive uninstall runs `compose down --remove-orphans` without `-v`, keeps `.env`, library, and database volume marker;
- interactive uninstall with stdin `DELETE` runs `compose down --remove-orphans -v` and removes library plus managed files; Enter/EOF keeps data;
- unsafe `UPLOAD_LOCATION=C:\` in `.env` with typed `DELETE` exits non-zero and removes nothing;
- when fake docker fails `compose down`, exit non-zero and keep all data even if `DELETE` is supplied;
- uninstall without `.env` fails.

For stdin-driven interactive script tests, use PowerShell process start with redirected input (`System.Diagnostics.ProcessStartInfo`) so `Read-Host` receives the piped line, or call the script under `cmd /c "echo DELETE| powershell ..."`; verify it works under Windows PowerShell 5.1 before relying on it.

- [ ] **Step 2: Run tests and confirm they fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester -Path ./tests/windows/Scripts.Tests.ps1 -Output Detailed"`
Expected: FAIL because the scripts do not exist.

- [ ] **Step 3: Implement `windows/update.ps1`**

Mirror `linux/update.sh`: load pinned version and existing install; require `.env`/compose; dry-run prints downloads/version change/override refresh/commands; real run downloads both assets into a temp folder, validates compose/env template, writes compose and override atomically, updates only `IMMICH_VERSION` in a temp `.env` via `Set-EnvFileValues`, moves files, then runs `config --quiet`, `pull`, `up -d --remove-orphans`. On validation/download failure, leave existing files untouched. Never write `DB_PASSWORD`.

- [ ] **Step 4: Implement `windows/uninstall.ps1`**

Mirror `linux/uninstall.sh`:
- parse flags and resolve install root; require install files; dry-run prints and exits 0 without Docker/filesystem changes;
- interactive prompt accepts deletion only on exact `DELETE`; non-interactive never deletes;
- run `compose down --remove-orphans` (add `-v` only when confirmed); on failure throw/exit 1 before deleting files;
- when confirmed, read `UPLOAD_LOCATION` and resolve `DB_DATA_LOCATION` and validate every deletion target BEFORE calling Compose: library must pass `Test-PathIsSafeTarget` (`C:\`, install root, ancestors refused); a WSL database path must also be safe and not a root; fail and exit 1 without calling Docker if any target is unsafe. Only then run `compose down --remove-orphans -v`; if that fails, exit 1 before removing files. After a successful shutdown, remove library, WSL database path if Kind=Wsl (named volume is removed by Compose `-v`), `.env`, compose files, cache, and remove the install folder only if empty;
- when not confirmed, print kept data locations.

Use `Remove-Item -LiteralPath ... -Recurse -Force` only after validation. Keep `-WhatIf` out of the scripts; the project uses its own dry-run.

- [ ] **Step 5: Run tests and analyzer**

Run:
```powershell
Invoke-ScriptAnalyzer -Path ./windows -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
Invoke-Pester -Path ./tests/windows -Output Detailed
```
Expected: zero analyzer findings; all tests pass.

- [ ] **Step 6: Commit**

```bash
git add windows/update.ps1 windows/uninstall.ps1 tests/windows/Scripts.Tests.ps1
git commit -m "feat(windows): add update and safe uninstall flows"
```

---

### Task 8: GitHub Actions CI with lint, tests, and dry runs

**Files:**
- Create: `.github/workflows/ci.yml`

**Interfaces:**
- Consumes: all scripts, tests, fixtures, helpers.
- Produces: required checks on `ubuntu-latest` and `windows-latest`.

- [ ] **Step 1: Create the workflow**

```yaml
name: CI

on:
  push:
  pull_request:

permissions:
  contents: read

jobs:
  linux:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install test tools
        run: |
          sudo apt-get update
          sudo apt-get install -y shellcheck bats
      - name: ShellCheck
        run: shellcheck linux/install.sh linux/update.sh linux/uninstall.sh linux/lib/common.sh linux/lib/preflight.sh
      - name: Bats tests
        run: bats tests/linux
      - name: Dry-run installer
        run: |
          tmp="$(mktemp -d)"
          mkdir -p "$tmp/bin" "$tmp/home"
          cp tests/helpers/docker tests/helpers/ss "$tmp/bin/"
          chmod +x "$tmp/bin/docker" "$tmp/bin/ss"
          PATH="$tmp/bin:$PATH" HOME="$tmp/home" ./linux/install.sh --dry-run --non-interactive
          test ! -e "$tmp/home/immich"

  windows:
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install PowerShell modules
        shell: powershell
        run: |
          [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
          Install-Module Pester -Scope CurrentUser -Force -SkipPublisherCheck
          Install-Module PSScriptAnalyzer -Scope CurrentUser -Force
      - name: PSScriptAnalyzer
        shell: powershell
        run: |
          $results = Invoke-ScriptAnalyzer -Path ./windows -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
          $results | Format-Table -AutoSize
          if ($results) { exit 1 }
      - name: Pester tests
        shell: powershell
        run: |
          $config = New-PesterConfiguration
          $config.Run.Path = './tests/windows'
          $config.Run.Exit = $true
          $config.Output.Verbosity = 'Detailed'
          Invoke-Pester -Configuration $config
      - name: Dry-run installer
        shell: powershell
        run: |
          $tmp = Join-Path $env:RUNNER_TEMP 'immich-dry-run'
          $bin = Join-Path $tmp 'bin'
          New-Item -ItemType Directory -Force -Path $bin | Out-Null
          Copy-Item tests\helpers\docker.cmd (Join-Path $bin 'docker.cmd')
          $env:PATH = "$bin;$env:PATH"
          $env:IMMICH_INSTALL_DIR = Join-Path $tmp 'immich'
          powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\install.ps1 -DryRun -NonInteractive
          if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
          if (Test-Path -LiteralPath $env:IMMICH_INSTALL_DIR) { throw 'Dry run created the install folder' }
```

- [ ] **Step 2: Validate the workflow locally**

Run:
```bash
python3 -c "import pathlib; text=pathlib.Path('.github/workflows/ci.yml').read_text(); assert 'ubuntu-latest' in text and 'windows-latest' in text and 'Dry-run installer' in text"
```
If `actionlint` is available in the environment, also run:
```bash
actionlint .github/workflows/ci.yml
```
Expected: exit 0. Do not claim the workflow ran on GitHub; note that push is manual.

- [ ] **Step 3: Run the equivalent Linux CI commands locally**

Run:
```bash
shellcheck linux/install.sh linux/update.sh linux/uninstall.sh linux/lib/common.sh linux/lib/preflight.sh
bats tests/linux
```
Expected: exit 0.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/ci.yml
git commit -m "ci: add Linux and Windows lint, test, and dry-run jobs"
```

---

### Task 9: Documentation, final README, and verification

**Files:**
- Create: `docs/backup.md`, `docs/remote-access.md`, `docs/troubleshooting.md`, `docs/images/.gitkeep`
- Modify: `README.md`

**Interfaces:**
- Consumes: implemented behavior and test commands from Tasks 1–8.
- Produces: user documentation with no draft-status caveats and accurate commands.

- [ ] **Step 1: Write `docs/backup.md`**

Cover:
- What to back up together: `.env`, the library, and a database dump. Explain that `.env` carries the database password needed for restore.
- Linux commands for a consistent backup: `docker compose stop` for the simplest file-level copy, or `docker exec -t immich_postgres pg_dumpall --clean --if-exists --username=postgres > backup/immich-db.sql` while running, plus tar/rsync of the library and a copy of `.env`; restart with `docker compose start` (never `down -v`).
- Windows/PowerShell equivalent: use `cmd /c` redirection to avoid Windows PowerShell 5.1 UTF-16/BOM output, copy library with `robocopy` or `Compress-Archive`, copy `.env`, and note the database lives in the named volume so a dump is required.
- Restore outline: stop the stack without removing volumes, restore library and `.env` to the recorded paths, restore the SQL dump into the Postgres container, start the stack, verify login and a sample asset; tell the reader to test restores.
- Warning repeated: never run `docker compose down -v` for a restart or backup.

- [ ] **Step 2: Write `docs/remote-access.md`**

Cover Tailscale Serve only, no public exposure:
- Why localhost-only is the default; never port-forward `2283`; never use Tailscale Funnel.
- Install Tailscale on the Immich host and client devices, sign in to the same tailnet.
- Enable HTTPS/MagicDNS in the tailnet (Tailscale Serve needs HTTPS certificates). Linux command `tailscale serve --bg 2283` (or the configured web port); Windows command from an elevated/admin console `tailscale serve --bg 2283`.
- Find the `https://<machine>.<tailnet>.ts.net` address with `tailscale serve status`; use it as the Immich server URL in the mobile app.
- Restrict access with tailnet ACLs; disable with `tailscale serve reset` or the shown off command; check `tailscale status`.
- Reminder that this is private to the tailnet and not a public reverse proxy.

- [ ] **Step 3: Write `docs/troubleshooting.md`**

Cover concrete symptoms and fixes: Docker missing/daemon stopped; Compose older than 2.24.4; permission denied on Linux (`docker` group and re-login; do not blindly run the whole installer with sudo); port in use (Linux `ss -ltnp`, Windows `Get-NetTCPConnection`, then `--reconfigure`; keeping the current port during reconfigure is allowed); RAM below 6 GiB and WSL memory settings; invalid/non-writable path; network share/NTFS database refusals; WSL UNC path format; existing install found vs missing `.env` with existing data; update validation failure; checking `docker compose ps` and `docker compose logs -f immich-server database`; Windows timezone fallback; accessing from another device requires Tailscale; repeated warning never to run `docker compose down -v`.

- [ ] **Step 4: Update `README.md`**

- Remove the draft status note and the "will be added" license wording; link `[LICENSE](LICENSE)`.
- Update the Project layout tree with `linux/lib/preflight.sh`, `windows/lib/Preflight.ps1`, `windows/lib/TimeZones.ps1`, `PSScriptAnalyzerSettings.psd1`, `tests/helpers/`, and `.github/workflows/ci.yml`.
- Add concise notes: reconfigure changes paths without moving data; Windows WSL UNC format for a non-volume database; fresh install refuses existing data without `.env`; screenshots remain a placeholder.
- Add a contributor test-commands block using the exact commands actually run in verification below.
- Expand “What I learned” with verified lessons from implementation/testing (for example: `!override` is required because Compose appends port lists; PowerShell 5.1 needs explicit no-BOM UTF-8 writing; CI dry runs need fake Docker so preflight stays honest while changing nothing). Keep every claim backed by something observed.

- [ ] **Step 5: Verify docs and run the full local suite**

Run:
```bash
python3 - <<'PY'
import pathlib, re, sys
root = pathlib.Path('.')
text = (root / 'README.md').read_text()
missing = [target for target in re.findall(r'\]\(([^)#]+)\)', text)
           if not target.startswith(('http://', 'https://')) and not (root / target).exists()]
print('missing README links:', missing)
sys.exit(1 if missing else 0)
PY
shellcheck linux/install.sh linux/update.sh linux/uninstall.sh linux/lib/common.sh linux/lib/preflight.sh
bats tests/linux
```
Expected: no missing local links; ShellCheck and Bats exit 0. On a machine with PowerShell, also run the analyzer and Pester commands from Tasks 5–7. Record whether the Windows suites were actually run locally; do not claim they passed if they were not executed.

- [ ] **Step 6: Commit**

```bash
git add README.md docs/backup.md docs/remote-access.md docs/troubleshooting.md docs/images/.gitkeep
git commit -m "docs: finalize README and add backup, remote access, and troubleshooting guides"
```

---

## Self-Review Notes

- Every deliverable maps to a task: installer scripts (Tasks 3, 6), preflight (Tasks 3, 6), prompts (Tasks 3, 6), disks/network shares (Tasks 2, 3, 5, 6), flags/update/uninstall (Tasks 4, 7), persistence/restart verification (Tasks 2, 5, 3, 6), Windows DB volume (Tasks 5, 6), tests/CI (Tasks 2–8), docs/license/ignore (Tasks 1, 9).
- Review Focus items are pinned: (1) Tasks 3/4/6/7 password-preservation tests; (2) Tasks 3/6 existing-data refusal tests; (3) Tasks 4/7 unsafe-path deletion tests; (4) Tasks 2/3/5/6 Compose version and restart-policy tests; (5) Tasks 2/5 env quoting tests and Tasks 3/6 network-share/path tests.
- PowerShell tests that depend on Windows path semantics or `powershell.exe` are marked for the Windows runner; local Linux runs only the cross-platform subset. Do not report Windows test success unless the Windows commands actually ran.
