# Build Contract (frozen) — Inventory Tracker

This file is the shared contract for every implementer. Do not change names, parameters or column lists
below without the lead's approval. If you need something extra, add it in a file you own and report it.

Repo root: `C:\Users\james\invtracker`

```
database/InventoryTracker.sql      one idempotent script: drop+create DB, tables, constraints, indexes, views, procs, seed
database/tests.sql                 SQL checks that prove constraints and procs work (run after the main script)
docs/LMR.md, docs/ERD.drawio, docs/ERD.png (or .svg)   logical model / ERD
docs/DDR.md                        data dictionary
src/InventoryTracker/              Blazor Web App (.NET 10, net10.0)
README.md                          setup + run steps
```

## 1. Database

- SQL Server on `localhost`, Windows auth. Database name: **`InventoryTrackerDb`**.
- App connection string (appsettings.json, key `ConnectionStrings:Default`):
  `Server=localhost;Database=InventoryTrackerDb;Trusted_Connection=True;TrustServerCertificate=True;Encrypt=True`
- Run with: `sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql`
- Every constraint is **named**: `PK_<Table>`, `FK_<Child>_<Parent>`, `UQ_<Table>_<Col>`, `DF_<Table>_<Col>`, `CK_<Table>_<Rule>`.
- Every table uses PK + UNIQUE + DEFAULT + CHECK; child tables also use FK (rubric: "five constraints").
- All `CreatedAt` columns: `DATETIME2(0) NOT NULL CONSTRAINT DF_<T>_CreatedAt DEFAULT GETDATE()`.
- Ids: `INT IDENTITY(1,1)`.

### Tables

| Table | Columns (type, null) | Constraints |
|---|---|---|
| Admins | Id INT PK; FullName NVARCHAR(100) NOT NULL; Email NVARCHAR(255) NOT NULL; PasswordHash NVARCHAR(255) NOT NULL; CreatedAt | UQ Email; DF CreatedAt; CK FullName not blank; CK Email LIKE '%_@_%._%' |
| Categories | Id; Name NVARCHAR(100) NOT NULL; Description NVARCHAR(500) NULL; CreatedAt | UQ Name; DF CreatedAt; CK Name not blank |
| Suppliers | Id; Name NVARCHAR(150) NOT NULL; ContactPerson NVARCHAR(100) NULL; Email NVARCHAR(255) NULL; Phone NVARCHAR(30) NULL; CreatedAt | UQ Name; DF CreatedAt; CK Name not blank; CK Email NULL or LIKE '%_@_%._%' |
| Locations | Id; Name NVARCHAR(100) NOT NULL; Section NVARCHAR(100) NULL; CreatedAt | UQ Name; DF CreatedAt; CK Name not blank |
| Products | Id; SKU NVARCHAR(50) NOT NULL; Name NVARCHAR(150) NOT NULL; Description NVARCHAR(1000) NULL; UnitPrice DECIMAL(12,2) NOT NULL; CurrentStock INT NOT NULL; ReorderLevel INT NOT NULL; CategoryId INT NOT NULL; SupplierId INT NULL; IsActive BIT NOT NULL; CreatedAt | FK CategoryId→Categories, FK SupplierId→Suppliers; UQ SKU; DF CurrentStock=0, ReorderLevel=5, IsActive=1, CreatedAt; CK UnitPrice>=0, CurrentStock>=0, ReorderLevel>=0, SKU/Name not blank |
| StockTransactions | Id; ProductId INT NOT NULL; LocationId INT NOT NULL; AdminId INT NOT NULL; ChangeType VARCHAR(10) NOT NULL; QuantityChanged INT NOT NULL; StockBefore INT NOT NULL; StockAfter INT NOT NULL; Notes NVARCHAR(500) NULL; CreatedAt | FK ProductId, LocationId, AdminId; DF CreatedAt; CK QuantityChanged>0; CK ChangeType IN ('IN','OUT','ADJUSTMENT'); CK StockBefore>=0 AND StockAfter>=0; CK math: IN ⇒ After=Before+Qty, OUT ⇒ After=Before−Qty, ADJUSTMENT ⇒ ABS(After−Before)=Qty |

`StockBefore` / `StockAfter` are an audit snapshot added on top of the PRD so ADJUSTMENT (count fix) can go up or down
while `QuantityChanged > 0` still holds. All FKs are `ON DELETE NO ACTION`.
UNIQUE on StockTransactions: none is natural — use a `UQ`-free design there (rubric is met by the other tables); do not invent a fake one.

Indexes (nonclustered): `IX_Products_CategoryId`, `IX_Products_SupplierId`, `IX_StockTransactions_ProductId_CreatedAt`,
`IX_StockTransactions_CreatedAt`, `IX_StockTransactions_LocationId`, `IX_StockTransactions_AdminId`.

### Views (app reads ONLY from these)

- `vw_InventoryOverview`: ProductId, SKU, ProductName, Description, CategoryId, CategoryName, SupplierId, SupplierName (NULL ok),
  UnitPrice, CurrentStock, ReorderLevel, StockValue (DECIMAL(14,2) = UnitPrice*CurrentStock),
  StockStatus VARCHAR(12) ('OUT' when 0, 'LOW' when <= ReorderLevel, 'OK' otherwise), IsActive, CreatedAt. Includes archived rows.
- `vw_LowStockAlerts`: ProductId, SKU, ProductName, CategoryName, SupplierId, SupplierName, SupplierContact, SupplierEmail, SupplierPhone,
  CurrentStock, ReorderLevel, ShortBy (ReorderLevel − CurrentStock, min 0), StockStatus ('OUT'/'LOW'). Active products only where CurrentStock <= ReorderLevel.
- `vw_TransactionHistory`: TransactionId, CreatedAt, ProductId, SKU, ProductName, LocationId, LocationName, AdminId, AdminName,
  ChangeType, QuantityChanged, SignedQuantity (INT: +Qty for IN, −Qty for OUT, After−Before for ADJUSTMENT), StockBefore, StockAfter, Notes.
- `vw_CategoryList`: CategoryId, Name, Description, ProductCount (active products), CreatedAt.
- `vw_SupplierList`: SupplierId, Name, ContactPerson, Email, Phone, ProductCount (active), CreatedAt.
- `vw_LocationList`: LocationId, Name, Section, TransactionCount, CreatedAt.
- `vw_AdminList`: AdminId, FullName, Email, CreatedAt (never the hash).

### Stored procedures (app writes ONLY through these)

All write procs: `SET NOCOUNT ON; SET XACT_ABORT ON;` + `BEGIN TRY / BEGIN TRANSACTION / COMMIT / END TRY BEGIN CATCH IF @@TRANCOUNT>0 ROLLBACK; THROW; END CATCH`,
validate inputs (trim strings, blank → error), and raise business errors with `THROW <code>, '<friendly message>', 1;`.
Each proc has a header comment (purpose, params, result, errors).

Error codes (the app shows the message text to the user for 50000–50099):
50001 not found · 50002 duplicate (SKU/name/email) · 50003 not enough stock · 50004 in use (cannot delete) · 50005 invalid input · 50006 product archived

| Proc | Params | Result set |
|---|---|---|
| sp_RegisterAdmin | @FullName NVARCHAR(100), @Email NVARCHAR(255), @PasswordHash NVARCHAR(255) | `AdminId` |
| sp_GetAdminForLogin | @Email NVARCHAR(255) | Id, FullName, Email, PasswordHash (0 or 1 row) |
| sp_AddProduct | @SKU, @Name, @Description NULL, @UnitPrice DECIMAL(12,2), @ReorderLevel INT, @CategoryId INT, @SupplierId INT NULL, @InitialStock INT = 0, @LocationId INT = NULL, @AdminId INT = NULL | `ProductId`. If @InitialStock>0, also writes an 'IN' transaction "Opening stock" (needs @LocationId, @AdminId) in the same transaction |
| sp_UpdateProduct | @ProductId, @SKU, @Name, @Description, @UnitPrice, @ReorderLevel, @CategoryId, @SupplierId | none. Never changes stock |
| sp_ArchiveProduct | @ProductId | none (IsActive=0) |
| sp_RestoreProduct | @ProductId | none (IsActive=1) |
| sp_RecordStockMovement | @ProductId, @LocationId, @AdminId, @ChangeType VARCHAR(10), @Quantity INT = NULL (IN/OUT amount, >0), @CountedStock INT = NULL (ADJUSTMENT: the new counted total, >=0, must differ from current), @Notes NVARCHAR(500) = NULL | `TransactionId, StockBefore, StockAfter`. Reads product row WITH (UPDLOCK, HOLDLOCK); OUT with Qty > stock ⇒ 50003; archived ⇒ 50006 |
| sp_GetDashboardSummary | none | one row: TotalActiveProducts, TotalStockUnits, TotalInventoryValue DECIMAL(14,2), LowStockCount (LOW+OUT), OutOfStockCount, MovementsLast7Days |
| sp_AddCategory / sp_UpdateCategory / sp_DeleteCategory | @Name, @Description / @CategoryId, @Name, @Description / @CategoryId | Add returns `CategoryId`. Delete ⇒ 50004 if any product uses it |
| sp_AddSupplier / sp_UpdateSupplier / sp_DeleteSupplier | @Name, @ContactPerson, @Email, @Phone / @SupplierId + same / @SupplierId | Add returns `SupplierId`. Delete ⇒ 50004 if any product uses it |
| sp_AddLocation / sp_UpdateLocation / sp_DeleteLocation | @Name, @Section / @LocationId, @Name, @Section / @LocationId | Add returns `LocationId`. Delete ⇒ 50004 if any transaction uses it |

### Seed data (small hardware & home-supply store in Metro Manila, prices in PHP)

- 2 admins. Primary login: **admin@invtracker.local / Admin@123**. Second: maria.santos@invtracker.local / Admin@123.
  PasswordHash = ASP.NET Core `PasswordHasher<T>` v3 format (base64). Generate it once with a throwaway .NET file-based app and paste the literal.
- 6–8 categories, 6 suppliers (with contact person, email, PH phone), 5 locations (Main Warehouse, Front Store, Shelf A, Shelf B, Cold Room…).
- ~40 products with realistic SKUs (e.g. `HW-HAM-016`), names, prices.
- ~150 transactions spread over the last 60 days (CreatedAt = DATEADD back from GETDATE()), mixing IN/OUT/ADJUSTMENT with real notes
  ("Supplier delivery PO-1042", "Walk-in sale", "Damaged in transit", "Cycle count fix").
- Stock math must be exact: each row's StockBefore = previous row's StockAfter for that product, and final Products.CurrentStock = last StockAfter.
- End state: about 6 products LOW, 2 OUT of stock, 1–2 archived.

## 2. App (src/InventoryTracker)

- .NET 10 Blazor Web App, **global Interactive Server** render mode. `/login` is static SSR (`[ExcludeFromInteractiveRouting]`).
- Packages: `Dapper`, `Microsoft.Data.SqlClient`. No other runtime packages.
- Auth: cookie authentication (`/login`, POST `/logout` with antiforgery). Passwords via `Microsoft.AspNetCore.Identity.PasswordHasher<AdminAccount>`.
  Claims: NameIdentifier = Admin Id, Name = FullName, Email. Every page except /login requires auth.
- C# never queries tables. It only `SELECT ... FROM vw_*` (parameterized WHERE/ORDER allowed) and `EXEC sp_*` (`CommandType.StoredProcedure`).
- `SqlException` with Number 50000–50099 → `AppException(message)` shown to the user in a toast / inline error. Anything else → generic message + log.
- Culture `en-PH`; money shown as `₱1,234.50`.

### Folder layout + ownership

```
Data/Db.cs                      connection factory (shell)
Data/Models.cs                  records matching every view row + proc result (shell)
Data/*Repository.cs             one per area, ALL view reads + proc calls listed above (shell)
Services/StockMovementLauncher.cs   Open(int? productId = null, string? changeType = null), event Opened, event Recorded (shell)
Services/ToastService.cs        (shell)
Components/UI/*                 design-system pieces (shell)
Components/Layout/*             app shell, sidebar, mobile drawer, top bar (shell)
Components/Stock/StockMovementSheet.razor   stub by shell, implemented by Pages-B
Components/Pages/Login.razor, Dashboard.razor (/), Admins.razor (/admins)         shell
Components/Pages/Products.razor (/products), Categories (/categories), Suppliers (/suppliers), Locations (/locations)   Pages-A
Components/Pages/Transactions.razor (/transactions), LowStock.razor (/alerts), CSV endpoint GET /export/transactions.csv   Pages-B
```

### Design direction ("stockroom ledger")

Calm, precise, utilitarian-refined — a well-kept ledger, not a template dashboard.

- Tailwind CSS v4 via the npm CLI (`package.json` script `css` → builds `wwwroot/app.css`, which is committed so the app runs without Node).
  Tailwind default breakpoints only (sm/md/lg/xl). Mobile-first.
- Colors in OKLCH as Tailwind `@theme` tokens. Warm paper neutrals tinted toward the brand hue (no pure #000/#fff).
  Primary "ledger green" ≈ `oklch(0.46 0.09 160)`. Status: LOW = amber ≈ `oklch(0.78 0.15 75)` (dark amber text), OUT = brick red ≈ `oklch(0.55 0.18 28)`,
  IN = green, OUT movement = red, ADJUSTMENT = slate-blue. No purple/blue gradients, no gradient text, no glassmorphism, no glow.
- Fonts (Google Fonts): headings **Schibsted Grotesk**, body **Public Sans**, SKUs/codes only **JetBrains Mono**. Numbers use `tabular-nums`.
- Layout: sidebar (≈248px) on `lg+`; on smaller screens a top bar with menu button that opens a slide-in drawer. Content `max-w-7xl`, fluid padding.
- Lists: real `<table>` on `md+`; stacked rows/cards on mobile (no sideways-scrolling tables on phones).
- Forms open in a **Sheet** (right drawer on `md+`, bottom sheet on mobile) with focus trap, Esc to close, `role="dialog" aria-modal`.
  Destructive actions use a small confirm dialog.
- Toasts for results. Empty states that tell the user what to do next. Loading skeletons, not spinners everywhere.
- Buttons: one primary per view; secondary/ghost elsewhere. Visible `focus-visible` rings. Hit targets ≥ 40px on touch.
- Motion: 150–250ms ease-out-quart on transform/opacity only; respect `prefers-reduced-motion`.
- Icons: inline SVG (Lucide paths) via an `<Icon Name="..."/>` component. No emoji.
- WCAG AA contrast, labels on every input, `aria-live` for toasts, semantic headings.

### Build isolation (parallel implementers)

Never run plain `dotnet build` on the shared project while another implementer works. Use your own artifacts folder:
`dotnet build src\InventoryTracker --artifacts-path $env:TEMP\invtracker-<your-name>` and
`dotnet run --project src\InventoryTracker --artifacts-path $env:TEMP\invtracker-<your-name> --urls http://localhost:<your-port>`.
Ports: shell 5180, Pages-A 5181, Pages-B 5182, final 5190. Stop your server when done.
Run `npm run css` after adding classes. Do not create git worktrees. Do not commit (the lead commits).
