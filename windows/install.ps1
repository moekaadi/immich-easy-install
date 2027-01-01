[CmdletBinding()]
param(
    [switch]$NonInteractive,
    [switch]$DryRun,
    [switch]$Reconfigure,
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
Usage: .\windows\install.ps1 [OPTIONS]

Install or reconfigure Immich using the official Immich release files.

Options:
  -NonInteractive  Accept all defaults; fail instead of prompting.
  -DryRun          Run checks, print the plan, and exit without writing.
  -Reconfigure     Change settings using an existing install's .env.
  -Help            Show this help.

Environment:
  IMMICH_INSTALL_DIR  Override the install folder (default: %USERPROFILE%\immich).
'@ | Write-Host
}

function Read-SecretPrompt {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt
    )

    $secure = Read-Host -Prompt $Prompt -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    }
    finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-ExistingDatabaseVolume {
    if ($null -eq (Get-Command docker -ErrorAction SilentlyContinue)) {
        return $false
    }
    try {
        $null = & docker volume inspect immich_postgres 2>$null
        return ($LASTEXITCODE -eq 0)
    }
    catch {
        return $false
    }
}

function Invoke-Install {
    [CmdletBinding()]
    param(
        [switch]$NonInteractive,
        [switch]$DryRun,
        [switch]$Reconfigure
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

    $version = ''
    $existingVersion = ''
    $existingPassword = ''
    $existingLibrary = ''
    $existingDb = ''
    $oldLibrary = ''
    $oldDb = ''

    if ($Reconfigure) {
        if (-not (Test-Path -LiteralPath $envFile -PathType Leaf)) {
            throw "No existing install found at $installDir (missing .env). Run install.ps1 first."
        }
        $existingPassword = [string](Get-EnvValue -Path $envFile -Key 'DB_PASSWORD')
        if ([string]::IsNullOrWhiteSpace($existingPassword)) {
            throw 'Existing .env has no DB_PASSWORD. Refusing to generate a new password for an existing install.'
        }
        $existingVersion = [string](Get-EnvValue -Path $envFile -Key 'IMMICH_VERSION')
        $existingLibrary = [string](Get-EnvValue -Path $envFile -Key 'UPLOAD_LOCATION')
        if ([string]::IsNullOrWhiteSpace($existingLibrary)) {
            throw 'Existing .env is missing UPLOAD_LOCATION.'
        }
        $existingDb = [string](Get-EnvValue -Path $envFile -Key 'DB_DATA_LOCATION')
        if ([string]::IsNullOrWhiteSpace($existingDb)) {
            throw 'Existing .env is missing DB_DATA_LOCATION.'
        }
        $oldDbLocation = Resolve-DatabaseLocation -Value $existingDb
        $oldDb = $oldDbLocation.Value
        $oldLibrary = Resolve-NormalizedPath -Path $existingLibrary -BasePath $installDir
    }
    else {
        if (Test-Path -LiteralPath $envFile) {
            throw "Existing install found at $installDir (.env exists). Use -Reconfigure to change settings or update.ps1 to update."
        }

        $postgresDir = Join-Path $installDir 'postgres'
        if ([System.IO.Directory]::Exists($postgresDir)) {
            $firstEntry = Get-ChildItem -LiteralPath $postgresDir -Force | Select-Object -First 1
            if ($null -ne $firstEntry) {
                throw "Refusing to continue: existing database data found in $postgresDir without .env. Restore .env or choose another install folder."
            }
        }
        if (Test-ExistingDatabaseVolume) {
            throw "Refusing to continue: existing database volume 'immich_postgres' found without .env. Restore .env or choose another install folder."
        }
        $version = Get-PinnedVersion -ConfigPath (Join-Path $RepoRoot 'config/immich-version.conf')
    }

    Test-DockerPrerequisites
    $memoryBytes = Get-TotalMemoryBytes
    if (-not (Test-MemorySufficient -Bytes $memoryBytes)) {
        $memoryGiB = [math]::Round($memoryBytes / 1GB, 1)
        throw "At least 6 GB of RAM is required; this system reports $memoryGiB GiB."
    }
    Write-Disks

    $portDefault = '2283'
    $currentPort = 0
    if ($Reconfigure) {
        $existingPort = [string](Get-EnvValue -Path $envFile -Key 'IMMICH_WEB_PORT')
        if (-not [string]::IsNullOrWhiteSpace($existingPort)) {
            $portDefault = $existingPort
        }
        $currentPort = ConvertTo-PortNumber -Value $portDefault
    }

    while ($true) {
        try {
            $portInput = if ($NonInteractive) { $portDefault } else { Read-PromptValue -Label 'Web port' -Default $portDefault }
            if ($Reconfigure) {
                $webPort = Resolve-PortChoice -Value $portInput -CurrentPort $currentPort -Reconfigure
            }
            else {
                $webPort = Resolve-PortChoice -Value $portInput
            }
            break
        }
        catch {
            if ($NonInteractive) {
                throw
            }
            Write-Warning $_.Exception.Message
        }
    }

    if ($Reconfigure) {
        $libraryDefault = $existingLibrary
    }
    else {
        $libraryDefault = Join-Path $installDir 'library'
    }

    while ($true) {
        try {
            $libraryInput = if ($NonInteractive) { $libraryDefault } else { Read-PromptValue -Label 'Library path' -Default $libraryDefault }
            $libraryPath = Resolve-NormalizedPath -Path $libraryInput -BasePath $installDir
            Assert-SafeDirectoryTarget -Path $libraryPath -InstallDir $installDir -Label 'Library path'
            break
        }
        catch {
            if ($NonInteractive) {
                throw
            }
            Write-Warning $_.Exception.Message
        }
    }

    if ($Reconfigure) {
        $dbDefault = $existingDb
    }
    else {
        $dbDefault = 'immich_postgres'
    }

    while ($true) {
        try {
            $dbInput = if ($NonInteractive) { $dbDefault } else { Read-PromptValue -Label 'Database path or Docker volume' -Default $dbDefault }
            $dbLocation = Resolve-DatabaseLocation -Value $dbInput
            if ($dbLocation.Kind -eq 'Wsl') {
                if (-not (Test-PathIsSafeTarget -Path $dbLocation.Value -InstallDir $installDir)) {
                    throw "Database path cannot be a share root, the install folder, or one of its parents: $($dbLocation.Value)"
                }
                if (Test-PathsOverlap -PathA $libraryPath -PathB $dbLocation.Value) {
                    throw "Database path must not overlap the library path: $($dbLocation.Value)"
                }
            }
            $dbValue = $dbLocation.Value
            break
        }
        catch {
            if ($NonInteractive) {
                throw
            }
            Write-Warning $_.Exception.Message
        }
    }

    if ($Reconfigure) {
        $timezoneDefault = [string](Get-EnvValue -Path $envFile -Key 'TZ')
        if ([string]::IsNullOrWhiteSpace($timezoneDefault)) {
            $timezoneDefault = Get-DetectedTimeZone
        }
    }
    else {
        $timezoneDefault = Get-DetectedTimeZone
    }

    while ($true) {
        try {
            $timezoneInput = if ($NonInteractive) { $timezoneDefault } else { Read-PromptValue -Label 'Timezone' -Default $timezoneDefault }
            if (-not (Test-ValidTimeZoneId -Value $timezoneInput)) {
                throw "Use an IANA timezone name such as Europe/Stockholm or Etc/UTC (got: '$timezoneInput')."
            }
            $timezoneValue = $timezoneInput
            break
        }
        catch {
            if ($NonInteractive) {
                throw
            }
            Write-Warning $_.Exception.Message
        }
    }

    $passwordValue = $existingPassword
    if (-not $Reconfigure) {
        $generatedPassword = New-RandomPassword
        if ($NonInteractive) {
            $passwordValue = $generatedPassword
        }
        else {
            while ($true) {
                $answer = Read-SecretPrompt -Prompt 'Database password [press Enter to accept the generated value]: '
                if ([string]::IsNullOrEmpty($answer)) {
                    $passwordValue = $generatedPassword
                    break
                }
                if ($answer -match '^[A-Za-z0-9]+$') {
                    $passwordValue = $answer
                    break
                }
                Write-Warning 'Use only the characters A-Z, a-z, and 0-9.'
            }
        }
    }
    else {
        if (($libraryPath -ne $oldLibrary) -or ($dbValue -ne $oldDb)) {
            Write-Warning 'Changing a data path does not move existing files. Move your library or database data manually if needed.'
        }
    }

    Write-LowDiskWarning -Path $libraryPath -Label 'Library path'
    if ($dbLocation.Kind -eq 'Wsl') {
        Write-LowDiskWarning -Path $dbLocation.Value -Label 'Database path'
    }
    else {
        Write-LowDiskWarning -Path $installDir -Label 'Docker/install drive'
    }

    $composeUrl = ''
    $envUrl = ''
    if (-not $Reconfigure) {
        $composeUrl = Get-ReleaseAssetUrl -Tag $version -AssetName 'docker-compose.yml'
        $envUrl = Get-ReleaseAssetUrl -Tag $version -AssetName 'example.env'
    }

    if ($DryRun) {
        Write-Info "Install directory: $installDir"
        if ($Reconfigure) {
            $installedVersion = if ([string]::IsNullOrWhiteSpace($existingVersion)) { '<unset>' } else { $existingVersion }
            Write-Info "Installed Immich version: $installedVersion (unchanged; use update.ps1 to change)"
        }
        else {
            Write-Info "Immich version: $version"
        }
        Write-Info "Web UI: http://localhost:$webPort (published on 127.0.0.1 only)"
        Write-Info "Library path: $libraryPath"
        Write-Info "Database: $dbValue ($($dbLocation.Kind))"
        Write-Info "Timezone: $timezoneValue"
        if ($Reconfigure) {
            Write-Info 'Mode: reconfigure existing install; DB_PASSWORD is kept unchanged'
            Write-Info 'Actions: update .env and docker-compose.override.yml, validate Compose, recreate containers'
        }
        else {
            Write-Info "Official release assets: $composeUrl and $envUrl"
            Write-Info 'Mode: fresh install'
            Write-Info 'Actions: download official files, write .env and docker-compose.override.yml, pull images, start containers'
        }
        Write-Info 'Dry run: no files were written and no containers were changed.'
        return
    }

    $script:StagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ('immich-easy-install-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $script:StagingDir | Out-Null

    $stagedEnv = Join-Path $script:StagingDir '.env'
    $stagedOverride = Join-Path $script:StagingDir 'docker-compose.override.yml'
    $uploadLocation = ConvertTo-ComposePath -Path $libraryPath

    if ($Reconfigure) {
        if (-not (Test-Path -LiteralPath $composeFile -PathType Leaf)) {
            throw "Existing install is missing docker-compose.yml: $composeFile"
        }
        if (-not (Test-ComposeRestartPolicies -Path $composeFile)) {
            throw 'Existing docker-compose.yml failed validation: required services or restart policies are missing.'
        }
        $beforeVersion = [string](Get-EnvValue -Path $envFile -Key 'IMMICH_VERSION')
        Set-EnvFileValues -TemplatePath $envFile -DestinationPath $stagedEnv -Values ([ordered]@{
                IMMICH_WEB_PORT = [string]$webPort
                UPLOAD_LOCATION = $uploadLocation
                DB_DATA_LOCATION = $dbValue
                TZ              = $timezoneValue
            })
        $afterVersion = [string](Get-EnvValue -Path $stagedEnv -Key 'IMMICH_VERSION')
        if ($beforeVersion -cne $afterVersion) {
            throw 'Refusing to continue: IMMICH_VERSION would change during reconfigure. Use update.ps1 to change versions.'
        }
        if ([string](Get-EnvValue -Path $stagedEnv -Key 'DB_PASSWORD') -ne $passwordValue) {
            throw 'Refusing to continue: DB_PASSWORD would change during reconfigure.'
        }
    }
    else {
        Write-Info "Downloading official Immich files for $version"
        $stagedCompose = Join-Path $script:StagingDir 'docker-compose.yml'
        $stagedExample = Join-Path $script:StagingDir 'example.env'
        Invoke-FileDownload -Url $composeUrl -DestinationPath $stagedCompose
        Invoke-FileDownload -Url $envUrl -DestinationPath $stagedExample

        if (-not (Test-ComposeRestartPolicies -Path $stagedCompose)) {
            throw 'Downloaded official docker-compose.yml failed validation: required services or restart policies are missing.'
        }
        if (-not (Test-EnvTemplate -Path $stagedExample)) {
            throw 'Downloaded official example.env is missing required variables.'
        }

        Set-EnvFileValues -TemplatePath $stagedExample -DestinationPath $stagedEnv -Values ([ordered]@{
                IMMICH_VERSION  = $version
                IMMICH_WEB_PORT = [string]$webPort
                UPLOAD_LOCATION = $uploadLocation
                DB_DATA_LOCATION = $dbValue
                TZ              = $timezoneValue
                DB_PASSWORD     = $passwordValue
            })
    }

    Write-TextFile -Path $stagedOverride -Content (New-ComposeOverrideContent)

    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    New-Item -ItemType Directory -Force -Path $libraryPath | Out-Null
    if ($dbLocation.Kind -eq 'Wsl') {
        New-Item -ItemType Directory -Force -Path $dbValue | Out-Null
    }

    if (-not $Reconfigure) {
        $stagedCompose = Join-Path $script:StagingDir 'docker-compose.yml'
        Copy-Item -LiteralPath $stagedCompose -Destination $composeFile -Force
    }
    Copy-Item -LiteralPath $stagedOverride -Destination $overrideFile -Force
    Copy-Item -LiteralPath $stagedEnv -Destination $envFile -Force

    Invoke-Compose -InstallDir $installDir -ComposeArguments @('config', '--quiet')
    if (-not $Reconfigure) {
        Invoke-Compose -InstallDir $installDir -ComposeArguments @('pull')
    }
    Invoke-Compose -InstallDir $installDir -ComposeArguments @('up', '-d', '--remove-orphans')

    Write-Info "Immich is starting at http://localhost:$webPort"
    Write-Info 'Open it in your browser and create the first admin account.'
}

if ($Help) {
    Show-Usage
    exit 0
}

$script:StagingDir = $null
$exitCode = 0
try {
    Invoke-Install -NonInteractive:$NonInteractive -DryRun:$DryRun -Reconfigure:$Reconfigure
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
