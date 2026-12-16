#!/usr/bin/env bash
# latte-social — self-heal for the `postiz` container (compose project `latte`).
#
# Background: after the 2026-12-06 and 2026-12-11 reboots the postiz backend
# started before Temporal/Redis were up, failed once and never retried. pm2 kept
# reporting it "online" and the container stayed "healthy" while every /api call
# returned 502. wait-for-deps.js now gates startup; this script is the backstop.
#
# Runs at @reboot and every 5 minutes from the `latte` user's crontab. If the
# container's healthcheck (which probes both the frontend and /api) reports
# `unhealthy`, the whole container is restarted — `pm2 restart` inside it leaves
# orphaned node children holding ports 3000/3002. A cooldown prevents loops.
#
# --dry-run reports what would be done without restarting anything.
set -uo pipefail

CONTAINER=postiz
LOG_DIR="$HOME/latte/runtime/monitor"
LOG="$LOG_DIR/postiz-selfheal.log"
STAMP="$LOG_DIR/postiz-selfheal.last-restart"
DOCKER_WAIT_MAX=180
COOLDOWN=900

DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

mkdir -p "$LOG_DIR"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S %z') $*" >> "$LOG"; }

waited=0
until docker info >/dev/null 2>&1; do
  [ "$waited" -ge "$DOCKER_WAIT_MAX" ] && { log "dockerd not ready after ${DOCKER_WAIT_MAX}s"; exit 1; }
  sleep 5; waited=$((waited + 5))
done

status=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$CONTAINER" 2>/dev/null) \
  || { log "container $CONTAINER not found"; exit 0; }
[ "$status" = "running unhealthy" ] || exit 0

now=$(date +%s)
last=$(cat "$STAMP" 2>/dev/null || echo 0)
if [ $((now - last)) -lt "$COOLDOWN" ]; then
  log "$CONTAINER unhealthy but restarted $((now - last))s ago, within ${COOLDOWN}s cooldown; skipping"
  exit 0
fi

if $DRY_RUN; then
  log "[dry-run] would restart $CONTAINER (status: $status)"
  echo "would restart $CONTAINER"
  exit 0
fi

log "$CONTAINER is $status; restarting"
echo "$now" > "$STAMP"
if docker restart "$CONTAINER" >/dev/null 2>&1; then
  log "$CONTAINER restarted"
else
  log "docker restart $CONTAINER failed"
fi
