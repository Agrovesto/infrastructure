# =============================================================================
# Data sources
# =============================================================================

data "aws_availability_zones" "available" {
  state = "available"

  # Allowlist the zones so the set (and subnet placement by index) never
  # shifts when AWS adds an AZ to the region (CKV_AWS_394).
  filter {
    name   = "zone-name"
    values = ["${var.aws_region}a", "${var.aws_region}b", "${var.aws_region}c"]
  }
}
data "aws_caller_identity" "current" {}

data "aws_region" "current" {}
 
data "aws_ami" "amazon_linux_2023" {
  count       = local.vault_ec2_enabled && var.vault_ami_id == "" ? 1 : 0
  most_recent = true
  owners      = ["137112412989"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-x86_64"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Regional ELB account, used for the ALB access-log bucket policy.
data "aws_elb_service_account" "main" {}

# --- IAM: ECS task execution (pulls from ECR, writes logs, reads secrets) ----

data "aws_iam_policy_document" "ecs_execution_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "ecs_execution_secrets" {
  #checkov:skip=CKV_AWS_356: access is scoped to this stack's RDS master secret and its per-service Vault AppRole bundles
  statement {
    sid     = "ReadTaskStartupSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    # The RDS-managed secret is known only after the instance exists; the
    # placeholder keeps the policy valid in a plan (and in mock tests).
    resources = concat(
      [local.mssql_master_secret_arn != "" ? local.mssql_master_secret_arn : "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:rds!db-*"],
      var.vault_secrets_enabled && var.vault_auth_method == "approle" ? [for secret in aws_secretsmanager_secret.vault_service_credentials : secret.arn] : []
    )
  }

  # Both the RDS-managed and AppRole bundle secrets use the AWS-managed
  # Secrets Manager key; decryption is limited to the Secrets Manager service.
  statement {
    sid       = "DecryptTaskStartupSecrets"
    actions   = ["kms:Decrypt"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

# --- IAM: RDS enhanced monitoring ---------------------------------------------

data "aws_iam_policy_document" "rds_monitoring_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

# --- IAM: VPC flow logs --------------------------------------------------------

data "aws_iam_policy_document" "flow_logs_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "flow_logs" {
  #checkov:skip=CKV_AWS_355: delivery is scoped to this stack's own flow-log group
  statement {
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams"
    ]
    resources = [
      aws_cloudwatch_log_group.flow_logs.arn,
      "${aws_cloudwatch_log_group.flow_logs.arn}:*"
    ]
  }
}

# --- S3: ALB access logs bucket policy ----------------------------------------

data "aws_iam_policy_document" "alb_logs" {
  #checkov:skip=CKV_AWS_356: s3:PutObject is scoped to the AWSLogs/<account> prefix of the log bucket; the region-wide SourceArn just anticipates future ALBs
  # Modern pattern: the ELB log delivery service principal.
  statement {
    sid     = "AllowELBLogDelivery"
    actions = ["s3:PutObject"]

    principals {
      type        = "Service"
      identifiers = ["logdelivery.elb.amazonaws.com"]
    }

    resources = ["${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:elasticloadbalancing:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:loadbalancer/app/*"]
    }
  }

  # Legacy pattern: the regional ELB service account (still required in
  # several regions, harmless elsewhere).
  statement {
    sid     = "AllowELBServiceAccount"
    actions = ["s3:PutObject"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_elb_service_account.main.id}:root"]
    }

    resources = ["${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
  }
}

# --- IAM: EventBridge -> ECS RunTask (database size check) ----------------------

data "aws_iam_policy_document" "events_assume" {
  count = var.db_size_alarm_enabled ? 1 : 0

  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "events_run_task" {
  count = var.db_size_alarm_enabled ? 1 : 0

  # Scoped to this one task-definition family, and only the two roles that task
  # actually needs, so EventBridge cannot start arbitrary workloads.
  statement {
    sid       = "RunDatabaseSizeCheck"
    actions   = ["ecs:RunTask"]
    resources = ["arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.db_size_check_family}:*"]
  }

  statement {
    sid       = "PassTaskRoles"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.ecs_execution.arn, aws_iam_role.ecs_task.arn]
  }
}
