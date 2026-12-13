/* =====================================================================
   INVENTORY TRACKER  -  stored procedure demo (safe to run live)

   Run AFTER the main script:
     sqlcmd -S localhost -E -C -b -W -w 300 -d InventoryTrackerDb -i database\sp_demo.sql

   One EXEC for every procedure, with named parameters (@Name = value), and
   one positional example (values in the order the procedure declares them).
   Every demo that writes data runs inside BEGIN TRANSACTION ... ROLLBACK,
   so nothing stays in the database. The error demos use TRY/CATCH to show
   the error number and message the app would receive.
   Rule shown in the last section: a procedure that fails rolls back the
   whole transaction it runs in, so the error demos run outside transactions.

   Sections
     1 Admins                 2 Products (read)       3 Products (write)
     4 Stock movements        5 Reports (read)        6 Categories, suppliers, locations
     7 Errors the app can get (50003, 50006, 50007, ...)
   ===================================================================== */
USE InventoryTrackerDb;
SET NOCOUNT ON;
GO

PRINT N'=====================================================================';
PRINT N'1. ADMINS';
PRINT N'=====================================================================';
GO

PRINT N'>> sp_GetAdminForLogin  (named parameter) - what the Login screen calls (the hash is cut short here on purpose)';
DECLARE @login TABLE (Id INT, FullName NVARCHAR(100), Email NVARCHAR(255), PasswordHash NVARCHAR(255), IsActive BIT);
INSERT @login EXEC dbo.sp_GetAdminForLogin @Email = N'admin@invtracker.local';
SELECT Id, FullName, Email, LEFT(PasswordHash, 12) + N'...' AS PasswordHash, IsActive FROM @login;

PRINT N'>> sp_GetAdmins - the Admins screen (no password hash)';
EXEC dbo.sp_GetAdmins;

PRINT N'>> sp_RegisterAdmin, sp_SetAdminActive, sp_ChangeAdminPassword (rolled back at the end)';
BEGIN TRANSACTION;
    DECLARE @newAdmin TABLE (AdminId INT);
    DECLARE @aid INT;
    INSERT @newAdmin EXEC dbo.sp_RegisterAdmin @FullName = N'Demo Admin', @Email = N'demo.admin@invtracker.local', @PasswordHash = N'demo-hash-not-a-real-password';
    SELECT @aid = AdminId FROM @newAdmin;
    SELECT @aid AS NewAdminId;

    EXEC dbo.sp_SetAdminActive @AdminId = @aid, @IsActive = 0, @ActingAdminId = 1;
    EXEC dbo.sp_ChangeAdminPassword @AdminId = @aid, @NewPasswordHash = N'another-demo-hash';
    PRINT N'   after deactivating Demo Admin and changing the password:';
    EXEC dbo.sp_GetAdmins;
    PRINT N'   sp_GetAdminStatus for Demo Admin (IsActive = 0 means the app signs this admin out):';
    EXEC dbo.sp_GetAdminStatus @AdminId = @aid;
ROLLBACK TRANSACTION;
GO

PRINT N'=====================================================================';
PRINT N'2. PRODUCTS (read-only procedures)';
PRINT N'=====================================================================';
GO

PRINT N'>> sp_GetProducts @Search = ''hammer'' - search by SKU or name';
EXEC dbo.sp_GetProducts @Search = N'hammer';

PRINT N'>> sp_GetProducts @Status = ''LOW'', @IsActive = 1 - the LOW products';
EXEC dbo.sp_GetProducts @Status = 'LOW', @IsActive = 1;

PRINT N'>> sp_GetProducts @IsActive = 0 - the archived products';
EXEC dbo.sp_GetProducts @IsActive = 0;

PRINT N'>> sp_GetProduct, POSITIONAL: EXEC dbo.sp_GetProduct 1;';
EXEC dbo.sp_GetProduct 1;
GO

PRINT N'=====================================================================';
PRINT N'3. PRODUCTS (write procedures, rolled back)';
PRINT N'=====================================================================';
GO

BEGIN TRANSACTION;
    DECLARE @newProduct TABLE (ProductId INT);
    DECLARE @pid INT;

    PRINT N'>> sp_AddProduct with opening stock 12 (also writes an IN "Opening stock" ledger row)';
    INSERT @newProduct EXEC dbo.sp_AddProduct
        @SKU = N'HT-DMO-001', @Name = N'Demo Mallet', @Description = N'Rubber mallet 16oz',
        @UnitPrice = 199.00, @ReorderLevel = 5, @CategoryId = 1, @SupplierId = 1,
        @InitialStock = 12, @LocationId = 1, @AdminId = 1;
    SELECT @pid = ProductId FROM @newProduct;
    SELECT @pid AS NewProductId;
    EXEC dbo.sp_GetProduct @ProductId = @pid;

    PRINT N'>> sp_UpdateProduct - new name and price (stock is never changed here)';
    EXEC dbo.sp_UpdateProduct @ProductId = @pid, @SKU = N'HT-DMO-001', @Name = N'Demo Mallet 20oz', @Description = N'Rubber mallet 20oz',
                              @UnitPrice = 229.00, @ReorderLevel = 6, @CategoryId = 1, @SupplierId = 1;
    EXEC dbo.sp_GetProduct @ProductId = @pid;

    PRINT N'>> sp_ArchiveProduct - the product leaves the default list';
    EXEC dbo.sp_ArchiveProduct @ProductId = @pid;
    EXEC dbo.sp_GetProducts @Search = N'Demo Mallet', @IsActive = NULL;

    PRINT N'>> sp_RestoreProduct - and comes back';
    EXEC dbo.sp_RestoreProduct @ProductId = @pid;
    EXEC dbo.sp_GetProducts @Search = N'Demo Mallet';
ROLLBACK TRANSACTION;
GO

PRINT N'=====================================================================';
PRINT N'4. STOCK MOVEMENTS (rolled back)';
PRINT N'=====================================================================';
GO

BEGIN TRANSACTION;
    PRINT N'>> sp_RecordStockMovement, named: IN 10 units of product 1 at Main Warehouse';
    EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 10,
                                    @Notes = N'Supplier delivery PO-9999 (Manila Hardware)';

    PRINT N'>> sp_RecordStockMovement, POSITIONAL (ProductId, LocationId, AdminId, ChangeType, Quantity, CountedStock, Notes): OUT 3';
    EXEC dbo.sp_RecordStockMovement 1, 2, 1, 'OUT', 3, NULL, N'Walk-in sale';

    PRINT N'>> sp_RecordStockMovement ADJUSTMENT: the shelf count is 30 (the new total, not the difference)';
    EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 3, @AdminId = 2, @ChangeType = 'ADJUSTMENT', @CountedStock = 30,
                                    @Notes = N'Cycle count fix';

    PRINT N'>> the three new rows in the history of product 1 (sp_GetTransactionHistory, newest first)';
    EXEC dbo.sp_GetTransactionHistory @ProductId = 1, @PageNumber = 1, @PageSize = 3;

    PRINT N'>> product 1 now';
    EXEC dbo.sp_GetProduct @ProductId = 1;
ROLLBACK TRANSACTION;
GO

PRINT N'=====================================================================';
PRINT N'5. REPORTS (read-only procedures)';
PRINT N'=====================================================================';
GO

PRINT N'>> sp_GetLowStockAlerts - OUT first, then the biggest shortfall, with the supplier contact, UnitPrice and RestockCost (= ShortBy x UnitPrice)';
EXEC dbo.sp_GetLowStockAlerts;

PRINT N'>> sp_GetTransactionHistory - search "delivery", page 1 of size 5 (TotalCount = all matching rows)';
EXEC dbo.sp_GetTransactionHistory @Search = N'delivery', @ChangeType = 'IN', @PageNumber = 1, @PageSize = 5;

PRINT N'>> sp_GetTransactionHistory - only ADJUSTMENT rows, all pages (@PageSize = 0 returns every row, used by the CSV export)';
EXEC dbo.sp_GetTransactionHistory @ChangeType = 'ADJUSTMENT', @PageSize = 0;

PRINT N'>> sp_GetTransactionTotals - the summary line of the Stock movements screen: same filters as sp_GetTransactionHistory, no paging (all matching rows)';
EXEC dbo.sp_GetTransactionTotals @Search = N'delivery', @ChangeType = 'IN';

PRINT N'>> sp_GetTransactionTotals - no filter at all (the whole ledger)';
EXEC dbo.sp_GetTransactionTotals;

PRINT N'>> sp_GetRecentMovements @Count = 3 - the dashboard feed';
EXEC dbo.sp_GetRecentMovements @Count = 3;

PRINT N'>> sp_GetStockValueByCategory - the dashboard chart';
EXEC dbo.sp_GetStockValueByCategory;

PRINT N'>> sp_GetStockFlow @Days = 7 - the dashboard Stock flow chart: one row for EVERY day, oldest first; a day with no movement shows 0';
EXEC dbo.sp_GetStockFlow @Days = 7;

PRINT N'>> sp_GetStockFlow, POSITIONAL, default 14 days: EXEC dbo.sp_GetStockFlow;  (summarised here: row count, first day, last day)';
DECLARE @flow TABLE ([Day] DATE, StockIn INT, StockOut INT, AdjustNet INT, Movements INT);
INSERT @flow EXEC dbo.sp_GetStockFlow;
SELECT COUNT(*) AS Rows, MIN([Day]) AS FirstDay, MAX([Day]) AS LastDay, SUM(Movements) AS Movements FROM @flow;

PRINT N'>> sp_GetProductStatusCounts - the tab counts of the Products screen (all active, in stock, low, out, archived)';
EXEC dbo.sp_GetProductStatusCounts;

PRINT N'>> sp_GetProductStatusCounts @Search = ''ham'' - the same counts for a search; the screen passes the same filters as sp_GetProducts';
EXEC dbo.sp_GetProductStatusCounts @Search = N'ham';

PRINT N'>> sp_GetAdminStatus, POSITIONAL: EXEC dbo.sp_GetAdminStatus 1;  - used to sign out a deactivated admin (no row = admin does not exist)';
EXEC dbo.sp_GetAdminStatus 1;
EXEC dbo.sp_GetAdminStatus @AdminId = 999999;

PRINT N'>> sp_GetDashboardSummary - the dashboard cards (LowStockCount = LOW + OUT)';
EXEC dbo.sp_GetDashboardSummary;
GO

PRINT N'=====================================================================';
PRINT N'6. CATEGORIES, SUPPLIERS, LOCATIONS';
PRINT N'=====================================================================';
GO

PRINT N'>> sp_GetCategories / sp_GetSuppliers / sp_GetLocations';
EXEC dbo.sp_GetCategories;
EXEC dbo.sp_GetSuppliers;
EXEC dbo.sp_GetLocations;

PRINT N'>> add, update and delete one of each (rolled back)';
BEGIN TRANSACTION;
    DECLARE @newId TABLE (Id INT);
    DECLARE @cid INT, @sid INT, @lid INT;

    INSERT @newId EXEC dbo.sp_AddCategory @Name = N'Demo Category', @Description = N'Only for the demo';
    SELECT @cid = Id FROM @newId; DELETE @newId;
    EXEC dbo.sp_UpdateCategory @CategoryId = @cid, @Name = N'Demo Category (renamed)', @Description = NULL;

    INSERT @newId EXEC dbo.sp_AddSupplier @Name = N'Demo Supplier', @ContactPerson = N'Demo Person', @Email = N'demo@supplier.ph', @Phone = N'+63 917 000 1234';
    SELECT @sid = Id FROM @newId; DELETE @newId;
    EXEC dbo.sp_UpdateSupplier @SupplierId = @sid, @Name = N'Demo Supplier Inc.', @ContactPerson = NULL, @Email = N'demo@supplier.ph', @Phone = N'+63 2 8123 4567';

    INSERT @newId EXEC dbo.sp_AddLocation @Name = N'Demo Shelf', @Section = N'Demo section';
    SELECT @lid = Id FROM @newId; DELETE @newId;
    EXEC dbo.sp_UpdateLocation @LocationId = @lid, @Name = N'Demo Shelf Z', @Section = NULL;

    SELECT (SELECT Name FROM dbo.Categories WHERE Id = @cid) AS Category,
           (SELECT Name FROM dbo.Suppliers  WHERE Id = @sid) AS Supplier,
           (SELECT Name FROM dbo.Locations  WHERE Id = @lid) AS Location;

    EXEC dbo.sp_DeleteCategory @CategoryId = @cid;
    EXEC dbo.sp_DeleteSupplier @SupplierId = @sid;
    EXEC dbo.sp_DeleteLocation @LocationId = @lid;
    SELECT COUNT(*) AS DemoRowsLeftAfterDeletes
    FROM (SELECT Id FROM dbo.Categories WHERE Id = @cid UNION ALL SELECT Id FROM dbo.Suppliers WHERE Id = @sid UNION ALL SELECT Id FROM dbo.Locations WHERE Id = @lid) AS x;
ROLLBACK TRANSACTION;
GO

PRINT N'=====================================================================';
PRINT N'7. ERRORS THE APP CAN GET (each one fails on purpose; nothing is written)';
PRINT N'=====================================================================';
GO

PRINT N'>> 50003 not enough stock: OUT 999 of product 1';
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = 1, @LocationId = 2, @AdminId = 1, @ChangeType = 'OUT', @Quantity = 999;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50006 archived product: IN 1 on an archived product';
DECLARE @arch INT = (SELECT TOP (1) ProductId FROM dbo.vw_InventoryOverview WHERE IsActive = 0 ORDER BY ProductId);
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @arch, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50005 invalid input: sp_GetStockFlow @Days = 0 (allowed: 1 to 90)';
BEGIN TRY
    EXEC dbo.sp_GetStockFlow @Days = 0;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50005 invalid input: sp_GetTransactionTotals with a from date after the to date';
BEGIN TRY
    EXEC dbo.sp_GetTransactionTotals @FromDate = '2026-02-01', @ToDate = '2026-01-01';
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50007 history is read-only: UPDATE a ledger row (the INSTEAD OF trigger refuses)';
BEGIN TRY
    UPDATE dbo.StockTransactions SET Notes = N'edited' WHERE Id = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50007 again: DELETE a ledger row';
BEGIN TRY
    DELETE FROM dbo.StockTransactions WHERE Id = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50001 not found: sp_GetProduct returns no row, but sp_ArchiveProduct on an unknown id raises an error';
BEGIN TRY
    EXEC dbo.sp_ArchiveProduct @ProductId = 999999;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50002 duplicate: add a second product with an existing SKU';
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'HT-HAM-016', @Name = N'Another hammer', @UnitPrice = 100, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50004 in use: delete a category that still has products';
BEGIN TRY
    EXEC dbo.sp_DeleteCategory @CategoryId = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50005 invalid input: SKU of the wrong shape';
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TEST-1', @Name = N'Bad sku', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

PRINT N'>> 50005 invalid input: deactivating your own admin account';
BEGIN TRY
    EXEC dbo.sp_SetAdminActive @AdminId = 1, @IsActive = 0, @ActingAdminId = 1;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'   error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH
GO

-- The demo above burned a few identity values and slip numbers inside rolled-back
-- transactions. Put both counters back so the first real movement is the next number in line.
DECLARE @max INT = (SELECT ISNULL(MAX(Id), 0) FROM dbo.StockTransactions);
DECLARE @next INT = (SELECT ISNULL(MAX(CAST(RIGHT(ReferenceNo, 6) AS INT)), 1000) + 1 FROM dbo.StockTransactions);
DECLARE @sql NVARCHAR(500) = N'DBCC CHECKIDENT (''dbo.StockTransactions'', RESEED, ' + CAST(@max AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' DBCC CHECKIDENT (''dbo.Products'', RESEED, ' + CAST((SELECT ISNULL(MAX(Id), 0) FROM dbo.Products) AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' DBCC CHECKIDENT (''dbo.Admins'', RESEED, ' + CAST((SELECT ISNULL(MAX(Id), 0) FROM dbo.Admins) AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' DBCC CHECKIDENT (''dbo.Categories'', RESEED, ' + CAST((SELECT ISNULL(MAX(Id), 0) FROM dbo.Categories) AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' DBCC CHECKIDENT (''dbo.Suppliers'', RESEED, ' + CAST((SELECT ISNULL(MAX(Id), 0) FROM dbo.Suppliers) AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' DBCC CHECKIDENT (''dbo.Locations'', RESEED, ' + CAST((SELECT ISNULL(MAX(Id), 0) FROM dbo.Locations) AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' ALTER SEQUENCE dbo.seq_StockTransactionRef RESTART WITH ' + CAST(@next AS NVARCHAR(12)) + N';';
EXEC (@sql);
PRINT N'Demo finished. Nothing was changed.';
GO
