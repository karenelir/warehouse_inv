/* =====================================================================
   06_tests.sql  -  Tests for the report and the defense
   Each test prints PASS or FAIL. The tests that change data run inside a
   transaction that is rolled back, so the data is left exactly as it was.
   Test 12 (two users at once) is manual: two SSMS windows.
   ===================================================================== */
USE WarehouseDB;
GO
SET NOCOUNT ON;

/* ---- Test 1: the stock equals the sum of the movement history ------- */
IF EXISTS (
    SELECT 1
    FROM dbo.Stock AS s
    FULL JOIN (
        SELECT ProductID, LocationID, SUM(Qty) AS Net
        FROM (
            SELECT ProductID, ToLocationID   AS LocationID,  Quantity AS Qty
            FROM dbo.StockMovement WHERE ToLocationID IS NOT NULL
            UNION ALL
            SELECT ProductID, FromLocationID AS LocationID, -Quantity AS Qty
            FROM dbo.StockMovement WHERE FromLocationID IS NOT NULL
        ) AS x
        GROUP BY ProductID, LocationID
    ) AS h ON h.ProductID = s.ProductID AND h.LocationID = s.LocationID
    WHERE ISNULL(s.QtyOnHand, 0) <> ISNULL(h.Net, 0)
)
    PRINT 'Test 1 FAIL: stock and movement history disagree';
ELSE
    PRINT 'Test 1 PASS: stock = sum of movements for every product/location';
GO

/* ---- Test 2: the trigger blocks UPDATE and DELETE on the history ---- */
BEGIN TRY
    DELETE FROM dbo.StockMovement WHERE MovementID = 1;
    PRINT 'Test 2 FAIL: delete was allowed';
END TRY
BEGIN CATCH
    PRINT 'Test 2 PASS: ' + ERROR_MESSAGE();
END CATCH;
GO

/* ---- Test 3: an order that asks too much reserves NOTHING ----------- */
BEGIN TRANSACTION;
DECLARE @P1 INT, @L1 INT, @P2 INT, @L2 INT, @Before INT, @After INT, @OrderID INT, @Json NVARCHAR(MAX);

-- line 1 is fine (1 unit), line 2 asks for 1,000,000 units
SELECT TOP (1) @P1 = ProductID, @L1 = LocationID FROM dbo.Stock WHERE QtyOnHand - QtyReserved >= 5 ORDER BY ProductID;
SELECT TOP (1) @P2 = ProductID, @L2 = LocationID FROM dbo.Stock WHERE ProductID > @P1 ORDER BY ProductID;
SELECT @Before = QtyReserved FROM dbo.Stock WHERE ProductID = @P1 AND LocationID = @L1;

SET @Json = CONCAT('[{"productId":', @P1, ',"locationId":', @L1, ',"quantity":1},',
                    '{"productId":', @P2, ',"locationId":', @L2, ',"quantity":1000000}]');
BEGIN TRY
    EXEC dbo.usp_CreateOrder @CustomerID = 1, @LinesJson = @Json, @StaffID = 2, @OrderID = @OrderID OUTPUT;
    PRINT 'Test 3 FAIL: order was accepted';
END TRY
BEGIN CATCH
    SELECT @After = QtyReserved FROM dbo.Stock WHERE ProductID = @P1 AND LocationID = @L1;
    IF @After = @Before PRINT 'Test 3 PASS: ' + ERROR_MESSAGE();
    ELSE                PRINT 'Test 3 FAIL: line 1 stayed reserved';
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
GO

/* ---- Test 4: an order cannot be shipped twice ----------------------- */
BEGIN TRANSACTION;
DECLARE @OrderID INT = (SELECT TOP (1) OrderID FROM dbo.CustomerOrder WHERE Status = 'RESERVED');
BEGIN TRY
    EXEC dbo.usp_ShipOrder @OrderID = @OrderID, @StaffID = 2;
    EXEC dbo.usp_ShipOrder @OrderID = @OrderID, @StaffID = 2;
    PRINT 'Test 4 FAIL: shipped twice';
END TRY
BEGIN CATCH
    PRINT 'Test 4 PASS: ' + ERROR_MESSAGE();
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
GO

/* ---- Test 5: reserved units cannot be transferred away -------------- */
BEGIN TRANSACTION;
DECLARE @P INT, @L INT, @L2 INT, @Qty INT;
SELECT TOP (1) @P = ProductID, @L = LocationID, @Qty = QtyOnHand
FROM dbo.Stock WHERE QtyReserved > 0;
SELECT TOP (1) @L2 = LocationID FROM dbo.Location WHERE LocationID <> @L;
BEGIN TRY
    EXEC dbo.usp_TransferStock @ProductID = @P, @FromLocationID = @L, @ToLocationID = @L2,
                               @Quantity = @Qty, @StaffID = 2;   -- everything on the shelf
    PRINT 'Test 5 FAIL: reserved units were moved';
END TRY
BEGIN CATCH
    PRINT 'Test 5 PASS: ' + ERROR_MESSAGE();
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
GO

/* ---- Test 6: the CHECK constraint refuses negative stock ------------ */
BEGIN TRY
    UPDATE TOP (1) dbo.Stock SET QtyOnHand = -1;
    PRINT 'Test 6 FAIL: negative stock was stored';
END TRY
BEGIN CATCH
    PRINT 'Test 6 PASS: ' + ERROR_MESSAGE();
END CATCH;
GO

/* ---- Tests 7-10: sign-in (a temporary account, rolled back) ---------- */
BEGIN TRANSACTION;
DECLARE @Result TABLE (StaffID INT, FullName NVARCHAR(50));

INSERT INTO dbo.Staff (Username, FullName) VALUES ('test_user', N'Test User');
EXEC dbo.usp_SetStaffPassword @Username = 'test_user', @NewPassword = N'Correct#Horse1';

-- 7: the right password returns the user
INSERT INTO @Result EXEC dbo.usp_Login @Username = 'test_user', @Password = N'Correct#Horse1';
IF (SELECT COUNT(*) FROM @Result) = 1 PRINT 'Test 7 PASS: correct password accepted';
ELSE                                  PRINT 'Test 7 FAIL: correct password refused';
DELETE FROM @Result;

-- 8: a wrong password returns nothing
INSERT INTO @Result EXEC dbo.usp_Login @Username = 'test_user', @Password = N'wrong';
IF (SELECT COUNT(*) FROM @Result) = 0 PRINT 'Test 8 PASS: wrong password refused';
ELSE                                  PRINT 'Test 8 FAIL: wrong password accepted';

-- 9: the classic injection text is just a wrong password / unknown user
INSERT INTO @Result EXEC dbo.usp_Login @Username = ''' OR 1=1 --', @Password = N''' OR ''1''=''1';
IF (SELECT COUNT(*) FROM @Result) = 0 PRINT 'Test 9 PASS: SQL injection text refused';
ELSE                                  PRINT 'Test 9 FAIL: SQL injection text accepted';

-- 10: an inactive account cannot sign in, even with the right password
UPDATE dbo.Staff SET IsActive = 0 WHERE Username = 'test_user';
INSERT INTO @Result EXEC dbo.usp_Login @Username = 'test_user', @Password = N'Correct#Horse1';
IF (SELECT COUNT(*) FROM @Result) = 0 PRINT 'Test 10 PASS: inactive account refused';
ELSE                                  PRINT 'Test 10 FAIL: inactive account accepted';

ROLLBACK TRANSACTION;
GO

/* ---- Test 11: the application login cannot read the password hashes -- */
IF DATABASE_PRINCIPAL_ID('warehouse_app') IS NULL
    PRINT 'Test 11 SKIPPED: run 05_security.sql first';
ELSE
BEGIN
    EXECUTE AS USER = 'warehouse_app';     -- act as the application
    BEGIN TRY
        DECLARE @Hash VARBINARY(32) = (SELECT TOP (1) PasswordHash FROM dbo.Staff);
        REVERT;
        PRINT 'Test 11 FAIL: the application can read password hashes';
    END TRY
    BEGIN CATCH
        REVERT;                            -- back to our own account
        PRINT 'Test 11 PASS: ' + ERROR_MESSAGE();
    END CATCH;
END;
GO

/* ---- Test 12 (manual): two users want the last units -----------------
   Pick a stock row and note its available quantity, e.g. 30 available
   for product 42 in location 95:

       SELECT * FROM dbo.Stock WHERE ProductID = 42;

   WINDOW 1                                 WINDOW 2
   --------                                 --------
   BEGIN TRAN;
   DECLARE @id INT;
   EXEC dbo.usp_CreateOrder 1,
     N'[{"productId":42,"locationId":95,
         "quantity":30}]', 2,
     @id OUTPUT;
   -- do NOT commit yet
                                            DECLARE @id INT;
                                            EXEC dbo.usp_CreateOrder 2,
                                              N'[{"productId":42,"locationId":95,
                                                  "quantity":30}]', 3,
                                              @id OUTPUT;
                                            -- waits: the row is locked by window 1
   COMMIT;
                                            -- now fails with error 50021:
                                            -- "Not enough available stock..."

   Window 2 had to wait for the lock, then re-checked the quantity and was
   refused. The 30 units were sold once, not twice.
   (Clean up: EXEC dbo.usp_CancelOrder <the order id of window 1>;)
   --------------------------------------------------------------------- */
