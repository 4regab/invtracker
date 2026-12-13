namespace InventoryTracker.Data;

/// <summary>Categories, suppliers and locations. Delete throws AppException (50004) when the row is still in use.</summary>
public sealed class CatalogRepository(Db db)
{
    // ---- Categories ----

    public Task<IReadOnlyList<CategoryItem>> GetCategoriesAsync() =>
        db.QueryAsync<CategoryItem>("SELECT CategoryId, Name, Description, ProductCount, CreatedAt FROM vw_CategoryList ORDER BY Name");

    public Task<int> AddCategoryAsync(string name, string? description) =>
        db.ExecuteSingleAsync<int>("sp_AddCategory", new { Name = name, Description = description });

    public Task UpdateCategoryAsync(int categoryId, string name, string? description) =>
        db.ExecuteAsync("sp_UpdateCategory", new { CategoryId = categoryId, Name = name, Description = description });

    public Task DeleteCategoryAsync(int categoryId) =>
        db.ExecuteAsync("sp_DeleteCategory", new { CategoryId = categoryId });

    // ---- Suppliers ----

    public Task<IReadOnlyList<SupplierItem>> GetSuppliersAsync() =>
        db.QueryAsync<SupplierItem>("SELECT SupplierId, Name, ContactPerson, Email, Phone, ProductCount, CreatedAt FROM vw_SupplierList ORDER BY Name");

    public Task<int> AddSupplierAsync(string name, string? contactPerson, string? email, string? phone) =>
        db.ExecuteSingleAsync<int>("sp_AddSupplier", new { Name = name, ContactPerson = contactPerson, Email = email, Phone = phone });

    public Task UpdateSupplierAsync(int supplierId, string name, string? contactPerson, string? email, string? phone) =>
        db.ExecuteAsync("sp_UpdateSupplier", new { SupplierId = supplierId, Name = name, ContactPerson = contactPerson, Email = email, Phone = phone });

    public Task DeleteSupplierAsync(int supplierId) =>
        db.ExecuteAsync("sp_DeleteSupplier", new { SupplierId = supplierId });

    // ---- Locations ----

    public Task<IReadOnlyList<LocationItem>> GetLocationsAsync() =>
        db.QueryAsync<LocationItem>("SELECT LocationId, Name, Section, TransactionCount, CreatedAt FROM vw_LocationList ORDER BY Name");

    public Task<int> AddLocationAsync(string name, string? section) =>
        db.ExecuteSingleAsync<int>("sp_AddLocation", new { Name = name, Section = section });

    public Task UpdateLocationAsync(int locationId, string name, string? section) =>
        db.ExecuteAsync("sp_UpdateLocation", new { LocationId = locationId, Name = name, Section = section });

    public Task DeleteLocationAsync(int locationId) =>
        db.ExecuteAsync("sp_DeleteLocation", new { LocationId = locationId });
}
