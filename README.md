# Inventory Tracker

Stock tracking for a small hardware and home-supply store, built with Blazor (.NET 10) and Microsoft SQL Server. Admins sign in, see what is running low, and record every stock in, stock out and count correction.

## Features

- Admin sign-in with a password, and a list of admins you can add to.
- Products: add, edit, search and archive.
- Stock in, stock out and count adjustments. Microsoft SQL Server refuses any movement that would take stock below zero.
- Low-stock alerts.
- Categories, suppliers and locations.
- Dashboard with stock value by category.
- Movement history with filters and CSV export.
- Responsive layout for phone, tablet and desktop.

**Database (Microsoft SQL Server)**

- 6 tables with primary key, foreign key, UNIQUE, DEFAULT and CHECK constraints.
- 7 views. The app reads from these.
- 17 stored procedures. The app writes through these.
- 1 trigger that locks the stock history (no edits, no deletes).
- A restricted login (`invtracker_app`) that can use the views and procedures and cannot touch the tables.
- Full backup script with a restore check.

## Quick start

Open PowerShell and paste:

```powershell
git clone https://github.com/4regab/invtracker.git; cd invtracker; powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

Already cloned the repo? From the repo folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

The script checks your tools, rebuilds the database in Microsoft SQL Server, runs the database tests, creates the restricted login with a random password (kept in `dotnet user-secrets`, never in a file), then starts the app at <http://localhost:5190>.

**Warning:** the script drops and recreates `InventoryTrackerDb`. Do not run it on a database you want to keep.

Options: `-Server localhost` (name of the Microsoft SQL Server instance), `-Port 5190`, `-SkipRun` (set up only), `-NoTests`.

## What you need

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
| `database/InventoryTracker.sql` | Builds the database: tables, indexes, views, stored procedures, trigger, sample data |
| `database/tests.sql` | Database tests (PASS / FAIL lines and a summary) |
| `database/security.sql` | Restricted login `invtracker_app` and role `app_executor` |
| `database/backup.sql` | Full backup of the Microsoft SQL Server database, then a check that it can be restored |
| `src/InventoryTracker/` | The Blazor app. All SQL is in `Data/` |
| `docs/ERD.drawio`, `docs/ERD.png` | Entity-relationship diagram |
| [`docs/LMR.md`](docs/LMR.md) | Logical model: tables and how they relate |
| [`docs/DDR.md`](docs/DDR.md) | Data dictionary: every column, constraint, view and procedure |
| [`docs/CONTRACT.md`](docs/CONTRACT.md) | Names, parameters and columns agreed for the build |
| [`docs/Architecture.png`](docs/Architecture.png) | One-page picture of how the pieces fit (editable: `docs/Architecture.drawio`) |

![Architecture](docs/Architecture.png)

<details>
<summary>Manual setup (the same steps, one at a time)</summary>

Run these from the repo folder.

1. Build the database. This drops and recreates `InventoryTrackerDb`:

   ```powershell
   sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql
   ```

2. Run the database tests. The last line should say `0 failed`:

   ```powershell
   sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\tests.sql
   ```

3. Optional: create the restricted login and point the app at it. Run this again after every rebuild of the database:

   ```powershell
   sqlcmd -S localhost -E -C -b -v AppPassword="<strong password>" -i database\security.sql
   dotnet user-secrets set ConnectionStrings:Default "Server=localhost;Database=InventoryTrackerDb;User ID=invtracker_app;Password=<strong password>;TrustServerCertificate=True;Encrypt=True" --project src\InventoryTracker
   ```

   Without this step the app uses Windows sign-in from `appsettings.json`.

4. Optional: full backup (add `-v BackupDir="D:\Backups"` to choose the folder):

   ```powershell
   sqlcmd -S localhost -E -C -b -i database\backup.sql
   ```

5. Optional: rebuild the CSS. `wwwroot/app.css` is already committed.

   ```powershell
   cd src\InventoryTracker
   npm install
   npm run css
   cd ..\..
   ```

6. Start the app, then open <http://localhost:5190>:

   ```powershell
   dotnet run --project src\InventoryTracker
   ```

</details>

## Troubleshooting

- **"Cannot connect to SQL Server"**: start the Microsoft SQL Server service. For a named instance, run `setup.ps1 -Server ".\SQLEXPRESS"`.
- **"Port 5190 is already in use"**: run `setup.ps1 -Port 5191`.
- **Login fails after you rebuild the database by hand**: the rebuild removes the restricted login. Run `database\security.sql` again (step 3), or run `setup.ps1`.
