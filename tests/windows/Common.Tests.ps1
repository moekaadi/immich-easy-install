$isWindowsHostAtDiscovery = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $RepoRoot 'windows/lib/TimeZones.ps1')
    . (Join-Path $RepoRoot 'windows/lib/Common.ps1')
}

Describe 'pinned version and release URLs' {
    It 'loads the pinned tag and rejects non-exact or missing tags' {
        Get-PinnedVersion (Join-Path $RepoRoot 'config/immich-version.conf') | Should -Be 'v4.0.1'

        $bad = Join-Path $TestDrive 'bad.conf'
        Set-Content -LiteralPath $bad -Value 'IMMICH_VERSION=v4'
        { Get-PinnedVersion $bad } | Should -Throw

        Set-Content -LiteralPath $bad -Value 'IMMICH_VERSION='
        { Get-PinnedVersion $bad } | Should -Throw

        Set-Content -LiteralPath $bad -Value 'OTHER=value'
        { Get-PinnedVersion $bad } | Should -Throw
    }

    It 'builds exact official asset URLs and rejects unknown assets' {
        Get-ReleaseAssetUrl 'v4.0.1' 'docker-compose.yml' | Should -Be 'https://github.com/immich-app/immich/releases/download/v4.0.1/docker-compose.yml'
        Get-ReleaseAssetUrl 'v4.0.1' 'example.env' | Should -Be 'https://github.com/immich-app/immich/releases/download/v4.0.1/example.env'
        { Get-ReleaseAssetUrl 'v4.0.1' 'evil.sh' } | Should -Throw
        { Get-ReleaseAssetUrl 'v4' 'example.env' } | Should -Throw
    }
}

Describe 'password generation' {
    It 'generates 32 characters from A-Za-z0-9 and differs between calls' {
        $first = New-RandomPassword
        $second = New-RandomPassword
        $first | Should -Match '^[A-Za-z0-9]{32}$'
        $second | Should -Match '^[A-Za-z0-9]{32}$'
        $first | Should -Not -Be $second
    }

    It 'honors a custom length' {
        New-RandomPassword -Length 12 | Should -Match '^[A-Za-z0-9]{12}$'
        { New-RandomPassword -Length 0 } | Should -Throw
    }
}

Describe 'env file values' {
    It 'round-trips spaces, apostrophes, dollar signs, quotes, and backslashes' {
        $values = @(
            'C:\Users\Moe\My Photos',
            "C:\Users\O'Brien",
            '$HOME\photos',
            'C:/Users/Moe/My Photos',
            'C:\Users\Moe\$HOME\"q"\back\slash'
        )
        $path = Join-Path $TestDrive 'env'
        foreach ($value in $values) {
            $line = 'UPLOAD_LOCATION=' + (ConvertTo-EnvValue $value) + "`n"
            [System.IO.File]::WriteAllText($path, $line, (New-Object System.Text.UTF8Encoding($false)))
            Get-EnvValue $path 'UPLOAD_LOCATION' | Should -Be $value
        }
    }

    It 'rejects newlines and carriage returns in values' {
        { ConvertTo-EnvValue "bad`nvalue" } | Should -Throw
        { ConvertTo-EnvValue "bad`rvalue" } | Should -Throw
    }

    It 'returns null for commented and missing keys' {
        Get-EnvValue (Join-Path $RepoRoot 'tests/fixtures/example.env') 'TZ' | Should -BeNullOrEmpty
        Get-EnvValue (Join-Path $RepoRoot 'tests/fixtures/example.env') 'NOT_A_KEY' | Should -BeNullOrEmpty
        Get-EnvValue (Join-Path $TestDrive 'does-not-exist.env') 'ANY' | Should -BeNullOrEmpty
    }

    It 'updates commented TZ, preserves comments, avoids duplicates, and writes LF without BOM' {
        $envPath = Join-Path $TestDrive '.env'
        Copy-Item (Join-Path $RepoRoot 'tests/fixtures/example.env') $envPath
        Set-EnvFileValues $envPath $envPath ([ordered]@{
                TZ               = 'Europe/Stockholm'
                UPLOAD_LOCATION  = "$TestDrive\My Photos"
                IMMICH_WEB_PORT  = '2283'
            })
        Set-EnvFileValues $envPath $envPath ([ordered]@{ IMMICH_WEB_PORT = '2284' })

        $text = [System.IO.File]::ReadAllText($envPath)
        $text | Should -Match '(?m)^TZ=Europe/Stockholm$'
        $text | Should -Not -Match '(?m)^# TZ='
        $text | Should -Match '(?m)^IMMICH_WEB_PORT=2284$'
        $text | Should -Match '(?m)^DB_PASSWORD=postgres$'
        $text | Should -Match '(?m)^# Connection secret for postgres$'
        $text | Should -Not -Match "`r"
        ([regex]::Matches($text, '(?m)^IMMICH_WEB_PORT=')).Count | Should -Be 1

        $bytes = [System.IO.File]::ReadAllBytes($envPath)
        ($bytes.Length -lt 3 -or -not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) | Should -BeTrue
    }

    It 'supports separate template and destination files' {
        $template = Join-Path $TestDrive 'template.env'
        $dest = Join-Path $TestDrive 'out.env'
        Copy-Item (Join-Path $RepoRoot 'tests/fixtures/example.env') $template
        Set-EnvFileValues $template $dest ([ordered]@{ DB_PASSWORD = 'Secret123' })
        Get-EnvValue $dest 'DB_PASSWORD' | Should -Be 'Secret123'
        Get-EnvValue $template 'DB_PASSWORD' | Should -Be 'postgres'
    }

    It 'writes text as UTF-8 without BOM and without changing line endings' {
        $path = Join-Path $TestDrive 'text.txt'
        Write-TextFile $path "line1`nline2`n"
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes.Length | Should -Be 12
        ($bytes[0] -eq 0x6C) | Should -BeTrue
        $bytes[0..2] | Should -Not -Contain 0xEF
        [System.IO.File]::ReadAllText($path) | Should -Be "line1`nline2`n"
    }
}

Describe 'database location rules' {
    It 'accepts only the named volume or a WSL UNC path with a path below the distro' {
        $volume = Resolve-DatabaseLocation 'immich_postgres'
        $volume.Kind | Should -Be 'Volume'
        $volume.Value | Should -Be 'immich_postgres'

        $wsl = Resolve-DatabaseLocation '\\wsl$\Ubuntu\home\moe\immich\postgres'
        $wsl.Kind | Should -Be 'Wsl'
        $wsl.Value | Should -Be '\\wsl$\Ubuntu\home\moe\immich\postgres'

        (Resolve-DatabaseLocation '\\wsl.localhost\Ubuntu\home\moe\immich\postgres').Kind | Should -Be 'Wsl'
        (Resolve-DatabaseLocation '//wsl$/Ubuntu/home/moe/postgres').Kind | Should -Be 'Wsl'

        { Resolve-DatabaseLocation 'C:\immich\postgres' } | Should -Throw
        { Resolve-DatabaseLocation 'D:/immich/postgres' } | Should -Throw
        { Resolve-DatabaseLocation '.\postgres' } | Should -Throw
        { Resolve-DatabaseLocation '\\server\share\postgres' } | Should -Throw
        { Resolve-DatabaseLocation '\\wsl$\Ubuntu' } | Should -Throw
        { Resolve-DatabaseLocation '\\wsl$\Ubuntu\\' } | Should -Throw
        { Resolve-DatabaseLocation '\\wsl$\Ubuntu\..\postgres' } | Should -Throw
        { Resolve-DatabaseLocation 'other_volume' } | Should -Throw
        { Resolve-DatabaseLocation '' } | Should -Throw
    }
}

Describe 'Windows path handling' {
    It 'normalizes relative, parent, slash, rooted, and UNC paths' {
        Resolve-NormalizedPath 'photos' 'C:\Users\Moe\immich' | Should -Be 'C:\Users\Moe\immich\photos'
        Resolve-NormalizedPath 'C:/Users/Moe/immich/./library' 'C:\Users\Moe\immich' | Should -Be 'C:\Users\Moe\immich\library'
        Resolve-NormalizedPath 'C:\Users\Moe\immich\..\photos' 'C:\Users\Moe\immich' | Should -Be 'C:\Users\Moe\photos'
        Resolve-NormalizedPath '\photos' 'C:\Users\Moe\immich' | Should -Be 'C:\photos'
        Resolve-NormalizedPath 'C:\..\..' 'C:\Users\Moe\immich' | Should -Be 'C:\'
        Resolve-NormalizedPath '\\server\share\a\..\b' 'C:\Users\Moe\immich' | Should -Be '\\server\share\b'
    }

    It 'rejects empty, newline, control, and invalid-character paths' {
        { Resolve-NormalizedPath '' 'C:\Users\Moe\immich' } | Should -Throw
        { Resolve-NormalizedPath '   ' 'C:\Users\Moe\immich' } | Should -Throw
        { Resolve-NormalizedPath "bad`npath" 'C:\Users\Moe\immich' } | Should -Throw
        { Resolve-NormalizedPath 'C:\bad<name>' 'C:\Users\Moe\immich' } | Should -Throw
        { Resolve-NormalizedPath 'C:relative' 'C:\Users\Moe\immich' } | Should -Throw
    }

    It 'normalizes POSIX paths only on non-Windows test hosts' -Skip:$isWindowsHostAtDiscovery {
        Resolve-NormalizedPath '/tmp/a/../b' '/tmp/base' | Should -Be '/tmp/b'
        Resolve-NormalizedPath 'photos' '/tmp/immich' | Should -Be '/tmp/immich/photos'
        Resolve-NormalizedPath '../../etc' '/tmp/immich' | Should -Be '/etc'
        Test-PathIsSafeTarget '/' '/tmp/immich' | Should -BeFalse
        Test-PathIsSafeTarget '/tmp' '/tmp/immich' | Should -BeFalse
        Test-PathIsSafeTarget '/tmp/immich' '/tmp/immich' | Should -BeFalse
        Test-PathIsSafeTarget '/tmp/immich/library' '/tmp/immich' | Should -BeTrue
        Test-PathsOverlap '/tmp/a' '/tmp/a/b' | Should -BeTrue
        Test-PathsOverlap '/tmp/a' '/tmp/ab' | Should -BeFalse
    }

    It 'round-trips UNC library paths through compose formatting and env values' {
        $original = '\\nas\photos\My Photos'
        $compose = ConvertTo-ComposePath $original
        $compose | Should -Be $original

        $envPath = Join-Path $TestDrive 'unc.env'
        [System.IO.File]::WriteAllText($envPath, 'UPLOAD_LOCATION=' + (ConvertTo-EnvValue $compose) + "`n", (New-Object System.Text.UTF8Encoding($false)))
        $decoded = Get-EnvValue $envPath 'UPLOAD_LOCATION'
        Resolve-NormalizedPath -Path $decoded -BasePath 'C:\Users\Moe\immich' | Should -Be $original
        Resolve-NormalizedPath -Path '//nas/photos/My Photos' -BasePath 'C:\Users\Moe\immich' | Should -Be $original
        Resolve-NormalizedPath -Path '//wsl$/Ubuntu/home/moe/photos' -BasePath 'C:\Users\Moe\immich' | Should -Be '\\wsl$\Ubuntu\home\moe\photos'
    }

    It 'treats drives, UNC share roots, install root, and ancestors as unsafe' {
        Test-PathIsSafeTarget 'C:\' 'C:\Users\Moe\immich' | Should -BeFalse
        Test-PathIsSafeTarget 'D:\' 'C:\Users\Moe\immich' | Should -BeFalse
        Test-PathIsSafeTarget '\\server\share' 'C:\Users\Moe\immich' | Should -BeFalse
        Test-PathIsSafeTarget 'C:\Users\Moe' 'C:\Users\Moe\immich' | Should -BeFalse
        Test-PathIsSafeTarget 'C:\Users\Moe\immich' 'C:\Users\Moe\immich' | Should -BeFalse
        Test-PathIsSafeTarget 'C:\Users\Moe\immich\library' 'C:\Users\Moe\immich' | Should -BeTrue
        Test-PathIsSafeTarget 'c:\users\moe\immich\library' 'C:\Users\Moe\immich' | Should -BeTrue
        Test-PathIsSafeTarget 'C:\Users\Moe\immich2' 'C:\Users\Moe\immich' | Should -BeTrue
    }

    It 'detects overlapping paths case-insensitively but not shared prefixes' {
        Test-PathsOverlap 'C:\immich\library' 'C:\immich\library\sub' | Should -BeTrue
        Test-PathsOverlap 'c:\IMMICH\Library' 'C:\immich\library' | Should -BeTrue
        Test-PathsOverlap 'C:\immich\library' 'C:\immich\library2' | Should -BeFalse
    }

    It 'converts library paths to forward slashes for Compose' {
        ConvertTo-ComposePath 'C:\Users\Moe\My Photos' | Should -Be 'C:/Users/Moe/My Photos'
    }

    It 'rejects an existing file as a directory target on Windows' -Skip:(-not $isWindowsHostAtDiscovery) {
        $file = Join-Path $TestDrive 'file.txt'
        Set-Content -LiteralPath $file -Value 'x'
        { Assert-SafeDirectoryTarget $file $TestDrive 'Library path' } | Should -Throw
        $dir = Join-Path $TestDrive 'library'
        New-Item -ItemType Directory -Path $dir | Out-Null
        { Assert-SafeDirectoryTarget $dir $TestDrive 'Library path' } | Should -Not -Throw
    }

    It 'rejects the drive root as a directory target on Windows' -Skip:(-not $isWindowsHostAtDiscovery) {
        { Assert-SafeDirectoryTarget 'C:\' 'C:\Users\Moe\immich' 'Library path' } | Should -Throw
    }
}

Describe 'timezone mapping' {
    It 'maps common Windows timezone IDs to IANA names' {
        Convert-WindowsTimeZoneToIana 'W. Europe Standard Time' | Should -Be 'Europe/Berlin'
        Convert-WindowsTimeZoneToIana 'Central Standard Time' | Should -Be 'America/Chicago'
        Convert-WindowsTimeZoneToIana 'Tokyo Standard Time' | Should -Be 'Asia/Tokyo'
        Convert-WindowsTimeZoneToIana 'UTC' | Should -Be 'Etc/UTC'
        Convert-WindowsTimeZoneToIana 'Europe/Stockholm' | Should -Be 'Europe/Stockholm'
        Convert-WindowsTimeZoneToIana 'Not A Real Zone' | Should -Be 'Etc/UTC'
    }
}

Describe 'compose and env validation' {
    It 'accepts valid restart policies and rejects missing or disabled ones' {
        Test-ComposeRestartPolicies (Join-Path $RepoRoot 'tests/fixtures/docker-compose.valid.yml') | Should -BeTrue
        Test-ComposeRestartPolicies (Join-Path $RepoRoot 'tests/fixtures/docker-compose.missing-restart.yml') | Should -BeFalse
        Test-ComposeRestartPolicies (Join-Path $RepoRoot 'tests/fixtures/docker-compose.no-restart.yml') | Should -BeFalse
        Test-ComposeRestartPolicies (Join-Path $TestDrive 'missing-compose.yml') | Should -BeFalse
    }

    It 'requires all active env template keys' {
        Test-EnvTemplate (Join-Path $RepoRoot 'tests/fixtures/example.env') | Should -BeTrue
        $missing = Join-Path $TestDrive 'missing.env'
        Get-Content (Join-Path $RepoRoot 'tests/fixtures/example.env') | Where-Object { $_ -notmatch '^DB_PASSWORD=' } | Set-Content -LiteralPath $missing
        Test-EnvTemplate $missing | Should -BeFalse
    }

    It 'renders the Windows override with localhost port and named database volume' {
        $yaml = New-ComposeOverrideContent
        $yaml | Should -Match 'ports: !override'
        $yaml | Should -Match '127\.0\.0\.1:\$\{IMMICH_WEB_PORT\}:2283'
        $yaml | Should -Match 'volumes: !override'
        $yaml | Should -Match '\$\{DB_DATA_LOCATION\}:/var/lib/postgresql/data'
        $yaml | Should -Match 'name: immich_postgres'
    }
}
