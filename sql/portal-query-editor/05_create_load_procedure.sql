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
