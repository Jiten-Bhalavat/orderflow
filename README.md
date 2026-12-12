# OrderFlow

An event-driven order pipeline running as 13+ containers: a Go API, Python and Node workers, Postgres, Redis, RabbitMQ, Traefik, Jaeger, and optionally Prometheus/Grafana.

```
Browser ─► Traefik ─► Go API ──tx──► Postgres (orders + outbox)
                                          │
                                   outbox relay ─► RabbitMQ ─┬─► inventory (Python + Redis)
                                                             ├─► payment   (Node)
                                                             └─► notifier  (Python → volume)
             every hop traced with OpenTelemetry ─► Jaeger
```

## Quick start (macOS, Docker Desktop)

```bash
git clone https://github.com/Jiten-Bhalavat/orderflow.git ~/orderflow
cd ~/orderflow
chmod +x scripts/*.sh bugs/toggle.sh
./scripts/bootstrap.sh
docker buildx bake
docker compose up -d
open http://localhost:8080
```

`bootstrap.sh` creates `.env` and the DB password secret and pre-pulls base images. `bake` builds all images in parallel.

## Files

| Path | What |
|---|---|
| `COMMANDS.md` | **Recording script**: every command, with narration, reasoning and before/after numbers |
| `DOCKER.md` | **Full Docker reference**: every design decision and its alternatives |
| `compose.yaml` | The stack |
| `compose.dev.yaml` | Dev overlay for `docker compose watch` |
| `docker-bake.hcl` | Parallel / multi-arch builds |
| `services/*` | Source code and Dockerfiles |
| `bugs/` | Four planted production bugs (`./bugs/toggle.sh all broken`, or `./bugs/toggle.sh 2 fixed`) |
| `scripts/` | bootstrap, load generator, traffic checker, rolling update |
| `monitoring/` | Prometheus config, Grafana provisioning |
