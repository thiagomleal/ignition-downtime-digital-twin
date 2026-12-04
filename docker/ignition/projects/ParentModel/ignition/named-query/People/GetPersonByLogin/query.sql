SELECT p.person_id,
       r.role_name
FROM dbo.people AS p
INNER JOIN dbo.roles AS r
    ON r.role_id = p.role_id
WHERE p.login = :login
  AND p.active_flag = 1
  AND r.active_flag = 1;
