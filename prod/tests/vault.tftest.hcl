# =============================================================================
# PROD — HashiCorp Vault (Fargate, raft on EFS, KMS auto-unseal)
# =============================================================================

mock_provider "aws" {}

override_data {
  target = data.aws_availability_zones.available
  values = {
    names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
  }
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
    arn        = "arn:aws:iam::123456789012:root"
  }
}

override_data {
  target = data.aws_region.current
  values = { name = "eu-west-1" }
}

override_data {
  target = data.aws_elb_service_account.main
  values = { id = "156460612806" }
}

variables {
  import_existing = false

  domain_name        = "nomaos.com"
  mssql_databases    = ["wallet", "onboarding", "input", "moneval", "serviceprovider"]
  log_retention_days = 30

  services = {
    wallet = {
      image         = "ealen/echo-server:latest"
      port          = 5001
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "wallet-api"
    }
    onboarding = {
      image         = "ealen/echo-server:latest"
      port          = 5002
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "onboarding-api"
    }
    input = {
      image         = "ealen/echo-server:latest"
      port          = 5003
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "input-api"
    }
    moneval = {
      image         = "ealen/echo-server:latest"
      port          = 5004
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "moneval-api"
    }
    serviceprovider = {
      image         = "ealen/echo-server:latest"
      port          = 5005
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "serviceprovider-api"
    }
    agx = {
      image         = "ealen/echo-server:latest"
      port          = 5006
      cpu           = 256
      memory        = 512
      desired_count = 1
      subdomain     = "agx-api"
    }
  }
}

# -----------------------------------------------------------------------------
# KMS (auto-unseal) + EFS (raft storage)
# -----------------------------------------------------------------------------

run "kms_and_efs" {
  command = plan

  assert {
    condition     = aws_kms_key.vault.enable_key_rotation == true
    error_message = "The Vault KMS key must rotate automatically."
  }

  assert {
    condition     = aws_kms_alias.vault[0].name == "alias/${var.project}-${var.environment}-vault"
    error_message = "KMS alias follows the naming convention."
  }

  assert {
    condition     = aws_efs_file_system.vault[0].encrypted == true
    error_message = "Vault raft storage must be encrypted."
  }

  assert {
    condition     = length(aws_efs_access_point.vault) == 1
    error_message = "Vault mounts EFS through an access point."
  }

  # Regression: this used to be count = length(aws_subnet.private), which is
  # unknown until apply ("Invalid count argument").
  assert {
    condition     = length(aws_efs_mount_target.vault) == 2
    error_message = "One mount target per private subnet; the count must be known at plan time."
  }
}

# -----------------------------------------------------------------------------
# Service + load balancing
# -----------------------------------------------------------------------------

run "service" {
  command = plan

  assert {
    condition     = aws_ecs_service.vault[0].launch_type == "FARGATE"
    error_message = "Vault runs on Fargate."
  }

  assert {
    condition     = aws_ecs_service.vault[0].desired_count == 1
    error_message = "A single raft node: never run two writers."
  }

  assert {
    condition     = one(aws_ecs_service.vault[0].deployment_circuit_breaker).rollback == true
    error_message = "A failed Vault deploy must roll back."
  }

  assert {
    condition     = one(aws_ecs_service.vault[0].deployment_controller).type == "ECS"
    error_message = "The Vault Fargate service uses the ECS deployment controller."
  }

  assert {
    condition     = [for lb in aws_ecs_service.vault[0].load_balancer : lb.container_port] == [8200]
    error_message = "The ALB targets Vault on 8200."
  }

  assert {
    condition     = aws_lb_target_group.vault[0].port == var.vault_port
    error_message = "Target group port follows var.vault_port."
  }

  assert {
    condition     = one(aws_lb_target_group.vault[0].health_check).matcher == "200-399"
    error_message = "Sealed/uninitialized Vault must still count as healthy (operator init happens later)."
  }

  assert {
    condition     = aws_lb_listener_rule.vault[0].priority == 10
    error_message = "Vault uses priority 10, clear of the service rules 1..N."
  }

  assert {
    condition = flatten([
      for c in aws_lb_listener_rule.vault[0].condition : [
        for h in c.host_header : h.values
      ]
    ]) == ["vault.nomaos.com"]
    error_message = "Vault is published at <vault_subdomain>.<domain>."
  }

  assert {
    condition     = aws_cloudwatch_log_group.vault[0].retention_in_days == 30
    error_message = "Vault log retention follows var.log_retention_days."
  }
}

# -----------------------------------------------------------------------------
# Everything disappears with enable_vault = false
# -----------------------------------------------------------------------------

run "vault_disabled" {
  command = plan

  variables {
    enable_vault = false
  }

  assert {
    condition     = length(aws_efs_mount_target.vault) == 0
    error_message = "enable_vault = false must remove the EFS mount targets."
  }

  assert {
    condition     = length(aws_ecs_service.vault) == 0
    error_message = "enable_vault = false must remove the Vault service."
  }

  assert {
    condition     = length(aws_lb_listener_rule.vault) == 0
    error_message = "enable_vault = false must remove the Vault listener rule."
  }

  assert {
    condition     = contains(keys(aws_route53_record.alias), "vault") == false
    error_message = "enable_vault = false must remove the vault DNS alias."
  }
}

# -----------------------------------------------------------------------------
# Vault also runs on Graviton, at the Fargate floor
# -----------------------------------------------------------------------------

run "vault_task_platform" {
  command = plan

  assert {
    condition     = [for p in aws_ecs_task_definition.vault[0].runtime_platform : p.cpu_architecture] == ["ARM64"]
    error_message = "The Vault task runs on Graviton too (hashicorp/vault ships a linux/arm64 image)."
  }

  assert {
    condition = (
      tonumber(aws_ecs_task_definition.vault[0].cpu) == 256 &&
      tonumber(aws_ecs_task_definition.vault[0].memory) == 512
    )
    error_message = "Vault runs at the Fargate floor (256 CPU / 512 MB); bump var.vault_cpu/memory if it OOMs."
  }
}


run "vault_paths_match_application_contracts" {
  command = plan

  assert {
    condition = (
      local.vault_service_paths["onboarding"] == "kv/onboarding/prod/appsettings" &&
      local.vault_service_paths["input"] == "kv/input-financing/prod/appsetting" &&
      local.vault_service_paths["wallet"] == "kv/wallet/prod/appsettings" &&
      local.vault_service_paths["agx"] == "kv/agx/prod/appsettings" &&
      local.vault_service_paths["moneval"] == "kv/moneval/prod/appsettings" &&
      local.vault_service_paths["serviceprovider"] == "kv/serviceprovider/prod/appsettings"
    )
    error_message = "Prod Vault paths must match each API's existing configuration contract."
  }

  assert {
    condition = (
      strcontains(file("${path.module}/configure-vault-services.sh"), "M&E's runtime decoder requires Base64-encoded UTF-8 AppRole credentials") &&
      strcontains(file("${path.module}/ecs.tf"), "Vault__Path") &&
      strcontains(file("${path.module}/ecs.tf"), "Vault__RoleId")
    )
    error_message = "Prod must inject normalized .NET Vault settings and Moneval's Base64 AppRole credentials."
  }
}


run "vault_ec2_host_is_prepared_without_switching_the_active_writer" {
  command = plan

  variables {
    vault_ec2_host_enabled = true
    vault_ami_id           = "ami-0123456789abcdef0"
  }

  assert {
    condition     = length(aws_instance.vault_host) == 1
    error_message = "The prep step creates one private EC2 Vault host."
  }

  assert {
    condition     = length(aws_ecs_service.vault) == 1
    error_message = "Fargate Vault remains active during EC2 preparation."
  }

  assert {
    condition     = aws_instance.vault_host[0].associate_public_ip_address == false
    error_message = "The EC2 Vault host must not receive a public IP."
  }

  assert {
    condition     = aws_instance.vault_host[0].ebs_optimized == true
    error_message = "The EC2 Vault host must use EBS optimization."
  }

  assert {
    condition     = aws_instance.vault_host[0].monitoring == true
    error_message = "Detailed EC2 monitoring must be enabled for the Vault host."
  }

  assert {
    condition     = aws_lb_target_group.vault_ec2[0].target_type == "instance"
    error_message = "The EC2 Vault target group must register instances."
  }

  assert {
    condition = (
      var.vault_compute == "fargate" && local.vault_fargate_enabled && local.vault_ec2_enabled &&
      strcontains(file("${path.module}/vault.tf"), "target_group_arn = var.vault_compute == \"ec2\" ? aws_lb_target_group.vault_ec2[0].arn : aws_lb_target_group.vault[0].arn")
    )
    error_message = "The preparation mode retains Fargate as the ALB target while the EC2 host is staged."
  }
}

run "vault_ec2_cutover_uses_the_private_instance_target" {
  command = plan

  variables {
    vault_compute          = "ec2"
    vault_ec2_host_enabled = true
    vault_ami_id           = "ami-0123456789abcdef0"
  }

  assert {
    condition     = length(aws_instance.vault_host) == 1
    error_message = "EC2 mode retains the private Vault host."
  }

  assert {
    condition     = length(aws_ecs_service.vault) == 0
    error_message = "The Fargate Vault writer must be removed in EC2 mode."
  }

  assert {
    condition = (
      var.vault_compute == "ec2" &&
      local.vault_ec2_enabled &&
      !local.vault_fargate_enabled &&
      strcontains(file("${path.module}/vault.tf"), "target_group_arn = var.vault_compute == \"ec2\" ? aws_lb_target_group.vault_ec2[0].arn : aws_lb_target_group.vault[0].arn")
    )
    error_message = "Selecting EC2 removes the Fargate writer and points the shared ALB listener rule to the EC2 instance target group."
  }

  assert {
    condition     = length(aws_iam_instance_profile.vault_ec2) == 1
    error_message = "The EC2 Vault host requires its own instance profile."
  }

  assert {
    condition     = length(aws_security_group_rule.alb_to_vault_ec2) == 1
    error_message = "The shared ALB must have egress to the EC2 Vault security group."
  }
}
