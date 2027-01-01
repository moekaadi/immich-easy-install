$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

function Test-IsWindowsPlatform {
    if (Get-Variable -Name IsWindows -Scope Global -ErrorAction SilentlyContinue) {
        return [bool]$IsWindows
    }
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Invoke-PowerShellScriptProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PowerShellExe,

        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [string[]]$Arguments = @(),

        [AllowNull()]
        [string]$InputText = $null
    )

    $argParts = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $ScriptPath + '"')) + $Arguments
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $PowerShellExe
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
        # Write bytes directly: Windows PowerShell 5.1's StandardInput writer can prepend a UTF-8 BOM.
        $encoding = New-Object System.Text.UTF8Encoding($false)
        $bytes = $encoding.GetBytes($InputText)
        $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $process.StandardInput.BaseStream.Flush()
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

function Read-FakeDockerLog {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not [System.IO.File]::Exists($Path)) {
        return ''
    }
    # cmd.exe writes CRLF; normalize so end-of-line regex assertions behave on Windows and Linux.
    return ([System.IO.File]::ReadAllText($Path) -replace "`r`n", "`n")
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
    New-Item -ItemType Directory -Force -Path $InstallDir, $library | Out-Null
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
