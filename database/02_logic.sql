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

    IF @Quantity IS NULL OR @Quantity <= 0
        THROW 50010, 'Quantity must be greater than zero.', 1;
    IF @FromLocationID = @ToLocationID
        THROW 50011, 'Source and destination locations must be different.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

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
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_AdjustStock
    @ProductID   INT,
    @LocationID  INT,
    @NewQuantity INT,
    @Reason      VARCHAR(40),
    @StaffID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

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
        WHERE ProductID = @ProductID AND LocationID = @LocationID;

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
   Releases the reservation. No movement: nothing physically moved.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_CancelOrder
    @OrderID INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.CustomerOrder
        SET Status = 'CANCELLED'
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

PRINT 'Functions, trigger and procedures created.';
GO
