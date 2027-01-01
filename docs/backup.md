# Backing Up and Restoring Immich

> [!WARNING]
> Never run `docker compose down -v` for a backup, restore, update, or restart. The `-v` flag deletes named volumes; on Windows that is where the database lives. The commands below stop containers, not volumes.

A backup is only useful if you can restore it. Keep the steps below together, and test a restore on a spare machine or a second install folder before you need it.

## What to back up

Back up these three things **as a set**:

1. **`.env`** — your settings, paths, timezone, pinned version, and the `DB_PASSWORD` needed to reconnect the database.
2. **Your library** — uploaded photos and videos. The default is `library` inside the install folder; check `UPLOAD_LOCATION` in `.env` if you changed it.
3. **A database dump** — a SQL dump made with `pg_dumpall`, or a cold copy of a stopped database directory. Do not copy live database files while Postgres is writing to them.

The generated `docker-compose.yml` and `docker-compose.override.yml` can be recreated by reinstalling, but backing them up costs almost nothing.

Default locations:

| What | Linux | Windows |
| --- | --- | --- |
| Install folder | `~/immich` | `%USERPROFILE%\immich` |
| `.env` | `~/immich/.env` | `%USERPROFILE%\immich\.env` |
| Library | `~/immich/library` | `%USERPROFILE%\immich\library` |
| Database | `~/immich/postgres` (bind mount) | Named volume `immich_postgres` |

If you set `IMMICH_INSTALL_DIR`, use that folder instead. The examples below assume the defaults; replace `library` or the database path if you customised them.

## Linux backup

This stops the two application containers so no new uploads or database writes arrive, dumps Postgres, copies the library and `.env`, and starts Immich again.

```bash
set -euo pipefail
umask 077

cd ~/immich
backup="$HOME/immich-backups/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$backup"

docker compose stop immich-server immich-machine-learning
docker exec immich_postgres pg_dumpall --clean --if-exists --username=postgres > "$backup/immich-db.sql"
cp .env "$backup/env"
tar -C . -czf "$backup/library.tar.gz" library
docker compose start

ls -lh "$backup"
```

If any command fails, run `cd ~/immich && docker compose start` before investigating. The backup is not complete until all three files exist and the SQL dump is non-empty.

For a large library, replace `tar` with a resumable copy to another disk, for example `rsync -a --partial /path/to/library/ /mnt/backup/library/`. Do not run `docker compose down -v` to "make the copy safer"; `stop` is enough.

## Windows backup

Windows PowerShell 5.1 writes `>` redirection as UTF-16 with a BOM. The database dump must be raw bytes, so the dump and restore commands below use `cmd /c` for redirection. The library lives on NTFS and can be copied with `robocopy`; the database lives in the `immich_postgres` Docker named volume, so a SQL dump is required.

```powershell
$ErrorActionPreference = 'Stop'
$install = Join-Path $env:USERPROFILE 'immich'
$backup = Join-Path $env:USERPROFILE ('immich-backups\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Force -Path $backup | Out-Null

Set-Location -LiteralPath $install
docker compose stop immich-server immich-machine-learning
try {
    $dump = Join-Path $backup 'immich-db.sql'
    cmd /c "docker exec immich_postgres pg_dumpall --clean --if-exists --username=postgres > `"$dump`""
    if ($LASTEXITCODE -ne 0) { throw 'Database dump failed.' }

    Copy-Item -LiteralPath (Join-Path $install '.env') -Destination (Join-Path $backup 'env')
    robocopy (Join-Path $install 'library') (Join-Path $backup 'library') /E /R:2 /W:2
    if ($LASTEXITCODE -ge 8) { throw "Library copy failed with robocopy exit code $LASTEXITCODE." }
}
finally {
    docker compose start
}

Get-ChildItem -LiteralPath $backup
```

Robocopy exit codes 0 through 7 mean success (files were copied or already matched); 8 and above mean failure. The database dump must be a raw-byte file, not a PowerShell-encoded text file.

If you changed `UPLOAD_LOCATION` to a custom folder, use that folder as the robocopy source.

## Check the backup before you rely on it

- `.env` (saved as `env` in the examples) exists and is readable only by you.
- The library backup contains recent photos and videos.
- `immich-db.sql` is non-empty and begins with a PostgreSQL dump header. On Linux: `head -n 5 "$backup/immich-db.sql"`.
- Copy the backup to a different disk or another machine. A backup on the same failing disk does not protect you.

## Restore on Linux

The SQL dump was made with `--clean --if-exists`, so restoring it replaces the Immich database objects. If you are unsure, restore to a spare install folder or test machine first.

```bash
set -euo pipefail
BACKUP="$HOME/immich-backups/YYYYMMDD-HHMMSS"

cd ~/immich
docker compose stop immich-server immich-machine-learning
docker compose up -d database

tar -C . -xzf "$BACKUP/library.tar.gz"
cp "$BACKUP/env" .env
chmod 600 .env

docker exec -i immich_postgres psql --username=postgres --dbname=postgres < "$BACKUP/immich-db.sql"
docker compose up -d
```

If the backup was taken on another machine, make sure the paths inside `.env` match this install before starting Immich. If you restore to a different install folder, edit `UPLOAD_LOCATION` and `DB_DATA_LOCATION` in `.env` to match where you placed the restored files.

To restore from a **cold copy** of the `postgres` directory instead of SQL, stop all Immich containers first, replace the contents of the `postgres` directory with the backup copy, keep the matching `.env`, then run `docker compose up -d`. Never mix a database directory from one install with a different `.env` password.

## Restore on Windows

```powershell
$ErrorActionPreference = 'Stop'
$install = Join-Path $env:USERPROFILE 'immich'
$backup = 'C:\path\to\immich-backups\YYYYMMDD-HHMMSS'

Set-Location -LiteralPath $install
docker compose stop immich-server immich-machine-learning
docker compose up -d database

robocopy (Join-Path $backup 'library') (Join-Path $install 'library') /E /R:2 /W:2
if ($LASTEXITCODE -ge 8) { throw "Library restore failed with robocopy exit code $LASTEXITCODE." }

Copy-Item -LiteralPath (Join-Path $backup 'env') -Destination (Join-Path $install '.env') -Force
$dump = Join-Path $backup 'immich-db.sql'
cmd /c "docker exec -i immich_postgres psql --username=postgres --dbname=postgres < `"$dump`""
if ($LASTEXITCODE -ne 0) { throw 'Database restore failed.' }

docker compose up -d
```

The database is inside the `immich_postgres` named volume, so there is no database folder to copy on Windows. Restoring the SQL dump into the volume is the supported path. If the current volume is damaged, restore into a fresh install/volume rather than deleting data until you have confirmed the dump is good.

## After restoring

1. Run `docker compose ps` and wait until the containers are healthy.
2. Open `http://localhost:2283` (or your configured port) and sign in.
3. Check recent photos, album counts, and a downloaded original.
4. If something fails, inspect logs with `docker compose logs -f immich-server database`. Do not "fix" it with `docker compose down -v`.
5. Take a fresh backup after the restore succeeds.

These commands follow the container and database layout created by this installer. They were not exercised against a live Docker daemon in this repository's local test environment, so test the restore path before depending on it.
