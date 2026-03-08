<#
.SYNOPSIS
    Publishes a fully built PSADT package to a network share for MEMCM and Intune.

.DESCRIPTION
    Copies the complete PSADT package (Deploy-Application.ps1 + AppDeployToolkit +
    Files + SupportFiles) from the local build output to a UNC network share.

    The target path structure on the share:
      \\<Server>\<Share>\<AppName>\<Version>\

    After deployment, the share path is ready to be referenced in:
      - MEMCM/ConfigMgr: as the package/application source path
      - Intune Win32 app: wrap it with IntuneWinAppUtil.exe for .intunewin

    Also writes a deployment-manifest.json to the target folder documenting
    who deployed, when, and from which source.

.PARAMETER PackagePath
    Local path to the PSADT package folder (Apps/<AppName>/<Version>/)

.PARAMETER NetworkShareRoot
    UNC path to the network share root. Default: env var PSADT_NETWORK_SHARE
    Example: \\fileserver\PSADTPackages

.PARAMETER Force
    Overwrite if target version folder already exists on share.

.OUTPUTS
    UNC path to the deployed package folder.

.EXAMPLE
    .\Scripts\Publish-ToNetworkShare.ps1 -PackagePath '.\Apps\7-Zip\24.08.0' -NetworkShareRoot '\\fileserver\PSADTPackages'
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$PackagePath,

    [Parameter(Mandatory = $false)]
    [string]$NetworkShareRoot = $env:PSADT_NETWORK_SHARE,

    [Parameter(Mandatory = $false)]
    [Switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Validate ---
if (-not $NetworkShareRoot) {
    throw "Network share root is required. Set PSADT_NETWORK_SHARE env var or pass -NetworkShareRoot."
}

if (-not (Test-Path $PackagePath)) {
    throw "Package path not found: $PackagePath"
}

$manifestPath = Join-Path $PackagePath 'package-manifest.json'
if (-not (Test-Path $manifestPath)) {
    throw "package-manifest.json not found in: $PackagePath — run New-PSADTPackage.ps1 first."
}

$manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
#endregion

#region --- Resolve target UNC path ---
$safeVersion  = $manifest.Version -replace '[/\\:*?"<>|]', '_'
$targetPath   = Join-Path $NetworkShareRoot "$($manifest.AppName)\$safeVersion"

Write-Host "[Publish-ToNetworkShare] Target: $targetPath" -ForegroundColor Cyan

# Test share connectivity
if (-not (Test-Path $NetworkShareRoot)) {
    throw "Cannot reach network share: $NetworkShareRoot`nEnsure the runner has network access and appropriate permissions."
}

if (Test-Path $targetPath) {
    if ($Force) {
        Write-Warning "Force flag — removing existing: $targetPath"
        Remove-Item $targetPath -Recurse -Force
    } else {
        Write-Host "[Publish-ToNetworkShare] Already exists: $targetPath (use -Force to overwrite)" -ForegroundColor Yellow
        return $targetPath
    }
}

$null = New-Item -Path $targetPath -ItemType Directory -Force
#endregion

#region --- Copy PSADT package content ---
Write-Host "  [Copy] Copying package to network share..." -ForegroundColor Cyan

$itemsToCopy = @(
    'Deploy-Application.ps1',
    'AppDeployToolkit',
    'Files',
    'SupportFiles',
    'package-manifest.json'
)

foreach ($item in $itemsToCopy) {
    $src = Join-Path $PackagePath $item
    if (Test-Path $src) {
        Copy-Item -Path $src -Destination $targetPath -Recurse -Force
        $type = if ((Get-Item $src).PSIsContainer) { 'folder' } else { 'file' }
        Write-Host "  [Copy] ✅ $item ($type)" -ForegroundColor Green
    } else {
        Write-Host "  [Copy] ⚠️  $item not found — skipping" -ForegroundColor Yellow
    }
}
#endregion

#region --- Write deployment manifest ---
$deployMeta = [PSCustomObject]@{
    AppName          = $manifest.AppName
    Version          = $manifest.Version
    ProductCode      = $manifest.ProductCode
    InstallType      = $manifest.InstallType
    InstallerFile    = $manifest.InstallerFile
    SilentArgs       = $manifest.SilentArgs
    UninstallArgs    = $manifest.UninstallArgs
    NetworkSharePath = $targetPath
    DeployedBy       = ($env:USERNAME ?? $env:GITHUB_ACTOR ?? 'CI-Pipeline')
    DeployedFrom     = ($env:GITHUB_REPOSITORY ?? $env:COMPUTERNAME)
    DeployedOn       = (Get-Date -Format 'o')
    BuildNumber      = ($env:GITHUB_RUN_NUMBER ?? 'local')

    # MEMCM/Intune ready info
    MEMCM = [PSCustomObject]@{
        ContentSourcePath   = $targetPath
        InstallProgram      = "powershell.exe -ExecutionPolicy Bypass -File `"Deploy-Application.ps1`" -DeploymentType Install -DeployMode Silent"
        UninstallProgram    = "powershell.exe -ExecutionPolicy Bypass -File `"Deploy-Application.ps1`" -DeploymentType Uninstall -DeployMode Silent"
        DetectionMethod     = "Registry / ProductCode: $($manifest.ProductCode)"
    }
    Intune = [PSCustomObject]@{
        IntuneWinSource     = $targetPath
        InstallCommand      = "powershell.exe -ExecutionPolicy Bypass -File `"Deploy-Application.ps1`" -DeploymentType Install -DeployMode Silent"
        UninstallCommand    = "powershell.exe -ExecutionPolicy Bypass -File `"Deploy-Application.ps1`" -DeploymentType Uninstall -DeployMode Silent"
        DetectionRule       = "MSI ProductCode: $($manifest.ProductCode)"
    }
}

$deployMeta | ConvertTo-Json -Depth 5 |
    Set-Content -Path (Join-Path $targetPath 'deployment-info.json') -Encoding UTF8
#endregion

#region --- Summary ---
$sizeMB = [Math]::Round(
    (Get-ChildItem $targetPath -Recurse -File | Measure-Object -Property Length -Sum).Sum / 1MB, 2
)

Write-Host "`n[Publish-ToNetworkShare] ✅ Package deployed!" -ForegroundColor Green
Write-Host "  Share path  : $targetPath" -ForegroundColor White
Write-Host "  Total size  : $sizeMB MB" -ForegroundColor White
Write-Host "  MEMCM source: $targetPath" -ForegroundColor White
Write-Host "  Install cmd : powershell.exe -ExecutionPolicy Bypass -File `"Deploy-Application.ps1`" -DeploymentType Install -DeployMode Silent" -ForegroundColor White
#endregion

return $targetPath
