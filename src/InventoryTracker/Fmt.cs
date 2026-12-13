using System.Globalization;

namespace InventoryTracker;

/// <summary>Display formatting. Always uses en-PH so output does not depend on the browser or server culture.</summary>
public static class Fmt
{
    public static readonly CultureInfo Ph = CultureInfo.GetCultureInfo("en-PH");

    /// <summary>₱1,234.50</summary>
    public static string Peso(decimal value) => value.ToString("C2", Ph);

    /// <summary>₱1,235 (no centavos, for large summary numbers)</summary>
    public static string PesoWhole(decimal value) => value.ToString("C0", Ph);

    /// <summary>1,234</summary>
    public static string Number(int value) => value.ToString("N0", Ph);

    /// <summary>+12, −3 (real minus sign, U+2212, so digits line up) or 0. The CSV export does not use this and keeps "-".</summary>
    public static string Signed(int value) => value > 0 ? "+" + Number(value) : value < 0 ? "\u2212" + Number(-value) : "0";

    /// <summary>14 Mar 2025</summary>
    public static string Date(DateTime value) => value.ToString("d MMM yyyy", Ph);

    /// <summary>14 Mar 2025, 3:05 PM</summary>
    public static string Stamp(DateTime value) => value.ToString("d MMM yyyy, h:mm tt", Ph);

    /// <summary>"just now", "5 min ago", "3 h ago", "yesterday", "4 days ago", then a date.</summary>
    public static string Ago(DateTime value)
    {
        var span = DateTime.Now - value;
        if (span < TimeSpan.Zero) return Stamp(value);
        if (span.TotalMinutes < 1) return "just now";
        if (span.TotalMinutes < 60) return $"{(int)span.TotalMinutes} min ago";
        if (span.TotalHours < 24) return $"{(int)span.TotalHours} h ago";
        if (span.TotalDays < 2) return "yesterday";
        if (span.TotalDays < 7) return $"{(int)span.TotalDays} days ago";
        return Date(value);
    }

    /// <summary>
    /// Initials of a person: first letter of the first word plus first letter of the last word, uppercase.
    /// "Juan Dela Cruz" gives "JC", "Maria Santos" gives "MS", "Juan" gives "J". Words with no letter are skipped. No letters gives "?".
    /// </summary>
    public static string Initials(string? name)
    {
        var letters = (name ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .Select(w => w.FirstOrDefault(char.IsLetter))
            .Where(c => c != default)
            .ToArray();
        if (letters.Length == 0) return "?";
        return (letters.Length == 1 ? letters[0].ToString() : $"{letters[0]}{letters[^1]}").ToUpperInvariant();
    }

    /// <summary>"Stock in", "Stock out" or "Adjustment".</summary>
    public static string ChangeTypeLabel(string changeType) => changeType switch
    {
        "IN" => "Stock in",
        "OUT" => "Stock out",
        _ => "Adjustment",
    };
}
