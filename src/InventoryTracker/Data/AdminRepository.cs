using Microsoft.AspNetCore.Identity;

namespace InventoryTracker.Data;

public sealed class AdminRepository(Db db, IPasswordHasher<AdminAccount> hasher)
{
    // Verified when the email is unknown, so a miss takes as long as a wrong password.
    private static readonly Lazy<string> DummyHash = new(() => new PasswordHasher<AdminAccount>().HashPassword(new AdminAccount(), "not-a-real-password"));

    /// <summary>
    /// Calls sp_GetAdminForLogin. Returns the admin when email and password match and the admin is active,
    /// otherwise null (same result for every failure, including an inactive admin).
    /// </summary>
    public async Task<AdminAccount?> ValidateCredentialsAsync(string email, string password)
    {
        var admin = await db.ExecuteFirstOrDefaultAsync<AdminAccount>("sp_GetAdminForLogin", new { Email = email.Trim() });
        var result = hasher.VerifyHashedPassword(admin ?? new AdminAccount(), admin?.PasswordHash ?? DummyHash.Value, password);
        return admin is { IsActive: true } && result != PasswordVerificationResult.Failed ? admin : null;
    }

    /// <summary>Hashes the password and calls sp_RegisterAdmin. Returns the new AdminId. Duplicate email throws AppException (50002).</summary>
    public Task<int> RegisterAsync(string fullName, string email, string password) =>
        db.ExecuteSingleAsync<int>("sp_RegisterAdmin", new
        {
            FullName = fullName,
            Email = email,
            PasswordHash = hasher.HashPassword(new AdminAccount(), password),
        });

    /// <summary>
    /// Calls sp_GetAdminStatus. Returns true when the admin exists and is active. Used to sign out a deactivated admin
    /// whose cookie or open circuit is still valid.
    /// </summary>
    public async Task<bool> IsActiveAsync(int adminId) =>
        (await db.ExecuteFirstOrDefaultAsync<AdminStatus>("sp_GetAdminStatus", new { AdminId = adminId })) is { IsActive: true };

    /// <summary>Calls sp_GetAdmins.</summary>
    public Task<IReadOnlyList<AdminListItem>> ListAsync() =>
        db.ExecuteListAsync<AdminListItem>("sp_GetAdmins");

    /// <summary>
    /// Calls sp_SetAdminActive. Throws AppException (50005) when deactivating yourself or the last active admin,
    /// 50001 when the admin does not exist.
    /// </summary>
    public Task SetActiveAsync(int adminId, bool isActive, int actingAdminId) =>
        db.ExecuteAsync("sp_SetAdminActive", new { AdminId = adminId, IsActive = isActive, ActingAdminId = actingAdminId });

    /// <summary>Hashes the new password and calls sp_ChangeAdminPassword.</summary>
    public Task ChangePasswordAsync(int adminId, string newPassword) =>
        db.ExecuteAsync("sp_ChangeAdminPassword", new
        {
            AdminId = adminId,
            NewPasswordHash = hasher.HashPassword(new AdminAccount(), newPassword),
        });
}
