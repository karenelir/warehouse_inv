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
        var customers = new List<Customer>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetCustomers", con);
        cmd.CommandType = CommandType.StoredProcedure;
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
        var orders = new List<Order>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetOrders", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@Status", SqlDbType.VarChar, 10).Value =
            string.IsNullOrEmpty(status) ? DBNull.Value : status;     // NULL = all statuses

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
                Total = reader.GetDecimal(6),
                CancelledBy = reader.IsDBNull(7) ? null : reader.GetString(7)
            });
        }
        return orders;
    }

    public List<OrderLine> GetOrderLines(int orderId)
    {
        var lines = new List<OrderLine>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetOrderLines", con);
        cmd.CommandType = CommandType.StoredProcedure;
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

        int newOrderId = 0;
        _db.WithDeadlockRetry(() =>
        {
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
            newOrderId = (int)orderId.Value;
        });
        return newOrderId;
    }

    public void ShipOrder(int orderId, int staffId)
    {
        _db.WithDeadlockRetry(() =>
        {
            using SqlConnection con = _db.Open();
            using var cmd = new SqlCommand("dbo.usp_ShipOrder", con);
            cmd.CommandType = CommandType.StoredProcedure;
            cmd.Parameters.Add("@OrderID", SqlDbType.Int).Value = orderId;
            cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
            cmd.ExecuteNonQuery();
        });
    }

    public void CancelOrder(int orderId, int staffId)
    {
        _db.WithDeadlockRetry(() =>
        {
            using SqlConnection con = _db.Open();
            using var cmd = new SqlCommand("dbo.usp_CancelOrder", con);
            cmd.CommandType = CommandType.StoredProcedure;
            cmd.Parameters.Add("@OrderID", SqlDbType.Int).Value = orderId;
            cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
            cmd.ExecuteNonQuery();
        });
    }
}
