# Troubleshooting

Run commands from the install folder unless a section says otherwise:

- Linux: `cd ~/immich`
- Windows: `cd $env:USERPROFILE\immich`

If you used `IMMICH_INSTALL_DIR`, use that folder instead. Never share `.env` or paste it into an issue: it contains `DB_PASSWORD`.

> [!WARNING]
> Never run `docker compose down -v` as a troubleshooting step. It deletes named volumes, and on Windows that deletes the Immich database. Use `docker compose stop` or `docker compose restart` to restart services.

## Installer preflight errors

### "Docker CLI was not found"

Docker is not installed or is not on `PATH`.

- Linux: install Docker Engine and the Compose v2 plugin from Docker's official instructions for your distribution.
- Windows: install Docker Desktop and make sure it is using Linux containers and the WSL 2 backend. Open a new PowerShell window after installing so `PATH` is refreshed.

### "Docker daemon is not reachable" or "Cannot connect to the Docker daemon"

The Docker service or Docker Desktop is not running.

- Linux: start Docker (`sudo systemctl start docker`) and check `docker info` as your normal user.
- Windows: start Docker Desktop and wait until it says the engine is running. Then run `docker info`.

### "Docker Compose ... is too old" or "docker compose plugin is not available"

This installer needs Docker Compose **2.24.4 or newer** because the generated override uses `!override` to replace the official port and Windows database mount. Distro packages are sometimes older than Docker's own Compose plugin.

Check the version:

```bash
docker compose version
```

- Linux: install or update the `docker-compose-plugin` from Docker's repository, or update Docker Desktop if you use it.
- Windows: update Docker Desktop. Restart Docker Desktop after updating.

The official compose file in Immich's release is left untouched; do not edit it to work around an old Compose version.

### "permission denied" while connecting to Docker on Linux

Check as your normal user:

```bash
docker info
```

If it fails with a permission error, add your user to the `docker` group, then log out and back in (or reboot):

```bash
sudo usermod -aG docker "$USER"
```

Do not run the whole installer with `sudo` as a workaround. That can put files under `/root/immich` with root ownership. If you already did, check where the files went, remove the accidental root-owned install only after confirming it has no data you need, and run the installer again as your normal user.

### "At least 6 GB of RAM is required"

Immich needs at least 6 GB of RAM. Close other workloads, add memory, or install on a machine with more RAM. On Windows with WSL 2, Docker Desktop shares memory with the WSL 2 VM; the host must still have enough physical memory. Increasing WSL memory in `%USERPROFILE%\.wslconfig` does not create RAM that the host does not have.

### "less than 20 GiB free"

This is a warning, not a refusal. Immich needs room for photos, database growth, and image upgrades. Free space or choose a library path on a larger local disk. If your disk is nearly full, stop and make room before uploading a large library.

### "Web port ... is already in use"

Find the process using the port, then stop it or choose another port during `--reconfigure` / `-Reconfigure`.

Linux:

```bash
ss -ltnp | grep ':2283'
```

If you do not see the process, run it with `sudo`. Windows PowerShell:

```powershell
Get-NetTCPConnection -LocalPort 2283 -State Listen |
    Select-Object LocalAddress, LocalPort, OwningProcess
Get-Process -Id <OwningProcess>
```

Then choose a different port:

```bash
./linux/install.sh --reconfigure
```

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Reconfigure
```

During reconfigure, keeping the current port is allowed even though Immich is using it. A newly typed port must be free. Non-interactive mode fails instead of picking another port.

### "Library path exists and is not a directory", "not writable", or "symbolic link"

The target must be a directory (or a new directory that can be created under a writable parent), not a regular file, symlink, `/`, the install folder, or a parent of the install folder. Choose a normal folder. The library and database paths must also not overlap.

If you are migrating an existing library, stop the containers first, move the files, update the path with `--reconfigure` / `-Reconfigure`, and start again. Reconfigure changes the path in `.env`; it does not move files.

### "Network filesystems are not supported for Database path"

Postgres is not supported on NFS, SMB/CIFS, SSHFS, DAV, S3, Gluster, Ceph, 9p, or ordinary UNC network shares. Choose a path on a local disk.

On Windows you may see "Windows database storage must be the Docker named volume ...". The safe choices are:

- The default Docker named volume `immich_postgres` (recommended).
- A path inside WSL 2 using the UNC form `\\wsl$\<Distro>\home\<user>\immich\postgres` or `\\wsl.localhost\<Distro>\...`.

Drive-letter paths such as `C:\immich\postgres`, relative paths such as `.\postgres`, and other UNC paths are refused because they put Postgres on NTFS or a network share. To use a WSL path, the path must have at least one folder below the distro, the distro must exist, and WSL integration must be working. If in doubt, accept the named volume default and back up with [backup.md](backup.md).

### Wrong or generic timezone

On Windows, Immich containers use IANA timezone names, while Windows uses names such as `W. Europe Standard Time`. The installer maps Windows names with a bundled table and falls back to `Etc/UTC` if it does not recognize one. For example, several Central European countries share one Windows zone, so the mapped IANA city may not be the one you expect.

Run reconfigure and enter the IANA name you want, such as `Europe/Stockholm` or `Etc/UTC` (reconfigure keeps the installed Immich version; it only changes settings):

```bash
./linux/install.sh --reconfigure
```

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Reconfigure
```

## Existing install and `.env` problems

### "Existing install found ... (.env exists)"

The installer will not overwrite an existing install. Use one of these instead:

- Change settings: `./linux/install.sh --reconfigure` or `.\windows\install.ps1 -Reconfigure`.
- Update Immich: `./linux/update.sh` or `.\windows\update.ps1`.
- Stop and remove containers: the uninstall scripts, which keep data by default.

### "No existing install found ... (missing .env)"

You ran `--reconfigure`, `update`, or `uninstall` before a successful install, or `IMMICH_INSTALL_DIR` points somewhere else. Check the folder and run the installer first.

### "existing database data found ... without .env"

The installer found an existing `postgres` folder or the `immich_postgres` Docker volume but no `.env`. It refuses to generate a new password because a new password would not match the existing database.

Restore your `.env` backup into the install folder (Linux: `~/immich/.env`, Windows: `%USERPROFILE%\immich\.env`) and run again, or choose a different install folder if you intended a fresh install. Do not delete the database just to get past this message without a verified backup.

### "No DB_PASSWORD" or the database rejects the password

`.env` holds the password that matches the database. Do not edit `DB_PASSWORD` in `.env` by hand: changing the file does not change the password inside Postgres, and update/reconfigure intentionally never replace it. Restore the matching `.env` backup.

If you changed `DB_PASSWORD` manually and lost access, restore both the database backup and its matching `.env` from [backup.md](backup.md), or follow Immich's official database recovery guidance.

### Update or download failed

If the updater cannot download or validate the official files, it leaves the existing compose and `.env` files unchanged. Check your internet connection and that `config/immich-version.conf` contains an exact `vX.Y.Z` release tag. Then run the update again. Nothing is deleted by a failed update.

Reconfigure does not change the installed Immich version; use the update script when you want the version from the pinned config.

## Containers and Immich behavior

### Check status and logs

From the install folder:

```bash
docker compose ps
docker compose logs -f immich-server immich-machine-learning database
```

Press Ctrl+C to leave the log follow. The database can take a little time to become healthy on first start. Wait for it before assuming the install failed.

### Restart services safely

```bash
docker compose restart
```

Or stop and start without removing anything:

```bash
docker compose stop
docker compose start
```

Never use `docker compose down -v`. If you need to apply changed settings after editing through reconfigure, the scripts already run the right Compose commands; manual restarts are usually unnecessary.

### "port is already allocated" after a manual change

Another container or program is using the published port. Stop that program or use `--reconfigure` / `-Reconfigure` to pick a free port. Do not remove volumes to solve a port conflict.

### I cannot open Immich from my phone or another computer

That is expected by default. The installer publishes Immich to `127.0.0.1` only. Follow [remote-access.md](remote-access.md) to use Tailscale Serve. Do not forward port `2283` in your router.

## Uninstall and data deletion

- `--non-interactive` / `-NonInteractive` and `--dry-run` / `-DryRun` never delete data.
- Interactive uninstall removes containers and the Compose network, then keeps your data unless you type exactly `DELETE` (uppercase).
- If you type `DELETE`, the uninstaller validates the paths from `.env` first. An unsafe path (for example `/`, a drive root, the install folder, or one of its parents) aborts before Docker is called or files are removed.
- If `docker compose down` fails, the uninstaller does not delete files.
- Back up first. See [backup.md](backup.md).

## Getting more help

- Immich documentation: <https://docs.immich.app/>
- Immich Docker Compose install guide: <https://docs.immich.app/install/docker-compose>
- For this project, include your operating system, Docker and Compose versions, the failing command, and the relevant log lines. Remove or redact `.env`, passwords, tokens, personal paths, and photo names before posting.
