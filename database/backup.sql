/* =====================================================================
   INVENTORY TRACKER  -  full database backup

   Run (default folder is the SQL Server default backup folder):
     sqlcmd -S localhost -E -C -b -i database\backup.sql
   Another folder (the SQL Server service account must be able to write there):
     sqlcmd -S localhost -E -C -b -v BackupDir="D:\Backups" -i database\backup.sql

   Steps: BACKUP (compressed when the edition supports it, with checksums),
   then RESTORE VERIFYONLY to prove the file can be read back.
   ===================================================================== */
:setvar BackupDir ""

SET NOCOUNT ON;
USE master;
GO

DECLARE @dir NVARCHAR(260) = N'$(BackupDir)';
IF @dir = N'' SET @dir = CONVERT(NVARCHAR(260), SERVERPROPERTY('InstanceDefaultBackupPath'));
IF RIGHT(@dir, 1) = N'\' SET @dir = LEFT(@dir, LEN(@dir) - 1);

DECLARE @file NVARCHAR(300) = @dir + N'\InventoryTrackerDb_full.bak';
-- Compression is available in Standard, Enterprise and Developer editions (EngineEdition 2 and 3).
DECLARE @compress NVARCHAR(20) = CASE WHEN CONVERT(INT, SERVERPROPERTY('EngineEdition')) IN (2, 3, 5, 8) THEN N'COMPRESSION, ' ELSE N'' END;

DECLARE @sql NVARCHAR(MAX) =
    N'BACKUP DATABASE InventoryTrackerDb TO DISK = N''' + REPLACE(@file, N'''', N'''''') + N''' ' +
    N'WITH INIT, ' + @compress + N'CHECKSUM, STATS = 10;';
PRINT N'Backup file: ' + @file;
EXEC sys.sp_executesql @sql;

SET @sql = N'RESTORE VERIFYONLY FROM DISK = N''' + REPLACE(@file, N'''', N'''''') + N''' WITH CHECKSUM;';
EXEC sys.sp_executesql @sql;
GO

/* ---------------------------------------------------------------------
   Restore example (not run). This replaces the current database:

   USE master;
   ALTER DATABASE InventoryTrackerDb SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
   RESTORE DATABASE InventoryTrackerDb
       FROM DISK = N'<folder>\InventoryTrackerDb_full.bak'
       WITH REPLACE, RECOVERY, STATS = 10;
   ALTER DATABASE InventoryTrackerDb SET MULTI_USER;

   To restore under another name, add WITH MOVE for each file:
   RESTORE FILELISTONLY FROM DISK = N'<folder>\InventoryTrackerDb_full.bak';
   --------------------------------------------------------------------- */