Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Vc14Version.psm1') -ErrorAction Stop

function Compare-Vc14Version {
    param([version]$Observed, [version]$Minimum)

    if ($null -eq $Observed -or $null -eq $Minimum) { return 'Unavailable' }
    if ($Observed -lt $Minimum) { return 'Older' }
    if ($Observed -gt $Minimum) { return 'Newer' }
    return 'Equal'
}

function Get-Vc14TargetResult {
    param(
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)]$Metadata,
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)]$Probe,
        [AllowEmptyString()][string]$SharedDirectory
    )

    $minimum = $null
    if ($Metadata.status -in @('Ready', 'Fixture') -and $null -ne $Metadata.requiredMinimum) {
        $minimum = ConvertTo-Vc14Version $Metadata.requiredMinimum.version
    }
    $installer = $null
    if ($null -ne $Metadata.testedInstaller) {
        $installer = ConvertTo-Vc14Version $Metadata.testedInstaller.version
    }
    $installed = $null
    if ($Registry.status -eq 'Installed') {
        $installed = ConvertTo-Vc14Version $Registry.version
    }
    $registryComparison = Compare-Vc14Version $installed $minimum

    $moduleComparisons = @()
    $probeIssues = @()
    if ($Probe.status -eq 'Passed') {
        $seen = @{}
        foreach ($module in $Probe.modules) {
            # Only System32 or SysWOW64 for this target can supply the shared files.
            if ([string]::IsNullOrEmpty($SharedDirectory) -or
                -not [string]::Equals($module.path, "$($SharedDirectory.TrimEnd('\'))\$($module.name)", [StringComparison]::OrdinalIgnoreCase)) {
                $probeIssues += "$($module.name) was loaded outside the expected system directory."
            }
            if ($seen.ContainsKey($module.name)) {
                $probeIssues += "$($module.name) was reported more than once."
            }
            $seen[$module.name] = $true

            if ($module.name -match '^(ucrtbase\.dll|api-ms-win-crt-[a-z0-9-]+\.dll)$') {
                if ($null -eq (ConvertTo-Vc14Version $module.version -AllowNonVc14)) {
                    $probeIssues += "$($module.name) has no readable file version."
                }
                continue
            }

            $version = ConvertTo-Vc14Version $module.version
            if ($null -eq $version) {
                $probeIssues += "$($module.name) has no readable v14 file version."
            }
            $moduleComparisons += [pscustomobject][ordered]@{
                name = $module.name
                relativeToMinimum = Compare-Vc14Version $version $minimum
            }
        }
        foreach ($name in @('msvcp140.dll', 'vcruntime140.dll', 'ucrtbase.dll')) {
            if (-not $seen.ContainsKey($name)) {
                $probeIssues += "$name was not reported by the probe."
            }
        }
    }

    $status, $nextAction = if ($Registry.status -in @('Missing', 'NotInstalled')) {
        'RegistryMissing', 'Confirm the shared runtime registration for this target before using the consumer.'
    } elseif ($Registry.status -ne 'Installed' -or $null -eq $installed) {
        'RegistryUnavailable', 'Investigate the registry evidence for this target and rerun the check.'
    } elseif ($registryComparison -eq 'Older') {
        'BelowMinimum', 'Review the registered runtime against the consumer minimum.'
    } elseif ($Probe.status -ne 'Passed' -or $probeIssues.Count -gt 0) {
        'ProbeUnverified', 'Review the probe status and loaded paths, then rerun the matching Release probe.'
    } elseif ($moduleComparisons.relativeToMinimum -contains 'Older') {
        'BelowMinimum', 'Review the loaded shared runtime file versions against the consumer minimum.'
    } elseif ($null -eq $minimum) {
        'MetadataUnavailable', 'Supply a verified consumer minimum and its source.'
    } elseif ($Metadata.status -eq 'Fixture') {
        'FixturePass', 'Repeat with a verified consumer minimum before using this result for deployment.'
    } else {
        'Verified', 'Keep the shared runtime for this target.'
    }

    return [pscustomobject][ordered]@{
        target = $Target
        status = $status
        verified = $status -eq 'Verified'
        metadata = $Metadata
        registry = $Registry
        comparison = [pscustomobject][ordered]@{
            registry = $registryComparison
            testedInstaller = Compare-Vc14Version $installer $minimum
            modules = $moduleComparisons
            probeEvidence = if ($probeIssues.Count) { $probeIssues -join ' ' } else { $null }
        }
        probe = $Probe
        nextAction = $nextAction
    }
}

function Get-Vc14ExitCode {
    param([Parameter(Mandatory)][object[]]$Results)

    if ($Results.status -contains 'RegistryMissing' -or $Results.status -contains 'BelowMinimum') { return 1 }
    if ($Results.status -contains 'RegistryUnavailable' -or $Results.status -contains 'ProbeUnverified') { return 2 }
    if ($Results.status -contains 'MetadataUnavailable' -or $Results.status -contains 'FixturePass') { return 3 }
    return 0
}

Export-ModuleMember -Function Get-Vc14TargetResult, Get-Vc14ExitCode
