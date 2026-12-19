# Bootstrap import for the DEV account (353833416626).
#   AWS_PROFILE=agrovesto-dev terraform plan -state=dev.tfstate -var-file=dev.tfvars
account_id       = "353833416626"
environment      = "dev"
deploy_role_name = "nomaos-dev-github-terraform"

# The same role performs remote plans on trusted branch pushes and applies
# inside the protected dev GitHub Environment. PRs do not assume this role.
github_sub_patterns = [
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/devops",
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/dev",
  "repo:Agrovesto@101108012/infrastructure@1360104538:environment:dev"
]

# Verify before bootstrap apply:
# - Inline policy TerraformPlanAndDeploy is attached to the role.
# - AdministratorAccess is NOT attached.
# - The account role trust is restricted to the subjects listed above.

# Match the live bucket (import plan 2026-09-23: SSE-KMS with bucket key,
# rule "retention-and-incomplete-uploads", noncurrent 365 days).
state_lifecycle_rule_id  = "retention-and-incomplete-uploads"
state_noncurrent_days    = 365
state_bucket_kms_key_arn = "arn:aws:kms:eu-west-1:353833416626:key/31f57b1f-cbde-4aa6-8c6e-18e129c80fb6"
