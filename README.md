# Automated PSADT Packaging Pipeline

> **Automated application packaging factory** — detects new software versions via Evergreen & NeverGreen, generates branded PSADT v4 packages, and publishes to Chocolatey Community or an internal feed via GitHub Actions CI/CD.

---

## 🏗️ Architecture

```mermaid
graph TD
    A[apps.json Catalog] --> B[Nightly: version-check.yml]
    B --> C{New Version?}
    C -- Yes --> D[New-PSADTPackage.ps1]
    D --> E[Branded PSADT Package]
    E --> F[Feature Branch + PR]
    F --> G{Merge to main}
    G --> H[build-and-publish.yml]
    H --> I[New-ChocoPackage.ps1]
    I --> J[.nupkg]
    J --> K[Chocolatey Community / Internal Feed]
    J --> L[GitHub Release]
```

---

## 🚀 Quick Start

### 1. Prerequisites

| Tool | Install |
|------|---------|
| PowerShell 7+ | [Download](https://github.com/PowerShell/PowerShell/releases) |
| Git | `winget install Git.Git` |
| Chocolatey | [chocolatey.org/install](https://chocolatey.org/install) |
| GitHub CLI | `winget install GitHub.cli` |

### 2. Clone & Configure

```powershell
git clone https://github.com/<YOUR-ORG>/Automated_Packaging_PSADT.git
cd Automated_Packaging_PSADT
```

Edit **`Branding\branding.json`** with your org details:

```json
{
  "orgName": "Contoso IT",
  "supportEmail": "helpdesk@contoso.com",
  "helpdeskUrl": "https://helpdesk.contoso.com",
  "helpdeskPhone": "+1-800-000-0000",
  "logoPath": "Branding\\logo.png"
}
```

Replace `Branding\logo.png` with your org logo (PNG, 200×55px recommended).

### 3. Configure GitHub Secrets

Go to **Settings → Secrets and variables → Actions** and add:

| Secret | Description |
|--------|-------------|
| `CHOCO_API_KEY` | Your Chocolatey Community API key from [chocolatey.org/account](https://community.chocolatey.org/account) |
| `INTERNAL_FEED_URL` | *(Optional)* Internal Chocolatey/NuGet feed URL |
| `INTERNAL_FEED_API_KEY` | *(Optional)* Internal feed API key |

---

## 📋 Adding a New Application

### Step 1 — Add to `apps.json`

```json
{
  "name": "Notepad3",
  "chocoId": "notepad3",
  "vendor": "Rizonesoft",
  "evergreenApp": null,
  "evergreenFilter": null,
  "neverGreenApp": "Notepad3",
  "installType": "EXE",
  "silentArgs": "/VERYSILENT /NORESTART",
  "uninstallArgs": "/VERYSILENT /NORESTART",
  "description": "Notepad3 is a fast and light-weight Scintilla-based text editor."
}
```

**Tip**: Find the `evergreenApp` name by running:

```powershell
Install-Module Evergreen -Force
Find-EvergreenApp -Name 'Notepad'
```

### Step 2 — Test locally

```powershell
# Install required modules
Install-Module Evergreen, NeverGreen, PSAppDeployToolkit -Scope CurrentUser -Force

# Resolve the version
.\Scripts\Get-AppVersions.ps1 -AppName 'Notepad3'

# Generate a PSADT package
$app = .\Scripts\Get-AppVersions.ps1 -AppName 'Notepad3'
.\Scripts\New-PSADTPackage.ps1 -AppInfo $app[0]

# Build .nupkg
.\Scripts\New-ChocoPackage.ps1 -PackagePath ".\Apps\Notepad3\$($app.Version)"
```

### Step 3 — Commit and open a PR

The nightly workflow opens PRs automatically. For manual entry:

```powershell
git checkout -b add/Notepad3
git add apps.json Apps/Notepad3/
git commit -m "feat(package): add Notepad3"
git push origin add/Notepad3
gh pr create --base main --title "Add: Notepad3 package"
```

---

## 🔄 Pipeline Overview

### Nightly Version Check (`version-check.yml`)

| Step | What Happens |
|------|-------------|
| ⏰ Trigger | Daily 06:00 UTC + manual `workflow_dispatch` |
| 🔍 Detect | Runs `Invoke-VersionCheck.ps1` — queries Evergreen/NeverGreen for all apps |
| 🆕 Generate | Creates new PSADT package in `Apps/<Name>/<Version>/` |
| 🌿 Branch | Commits to `auto/update-<app>-<version>` branch |
| 📝 PR | Opens PR with version diff table for review |

### Build & Publish (`build-and-publish.yml`)

| Step | What Happens |
|------|-------------|
| 🔀 Trigger | Merge to `main` touching `Apps/**` path |
| 🔎 Detect | Identifies which `Apps/<Name>/<Version>/` folders changed |
| 🧪 Test | Runs Pester unit tests |
| 📦 Pack | Calls `New-ChocoPackage.ps1` → produces `.nupkg` |
| 🚀 Publish | Pushes to Chocolatey Community (or internal feed) |
| 🏷️ Release | Creates GitHub Release with `.nupkg` attached |

---

## 🏃 Manual Workflows

### Trigger a version check for one app

```powershell
# Local
.\Scripts\Invoke-VersionCheck.ps1 -AppName 'GoogleChrome' -DryRun

# Via GitHub Actions UI
gh workflow run version-check.yml -f app_name=GoogleChrome -f dry_run=true
```

### Build a specific package

```powershell
gh workflow run build-and-publish.yml -f app_name=7-Zip -f app_version=24.08.0 -f publish_target=none
```

---

## 📁 Repository Structure

```
├── .github/
│   └── workflows/
│       ├── version-check.yml       # Nightly version detection + PR
│       └── build-and-publish.yml   # Build + Chocolatey publish
├── Apps/                           # Generated packages (one folder per version)
│   └── <AppName>/<Version>/
│       ├── Deploy-Application.ps1  # Branded PSADT script
│       ├── package-manifest.json   # Version metadata
│       ├── AppDeployToolkit/       # PSADT toolkit files
│       ├── Files/                  # Installer files
│       └── SupportFiles/
├── Branding/
│   ├── branding.json               # Org branding config
│   └── logo.png                    # Org logo
├── Scripts/
│   ├── Get-AppVersions.ps1         # Evergreen + NeverGreen resolver
│   ├── New-PSADTPackage.ps1        # PSADT package generator
│   ├── New-ChocoPackage.ps1        # Chocolatey .nupkg builder
│   └── Invoke-VersionCheck.ps1     # Nightly orchestrator
├── Templates/
│   ├── Deploy-Application.ps1.tmpl # PSADT template with {{tokens}}
│   └── chocolateyInstall.ps1.tmpl  # Chocolatey install template
├── Tests/
│   └── Pipeline.Tests.ps1          # Pester v5 test suite
└── apps.json                       # Master app catalog
```

---

## 🧪 Running Tests

```powershell
Install-Module Pester -MinimumVersion 5.0 -Force
Invoke-Pester .\Tests\Pipeline.Tests.ps1 -Output Detailed
```

---

## 📜 Supported Install Types

| Type | Silent Args Style | Notes |
|------|------------------|-------|
| `MSI` | `/qn /norestart` | Uses `Execute-ADTMsi` / `Remove-ADTMSIApplications` |
| `EXE` | `/VERYSILENT /S` etc | Uses `Execute-ADTProcess` |
| `MSIX` | N/A | Uses `Add-AppxPackage` |

---

## ❓ Troubleshooting

| Issue | Fix |
|-------|-----|
| Evergreen app name not found | Run `Find-EvergreenApp -Name '...' \| Select-Object Application` |
| `choco push` fails | Verify `CHOCO_API_KEY` secret and that the package ID is approved on Chocolatey |
| PR not created | Ensure `gh auth login` ran successfully; check `GITHUB_TOKEN` permissions (`contents: write`, `pull-requests: write`) |
| Template tokens not replaced | Check `New-PSADTPackage.ps1` output for warnings; verify all fields in `apps.json` |

---

## 🤝 Contributing

1. Fork the repo
2. Add/update apps in `apps.json`
3. Run tests: `Invoke-Pester .\Tests\`
4. Open a PR — CI will build and validate automatically

---

*Maintained by the IT Packaging Team | Generated by Automated PSADT Packaging Pipeline*
