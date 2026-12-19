# Production ECS services: Vault paths and per-service AppRoles

This runbook wires the six production API services to service-scoped KV v2
paths. Terraform exposes the path/access metadata and creates empty Secrets
Manager containers for AppRole credentials; an operator initializes Vault,
configures roles, and writes the real application payloads. No secret values or
application-specific appsettings schema are invented by Terraform.

## ECS names and deployment controller

The current production defaults resolve to:

- **ECS cluster:** `agrovesto-prod` (`terraform output ecs_cluster_name`).
- **Application ECS services:** `wallet`, `onboarding`, `input`, `moneval`,
  `serviceprovider`, and `agx`.
- **Vault ECS service:** `vault` when `enable_vault = true` (true by default).
- `terraform output ecs_service_names` returns the service-name map; it includes
  `vault` when Vault is enabled.

The application services and Vault explicitly use
`deployment_controller.type = "ECS"`, also reported by
`terraform output ecs_deployment_controller`. This is the ECS rolling
deployment controller with the configured deployment circuit breaker and
rollback—not the CodeDeploy blue/green controller.

## Per-service path convention

Paths are deliberately mapped to each application's existing configuration
contract. Dev uses the `staging` namespace; this Prod stack uses `prod`. Input
Financing retains the legacy `input-financing` name and singular `appsetting`
suffix. Wallet and AGX each use their own dedicated service namespace:

| ECS service | Vault UI / `Vault:SecretPath` | KV v2 API path | AppRole | Secrets Manager credential name |
|---|---|---|---|---|
| `wallet` | `kv/wallet/prod/appsettings` | `kv/data/wallet/prod/appsettings` | `prod-wallet` | `agrovesto-prod/wallet/vault-approle` |
| `onboarding` | `kv/onboarding/prod/appsettings` | `kv/data/onboarding/prod/appsettings` | `prod-onboarding` | `agrovesto-prod/onboarding/vault-approle` |
| `input` | `kv/input-financing/prod/appsetting` | `kv/data/input-financing/prod/appsetting` | `prod-input` | `agrovesto-prod/input/vault-approle` |
| `moneval` | `kv/moneval/prod/appsettings` | `kv/data/moneval/prod/appsettings` | `prod-moneval` | `agrovesto-prod/moneval/vault-approle` |
| `serviceprovider` | `kv/serviceprovider/prod/appsettings` | `kv/data/serviceprovider/prod/appsettings` | `prod-serviceprovider` | `agrovesto-prod/serviceprovider/vault-approle` |
| `agx` | `kv/agx/prod/appsettings` | `kv/data/agx/prod/appsettings` | `prod-agx` | `agrovesto-prod/agx/vault-approle` |

There is no separate `nomaos` ECS service in Prod; Wallet uses its own
`kv/wallet/prod/appsettings` path and AppRole. AGX is registered as a sixth ECS
service and has its own AppRole and `kv/agx/prod/appsettings` path. Its current
ECS image is the same echo-server bootstrap placeholder used by the other APIs;
replace it with the real AGX API image before routing production traffic. The
infrastructure does not create or migrate an AGX database as part of this PR.

Each policy grants `read` only on that service's KV path and descendants. It
also grants only self-token renew/lookup/revoke capabilities. `token_no_default_policy`
remains enabled; no service can list or write KV data or read another service's
path. AppRole tokens have a 1-hour TTL and a 24-hour maximum; SecretIDs are
valid for one year (`8760h`), so schedule rotation before expiry.

When `vault_secrets_enabled = true`, ECS sets `Vault__SecretPath` to the path
inside the `kv` mount and `Vault__Path` to the combined `kv/<secret-path>` value
for the Onboarding `Vault:Path` contract. Tasks receive `Vault__MountPoint=kv`,
`Vault__Address`, `Vault__Uri` and the compatible `VAULT_*` variables.

The default `vault_auth_method = "approle"` preserves the existing flow:
ECS injects the service's RoleID and SecretID from its dedicated Secrets Manager
bundle under both `VAULT_ROLE_ID` / `VAULT_SECRET_ID` and the .NET
`Vault__RoleId` / `Vault__SecretId` names. M&E's AppRole values remain
Base64-encoded because its application decodes them at startup; the other API
credentials remain raw.

An opt-in `vault_auth_method = "aws"` mode is prepared alongside AppRole.
Each API has a dedicated ECS task role. Terraform injects `VAULT_AUTH_METHOD=aws`,
the matching `VAULT_AWS_ROLE`, region and `VAULT_AWS_IAM_SERVER_ID` (and the
equivalent .NET `Vault__*` values). The application signs an STS
`GetCallerIdentity` request with its short-lived ECS task-role credentials and
logs in through Vault's AWS auth method. In this mode ECS injects neither
AppRole RoleID/SecretID nor the RDS master DB fields; application settings,
including connection strings, must already exist at that service's KV path.

**Do not switch `vault_auth_method` to `aws` until the application PRs are
merged/deployed, the Vault AWS auth mount is configured, and all six role
bindings have been created and tested.** With the infrastructure applied and
`vault_auth_method=approle`, run `bash prod/configure-vault-aws-iam.sh` from
the repository root after authenticating the Vault CLI as an administrator.
That script is idempotent and binds each role only to its corresponding ECS
task-role ARN and existing read-only KV policy. It does not create secret
payloads or remove AppRole credentials.

Keep `configure-vault-services.sh`, its AppRole policies and Secrets Manager
bundles during the migration window. They are the rollback path; remove them
only after the IAM mode has been deployed, observed and tested successfully.
The RDS master credential in Secrets Manager remains for DB initialization and
the non-Vault bootstrap mode. Production Fargate does not use host-side `.env`
files. Dev stays on AppRole until each container can receive a distinct AWS
identity (the current shared EC2 instance profile cannot distinguish services).

## Provision access and credentials

1. Apply Prod with `enable_vault = true` and
   `vault_secrets_enabled = false`. This creates the Vault ECS service and an
   empty Secrets Manager credential secret for each API. The bootstrap DB
   credentials remain sourced from the RDS-managed Secrets Manager secret.
2. Initialize/unseal Vault and securely save the root/break-glass token. Do not
   put it in Terraform variables, command arguments, CI logs, or shell history.
3. From a private operator workstation with Terraform state access, Vault CLI,
   AWS CLI and Python 3, and an AWS identity permitted to get/put these Secrets
   Manager values (plus `ecs:UpdateService` and `ecs:DescribeServices` for
   rotation), run:

   ```bash
   cd prod
   bash configure-vault-services.sh
   ```

   The script reads the non-secret `vault_service_access` output, prompts for
   the Vault token without echo if needed, checks that Vault is initialized and
   unsealed, enables KV v2/AppRole only if absent, then writes one read policy
   and AppRole per ECS API. It stores the RoleID, SecretID and SecretID accessor
   JSON in that API's Secrets Manager secret. It does not print those values.
   The same command is safe to rerun and preserves a provisioned SecretID.
4. Create each service's actual appsettings JSON payload using the application
   team's approved schema and secret-handling process. Store it in a root/user-
   only file with mode `0600`, then write it using the helper:

   ```bash
   chmod 0600 /secure/path/wallet-appsettings.json
   bash prod/write-vault-service-secret.sh wallet /secure/path/wallet-appsettings.json
   ```

   The helper sends the JSON through stdin to
   `kv/data/wallet/prod/appsettings`; payload contents are not command arguments
   or terminal output. Repeat with one file per service. No database users,
   passwords or appsettings fields are fabricated by this infrastructure.

   Use distinct service-scoped database logins where possible. Do not copy the
   shared RDS master credential into each app path; this infrastructure does not
   create application SQL users or infer the appsettings schema.
5. Confirm the application images understand their own path and KV v2
   response shape. In particular, M&E expects Base64-encoded AppRole credentials.
   Production application code treats Vault as mandatory (Onboarding rejects an
   explicit Vault disable outside Development), so do not roll out the real API
   images while the task definitions are still in the placeholder/bootstrap
   state.
6. Only after every path, AppRole SecretID, and payload is ready, set
   `vault_secrets_enabled = true` and apply. ECS task definitions then inject
   each service's RoleID/SecretID from its own Secrets Manager ARN and stop
   injecting the RDS master `DB_USER` / `DB_PASSWORD` fields. The applications
   must obtain their database credentials from Vault. Deploy the real API images
   with this apply (or immediately after it) and verify readiness. Any app that
   still relies on the bootstrap DB environment variables must be corrected
   before enabling this switch.

## SecretID rotation

Rotate one service after exposure or on the planned rotation schedule:

```bash
cd prod
bash configure-vault-services.sh --rotate wallet
```

The helper creates a replacement SecretID, writes the new bundle to Secrets
Manager, forces that ECS service to deploy and waits for it to become stable,
then revokes the previous SecretID. Already-issued Vault tokens can remain valid
until revoked or they expire (maximum 24 hours). `--rotate-all` rotates every
API service. Never copy a credential bundle between service secrets.

## Terraform outputs and controls

- `terraform output ecs_cluster_name`
- `terraform output ecs_service_names`
- `terraform output ecs_deployment_controller`
- `terraform output -json vault_service_access`

The last output contains only non-secret path/mount/environment metadata, the
Vault-mode Boolean, role/policy names, ECS service names and Secrets Manager
ARNs—not SecretIDs or application secret values. The AWS ECS
task execution role receives permission to retrieve the referenced credentials
when Vault mode is enabled; containers receive only the two fields declared in
their own task definition. The regular ECS task role is not used as Vault
identity in this AppRole design.
