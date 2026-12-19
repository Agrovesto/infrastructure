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

output "plan_role_arn" {
  value       = aws_iam_role.plan.arn
  description = "Store as AWS_PLAN_ROLE_ARN_DEV or AWS_PLAN_ROLE_ARN_PROD; used only by read-only Terraform plan jobs"
}

output "oidc_provider_arn" {
  value       = local.oidc_provider_arn
  description = "The GitHub Actions OIDC provider in this account"
}

output "next_steps" {
  description = "Commands for wiring the account-specific GitHub Actions roles"
  value       = <<-EOT

    This bootstrap manages the ${var.environment} account. Its state is local;
    keep terraform.tfstate and a secure backup because it records the OIDC roles.

    1. Store the deploy role ARN as a GitHub Actions secret:

         gh secret set AWS_ROLE_ARN_${upper(var.environment)} --body "${aws_iam_role.deploy.arn}"

    2. Store the read-only plan role ARN as a GitHub Actions secret:

         gh secret set AWS_PLAN_ROLE_ARN_${upper(var.environment)} --body "${aws_iam_role.plan.arn}"

       PRs use this read-only role. It can read Terraform state and approved
       non-secret config, and can create/delete only the Terraform .tflock
       object. It cannot apply infrastructure changes or retrieve Secrets
       Manager values.

    3. Keep the repository secrets in Settings > Secrets and variables > Actions.
       The deploy role is used only by trusted push apply jobs and protected
       GitHub Environments. The plan role is used for PR and validation plans.

    Terraform workload backends are already configured in dev/versions.tf and
    prod/versions.tf. This bootstrap does not migrate or rewrite those states.

  EOT
}
