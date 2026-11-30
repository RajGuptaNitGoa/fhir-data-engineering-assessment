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
GO

IF NOT EXISTS (SELECT 1 FROM sys.database_scoped_credentials WHERE name = N'FhirBlobManagedIdentity')
    CREATE DATABASE SCOPED CREDENTIAL FhirBlobManagedIdentity
        WITH IDENTITY = 'Managed Identity';
GO

IF NOT EXISTS (SELECT 1 FROM sys.external_data_sources WHERE name = N'FhirLanding')
    CREATE EXTERNAL DATA SOURCE FhirLanding
    WITH (
        TYPE = BLOB_STORAGE,
        LOCATION = 'https://<assessmentstorage>.blob.core.windows.net/raw',
        CREDENTIAL = FhirBlobManagedIdentity
    );
GO

CREATE TABLE stg.FhirBundle
(
    bundle_id             bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FhirBundle PRIMARY KEY,
    batch_id              varchar(100) NOT NULL,
    resource_name         varchar(30) NOT NULL,
    extraction_timestamp  datetime2(3) NOT NULL,
    api_url_or_params     nvarchar(2048) NOT NULL,
    source_file           nvarchar(1024) NOT NULL,
    raw_payload           nvarchar(max) NOT NULL,
    loaded_at             datetime2(3) NOT NULL CONSTRAINT DF_FhirBundle_loaded_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_FhirBundle_resource_name CHECK (resource_name IN ('Patient','Encounter','Observation','Condition')),
    CONSTRAINT CK_FhirBundle_json CHECK (ISJSON(raw_payload) = 1)
);
GO

CREATE INDEX IX_FhirBundle_batch_resource
    ON stg.FhirBundle(batch_id, resource_name, bundle_id);
GO

CREATE TABLE stg.FhirResource
(
    staging_id            bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FhirResource PRIMARY KEY,
    bundle_id             bigint NOT NULL,
    batch_id              varchar(100) NOT NULL,
    resource_name         varchar(30) NOT NULL,
    resource_type         varchar(30) NOT NULL,
    resource_id           varchar(64) NOT NULL,
    last_updated          datetime2(3) NULL,
    extraction_timestamp  datetime2(3) NOT NULL,
    api_url_or_params     nvarchar(2048) NOT NULL,
    source_file           nvarchar(1024) NOT NULL,
    resource_json         nvarchar(max) NOT NULL,
    staged_at             datetime2(3) NOT NULL CONSTRAINT DF_FhirResource_staged_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT FK_FhirResource_FhirBundle FOREIGN KEY (bundle_id) REFERENCES stg.FhirBundle(bundle_id),
    CONSTRAINT CK_FhirResource_json CHECK (ISJSON(resource_json) = 1)
);
GO

CREATE INDEX IX_FhirResource_batch_type_id
    ON stg.FhirResource(batch_id, resource_type, resource_id)
    INCLUDE (last_updated, extraction_timestamp);
GO

CREATE TABLE clean.PatientHistory
(
    patient_sk       bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_PatientHistory PRIMARY KEY,
    patient_id       varchar(64) NOT NULL,
    family_name      nvarchar(200) NULL,
    given_name       nvarchar(200) NULL,
    gender           varchar(30) NULL,
    birth_date       date NULL,
    deceased         bit NULL,
    row_hash         binary(32) NOT NULL,
    source_updated_at datetime2(3) NULL,
    valid_from       datetime2(3) NOT NULL,
    valid_to         datetime2(3) NULL,
    is_current       bit NOT NULL,
    source_batch_id  varchar(100) NOT NULL,
    loaded_at        datetime2(3) NOT NULL CONSTRAINT DF_PatientHistory_loaded_at DEFAULT SYSUTCDATETIME()
);
GO

CREATE UNIQUE INDEX UX_PatientHistory_current
    ON clean.PatientHistory(patient_id)
    WHERE is_current = 1;
GO

CREATE INDEX IX_PatientHistory_patient_validity
    ON clean.PatientHistory(patient_id, valid_from DESC, valid_to);
GO

CREATE TABLE clean.Encounter
(
    encounter_id       varchar(64) NOT NULL CONSTRAINT PK_Encounter PRIMARY KEY,
    patient_reference  nvarchar(200) NULL,
    status             varchar(30) NULL,
    class_code         varchar(50) NULL,
    encounter_type     nvarchar(300) NULL,
    period_start       datetime2(3) NULL,
    period_end         datetime2(3) NULL,
    source_updated_at  datetime2(3) NULL,
    source_batch_id    varchar(100) NOT NULL,
    source_file        nvarchar(1024) NOT NULL,
    loaded_at          datetime2(3) NOT NULL CONSTRAINT DF_Encounter_loaded_at DEFAULT SYSUTCDATETIME()
);
GO

CREATE TABLE clean.Observation
(
    observation_id     varchar(64) NOT NULL CONSTRAINT PK_Observation PRIMARY KEY,
    patient_reference  nvarchar(200) NULL,
    status             varchar(30) NULL,
    code               varchar(100) NULL,
    display            nvarchar(500) NULL,
    effective_at       datetime2(3) NULL,
    value_quantity     decimal(28,8) NULL,
    value_unit         nvarchar(100) NULL,
    value_string       nvarchar(1000) NULL,
    source_updated_at  datetime2(3) NULL,
    source_batch_id    varchar(100) NOT NULL,
    source_file        nvarchar(1024) NOT NULL,
    loaded_at          datetime2(3) NOT NULL CONSTRAINT DF_Observation_loaded_at DEFAULT SYSUTCDATETIME()
);
GO

CREATE INDEX IX_Observation_patient_effective
    ON clean.Observation(patient_reference, effective_at);
GO

CREATE TABLE clean.Condition
(
    condition_id       varchar(64) NOT NULL CONSTRAINT PK_Condition PRIMARY KEY,
    patient_reference  nvarchar(200) NULL,
    clinical_status    varchar(50) NULL,
    code               varchar(100) NULL,
    display            nvarchar(500) NULL,
    onset_at           datetime2(3) NULL,
    recorded_at        datetime2(3) NULL,
    source_updated_at  datetime2(3) NULL,
    source_batch_id    varchar(100) NOT NULL,
    source_file        nvarchar(1024) NOT NULL,
    loaded_at          datetime2(3) NOT NULL CONSTRAINT DF_Condition_loaded_at DEFAULT SYSUTCDATETIME()
);
GO

