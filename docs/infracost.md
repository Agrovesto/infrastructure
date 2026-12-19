# Costing the whole repo locally

Every stack in this repository is covered by one Infracost config, so a single
command prices dev, prod, monitoring and the bootstrap stack together:

```bash
./scripts/infracost.sh
```

It reads `infracost.yml`, writes the raw JSON to `.infracost/breakdown.json`,
print's Infracost's own table and then adds the costs Infracost cannot see
(`infracost-extras.json`) to give one combined monthly figure.

## What the config covers

| Project | Path | Account | What it is |
| --- | --- | --- | --- |
| bootstrap | `bootstrap/` | prod `221434544570` | state bucket, lifecycle rules, GitHub OIDC deploy role |
| dev | `dev/` | dev `353833416626` | Scheduled EC2 app host, five EBS volumes, Elastic IP, 2 Amplify apps, 6 ECR repos, S3 backups |
| prod app | `prod/` | prod `221434544570` | 5 API Fargate services + Vault, RDS SQL Server Express, ALB, NAT gateway, Amazon MQ RabbitMQ, ECR, EFS, log groups, flow logs, 2 Route53 zones |
| monitoring | `monitoring/` | prod `221434544570` | Prometheus, Loki, Tempo, Grafana, the `edge` task (Alloy + Alertmanager + blackbox + Pushgateway), 4 scheduled tasks, 2 buckets, EFS, Cloud Map |

The monitoring stack is in the prod account and shares prod's Terraform state
bucket (separate workspace), but it is its own Terraform root, so it is its own
project here: its lines can be reviewed — and removed — independently.

## Running it

```bash
brew install infracost                                # macOS
export INFRACOST_API_KEY=ico-...                      # free key: dashboard.infracost.io
./scripts/infracost.sh
```

No AWS credentials are needed. Infracost reads the HCL and AWS's public price
list; it never calls AWS and never runs `terraform`.

The equivalent raw commands, if you want to use the CLI directly:

```bash
infracost breakdown --config-file infracost.yml --show-skipped          # table
infracost breakdown --config-file infracost.yml --format json --out-file /tmp/cost.json
infracost output --path /tmp/cost.json --format html --out-file /tmp/cost.html
```

To diff a branch locally, break down both sides and compare:

```bash
infracost breakdown --config-file infracost.yml --format json --out-file /tmp/head.json
git stash && infracost breakdown --config-file infracost.yml --format json --out-file /tmp/base.json && git stash pop
infracost diff --path /tmp/head.json --compare-to /tmp/base.json
```

`.auto.tfvars` files are loaded automatically, exactly as Terraform loads them,
so the config only carries variables that have no value anywhere in the repo:

* `dev` — `mssql_sa_password`, the one secret with no committed value (a
  placeholder keeps the HCL parseable; nothing is deployed by a cost run).
* `monitoring` — `use_fargate_spot` pinned to `false` on purpose. See below.

## Usage assumptions

Infracost prices provisioned size automatically (instance classes, task CPU and
memory, storage size, ALB hours, NAT hours). Charges that depend on *usage* come
from `infracost-usage/<project>.yml`; the important ones:

| Assumption | Value | Where |
| --- | --- | --- |
| dev host runs 08:00–20:00 Mon–Fri, not 24/7 | `monthly_hrs: 260` | `infracost-usage/dev.yml` |
| dev disks | 50 GB root + 50 GB MSSQL + 20 GB Vault + 20 GB logging + 20 GB SonarQube = 160 GB gp3 | Dev Terraform variables |
| dev storage and images | ~3 GB of backups, 6 × 200 MB ECR repos | `dev.yml` |
| prod traffic | ~50 GB/month egress and NAT, ~2 LCU-hours on the ALB | `infracost-usage/prod.yml` |
| prod logs | 3 GB/month ingested (5 services, Vault, flow logs), 30-day retention | `prod.yml` |
| prod DNS | ~20k queries per record | `prod.yml` |
| monitoring EFS | 25 GB, deliberately all in Standard | `infracost-usage/monitoring.yml` |
| monitoring logs | ~1 GB/month ingested | `monitoring.yml` |

Change a number in those files and every figure moves with it. Each file has a
comment explaining where its value came from. A `resource_type_default_usage`
block at the top of each file is the safety net: any new bucket, repo, log group
or instance added later still gets a sane value instead of the $5 placeholder
that Infracost would otherwise apply.

## What Infracost cannot price

Infracost does not price every usage line in these stacks. The following
unpriced items are itemised in `infracost-extras.json`, and
`scripts/infracost.sh` adds them to the total:

| Item | Monthly |
| --- | ---: |
| monitoring Fargate batch tasks (collector, SQL Server metrics, CUR budget, monthly report) | $3.08 |
| monitoring Cloud Map private namespace + lookups | $0.60 |
| in-use public IPv4 addresses (Dev EIP, Prod NAT EIP, two ALB AZ addresses) | $14.60 |
| prod internet egress (~50 GB) | $4.50 |
| Amplify (2 dev apps), SES, EventBridge rules and Scheduler, CUR definition, KMS requests | $0.00 (free tier at this volume) |
| **Extras subtotal** | **$22.78** |

Why each one is missing:

* **Scheduled ECS tasks** — they are `aws_ecs_task_definition`s that EventBridge
  starts, not `aws_ecs_service`s, and Infracost prices Fargate through the
  service. The collector alone is ~$3/month because it runs every two minutes.
* **Cloud Map** — `aws_service_discovery_*` has no pricing entry. AWS bills the
  private hosted zone at $0.50/month; ECS service-discovery registrations are
  free, only lookups and DNS queries cost extra.
* **Public IPv4** — the usage file has one Dev Elastic IP, one Prod NAT EIP,
  and the internet-facing ALB spans two public subnets/AZs. That is four in-use
  addresses at $0.005/hour each. AWS bills both in-use and idle public IPv4
  addresses at this rate.
* **Egress** — data transfer out is metered against the account, not against a
  Terraform resource, so there is nothing for Infracost to attach it to.
* **Amplify, SES, EventBridge Scheduler, CUR** — not in the price list at all;
  all currently inside their free tiers, which is why they are $0 rather than
  dropped.

## Things to know before you trust a number

* **Fargate Spot** — the monitoring services use
  `launch_type = var.use_fargate_spot ? null : "FARGATE"`. Infracost only prices
  a service whose `launch_type` is `FARGATE`, so with the flag on, the four
  always-on tasks plus the edge task (~$81/month) would vanish from the report
  instead of showing a discount. The config pins the flag to `false` and the
  estimate stays at on-demand prices; spot is worth roughly $16/month.
* **Autoscaling** — prod services scale from 1 to 4 tasks on load. Infracost
  prices `desired_count`, so the report shows the steady state (1 task each).
* **Infracost's own defaults** — without a usage file, unset usage keys fall back
  to Infracost's predefined values ($5/month per resource type). That is why the
  usage files exist: they make the small resources small.
* **CI and local can differ** — the three pipelines currently run
  `infracost breakdown --path base/<dir>` per folder for their PR comment. The
  config file is the local, repo-wide view; pointing CI at
  `--config-file infracost.yml --project-name <name>` would make the two
  identical.
* **One-off and unpriced-by-design** — AWS Support, domain registration, tax and
  the first image pushes are out of scope. So is anything without a price list
  entry that is not in `infracost-extras.json`: if you add a resource type that
  Infracost skips, add a line there, or the report will quietly understate it.

## Indicative monthly cost breakdown

The figures below are a manual, list-price estimate for `eu-west-1`, not an
AWS bill forecast. Usage and account-wide free tiers change the result. They
also separate the Prod application root from the separate Monitoring root.

### Dev — approximately $43–46/month

| Component | Approx. monthly USD | Basis |
| --- | ---: | --- |
| `t3.large` EC2 host | $23.71 | 260 scheduled hours × $0.0912/hour |
| gp3 EBS volumes | $14.08 | 160 GB × $0.088/GB-month (root, MSSQL, Vault, logging, SonarQube) |
| Dev Elastic IP | $3.65 | One public IPv4 × $0.005/hour × 730 hours |
| Two customer-managed KMS keys | ~$2.00 | One for host secrets and one for Vault auto-unseal |
| ECR, S3 backups/config and small request charges | ~$0.5–2.0 | Six small image repositories and low-volume storage/requests |
| **Dev estimate** | **$43–46** | Before snapshot growth, unusual CPU-credit use, and traffic overages |

The EC2 host is scheduled off outside 08:00–20:00 Monday–Friday, but its
EBS volumes and Elastic IP remain billable around the clock. The 160 GB of EBS
storage is also billable while the instance is stopped.

### Prod application — approximately $375–410/month with RabbitMQ

| Component | Approx. monthly USD | Basis |
| --- | ---: | --- |
| Six ARM64 Fargate tasks | ~$43 | Five API tasks plus one Vault task; each 0.25 vCPU / 0.5 GB, always on |
| NAT Gateway | ~$37 | 730 hours plus approximately 50 GB processed |
| Application Load Balancer | ~$30 | Base hours plus the low-traffic LCU assumption |
| RDS SQL Server Express + storage | ~$20–30 | Single-AZ `db.t3.micro`, 50 GB gp2; SQL Server rate depends on edition/region |
| Amazon MQ RabbitMQ | ~$220–245 | `mq.m7g.large`, single instance; includes approximately 200 GB EBS storage |
| EFS, KMS, Secrets Manager, ECR, Route 53 and logs | ~$10–20 | Low-volume planning allowance |
| Prod public IPv4 addresses | $10.95 | NAT EIP plus two public ALB AZ addresses |
| Internet egress | $0–4.50 | 50 GB planning volume; depends on account-wide free-tier consumption |
| **Prod application estimate** | **$375–410** | Includes the Amazon MQ broker |

AWS's published Amazon MQ example gives a US East `mq.m7g.large` rate of
$0.2734 per broker-hour and $0.10/GB-month for EBS; a 200 GB single-instance
volume makes that roughly $220/month before regional variation and transfer.
The actual Ireland rate should be confirmed in the AWS Pricing Calculator or
Cost Explorer. Amazon MQ bills both broker instance time and provisioned
storage. [AWS Amazon MQ pricing](https://aws.amazon.com/amazon-mq/pricing/)

Without the Prod RabbitMQ broker, the Prod application stack is roughly
$155–165/month under these assumptions. Do not switch it off until the team
has checked queue depth, consumer connections, publishers, and external
integrations, and taken any required message/data export. Its Terraform
lifecycle is deliberately protected against accidental deletion.

### Monitoring — approximately $89–94/month

The separate `monitoring/` root is approximately $85–90/month in the Infracost
model, plus ~$3.68 of scheduled collector tasks and Cloud Map namespace/lookups.
This remains a Prod-account cost even though it is not part of the `prod/`
Terraform root.

| Environment grouping | Approx. monthly USD |
| --- | ---: |
| Dev | $43–46 |
| Prod application, including RabbitMQ | $375–410 |
| Monitoring (separate root in Prod account) | $89–94 |
| **Combined** | **$507–550** |

This is an estimate from the repository's current sizing and published prices,
not a completed Infracost run. Run `./scripts/infracost.sh` with a valid
`INFRACOST_API_KEY` to refresh the Terraform-backed breakdown, then compare it
with AWS Cost Explorer. Infracost supports `aws_mq_broker`, so the RabbitMQ
broker should be included by the normal report rather than added as a manual
extra. [Infracost AWS resource support](https://www.infracost.io/docs/supported_resources/aws/)
