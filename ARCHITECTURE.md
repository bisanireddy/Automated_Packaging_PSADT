# Automated PSADT Packaging Pipeline — Architecture & Technical Guide

> **Audience**: Application packaging engineers, DevOps engineers, and IT administrators who want to understand, extend, or troubleshoot the pipeline.

---

## Table of Contents

1. [High-Level Overview](#1-high-level-overview)
2. [Repository Structure](#2-repository-structure)
3. [Component Deep Dives](#3-component-deep-dives)
   - 3.1 [App Catalog — `apps.json`](#31-app-catalog--appsjson)
   - 3.2 [Branding — `Branding/branding.json`](#32-branding--brandingbrandingjson)
   - 3.3 [Version Resolver — `Get-AppVersions.ps1`](#33-version-resolver--get-appversionsps1)
   - 3.4 [MSI Inspector — `Get-MsiInformation.ps1`](#34-msi-inspector--get-msiinformationps1)
   - 3.5 [GitHub Release Source — `Get-GitHubRelease.ps1`](#35-github-release-source--get-githubreleaseps1)
   - 3.6 [ETag Change Detector — `Update-OnETagChanged.ps1`](#36-etag-change-detector--update-onetagonchangedps1)
   - 3.7 [PSADT Package Generator — `New-PSADTPackage.ps1`](#37-psadt-package-generator--new-psadtpackageps1)
   - 3.8 [Chocolatey Package Builder — `New-ChocoPackage.ps1`](#38-chocolatey-package-builder--new-chocopackageps1)
   - 3.9 [Version Check Orchestrator — `Invoke-VersionCheck.ps1`](#39-version-check-orchestrator--invoke-versioncheckps1)
   - 3.10 [Utility Module — `au_extensions.psm1`](#310-utility-module--au_extensionspsm1)
4. [PSADT Template — `Deploy-Application.ps1.tmpl`](#4-psadt-template--deploy-applicationps1tmpl)
5. [GitHub Actions CI/CD Workflows](#5-github-actions-cicd-workflows)
   - 5.1 [Nightly Version Check — `version-check.yml`](#51-nightly-version-check--version-checkyml)
   - 5.2 [Build & Publish — `build-and-publish.yml`](#52-build--publish--build-and-publishyml)
6. [End-to-End Data Flow](#6-end-to-end-data-flow)
7. [Version Source Priority Chain](#7-version-source-priority-chain)
8. [MSI Metadata Enrichment Detail](#8-msi-metadata-enrichment-detail)
9. [Branding Injection Detail](#9-branding-injection-detail)
10. [Token Rendering System](#10-token-rendering-system)
11. [Pester Test Suite](#11-pester-test-suite)
12. [Adding a New Application — Step by Step](#12-adding-a-new-application--step-by-step)
13. [Extending the Pipeline](#13-extending-the-pipeline)
14. [Secrets & Security Reference](#14-secrets--security-reference)
15. [Troubleshooting Reference](#15-troubleshooting-reference)

---

## 1. High-Level Overview

The pipeline is an **automated software packaging factory** built on four pillars:

| Pillar | What it does |
|--------|-------------|
| **Source Detection** | Determines the latest version and download URL for each app using Evergreen, NeverGreen, or GitHub Releases |
| **Package Generation** | Creates a fully branded PSADT v4 deployment package, auto-populated with app metadata and org branding |
| **Chocolatey Publishing** | Wraps the PSADT package in a Chocolatey `.nupkg` and publishes it to the community repo or an internal feed |
| **CI/CD Automation** | GitHub Actions drives the full cycle: nightly version detection → PR creation → build → publish on merge |

```
┌─────────────────────────────────────────────────────────────────────┐
│                         apps.json (catalog)                         │
│  12 apps: name, vendor, evergreenApp, neverGreenApp, githubRepo,    │
│           installType, silentArgs, chocoId ...                      │
└───────────────────────────┬─────────────────────────────────────────┘
                            │
              ┌─────────────▼─────────────────┐
              │     Get-AppVersions.ps1        │  ← runs nightly
              │  Priority chain:               │
              │  1. Evergreen (vendor API)     │
              │  2. NeverGreen (web scrape)    │
              │  3. GitHub Releases (REST API) │
              └─────────────┬─────────────────┘
                            │  { AppName, Version, URI, SHA256 }
              ┌─────────────▼─────────────────┐
              │    New-PSADTPackage.ps1        │
              │  • Download MSI to temp        │
              │  • Get-MsiInformation (COM)    │  ← enriches metadata
              │  • Render template + branding  │
              │  • Output Apps/<Name>/<Ver>/   │
              └─────────────┬─────────────────┘
                            │
              ┌─────────────▼─────────────────┐
              │   Invoke-VersionCheck.ps1      │
              │  • Compare vs committed ver    │
              │  • git checkout -b auto/...    │
              │  • gh pr create               │
              └─────────────┬─────────────────┘
                            │  PR merged to main
              ┌─────────────▼─────────────────┐
              │   New-ChocoPackage.ps1         │
              │  • Build .nuspec               │
              │  • chocolateyInstall.ps1       │
              │  • choco pack → .nupkg         │
              └─────────────┬─────────────────┘
                            │
              ┌─────────────▼─────────────────┐
              │   Chocolatey Community Repo    │
              │   (or internal NuGet feed)     │
              │                               │
              │   GitHub Release created       │
              └───────────────────────────────┘
```

---

## 2. Repository Structure

```
Automated_Packaging_PSADT/
│
├── apps.json                         # Master app catalog (12 apps)
│
├── Branding/
│   ├── branding.json                 # Org branding config (name, email, logo)
│   └── logo.png                      # Org logo (replaces PSADT default banner)
│
├── Scripts/
│   ├── Get-AppVersions.ps1           # Version resolver (Evergreen+NeverGreen+GitHub)
│   ├── New-PSADTPackage.ps1          # PSADT package generator + branding injector
│   ├── New-ChocoPackage.ps1          # Chocolatey .nupkg builder
│   ├── Invoke-VersionCheck.ps1       # Nightly orchestrator + auto-PR opener
│   │
│   │   # ── From bisanireddy/ChocolateyPackages ──────────────────────
│   ├── Get-MsiInformation.ps1        # COM-based MSI database reader
│   ├── Get-GitHubRelease.ps1         # GitHub Releases API client
│   ├── Update-OnETagChanged.ps1      # ETag-based URL change detector
│   └── au_extensions.psm1            # Module exporting the 3 utilities above
│
├── Templates/
│   ├── Deploy-Application.ps1.tmpl   # PSADT v4 script template ({{TOKEN}} style)
│   └── chocolateyInstall.ps1.tmpl    # Chocolatey install wrapper template
│
├── Apps/                             # Auto-generated — one folder per app+version
│   └── <AppName>/
│       └── <Version>/
│           ├── Deploy-Application.ps1   # Rendered, fully branded PSADT script
│           ├── package-manifest.json    # Version metadata snapshot
│           ├── AppDeployToolkit/        # PSADT v4 toolkit assets
│           ├── Files/                   # Installer files (if bundled)
│           ├── SupportFiles/            # Supplementary files
│           └── tools/                   # Chocolatey tools folder (built later)
│
├── Tests/
│   └── Pipeline.Tests.ps1            # Pester v5 test suite
│
├── .github/workflows/
│   ├── version-check.yml             # Nightly version detection
│   └── build-and-publish.yml         # CI/CD on merge to main
│
├── .gitignore                        # Excludes dist/, *.nupkg, downloaded installers
└── README.md                         # Quick-start and usage guide
```

---

## 3. Component Deep Dives

### 3.1 App Catalog — `apps.json`

The **single source of truth** for every managed application. Each entry is a JSON object:

```json
{
  "name":            "7-Zip",             // Folder name, display name
  "chocoId":         "7zip",              // Chocolatey package ID
  "vendor":          "Igor Pavlov",       // Default vendor (overridden by MSI metadata)
  "evergreenApp":    "7zip",              // Evergreen Get-EvergreenApp name
  "evergreenFilter": { "Architecture": "x64" }, // Filter result set
  "neverGreenApp":   null,               // NeverGreen fallback (null = skip)
  "githubRepo":      null,               // "owner/repo" for GitHub Releases source
  "installType":     "MSI",             // MSI | EXE | MSIX
  "silentArgs":      "/qn /norestart",  // Silent install arguments
  "uninstallArgs":   "/qn /norestart",  // Silent uninstall arguments
  "description":     "A free file archiver..."
}
```

**Source field logic:**

| Field | Type | Behaviour |
|-------|------|-----------|
| `evergreenApp` | string or null | Tried first. Must match a name from `Find-EvergreenApp` |
| `evergreenFilter` | object or null | Property=Value filters applied to Evergreen result set |
| `neverGreenApp` | string or null | Tried second if Evergreen returns nothing |
| `githubRepo` | `"owner/repo"` or null | Tried third via GitHub Releases REST API |

**Finding the right `evergreenApp` name:**
```powershell
Import-Module Evergreen
Find-EvergreenApp -Name 'Chrome' | Select-Object Application, Name
```

---

### 3.2 Branding — `Branding/branding.json`

Controls all org-specific text and imagery injected into every generated PSADT package:

```json
{
  "orgName":        "Your Organization",
  "orgShortName":   "YourOrg",
  "appDeployerName":"IT Packaging Team",
  "supportEmail":   "it-support@yourorg.com",
  "helpdeskUrl":    "https://helpdesk.yourorg.com",
  "helpdeskPhone":  "+1-800-000-0000",
  "logoPath":       "Branding\\logo.png",
  "bannerTitle":    "IT Software Deployment",
  "primaryColor":   "#0078D4",
  "footerText":     "Managed by Your Organization IT Team | ..."
}
```

At package generation time, `New-PSADTPackage.ps1` reads this file and maps every key to a `{{TOKEN}}` in the PSADT template. The org logo is also copied to `AppDeployToolkit/AppDeployToolkitLogo.png` replacing the default PSADT banner image.

---

### 3.3 Version Resolver — `Get-AppVersions.ps1`

**Purpose**: For each app in `apps.json`, determine the latest version and download URI.

**Resolution priority chain** (stops at first success):

```
1. Evergreen (Get-EvergreenApp)    → vendor API endpoints, most stable
        ↓ fails / not configured
2. NeverGreen (Get-NeverGreenApp)  → web scraping
        ↓ fails / not configured
3. GitHub Releases (Get-GitHubRelease) → GitHub /releases/latest REST API
```

**Key functions:**

```powershell
# Install required modules if missing
Install-RequiredModule -Name 'Evergreen'
Install-RequiredModule -Name 'NeverGreen'

# Load ChocolateyPackages utility module
Import-Module .\Scripts\au_extensions.psm1

# Apply property filters to narrow down Evergreen results
Invoke-EvergreenFilter -Results $eg -Filter $app.evergreenFilter

# GitHub release asset picker (prefers matching installType extension)
$asset = $ghRelease.assets | Where-Object {
    $_.name -match "\.$ext$" -and $_.name -notmatch 'arm|arm64|ia32|src|symbol'
}
```

**Output** — array of `PSCustomObject`:

```
AppName       = '7-Zip'
ChocoId       = '7zip'
Vendor        = 'Igor Pavlov'
Version       = '24.08.0'
URI           = 'https://www.7-zip.org/a/7z2408-x64.msi'
SHA256        = 'ABC123...'
ProductCode   = ''          ← populated later by Get-MsiInformation
InstallType   = 'MSI'
SilentArgs    = '/qn /norestart'
UninstallArgs = '/qn /norestart'
Description   = 'A free file archiver...'
Source        = 'Evergreen'
```

---

### 3.4 MSI Inspector — `Get-MsiInformation.ps1`

> **Source**: Ported from [`bisanireddy/ChocolateyPackages`](https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/Get-MsiInformation.ps1)

Uses the Windows **`WindowsInstaller.Installer` COM object** to read directly from the MSI database — no installation occurs.

**How it works internally:**

```powershell
# 1. Create COM installer object
$WindowsInstaller = New-Object -ComObject WindowsInstaller.Installer

# 2. Open the MSI database in read-only mode (mode=0)
$MSIDatabase = $WindowsInstaller.GetType().InvokeMember(
    "OpenDatabase", "InvokeMethod", $null, $WindowsInstaller,
    @($MsiFile.FullName, 0)
)

# 3. Query MSI property table via SQL
$Query = "SELECT Value FROM Property WHERE Property = 'ProductCode'"
$View  = $MSIDatabase.GetType().InvokeMember("OpenView", ...)
$View.GetType().InvokeMember("Execute", ...)
$Record = $View.GetType().InvokeMember("Fetch", ...)
$Value = $Record.GetType().InvokeMember("StringData", "GetProperty", $null, $Record, 1)

# 4. Clean up COM references (critical to avoid handle leaks)
[System.Runtime.Interopservices.Marshal]::ReleaseComObject($WindowsInstaller)
[System.GC]::Collect()
```

**Properties extracted:**

| MSI Property | Description | Used For |
|-------------|-------------|---------|
| `ProductCode` | GUID, e.g. `{75BDEFC7-...}` | Silent uninstall reference in PSADT |
| `Manufacturer` | Vendor name | Overrides `apps.json` vendor field |
| `ProductName` | App display name | Cross-validation |
| `ProductVersion` | Installed version string | Overrides resolved version if more precise |
| `ProductLanguage` | LANGID (e.g. 1033) | Language verification |

**Integration Point in `New-PSADTPackage.ps1`:**

```powershell
# After resolving version, if MSI:
$tmpMsi  = Join-Path $env:TEMP "$($AppInfo.AppName)_inspect.msi"
Invoke-WebRequest -Uri $AppInfo.URI -OutFile $tmpMsi

$msiInfo = Get-MsiInformation -Path $tmpMsi
# Enrich the app object:
$msiProductCode  = $msiInfo.ProductCode    # → injected as {{PRODUCT_CODE}}
$enrichedVendor  = $msiInfo.Manufacturer  # → replaces apps.json vendor
$enrichedVersion = $msiInfo.ProductVersion # → replaces Evergreen version if present
```

> **Why this matters**: Evergreen/NeverGreen sometimes return slightly different version strings (e.g. `24.08` vs `24.08.0`). The MSI database always returns the canonical `ProductVersion` that Windows itself uses for upgrade detection.

---

### 3.5 GitHub Release Source — `Get-GitHubRelease.ps1`

> **Source**: Ported from [`bisanireddy/ChocolateyPackages`](https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/Get-GitHubRelease.ps1)

Calls `https://api.github.com/repos/{owner}/{repo}/releases/latest` and returns the full release object, including all assets.

**Token auth** (recommended to avoid 60 req/hr anonymous limit):
```powershell
# Set env var GITHUB_API_KEY with a GitHub PAT (read:packages scope sufficient)
Get-GitHubRelease -Owner 'jgm' -Name 'pandoc'
# with token auto-picked from $env:GITHUB_API_KEY or $env:github_api_key
```

**Asset selection logic in `Get-AppVersions.ps1`:**

```powershell
# Step 1: Find assets matching installType extension (msi/exe/msix)
# Excludes: ARM builds, debug symbols, source archives
$asset = $ghRelease.assets | Where-Object {
    $_.name -match "\.$ext$" -and
    $_.name -notmatch 'arm|arm64|ia32|src|symbol'
} | Select-Object -First 1

# Step 2: Broadened fallback — any installer-type asset
if (-not $asset) {
    $asset = $ghRelease.assets | Where-Object {
        $_.name -match '\.(msi|exe|msix)$'
    } | Select-Object -First 1
}

# Version: strips leading 'v' from tag (v3.1.11 → 3.1.11)
Version = $ghRelease.tag_name -replace '^v', ''
URI     = $asset.browser_download_url
```

**To add a new GitHub-sourced app:**
```json
{
  "name": "Pandoc",
  "githubRepo": "jgm/pandoc",
  "evergreenApp": null,
  "neverGreenApp": null,
  "installType": "MSI",
  ...
}
```

---

### 3.6 ETag Change Detector — `Update-OnETagChanged.ps1`

> **Source**: Ported from [`bisanireddy/ChocolateyPackages`](https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/Update-OnETagChanged.ps1)

Used for apps that always serve from the same URL (e.g. `https://vendor.com/app/latest/setup.exe`) without versioning the URL. Instead of polling for version numbers, it detects binary changes via HTTP `ETag` headers.

**Mechanism:**
1. Make a HEAD request to the download URL
2. Read the `ETag` response header (a hash of the file content on the server)
3. Compare against previously saved ETag (stored in a local `info` file)
4. If changed → invoke `OnETagChanged` callback (downloads and inspects)
5. If unchanged → invoke `OnUpdated` (returns cached version)

```powershell
Update-OnETagChanged -execUrl 'https://vendor.com/app/latest.msi' `
    -saveFile '.\Apps\VendorApp\etag.info' `
    -OnETagChanged {
        # Called when binary changed — return hashtable with Version + URI
        @{ Version = '2.0'; URI = 'https://vendor.com/app/latest.msi' }
    } `
    -OnUpdated {
        # Called when no change — return current known version
        @{ Version = '1.9' }
    }
```

---

### 3.7 PSADT Package Generator — `New-PSADTPackage.ps1`

The core assembly step. Takes a resolved app object and produces a fully structured, branded PSADT v4 package on disk.

**Execution steps:**

```
Step 1: Load branding.json
Step 2: Create versioned folder  Apps/<AppName>/<Version>/
Step 3: Create sub-folders       Files/, SupportFiles/, AppDeployToolkit/
Step 4: Install PSAppDeployToolkit module (if not present)
Step 5: Copy toolkit assets      AppDeployToolkit/ → package\AppDeployToolkit\
Step 6: Inject org logo          Branding/logo.png → AppDeployToolkit\AppDeployToolkitLogo.png
Step 7: Determine installer filename from URI regex
Step 8: MSI introspection        Download MSI → Get-MsiInformation → enrich metadata
Step 9: Render template          Read .tmpl, replace all {{TOKEN}} → Deploy-Application.ps1
Step 10: Write manifest          PSObject → package-manifest.json
```

**Package folder structure produced:**

```
Apps/7-Zip/24.08.0/
├── Deploy-Application.ps1          ← RENDERED (all tokens replaced, branding injected)
├── package-manifest.json           ← Metadata snapshot including ProductCode
├── AppDeployToolkit/
│   ├── AppDeployToolkitLogo.png    ← YOUR ORG LOGO
│   ├── AppDeployToolkitBanner.png
│   └── AppDeployToolkitConfig.psd1
├── Files/                          ← Installer placed here if not downloading at runtime
└── SupportFiles/                   ← Config files, license keys, etc.
```

---

### 3.8 Chocolatey Package Builder — `New-ChocoPackage.ps1`

Wraps the PSADT package into a Chocolatey `.nupkg` for publishing.

**Execution steps:**

```
Step 1: Read package-manifest.json from the PSADT package
Step 2: Install Chocolatey CLI if missing
Step 3: Create tools/ sub-folder in package dir
Step 4: Copy PSADT files into tools/ (Deploy-Application.ps1, AppDeployToolkit/, Files/, SupportFiles/)
Step 5: Render chocolateyInstall.ps1 from template
Step 6: Generate chocolateyUninstall.ps1
Step 7: Generate <chocoId>.nuspec (NuGet package spec)
Step 8: Run choco pack → dist/<chocoId>.<version>.nupkg
```

**The `.nuspec` generated looks like:**

```xml
<package>
  <metadata>
    <id>7zip</id>
    <version>24.8.0</version>       <!-- sanitized for NuGet SemVer -->
    <authors>Igor Pavlov</authors>
    <description>A free file archiver...</description>
    <tags>7-zip psadt automated</tags>
  </metadata>
  <files>
    <file src="tools\**" target="tools" />
  </files>
</package>
```

**The `chocolateyInstall.ps1` generated calls PSADT directly:**

```powershell
$psadtScript = Join-Path $scriptDir 'Deploy-Application.ps1'
Start-Process -FilePath 'powershell.exe' `
    -ArgumentList '-ExecutionPolicy','Bypass','-File',"$psadtScript",
                  '-DeploymentType','Install','-DeployMode','Silent' `
    -Wait -PassThru -NoNewWindow
```

This means Chocolatey is just **a thin transport layer** — all installation logic stays in PSADT, giving you full PSADT capabilities (dialogs, deferral, logging) while Chocolatey handles distribution and versioning.

---

### 3.9 Version Check Orchestrator — `Invoke-VersionCheck.ps1`

**Purpose**: The nightly "brain" that ties everything together. Detects version changes and automates PR creation.

**Logic per app:**

```
1. Get-AppVersions.ps1 → resolve latest version/URI for all apps
2. For each app:
   a. Check Apps/<AppName>/ for existing version folders
   b. Get the highest-named subfolder = currently committed version
   c. Compare: if latest == committed → skip (already up to date)
   d. If latest ≠ committed (or no folder exists):
      → New-PSADTPackage.ps1 → generate package folder
      → git checkout -b auto/update-<app>-<version>
      → git add <package_path>
      → git commit -m "chore(package): <App> updated to v<Version> [automated]"
      → git push origin <branch>
      → gh pr create --title "[Auto] <App> update to <Version>"
      → git checkout main
```

**`-DryRun` mode**: Runs steps 1-2c but does NOT commit, push, or create PRs. Safe for local testing.

**PR body contains a rich metadata table:**

```markdown
## Automated Version Update

| Field       | Value              |
|-------------|--------------------|
| App         | 7-Zip              |
| New Version | 24.08.0            |
| Download URI| https://...        |
| SHA256      | ABC123...          |
| Source      | Evergreen          |
| Install Type| MSI                |
| Silent Args | /qn /norestart     |

### Checklist
- [ ] Verify installer downloads correctly
- [ ] Test silent install in test environment
- [ ] Approve and merge to publish via CI/CD
```

---

### 3.10 Utility Module — `au_extensions.psm1`

> **Source**: Pattern from [`bisanireddy/ChocolateyPackages`](https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/au_extensions.psm1)

A PowerShell module (`.psm1`) that dot-sources and exports the three ported utility scripts as module-exported functions:

```powershell
$funcs = @('Get-GitHubRelease', 'Get-MsiInformation', 'Update-OnETagChanged')
$funcs | ForEach-Object {
    . "$PSScriptRoot\$_.ps1"
    Export-ModuleMember -Function $_
}
```

**Loading it:**
```powershell
Import-Module .\Scripts\au_extensions.psm1 -Force
# Now available: Get-GitHubRelease, Get-MsiInformation, Update-OnETagChanged
```

Both `Get-AppVersions.ps1` and `New-PSADTPackage.ps1` load this module at startup so all utility functions are available without explicit dot-sourcing.

---

## 4. PSADT Template — `Deploy-Application.ps1.tmpl`

The template is a complete PSADT v4 `Deploy-Application.ps1` with `{{TOKEN}}` placeholders instead of hardcoded values.

**All tokens and their sources:**

| Token | Source | Example value |
|-------|--------|---------------|
| `{{APP_NAME}}` | `apps.json: name` | `7-Zip` |
| `{{APP_VERSION}}` | Evergreen/NeverGreen/GitHub → MSI override | `24.08.0` |
| `{{APP_VENDOR}}` | `apps.json: vendor` → MSI Manufacturer override | `Igor Pavlov` |
| `{{APP_ARCH}}` | Evergreen `Architecture` property | `x64` |
| `{{INSTALL_TYPE}}` | `apps.json: installType` | `MSI` |
| `{{INSTALLER_FILE}}` | Parsed from URI regex | `7z2408-x64.msi` |
| `{{INSTALLER_URI}}` | Resolved by Get-AppVersions | `https://...` |
| `{{INSTALLER_HASH}}` | Evergreen `Sha256` property | `ABC123...` |
| `{{SILENT_ARGS}}` | `apps.json: silentArgs` | `/qn /norestart` |
| `{{UNINSTALL_ARGS}}` | `apps.json: uninstallArgs` | `/qn /norestart` |
| `{{PRODUCT_CODE}}` | `Get-MsiInformation` COM read | `{75BDEFC7-...}` |
| `{{SCRIPT_DATE}}` | Current date at generation time | `2026-03-08` |
| `{{ORG_NAME}}` | `branding.json: orgName` | `Contoso IT` |
| `{{SUPPORT_EMAIL}}` | `branding.json: supportEmail` | `helpdesk@contoso.com` |
| `{{HELPDESK_URL}}` | `branding.json: helpdeskUrl` | `https://helpdesk.contoso.com` |
| `{{HELPDESK_PHONE}}` | `branding.json: helpdeskPhone` | `+1-800-000-0000` |
| `{{BANNER_TITLE}}` | `branding.json: bannerTitle` | `IT Software Deployment` |
| `{{FOOTER_TEXT}}` | `branding.json: footerText` | `Managed by Contoso IT...` |

**Template structure follows PSADT v4 pattern:**

```
Parameters → Variable Declaration → Pre-Install → Install → Post-Install → Uninstall → Repair
```

**Install flow in template:**

```powershell
Show-ADTInstallationWelcome   # Close processes, allow deferral (3 times)
Show-ADTInstallationProgress  # "Downloading <App>..."
Invoke-ADTWebRequest          # Download from URI (if not bundled in Files/)
Get-FileHash → compare SHA256 # Hash verification (aborts if mismatch)
Show-ADTInstallationProgress  # "Installing <App>..."
Execute-ADTMsi / Execute-ADTProcess / Add-AppxPackage  # Based on INSTALL_TYPE
Show-ADTInstallationPrompt    # Completion dialog with org contact info
```

---

## 5. GitHub Actions CI/CD Workflows

### 5.1 Nightly Version Check — `version-check.yml`

**Triggers:**
- `schedule: cron: '0 6 * * *'` — daily at 06:00 UTC
- `workflow_dispatch` — manual trigger with optional `app_name` and `dry_run` inputs

**Runner:** `windows-latest` (required for PowerShell + MSI COM objects)

**Steps:**

```yaml
1. Checkout (fetch-depth: 0 for full git history)
2. Install PowerShell modules: Evergreen, NeverGreen, PSAppDeployToolkit
3. gh auth login --with-token (using GITHUB_TOKEN secret)
4. Run Invoke-VersionCheck.ps1 (with optional -AppName / -DryRun params)
5. Upload logs as artifact (retention: 30 days)
```

**Permissions required:**
```yaml
permissions:
  contents: write      # push branches
  pull-requests: write # create PRs
```

---

### 5.2 Build & Publish — `build-and-publish.yml`

**Triggers:**
- `push` to `main` with path filter `Apps/**`
- `workflow_dispatch` with `app_name`, `app_version`, `publish_target` inputs

**Jobs:**

#### Job 1: `detect-changes`

Identifies which `Apps/<AppName>/<Version>/` folders were touched in the push:

```powershell
$changedFiles = git diff --name-only HEAD~1 HEAD
$packages = $changedFiles |
  Where-Object { $_ -match '^Apps/([^/]+)/([^/]+)/' } |
  ForEach-Object { [PSCustomObject]@{ AppName=$matches[1]; Version=$matches[2] } }
```

Output is JSON-serialised and passed to Job 2 via `outputs`.

#### Job 2: `build-and-publish` (matrix strategy)

Runs in parallel for each changed package. Steps:

| Step | Action |
|------|--------|
| Install modules | Evergreen, NeverGreen, PSAppDeployToolkit |
| Setup Chocolatey | Install choco CLI if not present |
| Run Pester tests | `Invoke-Pester .\Tests\` — fails build if tests fail |
| Build .nupkg | `New-ChocoPackage.ps1` → `dist/<id>.<version>.nupkg` |
| Validate .nupkg | Checks file exists and has non-zero size |
| Publish (Community) | `choco push --api-key $CHOCO_API_KEY` |
| Publish (Internal) | `choco push --source $INTERNAL_FEED_URL` (if selected) |
| Create GitHub Release | `softprops/action-gh-release@v2` with .nupkg attached |
| Upload artifact | Store .nupkg for 90 days |

---

## 6. End-to-End Data Flow

```
Day 1: New app added to apps.json
──────────────────────────────────────────────────────
Developer edits apps.json → adds "Pandoc" entry with githubRepo: "jgm/pandoc"
git commit + push to main branch (or feature branch → PR)

Day 2: Nightly cron fires at 06:00 UTC
──────────────────────────────────────────────────────
GitHub Actions: version-check.yml starts on windows-latest runner

  [1] Checkout repo
  [2] Install-Module Evergreen, NeverGreen, PSAppDeployToolkit

  [3] Get-AppVersions.ps1:
      → Pandoc: evergreenApp=null → NeverGreen=null → GitHub Releases
      → GET https://api.github.com/repos/jgm/pandoc/releases/latest
      → tag_name: "v3.6.2" → Version: "3.6.2"
      → asset: pandoc-3.6.2-windows-x86_64.msi
      → URI: https://github.com/jgm/pandoc/releases/download/3.6.2/pandoc-3.6.2-...msi

  [4] Invoke-VersionCheck.ps1:
      → Apps/Pandoc/ has no subfolders → FIRST TIME, generate package

  [5] New-PSADTPackage.ps1:
      → Create Apps/Pandoc/3.6.2/
      → Copy PSAppDeployToolkit assets into AppDeployToolkit/
      → Copy Branding/logo.png → AppDeployToolkitLogo.png
      → Download pandoc-3.6.2-...msi to $env:TEMP
      → Get-MsiInformation: ProductCode={...}, Manufacturer="John MacFarlane"
      → Render Deploy-Application.ps1 (replace 18 tokens)
      → Write package-manifest.json

  [6] git checkout -b auto/update-pandoc-3.6.2
      git add Apps/Pandoc/3.6.2/
      git commit -m "chore(package): Pandoc updated to v3.6.2 [automated]"
      git push origin auto/update-pandoc-3.6.2

  [7] gh pr create --title "[Auto] Pandoc update to v3.6.2"
      PR body: metadata table with version, URI, SHA256, source, silent args
      PR labels: automated-packaging
      → Reviewer notified via GitHub notification

Day 2 (same day): Human reviews and merges PR
──────────────────────────────────────────────────────
Reviewer checks:
  ✅ Version looks correct
  ✅ URI downloads a valid MSI
  ✅ SHA256 verified
Clicks "Merge pull request"

  → Push to main triggers build-and-publish.yml
  → Path filter Apps/** matches → workflow starts

  [8] detect-changes job:
      git diff HEAD~1 HEAD → finds Apps/Pandoc/3.6.2/
      Output: [{"AppName":"Pandoc","Version":"3.6.2","Path":"Apps\\Pandoc\\3.6.2"}]

  [9] build-and-publish matrix job (Pandoc):
      → Install modules
      → Invoke-Pester .\Tests\ → all 18 tests pass
      → New-ChocoPackage.ps1 -PackagePath .\Apps\Pandoc\3.6.2
          → Create tools/ with PSADT files
          → Render chocolateyInstall.ps1
          → Generate pandoc.nuspec
          → choco pack → dist/pandoc.3.6.2.nupkg

  [10] choco push dist/pandoc.3.6.2.nupkg
       --source https://push.chocolatey.org/
       --api-key ${{ secrets.CHOCO_API_KEY }}
       → Package submitted to Chocolatey Community moderation queue

  [11] Create GitHub Release:
       Tag: Pandoc-v3.6.2
       Name: "Pandoc v3.6.2"
       Assets: pandoc.3.6.2.nupkg attached
```

---

## 7. Version Source Priority Chain

```
┌─────────────────────────────────────────────────────────────────┐
│            Version Resolution Priority Chain                     │
└─────────────────────────────────────────────────────────────────┘

  FOR EACH APP in apps.json:

  ╔══════════════════╗
  ║  evergreenApp    ║ → null? ─────────────────────────────────┐
  ║  field set?      ║                                          │
  ╚════════╤═════════╝                                          │
           │ yes                                                 │
           ▼                                                     │
  Get-EvergreenApp -Name <evergreenApp>                          │
  Apply evergreenFilter (Architecture, Channel, etc.)            │
  Sort by Version desc, take first                               │
           │                                                     │
           │ result found?                                       │
           ├── YES → use Evergreen result ──────────────────┐   │
           └── NO  ──────────────────────────────────────┐  │   │
                                                         │  │   │
  ╔══════════════════╗                                   │  │   │
  ║  neverGreenApp   ║ ← null? ────────────────────────┘  │   │
  ║  field set?      ║                                     │   │
  ╚════════╤═════════╝                                     │   │
           │ yes                                            │   │
           ▼                                                │   │
  Get-NeverGreenApp -Name <neverGreenApp>                   │   │
  Sort by Version desc, take first                          │   │
           │                                                │   │
           │ result found?                                  │   │
           ├── YES → use NeverGreen result ─────────────┐  │   │
           └── NO  ─────────────────────────────────┐   │  │   │
                                                    │   │  │   │
  ╔══════════════════╗                              │   │  │   │
  ║  githubRepo      ║ ← null? ──────────────────┘  │  │   │
  ║  field set?      ║                               │  │   │
  ╚════════╤═════════╝                               │  │   │
           │ yes                                     │  │   │
           ▼                                         │  │   │
  Get-GitHubRelease -Owner <o> -Name <n>             │  │   │
  Find asset matching installType ext                │  │   │
  Version = tag_name -replace '^v',''               │  │   │
           │                                         │  │   │
           │ result found?                           │  │   │
           ├── YES → use GitHub result ──────────┐  │  │   │
           └── NO  → SKIP (warn + continue)      │  │  │   │
                                                  ▼  ▼  ▼   ▼
                                              ┌─────────────────┐
                                              │  Resolved App   │
                                              │  { Version,URI, │
                                              │    SHA256,Src } │
                                              └────────┬────────┘
                                                       │
                                                       ▼
                                              New-PSADTPackage.ps1
```

---

## 8. MSI Metadata Enrichment Detail

```
apps.json entry          Evergreen result       After Get-MsiInformation
─────────────────        ────────────────       ─────────────────────────
vendor: "Igor Pavlov"    Version: "24.08"  →    Manufacturer: "Igor Pavlov"  ✔ same
installType: "MSI"       URI: "...x64.msi" →    ProductVersion: "24.08.0"    ← more precise
silentArgs: "/qn..."                      →    ProductCode: "{GUID-HERE}"   ← NEW
                                          →    ProductLanguage: "1033"       (informational)
```

The `ProductCode` (GUID) is particularly important because:
- PSADT uses it for MSI-based silent uninstall: `msiexec /x {GUID} /qn`
- It becomes `{{PRODUCT_CODE}}` in the template for the uninstall block
- It's stored in `package-manifest.json` for future reference

If `Get-MsiInformation` fails (e.g. the MSI is locked or download fails), the error is **non-fatal** — the pipeline continues with catalog defaults and logs a warning.

---

## 9. Branding Injection Detail

Every PSADT package gets org branding in two ways:

**1. Script-level tokens** — textual branding in `Deploy-Application.ps1`:
```powershell
# These appear in dialogs shown to users:
$orgName       = 'Contoso IT'
$supportEmail  = 'helpdesk@contoso.com'
$helpdeskUrl   = 'https://helpdesk.contoso.com'
$helpdeskPhone = '+1-800-000-0000'
$bannerTitle   = 'IT Software Deployment'
$footerText    = 'Managed by Contoso IT | helpdesk@contoso.com'
```

**2. Logo file replacement** — visual branding in the PSADT UI:
```
Branding/logo.png  →  Apps/<Name>/<Ver>/AppDeployToolkit/AppDeployToolkitLogo.png
```
This image appears at the top of all PSADT interactive dialogs (install welcome, progress, completion).

**Recommended logo dimensions:** 200×55px PNG, transparent background preferred.

---

## 10. Token Rendering System

Token replacement is implemented as pure PowerShell string substitution using `[regex]::Escape()` to handle special characters safely:

```powershell
$rendered = $templateContent
foreach ($token in $tokenMap.GetEnumerator()) {
    $rendered = $rendered -replace [regex]::Escape("{{$($token.Key)}}"), $token.Value
}
```

**Why `[regex]::Escape()`?**
Token values may contain characters that have special meaning in regex (e.g. `{`, `}`, `\`, `.`). Escaping ensures literal replacement regardless of value content.

**Verifying no tokens remain after rendering:**
```powershell
# Pester test:
$content | Should -Not -Match '\{\{[A-Z_]+\}\}'
```

---

## 11. Pester Test Suite

Located at `Tests/Pipeline.Tests.ps1`. Runs automatically in the CI pipeline before every publish step.

| Test | What is checked |
|------|----------------|
| `apps.json structure` | Min 1 app, required fields present, no duplicate names/IDs, each has at least one source |
| `branding.json structure` | All required fields present and non-empty |
| `Deploy-Application.ps1.tmpl` | All 11 required `{{TOKEN}}` placeholders present; Install/Uninstall/Repair sections exist |
| `New-PSADTPackage.ps1 rendering` | Creates `Deploy-Application.ps1`, injects AppName/Version, NO unresolved `{{}}` tokens remain, `package-manifest.json` written with correct version |
| `Get-AppVersions.ps1` | Script parses without errors |
| `Invoke-VersionCheck.ps1` | Script parses without errors |

**Run tests locally:**
```powershell
Install-Module Pester -MinimumVersion 5.0 -Force -SkipPublisherCheck
Invoke-Pester .\Tests\Pipeline.Tests.ps1 -Output Detailed
```

---

## 12. Adding a New Application — Step by Step

### Option A: Evergreen-supported app

1. **Find the Evergreen name:**
   ```powershell
   Import-Module Evergreen
   Find-EvergreenApp -Name 'Notepad' | Select-Object Application, Name
   ```

2. **Add to `apps.json`:**
   ```json
   {
     "name": "Notepad3",
     "chocoId": "notepad3",
     "vendor": "Rizonesoft",
     "evergreenApp": "Notepad3",
     "evergreenFilter": { "Architecture": "x64" },
     "neverGreenApp": null,
     "githubRepo": null,
     "installType": "EXE",
     "silentArgs": "/VERYSILENT /NORESTART",
     "uninstallArgs": "/VERYSILENT /NORESTART",
     "description": "Notepad3 text editor"
   }
   ```

### Option B: GitHub-hosted app

```json
{
  "name": "yt-dlp",
  "chocoId": "yt-dlp",
  "vendor": "yt-dlp contributors",
  "evergreenApp": null,
  "evergreenFilter": null,
  "neverGreenApp": null,
  "githubRepo": "yt-dlp/yt-dlp",
  "installType": "EXE",
  "silentArgs": "",
  "uninstallArgs": "",
  "description": "YouTube-DL fork with additional features."
}
```

### Option C: No version API — use ETag

Add custom resolve logic in a new per-app script and call `Update-OnETagChanged`:
```powershell
# In Invoke-VersionCheck.ps1, add special-case handling before the main loop
```

### Test locally before committing:

```powershell
# 1. Validate apps.json
$catalog = Get-Content apps.json | ConvertFrom-Json
$catalog | Where-Object name -eq 'Notepad3'

# 2. Resolve version
$app = .\Scripts\Get-AppVersions.ps1 -AppName 'Notepad3'
Write-Host "Resolved: v$($app.Version) from $($app.URI)"

# 3. Generate PSADT package (dry run output)
.\Scripts\New-PSADTPackage.ps1 -AppInfo $app -Force

# 4. Check rendered script
Get-Content .\Apps\Notepad3\$($app.Version)\Deploy-Application.ps1 | head -50

# 5. Run tests
Invoke-Pester .\Tests\ -Output Detailed
```

---

## 13. Extending the Pipeline

### Add a new version source

1. Create `Scripts/Get-MyCustomSource.ps1` with a function `Get-MyCustomApp`
2. Add the function name to `au_extensions.psm1`'s `$funcs` array
3. Add a new field (e.g. `"myCustomApp"`) to `apps.json` entries
4. Add a 4th fallback block in `Get-AppVersions.ps1`

### Add a new install type

1. Add the type to the template `switch ($installType)` blocks
2. Add it to the `[ValidateSet]` in the template parameters
3. Update `Apps.Tests.ps1` to include the new type in `installType` validation

### Publish to an internal NuGet feed

1. Add secrets `INTERNAL_FEED_URL` and `INTERNAL_FEED_API_KEY` to the GitHub repo
2. Set `publish_target: internal-feed` in `workflow_dispatch` or set as default
3. The `build-and-publish.yml` job `Publish to Internal Feed` will activate

### Add pre/post-install hooks per app

Add `preInstallScript` and `postInstallScript` fields to individual app entries, then read them in `New-PSADTPackage.ps1` and inject into the template's Pre/Post-Install sections.

---

## 14. Secrets & Security Reference

| Secret | Where to set | Description |
|--------|-------------|-------------|
| `CHOCO_API_KEY` | GitHub → Settings → Secrets → Actions | Chocolatey Community API key from [community.chocolatey.org/account](https://community.chocolatey.org/account) |
| `GITHUB_TOKEN` | Auto-injected by GitHub Actions | Used for git push + PR creation. Requires `contents: write` + `pull-requests: write` |
| `GITHUB_API_KEY` | Optional — GitHub/Actions secret | GitHub PAT for `Get-GitHubRelease` to avoid 60 req/hr anonymous rate limit |
| `INTERNAL_FEED_URL` | Optional | Full URL to internal Chocolatey/NuGet feed |
| `INTERNAL_FEED_API_KEY` | Optional | API key for internal feed |

**SHA256 hash verification:**
All MSI/EXE installers sourced from Evergreen include SHA256. The PSADT template verifies this at install time:
```powershell
$actualHash = (Get-FileHash -Path $installerPath -Algorithm SHA256).Hash
if ($actualHash -ne $installerHash) { Exit-ADTScript -ExitCode 1 }
```

---

## 15. Troubleshooting Reference

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| App version resolves as `SKIPPED` | All 3 sources return nothing | Check `evergreenApp` name with `Find-EvergreenApp`; verify `githubRepo` format is `owner/repo` |
| `Get-MsiInformation` COM error | Needs Windows + WindowsInstaller COM | Only runs on Windows runner; ensure `windows-latest` |
| Template has `{{TOKEN}}` remaining | Token not in `$tokenMap` | Check value is non-null in `apps.json` / `branding.json`; Pester test will catch this |
| `choco push` fails 403 | Wrong or expired `CHOCO_API_KEY` | Regenerate key at community.chocolatey.org/account |
| PR not created | `gh` not authenticated | Verify `GITHUB_TOKEN` has `pull-requests: write` in workflow `permissions` block |
| PR created but no CI on merge | Path filter not matching | Ensure merged files are under `Apps/` — check filter `paths: - 'Apps/**'` |
| Evergreen filter returns 0 results | Wrong filter property/value | Run `Get-EvergreenApp -Name <App>` locally and inspect property names |
| GitHub rate limited for releases | Anonymous requests (60/hr) | Set `GITHUB_API_KEY` secret with a GitHub PAT |
| `Install-Module` fails in CI | PSGallery not trusted | Add `Set-PSRepository -Name PSGallery -InstallationPolicy Trusted` before installs |
