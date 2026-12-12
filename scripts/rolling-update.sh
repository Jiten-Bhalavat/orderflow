#!/usr/bin/env bash
# Zero-downtime rolling update of the orders API behind Traefik.
#
#   1. Build the new image version.
#   2. Start new containers NEXT TO the old ones (double the replicas).
#   3. Wait until Docker reports them healthy. Traefik only routes to healthy containers.
#   4. Stop the old containers: SIGTERM, drain in-flight requests, exit.
#      Traefik's retry middleware re-sends any request that hits a closing container.
#   If the new version never becomes healthy, roll back: remove it and keep the old one.
#
#   Usage:  ./scripts/rolling-update.sh v2 [service] [timeout-seconds]
set -euo pipefail
version=${1:?usage: ./scripts/rolling-update.sh v2}
service=${2:-orders}
timeout=${3:-60}
cd "$(dirname "$0")/.."

old=$(docker compose ps -q "$service")
[ -n "$old" ] || { echo "no running '$service' containers"; exit 1; }
count=$(echo "$old" | wc -l | tr -d ' ')
echo "==> $count old container(s) running"

export ORDERS_VERSION=$version
echo "==> building orderflow/$service:$version"
docker buildx bake "$service"

echo "==> starting new containers next to the old ones"
docker compose up -d --no-deps --no-recreate --scale "$service=$((count * 2))" "$service"
new=$(docker compose ps -q "$service" | grep -vxF "$old")

echo "==> waiting for $(echo "$new" | wc -l | tr -d ' ') new container(s) to become healthy"
deadline=$((SECONDS + timeout))
while :; do
  sleep 1
  states=$(docker inspect -f '{{.State.Health.Status}}' $new)
  echo "    health: $(echo $states)"
  [ "$(echo "$states" | grep -vc '^healthy$' || true)" -eq 0 ] && break
  if [ "$SECONDS" -gt "$deadline" ]; then
    echo "==> new version never became healthy, ROLLING BACK"
    docker rm -f $new > /dev/null
    exit 1
  fi
done

echo "==> new version healthy, gracefully stopping old containers"
docker stop $old > /dev/null
docker rm $old > /dev/null

# Remember the version so a later plain `docker compose up -d` doesn't roll back to the old one.
perl -pi -e "s/^ORDERS_VERSION=.*/ORDERS_VERSION=$version/" .env
echo "==> done: $service is now running $version"
