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

**Title:** `[Auto] Google Chrome updated to v124.0.6367.82`

**Body contains:**

| Field | Value |
|-------|-------|
| App | Google Chrome |
| New Version | 124.0.6367.82 |
| Download URL | https://dl.google.com/... |
| SHA256 | ABC123... |
| Source | Evergreen |
| Silent Args | `/qn /norestart ALLUSERS=1` |

**Checklist for the reviewer:**
- [ ] Verify installer downloads correctly
- [ ] Test silent install in your test environment
- [ ] Approve and merge to trigger publish

> [!WARNING]
> Only merge to `main` when you have tested the package. The merge **immediately triggers a publish** to Chocolatey.

---

## 🚀 Station 4 — Publishing

When the PR is merged to `main`, GitHub Actions automatically:

```
1. Detects which Apps/<Name>/<Version>/ folders changed
2. Runs the Pester test suite → fails fast if anything is broken
3. Builds a Chocolatey .nupkg:
   └── Wraps the PSADT Deploy-Application.ps1 inside Chocolatey's tools/ folder
   └── Generates a .nuspec (package spec) with metadata
   └── Runs: choco pack → GoogleChrome.124.0.6367.82.nupkg
4. Publishes:
   └── choco push → Chocolatey Community Repository
   └── (or your internal feed if configured)
5. Creates a GitHub Release with the .nupkg attached
```

### How Chocolatey and PSADT work together

```
choco install googlechrome
       │
       └─▶ Calls chocolateyInstall.ps1 (generated)
                   │
                   └─▶ Calls Deploy-Application.ps1
                               │
                               └─▶ Full PSADT logic runs
                                   (dialogs, logging, hash check, etc.)
```

> [!NOTE]
> Chocolatey is just the **transport layer** — it handles distribution and versioning. All actual installation logic lives in the PSADT script, giving you full enterprise-grade deployment capabilities.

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

### 3. GitHub Secrets you must set

Go to your repo → **Settings → Secrets and variables → Actions**:

| Secret Name | What it's for | Required? |
|-------------|--------------|-----------|
| `CHOCO_API_KEY` | Publishing to Chocolatey Community | ✅ Yes |
| `GITHUB_API_KEY` | Avoids GitHub rate limits (60 req/hr anonymous) | Recommended |
| `INTERNAL_FEED_URL` | If using a private NuGet/Chocolatey feed | Optional |
| `INTERNAL_FEED_API_KEY` | API key for internal feed | Optional |

---

## 🧪 How Testing Works

Every time a PR is merged and a package is built, Pester tests run automatically **before** anything is published. If any test fails, the publish is blocked.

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

## 🔁 The Complete Automated Cycle

```
MONDAY NIGHT  │  Tuesday 6 AM     │  Tuesday (you)     │  Tuesday CI
──────────────┼───────────────────┼────────────────────┼───────────────
You add        │  Cron fires       │  PR arrives in     │  On merge:
"Notepad3"     │  Get-AppVersions  │  your Inbox        │
to apps.json   │  → v6.7.1 found   │                    │  Pester tests
               │                   │  You review:       │  choco pack
git push       │  New-PSADTPackage │  ✅ URL works      │  choco push
               │  → package built  │  ✅ silent tested  │
               │                   │                    │  GitHub Release
               │  Auto PR opened   │  → Merge           │  created ✅
               │  "[Auto] Notepad3 │                    │
               │   v6.7.1"         │                    │
```

---

## 🛠️ Troubleshooting Quick Reference

| What you see | Why it happens | How to fix |
|-------------|---------------|-----------|
| App shows `SKIPPED` in logs | None of the 3 sources returned a result | Run `Find-EvergreenApp -Name 'AppName'` to check spelling; verify `githubRepo` is `owner/repo` format |
| Template has `{{TOKEN}}` remaining | A field in `apps.json` or `branding.json` is null | Check for missing/null fields, re-run `New-PSADTPackage.ps1 -Force` |
| `choco push` fails with 403 | API key is wrong or expired | Get a new key from community.chocolatey.org/account |
| GitHub PR not created | `gh` CLI not authenticated | Workflow needs `contents: write` + `pull-requests: write` permissions |
| MSI inspection fails | Download timed out or MSI requires elevated access | Non-fatal — pipeline uses catalog defaults and continues |
| CI fails on Pester tests | Something broke in apps.json or template | Run `Invoke-Pester .\Tests\ -Output Detailed` locally to see which test failed |
| GitHub rate limit hit | Too many anonymous API calls | Set `GITHUB_API_KEY` secret with a GitHub Personal Access Token |

---

## 📁 How Packages Are Stored in Git

Each app version lives in its own folder — this gives you a **complete history** of every package ever built:

```
Apps/
├── 7-Zip/
│   ├── 24.07.0/        ← previous version (archived)
│   └── 24.08.0/        ← current version
├── GoogleChrome/
│   └── 124.0.6367.82/
├── Pandoc/
│   └── 3.6.2/
└── VSCode/
    └── 1.88.1/
```

> [!TIP]
> To see what changed between two versions of a package, use:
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
