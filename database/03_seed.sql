/* =====================================================================
   03_seed.sql  -  Test data
     8 categories, 7 staff, 500 products, 200 locations, 200 customers,
     300,000+ stock movements (the large table), ~2,000 stock rows,
     40 customer orders created through the real procedures.
   The stock levels are COMPUTED from the movements, so the history and
   the current stock always agree (see test 1 in 06_tests.sql).
   Takes about 10-20 seconds.
   ===================================================================== */
USE WarehouseDB;
GO
SET NOCOUNT ON;

IF EXISTS (SELECT 1 FROM dbo.Product)
BEGIN
    RAISERROR('Data already present. Re-run 01_schema.sql and 02_logic.sql first.', 16, 1);
    SET NOEXEC ON;   -- skip the rest of the script
END;
GO

/* ---------- Categories ---------------------------------------------- */
INSERT INTO dbo.Category (Name)
VALUES ('Electronics'), ('Tools'), ('Kitchen'), ('Office'),
       ('Garden'), ('Sports'), ('Toys'), ('Automotive');

/* ---------- Staff ----------------------------------------------------
   StaffID 1 is a technical account used for opening balances; it is not
   active, so nobody can sign in with it. The six others get their
   password in 05_security.sql. No password is written in this file.     */
INSERT INTO dbo.Staff (Username, FullName, IsActive)
VALUES ('system', N'System', 0),
       ('maya',  N'Maya Haddad', 1), ('karim', N'Karim Saad', 1), ('lea',  N'Lea Khoury', 1),
       ('omar',  N'Omar Nassar', 1), ('nour',  N'Nour Aoun', 1),  ('sami', N'Sami Daher', 1);

/* ---------- A list of numbers 1..300000 (used to generate rows) ------ */
CREATE TABLE #Numbers (n INT NOT NULL PRIMARY KEY);

INSERT INTO #Numbers (n)
SELECT TOP (300000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;

/* ---------- 500 products -------------------------------------------- */
INSERT INTO dbo.Product (SKU, Name, CategoryID, UnitPrice, ReorderLevel)
SELECT
    CONCAT('SKU-', RIGHT(CONCAT('00000', n), 5)),
    CONCAT(CHOOSE(n % 10 + 1, 'Compact', 'Heavy-Duty', 'Wireless', 'Classic', 'Premium',
                              'Portable', 'Smart', 'Eco', 'Pro', 'Mini'),
           ' ',
           CHOOSE(n % 8 + 1,  'Speaker', 'Drill', 'Blender', 'Stapler',
                              'Hose', 'Dumbbell', 'Puzzle', 'Jack'),
           ' ', n),
    n % 8 + 1,                                  -- category matches the noun
    CAST(5 + (n * 37) % 495 AS DECIMAL(10,2)),  -- 5.00 .. 499.00
    10 + (n * 13) % 40                          -- 10 .. 49
FROM #Numbers
WHERE n <= 500
ORDER BY n;

/* ---------- 200 locations: 5 zones x 8 aisles x 5 shelves ------------ */
INSERT INTO dbo.Location (Code, Zone)
SELECT
    CONCAT(z.Zone, '-', RIGHT(CONCAT('0', a.n), 2), '-', RIGHT(CONCAT('0', s.n), 2)),
    z.Zone
FROM (VALUES ('A'), ('B'), ('C'), ('D'), ('E')) AS z (Zone)
CROSS JOIN #Numbers AS a
CROSS JOIN #Numbers AS s
WHERE a.n <= 8 AND s.n <= 5
ORDER BY z.Zone, a.n, s.n;

/* ---------- 200 customers ------------------------------------------- */
INSERT INTO dbo.Customer (Name, Email)
SELECT CONCAT('Customer ', n), CONCAT('customer', n, '@example.com')
FROM #Numbers
WHERE n <= 200
ORDER BY n;

/* ---------- 300,000 random movements, prepared in a temp table -------
   Each product "lives" in 4 home locations (slot 0..3):
       LocationID = (ProductID * 7 + slot * 53) % 200 + 1
   Mix: 11% RECEIVE (big quantities), 74% PICK (small quantities),
   10% TRANSFER, 5% ADJUST, over 2 years. Units in ~ units out, so some
   products end up low on stock, like in a real warehouse.               */
CREATE TABLE #Raw
(
    n         INT NOT NULL PRIMARY KEY,
    ProductID INT NOT NULL,
    Slot      INT NOT NULL,   -- 0..3
    Slot2     INT NOT NULL,   -- a different slot (for transfers)
    TypeRoll  INT NOT NULL,   -- 0..99
    QtyRoll   INT NOT NULL,   -- 0..9999
    SecondsAgo INT NOT NULL
);

-- NEWID() gives a new random value on every row; we store the results so
-- each value is used consistently afterwards.
INSERT INTO #Raw (n, ProductID, Slot, Slot2, TypeRoll, QtyRoll, SecondsAgo)
SELECT n,
       r1 % 500 + 1,
       r2 % 4,
       (r2 % 4 + 1 + r3 % 3) % 4,
       r4 % 100,
       r5 % 10000,
       r6 % 63072000 + 3600                -- between 1 hour and 2 years ago
FROM (
    SELECT n,
           ABS(CHECKSUM(NEWID())) AS r1, ABS(CHECKSUM(NEWID())) AS r2,
           ABS(CHECKSUM(NEWID())) AS r3, ABS(CHECKSUM(NEWID())) AS r4,
           ABS(CHECKSUM(NEWID())) AS r5, ABS(CHECKSUM(NEWID())) AS r6
    FROM #Numbers
) AS x;

CREATE TABLE #Move
(
    ProductID      INT NOT NULL,
    MovementType   VARCHAR(10) NOT NULL,
    Quantity       INT NOT NULL,
    FromLocationID INT NULL,
    ToLocationID   INT NULL,
    MovementDate   DATETIME2(0) NOT NULL,
    Reference      VARCHAR(40) NULL,
    StaffID        INT NOT NULL
);

INSERT INTO #Move (ProductID, MovementType, Quantity, FromLocationID, ToLocationID,
                   MovementDate, Reference, StaffID)
SELECT
    r.ProductID,
    t.MovementType,
    CASE t.MovementType WHEN 'RECEIVE'  THEN 20 + r.QtyRoll % 101   -- 20..120
                        WHEN 'PICK'     THEN 1  + r.QtyRoll % 20    -- 1..20
                        WHEN 'TRANSFER' THEN 1  + r.QtyRoll % 15    -- 1..15
                        ELSE                 1  + r.QtyRoll % 5 END,-- 1..5
    CASE WHEN t.MovementType IN ('PICK', 'TRANSFER')
           OR (t.MovementType = 'ADJUST' AND r.QtyRoll % 2 = 0)
         THEN (r.ProductID * 7 + r.Slot * 53) % 200 + 1 END,
    CASE WHEN t.MovementType = 'RECEIVE'
           OR (t.MovementType = 'ADJUST' AND r.QtyRoll % 2 = 1)
         THEN (r.ProductID * 7 + r.Slot * 53) % 200 + 1
         WHEN t.MovementType = 'TRANSFER'
         THEN (r.ProductID * 7 + r.Slot2 * 53) % 200 + 1 END,
    DATEADD(SECOND, -r.SecondsAgo, SYSDATETIME()),
    CASE t.MovementType WHEN 'RECEIVE' THEN CONCAT('PO-', 10000 + r.n % 9000)
                        WHEN 'PICK'    THEN CONCAT('SO-', 50000 + r.n % 40000)
                        WHEN 'ADJUST'  THEN 'Cycle count' END,
    r.n % 6 + 2                         -- staff 2..7 (1 is the System account)
FROM #Raw AS r
CROSS APPLY (SELECT CASE WHEN r.TypeRoll < 11 THEN 'RECEIVE'
                         WHEN r.TypeRoll < 85 THEN 'PICK'
                         WHEN r.TypeRoll < 95 THEN 'TRANSFER'
                         ELSE 'ADJUST' END AS MovementType) AS t;

/* ---------- Net quantity per product + location ----------------------
   "To" adds, "From" removes. Random data can give a negative result for
   a shelf; we fix it with an opening-balance ADJUST dated before all the
   other movements, so the history stays believable.                     */
CREATE TABLE #Net (ProductID INT NOT NULL, LocationID INT NOT NULL, Net INT NOT NULL,
                   PRIMARY KEY (ProductID, LocationID));

INSERT INTO #Net (ProductID, LocationID, Net)
SELECT ProductID, LocationID, SUM(Qty)
FROM (
    SELECT ProductID, ToLocationID   AS LocationID,  Quantity AS Qty FROM #Move WHERE ToLocationID   IS NOT NULL
    UNION ALL
    SELECT ProductID, FromLocationID AS LocationID, -Quantity AS Qty FROM #Move WHERE FromLocationID IS NOT NULL
) AS x
GROUP BY ProductID, LocationID;

INSERT INTO #Move (ProductID, MovementType, Quantity, FromLocationID, ToLocationID,
                   MovementDate, Reference, StaffID)
SELECT ProductID, 'ADJUST', -Net, NULL, LocationID,
       DATEADD(DAY, -731, SYSDATETIME()), 'Opening balance', 1
FROM #Net
WHERE Net < 0;

UPDATE #Net SET Net = 0 WHERE Net < 0;

/* ---------- Load the real tables ------------------------------------ */
-- Inserted in date order, so MovementID grows with time like in real life.
INSERT INTO dbo.StockMovement (ProductID, MovementType, Quantity, FromLocationID, ToLocationID,
                               MovementDate, Reference, StaffID)
SELECT ProductID, MovementType, Quantity, FromLocationID, ToLocationID,
       MovementDate, Reference, StaffID
FROM #Move
ORDER BY MovementDate;

INSERT INTO dbo.Stock (ProductID, LocationID, QtyOnHand)
SELECT ProductID, LocationID, Net
FROM #Net;

DROP TABLE #Numbers, #Raw, #Move, #Net;
GO

/* ---------- 40 customer orders, through the real procedures ----------
   Each order takes 2 units from one random stock row that has enough.
   Then: orders 1-25 are shipped, 26-30 cancelled, 31-40 stay RESERVED.  */
DECLARE @i INT = 1, @OrderID INT, @CustomerID INT, @Json NVARCHAR(MAX);

WHILE @i <= 40
BEGIN
    SELECT TOP (1) @Json = CONCAT('[{"productId":', ProductID,
                                  ',"locationId":', LocationID, ',"quantity":2}]')
    FROM dbo.Stock
    WHERE QtyOnHand - QtyReserved >= 10
    ORDER BY NEWID();

    SET @CustomerID = ABS(CHECKSUM(NEWID())) % 200 + 1;

    EXEC dbo.usp_CreateOrder @CustomerID = @CustomerID, @LinesJson = @Json,
                             @StaffID = 2, @OrderID = @OrderID OUTPUT;

    IF @i <= 25      EXEC dbo.usp_ShipOrder   @OrderID = @OrderID, @StaffID = 3;
    ELSE IF @i <= 30 EXEC dbo.usp_CancelOrder @OrderID = @OrderID, @StaffID = 4;

    SET @i += 1;
END;
GO

SET NOEXEC OFF;
GO

SELECT 'StockMovement' AS TableName, COUNT(*) AS [Rows] FROM dbo.StockMovement
UNION ALL SELECT 'Stock',         COUNT(*) FROM dbo.Stock
UNION ALL SELECT 'Product',       COUNT(*) FROM dbo.Product
UNION ALL SELECT 'Location',      COUNT(*) FROM dbo.Location
UNION ALL SELECT 'Customer',      COUNT(*) FROM dbo.Customer
UNION ALL SELECT 'CustomerOrder', COUNT(*) FROM dbo.CustomerOrder;
GO
