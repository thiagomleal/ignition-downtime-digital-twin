/*
    002_roles.sql
    Creates dbo.roles: the list of roles a person can have (one role per person, see dbo.people).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.roles', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.roles already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.roles
    (
        role_id     SMALLINT IDENTITY(1,1) NOT NULL,  -- assigned automatically: 1, 2, 3...
        role_name   NVARCHAR(50)           NOT NULL,  -- e.g. Operator, Technician, Supervisor
        active_flag BIT                    NOT NULL
            CONSTRAINT DF_roles_active_flag DEFAULT (1), -- 1 = active, 0 = no longer used (never deleted)

        CONSTRAINT PK_roles           PRIMARY KEY (role_id),
        CONSTRAINT UQ_roles_role_name UNIQUE (role_name)  -- the same role cannot be added twice
    );

    PRINT 'dbo.roles created';
END
GO
