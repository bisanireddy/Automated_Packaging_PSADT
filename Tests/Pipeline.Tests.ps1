#Requires -Module Pester

<#
.SYNOPSIS
    Pester tests for the Automated PSADT Packaging Pipeline.
#>

BeforeAll {
    $repoRoot   = (Resolve-Path "$PSScriptRoot\..").Path
    $scriptsDir = Join-Path $repoRoot 'Scripts'
    $appsJson   = Join-Path $repoRoot 'apps.json'
    $brandingJson = Join-Path $repoRoot 'Branding\branding.json'
    $template   = Join-Path $repoRoot 'Templates\Deploy-Application.ps1.tmpl'
}

Describe 'apps.json structure' {
    BeforeAll { $catalog = Get-Content $appsJson -Raw | ConvertFrom-Json }

    It 'Should contain at least one app' {
        $catalog.Count | Should -BeGreaterThan 0
    }

    It 'Every app should have required fields' {
        foreach ($app in $catalog) {
            $app.name        | Should -Not -BeNullOrEmpty
            $app.chocoId     | Should -Not -BeNullOrEmpty
            $app.vendor      | Should -Not -BeNullOrEmpty
            $app.installType | Should -BeIn @('MSI', 'EXE', 'MSIX')
            $app.silentArgs  | Should -Not -BeNullOrEmpty
        }
    }

    It 'Every app should have at least one source (evergreenApp or neverGreenApp)' {
        foreach ($app in $catalog) {
            ($app.evergreenApp -or $app.neverGreenApp) | Should -Be $true -Because "App '$($app.name)' needs evergreenApp or neverGreenApp"
        }
    }

    It 'No duplicate app names' {
        $names = $catalog | Select-Object -ExpandProperty name
        $names.Count | Should -Be ($names | Select-Object -Unique).Count
    }

    It 'No duplicate chocoId values' {
        $ids = $catalog | Select-Object -ExpandProperty chocoId
        $ids.Count | Should -Be ($ids | Select-Object -Unique).Count
    }
}

Describe 'branding.json structure' {
    BeforeAll { $branding = Get-Content $brandingJson -Raw | ConvertFrom-Json }

    It 'Should have all required branding fields' {
        $branding.orgName       | Should -Not -BeNullOrEmpty
        $branding.supportEmail  | Should -Not -BeNullOrEmpty
        $branding.helpdeskUrl   | Should -Not -BeNullOrEmpty
        $branding.logoPath      | Should -Not -BeNullOrEmpty
    }
}

Describe 'Deploy-Application.ps1.tmpl template' {
    BeforeAll { $content = Get-Content $template -Raw }

    It 'Should contain all required placeholder tokens' {
        $requiredTokens = @(
            '{{APP_NAME}}', '{{APP_VERSION}}', '{{APP_VENDOR}}',
            '{{INSTALL_TYPE}}', '{{SILENT_ARGS}}', '{{UNINSTALL_ARGS}}',
            '{{ORG_NAME}}', '{{SUPPORT_EMAIL}}', '{{HELPDESK_URL}}',
            '{{INSTALLER_FILE}}', '{{INSTALLER_URI}}'
        )
        foreach ($token in $requiredTokens) {
            $content | Should -Match ([regex]::Escape($token)) -Because "Template must contain token $token"
        }
    }

    It 'Should contain Install, Uninstall, and Repair sections' {
        $content | Should -Match 'deploymentType.*Install'
        $content | Should -Match 'deploymentType.*Uninstall'
        $content | Should -Match 'deploymentType.*Repair'
    }
}

Describe 'New-PSADTPackage.ps1 token rendering' {
    BeforeAll {
        $tmpDir = Join-Path $env:TEMP "PSADTTest-$(Get-Random)"
        $null = New-Item -Path $tmpDir -ItemType Directory -Force

        $testApp = [PSCustomObject]@{
            AppName       = 'TestApp'
            ChocoId       = 'testapp'
            Vendor        = 'Test Vendor Inc.'
            Version       = '1.2.3'
            URI           = 'https://example.com/testapp-1.2.3.msi'
            SHA256        = 'ABCDEF1234567890'
            InstallType   = 'MSI'
            SilentArgs    = '/qn /norestart'
            UninstallArgs = '/qn /norestart'
            Description   = 'Test application'
            Source        = 'Evergreen'
        }

        & "$scriptsDir\New-PSADTPackage.ps1" `
            -AppInfo $testApp `
            -AppsRootPath $tmpDir `
            -Force

        $deployScript = Join-Path $tmpDir "TestApp\1.2.3\Deploy-Application.ps1"
        $script:generatedContent = if (Test-Path $deployScript) { Get-Content $deployScript -Raw } else { '' }
        $script:tmpDir = $tmpDir
    }

    AfterAll { Remove-Item $script:tmpDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'Should create Deploy-Application.ps1' {
        Test-Path (Join-Path $script:tmpDir "TestApp\1.2.3\Deploy-Application.ps1") | Should -Be $true
    }

    It 'Should inject AppName correctly' {
        $script:generatedContent | Should -Match 'TestApp'
    }

    It 'Should inject Version correctly' {
        $script:generatedContent | Should -Match '1\.2\.3'
    }

    It 'Should have no unresolved {{}} tokens remaining' {
        $script:generatedContent | Should -Not -Match '\{\{[A-Z_]+\}\}'
    }

    It 'Should create package-manifest.json' {
        Test-Path (Join-Path $script:tmpDir "TestApp\1.2.3\package-manifest.json") | Should -Be $true
    }

    It 'package-manifest.json should have correct version' {
        $manifest = Get-Content (Join-Path $script:tmpDir "TestApp\1.2.3\package-manifest.json") -Raw | ConvertFrom-Json
        $manifest.Version | Should -Be '1.2.3'
    }
}

Describe 'Get-AppVersions.ps1 DryRun behavior' {
    It 'Script should exist and be parseable' {
        $scriptPath = Join-Path $scriptsDir 'Get-AppVersions.ps1'
        Test-Path $scriptPath | Should -Be $true
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
}

Describe 'Invoke-VersionCheck.ps1 DryRun' {
    It 'Script should parse without errors' {
        $scriptPath = Join-Path $scriptsDir 'Invoke-VersionCheck.ps1'
        Test-Path $scriptPath | Should -Be $true
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
}
