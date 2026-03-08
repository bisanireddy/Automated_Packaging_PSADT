<#
.SYNOPSIS
    Collects evidence of an application installation or uninstallation:
    ARP (Add/Remove Programs) entries, shortcuts, and registry keys.
    Used by Test-PSADTPackage.ps1 to capture proof for PR review.

.DESCRIPTION
    Queries three evidence sources:
    1. ARP (Uninstall registry hives) — looks for matching app by ProductCode or DisplayName
    2. Shortcuts — scans Desktop + Start Menu for .lnk files modified after $ScanAfter
    3. Registry — reads PSADT-written keys at HKLM:\SOFTWARE\<OrgName>\<AppName>

.PARAMETER AppName
    Application display name to search for in ARP.

.PARAMETER ProductCode
    MSI ProductCode GUID (if known). Used as primary ARP lookup key.

.PARAMETER ScanAfter
    DateTime — only report shortcuts modified/created after this timestamp.
    Default: 10 minutes ago.

.PARAMETER OrgRegistryRoot
    Registry root for org-specific keys. Default: HKLM:\SOFTWARE\YourOrg

.OUTPUTS
    PSCustomObject with: ARPEntries[], Shortcuts[], RegistryKeys[], Timestamp

.EXAMPLE
    $evidence = Get-InstallEvidence -AppName '7-Zip' -ProductCode '{23170F69-40C1-2702-2408-000001000000}'
    $evidence | ConvertTo-Json -Depth 5
#>
function Get-InstallEvidence {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$AppName,

        [Parameter(Mandatory = $false)]
        [string]$ProductCode = '',

        [Parameter(Mandatory = $false)]
        [datetime]$ScanAfter = (Get-Date).AddMinutes(-10),

        [Parameter(Mandatory = $false)]
        [string]$OrgRegistryRoot = 'HKLM:\SOFTWARE\PSADTPipeline'
    )

    $result = [PSCustomObject]@{
        Timestamp    = (Get-Date -Format 'o')
        AppName      = $AppName
        ProductCode  = $ProductCode
        ARPEntries   = @()
        Shortcuts    = @()
        RegistryKeys = @()
    }

    #region ── ARP Scan ─────────────────────────────────────────────────────────
    $arpPaths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    $arpEntries = @()
    foreach ($path in $arpPaths) {
        try {
            $entries = Get-ItemProperty -Path $path -ErrorAction SilentlyContinue |
                Where-Object {
                    ($ProductCode -and $_.PSChildName -eq $ProductCode) -or
                    ($_.DisplayName -and $_.DisplayName -like "*$AppName*")
                } |
                ForEach-Object {
                    [PSCustomObject]@{
                        DisplayName    = $_.DisplayName
                        DisplayVersion = $_.DisplayVersion
                        Publisher      = $_.Publisher
                        InstallDate    = $_.InstallDate
                        UninstallString= $_.UninstallString
                        ProductCode    = $_.PSChildName
                        InstallLocation= $_.InstallLocation
                        RegistryPath   = $_.PSPath
                    }
                }
            if ($entries) { $arpEntries += $entries }
        }
        catch { <# hive may not be accessible — skip #> }
    }
    $result.ARPEntries = $arpEntries
    Write-Host "  [Evidence] ARP entries found: $($arpEntries.Count)" -ForegroundColor $(if ($arpEntries.Count -gt 0) { 'Green' } else { 'Yellow' })
    #endregion

    #region ── Shortcut Scan ─────────────────────────────────────────────────────
    $shortcutRoots = @(
        [System.Environment]::GetFolderPath('Desktop'),
        [System.Environment]::GetFolderPath('CommonDesktopDirectory'),
        [System.Environment]::GetFolderPath('StartMenu'),
        [System.Environment]::GetFolderPath('CommonStartMenu'),
        [System.Environment]::GetFolderPath('Programs'),
        [System.Environment]::GetFolderPath('CommonPrograms')
    ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique

    $shortcuts = @()
    foreach ($root in $shortcutRoots) {
        try {
            $lnkFiles = Get-ChildItem -Path $root -Recurse -Filter '*.lnk' -ErrorAction SilentlyContinue |
                Where-Object {
                    $_.LastWriteTime -ge $ScanAfter -or
                    $_.CreationTime  -ge $ScanAfter -or
                    $_.Name -like "*$AppName*"
                }

            foreach ($lnk in $lnkFiles) {
                # Resolve shortcut target
                try {
                    $shell  = New-Object -ComObject WScript.Shell
                    $sc     = $shell.CreateShortcut($lnk.FullName)
                    $target = $sc.TargetPath
                }
                catch { $target = 'Unknown' }

                $shortcuts += [PSCustomObject]@{
                    Name         = $lnk.Name
                    Path         = $lnk.FullName
                    Target       = $target
                    CreatedTime  = $lnk.CreationTime.ToString('o')
                    ModifiedTime = $lnk.LastWriteTime.ToString('o')
                }
            }
        }
        catch { <# Skip unreadable directories #> }
    }
    $result.Shortcuts = $shortcuts
    Write-Host "  [Evidence] Shortcuts found: $($shortcuts.Count)" -ForegroundColor $(if ($shortcuts.Count -gt 0) { 'Green' } else { 'Yellow' })
    #endregion

    #region ── Registry Key Scan ──────────────────────────────────────────────────
    $regKeys = @()

    # Check app-specific registry paths
    $appRegPaths = @(
        "$OrgRegistryRoot\$AppName",
        "HKLM:\SOFTWARE\$AppName",
        "HKCU:\SOFTWARE\$AppName"
    )

    foreach ($regPath in $appRegPaths) {
        if (Test-Path $regPath) {
            try {
                $props = Get-ItemProperty -Path $regPath -ErrorAction Stop
                $props.PSObject.Properties |
                    Where-Object { $_.Name -notlike 'PS*' } |
                    ForEach-Object {
                        $regKeys += [PSCustomObject]@{
                            RegistryPath = $regPath
                            Name         = $_.Name
                            Value        = $_.Value
                        }
                    }
            }
            catch { }
        }
    }
    $result.RegistryKeys = $regKeys
    Write-Host "  [Evidence] Registry keys found: $($regKeys.Count)" -ForegroundColor $(if ($regKeys.Count -gt 0) { 'Green' } else { 'Gray' })
    #endregion

    return $result
}
