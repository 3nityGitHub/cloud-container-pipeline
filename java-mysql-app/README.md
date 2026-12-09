# java-mysql-app

A Java (Spring Boot / Gradle) web app backed by MySQL — containerised with a multi-stage Dockerfile, published to a **private Amazon ECR registry** with **version-tagged releases**, deployed to **EC2 using an IAM role (no stored keys)**, scanned with **Trivy**, and **rolled back by tag** in 1.5 seconds.

Part of [cloud-container-pipeline](https://github.com/3nityGitHub/cloud-container-pipeline) — Weeks 4–7 of my DevOps programme: cloud server → artifact repository → containers → registry & deploy.

---

## Highlights

| Capability | Evidence |
|---|---|
| Private registry | ECR `eu-west-2`, releases `1.6`, `1.7`, `1.8` |
| Keyless deploy to EC2 | Server identity: `assumed-role/java-app-ec2-ecr/i-…` — no access keys on the host |
| Least-privilege IAM | Role is ECR **read-only**; it was denied `ec2:TerminateInstances` when tried from the instance |
| Tested rollback | 1.7 → 1.6 in **1.5 s**, database untouched |
| Vulnerability scanning | Trivy: 4 HIGH (glibc) **fixed** in 1.8; 2 CRITICAL (Spring) **triaged as not exploitable** |
| Database not exposed | MySQL has no published port; only the app reaches it |

---

## Architecture

```
  MacBook (build + scan)          Amazon ECR (private)              EC2  t3.small · Amazon Linux 2023
 ┌────────────────────┐  push   ┌──────────────────────────┐ pull  ┌─────────────────────────────────┐
 │ docker build       │ ──────▶ │ java-mysql-app           │ ────▶ │ IAM role: ECR read-only (IMDSv2)│
 │ --platform amd64   │         │ 1.6 · 1.7 · 1.8          │       │ docker compose up -d            │
 │ trivy image (gate) │         └──────────────────────────┘       │  ├─ java-app    :8080           │
 └────────────────────┘                                            │  ├─ mysql       internal only   │
                                                                   │  └─ phpmyadmin  :8083           │
                                                                   └─────────────────────────────────┘
                                         Security group: 22 / 8080 / 8083 from my IP (/32) only
```

| Service      | Image                                          | Exposed |
|--------------|------------------------------------------------|---------|
| `java-app`   | `${REGISTRY}/java-mysql-app:${APP_TAG}` (ECR)  | `8080` |
| `mysql`      | `mysql:8.0` + named volume                     | No — internal network only |
| `phpmyadmin` | `phpmyadmin:5.2`                               | `8083` |

---

## Configuration

Settings live in `.env`, which is **git-ignored** — secrets never enter Git or the image (`git log --all -- .env` is empty). Start from the template:

```bash
cp .env.example .env   # then fill in the blank secrets
```

```env
REGISTRY=361769596212.dkr.ecr.eu-west-2.amazonaws.com
APP_TAG=1.8
DB_USER=appuser
DB_PWD=
DB_NAME=
MYSQL_ROOT_PASSWORD=
```

`APP_TAG` decides which release runs — it is the rollback lever.

---

## Image

Multi-stage `Dockerfile`:

| Stage | Base | Purpose |
|---|---|---|
| build | `gradle:8-jdk17` | Compile the JAR with the full JDK + Gradle |
| runtime | `eclipse-temurin:17-jre` | JRE only; OS patched at build time; runs as non-root `appuser` |

The runtime stage patches the OS layer on every build:

```dockerfile
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
```

Trade-off: builds are slightly less reproducible (patches are "newest that day"), in exchange for not waiting on upstream base-image rebuilds for security fixes.

---

## Build → scan → publish

Scan **before** push — an image that fails the scan never reaches the registry.

```bash
REG=361769596212.dkr.ecr.eu-west-2.amazonaws.com

aws sts get-caller-identity                    # confirm the right account first
docker build --pull --platform linux/amd64 -t $REG/java-mysql-app:1.8 .
trivy image --platform linux/amd64 --severity HIGH,CRITICAL $REG/java-mysql-app:1.8
aws ecr get-login-password --region eu-west-2 \
  | docker login --username AWS --password-stdin $REG   # token lasts 12 hours
docker push $REG/java-mysql-app:1.8
```

---

## Security scan (Trivy 0.76) — triage

| Layer | Finding | Severity | Decision |
|---|---|---|---|
| OS (Ubuntu 26.04) | CVE-2026-136270 — glibc (`libc6`, `libc-bin`, `locales`, `libc-gconv-modules-extra`) | 4 × HIGH | **Fixed in 1.8.** `--pull` alone didn't help — upstream image not yet rebuilt — so the OS is patched in the Dockerfile. 1.7: 4 HIGH → 1.8: 0. |
| App (`spring-webmvc` 6.2.19) | CVE-2026-47884 — RCE via `XsltView` | CRITICAL | **Accepted risk.** App does not use `XsltView`. |
| App (`spring-webmvc` 6.2.19) | CVE-2026-47890 — SSE stream corruption | CRITICAL | **Accepted risk.** App does not use Server-Sent Events. |

How exposure was checked:

```bash
grep -rnE "XsltView|SseEmitter|ServerSentEvent|text/event-stream" src/ || echo "NOT USED"
# → NOT USED
```

Severity says how bad a flaw *could* be; exploitability says whether it matters *here*. The fix requires Spring Framework 7 (Spring Boot 4 — currently on 3.5.14), a major upgrade, so it is tracked as a follow-up rather than rushed.

**Follow-up:** upgrade to Spring Boot 4.x and re-scan.

---

## Deploy to EC2 (AWS CLI)

### 1. IAM role — keyless access to ECR

```bash
cat > ~/ec2-trust.json <<'EOF'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}
EOF
aws iam create-role --role-name java-app-ec2-ecr --assume-role-policy-document file://$HOME/ec2-trust.json
aws iam attach-role-policy --role-name java-app-ec2-ecr \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly
aws iam create-instance-profile --instance-profile-name java-app-ec2-ecr
aws iam add-role-to-instance-profile --instance-profile-name java-app-ec2-ecr --role-name java-app-ec2-ecr
```

- **Trust policy** = *who* may use the role (EC2). **Permission policy** = *what* it can do (pull from ECR, nothing else).
- **Instance profile** = the container EC2 needs in order to carry a role.

### 2. Firewall + SSH key

```bash
MYIP=$(curl -s https://checkip.amazonaws.com)
SG=$(aws ec2 create-security-group --group-name java-app-sg \
  --description "java-mysql-app: SSH + app + phpMyAdmin from my IP" --query GroupId --output text)
for p in 22 8080 8083; do
  aws ec2 authorize-security-group-ingress --group-id $SG --protocol tcp --port $p --cidr $MYIP/32
done
aws ec2 create-key-pair --key-name java-app-key --query KeyMaterial --output text > ~/.ssh/java-app-key.pem
chmod 400 ~/.ssh/java-app-key.pem
```

MySQL (3306) is never opened.

### 3. Launch — Docker installed by user data

`user-data.sh` (runs once, as root, on first boot):

```bash
#!/bin/bash
dnf install -y docker
systemctl enable --now docker
usermod -aG docker ec2-user
mkdir -p /usr/local/lib/docker/cli-plugins
curl -sSL https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64 \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
```

```bash
AMI=$(aws ssm get-parameter \
  --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
  --query Parameter.Value --output text)

INSTANCE=$(aws ec2 run-instances --image-id $AMI --instance-type t3.small \
  --key-name java-app-key --security-group-ids $SG \
  --iam-instance-profile Name=java-app-ec2-ecr \
  --user-data file://$HOME/user-data.sh \
  --metadata-options HttpTokens=required \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=java-mysql-app}]' \
  --query 'Instances[0].InstanceId' --output text)

aws ec2 wait instance-running --instance-ids $INSTANCE
IP=$(aws ec2 describe-instances --instance-ids $INSTANCE \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
```

- AMI ID is looked up from **SSM Parameter Store**, never hardcoded (IDs differ per region and change on every update).
- `t3.small` (2 GB) — MySQL 8 + Java + phpMyAdmin exceed a 1 GB `t3.micro`.
- `HttpTokens=required` enforces **IMDSv2**, blocking a known credential-theft technique against the instance metadata service.

### 4. Ship config + run

From the Mac:

```bash
ssh -i ~/.ssh/java-app-key.pem ec2-user@$IP 'mkdir -p ~/app'
scp -i ~/.ssh/java-app-key.pem docker-compose.yaml .env ec2-user@$IP:~/app/
```

On the server:

```bash
aws sts get-caller-identity       # proves credentials come from the role
REG=361769596212.dkr.ecr.eu-west-2.amazonaws.com
aws ecr get-login-password --region eu-west-2 | docker login --username AWS --password-stdin $REG
cd ~/app && docker compose up -d && docker compose ps
```

### Evidence

```
"Arn": "arn:aws:sts::361769596212:assumed-role/java-app-ec2-ecr/i-00b26c4de4608e9e9"
```

```
NAME               IMAGE                                                             STATUS                   PORTS
app-java-app-1     361769596212.dkr.ecr.eu-west-2.amazonaws.com/java-mysql-app:1.7   Up 9 minutes             0.0.0.0:8080->8080/tcp
app-mysql-1        mysql:8.0                                                         Up 9 minutes (healthy)   3306/tcp, 33060/tcp
app-phpmyadmin-1   phpmyadmin:5.2                                                    Up 9 minutes             0.0.0.0:8083->80/tcp
```

App and phpMyAdmin both loaded in the browser from the instance's public IP.

**Least privilege, proven by accident:** running `aws ec2 terminate-instances` from *inside* the instance failed with `UnauthorizedOperation` — the role can pull images and nothing else. A compromised server couldn't delete infrastructure, launch instances, or even list them.

---

## Rollback

Every release is a version tag (`1.6`, `1.7`, `1.8`), never `latest`. The running version is one line in `.env`:

```env
APP_TAG=1.8
```

To roll back: set `APP_TAG` to the last good tag and run `docker compose up -d`.
Compose compares desired vs running state and recreates **only** the app container — MySQL and its volume are untouched.

**Tested — 1.7 → 1.6:**

```bash
time (sed -i '' 's/APP_TAG=1.7/APP_TAG=1.6/' .env && docker compose up -d)
```

| Evidence | Before | After |
|---|---|---|
| `java-app` image | `java-mysql-app:1.7` | `java-mysql-app:1.6` |
| `java-app` created | 12 min ago | 10 s ago (recreated) |
| `mysql` created | 13 min ago | 13 min ago (untouched) |
| Container swap time | — | **1.5 s** |

**Why tags, not rebuilds:** the previous image already exists and is known-good. Rebuilding old code under pressure produces a *new*, untested image. With `latest`, there's no previous version to point back to.

---

## Apple Silicon lesson (arm64 vs amd64)

Images are built for `linux/amd64` (EC2). Pulling them on an M-series Mac failed with:

```
no matching manifest for linux/arm64/v8 in the manifest list entries
```

Docker requests the host's native platform (arm64); only amd64 existed.
**Current fix:** `platform: linux/amd64` on the `java-app` service — the Mac runs it under emulation; no effect on EC2.
**Proper fix (follow-up):** one multi-arch tag for both:

```bash
docker buildx build --platform linux/amd64,linux/arm64 -t $REG/java-mysql-app:1.8 --push .
```

---

## Docker & AWS practices applied

1. **Version tags, never `latest`** — every deploy traceable and reversible; phpMyAdmin pinned too.
2. **No secrets in Git or the image** — runtime `.env`, git-ignored; image layers are permanent, so a secret baked in could always be extracted.
3. **Multi-stage build** — JDK + Gradle stay in the build stage; runtime ships the JRE and the JAR only.
4. **Patched base OS + scan before push** — Trivy gate; findings fixed or triaged with reasons.
5. **Private registry** — ECR, access controlled by IAM.
6. **Keyless, least-privilege server access** — IAM role, ECR read-only, IMDSv2 enforced.
7. **Database not exposed** — no published MySQL port; named volume keeps data across recreation and rollback.
8. **Firewall to one IP** — SSH, app and admin UI reachable from `/32` only.
9. **Explicit target platform** — amd64 builds for cloud; arm64 mismatch documented.

---

## Follow-ups

- [ ] Upgrade to Spring Boot 4.x (clears the two Spring CRITICALs) and re-scan
- [ ] Multi-arch image with `docker buildx`
- [ ] Scope the IAM role to the `java-mysql-app` repository ARN only (managed policy allows all repos)
- [ ] ECR lifecycle policy to expire untagged manifests
- [ ] Move DB secrets from `.env` to AWS Secrets Manager

---

## Teardown

```bash
docker compose down                   # remove containers, keep data
docker compose down -v                # also delete the MySQL volume (destroys data)
aws ec2 terminate-instances --instance-ids <instance-id>   # run from your machine, not the instance
```

The IAM role, security group and key pair cost nothing and are reused for the next deploy.
