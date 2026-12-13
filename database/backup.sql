/* =====================================================================
   INVENTORY TRACKER  -  database backup (check, full backup, log backup, verify)

   Run (BackupDir is a sqlcmd variable, so it must always be given).
   An empty value means the SQL Server default backup folder:
     sqlcmd -S localhost -E -C -b -v BackupDir="" -i database\backup.sql
   Another folder (the SQL Server service account must be able to write there):
     sqlcmd -S localhost -E -C -b -v BackupDir="D:\Backups" -i database\backup.sql

   Steps
     1. DBCC CHECKDB             prove the database has no corruption BEFORE it is backed up
     2. BACKUP DATABASE          full backup (compressed when the edition supports it, with checksums)
     3. BACKUP LOG               log backup straight after the full backup (see the note below)
     4. RESTORE VERIFYONLY       read both files back and check their checksums
                                 (this proves the files are readable; it is not a test restore,
                                 a real restore is shown in the comment at the end)

   File names: with @UseTimestamp = 1 (the default below) every run writes new files
     InventoryTrackerDb_full_yyyymmdd_hhmmss.bak and InventoryTrackerDb_log_yyyymmdd_hhmmss.trn,
     so older backups are kept. Set @UseTimestamp = 0 to overwrite one fixed file
     (InventoryTrackerDb_full.bak) on every run.

   Why a log backup: the database uses the FULL recovery model, so SQL Server keeps every
   log record until a log backup has copied it. Without log backups the transaction log
   would grow without limit. A log backup also makes point-in-time restore possible.
   ===================================================================== */
SET NOCOUNT ON;
USE master;
GO

DECLARE @UseTimestamp BIT = 1;      -- 1 = new file names with a time stamp, 0 = one fixed file name

DECLARE @dir NVARCHAR(260) = N'$(BackupDir)';
IF @dir = N'' SET @dir = CONVERT(NVARCHAR(260), SERVERPROPERTY('InstanceDefaultBackupPath'));
IF RIGHT(@dir, 1) = N'\' SET @dir = LEFT(@dir, LEN(@dir) - 1);

DECLARE @stamp NVARCHAR(20) = CASE WHEN @UseTimestamp = 1
                                   THEN N'_' + FORMAT(SYSDATETIME(), N'yyyyMMdd_HHmmss') ELSE N'' END;
DECLARE @fullFile NVARCHAR(300) = @dir + N'\InventoryTrackerDb_full' + @stamp + N'.bak';
DECLARE @logFile  NVARCHAR(300) = @dir + N'\InventoryTrackerDb_log'  + @stamp + N'.trn';

-- Compression is available in Standard, Enterprise/Developer editions, Azure SQL Database and
-- Managed Instance (EngineEdition 2 Standard, 3 Enterprise/Developer, 5 Azure SQL Database, 8 Managed Instance).
-- Express (4) does not support it.
DECLARE @compress NVARCHAR(20) = CASE WHEN CONVERT(INT, SERVERPROPERTY('EngineEdition')) IN (2, 3, 5, 8) THEN N'COMPRESSION, ' ELSE N'' END;
DECLARE @sql NVARCHAR(MAX);

-- 1. Consistency check first: do not back up a damaged database without knowing it.
PRINT N'1. DBCC CHECKDB (no output below means no problems found)';
DBCC CHECKDB (N'InventoryTrackerDb') WITH NO_INFOMSGS;

-- 2. Full backup.
PRINT N'2. Full backup: ' + @fullFile;
SET @sql = N'BACKUP DATABASE InventoryTrackerDb TO DISK = N''' + REPLACE(@fullFile, N'''', N'''''') + N''' ' +
           N'WITH INIT, ' + @compress + N'CHECKSUM, STATS = 25;';
EXEC sys.sp_executesql @sql;

-- 3. Log backup (only possible and needed in FULL or BULK_LOGGED recovery).
IF (SELECT recovery_model_desc FROM sys.databases WHERE name = N'InventoryTrackerDb') IN (N'FULL', N'BULK_LOGGED')
BEGIN
    PRINT N'3. Log backup: ' + @logFile;
    SET @sql = N'BACKUP LOG InventoryTrackerDb TO DISK = N''' + REPLACE(@logFile, N'''', N'''''') + N''' ' +
               N'WITH INIT, ' + @compress + N'CHECKSUM, STATS = 25;';
    EXEC sys.sp_executesql @sql;
END
ELSE
    PRINT N'3. Log backup skipped: the database is in SIMPLE recovery.';

-- 4. Read the files back.
PRINT N'4. RESTORE VERIFYONLY';
SET @sql = N'RESTORE VERIFYONLY FROM DISK = N''' + REPLACE(@fullFile, N'''', N'''''') + N''' WITH CHECKSUM;';
EXEC sys.sp_executesql @sql;
IF (SELECT recovery_model_desc FROM sys.databases WHERE name = N'InventoryTrackerDb') IN (N'FULL', N'BULK_LOGGED')
BEGIN
    SET @sql = N'RESTORE VERIFYONLY FROM DISK = N''' + REPLACE(@logFile, N'''', N'''''') + N''' WITH CHECKSUM;';
    EXEC sys.sp_executesql @sql;
END
GO

/* ---------------------------------------------------------------------
   Restore example (not run). It REPLACES the current database.
   Use the real file names from the backup output above.

   -- A. Back to the moment of the full backup:
   USE master;
   ALTER DATABASE InventoryTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
   RESTORE DATABASE InventoryTrackerDb
       FROM DISK = N'<folder>\InventoryTrackerDb_full_<stamp>.bak'
       WITH REPLACE, RECOVERY, CHECKSUM, STATS = 10;
   ALTER DATABASE InventoryTrackerDb SET MULTI_USER;

   -- B. Full backup plus the log backup (everything up to the log backup):
   USE master;
   ALTER DATABASE InventoryTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
   RESTORE DATABASE InventoryTrackerDb
       FROM DISK = N'<folder>\InventoryTrackerDb_full_<stamp>.bak'
       WITH REPLACE, NORECOVERY, CHECKSUM, STATS = 10;       -- NORECOVERY: more files follow
   RESTORE LOG InventoryTrackerDb
       FROM DISK = N'<folder>\InventoryTrackerDb_log_<stamp>.trn'
       WITH RECOVERY, CHECKSUM;                              -- RECOVERY: last file, bring online
   ALTER DATABASE InventoryTrackerDb SET MULTI_USER;

   -- C. Restore as a copy under another name (a safe test restore; add WITH MOVE for each file):
   RESTORE FILELISTONLY FROM DISK = N'<folder>\InventoryTrackerDb_full_<stamp>.bak';
   RESTORE DATABASE InventoryTrackerDb_RestoreTest
       FROM DISK = N'<folder>\InventoryTrackerDb_full_<stamp>.bak'
       WITH MOVE N'InventoryTrackerDb'     TO N'<data folder>\InventoryTrackerDb_RestoreTest.mdf',
            MOVE N'InventoryTrackerDb_log' TO N'<data folder>\InventoryTrackerDb_RestoreTest.ldf',
            RECOVERY, CHECKSUM;
   DBCC CHECKDB (N'InventoryTrackerDb_RestoreTest') WITH NO_INFOMSGS;
   DROP DATABASE InventoryTrackerDb_RestoreTest;
   --------------------------------------------------------------------- */
