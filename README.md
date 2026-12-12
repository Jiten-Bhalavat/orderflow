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

## Quick start (Windows, Docker Desktop)

```powershell
.\scripts\bootstrap.ps1          # .env, secret, lockfiles, image pulls (needs only Docker)
docker buildx bake               # build all images in parallel
docker compose up -d             # start
start http://localhost:8080
```

## Files

| Path | What |
|---|---|
| `COMMANDS.md` | **Recording script**: every command, with narration, reasoning and before/after numbers |
| `DOCKER.md` | **Full Docker reference**: every design decision and its alternatives |
| `compose.yaml` | The stack |
| `compose.dev.yaml` | Dev overlay for `docker compose watch` |
| `docker-bake.hcl` | Parallel / multi-arch builds |
| `services/*` | Source code and Dockerfiles |
| `bugs/` | Four planted production bugs (`toggle.ps1 -Bug all -State broken`, or `-State fixed`) |
| `scripts/` | bootstrap, load generator, traffic checker, rolling update |
| `monitoring/` | Prometheus config, Grafana provisioning |
