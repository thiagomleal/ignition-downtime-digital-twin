#!/bin/bash
# docker/sql/setup.sh
# Builds ShopfloorDB inside the sqlserver container. Run once by the short-lived "sql-setup"
# service of docker-compose.yml, after sqlserver reports healthy. Does what README "How to run",
# step 1, does by hand in SSMS:
#   1. Stops without changes if ShopfloorDB is already complete (a restart never rebuilds it).
#   2. Creates ShopfloorDB (Simple recovery) and the login ignition_user
#      (db_datareader + db_datawriter, password from .env).
#   3. Runs SQL/build/001 to 022 in number order, stopping at the first error; 019 (grants) runs
#      last, because it grants on objects created by later scripts.
# Every build script is safe to run again, so a setup that failed halfway can simply be re-run.
# The SQL Agent job (013) is left enabled: there is no manual step in the container.
#
# Needs: MSSQL_SA_PASSWORD, IGNITION_USER_PASSWORD (from .env); build scripts mounted at /build.
# This file must keep Unix line endings (LF): bash fails on Windows (CRLF) line endings.

set -euo pipefail   # stop on any error, unset variable or failed command in a pipe

# sqlcmd ships with the SQL Server image; mssql-tools18 in current images, mssql-tools in older ones
SQLCMD=/opt/mssql-tools18/bin/sqlcmd
[ -x "$SQLCMD" ] || SQLCMD=/opt/mssql-tools/bin/sqlcmd

export SQLCMDPASSWORD="$MSSQL_SA_PASSWORD"   # read by sqlcmd, so the password is not on the command line

# sqlcmd options used every time:
#   -S sqlserver  the SQL Server service, by its name in docker-compose.yml
#   -C            trust the server's self-signed certificate
#   -b            exit with an error code when a statement fails
#   -I            QUOTED_IDENTIFIER ON (needed for filtered indexes and persisted computed columns)
#   -f 65001      read the scripts as UTF-8
run_sql() {
    "$SQLCMD" -S sqlserver -U sa -C -b -I -f 65001 "$@"
}

# Step 1: already complete? 022 is the last build script, so its procedure marks a full build.
complete=$(run_sql -h -1 -W -Q "SET NOCOUNT ON;
    SELECT CASE WHEN OBJECT_ID(N'ShopfloorDB.dbo.sp_get_downtime_log_options', N'P') IS NULL THEN 0 ELSE 1 END;")
if [ "$(echo "$complete" | tr -d '[:space:]')" = "1" ]; then
    echo "ShopfloorDB already built - nothing to do."
    exit 0
fi

# Step 2: database and login. The password is passed as a sqlcmd variable, never written to a file.
echo "Creating ShopfloorDB and ignition_user..."
cat > /tmp/create_db.sql <<'SQL'
IF DB_ID(N'ShopfloorDB') IS NULL
    CREATE DATABASE ShopfloorDB;
GO
ALTER DATABASE ShopfloorDB SET RECOVERY SIMPLE;
GO
IF SUSER_ID(N'ignition_user') IS NULL
    CREATE LOGIN ignition_user WITH PASSWORD = N'$(IGN_PWD)', DEFAULT_DATABASE = ShopfloorDB;
GO
USE ShopfloorDB;
IF USER_ID(N'ignition_user') IS NULL
    CREATE USER ignition_user FOR LOGIN ignition_user;
ALTER ROLE db_datareader ADD MEMBER ignition_user;
ALTER ROLE db_datawriter ADD MEMBER ignition_user;
GO
SQL
run_sql -i /tmp/create_db.sql -v IGN_PWD="$IGNITION_USER_PASSWORD"
rm -f /tmp/create_db.sql

# Step 3: build scripts in number order (the shell sorts the names: 001, 002, ... 022), except
# 019, the grants: it can only grant on objects that exist, so it runs last, after 020 to 022.
for script in /build/[0-9][0-9][0-9]_*.sql; do
    case "$(basename "$script")" in
        019_*) continue ;;   # grants: run after the loop
    esac
    echo "Running $(basename "$script")..."
    run_sql -i "$script"
done

for script in /build/019_*.sql; do
    echo "Running $(basename "$script") (grants, last)..."
    run_sql -i "$script"
done

echo "ShopfloorDB ready."
