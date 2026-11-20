using Microsoft.Data.SqlClient;
using WarehouseApi.Data;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddControllers();

// One instance of each class is enough: they hold no data, they only open
// a new connection for each request.
builder.Services.AddSingleton<Db>();
builder.Services.AddSingleton<ProductRepository>();
builder.Services.AddSingleton<StockRepository>();
builder.Services.AddSingleton<OrderRepository>();
builder.Services.AddSingleton<StaffRepository>();

// Sign-in with a cookie. After a successful login the browser holds an
// encrypted cookie that proves who the user is.
builder.Services.AddAuthentication("Cookies").AddCookie("Cookies", options =>
{
    options.Cookie.Name = "warehouse_auth";
    options.Cookie.HttpOnly = true;                    // JavaScript cannot read it
    options.ExpireTimeSpan = TimeSpan.FromHours(8);    // one working day

    // An API must answer "401 Unauthorized", not redirect to an HTML login page.
    options.Events.OnRedirectToLogin = context =>
    {
        context.Response.StatusCode = 401;
        return context.Response.WriteAsJsonAsync(new { message = "Please sign in." });
    };
});
builder.Services.AddAuthorization();

// The React page runs on another port (5173), so the browser needs the API
// to say explicitly that this origin is allowed to call it (CORS).
builder.Services.AddCors(options =>
    options.AddDefaultPolicy(policy =>
        policy.WithOrigins("http://localhost:5173").AllowAnyHeader().AllowAnyMethod()
              .AllowCredentials()));   // lets the browser send the login cookie

var app = builder.Build();

app.UseCors();
app.UseAuthentication();   // reads the cookie and finds out who the user is
app.UseAuthorization();    // enforces [Authorize] on the controllers

// Turns database errors into a clean JSON answer instead of a crash page.
app.Use(async (context, next) =>
{
    try
    {
        await next();
    }
    catch (SqlException ex) when (ex.Number >= 50000)
    {
        // Numbers 50000+ are our own THROW messages from the stored
        // procedures (business rules): safe to show to the user.
        context.Response.StatusCode = 400;
        await context.Response.WriteAsJsonAsync(new { message = ex.Message });
    }
    catch (SqlException ex) when (ex.Number == 1205)
    {
        // Still a deadlock victim after the retries in Db.WithDeadlockRetry.
        context.Response.StatusCode = 409;
        await context.Response.WriteAsJsonAsync(new { message = "The database was busy with another user. Please try again." });
    }
    catch (SqlException ex) when (ex.Number == 547)
    {
        // 547 = a FOREIGN KEY or CHECK constraint refused the change.
        context.Response.StatusCode = 400;
        await context.Response.WriteAsJsonAsync(new { message = "The product, location or customer does not exist." });
    }
    catch (SqlException ex)
    {
        // Anything else: log the details on the server, tell the user nothing technical.
        app.Logger.LogError(ex, "Database error");
        context.Response.StatusCode = 500;
        await context.Response.WriteAsJsonAsync(new { message = "Database error. See the API console." });
    }
});

app.MapControllers();

app.Run();
