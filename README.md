# FHIR Data Engineering Assessment

## What is included

- `adf/` contains the ADF pipeline and dataset JSON definitions.
- `sql/` contains Azure SQL DDL, stored procedures, and reporting views. `sql/portal-query-editor/` contains the same SQL split into ordered scripts for running in the Azure SQL Query Editor.
- Patient history is maintained as SCD Type 2; `reporting.PatientCurrent` returns the current version.
- `recording/` contains the requested walkthrough video. The package intentionally contains no raw FHIR payloads or credentials.

## Architecture

```text
HAPI FHIR R4
    | ADF REST Copy; follows Bundle.link[next]
    v
Blob Storage / raw/<resource>/<yyyy>/<MM>/<dd>/<pipeline-run-id>/bundle.json
    | Azure SQL OPENROWSET using managed identity
    v
SQL stg.FhirBundle + stg.FhirResource (raw payload and metadata)
    | stg.usp_ProcessRun (OPENJSON, deduplication, upsert)
    v
SQL clean.PatientHistory (SCD Type 2), clean.Encounter,
    clean.Observation, clean.Condition
    |
    v
SQL reporting views
```

## Deploy and run

1. Create Azure Data Factory, an Azure Blob Storage account with a `raw` container, and an Azure SQL Database.
2. Create and configure the linked services referenced by the pipeline and datasets. The REST service should use `https://hapi.fhir.org/baseR4`. Configure storage and SQL access using managed identities where supported; do not place secrets in exported files.
3. Configure the Azure SQL managed identity to read the `raw` container. In `sql/01_schema.sql`, replace `<assessmentstorage>` with the storage account name. Confirm that the target SQL service supports the shown `OPENROWSET(BULK...)` configuration.
4. Run either the consolidated SQL files (`01_schema.sql`, `02_procedures.sql`, `03_views.sql`) or the ordered scripts in `sql/portal-query-editor/`. Do not run both sets; they create the same objects.
5. Import the ADF datasets and pipeline JSON and bind them to environment-specific linked services. These are authoring definitions, not a complete ARM template; linked-service settings and resource IDs are environment-specific.
6. Run `PL_FhirMedallion` with `lastUpdatedSince` as a UTC timestamp and `pageSize` as an integer. For incremental runs, use the previous successful watermark.
7. Verify the raw files in Blob Storage and query `reporting.PatientCurrent`, `reporting.EncountersPerPatient`, `reporting.ObservationTrends`, and `reporting.ConditionSummary`.

## Parameters and metadata

- `lastUpdatedSince`: lower bound passed to each FHIR search as `_lastUpdated=ge...`.
- `pageSize`: passed to each FHIR search as `_count`.
- The ADF run ID is used as the batch ID. Staging retains extraction timestamp, request URL/parameters, source Blob path, batch ID, resource type, and full resource JSON.

The inclusive `ge` watermark can overlap between runs; staging/cleaning logic deduplicates resources. A production pipeline should persist and advance the watermark only after the complete pipeline succeeds.

## Execution verification

The live ADF pipeline was validated and a test run completed successfully on 2026-11-28:

- Pipeline: `PL_FhirMedallion`
- Run ID: `b0667e49-831f-4f8b-a500-6bd92e24da33`
- Parameters: `lastUpdatedSince=2026-11-28T00:00:00Z`, `pageSize=10`
- Result: overall status `Succeeded`; all 11 activities succeeded, including Copy, Stage, and `Process_Run` for Patient, Encounter, Observation, and Condition.

A later run attempt reported a SQL routing timeout in `Stage_Patient`. This is consistent with a connection timeout rather than a SQL procedure error, but the latest successful rerun should be confirmed before treating the run as reliable. The HAPI FHIR server is public and shared, so its data and response times can vary. The successful test run is not a production-scale load test.

## Known limitations

- The incremental watermark is supplied by the operator rather than persisted automatically.
- Patient SCD Type 2 versions are created when observed attributes change. Explicit FHIR deletions/tombstones are not inferred from absence in an incremental search.
- Azure SQL uses JSON functions and a Blob external data source with managed identity. Confirm service-tier support for the required `OPENROWSET` configuration.
- Do not include credentials, raw FHIR payloads, or patient-level information in the submission or screen recording.

## Screen recording

The walkthrough video is included in `recording/`. It should show the successful ADF activity run, raw Blob folder/file names without opening the JSON payload, and reporting-view query results that do not expose patient details.
