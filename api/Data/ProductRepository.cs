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
    public List<Product> GetProducts(string search, bool lowStockOnly)
    {
        const string sql = @"
            SELECT TOP (200)
                   p.ProductID, p.SKU, p.Name, c.Name AS Category,
                   p.UnitPrice, p.ReorderLevel,
                   ISNULL(s.OnHand, 0)   AS OnHand,
                   ISNULL(s.Reserved, 0) AS Reserved,
                   dbo.fn_AvailableQty(p.ProductID) AS Available
            FROM dbo.Product AS p
            JOIN dbo.Category AS c ON c.CategoryID = p.CategoryID
            LEFT JOIN (SELECT ProductID, SUM(QtyOnHand) AS OnHand, SUM(QtyReserved) AS Reserved
                       FROM dbo.Stock
                       GROUP BY ProductID) AS s ON s.ProductID = p.ProductID
            WHERE p.IsActive = 1
              AND (@Search = '' OR p.Name LIKE '%' + @Search + '%' OR p.SKU LIKE @Search + '%')
              AND (@LowStockOnly = 0 OR dbo.fn_AvailableQty(p.ProductID) < p.ReorderLevel)
            ORDER BY p.SKU;";

        var products = new List<Product>();

        // 1) connection
        using SqlConnection con = _db.Open();

        // 2) command + parameters. The user's text travels as a VALUE,
        //    never as part of the SQL text: SQL injection is impossible.
        using var cmd = new SqlCommand(sql, con);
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
