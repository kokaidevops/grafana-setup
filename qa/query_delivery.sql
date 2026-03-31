WITH month_series AS (
    SELECT 
        (month_date + interval '1 month - 1 day')::date AS end_of_month
    FROM generate_series(
        date_trunc('month', to_timestamp(${__from}/1000) AT TIME ZONE 'UTC'),
        date_trunc('month', to_timestamp(${__to}/1000) AT TIME ZONE 'UTC'),
        '1 month'::interval
    ) AS month_date
)