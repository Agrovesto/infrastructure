# =============================================================================
# IAM — GitHub Actions OIDC provider + Terraform deploy role
# =============================================================================

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url             = local.oidc_url
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [for cert in data.tls_certificate.github_actions.certificates : cert.sha1_fingerprint]

  tags = local.tags
}

resource "aws_iam_role" "deploy" {
  name               = var.deploy_role_name
  description        = "GitHub Actions OIDC role for trusted Terraform plans and protected deployments in ${local.name}"
  assume_role_policy = data.aws_iam_policy_document.deploy_assume.json

  max_session_duration = 3600

  tags = local.tags
}

# The per-account inline policy `TerraformPlanAndDeploy` is attached outside
# this bootstrap module. This module owns the OIDC trust and role lifecycle only.
# Keeping permissions separate avoids silently reattaching AdministratorAccess
# or adding a second, broader deployment policy.
