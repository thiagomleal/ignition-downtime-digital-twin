/*
    001_lines.sql
    Creates dbo.lines: maps each system line (line_id) to its physical line (line_num).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.lines', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.lines already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.lines
    (
        line_id  SMALLINT NOT NULL,  -- system line; values entered manually (no IDENTITY)
        line_num SMALLINT NOT NULL,  -- physical line number on the shop floor

        CONSTRAINT PK_lines                   PRIMARY KEY (line_id),
        CONSTRAINT UQ_lines_line_num          UNIQUE (line_num),   -- one system line per physical line
        CONSTRAINT CK_lines_line_num_positive CHECK (line_num > 0) -- rejects 0 and negatives
    );

    PRINT 'dbo.lines created';
END
GO
