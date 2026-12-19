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
  description = "Copy/paste the remaining wiring (also in bootstrap/README.md)"
  value       = <<-EOT

    1. Point the prod backend at the state bucket:

         sed -i 's/PROD_ACCOUNT_ID/${data.aws_caller_identity.current.account_id}/' ../prod/versions.tf

       (replacing this value: ${local.state_bucket_name})

    2. Store the deploy role ARN as the prod workflow secret:

         gh secret set AWS_ROLE_ARN_PROD --body "${aws_iam_role.deploy.arn}"

       (or: repo Settings > Secrets and variables > Actions > New repository secret
        name AWS_ROLE_ARN_PROD, value ${aws_iam_role.deploy.arn})

    3. Store the read-only plan role ARN as the matching Actions secret:

         gh secret set ${var.environment == "dev" ? "AWS_PLAN_ROLE_ARN_DEV" : "AWS_PLAN_ROLE_ARN_PROD"} --body "${aws_iam_role.plan.arn}"

       This role can read the stack state and approved config objects and can
       manage only Terraform lock files. It cannot apply infrastructure changes.

    4. Install the workflow and let CI do the rest:

         cp ../prod.workflow.yml ../.github/workflows/prod.yml
         git add ../.github/workflows/prod.yml ../prod/versions.tf && \
           git commit -m "wire prod backend + deploy role" && git push

       PRs use the read-only plan role; trusted pushes use the deploy role
       for apply after the reviewed plan reports changes.

  EOT
}
