# Cloud-to-Container Pipeline

An end-to-end DevOps project that takes applications from **source code → versioned artifact → container image → running on AWS**, with least-privilege access at every step and no secrets in Git.

| Phase | Focus | Outcome |
|---|---|---|
| 1 | Cloud server | Node.js app deployed on AWS EC2, locked down by security groups |
| 2 | Artifact management | Nexus repositories with per-team access and a scripted deploy from the Nexus REST API |
| 3 | Containerised deployment | Java + MySQL + phpMyAdmin run on EC2 from one `docker compose up`, with the app image pulled from a self-hosted Nexus Docker registry |

---

## Architecture

```mermaid
flowchart LR
    subgraph Mac["Developer Mac (Apple Silicon)"]
        B["docker build --platform linux/amd64"]
    end

    subgraph VPC["AWS VPC (us-east-1)"]
        subgraph N["nexus-server · t3.medium · 30 GB"]
            NX["Nexus Repository<br/>:8081 web UI<br/>:8085 docker-hosted"]
        end
        subgraph A["app-server · t3.small · Elastic IP"]
            APP["java-app :8080"]
            DB[("MySQL 8.0<br/>named volume")]
            PMA["phpMyAdmin :8083"]
        end
    end

    U(("Browser"))

    B -- "docker push (docker-publisher)" --> NX
    NX -- "docker pull via PRIVATE IP<br/>(docker-deploy, SG-to-SG rule)" --> APP
    APP -- "DB_SERVER=mysql" --> DB
    PMA -- "PMA_HOST=mysql" --> DB
    U -- ":8080 / :8083 (my IP only)" --> APP
    U --> PMA
```

---

## Repository layout

```
cloud-container-pipeline/
├── developer-projects/
│   ├── app/                    # Node.js app (Phases 1–2)
│   └── scripts/
│       └── fetch-and-run.sh    # pulls the newest artifact from Nexus and runs it
├── java-mysql-app/             # Java + MySQL app (Phase 3)
│   ├── Dockerfile              # multi-stage, non-root
│   ├── .dockerignore
│   ├── docker-compose.yaml     # app + mysql + phpmyadmin
│   ├── .env.example            # variable names only, no real values
│   └── src/ …
├── .gitignore                  # node_modules/, *.tgz, .env, .DS_Store
└── README.md
```

---

## Phase 1: Cloud server (AWS EC2)

- Deployed the Node.js app to an EC2 instance.
- Inbound access is limited to **my own IP** (`/32`), never `0.0.0.0/0` (the whole internet).
- Lesson: home broadband IPs change, so "My IP" rules need refreshing. That's one reason teams use a VPN or bastion host with a fixed IP.

---

## Phase 2: Artifact management (Nexus)

**Why:** servers should run a **finished, versioned build**, not rebuild from source. Built packages (`.tgz`, `.jar`) don't belong in Git, so they live in an artifact repository.

### Least-privilege access

| User | Repository | Access |
|---|---|---|
| `team1` (Node team) | `npm-hosted` (own blob store `npm-blob`) | add / edit / read / browse |
| `team2` (Java team) | `maven-snapshots` | add / edit / read / browse |
| `deploy-user` | both | **read / browse only** |

- Every role uses Nexus **view** privileges (access to repo *contents*), never **admin** privileges (access to repo *configuration*).
- **Tested, not assumed:** `deploy-user` downloads fine but gets **403** when it tries to upload.

### Deploy script: `developer-projects/scripts/fetch-and-run.sh`

1. Refuses to run unless `NEXUS_PASS` is set in the environment. No credentials in code.
2. Queries the Nexus REST API for `npm-hosted`, sorted **newest version first**.
3. Extracts the download URL with `jq`, and stops if the repo is empty.
4. Downloads it as the read-only user into a fresh working folder.
5. Unpacks, runs `npm install --omit=dev`, and starts the app.

Safety: `set -euo pipefail` (stop on any error, unset variable or failed pipe), and `curl -f` (an HTTP error stops the script instead of saving an error page as the artifact).

### Result: fixing what shipped to production

The first scripted deploy installed 372 packages for a small Express app, because the test framework (`jest`) was listed as a runtime dependency. I moved it to `devDependencies` and limited the package to runtime files with `"files"`:

| | v1.0.1 | v1.0.2 |
|---|---|---|
| Packages installed | 372 | **65** (−82%) |
| Vulnerabilities | 19 | **0** |
| Install time | 15s | **2s** |

The script picked up v1.0.2 **by itself**, which also proved the "newest version" logic.

---

## Phase 3: Containerised deployment (Docker)

### Configuration through environment variables
The app reads `DB_USER`, `DB_PWD`, `DB_SERVER` and `DB_NAME`, never hard-coded values. The same image runs on a laptop and on a server; only the `.env` changes.

### Dockerfile: multi-stage and non-root
- **Build stage:** `gradle:8-jdk17` compiles the jar.
- **Run stage:** `eclipse-temurin:17-jre`, with only the runtime and the jar. Gradle and the JDK never ship.
- Runs as **`appuser`, not root**. Checked with `docker exec <container> whoami`.
- `.dockerignore` keeps `.env` out of the image, so passwords can't be baked in.

### Docker Compose
- **MySQL** with a **named volume**, so data survives `docker compose down` / `up`.
- A **healthcheck** (`mysqladmin ping`), with `depends_on: condition: service_healthy`, so the app only starts once MySQL actually answers, not just once its container has started.
- Containers find each other by **service name** (`DB_SERVER=mysql`, `PMA_HOST=mysql`). Inside a container, `localhost` means that container itself.
- Every value comes from `.env` (git-ignored). `.env.example` documents the variable names.

### Private registry flow
1. Build for the server's chip type on an Apple Silicon Mac: `docker build --platform linux/amd64`.
2. Push to the Nexus `docker-hosted` repo on port **8085** as **`docker-publisher`** (push rights only).
3. The app server pulls as **`docker-deploy`** (read only) through Nexus's **private IP**. The `nexus-sg` rule allows port 8085 from `app-sg` (security-group-to-security-group), so no public path is needed.
4. Both Docker clients mark the registry as `insecure-registries`, because Nexus serves plain HTTP. In production you'd put HTTPS in front of it.

### Running it
```bash
# on the app server
cp .env.example .env && nano .env && chmod 600 .env
docker login <nexus-private-ip>:8085      # docker-deploy
docker compose up -d
docker compose ps                         # mysql (healthy) → java-app Up
```
App: `http://<app-server-ip>:8080` · phpMyAdmin: `http://<app-server-ip>:8083`

---

## Debugging log

Real problems hit during the build, how each was diagnosed, and the fix.

| Symptom | Diagnosis | Fix |
|---|---|---|
| SSH timed out to a new instance | The "My IP" rule had filled in my **IPv6** address; SSH connects over IPv4 | Replaced it with an IPv4 `/32` rule (AWS won't convert a rule, so delete and re-add) |
| `docker login` → **403**, all permissions looked right | `curl localhost:8085/v2/` **on the Nexus server** returned `000`: **nothing was listening** on 8085. The 403 came from Docker Desktop's proxy, not Nexus | Saved the HTTP connector (port 8085) on the `docker-hosted` repo. Lesson: test from the inside out |
| App server timed out pulling from Nexus | The 8085 rule had been added to `app-sg`. Inbound rules belong on the server **receiving** the connection | Added the 8085 rule to `nexus-sg` with source `app-sg` |
| Push timed out on the largest layer | Nexus root disk was the **8 GB default and 69% full** | Grew the EBS volume to 30 GB **with the server running**: `growpart` → `resize2fs` |
| Push failed: "not authorized" after layers uploaded | The Mac was logged in as the **pull-only** `docker-deploy` user: it could read but not upload | `docker logout`, then `docker login -u docker-publisher` |
| Everything broke after a stop/start | The instances got **new public IPs**; the old ones were in image tags and settings | Elastic IP for the app server. Server-to-server traffic uses private IPs, which don't change |
| App image was built but contained the wrong host | `sed` replaced nothing, and `grep` printed nothing; Docker reused every cached layer | Checked `grep` output before building; new content means a new tag (`1.2` → `1.3`) |
| `UnknownHostException: null` | The `DB_*` variables weren't exported in that terminal session | Set them again in the session; later moved everything into `.env` |
| Upload commits occasionally time out | Small Nexus instance is slow to confirm large layers; the layer is actually saved | Retry, and use `max-concurrent-uploads: 1` |

---

## Security choices

- **No secrets in Git:** `.env` is git-ignored, credentials live in the environment or home-directory config (`~/.m2/settings.xml`, `~/.npmrc`), and `.env.example` holds placeholders only.
- **Least privilege everywhere:** separate users for publishing and for deploying, per team and per repo.
- **Containers run as non-root.**
- **Network:** admin ports allow only my IP, and server-to-server traffic uses private IPs with SG-to-SG rules.
- **Known trade-offs (lab only):** the registry uses plain HTTP, and `docker login` stores credentials unencrypted on the server. In production: HTTPS on the registry, a credential helper, or ECR with an IAM role.

---

## Cost hygiene
- Stop both instances when not in use.
- **Elastic IPs charge until released.** When finished: disassociate → release, then terminate the instances.

---

## Tech
AWS (EC2, EBS, security groups, Elastic IP) · Linux · Bash · Node.js / npm · Java / Gradle / Maven · Sonatype Nexus Repository · Docker · Docker Compose · MySQL · Git
## CI pipeline (Jenkins)

Every change to this repo is built, tested, scanned and — on `main` only — published to private ECR by a Jenkins pipeline defined as code in [`Jenkinsfile`](Jenkinsfile).

### Pipeline stages

| Stage | What happens | Fails when |
|---|---|---|
| **Checkout** | Pulls the commit that triggered the build | — |
| **Build & test** | Multi-stage `docker build --platform linux/amd64`; Gradle runs the unit tests inside the build stage | A test fails or the build breaks — no image is produced |
| **Scan** | Trivy `--severity HIGH,CRITICAL --exit-code 1`; consciously accepted CVEs listed with reasons in [`java-mysql-app/.trivyignore`](java-mysql-app/.trivyignore) | Any **new** HIGH/CRITICAL finding |
| **Push** | Logs in to ECR and pushes `ci-<build>` — **`main` branch only** | Auth or registry error |
| **post** | Logs out of ECR and deletes the local image, pass or fail | — |

### Evidence

| Test | Result |
|---|---|
| Green run | Build #2: all stages passed; `ci-2` pushed to ECR |
| Gate test | Removed `CVE-2026-47884` from `.trivyignore` → **Scan red, Push skipped, no `ci-3` in ECR**. Reverted with `git revert` so the test stays in history. |
| Multibranch | `feature/ci-test` built and scanned; `Stage "Push" skipped due to when conditional`. `main` pushed. |

![Green pipeline](docs/jenkins-green.png)
![Release blocked by the scan gate](docs/jenkins-blocked-by-scan.png)

### Jenkins setup

- **Jenkins 2.541.3 LTS** in Docker on my Mac, with data in a `jenkins_home` volume.
- Custom image [`jenkins/Dockerfile`](jenkins/Dockerfile), **pinned** to `2.541.3-lts-jdk17`, adding the Docker CLI + buildx, AWS CLI v2 and Trivy `0.76.2`. Runs as the **non-root** `jenkins` user.
- Builds use the host's Docker daemon through `/var/run/docker.sock` (Docker-outside-of-Docker), with `--group-add 0` instead of running Jenkins as root.

> **Trade-off, stated plainly:** access to the Docker socket is effectively root on the host. Acceptable for a single-user laptop lab; in production builds would run on isolated, disposable agents or a daemonless builder (Kaniko / BuildKit), never on the controller.

### Credentials — least privilege

- Dedicated IAM user `jenkins-ecr-push` with an **inline policy scoped to this one repository ARN**: upload and push only — no delete, no other repos. `ecr:GetAuthorizationToken` is the only `"*"` action, because AWS doesn't allow scoping it.
- Keys live only in the **Jenkins credentials store** (`aws-ecr-access-key-id`, `aws-ecr-secret-access-key`), injected with `withCredentials` and masked in logs.
- Shell steps use **single quotes**, so the shell — not Groovy — expands secrets, and they can't leak into the command string.
- A laptop Jenkins has no role to assume, so a scoped key is the honest option here. On EC2 I'd use an instance role (as in the Week 7 deploy); on GitHub Actions, OIDC.

### Incident: build failed with `read-only file system`

The first run died mid-scan. Docker's virtual disk had filled (Mac at 98%, 3.6 GB free) and Docker switched it to read-only. Restarted Docker Desktop, then reclaimed **~14 GB** safely — build cache (10.8 GB → 0), an old buildx builder, a stale minikube volume and orphaned anonymous volumes — while keeping `jenkins_home` and the MySQL data volume. Free disk went 3.6 GB → 22 GB, and the rerun passed.

### Follow-ups

- [ ] **Tag collision:** each job counts builds from 1, so two jobs can both produce `ci-1`. Enable **ECR tag immutability** and switch to semantic versions (Week 9).
- [ ] Trigger builds automatically from GitHub webhooks (Week 9).
- [ ] Move builds off the controller onto agents; 0 executors on the built-in node.
- [ ] Quieten apt output in the app Dockerfile (`DEBIAN_FRONTEND=noninteractive`, `apt-get -qq`).
- [ ] Clear Gradle deprecation warnings before Gradle 9.
## Automated releases (Week 9)

A `git push` to `main` now produces a versioned, scanned image in ECR and records that version in Git — with no clicks. Pipeline logic lives in a separate, versioned [Jenkins Shared Library](https://github.com/3nityGitHub/jenkins-shared-library).

### How a release happens

```
git push
  -> GitHub webhook (HMAC-signed with a shared secret)
  -> smee relay (outbound connection from my Mac; Jenkins never exposed)
  -> Jenkins /github-webhook/  -> GitHub Branch Source picks the branch
  -> Loading library talium-shared-lib@v1.0.0
  -> CI-commit guard        stop if the last commit says [ci skip]
  -> Version                main: bump PATCH in build.gradle (1.8.1 -> 1.8.2)
                            branches: 0.0.0-<branch>-<build>, never pushed
  -> Build & test           multi-stage docker build; Gradle runs the tests
  -> Scan                   Trivy HIGH/CRITICAL gate
  -> Push                   x.y.z to ECR (immutable tags) - main only
  -> Commit version         "ci: release x.y.z [ci skip]" pushed back to main
       -> webhook fires again -> guard sees [ci skip] -> NOT_BUILT (no loop)
```

### Evidence

| Capability | Proof |
|---|---|
| **Tag immutability** | `ImageTagAlreadyExistsException: The image tag '1.7' already exists … cannot be overwritten because the tag is immutable.` |
| **Caught a real collision** | The new Multibranch `main` job reached build #2 and tried to push `ci-2` — already taken by the old job. ECR rejected it instead of overwriting a release. |
| **Webhook trigger** | Builds show *"Push event to branch main"*, not *"Started by user"*. |
| **Auto-versioning** | `1.8.0 → 1.8.1 → 1.8.2`; each version is in ECR and committed by `jenkins-ci`. |
| **No CI loop** | Each `ci: release … [ci skip]` commit triggers a build that ends **NOT_BUILT** at the guard. |
| **Shared library** | Console: `Loading library talium-shared-lib@v1.0.0` → checked out `a0ddfa0`, the commit the tag points to. |
| **DRY** | Moving to the library: **+12 / −45 lines** in the Jenkinsfile; no shell code left in it. |

```
ac9a550 ci: release 1.8.2 [ci skip]
1cf739e Week 9: Jenkinsfile uses talium-shared-lib@v1.0.0
f376381 ci: release 1.8.1 [ci skip]
0ba6d14 Remove unused pebble binary (5 HIGH Go stdlib CVEs, caught by scan gate)
2c6b2cc Week 9: semantic versioning with commit-back and CI-loop guard
```

![Versioned release followed by a skipped CI build](docs/version-and-no-loop.png)
![Immutability blocking a duplicate tag](docs/immutability-blocked-ci-2.png)
![Webhook delivery](docs/webhook-delivery.png)
![Shared library loaded at the pinned tag](docs/shared-library-loaded.png)

### Why a shared library (DRY pipelines)

Build, scan, push-to-ECR, version bump and commit-back are steps in `jenkins-shared-library/vars/`. Any service's Jenkinsfile imports them with `@Library('talium-shared-lib@v1.0.0') _` and becomes configuration only. Fix a step once → every pipeline gets it on its next library upgrade.

- **Pinned to a tag**, like an image: a library change can't silently break every pipeline; consumers upgrade on purpose via PR.
- **Trusted global library** — runs outside the Groovy sandbox with full Jenkins rights, so its repo is the most sensitive code in CI: changes go through PRs.
- **Groovy orchestrates, shell does the work** — the version bump is a real script in `resources/`, loaded with `libraryResource`. Secrets only ever reach `sh` through single quotes + `withCredentials`/`withEnv`, so Jenkins masks them (`https://3nityGithub:****@github.com/…` in the log).

### Security choices

- **Webhook secret** — GitHub signs every payload with HMAC-SHA256; Jenkins rejects anything unsigned or mis-signed.
- **Relay, not a tunnel** — the smee client connects outbound and replays events locally; the Jenkins login page is never on the internet. Dev only — production Jenkins gets a real HTTPS endpoint.
- **Fine-grained GitHub token** — one repository; Contents (read/write), Commit statuses (read/write), Metadata; 90-day expiry.
- **Commit-back only on `main`**, after a successful push — Git never records a version that isn't in ECR.

### Incidents found and fixed this week

| Incident | Cause | Fix |
|---|---|---|
| Webhook returned **405** | smee-client v5 stripped the trailing slash; Jenkins 302-redirected to `/github-webhook/` and the client re-sent the request as **GET** | Pinned `smee-client@2`, which keeps the path → **200** |
| Release **blocked by the scan gate** | 5 new HIGH Go stdlib CVEs (CVE-2026-97044, -97047, -97048, -97049, -97053) in `/usr/bin/pebble` in the base image — published between two builds | Confirmed it wasn't installed by apt and isn't the entrypoint; **removed the unused binary** (`RUN rm -f /usr/bin/pebble`) instead of suppressing the findings |
| Versioned build would break the Dockerfile | `COPY *-SNAPSHOT.jar` stops matching once the version is `1.8.x`; Spring Boot also builds a second "plain" JAR | `jar { enabled = false }` + `COPY … *.jar` |
| Bump-script test: `Operation not permitted` | Test file copied in by `docker cp` was root-owned in sticky-bit `/tmp`; `sed -i` can't rename over it | Test on a `jenkins`-owned copy — not an issue in the real workspace |

### Follow-ups

- [ ] Branch protection + required PR review on `jenkins-shared-library`
- [ ] ECR lifecycle policy for the legacy `ci-*` tags and untagged layers (Week 29)
- [ ] Production webhook endpoint (HTTPS, allow-listed) instead of a relay
- [ ] Replace the GitHub token and AWS keys with short-lived identities (Week 27)
- [ ] Consider tag-derived versions (`git describe`) to avoid commit-back entirely
