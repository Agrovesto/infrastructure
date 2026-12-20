# Install the SQL backup script independently from the general host-config
# refresh. That refresh also reconciles Compose/Vault and must not be triggered
# merely to update a backup job on an existing server.
resource "aws_s3_object" "mssql_backup_script" {
  bucket       = aws_s3_bucket.host_config.bucket
  key          = "scripts/backup-mssql.sh"
  content      = local.mssql_backup_script
  content_type = "text/x-shellscript"
  etag         = md5(local.mssql_backup_script)
  tags         = local.tags

  depends_on = [aws_s3_bucket_versioning.host_config]
}

resource "aws_ssm_association" "mssql_backup_script_refresh" {
  name                             = "AWS-RunShellScript"
  association_name                 = "${local.name}-mssql-backup-script-refresh"
  wait_for_success_timeout_seconds = 900

  targets {
    key    = "InstanceIds"
    values = [aws_instance.app.id]
  }

  parameters = {
    # The hash makes a script-content change re-run this narrow installation
    # association. It downloads and syntax-checks one file; it never runs Compose,
    # restarts Vault, initializes SQL Server, or executes a database backup.
    commands = join("\n", [
      "# backup script SHA-256: ${sha256(local.mssql_backup_script)}",
      "bash <<'AGROVESTO_MSSQL_BACKUP_INSTALL'",
      "set -euo pipefail",
      "install -d -o root -g root -m 0750 /opt/agrovesto/scripts",
      "tmp=/opt/agrovesto/scripts/.backup-mssql.sh.new",
      "aws s3 cp s3://${aws_s3_bucket.host_config.bucket}/scripts/backup-mssql.sh $tmp --region ${var.aws_region} --only-show-errors",
      "chown root:root $tmp",
      "chmod 0750 $tmp",
      "bash -n $tmp",
      "mv -f $tmp /opt/agrovesto/scripts/backup-mssql.sh",
      # Instance starts 08:00 and stops 20:00 Africa/Lagos (07:00-19:00 UTC).
      # Back up at 18:00 Lagos / 17:00 UTC on weekdays, with two hours to finish.
      "printf '%s\\n' '0 17 * * 1-5 root /opt/agrovesto/scripts/backup-mssql.sh >> /var/log/mssql-backup.log 2>&1' >/etc/cron.d/mssql-backup",
      "chown root:root /etc/cron.d/mssql-backup",
      "chmod 0644 /etc/cron.d/mssql-backup",
      "AGROVESTO_MSSQL_BACKUP_INSTALL",
    ])
  }

  depends_on = [aws_s3_object.mssql_backup_script]
}
