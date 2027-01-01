$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

function Test-IsWindowsPlatform {
    if (Get-Variable -Name IsWindows -Scope Global -ErrorAction SilentlyContinue) {
        return [bool]$IsWindows
    }
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Initialize-FakeDocker {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BinDir
    )

    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    if (Test-IsWindowsPlatform) {
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/helpers/docker.cmd') -Destination (Join-Path $BinDir 'docker.cmd') -Force
    }
    else {
        $dest = Join-Path $BinDir 'docker'
        Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/helpers/docker') -Destination $dest -Force
        & chmod +x $dest
    }
}

function New-ExistingInstall {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallDir,

        [Parameter(Mandatory = $true)]
        [string]$Password
    )

    $library = Join-Path $InstallDir 'library'
    $postgres = Join-Path $InstallDir 'postgres'
    New-Item -ItemType Directory -Force -Path $InstallDir, $library, $postgres | Out-Null
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/docker-compose.valid.yml') -Destination (Join-Path $InstallDir 'docker-compose.yml') -Force

    $envFile = Join-Path $InstallDir '.env'
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/example.env') -Destination $envFile -Force
    Set-EnvFileValues -TemplatePath $envFile -DestinationPath $envFile -Values ([ordered]@{
            UPLOAD_LOCATION = $library
            DB_DATA_LOCATION = 'immich_postgres'
            TZ              = 'Etc/UTC'
            IMMICH_VERSION  = 'v4.0.1'
            IMMICH_WEB_PORT = '2283'
            DB_PASSWORD     = $Password
        })
    Write-TextFile -Path (Join-Path $InstallDir 'docker-compose.override.yml') -Content (New-ComposeOverrideContent)
}
