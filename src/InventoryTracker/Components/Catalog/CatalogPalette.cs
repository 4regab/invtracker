namespace InventoryTracker.Components.Catalog;

/// <summary>
/// The one colour set for categories (and other catalog rows): tiles, dots and the dashboard donut all read from here, keyed by id.
/// No red, amber or ledger green: those hues mean Out, Low and OK on every page.
/// The class strings are written out in full so Tailwind can find them. Tiles, Dots and Colors must stay in the same order.
/// </summary>
public static class CatalogPalette
{
    private static readonly string[] Tiles =
    [
        "bg-[oklch(0.94_0.04_195)] text-[oklch(0.38_0.07_195)]", // teal
        "bg-[oklch(0.93_0.04_255)] text-[oklch(0.38_0.1_255)]", // blue
        "bg-[oklch(0.94_0.04_300)] text-[oklch(0.4_0.1_300)]", // violet
        "bg-[oklch(0.94_0.04_340)] text-[oklch(0.4_0.1_340)]", // plum
        "bg-[oklch(0.94_0.04_115)] text-[oklch(0.38_0.08_120)]", // olive
        "bg-[oklch(0.94_0.04_225)] text-[oklch(0.38_0.08_225)]", // cyan
        "bg-[oklch(0.93_0.025_65)] text-[oklch(0.4_0.06_60)]", // brown
        "bg-[oklch(0.93_0.015_250)] text-[oklch(0.4_0.03_250)]", // slate
    ];

    private static readonly string[] Dots =
    [
        "bg-[oklch(0.6_0.09_195)]",
        "bg-[oklch(0.6_0.13_255)]",
        "bg-[oklch(0.6_0.13_300)]",
        "bg-[oklch(0.6_0.13_340)]",
        "bg-[oklch(0.64_0.11_120)]",
        "bg-[oklch(0.64_0.1_225)]",
        "bg-[oklch(0.55_0.06_60)]",
        "bg-[oklch(0.58_0.03_250)]",
    ];

    // The same hues as Dots, as plain colour values for SVG fills and inline styles.
    private static readonly string[] Colors =
    [
        "oklch(0.6 0.09 195)",
        "oklch(0.6 0.13 255)",
        "oklch(0.6 0.13 300)",
        "oklch(0.6 0.13 340)",
        "oklch(0.64 0.11 120)",
        "oklch(0.64 0.1 225)",
        "oklch(0.55 0.06 60)",
        "oklch(0.58 0.03 250)",
    ];

    public const string MutedTile = "bg-sunken text-ink-soft";

    public static string Tile(int seed) => Tiles[Math.Abs(seed) % Tiles.Length];

    public static string Dot(int seed) => Dots[Math.Abs(seed) % Dots.Length];

    public static string Color(int seed) => Colors[Math.Abs(seed) % Colors.Length];
}
