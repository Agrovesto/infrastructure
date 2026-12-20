output "database_inventory" {
  description = "SQL database metadata read from SQL Server and recorded in this Terraform state. Database contents and application schemas are not stored here."
  value = {
    nomaos = {
      name                = mssql_database.nomaos.name
      database_id         = mssql_database.nomaos.id
      collation           = mssql_database.nomaos.collation
      compatibility_level = mssql_database.nomaos.compatibility_level
      recovery_model      = mssql_database.nomaos.recovery_model
      owner_name          = mssql_database.nomaos.owner_name
    }
    agx = {
      name                = mssql_database.agx.name
      database_id         = mssql_database.agx.id
      collation           = mssql_database.agx.collation
      compatibility_level = mssql_database.agx.compatibility_level
      recovery_model      = mssql_database.agx.recovery_model
      owner_name          = mssql_database.agx.owner_name
    }
  }
}
