using Dapper;

namespace InventoryTracker.Data;

public sealed class ProductRepository(Db db)
{
    private const string Columns =
        "ProductId, SKU, ProductName, Description, CategoryId, CategoryName, SupplierId, SupplierName, " +
        "UnitPrice, CurrentStock, ReorderLevel, StockValue, StockStatus, IsActive, CreatedAt";

    /// <summary>Products from vw_InventoryOverview, ordered by name. Search matches SKU or name.</summary>
    public Task<IReadOnlyList<InventoryItem>> ListAsync(ProductFilter? filter = null)
    {
        filter ??= new ProductFilter();
        var where = new List<string>();
        var args = new DynamicParameters();
        if (!string.IsNullOrWhiteSpace(filter.Search))
        {
            where.Add("(SKU LIKE @Like ESCAPE '\\' OR ProductName LIKE @Like ESCAPE '\\')");
            args.Add("Like", Db.Like(filter.Search));
        }
        if (filter.CategoryId is { } cat) { where.Add("CategoryId = @CategoryId"); args.Add("CategoryId", cat); }
        if (filter.SupplierId is { } sup) { where.Add("SupplierId = @SupplierId"); args.Add("SupplierId", sup); }
        if (!string.IsNullOrWhiteSpace(filter.Status)) { where.Add("StockStatus = @Status"); args.Add("Status", filter.Status); }
        if (filter.IsActive is { } active) { where.Add("IsActive = @IsActive"); args.Add("IsActive", active); }

        var sql = $"SELECT {Columns} FROM vw_InventoryOverview"
            + (where.Count > 0 ? " WHERE " + string.Join(" AND ", where) : "")
            + " ORDER BY ProductName, ProductId";
        return db.QueryAsync<InventoryItem>(sql, args);
    }

    public Task<InventoryItem?> GetAsync(int productId) =>
        db.QueryFirstOrDefaultAsync<InventoryItem>($"SELECT {Columns} FROM vw_InventoryOverview WHERE ProductId = @productId", new { productId });

    /// <summary>
    /// Adds a product and returns its ProductId. When initialStock is above zero, locationId and adminId are required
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

    /// <summary>Updates details. Never changes stock.</summary>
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

    public Task ArchiveAsync(int productId) => db.ExecuteAsync("sp_ArchiveProduct", new { ProductId = productId });

    public Task RestoreAsync(int productId) => db.ExecuteAsync("sp_RestoreProduct", new { ProductId = productId });
}
