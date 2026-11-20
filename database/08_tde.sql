/* =====================================================================
   08_tde.sql  -  Transparent Data Encryption (OPTIONAL, Session 10)
   Encrypts the database files (.mdf, .ldf) and every backup taken
   afterwards. Queries and the application do not change: logged-in
   users see normal data; stolen files or backups are unreadable.

   The certificate is the only way to open the encrypted files and
   backups. LOSE THE CERTIFICATE = LOSE EVERY BACKUP. That is why this
   script backs it up first, protected by a password you choose:

     sqlcmd -S localhost -E -C -i database\08_tde.sql -v CertPassword="..."

   Keep the password and the two files it creates (.cer and .pvk in the
   instance's backup folder) somewhere safe, outside this computer.
   No password is written in this file.

   Chain of keys:
     service master key -> database master key (master)
       -> certificate WarehouseTDECert (master)
         -> database encryption key (WarehouseDB, AES_256)
           -> data and log files, backups
   ===================================================================== */
USE master;
GO
SET NOCOUNT ON;

-- 1. A database master key in master protects the certificate.
IF NOT EXISTS (SELECT 1 FROM sys.symmetric_keys WHERE name = N'##MS_DatabaseMasterKey##')
    CREATE MASTER KEY ENCRYPTION BY PASSWORD = N'$(CertPassword)';
GO

-- 2. The certificate that will protect the database encryption key.
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = N'WarehouseTDECert')
    CREATE CERTIFICATE WarehouseTDECert WITH SUBJECT = N'WarehouseDB TDE certificate';
GO

-- 3. Back the certificate up BEFORE using it.
DECLARE @dir NVARCHAR(400) = CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS NVARCHAR(400)) + N'\';
DECLARE @sql NVARCHAR(MAX) =
    N'BACKUP CERTIFICATE WarehouseTDECert TO FILE = N''' + @dir + N'WarehouseTDECert.cer''
      WITH PRIVATE KEY (FILE = N''' + @dir + N'WarehouseTDECert.pvk'',
                        ENCRYPTION BY PASSWORD = N''$(CertPassword)'');';
BEGIN TRY
    EXEC sys.sp_executesql @sql;
    PRINT 'Certificate backed up to ' + @dir;
END TRY
BEGIN CATCH
    -- 15240: the files already exist from an earlier run; keep them.
    IF ERROR_NUMBER() <> 15240 THROW;
    PRINT 'Certificate backup files already exist in ' + @dir;
END CATCH;
GO

-- 4. The database encryption key, then switch encryption on.
USE WarehouseDB;
GO
IF NOT EXISTS (SELECT 1 FROM sys.dm_database_encryption_keys WHERE database_id = DB_ID())
    CREATE DATABASE ENCRYPTION KEY WITH ALGORITHM = AES_256
        ENCRYPTION BY SERVER CERTIFICATE WarehouseTDECert;
GO
ALTER DATABASE WarehouseDB SET ENCRYPTION ON;
GO

-- 5. Progress: encryption_state 2 = encrypting, 3 = encrypted.
SELECT DB_NAME(database_id) AS DatabaseName, encryption_state, percent_complete,
       key_algorithm, key_length
FROM sys.dm_database_encryption_keys;
GO

/* To switch it off later:
     ALTER DATABASE WarehouseDB SET ENCRYPTION OFF;
     -- wait until encryption_state = 1, then:
     USE WarehouseDB; DROP DATABASE ENCRYPTION KEY;                       */
