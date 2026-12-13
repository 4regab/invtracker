<#
.SYNOPSIS
  Sets up Inventory Tracker on a Windows PC and starts it.

.DESCRIPTION
  1. Checks .NET 10 SDK, sqlcmd and SQL Server.
  2. Rebuilds InventoryTrackerDb (database\InventoryTracker.sql) and runs the database checks (database\tests.sql).
  3. Creates the restricted login invtracker_app (database\security.sql) with a random password
     and saves the connection string in dotnet user-secrets (in your Windows profile, outside the repo). The password is never printed.
  4. Starts the app.

  WARNING: step 2 DROPS and recreates InventoryTrackerDb. Any data in it is lost.

.PARAMETER Server
  SQL Server name. Windows sign-in is used for setup. Default: localhost.

.PARAMETER Port
  Port for the web app. Default: 5190.

.PARAMETER SkipRun
  Set up the database and the secret, but do not start the app.

.PARAMETER NoTests
  Skip database\tests.sql.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 -Server ".\SQLEXPRESS" -Port 5200 -NoTests
#>
[CmdletBinding()]
param(
    [string]$Server = 'localhost',
    [int]$Port = 5190,
    [switch]$SkipRun,
    [switch]$NoTests
)

$ErrorActionPreference = 'Stop'

$Root    = $PSScriptRoot
$DbDir   = Join-Path $Root 'database'
$Project = Join-Path $Root 'src\InventoryTracker'
$DbName  = 'InventoryTrackerDb'

function Write-Step($text) { Write-Host ''; Write-Host "==> $text" -ForegroundColor Cyan }
function Write-Ok($text)   { Write-Host "    OK  $text" -ForegroundColor Green }

# Runs sqlcmd and returns the exit code and the output lines. Does not throw.
function Invoke-Sql([string[]]$SqlArgs) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try   { $out = & sqlcmd @SqlArgs 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    [pscustomobject]@{ Code = $LASTEXITCODE; Output = @($out) }
}

function New-RandomPassword {
    # Letters and digits only, so the password is safe in SQL, sqlcmd and a connection string.
    $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        do {
            $bytes = New-Object byte[] 32
            $rng.GetBytes($bytes)
            $pw = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
        } until ($pw -cmatch '[A-Z]' -and $pw -cmatch '[a-z]' -and $pw -match '[0-9]')
    }
    finally { $rng.Dispose() }
    $pw
}

$appPassword = $null
try {
    # ---- 1. Prerequisites ---------------------------------------------------
    Write-Step 'Checking prerequisites'

    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
        throw "The .NET SDK was not found. Install the .NET 10 SDK from https://dotnet.microsoft.com/download/dotnet/10.0 and open a new terminal."
    }
    $sdks = @(& dotnet --list-sdks 2>$null)
    if (-not ($sdks | Where-Object { $_ -match '^10\.' })) {
        throw "No .NET 10 SDK found (installed: $(($sdks | ForEach-Object { ($_ -split ' ')[0] }) -join ', ')). Install it from https://dotnet.microsoft.com/download/dotnet/10.0"
    }
    Write-Ok ".NET SDK $((& dotnet --version 2>$null))"

    if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
        throw "sqlcmd was not found. Install it from https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility and open a new terminal."
    }
    Write-Ok 'sqlcmd'

    foreach ($f in 'InventoryTracker.sql', 'tests.sql', 'security.sql') {
        if (-not (Test-Path -LiteralPath (Join-Path $DbDir $f))) { throw "Missing file: $(Join-Path $DbDir $f). Run this script from a full copy of the repository." }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Project 'InventoryTracker.csproj'))) { throw "Missing project: $Project" }

    $probe = Invoke-Sql @('-S', $Server, '-E', '-C', '-b', '-l', '10', '-h', '-1', '-W', '-Q', "SET NOCOUNT ON; SELECT CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int)")
    if ($probe.Code -ne 0) {
        throw "Cannot connect to SQL Server '$Server' with Windows sign-in. Make sure SQL Server is running and your Windows user can create databases. Use -Server to name another instance (for example -Server '.\SQLEXPRESS').`n$($probe.Output -join "`n")"
    }
    $windowsOnly = (($probe.Output | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1) -eq '1')
    Write-Ok "SQL Server '$Server' is reachable"

    if (-not $SkipRun) {
        $busy = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
        if ($busy) { throw "Port $Port is already in use. Pick another one with -Port, for example -Port 5191." }
    }

    # ---- 2. Database --------------------------------------------------------
    Write-Step "Building $DbName (this drops and recreates it)"
    $build = Invoke-Sql @('-S', $Server, '-E', '-C', '-b', '-i', (Join-Path $DbDir 'InventoryTracker.sql'))
    if ($build.Code -ne 0) { throw "database\InventoryTracker.sql failed.`n$($build.Output -join "`n")" }
    Write-Ok 'Tables, views, procedures, trigger and sample data created'

    # ---- 3. Database tests --------------------------------------------------
    if (-not $NoTests) {
        Write-Step 'Running database tests'
        $t = Invoke-Sql @('-S', $Server, '-E', '-C', '-b', '-d', $DbName, '-i', (Join-Path $DbDir 'tests.sql'))
        $summary = $t.Output | Where-Object { $_ -match '^SUMMARY:' } | Select-Object -Last 1
        $failed  = $t.Output | Where-Object { $_ -match 'FAIL' -and $_ -notmatch '^SUMMARY:' }
        if ($t.Code -ne 0 -or -not $summary -or $summary -notmatch ', 0 failed,') {
            if ($failed) { $failed | ForEach-Object { Write-Host "    $_" -ForegroundColor Red } }
            throw "Database tests failed. $summary`n$(if (-not $summary) { $t.Output -join "`n" })"
        }
        Write-Host "    $summary" -ForegroundColor Green
    }

    # ---- 4. Restricted app login and user-secret ----------------------------
    Write-Step 'Creating the restricted app login (invtracker_app)'
    if ($windowsOnly) {
        Write-Host "    SQL Server only allows Windows sign-in, so a SQL login cannot be used." -ForegroundColor Yellow
        Write-Host "    The app will connect with your Windows account instead." -ForegroundColor Yellow
        $connection = "Server=$Server;Database=$DbName;Trusted_Connection=True;TrustServerCertificate=True;Encrypt=True"
    }
    else {
        $appPassword = New-RandomPassword
        $sec = Invoke-Sql @('-S', $Server, '-E', '-C', '-b', '-v', "AppPassword=$appPassword", '-i', (Join-Path $DbDir 'security.sql'))
        if ($sec.Code -ne 0) { throw "database\security.sql failed.`n$(($sec.Output -join "`n").Replace($appPassword, '***'))" }

        # Prove the new login works and can run a stored procedure (it has EXECUTE on procedures only, no SELECT on views).
        # The password goes in an environment variable, not on the command line.
        $env:SQLCMDPASSWORD = $appPassword
        try   { $check = Invoke-Sql @('-S', $Server, '-U', 'invtracker_app', '-C', '-b', '-d', $DbName, '-h', '-1', '-W', '-s', ',', '-Q', 'EXEC dbo.sp_GetDashboardSummary') }
        finally { Remove-Item Env:\SQLCMDPASSWORD -ErrorAction SilentlyContinue }
        # sp_GetDashboardSummary returns one row of 6 numbers.
        if ($check.Code -ne 0 -or -not ($check.Output | Where-Object { $_ -match '^\d+(,[\d.]+){5}$' })) { throw "The new login invtracker_app could not run the stored procedures.`n$(($check.Output -join "`n").Replace($appPassword, '***'))" }
        Write-Ok 'Login invtracker_app can run the stored procedures'

        $connection = "Server=$Server;Database=$DbName;User ID=invtracker_app;Password=$appPassword;TrustServerCertificate=True;Encrypt=True"
    }

    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try   { $null = & dotnet user-secrets set 'ConnectionStrings:Default' $connection --project $Project 2>&1 }
    finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw 'Could not save the connection string with dotnet user-secrets.' }
    Write-Ok 'Connection string saved in dotnet user-secrets (not in any file in the repo)'
    $connection = $null
    $appPassword = $null

    # ---- 5. Run -------------------------------------------------------------
    $url = "http://localhost:$Port"
    Write-Host ''
    Write-Host 'Setup finished.' -ForegroundColor Green
    if ($SkipRun) {
        Write-Host "To start the app later:  dotnet run --project `"$Project`" --urls $url"
        exit 0
    }
    Write-Host "  URL:    $url"
    Write-Host '  Login:  admin@invtracker.local'
    Write-Host '  Password: Admin@123'
    Write-Host '  Press Ctrl+C to stop the app.'
    Write-Host ''

    $env:ASPNETCORE_ENVIRONMENT = 'Development'
    & dotnet run --project $Project --urls $url
    exit $LASTEXITCODE
}
catch {
    Write-Host ''
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
