#!/usr/bin/env bash
# Backs up the databases to off-host storage with restic, encrypted. The dump goes straight into restic, so it is never on
# disk in readable form, and a dump that fails makes no snapshot. Snapshots older than BACKUP_KEEP_DAYS (14) are removed.
# Immich also keeps nightly dumps of its own in MEDIA_DIR/backups, which bin/backup-media.sh backs up.
# RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE must be set, e.g. in the crontab. Needs restic 0.17 or later.
set -euo pipefail

cd "$(dirname "$0")/.."
: "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY}"
: "${RESTIC_PASSWORD_FILE:?set RESTIC_PASSWORD_FILE}"

# backup <file name in the snapshot> <command that writes the dump>
backup() {
  local file=$1
  shift
  restic backup --retry-lock 30m --tag spexgram-db --stdin-filename "$file" --stdin-from-command -- "$@"
}

backup spexgram-mysql.sql docker compose exec -T spexgram-mysql sh -c \
  'MYSQL_PWD=$(cat /run/secrets/MYSQL_ROOT_PASSWORD) exec mysqldump -uroot --single-transaction --routines --triggers --events --default-character-set=utf8mb4 "$MYSQL_DATABASE"'
backup immich-postgres.sql docker compose exec -T immich-postgres pg_dump --clean --if-exists -U immich immich

restic forget --retry-lock 30m --tag spexgram-db --keep-within "${BACKUP_KEEP_DAYS:-14}d" --prune
