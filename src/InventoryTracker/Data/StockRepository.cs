using Dapper;

namespace InventoryTracker.Data;

public sealed class StockRepository(Db db)
{
    private const string TransactionColumns =
        "TransactionId, CreatedAt, ProductId, SKU, ProductName, LocationId, LocationName, AdminId, AdminName, " +
        "ChangeType, QuantityChanged, SignedQuantity, StockBefore, StockAfter, Notes";

    /// <summary>
    /// Calls sp_RecordStockMovement. For IN and OUT pass <paramref name="quantity"/> (above zero).
    /// For ADJUSTMENT pass <paramref name="countedStock"/> (the new counted total, zero or more, different from the current stock).
    /// Throws AppException for not enough stock (50003), archived product (50006), invalid input (50005).
    /// </summary>
    public Task<MovementResult> RecordMovementAsync(
        int productId, int locationId, int adminId, string changeType,
        int? quantity, int? countedStock, string? notes) =>
        db.ExecuteSingleAsync<MovementResult>("sp_RecordStockMovement", new
        {
            ProductId = productId,
            LocationId = locationId,
            AdminId = adminId,
            ChangeType = changeType,
            Quantity = quantity,
            CountedStock = countedStock,
            Notes = notes,
        });

    /// <summary>Active products at or below their reorder level, empty shelves first, then biggest shortage.</summary>
    public Task<IReadOnlyList<LowStockAlert>> GetLowStockAsync() =>
        db.QueryAsync<LowStockAlert>(
            "SELECT ProductId, SKU, ProductName, CategoryName, SupplierId, SupplierName, SupplierContact, SupplierEmail, SupplierPhone, " +
            "CurrentStock, ReorderLevel, ShortBy, StockStatus FROM vw_LowStockAlerts " +
            "ORDER BY CASE StockStatus WHEN 'OUT' THEN 0 ELSE 1 END, ShortBy DESC, ProductName");

    /// <summary>Number of rows in vw_LowStockAlerts (LOW plus OUT). Used for the nav badge.</summary>
    public Task<int> GetLowStockCountAsync() =>
        db.QuerySingleAsync<int>("SELECT COUNT(*) FROM vw_LowStockAlerts");

    /// <summary>One page of history, newest first. Page is 1-based. Total is the count for the whole filter.</summary>
    public async Task<PagedResult<TransactionRow>> GetTransactionsAsync(TransactionFilter? filter, int page = 1, int pageSize = 20)
    {
        var (where, args) = BuildWhere(filter);
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 200);
        args.Add("Offset", (page - 1) * pageSize);
        args.Add("PageSize", pageSize);

        var total = await db.QuerySingleAsync<int>($"SELECT COUNT(*) FROM vw_TransactionHistory{where}", args);
        var items = await db.QueryAsync<TransactionRow>(
            $"SELECT {TransactionColumns} FROM vw_TransactionHistory{where} " +
            "ORDER BY CreatedAt DESC, TransactionId DESC OFFSET @Offset ROWS FETCH NEXT @PageSize ROWS ONLY", args);
        return new PagedResult<TransactionRow>(items, total);
    }

    /// <summary>Every row for the filter, newest first. Used for the CSV export.</summary>
    // ponytail: loads all rows into memory. Fine for a small store; switch to Dapper QueryUnbufferedAsync if history grows past ~100k rows.
    public Task<IReadOnlyList<TransactionRow>> ListTransactionsAsync(TransactionFilter? filter)
    {
        var (where, args) = BuildWhere(filter);
        return db.QueryAsync<TransactionRow>(
            $"SELECT {TransactionColumns} FROM vw_TransactionHistory{where} ORDER BY CreatedAt DESC, TransactionId DESC", args);
    }

    private static (string Where, DynamicParameters Args) BuildWhere(TransactionFilter? f)
    {
        var where = new List<string>();
        var args = new DynamicParameters();
        if (f is not null)
        {
            if (!string.IsNullOrWhiteSpace(f.Search))
            {
                where.Add("(SKU LIKE @Like ESCAPE '\\' OR ProductName LIKE @Like ESCAPE '\\' OR Notes LIKE @Like ESCAPE '\\')");
                args.Add("Like", Db.Like(f.Search));
            }
            if (!string.IsNullOrWhiteSpace(f.ChangeType)) { where.Add("ChangeType = @ChangeType"); args.Add("ChangeType", f.ChangeType); }
            if (f.ProductId is { } p) { where.Add("ProductId = @ProductId"); args.Add("ProductId", p); }
            if (f.LocationId is { } l) { where.Add("LocationId = @LocationId"); args.Add("LocationId", l); }
            if (f.From is { } from) { where.Add("CreatedAt >= @From"); args.Add("From", from.ToDateTime(TimeOnly.MinValue)); }
            if (f.To is { } to) { where.Add("CreatedAt < @ToExclusive"); args.Add("ToExclusive", to.AddDays(1).ToDateTime(TimeOnly.MinValue)); }
        }
        return (where.Count > 0 ? " WHERE " + string.Join(" AND ", where) : "", args);
    }
}
