#!/usr/bin/env bash
# Copies the files that cannot be recreated to off-host storage with restic: Immich's originals (library/ and upload/),
# its profile images and its own database dumps (backups/). Thumbnails, previews and transcoded videos (thumbs/,
# encoded-video/) are made again by Immich and are left out.
# RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE must be set, e.g. in the environment of the cron job.
set -euo pipefail

cd "$(dirname "$0")/.."
: "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY}"
: "${RESTIC_PASSWORD_FILE:?set RESTIC_PASSWORD_FILE}"

# The media folder: from the environment or .env, as in compose.yaml
MEDIA_DIR=${MEDIA_DIR:-$(sed -n 's/^MEDIA_DIR=//p' .env 2>/dev/null | tail -n 1 || true)}
MEDIA_DIR=${MEDIA_DIR:-./data/immich}

folders=()
for folder in library upload profile backups; do
  if [[ -d $MEDIA_DIR/$folder ]]; then
    folders+=("$MEDIA_DIR/$folder")
  fi
done
restic backup --retry-lock 30m --tag spexgram "${folders[@]}"
restic forget --retry-lock 30m --tag spexgram --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune
