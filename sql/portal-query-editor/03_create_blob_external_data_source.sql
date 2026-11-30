IF NOT EXISTS (SELECT 1 FROM sys.external_data_sources WHERE name = N'FhirLanding')
    CREATE EXTERNAL DATA SOURCE FhirLanding
    WITH (
        TYPE = BLOB_STORAGE,
        LOCATION = 'https://YOUR_STORAGE_ACCOUNT_NAME.blob.core.windows.net/raw',
        CREDENTIAL = FhirBlobManagedIdentity
    );
