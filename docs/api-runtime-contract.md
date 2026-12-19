# Shared API runtime contract

This document is the infrastructure-side contract for the four .NET APIs:
Wallet, Onboarding, Input, and Monitoring & Evaluation (Moneval).

The infrastructure must not declare a release healthy merely because a process
or container exists. A candidate release is eligible for traffic only after its
readiness endpoint succeeds through the candidate's own listener and the edge
proxy/load balancer.

## HTTP health contract

| Endpoint | Contract | Used by |
| --- | --- | --- |
| GET /health/live | Process liveness only. Must not depend on SQL, Vault, Redis, or other remote services. | Runtime/process diagnostics |
| GET /health/ready | Readiness. Returns 200 only when the API has completed startup and can safely accept requests; returns non-2xx while required startup dependencies/configuration are unavailable. | ALB target groups and blue/green candidate gates |
| GET /health | Optional aggregate diagnostic endpoint. Must not replace the readiness endpoint. | Human diagnostics |

Readiness checks should use bounded timeouts and must not expose connection strings,
secret values, stack traces, or dependency credentials. Liveness must not restart
an otherwise healthy process just because a remote dependency is temporarily
unavailable.

Production target groups default to /health/ready. Development blue/green
deployment must fail closed: Docker health, candidate-local HTTP, proxy-network,
host, and post-switch edge checks are gates. CONTINUE_ON_HEALTH_FAILURE=true is
an explicit emergency bypass only and must never be used by normal CI/CD.

## Port and service identity contract

| Service key | Development blue/green ports | Production container port | Vault KV path |
| --- | --- | ---: | --- |
| wallet | 5009 / 5010 | 5001 | kv/wallet/prod/appsettings |
| onboarding | 5011 / 5012 | 5002 | kv/onboarding/prod/appsettings |
| input | 5013 / 5014 | 5003 | kv/input/prod/appsettings |
| moneval | 5015 / 5016 | 5004 | kv/moneval/prod/appsettings |

The service key is the stable identity used for database name, Vault path,
OTel service name, task/service tags, and telemetry dashboards. Do not alias
Moneval as a different service identity between the app and infrastructure.

## Vault contract

* .NET configuration key: Vault:SecretPath (environment variable
  Vault__SecretPath). The value is the logical path relative to the KV mount,
  for example wallet/prod/appsettings; it must not repeat the kv/ mount prefix.
* VAULT_KV_MOUNT carries the mount name (kv) separately. VAULT_SECRET_PATH
  carries only the logical path. This matches the Wallet, Onboarding and Input
  configuration resolvers and the Moneval VaultOptions contract.
* Runtime credentials: VAULT_ROLE_ID and VAULT_SECRET_ID, injected from the
  per-service credential secret; never bake AppRole credentials into images,
  Terraform variables, user data, or logs.
* KV v2 policies grant read access only to the service's own
  kv/data/<service>/<environment>/appsettings path and metadata read only where
  the client requires it.
* Keep the existing dev path convention
  kv/<service>/staging/appsettings and production convention
  kv/<service>/prod/appsettings. Do not flatten nested .NET configuration
  sections (for example Jwt:Key, Jwt:Issuer, Jwt:Audience).

### Moneval AppRole credential-format exception

The Moneval `VaultOptions` source on the `devops` branch documents
`VAULT_ROLE_ID` and `VAULT_SECRET_ID` as Base64-encoded UTF-8 values. The
infrastructure AppRole bootstrap currently stores the raw Vault-issued values
in Secrets Manager and injects them unchanged. This differs from the Wallet,
Onboarding and Input raw AppRole contract. Do not enable Moneval's Vault mode
until this credential encoding is standardized and tested end to end; do not
silently Base64-encode the shared secret fields because that would break the
other APIs. The required resolution is a service-specific encoded projection
or an application-side change to accept the standard raw AppRole values.

## Database and network contract

Each API receives only its own database identity and must use the private SQL
Server endpoint. Production tasks remain in private subnets without public IPs.
Database credentials must come from the approved secret provider; do not put
passwords in plaintext environment maps or task-definition literals.

## OpenTelemetry contract

* OTLP gRPC: http://alloy.monitoring.internal:4317, protocol grpc.
* OTLP HTTP/protobuf: port 4318 when protocol is http/protobuf.
* OTEL_SERVICE_NAME must equal the service key above.
* Include deployment.environment, service.namespace, cloud.region and
  aws.ecs.cluster.name resource attributes.
* Applications must actually configure the .NET OpenTelemetry SDK and the
  ASP.NET Core, HttpClient and SqlClient instrumentation. Environment variables
  alone do not emit telemetry.
* Never put secrets, user PII, access tokens, or full request bodies in spans,
  metric labels, or structured logs. Keep metric labels low-cardinality.

## Release and infrastructure gates

1. Build immutable image tags and publish multi-platform manifests including
   linux/arm64 when the production ECS task architecture is ARM64.
2. Resolve the image by immutable tag or digest; do not deploy latest.
3. Validate configuration and Vault access before the candidate is eligible.
4. Require readiness success before changing traffic.
5. Retain the previous slot/task set for the configured drain/rollback window.
6. Alert on target health, task restarts, elevated 5xx, latency, CPU/memory,
   dependency failures, and telemetry ingestion gaps.
7. Keep Terraform plan/apply separate from application deployment.

## Production go-live blockers

The production tfvars currently contain echo-server placeholder images. These
are not the four real APIs and must be replaced with verified immutable ECR
image digests before go-live. Do not infer image tags or digests from repository
names.

The adopted SQL Server instance is currently documented as unencrypted and the
production configuration is single-AZ with SQL Server Express. These are
existing-resource and availability/capacity decisions; changing them may require
snapshot/restore or replacement. They are explicitly not changed by this
contract patch. Track encryption migration, Multi-AZ/edition sizing, backup
restore drills, and cross-AZ service placement as separate approved changes.

The infrastructure repository cannot prove that application endpoints, Vault
payloads, database migrations, or OTel SDK instrumentation work. Those checks
must run against the actual four application images in CI and in a staging
environment before production promotion.
