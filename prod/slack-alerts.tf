# Send the existing PROD SNS alerts topic to Slack through Amazon Q Developer
# in chat applications (formerly AWS Chatbot). This topic receives both
# CloudWatch alarms from prod/alarms.tf and Prometheus/Alertmanager messages
# forwarded by the production monitoring stack. Email subscribers stay intact.
#
# The workspace must be authorized in this AWS account first. When IDs are blank
# the resources are absent and the topic remains email-only.

locals {
  slack_alerts_enabled = trimspace(var.slack_workspace_id) != "" && trimspace(var.slack_alerts_channel_id) != ""
}

resource "aws_iam_role" "chatbot_alerts" {
  count = local.slack_alerts_enabled ? 1 : 0

  name = "${local.name}-slack-alerts-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "chatbot.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = merge(local.tags, { Purpose = "slack-alert-notifications" })
}

# CloudWatch read access is used by Amazon Q Developer to enrich alarm
# notifications with metric context. It cannot modify infrastructure.
resource "aws_iam_role_policy_attachment" "chatbot_alerts" {
  count = local.slack_alerts_enabled ? 1 : 0

  role       = aws_iam_role.chatbot_alerts[0].name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"
}

resource "aws_chatbot_slack_channel_configuration" "alerts" {
  count = local.slack_alerts_enabled ? 1 : 0

  configuration_name = "${local.name}-alerts-slack"
  iam_role_arn       = aws_iam_role.chatbot_alerts[0].arn
  slack_team_id      = var.slack_workspace_id
  slack_channel_id   = var.slack_alerts_channel_id
  sns_topic_arns     = [aws_sns_topic.alerts.arn]
  logging_level      = "ERROR"

  # Never inherit the AWS Chatbot default AdministratorAccess guardrail.
  guardrail_policy_arns       = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
  user_authorization_required = false

  tags = merge(local.tags, { Purpose = "slack-alert-notifications" })

  depends_on = [aws_iam_role_policy_attachment.chatbot_alerts]
}
