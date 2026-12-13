namespace InventoryTracker.Components.Catalog;

/// <summary>Soft colour pairs for avatar tiles and dots. The class strings are written out in full so Tailwind can find them.</summary>
public static class CatalogPalette
{
    private static readonly string[] Tiles =
    [
        "bg-[oklch(0.93_0.05_160)] text-[oklch(0.35_0.08_160)]",
        "bg-[oklch(0.93_0.04_250)] text-[oklch(0.38_0.1_255)]",
        "bg-[oklch(0.94_0.07_85)] text-[oklch(0.42_0.1_65)]",
        "bg-[oklch(0.94_0.04_28)] text-[oklch(0.45_0.14_28)]",
        "bg-[oklch(0.94_0.04_320)] text-[oklch(0.4_0.1_320)]",
        "bg-[oklch(0.94_0.04_200)] text-[oklch(0.38_0.07_205)]",
        "bg-[oklch(0.94_0.04_50)] text-[oklch(0.42_0.09_50)]",
        "bg-[oklch(0.94_0.05_120)] text-[oklch(0.38_0.08_125)]",
    ];

    private static readonly string[] Dots =
    [
        "bg-[oklch(0.6_0.12_160)]",
        "bg-[oklch(0.6_0.13_255)]",
        "bg-[oklch(0.74_0.15_80)]",
        "bg-[oklch(0.58_0.16_28)]",
        "bg-[oklch(0.58_0.12_320)]",
        "bg-[oklch(0.62_0.09_205)]",
        "bg-[oklch(0.62_0.11_50)]",
        "bg-[oklch(0.62_0.11_125)]",
    ];

    public const string MutedTile = "bg-sunken text-ink-soft";

    public static string Tile(int seed) => Tiles[Math.Abs(seed) % Tiles.Length];

    public static string Dot(int seed) => Dots[Math.Abs(seed) % Dots.Length];
}
