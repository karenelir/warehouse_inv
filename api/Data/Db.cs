using Microsoft.Data.SqlClient;

namespace WarehouseApi.Data;

// Builds the connection to SQL Server.
// The connection string in appsettings.json has NO password. The password
// comes from outside the code:
//   - on your machine:  dotnet user-secrets set "DbPassword" "..."
//   - on a server:      an environment variable named DbPassword
public class Db
{
    private readonly string _connectionString;

    public Db(IConfiguration config)
    {
        string? baseString = config.GetConnectionString("WarehouseDb");
        string? password = config["DbPassword"];

        if (string.IsNullOrEmpty(baseString))
            throw new InvalidOperationException("Connection string 'WarehouseDb' is missing in appsettings.json.");
        if (string.IsNullOrEmpty(password))
            throw new InvalidOperationException(
                "Database password not found. Run: dotnet user-secrets set \"DbPassword\" \"<password of warehouse_app>\"");

        var builder = new SqlConnectionStringBuilder(baseString);
        builder.Password = password;
        _connectionString = builder.ConnectionString;
    }

    // Returns an OPEN connection. The caller writes "using var con = ..."
    // so the connection is closed automatically at the end of the method.
    public SqlConnection Open()
    {
        var con = new SqlConnection(_connectionString);
        con.Open();
        return con;
    }

    // Runs a database write and, if SQL Server chose it as a deadlock
    // victim (error 1205), runs it again: up to 3 attempts in total.
    // A deadlock victim's transaction is fully rolled back, so a retry is
    // safe. The transfer procedure no longer deadlocks (it locks rows in a
    // fixed order); this is the safety net the course recommends.
    public void WithDeadlockRetry(Action action)
    {
        for (int attempt = 1; ; attempt++)
        {
            try
            {
                action();
                return;
            }
            catch (SqlException ex) when (ex.Number == 1205 && attempt < 3)
            {
                Thread.Sleep(50 * attempt);   // short pause, then try again
            }
        }
    }
}
