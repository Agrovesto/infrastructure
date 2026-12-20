# Policies are written with jsonencode rather than aws_iam_policy_document so
# the config renders valid JSON under the mock provider used by the test suite.

locals {
  ecs_tasks_assume = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })

  events_assume = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = ["events.amazonaws.com", "scheduler.amazonaws.com"] }
    }]
  })

  params_arn = "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.param}"
}

resource "aws_iam_role" "execution" {
  name               = "${local.name}-execution-role"
  assume_role_policy = local.ecs_tasks_assume

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# The execution role also pulls the SSM SecureStrings ECS injects as container
# secrets (the Grafana admin password and optional GitHub OAuth credentials).
resource "aws_iam_role_policy" "execution_ssm" {
  name = "${local.name}-execution-ssm"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadConfigParameters"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
        Resource = ["${local.params_arn}", "${local.params_arn}/*"]
      },
      {
        Sid      = "DecryptConfigParameters"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.monitoring.arn]
      }
    ]
  })
}

resource "aws_iam_role" "task" {
  name               = "${local.name}-task-role"
  assume_role_policy = local.ecs_tasks_assume

  tags = local.tags
}

resource "aws_iam_role_policy" "task" {
  name = "${local.name}-task-policy"
  role = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid      = "ListConfigBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [aws_s3_bucket.config.arn]
      },
      {
        Sid      = "ReadConfigObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${aws_s3_bucket.config.arn}/config/*"]
      },
      {
        Sid      = "ReadAlertCredentials"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = ["${local.params_arn}/alertmanager/*"]
      },
      {
        Sid      = "DecryptConfigParameters"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.monitoring.arn]
      },
      {
        Sid      = "MountMonitoringVolumes"
        Effect   = "Allow"
        Action   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
        Resource = [aws_efs_file_system.monitoring.arn]
      },
      {
        Sid      = "UseMonitoringKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:DescribeKey", "kms:GenerateDataKey"]
        Resource = [aws_kms_key.monitoring.arn]
      },
      {
        # ECS Exec (enable_execute_command) opens a shell through SSM.
        Sid    = "EcsExec"
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = ["*"]
      }
      ],
      local.report_enabled ? [
        {
          Sid      = "SendMonthlyReport"
          Effect   = "Allow"
          Action   = ["ses:SendEmail", "ses:SendRawEmail"]
          Resource = [aws_ses_domain_identity.monthly_report[0].arn]
        }
      ] : [],
      var.enable_cost_monitoring ? [
        {
          Sid      = "ReadCostAndUsageReport"
          Effect   = "Allow"
          Action   = ["s3:GetObject", "s3:ListBucket"]
          Resource = ["arn:aws:s3:::${local.cur_bucket}", "arn:aws:s3:::${local.cur_bucket}/*"]
        }
      ] : [],
      var.enable_ecs_monitoring ? [
        {
          Sid      = "ListEcsResources"
          Effect   = "Allow"
          Action   = ["ecs:ListClusters", "ecs:ListServices", "ecs:ListTasks"]
          Resource = ["*"]
        },
        {
          Sid    = "DescribeEcsResources"
          Effect = "Allow"
          Action = ["ecs:DescribeClusters", "ecs:DescribeServices", "ecs:DescribeTasks"]
          Resource = [
            "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:cluster/${local.ecs_cluster}",
            "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:service/${local.ecs_cluster}/*",
            "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task/${local.ecs_cluster}/*"
          ]
        }
      ] : [],
      local.cloudwatch_metrics_enabled ? [
        {
          # The two read actions the free basic metrics need. Dimension sets are
          # discovered with ListMetrics, so the collector never needs a describe
          # permission for ECS, ELB, RDS, EC2 or EFS.
          Sid      = "ReadBasicCloudWatchMetrics"
          Effect   = "Allow"
          Action   = ["cloudwatch:ListMetrics", "cloudwatch:GetMetricData"]
          Resource = ["*"]
        }
      ] : [],
      local.alb_log_shipping_enabled ? [
        {
          Sid      = "ListAlbAccessLogs"
          Effect   = "Allow"
          Action   = ["s3:ListBucket"]
          Resource = ["arn:aws:s3:::${local.alb_logs_bucket}"]
        },
        {
          Sid      = "ReadAlbAccessLogs"
          Effect   = "Allow"
          Action   = ["s3:GetObject"]
          Resource = ["arn:aws:s3:::${local.alb_logs_bucket}/${var.alb_access_logs_prefix}*"]
        }
    ] : [])
  })
}

# The SQL Server metrics task reads the database master secret. This lives in
# its own inline policy because the kms:Decrypt statement carries a Condition,
# and a statement with an extra attribute would force Terraform to unify the
# task policy's whole statement list into a type it cannot build.
resource "aws_iam_role_policy" "task_database_secret" {
  count = local.mssql_enabled ? 1 : 0

  name = "${local.name}-task-database-secret-policy"
  role = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadDatabaseSecret"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [local.mssql_secret_id != "" && startswith(local.mssql_secret_id, "arn:") ? local.mssql_secret_id : "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:${local.mssql_secret_id != "" ? local.mssql_secret_id : "rds!db-"}*"]
      },
      {
        Sid      = "DecryptDatabaseSecret"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = ["*"]
        Condition = {
          StringEquals = { "kms:ViaService" = "secretsmanager.${var.aws_region}.amazonaws.com" }
        }
      }
    ]
  })
}

# ECS resolves the Grafana task's MSSQL credentials from the database master
# secret (`secrets.valueFrom` in grafana.tf), and secret resolution runs under
# the EXECUTION role — its own inline policy for the same Condition-unification
# reason as task_database_secret above.
resource "aws_iam_role_policy" "execution_database_secret" {
  count = local.mssql_grafana_enabled ? 1 : 0

  name = "${local.name}-execution-database-secret-policy"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadDatabaseSecret"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [local.mssql_secret_id]
      },
      {
        Sid      = "DecryptDatabaseSecret"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = ["*"]
        Condition = {
          StringEquals = { "kms:ViaService" = "secretsmanager.${var.aws_region}.amazonaws.com" }
        }
      }
    ]
  })
}

# The scheduled tasks (cost report, SQL Server metrics) are started by
# EventBridge, which needs both RunTask and permission to hand over task roles.
resource "aws_iam_role" "events" {
  count = var.enable_cost_monitoring || local.mssql_enabled || local.collector_enabled || local.report_enabled ? 1 : 0

  name               = "${local.name}-events-role"
  assume_role_policy = local.events_assume

  tags = local.tags
}

resource "aws_iam_role_policy" "events" {
  count = var.enable_cost_monitoring || local.mssql_enabled || local.collector_enabled || local.report_enabled ? 1 : 0

  name = "${local.name}-events-policy"
  role = aws_iam_role.events[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "RunScheduledTasks"
        Effect = "Allow"
        Action = ["ecs:RunTask"]
        Resource = concat(
          var.enable_cost_monitoring ? ["arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.name}-budget:*"] : [],
          local.mssql_enabled ? ["arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.name}-mssql-metrics:*"] : [],
          local.collector_enabled ? ["arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.name}-ecs-collector:*"] : [],
          local.report_enabled ? ["arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:task-definition/${local.name}-report:*"] : []
        )
      },
      {
        Sid      = "PassTaskRoles"
        Effect   = "Allow"
        Action   = ["iam:PassRole"]
        Resource = [aws_iam_role.execution.arn, aws_iam_role.task.arn]
        Condition = {
          StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" }
        }
      }
    ]
  })
}

# Alertmanager publishes to the prod alerts topic. The topic is encrypted with
# prod's SNS key; kms use is allowed only through SNS.
resource "aws_iam_role_policy" "task_alerts_sns" {
  count = local.alertmanager_sns_topic_arn != "" ? 1 : 0

  name = "${local.name}-task-alerts-sns-policy"
  role = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PublishAlerts"
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = [local.alertmanager_sns_topic_arn]
      },
      {
        Sid      = "EncryptForSns"
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey*", "kms:Decrypt"]
        Resource = ["*"]
        Condition = {
          StringEquals = { "kms:ViaService" = "sns.${var.aws_region}.amazonaws.com" }
        }
      }
    ]
  })
}

# EC2 container-instance role: ECS agent registration, image pulls and SSM access.
resource "aws_iam_role" "monitoring_instance" {
  name = "${local.name}-ec2-instance-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = merge(local.tags, { Purpose = "ecs-container-instance" })
}

resource "aws_iam_role_policy_attachment" "monitoring_instance_ecs" {
  role       = aws_iam_role.monitoring_instance.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEC2ContainerServiceforEC2Role"
}

resource "aws_iam_role_policy_attachment" "monitoring_instance_ssm" {
  role       = aws_iam_role.monitoring_instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${local.name}-ec2-instance-profile"
  role = aws_iam_role.monitoring_instance.name
  tags = local.tags
}
