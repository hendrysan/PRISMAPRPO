using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using PRPO.Infrastructure.Repositories;
using PRPO.Infrastructure.Data;
using PRPO.Helpers;
using PRPO.Middlewares;
using PRPO.Core.Interfaces;
using PRPO.Service;
using PRPO.Services;
using QuestPDF.Infrastructure;
using System.Data;
using PRPO.Web.Services;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddMemoryCache();
builder.Services.AddSingleton<ErrorHandlerMiddleware>();
QuestPDF.Settings.License = LicenseType.Community;

//  Tambahkan services ke container.
builder.Services.AddDbContext<AppDbContext>(options =>
    options.UseSqlServer(
        builder.Configuration.GetConnectionString("DefaultConnection"),
        sqlServerOptions => sqlServerOptions.EnableRetryOnFailure(
            maxRetryCount: 5,
            maxRetryDelay: TimeSpan.FromSeconds(10),
            errorNumbersToAdd: null
        )
    )
);
builder.Services.AddDbContext<PrismaDbContext>(options =>
    options.UseSqlServer(
        builder.Configuration.GetConnectionString("PrismaConnection"),
        sqlServerOptions => sqlServerOptions.EnableRetryOnFailure()
    )
);


//  Authentication
builder.Services.AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(options =>
    {
        options.LoginPath = "/Login";
        options.AccessDeniedPath = "/Error/Forbidden";
    });




builder.Services.AddSession(options =>
{
    options.IdleTimeout = TimeSpan.FromMinutes(30);
    options.Cookie.HttpOnly = true;
    options.Cookie.IsEssential = true;
    options.Cookie.Name = "LogViewer.Session";
});
builder.Services.AddSignalR();
builder.Services.AddHostedService<NotificationOutboxProcessor>();


// Authorization
builder.Services.AddAuthorization(AuthorizationPolicies.AddPolicies);
builder.Services.AddScoped<PrismaDbContext>();

builder.Services.AddSingleton<MenuCacheTokenService>();
builder.Services.AddScoped<DocumentNumberHelper>();
builder.Services.AddScoped<PdfGeneratorService>();
builder.Services.AddScoped<IEmployeeService, EmployeeService>();

builder.Services.AddControllersWithViews();
builder.Services.AddHttpContextAccessor();
// repository
builder.Services.AddScoped<IInfrastrukturRepository, InfrastrukturRepository>();
builder.Services.AddScoped<IPermissionService, PermissionService>();
builder.Services.AddScoped<IBopPdfService,BopPdfService>();

builder.Services.AddScoped<ICaptchaService, CaptchaService>();
builder.Services.AddScoped<IResetPinService, ResetPinService>();
builder.Services.AddScoped<IOneTimeTokenService, OneTimeTokenService>();
builder.Services.AddScoped<ICreateNewPinService, CreateNewPinService>();
builder.Services.AddHttpClient();

builder.Services.AddMiniProfiler(options =>
{
    options.RouteBasePath = "/profiler"; 
    options.ColorScheme = StackExchange.Profiling.ColorScheme.Auto;
    options.TrackConnectionOpenClose = true;
}).AddEntityFramework();

var app = builder.Build();

// Inisialisasi direktori uploads
var uploadsPath = Path.Combine(app.Environment.WebRootPath, "uploads", "proyek", "logo");
if (!Directory.Exists(uploadsPath))
    Directory.CreateDirectory(uploadsPath);

uploadsPath = Path.Combine(app.Environment.WebRootPath, "uploads", "proyek", "denah");
if (!Directory.Exists(uploadsPath))
    Directory.CreateDirectory(uploadsPath);


if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Home/Error");
    app.UseHsts();
}

app.UseMiddleware<ErrorHandlerMiddleware>();



var disableHttpsRedirection = app.Configuration.GetValue<bool>("DisableHttpsRedirection") ||
    string.Equals(Environment.GetEnvironmentVariable("DISABLE_HTTPS_REDIRECTION"), "true", StringComparison.OrdinalIgnoreCase);

if (!disableHttpsRedirection)
{
    app.UseHttpsRedirection();
}
app.UseStaticFiles();

app.UseRouting();

app.UseAuthentication();
app.UseAuthorization();


app.UseSession();
app.UseMiniProfiler();
app.MapHub<NotificationHub>("/hubs/notifications");

// Middleware pengecekan claim KodeProyek & NamaProyek
app.Use(async (context, next) =>
{
    var endpoint = context.GetEndpoint();
    var isAnonymousEndpoint = endpoint?.Metadata?
        .GetMetadata<Microsoft.AspNetCore.Authorization.IAllowAnonymous>() != null;

    if (isAnonymousEndpoint)
    {
        await next();
        return;
    }

    var path = context.Request.Path;

    // BYPASS: static assets, favicon, dll
    if (path.StartsWithSegments("/css") ||
        path.StartsWithSegments("/js") ||
        path.StartsWithSegments("/lib") ||
        path.StartsWithSegments("/images") ||
        path.StartsWithSegments("/favicon.ico"))
    {
        await next();
        return;
    }

    // BYPASS: SignalR hub (sangat penting agar koneksi SignalR tidak terblokir)
    if (path.StartsWithSegments("/hubs/notifications"))
    {
        await next();
        return;
    }

    // Jika belum login, biarkan auth yang handle
    var isAuthenticated = context.User?.Identity?.IsAuthenticated == true;
    if (!isAuthenticated)
    {
        await next();
        return;
    }

    var hasKodeProyek = context.User.Claims.Any(c => c.Type == "KodeProyek");
    var hasNamaProyek = context.User.Claims.Any(c => c.Type == "NamaProyek");

    bool isAllowedPath =
        path.StartsWithSegments("/Login", StringComparison.OrdinalIgnoreCase) ||
        path.StartsWithSegments("/Auth/Login", StringComparison.OrdinalIgnoreCase) ||
        path.StartsWithSegments("/MsProyek", StringComparison.OrdinalIgnoreCase);

    if (!isAllowedPath && (!hasKodeProyek || !hasNamaProyek))
    {
        var basePath = context.Request.PathBase.HasValue ? context.Request.PathBase.Value : "";
        context.Response.Redirect($"{basePath}/MsProyek");
        return;
    }

    await next();
});

// Map controller routes
app.MapControllerRoute(
    name: "default",
    pattern: "{controller=Home}/{action=Index}/{id?}",
    defaults: new { controller = "Home", action = "Index" });

// Setelah app dibuat, konfigurasi HttpContextHelper
HttpContextHelper.Configure(app.Services.GetRequiredService<IHttpContextAccessor>());
NotificationHelper.Configure(app.Services); 

// Jalankan aplikasi
app.Run();