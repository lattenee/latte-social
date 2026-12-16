# Infrastructure

Current deployment target: VPS `hgsg` (cloud.hgsg.vn, 103.221.222.52).

## Layout on the VPS

```
~/latte/
├── infrastructure/compose/postiz/   ← gitroomhq/postiz-docker-compose clone
│   ├── latte.override.yaml          ← env + resource caps (secrets NOT in repo)
│   └── wait-for-deps.js             ← copy of infrastructure/compose/wait-for-deps.js
├── runtime/scripts/postiz-selfheal.sh ← copy of infrastructure/scripts/postiz-selfheal.sh
├── runtime/monitor/postiz-selfheal.log
├── runtime/nginx/                   ← (unused; nginx lives in /opt/company)
└── backups/
```

## Stack

- Postiz app + postgres + redis + temporal stack via docker compose project `latte`
- Compose cmd: `docker compose -f docker-compose.yaml -f latte.override.yaml -p latte up -d`
- Resource caps: postiz 3G/2cpu, postgres 1G, redis 512M, temporal 1G, ES 640M — keeps the shared box safe for the ERP workload.

## Upgrading Postiz

The VPS runs this fork's image `ghcr.io/lattenee/latte-social:<full-sha>`, built by `.github/workflows/publish-container.yml` on every push to `master` (also tagged `:master`). It is pinned by full SHA in `latte.override.yaml` (`image:`). The last upstream-only image, `ghcr.io/gitroomhq/postiz-app:v2.26.4`, is still on the box as a fallback.

To take a new upstream release:

1. Read the release notes for every version in between (`gh release list -R gitroomhq/postiz-app`), especially "Upgrade notes" (schema, env vars, workflows).
2. `git fetch upstream --tags && git merge v<ver>` on `master`; regenerate the lockfile with `pnpm install --lockfile-only` if it conflicts. Then `pnpm install && pnpm run build` and `npx jest --config jest.unit.config.js` must pass.
3. Push `master` and wait for "Publish container image" to go green.
4. On the VPS, back up: `docker exec postiz-postgres pg_dump -U postiz-user -d postiz-db-local | gzip > ~/latte/backups/postiz-db-pre-<ver>-<date>.sql.gz`
5. `docker pull` the new SHA tag, check its CMD is still `nginx && pnpm run pm2` (the override `command` copies it), bump `image:` in `latte.override.yaml`, then `up -d postiz`. The schema is pushed on start.
6. Rollback: put the previous tag back in `image:` and restore the dump if the schema changed incompatibly.

## Reboot resilience

On boot dockerd starts every `restart: always` container at once and ignores `depends_on`. The postiz backend connects to Temporal once at startup and never retries, so after the 2026-12-06 and 2026-12-11 reboots it sat dead while pm2 said "online" and every `/api` call returned 502. Two layers prevent this:

- `wait-for-deps.js` is mounted into `postiz` and runs before `pnpm run pm2` (override `command`). It blocks until postgres and redis accept TCP and Temporal answers `listSearchAttributes`, the same call the backend makes at boot. It exits 1 after 10 min so `restart: always` retries.
- The override healthcheck probes both `/` and `/api/`, so a dead backend makes the container `unhealthy`. `postiz-selfheal.sh` runs from the `latte` crontab (`@reboot` + every 5 min) and `docker restart`s an unhealthy `postiz`, with a 15 min cooldown. Do not use `pm2 restart` inside the container: it orphans node children that keep ports 3000/3002.

## Ingress

- `social.lattene.com` → 103.221.222.52 (moved from `social.lattee.me` on 2026-11-27; `lattee.me` is now parked elsewhere), TLS via Let's Encrypt (certbot webroot in `/opt/company/infrastructure/secrets/certs`, auto-renewed by the box's existing `renew-cert.sh` cron).
- Vhost: `/opt/company/infrastructure/config/nginx/conf.d/social.lattene.com.conf` (copy in `infrastructure/nginx/`). `hgsg-nginx` container is attached to `latte_postiz-network` and proxies `postiz:5000` via Docker DNS — copy this pattern (variable `proxy_pass` + `resolver 127.0.0.11`) or a container recreate will 502 until nginx reload.

## Secrets

`latte.override.example.yaml` has placeholders. On a fresh box: generate `JWT_SECRET` (48 chars) and the postgres password, write the real `latte.override.yaml` next to `docker-compose.yaml` on the VPS. Never commit it.
