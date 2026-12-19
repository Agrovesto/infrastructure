#!/usr/bin/env bash
# Provision Vault AWS IAM auth roles for the six Production ECS API task roles.
# This prepares Vault auth; it does not switch ECS tasks from AppRole.
set -Eeuo pipefail
umask 077

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
prod_dir="$script_dir"

fail() { printf 'Prod Vault AWS IAM setup refused: %s\n' "$1" >&2; exit 1; }
command -v terraform >/dev/null || fail "terraform is required"
command -v vault >/dev/null || fail "Vault CLI is required"
command -v python3 >/dev/null || fail "python3 is required"
[[ -n "${VAULT_ADDR:-}" ]] || fail "VAULT_ADDR must point at the Production Vault endpoint"
[[ -n "${VAULT_TOKEN:-}" ]] || fail "VAULT_TOKEN must be set in the operator environment (never pass it as a script argument)"

access_json="$(terraform -chdir="$prod_dir" output -json vault_service_access)"
[[ -n "$access_json" ]] || fail "terraform output vault_service_access is empty; apply Production with enable_vault=true first"

rows="$(python3 -c '
import json, sys
doc = json.load(sys.stdin)
root = doc.get("value", doc)
if not isinstance(root, dict) or not root.get("services"):
    raise SystemExit("vault_service_access does not contain services")
mount = root.get("aws_auth_mount") or "aws"
server_id = root.get("aws_iam_server_id") or ""
if not server_id:
    raise SystemExit("aws_iam_server_id is missing from terraform output")
print("META\t" + mount + "\t" + server_id)
for name, item in sorted(root["services"].items()):
    role = item.get("aws_auth_role") or name
    arn = item.get("task_role_arn") or ""
    policy = item.get("policy") or ""
    path = item.get("secret_path") or ""
    if not arn.startswith("arn:aws:iam::") or not policy or not path.startswith("kv/"):
        raise SystemExit(f"service {name} is missing task_role_arn, policy, or KV path")
    print("\t".join(["ROLE", role, arn, policy, path]))
' <<<"$access_json")" || fail "could not parse vault_service_access"

mount=""
server_id=""
while IFS=$'\t' read -r kind a b c d e; do
  case "$kind" in
    META) mount="$a"; server_id="$b" ;;
    ROLE) ;;
    *) fail "unexpected Terraform output row" ;;
  esac
done <<<"$rows"

[[ -n "$mount" && -n "$server_id" ]] || fail "auth mount or IAM server ID is empty"

status="$(vault status -format=json 2>/dev/null)" || fail "could not query Vault status; check VAULT_ADDR/VAULT_TOKEN and network access"
python3 -c '
import json,sys
s=json.load(sys.stdin)
if not s.get("initialized"): raise SystemExit("Vault is not initialized")
if s.get("sealed"): raise SystemExit("Vault is sealed")
' <<<"$status" || fail "Vault must be initialized and unsealed"

auth_list="$(vault auth list -format=json)" || fail "could not list Vault auth methods"
auth_state="$(python3 -c '
import json,sys
d=json.load(sys.stdin)
key=sys.argv[1].rstrip("/")+"/"
m=d.get(key)
if m is None: print("missing")
elif m.get("type") == "aws": print("aws")
else: print("incompatible")
' "$mount" <<<"$auth_list")"
case "$auth_state" in
  missing)
    vault auth enable -path="$mount" aws >/dev/null
    printf 'Enabled Vault AWS auth mount: %s/\\n' "$mount"
    ;;
  aws) ;;
  *) fail "auth/$mount exists but is not the AWS auth method" ;;
esac

region="${AWS_REGION:-eu-west-1}"
vault write "auth/$mount/config/client" \
  iam_server_id_header_value="$server_id" \
  sts_endpoint="https://sts.$region.amazonaws.com" >/dev/null
printf 'Configured Vault AWS auth client (mount=%s, region=%s, server-id=%s).\n' "$mount" "$region" "$server_id"

# Ensure KV v2 is mounted before writing the per-service read policies.
mounts_json="$(vault secrets list -format=json)" || fail "could not list Vault secret engines"
kv_state="$(python3 -c '
import json,sys
m=json.load(sys.stdin).get("kv/")
if m is None: print("missing")
elif m.get("type") == "kv" and str(m.get("options",{}).get("version","")) == "2": print("kv-v2")
else: print("incompatible")
' <<<"$mounts_json")"
case "$kv_state" in
  missing) vault secrets enable -path=kv kv-v2 >/dev/null ;;
  kv-v2) ;;
  *) fail "kv/ exists but is not KV version 2" ;;
esac

while IFS=$'\t' read -r kind role role_arn policy secret_path; do
  [[ "$kind" == "ROLE" ]] || continue
  path_suffix="${secret_path#kv/}"
  vault policy write "$policy" - <<POLICY >/dev/null
# Each API can read only its own KV v2 data path.
path "kv/data/$path_suffix" {
  capabilities = ["read"]
}
path "kv/data/$path_suffix/*" {
  capabilities = ["read"]
}
path "auth/token/renew-self" {
  capabilities = ["update"]
}
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
path "auth/token/revoke-self" {
  capabilities = ["update"]
}
POLICY
  vault write "auth/$mount/role/$role" \
    auth_type=iam \
    bound_iam_principal_arn="$role_arn" \
    policies="$policy" \
    resolve_aws_unique_ids=true \
    token_no_default_policy=true \
    token_period=15m >/dev/null
  printf 'Configured AWS IAM Vault role: %s -> %s (%s; %s)\n' "$role" "$role_arn" "$policy" "$secret_path"
done <<<"$rows"

printf '\nKV v2 read policies and AWS IAM auth roles are configured. Set vault_secrets_enabled=true only after all KV payloads have been verified.\n'
