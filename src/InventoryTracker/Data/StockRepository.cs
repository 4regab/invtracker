namespace InventoryTracker.Data;

public sealed class StockRepository(Db db)
{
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

    /// <summary>Calls sp_GetLowStockAlerts. Active products at or below their reorder level, empty shelves first, then biggest shortage.</summary>
    public Task<IReadOnlyList<LowStockAlert>> GetLowStockAsync() =>
        db.ExecuteListAsync<LowStockAlert>("sp_GetLowStockAlerts");

    /// <summary>Calls sp_GetLowStockAlerts and counts the rows (LOW plus OUT). Used for the nav badge.</summary>
    public async Task<int> GetLowStockCountAsync() => (await GetLowStockAsync()).Count;

    /// <summary>Calls sp_GetTransactionHistory. One page of history, newest first. Page is 1-based. Total is the count for the whole filter.</summary>
    public async Task<PagedResult<TransactionRow>> GetTransactionsAsync(TransactionFilter? filter, int page = 1, int pageSize = 20)
    {
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 200);
        var items = await db.ExecuteListAsync<TransactionRow>("sp_GetTransactionHistory", Args(filter, page, pageSize));
        return new PagedResult<TransactionRow>(items, items.Count > 0 ? items[0].TotalCount : 0);
    }

    /// <summary>Calls sp_GetTransactionTotals. One row of totals (IN, OUT, ADJUSTMENT) for everything that matches the filter.</summary>
    public Task<TransactionTotals> GetTransactionTotalsAsync(TransactionFilter? filter) =>
        db.ExecuteSingleAsync<TransactionTotals>("sp_GetTransactionTotals", new
        {
            Search = string.IsNullOrWhiteSpace(filter?.Search) ? null : filter.Search.Trim(),
            ChangeType = string.IsNullOrWhiteSpace(filter?.ChangeType) ? null : filter.ChangeType,
            filter?.ProductId,
            filter?.LocationId,
            FromDate = filter?.From?.ToDateTime(TimeOnly.MinValue),
            ToDate = filter?.To?.ToDateTime(TimeOnly.MinValue),
        });

    /// <summary>Calls sp_GetTransactionHistory with page size 0 (all rows), newest first. Used for the CSV export.</summary>
    // ponytail: loads all rows into memory. Fine for a small store; switch to Dapper QueryUnbufferedAsync if history grows past ~100k rows.
    public Task<IReadOnlyList<TransactionRow>> ListTransactionsAsync(TransactionFilter? filter) =>
        db.ExecuteListAsync<TransactionRow>("sp_GetTransactionHistory", Args(filter, 1, 0));

    private static object Args(TransactionFilter? f, int page, int pageSize) => new
    {
        Search = string.IsNullOrWhiteSpace(f?.Search) ? null : f.Search.Trim(),
        ChangeType = string.IsNullOrWhiteSpace(f?.ChangeType) ? null : f.ChangeType,
        f?.ProductId,
        f?.LocationId,
        FromDate = f?.From?.ToDateTime(TimeOnly.MinValue),
        ToDate = f?.To?.ToDateTime(TimeOnly.MinValue),
        PageNumber = page,
        PageSize = pageSize,
    };
}