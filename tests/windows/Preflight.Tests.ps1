BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $RepoRoot 'windows/lib/TimeZones.ps1')
    . (Join-Path $RepoRoot 'windows/lib/Common.ps1')
    . (Join-Path $RepoRoot 'windows/lib/Preflight.ps1')
}

Describe 'port preflight' {
    It 'accepts a free port and rejects a listening port' {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        try {
            $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
            Test-PortInUse $port | Should -BeTrue
            { Resolve-PortChoice "$port" } | Should -Throw
            Resolve-PortChoice "$port" -CurrentPort $port -Reconfigure | Should -Be $port
        }
        finally {
            $listener.Stop()
        }

        $free = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $free.Start()
        $freePort = ([System.Net.IPEndPoint]$free.LocalEndpoint).Port
        $free.Stop()
        Resolve-PortChoice "$freePort" | Should -Be $freePort
    }

    It 'rejects invalid port values and normalizes leading zeros' {
        { ConvertTo-PortNumber '0' } | Should -Throw
        { ConvertTo-PortNumber '65536' } | Should -Throw
        { ConvertTo-PortNumber 'abc' } | Should -Throw
        { ConvertTo-PortNumber '' } | Should -Throw
        ConvertTo-PortNumber '02283' | Should -Be 2283
    }
}

Describe 'Docker prerequisite checks' {
    BeforeEach {
        $script:OriginalPath = $env:PATH
        $script:OriginalLog = $env:FAKE_DOCKER_LOG
        Initialize-FakeDocker -BinDir (Join-Path $TestDrive 'bin')
        $env:PATH = (Join-Path $TestDrive 'bin') + [System.IO.Path]::PathSeparator + $script:OriginalPath
        $env:FAKE_DOCKER_LOG = Join-Path $TestDrive 'docker.log'
        [System.IO.File]::WriteAllText($env:FAKE_DOCKER_LOG, '')
        foreach ($name in @('FAKE_COMPOSE_VERSION', 'FAKE_DOCKER_DOWN', 'FAKE_DOCKER_UP_FAIL', 'FAKE_DOCKER_DOWN_FAIL', 'FAKE_DOCKER_VOLUME_EXISTS')) {
            Remove-Item "Env:$name" -ErrorAction SilentlyContinue
        }
    }

    AfterEach {
        $env:PATH = $script:OriginalPath
        if ($null -eq $script:OriginalLog) {
            Remove-Item Env:FAKE_DOCKER_LOG -ErrorAction SilentlyContinue
        }
        else {
            $env:FAKE_DOCKER_LOG = $script:OriginalLog
        }
        foreach ($name in @('FAKE_COMPOSE_VERSION', 'FAKE_DOCKER_DOWN', 'FAKE_DOCKER_UP_FAIL', 'FAKE_DOCKER_DOWN_FAIL', 'FAKE_DOCKER_VOLUME_EXISTS')) {
            Remove-Item "Env:$name" -ErrorAction SilentlyContinue
        }
    }

    It 'parses the fake Compose version as a version object' {
        (Get-ComposeVersion).ToString() | Should -Be '2.29.7'
        $env:FAKE_COMPOSE_VERSION = '2.24.4'
        (Get-ComposeVersion).ToString() | Should -Be '2.24.4'
    }

    It 'rejects Compose older than 2.24.4 and a stopped daemon' {
        $env:FAKE_COMPOSE_VERSION = '2.24.3'
        { Test-DockerPrerequisites } | Should -Throw '*2.24.4*'

        $env:FAKE_COMPOSE_VERSION = '2.29.7'
        $env:FAKE_DOCKER_DOWN = '1'
        { Test-DockerPrerequisites } | Should -Throw '*Docker*'

        $env:FAKE_DOCKER_DOWN = '0'
        { Test-DockerPrerequisites } | Should -Not -Throw
    }
}

Describe 'memory and disk checks' {
    It 'enforces the 6 GiB memory minimum' {
        Test-MemorySufficient (6GB - 1) | Should -BeFalse
        Test-MemorySufficient 6GB | Should -BeTrue
        (Get-TotalMemoryBytes) | Should -BeGreaterThan 0
    }

    It 'flags low disk space below 20 GiB' {
        Test-LowDiskFreeBytes (20GB - 1) | Should -BeTrue
        Test-LowDiskFreeBytes 20GB | Should -BeFalse
        @(Get-DiskSpaceInfo).Count | Should -BeGreaterThan 0
        (Get-FreeBytesForPath $TestDrive) | Should -BeGreaterThan 0
    }
}

Describe 'timezone and prompts' {
    It 'validates IANA-shaped timezone IDs and detects one' {
        Test-ValidTimeZoneId 'Europe/Stockholm' | Should -BeTrue
        Test-ValidTimeZoneId 'Etc/UTC' | Should -BeTrue
        Test-ValidTimeZoneId '../etc/passwd' | Should -BeFalse
        Test-ValidTimeZoneId '/etc/passwd' | Should -BeFalse
        Test-ValidTimeZoneId 'bad zone' | Should -BeFalse
        Test-ValidTimeZoneId 'Europe/' | Should -BeFalse
        Get-DetectedTimeZone | Should -Match '^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$'
    }

    It 'returns the default for empty prompt input and the typed value otherwise' {
        Mock -CommandName Read-Host -MockWith { '' }
        Read-PromptValue 'Web port' '2283' | Should -Be '2283'

        Mock -CommandName Read-Host -MockWith { '2284' }
        Read-PromptValue 'Web port' '2283' | Should -Be '2284'
    }
}
