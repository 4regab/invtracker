using System.Globalization;
using System.Text;
using InventoryTracker;
using InventoryTracker.Data;

// Namespace is Microsoft.AspNetCore.Builder so Program.cs needs only one line: app.MapExportEndpoints();
namespace Microsoft.AspNetCore.Builder;

public static class ExportEndpoints
{
    private static readonly string[] Header =
        ["Date", "Reference", "SKU", "Product", "Type", "Quantity", "Signed Quantity", "Stock Before", "Stock After", "Location", "Admin", "Notes"];

    /// <summary>
    /// GET /export/transactions.csv?q=&amp;type=in|out|adjustment&amp;loc=&amp;from=yyyy-MM-dd&amp;to=yyyy-MM-dd
    /// Same filters as the Stock movements page. Signed-in users only.
    /// </summary>
    public static IEndpointRouteBuilder MapExportEndpoints(this IEndpointRouteBuilder app)
    {
        app.MapGet("/export/transactions.csv", async (HttpContext context, StockRepository stock) =>
        {
            if (!TryReadFilter(context.Request.Query, out var filter, out var problem))
                return Results.Text(problem, "text/plain", statusCode: StatusCodes.Status400BadRequest);

            var rows = await stock.ListTransactionsAsync(filter);

            var sb = new StringBuilder(rows.Count * 120 + 200);
            AppendRow(sb, Header);
            foreach (var t in rows)
            {
                AppendRow(sb,
                [
                    t.CreatedAt.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture),
                    t.ReferenceNo,
                    t.SKU,
                    t.ProductName,
                    Fmt.ChangeTypeLabel(t.ChangeType),
                    Num(t.QuantityChanged),
                    Num(t.SignedQuantity),
                    Num(t.StockBefore),
                    Num(t.StockAfter),
                    t.LocationName,
                    t.AdminName,
                    t.Notes ?? "",
                ], numericFrom: 5, numericTo: 8);
            }

            // UTF-8 with a byte-order mark so Excel reads accented letters and the peso sign correctly.
            var bytes = new UTF8Encoding(encoderShouldEmitUTF8Identifier: true).GetPreamble()
                .Concat(Encoding.UTF8.GetBytes(sb.ToString())).ToArray();

            context.Response.Headers.CacheControl = "no-store";
            return Results.File(bytes, "text/csv; charset=utf-8", $"stock-movements-{DateTime.Now:yyyyMMdd-HHmm}.csv");
        })
        .RequireAuthorization();

        return app;
    }

    private static bool TryReadFilter(IQueryCollection query, out TransactionFilter filter, out string problem)
    {
        filter = new TransactionFilter();
        problem = "";

        var search = query["q"].ToString().Trim();
        if (search.Length > 100) { problem = "Search text is too long."; return false; }

        string? changeType = null;
        var typeText = query["type"].ToString().Trim();
        if (typeText.Length > 0)
        {
            changeType = typeText.ToUpperInvariant() switch { "IN" => "IN", "OUT" => "OUT", "ADJUSTMENT" => "ADJUSTMENT", _ => null };
            if (changeType is null) { problem = "type must be in, out or adjustment."; return false; }
        }

        int? locationId = null;
        var locText = query["loc"].ToString().Trim();
        if (locText.Length > 0)
        {
            if (!int.TryParse(locText, NumberStyles.None, CultureInfo.InvariantCulture, out var l) || l < 1) { problem = "loc must be a location id."; return false; }
            locationId = l;
        }

        if (!TryDate(query["from"].ToString(), out var from)) { problem = "from must be a date like 2025-03-14."; return false; }
        if (!TryDate(query["to"].ToString(), out var to)) { problem = "to must be a date like 2025-03-14."; return false; }

        filter = new TransactionFilter(
            Search: search.Length == 0 ? null : search,
            ChangeType: changeType,
            LocationId: locationId,
            From: from,
            To: to);
        return true;
    }

    /// <summary>Empty is fine (no filter). Anything else must be yyyy-MM-dd.</summary>
    private static bool TryDate(string text, out DateOnly? date)
    {
        date = null;
        text = text.Trim();
        if (text.Length == 0) return true;
        if (!DateOnly.TryParseExact(text, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed)) return false;
        date = parsed;
        return true;
    }

    private static string Num(int n) => n.ToString(CultureInfo.InvariantCulture);

    /// <summary>Cells numericFrom..numericTo are numbers and are written as-is (a leading minus is a sign, not a formula).</summary>
    private static void AppendRow(StringBuilder sb, string[] cells, int numericFrom = -1, int numericTo = -1)
    {
        for (var i = 0; i < cells.Length; i++)
        {
            if (i > 0) sb.Append(',');
            sb.Append(i >= numericFrom && i <= numericTo ? cells[i] : Quote(cells[i]));
        }
        sb.Append("\r\n");
    }

    private static string Quote(string value)
    {
        // CSV injection guard: Excel and Sheets run cells that start with these characters as formulas.
        if (value.Length > 0 && value[0] is '=' or '+' or '-' or '@' or '\t' or '\r') value = "'" + value;
        return value.AsSpan().IndexOfAny(",\"\r\n") >= 0 ? "\"" + value.Replace("\"", "\"\"") + "\"" : value;
    }
}
