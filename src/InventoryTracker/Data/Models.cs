namespace InventoryTracker.Data;

// Rows read from vw_* views and results of sp_* procedures. Property names match the SQL column names.
// ChangeType is "IN" | "OUT" | "ADJUSTMENT". StockStatus is "OK" | "LOW" | "OUT".

/// <summary>Login row from sp_GetAdminForLogin. Also the TUser type for PasswordHasher.</summary>
public sealed class AdminAccount
{
    public int Id { get; set; }
    public string FullName { get; set; } = "";
    public string Email { get; set; } = "";
    public string PasswordHash { get; set; } = "";
    /// <summary>False means the admin was deactivated and cannot sign in.</summary>
    public bool IsActive { get; set; } = true;
}

public sealed class AdminListItem
{
    public int AdminId { get; init; }
    public string FullName { get; init; } = "";
    public string Email { get; init; } = "";
    public bool IsActive { get; init; }
    public DateTime CreatedAt { get; init; }
}

public sealed class InventoryItem
{
    public int ProductId { get; init; }
    public string SKU { get; init; } = "";
    public string ProductName { get; init; } = "";
    public string? Description { get; init; }
    public int CategoryId { get; init; }
    public string CategoryName { get; init; } = "";
    public int? SupplierId { get; init; }
    public string? SupplierName { get; init; }
    public decimal UnitPrice { get; init; }
    public int CurrentStock { get; init; }
    public int ReorderLevel { get; init; }
    public decimal StockValue { get; init; }
    public string StockStatus { get; init; } = "OK";
    public bool IsActive { get; init; }
    public DateTime CreatedAt { get; init; }
}

public sealed class LowStockAlert
{
    public int ProductId { get; init; }
    public string SKU { get; init; } = "";
    public string ProductName { get; init; } = "";
    public string CategoryName { get; init; } = "";
    public int? SupplierId { get; init; }
    public string? SupplierName { get; init; }
    public string? SupplierContact { get; init; }
    public string? SupplierEmail { get; init; }
    public string? SupplierPhone { get; init; }
    public int CurrentStock { get; init; }
    public int ReorderLevel { get; init; }
    public int ShortBy { get; init; }
    public string StockStatus { get; init; } = "LOW";
    public decimal UnitPrice { get; init; }
    /// <summary>ShortBy times UnitPrice: the cost to bring the product back to its reorder level.</summary>
    public decimal RestockCost { get; init; }
}

public sealed class TransactionRow
{
    public int TransactionId { get; init; }
    /// <summary>Printed slip number such as TX-001151.</summary>
    public string ReferenceNo { get; init; } = "";
    public DateTime CreatedAt { get; init; }
    public int ProductId { get; init; }
    public string SKU { get; init; } = "";
    public string ProductName { get; init; } = "";
    public int LocationId { get; init; }
    public string LocationName { get; init; } = "";
    public int AdminId { get; init; }
    public string AdminName { get; init; } = "";
    public string ChangeType { get; init; } = "";
    public int QuantityChanged { get; init; }
    /// <summary>+Qty for IN, -Qty for OUT, After minus Before for ADJUSTMENT.</summary>
    public int SignedQuantity { get; init; }
    public int StockBefore { get; init; }
    public int StockAfter { get; init; }
    public string? Notes { get; init; }
    /// <summary>Rows matching the filter across all pages. Set only by sp_GetTransactionHistory, otherwise 0.</summary>
    public int TotalCount { get; init; }
}

public sealed class CategoryItem
{
    public int CategoryId { get; init; }
    public string Name { get; init; } = "";
    public string? Description { get; init; }
    /// <summary>Active products only.</summary>
    public int ProductCount { get; init; }
    public DateTime CreatedAt { get; init; }
}

public sealed class SupplierItem
{
    public int SupplierId { get; init; }
    public string Name { get; init; } = "";
    public string? ContactPerson { get; init; }
    public string? Email { get; init; }
    public string? Phone { get; init; }
    /// <summary>Active products only.</summary>
    public int ProductCount { get; init; }
    public DateTime CreatedAt { get; init; }
}

public sealed class LocationItem
{
    public int LocationId { get; init; }
    public string Name { get; init; } = "";
    public string? Section { get; init; }
    public int TransactionCount { get; init; }
    public DateTime CreatedAt { get; init; }
}

/// <summary>Result of sp_RecordStockMovement.</summary>
public sealed class MovementResult
{
    public int TransactionId { get; init; }
    public string ReferenceNo { get; init; } = "";
    public int StockBefore { get; init; }
    public int StockAfter { get; init; }
}

/// <summary>Result of sp_GetDashboardSummary.</summary>
public sealed class DashboardSummary
{
    public int TotalActiveProducts { get; init; }
    public int TotalStockUnits { get; init; }
    public decimal TotalInventoryValue { get; init; }
    /// <summary>LOW plus OUT.</summary>
    public int LowStockCount { get; init; }
    public int OutOfStockCount { get; init; }
    public int MovementsLast7Days { get; init; }
}

/// <summary>Row of vw_StockValueByCategory: stock value of active products in one category (dashboard bars).</summary>
public sealed class CategoryValue
{
    public int CategoryId { get; init; }
    public string CategoryName { get; init; } = "";
    public int ActiveProducts { get; init; }
    public int Units { get; init; }
    public decimal StockValue { get; init; }
}

/// <summary>Row of sp_GetStockFlow: one calendar day of movements. Days with no movements are returned as zeros.</summary>
public sealed class StockFlowRow
{
    public DateTime Day { get; init; }
    /// <summary>Units received (IN rows).</summary>
    public int StockIn { get; init; }
    /// <summary>Units removed (OUT rows, positive number).</summary>
    public int StockOut { get; init; }
    /// <summary>Net units from stock counts (ADJUSTMENT rows, can be negative).</summary>
    public int AdjustNet { get; init; }
    public int Movements { get; init; }
}

/// <summary>Result of sp_GetTransactionTotals: totals for every movement that matches a filter. OutUnits is a positive number.</summary>
public sealed class TransactionTotals
{
    public int InUnits { get; init; }
    public int InCount { get; init; }
    public int OutUnits { get; init; }
    public int OutCount { get; init; }
    public int AdjustNet { get; init; }
    public int AdjustCount { get; init; }
    public int Movements { get; init; }
}

/// <summary>Result of sp_GetProductStatusCounts: the count behind each tab on the Products page.</summary>
public sealed class ProductStatusCounts
{
    /// <summary>Active products (InStock + Low + OutOfStock).</summary>
    public int AllActive { get; init; }
    public int InStock { get; init; }
    public int Low { get; init; }
    public int OutOfStock { get; init; }
    public int Archived { get; init; }
}

/// <summary>Result of sp_GetAdminStatus.</summary>
public sealed class AdminStatus
{
    public int AdminId { get; init; }
    public bool IsActive { get; init; }
}

public sealed record PagedResult<T>(IReadOnlyList<T> Items, int Total);

// ---- Inputs ----

/// <summary>Fields shared by sp_AddProduct and sp_UpdateProduct. Stock is never changed by an update.</summary>
public sealed record ProductInput(
    string Sku,
    string Name,
    string? Description,
    decimal UnitPrice,
    int ReorderLevel,
    int CategoryId,
    int? SupplierId);

/// <summary>Product list filters. Null means "no filter". Status is "OK", "LOW" or "OUT".</summary>
public sealed record ProductFilter(
    string? Search = null,
    int? CategoryId = null,
    int? SupplierId = null,
    string? Status = null,
    bool? IsActive = true);

/// <summary>Transaction history filters. From and To are inclusive calendar dates.</summary>
public sealed record TransactionFilter(
    string? Search = null,
    string? ChangeType = null,
    int? ProductId = null,
    int? LocationId = null,
    DateOnly? From = null,
    DateOnly? To = null);
