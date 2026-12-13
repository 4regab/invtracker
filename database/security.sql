/* =====================================================================
   INVENTORY TRACKER  -  database security (least-privilege app login)

   Run AFTER the main script (it needs the database to exist):
     sqlcmd -S localhost -E -C -b -v AppPassword="<strong password>" -i database\security.sql

   Safe to run again. The main script drops the database, which also drops
   the database user and role, so run this script again after every rebuild.
   The password is passed on the command line and is never stored in a file.
   It may contain a single quote ('). It must not contain a double quote (")
   or a line break.

   What it sets up
     login  invtracker_app   server login (SQL authentication, password policy ON)
     user   invtracker_app   database user mapped to that login
     role   app_executor     holds every permission the app needs
   Permissions on the role
     GRANT EXECUTE  on the 33 sp_* stored procedures (listed one by one)
     (no SELECT on the 9 vw_* views either: the app never queries a view,
      the procedures reach them through ownership chaining)
     DENY  SELECT, INSERT, UPDATE, DELETE on the 6 tables
     DENY  UPDATE on the movement slip sequence seq_StockTransactionRef (UPDATE is the right that NEXT VALUE FOR needs)

   Why this works: ownership chaining.
     The views, procedures, tables and the sequence all belong to dbo in the
     same database. When a procedure owned by dbo reads a view, or reads or
     writes a table, owned by dbo, SQL Server checks permission on the
     procedure only, not on the view or table behind it. So the app login can run
     sp_RecordStockMovement (which updates Products, inserts into
     StockTransactions and, through a column DEFAULT, takes the next number
     from the sequence) but cannot run its own SELECT, INSERT, UPDATE or
     DELETE on any table, and cannot draw numbers from the sequence by itself.
     The DENY lines make that explicit. A DENY on a table does not break the
     chain, because the check on the table is skipped inside a view or
     procedure owned by the same owner.
   ===================================================================== */

USE master;
GO

-- ---- Server login -----------------------------------------------------
-- The password reaches this script through the sqlcmd variable. QUOTED_IDENTIFIER OFF
-- lets it sit inside double quotes, so a single quote in the password is harmless here.
-- It is then doubled (REPLACE) before it is placed into the dynamic CREATE / ALTER LOGIN text.
SET QUOTED_IDENTIFIER OFF;
GO
DECLARE @pwd NVARCHAR(128) = "$(AppPassword)";
DECLARE @lit NVARCHAR(300) = N'N''' + REPLACE(@pwd, N'''', N'''''') + N'''';
DECLARE @sql NVARCHAR(1000);

IF SUSER_ID(N'invtracker_app') IS NULL
    SET @sql = N'CREATE LOGIN [invtracker_app] WITH PASSWORD = ' + @lit
             + N', CHECK_POLICY = ON, DEFAULT_DATABASE = [InventoryTrackerDb];';
ELSE
    -- Login already exists: reset the password to the one given now.
    SET @sql = N'ALTER LOGIN [invtracker_app] WITH PASSWORD = ' + @lit + N', CHECK_POLICY = ON;';

EXEC (@sql);
GO
SET QUOTED_IDENTIFIER ON;
GO

USE InventoryTrackerDb;
GO

-- ---- Database user and role -------------------------------------------
IF DATABASE_PRINCIPAL_ID(N'invtracker_app') IS NULL
    CREATE USER [invtracker_app] FOR LOGIN [invtracker_app] WITH DEFAULT_SCHEMA = dbo;
ELSE
    ALTER USER [invtracker_app] WITH LOGIN = [invtracker_app];   -- re-link if the SID changed
GO

IF DATABASE_PRINCIPAL_ID(N'app_executor') IS NULL
    CREATE ROLE [app_executor];
GO

ALTER ROLE [app_executor] ADD MEMBER [invtracker_app];
GO

-- ---- Everything goes through stored procedures (33) -------------------
-- No SELECT is granted on the views: the app never queries a view itself.
GRANT EXECUTE ON dbo.sp_GetAdminForLogin       TO [app_executor];
GRANT EXECUTE ON dbo.sp_RegisterAdmin          TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetAdmins              TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetAdminStatus         TO [app_executor];
GRANT EXECUTE ON dbo.sp_SetAdminActive         TO [app_executor];
GRANT EXECUTE ON dbo.sp_ChangeAdminPassword    TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetProducts            TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetProduct             TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetProductStatusCounts TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddProduct             TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateProduct          TO [app_executor];
GRANT EXECUTE ON dbo.sp_ArchiveProduct         TO [app_executor];
GRANT EXECUTE ON dbo.sp_RestoreProduct         TO [app_executor];
GRANT EXECUTE ON dbo.sp_RecordStockMovement    TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetLowStockAlerts      TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetTransactionHistory  TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetTransactionTotals   TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetRecentMovements     TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetStockValueByCategory TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetStockFlow           TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetDashboardSummary    TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetCategories          TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddCategory            TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateCategory         TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteCategory         TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetSuppliers           TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddSupplier            TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateSupplier         TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteSupplier         TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetLocations           TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddLocation            TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateLocation         TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteLocation         TO [app_executor];
GO

-- ---- No direct table or sequence access (explicit DENY) ---------------
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Admins            TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Categories        TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Suppliers         TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Locations         TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Products          TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.StockTransactions TO [app_executor];
DENY UPDATE ON OBJECT::dbo.seq_StockTransactionRef          TO [app_executor];
GO

/* =====================================================================
   VERIFICATION
   Pretend to be the app user and check what it can and cannot do.
   Expected: direct table, view and sequence access is denied (error 229);
   procedures work, including a write procedure and the four reporting
   procedures added in v3.
   The write test runs inside a transaction that is rolled back.
   ===================================================================== */
SET NOCOUNT ON;

DECLARE @en INT, @rows INT, @pid INT;
DECLARE @d TABLE (TotalActiveProducts INT, TotalStockUnits INT, TotalInventoryValue DECIMAL(18,2),
                  LowStockCount INT, OutOfStockCount INT, MovementsLast7Days INT);
DECLARE @pr TABLE (ProductId INT, SKU NVARCHAR(50), ProductName NVARCHAR(150), Description NVARCHAR(1000), CategoryId INT,
                   CategoryName NVARCHAR(100), SupplierId INT, SupplierName NVARCHAR(150), UnitPrice DECIMAL(12,2),
                   CurrentStock INT, ReorderLevel INT, StockValue DECIMAL(18,2), StockStatus VARCHAR(3), IsActive BIT, CreatedAt DATETIME2(0));
DECLARE @mv TABLE (TransactionId INT, StockBefore INT, StockAfter INT, ReferenceNo VARCHAR(9));
DECLARE @sf TABLE ([Day] DATE, StockIn INT, StockOut INT, AdjustNet INT, Movements INT);
DECLARE @tt TABLE (InUnits INT, InCount INT, OutUnits INT, OutCount INT, AdjustNet INT, AdjustCount INT, Movements INT);
DECLARE @sc TABLE (AllActive INT, InStock INT, Low INT, OutOfStock INT, Archived INT);
DECLARE @as TABLE (AdminId INT, IsActive BIT);

-- Pick a product for the write test (as dbo, before pretending to be the app user).
SELECT TOP (1) @pid = ProductId FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND CurrentStock > 0 ORDER BY ProductId;

EXECUTE AS USER = N'invtracker_app';

-- 1. Direct SELECT on a table must fail.
BEGIN TRY
    DECLARE @x INT;
    SELECT @x = COUNT(*) FROM dbo.Products;
    PRINT N'FAIL: SELECT from dbo.Products was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: SELECT from dbo.Products is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on SELECT from dbo.Products') END;
END CATCH

-- 2. Direct INSERT on a table must fail.
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'ZZ-ZZZ-ZZZ', N'x', 1, 1);
    PRINT N'FAIL: INSERT into dbo.Products was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: INSERT into dbo.Products is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on INSERT into dbo.Products') END;
END CATCH

-- 3. Direct UPDATE on a table must fail.
BEGIN TRY
    UPDATE dbo.Products SET CurrentStock = 999 WHERE Id = -1;
    PRINT N'FAIL: UPDATE on dbo.Products was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: UPDATE on dbo.Products is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on UPDATE of dbo.Products') END;
END CATCH

-- 4. Direct DELETE on a table must fail.
BEGIN TRY
    DELETE FROM dbo.Categories WHERE Id = -1;
    PRINT N'FAIL: DELETE from dbo.Categories was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: DELETE from dbo.Categories is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on DELETE from dbo.Categories') END;
END CATCH

-- 5. The stock ledger table cannot be read directly.
BEGIN TRY
    SELECT @x = COUNT(*) FROM dbo.StockTransactions;
    PRINT N'FAIL: SELECT from dbo.StockTransactions was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: SELECT from dbo.StockTransactions is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on SELECT from dbo.StockTransactions') END;
END CATCH

-- 6. The slip-number sequence cannot be used directly.
BEGIN TRY
    SELECT @x = NEXT VALUE FOR dbo.seq_StockTransactionRef;
    PRINT N'FAIL: NEXT VALUE FOR the slip sequence was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: NEXT VALUE FOR seq_StockTransactionRef is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on NEXT VALUE FOR the slip sequence') END;
END CATCH

-- 7. A view cannot be queried directly either (the app has no SELECT on views).
BEGIN TRY
    SELECT @rows = COUNT(*) FROM dbo.vw_InventoryOverview;
    PRINT N'FAIL: SELECT from vw_InventoryOverview was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: SELECT from vw_InventoryOverview is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on SELECT from vw_InventoryOverview') END;
END CATCH

-- 8. A read procedure works.
BEGIN TRY
    INSERT @pr EXEC dbo.sp_GetProducts @Search = N'ham';
    SELECT @rows = COUNT(*) FROM @pr;
    PRINT CASE WHEN @rows >= 1 THEN CONCAT(N'PASS: EXEC sp_GetProducts works (', @rows, N' row for "ham")')
               ELSE N'FAIL: sp_GetProducts returned no rows' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetProducts error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

BEGIN TRY
    INSERT @d EXEC dbo.sp_GetDashboardSummary;
    SELECT @rows = COUNT(*) FROM @d;
    PRINT CASE WHEN @rows = 1 THEN N'PASS: EXEC sp_GetDashboardSummary works'
               ELSE N'FAIL: sp_GetDashboardSummary did not return one row' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetDashboardSummary error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

-- 8b. The reporting procedures work (they read views through ownership chaining).
BEGIN TRY
    INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 14;
    SELECT @rows = COUNT(*) FROM @sf;
    PRINT CASE WHEN @rows = 14 THEN N'PASS: EXEC sp_GetStockFlow works (14 rows, one per day)'
               ELSE CONCAT(N'FAIL: sp_GetStockFlow returned ', @rows, N' rows') END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetStockFlow error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

BEGIN TRY
    INSERT @tt EXEC dbo.sp_GetTransactionTotals;
    SELECT @rows = Movements FROM @tt;
    PRINT CASE WHEN @rows > 0 THEN CONCAT(N'PASS: EXEC sp_GetTransactionTotals works (', @rows, N' movements)')
               ELSE N'FAIL: sp_GetTransactionTotals returned no movements' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetTransactionTotals error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

BEGIN TRY
    INSERT @sc EXEC dbo.sp_GetProductStatusCounts;
    SELECT @rows = AllActive FROM @sc;
    PRINT CASE WHEN @rows > 0 THEN CONCAT(N'PASS: EXEC sp_GetProductStatusCounts works (', @rows, N' active products)')
               ELSE N'FAIL: sp_GetProductStatusCounts returned no products' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetProductStatusCounts error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

BEGIN TRY
    INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = 1;
    SELECT @rows = COUNT(*) FROM @as;
    PRINT CASE WHEN @rows = 1 THEN N'PASS: EXEC sp_GetAdminStatus works (one row for admin 1)'
               ELSE N'FAIL: sp_GetAdminStatus did not return one row' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetAdminStatus error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

-- 9. A write procedure works (it updates Products, inserts into StockTransactions and uses the
--    sequence through the column DEFAULT, all through ownership chaining). Rolled back at once.
BEGIN TRY
    BEGIN TRANSACTION;
    INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1,
                                               @ChangeType = 'IN', @Quantity = 1, @Notes = N'security.sql proof (rolled back)';
    ROLLBACK TRANSACTION;
    SELECT @rows = COUNT(*) FROM @mv WHERE ReferenceNo LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]';
    PRINT CASE WHEN @rows = 1 THEN N'PASS: EXEC sp_RecordStockMovement works for the app user (write + sequence, rolled back)'
               ELSE N'FAIL: sp_RecordStockMovement did not return a slip number' END;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    PRINT CONCAT(N'FAIL: EXEC sp_RecordStockMovement error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

REVERT;
GO

-- The proof above used one ledger Id and one slip number before it was rolled back.
-- Put both counters back so the first real movement is the next number in line.
DECLARE @max INT = (SELECT ISNULL(MAX(Id), 0) FROM dbo.StockTransactions);
DECLARE @next INT = (SELECT ISNULL(MAX(CAST(RIGHT(ReferenceNo, 6) AS INT)), 1000) + 1 FROM dbo.StockTransactions);
DECLARE @sql NVARCHAR(300) = N'DBCC CHECKIDENT (''dbo.StockTransactions'', RESEED, ' + CAST(@max AS NVARCHAR(12)) + N') WITH NO_INFOMSGS;'
                           + N' ALTER SEQUENCE dbo.seq_StockTransactionRef RESTART WITH ' + CAST(@next AS NVARCHAR(12)) + N';';
EXEC (@sql);
GO

PRINT N'Security set up for invtracker_app.';
GO
