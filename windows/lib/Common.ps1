# Shared helpers for the Windows installer scripts. This file is dot-sourced.

$script:RunningOnWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)

function Write-Info {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Message
    )

    Write-Host "==> $Message"
}

function Get-PinnedVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath
    )

    if (-not [System.IO.File]::Exists($ConfigPath)) {
        throw "Cannot read version config: $ConfigPath"
    }

    $found = @()
    foreach ($rawLine in [System.IO.File]::ReadAllLines($ConfigPath)) {
        $line = $rawLine.TrimEnd("`r")
        if ($line -match '^\s*IMMICH_VERSION=(.*)$') {
            $found += $Matches[1].Trim()
        }
    }

    if ($found.Count -ne 1) {
        throw "Version config must contain exactly one IMMICH_VERSION line: $ConfigPath"
    }
    $value = [string]$found[0]
    if ($value -notmatch '^v\d+\.\d+\.\d+$') {
        throw "IMMICH_VERSION must be an exact vX.Y.Z release tag (got: '$value')"
    }
    return $value
}

function Get-ReleaseAssetUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Tag,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$AssetName
    )

    if ($Tag -notmatch '^v\d+\.\d+\.\d+$') {
        throw "Invalid Immich release tag: $Tag"
    }
    if ($AssetName -notin @('docker-compose.yml', 'example.env')) {
        throw "Unsupported Immich release asset: $AssetName"
    }
    return "https://github.com/immich-app/immich/releases/download/$Tag/$AssetName"
}

function New-RandomPassword {
    [CmdletBinding()]
    param(
        [ValidateRange(1, 1024)]
        [int]$Length = 32
    )

    $alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $byte = New-Object byte[] 1
        $builder = New-Object System.Text.StringBuilder
        while ($builder.Length -lt $Length) {
            $rng.GetBytes($byte)
            if ($byte[0] -lt 248) {
                [void]$builder.Append($alphabet[$byte[0] % 62])
            }
        }
        return $builder.ToString()
    }
    finally {
        $rng.Dispose()
    }
}

function ConvertTo-EnvValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($Value -match '[\r\n]') {
        throw 'Env values cannot contain newline or carriage return characters.'
    }
    if ($Value -match '^[A-Za-z0-9_./:@%+=,~-]+$') {
        return $Value
    }
    if (-not $Value.Contains("'")) {
        return "'" + $Value + "'"
    }

    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$')
    return '"' + $escaped + '"'
}

function ConvertFrom-EnvValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Raw
    )

    $rawValue = $Raw.Trim()
    if ($rawValue.Length -ge 2 -and $rawValue.StartsWith("'") -and $rawValue.EndsWith("'")) {
        return $rawValue.Substring(1, $rawValue.Length - 2)
    }

    if ($rawValue.Length -ge 2 -and $rawValue.StartsWith('"') -and $rawValue.EndsWith('"')) {
        $inner = $rawValue.Substring(1, $rawValue.Length - 2)
        $builder = New-Object System.Text.StringBuilder
        $i = 0
        while ($i -lt $inner.Length) {
            $ch = $inner[$i]
            if ($ch -eq '\' -and ($i + 1) -lt $inner.Length) {
                $i++
                [void]$builder.Append($inner[$i])
            }
            else {
                [void]$builder.Append($ch)
            }
            $i++
        }
        return $builder.ToString()
    }

    $rawValue = $rawValue -replace '\s+#.*$', ''
    return $rawValue.TrimEnd()
}

function Get-EnvValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Key
    )

    if ($Key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
        throw "Invalid env key: $Key"
    }
    if (-not [System.IO.File]::Exists($Path)) {
        return $null
    }

    $pattern = '^\s*' + [regex]::Escape($Key) + '=(.*)$'
    foreach ($rawLine in [System.IO.File]::ReadAllLines($Path)) {
        $line = $rawLine.TrimEnd("`r")
        if ($line -match $pattern) {
            return (ConvertFrom-EnvValue $Matches[1])
        }
    }
    return $null
}

function Write-TextFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Content
    )

    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrWhiteSpace($directory) -and -not [System.IO.Directory]::Exists($directory)) {
        throw "Directory does not exist: $directory"
    }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Set-EnvFileValues {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TemplatePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Values
    )

    if (-not [System.IO.File]::Exists($TemplatePath)) {
        throw "Cannot read env template: $TemplatePath"
    }

    $lines = New-Object System.Collections.ArrayList
    foreach ($rawLine in [System.IO.File]::ReadAllLines($TemplatePath)) {
        [void]$lines.Add($rawLine.TrimEnd("`r"))
    }

    foreach ($key in $Values.Keys) {
        $keyName = [string]$key
        if ($keyName -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
            throw "Invalid env key: $keyName"
        }

        $replacement = $keyName + '=' + (ConvertTo-EnvValue ([string]$Values[$key]))
        $pattern = '^\s*#?\s*' + [regex]::Escape($keyName) + '='
        $next = New-Object System.Collections.ArrayList
        $placed = $false

        foreach ($line in $lines) {
            if ($line -match $pattern) {
                if (-not $placed) {
                    [void]$next.Add($replacement)
                    $placed = $true
                }
            }
            else {
                [void]$next.Add($line)
            }
        }

        if (-not $placed) {
            [void]$next.Add($replacement)
        }
        $lines = $next
    }

    $content = ''
    if ($lines.Count -gt 0) {
        $content = ($lines -join "`n") + "`n"
    }
    Write-TextFile -Path $DestinationPath -Content $content
}

function Resolve-NormalizedPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$BasePath
    )

    $p = $Path.Trim()
    if ([string]::IsNullOrWhiteSpace($p)) {
        throw 'Path cannot be empty.'
    }
    if ($p -match '[\r\n]') {
        throw 'Path cannot contain line breaks.'
    }
    if ($p -match '[\x00-\x1F]') {
        throw 'Path contains control characters.'
    }
    if ($p -match '[<>"|?*]') {
        throw "Path contains invalid characters: $Path"
    }

    if ($p -eq '~' -or $p.StartsWith('~/') -or $p.StartsWith('~\')) {
        $homeDir = $HOME
        if ([string]::IsNullOrWhiteSpace($homeDir)) {
            throw 'Cannot expand ~ because HOME is not set.'
        }
        if ($p -eq '~') {
            $p = $homeDir
        }
        else {
            $p = $homeDir + $p.Substring(1)
        }
    }

    if ($p.StartsWith('//')) {
        $p = '\\' + (($p -replace '^/+', '') -replace '/', '\')
    }

    $base = $BasePath.Trim()
    $baseLooksWindows = ($base -match '^[A-Za-z]:') -or $base.StartsWith('\\')
    $pathLooksWindows = ($p -match '^[A-Za-z]:') -or $p.StartsWith('\\')

    # Non-Windows hosts are supported only for local tests. Windows scripts use the Windows branches below.
    if (-not $script:RunningOnWindows -and -not $baseLooksWindows -and -not $pathLooksWindows) {
        if ($p.StartsWith('/')) {
            $combined = $p
        }
        else {
            if ([string]::IsNullOrWhiteSpace($base)) {
                throw 'A base directory is required to resolve a relative path.'
            }
            $combined = $base.TrimEnd('/') + '/' + $p
        }
        $posixSegments = New-Object 'System.Collections.Generic.List[string]'
        foreach ($segment in ($combined -split '/')) {
            if ($segment -eq '' -or $segment -eq '.') {
                continue
            }
            if ($segment -eq '..') {
                if ($posixSegments.Count -gt 0) {
                    $posixSegments.RemoveAt($posixSegments.Count - 1)
                }
                continue
            }
            $posixSegments.Add($segment)
        }
        if ($posixSegments.Count -eq 0) {
            return '/'
        }
        return '/' + ($posixSegments -join '/')
    }

    $isDriveAbs = $p -match '^[A-Za-z]:[\\/]'
    $isUnc = $p -match '^\\\\[^\\/]+[\\/][^\\/]+'
    if (-not $isDriveAbs -and -not $isUnc) {
        if ($p -match '^[A-Za-z]:') {
            throw "Drive-relative paths are not supported: $Path"
        }
        if ([string]::IsNullOrWhiteSpace($base)) {
            throw 'A base directory is required to resolve a relative path.'
        }
        if ($p -match '^[\\/]') {
            if ($base -match '^[A-Za-z]:') {
                $p = $base.Substring(0, 2) + $p
            }
            elseif ($base -match '^\\\\[^\\/]+[\\/][^\\/]+') {
                $shareRoot = [regex]::Match($base, '^\\\\[^\\/]+[\\/][^\\/]+').Value
                $p = $shareRoot + $p
            }
            else {
                throw 'Base path must be an absolute Windows path.'
            }
        }
        else {
            $p = $base.TrimEnd('\', '/') + '\' + $p
        }
    }

    if ($p -match '^([A-Za-z]:)[\\/](.*)$') {
        $prefix = $Matches[1].ToUpperInvariant() + '\'
        $rest = $Matches[2]
        if ($rest -match ':') {
            throw "Path contains an invalid colon: $Path"
        }

        $segments = New-Object 'System.Collections.Generic.List[string]'
        foreach ($segment in ($rest -split '[\\/]+')) {
            if ($segment -eq '' -or $segment -eq '.') {
                continue
            }
            if ($segment -eq '..') {
                if ($segments.Count -gt 0) {
                    $segments.RemoveAt($segments.Count - 1)
                }
                continue
            }
            $segments.Add($segment)
        }

        if ($segments.Count -eq 0) {
            return $prefix
        }
        return $prefix + ($segments -join '\')
    }

    if ($p -match '^\\\\([^\\/]+)[\\/]([^\\/]+)[\\/]?(.*)$') {
        $server = $Matches[1]
        $share = $Matches[2]
        $rest = $Matches[3]
        if ($rest -match ':') {
            throw "Path contains an invalid colon: $Path"
        }

        $segments = New-Object 'System.Collections.Generic.List[string]'
        foreach ($segment in ($rest -split '[\\/]+')) {
            if ($segment -eq '' -or $segment -eq '.') {
                continue
            }
            if ($segment -eq '..') {
                if ($segments.Count -gt 0) {
                    $segments.RemoveAt($segments.Count - 1)
                }
                continue
            }
            $segments.Add($segment)
        }

        $prefix = '\\' + $server + '\' + $share
        if ($segments.Count -eq 0) {
            return $prefix
        }
        return $prefix + '\' + ($segments -join '\')
    }

    throw "Could not normalize path: $Path"
}

function Test-PathIsSafeTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$InstallDir
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($InstallDir)) {
        return $false
    }

    try {
        $normalizedPath = (Resolve-NormalizedPath -Path $Path -BasePath $InstallDir).TrimEnd('\')
        $normalizedInstall = (Resolve-NormalizedPath -Path $InstallDir -BasePath $InstallDir).TrimEnd('\')
    }
    catch {
        return $false
    }

    if (-not $script:RunningOnWindows -and $normalizedPath.StartsWith('/')) {
        $pTrim = if ($normalizedPath -eq '/') { '/' } else { $normalizedPath.TrimEnd('/') }
        $iTrim = if ($normalizedInstall -eq '/') { '/' } else { $normalizedInstall.TrimEnd('/') }
        if ($pTrim -eq '/') {
            return $false
        }
        if ([string]::Equals($pTrim, $iTrim, [System.StringComparison]::Ordinal)) {
            return $false
        }
        if ($iTrim.StartsWith($pTrim + '/', [System.StringComparison]::Ordinal)) {
            return $false
        }
        return $true
    }

    if ($normalizedPath -match '^[A-Za-z]:$') {
        return $false
    }
    if ($normalizedPath -match '^\\\\[^\\]+\\[^\\]+$') {
        return $false
    }
    if ([string]::Equals($normalizedPath, $normalizedInstall, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    if ($normalizedInstall.StartsWith($normalizedPath + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    return $true
}

function Assert-SafeDirectoryTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$InstallDir,

        [Parameter(Mandatory = $true)]
        [string]$Label
    )

    $normalized = Resolve-NormalizedPath -Path $Path -BasePath $InstallDir
    if (-not (Test-PathIsSafeTarget -Path $normalized -InstallDir $InstallDir)) {
        throw "$Label cannot be a drive root, a share root, the install folder, or one of its parents: $normalized"
    }

    if ([System.IO.File]::Exists($normalized) -or [System.IO.Directory]::Exists($normalized)) {
        $item = Get-Item -LiteralPath $normalized -Force
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "$Label must not be a symbolic link or junction: $normalized"
        }
        if (-not $item.PSIsContainer) {
            throw "$Label exists and is not a directory: $normalized"
        }
    }
}

function Test-PathsOverlap {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$PathA,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$PathB
    )

    if ([string]::IsNullOrWhiteSpace($PathA) -or [string]::IsNullOrWhiteSpace($PathB)) {
        return $false
    }

    try {
        $a = Resolve-NormalizedPath -Path $PathA -BasePath $PathA
        $b = Resolve-NormalizedPath -Path $PathB -BasePath $PathB
    }
    catch {
        return $false
    }

    if ($a.StartsWith('/') -or $b.StartsWith('/')) {
        $separator = '/'
        $comparison = [System.StringComparison]::Ordinal
    }
    else {
        $separator = '\'
        $comparison = [System.StringComparison]::OrdinalIgnoreCase
    }
    $prefixA = $a.TrimEnd($separator) + $separator
    $prefixB = $b.TrimEnd($separator) + $separator

    if ([string]::Equals($a, $b, $comparison)) {
        return $true
    }
    if ($b.StartsWith($prefixA, $comparison)) {
        return $true
    }
    if ($a.StartsWith($prefixB, $comparison)) {
        return $true
    }
    return $false
}

function Resolve-DatabaseLocation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    $trimmed = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        throw 'Database path cannot be empty.'
    }
    if ($trimmed -match '[\r\n]') {
        throw 'Database path cannot contain line breaks.'
    }
    if ($trimmed -eq 'immich_postgres') {
        return [pscustomobject]@{ Kind = 'Volume'; Value = 'immich_postgres' }
    }

    $normalized = $trimmed.Replace('/', '\')
    if ($normalized -match '^\\\\wsl(?:\$|\.localhost)\\[^\\]+\\') {
        $prefix = [regex]::Match($normalized, '^\\\\wsl(?:\$|\.localhost)\\[^\\]+').Value
        $rest = $normalized.Substring($prefix.Length) -replace '^\\+', ''
        if ([string]::IsNullOrWhiteSpace($rest)) {
            throw "WSL database path must include a folder below the distro: $Value"
        }
        $segments = $rest -split '\\'
        foreach ($segment in $segments) {
            if ($segment -eq '' -or $segment -eq '.' -or $segment -eq '..') {
                throw "WSL database path contains an invalid segment: $Value"
            }
        }
        return [pscustomobject]@{ Kind = 'Wsl'; Value = $prefix + '\' + ($segments -join '\') }
    }

    if ($normalized.StartsWith('\\')) {
        throw "Network shares are not supported for the database: $Value"
    }
    throw "Windows database storage must be the Docker named volume 'immich_postgres' or a WSL UNC path: $Value"
}

function ConvertTo-ComposePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Path
    )

    if ($Path.StartsWith('\\') -or $Path.StartsWith('//')) {
        return $Path
    }
    return ($Path -replace '\\', '/')
}

function New-ComposeOverrideContent {
    [CmdletBinding()]
    param()

    return @'
# Generated by immich-easy-install. Local changes will be overwritten.
services:
  immich-server:
    ports: !override
      - "127.0.0.1:${IMMICH_WEB_PORT}:2283"
  database:
    volumes: !override
      - "${DB_DATA_LOCATION}:/var/lib/postgresql/data"
volumes:
  immich_postgres:
    name: immich_postgres
'@
}

function Test-ComposeRestartPolicies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Path
    )

    if (-not [System.IO.File]::Exists($Path)) {
        return $false
    }

    $required = @('immich-server', 'immich-machine-learning', 'redis', 'database')
    $found = @{}
    $hasRestart = @{}
    $inServices = $false
    $current = $null

    foreach ($rawLine in [System.IO.File]::ReadAllLines($Path)) {
        $line = $rawLine.TrimEnd("`r")
        if ($line -match '^\s*#' -or $line -match '^\s*$') {
            continue
        }
        if ($line -match '^services:\s*$') {
            $inServices = $true
            $current = $null
            continue
        }
        if (-not $inServices) {
            continue
        }
        if ($line -match '^\S') {
            $inServices = $false
            $current = $null
            continue
        }
        if ($line -match '^  ([A-Za-z0-9_.-]+):\s*$') {
            $current = $Matches[1]
            if ($required -contains $current) {
                $found[$current] = $true
            }
            continue
        }
        if ($null -ne $current -and $line -match '^    restart:\s*(.+?)\s*$') {
            $value = $Matches[1] -replace '\s+#.*$', ''
            $value = $value -replace '"', '' -replace "'", ''
            if ($value -match '^(always|unless-stopped|on-failure(:[0-9]+)?)$') {
                $hasRestart[$current] = $true
            }
        }
    }

    foreach ($service in $required) {
        if (-not $found.ContainsKey($service) -or -not $hasRestart.ContainsKey($service)) {
            return $false
        }
    }
    return $true
}

function Test-EnvTemplate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Path
    )

    if (-not [System.IO.File]::Exists($Path)) {
        return $false
    }
    foreach ($key in @('UPLOAD_LOCATION', 'DB_DATA_LOCATION', 'DB_PASSWORD', 'DB_USERNAME', 'DB_DATABASE_NAME')) {
        $value = Get-EnvValue -Path $Path -Key $key
        if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) {
            return $false
        }
    }
    return $true
}

function Invoke-FileDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $previousProgress = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $Url -OutFile $DestinationPath -UseBasicParsing -ErrorAction Stop
    }
    catch {
        throw "Failed to download $Url : $($_.Exception.Message)"
    }
    finally {
        $ProgressPreference = $previousProgress
    }
}
