#Requires -Version 5.1

[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string] $ProbeRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-Equal($Label, $Actual, $Expected) {
    if ($Expected -cne $Actual) {
        throw "$Label expected [$Expected], got [$Actual]."
    }
}

$command = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Test-Vc14Runtime.ps1'
$json = & $command -JsonPath '-' @PSBoundParameters
$inventoryExit = $LASTEXITCODE
Write-Output $json

Assert-Equal 'Inventory exit code' $inventoryExit 1
$report = $json | ConvertFrom-Json
Assert-Equal 'Inventory schema version' $report.schemaVersion 1
Assert-Equal 'Inventory exit code in report' $report.exitCode $inventoryExit

$targets = [ordered]@{ 'win-x86' = 'Registry32'; 'win-x64' = 'Registry64' }
Assert-Equal 'Inventory target count' $report.targets.Count $targets.Count
foreach ($target in $targets.Keys) {
    $rows = @($report.targets | Where-Object { $_.target -ceq $target })
    Assert-Equal "$target result count" $rows.Count 1
    $result = $rows[0]
    Assert-Equal "$target registry view" $result.registry.view $targets[$target]
    Assert-Equal "$target registry status" $result.registry.status 'Missing'
    Assert-Equal "$target inventory status" $result.status 'RegistryMissing'
    if ($result.verified -isnot [bool] -or $result.verified) {
        throw "$target expected verified to be false."
    }

    $probe = $result.probe
    Assert-Equal "$target probe status" $probe.status 'LaunchFailed'
    # STATUS_DLL_NOT_FOUND when the child starts, or ERROR_MOD_NOT_FOUND from CreateProcess.
    if ($probe.exitCodeHex -ne '0xC0000135' -and $probe.nativeErrorCode -ne 126) {
        throw "$target expected a missing DLL loader error, got exit status [$($probe.exitCodeHex)] and native error [$($probe.nativeErrorCode)]."
    }
}

Write-Host 'Both targets reported a missing VC14 registry key and a DLL load failure.'
exit 0
