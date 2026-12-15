#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('win-x86', 'win-x64')]
    [string[]]$Target = @('win-x86', 'win-x64'),
    [string]$ManifestRoot = (Join-Path $PSScriptRoot '../manifests/vc14'),
    [string]$ProbeRoot = (Join-Path $PSScriptRoot '../artifacts/probes'),
    [string]$JsonPath = '-',
    [switch]$AllowTestFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-Vc14Metadata {
    param([string]$Path, [string]$Target, [switch]$AllowTestFixtures)

    $metadata = [ordered]@{
        status = 'Unavailable'
        path = $Path
        testFixture = $null
        requiredMinimum = $null
        testedInstaller = $null
        detail = $null
    }

    try {
        $manifest = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($manifest -isnot [pscustomobject] -or
            ($manifest.schemaVersion -isnot [int] -and $manifest.schemaVersion -isnot [long]) -or
            $manifest.schemaVersion -ne 1 -or $manifest.target -cne $Target -or
            $manifest.testFixture -isnot [bool]) {
            throw 'Manifest schema, target or fixture marker is invalid.'
        }
        $metadata.testFixture = $manifest.testFixture

        foreach ($name in @('requiredMinimum', 'testedInstaller')) {
            $entry = $manifest.$name
            if ($null -eq $entry) { continue }
            if ($entry -isnot [pscustomobject] -or $entry.source -isnot [string] -or
                [string]::IsNullOrWhiteSpace($entry.source)) {
                throw "$name requires a source."
            }
            $version = ConvertTo-Vc14Version $entry.version
            if ($null -eq $version) { throw "$name requires a numeric v14 version." }

            $record = [ordered]@{ version = $version.ToString(); source = $entry.source }
            if ($name -eq 'testedInstaller') {
                if ($entry.sha256 -isnot [string] -or $entry.sha256 -cnotmatch '\A[0-9a-fA-F]{64}\z') {
                    throw 'testedInstaller requires a SHA-256 digest.'
                }
                $record.sha256 = $entry.sha256
            }
            $metadata[$name] = [pscustomobject]$record
        }

        if ($manifest.testFixture -and -not $AllowTestFixtures) {
            $metadata.status = 'FixtureDisabled'
            $metadata.detail = 'Synthetic metadata requires -AllowTestFixtures.'
        } elseif ($null -eq $metadata.requiredMinimum) {
            $metadata.detail = 'The manifest has no verified consumer minimum.'
        } elseif ($manifest.testFixture) {
            $metadata.status = 'Fixture'
        } else {
            $metadata.status = 'Ready'
        }
    } catch [System.Management.Automation.ItemNotFoundException] {
        $metadata.detail = 'No target manifest was found.'
    } catch {
        $metadata.status = 'Invalid'
        $metadata.detail = $_.Exception.Message
    }

    return [pscustomobject]$metadata
}

function Invoke-Vc14Probe {
    param([string]$Path, [string]$Target, [string]$SharedDirectory)

    $probe = [ordered]@{
        status = 'Unsupported'
        path = $Path
        sharedDirectory = $SharedDirectory
        exitCode = $null
        exitCodeHex = $null
        nativeErrorCode = $null
        modules = @()
        detail = $null
    }
    if ([string]::IsNullOrEmpty($SharedDirectory)) {
        $probe.detail = 'The target Windows system directory is unavailable.'
        return [pscustomobject]$probe
    }

    try {
        $executable = Get-Item -LiteralPath $Path -Force
        $directory = Get-Item -LiteralPath (Split-Path -Parent $Path) -Force
        $entries = @(Get-ChildItem -LiteralPath $directory.FullName -Force)
        if ($executable.PSIsContainer -or $entries.Count -ne 1 -or
            (($executable.Attributes -bor $directory.Attributes) -band [IO.FileAttributes]::ReparsePoint)) {
            $probe.status = 'UncleanDirectory'
            $probe.detail = 'The probe directory must contain only the executable.'
            return [pscustomobject]$probe
        }
    } catch [System.Management.Automation.ItemNotFoundException] {
        $probe.status = 'Missing'
        $probe.detail = 'Build or supply the matching probe executable.'
        return [pscustomobject]$probe
    } catch {
        $probe.status = 'Unreadable'
        $probe.detail = $_.Exception.Message
        return [pscustomobject]$probe
    }

    $process = [Diagnostics.Process]::new()
    try {
        $probe.status = 'LaunchFailed'
        if (-not ('GISInternals.Vc14ProbeErrorMode' -as [type])) {
            Add-Type -Namespace GISInternals -Name Vc14ProbeErrorMode -MemberDefinition @'
        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        public static extern uint GetErrorMode();
        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        public static extern uint SetErrorMode(uint mode);
'@
        }
        $process.StartInfo.FileName = $executable.FullName
        $process.StartInfo.WorkingDirectory = $executable.DirectoryName
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        $process.StartInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
        $process.StartInfo.EnvironmentVariables['PATH'] = $SharedDirectory

        # The child inherits this mode. Suppress loader and crash dialogs during unattended checks.
        $errorMode = [GISInternals.Vc14ProbeErrorMode]::GetErrorMode()
        [void][GISInternals.Vc14ProbeErrorMode]::SetErrorMode($errorMode -bor 3)
        try {
            if (-not $process.Start()) { throw 'Windows did not start the probe.' }
        } finally {
            [void][GISInternals.Vc14ProbeErrorMode]::SetErrorMode($errorMode)
        }

        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) {
            $probe.status = 'TimedOut'
            $probe.detail = 'The probe did not exit within 15 seconds.'
            if (-not $process.HasExited) { $process.Kill() }
            return [pscustomobject]$probe
        }

        $probe.exitCode = $process.ExitCode
        $probe.exitCodeHex = '0x{0:X8}' -f $process.ExitCode
        if ($process.ExitCode -ne 0) {
            $probe.detail = "The probe exited with $($probe.exitCodeHex). $($stderr.GetAwaiter().GetResult().Trim())".TrimEnd()
            return [pscustomobject]$probe
        }

        $probe.status = 'InvalidOutput'
        $payload = $stdout.GetAwaiter().GetResult() | ConvertFrom-Json
        if ($payload -isnot [pscustomobject] -or
            ($payload.schemaVersion -isnot [int] -and $payload.schemaVersion -isnot [long]) -or
            $payload.schemaVersion -ne 1 -or
            $payload.architecture -cne $Target -or $payload.modules -isnot [array]) {
            throw 'Probe schema, architecture or module list is invalid.'
        }
        foreach ($module in $payload.modules) {
            if ($module -isnot [pscustomobject] -or $module.name -isnot [string] -or
                $module.name -cnotmatch '\A[a-z0-9][a-z0-9_.-]*\.dll\z' -or
                $module.path -isnot [string] -or [string]::IsNullOrWhiteSpace($module.path) -or
                ($null -ne $module.version -and $module.version -isnot [string])) {
                throw 'The probe reported an invalid module record.'
            }
        }
        $probe.modules = $payload.modules
        $probe.status = 'Passed'
    } catch {
        $exception = $_.Exception.GetBaseException()
        if ($exception -is [ComponentModel.Win32Exception]) {
            $probe.nativeErrorCode = $exception.NativeErrorCode
        }
        $probe.detail = $exception.Message
    } finally {
        $process.Dispose()
    }

    return [pscustomobject]$probe
}

try {
    Import-Module (Join-Path $PSScriptRoot 'Vc14Version.psm1')
    Import-Module (Join-Path $PSScriptRoot 'Vc14Decision.psm1')
    Import-Module (Join-Path $PSScriptRoot 'Vc14Registry.psm1')

    $manifestDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ManifestRoot)
    $probeDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ProbeRoot)
    $windows = [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
    $results = @(foreach ($architecture in ($Target | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)) {
        $registry = Get-Vc14RegistryEvidence -Target $architecture
        $metadata = Read-Vc14Metadata -Path (Join-Path $manifestDirectory "$architecture.json") `
            -Target $architecture -AllowTestFixtures:$AllowTestFixtures
        $sharedDirectory = ''
        if ($windows -and ($architecture -eq 'win-x86' -or [Environment]::Is64BitOperatingSystem)) {
            $folder = 'System32'
            if ($architecture -eq 'win-x86' -and [Environment]::Is64BitOperatingSystem) { $folder = 'SysWOW64' }
            $sharedDirectory = Join-Path $windows $folder
        }
        $probe = Invoke-Vc14Probe -Path (Join-Path $probeDirectory "$architecture/vc14-probe.exe") `
            -Target $architecture -SharedDirectory $sharedDirectory
        Get-Vc14TargetResult -Target $architecture -Registry $registry -Metadata $metadata `
            -Probe $probe -SharedDirectory $sharedDirectory
    })

    $exitCode = Get-Vc14ExitCode -Results $results
    $report = [ordered]@{
        schemaVersion = 1
        observedAtUtc = [DateTime]::UtcNow.ToString('o')
        targets = $results
        exitCode = $exitCode
    }
    $json = $report | ConvertTo-Json -Depth 15
    if ($JsonPath -eq '-') {
        Write-Output $json
    } else {
        $outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JsonPath)
        [IO.File]::WriteAllText($outputPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }

    foreach ($result in $results) {
        $registered = $result.registry.status
        if ($result.registry.version) { $registered += " $($result.registry.version)" }
        $minimum = $result.metadata.status
        if ($result.comparison.registry -ne 'Unavailable') {
            $minimum = "$($result.metadata.requiredMinimum.version) ($($result.comparison.registry) registry)"
        }
        $probeStatus = $result.probe.status
        if ($result.probe.exitCode) { $probeStatus += " $($result.probe.exitCodeHex)" }
        [Console]::Error.WriteLine("$($result.target) $($result.status) | registry $registered | minimum $minimum | probe $probeStatus | $($result.nextAction)")
    }
    exit $exitCode
} catch {
    [Console]::Error.WriteLine("VC14 inventory could not produce a report. $($_.Exception.Message)")
    exit 4
}
