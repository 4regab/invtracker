/* =====================================================================
   INVENTORY TRACKER  -  database security (least-privilege app login)

   Run AFTER the main script (it needs the database to exist):
     sqlcmd -S localhost -E -C -b -v AppPassword="<strong password>" -i database\security.sql

   Safe to run again. The main script drops the database, which also drops
   the database user and role, so run this script again after every rebuild.
   The password is passed on the command line and is never stored in a file.

   What it sets up
     login  invtracker_app   server login (SQL authentication, password policy ON)
     user   invtracker_app   database user mapped to that login
     role   app_executor     holds every permission the app needs
   Permissions on the role
     GRANT SELECT   on the 7 vw_* views
     GRANT EXECUTE  on the 17 sp_* stored procedures
     DENY  SELECT, INSERT, UPDATE, DELETE on the 6 tables

   Why this works: ownership chaining.
     The views, procedures and tables all belong to dbo in the same
     database. When a view or procedure owned by dbo reads or writes a
     table owned by dbo, SQL Server checks permission on the view or
     procedure only, not on the table. So the app login can run
     sp_RecordStockMovement (which updates Products and inserts into
     StockTransactions) but cannot run its own SELECT, INSERT, UPDATE or
     DELETE on any table. The DENY lines make that explicit. A DENY on a
     table does not break the chain, because the check on the table is
     skipped inside a view or procedure owned by the same owner.
   ===================================================================== */

USE master;
GO

-- ---- Server login -----------------------------------------------------
IF SUSER_ID(N'invtracker_app') IS NULL
    CREATE LOGIN [invtracker_app]
        WITH PASSWORD = N'$(AppPassword)',
             CHECK_POLICY = ON,
             DEFAULT_DATABASE = [InventoryTrackerDb];
ELSE
    -- Login already exists: reset the password to the one given now.
    ALTER LOGIN [invtracker_app] WITH PASSWORD = N'$(AppPassword)', CHECK_POLICY = ON;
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

-- ---- Read access: views only ------------------------------------------
GRANT SELECT ON dbo.vw_InventoryOverview  TO [app_executor];
GRANT SELECT ON dbo.vw_LowStockAlerts     TO [app_executor];
GRANT SELECT ON dbo.vw_TransactionHistory TO [app_executor];
GRANT SELECT ON dbo.vw_CategoryList       TO [app_executor];
GRANT SELECT ON dbo.vw_SupplierList       TO [app_executor];
GRANT SELECT ON dbo.vw_LocationList       TO [app_executor];
GRANT SELECT ON dbo.vw_AdminList          TO [app_executor];
GO

-- ---- Write access: stored procedures only -----------------------------
GRANT EXECUTE ON dbo.sp_RegisterAdmin        TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetAdminForLogin     TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddProduct           TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateProduct        TO [app_executor];
GRANT EXECUTE ON dbo.sp_ArchiveProduct       TO [app_executor];
GRANT EXECUTE ON dbo.sp_RestoreProduct       TO [app_executor];
GRANT EXECUTE ON dbo.sp_RecordStockMovement  TO [app_executor];
GRANT EXECUTE ON dbo.sp_GetDashboardSummary  TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddCategory          TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateCategory       TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteCategory       TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddSupplier          TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateSupplier       TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteSupplier       TO [app_executor];
GRANT EXECUTE ON dbo.sp_AddLocation          TO [app_executor];
GRANT EXECUTE ON dbo.sp_UpdateLocation       TO [app_executor];
GRANT EXECUTE ON dbo.sp_DeleteLocation       TO [app_executor];
GO

-- ---- No direct table access (explicit DENY) ---------------------------
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Admins            TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Categories        TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Suppliers         TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Locations         TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.Products          TO [app_executor];
DENY SELECT, INSERT, UPDATE, DELETE ON dbo.StockTransactions TO [app_executor];
GO

/* =====================================================================
   VERIFICATION
   Pretend to be the app user and check what it can and cannot do.
   Expected: table access is denied (error 229), views and procs work.
   ===================================================================== */
SET NOCOUNT ON;

DECLARE @en INT, @rows INT;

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

-- 2. Direct write on a table must fail.
BEGIN TRY
    DELETE FROM dbo.Categories WHERE Id = -1;
    PRINT N'FAIL: DELETE from dbo.Categories was allowed';
END TRY
BEGIN CATCH
    SET @en = ERROR_NUMBER();
    PRINT CASE WHEN @en = 229 THEN N'PASS: DELETE from dbo.Categories is denied (error 229)'
               ELSE CONCAT(N'FAIL: unexpected error ', @en, N' on DELETE from dbo.Categories') END;
END CATCH

-- 3. A view works (ownership chaining reaches the tables behind it).
BEGIN TRY
    SELECT @rows = COUNT(*) FROM dbo.vw_InventoryOverview;
    PRINT CASE WHEN @rows > 0 THEN CONCAT(N'PASS: SELECT from vw_InventoryOverview works (', @rows, N' rows)')
               ELSE N'FAIL: vw_InventoryOverview returned no rows' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: SELECT from vw_InventoryOverview error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

-- 4. A stored procedure works.
BEGIN TRY
    DECLARE @d TABLE (TotalActiveProducts INT, TotalStockUnits INT, TotalInventoryValue DECIMAL(14,2),
                      LowStockCount INT, OutOfStockCount INT, MovementsLast7Days INT);
    INSERT @d EXEC dbo.sp_GetDashboardSummary;
    SELECT @rows = COUNT(*) FROM @d;
    PRINT CASE WHEN @rows = 1 THEN N'PASS: EXEC sp_GetDashboardSummary works'
               ELSE N'FAIL: sp_GetDashboardSummary did not return one row' END;
END TRY
BEGIN CATCH
    PRINT CONCAT(N'FAIL: EXEC sp_GetDashboardSummary error ', ERROR_NUMBER(), N': ', ERROR_MESSAGE());
END CATCH

REVERT;
GO

PRINT N'Security set up for invtracker_app.';
GO
