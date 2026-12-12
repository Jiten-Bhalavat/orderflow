# OrderFlow: Docker Reference

Everything Docker-related in this project: what each piece does, **why it's built this way**, and **what the alternatives were and why they lost**. Use it to prepare for the recording and to answer follow-up questions.

---

## 1. System overview

```
                         host :8080
                             │
                       ┌─────▼─────┐        ┌──────────────┐
                       │  Traefik  │◄──tcp──│ socket-proxy │◄── /var/run/docker.sock (ro)
                       └─┬───┬───┬─┘ socket └──────────────┘
                  edge   │   │   │  ops
          ┌──────────────┘   │   └───────────────┬──────────────┬──────────────┐
          ▼                  ▼                   ▼              ▼              ▼
    ┌───────────┐     ┌────────────┐        ┌─────────┐   ┌──────────┐   ┌──────────┐
    │ dashboard │     │ orders API │ (Go)   │ Jaeger  │   │ RabbitMQ │   │ Grafana  │
    │  (nginx)  │     └─────┬──────┘        │   UI    │   │    UI    │   └────┬─────┘
    └─────┬─────┘           │ tx: order + outbox row                            │
          │      ═══════════╪══════════ backend (internal: no internet) ════════╪══════
          │                 ▼                                                    ▼
          │           ┌──────────┐   ┌─────────────┐   ┌──────────┐      ┌────────────┐
          │           │ Postgres │◄──│ outbox relay│──►│ RabbitMQ │      │ Prometheus │
          │           └──────────┘   └─────────────┘   └────┬─────┘      └────────────┘
          │                 ▲  migrate (one-shot)           │ topic exchange "orderflow"
          │                 │                ┌──────────────┼──────────────┐
          │                 │                ▼              ▼              ▼
          │                 │         ┌───────────┐  ┌───────────┐  ┌───────────┐
          └────────────────────────►  │  payment  │  │ inventory │  │ notifier  │
             /api/payments/ proxy     │  (Node)   │  │ (Python)  │  │ (Python)  │
                            │         └───────────┘  └─────┬─────┘  └─────┬─────┘
                            └── status events ──────────── Redis          volume
```

**Event flow:** `order.created` → inventory → `inventory.reserved | inventory.rejected` → payment → `payment.completed | payment.failed` → notifier (+ orders API updates the status).

### Containers

| Service | Image / base | Size | User | Networks | Role |
|---|---|---|---|---|---|
| traefik | `traefik:v3.6` | – | root (read-only FS) | edge, ops, socket | Reverse proxy, only published port |
| socket-proxy | `tecnativa/docker-socket-proxy` | – | root | socket | Read-only filtered Docker API |
| orders | `distroless/static:nonroot` | **30.5 MB** | 65532 | edge, backend | Go HTTP API |
| relay | same image as orders | 30.5 MB | 65532 | backend | Outbox → RabbitMQ |
| migrate | same image as orders | 30.5 MB | 65532 | backend | One-shot schema migration |
| inventory | `python:3.12-slim` (multi-stage) | 217 MB | 10001 | backend | Stock reservation (Redis) |
| notifier | `python:3.12-slim` (multi-stage) | 213 MB | 10001 | backend | Writes notifications to a volume |
| payment | `node:22-alpine` (multi-stage) | 285 MB | 1000 (node) | backend | Simulated card payments |
| dashboard | `nginx-unprivileged:1.27-alpine` | 73.7 MB | 101 | edge, backend | Static UI + proxy to payment |
| postgres | `postgres:16-alpine` | – | postgres | backend | Orders + outbox |
| redis | `redis:7.4-alpine` | – | redis | backend | Stock + idempotency keys |
| rabbitmq | `rabbitmq:3.13-management-alpine` | – | rabbitmq | backend, ops | Message broker |
| jaeger | `jaegertracing/all-in-one:1.62.0` | – | – | backend, ops | Trace collector + UI |
| prometheus | `prom/prometheus:v2.54.1` *(profile)* | – | nobody | backend, ops | Metrics |
| grafana | `grafana/grafana:11.2.0` *(profile)* | – | grafana | ops | Dashboards |

---

## 2. Dockerfiles

### 2.1 Go: `services/orders/Dockerfile`

| Decision | Why | Alternative rejected |
|---|---|---|
| **Multi-stage build** | Compiler stays in the build stage; runtime gets only the binary | Single stage (`Dockerfile.naive`): **1.88 GB**, runs as root, ships the Go toolchain |
| **`FROM --platform=$BUILDPLATFORM`** + `GOOS/GOARCH=$TARGET*` | Compiler runs natively and cross-compiles. arm64 build without QEMU (multi-arch build: ~23 s) | Building under QEMU emulation: often 5–10× slower |
| **`COPY go.mod go.sum` → `go mod download` → `COPY . .`** | Dependency layer is cached until the manifests change | `COPY . .` first: every code edit re-downloads modules |
| **`--mount=type=cache`** for `/go/pkg/mod` and `/root/.cache/go-build` | Caches survive even when the layer is invalidated; incremental compiles | Layer cache only: any change = cold compile |
| **`CGO_ENABLED=0`, `-trimpath -ldflags="-s -w"`** | Static binary (runs on distroless/scratch), no local paths, stripped symbols | CGO on: needs libc in the runtime image |
| **`-X main.version=${VERSION}`** | Version stamped at build time, shown at `/api/orders/version`; used to prove the rolling update | Version in an env var: can drift from the actual code |
| **`gcr.io/distroless/static-debian12:nonroot`** | CA certs + tzdata + non-root user, **no shell, no package manager** | `alpine`: shell + apk = attack surface. `scratch`: no certs, no user, so you have to hand-craft both |
| **`ENTRYPOINT ["/orders"]` + `CMD ["api"]`** | One image, many roles: `api`, `relay`, `migrate`, `healthcheck`. Same tested artifact everywhere | Separate images per role: more builds, version skew between them |
| **Built-in `healthcheck` subcommand** | Distroless has no curl/wget; the binary health-checks itself | Adding curl to the image "just for healthchecks" |

### 2.2 Python: `services/inventory/Dockerfile`, `services/notifier/Dockerfile`

| Decision | Why | Alternative rejected |
|---|---|---|
| **`python:3.12-slim`** | glibc-based: binary wheels from PyPI install as-is | `python:alpine`: musl libc means many wheels must compile from source (slow, needs gcc) and has subtle runtime differences |
| **Build stage creates `/venv`**, runtime copies only `/venv` | pip, the cache and build tools never reach the runtime image | `pip install` in the final stage: leftovers in the layers |
| **`COPY requirements.txt` before code** + pip cache mount | Code edits don't reinstall dependencies (Bug 4: **14.1 s → 2.4 s**) | `COPY . .` first (the planted bug) |
| **Code copied as root, run as uid 10001** | The app can read its code but can't modify it | `COPY --chown=app`: a compromised process could rewrite its own code |
| **`PYTHONDONTWRITEBYTECODE=1`** | Required with a read-only root filesystem (no `.pyc` writes) | Letting Python try to write `__pycache__` → noisy errors |
| **`PYTHONUNBUFFERED=1`** | Logs appear in `docker logs` immediately | Buffered stdout: logs show up late or are lost on crash |
| **Named build context `common`** (`COPY --from=common common.py`) | Shared worker code lives once in `services/common-py`; compose uses `additional_contexts`, bake uses `contexts` | Copy-pasting `common.py` into each service: drift. Making the repo root the build context: huge context, and every change busts every cache |
| **`mkdir /data/outbox && chown 10001` in the image** (notifier) | A new empty named volume inherits the ownership of its mount point in the image (Bug 3) | `chmod 777` or running as root: "fixes" it by removing the security |

### 2.3 Node: `services/payment/Dockerfile`

| Decision | Why | Alternative rejected |
|---|---|---|
| **`npm ci --omit=dev`** with a committed `package-lock.json` | Reproducible: exact versions, and it fails if the lockfile is out of sync | `npm install`: can resolve different versions on every build |
| **deps stage → runtime copies `node_modules`** | npm cache and build tooling stay out of the runtime | Single stage |
| **`USER node`** | Official image already ships uid 1000 | Running as root |
| **`CMD ["node", "server.js"]`** (exec form) | Node receives signals directly | Shell form `CMD node server.js` wraps it in `/bin/sh -c`; `npm start` adds another wrapper. Signals may never reach node |
| **SIGTERM handler in `server.js`** + `init: false` | Graceful drain: stop consuming, finish in-flight payments, flush traces, exit 0 (Bug 1: **10.8 s/137 → 0.6 s/0**) | `init: true` alone: fast stop, but in-flight work is killed |

### 2.4 Nginx: `services/dashboard/Dockerfile`

| Decision | Why | Alternative rejected |
|---|---|---|
| **`nginxinc/nginx-unprivileged`** | Runs as uid 101 on port 8080, compatible with `cap_drop: ALL` + `read_only` | `nginx:alpine`: starts as root to bind port 80 |
| **`resolver 127.0.0.11` + variable `proxy_pass`** | Re-resolves Docker DNS every 5 s, so it picks up scaled/replaced replicas (Bug 2) | Static `proxy_pass http://payment:3000`: resolved once at startup, gives 502s after a redeploy and ignores new replicas |

### 2.5 `.dockerignore`

Every service has one. It keeps `node_modules`, `__pycache__`, Dockerfiles and VCS data out of the build context. That's a smaller context upload, and editing a Dockerfile doesn't bust the `COPY . .` cache.

---

## 3. Compose (`compose.yaml`)

### 3.1 YAML anchors (DRY configuration)

```yaml
x-hardened: &hardened        # security baseline
x-db-env: &db-env            # DB connection settings
x-amqp-env: &amqp-env        # broker URL
x-otel-env: &otel-env        # tracing endpoint
x-orders-build: &orders-build
x-worker-healthcheck: &worker-healthcheck
```

Services merge them with `<<: *hardened` and `environment: { <<: [*db-env, *amqp-env, *otel-env] }`. Keys written after the merge override it, e.g. `restart: "no"` on `migrate` and `init: false` on `payment`.

**Why:** a new service is secure by default, and changing the baseline means editing one place. **Alternative:** copy-paste per service, which inevitably drifts.

### 3.2 Health-gated startup

| Dependency | Condition | Why |
|---|---|---|
| migrate → postgres | `service_healthy` | `pg_isready` must pass, not just "container started" |
| orders / relay → migrate | `service_completed_successfully` | Schema must exist **and** the migration must have exited 0 |
| orders / relay / workers → rabbitmq | `service_healthy` | `rabbitmq-diagnostics ping` |
| inventory → redis | `service_healthy` | `redis-cli ping` |
| dashboard → payment | `service_healthy` | Nginx upstream must exist |

Plain `depends_on: [postgres]` only waits for the container to **start**. The app inside may not accept connections yet, which is the most common "works on my machine, fails in CI" race.

**Healthchecks without curl:** Go uses its own `healthcheck` subcommand, payment uses `node -e fetch(...)`, the Python workers use a **heartbeat file** (`/tmp/heartbeat` touched every loop; the check verifies it's less than 30 s old). The heartbeat proves the consume loop is alive, not just that the process exists.

### 3.3 One-shot migration container

`migrate` runs the same image with `command: ["migrate"]` and `restart: "no"`. It takes a **Postgres advisory lock**, so two concurrent migrators can't collide, applies the embedded SQL files once (tracked in `schema_migrations`), and exits 0.

**Alternatives:** migrating at API startup (N replicas race each other, and a slow migration delays every start), or a separate migration-tool image (another artifact to version).

### 3.4 Networks

| Network | `internal` | Members | Purpose |
|---|---|---|---|
| `edge` | no | traefik, orders, dashboard | Public-facing traffic |
| `ops` | no | traefik, rabbitmq, jaeger, prometheus, grafana | Admin UIs via `*.localhost` hostnames |
| `backend` | **yes** | databases, broker, workers, APIs | **No internet egress, no published ports** |
| `socket` | **yes** | traefik, socket-proxy | Docker API access only |

Verified: `inventory` → `https://example.com` fails with `Temporary failure in name resolution`, and `docker port orderflow-postgres-1` is empty.

### 3.5 Security hardening (`x-hardened`)

| Setting | Effect |
|---|---|
| `read_only: true` + `tmpfs: [/tmp]` | Immutable root FS; `/tmp` is the only scratch space (in RAM) |
| `cap_drop: [ALL]` | No Linux capabilities (no raw sockets, no chown, no mount…) |
| `security_opt: no-new-privileges` | setuid binaries can't escalate |
| `init: true` | `tini` as PID 1: forwards signals and reaps zombie processes |
| `logging: max-size 10m, max-file 3` | A chatty container can't fill the disk |
| `deploy.resources.limits` | CPU/memory caps; one runaway service can't starve the others |
| Non-root `USER` in every image | Defense in depth if code execution is gained |

### 3.6 Secrets

The Postgres password lives in `secrets/db_password.txt` (generated by bootstrap, git-ignored), mounted at `/run/secrets/db_password`. Postgres reads `POSTGRES_PASSWORD_FILE`; the Go service reads `DB_PASSWORD_FILE`.

**Why not environment variables:** env vars show up in `docker inspect`, crash dumps, `/proc/*/environ` and child processes. A file mount shows none of that.

### 3.7 Profiles

Prometheus and Grafana use `profiles: [monitoring]`. They start only with `docker compose --profile monitoring up -d`, so the default stack stays lighter.

### 3.8 Dev overlay: `compose.dev.yaml`

`docker compose -f compose.yaml -f compose.dev.yaml watch` syncs edited dashboard files into the running container without rebuilding. It sets `read_only: false` only for that service and only in dev, because sync must write into the container.

### 3.9 Required variables

`${RABBITMQ_USER:?set RABBITMQ_USER in .env}` makes compose **fail immediately** with a clear message if the variable is missing, instead of starting a broker with an empty password.

---

## 4. Traefik and the Docker socket

- **Label-based routing:** each service declares its own route (`traefik.http.routers.orders.rule=PathPrefix(...)`). There's no central proxy config to edit when services change.
- **`exposedByDefault=false`:** only containers with `traefik.enable=true` are routable.
- **Socket proxy:** mounting `docker.sock` into an internet-facing proxy effectively gives root on the host if the proxy is compromised. Traefik instead talks TCP to `tecnativa/docker-socket-proxy`, which allows only `CONTAINERS` and `EVENTS` (read-only, `POST=0`) on an internal network.
- **Static config via env vars**, not CLI flags. `traefik healthcheck --ping` runs as a separate process and only sees env-based config, so with flags the healthcheck would fail.
- **`entrypoints.web.asDefault=true`:** routers attach only to `:8000`, never to the `:8082` metrics entrypoint.
- **Health-aware routing:** Traefik ignores containers whose Docker health status is not `healthy`, so new replicas get traffic only when they're ready.
- **Active health check on `orders`** (`/healthz` every 1 s) + **retry middleware** (3 attempts). Together with the API's pre-stop drain, this gives zero-downtime deploys (§7).

---

## 5. Reliability patterns (why the app survives container restarts)

| Pattern | Where | What it prevents |
|---|---|---|
| **Transactional outbox** | `orders` API writes order + event in one DB transaction | "Order saved but event lost" (or the reverse) if a container dies mid-request |
| **`FOR UPDATE SKIP LOCKED`** | relay | Multiple relay replicas never send the same row concurrently |
| **Publisher confirms** | relay, payment, workers | A message counts as sent only when the broker acknowledges it |
| **Manual ack after processing** | all consumers | A crash means redelivery, not data loss |
| **Idempotency keys (`SET NX`)** | inventory | At-least-once redelivery can't double-reserve stock |
| **Atomic Lua script** | inventory | Check-and-decrement stock with no race between replicas |
| **Monotonic status update** | orders consumer | Out-of-order events can't move an order "backwards" |
| **Fail-fast startup check** | notifier | Crashes at boot instead of losing the first real notification |

---

## 6. Observability

- **Tracing:** OpenTelemetry SDKs in Go, Python and Node export OTLP/HTTP to Jaeger (`OTEL_EXPORTER_OTLP_ENDPOINT=http://jaeger:4318`, service name from `OTEL_SERVICE_NAME`). The W3C `traceparent` is stored in the outbox row and carried in AMQP message headers, so **one order = one trace across 5 containers**.
- **Metrics:** the Go API exposes `orderflow_orders_created_total` and `orderflow_http_request_duration_seconds`; payment exposes `orderflow_payments_total{result}`; Traefik exposes request metrics on `:8082`.
- **Prometheus DNS service discovery:** `dns_sd_configs: names: [orders]`. Docker DNS returns one A record per replica, so scaled services are scraped per replica automatically.
- **Grafana:** datasource and dashboard are **provisioned from files**, so there's no manual click-setup and the config lives in git.
- **Logs:** JSON logs (Go, Node) to stdout, rotated by the json-file driver.

---

## 7. Zero-downtime rolling update (`scripts/rolling-update.ps1`)

1. `docker buildx bake orders` with `ORDERS_VERSION=v2`
2. `docker compose up -d --no-deps --no-recreate --scale orders=2 orders` starts v2 **next to** v1
3. Poll `docker inspect ... .State.Health.Status` until v2 is `healthy` (timeout → **automatic rollback**: remove v2, keep v1)
4. `docker stop` the old container → API **pre-stop drain**:
   - fail `/healthz` (503) but keep serving for `DRAIN_DELAY` (3 s)
   - Traefik's 1 s active health check removes it from rotation
   - `http.Server.Shutdown` finishes in-flight requests → exit 0
5. Persist `ORDERS_VERSION=v2` in `.env`, so a later plain `docker compose up -d` doesn't silently roll back

**Measured with `scripts/traffic.ps1` (~10 req/s):**

| Version | Result |
|---|---|
| First implementation (no pre-stop drain) | **1 failed / 392** (a request hit the old container during shutdown; Traefik hadn't removed it yet) |
| With pre-stop drain + active health check | **0 failed / 451**, repeat run **0 failed / 412** |

---

## 8. The four planted bugs

All four start **broken**. `bugs/toggle.ps1 -Bug <n|all> -State <broken|fixed>` swaps the files. `bugs/<n>-*/broken` and `bugs/<n>-*/fixed` hold both versions.

### Bug 1: PID 1 ignores SIGTERM (`services/payment/server.js`)

| | |
|---|---|
| **Symptom** | `docker compose stop payment` takes ~10 s; exit code **137** |
| **Diagnose** | `docker compose exec payment ps -o pid,user,args` → node is PID 1. `docker inspect -f '{{.State.ExitCode}}'` → 137 = 128 + SIGKILL(9) |
| **Root cause** | The Linux kernel doesn't apply the default action of a signal to PID 1. Without an explicit handler, SIGTERM is ignored and Docker escalates to SIGKILL after `stop_grace_period` |
| **Fix** | Register `process.on('SIGTERM', ...)` → graceful drain |
| **Measured** | **10.8 s / exit 137 → 0.6 s / exit 0** |

### Bug 2: Nginx caches DNS forever (`services/dashboard/nginx.conf`)

| | |
|---|---|
| **Symptom** | After payment is redeployed: **502 Bad Gateway**. After scaling to 3: all requests still go to one replica |
| **Diagnose** | `docker compose exec dashboard nslookup payment 127.0.0.11` returns 3 IPs, while Nginx uses one stale IP |
| **Root cause** | A literal hostname in `proxy_pass` is resolved once at Nginx startup |
| **Fix** | `resolver 127.0.0.11 valid=5s` + `set $upstream payment:3000` + `proxy_pass http://$upstream` |
| **Measured** | **502 / single replica → requests rotate across all 3 replicas** |

### Bug 3: Named volume owned by root (`services/notifier/Dockerfile`)

| | |
|---|---|
| **Symptom** | notifier `Restarting (1)`; logs: `PermissionError: [Errno 13] Permission denied: '/data/outbox/.write-test'` |
| **Diagnose** | `docker run --rm -v orderflow_notifications:/v alpine ls -ldn /v` → owner `0 0` |
| **Root cause** | A new named volume takes the ownership of the mount-point directory in the image. The image never created `/data/outbox`, so Docker created it as root |
| **Fix** | `RUN mkdir -p /data/outbox && chown 10001:10001 /data/outbox` |
| **Gotcha** | Docker seeds ownership only into an **empty** volume. If it already contains data, fix it with `docker run --rm -v orderflow_notifications:/v alpine chown -R 10001:10001 /v` or recreate the volume |
| **Measured** | **owner 0:0, crash loop → owner 10001:10001, healthy, notifications written** |

### Bug 4: Code copied before dependencies (`services/inventory/Dockerfile`)

| | |
|---|---|
| **Symptom** | Changing one line of Python reinstalls every dependency |
| **Diagnose** | Build output / Docker Desktop **Builds** tab: the `pip install` step is not `CACHED` |
| **Root cause** | `COPY . .` before `pip install`: any file change invalidates that layer and every layer after it |
| **Fix** | `COPY requirements.txt .` → `pip install` (with `--mount=type=cache`) → copy code later |
| **Measured** | **14.1 s → 2.4 s** per rebuild after a 1-line change |

---

## 9. Real issues hit while building this project

These weren't planted. They happened, and they're worth mentioning on camera.

| Issue | Cause | Resolution |
|---|---|---|
| Traefik returned **404 for every route** | Docker Engine **29** removed old API versions; Traefik **v3.1** negotiated starting at `/v1.24` → socket proxy returned 400 | Upgraded to **Traefik v3.6** |
| Rolling update had **1 failed request** | Traefik learns about a stopping container only when it exits | Pre-stop drain + active health check (§7) |
| Port 5432 "open" on localhost | A **Windows-native Postgres** install, not the container | Use `docker port <container>` to check what a container publishes |
| PowerShell 5.1 scripts aborted on `docker pull` | Docker writes progress to stderr; with `$ErrorActionPreference='Stop'` PS 5.1 treats that as an error | Check `$LASTEXITCODE` instead |
| `Invoke-WebRequest http://jaeger.localhost` fails | .NET doesn't resolve `*.localhost`; browsers and curl do | Use the browser or `curl.exe` for `*.localhost` URLs |
| New dashboard container got **404 from Traefik** for a few seconds | Health status `starting`; Traefik routes only to `healthy` | Wait for `(healthy)` in `docker compose ps` |

---

## 10. Measured results summary

| Metric | Before | After |
|---|---|---|
| Go image size | 1.88 GB (root, compiler inside) | **30.5 MB** (non-root, no shell) |
| Rebuild after 1-line change | 14.1 s | **2.4 s** |
| Payment stop | 10.8 s, exit 137 | **0.6 s, exit 0** |
| Notifier volume | owner 0:0, crash loop | **10001:10001, healthy** |
| Scaled payment behind Nginx | 502 / one replica | **3 replicas** |
| Rolling deploy under load | 1 / 392 failed | **0 / 451, 0 / 412** |
| Multi-arch build (amd64 + arm64) | – | ~23 s (no QEMU) |

---

## 11. Command cheat sheet

```powershell
# lifecycle
docker compose up -d                              # start core stack
docker compose --profile monitoring up -d         # + Prometheus/Grafana
docker compose ps -a                              # include exited (migrate)
docker compose logs <svc> --tail 50 -f            # follow logs
docker compose down                               # stop, KEEP volumes
docker compose down -v                            # stop and DELETE volumes

# builds
docker buildx bake                                # all images, parallel
docker buildx bake --print <target>               # dry-run the build plan
docker buildx bake orders-multiarch               # amd64 + arm64
docker compose up -d --build <svc>                # rebuild + recreate one service
docker builder prune -af                          # clear build cache

# inspect / debug
docker inspect <ctr> --format "{{.State.ExitCode}} {{.State.OOMKilled}} {{.RestartCount}}"
docker inspect <ctr> --format "{{json .State.Health}}"
docker stats --no-stream                          # live CPU/mem per container
docker events --since 10m                         # what Docker did and when
docker compose exec <svc> <cmd>                   # run inside a running container
docker debug <ctr>                                # toolbox shell for distroless images
docker compose exec dashboard nslookup payment 127.0.0.11   # Docker DNS
docker network inspect orderflow_backend          # who is on a network
docker port <ctr>                                 # published ports
docker run --rm -v <volume>:/v alpine ls -ln /v   # inspect a volume

# scale / deploy
docker compose up -d --no-deps --scale payment=3 payment
.\scripts\rolling-update.ps1 -Version v2
.\scripts\traffic.ps1 -Seconds 60

# security
docker scout quickview <image>
docker scout cves <image>
docker scout sbom <image>
```

## 12. URLs

| URL | What |
|---|---|
| http://localhost:8080 | Dashboard + API |
| http://jaeger.localhost:8080 | Traces |
| http://rabbitmq.localhost:8080 | Broker UI (`orderflow` / password from `.env`) |
| http://traefik.localhost:8080 | Traefik dashboard |
| http://grafana.localhost:8080 | Grafana (monitoring profile) |
