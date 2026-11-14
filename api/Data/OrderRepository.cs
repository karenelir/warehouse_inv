using System.Data;
using System.Text.Json;
using Microsoft.Data.SqlClient;
using WarehouseApi.Models;

namespace WarehouseApi.Data;

public class OrderRepository
{
    private readonly Db _db;

    public OrderRepository(Db db)
    {
        _db = db;
    }

    public List<Customer> GetCustomers()
    {
        const string sql = "SELECT CustomerID, Name FROM dbo.Customer ORDER BY CustomerID;";

        var customers = new List<Customer>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            customers.Add(new Customer
            {
                CustomerId = reader.GetInt32(0),
                Name = reader.GetString(1)
            });
        }
        return customers;
    }

    // The 100 newest orders, with number of lines and total amount.
    public List<Order> GetOrders(string? status)
    {
        string sql = @"
            SELECT TOP (100)
                   o.OrderID, o.OrderDate, o.Status, c.Name, st.FullName,
                   t.LineCount, t.Total
            FROM dbo.CustomerOrder AS o
            JOIN dbo.Customer AS c ON c.CustomerID = o.CustomerID
            JOIN dbo.Staff AS st ON st.StaffID = o.StaffID
            CROSS APPLY (SELECT COUNT(*) AS LineCount,
                                ISNULL(SUM(ol.Quantity * ol.UnitPrice), 0) AS Total
                         FROM dbo.OrderLine AS ol
                         WHERE ol.OrderID = o.OrderID) AS t
            WHERE 1 = 1";

        if (!string.IsNullOrEmpty(status)) sql += " AND o.Status = @Status";
        sql += " ORDER BY o.OrderDate DESC, o.OrderID DESC;";

        var orders = new List<Order>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        if (!string.IsNullOrEmpty(status)) cmd.Parameters.Add("@Status", SqlDbType.VarChar, 10).Value = status;

        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            orders.Add(new Order
            {
                OrderId = reader.GetInt32(0),
                OrderDate = reader.GetDateTime(1),
                Status = reader.GetString(2),
                CustomerName = reader.GetString(3),
                CreatedBy = reader.GetString(4),
                LineCount = reader.GetInt32(5),
                Total = reader.GetDecimal(6)
            });
        }
        return orders;
    }

    public List<OrderLine> GetOrderLines(int orderId)
    {
        const string sql = @"
            SELECT p.SKU, p.Name, l.Code, ol.Quantity, ol.UnitPrice
            FROM dbo.OrderLine AS ol
            JOIN dbo.Product  AS p ON p.ProductID  = ol.ProductID
            JOIN dbo.Location AS l ON l.LocationID = ol.LocationID
            WHERE ol.OrderID = @OrderID
            ORDER BY p.SKU;";

        var lines = new List<OrderLine>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        cmd.Parameters.Add("@OrderID", SqlDbType.Int).Value = orderId;

        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            lines.Add(new OrderLine
            {
                Sku = reader.GetString(0),
                ProductName = reader.GetString(1),
                LocationCode = reader.GetString(2),
                Quantity = reader.GetInt32(3),
                UnitPrice = reader.GetDecimal(4)
            });
        }
        return lines;
    }

    // Creates the order and reserves the stock in ONE call, so the whole
    // thing is one transaction inside usp_CreateOrder.
    // Returns the new order number.
    public int CreateOrder(CreateOrderRequest r, int staffId)
    {
        // The lines are sent as a JSON text, e.g.
        // [{"productId":12,"locationId":85,"quantity":3}]
        var jsonOptions = new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
        string linesJson = JsonSerializer.Serialize(r.Lines, jsonOptions);

        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_CreateOrder", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@CustomerID", SqlDbType.Int).Value = r.CustomerId;
        cmd.Parameters.Add("@LinesJson", SqlDbType.NVarChar, -1).Value = linesJson;   // -1 = NVARCHAR(MAX)
        cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;

        // OUTPUT parameter: the procedure writes the new OrderID into it.
        SqlParameter orderId = cmd.Parameters.Add("@OrderID", SqlDbType.Int);
        orderId.Direction = ParameterDirection.Output;

        cmd.ExecuteNonQuery();
        return (int)orderId.Value;
    }

    public void ShipOrder(int orderId, int staffId)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_ShipOrder", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@OrderID", SqlDbType.Int).Value = orderId;
        cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
        cmd.ExecuteNonQuery();
    }

    public void CancelOrder(int orderId)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_CancelOrder", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@OrderID", SqlDbType.Int).Value = orderId;
        cmd.ExecuteNonQuery();
    }
}
