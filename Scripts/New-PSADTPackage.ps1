<#
.SYNOPSIS
    Generates a branded PSADT v4 package from a resolved app object.

.DESCRIPTION
    Takes app metadata (output from Get-AppVersions.ps1) and:
    1. Creates the versioned folder: Apps/<AppName>/<Version>/
    2. Copies PSADT toolkit infrastructure
    3. Renders Deploy-Application.ps1 from template with all placeholders filled
    4. Injects org branding from Branding/branding.json

.PARAMETER AppInfo
    PSCustomObject from Get-AppVersions.ps1 with: AppName, Vendor, Version, URI, SHA256,
    InstallType, SilentArgs, UninstallArgs, ChocoId, Description

.PARAMETER BrandingJsonPath
    Path to Branding/branding.json

.PARAMETER TemplatePath
    Path to Templates/Deploy-Application.ps1.tmpl

.PARAMETER AppsRootPath
    Root path for Apps/ folder. Defaults to repo root Apps/

.PARAMETER Force
    Overwrite existing package version folder.

.OUTPUTS
    Returns the path to the generated package folder.

.EXAMPLE
    $appInfo = .\Scripts\Get-AppVersions.ps1 -AppName '7-Zip'
    .\Scripts\New-PSADTPackage.ps1 -AppInfo $appInfo[0]
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [PSCustomObject]$AppInfo,

    [Parameter(Mandatory = $false)]
    [String]$BrandingJsonPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Branding\branding.json'),

    [Parameter(Mandatory = $false)]
    [String]$TemplatePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Templates\Deploy-Application.ps1.tmpl'),

    [Parameter(Mandatory = $false)]
    [String]$AppsRootPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Apps'),

    [Parameter(Mandatory = $false)]
    [Switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Load ChocolateyPackages utility functions (Get-MsiInformation etc.)
$auExtModule = Join-Path $PSScriptRoot 'au_extensions.psm1'
if (Test-Path $auExtModule) {
    Import-Module $auExtModule -Force
}

#region --- Load Branding ---
if (-not (Test-Path $BrandingJsonPath)) { throw "branding.json not found: $BrandingJsonPath" }
$branding = Get-Content $BrandingJsonPath -Raw | ConvertFrom-Json
#endregion

#region --- Prepare Target Directory ---
$safeVersion = $AppInfo.Version -replace '[/\\:*?"<>|]', '_'
$packageDir   = Join-Path $AppsRootPath "$($AppInfo.AppName)\$safeVersion"

if (Test-Path $packageDir) {
    if ($Force) {
        Write-Warning "Force flag set — removing existing: $packageDir"
        Remove-Item $packageDir -Recurse -Force
    } else {
        Write-Host "[New-PSADTPackage] Package already exists: $packageDir (use -Force to overwrite)" -ForegroundColor Yellow
        return $packageDir
    }
}

Write-Host "[New-PSADTPackage] Generating package for $($AppInfo.AppName) v$($AppInfo.Version)..." -ForegroundColor Cyan

# Create PSADT standard folder structure
$null = New-Item -Path "$packageDir\Files"       -ItemType Directory -Force
$null = New-Item -Path "$packageDir\SupportFiles" -ItemType Directory -Force
$null = New-Item -Path "$packageDir\AppDeployToolkit" -ItemType Directory -Force
#endregion

#region --- Install PSAppDeployToolkit if needed, copy toolkit files ---
function Get-PSADTToolkitPath {
    $module = Get-Module -ListAvailable -Name 'PSAppDeployToolkit' | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $module) {
        Write-Host "  [Bootstrap] Installing PSAppDeployToolkit module..." -ForegroundColor Cyan
        Install-Module -Name 'PSAppDeployToolkit' -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
        $module = Get-Module -ListAvailable -Name 'PSAppDeployToolkit' | Sort-Object Version -Descending | Select-Object -First 1
    }
    return $module.ModuleBase
}

$toolkitBase = Get-PSADTToolkitPath

# Copy AppDeployToolkit support assets (images, icons, config)
$toolkitAssets = Join-Path $toolkitBase 'AppDeployToolkit'
if (Test-Path $toolkitAssets) {
    Copy-Item -Path "$toolkitAssets\*" -Destination "$packageDir\AppDeployToolkit\" -Recurse -Force
}

# Overwrite logo if branding logo exists
$logoSource = Join-Path (Split-Path $PSScriptRoot -Parent) $branding.logoPath
if (Test-Path $logoSource) {
    $logoDest = Join-Path "$packageDir\AppDeployToolkit" 'AppDeployToolkitLogo.png'
    Copy-Item -Path $logoSource -Destination $logoDest -Force
    Write-Host "  [Branding] Injected org logo." -ForegroundColor Green
}
#endregion

#region --- Determine installer filename from URI ---
$installerFileName = if ($AppInfo.URI -match '[^/\\]+\.(msi|exe|msix|msp)$') {
    $matches[0]
} else {
    "$($AppInfo.AppName)_$($AppInfo.Version).$($AppInfo.InstallType.ToLower())"
}
#endregion

#region --- MSI Introspection via Get-MsiInformation (ChocolateyPackages) ---
# For MSI installers: download to temp, extract ProductCode/Manufacturer/ProductVersion
# This overrides catalog defaults with ground-truth metadata from the actual installer.
$msiProductCode  = if ($AppInfo.PSObject.Properties.Name -contains 'ProductCode') { $AppInfo.ProductCode } else { '' }
$enrichedVendor  = $AppInfo.Vendor
$enrichedVersion = $AppInfo.Version

if ($AppInfo.InstallType -eq 'MSI' -and $AppInfo.URI -and (Get-Command 'Get-MsiInformation' -ErrorAction SilentlyContinue)) {
    try {
        $tmpMsi = Join-Path $env:TEMP "$($AppInfo.AppName)_inspect.msi"
        Write-Host "  [MSI Inspect] Downloading installer for metadata extraction..." -ForegroundColor Gray
        Invoke-WebRequest -Uri $AppInfo.URI -OutFile $tmpMsi -UseBasicParsing -ErrorAction Stop

        $msiInfo = Get-MsiInformation -Path $tmpMsi -ErrorAction Stop
        if ($msiInfo) {
            $msiProductCode  = $msiInfo.ProductCode
            $enrichedVendor  = if ($msiInfo.Manufacturer) { $msiInfo.Manufacturer } else { $enrichedVendor }
            $enrichedVersion = if ($msiInfo.ProductVersion) { $msiInfo.ProductVersion } else { $enrichedVersion }
            Write-Host "  [MSI Inspect] ProductCode : $msiProductCode" -ForegroundColor Green
            Write-Host "  [MSI Inspect] Manufacturer: $enrichedVendor" -ForegroundColor Green
            Write-Host "  [MSI Inspect] Version     : $enrichedVersion" -ForegroundColor Green
        }
        Remove-Item $tmpMsi -Force -ErrorAction SilentlyContinue
    }
    catch {
        Write-Warning "  [MSI Inspect] Get-MsiInformation failed (non-fatal): $_"
    }
}
#endregion

#region --- Render Deploy-Application.ps1 from Template ---
if (-not (Test-Path $TemplatePath)) { throw "Template not found: $TemplatePath" }
$templateContent = Get-Content $TemplatePath -Raw

$tokenMap = @{
    'APP_NAME'        = $AppInfo.AppName
    'APP_VERSION'     = $enrichedVersion
    'APP_VENDOR'      = $enrichedVendor
    'APP_ARCH'        = if ($AppInfo.PSObject.Properties.Name -contains 'Architecture') { $AppInfo.Architecture } else { 'x64' }
    'INSTALL_TYPE'    = $AppInfo.InstallType
    'INSTALLER_FILE'  = $installerFileName
    'SILENT_ARGS'     = $AppInfo.SilentArgs
    'UNINSTALL_ARGS'  = $AppInfo.UninstallArgs
    'INSTALLER_URI'   = $AppInfo.URI
    'INSTALLER_HASH'  = $AppInfo.SHA256
    'PRODUCT_CODE'    = $msiProductCode
    'SCRIPT_DATE'     = (Get-Date -Format 'yyyy-MM-dd')
    'ORG_NAME'        = $branding.orgName
    'SUPPORT_EMAIL'   = $branding.supportEmail
    'HELPDESK_URL'    = $branding.helpdeskUrl
    'HELPDESK_PHONE'  = $branding.helpdeskPhone
    'BANNER_TITLE'    = $branding.bannerTitle
    'FOOTER_TEXT'     = $branding.footerText
}

$rendered = $templateContent
foreach ($token in $tokenMap.GetEnumerator()) {
    $rendered = $rendered -replace [regex]::Escape("{{$($token.Key)}}"), $token.Value
}

$deployScript = Join-Path $packageDir 'Deploy-Application.ps1'
Set-Content -Path $deployScript -Value $rendered -Encoding UTF8
Write-Host "  [Template] Rendered Deploy-Application.ps1" -ForegroundColor Green
#endregion

#region --- Write app-config.json per-version manifest ---
$manifest = [PSCustomObject]@{
    AppName       = $AppInfo.AppName
    ChocoId       = $AppInfo.ChocoId
    Vendor        = $enrichedVendor
    Version       = $enrichedVersion
    ProductCode   = $msiProductCode
    InstallType   = $AppInfo.InstallType
    InstallerFile = $installerFileName
    InstallerUri  = $AppInfo.URI
    SHA256        = $AppInfo.SHA256
    SilentArgs    = $AppInfo.SilentArgs
    UninstallArgs = $AppInfo.UninstallArgs
    Description   = $AppInfo.Description
    GeneratedOn   = (Get-Date -Format 'o')
    Source        = $AppInfo.Source
}
$manifest | ConvertTo-Json -Depth 5 |
    Set-Content -Path (Join-Path $packageDir 'package-manifest.json') -Encoding UTF8
Write-Host "  [Manifest] Written package-manifest.json" -ForegroundColor Green
#endregion

Write-Host "[New-PSADTPackage] Package ready: $packageDir" -ForegroundColor Green
return $packageDir
