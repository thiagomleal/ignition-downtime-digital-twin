/*
    003_people.sql
    Creates dbo.people: everyone who can log in to Ignition and be responsible for a downtime issue.
    Each person has exactly one role (FK to dbo.roles, so run 002_roles.sql first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).

    NOTE: passwords are stored as plain text. Known security risk, out of scope for this project.
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.people', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.people already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.people
    (
        person_id   INT IDENTITY(1,1) NOT NULL,  -- assigned automatically: 1, 2, 3...
        login       NVARCHAR(50)      NOT NULL,  -- case-insensitive: 'Admin' = 'admin'
        password    VARCHAR(50)
            COLLATE Latin1_General_CS_AS NOT NULL, -- case-sensitive: 'Secret' <> 'secret'
        first_name  NVARCHAR(50)      NOT NULL,  -- duplicate names allowed (two people can share a name)
        last_name   NVARCHAR(50)      NOT NULL,
        role_id     SMALLINT          NOT NULL,  -- one role per person
        active_flag BIT               NOT NULL
            CONSTRAINT DF_people_active_flag DEFAULT (1), -- 1 = active, 0 = left (never deleted)

        CONSTRAINT PK_people       PRIMARY KEY (person_id),
        CONSTRAINT UQ_people_login UNIQUE (login),  -- two people cannot share a login
        CONSTRAINT FK_people_roles FOREIGN KEY (role_id) REFERENCES dbo.roles (role_id)
    );

    -- Foreign keys are not indexed automatically; speeds up "who has this role?"
    CREATE NONCLUSTERED INDEX IX_people_role_id ON dbo.people (role_id);

    PRINT 'dbo.people created';
END
GO
