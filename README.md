# Warehouse Inventory & Order Fulfillment

GIN401 lab project. Tracks products, storage locations, stock levels and every
stock movement (receive, pick, transfer, adjust), and lets staff create customer
orders that reserve stock safely.

```
React page (port 5173)  --fetch/JSON-->  C# Web API (port 5000)  --ADO.NET-->  SQL Server (WarehouseDB)
```

| Folder      | Content                                                        |
|-------------|----------------------------------------------------------------|
| `database/` | SQL scripts: schema, logic, data, indexes, security, tests     |
| `api/`      | ASP.NET Core Web API, ADO.NET (`Microsoft.Data.SqlClient`)     |
| `web/`      | React front-end (Vite)                                         |

## Requirements

- SQL Server (with SQL Server authentication enabled, i.e. "mixed mode") and `sqlcmd` or SSMS
- .NET SDK 10
- Node.js 18+

## How to run

### 1. Create the database (once)

From the project folder, with a Windows account that is admin on the SQL Server:

```bash
sqlcmd -S localhost -E -C -i database\01_schema.sql
sqlcmd -S localhost -E -C -i database\02_logic.sql
sqlcmd -S localhost -E -C -i database\03_seed.sql
sqlcmd -S localhost -E -C -i database\04_indexes.sql
sqlcmd -S localhost -E -C -i database\05_security.sql -v AppPassword="ChooseAStrongPassword1!"
```

`03_seed.sql` loads 300,000+ stock movements (10-20 seconds).
`05_security.sql` creates the login `warehouse_app` with the password you pass
on the command line. The password is not stored in any file.

### 2. Give the password to the API (once)

```bash
cd api
dotnet user-secrets set "DbPassword" "ChooseAStrongPassword1!"
```

The password is saved in your Windows user profile, outside the project, so it
never reaches git. (An environment variable named `DbPassword` works too.)

### 3. Start the API

```bash
cd api
dotnet run
```

Check: open http://localhost:5000/api/products in a browser, you should see JSON.

### 4. Start the front-end

```bash
cd web
npm install
npm run dev
```

Open http://localhost:5173

## What to try

- **Products & Stock**: search, tick "Low stock only", click a product to see its
  locations, then Receive / Transfer / Adjust.
- **Movements**: totals of the last 30 days and the 50 newest movements, filtered
  by type and by the selected product (queries on the 300,000-row table).
- **Orders**: on the Products page press "Add" next to a location, then open the
  Orders tab, pick a customer and press "Create order & reserve stock". Then Ship or Cancel.
- Open SQL Server Profiler (or an Extended Events session), refresh the page and
  watch the queries and `EXEC dbo.usp_...` calls arrive with their parameters.

## Database summary

| Requirement  | Where                                                                                   |
|--------------|-----------------------------------------------------------------------------------------|
| Design       | 8 tables, PK / FK / UNIQUE / CHECK in `01_schema.sql`. `StockMovement` has 300,000+ rows |
| T-SQL logic  | 1 function, 1 trigger, 6 stored procedures in `02_logic.sql`                             |
| Transactions | Every procedure: `BEGIN TRY / BEGIN TRAN / COMMIT`, `CATCH -> ROLLBACK -> THROW`         |
| Two users    | "Check and change in one UPDATE" + `UPDLOCK`; manual test 7 in `06_tests.sql`            |
| Performance  | Covering indexes for the two key queries, before/after demo in `04_indexes.sql`          |
| Security     | Login `warehouse_app`: SELECT + EXECUTE only; all values sent as `SqlParameter`; password in user-secrets |
| Tests        | `sqlcmd -S localhost -E -C -i database\06_tests.sql` prints PASS / FAIL                  |

### Business rules

1. Stock can never be negative, and reserved can never exceed on hand (CHECK constraints).
2. Available = on hand - reserved. Only available units can be ordered or transferred.
3. An order reserves all its lines or none.
4. Shipping turns the reservation into PICK movements; cancelling releases it.
   An order can be shipped or cancelled only once.
5. The movement history can never be updated or deleted (trigger).
6. Current stock always equals the sum of the movement history (test 1).

## API endpoints

| Method | URL                               | Database object               |
|--------|-----------------------------------|-------------------------------|
| GET    | `/api/products?search=&lowStockOnly=` | query + `fn_AvailableQty` |
| GET    | `/api/products/{id}/stock`        | query                         |
| GET    | `/api/locations`                  | query                         |
| GET    | `/api/movements?productId=&type=` | key query Q1                  |
| GET    | `/api/movements/summary?days=30`  | key query Q2                  |
| POST   | `/api/stock/receive`              | `usp_ReceiveStock`            |
| POST   | `/api/stock/transfer`             | `usp_TransferStock`           |
| POST   | `/api/stock/adjust`               | `usp_AdjustStock`             |
| GET    | `/api/customers`                  | query                         |
| GET    | `/api/orders?status=`             | query                         |
| GET    | `/api/orders/{id}/lines`          | query                         |
| POST   | `/api/orders`                     | `usp_CreateOrder`             |
| POST   | `/api/orders/{id}/ship`           | `usp_ShipOrder`               |
| POST   | `/api/orders/{id}/cancel`         | `usp_CancelOrder`             |
