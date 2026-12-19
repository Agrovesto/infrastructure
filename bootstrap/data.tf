# =============================================================================
# Data sources — bootstrap
# =============================================================================

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

# GitHub Actions OIDC thumbprints, discovered live from the endpoint.
data "tls_certificate" "github_actions" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  name = "${var.project}-${var.environment}"

  state_bucket_name = var.state_bucket_name != "" ? var.state_bucket_name : "nomaos-tfstate-${data.aws_caller_identity.current.account_id}-${data.aws_region.current.name}"

  oidc_url = "https://token.actions.githubusercontent.com"

  # The ARN the deploy role trusts, whether we create the provider here or
  # it already exists in the account.
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"

  tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Stack       = "bootstrap"
    },
    var.tags
  )
}

# --- Deploy role trust policy ---------------------------------------------------

data "aws_iam_policy_document" "deploy_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.github_sub_patterns
    }
  }
}

# --- tfstate bucket policy: enforce TLS ------------------------------------------

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      "arn:aws:s3:::${local.state_bucket_name}",
      "arn:aws:s3:::${local.state_bucket_name}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}
