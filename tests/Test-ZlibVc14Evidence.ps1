#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $ZlibRoot,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $Distribution,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $ZlibProbePath,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $RuntimeProbeRoot,
    [version] $ReferenceVersion = '14.44.35211.0',
    [Parameter(Mandatory)] [ValidateSet('Exact', 'Newer')] [string] $RuntimeRelation
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Read-JsonObject {
    param([string] $Json, [string] $Source)

    if (-not $Json.TrimStart().StartsWith('{')) {
        throw "$Source did not provide a JSON object."
    }

    $object = ConvertFrom-Json -InputObject $Json
    if ($object -isnot [pscustomobject]) {
        throw "$Source did not provide a JSON object."
    }
    return $object
}

$Target = $Target.ToLowerInvariant()
$RuntimeRelation = if ($RuntimeRelation -eq 'Exact') { 'Exact' } else { 'Newer' }
if ($null -eq $ReferenceVersion -or $ReferenceVersion.Major -ne 14 -or $ReferenceVersion.Build -lt 0) {
    throw 'The VC14 reference must have at least three numeric components and a major version of 14.'
}
if ($ReferenceVersion.Revision -lt 0) {
    $ReferenceVersion = [version]::new($ReferenceVersion.Major, $ReferenceVersion.Minor, $ReferenceVersion.Build, 0)
}

$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'scripts/Vc14Version.psm1')

$dll = Join-Path $Distribution 'bin/libz.dll'
$buildReport = Read-JsonObject -Json (Get-Content -LiteralPath (Join-Path $Distribution 'build-report.json') -Raw -Encoding UTF8) -Source 'The zlib build report'
$sourceLock = Read-JsonObject -Json (Get-Content -LiteralPath (Join-Path $ZlibRoot 'zlib-source.json') -Raw -Encoding UTF8) -Source 'The zlib source lock'
$expectedMachine = if ($Target -eq 'win-x86') { 'I386' } else { 'AMD64' }
if ($buildReport.schemaVersion -ne 1 -or $buildReport.target -cne $Target -or
    $buildReport.configuration -cne 'Release' -or $buildReport.linkage -cne 'shared' -or
    $buildReport.crtLinkage -cne '/MD' -or $buildReport.dll.peMachine -cne $expectedMachine -or
    $buildReport.dll.path -cne 'bin/libz.dll' -or $buildReport.runtime.vc14Imports -cnotcontains 'vcruntime140.dll') {
    throw "Expected a staged $Target Release /MD libz.dll with a direct vcruntime140.dll import."
}
foreach ($key in @('version', 'tag', 'repository', 'commit')) {
    if ($sourceLock.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($sourceLock.$key) -or
        $buildReport.source.$key -cne $sourceLock.$key) {
        throw "The zlib build report and source lock disagree on '$key'."
    }
}

$toolchain = $buildReport.toolchain
if ($toolchain.platformToolset -cne 'v143' -or -not $toolchain.vcToolsVersion -or
    -not $toolchain.compiler.version -or -not $toolchain.linker.version -or -not $toolchain.windowsSdk) {
    throw 'The zlib build report lacks the expected v143 toolchain evidence.'
}
$dllEntries = @($buildReport.files | Where-Object { $_.path -ceq 'bin/libz.dll' })
$dllHash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant()
if ($dllEntries.Count -ne 1 -or $dllEntries[0].sha256 -ne $dllHash) {
    throw 'The staged libz.dll SHA-256 does not match the zlib build report.'
}

# Keep the production manifests pending while collecting observations.
$inventoryOutput = & (Join-Path $repo 'scripts/Test-Vc14Runtime.ps1') -Target $Target -ProbeRoot $RuntimeProbeRoot
$inventoryExitCode = $LASTEXITCODE
$inventory = Read-JsonObject -Json ($inventoryOutput -join "`n") -Source 'The runtime inventory'
if ($inventory.schemaVersion -ne 1 -or $inventory.targets -isnot [array] -or
    $inventory.targets.Count -ne 1 -or $inventory.targets[0].target -cne $Target) {
    throw "The runtime inventory did not report exactly one $Target target."
}
$runtime = $inventory.targets[0]
if ($inventoryExitCode -ne 3 -or $inventory.exitCode -ne 3 -or
    $runtime.status -cne 'MetadataUnavailable' -or $runtime.verified -ne $false -or
    $runtime.metadata.status -cne 'Unavailable' -or $runtime.metadata.testFixture -ne $false -or
    $null -ne $runtime.metadata.requiredMinimum -or $null -ne $runtime.metadata.testedInstaller -or
    $runtime.registry.status -cne 'Installed' -or $runtime.probe.status -cne 'Passed') {
    throw "Expected an installed $Target runtime and a passing native probe with pending metadata. Inventory exit code $inventoryExitCode, target status $($runtime.status)."
}

$vcruntime = @($runtime.probe.modules | Where-Object { $_.name -ceq 'vcruntime140.dll' })
if ($vcruntime.Count -ne 1 -or
    -not [string]::Equals($vcruntime[0].path, "$($runtime.probe.sharedDirectory.TrimEnd('\'))\vcruntime140.dll", [StringComparison]::OrdinalIgnoreCase)) {
    throw "The native $Target runtime probe did not report exactly one vcruntime140.dll from its shared system directory."
}
$registryVersion = ConvertTo-Vc14Version $runtime.registry.version
$loadedVersion = ConvertTo-Vc14Version $vcruntime[0].version
if ($null -eq $registryVersion -or $null -eq $loadedVersion) {
    throw "The native $Target runtime report did not supply readable v14 registry and loaded DLL versions."
}
if ($RuntimeRelation -eq 'Exact') {
    $matchesReference = $registryVersion -eq $ReferenceVersion -and $loadedVersion -eq $ReferenceVersion
} else {
    $matchesReference = $registryVersion -gt $ReferenceVersion -and $loadedVersion -gt $ReferenceVersion
}
if (-not $matchesReference) {
    throw "Expected $RuntimeRelation $ReferenceVersion for $Target. The registry reports $registryVersion and the native probe loaded vcruntime140.dll $loadedVersion."
}

$zlibOutput = & (Join-Path $ZlibRoot 'scripts/Test-ZlibDllProbe.ps1') -Target $Target -Distribution $Distribution `
    -ProbePath $ZlibProbePath -ExpectedRuntime Present
$zlibExitCode = $LASTEXITCODE
$zlib = Read-JsonObject -Json ($zlibOutput -join "`n") -Source 'The zlib DLL probe'
if ($zlibExitCode -ne 0 -or $zlib.schemaVersion -ne 1 -or $zlib.target -cne $Target -or
    $zlib.status -cne 'Passed' -or $zlib.version -cne $sourceLock.version -or
    $zlib.roundTrip -ne $true -or $null -ne $zlib.win32Error) {
    throw "The $Target zlib DLL probe did not report a successful round trip. Probe exit code $zlibExitCode."
}
if ((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ne $dllHash) {
    throw 'The staged libz.dll changed while collecting evidence.'
}

$evidence = [ordered]@{
    schemaVersion = 1
    target = $Target
    observedAtUtc = $inventory.observedAtUtc
    referenceVersion = $ReferenceVersion.ToString()
    runtimeRelation = $RuntimeRelation
    runtimeInventory = [ordered]@{
        exitCode = $inventoryExitCode
        status = $runtime.status
        verified = $runtime.verified
        registry = $runtime.registry
        genericProbe = [ordered]@{
            status = $runtime.probe.status
            sharedDirectory = $runtime.probe.sharedDirectory
            modules = $runtime.probe.modules
        }
    }
    zlibDistribution = [ordered]@{
        source = [ordered]@{
            repository = $sourceLock.repository
            tag = $sourceLock.tag
            commit = $sourceLock.commit
            version = $sourceLock.version
        }
        sha256 = $dllHash
        peMachine = $expectedMachine
        toolchain = [ordered]@{
            platformToolset = $toolchain.platformToolset
            vcToolsVersion = $toolchain.vcToolsVersion
            compilerVersion = $toolchain.compiler.version
            linkerVersion = $toolchain.linker.version
            windowsSdk = $toolchain.windowsSdk
        }
    }
    zlibProbe = [ordered]@{
        exitCode = $zlibExitCode
        report = $zlib
    }
}
$evidence | ConvertTo-Json -Depth 15
exit 0
