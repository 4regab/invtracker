using System.Globalization;
using System.Threading.RateLimiting;
using InventoryTracker.Components;
using InventoryTracker.Data;
using InventoryTracker.Services;
using Microsoft.AspNetCore.Antiforgery;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Components.Authorization;
using Microsoft.AspNetCore.Identity;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddRazorComponents()
    .AddInteractiveServerComponents()
    // Pages that keep state across prerender can send more than the 32 KB default back to the server.
    .AddHubOptions(o => o.MaximumReceiveMessageSize = 1024 * 1024);

// Cookie sign-in. Passwords are checked in AdminRepository; the cookie carries Id, name and email.
builder.Services.AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(options =>
    {
        options.LoginPath = "/login";
        options.AccessDeniedPath = "/login";
        options.Cookie.Name = "invtracker.auth";
        options.Cookie.HttpOnly = true;
        options.Cookie.SameSite = SameSiteMode.Lax;
        options.Cookie.SecurePolicy = CookieSecurePolicy.SameAsRequest;
        options.ExpireTimeSpan = TimeSpan.FromHours(8);
        options.SlidingExpiration = true;
        // A deactivated admin is signed out on the next request after the 60-second recheck.
        options.Events.OnValidatePrincipal = async context =>
        {
            var guard = context.HttpContext.RequestServices.GetRequiredService<AdminSessionGuard>();
            if (context.Principal is null || !await guard.IsActiveAsync(context.Principal))
            {
                context.RejectPrincipal();
                await context.HttpContext.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
            }
        };
    });
builder.Services.AddAuthorization();
builder.Services.AddCascadingAuthenticationState();
builder.Services.AddSingleton<AdminSessionGuard>();
builder.Services.AddScoped<AuthenticationStateProvider, RevalidatingAdminAuthenticationStateProvider>();

// Brute-force guard: 10 login attempts per minute per client address. Everything else is unlimited.
builder.Services.AddRateLimiter(options =>
{
    options.OnRejected = async (context, token) =>
    {
        context.HttpContext.Response.StatusCode = StatusCodes.Status429TooManyRequests;
        await context.HttpContext.Response.WriteAsync("Too many sign-in attempts. Wait a minute and try again.", token);
    };
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
        HttpMethods.IsPost(context.Request.Method) && context.Request.Path.Equals("/login", StringComparison.OrdinalIgnoreCase)
            ? RateLimitPartition.GetFixedWindowLimiter(
                context.Connection.RemoteIpAddress?.ToString() ?? "unknown",
                _ => new FixedWindowRateLimiterOptions { PermitLimit = 10, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 })
            : RateLimitPartition.GetNoLimiter("open"));
});

builder.Services.AddSingleton<IPasswordHasher<AdminAccount>, PasswordHasher<AdminAccount>>();
builder.Services.AddSingleton<Db>();
builder.Services.AddScoped<AdminRepository>();
builder.Services.AddScoped<ProductRepository>();
builder.Services.AddScoped<CatalogRepository>();
builder.Services.AddScoped<StockRepository>();
builder.Services.AddScoped<DashboardRepository>();
builder.Services.AddScoped<ToastService>();
builder.Services.AddScoped<StockMovementLauncher>();

var app = builder.Build();

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error", createScopeForErrors: true);
}

// en-PH everywhere: dates, numbers and the peso sign.
var ph = new CultureInfo("en-PH");
CultureInfo.DefaultThreadCurrentCulture = ph;
CultureInfo.DefaultThreadCurrentUICulture = ph;
app.UseRequestLocalization(new RequestLocalizationOptions()
    .SetDefaultCulture("en-PH")
    .AddSupportedCultures("en-PH")
    .AddSupportedUICultures("en-PH"));

app.UseStatusCodePagesWithReExecute("/not-found", createScopeForStatusCodePages: true);
app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();
app.UseAntiforgery();

app.MapStaticAssets();

// Sign out. Form POST with an antiforgery token (the layout's logout form includes one).
app.MapPost("/logout", async (HttpContext context, IAntiforgery antiforgery) =>
{
    try
    {
        await antiforgery.ValidateRequestAsync(context);
    }
    catch (AntiforgeryValidationException)
    {
        return Results.BadRequest();
    }
    await context.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
    return Results.Redirect("/login");
});

app.MapExportEndpoints();

app.MapRazorComponents<App>()
    .AddInteractiveServerRenderMode();

app.Run();
