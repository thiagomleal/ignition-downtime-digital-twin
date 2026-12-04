SELECT line_id, line_num   -- The two columns the dropdown needs: line_id is the
                           -- value sent on, line_num is shown as "L-01".
                           -- Named columns, not SELECT *, so a new column in
                           -- lines never changes what the binding receives.
FROM dbo.lines             -- Every line, straight from the lines table, so a
                           -- line appears even before its first message.
ORDER BY line_num;         -- Sorted by the physical line number, the order
                           -- the dropdown shows. lines is tiny (10 rows),
                           -- so the sort costs nothing and needs no index.
