# Warehouse Inventory & Order Fulfillment

A three-tier inventory management system built on SQL Server, an ASP.NET Core Web API (ADO.NET) and a React front-end. It tracks products, storage locations, stock levels and the full history of stock movements, and supports customer orders with safe, concurrent stock reservation.

GIN401 Advanced Databases, lab project.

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
```

| Script             | Purpose                                                    |
|--------------------|------------------------------------------------------------|
| `01_schema.sql`    | Database, tables, keys and constraints                     |
| `02_logic.sql`     | Function, trigger and stored procedures                    |
| `03_seed.sql`      | Sample data, including 300,000+ stock movements            |
| `04_indexes.sql`   | Indexes and the key queries used to measure them           |
| `05_security.sql`  | Application login, role, permissions and staff passwords   |
| `06_tests.sql`     | Automated checks (prints PASS / FAIL)                      |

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

### Transactions and concurrency

Every procedure runs in an explicit transaction with `SET XACT_ABORT ON` and `TRY...CATCH`; any failure rolls back the whole operation and re-throws the error. Availability checks and quantity changes are performed in a single `UPDATE` statement, so concurrent requests cannot reserve or move the same units. Row creation is protected with `UPDLOCK, HOLDLOCK`, and order status transitions are conditional updates.

### Performance

Two queries run against `StockMovement`. Both are served by covering indexes.

| Query                                    | Index                                                         | Logical reads |
|------------------------------------------|---------------------------------------------------------------|---------------|
| Latest movements of a product            | `IX_StockMovement_Product_Date (ProductID, MovementDate DESC)` | 4            |
| Totals per movement type, last 30 days   | `IX_StockMovement_Date (MovementDate)`                         | 56           |

`04_indexes.sql` contains both queries with `SET STATISTICS IO` for before/after comparison.

### Security

- The API connects as `warehouse_app`, which holds `SELECT` on the application tables and `EXECUTE` on the procedures and function. It has no direct `INSERT`, `UPDATE`, `DELETE` or DDL rights.
- All user input is passed as `SqlParameter` values.
- Staff passwords are stored only as a SHA2-256 hash with a per-user random salt. The application role has column-level `SELECT` on `Staff (StaffID, FullName)` and cannot read the salt or hash; verification is done by `usp_Login`.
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

The script verifies ledger consistency, the read-only trigger, all-or-nothing reservation, single shipment, protection of reserved stock, the non-negative stock constraint, sign-in (correct, wrong and injected credentials, inactive account) and the application role's lack of access to password hashes. It also documents a two-session concurrency test.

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
