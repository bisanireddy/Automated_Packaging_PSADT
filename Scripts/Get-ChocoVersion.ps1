<#
.SYNOPSIS
    Uses Chocolatey CLI to find the latest version of an application.
    This is the 4th version source (after Evergreen, NeverGreen, GitHub Releases).
    Chocolatey is used for VERSION DETECTION ONLY — not for packaging or publishing.

.DESCRIPTION
    Queries the Chocolatey community feed for the latest version of an app.
    Falls back gracefully if Chocolatey CLI is not installed.

.PARAMETER AppId
    The Chocolatey package ID (e.g. '7zip', 'googlechrome').

.OUTPUTS
    PSCustomObject: { Version, URI, Source }
    URI may be empty — Chocolatey doesn't always expose download URLs publicly.

.EXAMPLE
    Get-ChocoVersion -AppId '7zip'
    Get-ChocoVersion -AppId 'notepadplusplus'
#>
function Get-ChocoVersion {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$AppId
    )

    # Ensure Chocolatey CLI is available
    if (-not (Get-Command 'choco' -ErrorAction SilentlyContinue)) {
        Write-Verbose "Chocolatey CLI (choco) not found. Install from https://chocolatey.org/install"
        return $null
    }

    try {
        # choco search --exact --limit-output returns: id|version
        $raw = choco search $AppId --exact --limit-output 2>$null | Select-Object -First 1
        if (-not $raw) { return $null }

        $parts = $raw -split '\|'
        if ($parts.Count -lt 2) { return $null }

        $version = $parts[1].Trim()
        if (-not $version) { return $null }

        return [PSCustomObject]@{
            Version = $version
            URI     = ''          # Chocolatey feed doesn't expose direct download URLs
            Source  = 'Chocolatey'
        }
    }
    catch {
        Write-Warning "Get-ChocoVersion failed for '$AppId': $_"
        return $null
    }
}
