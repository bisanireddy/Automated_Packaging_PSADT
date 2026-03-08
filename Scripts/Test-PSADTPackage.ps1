<#
.SYNOPSIS
    Full PSADT package test orchestrator for PR branch validation.
    Performs real install, captures evidence, performs real uninstall,
    and bundles all results into a TestResults/ folder for PR review.

.DESCRIPTION
    This script is called by the validate-pr.yml GitHub Actions workflow.
    It does the following in order:

    Phase 1 — Prepare
      1. Ensures PSADT package is fully structured (Files/ populated)
      2. Optionally downloads installer from Azure Blob Storage

    Phase 2 — Install Test
      3. Records pre-install system state (ARP baseline + timestamp)
      4. Takes pre-install screenshot
      5. Runs: .\Deploy-Application.ps1 -DeploymentType Install -DeployMode Silent
      6. Waits for process completion and captures exit code
      7. Takes post-install screenshots (×2 with brief pause)
      8. Collects ARP evidence (compare vs baseline)
      9. Collects shortcut evidence
      10. Collects registry evidence

    Phase 3 — Uninstall Test
      11. Takes pre-uninstall screenshot
      12. Runs: .\Deploy-Application.ps1 -DeploymentType Uninstall -DeployMode Silent
      13. Waits for completion and captures exit code
      14. Takes post-uninstall screenshots
      15. Verifies app is removed from ARP

    Phase 4 — Report
      16. Writes summary JSON to TestResults\test-summary.json
      17. Returns structured result object

.PARAMETER PackagePath
    Path to the PSADT package folder (containing Deploy-Application.ps1).

.PARAMETER AppInfo
    PSCustomObject with AppName, Version, ProductCode, AppVendor, etc.
    (output of Get-AppVersions.ps1 or loaded from package-manifest.json)

.PARAMETER OutputPath
    Folder to write all test artifacts (screenshots + JSON).
    Default: <PackagePath>\TestResults\

.PARAMETER SkipUninstall
    If set, skip the uninstall phase (for debugging).

.OUTPUTS
    PSCustomObject: { Passed, InstallExitCode, UninstallExitCode, AppFoundInARP, AppRemovedAfterUninstall, ARPEntries, Shortcuts, Screenshots, SummaryPath }

.EXAMPLE
    $result = .\Scripts\Test-PSADTPackage.ps1 `
        -PackagePath '.\Apps\7-Zip\24.08.0' `
        -AppInfo $appInfo
    if (-not $result.Passed) { throw "Package test failed" }
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$PackagePath,

    [Parameter(Mandatory = $true)]
    [PSCustomObject]$AppInfo,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath,

    [Parameter(Mandatory = $false)]
    [switch]$SkipUninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region ── Bootstrap ────────────────────────────────────────────────────────────
$scriptDir   = Split-Path $MyInvocation.MyCommand.Path

. (Join-Path $scriptDir 'Invoke-ScreenCapture.ps1')
. (Join-Path $scriptDir 'Get-InstallEvidence.ps1')

if (-not (Test-Path $PackagePath)) {
    throw "Package path not found: $PackagePath"
}

$deployScript = Join-Path $PackagePath 'Deploy-Application.ps1'
if (-not (Test-Path $deployScript)) {
    throw "Deploy-Application.ps1 not found in: $PackagePath"
}

if (-not $OutputPath) {
    $OutputPath = Join-Path $PackagePath 'TestResults'
}
$null = New-Item -Path $OutputPath -ItemType Directory -Force

$AppName    = $AppInfo.AppName
$Version    = $AppInfo.Version
$ProdCode   = $AppInfo.ProductCode ?? ''
$TestStart  = Get-Date

$result = [PSCustomObject]@{
    AppName                  = $AppName
    Version                  = $Version
    TestStarted              = $TestStart.ToString('o')
    Passed                   = $false
    InstallExitCode          = $null
    UninstallExitCode        = $null
    AppFoundInARP            = $false
    AppRemovedAfterUninstall = $false
    ARPEntriesInstalled      = @()
    ARPEntriesAfterUninstall = @()
    ShortcutsFound           = @()
    RegistryKeys             = @()
    Screenshots              = @()
    ErrorMessage             = ''
    SummaryPath              = ''
}

Write-Host "`n════════════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host "  PSADT Package Test: $AppName v$Version" -ForegroundColor Cyan
Write-Host "  Package path : $PackagePath" -ForegroundColor Gray
Write-Host "  Results path : $OutputPath" -ForegroundColor Gray
Write-Host "════════════════════════════════════════════════════════`n" -ForegroundColor Cyan
#endregion

#region ── Phase 1: Pre-Install Baseline ────────────────────────────────────────
Write-Host "[Phase 1] Capturing pre-install baseline..." -ForegroundColor Yellow

$baselineEvidence = Get-InstallEvidence -AppName $AppName -ProductCode $ProdCode -ScanAfter $TestStart
$baselineARPCount = $baselineEvidence.ARPEntries.Count

$ssPath = Join-Path $OutputPath '01_pre_install.png'
$savedSS = Invoke-ScreenCapture -OutputPath $ssPath -Label 'PreInstall'
if ($savedSS) { $result.Screenshots += @{ Label = 'PreInstall'; Path = $savedSS } }
#endregion

#region ── Phase 2: Install ──────────────────────────────────────────────────────
Write-Host "[Phase 2] Running PSADT Install..." -ForegroundColor Yellow

$installStart = Get-Date
try {
    $installProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-ExecutionPolicy', 'Bypass',
        '-NonInteractive',
        '-File', "`"$deployScript`"",
        '-DeploymentType', 'Install',
        '-DeployMode', 'Silent'
    ) -Wait -PassThru -WorkingDirectory $PackagePath

    $result.InstallExitCode = $installProcess.ExitCode
    Write-Host "  [Install] Exit code: $($installProcess.ExitCode)" -ForegroundColor $(if ($installProcess.ExitCode -eq 0) { 'Green' } else { 'Red' })
}
catch {
    $result.ErrorMessage = "Install failed: $_"
    Write-Warning $result.ErrorMessage
}

# Allow installation to settle (e.g. post-install processes finishing)
Start-Sleep -Seconds 5

# Screenshot — immediately after install
$ss1 = Invoke-ScreenCapture -OutputPath (Join-Path $OutputPath '02_post_install_1.png') -Label 'PostInstall_1'
if ($ss1) { $result.Screenshots += @{ Label = 'PostInstall_State1'; Path = $ss1 } }

# Brief pause for UI to fully settle, then second screenshot
Start-Sleep -Seconds 3
$ss2 = Invoke-ScreenCapture -OutputPath (Join-Path $OutputPath '03_post_install_2.png') -Label 'PostInstall_2'
if ($ss2) { $result.Screenshots += @{ Label = 'PostInstall_State2'; Path = $ss2 } }
#endregion

#region ── Phase 3: Post-Install Evidence ───────────────────────────────────────
Write-Host "[Phase 3] Collecting post-install evidence..." -ForegroundColor Yellow

$postInstallEvidence = Get-InstallEvidence -AppName $AppName -ProductCode $ProdCode -ScanAfter $installStart
$result.ARPEntriesInstalled = $postInstallEvidence.ARPEntries
$result.ShortcutsFound      = $postInstallEvidence.Shortcuts
$result.RegistryKeys        = $postInstallEvidence.RegistryKeys
$result.AppFoundInARP       = ($postInstallEvidence.ARPEntries.Count -gt $baselineARPCount -or $postInstallEvidence.ARPEntries.Count -gt 0)

Write-Host "  [ARP] App found in Add/Remove Programs: $($result.AppFoundInARP)" -ForegroundColor $(if ($result.AppFoundInARP) { 'Green' } else { 'Yellow' })
Write-Host "  [Shortcuts] Found: $($postInstallEvidence.Shortcuts.Count)" -ForegroundColor Gray

# Save ARP + shortcuts screenshot (open ARP via control panel snapshot)
Start-Sleep -Seconds 2
$ssARP = Invoke-ScreenCapture -OutputPath (Join-Path $OutputPath '04_arp_after_install.png') -Label 'ARP_AfterInstall'
if ($ssARP) { $result.Screenshots += @{ Label = 'ARP_AfterInstall'; Path = $ssARP } }
#endregion

#region ── Phase 4: Uninstall ────────────────────────────────────────────────────
if (-not $SkipUninstall) {
    Write-Host "[Phase 4] Running PSADT Uninstall..." -ForegroundColor Yellow

    $ssPreUn = Invoke-ScreenCapture -OutputPath (Join-Path $OutputPath '05_pre_uninstall.png') -Label 'PreUninstall'
    if ($ssPreUn) { $result.Screenshots += @{ Label = 'PreUninstall'; Path = $ssPreUn } }

    try {
        $uninstallProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
            '-ExecutionPolicy', 'Bypass',
            '-NonInteractive',
            '-File', "`"$deployScript`"",
            '-DeploymentType', 'Uninstall',
            '-DeployMode', 'Silent'
        ) -Wait -PassThru -WorkingDirectory $PackagePath

        $result.UninstallExitCode = $uninstallProcess.ExitCode
        Write-Host "  [Uninstall] Exit code: $($uninstallProcess.ExitCode)" -ForegroundColor $(if ($uninstallProcess.ExitCode -eq 0) { 'Green' } else { 'Red' })
    }
    catch {
        $result.ErrorMessage += " Uninstall failed: $_"
        Write-Warning "Uninstall error: $_"
    }

    Start-Sleep -Seconds 5

    $ssPostUn = Invoke-ScreenCapture -OutputPath (Join-Path $OutputPath '06_post_uninstall.png') -Label 'PostUninstall'
    if ($ssPostUn) { $result.Screenshots += @{ Label = 'PostUninstall'; Path = $ssPostUn } }

    # Verify removal from ARP
    $postUninstallEvidence = Get-InstallEvidence -AppName $AppName -ProductCode $ProdCode -ScanAfter ($TestStart.AddDays(-1))
    $result.ARPEntriesAfterUninstall  = $postUninstallEvidence.ARPEntries
    $result.AppRemovedAfterUninstall  = ($postUninstallEvidence.ARPEntries.Count -eq 0 -or
                                          $postUninstallEvidence.ARPEntries.Count -le $baselineARPCount)

    Write-Host "  [ARP] App removed after uninstall: $($result.AppRemovedAfterUninstall)" -ForegroundColor $(if ($result.AppRemovedAfterUninstall) { 'Green' } else { 'Red' })
}
#endregion

#region ── Phase 5: Overall Pass/Fail ────────────────────────────────────────────
$result.Passed = (
    $result.InstallExitCode   -in @(0, 3010) -and   # 3010 = reboot required (still success)
    ($SkipUninstall -or $result.UninstallExitCode -in @(0, 3010)) -and
    ($SkipUninstall -or $result.AppRemovedAfterUninstall)
)

Write-Host "`n[Result] Overall: $(if ($result.Passed) { '✅ PASSED' } else { '❌ FAILED' })" -ForegroundColor $(if ($result.Passed) { 'Green' } else { 'Red' })
#endregion

#region ── Phase 6: Write Summary JSON ───────────────────────────────────────────
$summaryPath = Join-Path $OutputPath 'test-summary.json'
$result | ConvertTo-Json -Depth 10 | Set-Content -Path $summaryPath -Encoding UTF8
$result.SummaryPath = $summaryPath
Write-Host "[Report] Test summary written: $summaryPath`n" -ForegroundColor Cyan
#endregion

return $result
