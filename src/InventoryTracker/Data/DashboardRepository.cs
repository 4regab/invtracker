namespace InventoryTracker.Data;

public sealed class DashboardRepository(Db db)
{
    public Task<DashboardSummary> GetSummaryAsync() =>
        db.ExecuteSingleAsync<DashboardSummary>("sp_GetDashboardSummary");

    /// <summary>Latest movements, newest first.</summary>
    public Task<IReadOnlyList<TransactionRow>> GetRecentMovementsAsync(int count = 8) =>
        db.QueryAsync<TransactionRow>(
            "SELECT TransactionId, CreatedAt, ProductId, SKU, ProductName, LocationId, LocationName, AdminId, AdminName, " +
            "ChangeType, QuantityChanged, SignedQuantity, StockBefore, StockAfter, Notes FROM vw_TransactionHistory " +
            "ORDER BY CreatedAt DESC, TransactionId DESC OFFSET 0 ROWS FETCH NEXT @count ROWS ONLY", new { count });

    /// <summary>Stock value of active products grouped by category, biggest first.</summary>
    public Task<IReadOnlyList<CategoryValue>> GetValueByCategoryAsync() =>
        db.QueryAsync<CategoryValue>(
            "SELECT CategoryName, SUM(StockValue) AS StockValue, COUNT(*) AS ProductCount FROM vw_InventoryOverview " +
            "WHERE IsActive = 1 GROUP BY CategoryName ORDER BY SUM(StockValue) DESC, CategoryName");
}
