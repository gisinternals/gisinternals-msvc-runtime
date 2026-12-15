#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'scripts/Vc14Registry.psm1') -Force
Import-Module (Join-Path $repo 'scripts/Vc14Decision.psm1') -Force
$fixtures = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/decisions.json') -Raw | ConvertFrom-Json

function Assert-Equal($Label, $Actual, $Expected) {
    if ($Expected -cne $Actual) {
        throw "$Label expected [$Expected], got [$Actual]."
    }
}

function ConvertTo-RegistryValues($Entries) {
    if ($null -eq $Entries) {
        return $null
    }

    $values = @{}
    foreach ($entry in $Entries.PSObject.Properties) {
        $values[$entry.Name] = @{
            kind = $entry.Value.kind
            value = $entry.Value.value
        }
    }
    return $values
}

$registryValues = @{}
foreach ($case in $fixtures.registryCases) {
    $values = ConvertTo-RegistryValues $case.values
    $registryValues[$case.name] = $values
    $key = 'HKLM\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x86'
    $registry = Resolve-Vc14RegistryEvidence -View Registry32 -Key $key -Values $values
    Assert-Equal "$($case.name) registry status" $registry.status $case.status
    Assert-Equal "$($case.name) registry version" $registry.version $case.version
}

$results = @{}
foreach ($case in $fixtures.targetCases) {
    $architecture = $case.target.Substring(4)
    $key = 'HKLM\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\' + $architecture
    if ($architecture -eq 'x86') {
        $view = 'Registry32'
        $directory = 'C:\Windows\SysWOW64'
    } else {
        $view = 'Registry64'
        $directory = 'C:\Windows\System32'
    }

    if ($case.registryFailure) {
        $registry = [pscustomobject]@{
            status = $case.registryFailure
            view = $view
            key = $key
            values = $null
            version = $null
            detail = 'Synthetic registry read failure'
        }
    } elseif ($case.registryCase) {
        $registry = Resolve-Vc14RegistryEvidence -View $view -Key $key -Values $registryValues[$case.registryCase]
    } else {
        $registeredVersion = '14.10.0.0'
        if ($case.registryVersion) {
            $registeredVersion = $case.registryVersion
        }
        $registry = Resolve-Vc14RegistryEvidence -View $view -Key $key -Values @{
            Installed = @{ kind = 'DWord'; value = 1 }
            Version = @{ kind = 'String'; value = 'v' + $registeredVersion }
        }
    }

    $probe = [pscustomobject]@{ status = 'Passed'; architecture = $case.target; modules = @() }
    if ($case.probeStatus) {
        $probe.status = $case.probeStatus
    } else {
        $probe.modules = @(
            [pscustomobject]@{ name = 'msvcp140.dll'; path = "$directory\msvcp140.dll"; version = '14.10.0.0' }
            [pscustomobject]@{ name = 'vcruntime140.dll'; path = "$directory\vcruntime140.dll"; version = '14.10.0.0' }
            [pscustomobject]@{ name = 'ucrtbase.dll'; path = "$directory\ucrtbase.dll"; version = '10.0.26100.0' }
        )
        if ($case.omitModule) {
            $probe.modules = @($probe.modules | Where-Object { $_.name -ne $case.omitModule })
        }
        if ($case.moduleOverride) {
            $module = $probe.modules | Where-Object { $_.name -eq $case.moduleOverride.name }
            foreach ($property in $case.moduleOverride.PSObject.Properties) {
                $module.($property.Name) = $property.Value
            }
        }
    }

    $metadata = [pscustomobject]@{
        status = 'Ready'
        requiredMinimum = [pscustomobject]@{ version = $fixtures.requiredMinimum; source = 'Synthetic minimum' }
        testedInstaller = [pscustomobject]@{ version = $fixtures.testedInstaller; source = 'Synthetic installer' }
    }
    if ($case.metadataStatus) {
        $metadata.status = $case.metadataStatus
    }
    if ($case.metadataStatus -eq 'Unavailable') {
        $metadata.requiredMinimum = $null
        $metadata.testedInstaller = $null
    }

    $result = Get-Vc14TargetResult -Target $case.target -Metadata $metadata -Registry $registry -Probe $probe -SharedDirectory $directory
    Assert-Equal "$($case.name) target" $result.target $case.target
    Assert-Equal "$($case.name) status" $result.status $case.status
    Assert-Equal "$($case.name) verified flag" $result.verified ($case.status -eq 'Verified')
    Assert-Equal "$($case.name) exit code" (Get-Vc14ExitCode -Results @($result)) $case.exitCode
    if ([string]::IsNullOrWhiteSpace($result.nextAction)) {
        throw "$($case.name) has no suggested next action."
    }

    if ($case.registryComparison) {
        Assert-Equal "$($case.name) registry comparison" $result.comparison.registry $case.registryComparison
    }
    if ($case.installerComparison) {
        Assert-Equal "$($case.name) installer comparison" $result.comparison.testedInstaller $case.installerComparison
    }
    if ($case.moduleComparison) {
        $module = $result.comparison.modules | Where-Object { $_.name -eq $case.moduleOverride.name }
        Assert-Equal "$($case.name) module comparison" $module.relativeToMinimum $case.moduleComparison
    }
    $results[$case.name] = $result
}

foreach ($case in $fixtures.combinedCases) {
    $batch = @($case.cases | ForEach-Object { $results[$_] })
    Assert-Equal "$($case.name) exit code" (Get-Vc14ExitCode -Results $batch) $case.exitCode
}

Write-Host "Passed $($fixtures.registryCases.Count) registry, $($fixtures.targetCases.Count) target, and $($fixtures.combinedCases.Count) combined decision fixtures."
