/* =====================================================================
   06_tests.sql  -  Tests for the report and the defense
   Each test prints PASS or FAIL. The tests that change data run inside a
   transaction that is rolled back, so the data is left exactly as it was.
   Tests 17 and 18 (two users at once) are manual: two SSMS windows.
   Test 19 (cancellation audit) is automatic again.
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

/* ---- Test 12: optimistic concurrency with ROWVERSION ------------------
   A count based on an old RowVer is refused (error 50017), because the
   row changed after it was read.                                        */
BEGIN TRANSACTION;
DECLARE @P INT, @L INT, @OldRv BINARY(8), @Qty INT;
SELECT TOP (1) @P = ProductID, @L = LocationID, @OldRv = RowVer, @Qty = QtyOnHand
FROM dbo.Stock WHERE QtyOnHand > QtyReserved + 5 ORDER BY ProductID;
-- someone else changes the row: RowVer changes
EXEC dbo.usp_ReceiveStock @ProductID = @P, @LocationID = @L, @Quantity = 1, @Reference = 'TEST', @StaffID = 2;
BEGIN TRY
    DECLARE @NewQty INT = @Qty + 3;
    EXEC dbo.usp_AdjustStock @ProductID = @P, @LocationID = @L, @NewQuantity = @NewQty,
         @Reason = 'Count', @StaffID = 2, @RowVersion = @OldRv;
    PRINT 'Test 12 FAIL: a count based on an old RowVer was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50017 PRINT 'Test 12 PASS: ' + ERROR_MESSAGE();
    ELSE PRINT 'Test 12 FAIL: ' + ERROR_MESSAGE();
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
GO

/* ---- Test 13: the application reads only through procedures ----------- */
IF DATABASE_PRINCIPAL_ID('warehouse_app') IS NULL
    PRINT 'Test 13 SKIPPED: run 05_security.sql first';
ELSE
BEGIN
    DECLARE @Rows TABLE (ProductID INT, SKU VARCHAR(20), Name NVARCHAR(100), Category NVARCHAR(50),
                         UnitPrice DECIMAL(10,2), ReorderLevel INT, OnHand INT, Reserved INT, Available INT);
    DECLARE @Direct NVARCHAR(400) = N'';
    EXECUTE AS USER = 'warehouse_app';
    BEGIN TRY
        DECLARE @x INT = (SELECT TOP (1) ProductID FROM dbo.Product);
        SET @Direct = N'direct SELECT allowed';
    END TRY
    BEGIN CATCH
        SET @Direct = ERROR_MESSAGE();
    END CATCH;
    INSERT INTO @Rows EXEC dbo.usp_GetProducts @Search = N'', @LowStockOnly = 0;
    REVERT;
    DECLARE @N INT = (SELECT COUNT(*) FROM @Rows);
    IF @Direct LIKE N'%denied%' AND @N > 0
        PRINT 'Test 13 PASS: direct SELECT denied, usp_GetProducts returns ' + CAST(@N AS VARCHAR(10)) + ' rows';
    ELSE
        PRINT 'Test 13 FAIL: ' + @Direct;
END;
GO

/* ---- Test 14: dynamic data masking -------------------------------------
   report_viewer (no UNMASK) sees masked e-mails, but a WHERE clause still
   works on the real value: masking is not encryption.                   */
IF DATABASE_PRINCIPAL_ID('report_viewer') IS NULL
    PRINT 'Test 14 SKIPPED: run 05_security.sql first';
ELSE
BEGIN
    DECLARE @Seen VARCHAR(100), @Found INT;
    EXECUTE AS USER = 'report_viewer';
    SELECT TOP (1) @Seen = Email FROM dbo.Customer ORDER BY CustomerID;
    SELECT @Found = COUNT(*) FROM dbo.Customer WHERE Email LIKE 'customer1@%';
    REVERT;
    IF @Seen LIKE '%XXXX%' PRINT 'Test 14 PASS: report_viewer sees ' + @Seen
                               + ' (yet a filter on the real value still finds ' + CAST(@Found AS VARCHAR(5)) + ' row)';
    ELSE PRINT 'Test 14 FAIL: e-mail not masked: ' + ISNULL(@Seen, 'NULL');
END;
GO

/* ---- Test 15: full-text search finds products by word prefix ---------- */
DECLARE @Found TABLE (ProductID INT, SKU VARCHAR(20), Name NVARCHAR(100), Category NVARCHAR(50),
                      UnitPrice DECIMAL(10,2), ReorderLevel INT, OnHand INT, Reserved INT, Available INT);
INSERT INTO @Found EXEC dbo.usp_GetProducts @Search = N'dril';
DECLARE @Hits INT = (SELECT COUNT(*) FROM @Found);
IF @Hits > 0 AND NOT EXISTS (SELECT 1 FROM @Found WHERE Name NOT LIKE N'%Drill%')
    PRINT 'Test 15 PASS: CONTAINS "dril*" found ' + CAST(@Hits AS VARCHAR(10)) + ' drills';
ELSE
    PRINT 'Test 15 FAIL: full-text search result is wrong (is population finished?)';
GO

/* ---- Test 16: the recovery model is FULL and a backup chain exists ---- */
IF (SELECT recovery_model_desc FROM sys.databases WHERE name = DB_NAME()) = 'FULL'
   AND EXISTS (SELECT 1 FROM msdb.dbo.backupset WHERE database_name = DB_NAME() AND type = 'D')
   AND EXISTS (SELECT 1 FROM msdb.dbo.backupset WHERE database_name = DB_NAME() AND type = 'L')
    PRINT 'Test 16 PASS: FULL recovery, full and log backups exist (07_backup_restore.sql)';
ELSE
    PRINT 'Test 16 FAIL: run 07_backup_restore.sql';
GO

/* ---- Test 17 (manual): opposite transfers do not deadlock --------------
   Two windows, each running 600 transfers of 1 unit, one A->B and the
   other B->A, on the same product (TRY...CATCH counting error 1205):

       WHILE @i < 600 BEGIN
           BEGIN TRY EXEC dbo.usp_TransferStock 25, 29, 82, 1, 2; END TRY
           BEGIN CATCH IF ERROR_NUMBER() = 1205 SET @deadlocks += 1; END CATCH;
           SET @i += 1;
       END;

   Measured on WarehouseDBCopy: before the fix 531 deadlocks in 1,500
   rounds; after locking both rows in LocationID order, 0 in 3,000.      */

/* ---- Test 18 (manual): two users want the last units -----------------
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
   (Clean up: EXEC dbo.usp_CancelOrder <the order id of window 1>, 2;)
   --------------------------------------------------------------------- */

/* ---- Test 19: a cancellation records who cancelled ------------------- */
BEGIN TRANSACTION;
DECLARE @OrderID INT = (SELECT TOP (1) OrderID FROM dbo.CustomerOrder WHERE Status = 'RESERVED');
DECLARE @By INT;
EXEC dbo.usp_CancelOrder @OrderID = @OrderID, @StaffID = 3;
SELECT @By = CancelledBy FROM dbo.CustomerOrder WHERE OrderID = @OrderID;
BEGIN TRY
    UPDATE dbo.CustomerOrder SET CancelledBy = 3 WHERE Status = 'SHIPPED';   -- must be refused
    PRINT 'Test 19 FAIL: a shipped order got a canceller';
END TRY
BEGIN CATCH
    IF @By = 3 PRINT 'Test 19 PASS: CancelledBy = staff 3; a shipped order cannot have a canceller';
    ELSE       PRINT 'Test 19 FAIL: CancelledBy was not recorded';
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
GO
