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

    /// <summary>First calendar day the chart covers (today minus 13).</summary>
    public static DateTime FirstDay => DateTime.Today.AddDays(1 - Span);

    /// <summary>Groups ledger rows into one entry per calendar day, oldest first, with zero-filled gaps.</summary>
    public static List<FlowDay> Build(IEnumerable<Data.TransactionRow> rows)
    {
        var byDay = rows.GroupBy(r => r.CreatedAt.Date).ToDictionary(g => g.Key);
        var first = FirstDay;
        var days = new List<FlowDay>(Span);
        for (var i = 0; i < Span; i++)
        {
            var d = first.AddDays(i);
            var list = byDay.TryGetValue(d, out var g) ? g.AsEnumerable() : [];
            days.Add(new FlowDay
            {
                Date = d,
                StockIn = list.Where(r => r.ChangeType == "IN").Sum(r => r.SignedQuantity),
                StockOut = list.Where(r => r.ChangeType == "OUT").Sum(r => -r.SignedQuantity),
                Adjusted = list.Where(r => r.ChangeType == "ADJUSTMENT").Sum(r => r.SignedQuantity),
            });
        }
        return days;
    }
}
