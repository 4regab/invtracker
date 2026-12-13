# Stored procedures explained (SP_EXPLANATION)

This document explains all 33 stored procedures of the Inventory Tracker database (17 that write data and 16 that read data): what each one does, its parameters, what happens inside it step by step, what it returns, which errors it raises, and which screen calls it. Every example was run on the real database, and the output shown is real output from `database\sp_demo.sql`. Dates are relative to the build time, so your times will differ; ids, slip numbers and messages will match. Column details for the tables and views are in [DDR.md](DDR.md); the model is in [LMR.md](LMR.md).

## 1. What a stored procedure is, and why this project uses them

A **stored procedure** is a named, saved piece of SQL that lives inside the database. You run it with `EXEC` and give it values (parameters), the same way you call a function in a program. It can check the values, run several statements as one unit, and return rows.

Why this project uses them for everything the app does:

- **One place for the rules.** Checks such as "stock cannot go below zero" or "an SKU must be unique" are written once, inside the database, not copied into every screen.
- **Security.** The app signs in as `invtracker_app` (when `setup.ps1` created it; see section 6), which may run the procedures (`EXECUTE`) and nothing else: no table access and no `SELECT` on the views either (see section 6). Parameters are passed as values, never glued into SQL text, so SQL injection is not possible.
- **All or nothing.** A write procedure runs inside one transaction. If any step fails, every step is undone.
- **Reuse.** The Products screen, the movement sheet and the dashboard all call the same `sp_GetProducts` or `sp_RecordStockMovement`.

### How the app calls them

There is **no SQL text in the C# code**. Each screen calls a repository method. The repository method gives the procedure name to SQL Server with `CommandType.StoredProcedure`, plus the parameters:

```text
Razor screen  ->  repository method (C#)  ->  CommandType.StoredProcedure  ->  SQL Server runs the procedure
Products page ->  ProductRepository.ListAsync -> "sp_GetProducts" (@Search, @CategoryId, ...) -> SELECT from vw_InventoryOverview
```

A business error (not enough stock, duplicate SKU, ...) comes back as a SQL Server error with a number from 50001 to 50007. The repository turns it into an `AppException` and the screen shows the message in a toast.

### How to find them

- **SQL Server Management Studio:** expand `InventoryTrackerDb` > *Programmability* > *Stored Procedures*. Right-click a procedure > *Script Stored Procedure as* > *CREATE To* to read its code.
- **T-SQL:** `SELECT name FROM sys.procedures ORDER BY name;` lists all 33. `SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.sp_RecordStockMovement'));` shows one.
- **In the repository:** press Ctrl+Shift+F in the editor and search for `sp_` in `src\InventoryTracker\Data`. The script `database\InventoryTracker.sql` has every procedure with a header comment (Purpose, Params, Result, Errors, Called by).
- **Try them yourself:** `database\sp_demo.sql` runs one `EXEC` for every procedure and rolls back any change.

### Calling styles

Parameters can be given **by name** (clear, any order, defaults can be left out) or **by position** (short, must follow the declared order):

```sql
EXEC dbo.sp_GetProduct @ProductId = 1;   -- by name
EXEC dbo.sp_GetProduct 1;                -- by position
```

## 2. All procedures at a glance

| Procedure | Type | What it does | Called by (C# method) | Screen |
|---|---|---|---|---|
| [`sp_GetAdminForLogin`](#sp_getadminforlogin) | read | Fetch one admin, with the password hash and the active flag, so the app can check the password. | `AdminRepository.ValidateCredentialsAsync` | Login |
| [`sp_GetAdmins`](#sp_getadmins) | read | List all admins for the Admins screen, without the password hash. | `AdminRepository.ListAsync` | Admins |
| [`sp_GetAdminStatus`](#sp_getadminstatus) | read | Tell whether an admin still exists and is active, so the app can sign out a deactivated admin. | `AdminRepository.IsActiveAsync` | the login cookie check and the open-session check in Program.cs (about once a minute) |
| [`sp_RegisterAdmin`](#sp_registeradmin) | write | Create a new admin account (active). | `AdminRepository.RegisterAsync` | Admins -> Add admin |
| [`sp_SetAdminActive`](#sp_setadminactive) | write | Deactivate or reactivate an admin account. | `AdminRepository.SetActiveAsync` | Admins -> Deactivate / Reactivate |
| [`sp_ChangeAdminPassword`](#sp_changeadminpassword) | write | Replace an admin's password hash. | `AdminRepository.ChangePasswordAsync` | Admins -> Change password |
| [`sp_GetProducts`](#sp_getproducts) | read | Search and filter the product list. | `ProductRepository.ListAsync` | Products and on the movement product picker |
| [`sp_GetProduct`](#sp_getproduct) | read | Fetch one product, active or archived. | `ProductRepository.GetAsync` | the Record movement sheet |
| [`sp_GetProductStatusCounts`](#sp_getproductstatuscounts) | read | The numbers on the Products status tabs, for the current search, category and supplier filters. | `ProductRepository.GetStatusCountsAsync` | Products (tab counts) |
| [`sp_AddProduct`](#sp_addproduct) | write | Add a product. With opening stock it also writes an IN movement "Opening stock". | `ProductRepository.AddAsync` | Products -> Add product |
| [`sp_UpdateProduct`](#sp_updateproduct) | write | Edit product details. It never changes stock. | `ProductRepository.UpdateAsync` | Products -> Edit product |
| [`sp_ArchiveProduct`](#sp_archiveproduct) | write | Hide a product from daily use (IsActive = 0). The history is kept. | `ProductRepository.ArchiveAsync` | Products -> Archive |
| [`sp_RestoreProduct`](#sp_restoreproduct) | write | Bring an archived product back (IsActive = 1). | `ProductRepository.RestoreAsync` | Products -> Restore |
| [`sp_RecordStockMovement`](#sp_recordstockmovement) | write | The only way stock changes after a product is created: lock, check, update, write the ledger row. | `StockRepository.RecordMovementAsync` | the Record movement sheet (top bar, Dashboard Stock in/out, Low stock, Product rows) |
| [`sp_GetTransactionHistory`](#sp_gettransactionhistory) | read | Search, filter and page the stock movement ledger, newest first. | `StockRepository.GetTransactionsAsync`<br>`StockRepository.ListTransactionsAsync` | Stock movements<br>the CSV export |
| [`sp_GetTransactionTotals`](#sp_gettransactiontotals) | read | The summary line above the Stock movements table: totals for every row that matches the filters. | `StockRepository.GetTransactionTotalsAsync` | Stock movements |
| [`sp_GetLowStockAlerts`](#sp_getlowstockalerts) | read | Products that need reordering (LOW and OUT) with the supplier contact. | `StockRepository.GetLowStockAsync` | Low stock, the Dashboard Needs reorder panel and the sidebar badge |
| [`sp_GetRecentMovements`](#sp_getrecentmovements) | read | The newest stock movements for the dashboard feed. | `DashboardRepository.GetRecentMovementsAsync` | Dashboard |
| [`sp_GetDashboardSummary`](#sp_getdashboardsummary) | read | The headline numbers for the dashboard cards. | `DashboardRepository.GetSummaryAsync` | Dashboard |
| [`sp_GetStockFlow`](#sp_getstockflow) | read | Units in, units out and net count changes for each of the last days, for the Dashboard Stock flow chart. | `DashboardRepository.GetStockFlowAsync` | Dashboard (Stock flow) |
| [`sp_GetStockValueByCategory`](#sp_getstockvaluebycategory) | read | Stock value per category for the dashboard chart. | `DashboardRepository.GetValueByCategoryAsync` | Dashboard |
| [`sp_GetCategories`](#sp_getcategories) | read | List all categories with the number of active products in each. | `CatalogRepository.GetCategoriesAsync` | Categories and the category dropdowns |
| [`sp_AddCategory`](#sp_addcategory) | write | Add a category. | `CatalogRepository.AddCategoryAsync` | Categories -> Add category |
| [`sp_UpdateCategory`](#sp_updatecategory) | write | Rename or re-describe a category. | `CatalogRepository.UpdateCategoryAsync` | Categories -> Edit category |
| [`sp_DeleteCategory`](#sp_deletecategory) | write | Delete a category that no product uses. | `CatalogRepository.DeleteCategoryAsync` | Categories -> Delete |
| [`sp_GetSuppliers`](#sp_getsuppliers) | read | List all suppliers with the number of active products they supply. | `CatalogRepository.GetSuppliersAsync` | Suppliers and the supplier dropdowns |
| [`sp_AddSupplier`](#sp_addsupplier) | write | Add a supplier. | `CatalogRepository.AddSupplierAsync` | Suppliers -> Add supplier |
| [`sp_UpdateSupplier`](#sp_updatesupplier) | write | Edit a supplier. | `CatalogRepository.UpdateSupplierAsync` | Suppliers -> Edit supplier |
| [`sp_DeleteSupplier`](#sp_deletesupplier) | write | Delete a supplier that no product uses. | `CatalogRepository.DeleteSupplierAsync` | Suppliers -> Delete |
| [`sp_GetLocations`](#sp_getlocations) | read | List all locations with the number of movements at each. | `CatalogRepository.GetLocationsAsync` | Locations and the location dropdowns |
| [`sp_AddLocation`](#sp_addlocation) | write | Add a stock location. | `CatalogRepository.AddLocationAsync` | Locations -> Add location |
| [`sp_UpdateLocation`](#sp_updatelocation) | write | Rename a location or change its section. | `CatalogRepository.UpdateLocationAsync` | Locations -> Edit location |
| [`sp_DeleteLocation`](#sp_deletelocation) | write | Delete a location that has no stock movements. | `CatalogRepository.DeleteLocationAsync` | Locations -> Delete |

## 3. Error codes

| Code | Meaning |
|---|---|
| 50001 | Not found |
| 50002 | Duplicate (SKU, name or email already used) |
| 50003 | Not enough stock |
| 50004 | In use, cannot delete |
| 50005 | Invalid input |
| 50006 | Product is archived |
| 50007 | Stock history is read-only (raised by the trigger) |

## 4. Deep dive: sp_RecordStockMovement

This is the most important procedure. It is the only way stock changes after a product exists, so it has to be right even when two people use the app at the same time.

```text
BEGIN TRANSACTION
   1. clean and check @ChangeType, @Notes
   2. SELECT the product WITH (UPDLOCK, HOLDLOCK)     <- the lock
   3. product exists? not archived? location exists? admin exists and active?
   4. work out the new stock; OUT more than on hand -> error 50003      <- the stock check
   5. UPDATE Products SET CurrentStock = new          \
   6. INSERT INTO StockTransactions (...)             /  one transaction: both or neither
   7. return TransactionId, StockBefore, StockAfter, ReferenceNo
COMMIT
-- any error: CATCH -> ROLLBACK -> THROW (the same error goes to the app)
```

**The lock.** Step 2 reads the product row with `UPDLOCK, HOLDLOCK`. SQL Server keeps that row locked until the transaction ends. If a second cashier records a movement for the same product at the same moment, that call waits until the first one commits, then reads the new stock. Two people can therefore never both sell the last item.

**The stock check.** For an OUT movement the procedure compares the quantity with the stock it just read under the lock. If it is more, it raises error 50003 with a friendly message. Two CHECK constraints are a second safety net: `CK_Products_CurrentStock` (never below 0) and `CK_StockTransactions_StockMath` (the before, after and quantity must add up).

**Update and insert in one transaction.** Steps 5 and 6 either both happen or neither. The ledger row copies the before and after numbers, and its slip number `ReferenceNo` is filled by the column DEFAULT from the sequence `seq_StockTransactionRef`.

**TRY/CATCH and XACT_ABORT.** `SET XACT_ABORT ON` makes SQL Server cancel the whole transaction on a serious run-time error. The `CATCH` block runs `ROLLBACK TRANSACTION` if a transaction is still open and then `THROW;`, which sends the original error number and message to the caller. The data is back to exactly how it was before the call.

**What happens on an error: the demo.** Trying to take 999 units out of a product that has 24:

```sql
EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 2, @AdminId = 1,
    @ChangeType = 'OUT', @Quantity = 999;
```

Real output:

```text
error 50003: Not enough stock. Only 24 unit(s) of "Claw Hammer 16oz" available, but 999 requested.
```


Nothing was written: the stock is still 24 and no ledger row was added. Other errors from the same procedure:

```sql
-- IN on an archived product
EXEC dbo.sp_RecordStockMovement @ProductId = 39, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
```

Real output:

```text
error 50006: This product is archived. Restore it before recording stock movements.
```


**The trigger: the ledger cannot be edited (50007).** The rows this procedure writes are permanent. The trigger `trg_StockTransactions_BlockChanges` is an `INSTEAD OF UPDATE, DELETE` trigger on StockTransactions. It replaces the statement with an error, so the change is never applied. A mistake is fixed by recording a new ADJUSTMENT, the way an accountant posts a correcting entry.

```sql
UPDATE dbo.StockTransactions SET Notes = N'edited' WHERE Id = 1;
```

Real output:

```text
error 50007: Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead.
```


```sql
DELETE FROM dbo.StockTransactions WHERE Id = 1;
```

Real output:

```text
error 50007: Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead.
```


## 5. Each procedure in detail

## 5.1 Admins

### sp_GetAdminForLogin

**Purpose.** Fetch one admin, with the password hash and the active flag, so the app can check the password. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Email` | NVARCHAR(256) | required | The email the person typed on the Login screen. |

**What happens inside.**

1. Trim blanks from `@Email`.
2. Select the matching row from Admins (Id, FullName, Email, PasswordHash, IsActive). No row means unknown email.
3. The app then checks the password against the hash and refuses the sign-in when `IsActive = 0`.

**Result.** 0 or 1 row: Id, FullName, Email, PasswordHash, IsActive

**Errors.** none.

**Touches.** Table: Admins (read directly, because no view exposes PasswordHash on purpose).

**Called by.** `AdminRepository.ValidateCredentialsAsync` on Login

**Example.**

```sql
EXEC dbo.sp_GetAdminForLogin @Email = N'admin@invtracker.local';
```

Real output (from `database\sp_demo.sql`):

```text
Id FullName Email PasswordHash IsActive
-- -------- ----- ------------ --------
1 Juan Dela Cruz admin@invtracker.local AQAAAAIAAYag... 1
```

### sp_GetAdmins

**Purpose.** List all admins for the Admins screen, without the password hash. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select the columns from `vw_AdminList`.
2. Sort by FullName, then AdminId.

**Result.** AdminId, FullName, Email, IsActive, CreatedAt (by name)

**Errors.** none.

**Touches.** View: vw_AdminList.

**Called by.** `AdminRepository.ListAsync` on Admins

**Example.**

```sql
EXEC dbo.sp_GetAdmins;
```

Real output (from `database\sp_demo.sql`):

```text
AdminId FullName Email IsActive CreatedAt
------- -------- ----- -------- ---------
1 Juan Dela Cruz admin@invtracker.local 1 2026-08-15 22:47:58
2 Maria Santos maria.santos@invtracker.local 1 2026-08-15 22:47:58
```

### sp_GetAdminStatus

**Purpose.** Tell whether an admin still exists and is active, so the app can sign out a deactivated admin. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@AdminId` | INT | required | The admin to check. |

**What happens inside.**

1. Select `AdminId` and `IsActive` from `vw_AdminList` for the given id.
2. An unknown id returns no row (no error). The password hash is never returned.
3. The app asks this about once a minute for the login cookie and for every open Blazor session. If there is no row or `IsActive = 0`, the admin is signed out.

**Result.** 0 or 1 row: AdminId, IsActive (no row = the admin does not exist)

**Errors.** none.

**Touches.** View: vw_AdminList.

**Called by.** `AdminRepository.IsActiveAsync` on the login cookie check and the open-session check in Program.cs (about once a minute)

**Example.**

```sql
-- positional
EXEC dbo.sp_GetAdminStatus 1;

-- an id that does not exist
EXEC dbo.sp_GetAdminStatus @AdminId = 999999;
```

Real output (from `database\sp_demo.sql`):

```text
-- admin 1 (the second table is the unknown id: no row):
AdminId IsActive
------- --------
1 1

AdminId IsActive
------- --------

-- the throw-away demo admin after deactivating it:
AdminId IsActive
------- --------
3 0
```

### sp_RegisterAdmin

**Purpose.** Create a new admin account (active). (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@FullName` | NVARCHAR(101) | required | Display name of the new admin (max 100 characters). |
| `@Email` | NVARCHAR(256) | required | Login email. Must look like an email address and be unique (max 255). |
| `@PasswordHash` | NVARCHAR(256) | required | The password already hashed by the app (ASP.NET Core Identity v3). The procedure never sees the plain password. |

**What happens inside.**

1. Start a transaction and trim blanks from the name, email and hash.
2. Check the name, email and hash are present and not too long, and that the email looks like an email address (50005).
3. Look for the email in Admins with `UPDLOCK, HOLDLOCK`, so two people cannot register the same email at the same moment (50002 if found).
4. Insert the row. `IsActive` takes its default, 1.
5. Return the new id as `AdminId` and commit.

**Result.** one row: AdminId

**Errors.** 

- 50005: Full name is required. / Full name is too long (max 100 characters). / Email is required. / Enter a valid email address. / Password is required.
- 50002: An admin with this email already exists.

**Touches.** Table: Admins (write).

**Called by.** `AdminRepository.RegisterAsync` on Admins -> Add admin

**Example.**

```sql
EXEC dbo.sp_RegisterAdmin
    @FullName = N'Demo Admin',
    @Email = N'demo.admin@invtracker.local',
    @PasswordHash = N'demo-hash-not-a-real-password';
```

Real output (from `database\sp_demo.sql`):

```text
NewAdminId
----------
3

(the demo script keeps the returned id in a variable and prints it as NewAdminId; the procedure's own column is AdminId)
```

### sp_SetAdminActive

**Purpose.** Deactivate or reactivate an admin account. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@AdminId` | INT | required | The account to deactivate or reactivate. |
| `@IsActive` | BIT | required | 0 = deactivate, 1 = reactivate. |
| `@ActingAdminId` | INT | required | The signed-in admin who clicked the button (used for the "not yourself" rule). |

**What happens inside.**

1. Start a transaction. Refuse a NULL parameter (50005).
2. Check the admin and the acting admin exist (50001). The admin row is read with `UPDLOCK, HOLDLOCK`.
3. When deactivating: refuse if the admin is the acting admin ("You cannot deactivate your own account.") and refuse if no other active admin would be left ("You cannot deactivate the last active admin."). The other active admins are locked while this is checked, so two people cannot disable each other at the same moment.
4. Update `IsActive`. Setting the value it already has is allowed and changes nothing.
5. Commit. A deactivated admin cannot sign in or record stock. An open session of that admin is ended by the app within about a minute (it asks `sp_GetAdminStatus`).

**Result.** none

**Errors.** 

- 50005: Admin, new status and acting admin are required. / You cannot deactivate your own account. / You cannot deactivate the last active admin.
- 50001: Admin not found. / Acting admin not found.

**Touches.** Table: Admins (read, then update).

**Called by.** `AdminRepository.SetActiveAsync` on Admins -> Deactivate / Reactivate

**Example.**

```sql
EXEC dbo.sp_SetAdminActive @AdminId = 3, @IsActive = 0, @ActingAdminId = 1;
```

Real output (from `database\sp_demo.sql`):

```text
after deactivating Demo Admin and changing the password:
AdminId FullName Email IsActive CreatedAt
------- -------- ----- -------- ---------
3 Demo Admin demo.admin@invtracker.local 0 2026-12-13 22:48:19
1 Juan Dela Cruz admin@invtracker.local 1 2026-08-15 22:47:58
2 Maria Santos maria.santos@invtracker.local 1 2026-08-15 22:47:58

   sp_GetAdminStatus for Demo Admin (IsActive = 0 means the app signs this admin out):
AdminId IsActive
------- --------
3 0

-- trying to deactivate yourself:
EXEC dbo.sp_SetAdminActive @AdminId = 1, @IsActive = 0, @ActingAdminId = 1;
error 50005: You cannot deactivate your own account.
```

### sp_ChangeAdminPassword

**Purpose.** Replace an admin's password hash. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@AdminId` | INT | required | The account whose password changes. |
| `@NewPasswordHash` | NVARCHAR(256) | required | The new password, already hashed by the app. |

**What happens inside.**

1. Start a transaction and trim blanks from the new hash.
2. Check the admin exists, locking the row (50001).
3. Check the hash is present and not too long (50005).
4. Update `PasswordHash` and commit.

**Result.** none

**Errors.** 

- 50001: Admin not found.
- 50005: Password is required. / Password hash is too long (max 255 characters).

**Touches.** Table: Admins (read, then update).

**Called by.** `AdminRepository.ChangePasswordAsync` on Admins -> Change password

**Example.**

```sql
EXEC dbo.sp_ChangeAdminPassword @AdminId = 3, @NewPasswordHash = N'another-demo-hash';
```

Real output (from `database\sp_demo.sql`):

```text
(No result set. The demo ran it on a throw-away admin; the sp_GetAdmins check in the sp_SetAdminActive example above ran straight after it.)
```

## 5.2 Products

### sp_GetProducts

**Purpose.** Search and filter the product list. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Search` | NVARCHAR(151) | `NULL` | Text to look for in the SKU or the product name. `%`, `_`, `[` and `\` are matched as plain characters. NULL = no text filter. |
| `@CategoryId` | INT | `NULL` | Only this category. NULL = all. |
| `@SupplierId` | INT | `NULL` | Only this supplier. NULL = all. |
| `@Status` | VARCHAR(4) | `NULL` | `OK`, `LOW` or `OUT`. NULL = all. |
| `@IsActive` | BIT | `1` | 1 = active products only (the default), 0 = archived only, NULL = both. |

**What happens inside.**

1. Trim `@Search` and `@Status`. Turn empty text into NULL.
2. Refuse search text longer than 150 characters and a status other than OK, LOW or OUT (50005).
3. Build a safe `LIKE` pattern: the characters `\ % _ [` are escaped so they match themselves.
4. Select from `vw_InventoryOverview`. Each filter applies only when its parameter is not NULL.
5. Sort by ProductName, then ProductId. `OPTION (RECOMPILE)` lets SQL Server plan for the filters actually used.

**Result.** vw_InventoryOverview columns, ordered by ProductName, ProductId

**Errors.** 

- 50005: Search text is too long (max 150 characters). / Status must be OK, LOW or OUT.

**Touches.** View: vw_InventoryOverview.

**Called by.** `ProductRepository.ListAsync` on Products and on the movement product picker

**Example.**

```sql
EXEC dbo.sp_GetProducts @Search = N'hammer';
```

Real output (from `database\sp_demo.sql`):

```text
ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
1 HT-HAM-016 Claw Hammer 16oz Steel head, fiberglass handle with rubber grip 1 Hand Tools 1 Manila Hardware Trading Corp. 285.00 24 10 6840.00 OK 1 2026-08-25 08:37:00

-- the LOW products only:
EXEC dbo.sp_GetProducts @Status = 'LOW', @IsActive = 1;
ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
9 PT-GRD-004 Angle Grinder 4in 710W motor, side handle and wheel guard 2 Power Tools 2 Pioneer Tools & Machinery Inc. 2150.00 3 4 6450.00 LOW 1 2026-09-02 08:33:00
19 EL-BRK-20A Circuit Breaker 20A 1-Pole Plug-in type, 10kA 4 Electrical 4 Brightwire Electrical Supply 285.00 4 10 1140.00 LOW 1 2026-09-12 09:43:00
```

### sp_GetProduct

**Purpose.** Fetch one product, active or archived. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@ProductId` | INT | required | The product to fetch (active or archived). |

**What happens inside.**

1. Select the product with the given id from `vw_InventoryOverview`.
2. Returns 0 rows when the id does not exist (no error).

**Result.** 0 or 1 row with the vw_InventoryOverview columns

**Errors.** none.

**Touches.** View: vw_InventoryOverview.

**Called by.** `ProductRepository.GetAsync` on the Record movement sheet

**Example.**

```sql
-- positional: the value is matched to the first parameter
EXEC dbo.sp_GetProduct 1;
```

Real output (from `database\sp_demo.sql`):

```text
ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
1 HT-HAM-016 Claw Hammer 16oz Steel head, fiberglass handle with rubber grip 1 Hand Tools 1 Manila Hardware Trading Corp. 285.00 24 10 6840.00 OK 1 2026-08-25 08:37:00
```

### sp_GetProductStatusCounts

**Purpose.** The numbers on the Products status tabs, for the current search, category and supplier filters. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Search` | NVARCHAR(151) | `NULL` | Text to look for in the SKU or the product name (`%`, `_`, `[`, `\` are matched as plain characters). NULL = no text filter. |
| `@CategoryId` | INT | `NULL` | Only this category. NULL = all. |
| `@SupplierId` | INT | `NULL` | Only this supplier. NULL = all. |

**What happens inside.**

1. Trim `@Search` and refuse text longer than 150 characters (50005).
2. Build the safe `LIKE` pattern.
3. Select one row from `vw_InventoryOverview` with the filters. `AllActive` counts active products; `InStock`, `Low` and `OutOfStock` split the active ones by stock status, so AllActive = InStock + Low + OutOfStock.
4. `Archived` counts the archived products that match the same filters. Every number is 0 when nothing matches.

**Result.** one row: AllActive, InStock, Low, OutOfStock, Archived (0 when nothing matches)

**Errors.** 

- 50005: Search text is too long (max 150 characters).

**Touches.** View: vw_InventoryOverview.

**Called by.** `ProductRepository.GetStatusCountsAsync` on Products (tab counts)

**Example.**

```sql
EXEC dbo.sp_GetProductStatusCounts;

-- the same counts for a search
EXEC dbo.sp_GetProductStatusCounts @Search = N'ham';
```

Real output (from `database\sp_demo.sql`):

```text
-- no filter:
AllActive InStock Low OutOfStock Archived
--------- ------- --- ---------- --------
38 30 6 2 2

-- search "ham":
AllActive InStock Low OutOfStock Archived
--------- ------- --- ---------- --------
1 1 0 0 0
```

### sp_AddProduct

**Purpose.** Add a product. With opening stock it also writes an IN movement "Opening stock". (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@SKU` | NVARCHAR(51) | required | Shape `HT-HAM-016` (two letters, dash, three letters or digits, dash, three letters or digits). Unique. |
| `@Name` | NVARCHAR(151) | required | Product name (max 150). |
| `@Description` | NVARCHAR(1001) | `NULL` | Optional text (max 1000). |
| `@UnitPrice` | DECIMAL(12,2) | required | 0.01 to 9,999,999.99 pesos. |
| `@ReorderLevel` | INT | required | 0 to 100,000. At or below this the product is LOW. |
| `@CategoryId` | INT | required | Required. Must exist. |
| `@SupplierId` | INT | `NULL` | Optional. Must exist if given. |
| `@InitialStock` | INT | `0` | Opening stock, 0 to 1,000,000. If above 0 an IN movement "Opening stock" is written too. |
| `@LocationId` | INT | `NULL` | Required when @InitialStock > 0. Where the opening stock is. |
| `@AdminId` | INT | `NULL` | Required when @InitialStock > 0. Who entered it (must be an active admin). |

**What happens inside.**

1. Start a transaction. Trim the SKU, name and description.
2. Check each value: SKU shape, name, description length, price 0.01 to 9,999,999.99, reorder level 0 to 100,000, opening stock 0 to 1,000,000 (50005).
3. Check the category exists, and the supplier if given (50001).
4. If opening stock is above 0, a location and an admin are required (50005). They must exist (50001) and the admin must be active.
5. Look for the SKU with `UPDLOCK, HOLDLOCK` (50002 if it already exists).
6. Insert the product with `CurrentStock = @InitialStock`.
7. If opening stock is above 0, insert an `IN` row in StockTransactions with note "Opening stock" (StockBefore 0). The slip number is filled by the table DEFAULT.
8. Return the new id as `ProductId` and commit. If any step fails, nothing is saved.

**Result.** one row: ProductId

**Errors.** 

- 50005: SKU must look like HT-HAM-016 ... / Product name is required. / Unit price is required and must be between 0.01 and 9,999,999.99. / Location and admin are required when opening stock is entered. / This admin account is deactivated and cannot record stock.
- 50001: Category not found. / Supplier not found. / Location not found. / Admin not found.
- 50002: A product with SKU "..." already exists.

**Touches.** Tables: Categories, Suppliers, Locations, Admins (read); Products and StockTransactions (write).

**Called by.** `ProductRepository.AddAsync` on Products -> Add product

**Example.**

```sql
EXEC dbo.sp_AddProduct
    @SKU = N'HT-DMO-001', @Name = N'Demo Mallet', @Description = N'Rubber mallet 16oz',
    @UnitPrice = 199.00, @ReorderLevel = 5, @CategoryId = 1, @SupplierId = 1,
    @InitialStock = 12, @LocationId = 1, @AdminId = 1;
```

Real output (from `database\sp_demo.sql`):

```text
NewProductId
------------
41

ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
41 HT-DMO-001 Demo Mallet Rubber mallet 16oz 1 Hand Tools 1 Manila Hardware Trading Corp. 199.00 12 5 2388.00 OK 1 2026-12-13 22:48:19

-- duplicate SKU:
EXEC dbo.sp_AddProduct @SKU = N'HT-HAM-016', @Name = N'Another hammer', @UnitPrice = 100, @ReorderLevel = 5, @CategoryId = 1;
error 50002: A product with SKU "HT-HAM-016" already exists.

-- badly shaped SKU:
EXEC dbo.sp_AddProduct @SKU = N'TEST-1', @Name = N'Bad sku', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
error 50005: SKU must look like HT-HAM-016 (two letters, a dash, three letters or digits, a dash, three letters or digits).
```

### sp_UpdateProduct

**Purpose.** Edit product details. It never changes stock. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@ProductId` | INT | required | The product to edit. |
| `@SKU` | NVARCHAR(51) | required | New or unchanged SKU (same shape rule). |
| `@Name` | NVARCHAR(151) | required | Product name. |
| `@Description` | NVARCHAR(1001) | `NULL` | Optional text. |
| `@UnitPrice` | DECIMAL(12,2) | required | 0.01 to 9,999,999.99. |
| `@ReorderLevel` | INT | required | 0 to 100,000. |
| `@CategoryId` | INT | required | Must exist. |
| `@SupplierId` | INT | `NULL` | Optional. Must exist if given. |

**What happens inside.**

1. Start a transaction and trim the text values.
2. Check the product exists, locking the row (50001).
3. Validate the SKU, name, description, price and reorder level the same way as sp_AddProduct (50005).
4. Check the category and the supplier exist (50001).
5. Check no other product already uses the SKU (50002).
6. Update the row and commit. Archived products can be edited too.

**Result.** none

**Errors.** 

- 50001: Product not found. / Category not found. / Supplier not found.
- 50005: same input rules as sp_AddProduct
- 50002: Another product already uses SKU "...".

**Touches.** Tables: Products (read, then update); Categories and Suppliers (read).

**Called by.** `ProductRepository.UpdateAsync` on Products -> Edit product

**Example.**

```sql
EXEC dbo.sp_UpdateProduct @ProductId = 41, @SKU = N'HT-DMO-001', @Name = N'Demo Mallet 20oz',
    @Description = N'Rubber mallet 20oz', @UnitPrice = 229.00, @ReorderLevel = 6, @CategoryId = 1, @SupplierId = 1;
```

Real output (from `database\sp_demo.sql`):

```text
(No result set. The demo read the product back with sp_GetProduct:)

ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
41 HT-DMO-001 Demo Mallet 20oz Rubber mallet 20oz 1 Hand Tools 1 Manila Hardware Trading Corp. 229.00 12 6 2748.00 OK 1 2026-12-13 22:48:19
```

### sp_ArchiveProduct

**Purpose.** Hide a product from daily use (IsActive = 0). The history is kept. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@ProductId` | INT | required | The product to hide (set IsActive = 0). |

**What happens inside.**

1. Start a transaction.
2. Read the product's `IsActive` with `UPDLOCK, HOLDLOCK`.
3. No row: 50001. Already archived: 50005 (nothing to do).
4. Set `IsActive = 0` and commit.

**Result.** none

**Errors.** 

- 50001: Product not found.
- 50005: This product is already archived.

**Touches.** Table: Products (read, then update).

**Called by.** `ProductRepository.ArchiveAsync` on Products -> Archive

**Example.**

```sql
EXEC dbo.sp_ArchiveProduct @ProductId = 41;
```

Real output (from `database\sp_demo.sql`):

```text
(Then sp_GetProducts shows IsActive = 0:)

ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
41 HT-DMO-001 Demo Mallet 20oz Rubber mallet 20oz 1 Hand Tools 1 Manila Hardware Trading Corp. 229.00 12 6 2748.00 OK 0 2026-12-13 22:48:19

-- an id that does not exist:
EXEC dbo.sp_ArchiveProduct @ProductId = 999999;
error 50001: Product not found.
```

### sp_RestoreProduct

**Purpose.** Bring an archived product back (IsActive = 1). (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@ProductId` | INT | required | The archived product to bring back (set IsActive = 1). |

**What happens inside.**

1. Start a transaction.
2. Read the product's `IsActive` with `UPDLOCK, HOLDLOCK`.
3. No row: 50001. Already active: 50005.
4. Set `IsActive = 1` and commit.

**Result.** none

**Errors.** 

- 50001: Product not found.
- 50005: This product is already active.

**Touches.** Table: Products (read, then update).

**Called by.** `ProductRepository.RestoreAsync` on Products -> Restore

**Example.**

```sql
EXEC dbo.sp_RestoreProduct @ProductId = 41;
```

Real output (from `database\sp_demo.sql`):

```text
ProductId SKU ProductName Description CategoryId CategoryName SupplierId SupplierName UnitPrice CurrentStock ReorderLevel StockValue StockStatus IsActive CreatedAt
--------- --- ----------- ----------- ---------- ------------ ---------- ------------ --------- ------------ ------------ ---------- ----------- -------- ---------
41 HT-DMO-001 Demo Mallet 20oz Rubber mallet 20oz 1 Hand Tools 1 Manila Hardware Trading Corp. 229.00 12 6 2748.00 OK 1 2026-12-13 22:48:19
```

## 5.3 Stock movements

### sp_RecordStockMovement

**Purpose.** The only way stock changes after a product is created: lock, check, update, write the ledger row. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@ProductId` | INT | required | The product whose stock changes. |
| `@LocationId` | INT | required | Where it happened. |
| `@AdminId` | INT | required | Who recorded it. Must be an active admin. |
| `@ChangeType` | VARCHAR(11) | required | `IN`, `OUT` or `ADJUSTMENT` (any letter case). |
| `@Quantity` | INT | `NULL` | For IN and OUT: the number of units, 1 to 1,000,000. Ignored for ADJUSTMENT. |
| `@CountedStock` | INT | `NULL` | For ADJUSTMENT: the new counted total (not the difference), 0 to 1,000,000 and different from the current stock. Ignored for IN and OUT. |
| `@Notes` | NVARCHAR(501) | `NULL` | Optional text, max 500 characters. |

**What happens inside.**

1. Start a transaction and clean `@ChangeType` (trim, upper case) and `@Notes`.
2. Check the change type is IN, OUT or ADJUSTMENT and the notes are at most 500 characters (50005).
3. Read the product's stock, active flag and name with `UPDLOCK, HOLDLOCK`. This locks the row until the transaction ends, so a second person recording a movement for the same product waits.
4. Check the product exists (50001) and is not archived (50006); the location exists (50001); the admin exists (50001) and is active (50005).
5. ADJUSTMENT: `@CountedStock` is the new total. It must be 0 to 1,000,000 and different from the current stock (50005). The size of the change is |new - old|.
6. IN or OUT: `@Quantity` must be 1 to 1,000,000 (50005). OUT more than the stock on hand raises 50003 "Not enough stock". IN that would take stock above 1,000,000 raises 50005 (checked in BIGINT so it can never overflow).
7. Update `Products.CurrentStock`.
8. Insert the ledger row (StockBefore, StockAfter, QuantityChanged). The slip number `ReferenceNo` is filled by the DEFAULT, which takes the next number from `seq_StockTransactionRef`.
9. Read the new slip number back, return `TransactionId, StockBefore, StockAfter, ReferenceNo` and commit.
10. On any error the CATCH block rolls back everything (the stock change and the ledger row) and re-throws the same error to the caller.

**Result.** one row: TransactionId, StockBefore, StockAfter, ReferenceNo

**Errors.** 

- 50005: bad type, bad quantity or counted stock, stock above 1,000,000, notes too long, deactivated admin
- 50001: Product / Location / Admin not found.
- 50006: This product is archived. Restore it before recording stock movements.
- 50003: Not enough stock. Only N unit(s) of "..." available, but M requested.

**Touches.** Tables: Products (read with lock, then update), Locations and Admins (read), StockTransactions (insert), sequence seq_StockTransactionRef (through the DEFAULT).

**Called by.** `StockRepository.RecordMovementAsync` on the Record movement sheet (top bar, Dashboard Stock in/out, Low stock, Product rows)

**Example.**

```sql
-- named parameters: IN 10 units of product 1 at Main Warehouse
EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 1, @AdminId = 1,
    @ChangeType = 'IN', @Quantity = 10, @Notes = N'Supplier delivery PO-9999 (Manila Hardware)';

-- positional (ProductId, LocationId, AdminId, ChangeType, Quantity, CountedStock, Notes): OUT 3
EXEC dbo.sp_RecordStockMovement 1, 2, 1, 'OUT', 3, NULL, N'Walk-in sale';

-- ADJUSTMENT: the shelf count is 30 (the new total, not the difference)
EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 3, @AdminId = 2,
    @ChangeType = 'ADJUSTMENT', @CountedStock = 30, @Notes = N'Cycle count fix';
```

Real output (from `database\sp_demo.sql`):

```text
IN 10:
TransactionId StockBefore StockAfter ReferenceNo
------------- ----------- ---------- -----------
152 24 34 TX-001152

OUT 3 (positional):
TransactionId StockBefore StockAfter ReferenceNo
------------- ----------- ---------- -----------
153 34 31 TX-001153

ADJUSTMENT to 30:
TransactionId StockBefore StockAfter ReferenceNo
------------- ----------- ---------- -----------
154 31 30 TX-001154
```

### sp_GetTransactionHistory

**Purpose.** Search, filter and page the stock movement ledger, newest first. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Search` | NVARCHAR(151) | `NULL` | Text to look for in the SKU, product name, notes or slip number (`%`, `_`, `[`, `\` are matched as plain characters). |
| `@ChangeType` | VARCHAR(11) | `NULL` | `IN`, `OUT` or `ADJUSTMENT`. NULL = all. |
| `@ProductId` | INT | `NULL` | Only this product. NULL = all. |
| `@LocationId` | INT | `NULL` | Only this location. NULL = all. |
| `@FromDate` | DATE | `NULL` | First day to include. NULL = no start. |
| `@ToDate` | DATE | `NULL` | Last day to include (the whole day counts). NULL = no end. |
| `@PageNumber` | INT | `1` | Page to return, 1 or more. |
| `@PageSize` | INT | `20` | Rows per page, 1 to 1000. `0` = all rows (used by the CSV export). |

**What happens inside.**

1. Trim and check the parameters: search text at most 150 characters, a valid change type, `@FromDate` not after `@ToDate`, page number 1 or more, page size 0 to 1000 (50005).
2. Build the safe `LIKE` pattern for the search text.
3. Work out the paging window. `@PageSize = 0` means every row.
4. Select from `vw_TransactionHistory` with the filters, and add `TotalCount` (all matching rows before paging) with `COUNT(*) OVER ()`.
5. Sort by CreatedAt DESC, TransactionId DESC and apply `OFFSET ... FETCH` for the page.

**Result.** vw_TransactionHistory columns + TotalCount (all rows that match, before paging), ordered CreatedAt DESC, TransactionId DESC

**Errors.** 

- 50005: Search text is too long. / Change type must be IN, OUT or ADJUSTMENT. / The from date cannot be after the to date. / Page number must be 1 or more. / Page size must be from 0 (all rows) to 1000.

**Touches.** View: vw_TransactionHistory.

**Called by.** `StockRepository.GetTransactionsAsync` on Stock movements; `StockRepository.ListTransactionsAsync` on the CSV export

**Example.**

```sql
-- search "delivery", IN movements, page 1 of 5 rows
EXEC dbo.sp_GetTransactionHistory @Search = N'delivery', @ChangeType = 'IN', @PageNumber = 1, @PageSize = 5;

-- every ADJUSTMENT row (what the CSV export uses)
EXEC dbo.sp_GetTransactionHistory @ChangeType = 'ADJUSTMENT', @PageSize = 0;
```

Real output (from `database\sp_demo.sql`):

```text
TransactionId ReferenceNo CreatedAt ProductId SKU ProductName LocationId LocationName AdminId AdminName ChangeType QuantityChanged SignedQuantity StockBefore StockAfter Notes TotalCount
------------- ----------- --------- --------- --- ----------- ---------- ------------ ------- --------- ---------- --------------- -------------- ----------- ---------- ----- ----------
148 TX-001148 2026-12-13 20:27:58 21 EL-LED-09W LED Bulb 9W Daylight 1 Main Warehouse 2 Maria Santos IN 48 48 112 160 Supplier delivery PO-1056 (Brightwire) 56
147 TX-001147 2026-12-13 19:37:58 31 PA-BRS-02I Paint Brush 2in 1 Main Warehouse 1 Juan Dela Cruz IN 19 19 25 44 Supplier delivery PO-1055 (Greenfield) 56
146 TX-001146 2026-12-12 15:14:00 8 PT-DRL-600 Electric Drill 600W 1 Main Warehouse 2 Maria Santos IN 3 3 6 9 Supplier delivery PO-1054 (Pioneer Tools) 56

TransactionId ReferenceNo CreatedAt ProductId SKU ProductName LocationId LocationName AdminId AdminName ChangeType QuantityChanged SignedQuantity StockBefore StockAfter Notes TotalCount
------------- ----------- --------- --------- --- ----------- ---------- ------------ ------- --------- ---------- --------------- -------------- ----------- ---------- ----- ----------
133 TX-001133 2026-12-08 13:17:00 24 PL-PVC-100 PVC Pipe 1in x 3m 2 Front Store 2 Maria Santos ADJUSTMENT 2 -2 51 49 Shrinkage 7
96 TX-001096 2026-11-08 15:23:00 34 GD-HSE-15M Garden Hose 15m 2 Front Store 2 Maria Santos ADJUSTMENT 3 -3 7 4 Cycle count fix 7
86 TX-001086 2026-11-03 12:27:00 30 PA-ENM-01L Gloss Enamel Paint 1L 5 Paint Storage 1 Juan Dela Cruz ADJUSTMENT 2 -2 21 19 Shrinkage 7
```

### sp_GetTransactionTotals

**Purpose.** The summary line above the Stock movements table: totals for every row that matches the filters. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Search` | NVARCHAR(151) | `NULL` | Text to look for in the SKU, product name, notes or slip number (`%`, `_`, `[`, `\` are matched as plain characters). |
| `@ChangeType` | VARCHAR(11) | `NULL` | `IN`, `OUT` or `ADJUSTMENT`. NULL = all. |
| `@ProductId` | INT | `NULL` | Only this product. NULL = all. |
| `@LocationId` | INT | `NULL` | Only this location. NULL = all. |
| `@FromDate` | DATE | `NULL` | First day to include. NULL = no start. |
| `@ToDate` | DATE | `NULL` | Last day to include (the whole day counts). NULL = no end. |

**What happens inside.**

1. Trim and check the parameters the same way as sp_GetTransactionHistory: search text at most 150 characters, a valid change type, `@FromDate` not after `@ToDate` (50005).
2. Build the safe `LIKE` pattern for the search text.
3. Select one row from `vw_TransactionHistory` with the filters and no paging, so the totals cover all pages, not only the visible one.
4. Add up units and rows for IN and OUT, and the signed net for ADJUSTMENT. Every number is 0 (never NULL) when nothing matches.

**Result.** one row: InUnits, InCount, OutUnits, OutCount, AdjustNet (signed, can be negative), AdjustCount, Movements (all matching rows). Every number is 0 when nothing matches.

**Errors.** 

- 50005: Search text is too long. / Change type must be IN, OUT or ADJUSTMENT. / The from date cannot be after the to date.

**Touches.** View: vw_TransactionHistory.

**Called by.** `StockRepository.GetTransactionTotalsAsync` on Stock movements

**Example.**

```sql
-- the same filters as the history screen: search "delivery", IN movements
EXEC dbo.sp_GetTransactionTotals @Search = N'delivery', @ChangeType = 'IN';

-- no filter at all (the whole ledger)
EXEC dbo.sp_GetTransactionTotals;

-- from date after to date
EXEC dbo.sp_GetTransactionTotals @FromDate = '2026-02-01', @ToDate = '2026-01-01';
```

Real output (from `database\sp_demo.sql`):

```text
-- search "delivery", IN movements:
InUnits InCount OutUnits OutCount AdjustNet AdjustCount Movements
------- ------- -------- -------- --------- ----------- ---------
1825 56 0 0 0 0 56

-- no filter:
InUnits InCount OutUnits OutCount AdjustNet AdjustCount Movements
------- ------- -------- -------- --------- ----------- ---------
1851 65 505 78 -4 7 150

-- from date after to date:
error 50005: The from date cannot be after the to date.
```

### sp_GetLowStockAlerts

**Purpose.** Products that need reordering (LOW and OUT) with the supplier contact. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select the columns from `vw_LowStockAlerts` (active products at or below the reorder level). The view also gives `UnitPrice` and `RestockCost` (= ShortBy x UnitPrice), so the Low stock screen needs no second call.
2. Sort OUT first, then the biggest shortfall (`ShortBy`) first, then name.

**Result.** vw_LowStockAlerts columns (including UnitPrice and RestockCost = ShortBy x UnitPrice), ordered OUT first, ShortBy DESC, ProductName

**Errors.** none.

**Touches.** View: vw_LowStockAlerts.

**Called by.** `StockRepository.GetLowStockAsync` on Low stock, the Dashboard Needs reorder panel and the sidebar badge

**Example.**

```sql
EXEC dbo.sp_GetLowStockAlerts;
```

Real output (from `database\sp_demo.sql`):

```text
ProductId SKU ProductName CategoryName SupplierId SupplierName SupplierContact SupplierEmail SupplierPhone CurrentStock ReorderLevel ShortBy StockStatus UnitPrice RestockCost
--------- --- ----------- ------------ ---------- ------------ --------------- ------------- ------------- ------------ ------------ ------- ----------- --------- -----------
23 EL-TAP-BLK Electrical Tape Black Electrical 4 Brightwire Electrical Supply Carla Mendoza orders@brightwire.ph +63 928 417 6052 0 30 30 OUT 35.00 1050.00
6 HT-HSW-012 Hacksaw 12in Frame Hand Tools 1 Manila Hardware Trading Corp. Ramon Dela Cruz ramon@manilahardware.ph +63 2 8721 4410 0 6 6 OUT 260.00 1560.00
15 FS-SCR-W08 Wood Screws #8 x 1in (100pcs) Fasteners 3 Lucky Fasteners Supply Benny Tan benny@luckyfasteners.ph +63 2 8363 2275 18 25 7 LOW 70.00 490.00
19 EL-BRK-20A Circuit Breaker 20A 1-Pole Electrical 4 Brightwire Electrical Supply Carla Mendoza orders@brightwire.ph +63 928 417 6052 4 10 6 LOW 285.00 1710.00
28 PL-CMT-250 PVC Solvent Cement 250ml Plumbing 5 AquaFlow Plumbing Depot Eduardo Villanueva edu@aquaflow.ph +63 2 8535 6091 7 12 5 LOW 120.00 600.00
2 HT-SCR-PH2 Phillips Screwdriver #2 Hand Tools 1 Manila Hardware Trading Corp. Ramon Dela Cruz ramon@manilahardware.ph +63 2 8721 4410 8 12 4 LOW 95.00 380.00
36 GD-SPR-02L Hand Sprayer 2L Garden & Outdoor 6 Greenfield Paint & Garden Wholesale Teresa Aquino teresa@greenfieldwholesale.ph +63 939 276 1840 4 6 2 LOW 210.00 420.00
9 PT-GRD-004 Angle Grinder 4in Power Tools 2 Pioneer Tools & Machinery Inc. Liza Fernandez sales@pioneertools.ph +63 917 842 3306 3 4 1 LOW 2150.00 2150.00
```

### sp_GetRecentMovements

**Purpose.** The newest stock movements for the dashboard feed. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Count` | INT | `8` | How many of the newest movements, 1 to 100. |

**What happens inside.**

1. Refuse a count outside 1 to 100 (50005).
2. Select the top `@Count` rows from `vw_TransactionHistory`, newest first.

**Result.** vw_TransactionHistory columns, ordered CreatedAt DESC, TransactionId DESC

**Errors.** 

- 50005: Count must be from 1 to 100.

**Touches.** View: vw_TransactionHistory.

**Called by.** `DashboardRepository.GetRecentMovementsAsync` on Dashboard

**Example.**

```sql
EXEC dbo.sp_GetRecentMovements @Count = 3;
```

Real output (from `database\sp_demo.sql`):

```text
TransactionId ReferenceNo CreatedAt ProductId SKU ProductName LocationId LocationName AdminId AdminName ChangeType QuantityChanged SignedQuantity StockBefore StockAfter Notes
------------- ----------- --------- --------- --- ----------- ---------- ------------ ------- --------- ---------- --------------- -------------- ----------- ---------- -----
150 TX-001150 2026-12-13 22:22:58 6 HT-HSW-012 Hacksaw 12in Frame 3 Shelf A 2 Maria Santos OUT 4 -4 4 0 Contractor bulk order
149 TX-001149 2026-12-13 21:27:58 9 PT-GRD-004 Angle Grinder 4in 3 Shelf A 2 Maria Santos OUT 3 -3 6 3 Contractor bulk order
148 TX-001148 2026-12-13 20:27:58 21 EL-LED-09W LED Bulb 9W Daylight 1 Main Warehouse 2 Maria Santos IN 48 48 112 160 Supplier delivery PO-1056 (Brightwire)
```

## 5.4 Dashboard

### sp_GetDashboardSummary

**Purpose.** The headline numbers for the dashboard cards. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select from `vw_InventoryOverview` where `IsActive = 1`.
2. Count the products, add up the units and the stock value.
3. `LowStockCount` counts LOW plus OUT (products that need reordering); `OutOfStockCount` counts OUT only.
4. `MovementsLast7Days` counts the rows of `vw_TransactionHistory` from the last 7 days.

**Result.** one row: TotalActiveProducts, TotalStockUnits, TotalInventoryValue, LowStockCount (LOW + OUT), OutOfStockCount, MovementsLast7Days

**Errors.** none.

**Touches.** Views: vw_InventoryOverview and vw_TransactionHistory. No table is read directly.

**Called by.** `DashboardRepository.GetSummaryAsync` on Dashboard

**Example.**

```sql
EXEC dbo.sp_GetDashboardSummary;
```

Real output (from `database\sp_demo.sql`):

```text
TotalActiveProducts TotalStockUnits TotalInventoryValue LowStockCount OutOfStockCount MovementsLast7Days
------------------- --------------- ------------------- ------------- --------------- ------------------
38 1342 266616.00 8 2 22
```

### sp_GetStockFlow

**Purpose.** Units in, units out and net count changes for each of the last days, for the Dashboard Stock flow chart. (read procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Days` | INT | `14` | How many days to return, today included, 1 to 90. Default 14. |

**What happens inside.**

1. Refuse `@Days` that is NULL or outside 1 to 90 (50005).
2. Build a list of the last `@Days` dates, today included, with a small counting list (a recursive CTE).
3. Left join the list to `vw_DailyStockFlow`. A day with no movement gets 0 in every column.
4. Sort oldest first.

**Result.** @Days rows, oldest first: Day, StockIn, StockOut, AdjustNet, Movements (reads vw_DailyStockFlow)

**Errors.** 

- 50005: Days must be from 1 to 90.

**Touches.** View: vw_DailyStockFlow.

**Called by.** `DashboardRepository.GetStockFlowAsync` on Dashboard (Stock flow)

**Example.**

```sql
-- the last 7 days
EXEC dbo.sp_GetStockFlow @Days = 7;

-- default, 14 days (the demo prints only a summary of the 14 rows)
EXEC dbo.sp_GetStockFlow;

-- out of range
EXEC dbo.sp_GetStockFlow @Days = 0;
```

Real output (from `database\sp_demo.sql`):

```text
-- 7 days:
Day StockIn StockOut AdjustNet Movements
--- ------- -------- --------- ---------
2026-12-07 0 31 0 2
2026-12-08 21 49 -2 4
2026-12-09 23 40 0 5
2026-12-10 13 8 0 3
2026-12-11 0 10 0 1
2026-12-12 15 27 0 3
2026-12-13 67 7 0 4

-- default 14 days (the demo prints a summary of the rows):
Rows FirstDay LastDay Movements
---- -------- ------- ---------
14 2026-11-30 2026-12-13 28

-- @Days = 0:
error 50005: Days must be from 1 to 90.
```

### sp_GetStockValueByCategory

**Purpose.** Stock value per category for the dashboard chart. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select from `vw_StockValueByCategory` (active products only; empty categories show 0).
2. Sort by StockValue DESC, then CategoryName.

**Result.** CategoryId, CategoryName, ActiveProducts, Units, StockValue, ordered StockValue DESC, CategoryName

**Errors.** none.

**Touches.** View: vw_StockValueByCategory.

**Called by.** `DashboardRepository.GetValueByCategoryAsync` on Dashboard

**Example.**

```sql
EXEC dbo.sp_GetStockValueByCategory;
```

Real output (from `database\sp_demo.sql`):

```text
CategoryId CategoryName ActiveProducts Units StockValue
---------- ------------ -------------- ----- ----------
2 Power Tools 5 45 71990.00
4 Electrical 6 249 55850.00
6 Paint & Supplies 5 121 47020.00
3 Fasteners 5 470 27635.00
1 Hand Tools 7 117 26560.00
5 Plumbing 5 255 16621.00
7 Garden & Outdoor 3 22 12240.00
8 Safety Gear 2 63 8700.00
```

## 5.5 Categories

### sp_GetCategories

**Purpose.** List all categories with the number of active products in each. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select from `vw_CategoryList`.
2. Sort by Name.

**Result.** CategoryId, Name, Description, ProductCount, CreatedAt, ordered by Name

**Errors.** none.

**Touches.** View: vw_CategoryList.

**Called by.** `CatalogRepository.GetCategoriesAsync` on Categories and the category dropdowns

**Example.**

```sql
EXEC dbo.sp_GetCategories;
```

Real output (from `database\sp_demo.sql`):

```text
CategoryId Name Description ProductCount CreatedAt
---------- ---- ----------- ------------ ---------
4 Electrical Wire, breakers, outlets, bulbs and cords 6 2026-08-15 22:47:58
3 Fasteners Nails, screws, bolts and anchors 5 2026-08-15 22:47:58
7 Garden & Outdoor Hoses, shovels and sprayers 3 2026-08-15 22:47:58
```

### sp_AddCategory

**Purpose.** Add a category. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Name` | NVARCHAR(101) | required | Category name, unique (max 100). |
| `@Description` | NVARCHAR(501) | `NULL` | Optional text (max 500). |

**What happens inside.**

1. Start a transaction and trim the name and description.
2. Check the name is present and at most 100 characters, the description at most 500 (50005).
3. Look for the name with `UPDLOCK, HOLDLOCK` (50002 if used).
4. Insert the row, return the new id as `CategoryId` and commit.

**Result.** one row: CategoryId

**Errors.** 

- 50005: Category name is required. / ... is too long
- 50002: A category named "..." already exists.

**Touches.** Table: Categories (write).

**Called by.** `CatalogRepository.AddCategoryAsync` on Categories -> Add category

**Example.**

```sql
EXEC dbo.sp_AddCategory @Name = N'Demo Category', @Description = N'Only for the demo';
```

Real output (from `database\sp_demo.sql`):

```text
(Returns one row with CategoryId. The demo keeps it in a variable. The check after the update steps proves the row exists:)

Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_UpdateCategory

**Purpose.** Rename or re-describe a category. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@CategoryId` | INT | required | The category to change. |
| `@Name` | NVARCHAR(101) | required | New name, unique. |
| `@Description` | NVARCHAR(501) | `NULL` | New optional text. |

**What happens inside.**

1. Start a transaction and trim the text.
2. Check the category exists, locking the row (50001).
3. Validate the name and description (50005).
4. Check no other category has the name (50002).
5. Update the row and commit.

**Result.** none

**Errors.** 

- 50001: Category not found.
- 50005: name or description missing or too long
- 50002: A category named "..." already exists.

**Touches.** Table: Categories (read, then update).

**Called by.** `CatalogRepository.UpdateCategoryAsync` on Categories -> Edit category

**Example.**

```sql
EXEC dbo.sp_UpdateCategory @CategoryId = 9, @Name = N'Demo Category (renamed)', @Description = NULL;
```

Real output (from `database\sp_demo.sql`):

```text
Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_DeleteCategory

**Purpose.** Delete a category that no product uses. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@CategoryId` | INT | required | The category to delete. |

**What happens inside.**

1. Start a transaction. Check the category exists, locking the row (50001).
2. Count the products (active or archived) that use it, locking those rows with `UPDLOCK, HOLDLOCK`, so a product added at the same moment cannot slip in.
3. If any use it, raise 50004 with the count.
4. Delete the row and commit.
5. If the foreign key still stops the delete (error 547), the CATCH block reports it as 50004.

**Result.** none

**Errors.** 

- 50001: Category not found.
- 50004: Cannot delete this category: N product(s) still use it.

**Touches.** Tables: Categories (delete), Products (read with lock).

**Called by.** `CatalogRepository.DeleteCategoryAsync` on Categories -> Delete

**Example.**

```sql
EXEC dbo.sp_DeleteCategory @CategoryId = 1;
```

Real output (from `database\sp_demo.sql`):

```text
error 50004: Cannot delete this category: 7 product(s) still use it.

-- a category nobody uses is deleted; the demo then counted the rows left:
DemoRowsLeftAfterDeletes
------------------------
0
```

## 5.6 Suppliers

### sp_GetSuppliers

**Purpose.** List all suppliers with the number of active products they supply. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select from `vw_SupplierList`.
2. Sort by Name.

**Result.** SupplierId, Name, ContactPerson, Email, Phone, ProductCount, CreatedAt, ordered by Name

**Errors.** none.

**Touches.** View: vw_SupplierList.

**Called by.** `CatalogRepository.GetSuppliersAsync` on Suppliers and the supplier dropdowns

**Example.**

```sql
EXEC dbo.sp_GetSuppliers;
```

Real output (from `database\sp_demo.sql`):

```text
SupplierId Name ContactPerson Email Phone ProductCount CreatedAt
---------- ---- ------------- ----- ----- ------------ ---------
5 AquaFlow Plumbing Depot Eduardo Villanueva edu@aquaflow.ph +63 2 8535 6091 5 2026-08-15 22:47:58
4 Brightwire Electrical Supply Carla Mendoza orders@brightwire.ph +63 928 417 6052 6 2026-08-15 22:47:58
6 Greenfield Paint & Garden Wholesale Teresa Aquino teresa@greenfieldwholesale.ph +63 939 276 1840 7 2026-08-15 22:47:58
```

### sp_AddSupplier

**Purpose.** Add a supplier. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Name` | NVARCHAR(151) | required | Company name, unique (max 150). |
| `@ContactPerson` | NVARCHAR(101) | `NULL` | Optional (max 100). |
| `@Email` | NVARCHAR(256) | `NULL` | Optional. Must look like an email address if given. |
| `@Phone` | NVARCHAR(31) | `NULL` | Optional. Must look like `+63 917 123 4567` or `+63 2 8123 4567` if given. |

**What happens inside.**

1. Start a transaction and trim the text.
2. Check the name (max 150), contact person (max 100), email (valid-looking, max 255) and phone (`+63` format, 14 to 17 characters) (50005).
3. Look for the name with `UPDLOCK, HOLDLOCK` (50002 if used).
4. Insert the row, return `SupplierId` and commit.

**Result.** one row: SupplierId

**Errors.** 

- 50005: Supplier name is required. / Enter a valid email address or leave it empty. / Phone must look like +63 917 123 4567 or +63 2 8123 4567, or be left empty.
- 50002: A supplier named "..." already exists.

**Touches.** Table: Suppliers (write).

**Called by.** `CatalogRepository.AddSupplierAsync` on Suppliers -> Add supplier

**Example.**

```sql
EXEC dbo.sp_AddSupplier @Name = N'Demo Supplier', @ContactPerson = N'Demo Person',
    @Email = N'demo@supplier.ph', @Phone = N'+63 917 000 1234';
```

Real output (from `database\sp_demo.sql`):

```text
(Returns one row with SupplierId. The demo shows the row after the update below.)

Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_UpdateSupplier

**Purpose.** Edit a supplier. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@SupplierId` | INT | required | The supplier to change. |
| `@Name` | NVARCHAR(151) | required | New name, unique. |
| `@ContactPerson` | NVARCHAR(101) | `NULL` | Optional. |
| `@Email` | NVARCHAR(256) | `NULL` | Optional, valid-looking if given. |
| `@Phone` | NVARCHAR(31) | `NULL` | Optional, +63 format if given. |

**What happens inside.**

1. Start a transaction and trim the text.
2. Check the supplier exists, locking the row (50001).
3. Validate the same fields as sp_AddSupplier (50005).
4. Check no other supplier has the name (50002).
5. Update the row and commit.

**Result.** none

**Errors.** 

- 50001: Supplier not found.
- 50005: invalid name, email or phone
- 50002: A supplier named "..." already exists.

**Touches.** Table: Suppliers (read, then update).

**Called by.** `CatalogRepository.UpdateSupplierAsync` on Suppliers -> Edit supplier

**Example.**

```sql
EXEC dbo.sp_UpdateSupplier @SupplierId = 7, @Name = N'Demo Supplier Inc.', @ContactPerson = NULL,
    @Email = N'demo@supplier.ph', @Phone = N'+63 2 8123 4567';
```

Real output (from `database\sp_demo.sql`):

```text
Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_DeleteSupplier

**Purpose.** Delete a supplier that no product uses. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@SupplierId` | INT | required | The supplier to delete. |

**What happens inside.**

1. Start a transaction. Check the supplier exists (50001).
2. Count the products that use it, with locks (50004 if any).
3. Delete the row and commit. A foreign-key error (547) is reported as 50004.

**Result.** none

**Errors.** 

- 50001: Supplier not found.
- 50004: Cannot delete this supplier: N product(s) still use it.

**Touches.** Tables: Suppliers (delete), Products (read with lock).

**Called by.** `CatalogRepository.DeleteSupplierAsync` on Suppliers -> Delete

**Example.**

```sql
EXEC dbo.sp_DeleteSupplier @SupplierId = 7;
```

Real output (from `database\sp_demo.sql`):

```text
DemoRowsLeftAfterDeletes
------------------------
0
```

## 5.7 Locations

### sp_GetLocations

**Purpose.** List all locations with the number of movements at each. (read procedure)

**Parameters.**

None.

**What happens inside.**

1. Select from `vw_LocationList`.
2. Sort by Name.

**Result.** LocationId, Name, Section, TransactionCount, CreatedAt, ordered by Name

**Errors.** none.

**Touches.** View: vw_LocationList.

**Called by.** `CatalogRepository.GetLocationsAsync` on Locations and the location dropdowns

**Example.**

```sql
EXEC dbo.sp_GetLocations;
```

Real output (from `database\sp_demo.sql`):

```text
LocationId Name Section TransactionCount CreatedAt
---------- ---- ------- ---------------- ---------
2 Front Store Sales floor 41 2026-08-15 22:47:58
1 Main Warehouse Receiving and bulk storage 57 2026-08-15 22:47:58
5 Paint Storage Paint, thinners and sealants 9 2026-08-15 22:47:58
3 Shelf A Hand and power tools 20 2026-08-15 22:47:58
4 Shelf B Fasteners and electrical 23 2026-08-15 22:47:58
```

### sp_AddLocation

**Purpose.** Add a stock location. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@Name` | NVARCHAR(101) | required | Location name, unique (max 100). |
| `@Section` | NVARCHAR(101) | `NULL` | Optional area (max 100). |

**What happens inside.**

1. Start a transaction and trim the text.
2. Check the name (max 100) and section (max 100) (50005).
3. Look for the name with `UPDLOCK, HOLDLOCK` (50002 if used).
4. Insert the row, return `LocationId` and commit.

**Result.** one row: LocationId

**Errors.** 

- 50005: Location name is required. / ... is too long
- 50002: A location named "..." already exists.

**Touches.** Table: Locations (write).

**Called by.** `CatalogRepository.AddLocationAsync` on Locations -> Add location

**Example.**

```sql
EXEC dbo.sp_AddLocation @Name = N'Demo Shelf', @Section = N'Demo section';
```

Real output (from `database\sp_demo.sql`):

```text
(Returns one row with LocationId. The demo shows the row after the update below.)

Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_UpdateLocation

**Purpose.** Rename a location or change its section. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@LocationId` | INT | required | The location to change. |
| `@Name` | NVARCHAR(101) | required | New name, unique. |
| `@Section` | NVARCHAR(101) | `NULL` | New optional section. |

**What happens inside.**

1. Start a transaction and trim the text.
2. Check the location exists, locking the row (50001).
3. Validate the name and section (50005).
4. Check no other location has the name (50002).
5. Update the row and commit.

**Result.** none

**Errors.** 

- 50001: Location not found.
- 50005: name or section missing or too long
- 50002: A location named "..." already exists.

**Touches.** Table: Locations (read, then update).

**Called by.** `CatalogRepository.UpdateLocationAsync` on Locations -> Edit location

**Example.**

```sql
EXEC dbo.sp_UpdateLocation @LocationId = 6, @Name = N'Demo Shelf Z', @Section = NULL;
```

Real output (from `database\sp_demo.sql`):

```text
Category Supplier Location
-------- -------- --------
Demo Category (renamed) Demo Supplier Inc. Demo Shelf Z
```

### sp_DeleteLocation

**Purpose.** Delete a location that has no stock movements. (write procedure)

**Parameters.**

| Name | Type | Default | Meaning |
|---|---|---|---|
| `@LocationId` | INT | required | The location to delete. |

**What happens inside.**

1. Start a transaction. Check the location exists (50001).
2. Count the StockTransactions rows that use it, with locks (50004 if any).
3. Delete the row and commit. A foreign-key error (547) is reported as 50004.

**Result.** none

**Errors.** 

- 50001: Location not found.
- 50004: Cannot delete this location: N stock movement(s) refer to it.

**Touches.** Tables: Locations (delete), StockTransactions (read with lock).

**Called by.** `CatalogRepository.DeleteLocationAsync` on Locations -> Delete

**Example.**

```sql
EXEC dbo.sp_DeleteLocation @LocationId = 6;
```

Real output (from `database\sp_demo.sql`):

```text
DemoRowsLeftAfterDeletes
------------------------
0
```

## 6. How views and procedures work together, and why the app login cannot touch the tables

Three layers sit between the screen and the data:

```text
screen  ->  stored procedure  ->  view  ->  table
            (sp_GetProducts)    (vw_InventoryOverview)   (Products, Categories, Suppliers)
```

- A **view** is a saved `SELECT`. It joins tables and works out values (stock value, status OK/LOW/OUT, signed quantity) in one place. All 9 views are listed in [DDR.md](DDR.md#views).
- A **read procedure** checks its parameters and adds the filtering, sorting and paging on top of a view. 15 of the 16 read procedures read only views; `sp_GetAdminForLogin` reads Admins directly because no view may expose the password hash.
- A **write procedure** checks the input and changes the tables inside a transaction.

**Ownership chaining.** `security.sql` creates the login `invtracker_app` and the role `app_executor`. The role gets `EXECUTE` on the 33 procedures and nothing else: no `SELECT` on any view, and an explicit `DENY` on all 6 tables and on the sequence. This is least privilege, and it works because of ownership chaining: every view, procedure, table and the sequence belong to the same owner, `dbo`, in the same database. When a procedure owned by `dbo` reads a view or a table owned by `dbo`, SQL Server checks the permission on the procedure only, not on the view or table behind it. The app never queries a view itself (its procedures do), so a `SELECT` grant on the views would only add risk. So `invtracker_app` can run `sp_RecordStockMovement` (which updates Products and inserts into StockTransactions) and `sp_GetProducts` (which reads `vw_InventoryOverview`), but a plain `SELECT * FROM dbo.Products` or `SELECT * FROM dbo.vw_InventoryOverview` from the same login fails with error 229. `security.sql` proves this with `EXECUTE AS USER`. This holds when the app uses `invtracker_app`; `setup.ps1` sets it up, and on a Windows-only server it falls back to Windows sign-in (see Q1 below).

## 7. Defense cheat sheet

**Q1. Why does `sp_GetAdminForLogin` read the Admins table directly when the other read procedures use views?**

On purpose. `vw_AdminList` leaves out `PasswordHash`, so no view ever exposes the hash. The one procedure that must return the hash reads the table, and the restricted login can only run that procedure, not `SELECT` from Admins. So 15 of the 16 read procedures read only views; `sp_GetAdminForLogin` reads Admins directly because no view may expose the password hash. `sys.sql_expression_dependencies` shows it: it lists no other read procedure that references a table. The same holds for the whole app: there is no SQL text in the C# code, every screen calls a stored procedure, and when the app uses `invtracker_app` (`setup.ps1` sets this up; on a Windows-only server it falls back to Windows sign-in) the login cannot read or change any table or view, so even a mistake in the C# could not touch them.

**Q2. Walk me through `sp_RecordStockMovement`. What stops two cashiers selling the last hammer?**

It opens a transaction and reads the product `WITH (UPDLOCK, HOLDLOCK)`, so a second call for the same product waits until the first commits. It checks that the product exists (50001) and is not archived (50006), that the location exists, and that the admin exists and is active. OUT more than the stock raises 50003 "Only N available". It then updates `CurrentStock`, inserts the ledger row (the slip number comes from the sequence DEFAULT), returns TransactionId, StockBefore, StockAfter and ReferenceNo, and commits. Any error goes to `CATCH`: ROLLBACK, then THROW. `XACT_ABORT ON` guarantees nothing half-done stays. `CK_Products_CurrentStock` and `CK_StockTransactions_StockMath` are the second net. Demo: `EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 2, @AdminId = 1, @ChangeType = 'OUT', @Quantity = 999;` returns error 50003.

**Q3. Isn't `CurrentStock` a 3NF violation? And why put a UNIQUE on a column filled by a DEFAULT?**

`CurrentStock` can be worked out from the ledger, so it is a planned redundancy kept for fast reads. It cannot drift because only `sp_RecordStockMovement` (and the opening stock in `sp_AddProduct`) changes it, in the same transaction as the ledger row, and `tests.sql` checks that it equals the last `StockAfter` for every product. `StockBefore`, `StockAfter` and `QuantityChanged` are the second planned redundancy; `CK_StockTransactions_StockMath` makes it impossible for them to disagree. `ReferenceNo` is the printed slip number, a real business key. The DEFAULT takes `NEXT VALUE FOR seq_StockTransactionRef`, so two rows can never share a slip. `UQ_StockTransactions_ReferenceNo` guarantees that even if someone inserts a value by hand.

**Q4. You have a Locations table. How many units of a product are on Shelf A?**

The database cannot say, and that is a design decision. It stores one stock figure per product for the whole shop, which is right for a single-site store. `LocationId` on StockTransactions records where each movement happened (receiving bay, front store, a shelf), which is enough for an audit trail. Per-location stock would need a `ProductStock (ProductId, LocationId, Quantity)` table with a composite primary key and a `CHECK (Quantity >= 0)`, kept by the same `sp_RecordStockMovement`, with `Products.CurrentStock` as the sum. We left it out to keep one source of truth.

**Q5. What happens when you deactivate an admin, and how is the database itself protected?**

`sp_SetAdminActive` sets `IsActive = 0`. It refuses to deactivate yourself or the last active admin (50005) and locks the active admins while it checks. A deactivated admin cannot sign in (`sp_GetAdminForLogin` returns `IsActive`) and cannot record stock (`sp_RecordStockMovement` refuses). An open session is signed out within about a minute: the app asks `sp_GetAdminStatus` for the login cookie (at most once a minute) and for every open Blazor session (every minute), and signs the admin out when there is no row or `IsActive = 0`. The movements that admin recorded stay, because the foreign key is NO ACTION and the trigger makes the ledger append-only. At the database level the app connects as `invtracker_app` in role `app_executor`: `EXECUTE` on 33 procedures, no `SELECT` on any view, and `DENY` on all 6 tables and on the sequence. This works by ownership chaining (everything is owned by `dbo`), and `security.sql` proves it with `EXECUTE AS USER` (error 229 for `SELECT * FROM dbo.Products` and for `SELECT * FROM dbo.vw_InventoryOverview`). `backup.sql` runs `DBCC CHECKDB`, a full backup `WITH CHECKSUM`, a log backup (FULL recovery), then `RESTORE VERIFYONLY`.

**More questions. What does your trigger do, and why INSTEAD OF rather than AFTER?**

`trg_StockTransactions_BlockChanges` fires `INSTEAD OF UPDATE, DELETE` on StockTransactions and throws 50007. Because it is INSTEAD OF, the change is never applied, so nothing has to be undone. The ledger is the audit trail, so it is append-only. A mistake is fixed by recording a new ADJUSTMENT. Demo: `UPDATE dbo.StockTransactions SET Notes = N'edited' WHERE Id = 1;` returns error 50007.
