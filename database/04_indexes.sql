/* =====================================================================
   04_indexes.sql  -  Performance on the large table (StockMovement)
   The application runs two key queries on StockMovement:

     Q1  Movement history of ONE product, newest first   (Movements page)
     Q2  Totals per movement type for the last 30 days   (Dashboard)

   Without an index both must read the whole table (Clustered Index Scan).
   HOW TO DEMO:  in SSMS turn on "Include Actual Execution Plan" (Ctrl+M),
   run section A (before), then section B (create), then section A again.
   ===================================================================== */
USE WarehouseDB;
GO

/* ---------- B. The indexes ------------------------------------------ */

-- Q1: equality on ProductID, then rows already sorted by date (DESC), so
-- TOP 50 reads only the first 50 entries: Index Seek, no Sort operator.
-- INCLUDE = the other columns the query shows, so no Key Lookup is needed
-- (a "covering" index).
DROP INDEX IF EXISTS IX_StockMovement_Product_Date ON dbo.StockMovement;
CREATE NONCLUSTERED INDEX IX_StockMovement_Product_Date
ON dbo.StockMovement (ProductID, MovementDate DESC)
INCLUDE (MovementType, Quantity, FromLocationID, ToLocationID, Reference, PerformedBy);

-- Q2: range on MovementDate. Only the last 30 days are read, and the two
-- columns needed for the totals are included.
DROP INDEX IF EXISTS IX_StockMovement_Date ON dbo.StockMovement;
CREATE NONCLUSTERED INDEX IX_StockMovement_Date
ON dbo.StockMovement (MovementDate)
INCLUDE (MovementType, Quantity);

-- Orders page: the newest orders first, filtered by status.
DROP INDEX IF EXISTS IX_CustomerOrder_Status_Date ON dbo.CustomerOrder;
CREATE NONCLUSTERED INDEX IX_CustomerOrder_Status_Date
ON dbo.CustomerOrder (Status, OrderDate DESC);

-- Foreign key used to join an order to its lines is already covered by
-- UQ_OrderLine (OrderID, ProductID, LocationID).
GO

PRINT 'Indexes created.';
GO

/* ---------- A. The two key queries (run before and after) ------------
   To see the "before" numbers, drop the indexes first:
       DROP INDEX IX_StockMovement_Product_Date ON dbo.StockMovement;
       DROP INDEX IX_StockMovement_Date         ON dbo.StockMovement;
   --------------------------------------------------------------------- */
SET STATISTICS IO ON;
SET STATISTICS TIME ON;
GO

-- Q1: history of one product
DECLARE @ProductID INT = 42;

SELECT TOP (50)
       m.MovementID, m.MovementDate, m.MovementType, m.Quantity,
       m.FromLocationID, m.ToLocationID, m.Reference, m.PerformedBy
FROM dbo.StockMovement AS m
WHERE m.ProductID = @ProductID
ORDER BY m.MovementDate DESC;
GO

-- Q2: totals per type, last 30 days
DECLARE @Since DATETIME2(0) = DATEADD(DAY, -30, SYSDATETIME());

SELECT m.MovementType, COUNT(*) AS Movements, SUM(m.Quantity) AS Units
FROM dbo.StockMovement AS m
WHERE m.MovementDate >= @Since
GROUP BY m.MovementType;
GO

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
GO
