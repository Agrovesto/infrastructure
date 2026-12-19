# =============================================================================
# Variables — prod bootstrap
# =============================================================================

variable "aws_region" {
  type    = string
  default = "eu-west-1"
}

variable "project" {
  type    = string
  default = "agrovesto"
}

variable "environment" {
  description = "Environment being bootstrapped (this bootstrap only covers prod)"
  type        = string
  default     = "prod"
}

variable "state_bucket_name" {
  description = "Terraform state bucket. Empty = same convention as dev (nomaos-tfstate-<account-id>-<region>)"
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# GitHub Actions deploy role
# -----------------------------------------------------------------------------

variable "deploy_role_name" {
  type    = string
  default = "agrovesto-prod-github-deploy"
}

variable "github_sub_patterns" {
  description = "Allowed token.actions.githubusercontent.com:sub patterns for this repository's deploy role"
  type        = list(string)
  default = [
    "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/main",
    "repo:Agrovesto@101108012/infrastructure@1360104538:pull_request",
    # Apply jobs run in the "production" GitHub Environment, which changes the sub claim
    "repo:Agrovesto@101108012/infrastructure@1360104538:environment:production"
  ]
}

variable "create_oidc_provider" {
  description = "false if token.actions.githubusercontent.com is already registered in the prod account (or import it: terraform import aws_iam_openid_connect_provider.github arn:aws:iam::<acct>:oidc-provider/token.actions.githubusercontent.com)"
  type        = bool
  default     = true
}

variable "deploy_admin_access" {
  description = "true = attach AdministratorAccess to the deploy role (simplest). false (default) = scoped-but-generous policy listing the services the prod stack manages"
  type        = bool
  default     = false
}

variable "tags" {
  description = "Extra tags merged into every bootstrap resource"
  type        = map(string)
  default     = {}
}

variable "state_bucket_kms_key_arn" {
  description = "KMS key for the state bucket's default encryption. Empty = SSE-S3 (AES256). Set when importing a bucket that already uses SSE-KMS."
  type        = string
  default     = ""
}

variable "state_lifecycle_rule_id" {
  description = "Lifecycle rule id (set to the existing id when importing a bucket)"
  type        = string
  default     = "expire-old-state-versions"
}

variable "state_noncurrent_days" {
  description = "Days before noncurrent state versions expire"
  type        = number
  default     = 30
}


# -----------------------------------------------------------------------------
# Read-only Terraform plan role. PRs use this role; only trusted push jobs use
# the deploy role above. The plan role may read the selected state/config objects
# and acquire/release Terraform's S3 lock file, but cannot change AWS resources.
# -----------------------------------------------------------------------------

variable "plan_role_name" {
  description = "Dedicated GitHub Actions role for read-only Terraform plans"
  type        = string
  default     = "agrovesto-prod-github-plan"
}

variable "plan_github_sub_patterns" {
  description = "OIDC token subject patterns allowed to assume the read-only plan role"
  type        = list(string)
  default = [
    "repo:Agrovesto@101108012/infrastructure@1360104538:pull_request",
    "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/devops",
    "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/main"
  ]
}

variable "state_object_key" {
  description = "Terraform backend state key for this account; plan role reads it and locks its .tflock sibling"
  type        = string
  default     = "prod/bootstrap.tfstate"
}

variable "state_workspace_key_prefix" {
  description = "S3 backend workspace key prefix (Terraform default is env:)"
  type        = string
  default     = "env:"
}

variable "plan_s3_object_arns" {
  description = "Additional S3 object ARN patterns the plan role must read (for non-secret config objects managed by this stack)"
  type        = list(string)
  default     = []
}

variable "plan_ssm_parameter_arns" {
  description = "SSM parameter ARN patterns the plan role may read to refresh Terraform-managed SecureString resources"
  type        = list(string)
  default     = []
}
