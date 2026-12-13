/* =====================================================================
   INVENTORY TRACKER  -  database tests

   Run AFTER the main script:
     sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\tests.sql

   Output is a list of PASS / FAIL lines and a summary.
   The seed data is left unchanged:
     Part A  tests that must FAIL on purpose (bad data, business errors).
             They run outside any transaction. A failing stored procedure
             rolls back its own transaction, so they change nothing.
     Part B  tests that WRITE data. They run inside one outer transaction
             that is ROLLED BACK at the end.
   Results are kept in a table variable (not touched by ROLLBACK) and
   printed at the end.
   ===================================================================== */
USE InventoryTrackerDb;
SET NOCOUNT ON;
SET XACT_ABORT OFF;   -- so a rejected INSERT does not doom the Part B transaction

DECLARE @R TABLE (Id INT IDENTITY(1,1), Name NVARCHAR(300), Ok BIT);
DECLARE @n  NVARCHAR(300);
DECLARE @en INT;
DECLARE @em NVARCHAR(2048);

-- Snapshot of the seed so we can prove nothing changed.
DECLARE @sAdmins INT, @sCats INT, @sSups INT, @sLocs INT, @sProds INT, @sTx INT, @sStock BIGINT;
SELECT @sAdmins = COUNT(*) FROM dbo.Admins;
SELECT @sCats   = COUNT(*) FROM dbo.Categories;
SELECT @sSups   = COUNT(*) FROM dbo.Suppliers;
SELECT @sLocs   = COUNT(*) FROM dbo.Locations;
SELECT @sProds  = COUNT(*) FROM dbo.Products;
SELECT @sTx     = COUNT(*) FROM dbo.StockTransactions;
SELECT @sStock  = SUM(CAST(CurrentStock AS BIGINT)) FROM dbo.Products;

DECLARE @pid INT, @stk INT, @arch INT, @archStock INT, @cnt INT, @cnt2 INT;

/* =====================================================================
   PART A - tests outside a transaction (nothing is written)
   ===================================================================== */

-- ---- A1 seed data shape ------------------------------------------------
SELECT @cnt = COUNT(*) FROM dbo.Products;
SET @n = N'Seed: 40 products'; INSERT @R VALUES (@n, CASE WHEN @cnt = 40 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.StockTransactions;
SET @n = N'Seed: about 150 stock transactions'; INSERT @R VALUES (@n, CASE WHEN @cnt BETWEEN 140 AND 160 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW';
SET @n = N'Seed: about 6 LOW products'; INSERT @R VALUES (@n, CASE WHEN @cnt BETWEEN 5 AND 7 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.vw_InventoryOverview WHERE StockStatus = 'OUT';
SET @n = N'Seed: exactly 2 OUT-of-stock products'; INSERT @R VALUES (@n, CASE WHEN @cnt = 2 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.Products WHERE IsActive = 0;
SET @n = N'Seed: 1-2 archived products'; INSERT @R VALUES (@n, CASE WHEN @cnt BETWEEN 1 AND 2 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.StockTransactions WHERE CreatedAt >= DATEADD(DAY, -7, GETDATE());
SET @n = N'Seed: movements exist in the last 7 days'; INSERT @R VALUES (@n, CASE WHEN @cnt > 0 THEN 1 ELSE 0 END);

-- ---- A2 stock math over all seed rows ---------------------------------
SELECT @cnt = COUNT(*)
FROM  (SELECT StockBefore,
              LAG(StockAfter) OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS PrevAfter
       FROM   dbo.StockTransactions) AS x
WHERE  x.PrevAfter IS NOT NULL AND x.StockBefore <> x.PrevAfter;
SET @n = N'Seed math: zero broken chains (StockBefore = previous StockAfter)'; INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*)
FROM  (SELECT StockBefore,
              ROW_NUMBER() OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS rn
       FROM   dbo.StockTransactions) AS x
WHERE  x.rn = 1 AND x.StockBefore <> 0;
SET @n = N'Seed math: every product starts its ledger at 0'; INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*)
FROM   dbo.Products AS p
JOIN  (SELECT ProductId, StockAfter,
              ROW_NUMBER() OVER (PARTITION BY ProductId ORDER BY CreatedAt DESC, Id DESC) AS rn
       FROM   dbo.StockTransactions) AS t ON t.ProductId = p.Id AND t.rn = 1
WHERE  p.CurrentStock <> t.StockAfter;
SET @n = N'Seed math: CurrentStock = StockAfter of each last transaction'; INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.StockTransactions
WHERE (ChangeType = 'IN'  AND StockAfter <> StockBefore + QuantityChanged)
   OR (ChangeType = 'OUT' AND StockAfter <> StockBefore - QuantityChanged)
   OR (ChangeType = 'ADJUSTMENT' AND ABS(StockAfter - StockBefore) <> QuantityChanged);
SET @n = N'Seed math: every row adds up on its own'; INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

-- ---- A3 login lookup ---------------------------------------------------
DECLARE @adm TABLE (Id INT, FullName NVARCHAR(100), Email NVARCHAR(255), PasswordHash NVARCHAR(255));
INSERT @adm EXEC dbo.sp_GetAdminForLogin @Email = N'admin@invtracker.local';
SELECT @cnt = COUNT(*) FROM @adm;
SET @n = N'sp_GetAdminForLogin returns 1 row for admin@invtracker.local'; INSERT @R VALUES (@n, CASE WHEN @cnt = 1 THEN 1 ELSE 0 END);

DELETE @adm;
INSERT @adm EXEC dbo.sp_GetAdminForLogin @Email = N'nobody@invtracker.local';
SELECT @cnt = COUNT(*) FROM @adm;
SET @n = N'sp_GetAdminForLogin returns 0 rows for an unknown email'; INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

-- ---- A4 procedure business errors (each must fail and change nothing) -
SELECT TOP (1) @pid = ProductId, @stk = CurrentStock
FROM   dbo.vw_InventoryOverview WHERE IsActive = 1 AND CurrentStock > 0 ORDER BY ProductId;
SELECT TOP (1) @arch = ProductId, @archStock = CurrentStock
FROM   dbo.vw_InventoryOverview WHERE IsActive = 0 ORDER BY ProductId;
SELECT @cnt = COUNT(*) FROM dbo.StockTransactions;
DECLARE @over INT = @stk + 1;

-- OUT more than we have: 50003, message names what is available
SET @n = N'sp_RecordStockMovement OUT over stock raises 50003 and names the available quantity';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'OUT', @Quantity = @over;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
DECLARE @pat NVARCHAR(100) = CONCAT(N'%Only ', @stk, N' unit%');
INSERT @R VALUES (@n, CASE WHEN @en = 50003 AND @em LIKE @pat THEN 1 ELSE 0 END);

SET @n = N'OUT over stock leaves CurrentStock unchanged and writes no transaction';
SELECT @cnt2 = CurrentStock FROM dbo.Products WHERE Id = @pid;
INSERT @R VALUES (@n, CASE WHEN @cnt2 = @stk AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @cnt THEN 1 ELSE 0 END);

-- archived product: 50006
SET @n = N'sp_RecordStockMovement on an archived product raises 50006';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @arch, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50006 THEN 1 ELSE 0 END);

SET @n = N'Archived product stock is unchanged after the rejected movement';
SELECT @cnt2 = CurrentStock FROM dbo.Products WHERE Id = @arch;
INSERT @R VALUES (@n, CASE WHEN @cnt2 = @archStock THEN 1 ELSE 0 END);

-- ADJUSTMENT equal to current stock: 50005
SET @n = N'ADJUSTMENT with counted stock equal to current stock raises 50005';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = @stk;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'IN with quantity 0 raises 50005';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'Unknown change type raises 50005';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'SWAP', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'Unknown product raises 50001';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = 999999, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'Unknown location raises 50001';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 999999, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

-- delete in-use rows: 50004
SET @n = N'sp_DeleteCategory on a category with products raises 50004';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteCategory @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = 1) THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteSupplier on a supplier with products raises 50004';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteSupplier @SupplierId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = 1) THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteLocation on a location with transactions raises 50004';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteLocation @LocationId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = 1) THEN 1 ELSE 0 END);

-- duplicates: 50002
SET @n = N'sp_AddProduct with an existing SKU raises 50002';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'  hw-ham-016 ', @Name = N'Duplicate hammer', @UnitPrice = 100, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with an existing name raises 50002';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddCategory @Name = N'Hand Tools';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with an existing email raises 50002';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RegisterAdmin @FullName = N'Copy Cat', @Email = N'admin@invtracker.local', @PasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

-- invalid input / not found
SET @n = N'sp_AddProduct with a blank SKU raises 50005';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'   ', @Name = N'No sku', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with an unknown category raises 50001';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'T-NOCAT', @Name = N'No category', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock but a bad location raises 50001 and adds no product (all-or-nothing)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'T-ATOMIC', @Name = N'Atomic test', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1,
                           @InitialStock = 5, @LocationId = 999999, @AdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 AND NOT EXISTS (SELECT 1 FROM dbo.Products WHERE SKU = N'T-ATOMIC') THEN 1 ELSE 0 END);

SET @n = N'sp_ArchiveProduct with an unknown id raises 50001';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_ArchiveProduct @ProductId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

-- Part A must not have changed anything.
SET @n = N'Part A left row counts and total stock unchanged';
INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products) = @sProds
                            AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx
                            AND (SELECT COUNT(*) FROM dbo.Categories) = @sCats
                            AND (SELECT COUNT(*) FROM dbo.Admins) = @sAdmins
                            AND (SELECT SUM(CAST(CurrentStock AS BIGINT)) FROM dbo.Products) = @sStock THEN 1 ELSE 0 END);

-- ---- A-trigger: the stock ledger is append-only ------------------------
SET @n = N'Trigger: UPDATE on StockTransactions fails with 50007';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    UPDATE dbo.StockTransactions SET Notes = N'tampered' WHERE Id = (SELECT MIN(Id) FROM dbo.StockTransactions);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50007 AND @em LIKE N'Stock history cannot be edited or deleted%' THEN 1 ELSE 0 END);

SET @n = N'Trigger: DELETE on StockTransactions fails with 50007';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.StockTransactions WHERE Id = (SELECT MIN(Id) FROM dbo.StockTransactions);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50007 THEN 1 ELSE 0 END);

SET @n = N'Trigger: the blocked UPDATE and DELETE changed nothing';
SELECT @cnt = COUNT(*) FROM dbo.StockTransactions;
INSERT @R VALUES (@n, CASE WHEN @cnt = @sTx AND NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE Notes = N'tampered') THEN 1 ELSE 0 END);
/* =====================================================================
   PART B - tests that write data (inside one transaction, rolled back)
   ===================================================================== */
BEGIN TRANSACTION;

-- ---- B1 CHECK constraints reject bad data -----------------------------
SET @n = N'CHECK: negative UnitPrice is rejected (CK_Products_UnitPrice)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'T-NEGPRICE', N'x', -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_UnitPrice%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative CurrentStock is rejected (CK_Products_CurrentStock)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CurrentStock, CategoryId) VALUES (N'T-NEGSTOCK', N'x', 1, -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_CurrentStock%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative ReorderLevel is rejected (CK_Products_ReorderLevel)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, ReorderLevel, CategoryId) VALUES (N'T-NEGREORDER', N'x', 1, -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_ReorderLevel%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank SKU is rejected (CK_Products_SKU_NotBlank)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'   ', N'x', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_SKU_NotBlank%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: QuantityChanged = 0 is rejected (CK_StockTransactions_Quantity)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter)
    VALUES (1, 1, 1, 'IN', 0, 5, 5);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_Quantity%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: bad ChangeType is rejected (CK_StockTransactions_ChangeType)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter)
    VALUES (1, 1, 1, 'SWAP', 1, 5, 6);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative StockBefore is rejected (CK_StockTransactions_StockNotNegative)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter)
    VALUES (1, 1, 1, 'IN', 1, -1, 0);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockNotNegative%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: wrong stock arithmetic is rejected (CK_StockTransactions_StockMath)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter)
    VALUES (1, 1, 1, 'IN', 5, 10, 12);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockMath%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: bad admin email is rejected (CK_Admins_Email_Format)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'not-an-email', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email_Format%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: bad supplier email is rejected (CK_Suppliers_Email_Format)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Email) VALUES (N'T-Bad Email Supplier', N'nope');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Email_Format%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank category name is rejected (CK_Categories_Name_NotBlank)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Categories (Name) VALUES (N'   ');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Categories_Name_NotBlank%' THEN 1 ELSE 0 END);

-- ---- B2 UNIQUE constraints --------------------------------------------
SET @n = N'UNIQUE: duplicate SKU is rejected (UQ_Products_SKU)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'HW-HAM-016', N'Dup', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate admin email is rejected (UQ_Admins_Email)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Dup', N'admin@invtracker.local', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate category name is rejected (UQ_Categories_Name)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Categories (Name) VALUES (N'Plumbing');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Categories_Name%' THEN 1 ELSE 0 END);

-- ---- B3 FOREIGN KEY constraints ---------------------------------------
SET @n = N'FOREIGN KEY: product with a missing category is rejected (FK_Products_Categories)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'T-NOCATEGORY', N'x', 1, 999999);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Categories%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: product with a missing supplier is rejected (FK_Products_Suppliers)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId, SupplierId) VALUES (N'T-NOSUPPLIER', N'x', 1, 1, 999999);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Suppliers%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: transaction with a missing product is rejected (FK_StockTransactions_Products)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter)
    VALUES (999999, 1, 1, 'IN', 1, 0, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_StockTransactions_Products%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: deleting a category that products use is blocked (NO ACTION)';
SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.Categories WHERE Id = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Categories%' THEN 1 ELSE 0 END);

-- ---- B4 DEFAULT constraints -------------------------------------------
INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'T-DEFAULTS', N'Default test', 10, 1);
DECLARE @dStock INT, @dReorder INT, @dActive BIT, @dCreated DATETIME2(0);
SELECT @dStock = CurrentStock, @dReorder = ReorderLevel, @dActive = IsActive, @dCreated = CreatedAt
FROM   dbo.Products WHERE SKU = N'T-DEFAULTS';
SET @n = N'DEFAULT: CurrentStock = 0';  INSERT @R VALUES (@n, CASE WHEN @dStock = 0 THEN 1 ELSE 0 END);
SET @n = N'DEFAULT: ReorderLevel = 5';  INSERT @R VALUES (@n, CASE WHEN @dReorder = 5 THEN 1 ELSE 0 END);
SET @n = N'DEFAULT: IsActive = 1';      INSERT @R VALUES (@n, CASE WHEN @dActive = 1 THEN 1 ELSE 0 END);
SET @n = N'DEFAULT: CreatedAt = now';   INSERT @R VALUES (@n, CASE WHEN ABS(DATEDIFF(SECOND, @dCreated, GETDATE())) < 60 THEN 1 ELSE 0 END);

INSERT INTO dbo.Categories (Name) VALUES (N'T-Default category');
SET @n = N'DEFAULT: Categories.CreatedAt = now';
INSERT @R VALUES (@n, CASE WHEN (SELECT ABS(DATEDIFF(SECOND, CreatedAt, GETDATE())) FROM dbo.Categories WHERE Name = N'T-Default category') < 60 THEN 1 ELSE 0 END);

-- ---- B5 sp_AddProduct with opening stock -------------------------------
DECLARE @ids TABLE (Id INT);
DECLARE @newPid INT;
INSERT @ids EXEC dbo.sp_AddProduct @SKU = N'  T-PROC-001  ', @Name = N'  Proc test product ', @Description = N'   ',
                                   @UnitPrice = 100.50, @ReorderLevel = 5, @CategoryId = 1, @SupplierId = 1,
                                   @InitialStock = 10, @LocationId = 1, @AdminId = 1;
SELECT TOP (1) @newPid = Id FROM @ids;

SET @n = N'sp_AddProduct trims inputs, turns blank description into NULL, sets opening stock 10';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Products WHERE Id = @newPid AND SKU = N'T-PROC-001'
                                        AND Name = N'Proc test product' AND Description IS NULL AND CurrentStock = 10) THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock writes one IN "Opening stock" row (0 -> 10)';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.StockTransactions
                                        WHERE ProductId = @newPid AND ChangeType = 'IN' AND QuantityChanged = 10
                                          AND StockBefore = 0 AND StockAfter = 10 AND Notes = N'Opening stock')
                            AND (SELECT COUNT(*) FROM dbo.StockTransactions WHERE ProductId = @newPid) = 1 THEN 1 ELSE 0 END);

-- ---- B6 sp_RecordStockMovement success paths ---------------------------
DECLARE @mv TABLE (TransactionId INT, StockBefore INT, StockAfter INT);
DECLARE @mvB INT, @mvA INT, @curr INT;

INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 1, @ChangeType = 'in', @Quantity = 5, @Notes = N'  Supplier delivery PO-TEST ';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;
SET @n = N'IN 5: stock 10 -> 15, result row and product agree';
INSERT @R VALUES (@n, CASE WHEN @mvB = 10 AND @mvA = 15 AND @curr = 15 THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 2, @ChangeType = 'OUT', @Quantity = 4, @Notes = N'Walk-in sale';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;
SET @n = N'OUT 4: stock 15 -> 11';
INSERT @R VALUES (@n, CASE WHEN @mvB = 15 AND @mvA = 11 AND @curr = 11 THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 3, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = 7, @Notes = N'Cycle count fix';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;
SET @n = N'ADJUSTMENT down: counted 7, stock 11 -> 7, QuantityChanged 4, SignedQuantity -4';
INSERT @R VALUES (@n, CASE WHEN @mvB = 11 AND @mvA = 7 AND @curr = 7
                            AND EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory h
                                        WHERE h.TransactionId = (SELECT TOP (1) TransactionId FROM @mv)
                                          AND h.QuantityChanged = 4 AND h.SignedQuantity = -4 AND h.ChangeType = 'ADJUSTMENT') THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 3, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = 9;
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;
SET @n = N'ADJUSTMENT up: counted 9, stock 7 -> 9, QuantityChanged 2, SignedQuantity +2';
INSERT @R VALUES (@n, CASE WHEN @mvB = 7 AND @mvA = 9 AND @curr = 9
                            AND EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory h
                                        WHERE h.TransactionId = (SELECT TOP (1) TransactionId FROM @mv)
                                          AND h.QuantityChanged = 2 AND h.SignedQuantity = 2) THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 1, @ChangeType = 'OUT', @Quantity = 9;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;
SET @n = N'OUT of exactly all stock is allowed (9 -> 0) and the view shows OUT';
INSERT @R VALUES (@n, CASE WHEN @curr = 0 AND EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview WHERE ProductId = @newPid AND StockStatus = 'OUT') THEN 1 ELSE 0 END);

SET @n = N'vw_LowStockAlerts lists the empty product with ShortBy = ReorderLevel (5) and supplier contact';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts
                                        WHERE ProductId = @newPid AND StockStatus = 'OUT' AND ShortBy = 5 AND SupplierContact IS NOT NULL) THEN 1 ELSE 0 END);

SET @n = N'Trigger: INSERT through sp_RecordStockMovement still works (opening stock + 5 movements = 6 new rows)';
INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx + 6 THEN 1 ELSE 0 END);
-- ---- B7 update / archive / restore -------------------------------------
EXEC dbo.sp_UpdateProduct @ProductId = @newPid, @SKU = N'T-PROC-001', @Name = N'Proc test renamed', @Description = N'Edited',
                          @UnitPrice = 120.00, @ReorderLevel = 3, @CategoryId = 2, @SupplierId = NULL;
SET @n = N'sp_UpdateProduct changes details but never the stock';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Products WHERE Id = @newPid AND Name = N'Proc test renamed' AND UnitPrice = 120.00
                                        AND ReorderLevel = 3 AND CategoryId = 2 AND SupplierId IS NULL AND CurrentStock = 0) THEN 1 ELSE 0 END);

EXEC dbo.sp_ArchiveProduct @ProductId = @newPid;
SET @n = N'sp_ArchiveProduct hides the product from vw_LowStockAlerts but keeps it in vw_InventoryOverview';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @newPid)
                            AND EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview WHERE ProductId = @newPid AND IsActive = 0) THEN 1 ELSE 0 END);

EXEC dbo.sp_RestoreProduct @ProductId = @newPid;
SET @n = N'sp_RestoreProduct makes it active again (back in vw_LowStockAlerts)';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @newPid) THEN 1 ELSE 0 END);

-- ---- B8 admin / category / supplier / location CRUD --------------------
DELETE @ids;
INSERT @ids EXEC dbo.sp_RegisterAdmin @FullName = N'  Test Admin ', @Email = N'  test.admin@invtracker.local ', @PasswordHash = N'hash-value';
SET @n = N'sp_RegisterAdmin adds an admin; vw_AdminList shows it without any hash column';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_AdminList WHERE Email = N'test.admin@invtracker.local' AND FullName = N'Test Admin')
                            AND COL_LENGTH('dbo.vw_AdminList', 'PasswordHash') IS NULL THEN 1 ELSE 0 END);

DECLARE @cid INT, @sid INT, @lid INT;
DELETE @ids; INSERT @ids EXEC dbo.sp_AddCategory @Name = N' T-Cat ', @Description = N'temp';
SELECT TOP (1) @cid = Id FROM @ids;
EXEC dbo.sp_UpdateCategory @CategoryId = @cid, @Name = N'T-Cat renamed', @Description = NULL;
SET @n = N'Category add + update works (name trimmed, blank description NULL)';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @cid AND Name = N'T-Cat renamed' AND Description IS NULL) THEN 1 ELSE 0 END);
EXEC dbo.sp_DeleteCategory @CategoryId = @cid;
SET @n = N'sp_DeleteCategory removes an unused category';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @cid) THEN 1 ELSE 0 END);

DELETE @ids; INSERT @ids EXEC dbo.sp_AddSupplier @Name = N'T-Supplier', @ContactPerson = N'Test Person', @Email = N'test@supplier.ph', @Phone = N'+63 900 000 0000';
SELECT TOP (1) @sid = Id FROM @ids;
EXEC dbo.sp_UpdateSupplier @SupplierId = @sid, @Name = N'T-Supplier 2', @ContactPerson = NULL, @Email = NULL, @Phone = NULL;
SET @n = N'Supplier add + update works';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @sid AND Name = N'T-Supplier 2' AND Email IS NULL) THEN 1 ELSE 0 END);
EXEC dbo.sp_DeleteSupplier @SupplierId = @sid;
SET @n = N'sp_DeleteSupplier removes an unused supplier';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @sid) THEN 1 ELSE 0 END);

DELETE @ids; INSERT @ids EXEC dbo.sp_AddLocation @Name = N'T-Location', @Section = N'Temp';
SELECT TOP (1) @lid = Id FROM @ids;
EXEC dbo.sp_UpdateLocation @LocationId = @lid, @Name = N'T-Location 2', @Section = NULL;
SET @n = N'Location add + update works';
INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @lid AND Name = N'T-Location 2' AND Section IS NULL) THEN 1 ELSE 0 END);
EXEC dbo.sp_DeleteLocation @LocationId = @lid;
SET @n = N'sp_DeleteLocation removes an unused location';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @lid) THEN 1 ELSE 0 END);

-- ---- B9 views vs direct queries ----------------------------------------
SELECT @cnt = COUNT(*) FROM dbo.vw_LowStockAlerts;
SELECT @cnt2 = COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock <= ReorderLevel;
SET @n = N'vw_LowStockAlerts count = active products with stock <= reorder level';
INSERT @R VALUES (@n, CASE WHEN @cnt = @cnt2 THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.vw_InventoryOverview;
SELECT @cnt2 = COUNT(*) FROM dbo.Products;
SET @n = N'vw_InventoryOverview has one row per product (archived included)';
INSERT @R VALUES (@n, CASE WHEN @cnt = @cnt2 THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview StockValue total = SUM(UnitPrice * CurrentStock)';
INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockValue) FROM dbo.vw_InventoryOverview) = (SELECT SUM(UnitPrice * CurrentStock) FROM dbo.Products) THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview StockStatus matches the rule (OUT = 0, LOW <= reorder, else OK)';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview
                                            WHERE StockStatus <> CASE WHEN CurrentStock = 0 THEN 'OUT'
                                                                      WHEN CurrentStock <= ReorderLevel THEN 'LOW' ELSE 'OK' END) THEN 1 ELSE 0 END);

SELECT @cnt = COUNT(*) FROM dbo.vw_TransactionHistory;
SELECT @cnt2 = COUNT(*) FROM dbo.StockTransactions;
SET @n = N'vw_TransactionHistory has one row per transaction';
INSERT @R VALUES (@n, CASE WHEN @cnt = @cnt2 THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory SignedQuantity total = SUM(StockAfter - StockBefore)';
INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(SignedQuantity) FROM dbo.vw_TransactionHistory) = (SELECT SUM(StockAfter - StockBefore) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory total SignedQuantity per product = CurrentStock';
INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products p
                                            WHERE p.CurrentStock <> (SELECT SUM(h.SignedQuantity) FROM dbo.vw_TransactionHistory h WHERE h.ProductId = p.Id)) THEN 1 ELSE 0 END);

SET @n = N'vw_CategoryList ProductCount total = active products';
INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(ProductCount) FROM dbo.vw_CategoryList) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'vw_SupplierList ProductCount total = active products that have a supplier';
INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(ProductCount) FROM dbo.vw_SupplierList) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND SupplierId IS NOT NULL) THEN 1 ELSE 0 END);

SET @n = N'vw_LocationList TransactionCount total = all transactions';
INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(TransactionCount) FROM dbo.vw_LocationList) = (SELECT COUNT(*) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

-- ---- B10 dashboard summary vs direct sums ------------------------------
DECLARE @d TABLE (TotalActiveProducts INT, TotalStockUnits INT, TotalInventoryValue DECIMAL(14,2),
                  LowStockCount INT, OutOfStockCount INT, MovementsLast7Days INT);
INSERT @d EXEC dbo.sp_GetDashboardSummary;

SET @n = N'sp_GetDashboardSummary returns exactly one row';
INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @d) = 1 THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalActiveProducts = COUNT of active products';
INSERT @R VALUES (@n, CASE WHEN (SELECT TotalActiveProducts FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalStockUnits = SUM(CurrentStock) of active products';
INSERT @R VALUES (@n, CASE WHEN (SELECT TotalStockUnits FROM @d) = (SELECT SUM(CurrentStock) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalInventoryValue = SUM(UnitPrice * CurrentStock) of active products';
INSERT @R VALUES (@n, CASE WHEN (SELECT TotalInventoryValue FROM @d) = (SELECT SUM(UnitPrice * CurrentStock) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard LowStockCount = active products with stock <= reorder level (LOW + OUT)';
INSERT @R VALUES (@n, CASE WHEN (SELECT LowStockCount FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock <= ReorderLevel) THEN 1 ELSE 0 END);

SET @n = N'Dashboard OutOfStockCount = active products with stock 0';
INSERT @R VALUES (@n, CASE WHEN (SELECT OutOfStockCount FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock = 0) THEN 1 ELSE 0 END);

SET @n = N'Dashboard MovementsLast7Days = transactions in the last 7 days';
INSERT @R VALUES (@n, CASE WHEN (SELECT MovementsLast7Days FROM @d) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CreatedAt >= DATEADD(DAY, -7, GETDATE())) THEN 1 ELSE 0 END);

-- ---- B11 stock math again, now including rows written by the procs -----
SELECT @cnt = COUNT(*)
FROM  (SELECT StockBefore,
              LAG(StockAfter) OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS PrevAfter
       FROM   dbo.StockTransactions) AS x
WHERE  x.PrevAfter IS NOT NULL AND x.StockBefore <> x.PrevAfter;
SET @n = N'After proc writes: still zero broken stock chains';
INSERT @R VALUES (@n, CASE WHEN @cnt = 0 THEN 1 ELSE 0 END);

-- ---- Undo everything written in Part B ---------------------------------
ROLLBACK TRANSACTION;

SET @n = N'ROLLBACK left no open transaction';
INSERT @R VALUES (@n, CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END);

SET @n = N'Seed data unchanged after the test run (row counts and total stock)';
INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Admins) = @sAdmins
                            AND (SELECT COUNT(*) FROM dbo.Categories) = @sCats
                            AND (SELECT COUNT(*) FROM dbo.Suppliers) = @sSups
                            AND (SELECT COUNT(*) FROM dbo.Locations) = @sLocs
                            AND (SELECT COUNT(*) FROM dbo.Products) = @sProds
                            AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx
                            AND (SELECT SUM(CAST(CurrentStock AS BIGINT)) FROM dbo.Products) = @sStock THEN 1 ELSE 0 END);

/* =====================================================================
   REPORT
   ===================================================================== */
DECLARE @line NVARCHAR(400), @ok BIT, @pass INT = 0, @fail INT = 0;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Name, Ok FROM @R ORDER BY Id;
OPEN c;
FETCH NEXT FROM c INTO @line, @ok;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF @ok = 1
    BEGIN
        PRINT N'PASS: ' + @line;
        SET @pass += 1;
    END
    ELSE
    BEGIN
        PRINT N'FAIL: ' + @line;
        SET @fail += 1;
    END
    FETCH NEXT FROM c INTO @line, @ok;
END
CLOSE c;
DEALLOCATE c;

PRINT N'';
PRINT CONCAT(N'SUMMARY: ', @pass, N' passed, ', @fail, N' failed, ', @pass + @fail, N' total');
