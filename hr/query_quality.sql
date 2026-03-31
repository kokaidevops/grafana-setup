-- Query: Retention Rate
WITH month_series AS (
    SELECT 
        month_date AS start_of_month,
        (month_date + interval '1 month - 1 day') AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
),
employee_data AS (
  SELECT 
    id,
    service_start_date::date,
    COALESCE(departure_date, '2099-12-31')::date AS departure_date,
    active
  FROM hr_employee
  WHERE service_start_date IS NOT NULL
)
SELECT 
    ms.start_of_month AS "time",
    (
      (
        COUNT(ed.id) FILTER (
          WHERE ed.service_start_date <= ms.end_of_month AND ed.departure_date >= ms.end_of_month
        )
      ) - 
      (
        COUNT(ed.id) FILTER (
          WHERE ed.service_start_date >= ms.start_of_month AND ed.service_start_date <= ms.end_of_month
        )
      )
    ) * 100.0 / NULLIF(
      COUNT(ed.id) FILTER (
        WHERE ed.service_start_date <= ms.start_of_month AND ed.departure_date >= ms.start_of_month
      ), 
      0
    ) AS retention_rate
FROM month_series ms
LEFT JOIN employee_data ed ON 
    ed.service_start_date <= ms.end_of_month AND 
    ed.departure_date >= ms.start_of_month
GROUP BY 1
ORDER BY 1;

-- Query: Score Retention Rate
WITH employee_data AS (
  SELECT 
    id,
    service_start_date::date,
    COALESCE(departure_date, '2099-12-31')::date AS departure_date,
    active
  FROM hr_employee
  WHERE service_start_date IS NOT NULL
), 
retention_rate_score AS (
  SELECT 
      (
        (
          COUNT(ed.id) FILTER (
            WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
          )
        ) - 
        (
          COUNT(ed.id) FILTER (
            WHERE ed.service_start_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
          )
        )
      ) * 100.0 / NULLIF(
        COUNT(ed.id) FILTER (
          WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC')
        ), 
        0
      ) AS retention_rate
  FROM employee_data ed
)
SELECT 
    LEAST (
        COALESCE(retention_rate, 0) / 90.0 * 100,
        100
    ) AS score
FROM retention_rate_score




-- Query: Payroll - Accurate Rate
SELECT
    date_trunc('month', hpr.due_date) AS month,
    (
      ( (SUM(hpr.payslip_count)::decimal - SUM(hpr.ticket_count)::decimal) / SUM(hpr.payslip_count)::decimal ) * 100
    ) AS score
FROM hr_payslip_run hpr
WHERE $__timeFilter(hpr.due_date) AND state = 'paid'
GROUP BY 1
ORDER BY 1;

-- Query: Score Payroll - Accurate Rate
SELECT
    (
      ( (SUM(hpr.payslip_count)::decimal - SUM(hpr.ticket_count)::decimal) / SUM(hpr.payslip_count)::decimal ) * 100
    ) AS score
FROM hr_payslip_run hpr
WHERE $__timeFilter(hpr.due_date) AND state = 'paid';




-- Query: Manager Satisfaction
WITH survey_score AS (
  SELECT
    date_trunc('month', suil.create_date) AS month,
    suil.user_input_id,
    SUM(suil.value_numerical_box) AS score
  FROM survey_user_input_line suil
  LEFT JOIN survey_survey ss ON ss.id = suil.survey_id
  WHERE 
    ss.category_id IN (1) AND $__timeFilter(suil.create_date) 
  GROUP BY 1, 2
)
SELECT 
  month,
  AVG(score)
FROM survey_score
GROUP BY 1
ORDER BY 1;

-- Query: KPI Manager Satisfaction
WITH survey_score AS (
  SELECT
    suil.user_input_id,
    SUM(suil.value_numerical_box) AS score
  FROM survey_user_input_line suil
  LEFT JOIN survey_survey ss ON ss.id = suil.survey_id
  WHERE 
    ss.category_id IN (1) AND $__timeFilter(suil.create_date) 
  GROUP BY 1
)
SELECT 
  LEAST(
    COALESCE(AVG(score), 0) / 80 * 100,
    100
  )
FROM survey_score





-- Query: KPI Quality
WITH employee_data AS (
  SELECT 
    id,
    service_start_date::date,
    COALESCE(departure_date, '2099-12-31')::date AS departure_date,
    active
  FROM hr_employee
  WHERE service_start_date IS NOT NULL
), 
retention_rate_score AS (
  SELECT 
      (
        (
          COUNT(ed.id) FILTER (
            WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
          )
        ) - 
        (
          COUNT(ed.id) FILTER (
            WHERE ed.service_start_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.service_start_date <= date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC')
          )
        )
      ) * 100.0 / NULLIF(
        COUNT(ed.id) FILTER (
          WHERE ed.service_start_date <= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC') AND ed.departure_date >= date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC')
        ), 
        0
      ) AS retention_rate
  FROM employee_data ed
),
payroll_rate_score AS (
  SELECT
      (
        ( (SUM(hpr.payslip_count)::decimal - SUM(hpr.ticket_count)::decimal) / SUM(hpr.payslip_count)::decimal ) * 100
      ) AS score
  FROM hr_payslip_run hpr
  WHERE $__timeFilter(hpr.due_date) AND state = 'paid'
),
manager_satisfaction_score AS (
  SELECT
    AVG(sub.score_per_input) AS global_avg_score
  FROM (
      SELECT
        suil.user_input_id,
        SUM(suil.value_numerical_box) AS score_per_input
      FROM survey_user_input_line suil
      LEFT JOIN survey_survey ss ON ss.id = suil.survey_id
      WHERE 
        ss.category_id IN (1) AND $__timeFilter(suil.create_date) 
      GROUP BY 1
  ) sub
),
weighted_sections AS (
  SELECT 
      LEAST (COALESCE(rrs.retention_rate, 0) / 90.0 * 100, 100) AS retention_rate_section,
      LEAST (COALESCE(mss.global_avg_score, 0) / 80.0 * 100, 100) AS manager_satisfaction_section,
      COALESCE(prs.score, 0) AS payroll_rate_section
  FROM retention_rate_score rrs
  CROSS JOIN manager_satisfaction_score mss
  CROSS JOIN payroll_rate_score prs
)
SELECT 
    (
        COALESCE(retention_rate_section * 0.10, 0) + 
        COALESCE(manager_satisfaction_section * 0.10, 0) +
        COALESCE(payroll_rate_section * 0.10, 0)
    ) / NULLIF(
        (CASE WHEN retention_rate_section IS NOT NULL THEN 0.10 ELSE 0 END) +
        (CASE WHEN manager_satisfaction_section IS NOT NULL THEN 0.10 ELSE 0 END) +
        (CASE WHEN payroll_rate_section IS NOT NULL THEN 0.10 ELSE 0 END),
        0
    ) AS final_kpi_quality_score
FROM weighted_sections