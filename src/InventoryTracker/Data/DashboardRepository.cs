namespace InventoryTracker.Data;

public sealed class DashboardRepository(Db db)
{
    /// <summary>Calls sp_GetDashboardSummary.</summary>
    public Task<DashboardSummary> GetSummaryAsync() =>
        db.ExecuteSingleAsync<DashboardSummary>("sp_GetDashboardSummary");

    /// <summary>Calls sp_GetRecentMovements. Latest movements, newest first.</summary>
    public Task<IReadOnlyList<TransactionRow>> GetRecentMovementsAsync(int count = 8) =>
        db.ExecuteListAsync<TransactionRow>("sp_GetRecentMovements", new { Count = count });

    /// <summary>Calls sp_GetStockValueByCategory. Active-product stock value per category, biggest first.</summary>
    public Task<IReadOnlyList<CategoryValue>> GetValueByCategoryAsync() =>
        db.ExecuteListAsync<CategoryValue>("sp_GetStockValueByCategory");
}