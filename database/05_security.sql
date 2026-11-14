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
     - SELECT on the tables the screens read
     - SELECT on Staff: only the StaffID and FullName columns
     - EXECUTE the stored procedures and the function
   What it cannot do:
     - INSERT / UPDATE / DELETE directly on any table
     - create, alter or drop anything
     - read the password salt / hash of the staff, or set a password
   Stock can therefore only change through the procedures, which contain
   the rules and the transactions.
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

-- Read
GRANT SELECT ON dbo.Category      TO warehouse_app_role;
GRANT SELECT ON dbo.Product       TO warehouse_app_role;
GRANT SELECT ON dbo.Location      TO warehouse_app_role;
GRANT SELECT ON dbo.Stock         TO warehouse_app_role;
GRANT SELECT ON dbo.StockMovement TO warehouse_app_role;
GRANT SELECT ON dbo.Customer      TO warehouse_app_role;
GRANT SELECT ON dbo.CustomerOrder TO warehouse_app_role;
GRANT SELECT ON dbo.OrderLine     TO warehouse_app_role;

-- Staff: column-level permission. The names can be shown on screen, the
-- password columns stay unreadable for the application.
GRANT SELECT ON dbo.Staff (StaffID, FullName) TO warehouse_app_role;

-- Write: only through the procedures
GRANT EXECUTE ON dbo.usp_ReceiveStock  TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_TransferStock TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_AdjustStock   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CreateOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_ShipOrder     TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CancelOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.fn_AvailableQty   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_Login         TO warehouse_app_role;
-- not granted on purpose: usp_SetStaffPassword and fn_HashPassword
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
