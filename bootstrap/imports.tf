# =============================================================================
# One-shot import blocks: adopt the existing AWS resources into this stack's
# state (see docs/import-runbook.md). After the first clean apply they are
# no-ops; delete this file once `terraform plan` shows "No changes".
# =============================================================================

variable "account_id" {
  description = "Account being bootstrapped (import ids are account-scoped)"
  type        = string
}

locals {
  import_state_bucket = "nomaos-tfstate-${var.account_id}-eu-west-1"
}

import {
  to = aws_s3_bucket.state
  id = local.import_state_bucket
}

import {
  to = aws_s3_bucket_public_access_block.state
  id = local.import_state_bucket
}

import {
  to = aws_s3_bucket_versioning.state
  id = local.import_state_bucket
}

import {
  to = aws_s3_bucket_server_side_encryption_configuration.state
  id = local.import_state_bucket
}

# discovery-{dev,prod}.txt: "STATE lifecycle: yes", "STATE policy: yes" in both accounts.
import {
  to = aws_s3_bucket_lifecycle_configuration.state
  id = local.import_state_bucket
}

import {
  to = aws_s3_bucket_policy.state
  id = local.import_state_bucket
}

import {
  to = aws_iam_role.deploy
  id = var.deploy_role_name
}

import {
  to = aws_iam_openid_connect_provider.github[0]
  id = "arn:aws:iam::${var.account_id}:oidc-provider/token.actions.githubusercontent.com"
}
