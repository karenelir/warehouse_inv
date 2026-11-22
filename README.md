# Warehouse Inventory & Order Fulfillment

A three-tier inventory management system built on SQL Server, an ASP.NET Core Web API (ADO.NET) and a React front-end. It tracks products, storage locations, stock levels and the full history of stock movements, and supports customer orders with safe, concurrent stock reservation.

GIN401 Advanced Databases, lab project.

## Presentation

**[Open the presentation](https://claude.ai/artifact/6XtYskDr3qAMRJQ6SUJghS)**: an interactive slide deck with a recorded, step-by-step [demo of the app](https://claude.ai/artifact/6XtYskDr3qAMRJQ6SUJghS#demo).

## Architecture

```
React (Vite, :5173)  ──HTTP/JSON──▶  ASP.NET Core Web API (:5000)  ──ADO.NET──▶  SQL Server (WarehouseDB)
```

| Layer     | Technology                                   | Location    |
|-----------|----------------------------------------------|-------------|
| Database  | SQL Server 2022, T-SQL                       | `database/` |
| API       | .NET 10, ASP.NET Core, Microsoft.Data.SqlClient | `api/`   |
| Front-end | React 18, Vite                               | `web/`      |

Business rules and transactions are implemented in the database. The API is a thin layer that executes parameterized queries and stored procedures; the front-end consumes its JSON endpoints.

## Features

- Staff sign-in with username and password; every movement and order is attributed to the signed-in user
- Product catalogue with on-hand, reserved and available quantities, search and low-stock filter
- Stock levels per storage location
- Stock operations: receive, transfer between locations, adjust after a count
- Customer orders: all-or-nothing reservation, shipment, cancellation
- Append-only movement ledger (300,000+ rows) with filtering and 30-day totals

## Prerequisites

- SQL Server 2019 or later, with mixed-mode authentication enabled
- `sqlcmd` or SQL Server Management Studio
- .NET SDK 10
- Node.js 18 or later

## Setup

### 1. Database

Run the scripts in order from the repository root, using an account with `sysadmin` rights:

```bash
sqlcmd -S localhost -E -C -i database\01_schema.sql
sqlcmd -S localhost -E -C -i database\02_logic.sql
sqlcmd -S localhost -E -C -i database\03_seed.sql
sqlcmd -S localhost -E -C -i database\04_indexes.sql
sqlcmd -S localhost -E -C -i database\05_security.sql -v AppPassword="<app password>" StaffPassword="<staff password>"
sqlcmd -S localhost -E -C -i database\07_backup_restore.sql
```

Optional, encrypts the database files and backups (keep the password and the certificate files safe):

```bash
sqlcmd -S localhost -E -C -i database\08_tde.sql -v CertPassword="<certificate password>"
```

| Script             | Purpose                                                    |
|--------------------|------------------------------------------------------------|
| `01_schema.sql`    | Database (FULL recovery), tables, keys, constraints, masking, full-text index |
| `02_logic.sql`     | Functions, trigger, write and read stored procedures       |
| `03_seed.sql`      | Sample data, including 300,000+ stock movements            |
| `04_indexes.sql`   | Indexes and the key queries used to measure them           |
| `05_security.sql`  | Application login, roles, permissions and staff passwords  |
| `06_tests.sql`     | Automated checks (prints PASS / FAIL)                      |
| `07_backup_restore.sql` | Full, differential and log backups; restore chain into `WarehouseDBCopy` |
| `08_tde.sql`       | Optional: Transparent Data Encryption with certificate backup |

`AppPassword` is the password of the SQL Server login used by the API. `StaffPassword` is the sign-in password assigned to the sample staff accounts: `maya`, `karim`, `lea`, `omar`, `nour` and `sami`.

### 2. API

The database password is read from the .NET secret store and is not part of the repository.

```bash
cd api
dotnet user-secrets set "DbPassword" "<app password>"
dotnet run
```

The API listens on `http://localhost:5000`.

### 3. Front-end

```bash
cd web
npm install
npm run dev
```

The application is served at `http://localhost:5173`. Sign in with one of the staff usernames and the staff password set in step 1.

## Database design

### Tables

| Table           | Description                                                        |
|-----------------|--------------------------------------------------------------------|
| `Staff`         | Application users: username, salted password hash, active flag     |
| `Category`      | Product categories                                                 |
| `Product`       | Catalogue: SKU, price, reorder level                               |
| `Location`      | Storage locations (zone-aisle-shelf)                               |
| `Stock`         | Quantity on hand and reserved, per product and location            |
| `StockMovement` | Ledger of every stock change (300,000+ rows), with the staff member responsible |
| `Customer`      | Customers                                                          |
| `CustomerOrder` | Order header with status `RESERVED`, `SHIPPED` or `CANCELLED`      |
| `OrderLine`     | Product, location, quantity and price for each order line          |

### Business rules

1. Stock on hand cannot be negative; reserved quantity cannot exceed stock on hand.
2. Available quantity is on hand minus reserved. Only available units can be ordered or transferred.
3. An order reserves all of its lines or none.
4. Shipping converts the reservation into `PICK` movements; cancelling releases it. Either can happen only once per order.
5. Stock movements cannot be updated or deleted.
6. Current stock always equals the sum of the movement ledger.
7. Every movement and order references the staff member who performed it. Inactive accounts cannot sign in.

### Programmable objects

| Object                        | Type      | Purpose                                              |
|-------------------------------|-----------|------------------------------------------------------|
| `fn_AvailableQty`             | Function  | Available quantity of a product across all locations |
| `trg_StockMovement_ReadOnly`  | Trigger   | Rejects `UPDATE` and `DELETE` on the ledger          |
| `usp_ReceiveStock`            | Procedure | Adds stock to a location                             |
| `usp_TransferStock`           | Procedure | Moves stock between two locations                    |
| `usp_AdjustStock`             | Procedure | Sets the counted quantity and records the difference |
| `usp_CreateOrder`             | Procedure | Creates an order and reserves stock for every line   |
| `usp_ShipOrder`               | Procedure | Ships an order and records the picks                 |
| `usp_CancelOrder`             | Procedure | Cancels an order and releases its reservation        |
| `fn_HashPassword`             | Function  | SHA2-256 hash of salt and password                   |
| `usp_SetStaffPassword`        | Procedure | Generates a new salt and stores the password hash    |
| `usp_Login`                   | Procedure | Verifies a username and password                     |
| `usp_GetProducts`, `usp_GetStockOfProduct`, `usp_GetLocations`, `usp_GetMovements`, `usp_GetMovementSummary`, `usp_GetCustomers`, `usp_GetOrders`, `usp_GetOrderLines` | Procedures | Every read the application makes |

### Transactions and concurrency

Every procedure runs in an explicit transaction with `SET XACT_ABORT ON` and `TRY...CATCH`; any failure rolls back the whole operation and re-throws the error. Availability checks and quantity changes are performed in a single `UPDATE` statement, so concurrent requests cannot reserve or move the same units. Row creation is protected with `UPDLOCK, HOLDLOCK`, and order status transitions are conditional updates.

- **Isolation level:** READ COMMITTED, stated explicitly in each modifying procedure; hot rows are protected by the techniques above.
- **Deadlock prevention:** `usp_TransferStock` locks both stock rows in `LocationID` order before changing them. Two sessions transferring in opposite directions produced 531 deadlocks in 1,500 rounds before the fix and 0 in 3,000 after. The API also retries a write once or twice on error 1205.
- **Optimistic concurrency:** `Stock.RowVer` is a `ROWVERSION`. The page sends back the value it displayed; `usp_AdjustStock` refuses a count (error 50017) if the row changed meanwhile.

### Recovery and backups

The database uses the FULL recovery model. `07_backup_restore.sql` takes a full, a differential and a log backup, restores the chain into `WarehouseDBCopy` (`NORECOVERY`, `NORECOVERY`, `RECOVERY`) and checks that the copy equals the original. Suggested plan: nightly full, 6-hourly differential, 15-minute log backups (RPO 15 minutes).

### Performance

Two queries run against `StockMovement`. Both are served by covering indexes.

| Query                                    | Index                                                         | Logical reads |
|------------------------------------------|---------------------------------------------------------------|---------------|
| Latest movements of a product            | `IX_StockMovement_Product_Date (ProductID, MovementDate DESC)` | 4            |
| Totals per movement type, last 30 days   | `IX_StockMovement_Date (MovementDate)`                         | 46–56        |

`04_indexes.sql` contains both queries with `SET STATISTICS IO` for before/after comparison. In `usp_GetMovements` the optional filters use `OPTION (RECOMPILE)`, so the product case still seeks the index (4 reads). Product names are searched with a full-text index (`CONTAINS`) instead of a non-sargable `LIKE '%...%'`.

### Security

- The API connects as `warehouse_app`, which holds only `EXECUTE` on the read and write procedures. It has no `SELECT`, `INSERT`, `UPDATE`, `DELETE` or DDL rights on any table; the procedures reach the tables through ownership chaining.
- All user input is passed as `SqlParameter` values.
- Staff passwords are stored only as a SHA2-256 hash with a per-user random salt; `DENY SELECT` on the salt and hash columns keeps them closed even if a grant is added later. Verification is done by `usp_Login`.
- `Customer.Email` is masked with `email()`. The reporting role `warehouse_report_role` (demo user `report_viewer`) reads the tables but sees `cXXX@XXXX.com`.
- Optional TDE (`08_tde.sql`) encrypts the data, log and backup files.
- The API issues an HttpOnly authentication cookie on sign-in. All data endpoints require it, and the staff identity recorded on writes is taken from the cookie, not from the request body.
- No credentials are stored in source code or configuration files.

## API reference

| Method | Endpoint                              | Description                         |
|--------|---------------------------------------|-------------------------------------|
| POST   | `/api/auth/login`                     | Sign in                             |
| POST   | `/api/auth/logout`                    | Sign out                            |
| GET    | `/api/auth/me`                        | Current user                        |
| GET    | `/api/products?search=&lowStockOnly=` | Products with stock totals          |
| GET    | `/api/products/{id}/stock`            | Stock of a product per location     |
| GET    | `/api/locations`                      | Storage locations                   |
| GET    | `/api/movements?productId=&type=`     | Latest 50 movements                 |
| GET    | `/api/movements/summary?days=30`      | Totals per movement type            |
| POST   | `/api/stock/receive`                  | Receive stock                       |
| POST   | `/api/stock/transfer`                 | Transfer stock                      |
| POST   | `/api/stock/adjust`                   | Adjust stock                        |
| GET    | `/api/customers`                      | Customers                           |
| GET    | `/api/orders?status=`                 | Latest 100 orders                   |
| GET    | `/api/orders/{id}/lines`              | Lines of an order                   |
| POST   | `/api/orders`                         | Create an order and reserve stock   |
| POST   | `/api/orders/{id}/ship`               | Ship an order                       |
| POST   | `/api/orders/{id}/cancel`             | Cancel an order                     |

All endpoints except `/api/auth/login` and `/api/auth/logout` require authentication and return HTTP 401 otherwise. Business-rule violations return HTTP 400 with a JSON body of the form `{ "message": "..." }`.

## Testing

```bash
sqlcmd -S localhost -E -C -i database\06_tests.sql
```

The script verifies ledger consistency, the read-only trigger, all-or-nothing reservation, single shipment, protection of reserved stock, the non-negative stock constraint, sign-in (correct, wrong and injected credentials, inactive account) the application role's lack of access to password hashes, optimistic concurrency (stale `RowVer`), procedures-only access, data masking, full-text search and the backup chain. Two concurrency tests (opposite transfers, last units) are documented as manual tests.

## Project structure

```
database/     SQL scripts (schema, logic, seed, indexes, security, tests)
api/
  Controllers/  HTTP endpoints
  Data/         ADO.NET data access
  Models/       Request and response classes
web/
  src/          React components and API client
```
