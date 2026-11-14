using System.Data;
using Microsoft.Data.SqlClient;
using WarehouseApi.Models;

namespace WarehouseApi.Data;

public class StaffRepository
{
    private readonly Db _db;

    public StaffRepository(Db db)
    {
        _db = db;
    }

    // Asks the database whether the username and password are correct.
    // Returns the staff member, or null when they are not.
    // The password is checked inside usp_Login: this code never sees a hash.
    public StaffUser? Login(string username, string password)
    {
        using SqlConnection con = _db.Open();
        using var cmd = new SqlCommand("dbo.usp_Login", con);
        cmd.CommandType = CommandType.StoredProcedure;
        cmd.Parameters.Add("@Username", SqlDbType.VarChar, 30).Value = username;
        cmd.Parameters.Add("@Password", SqlDbType.NVarChar, 100).Value = password;

        using SqlDataReader reader = cmd.ExecuteReader();
        if (reader.Read())   // one row = correct, no row = wrong
        {
            return new StaffUser
            {
                StaffId = reader.GetInt32(0),
                FullName = reader.GetString(1)
            };
        }
        return null;
    }
}
