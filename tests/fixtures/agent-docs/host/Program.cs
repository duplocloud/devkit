using System.Net;
using System.Runtime.Loader;
using System.Security.Claims;
using System.Text.Encodings.Web;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Mvc.ApplicationParts;
using Microsoft.Extensions.Options;

// Usage: dotnet host.dll <extension.dll>…  Serves the extensions and prints "listening <address>".
var builder = WebApplication.CreateBuilder();
builder.Logging.ClearProviders();
builder.WebHost.ConfigureKestrel(kestrel => kestrel.Listen(IPAddress.Loopback, 0));
builder.Services.AddAuthentication("Test").AddScheme<AuthenticationSchemeOptions, TestUser>("Test", null);
builder.Services.AddAuthorization(options => options.AddPolicy("AuthenticatedOnly", policy => policy.RequireAuthenticatedUser()));

// The fixture has actions with two bodies, on purpose. ASP.NET refuses to start with them when it looks for body parameters.
var mvc = builder.Services.AddControllers().ConfigureApiBehaviorOptions(api => api.SuppressInferBindingSourcesForParameters = true);
foreach (var path in args)
{
    // From a stream, as the platform loads it, so the assembly has no file path.
    using var dll = new MemoryStream(File.ReadAllBytes(path));
    mvc.PartManager.ApplicationParts.Add(new AssemblyPart(new AssemblyLoadContext(path).LoadFromStream(dll)));
}

var app = builder.Build();
app.UseAuthentication();
app.UseAuthorization();
app.MapControllers();
await app.StartAsync();
Console.WriteLine($"listening {app.Urls.Single()}");
await app.WaitForShutdownAsync();

/// <summary>Signs in anyone who sends X-Test-User.</summary>
internal sealed class TestUser(IOptionsMonitor<AuthenticationSchemeOptions> options, ILoggerFactory logger, UrlEncoder encoder)
    : AuthenticationHandler<AuthenticationSchemeOptions>(options, logger, encoder)
{
    protected override Task<AuthenticateResult> HandleAuthenticateAsync()
    {
        if (!Request.Headers.TryGetValue("X-Test-User", out var name)) return Task.FromResult(AuthenticateResult.NoResult());
        var user = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypes.Name, name.ToString())], Scheme.Name));
        return Task.FromResult(AuthenticateResult.Success(new AuthenticationTicket(user, Scheme.Name)));
    }
}
