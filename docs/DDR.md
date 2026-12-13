# Data Dictionary Report (DDR) — Inventory Tracker

Database: `InventoryTrackerDb` on SQL Server (localhost). Schema: `dbo`. Facts in this report (columns, types, constraints, indexes, views, procedure parameters) were read from the live catalog (`sys.tables`, `sys.columns`, `sys.key_constraints`, `sys.foreign_keys`, `sys.check_constraints`, `sys.default_constraints`, `sys.indexes`, `sys.sql_expression_dependencies`, `sys.parameters`) on 2026-12-13. The descriptions were written by hand.

How to read the tables:

- **Length/Precision** for text columns is the number of characters. SQL Server stores `NVARCHAR` in 2 bytes per character, so the catalog shows double.
- **Default** shows the value the database uses when the column is left out of an `INSERT`. `IDENTITY(1,1)` means the number is generated (starts at 1, steps by 1).
- **Constraint(s)** lists the real constraint names. Naming pattern: `PK_<Table>`, `UQ_<Table>_<Column>`, `FK_<Child>_<Parent>`, `CK_<Table>_<Rule>`, `DF_<Table>_<Column>`.
- The app reads only from views (`vw_*`) and writes only through stored procedures (`sp_*`).

## Overview

| Table | Columns | Purpose |
|---|---|---|
| [Admins](#admins) | 5 | People who sign in to the app. Every stock movement is recorded against one admin. |
| [Categories](#categories) | 4 | Groups that products belong to (for example Hand Tools, Plumbing). Each product has exactly one category. |
| [Suppliers](#suppliers) | 6 | Companies that deliver products, with contact details so staff know whom to call when stock is low. A product may have no supplier. |
| [Locations](#locations) | 4 | Places where stock is kept or handled (warehouse, shop floor, shelves). Every stock movement happens at one location. |
| [Products](#products) | 11 | The items the store sells. Holds the price, the current stock count and the reorder level. Rows are archived (IsActive = 0), not deleted, so history stays intact. |
| [StockTransactions](#stocktransactions) | 10 | The stock ledger. One row for every stock change: units received (IN), removed (OUT) or corrected by a count (ADJUSTMENT). Rows are only added, never edited. |

Relationships (all foreign keys are `ON DELETE NO ACTION` and `ON UPDATE NO ACTION`):

| Child table | Foreign key | Parent table |
|---|---|---|
| Products.CategoryId | `FK_Products_Categories` | Categories.Id |
| Products.SupplierId | `FK_Products_Suppliers` | Suppliers.Id |
| StockTransactions.AdminId | `FK_StockTransactions_Admins` | Admins.Id |
| StockTransactions.LocationId | `FK_StockTransactions_Locations` | Locations.Id |
| StockTransactions.ProductId | `FK_StockTransactions_Products` | Products.Id |

## Tables

### Admins

People who sign in to the app. Every stock movement is recorded against one admin.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Admins` | Surrogate key. Generated automatically. |
| FullName | NVARCHAR(100) | 100 characters | No | — | `CK_Admins_FullName_NotBlank` | Display name shown in the app and in the transaction history. |
| Email | NVARCHAR(255) | 255 characters | No | — | `UQ_Admins_Email`, `CK_Admins_Email_Format` | Login name. Must look like an email address and be unique. |
| PasswordHash | NVARCHAR(255) | 255 characters | No | — | — | ASP.NET Core password hash (never the plain password). Not exposed by any view. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_Admins_CreatedAt` | When the account was created. |

**Constraint summary — Admins**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_Admins` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `UQ_Admins_Email` | UNIQUE | Email | No two rows may have the same value |
| `CK_Admins_Email_Format` | CHECK | Email | `([Email] like '%_@_%._%')` |
| `CK_Admins_FullName_NotBlank` | CHECK | FullName | `(ltrim(rtrim([FullName]))<>'')` |
| `DF_Admins_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — Admins**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Admins` | Clustered | Yes | Id | Primary key |
| `UQ_Admins_Email` | Nonclustered | Yes | Email | Unique constraint |

### Categories

Groups that products belong to (for example Hand Tools, Plumbing). Each product has exactly one category.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Categories` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(100) | 100 characters | No | — | `UQ_Categories_Name`, `CK_Categories_Name_NotBlank` | Category name. Unique, cannot be blank. |
| Description | NVARCHAR(500) | 500 characters | Yes | — | — | Optional note about what the category covers. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_Categories_CreatedAt` | When the category was added. |

**Constraint summary — Categories**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_Categories` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `UQ_Categories_Name` | UNIQUE | Name | No two rows may have the same value |
| `CK_Categories_Name_NotBlank` | CHECK | Name | `(ltrim(rtrim([Name]))<>'')` |
| `DF_Categories_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — Categories**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Categories` | Clustered | Yes | Id | Primary key |
| `UQ_Categories_Name` | Nonclustered | Yes | Name | Unique constraint |

### Suppliers

Companies that deliver products, with contact details so staff know whom to call when stock is low. A product may have no supplier.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Suppliers` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(150) | 150 characters | No | — | `UQ_Suppliers_Name`, `CK_Suppliers_Name_NotBlank` | Supplier company name. Unique, cannot be blank. |
| ContactPerson | NVARCHAR(100) | 100 characters | Yes | — | — | Optional name of the person to contact. |
| Email | NVARCHAR(255) | 255 characters | Yes | — | `CK_Suppliers_Email_Format` | Optional contact email. If given it must look like an email address. |
| Phone | NVARCHAR(30) | 30 characters | Yes | — | — | Optional contact phone number. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_Suppliers_CreatedAt` | When the supplier was added. |

**Constraint summary — Suppliers**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_Suppliers` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `UQ_Suppliers_Name` | UNIQUE | Name | No two rows may have the same value |
| `CK_Suppliers_Email_Format` | CHECK | Email | `([Email] IS NULL OR [Email] like '%_@_%._%')` |
| `CK_Suppliers_Name_NotBlank` | CHECK | Name | `(ltrim(rtrim([Name]))<>'')` |
| `DF_Suppliers_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — Suppliers**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Suppliers` | Clustered | Yes | Id | Primary key |
| `UQ_Suppliers_Name` | Nonclustered | Yes | Name | Unique constraint |

### Locations

Places where stock is kept or handled (warehouse, shop floor, shelves). Every stock movement happens at one location.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Locations` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(100) | 100 characters | No | — | `UQ_Locations_Name`, `CK_Locations_Name_NotBlank` | Location name. Unique, cannot be blank. |
| Section | NVARCHAR(100) | 100 characters | Yes | — | — | Optional area inside the location (for example an aisle or rack). |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_Locations_CreatedAt` | When the location was added. |

**Constraint summary — Locations**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_Locations` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `UQ_Locations_Name` | UNIQUE | Name | No two rows may have the same value |
| `CK_Locations_Name_NotBlank` | CHECK | Name | `(ltrim(rtrim([Name]))<>'')` |
| `DF_Locations_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — Locations**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Locations` | Clustered | Yes | Id | Primary key |
| `UQ_Locations_Name` | Nonclustered | Yes | Name | Unique constraint |

### Products

The items the store sells. Holds the price, the current stock count and the reorder level. Rows are archived (IsActive = 0), not deleted, so history stays intact.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Products` | Surrogate key. Generated automatically. |
| SKU | NVARCHAR(50) | 50 characters | No | — | `UQ_Products_SKU`, `CK_Products_SKU_NotBlank` | Stock keeping unit code printed on the item or shelf. Unique, cannot be blank. |
| Name | NVARCHAR(150) | 150 characters | No | — | `CK_Products_Name_NotBlank` | Product name. Cannot be blank. |
| Description | NVARCHAR(1000) | 1000 characters | Yes | — | — | Optional longer text about the product. |
| UnitPrice | DECIMAL(12,2) | precision 12, scale 2 | No | — | `CK_Products_UnitPrice` | Selling price of one unit in Philippine pesos. Zero or more. |
| CurrentStock | INT | 4 bytes | No | 0 | `CK_Products_CurrentStock`, `DF_Products_CurrentStock` | Units on hand now. Changed only by sp_RecordStockMovement and the opening stock in sp_AddProduct. Never negative. |
| ReorderLevel | INT | 4 bytes | No | 5 | `CK_Products_ReorderLevel`, `DF_Products_ReorderLevel` | Stock at or below this number makes the product LOW. Zero or more. |
| CategoryId | INT | 4 bytes | No | — | `FK_Products_Categories` | The category of the product. Required. |
| SupplierId | INT | 4 bytes | Yes | — | `FK_Products_Suppliers` | The usual supplier of the product. Optional. |
| IsActive | BIT | 1 bit | No | 1 | `DF_Products_IsActive` | 1 = in use, 0 = archived. Archived products cannot receive stock movements. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_Products_CreatedAt` | When the product was added. |

**Constraint summary — Products**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_Products` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `UQ_Products_SKU` | UNIQUE | SKU | No two rows may have the same value |
| `FK_Products_Categories` | FOREIGN KEY | CategoryId | References Categories(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_Products_Suppliers` | FOREIGN KEY | SupplierId | References Suppliers(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `CK_Products_CurrentStock` | CHECK | CurrentStock | `([CurrentStock]>=(0))` |
| `CK_Products_Name_NotBlank` | CHECK | Name | `(ltrim(rtrim([Name]))<>'')` |
| `CK_Products_ReorderLevel` | CHECK | ReorderLevel | `([ReorderLevel]>=(0))` |
| `CK_Products_SKU_NotBlank` | CHECK | SKU | `(ltrim(rtrim([SKU]))<>'')` |
| `CK_Products_UnitPrice` | CHECK | UnitPrice | `([UnitPrice]>=(0))` |
| `DF_Products_CurrentStock` | DEFAULT | CurrentStock | `((0))` |
| `DF_Products_ReorderLevel` | DEFAULT | ReorderLevel | `((5))` |
| `DF_Products_IsActive` | DEFAULT | IsActive | `((1))` |
| `DF_Products_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — Products**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `IX_Products_CategoryId` | Nonclustered | No | CategoryId | Explicit index |
| `IX_Products_SupplierId` | Nonclustered | No | SupplierId | Explicit index |
| `PK_Products` | Clustered | Yes | Id | Primary key |
| `UQ_Products_SKU` | Nonclustered | Yes | SKU | Unique constraint |

### StockTransactions

The stock ledger. One row for every stock change: units received (IN), removed (OUT) or corrected by a count (ADJUSTMENT). Rows are only added, never edited.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_StockTransactions` | Surrogate key. Generated automatically. |
| ProductId | INT | 4 bytes | No | — | `FK_StockTransactions_Products` | The product whose stock changed. |
| LocationId | INT | 4 bytes | No | — | `FK_StockTransactions_Locations` | Where the movement happened. |
| AdminId | INT | 4 bytes | No | — | `FK_StockTransactions_Admins` | The admin who recorded the movement. |
| ChangeType | VARCHAR(10) | 10 characters | No | — | `CK_StockTransactions_ChangeType`, `CK_StockTransactions_StockMath` | IN (stock received), OUT (stock removed) or ADJUSTMENT (stock set to a counted total). |
| QuantityChanged | INT | 4 bytes | No | — | `CK_StockTransactions_Quantity`, `CK_StockTransactions_StockMath` | Size of the change in units. Always above zero. For ADJUSTMENT it is the difference between the counted total and the previous stock. |
| StockBefore | INT | 4 bytes | No | — | `CK_StockTransactions_StockMath`, `CK_StockTransactions_StockNotNegative` | Audit snapshot: the product's stock just before this movement. |
| StockAfter | INT | 4 bytes | No | — | `CK_StockTransactions_StockMath`, `CK_StockTransactions_StockNotNegative` | Audit snapshot: the product's stock just after this movement. Must agree with ChangeType and QuantityChanged. |
| Notes | NVARCHAR(500) | 500 characters | Yes | — | — | Optional free text (for example a supplier delivery number or the reason for an adjustment). |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | GETDATE() | `DF_StockTransactions_CreatedAt` | When the movement was recorded. |

**Constraint summary — StockTransactions**

| Constraint | Type | Column(s) | Rule |
|---|---|---|---|
| `PK_StockTransactions` | PRIMARY KEY | Id | Value identifies the row; no duplicates, never empty |
| `FK_StockTransactions_Admins` | FOREIGN KEY | AdminId | References Admins(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_StockTransactions_Locations` | FOREIGN KEY | LocationId | References Locations(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_StockTransactions_Products` | FOREIGN KEY | ProductId | References Products(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `CK_StockTransactions_ChangeType` | CHECK | ChangeType | `([ChangeType]='ADJUSTMENT' OR [ChangeType]='OUT' OR [ChangeType]='IN')` |
| `CK_StockTransactions_Quantity` | CHECK | QuantityChanged | `([QuantityChanged]>(0))` |
| `CK_StockTransactions_StockMath` | CHECK | ChangeType, QuantityChanged, StockBefore, StockAfter | `([ChangeType]='IN' AND [StockAfter]=([StockBefore]+[QuantityChanged]) OR [ChangeType]='OUT' AND [StockAfter]=([StockBefore]-[QuantityChanged]) OR [ChangeType]='ADJUSTMENT' AND abs([StockAfter]-[StockBefore])=[QuantityChanged])` |
| `CK_StockTransactions_StockNotNegative` | CHECK | StockBefore, StockAfter | `([StockBefore]>=(0) AND [StockAfter]>=(0))` |
| `DF_StockTransactions_CreatedAt` | DEFAULT | CreatedAt | `(getdate())` |

**Indexes — StockTransactions**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `IX_StockTransactions_AdminId` | Nonclustered | No | AdminId | Explicit index |
| `IX_StockTransactions_CreatedAt` | Nonclustered | No | CreatedAt | Explicit index |
| `IX_StockTransactions_LocationId` | Nonclustered | No | LocationId | Explicit index |
| `IX_StockTransactions_ProductId_CreatedAt` | Nonclustered | No | ProductId, CreatedAt | Explicit index |
| `PK_StockTransactions` | Clustered | Yes | Id | Primary key |

StockTransactions has no `UNIQUE` constraint. No column or column group in this table is naturally unique; each row is identified by its primary key.

## Views

The app reads data only through these 7 views.

| View | Source tables | Purpose |
|---|---|---|
| `vw_InventoryOverview` | Categories, Products, Suppliers | All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. |
| `vw_LowStockAlerts` | Categories, Products, Suppliers | Active products at or below their reorder level, with supplier contact details and how many units short they are. |
| `vw_TransactionHistory` | Admins, Locations, Products, StockTransactions | The full stock ledger with readable product, location and admin names and a signed quantity (+ in, - out). |
| `vw_CategoryList` | Categories, Products | Categories with the number of active products in each. |
| `vw_SupplierList` | Products, Suppliers | Suppliers with the number of active products they supply. |
| `vw_LocationList` | Locations, StockTransactions | Locations with the number of stock movements that happened there. |
| `vw_AdminList` | Admins | Admins for display. Leaves out PasswordHash on purpose. |

### vw_InventoryOverview

All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. Source tables: Categories, Products, Suppliers.

| Column | Data type | Nullable |
|---|---|---|
| ProductId | INT | No |
| SKU | NVARCHAR(50) | No |
| ProductName | NVARCHAR(150) | No |
| Description | NVARCHAR(1000) | Yes |
| CategoryId | INT | No |
| CategoryName | NVARCHAR(100) | No |
| SupplierId | INT | Yes |
| SupplierName | NVARCHAR(150) | Yes |
| UnitPrice | DECIMAL(12,2) | No |
| CurrentStock | INT | No |
| ReorderLevel | INT | No |
| StockValue | DECIMAL(14,2) | Yes |
| StockStatus | VARCHAR(12) | Yes |
| IsActive | BIT | No |
| CreatedAt | DATETIME2(0) | No |

### vw_LowStockAlerts

Active products at or below their reorder level, with supplier contact details and how many units short they are. Source tables: Categories, Products, Suppliers.

| Column | Data type | Nullable |
|---|---|---|
| ProductId | INT | No |
| SKU | NVARCHAR(50) | No |
| ProductName | NVARCHAR(150) | No |
| CategoryName | NVARCHAR(100) | No |
| SupplierId | INT | Yes |
| SupplierName | NVARCHAR(150) | Yes |
| SupplierContact | NVARCHAR(100) | Yes |
| SupplierEmail | NVARCHAR(255) | Yes |
| SupplierPhone | NVARCHAR(30) | Yes |
| CurrentStock | INT | No |
| ReorderLevel | INT | No |
| ShortBy | INT | Yes |
| StockStatus | VARCHAR(12) | Yes |

### vw_TransactionHistory

The full stock ledger with readable product, location and admin names and a signed quantity (+ in, - out). Source tables: Admins, Locations, Products, StockTransactions.

| Column | Data type | Nullable |
|---|---|---|
| TransactionId | INT | No |
| CreatedAt | DATETIME2(0) | No |
| ProductId | INT | No |
| SKU | NVARCHAR(50) | No |
| ProductName | NVARCHAR(150) | No |
| LocationId | INT | No |
| LocationName | NVARCHAR(100) | No |
| AdminId | INT | No |
| AdminName | NVARCHAR(100) | No |
| ChangeType | VARCHAR(10) | No |
| QuantityChanged | INT | No |
| SignedQuantity | INT | Yes |
| StockBefore | INT | No |
| StockAfter | INT | No |
| Notes | NVARCHAR(500) | Yes |

### vw_CategoryList

Categories with the number of active products in each. Source tables: Categories, Products.

| Column | Data type | Nullable |
|---|---|---|
| CategoryId | INT | No |
| Name | NVARCHAR(100) | No |
| Description | NVARCHAR(500) | Yes |
| ProductCount | INT | Yes |
| CreatedAt | DATETIME2(0) | No |

### vw_SupplierList

Suppliers with the number of active products they supply. Source tables: Products, Suppliers.

| Column | Data type | Nullable |
|---|---|---|
| SupplierId | INT | No |
| Name | NVARCHAR(150) | No |
| ContactPerson | NVARCHAR(100) | Yes |
| Email | NVARCHAR(255) | Yes |
| Phone | NVARCHAR(30) | Yes |
| ProductCount | INT | Yes |
| CreatedAt | DATETIME2(0) | No |

### vw_LocationList

Locations with the number of stock movements that happened there. Source tables: Locations, StockTransactions.

| Column | Data type | Nullable |
|---|---|---|
| LocationId | INT | No |
| Name | NVARCHAR(100) | No |
| Section | NVARCHAR(100) | Yes |
| TransactionCount | INT | Yes |
| CreatedAt | DATETIME2(0) | No |

### vw_AdminList

Admins for display. Leaves out PasswordHash on purpose. Source tables: Admins.

| Column | Data type | Nullable |
|---|---|---|
| AdminId | INT | No |
| FullName | NVARCHAR(100) | No |
| Email | NVARCHAR(255) | No |
| CreatedAt | DATETIME2(0) | No |

## Stored procedures

The app changes data only through these 17 stored procedures. The 15 procedures that write data use `SET NOCOUNT ON` and `SET XACT_ABORT ON`, run in one transaction inside `TRY/CATCH`, trim text input, and raise business errors with `THROW`. The 2 read-only procedures (`sp_GetAdminForLogin`, `sp_GetDashboardSummary`) only run a `SELECT`.

**Error codes** (the message text is shown to the user):

| Code | Meaning |
|---|---|
| 50001 | not found |
| 50002 | duplicate (SKU, name or email already used) |
| 50003 | not enough stock |
| 50004 | in use (cannot delete) |
| 50005 | invalid input |
| 50006 | product is archived |
| 50007 | stock history cannot be edited or deleted (raised by a trigger, not a procedure) |

| Procedure | Parameters | Result | Errors raised | Purpose |
|---|---|---|---|---|
| `sp_AddCategory` | `@Name NVARCHAR(100)`<br>`@Description NVARCHAR(500)` = NULL | one row: CategoryId | 50005 blank name<br>50002 name already used | Add a category. |
| `sp_AddLocation` | `@Name NVARCHAR(100)`<br>`@Section NVARCHAR(100)` = NULL | one row: LocationId | 50005 blank name<br>50002 name already used | Add a stock location. |
| `sp_AddProduct` | `@SKU NVARCHAR(50)`<br>`@Name NVARCHAR(150)`<br>`@Description NVARCHAR(1000)` = NULL<br>`@UnitPrice DECIMAL(12,2)`<br>`@ReorderLevel INT`<br>`@CategoryId INT`<br>`@SupplierId INT` = NULL<br>`@InitialStock INT` = 0<br>`@LocationId INT` = NULL<br>`@AdminId INT` = NULL | one row: ProductId | 50005 blank SKU/name, negative price/reorder/stock, or missing location/admin when opening stock is given<br>50001 category, supplier, location or admin not found<br>50002 SKU already used | Add a product. If @InitialStock > 0 it also writes an 'IN' transaction "Opening stock" in the same transaction. |
| `sp_AddSupplier` | `@Name NVARCHAR(150)`<br>`@ContactPerson NVARCHAR(100)` = NULL<br>`@Email NVARCHAR(255)` = NULL<br>`@Phone NVARCHAR(30)` = NULL | one row: SupplierId | 50005 blank name or invalid email<br>50002 name already used | Add a supplier. |
| `sp_ArchiveProduct` | `@ProductId INT` | none | 50001 product not found | Hide a product from daily use (IsActive = 0). History is kept. |
| `sp_DeleteCategory` | `@CategoryId INT` | none | 50001 category not found<br>50004 at least one product (active or archived) uses it | Delete a category that no product uses. |
| `sp_DeleteLocation` | `@LocationId INT` | none | 50001 location not found<br>50004 at least one stock transaction uses it | Delete a location that has no stock movements. |
| `sp_DeleteSupplier` | `@SupplierId INT` | none | 50001 supplier not found<br>50004 at least one product (active or archived) uses it | Delete a supplier that no product uses. |
| `sp_GetAdminForLogin` | `@Email NVARCHAR(255)` | 0 or 1 row: Id, FullName, Email, PasswordHash | none | Fetch one admin (with password hash) so the app can check the password. Read-only. |
| `sp_GetDashboardSummary` | none | one row: TotalActiveProducts, TotalStockUnits, TotalInventoryValue, LowStockCount (LOW + OUT), OutOfStockCount, MovementsLast7Days | none | Headline numbers for the dashboard. Read-only. Product figures count ACTIVE products only. |
| `sp_RecordStockMovement` | `@ProductId INT`<br>`@LocationId INT`<br>`@AdminId INT`<br>`@ChangeType VARCHAR(10)`<br>`@Quantity INT` = NULL<br>`@CountedStock INT` = NULL<br>`@Notes NVARCHAR(500)` = NULL | one row: TransactionId, StockBefore, StockAfter | 50005 bad type, missing/zero quantity, bad counted stock, or counted stock equals current stock<br>50001 product, location or admin not found<br>50006 product is archived<br>50003 OUT quantity is more than the stock on hand | The ONLY way stock changes. Locks the product row, works out the new stock, updates the product and writes the ledger row, all in one transaction. |
| `sp_RegisterAdmin` | `@FullName NVARCHAR(100)`<br>`@Email NVARCHAR(255)`<br>`@PasswordHash NVARCHAR(255)` | one row: AdminId | 50005 blank name/hash or bad email<br>50002 email already registered | Create a new admin account. |
| `sp_RestoreProduct` | `@ProductId INT` | none | 50001 product not found | Bring an archived product back (IsActive = 1). |
| `sp_UpdateCategory` | `@CategoryId INT`<br>`@Name NVARCHAR(100)`<br>`@Description NVARCHAR(500)` = NULL | none | 50001 category not found<br>50005 blank name<br>50002 name used by another category | Rename or re-describe a category. |
| `sp_UpdateLocation` | `@LocationId INT`<br>`@Name NVARCHAR(100)`<br>`@Section NVARCHAR(100)` = NULL | none | 50001 location not found<br>50005 blank name<br>50002 name used by another location | Rename a location or change its section. |
| `sp_UpdateProduct` | `@ProductId INT`<br>`@SKU NVARCHAR(50)`<br>`@Name NVARCHAR(150)`<br>`@Description NVARCHAR(1000)` = NULL<br>`@UnitPrice DECIMAL(12,2)`<br>`@ReorderLevel INT`<br>`@CategoryId INT`<br>`@SupplierId INT` = NULL | none | 50001 product, category or supplier not found<br>50005 blank SKU/name or negative price/reorder level<br>50002 SKU already used by another product | Edit product details. Never changes stock (use sp_RecordStockMovement for that). |
| `sp_UpdateSupplier` | `@SupplierId INT`<br>`@Name NVARCHAR(150)`<br>`@ContactPerson NVARCHAR(100)` = NULL<br>`@Email NVARCHAR(255)` = NULL<br>`@Phone NVARCHAR(30)` = NULL | none | 50001 supplier not found<br>50005 blank name or invalid email<br>50002 name used by another supplier | Edit a supplier. |

## Triggers

| Trigger | Table | Event | Purpose |
|---|---|---|---|
| `trg_StockTransactions_BlockChanges` | StockTransactions | `INSTEAD OF UPDATE, DELETE` | Keeps the stock ledger append-only. Any UPDATE or DELETE is not applied and raises error 50007 "Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead." New rows are still added through `sp_RecordStockMovement`. |

## Security and backup

**`database/security.sql`** (run after the main script, optional) sets up a least-privilege login for the app:

| Object | Detail |
|---|---|
| Login and user `invtracker_app` | SQL authentication, password policy on. The password is passed with `sqlcmd -v AppPassword=...` and kept in .NET user-secrets, never in a file. |
| Role `app_executor` | Holds all app permissions. `invtracker_app` is its only member. |
| Grants | `SELECT` on the 7 `vw_*` views. `EXECUTE` on the 17 `sp_*` procedures. |
| Denies | `SELECT, INSERT, UPDATE, DELETE` on the 6 tables. |

This works because of ownership chaining: the views and procedures and the tables all belong to `dbo`, so SQL Server checks permission only on the view or procedure. The app can run `sp_RecordStockMovement` but cannot read or change a table itself. The end of the script checks this with `EXECUTE AS USER`: a SELECT on `dbo.Products` fails (error 229), `vw_InventoryOverview` and `sp_GetDashboardSummary` work.

**`database/backup.sql`** takes a full backup of `InventoryTrackerDb` to `InventoryTrackerDb_full.bak` (`INIT`, `CHECKSUM`, `STATS = 10`, `COMPRESSION` when the edition supports it), then runs `RESTORE VERIFYONLY`. The default folder is the instance's default backup path; use `-v BackupDir="..."` to change it. A commented restore example is at the end of the file.
