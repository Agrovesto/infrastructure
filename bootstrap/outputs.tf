# =============================================================================
# Outputs — bootstrap
# =============================================================================

output "state_bucket_name" {
  value       = aws_s3_bucket.state.id
  description = "Terraform state bucket for this account"
}

output "deploy_role_arn" {
  value       = aws_iam_role.deploy.arn
  description = "Store as the trusted deploy-role Actions secret for this account"
}

output "oidc_provider_arn" {
  value       = local.oidc_provider_arn
  description = "The GitHub Actions OIDC provider in this account"
}

output "next_steps" {
  description = "Commands for wiring the account-specific GitHub Actions role"
  value       = <<-EOT

    This bootstrap manages the ${var.environment} account. Its state is local;
    keep terraform.tfstate and a secure backup because it records the OIDC role.

    1. Store the single account role ARN as a GitHub Actions secret:

         gh secret set AWS_ROLE_ARN_${upper(var.environment)} --body "${aws_iam_role.deploy.arn}"

    2. Verify that the role has the account's `TerraformPlanAndDeploy` inline policy
       attached and that `AdministratorAccess` is not attached. This bootstrap
       manages the role and its OIDC trust, not its permission policy.

    3. Trusted pushes to the approved branches can use this role for remote
       Terraform plans. Protected GitHub Environment jobs use the same role for
       apply. Pull-request workflows do not receive AWS credentials or read
       remote Terraform state.

    Terraform workload backends are configured in dev/versions.tf and
    prod/versions.tf. This bootstrap does not migrate or rewrite those states.

  EOT
}
