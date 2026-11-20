/* =====================================================================
   01_schema.sql  -  Warehouse Inventory & Order Fulfillment
   Creates the database, the tables, the keys and the constraints.
   Run order: 01 -> 02 -> 03 -> 04 -> 05 -> 06 (tests) -> 07 (backups)
              08_tde.sql is optional.
   ===================================================================== */

IF DB_ID('WarehouseDB') IS NULL
    CREATE DATABASE WarehouseDB;
GO

-- FULL recovery model (Session 09): every change stays in the log until a
-- LOG backup copies it, so the database can be restored to any point in
-- time. The backup chain itself is started by 07_backup_restore.sql.
ALTER DATABASE WarehouseDB SET RECOVERY FULL;
GO

USE WarehouseDB;
GO

-- Drop in reverse dependency order so the script can be re-run.
DROP TABLE IF EXISTS dbo.OrderLine;
DROP TABLE IF EXISTS dbo.CustomerOrder;
DROP TABLE IF EXISTS dbo.Customer;
DROP TABLE IF EXISTS dbo.StockMovement;
DROP TABLE IF EXISTS dbo.Stock;
DROP TABLE IF EXISTS dbo.Location;
DROP TABLE IF EXISTS dbo.Product;
DROP TABLE IF EXISTS dbo.Category;
DROP TABLE IF EXISTS dbo.Staff;
GO

/* ---------- Staff (the people who sign in to the application) --------
   The password itself is never stored. We store:
     PasswordSalt = 16 random bytes, different for every person
     PasswordHash = SHA2-256 of (salt + password)   (see fn_HashPassword)
   Both are NULL until a password is set: such an account cannot sign in. */
CREATE TABLE dbo.Staff
(
    StaffID       INT IDENTITY(1,1) NOT NULL,
    Username      VARCHAR(30)       NOT NULL,
    FullName      NVARCHAR(50)      NOT NULL,
    PasswordSalt  VARBINARY(16)     NULL,
    PasswordHash  VARBINARY(32)     NULL,
    IsActive      BIT               NOT NULL CONSTRAINT DF_Staff_Active DEFAULT (1),
    CONSTRAINT PK_Staff PRIMARY KEY (StaffID),
    CONSTRAINT UQ_Staff_Username UNIQUE (Username)
);

/* ---------- Category ------------------------------------------------ */
CREATE TABLE dbo.Category
(
    CategoryID  INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(50)      NOT NULL,
    CONSTRAINT PK_Category PRIMARY KEY (CategoryID),
    CONSTRAINT UQ_Category_Name UNIQUE (Name)
);

/* ---------- Product ------------------------------------------------- */
CREATE TABLE dbo.Product
(
    ProductID     INT IDENTITY(1,1) NOT NULL,
    SKU           VARCHAR(20)       NOT NULL,   -- business code printed on the box
    Name          NVARCHAR(100)     NOT NULL,
    CategoryID    INT               NOT NULL,
    UnitPrice     DECIMAL(10,2)     NOT NULL,
    ReorderLevel  INT               NOT NULL CONSTRAINT DF_Product_Reorder DEFAULT (20),
    IsActive      BIT               NOT NULL CONSTRAINT DF_Product_Active  DEFAULT (1),
    CONSTRAINT PK_Product PRIMARY KEY (ProductID),
    CONSTRAINT UQ_Product_SKU UNIQUE (SKU),
    CONSTRAINT FK_Product_Category FOREIGN KEY (CategoryID) REFERENCES dbo.Category (CategoryID),
    CONSTRAINT CK_Product_Price   CHECK (UnitPrice >= 0),
    CONSTRAINT CK_Product_Reorder CHECK (ReorderLevel >= 0)
);

/* ---------- Location (a shelf / bin in the warehouse) --------------- */
CREATE TABLE dbo.Location
(
    LocationID  INT IDENTITY(1,1) NOT NULL,
    Code        VARCHAR(10)       NOT NULL,     -- e.g. A-03-07 (zone-aisle-shelf)
    Zone        CHAR(1)           NOT NULL,
    CONSTRAINT PK_Location PRIMARY KEY (LocationID),
    CONSTRAINT UQ_Location_Code UNIQUE (Code)
);

/* ---------- Stock (current level of one product in one location) ----
   QtyOnHand   = units physically on the shelf
   QtyReserved = units promised to customer orders that are not shipped yet
   Available   = QtyOnHand - QtyReserved
   The CHECK constraints are the last line of defence: whatever the code
   does, stock can never go negative and we can never reserve more than
   what is on the shelf.                                                 */
CREATE TABLE dbo.Stock
(
    ProductID    INT NOT NULL,
    LocationID   INT NOT NULL,
    QtyOnHand    INT NOT NULL CONSTRAINT DF_Stock_OnHand   DEFAULT (0),
    QtyReserved  INT NOT NULL CONSTRAINT DF_Stock_Reserved DEFAULT (0),
    -- ROWVERSION: SQL Server changes this 8-byte value automatically every
    -- time the row is updated. usp_AdjustStock compares it with the value
    -- the page showed, to detect that someone changed the row meanwhile.
    RowVer       ROWVERSION NOT NULL,
    CONSTRAINT PK_Stock PRIMARY KEY (ProductID, LocationID),
    CONSTRAINT FK_Stock_Product  FOREIGN KEY (ProductID)  REFERENCES dbo.Product (ProductID),
    CONSTRAINT FK_Stock_Location FOREIGN KEY (LocationID) REFERENCES dbo.Location (LocationID),
    CONSTRAINT CK_Stock_OnHand   CHECK (QtyOnHand >= 0),
    CONSTRAINT CK_Stock_Reserved CHECK (QtyReserved >= 0 AND QtyReserved <= QtyOnHand)
);

/* ---------- StockMovement (the LARGE table: > 100,000 rows) ---------
   One row for every change of stock. It is a history (ledger): rows are
   only inserted, never updated or deleted (see trigger in 02_logic.sql).
     RECEIVE  : goods arrive        -> ToLocation only
     PICK     : goods leave (order) -> FromLocation only
     TRANSFER : shelf to shelf      -> From and To, different
     ADJUST   : stock count fix     -> To only (+) or From only (-)       */
CREATE TABLE dbo.StockMovement
(
    MovementID      BIGINT IDENTITY(1,1) NOT NULL,
    ProductID       INT           NOT NULL,
    MovementType    VARCHAR(10)   NOT NULL,
    Quantity        INT           NOT NULL,
    FromLocationID  INT           NULL,
    ToLocationID    INT           NULL,
    MovementDate    DATETIME2(0)  NOT NULL CONSTRAINT DF_Movement_Date DEFAULT (SYSDATETIME()),
    Reference       VARCHAR(40)   NULL,      -- supplier note, order number, reason...
    StaffID         INT           NOT NULL,  -- who did it (the signed-in user)
    CONSTRAINT PK_StockMovement PRIMARY KEY (MovementID),
    CONSTRAINT FK_Movement_Staff   FOREIGN KEY (StaffID)        REFERENCES dbo.Staff (StaffID),
    CONSTRAINT FK_Movement_Product FOREIGN KEY (ProductID)      REFERENCES dbo.Product (ProductID),
    CONSTRAINT FK_Movement_From    FOREIGN KEY (FromLocationID) REFERENCES dbo.Location (LocationID),
    CONSTRAINT FK_Movement_To      FOREIGN KEY (ToLocationID)   REFERENCES dbo.Location (LocationID),
    CONSTRAINT CK_Movement_Qty  CHECK (Quantity > 0),
    CONSTRAINT CK_Movement_Type CHECK (MovementType IN ('RECEIVE','PICK','TRANSFER','ADJUST')),
    CONSTRAINT CK_Movement_Locations CHECK
    (
           (MovementType = 'RECEIVE'  AND FromLocationID IS NULL     AND ToLocationID IS NOT NULL)
        OR (MovementType = 'PICK'     AND FromLocationID IS NOT NULL AND ToLocationID IS NULL)
        OR (MovementType = 'TRANSFER' AND FromLocationID IS NOT NULL AND ToLocationID IS NOT NULL
                                      AND FromLocationID <> ToLocationID)
        OR (MovementType = 'ADJUST'   AND (   (FromLocationID IS NULL AND ToLocationID IS NOT NULL)
                                           OR (FromLocationID IS NOT NULL AND ToLocationID IS NULL)))
    )
);

/* ---------- Customer ------------------------------------------------ */
CREATE TABLE dbo.Customer
(
    CustomerID  INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(100)     NOT NULL,
    -- Dynamic data masking (Session 10): users without UNMASK see
    -- cXXX@XXXX.com. The stored value is unchanged.
    Email       VARCHAR(100)      MASKED WITH (FUNCTION = 'email()') NOT NULL,
    CONSTRAINT PK_Customer PRIMARY KEY (CustomerID),
    CONSTRAINT UQ_Customer_Email UNIQUE (Email)
);

/* ---------- CustomerOrder -------------------------------------------
   RESERVED  : stock is held for the customer
   SHIPPED   : stock has left the warehouse
   CANCELLED : reservation released                                      */
CREATE TABLE dbo.CustomerOrder
(
    OrderID     INT IDENTITY(1,1) NOT NULL,
    CustomerID  INT           NOT NULL,
    OrderDate   DATETIME2(0)  NOT NULL CONSTRAINT DF_Order_Date   DEFAULT (SYSDATETIME()),
    Status      VARCHAR(10)   NOT NULL CONSTRAINT DF_Order_Status DEFAULT ('RESERVED'),
    StaffID     INT           NOT NULL,   -- who created the order
    -- Audit: who cancelled the order (set by usp_CancelOrder). Shipping is
    -- already audited by the PICK movements, which carry the StaffID.
    CancelledBy INT           NULL,
    CONSTRAINT PK_CustomerOrder PRIMARY KEY (OrderID),
    CONSTRAINT FK_Order_Staff       FOREIGN KEY (StaffID)     REFERENCES dbo.Staff (StaffID),
    CONSTRAINT FK_Order_CancelledBy FOREIGN KEY (CancelledBy) REFERENCES dbo.Staff (StaffID),
    CONSTRAINT FK_Order_Customer    FOREIGN KEY (CustomerID)  REFERENCES dbo.Customer (CustomerID),
    CONSTRAINT CK_Order_Status CHECK (Status IN ('RESERVED','SHIPPED','CANCELLED')),
    -- Only a cancelled order can have a canceller.
    CONSTRAINT CK_Order_CancelledBy CHECK (CancelledBy IS NULL OR Status = 'CANCELLED')
);

/* ---------- OrderLine -----------------------------------------------
   Each line reserves a quantity of one product from one location.
   The UNIQUE constraint guarantees one line per product+location per
   order, which the ship / cancel procedures rely on.                    */
CREATE TABLE dbo.OrderLine
(
    OrderLineID  INT IDENTITY(1,1) NOT NULL,
    OrderID      INT            NOT NULL,
    ProductID    INT            NOT NULL,
    LocationID   INT            NOT NULL,
    Quantity     INT            NOT NULL,
    UnitPrice    DECIMAL(10,2)  NOT NULL,   -- price copied at order time
    CONSTRAINT PK_OrderLine PRIMARY KEY (OrderLineID),
    CONSTRAINT FK_OrderLine_Order FOREIGN KEY (OrderID) REFERENCES dbo.CustomerOrder (OrderID),
    CONSTRAINT FK_OrderLine_Stock FOREIGN KEY (ProductID, LocationID)
                                  REFERENCES dbo.Stock (ProductID, LocationID),
    CONSTRAINT UQ_OrderLine UNIQUE (OrderID, ProductID, LocationID),
    CONSTRAINT CK_OrderLine_Qty CHECK (Quantity > 0)
);
GO

/* ---------- Full-text index on product names (Session 09) ------------
   A normal index cannot find a word in the middle of a name, so
   LIKE '%drill%' scans every row. A full-text index maps each word to the
   rows that contain it; CONTAINS(Name, '"drill*"') uses it.
   KEY INDEX = the unique single-column index identifying each row.
   CHANGE_TRACKING AUTO = new and changed names are indexed in the
   background ("population").                                            */
IF NOT EXISTS (SELECT 1 FROM sys.fulltext_catalogs WHERE name = N'WarehouseFT')
    CREATE FULLTEXT CATALOG WarehouseFT;
GO
CREATE FULLTEXT INDEX ON dbo.Product (Name)
    KEY INDEX PK_Product ON WarehouseFT
    WITH CHANGE_TRACKING AUTO;
GO

PRINT 'Schema created.';
GO
