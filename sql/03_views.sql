CREATE OR ALTER VIEW reporting.PatientCurrent
AS
SELECT
    patient_id,
    family_name,
    given_name,
    gender,
    birth_date,
    deceased,
    source_updated_at,
    valid_from AS current_since
FROM clean.PatientHistory
WHERE is_current = 1;
GO

CREATE OR ALTER VIEW reporting.EncountersPerPatient
AS
SELECT
    patient_reference,
    COUNT_BIG(*) AS encounter_count,
    MIN(period_start) AS first_encounter_at,
    MAX(period_start) AS most_recent_encounter_at
FROM clean.Encounter
WHERE patient_reference IS NOT NULL
GROUP BY patient_reference;
GO

CREATE OR ALTER VIEW reporting.ObservationTrends
AS
SELECT
    patient_reference,
    code,
    display,
    value_unit,
    CAST(effective_at AS date) AS observation_date,
    COUNT_BIG(*) AS observation_count,
    AVG(value_quantity) AS average_value,
    MIN(value_quantity) AS minimum_value,
    MAX(value_quantity) AS maximum_value
FROM clean.Observation
WHERE patient_reference IS NOT NULL
GROUP BY patient_reference, code, display, value_unit, CAST(effective_at AS date);
GO

CREATE OR ALTER VIEW reporting.ConditionSummary
AS
SELECT
    patient_reference,
    code,
    display,
    clinical_status,
    COUNT_BIG(*) AS condition_count,
    MIN(onset_at) AS earliest_onset_at,
    MAX(recorded_at) AS most_recent_recorded_at
FROM clean.Condition
WHERE patient_reference IS NOT NULL
GROUP BY patient_reference, code, display, clinical_status;
GO
