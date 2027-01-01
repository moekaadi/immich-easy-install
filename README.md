# Immich Easy Install

A beginner-friendly installer for [Immich](https://immich.app/) on Linux and Windows. It downloads the official `docker-compose.yml` and `example.env` from one pinned Immich release, checks your machine, asks a few questions with safe defaults, and starts Immich.

The Immich service definition always comes from the official release. There is no hand-written Immich compose file, no hardcoded secret, and nothing is exposed to the public internet for you.

Immich Easy Install is an independent helper project. It is not affiliated with or endorsed by the Immich project.

## What it does

- **Preflight checks:** verifies Docker, Docker Compose v2.24.4 or newer, at least 6 GB of RAM, a free web port, and available disk space.
- **Downloads pinned official files:** fetches `docker-compose.yml` and `example.env` from the Immich release tag stored in [`config/immich-version.conf`](config/immich-version.conf). It never follows `latest`.
- **Asks only what it needs:** web port, library path, database path, timezone, and database password. Press Enter to accept each default.
- **Protects your data:** uses bind mounts on Linux, a Docker named volume for the database on Windows instead of an NTFS bind mount, and verifies the restart policy before starting.
- **Keeps secrets out of Git:** generates a random `A-Za-z0-9` database password in an `.env` file outside this repository.
- **Stays local by default:** binds Immich to `127.0.0.1` only. For remote access, use [Tailscale](docs/remote-access.md); do not forward it to the public internet.
- **Makes maintenance clear:** separate update and uninstall scripts. Reconfiguring never regenerates `DB_PASSWORD`, and uninstalling keeps your data unless you explicitly type `DELETE`.

A small generated `docker-compose.override.yml` is layered on top of the untouched official file. It only replaces the published port mapping and, on Windows, switches the database to a named volume.

## Requirements

### Linux

- A 64-bit Linux system supported by Immich (`x86_64` or `arm64`)
- Docker Engine with the Compose v2 plugin, version 2.24.4 or newer
- `bash`, `git`, and `curl` or `wget`
- At least 6 GB of RAM
- Network access to GitHub and the Immich container registries
- Enough disk space for images and your photo library. The installer lists every disk and warns when a disk has less than 20 GB free.

### Windows

- Windows 10 (22H2 or newer) or Windows 11
- PowerShell 5.1 or newer
- Docker Desktop using the WSL 2 backend and Linux containers
- Git for Windows (or download the repository ZIP)
- At least 6 GB of RAM available to Docker
- Network access to GitHub and the Immich container registries
- Enough disk space for images and your photo library. The installer lists every disk and warns when a disk has less than 20 GB free.

The installer creates no firewall rules and no router port forwards. GPU acceleration is optional and is not configured by this project.

## Quick start

Runtime files go in `~/immich` on Linux and `%USERPROFILE%\immich` on Windows, not inside the Git clone. That keeps `git` commands away from your photos and database. Advanced users can override the folder with the `IMMICH_INSTALL_DIR` environment variable before running a script.

### Linux

1. Clone the repository and enter it:

   ```bash
   git clone https://github.com/moekaadi/immich-easy-install.git
   cd immich-easy-install
   ```

2. Run the installer and answer the prompts (or press Enter for every default):

   ```bash
   ./linux/install.sh
   ```

3. Open [http://localhost:2283](http://localhost:2283) after the containers are healthy and create the first admin account.

### Windows

1. Clone the repository and enter it:

   ```powershell
   git clone https://github.com/moekaadi/immich-easy-install.git
   cd immich-easy-install
   ```

2. Run the installer from PowerShell and answer the prompts (or press Enter for every default):

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
   ```

3. Open [http://localhost:2283](http://localhost:2283) after the containers are healthy and create the first admin account.

The first start pulls several container images, so it can take a few minutes.

## What the installer asks

| Prompt | Default | Notes |
| --- | --- | --- |
| Web port | `2283` | Must be free on localhost. Immich is published on `127.0.0.1` only. |
| Library path | Linux: `~/immich/library`<br>Windows: `%USERPROFILE%\immich\library` | Where uploaded photos and videos are stored. |
| Database path | Linux: `~/immich/postgres`<br>Windows: Docker named volume `immich_postgres` | Linux uses a bind mount. Windows defaults to a Docker named volume in the WSL 2 VM. A WSL UNC path (`\\wsl$\<distro>\...` or `\\wsl.localhost\<distro>\...`) is the only allowed alternative; NTFS drive paths and ordinary network shares are refused. NFS, SMB/CIFS, and other network filesystems are refused on Linux too. |
| Timezone | Auto-detected | Stored as an IANA timezone identifier such as `Europe/Stockholm`. Windows timezone names are mapped to IANA names, with `Etc/UTC` as a fallback. |
| Database password | Random `A-Za-z0-9` password | Press Enter to accept the generated value. Stored only in `.env`; never regenerated by `--reconfigure` or an update. |

## Flags

Linux uses double-dash flags. Windows PowerShell scripts use the equivalent native switches.

| What it does | Linux | Windows PowerShell |
| --- | --- | --- |
| Accept defaults without prompting; fail instead of asking when a check cannot pass | `--non-interactive` | `-NonInteractive` |
| Run checks, show what would happen, then exit without writing files or changing containers | `--dry-run` | `-DryRun` |
| Change settings on an existing install using its current `.env`; never replaces `DB_PASSWORD` | `--reconfigure` | `-Reconfigure` |

Examples:

```bash
./linux/install.sh --dry-run
./linux/install.sh --non-interactive
./linux/install.sh --reconfigure
```

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -DryRun
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -NonInteractive
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Reconfigure
```

## Updates, reconfiguration, and uninstall

The Immich release tag lives in one place: [`config/immich-version.conf`](config/immich-version.conf). The installer and updater download files from that exact tag and write the same tag as `IMMICH_VERSION` in `.env`, so the compose file and container images stay in step.

To move to a newer Immich release, update the tag in that file (or pull a newer version of this repository), then run the update script. Updates are deliberate; nothing checks for or installs the latest release automatically.

| Task | Linux | Windows PowerShell |
| --- | --- | --- |
| Update to the pinned release | `./linux/update.sh` | `powershell -ExecutionPolicy Bypass -File .\windows\update.ps1` |
| Change port, paths, or timezone | `./linux/install.sh --reconfigure` | `powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Reconfigure` |
| Stop and remove containers, keeping data | `./linux/uninstall.sh` | `powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1` |

- **Update** downloads the official files for the pinned tag, refreshes `IMMICH_VERSION` in `.env`, pulls the matching images, and recreates the containers. It leaves `DB_PASSWORD`, media, and database data alone. If download or validation fails, the existing files are left unchanged.
- **Reconfigure** reads the existing `.env`, offers the current values as defaults, applies port, path, and timezone changes, and recreates the containers. It never replaces `DB_PASSWORD` or `IMMICH_VERSION`; run the update script to change the installed Immich version. Changing a library or database path updates `.env` only; it does not move existing files. Stop the containers, move the data, then reconfigure.
- **Uninstall** stops and removes the containers and the Compose network. It keeps `.env`, the library, the database, and the Docker database volume by default. Deleting data requires typing exactly `DELETE` interactively; pressing Enter, running non-interactively, or using dry-run never deletes data.

## Your data

| What | Linux | Windows |
| --- | --- | --- |
| Install folder | `~/immich` | `%USERPROFILE%\immich` |
| Uploaded media | `~/immich/library` | `%USERPROFILE%\immich\library` |
| Database | `~/immich/postgres` (bind mount) | Docker named volume `immich_postgres` (inside WSL 2) |
| Settings and secret | `~/immich/.env` | `%USERPROFILE%\immich\.env` |
| Immich compose file | `~/immich/docker-compose.yml` (official, untouched) | `%USERPROFILE%\immich\docker-compose.yml` (official, untouched) |
| Local override | `~/immich/docker-compose.override.yml` | `%USERPROFILE%\immich\docker-compose.override.yml` |

> [!WARNING]
> Never run `docker compose down -v` against an Immich installation. The `-v` flag deletes named volumes; on Windows that includes your database. Use the provided uninstall script instead. It keeps your data unless you explicitly confirm deletion.

A fresh install refuses to continue if it finds existing database data (the Linux `postgres` folder or the Windows `immich_postgres` volume) without an `.env`. Restore the matching `.env` backup or pick another install folder; never let a new random password be paired with an old database.

Back up `.env`, the library, and a database dump together. The `.env` file holds the database password needed to reconnect an existing database. See [docs/backup.md](docs/backup.md) for the backup and restore procedure.

## Remote access

Immich is published on `127.0.0.1` only, so it is not reachable from other devices by default. Do not forward port `2283` in your router and do not expose Immich directly to the internet.

For access from a phone or laptop away from home, follow [docs/remote-access.md](docs/remote-access.md). It uses `tailscale serve --bg 2283` to keep Immich on your private tailnet with HTTPS, and explicitly avoids Tailscale Funnel and public port forwards.

## Screenshots

| Linux installer | Windows installer |
| --- | --- |
| _Screenshot placeholder: terminal prompts from `linux/install.sh`_ | _Screenshot placeholder: terminal prompts from `windows/install.ps1`_ |

Terminal screenshots can be added under `docs/images/`; the table is intentionally a placeholder for now.

## Documentation

- [docs/backup.md](docs/backup.md) — what to back up, consistent database dumps, and restore steps
- [docs/remote-access.md](docs/remote-access.md) — private remote access with Tailscale and no public exposure
- [docs/troubleshooting.md](docs/troubleshooting.md) — Docker permission errors, busy ports, low memory, path problems, and reading logs

## Project layout

```text
immich-easy-install/
├── .github/
│   └── workflows/
│       └── ci.yml                 # lint, unit tests, and dry runs on Ubuntu and Windows
├── .gitignore                     # .env, library/, postgres/, and local runtime files
├── LICENSE                        # MIT
├── PSScriptAnalyzerSettings.psd1  # analyzer rules for the Windows scripts
├── README.md
├── config/
│   └── immich-version.conf        # the single pinned Immich release tag
├── docs/
│   ├── backup.md
│   ├── remote-access.md
│   ├── troubleshooting.md
│   ├── images/                    # terminal screenshot placeholders
│   └── superpowers/               # design spec and implementation plan
├── linux/
│   ├── install.sh                 # install or --reconfigure
│   ├── update.sh                  # refresh files and containers for the pinned release
│   ├── uninstall.sh               # keeps data unless deletion is confirmed
│   └── lib/
│       ├── common.sh              # version, env, path, compose, and prompt helpers
│       └── preflight.sh           # Docker, memory, port, timezone, disk, and path checks
├── windows/
│   ├── install.ps1
│   ├── update.ps1
│   ├── uninstall.ps1
│   └── lib/
│       ├── Common.ps1             # version, env, path, compose, and prompt helpers
│       ├── Preflight.ps1          # Docker, memory, port, timezone, disk, and path checks
│       └── TimeZones.ps1          # Windows timezone ID to IANA mapping (CLDR)
└── tests/
    ├── linux/                     # Bats tests and helpers
    ├── windows/                   # Pester tests and helpers
    ├── fixtures/                  # sample compose/env files
    └── helpers/                   # fake docker, curl, and ss executables
```

### Contributor checks

Linux:

```bash
shellcheck linux/install.sh linux/update.sh linux/uninstall.sh linux/lib/common.sh linux/lib/preflight.sh
bats tests/linux
```

Windows PowerShell:

```powershell
Invoke-ScriptAnalyzer -Path ./windows -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
Invoke-Pester -Path ./tests/windows -Output Detailed
```

The GitHub Actions workflow runs ShellCheck, Bats, PSScriptAnalyzer, and Pester, then runs a dry-run install on `ubuntu-latest` and `windows-latest` without touching a real Immich install.

## What I learned

- Immich publishes `docker-compose.yml` and `example.env` as **release assets**. Downloading the pair from one pinned tag keeps the compose file, environment template, and container images in step; a moving `latest` URL would silently change what gets installed.
- The official compose file hardcodes port `2283` and reads the library and database locations from `.env`. The generated override needs `!override` for `ports`; Compose normally appends list entries, so without it the original official port mapping would survive alongside the localhost-only mapping.
- Postgres does not belong on a network share or an NTFS bind mount. Refusing NFS, SMB/CIFS, Linux UNC-like mounts, and Windows drive paths for the database prevents a class of corruption and permission failures that look like Immich bugs. A Docker named volume keeps Postgres on the WSL 2 Linux filesystem on Windows.
- Windows timezone IDs are not IANA names. Immich runs in Linux containers, so the Windows scripts map IDs such as `W. Europe Standard Time` to `Europe/Berlin` using a bundled CLDR table and fall back to `Etc/UTC` instead of guessing.
- Windows PowerShell 5.1 writes UTF-8 with a BOM from `Set-Content -Encoding UTF8`, and `>` redirection produces UTF-16. The PowerShell helpers therefore write `.env` through .NET's no-BOM UTF-8 encoder with LF line endings, and the backup guide uses `cmd /c` for raw SQL dumps.
- `docker compose down -v` removes named volumes. That is a data-loss command hiding inside a normal-looking restart, so the uninstaller validates all data paths before calling `docker compose down -v`, keeps data by default, and the warning is repeated throughout the docs.
- Dry-run checks need fake `docker`, `ss`, and `curl` executables in tests so preflight stays honest without changing a real machine. Testing the uninstall guard with a tampered `.env` proved the ordering matters: validate the paths first, then touch Docker.

## License

Released under the [MIT License](LICENSE).
