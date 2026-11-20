using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using WarehouseApi.Data;
using WarehouseApi.Models;

namespace WarehouseApi.Controllers;

// A controller maps a URL to a C# method. The method calls the repository
// (ADO.NET) and what it returns is sent back to the browser as JSON.
// [Authorize] = only a signed-in user may call it; otherwise the answer is 401.

[Authorize]
[ApiController]
[Route("api/products")]
public class ProductsController : ControllerBase
{
    private readonly ProductRepository _products;
    private readonly StockRepository _stock;

    public ProductsController(ProductRepository products, StockRepository stock)
    {
        _products = products;
        _stock = stock;
    }

    // GET /api/products?search=drill&lowStockOnly=true
    [HttpGet]
    public List<Product> GetProducts(string? search, bool lowStockOnly = false)
    {
        return _products.GetProducts(search ?? "", lowStockOnly);
    }

    // GET /api/products/42/stock
    [HttpGet("{productId}/stock")]
    public List<StockRow> GetStock(int productId)
    {
        return _stock.GetStockOfProduct(productId);
    }
}

[Authorize]
[ApiController]
[Route("api")]
public class StockController : ControllerBase
{
    private readonly StockRepository _stock;

    // The signed-in staff member, read from the login cookie (not from the
    // request body, so nobody can pretend to be someone else).
    private int StaffId => int.Parse(User.FindFirstValue("StaffID")!);

    public StockController(StockRepository stock)
    {
        _stock = stock;
    }

    // GET /api/locations
    [HttpGet("locations")]
    public List<Location> GetLocations()
    {
        return _stock.GetLocations();
    }

    // GET /api/movements?productId=42&type=PICK
    [HttpGet("movements")]
    public List<Movement> GetMovements(int? productId, string? type)
    {
        return _stock.GetMovements(productId, type);
    }

    // GET /api/movements/summary?days=30
    [HttpGet("movements/summary")]
    public List<MovementSummary> GetSummary(int days = 30)
    {
        return _stock.GetMovementSummary(days);
    }

    // POST /api/stock/receive
    [HttpPost("stock/receive")]
    public IActionResult Receive(ReceiveRequest request)
    {
        _stock.Receive(request, StaffId);
        return Ok(new { message = "Stock received." });
    }

    // POST /api/stock/transfer
    [HttpPost("stock/transfer")]
    public IActionResult Transfer(TransferRequest request)
    {
        _stock.Transfer(request, StaffId);
        return Ok(new { message = "Stock transferred." });
    }

    // POST /api/stock/adjust
    [HttpPost("stock/adjust")]
    public IActionResult Adjust(AdjustRequest request)
    {
        _stock.Adjust(request, StaffId);
        return Ok(new { message = "Stock adjusted." });
    }
}

[Authorize]
[ApiController]
[Route("api")]
public class OrdersController : ControllerBase
{
    private readonly OrderRepository _orders;

    // The signed-in staff member, read from the login cookie.
    private int StaffId => int.Parse(User.FindFirstValue("StaffID")!);

    public OrdersController(OrderRepository orders)
    {
        _orders = orders;
    }

    // GET /api/customers
    [HttpGet("customers")]
    public List<Customer> GetCustomers()
    {
        return _orders.GetCustomers();
    }

    // GET /api/orders?status=RESERVED
    [HttpGet("orders")]
    public List<Order> GetOrders(string? status)
    {
        return _orders.GetOrders(status);
    }

    // GET /api/orders/7/lines
    [HttpGet("orders/{orderId}/lines")]
    public List<OrderLine> GetLines(int orderId)
    {
        return _orders.GetOrderLines(orderId);
    }

    // POST /api/orders
    [HttpPost("orders")]
    public IActionResult Create(CreateOrderRequest request)
    {
        int orderId = _orders.CreateOrder(request, StaffId);
        return Ok(new { orderId, message = $"Order {orderId} created and stock reserved." });
    }

    // POST /api/orders/7/ship
    [HttpPost("orders/{orderId}/ship")]
    public IActionResult Ship(int orderId)
    {
        _orders.ShipOrder(orderId, StaffId);
        return Ok(new { message = $"Order {orderId} shipped." });
    }

    // POST /api/orders/7/cancel
    [HttpPost("orders/{orderId}/cancel")]
    public IActionResult Cancel(int orderId)
    {
        _orders.CancelOrder(orderId, StaffId);
        return Ok(new { message = $"Order {orderId} cancelled, reservation released." });
    }
}
