/* =====================================================================
   INVENTORY TRACKER  -  database tests

   Run AFTER the main script:
     sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\tests.sql

   Output is a list of PASS / FAIL lines and a summary.
   The seed data is left unchanged:
     Part A  tests that read data or must FAIL on purpose (bad data, business
             errors). A failing stored procedure rolls back its own
             transaction, so these change nothing. A few tests open a small
             transaction of their own to set up a state first (for example
             "only one admin is active"); the failing procedure rolls it back.
     Part B  tests that WRITE data. They run inside one outer transaction
             that is ROLLED BACK at the end.
     Part C  puts the identity counters and the movement slip sequence back
             where the seed left them, so the tests leave no gaps in Ids or
             ReferenceNo numbers.
   Results are kept in a table variable (not touched by ROLLBACK) and
   printed at the end.
   The tests do not depend on the date they run: "last 7 days" checks are
   computed from the data itself.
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

-- Result sets of the read procedures (INSERT ... EXEC needs matching columns).
DECLARE @pr TABLE (ProductId INT, SKU NVARCHAR(50), ProductName NVARCHAR(150), Description NVARCHAR(1000), CategoryId INT,
                   CategoryName NVARCHAR(100), SupplierId INT, SupplierName NVARCHAR(150), UnitPrice DECIMAL(12,2),
                   CurrentStock INT, ReorderLevel INT, StockValue DECIMAL(18,2), StockStatus VARCHAR(3), IsActive BIT, CreatedAt DATETIME2(0));
DECLARE @hx TABLE (TransactionId INT, ReferenceNo VARCHAR(9), CreatedAt DATETIME2(0), ProductId INT, SKU NVARCHAR(50),
                   ProductName NVARCHAR(150), LocationId INT, LocationName NVARCHAR(100), AdminId INT, AdminName NVARCHAR(100),
                   ChangeType VARCHAR(10), QuantityChanged INT, SignedQuantity INT, StockBefore INT, StockAfter INT,
                   Notes NVARCHAR(500), TotalCount INT);
DECLARE @rc TABLE (TransactionId INT, ReferenceNo VARCHAR(9), CreatedAt DATETIME2(0), ProductId INT, SKU NVARCHAR(50),
                   ProductName NVARCHAR(150), LocationId INT, LocationName NVARCHAR(100), AdminId INT, AdminName NVARCHAR(100),
                   ChangeType VARCHAR(10), QuantityChanged INT, SignedQuantity INT, StockBefore INT, StockAfter INT, Notes NVARCHAR(500));
DECLARE @lw TABLE (ProductId INT, SKU NVARCHAR(50), ProductName NVARCHAR(150), CategoryName NVARCHAR(100), SupplierId INT,
                   SupplierName NVARCHAR(150), SupplierContact NVARCHAR(100), SupplierEmail NVARCHAR(255), SupplierPhone NVARCHAR(30),
                   CurrentStock INT, ReorderLevel INT, ShortBy INT, StockStatus VARCHAR(3), UnitPrice DECIMAL(12,2), RestockCost DECIMAL(18,2));
DECLARE @sv TABLE (CategoryId INT, CategoryName NVARCHAR(100), ActiveProducts INT, Units INT, StockValue DECIMAL(18,2));
DECLARE @d  TABLE (TotalActiveProducts INT, TotalStockUnits INT, TotalInventoryValue DECIMAL(18,2),
                   LowStockCount INT, OutOfStockCount INT, MovementsLast7Days INT);
DECLARE @ad TABLE (AdminId INT, FullName NVARCHAR(100), Email NVARCHAR(255), IsActive BIT, CreatedAt DATETIME2(0));
DECLARE @adm TABLE (Id INT, FullName NVARCHAR(100), Email NVARCHAR(255), PasswordHash NVARCHAR(255), IsActive BIT);
DECLARE @ct TABLE (CategoryId INT, Name NVARCHAR(100), Description NVARCHAR(500), ProductCount INT, CreatedAt DATETIME2(0));
DECLARE @su TABLE (SupplierId INT, Name NVARCHAR(150), ContactPerson NVARCHAR(100), Email NVARCHAR(255), Phone NVARCHAR(30), ProductCount INT, CreatedAt DATETIME2(0));
DECLARE @lo TABLE (LocationId INT, Name NVARCHAR(100), Section NVARCHAR(100), TransactionCount INT, CreatedAt DATETIME2(0));
DECLARE @e1 NVARCHAR(4000), @e2 NVARCHAR(4000), @e3 NVARCHAR(4000);
DECLARE @ids TABLE (Id INT);
DECLARE @mv TABLE (TransactionId INT, StockBefore INT, StockAfter INT, ReferenceNo VARCHAR(9));
-- v3 reporting procedures
DECLARE @sf TABLE ([Day] DATE, StockIn INT, StockOut INT, AdjustNet INT, Movements INT);
DECLARE @sfo TABLE (Seq INT IDENTITY(1,1), [Day] DATE, StockIn INT, StockOut INT, AdjustNet INT, Movements INT);  -- Seq records the order the rows came back in
DECLARE @tt TABLE (InUnits INT, InCount INT, OutUnits INT, OutCount INT, AdjustNet INT, AdjustCount INT, Movements INT);
DECLARE @sc TABLE (AllActive INT, InStock INT, Low INT, OutOfStock INT, Archived INT);
DECLARE @as TABLE (AdminId INT, IsActive BIT);
DECLARE @v3today DATE = CAST(SYSDATETIME() AS DATE);
DECLARE @v3from  DATE = DATEADD(DAY, -30, CAST(SYSDATETIME() AS DATE));
DECLARE @v3to    DATE = DATEADD(DAY, -10, CAST(SYSDATETIME() AS DATE));
DECLARE @v3pid INT, @v3in0 INT, @v3out0 INT, @v3adj0 INT, @v3mov0 INT, @v3cur INT;

/* =====================================================================
   PART A - tests outside a transaction (nothing is written)
   ===================================================================== */


-- ---- A1 seed data shape (exact numbers) --------------------------------

SET @n = N'Seed: exactly 40 products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products) = 40 THEN 1 ELSE 0 END);

SET @n = N'Seed: exactly 38 active and 2 archived products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1) = 38 AND (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 0) = 2 THEN 1 ELSE 0 END);

SET @n = N'Seed: exactly 150 stock movements'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions) = 150 THEN 1 ELSE 0 END);

SET @n = N'Seed: exactly 6 LOW active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW') = 6 THEN 1 ELSE 0 END);

SET @n = N'Seed: exactly 2 OUT active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT') = 2 THEN 1 ELSE 0 END);

SET @n = N'Seed: 2 admins, 8 categories, 6 suppliers, 5 locations'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Admins) = 2 AND (SELECT COUNT(*) FROM dbo.Categories) = 8 AND (SELECT COUNT(*) FROM dbo.Suppliers) = 6 AND (SELECT COUNT(*) FROM dbo.Locations) = 5 THEN 1 ELSE 0 END);

SET @n = N'Seed: both admins are active and have different password hashes'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(DISTINCT PasswordHash) FROM dbo.Admins) = 2 AND NOT EXISTS (SELECT 1 FROM dbo.Admins WHERE IsActive = 0) THEN 1 ELSE 0 END);

SET @n = N'Seed: at least 15 movements in the 7 days before the newest movement'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CreatedAt >= DATEADD(DAY, -7, (SELECT MAX(CreatedAt) FROM dbo.StockTransactions))) >= 15 THEN 1 ELSE 0 END);

SET @n = N'Seed: no timestamp is in the future'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE CreatedAt > SYSDATETIME()) AND NOT EXISTS (SELECT 1 FROM dbo.Products WHERE CreatedAt > SYSDATETIME()) THEN 1 ELSE 0 END);


-- ---- A1b seed data: dates in the right order ---------------------------

SET @n = N'Seed dates: reference rows (admins, categories, suppliers, locations) are older than every product'; INSERT @R VALUES (@n, CASE WHEN (SELECT MAX(x) FROM (SELECT MAX(CreatedAt) AS x FROM dbo.Admins UNION ALL SELECT MAX(CreatedAt) FROM dbo.Categories UNION ALL SELECT MAX(CreatedAt) FROM dbo.Suppliers UNION ALL SELECT MAX(CreatedAt) FROM dbo.Locations) AS r) < (SELECT MIN(CreatedAt) FROM dbo.Products) THEN 1 ELSE 0 END);

SET @n = N'Seed dates: no product is older than its category or supplier'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products p JOIN dbo.Categories c ON c.Id = p.CategoryId WHERE p.CreatedAt < c.CreatedAt) AND NOT EXISTS (SELECT 1 FROM dbo.Products p JOIN dbo.Suppliers s ON s.Id = p.SupplierId WHERE p.CreatedAt < s.CreatedAt) THEN 1 ELSE 0 END);

SET @n = N'Seed dates: product creation times are staggered (not one single second)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(DISTINCT CreatedAt) FROM dbo.Products) > 30 THEN 1 ELSE 0 END);

SET @n = N'Seed dates: no movement is older than its product, admin or location'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions t JOIN dbo.Products p ON p.Id = t.ProductId JOIN dbo.Admins a ON a.Id = t.AdminId JOIN dbo.Locations l ON l.Id = t.LocationId WHERE t.CreatedAt <= p.CreatedAt OR t.CreatedAt < a.CreatedAt OR t.CreatedAt < l.CreatedAt) THEN 1 ELSE 0 END);

SET @n = N'Seed dates: for every product, ledger Id order equals time order'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM (SELECT CreatedAt, LAG(CreatedAt) OVER (PARTITION BY ProductId ORDER BY Id) AS PrevAt FROM dbo.StockTransactions) x WHERE x.PrevAt IS NOT NULL AND x.CreatedAt <= x.PrevAt) THEN 1 ELSE 0 END);


-- ---- A1c seed data: realistic content ----------------------------------

SET @n = N'Seed: archived products end at stock 0 and their final movement is OUT ''Returned to supplier (discontinued)'' with nothing after it'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 0 AND CurrentStock = 0) = 2 AND NOT EXISTS (SELECT 1 FROM dbo.Products p WHERE p.IsActive = 0 AND NOT EXISTS (SELECT 1 FROM (SELECT TOP (1) ChangeType, Notes FROM dbo.StockTransactions t WHERE t.ProductId = p.Id ORDER BY t.Id DESC) z WHERE z.ChangeType = 'OUT' AND z.Notes = N'Returned to supplier (discontinued)')) THEN 1 ELSE 0 END);

SET @n = N'Seed: every PO number is unique'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions WHERE Notes LIKE N'Supplier delivery PO-%') = (SELECT COUNT(DISTINCT SUBSTRING(Notes, 19, 7)) FROM dbo.StockTransactions WHERE Notes LIKE N'Supplier delivery PO-%') THEN 1 ELSE 0 END);

SET @n = N'Seed: each PO names the product''s real supplier (short name in brackets)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions t JOIN dbo.Products p ON p.Id = t.ProductId WHERE t.Notes LIKE N'Supplier delivery PO-%' AND (p.SupplierId IS NULL OR t.Notes NOT LIKE N'%(' + CASE p.SupplierId WHEN 1 THEN N'Manila Hardware' WHEN 2 THEN N'Pioneer Tools' WHEN 3 THEN N'Lucky Fasteners' WHEN 4 THEN N'Brightwire' WHEN 5 THEN N'AquaFlow' WHEN 6 THEN N'Greenfield' END + N')')) THEN 1 ELSE 0 END);

SET @n = N'Seed: IN notes are only supplier deliveries, customer returns or one opening stock'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ChangeType = 'IN' AND Notes NOT LIKE N'Supplier delivery PO-[0-9][0-9][0-9][0-9] (%)' AND Notes <> N'Customer return' AND Notes <> N'Opening stock') THEN 1 ELSE 0 END);

SET @n = N'Seed: deliveries and opening stock land at Main Warehouse; customer returns at Front Store'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory WHERE (Notes LIKE N'Supplier delivery%' OR Notes = N'Opening stock') AND LocationName <> N'Main Warehouse') AND NOT EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory WHERE Notes = N'Customer return' AND LocationName <> N'Front Store') THEN 1 ELSE 0 END);

SET @n = N'Seed: OUT notes are only the allowed sale, loss or return reasons'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ChangeType = 'OUT' AND Notes NOT IN (N'Walk-in sale', N'Online order pickup', N'Contractor bulk order', N'Damaged on shelf', N'Expired', N'Returned to supplier (discontinued)')) THEN 1 ELSE 0 END);

SET @n = N'Seed: ''Expired'' only appears on paint, cement and other items that expire'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory WHERE Notes = N'Expired' AND SKU NOT IN (N'PL-CMT-250', N'PA-LAT-04L', N'PA-ENM-01L')) THEN 1 ELSE 0 END);

SET @n = N'Seed: every OUT is at Front Store or at the shelf whose section matches the category'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions t JOIN dbo.Products p ON p.Id = t.ProductId JOIN dbo.Categories c ON c.Id = p.CategoryId JOIN dbo.Locations l ON l.Id = t.LocationId WHERE t.ChangeType = 'OUT' AND NOT (l.Name = N'Front Store' OR (l.Name = N'Shelf A' AND c.Name IN (N'Hand Tools', N'Power Tools')) OR (l.Name = N'Shelf B' AND c.Name IN (N'Fasteners', N'Electrical')) OR (l.Name = N'Paint Storage' AND c.Name = N'Paint & Supplies'))) THEN 1 ELSE 0 END);

SET @n = N'Seed: ADJUSTMENT notes are only the allowed reasons and each is small (5 units or 10% of stock at most)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ChangeType = 'ADJUSTMENT' AND (Notes NOT IN (N'Cycle count fix', N'Found stock', N'Shrinkage') OR (QuantityChanged > 5 AND QuantityChanged > StockBefore * 0.10))) THEN 1 ELSE 0 END);

SET @n = N'Seed: no ''Used for store repairs'' notes'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE Notes LIKE N'%repair%') THEN 1 ELSE 0 END);

SET @n = N'Seed: SKU prefix matches the category (HT PT FS EL PL PA GD SF)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products p JOIN dbo.Categories c ON c.Id = p.CategoryId WHERE LEFT(p.SKU, 2) <> CASE c.Name WHEN N'Hand Tools' THEN 'HT' WHEN N'Power Tools' THEN 'PT' WHEN N'Fasteners' THEN 'FS' WHEN N'Electrical' THEN 'EL' WHEN N'Plumbing' THEN 'PL' WHEN N'Paint & Supplies' THEN 'PA' WHEN N'Garden & Outdoor' THEN 'GD' WHEN N'Safety Gear' THEN 'SF' END) THEN 1 ELSE 0 END);

SET @n = N'Seed: every SKU has a 3-character last part'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products WHERE LEN(SKU) <> 10) THEN 1 ELSE 0 END);

SET @n = N'Seed: no description points to a SKU that does not exist'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products WHERE Description LIKE N'%replaced by%' OR Description LIKE N'%PEZA%' OR Description LIKE N'%Grade 5%') THEN 1 ELSE 0 END);

SET @n = N'Seed: supplier phones use +63 9xx xxx xxxx or +63 2 xxxx xxxx and no 555 block'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Phone IS NULL OR Phone LIKE N'%555%' OR (Phone NOT LIKE N'+63 9[0-9][0-9] [0-9][0-9][0-9] [0-9][0-9][0-9][0-9]' AND Phone NOT LIKE N'+63 2 [0-9][0-9][0-9][0-9] [0-9][0-9][0-9][0-9]')) THEN 1 ELSE 0 END);

SET @n = N'Seed: safety gear comes from the general hardware supplier, not the electrical one'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products p JOIN dbo.Categories c ON c.Id = p.CategoryId WHERE c.Name = N'Safety Gear' AND p.SupplierId <> 1) THEN 1 ELSE 0 END);

SET @n = N'Seed: the supplier-less product has no supplier delivery rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products WHERE SupplierId IS NULL) = 1 AND NOT EXISTS (SELECT 1 FROM dbo.StockTransactions t JOIN dbo.Products p ON p.Id = t.ProductId WHERE p.SupplierId IS NULL AND t.Notes LIKE N'Supplier delivery%') THEN 1 ELSE 0 END);


-- ---- A1d movement slip numbers (ReferenceNo) ---------------------------

SET @n = N'ReferenceNo: 150 distinct values, all like TX-nnnnnn'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(DISTINCT ReferenceNo) FROM dbo.StockTransactions) = 150 AND NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ReferenceNo NOT LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]') THEN 1 ELSE 0 END);

SET @n = N'ReferenceNo: slip numbers grow with the ledger Id (TX-001001 first)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM (SELECT ReferenceNo, ROW_NUMBER() OVER (ORDER BY Id) AS rn FROM dbo.StockTransactions) x WHERE x.ReferenceNo <> 'TX-' + RIGHT('000000' + CAST(1000 + x.rn AS VARCHAR(10)), 6)) THEN 1 ELSE 0 END);

SET @n = N'Sequence seq_StockTransactionRef steps by 1, runs from a minimum of 1001 to 999999, never cycles and keeps no cache (start_value moves when the counter is reset, so it is not tested)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM sys.sequences WHERE name = N'seq_StockTransactionRef' AND CAST(minimum_value AS INT) = 1001 AND CAST(increment AS INT) = 1 AND CAST(maximum_value AS INT) = 999999 AND is_cycling = 0 AND is_cached = 0) THEN 1 ELSE 0 END);


-- ---- A2 stock math over all seed rows ----------------------------------

SET @n = N'Seed math: zero broken chains (StockBefore = previous StockAfter)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM (SELECT StockBefore, LAG(StockAfter) OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS PrevAfter FROM dbo.StockTransactions) AS x WHERE x.PrevAfter IS NOT NULL AND x.StockBefore <> x.PrevAfter) THEN 1 ELSE 0 END);

SET @n = N'Seed math: every product starts its ledger at 0'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM (SELECT StockBefore, ROW_NUMBER() OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS rn FROM dbo.StockTransactions) AS x WHERE x.rn = 1 AND x.StockBefore <> 0) THEN 1 ELSE 0 END);

SET @n = N'Seed math: every product has a ledger and CurrentStock = StockAfter of its last transaction'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(DISTINCT ProductId) FROM dbo.StockTransactions) = (SELECT COUNT(*) FROM dbo.Products) AND NOT EXISTS (SELECT 1 FROM dbo.Products p JOIN (SELECT ProductId, StockAfter, ROW_NUMBER() OVER (PARTITION BY ProductId ORDER BY CreatedAt DESC, Id DESC) AS rn FROM dbo.StockTransactions) AS t ON t.ProductId = p.Id AND t.rn = 1 WHERE p.CurrentStock <> t.StockAfter) THEN 1 ELSE 0 END);

SET @n = N'Seed math: every row adds up on its own'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE (ChangeType = 'IN' AND StockAfter <> StockBefore + QuantityChanged) OR (ChangeType = 'OUT' AND StockAfter <> StockBefore - QuantityChanged) OR (ChangeType = 'ADJUSTMENT' AND ABS(StockAfter - StockBefore) <> QuantityChanged)) THEN 1 ELSE 0 END);


-- ---- A3 login lookup, admin list ---------------------------------------

INSERT @adm EXEC dbo.sp_GetAdminForLogin @Email = N'  admin@invtracker.local ';

SET @n = N'sp_GetAdminForLogin returns 1 active row (hash included) for admin@invtracker.local (input is trimmed)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @adm) = 1 AND (SELECT IsActive FROM @adm) = 1 AND (SELECT LEN(PasswordHash) FROM @adm) > 50 THEN 1 ELSE 0 END);

DELETE @adm;
INSERT @adm EXEC dbo.sp_GetAdminForLogin @Email = N'nobody@invtracker.local';

SET @n = N'sp_GetAdminForLogin returns 0 rows for an unknown email'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @adm) = 0 THEN 1 ELSE 0 END);

INSERT @ad EXEC dbo.sp_GetAdmins;

SET @n = N'sp_GetAdmins returns 2 admins ordered by name, with IsActive and no hash column'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @ad) = 2 AND (SELECT TOP (1) FullName FROM @ad ORDER BY (SELECT NULL)) = (SELECT MIN(FullName) FROM @ad) AND NOT EXISTS (SELECT 1 FROM @ad WHERE IsActive <> 1) THEN 1 ELSE 0 END);


-- ---- A3b read procedures -----------------------------------------------

INSERT @pr EXEC dbo.sp_GetProducts;

SET @n = N'sp_GetProducts default: 38 active products ordered by name'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 38 AND NOT EXISTS (SELECT 1 FROM @pr WHERE IsActive = 0) AND (SELECT TOP (1) ProductName FROM @pr) = (SELECT MIN(ProductName) FROM @pr) THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @IsActive = 0;

SET @n = N'sp_GetProducts @IsActive = 0: the 2 archived products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 2 AND NOT EXISTS (SELECT 1 FROM @pr WHERE IsActive = 1) THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @IsActive = NULL;

SET @n = N'sp_GetProducts @IsActive = NULL: all 40 products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 40 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Search = N'  ht-ham  ';

SET @n = N'sp_GetProducts search by part of a SKU (trimmed, any case) finds the hammer'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 1 AND (SELECT SKU FROM @pr) = N'HT-HAM-016' THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Search = N'pliers';

SET @n = N'sp_GetProducts search by part of the name finds the pliers'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 1 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Search = N'%';

SET @n = N'sp_GetProducts search for a lone % matches nothing (wildcards are escaped)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 0 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Search = N'_';

SET @n = N'sp_GetProducts search for a lone _ matches nothing (wildcards are escaped)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 0 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Search = N'[a-z]';

SET @n = N'sp_GetProducts search for [a-z] matches nothing (brackets are escaped)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 0 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Status = 'low';

SET @n = N'sp_GetProducts @Status = LOW (any case): the 6 LOW active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 6 AND NOT EXISTS (SELECT 1 FROM @pr WHERE StockStatus <> 'LOW') THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Status = 'OUT';

SET @n = N'sp_GetProducts @Status = OUT: the 2 OUT active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 2 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @CategoryId = 1;

SET @n = N'sp_GetProducts @CategoryId matches the 7 active hand tools'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = (SELECT COUNT(*) FROM dbo.Products WHERE CategoryId = 1 AND IsActive = 1) AND (SELECT COUNT(*) FROM @pr) = 7 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @SupplierId = 1, @IsActive = NULL;

SET @n = N'sp_GetProducts @SupplierId matches every product of that supplier (active and archived)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = (SELECT COUNT(*) FROM dbo.Products WHERE SupplierId = 1) THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProduct @ProductId = 1;

SET @n = N'sp_GetProduct returns exactly 1 row for product 1'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 1 AND (SELECT ProductId FROM @pr) = 1 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr EXEC dbo.sp_GetProduct @ProductId = 999999;

SET @n = N'sp_GetProduct returns 0 rows for an unknown product'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 0 THEN 1 ELSE 0 END);

DELETE @pr; INSERT @pr SELECT TOP (1) ProductId, SKU, ProductName, Description, CategoryId, CategoryName, SupplierId, SupplierName, UnitPrice, CurrentStock, ReorderLevel, StockValue, StockStatus, IsActive, CreatedAt FROM dbo.vw_InventoryOverview WHERE IsActive = 0 ORDER BY ProductId;
SELECT @arch = ProductId FROM @pr;
DELETE @pr; INSERT @pr EXEC dbo.sp_GetProduct @ProductId = @arch;

SET @n = N'sp_GetProduct also returns an archived product'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @pr) = 1 AND (SELECT IsActive FROM @pr) = 0 THEN 1 ELSE 0 END);

INSERT @lw EXEC dbo.sp_GetLowStockAlerts;

SET @n = N'sp_GetLowStockAlerts: 8 rows (6 LOW + 2 OUT), OUT first, then the biggest shortfall'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @lw) = 8 AND (SELECT COUNT(*) FROM @lw WHERE StockStatus = 'OUT') = 2 AND NOT EXISTS (SELECT 1 FROM (SELECT StockStatus, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) rn FROM @lw) x WHERE x.rn <= 2 AND x.StockStatus <> 'OUT') THEN 1 ELSE 0 END);

SET @n = N'sp_GetLowStockAlerts: ShortBy = ReorderLevel - CurrentStock and the supplier contact is returned'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM @lw WHERE ShortBy <> ReorderLevel - CurrentStock) AND EXISTS (SELECT 1 FROM @lw WHERE SupplierContact IS NOT NULL) THEN 1 ELSE 0 END);

INSERT @hx EXEC dbo.sp_GetTransactionHistory;

SET @n = N'sp_GetTransactionHistory default: 20 rows, TotalCount 150, newest first'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 20 AND (SELECT MAX(TotalCount) FROM @hx) = 150 AND (SELECT TOP (1) TransactionId FROM @hx) = (SELECT MAX(Id) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @PageNumber = 2, @PageSize = 20;

SET @n = N'sp_GetTransactionHistory page 2: rows 21 to 40 by newest first'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 20 AND (SELECT MAX(TransactionId) FROM @hx) = (SELECT MAX(Id) FROM dbo.StockTransactions) - 20 AND (SELECT MIN(TransactionId) FROM @hx) = (SELECT MAX(Id) FROM dbo.StockTransactions) - 39 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @PageNumber = 8, @PageSize = 20;

SET @n = N'sp_GetTransactionHistory last page (8 of 8) has 10 rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 10 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @PageSize = 0;

SET @n = N'sp_GetTransactionHistory @PageSize = 0 returns all 150 rows (for the CSV export)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 150 AND (SELECT MAX(TotalCount) FROM @hx) = 150 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ChangeType = 'in', @PageSize = 0;

SET @n = N'sp_GetTransactionHistory @ChangeType filters IN rows (any case)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE ChangeType = 'IN') AND NOT EXISTS (SELECT 1 FROM @hx WHERE ChangeType <> 'IN') THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ProductId = 1, @PageSize = 0;

SET @n = N'sp_GetTransactionHistory @ProductId returns that product''s ledger'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE ProductId = 1) AND (SELECT COUNT(*) FROM @hx) > 0 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @LocationId = 1, @PageSize = 0;

SET @n = N'sp_GetTransactionHistory @LocationId returns that location''s rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE LocationId = 1) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'TX-001001';

SET @n = N'sp_GetTransactionHistory search by reference number finds exactly the first movement'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 1 AND (SELECT TransactionId FROM @hx) = (SELECT MIN(Id) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'PO-1001';

SET @n = N'sp_GetTransactionHistory search by notes finds PO-1001'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 1 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'ht-ham';

SET @n = N'sp_GetTransactionHistory search by SKU finds the hammer''s rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) > 0 AND NOT EXISTS (SELECT 1 FROM @hx WHERE SKU <> N'HT-HAM-016') THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'%';

SET @n = N'sp_GetTransactionHistory search for a lone % matches nothing (wildcards are escaped)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 0 THEN 1 ELSE 0 END);

DECLARE @oldest DATE = (SELECT CAST(MIN(CreatedAt) AS DATE) FROM dbo.StockTransactions);
DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @FromDate = @oldest, @ToDate = @oldest, @PageSize = 0;

SET @n = N'sp_GetTransactionHistory one-day range (both dates included) matches the direct count'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CAST(CreatedAt AS DATE) = @oldest) AND (SELECT COUNT(*) FROM @hx) >= 1 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @FromDate = '2000-01-01', @ToDate = '2000-01-02', @PageSize = 0;

SET @n = N'sp_GetTransactionHistory range with no movements returns 0 rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @hx) = 0 THEN 1 ELSE 0 END);

INSERT @rc EXEC dbo.sp_GetRecentMovements;

SET @n = N'sp_GetRecentMovements default: 8 newest rows'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @rc) = 8 AND (SELECT TOP (1) TransactionId FROM @rc) = (SELECT MAX(Id) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

DELETE @rc; INSERT @rc EXEC dbo.sp_GetRecentMovements @Count = 3;

SET @n = N'sp_GetRecentMovements @Count = 3 returns 3 rows, newest first'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @rc) = 3 AND (SELECT MIN(TransactionId) FROM @rc) = (SELECT MAX(Id) FROM dbo.StockTransactions) - 2 THEN 1 ELSE 0 END);

INSERT @sv EXEC dbo.sp_GetStockValueByCategory;
INSERT @d EXEC dbo.sp_GetDashboardSummary;

SET @n = N'sp_GetStockValueByCategory: 8 categories, total value = dashboard total, ordered by value (largest first)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sv) = 8 AND (SELECT SUM(StockValue) FROM @sv) = (SELECT TotalInventoryValue FROM @d) AND (SELECT TOP (1) StockValue FROM @sv) = (SELECT MAX(StockValue) FROM @sv) AND (SELECT SUM(Units) FROM @sv) = (SELECT TotalStockUnits FROM @d) AND (SELECT SUM(ActiveProducts) FROM @sv) = 38 THEN 1 ELSE 0 END);

INSERT @ct EXEC dbo.sp_GetCategories;
INSERT @su EXEC dbo.sp_GetSuppliers;
INSERT @lo EXEC dbo.sp_GetLocations;

SET @n = N'sp_GetCategories / sp_GetSuppliers / sp_GetLocations return 8 / 6 / 5 rows ordered by name'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @ct) = 8 AND (SELECT COUNT(*) FROM @su) = 6 AND (SELECT COUNT(*) FROM @lo) = 5 AND (SELECT TOP (1) Name FROM @ct) = (SELECT MIN(Name) FROM @ct) AND (SELECT TOP (1) Name FROM @su) = (SELECT MIN(Name) FROM @su) AND (SELECT TOP (1) Name FROM @lo) = (SELECT MIN(Name) FROM @lo) THEN 1 ELSE 0 END);

SET @n = N'Dashboard: LowStockCount 8 = 6 LOW + 2 OUT'; INSERT @R VALUES (@n, CASE WHEN (SELECT LowStockCount FROM @d) = 8 AND (SELECT OutOfStockCount FROM @d) = 2 AND (SELECT COUNT(*) FROM @lw) = 8 THEN 1 ELSE 0 END);


-- ---- A3c read procedures reject bad parameters (50005) -----------------

SET @n = N'sp_GetProducts with an unknown status raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetProducts @Status = 'ZZZ';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetProducts with a search longer than 150 characters raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'x', 151);
    EXEC dbo.sp_GetProducts @Search = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with an unknown change type raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionHistory @ChangeType = 'SWAP';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with page 0 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionHistory @PageNumber = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with page size -1 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionHistory @PageSize = -1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with page size 1001 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionHistory @PageSize = 1001;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with FromDate after ToDate raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionHistory @FromDate = '2026-02-01', @ToDate = '2026-01-01';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionHistory with a very large page number does not overflow (empty page)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @PageNumber = 2147483647, @PageSize = 1000;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND ((SELECT COUNT(*) FROM @hx) = 0) THEN 1 ELSE 0 END);

SET @n = N'sp_GetRecentMovements with count 0 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetRecentMovements @Count = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetRecentMovements with count 101 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetRecentMovements @Count = 101;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);


-- ---- A3d v3: vw_LowStockAlerts RestockCost, vw_DailyStockFlow, sp_GetStockFlow, sp_GetTransactionTotals,
--            sp_GetProductStatusCounts, sp_GetAdminStatus (all read-only) ---------------------

DELETE @lw; INSERT @lw EXEC dbo.sp_GetLowStockAlerts;

SET @n = N'vw_LowStockAlerts: RestockCost = ShortBy x UnitPrice on every row, and UnitPrice is the product price'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_LowStockAlerts) = 8 AND NOT EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts v JOIN dbo.Products p ON p.Id = v.ProductId WHERE v.UnitPrice <> p.UnitPrice OR v.RestockCost <> v.ShortBy * p.UnitPrice) THEN 1 ELSE 0 END);

SET @n = N'vw_LowStockAlerts: UnitPrice is DECIMAL(12,2) and RestockCost is DECIMAL(18,2)'; INSERT @R VALUES (@n, CASE WHEN (SELECT precision FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_LowStockAlerts') AND name = N'UnitPrice') = 12 AND (SELECT scale FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_LowStockAlerts') AND name = N'UnitPrice') = 2 AND (SELECT precision FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_LowStockAlerts') AND name = N'RestockCost') = 18 AND (SELECT scale FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_LowStockAlerts') AND name = N'RestockCost') = 2 THEN 1 ELSE 0 END);

SET @n = N'vw_LowStockAlerts: a product exactly at its reorder level has ShortBy 0 and RestockCost 0; an OUT product costs ReorderLevel x UnitPrice'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE (ShortBy = 0 AND RestockCost <> 0) OR (StockStatus = 'OUT' AND RestockCost <> ReorderLevel * UnitPrice)) THEN 1 ELSE 0 END);

SET @n = N'sp_GetLowStockAlerts returns UnitPrice and RestockCost, and RestockCost = ShortBy x UnitPrice'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @lw) = 8 AND NOT EXISTS (SELECT 1 FROM @lw WHERE RestockCost <> ShortBy * UnitPrice) AND (SELECT SUM(RestockCost) FROM @lw) = (SELECT SUM((ReorderLevel - CurrentStock) * UnitPrice) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock <= ReorderLevel) THEN 1 ELSE 0 END);

SET @n = N'vw_DailyStockFlow: one row per day that has a movement, and no NULL in any column'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_DailyStockFlow) = (SELECT COUNT(DISTINCT CAST(CreatedAt AS DATE)) FROM dbo.StockTransactions) AND NOT EXISTS (SELECT 1 FROM dbo.vw_DailyStockFlow WHERE [Day] IS NULL OR StockIn IS NULL OR StockOut IS NULL OR AdjustNet IS NULL OR Movements IS NULL) THEN 1 ELSE 0 END);

SET @n = N'vw_DailyStockFlow: StockIn, StockOut, AdjustNet and Movements add up to the ledger (IN units, OUT units, net count changes, 150 rows)'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockIn) FROM dbo.vw_DailyStockFlow) = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'IN') AND (SELECT SUM(StockOut) FROM dbo.vw_DailyStockFlow) = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'OUT') AND (SELECT SUM(AdjustNet) FROM dbo.vw_DailyStockFlow) = (SELECT SUM(StockAfter - StockBefore) FROM dbo.StockTransactions WHERE ChangeType = 'ADJUSTMENT') AND (SELECT SUM(Movements) FROM dbo.vw_DailyStockFlow) = 150 THEN 1 ELSE 0 END);

SET @n = N'vw_DailyStockFlow: every day matches a direct GROUP BY over the ledger'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_DailyStockFlow f WHERE f.StockIn <> (SELECT ISNULL(SUM(QuantityChanged), 0) FROM dbo.StockTransactions t WHERE CAST(t.CreatedAt AS DATE) = f.[Day] AND t.ChangeType = 'IN') OR f.StockOut <> (SELECT ISNULL(SUM(QuantityChanged), 0) FROM dbo.StockTransactions t WHERE CAST(t.CreatedAt AS DATE) = f.[Day] AND t.ChangeType = 'OUT') OR f.AdjustNet <> (SELECT ISNULL(SUM(StockAfter - StockBefore), 0) FROM dbo.StockTransactions t WHERE CAST(t.CreatedAt AS DATE) = f.[Day] AND t.ChangeType = 'ADJUSTMENT') OR f.Movements <> (SELECT COUNT(*) FROM dbo.StockTransactions t WHERE CAST(t.CreatedAt AS DATE) = f.[Day])) THEN 1 ELSE 0 END);

DELETE @sfo; INSERT @sfo ([Day], StockIn, StockOut, AdjustNet, Movements) EXEC dbo.sp_GetStockFlow;

SET @n = N'sp_GetStockFlow default: 14 rows, one per day, ending today, returned oldest first (each row is the day after the row before it)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sfo) = 14 AND (SELECT [Day] FROM @sfo WHERE Seq = 1) = DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE)) AND (SELECT [Day] FROM @sfo WHERE Seq = 14) = CAST(SYSDATETIME() AS DATE) AND NOT EXISTS (SELECT 1 FROM @sfo a JOIN @sfo b ON b.Seq = a.Seq + 1 WHERE b.[Day] <> DATEADD(DAY, 1, a.[Day])) THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow 14 days: the flow sums equal the ledger sums for the same days'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockIn) FROM @sfo) = (SELECT ISNULL(SUM(QuantityChanged), 0) FROM dbo.StockTransactions WHERE ChangeType = 'IN' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(StockOut) FROM @sfo) = (SELECT ISNULL(SUM(QuantityChanged), 0) FROM dbo.StockTransactions WHERE ChangeType = 'OUT' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(AdjustNet) FROM @sfo) = (SELECT ISNULL(SUM(StockAfter - StockBefore), 0) FROM dbo.StockTransactions WHERE ChangeType = 'ADJUSTMENT' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(Movements) FROM @sfo) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) THEN 1 ELSE 0 END);

DELETE @sf; INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 90;

SET @n = N'sp_GetStockFlow @Days = 90: 90 rows, and the sums equal the ledger sums for the same 90 days'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sf) = 90 AND (SELECT SUM(Movements) FROM @sf) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CAST(CreatedAt AS DATE) >= DATEADD(DAY, -89, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(StockIn) FROM @sf) = (SELECT ISNULL(SUM(QuantityChanged), 0) FROM dbo.StockTransactions WHERE ChangeType = 'IN' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -89, CAST(SYSDATETIME() AS DATE))) THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow: days with no movement are present and show 0 in every column (rows with Movements 0 = 90 - days that have a ledger row, and at least one such day exists)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sf WHERE Movements = 0) = 90 - (SELECT COUNT(DISTINCT CAST(CreatedAt AS DATE)) FROM dbo.StockTransactions WHERE CAST(CreatedAt AS DATE) >= DATEADD(DAY, -89, CAST(SYSDATETIME() AS DATE))) AND (SELECT COUNT(*) FROM @sf WHERE Movements = 0) >= 1 AND NOT EXISTS (SELECT 1 FROM @sf WHERE Movements = 0 AND (StockIn <> 0 OR StockOut <> 0 OR AdjustNet <> 0)) THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow: no NULL in any column, and every day with movements matches vw_DailyStockFlow'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM @sf WHERE [Day] IS NULL OR StockIn IS NULL OR StockOut IS NULL OR AdjustNet IS NULL OR Movements IS NULL) AND NOT EXISTS (SELECT 1 FROM @sf s JOIN dbo.vw_DailyStockFlow f ON f.[Day] = s.[Day] WHERE s.StockIn <> f.StockIn OR s.StockOut <> f.StockOut OR s.AdjustNet <> f.AdjustNet OR s.Movements <> f.Movements) THEN 1 ELSE 0 END);

DELETE @sf; INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 1;

SET @n = N'sp_GetStockFlow @Days = 1: one row, today'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sf) = 1 AND (SELECT [Day] FROM @sf) = CAST(SYSDATETIME() AS DATE) THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow @Days = 0 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetStockFlow @Days = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow @Days = 91 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetStockFlow @Days = 91;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%1 to 90%' THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow @Days = -5 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetStockFlow @Days = -5;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetStockFlow @Days = NULL raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetStockFlow @Days = NULL;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals;
SET @n = N'sp_GetTransactionTotals (no filter): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ChangeType = 'OUT', @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @ChangeType = 'OUT';
SET @n = N'sp_GetTransactionTotals (@ChangeType = OUT): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ChangeType = 'in', @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @ChangeType = 'in';
SET @n = N'sp_GetTransactionTotals (@ChangeType = in (lower case)): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ChangeType = 'ADJUSTMENT', @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @ChangeType = 'ADJUSTMENT';
SET @n = N'sp_GetTransactionTotals (@ChangeType = ADJUSTMENT): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'delivery', @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @Search = N'delivery';
SET @n = N'sp_GetTransactionTotals (@Search = delivery): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @ProductId = 1, @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @ProductId = 1;
SET @n = N'sp_GetTransactionTotals (@ProductId = 1): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @LocationId = 2, @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @LocationId = 2;
SET @n = N'sp_GetTransactionTotals (@LocationId = 2): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @FromDate = @v3from, @ToDate = @v3to, @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @FromDate = @v3from, @ToDate = @v3to;
SET @n = N'sp_GetTransactionTotals (a date range (from 30 to 10 days ago)): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'sale', @ChangeType = 'OUT', @LocationId = 2, @FromDate = @v3from, @ToDate = @v3to, @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @Search = N'sale', @ChangeType = 'OUT', @LocationId = 2, @FromDate = @v3from, @ToDate = @v3to;
SET @n = N'sp_GetTransactionTotals (search + type + place + dates together): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @hx; INSERT @hx EXEC dbo.sp_GetTransactionHistory @Search = N'zzzz-no-such-text', @PageSize = 0;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @Search = N'zzzz-no-such-text';
SET @n = N'sp_GetTransactionTotals (a search that matches nothing): the totals equal the sums over every row sp_GetTransactionHistory returns for the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = (SELECT COUNT(*) FROM @hx) AND t.InUnits = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'IN'), 0) AND t.InCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'IN') AND t.OutUnits = ISNULL((SELECT -SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'OUT'), 0) AND t.OutCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'OUT') AND t.AdjustNet = ISNULL((SELECT SUM(SignedQuantity) FROM @hx WHERE ChangeType = 'ADJUSTMENT'), 0) AND t.AdjustCount = (SELECT COUNT(*) FROM @hx WHERE ChangeType = 'ADJUSTMENT') AND t.InCount + t.OutCount + t.AdjustCount = t.Movements) THEN 1 ELSE 0 END);

DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals;

SET @n = N'sp_GetTransactionTotals (no filter): equals a direct SUM over vw_TransactionHistory and the ledger (150 movements)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @tt t WHERE t.Movements = 150 AND t.Movements = (SELECT COUNT(*) FROM dbo.vw_TransactionHistory) AND t.InUnits = (SELECT SUM(QuantityChanged) FROM dbo.vw_TransactionHistory WHERE ChangeType = 'IN') AND t.OutUnits = (SELECT SUM(QuantityChanged) FROM dbo.vw_TransactionHistory WHERE ChangeType = 'OUT') AND t.AdjustNet = (SELECT SUM(SignedQuantity) FROM dbo.vw_TransactionHistory WHERE ChangeType = 'ADJUSTMENT') AND t.InUnits = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'IN') AND t.OutUnits = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'OUT')) THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionTotals (no filter): units in minus units out plus net adjustments = total stock on hand (every product starts its ledger at 0)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @tt t WHERE t.InUnits - t.OutUnits + t.AdjustNet = (SELECT SUM(CurrentStock) FROM dbo.Products)) THEN 1 ELSE 0 END);

DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @Search = N'zzzz-no-such-text';

SET @n = N'sp_GetTransactionTotals: a filter that matches nothing returns ONE row with every number 0 (not NULL)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @tt) = 1 AND EXISTS (SELECT 1 FROM @tt WHERE InUnits = 0 AND InCount = 0 AND OutUnits = 0 AND OutCount = 0 AND AdjustNet = 0 AND AdjustCount = 0 AND Movements = 0) THEN 1 ELSE 0 END);

DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals @Search = N'%';

SET @n = N'sp_GetTransactionTotals: a % in the search text is matched literally (no note or product contains it)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @tt WHERE Movements = (SELECT COUNT(*) FROM dbo.vw_TransactionHistory WHERE SKU LIKE N'%\%%' ESCAPE N'\' OR ProductName LIKE N'%\%%' ESCAPE N'\' OR Notes LIKE N'%\%%' ESCAPE N'\' OR ReferenceNo LIKE N'%\%%' ESCAPE N'\')) THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionTotals with an unknown change type raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionTotals @ChangeType = 'ZZZ';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionTotals with a search longer than 150 characters raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'x', 151); EXEC dbo.sp_GetTransactionTotals @Search = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionTotals with @FromDate after @ToDate raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_GetTransactionTotals @FromDate = '2026-02-01', @ToDate = '2026-01-01';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%from date%' THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts;

SET @n = N'sp_GetProductStatusCounts (no filter): 38 active = 30 in stock + 6 low + 2 out, and 2 archived'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc WHERE AllActive = 38 AND InStock = 30 AND Low = 6 AND OutOfStock = 2 AND Archived = 2 AND AllActive = InStock + Low + OutOfStock) THEN 1 ELSE 0 END);

SET @n = N'sp_GetProductStatusCounts (no filter): equals the counts in vw_InventoryOverview'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK') AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW') AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT') AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0)) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @CategoryId = 1;
SET @n = N'sp_GetProductStatusCounts (a category): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND CategoryId = 1) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND CategoryId = 1) AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND CategoryId = 1) AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND CategoryId = 1) AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND CategoryId = 1) AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @SupplierId = 1;
SET @n = N'sp_GetProductStatusCounts (a supplier): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND SupplierId = 1) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND SupplierId = 1) AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND SupplierId = 1) AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND SupplierId = 1) AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND SupplierId = 1) AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @Search = N'ham';
SET @n = N'sp_GetProductStatusCounts (a search (ham)): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND (SKU LIKE N'%ham%' OR ProductName LIKE N'%ham%')) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND (SKU LIKE N'%ham%' OR ProductName LIKE N'%ham%')) AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND (SKU LIKE N'%ham%' OR ProductName LIKE N'%ham%')) AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND (SKU LIKE N'%ham%' OR ProductName LIKE N'%ham%')) AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND (SKU LIKE N'%ham%' OR ProductName LIKE N'%ham%')) AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @Search = N'  HT-  ';
SET @n = N'sp_GetProductStatusCounts (a search (padded, any case)): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND (SKU LIKE N'%HT-%' OR ProductName LIKE N'%HT-%')) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND (SKU LIKE N'%HT-%' OR ProductName LIKE N'%HT-%')) AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND (SKU LIKE N'%HT-%' OR ProductName LIKE N'%HT-%')) AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND (SKU LIKE N'%HT-%' OR ProductName LIKE N'%HT-%')) AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND (SKU LIKE N'%HT-%' OR ProductName LIKE N'%HT-%')) AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @CategoryId = 2, @SupplierId = 1, @Search = N'a';
SET @n = N'sp_GetProductStatusCounts (category + supplier + search): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND CategoryId = 2 AND SupplierId = 1 AND (SKU LIKE N'%a%' OR ProductName LIKE N'%a%')) AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND CategoryId = 2 AND SupplierId = 1 AND (SKU LIKE N'%a%' OR ProductName LIKE N'%a%')) AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND CategoryId = 2 AND SupplierId = 1 AND (SKU LIKE N'%a%' OR ProductName LIKE N'%a%')) AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND CategoryId = 2 AND SupplierId = 1 AND (SKU LIKE N'%a%' OR ProductName LIKE N'%a%')) AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND CategoryId = 2 AND SupplierId = 1 AND (SKU LIKE N'%a%' OR ProductName LIKE N'%a%')) AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @Search = N'zzzz-no-such-product';
SET @n = N'sp_GetProductStatusCounts (a search that matches nothing): equals the counts over vw_InventoryOverview with the same filter'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @sc) = 1 AND EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND SKU LIKE N'%zzzz-no-such-product%') AND s.InStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OK' AND SKU LIKE N'%zzzz-no-such-product%') AND s.Low = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'LOW' AND SKU LIKE N'%zzzz-no-such-product%') AND s.OutOfStock = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND StockStatus = 'OUT' AND SKU LIKE N'%zzzz-no-such-product%') AND s.Archived = (SELECT COUNT(*) FROM dbo.vw_InventoryOverview WHERE IsActive = 0 AND SKU LIKE N'%zzzz-no-such-product%') AND s.AllActive = s.InStock + s.Low + s.OutOfStock) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts @CategoryId = 1, @Search = N'ham';
DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @CategoryId = 1, @Search = N'ham', @IsActive = NULL;

SET @n = N'sp_GetProductStatusCounts: the tab counts equal what sp_GetProducts lists for the same filter (all, OK, LOW, OUT, archived)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @sc s WHERE s.AllActive = (SELECT COUNT(*) FROM @pr WHERE IsActive = 1) AND s.InStock = (SELECT COUNT(*) FROM @pr WHERE IsActive = 1 AND StockStatus = 'OK') AND s.Low = (SELECT COUNT(*) FROM @pr WHERE IsActive = 1 AND StockStatus = 'LOW') AND s.OutOfStock = (SELECT COUNT(*) FROM @pr WHERE IsActive = 1 AND StockStatus = 'OUT') AND s.Archived = (SELECT COUNT(*) FROM @pr WHERE IsActive = 0)) THEN 1 ELSE 0 END);

DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts;
DELETE @pr; INSERT @pr EXEC dbo.sp_GetProducts @Status = 'LOW', @IsActive = 1;

SET @n = N'sp_GetProductStatusCounts: Low equals the rows sp_GetProducts returns for @Status = LOW (the status the app now passes)'; INSERT @R VALUES (@n, CASE WHEN (SELECT Low FROM @sc) = (SELECT COUNT(*) FROM @pr) THEN 1 ELSE 0 END);

SET @n = N'sp_GetProductStatusCounts with a search longer than 150 characters raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'x', 151); EXEC dbo.sp_GetProductStatusCounts @Search = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

DELETE @as; INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = 1;

SET @n = N'sp_GetAdminStatus: an active admin returns one row (AdminId 1, IsActive 1) with exactly two columns and no password hash'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @as) = 1 AND EXISTS (SELECT 1 FROM @as WHERE AdminId = 1 AND IsActive = 1) AND (SELECT COUNT(*) FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(N'dbo.sp_GetAdminStatus'), NULL)) = 2 THEN 1 ELSE 0 END);

DELETE @as; INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = 999999;

SET @n = N'sp_GetAdminStatus: an admin that does not exist returns no row (and no error)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @as) = 0 THEN 1 ELSE 0 END);

DELETE @as; INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = NULL;

SET @n = N'sp_GetAdminStatus: NULL returns no row'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @as) = 0 THEN 1 ELSE 0 END);

SET @n = N'Read procedures: sp_GetDashboardSummary references no table (it counts movements through vw_TransactionHistory)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d JOIN sys.objects o ON o.object_id = d.referenced_id WHERE d.referencing_id = OBJECT_ID(N'dbo.sp_GetDashboardSummary') AND o.type = 'U') AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d WHERE d.referencing_id = OBJECT_ID(N'dbo.sp_GetDashboardSummary') AND d.referenced_id = OBJECT_ID(N'dbo.vw_TransactionHistory')) THEN 1 ELSE 0 END);

SET @n = N'Read procedures: the ONLY sp_Get* procedure that references a table is sp_GetAdminForLogin (it must return the password hash)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM sys.procedures p WHERE p.name LIKE N'sp[_]Get%' AND p.name <> N'sp_GetAdminForLogin' AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d JOIN sys.objects o ON o.object_id = d.referenced_id WHERE d.referencing_id = p.object_id AND o.type = 'U')) AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d JOIN sys.objects o ON o.object_id = d.referenced_id WHERE d.referencing_id = OBJECT_ID(N'dbo.sp_GetAdminForLogin') AND o.name = N'Admins' AND o.type = 'U') THEN 1 ELSE 0 END);

SET @n = N'Read procedures: each new procedure reads only its view (sp_GetStockFlow, sp_GetTransactionTotals, sp_GetProductStatusCounts, sp_GetAdminStatus)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d JOIN sys.objects o ON o.object_id = d.referenced_id WHERE d.referencing_id IN (OBJECT_ID(N'dbo.sp_GetStockFlow'), OBJECT_ID(N'dbo.sp_GetTransactionTotals'), OBJECT_ID(N'dbo.sp_GetProductStatusCounts'), OBJECT_ID(N'dbo.sp_GetAdminStatus')) AND o.type = 'U') AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies WHERE referencing_id = OBJECT_ID(N'dbo.sp_GetStockFlow') AND referenced_id = OBJECT_ID(N'dbo.vw_DailyStockFlow')) AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies WHERE referencing_id = OBJECT_ID(N'dbo.sp_GetTransactionTotals') AND referenced_id = OBJECT_ID(N'dbo.vw_TransactionHistory')) AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies WHERE referencing_id = OBJECT_ID(N'dbo.sp_GetProductStatusCounts') AND referenced_id = OBJECT_ID(N'dbo.vw_InventoryOverview')) AND EXISTS (SELECT 1 FROM sys.sql_expression_dependencies WHERE referencing_id = OBJECT_ID(N'dbo.sp_GetAdminStatus') AND referenced_id = OBJECT_ID(N'dbo.vw_AdminList')) THEN 1 ELSE 0 END);

SET @n = N'Object counts: 6 tables, 9 views, 33 procedures (17 write + 16 read), 1 trigger, 1 sequence'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM sys.tables) = 6 AND (SELECT COUNT(*) FROM sys.views) = 9 AND (SELECT COUNT(*) FROM sys.procedures) = 33 AND (SELECT COUNT(*) FROM sys.procedures WHERE name LIKE N'sp[_]Get%') = 16 AND (SELECT COUNT(*) FROM sys.procedures WHERE name NOT LIKE N'sp[_]Get%') = 17 AND (SELECT COUNT(*) FROM sys.triggers WHERE parent_class = 1) = 1 AND (SELECT COUNT(*) FROM sys.sequences) = 1 THEN 1 ELSE 0 END);

DELETE @d; INSERT @d EXEC dbo.sp_GetDashboardSummary;

SET @n = N'Dashboard MovementsLast7Days equals the ledger count for the last 7 days, now counted through vw_TransactionHistory'; INSERT @R VALUES (@n, CASE WHEN (SELECT MovementsLast7Days FROM @d) = (SELECT COUNT(*) FROM dbo.vw_TransactionHistory WHERE CreatedAt >= DATEADD(DAY, -7, SYSDATETIME())) AND (SELECT MovementsLast7Days FROM @d) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CreatedAt >= DATEADD(DAY, -7, SYSDATETIME())) THEN 1 ELSE 0 END);



-- ---- A4 procedure business errors (each must fail and change nothing) ---

SELECT TOP (1) @pid = ProductId, @stk = CurrentStock
FROM   dbo.vw_InventoryOverview WHERE IsActive = 1 AND CurrentStock > 0 ORDER BY ProductId;
SELECT TOP (1) @arch = ProductId, @archStock = CurrentStock
FROM   dbo.vw_InventoryOverview WHERE IsActive = 0 ORDER BY ProductId;
SELECT @cnt = COUNT(*) FROM dbo.StockTransactions;
DECLARE @over INT = @stk + 1;
DECLARE @pat NVARCHAR(100) = CONCAT(N'%Only ', @stk, N' unit%');

SET @n = N'sp_RecordStockMovement OUT over stock raises 50003 and names the available quantity'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'OUT', @Quantity = @over;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50003 AND (@em LIKE @pat) THEN 1 ELSE 0 END);

SET @n = N'OUT over stock leaves CurrentStock unchanged and writes no transaction'; INSERT @R VALUES (@n, CASE WHEN (SELECT CurrentStock FROM dbo.Products WHERE Id = @pid) = @stk AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @cnt THEN 1 ELSE 0 END);

SET @n = N'sp_RecordStockMovement on an archived product raises 50006'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @arch, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50006 THEN 1 ELSE 0 END);

SET @n = N'Archived product stock is unchanged after the rejected movement'; INSERT @R VALUES (@n, CASE WHEN (SELECT CurrentStock FROM dbo.Products WHERE Id = @arch) = @archStock THEN 1 ELSE 0 END);

SET @n = N'ADJUSTMENT with counted stock equal to current stock raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = @stk;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'ADJUSTMENT with negative counted stock raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = -1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'ADJUSTMENT above 1,000,000 raises 50005 (not a raw error)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = 2147483647;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%1,000,000%' THEN 1 ELSE 0 END);

SET @n = N'IN with quantity 0 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'IN with the biggest INT quantity raises 50005, not an overflow error'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 2147483647;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%1,000,000%' THEN 1 ELSE 0 END);

SET @n = N'IN that would push stock above 1,000,000 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1000000;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%above 1,000,000%' THEN 1 ELSE 0 END);

SET @n = N'Unknown change type raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'SWAP', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'A change type that is too long raises 50005 (it is not cut to a valid word)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENTX', @CountedStock = 3;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'Notes longer than 500 characters raise 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'n', 501);
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1, @Notes = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'Unknown product raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = 999999, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'Unknown location raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 999999, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'Unknown admin raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 999999, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);


-- ---- A4b deactivated admin and the last-active-admin guard (small transactions of their own) ---

SET @n = N'A deactivated admin cannot record stock (50005); the procedure rolls everything back'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    BEGIN TRANSACTION;
    UPDATE dbo.Admins SET IsActive = 0 WHERE Id = 2;
    EXEC dbo.sp_RecordStockMovement @ProductId = @pid, @LocationId = 1, @AdminId = 2, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%deactivated%' THEN 1 ELSE 0 END);

SET @n = N'After that test both admins are active again and no movement was written'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Admins WHERE IsActive = 1) = 2 AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @cnt THEN 1 ELSE 0 END);

SET @n = N'sp_SetAdminActive: cannot deactivate the last active admin (50005)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 0, @ActingAdminId = 1;
    EXEC dbo.sp_SetAdminActive @AdminId = 1, @IsActive = 0, @ActingAdminId = 2;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%last active admin%' THEN 1 ELSE 0 END);

SET @n = N'After that test both admins are active again'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Admins WHERE IsActive = 1) = 2 THEN 1 ELSE 0 END);

SET @n = N'sp_SetAdminActive: cannot deactivate yourself (50005)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_SetAdminActive @AdminId = 1, @IsActive = 0, @ActingAdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%own account%' THEN 1 ELSE 0 END);

SET @n = N'sp_SetAdminActive: unknown admin raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_SetAdminActive @AdminId = 999999, @IsActive = 0, @ActingAdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_SetAdminActive: unknown acting admin raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 0, @ActingAdminId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_SetAdminActive: missing status raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = NULL, @ActingAdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_ChangeAdminPassword: unknown admin raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_ChangeAdminPassword @AdminId = 999999, @NewPasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_ChangeAdminPassword: blank hash raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_ChangeAdminPassword @AdminId = 1, @NewPasswordHash = N'  ';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_ChangeAdminPassword: hash longer than 255 characters raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'h', 256);
    EXEC dbo.sp_ChangeAdminPassword @AdminId = 1, @NewPasswordHash = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);


-- ---- A4c delete in use, duplicates, invalid input ----------------------

SET @n = N'sp_DeleteCategory on a category with products raises 50004'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteCategory @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND (EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = 1)) THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteSupplier on a supplier with products raises 50004'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteSupplier @SupplierId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND (EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = 1)) THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteLocation on a location with transactions raises 50004'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteLocation @LocationId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50004 AND (EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = 1)) THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteCategory with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteCategory @CategoryId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteSupplier with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteSupplier @SupplierId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_DeleteLocation with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_DeleteLocation @LocationId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with an existing SKU raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'  ht-ham-016 ', @Name = N'Duplicate hammer', @UnitPrice = 100, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateProduct with the SKU of another product raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateProduct @ProductId = 2, @SKU = N'HT-HAM-016', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with an existing name raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddCategory @Name = N'Hand Tools';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with an existing name plus a trailing non-breaking space raises 50002 (the NBSP is trimmed)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = N'Hand Tools' + NCHAR(160);
    EXEC dbo.sp_AddCategory @Name = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateCategory to the name of another category raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateCategory @CategoryId = 2, @Name = N'Hand Tools';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateCategory with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateCategory @CategoryId = 999999, @Name = N'Nope';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with an existing name raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddSupplier @Name = N'Lucky Fasteners Supply';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateSupplier to the name of another supplier raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateSupplier @SupplierId = 2, @Name = N'Lucky Fasteners Supply';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateSupplier with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateSupplier @SupplierId = 999999, @Name = N'Nope';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddLocation with an existing name raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddLocation @Name = N'Shelf A';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateLocation to the name of another location raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateLocation @LocationId = 2, @Name = N'Shelf A';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateLocation with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateLocation @LocationId = 999999, @Name = N'Nope';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with an existing email raises 50002'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RegisterAdmin @FullName = N'Copy Cat', @Email = N'admin@invtracker.local', @PasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50002 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a blank SKU raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'   ', @Name = N'No sku', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a SKU of the wrong shape raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TEST-1', @Name = N'Bad sku', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%SKU must look like%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a name of tabs, line feeds and NBSP only raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = NCHAR(9) + NCHAR(10) + NCHAR(160);
    EXEC dbo.sp_AddProduct @SKU = N'TS-BLK-001', @Name = @e1, @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a 151-character name raises 50005 instead of cutting it'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'n', 151);
    EXEC dbo.sp_AddProduct @SKU = N'TS-LNG-001', @Name = @e1, @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with price 0 raises 50005 (price must be at least 0.01)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-ZER-001', @Name = N'Free', @UnitPrice = 0, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%Unit price%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a negative price raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-NEG-001', @Name = N'Neg', @UnitPrice = -1, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with a price above 9,999,999.99 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-HGH-001', @Name = N'Gold', @UnitPrice = 10000000.00, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with reorder level above 100,000 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-RLV-001', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 100001, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock above 1,000,000 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-STK-001', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1, @InitialStock = 1000001, @LocationId = 1, @AdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock but no location raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-NLC-001', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1, @InitialStock = 5, @AdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with an unknown category raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-NCT-001', @Name = N'No category', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with an unknown supplier raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-NSP-001', @Name = N'No supplier', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1, @SupplierId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with an unknown admin raises 50001 even without opening stock'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-NAD-001', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1, @AdminId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock but a bad location raises 50001 and adds no product (all-or-nothing)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddProduct @SKU = N'TS-ATM-001', @Name = N'Atomic test', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1, @InitialStock = 5, @LocationId = 999999, @AdminId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 AND (NOT EXISTS (SELECT 1 FROM dbo.Products WHERE SKU = N'TS-ATM-001')) THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateProduct with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateProduct @ProductId = 999999, @SKU = N'TS-UPD-001', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateProduct with a bad price raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateProduct @ProductId = 1, @SKU = N'HT-HAM-016', @Name = N'x', @UnitPrice = 0, @ReorderLevel = 5, @CategoryId = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateProduct with an unknown category raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateProduct @ProductId = 1, @SKU = N'HT-HAM-016', @Name = N'x', @UnitPrice = 10, @ReorderLevel = 5, @CategoryId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_ArchiveProduct with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_ArchiveProduct @ProductId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_ArchiveProduct on an already archived product raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_ArchiveProduct @ProductId = @arch;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%already archived%' THEN 1 ELSE 0 END);

SET @n = N'sp_RestoreProduct with an unknown id raises 50001'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RestoreProduct @ProductId = 999999;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50001 THEN 1 ELSE 0 END);

SET @n = N'sp_RestoreProduct on an active product raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RestoreProduct @ProductId = @pid;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%already active%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with a blank name (NBSP only) raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = NCHAR(160) + N'  ';
    EXEC dbo.sp_AddCategory @Name = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with a 101-character name raises 50005 instead of cutting it'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'c', 101);
    EXEC dbo.sp_AddCategory @Name = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' AND (NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Name LIKE N'ccc%')) THEN 1 ELSE 0 END);

SET @n = N'sp_AddCategory with a 501-character description raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'd', 501);
    EXEC dbo.sp_AddCategory @Name = N'TS-Long desc', @Description = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with a bad email (''a b@@c..d'') raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddSupplier @Name = N'TS-Bad mail', @Email = N'a b@@c..d';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%valid email%' THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateSupplier with a bad email (''a b@@c..d'') raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateSupplier @SupplierId = 1, @Name = N'Manila Hardware Trading Corp.', @Email = N'a b@@c..d';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%valid email%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with a phone without +63 raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddSupplier @Name = N'TS-Bad phone', @Phone = N'0917 123 4567';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%Phone must look like%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with letters in the phone raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddSupplier @Name = N'TS-Bad phone 2', @Phone = N'+63 917 ABC 4567';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with a 31-character phone raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddSupplier @Name = N'TS-Long phone', @Phone = N'+63 917 123 4567 89012345678901';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddSupplier with a 151-character name raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N's', 151);
    EXEC dbo.sp_AddSupplier @Name = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_AddLocation with a blank name raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_AddLocation @Name = N'   ';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_AddLocation with a 101-character name raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'l', 101);
    EXEC dbo.sp_AddLocation @Name = @e1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with a bad email raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RegisterAdmin @FullName = N'Bad Mail', @Email = N'not-an-email', @PasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%valid email%' THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with a blank name (tab and line feed) raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = NCHAR(9) + NCHAR(10);
    EXEC dbo.sp_RegisterAdmin @FullName = @e1, @Email = N'blank.name@invtracker.local', @PasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with a blank hash raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RegisterAdmin @FullName = N'No Hash', @Email = N'no.hash@invtracker.local', @PasswordHash = N'   ';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 THEN 1 ELSE 0 END);

SET @n = N'sp_RegisterAdmin with a 101-character name raises 50005'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    SET @e1 = REPLICATE(N'a', 101);
    EXEC dbo.sp_RegisterAdmin @FullName = @e1, @Email = N'long.name@invtracker.local', @PasswordHash = N'x';
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%too long%' THEN 1 ELSE 0 END);

SET @n = N'Part A procedure errors left row counts and total stock unchanged'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.Products) = @sProds AND (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx AND (SELECT COUNT(*) FROM dbo.Categories) = @sCats AND (SELECT COUNT(*) FROM dbo.Suppliers) = @sSups AND (SELECT COUNT(*) FROM dbo.Locations) = @sLocs AND (SELECT COUNT(*) FROM dbo.Admins) = @sAdmins AND (SELECT SUM(CAST(CurrentStock AS BIGINT)) FROM dbo.Products) = @sStock THEN 1 ELSE 0 END);


-- ---- A5 the stock ledger is append-only (trigger, run as dbo) ----------

SET @n = N'Trigger: UPDATE on StockTransactions fails with 50007'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    UPDATE dbo.StockTransactions SET Notes = N'tampered' WHERE Id = (SELECT MIN(Id) FROM dbo.StockTransactions);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50007 AND @em LIKE N'Stock history cannot be edited or deleted%' THEN 1 ELSE 0 END);

SET @n = N'Trigger: DELETE on StockTransactions fails with 50007'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.StockTransactions WHERE Id = (SELECT MIN(Id) FROM dbo.StockTransactions);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50007 THEN 1 ELSE 0 END);

SET @n = N'Trigger: UPDATE of every row fails with 50007'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    UPDATE dbo.StockTransactions SET QuantityChanged = QuantityChanged;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50007 THEN 1 ELSE 0 END);

SET @n = N'Trigger: the blocked UPDATE and DELETE changed nothing'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx AND NOT EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE Notes = N'tampered') THEN 1 ELSE 0 END);

SET @n = N'Trigger: an UPDATE that matches no rows does nothing and raises no error'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    UPDATE dbo.StockTransactions SET Notes = N'tampered' WHERE 1 = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND (1 = 1) THEN 1 ELSE 0 END);

SET @n = N'Trigger: a DELETE that matches no rows does nothing and raises no error'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.StockTransactions WHERE 1 = 0;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND (1 = 1) THEN 1 ELSE 0 END);


/* =====================================================================
   PART B - tests that write data (inside one transaction, rolled back)
   ===================================================================== */
BEGIN TRANSACTION;


-- ---- B1 CHECK constraints reject bad data ------------------------------

SET @n = N'CHECK: negative UnitPrice is rejected (CK_Products_UnitPrice)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-NEG-001', N'x', -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_UnitPrice%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: UnitPrice 0 is rejected (price must be at least 0.01) (CK_Products_UnitPrice)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-ZER-001', N'x', 0, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_UnitPrice%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: UnitPrice above 9,999,999.99 is rejected (CK_Products_UnitPrice)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-BIG-001', N'x', 10000000, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_UnitPrice%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative CurrentStock is rejected (CK_Products_CurrentStock)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CurrentStock, CategoryId) VALUES (N'TS-NST-001', N'x', 1, -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_CurrentStock%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: CurrentStock above 1,000,000 is rejected (CK_Products_CurrentStock)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CurrentStock, CategoryId) VALUES (N'TS-HST-001', N'x', 1, 1000001, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_CurrentStock%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative ReorderLevel is rejected (CK_Products_ReorderLevel)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, ReorderLevel, CategoryId) VALUES (N'TS-NRL-001', N'x', 1, -1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_ReorderLevel%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: ReorderLevel above 100,000 is rejected (CK_Products_ReorderLevel)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, ReorderLevel, CategoryId) VALUES (N'TS-HRL-001', N'x', 1, 100001, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_ReorderLevel%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank SKU is rejected (CK_Products_SKU)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'   ', N'x', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a SKU of the wrong shape is rejected (CK_Products_SKU)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TEST-1', N'x', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a SKU with a 2-character last part is rejected (CK_Products_SKU)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'EL-OUT-2G', N'x', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a name of tab, line feed and NBSP is rejected (CK_Products_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-BLK-001', NCHAR(9) + NCHAR(10) + NCHAR(160), 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_Name%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a whitespace-only description is rejected (CK_Products_Description)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, Description, UnitPrice, CategoryId) VALUES (N'TS-DSC-001', N'x', NCHAR(160) + N' ', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Products_Description%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: QuantityChanged = 0 is rejected (CK_StockTransactions_Quantity)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 0, 5, 5);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_Quantity%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: QuantityChanged above 1,000,000 is rejected (CK_StockTransactions_Quantity)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 1000001, 0, 1000001);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_Quantity%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: StockBefore above 1,000,000 is rejected (CK_StockTransactions_StockBefore)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'OUT', 1, 1000001, 1000000);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockBefore%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: negative StockBefore is rejected (CK_StockTransactions_StockBefore)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 1, -1, 0);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockBefore%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: StockAfter above 1,000,000 is rejected (CK_StockTransactions_StockAfter)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 1, 1000000, 1000001);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockAfter%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: wrong stock arithmetic is rejected (CK_StockTransactions_StockMath)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 5, 10, 12);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockMath%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a whitespace-only note is rejected (CK_StockTransactions_Notes)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes) VALUES (1, 1, 1, 'IN', 1, 5, 6, NCHAR(9) + NCHAR(160));
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_Notes%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a ReferenceNo of the wrong shape is rejected (CK_StockTransactions_ReferenceNo)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, ReferenceNo) VALUES (1, 1, 1, 'IN', 1, 5, 6, 'TX-12');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_ReferenceNo%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: a ReferenceNo with letters is rejected (CK_StockTransactions_ReferenceNo)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, ReferenceNo) VALUES (1, 1, 1, 'IN', 1, 5, 6, 'TX-00ABCD');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_ReferenceNo%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: CK_StockTransactions_ChangeType allows only IN, OUT and ADJUSTMENT'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_StockTransactions_ChangeType' AND definition LIKE N'%IN%' AND definition LIKE N'%OUT%' AND definition LIKE N'%ADJUSTMENT%' AND is_disabled = 0 AND is_not_trusted = 0) THEN 1 ELSE 0 END);

SET @n = N'CHECK: a bad ChangeType value is rejected (CK_StockTransactions_ChangeType or the math check)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'SWAP', 1, 5, 6);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: lower-case ''in'' passes the type check (case-insensitive) but wrong arithmetic is still rejected'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'in', 5, 10, 12);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_StockTransactions_StockMath%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with not-an-email is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'not-an-email', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with an email with a space is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a b@c.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with two @ signs is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a@@b.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with two dots in a row is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a@b..com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with a leading dot is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'.a@b.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with a trailing dot is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a@b.com.', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with a dot right after @ is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a@.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with no dot after @ is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a@bcom', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with a tab inside is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a' + NCHAR(9) + N'b@c.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: admin email with an NBSP inside is rejected (CK_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Bad Email', N'a' + NCHAR(160) + N'b@c.com', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank admin name (tab, LF, NBSP) is rejected (CK_Admins_FullName)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (NCHAR(9) + NCHAR(10) + NCHAR(160), N'ok.mail@invtracker.local', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_FullName%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank password hash is rejected (CK_Admins_PasswordHash)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'No Hash', N'ok.hash@invtracker.local', N'  ');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Admins_PasswordHash%' THEN 1 ELSE 0 END);

SET @n = N'A good admin email is accepted'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Good Mail', N'good.mail@invtracker.local', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND (EXISTS (SELECT 1 FROM dbo.Admins WHERE Email = N'good.mail@invtracker.local')) THEN 1 ELSE 0 END);

SET @n = N'CHECK: bad supplier email is rejected (CK_Suppliers_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Email) VALUES (N'TS-Bad Email Supplier', N'nope');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Email%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: supplier phone without +63 is rejected (CK_Suppliers_Phone)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone 1', N'0917 123 4567');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Phone%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: supplier phone with letters is rejected (CK_Suppliers_Phone)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone 2', N'+63 917 12A 4567');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Phone%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: supplier phone that is too short is rejected (CK_Suppliers_Phone)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone 3', N'+63 917 123');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Phone%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: supplier phone that is too long is rejected (CK_Suppliers_Phone)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone 4', N'+63 917 123 4567 890');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Phone%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: supplier phone with a dash is rejected (CK_Suppliers_Phone)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone 5', N'+63 917-123-4567');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Phone%' THEN 1 ELSE 0 END);

SET @n = N'Good supplier phones (+63 9xx xxx xxxx and +63 2 xxxx xxxx) and a NULL phone are accepted'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, Phone) VALUES (N'TS-Phone ok 1', N'+63 917 123 4567'), (N'TS-Phone ok 2', N'+63 2 8123 4567'), (N'TS-Phone ok 3', NULL);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND ((SELECT COUNT(*) FROM dbo.Suppliers WHERE Name LIKE N'TS-Phone ok%') = 3) THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank supplier contact person is rejected (CK_Suppliers_ContactPerson)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name, ContactPerson) VALUES (N'TS-Contact', N'  ');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_ContactPerson%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank category name (NBSP) is rejected (CK_Categories_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Categories (Name) VALUES (NCHAR(160) + N'  ');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Categories_Name%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: whitespace-only category description is rejected (CK_Categories_Description)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Categories (Name, Description) VALUES (N'TS-Cat desc', NCHAR(10));
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Categories_Description%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank location name is rejected (CK_Locations_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Locations (Name) VALUES (N'   ');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Locations_Name%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: whitespace-only location section is rejected (CK_Locations_Section)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Locations (Name, Section) VALUES (N'TS-Loc', NCHAR(9));
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Locations_Section%' THEN 1 ELSE 0 END);

SET @n = N'CHECK: blank supplier name is rejected (CK_Suppliers_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name) VALUES (NCHAR(160));
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%CK_Suppliers_Name%' THEN 1 ELSE 0 END);

SET @n = N'Every CHECK constraint is named CK_<Table>_<Column or rule> and is trusted'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name NOT LIKE N'CK[_]%[_]%' OR is_not_trusted = 1 OR is_disabled = 1) AND (SELECT COUNT(*) FROM sys.check_constraints) = 24 THEN 1 ELSE 0 END);


-- ---- B2 UNIQUE constraints ---------------------------------------------

SET @n = N'UNIQUE: duplicate SKU is rejected (UQ_Products_SKU)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'HT-HAM-016', N'Dup', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate SKU in lower case is rejected (UQ_Products_SKU)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'ht-ham-016', N'Dup', 1, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Products_SKU%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate admin email is rejected (UQ_Admins_Email)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Dup', N'admin@invtracker.local', N'x');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Admins_Email%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate category name is rejected (UQ_Categories_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Categories (Name) VALUES (N'Plumbing');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Categories_Name%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate supplier name is rejected (UQ_Suppliers_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Suppliers (Name) VALUES (N'Lucky Fasteners Supply');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Suppliers_Name%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate location name is rejected (UQ_Locations_Name)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Locations (Name) VALUES (N'Shelf A');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_Locations_Name%' THEN 1 ELSE 0 END);

SET @n = N'UNIQUE: duplicate movement ReferenceNo is rejected (UQ_StockTransactions_ReferenceNo)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, ReferenceNo) VALUES (1, 1, 1, 'IN', 1, 5, 6, 'TX-001001');
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 2627 AND @em LIKE N'%UQ_StockTransactions_ReferenceNo%' THEN 1 ELSE 0 END);


-- ---- B3 FOREIGN KEY constraints ----------------------------------------

SET @n = N'FOREIGN KEY: product with a missing category is rejected (FK_Products_Categories)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-NCT-001', N'x', 1, 999999);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Categories%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: product with a missing supplier is rejected (FK_Products_Suppliers)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId, SupplierId) VALUES (N'TS-NSP-001', N'x', 1, 1, 999999);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Suppliers%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: transaction with a missing product is rejected (FK_StockTransactions_Products)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (999999, 1, 1, 'IN', 1, 0, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_StockTransactions_Products%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: transaction with a missing location is rejected (FK_StockTransactions_Locations)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 999999, 1, 'IN', 1, 0, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_StockTransactions_Locations%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: transaction with a missing admin is rejected (FK_StockTransactions_Admins)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 999999, 'IN', 1, 0, 1);
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_StockTransactions_Admins%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: deleting a category that products use is blocked (NO ACTION) (FK_Products_Categories)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.Categories WHERE Id = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Categories%' THEN 1 ELSE 0 END);

SET @n = N'FOREIGN KEY: deleting a supplier that products use is blocked (NO ACTION) (FK_Products_Suppliers)'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    DELETE FROM dbo.Suppliers WHERE Id = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 547 AND @em LIKE N'%FK_Products_Suppliers%' THEN 1 ELSE 0 END);

SET @n = N'Every table has a primary key and all 5 foreign keys are NO ACTION and trusted'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM sys.key_constraints WHERE type = 'PK') = 6 AND (SELECT COUNT(*) FROM sys.foreign_keys WHERE delete_referential_action = 0 AND is_not_trusted = 0) = 5 THEN 1 ELSE 0 END);


-- ---- B4 DEFAULT constraints --------------------------------------------

INSERT INTO dbo.Products (SKU, Name, UnitPrice, CategoryId) VALUES (N'TS-DEF-001', N'Default test', 10, 1);
DECLARE @dStock INT, @dReorder INT, @dActive BIT, @dCreated DATETIME2(0);
SELECT @dStock = CurrentStock, @dReorder = ReorderLevel, @dActive = IsActive, @dCreated = CreatedAt FROM dbo.Products WHERE SKU = N'TS-DEF-001';

SET @n = N'DEFAULT: CurrentStock = 0'; INSERT @R VALUES (@n, CASE WHEN @dStock = 0 THEN 1 ELSE 0 END);

SET @n = N'DEFAULT: ReorderLevel = 5'; INSERT @R VALUES (@n, CASE WHEN @dReorder = 5 THEN 1 ELSE 0 END);

SET @n = N'DEFAULT: IsActive = 1'; INSERT @R VALUES (@n, CASE WHEN @dActive = 1 THEN 1 ELSE 0 END);

SET @n = N'DEFAULT: CreatedAt = now'; INSERT @R VALUES (@n, CASE WHEN ABS(DATEDIFF(SECOND, @dCreated, SYSDATETIME())) < 60 THEN 1 ELSE 0 END);

INSERT INTO dbo.Categories (Name) VALUES (N'TS-Default category');

SET @n = N'DEFAULT: Categories.CreatedAt = now'; INSERT @R VALUES (@n, CASE WHEN (SELECT ABS(DATEDIFF(SECOND, CreatedAt, SYSDATETIME())) FROM dbo.Categories WHERE Name = N'TS-Default category') < 60 THEN 1 ELSE 0 END);

INSERT INTO dbo.Admins (FullName, Email, PasswordHash) VALUES (N'Default Admin', N'default.admin@invtracker.local', N'x');

SET @n = N'DEFAULT: Admins.IsActive = 1 and CreatedAt = now'; INSERT @R VALUES (@n, CASE WHEN (SELECT IsActive FROM dbo.Admins WHERE Email = N'default.admin@invtracker.local') = 1 AND (SELECT ABS(DATEDIFF(SECOND, CreatedAt, SYSDATETIME())) FROM dbo.Admins WHERE Email = N'default.admin@invtracker.local') < 60 THEN 1 ELSE 0 END);

SET @n = N'Constraints per type: 6 PK, 5 FK, 6 UQ, 11 DF, 24 CK'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM sys.key_constraints WHERE type = 'PK') = 6 AND (SELECT COUNT(*) FROM sys.foreign_keys) = 5 AND (SELECT COUNT(*) FROM sys.key_constraints WHERE type = 'UQ') = 6 AND (SELECT COUNT(*) FROM sys.default_constraints) = 11 AND (SELECT COUNT(*) FROM sys.check_constraints) = 24 THEN 1 ELSE 0 END);

SET @n = N'StockTransactions now has all five constraint types (PK, FK, UNIQUE, DEFAULT, CHECK)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM sys.key_constraints WHERE type = 'PK' AND parent_object_id = OBJECT_ID(N'dbo.StockTransactions')) AND EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id = OBJECT_ID(N'dbo.StockTransactions')) AND EXISTS (SELECT 1 FROM sys.key_constraints WHERE type = 'UQ' AND parent_object_id = OBJECT_ID(N'dbo.StockTransactions')) AND EXISTS (SELECT 1 FROM sys.default_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.StockTransactions')) AND EXISTS (SELECT 1 FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.StockTransactions')) THEN 1 ELSE 0 END);


-- ---- B5 sp_AddProduct with opening stock -------------------------------

DECLARE @newPid INT;
INSERT @ids EXEC dbo.sp_AddProduct @SKU = N'  TS-PRC-001  ', @Name = N'  Proc test product ', @Description = N'   ',
                                   @UnitPrice = 100.50, @ReorderLevel = 5, @CategoryId = 1, @SupplierId = 1,
                                   @InitialStock = 10, @LocationId = 1, @AdminId = 1;
SELECT TOP (1) @newPid = Id FROM @ids;

SET @n = N'sp_AddProduct trims inputs, turns blank description into NULL, sets opening stock 10'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Products WHERE Id = @newPid AND SKU = N'TS-PRC-001' AND Name = N'Proc test product' AND Description IS NULL AND CurrentStock = 10) THEN 1 ELSE 0 END);

SET @n = N'sp_AddProduct with opening stock writes one IN ''Opening stock'' row (0 -> 10) with a slip number'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ProductId = @newPid AND ChangeType = 'IN' AND QuantityChanged = 10 AND StockBefore = 0 AND StockAfter = 10 AND Notes = N'Opening stock' AND ReferenceNo LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]') AND (SELECT COUNT(*) FROM dbo.StockTransactions WHERE ProductId = @newPid) = 1 THEN 1 ELSE 0 END);


-- ---- B6 sp_RecordStockMovement success paths ---------------------------

DECLARE @mvB INT, @mvA INT, @curr INT, @ref1 VARCHAR(9), @ref2 VARCHAR(9), @ref3 VARCHAR(9);

INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 1, @ChangeType = 'in', @Quantity = 5, @Notes = N'  Supplier delivery PO-TEST ';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter, @ref1 = ReferenceNo FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;

SET @n = N'IN 5 (type given in lower case): stock 10 -> 15, result row and product agree'; INSERT @R VALUES (@n, CASE WHEN @mvB = 10 AND @mvA = 15 AND @curr = 15 THEN 1 ELSE 0 END);

SET @n = N'IN returns a ReferenceNo like TX-nnnnnn that matches the stored ledger row and its note is trimmed'; INSERT @R VALUES (@n, CASE WHEN @ref1 LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]' AND EXISTS (SELECT 1 FROM dbo.StockTransactions WHERE ReferenceNo = @ref1 AND ProductId = @newPid AND Notes = N'Supplier delivery PO-TEST') THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 2, @ChangeType = 'OUT', @Quantity = 4, @Notes = N'Walk-in sale';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter, @ref2 = ReferenceNo FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;

SET @n = N'OUT 4: stock 15 -> 11'; INSERT @R VALUES (@n, CASE WHEN @mvB = 15 AND @mvA = 11 AND @curr = 11 THEN 1 ELSE 0 END);

SET @n = N'ReferenceNo: the next movement gets the next slip number (+1)'; INSERT @R VALUES (@n, CASE WHEN CAST(RIGHT(@ref2, 6) AS INT) = CAST(RIGHT(@ref1, 6) AS INT) + 1 THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 3, @AdminId = 1, @ChangeType = ' Adjustment ', @CountedStock = 7, @Notes = N'Cycle count fix';
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter, @ref3 = ReferenceNo FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;

SET @n = N'ADJUSTMENT down (type with spaces and mixed case): counted 7, stock 11 -> 7, QuantityChanged 4, SignedQuantity -4'; INSERT @R VALUES (@n, CASE WHEN @mvB = 11 AND @mvA = 7 AND @curr = 7 AND EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory h WHERE h.TransactionId = (SELECT TOP (1) TransactionId FROM @mv) AND h.QuantityChanged = 4 AND h.SignedQuantity = -4 AND h.ChangeType = 'ADJUSTMENT' AND h.ReferenceNo = @ref3) THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 3, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = 9;
SELECT TOP (1) @mvB = StockBefore, @mvA = StockAfter FROM @mv;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;

SET @n = N'ADJUSTMENT up: counted 9, stock 7 -> 9, QuantityChanged 2, SignedQuantity +2'; INSERT @R VALUES (@n, CASE WHEN @mvB = 7 AND @mvA = 9 AND @curr = 9 AND EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory h WHERE h.TransactionId = (SELECT TOP (1) TransactionId FROM @mv) AND h.QuantityChanged = 2 AND h.SignedQuantity = 2) THEN 1 ELSE 0 END);

DELETE @mv;
INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @newPid, @LocationId = 2, @AdminId = 1, @ChangeType = 'OUT', @Quantity = 9;
SELECT @curr = CurrentStock FROM dbo.Products WHERE Id = @newPid;

SET @n = N'OUT of exactly all stock is allowed (9 -> 0) and the view shows OUT'; INSERT @R VALUES (@n, CASE WHEN @curr = 0 AND EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview WHERE ProductId = @newPid AND StockStatus = 'OUT') THEN 1 ELSE 0 END);

SET @n = N'vw_LowStockAlerts lists the empty product with ShortBy = ReorderLevel (5) and supplier contact'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @newPid AND StockStatus = 'OUT' AND ShortBy = 5 AND SupplierContact IS NOT NULL) THEN 1 ELSE 0 END);

SET @n = N'Trigger: INSERT through sp_RecordStockMovement still works (opening stock + 5 movements = 6 new rows)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions) = @sTx + 6 THEN 1 ELSE 0 END);

SET @n = N'Every slip number written so far is unique'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.StockTransactions) = (SELECT COUNT(DISTINCT ReferenceNo) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);


-- ---- B7 update / archive / restore -------------------------------------

EXEC dbo.sp_UpdateProduct @ProductId = @newPid, @SKU = N'TS-PRC-001', @Name = N'Proc test renamed', @Description = N'Edited', @UnitPrice = 120.00, @ReorderLevel = 3, @CategoryId = 2, @SupplierId = NULL;

SET @n = N'sp_UpdateProduct changes details but never the stock'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Products WHERE Id = @newPid AND Name = N'Proc test renamed' AND UnitPrice = 120.00 AND ReorderLevel = 3 AND CategoryId = 2 AND SupplierId IS NULL AND CurrentStock = 0) THEN 1 ELSE 0 END);

EXEC dbo.sp_ArchiveProduct @ProductId = @newPid;

SET @n = N'sp_ArchiveProduct hides the product from vw_LowStockAlerts but keeps it in vw_InventoryOverview'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @newPid) AND EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview WHERE ProductId = @newPid AND IsActive = 0) THEN 1 ELSE 0 END);

SET @n = N'sp_UpdateProduct still works on an archived product'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_UpdateProduct @ProductId = @newPid, @SKU = N'TS-PRC-001', @Name = N'Archived edit', @UnitPrice = 120.00, @ReorderLevel = 3, @CategoryId = 2;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en IS NULL AND (EXISTS (SELECT 1 FROM dbo.Products WHERE Id = @newPid AND Name = N'Archived edit' AND IsActive = 0)) THEN 1 ELSE 0 END);

EXEC dbo.sp_RestoreProduct @ProductId = @newPid;

SET @n = N'sp_RestoreProduct makes it active again (back in vw_LowStockAlerts)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @newPid) THEN 1 ELSE 0 END);


-- ---- B8 admin / category / supplier / location procedures --------------

DECLARE @newAdm INT;
DELETE @ids; INSERT @ids EXEC dbo.sp_RegisterAdmin @FullName = N'  Test Admin ', @Email = N'  test.admin@invtracker.local ', @PasswordHash = N'hash-value';
SELECT TOP (1) @newAdm = Id FROM @ids;

SET @n = N'sp_RegisterAdmin adds an active admin; vw_AdminList shows it without any hash column'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_AdminList WHERE AdminId = @newAdm AND Email = N'test.admin@invtracker.local' AND FullName = N'Test Admin' AND IsActive = 1) AND COL_LENGTH('dbo.vw_AdminList', 'PasswordHash') IS NULL THEN 1 ELSE 0 END);

EXEC dbo.sp_SetAdminActive @AdminId = @newAdm, @IsActive = 0, @ActingAdminId = 1;
DELETE @adm; INSERT @adm EXEC dbo.sp_GetAdminForLogin @Email = N'test.admin@invtracker.local';

SET @n = N'sp_SetAdminActive deactivates an admin; sp_GetAdminForLogin reports IsActive = 0'; INSERT @R VALUES (@n, CASE WHEN (SELECT IsActive FROM @adm) = 0 AND (SELECT IsActive FROM dbo.vw_AdminList WHERE AdminId = @newAdm) = 0 THEN 1 ELSE 0 END);

EXEC dbo.sp_SetAdminActive @AdminId = @newAdm, @IsActive = 0, @ActingAdminId = 1;

SET @n = N'sp_SetAdminActive with the value it already has changes nothing and raises no error'; INSERT @R VALUES (@n, CASE WHEN (SELECT IsActive FROM dbo.Admins WHERE Id = @newAdm) = 0 THEN 1 ELSE 0 END);

EXEC dbo.sp_SetAdminActive @AdminId = @newAdm, @IsActive = 1, @ActingAdminId = 1;

SET @n = N'sp_SetAdminActive reactivates an admin'; INSERT @R VALUES (@n, CASE WHEN (SELECT IsActive FROM dbo.Admins WHERE Id = @newAdm) = 1 THEN 1 ELSE 0 END);

EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 0, @ActingAdminId = 1;

SET @n = N'With other admins active, deactivating admin 2 is allowed (the last-admin guard only blocks the last one)'; INSERT @R VALUES (@n, CASE WHEN (SELECT IsActive FROM dbo.Admins WHERE Id = 2) = 0 AND (SELECT COUNT(*) FROM dbo.Admins WHERE IsActive = 1) = (SELECT COUNT(*) FROM dbo.Admins) - 1 THEN 1 ELSE 0 END);

EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 1, @ActingAdminId = 1;
DECLARE @oldHash NVARCHAR(255) = (SELECT PasswordHash FROM dbo.Admins WHERE Id = @newAdm);
EXEC dbo.sp_ChangeAdminPassword @AdminId = @newAdm, @NewPasswordHash = N'  new-hash-value  ';

SET @n = N'sp_ChangeAdminPassword stores the new (trimmed) hash'; INSERT @R VALUES (@n, CASE WHEN (SELECT PasswordHash FROM dbo.Admins WHERE Id = @newAdm) = N'new-hash-value' AND @oldHash = N'hash-value' THEN 1 ELSE 0 END);

DECLARE @cid INT, @sid INT, @lid INT;
DELETE @ids; INSERT @ids EXEC dbo.sp_AddCategory @Name = N' TS-Cat ', @Description = N'temp';
SELECT TOP (1) @cid = Id FROM @ids;
EXEC dbo.sp_UpdateCategory @CategoryId = @cid, @Name = N'TS-Cat renamed', @Description = NULL;

SET @n = N'Category add + update works (name trimmed, blank description NULL)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @cid AND Name = N'TS-Cat renamed' AND Description IS NULL) THEN 1 ELSE 0 END);

EXEC dbo.sp_DeleteCategory @CategoryId = @cid;

SET @n = N'sp_DeleteCategory removes an unused category'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @cid) THEN 1 ELSE 0 END);

DELETE @ids; INSERT @ids EXEC dbo.sp_AddSupplier @Name = N'TS-Supplier', @ContactPerson = N'Test Person', @Email = N'test@supplier.ph', @Phone = N'  +63 900 000 0000 ';
SELECT TOP (1) @sid = Id FROM @ids;

SET @n = N'Supplier add trims and stores a valid phone'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @sid AND Phone = N'+63 900 000 0000' AND Email = N'test@supplier.ph') THEN 1 ELSE 0 END);

EXEC dbo.sp_UpdateSupplier @SupplierId = @sid, @Name = N'TS-Supplier 2', @ContactPerson = NULL, @Email = NULL, @Phone = NULL;

SET @n = N'Supplier update works (optional fields cleared)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @sid AND Name = N'TS-Supplier 2' AND Email IS NULL AND Phone IS NULL) THEN 1 ELSE 0 END);

EXEC dbo.sp_DeleteSupplier @SupplierId = @sid;

SET @n = N'sp_DeleteSupplier removes an unused supplier'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @sid) THEN 1 ELSE 0 END);

DELETE @ids; INSERT @ids EXEC dbo.sp_AddLocation @Name = N'TS-Location', @Section = N'Temp';
SELECT TOP (1) @lid = Id FROM @ids;
EXEC dbo.sp_UpdateLocation @LocationId = @lid, @Name = N'TS-Location 2', @Section = NULL;

SET @n = N'Location add + update works'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @lid AND Name = N'TS-Location 2' AND Section IS NULL) THEN 1 ELSE 0 END);

EXEC dbo.sp_DeleteLocation @LocationId = @lid;

SET @n = N'sp_DeleteLocation removes an unused location'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @lid) THEN 1 ELSE 0 END);


-- ---- B9 views against direct queries -----------------------------------

SET @n = N'vw_LowStockAlerts count = active products with stock <= reorder level'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_LowStockAlerts) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock <= ReorderLevel) THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview has one row per product (archived included)'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_InventoryOverview) = (SELECT COUNT(*) FROM dbo.Products) THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview StockValue total = SUM(UnitPrice * CurrentStock)'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockValue) FROM dbo.vw_InventoryOverview) = (SELECT SUM(UnitPrice * CurrentStock) FROM dbo.Products) THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview StockStatus matches the rule applied to the Products table (OUT = 0, LOW <= reorder, else OK)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_InventoryOverview v JOIN dbo.Products p ON p.Id = v.ProductId WHERE v.StockStatus <> CASE WHEN p.CurrentStock = 0 THEN 'OUT' WHEN p.CurrentStock <= p.ReorderLevel THEN 'LOW' ELSE 'OK' END) THEN 1 ELSE 0 END);

SET @n = N'vw_InventoryOverview StockStatus column is VARCHAR(3)'; INSERT @R VALUES (@n, CASE WHEN (SELECT max_length FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_InventoryOverview') AND name = N'StockStatus') = 3 AND (SELECT max_length FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_LowStockAlerts') AND name = N'StockStatus') = 3 THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory has one row per transaction'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_TransactionHistory) = (SELECT COUNT(*) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory carries the ReferenceNo of every row'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.vw_TransactionHistory h JOIN dbo.StockTransactions t ON t.Id = h.TransactionId WHERE h.ReferenceNo <> t.ReferenceNo) THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory SignedQuantity total = SUM(StockAfter - StockBefore)'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(SignedQuantity) FROM dbo.vw_TransactionHistory) = (SELECT SUM(StockAfter - StockBefore) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

SET @n = N'vw_TransactionHistory total SignedQuantity per product = CurrentStock (products without rows count as 0)'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.Products p WHERE p.CurrentStock <> ISNULL((SELECT SUM(h.SignedQuantity) FROM dbo.vw_TransactionHistory h WHERE h.ProductId = p.Id), 0)) THEN 1 ELSE 0 END);

SET @n = N'vw_CategoryList ProductCount total = active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(ProductCount) FROM dbo.vw_CategoryList) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'vw_SupplierList ProductCount total = active products that have a supplier'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(ProductCount) FROM dbo.vw_SupplierList) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND SupplierId IS NOT NULL) THEN 1 ELSE 0 END);

SET @n = N'vw_LocationList TransactionCount total = all transactions'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(TransactionCount) FROM dbo.vw_LocationList) = (SELECT COUNT(*) FROM dbo.StockTransactions) THEN 1 ELSE 0 END);

SET @n = N'vw_StockValueByCategory lists every category; ActiveProducts, Units and StockValue match direct sums over active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM dbo.vw_StockValueByCategory) = (SELECT COUNT(*) FROM dbo.Categories) AND NOT EXISTS (SELECT 1 FROM dbo.vw_StockValueByCategory v WHERE v.ActiveProducts <> (SELECT COUNT(*) FROM dbo.Products p WHERE p.CategoryId = v.CategoryId AND p.IsActive = 1) OR v.Units <> ISNULL((SELECT SUM(p.CurrentStock) FROM dbo.Products p WHERE p.CategoryId = v.CategoryId AND p.IsActive = 1), 0) OR v.StockValue <> ISNULL((SELECT SUM(p.UnitPrice * p.CurrentStock) FROM dbo.Products p WHERE p.CategoryId = v.CategoryId AND p.IsActive = 1), 0)) THEN 1 ELSE 0 END);

INSERT INTO dbo.Categories (Name) VALUES (N'TS-Empty category');

SET @n = N'vw_StockValueByCategory shows an empty category with 0 products, 0 units and 0 value'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_StockValueByCategory WHERE CategoryName = N'TS-Empty category' AND ActiveProducts = 0 AND Units = 0 AND StockValue = 0) THEN 1 ELSE 0 END);

SET @n = N'vw_AdminList has IsActive and no PasswordHash; vw_TransactionHistory has ReferenceNo right after TransactionId'; INSERT @R VALUES (@n, CASE WHEN COL_LENGTH('dbo.vw_AdminList', 'IsActive') IS NOT NULL AND COL_LENGTH('dbo.vw_AdminList', 'PasswordHash') IS NULL AND (SELECT column_id FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.vw_TransactionHistory') AND name = N'ReferenceNo') = 2 THEN 1 ELSE 0 END);


-- ---- B10 dashboard summary against direct sums -------------------------

DELETE @d; INSERT @d EXEC dbo.sp_GetDashboardSummary;

SET @n = N'sp_GetDashboardSummary returns exactly one row'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @d) = 1 THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalActiveProducts = COUNT of active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT TotalActiveProducts FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalStockUnits = SUM(CurrentStock) of active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT TotalStockUnits FROM @d) = (SELECT SUM(CurrentStock) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard TotalInventoryValue = SUM(UnitPrice * CurrentStock) of active products'; INSERT @R VALUES (@n, CASE WHEN (SELECT TotalInventoryValue FROM @d) = (SELECT SUM(UnitPrice * CurrentStock) FROM dbo.Products WHERE IsActive = 1) THEN 1 ELSE 0 END);

SET @n = N'Dashboard LowStockCount = active products with stock <= reorder level (LOW + OUT)'; INSERT @R VALUES (@n, CASE WHEN (SELECT LowStockCount FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock <= ReorderLevel) THEN 1 ELSE 0 END);

SET @n = N'Dashboard OutOfStockCount = active products with stock 0'; INSERT @R VALUES (@n, CASE WHEN (SELECT OutOfStockCount FROM @d) = (SELECT COUNT(*) FROM dbo.Products WHERE IsActive = 1 AND CurrentStock = 0) THEN 1 ELSE 0 END);

SET @n = N'Dashboard MovementsLast7Days = transactions in the last 7 days (computed from the data, so it never goes stale)'; INSERT @R VALUES (@n, CASE WHEN (SELECT MovementsLast7Days FROM @d) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CreatedAt >= DATEADD(DAY, -7, SYSDATETIME())) THEN 1 ELSE 0 END);

DELETE @sv; INSERT @sv EXEC dbo.sp_GetStockValueByCategory;

SET @n = N'sp_GetStockValueByCategory total = dashboard TotalInventoryValue (after the writes above)'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockValue) FROM @sv) = (SELECT TotalInventoryValue FROM @d) AND (SELECT COUNT(*) FROM @sv) = (SELECT COUNT(*) FROM dbo.Categories) THEN 1 ELSE 0 END);


-- ---- B10b v3: the stock flow and the totals follow real movements; sp_GetAdminStatus follows (de)activation ---

SELECT TOP (1) @v3pid = ProductId, @v3cur = CurrentStock FROM dbo.vw_InventoryOverview WHERE IsActive = 1 AND CurrentStock BETWEEN 10 AND 900000 ORDER BY ProductId;
DELETE @sf; INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 1;
SELECT @v3in0 = StockIn, @v3out0 = StockOut, @v3adj0 = AdjustNet, @v3mov0 = Movements FROM @sf;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals;
DECLARE @v3totIn0 INT, @v3totOut0 INT, @v3totAdj0 INT, @v3totMov0 INT;
SELECT @v3totIn0 = InUnits, @v3totOut0 = OutUnits, @v3totAdj0 = AdjustNet, @v3totMov0 = Movements FROM @tt;
DELETE @mv; INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @v3pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN',  @Quantity = 5, @Notes = N'v3 test in';
DELETE @mv; INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @v3pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'OUT', @Quantity = 2, @Notes = N'v3 test out';
DELETE @mv; INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @v3pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'ADJUSTMENT', @CountedStock = @v3cur, @Notes = N'v3 test count';
DELETE @sf; INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 1;
DELETE @tt; INSERT @tt EXEC dbo.sp_GetTransactionTotals;

SET @n = N'sp_GetStockFlow: today moves by exactly the new movements (IN 5, OUT 2, a count that lowers stock by 3 = AdjustNet -3, 3 more movements)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @sf WHERE StockIn = @v3in0 + 5 AND StockOut = @v3out0 + 2 AND AdjustNet = @v3adj0 - 3 AND Movements = @v3mov0 + 3) THEN 1 ELSE 0 END);

SET @n = N'sp_GetTransactionTotals: the totals move by exactly the new movements (+5 in, +2 out, -3 adjustment, +3 movements)'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @tt WHERE InUnits = @v3totIn0 + 5 AND OutUnits = @v3totOut0 + 2 AND AdjustNet = @v3totAdj0 - 3 AND Movements = @v3totMov0 + 3) THEN 1 ELSE 0 END);

DELETE @sf; INSERT @sf EXEC dbo.sp_GetStockFlow @Days = 14;
SET @n = N'sp_GetStockFlow 14 days after the new movements: still equals the ledger sums for the same days'; INSERT @R VALUES (@n, CASE WHEN (SELECT SUM(StockIn) FROM @sf) = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'IN' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(StockOut) FROM @sf) = (SELECT SUM(QuantityChanged) FROM dbo.StockTransactions WHERE ChangeType = 'OUT' AND CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) AND (SELECT SUM(Movements) FROM @sf) = (SELECT COUNT(*) FROM dbo.StockTransactions WHERE CAST(CreatedAt AS DATE) >= DATEADD(DAY, -13, CAST(SYSDATETIME() AS DATE))) THEN 1 ELSE 0 END);

-- product status counts follow a product that drops to OUT, and one that is archived
DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts;
DECLARE @v3out INT = (SELECT OutOfStock FROM @sc), @v3act INT = (SELECT AllActive FROM @sc), @v3arch INT = (SELECT Archived FROM @sc);
SELECT @v3cur = CurrentStock FROM dbo.Products WHERE Id = @v3pid;
DELETE @mv; INSERT @mv EXEC dbo.sp_RecordStockMovement @ProductId = @v3pid, @LocationId = 1, @AdminId = 1, @ChangeType = 'OUT', @Quantity = @v3cur, @Notes = N'v3 test empty';
DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts;
SET @n = N'sp_GetProductStatusCounts: a product emptied to 0 moves from InStock/Low to OutOfStock; AllActive does not change'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @sc WHERE OutOfStock = @v3out + 1 AND AllActive = @v3act AND AllActive = InStock + Low + OutOfStock) THEN 1 ELSE 0 END);
EXEC dbo.sp_ArchiveProduct @ProductId = @v3pid;
DELETE @sc; INSERT @sc EXEC dbo.sp_GetProductStatusCounts;
SET @n = N'sp_GetProductStatusCounts: archiving that product lowers AllActive and OutOfStock by 1 and raises Archived by 1'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM @sc WHERE AllActive = @v3act - 1 AND OutOfStock = @v3out AND Archived = @v3arch + 1) THEN 1 ELSE 0 END);

-- vw_LowStockAlerts follows a price change
DECLARE @v3lowId INT = (SELECT TOP (1) ProductId FROM dbo.vw_LowStockAlerts WHERE ShortBy > 0 ORDER BY ProductId);
UPDATE dbo.Products SET UnitPrice = 100.00 WHERE Id = @v3lowId;
SET @n = N'vw_LowStockAlerts: after a price change to 100.00, UnitPrice is 100.00 and RestockCost = ShortBy x 100.00'; INSERT @R VALUES (@n, CASE WHEN EXISTS (SELECT 1 FROM dbo.vw_LowStockAlerts WHERE ProductId = @v3lowId AND UnitPrice = 100.00 AND RestockCost = ShortBy * 100.00 AND ShortBy > 0) THEN 1 ELSE 0 END);

-- sp_GetAdminStatus follows sp_SetAdminActive
EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 0, @ActingAdminId = 1;
DELETE @as; INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = 2;
SET @n = N'sp_GetAdminStatus: a deactivated admin returns IsActive 0'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @as) = 1 AND EXISTS (SELECT 1 FROM @as WHERE AdminId = 2 AND IsActive = 0) THEN 1 ELSE 0 END);
EXEC dbo.sp_SetAdminActive @AdminId = 2, @IsActive = 1, @ActingAdminId = 1;
DELETE @as; INSERT @as EXEC dbo.sp_GetAdminStatus @AdminId = 2;
SET @n = N'sp_GetAdminStatus: after reactivation it returns IsActive 1 again'; INSERT @R VALUES (@n, CASE WHEN (SELECT COUNT(*) FROM @as) = 1 AND EXISTS (SELECT 1 FROM @as WHERE AdminId = 2 AND IsActive = 1) THEN 1 ELSE 0 END);


-- ---- B11 stock chains after the procedure writes -----------------------

SET @n = N'After proc writes: still zero broken stock chains'; INSERT @R VALUES (@n, CASE WHEN NOT EXISTS (SELECT 1 FROM (SELECT StockBefore, LAG(StockAfter) OVER (PARTITION BY ProductId ORDER BY CreatedAt, Id) AS PrevAfter FROM dbo.StockTransactions) AS x WHERE x.PrevAfter IS NOT NULL AND x.StockBefore <> x.PrevAfter) THEN 1 ELSE 0 END);


-- ---- B12 the biggest allowed numbers do not overflow the views ---------

DECLARE @bigPid INT;
DELETE @ids; INSERT @ids EXEC dbo.sp_AddProduct @SKU = N'TS-BIG-001', @Name = N'Biggest allowed', @UnitPrice = 9999999.99, @ReorderLevel = 5, @CategoryId = 1, @InitialStock = 1000000, @LocationId = 1, @AdminId = 1;
SELECT TOP (1) @bigPid = Id FROM @ids;
DELETE @pr; INSERT @pr EXEC dbo.sp_GetProduct @ProductId = @bigPid;
DELETE @d; INSERT @d EXEC dbo.sp_GetDashboardSummary;
DELETE @sv; INSERT @sv EXEC dbo.sp_GetStockValueByCategory;

SET @n = N'Price 9,999,999.99 x stock 1,000,000: StockValue 9,999,999,990,000.00 is returned by sp_GetProduct, the dashboard and the category report'; INSERT @R VALUES (@n, CASE WHEN (SELECT StockValue FROM @pr) = 9999999990000.00 AND (SELECT TotalInventoryValue FROM @d) >= 9999999990000.00 AND (SELECT SUM(StockValue) FROM @sv) >= 9999999990000.00 THEN 1 ELSE 0 END);

SET @n = N'IN of 1 unit on that product (stock already 1,000,000) raises 50005, not an overflow'; SET @en = NULL; SET @em = NULL;
BEGIN TRY
    EXEC dbo.sp_RecordStockMovement @ProductId = @bigPid, @LocationId = 1, @AdminId = 1, @ChangeType = 'IN', @Quantity = 1;
END TRY
BEGIN CATCH
    SELECT @en = ERROR_NUMBER(), @em = ERROR_MESSAGE();
END CATCH
INSERT @R VALUES (@n, CASE WHEN @en = 50005 AND @em LIKE N'%above 1,000,000%' THEN 1 ELSE 0 END);

IF @@TRANCOUNT = 0 BEGIN TRANSACTION;


-- ---- B13 a movement inserted directly gets its slip number from the DEFAULT ---

DECLARE @refA VARCHAR(9), @refB VARCHAR(9);
INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 1, 5, 6);
SELECT @refA = ReferenceNo FROM dbo.StockTransactions WHERE Id = SCOPE_IDENTITY();
INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter) VALUES (1, 1, 1, 'IN', 1, 5, 6);
SELECT @refB = ReferenceNo FROM dbo.StockTransactions WHERE Id = SCOPE_IDENTITY();

SET @n = N'DEFAULT: ReferenceNo is filled from the sequence, shaped TX-nnnnnn, and each insert gets the next number'; INSERT @R VALUES (@n, CASE WHEN @refA LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]' AND CAST(RIGHT(@refB, 6) AS INT) = CAST(RIGHT(@refA, 6) AS INT) + 1 THEN 1 ELSE 0 END);


-- ---- Undo everything written in Part B ---------------------------------
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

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
   PART C - put the counters back
   ROLLBACK does not give identity values or sequence numbers back. This
   resets every identity to the highest Id in use, and the slip-number
   sequence to the number after the highest ReferenceNo, so the tests leave
   no gaps (the first real movement is Id 151 and TX-001151 after a rebuild).
   ===================================================================== */
DECLARE @tbl SYSNAME, @maxId INT, @sql NVARCHAR(400);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) FROM sys.tables t JOIN sys.schemas s ON s.schema_id = t.schema_id
    WHERE  OBJECTPROPERTY(t.object_id, 'TableHasIdentity') = 1;
OPEN c;
FETCH NEXT FROM c INTO @tbl;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'SELECT @m = ISNULL(MAX(Id), 0) FROM ' + @tbl;
    EXEC sys.sp_executesql @sql, N'@m INT OUTPUT', @m = @maxId OUTPUT;
    SET @sql = N'DBCC CHECKIDENT (''' + @tbl + N''', RESEED, ' + CAST(@maxId AS NVARCHAR(12)) + N') WITH NO_INFOMSGS';
    EXEC (@sql);
    FETCH NEXT FROM c INTO @tbl;
END
CLOSE c;
DEALLOCATE c;

DECLARE @nextRef INT = (SELECT ISNULL(MAX(CAST(RIGHT(ReferenceNo, 6) AS INT)), 1000) + 1 FROM dbo.StockTransactions);
SET @sql = N'ALTER SEQUENCE dbo.seq_StockTransactionRef RESTART WITH ' + CAST(@nextRef AS NVARCHAR(12));
EXEC (@sql);

SET @n = N'Counters: the ledger identity and the slip-number sequence continue right after the seed (no gaps left by the tests)';
INSERT @R VALUES (@n, CASE WHEN IDENT_CURRENT('dbo.StockTransactions') = (SELECT MAX(Id) FROM dbo.StockTransactions)
                            AND (SELECT CAST(current_value AS INT) FROM sys.sequences WHERE name = N'seq_StockTransactionRef') = @nextRef THEN 1 ELSE 0 END);

/* =====================================================================
   REPORT
   ===================================================================== */
DECLARE @line NVARCHAR(400), @ok BIT, @pass INT = 0, @fail INT = 0;
DECLARE r CURSOR LOCAL FAST_FORWARD FOR SELECT Name, Ok FROM @R ORDER BY Id;
OPEN r;
FETCH NEXT FROM r INTO @line, @ok;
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
    FETCH NEXT FROM r INTO @line, @ok;
END
CLOSE r;
DEALLOCATE r;

PRINT N'';
PRINT CONCAT(N'SUMMARY: ', @pass, N' passed, ', @fail, N' failed, ', @pass + @fail, N' total');
