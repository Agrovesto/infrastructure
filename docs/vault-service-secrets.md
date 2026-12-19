# Dev API secrets in Vault and per-service env files

This runbook configures the **Dev EC2 API services** (`var.apis` in
`dev/terraform.auto.tfvars`) to authenticate to the existing dev Vault. Prod's
six ECS APIs use the separate AppRole and Secrets Manager design documented in
[the Prod runbook](prod-vault-service-secrets.md); Prod does not use EC2 host env
files.

The list is generated from Terraform, so a newly added API gets its own path,
read policy, AppRole and env-file location on the next apply/bootstrap. The Dev
Terraform environment remains named `dev`; its Vault path namespace is `staging`
to match the application configuration contract.

## Layout and access boundaries

For the current Dev API map, Terraform creates a separate read policy, AppRole
and host env file for each API. Wallet and AGX each use their own matching
logical path. Input Financing retains its legacy logical service name and
singular `appsetting` suffix.

| API | KV v2 path in Vault UI | Policy | AppRole | Host env file |
|---|---|---|---|---|
| `nomaos` | `kv/nomaos/staging/appsettings` | `dev-nomaos-read` | `dev-nomaos` | `/data/vault/services/nomaos.env` |
| `wallet` | `kv/wallet/staging/appsettings` | `dev-wallet-read` | `dev-wallet` | `/data/vault/services/wallet.env` |
| `onboarding` | `kv/onboarding/staging/appsettings` | `dev-onboarding-read` | `dev-onboarding` | `/data/vault/services/onboarding.env` |
| `input` | `kv/input-financing/staging/appsetting` | `dev-input-read` | `dev-input` | `/data/vault/services/input.env` |
| `moneval` | `kv/moneval/staging/appsettings` | `dev-moneval-read` | `dev-moneval` | `/data/vault/services/moneval.env` |
| `serviceprovider` | `kv/serviceprovider/staging/appsettings` | `dev-serviceprovider-read` | `dev-serviceprovider` | `/data/vault/services/serviceprovider.env` |
| `agx` | `kv/agx/staging/appsettings` | `dev-agx-read` | `dev-agx` | `/data/vault/services/agx.env` |

The policy for each service grants `read` only on that service's KV v2 data
path (`kv/data/<logical-secret-path>`) and descendants. Wallet and Nomaos
have distinct AppRoles and policies. AGX also has its own isolated read policy.
No service can list or write KV data or read another service's path. The only
auth paths are `auth/token/renew-self`, `auth/token/lookup-self` and
`auth/token/revoke-self`; the human Vault operator policy remains separate.

Each generated `.env` contains the legacy `VAULT_*` settings and the standard
.NET `Vault__*` settings. `VAULT_SECRET_PATH` and `Vault__SecretPath` contain
the path *inside* the `kv` mount (without the `kv/` prefix); `Vault__Path`
contains the combined mount and secret path for Onboarding's
`Vault:Path` binding. The script writes `Vault__Enabled=true` only after the
AppRole has been configured. M&E's code requires Base64-encoded UTF-8 AppRole
RoleID and SecretID values, so only its two credential values are Base64-encoded
in its env file. The other APIs use raw AppRole IDs.

AppRole tokens have a 1-hour TTL and a 24-hour maximum TTL. SecretIDs are valid
for one year to support host restarts and blue/green slots, and can be explicitly
rotated. The service env files are owned by `root:docker` with mode `0640`;
the directory is `root:docker` mode `0750`. They are stored on the dedicated
encrypted Vault EBS volume, so they survive EC2 replacement with that volume.
EBS snapshots include these AppRole credentials too—restrict snapshot and
volume access accordingly.

Compose-managed APIs and Vault already share the Compose network. The
independently deployed blue/green slots use the external `nomaos_edge` network;
a small post-Compose hook attaches the existing Vault container there with the
`vault` DNS alias, so policy/config refreshes do not recreate Vault just to add a
network. Services use `http://vault:8200` on the private Docker network; port
8200 remains loopback-bound on the EC2 host and is not opened in the security
group. Do not publish service env files to the host-config S3 bucket, Git,
Terraform state, CI output or application logs.

## Provision AppRoles and env files

1. Apply the Dev infrastructure changes and wait for the fresh Vault setup to
   finish. Vault must already be **initialized and unsealed**. For the dedicated
   EBS and KMS prerequisites, follow [Fresh dev Vault setup](vault-fresh-setup.md).
2. Ensure the host has synced the host-config bucket (a Terraform apply runs the
   SSM refresh association). The scripts and non-secret policy HCL files should
   exist under `/opt/agrovesto/scripts` and `/opt/agrovesto/vault/service-policies`.
3. Open an approved private administrative session on the host. Run the setup
   from a root shell:

   ```bash
   sudo -i
   bash /opt/agrovesto/scripts/configure-vault-services.sh
   ```

   The script prompts without echo for a Vault administrator token if
   `VAULT_TOKEN` is not already set. **Do not use SSM Run Command or a session
   with input/output logging enabled for a root token.** Do not place the token
   in a command argument, shell history, `.env` file or Terraform variable.
4. The script verifies `/data/vault` is mounted and Vault is initialized and
   unsealed, enables KV v2 at `kv/` and AppRole at `auth/approle/` only if each is
   absent, writes one read-only policy and role per API, then writes the private
   env files. It is safe to rerun: it updates policy/role settings but preserves
   an existing valid SecretID unless rotation is requested. SecretID values are
   never printed. No secret payload is fabricated or copied from the SQL Server
   `sa` password.

The script provisions the **path and access policy**, not application data. KV
paths become visible when a secret is written. The real secret keys depend on
each API's configuration; common examples are `DB_USER`, `DB_PASSWORD`,
`DB_NAME`, or service-specific API credentials. Use individual database logins
and passwords where possible—do not share SQL Server `sa` credentials across
services. If an app also receives `DB_CONNECTION_STRING`, keep credentials out
of that value and construct it from the KV data, or store the complete
connection string only in Vault. The API must support AppRole login and KV v2
reads; infrastructure only supplies its own Vault connection details.

## Write a service's secret payload

Prepare a non-empty JSON object using your approved secret-handling process and
store it temporarily in a root-only file (for example under `/run`, which is
memory-backed). The JSON values are sent to Vault through stdin; they are not
passed as command-line arguments or printed by the helper. Example **shape only**:

```json
{
  "DB_USER": "<service-specific database login>",
  "DB_PASSWORD": "<secret value>",
  "DB_NAME": "wallet"
}
```

Restrict the file before writing it:

```bash
chmod 0600 /run/wallet-secrets.json
bash /opt/agrovesto/scripts/write-vault-service-secret.sh wallet /run/wallet-secrets.json
```

The helper rejects files readable by group/other, rejects unknown service names,
wraps the object for KV v2, writes to the mapped service path (for
example `kv/data/wallet/staging/appsettings` for Wallet), and suppresses the Vault response body. Remove the temporary JSON file using the approved local
handling process after a successful write. Never type real secret values in the
command itself or commit the JSON file.

## Application rollout and verification

- Compose-managed API services load `/data/vault/services/<service>.env` using
  the optional `env_file` entry in the rendered Compose file. After provisioning
  or rotating credentials, recreate the relevant Compose API container so it
  receives the current env file.
- Blue/green slots are launched by the app repository, not this Compose project.
  Its deploy wrapper must load the matching host env file before launching a
  slot; the reference implementation is
  [`docs/examples/deploy.sh`](examples/deploy.sh). Redeploy each API after its
  KV payload and env file are ready.
- The app should authenticate using its service's `VAULT_ROLE_ID` and
  `VAULT_SECRET_ID`, then read `VAULT_SECRET_PATH` inside the `kv` mount using
  its KV v2 client. The Compose services also receive `Vault__SecretPath`; the
  Onboarding service additionally receives combined `Vault__Path`. The
  blue/green deployment wrapper must load and pass through the complete
  service env file before creating a slot. If the application reads Vault
  dynamically after startup, it must renew or reauthenticate before its 24-hour
  maximum token TTL. Do not log the env values, Vault response, token, connection
  strings or secret data.
- Review file names and modes without printing contents:

  ```bash
  find /data/vault/services -maxdepth 1 -type f -name '*.env' -printf '%m %u:%g %f\n'
  ```

The infrastructure bootstrap does not deploy app code or prove that an app
actually reads its KV path. Validate one service end-to-end with a non-production
secret before rolling the remaining services.

## SecretID rotation

Rotate one API when its SecretID is exposed or during planned credential rotation:

```bash
bash /opt/agrovesto/scripts/configure-vault-services.sh --rotate wallet
```

The script creates the replacement, atomically updates that service's env file,
then revokes the previous SecretID using its accessor. Already-issued Vault tokens
remain valid until revoked or expired, so redeploy the app and account for the
24-hour maximum token TTL. `--rotate-all` rotates all API SecretIDs. Do not copy
SecretIDs between API files; each policy is intentionally isolated.

## Scope and production

This runbook covers the Dev EC2 APIs and their host env files. It does not create
SQL logins, guess app-specific secret fields or write passwords without an
operator-provided payload. Prod Fargate uses a separate per-service AppRole and
AWS Secrets Manager contract; see [Prod ECS Vault service access](prod-vault-service-secrets.md).
