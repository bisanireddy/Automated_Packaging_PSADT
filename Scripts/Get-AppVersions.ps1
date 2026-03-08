<#
.SYNOPSIS
    Resolves the latest version and download URI for apps listed in apps.json.
    Resolution priority: Evergreen (API) → NeverGreen (scrape) → GitHub Releases → ETag change detection.

.DESCRIPTION
    Resolution priority: Evergreen (API) → NeverGreen (scrape) → GitHub Releases → Chocolatey CLI.
    Uses Get-MsiInformation to enrich MSI metadata after download.
    Chocolatey is used for VERSION DETECTION ONLY — not for packaging or publishing.
    All utility functions export from Scripts/au_extensions.psm1.

.PARAMETER AppsJsonPath
    Path to apps.json. Defaults to root of repo.

.PARAMETER AppName
    If specified, only resolves this single app by name.

.OUTPUTS
    Array of PSCustomObjects:
    [{ AppName, Vendor, Version, URI, SHA256, InstallType, SilentArgs, UninstallArgs, ChocoId, Source }]

.EXAMPLE
    .\Scripts\Get-AppVersions.ps1
    .\Scripts\Get-AppVersions.ps1 -AppName '7-Zip'
    .\Scripts\Get-AppVersions.ps1 -AppName 'Pandoc'   # resolves via GitHub Releases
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
function Install-RequiredModule {
    param([string]$Name)
    if (-not (Get-Module -ListAvailable -Name $Name)) {
        Write-Host "  [Bootstrap] Installing module: $Name" -ForegroundColor Cyan
        Install-Module -Name $Name -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
    }
    Import-Module -Name $Name -Force
}

Install-RequiredModule -Name 'Evergreen'
Install-RequiredModule -Name 'NeverGreen'

# Import ChocolateyPackages utility functions
$auExtModule = Join-Path $PSScriptRoot 'au_extensions.psm1'
if (Test-Path $auExtModule) {
    Import-Module $auExtModule -Force
    Write-Host "  [Bootstrap] Loaded au_extensions module" -ForegroundColor Cyan
} else {
    Write-Warning "au_extensions.psm1 not found at $auExtModule"
}

# Load folder-name sanitization utilities (canonical path builder, revision detection)
. (Join-Path $PSScriptRoot 'ConvertTo-PSADTFolderName.ps1')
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
function Invoke-EvergreenFilter {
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
    $alreadyPackaged = $false

    Write-Host "  -> Resolving [$($app.name)]..." -ForegroundColor White -NoNewline

    # ── STEP 0: Check Git first — does this version already exist in the repo? ──
    # Canonical path: Apps/<vendor>/<appname>/<version>/
    # If it exists, mark as AlreadyPackaged. The caller decides whether to skip or bump to R2.
    $pathCheck = Get-PSADTPackagePath -Vendor ($app.vendor ?? 'unknown') `
                                       -AppName $app.name `
                                       -Version ($app.PSObject.Properties['latestVersion']?.Value ?? '') `
                                       -AppsRoot (Join-Path (Split-Path $AppsJsonPath -Parent) 'Apps')

    if ($pathCheck.AlreadyExists) {
        $alreadyPackaged = $true
        Write-Host " [GIT ✅] Already packaged at: $($pathCheck.BaseVersionPath) — will become $($pathCheck.Revision)" -ForegroundColor DarkCyan
        # Don't skip entirely — record it so CI can decide (re-package as R2, or skip)
    }

    # --- Attempt Evergreen ---
    if ($app.evergreenApp) {
        try {
            $eg = Get-EvergreenApp -Name $app.evergreenApp -ErrorAction Stop
            $eg = Invoke-EvergreenFilter -Results $eg -Filter $app.evergreenFilter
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

    # --- Third source: GitHub Releases (from ChocolateyPackages Get-GitHubRelease.ps1) ---
    # Add 'githubRepo': 'owner/repo' to apps.json to use this source
    if (-not $result -and $app.PSObject.Properties.Name -contains 'githubRepo' -and $app.githubRepo) {
        try {
            $parts = $app.githubRepo -split '/'
            $ghRelease = Get-GitHubRelease -Owner $parts[0] -Name $parts[1] -ErrorAction Stop
            if ($ghRelease) {
                # Find the right asset: prefer matching installType extension
                $ext = $app.installType.ToLower()
                $asset = $ghRelease.assets | Where-Object {
                    $_.name -match "\.$ext$" -and $_.name -notmatch 'arm|arm64|ia32|src|symbol'
                } | Select-Object -First 1

                if (-not $asset) {
                    # Broadened fallback — just get installer-like asset
                    $asset = $ghRelease.assets | Where-Object {
                        $_.name -match '\.(msi|exe|msix)$'
                    } | Select-Object -First 1
                }

                if ($asset) {
                    $result = [PSCustomObject]@{
                        Version = $ghRelease.tag_name -replace '^v',''
                        URI     = $asset.browser_download_url
                    }
                    $source = 'GitHub'
                }
            }
        }
        catch {
            Write-Warning "GitHub Releases failed for $($app.name): $_"
        }
    }

    # --- Fourth source: Chocolatey CLI (version detection ONLY — no packaging) ---
    # Requires 'chocoId' field in apps.json. Uses: choco search <id> --exact --limit-output
    if (-not $result -and $app.PSObject.Properties.Name -contains 'chocoId' -and $app.chocoId) {
        try {
            if (Get-Command 'Get-ChocoVersion' -ErrorAction SilentlyContinue) {
                $chocoResult = Get-ChocoVersion -AppId $app.chocoId -ErrorAction Stop
                if ($chocoResult -and $chocoResult.Version) {
                    # Chocolatey doesn't give direct download URLs; use evergreenApp URI override if available
                    $result = [PSCustomObject]@{
                        Version = $chocoResult.Version
                        URI     = if ($app.PSObject.Properties['directDownloadUri']) { $app.directDownloadUri } else { '' }
                    }
                    $source = 'Chocolatey'
                    Write-Verbose "  Choco version: $($chocoResult.Version) (no direct URI — package must use Azure Blob source)"
                }
            }
        }
        catch {
            Write-Warning "Chocolatey version lookup failed for $($app.name): $_"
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
        ChocoId        = $app.PSObject.Properties['chocoId'] ? $app.chocoId : ''
        Vendor         = $app.vendor
        Version        = $result.Version
        URI            = $result.URI
        SHA256         = $sha256
        ProductCode    = ''         # Populated later by New-PSADTPackage.ps1
        InstallType    = $app.installType
        SilentArgs     = $app.silentArgs
        UninstallArgs  = $app.uninstallArgs
        Description    = $app.description
        Source         = $source
        AlreadyPackaged = $alreadyPackaged   # true if this version already exists in repo
    })

    Write-Host " v$($result.Version) [$source]$(if ($alreadyPackaged) { ' ⚠️ ALREADY PACKAGED' })" -ForegroundColor Green
}

Write-Host "`n[Get-AppVersions] Resolved $($resolvedApps.Count)/$($catalog.Count) app(s).`n" -ForegroundColor Green

return $resolvedApps
