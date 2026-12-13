namespace InventoryTracker.Data;

/// <summary>Categories, suppliers and locations. Delete throws AppException (50004) when the row is still in use.</summary>
public sealed class CatalogRepository(Db db)
{
    // ---- Categories ----

    /// <summary>Calls sp_GetCategories.</summary>
    public Task<IReadOnlyList<CategoryItem>> GetCategoriesAsync() =>
        db.ExecuteListAsync<CategoryItem>("sp_GetCategories");

    /// <summary>Calls sp_AddCategory. Returns the new id.</summary>
    public Task<int> AddCategoryAsync(string name, string? description) =>
        db.ExecuteSingleAsync<int>("sp_AddCategory", new { Name = name, Description = description });

    /// <summary>Calls sp_UpdateCategory.</summary>
    public Task UpdateCategoryAsync(int categoryId, string name, string? description) =>
        db.ExecuteAsync("sp_UpdateCategory", new { CategoryId = categoryId, Name = name, Description = description });

    /// <summary>Calls sp_DeleteCategory. Throws AppException (50004) when still in use.</summary>
    public Task DeleteCategoryAsync(int categoryId) =>
        db.ExecuteAsync("sp_DeleteCategory", new { CategoryId = categoryId });

    // ---- Suppliers ----

    /// <summary>Calls sp_GetSuppliers.</summary>
    public Task<IReadOnlyList<SupplierItem>> GetSuppliersAsync() =>
        db.ExecuteListAsync<SupplierItem>("sp_GetSuppliers");

    /// <summary>Calls sp_AddSupplier. Returns the new id.</summary>
    public Task<int> AddSupplierAsync(string name, string? contactPerson, string? email, string? phone) =>
        db.ExecuteSingleAsync<int>("sp_AddSupplier", new { Name = name, ContactPerson = contactPerson, Email = email, Phone = phone });

    /// <summary>Calls sp_UpdateSupplier.</summary>
    public Task UpdateSupplierAsync(int supplierId, string name, string? contactPerson, string? email, string? phone) =>
        db.ExecuteAsync("sp_UpdateSupplier", new { SupplierId = supplierId, Name = name, ContactPerson = contactPerson, Email = email, Phone = phone });

    /// <summary>Calls sp_DeleteSupplier. Throws AppException (50004) when still in use.</summary>
    public Task DeleteSupplierAsync(int supplierId) =>
        db.ExecuteAsync("sp_DeleteSupplier", new { SupplierId = supplierId });

    // ---- Locations ----

    /// <summary>Calls sp_GetLocations.</summary>
    public Task<IReadOnlyList<LocationItem>> GetLocationsAsync() =>
        db.ExecuteListAsync<LocationItem>("sp_GetLocations");

    /// <summary>Calls sp_AddLocation. Returns the new id.</summary>
    public Task<int> AddLocationAsync(string name, string? section) =>
        db.ExecuteSingleAsync<int>("sp_AddLocation", new { Name = name, Section = section });

    /// <summary>Calls sp_UpdateLocation.</summary>
    public Task UpdateLocationAsync(int locationId, string name, string? section) =>
        db.ExecuteAsync("sp_UpdateLocation", new { LocationId = locationId, Name = name, Section = section });

    /// <summary>Calls sp_DeleteLocation. Throws AppException (50004) when still in use.</summary>
    public Task DeleteLocationAsync(int locationId) =>
        db.ExecuteAsync("sp_DeleteLocation", new { LocationId = locationId });
}
