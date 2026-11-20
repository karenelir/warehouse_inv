/* =====================================================================
   07_backup_restore.sql  -  Backup chain and restore test
   Session 09: transaction log, recovery model, full / differential /
   log backups, restore chain, RPO and RTO.

   What it does
     1. Confirms the FULL recovery model.
     2. FULL backup        -> starts the backup chain.
     3. DIFFERENTIAL       -> what changed since the full backup.
     4. LOG backup         -> what changed since the last log backup;
                              in FULL recovery only this frees the log.
     5. Restores the chain into WarehouseDBCopy
        (full NORECOVERY -> differential NORECOVERY -> log RECOVERY).
     6. Compares the copy with the original.

   Files go to the instance's default backup folder, which the SQL Server
   service account can always write to. Run as an administrator:
     sqlcmd -S localhost -E -C -i database\07_backup_restore.sql

   Backup plan for a real deployment (RPO / RTO)
     Full backup every night, differential every 6 hours, log every
     15 minutes  ->  RPO = 15 minutes of data at most.
     After a crash, a tail-log backup (BACKUP LOG ... WITH NO_TRUNCATE)
     saves the log that is left, so even those minutes can be kept.
     RTO = time to restore one full + one differential + the logs.
   ===================================================================== */
USE master;
GO
SET NOCOUNT ON;

DECLARE @dir  NVARCHAR(400) = CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS NVARCHAR(400)) + N'\';
DECLARE @data NVARCHAR(400) = CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(400));
DECLARE @log  NVARCHAR(400) = CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS NVARCHAR(400));
DECLARE @full NVARCHAR(500) = @dir + N'WarehouseDB_Full.bak';
DECLARE @diff NVARCHAR(500) = @dir + N'WarehouseDB_Diff.bak';
DECLARE @trn  NVARCHAR(500) = @dir + N'WarehouseDB_Log.trn';
DECLARE @mdf  NVARCHAR(500) = @data + N'WarehouseDBCopy.mdf';
DECLARE @ldf  NVARCHAR(500) = @log  + N'WarehouseDBCopy_log.ldf';

/* ---------- 1. Recovery model ------------------------------------------
   FULL keeps every log record until a LOG backup copies it, which allows
   a restore to any point in time. Note: until the first FULL backup the
   database behaves as SIMPLE, because there is no chain to continue.   */
IF (SELECT recovery_model_desc FROM sys.databases WHERE name = N'WarehouseDB') <> N'FULL'
    ALTER DATABASE WarehouseDB SET RECOVERY FULL;

SELECT name, recovery_model_desc FROM sys.databases WHERE name = N'WarehouseDB';

/* ---------- 2. Full backup --------------------------------------------- */
BACKUP DATABASE WarehouseDB TO DISK = @full
    WITH INIT, CHECKSUM, COMPRESSION, NAME = N'WarehouseDB full';

/* ---------- 3. Differential backup ------------------------------------- */
BACKUP DATABASE WarehouseDB TO DISK = @diff
    WITH DIFFERENTIAL, INIT, CHECKSUM, COMPRESSION, NAME = N'WarehouseDB differential';

/* ---------- 4. Log backup: the used part of the log goes down ---------- */
SELECT 'before log backup' AS Moment,
       CAST(used_log_space_in_percent AS DECIMAL(5,1)) AS Log_Used_Pct
FROM WarehouseDB.sys.dm_db_log_space_usage;

BACKUP LOG WarehouseDB TO DISK = @trn
    WITH INIT, CHECKSUM, COMPRESSION, NAME = N'WarehouseDB log';

SELECT 'after log backup' AS Moment,
       CAST(used_log_space_in_percent AS DECIMAL(5,1)) AS Log_Used_Pct
FROM WarehouseDB.sys.dm_db_log_space_usage;

/* The backup files are readable (checksums verified, nothing restored) */
RESTORE VERIFYONLY FROM DISK = @full WITH CHECKSUM;

/* ---------- 5. Restore the chain into a copy ----------------------------
   NORECOVERY = "wait, more files are coming"; RECOVERY only on the last.
   MOVE gives the copy its own files so the original is not touched.     */
IF DB_ID(N'WarehouseDBCopy') IS NOT NULL
    ALTER DATABASE WarehouseDBCopy SET SINGLE_USER WITH ROLLBACK IMMEDIATE;

RESTORE DATABASE WarehouseDBCopy FROM DISK = @full
    WITH MOVE N'WarehouseDB'     TO @mdf,
         MOVE N'WarehouseDB_log' TO @ldf,
         NORECOVERY, REPLACE;
RESTORE DATABASE WarehouseDBCopy FROM DISK = @diff WITH NORECOVERY;
RESTORE LOG      WarehouseDBCopy FROM DISK = @trn  WITH RECOVERY;

ALTER DATABASE WarehouseDBCopy SET MULTI_USER;
GO

/* ---------- 6. The copy must equal the original ------------------------- */
SELECT 'WarehouseDB' AS DatabaseName,
       (SELECT COUNT_BIG(*) FROM WarehouseDB.dbo.StockMovement) AS Movements,
       (SELECT SUM(QtyOnHand) FROM WarehouseDB.dbo.Stock)        AS UnitsOnHand,
       (SELECT COUNT(*) FROM WarehouseDB.dbo.CustomerOrder)      AS Orders
UNION ALL
SELECT 'WarehouseDBCopy',
       (SELECT COUNT_BIG(*) FROM WarehouseDBCopy.dbo.StockMovement),
       (SELECT SUM(QtyOnHand) FROM WarehouseDBCopy.dbo.Stock),
       (SELECT COUNT(*) FROM WarehouseDBCopy.dbo.CustomerOrder);

/* Backup history kept by SQL Server (D = full, I = differential, L = log) */
SELECT TOP (3) type, backup_start_date, backup_finish_date,
       CAST(compressed_backup_size / 1048576.0 AS DECIMAL(9,1)) AS Size_MB
FROM msdb.dbo.backupset
WHERE database_name = N'WarehouseDB'
ORDER BY backup_finish_date DESC;
GO
