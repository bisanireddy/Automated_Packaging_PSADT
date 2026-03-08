# 📦 How the Automated PSADT Packaging Pipeline Works

> A plain-English guide for application packaging engineers and IT administrators.

---

## 🎯 What Problem Does This Solve?

Manually packaging software is slow and error-prone:
- You have to find the download URL yourself
- You have to check for new versions yourself
- Each package needs the same boilerplate PSADT script, manually filled in
- Publishing to Chocolatey is a manual step

**This pipeline does all of that automatically.** You define an app once in a catalog file, and the system handles everything else — forever.

---

## 🗺️ The Big Picture

Think of the pipeline as a **factory assembly line** with four stations:

```
┌──────────────┐    ┌──────────────┐    ┌──────────────┐    ┌──────────────┐
│   STATION 1  │    │   STATION 2  │    │   STATION 3  │    │   STATION 4  │
│              │    │              │    │              │    │              │
│  🔍 Detect   │───▶│  🔨 Build    │───▶│  ✅ Review   │───▶│  🚀 Publish  │
│  New Version │    │  PSADT Pkg   │    │  (GitHub PR) │    │  to Choco    │
│              │    │              │    │              │    │              │
│  Runs nightly│    │  Auto-branded│    │  Human checks│    │  On merge    │
└──────────────┘    └──────────────┘    └──────────────┘    └──────────────┘
```

The whole cycle — from "new version exists" to "published on Chocolatey" — requires **one human action**: approving a pull request.

---

## 🗂️ Key Files at a Glance

| File | What it is | Who touches it |
|------|-----------|----------------|
| `apps.json` | Your list of managed apps | **You** — add apps here |
| `Branding/branding.json` | Org logo, name, support email | **You** — set once |
| `Scripts/Get-AppVersions.ps1` | Finds latest version for each app | Runs automatically |
| `Scripts/New-PSADTPackage.ps1` | Builds the PSADT deployment package | Runs automatically |
| `Scripts/New-ChocoPackage.ps1` | Creates the Chocolatey `.nupkg` | Runs automatically |
| `Scripts/Invoke-VersionCheck.ps1` | Nightly "brain" — detects changes, opens PRs | Runs on schedule |
| `Templates/Deploy-Application.ps1.tmpl` | PSADT script blueprint | Edit if you need custom install steps |
| `.github/workflows/version-check.yml` | GitHub Actions: nightly check | Configure schedule here |
| `.github/workflows/build-and-publish.yml` | GitHub Actions: build + publish | Configure publish target here |

---

## 📋 Station 1 — Detecting New Versions

Every night at 6 AM UTC, the pipeline asks: *"Is there a newer version of any app?"*

### Where it looks (in priority order)

```
App in apps.json
       │
       ▼
① Evergreen ──── Uses the vendor's own API feed
       │         Most reliable. Covers 400+ apps.
       │ (not found)
       ▼
② NeverGreen ─── Scrapes the vendor's website
       │         Fallback for apps not in Evergreen.
       │ (not found)
       ▼
③ GitHub Releases ─ Calls the GitHub API
                  For apps distributed via GitHub.
                  Add "githubRepo": "owner/repo" to apps.json.
```

> [!TIP]
> To find if an app is in Evergreen, run:
> ```powershell
> Find-EvergreenApp -Name 'Chrome' | Select-Object Application, Name
> ```

### What it returns

For each app, the resolver produces:

```
App: Google Chrome
Version: 124.0.6367.82
Download URL: https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi
SHA256: ABC123...
Source: Evergreen
```

---

## 🔍 Bonus: Reading the MSI Directly

For **MSI installers**, the pipeline goes one step further — it actually opens the installer file and reads its internal database to get ground-truth metadata.

### What it extracts (via Windows COM)

| MSI Property | Example | Why it matters |
|-------------|---------|----------------|
| `ProductCode` | `{75BDEFC7-6E84-55FF-...}` | Used for silent uninstall — this GUID is the "official" ID |
| `Manufacturer` | `Igor Pavlov` | The real vendor name, not what you typed in apps.json |
| `ProductVersion` | `24.08.0` | The exact version Windows registers — might differ from Evergreen's string |

> [!NOTE]
> If MSI inspection fails for any reason (e.g. download is slow), the pipeline continues using the catalog defaults. It never blocks on this step.

---

## 🔨 Station 2 — Building the PSADT Package

Once a new version is detected, the pipeline builds a complete PSADT v4 deployment package.

### What gets created

```
Apps/
└── GoogleChrome/
    └── 124.0.6367.82/
        ├── Deploy-Application.ps1   ← The main script (fully populated)
        ├── package-manifest.json    ← Snapshot of all metadata
        ├── AppDeployToolkit/
        │   ├── AppDeployToolkitLogo.png  ← YOUR org logo
        │   └── ... (PSADT v4 toolkit files)
        ├── Files/                   ← Installer goes here (if pre-downloaded)
        └── SupportFiles/            ← Config files, license keys, etc.
```

### How the script gets populated

The `Deploy-Application.ps1` you see in each app folder is **not hand-written**. It's generated from a blueprint (`Templates/Deploy-Application.ps1.tmpl`) with placeholders that get filled in automatically:

```
{{APP_NAME}}      → Google Chrome
{{APP_VERSION}}   → 124.0.6367.82
{{APP_VENDOR}}    → Google LLC         ← from MSI database
{{SILENT_ARGS}}   → /qn /norestart ALLUSERS=1
{{INSTALLER_URI}} → https://dl.google.com/...
{{INSTALLER_HASH}}→ ABC123...          ← verified at install time
{{ORG_NAME}}      → Contoso IT         ← from branding.json
{{SUPPORT_EMAIL}} → helpdesk@contoso.com
{{HELPDESK_URL}}  → https://helpdesk.contoso.com
{{PRODUCT_CODE}}  → {GUID}             ← from MSI database, used for uninstall
...and 8 more
```

> [!IMPORTANT]
> **Zero tokens should remain** in the rendered script. The Pester tests verify this automatically — any `{{TOKEN}}` left unreplaced will fail the CI build.

### What the generated script does at install time

```
1. Show welcome dialog → user can defer up to 3 times
2. Close conflicting processes (e.g. old Chrome windows)
3. Show progress bar: "Downloading Google Chrome..."
4. Download installer from vendor URL
5. Verify SHA256 hash → abort if mismatch (security check)
6. Show progress bar: "Installing Google Chrome..."
7. Run silent install (MSI: msiexec, EXE: process, MSIX: Add-AppxPackage)
8. Show completion dialog with org support contact info
```

### Branding in the UI

Every dialog shown to the user displays your org's branding:
- **Your logo** at the top (replaces PSADT default banner)
- **Your org name** in dialog titles
- **Your helpdesk URL + phone** in the completion/error messages

---

## ✅ Station 3 — Human Review via Pull Request

After generating the package, the pipeline **does not auto-merge**. It opens a GitHub Pull Request for a human to review.

### What the PR looks like

**Title:** `[Auto] Google Chrome updated## 🚀 Station 4 — Enterprise Publish (PSADT → Azure Blob → Network Share → MEMCM/Intune)

> [!IMPORTANT]
> This is the **enterprise publish path** — designed for organizations using **MEMCM (ConfigMgr)** and **Microsoft Intune** instead of (or alongside) Chocolatey.

### The Two-Path Architecture

```
                        ┌──────── Chocolatey Path ──────────┐
                        │  .nupkg → choco push → community  │
                        └───────────────────────────────────┘

Apps/<Name>/<Version>/ ──┤
                        └──────── Enterprise Path ───────────────────────────┐
                                                                              │
  Azure Blob Storage            Network Share              MEMCM / Intune     │
  ┌───────────────────┐   CI   ┌──────────────────┐       ┌──────────────┐  │
  │ packages/         │  ────▶ │ \\server\PSADTPkg │ ────▶ │  ConfigMgr  │  │
  │  7-Zip/           │        │  7-Zip\24.08.0\  │       │  Intune     │  │
  │    24.08.0/       │        │    Deploy-App.ps1 │       └──────────────┘  │
  │      installer.zip│        │    AppDeployToolkit│                         │
  └───────────────────┘        │    Files\ (MSI)   │                         │
                               └──────────────────┘                          │
                                                                              │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Step-by-step: What happens when a PR is merged

```
1. 🔎 CI detects changed Apps/<Name>/<Version>/ folders
2. 🧪 Pester tests run → blocks if any fail
3. 🔑 Login to Azure (OIDC / federated, no stored secrets)
4. ☁️ Download installer.zip from Azure Blob Storage
        packages/<AppName>/<Version>/installer.zip
5. 📦 Extract zip → place installer in Files/ folder
6. 🔨 Build full PSADT package (rendered template + org branding + MSI metadata)
7. ✅ Validate: no unresolved {{TOKENS}}, manifest valid
8. 📤 Copy package to network share:
        \\fileserver\PSADTPackages\<AppName>\<Version>\
9. 📋 Write deployment-info.json with MEMCM + Intune commands
10. 🏷️ Create GitHub Release (links to share path, build number)
```

---

## ☁️ Azure Blob Storage — How Installer Files Are Stored

### Blob path convention

```
Container: psadt-packages
│
└── packages/
    ├── 7-Zip/
    │   ├── 24.07.0/
    │   │   ├── installer.zip    ← contains: 7z2407-x64.msi
    │   │   └── metadata.json    ← who uploaded, when
    │   └── 24.08.0/
    │       ├── installer.zip
    │       └── metadata.json
    ├── GoogleChrome/
    │   └── 124.0.6367.82/
    │       └── installer.zip    ← contains: ChromeSetup.msi + corp-settings.mst
    └── OfficeProPlus/
        └── 2024.0/
            └── installer.zip    ← can contain multiple files (setup.exe + config.xml)
```

### How to upload a new installer (packaging engineer)

```powershell
# Upload a single MSI
.\Scripts\Publish-InstallerToBlob.ps1 `
    -AppName '7-Zip' `
    -Version '24.08.0' `
    -InstallerPath 'C:\Downloads\7z2408-x64.msi'

# Upload MSI + MST transform + config file together
.\Scripts\Publish-InstallerToBlob.ps1 `
    -AppName 'OfficeApp' -Version '2.0.1' `
    -InstallerPath 'C:\Downloads\setup.msi' `
    -SupportFiles @('C:\Downloads\settings.mst', 'C:\Downloads\config.xml')
```

The script will:
1. Zip all files into `installer.zip`
2. Upload to `packages/<AppName>/<Version>/installer.zip`
3. Print the next steps (add to apps.json, raise PR)

> [!TIP]
> You can also manually upload via Azure Portal or Azure Storage Explorer — just follow the `packages/<AppName>/<Version>/installer.zip` naming convention.

---

## 🧪 PR Validation — Automated Testing Before Merge

The `validate-pr.yml` workflow runs **automatically every time a PR is raised** to `main`. It acts as a gate — the PR cannot be merged until all checks pass.

### What the PR validation does

```
PR raised to main
       │
       ▼
① Detect which apps changed in this PR
       │
       ▼
② For each changed app:
   ┌──────────────────────────────────────────┐
   │ a. If from Azure Blob → download installer│
   │ b. Generate PSADT package locally         │
   │ c. Run Pester test suite                  │
   │ d. Check: zero unresolved {{TOKENS}}      │
   │ e. Check: package-manifest.json exists    │
   └──────────────────────────────────────────┘
       │
       ▼
③ Post result comment on the PR:
```

**PR comment on success:**
```
✅ Package Validation: `7-Zip` 24.08.0

| Check          | Result                  |
|----------------|-------------------------|
| Pester Tests   | ✅ Passed               |
| Token Rendering| ✅ No unresolved tokens |
| Manifest       | ✅ Valid                |

This package is ready to merge. On merge, the full PSADT package
will be built and deployed to the network share.
```

**PR comment on failure:**
```
❌ Package Validation: `7-Zip` 24.08.0

| Check          | Result        |
|----------------|---------------|
| Pester Tests   | ❌ Failed     |
| Token Rendering| ❌ Check logs |

Fix the issues above before merging.
```

---

## 🌐 Network Share — What Gets Deployed There

After the enterprise CI/CD runs, the network share path contains a **complete, self-contained PSADT package**:

```
\\fileserver\PSADTPackages\
└── 7-Zip\
    └── 24.08.0\
        ├── Deploy-Application.ps1       ← Ready to run
        ├── package-manifest.json        ← Package metadata
        ├── deployment-info.json         ← MEMCM + Intune config (auto-generated)
        ├── AppDeployToolkit\
        │   ├── AppDeployToolkitLogo.png ← Your org logo
        │   └── ... (PSADT v4 toolkit)
        ├── Files\
        │   └── 7z2408-x64.msi           ← Installer (from Azure Blob)
        └── SupportFiles\               ← Config, transforms, etc.
```

### The `deployment-info.json` (auto-generated)

```json
{
  "AppName": "7-Zip",
  "Version": "24.08.0",
  "ProductCode": "{GUID-HERE}",
  "NetworkSharePath": "\\\\fileserver\\PSADTPackages\\7-Zip\\24.08.0",
  "DeployedBy": "CI-Pipeline",
  "DeployedOn": "2026-03-08T18:05:00Z",
  "MEMCM": {
    "ContentSourcePath": "\\\\fileserver\\PSADTPackages\\7-Zip\\24.08.0",
    "InstallProgram": "powershell.exe -ExecutionPolicy Bypass -File \"Deploy-Application.ps1\" -DeploymentType Install -DeployMode Silent",
    "UninstallProgram": "powershell.exe -ExecutionPolicy Bypass -File \"Deploy-Application.ps1\" -DeploymentType Uninstall -DeployMode Silent",
    "DetectionMethod": "Registry / ProductCode: {GUID-HERE}"
  },
  "Intune": {
    "InstallCommand": "powershell.exe -ExecutionPolicy Bypass -File \"Deploy-Application.ps1\" -DeploymentType Install -DeployMode Silent",
    "UninstallCommand": "powershell.exe -ExecutionPolicy Bypass -File \"Deploy-Application.ps1\" -DeploymentType Uninstall -DeployMode Silent",
    "DetectionRule": "MSI ProductCode: {GUID-HERE}"
  }
}
```

---

## 🖥️ Configuring in MEMCM (ConfigMgr)

Use the values from `deployment-info.json` to quickly configure the app:

| MEMCM Field | Value |
|------------|-------|
| **Content Source** | `\\fileserver\PSADTPackages\7-Zip\24.08.0` |
| **Install Program** | `powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Install -DeployMode Silent` |
| **Uninstall Program** | `powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Uninstall -DeployMode Silent` |
| **Detection Method** | MSI Product Code: `{GUID from deployment-info.json}` |
| **Max Run Time** | 30–60 minutes |
| **Estimated Install Time** | 5–15 minutes |

> [!TIP]
> Use **`-DeployMode NonInteractive`** for deployments to servers or `Task Sequence` steps. Use **`-DeployMode Silent`** for standard software center deployments.

---

## 📱 Configuring in Microsoft Intune (Win32 App)

### Step 1 — Prepare the `.intunewin` file

```powershell
# Run IntuneWinAppUtil from your local machine (not from the CI runner)
IntuneWinAppUtil.exe `
    -c "\\fileserver\PSADTPackages\7-Zip\24.08.0" `
    -s "Deploy-Application.ps1" `
    -o "C:\IntuneOutput"
# Output: Deploy-Application.intunewin
```

### Step 2 — Upload to Intune

In the Microsoft Intune admin center:

| Intune Field | Value |
|-------------|-------|
| **App type** | Windows app (Win32) |
| **App package file** | `Deploy-Application.intunewin` |
| **Install command** | `powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Install -DeployMode Silent` |
| **Uninstall command** | `powershell.exe -ExecutionPolicy Bypass -File "Deploy-Application.ps1" -DeploymentType Uninstall -DeployMode Silent` |
| **Install behavior** | System |
| **Device restart behavior** | Determine behavior based on return codes |
| **Detection rule** | MSI: Product code from `deployment-info.json` |

---

## ⚙️ Your Configuration Points

### 1. Adding a new app — edit `apps.json`

```json
{
  "name":           "Notepad++",
  "chocoId":        "notepadplusplus",
  "vendor":         "Don Ho",
  "evergreenApp":   "NotepadPlusPlus",
  "evergreenFilter": { "Architecture": "x64" },
  "neverGreenApp":  null,
  "githubRepo":     null,
  "installType":    "EXE",
  "silentArgs":     "/S",
  "uninstallArgs":  "/S",
  "description":    "Notepad++ text editor"
}
```

**For a GitHub-hosted app** (no Evergreen support), use `githubRepo` instead:

```json
{
  "name":        "Pandoc",
  "githubRepo":  "jgm/pandoc",
  "installType": "MSI",
  "silentArgs":  "/qn /norestart"
}
```

### 2. Setting your branding — edit `Branding/branding.json`

```json
{
  "orgName":      "Contoso IT",
  "supportEmail": "helpdesk@contoso.com",
  "helpdeskUrl":  "https://helpdesk.contoso.com",
  "helpdeskPhone":"+1-800-000-0000",
  "logoPath":     "Branding\\logo.png"
}
```

Replace `Branding/logo.png` with your org logo (**200×55px PNG** works best).

### 3. GitHub Secrets and Variables to configure

Go to your repo → **Settings → Secrets and variables → Actions**:

**Secrets:**

| Name | What it's for | Required? |
|------|--------------|-----------|
| `AZURE_CLIENT_ID` | Entra ID App Registration Client ID (OIDC) | ✅ Enterprise path |
| `AZURE_TENANT_ID` | Your Azure AD tenant ID | ✅ Enterprise path |
| `AZURE_SUBSCRIPTION_ID` | Azure Subscription ID | ✅ Enterprise path |
| `AZURE_BLOB_SAS_TOKEN` | SAS Token for Az Blob (alternative to OIDC) | Optional |
| `AZURE_STORAGE_KEY` | Storage key (alternative to OIDC) | Optional |
| `NETWORK_SHARE_USERNAME` | Service account for UNC share write access | If share requires auth |
| `NETWORK_SHARE_PASSWORD` | Password for share service account | If share requires auth |
| `CHOCO_API_KEY` | Chocolatey Community API key | For Choco publish path |

**Variables (non-secret):**

| Name | Example value | Purpose |
|------|--------------|---------|
| `PSADT_NETWORK_SHARE` | `\\fileserver\PSADTPackages` | UNC path for package deployment |
| `AZURE_STORAGE_ACCOUNT` | `mycompanystorage` | Azure Storage Account name |

---

## 🧪 How Testing Works

Every time a PR is raised or a package is built, Pester tests run automatically **before** anything is deployed. If any test fails, the deployment is blocked.

### What the tests check

| Test | What it verifies |
|------|----------------|
| `apps.json schema` | Every app has required fields, no duplicate IDs, at least one data source |
| `branding.json` | All required fields are filled in |
| `Template completeness` | All 18 `{{TOKEN}}` placeholders exist in the blueprint |
| `Package rendering` | Generated `Deploy-Application.ps1` has no unreplaced tokens |
| `Manifest written` | `package-manifest.json` contains the correct version |
| `Script syntax` | All PowerShell scripts parse without errors |

**Run locally:**
```powershell
Install-Module Pester -MinimumVersion 5.0 -Force
Invoke-Pester .\Tests\Pipeline.Tests.ps1 -Output Detailed
```

---

## 🔁 The Complete Enterprise Cycle

```
             Packaging Engineer          CI Automation (GitHub Actions)
             ──────────────────          ──────────────────────────────

STEP 1       Upload installer.zip
             to Azure Blob Storage
             .\Scripts\Publish-InstallerToBlob.ps1

STEP 2       Add/update app in
             apps.json + raise PR

STEP 3                                  validate-pr.yml fires:
                                        → Download installer.zip from Blob
                                        → Build PSADT package locally
                                        → Run all Pester tests
                                        → Check zero unresolved tokens
                                        → Post ✅/❌ comment on PR

STEP 4       Review PR comment
             ✅ Tests pass
             Test in lab if needed
             → Approve & merge to main

STEP 5                                  build-and-deploy-enterprise.yml fires:
                                        → Azure OIDC login
                                        → Download installer.zip from Blob
                                        → Build full branded PSADT package
                                        → Deploy to \\server\PSADTPackages\App\Ver\
                                        → Write deployment-info.json
                                        → Create GitHub Release

STEP 6       Open MEMCM/Intune
             Copy values from:
             deployment-info.json
             → ContentSourcePath
             → InstallProgram
             → DetectionMethod
```

---

## 🛠️ Troubleshooting Quick Reference

| What you see | Why it happens | How to fix |
|-------------|---------------|-----------|
| App shows `SKIPPED` in logs | None of the 3 sources returned a result | Run `Find-EvergreenApp -Name 'AppName'`; verify `githubRepo` is `owner/repo` |
| Template has `{{TOKEN}}` remaining | A field in `apps.json` or `branding.json` is null | Check for missing/null fields; re-run `New-PSADTPackage.ps1 -Force` |
| `Get-AzureBlobInstaller` fails | Blob path doesn't exist | Check path: `packages/<AppName>/<Version>/installer.zip` in the container |
| Azure auth fails in CI | OIDC not configured | Set `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` secrets |
| Cannot reach network share | Runner can't resolve UNC path | Check VPN/ExpressRoute between GitHub runner and your network; or use a self-hosted runner |
| `Deploy-Application.ps1` not running silently | `-DeployMode` not set | Always include `-DeployMode Silent` or `-DeployMode NonInteractive` in MEMCM/Intune commands |
| Intune detection rule not matching | ProductCode empty in manifest | MSI inspection failed — check if installer URL was reachable at build time |
| CI fails on Pester tests | Something broke in apps.json or template | Run `Invoke-Pester .\Tests\ -Output Detailed` locally |
| GitHub rate limit hit | Too many anonymous API calls | Set `GITHUB_API_KEY` secret |

---

## 📁 How Packages Are Stored in Git

Each app version lives in its own folder — this gives you a **complete audit history**:

```
Apps/
├── 7-Zip/
│   ├── 24.07.0/        ← previous version (archived)
│   └── 24.08.0/        ← current version (with Files/ containing installer)
├── GoogleChrome/
│   └── 124.0.6367.82/
├── Pandoc/
│   └── 3.6.2/
└── VSCode/
    └── 1.88.1/
```

> [!TIP]
> To see what changed between two package versions:
> ```powershell
> git diff Apps/7-Zip/24.07.0/Deploy-Application.ps1 Apps/7-Zip/24.08.0/Deploy-Application.ps1
> ```

---

## 🧩 Which Utility Scripts Come From the ChocolateyPackages Repo?

Three scripts were ported directly from [`bisanireddy/ChocolateyPackages`](https://github.com/bisanireddy/ChocolateyPackages/tree/master/scripts):

| Script | What it does in this pipeline |
|--------|-------------------------------|
| `Get-MsiInformation.ps1` | Reads MSI database (ProductCode, Manufacturer, Version) via Windows COM |
| `Get-GitHubRelease.ps1` | Fetches latest release info from any GitHub repo's API |
| `Update-OnETagChanged.ps1` | Detects changes in static download URLs via HTTP ETag headers |

They're loaded via `au_extensions.psm1` — a module wrapper that makes them available to all pipeline scripts with a single `Import-Module` call.

---

*Last updated: 2026-03-08 | Maintained by the IT Packaging Team*

