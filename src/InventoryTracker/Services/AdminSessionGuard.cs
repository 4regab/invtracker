using System.Collections.Concurrent;
using System.Security.Claims;
using InventoryTracker.Data;

namespace InventoryTracker.Services;

/// <summary>
/// Checks that the signed-in admin is still active (sp_GetAdminStatus). Used by the cookie and by open Blazor circuits,
/// so a deactivated admin loses access within about a minute instead of keeping a session for 8 hours.
/// </summary>
public sealed class AdminSessionGuard(IServiceScopeFactory scopes, ILogger<AdminSessionGuard> log)
{
    private static readonly long RecheckMs = 60_000;

    // AdminId -> time of the last "active" answer. Only active answers are kept, so a reactivated admin is never blocked by a stale entry.
    // ponytail: one entry per admin that has signed in, never pruned. Fine for a handful of admins.
    private readonly ConcurrentDictionary<int, long> lastActive = new();

    /// <summary>
    /// True when the admin in <paramref name="user"/> exists and is active. Without <paramref name="force"/> a recent "active"
    /// answer (under 60 seconds old) is reused, so the database is asked at most once a minute per admin.
    /// If the database cannot be reached the session is kept: stock writes still check the admin inside sp_RecordStockMovement.
    /// </summary>
    public async Task<bool> IsActiveAsync(ClaimsPrincipal user, bool force = false)
    {
        if (!int.TryParse(user.FindFirstValue(ClaimTypes.NameIdentifier), out var id)) return false;

        var now = Environment.TickCount64;
        if (!force && lastActive.TryGetValue(id, out var seen) && now - seen < RecheckMs) return true;

        try
        {
            await using var scope = scopes.CreateAsyncScope();
            var active = await scope.ServiceProvider.GetRequiredService<AdminRepository>().IsActiveAsync(id);
            if (active) lastActive[id] = now;
            else lastActive.TryRemove(id, out _);
            return active;
        }
        catch (AppException ex)
        {
            log.LogWarning(ex, "Could not check admin {AdminId}; keeping the session.", id);
            return true;
        }
    }
}
