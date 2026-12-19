# =============================================================================
# Per-service Vault access for the production ECS APIs
#
# Each ECS service has a distinct KV path and IAM task role. AppRole credential
# containers are retained only as a legacy fallback; production selects AWS IAM
# authentication and does not create or inject long-lived AppRole SecretIDs.
# =============================================================================

locals {
  vault_kv_mount         = "kv"
  vault_path_environment = "prod"
  vault_service_paths = {
    for service in keys(var.services) :
    service => "${local.vault_kv_mount}/${lookup({
      wallet = "wallet/${local.vault_path_environment}/appsettings"
      agx    = "agx/${local.vault_path_environment}/appsettings"
      input  = "input-financing/${local.vault_path_environment}/appsetting"
    }, service, "${service}/${local.vault_path_environment}/appsettings")}"
  }
}

resource "aws_secretsmanager_secret" "vault_service_credentials" {
  for_each = var.enable_vault && var.vault_auth_method == "approle" ? var.services : {}

  name                    = "${local.name}/${each.key}/vault-approle"
  description             = "AppRole credentials for ${each.key} to access its own production Vault path"
  recovery_window_in_days = 30

  tags = merge(local.tags, { Service = each.key })
}
