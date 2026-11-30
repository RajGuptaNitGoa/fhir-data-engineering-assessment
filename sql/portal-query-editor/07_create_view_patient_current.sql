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
