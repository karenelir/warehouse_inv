using System.Data;
using Microsoft.Data.SqlClient;
using WarehouseApi.Models;

namespace WarehouseApi.Data;

public class ProductRepository
{
    private readonly Db _db;

    public ProductRepository(Db db)
    {
        _db = db;
    }

    // Products with their total stock. Optional search on name / SKU and
    // optional "low stock only" filter (available < reorder level).
    // The query itself is the stored procedure dbo.usp_GetProducts, which
    // searches names with the full-text index (CONTAINS).
    public List<Product> GetProducts(string search, bool lowStockOnly)
    {
        var products = new List<Product>();

        // 1) connection
        using SqlConnection con = _db.Open();

        // 2) command + parameters. The user's text travels as a VALUE,
        //    never as part of the SQL text: SQL injection is impossible.
        using var cmd = new SqlCommand("dbo.usp_GetProducts", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@Search", SqlDbType.NVarChar, 100).Value = search;
        cmd.Parameters.Add("@LowStockOnly", SqlDbType.Bit).Value = lowStockOnly;

        // 3) data reader: reads the result one row at a time, like a cursor
        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            products.Add(new Product
            {
                ProductId = reader.GetInt32(0),
                Sku = reader.GetString(1),
                Name = reader.GetString(2),
                Category = reader.GetString(3),
                UnitPrice = reader.GetDecimal(4),
                ReorderLevel = reader.GetInt32(5),
                OnHand = reader.GetInt32(6),
                Reserved = reader.GetInt32(7),
                Available = reader.GetInt32(8)
            });
        }

        return products;   // ASP.NET converts the list to JSON
    }
}
