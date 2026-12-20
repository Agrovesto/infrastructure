# A single private Graviton host provides ECS EC2 capacity for every monitoring
# service and every scheduled collector/report task. Stateful data remains on
# the existing encrypted EFS file system and access points.
resource "aws_instance" "monitoring" {
  ami                         = data.aws_ssm_parameter.ecs_optimized_arm64_ami.value
  instance_type               = var.monitoring_instance_type
  subnet_id                   = local.monitor_subnet_id
  vpc_security_group_ids      = [aws_security_group.internal.id, aws_security_group.grafana.id]
  iam_instance_profile        = aws_iam_instance_profile.monitoring.name
  associate_public_ip_address = false
  ebs_optimized               = true
  monitoring                  = true
  user_data_replace_on_change = false

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = var.monitoring_root_volume_size_gb
    delete_on_termination = true
  }

  user_data = <<-EOT
    #!/bin/bash
    set -Eeuo pipefail
    cat > /etc/ecs/ecs.config <<'ECS_CONFIG'
    ECS_CLUSTER=${local.name}
    ECS_ENABLE_TASK_IAM_ROLE=true
    ECS_ENABLE_TASK_IAM_ROLE_NETWORK_HOST=true
    ECS_RESERVED_MEMORY=1024
    ECS_CONFIG
    systemctl restart ecs
  EOT

  depends_on = [
    aws_ecs_cluster.monitoring,
    aws_iam_role_policy_attachment.monitoring_instance_ecs,
    aws_iam_role_policy_attachment.monitoring_instance_ssm
  ]

  tags = merge(local.tags, {
    Name    = "${local.name}-ec2"
    Service = "monitoring"
    Purpose = "ecs-container-host"
  })
}
