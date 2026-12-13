namespace InventoryTracker.Data;

public sealed class DashboardRepository(Db db)
{
    /// <summary>Calls sp_GetDashboardSummary.</summary>
    public Task<DashboardSummary> GetSummaryAsync() =>
        db.ExecuteSingleAsync<DashboardSummary>("sp_GetDashboardSummary");

    /// <summary>Calls sp_GetRecentMovements. Latest movements, newest first.</summary>
    public Task<IReadOnlyList<TransactionRow>> GetRecentMovementsAsync(int count = 8) =>
        db.ExecuteListAsync<TransactionRow>("sp_GetRecentMovements", new { Count = count });

    /// <summary>Calls sp_GetStockFlow. One row per day for the last <paramref name="days"/> days (1 to 90), oldest first, empty days as zeros.</summary>
    public Task<IReadOnlyList<StockFlowRow>> GetStockFlowAsync(int days = 14) =>
        db.ExecuteListAsync<StockFlowRow>("sp_GetStockFlow", new { Days = days });

    /// <summary>Calls sp_GetStockValueByCategory. Active-product stock value per category, biggest first.</summary>
    public Task<IReadOnlyList<CategoryValue>> GetValueByCategoryAsync() =>
        db.ExecuteListAsync<CategoryValue>("sp_GetStockValueByCategory");
}