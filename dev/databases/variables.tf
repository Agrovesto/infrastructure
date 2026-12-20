variable "mssql_sa_password" {
  description = "Existing DEV SQL Server SA password, supplied from GitHub Actions secrets."
  type        = string
  sensitive   = true
}
