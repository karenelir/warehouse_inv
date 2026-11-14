using System.Security.Claims;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using WarehouseApi.Data;
using WarehouseApi.Models;

namespace WarehouseApi.Controllers;

[ApiController]
[Route("api/auth")]
public class AuthController : ControllerBase
{
    private readonly StaffRepository _staff;

    public AuthController(StaffRepository staff)
    {
        _staff = staff;
    }

    // POST /api/auth/login   body: { "username": "...", "password": "..." }
    [HttpPost("login")]
    public async Task<IActionResult> Login(LoginRequest request)
    {
        StaffUser? user = _staff.Login(request.Username, request.Password);

        // Same message for "unknown user" and "wrong password": an attacker
        // must not learn which usernames exist.
        if (user == null)
            return Unauthorized(new { message = "Invalid username or password." });

        // Claims = the facts we remember about the signed-in person.
        var claims = new List<Claim>
        {
            new Claim("StaffID", user.StaffId.ToString()),
            new Claim(ClaimTypes.Name, user.FullName)
        };
        var identity = new ClaimsIdentity(claims, "Cookies");

        // Sends an encrypted cookie to the browser. The browser returns it with
        // every request; ASP.NET decrypts it and fills in "User" for us.
        await HttpContext.SignInAsync("Cookies", new ClaimsPrincipal(identity));

        return Ok(user);
    }

    // POST /api/auth/logout
    [HttpPost("logout")]
    public async Task<IActionResult> Logout()
    {
        await HttpContext.SignOutAsync("Cookies");   // deletes the cookie
        return Ok(new { message = "Signed out." });
    }

    // GET /api/auth/me  ->  who am I? Used when the page is refreshed.
    [Authorize]
    [HttpGet("me")]
    public StaffUser Me()
    {
        return new StaffUser
        {
            StaffId = int.Parse(User.FindFirstValue("StaffID")!),
            FullName = User.Identity!.Name!
        };
    }
}
