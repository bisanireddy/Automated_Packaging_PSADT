<#
.SYNOPSIS
    Nightly orchestrator: detects new app versions and creates branches/PRs automatically.

.DESCRIPTION
    1. Calls Get-AppVersions.ps1 to resolve current latest versions for all apps
    2. Compares against the last committed version in the repo (Apps/<Name>/<Version>/)
    3. If a new version is detected:
       - Calls New-PSADTPackage.ps1 to generate the package
       - Commits the new package to a feature branch
       - Opens a GitHub Pull Request via GitHub CLI (gh)

.PARAMETER RepoRoot
    Root of the Git repository. Defaults to parent of Scripts/.

.PARAMETER DryRun
    If set, logs what would be done but does NOT commit or open PRs.

.PARAMETER AppName
    If set, only processes this specific app.

.EXAMPLE
    .\Scripts\Invoke-VersionCheck.ps1
    .\Scripts\Invoke-VersionCheck.ps1 -DryRun
    .\Scripts\Invoke-VersionCheck.ps1 -AppName '7-Zip'
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [String]$RepoRoot = (Split-Path $PSScriptRoot -Parent),

    [Parameter(Mandatory = $false)]
    [Switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [String]$AppName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Helpers ---
function Get-LatestCommittedVersion {
    param([string]$AppFolder)
    # The highest version-named subfolder is the latest committed version
    $versionFolders = Get-ChildItem -Path $AppFolder -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending
    return ($versionFolders | Select-Object -First 1).Name
}

function Write-Banner {
    param([string]$Message, [string]$Color = 'Cyan')
    Write-Host "`n$('=' * 70)" -ForegroundColor $Color
    Write-Host "  $Message" -ForegroundColor $Color
    Write-Host "$('=' * 70)`n" -ForegroundColor $Color
}
#endregion

Write-Banner "Automated PSADT Version Check | $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"

#region --- Resolve latest versions ---
$getVersionsScript = Join-Path $PSScriptRoot 'Get-AppVersions.ps1'
$resolveParams = @{}
if ($AppName) { $resolveParams['AppName'] = $AppName }

Write-Host "[Invoke-VersionCheck] Resolving app versions..." -ForegroundColor Cyan
$resolvedApps = & $getVersionsScript @resolveParams

if (-not $resolvedApps -or $resolvedApps.Count -eq 0) {
    Write-Warning "No apps resolved. Exiting."
    exit 0
}
#endregion

#region --- Compare and generate updates ---
$appsRoot         = Join-Path $RepoRoot 'Apps'
$newPSADTScript   = Join-Path $PSScriptRoot 'New-PSADTPackage.ps1'
$updatesFound     = @()

foreach ($app in $resolvedApps) {
    $appFolder     = Join-Path $appsRoot $app.AppName
    $currentVersion = Get-LatestCommittedVersion -AppFolder $appFolder

    Write-Host "[Check] $($app.AppName): " -ForegroundColor White -NoNewline
    Write-Host "Committed=$($currentVersion ?? 'NONE')  Latest=$($app.Version)" -ForegroundColor Gray

    # Skip if already up to date
    if ($currentVersion -and ($currentVersion -eq $app.Version)) {
        Write-Host "  -> Already up to date. Skipping." -ForegroundColor DarkGreen
        continue
    }

    Write-Host "  -> NEW VERSION DETECTED! $currentVersion => $($app.Version)" -ForegroundColor Yellow

    if ($DryRun) {
        Write-Host "  -> [DryRun] Would generate PSADT package and open PR." -ForegroundColor Magenta
        $updatesFound += $app
        continue
    }

    # Generate the PSADT package
    try {
        $packagePath = & $newPSADTScript -AppInfo $app -Force
        Write-Host "  -> Package generated: $packagePath" -ForegroundColor Green
        $app | Add-Member -NotePropertyName 'PackagePath' -NotePropertyValue $packagePath -Force
        $updatesFound += $app
    }
    catch {
        Write-Error "  -> FAILED to generate package for $($app.AppName): $_"
    }
}
#endregion

#region --- Git commit + PR creation ---
if ($DryRun) {
    Write-Banner "DryRun Complete — $($updatesFound.Count) update(s) would be processed." 'Magenta'
    exit 0
}

if ($updatesFound.Count -eq 0) {
    Write-Banner "All apps are up to date. No PRs needed." 'Green'
    exit 0
}

# Verify gh CLI is available
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw "GitHub CLI (gh) is not installed. Install from https://cli.github.com/ and authenticate with 'gh auth login'."
}

# Configure git identity for CI
git config user.email "packaging-bot@github-actions" 2>$null
git config user.name  "Packaging Bot" 2>$null

foreach ($app in $updatesFound) {
    $branchName = "auto/update-$($app.AppName.ToLower() -replace '[^a-z0-9]','-')-$($app.Version -replace '[^a-z0-9.]','-')"
    $prTitle    = "[Auto] $($app.AppName) updated to v$($app.Version)"
    $prBody     = @"
## Automated Version Update

| Field | Value |
|-------|-------|
| **App** | $($app.AppName) |
| **New Version** | $($app.Version) |
| **Download URI** | $($app.URI) |
| **SHA256** | $($app.SHA256 ?? 'N/A') |
| **Source** | $($app.Source) |
| **Install Type** | $($app.InstallType) |
| **Silent Args** | ``$($app.SilentArgs)`` |

*This PR was automatically generated by the Automated PSADT Packaging Pipeline.*

### Checklist
- [ ] Verify installer downloads correctly
- [ ] Test silent install in test environment
- [ ] Approve and merge to publish via CI/CD
"@

    Write-Host "`n[Git] Creating branch: $branchName" -ForegroundColor Cyan
    git checkout -b $branchName

    # Stage new package files
    $relativePackagePath = $app.PackagePath -replace [regex]::Escape($RepoRoot + '\'), ''
    git add $relativePackagePath
    git commit -m "chore(package): $($app.AppName) updated to v$($app.Version) [automated]"

    # Push branch
    git push origin $branchName

    # Create PR
    $tempFile = [System.IO.Path]::GetTempFileName()
    Set-Content -Path $tempFile -Value $prBody -Encoding UTF8

    gh pr create `
        --title $prTitle `
        --body-file $tempFile `
        --base main `
        --head $branchName `
        --label 'automated-packaging'

    Remove-Item $tempFile -Force

    # Return to main
    git checkout main
    Write-Host "[Git] PR created for $($app.AppName) v$($app.Version)" -ForegroundColor Green
}

Write-Banner "Version Check Complete: $($updatesFound.Count) PR(s) created." 'Green'
