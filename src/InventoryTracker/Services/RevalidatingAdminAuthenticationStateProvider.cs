using Microsoft.AspNetCore.Components.Authorization;
using Microsoft.AspNetCore.Components.Server;

namespace InventoryTracker.Services;

/// <summary>
/// Re-checks the admin every minute for each open Blazor circuit. When the admin was deactivated the user becomes anonymous
/// and the router sends them to /login.
/// </summary>
public sealed class RevalidatingAdminAuthenticationStateProvider(ILoggerFactory loggerFactory, AdminSessionGuard guard)
    : RevalidatingServerAuthenticationStateProvider(loggerFactory)
{
    protected override TimeSpan RevalidationInterval => TimeSpan.FromMinutes(1);

    protected override Task<bool> ValidateAuthenticationStateAsync(AuthenticationState authenticationState, CancellationToken cancellationToken) =>
        guard.IsActiveAsync(authenticationState.User, force: true);
}
