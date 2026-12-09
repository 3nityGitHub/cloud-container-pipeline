# java-mysql-app

A Java (Gradle) web app backed by MySQL, containerised with a multi-stage Dockerfile, run with Docker Compose, and published to a **private Amazon ECR registry** with **version-tagged releases and tested rollback**.

Part of [cloud-container-pipeline](https://github.com/3nityGitHub/cloud-container-pipeline) — Weeks 4–7 of my DevOps programme: cloud server → artifact repository → containers → registry & deploy.

---

## Status

| Capability | Status |
|---|---|
| Multi-stage image (JDK to build, JRE to run) | ✅ Done |
| Private registry — Amazon ECR (`eu-west-2`), tags `1.6`, `1.7` | ✅ Done |
| Stack pulls app image from ECR (verified with local images deleted) | ✅ Done |
| Rollback by version tag — tested | ✅ Done |
| Database not exposed outside the Docker network | ✅ Done |
| Deploy to EC2, pulling from ECR via IAM role (no stored keys) | ⏳ Next |
| Trivy image scan + triage | ⏳ Next |

---

## Architecture

```
  MacBook (build)                 Amazon ECR (private)                  Docker host
 ┌──────────────────┐  push     ┌───────────────────────────────┐ pull ┌──────────────────────────────┐
 │ docker build     │ ────────▶ │ 361769596212.dkr.ecr.         │ ───▶ │ docker compose up -d         │
 │ --platform amd64 │  (1.7)    │ eu-west-2.amazonaws.com/      │      │  ├─ java-app    :8080        │
 └──────────────────┘           │ java-mysql-app:1.6, 1.7       │      │  ├─ mysql       internal only│
                                └───────────────────────────────┘      │  └─ phpmyadmin  :8083        │
                                                                       └──────────────────────────────┘
```

| Service      | Image                                          | Exposed           |
|--------------|------------------------------------------------|-------------------|
| `java-app`   | `${REGISTRY}/java-mysql-app:${APP_TAG}` (ECR)  | `8080`            |
| `mysql`      | `mysql:8.0`                                    | No — internal network only |
| `phpmyadmin` | `phpmyadmin:5.2`                               | `8083`            |

---

## Configuration

Settings live in `.env`, which is **git-ignored** (secrets never enter Git or the image). Copy the template:

```bash
cp .env.example .env
```

```env
REGISTRY=361769596212.dkr.ecr.eu-west-2.amazonaws.com
APP_TAG=1.7
DB_USER=
DB_PWD=
DB_NAME=
MYSQL_ROOT_PASSWORD=
```

`APP_TAG` decides which release runs — it's the rollback lever.

---

## Image

Multi-stage `Dockerfile`:

| Stage | Base image | Why |
|---|---|---|
| build | `gradle:8-jdk17` | Full JDK + Gradle to compile the JAR |
| runtime | `eclipse-temurin:17-jre` | JRE only — no compiler or build tools shipped, smaller attack surface |

---

## Build & publish to ECR

```bash
REG=361769596212.dkr.ecr.eu-west-2.amazonaws.com

aws sts get-caller-identity          # confirm the right AWS account BEFORE creating anything
aws ecr get-login-password --region eu-west-2 \
  | docker login --username AWS --password-stdin $REG   # token valid 12 hours

docker build --platform linux/amd64 -t $REG/java-mysql-app:1.7 .
docker push $REG/java-mysql-app:1.7
aws ecr list-images --repository-name java-mysql-app --region eu-west-2
```

### Apple Silicon lesson (arm64 vs amd64)

The image is built for `linux/amd64` (what EC2 runs). Pulling it on an M-series Mac failed with:

```
no matching manifest for linux/arm64/v8 in the manifest list entries
```

Docker asks the registry for the host's native platform (arm64), and only amd64 existed.
**Current fix:** `platform: linux/amd64` on the `java-app` service, so the Mac runs it under emulation.
**Proper fix (planned):** a multi-arch build so one tag serves both:

```bash
docker buildx build --platform linux/amd64,linux/arm64 -t $REG/java-mysql-app:1.7 --push .
```

---

## Run

```bash
docker compose pull
docker compose up -d
docker compose ps
```

App: `http://localhost:8080` · phpMyAdmin: `http://localhost:8083`

Verified the image really comes from ECR by deleting local copies first (`docker rmi java-mysql-app:1.6 java-mysql-app:1.7`) and pulling fresh.

---

## Rollback

Every release is a version tag (`1.6`, `1.7`, …), never `latest`. The running version is one line in `.env`:

```env
APP_TAG=1.7
```

To roll back: set `APP_TAG` to the last good tag and run `docker compose up -d`.
Compose compares desired vs running state and recreates **only** the app container — MySQL and its data volume are untouched.

**Tested:** 1.7 → 1.6

```bash
time (sed -i '' 's/APP_TAG=1.7/APP_TAG=1.6/' .env && docker compose up -d)
```

| Evidence | Before | After |
|---|---|---|
| `java-app` image | `java-mysql-app:1.7` | `java-mysql-app:1.6` |
| `java-app` created | 12 min ago | 10 s ago (recreated) |
| `mysql` created | 13 min ago | 13 min ago (untouched) |
| Container swap time | — | **1.5 s** |

**Why tags, not rebuilds:** the old image already exists and is known-good. Rebuilding old code under pressure produces a *new*, untested image. With `latest` there is no previous version to point back to.

---

## Docker best practices applied

1. **Version tags, never `latest`** — every deploy is reproducible and reversible (app *and* phpMyAdmin are pinned).
2. **No secrets in Git or the image** — injected at runtime from a git-ignored `.env`; history checked clean (`git log --all -- .env` is empty).
3. **Multi-stage build, JRE-only runtime** — build tools don't ship to production.
4. **Private registry** — images live in ECR, not on a laptop; access controlled by IAM.
5. **Database not exposed** — MySQL has no published port; only the app reaches it over the internal Compose network.
6. **Named volume for MySQL** — data survives container recreation and rollbacks.
7. **Explicit target platform** — `amd64` build for cloud servers; arm64/amd64 mismatch documented.

---

## Deploy to EC2 — next

Plan: EC2 in `eu-west-2` with an IAM **instance role** (`AmazonEC2ContainerRegistryReadOnly`) so the server pulls from ECR with **no access keys stored on it**; security group opens only 22 (my IP), 8080 and 8083.

## Image scan (Trivy) — next

```bash
trivy image --severity HIGH,CRITICAL $REG/java-mysql-app:1.7
```

Findings and the fix/accept decision for each will be recorded here.

---

## Teardown

```bash
docker compose down        # remove containers, keep data
docker compose down -v     # also delete the MySQL volume (destroys data)
```
