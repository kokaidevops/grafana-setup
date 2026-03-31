-- AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Jakarta'

-- Total KPI
WITH month_series AS (
    SELECT 
        month_date,
        EXTRACT(DAY FROM (month_date + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, m.weeks_in_month, d.id AS dept_id
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) FILTER (WHERE incident_type = 'accident' AND is_lti = TRUE) AS total_lti,
        COUNT(id) FILTER (WHERE incident_type != 'accident') AS total_unsafe,
        EXTRACT(DAY FROM (date_trunc('month', date) + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM work_incident
    WHERE $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
)
SELECT 
    AVG(
        (CASE WHEN COALESCE(s.total_lti, 0) > 0 THEN 0 ELSE 100 END * 0.75) + 
        (CASE 
            WHEN COALESCE(s.total_unsafe, 0) = 0 THEN 100
            WHEN s.total_unsafe >= (ac.weeks_in_month * 5) THEN 0
            ELSE (100 - (CAST(s.total_unsafe AS FLOAT) / (ac.weeks_in_month * 5) * 100))
        END * 0.25)
    ) AS "Total KPI"
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id;


-- Skor LTI (75% KPI)
WITH month_series AS (
    SELECT generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id, name FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, d.id AS dept_id, d.name AS dept_name
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) AS total_lti
    FROM work_incident
    WHERE incident_type = 'accident' AND is_lti = TRUE AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
),
scores AS (
    SELECT 
        ac.month_date AS "time",
        ac.dept_name AS "metric",
        CASE 
            WHEN COALESCE(s.total_lti, 0) > 0 THEN 0 
            ELSE 100 
        END AS lti_score
    FROM all_combinations ac
    LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
    WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
        AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
)
SELECT AVG(lti_score) AS "Total LTI Score" FROM scores;


-- Total LTI
WITH department_list AS (
    SELECT id AS dept_id FROM hr_department WHERE id IN ($dept_id)
),
incident_count AS (
    SELECT 
        department_id,
        COUNT(id) AS total_lti
    FROM work_incident
    WHERE 
        incident_type = 'accident' 
        AND is_lti = TRUE 
        AND $__timeFilter(date)
    GROUP BY 1
)
SELECT
    SUM(
        COALESCE(i.total_lti, 0)
    ) AS "Total LTI"
FROM department_list d
LEFT JOIN incident_count i ON d.dept_id = i.department_id


-- Skor Unsafe (25% KPI)
WITH month_series AS (
    SELECT 
        month_date,
        EXTRACT(DAY FROM (month_date + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, m.weeks_in_month, d.id AS dept_id
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) AS total_unsafe
    FROM work_incident
    WHERE incident_type != 'accident' AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
),
scores AS (
    SELECT 
        ac.month_date AS "time",
        CASE 
            WHEN COALESCE(total_unsafe, 0) = 0 THEN 100
            WHEN total_unsafe >= (weeks_in_month * 5) THEN 0
            ELSE (100 - (CAST(total_unsafe AS FLOAT) / (weeks_in_month * 5) * 100))
        END AS unsafe_score
    FROM all_combinations ac
    LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
    WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
        AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
)
SELECT 
    COALESCE(AVG(unsafe_score), 100)
FROM scores;


-- Total Unsafe
WITH month_data AS (
    SELECT 
        department_id,
        COUNT(id) AS total_unsafe,
        EXTRACT(DAY FROM (date_trunc('month', date) + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM work_incident
    WHERE incident_type != 'accident' AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, date_trunc('month', date)
),
scores AS (
    SELECT 
        total_unsafe AS unsafe_score
    FROM month_data
)
SELECT COALESCE(SUM(unsafe_score), 0) FROM scores;


-- LTI/Bulan
WITH month_series AS (
    SELECT generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id, name FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, d.id AS dept_id, d.name AS dept_name
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) AS total_lti,
        EXTRACT(DAY FROM (date_trunc('month', date) + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM work_incident
    WHERE incident_type = 'accident' AND is_lti = TRUE AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
)
SELECT 
    ac.month_date AS "time",
    ac.dept_name AS "metric",
    COALESCE(s.total_lti, 0) AS lti_score
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
    AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
ORDER BY 1, 2;


-- KPI LTI/Bulan
WITH month_series AS (
    SELECT generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id, name FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, d.id AS dept_id, d.name AS dept_name
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) AS total_lti
    FROM work_incident
    WHERE incident_type = 'accident' AND is_lti = TRUE AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
)
SELECT 
    ac.month_date AS "time",
    ac.dept_name AS "metric",
    CASE 
        WHEN COALESCE(s.total_lti, 0) > 0 THEN 0 
        ELSE 100 
    END AS lti_score
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
    AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
ORDER BY 1, 2;



-- Unsafe Action & Condition/Bulan
WITH month_series AS (
    SELECT generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id, name FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, d.id AS dept_id, d.name AS dept_name
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT
        date_trunc('month', date) AS "time",
        department_id,
        COUNT(id) AS total_unsafe_act_cond
    FROM work_incident
    WHERE
        work_incident.incident_type != 'accident' AND $__timeFilter(date)
        AND department_id IN ($dept_id)
    GROUP BY 1,2
)
SELECT 
    ac.month_date AS "time",
    ac.dept_name AS "metric",
    COALESCE(s.total_unsafe_act_cond, 0) AS lti_score
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
    AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
ORDER BY 1, 2;


-- KPI Unsafe Action & Condition/Bulan
WITH month_series AS (
    SELECT month_date
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
recruitment_monthly_score AS (
    -- Hitung skor rata-rata PER BULAN di sini
    SELECT
        date_trunc('month', date_closed) AS month,
        AVG(
            CASE
                WHEN NULLIF(time_to_hire, 0) <= 21 THEN 100
                ELSE (21.0 / NULLIF(time_to_hire, 0) * 100)
            END
        ) AS monthly_avg
    FROM hr_applicant
    WHERE stage_id = 5 AND $__timeFilter(date_closed)
    GROUP BY 1
)
SELECT
    m.month_date AS "time",
    -- Gunakan COALESCE di sini agar jika bulan kosong, skor tampil 100 (atau 0 sesuai kebijakan)
    COALESCE(rd.monthly_avg, 0) AS time_to_hire_score
FROM month_series m
LEFT JOIN recruitment_monthly_score rd ON m.month_date = rd.month
ORDER BY 1;

WITH month_series AS (
    SELECT 
        month_date,
        EXTRACT(DAY FROM (month_date + interval '1 month - 1 day')) / 7.0 AS weeks_in_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000)),
        date_trunc('month', to_timestamp(${__to}/1000)),
        '1 month'::interval
    ) AS month_date
),
department_list AS (
    SELECT id FROM hr_department WHERE id IN ($dept_id)
),
all_combinations AS (
    SELECT m.month_date, m.weeks_in_month, d.id AS dept_id
    FROM month_series m
    CROSS JOIN department_list d
),
incident_summary AS (
    SELECT 
        date_trunc('month', date) AS time,
        department_id,
        COUNT(id) AS total_unsafe
    FROM work_incident
    WHERE incident_type != 'accident' AND $__timeFilter(date) AND department_id IN ($dept_id)
    GROUP BY 1, 2
)
SELECT 
    ac.month_date AS "time",
    CASE 
        WHEN COALESCE(total_unsafe, 0) = 0 THEN 100
        WHEN total_unsafe >= (weeks_in_month * 5) THEN 0
        ELSE (100 - (CAST(total_unsafe AS FLOAT) / (weeks_in_month * 5) * 100))
    END AS unsafe_score
FROM all_combinations ac
LEFT JOIN incident_summary s ON ac.month_date = s.time AND ac.dept_id = s.department_id
WHERE ac.month_date >= date_trunc('month', to_timestamp(${__from}/1000))
    AND ac.month_date <= date_trunc('month', to_timestamp(${__to}/1000))
ORDER BY 1, 2;
