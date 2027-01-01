# Preflight checks for the Windows installer scripts. This file is dot-sourced.

function Test-MemorySufficient {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [uint64]$Bytes
    )

    return ($Bytes -ge 6GB)
}

function Get-TotalMemoryBytes {
    [CmdletBinding()]
    param()

    try {
        $computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        return [uint64]$computer.TotalPhysicalMemory
    }
    catch {
        if ([System.IO.File]::Exists('/proc/meminfo')) {
            foreach ($line in [System.IO.File]::ReadAllLines('/proc/meminfo')) {
                if ($line -match '^MemTotal:\s+(\d+)\s+kB') {
                    return [uint64]([uint64]$Matches[1] * 1024)
                }
            }
        }
        throw "Could not determine total physical memory: $($_.Exception.Message)"
    }
}

function Get-ComposeVersion {
    [CmdletBinding()]
    param()

    if ($null -eq (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw 'Docker CLI was not found.'
    }

    $output = & docker compose version 2>$null | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not determine the Docker Compose version.'
    }
    if ($output -match 'v?(\d+\.\d+\.\d+)') {
        return [version]$Matches[1]
    }
    throw "Could not parse the Docker Compose version from: $($output.Trim())"
}

function Test-DockerPrerequisites {
    [CmdletBinding()]
    param()

    if ($null -eq (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw 'Docker CLI was not found. Install Docker Desktop with the WSL 2 backend, then run the installer again.'
    }

    $null = & docker --version 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker CLI was found but could not be run.'
    }

    $null = & docker info 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker daemon is not reachable. Start Docker Desktop and wait until it is running.'
    }

    $null = & docker compose version 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "The 'docker compose' plugin is not available. Install Docker Compose v2.24.4 or newer."
    }

    $composeVersion = Get-ComposeVersion
    if ($composeVersion -lt [version]'2.24.4') {
        throw "Docker Compose $composeVersion is too old. Version 2.24.4 or newer is required."
    }
}

function Test-PortInUse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 65535)]
        [int]$Port
    )

    $listeners = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    foreach ($endpoint in $listeners) {
        if ($endpoint.Port -eq $Port) {
            return $true
        }
    }
    return $false
}

function ConvertTo-PortNumber {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    $trimmed = $Value.Trim()
    if ($trimmed -notmatch '^\d+$') {
        throw 'Port must be a number between 1 and 65535.'
    }
    $number = 0
    if (-not [int]::TryParse($trimmed, [ref]$number)) {
        throw 'Port must be a number between 1 and 65535.'
    }
    if ($number -lt 1 -or $number -gt 65535) {
        throw 'Port must be a number between 1 and 65535.'
    }
    return $number
}

function Resolve-PortChoice {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value,

        [int]$CurrentPort = 0,

        [switch]$Reconfigure
    )

    $port = ConvertTo-PortNumber -Value $Value
    $keepingCurrent = $Reconfigure -and ($CurrentPort -gt 0) -and ($port -eq $CurrentPort)
    if (-not $keepingCurrent -and (Test-PortInUse -Port $port)) {
        throw "Web port $port is already in use. Choose a free port or stop the program using it."
    }
    return $port
}

function Get-DetectedTimeZone {
    [CmdletBinding()]
    param()

    try {
        $localId = [System.TimeZoneInfo]::Local.Id
        return (Convert-WindowsTimeZoneToIana -WindowsId $localId)
    }
    catch {
        return 'Etc/UTC'
    }
}

function Test-ValidTimeZoneId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value) -or $Value.Length -gt 100) {
        return $false
    }
    if ($Value -notmatch '^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$') {
        return $false
    }
    if ($Value.Contains('..')) {
        return $false
    }
    return $true
}

function Get-DiskSpaceInfo {
    [CmdletBinding()]
    param()

    $result = @()
    $drives = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue
    foreach ($drive in $drives) {
        try {
            if ($null -eq $drive.Free -or $null -eq $drive.Used) {
                continue
            }
            $result += [pscustomobject]@{
                Name       = [string]$drive.Name
                Root       = [string]$drive.Root
                FreeBytes  = [uint64]$drive.Free
                TotalBytes = [uint64]($drive.Free + $drive.Used)
            }
        }
        catch {
            continue
        }
    }
    return $result
}

function Get-FreeBytesForPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $current = $Path
    while (-not [System.IO.Directory]::Exists($current) -and -not [System.IO.File]::Exists($current)) {
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $current) {
            throw "Could not find an existing parent directory for: $Path"
        }
        $current = $parent
    }

    $root = [System.IO.Path]::GetPathRoot($current)
    try {
        $drive = New-Object System.IO.DriveInfo($root)
        if (-not $drive.IsReady) {
            throw "Drive is not ready: $root"
        }
        return [uint64]$drive.AvailableFreeSpace
    }
    catch {
        throw "Could not read disk space for ${Path}: $($_.Exception.Message)"
    }
}

function Test-LowDiskFreeBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [uint64]$Bytes
    )

    return ($Bytes -lt 20GB)
}

function Write-Disks {
    [CmdletBinding()]
    param()

    Write-Info 'Available disks:'
    foreach ($disk in @(Get-DiskSpaceInfo)) {
        $freeGiB = [math]::Round($disk.FreeBytes / 1GB, 1)
        $totalGiB = [math]::Round($disk.TotalBytes / 1GB, 1)
        Write-Host ("  {0}: {1:N1} GiB free of {2:N1} GiB ({3})" -f $disk.Name, $freeGiB, $totalGiB, $disk.Root)
    }
}

function Write-LowDiskWarning {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Label
    )

    try {
        $freeBytes = Get-FreeBytesForPath -Path $Path
    }
    catch {
        return
    }

    if (Test-LowDiskFreeBytes -Bytes $freeBytes) {
        $freeGiB = [math]::Round($freeBytes / 1GB, 1)
        Write-Warning ("{0} is on a disk with less than 20 GiB free ({1:N1} GiB available). You can continue, but Immich needs room for photos, database growth, and upgrades." -f $Label, $freeGiB)
    }
}

function Read-PromptValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Label,

        [AllowEmptyString()]
        [string]$Default = ''
    )

    $answer = Read-Host ("{0} [{1}]" -f $Label, $Default)
    if ([string]::IsNullOrEmpty($answer)) {
        return $Default
    }
    return $answer
}

function Invoke-Compose {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallDir,

        [Parameter(Mandatory = $true)]
        [string[]]$ComposeArguments
    )

    Push-Location -LiteralPath $InstallDir
    try {
        & docker compose @ComposeArguments
        if ($LASTEXITCODE -ne 0) {
            throw "Command failed: docker compose $($ComposeArguments -join ' ') (in $InstallDir)"
        }
    }
    finally {
        Pop-Location
    }
}
