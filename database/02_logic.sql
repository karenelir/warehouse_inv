/* =====================================================================
   02_logic.sql  -  Function, trigger and stored procedures
   Every procedure that changes stock follows the same pattern:
       SET XACT_ABORT ON  +  BEGIN TRY / BEGIN TRAN ... COMMIT
       BEGIN CATCH -> ROLLBACK -> THROW (send the error to the caller)
   so a multi-step change is all-or-nothing.
   ===================================================================== */
USE WarehouseDB;
GO

/* ---------------------------------------------------------------------
   FUNCTION  fn_AvailableQty
   Units of a product that can still be promised to a customer,
   over all locations:  on hand - reserved.
   --------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION dbo.fn_AvailableQty (@ProductID INT)
RETURNS INT
AS
BEGIN
    RETURN
    (
        SELECT ISNULL(SUM(QtyOnHand - QtyReserved), 0)
        FROM dbo.Stock
        WHERE ProductID = @ProductID
    );
END;
GO

/* ---------------------------------------------------------------------
   TRIGGER  trg_StockMovement_ReadOnly
   The movement table is a history. Nobody may change or delete a row,
   not even by mistake from Management Studio.
   --------------------------------------------------------------------- */
CREATE OR ALTER TRIGGER dbo.trg_StockMovement_ReadOnly
ON dbo.StockMovement
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50001, 'Stock movements are a history: they cannot be updated or deleted.', 1;
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_ReceiveStock
   Goods arrive: add them to a location and write a RECEIVE movement.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_ReceiveStock
    @ProductID   INT,
    @LocationID  INT,
    @Quantity    INT,
    @Reference   VARCHAR(40),
    @StaffID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    IF @Quantity IS NULL OR @Quantity <= 0
        THROW 50010, 'Quantity must be greater than zero.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- UPDLOCK + HOLDLOCK: if the row does not exist yet, lock the "gap"
        -- so two users cannot both decide to INSERT the same stock row.
        UPDATE dbo.Stock WITH (UPDLOCK, HOLDLOCK)
        SET QtyOnHand = QtyOnHand + @Quantity
        WHERE ProductID = @ProductID AND LocationID = @LocationID;

        IF @@ROWCOUNT = 0
            INSERT INTO dbo.Stock (ProductID, LocationID, QtyOnHand)
            VALUES (@ProductID, @LocationID, @Quantity);

        INSERT INTO dbo.StockMovement (ProductID, MovementType, Quantity, ToLocationID, Reference, StaffID)
        VALUES (@ProductID, 'RECEIVE', @Quantity, @LocationID, @Reference, @StaffID);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_TransferStock
   Move units from one location to another. Three steps that must all
   succeed together: take out, put in, write the movement.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_TransferStock
    @ProductID      INT,
    @FromLocationID INT,
    @ToLocationID   INT,
    @Quantity       INT,
    @StaffID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    IF @Quantity IS NULL OR @Quantity <= 0
        THROW 50010, 'Quantity must be greater than zero.', 1;
    IF @FromLocationID = @ToLocationID
        THROW 50011, 'Source and destination locations must be different.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Step 0: deadlock prevention ("same order everywhere", Session 06).
        -- Without it, a transfer A->B and a transfer B->A running together
        -- each lock their source row and wait for the other's: error 1205
        -- (measured: 60 deadlocks in 600 rounds). Both rows are now locked
        -- first, always the lower LocationID first, so the second transfer
        -- simply waits. HOLDLOCK also locks the gap if the row is missing.
        DECLARE @FirstLoc  INT = CASE WHEN @FromLocationID < @ToLocationID THEN @FromLocationID ELSE @ToLocationID END;
        DECLARE @SecondLoc INT = CASE WHEN @FromLocationID < @ToLocationID THEN @ToLocationID ELSE @FromLocationID END;
        DECLARE @Locked INT;

        SELECT @Locked = QtyOnHand FROM dbo.Stock WITH (UPDLOCK, HOLDLOCK)
        WHERE ProductID = @ProductID AND LocationID = @FirstLoc;

        SELECT @Locked = QtyOnHand FROM dbo.Stock WITH (UPDLOCK, HOLDLOCK)
        WHERE ProductID = @ProductID AND LocationID = @SecondLoc;

        -- Step 1: take out. The check and the change are ONE statement, so
        -- two users cannot both take the same units. Reserved units cannot be moved.
        UPDATE dbo.Stock
        SET QtyOnHand = QtyOnHand - @Quantity
        WHERE ProductID = @ProductID
          AND LocationID = @FromLocationID
          AND QtyOnHand - QtyReserved >= @Quantity;

        IF @@ROWCOUNT = 0
            THROW 50012, 'Not enough available stock in the source location.', 1;

        -- Step 2: put in (update the row, or create it).
        UPDATE dbo.Stock WITH (UPDLOCK, HOLDLOCK)
        SET QtyOnHand = QtyOnHand + @Quantity
        WHERE ProductID = @ProductID AND LocationID = @ToLocationID;

        IF @@ROWCOUNT = 0
            INSERT INTO dbo.Stock (ProductID, LocationID, QtyOnHand)
            VALUES (@ProductID, @ToLocationID, @Quantity);

        -- Step 3: history.
        INSERT INTO dbo.StockMovement (ProductID, MovementType, Quantity, FromLocationID, ToLocationID, StaffID)
        VALUES (@ProductID, 'TRANSFER', @Quantity, @FromLocationID, @ToLocationID, @StaffID);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_AdjustStock
   After a physical count: staff types the quantity really on the shelf.
   The procedure computes the difference and records it as an ADJUST.

   Optimistic concurrency (ROWVERSION, Session 06 fix 3):
   the page sends the RowVer it showed next to the quantity. If someone
   changed that stock row in the meantime, RowVer is different, 0 rows are
   updated and the count is refused instead of silently overwriting the
   other change. @RowVersion NULL = no check (used by scripts).
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_AdjustStock
    @ProductID   INT,
    @LocationID  INT,
    @NewQuantity INT,
    @Reason      VARCHAR(40),
    @StaffID     INT,
    @RowVersion  BINARY(8) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    IF @NewQuantity IS NULL OR @NewQuantity < 0
        THROW 50013, 'The counted quantity cannot be negative.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @OldQuantity INT, @Reserved INT;

        -- UPDLOCK keeps the row locked until COMMIT, so the value we read
        -- cannot change before we write the new one.
        SELECT @OldQuantity = QtyOnHand, @Reserved = QtyReserved
        FROM dbo.Stock WITH (UPDLOCK)
        WHERE ProductID = @ProductID AND LocationID = @LocationID;

        IF @OldQuantity IS NULL
            THROW 50014, 'This product has no stock row in this location.', 1;
        IF @NewQuantity < @Reserved
            THROW 50015, 'The counted quantity is lower than what is reserved for orders.', 1;
        IF @NewQuantity = @OldQuantity
            THROW 50016, 'The counted quantity equals the current quantity: nothing to adjust.', 1;

        UPDATE dbo.Stock
        SET QtyOnHand = @NewQuantity
        WHERE ProductID = @ProductID AND LocationID = @LocationID
          AND (@RowVersion IS NULL OR RowVer = @RowVersion);

        IF @@ROWCOUNT = 0
            THROW 50017, 'This stock changed since you loaded it. Reload and count again.', 1;

        -- An increase is written as "To", a decrease as "From".
        INSERT INTO dbo.StockMovement (ProductID, MovementType, Quantity, FromLocationID, ToLocationID, Reference, StaffID)
        VALUES (@ProductID, 'ADJUST', ABS(@NewQuantity - @OldQuantity),
                CASE WHEN @NewQuantity < @OldQuantity THEN @LocationID END,
                CASE WHEN @NewQuantity > @OldQuantity THEN @LocationID END,
                @Reason, @StaffID);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_CreateOrder
   Creates an order with its lines and reserves the stock.
   @LinesJson example:
       [{"productId":12,"locationId":85,"quantity":3},
        {"productId":40,"locationId":81,"quantity":1}]
   If ONE line cannot be reserved, the whole order is rolled back.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_CreateOrder
    @CustomerID INT,
    @LinesJson  NVARCHAR(MAX),
    @StaffID INT,
    @OrderID    INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    -- Read the JSON into a table variable. Same product+location twice = one line.
    DECLARE @Lines TABLE
    (
        ProductID  INT NOT NULL,
        LocationID INT NOT NULL,
        Quantity   INT NOT NULL,
        PRIMARY KEY (ProductID, LocationID)
    );

    INSERT INTO @Lines (ProductID, LocationID, Quantity)
    SELECT productId, locationId, SUM(quantity)
    FROM OPENJSON(@LinesJson)
         WITH (productId INT, locationId INT, quantity INT)
    WHERE productId IS NOT NULL AND locationId IS NOT NULL AND quantity IS NOT NULL
    GROUP BY productId, locationId;

    DECLARE @LineCount INT = (SELECT COUNT(*) FROM @Lines);

    IF @LineCount = 0
        THROW 50020, 'An order needs at least one line.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE Quantity <= 0)
        THROW 50010, 'Quantity must be greater than zero.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Step 1: reserve. One UPDATE checks and reserves every line at once.
        -- A row is only updated if it still has enough AVAILABLE units, so two
        -- users ordering the last units at the same time cannot both succeed.
        UPDATE s
        SET s.QtyReserved = s.QtyReserved + l.Quantity
        FROM dbo.Stock AS s
        JOIN @Lines AS l
          ON l.ProductID = s.ProductID AND l.LocationID = s.LocationID
        WHERE s.QtyOnHand - s.QtyReserved >= l.Quantity;

        -- Fewer rows updated than lines asked = at least one line failed.
        IF @@ROWCOUNT <> @LineCount
            THROW 50021, 'Not enough available stock for at least one line. Nothing was reserved.', 1;

        -- Step 2: order header.
        INSERT INTO dbo.CustomerOrder (CustomerID, StaffID)
        VALUES (@CustomerID, @StaffID);

        SET @OrderID = SCOPE_IDENTITY();

        -- Step 3: order lines, with the price of today.
        INSERT INTO dbo.OrderLine (OrderID, ProductID, LocationID, Quantity, UnitPrice)
        SELECT @OrderID, l.ProductID, l.LocationID, l.Quantity, p.UnitPrice
        FROM @Lines AS l
        JOIN dbo.Product AS p ON p.ProductID = l.ProductID;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_ShipOrder
   The order leaves the warehouse: the reserved units become real PICKs.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_ShipOrder
    @OrderID     INT,
    @StaffID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Only a RESERVED order can be shipped. Doing the test inside the
        -- UPDATE means two users clicking "Ship" together: only one wins.
        UPDATE dbo.CustomerOrder
        SET Status = 'SHIPPED'
        WHERE OrderID = @OrderID AND Status = 'RESERVED';

        IF @@ROWCOUNT = 0
            THROW 50030, 'Order not found, or it is already shipped or cancelled.', 1;

        -- The units leave the shelf and are no longer reserved.
        UPDATE s
        SET s.QtyOnHand   = s.QtyOnHand   - ol.Quantity,
            s.QtyReserved = s.QtyReserved - ol.Quantity
        FROM dbo.Stock AS s
        JOIN dbo.OrderLine AS ol
          ON ol.ProductID = s.ProductID AND ol.LocationID = s.LocationID
        WHERE ol.OrderID = @OrderID;

        INSERT INTO dbo.StockMovement (ProductID, MovementType, Quantity, FromLocationID, Reference, StaffID)
        SELECT ProductID, 'PICK', Quantity, LocationID, CONCAT('ORDER-', @OrderID), @StaffID
        FROM dbo.OrderLine
        WHERE OrderID = @OrderID;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_CancelOrder
   Releases the reservation. No movement: nothing physically moved, so the
   person who cancelled is recorded on the order itself (CancelledBy).
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_CancelOrder
    @OrderID INT,
    @StaffID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- explicit: the default, chosen on purpose

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.CustomerOrder
        SET Status = 'CANCELLED',
            CancelledBy = @StaffID
        WHERE OrderID = @OrderID AND Status = 'RESERVED';

        IF @@ROWCOUNT = 0
            THROW 50030, 'Order not found, or it is already shipped or cancelled.', 1;

        UPDATE s
        SET s.QtyReserved = s.QtyReserved - ol.Quantity
        FROM dbo.Stock AS s
        JOIN dbo.OrderLine AS ol
          ON ol.ProductID = s.ProductID AND ol.LocationID = s.LocationID
        WHERE ol.OrderID = @OrderID;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* =====================================================================
   SIGN-IN
   ===================================================================== */

/* ---------------------------------------------------------------------
   FUNCTION  fn_HashPassword
   Returns SHA2-256 of (salt + password): 32 bytes.
   A hash cannot be turned back into the password. The salt makes two
   people with the same password get two different hashes.
   --------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION dbo.fn_HashPassword (@Password NVARCHAR(100), @Salt VARBINARY(16))
RETURNS VARBINARY(32)
AS
BEGIN
    RETURN HASHBYTES('SHA2_256', @Salt + CAST(@Password AS VARBINARY(200)));
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_SetStaffPassword   (administrators only)
   Creates a new random salt and stores the hash of the new password.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_SetStaffPassword
    @Username    VARCHAR(30),
    @NewPassword NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;

    IF @NewPassword IS NULL OR LEN(@NewPassword) < 8
        THROW 50040, 'The password must have at least 8 characters.', 1;

    DECLARE @Salt VARBINARY(16) = CRYPT_GEN_RANDOM(16);   -- 16 random bytes

    UPDATE dbo.Staff
    SET PasswordSalt = @Salt,
        PasswordHash = dbo.fn_HashPassword(@NewPassword, @Salt)
    WHERE Username = @Username;

    IF @@ROWCOUNT = 0
        THROW 50041, 'Unknown username.', 1;
END;
GO

/* ---------------------------------------------------------------------
   PROCEDURE  usp_Login
   Returns one row (StaffID, FullName) if the username and password are
   correct, and no row otherwise. The typed password is hashed with the
   salt of that user and compared with the stored hash.
   The application has no right to read the Staff password columns: this
   procedure is its only way to check a password.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_Login
    @Username VARCHAR(30),
    @Password NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT StaffID, FullName
    FROM dbo.Staff
    WHERE Username = @Username
      AND IsActive = 1
      AND PasswordHash = dbo.fn_HashPassword(@Password, PasswordSalt);
END;
GO

/* =====================================================================
   READ PROCEDURES
   The application reads only through these procedures (Session 10:
   "the app runs procedures only"). Its login has EXECUTE on them and no
   SELECT on any table; ownership chaining lets each procedure read the
   tables it needs, and nothing else.
   ===================================================================== */

/* ---------------------------------------------------------------------
   usp_GetProducts: product list with stock totals.
   Name search uses the FULL-TEXT index (Session 09): CONTAINS finds the
   word prefix "drill*" through an index, where LIKE '%drill%' had to
   scan every row (non-sargable). SKU search stays a LIKE 'prefix%',
   which can seek. Two branches, because CONTAINS refuses an empty term.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_GetProducts
    @Search       NVARCHAR(100) = N'',
    @LowStockOnly BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF @Search IS NULL OR LTRIM(@Search) = N''
    BEGIN
        SELECT TOP (200)
               p.ProductID, p.SKU, p.Name, c.Name AS Category, p.UnitPrice, p.ReorderLevel,
               ISNULL(s.OnHand, 0) AS OnHand, ISNULL(s.Reserved, 0) AS Reserved,
               dbo.fn_AvailableQty(p.ProductID) AS Available
        FROM dbo.Product AS p
        JOIN dbo.Category AS c ON c.CategoryID = p.CategoryID
        LEFT JOIN (SELECT ProductID, SUM(QtyOnHand) AS OnHand, SUM(QtyReserved) AS Reserved
                   FROM dbo.Stock GROUP BY ProductID) AS s ON s.ProductID = p.ProductID
        WHERE p.IsActive = 1
          AND (@LowStockOnly = 0 OR dbo.fn_AvailableQty(p.ProductID) < p.ReorderLevel)
        ORDER BY p.SKU;
        RETURN;
    END;

    -- "drill" becomes the prefix term "drill*"; double quotes are removed
    -- so the user's text can never change the full-text query syntax.
    DECLARE @Term NVARCHAR(210) = N'"' + REPLACE(LTRIM(RTRIM(@Search)), N'"', N'') + N'*"';

    SELECT TOP (200)
           p.ProductID, p.SKU, p.Name, c.Name AS Category, p.UnitPrice, p.ReorderLevel,
           ISNULL(s.OnHand, 0) AS OnHand, ISNULL(s.Reserved, 0) AS Reserved,
           dbo.fn_AvailableQty(p.ProductID) AS Available
    FROM dbo.Product AS p
    JOIN dbo.Category AS c ON c.CategoryID = p.CategoryID
    LEFT JOIN (SELECT ProductID, SUM(QtyOnHand) AS OnHand, SUM(QtyReserved) AS Reserved
               FROM dbo.Stock GROUP BY ProductID) AS s ON s.ProductID = p.ProductID
    WHERE p.IsActive = 1
      AND (CONTAINS(p.Name, @Term) OR p.SKU LIKE @Search + N'%')
      AND (@LowStockOnly = 0 OR dbo.fn_AvailableQty(p.ProductID) < p.ReorderLevel)
    ORDER BY p.SKU;
END;
GO

/* usp_GetStockOfProduct: stock per location, with the RowVer the page
   sends back when adjusting (optimistic concurrency). */
CREATE OR ALTER PROCEDURE dbo.usp_GetStockOfProduct
    @ProductID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT s.ProductID, s.LocationID, l.Code,
           s.QtyOnHand, s.QtyReserved, s.QtyOnHand - s.QtyReserved AS Available,
           s.RowVer
    FROM dbo.Stock AS s
    JOIN dbo.Location AS l ON l.LocationID = s.LocationID
    WHERE s.ProductID = @ProductID
    ORDER BY l.Code;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_GetLocations
AS
BEGIN
    SET NOCOUNT ON;
    SELECT LocationID, Code, Zone FROM dbo.Location ORDER BY Code;
END;
GO

/* ---------------------------------------------------------------------
   usp_GetMovements: KEY QUERY Q1, the 50 newest movements, optionally of
   one product and/or one type. The optional filters are written as
   (@p IS NULL OR col = @p). Such a "catch-all" WHERE normally gets one
   plan for every case, which cannot seek. OPTION (RECOMPILE) builds the
   plan with the actual values, so the product case still uses an Index
   Seek on IX_StockMovement_Product_Date.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_GetMovements
    @ProductID INT = NULL,
    @Type      VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (50)
           m.MovementID, m.MovementDate, m.MovementType, m.Quantity,
           p.SKU, p.Name, lf.Code AS FromLocation, lt.Code AS ToLocation,
           m.Reference, st.FullName
    FROM dbo.StockMovement AS m
    JOIN dbo.Product AS p ON p.ProductID = m.ProductID
    JOIN dbo.Staff AS st ON st.StaffID = m.StaffID
    LEFT JOIN dbo.Location AS lf ON lf.LocationID = m.FromLocationID
    LEFT JOIN dbo.Location AS lt ON lt.LocationID = m.ToLocationID
    WHERE (@ProductID IS NULL OR m.ProductID = @ProductID)
      AND (@Type IS NULL OR m.MovementType = @Type)
    ORDER BY m.MovementDate DESC
    OPTION (RECOMPILE);
END;
GO

/* usp_GetMovementSummary: KEY QUERY Q2, totals per type for the last @Days days. */
CREATE OR ALTER PROCEDURE dbo.usp_GetMovementSummary
    @Days INT = 30
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.MovementType, COUNT(*) AS Movements, SUM(m.Quantity) AS Units
    FROM dbo.StockMovement AS m
    WHERE m.MovementDate >= DATEADD(DAY, -@Days, SYSDATETIME())
    GROUP BY m.MovementType
    ORDER BY m.MovementType;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_GetCustomers
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CustomerID, Name FROM dbo.Customer ORDER BY CustomerID;
END;
GO

/* usp_GetOrders: the 100 newest orders, optionally of one status. */
CREATE OR ALTER PROCEDURE dbo.usp_GetOrders
    @Status VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (100)
           o.OrderID, o.OrderDate, o.Status, c.Name, st.FullName,
           t.LineCount, t.Total, cb.FullName AS CancelledBy
    FROM dbo.CustomerOrder AS o
    JOIN dbo.Customer AS c ON c.CustomerID = o.CustomerID
    JOIN dbo.Staff AS st ON st.StaffID = o.StaffID
    LEFT JOIN dbo.Staff AS cb ON cb.StaffID = o.CancelledBy   -- NULL unless cancelled
    CROSS APPLY (SELECT COUNT(*) AS LineCount,
                        ISNULL(SUM(ol.Quantity * ol.UnitPrice), 0) AS Total
                 FROM dbo.OrderLine AS ol
                 WHERE ol.OrderID = o.OrderID) AS t
    WHERE (@Status IS NULL OR o.Status = @Status)
    ORDER BY o.OrderDate DESC, o.OrderID DESC
    OPTION (RECOMPILE);
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_GetOrderLines
    @OrderID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.SKU, p.Name, l.Code, ol.Quantity, ol.UnitPrice
    FROM dbo.OrderLine AS ol
    JOIN dbo.Product  AS p ON p.ProductID  = ol.ProductID
    JOIN dbo.Location AS l ON l.LocationID = ol.LocationID
    WHERE ol.OrderID = @OrderID
    ORDER BY p.SKU;
END;
GO

PRINT 'Functions, trigger and procedures created.';
GO
