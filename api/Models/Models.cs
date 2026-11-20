namespace WarehouseApi.Models;

// ---------- What the API returns (one object = one row read from the DB) ----------

public class Product
{
    public int ProductId { get; set; }
    public string Sku { get; set; } = "";
    public string Name { get; set; } = "";
    public string Category { get; set; } = "";
    public decimal UnitPrice { get; set; }
    public int ReorderLevel { get; set; }
    public int OnHand { get; set; }
    public int Reserved { get; set; }
    public int Available { get; set; }
}

public class Location
{
    public int LocationId { get; set; }
    public string Code { get; set; } = "";
    public string Zone { get; set; } = "";
}

public class StockRow
{
    public int ProductId { get; set; }
    public int LocationId { get; set; }
    public string LocationCode { get; set; } = "";
    public int QtyOnHand { get; set; }
    public int QtyReserved { get; set; }
    public int Available { get; set; }
    // ROWVERSION of the stock row (8 bytes, sent to the page as Base64).
    // The page sends it back with an adjustment: optimistic concurrency.
    public byte[] RowVersion { get; set; } = Array.Empty<byte>();
}

public class Movement
{
    public long MovementId { get; set; }
    public DateTime MovementDate { get; set; }
    public string MovementType { get; set; } = "";
    public int Quantity { get; set; }
    public string Sku { get; set; } = "";
    public string ProductName { get; set; } = "";
    public string? FromLocation { get; set; }
    public string? ToLocation { get; set; }
    public string? Reference { get; set; }
    public string PerformedBy { get; set; } = "";   // full name of the staff member
}

public class MovementSummary
{
    public string MovementType { get; set; } = "";
    public int Movements { get; set; }
    public int Units { get; set; }
}

public class Customer
{
    public int CustomerId { get; set; }
    public string Name { get; set; } = "";
}

public class Order
{
    public int OrderId { get; set; }
    public DateTime OrderDate { get; set; }
    public string Status { get; set; } = "";
    public string CustomerName { get; set; } = "";
    public string CreatedBy { get; set; } = "";
    public int LineCount { get; set; }
    public decimal Total { get; set; }
    public string? CancelledBy { get; set; }   // null unless the order was cancelled
}

public class OrderLine
{
    public string Sku { get; set; } = "";
    public string ProductName { get; set; } = "";
    public string LocationCode { get; set; } = "";
    public int Quantity { get; set; }
    public decimal UnitPrice { get; set; }
}

// ---------- What the front-end sends (the JSON body of a POST) ----------

public class ReceiveRequest
{
    public int ProductId { get; set; }
    public int LocationId { get; set; }
    public int Quantity { get; set; }
    public string? Reference { get; set; }
}

public class TransferRequest
{
    public int ProductId { get; set; }
    public int FromLocationId { get; set; }
    public int ToLocationId { get; set; }
    public int Quantity { get; set; }
}

public class AdjustRequest
{
    public int ProductId { get; set; }
    public int LocationId { get; set; }
    public int NewQuantity { get; set; }
    public string? Reason { get; set; }
    public byte[]? RowVersion { get; set; }   // the value the page showed; null = no check
}

public class OrderLineRequest
{
    public int ProductId { get; set; }
    public int LocationId { get; set; }
    public int Quantity { get; set; }
}

public class CreateOrderRequest
{
    public int CustomerId { get; set; }
    public List<OrderLineRequest> Lines { get; set; } = new();
}

// ---------- Sign-in ----------

public class LoginRequest
{
    public string Username { get; set; } = "";
    public string Password { get; set; } = "";
}

// The signed-in person. Never contains the password or its hash.
public class StaffUser
{
    public int StaffId { get; set; }
    public string FullName { get; set; } = "";
}
