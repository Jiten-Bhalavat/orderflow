#!/usr/bin/env bash
# One-time setup before the first recording. Needs only Docker Desktop.
# Creates .env and the database password secret, then pre-pulls every base image
# so nothing downloads on camera.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f .env ]; then
  cp .env.example .env
  echo "created .env from .env.example"
fi

mkdir -p secrets
if [ ! -f secrets/db_password.txt ]; then
  # 32 random chars without look-alikes; printf adds no trailing newline.
  pw=$(LC_ALL=C tr -dc 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789' < /dev/urandom | head -c 32 || true)
  printf '%s' "$pw" > secrets/db_password.txt
  chmod 644 secrets/db_password.txt   # containers run as non-root users and must be able to read it
  echo "generated secrets/db_password.txt"
fi

chmod +x scripts/*.sh bugs/toggle.sh

for image in \
  golang:1.23-alpine golang:1.23 gcr.io/distroless/static-debian12:nonroot \
  python:3.12-slim node:22-alpine nginxinc/nginx-unprivileged:1.27-alpine \
  postgres:16-alpine redis:7.4-alpine rabbitmq:3.13-management-alpine \
  jaegertracing/all-in-one:1.62.0 traefik:v3.6 tecnativa/docker-socket-proxy:latest \
  prom/prometheus:v2.54.1 grafana/grafana:11.2.0 alpine:latest
do
  echo "==> pull $image"
  docker pull -q "$image"
done

echo
echo "Bootstrap complete. Next: ./bugs/toggle.sh all broken"
