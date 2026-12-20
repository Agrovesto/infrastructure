# Production Vault EC2 migration

## Target

All six production APIs remain on their existing ECS Fargate services. Vault is moved to one private EC2 instance in the existing VPC, using the existing encrypted EFS access point and KMS auto-unseal key. The existing ALB remains the only public entry point, and the existing single NAT gateway remains the outbound route for private workloads. No second ALB or NAT gateway is introduced.

Each production API uses an individual AppRole and a read-only policy scoped to that API's KV v2 path. RoleID/SecretID pairs are stored in separate Secrets Manager secrets and injected only into the matching ECS task.

## Safety model

The EFS Raft directory must have exactly one active Vault writer. Terraform can pre-provision the EC2 host and mount EFS while Fargate remains live, but cloud-init installs the Vault systemd unit without enabling or starting it. Never start the EC2 Vault service while the Fargate Vault task is still running.

## Stage 1 — prepare the EC2 host

1. Take and verify an EFS backup before the migration window.
2. Keep `vault_compute = "fargate"` and set `vault_ec2_host_enabled = true` in `prod/terraform.auto.tfvars`.
3. Run the production Terraform plan and inspect it. Apply only after review. This provisions a private EC2 host, instance profile, dedicated security group, EFS NFS access and an EC2 ALB target group. The Fargate Vault service and ALB route remain active.
4. Connect through Systems Manager Session Manager. Verify `/mnt/vault` is the EFS mount, `/etc/vault/vault.hcl` references the existing KMS key and Raft path, and the Vault systemd unit is inactive. Do not start it.
5. Confirm the host has no public IP and accepts port 8200 only from the ALB security group.

## Stage 2 — drain Fargate and start the EC2 writer

1. Enter a maintenance window. Use Terraform outputs `ecs_cluster_name` and `ecs_service_names.vault` to scale the Fargate Vault service to zero and wait until it has no running tasks.
2. Verify the old Vault task has stopped. Do not proceed while any Fargate Vault task is running.
3. Through Session Manager, run `sudo systemctl enable --now agrovesto-vault` on the prepared EC2 host.
4. Verify Vault starts, uses the EFS mount, and auto-unseals with the existing KMS key. Confirm the EC2 target group is healthy with `aws elbv2 describe-target-health` using `terraform output -raw vault_ec2_target_group_arn`.
5. Only after the EC2 Vault target is healthy, set `vault_compute = "ec2"` and apply the reviewed Terraform plan. Terraform removes the Fargate Vault task/service and switches the existing ALB listener rule to the EC2 instance target group. The six API ECS services are unchanged.

## Stage 3 — configure per-API AppRole authentication

1. From a secured operator workstation, set `VAULT_ADDR` to the existing production Vault URL and provide `VAULT_TOKEN` through a secure shell session.
2. Run `./prod/configure-vault-aws-iam.sh`. It enables/configures the AWS auth mount, creates separate read-only KV v2 policies, and binds each API task-role ARN to its corresponding Vault role.
3. Test authentication from each API task role (or a controlled task using that role). Confirm each API can read its own KV path and cannot read another API’s path.
4. Populate each of the six KV paths with application-approved configuration. Do not invent or copy credentials across services.
5. Set `vault_secrets_enabled = true` only after all six role and KV read tests pass. Apply and verify ECS deployments and API health checks.

## Rollback

1. Stop the EC2 Vault systemd service and verify its process has exited.
2. Set `vault_compute = "fargate"` and apply to recreate the Fargate service and point the ALB back to its Fargate target group.
3. Verify Fargate Vault unseals from the same EFS/KMS data and `vault.<domain>` is healthy.
4. Do not delete the EFS file system, access point, KMS key or backups during rollback.

## Safe defaults in this change

- `vault_compute = "fargate"` — the current production Vault remains active until the EC2 cutover.
- `vault_ec2_host_enabled = true` — the EC2 host is prepared while the Fargate writer remains active.
- `vault_auth_method = "approle"` — production uses per-API AppRole authentication.
- `vault_secrets_enabled = false` — APIs retain their existing Secrets Manager/RDS bootstrap configuration until their Vault KV payloads have been populated and verified.
- Per-API AppRole credential containers are created before activation, so operators can populate them before ECS task definitions consume them.