# Spexgram Deploy

Docker Compose setup for running Spexgram (API, web, MySQL, the media server and Immich with its machine learning,
PostgreSQL and Valkey) on a single host, next to [spexregister-deploy][1] and [fgv-infra-deploy][2], which runs
Keycloak, the shared network `fgv-<DEPLOY_ENV>`, Umami, Mailpit (staging) and what serves the media hostname: Tailscale
Funnel on staging, the edge proxy on production.

Cloudflare and Tailscale are used on staging only. Production uses neither: its own reverse proxy serves `WEB_HOST`,
`API_HOST` and `MEDIA_HOST` (see *Production*).

```
Staging:
Browser ──https──▶ Cloudflare ──tunnel──▶ cloudflared ─┬─▶ spexgram-web:3000                        (WEB_HOST)
                                                       └─▶ spexgram-api:8080                        (API_HOST)
Browser ──https──▶ Tailscale Funnel ──▶ tailnet-spexgram-media (fgv-infra-deploy) ──▶ spexgram-media:80  (MEDIA_HOST)

spexgram-web ──▶ spexgram-api ──▶ spexgram-mysql
                 spexgram-api ──x-api-key──▶ immich-server:2283        (internal network "immich" only)
spexgram-media ──x-api-key (read only)──▶ immich-server:2283           (internal network "immich" only)
immich-server ──▶ immich-machine-learning, immich-postgres, immich-valkey  (internal network "immich-backend" only)
immich-machine-learning ──▶ Hugging Face                              (network "immich-models": model downloads)
spexgram-api ──▶ keycloak-server, spexipedia-api, mailpit/SMTP    (fgv network)
spexipedia-api ──▶ spexgram-api (publicItems, spexAlbums, /api/sync/notify)   (fgv network)
```

- The web goes through the Cloudflare Tunnel like Spexregister, and serves visitors without login too: what editors
  have made public. Uploads are tus chunks of at most 50 MB through the web, below the request limit of Cloudflare's
  free plan. The web calls the API on the shared network. The API's public hostname, `API_HOST`, serves the whole API
  (GraphQL under `/api/graphql`, uploads) and its documentation under `/docs`, like the other FGV applications' API
  hosts, so that other applications can use it; it requires a Keycloak token for everything but the public side and
  `/docs`. The web names the visitor's address to the API in `X-Client-IP`, for limiting visitors' reports, together
  with `API_CLIENT_IP_SECRET`, which `bin/init-secrets.sh` generates for both; the API ignores an address named
  without it, so callers of `API_HOST` can't pick their own.
- Photos and videos don't go through Cloudflare, whose CDN terms restrict serving video on the free plans. They come from
  `spexgram-media`: nginx, which checks the signed, expiring address (`media/default.conf.template`, nginx
  `secure_link`) and passes the request to Immich's matching endpoint with a read-only API key. Thumbnails and previews
  show the edits editors make in Spexgram (turned, mirrored, cropped); originals stay as uploaded. It caches thumbnails
  and previews by the address's asset and revision (`<asset>.<revision>` once a photo is edited, so an edited photo is
  never served from the old cache), passes byte ranges for videos, answers only `GET`, `HEAD` and `OPTIONS`, allows CORS only from
  `https://WEB_HOST`, and leaves the signature out of its log. It refuses to start with an empty signing key.
- An address the API has handed out stays valid until it expires, four hours after it was signed, and a browser may keep
  what it fetched for up to an hour more (`Cache-Control: private, max-age=3600`). Hiding an album or item, or a report
  that hides one, therefore takes effect at once in the pages, but links already handed out can work for up to about five
  hours. Rotating `API_MEDIA_SIGNING_KEY` cuts them all off at once.
- Immich transcodes every video (the API sets its policy to `all`); its browser version carries none of the original's
  metadata, such as the place and time it was filmed, and is what viewers play. Only viewers who may download originals
  can be played a video Immich has not transcoded. Transcoding costs CPU at upload time.
- Neither the edge proxy (no `log` directive in fgv-infra-deploy's `edge/Caddyfile`, so no access log) nor the web
  logs media addresses; nginx's error log can show a request line when Immich fails.
- Immich is pinned (`IMMICH_VERSION`) and on internal networks only: `immich` (the server, reached by `spexgram-api`
  and `spexgram-media`) and `immich-backend` (the server, PostgreSQL, Valkey and machine learning, which nothing else
  reaches). No Immich container publishes a port. Only the machine learning container is also on `immich-models`, a
  network with a route out, to download its models from Hugging Face; it publishes no port either. Immich's web
  interface is not exposed; admins reach it through an SSH tunnel, e.g.
  `ssh -L 2283:<immich-server's address on the immich network>:2283 host`.

## Files

| File                          | Purpose                                                                    |
|-------------------------------|----------------------------------------------------------------------------|
| `compose.yaml`                | `spexgram-mysql`, `spexgram-api`, `spexgram-web`, `spexgram-media`, `immich-server`, `immich-machine-learning`, `immich-postgres`, `immich-valkey` |
| `compose.tunnel.yaml`         | `cloudflared` connector for `WEB_HOST` and `API_HOST`, staging only        |
| `media/default.conf.template` | The media server's nginx configuration                                     |
| `staging.env.example`, `production.env.example` | Templates for `.env`                                     |
| `bin/init-secrets.sh`         | Generates secrets into `secrets/` and copies the client secrets from `fgv-infra-deploy` |
| `bin/backup-db.sh`            | Backs up Spexgram's and Immich's databases with restic, encrypted, keeping 14 days |
| `bin/backup-media.sh`         | Backs up Immich's originals and its own database dumps with restic        |

| `.env` variable | Image                                    | Source repo           |
|-----------------|------------------------------------------|-----------------------|
| `API_IMAGE`     | `bloomper/fgv-spexgram-server`           | `fgv-spexgram-server` |
| `WEB_IMAGE`     | `bloomper/fgv-spexgram-web`              | `fgv-spexgram-web`    |
| `IMMICH_VERSION`| `ghcr.io/immich-app/immich-server`, `immich-machine-learning` | Immich        |

## Immich's API keys

Immich makes an API key's secret itself and shows it only once, so the deployment cannot generate the keys. The API
creates them when it starts (and again if they are missing, invalid or have other permissions), each with only the
permissions it needs, and keeps them as files in `data/immich-keys/`, except `media.key`, which goes to
`data/immich-media-key/` so that `spexgram-media` never sees the other keys:

| File              | Permissions                                       | Used by                                   |
|-------------------|---------------------------------------------------|-------------------------------------------|
| `api.key`         | asset read, view, download, upload, update, delete; jobs; queues; server about and storage | `spexgram-api` |
| `media.key`       | `asset.read`, `asset.view`, `asset.download`      | `spexgram-media`, which mounts only `data/immich-media-key/` read-only and waits for the file at start |
| `bulk-import.key` | `asset.upload`                                    | Admins' bulk imports with Immich's command line tool (5.6 of the spec) |

The API also creates Immich's admin, Spexgram's system user, with the password in `secrets/API_IMMICH_ADMIN_PASSWORD`,
and turns off the storage template, face recognition, text recognition (OCR), Immich's own trash and its version
check, and picks the
multilingual CLIP model `IMMICH_CLIP_MODEL`. If a key is replaced, restart `spexgram-media` to read the new one:
`docker compose restart spexgram-media`.

A bulk import runs on the host against Immich on the internal network, e.g.
`docker run --rm --network fgv-spexgram-<DEPLOY_ENV>_immich -v /path/to/photos:/import ghcr.io/immich-app/immich-cli
upload --recursive /import` with `IMMICH_INSTANCE_URL=http://immich-server:2283/api` and `IMMICH_API_KEY` from
`data/immich-keys/bulk-import.key`. The API lists the new items as unsorted within minutes.

## 1. Host

- `fgv-infra-deploy` running with a realm that has the `fgv-spexgram` and `fgv-spexgram-service` clients. Its `.env`
  names this deployment's `WEB_HOST` as `SPEXGRAM_WEB_HOST`. On staging, its tailnet containers (`compose.tailnet.yaml`)
  run; on production, its edge proxy (`compose.edge.yaml`, whose `.env` names `MEDIA_HOST` as `SPEXGRAM_MEDIA_HOST`) or
  production's own reverse proxy.
- `fgv-spexipedia-deploy` running: Spexgram reads spex from Spexipedia and follows its change feed. Its sample data adds
  Spexgram as a recipient of change notices; in production an admin adds it under *Administration → Mottagare av
  ändringar* (`fgv-spexgram-service`, `http://spexgram-api:8080/api/sync/notify`).
- `fgv-infra-deploy`'s `bin/seed-users.sh` run, for the sample users and their roles.
- Disk for the archive: a photo is 3–10 MB plus about 10 % for Immich's thumbnails and previews.
- Memory for Immich's machine learning: a few GB for the multilingual search model (`IMMICH_ML_MEMORY`, `IMMICH_ML_CPUS`),
  which it downloads from Hugging Face on first use and keeps in the volume `immich_model_cache`. The text half of the
  model is loaded when the container starts and stays in memory, so searches don't wait for it to load; right after a
  start, search by content may fail until the log says the textual model is loaded.

## 2. Cloudflare (staging only)

1. Create a tunnel (Networking → Tunnels → *Create a tunnel* → Cloudflared), e.g. `fgv-spexgram-staging`, and copy
   its token.
2. On the tunnel's **Routes** tab, add a published application for each row below, without a path:

   | Hostname     | Service URL                 |
   |--------------|-----------------------------|
   | `WEB_HOST`   | `http://spexgram-web:3000`  |
   | `API_HOST`   | `http://spexgram-api:8080`  |

3. Don't restrict `WEB_HOST` with Cloudflare Access: Spexgram has a public side. Leave `API_HOST` open too: API
   clients can't complete an Access login, and the API already requires a Keycloak token for everything but the
   public side.

`MEDIA_HOST` is not on Cloudflare: it is the Funnel name of `tailnet-spexgram-media`, e.g.
`spexgram-media-staging.tail1234.ts.net` (see *Tailnet* in `fgv-infra-deploy`). Its addresses are signed and expire.

## Turnstile

Visitors' reports are checked with Cloudflare Turnstile, on production too (Turnstile needs no other Cloudflare
service). Staging uses Cloudflare's test keys, which always pass. For production, create a widget for `WEB_HOST`
(Turnstile → *Add widget*), put its site key in `TURNSTILE_SITE_KEY` and its secret in
`secrets/API_TURNSTILE_SECRET_KEY`; without them visitors can't report.

## 3. Checkout and configuration

```shell
git clone https://github.com/bloomper/fgv-spexgram-deploy.git
cd fgv-spexgram-deploy

cp staging.env.example .env          # set the hostnames
bin/init-secrets.sh                  # copies the client secrets from ../fgv-infra-deploy
nano secrets/cloudflared.env         # staging only: TUNNEL_TOKEN=<token from step 2>
mkdir -p data/api/log_data data/uploads data/immich-keys data/immich-media-key data/immich data/imports
sudo chown -R 1000:1000 data/api data/uploads data/immich-keys data/immich-media-key
docker compose up -d
```

`bin/init-secrets.sh` looks for `fgv-infra-deploy` next to this checkout, or one level further up when the repos are
grouped per application; set `INFRA_DEPLOY` to its path if it is elsewhere.

| Variable                          | Purpose                                                                      |
|-----------------------------------|------------------------------------------------------------------------------|
| `WEB_HOST`                        | Spexgram's address                                                           |
| `API_HOST`                        | Public address of the API: GraphQL, uploads and `/docs`                      |
| `MEDIA_HOST`                      | The media hostname: on staging the Funnel name of `tailnet-spexgram-media`   |
| `KEYCLOAK_HOST`, `KEYCLOAK_REALM` | Keycloak's public address and realm                                          |
| `IMMICH_VERSION`                  | The pinned Immich release                                                    |
| `IMMICH_CLIP_MODEL`               | The multilingual model for search by content                                 |
| `IMMICH_ML_CPUS`, `IMMICH_ML_MEMORY` | Limits for Immich's machine learning                                      |
| `IMMICH_SERVER_CPUS`              | CPUs Immich's server may use, mostly for transcoding videos                  |
| `MAX_UPLOAD_SIZE`                 | The largest upload the deployment accepts; admins can lower it in the web    |
| `MEDIA_CACHE_SIZE`                | The media server's cache of thumbnails and previews                          |
| `SPEXIPEDIA_GRAPHQL_URL`          | Spexipedia's GraphQL endpoint on the shared network: spex and the change feed |
| `SPEXREGISTER_GRAPHQL_URL`        | Spexregister's GraphQL endpoint on the shared network (default `http://spexregister-api:8080/api/graphql`), asked with `fgv-spexgram-service`'s role `MEDIA` which spex a member was active in, for albums for participants; empty shows those albums to editors only |
| `SPEXREGISTER_WEB_URL`, `REVIVAL_WEB_URL`, `SPEXIFY_WEB_URL`, `SPEXFLIX_WEB_URL`, `SPEXIPEDIA_WEB_URL`, `ARCHIVE_WEB_URL` | The other applications, for links and the application switcher |
| `TURNSTILE_SITE_KEY`              | Cloudflare Turnstile's site key, for visitors' reports (`NEXT_PUBLIC_TURNSTILE_SITE_KEY` in the web) |
| `SMTP_*`, `MAIL_FROM`             | The mail server for notifications to editors, reporters and contributors     |
| `MEDIA_DIR`                       | The host's folder for Immich's library (default `./data/immich`); see *Media on another disk* |
| `API_IMPORT_SAMPLE_DATA`          | `true` on staging only: replaces all data, Immich's assets included, at every start |
| `API_SAMPLE_DATA_SIZE`            | `small` (about 15 albums, 300 items) or `large` (about 300 albums, 20,000 items) |
| `SUPPORT_EMAIL`, `FEEDBACK_EMAIL` | Shown on the Support and About pages                                         |
| `UMAMI_WEBSITE_ID`                | Umami website for `WEB_HOST`; without it the web sends no statistics         |

| Secret                            | Purpose                                                                      |
|-----------------------------------|------------------------------------------------------------------------------|
| `MYSQL_ROOT_PASSWORD`, `MYSQL_USER_PASSWORD` | Spexgram's database                                               |
| `API_MEDIA_SIGNING_KEY`           | Shared by the API, which signs media addresses, and `spexgram-media`, which checks them. Changing it invalidates every address handed out, which only makes open pages ask for new ones |
| `IMMICH_DB_PASSWORD`              | Immich's PostgreSQL                                                          |
| `API_IMMICH_ADMIN_PASSWORD`       | Immich's admin, which the API creates; also for logging in to Immich's web interface through the SSH tunnel |
| `API_TURNSTILE_SECRET_KEY`        | Cloudflare Turnstile's secret                                                |
| `KEYCLOAK_CLIENT_SECRET`, `KEYCLOAK_SERVICE_CLIENT_SECRET` | `fgv-spexgram` (the web) and `fgv-spexgram-service` (Spexregister, editors' email addresses) |
| `SMTP_PASSWORD`                   | The mail server's password, when `SMTP_AUTH=true`                            |
| `WEB_AUTH_SECRET`                 | The web's session secret                                                     |

For visitor statistics, run `bin/configure-umami.sh` in `fgv-infra-deploy` (see *Umami* in its README), which adds a
website `SPEXGRAM_NAME` for `SPEXGRAM_WEB_HOST`; put its ID in `UMAMI_WEBSITE_ID`.

## Storage

`data/immich/` is the default of `MEDIA_DIR`.

| Folder                  | Content                                                      | Back up |
|-------------------------|--------------------------------------------------------------|---------|
| `data/immich/upload/`, `data/immich/library/` | Originals                              | Yes, `bin/backup-media.sh` |
| `data/immich/thumbs/`, `data/immich/encoded-video/` | Thumbnails, previews, transcoded videos | No; Immich makes them again |
| `data/immich/backups/`  | Immich's own nightly database dumps                          | Yes, `bin/backup-media.sh` |
| `data/immich-keys/`     | Immich's API keys, created by the API                        | No; the API makes new ones |
| `data/immich-media-key/` | `spexgram-media`'s read-only Immich key, created by the API | No; the API makes a new one |
| `data/uploads/`         | Unfinished uploads to Spexgram, deleted after 24 hours       | No      |

### Media on another disk

`MEDIA_DIR` in `.env` moves Immich's library to another disk or a network share, e.g. `MEDIA_DIR=/mnt/media/fgv/spexgram`.
Without it they lie in `data/immich/`. The databases, uploads in progress, Immich's API keys, imports and logs stay on the local disk;
databases don't belong on a network share.

```shell
sudo mkdir -p /mnt/media/fgv/spexgram
```

Immich's container writes as root, so an NFS share must not map root to a user without write access.

Use a folder below the mount point, not the mount point itself. Docker doesn't create a missing `MEDIA_DIR`, so the
containers fail to start when the disk isn't mounted instead of writing to the local disk. Docker doesn't try again by
itself, so let it wait for the mount when the host starts, with `sudo systemctl edit docker`:

```ini
[Unit]
RequiresMountsFor=/mnt/media
```

To move an existing deployment: `docker compose down`, copy with `sudo rsync -aH data/immich/ <MEDIA_DIR>/`, set
`MEDIA_DIR`, and `docker compose up -d`. Delete the old folder when everything works.

## First start

The API creates its tables and sets Immich up; on staging (`API_IMPORT_SAMPLE_DATA=true`) it then replaces all data
with sample data built on Spexipedia's sample spex, uploads the generated photos and videos to Immich and waits for
them to be processed; see *Sample data* in `fgv-spexgram-server`'s getting started guide for the users, which are
`fgv-infra-deploy`'s. The applications' sample imports don't depend on each other's, so they start in any order after
Spexipedia.

## Updating

```shell
git pull
docker compose pull
docker compose up -d
docker compose up -d --force-recreate spexgram-media   # when media/default.conf.template changed
```

`spexgram-media`'s nginx renders `media/default.conf.template` only when its container starts, and `docker compose up
-d` does not recreate a container for a changed file it mounts: after a pull that changes the template, recreate it, or
the media server goes on with the old configuration (`git diff --stat HEAD@{1} -- media/` says whether the pull did).

### Upgrading Immich's PostgreSQL

`immich-postgres` runs PostgreSQL 19. A host whose database is still PostgreSQL 14 needs the image's `-upgrade` variant
once. Without it `immich-postgres` refuses to start ("Found PostgreSQL 14 ...") and leaves the data as it is.

```shell
bin/backup-db.sh                                       # while the old version still runs
git pull                                               # and set IMMICH_VERSION in .env
docker compose pull
docker compose stop immich-server
IMMICH_POSTGRES_IMAGE=ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade@sha256:2f889bba4bae8f4dea738d6211339cd062a9ff59793d8eeafc820e2874c4d5ed \
  docker compose up -d --wait immich-postgres
docker compose logs immich-postgres | grep major-upgrade   # "Major upgrade 14 -> 19 complete"
docker compose up -d                                   # PostgreSQL 19 without -upgrade, and Immich
docker compose up -d --force-recreate spexgram-media   # when media/default.conf.template changed
```

Immich then builds its search indexes again, which its log shows (`Reindexed clip_index`), so its first start takes
longer. The old database stays in the volume as `14.bak`, so the disk needs room for both; delete it once everything
works. To go back to it, and lose what Immich has stored since: stop and remove `immich-server` and `immich-postgres`,
delete `19` in the volume `immich_postgres_data`, move the contents of `14.bak` to the volume's root, and check out the
previous version of this repository with the previous `IMMICH_VERSION`.

## Memory

Every application shares the host, so the Java processes have memory limits and MySQL is kept small. The API's Java heap
is half of its memory limit and uses the serial garbage collector, which suits small heaps and gives memory back. An
`OutOfMemoryError` ends the process and Docker starts it again, so look for restarts (`docker compose ps`) and raise the
limit if they happen. Immich's machine learning has its own limit, `IMMICH_ML_MEMORY`. MySQL runs without the
Performance Schema and the binary log (backups use `mysqldump`), which halves its memory.

| Variable | Default | Purpose |
|---|---|---|
| `API_MEMORY` | `768m` | The API's memory limit |
| `MYSQL_BUFFER_POOL_SIZE` | `128M` | InnoDB's buffer pool; raise it when the database outgrows it |

## Backups

`bin/backup-db.sh` and `bin/backup-media.sh` back up to restic, which encrypts everything. Schedule both nightly in cron as
`fgv-infra-deploy`'s *Backups with restic* describes, which also covers the repository and its password. `BACKUP_KEEP_DAYS` sets how
many days of database backups to keep (default 14). To restore the latest dump:

```shell
restic dump --tag spexgram-db --path /spexgram-mysql.sql latest spexgram-mysql.sql | docker compose exec -T spexgram-mysql \
  sh -c 'MYSQL_PWD=$(cat /run/secrets/MYSQL_ROOT_PASSWORD) mysql -uroot "$MYSQL_DATABASE"'
restic dump --tag spexgram-db --path /immich-postgres.sql latest immich-postgres.sql | docker compose exec -T immich-postgres \
  psql -q -U immich immich
```

## Production

- `.env` from `production.env.example`: `DEPLOY_ENV=production` (the API then refuses sample data),
  `API_IMPORT_SAMPLE_DATA=false`, and images pinned to release versions.
- No Cloudflare: `COMPOSE_FILE` leaves out `compose.tunnel.yaml`. Production's own reverse proxy terminates TLS and
  forwards `WEB_HOST` to `spexgram-web:3000` (tus chunks of up to 50 MB), `API_HOST` to `spexgram-api:8080` (tus
  chunks of up to 50 MB) and `MEDIA_HOST` to `spexgram-media:80` (GET, HEAD and OPTIONS only), as
  `fgv-infra-deploy`'s *Edge proxy* describes.
- Turnstile's production keys (see *Turnstile*).
- `bin/backup-db.sh` and `bin/backup-media.sh` in cron (see *Backups*).
- Upgrading Immich: run `fgv-spexgram-server`'s integration tests against the new version first (its `IMMICH_VERSION`
  and the checked-in OpenAPI document), then change `IMMICH_VERSION` here.

## Troubleshooting

| Symptom                                           | Cause                                                                       |
|---------------------------------------------------|-----------------------------------------------------------------------------|
| Images show placeholders; `MEDIA_HOST` answers 403 | `API_MEDIA_SIGNING_KEY` differs between the API and `spexgram-media`, or the clocks differ |
| `MEDIA_HOST` answers 410                          | The page has been open more than four hours; reloading it gets new addresses |
| `MEDIA_HOST` answers 404 for a valid address      | Immich has not made the thumbnail yet, or `media.key` is stale: `docker compose restart spexgram-media` |
| The photo editor shows no photo; edited photos look unedited or show placeholders | `spexgram-media` runs an old configuration: `docker compose up -d --force-recreate spexgram-media` (see *Updating*) |
| `spexgram-media` keeps logging "waiting for spexgram-api to create media.key" | The API cannot reach or set up Immich; see its log |
| Search by content finds nothing                   | `immich-machine-learning` can't download its model (see its log): the host needs a route out to Hugging Face |
| Items stay "processing"                           | Immich's queues are stuck; see *Immich* under *Admin* in the web            |
| Visitors' reports fail                            | `API_TURNSTILE_SECRET_KEY` doesn't match `TURNSTILE_SITE_KEY`, or Cloudflare can't be reached |
| Login fails with "Invalid parameter: redirect_uri" | `SPEXGRAM_WEB_HOST` in `fgv-infra-deploy` doesn't match `WEB_HOST`         |

[1]: https://github.com/bloomper/spexregister-deploy
[2]: https://github.com/bloomper/fgv-infra-deploy
