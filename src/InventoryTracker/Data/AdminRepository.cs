using Microsoft.AspNetCore.Identity;

namespace InventoryTracker.Data;

public sealed class AdminRepository(Db db, IPasswordHasher<AdminAccount> hasher)
{
    // Verified when the email is unknown, so a miss takes as long as a wrong password.
    private static readonly Lazy<string> DummyHash = new(() => new PasswordHasher<AdminAccount>().HashPassword(new AdminAccount(), "not-a-real-password"));

    /// <summary>Returns the admin when email and password match, otherwise null (same result for both failures).</summary>
    public async Task<AdminAccount?> ValidateCredentialsAsync(string email, string password)
    {
        var admin = await db.ExecuteFirstOrDefaultAsync<AdminAccount>("sp_GetAdminForLogin", new { Email = email.Trim() });
        var result = hasher.VerifyHashedPassword(admin ?? new AdminAccount(), admin?.PasswordHash ?? DummyHash.Value, password);
        return admin is not null && result != PasswordVerificationResult.Failed ? admin : null;
    }

    /// <summary>Hashes the password and calls sp_RegisterAdmin. Returns the new AdminId. Duplicate email throws AppException (50002).</summary>
    public Task<int> RegisterAsync(string fullName, string email, string password) =>
        db.ExecuteSingleAsync<int>("sp_RegisterAdmin", new
        {
            FullName = fullName,
            Email = email,
            PasswordHash = hasher.HashPassword(new AdminAccount(), password),
        });

    public Task<IReadOnlyList<AdminListItem>> ListAsync() =>
        db.QueryAsync<AdminListItem>("SELECT AdminId, FullName, Email, CreatedAt FROM vw_AdminList ORDER BY FullName");
}
