#Requires -Version 5.1

[CmdletBinding()]
param(
    [string] $ProbeRoot,
    [ValidateSet(32, 64)] [int] $ExpectedProcessBits
)

$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or -not [Environment]::Is64BitOperatingSystem) {
    throw 'The combined x86 and x64 smoke test requires 64-bit Windows.'
}
$processBits = [IntPtr]::Size * 8
if ($ExpectedProcessBits -and $processBits -ne $ExpectedProcessBits) {
    throw "Expected a $ExpectedProcessBits-bit PowerShell process, got $processBits-bit."
}

function Assert-Equal($Label, $Actual, $Expected) {
    if ($Expected -cne $Actual) {
        throw "$Label expected [$Expected], got [$Actual]."
    }
}

$repo = Split-Path -Parent $PSScriptRoot
$command = Join-Path $repo 'scripts/Test-Vc14Runtime.ps1'
$manifestRoot = Join-Path $PSScriptRoot 'fixtures/manifests'
$targets = [ordered]@{ 'win-x86' = 'Registry32'; 'win-x64' = 'Registry64' }
$targetNames = @($targets.Keys)
$tempPath = Join-Path ([System.IO.Path]::GetTempPath()) ('vc14-smoke-' + [guid]::NewGuid())
$reportPath = "$tempPath.json"

# Check inventory and the JSON success stream without a probe executable.
$inventoryJson = & $command -Target $targetNames -ProbeRoot $tempPath -JsonPath '-'
$inventoryExit = $LASTEXITCODE
if ($inventoryExit -notin @(1, 2)) {
    throw "Expected exit 1 or 2 with missing probes, got $inventoryExit."
}
$inventory = ($inventoryJson -join "`n") | ConvertFrom-Json
Assert-Equal 'Inventory schema version' $inventory.schemaVersion 1
Assert-Equal 'Inventory exit code in report' $inventory.exitCode $inventoryExit
Assert-Equal 'Inventory target count' $inventory.targets.Count $targets.Count

foreach ($target in $targetNames) {
    $result = $inventory.targets | Where-Object { $_.target -eq $target }
    Assert-Equal "$target inventory registry view" $result.registry.view $targets[$target]
    Assert-Equal "$target inventory probe status" $result.probe.status 'Missing'
    Assert-Equal "$target inventory verified flag" $result.verified $false
}

$probeOptions = @{}
if ($ProbeRoot) {
    $probeOptions.ProbeRoot = $ProbeRoot
}

try {
    # A non-PE fixture exercises CreateProcess failure with the runtime left intact.
    $failureDirectory = Join-Path $tempPath 'win-x86'
    [void][IO.Directory]::CreateDirectory($failureDirectory)
    [IO.File]::WriteAllText((Join-Path $failureDirectory 'vc14-probe.exe'), 'Synthetic launch failure')
    $failureJson = & $command -Target win-x86 -ProbeRoot $tempPath -JsonPath '-'
    $failure = ($failureJson -join "`n") | ConvertFrom-Json
    Assert-Equal 'Invalid executable probe status' $failure.targets[0].probe.status 'LaunchFailed'
    Assert-Equal 'Invalid executable verified flag' $failure.targets[0].verified $false
    if (-not $failure.targets[0].probe.nativeErrorCode) {
        throw 'Expected a native Windows error code for the invalid executable.'
    }

    & $command -Target $targetNames -ManifestRoot $manifestRoot -AllowTestFixtures -JsonPath $reportPath @probeOptions
    $verificationExit = $LASTEXITCODE
    $verification = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
    Assert-Equal 'Fixture verification schema version' $verification.schemaVersion 1
    Assert-Equal 'Fixture verification exit code in report' $verification.exitCode $verificationExit
    Assert-Equal 'Fixture verification target count' $verification.targets.Count $targets.Count

    foreach ($target in $targetNames) {
        $result = $verification.targets | Where-Object { $_.target -eq $target }
        Assert-Equal "$target fixture registry view" $result.registry.view $targets[$target]
        Assert-Equal "$target fixture probe status" $result.probe.status 'Passed'
        Assert-Equal "$target fixture status" $result.status 'FixturePass'
        Assert-Equal "$target fixture verified flag" $result.verified $false

        foreach ($name in @('msvcp140.dll', 'vcruntime140.dll', 'ucrtbase.dll')) {
            $module = $result.probe.modules | Where-Object { $_.name -eq $name }
            if ($null -eq $module -or -not [System.IO.Path]::IsPathRooted($module.path) -or
                $module.version -notmatch '^\d+\.\d+\.\d+\.\d+$') {
                throw "$target lacks a full path and four-part file version for $name."
            }
        }
    }
    Assert-Equal 'Fixture verification process exit code' $verificationExit 3
} finally {
    if (Test-Path -LiteralPath $tempPath) {
        Remove-Item -LiteralPath $tempPath -Recurse
    }
    if (Test-Path -LiteralPath $reportPath) {
        Remove-Item -LiteralPath $reportPath
    }
}

Write-Host "Passed combined runtime inventory and probe smoke tests in $processBits-bit PowerShell."
exit 0
