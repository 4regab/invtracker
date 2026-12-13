using Dapper;

namespace InventoryTracker.Data;

public sealed class ProductRepository(Db db)
{
    /// <summary>Calls sp_GetProducts. Ordered by name. Search matches SKU or name.</summary>
    public Task<IReadOnlyList<InventoryItem>> ListAsync(ProductFilter? filter = null)
    {
        filter ??= new ProductFilter();
        return db.ExecuteListAsync<InventoryItem>("sp_GetProducts", new
        {
            Search = string.IsNullOrWhiteSpace(filter.Search) ? null : filter.Search.Trim(),
            filter.CategoryId,
            filter.SupplierId,
            Status = string.IsNullOrWhiteSpace(filter.Status) ? null : filter.Status,
            filter.IsActive,
        });
    }

    /// <summary>Calls sp_GetProductStatusCounts. Tab counts for the Products page, for the same search, category and supplier filters.</summary>
    public Task<ProductStatusCounts> GetStatusCountsAsync(string? search = null, int? categoryId = null, int? supplierId = null) =>
        db.ExecuteSingleAsync<ProductStatusCounts>("sp_GetProductStatusCounts", new
        {
            Search = string.IsNullOrWhiteSpace(search) ? null : search.Trim(),
            CategoryId = categoryId,
            SupplierId = supplierId,
        });

    /// <summary>Calls sp_GetProduct. Returns null when the product does not exist.</summary>
    public Task<InventoryItem?> GetAsync(int productId) =>
        db.ExecuteFirstOrDefaultAsync<InventoryItem>("sp_GetProduct", new { ProductId = productId });

    /// <summary>
    /// Calls sp_AddProduct. Adds a product and returns its ProductId. When initialStock is above zero, locationId and adminId are required
    /// and an "Opening stock" IN movement is written in the same transaction. Duplicate SKU throws AppException (50002).
    /// </summary>
    public Task<int> AddAsync(ProductInput input, int initialStock = 0, int? locationId = null, int? adminId = null) =>
        db.ExecuteSingleAsync<int>("sp_AddProduct", new
        {
            SKU = input.Sku,
            input.Name,
            input.Description,
            input.UnitPrice,
            input.ReorderLevel,
            input.CategoryId,
            input.SupplierId,
            InitialStock = initialStock,
            LocationId = locationId,
            AdminId = adminId,
        });

    /// <summary>Calls sp_UpdateProduct. Updates details. Never changes stock.</summary>
    public Task UpdateAsync(int productId, ProductInput input) =>
        db.ExecuteAsync("sp_UpdateProduct", new
        {
            ProductId = productId,
            SKU = input.Sku,
            input.Name,
            input.Description,
            input.UnitPrice,
            input.ReorderLevel,
            input.CategoryId,
            input.SupplierId,
        });

    /// <summary>Calls sp_ArchiveProduct.</summary>
    public Task ArchiveAsync(int productId) => db.ExecuteAsync("sp_ArchiveProduct", new { ProductId = productId });

    /// <summary>Calls sp_RestoreProduct.</summary>
    public Task RestoreAsync(int productId) => db.ExecuteAsync("sp_RestoreProduct", new { ProductId = productId });
}
