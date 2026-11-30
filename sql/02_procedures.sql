/*
  Blob payloads are read using the FhirLanding external data source configured
  in 01_schema.sql. Paths passed by ADF are relative to the raw container.
*/

CREATE OR ALTER PROCEDURE stg.usp_LoadLandingFile
    @batch_id             varchar(100),
    @resource_name        varchar(30),
    @extraction_timestamp datetime2(3),
    @api_url_or_params    nvarchar(2048),
    @source_file          nvarchar(1024)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @resource_name NOT IN ('Patient','Encounter','Observation','Condition')
        THROW 51000, 'Unsupported FHIR resource name.', 1;
    IF @source_file IS NULL OR @source_file = N''
        THROW 51001, 'A relative Blob path is required.', 1;
    IF LEFT(@source_file, LEN(@resource_name) + 1) <> @resource_name + N'/'
       OR @source_file LIKE N'%..%'
       OR @source_file LIKE N'%\%'
        THROW 51002, 'The Blob path is outside the expected resource folder.', 1;

    DECLARE @payload nvarchar(max);
    DECLARE @bulkSql nvarchar(max) =
        N'SELECT @out = CONVERT(nvarchar(max), BulkColumn) ' +
        N'FROM OPENROWSET(BULK ''' + REPLACE(@source_file, N'''', N'''''') +
        N''', DATA_SOURCE = ''FhirLanding'', SINGLE_CLOB, CODEPAGE = ''65001'') AS f;';

    EXEC sys.sp_executesql
        @bulkSql,
        N'@out nvarchar(max) OUTPUT',
        @out = @payload OUTPUT;

    IF @payload IS NULL OR ISJSON(@payload) <> 1
        THROW 51003, 'The landing file is empty or is not valid JSON.', 1;

    DECLARE @bundle_id bigint;
    DECLARE @resources TABLE
    (
        resource_json nvarchar(max) NOT NULL
    );

    IF LEFT(LTRIM(@payload), 1) = N'{'
    BEGIN
        IF JSON_VALUE(@payload, '$.resourceType') = N'Bundle'
        BEGIN
            INSERT @resources(resource_json)
            SELECT e.resource_json
            FROM OPENJSON(@payload, '$.entry')
            WITH (resource_json nvarchar(max) '$.resource' AS JSON) AS e
            WHERE e.resource_json IS NOT NULL;
        END
        ELSE IF JSON_VALUE(@payload, '$.resourceType') IS NOT NULL
        BEGIN
            INSERT @resources(resource_json) VALUES (@payload);
        END
        ELSE
        BEGIN
            INSERT @resources(resource_json)
            SELECT COALESCE(JSON_QUERY(j.value, '$.resource'), j.value)
            FROM OPENJSON(@payload) AS j
            WHERE JSON_VALUE(j.value, '$.resourceType') IS NOT NULL
               OR JSON_VALUE(j.value, '$.resource.resourceType') IS NOT NULL;
        END
    END
    ELSE
    BEGIN
        INSERT @resources(resource_json)
        SELECT e.resource_json
        FROM OPENJSON(@payload) AS page
        CROSS APPLY
        (
            SELECT page.value AS page_json
        ) AS p
        OUTER APPLY OPENJSON(p.page_json, '$.entry')
        WITH (resource_json nvarchar(max) '$.resource' AS JSON) AS e
        WHERE JSON_VALUE(p.page_json, '$.resourceType') = N'Bundle'
          AND e.resource_json IS NOT NULL;

        INSERT @resources(resource_json)
        SELECT COALESCE(JSON_QUERY(page.value, '$.resource'), page.value)
        FROM OPENJSON(@payload) AS page
        WHERE JSON_VALUE(page.value, '$.resourceType') IS NOT NULL
           OR JSON_VALUE(page.value, '$.resource.resourceType') IS NOT NULL;
    END;

    IF NOT EXISTS (SELECT 1 FROM @resources)
        THROW 51004, 'No FHIR resources were found in the landing JSON.', 1;

    BEGIN TRANSACTION;

    INSERT stg.FhirBundle
        (batch_id, resource_name, extraction_timestamp, api_url_or_params, source_file, raw_payload)
    VALUES
        (@batch_id, @resource_name, @extraction_timestamp, @api_url_or_params, @source_file, @payload);

    SET @bundle_id = SCOPE_IDENTITY();

    INSERT stg.FhirResource
        (bundle_id, batch_id, resource_name, resource_type, resource_id, last_updated,
         extraction_timestamp, api_url_or_params, source_file, resource_json)
    SELECT
        @bundle_id,
        @batch_id,
        @resource_name,
        JSON_VALUE(r.resource_json, '$.resourceType'),
        JSON_VALUE(r.resource_json, '$.id'),
        TRY_CONVERT(datetime2(3), JSON_VALUE(r.resource_json, '$.meta.lastUpdated')),
        @extraction_timestamp,
        @api_url_or_params,
        @source_file,
        r.resource_json
    FROM @resources AS r
    WHERE JSON_VALUE(r.resource_json, '$.resourceType') = @resource_name
      AND NULLIF(JSON_VALUE(r.resource_json, '$.id'), '') IS NOT NULL;

    IF @@ROWCOUNT = 0
        THROW 51005, 'The landing payload contained no resources of the expected type with an id.', 1;

    COMMIT TRANSACTION;
END;
GO

CREATE OR ALTER PROCEDURE stg.usp_ProcessRun
    @batch_id varchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM stg.FhirResource WHERE batch_id = @batch_id)
        THROW 51010, 'No staged FHIR resources exist for this batch.', 1;

    BEGIN TRANSACTION;

    ;WITH PatientParsed AS
    (
        SELECT
            r.resource_id AS patient_id,
            JSON_VALUE(r.resource_json, '$.name[0].family') AS family_name,
            JSON_VALUE(r.resource_json, '$.name[0].given[0]') AS given_name,
            JSON_VALUE(r.resource_json, '$.gender') AS gender,
            TRY_CONVERT(date, JSON_VALUE(r.resource_json, '$.birthDate')) AS birth_date,
            CASE
                WHEN JSON_VALUE(r.resource_json, '$.deceasedBoolean') = 'true' THEN CONVERT(bit, 1)
                WHEN JSON_VALUE(r.resource_json, '$.deceasedBoolean') = 'false' THEN CONVERT(bit, 0)
                ELSE NULL
            END AS deceased,
            r.last_updated AS source_updated_at,
            r.batch_id AS source_batch_id,
            ROW_NUMBER() OVER
            (
                PARTITION BY r.resource_id
                ORDER BY r.last_updated DESC, r.staging_id DESC
            ) AS rn
        FROM stg.FhirResource AS r
        WHERE r.batch_id = @batch_id
          AND r.resource_type = 'Patient'
    )
    SELECT
        patient_id, family_name, given_name, gender, birth_date, deceased,
        source_updated_at, source_batch_id,
        HASHBYTES('SHA2_256', CONVERT(varbinary(max), CONCAT_WS(N'|',
            COALESCE(family_name, N'<NULL>'),
            COALESCE(given_name, N'<NULL>'),
            COALESCE(gender, N'<NULL>'),
            COALESCE(CONVERT(nvarchar(10), birth_date, 23), N'<NULL>'),
            COALESCE(CONVERT(nvarchar(1), deceased), N'<NULL>')
        ))) AS row_hash
    INTO #PatientSource
    FROM PatientParsed
    WHERE rn = 1;

    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    UPDATE current_patient
       SET valid_to = @now,
           is_current = 0
    FROM clean.PatientHistory AS current_patient
    INNER JOIN #PatientSource AS src
        ON src.patient_id = current_patient.patient_id
    WHERE current_patient.is_current = 1
      AND current_patient.row_hash <> src.row_hash;

    INSERT clean.PatientHistory
        (patient_id, family_name, given_name, gender, birth_date, deceased, row_hash,
         source_updated_at, valid_from, valid_to, is_current, source_batch_id)
    SELECT src.patient_id, src.family_name, src.given_name, src.gender, src.birth_date,
           src.deceased, src.row_hash, src.source_updated_at, @now, NULL, 1, src.source_batch_id
    FROM #PatientSource AS src
    LEFT JOIN clean.PatientHistory AS current_patient
        ON current_patient.patient_id = src.patient_id
       AND current_patient.is_current = 1
    WHERE current_patient.patient_id IS NULL
       OR current_patient.row_hash <> src.row_hash;

    ;WITH EncounterParsed AS
    (
        SELECT
            r.resource_id AS encounter_id,
            JSON_VALUE(r.resource_json, '$.subject.reference') AS patient_reference,
            JSON_VALUE(r.resource_json, '$.status') AS status,
            JSON_VALUE(r.resource_json, '$.class.code') AS class_code,
            COALESCE(JSON_VALUE(r.resource_json, '$.type[0].text'),
                     JSON_VALUE(r.resource_json, '$.type[0].coding[0].display')) AS encounter_type,
            TRY_CONVERT(datetime2(3), JSON_VALUE(r.resource_json, '$.period.start')) AS period_start,
            TRY_CONVERT(datetime2(3), JSON_VALUE(r.resource_json, '$.period.end')) AS period_end,
            r.last_updated AS source_updated_at,
            r.batch_id AS source_batch_id,
            r.source_file,
            ROW_NUMBER() OVER (PARTITION BY r.resource_id ORDER BY r.last_updated DESC, r.staging_id DESC) AS rn
        FROM stg.FhirResource AS r
        WHERE r.batch_id = @batch_id AND r.resource_type = 'Encounter'
    )
    SELECT encounter_id, patient_reference, status, class_code, encounter_type,
           period_start, period_end, source_updated_at, source_batch_id, source_file
    INTO #EncounterSource
    FROM EncounterParsed WHERE rn = 1;

    UPDATE target
       SET patient_reference = src.patient_reference,
           status = src.status,
           class_code = src.class_code,
           encounter_type = src.encounter_type,
           period_start = src.period_start,
           period_end = src.period_end,
           source_updated_at = src.source_updated_at,
           source_batch_id = src.source_batch_id,
           source_file = src.source_file,
           loaded_at = @now
    FROM clean.Encounter AS target
    INNER JOIN #EncounterSource AS src ON src.encounter_id = target.encounter_id
    WHERE src.source_updated_at IS NULL OR target.source_updated_at IS NULL
       OR src.source_updated_at >= target.source_updated_at;

    INSERT clean.Encounter
        (encounter_id, patient_reference, status, class_code, encounter_type, period_start,
         period_end, source_updated_at, source_batch_id, source_file)
    SELECT src.encounter_id, src.patient_reference, src.status, src.class_code, src.encounter_type,
           src.period_start, src.period_end, src.source_updated_at, src.source_batch_id, src.source_file
    FROM #EncounterSource AS src
    WHERE NOT EXISTS (SELECT 1 FROM clean.Encounter AS t WHERE t.encounter_id = src.encounter_id);

    ;WITH ObservationParsed AS
    (
        SELECT
            r.resource_id AS observation_id,
            JSON_VALUE(r.resource_json, '$.subject.reference') AS patient_reference,
            JSON_VALUE(r.resource_json, '$.status') AS status,
            JSON_VALUE(r.resource_json, '$.code.coding[0].code') AS code,
            COALESCE(JSON_VALUE(r.resource_json, '$.code.coding[0].display'),
                     JSON_VALUE(r.resource_json, '$.code.text')) AS display,
            TRY_CONVERT(datetime2(3), COALESCE(
                JSON_VALUE(r.resource_json, '$.effectiveDateTime'),
                JSON_VALUE(r.resource_json, '$.effectivePeriod.start'))) AS effective_at,
            TRY_CONVERT(decimal(28,8), JSON_VALUE(r.resource_json, '$.valueQuantity.value')) AS value_quantity,
            JSON_VALUE(r.resource_json, '$.valueQuantity.unit') AS value_unit,
            JSON_VALUE(r.resource_json, '$.valueString') AS value_string,
            r.last_updated AS source_updated_at,
            r.batch_id AS source_batch_id,
            r.source_file,
            ROW_NUMBER() OVER (PARTITION BY r.resource_id ORDER BY r.last_updated DESC, r.staging_id DESC) AS rn
        FROM stg.FhirResource AS r
        WHERE r.batch_id = @batch_id AND r.resource_type = 'Observation'
    )
    SELECT observation_id, patient_reference, status, code, display, effective_at,
           value_quantity, value_unit, value_string, source_updated_at, source_batch_id, source_file
    INTO #ObservationSource
    FROM ObservationParsed WHERE rn = 1;

    UPDATE target
       SET patient_reference = src.patient_reference,
           status = src.status,
           code = src.code,
           display = src.display,
           effective_at = src.effective_at,
           value_quantity = src.value_quantity,
           value_unit = src.value_unit,
           value_string = src.value_string,
           source_updated_at = src.source_updated_at,
           source_batch_id = src.source_batch_id,
           source_file = src.source_file,
           loaded_at = @now
    FROM clean.Observation AS target
    INNER JOIN #ObservationSource AS src ON src.observation_id = target.observation_id
    WHERE src.source_updated_at IS NULL OR target.source_updated_at IS NULL
       OR src.source_updated_at >= target.source_updated_at;

    INSERT clean.Observation
        (observation_id, patient_reference, status, code, display, effective_at, value_quantity,
         value_unit, value_string, source_updated_at, source_batch_id, source_file)
    SELECT src.observation_id, src.patient_reference, src.status, src.code, src.display,
           src.effective_at, src.value_quantity, src.value_unit, src.value_string,
           src.source_updated_at, src.source_batch_id, src.source_file
    FROM #ObservationSource AS src
    WHERE NOT EXISTS (SELECT 1 FROM clean.Observation AS t WHERE t.observation_id = src.observation_id);

    ;WITH ConditionParsed AS
    (
        SELECT
            r.resource_id AS condition_id,
            JSON_VALUE(r.resource_json, '$.subject.reference') AS patient_reference,
            JSON_VALUE(r.resource_json, '$.clinicalStatus.coding[0].code') AS clinical_status,
            JSON_VALUE(r.resource_json, '$.code.coding[0].code') AS code,
            COALESCE(JSON_VALUE(r.resource_json, '$.code.coding[0].display'),
                     JSON_VALUE(r.resource_json, '$.code.text')) AS display,
            TRY_CONVERT(datetime2(3), COALESCE(
                JSON_VALUE(r.resource_json, '$.onsetDateTime'),
                JSON_VALUE(r.resource_json, '$.onsetPeriod.start'))) AS onset_at,
            TRY_CONVERT(datetime2(3), JSON_VALUE(r.resource_json, '$.recordedDate')) AS recorded_at,
            r.last_updated AS source_updated_at,
            r.batch_id AS source_batch_id,
            r.source_file,
            ROW_NUMBER() OVER (PARTITION BY r.resource_id ORDER BY r.last_updated DESC, r.staging_id DESC) AS rn
        FROM stg.FhirResource AS r
        WHERE r.batch_id = @batch_id AND r.resource_type = 'Condition'
    )
    SELECT condition_id, patient_reference, clinical_status, code, display, onset_at,
           recorded_at, source_updated_at, source_batch_id, source_file
    INTO #ConditionSource
    FROM ConditionParsed WHERE rn = 1;

    UPDATE target
       SET patient_reference = src.patient_reference,
           clinical_status = src.clinical_status,
           code = src.code,
           display = src.display,
           onset_at = src.onset_at,
           recorded_at = src.recorded_at,
           source_updated_at = src.source_updated_at,
           source_batch_id = src.source_batch_id,
           source_file = src.source_file,
           loaded_at = @now
    FROM clean.Condition AS target
    INNER JOIN #ConditionSource AS src ON src.condition_id = target.condition_id
    WHERE src.source_updated_at IS NULL OR target.source_updated_at IS NULL
       OR src.source_updated_at >= target.source_updated_at;

    INSERT clean.Condition
        (condition_id, patient_reference, clinical_status, code, display, onset_at, recorded_at,
         source_updated_at, source_batch_id, source_file)
    SELECT src.condition_id, src.patient_reference, src.clinical_status, src.code, src.display,
           src.onset_at, src.recorded_at, src.source_updated_at, src.source_batch_id, src.source_file
    FROM #ConditionSource AS src
    WHERE NOT EXISTS (SELECT 1 FROM clean.Condition AS t WHERE t.condition_id = src.condition_id);

    COMMIT TRANSACTION;
END;
GO
