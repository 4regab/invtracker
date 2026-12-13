/* =====================================================================
   INVENTORY TRACKER  -  database build script
   Small hardware and home-supply store (Metro Manila, prices in PHP)

   Run:  sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql

   The script is idempotent: it drops InventoryTrackerDb if it exists,
   then rebuilds everything. Sections:
     1a Sequences   1 Tables   2 Indexes   3 Views   4 Stored procedures
     4b Triggers    5 Seed data

   What is built: 6 tables, 9 views, 33 stored procedures (17 write, 16 read),
   1 trigger, 1 sequence.

   Design rules the app follows:
     - The app calls ONLY stored procedures (sp_*), by name. There is no SQL text in C#.
     - Read procedures SELECT only from the vw_* views, with ONE exception:
       sp_GetAdminForLogin reads dbo.Admins directly, because it must return the
       password hash and no view ever exposes the hash. (Proof:
       sys.sql_expression_dependencies lists no other read procedure that
       references a table.) Write procedures change the tables.
     - The app login (invtracker_app, see security.sql) can only EXECUTE the procedures.
       It has no SELECT right on any table or view; the procedures reach them
       through ownership chaining.
     - Business errors use THROW with numbers 50001-50099:
         50001 not found          50002 duplicate        50003 not enough stock
         50004 in use             50005 invalid input    50006 product archived
         50007 stock history is read-only (trigger)

   Notes for the reader
     - Times are the server's local time (Manila, UTC+8). Columns are DATETIME2(0)
       with DEFAULT SYSDATETIME().
     - Collation: the server default (SQL_Latin1_General_CP1_CI_AS) is kept on purpose.
       It is case-insensitive, so "Hand Tools" and "hand tools" count as the same
       name and the UNIQUE constraints block both. All text columns that hold
       people-typed text are NVARCHAR (Unicode).
     - Recovery model: FULL (log backups are taken by database\backup.sql).
     - Whitespace: "blank" means only space, tab, line feed, carriage return or
       non-breaking space (NBSP). Every not-blank check strips all five.
   ===================================================================== */

USE master;
GO

IF DB_ID(N'InventoryTrackerDb') IS NOT NULL
BEGIN
    -- Kick out any open connections so the drop cannot be blocked.
    ALTER DATABASE InventoryTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE InventoryTrackerDb;
END
GO

CREATE DATABASE InventoryTrackerDb;
GO

-- FULL recovery: the transaction log is kept until it is backed up (see backup.sql).
ALTER DATABASE InventoryTrackerDb SET RECOVERY FULL;
GO

USE InventoryTrackerDb;
GO

/* =====================================================================
   1a. SEQUENCES
   Created before the tables because a column DEFAULT uses it.
   ===================================================================== */

/* ---------------------------------------------------------------------
   seq_StockTransactionRef
   Purpose : Hands out the number in the printed movement slip
             ("TX-001001", "TX-001002", ...). StockTransactions.ReferenceNo
             takes its value from here through a DEFAULT constraint.
   Why     : The ledger has no natural business key. A slip number is one
             (it is printed on the delivery note or receipt), so it gets a
             real UNIQUE constraint.
   Limits  : 1001 to 999999, no cycling (the number must never repeat),
             NO CACHE so a server restart does not skip numbers. A movement
             that is rolled back still uses up its number, so a gap in the
             slip numbers is possible and harmless.
   Used by : DF_StockTransactions_ReferenceNo (default of the column).
   --------------------------------------------------------------------- */
CREATE SEQUENCE dbo.seq_StockTransactionRef
    AS INT
    START WITH 1001
    INCREMENT BY 1
    MINVALUE 1001
    MAXVALUE 999999
    NO CYCLE
    NO CACHE;
GO

/* =====================================================================
   1. TABLES
   Every constraint is named: PK_ / FK_ / UQ_ / DF_ / CK_
   CHECK names follow one style: CK_<Table>_<Column> (or CK_<Table>_<Rule>).
   ===================================================================== */

/* ---------------------------------------------------------------------
   Admins: staff accounts that can log in and record stock movements.
   Only a password HASH is stored, never the password.
   IsActive = 0 means the account is disabled (it cannot log in); the row
   is kept because stock movements still point at it.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Admins
(
    Id           INT IDENTITY(1,1) NOT NULL,
    FullName     NVARCHAR(100)     NOT NULL,
    Email        NVARCHAR(255)     NOT NULL,
    PasswordHash NVARCHAR(255)     NOT NULL,
    -- Defaults: the account starts active; the creation time is filled in automatically.
    IsActive     BIT               NOT NULL CONSTRAINT DF_Admins_IsActive  DEFAULT 1,
    CreatedAt    DATETIME2(0)      NOT NULL CONSTRAINT DF_Admins_CreatedAt DEFAULT SYSDATETIME(),

    -- Primary key: one row per admin.
    CONSTRAINT PK_Admins PRIMARY KEY CLUSTERED (Id),
    -- Unique: an email can belong to only one admin (it is the login name).
    CONSTRAINT UQ_Admins_Email UNIQUE (Email),
    -- Checks: name and password hash cannot be blank; the email must be a valid email shape.
    CONSTRAINT CK_Admins_FullName     CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM FullName)) > 0),
    CONSTRAINT CK_Admins_Email        CHECK (Email LIKE '%_@_%._%' AND Email NOT LIKE '%@%@%' AND Email NOT LIKE '%..%' AND Email NOT LIKE '.%' AND Email NOT LIKE '%.' AND Email NOT LIKE '@%' AND Email NOT LIKE '%@' AND Email NOT LIKE '%@.%' AND Email NOT LIKE '%.@%' AND Email NOT LIKE '%[ ' + CHAR(9) + CHAR(10) + CHAR(13) + NCHAR(160) + ']%'),
    CONSTRAINT CK_Admins_PasswordHash CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM PasswordHash)) > 0)
);
GO

/* ---------------------------------------------------------------------
   Categories: groups of products (Hand Tools, Plumbing, ...).
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Categories
(
    Id          INT IDENTITY(1,1) NOT NULL,
    Name        NVARCHAR(100)     NOT NULL,
    Description NVARCHAR(500)     NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt   DATETIME2(0)      NOT NULL CONSTRAINT DF_Categories_CreatedAt DEFAULT SYSDATETIME(),

    CONSTRAINT PK_Categories PRIMARY KEY CLUSTERED (Id),
    -- Unique: two categories cannot share a name.
    CONSTRAINT UQ_Categories_Name UNIQUE (Name),
    -- Checks: a category must have a real name; the description is empty (NULL) or real text.
    CONSTRAINT CK_Categories_Name        CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Name)) > 0),
    CONSTRAINT CK_Categories_Description CHECK (Description IS NULL OR LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Description)) > 0)
);
GO

/* ---------------------------------------------------------------------
   Suppliers: companies the store buys from. Contact details are optional,
   but when an email or phone is given it must be valid.
   Phone format: "+63 " then digits and spaces only, 14 to 17 characters
   (for example +63 917 842 3306 or +63 2 8721 4410).
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Suppliers
(
    Id            INT IDENTITY(1,1) NOT NULL,
    Name          NVARCHAR(150)     NOT NULL,
    ContactPerson NVARCHAR(100)     NULL,
    Email         NVARCHAR(255)     NULL,
    Phone         NVARCHAR(30)      NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt     DATETIME2(0)      NOT NULL CONSTRAINT DF_Suppliers_CreatedAt DEFAULT SYSDATETIME(),

    CONSTRAINT PK_Suppliers PRIMARY KEY CLUSTERED (Id),
    -- Unique: a supplier company is listed once.
    CONSTRAINT UQ_Suppliers_Name UNIQUE (Name),
    CONSTRAINT CK_Suppliers_Name          CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Name)) > 0),
    CONSTRAINT CK_Suppliers_ContactPerson CHECK (ContactPerson IS NULL OR LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM ContactPerson)) > 0),
    -- Check: email is optional, but if present it must be a valid email shape.
    CONSTRAINT CK_Suppliers_Email         CHECK (Email IS NULL OR (Email LIKE '%_@_%._%' AND Email NOT LIKE '%@%@%' AND Email NOT LIKE '%..%' AND Email NOT LIKE '.%' AND Email NOT LIKE '%.' AND Email NOT LIKE '@%' AND Email NOT LIKE '%@' AND Email NOT LIKE '%@.%' AND Email NOT LIKE '%.@%' AND Email NOT LIKE '%[ ' + CHAR(9) + CHAR(10) + CHAR(13) + NCHAR(160) + ']%')),
    -- Check: phone is optional, but if present it must follow the Philippine format above.
    CONSTRAINT CK_Suppliers_Phone         CHECK (Phone IS NULL OR
                                                 (Phone LIKE '+63 %'
                                                  AND SUBSTRING(Phone, 5, 30) NOT LIKE '%[^0-9 ]%'
                                                  AND LEN(Phone) BETWEEN 14 AND 17))
);
GO

/* ---------------------------------------------------------------------
   Locations: where a movement happened (receiving bay, front store, shelf).
   Stock is tracked per product, as one figure for the whole shop, by design
   for a single-site store. The database does not answer "how many of this
   product are on Shelf A"; it records where each movement took place.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Locations
(
    Id        INT IDENTITY(1,1) NOT NULL,
    Name      NVARCHAR(100)     NOT NULL,
    Section   NVARCHAR(100)     NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt DATETIME2(0)      NOT NULL CONSTRAINT DF_Locations_CreatedAt DEFAULT SYSDATETIME(),

    CONSTRAINT PK_Locations PRIMARY KEY CLUSTERED (Id),
    -- Unique: two locations cannot share a name.
    CONSTRAINT UQ_Locations_Name UNIQUE (Name),
    CONSTRAINT CK_Locations_Name    CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Name)) > 0),
    CONSTRAINT CK_Locations_Section CHECK (Section IS NULL OR LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Section)) > 0)
);
GO

/* ---------------------------------------------------------------------
   Products: the items the store sells.
   CurrentStock is kept in step with StockTransactions by
   sp_RecordStockMovement (the only way stock changes after a product is created;
   sp_AddProduct can set opening stock).
   A product is archived (IsActive = 0), never deleted, so history stays.
   SKU format: 2 letters, dash, 3 letters or digits, dash, 3 letters or digits
   (HT-HAM-016). The first two letters show the category: HT Hand Tools,
   PT Power Tools, FS Fasteners, EL Electrical, PL Plumbing, PA Paint,
   GD Garden, SF Safety Gear.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Products
(
    Id           INT IDENTITY(1,1) NOT NULL,
    SKU          NVARCHAR(50)      NOT NULL,
    Name         NVARCHAR(150)     NOT NULL,
    Description  NVARCHAR(1000)    NULL,
    UnitPrice    DECIMAL(12,2)     NOT NULL,
    -- Defaults: a new product starts with no stock, reorder level 5, and is active.
    CurrentStock INT               NOT NULL CONSTRAINT DF_Products_CurrentStock DEFAULT 0,
    ReorderLevel INT               NOT NULL CONSTRAINT DF_Products_ReorderLevel DEFAULT 5,
    CategoryId   INT               NOT NULL,
    SupplierId   INT               NULL,
    IsActive     BIT               NOT NULL CONSTRAINT DF_Products_IsActive DEFAULT 1,
    CreatedAt    DATETIME2(0)      NOT NULL CONSTRAINT DF_Products_CreatedAt DEFAULT SYSDATETIME(),

    CONSTRAINT PK_Products PRIMARY KEY CLUSTERED (Id),

    -- Foreign keys: every product belongs to a real category; a supplier is optional.
    -- NO ACTION means a category or supplier in use cannot be deleted.
    CONSTRAINT FK_Products_Categories FOREIGN KEY (CategoryId) REFERENCES dbo.Categories (Id) ON DELETE NO ACTION,
    CONSTRAINT FK_Products_Suppliers  FOREIGN KEY (SupplierId) REFERENCES dbo.Suppliers (Id)  ON DELETE NO ACTION,

    -- Unique: the SKU (stock keeping unit code) identifies one product only.
    CONSTRAINT UQ_Products_SKU UNIQUE (SKU),

    -- Checks: SKU shape, real name and description, price from 0.01 up,
    -- stock and reorder level inside sensible limits (they also stop numeric overflow).
    CONSTRAINT CK_Products_SKU          CHECK (SKU LIKE '[A-Z][A-Z]-[A-Z0-9][A-Z0-9][A-Z0-9]-[A-Z0-9][A-Z0-9][A-Z0-9]'),
    CONSTRAINT CK_Products_Name         CHECK (LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Name)) > 0),
    CONSTRAINT CK_Products_Description  CHECK (Description IS NULL OR LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Description)) > 0),
    CONSTRAINT CK_Products_UnitPrice    CHECK (UnitPrice BETWEEN 0.01 AND 9999999.99),
    CONSTRAINT CK_Products_CurrentStock CHECK (CurrentStock BETWEEN 0 AND 1000000),
    CONSTRAINT CK_Products_ReorderLevel CHECK (ReorderLevel BETWEEN 0 AND 100000)
);
GO

/* ---------------------------------------------------------------------
   StockTransactions: the stock ledger. One row for every stock change.
   Rows are only added, never edited (trigger trg_StockTransactions_BlockChanges).
     IN         stock received          (After = Before + Quantity)
     OUT        stock sold or used      (After = Before - Quantity)
     ADJUSTMENT stock count correction  (After may be higher or lower;
                                         Quantity = size of the change)
   StockBefore / StockAfter are an audit snapshot so every row proves
   its own arithmetic.
   ReferenceNo is the printed movement slip number (TX-001001 ...). It is
   filled by a DEFAULT from seq_StockTransactionRef and is UNIQUE.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.StockTransactions
(
    Id              INT IDENTITY(1,1) NOT NULL,
    -- Default: the next slip number from the sequence, for example TX-001001.
    ReferenceNo     VARCHAR(9)        NOT NULL
        CONSTRAINT DF_StockTransactions_ReferenceNo
        DEFAULT (CONCAT('TX-', RIGHT(CONCAT('000000', NEXT VALUE FOR dbo.seq_StockTransactionRef), 6))),
    ProductId       INT               NOT NULL,
    LocationId      INT               NOT NULL,
    AdminId         INT               NOT NULL,
    ChangeType      VARCHAR(10)       NOT NULL,
    QuantityChanged INT               NOT NULL,
    StockBefore     INT               NOT NULL,
    StockAfter      INT               NOT NULL,
    Notes           NVARCHAR(500)     NULL,
    -- Default: time of the movement is filled in automatically.
    CreatedAt       DATETIME2(0)      NOT NULL CONSTRAINT DF_StockTransactions_CreatedAt DEFAULT SYSDATETIME(),

    CONSTRAINT PK_StockTransactions PRIMARY KEY CLUSTERED (Id),

    -- Unique: every movement slip number is used once.
    CONSTRAINT UQ_StockTransactions_ReferenceNo UNIQUE (ReferenceNo),

    -- Foreign keys: a movement must point at a real product, place and admin.
    CONSTRAINT FK_StockTransactions_Products  FOREIGN KEY (ProductId)  REFERENCES dbo.Products (Id)  ON DELETE NO ACTION,
    CONSTRAINT FK_StockTransactions_Locations FOREIGN KEY (LocationId) REFERENCES dbo.Locations (Id) ON DELETE NO ACTION,
    CONSTRAINT FK_StockTransactions_Admins    FOREIGN KEY (AdminId)    REFERENCES dbo.Admins (Id)    ON DELETE NO ACTION,

    -- Checks: the movement must be a positive amount (up to 1,000,000), of a known type,
    -- never leave stock outside 0 to 1,000,000, and the before/after numbers must add up.
    CONSTRAINT CK_StockTransactions_ReferenceNo CHECK (ReferenceNo LIKE 'TX-[0-9][0-9][0-9][0-9][0-9][0-9]'),
    CONSTRAINT CK_StockTransactions_Quantity    CHECK (QuantityChanged BETWEEN 1 AND 1000000),
    CONSTRAINT CK_StockTransactions_ChangeType  CHECK (ChangeType IN ('IN', 'OUT', 'ADJUSTMENT')),
    CONSTRAINT CK_StockTransactions_StockBefore CHECK (StockBefore BETWEEN 0 AND 1000000),
    CONSTRAINT CK_StockTransactions_StockAfter  CHECK (StockAfter  BETWEEN 0 AND 1000000),
    CONSTRAINT CK_StockTransactions_Notes       CHECK (Notes IS NULL OR LEN(TRIM(CHAR(9) + CHAR(10) + CHAR(13) + CHAR(32) + NCHAR(160) FROM Notes)) > 0),
    CONSTRAINT CK_StockTransactions_StockMath   CHECK
    (
           (ChangeType = 'IN'         AND StockAfter = StockBefore + QuantityChanged)
        OR (ChangeType = 'OUT'        AND StockAfter = StockBefore - QuantityChanged)
        OR (ChangeType = 'ADJUSTMENT' AND ABS(StockAfter - StockBefore) = QuantityChanged)
    )
);
GO

/* =====================================================================
   2. INDEXES (nonclustered)
   Primary and unique keys already have indexes. These cover foreign keys
   and the most common history queries.
   ===================================================================== */
CREATE NONCLUSTERED INDEX IX_Products_CategoryId ON dbo.Products (CategoryId);
CREATE NONCLUSTERED INDEX IX_Products_SupplierId ON dbo.Products (SupplierId);
-- Product history, newest first.
CREATE NONCLUSTERED INDEX IX_StockTransactions_ProductId_CreatedAt ON dbo.StockTransactions (ProductId, CreatedAt);
-- "Movements in the last 7 days" and date-sorted history pages.
CREATE NONCLUSTERED INDEX IX_StockTransactions_CreatedAt ON dbo.StockTransactions (CreatedAt);
CREATE NONCLUSTERED INDEX IX_StockTransactions_LocationId ON dbo.StockTransactions (LocationId);
CREATE NONCLUSTERED INDEX IX_StockTransactions_AdminId ON dbo.StockTransactions (AdminId);
GO

/* =====================================================================
   3. VIEWS  (the read procedures select from these)
   ===================================================================== */

/* ---------------------------------------------------------------------
   vw_InventoryOverview
   All products with category, supplier, stock value and stock status.
   Includes archived products; the read procedures filter on IsActive.
   StockStatus: OUT (stock 0), LOW (stock <= reorder level), OK.
   Used by : sp_GetProducts, sp_GetProduct, sp_GetProductStatusCounts, sp_GetDashboardSummary.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_InventoryOverview
AS
SELECT  p.Id            AS ProductId,
        p.SKU,
        p.Name          AS ProductName,
        p.Description,
        p.CategoryId,
        c.Name          AS CategoryName,
        p.SupplierId,
        s.Name          AS SupplierName,
        p.UnitPrice,
        p.CurrentStock,
        p.ReorderLevel,
        CAST(p.UnitPrice * p.CurrentStock AS DECIMAL(18,2)) AS StockValue,
        CAST(CASE WHEN p.CurrentStock = 0                THEN 'OUT'
                  WHEN p.CurrentStock <= p.ReorderLevel  THEN 'LOW'
                  ELSE 'OK' END AS VARCHAR(3))           AS StockStatus,
        p.IsActive,
        p.CreatedAt
FROM    dbo.Products   AS p
JOIN    dbo.Categories AS c ON c.Id = p.CategoryId
LEFT JOIN dbo.Suppliers AS s ON s.Id = p.SupplierId;
GO

/* ---------------------------------------------------------------------
   vw_LowStockAlerts
   Active products at or below their reorder level, with the supplier's
   contact details so staff know whom to call.
   ShortBy = ReorderLevel - CurrentStock. It is 0 when the stock is exactly
   at the reorder level (status LOW, nothing missing yet) and equals the
   reorder level when the product is OUT.
   UnitPrice is the current price. RestockCost = ShortBy x UnitPrice: what it
   costs to buy the missing units at that price (0 when ShortBy is 0).
   Used by : sp_GetLowStockAlerts.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_LowStockAlerts
AS
SELECT  p.Id            AS ProductId,
        p.SKU,
        p.Name          AS ProductName,
        c.Name          AS CategoryName,
        p.SupplierId,
        s.Name          AS SupplierName,
        s.ContactPerson AS SupplierContact,
        s.Email         AS SupplierEmail,
        s.Phone         AS SupplierPhone,
        p.CurrentStock,
        p.ReorderLevel,
        p.ReorderLevel - p.CurrentStock AS ShortBy,
        CAST(CASE WHEN p.CurrentStock = 0 THEN 'OUT' ELSE 'LOW' END AS VARCHAR(3)) AS StockStatus,
        p.UnitPrice,
        CAST((p.ReorderLevel - p.CurrentStock) * p.UnitPrice AS DECIMAL(18,2))     AS RestockCost
FROM    dbo.Products   AS p
JOIN    dbo.Categories AS c ON c.Id = p.CategoryId
LEFT JOIN dbo.Suppliers AS s ON s.Id = p.SupplierId
WHERE   p.IsActive = 1
  AND   p.CurrentStock <= p.ReorderLevel;
GO

/* ---------------------------------------------------------------------
   vw_TransactionHistory
   The full stock ledger with readable names and the slip number.
   SignedQuantity is + for stock added and - for stock removed.
   Used by : sp_GetTransactionHistory, sp_GetTransactionTotals, sp_GetRecentMovements,
             sp_GetDashboardSummary.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_TransactionHistory
AS
SELECT  t.Id            AS TransactionId,
        t.ReferenceNo,
        t.CreatedAt,
        t.ProductId,
        p.SKU,
        p.Name          AS ProductName,
        t.LocationId,
        l.Name          AS LocationName,
        t.AdminId,
        a.FullName      AS AdminName,
        t.ChangeType,
        t.QuantityChanged,
        CASE t.ChangeType
             WHEN 'IN'  THEN  t.QuantityChanged
             WHEN 'OUT' THEN -t.QuantityChanged
             ELSE t.StockAfter - t.StockBefore END AS SignedQuantity,
        t.StockBefore,
        t.StockAfter,
        t.Notes
FROM    dbo.StockTransactions AS t
JOIN    dbo.Products  AS p ON p.Id = t.ProductId
JOIN    dbo.Locations AS l ON l.Id = t.LocationId
JOIN    dbo.Admins    AS a ON a.Id = t.AdminId;
GO

/* ---------------------------------------------------------------------
   vw_CategoryList
   Categories with the number of ACTIVE products in each.
   Used by : sp_GetCategories.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_CategoryList
AS
SELECT  c.Id AS CategoryId,
        c.Name,
        c.Description,
        COUNT(p.Id) AS ProductCount,
        c.CreatedAt
FROM    dbo.Categories AS c
LEFT JOIN dbo.Products AS p ON p.CategoryId = c.Id AND p.IsActive = 1
GROUP BY c.Id, c.Name, c.Description, c.CreatedAt;
GO

/* ---------------------------------------------------------------------
   vw_SupplierList
   Suppliers with the number of ACTIVE products they supply.
   Used by : sp_GetSuppliers.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_SupplierList
AS
SELECT  s.Id AS SupplierId,
        s.Name,
        s.ContactPerson,
        s.Email,
        s.Phone,
        COUNT(p.Id) AS ProductCount,
        s.CreatedAt
FROM    dbo.Suppliers AS s
LEFT JOIN dbo.Products AS p ON p.SupplierId = s.Id AND p.IsActive = 1
GROUP BY s.Id, s.Name, s.ContactPerson, s.Email, s.Phone, s.CreatedAt;
GO

/* ---------------------------------------------------------------------
   vw_LocationList
   Locations with how many stock movements happened there.
   Used by : sp_GetLocations.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_LocationList
AS
SELECT  l.Id AS LocationId,
        l.Name,
        l.Section,
        COUNT(t.Id) AS TransactionCount,
        l.CreatedAt
FROM    dbo.Locations AS l
LEFT JOIN dbo.StockTransactions AS t ON t.LocationId = l.Id
GROUP BY l.Id, l.Name, l.Section, l.CreatedAt;
GO

/* ---------------------------------------------------------------------
   vw_AdminList
   Admin list for the screen, with the active flag.
   Deliberately leaves out PasswordHash.
   Used by : sp_GetAdmins, sp_GetAdminStatus.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_AdminList
AS
SELECT  a.Id AS AdminId,
        a.FullName,
        a.Email,
        a.IsActive,
        a.CreatedAt
FROM    dbo.Admins AS a;
GO

/* ---------------------------------------------------------------------
   vw_StockValueByCategory
   One row per category (empty categories show 0): the number of ACTIVE
   products, their units on hand and their stock value (UnitPrice x stock).
   Used by : sp_GetStockValueByCategory.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_StockValueByCategory
AS
SELECT  c.Id   AS CategoryId,
        c.Name AS CategoryName,
        COUNT(p.Id)                                   AS ActiveProducts,
        ISNULL(SUM(p.CurrentStock), 0)                AS Units,
        CAST(ISNULL(SUM(p.UnitPrice * p.CurrentStock), 0) AS DECIMAL(18,2)) AS StockValue
FROM    dbo.Categories AS c
LEFT JOIN dbo.Products AS p ON p.CategoryId = c.Id AND p.IsActive = 1
GROUP BY c.Id, c.Name;
GO

/* ---------------------------------------------------------------------
   vw_DailyStockFlow
   One row per calendar day that has at least one movement, summed from
   the ledger: units received (IN), units removed (OUT), the net change
   from stock counts (ADJUSTMENT, can be negative) and the number of
   movements. Counts are 0, never NULL. Days with no movement have no
   row here; sp_GetStockFlow fills them in.
   Used by : sp_GetStockFlow.
   --------------------------------------------------------------------- */
CREATE VIEW dbo.vw_DailyStockFlow
AS
SELECT  CAST(t.CreatedAt AS DATE) AS [Day],
        CAST(ISNULL(SUM(CASE WHEN t.ChangeType = 'IN'         THEN t.QuantityChanged ELSE 0 END), 0) AS INT) AS StockIn,
        CAST(ISNULL(SUM(CASE WHEN t.ChangeType = 'OUT'        THEN t.QuantityChanged ELSE 0 END), 0) AS INT) AS StockOut,
        CAST(ISNULL(SUM(CASE WHEN t.ChangeType = 'ADJUSTMENT' THEN t.StockAfter - t.StockBefore ELSE 0 END), 0) AS INT) AS AdjustNet,
        COUNT(*) AS Movements
FROM    dbo.StockTransactions AS t
GROUP BY CAST(t.CreatedAt AS DATE);
GO


/* =====================================================================
   4. STORED PROCEDURES  (the app calls only these)
   Every write proc: NOCOUNT + XACT_ABORT, TRY/CATCH, one transaction,
   trimmed inputs (space, tab, CR, LF and NBSP are removed from both ends),
   friendly THROW messages.
   Text parameters are declared ONE character longer than their column, so
   too-long input is caught and refused with error 50005 instead of being
   silently cut off.
   Read procs: NOCOUNT, validated parameters, no transaction.
   Note: a failing write proc rolls back its own transaction. Do not call a
   write proc inside a larger transaction you still need after a failure.
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_RegisterAdmin
   Purpose : Create a new admin account (active).
   Params  : @FullName, @Email, @PasswordHash (already hashed by the app)
   Result  : one row: AdminId
   Errors  : 50005 blank or too long name/hash, bad or too long email
             50002 email already registered
   Called by: AdminRepository.RegisterAsync on Admins -> Add admin
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RegisterAdmin
    @FullName     NVARCHAR(101),
    @Email        NVARCHAR(256),
    @PasswordHash NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        SET @FullName     = TRIM(@ws FROM @FullName);
        SET @Email        = TRIM(@ws FROM @Email);
        SET @PasswordHash = TRIM(@ws FROM @PasswordHash);

        IF @FullName IS NULL OR LEN(@FullName) = 0
            THROW 50005, 'Full name is required.', 1;
        IF LEN(@FullName) > 100
            THROW 50005, 'Full name is too long (max 100 characters).', 1;
        IF @Email IS NULL OR LEN(@Email) = 0
            THROW 50005, 'Email is required.', 1;
        IF LEN(@Email) > 255
            THROW 50005, 'Email is too long (max 255 characters).', 1;
        IF NOT (@Email LIKE '%_@_%._%' AND @Email NOT LIKE '%@%@%' AND @Email NOT LIKE '%..%' AND @Email NOT LIKE '.%' AND @Email NOT LIKE '%.' AND @Email NOT LIKE '@%' AND @Email NOT LIKE '%@' AND @Email NOT LIKE '%@.%' AND @Email NOT LIKE '%.@%' AND @Email NOT LIKE '%[ ' + CHAR(9) + CHAR(10) + CHAR(13) + NCHAR(160) + ']%')
            THROW 50005, 'Enter a valid email address.', 1;
        IF @PasswordHash IS NULL OR LEN(@PasswordHash) = 0
            THROW 50005, 'Password is required.', 1;
        IF LEN(@PasswordHash) > 255
            THROW 50005, 'Password hash is too long (max 255 characters).', 1;

        IF EXISTS (SELECT 1 FROM dbo.Admins WITH (UPDLOCK, HOLDLOCK) WHERE Email = @Email)
            THROW 50002, 'An admin with this email already exists.', 1;

        INSERT INTO dbo.Admins (FullName, Email, PasswordHash)
        VALUES (@FullName, @Email, @PasswordHash);

        SELECT CAST(SCOPE_IDENTITY() AS INT) AS AdminId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetAdminForLogin
   Purpose : Fetch one admin (with password hash and active flag) so the
             app can check the password and refuse disabled accounts.
             Read-only. The ONE read procedure that reads a table (dbo.Admins)
             instead of a view: it must return PasswordHash, and no view ever
             exposes the hash.
   Params  : @Email
   Result  : 0 or 1 row: Id, FullName, Email, PasswordHash, IsActive
   Errors  : none
   Called by: AdminRepository.ValidateCredentialsAsync on Login
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetAdminForLogin
    @Email NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip

    SELECT a.Id, a.FullName, a.Email, a.PasswordHash, a.IsActive
    FROM   dbo.Admins AS a
    WHERE  a.Email = TRIM(@ws FROM @Email);
END
GO

/* ---------------------------------------------------------------------
   sp_GetAdmins
   Purpose : List all admins for the Admins screen (no password hash).
   Params  : none
   Result  : AdminId, FullName, Email, IsActive, CreatedAt (by name)
   Errors  : none
   Called by: AdminRepository.ListAsync on Admins
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetAdmins
AS
BEGIN
    SET NOCOUNT ON;

    SELECT AdminId, FullName, Email, IsActive, CreatedAt
    FROM   dbo.vw_AdminList
    ORDER BY FullName, AdminId;
END
GO

/* ---------------------------------------------------------------------
   sp_GetAdminStatus
   Purpose : Tell whether an admin still exists and is active. The app asks
             this to sign out a deactivated admin whose session is still
             open. Never returns the password hash. Read-only.
   Params  : @AdminId
   Result  : 0 or 1 row: AdminId, IsActive (no row = the admin does not exist)
   Errors  : none
   Called by: AdminRepository.GetStatusAsync, run by the cookie check and the
              Blazor circuit revalidation in Program.cs (about once a minute)
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetAdminStatus
    @AdminId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT AdminId, IsActive
    FROM   dbo.vw_AdminList
    WHERE  AdminId = @AdminId;
END
GO
/* ---------------------------------------------------------------------
   sp_SetAdminActive
   Purpose : Disable (0) or re-enable (1) an admin account.
             Two guards keep the system usable: you cannot deactivate
             yourself and you cannot deactivate the last active admin.
             Setting the value it already has is allowed and changes nothing.
   Params  : @AdminId (account to change), @IsActive (0 or 1),
             @ActingAdminId (the admin who clicked the button)
   Result  : none
   Errors  : 50005 missing parameter, deactivating yourself,
                   deactivating the last active admin
             50001 admin or acting admin not found
   Called by: AdminRepository.SetActiveAsync on Admins -> Deactivate / Reactivate
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_SetAdminActive
    @AdminId       INT,
    @IsActive      BIT,
    @ActingAdminId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        IF @AdminId IS NULL OR @IsActive IS NULL OR @ActingAdminId IS NULL
            THROW 50005, 'Admin, new status and acting admin are required.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.Admins WITH (UPDLOCK, HOLDLOCK) WHERE Id = @AdminId)
            THROW 50001, 'Admin not found.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Admins WHERE Id = @ActingAdminId)
            THROW 50001, 'Acting admin not found.', 1;

        IF @IsActive = 0
        BEGIN
            IF @AdminId = @ActingAdminId
                THROW 50005, 'You cannot deactivate your own account.', 1;
            -- Lock the other active admins while we check, so two people cannot disable each other at once.
            IF NOT EXISTS (SELECT 1 FROM dbo.Admins WITH (UPDLOCK, HOLDLOCK) WHERE IsActive = 1 AND Id <> @AdminId)
                THROW 50005, 'You cannot deactivate the last active admin.', 1;
        END

        UPDATE dbo.Admins SET IsActive = @IsActive WHERE Id = @AdminId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_ChangeAdminPassword
   Purpose : Replace an admin's password hash.
   Params  : @AdminId, @NewPasswordHash (already hashed by the app)
   Result  : none
   Errors  : 50001 admin not found
             50005 blank or too long hash
   Called by: AdminRepository.ChangePasswordAsync on Admins -> Change password
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_ChangeAdminPassword
    @AdminId         INT,
    @NewPasswordHash NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        SET @NewPasswordHash = TRIM(@ws FROM @NewPasswordHash);

        IF NOT EXISTS (SELECT 1 FROM dbo.Admins WITH (UPDLOCK, HOLDLOCK) WHERE Id = @AdminId)
            THROW 50001, 'Admin not found.', 1;
        IF @NewPasswordHash IS NULL OR LEN(@NewPasswordHash) = 0
            THROW 50005, 'Password is required.', 1;
        IF LEN(@NewPasswordHash) > 255
            THROW 50005, 'Password hash is too long (max 255 characters).', 1;

        UPDATE dbo.Admins SET PasswordHash = @NewPasswordHash WHERE Id = @AdminId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetProducts
   Purpose : Search and filter the product list. Read-only.
   Params  : @Search      text in the SKU or the product name (optional;
                          % _ [ and \ are matched literally)
             @CategoryId  only this category (optional)
             @SupplierId  only this supplier (optional)
             @Status      'OK', 'LOW' or 'OUT' (optional)
             @IsActive    1 = active only (default), 0 = archived only,
                          NULL = all
   Result  : vw_InventoryOverview columns, ordered by ProductName, ProductId
   Errors  : 50005 search text too long, bad status
   Called by: ProductRepository.ListAsync on Products and on the movement product picker
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetProducts
    @Search     NVARCHAR(151) = NULL,
    @CategoryId INT           = NULL,
    @SupplierId INT           = NULL,
    @Status     VARCHAR(4)    = NULL,
    @IsActive   BIT           = 1
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    DECLARE @Like NVARCHAR(500) = NULL;

    SET @Search = NULLIF(TRIM(@ws FROM @Search), N'');
    SET @Status = NULLIF(UPPER(TRIM(@ws FROM @Status)), N'');

    IF LEN(@Search) > 150
        THROW 50005, 'Search text is too long (max 150 characters).', 1;
    IF @Status IS NOT NULL AND @Status NOT IN ('OK', 'LOW', 'OUT')
        THROW 50005, 'Status must be OK, LOW or OUT.', 1;

    IF @Search IS NOT NULL
        SET @Like = N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@Search, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%';

    SELECT ProductId, SKU, ProductName, Description, CategoryId, CategoryName, SupplierId, SupplierName,
           UnitPrice, CurrentStock, ReorderLevel, StockValue, StockStatus, IsActive, CreatedAt
    FROM   dbo.vw_InventoryOverview
    WHERE  (@Like IS NULL OR SKU LIKE @Like ESCAPE N'\' OR ProductName LIKE @Like ESCAPE N'\')
      AND  (@CategoryId IS NULL OR CategoryId = @CategoryId)
      AND  (@SupplierId IS NULL OR SupplierId = @SupplierId)
      AND  (@Status IS NULL OR StockStatus = @Status)
      AND  (@IsActive IS NULL OR IsActive = @IsActive)
    ORDER BY ProductName, ProductId
    OPTION (RECOMPILE);
END
GO

/* ---------------------------------------------------------------------
   sp_GetProduct
   Purpose : Fetch one product (active or archived). Read-only.
   Params  : @ProductId
   Result  : 0 or 1 row with the vw_InventoryOverview columns
   Errors  : none
   Called by: ProductRepository.GetAsync on the Record movement sheet
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetProduct
    @ProductId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT ProductId, SKU, ProductName, Description, CategoryId, CategoryName, SupplierId, SupplierName,
           UnitPrice, CurrentStock, ReorderLevel, StockValue, StockStatus, IsActive, CreatedAt
    FROM   dbo.vw_InventoryOverview
    WHERE  ProductId = @ProductId;
END
GO

/* ---------------------------------------------------------------------
   sp_GetProductStatusCounts
   Purpose : The numbers on the Products status tabs, for the current
             search, category and supplier filters. Read-only.
             AllActive = active products; InStock, Low and OutOfStock split
             the active ones by stock status (OK, LOW, OUT), so
             AllActive = InStock + Low + OutOfStock. Archived counts the
             archived products that match the same filters.
   Params  : @Search      text in the SKU or the product name (optional;
                          % _ [ and \ are matched literally)
             @CategoryId, @SupplierId  (optional)
   Result  : one row: AllActive, InStock, Low, OutOfStock, Archived
             (0 when nothing matches)
   Errors  : 50005 search text too long
   Called by: ProductRepository.GetStatusCountsAsync on Products (tab counts)
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetProductStatusCounts
    @Search     NVARCHAR(151) = NULL,
    @CategoryId INT           = NULL,
    @SupplierId INT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    DECLARE @Like NVARCHAR(500) = NULL;

    SET @Search = NULLIF(TRIM(@ws FROM @Search), N'');

    IF LEN(@Search) > 150
        THROW 50005, 'Search text is too long (max 150 characters).', 1;

    IF @Search IS NOT NULL
        SET @Like = N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@Search, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%';

    SELECT  ISNULL(SUM(CASE WHEN IsActive = 1 THEN 1 ELSE 0 END), 0)                          AS AllActive,
            ISNULL(SUM(CASE WHEN IsActive = 1 AND StockStatus = 'OK'  THEN 1 ELSE 0 END), 0)  AS InStock,
            ISNULL(SUM(CASE WHEN IsActive = 1 AND StockStatus = 'LOW' THEN 1 ELSE 0 END), 0)  AS Low,
            ISNULL(SUM(CASE WHEN IsActive = 1 AND StockStatus = 'OUT' THEN 1 ELSE 0 END), 0)  AS OutOfStock,
            ISNULL(SUM(CASE WHEN IsActive = 0 THEN 1 ELSE 0 END), 0)                          AS Archived
    FROM    dbo.vw_InventoryOverview
    WHERE   (@Like IS NULL OR SKU LIKE @Like ESCAPE N'\' OR ProductName LIKE @Like ESCAPE N'\')
      AND   (@CategoryId IS NULL OR CategoryId = @CategoryId)
      AND   (@SupplierId IS NULL OR SupplierId = @SupplierId)
    OPTION (RECOMPILE);
END
GO
/* ---------------------------------------------------------------------
   sp_AddProduct
   Purpose : Add a product. If @InitialStock > 0 it also writes an 'IN'
             movement "Opening stock" in the same transaction.
   Params  : @SKU (shape HT-HAM-016), @Name, @Description (optional),
             @UnitPrice (0.01 to 9,999,999.99), @ReorderLevel (0 to 100,000),
             @CategoryId, @SupplierId (optional),
             @InitialStock (0 to 1,000,000, default 0),
             @LocationId and @AdminId (both required when @InitialStock > 0;
             when given they must exist and the admin must be active)
   Result  : one row: ProductId
   Errors  : 50005 blank/too long/badly shaped SKU or name, price or reorder
                   level or stock out of range, missing location/admin when
                   opening stock is given, deactivated admin
             50001 category, supplier, location or admin not found
             50002 SKU already used
   Called by: ProductRepository.AddAsync on Products -> Add product
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddProduct
    @SKU          NVARCHAR(51),
    @Name         NVARCHAR(151),
    @Description  NVARCHAR(1001) = NULL,
    @UnitPrice    DECIMAL(12,2),
    @ReorderLevel INT,
    @CategoryId   INT,
    @SupplierId   INT = NULL,
    @InitialStock INT = 0,
    @LocationId   INT = NULL,
    @AdminId      INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);
        DECLARE @NewId INT;
        DECLARE @AdminActive BIT;

        SET @SKU          = TRIM(@ws FROM @SKU);
        SET @Name         = TRIM(@ws FROM @Name);
        SET @Description  = NULLIF(TRIM(@ws FROM @Description), N'');
        SET @InitialStock = ISNULL(@InitialStock, 0);

        IF @SKU IS NULL OR LEN(@SKU) = 0
            THROW 50005, 'SKU is required.', 1;
        IF LEN(@SKU) > 50
            THROW 50005, 'SKU is too long (max 50 characters).', 1;
        IF @SKU NOT LIKE '[A-Z][A-Z]-[A-Z0-9][A-Z0-9][A-Z0-9]-[A-Z0-9][A-Z0-9][A-Z0-9]'
            THROW 50005, 'SKU must look like HT-HAM-016 (two letters, a dash, three letters or digits, a dash, three letters or digits).', 1;
        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Product name is required.', 1;
        IF LEN(@Name) > 150
            THROW 50005, 'Product name is too long (max 150 characters).', 1;
        IF LEN(@Description) > 1000
            THROW 50005, 'Description is too long (max 1000 characters).', 1;
        IF @UnitPrice IS NULL OR @UnitPrice < 0.01 OR @UnitPrice > 9999999.99
            THROW 50005, 'Unit price is required and must be between 0.01 and 9,999,999.99.', 1;
        IF @ReorderLevel IS NULL OR @ReorderLevel < 0 OR @ReorderLevel > 100000
            THROW 50005, 'Reorder level is required and must be between 0 and 100,000.', 1;
        IF @InitialStock < 0 OR @InitialStock > 1000000
            THROW 50005, 'Opening stock must be between 0 and 1,000,000.', 1;

        IF @CategoryId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;
        IF @SupplierId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;

        IF @InitialStock > 0 AND (@LocationId IS NULL OR @AdminId IS NULL)
            THROW 50005, 'Location and admin are required when opening stock is entered.', 1;
        IF @LocationId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @LocationId)
            THROW 50001, 'Location not found.', 1;
        IF @AdminId IS NOT NULL
        BEGIN
            SELECT @AdminActive = IsActive FROM dbo.Admins WHERE Id = @AdminId;
            IF @AdminActive IS NULL
                THROW 50001, 'Admin not found.', 1;
            IF @AdminActive = 0 AND @InitialStock > 0
                THROW 50005, 'This admin account is deactivated and cannot record stock.', 1;
        END

        IF EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE SKU = @SKU)
        BEGIN
            SET @Msg = CONCAT('A product with SKU "', @SKU, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        INSERT INTO dbo.Products (SKU, Name, Description, UnitPrice, CurrentStock, ReorderLevel, CategoryId, SupplierId)
        VALUES (@SKU, @Name, @Description, @UnitPrice, @InitialStock, @ReorderLevel, @CategoryId, @SupplierId);

        SET @NewId = CAST(SCOPE_IDENTITY() AS INT);

        IF @InitialStock > 0
            INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes)
            VALUES (@NewId, @LocationId, @AdminId, 'IN', @InitialStock, 0, @InitialStock, 'Opening stock');

        SELECT @NewId AS ProductId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateProduct
   Purpose : Edit product details. Never changes stock (use
             sp_RecordStockMovement for that). Archived products can be
             edited too (for example to fix a typo before restoring).
   Params  : @ProductId, @SKU, @Name, @Description (optional), @UnitPrice,
             @ReorderLevel, @CategoryId, @SupplierId (optional)
   Result  : none
   Errors  : 50001 product, category or supplier not found
             50005 blank/too long/badly shaped SKU or name, price or reorder
                   level out of range
             50002 SKU already used by another product
   Called by: ProductRepository.UpdateAsync on Products -> Edit product
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateProduct
    @ProductId    INT,
    @SKU          NVARCHAR(51),
    @Name         NVARCHAR(151),
    @Description  NVARCHAR(1001) = NULL,
    @UnitPrice    DECIMAL(12,2),
    @ReorderLevel INT,
    @CategoryId   INT,
    @SupplierId   INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @SKU         = TRIM(@ws FROM @SKU);
        SET @Name        = TRIM(@ws FROM @Name);
        SET @Description = NULLIF(TRIM(@ws FROM @Description), N'');

        IF NOT EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId)
            THROW 50001, 'Product not found.', 1;

        IF @SKU IS NULL OR LEN(@SKU) = 0
            THROW 50005, 'SKU is required.', 1;
        IF LEN(@SKU) > 50
            THROW 50005, 'SKU is too long (max 50 characters).', 1;
        IF @SKU NOT LIKE '[A-Z][A-Z]-[A-Z0-9][A-Z0-9][A-Z0-9]-[A-Z0-9][A-Z0-9][A-Z0-9]'
            THROW 50005, 'SKU must look like HT-HAM-016 (two letters, a dash, three letters or digits, a dash, three letters or digits).', 1;
        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Product name is required.', 1;
        IF LEN(@Name) > 150
            THROW 50005, 'Product name is too long (max 150 characters).', 1;
        IF LEN(@Description) > 1000
            THROW 50005, 'Description is too long (max 1000 characters).', 1;
        IF @UnitPrice IS NULL OR @UnitPrice < 0.01 OR @UnitPrice > 9999999.99
            THROW 50005, 'Unit price is required and must be between 0.01 and 9,999,999.99.', 1;
        IF @ReorderLevel IS NULL OR @ReorderLevel < 0 OR @ReorderLevel > 100000
            THROW 50005, 'Reorder level is required and must be between 0 and 100,000.', 1;

        IF @CategoryId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;
        IF @SupplierId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE SKU = @SKU AND Id <> @ProductId)
        BEGIN
            SET @Msg = CONCAT('Another product already uses SKU "', @SKU, '".');
            THROW 50002, @Msg, 1;
        END

        UPDATE dbo.Products
        SET    SKU          = @SKU,
               Name         = @Name,
               Description  = @Description,
               UnitPrice    = @UnitPrice,
               ReorderLevel = @ReorderLevel,
               CategoryId   = @CategoryId,
               SupplierId   = @SupplierId
        WHERE  Id = @ProductId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_ArchiveProduct
   Purpose : Hide a product from daily use (IsActive = 0). History is kept.
   Params  : @ProductId
   Result  : none
   Errors  : 50001 product not found
             50005 product is already archived (nothing to do)
   Called by: ProductRepository.ArchiveAsync on Products -> Archive
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_ArchiveProduct
    @ProductId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @IsActive BIT;

        SELECT @IsActive = IsActive FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId;

        IF @IsActive IS NULL
            THROW 50001, 'Product not found.', 1;
        IF @IsActive = 0
            THROW 50005, 'This product is already archived.', 1;

        UPDATE dbo.Products SET IsActive = 0 WHERE Id = @ProductId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_RestoreProduct
   Purpose : Bring an archived product back (IsActive = 1).
   Params  : @ProductId
   Result  : none
   Errors  : 50001 product not found
             50005 product is already active (nothing to do)
   Called by: ProductRepository.RestoreAsync on Products -> Restore
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RestoreProduct
    @ProductId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @IsActive BIT;

        SELECT @IsActive = IsActive FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId;

        IF @IsActive IS NULL
            THROW 50001, 'Product not found.', 1;
        IF @IsActive = 1
            THROW 50005, 'This product is already active.', 1;

        UPDATE dbo.Products SET IsActive = 1 WHERE Id = @ProductId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_RecordStockMovement
   Purpose : The only way stock changes after a product is created (sp_AddProduct
             can set opening stock). Locks the product row, works out
             the new stock, updates the product and writes the ledger row
             (the ReferenceNo slip number is filled by the table DEFAULT),
             all in one transaction.
   Params  : @ProductId, @LocationId, @AdminId (must be an active admin)
             @ChangeType  'IN', 'OUT' or 'ADJUSTMENT' (any letter case)
             @Quantity    amount for IN / OUT (1 to 1,000,000). Ignored for ADJUSTMENT.
             @CountedStock  for ADJUSTMENT: the new counted total
                            (0 to 1,000,000 and different from current stock).
                            Ignored for IN / OUT.
             @Notes       optional, max 500 characters
   Result  : one row: TransactionId, StockBefore, StockAfter, ReferenceNo
   Errors  : 50005 bad type, missing/zero/too big quantity, bad counted stock,
                   counted stock equals current stock, stock would go above
                   1,000,000, too long notes, deactivated admin
             50001 product, location or admin not found
             50006 product is archived
             50003 OUT quantity is more than the stock on hand
   Called by: StockRepository.RecordMovementAsync on the Record movement sheet
              (top bar, Dashboard Stock in/out, Low stock, Product rows)
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RecordStockMovement
    @ProductId    INT,
    @LocationId   INT,
    @AdminId      INT,
    @ChangeType   VARCHAR(11),
    @Quantity     INT = NULL,
    @CountedStock INT = NULL,
    @Notes        NVARCHAR(501) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg         NVARCHAR(2048);
        DECLARE @Before      INT;
        DECLARE @After       INT;
        DECLARE @Qty         INT;
        DECLARE @IsActive    BIT;
        DECLARE @AdminActive BIT;
        DECLARE @PName       NVARCHAR(150);
        DECLARE @NewTxId     INT;
        DECLARE @Ref         VARCHAR(9);
        DECLARE @MaxStock    INT = 1000000;

        SET @ChangeType = UPPER(TRIM(@ws FROM @ChangeType));
        SET @Notes      = NULLIF(TRIM(@ws FROM @Notes), N'');

        IF @ChangeType IS NULL OR @ChangeType NOT IN ('IN', 'OUT', 'ADJUSTMENT')
            THROW 50005, 'Change type must be IN, OUT or ADJUSTMENT.', 1;
        IF LEN(@Notes) > 500
            THROW 50005, 'Notes are too long (max 500 characters).', 1;

        -- Lock the product row so two people cannot change its stock at once.
        SELECT @Before = CurrentStock, @IsActive = IsActive, @PName = Name
        FROM   dbo.Products WITH (UPDLOCK, HOLDLOCK)
        WHERE  Id = @ProductId;

        IF @Before IS NULL
            THROW 50001, 'Product not found.', 1;
        IF @IsActive = 0
            THROW 50006, 'This product is archived. Restore it before recording stock movements.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @LocationId)
            THROW 50001, 'Location not found.', 1;

        SELECT @AdminActive = IsActive FROM dbo.Admins WHERE Id = @AdminId;
        IF @AdminActive IS NULL
            THROW 50001, 'Admin not found.', 1;
        IF @AdminActive = 0
            THROW 50005, 'This admin account is deactivated and cannot record stock.', 1;

        IF @ChangeType = 'ADJUSTMENT'
        BEGIN
            IF @CountedStock IS NULL OR @CountedStock < 0
                THROW 50005, 'Counted stock is required and cannot be negative.', 1;
            IF @CountedStock > @MaxStock
                THROW 50005, 'Counted stock cannot be more than 1,000,000 units.', 1;
            IF @CountedStock = @Before
            BEGIN
                SET @Msg = CONCAT('Counted stock is the same as the current stock (', @Before, '). Nothing to adjust.');
                THROW 50005, @Msg, 1;
            END
            SET @After = @CountedStock;
            SET @Qty   = ABS(@After - @Before);
        END
        ELSE
        BEGIN
            IF @Quantity IS NULL OR @Quantity <= 0
                THROW 50005, 'Quantity must be greater than zero.', 1;
            IF @Quantity > @MaxStock
                THROW 50005, 'Quantity cannot be more than 1,000,000 units.', 1;
            SET @Qty = @Quantity;

            IF @ChangeType = 'OUT' AND @Qty > @Before
            BEGIN
                SET @Msg = CONCAT('Not enough stock. Only ', @Before, ' unit(s) of "', @PName, '" available, but ', @Qty, ' requested.');
                THROW 50003, @Msg, 1;
            END

            -- BIGINT sum: IN must never push stock past the 1,000,000 limit (and never overflow INT).
            IF @ChangeType = 'IN' AND CAST(@Before AS BIGINT) + @Qty > @MaxStock
            BEGIN
                SET @Msg = CONCAT('Stock cannot go above 1,000,000 units. "', @PName, '" has ', @Before, ' now.');
                THROW 50005, @Msg, 1;
            END

            SET @After = CASE WHEN @ChangeType = 'IN' THEN @Before + @Qty ELSE @Before - @Qty END;
        END

        UPDATE dbo.Products SET CurrentStock = @After WHERE Id = @ProductId;

        INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes)
        VALUES (@ProductId, @LocationId, @AdminId, @ChangeType, @Qty, @Before, @After, @Notes);

        SET @NewTxId = CAST(SCOPE_IDENTITY() AS INT);
        SELECT @Ref = ReferenceNo FROM dbo.StockTransactions WHERE Id = @NewTxId;

        SELECT @NewTxId AS TransactionId, @Before AS StockBefore, @After AS StockAfter, @Ref AS ReferenceNo;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetLowStockAlerts
   Purpose : Active products at or below their reorder level, with the
             supplier contact. OUT products come first, then the biggest
             shortfall. Read-only.
   Params  : none
   Result  : vw_LowStockAlerts columns (including UnitPrice and RestockCost =
             ShortBy x UnitPrice), ordered OUT first, ShortBy DESC, ProductName
   Errors  : none
   Called by: StockRepository.GetLowStockAsync on Low stock, the Dashboard
              Needs reorder panel and the sidebar badge
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetLowStockAlerts
AS
BEGIN
    SET NOCOUNT ON;

    SELECT ProductId, SKU, ProductName, CategoryName, SupplierId, SupplierName, SupplierContact,
           SupplierEmail, SupplierPhone, CurrentStock, ReorderLevel, ShortBy, StockStatus, UnitPrice, RestockCost
    FROM   dbo.vw_LowStockAlerts
    ORDER BY CASE StockStatus WHEN 'OUT' THEN 0 ELSE 1 END, ShortBy DESC, ProductName, ProductId;
END
GO

/* ---------------------------------------------------------------------
   sp_GetTransactionHistory
   Purpose : Search, filter and page the stock ledger, newest first.
             Read-only.
   Params  : @Search      text in the SKU, product name, notes or reference
                          number (optional; % _ [ and \ are matched literally)
             @ChangeType  'IN', 'OUT' or 'ADJUSTMENT' (optional)
             @ProductId, @LocationId   (optional)
             @FromDate, @ToDate        both days included (optional)
             @PageNumber  1 or more (default 1)
             @PageSize    1 to 1000 (default 20); 0 = all rows (for the CSV export)
   Result  : vw_TransactionHistory columns + TotalCount (all rows that match,
             before paging), ordered CreatedAt DESC, TransactionId DESC
   Errors  : 50005 bad change type, page number or page size, search text
                   too long, @FromDate after @ToDate
   Called by: StockRepository.GetTransactionsAsync on Stock movements;
              StockRepository.ListTransactionsAsync on the CSV export
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetTransactionHistory
    @Search     NVARCHAR(151) = NULL,
    @ChangeType VARCHAR(11)   = NULL,
    @ProductId  INT           = NULL,
    @LocationId INT           = NULL,
    @FromDate   DATE          = NULL,
    @ToDate     DATE          = NULL,
    @PageNumber INT           = 1,
    @PageSize   INT           = 20
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    DECLARE @Like   NVARCHAR(500) = NULL;
    DECLARE @Offset BIGINT;
    DECLARE @Fetch  BIGINT;

    SET @Search     = NULLIF(TRIM(@ws FROM @Search), N'');
    SET @ChangeType = NULLIF(UPPER(TRIM(@ws FROM @ChangeType)), N'');

    IF LEN(@Search) > 150
        THROW 50005, 'Search text is too long (max 150 characters).', 1;
    IF @ChangeType IS NOT NULL AND @ChangeType NOT IN ('IN', 'OUT', 'ADJUSTMENT')
        THROW 50005, 'Change type must be IN, OUT or ADJUSTMENT.', 1;
    IF @FromDate IS NOT NULL AND @ToDate IS NOT NULL AND @FromDate > @ToDate
        THROW 50005, 'The from date cannot be after the to date.', 1;
    IF @PageNumber IS NULL OR @PageNumber < 1
        THROW 50005, 'Page number must be 1 or more.', 1;
    IF @PageSize IS NULL OR @PageSize < 0 OR @PageSize > 1000
        THROW 50005, 'Page size must be from 0 (all rows) to 1000.', 1;

    IF @Search IS NOT NULL
        SET @Like = N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@Search, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%';

    SET @Offset = CASE WHEN @PageSize = 0 THEN 0 ELSE (CAST(@PageNumber AS BIGINT) - 1) * @PageSize END;
    SET @Fetch  = CASE WHEN @PageSize = 0 THEN 2147483647 ELSE @PageSize END;

    SELECT TransactionId, ReferenceNo, CreatedAt, ProductId, SKU, ProductName, LocationId, LocationName,
           AdminId, AdminName, ChangeType, QuantityChanged, SignedQuantity, StockBefore, StockAfter, Notes,
           COUNT(*) OVER () AS TotalCount
    FROM   dbo.vw_TransactionHistory
    WHERE  (@Like IS NULL OR SKU LIKE @Like ESCAPE N'\' OR ProductName LIKE @Like ESCAPE N'\'
                          OR Notes LIKE @Like ESCAPE N'\' OR ReferenceNo LIKE @Like ESCAPE N'\')
      AND  (@ChangeType IS NULL OR ChangeType = @ChangeType)
      AND  (@ProductId  IS NULL OR ProductId  = @ProductId)
      AND  (@LocationId IS NULL OR LocationId = @LocationId)
      AND  (@FromDate   IS NULL OR CreatedAt >= @FromDate)
      AND  (@ToDate     IS NULL OR CAST(CreatedAt AS DATE) <= @ToDate)
    ORDER BY CreatedAt DESC, TransactionId DESC
    OFFSET @Offset ROWS FETCH NEXT @Fetch ROWS ONLY
    OPTION (RECOMPILE);
END
GO

/* ---------------------------------------------------------------------
   sp_GetTransactionTotals
   Purpose : The summary line above the Stock movements table: totals for
             every row that matches the filters (all pages, not just the
             visible one). Same filters and the same rules as
             sp_GetTransactionHistory, without paging. Read-only.
   Params  : @Search      text in the SKU, product name, notes or reference
                          number (optional; % _ [ and \ are matched literally)
             @ChangeType  'IN', 'OUT' or 'ADJUSTMENT' (optional)
             @ProductId, @LocationId   (optional)
             @FromDate, @ToDate        both days included (optional)
   Result  : one row: InUnits, InCount, OutUnits, OutCount, AdjustNet
             (signed, can be negative), AdjustCount, Movements (all matching
             rows). Every number is 0 when nothing matches.
   Errors  : 50005 bad change type, search text too long, @FromDate after @ToDate
   Called by: StockRepository.GetTransactionTotalsAsync on Stock movements
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetTransactionTotals
    @Search     NVARCHAR(151) = NULL,
    @ChangeType VARCHAR(11)   = NULL,
    @ProductId  INT           = NULL,
    @LocationId INT           = NULL,
    @FromDate   DATE          = NULL,
    @ToDate     DATE          = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    DECLARE @Like NVARCHAR(500) = NULL;

    SET @Search     = NULLIF(TRIM(@ws FROM @Search), N'');
    SET @ChangeType = NULLIF(UPPER(TRIM(@ws FROM @ChangeType)), N'');

    IF LEN(@Search) > 150
        THROW 50005, 'Search text is too long (max 150 characters).', 1;
    IF @ChangeType IS NOT NULL AND @ChangeType NOT IN ('IN', 'OUT', 'ADJUSTMENT')
        THROW 50005, 'Change type must be IN, OUT or ADJUSTMENT.', 1;
    IF @FromDate IS NOT NULL AND @ToDate IS NOT NULL AND @FromDate > @ToDate
        THROW 50005, 'The from date cannot be after the to date.', 1;

    IF @Search IS NOT NULL
        SET @Like = N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@Search, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%';

    SELECT  ISNULL(SUM(CASE WHEN ChangeType = 'IN'         THEN QuantityChanged ELSE 0 END), 0) AS InUnits,
            ISNULL(SUM(CASE WHEN ChangeType = 'IN'         THEN 1 ELSE 0 END), 0)               AS InCount,
            ISNULL(SUM(CASE WHEN ChangeType = 'OUT'        THEN QuantityChanged ELSE 0 END), 0) AS OutUnits,
            ISNULL(SUM(CASE WHEN ChangeType = 'OUT'        THEN 1 ELSE 0 END), 0)               AS OutCount,
            ISNULL(SUM(CASE WHEN ChangeType = 'ADJUSTMENT' THEN SignedQuantity ELSE 0 END), 0)  AS AdjustNet,
            ISNULL(SUM(CASE WHEN ChangeType = 'ADJUSTMENT' THEN 1 ELSE 0 END), 0)               AS AdjustCount,
            COUNT(*)                                                                     AS Movements
    FROM    dbo.vw_TransactionHistory
    WHERE   (@Like IS NULL OR SKU LIKE @Like ESCAPE N'\' OR ProductName LIKE @Like ESCAPE N'\'
                           OR Notes LIKE @Like ESCAPE N'\' OR ReferenceNo LIKE @Like ESCAPE N'\')
      AND   (@ChangeType IS NULL OR ChangeType = @ChangeType)
      AND   (@ProductId  IS NULL OR ProductId  = @ProductId)
      AND   (@LocationId IS NULL OR LocationId = @LocationId)
      AND   (@FromDate   IS NULL OR CreatedAt >= @FromDate)
      AND   (@ToDate     IS NULL OR CAST(CreatedAt AS DATE) <= @ToDate)
    OPTION (RECOMPILE);
END
GO
/* ---------------------------------------------------------------------
   sp_GetRecentMovements
   Purpose : The latest stock movements, newest first. Read-only.
   Params  : @Count  how many rows, 1 to 100 (default 8)
   Result  : vw_TransactionHistory columns, ordered CreatedAt DESC, TransactionId DESC
   Errors  : 50005 count outside 1 to 100
   Called by: DashboardRepository.GetRecentMovementsAsync on Dashboard
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetRecentMovements
    @Count INT = 8
AS
BEGIN
    SET NOCOUNT ON;

    IF @Count IS NULL OR @Count < 1 OR @Count > 100
        THROW 50005, 'Count must be from 1 to 100.', 1;

    SELECT TOP (@Count)
           TransactionId, ReferenceNo, CreatedAt, ProductId, SKU, ProductName, LocationId, LocationName,
           AdminId, AdminName, ChangeType, QuantityChanged, SignedQuantity, StockBefore, StockAfter, Notes
    FROM   dbo.vw_TransactionHistory
    ORDER BY CreatedAt DESC, TransactionId DESC;
END
GO

/* ---------------------------------------------------------------------
   sp_GetStockValueByCategory
   Purpose : Stock value per category for the dashboard chart (active
             products only; empty categories show 0). Read-only.
   Params  : none
   Result  : CategoryId, CategoryName, ActiveProducts, Units, StockValue,
             ordered StockValue DESC, CategoryName
   Errors  : none
   Called by: DashboardRepository.GetValueByCategoryAsync on Dashboard
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetStockValueByCategory
AS
BEGIN
    SET NOCOUNT ON;

    SELECT CategoryId, CategoryName, ActiveProducts, Units, StockValue
    FROM   dbo.vw_StockValueByCategory
    ORDER BY StockValue DESC, CategoryName;
END
GO

/* ---------------------------------------------------------------------
   sp_GetStockFlow
   Purpose : Units in, units out and net count changes per day for the
             Stock flow chart on the Dashboard. Returns one row for EVERY
             day of the period, today included. A day with no movement
             shows 0 in every column. Read-only.
             The days are counted from the server's date today, so the
             rows change as time passes.
   Params  : @Days  how many days to return, 1 to 90 (default 14)
   Result  : @Days rows, oldest first: Day, StockIn, StockOut, AdjustNet,
             Movements (reads vw_DailyStockFlow)
   Errors  : 50005 @Days is missing or outside 1 to 90
   Called by: DashboardRepository.GetStockFlowAsync on Dashboard (Stock flow)
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetStockFlow
    @Days INT = 14
AS
BEGIN
    SET NOCOUNT ON;

    IF @Days IS NULL OR @Days < 1 OR @Days > 90
        THROW 50005, 'Days must be from 1 to 90.', 1;

    DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE);

    -- A small counting list 0, 1, 2, ... @Days - 1 (at most 90 steps, under the default limit of 100).
    WITH n AS
    (
        SELECT 0 AS i
        UNION ALL
        SELECT i + 1 FROM n WHERE i + 1 < @Days
    )
    SELECT  d.[Day],
            ISNULL(f.StockIn,   0) AS StockIn,
            ISNULL(f.StockOut,  0) AS StockOut,
            ISNULL(f.AdjustNet, 0) AS AdjustNet,
            ISNULL(f.Movements, 0) AS Movements
    FROM    (SELECT DATEADD(DAY, -i, @Today) AS [Day] FROM n) AS d
    LEFT JOIN dbo.vw_DailyStockFlow AS f ON f.[Day] = d.[Day]
    ORDER BY d.[Day];
END
GO
/* ---------------------------------------------------------------------
   sp_GetDashboardSummary
   Purpose : Headline numbers for the dashboard. Read-only. Reads only
             views (vw_InventoryOverview and vw_TransactionHistory).
             Product figures count ACTIVE products only.
             LowStockCount counts products that need reordering: LOW plus
             OUT (so it is larger than the number of LOW products alone).
   Params  : none
   Result  : one row: TotalActiveProducts, TotalStockUnits,
             TotalInventoryValue, LowStockCount (LOW + OUT),
             OutOfStockCount, MovementsLast7Days
   Errors  : none
   Called by: DashboardRepository.GetSummaryAsync on Dashboard
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetDashboardSummary
AS
BEGIN
    SET NOCOUNT ON;

    SELECT  COUNT(*)                                                        AS TotalActiveProducts,
            ISNULL(SUM(o.CurrentStock), 0)                                  AS TotalStockUnits,
            CAST(ISNULL(SUM(o.StockValue), 0) AS DECIMAL(18,2))             AS TotalInventoryValue,
            ISNULL(SUM(CASE WHEN o.StockStatus IN ('LOW', 'OUT') THEN 1 ELSE 0 END), 0) AS LowStockCount,
            ISNULL(SUM(CASE WHEN o.StockStatus = 'OUT' THEN 1 ELSE 0 END), 0)           AS OutOfStockCount,
            (SELECT COUNT(*) FROM dbo.vw_TransactionHistory
             WHERE CreatedAt >= DATEADD(DAY, -7, SYSDATETIME()))            AS MovementsLast7Days
    FROM    dbo.vw_InventoryOverview AS o
    WHERE   o.IsActive = 1;
END
GO


/* ---------------------------------------------------------------------
   sp_GetCategories
   Purpose : List all categories with their active product count. Read-only.
   Params  : none
   Result  : CategoryId, Name, Description, ProductCount, CreatedAt, ordered by Name
   Errors  : none
   Called by: CatalogRepository.GetCategoriesAsync on Categories and the category dropdowns
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetCategories
AS
BEGIN
    SET NOCOUNT ON;

    SELECT CategoryId, Name, Description, ProductCount, CreatedAt
    FROM   dbo.vw_CategoryList
    ORDER BY Name, CategoryId;
END
GO

/* ---------------------------------------------------------------------
   sp_AddCategory
   Purpose : Add a category.
   Params  : @Name, @Description (optional)
   Result  : one row: CategoryId
   Errors  : 50005 blank or too long name, too long description
             50002 name already used
   Called by: CatalogRepository.AddCategoryAsync on Categories -> Add category
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddCategory
    @Name        NVARCHAR(101),
    @Description NVARCHAR(501) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name        = TRIM(@ws FROM @Name);
        SET @Description = NULLIF(TRIM(@ws FROM @Description), N'');

        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Category name is required.', 1;
        IF LEN(@Name) > 100
            THROW 50005, 'Category name is too long (max 100 characters).', 1;
        IF LEN(@Description) > 500
            THROW 50005, 'Description is too long (max 500 characters).', 1;

        IF EXISTS (SELECT 1 FROM dbo.Categories WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name)
        BEGIN
            SET @Msg = CONCAT('A category named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        INSERT INTO dbo.Categories (Name, Description) VALUES (@Name, @Description);

        SELECT CAST(SCOPE_IDENTITY() AS INT) AS CategoryId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateCategory
   Purpose : Rename or re-describe a category.
   Params  : @CategoryId, @Name, @Description (optional)
   Result  : none
   Errors  : 50001 category not found
             50005 blank or too long name, too long description
             50002 name used by another category
   Called by: CatalogRepository.UpdateCategoryAsync on Categories -> Edit category
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateCategory
    @CategoryId  INT,
    @Name        NVARCHAR(101),
    @Description NVARCHAR(501) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name        = TRIM(@ws FROM @Name);
        SET @Description = NULLIF(TRIM(@ws FROM @Description), N'');

        IF NOT EXISTS (SELECT 1 FROM dbo.Categories WITH (UPDLOCK, HOLDLOCK) WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;
        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Category name is required.', 1;
        IF LEN(@Name) > 100
            THROW 50005, 'Category name is too long (max 100 characters).', 1;
        IF LEN(@Description) > 500
            THROW 50005, 'Description is too long (max 500 characters).', 1;

        IF EXISTS (SELECT 1 FROM dbo.Categories WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name AND Id <> @CategoryId)
        BEGIN
            SET @Msg = CONCAT('A category named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        UPDATE dbo.Categories SET Name = @Name, Description = @Description WHERE Id = @CategoryId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_DeleteCategory
   Purpose : Delete a category that no product uses. The product check
             locks the rows it reads, so a product added at the same moment
             cannot slip in; if the foreign key still stops the delete
             (error 547) it is reported as 50004.
   Params  : @CategoryId
   Result  : none
   Errors  : 50001 category not found
             50004 at least one product (active or archived) uses it
   Called by: CatalogRepository.DeleteCategoryAsync on Categories -> Delete
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_DeleteCategory
    @CategoryId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg   NVARCHAR(2048);
        DECLARE @InUse INT;

        IF NOT EXISTS (SELECT 1 FROM dbo.Categories WITH (UPDLOCK, HOLDLOCK) WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;

        SELECT @InUse = COUNT(*) FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE CategoryId = @CategoryId;
        IF @InUse > 0
        BEGIN
            SET @Msg = CONCAT('Cannot delete this category: ', @InUse, ' product(s) still use it.');
            THROW 50004, @Msg, 1;
        END

        DELETE FROM dbo.Categories WHERE Id = @CategoryId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() = 547
            THROW 50004, 'Cannot delete this category: it is still in use.', 1;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetSuppliers
   Purpose : List all suppliers with their active product count. Read-only.
   Params  : none
   Result  : SupplierId, Name, ContactPerson, Email, Phone, ProductCount,
             CreatedAt, ordered by Name
   Errors  : none
   Called by: CatalogRepository.GetSuppliersAsync on Suppliers and the supplier dropdowns
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetSuppliers
AS
BEGIN
    SET NOCOUNT ON;

    SELECT SupplierId, Name, ContactPerson, Email, Phone, ProductCount, CreatedAt
    FROM   dbo.vw_SupplierList
    ORDER BY Name, SupplierId;
END
GO

/* ---------------------------------------------------------------------
   sp_AddSupplier
   Purpose : Add a supplier.
   Params  : @Name, @ContactPerson, @Email, @Phone (last three optional;
             phone looks like +63 917 842 3306 or +63 2 8721 4410)
   Result  : one row: SupplierId
   Errors  : 50005 blank or too long name/contact, invalid or too long
                   email, invalid or too long phone
             50002 name already used
   Called by: CatalogRepository.AddSupplierAsync on Suppliers -> Add supplier
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddSupplier
    @Name          NVARCHAR(151),
    @ContactPerson NVARCHAR(101) = NULL,
    @Email         NVARCHAR(256) = NULL,
    @Phone         NVARCHAR(31)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name          = TRIM(@ws FROM @Name);
        SET @ContactPerson = NULLIF(TRIM(@ws FROM @ContactPerson), N'');
        SET @Email         = NULLIF(TRIM(@ws FROM @Email), N'');
        SET @Phone         = NULLIF(TRIM(@ws FROM @Phone), N'');

        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Supplier name is required.', 1;
        IF LEN(@Name) > 150
            THROW 50005, 'Supplier name is too long (max 150 characters).', 1;
        IF LEN(@ContactPerson) > 100
            THROW 50005, 'Contact person is too long (max 100 characters).', 1;
        IF LEN(@Email) > 255
            THROW 50005, 'Email is too long (max 255 characters).', 1;
        IF @Email IS NOT NULL AND NOT (@Email LIKE '%_@_%._%' AND @Email NOT LIKE '%@%@%' AND @Email NOT LIKE '%..%' AND @Email NOT LIKE '.%' AND @Email NOT LIKE '%.' AND @Email NOT LIKE '@%' AND @Email NOT LIKE '%@' AND @Email NOT LIKE '%@.%' AND @Email NOT LIKE '%.@%' AND @Email NOT LIKE '%[ ' + CHAR(9) + CHAR(10) + CHAR(13) + NCHAR(160) + ']%')
            THROW 50005, 'Enter a valid email address or leave it empty.', 1;
        IF LEN(@Phone) > 30
            THROW 50005, 'Phone is too long (max 30 characters).', 1;
        IF @Phone IS NOT NULL AND NOT (@Phone LIKE '+63 %' AND SUBSTRING(@Phone, 5, 30) NOT LIKE '%[^0-9 ]%' AND LEN(@Phone) BETWEEN 14 AND 17)
            THROW 50005, 'Phone must look like +63 917 123 4567 or +63 2 8123 4567, or be left empty.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Suppliers WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name)
        BEGIN
            SET @Msg = CONCAT('A supplier named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        INSERT INTO dbo.Suppliers (Name, ContactPerson, Email, Phone)
        VALUES (@Name, @ContactPerson, @Email, @Phone);

        SELECT CAST(SCOPE_IDENTITY() AS INT) AS SupplierId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateSupplier
   Purpose : Edit a supplier.
   Params  : @SupplierId, @Name, @ContactPerson, @Email, @Phone
   Result  : none
   Errors  : 50001 supplier not found
             50005 blank or too long name/contact, invalid or too long
                   email, invalid or too long phone
             50002 name used by another supplier
   Called by: CatalogRepository.UpdateSupplierAsync on Suppliers -> Edit supplier
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateSupplier
    @SupplierId    INT,
    @Name          NVARCHAR(151),
    @ContactPerson NVARCHAR(101) = NULL,
    @Email         NVARCHAR(256) = NULL,
    @Phone         NVARCHAR(31)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name          = TRIM(@ws FROM @Name);
        SET @ContactPerson = NULLIF(TRIM(@ws FROM @ContactPerson), N'');
        SET @Email         = NULLIF(TRIM(@ws FROM @Email), N'');
        SET @Phone         = NULLIF(TRIM(@ws FROM @Phone), N'');

        IF NOT EXISTS (SELECT 1 FROM dbo.Suppliers WITH (UPDLOCK, HOLDLOCK) WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;
        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Supplier name is required.', 1;
        IF LEN(@Name) > 150
            THROW 50005, 'Supplier name is too long (max 150 characters).', 1;
        IF LEN(@ContactPerson) > 100
            THROW 50005, 'Contact person is too long (max 100 characters).', 1;
        IF LEN(@Email) > 255
            THROW 50005, 'Email is too long (max 255 characters).', 1;
        IF @Email IS NOT NULL AND NOT (@Email LIKE '%_@_%._%' AND @Email NOT LIKE '%@%@%' AND @Email NOT LIKE '%..%' AND @Email NOT LIKE '.%' AND @Email NOT LIKE '%.' AND @Email NOT LIKE '@%' AND @Email NOT LIKE '%@' AND @Email NOT LIKE '%@.%' AND @Email NOT LIKE '%.@%' AND @Email NOT LIKE '%[ ' + CHAR(9) + CHAR(10) + CHAR(13) + NCHAR(160) + ']%')
            THROW 50005, 'Enter a valid email address or leave it empty.', 1;
        IF LEN(@Phone) > 30
            THROW 50005, 'Phone is too long (max 30 characters).', 1;
        IF @Phone IS NOT NULL AND NOT (@Phone LIKE '+63 %' AND SUBSTRING(@Phone, 5, 30) NOT LIKE '%[^0-9 ]%' AND LEN(@Phone) BETWEEN 14 AND 17)
            THROW 50005, 'Phone must look like +63 917 123 4567 or +63 2 8123 4567, or be left empty.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Suppliers WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name AND Id <> @SupplierId)
        BEGIN
            SET @Msg = CONCAT('A supplier named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        UPDATE dbo.Suppliers
        SET    Name = @Name, ContactPerson = @ContactPerson, Email = @Email, Phone = @Phone
        WHERE  Id = @SupplierId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_DeleteSupplier
   Purpose : Delete a supplier that no product uses (locked check; a
             foreign-key failure, error 547, is reported as 50004).
   Params  : @SupplierId
   Result  : none
   Errors  : 50001 supplier not found
             50004 at least one product (active or archived) uses it
   Called by: CatalogRepository.DeleteSupplierAsync on Suppliers -> Delete
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_DeleteSupplier
    @SupplierId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg   NVARCHAR(2048);
        DECLARE @InUse INT;

        IF NOT EXISTS (SELECT 1 FROM dbo.Suppliers WITH (UPDLOCK, HOLDLOCK) WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;

        SELECT @InUse = COUNT(*) FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE SupplierId = @SupplierId;
        IF @InUse > 0
        BEGIN
            SET @Msg = CONCAT('Cannot delete this supplier: ', @InUse, ' product(s) still use it.');
            THROW 50004, @Msg, 1;
        END

        DELETE FROM dbo.Suppliers WHERE Id = @SupplierId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() = 547
            THROW 50004, 'Cannot delete this supplier: it is still in use.', 1;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetLocations
   Purpose : List all locations with their movement count. Read-only.
   Params  : none
   Result  : LocationId, Name, Section, TransactionCount, CreatedAt, ordered by Name
   Errors  : none
   Called by: CatalogRepository.GetLocationsAsync on Locations and the location dropdowns
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetLocations
AS
BEGIN
    SET NOCOUNT ON;

    SELECT LocationId, Name, Section, TransactionCount, CreatedAt
    FROM   dbo.vw_LocationList
    ORDER BY Name, LocationId;
END
GO

/* ---------------------------------------------------------------------
   sp_AddLocation
   Purpose : Add a stock location.
   Params  : @Name, @Section (optional)
   Result  : one row: LocationId
   Errors  : 50005 blank or too long name/section
             50002 name already used
   Called by: CatalogRepository.AddLocationAsync on Locations -> Add location
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddLocation
    @Name    NVARCHAR(101),
    @Section NVARCHAR(101) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name    = TRIM(@ws FROM @Name);
        SET @Section = NULLIF(TRIM(@ws FROM @Section), N'');

        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Location name is required.', 1;
        IF LEN(@Name) > 100
            THROW 50005, 'Location name is too long (max 100 characters).', 1;
        IF LEN(@Section) > 100
            THROW 50005, 'Section is too long (max 100 characters).', 1;

        IF EXISTS (SELECT 1 FROM dbo.Locations WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name)
        BEGIN
            SET @Msg = CONCAT('A location named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        INSERT INTO dbo.Locations (Name, Section) VALUES (@Name, @Section);

        SELECT CAST(SCOPE_IDENTITY() AS INT) AS LocationId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_UpdateLocation
   Purpose : Rename a location or change its section.
   Params  : @LocationId, @Name, @Section (optional)
   Result  : none
   Errors  : 50001 location not found
             50005 blank or too long name/section
             50002 name used by another location
   Called by: CatalogRepository.UpdateLocationAsync on Locations -> Edit location
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateLocation
    @LocationId INT,
    @Name       NVARCHAR(101),
    @Section    NVARCHAR(101) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ws NVARCHAR(10) = CONCAT(CHAR(9), CHAR(10), CHAR(13), CHAR(32), NCHAR(160));  -- whitespace to strip
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name    = TRIM(@ws FROM @Name);
        SET @Section = NULLIF(TRIM(@ws FROM @Section), N'');

        IF NOT EXISTS (SELECT 1 FROM dbo.Locations WITH (UPDLOCK, HOLDLOCK) WHERE Id = @LocationId)
            THROW 50001, 'Location not found.', 1;
        IF @Name IS NULL OR LEN(@Name) = 0
            THROW 50005, 'Location name is required.', 1;
        IF LEN(@Name) > 100
            THROW 50005, 'Location name is too long (max 100 characters).', 1;
        IF LEN(@Section) > 100
            THROW 50005, 'Section is too long (max 100 characters).', 1;

        IF EXISTS (SELECT 1 FROM dbo.Locations WITH (UPDLOCK, HOLDLOCK) WHERE Name = @Name AND Id <> @LocationId)
        BEGIN
            SET @Msg = CONCAT('A location named "', @Name, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        UPDATE dbo.Locations SET Name = @Name, Section = @Section WHERE Id = @LocationId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_DeleteLocation
   Purpose : Delete a location that has no stock movements (locked check;
             a foreign-key failure, error 547, is reported as 50004).
   Params  : @LocationId
   Result  : none
   Errors  : 50001 location not found
             50004 at least one stock movement uses it
   Called by: CatalogRepository.DeleteLocationAsync on Locations -> Delete
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_DeleteLocation
    @LocationId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg   NVARCHAR(2048);
        DECLARE @InUse INT;

        IF NOT EXISTS (SELECT 1 FROM dbo.Locations WITH (UPDLOCK, HOLDLOCK) WHERE Id = @LocationId)
            THROW 50001, 'Location not found.', 1;

        SELECT @InUse = COUNT(*) FROM dbo.StockTransactions WITH (UPDLOCK, HOLDLOCK) WHERE LocationId = @LocationId;
        IF @InUse > 0
        BEGIN
            SET @Msg = CONCAT('Cannot delete this location: ', @InUse, ' stock movement(s) refer to it.');
            THROW 50004, @Msg, 1;
        END

        DELETE FROM dbo.Locations WHERE Id = @LocationId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() = 547
            THROW 50004, 'Cannot delete this location: it is still in use.', 1;
        THROW;
    END CATCH
END
GO

/* =====================================================================
   4b. TRIGGERS
   ===================================================================== */

/* ---------------------------------------------------------------------
   trg_StockTransactions_BlockChanges
   Purpose : Keep the stock ledger append-only. Rows in StockTransactions
             can be added (through sp_RecordStockMovement) but never
             changed or removed.
   Event   : INSTEAD OF UPDATE, DELETE on dbo.StockTransactions.
   Why     : The ledger is the audit trail. A wrong count is fixed by
             recording a new ADJUSTMENT, not by rewriting history.
             INSTEAD OF means the change is never applied at all.
             A statement that matches no rows (for example WHERE 1 = 0)
             does nothing, so the trigger returns at once without an error.
   Errors  : 50007 stock history cannot be edited or deleted
   Limits  : A DBA with enough rights can still run TRUNCATE TABLE or
             ALTER TABLE ... DISABLE TRIGGER (a trigger cannot stop either),
             and the db owner can change Products.CurrentStock directly.
             The app login invtracker_app has no such rights (security.sql).
   --------------------------------------------------------------------- */
CREATE TRIGGER dbo.trg_StockTransactions_BlockChanges
ON dbo.StockTransactions
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    IF @@ROWCOUNT = 0 RETURN;
    SET NOCOUNT ON;
    THROW 50007, 'Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead.', 1;
END
GO


/* =====================================================================
   5. SEED DATA  (generated deterministically; every date is relative to the build time)
   Sample store: 2 admins, 8 categories, 6 suppliers, 5 locations,
   40 products (38 active, 2 archived) and exactly 150 stock movements.
   Time line: reference rows (120 days ago) -> products (110 to 70 days ago)
   -> movements (from the day after each product was created until today).
   End state: 6 LOW, 2 OUT, archived products at stock 0, nothing after an
   archived product's final movement.
   Logins:  admin@invtracker.local / Admin@123
            maria.santos@invtracker.local / Admin@123
   Each admin has its own PasswordHasher v3 hash (own random salt), checked
   with VerifyHashedPassword before pasting.
   ===================================================================== */
SET NOCOUNT ON;

DECLARE @Now DATETIME2(0) = SYSDATETIME();
DECLARE @RefDate DATETIME2(0) = DATEADD(DAY, -120, @Now);

INSERT INTO dbo.Admins (FullName, Email, PasswordHash, CreatedAt)
VALUES
 (N'Juan Dela Cruz', N'admin@invtracker.local',
  N'AQAAAAIAAYagAAAAEE4iA9bbH4DjeuVAJjkfbjtII3JqNk3YzDxaneDJLGb10CkEM0zKtLpHKoMmGvMGwA==', @RefDate),
 (N'Maria Santos',   N'maria.santos@invtracker.local',
  N'AQAAAAIAAYagAAAAEE58fuRnwf2bvx5f/g9yGBmrzPPG2vO0LaREyvMxqwX2Tc+jjTABjk/u1CZBowMPxw==', @RefDate);

INSERT INTO dbo.Categories (Name, Description, CreatedAt)
VALUES
 (N'Hand Tools',       N'Hammers, pliers, wrenches, saws and measuring tools', @RefDate),
 (N'Power Tools',      N'Corded drills, grinders, saws, sanders and accessories', @RefDate),
 (N'Fasteners',        N'Nails, screws, bolts and anchors', @RefDate),
 (N'Electrical',       N'Wire, breakers, outlets, bulbs and cords', @RefDate),
 (N'Plumbing',         N'Pipes, fittings, faucets and sealants', @RefDate),
 (N'Paint & Supplies', N'Paint, brushes, rollers and thinners', @RefDate),
 (N'Garden & Outdoor', N'Hoses, shovels and sprayers', @RefDate),
 (N'Safety Gear',      N'Gloves, goggles, helmets and masks', @RefDate);

INSERT INTO dbo.Suppliers (Name, ContactPerson, Email, Phone, CreatedAt)
VALUES
 (N'Manila Hardware Trading Corp.',        N'Ramon Dela Cruz',   N'ramon@manilahardware.ph',     N'+63 2 8721 4410',  @RefDate),
 (N'Pioneer Tools & Machinery Inc.',       N'Liza Fernandez',    N'sales@pioneertools.ph',       N'+63 917 842 3306', @RefDate),
 (N'Lucky Fasteners Supply',               N'Benny Tan',         N'benny@luckyfasteners.ph',     N'+63 2 8363 2275',  @RefDate),
 (N'Brightwire Electrical Supply',         N'Carla Mendoza',     N'orders@brightwire.ph',        N'+63 928 417 6052', @RefDate),
 (N'AquaFlow Plumbing Depot',              N'Eduardo Villanueva',N'edu@aquaflow.ph',             N'+63 2 8535 6091',  @RefDate),
 (N'Greenfield Paint & Garden Wholesale',  N'Teresa Aquino',     N'teresa@greenfieldwholesale.ph', N'+63 939 276 1840', @RefDate);

INSERT INTO dbo.Locations (Name, Section, CreatedAt)
VALUES
 (N'Main Warehouse', N'Receiving and bulk storage', @RefDate),
 (N'Front Store',    N'Sales floor', @RefDate),
 (N'Shelf A',        N'Hand and power tools', @RefDate),
 (N'Shelf B',        N'Fasteners and electrical', @RefDate),
 (N'Paint Storage',  N'Paint, thinners and sealants', @RefDate);

/* ---- Products ----------------------------------------------------------
   CurrentStock is the final stock after the last ledger row of the product.
   CreatedAt = DaysAgo days before the build, at Clock minutes after midnight. */
INSERT INTO dbo.Products (SKU, Name, Description, UnitPrice, CurrentStock, ReorderLevel, CategoryId, SupplierId, IsActive, CreatedAt)
SELECT s.SKU, s.Name, s.Description, s.UnitPrice, s.CurrentStock, s.ReorderLevel, s.CategoryId, s.SupplierId, s.IsActive,
       DATEADD(MINUTE, s.Clock, CAST(CAST(DATEADD(DAY, -s.DaysAgo, @Now) AS DATE) AS DATETIME2(0)))
FROM (VALUES
 (1, N'HT-HAM-016', N'Claw Hammer 16oz', N'Steel head, fiberglass handle with rubber grip', 285.00, 24, 10, 1, 1, 1, 110, 517),
 (2, N'HT-SCR-PH2', N'Phillips Screwdriver #2', N'Magnetic tip, 150mm shaft', 95.00, 8, 12, 1, 1, 1, 109, 554),
 (3, N'HT-PLR-008', N'Combination Pliers 8in', N'Drop-forged steel, insulated handles', 245.00, 19, 8, 1, 1, 1, 108, 591),
 (4, N'HT-WRN-010', N'Adjustable Wrench 10in', N'Chrome vanadium steel, etched scale', 320.00, 14, 8, 1, 1, 1, 107, 628),
 (5, N'HT-TAP-005', N'Measuring Tape 5m', N'Auto-lock steel tape, metric and inch', 135.00, 41, 15, 1, 1, 1, 106, 665),
 (6, N'HT-HSW-012', N'Hacksaw 12in Frame', N'Adjustable frame, comes with one blade', 260.00, 0, 6, 1, 1, 1, 105, 702),
 (7, N'HT-LVL-024', N'Spirit Level 24in', N'Aluminum body with three vials', 390.00, 11, 5, 1, 1, 1, 104, 739),
 (8, N'PT-DRL-600', N'Electric Drill 600W', N'13mm keyless chuck, variable speed', 2450.00, 9, 4, 2, 2, 1, 103, 776),
 (9, N'PT-GRD-004', N'Angle Grinder 4in', N'710W motor, side handle and wheel guard', 2150.00, 3, 4, 2, 2, 1, 102, 513),
 (10, N'PT-JSW-500', N'Jigsaw 500W', N'Variable speed, tool-free blade change', 2890.00, 6, 3, 2, 2, 1, 101, 550),
 (11, N'PT-SND-ORB', N'Orbital Sander 200W', N'Hook-and-loop pad with dust bag', 3250.00, 5, 3, 2, 2, 1, 100, 587),
 (12, N'PT-BIT-013', N'Drill Bit Set 13pc', N'HSS bits 1.5mm to 6.5mm in a case', 450.00, 22, 8, 2, 2, 1, 99, 624),
 (13, N'FS-NAL-2IN', N'Common Nails 2in (1kg)', N'Bright finish wire nails', 85.00, 120, 30, 3, 3, 1, 98, 661),
 (14, N'FS-NAL-3IN', N'Common Nails 3in (1kg)', N'Bright finish wire nails', 85.00, 95, 30, 3, 3, 1, 97, 698),
 (15, N'FS-SCR-W08', N'Wood Screws #8 x 1in (100pcs)', N'Zinc plated Phillips head', 70.00, 18, 25, 3, 3, 1, 96, 735),
 (16, N'FS-BLT-M10', N'Hex Bolt M10 x 50mm with Nut', N'Class 8.8, zinc plated', 18.00, 210, 50, 3, 3, 1, 95, 772),
 (17, N'FS-ANC-06M', N'Concrete Anchor 6mm (box of 50)', N'Expansion sleeve anchors', 160.00, 27, 10, 3, 3, 1, 94, 509),
 (18, N'EL-WIR-200', N'THHN Wire 2.0 sq.mm (75m roll)', N'Stranded copper, PS/ICC certified', 2650.00, 12, 5, 4, 4, 1, 93, 546),
 (19, N'EL-BRK-20A', N'Circuit Breaker 20A 1-Pole', N'Plug-in type, 10kA', 285.00, 4, 10, 4, 4, 1, 92, 583),
 (20, N'EL-OUT-02G', N'Convenience Outlet 2-Gang', N'Universal type with plate', 95.00, 58, 20, 4, 4, 1, 91, 620),
 (21, N'EL-LED-09W', N'LED Bulb 9W Daylight', N'E27 base, 6500K', 75.00, 160, 40, 4, 4, 1, 89, 657),
 (22, N'EL-EXT-05M', N'Extension Cord 5m 4-Outlet', N'With surge switch, 10A', 360.00, 15, 8, 4, 4, 1, 88, 694),
 (23, N'EL-TAP-BLK', N'Electrical Tape Black', N'PVC insulating tape, 18mm x 10m', 35.00, 0, 30, 4, 4, 1, 87, 731),
 (24, N'PL-PVC-100', N'PVC Pipe 1in x 3m', N'Schedule 40 water pipe', 165.00, 33, 15, 5, 5, 1, 86, 768),
 (25, N'PL-ELB-100', N'PVC Elbow 1in', N'90 degree fitting', 18.00, 62, 40, 5, 5, 1, 85, 505),
 (26, N'PL-FCT-LAV', N'Lavatory Faucet Chrome', N'Single lever, includes flexible hoses', 580.00, 13, 6, 5, 5, 1, 84, 542),
 (27, N'PL-TEF-TAP', N'Teflon Tape', N'Thread sealant tape, 12mm x 10m', 12.00, 140, 50, 5, 5, 1, 83, 579),
 (28, N'PL-CMT-250', N'PVC Solvent Cement 250ml', N'For PVC pipes and fittings', 120.00, 7, 12, 5, 5, 1, 82, 616),
 (29, N'PA-LAT-04L', N'Latex Paint White 4L', N'Flat finish, interior and exterior', 1150.00, 26, 10, 6, 6, 1, 81, 653),
 (30, N'PA-ENM-01L', N'Gloss Enamel Paint 1L', N'Quick-dry enamel, glossy finish', 420.00, 17, 10, 6, 6, 1, 80, 690),
 (31, N'PA-BRS-02I', N'Paint Brush 2in', N'Synthetic bristles, wooden handle', 85.00, 44, 20, 6, 6, 1, 79, 727),
 (32, N'PA-ROL-09I', N'Paint Roller Set 9in', N'Roller, tray and handle', 210.00, 14, 10, 6, 6, 1, 78, 764),
 (33, N'PA-THN-01L', N'Lacquer Thinner 1L', N'For thinning lacquer and cleaning spray guns', 165.00, 20, 12, 6, 6, 1, 77, 501),
 (34, N'GD-HSE-15M', N'Garden Hose 15m', N'Reinforced PVC with spray nozzle', 780.00, 10, 5, 7, 6, 1, 76, 538),
 (35, N'GD-SHV-RND', N'Round Point Shovel', N'Steel blade, wooden handle', 450.00, 8, 5, 7, NULL, 1, 75, 575),
 (36, N'GD-SPR-02L', N'Hand Sprayer 2L', N'Pump pressure sprayer', 210.00, 4, 6, 7, 6, 1, 74, 612),
 (37, N'SF-GLV-LTH', N'Leather Work Gloves', N'Cowhide palm, reinforced fingers', 150.00, 38, 15, 8, 1, 1, 73, 649),
 (38, N'SF-GOG-CLR', N'Safety Goggles Clear', N'Anti-fog, side vents', 120.00, 25, 10, 8, 1, 1, 72, 686),
 (39, N'SF-HLM-YLW', N'Hard Hat Yellow', N'Polyethylene shell with 4-point strap', 260.00, 0, 8, 8, 1, 0, 71, 723),
 (40, N'SF-MSK-N95', N'N95 Dust Mask (box of 20)', N'Cup-type respirator with adjustable nose clip', 380.00, 0, 10, 8, 1, 0, 70, 760)
) AS s (Id, SKU, Name, Description, UnitPrice, CurrentStock, ReorderLevel, CategoryId, SupplierId, IsActive, DaysAgo, Clock)
ORDER BY s.Id;

/* ---- Stock movements ---------------------------------------------------
   Seq is the order of entry (oldest first). DaysAgo and Clock give the time:
   DaysAgo >= 1: that many days before the build, Clock = minutes after midnight (business hours).
   DaysAgo = 0 : today, Clock = minus the minutes before the build (so it is never in the future).
   ReferenceNo is filled by its DEFAULT (the sequence), in Seq order. */
INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes, CreatedAt)
SELECT p.Id, v.LocationId, v.AdminId, v.ChangeType, v.Qty, v.StockBefore, v.StockAfter, v.Notes,
       CASE WHEN v.DaysAgo = 0
            THEN DATEADD(MINUTE, v.Clock, @Now)
            ELSE DATEADD(MINUTE, v.Clock, CAST(CAST(DATEADD(DAY, -v.DaysAgo, @Now) AS DATE) AS DATETIME2(0))) END
FROM (VALUES
 (1, N'HT-HAM-016', 1, 2, 'IN', 13, 0, 13, 109, 679, N'Supplier delivery PO-1001 (Manila Hardware)'),
 (2, N'HT-SCR-PH2', 1, 2, 'IN', 13, 0, 13, 107, 797, N'Supplier delivery PO-1002 (Manila Hardware)'),
 (3, N'HT-PLR-008', 1, 1, 'IN', 22, 0, 22, 106, 618, N'Supplier delivery PO-1003 (Manila Hardware)'),
 (4, N'HT-TAP-005', 1, 2, 'IN', 46, 0, 46, 105, 1050, N'Supplier delivery PO-1004 (Manila Hardware)'),
 (5, N'HT-WRN-010', 1, 1, 'IN', 19, 0, 19, 104, 978, N'Supplier delivery PO-1005 (Manila Hardware)'),
 (6, N'HT-HSW-012', 1, 1, 'IN', 10, 0, 10, 102, 516, N'Supplier delivery PO-1006 (Manila Hardware)'),
 (7, N'HT-LVL-024', 1, 2, 'IN', 15, 0, 15, 101, 906, N'Supplier delivery PO-1007 (Manila Hardware)'),
 (8, N'PT-GRD-004', 1, 2, 'IN', 5, 0, 5, 101, 948, N'Supplier delivery PO-1008 (Pioneer Tools)'),
 (9, N'PT-DRL-600', 1, 1, 'IN', 10, 0, 10, 100, 942, N'Supplier delivery PO-1009 (Pioneer Tools)'),
 (10, N'PT-SND-ORB', 1, 2, 'IN', 4, 0, 4, 99, 898, N'Supplier delivery PO-1010 (Pioneer Tools)'),
 (11, N'PT-DRL-600', 3, 1, 'OUT', 2, 10, 8, 98, 870, N'Walk-in sale'),
 (12, N'PT-JSW-500', 1, 2, 'IN', 4, 0, 4, 98, 947, N'Supplier delivery PO-1011 (Pioneer Tools)'),
 (13, N'FS-NAL-2IN', 1, 1, 'IN', 146, 0, 146, 97, 1042, N'Supplier delivery PO-1012 (Lucky Fasteners)'),
 (14, N'PT-BIT-013', 1, 2, 'IN', 19, 0, 19, 96, 788, N'Supplier delivery PO-1013 (Pioneer Tools)'),
 (15, N'FS-SCR-W08', 1, 1, 'IN', 60, 0, 60, 94, 534, N'Supplier delivery PO-1014 (Lucky Fasteners)'),
 (16, N'FS-NAL-3IN', 1, 1, 'IN', 136, 0, 136, 94, 554, N'Supplier delivery PO-1015 (Lucky Fasteners)'),
 (17, N'FS-BLT-M10', 1, 1, 'IN', 285, 0, 285, 93, 893, N'Supplier delivery PO-1016 (Lucky Fasteners)'),
 (18, N'FS-ANC-06M', 1, 2, 'IN', 32, 0, 32, 93, 1045, N'Supplier delivery PO-1017 (Lucky Fasteners)'),
 (19, N'EL-WIR-200', 1, 2, 'IN', 9, 0, 9, 92, 995, N'Supplier delivery PO-1018 (Brightwire)'),
 (20, N'HT-SCR-PH2', 3, 2, 'OUT', 1, 13, 12, 91, 713, N'Online order pickup'),
 (21, N'EL-BRK-20A', 1, 1, 'IN', 19, 0, 19, 91, 943, N'Supplier delivery PO-1019 (Brightwire)'),
 (22, N'EL-OUT-02G', 1, 1, 'IN', 38, 0, 38, 89, 837, N'Supplier delivery PO-1020 (Brightwire)'),
 (23, N'HT-LVL-024', 3, 1, 'OUT', 1, 15, 14, 88, 496, N'Walk-in sale'),
 (24, N'EL-LED-09W', 1, 2, 'IN', 113, 0, 113, 88, 764, N'Supplier delivery PO-1021 (Brightwire)'),
 (25, N'EL-EXT-05M', 1, 1, 'IN', 10, 0, 10, 87, 926, N'Supplier delivery PO-1022 (Brightwire)'),
 (26, N'FS-NAL-3IN', 4, 2, 'OUT', 8, 136, 128, 87, 993, N'Online order pickup'),
 (27, N'EL-TAP-BLK', 1, 1, 'IN', 63, 0, 63, 85, 650, N'Supplier delivery PO-1023 (Brightwire)'),
 (28, N'PL-ELB-100', 1, 1, 'IN', 91, 0, 91, 84, 762, N'Supplier delivery PO-1024 (AquaFlow)'),
 (29, N'PL-PVC-100', 1, 1, 'IN', 48, 0, 48, 84, 990, N'Supplier delivery PO-1025 (AquaFlow)'),
 (30, N'PL-TEF-TAP', 1, 1, 'IN', 163, 0, 163, 82, 853, N'Supplier delivery PO-1026 (AquaFlow)'),
 (31, N'PL-FCT-LAV', 1, 2, 'IN', 8, 0, 8, 82, 950, N'Supplier delivery PO-1027 (AquaFlow)'),
 (32, N'FS-ANC-06M', 2, 2, 'IN', 1, 32, 33, 82, 1029, N'Customer return'),
 (33, N'HT-WRN-010', 3, 2, 'OUT', 1, 19, 18, 81, 767, N'Damaged on shelf'),
 (34, N'PL-ELB-100', 2, 2, 'OUT', 3, 91, 88, 80, 536, N'Online order pickup'),
 (35, N'PA-LAT-04L', 1, 1, 'IN', 25, 0, 25, 79, 523, N'Supplier delivery PO-1028 (Greenfield)'),
 (36, N'PL-CMT-250', 1, 1, 'IN', 16, 0, 16, 79, 544, N'Supplier delivery PO-1029 (AquaFlow)'),
 (37, N'PA-ENM-01L', 1, 1, 'IN', 23, 0, 23, 78, 742, N'Supplier delivery PO-1030 (Greenfield)'),
 (38, N'PA-ROL-09I', 1, 1, 'IN', 13, 0, 13, 77, 610, N'Supplier delivery PO-1031 (Greenfield)'),
 (39, N'PA-BRS-02I', 1, 2, 'IN', 24, 0, 24, 77, 794, N'Supplier delivery PO-1032 (Greenfield)'),
 (40, N'PA-THN-01L', 1, 1, 'IN', 13, 0, 13, 75, 773, N'Supplier delivery PO-1033 (Greenfield)'),
 (41, N'PL-TEF-TAP', 2, 1, 'OUT', 1, 163, 162, 75, 882, N'Damaged on shelf'),
 (42, N'GD-HSE-15M', 1, 1, 'IN', 7, 0, 7, 74, 954, N'Supplier delivery PO-1034 (Greenfield)'),
 (43, N'FS-NAL-3IN', 4, 1, 'OUT', 21, 128, 107, 74, 1035, N'Contractor bulk order'),
 (44, N'GD-SPR-02L', 1, 1, 'IN', 11, 0, 11, 73, 631, N'Supplier delivery PO-1035 (Greenfield)'),
 (45, N'EL-LED-09W', 4, 1, 'ADJUSTMENT', 9, 113, 122, 73, 816, N'Found stock'),
 (46, N'PA-ROL-09I', 2, 1, 'OUT', 3, 13, 10, 73, 1013, N'Walk-in sale'),
 (47, N'GD-SHV-RND', 1, 1, 'IN', 12, 0, 12, 72, 799, N'Opening stock'),
 (48, N'PL-PVC-100', 2, 2, 'IN', 3, 48, 51, 71, 951, N'Customer return'),
 (49, N'SF-HLM-YLW', 1, 2, 'IN', 16, 0, 16, 70, 769, N'Supplier delivery PO-1036 (Manila Hardware)'),
 (50, N'SF-GOG-CLR', 1, 2, 'IN', 16, 0, 16, 70, 1045, N'Supplier delivery PO-1037 (Manila Hardware)'),
 (51, N'SF-GLV-LTH', 1, 1, 'IN', 30, 0, 30, 70, 1059, N'Supplier delivery PO-1038 (Manila Hardware)'),
 (52, N'FS-SCR-W08', 4, 1, 'OUT', 15, 60, 45, 68, 904, N'Contractor bulk order'),
 (53, N'SF-MSK-N95', 1, 2, 'IN', 26, 0, 26, 67, 985, N'Supplier delivery PO-1039 (Manila Hardware)'),
 (54, N'PA-LAT-04L', 5, 2, 'OUT', 5, 25, 20, 67, 1000, N'Contractor bulk order'),
 (55, N'PT-SND-ORB', 3, 2, 'OUT', 1, 4, 3, 66, 899, N'Walk-in sale'),
 (56, N'PL-CMT-250', 2, 2, 'OUT', 1, 16, 15, 65, 954, N'Damaged on shelf'),
 (57, N'EL-BRK-20A', 4, 1, 'OUT', 3, 19, 16, 64, 697, N'Walk-in sale'),
 (58, N'SF-HLM-YLW', 2, 2, 'OUT', 1, 16, 15, 63, 694, N'Online order pickup'),
 (59, N'FS-ANC-06M', 4, 2, 'OUT', 1, 33, 32, 63, 771, N'Damaged on shelf'),
 (60, N'EL-TAP-BLK', 4, 1, 'OUT', 19, 63, 44, 62, 734, N'Contractor bulk order'),
 (61, N'PT-GRD-004', 2, 1, 'IN', 2, 5, 7, 62, 959, N'Customer return'),
 (62, N'FS-BLT-M10', 4, 2, 'OUT', 15, 285, 270, 61, 780, N'Online order pickup'),
 (63, N'HT-HAM-016', 3, 1, 'ADJUSTMENT', 1, 13, 14, 61, 955, N'Cycle count fix'),
 (64, N'PL-TEF-TAP', 2, 2, 'IN', 1, 162, 163, 59, 679, N'Customer return'),
 (65, N'FS-BLT-M10', 4, 2, 'OUT', 12, 270, 258, 59, 701, N'Walk-in sale'),
 (66, N'SF-GLV-LTH', 2, 1, 'OUT', 2, 30, 28, 58, 608, N'Walk-in sale'),
 (67, N'FS-SCR-W08', 4, 1, 'OUT', 19, 45, 26, 58, 806, N'Contractor bulk order'),
 (68, N'SF-MSK-N95', 2, 1, 'OUT', 8, 26, 18, 57, 532, N'Contractor bulk order'),
 (69, N'HT-TAP-005', 3, 2, 'OUT', 2, 46, 44, 57, 931, N'Damaged on shelf'),
 (70, N'PA-ROL-09I', 5, 1, 'ADJUSTMENT', 4, 10, 6, 56, 884, N'Cycle count fix'),
 (71, N'EL-LED-09W', 2, 2, 'OUT', 10, 122, 112, 56, 1034, N'Walk-in sale'),
 (72, N'PL-CMT-250', 2, 1, 'OUT', 2, 15, 13, 55, 910, N'Walk-in sale'),
 (73, N'EL-BRK-20A', 2, 2, 'OUT', 2, 16, 14, 54, 582, N'Walk-in sale'),
 (74, N'PT-JSW-500', 1, 2, 'IN', 5, 4, 9, 54, 635, N'Supplier delivery PO-1040 (Pioneer Tools)'),
 (75, N'HT-PLR-008', 2, 1, 'IN', 2, 22, 24, 54, 924, N'Customer return'),
 (76, N'SF-MSK-N95', 2, 2, 'OUT', 6, 18, 12, 53, 621, N'Contractor bulk order'),
 (77, N'PT-GRD-004', 3, 2, 'OUT', 1, 7, 6, 48, 813, N'Damaged on shelf'),
 (78, N'SF-GOG-CLR', 2, 1, 'OUT', 2, 16, 14, 47, 526, N'Damaged on shelf'),
 (79, N'PA-ENM-01L', 5, 1, 'OUT', 2, 23, 21, 45, 686, N'Walk-in sale'),
 (80, N'GD-SHV-RND', 2, 2, 'OUT', 1, 12, 11, 45, 731, N'Damaged on shelf'),
 (81, N'SF-HLM-YLW', 2, 2, 'ADJUSTMENT', 3, 15, 12, 43, 521, N'Shrinkage'),
 (82, N'PA-LAT-04L', 5, 1, 'OUT', 1, 20, 19, 43, 565, N'Walk-in sale'),
 (83, N'FS-NAL-3IN', 4, 1, 'OUT', 12, 107, 95, 43, 819, N'Contractor bulk order'),
 (84, N'PA-THN-01L', 5, 2, 'OUT', 6, 13, 7, 43, 862, N'Contractor bulk order'),
 (85, N'SF-GOG-CLR', 2, 2, 'OUT', 3, 14, 11, 41, 601, N'Walk-in sale'),
 (86, N'PA-ENM-01L', 5, 1, 'ADJUSTMENT', 2, 21, 19, 40, 747, N'Shrinkage'),
 (87, N'HT-WRN-010', 3, 2, 'OUT', 4, 18, 14, 40, 912, N'Contractor bulk order'),
 (88, N'SF-GLV-LTH', 2, 1, 'OUT', 3, 28, 25, 40, 992, N'Walk-in sale'),
 (89, N'HT-PLR-008', 3, 2, 'OUT', 5, 24, 19, 38, 507, N'Contractor bulk order'),
 (90, N'PT-DRL-600', 2, 2, 'OUT', 2, 8, 6, 38, 774, N'Walk-in sale'),
 (91, N'SF-HLM-YLW', 2, 1, 'OUT', 12, 12, 0, 38, 890, N'Returned to supplier (discontinued)'),
 (92, N'PT-BIT-013', 3, 1, 'OUT', 4, 19, 15, 37, 669, N'Contractor bulk order'),
 (93, N'HT-HAM-016', 2, 1, 'OUT', 2, 14, 12, 37, 1044, N'Walk-in sale'),
 (94, N'PT-JSW-500', 3, 1, 'OUT', 3, 9, 6, 35, 690, N'Contractor bulk order'),
 (95, N'FS-NAL-2IN', 4, 1, 'OUT', 1, 146, 145, 35, 921, N'Damaged on shelf'),
 (96, N'GD-HSE-15M', 2, 2, 'ADJUSTMENT', 3, 7, 4, 35, 923, N'Cycle count fix'),
 (97, N'PL-FCT-LAV', 2, 1, 'OUT', 5, 8, 3, 34, 514, N'Contractor bulk order'),
 (98, N'EL-WIR-200', 4, 2, 'OUT', 1, 9, 8, 34, 712, N'Walk-in sale'),
 (99, N'HT-LVL-024', 3, 1, 'OUT', 3, 14, 11, 34, 829, N'Contractor bulk order'),
 (100, N'EL-OUT-02G', 2, 2, 'IN', 1, 38, 39, 34, 862, N'Customer return'),
 (101, N'PL-FCT-LAV', 1, 1, 'IN', 10, 3, 13, 33, 740, N'Supplier delivery PO-1041 (AquaFlow)'),
 (102, N'FS-NAL-2IN', 4, 1, 'OUT', 1, 145, 144, 33, 1029, N'Damaged on shelf'),
 (103, N'HT-HSW-012', 3, 1, 'OUT', 3, 10, 7, 31, 567, N'Contractor bulk order'),
 (104, N'HT-TAP-005', 3, 2, 'OUT', 1, 44, 43, 31, 826, N'Walk-in sale'),
 (105, N'PA-ENM-01L', 5, 1, 'OUT', 2, 19, 17, 30, 645, N'Online order pickup'),
 (106, N'PT-BIT-013', 2, 2, 'OUT', 3, 15, 12, 29, 526, N'Online order pickup'),
 (107, N'PL-ELB-100', 2, 1, 'IN', 1, 88, 89, 29, 561, N'Customer return'),
 (108, N'HT-HSW-012', 3, 1, 'OUT', 3, 7, 4, 29, 792, N'Contractor bulk order'),
 (109, N'SF-GOG-CLR', 1, 1, 'IN', 14, 11, 25, 27, 826, N'Supplier delivery PO-1042 (Manila Hardware)'),
 (110, N'EL-WIR-200', 1, 2, 'IN', 4, 8, 12, 27, 904, N'Supplier delivery PO-1043 (Brightwire)'),
 (111, N'GD-HSE-15M', 1, 2, 'IN', 6, 4, 10, 26, 825, N'Supplier delivery PO-1044 (Greenfield)'),
 (112, N'SF-MSK-N95', 2, 2, 'OUT', 12, 12, 0, 26, 1016, N'Returned to supplier (discontinued)'),
 (113, N'EL-OUT-02G', 4, 1, 'OUT', 2, 39, 37, 25, 624, N'Damaged on shelf'),
 (114, N'GD-SPR-02L', 2, 2, 'OUT', 1, 11, 10, 25, 868, N'Walk-in sale'),
 (115, N'PT-SND-ORB', 1, 1, 'IN', 2, 3, 5, 23, 939, N'Supplier delivery PO-1045 (Pioneer Tools)'),
 (116, N'PA-BRS-02I', 2, 2, 'IN', 3, 24, 27, 22, 660, N'Customer return'),
 (117, N'EL-EXT-05M', 4, 2, 'OUT', 1, 10, 9, 21, 886, N'Walk-in sale'),
 (118, N'PA-THN-01L', 5, 1, 'OUT', 3, 7, 4, 20, 645, N'Online order pickup'),
 (119, N'HT-TAP-005', 2, 1, 'OUT', 2, 43, 41, 19, 655, N'Walk-in sale'),
 (120, N'PL-TEF-TAP', 2, 2, 'OUT', 23, 163, 140, 18, 632, N'Contractor bulk order'),
 (121, N'PA-BRS-02I', 5, 1, 'OUT', 2, 27, 25, 18, 885, N'Walk-in sale'),
 (122, N'PA-ROL-09I', 1, 2, 'IN', 8, 6, 14, 18, 1009, N'Supplier delivery PO-1046 (Greenfield)'),
 (123, N'FS-ANC-06M', 4, 1, 'OUT', 5, 32, 27, 13, 866, N'Contractor bulk order'),
 (124, N'HT-SCR-PH2', 3, 2, 'OUT', 2, 12, 10, 11, 654, N'Walk-in sale'),
 (125, N'GD-SPR-02L', 2, 1, 'OUT', 5, 10, 5, 10, 508, N'Contractor bulk order'),
 (126, N'GD-SHV-RND', 2, 2, 'OUT', 3, 11, 8, 10, 510, N'Contractor bulk order'),
 (127, N'PA-THN-01L', 1, 1, 'IN', 16, 4, 20, 8, 994, N'Supplier delivery PO-1047 (Greenfield)'),
 (128, N'EL-TAP-BLK', 4, 2, 'OUT', 21, 44, 23, 7, 705, N'Contractor bulk order'),
 (129, N'EL-TAP-BLK', 4, 2, 'OUT', 23, 23, 0, 6, 572, N'Contractor bulk order'),
 (130, N'FS-SCR-W08', 4, 2, 'OUT', 8, 26, 18, 6, 814, N'Contractor bulk order'),
 (131, N'GD-SPR-02L', 2, 1, 'OUT', 1, 5, 4, 5, 704, N'Walk-in sale'),
 (132, N'FS-BLT-M10', 4, 2, 'OUT', 48, 258, 210, 5, 706, N'Contractor bulk order'),
 (133, N'PL-PVC-100', 2, 2, 'ADJUSTMENT', 2, 51, 49, 5, 797, N'Shrinkage'),
 (134, N'EL-OUT-02G', 1, 1, 'IN', 21, 37, 58, 5, 945, N'Supplier delivery PO-1048 (Brightwire)'),
 (135, N'FS-NAL-2IN', 4, 1, 'OUT', 24, 144, 120, 4, 772, N'Contractor bulk order'),
 (136, N'PT-BIT-013', 1, 1, 'IN', 10, 12, 22, 4, 935, N'Supplier delivery PO-1049 (Pioneer Tools)'),
 (137, N'PL-PVC-100', 2, 2, 'OUT', 16, 49, 33, 4, 991, N'Contractor bulk order'),
 (138, N'EL-EXT-05M', 1, 1, 'IN', 6, 9, 15, 4, 1004, N'Supplier delivery PO-1050 (Brightwire)'),
 (139, N'PA-LAT-04L', 1, 2, 'IN', 7, 19, 26, 4, 1043, N'Supplier delivery PO-1051 (Greenfield)'),
 (140, N'HT-SCR-PH2', 3, 2, 'OUT', 2, 10, 8, 3, 496, N'Walk-in sale'),
 (141, N'PL-CMT-250', 2, 2, 'OUT', 6, 13, 7, 3, 602, N'Contractor bulk order'),
 (142, N'SF-GLV-LTH', 1, 1, 'IN', 13, 25, 38, 3, 1059, N'Supplier delivery PO-1052 (Manila Hardware)'),
 (143, N'EL-BRK-20A', 4, 1, 'OUT', 10, 14, 4, 2, 570, N'Contractor bulk order'),
 (144, N'HT-HAM-016', 1, 1, 'IN', 12, 12, 24, 1, 531, N'Supplier delivery PO-1053 (Manila Hardware)'),
 (145, N'PL-ELB-100', 2, 1, 'OUT', 27, 89, 62, 1, 551, N'Contractor bulk order'),
 (146, N'PT-DRL-600', 1, 2, 'IN', 3, 6, 9, 1, 914, N'Supplier delivery PO-1054 (Pioneer Tools)'),
 (147, N'PA-BRS-02I', 1, 1, 'IN', 19, 25, 44, 0, -190, N'Supplier delivery PO-1055 (Greenfield)'),
 (148, N'EL-LED-09W', 1, 2, 'IN', 48, 112, 160, 0, -140, N'Supplier delivery PO-1056 (Brightwire)'),
 (149, N'PT-GRD-004', 3, 2, 'OUT', 3, 6, 3, 0, -80, N'Contractor bulk order'),
 (150, N'HT-HSW-012', 3, 2, 'OUT', 4, 4, 0, 0, -25, N'Contractor bulk order')
) AS v (Seq, SKU, LocationId, AdminId, ChangeType, Qty, StockBefore, StockAfter, DaysAgo, Clock, Notes)
JOIN dbo.Products AS p ON p.SKU = v.SKU
ORDER BY v.Seq;
GO
