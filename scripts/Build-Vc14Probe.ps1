#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [ValidateSet('win-x86', 'win-x64')]
    [string[]] $Target = @('win-x86', 'win-x64'),

    [ValidateNotNullOrEmpty()]
    [string] $ProbeRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts/probes')
)

$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Building the probes requires Windows, Visual Studio 2022 C++ tools and CMake 3.21 or newer.'
}

$cmake = Get-Command cmake -CommandType Application | Select-Object -First 1
$source = Join-Path (Split-Path -Parent $PSScriptRoot) 'tests/probe'
$outputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ProbeRoot)
$platform = @{ 'win-x86' = 'Win32'; 'win-x64' = 'x64' }
$exeName = 'vc14-probe.exe'

foreach ($rid in ($Target | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)) {
    $probeDirectory = Join-Path $outputRoot $rid
    $null = [IO.Directory]::CreateDirectory($probeDirectory)
    $directoryItem = Get-Item -LiteralPath $probeDirectory -Force
    if ($directoryItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Select a regular probe directory with -ProbeRoot. Path '$probeDirectory' is a reparse point."
    }

    $otherEntries = Get-ChildItem -LiteralPath $probeDirectory -Force | Where-Object {
        $_.Name -cne $exeName -or $_.PSIsContainer -or
            ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
    }
    if ($otherEntries) {
        throw "The probe directory must contain only the probe executable. Select a separate directory with -ProbeRoot. Path is '$probeDirectory'."
    }

    # Build outside the launch directory. Keep staging on the same volume for a complete-file move.
    $build = Join-Path $outputRoot ("build-$rid-" + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($build)
    try {
        & $cmake.Source -S $source -B $build -G 'Visual Studio 17 2022' -A $platform[$rid] -T v143
        if ($LASTEXITCODE -ne 0) {
            throw "CMake configure failed for $rid with exit code $LASTEXITCODE."
        }
        & $cmake.Source --build $build --config Release --target vc14-probe
        if ($LASTEXITCODE -ne 0) {
            throw "CMake build failed for $rid with exit code $LASTEXITCODE."
        }

        $builtProbe = Join-Path (Join-Path $build 'Release') $exeName
        $stagedProbe = Join-Path $probeDirectory $exeName
        if ([IO.File]::Exists($stagedProbe)) {
            [IO.File]::Replace($builtProbe, $stagedProbe, [NullString]::Value)
        } else {
            [IO.File]::Move($builtProbe, $stagedProbe)
        }
        Write-Output $stagedProbe
    } finally {
        Remove-Item -LiteralPath $build -Recurse -Force
    }
}
