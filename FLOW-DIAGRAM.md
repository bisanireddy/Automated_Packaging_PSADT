# 🗺️ Automated PSADT Packaging Pipeline — Flow Diagram

> Visual reference for the complete lifecycle: from version detection to MEMCM/Intune deployment.

---

## 1️⃣ High-Level Overview

```
┌────────────────────────────────────────────────────────────────────────────┐
│                   AUTOMATED PSADT PACKAGING PIPELINE v3.0                 │
│━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━│
│                                                                             │
│  VERSION DETECTION         PR BRANCH TEST         MAIN BRANCH DEPLOY      │
│  ─────────────────         ──────────────────      ───────────────────     │
│  ① Git check first    →   ③ Build PSADT pkg  →   ⑦ Build PSADT pkg      │
│  ② Evergreen          →   ④ Real Install     →   ⑧ Deploy to share      │
│     NeverGreen             ⑤ Screenshots +         ⑨ MEMCM/Intune ready  │
│     GitHub Releases         ARP + Shortcuts                                 │
│     Chocolatey CLI          Registry evidence                               │
│  (no Choco publishing)  →  ⑥ Post PR comment                             │
│                                    ⬇                                       │
│                          👤 Human reviews & approves                       │
│                                    ⬇                                       │
│                          ✅ Merge to main ─────────────────────────────► │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 2️⃣ APPID Convention

Every package gets a structured unique identifier used in MEMCM, Intune, registry, and audit logs:

```
<vendor>_<app>_<version>_<lang>_<source>_<revision>[_licensed][_clinical]
```

```
google_chrome_124.0.6367.82_en_auto_r1
│       │       │              │    │  │ └─ r1=first packaging, r2=re-package same version
│       │       │              │    │  └─── source: auto=pipeline detected, manual=Azure Blob upload
│       │       │              │    └────── ISO 639-1 language code
│       │       │              └─────────── numeric version (max 4 segments)
│       │       └────────────────────────── sanitized app name
│       └────────────────────────────────── sanitized vendor name (corp suffixes stripped)
└────────────────────────────────────────── (all lowercase, underscore-delimited)

adobe_acrobatreader_24.3.0_en_auto_r1_licensed
epic_epicemr_2024.1.0_en_manual_r1_licensed_clinical
microsoft_vscode_1.88.1_en_auto_r2              ← same version, re-packaged
siemens_syngo_2024.1.0_en_manual_r1_clinical
```

| Flag | When added | Set in |
|------|-----------|--------|
| `_licensed` | App requires license key | `"isLicensed": true` in apps.json |
| `_clinical` | Used in clinical/healthcare | `"isClinical": true` in apps.json |
| `manual` source | Installer uploaded to Azure Blob | Detected automatically |
| `auto` source | Evergreen/NeverGreen/GitHub/Choco | Detected automatically |

---

## 3️⃣ Version Detection Flow

```mermaid
flowchart TD
    A([apps.json Catalog]) --> B

    B{Step 0:\nGit check —\nversion in repo?}
    B -- ✅ Exists --> C([Mark AlreadyPackaged\nWill become -r2 if re-packaged])
    B -- ❌ Not found --> D

    C --> D{evergreenApp\ndefined?}
    D -- Yes --> E["🟢 Evergreen\nGet-EvergreenApp"]
    E --> F{Result?}
    F -- ✅ --> DONE
    F -- ❌ --> G

    D -- No --> G{neverGreenApp\ndefined?}
    G -- Yes --> H["🔵 NeverGreen\nGet-NeverGreenApp"]
    H --> I{Result?}
    I -- ✅ --> DONE
    I -- ❌ --> J

    G -- No --> J{githubRepo\ndefined?}
    J -- Yes --> K["🟣 GitHub Releases\nGet-GitHubRelease"]
    K --> L{Result?}
    L -- ✅ --> DONE
    L -- ❌ --> M

    J -- No --> M{chocoId\ndefined?}
    M -- Yes --> N["🟡 Chocolatey CLI\nGet-ChocoVersion\n⚠️ version only, no URI"]
    N --> O{Result?}
    O -- ✅ --> DONE
    O -- ❌ --> SKIP

    M -- No --> SKIP([⛔ SKIPPED\nNo source resolved])
    DONE([✅ Return version + URI\n→ Build PSADT package])

    style E fill:#4CAF50,color:#fff
    style H fill:#2196F3,color:#fff
    style K fill:#9C27B0,color:#fff
    style N fill:#FF9800,color:#fff
    style DONE fill:#4CAF50,color:#fff
    style SKIP fill:#f44336,color:#fff
    style C fill:#009688,color:#fff
```

> **Chocolatey** = version detection ONLY. When only Choco resolves a version and no URI exists,
> upload the installer manually: `.\Scripts\Publish-InstallerToBlob.ps1`

---

## 4️⃣ Folder Naming — Sanitization

```
Vendor:  'Google LLC'           →  google           (strip LLC, lowercase)
         'Microsoft Corporation' →  microsoft        (strip Corporation)
         'Igor Pavlov'           →  igorpavlov       (remove space)
         'Zoom Video Comms Inc.'  →  zoomvideo        (strip Inc., lowercase)

App:     'Google Chrome'        →  googlechrome      (remove space)
         '7-Zip (x64)'          →  7-zip             (strip parenthetical)
         'Visual C++'           →  visualc           (strip ++)

Version: '24.08.0-beta1'        →  24.8.0            (numeric only, remove leading zeros)
         'v1.2.3.4.5.6'         →  1.2.3.4           (strip v, max 4 segments)
         '124.0.6367.82'        →  124.0.6367.82     (valid — keep as-is)

Path:    Apps/google/chrome/124.0.6367.82/
         Apps/igorpavlov/7-zip/24.8.0/
         Apps/epic/epicemr/2024.1.0-r2/     ← re-packaged same version
```

---

## 5️⃣ PR Branch — Full Testing Lifecycle

```mermaid
flowchart TD
    A([Packager uploads\ninstaller.zip to Azure Blob]) --> B
    B([Raise Pull Request to main]) --> C

    C[validate-pr.yml\nautomatically triggers] --> D[Detect changed apps in PR]
    D --> E{Azure Blob\nsource?}
    E -- Yes --> F[☁️ Download installer.zip\nfrom Azure Blob]
    E -- No  --> G
    F --> G[🔨 Build PSADT Package\n• Token rendering\n• Org branding\n• APPID generated]

    G --> H[🧪 Pester Structural Tests\n• Schema valid\n• No unresolved tokens\n• Manifest complete]
    H --> HFAIL{Pass?}
    HFAIL -- ❌ --> BLOCK1([PR blocked: fix tests])
    HFAIL -- ✅ --> I

    I["📦 REAL Install\npowershell.exe -File Deploy-Application.ps1\n-DeploymentType Install -DeployMode Silent"]
    I --> J[📸 Screenshot 1 — post-install\n📸 Screenshot 2 — post-install]
    J --> K["🔍 Collect Evidence\n• ARP entries (ProductCode, Publisher, Version)\n• Shortcuts (Desktop + Start Menu)\n• Registry keys (app-specific hives)"]
    K --> L["🗑️ REAL Uninstall\n-DeploymentType Uninstall -DeployMode Silent"]
    L --> M[📸 Screenshot 3 — post-uninstall\n✅ Verify removed from ARP]

    M --> N["💬 Post PR Comment\n• ✅/❌ Results table\n• ARP evidence table\n• Shortcuts table\n• Registry table\n• Screenshot artifact link"]

    N --> O{All tests passed?}
    O -- ❌ --> BLOCK2([PR blocked: fix & re-push])
    O -- ✅ --> P([PR ready ✅\nAwaiting human approval])

    P --> Q{👤 Reviewer\napproves?}
    Q -- Changes requested --> R([Developer fixes\n→ re-push → re-test])
    R --> C
    Q -- ✅ Approved --> MERGE([MERGE to main])

    style I fill:#FF9800,color:#fff
    style J fill:#2196F3,color:#fff
    style K fill:#9C27B0,color:#fff
    style L fill:#FF9800,color:#fff
    style M fill:#2196F3,color:#fff
    style N fill:#4CAF50,color:#fff
    style MERGE fill:#4CAF50,color:#fff
    style BLOCK1 fill:#f44336,color:#fff
    style BLOCK2 fill:#f44336,color:#fff
```

---

## 6️⃣ Evidence Captured on PR

```
After PSADT Install:
  📸 post_install_1.png   → immediately after install
  📸 post_install_2.png   → 3s pause, UI settled
  📸 arp_after_install.png

  📋 ARP entries:
     HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*
     HKLM:\SOFTWARE\WOW6432Node\...\Uninstall\*
     → DisplayName, Publisher, Version, ProductCode, InstallDate

  🗂️ Shortcuts found:
     %PUBLIC%\Desktop\*.lnk
     %APPDATA%\Microsoft\Windows\Start Menu\**\*.lnk
     → Name, Full Path, Resolved Target

  🗝️ Registry keys:
     HKLM:\SOFTWARE\<AppName>\
     HKLM:\SOFTWARE\PSADTPipeline\<AppName>\
     → Key name + value

After PSADT Uninstall:
  📸 post_uninstall.png
  ✅ ARP re-scan → confirm app is GONE
```

---

## 7️⃣ PR Comment Preview

```
╔══════════════════════════════════════════════════════════════════════╗
║ ✅ PSADT Package Test Report: `7-Zip` v`24.8.0`                     ║
║ APPID: igorpavlov_7-zip_24.8.0_en_auto_r1                           ║
║ Source: Evergreen | Run: #42 | Tested by: CI (windows-latest)       ║
╠══════════════════════════════════════════════════════════════════════╣
║ CHECK                              RESULT                            ║
║ Pester structural tests            ✅ Passed                         ║
║ PSADT Install exit code            ✅ 0                              ║
║ App found in ARP after install     ✅ Yes                            ║
║ PSADT Uninstall exit code          ✅ 0                              ║
║ App removed from ARP               ✅ Yes                            ║
╠══════════════════════════════════════════════════════════════════════╣
║ ARP: 7-Zip 24.8.0 | Igor Pavlov | 20260309 | {23170F69-...}        ║
║ Shortcut: 7-Zip File Manager.lnk → C:\Program Files\7-Zip\7zFM.exe ║
╠══════════════════════════════════════════════════════════════════════╣
║ 📸 Screenshots → artifact: psadt-test-evidence-7-Zip-42             ║
╠══════════════════════════════════════════════════════════════════════╣
║ ✅ Ready to Merge — reviewer must approve PR before merge to main   ║
╚══════════════════════════════════════════════════════════════════════╝
```

---

## 8️⃣ Merge to Main — Build & Deploy

```mermaid
flowchart TD
    A([PR Merged to main]) --> B[build-and-deploy-enterprise.yml\nautomatically triggers]
    B --> C[Detect changed Apps/ folders]
    C --> D[🔑 Azure OIDC Login\nFederated identity — no stored creds]
    D --> E[☁️ Download installer.zip\nfrom Azure Blob Storage]
    E --> F[🔨 Build Full PSADT Package\n• APPID generated\n• All tokens rendered\n• Org branding injected]
    F --> G[✅ Validate: zero unresolved tokens]
    G --> H[🌐 Connect to network share]
    H --> I["📤 Deploy to Network Share\n\\\\server\\PSADTPackages\\<vendor>\\<app>\\<version>\\"]
    I --> J["📋 Write deployment-info.json\n• MEMCM content source\n• Install / Uninstall commands\n• ProductCode GUID\n• APPID"]
    J --> K[🏷️ GitHub Release\n• Tag: <AppName>-v<Version>\n• Share path in body\n• MEMCM + Intune commands]
    K --> DONE(["✅ Package ready!\n MEMCM + Intune can now consume it"])

    style D fill:#0078D4,color:#fff
    style E fill:#0078D4,color:#fff
    style I fill:#4CAF50,color:#fff
    style DONE fill:#4CAF50,color:#fff
```

---

## 9️⃣ Network Share → MEMCM / Intune

```
\\fileserver\PSADTPackages\
└── google\
    └── chrome\
        └── 124.0.6367.82\
            ├── Deploy-Application.ps1
            ├── package-manifest.json
            ├── deployment-info.json         ← copy values into MEMCM/Intune from here
            ├── AppDeployToolkit\
            │   └── AppDeployToolkitLogo.png ← org logo
            └── Files\
                └── googlechrome.msi

APPID in package-manifest.json:
  google_chrome_124.0.6367.82_en_auto_r1

╔════════════════════════════════════════════════════════════════╗
║                      MEMCM / ConfigMgr                        ║
║  Content Source : \\server\PSADTPackages\google\chrome\...   ║
║  Install Cmd    : powershell.exe -ExecutionPolicy Bypass      ║
║                   -File "Deploy-Application.ps1"              ║
║                   -DeploymentType Install -DeployMode Silent  ║
║  Detection      : MSI ProductCode {GUID}                      ║
╚════════════════════════════════════════════════════════════════╝

╔════════════════════════════════════════════════════════════════╗
║              Microsoft Intune (Win32 App)                      ║
║  1. IntuneWinAppUtil.exe -c \\server\...\chrome\124.0...      ║
║     -s Deploy-Application.ps1 -o C:\output                    ║
║  2. Upload Deploy-Application.intunewin                        ║
║  3. Install/Uninstall commands = same as MEMCM above          ║
║  4. Detection = MSI ProductCode {GUID}                        ║
╚════════════════════════════════════════════════════════════════╝
```

---

## 🔟 Complete Day-N Timeline

```
── PACKAGER ──────────────────────────────────────────────────────────
  Day N, 9:00am:
  1. Download installer from vendor site
  2. Upload to Azure Blob:
       .\Scripts\Publish-InstallerToBlob.ps1
       -AppName 'GoogleChrome' -Version '125.0.0.0'
       -InstallerPath '.\googlechrome_125.msi'
  3. Update apps.json (or version auto-detected by nightly Check)
  4. Raise Pull Request → main

── CI (validate-pr.yml) — AUTOMATIC ──────────────────────────────────
  4 minutes later:
  5.  Download installer from Azure Blob
  6.  Build PSADT package (APPID: google_chrome_125.0_en_auto_r1)
  7.  Pester structural tests
  8.  REAL Install → 2× screenshots + ARP + shortcuts + registry
  9.  REAL Uninstall → verify removed
  10. Post evidence comment on PR

── REVIEWER — HUMAN ──────────────────────────────────────────────────
  Day N, 11:00am:
  11. Review PR comment (pass/fail table + ARP + screenshots)
  12. Optionally test in lab
  13. Approve PR
  14. Merge

── CI (build-and-deploy-enterprise.yml) — AUTOMATIC ──────────────────
  Triggered by merge:
  15. Download from Azure Blob
  16. Build final PSADT package
  17. Deploy to \\server\PSADTPackages\google\chrome\125.0\
  18. GitHub Release created

── SCCM / INTUNE ADMIN ───────────────────────────────────────────────
  Day N, 2:00pm:
  19. Open deployment-info.json
  20. Copy APPID, ContentSourcePath, InstallProgram, DetectionMethod
  21. Create MEMCM Application or Intune Win32 App
  22. Deploy to collections / groups
```

---

*Generated: 2026-03-09 | Pipeline version: v3.0 — APPID v2 with licensed/clinical flags*
