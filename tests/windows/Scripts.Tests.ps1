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
    $script:UpdateScript = Join-Path $RepoRoot 'windows/update.ps1'
    $script:UninstallScript = Join-Path $RepoRoot 'windows/uninstall.ps1'

    function Invoke-ScriptProcess {
        param(
            [Parameter(Mandatory = $true)]
            [string]$ScriptPath,

            [string[]]$Arguments = @(),

            [AllowNull()]
            [string]$InputText = $null
        )

        $argParts = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $ScriptPath + '"')) + $Arguments
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:PowerShellExe
        $psi.Arguments = $argParts -join ' '
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        [void]$process.Start()
        if ($null -ne $InputText) {
            $process.StandardInput.Write($InputText)
        }
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Output   = $stdout + $stderr
        }
    }
}

Describe 'Windows update script' {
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
        New-Item -ItemType Directory -Force -Path (Join-Path $TestDrive 'home') | Out-Null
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

    It 'dry-run prints the version and asset plan without changing files or containers' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $envPath = Join-Path $script:InstallDir '.env'
        $composePath = Join-Path $script:InstallDir 'docker-compose.yml'
        $beforeEnv = Get-Content -LiteralPath $envPath -Raw
        $beforeCompose = Get-Content -LiteralPath $composePath -Raw
        $beforeEnvTime = (Get-Item -Force -LiteralPath $envPath).LastWriteTimeUtc
        $beforeComposeTime = (Get-Item -Force -LiteralPath $composePath).LastWriteTimeUtc

        $result = Invoke-ScriptProcess -ScriptPath $script:UpdateScript -Arguments @('-DryRun')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Dry run'
        $result.Output | Should -Match 'v4\.0\.1'
        $result.Output | Should -Match 'docker-compose\.yml'
        $result.Output | Should -Not -Match 'KeepThisPassword123'

        Get-Content -LiteralPath $envPath -Raw | Should -Be $beforeEnv
        Get-Content -LiteralPath $composePath -Raw | Should -Be $beforeCompose
        (Get-Item -Force -LiteralPath $envPath).LastWriteTimeUtc | Should -Be $beforeEnvTime
        (Get-Item -Force -LiteralPath $composePath).LastWriteTimeUtc | Should -Be $beforeComposeTime

        $log = Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw
        $log | Should -Not -Match '(?m)^compose (config|pull|up)'
    }

    It 'refreshing IMMICH_VERSION leaves DB_PASSWORD and paths unchanged' {
        $envPath = Join-Path $TestDrive 'refresh.env'
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/example.env') -Destination $envPath -Force
        Set-EnvFileValues -TemplatePath $envPath -DestinationPath $envPath -Values ([ordered]@{
                DB_PASSWORD     = 'KeepThisPassword123'
                UPLOAD_LOCATION = 'C:/Users/Moe/My Photos'
                IMMICH_VERSION  = 'v3.9.0'
            })
        Set-EnvFileValues -TemplatePath $envPath -DestinationPath $envPath -Values ([ordered]@{ IMMICH_VERSION = 'v4.0.1' })

        Get-EnvValue -Path $envPath -Key 'IMMICH_VERSION' | Should -Be 'v4.0.1'
        Get-EnvValue -Path $envPath -Key 'DB_PASSWORD' | Should -Be 'KeepThisPassword123'
        Get-EnvValue -Path $envPath -Key 'UPLOAD_LOCATION' | Should -Be 'C:/Users/Moe/My Photos'
    }

    It 'fails without an existing .env' {
        $result = Invoke-ScriptProcess -ScriptPath $script:UpdateScript -Arguments @('-DryRun')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'No existing install'
    }
}

Describe 'Windows uninstall script' {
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
        New-Item -ItemType Directory -Force -Path (Join-Path $TestDrive 'home') | Out-Null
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

    It 'non-interactive uninstall stops containers without deleting data' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -Arguments @('-NonInteractive')
        $result.ExitCode | Should -Be 0

        $log = Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw
        $log | Should -Match '(?m)^compose down --remove-orphans$'
        $log | Should -Not -Match '\-v'
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
    }

    It 'non-interactive uninstall never deletes data even when DELETE is supplied' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -Arguments @('-NonInteractive') -InputText "DELETE`n"
        $result.ExitCode | Should -Be 0

        $log = Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw
        $log | Should -Match '(?m)^compose down --remove-orphans$'
        $log | Should -Not -Match '\-v'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
    }

    It 'typing DELETE removes containers, library, and managed files' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "DELETE`n"
        $result.ExitCode | Should -Be 0

        $log = Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw
        $log | Should -Match '(?m)^compose down --remove-orphans -v$'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'docker-compose.yml') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'docker-compose.override.yml') | Should -BeFalse
        Test-Path -LiteralPath $script:InstallDir | Should -BeFalse
    }

    It 'Enter, lowercase delete, and EOF keep data' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'

        $enter = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "`n"
        $enter.ExitCode | Should -Be 0
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Match '(?m)^compose down --remove-orphans$'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue

        [System.IO.File]::WriteAllText($env:FAKE_DOCKER_LOG, '')
        $lower = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "delete`n"
        $lower.ExitCode | Should -Be 0
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Match '(?m)^compose down --remove-orphans$'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue

        [System.IO.File]::WriteAllText($env:FAKE_DOCKER_LOG, '')
        $eof = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText $null
        $eof.ExitCode | Should -Be 0
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Match '(?m)^compose down --remove-orphans$'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
    }

    It 'unsafe UPLOAD_LOCATION aborts confirmed deletion before Docker is called' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $envPath = Join-Path $script:InstallDir '.env'
        Set-EnvFileValues -TemplatePath $envPath -DestinationPath $envPath -Values ([ordered]@{ UPLOAD_LOCATION = 'C:\' })

        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "DELETE`n"
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'unsafe|cannot be'
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Not -Match '^compose down'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
        Test-Path -LiteralPath $envPath | Should -BeTrue
    }

    It 'an install-folder ancestor as DB_DATA_LOCATION aborts confirmed deletion' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $envPath = Join-Path $script:InstallDir '.env'
        $ancestor = Split-Path -Parent $script:InstallDir
        Set-EnvFileValues -TemplatePath $envPath -DestinationPath $envPath -Values ([ordered]@{ DB_DATA_LOCATION = $ancestor })

        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "DELETE`n"
        $result.ExitCode | Should -Not -Be 0
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Not -Match '^compose down'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
        Test-Path -LiteralPath $envPath | Should -BeTrue
    }

    It 'dry-run makes no Docker calls and deletes nothing' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -Arguments @('-DryRun', '-NonInteractive')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'Dry run'
        (Get-Item -Force -LiteralPath $env:FAKE_DOCKER_LOG).Length | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeTrue
    }

    It 'Compose down failure keeps data even when DELETE is supplied' {
        New-ExistingInstall -InstallDir $script:InstallDir -Password 'KeepThisPassword123'
        $env:FAKE_DOCKER_DOWN_FAIL = '1'
        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -InputText "DELETE`n"
        $result.ExitCode | Should -Not -Be 0
        (Get-Content -LiteralPath $env:FAKE_DOCKER_LOG -Raw) | Should -Match '(?m)^compose down --remove-orphans -v$'
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'library') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:InstallDir '.env') | Should -BeTrue
    }

    It 'uninstall without .env fails without touching Docker' {
        New-Item -ItemType Directory -Force -Path $script:InstallDir | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/docker-compose.valid.yml') -Destination (Join-Path $script:InstallDir 'docker-compose.yml') -Force

        $result = Invoke-ScriptProcess -ScriptPath $script:UninstallScript -Arguments @('-NonInteractive')
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match '\.env'
        (Get-Item -Force -LiteralPath $env:FAKE_DOCKER_LOG).Length | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:InstallDir 'docker-compose.yml') | Should -BeTrue
    }
}
