<#
.SYNOPSIS
    Downloads a zipped installer from Azure Blob Storage, extracts it,
    and places installer content into a PSADT package Files/ folder.

.DESCRIPTION
    Enterprise alternative to Evergreen/NeverGreen sourcing.

    Convention:
      Azure Blob path: packages/<AppName>/<Version>/installer.zip
      The zip must contain the installer file (MSI/EXE/MSIX) at its root.

    Authentication:
      Uses Az.Storage module. Credentials are resolved in this order:
      1. SAS Token  (-SasToken param or AZURE_BLOB_SAS_TOKEN env var)
      2. Storage Account Key (-StorageKey param or AZURE_STORAGE_KEY env var)
      3. Managed Identity (when running in Azure or GitHub Actions with OIDC)
      4. Azure CLI login (az login)

.PARAMETER AppName
    The application name — must match the folder name in Azure Blob Storage.

.PARAMETER Version
    The version to download. If omitted, lists all available versions.

.PARAMETER StorageAccountName
    Azure Storage Account name. Default: env var AZURE_STORAGE_ACCOUNT.

.PARAMETER ContainerName
    Blob container name. Default: 'psadt-packages'.

.PARAMETER SasToken
    SAS Token with read access. Default: env var AZURE_BLOB_SAS_TOKEN.

.PARAMETER StorageKey
    Storage Account Key. Default: env var AZURE_STORAGE_KEY.

.PARAMETER OutputFolder
    Where to extract installer content. Default: Apps/<AppName>/<Version>/Files/

.PARAMETER PackageRootPath
    Root path for Apps/ folder. Default: repo root Apps/

.OUTPUTS
    Path to the extracted installer file.

.EXAMPLE
    .\Scripts\Get-AzureBlobInstaller.ps1 -AppName '7-Zip' -Version '24.08.0'
    .\Scripts\Get-AzureBlobInstaller.ps1 -AppName '7-Zip' -Version '24.08.0' -SasToken 'sv=2021...'
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$AppName,

    [Parameter(Mandatory = $true)]
    [string]$Version,

    [Parameter(Mandatory = $false)]
    [string]$StorageAccountName = $env:AZURE_STORAGE_ACCOUNT,

    [Parameter(Mandatory = $false)]
    [string]$ContainerName = 'psadt-packages',

    [Parameter(Mandatory = $false)]
    [string]$SasToken = $env:AZURE_BLOB_SAS_TOKEN,

    [Parameter(Mandatory = $false)]
    [string]$StorageKey = $env:AZURE_STORAGE_KEY,

    [Parameter(Mandatory = $false)]
    [string]$PackageRootPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Apps'),

    [Parameter(Mandatory = $false)]
    [string]$OutputFolder
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Validate inputs ---
if (-not $StorageAccountName) {
    throw "Storage account name is required. Set AZURE_STORAGE_ACCOUNT env var or pass -StorageAccountName."
}
#endregion

#region --- Module Bootstrap ---
if (-not (Get-Module -ListAvailable -Name 'Az.Storage')) {
    Write-Host "  [Bootstrap] Installing Az.Storage module..." -ForegroundColor Cyan
    Install-Module -Name 'Az.Storage' -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
}
Import-Module -Name 'Az.Storage' -Force
#endregion

#region --- Connect to Azure Blob Storage ---
Write-Host "[Get-AzureBlobInstaller] Connecting to storage account: $StorageAccountName" -ForegroundColor Cyan

$ctxParams = @{ StorageAccountName = $StorageAccountName }

if ($SasToken) {
    Write-Host "  [Auth] Using SAS Token" -ForegroundColor Gray
    $ctxParams['SasToken'] = $SasToken
}
elseif ($StorageKey) {
    Write-Host "  [Auth] Using Storage Account Key" -ForegroundColor Gray
    $ctxParams['StorageAccountKey'] = $StorageKey
}
else {
    # Try Managed Identity / OIDC (GitHub Actions federated credential)
    Write-Host "  [Auth] Attempting Managed Identity / Azure CLI auth" -ForegroundColor Gray
    try {
        Connect-AzAccount -Identity -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Warning "Managed Identity failed. Trying Az CLI..."
        Connect-AzAccount -ErrorAction Stop | Out-Null
    }
    $ctxParams['UseConnectedAccount'] = $true
}

$storageContext = New-AzStorageContext @ctxParams
#endregion

#region --- Resolve blob path and verify it exists ---
# Convention: packages/<AppName>/<Version>/installer.zip
$safeVersion = $Version -replace '[/\\:*?"<>|]', '_'
$blobPath    = "packages/$AppName/$safeVersion/installer.zip"

Write-Host "  [Blob] Looking for: $ContainerName/$blobPath" -ForegroundColor Gray

$blob = Get-AzStorageBlob -Container $ContainerName -Blob $blobPath -Context $storageContext -ErrorAction SilentlyContinue
if (-not $blob) {
    # Try listing what versions are available
    $prefix   = "packages/$AppName/"
    $available = Get-AzStorageBlob -Container $ContainerName -Prefix $prefix -Context $storageContext |
        ForEach-Object { ($_.Name -split '/')[2] } | Select-Object -Unique | Sort-Object

    $msg = "Blob not found: $blobPath`n"
    if ($available) {
        $msg += "Available versions for '$AppName': $($available -join ', ')"
    } else {
        $msg += "No versions found for '$AppName' under prefix '$prefix'."
    }
    throw $msg
}

Write-Host "  [Blob] Found: $($blob.Name) ($([Math]::Round($blob.Length/1MB, 2)) MB)" -ForegroundColor Green
#endregion

#region --- Prepare output folder ---
if (-not $OutputFolder) {
    $OutputFolder = Join-Path $PackageRootPath "$AppName\$safeVersion\Files"
}
$null = New-Item -Path $OutputFolder -ItemType Directory -Force
Write-Host "  [Extract] Output folder: $OutputFolder" -ForegroundColor Gray
#endregion

#region --- Download zip ---
$tmpZip = Join-Path $env:TEMP "$AppName`_$safeVersion`_installer.zip"
Write-Host "  [Download] Downloading installer.zip from Azure Blob..." -ForegroundColor Cyan

Get-AzStorageBlobContent `
    -Container $ContainerName `
    -Blob $blobPath `
    -Destination $tmpZip `
    -Context $storageContext `
    -Force | Out-Null

$zipSizeKB = [Math]::Round((Get-Item $tmpZip).Length / 1KB, 1)
Write-Host "  [Download] Downloaded: $tmpZip ($zipSizeKB KB)" -ForegroundColor Green
#endregion

#region --- Extract and find installer ---
Write-Host "  [Extract] Extracting installer.zip..." -ForegroundColor Cyan

$extractTemp = Join-Path $env:TEMP "$AppName`_$safeVersion`_extracted"
if (Test-Path $extractTemp) { Remove-Item $extractTemp -Recurse -Force }
Expand-Archive -Path $tmpZip -DestinationPath $extractTemp -Force

# Find the installer file (MSI/EXE/MSIX) in the extracted content
$installerFile = Get-ChildItem -Path $extractTemp -Recurse -File |
    Where-Object { $_.Extension -in @('.msi', '.exe', '.msix', '.msp') } |
    Sort-Object Length -Descending |
    Select-Object -First 1

if (-not $installerFile) {
    throw "No installer file (.msi/.exe/.msix) found in extracted zip at: $extractTemp"
}

Write-Host "  [Extract] Found installer: $($installerFile.Name) ($([Math]::Round($installerFile.Length/1MB,2)) MB)" -ForegroundColor Green

# Copy installer to package Files/ folder
$destPath = Join-Path $OutputFolder $installerFile.Name
Copy-Item -Path $installerFile.FullName -Destination $destPath -Force

# Also copy any supporting files from the zip (config, transforms, etc.)
Get-ChildItem -Path $extractTemp -Recurse -File |
    Where-Object { $_.FullName -ne $installerFile.FullName } |
    ForEach-Object {
        $relPath = $_.FullName.Substring($extractTemp.Length).TrimStart('\','/')
        $dst = Join-Path $OutputFolder $relPath
        $null = New-Item -Path (Split-Path $dst) -ItemType Directory -Force
        Copy-Item -Path $_.FullName -Destination $dst -Force
        Write-Host "  [Support] Copied support file: $relPath" -ForegroundColor Gray
    }
#endregion

#region --- Cleanup temp files ---
Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue
Remove-Item $extractTemp -Recurse -Force -ErrorAction SilentlyContinue
#endregion

#region --- Write blob metadata sidecar ---
$meta = [PSCustomObject]@{
    AppName          = $AppName
    Version          = $Version
    BlobPath         = $blobPath
    StorageAccount   = $StorageAccountName
    Container        = $ContainerName
    InstallerFile    = $installerFile.Name
    InstallerSizeMB  = [Math]::Round($installerFile.Length / 1MB, 2)
    DownloadedOn     = (Get-Date -Format 'o')
}
$meta | ConvertTo-Json -Depth 3 |
    Set-Content -Path (Join-Path $OutputFolder 'blob-source.json') -Encoding UTF8
#endregion

Write-Host "[Get-AzureBlobInstaller] ✅ Installer ready at: $destPath" -ForegroundColor Green
return $destPath
