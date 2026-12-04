SELECT DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.period_start)    AS period_start,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.period_end)      AS period_end,
       x.line_id,
       l.line_num,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', x.exclusion_start) AS exclusion_start,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', x.exclusion_end)   AS exclusion_end
FROM dbo.downtime_filters AS f
LEFT JOIN dbo.downtime_filter_exclusions AS x
    ON x.filter_id = f.filter_id
LEFT JOIN dbo.lines AS l
    ON l.line_id = x.line_id
WHERE f.filter_id = :filter_id
  AND f.active_flag = 1
ORDER BY l.line_num, x.exclusion_start;
