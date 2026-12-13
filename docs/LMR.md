# Logical Model Representation (LMR) — Inventory Tracker

The LMR is the entity-relationship diagram (ERD) of database `InventoryTrackerDb` (SQL Server). It shows the 6 tables, their columns and keys, and how the tables relate. Column-level detail (lengths, defaults, constraint rules) is in [DDR.md](DDR.md). The diagram source is [ERD.drawio](ERD.drawio) (editable in draw.io / diagrams.net).

## 1. Overview of the model

A small hardware and home-supply store needs to know what it stocks, how much is left, who supplies it, and who changed the stock and when. The model has four reference tables, one table for the products, and one ledger table.

| Table | Why it exists |
|---|---|
| Admins | The people who sign in. A stock movement must say who made it. |
| Categories | The groups products belong to. One category row is shared by many products. |
| Suppliers | The companies that deliver products. Kept apart so contact details are stored once. |
| Locations | The places where stock is kept or handled. Kept apart so a place name is stored once. |
| Products | The items sold, with price, current stock and reorder level. |
| StockTransactions | The ledger. One row for each stock change (IN, OUT or ADJUSTMENT). |

### Why the model is in Third Normal Form (3NF)

- **1NF — no repeating groups.** Every column holds one value. A product has one category column and one supplier column. It does not have "Supplier1, Supplier2" or a list of movements. Many movements for one product are many rows in StockTransactions.
- **2NF — no partial dependencies.** Every table has a single-column key (`Id`), so a non-key column cannot depend on only part of a key.
- **3NF — no transitive dependencies.** A non-key column depends only on the key of its own table. Category name is stored in Categories, not in Products. Supplier name, contact person, email and phone are stored in Suppliers. Location name and admin name are stored once and reached through `LocationId` and `AdminId`. Changing a supplier's phone number is one update in one row.
- **Values that can be worked out are not stored.** Stock value (UnitPrice x CurrentStock), stock status (OK, LOW, OUT), the shortfall in the low-stock list and the signed quantity are calculated in the views.
- **One planned exception: `Products.CurrentStock`.** The same figure could be worked out from the ledger, so it is a stored total. It is kept on purpose for fast reads. It stays correct because the only way to change it is `sp_RecordStockMovement` (and the opening stock in `sp_AddProduct`), which update the product and write the ledger row in one transaction. A `CHECK` keeps it from going below zero.

### Why StockBefore and StockAfter are an audit snapshot

Each ledger row stores the product's stock before and after the movement. There are three reasons:

1. **ADJUSTMENT can go up or down.** A stock count fix may add or remove units, but `QuantityChanged` must always be above zero. Storing before and after tells the reader the direction, and the size of the change stays positive.
2. **The ledger can be checked.** `CK_StockTransactions_StockMath` requires After = Before + Quantity for IN, After = Before − Quantity for OUT, and |After − Before| = Quantity for ADJUSTMENT. A wrong row cannot be saved. `CK_StockTransactions_StockNotNegative` stops either number from going below zero.
3. **History survives.** The snapshot records what the stock was at that moment, even after later movements, price edits or archiving. The app only adds ledger rows and never edits them.

This does not break 3NF. The two numbers describe the event on that row. They are not a copy of data kept elsewhere, because `Products.CurrentStock` changes over time and the snapshot does not.

## 2. Entity-relationship diagram

![Inventory Tracker ERD](ERD.png)

Notation: a single bar is the "one" (parent) end. A crow's foot with a ring is the "zero or many" (child) end. A ring beside the bar on the Suppliers end means a product may have no supplier. Italic column names are foreign keys.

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

## 3. Relationships

| Parent | Child | Foreign key column | Cardinality | Parent required? | Delete rule |
|---|---|---|---|---|---|
| Categories | Products | Products.CategoryId (`FK_Products_Categories`) | one Category to many Products (1 : N) | Mandatory | No Action |
| Suppliers | Products | Products.SupplierId (`FK_Products_Suppliers`) | one Supplier to many Products (1 : N) | Optional (SupplierId may be NULL) | No Action |
| Admins | StockTransactions | StockTransactions.AdminId (`FK_StockTransactions_Admins`) | one Admin to many StockTransactions (1 : N) | Mandatory | No Action |
| Locations | StockTransactions | StockTransactions.LocationId (`FK_StockTransactions_Locations`) | one Location to many StockTransactions (1 : N) | Mandatory | No Action |
| Products | StockTransactions | StockTransactions.ProductId (`FK_StockTransactions_Products`) | one Product to many StockTransactions (1 : N) | Mandatory | No Action |

All five foreign keys use `ON DELETE NO ACTION` and `ON UPDATE NO ACTION`. A parent row that is still used cannot be deleted. The delete procedures check this first and return error 50004 with a friendly message. Products are archived (`IsActive = 0`) and never deleted, so the ledger always has its product.

StockTransactions is the only table that carries three foreign keys. It links Products, Locations and Admins, which answers "what changed, where, and who did it".

## 4. Views (the app reads only from these)

| View | Purpose |
|---|---|
| `vw_InventoryOverview` | All products (active and archived) with category, supplier, stock value (UnitPrice x CurrentStock) and stock status OK, LOW or OUT. |
| `vw_LowStockAlerts` | Active products at or below their reorder level, with supplier contact details and how many units short they are. |
| `vw_TransactionHistory` | The full stock ledger with readable product, location and admin names and a signed quantity (+ in, - out). |
| `vw_CategoryList` | Categories with the number of active products in each. |
| `vw_SupplierList` | Suppliers with the number of active products they supply. |
| `vw_LocationList` | Locations with the number of stock movements that happened there. |
| `vw_AdminList` | Admins for display. Leaves out PasswordHash on purpose. |

## 5. Stored procedures (the app writes only through these)

There are 17 stored procedures in the database. The 15 that write data each run in one transaction with `TRY/CATCH` and raise user-facing errors with codes 50001 to 50006 (50007 comes from the trigger below). The 2 read-only ones (`sp_GetAdminForLogin`, `sp_GetDashboardSummary`) only run a `SELECT` (see [DDR.md](DDR.md#stored-procedures)).

| Procedure | Purpose |
|---|---|
| `sp_AddCategory` | Add a category. |
| `sp_AddLocation` | Add a stock location. |
| `sp_AddProduct` | Add a product. If @InitialStock > 0 it also writes an 'IN' transaction "Opening stock" in the same transaction. |
| `sp_AddSupplier` | Add a supplier. |
| `sp_ArchiveProduct` | Hide a product from daily use (IsActive = 0). History is kept. |
| `sp_DeleteCategory` | Delete a category that no product uses. |
| `sp_DeleteLocation` | Delete a location that has no stock movements. |
| `sp_DeleteSupplier` | Delete a supplier that no product uses. |
| `sp_GetAdminForLogin` | Fetch one admin (with password hash) so the app can check the password. Read-only. |
| `sp_GetDashboardSummary` | Headline numbers for the dashboard. Read-only. Product figures count ACTIVE products only. |
| `sp_RecordStockMovement` | The ONLY way stock changes. Locks the product row, works out the new stock, updates the product and writes the ledger row, all in one transaction. |
| `sp_RegisterAdmin` | Create a new admin account. |
| `sp_RestoreProduct` | Bring an archived product back (IsActive = 1). |
| `sp_UpdateCategory` | Rename or re-describe a category. |
| `sp_UpdateLocation` | Rename a location or change its section. |
| `sp_UpdateProduct` | Edit product details. Never changes stock (use sp_RecordStockMovement for that). |
| `sp_UpdateSupplier` | Edit a supplier. |

## 6. Triggers

| Trigger | Purpose |
|---|---|
| `trg_StockTransactions_BlockChanges` | `INSTEAD OF UPDATE, DELETE` on StockTransactions. Blocks edits and deletes of ledger rows and raises error 50007. Corrections are new ADJUSTMENT rows. |

## 7. Security and backup scripts

| Object | Purpose |
|---|---|
| `invtracker_app` (login and user) | The app's SQL login. No table permissions. |
| `app_executor` (role) | `SELECT` on the 7 views, `EXECUTE` on the 17 procedures, `DENY` on the 6 tables. Created by `database/security.sql`. |
| `database/backup.sql` | Full backup with checksum, then `RESTORE VERIFYONLY`. |

See [DDR.md](DDR.md#security-and-backup) for details.
