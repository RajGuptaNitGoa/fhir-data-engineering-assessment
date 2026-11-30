IF NOT EXISTS (SELECT 1 FROM sys.database_scoped_credentials WHERE name = N'FhirBlobManagedIdentity')
    CREATE DATABASE SCOPED CREDENTIAL FhirBlobManagedIdentity
        WITH IDENTITY = 'Managed Identity';
