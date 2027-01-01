[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = $PSScriptRoot
$RepoRoot = Split-Path -Parent $ScriptDir
. (Join-Path $ScriptDir 'lib/TimeZones.ps1')
. (Join-Path $ScriptDir 'lib/Common.ps1')
. (Join-Path $ScriptDir 'lib/Preflight.ps1')

function Show-Usage {
    @'
Usage: .\windows\update.ps1 [OPTIONS]

Refresh the official Immich files and containers for the pinned release.
DB_PASSWORD, data paths, and your data are left unchanged.

Options:
  -DryRun  Show what would happen and exit without writing.
  -Help    Show this help.

The pinned release tag comes from config\immich-version.conf.
'@ | Write-Host
}

function Invoke-Update {
    [CmdletBinding()]
    param(
        [switch]$DryRun
    )

    $defaultRoot = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($defaultRoot)) {
        $defaultRoot = $HOME
    }
    if ([string]::IsNullOrWhiteSpace($defaultRoot)) {
        throw 'Cannot determine the user profile folder. Set IMMICH_INSTALL_DIR and try again.'
    }

    $installInput = $env:IMMICH_INSTALL_DIR
    if ([string]::IsNullOrWhiteSpace($installInput)) {
        $installInput = Join-Path $defaultRoot 'immich'
    }
    $installDir = Resolve-NormalizedPath -Path $installInput -BasePath $defaultRoot
    if ($installDir -eq '/' -or $installDir -match '^[A-Za-z]:\\$' -or $installDir -match '^\\\\[^\\]+\\[^\\]+$') {
        throw 'Install directory cannot be a drive root or share root.'
    }
    $envFile = Join-Path $installDir '.env'
    $composeFile = Join-Path $installDir 'docker-compose.yml'
    $overrideFile = Join-Path $installDir 'docker-compose.override.yml'

    if (-not (Test-Path -LiteralPath $envFile -PathType Leaf)) {
        throw "No existing install found at $installDir (missing .env). Run install.ps1 first."
    }
    if (-not (Test-Path -LiteralPath $composeFile -PathType Leaf)) {
        throw "Existing install is missing docker-compose.yml: $composeFile"
    }

    $version = Get-PinnedVersion -ConfigPath (Join-Path $RepoRoot 'config/immich-version.conf')
    $oldVersion = [string](Get-EnvValue -Path $envFile -Key 'IMMICH_VERSION')
    $composeUrl = Get-ReleaseAssetUrl -Tag $version -AssetName 'docker-compose.yml'
    $envUrl = Get-ReleaseAssetUrl -Tag $version -AssetName 'example.env'

    if ($DryRun) {
        Write-Info "Install directory: $installDir"
        Write-Info "Pinned Immich version: $version"
        Write-Info "Current IMMICH_VERSION: $(if ([string]::IsNullOrWhiteSpace($oldVersion)) { '<unset>' } else { $oldVersion })"
        Write-Info "Official release assets: $composeUrl and $envUrl"
        Write-Info 'Actions: download official files, validate compose and env, replace docker-compose.yml and docker-compose.override.yml, set IMMICH_VERSION in .env, pull images, recreate containers'
        Write-Info 'DB_PASSWORD, data paths, and database/library data are left unchanged.'
        Write-Info 'Dry run: no files were written and no containers were changed.'
        return
    }

    Test-DockerPrerequisites

    $script:StagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ('immich-update-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $script:StagingDir | Out-Null

    $stagedCompose = Join-Path $script:StagingDir 'docker-compose.yml'
    $stagedExample = Join-Path $script:StagingDir 'example.env'
    $stagedEnv = Join-Path $script:StagingDir '.env'
    $stagedOverride = Join-Path $script:StagingDir 'docker-compose.override.yml'

    Write-Info "Downloading official Immich files for $version"
    Invoke-FileDownload -Url $composeUrl -DestinationPath $stagedCompose
    Invoke-FileDownload -Url $envUrl -DestinationPath $stagedExample

    if (-not (Test-ComposeRestartPolicies -Path $stagedCompose)) {
        throw 'Downloaded official docker-compose.yml failed validation: required services or restart policies are missing.'
    }
    if (-not (Test-EnvTemplate -Path $stagedExample)) {
        throw 'Downloaded official example.env is missing required variables.'
    }

    $beforePassword = [string](Get-EnvValue -Path $envFile -Key 'DB_PASSWORD')
    Set-EnvFileValues -TemplatePath $envFile -DestinationPath $stagedEnv -Values ([ordered]@{ IMMICH_VERSION = $version })
    $afterPassword = [string](Get-EnvValue -Path $stagedEnv -Key 'DB_PASSWORD')
    if ($beforePassword -ne $afterPassword) {
        throw 'Refusing to continue: DB_PASSWORD would change during update.'
    }
    Write-TextFile -Path $stagedOverride -Content (New-ComposeOverrideContent)

    Copy-Item -LiteralPath $stagedCompose -Destination $composeFile -Force
    Copy-Item -LiteralPath $stagedOverride -Destination $overrideFile -Force
    Copy-Item -LiteralPath $stagedEnv -Destination $envFile -Force

    Invoke-Compose -InstallDir $installDir -ComposeArguments @('config', '--quiet')
    Invoke-Compose -InstallDir $installDir -ComposeArguments @('pull')
    Invoke-Compose -InstallDir $installDir -ComposeArguments @('up', '-d', '--remove-orphans')

    $webPort = [string](Get-EnvValue -Path $envFile -Key 'IMMICH_WEB_PORT')
    if ([string]::IsNullOrWhiteSpace($webPort)) {
        $webPort = '2283'
    }
    Write-Info "Immich has been refreshed to $version."
    Write-Info "Open http://localhost:$webPort when the containers are healthy."
}

if ($Help) {
    Show-Usage
    exit 0
}

$script:StagingDir = $null
$exitCode = 0
try {
    Invoke-Update -DryRun:$DryRun
}
catch {
    [Console]::Error.WriteLine("Error: $($_.Exception.Message)")
    $exitCode = 1
}
finally {
    if ($null -ne $script:StagingDir -and (Test-Path -LiteralPath $script:StagingDir)) {
        Remove-Item -LiteralPath $script:StagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
