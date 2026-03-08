<#
.SYNOPSIS
    Resolves the latest version and download URI for apps listed in apps.json.
    Uses Evergreen (API-first) with NeverGreen as fallback.

.DESCRIPTION
    Reads the master app catalog (apps.json), queries Evergreen for each app's latest
    version and download URI. Falls back to NeverGreen if Evergreen doesn't support
    the app. Applies optional property filters defined in evergreenFilter.

.PARAMETER AppsJsonPath
    Path to apps.json. Defaults to root of repo.

.PARAMETER AppName
    If specified, only resolves this single app by name.

.OUTPUTS
    Array of PSCustomObjects:
    [{ AppName, Vendor, Version, URI, SHA256, InstallType, SilentArgs, UninstallArgs, ChocoId }]

.EXAMPLE
    .\Scripts\Get-AppVersions.ps1
    .\Scripts\Get-AppVersions.ps1 -AppName '7-Zip'
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [String]$AppsJsonPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'apps.json'),

    [Parameter(Mandatory = $false)]
    [String]$AppName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Module Bootstrap ---
function Ensure-Module {
    param([string]$Name)
    if (-not (Get-Module -ListAvailable -Name $Name)) {
        Write-Host "  [Bootstrap] Installing module: $Name" -ForegroundColor Cyan
        Install-Module -Name $Name -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
    }
    Import-Module -Name $Name -Force
}

Ensure-Module -Name 'Evergreen'
Ensure-Module -Name 'NeverGreen'
#endregion

#region --- Load Catalog ---
if (-not (Test-Path $AppsJsonPath)) {
    throw "apps.json not found at: $AppsJsonPath"
}

$catalog = Get-Content $AppsJsonPath -Raw | ConvertFrom-Json
if ($AppName) {
    $catalog = $catalog | Where-Object { $_.name -eq $AppName }
    if (-not $catalog) { throw "App '$AppName' not found in apps.json" }
}

Write-Host "`n[Get-AppVersions] Resolving $($catalog.Count) app(s)..." -ForegroundColor Green
#endregion

#region --- Helper: Apply Filters ---
function Apply-EvergreenFilter {
    param(
        [Object[]]$Results,
        [Object]$Filter
    )
    if (-not $Filter) { return $Results }

    foreach ($prop in $Filter.PSObject.Properties) {
        $Results = $Results | Where-Object { $_."$($prop.Name)" -eq $prop.Value }
    }
    return $Results
}
#endregion

#region --- Main Resolution Loop ---
$resolvedApps = [System.Collections.Generic.List[PSCustomObject]]::new()

foreach ($app in $catalog) {
    $result = $null
    $source = 'Unknown'

    Write-Host "  -> Resolving [$($app.name)]..." -ForegroundColor White -NoNewline

    # --- Attempt Evergreen ---
    if ($app.evergreenApp) {
        try {
            $eg = Get-EvergreenApp -Name $app.evergreenApp -ErrorAction Stop
            $eg = Apply-EvergreenFilter -Results $eg -Filter $app.evergreenFilter
            $eg = $eg | Sort-Object -Property Version -Descending | Select-Object -First 1
            if ($eg) {
                $result = $eg
                $source = 'Evergreen'
            }
        }
        catch {
            Write-Warning "Evergreen failed for $($app.name): $_"
        }
    }

    # --- Fallback to NeverGreen ---
    if (-not $result -and $app.neverGreenApp) {
        try {
            $ng = Get-NeverGreenApp -Name $app.neverGreenApp -ErrorAction Stop
            $ng = $ng | Sort-Object -Property Version -Descending | Select-Object -First 1
            if ($ng) {
                $result = $ng
                $source = 'NeverGreen'
            }
        }
        catch {
            Write-Warning "NeverGreen also failed for $($app.name): $_"
        }
    }

    if (-not $result) {
        Write-Host "  SKIPPED (no source resolved)" -ForegroundColor Yellow
        continue
    }

    # Normalise SHA256 — some Evergreen results include a 'Sha256' property
    $sha256 = if ($result.PSObject.Properties.Name -contains 'Sha256') { $result.Sha256 } else { '' }

    $resolvedApps.Add([PSCustomObject]@{
        AppName        = $app.name
        ChocoId        = $app.chocoId
        Vendor         = $app.vendor
        Version        = $result.Version
        URI            = $result.URI
        SHA256         = $sha256
        InstallType    = $app.installType
        SilentArgs     = $app.silentArgs
        UninstallArgs  = $app.uninstallArgs
        Description    = $app.description
        Source         = $source
    })

    Write-Host " v$($result.Version) [$source]" -ForegroundColor Green
}

Write-Host "`n[Get-AppVersions] Resolved $($resolvedApps.Count)/$($catalog.Count) app(s).`n" -ForegroundColor Green

return $resolvedApps
