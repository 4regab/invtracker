# Inventory Tracker

Stock tracking for a small hardware and home-supply store. Admins sign in, see what is low, and record every stock in, stock out and count correction.

Blazor Web App (.NET 10, Interactive Server) on SQL Server. The app only reads from database views and only writes through stored procedures.

## What you need

- .NET 10 SDK
- SQL Server on `localhost` with Windows sign-in (SQL Server Express or Developer is fine)
- `sqlcmd`
- Node.js 20 or newer (only to rebuild the CSS)

## Run it

1. Create the database, tables, views, procedures and sample data. This drops and recreates `InventoryTrackerDb`:

   ```powershell
   sqlcmd -S localhost -E -C -b -i database\InventoryTracker.sql
   ```

2. Run the database checks. Every line should say PASS:

   ```powershell
   sqlcmd -S localhost -E -C -b -d InventoryTrackerDb -i database\tests.sql
   ```

3. Optional: create a restricted SQL login for the app. It can read the views and run the stored procedures, and nothing else. Run it again after every rebuild of the database in step 1:

   ```powershell
   sqlcmd -S localhost -E -C -b -v AppPassword="<strong password>" -i database\security.sql
   cd src\InventoryTracker
   dotnet user-secrets set ConnectionStrings:Default "Server=localhost;Database=InventoryTrackerDb;User ID=invtracker_app;Password=<strong password>;TrustServerCertificate=True;Encrypt=True"
   cd ..\..
   ```

   User-secrets are used only when the app runs in Development (the default for `dotnet run`).

4. Optional: take a full backup (default folder is the SQL Server backup folder; add `-v BackupDir="D:\Backups"` to change it):

   ```powershell
   sqlcmd -S localhost -E -C -b -i database\backup.sql
   ```

5. Build the styles. `wwwroot/app.css` is committed, so you can skip this unless you change styles:

   ```powershell
   cd src\InventoryTracker
   npm install
   npm run css
   ```

6. Start the app:

   ```powershell
   dotnet run --project src\InventoryTracker
   ```

   Open <http://localhost:5190>.
## Demo login

| Email | Password |
|---|---|
| `admin@invtracker.local` | `Admin@123` |
| `maria.santos@invtracker.local` | `Admin@123` |

## Settings

The connection string is `ConnectionStrings:Default` in `src/InventoryTracker/appsettings.json`:

```
Server=localhost;Database=InventoryTrackerDb;Trusted_Connection=True;TrustServerCertificate=True;Encrypt=True
```

## Project layout

```
database/    SQL build script, tests, security (login and role) and backup
docs/        data model and data dictionary
src/InventoryTracker/
  Data/          Db, models, repositories (all SQL lives here)
  Services/      ToastService, StockMovementLauncher
  Components/
    UI/          shared pieces: Icon, Sheet, ConfirmDialog, badges, Pager...
    Layout/      sidebar, top bar, mobile menu
    Pages/       one file per screen
  Styles/app.css Tailwind v4 source (theme tokens and component classes)
```

## Styling

Tailwind CSS v4 with the default breakpoints (`sm`, `md`, `lg`, `xl`), mobile first. Run `npm run css:watch` in `src/InventoryTracker` while editing. Colours, fonts and radii are tokens in the `@theme` block of `Styles/app.css`.
