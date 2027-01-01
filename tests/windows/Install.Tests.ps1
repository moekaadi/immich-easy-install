BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $RepoRoot 'windows/lib/TimeZones.ps1')
    . (Join-Path $RepoRoot 'windows/lib/Common.ps1')
    . (Join-Path $RepoRoot 'windows/lib/Preflight.ps1')

    if (Test-IsWindowsPlatform) {
        $script:PowerShellExe = 'powershell.exe'
    }
    else {
        $script:PowerShellExe = (Get-Process -Id $PID).Path
    }
    $script:InstallScript = Join-Path $RepoRoot 'windows/install.ps1'

    function Invoke-InstallScript {
        param([string[]]$Arguments)

        # Capture the child process directly: Windows PowerShell 5.1 promotes redirected
        # native stderr to a terminating error when ErrorActionPreference is Stop.
        return Invoke-PowerShellScriptProcess -PowerShellExe $script:PowerShellExe -ScriptPath $script:InstallScript -Arguments $Arguments
    }
}

Describe 'Windows installer script' {
    BeforeEach {
        $script:OriginalPath = $env:PATH
        $script:OriginalLog = $env:FAKE_DOCKER_LOG
        $script:OriginalInstallDir = $env:IMMICH_INSTALL_DIR
        $script:SavedEnv = @{}
        foreach ($name in @('FAKE_COMPOSE_VERSION', 'FAKE_DOCKER_DOWN', 'FAKE_DOCKER_UP_FAIL', 'FAKE_DOCKER_DOWN_FAIL', 'FAKE_DOCKER_VOLUME_EXISTS')) {
            $script:SavedEnv[$name] = [System.Environment]::GetEnvironmentVariable($name, 'Process')
            Remove-Item "Env:$name" -ErrorAction SilentlyContinue
        }

        Initialize-FakeDocker -BinDir (Join-Path $TestDrive 'bin')
        $env:PATH = (Join-Path $TestDrive 'bin') + [System.IO.Path]::PathSeparator + $script:OriginalPath
        $env:FAKE_DOCKER_LOG = Join-Path $TestDrive 'docker.log'
        [System.IO.File]::WriteAllText($env:FAKE_DOCKER_LOG, '')

        $script:InstallDir = Join-Path (Join-Path $TestDrive 'home') 'immich'
        if (Test-Path -LiteralPath $script:InstallDir) {
            Remove-Item -LiteralPath $script:InstallDir -Recurse -Force
        }
        $script:HomeDir = Join-Path $TestDrive 'home'
        New-Item -ItemType Directory -Force -Path $script:HomeDir | Out-Null
        $env:IMMICH_INSTALL_DIR = $script:InstallDir
    }

    AfterEach {
        $env:PATH = $script:OriginalPath
        if ($null -eq $script:OriginalLog) {
            Remove-Item Env:FAKE_DOCKER_LOG -ErrorAction SilentlyContinue
        }
        else {
            $env:FAKE_DOCKER_LOG = $script:OriginalLog
        }
        if ($null -eq $script:OriginalInstallDir) {
            Remove-Item Env:IMMICH_INSTALL_DIR -ErrorAction SilentlyContinue
        }
        else {
            $env:IMMICH_INSTALL_DIR = $script:OriginalInstallDir
        }
        foreach ($name in @('FAKE_COMPOSE_VERSION', 'FAKE_DOCKER_DOWN', 'FAKE_DOCKER_UP_FAIL', 'FAKE_DOCKER_DOWN_FAIL', 'FAKE_DOCKER_VOLUME_EXISTS')) {
            if ($null -eq $script:SavedEnv[$name]) {
                Remove-Item "Env:$name" -ErrorAction SilentlyContinue
            }
            else {
                Set-Item -Path "Env:$name" -Value $script:SavedEnv[$name]
            }
        }
    }

    It 'prints help and exits cleanly' {
        $result = Invoke-InstallScript -Arguments @('-Help')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Usage:'
    }

    It 'dry-run prints a plan and writes nothing' {
        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Dry run'
        $result.Output | Should -Match 'http://localhost:2283'
        $result.Output | Should -Not -Match 'DB_PASSWORD='
        Test-Path -LiteralPath $script:InstallDir | Should -BeFalse

        $log = Read-FakeDockerLog -Path $env:FAKE_DOCKER_LOG
        $log | Should -Not -Match '(?m)^compose (config|pull|up)'
    }

    It 'refuses an existing .env without -Reconfigure' {
        New-Item -ItemType Directory -Force -Path $script:InstallDir | Out-Null
        $envPath = Join-Path $script:InstallDir '.env'
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/example.env') -Destination $envPath -Force
        $before = Get-Content -LiteralPath $envPath -Raw

        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'reconfigure'
        Get-Content -LiteralPath $envPath -Raw | Should -Be $before
    }

    It 'reconfigure keeps DB_PASSWORD and starts containers without pulling' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $before = Get-EnvValue -Path (Join-Path $script:InstallDir '.env') -Key 'DB_PASSWORD'
        $before | Should -Be 'KeepThisPassword123'

        $result = Invoke-InstallScript -Arguments @('-Reconfigure', '-NonInteractive')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Not -Match 'KeepThisPassword123'
        Get-EnvValue -Path (Join-Path $script:InstallDir '.env') -Key 'DB_PASSWORD' | Should -Be 'KeepThisPassword123'
        Get-EnvValue -Path (Join-Path $script:InstallDir '.env') -Key 'UPLOAD_LOCATION' | Should -Match 'library$'

        $log = Read-FakeDockerLog -Path $env:FAKE_DOCKER_LOG
        $log | Should -Match '(?m)^compose config --quiet$'
        $log | Should -Match '(?m)^compose up -d --remove-orphans$'
        $log | Should -Not -Match '(?m)^compose pull$'
    }

    It 'reconfigure preserves the installed IMMICH_VERSION from .env' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $envPath = Join-Path $script:InstallDir '.env'
        Set-EnvFileValues -TemplatePath $envPath -DestinationPath $envPath -Values ([ordered]@{ IMMICH_VERSION = 'v3.9.0' })

        $result = Invoke-InstallScript -Arguments @('-Reconfigure', '-NonInteractive')
        $result.ExitCode | Should -Be 0
        Get-EnvValue -Path $envPath -Key 'IMMICH_VERSION' | Should -Be 'v3.9.0'
        $result.Output | Should -Not -Match 'v4\.0\.1'

        $dryRun = Invoke-InstallScript -Arguments @('-Reconfigure', '-DryRun', '-NonInteractive')
        $dryRun.ExitCode | Should -Be 0
        $dryRun.Output | Should -Match 'v3\.9\.0'
        $dryRun.Output | Should -Not -Match 'v4\.0\.1'
    }

    It 'reconfigure without an existing .env fails' {
        $result = Invoke-InstallScript -Arguments @('-Reconfigure', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'No existing'
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeFalse
    }

    It 'fresh install refuses existing database files without .env' {
        $postgres = Join-Path $script:InstallDir 'postgres'
        New-Item -ItemType Directory -Force -Path $postgres | Out-Null
        Set-Content -LiteralPath (Join-Path $postgres 'PG_VERSION') -Value 'data'

        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'existing database'
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeFalse
    }

    It 'fresh install refuses an existing named database volume without .env' {
        $env:FAKE_DOCKER_VOLUME_EXISTS = '1'
        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'existing database'
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeFalse
    }

    It 'old Compose and a stopped daemon fail before writes' {
        $env:FAKE_COMPOSE_VERSION = '2.24.3'
        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match '2\.24\.4'
        Test-Path -LiteralPath $script:InstallDir | Should -BeFalse

        $env:FAKE_COMPOSE_VERSION = '2.29.7'
        $env:FAKE_DOCKER_DOWN = '1'
        $result = Invoke-InstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'Docker'
        Test-Path -LiteralPath $script:InstallDir | Should -BeFalse
    }
}
