/* =====================================================================
   INVENTORY TRACKER  -  database build script
   Small hardware and home-supply store (Metro Manila, prices in PHP)

   Run:  sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql

   The script is idempotent: it drops InventoryTrackerDb if it exists,
   then rebuilds everything. Sections:
     1 Tables     2 Indexes     3 Views     4 Stored procedures     4b Triggers     5 Seed data

   Design rules the app follows:
     - The app READS only from the vw_* views.
     - The app WRITES only through the sp_* stored procedures.
     - Business errors use THROW with numbers 50001-50099:
         50001 not found     50002 duplicate       50003 not enough stock
         50004 in use        50005 invalid input   50006 product archived
         50007 stock history is read-only (trigger)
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

USE InventoryTrackerDb;
GO

/* =====================================================================
   1. TABLES
   Every constraint is named: PK_ / FK_ / UQ_ / DF_ / CK_
   ===================================================================== */

/* ---------------------------------------------------------------------
   Admins: staff accounts that can log in and record stock movements.
   Only a password HASH is stored, never the password.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Admins
(
    Id           INT IDENTITY(1,1) NOT NULL,
    FullName     NVARCHAR(100)     NOT NULL,
    Email        NVARCHAR(255)     NOT NULL,
    PasswordHash NVARCHAR(255)     NOT NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt    DATETIME2(0)      NOT NULL CONSTRAINT DF_Admins_CreatedAt DEFAULT GETDATE(),

    -- Primary key: one row per admin.
    CONSTRAINT PK_Admins PRIMARY KEY CLUSTERED (Id),
    -- Unique: an email can belong to only one admin (it is the login name).
    CONSTRAINT UQ_Admins_Email UNIQUE (Email),
    -- Checks: the name cannot be blank and the email must look like an email.
    CONSTRAINT CK_Admins_FullName_NotBlank CHECK (LTRIM(RTRIM(FullName)) <> ''),
    CONSTRAINT CK_Admins_Email_Format CHECK (Email LIKE '%_@_%._%')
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
    CreatedAt   DATETIME2(0)      NOT NULL CONSTRAINT DF_Categories_CreatedAt DEFAULT GETDATE(),

    CONSTRAINT PK_Categories PRIMARY KEY CLUSTERED (Id),
    -- Unique: two categories cannot share a name.
    CONSTRAINT UQ_Categories_Name UNIQUE (Name),
    -- Check: a category must have a real name.
    CONSTRAINT CK_Categories_Name_NotBlank CHECK (LTRIM(RTRIM(Name)) <> '')
);
GO

/* ---------------------------------------------------------------------
   Suppliers: companies the store buys from. Contact details are optional,
   but when an email is given it must look valid.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Suppliers
(
    Id            INT IDENTITY(1,1) NOT NULL,
    Name          NVARCHAR(150)     NOT NULL,
    ContactPerson NVARCHAR(100)     NULL,
    Email         NVARCHAR(255)     NULL,
    Phone         NVARCHAR(30)      NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt     DATETIME2(0)      NOT NULL CONSTRAINT DF_Suppliers_CreatedAt DEFAULT GETDATE(),

    CONSTRAINT PK_Suppliers PRIMARY KEY CLUSTERED (Id),
    -- Unique: a supplier company is listed once.
    CONSTRAINT UQ_Suppliers_Name UNIQUE (Name),
    CONSTRAINT CK_Suppliers_Name_NotBlank CHECK (LTRIM(RTRIM(Name)) <> ''),
    -- Check: email is optional, but if present it must look like an email.
    CONSTRAINT CK_Suppliers_Email_Format CHECK (Email IS NULL OR Email LIKE '%_@_%._%')
);
GO

/* ---------------------------------------------------------------------
   Locations: places where stock is kept (warehouse, shelves, ...).
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Locations
(
    Id        INT IDENTITY(1,1) NOT NULL,
    Name      NVARCHAR(100)     NOT NULL,
    Section   NVARCHAR(100)     NULL,
    -- Default: the creation time is filled in automatically.
    CreatedAt DATETIME2(0)      NOT NULL CONSTRAINT DF_Locations_CreatedAt DEFAULT GETDATE(),

    CONSTRAINT PK_Locations PRIMARY KEY CLUSTERED (Id),
    -- Unique: two locations cannot share a name.
    CONSTRAINT UQ_Locations_Name UNIQUE (Name),
    CONSTRAINT CK_Locations_Name_NotBlank CHECK (LTRIM(RTRIM(Name)) <> '')
);
GO

/* ---------------------------------------------------------------------
   Products: the items the store sells.
   CurrentStock is kept in step with StockTransactions by
   sp_RecordStockMovement (the only place stock changes).
   A product is archived (IsActive = 0), never deleted, so history stays.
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
    CreatedAt    DATETIME2(0)      NOT NULL CONSTRAINT DF_Products_CreatedAt DEFAULT GETDATE(),

    CONSTRAINT PK_Products PRIMARY KEY CLUSTERED (Id),

    -- Foreign keys: every product belongs to a real category; a supplier is optional.
    -- NO ACTION means a category or supplier in use cannot be deleted.
    CONSTRAINT FK_Products_Categories FOREIGN KEY (CategoryId) REFERENCES dbo.Categories (Id) ON DELETE NO ACTION,
    CONSTRAINT FK_Products_Suppliers  FOREIGN KEY (SupplierId) REFERENCES dbo.Suppliers (Id)  ON DELETE NO ACTION,

    -- Unique: the SKU (stock keeping unit code) identifies one product only.
    CONSTRAINT UQ_Products_SKU UNIQUE (SKU),

    -- Checks: no negative money or quantities; SKU and name cannot be blank.
    CONSTRAINT CK_Products_UnitPrice    CHECK (UnitPrice >= 0),
    CONSTRAINT CK_Products_CurrentStock CHECK (CurrentStock >= 0),
    CONSTRAINT CK_Products_ReorderLevel CHECK (ReorderLevel >= 0),
    CONSTRAINT CK_Products_SKU_NotBlank  CHECK (LTRIM(RTRIM(SKU)) <> ''),
    CONSTRAINT CK_Products_Name_NotBlank CHECK (LTRIM(RTRIM(Name)) <> '')
);
GO

/* ---------------------------------------------------------------------
   StockTransactions: the stock ledger. One row for every stock change.
   Rows are only added, never edited.
     IN         stock received          (After = Before + Quantity)
     OUT        stock sold or used      (After = Before - Quantity)
     ADJUSTMENT stock count correction  (After may be higher or lower;
                                         Quantity = size of the change)
   StockBefore / StockAfter are an audit snapshot so every row proves
   its own arithmetic.
   There is no natural UNIQUE column here (many rows share the same
   product, place, person and time), so none is invented.
   --------------------------------------------------------------------- */
CREATE TABLE dbo.StockTransactions
(
    Id              INT IDENTITY(1,1) NOT NULL,
    ProductId       INT               NOT NULL,
    LocationId      INT               NOT NULL,
    AdminId         INT               NOT NULL,
    ChangeType      VARCHAR(10)       NOT NULL,
    QuantityChanged INT               NOT NULL,
    StockBefore     INT               NOT NULL,
    StockAfter      INT               NOT NULL,
    Notes           NVARCHAR(500)     NULL,
    -- Default: time of the movement is filled in automatically.
    CreatedAt       DATETIME2(0)      NOT NULL CONSTRAINT DF_StockTransactions_CreatedAt DEFAULT GETDATE(),

    CONSTRAINT PK_StockTransactions PRIMARY KEY CLUSTERED (Id),

    -- Foreign keys: a movement must point at a real product, place and admin.
    CONSTRAINT FK_StockTransactions_Products  FOREIGN KEY (ProductId)  REFERENCES dbo.Products (Id)  ON DELETE NO ACTION,
    CONSTRAINT FK_StockTransactions_Locations FOREIGN KEY (LocationId) REFERENCES dbo.Locations (Id) ON DELETE NO ACTION,
    CONSTRAINT FK_StockTransactions_Admins    FOREIGN KEY (AdminId)    REFERENCES dbo.Admins (Id)    ON DELETE NO ACTION,

    -- Checks: the movement must be a positive amount, of a known type,
    -- never leave stock negative, and the before/after numbers must add up.
    CONSTRAINT CK_StockTransactions_Quantity      CHECK (QuantityChanged > 0),
    CONSTRAINT CK_StockTransactions_ChangeType    CHECK (ChangeType IN ('IN', 'OUT', 'ADJUSTMENT')),
    CONSTRAINT CK_StockTransactions_StockNotNegative CHECK (StockBefore >= 0 AND StockAfter >= 0),
    CONSTRAINT CK_StockTransactions_StockMath     CHECK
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
   3. VIEWS  (the app reads only from these)
   ===================================================================== */

/* All products with category, supplier, stock value and stock status.
   Includes archived products; the app filters on IsActive. */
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
        CAST(p.UnitPrice * p.CurrentStock AS DECIMAL(14,2)) AS StockValue,
        CAST(CASE WHEN p.CurrentStock = 0                THEN 'OUT'
                  WHEN p.CurrentStock <= p.ReorderLevel  THEN 'LOW'
                  ELSE 'OK' END AS VARCHAR(12))          AS StockStatus,
        p.IsActive,
        p.CreatedAt
FROM    dbo.Products   AS p
JOIN    dbo.Categories AS c ON c.Id = p.CategoryId
LEFT JOIN dbo.Suppliers AS s ON s.Id = p.SupplierId;
GO

/* Active products at or below their reorder level, with the supplier's
   contact details so staff know whom to call. */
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
        CASE WHEN p.ReorderLevel - p.CurrentStock < 0 THEN 0
             ELSE p.ReorderLevel - p.CurrentStock END AS ShortBy,
        CAST(CASE WHEN p.CurrentStock = 0 THEN 'OUT' ELSE 'LOW' END AS VARCHAR(12)) AS StockStatus
FROM    dbo.Products   AS p
JOIN    dbo.Categories AS c ON c.Id = p.CategoryId
LEFT JOIN dbo.Suppliers AS s ON s.Id = p.SupplierId
WHERE   p.IsActive = 1
  AND   p.CurrentStock <= p.ReorderLevel;
GO

/* The full stock ledger with readable names.
   SignedQuantity is + for stock added and - for stock removed. */
CREATE VIEW dbo.vw_TransactionHistory
AS
SELECT  t.Id            AS TransactionId,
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

/* Categories with the number of ACTIVE products in each. */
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

/* Suppliers with the number of ACTIVE products they supply. */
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

/* Locations with how many stock movements happened there. */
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

/* Admin list for the screen. Deliberately leaves out PasswordHash. */
CREATE VIEW dbo.vw_AdminList
AS
SELECT  a.Id AS AdminId,
        a.FullName,
        a.Email,
        a.CreatedAt
FROM    dbo.Admins AS a;
GO

/* =====================================================================
   4. STORED PROCEDURES  (the app writes only through these)
   Every write proc: NOCOUNT + XACT_ABORT, TRY/CATCH, one transaction,
   trimmed inputs, friendly THROW messages.
   Note: a failing proc rolls back its own transaction. Do not call a
   write proc inside a larger transaction you still need after a failure.
   ===================================================================== */

/* ---------------------------------------------------------------------
   sp_RegisterAdmin
   Purpose : Create a new admin account.
   Params  : @FullName, @Email, @PasswordHash (already hashed by the app)
   Result  : one row: AdminId
   Errors  : 50005 blank name/hash or bad email
             50002 email already registered
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RegisterAdmin
    @FullName     NVARCHAR(100),
    @Email        NVARCHAR(255),
    @PasswordHash NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        SET @FullName     = LTRIM(RTRIM(@FullName));
        SET @Email        = LTRIM(RTRIM(@Email));
        SET @PasswordHash = LTRIM(RTRIM(@PasswordHash));

        IF @FullName IS NULL OR @FullName = ''
            THROW 50005, 'Full name is required.', 1;
        IF @Email IS NULL OR @Email NOT LIKE '%_@_%._%'
            THROW 50005, 'Enter a valid email address.', 1;
        IF @PasswordHash IS NULL OR @PasswordHash = ''
            THROW 50005, 'Password is required.', 1;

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
   Purpose : Fetch one admin (with password hash) so the app can check
             the password. Read-only.
   Params  : @Email
   Result  : 0 or 1 row: Id, FullName, Email, PasswordHash
   Errors  : none
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetAdminForLogin
    @Email NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT a.Id, a.FullName, a.Email, a.PasswordHash
    FROM   dbo.Admins AS a
    WHERE  a.Email = LTRIM(RTRIM(@Email));
END
GO

/* ---------------------------------------------------------------------
   sp_AddProduct
   Purpose : Add a product. If @InitialStock > 0 it also writes an 'IN'
             transaction "Opening stock" in the same transaction.
   Params  : @SKU, @Name, @Description (optional), @UnitPrice,
             @ReorderLevel, @CategoryId, @SupplierId (optional),
             @InitialStock (default 0), @LocationId and @AdminId
             (both required when @InitialStock > 0)
   Result  : one row: ProductId
   Errors  : 50005 blank SKU/name, negative price/reorder/stock,
                   or missing location/admin when opening stock is given
             50001 category, supplier, location or admin not found
             50002 SKU already used
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddProduct
    @SKU          NVARCHAR(50),
    @Name         NVARCHAR(150),
    @Description  NVARCHAR(1000) = NULL,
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
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);
        DECLARE @NewId INT;

        SET @SKU         = LTRIM(RTRIM(@SKU));
        SET @Name        = LTRIM(RTRIM(@Name));
        SET @Description = NULLIF(LTRIM(RTRIM(@Description)), '');
        SET @InitialStock = ISNULL(@InitialStock, 0);

        IF @SKU IS NULL OR @SKU = ''
            THROW 50005, 'SKU is required.', 1;
        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Product name is required.', 1;
        IF @UnitPrice IS NULL OR @UnitPrice < 0
            THROW 50005, 'Unit price cannot be negative.', 1;
        IF @ReorderLevel IS NULL OR @ReorderLevel < 0
            THROW 50005, 'Reorder level cannot be negative.', 1;
        IF @InitialStock < 0
            THROW 50005, 'Opening stock cannot be negative.', 1;

        IF @CategoryId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Categories WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;
        IF @SupplierId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Suppliers WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE SKU = @SKU)
        BEGIN
            SET @Msg = CONCAT('A product with SKU "', @SKU, '" already exists.');
            THROW 50002, @Msg, 1;
        END

        IF @InitialStock > 0
        BEGIN
            IF @LocationId IS NULL OR @AdminId IS NULL
                THROW 50005, 'Location and admin are required when opening stock is entered.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.Locations WHERE Id = @LocationId)
                THROW 50001, 'Location not found.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.Admins WHERE Id = @AdminId)
                THROW 50001, 'Admin not found.', 1;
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
             sp_RecordStockMovement for that).
   Params  : @ProductId, @SKU, @Name, @Description (optional), @UnitPrice,
             @ReorderLevel, @CategoryId, @SupplierId (optional)
   Result  : none
   Errors  : 50001 product, category or supplier not found
             50005 blank SKU/name or negative price/reorder level
             50002 SKU already used by another product
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateProduct
    @ProductId    INT,
    @SKU          NVARCHAR(50),
    @Name         NVARCHAR(150),
    @Description  NVARCHAR(1000) = NULL,
    @UnitPrice    DECIMAL(12,2),
    @ReorderLevel INT,
    @CategoryId   INT,
    @SupplierId   INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @SKU         = LTRIM(RTRIM(@SKU));
        SET @Name        = LTRIM(RTRIM(@Name));
        SET @Description = NULLIF(LTRIM(RTRIM(@Description)), '');

        IF NOT EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId)
            THROW 50001, 'Product not found.', 1;

        IF @SKU IS NULL OR @SKU = ''
            THROW 50005, 'SKU is required.', 1;
        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Product name is required.', 1;
        IF @UnitPrice IS NULL OR @UnitPrice < 0
            THROW 50005, 'Unit price cannot be negative.', 1;
        IF @ReorderLevel IS NULL OR @ReorderLevel < 0
            THROW 50005, 'Reorder level cannot be negative.', 1;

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
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_ArchiveProduct
    @ProductId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId)
            THROW 50001, 'Product not found.', 1;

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
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RestoreProduct
    @ProductId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.Products WITH (UPDLOCK, HOLDLOCK) WHERE Id = @ProductId)
            THROW 50001, 'Product not found.', 1;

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
   Purpose : The ONLY way stock changes. Locks the product row, works out
             the new stock, updates the product and writes the ledger row,
             all in one transaction.
   Params  : @ProductId, @LocationId, @AdminId
             @ChangeType  'IN', 'OUT' or 'ADJUSTMENT'
             @Quantity    amount for IN / OUT (must be > 0)
             @CountedStock  for ADJUSTMENT: the new counted total
                            (>= 0 and different from current stock)
             @Notes       optional
   Result  : one row: TransactionId, StockBefore, StockAfter
   Errors  : 50005 bad type, missing/zero quantity, bad counted stock,
                   or counted stock equals current stock
             50001 product, location or admin not found
             50006 product is archived
             50003 OUT quantity is more than the stock on hand
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_RecordStockMovement
    @ProductId    INT,
    @LocationId   INT,
    @AdminId      INT,
    @ChangeType   VARCHAR(10),
    @Quantity     INT = NULL,
    @CountedStock INT = NULL,
    @Notes        NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg      NVARCHAR(2048);
        DECLARE @Before   INT;
        DECLARE @After    INT;
        DECLARE @Qty      INT;
        DECLARE @IsActive BIT;
        DECLARE @PName    NVARCHAR(150);
        DECLARE @NewTxId  INT;

        SET @ChangeType = UPPER(LTRIM(RTRIM(@ChangeType)));
        SET @Notes      = NULLIF(LTRIM(RTRIM(@Notes)), '');

        IF @ChangeType IS NULL OR @ChangeType NOT IN ('IN', 'OUT', 'ADJUSTMENT')
            THROW 50005, 'Change type must be IN, OUT or ADJUSTMENT.', 1;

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
        IF NOT EXISTS (SELECT 1 FROM dbo.Admins WHERE Id = @AdminId)
            THROW 50001, 'Admin not found.', 1;

        IF @ChangeType = 'ADJUSTMENT'
        BEGIN
            IF @CountedStock IS NULL OR @CountedStock < 0
                THROW 50005, 'Counted stock is required and cannot be negative.', 1;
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
            SET @Qty = @Quantity;

            IF @ChangeType = 'OUT' AND @Qty > @Before
            BEGIN
                SET @Msg = CONCAT('Not enough stock. Only ', @Before, ' unit(s) of "', @PName, '" available, but ', @Qty, ' requested.');
                THROW 50003, @Msg, 1;
            END

            SET @After = CASE WHEN @ChangeType = 'IN' THEN @Before + @Qty ELSE @Before - @Qty END;
        END

        UPDATE dbo.Products SET CurrentStock = @After WHERE Id = @ProductId;

        INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes)
        VALUES (@ProductId, @LocationId, @AdminId, @ChangeType, @Qty, @Before, @After, @Notes);

        SET @NewTxId = CAST(SCOPE_IDENTITY() AS INT);

        SELECT @NewTxId AS TransactionId, @Before AS StockBefore, @After AS StockAfter;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_GetDashboardSummary
   Purpose : Headline numbers for the dashboard. Read-only.
             Product figures count ACTIVE products only.
   Params  : none
   Result  : one row: TotalActiveProducts, TotalStockUnits,
             TotalInventoryValue, LowStockCount (LOW + OUT),
             OutOfStockCount, MovementsLast7Days
   Errors  : none
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_GetDashboardSummary
AS
BEGIN
    SET NOCOUNT ON;

    SELECT  COUNT(*)                                                        AS TotalActiveProducts,
            ISNULL(SUM(o.CurrentStock), 0)                                  AS TotalStockUnits,
            CAST(ISNULL(SUM(o.StockValue), 0) AS DECIMAL(14,2))             AS TotalInventoryValue,
            ISNULL(SUM(CASE WHEN o.StockStatus IN ('LOW', 'OUT') THEN 1 ELSE 0 END), 0) AS LowStockCount,
            ISNULL(SUM(CASE WHEN o.StockStatus = 'OUT' THEN 1 ELSE 0 END), 0)           AS OutOfStockCount,
            (SELECT COUNT(*) FROM dbo.StockTransactions
             WHERE CreatedAt >= DATEADD(DAY, -7, GETDATE()))                AS MovementsLast7Days
    FROM    dbo.vw_InventoryOverview AS o
    WHERE   o.IsActive = 1;
END
GO

/* ---------------------------------------------------------------------
   sp_AddCategory
   Purpose : Add a category.
   Params  : @Name, @Description (optional)
   Result  : one row: CategoryId
   Errors  : 50005 blank name
             50002 name already used
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddCategory
    @Name        NVARCHAR(100),
    @Description NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name        = LTRIM(RTRIM(@Name));
        SET @Description = NULLIF(LTRIM(RTRIM(@Description)), '');

        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Category name is required.', 1;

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
             50005 blank name
             50002 name used by another category
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateCategory
    @CategoryId  INT,
    @Name        NVARCHAR(100),
    @Description NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name        = LTRIM(RTRIM(@Name));
        SET @Description = NULLIF(LTRIM(RTRIM(@Description)), '');

        IF NOT EXISTS (SELECT 1 FROM dbo.Categories WITH (UPDLOCK, HOLDLOCK) WHERE Id = @CategoryId)
            THROW 50001, 'Category not found.', 1;
        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Category name is required.', 1;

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
   Purpose : Delete a category that no product uses.
   Params  : @CategoryId
   Result  : none
   Errors  : 50001 category not found
             50004 at least one product (active or archived) uses it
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

        SELECT @InUse = COUNT(*) FROM dbo.Products WHERE CategoryId = @CategoryId;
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
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_AddSupplier
   Purpose : Add a supplier.
   Params  : @Name, @ContactPerson, @Email, @Phone (last three optional)
   Result  : one row: SupplierId
   Errors  : 50005 blank name or invalid email
             50002 name already used
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddSupplier
    @Name          NVARCHAR(150),
    @ContactPerson NVARCHAR(100) = NULL,
    @Email         NVARCHAR(255) = NULL,
    @Phone         NVARCHAR(30)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name          = LTRIM(RTRIM(@Name));
        SET @ContactPerson = NULLIF(LTRIM(RTRIM(@ContactPerson)), '');
        SET @Email         = NULLIF(LTRIM(RTRIM(@Email)), '');
        SET @Phone         = NULLIF(LTRIM(RTRIM(@Phone)), '');

        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Supplier name is required.', 1;
        IF @Email IS NOT NULL AND @Email NOT LIKE '%_@_%._%'
            THROW 50005, 'Enter a valid email address or leave it empty.', 1;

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
             50005 blank name or invalid email
             50002 name used by another supplier
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateSupplier
    @SupplierId    INT,
    @Name          NVARCHAR(150),
    @ContactPerson NVARCHAR(100) = NULL,
    @Email         NVARCHAR(255) = NULL,
    @Phone         NVARCHAR(30)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name          = LTRIM(RTRIM(@Name));
        SET @ContactPerson = NULLIF(LTRIM(RTRIM(@ContactPerson)), '');
        SET @Email         = NULLIF(LTRIM(RTRIM(@Email)), '');
        SET @Phone         = NULLIF(LTRIM(RTRIM(@Phone)), '');

        IF NOT EXISTS (SELECT 1 FROM dbo.Suppliers WITH (UPDLOCK, HOLDLOCK) WHERE Id = @SupplierId)
            THROW 50001, 'Supplier not found.', 1;
        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Supplier name is required.', 1;
        IF @Email IS NOT NULL AND @Email NOT LIKE '%_@_%._%'
            THROW 50005, 'Enter a valid email address or leave it empty.', 1;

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
   Purpose : Delete a supplier that no product uses.
   Params  : @SupplierId
   Result  : none
   Errors  : 50001 supplier not found
             50004 at least one product (active or archived) uses it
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

        SELECT @InUse = COUNT(*) FROM dbo.Products WHERE SupplierId = @SupplierId;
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
        THROW;
    END CATCH
END
GO

/* ---------------------------------------------------------------------
   sp_AddLocation
   Purpose : Add a stock location.
   Params  : @Name, @Section (optional)
   Result  : one row: LocationId
   Errors  : 50005 blank name
             50002 name already used
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_AddLocation
    @Name    NVARCHAR(100),
    @Section NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name    = LTRIM(RTRIM(@Name));
        SET @Section = NULLIF(LTRIM(RTRIM(@Section)), '');

        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Location name is required.', 1;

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
             50005 blank name
             50002 name used by another location
   --------------------------------------------------------------------- */
CREATE PROCEDURE dbo.sp_UpdateLocation
    @LocationId INT,
    @Name       NVARCHAR(100),
    @Section    NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Msg NVARCHAR(2048);

        SET @Name    = LTRIM(RTRIM(@Name));
        SET @Section = NULLIF(LTRIM(RTRIM(@Section)), '');

        IF NOT EXISTS (SELECT 1 FROM dbo.Locations WITH (UPDLOCK, HOLDLOCK) WHERE Id = @LocationId)
            THROW 50001, 'Location not found.', 1;
        IF @Name IS NULL OR @Name = ''
            THROW 50005, 'Location name is required.', 1;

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
   Purpose : Delete a location that has no stock movements.
   Params  : @LocationId
   Result  : none
   Errors  : 50001 location not found
             50004 at least one stock transaction uses it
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

        SELECT @InUse = COUNT(*) FROM dbo.StockTransactions WHERE LocationId = @LocationId;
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
   Errors  : 50007 stock history cannot be edited or deleted
   --------------------------------------------------------------------- */
CREATE TRIGGER dbo.trg_StockTransactions_BlockChanges
ON dbo.StockTransactions
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50007, 'Stock history cannot be edited or deleted. Record a new ADJUSTMENT instead.', 1;
END
GO
/* =====================================================================
   5. SEED DATA
   Sample store: 2 admins, 8 categories, 6 suppliers, 5 locations,
   40 products and about 150 stock movements over the last 60 days.
   Login: admin@invtracker.local / Admin@123
          maria.santos@invtracker.local / Admin@123
   The password hash below is a real ASP.NET Core PasswordHasher v3 hash
   of "Admin@123" (checked with VerifyHashedPassword before pasting).
   ===================================================================== */
SET NOCOUNT ON;
GO

INSERT INTO dbo.Admins (FullName, Email, PasswordHash)
VALUES
 (N'Juan Dela Cruz', N'admin@invtracker.local',
  N'AQAAAAIAAYagAAAAEKt+aHWJqDhPKQmQViD4Rbu5FnLG5WayDitMDfCej5vUrD4eZLqbh/ohYBag7u4D0g=='),
 (N'Maria Santos',   N'maria.santos@invtracker.local',
  N'AQAAAAIAAYagAAAAEKt+aHWJqDhPKQmQViD4Rbu5FnLG5WayDitMDfCej5vUrD4eZLqbh/ohYBag7u4D0g==');

INSERT INTO dbo.Categories (Name, Description)
VALUES
 (N'Hand Tools',       N'Hammers, pliers, wrenches, saws and measuring tools'),
 (N'Power Tools',      N'Corded drills, grinders, saws and sanders'),
 (N'Fasteners',        N'Nails, screws, bolts and anchors'),
 (N'Electrical',       N'Wire, breakers, outlets, bulbs and cords'),
 (N'Plumbing',         N'Pipes, fittings, faucets and sealants'),
 (N'Paint & Supplies', N'Paint, brushes, rollers and thinners'),
 (N'Garden & Outdoor', N'Hoses, shovels and sprayers'),
 (N'Safety Gear',      N'Gloves, goggles, helmets and masks');

INSERT INTO dbo.Suppliers (Name, ContactPerson, Email, Phone)
VALUES
 (N'Manila Hardware Trading Corp.', N'Ramon Dela Cruz',  N'ramon@manilahardware.ph',   N'+63 2 8721 4410'),
 (N'Pioneer Tools & Machinery Inc.', N'Liza Fernandez',   N'sales@pioneertools.ph',     N'+63 917 555 0142'),
 (N'Lucky Fasteners Supply',         N'Benny Tan',        N'benny@luckyfasteners.ph',   N'+63 2 8363 2275'),
 (N'Brightwire Electrical Supply',   N'Carla Mendoza',    N'orders@brightwire.ph',      N'+63 928 555 0187'),
 (N'AquaFlow Plumbing Depot',        N'Eduardo Villanueva', N'edu@aquaflow.ph',         N'+63 2 8535 6091'),
 (N'Greenfield Paint & Garden Wholesale', N'Teresa Aquino', N'teresa@greenfieldwholesale.ph', N'+63 939 555 0126');

INSERT INTO dbo.Locations (Name, Section)
VALUES
 (N'Main Warehouse', N'Receiving and bulk storage'),
 (N'Front Store',    N'Sales floor'),
 (N'Shelf A',        N'Hand and power tools'),
 (N'Shelf B',        N'Fasteners and electrical'),
 (N'Paint Storage',  N'Paint, thinners and sealants');
GO

/* ---- Products ----------------------------------------------------------
   #Seed holds the wanted final stock (Target) for each product. Products
   are first created with stock 0; stock is then built up by the ledger
   rows below and finally copied from the last ledger row of each product. */
CREATE TABLE #Seed
(
    Id INT PRIMARY KEY, SKU NVARCHAR(50), Name NVARCHAR(150), Description NVARCHAR(1000),
    UnitPrice DECIMAL(12,2), ReorderLevel INT, CategoryId INT, SupplierId INT, Target INT, IsActive BIT
);

INSERT INTO #Seed (Id, SKU, Name, Description, UnitPrice, ReorderLevel, CategoryId, SupplierId, Target, IsActive)
VALUES
 ( 1, N'HW-HAM-016', N'Claw Hammer 16oz',          N'Steel head, fiberglass handle with rubber grip',      285.00, 10, 1, 1,  24, 1),
 ( 2, N'HW-SCR-PH2', N'Phillips Screwdriver #2',   N'Magnetic tip, 150mm shaft',                            95.00, 12, 1, 1,   8, 1),
 ( 3, N'HW-PLR-008', N'Combination Pliers 8in',    N'Drop-forged steel, insulated handles',                245.00,  8, 1, 1,  19, 1),
 ( 4, N'HW-WRN-010', N'Adjustable Wrench 10in',    N'Chrome vanadium steel, etched scale',                 320.00,  8, 1, 1,  14, 1),
 ( 5, N'HW-TAP-005', N'Measuring Tape 5m',         N'Auto-lock steel tape, metric and inch',               135.00, 15, 1, 1,  41, 1),
 ( 6, N'HW-HSW-012', N'Hacksaw 12in Frame',        N'Adjustable frame, comes with one blade',              260.00,  6, 1, 1,   0, 1),
 ( 7, N'HW-LVL-024', N'Spirit Level 24in',         N'Aluminum body with three vials',                      390.00,  5, 1, 1,  11, 1),
 ( 8, N'PT-DRL-600', N'Electric Drill 600W',       N'13mm keyless chuck, variable speed',                 2450.00,  4, 2, 2,   9, 1),
 ( 9, N'PT-GRD-004', N'Angle Grinder 4in',         N'710W motor, side handle and wheel guard',            2150.00,  4, 2, 2,   3, 1),
 (10, N'PT-JSW-500', N'Jigsaw 500W',               N'Variable speed, tool-free blade change',             2890.00,  3, 2, 2,   6, 1),
 (11, N'PT-SND-ORB', N'Orbital Sander 200W',       N'Hook-and-loop pad with dust bag',                    3250.00,  3, 2, 2,   5, 1),
 (12, N'PT-BIT-013', N'Drill Bit Set 13pc',        N'HSS bits 1.5mm to 6.5mm in a case',                   450.00,  8, 2, 2,  22, 1),
 (13, N'FS-NAL-2IN', N'Common Nails 2in (1kg)',    N'Bright finish wire nails',                             85.00, 30, 3, 3, 120, 1),
 (14, N'FS-NAL-3IN', N'Common Nails 3in (1kg)',    N'Bright finish wire nails',                             85.00, 30, 3, 3,  95, 1),
 (15, N'FS-SCR-W08', N'Wood Screws #8 x 1in (100pcs)', N'Zinc plated Phillips head',                        70.00, 25, 3, 3,  18, 1),
 (16, N'FS-BLT-M10', N'Hex Bolt M10 x 50mm with Nut', N'Grade 5 zinc plated',                               18.00, 50, 3, 3, 210, 1),
 (17, N'FS-ANC-06M', N'Concrete Anchor 6mm (box of 50)', N'Expansion sleeve anchors',                      160.00, 10, 3, 3,  27, 1),
 (18, N'EL-WIR-200', N'THHN Wire 2.0 sq.mm (75m roll)', N'Stranded copper, PEZA approved',                2650.00,  5, 4, 4,  12, 1),
 (19, N'EL-BRK-20A', N'Circuit Breaker 20A 1-Pole', N'Plug-in type, 10kA',                                 285.00, 10, 4, 4,   4, 1),
 (20, N'EL-OUT-2G',  N'Convenience Outlet 2-Gang', N'Universal type with plate',                            95.00, 20, 4, 4,  58, 1),
 (21, N'EL-LED-09W', N'LED Bulb 9W Daylight',      N'E27 base, 6500K',                                       75.00, 40, 4, 4, 160, 1),
 (22, N'EL-EXT-05M', N'Extension Cord 5m 4-Outlet', N'With surge switch, 10A',                              360.00,  8, 4, 4,  15, 1),
 (23, N'EL-TAP-BLK', N'Electrical Tape Black',     N'PVC insulating tape, 18mm x 10m',                       35.00, 30, 4, 4,   0, 1),
 (24, N'PL-PVC-100', N'PVC Pipe 1in x 3m',         N'Schedule 40 water pipe',                               165.00, 15, 5, 5,  33, 1),
 (25, N'PL-ELB-100', N'PVC Elbow 1in',             N'90 degree fitting',                                     18.00, 40, 5, 5,  62, 1),
 (26, N'PL-FCT-LAV', N'Lavatory Faucet Chrome',    N'Single lever, includes flexible hoses',                580.00,  6, 5, 5,  13, 1),
 (27, N'PL-TEF-TAP', N'Teflon Tape',               N'Thread sealant tape, 12mm x 10m',                       12.00, 50, 5, 5, 140, 1),
 (28, N'PL-CMT-250', N'PVC Solvent Cement 250ml',  N'For PVC pipes and fittings',                           120.00, 12, 5, 5,   7, 1),
 (29, N'PA-LAT-04L', N'Latex Paint White 4L',      N'Flat finish, interior and exterior',                  1150.00, 10, 6, 6,  26, 1),
 (30, N'PA-ENM-01L', N'Gloss Enamel Paint 1L',     N'Quick-dry enamel, glossy finish',                      420.00, 10, 6, 6,  17, 1),
 (31, N'PA-BRS-02I', N'Paint Brush 2in',           N'Synthetic bristles, wooden handle',                     85.00, 20, 6, 6,  44, 1),
 (32, N'PA-ROL-09I', N'Paint Roller Set 9in',      N'Roller, tray and handle',                              210.00, 10, 6, 6,  14, 1),
 (33, N'PA-THN-01L', N'Lacquer Thinner 1L',        N'For lacquer and enamel thinning',                      165.00, 12, 6, 6,  20, 1),
 (34, N'GD-HSE-15M', N'Garden Hose 15m',           N'Reinforced PVC with spray nozzle',                     780.00,  5, 7, 6,  10, 1),
 (35, N'GD-SHV-RND', N'Round Point Shovel',        N'Steel blade, wooden handle (bought locally)',          450.00,  5, 7, NULL, 8, 1),
 (36, N'GD-SPR-02L', N'Hand Sprayer 2L',           N'Pump pressure sprayer',                                210.00,  6, 7, 6,   4, 1),
 (37, N'SF-GLV-LTH', N'Leather Work Gloves',       N'Cowhide palm, reinforced fingers',                     150.00, 15, 8, 1,  38, 1),
 (38, N'SF-GOG-CLR', N'Safety Goggles Clear',      N'Anti-fog, side vents',                                 120.00, 10, 8, 4,  25, 1),
 (39, N'SF-HLM-YLW', N'Hard Hat Yellow (old model)', N'Discontinued model, replaced by SF-HLM-ADJ',        260.00,  8, 8, 4,  12, 0),
 (40, N'SF-MSK-N95', N'N95 Dust Mask (box of 20)', N'Archived: supplier stopped carrying this brand',      380.00, 10, 8, 4,  16, 0);

-- Products were "created" before their first stock movement (62 days ago).
INSERT INTO dbo.Products (SKU, Name, Description, UnitPrice, CurrentStock, ReorderLevel, CategoryId, SupplierId, IsActive, CreatedAt)
SELECT SKU, Name, Description, UnitPrice, 0, ReorderLevel, CategoryId, SupplierId, IsActive, DATEADD(DAY, -62, GETDATE())
FROM   #Seed
ORDER  BY Id;
GO

/* ---- Stock movements ---------------------------------------------------
   For each product the plan is:
     1 = opening delivery (IN)
     middle step(s) = small sales or a count fix
     last = whatever brings the stock to the wanted final level
   Movement sizes come from CHECKSUM(), so the seed is the same every run.
   Products 1-30 get 4 movements and 31-40 get 3, giving 150 rows.
   Dates are spread across the last 60 days; every 4th product has its last
   movement in the last 3 days so the dashboard "last 7 days" is not empty.
   Running totals are built with a window SUM, so each StockBefore equals the
   previous StockAfter of the same product. */
CREATE TABLE #K (k INT PRIMARY KEY);
INSERT INTO #K VALUES (1), (2), (3), (4);

SELECT  s.Id AS ProductId, s.CategoryId, s.Target, k.k AS Seq, x.N,
        CASE WHEN y.E0 = s.Target THEN y.E0 + 1 ELSE y.E0 END AS Extra   -- stock just before the last movement
INTO    #Base
FROM    #Seed AS s
CROSS APPLY (SELECT CASE WHEN s.Id <= 30 THEN 4 ELSE 3 END AS N) AS x
CROSS APPLY (SELECT 10 + ABS(CHECKSUM(s.Id * 13)) % 25 AS E0) AS y
CROSS JOIN #K AS k
WHERE   k.k <= x.N;

SELECT  b.ProductId, b.CategoryId, b.Target, b.Seq, b.N, b.Extra,
        CASE WHEN b.Seq = b.N THEN b.Target - b.Extra                                   -- last: land on the target
             WHEN b.Seq = 1   THEN 0                                                    -- filled in below
             WHEN b.Seq = 3 AND b.ProductId % 5 = 0
                  THEN -(1 + ABS(CHECKSUM(b.ProductId * 101 + b.Seq * 17)) % 3)         -- small count fix
             ELSE -(1 + ABS(CHECKSUM(b.ProductId * 101 + b.Seq * 17)) % 8) END AS Delta -- small sale
INTO    #M
FROM    #Base AS b;

-- The opening delivery must cover the small middle steps and leave "Extra" on the shelf.
UPDATE m
SET    Delta = m.Extra - ISNULL((SELECT SUM(x.Delta) FROM #M AS x
                                 WHERE x.ProductId = m.ProductId AND x.Seq BETWEEN 2 AND m.N - 1), 0)
FROM   #M AS m
WHERE  m.Seq = 1;

;WITH Run AS
(
    SELECT  m.*,
            SUM(m.Delta) OVER (PARTITION BY m.ProductId ORDER BY m.Seq ROWS UNBOUNDED PRECEDING) AS After,
            ABS(CHECKSUM(m.ProductId * 53 + m.Seq * 29)) AS H,
            CASE WHEN m.Delta > 0 THEN 'IN'
                 WHEN (m.Seq = 3 AND m.N = 4 AND m.ProductId % 5 = 0)
                   OR (m.Seq = m.N AND m.Target > 0 AND m.ProductId % 3 = 0) THEN 'ADJUSTMENT'
                 ELSE 'OUT' END AS ChangeType,
            CASE WHEN m.Seq = m.N AND m.ProductId % 4 = 0 THEN m.ProductId % 3
                 WHEN m.Seq = m.N THEN 4 + (m.ProductId * 7) % 14
                 ELSE 59 - ((m.Seq - 1) * 55 / (m.N - 1)) - ABS(CHECKSUM(m.ProductId * 7 + m.Seq)) % 3 END AS DaysAgo
    FROM    #M AS m
),
Rows2 AS
(
    SELECT  r.*,
            CAST(DATEADD(MINUTE, -(r.H % 480), DATEADD(DAY, -r.DaysAgo, GETDATE())) AS DATETIME2(0)) AS At
    FROM    Run AS r
)
INSERT INTO dbo.StockTransactions (ProductId, LocationId, AdminId, ChangeType, QuantityChanged, StockBefore, StockAfter, Notes, CreatedAt)
SELECT  r.ProductId,
        CASE r.ChangeType
             WHEN 'IN'  THEN CASE WHEN r.CategoryId = 6 THEN 5 WHEN r.H % 3 = 0 THEN 2 ELSE 1 END
             WHEN 'OUT' THEN CHOOSE(r.H % 4 + 1, 2, 2, 3, 4)
             ELSE CHOOSE(r.H % 2 + 1, 3, 4) END,
        CASE WHEN r.H % 3 = 0 THEN 2 ELSE 1 END,
        r.ChangeType,
        ABS(r.Delta),
        r.After - r.Delta,
        r.After,
        CASE r.ChangeType
             WHEN 'IN'  THEN CASE WHEN r.Seq = 1 OR r.H % 4 <> 0
                                  THEN CONCAT('Supplier delivery PO-', 1000 + r.H % 90)
                                  ELSE 'Restock from main warehouse' END
             WHEN 'OUT' THEN CHOOSE(r.H % 4 + 1, 'Walk-in sale', 'Contractor bulk order', 'Online order pickup', 'Used for store repairs')
             ELSE CHOOSE(r.H % 3 + 1, 'Cycle count fix', 'Damaged in transit', 'Recount after shelf reorganization') END,
        r.At
FROM    Rows2 AS r
ORDER BY r.At, r.ProductId;

-- Current stock = StockAfter of each product's last ledger row.
UPDATE p
SET    CurrentStock = t.StockAfter
FROM   dbo.Products AS p
JOIN  (SELECT ProductId, StockAfter,
              ROW_NUMBER() OVER (PARTITION BY ProductId ORDER BY CreatedAt DESC, Id DESC) AS rn
       FROM   dbo.StockTransactions) AS t
       ON t.ProductId = p.Id AND t.rn = 1;

-- Safety check: every product must end exactly on its planned stock.
IF EXISTS (SELECT 1 FROM dbo.Products AS p JOIN #Seed AS s ON s.Id = p.Id WHERE p.CurrentStock <> s.Target)
    THROW 51000, 'Seed failed: a product did not reach its planned stock.', 1;

DROP TABLE #K, #Base, #M, #Seed;
GO

PRINT 'InventoryTrackerDb built and seeded.';
GO
