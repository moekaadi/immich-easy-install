# Immich Easy Install Design

**Date:** 2027-01-01

**Status:** Approved through the reviewed README and folder structure.

**Spec for implementers:** Read this document and the public [README](../../../README.md) together.

## Intent

Give a beginner a safe, repeatable way to install Immich on Linux or Windows without maintaining a fork of Immich's compose file. The installer should make the safe choice the default and explain anything destructive before it happens.

## Goals

- Install from the official `docker-compose.yml` and `example.env` assets of one pinned Immich release.
- Support Linux (bash) and Windows (PowerShell 5.1+) with matching behavior and native flags.
- Check Docker, Compose, memory, port, disk space, paths, and database storage before changing anything.
- Keep runtime files and data outside the Git clone.
- Never hardcode a secret or regenerate `DB_PASSWORD` during reconfigure or update.
- Keep Immich on localhost by default; remote access is documented through Tailscale, never public exposure.
- Keep data by default on uninstall; deletion needs an explicit confirmation.
- Cover host logic with ShellCheck, Bats, PSScriptAnalyzer, Pester, and dry-run CI jobs.

## Non-goals

- Installing Docker or Docker Desktop.
- Configuring GPU transcoding, reverse proxies, TLS certificates, or firewall rules.
- Backing up automatically or migrating data between paths automatically.
- Following `latest` or upgrading without the user changing the pinned version.
- Hiding Docker Compose or Immich administration from the user.

## Anti-goals

- A generated or copied Immich compose stack that drifts from the official release.
- Storing media or the database inside the Git working tree.
- Publishing Immich on `0.0.0.0` by default.
- Storing a database on an NTFS bind mount, NFS, SMB/CIFS, or an ordinary UNC share.
- Any code path that deletes data on Enter, in non-interactive mode, or after a failed container shutdown.

## Approaches Considered

1. **Copy a compose file into this repository.** Rejected: it drifts from Immich releases and hides which upstream version is in use.
2. **Download the official compose and env files and use them untouched, plus a generated override.** Chosen. The official file stays byte-for-byte from the release; the override only replaces the published port and the Windows database mount. Compose `!override` requires Compose 2.24.4 or newer.
3. **Generate the whole compose file from scratch.** Rejected: more code, more drift, and it violates the project rule.

## Decisions

### Paths and data

- Install root: `$HOME/immich` on Linux, `%USERPROFILE%\immich` on Windows. `IMMICH_INSTALL_DIR` overrides it.
- Linux library: `<install>/library`; Linux database: `<install>/postgres` (bind mount).
- Windows library: `<install>\library`; Windows database: Docker named volume `immich_postgres` (explicit volume name, not project-prefixed). A WSL UNC path matching `\\wsl$\<distro>\...` or `\\wsl.localhost\<distro>\...` is the only allowed alternative. Drive-letter paths and other UNC paths are refused for the database.
- A path target must not be `/`, the install folder, or an ancestor of the install folder. Library and database paths must not overlap.
- Library/database prompts accept absolute paths, `~` (Linux), or paths relative to the install folder; defaults are absolute.
- Changing a path during reconfigure never moves existing data; the scripts warn about this.

### Version pin

- `config/immich-version.conf` contains one line, `IMMICH_VERSION=v4.0.1` at implementation time, and is the only source of the release tag.
- The tag must be an exact `vX.Y.Z` release tag. Downloads come from `https://github.com/immich-app/immich/releases/download/<tag>/<asset>` for `docker-compose.yml` and `example.env`.
- `.env` gets the same exact tag in `IMMICH_VERSION`.

### Compose and environment files

- The official `docker-compose.yml` is written untouched to the install folder.
- The generated `docker-compose.override.yml` always replaces the server port with `127.0.0.1:${IMMICH_WEB_PORT}:2283`. On Windows it also replaces the database mount with `${DB_DATA_LOCATION}:/var/lib/postgresql/data` and declares the named volume `immich_postgres` with `name: immich_postgres`.
- `.env` is built from the downloaded official `example.env` on first install and from the existing `.env` on reconfigure. Only managed keys are changed: `UPLOAD_LOCATION`, `DB_DATA_LOCATION`, `TZ`, `IMMICH_VERSION`, `IMMICH_WEB_PORT`, and (first install only) `DB_PASSWORD`.
- Env values are quoted with single quotes when they contain unsafe characters and no single quote; otherwise double quotes with `\\`, `\"`, and `\$` escapes. Newlines and carriage returns are rejected. Files are UTF-8 without BOM and use LF line endings.
- Before writing, the downloaded compose must contain `immich-server`, `immich-machine-learning`, `redis`, and `database`, and each must have a restart policy of `always`, `unless-stopped`, or `on-failure`.
- Fresh installs refuse to continue if the install root has an existing non-empty database location but no `.env` (a new password would not match the existing database).
- `--reconfigure` requires `.env`, never prompts for or changes `DB_PASSWORD` or `IMMICH_VERSION`, and refuses an empty existing password. Changing the installed Immich version is only done by update.
- Update downloads both assets for the pinned tag, validates the compose file, writes it atomically, refreshes only `IMMICH_VERSION` in `.env` plus the override, then runs Compose. On validation/download failure, existing files are not replaced.

### Preflight

- Docker CLI present, daemon reachable, `docker compose version` parseable, and Compose version at least 2.24.4.
- Linux: `/proc/meminfo` `MemTotal` at least 6,291,456 kB. Windows: total physical memory at least 6 GiB.
- Web port: integer 1-65535. Fresh installs require it free on loopback. Reconfigure may keep the current port even though existing Immich holds it; a changed port must be free. Non-interactive mode fails instead of re-prompting or picking another port.
- List disks with free space; warn (do not fail) when the target disk has less than 20 GiB free.
- Refuse database paths on network filesystems: NFS, CIFS/SMB, SSHFS, rclone/DAV/S3/Gluster FUSE mounts, Ceph, GlusterFS, and 9p. Windows refuses non-WSL UNC paths and all drive-letter database paths; WSL UNC paths are local to the WSL VM.
- Timezone defaults to auto-detection. Linux checks `TZ`, `/etc/timezone`, `timedatectl`, `/etc/localtime`, then `Etc/UTC`. Windows maps the Windows timezone ID to IANA using a committed CLDR-derived table, falling back to `Etc/UTC`.

### Secrets

- Linux password: 32 characters from `A-Za-z0-9` using `/dev/urandom`.
- Windows password: 32 characters from `A-Za-z0-9` using a cryptographic RNG with rejection sampling (no modulo bias).
- Password is stored only in `.env` (mode 600 on Linux). It is not printed in dry-run plans or logs.
- A custom password on first install must be non-empty and contain only `A-Za-z0-9`.
- Update and reconfigure never write `DB_PASSWORD`.

### Commands and flags

- Linux install: `--non-interactive`, `--dry-run`, `--reconfigure`, `--help`.
- Windows install: `-NonInteractive`, `-DryRun`, `-Reconfigure`, `-Help`.
- Linux update: `--dry-run`, `--help`. Windows update: `-DryRun`, `-Help`.
- Linux uninstall: `--non-interactive`, `--dry-run`, `--help`. Windows uninstall: `-NonInteractive`, `-DryRun`, `-Help`.
- Dry-run runs the checks and prompts (unless non-interactive), prints the plan, and exits before any mkdir, download, file write, pull, or container change.
- Uninstall without confirmation or in non-interactive/dry-run mode runs `docker compose down --remove-orphans` with no `-v`; data and `.env` stay. Interactive uninstall accepts deletion only when the user types `DELETE`. When confirmed, it reads and validates every data path from `.env` before calling Compose; an unsafe path aborts before `docker compose down --remove-orphans -v` runs. Only after that validated shutdown does it remove the library, bind database path, `.env`, compose files, cache, and an empty install folder. If Compose down fails, no filesystem data is removed.

### Runtime behavior

- Fresh install stages downloads and generated files in a temporary directory, validates them, creates directories, then moves files into place.
- Compose commands run with the install folder as working directory so `.env` and the automatically loaded override are used.
- Before starting containers the scripts run `docker compose config --quiet`, then `docker compose pull`, then `docker compose up -d --remove-orphans`.
- Reconfigure writes `.env` and the override, then runs `docker compose up -d --remove-orphans`.
- Update pulls the new images and recreates containers.
- On success, scripts print `http://localhost:<port>` and tell the user to create the first admin account.

## File Responsibilities

- `linux/lib/common.sh`: logging, pinned version, URLs, password, `.env` reading/writing/quoting, path normalization/safety, override rendering, compose validation, downloads.
- `linux/lib/preflight.sh`: Compose version check, Docker check, memory, ports, timezone, disks, filesystem type checks.
- `linux/install.sh`, `update.sh`, `uninstall.sh`: argument parsing and orchestration only.
- `windows/lib/TimeZones.ps1`: static Windows-to-IANA timezone map.
- `windows/lib/Common.ps1`: Windows equivalents of `common.sh` plus Windows path/database-location rules.
- `windows/lib/Preflight.ps1`: Windows equivalents of `preflight.sh`.
- `windows/install.ps1`, `update.ps1`, `uninstall.ps1`: argument parsing and orchestration only.
- `tests/linux/`, `tests/windows/`, `tests/fixtures/`, `tests/helpers/`: Bats, Pester, shared fixture files, and fake CLI tools.
- `.github/workflows/ci.yml`: Linux and Windows lint, unit tests, and dry-run jobs.
- `docs/`: backup, remote access, troubleshooting, and process docs.

## Review Focus (risks the scripts must pin with tests)

1. Reconfigure or update changing `DB_PASSWORD` (must be impossible).
2. Existing data without `.env` being paired with a freshly generated password (must refuse).
3. Deletion following unsafe or tampered paths from `.env` (must refuse before removal).
4. Compose below 2.24.4 or a service without a valid restart policy being accepted (must fail).
5. Env quoting corrupting paths with spaces, apostrophes, dollar signs, or Windows slashes, and network-share database paths being accepted (must round-trip or refuse).
