<#
.SYNOPSIS
    Generates a branded PSADT v4 package from a resolved app object.

.DESCRIPTION
    Takes app metadata (output from Get-AppVersions.ps1) and:
    1. Calculates canonical folder path: Apps/<vendor>/<appname>/<version>/
       - All lowercase, special chars stripped, corp suffixes removed
       - If the same version already exists, creates an R2/R3 revision
    2. Copies PSADT toolkit infrastructure
    3. Renders Deploy-Application.ps1 from template with all placeholders
    4. Injects org branding (logo, org name, support contact)
    5. Sets APPID and RELEASE_VERSION tokens in the rendered script

.PARAMETER AppInfo
    PSCustomObject from Get-AppVersions.ps1 with: AppName, Vendor, Version, URI,
    SHA256, InstallType, SilentArgs, UninstallArgs, Description, Source

.PARAMETER BrandingJsonPath
    Path to Branding/branding.json

.PARAMETER TemplatePath
    Path to Templates/Deploy-Application.ps1.tmpl

.PARAMETER AppsRootPath
    Root path for Apps/ folder. Defaults to repo root Apps/

.PARAMETER Force
    Overwrite existing package version folder (including revision).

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

#region ── Bootstrap utilities ──────────────────────────────────────────────────
$auExtModule = Join-Path $PSScriptRoot 'au_extensions.psm1'
if (Test-Path $auExtModule) { Import-Module $auExtModule -Force }

# Load folder-name sanitization + path builder
. (Join-Path $PSScriptRoot 'ConvertTo-PSADTFolderName.ps1')
#endregion

#region ── Load Branding ─────────────────────────────────────────────────────────
if (-not (Test-Path $BrandingJsonPath)) { throw "branding.json not found: $BrandingJsonPath" }
$branding = Get-Content $BrandingJsonPath -Raw | ConvertFrom-Json
#endregion

#region ── Canonical Path Resolution (vendor/app/version) ───────────────────────
#
# Folder convention:
#   Apps/<vendorfolder>/<appfolder>/<versionfolder>/
#   ├─ All lowercase
#   ├─ vendor: corp suffixes stripped (LLC, Corp, Inc, Ltd...), no spaces/special chars
#   ├─ app:    no special chars, no spaces, no version strings
#   ├─ version: numeric only, max 4 segments (e.g. 24.8.0, 1.2.3.4)
#   └─ revision: if same version already exists → <version>-r2, <version>-r3, ...
#
$pathInfo   = Get-PSADTPackagePath -Vendor $AppInfo.Vendor -AppName $AppInfo.AppName `
                                    -Version $AppInfo.Version -AppsRoot $AppsRootPath

$packageDir     = $pathInfo.PackagePath
$revision       = $pathInfo.Revision          # 'r1' (first) or 'r2', 'r3' (re-packagings)
$versionFolder  = $pathInfo.VersionFolder     # numeric-only e.g. '24.8.0'
$releaseVersion = if ($revision -eq 'r1') { $pathInfo.VersionFolder } else { "$($pathInfo.VersionFolder)-$revision" }

# Determine source type: 'auto' if Evergreen/NeverGreen/GitHub/Choco; 'manual' if AzureBlob
$sourceType = if ($AppInfo.PSObject.Properties['Source'] -and $AppInfo.Source -in @('AzureBlob','FILE','Committed')) {
    'manual'
} else {
    'auto'
}

# Read optional fields from AppInfo (populated from apps.json)
$language   = if ($AppInfo.PSObject.Properties['language'])   { $AppInfo.language }   else { 'en' }
$isLicensed = if ($AppInfo.PSObject.Properties['isLicensed']) { [bool]$AppInfo.isLicensed } else { $false }
$isClinical = if ($AppInfo.PSObject.Properties['isClinical']) { [bool]$AppInfo.isClinical } else { $false }

# APPID: vendor_app_version_lang_source_revision[_licensed][_clinical]
$appId = Get-PSADTAppId `
    -Vendor      $AppInfo.Vendor `
    -AppName     $AppInfo.AppName `
    -Version     $AppInfo.Version `
    -Language    $language `
    -Source      $sourceType `
    -Revision    $revision `
    -IsLicensed  $isLicensed `
    -IsClinical  $isClinical

Write-Host "[New-PSADTPackage] ─────────────────────────────────────────" -ForegroundColor Cyan
Write-Host "  App         : $($AppInfo.AppName)  v$($AppInfo.Version)" -ForegroundColor White
Write-Host "  APPID       : $appId"                                      -ForegroundColor White
Write-Host "  Folder path : $packageDir"                                 -ForegroundColor White
Write-Host "  Revision    : $revision (release: $releaseVersion)"        -ForegroundColor White
if ($pathInfo.AlreadyExists) {
    Write-Host "  ⚠️  Same version already exists — packaging as $revision" -ForegroundColor Yellow
}

if (Test-Path $packageDir) {
    if ($Force) {
        Write-Warning "Force flag — removing existing: $packageDir"
        Remove-Item $packageDir -Recurse -Force
    } else {
        Write-Host "[New-PSADTPackage] Package already exists: $packageDir (use -Force to overwrite)" -ForegroundColor Yellow
        return $packageDir
    }
}
#endregion

#region ── Create PSADT Standard Folder Structure ────────────────────────────────
$null = New-Item -Path "$packageDir\Files"          -ItemType Directory -Force
$null = New-Item -Path "$packageDir\SupportFiles"   -ItemType Directory -Force
$null = New-Item -Path "$packageDir\AppDeployToolkit" -ItemType Directory -Force
#endregion

#region ── Install PSAppDeployToolkit and Copy Toolkit Files ─────────────────────
function Get-PSADTToolkitPath {
    $module = Get-Module -ListAvailable -Name 'PSAppDeployToolkit' |
        Sort-Object Version -Descending | Select-Object -First 1
    if (-not $module) {
        Write-Host "  [Bootstrap] Installing PSAppDeployToolkit..." -ForegroundColor Cyan
        Install-Module -Name 'PSAppDeployToolkit' -Scope CurrentUser -Force -AllowClobber
        $module = Get-Module -ListAvailable -Name 'PSAppDeployToolkit' |
            Sort-Object Version -Descending | Select-Object -First 1
    }
    return $module.ModuleBase
}

$toolkitBase   = Get-PSADTToolkitPath
$toolkitAssets = Join-Path $toolkitBase 'AppDeployToolkit'
if (Test-Path $toolkitAssets) {
    Copy-Item -Path "$toolkitAssets\*" -Destination "$packageDir\AppDeployToolkit\" -Recurse -Force
}

# Inject org logo
$logoSource = Join-Path (Split-Path $PSScriptRoot -Parent) $branding.logoPath
if (Test-Path $logoSource) {
    Copy-Item -Path $logoSource -Destination (Join-Path "$packageDir\AppDeployToolkit" 'AppDeployToolkitLogo.png') -Force
    Write-Host "  [Branding] Org logo injected." -ForegroundColor Green
}
#endregion

#region ── Determine Installer Filename ──────────────────────────────────────────
$installerFileName = if ($AppInfo.URI -match '[^/\\]+\.(msi|exe|msix|msp)$') {
    $Matches[0]
} else {
    "$($pathInfo.AppFolder)_$versionFolder.$($AppInfo.InstallType.ToLower())"
}
#endregion

#region ── MSI Introspection via Get-MsiInformation ──────────────────────────────
$msiProductCode  = if ($AppInfo.PSObject.Properties.Name -contains 'ProductCode') { $AppInfo.ProductCode } else { '' }
$enrichedVendor  = $AppInfo.Vendor
$enrichedVersion = $AppInfo.Version

if ($AppInfo.InstallType -eq 'MSI' -and $AppInfo.URI -and $AppInfo.URI -ne 'FILE' -and
    (Get-Command 'Get-MsiInformation' -ErrorAction SilentlyContinue)) {
    try {
        $tmpMsi = Join-Path $env:TEMP "$($pathInfo.AppFolder)_inspect.msi"
        Write-Host "  [MSI Inspect] Downloading for metadata extraction..." -ForegroundColor Gray
        Invoke-WebRequest -Uri $AppInfo.URI -OutFile $tmpMsi -UseBasicParsing -ErrorAction Stop

        $msiInfo = Get-MsiInformation -Path $tmpMsi -ErrorAction Stop
        if ($msiInfo) {
            if ($msiInfo.ProductCode) { $msiProductCode  = $msiInfo.ProductCode }
            if ($msiInfo.Manufacturer){ $enrichedVendor  = $msiInfo.Manufacturer }
            if ($msiInfo.ProductVersion){ $enrichedVersion = $msiInfo.ProductVersion }
            Write-Host "  [MSI Inspect] ProductCode : $msiProductCode" -ForegroundColor Green
            Write-Host "  [MSI Inspect] Manufacturer: $enrichedVendor" -ForegroundColor Green
        }
        Remove-Item $tmpMsi -Force -ErrorAction SilentlyContinue
    }
    catch {
        Write-Warning "  [MSI Inspect] Non-fatal: $_"
    }
}
# Re-calculate AppId with enriched vendor (may have changed after MSI inspect)
$appId = Get-PSADTAppId -Vendor $enrichedVendor -AppName $AppInfo.AppName
#endregion

#region ── Render Deploy-Application.ps1 from Template ───────────────────────────
if (-not (Test-Path $TemplatePath)) { throw "Template not found: $TemplatePath" }
$templateContent = Get-Content $TemplatePath -Raw

$tokenMap = @{
    'APP_NAME'         = $AppInfo.AppName
    'APP_VERSION'      = $enrichedVersion
    'APP_VENDOR'       = $enrichedVendor
    'APP_ARCH'         = if ($AppInfo.PSObject.Properties.Name -contains 'Architecture') { $AppInfo.Architecture } else { 'x64' }
    'INSTALL_TYPE'     = $AppInfo.InstallType
    'INSTALLER_FILE'   = $installerFileName
    'SILENT_ARGS'      = $AppInfo.SilentArgs
    'UNINSTALL_ARGS'   = $AppInfo.UninstallArgs
    'INSTALLER_URI'    = $AppInfo.URI
    'INSTALLER_HASH'   = $AppInfo.SHA256
    'PRODUCT_CODE'     = $msiProductCode
    'SCRIPT_DATE'      = (Get-Date -Format 'yyyy-MM-dd')
    'ORG_NAME'         = $branding.orgName
    'SUPPORT_EMAIL'    = $branding.supportEmail
    'HELPDESK_URL'     = $branding.helpdeskUrl
    'HELPDESK_PHONE'   = $branding.helpdeskPhone
    'BANNER_TITLE'     = $branding.bannerTitle
    'FOOTER_TEXT'      = $branding.footerText
    # ── NEW tokens ──────────────────────────────────────────────────────────────
    'APP_ID'           = $appId                   # e.g. 'igorpavlov-7-zip'
    'RELEASE_VERSION'  = $releaseVersion           # e.g. '24.8.0' or '24.8.0-r2'
    'VENDOR_FOLDER'    = $pathInfo.VendorFolder    # e.g. 'igorpavlov'
    'APP_FOLDER'       = $pathInfo.AppFolder       # e.g. '7-zip'
    'VERSION_FOLDER'   = $versionFolder            # e.g. '24.8.0'
    'REVISION'         = $revision                 # e.g. 'r1' or 'r2'
}

$rendered = $templateContent
foreach ($token in $tokenMap.GetEnumerator()) {
    $rendered = $rendered -replace [regex]::Escape("{{$($token.Key)}}"), $token.Value
}

$deployScript = Join-Path $packageDir 'Deploy-Application.ps1'
Set-Content -Path $deployScript -Value $rendered -Encoding UTF8
Write-Host "  [Template] Deploy-Application.ps1 rendered." -ForegroundColor Green
#endregion

#region ── Write package-manifest.json ───────────────────────────────────────────
$manifest = [PSCustomObject]@{
    AppName        = $AppInfo.AppName
    AppId          = $appId
    Vendor         = $enrichedVendor
    Version        = $enrichedVersion
    ReleaseVersion = $releaseVersion
    Revision       = $revision
    ProductCode    = $msiProductCode
    InstallType    = $AppInfo.InstallType
    InstallerFile  = $installerFileName
    InstallerURI   = $AppInfo.URI
    SHA256         = $AppInfo.SHA256
    SilentArgs     = $AppInfo.SilentArgs
    UninstallArgs  = $AppInfo.UninstallArgs
    Description    = $AppInfo.Description
    Source         = $AppInfo.Source
    VendorFolder   = $pathInfo.VendorFolder
    AppFolder      = $pathInfo.AppFolder
    VersionFolder  = $versionFolder
    PackagePath    = $packageDir
    GeneratedOn    = (Get-Date -Format 'o')
    GeneratedBy    = ($env:USERNAME ?? $env:GITHUB_ACTOR ?? 'pipeline')
}

$manifest | ConvertTo-Json -Depth 5 |
    Set-Content -Path (Join-Path $packageDir 'package-manifest.json') -Encoding UTF8
Write-Host "  [Manifest] package-manifest.json written." -ForegroundColor Green
#endregion

Write-Host "[New-PSADTPackage] ✅ Package ready: $packageDir" -ForegroundColor Green
return $packageDir
