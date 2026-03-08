# 🗺️ Automated PSADT Packaging Pipeline — Flow Diagram

> Visual reference for the end-to-end pipeline lifecycle.
> Read top-to-bottom: version detection → PR branch → human review → main branch → deploy.

---

## 1️⃣ High-Level Overview

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       AUTOMATED PSADT PACKAGING PIPELINE                    │
│━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━│
│                                                                              │
│  VERSION SOURCES          PR BRANCH              MAIN BRANCH                │
│  ─────────────────        ─────────────────────  ──────────────────────     │
│  Evergreen      ─┐        ① Build Package        ⑤ Build Package           │
│  NeverGreen     ─┼──────▶ ② Real Install         ⑥ Deploy to Share         │
│  GitHub Release ─┤        ③ Capture Evidence     ⑦ MEMCM / Intune Ready    │
│  Chocolatey CLI ─┘        ④ Post PR Comment                                 │
│  (detection only)                    ⬇                                      │
│                             Human Reviews & Approves PR                     │
│                                      ⬇                                      │
│                               Merge to Main  ──────────────────────────▶   │
│                                                                              │
│  INPUTS                   GATE                   OUTPUT                     │
│  apps.json                validate-pr.yml         \\server\PSADTPackages     │
│  Azure Blob Storage        (required checks)       <App>\<Version>\          │
│  Branding/branding.json    +1 human approver       deployment-info.json      │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## 2️⃣ Version Detection — Priority Chain

```mermaid
flowchart TD
    A([apps.json Catalog]) --> B{evergreenApp\n defined?}
    B -- Yes --> C[Evergreen\nGet-EvergreenApp]
    C --> D{Result?}
    D -- ✅ Yes --> DONE([Return version + URI])
    D -- ❌ No --> E

    B -- No --> E{neverGreenApp\n defined?}
    E -- Yes --> F[NeverGreen\nGet-NeverGreenApp]
    F --> G{Result?}
    G -- ✅ Yes --> DONE
    G -- ❌ No --> H

    E -- No --> H{githubRepo\n defined?}
    H -- Yes --> I[GitHub Releases\nGet-GitHubRelease]
    I --> J{Result?}
    J -- ✅ Yes --> DONE
    J -- ❌ No --> K

    H -- No --> K{chocoId\n defined?}
    K -- Yes --> L[Chocolatey CLI\nGet-ChocoVersion\n⚠️ version only, no URI]
    L --> M{Result?}
    M -- ✅ Yes --> DONE
    M -- ❌ No --> SKIP([SKIPPED — no source resolved])

    K -- No --> SKIP

    style C fill:#4CAF50,color:#fff
    style F fill:#2196F3,color:#fff
    style I fill:#9C27B0,color:#fff
    style L fill:#FF9800,color:#fff
    style DONE fill:#4CAF50,color:#fff
    style SKIP fill:#f44336,color:#fff
```

> **Note:** Chocolatey is used for **version number detection only**. It does not provide download URLs.
> Apps resolved via Chocolatey must have their installer uploaded to Azure Blob Storage manually.

---

## 3️⃣ PR Branch — Full Lifecycle

```mermaid
flowchart TD
    A([Packaging Engineer\nuploads installer.zip\nto Azure Blob Storage]) --> B

    B([Add / update app\nin apps.json]) --> C([Raise Pull Request\nto main branch])

    C --> D[validate-pr.yml\nautomatically triggers]

    D --> E[Detect changed apps\nin PR]

    E --> F{Azure Blob\nsource?}
    F -- Yes --> G[☁️ Download installer.zip\nfrom Azure Blob Storage]
    F -- No  --> H

    G --> H[🔨 Build PSADT Package\nNew-PSADTPackage.ps1\n• Render template tokens\n• Inject branding\n• MSI metadata enrichment]

    H --> I[🧪 Pester Structural Tests\n• Schema valid\n• No unresolved tokens\n• Manifest complete]

    I --> J{Tests\npassed?}
    J -- ❌ Fail --> BLOCKED1([PR blocked\n❌ Fix issues])

    J -- ✅ Pass --> K[📦 Real PSADT Install\nDeploy-Application.ps1\n-DeploymentType Install\n-DeployMode Silent]

    K --> L[📸 Screenshot 1 — Post-Install\n📸 Screenshot 2 — Post-Install]

    L --> M[🔍 Collect Evidence\n• ARP entries\n• Shortcuts created\n• Registry keys]

    M --> N[🗑️ Real PSADT Uninstall\nDeploy-Application.ps1\n-DeploymentType Uninstall\n-DeployMode Silent]

    N --> O[📸 Screenshot 3 — Post-Uninstall\n✅ Verify removed from ARP]

    O --> P[💬 Post PR Comment\n• Results table\n• ARP evidence table\n• Shortcuts table\n• Registry table\n• Link to screenshot artifacts]

    P --> Q{All tests\npassed?}
    Q -- ❌ No --> BLOCKED2([PR blocked\n❌ Fix & re-push])
    Q -- ✅ Yes --> R([PR marked ready\n✅ Awaiting reviewer approval])

    R --> S{Human reviewer\napproves PR?}
    S -- ❌ Changes requested --> T([Developer fixes\nand re-pushes])
    T --> D
    S -- ✅ Approved --> U([MERGE to main])

    style K fill:#FF9800,color:#fff
    style L fill:#2196F3,color:#fff
    style M fill:#9C27B0,color:#fff
    style N fill:#FF9800,color:#fff
    style O fill:#2196F3,color:#fff
    style P fill:#4CAF50,color:#fff
    style U fill:#4CAF50,color:#fff
    style BLOCKED1 fill:#f44336,color:#fff
    style BLOCKED2 fill:#f44336,color:#fff
```

---

## 4️⃣ Evidence Capture — What Gets Collected

```
PSADT Install completes
         │
         ├── 📸 Screenshot: post_install_1.png   (immediately after)
         ├── 📸 Screenshot: post_install_2.png   (3s later — UI settled)
         │
         ├── 📋 ARP Scan
         │       HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*
         │       HKLM:\SOFTWARE\WOW6432Node\...\Uninstall\*
         │       → DisplayName, Publisher, Version, ProductCode, InstallDate
         │
         ├── 🗂️ Shortcut Scan
         │       %USERPROFILE%\Desktop\*.lnk
         │       %PUBLIC%\Desktop\*.lnk
         │       %APPDATA%\Microsoft\Windows\Start Menu\**\*.lnk
         │       %PROGRAMDATA%\Microsoft\Windows\Start Menu\**\*.lnk
         │       → Name, Path, Target (resolved via WScript.Shell)
         │
         └── 🗝️ Registry Scan
                 HKLM:\SOFTWARE\<AppName>\
                 HKCU:\SOFTWARE\<AppName>\
                 HKLM:\SOFTWARE\PSADTPipeline\<AppName>\
                 → All key/value pairs

PSADT Uninstall completes
         │
         ├── 📸 Screenshot: post_uninstall.png
         └── ✅ ARP re-scan — verify app is no longer present
```

---

## 5️⃣ PR Comment Structure (Auto-Posted by CI)

```
╔═══════════════════════════════════════════════════════════════════╗
║ ✅ PSADT Package Test Report: `7-Zip` v`24.08.0`                 ║
║ Source: Evergreen | Run: #42 | Tested by: CI (windows-latest)    ║
╠═══════════════════════════════════════════════════════════════════╣
║ Check                              │ Result                       ║
║ Pester structural tests            │ ✅ Passed                    ║
║ PSADT Install (exit code)          │ ✅ 0                         ║
║ App found in ARP after install     │ ✅ Yes                       ║
║ PSADT Uninstall (exit code)        │ ✅ 0                         ║
║ App removed from ARP after uninstall│ ✅ Yes                      ║
╠═══════════════════════════════════════════════════════════════════╣
║ ARP Evidence Table                                                ║
║ DisplayName │ Version │ Publisher │ InstallDate │ ProductCode     ║
║ 7-Zip 24.08 │ 24.08.0 │ Igor Pavlov│ 20260309  │ {GUID...}       ║
╠═══════════════════════════════════════════════════════════════════╣
║ Shortcuts Created                                                 ║
║ 7-Zip File Manager.lnk │ C:\ProgramData\...\7-Zip\...           ║
╠═══════════════════════════════════════════════════════════════════╣
║ 📸 Screenshots → See artifacts: psadt-test-evidence-7-Zip-42     ║
╠═══════════════════════════════════════════════════════════════════╣
║ ✅ Ready to Merge                                                 ║
║ A reviewer must approve this PR before merging to main.          ║
╚═══════════════════════════════════════════════════════════════════╝
```

---

## 6️⃣ Merge to Main — Build & Deploy

```mermaid
flowchart TD
    A([PR Merged to main]) --> B[build-and-deploy-enterprise.yml\ntriggers automatically]

    B --> C[Detect changed\nApps/ folders]

    C --> D[🧪 Run Pester Tests\n- Same structural checks\n- Fail-fast gate]

    D --> E[🔑 Azure OIDC Login\nFederated identity\nno stored credentials]

    E --> F{Installer in\nFiles/?}
    F -- No  --> G[☁️ Download installer.zip\nfrom Azure Blob Storage]
    F -- Yes --> H
    G --> H

    H[🔨 Build Full PSADT Package\n• Download installer → Files/\n• Render all 18+ tokens\n• Inject org branding\n• MSI COM introspection]

    H --> I[✅ Validate\n• Zero unresolved tokens\n• Manifest complete]

    I --> J[🌐 Connect to Network Share\n\\\\server\\PSADTPackages\n• UNC auth if needed\n• Test connectivity]

    J --> K[📤 Deploy to Network Share\n\\\\server\\PSADTPackages\\AppName\\Version\\\n• Deploy-Application.ps1\n• AppDeployToolkit/\n• Files/ ← installer\n• deployment-info.json]

    K --> L[📋 Write deployment-info.json\n• MEMCM install command\n• Intune install command\n• ProductCode\n• ContentSourcePath]

    L --> M[🏷️ GitHub Release\n• Tag: AppName-vVersion\n• Body: share path + install cmds\n• Build number + actor]

    M --> DONE([✅ Done!\nPackage ready for MEMCM / Intune])

    style E fill:#0078D4,color:#fff
    style G fill:#0078D4,color:#fff
    style K fill:#4CAF50,color:#fff
    style DONE fill:#4CAF50,color:#fff
```

---

## 7️⃣ Network Share → MEMCM / Intune

```
\\fileserver\PSADTPackages\
└── 7-Zip\
    └── 24.08.0\
        ├── Deploy-Application.ps1       ← Run this
        ├── package-manifest.json
        ├── deployment-info.json         ← Copy values from here
        ├── AppDeployToolkit\
        │   └── AppDeployToolkitLogo.png ← Org logo
        ├── Files\
        │   └── 7z2408-x64.msi           ← Installer (from Azure Blob)
        └── SupportFiles\

       ┌────────────────────────────────────────────────────────┐
       │                    MEMCM / ConfigMgr                   │
       │  Content Source   : \\fileserver\PSADTPackages\7-Zip\  │
       │  Install Program  : powershell.exe -ExecutionPolicy    │
       │                     Bypass -File Deploy-Application.ps1│
       │                     -DeploymentType Install            │
       │                     -DeployMode Silent                 │
       │  Detection Method : MSI ProductCode {GUID}            │
       └────────────────────────────────────────────────────────┘

       ┌────────────────────────────────────────────────────────┐
       │               Microsoft Intune (Win32 App)             │
       │  Step 1: IntuneWinAppUtil.exe                          │
       │          -c \\server\PSADTPackages\7-Zip\24.08.0       │
       │          -s Deploy-Application.ps1 -o C:\Output        │
       │  Step 2: Upload Deploy-Application.intunewin           │
       │  Install cmd: (same as MEMCM above)                    │
       │  Detection: MSI ProductCode {GUID}                     │
       └────────────────────────────────────────────────────────┘
```

---

## 8️⃣ Complete Lifecycle Timeline

```
Day 0 (Once):
  - Configure Azure Blob Storage container: psadt-packages
  - Configure network share: \\server\PSADTPackages
  - Set GitHub Secrets (Azure OIDC, share credentials)
  - Set branch protection: require validate-pr + 1 approver

Day N — New App or New Version:
  ┌──────────────────────────────────────────────────────┐
  │  PACKAGING ENGINEER                                  │
  │                                                      │
  │  1. Download installer from vendor                   │
  │  2. Upload to Azure Blob:                            │
  │       .\Scripts\Publish-InstallerToBlob.ps1          │
  │       -AppName '7-Zip' -Version '24.09.0'           │
  │       -InstallerPath '.\7z2409-x64.msi'             │
  │  3. Update apps.json (or auto-updated by nightly CI) │
  │  4. Raise Pull Request to main                       │
  └──────────────────────────────────────────────────────┘
                         │
                         ▼
  ┌──────────────────────────────────────────────────────┐
  │  CI (validate-pr.yml) — AUTOMATIC                    │
  │                                                      │
  │  5. Download installer from Azure Blob               │
  │  6. Build PSADT package                              │
  │  7. REAL Install → screenshots + ARP evidence        │
  │  8. REAL Uninstall → verify removed                  │
  │  9. Post evidence comment on PR                      │
  └──────────────────────────────────────────────────────┘
                         │
                         ▼
  ┌──────────────────────────────────────────────────────┐
  │  REVIEWER (Human)                                    │
  │                                                      │
  │  10. Review PR comment (test results + screenshots)  │
  │  11. Optionally test in lab environment              │
  │  12. Approve PR (GitHub review approval)             │
  │  13. Merge to main                                   │
  └──────────────────────────────────────────────────────┘
                         │
                         ▼
  ┌──────────────────────────────────────────────────────┐
  │  CI (build-and-deploy-enterprise.yml) — AUTOMATIC    │
  │                                                      │
  │  14. Download from Azure Blob                        │
  │  15. Build final PSADT package                       │
  │  16. Deploy to \\server\PSADTPackages\7-Zip\24.09.0  │
  │  17. Create GitHub Release                           │
  └──────────────────────────────────────────────────────┘
                         │
                         ▼
  ┌──────────────────────────────────────────────────────┐
  │  SCCM / INTUNE ADMIN                                 │
  │                                                      │
  │  18. Open deployment-info.json                       │
  │  19. Copy ContentSourcePath, InstallProgram,         │
  │      UninstallProgram, DetectionMethod               │
  │  20. Create MEMCM Application OR                     │
  │      Create Intune Win32 App                         │
  │  21. Deploy to collections/groups                    │
  └──────────────────────────────────────────────────────┘
```

---

## 9️⃣ Data Sources & Roles At-a-Glance

| Component | Role | Who configures |
|-----------|------|---------------|
| `apps.json` | Master app catalog | Packaging Engineer |
| `Branding/branding.json` | Org logo, name, support details | IT Admin (once) |
| Azure Blob Storage | Installer file repository | Packaging Engineer (per release) |
| `Evergreen` module | Version/URI auto-detection (1st source) | Automatic |
| `NeverGreen` module | Version/URI auto-detection (2nd source) | Automatic |
| `Get-GitHubRelease.ps1` | Version/URI auto-detection (3rd source) | Automatic |
| `Get-ChocoVersion.ps1` | Version detection only (4th source) | Automatic |
| GitHub Actions Runner | Build + test environment | CI/CD system |
| `validate-pr.yml` | Full install/uninstall test gate | Triggers automatically |
| `build-and-deploy-enterprise.yml` | Final build + network share deploy | Triggers on merge |
| Network Share | Final package storage | IT Admin (configure once) |
| MEMCM / Intune | App distribution to endpoints | SCCM/Intune Admin |

---

*Generated: 2026-03-09 | Pipeline version: v2.0 (Enterprise PSADT-only, Azure Blob + Network Share)*
