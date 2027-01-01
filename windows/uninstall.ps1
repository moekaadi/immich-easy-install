[CmdletBinding()]
param(
    [switch]$NonInteractive,
    [switch]$DryRun,
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = $PSScriptRoot
. (Join-Path $ScriptDir 'lib/TimeZones.ps1')
. (Join-Path $ScriptDir 'lib/Common.ps1')
. (Join-Path $ScriptDir 'lib/Preflight.ps1')

function Show-Usage {
    @'
Usage: .\windows\uninstall.ps1 [OPTIONS]

Stop and remove the Immich containers and Compose network.
Data is kept by default. To delete your library, database, and settings,
run interactively and type DELETE when prompted.

Options:
  -NonInteractive  Never prompt and never delete data.
  -DryRun          Show what would happen and exit without changes.
  -Help            Show this help.

Environment:
  IMMICH_INSTALL_DIR  Override the install folder (default: %USERPROFILE%\immich).
'@ | Write-Host
}

function Read-ConfirmationAnswer {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt
    )

    $redirected = $false
    try {
        $redirected = [Console]::IsInputRedirected
    }
    catch {
        $redirected = $false
    }

    if ($redirected) {
        Write-Host ("{0} []: " -f $Prompt)
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) {
            return ''
        }
        if ($line.Length -gt 0 -and $line[0] -eq [char]0xFEFF) {
            $line = $line.Substring(1)
        }
        return $line
    }

    $answer = Read-Host -Prompt $Prompt
    if ($null -eq $answer) {
        return ''
    }
    if ($answer.Length -gt 0 -and $answer[0] -eq [char]0xFEFF) {
        $answer = $answer.Substring(1)
    }
    return $answer
}

function Remove-ManagedItem {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
}

function Invoke-Uninstall {
    [CmdletBinding()]
    param(
        [switch]$NonInteractive,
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
        throw "No existing install found at $installDir (missing .env)."
    }
    if (-not (Test-Path -LiteralPath $composeFile -PathType Leaf)) {
        throw "Existing install is missing docker-compose.yml: $composeFile"
    }

    $libraryRaw = [string](Get-EnvValue -Path $envFile -Key 'UPLOAD_LOCATION')
    $dbRaw = [string](Get-EnvValue -Path $envFile -Key 'DB_DATA_LOCATION')

    if ($DryRun) {
        Write-Info "Install directory: $installDir"
        Write-Info 'Would run: docker compose down --remove-orphans (without -v)'
        Write-Info 'Data kept by default: library, database, .env, and named volumes.'
        Write-Info 'Only an interactive response of exactly DELETE would add -v and remove the library, database, .env, compose files, and cache.'
        Write-Info 'Dry run: no Docker commands were run and no files were removed.'
        return
    }

    $deleteConfirmed = $false
    if (-not $NonInteractive) {
        $answer = Read-ConfirmationAnswer -Prompt 'Type DELETE to also permanently delete your library, database, and settings; press Enter to remove containers only and keep data'
        if ($answer -ceq 'DELETE') {
            $deleteConfirmed = $true
        }
    }

    if ($deleteConfirmed) {
        if ([string]::IsNullOrWhiteSpace($libraryRaw) -or [string]::IsNullOrWhiteSpace($dbRaw)) {
            throw 'Cannot delete data: .env is missing UPLOAD_LOCATION or DB_DATA_LOCATION.'
        }

        $libraryPath = Resolve-NormalizedPath -Path $libraryRaw -BasePath $installDir
        if (-not (Test-PathIsSafeTarget -Path $libraryPath -InstallDir $installDir)) {
            throw "Refusing to delete unsafe library path: $libraryPath"
        }
        Assert-SafeDirectoryTarget -Path $libraryPath -InstallDir $installDir -Label 'Library path'

        $dbLocation = Resolve-DatabaseLocation -Value $dbRaw
        if ($dbLocation.Kind -eq 'Wsl') {
            if (-not (Test-PathIsSafeTarget -Path $dbLocation.Value -InstallDir $installDir)) {
                throw "Refusing to delete unsafe database path: $($dbLocation.Value)"
            }
            Assert-SafeDirectoryTarget -Path $dbLocation.Value -InstallDir $installDir -Label 'Database path'
            if (Test-PathsOverlap -PathA $libraryPath -PathB $dbLocation.Value) {
                throw "Refusing to delete overlapping library and database paths: $libraryPath and $($dbLocation.Value)"
            }
        }

        Invoke-Compose -InstallDir $installDir -ComposeArguments @('down', '--remove-orphans', '-v')

        Remove-ManagedItem -Path $libraryPath
        if ($dbLocation.Kind -eq 'Wsl') {
            Remove-ManagedItem -Path $dbLocation.Value
        }
        Remove-ManagedItem -Path $envFile
        Remove-ManagedItem -Path $composeFile
        Remove-ManagedItem -Path $overrideFile
        Remove-ManagedItem -Path (Join-Path $installDir 'cache')

        if (Test-Path -LiteralPath $installDir) {
            $remaining = @(Get-ChildItem -LiteralPath $installDir -Force)
            if ($remaining.Count -eq 0) {
                Remove-Item -LiteralPath $installDir -Force
            }
        }

        Write-Info 'Immich containers, network, and selected data were removed.'
        return
    }

    Invoke-Compose -InstallDir $installDir -ComposeArguments @('down', '--remove-orphans')
    Write-Info 'Immich containers and network were removed. Your data was kept:'
    Write-Info "  Library:  $(if ([string]::IsNullOrWhiteSpace($libraryRaw)) { '<unknown>' } else { $libraryRaw })"
    Write-Info "  Database: $(if ([string]::IsNullOrWhiteSpace($dbRaw)) { '<unknown>' } else { $dbRaw })"
    Write-Info "  Settings: $envFile"
    Write-Info 'Named Docker volumes were kept because -v was not used.'
}

if ($Help) {
    Show-Usage
    exit 0
}

$exitCode = 0
try {
    Invoke-Uninstall -NonInteractive:$NonInteractive -DryRun:$DryRun
}
catch {
    [Console]::Error.WriteLine("Error: $($_.Exception.Message)")
    $exitCode = 1
}
exit $exitCode
