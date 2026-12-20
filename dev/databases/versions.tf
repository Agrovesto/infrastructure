terraform {
  required_version = ">= 1.11.0"

  required_providers {
    mssql = {
      source  = "muecahit94/mssql"
      version = "= 1.10.0"
    }
  }

  # Separate state keeps SQL Server availability independent from the AWS
  # infrastructure state and its normal plan/apply lifecycle.
  backend "s3" {
    bucket       = "nomaos-tfstate-353833416626-eu-west-1"
    key          = "dev/sql-databases.tfstate"
    region       = "eu-west-1"
    use_lockfile = true
  }
}

provider "mssql" {
  hostname = "127.0.0.1"
  port     = 14331

  sql_auth {
    username = "sa"
    password = var.mssql_sa_password
  }
}
