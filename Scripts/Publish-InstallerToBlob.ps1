<#
.SYNOPSIS
    Uploads an installer file to Azure Blob Storage as a versioned zip package.
    Run this BEFORE raising a PR for a new app version.

.DESCRIPTION
    Packaging engineers use this script to upload installer files to the Azure Blob
    Storage repository. The script:
      1. Validates the installer file
      2. Zips the installer (and any support files) into installer.zip
      3. Uploads to: packages/<AppName>/<Version>/installer.zip
      4. Prints the blob path to add to apps.json

    Authentication supports:
      - SAS Token (easiest for local use)
      - Storage Account Key
      - Azure CLI (az login)

.PARAMETER AppName
    Application name (must match apps.json entry and Apps/ folder name).

.PARAMETER Version
    Application version string (e.g. '24.08.0').

.PARAMETER InstallerPath
    Path to the installer file (.msi, .exe, .msix).

.PARAMETER SupportFiles
    Optional: additional files to include in the zip (transforms, config, license).

.PARAMETER StorageAccountName
    Azure Storage Account name. Default: AZURE_STORAGE_ACCOUNT env var.

.PARAMETER ContainerName
    Blob container name. Default: 'psadt-packages'.

.PARAMETER SasToken
    SAS Token with write access (racwd permissions on container).
    Default: AZURE_BLOB_SAS_TOKEN env var.

.EXAMPLE
    # Upload 7-Zip MSI with a SAS token
    .\Scripts\Publish-InstallerToBlob.ps1 `
        -AppName '7-Zip' `
        -Version '24.08.0' `
        -InstallerPath 'C:\Downloads\7z2408-x64.msi'

    # Upload with support files (e.g. MST transform)
    .\Scripts\Publish-InstallerToBlob.ps1 `
        -AppName 'OfficeApp' `
        -Version '2.0.1' `
        -InstallerPath 'C:\Downloads\setup.msi' `
        -SupportFiles @('C:\Downloads\corp-settings.mst','C:\Downloads\config.xml')
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$AppName,

    [Parameter(Mandatory = $true)]
    [string]$Version,

    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path $_ -PathType Leaf })]
    [string]$InstallerPath,

    [Parameter(Mandatory = $false)]
    [string[]]$SupportFiles = @(),

    [Parameter(Mandatory = $false)]
    [string]$StorageAccountName = $env:AZURE_STORAGE_ACCOUNT,

    [Parameter(Mandatory = $false)]
    [string]$ContainerName = 'psadt-packages',

    [Parameter(Mandatory = $false)]
    [string]$SasToken = $env:AZURE_BLOB_SAS_TOKEN
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Validate ---
if (-not $StorageAccountName) {
    throw "Set AZURE_STORAGE_ACCOUNT env var or pass -StorageAccountName."
}

$installerItem = Get-Item $InstallerPath
$ext = $installerItem.Extension.ToLower()
if ($ext -notin @('.msi', '.exe', '.msix', '.msp')) {
    throw "Unsupported installer type: $ext. Must be .msi, .exe, .msix, or .msp."
}

Write-Host "[Publish-InstallerToBlob] Packaging: $($installerItem.Name)" -ForegroundColor Cyan
Write-Host "  App     : $AppName  v$Version"
Write-Host "  Size    : $([Math]::Round($installerItem.Length/1MB, 2)) MB"
#endregion

#region --- Bootstrap Az.Storage ---
if (-not (Get-Module -ListAvailable -Name 'Az.Storage')) {
    Write-Host "  [Bootstrap] Installing Az.Storage..." -ForegroundColor Cyan
    Install-Module -Name 'Az.Storage' -Scope CurrentUser -Force -AllowClobber
}
Import-Module -Name 'Az.Storage' -Force
#endregion

#region --- Connect ---
$ctxParams = @{ StorageAccountName = $StorageAccountName }
if ($SasToken) {
    Write-Host "  [Auth] SAS Token" -ForegroundColor Gray
    $ctxParams['SasToken'] = $SasToken
} else {
    Write-Host "  [Auth] Azure CLI / Managed Identity" -ForegroundColor Gray
    try { Connect-AzAccount -Identity -ErrorAction Stop | Out-Null }
    catch { Connect-AzAccount -ErrorAction Stop | Out-Null }
    $ctxParams['UseConnectedAccount'] = $true
}
$ctx = New-AzStorageContext @ctxParams
#endregion

#region --- Create zip ---
$tmpDir = Join-Path $env:TEMP "BlobUpload_${AppName}_${Version}"
$null   = New-Item -Path $tmpDir -ItemType Directory -Force

# Copy installer
Copy-Item -Path $InstallerPath -Destination $tmpDir

# Copy support files
foreach ($sf in $SupportFiles) {
    if (Test-Path $sf) {
        Copy-Item -Path $sf -Destination $tmpDir
        Write-Host "  [Pack] Added support file: $(Split-Path $sf -Leaf)" -ForegroundColor Gray
    } else {
        Write-Warning "Support file not found, skipping: $sf"
    }
}

$safeVersion = $Version -replace '[/\\:*?"<>|]', '_'
$zipPath = Join-Path $env:TEMP "${AppName}_${safeVersion}_installer.zip"
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

Compress-Archive -Path "$tmpDir\*" -DestinationPath $zipPath -CompressionLevel Optimal
$zipSizeMB = [Math]::Round((Get-Item $zipPath).Length / 1MB, 2)
Write-Host "  [Zip] Created: $zipPath ($zipSizeMB MB)" -ForegroundColor Green
#endregion

#region --- Ensure container exists ---
$container = Get-AzStorageContainer -Name $ContainerName -Context $ctx -ErrorAction SilentlyContinue
if (-not $container) {
    Write-Host "  [Container] Creating container: $ContainerName" -ForegroundColor Yellow
    New-AzStorageContainer -Name $ContainerName -Context $ctx -Permission Off | Out-Null
}
#endregion

#region --- Upload to blob ---
$blobPath = "packages/$AppName/$safeVersion/installer.zip"
Write-Host "  [Upload] Uploading to: $ContainerName/$blobPath" -ForegroundColor Cyan

Set-AzStorageBlobContent `
    -Container $ContainerName `
    -Blob $blobPath `
    -File $zipPath `
    -Context $ctx `
    -Properties @{ ContentType = 'application/zip' } `
    -Force | Out-Null

Write-Host "  [Upload] ✅ Upload complete!" -ForegroundColor Green
#endregion

#region --- Write metadata blob ---
$meta = @{
    AppName       = $AppName
    Version       = $Version
    InstallerFile = $installerItem.Name
    InstallerSize = $installerItem.Length
    SupportFiles  = $SupportFiles | ForEach-Object { Split-Path $_ -Leaf }
    UploadedBy    = $env:USERNAME
    UploadedOn    = (Get-Date -Format 'o')
} | ConvertTo-Json -Depth 3

$metaTmp = Join-Path $env:TEMP 'blob-metadata.json'
Set-Content -Path $metaTmp -Value $meta -Encoding UTF8
Set-AzStorageBlobContent `
    -Container $ContainerName `
    -Blob "packages/$AppName/$safeVersion/metadata.json" `
    -File $metaTmp `
    -Context $ctx `
    -Properties @{ ContentType = 'application/json' } `
    -Force | Out-Null
#endregion

#region --- Cleanup ---
Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
Remove-Item $metaTmp -Force -ErrorAction SilentlyContinue
#endregion

Write-Host "`n[Publish-InstallerToBlob] ✅ Done!" -ForegroundColor Green
Write-Host ""
Write-Host "  Blob path   : $blobPath" -ForegroundColor White
Write-Host "  Container   : $ContainerName" -ForegroundColor White
Write-Host "  Account     : $StorageAccountName" -ForegroundColor White
Write-Host ""
Write-Host "Next steps:" -ForegroundColor Yellow
Write-Host "  1. Ensure apps.json has an entry for '$AppName'" -ForegroundColor White
Write-Host "  2. Run Get-AppVersions.ps1 or set version manually" -ForegroundColor White
Write-Host "  3. Raise a PR — validate-pr.yml will download & test automatically" -ForegroundColor White
