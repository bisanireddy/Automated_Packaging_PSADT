<#
.SYNOPSIS
    Takes a full-screen screenshot and saves it as a PNG file.
    Works headlessly on GitHub Actions Windows runners (windows-latest).

.DESCRIPTION
    Uses System.Windows.Forms.Screen + System.Drawing.Graphics to capture
    the primary screen. Designed to run without a logged-in desktop session
    by using the virtual desktop / GDI+ rendering pipeline available on
    Windows GitHub-hosted runners.

.PARAMETER OutputPath
    Full path to save the PNG (including filename + .png extension).

.PARAMETER Label
    Optional label to embed in the filename prefix.

.OUTPUTS
    Path to the saved PNG file.

.EXAMPLE
    Invoke-ScreenCapture -OutputPath 'C:\TestResults\after-install.png'
    Invoke-ScreenCapture -OutputPath 'C:\TestResults\screenshot.png' -Label 'PostInstall'
#>
function Invoke-ScreenCapture {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [Parameter(Mandatory = $false)]
        [string]$Label = ''
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    try {
        $screen  = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap  = New-Object System.Drawing.Bitmap($screen.Width, $screen.Height)
        $graphic = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphic.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)

        # Ensure output directory exists
        $dir = Split-Path $OutputPath -Parent
        if ($dir -and -not (Test-Path $dir)) {
            $null = New-Item -Path $dir -ItemType Directory -Force
        }

        $bitmap.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
        Write-Host "  [Screenshot] Saved: $OutputPath ($($screen.Width)x$($screen.Height))" -ForegroundColor Cyan
        return $OutputPath
    }
    catch {
        Write-Warning "Invoke-ScreenCapture failed: $_"
        return $null
    }
    finally {
        if ($null -ne $graphic) { $graphic.Dispose() }
        if ($null -ne $bitmap)  { $bitmap.Dispose() }
    }
}
