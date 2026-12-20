# DEV SQL Server databases

This root manages the existing SQL Server databases on `agrovesto-dev`:

| Terraform address | Existing SQL Server database |
| --- | --- |
| `mssql_database.nomaos` | `nomaosdb` |
| `mssql_database.agx` | `agxdb` |

## State and ownership

The databases are tracked in the same DEV Terraform state bucket but in a dedicated state key:

`dev/sql-databases.tfstate`

This isolation is deliberate. The SQL provider must connect to the live SQL Server to refresh database metadata; the regular AWS infrastructure plan must continue to work when the scheduled EC2 host is stopped.

The provider reads the current database ID, collation, compatibility level, recovery model, owner, and supported database options. The current configuration does not set optional database settings, so the first import records their existing values without normalizing or changing them.

Both resources have provider-level `deletion_protection = true` and Terraform `prevent_destroy = true`. Do not remove either protection as part of an ordinary change.

Terraform state records database identity and configuration metadata. It does not contain table rows, application schema definitions, or migration history. EF migrations remain the application deployment responsibility.

## Import and plan/apply

Use the **Terraform DEV SQL databases** GitHub Actions workflow. It uses the existing DEV OIDC role and opens a temporary SSM port-forwarding session from the GitHub runner to the SQL Server's loopback-bound host port. SQL Server port 1433 is not exposed publicly.

The EC2 host must already be running and online in Systems Manager. The workflow does not start it, change its schedule, or open a security-group port.

1. Run the workflow with `apply = false` to review the import plan.
2. Run it again with `apply = true` to import the two existing databases into `dev/sql-databases.tfstate`.
3. Review the `database_inventory` output and confirm both names and their current metadata.

The workflow closes its SSM session after the Terraform operation. The SQL SA password is read from the DEV GitHub secret and is not written to source or Terraform state.

## Backups

The existing DEV backup script discovers all online, non-system, non-snapshot databases from `sys.databases`. It therefore includes both `nomaosdb` and `agxdb` without maintaining a second hard-coded list.

The backup runs at 18:00 Africa/Lagos, Monday to Friday, while the EC2 host is scheduled to remain on until 20:00. Backup files are uploaded to the Terraform-managed DEV MSSQL S3 bucket. The bucket is versioned, encrypted, private, and configured with 14-day current-version retention; noncurrent versions are expired after 7 days.

A successful import does not itself create a backup. Before relying on the new state, verify a completed backup exists in the bucket and perform a restore test on a non-production SQL Server.
