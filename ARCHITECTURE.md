# 📦 Automated PSADT Packaging Pipeline — Architecture Guide

> Plain-English guide for application packaging engineers and IT administrators.
> For visual flow diagrams, see [FLOW-DIAGRAM.md](./FLOW-DIAGRAM.md).

---

## 🎯 What This Pipeline Does

Automates the full lifecycle of enterprise Windows application packaging:

| Stage | What happens |
|-------|-------------|
| **Version Detection** | Evergreen → NeverGreen → GitHub Releases → Chocolatey CLI (4 sources, auto-fallback) |
| **PR Branch Test** | Real install + uninstall on Windows runner, screenshots, ARP, shortcuts, registry captured |
| **Human Gate** | Reviewer sees evidence — must approve PR before merge |
| **Network Share Deploy** | PSADT package copied to `\\server\PSADTPackages\` for MEMCM / Intune |

---

## 🗂️ Canonical Folder Structure

Every package lives at a predictable, machine-readable path:

```
Apps/
└── <vendorfolder>/          ← lowercase, corp suffixes stripped
    └── <appfolder>/         ← lowercase, no special chars
        └── <versionfolder>/ ← numeric only, max 4 segments
            ├── Deploy-Application.ps1
            ├── package-manifest.json
            ├── AppDeployToolkit/    ← PSADT runtime + org logo
            ├── Files/               ← installer (from Azure Blob or URI)
            └── SupportFiles/
```

### Folder Sanitization Rules

| Input | Output | Rule applied |
|-------|--------|-------------|
| `Google LLC` | `google` | Strip `LLC`, lowercase |
| `Microsoft Corporation` | `microsoft` | Strip `Corporation`, lowercase |
| `Igor Pavlov` | `igorpavlov` | Remove space, lowercase |
| `Adobe Systems Incorporated` | `adobesystems` | Strip `Incorporated`, lowercase |
| `7-Zip (x64)` | `7-zip` | Strip parenthetical, lowercase |
| `Google Chrome` | `googlechrome` | Remove space, lowercase |
| `Visual C++ Redistributable` | `visualcredistributable` | Strip `++`, lowercase |
| `24.08.0-beta1` | `24.8.0` | Numeric prefix only, remove leading zeros |
| `v1.2.3.4.5.6` | `1.2.3.4` | Strip `v`, max 4 segments |

Script: `Scripts/ConvertTo-PSADTFolderName.ps1`

---

## 🏷️ APPID — Unique Package Identifier

Every PSADT package gets a structured APPID used throughout MEMCM object names, Intune app names, registry keys, and audit logs.

### Format

```
<vendor>_<app>_<version>_<lang>_<source>_<revision>[_licensed][_clinical]
```

| Segment | Description | Example |
|---------|-------------|---------|
| `vendor` | Sanitized vendor folder name | `google` |
| `app` | Sanitized app folder name | `chrome` |
| `version` | Numeric version (max 4 segments) | `124.0.6367.82` |
| `lang` | ISO 639-1 two-letter language code | `en` |
| `source` | `auto` = detected by pipeline; `manual` = uploaded to Azure Blob | `auto` |
| `revision` | `r1` = first packaging; `r2`, `r3` = re-package same version | `r1` |
| `_licensed` | *(optional)* Appended when `isLicensed: true` in apps.json | |
| `_clinical` | *(optional)* Appended when `isClinical: true` in apps.json | |

### APPID Examples

```
google_chrome_124.0.6367.82_en_auto_r1
microsoft_vscode_1.88.1_en_auto_r1
microsoft_vscode_1.88.1_en_auto_r2          ← same version, re-packaged
adobe_acrobatreader_24.3.0_en_auto_r1_licensed
epic_epicemr_2024.1.0_en_manual_r1_licensed_clinical
siemens_syngo_2024.1.0_en_manual_r1_clinical
```

> **Note on `_licensed` and `_clinical`**: These flags are supported in the code today but are **optional** — only set them in `apps.json` when you need them. They allow MEMCM/Intune admins to filter apps by compliance category at a glance.

---

## 📋 apps.json — App Catalog

The master list of apps to track and package.

### Field Reference

```jsonc
{
  // REQUIRED
  "name": "GoogleChrome",                    // Internal name (no spaces)
  "vendor": "Google LLC",                    // Will be sanitized for folder/APPID
  "installType": "MSI",                      // MSI | EXE | MSIX
  "silentArgs": "/qn /norestart ALLUSERS=1",
  "uninstallArgs": "/qn /norestart",
  "description": "Google Chrome browser.",

  // VERSION SOURCES (at least one required — priority: Evergreen → NeverGreen → githubRepo → chocoId)
  "evergreenApp": "GoogleChrome",            // Evergreen module app name
  "evergreenFilter": { "Architecture": "x64", "Channel": "stable" },
  "neverGreenApp": null,                     // NeverGreen app name
  "githubRepo": null,                        // "owner/repo" for GitHub Releases
  "chocoId": "googlechrome",                 // Chocolatey ID (version DETECTION only)

  // OPTIONAL
  "language": "en",        // ISO 639-1 2-letter code. Default: "en"
  "isLicensed": false,     // true → appends _licensed to APPID
  "isClinical": false,     // true → appends _clinical to APPID
  "azureBlobPath": null,   // "packages/AppName/Version/installer.zip" (overrides URI)
  "directDownloadUri": null // direct HTTPS download URL override
}
```

### Version Source Priority

```
1. evergreenApp  → Get-EvergreenApp  (most reliable — vendor API)
2. neverGreenApp → Get-NeverGreenApp (web scrape fallback)
3. githubRepo    → Get-GitHubRelease (for GitHub-hosted apps)
4. chocoId       → Get-ChocoVersion  (version number only — no download URI)
```

> **Chocolatey note**: When only `chocoId` resolves a version and no URI is available,
> the installer must be manually uploaded to Azure Blob Storage first.

---

## 🔁 Revision (R2/R3) Logic

If you re-package a version that already exists in Git:

```
Apps/google/chrome/124.0.6367.82/       ← already exists (r1)
                                           ↓ pipeline detects conflict
Apps/google/chrome/124.0.6367.82-r2/   ← created automatically
```

APPID becomes: `google_chrome_124.0.6367.82_en_auto_r2`
`{{RELEASE_VERSION}}` becomes: `124.0.6367.82-r2`

The revision is detected by `Get-PSADTPackagePath` in `ConvertTo-PSADTFolderName.ps1`.

---

## 🔢 New PSADT Tokens

All tokens are injected into `Deploy-Application.ps1` from the template:

| Token | Example Value | Description |
|-------|--------------|-------------|
| `{{APP_NAME}}` | `Google Chrome` | Display name |
| `{{APP_VENDOR}}` | `Google LLC` | Publisher name |
| `{{APP_VERSION}}` | `124.0.6367.82` | Resolved version |
| `{{APP_ID}}` | `google_chrome_124.0.6367.82_en_auto_r1` | Full APPID |
| `{{RELEASE_VERSION}}` | `124.0.6367.82` or `124.0.6367.82-r2` | With revision suffix |
| `{{REVISION}}` | `r1` | Packaging revision |
| `{{VENDOR_FOLDER}}` | `google` | Sanitized vendor name |
| `{{APP_FOLDER}}` | `chrome` | Sanitized app name |
| `{{VERSION_FOLDER}}` | `124.0.6367.82` | Numeric-only version |
| `{{PRODUCT_CODE}}` | `{8237...-...}` | MSI ProductCode GUID |
| `{{ORG_NAME}}` | `Acme Corp IT` | From branding.json |
| `{{SUPPORT_EMAIL}}` | `it@acme.com` | From branding.json |

---

## ⚙️ Station 1 — Version Detection

`Scripts/Get-AppVersions.ps1` runs for each app in `apps.json`:

```
Step 0: Check Git      → Does Apps/<vendor>/<app>/<version>/ already exist?
                         YES  → mark AlreadyPackaged, will become R2 if re-run
                         NO   → proceed to external version sources

Step 1: Evergreen      → Get-EvergreenApp (vendor CDN APIs)
Step 2: NeverGreen     → Get-NeverGreenApp (web scraping)
Step 3: GitHub Release → Get-GitHubRelease from bisanireddy/ChocolateyPackages
Step 4: Chocolatey CLI → Get-ChocoVersion (version number only, no URI)

Fallback: SKIPPED — no source found. Add to Azure Blob manually.
```

---

## ⚙️ Station 2 — Package Generation

`Scripts/New-PSADTPackage.ps1` builds the PSADT folder structure:

1. Calculates canonical path using `ConvertTo-PSADTFolderName.ps1`
2. Detects revision (R1/R2/R3)
3. Generates APPID with source, language, licensed, clinical flags
4. Copies PSADT toolkit (`PSAppDeployToolkit` module)
5. Injects org logo from `Branding/branding.json`
6. Renders `Deploy-Application.ps1` from template (18+ token substitutions)
7. Optionally downloads installer from Azure Blob (`Get-AzureBlobInstaller.ps1`)
8. Introspects MSI metadata (`Get-MsiInformation` from ChocolateyPackages)
9. Writes `package-manifest.json` with full metadata

---

## ⚙️ Station 3 — PR Branch Testing (validate-pr.yml)

Called on every PR to `main`. Performs **real** install + uninstall:

```
1. Detect which apps changed in the PR
2. Download installer from Azure Blob (if blob-sourced)
3. Build full PSADT package (New-PSADTPackage.ps1)
4. Run Pester structural tests
5. REAL Install → Deploy-Application.ps1 -DeploymentType Install -DeployMode Silent
6. 📸 2× Screenshots — post-install state
7. Collect: ARP entries, new shortcuts, registry keys
8. REAL Uninstall → Deploy-Application.ps1 -DeploymentType Uninstall -DeployMode Silent
9. 📸 Screenshot — post-uninstall state
10. Verify app is REMOVED from ARP
11. Upload 6-screenshot bundle as GitHub Actions artifact
12. Post detailed PR comment: results table + ARP table + shortcuts + registry
13. Block merge if any test fails
14. Human reviewer must APPROVE → then merge is allowed
```

---

## ⚙️ Station 4 — Network Share Deploy (build-and-deploy-enterprise.yml)

Triggered on merge to `main`:

```
1. Azure OIDC login (no stored credentials)
2. Download installer.zip from Azure Blob Storage
3. Build full PSADT package (same as Station 2)
4. Connect to UNC network share
5. Deploy to \\server\PSADTPackages\<vendor>\<app>\<version>\
6. Write deployment-info.json (MEMCM + Intune install commands)
7. Create GitHub Release with share path and install commands
```

### Network Share Folder Layout

```
\\server\PSADTPackages\
└── google\
    └── chrome\
        └── 124.0.6367.82\
            ├── Deploy-Application.ps1
            ├── package-manifest.json
            ├── deployment-info.json       ← Copy values from here into MEMCM/Intune
            ├── AppDeployToolkit\
            │   └── AppDeployToolkitLogo.png
            └── Files\
                └── googlechrome.msi
```

### MEMCM / ConfigMgr Setup

| Field | Value |
|-------|-------|
| Content Source | `\\server\PSADTPackages\google\chrome\124.0.6367.82` |
| Install Program | `powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Install -DeployMode Silent` |
| Uninstall Program | `... -DeploymentType Uninstall -DeployMode Silent` |
| Detection Method | MSI ProductCode `{GUID from deployment-info.json}` |

### Intune (Win32 App) Setup

```
1. IntuneWinAppUtil.exe -c \\server\PSADTPackages\google\chrome\124.0.6367.82 -s Deploy-Application.ps1 -o C:\output
2. Upload Deploy-Application.intunewin
3. Install command:   powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Install -DeployMode Silent
4. Uninstall command: powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Uninstall -DeployMode Silent
5. Detection:         MSI ProductCode from deployment-info.json
```

---

## 🔑 Required GitHub Secrets

| Secret | What it is |
|--------|-----------|
| `AZURE_CLIENT_ID` | App Registration client ID (for OIDC) |
| `AZURE_TENANT_ID` | Azure AD tenant ID |
| `AZURE_SUBSCRIPTION_ID` | Azure subscription ID |
| `AZURE_STORAGE_ACCOUNT` | Storage account name |
| `AZURE_BLOB_SAS_TOKEN` | SAS token (PR validation only) |
| `NETWORK_SHARE_USERNAME` | Service account for `\\server\PSADTPackages` |
| `NETWORK_SHARE_PASSWORD` | Password for above |

**Repo Variable** (not a secret):
- `PSADT_NETWORK_SHARE` = `\\fileserver\PSADTPackages`

---

## 🔧 Script Quick Reference

| Script | Run by | Purpose |
|--------|--------|---------|
| `Get-AppVersions.ps1` | CI nightly | Git-check → version detection (4 sources) |
| `ConvertTo-PSADTFolderName.ps1` | Other scripts | Name sanitizer + APPID generator |
| `New-PSADTPackage.ps1` | CI + engineer | Build PSADT package folder |
| `Get-AzureBlobInstaller.ps1` | CI | Download installer.zip from Azure Blob |
| `Publish-InstallerToBlob.ps1` | **Engineer** | Upload installer.zip to Azure Blob |
| `Test-PSADTPackage.ps1` | CI PR | Real install + evidence capture |
| `Invoke-ScreenCapture.ps1` | `Test-PSADTPackage.ps1` | Take PNG screenshots |
| `Get-InstallEvidence.ps1` | `Test-PSADTPackage.ps1` | ARP + shortcut + registry query |
| `Publish-ToNetworkShare.ps1` | CI main | Copy package to network share |
| `Get-ChocoVersion.ps1` | `Get-AppVersions.ps1` | 4th version source (detect only) |
| `au_extensions.psm1` | All scripts | Module exporting all utility functions |

---

## 🛠️ Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| App shows `SKIPPED` in logs | No version source resolved | Add evergreenApp / githubRepo / chocoId |
| Same version creates R2 unexpectedly | Base version already in Git | Expected behaviour — R2 = re-packaging of same version |
| `APPID` contains wrong language | `language` field missing in apps.json | Add `"language": "en"` to the app entry |
| Azure Blob download fails | Blob path doesn't exist | Upload with `Publish-InstallerToBlob.ps1` first |
| PR test fails: ARP not found | Install exited non-zero | Check `InstallExitCode` in PR comment |
| Network share inaccessible | Runner can't reach UNC path | Use self-hosted runner on internal network |
| Unresolved `{{TOKEN}}` in script | Missing field in apps.json or branding.json | Check for null values in both files |

---

*Last updated: 2026-03-09 | Pipeline version: v3.0*
