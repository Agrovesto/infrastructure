# =============================================================================
# IAM — ECS task execution role + RDS enhanced monitoring role
# =============================================================================

# Execution role: used by the ECS agent/Fargate to pull from ECR, push logs to
# CloudWatch and inject the SQL Server credentials from Secrets Manager.
resource "aws_iam_role" "ecs_execution" {
  name               = "${local.name}-ecs-execution-role"
  assume_role_policy = can(jsondecode(data.aws_iam_policy_document.ecs_execution_assume.json)) ? data.aws_iam_policy_document.ecs_execution_assume.json : "{\"Version\":\"2012-10-17\",\"Statement\":[]}"

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "ecs_execution_secrets" {
  name   = "${local.name}-ecs-execution-secrets"
  role   = aws_iam_role.ecs_execution.id
  policy = can(jsondecode(data.aws_iam_policy_document.ecs_execution_secrets.json)) ? data.aws_iam_policy_document.ecs_execution_secrets.json : "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
}

# Injecting the same master secret into every service would defeat secret
# isolation; instead grant each task role read access so a later per-service
# secret can be swapped in without an IAM change.
# Retained for the scheduled DB-init/size-check tasks. Application tasks use
# one IAM role per API below so Vault can bind AWS IAM identities individually.
resource "aws_iam_role" "ecs_task" {
  name               = "${local.name}-ecs-task-role"
  assume_role_policy = can(jsondecode(data.aws_iam_policy_document.ecs_execution_assume.json)) ? data.aws_iam_policy_document.ecs_execution_assume.json : "{\"Version\":\"2012-10-17\",\"Statement\":[]}"

  tags = merge(local.tags, { Purpose = "legacy-db-jobs" })
}

resource "aws_iam_role" "ecs_task_by_service" {
  for_each = var.services

  name               = "${local.name}-${each.key}-ecs-task-role"
  assume_role_policy = can(jsondecode(data.aws_iam_policy_document.ecs_execution_assume.json)) ? data.aws_iam_policy_document.ecs_execution_assume.json : "{\"Version\":\"2012-10-17\",\"Statement\":[]}"

  tags = merge(local.tags, { Service = each.key, Purpose = "api-task" })
}

resource "aws_iam_role" "vault_ec2" {
  count = local.vault_ec2_enabled ? 1 : 0
  name  = "${local.name}-vault-ec2-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = merge(local.tags, { Service = "vault", Purpose = "secrets-store" })
}

resource "aws_iam_role_policy" "vault_ec2" {
  count = local.vault_ec2_enabled ? 1 : 0
  name  = "${local.name}-vault-ec2-policy"
  role  = aws_iam_role.vault_ec2[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "VaultKmsAutoUnseal"
        Effect   = "Allow"
        Action   = ["kms:Encrypt", "kms:Decrypt", "kms:DescribeKey"]
        Resource = aws_kms_key.vault.arn
      },
      {
        Sid      = "VaultEfsAccessPoint"
        Effect   = "Allow"
        Action   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
        Resource = aws_efs_file_system.vault[0].arn
        Condition = {
          StringEquals = {
            "elasticfilesystem:AccessPointArn" = aws_efs_access_point.vault[0].arn
          }
        }
      },
      {
        Sid      = "ResolveApiTaskRoleIdentities"
        Effect   = "Allow"
        Action   = ["iam:GetRole"]
        Resource = [for role in values(aws_iam_role.ecs_task_by_service) : role.arn]
      },
      {
        Sid      = "ValidateAwsIamCaller"
        Effect   = "Allow"
        Action   = "sts:GetCallerIdentity"
        Resource = "*"
      },
      {
        Sid      = "VaultContainerLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
        Resource = "${aws_cloudwatch_log_group.vault[0].arn}:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "vault_ec2_ssm" {
  count      = local.vault_ec2_enabled ? 1 : 0
  role       = aws_iam_role.vault_ec2[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "vault_ec2" {
  count = local.vault_ec2_enabled ? 1 : 0
  name  = "${local.name}-vault-ec2-profile"
  role  = aws_iam_role.vault_ec2[0].name
  tags  = merge(local.tags, { Service = "vault" })
}

# Enhanced monitoring for the RDS instance.
# Reuses var.mssql_monitoring_role_arn when set (adopted instance already has
# rds-monitoring-role) so no duplicate role is created.
locals {
  rds_monitoring_role_arn = var.mssql_monitoring_role_arn != "" ? var.mssql_monitoring_role_arn : aws_iam_role.rds_monitoring[0].arn
}

resource "aws_iam_role" "rds_monitoring" {
  count = var.mssql_monitoring_role_arn == "" ? 1 : 0

  name               = "${local.name}-rds-monitoring-role"
  assume_role_policy = can(jsondecode(data.aws_iam_policy_document.rds_monitoring_assume.json)) ? data.aws_iam_policy_document.rds_monitoring_assume.json : "{\"Version\":\"2012-10-17\",\"Statement\":[]}"

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  count = var.mssql_monitoring_role_arn == "" ? 1 : 0

  role       = aws_iam_role.rds_monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}
