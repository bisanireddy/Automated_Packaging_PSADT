# au_extensions.psm1
# Central module that exports all pipeline utility functions.
# Source scripts are dot-sourced from the same Scripts/ directory.
# Original structure from: https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/au_extensions.psm1

$funcs = @(
  'Get-GitHubRelease'
  'Get-MsiInformation'
  'Update-OnETagChanged'
  'Get-ChocoVersion'           # 4th version source (detection only, no publishing)
  'Get-InstallEvidence'        # ARP + shortcuts + registry evidence collector
  'Invoke-ScreenCapture'       # Windows screenshot utility for PR evidence
  # Folder naming utilities (from ConvertTo-PSADTFolderName.ps1)
  'ConvertTo-VendorFolder'     # Strip corp suffixes, lowercase
  'ConvertTo-AppFolder'        # Strip special chars + version words, lowercase
  'ConvertTo-VersionFolder'    # Numeric-only, max 4 segments
  'Get-PSADTPackagePath'       # Canonical path builder + R2/R3 revision detection
  'Get-PSADTAppId'             # Stable vendor-appname identifier
)

$funcs | ForEach-Object {
  $scriptPath = "$PSScriptRoot\$_.ps1"
  if (Test-Path $scriptPath) {
    . $scriptPath
    if (Get-Command $_ -ErrorAction SilentlyContinue) {
      Export-ModuleMember -Function $_
    }
  }
  else {
    Write-Warning "au_extensions: Script not found for function '$_' at $scriptPath"
  }
}
