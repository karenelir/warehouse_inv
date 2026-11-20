/* =====================================================================
   05_security.sql  -  Least-privilege login for the application
   No password is written in this file. Pass both on the command line:

     sqlcmd -S localhost -E -C -i database\05_security.sql -v AppPassword="..." StaffPassword="..."

     AppPassword   = password of the SQL Server login used by the API
     StaffPassword = sign-in password given to the sample staff accounts
                     (maya, karim, lea, omar, nour, sami)

   (In SSMS: Query menu -> SQLCMD Mode, and add at the top
        :setvar AppPassword "..."
        :setvar StaffPassword "..."
    without saving the file.)

   What warehouse_app can do:
     - EXECUTE the read procedures (usp_Get...) and the write procedures
   What it cannot do:
     - SELECT, INSERT, UPDATE or DELETE directly on any table
       ("the app runs procedures only", Session 10)
     - create, alter or drop anything
     - read the password salt / hash (explicit DENY), or set a password
   The procedures read and change the tables through ownership chaining:
   procedure and tables have the same owner (dbo), so SQL Server checks
   only the EXECUTE permission.

   A second role, warehouse_report_role, can read the tables for reports
   but sees customer e-mails masked (no UNMASK permission).
   ===================================================================== */
USE master;
GO

IF SUSER_ID('warehouse_app') IS NULL
    CREATE LOGIN warehouse_app
    WITH PASSWORD = '$(AppPassword)', CHECK_POLICY = ON, DEFAULT_DATABASE = WarehouseDB;
ELSE
    ALTER LOGIN warehouse_app WITH PASSWORD = '$(AppPassword)';
GO

USE WarehouseDB;
GO

IF DATABASE_PRINCIPAL_ID('warehouse_app') IS NULL
    CREATE USER warehouse_app FOR LOGIN warehouse_app;
GO

-- A role holds the rights; the user is a member. Easier to review and reuse.
IF DATABASE_PRINCIPAL_ID('warehouse_app_role') IS NULL
    CREATE ROLE warehouse_app_role;
GO

ALTER ROLE warehouse_app_role ADD MEMBER warehouse_app;
GO

-- No table rights at all. REVOKE removes those an earlier version of this
-- script granted, so the script can be re-run on an existing database.
REVOKE SELECT ON dbo.Category      FROM warehouse_app_role;
REVOKE SELECT ON dbo.Product       FROM warehouse_app_role;
REVOKE SELECT ON dbo.Location      FROM warehouse_app_role;
REVOKE SELECT ON dbo.Stock         FROM warehouse_app_role;
REVOKE SELECT ON dbo.StockMovement FROM warehouse_app_role;
REVOKE SELECT ON dbo.Customer      FROM warehouse_app_role;
REVOKE SELECT ON dbo.CustomerOrder FROM warehouse_app_role;
REVOKE SELECT ON dbo.OrderLine     FROM warehouse_app_role;
REVOKE SELECT ON dbo.Staff         FROM warehouse_app_role;
REVOKE EXECUTE ON dbo.fn_AvailableQty FROM warehouse_app_role;   -- only used inside procedures now

-- Read: only through the procedures
GRANT EXECUTE ON dbo.usp_GetProducts        TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetStockOfProduct  TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetLocations       TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetMovements       TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetMovementSummary TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetCustomers       TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetOrders          TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_GetOrderLines      TO warehouse_app_role;

-- Write: only through the procedures
GRANT EXECUTE ON dbo.usp_ReceiveStock  TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_TransferStock TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_AdjustStock   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CreateOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_ShipOrder     TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CancelOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_Login         TO warehouse_app_role;
-- not granted on purpose: usp_SetStaffPassword and fn_HashPassword

-- Defence in depth: DENY always wins over GRANT. Even if someone later
-- grants SELECT on Staff by mistake, the password columns stay closed.
-- (Ownership chaining inside usp_Login is not affected.)
DENY SELECT ON dbo.Staff (PasswordSalt, PasswordHash) TO warehouse_app_role;
GO

/* ---------- Reporting role and dynamic data masking ------------------
   warehouse_report_role reads the tables directly (for reports), but has
   no UNMASK permission: Customer.Email comes out as cXXX@XXXX.com.
   report_viewer is a database user WITHOUT LOGIN, used to demonstrate it
   with EXECUTE AS USER (test 15). Limit of masking: a WHERE clause still
   sees the real value, so masking is not encryption.                    */
IF DATABASE_PRINCIPAL_ID('warehouse_report_role') IS NULL
    CREATE ROLE warehouse_report_role;
GO
GRANT SELECT ON SCHEMA::dbo TO warehouse_report_role;
DENY  SELECT ON dbo.Staff (PasswordSalt, PasswordHash) TO warehouse_report_role;
GO
IF DATABASE_PRINCIPAL_ID('report_viewer') IS NULL
    CREATE USER report_viewer WITHOUT LOGIN;
GO
ALTER ROLE warehouse_report_role ADD MEMBER report_viewer;
GO

PRINT 'Login warehouse_app ready.';
GO

/* ---------- Sign-in password of the sample staff accounts ------------ */
DECLARE @Username VARCHAR(30);

DECLARE staff_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT Username FROM dbo.Staff WHERE IsActive = 1;

OPEN staff_cursor;
FETCH NEXT FROM staff_cursor INTO @Username;

WHILE @@FETCH_STATUS = 0
BEGIN
    -- each account gets its own random salt, so the stored hashes all differ
    EXEC dbo.usp_SetStaffPassword @Username = @Username, @NewPassword = N'$(StaffPassword)';
    FETCH NEXT FROM staff_cursor INTO @Username;
END;

CLOSE staff_cursor;
DEALLOCATE staff_cursor;

PRINT 'Staff passwords set.';
GO
