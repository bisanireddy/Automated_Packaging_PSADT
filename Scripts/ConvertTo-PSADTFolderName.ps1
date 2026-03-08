<#
.SYNOPSIS
    Converts arbitrary strings into safe, lowercase PSADT folder name segments.
    Used to build the canonical path: Apps/<vendor>/<appname>/<version>/

.DESCRIPTION
    Three sanitization functions:
      ConvertTo-VendorFolder  — vendor/publisher name (strips corp suffixes, spaces, special chars)
      ConvertTo-AppFolder     — application name (strips special chars and spaces)
      ConvertTo-VersionFolder — version string (numeric only, max 4 segments like 1.2.3.4)

    All three output lowercase strings safe for use as folder names.

.EXAMPLE
    ConvertTo-VendorFolder  'Igor Pavlov'             → 'igorpavlov'
    ConvertTo-VendorFolder  'Google LLC'              → 'google'
    ConvertTo-VendorFolder  'Microsoft Corporation'   → 'microsoft'
    ConvertTo-VendorFolder  '7-Zip (Igor Pavlov)'     → '7-zip'   (parenthetical removed)

    ConvertTo-AppFolder     '7-Zip 24.x (x64)'       → '7-zip'
    ConvertTo-AppFolder     'Google Chrome'           → 'googlechrome'
    ConvertTo-AppFolder     'Microsoft Visual C++'    → 'microsoftvisualc'

    ConvertTo-VersionFolder '24.08.0'                 → '24.8.0'
    ConvertTo-VersionFolder 'v1.2.3.4.5.6'           → '1.2.3.4'
    ConvertTo-VersionFolder '2024.0-beta3'            → '2024.0'
    ConvertTo-VersionFolder '124.0.6367.82'           → '124.0.6367.82'

    Get-PSADTPackagePath -Vendor 'Google LLC' -AppName 'Chrome' -Version '124.0.6367.82'
    → 'Apps\google\chrome\124.0.6367.82'
#>

# ── Corporate/legal suffixes to strip from vendor names ────────────────────────
$script:CorpSuffixes = @(
    'corporation', 'corp', 'incorporated', 'inc', 'limited', 'ltd', 'llc', 'llp',
    'pty', 'pty ltd', 'pvt ltd', 'pvt', 'co', 'co ltd', 'gmbh', 'ag', 'bv', 'sa',
    'plc', 'srl', 'sprl', 'sas', 'kk', 'k k', 'holdings', 'group', 'technologies',
    'technology', 'tech', 'software', 'solutions', 'systems', 'services', 'global',
    'international', 'enterprises', 'labs', 'laboratory', 'laboratories'
)

function ConvertTo-VendorFolder {
    <#
    .SYNOPSIS Sanitizes a vendor/publisher name into a safe lowercase folder segment.
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory=$true)][string]$Name)

    if (-not $Name -or $Name.Trim() -eq '') { return 'unknown' }

    $s = $Name.Trim()

    # Remove parenthetical sections like "(Igor Pavlov)" or "(c) 2024"
    $s = $s -replace '\(.*?\)', ''

    # Remove common punctuation and special characters (keep letters, numbers, spaces, hyphens)
    $s = $s -replace '[^a-zA-Z0-9 \-]', ' '

    # Strip corporate suffixes (word-boundary aware, case-insensitive)
    foreach ($suffix in $script:CorpSuffixes) {
        $s = $s -replace "(?i)\b$([regex]::Escape($suffix))\.?\s*$", ''
        $s = $s -replace "(?i)\b$([regex]::Escape($suffix))\.?\s*\b", ' '
    }

    # Collapse multiple spaces
    $s = $s -replace '\s+', ' '
    $s = $s.Trim()

    # Remove all remaining spaces and convert to lowercase
    $s = $s -replace '\s+', ''
    $s = $s.ToLower()

    # Remove leading/trailing hyphens
    $s = $s.Trim('-')

    if (-not $s) { return 'unknown' }
    return $s
}

function ConvertTo-AppFolder {
    <#
    .SYNOPSIS Sanitizes an application name into a safe lowercase folder segment.
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory=$true)][string]$Name)

    if (-not $Name -or $Name.Trim() -eq '') { return 'unknown' }

    $s = $Name.Trim()

    # Remove parenthetical sections like "(x64)" or "(Enterprise)"
    $s = $s -replace '\(.*?\)', ''

    # Remove words that are purely version-like: v24, 24.x, x64, amd64, arm64, etc.
    $s = $s -replace '\bv?\d+[\.\d]*\w*\b', ''
    $s = $s -replace '\b(x86|x64|amd64|arm64|arm|32bit|64bit|32-bit|64-bit)\b', ''

    # Keep only letters, numbers, spaces, hyphens
    $s = $s -replace '[^a-zA-Z0-9\s\-]', ''

    # Collapse spaces
    $s = $s -replace '\s+', ' '
    $s = $s.Trim()

    # Remove spaces entirely and lowercase
    $s = $s -replace '\s+', ''
    $s = $s.ToLower()
    $s = $s.Trim('-')

    if (-not $s) { return 'unknown' }
    return $s
}

function ConvertTo-VersionFolder {
    <#
    .SYNOPSIS
        Converts a version string to a numeric-only folder name (max 4 segments).
        e.g. '24.08.0-beta3' → '24.8.0'  |  'v1.2.3.4.5' → '1.2.3.4'
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory=$true)][string]$Version)

    if (-not $Version -or $Version.Trim() -eq '') { return '0.0' }

    $s = $Version.Trim()

    # Strip leading 'v' or 'V'
    $s = $s -replace '^[vV]', ''

    # Extract only the numeric+dot prefix (stop at first non-numeric, non-dot)
    if ($s -match '^([\d\.]+)') {
        $s = $Matches[1].TrimEnd('.')
    } else {
        return '0.0'
    }

    # Split into segments, take max 4, cast each to int to remove leading zeros, rejoin
    $segments = ($s -split '\.') |
        Where-Object { $_ -match '^\d+$' } |
        Select-Object -First 4 |
        ForEach-Object { [int]$_ }

    if ($segments.Count -eq 0) { return '0.0' }

    return ($segments -join '.')
}

function Get-PSADTPackagePath {
    <#
    .SYNOPSIS
        Returns the canonical PSADT package path for a given app.
        Also determines the next available revision (R2, R3, ...) if the base version exists.

    .OUTPUTS
        PSCustomObject: { VendorFolder, AppFolder, VersionFolder, Revision, PackagePath, AlreadyExists }
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]  [string]$Vendor,
        [Parameter(Mandatory=$true)]  [string]$AppName,
        [Parameter(Mandatory=$true)]  [string]$Version,
        [Parameter(Mandatory=$false)] [string]$AppsRoot = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Apps')
    )

    $vendorFolder  = ConvertTo-VendorFolder  -Name $Vendor
    $appFolder     = ConvertTo-AppFolder     -Name $AppName
    $versionFolder = ConvertTo-VersionFolder -Version $Version

    # Determine revision — check if base version already exists
    $basePath = Join-Path $AppsRoot "$vendorFolder\$appFolder\$versionFolder"

    $revision     = 'r1'
    $packagePath  = $basePath
    $alreadyExists = $false

    if (Test-Path $basePath) {
        $alreadyExists = $true
        # Find the next available revision: r1 is the base, r2 is next, etc.
        $rev = 2
        do {
            $revision    = "r$rev"
            $packagePath = "${basePath}-${revision}"
            $rev++
        } while (Test-Path $packagePath)
    }

    $finalRevision = if ($alreadyExists) { $revision } else { 'r1' }

    return [PSCustomObject]@{
        VendorFolder   = $vendorFolder
        AppFolder      = $appFolder
        VersionFolder  = $versionFolder
        Revision       = $finalRevision    # 'r1' = first packaging, 'r2' = re-package of same version
        PackagePath    = $packagePath
        AlreadyExists  = $alreadyExists
        BaseVersionPath= $basePath
        AppsRoot       = $AppsRoot
    }
}

function Get-PSADTAppId {
    <#
    .SYNOPSIS
        Generates a fully-structured APPID string usable as a unique identifier
        in PSADT, MEMCM application names, Intune app names, and registry keys.

    .DESCRIPTION
        Format:
          <vendor>_<app>_<version>_<lang>_<source>_<revision>[_licensed][_clinical]

        Segments (all lowercase, underscore-delimited):
          vendor   = sanitized vendor folder name     e.g. 'microsoft'
          app      = sanitized app folder name        e.g. 'visualstudiocode'
          version  = numeric-only version (max 4 seg) e.g. '1.88.1'
          lang     = ISO 639-1 two-letter code        e.g. 'en'
          source   = 'auto'   — auto-detected by Evergreen / NeverGreen / GitHub / Choco
                   = 'manual' — installer manually uploaded to Azure Blob
          revision = 'r1' (first packaging), 'r2', 'r3', ... (re-package same version)

        Optional flags appended when enabled:
          _licensed  — app requires a license / license key
          _clinical  — app used in a clinical / healthcare environment

        Examples:
          google_chrome_124.0.6367.82_en_auto_r1
          microsoft_vscode_1.88.1_en_auto_r1
          microsoft_vscode_1.88.1_en_auto_r2              ← re-packaged same version
          adobe_acrobatreader_24.3.0_en_auto_r1_licensed
          epic_epicemr_2024.1.0_en_manual_r1_licensed_clinical
          siemens_syngo_2024.1.0_en_manual_r1_clinical

    .PARAMETER Vendor     Publisher/vendor name — will be sanitized
    .PARAMETER AppName    Application name — will be sanitized
    .PARAMETER Version    Version string — converted to numeric folder format
    .PARAMETER Language   ISO 639-1 two-letter code. Default: 'en'
    .PARAMETER Source     'auto' = pipeline-detected; 'manual' = manually uploaded
    .PARAMETER Revision   Packaging revision: 'r1', 'r2', 'r3', ...
    .PARAMETER IsLicensed Appends '_licensed' when $true (optional)
    .PARAMETER IsClinical Appends '_clinical' when $true (optional)

    .OUTPUTS String — e.g. 'adobe_acrobatreader_24.3.0_en_auto_r1_licensed'
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory=$true)]  [string]$Vendor,
        [Parameter(Mandatory=$true)]  [string]$AppName,
        [Parameter(Mandatory=$true)]  [string]$Version,
        [Parameter(Mandatory=$false)] [string]$Language   = 'en',
        [Parameter(Mandatory=$false)]
        [ValidateSet('auto','manual')] [string]$Source    = 'auto',
        [Parameter(Mandatory=$false)] [string]$Revision   = 'r1',
        [Parameter(Mandatory=$false)] [bool]  $IsLicensed = $false,
        [Parameter(Mandatory=$false)] [bool]  $IsClinical = $false
    )

    $v    = ConvertTo-VendorFolder  -Name $Vendor
    $a    = ConvertTo-AppFolder     -Name $AppName
    $ver  = ConvertTo-VersionFolder -Version $Version
    $lang = ($Language.ToLower() -replace '[^a-z]','')
    if ($lang.Length -gt 2) { $lang = $lang.Substring(0,2) }
    if (-not $lang)          { $lang = 'en' }

    $id = "${v}_${a}_${ver}_${lang}_${Source}_${Revision}"
    if ($IsLicensed) { $id += '_licensed' }
    if ($IsClinical) { $id += '_clinical' }

    return $id
}
