# Data Dictionary Report (DDR) - Inventory Tracker

Database: `InventoryTrackerDb` on Microsoft SQL Server (localhost). Schema: `dbo`. Facts in this report (columns, types, constraints, indexes, the sequence, views, procedure parameters) were read from the live catalog (`sys.tables`, `sys.columns`, `sys.key_constraints`, `sys.foreign_keys`, `sys.check_constraints`, `sys.default_constraints`, `sys.indexes`, `sys.sequences`, `sys.sql_expression_dependencies`, `sys.parameters`) on 2026-12-13. The descriptions were written by hand. Related documents: [LMR.md](LMR.md) (logical model and ERD), [SP_EXPLANATION.md](SP_EXPLANATION.md) (every stored procedure explained, with real output).

## Objects at a glance

| Object type | Count |
|---|---|
| Tables | 6 |
| Views | 9 |
| Stored procedures | 33 |
| Triggers | 1 |
| Sequences | 1 |
| Indexes | 18 (6 primary key, 6 unique constraint, 6 created with `CREATE INDEX`) |
| Constraints | 52 (6 PRIMARY KEY, 5 FOREIGN KEY, 6 UNIQUE, 11 DEFAULT, 24 CHECK) |

How to read the tables:

- **Length/Precision** for text columns is the number of characters. SQL Server stores `NVARCHAR` in 2 bytes per character, so the catalog shows double.
- **Default** shows the value the database uses when the column is left out of an `INSERT`. `IDENTITY(1,1)` means the number is generated (starts at 1, steps by 1).
- **Constraint(s)** lists the real constraint names. Naming pattern: `PK_<Table>`, `UQ_<Table>_<Column>`, `FK_<Child>_<Parent>`, `CK_<Table>_<Rule>`, `DF_<Table>_<Column>`.
- The CHECK definitions are copied from `sys.check_constraints`. SQL Server writes the `TRIM(... FROM col)` blank test with the characters tab, line feed, carriage return, space and non-breaking space spelled out.
- The app has no SQL text in its C# code. Every screen calls a stored procedure. 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly because no view may expose the password hash. See [SP_EXPLANATION.md](SP_EXPLANATION.md).

## Overview

| Table | Columns | Purpose |
|---|---|---|
| [Admins](#admins) | 6 | People who sign in to the app. Every stock movement is recorded against one admin. An admin can be deactivated (IsActive = 0) so the account can no longer sign in or record stock, and an open session is signed out within about a minute, but the history stays. |
| [Categories](#categories) | 4 | Groups that products belong to (for example Hand Tools, Plumbing). Each product has exactly one category. |
| [Suppliers](#suppliers) | 6 | Companies that deliver products, with contact details so staff know whom to call when stock is low. A product may have no supplier. |
| [Locations](#locations) | 4 | Where a stock movement happened (receiving bay, front store, shelf). Every stock movement happens at one location. Stock itself is not kept per location: it is one figure per product for the whole shop, by design for a single-site store. |
| [Products](#products) | 11 | The items the store sells. Holds the price, the current stock count and the reorder level. Rows are archived (IsActive = 0), not deleted, so history stays intact. |
| [StockTransactions](#stocktransactions) | 11 | The stock ledger. One row for every stock movement: units received (IN), removed (OUT) or corrected by a count (ADJUSTMENT). Each row has a printed slip number (ReferenceNo). Rows are only added, never edited or deleted (a trigger enforces this). |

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

People who sign in to the app. Every stock movement is recorded against one admin. An admin can be deactivated (IsActive = 0) so the account can no longer sign in or record stock, and an open session is signed out within about a minute, but the history stays.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Admins` | Surrogate key. Generated automatically. |
| FullName | NVARCHAR(100) | 100 characters | No | - | `CK_Admins_FullName` | Display name shown in the app and in the stock movement history. Cannot be blank. |
| Email | NVARCHAR(255) | 255 characters | No | - | `UQ_Admins_Email`, `CK_Admins_Email` | Login name. Must look like an email address and be unique. |
| PasswordHash | NVARCHAR(255) | 255 characters | No | - | `CK_Admins_PasswordHash` | ASP.NET Core password hash (never the plain password). Not exposed by any view. |
| IsActive | BIT | 1 byte (shared by up to 8 BIT columns) | No | 1 | `DF_Admins_IsActive` | 1 = can sign in and record stock, 0 = deactivated. Changed by sp_SetAdminActive. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_Admins_CreatedAt` | When the account was created. |

**Constraint summary - Admins**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_Admins` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_Admins_Email` | UNIQUE | Email | No two rows may have the same value | - |
| `CK_Admins_Email` | CHECK | Email | Must look like name@domain.tld: one @, a dot after it, no spaces, no '..', not starting or ending with '.' or '@'. | `([Email] like '%_@_%._%' AND NOT [Email] like '%@%@%' AND NOT [Email] like '%..%' AND NOT [Email] like '.%' AND NOT [Email] like '%.' AND NOT [Email] like '@%' AND NOT [Email] like '%@' AND NOT [Email] like '%@.%' AND NOT [Email] like '%.@%' AND NOT [Email] like (((('%[ '+char((9)))+char((10)))+char((13)))+nchar((160)))+']%')` |
| `CK_Admins_FullName` | CHECK | FullName | Not blank (spaces, tabs, line breaks and non-breaking spaces count as blank). | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [FullName]))>(0))` |
| `CK_Admins_PasswordHash` | CHECK | PasswordHash | Not blank. | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [PasswordHash]))>(0))` |
| `DF_Admins_IsActive` | DEFAULT | IsActive | Value used when the column is left out | `((1))` |
| `DF_Admins_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - Admins**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Admins` | Clustered | Yes | Id | Primary key |
| `UQ_Admins_Email` | Nonclustered | Yes | Email | Unique constraint |

### Categories

Groups that products belong to (for example Hand Tools, Plumbing). Each product has exactly one category.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Categories` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(100) | 100 characters | No | - | `UQ_Categories_Name`, `CK_Categories_Name` | Category name. Unique, cannot be blank. |
| Description | NVARCHAR(500) | 500 characters | Yes | - | `CK_Categories_Description` | Optional note about what the category covers. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_Categories_CreatedAt` | When the category was added. |

**Constraint summary - Categories**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_Categories` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_Categories_Name` | UNIQUE | Name | No two rows may have the same value | - |
| `CK_Categories_Description` | CHECK | Description | NULL, or not blank. | `([Description] IS NULL OR len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Description]))>(0))` |
| `CK_Categories_Name` | CHECK | Name | Not blank. | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Name]))>(0))` |
| `DF_Categories_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - Categories**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Categories` | Clustered | Yes | Id | Primary key |
| `UQ_Categories_Name` | Nonclustered | Yes | Name | Unique constraint |

### Suppliers

Companies that deliver products, with contact details so staff know whom to call when stock is low. A product may have no supplier.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Suppliers` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(150) | 150 characters | No | - | `UQ_Suppliers_Name`, `CK_Suppliers_Name` | Supplier company name. Unique, cannot be blank. |
| ContactPerson | NVARCHAR(100) | 100 characters | Yes | - | `CK_Suppliers_ContactPerson` | Optional name of the person to contact. |
| Email | NVARCHAR(255) | 255 characters | Yes | - | `CK_Suppliers_Email` | Optional contact email. If given it must look like an email address. |
| Phone | NVARCHAR(30) | 30 characters | Yes | - | `CK_Suppliers_Phone` | Optional contact phone number. If given it must look like +63 917 842 3306 or +63 2 8721 4410. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_Suppliers_CreatedAt` | When the supplier was added. |

**Constraint summary - Suppliers**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_Suppliers` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_Suppliers_Name` | UNIQUE | Name | No two rows may have the same value | - |
| `CK_Suppliers_ContactPerson` | CHECK | ContactPerson | NULL, or not blank. | `([ContactPerson] IS NULL OR len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [ContactPerson]))>(0))` |
| `CK_Suppliers_Email` | CHECK | Email | NULL, or a valid-looking email (same rule as Admins.Email). | `([Email] IS NULL OR [Email] like '%_@_%._%' AND NOT [Email] like '%@%@%' AND NOT [Email] like '%..%' AND NOT [Email] like '.%' AND NOT [Email] like '%.' AND NOT [Email] like '@%' AND NOT [Email] like '%@' AND NOT [Email] like '%@.%' AND NOT [Email] like '%.@%' AND NOT [Email] like (((('%[ '+char((9)))+char((10)))+char((13)))+nchar((160)))+']%')` |
| `CK_Suppliers_Name` | CHECK | Name | Not blank. | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Name]))>(0))` |
| `CK_Suppliers_Phone` | CHECK | Phone | NULL, or starts with +63 followed by digits and spaces only, 14 to 17 characters long. | `([Phone] IS NULL OR [Phone] like '+63 %' AND NOT substring([Phone],(5),(30)) like '%[^0-9 ]%' AND (len([Phone])>=(14) AND len([Phone])<=(17)))` |
| `DF_Suppliers_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - Suppliers**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Suppliers` | Clustered | Yes | Id | Primary key |
| `UQ_Suppliers_Name` | Nonclustered | Yes | Name | Unique constraint |

### Locations

Where a stock movement happened (receiving bay, front store, shelf). Every stock movement happens at one location. Stock itself is not kept per location: it is one figure per product for the whole shop, by design for a single-site store.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Locations` | Surrogate key. Generated automatically. |
| Name | NVARCHAR(100) | 100 characters | No | - | `UQ_Locations_Name`, `CK_Locations_Name` | Name of the place where movements happen (for example Receiving Bay). Unique, cannot be blank. |
| Section | NVARCHAR(100) | 100 characters | Yes | - | `CK_Locations_Section` | Optional area inside the location (for example an aisle or rack). |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_Locations_CreatedAt` | When the location was added. |

**Constraint summary - Locations**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_Locations` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_Locations_Name` | UNIQUE | Name | No two rows may have the same value | - |
| `CK_Locations_Name` | CHECK | Name | Not blank. | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Name]))>(0))` |
| `CK_Locations_Section` | CHECK | Section | NULL, or not blank. | `([Section] IS NULL OR len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Section]))>(0))` |
| `DF_Locations_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - Locations**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `PK_Locations` | Clustered | Yes | Id | Primary key |
| `UQ_Locations_Name` | Nonclustered | Yes | Name | Unique constraint |

### Products

The items the store sells. Holds the price, the current stock count and the reorder level. Rows are archived (IsActive = 0), not deleted, so history stays intact.

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_Products` | Surrogate key. Generated automatically. |
| SKU | NVARCHAR(50) | 50 characters | No | - | `UQ_Products_SKU`, `CK_Products_SKU` | Stock keeping unit code printed on the item or shelf, shape LL-AAA-AAA (for example HT-HAM-016). Unique. |
| Name | NVARCHAR(150) | 150 characters | No | - | `CK_Products_Name` | Product name. Cannot be blank. |
| Description | NVARCHAR(1000) | 1000 characters | Yes | - | `CK_Products_Description` | Optional longer text about the product. |
| UnitPrice | DECIMAL(12,2) | precision 12, scale 2 | No | - | `CK_Products_UnitPrice` | Selling price of one unit in Philippine pesos. From 0.01 to 9,999,999.99. |
| CurrentStock | INT | 4 bytes | No | 0 | `CK_Products_CurrentStock`, `DF_Products_CurrentStock` | Units on hand now, from 0 to 1,000,000. Changed only by sp_RecordStockMovement (and the opening stock in sp_AddProduct). |
| ReorderLevel | INT | 4 bytes | No | 5 | `CK_Products_ReorderLevel`, `DF_Products_ReorderLevel` | Stock at or below this number makes the product LOW (0 is OUT). From 0 to 100,000. |
| CategoryId | INT | 4 bytes | No | - | `FK_Products_Categories` | The category of the product. Required. |
| SupplierId | INT | 4 bytes | Yes | - | `FK_Products_Suppliers` | The usual supplier of the product. Optional. |
| IsActive | BIT | 1 byte (shared by up to 8 BIT columns) | No | 1 | `DF_Products_IsActive` | 1 = in use, 0 = archived. Archived products cannot receive stock movements. |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_Products_CreatedAt` | When the product was added. |

**Constraint summary - Products**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_Products` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_Products_SKU` | UNIQUE | SKU | No two rows may have the same value | - |
| `FK_Products_Categories` | FOREIGN KEY | CategoryId | Must match an existing Categories row | References Categories(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_Products_Suppliers` | FOREIGN KEY | SupplierId | Must match an existing Suppliers row | References Suppliers(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `CK_Products_CurrentStock` | CHECK | CurrentStock | Stock is from 0 to 1,000,000 (never negative). | `([CurrentStock]>=(0) AND [CurrentStock]<=(1000000))` |
| `CK_Products_Description` | CHECK | Description | NULL, or not blank. | `([Description] IS NULL OR len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Description]))>(0))` |
| `CK_Products_Name` | CHECK | Name | Not blank. | `(len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Name]))>(0))` |
| `CK_Products_ReorderLevel` | CHECK | ReorderLevel | Reorder level is from 0 to 100,000. | `([ReorderLevel]>=(0) AND [ReorderLevel]<=(100000))` |
| `CK_Products_SKU` | CHECK | SKU | SKU has the shape LL-AAA-AAA: two capital letters, a dash, three capital letters or digits, a dash, three capital letters or digits. | `([SKU] like '[A-Z][A-Z]-[A-Z0-9][A-Z0-9][A-Z0-9]-[A-Z0-9][A-Z0-9][A-Z0-9]')` |
| `CK_Products_UnitPrice` | CHECK | UnitPrice | Price is from 0.01 to 9,999,999.99 (must be above zero). | `([UnitPrice]>=(0.01) AND [UnitPrice]<=(9999999.99))` |
| `DF_Products_CurrentStock` | DEFAULT | CurrentStock | Value used when the column is left out | `((0))` |
| `DF_Products_ReorderLevel` | DEFAULT | ReorderLevel | Value used when the column is left out | `((5))` |
| `DF_Products_IsActive` | DEFAULT | IsActive | Value used when the column is left out | `((1))` |
| `DF_Products_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - Products**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `IX_Products_CategoryId` | Nonclustered | No | CategoryId | Explicit index (speeds up joins and filters) |
| `IX_Products_SupplierId` | Nonclustered | No | SupplierId | Explicit index (speeds up joins and filters) |
| `PK_Products` | Clustered | Yes | Id | Primary key |
| `UQ_Products_SKU` | Nonclustered | Yes | SKU | Unique constraint |

### StockTransactions

The stock ledger. One row for every stock movement: units received (IN), removed (OUT) or corrected by a count (ADJUSTMENT). Each row has a printed slip number (ReferenceNo). Rows are only added, never edited or deleted (a trigger enforces this).

| Column | Data type | Length/Precision | Nullable | Default | Constraint(s) | Description |
|---|---|---|---|---|---|---|
| Id | INT | 4 bytes | No | IDENTITY(1,1) | `PK_StockTransactions` | Surrogate key. Generated automatically. |
| ReferenceNo | VARCHAR(9) | 9 characters | No | concat('TX-',right(concat('000000',NEXT VALUE FOR [dbo].[seq_StockTransactionRef]),(6))) | `UQ_StockTransactions_ReferenceNo`, `CK_StockTransactions_ReferenceNo`, `DF_StockTransactions_ReferenceNo` | Movement slip number, TX- and six digits (for example TX-001152). Filled by the DEFAULT from the sequence seq_StockTransactionRef. Unique. |
| ProductId | INT | 4 bytes | No | - | `FK_StockTransactions_Products` | The product whose stock changed. |
| LocationId | INT | 4 bytes | No | - | `FK_StockTransactions_Locations` | Where the movement happened. |
| AdminId | INT | 4 bytes | No | - | `FK_StockTransactions_Admins` | The admin who recorded the movement. |
| ChangeType | VARCHAR(10) | 10 characters | No | - | `CK_StockTransactions_ChangeType`, `CK_StockTransactions_StockMath` | IN (stock received), OUT (stock removed) or ADJUSTMENT (stock set to a counted total). |
| QuantityChanged | INT | 4 bytes | No | - | `CK_StockTransactions_Quantity`, `CK_StockTransactions_StockMath` | Size of the change in units, from 1 to 1,000,000. For ADJUSTMENT it is the difference between the counted total and the previous stock. |
| StockBefore | INT | 4 bytes | No | - | `CK_StockTransactions_StockBefore`, `CK_StockTransactions_StockMath` | Audit snapshot: the product's stock just before this movement. |
| StockAfter | INT | 4 bytes | No | - | `CK_StockTransactions_StockAfter`, `CK_StockTransactions_StockMath` | Audit snapshot: the product's stock just after this movement. Must agree with ChangeType and QuantityChanged. |
| Notes | NVARCHAR(500) | 500 characters | Yes | - | `CK_StockTransactions_Notes` | Optional free text (for example a supplier delivery number or the reason for an adjustment). |
| CreatedAt | DATETIME2(0) | fractional seconds 0 (to the second) | No | SYSDATETIME() | `DF_StockTransactions_CreatedAt` | When the movement was recorded. |

**Constraint summary - StockTransactions**

| Constraint | Type | Column(s) | Rule | Definition (from the catalog) |
|---|---|---|---|---|
| `PK_StockTransactions` | PRIMARY KEY | Id | Identifies the row; no duplicates, never empty | - |
| `UQ_StockTransactions_ReferenceNo` | UNIQUE | ReferenceNo | No two rows may have the same value | - |
| `FK_StockTransactions_Admins` | FOREIGN KEY | AdminId | Must match an existing Admins row | References Admins(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_StockTransactions_Locations` | FOREIGN KEY | LocationId | Must match an existing Locations row | References Locations(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `FK_StockTransactions_Products` | FOREIGN KEY | ProductId | Must match an existing Products row | References Products(Id); ON DELETE NO ACTION, ON UPDATE NO ACTION |
| `CK_StockTransactions_ChangeType` | CHECK | ChangeType | Only IN, OUT or ADJUSTMENT. | `([ChangeType]='ADJUSTMENT' OR [ChangeType]='OUT' OR [ChangeType]='IN')` |
| `CK_StockTransactions_Notes` | CHECK | Notes | NULL, or not blank. | `([Notes] IS NULL OR len(Trim((((char((9))+char((10)))+char((13)))+char((32)))+nchar((160)) FROM [Notes]))>(0))` |
| `CK_StockTransactions_Quantity` | CHECK | QuantityChanged | Quantity changed is from 1 to 1,000,000. | `([QuantityChanged]>=(1) AND [QuantityChanged]<=(1000000))` |
| `CK_StockTransactions_ReferenceNo` | CHECK | ReferenceNo | Slip number has the shape TX- followed by six digits. | `([ReferenceNo] like 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]')` |
| `CK_StockTransactions_StockAfter` | CHECK | StockAfter | Stock after is from 0 to 1,000,000. | `([StockAfter]>=(0) AND [StockAfter]<=(1000000))` |
| `CK_StockTransactions_StockBefore` | CHECK | StockBefore | Stock before is from 0 to 1,000,000. | `([StockBefore]>=(0) AND [StockBefore]<=(1000000))` |
| `CK_StockTransactions_StockMath` | CHECK | ChangeType, QuantityChanged, StockBefore, StockAfter | The arithmetic must add up: IN: after = before + quantity. OUT: after = before - quantity. ADJUSTMENT: \|after - before\| = quantity. | `([ChangeType]='IN' AND [StockAfter]=([StockBefore]+[QuantityChanged]) OR [ChangeType]='OUT' AND [StockAfter]=([StockBefore]-[QuantityChanged]) OR [ChangeType]='ADJUSTMENT' AND abs([StockAfter]-[StockBefore])=[QuantityChanged])` |
| `DF_StockTransactions_ReferenceNo` | DEFAULT | ReferenceNo | Value used when the column is left out | `(concat('TX-',right(concat('000000',NEXT VALUE FOR [dbo].[seq_StockTransactionRef]),(6))))` |
| `DF_StockTransactions_CreatedAt` | DEFAULT | CreatedAt | Value used when the column is left out | `(sysdatetime())` |

**Indexes - StockTransactions**

| Index | Type | Unique | Key column(s) | Origin |
|---|---|---|---|---|
| `IX_StockTransactions_AdminId` | Nonclustered | No | AdminId | Explicit index (speeds up joins and filters) |
| `IX_StockTransactions_CreatedAt` | Nonclustered | No | CreatedAt | Explicit index (speeds up joins and filters) |
| `IX_StockTransactions_LocationId` | Nonclustered | No | LocationId | Explicit index (speeds up joins and filters) |
| `IX_StockTransactions_ProductId_CreatedAt` | Nonclustered | No | ProductId, CreatedAt | Explicit index (speeds up joins and filters) |
| `PK_StockTransactions` | Clustered | Yes | Id | Primary key |
| `UQ_StockTransactions_ReferenceNo` | Nonclustered | Yes | ReferenceNo | Unique constraint |

## Sequence

`seq_StockTransactionRef` (INT) numbers the movement slips. It was created with `START WITH 1001 INCREMENT BY 1`, minimum 1,001, maximum 999,999, no cycle and no cache, so a server restart does not skip numbers. A rolled-back movement still uses up a number, so gaps are possible and harmless; duplicates are not.

| Property | Value |
|---|---|
| Used by | `DF_StockTransactions_ReferenceNo`, the DEFAULT of `StockTransactions.ReferenceNo` |
| Slip number | `CONCAT('TX-', RIGHT(CONCAT('000000', NEXT VALUE FOR dbo.seq_StockTransactionRef), 6))`, for example `TX-001152` |
| Seed data | The 150 seed movements use TX-001001 to TX-001150. After a fresh build the next movement gets TX-001151. |
| Permission | The app role is denied `UPDATE` on the sequence (the right `NEXT VALUE FOR` needs), so only the procedure can take a number. |

## Views

There are 9 views. 15 of the 16 read procedures select from them (`sp_GetAdminForLogin` reads Admins directly). The app never queries a view itself and its login has no permission on the views; the procedures reach them through ownership chaining.

| View | Source tables | Used by | Purpose |
|---|---|---|---|
| `vw_InventoryOverview` | Categories, Products, Suppliers | sp_GetProducts, sp_GetProduct, sp_GetProductStatusCounts, sp_GetDashboardSummary | All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. |
| `vw_LowStockAlerts` | Categories, Products, Suppliers | sp_GetLowStockAlerts | Active products at or below their reorder level, with supplier contact details, how many units short they are (ShortBy), the UnitPrice and the RestockCost (ShortBy x UnitPrice). |
| `vw_TransactionHistory` | Admins, Locations, Products, StockTransactions | sp_GetTransactionHistory, sp_GetTransactionTotals, sp_GetRecentMovements, sp_GetDashboardSummary | The full stock ledger with the slip number, readable product, location and admin names and a signed quantity (+ in, - out). |
| `vw_CategoryList` | Categories, Products | sp_GetCategories | Categories with the number of active products in each. |
| `vw_SupplierList` | Products, Suppliers | sp_GetSuppliers | Suppliers with the number of active products they supply. |
| `vw_LocationList` | Locations, StockTransactions | sp_GetLocations | Locations with the number of stock movements that happened there. |
| `vw_AdminList` | Admins | sp_GetAdmins, sp_GetAdminStatus | Admins for display, with the IsActive flag. Leaves out PasswordHash on purpose. |
| `vw_StockValueByCategory` | Categories, Products | sp_GetStockValueByCategory | One row per category: active products, units on hand and stock value. Empty categories show 0. |
| `vw_DailyStockFlow` | StockTransactions | sp_GetStockFlow | One row per day that had at least one movement: units in, units out, net count corrections and the number of movements. sp_GetStockFlow fills the days without movements with 0. |

### vw_InventoryOverview

All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. Source tables: Categories, Products, Suppliers. Used by: sp_GetProducts, sp_GetProduct, sp_GetProductStatusCounts, sp_GetDashboardSummary.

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
| StockValue | DECIMAL(18,2) | Yes |
| StockStatus | VARCHAR(3) | Yes |
| IsActive | BIT | No |
| CreatedAt | DATETIME2(0) | No |

### vw_LowStockAlerts

Active products at or below their reorder level, with supplier contact details, how many units short they are (ShortBy), the UnitPrice and the RestockCost (ShortBy x UnitPrice). Source tables: Categories, Products, Suppliers. Used by: sp_GetLowStockAlerts.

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
| StockStatus | VARCHAR(3) | Yes |
| UnitPrice | DECIMAL(12,2) | No |
| RestockCost | DECIMAL(18,2) | Yes |

### vw_TransactionHistory

The full stock ledger with the slip number, readable product, location and admin names and a signed quantity (+ in, - out). Source tables: Admins, Locations, Products, StockTransactions. Used by: sp_GetTransactionHistory, sp_GetTransactionTotals, sp_GetRecentMovements, sp_GetDashboardSummary.

| Column | Data type | Nullable |
|---|---|---|
| TransactionId | INT | No |
| ReferenceNo | VARCHAR(9) | No |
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

Categories with the number of active products in each. Source tables: Categories, Products. Used by: sp_GetCategories.

| Column | Data type | Nullable |
|---|---|---|
| CategoryId | INT | No |
| Name | NVARCHAR(100) | No |
| Description | NVARCHAR(500) | Yes |
| ProductCount | INT | Yes |
| CreatedAt | DATETIME2(0) | No |

### vw_SupplierList

Suppliers with the number of active products they supply. Source tables: Products, Suppliers. Used by: sp_GetSuppliers.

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

Locations with the number of stock movements that happened there. Source tables: Locations, StockTransactions. Used by: sp_GetLocations.

| Column | Data type | Nullable |
|---|---|---|
| LocationId | INT | No |
| Name | NVARCHAR(100) | No |
| Section | NVARCHAR(100) | Yes |
| TransactionCount | INT | Yes |
| CreatedAt | DATETIME2(0) | No |

### vw_AdminList

Admins for display, with the IsActive flag. Leaves out PasswordHash on purpose. Source tables: Admins. Used by: sp_GetAdmins, sp_GetAdminStatus.

| Column | Data type | Nullable |
|---|---|---|
| AdminId | INT | No |
| FullName | NVARCHAR(100) | No |
| Email | NVARCHAR(255) | No |
| IsActive | BIT | No |
| CreatedAt | DATETIME2(0) | No |

### vw_StockValueByCategory

One row per category: active products, units on hand and stock value. Empty categories show 0. Source tables: Categories, Products. Used by: sp_GetStockValueByCategory.

| Column | Data type | Nullable |
|---|---|---|
| CategoryId | INT | No |
| CategoryName | NVARCHAR(100) | No |
| ActiveProducts | INT | Yes |
| Units | INT | No |
| StockValue | DECIMAL(18,2) | Yes |

### vw_DailyStockFlow

One row per day that had at least one movement: units in, units out, net count corrections and the number of movements. sp_GetStockFlow fills the days without movements with 0. Source tables: StockTransactions. Used by: sp_GetStockFlow.

| Column | Data type | Nullable |
|---|---|---|
| Day | DATE | Yes |
| StockIn | INT | Yes |
| StockOut | INT | Yes |
| AdjustNet | INT | Yes |
| Movements | INT | Yes |

## Stored procedures

The app talks to the database only through these 33 stored procedures (17 write, 16 read). Every write procedure uses `SET NOCOUNT ON` and `SET XACT_ABORT ON`, runs in one transaction inside `TRY/CATCH`, trims text input, and raises business errors with `THROW`. Read procedures use `SET NOCOUNT ON` and check their parameters. 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly because no view may expose the password hash. Text parameters are declared one character longer than the column, so too-long input is refused with error 50005 instead of being cut off silently. Step-by-step explanations with real output are in [SP_EXPLANATION.md](SP_EXPLANATION.md).

### Error codes

The message text is shown to the user.

| Code | Name | When it is raised |
|---|---|---|
| 50001 | Not found | The row (product, category, supplier, location or admin) does not exist. |
| 50002 | Duplicate | A unique value (SKU, name or email) is already used. |
| 50003 | Not enough stock | An OUT movement is larger than the stock on hand. |
| 50004 | In use | Cannot delete: other rows still use it. A foreign-key error (547) on delete is also reported as 50004. |
| 50005 | Invalid input | Blank, too long, out of range or badly shaped input; archiving an archived product or restoring an active one; deactivating yourself or the last active admin; a deactivated admin recording stock; a bad search status, page or count. |
| 50006 | Product is archived | A stock movement was tried on an archived product. |
| 50007 | Stock history is read-only | Raised by the trigger on any UPDATE or DELETE of a StockTransactions row. |

### Procedure list

| Procedure | Parameters | Result | Errors raised | Called by (C# method, screen) | Purpose |
|---|---|---|---|---|---|
| `sp_AddCategory` | `@Name NVARCHAR(101)`<br>`@Description NVARCHAR(501)` = NULL | one row: CategoryId | 50005 blank or too long name, too long description<br>50002 name already used | CatalogRepository.AddCategoryAsync on Categories -> Add category | Add a category. |
| `sp_AddLocation` | `@Name NVARCHAR(101)`<br>`@Section NVARCHAR(101)` = NULL | one row: LocationId | 50005 blank or too long name/section<br>50002 name already used | CatalogRepository.AddLocationAsync on Locations -> Add location | Add a stock location. |
| `sp_AddProduct` | `@SKU NVARCHAR(51)`<br>`@Name NVARCHAR(151)`<br>`@Description NVARCHAR(1001)` = NULL<br>`@UnitPrice DECIMAL(12,2)`<br>`@ReorderLevel INT`<br>`@CategoryId INT`<br>`@SupplierId INT` = NULL<br>`@InitialStock INT` = 0<br>`@LocationId INT` = NULL<br>`@AdminId INT` = NULL | one row: ProductId | 50005 blank/too long/badly shaped SKU or name, price or reorder level or stock out of range, missing location/admin when opening stock is given, deactivated admin<br>50001 category, supplier, location or admin not found<br>50002 SKU already used | ProductRepository.AddAsync on Products -> Add product | Add a product. If @InitialStock > 0 it also writes an 'IN' movement "Opening stock" in the same transaction. |
| `sp_AddSupplier` | `@Name NVARCHAR(151)`<br>`@ContactPerson NVARCHAR(101)` = NULL<br>`@Email NVARCHAR(256)` = NULL<br>`@Phone NVARCHAR(31)` = NULL | one row: SupplierId | 50005 blank or too long name/contact, invalid or too long email, invalid or too long phone<br>50002 name already used | CatalogRepository.AddSupplierAsync on Suppliers -> Add supplier | Add a supplier. |
| `sp_ArchiveProduct` | `@ProductId INT` | none | 50001 product not found<br>50005 product is already archived (nothing to do) | ProductRepository.ArchiveAsync on Products -> Archive | Hide a product from daily use (IsActive = 0). History is kept. |
| `sp_ChangeAdminPassword` | `@AdminId INT`<br>`@NewPasswordHash NVARCHAR(256)` | none | 50001 admin not found<br>50005 blank or too long hash | AdminRepository.ChangePasswordAsync on Admins -> Change password | Replace an admin's password hash. |
| `sp_DeleteCategory` | `@CategoryId INT` | none | 50001 category not found<br>50004 at least one product (active or archived) uses it | CatalogRepository.DeleteCategoryAsync on Categories -> Delete | Delete a category that no product uses. The product check locks the rows it reads, so a product added at the same moment cannot slip in; if the foreign key still stops the delete (error 547) it is reported as 50004. |
| `sp_DeleteLocation` | `@LocationId INT` | none | 50001 location not found<br>50004 at least one stock movement uses it | CatalogRepository.DeleteLocationAsync on Locations -> Delete | Delete a location that has no stock movements (locked check; a foreign-key failure, error 547, is reported as 50004). |
| `sp_DeleteSupplier` | `@SupplierId INT` | none | 50001 supplier not found<br>50004 at least one product (active or archived) uses it | CatalogRepository.DeleteSupplierAsync on Suppliers -> Delete | Delete a supplier that no product uses (locked check; a foreign-key failure, error 547, is reported as 50004). |
| `sp_GetAdminForLogin` | `@Email NVARCHAR(256)` | 0 or 1 row: Id, FullName, Email, PasswordHash, IsActive | none | AdminRepository.ValidateCredentialsAsync on Login | Fetch one admin (with password hash and active flag) so the app can check the password and refuse disabled accounts. Read-only. The ONE read procedure that reads a table (dbo.Admins) instead of a view: it must return PasswordHash, and no view ever exposes the hash. |
| `sp_GetAdmins` | none | AdminId, FullName, Email, IsActive, CreatedAt (by name) | none | AdminRepository.ListAsync on Admins | List all admins for the Admins screen (no password hash). |
| `sp_GetAdminStatus` | `@AdminId INT` | 0 or 1 row: AdminId, IsActive (no row = the admin does not exist) | none | AdminRepository.IsActiveAsync on the login cookie check and the open-session check in Program.cs (about once a minute) | Tell whether an admin still exists and is active. The app asks this to sign out a deactivated admin whose session is still open. Never returns the password hash. Read-only. |
| `sp_GetCategories` | none | CategoryId, Name, Description, ProductCount, CreatedAt, ordered by Name | none | CatalogRepository.GetCategoriesAsync on Categories and the category dropdowns | List all categories with their active product count. Read-only. |
| `sp_GetDashboardSummary` | none | one row: TotalActiveProducts, TotalStockUnits, TotalInventoryValue, LowStockCount (LOW + OUT), OutOfStockCount, MovementsLast7Days | none | DashboardRepository.GetSummaryAsync on Dashboard | Headline numbers for the dashboard. Read-only. Reads only views (vw_InventoryOverview and vw_TransactionHistory). Product figures count ACTIVE products only. LowStockCount counts products that need reordering: LOW plus OUT (so it is larger than the number of LOW products alone). |
| `sp_GetLocations` | none | LocationId, Name, Section, TransactionCount, CreatedAt, ordered by Name | none | CatalogRepository.GetLocationsAsync on Locations and the location dropdowns | List all locations with their movement count. Read-only. |
| `sp_GetLowStockAlerts` | none | vw_LowStockAlerts columns (including UnitPrice and RestockCost = ShortBy x UnitPrice), ordered OUT first, ShortBy DESC, ProductName | none | StockRepository.GetLowStockAsync on Low stock, the Dashboard Needs reorder panel and the sidebar badge | Active products at or below their reorder level, with the supplier contact. OUT products come first, then the biggest shortfall. Read-only. |
| `sp_GetProduct` | `@ProductId INT` | 0 or 1 row with the vw_InventoryOverview columns | none | ProductRepository.GetAsync on the Record movement sheet | Fetch one product (active or archived). Read-only. |
| `sp_GetProducts` | `@Search NVARCHAR(151)` = NULL<br>`@CategoryId INT` = NULL<br>`@SupplierId INT` = NULL<br>`@Status VARCHAR(4)` = NULL<br>`@IsActive BIT` = 1 | vw_InventoryOverview columns, ordered by ProductName, ProductId | 50005 search text too long, bad status | ProductRepository.ListAsync on Products and on the movement product picker | Search and filter the product list. Read-only. |
| `sp_GetProductStatusCounts` | `@Search NVARCHAR(151)` = NULL<br>`@CategoryId INT` = NULL<br>`@SupplierId INT` = NULL | one row: AllActive, InStock, Low, OutOfStock, Archived (0 when nothing matches) | 50005 search text too long | ProductRepository.GetStatusCountsAsync on Products (tab counts) | The numbers on the Products status tabs, for the current search, category and supplier filters. Read-only. AllActive = active products; InStock, Low and OutOfStock split the active ones by stock status (OK, LOW, OUT), so AllActive = InStock + Low + OutOfStock. Archived counts the archived products that match the same filters. |
| `sp_GetRecentMovements` | `@Count INT` = 8 | vw_TransactionHistory columns, ordered CreatedAt DESC, TransactionId DESC | 50005 count outside 1 to 100 | DashboardRepository.GetRecentMovementsAsync on Dashboard | The latest stock movements, newest first. Read-only. |
| `sp_GetStockFlow` | `@Days INT` = 14 | @Days rows, oldest first: Day, StockIn, StockOut, AdjustNet, Movements (reads vw_DailyStockFlow) | 50005 @Days is missing or outside 1 to 90 | DashboardRepository.GetStockFlowAsync on Dashboard (Stock flow) | Units in, units out and net count changes per day for the Stock flow chart on the Dashboard. Returns one row for EVERY day of the period, today included. A day with no movement shows 0 in every column. Read-only. The days are counted from the server's date today, so the rows change as time passes. |
| `sp_GetStockValueByCategory` | none | CategoryId, CategoryName, ActiveProducts, Units, StockValue, ordered StockValue DESC, CategoryName | none | DashboardRepository.GetValueByCategoryAsync on Dashboard | Stock value per category for the dashboard chart (active products only; empty categories show 0). Read-only. |
| `sp_GetSuppliers` | none | SupplierId, Name, ContactPerson, Email, Phone, ProductCount, CreatedAt, ordered by Name | none | CatalogRepository.GetSuppliersAsync on Suppliers and the supplier dropdowns | List all suppliers with their active product count. Read-only. |
| `sp_GetTransactionHistory` | `@Search NVARCHAR(151)` = NULL<br>`@ChangeType VARCHAR(11)` = NULL<br>`@ProductId INT` = NULL<br>`@LocationId INT` = NULL<br>`@FromDate DATE` = NULL<br>`@ToDate DATE` = NULL<br>`@PageNumber INT` = 1<br>`@PageSize INT` = 20 | vw_TransactionHistory columns + TotalCount (all rows that match, before paging), ordered CreatedAt DESC, TransactionId DESC | 50005 bad change type, page number or page size, search text too long, @FromDate after @ToDate | StockRepository.GetTransactionsAsync on Stock movements; StockRepository.ListTransactionsAsync on the CSV export | Search, filter and page the stock ledger, newest first. Read-only. |
| `sp_GetTransactionTotals` | `@Search NVARCHAR(151)` = NULL<br>`@ChangeType VARCHAR(11)` = NULL<br>`@ProductId INT` = NULL<br>`@LocationId INT` = NULL<br>`@FromDate DATE` = NULL<br>`@ToDate DATE` = NULL | one row: InUnits, InCount, OutUnits, OutCount, AdjustNet (signed, can be negative), AdjustCount, Movements (all matching rows). Every number is 0 when nothing matches. | 50005 bad change type, search text too long, @FromDate after @ToDate | StockRepository.GetTransactionTotalsAsync on Stock movements | The summary line above the Stock movements table: totals for every row that matches the filters (all pages, not just the visible one). Same filters and the same rules as sp_GetTransactionHistory, without paging. Read-only. |
| `sp_RecordStockMovement` | `@ProductId INT`<br>`@LocationId INT`<br>`@AdminId INT`<br>`@ChangeType VARCHAR(11)`<br>`@Quantity INT` = NULL<br>`@CountedStock INT` = NULL<br>`@Notes NVARCHAR(501)` = NULL | one row: TransactionId, StockBefore, StockAfter, ReferenceNo | 50005 bad type, missing/zero/too big quantity, bad counted stock, counted stock equals current stock, stock would go above 1,000,000, too long notes, deactivated admin<br>50001 product, location or admin not found<br>50006 product is archived<br>50003 OUT quantity is more than the stock on hand | StockRepository.RecordMovementAsync on the Record movement sheet (top bar, Dashboard Stock in/out, Low stock, Product rows) | The only way stock changes after a product is created (sp_AddProduct can set opening stock). Locks the product row, works out the new stock, updates the product and writes the ledger row (the ReferenceNo slip number is filled by the table DEFAULT), all in one transaction. |
| `sp_RegisterAdmin` | `@FullName NVARCHAR(101)`<br>`@Email NVARCHAR(256)`<br>`@PasswordHash NVARCHAR(256)` | one row: AdminId | 50005 blank or too long name/hash, bad or too long email<br>50002 email already registered | AdminRepository.RegisterAsync on Admins -> Add admin | Create a new admin account (active). |
| `sp_RestoreProduct` | `@ProductId INT` | none | 50001 product not found<br>50005 product is already active (nothing to do) | ProductRepository.RestoreAsync on Products -> Restore | Bring an archived product back (IsActive = 1). |
| `sp_SetAdminActive` | `@AdminId INT`<br>`@IsActive BIT`<br>`@ActingAdminId INT` | none | 50005 missing parameter, deactivating yourself, deactivating the last active admin<br>50001 admin or acting admin not found | AdminRepository.SetActiveAsync on Admins -> Deactivate / Reactivate | Disable (0) or re-enable (1) an admin account. Two guards keep the system usable: you cannot deactivate yourself and you cannot deactivate the last active admin. Setting the value it already has is allowed and changes nothing. |
| `sp_UpdateCategory` | `@CategoryId INT`<br>`@Name NVARCHAR(101)`<br>`@Description NVARCHAR(501)` = NULL | none | 50001 category not found<br>50005 blank or too long name, too long description<br>50002 name used by another category | CatalogRepository.UpdateCategoryAsync on Categories -> Edit category | Rename or re-describe a category. |
| `sp_UpdateLocation` | `@LocationId INT`<br>`@Name NVARCHAR(101)`<br>`@Section NVARCHAR(101)` = NULL | none | 50001 location not found<br>50005 blank or too long name/section<br>50002 name used by another location | CatalogRepository.UpdateLocationAsync on Locations -> Edit location | Rename a location or change its section. |
| `sp_UpdateProduct` | `@ProductId INT`<br>`@SKU NVARCHAR(51)`<br>`@Name NVARCHAR(151)`<br>`@Description NVARCHAR(1001)` = NULL<br>`@UnitPrice DECIMAL(12,2)`<br>`@ReorderLevel INT`<br>`@CategoryId INT`<br>`@SupplierId INT` = NULL | none | 50001 product, category or supplier not found<br>50005 blank/too long/badly shaped SKU or name, price or reorder level out of range<br>50002 SKU already used by another product | ProductRepository.UpdateAsync on Products -> Edit product | Edit product details. Never changes stock (use sp_RecordStockMovement for that). Archived products can be edited too (for example to fix a typo before restoring). |
| `sp_UpdateSupplier` | `@SupplierId INT`<br>`@Name NVARCHAR(151)`<br>`@ContactPerson NVARCHAR(101)` = NULL<br>`@Email NVARCHAR(256)` = NULL<br>`@Phone NVARCHAR(31)` = NULL | none | 50001 supplier not found<br>50005 blank or too long name/contact, invalid or too long email, invalid or too long phone<br>50002 name used by another supplier | CatalogRepository.UpdateSupplierAsync on Suppliers -> Edit supplier | Edit a supplier. |

## Triggers

| Trigger | Table | Event | Purpose |
|---|---|---|---|
| `trg_StockTransactions_BlockChanges` | StockTransactions | `INSTEAD OF UPDATE, DELETE` | Keeps the stock ledger append-only. Any UPDATE or DELETE is not applied and raises error 50007 "Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead." New rows are still added through `sp_RecordStockMovement`. The first line is `IF @@ROWCOUNT = 0 RETURN`, so a statement that matches no rows does nothing. |

Limit: a DBA with enough rights can still run `TRUNCATE TABLE` or `ALTER TABLE ... DISABLE TRIGGER`; a trigger cannot stop either. The app login has no such rights.

## Security and backup

**`database/security.sql`** (run after the main script) sets up a least-privilege login for the app:

| Object | Detail |
|---|---|
| Login `invtracker_app` | Server login, SQL authentication, password policy on (`CHECK_POLICY = ON`). The password is passed with `sqlcmd -v AppPassword=...` and saved by `setup.ps1` in .NET user-secrets (in your Windows profile, outside the repository). The password may contain a single quote and must not contain a double quote. |
| User `invtracker_app` | The database user mapped to the login. |
| Role `app_executor` | Holds all app permissions. `invtracker_app` is its only member. |
| Grants | `EXECUTE` on the 33 `sp_*` procedures (listed one by one). Nothing else: no `SELECT` on any view or table. |
| Denies | `SELECT, INSERT, UPDATE, DELETE` on the 6 tables. `UPDATE` on the sequence `seq_StockTransactionRef`. The views have no grant, so a `SELECT` on a view fails too. |

This works because of ownership chaining: the views, procedures, tables and the sequence all belong to `dbo` in the same database, so SQL Server checks permission only on the procedure that is called, not on the views and tables behind it. That is why the role needs `EXECUTE` and nothing else (least privilege): the app never queries a view itself. The app can run `sp_RecordStockMovement` (which updates Products, inserts into StockTransactions and takes the next slip number) but cannot read, change or number anything itself. The end of the script proves it with `EXECUTE AS USER`: seven denied checks (a SELECT, INSERT, UPDATE or DELETE on a table, a SELECT on `StockTransactions`, `NEXT VALUE FOR` on the sequence and a SELECT on the view `vw_InventoryOverview` all fail with error 229) and seven allowed ones (`sp_GetProducts`, `sp_GetDashboardSummary`, `sp_GetStockFlow`, `sp_GetTransactionTotals`, `sp_GetProductStatusCounts`, `sp_GetAdminStatus` and `sp_RecordStockMovement`, rolled back). A database rebuild removes the database user and role but not the server login, so run `security.sql` again after every rebuild (`setup.ps1` does this).

**`database/backup.sql`** protects the database (recovery model: FULL):

| Step | What it does |
|---|---|
| 1 | `DBCC CHECKDB WITH NO_INFOMSGS` proves there is no corruption before the backup. |
| 2 | `BACKUP DATABASE` full backup with `CHECKSUM` (and `COMPRESSION` when the edition supports it) to `InventoryTrackerDb_full_<date>_<time>.bak`. |
| 3 | `BACKUP LOG` log backup straight after, so the FULL-recovery log does not grow without limit. |
| 4 | `RESTORE VERIFYONLY` reads both files back and checks their checksums. It proves the files are readable. It is not a test restore. |

`BackupDir` is a sqlcmd variable and must always be given. An empty value means the SQL Server default backup folder:

```powershell
sqlcmd -S localhost -E -C -b -v BackupDir="" -i database\backup.sql
sqlcmd -S localhost -E -C -b -v BackupDir="D:\Backups" -i database\backup.sql
```

The end of the file has commented restore examples: A (full backup only), B (full plus log) and C (restore as a copy, which was run and checked).

## Tests

`database/tests.sql` runs 368 checks (constraints, stored procedures, the trigger, the seed data and the slip numbers) and ends with the line `SUMMARY: 368 passed, 0 failed, 368 total`. It can be run again on the same database.
