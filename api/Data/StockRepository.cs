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
    // The application has no SELECT permission on any table: every read is
    // a stored procedure (CommandType.StoredProcedure).

    public List<Location> GetLocations()
    {
        var locations = new List<Location>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetLocations", con);
        cmd.CommandType = CommandType.StoredProcedure;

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
    // RowVersion is sent to the page and comes back with an adjustment.
    public List<StockRow> GetStockOfProduct(int productId)
    {
        var rows = new List<StockRow>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetStockOfProduct", con);
        cmd.CommandType = CommandType.StoredProcedure;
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
                Available = reader.GetInt32(5),
                RowVersion = (byte[])reader.GetValue(6)        // ROWVERSION = 8 bytes
            });
        }
        return rows;
    }

    // KEY QUERY Q1 (large table): the 50 newest movements, of one product
    // or of the whole warehouse, optionally of one type.
    public List<Movement> GetMovements(int? productId, string? type)
    {
        var movements = new List<Movement>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetMovements", con);
        cmd.CommandType = CommandType.StoredProcedure;
        // A missing filter is sent as NULL: the procedure ignores it.
        cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = (object?)productId ?? DBNull.Value;
        cmd.Parameters.Add("@Type", SqlDbType.VarChar, 10).Value =
            string.IsNullOrEmpty(type) ? DBNull.Value : type;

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
        var summary = new List<MovementSummary>();
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_GetMovementSummary", con);
        cmd.CommandType = CommandType.StoredProcedure;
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
    // WithDeadlockRetry re-runs the call if SQL Server returns error 1205.

    public void Receive(ReceiveRequest r, int staffId)
    {
        _db.WithDeadlockRetry(() =>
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
        });
    }

    public void Transfer(TransferRequest r, int staffId)
    {
        _db.WithDeadlockRetry(() =>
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
        });
    }

    // RowVersion = the value the page showed. If the row changed since,
    // the procedure refuses with error 50017 (optimistic concurrency).
    public void Adjust(AdjustRequest r, int staffId)
    {
        _db.WithDeadlockRetry(() =>
        {
            using SqlConnection con = _db.Open();
            using var cmd = new SqlCommand("dbo.usp_AdjustStock", con);
            cmd.CommandType = CommandType.StoredProcedure;
            cmd.Parameters.Add("@ProductID", SqlDbType.Int).Value = r.ProductId;
            cmd.Parameters.Add("@LocationID", SqlDbType.Int).Value = r.LocationId;
            cmd.Parameters.Add("@NewQuantity", SqlDbType.Int).Value = r.NewQuantity;
            cmd.Parameters.Add("@Reason", SqlDbType.VarChar, 40).Value = (object?)r.Reason ?? DBNull.Value;
            cmd.Parameters.Add("@StaffID", SqlDbType.Int).Value = staffId;
            cmd.Parameters.Add("@RowVersion", SqlDbType.Binary, 8).Value = (object?)r.RowVersion ?? DBNull.Value;
            cmd.ExecuteNonQuery();
        });
    }
}
