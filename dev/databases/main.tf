# These databases already exist on agrovesto-dev. Import blocks adopt them
# without issuing CREATE DATABASE or changing their schema/data. Leave optional
# SQL settings unset initially: Terraform reads and records the current values.
#
# Two independent protections are intentional:
# - deletion_protection is enforced by the MSSQL provider.
# - prevent_destroy is enforced by Terraform Core.
#
# To deliberately retire a database, require an explicit reviewed change to
# remove both protections before any destructive operation.

resource "mssql_database" "nomaos" {
  name                = "nomaosdb"
  deletion_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "mssql_database" "agx" {
  name                = "agxdb"
  deletion_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

import {
  to = mssql_database.nomaos
  id = "nomaosdb"
}

import {
  to = mssql_database.agx
  id = "agxdb"
}
