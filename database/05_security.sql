/* =====================================================================
   05_security.sql  -  Least-privilege login for the application
   The password is NOT written in this file. Pass it on the command line:

     sqlcmd -S localhost -E -C -i database\05_security.sql -v AppPassword="YourStrongPassword"

   (In SSMS: Query menu -> SQLCMD Mode, and add on the first line
        :setvar AppPassword "YourStrongPassword"
    without saving the file.)

   What warehouse_app can do:
     - SELECT on the tables the screens read
     - EXECUTE the stored procedures and the function
   What it cannot do:
     - INSERT / UPDATE / DELETE directly on any table
     - create, alter or drop anything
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

-- Write: only through the procedures
GRANT EXECUTE ON dbo.usp_ReceiveStock  TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_TransferStock TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_AdjustStock   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CreateOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_ShipOrder     TO warehouse_app_role;
GRANT EXECUTE ON dbo.usp_CancelOrder   TO warehouse_app_role;
GRANT EXECUTE ON dbo.fn_AvailableQty   TO warehouse_app_role;
GO

PRINT 'Login warehouse_app ready.';
GO
