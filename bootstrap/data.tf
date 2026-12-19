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

# --- Read-only Terraform plan role trust and permissions ----------------------

data "aws_iam_policy_document" "plan_assume" {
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
      values   = var.plan_github_sub_patterns
    }
  }
}

# ReadOnlyAccess supplies Describe/List/Get APIs used to refresh resources.
# These guardrails block direct secret-value/log reads and arbitrary S3 data.
# Note: Terraform state itself can contain sensitive values. Only trusted PR
# contributors should be allowed to trigger a remote plan against this state.
data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ReadTerraformStateBucket"
    actions   = ["s3:GetBucketLocation", "s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.state_bucket_name}"]
  }

  statement {
    sid       = "ReadTerraformState"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = [
      "arn:aws:s3:::${local.state_bucket_name}/${var.state_object_key}",
      "arn:aws:s3:::${local.state_bucket_name}/${var.state_workspace_key_prefix}/*/${var.state_object_key}"
    ]
  }

  # Plans take a short-lived S3 lock. The role may change lock files only,
  # never the actual state snapshot.
  statement {
    sid       = "ManageTerraformLockFiles"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "arn:aws:s3:::${local.state_bucket_name}/${var.state_object_key}.tflock",
      "arn:aws:s3:::${local.state_bucket_name}/${var.state_workspace_key_prefix}/*/${var.state_object_key}.tflock"
    ]
  }

  statement {
    sid       = "DenyApplicationSecretReads"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:BatchGetSecretValue"]
    resources = ["*"]
  }

  statement {
    sid    = "DenyOperationalLogContentReads"
    effect = "Deny"
    actions = [
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:StartQuery",
      "logs:GetQueryResults",
      "logs:GetLogRecord",
      "rds:DownloadDBLogFilePortion",
      "rds:DownloadCompleteDBLogFile"
    ]
    resources = ["*"]
  }
  statement {
    sid     = "DenyUnapprovedS3ObjectReads"
    effect  = "Deny"
    actions = ["s3:GetObject", "s3:GetObjectVersion"]
    not_resources = concat(
      ["arn:aws:s3:::${local.state_bucket_name}/*"],
      var.plan_s3_object_arns
    )
  }

  statement {
    sid     = "DenyUnapprovedSecureParameterReads"
    effect  = "Deny"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
      "ssm:GetParameterHistory"
    ]
    not_resources = var.plan_ssm_parameter_arns
  }

  # Decryption is allowed only when S3 or SSM retrieves data already allowed
  # above. The plan role cannot call KMS directly.
  statement {
    sid       = "DecryptApprovedStateAndParameters"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.aws_region}:${data.aws_caller_identity.current.account_id}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "s3.${var.aws_region}.amazonaws.com",
        "ssm.${var.aws_region}.amazonaws.com"
      ]
    }
  }
}
# --- Deploy role permissions (scoped-but-generous) -------------------------------
#
# The role is assumed only by trusted push apply jobs. It must manage every AWS
# service the selected stack creates. Tighten with a permissions boundary once
# the stack permission surface has been verified.

data "aws_iam_policy_document" "deploy_scoped" {
  #checkov:skip=CKV_AWS_109: Terraform-managed deploy role — it must be able to create IAM roles/policies for the stack (EFS/ECS/RDS/ALB depend on it). Scope down later with a permissions boundary.
  #checkov:skip=CKV_AWS_111: write access across the managed services is the point of the deploy role.
  #checkov:skip=CKV_AWS_286: see above
  #checkov:skip=CKV_AWS_355: see above
  #checkov:skip=CKV_AWS_356: service-level * actions on * resources are required because Terraform creates arbitrarily-named resources in the account.
  #checkov:skip=CKV_AWS_107: broad permissions are the definition of a Terraform deploy role; cap with a permissions boundary later.
  #checkov:skip=CKV_AWS_108: broad permissions are the definition of a Terraform deploy role; cap with a permissions boundary later.
  #checkov:skip=CKV_AWS_110: broad permissions are the definition of a Terraform deploy role; cap with a permissions boundary later.
  statement {
    sid = "ManagedServices"
    actions = [
      "ec2:*",                  # VPC, subnets, route tables, SGs, EIPs, NAT, flow logs
      "ecs:*",                  # cluster, task definitions, services
      "ecr:*",                  # repositories, lifecycle policies
      "elasticloadbalancing:*", # ALB, target groups, listeners, rules
      "rds:*",                  # SQL Server instance, subnet group, monitoring
      "acm:*",                  # wildcard certificate + validation
      "s3:*",                   # ALB access-log bucket (+ tfstate reads below)
      "secretsmanager:*",       # master-secret bootstrap
      "logs:*",                 # service/flow/vault log groups
      "kms:*",                  # Vault unseal/EFS CMK
      "elasticfilesystem:*",    # Vault raft storage
      "cloudwatch:*",
      "sns:*",
      "rekognition:*",
      "sqs:*",
      "application-autoscaling:*",
      "events:*",
      "servicediscovery:*",
      "cur:*",
      "ses:*",
      "ssm:*",
      "sts:GetCallerIdentity"
    ]
    resources = ["*"]
  }

  statement {
    sid = "Route53ZoneManagement"
    actions = [
      "route53:*",
      "route53domains:Get*",
      "route53domains:List*"
    ]
    resources = ["*"]
  }

  statement {
    sid = "IamForTerraform"
    actions = [
      "iam:*",
      "sts:DecodeAuthorizationMessage"
    ]
    resources = ["*"]
  }

  statement {
    sid       = "TerraformStateBucket"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.state_bucket_name}"]
  }

  statement {
    sid       = "TerraformStateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.state_bucket_name}/*"]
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
