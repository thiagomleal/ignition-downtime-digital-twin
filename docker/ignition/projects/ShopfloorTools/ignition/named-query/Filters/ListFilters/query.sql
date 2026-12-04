SELECT f.filter_id,
       f.filter_name,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.created_at) AS created_at_ms,
       p.first_name,
       p.last_name
FROM dbo.downtime_filters AS f
INNER JOIN dbo.people AS p
    ON p.person_id = f.created_by
WHERE f.active_flag = 1
ORDER BY f.created_at DESC, f.filter_id DESC;
