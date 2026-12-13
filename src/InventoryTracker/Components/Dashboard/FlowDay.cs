namespace InventoryTracker.Components.Dashboard;

/// <summary>One calendar day of stock movement, for the Stock flow chart. Public settable so it can be carried by [PersistentState].</summary>
public sealed class FlowDay
{
    public DateTime Date { get; set; }
    /// <summary>Units received (sum of IN rows).</summary>
    public int StockIn { get; set; }
    /// <summary>Units removed (sum of OUT rows, positive number).</summary>
    public int StockOut { get; set; }
    /// <summary>Net units from stock counts (sum of ADJUSTMENT rows, can be negative).</summary>
    public int Adjusted { get; set; }

    public int Net => StockIn - StockOut + Adjusted;

    public const int Span = 14;

    /// <summary>Maps the rows of sp_GetStockFlow (one per day, oldest first, empty days already zero) to chart days.</summary>
    public static List<FlowDay> Build(IEnumerable<Data.StockFlowRow> rows) =>
        [.. rows.Select(r => new FlowDay { Date = r.Day, StockIn = r.StockIn, StockOut = r.StockOut, Adjusted = r.AdjustNet })];
}
