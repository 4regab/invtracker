namespace InventoryTracker.Services;

/// <summary>
/// Lets any page open the single "Record stock movement" sheet (rendered once in MainLayout)
/// and lets pages refresh when a movement was saved. Scoped per circuit.
/// </summary>
public sealed class StockMovementLauncher
{
    /// <summary>Raised by <see cref="Open"/>. Arguments: preselected product id (or null), preselected change type "IN" | "OUT" | "ADJUSTMENT" (or null).</summary>
    public event Action<int?, string?>? Opened;

    /// <summary>Raised by <see cref="NotifyRecorded"/> after a movement is saved. Pages reload their data.</summary>
    public event Action? Recorded;

    public void Open(int? productId = null, string? changeType = null) => Opened?.Invoke(productId, changeType);

    /// <summary>Called by StockMovementSheet after sp_RecordStockMovement succeeds.</summary>
    public void NotifyRecorded() => Recorded?.Invoke();
}
