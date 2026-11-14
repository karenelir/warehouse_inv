using System.Data;
using Microsoft.Data.SqlClient;
using WarehouseApi.Models;

namespace WarehouseApi.Data;

public class StockRepository
{
    private readonly Db _db;

    public StockRepository(Db db)
    {
        _db = db;
    }

    // ------------------------------------------------------------ reads

    public List<Location> GetLocations()
    {
        const string sql = "SELECT LocationID, Code, Zone FROM dbo.Location ORDER BY Code;";

        var locations = new List<Location>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            locations.Add(new Location
            {
                LocationId = reader.GetInt32(0),
                Code = reader.GetString(1),
                Zone = reader.GetString(2)
            });
        }
        return locations;
    }

    // Where is this product, and how many in each location?
    public List<StockRow> GetStockOfProduct(int productId)
    {
        const string sql = @"
            SELECT s.ProductID, s.LocationID, l.Code,
                   s.QtyOnHand, s.QtyReserved, s.QtyOnHand - s.QtyReserved AS Available
            FROM dbo.Stock AS s
            JOIN dbo.Location AS l ON l.LocationID = s.LocationID
            WHERE s.ProductID = @ProductID
            ORDER BY l.Code;";

        var rows = new List<StockRow>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = productId;

        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            rows.Add(new StockRow
            {
                ProductId = reader.GetInt32(0),
                LocationId = reader.GetInt32(1),
                LocationCode = reader.GetString(2),
                QtyOnHand = reader.GetInt32(3),
                QtyReserved = reader.GetInt32(4),
                Available = reader.GetInt32(5)
            });
        }
        return rows;
    }

    // KEY QUERY Q1 (large table): the 50 newest movements, of one product
    // or of the whole warehouse, optionally of one type.
    public List<Movement> GetMovements(int? productId, string? type)
    {
        // The SQL text is built from FIXED pieces written here. The values
        // typed by the user are only ever passed as parameters.
        string sql = @"
            SELECT TOP (50)
                   m.MovementID, m.MovementDate, m.MovementType, m.Quantity,
                   p.SKU, p.Name, lf.Code AS FromLocation, lt.Code AS ToLocation,
                   m.Reference, st.FullName
            FROM dbo.StockMovement AS m
            JOIN dbo.Product AS p ON p.ProductID = m.ProductID
            JOIN dbo.Staff AS st ON st.StaffID = m.StaffID
            LEFT JOIN dbo.Location AS lf ON lf.LocationID = m.FromLocationID
            LEFT JOIN dbo.Location AS lt ON lt.LocationID = m.ToLocationID
            WHERE 1 = 1";

        if (productId != null) sql += " AND m.ProductID = @ProductID";
        if (!string.IsNullOrEmpty(type)) sql += " AND m.MovementType = @Type";
        sql += " ORDER BY m.MovementDate DESC;";

        var movements = new List<Movement>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        if (productId != null) cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = productId;
        if (!string.IsNullOrEmpty(type)) cmd.Parameters.Add("@Type", SqlDbType.VarChar, 10).Value = type;

        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            movements.Add(new Movement
            {
                MovementId = reader.GetInt64(0),
                MovementDate = reader.GetDateTime(1),
                MovementType = reader.GetString(2),
                Quantity = reader.GetInt32(3),
                Sku = reader.GetString(4),
                ProductName = reader.GetString(5),
                FromLocation = reader.IsDBNull(6) ? null : reader.GetString(6),   // NULL in the DB -> null in C#
                ToLocation = reader.IsDBNull(7) ? null : reader.GetString(7),
                Reference = reader.IsDBNull(8) ? null : reader.GetString(8),
                PerformedBy = reader.GetString(9)
            });
        }
        return movements;
    }

    // KEY QUERY Q2 (large table): totals per movement type, last N days.
    public List<MovementSummary> GetMovementSummary(int days)
    {
        const string sql = @"
            SELECT m.MovementType, COUNT(*) AS Movements, SUM(m.Quantity) AS Units
            FROM dbo.StockMovement AS m
            WHERE m.MovementDate >= DATEADD(DAY, -@Days, SYSDATETIME())
            GROUP BY m.MovementType
            ORDER BY m.MovementType;";

        var summary = new List<MovementSummary>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand(sql, con);
        cmd.Parameters.Add("@Days", SqlDbType.Int).Value = days;

        using SqlDataReader reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            summary.Add(new MovementSummary
            {
                MovementType = reader.GetString(0),
                Movements = reader.GetInt32(1),
                Units = reader.GetInt32(2)
            });
        }
        return summary;
    }

    // ----------------------------------------------------------- writes
    // Every change goes through a stored procedure. The transaction and
    // the rules are in the database, not here. staffId is the signed-in user:
    // it comes from the login cookie, never from the request body.

    public void Receive(ReceiveRequest r, int staffId)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_ReceiveStock", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = r.ProductId;
        cmd.Parameters.Add("@LocationID", SqlDbType.Int).Value = r.LocationId;
        cmd.Parameters.Add("@Quantity", SqlDbType.Int).Value = r.Quantity;
        cmd.Parameters.Add("@Reference", SqlDbType.VarChar, 40).Value = (object?)r.Reference ?? DBNull.Value;
        cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
        cmd.ExecuteNonQuery();
    }

    public void Transfer(TransferRequest r, int staffId)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_TransferStock", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = r.ProductId;
        cmd.Parameters.Add("@FromLocationID", SqlDbType.Int).Value = r.FromLocationId;
        cmd.Parameters.Add("@ToLocationID", SqlDbType.Int).Value = r.ToLocationId;
        cmd.Parameters.Add("@Quantity", SqlDbType.Int).Value = r.Quantity;
        cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
        cmd.ExecuteNonQuery();
    }

    public void Adjust(AdjustRequest r, int staffId)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_AdjustStock", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = r.ProductId;
        cmd.Parameters.Add("@LocationID", SqlDbType.Int).Value = r.LocationId;
        cmd.Parameters.Add("@NewQuantity", SqlDbType.Int).Value = r.NewQuantity;
        cmd.Parameters.Add("@Reason", SqlDbType.VarChar, 40).Value = (object?)r.Reason ?? DBNull.Value;
        cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
        cmd.ExecuteNonQuery();
    }
}
