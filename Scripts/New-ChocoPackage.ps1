<#
.SYNOPSIS
    Creates a Chocolatey .nupkg wrapping a PSADT package.

.DESCRIPTION
    Given a package folder produced by New-PSADTPackage.ps1:
    1. Reads package-manifest.json for metadata
    2. Generates a .nuspec file
    3. Creates chocolateyInstall.ps1 / chocolateyUninstall.ps1
    4. Runs 'choco pack' to produce the .nupkg

.PARAMETER PackagePath
    Path to versioned package folder (e.g., Apps/7-Zip/24.08.0/)

.PARAMETER OutputPath
    Where to write the .nupkg. Defaults to repo root dist/

.PARAMETER ChocoInstallTemplate
    Path to chocolateyInstall.ps1.tmpl

.OUTPUTS
    Path to the produced .nupkg file.

.EXAMPLE
    .\Scripts\New-ChocoPackage.ps1 -PackagePath '.\Apps\7-Zip\24.08.0'
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [String]$PackagePath,

    [Parameter(Mandatory = $false)]
    [String]$OutputPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'dist'),

    [Parameter(Mandatory = $false)]
    [String]$ChocoInstallTemplate = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Templates\chocolateyInstall.ps1.tmpl')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region --- Validate ---
if (-not (Test-Path $PackagePath)) { throw "Package path not found: $PackagePath" }
$manifestPath = Join-Path $PackagePath 'package-manifest.json'
if (-not (Test-Path $manifestPath)) { throw "package-manifest.json not found in: $PackagePath" }

$manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json

# Verify choco is installed
if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
    Write-Host "[Bootstrap] Installing Chocolatey CLI..." -ForegroundColor Cyan
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [System.Net.ServicePointManager]::SecurityProtocol = 'Tls12'
    Invoke-Expression ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
}
#endregion

#region --- Create Chocolatey tool folder structure ---
$chocoToolsDir = Join-Path $PackagePath 'tools'
$null = New-Item -Path $chocoToolsDir -ItemType Directory -Force

# Copy entire PSADT package into tools so choco can call it
$psadtFiles = @('Deploy-Application.ps1', 'AppDeployToolkit', 'Files', 'SupportFiles')
foreach ($item in $psadtFiles) {
    $src = Join-Path $PackagePath $item
    if (Test-Path $src) {
        Copy-Item -Path $src -Destination $chocoToolsDir -Recurse -Force
    }
}
#endregion

#region --- Render chocolateyInstall.ps1 from template ---
$tmplContent = Get-Content $ChocoInstallTemplate -Raw

$tokenMap = @{
    'APP_NAME'    = $manifest.AppName
    'APP_VERSION' = $manifest.Version
    'APP_VENDOR'  = $manifest.Vendor
    'CHOCO_ID'    = $manifest.ChocoId
    'SCRIPT_DATE' = (Get-Date -Format 'yyyy-MM-dd')
}

$rendered = $tmplContent
foreach ($token in $tokenMap.GetEnumerator()) {
    $rendered = $rendered -replace [regex]::Escape("{{$($token.Key)}}"), $token.Value
}
Set-Content -Path (Join-Path $chocoToolsDir 'chocolateyInstall.ps1') -Value $rendered -Encoding UTF8

# Uninstall script
$uninstallContent = @"
# chocolateyUninstall.ps1 - Auto-generated
`$ErrorActionPreference = 'Stop'
`$scriptDir = Split-Path -Parent `$MyInvocation.MyCommand.Definition
`$psadtScript = Join-Path `$scriptDir 'Deploy-Application.ps1'
Start-Process -FilePath 'powershell.exe' ``
    -ArgumentList @('-ExecutionPolicy','Bypass','-File',`"`$psadtScript`"','-DeploymentType','Uninstall','-DeployMode','Silent') ``
    -Wait -NoNewWindow
"@
Set-Content -Path (Join-Path $chocoToolsDir 'chocolateyUninstall.ps1') -Value $uninstallContent -Encoding UTF8
#endregion

#region --- Generate .nuspec ---
# Sanitize version for NuGet SemVer compatibility
$nugetVersion = $manifest.Version -replace '[^0-9.]', '' -replace '\.{2,}', '.'
if (-not $nugetVersion) { $nugetVersion = $manifest.Version }

$nuspecContent = @"
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd">
  <metadata>
    <id>$($manifest.ChocoId)</id>
    <version>$nugetVersion</version>
    <title>$($manifest.AppName)</title>
    <authors>$($manifest.Vendor)</authors>
    <owners>IT Packaging Team</owners>
    <description>$($manifest.Description)

Package created by Automated PSADT Packaging Pipeline.
Installer source: $($manifest.InstallerUri)</description>
    <tags>$($manifest.AppName.ToLower() -replace ' ','-') psadt automated</tags>
    <releaseNotes>Automated package for version $($manifest.Version). Source: $($manifest.Source)</releaseNotes>
    <requireLicenseAcceptance>false</requireLicenseAcceptance>
    <packageSourceUrl>https://github.com/$env:GITHUB_REPOSITORY</packageSourceUrl>
  </metadata>
  <files>
    <file src="tools\**" target="tools" />
  </files>
</package>
"@

$nuspecPath = Join-Path $PackagePath "$($manifest.ChocoId).nuspec"
Set-Content -Path $nuspecPath -Value $nuspecContent -Encoding UTF8
Write-Host "[New-ChocoPackage] .nuspec written: $nuspecPath" -ForegroundColor Green
#endregion

#region --- Run choco pack ---
$null = New-Item -Path $OutputPath -ItemType Directory -Force

$packArgs = @('pack', $nuspecPath, '--outputdirectory', $OutputPath, '--version', $nugetVersion)
Write-Host "[New-ChocoPackage] Running: choco $($packArgs -join ' ')" -ForegroundColor Cyan
choco @packArgs

$nupkgPath = Get-ChildItem -Path $OutputPath -Filter "$($manifest.ChocoId).$nugetVersion.nupkg" |
    Select-Object -ExpandProperty FullName -First 1

if (-not $nupkgPath) {
    throw "choco pack succeeded but .nupkg not found in $OutputPath"
}

Write-Host "[New-ChocoPackage] Package built: $nupkgPath" -ForegroundColor Green
return $nupkgPath
#endregion
