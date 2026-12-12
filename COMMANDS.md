# OrderFlow: Recording Script (Commands + Narration)

**Target length:** ~36 minutes (hard limit 40). Every section has a time budget.
**Machine:** MacBook (Apple Silicon or Intel), Docker Desktop for Mac.
**Where you type:** the **terminal built into Docker Desktop** (the **Terminal** button in the bottom-right corner of the Docker Desktop window). It's a normal zsh shell. Docker Desktop stays on screen the whole time; the only other window is the browser.

How to read each step:

| Label | Meaning |
|---|---|
| **DO** | What you click or type on screen |
| **SAY** | What you speak, word for word (adapt freely) |
| `command` | Type it in the Docker Desktop terminal |
| **WHY** | Why this command, and why not the alternative. Say it out loud. |
| **SEE** | What should appear. If you see it, move on. |
| **MISTAKE / FIX / BEFORE vs AFTER** | The bug storyline: show the problem, fix it, compare the numbers |

**About the numbers:** the before/after numbers in this script were measured while building the project. Your Mac will give slightly different numbers (Apple Silicon is often faster). **Always read the real number off your screen and say that.** The ratios (huge vs tiny, slow vs fast) will be the same.

**How fixes are applied on camera:** each bug has its fix prepared in `bugs/`. You apply it with `./bugs/toggle.sh <n> fixed`, then show the exact change with `git --no-pager diff`. The diff shows the broken lines in red and the fixed lines in green. That's clearer on video than live typing and impossible to mistype.

> **Storyline:** "I inherited this production stack from another team. It runs, but it has problems. In this video I build it, run it, find four real production bugs, fix them, and roll out a new version with zero downtime."

---

## 0. Before you hit record (off camera, ~10 minutes, once per Mac)

**First time only: get the project onto the Mac.** The GitHub repo is private, so sign in first (`gh auth login`, or use a GitHub personal access token as the password when git asks).

Open **Terminal.app** (Cmd + Space, type `Terminal`) and run:

```bash
git clone https://github.com/Jiten-Bhalavat/orderflow.git ~/orderflow
cd ~/orderflow
chmod +x scripts/*.sh bugs/toggle.sh
./scripts/bootstrap.sh
```

`bootstrap.sh` creates `.env` and the database password in `secrets/`, and pre-downloads every base image so nothing downloads on camera.

**Before every take** (also after a rehearsal), in the project folder:

```bash
cd ~/orderflow
docker compose --profile monitoring down -v --remove-orphans
./bugs/toggle.sh all broken
git checkout services/inventory/app.py
perl -pi -e 's/^ORDERS_VERSION=.*/ORDERS_VERSION=v1/' .env
docker image rm orderflow/orders:v2
docker buildx bake
docker buildx bake orders-naive
docker scout quickview orderflow/orders:v1
git status
```

- `down -v` deletes the containers **and the volumes**, so the notifier bug (Bug 3) happens again.
- `toggle.sh all broken` puts all 4 bugs back. `git checkout` removes test edits from `app.py`.
- `image rm ...:v2` deletes the version from the last rolling update. "No such image" is fine.
- `bake` rebuilds the v1 images, and `bake orders-naive` builds the 1.88 GB "before" image (~1 minute the first time).
- `scout quickview` warms up Scout. It needs you signed in to Docker Desktop.
- `git status` must show **no modified files** (`nothing to commit`). If it lists files, a bug fix or test edit is still applied.

> zsh tip: don't paste lines ending in `# comment` into the terminal. By default zsh treats `#` as a command, not a comment. Every command in this file is comment-free for that reason.

**Checklist:**
- [ ] **Docker Desktop is running and you are signed in** (top-right of Docker Desktop). Scout needs a login.
- [ ] Docker Desktop has a **Terminal** button in the bottom-right corner. If you don't see it: Docker Desktop → **Settings (gear)** → **General** → enable the Docker terminal, then restart Docker Desktop.
- [ ] Docker Desktop → **Settings → Resources**: at least **4 CPUs and 6 GB memory** (13 containers + builds).
- [ ] Terminal font is big: **Cmd +** in the Docker Desktop terminal.
- [ ] Turn on **Do Not Disturb** (Control Center → Focus). Quit Slack, Mail, Messages.
- [ ] Use **Google Chrome** for the browser parts. Chrome always resolves `jaeger.localhost` etc. to your Mac; Safari may not.
- [ ] Browser: close all tabs. You'll open them on camera.
- [ ] Have this file open on a **second screen or your phone**, not on the recorded screen.
- [ ] Close Terminal.app. On camera you only use Docker Desktop's terminal.

---

## 1. Intro and opening the tools (⏱ 0:00 – 2:30)

**DO:** Start on the macOS desktop.

**SAY:** "Hi, in this video I'll walk through a production-style microservices system that I run entirely in Docker. It's called OrderFlow, an event-driven order pipeline. It has 13 containers, three programming languages, a message broker, distributed tracing and a reverse proxy. I'll build it, run it, debug four real production problems, and do a zero-downtime deployment."

**DO:** Press **Cmd + Space**, type **Docker**, press Enter (or click the Docker whale in the Dock).

**SAY:** "I'm opening Docker Desktop. On a Mac, Docker Desktop runs the Docker Engine inside a lightweight Linux virtual machine, because containers need a Linux kernel and macOS doesn't have one. Docker Desktop manages that VM for me, including file sharing and networking."

**DO:** Click **Containers** on the left.

**SAY:** "This is the Containers view. It's empty right now because I'm starting from a clean slate."

**DO:** Click **Images**.

**SAY:** "In Images you can see the OrderFlow images I built earlier: orders, inventory, payment, notifier, dashboard. Notice the sizes. The orders image is about 30 megabytes, and there's one called `naive` that's almost 2 gigabytes. We'll see why in a minute."

**DO:** Click **Volumes**, then **Builds**.

**SAY:** "Volumes is where persistent data lives: Postgres, Redis and RabbitMQ data survive container restarts here. Builds shows the history of every BuildKit build, with timing and cache hits."

**DO:** Click the **Terminal** button in the bottom-right corner of Docker Desktop.

**SAY:** "Docker Desktop has a built-in terminal, so I'll run every command from right here and keep the GUI next to it. First I move into the project folder."

```bash
cd ~/orderflow
docker version --format "Client {{.Client.Version}} / Engine {{.Server.Version}}"
```

**WHY:** "I always confirm the client and engine versions first. Behaviour changes between versions. For example, Docker Engine 29 removed support for old API versions, which broke an older Traefik release while I was building this project."

**SEE:** `Client 29.x / Engine 29.x` (or newer)

---

## 2. Architecture tour (⏱ 2:30 – 5:00)

```bash
head -12 README.md
```

**WHY:** "`head` prints the top of the file. That's where I keep the architecture diagram, so anyone opening the repo sees the system first."

**SAY:** "Here's the architecture. A customer places an order through Traefik, our reverse proxy. The Go API writes the order **and** an event into Postgres in one transaction. That's the transactional outbox pattern. A relay process publishes the event to RabbitMQ. Then a Python inventory service reserves stock in Redis, a Node.js payment service charges the card, and a Python notifier writes the customer notification. Every hop is traced with OpenTelemetry into Jaeger."

```bash
ls services
```

**SAY:** "Each service has its own folder and its own Dockerfile. There's Go, Python and Node, and each language needs a different image strategy."

```bash
sed -n '18,53p' compose.yaml
```

**WHY:** "`sed -n` with a line range prints just that part of the file: the reusable blocks at the top of the compose file."

**SAY:** "This is the top of the compose file. I use YAML anchors, these `x-` blocks. `x-hardened` is a security baseline: read-only filesystem, all Linux capabilities dropped, no-new-privileges, an init process, and log rotation. Every application service inherits it with one line, `<<: *hardened`. That way, if someone adds a new service, it's secure by default and the config isn't copy-pasted ten times."

```bash
sed -n '338,347p' compose.yaml
```

**SAY:** "There are four networks. `backend` is marked `internal: true`, so databases and workers have **no route to the internet and no published ports**. Only Traefik publishes a port to my Mac, port 8080. The `socket` network isolates the Docker socket proxy. I'll prove this isolation later."

---

## 3. Images: size, build speed, multi-arch (⏱ 5:00 – 11:00)

### 3.1 The optimized Go Dockerfile

```bash
cat services/orders/Dockerfile
```

**SAY:** "This is the Go API's Dockerfile. It's a multi-stage build. Stage one uses the full Go toolchain to compile. Stage two copies **only the compiled binary** into `distroless/static`, an image with no shell, no package manager, just CA certificates and a non-root user."

**SAY (pointing at `--platform=$BUILDPLATFORM`):** "This line makes the compiler run natively on my Mac's ARM chip and cross-compile for whatever architecture I target. Building for Intel servers doesn't need slow emulation."

**SAY (pointing at `--mount=type=cache`):** "These are BuildKit cache mounts. The Go module cache and build cache persist between builds, even when the layer itself has to rebuild."

### 3.2 MISTAKE: the naive image

```bash
cat services/orders/Dockerfile.naive
```

**SAY:** "And this is what a first attempt usually looks like: one stage, `FROM golang`, copy everything, build. It works. But let's look at what it costs."

```bash
docker images orderflow/orders
```

**WHY:** "`docker images` with a repository filter shows only these images, so I can compare tags side by side."

**SEE / BEFORE vs AFTER:**

| Image | Size (measured) |
|---|---|
| `orderflow/orders:naive` | **~1.88 GB** |
| `orderflow/orders:v1` | **~30.5 MB** |

**DO:** Click **Images** in Docker Desktop, so the same two sizes are visible in the GUI too.

**SAY:** "See, here's the mistake. The naive image is **[read: about 1.9] gigabytes**. The optimized image is **[read: about 30] megabytes**, roughly **60 times smaller**. That's faster pulls, faster autoscaling, and less storage cost on every node. But size isn't even the worst part. Look at this:"

```bash
docker run --rm --entrypoint sh orderflow/orders:naive -c "whoami; ls /usr/local/go/bin"
```

**WHY:** "`--entrypoint` overrides the image's entrypoint so I can run a shell inside it. `--rm` deletes the container when it exits, so it's a throwaway inspection."

**SEE:** `root`, then `go  gofmt`

**SAY:** "The naive container runs as **root**, and it ships a **full Go compiler** into production. If someone breaks into this container, they get root and a toolchain to build whatever they want. Now the optimized one:"

```bash
docker run --rm --entrypoint sh orderflow/orders:v1
```

**SEE:** `exec: "sh": executable file not found in $PATH`

**SAY:** "There's no shell at all. The error is the point: there's nothing to exploit. **Before:** almost 2 GB, root, compiler included. **After:** about 30 MB, non-root, no shell."

**WHY distroless and not alpine or scratch:** "Alpine has a shell and a package manager, which is more attack surface. `scratch` is empty, but it has no CA certificates and no non-root user, so I'd have to add them by hand. Distroless static is the middle ground: exactly what a static binary needs, and nothing else."

### 3.3 Build everything in parallel with Bake

```bash
docker buildx bake --print orders
```

**WHY:** "`--print` shows the resolved build plan (contexts, tags, build args) **without building**. I check it like a dry run."

**SAY:** "Bake is BuildKit's build orchestrator. Instead of five separate `docker build` commands, `docker-bake.hcl` declares all five images, and they build **in parallel** with shared settings."

```bash
docker buildx bake
```

**WHY not `docker compose build`:** "Compose can build too, but Bake gives me inheritance between targets, variables, multi-platform targets and named build contexts in one file. It's what you'd plug into CI."

**SEE:** Everything shows `CACHED` and finishes in a few seconds, because nothing changed.

### 3.4 MISTAKE: the build cache bug (Bug 4)

**SAY:** "Now a developer changes one line of Python code in the inventory service. I'll simulate that by appending a comment to the file, then rebuild and time it."

```bash
echo "# small change" >> services/inventory/app.py
time docker buildx bake inventory
```

**WHY:** "`>>` appends a line to the file, which is a real source change. `time` is the shell's stopwatch. It gives me a hard number instead of a feeling. The number to read is **total** at the end."

**SEE:** About **14 seconds** total. In the output (and in Docker Desktop → **Builds**) you see `pip install` running again.

**SAY:** "See, here's the mistake. I changed **one line of code**, and it took **[read] seconds** because it **reinstalled every Python dependency**. Let's look at why."

```bash
cat services/inventory/Dockerfile
```

**DO:** Point at `COPY . .` followed by `RUN ... pip install`.

**SAY:** "Docker caches layers in order. Once one layer changes, every layer after it rebuilds. Here `COPY . .` copies **all the source code** before `pip install`. So any code change invalidates the dependency layer. Our task is to copy only `requirements.txt` first, install, and copy the code afterwards."

```bash
./bugs/toggle.sh 4 fixed
git --no-pager diff services/inventory/Dockerfile
```

**WHY:** "`toggle.sh` applies the prepared fix. `git diff` shows exactly what changed: red lines removed, green lines added. `--no-pager` prints it straight into the terminal."

**SEE:** Red: `COPY . .` and the plain `pip install`. Green: `COPY requirements.txt .` and `RUN --mount=type=cache,target=/root/.cache/pip ... pip install`. (The application code is copied later, in the runtime stage, so it no longer sits in front of the install.)

**SAY:** "Now only `requirements.txt` is copied before the install. I also added a pip cache mount, so even when the requirements do change, downloads come from the cache."

```bash
docker buildx bake inventory
```

**SAY (while it builds):** "This first build with the new layout has to install once. After that the dependency layer stays cached. Now the same kind of one-line change again:"

```bash
echo "# small change 2" >> services/inventory/app.py
time docker buildx bake inventory
```

**SEE:** About **2.4 seconds** total, with the pip step marked `CACHED`.

**BEFORE vs AFTER:**

| | Rebuild after a 1-line code change (measured) |
|---|---|
| Before (code copied before `pip install`) | **~14.1 s**, all dependencies reinstalled |
| After (manifest first + cache mount) | **~2.4 s**, dependency layer `CACHED` |

**SAY:** "**Earlier**, a one-line change cost us **[read] seconds**. **Now** it's **[read] seconds**, several times faster. On a team doing hundreds of builds a day in CI, that's hours saved."

```bash
git checkout services/inventory/app.py
```

**WHY:** "`git checkout` on a file throws away my test edits and restores the committed version."

### 3.5 Multi-architecture build (optional, skip if over time)

```bash
docker buildx bake orders-multiarch
```

**SAY:** "One command builds the Go service for both ARM and Intel. My Mac is ARM, like AWS Graviton servers. Most cloud servers are still Intel/AMD. Because Go cross-compiles natively, this takes about 20 seconds instead of minutes under emulation."

---

## 4. Start the stack (⏱ 11:00 – 14:00)

```bash
docker compose up -d
```

**WHY:** "`up -d` creates networks, volumes and containers and starts them detached, so they run in the background and I get my terminal back."

**SAY (while it starts, point at the output):** "Watch the order. Compose doesn't start everything at once. Postgres must be **healthy** before the `migrate` container runs. `migrate` must **exit with code 0** before the API starts. That's `depends_on` with `condition: service_completed_successfully`. Plain `depends_on` only waits for a container to **start**, not for the app inside to be **ready**, which is the classic race condition where the API crashes because the database isn't accepting connections yet."

```bash
docker compose ps -a --format "table {{.Service}}\t{{.Status}}"
```

**WHY:** "`-a` includes stopped containers. Without it I wouldn't see that `migrate` ran and exited successfully. `--format` keeps only the columns I care about."

**SEE:** Most services `Up (healthy)`, `migrate` → `Exited (0)`, and **`notifier` → `Restarting (1)`**.

**DO:** In Docker Desktop click **Containers**, expand **orderflow**.

**SAY:** "Same view in Docker Desktop. Everything is green except one: the **notifier is in a restart loop**. That's our first production bug."

---

## 5. MISTAKE: notifier crash loop, volume permissions (Bug 3) (⏱ 14:00 – 17:30)

**DO:** In Docker Desktop, click the **notifier** container → **Logs** tab.

**SAY:** "I'm opening the notifier's logs in Docker Desktop. Same thing in the terminal:"

```bash
docker compose logs notifier --tail 5
```

**WHY:** "`--tail` shows only the last lines. A crash-looping container repeats the same error, so I don't need thousands of lines."

**SEE:** `PermissionError: [Errno 13] Permission denied: '/data/outbox/.write-test'`

**SAY:** "See, here's the mistake: **Permission denied** writing to `/data/outbox`. The notifier checks at startup that it can write, and fails fast. That's on purpose: crashing at startup is better than silently losing the first real notification."

```bash
docker inspect orderflow-notifier-1 --format "restarts={{.RestartCount}} exit={{.State.ExitCode}} user={{.Config.User}}"
```

**WHY:** "`docker inspect` with a Go template pulls exact fields out of the container's JSON: how many times it restarted, the exit code, and which user it runs as."

**SEE:** `restarts=N exit=1 user=10001`

**SAY:** "It runs as user **10001**, which is non-root, as it should be. So who owns the directory?"

```bash
docker run --rm -v orderflow_notifications:/v alpine ls -ldn /v
```

**WHY:** "I can't `exec` into a container that keeps crashing, so I mount the **same volume** into a throwaway Alpine container and inspect it. `-n` shows numeric user IDs."

**SEE:** `drwxr-xr-x  2 0  0 ... /v`

**SAY:** "The volume is owned by user **0**, root. When Docker creates a new named volume, it copies the ownership of the directory it's mounted over **in the image**. This image never created `/data/outbox`, so Docker made it as root, and our non-root user can't write to it. Our task is to create the directory **in the image**, owned by the app user."

```bash
./bugs/toggle.sh 3 fixed
git --no-pager diff services/notifier/Dockerfile
```

**SEE:** Green: a two-line comment and `RUN mkdir -p /data/outbox && chown 10001:10001 /data/outbox`

**SAY:** "One line: create the directory and give it to user 10001. Then Docker copies that ownership into the volume."

**WHY not `chmod 777` or running as root:** "Those make the error go away by removing the security. The right fix is to give ownership to exactly the user that needs it."

```bash
docker compose up -d --build notifier
```

**WHY:** "`--build` rebuilds this one service's image before recreating it. The rest of the stack keeps running."

```bash
docker run --rm -v orderflow_notifications:/v alpine ls -ldn /v
docker compose ps notifier
```

**SEE:** `10001 10001`, and the notifier is `Up (healthy)` (wait a few seconds and repeat `ps` if it still says `starting`).

**BEFORE vs AFTER:**

| | Volume owner | Notifier |
|---|---|---|
| Before | `0:0` (root) | `Restarting (1)`, crash loop |
| After | `10001:10001` | `Up (healthy)` |

**SAY:** "**Earlier** the volume was owned by root and the service crash-looped. **Now** it's owned by 10001 and the service is healthy. One important detail: this worked because the volume was still **empty**. Docker only copies ownership into an empty volume. If it already held data, I'd fix it with a one-off `chown` container, or recreate the volume."

---

## 6. Using the app + distributed tracing (⏱ 17:30 – 21:00)

**DO:** Open **Chrome**, go to **http://localhost:8080**.

**SAY:** "This is the OrderFlow dashboard, served by Nginx behind Traefik. I'll place an order."

**DO:** Leave defaults, click **Place order**. Then click **Place 20 random orders**.

**SAY:** "Each order goes from PENDING to RESERVED to CONFIRMED in about a second, through five services. Some are REJECTED: the monitor has only 5 in stock, on purpose. Some show PAYMENT_FAILED, because the payment simulator declines 10% of cards."

**DO:** Back in Docker Desktop: **Volumes** → **orderflow_notifications** → **Stored data**.

**SAY:** "And here in Docker Desktop I can browse the notifier's volume: one JSON file per notification. That's the volume that was broken a minute ago."

**DO:** In Chrome, new tab: **http://rabbitmq.localhost:8080** (login `orderflow` / `change-me-rabbit`). Click **Queues and Streams**.

**SAY:** "This is RabbitMQ's management UI, routed by Traefik on a hostname. Each service has its own durable queue. Messages are acknowledged only **after** processing succeeds, so a crash means redelivery, not data loss."

**DO:** New tab: **http://jaeger.localhost:8080**. Service: **orders-api** → **Find Traces** → click the top trace.

**SAY:** "And this is the part I like most. One order, **one trace**, across **five containers** in three languages: the Go API, the outbox relay, Python inventory, Node payment, Python notifier. The trace context travels inside the RabbitMQ message headers using the W3C `traceparent` standard. If an order is slow, I can see exactly which container it was waiting on."

**WHY not just logs:** "Logs tell you what each container did. A trace tells you what happened **to one request across all of them**, which is what you actually need when debugging a distributed system."

---

## 7. MISTAKE: slow shutdowns, PID 1 and signals (Bug 1) (⏱ 21:00 – 24:00)

**DO:** Switch back to Docker Desktop.

**SAY:** "Next bug. Every deploy of the payment service felt slow. Let's measure how long it takes to stop."

```bash
docker compose exec payment ps -o pid,user,args
```

**WHY:** "`exec` runs a command inside a running container. `ps` shows that `node` is **PID 1**, the first process in the container."

**SEE:** `1 node node server.js`

```bash
time docker compose stop payment
docker inspect orderflow-payment-1 --format "exit={{.State.ExitCode}}"
```

**SEE:** About **10.8 seconds** total, `exit=137`.

**SAY:** "See, here's the mistake. It took **[read] seconds** and the exit code is **137**. 137 is 128 plus 9, meaning the process was killed with **SIGKILL**. Here's what happened: `docker stop` sends SIGTERM and waits 10 seconds. Node ignored SIGTERM, so Docker had to kill it. Any payment in progress at that moment would just be cut off."

**SAY:** "Why did node ignore it? Because it's **PID 1**. Linux doesn't apply the default 'terminate' action to PID 1. A signal is only handled if the process explicitly registers a handler. Someone removed our handler. Our task is to register it again."

```bash
./bugs/toggle.sh 1 fixed
git --no-pager diff services/payment/server.js
```

**SEE:** Two green lines: `process.on('SIGTERM', () => shutdown('SIGTERM'));` and the same for `SIGINT`.

**SAY:** "The `shutdown` function already existed, it just was never wired up. On SIGTERM it now stops taking new messages, waits for in-flight payments to finish, flushes the traces, and exits cleanly."

**WHY not just `init: true`:** "Adding `init: true` puts `tini` in front as PID 1, and node would die instantly on SIGTERM. That's faster, but it kills in-flight payments mid-way. The handler gives a **graceful drain**. In compose, the other services use `init: true`, and payment deliberately sets `init: false` because it handles signals itself."

```bash
docker compose up -d --build payment
time docker compose stop payment
docker inspect orderflow-payment-1 --format "exit={{.State.ExitCode}}"
docker compose logs payment --tail 3
docker compose start payment
```

**SEE:** About **0.6 seconds** total, `exit=0`, logs show `SIGTERM received, draining` → `shutdown complete`.

**BEFORE vs AFTER:**

| | Stop time (measured) | Exit code | Meaning |
|---|---|---|---|
| Before | **~10.8 s** | **137** | Killed with SIGKILL, in-flight work lost |
| After | **~0.6 s** | **0** | Graceful drain, clean exit |

**SAY:** "**Earlier**, stopping took **[read] seconds** and ended in a SIGKILL. **Now** it's **[read] seconds** with a clean exit code 0. Much faster, and no lost payments."

---

## 8. MISTAKE: scaling doesn't work, DNS caching (Bug 2) (⏱ 24:00 – 27:30)

**DO:** Go to the dashboard tab in Chrome (localhost:8080). Point at the **Payment stats** panel. Then back to Docker Desktop.

```bash
curl -s http://localhost:8080/api/payments/stats
```

**WHY:** "`curl -s` makes one HTTP request silently, without a progress bar, so I see only the response."

**SEE:** Either **`502 Bad Gateway`** or a single hostname.

**SAY:** "We just redeployed payment, so it got a **new IP address**, and now the dashboard's proxy returns a **502**. Let's also scale payment to three replicas, which should spread the load."

```bash
docker compose up -d --no-deps --scale payment=3 payment
```

**WHY:** "`--scale` runs three replicas of the same service. `--no-deps` stops compose from touching the services this one depends on."

```bash
for i in 1 2 3 4 5 6; do curl -s http://localhost:8080/api/payments/stats; echo; done
```

**WHY:** "A small shell loop: six requests in a row, each on its own line."

**SEE:** Still 502, or the **same hostname six times**.

**SAY:** "See, here's the mistake. Three replicas are running, but traffic still goes to one dead or single address. Let me ask Docker's DNS what it knows:"

```bash
docker compose exec dashboard nslookup payment 127.0.0.11
```

**WHY:** "`127.0.0.11` is Docker's **embedded DNS server** inside every container on a user-defined network. I query it directly to see the truth."

**SEE:** **Three** IP addresses.

**SAY:** "Docker DNS correctly returns **three** IPs. The problem is Nginx: when the upstream is written as a fixed hostname, Nginx resolves it **once at startup** and caches that IP forever. It never sees new replicas, and when a container is replaced it keeps sending traffic to a dead IP. Our task is to make Nginx resolve the name again at request time."

```bash
./bugs/toggle.sh 2 fixed
git --no-pager diff services/dashboard/nginx.conf
```

**SEE:** Red: `proxy_pass http://payment:3000/;`. Green: `resolver 127.0.0.11 valid=5s ipv6=off;`, `set $payment_upstream payment:3000;`, a `rewrite`, and `proxy_pass http://$payment_upstream;`.

**SAY:** "When `proxy_pass` uses a **variable**, Nginx resolves it at request time through the `resolver`, which is Docker's DNS, and caches the answer for only 5 seconds. Now it picks up every replica and spreads requests across them."

```bash
docker compose up -d --no-deps --build dashboard
```

**SAY:** "I'll wait a few seconds for the dashboard to become **healthy**, because Traefik only routes to healthy containers."

```bash
docker compose ps dashboard
for i in 1 2 3 4 5 6; do curl -s http://localhost:8080/api/payments/stats; echo; done
```

**SEE:** `Up (healthy)`, then **three different hostnames** rotating. (If you get 404, the dashboard is still `starting`. Wait 5 seconds and repeat.)

**BEFORE vs AFTER:**

| | Result of 6 requests |
|---|---|
| Before | 502 Bad Gateway / same single replica every time |
| After | Spread across **all 3 replicas** |

**SAY:** "**Earlier**, scaling did nothing and a redeploy caused 502s. **Now** requests rotate across all three replicas. In the dashboard, the Payment stats panel now lists three hostnames."

**DO:** Show the dashboard tab in Chrome (three hostnames), then back to Docker Desktop → **Containers**: three `payment` containers.

```bash
docker compose up -d --no-deps --scale payment=1 payment
```

**SAY:** "And I scale back to one to save resources."

---

## 9. Security and isolation (⏱ 27:30 – 31:00)

```bash
docker inspect orderflow-inventory-1 --format "readonly={{.HostConfig.ReadonlyRootfs}} capDrop={{.HostConfig.CapDrop}} user={{.Config.User}} init={{.HostConfig.Init}} memLimit={{.HostConfig.Memory}}"
```

**SEE:** `readonly=true capDrop=[ALL] user=10001 init=true memLimit=100663296`

**SAY:** "This is the hardening baseline from the YAML anchor, applied for real: read-only root filesystem, all capabilities dropped, non-root user, an init process, and a 96 MB memory limit."

**DO:** Docker Desktop → **Containers** → click **inventory** → **Stats** tab.

**SAY:** "And Docker Desktop shows live memory usage against that 96 MB limit."

```bash
docker compose exec inventory touch /app/hack
```

**SEE:** `Read-only file system`

**SAY:** "Even if an attacker gets code execution, they **can't modify the application files**."

```bash
docker compose exec inventory python -c "import urllib.request; urllib.request.urlopen('https://example.com', timeout=3)"
```

**SEE:** `Temporary failure in name resolution`

**SAY:** "The backend network is `internal`, so this container **cannot reach the internet** at all. Even compromised code can't send data out or download a second-stage payload."

```bash
docker port orderflow-postgres-1
```

**SEE:** Empty output.

**SAY:** "And Postgres publishes **no ports**. It's unreachable from my Mac. Only Traefik is exposed."

**WHY `docker port` and not a port scan:** "I'm asking Docker directly what this container publishes. A port test on localhost can be fooled by something else running on the host, like a local Postgres install."

### Debugging a container without a shell

```bash
docker compose exec orders sh
```

**SEE:** `executable file not found`

**SAY:** "The Go API is distroless, so there's no shell to exec into. Good for security, but how do I debug it? With `docker debug`:"

```bash
docker debug orderflow-orders-1
```

**DO:** Inside, type `ps aux`, then `ls /`, then `exit`.

**SAY:** "`docker debug` attaches a toolbox shell to the container **without modifying the image**. I can see the processes and the filesystem, and when I exit, the tools disappear. Production images stay minimal, and I can still debug them."

**WHY not putting curl/bash in the image "for debugging":** "Every tool you ship for yourself is also shipped for an attacker, and it adds CVEs. Bring the tools to the container; don't bake them in."

### Supply-chain scan with Docker Scout

```bash
docker scout quickview orderflow/orders:naive
docker scout quickview orderflow/orders:v1
```

**DO:** Also open Docker Desktop → **Images** → click `orderflow/orders:v1` to show the Scout view in the GUI.

**SAY:** "Docker Scout builds an SBOM, a full list of packages in each image, and matches it against known vulnerabilities. Look at the difference: the naive image based on the full Go image has **[read the number from screen]** vulnerabilities. The distroless image has **[read the number]**. **Earlier**, a big attack surface. **Now**, almost nothing to patch."

**SAY:** "One more security detail: Traefik needs the Docker API to discover containers. Mounting `docker.sock` directly into an internet-facing proxy is effectively root on the host. So Traefik talks to a **socket proxy** that only allows **read-only** container queries, on an isolated network."

---

## 10. Zero-downtime rolling update (⏱ 31:00 – 34:00)

**DO:** Open a **second terminal**: in the Docker Desktop terminal panel click **+** (new terminal tab). If your Docker Desktop version has no **+**, press **Cmd + Space**, open **Terminal**, and place it next to Docker Desktop.

**SAY:** "Now a deployment. In the second terminal I'll send about ten requests per second to the API and count failures. In the first one I'll roll out version 2."

**DO (second terminal):**
```bash
cd ~/orderflow
./scripts/traffic.sh 50
```

**DO (first terminal, immediately):**
```bash
./scripts/rolling-update.sh v2
```

**SAY (while it runs):** "The script builds the v2 image, starts v2 containers **next to** v1, waits until Docker reports them **healthy**, because Traefik only routes to healthy containers, and then gracefully stops v1. If v2 never becomes healthy, it **rolls back** automatically."

**SEE:** In the traffic terminal, versions shift from `v1=...` to `v2=...` and the last line is **`RESULT: ... requests, 0 failed`**. In Docker Desktop → Containers you briefly see two `orders` containers. The dashboard badge in Chrome switches to `api v2`.

**SAY:** "**Zero** failed requests while the version changed underneath."

**SAY (the lesson-learned story, good experience signal):** "When I first built this, the rollout had **1 failed request out of 392**. The old container got SIGTERM, but Traefik only finds out a container is gone **after it exits**, so for a moment it still sent traffic to a container that was shutting down. I fixed it with the **pre-stop drain** pattern: on SIGTERM the API first **fails its health check while still serving**, Traefik's active health check removes it within a second, and only then does it stop accepting connections. **Before**: 1 failure in 392. **After**: 0 failures in 451, and 0 in 412 on a second run."

---

## 11. Monitoring (optional, skip if over 36 min) (⏱ 34:00 – 35:30)

```bash
docker compose --profile monitoring up -d
```

**WHY:** "Prometheus and Grafana are in a compose **profile**, so they only start when I ask for them. Developers who don't need monitoring don't pay for it in RAM."

**DO:** In Chrome open **http://grafana.localhost:8080** → Dashboards → OrderFlow → **OrderFlow overview**. Click **Place 20 random orders** in the dashboard tab and come back.

**SAY:** "Orders per second, payments by result, API latency p95, and Traefik status codes. Prometheus finds the replicas through **Docker DNS service discovery**, so a scaled service is scraped per-replica with no config change."

---

## 12. Wrap-up (⏱ 35:30 – 36:30)

```bash
docker compose --profile monitoring down
```

**WHY not `down -v`:** "`down` removes containers and networks but **keeps volumes**, so my data survives. `down -v` would delete the database, which is fine for a reset but dangerous out of habit."

**DO:** Docker Desktop → **Containers**: empty again. **Volumes**: still there.

**SAY:** "To recap what we fixed today:"

| Problem | Before | After |
|---|---|---|
| Image size (Go API) | ~1.9 GB, root, compiler included | ~30 MB, non-root, no shell |
| Rebuild after 1-line change | ~14 s | ~2.4 s |
| Notifier volume permissions | crash loop, owner root | healthy, owner 10001 |
| Payment shutdown | ~10.8 s, SIGKILL (137) | ~0.6 s, clean exit (0) |
| Scaling behind Nginx | 502 / one replica | all 3 replicas |
| Rolling deploy | 1 failed of 392 | 0 failed |

(Replace the numbers with the ones you got on camera.)

**SAY:** "Multi-stage builds, BuildKit caching, Bake, compose health-gated startup, network isolation, secrets, hardening, distributed tracing, and zero-downtime deploys. That's how I run containers in production. Thanks for watching."

**DO:** Stop recording.

---

## After recording: reset for another take

Run the **"Before every take"** block from section 0.

If something goes wrong mid-recording, every fix can also be applied on its own:

```bash
./bugs/toggle.sh 3 fixed
```

(1 = signals, 2 = DNS, 3 = volume, 4 = build cache)

## Time budget summary

| # | Section | Budget |
|---|---|---|
| 1 | Intro + opening the tools | 2:30 |
| 2 | Architecture tour | 2:30 |
| 3 | Images, size, Bug 4, multi-arch | 6:00 |
| 4 | Start the stack | 3:00 |
| 5 | Bug 3: volume permissions | 3:30 |
| 6 | App + tracing | 3:30 |
| 7 | Bug 1: PID 1 / signals | 3:00 |
| 8 | Bug 2: DNS caching | 3:30 |
| 9 | Security, docker debug, Scout | 3:30 |
| 10 | Rolling update | 3:00 |
| 11 | Monitoring (optional) | 1:30 |
| 12 | Wrap-up | 1:00 |
| | **Total** | **~36:30** (35:00 without section 11) |
