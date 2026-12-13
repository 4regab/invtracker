# Logical Model Representation (LMR) - Inventory Tracker

The LMR describes the logical model of database `InventoryTrackerDb` (Microsoft SQL Server): the 6 tables, their columns and keys, how the tables relate, why the design is in Third Normal Form (3NF) with two planned exceptions, and which views, stored procedures, trigger and sequence sit on top of it. Column-level detail (lengths, defaults, constraint rules) is in [DDR.md](DDR.md). Every stored procedure is explained in [SP_EXPLANATION.md](SP_EXPLANATION.md). The diagram source is [ERD.drawio](ERD.drawio) (editable in draw.io / diagrams.net).

## 1. Overview of the model

A small hardware and home-supply store needs to know what it stocks, how much is left, who supplies it, and who changed the stock and when. The model has four reference tables, one table for the products, and one ledger table.

| Table | Why it exists |
|---|---|
| Admins | The people who sign in. A stock movement must say who made it. An admin can be deactivated without losing the history. A deactivated admin cannot sign in or record stock, and an open session is signed out within about a minute. |
| Categories | The groups products belong to. One category row is shared by many products. |
| Suppliers | The companies that deliver products. Kept apart so contact details are stored once. |
| Locations | Where a stock movement happened (receiving bay, front store, shelf). Kept apart so a place name is stored once. It does not split the stock: stock is one figure per product (see the design decision in section 5). |
| Products | The items sold, with price, current stock and reorder level. |
| StockTransactions | The ledger. One row for each stock movement (IN, OUT or ADJUSTMENT), with a unique slip number `ReferenceNo`. |

## 2. Normalisation

### Why the model is in Third Normal Form (3NF)

- **1NF - no repeating groups.** Every column holds one value. A product has one category column and one supplier column. It does not have "Supplier1, Supplier2" or a list of movements. Many movements for one product are many rows in StockTransactions.
- **2NF - no partial dependencies.** Every table has a single-column key (`Id`), so a non-key column cannot depend on only part of a key.
- **3NF - no transitive dependencies.** A non-key column depends only on the key of its own table. Category name is stored in Categories, not in Products. Supplier name, contact person, email and phone are stored in Suppliers. Location name and admin name are stored once and reached through `LocationId` and `AdminId`. Changing a supplier's phone number is one update in one row.
- **Display values are not stored.** Stock value (UnitPrice x CurrentStock), stock status (OK, LOW, OUT), the shortfall in the low-stock list and the signed quantity are calculated in the views.

The model has **two planned redundancies**. Each one is kept safe by a CHECK constraint and by a single write procedure, so the copies cannot disagree.

### Planned redundancy 1: `Products.CurrentStock`

The same figure could be worked out from the ledger, so it is a stored total. It is kept on purpose so every screen reads the stock without adding up the ledger. It stays correct because the only way to change it after a product is created is `sp_RecordStockMovement`, which updates the product and writes the ledger row in one transaction. (`sp_AddProduct` sets the opening stock and writes the matching IN row in one transaction.) `CK_Products_CurrentStock` keeps it between 0 and 1,000,000, so it can never go below zero. `tests.sql` checks that, in the seed data, the stored stock equals the last `StockAfter` of every product.

### Planned redundancy 2: the ledger snapshot (StockBefore, StockAfter and QuantityChanged)

Each ledger row stores the product's stock before and after the movement, and the quantity. Strictly, this is a second planned redundancy: `QuantityChanged` always equals |StockAfter - StockBefore|, so it is a dependency between non-key columns, and each StockBefore repeats the previous row's StockAfter for the same product. It is kept on purpose, for three reasons:

1. **ADJUSTMENT can go up or down.** A count correction may add or remove units, but `QuantityChanged` must always be above zero. Storing before and after tells the reader the direction, and the size of the change stays positive.
2. **Every row proves its own arithmetic.** `CK_StockTransactions_StockMath` requires After = Before + Quantity for IN, After = Before - Quantity for OUT, and |After - Before| = Quantity for ADJUSTMENT. `CK_StockTransactions_StockBefore` and `CK_StockTransactions_StockAfter` keep both numbers between 0 and 1,000,000. A wrong row cannot be saved, so the update anomalies that 3NF is meant to prevent cannot happen.
3. **History survives.** The snapshot records what the stock was at that moment, even after later movements, price edits or archiving. The trigger `trg_StockTransactions_BlockChanges` stops ledger rows from being edited or deleted, so the snapshot can never drift.

`ReferenceNo` (the slip number) is not a copy of anything. It is a business key that is printed on the movement slip, taken from the sequence `seq_StockTransactionRef` by a column DEFAULT, and protected by `UQ_StockTransactions_ReferenceNo`.

## 3. Relational schema

Notation: `Table (attributes)`. The primary key is in **bold**. A foreign key is marked with \*.

- Admins (**Id**, FullName, Email, PasswordHash, IsActive, CreatedAt)
- Categories (**Id**, Name, Description, CreatedAt)
- Suppliers (**Id**, Name, ContactPerson, Email, Phone, CreatedAt)
- Locations (**Id**, Name, Section, CreatedAt)
- Products (**Id**, SKU, Name, Description, UnitPrice, CurrentStock, ReorderLevel, CategoryId\*, SupplierId\*, IsActive, CreatedAt)
- StockTransactions (**Id**, ReferenceNo, ProductId\*, LocationId\*, AdminId\*, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes, CreatedAt)

Keys:

- **Admins**: primary key Id; unique Email.
- **Categories**: primary key Id; unique Name.
- **Suppliers**: primary key Id; unique Name.
- **Locations**: primary key Id; unique Name.
- **Products**: primary key Id; unique SKU; foreign keys CategoryId -> Categories(Id); SupplierId -> Suppliers(Id) (optional, may be NULL).
- **StockTransactions**: primary key Id; unique ReferenceNo; foreign keys AdminId -> Admins(Id); LocationId -> Locations(Id); ProductId -> Products(Id).

## 4. Entity-relationship diagram

![Inventory Tracker ERD](ERD.png)

Notation: two short bars mark the "exactly one" (parent) end. A crow's foot with a ring is the "zero or many" (child) end. On the Suppliers end a ring replaces one bar ("zero or one"), so a product may have no supplier. Italic column names are foreign keys.

### Text version (Mermaid)

```mermaid
erDiagram
    Categories ||--o{ Products : "has"
    Suppliers |o--o{ Products : "supplies"
    Admins ||--o{ StockTransactions : "records"
    Locations ||--o{ StockTransactions : "hosts"
    Products ||--o{ StockTransactions : "is moved in"
    Admins {
        INT Id PK
        NVARCHAR FullName
        NVARCHAR Email UK
        NVARCHAR PasswordHash
        BIT IsActive
        DATETIME2 CreatedAt
    }
    Categories {
        INT Id PK
        NVARCHAR Name UK
        NVARCHAR Description
        DATETIME2 CreatedAt
    }
    Suppliers {
        INT Id PK
        NVARCHAR Name UK
        NVARCHAR ContactPerson
        NVARCHAR Email
        NVARCHAR Phone
        DATETIME2 CreatedAt
    }
    Locations {
        INT Id PK
        NVARCHAR Name UK
        NVARCHAR Section
        DATETIME2 CreatedAt
    }
    Products {
        INT Id PK
        NVARCHAR SKU UK
        NVARCHAR Name
        NVARCHAR Description
        DECIMAL UnitPrice
        INT CurrentStock
        INT ReorderLevel
        INT CategoryId FK
        INT SupplierId FK
        BIT IsActive
        DATETIME2 CreatedAt
    }
    StockTransactions {
        INT Id PK
        VARCHAR ReferenceNo UK
        INT ProductId FK
        INT LocationId FK
        INT AdminId FK
        VARCHAR ChangeType
        INT QuantityChanged
        INT StockBefore
        INT StockAfter
        NVARCHAR Notes
        DATETIME2 CreatedAt
    }
```

## 5. Relationships

| Parent | Child | Foreign key column | Cardinality | Parent required? | Delete rule |
|---|---|---|---|---|---|
| Categories | Products | Products.CategoryId (`FK_Products_Categories`) | one Category to many Products (1 : N) | Mandatory | No Action |
| Suppliers | Products | Products.SupplierId (`FK_Products_Suppliers`) | one Supplier to many Products (1 : N) | Optional (SupplierId may be NULL) | No Action |
| Admins | StockTransactions | StockTransactions.AdminId (`FK_StockTransactions_Admins`) | one Admin to many StockTransactions (1 : N) | Mandatory | No Action |
| Locations | StockTransactions | StockTransactions.LocationId (`FK_StockTransactions_Locations`) | one Location to many StockTransactions (1 : N) | Mandatory | No Action |
| Products | StockTransactions | StockTransactions.ProductId (`FK_StockTransactions_Products`) | one Product to many StockTransactions (1 : N) | Mandatory | No Action |

All five foreign keys use `ON DELETE NO ACTION` and `ON UPDATE NO ACTION`. A parent row that is still used cannot be deleted. The delete procedures check this first and return error 50004 with a friendly message. Products are archived (`IsActive = 0`) and never deleted, so the ledger always has its product.

StockTransactions is the only table that carries three foreign keys. It links Products, Locations and Admins, which answers "what changed, where, and who did it".

### Design decision: one stock figure per product

A location is where a movement happened (receiving bay, front store, shelf). It is not a stock bin. `Products.CurrentStock` is one figure for the whole shop, and `StockTransactions.LocationId` only records where each movement took place. This is deliberate for a single-site store: there is one source of truth for the stock, and the ledger still shows where every movement happened. The database therefore cannot answer "how many hammers are on Shelf A".

The alternative, if the shop ever needs stock per location, is a table `ProductStock (ProductId FK, LocationId FK, Quantity CHECK >= 0, PRIMARY KEY (ProductId, LocationId))`, kept by `sp_RecordStockMovement` in the same transaction as the ledger row, with `Products.CurrentStock` becoming the sum of its rows. It was left out on purpose to keep the model simple.

## 6. Database objects on top of the tables

| Object type | Count |
|---|---|
| Tables | 6 |
| Views | 9 |
| Stored procedures | 33 (17 write, 16 read) |
| Triggers | 1 |
| Sequences | 1 |

### Views (15 of the 16 read procedures select from these)

| View | Purpose |
|---|---|
| `vw_InventoryOverview` | All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. |
| `vw_LowStockAlerts` | Active products at or below their reorder level, with supplier contact details, how many units short they are (ShortBy), the UnitPrice and the RestockCost (ShortBy x UnitPrice). |
| `vw_TransactionHistory` | The full stock ledger with the slip number, readable product, location and admin names and a signed quantity (+ in, - out). |
| `vw_CategoryList` | Categories with the number of active products in each. |
| `vw_SupplierList` | Suppliers with the number of active products they supply. |
| `vw_LocationList` | Locations with the number of stock movements that happened there. |
| `vw_AdminList` | Admins for display, with the IsActive flag. Leaves out PasswordHash on purpose. |
| `vw_StockValueByCategory` | One row per category: active products, units on hand and stock value. Empty categories show 0. |
| `vw_DailyStockFlow` | One row per day that had at least one movement: units in, units out, net count corrections and the number of movements. sp_GetStockFlow fills the days without movements with 0. |

### Stored procedures (the app calls only these)

The app has no SQL text in its C# code. Every screen calls one of these 33 stored procedures. The 17 that write data each run in one transaction with `TRY/CATCH` and raise user-facing errors with codes 50001 to 50006 (50007 comes from the trigger below). The 16 read-only ones check their parameters and select from the views, except `sp_GetAdminForLogin`. 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly because no view may expose the password hash. Details, parameters and real output for each are in [SP_EXPLANATION.md](SP_EXPLANATION.md).

| Procedure | Type | Purpose |
|---|---|---|
| [`sp_GetAdminForLogin`](SP_EXPLANATION.md#sp_getadminforlogin) | read | Fetch one admin, with the password hash and the active flag, so the app can check the password. |
| [`sp_GetAdmins`](SP_EXPLANATION.md#sp_getadmins) | read | List all admins for the Admins screen, without the password hash. |
| [`sp_GetAdminStatus`](SP_EXPLANATION.md#sp_getadminstatus) | read | Tell whether an admin still exists and is active, so the app can sign out a deactivated admin. |
| [`sp_RegisterAdmin`](SP_EXPLANATION.md#sp_registeradmin) | write | Create a new admin account (active). |
| [`sp_SetAdminActive`](SP_EXPLANATION.md#sp_setadminactive) | write | Deactivate or reactivate an admin account. |
| [`sp_ChangeAdminPassword`](SP_EXPLANATION.md#sp_changeadminpassword) | write | Replace an admin's password hash. |
| [`sp_GetProducts`](SP_EXPLANATION.md#sp_getproducts) | read | Search and filter the product list. |
| [`sp_GetProduct`](SP_EXPLANATION.md#sp_getproduct) | read | Fetch one product, active or archived. |
| [`sp_GetProductStatusCounts`](SP_EXPLANATION.md#sp_getproductstatuscounts) | read | The numbers on the Products status tabs, for the current search, category and supplier filters. |
| [`sp_AddProduct`](SP_EXPLANATION.md#sp_addproduct) | write | Add a product. With opening stock it also writes an IN movement "Opening stock". |
| [`sp_UpdateProduct`](SP_EXPLANATION.md#sp_updateproduct) | write | Edit product details. It never changes stock. |
| [`sp_ArchiveProduct`](SP_EXPLANATION.md#sp_archiveproduct) | write | Hide a product from daily use (IsActive = 0). The history is kept. |
| [`sp_RestoreProduct`](SP_EXPLANATION.md#sp_restoreproduct) | write | Bring an archived product back (IsActive = 1). |
| [`sp_RecordStockMovement`](SP_EXPLANATION.md#sp_recordstockmovement) | write | The only way stock changes after a product is created: lock, check, update, write the ledger row. |
| [`sp_GetTransactionHistory`](SP_EXPLANATION.md#sp_gettransactionhistory) | read | Search, filter and page the stock movement ledger, newest first. |
| [`sp_GetTransactionTotals`](SP_EXPLANATION.md#sp_gettransactiontotals) | read | The summary line above the Stock movements table: totals for every row that matches the filters. |
| [`sp_GetLowStockAlerts`](SP_EXPLANATION.md#sp_getlowstockalerts) | read | Products that need reordering (LOW and OUT) with the supplier contact. |
| [`sp_GetRecentMovements`](SP_EXPLANATION.md#sp_getrecentmovements) | read | The newest stock movements for the dashboard feed. |
| [`sp_GetDashboardSummary`](SP_EXPLANATION.md#sp_getdashboardsummary) | read | The headline numbers for the dashboard cards. |
| [`sp_GetStockFlow`](SP_EXPLANATION.md#sp_getstockflow) | read | Units in, units out and net count changes for each of the last days, for the Dashboard Stock flow chart. |
| [`sp_GetStockValueByCategory`](SP_EXPLANATION.md#sp_getstockvaluebycategory) | read | Stock value per category for the dashboard chart. |
| [`sp_GetCategories`](SP_EXPLANATION.md#sp_getcategories) | read | List all categories with the number of active products in each. |
| [`sp_AddCategory`](SP_EXPLANATION.md#sp_addcategory) | write | Add a category. |
| [`sp_UpdateCategory`](SP_EXPLANATION.md#sp_updatecategory) | write | Rename or re-describe a category. |
| [`sp_DeleteCategory`](SP_EXPLANATION.md#sp_deletecategory) | write | Delete a category that no product uses. |
| [`sp_GetSuppliers`](SP_EXPLANATION.md#sp_getsuppliers) | read | List all suppliers with the number of active products they supply. |
| [`sp_AddSupplier`](SP_EXPLANATION.md#sp_addsupplier) | write | Add a supplier. |
| [`sp_UpdateSupplier`](SP_EXPLANATION.md#sp_updatesupplier) | write | Edit a supplier. |
| [`sp_DeleteSupplier`](SP_EXPLANATION.md#sp_deletesupplier) | write | Delete a supplier that no product uses. |
| [`sp_GetLocations`](SP_EXPLANATION.md#sp_getlocations) | read | List all locations with the number of movements at each. |
| [`sp_AddLocation`](SP_EXPLANATION.md#sp_addlocation) | write | Add a stock location. |
| [`sp_UpdateLocation`](SP_EXPLANATION.md#sp_updatelocation) | write | Rename a location or change its section. |
| [`sp_DeleteLocation`](SP_EXPLANATION.md#sp_deletelocation) | write | Delete a location that has no stock movements. |

### Trigger

| Trigger | Purpose |
|---|---|
| `trg_StockTransactions_BlockChanges` | `INSTEAD OF UPDATE, DELETE` on StockTransactions. Blocks edits and deletes of ledger rows and raises error 50007. Corrections are new ADJUSTMENT rows. |

### Sequence

| Sequence | Purpose |
|---|---|
| `seq_StockTransactionRef` | Numbers the movement slips. The column DEFAULT of `StockTransactions.ReferenceNo` builds `TX-` plus six digits from it (for example `TX-001152`). Starts at 1001, no cycle. |

### Security and backup scripts

| Object | Purpose |
|---|---|
| `invtracker_app` (login and user) | The app's SQL login. No table or view permissions. It can only run procedures. |
| `app_executor` (role) | `EXECUTE` on the 33 procedures and nothing else (no `SELECT` on the views). `DENY` on the 6 tables and on the sequence. Created by `database/security.sql`. |
| `database/backup.sql` | `DBCC CHECKDB`, full backup with checksum, log backup, then `RESTORE VERIFYONLY`. |

See [DDR.md](DDR.md#security-and-backup) for details.
