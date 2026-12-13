using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;

namespace InventoryTracker.Data;

/// <summary>A business-rule error. The message is safe to show to the user.</summary>
public sealed class AppException(string message, int? code = null) : Exception(message)
{
    /// <summary>SQL error number (50001 not found, 50002 duplicate, 50003 not enough stock, 50004 in use, 50005 invalid input, 50006 archived, 50007 stock history is read-only), or null.</summary>
    public int? Code { get; } = code;
}

/// <summary>
/// The only place that opens SQL connections. Repositories read from vw_* views with parameterised SQL
/// and write through sp_* procedures. Business errors (50000-50099) become <see cref="AppException"/>;
/// any other SQL failure is logged and becomes a generic <see cref="AppException"/>.
/// </summary>
public sealed class Db(IConfiguration config, ILogger<Db> log)
{
    private readonly string _connectionString = config.GetConnectionString("Default")
        ?? throw new InvalidOperationException("Missing connection string 'ConnectionStrings:Default'.");

    public Task<IReadOnlyList<T>> QueryAsync<T>(string sql, object? args = null) =>
        RunAsync(async c => (IReadOnlyList<T>)(await c.QueryAsync<T>(new CommandDefinition(sql, args))).AsList());

    public Task<T?> QueryFirstOrDefaultAsync<T>(string sql, object? args = null) =>
        RunAsync(c => c.QueryFirstOrDefaultAsync<T>(new CommandDefinition(sql, args)));

    public Task<T> QuerySingleAsync<T>(string sql, object? args = null) =>
        RunAsync(c => c.QuerySingleAsync<T>(new CommandDefinition(sql, args)));

    /// <summary>EXEC a procedure that returns no rows.</summary>
    public Task ExecuteAsync(string proc, object? args = null) =>
        RunAsync(c => c.ExecuteAsync(new CommandDefinition(proc, args, commandType: CommandType.StoredProcedure)));

    /// <summary>EXEC a procedure that returns exactly one row (for example a new id or a summary).</summary>
    public Task<T> ExecuteSingleAsync<T>(string proc, object? args = null) =>
        RunAsync(c => c.QuerySingleAsync<T>(new CommandDefinition(proc, args, commandType: CommandType.StoredProcedure)));

    /// <summary>EXEC a procedure that returns zero or one row.</summary>
    public Task<T?> ExecuteFirstOrDefaultAsync<T>(string proc, object? args = null) =>
        RunAsync(c => c.QueryFirstOrDefaultAsync<T>(new CommandDefinition(proc, args, commandType: CommandType.StoredProcedure)));

    /// <summary>Escapes a user search term for use in LIKE ... ESCAPE '\'.</summary>
    public static string Like(string term) =>
        "%" + term.Trim().Replace("\\", "\\\\").Replace("%", "\\%").Replace("_", "\\_").Replace("[", "\\[") + "%";

    private async Task<T> RunAsync<T>(Func<SqlConnection, Task<T>> work)
    {
        try
        {
            await using var connection = new SqlConnection(_connectionString);
            await connection.OpenAsync();
            return await work(connection);
        }
        catch (SqlException ex) when (ex.Number is >= 50000 and <= 50099)
        {
            throw new AppException(ex.Message, ex.Number);
        }
        catch (SqlException ex)
        {
            log.LogError(ex, "SQL error {Number}", ex.Number);
            throw new AppException("Something went wrong while reading or saving data. Please try again.");
        }
    }
}
