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
