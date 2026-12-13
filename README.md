# Inventory Tracker

Stock tracking for a small hardware and home-supply store, built with Blazor (.NET 10) and Microsoft SQL Server. Admins sign in, see what needs reordering, and record every stock in, stock out and count correction. Each movement gets a printed slip number (for example `TX-001152`).

## Features

- Admin sign-in with a password. Admins can be added, deactivated and reactivated, and their password can be changed. A deactivated admin cannot sign in or record stock, and an open session is signed out within about a minute.
- Products: add, edit, search, filter, archive and restore.
- Stock in, stock out and count adjustments. Microsoft SQL Server refuses any movement that would take stock below zero.
- Low-stock alerts ("Needs reorder": products that are LOW or OUT).
- Categories, suppliers and locations. A location is where a movement happened (receiving bay, front store, shelf). Stock is one figure per product for the whole shop, by design for a single-site store.
- Dashboard with stock value by category.
- Movement history with filters, slip numbers and CSV export.
- Responsive layout for phone, tablet and desktop.

**Database (Microsoft SQL Server)**

- 6 tables with primary key, foreign key, UNIQUE, DEFAULT and CHECK constraints, and 1 sequence for the slip numbers.
- 9 views.
- 33 stored procedures (17 write, 16 read). The app calls only these. 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly because no view may expose the password hash.
- 1 trigger that locks the stock history (no edits, no deletes).
- A restricted login (`invtracker_app`) that can only EXECUTE procedures. It has no access to any table or view.
- Full backup script: database check, full backup, log backup, then `RESTORE VERIFYONLY` to check the backup files are complete and readable.
- 368 database tests.

## Screenshots

| | |
|---|---|
| ![Dashboard](docs/screenshots/02-dashboard.png)<br>**Dashboard.** Stock value, items to reorder, 14-day stock flow and recent movements. | ![Products](docs/screenshots/03-products.png)<br>**Products.** Search, filter by status, and see each stock level against its reorder level. |
| ![Stock movements](docs/screenshots/04-transactions.png)<br>**Stock movements.** The full history with filters, slip numbers and CSV export. | ![Record movement](docs/screenshots/06-record-movement.png)<br>**Record movement.** Stock out of 3 units, with a before and after preview (not submitted). |
| ![Low stock](docs/screenshots/05-alerts.png)<br>**Low stock.** Items to reorder, grouped by supplier with contact details. | ![Login](docs/screenshots/01-login.png)<br>**Sign in.** Admin login with a demo account. |

Phone view (390 px wide): [dashboard](docs/screenshots/m-01-dashboard.png), [stock movements](docs/screenshots/m-02-transactions.png), [record movement](docs/screenshots/m-03-record-movement.png).
## How the app talks to the database

There is no SQL text in the C# code. Every screen calls a stored procedure by name (`CommandType.StoredProcedure`). 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly because no view may expose the password hash. When the app uses the restricted login `invtracker_app` (`setup.ps1` sets it up), that login can only EXECUTE procedures: it cannot read or change any table or view. Every procedure is explained, with real output, in [docs/SP_EXPLANATION.md](docs/SP_EXPLANATION.md). Each user story is traced from screen to stored procedure to test in [docs/USER_STORIES.md](docs/USER_STORIES.md).

## Quick start

Open PowerShell and paste:

```powershell
git clone https://github.com/4regab/invtracker.git; cd invtracker; powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

Already cloned the repo? From the repo folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

The script checks your tools, rebuilds the database in Microsoft SQL Server, runs the database tests, creates the restricted login with a random password (saved with `dotnet user-secrets` in your Windows profile, never in a file inside the repo), then starts the app at <http://localhost:5190>. If the server allows only Windows sign-in, the script skips the restricted login and the app uses your Windows account.

**Warning:** the script drops and recreates `InventoryTrackerDb`. Do not run it on a database you want to keep.

Options: `-Server localhost` (name of the Microsoft SQL Server instance), `-Port 5190`, `-SkipRun` (set up only), `-NoTests`.

## What you need

- [Git](https://git-scm.com/downloads) (for the clone command)
- [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)
- [Microsoft SQL Server](https://www.microsoft.com/sql-server/sql-server-downloads) on `localhost` (Express or Developer is fine) with Windows sign-in
- [sqlcmd](https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility)
- [Node.js 20+](https://nodejs.org/) is optional. It is only needed to rebuild the CSS.

## Demo login

| Email | Password |
|---|---|
| `admin@invtracker.local` | `Admin@123` |
| `maria.santos@invtracker.local` | `Admin@123` |

## What's inside

| Path | What it is |
|---|---|
| `setup.ps1` | One-command setup and run |
| `database/InventoryTracker.sql` | Builds the database: tables, sequence, indexes, views, stored procedures, trigger, sample data |
| `database/tests.sql` | 368 database tests (PASS / FAIL lines and a summary) |
| `database/sp_demo.sql` | Runs one `EXEC` for every stored procedure and rolls back every change |
| `database/security.sql` | Restricted login `invtracker_app` and role `app_executor` |
| `database/backup.sql` | Database check, full backup, log backup, then `RESTORE VERIFYONLY` |
| `src/InventoryTracker/` | The Blazor app. `Data/` holds the repositories that call the stored procedures |
| [`docs/SP_EXPLANATION.md`](docs/SP_EXPLANATION.md) | Every stored procedure explained: parameters, steps, errors, real output |
| [`docs/USER_STORIES.md`](docs/USER_STORIES.md) | Each user story traced to its screen, C# method, stored procedures, constraints and tests |
| [`docs/LMR.md`](docs/LMR.md) | Logical model: relational schema, ERD, normalisation, relationships |
| [`docs/DDR.md`](docs/DDR.md) | Data dictionary: every column, constraint, index, view and procedure |
| [`docs/ERD.png`](docs/ERD.png) | Entity-relationship diagram (editable: `docs/ERD.drawio`) |
| [`docs/Architecture.png`](docs/Architecture.png) | One-page picture of how the pieces fit (editable: `docs/Architecture.drawio`) |

![Architecture](docs/Architecture.png)

<details>
<summary>Manual setup (the same steps, one at a time)</summary>

Run these from the repo folder.

1. Build the database. This drops and recreates `InventoryTrackerDb`:

   ```powershell
   sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql
   ```

2. Run the database tests. The last line should say `SUMMARY: 368 passed, 0 failed, 368 total`:

   ```powershell
   sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\tests.sql
   ```

3. Optional: create the restricted login and point the app at it. Run this again after every rebuild of the database:

   ```powershell
   sqlcmd -S localhost -E -C -b -v AppPassword="<strong password>" -i database\security.sql
   dotnet user-secrets set ConnectionStrings:Default "Server=localhost;Database=InventoryTrackerDb;User ID=invtracker_app;Password=<strong password>;TrustServerCertificate=True;Encrypt=True" --project src\InventoryTracker
   ```

   Without this step the app uses Windows sign-in from `appsettings.json`.

4. Optional: backup. `BackupDir` must always be given. An empty value means the SQL Server default backup folder:

   ```powershell
   sqlcmd -S localhost -E -C -b -v BackupDir="" -i database\backup.sql
   sqlcmd -S localhost -E -C -b -v BackupDir="D:\Backups" -i database\backup.sql
   ```

5. Optional: try every stored procedure. Nothing is changed:

   ```powershell
   sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\sp_demo.sql
   ```

6. Optional: rebuild the CSS. `wwwroot/app.css` is already committed.

   ```powershell
   cd src\InventoryTracker
   npm install
   npm run css
   cd ..\..
   ```

7. Start the app, then open <http://localhost:5190>:

   ```powershell
   dotnet run --project src\InventoryTracker
   ```

</details>

## Troubleshooting

- **"Cannot connect to SQL Server"**: start the Microsoft SQL Server service. For a named instance, run `setup.ps1 -Server ".\SQLEXPRESS"`.
- **"Port 5190 is already in use"**: run `setup.ps1 -Port 5191`.
- **Login fails after you rebuild the database by hand**: the rebuild removes the app's database user and role (the server login stays). Run `database\security.sql` again (step 3), or run `setup.ps1`.
