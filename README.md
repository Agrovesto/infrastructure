# Agrovesto Infrastructure

Comprehensive technical documentation for the Agrovesto AWS infrastructure. This repository uses Terraform to manage multiple environments (Dev, Prod, Monitoring) across separate AWS accounts using a flat-module structure.

## 📌 Project Overview

Agrovesto infrastructure is split into three primary logical blocks:
- **Dev (`dev/`)**: A cost-efficient single-EC2 environment running Docker Compose for 7 APIs, SQL Server, Redis, SonarQube, Vault, and a local observability stack.
- **Prod (`prod/`)**: A production-grade ECS Fargate environment with RDS SQL Server, HashiCorp Vault, and authoritative DNS. Services export OpenTelemetry traces and metrics to the monitoring stack.
- **Monitoring (`monitoring/`)**: An open-source observability stack (Prometheus, Loki, Tempo, Grafana) running in the Prod account to monitor production services without AWS-native costs.

---

## 📂 Repository Structure

```text
.
├── bootstrap/           # One-time manual setup: S3 state bucket, GitHub OIDC, Deploy role
├── dev/                 # Dev environment: EC2 + Docker (nginx, APIs, Vault, MSSQL, Redis, SonarQube, Observability)
├── prod/                # Prod environment: ECS Fargate + ECR + ALB + RDS SQL Server + Route53 + OpenTelemetry export
├── monitoring/          # Observability: Prometheus, Loki, Tempo, Grafana (ECS Fargate + EFS)
├── scripts/             # Utility scripts (Infracost, Coverage, Test suites)
├── docs/                # Architecture diagrams (Mermaid), narrative docs, team.md
├── tests/               # Documentation for the Terraform test suites
├── .github/
│   ├── workflows/       # CI/CD pipelines (dev.yml, prod.yml, terraform-pipeline.yml)
│   ├── CODEOWNERS       # Who reviews what (teams, not individuals)
│   └── PULL_REQUEST_TEMPLATE.md  # Replacements, cost, rollout, verification
└── README.md            # You are here (Master Documentation)
```

---

## 🚀 Environments & Architecture

| Folder | Account | Stack | Networking | DNS |
| :--- | :--- | :--- | :--- | :--- |
| **Dev** | Dev | EC2 (t3.large) + Docker Compose | Single Public Subnet | `dev-*.nomaos.com` + `sonar.nomaos.com` (records created in the Prod zone) |
| **Prod** | Prod | ECS Fargate + RDS SQL Server | VPC (Pub/Priv/DB) + NAT | `nomaos.com` (Authoritative) |
| **Monitoring**| Prod | ECS Fargate + EFS | Private Subnets | `grafana.nomaos.com` |

### 🛠 Component Details

#### 1. Compute
- **Dev**: Runs on a single `t3.large` instance. Services are containerized via Docker Compose: nginx, 7 APIs, SQL Server, **Redis**, **SonarQube**, Vault and 8 observability containers. The host is managed by a start/stop scheduler (08:00-20:00 Africa/Lagos) to save cost.
- **Prod**: 6 ECS Fargate services (ASPNETCORE APIs) running on Graviton (ARM64) for better price-performance. Scaling is managed via Application Auto Scaling (min 1, max 4).
- **Monitoring**: 5 always-on Fargate tasks (Prometheus, Loki, Tempo, Grafana, Edge) plus several scheduled batch jobs.

#### 2. Databases (SQL Server)
- **Dev**: SQL Server 2022 runs as a container on the EC2 host for the five managed API databases, backed up to S3. SonarQube currently uses its own PostgreSQL container (the optional MSSQL path creates `sonar` with the required CS_AS collation and snapshot isolation).
- **Prod**: RDS SQL Server **Express** (`db.t3.micro`).
    - **Note**: Express has a 10GB per-database cap and no Multi-AZ support.
    - **Scaling**: Upgrade path to Web/Standard on `db.m7i.large` when Multi-AZ or >10GB is required.
    - **Init**: Databases are created via a one-off Fargate task triggered by Terraform (`run_db_init = true`).

#### 3. Caching & Code Quality (Dev)
- **Redis**: `redis:6379` on the compose network for the APIs, published on the host's loopback only. Bounded at 256 MB with `allkeys-lru` eviction, because SQL Server shares the box and an unbounded cache is what takes the APIs down. No AUTH and no persistence by default; both are one flag away (`var.redis`).
- **SonarQube**: Community Build on its own EBS volume, backed by its on-host PostgreSQL container. This is the server CI pushes to via `SONAR_HOST_URL`. Served by nginx at `sonar.nomaos.com`, IP-gated the same way the Grafana vhost is.
    - **Memory**: SonarSource asks for 4 GB; this host has 8 GiB and SQL Server is on it. Elasticsearch therefore runs on a 1 GB heap inside a 3 GB cgroup limit, so a heavy analysis kills SonarQube rather than the kernel OOM-killing the database. `t3.xlarge` is the fix if that starts happening.
    - **Kernel**: `vm.max_map_count=262144` is written to `/etc/sysctl.d` at boot — Elasticsearch fails a hard bootstrap check without it.

#### 4. Secrets (HashiCorp Vault)
- Both environments use HashiCorp Vault.
- **Dev**: After the instance rebuild, the checked-in configuration opts into a fresh Vault with a protected, encrypted dedicated EBS volume, KMS auto-unseal configuration and daily crash-consistent snapshots. Terraform/SSM prepares the host but never initializes Vault or captures recovery keys. Apply and verify before initializing; see the [fresh setup and recovery runbook](docs/vault-fresh-setup.md). Existing root-disk installations must not enable this as a migration.
- **Dev API access**: Each API gets its own read-only KV v2 policy and AppRole. Paths match the application contracts: `kv/onboarding/staging/appsettings`, `kv/input-financing/staging/appsetting`, `kv/wallet/staging/appsettings` (Wallet), `kv/nomaos/staging/appsettings` (Nomaos), and `kv/agx/staging/appsettings` (AGX), `kv/moneval/staging/appsettings`, and `kv/serviceprovider/staging/appsettings`. Actual payloads are operator-provided. M&E AppRole values are Base64-encoded at the environment boundary because its code explicitly decodes them. See [Dev Vault service secrets](docs/vault-service-secrets.md).
- **Prod**: Fargate-based Vault with Raft storage on EFS and AWS KMS auto-unseal. The six ECS APIs use code-aligned KV paths: `kv/onboarding/prod/appsettings`, `kv/input-financing/prod/appsetting`, `kv/wallet/prod/appsettings` (Wallet) and `kv/agx/prod/appsettings` (AGX), `kv/moneval/prod/appsettings`, and `kv/serviceprovider/prod/appsettings`. Each API has an isolated AppRole and Secrets Manager credential bundle. See [Prod ECS Vault service access](docs/prod-vault-service-secrets.md).
- **Migration**: Prod tasks remain on Secrets Manager bootstrap DB credentials until Vault is initialized, each AppRole credential is provisioned, every KV path is populated, and `vault_secrets_enabled = true` is applied.

#### 5. Networking & DNS
- **Prod** account is authoritative for the root domain `nomaos.com`.
- **ALB**: Prod uses an internet-facing ALB with an ACM wildcard certificate.
- **Dev blue/green deploys**: every dev API serves its deploys on its own hostname — `deploy.sh` (`--app <key>-api`) flips slots behind `dev-wallet-api.nomaos.com` & co; Terraform ships the default blue slot file per API and boot seeds it. Port table, slot-file contract and `deploy.sh` requirements: `docs/blue-green-deployments.md`.
- **NAT**: Prod uses one NAT Gateway to reduce fixed spend. This is a deliberate cost trade-off, not multi-AZ NAT redundancy.
- **Dev DNS**: Dev services are exposed via the Prod ALB or records in the Prod Route53 zone pointing to the Dev EIP.

---

## 📊 Observability (The Monitoring Stack)

The project uses CloudWatch alarms for Dev and Prod infrastructure alerts, while the monitoring stack uses open-source tooling for application metrics, logs, traces, and alert routing. Container Insights and X-Ray are not enabled:

- **Metrics**: Prometheus scrapes targets and stores metrics on EFS. Prod services also push their own OTLP metrics through Alloy into Prometheus (remote write). One scheduled Fargate collector (`rate(2 min)`, ARM64, 0.25 vCPU / 0.5 GB) runs the enabled collector scripts in sequence and pushes to pushgateway: ECS service and task state, the always-free basic CloudWatch metrics (ECS service CPU/memory, RDS CPU/memory/disk/connections, ALB requests/latency/5xx, NAT bytes, EFS burst credits) and its own health. Container Insights and X-Ray stay off — the basic metrics answer the same questions at $0, and the extra scripts run in the task that already existed.
- **Logs**: Dev Alloy tails Docker/journald logs into Loki. Prod application logs use the OTLP log exporter in the app SDK and go directly to Alloy (`alloy.monitoring.internal:4317` gRPC, or `:4318` HTTP), which labels them and forwards them to Loki; API task definitions have no `awslogs` driver, the per-service CloudWatch log groups are removed, and the CloudWatch ECS-log shipper is removed. ALB access logs still flow from S3 to Loki.
- **Traces**: Tempo handles OTLP traces. Prod ECS tasks use Alloy at `http://alloy.monitoring.internal:4317` (gRPC by default; `:4318` for HTTP/protobuf) and the configured sampler/exporter settings. The app image must load an OTel SDK.
    - **Still required in the application image**: `OTEL_LOGS_EXPORTER=otlp` is an endpoint setting, not an SDK. ASP.NET apps need `OpenTelemetry.Extensions.Hosting`, `OpenTelemetry.Exporter.OpenTelemetryProtocol`, the appropriate instrumentation, and an OTel logging provider. Until the image emits logs, no app log records reach Loki.
    - **CloudWatch**: API tasks no longer use `awslogs`; the per-service log groups and CloudWatch-to-Loki ECS log shipper/read permission are removed. Applying this change deletes the historical contents of those five API log groups. Monitoring, Vault and one-off operational tasks retain their own CloudWatch logs for diagnostics.
    - **Dev mirrors telemetry on the host**: Compose APIs get `OTEL_*` pointed at `http://alloy:4317` (`local.otel_environment` in `dev/locals.tf`); Alloy forwards traces to on-host Tempo, while its Docker/journald tail remains Dev's log path. Grafana's Tempo↔Loki links are provisioned.
- **Dashboards**: Grafana OSS provides unified visualization, with trace-to-log jumps from Tempo to Loki already wired. Dashboards are provisioned from this repo as JSON files and Grafana re-reads them every 30 s, so an edit made in the UI is reverted — dashboard changes land as a commit.
    - **Prod**: `platform`, `services`, `cost`, `ecs` (per-service CPU/memory and task state), `resources` (ECS, EC2, RDS, NAT, EFS, ALB), `traffic` (requests per service, status classes, latency, client IPs, user agents), `database` (per-database size against the Express 10 GB cap, log headroom, sessions, transactions, deadlocks, read/write I/O with latency, a Performance-Insights-style workload row — active sessions, load by wait type, sessions per login — and "Live SQL" tables queried straight from SQL Server: running requests, who is connected (login, host, program, client IP), blocking chains, top statements by time and reads. PI itself does not exist for SQL Server Express — this is its replacement).
    - **Dev**: `dev-host`, `dev-logs`, `dev-services` (per-container CPU, memory against limit, throttling, restarts), `dev-traffic` (nginx request volume by vhost, URI, client and user agent), `dev-infra` (the dockerized data tier — MSSQL, Redis, SonarQube and Vault — plus the observability containers themselves), `dev-database` (the same per-database SQL Server deep dive including I/O, waits and the live tables, collected by the `mssql-exporter` container — the serve mode of the very script the prod DMV task runs).
- **Alerts**: Prometheus evaluates the resource rules and Loki's ruler evaluates the log rules in both stacks; Alertmanager groups, inhibits and routes. Delivery is SNS with sigv4 — prod to `agrovesto-prod-alerts` (`var.alertmanager_sns_topic`), dev to the dev alerts topic, which e-mails `var.alert_emails` (`tech@agrovesto.com`). The SMTP and webhook receivers stay empty on purpose.
    - **Loki rule files must sit in the tenant directory**: the local rule store reads `<rules dir>/<tenant>/<namespace>.yml`, and with `auth_enabled: false` the tenant is literally `fake`. Both stacks therefore publish `loki/rules/fake/application.yml`; a file one level up is never loaded and the ruler stays silent about it.

### Accessing Logs
- **Prod**: Reachable at `https://grafana.nomaos.com` (IP allowlisted via `grafana_allowed_cidrs`).
- **Dev**: Reachable at `http://dev-grafana.nomaos.com` without SSO, `https://dev-grafana.nomaos.com` when GitHub SSO is configured, or via SSH tunnel:
  ```bash
  ssh -N -L 3000:127.0.0.1:3000 -L 3100:127.0.0.1:3100 -L 9090:127.0.0.1:9090 ubuntu@<DEV_EIP>
  ```

**Login:** production Grafana uses the configured admin user (default `admin`)
plus the generated password in SSM
`/agrovesto-monitoring/grafana/admin-password`; dev Grafana uses its configured
admin user (default `admin`) plus `/agrovesto-dev/grafana_admin_password`. A
fresh SonarQube database starts as `admin` / `admin` and forces a first-login
password change. GitHub login is enabled when the credential sets documented
in [`docs/github-sso.md`](docs/github-sso.md) are supplied; local admin stays
enabled as a break-glass path. Both Grafana instances map `Infrastructure` to
Admin, `team-leads` to Editor, and `Backend`, `Frontend`, and `mobile` to Viewer;
SonarQube synchronizes the corresponding groups and applies the documented
least-privilege permission matrix.

### Accessing SonarQube and Redis (Dev)
Both publish loopback ports only and have no security-group ingress, so the
tunnel is the way in. `terraform -chdir=dev output sonarqube_access redis_access`
prints the exact commands.

```bash
# SonarQube UI (first login is admin/admin, then it forces a password change).
# First boot takes 2-5 minutes on a 1 GB Elasticsearch heap.
ssh -N -L 9000:127.0.0.1:9000 ubuntu@<DEV_EIP>

# Redis, for redis-cli against the shared cache.
ssh -N -L 6379:127.0.0.1:6379 ubuntu@<DEV_EIP>
```

> **Before pointing CI at SonarQube**: `sonarqube.allowed_cidrs` defaults to `[]`,
> which makes the nginx vhost answer `127.0.0.1` only. GitHub-hosted runner
> addresses are not a fixed set, so "allow GitHub Actions" cannot be expressed as
> a CIDR list — use a self-hosted runner or an allowlisted NAT egress. Until one
> of those is in the list, scanners are denied at the edge and the
> `SONAR_HOST_URL` secret will not be reachable.
>
> GitHub SSO is supported for SonarQube and both Grafana instances. A complete
> dev credential set adds a Caddy TLS edge automatically, because SonarSource
> requires an HTTPS callback; production Grafana already terminates HTTPS at the
> ALB. Access is still restricted by each service's CIDR allowlist, and CI still
> uses `SONAR_TOKEN` rather than browser SSO. Registration, callback URLs, secret
> names, fallback logins and rollout steps are in
> [`docs/github-sso.md`](docs/github-sso.md).

---

## 🏗 CI/CD Pipeline

Workflows in `.github/workflows/` manage automated deployments:

1. **Lint & Scan**: `terraform fmt`, Checkov (Security), Trivy (Vulnerabilities/Secrets).
2. **Test & Coverage**: `terraform test` with mock AWS provider and a 95% resource coverage gate for dev, prod and monitoring.
3. **SonarQube**: Code quality analysis when configured.
4. **Cost**: Infracost breakdowns and PR cost diffs when configured.
5. **Plan**: PRs run formatting, tests and validation without AWS credentials. Trusted pushes to `devops`, `dev` and `main` run remote plans using the single deployment role for the target account.
6. **Apply**: Pushes to `dev` or `main` apply only after a successful change plan; production apply remains behind the `production` GitHub Environment.

---

## 🔒 Security & Compliance

- **OIDC**: GitHub Actions assumes IAM roles via OIDC (no long-lived AWS keys).
- **Encryption**: All S3 buckets, EFS volumes, and EBS disks are encrypted (AES256 or KMS).
- **Scans**: Checkov and Trivy run on every PR. Suppressions are documented in each stack's `checkov.yml` and `.trivyignore.yaml`.

---

## 💰 Cost Management

The latest PR Infracost run reports **$553–558/month** as a combined planning estimate for Dev, the Prod application stack, and Monitoring. The largest variable is the enabled Amazon MQ RabbitMQ broker in Prod.

- **Dev**: ~$44.84/month (scheduled `t3.large`, 160 GB gp3, seven API services, EIP and small ECR/S3 usage).
- **Prod application**: ~$408.62–413.12/month including six API services, Vault, and the single-instance `mq.m7g.large` RabbitMQ broker with 200 GB EBS storage. Without RabbitMQ, approximately ~$164.04–168.54/month including the same IPv4 and egress allowances.
- **Monitoring**: ~$99.89/month (latest $96.21 Infracost baseline plus scheduled-task and Cloud Map extras; separate Terraform root in the Prod account).

These are estimates, not a live AWS bill. Dev runs 260 EC2 hours/month in the usage model; Prod assumes 50 GB monthly NAT processing and low traffic. The latest baseline came from the PR Infracost jobs; manual public IPv4/egress and Monitoring scheduled-task/Cloud Map extras are added separately. The AGX Prod task still uses a bootstrap echo-server image, not the real AGX application.

Use `./scripts/infracost.sh` to generate a fresh Terraform-backed cost report (requires `INFRACOST_API_KEY`). Compare the result with Cost Explorer before changing production resources.
---

## 🛠 Operational Workflows

### One-Time Bootstrap (New Account)
1. Navigate to `bootstrap/`.
2. Run `terraform apply` with admin credentials.
3. Follow the `next_steps` output to configure the GitHub Role ARN and backend bucket.

### Onboarding a New Service
1. Add the service to the `services` (Prod) or `apis` (Dev) map in `terraform.auto.tfvars`.
2. Push the Docker image to the ECR repo created by Terraform.
3. Update the `image` tag in Terraform and apply.
4. (Optional) Add a Blackbox probe in `monitoring/terraform.auto.tfvars`.

What the service gets for free, without further configuration:

- **Redis (Dev)**: `REDIS_HOST=redis` / `REDIS_PORT=6379` are injected into every
  API container in the map, so a new service reaches the shared cache by name.
- **OpenTelemetry (Prod)**: `OTEL_SERVICE_NAME` is set to the service key
  automatically, along with the endpoint, sampler and exporter settings from
  `var.otel`. Nothing per-service to add — but the image still has to load an OTel
  SDK for anything to be exported.
- **Database**: the service key is used as the database name in both environments
  (`DB_NAME`), and in Dev it is created by `init-dbs.sql` and included in the
  nightly S3 backup once it appears in `mssql_databases`.

### Manual RDS Init
If `run_db_init = true` is not used, connect to the DB and run:
```sql
IF DB_ID('wallet') IS NULL CREATE DATABASE [wallet];
-- Repeat for onboarding, input, moneval, serviceprovider
```

The dev host's `sonar` database is **not** a plain create — SonarQube requires a
case- and accent-sensitive collation and snapshot isolation, and neither can be
changed after data exists:

```sql
IF DB_ID('sonar') IS NULL CREATE DATABASE [sonar] COLLATE SQL_Latin1_General_CP1_CS_AS;
GO
ALTER DATABASE [sonar] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
```

Terraform renders exactly this (plus a least-privilege login scoped to `db_owner`
of that one database) into `scripts/init-dbs.sql`, so the manual route is only
needed when `run_db_init` is off in prod or the dev bootstrap has to be re-run by
hand: `/opt/agrovesto/scripts/init-mssql.sh`.

---

## 🧪 Local Development

```bash
# Initialize without backend (for local tests/validation)
terraform init -backend=false

# Run native tests
terraform test

# Check resource coverage
python3 scripts/tf_coverage.py <folder>
```

---

## 📄 License & Notes
- This infrastructure is managed by Agrovesto.
- **State Locking**: S3 native lock files (`use_lockfile = true`) plus workflow concurrency groups.
- **Terraform Version**: CI pins `1.11.4`; dev requires `>= 1.10.0`, and prod/bootstrap require `>= 1.11.0`.
