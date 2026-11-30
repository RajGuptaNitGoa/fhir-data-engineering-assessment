/*
  Azure SQL Database schema for the FHIR assessment.
  Before running: replace <storage-account> in the external data source URL.
  The database managed identity needs Storage Blob Data Reader on container raw.
*/

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'stg')
    EXEC(N'CREATE SCHEMA stg');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'clean')
    EXEC(N'CREATE SCHEMA clean');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = N'reporting')
    EXEC(N'CREATE SCHEMA reporting');
