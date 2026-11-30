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
