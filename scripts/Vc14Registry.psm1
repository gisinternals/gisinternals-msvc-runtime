Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'Vc14Version.psm1') -ErrorAction Stop

$versionFields = @('Major', 'Minor', 'Bld', 'Rbld')
$valueNames = @('Installed', 'Version') + $versionFields

function New-Vc14RegistryEvidence {
    param($View, $Key, $Values)

    [pscustomobject][ordered]@{
        status = 'Unreadable'
        view = $View
        key = $Key
        values = $Values
        version = $null
        detail = $null
    }
}

function Get-RegistryDword {
    param($Entry)

    if ($Entry -is [Collections.IDictionary] -and $Entry['kind'] -eq 'DWord') {
        $number = $Entry['value']
        if (($number -is [int] -or $number -is [long]) -and $number -ge 0 -and $number -le [int]::MaxValue) {
            return [int]$number
        }
    }
}

function Resolve-Vc14RegistryEvidence {
    param(
        [Parameter(Mandatory)][string]$View,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][AllowNull()][Collections.IDictionary]$Values
    )

    $result = New-Vc14RegistryEvidence -View $View -Key $Key -Values $Values
    if ($null -eq $Values) {
        $result.status = 'Missing'
        $result.detail = 'The runtime registry key is absent.'
        return $result
    }

    $result.status = 'Malformed'
    $installed = Get-RegistryDword $Values['Installed']
    if ($installed -notin @(0, 1)) {
        $result.detail = 'Installed must be a REG_DWORD with value 0 or 1.'
        return $result
    }

    $stringVersion = $null
    if ($Values.Contains('Version')) {
        $entry = $Values['Version']
        if ($entry -is [Collections.IDictionary] -and $entry['kind'] -eq 'String') {
            $stringVersion = ConvertTo-Vc14Version -Value $entry['value'] -Registry
        }
        if ($null -eq $stringVersion) {
            $result.detail = 'Version must be a REG_SZ containing a valid v14 version.'
            return $result
        }
    }

    $tupleVersion = $null
    $presentFields = @($versionFields | Where-Object { $Values.Contains($_) })
    if ($presentFields.Count -gt 0) {
        $components = @(foreach ($name in $versionFields) {
            Get-RegistryDword $Values[$name]
        })
        if ($components.Count -eq $versionFields.Count) {
            $tupleVersion = ConvertTo-Vc14Version -Value ($components -join '.')
        }
        if ($null -eq $tupleVersion) {
            $result.detail = 'Major, Minor, Bld and Rbld must form a complete v14 version using REG_DWORD values.'
            return $result
        }
    }

    if ($null -ne $stringVersion -and $null -ne $tupleVersion -and $stringVersion -ne $tupleVersion) {
        $result.status = 'Inconsistent'
        $result.detail = 'The Version string disagrees with Major, Minor, Bld and Rbld.'
        return $result
    }

    if ($installed -eq 0) {
        $result.status = 'NotInstalled'
        $result.detail = 'Installed is 0.'
        return $result
    }

    $version = if ($null -ne $stringVersion) { $stringVersion } else { $tupleVersion }
    if ($null -eq $version) {
        $result.detail = 'Installed is 1 and no version is recorded.'
        return $result
    }

    $result.status = 'Installed'
    $result.version = $version.ToString()
    return $result
}

function Get-Vc14RegistryEvidence {
    param(
        [Parameter(Mandatory)][ValidateSet('win-x86', 'win-x64')][string]$Target
    )

    $architecture = $Target.Substring(4).ToLowerInvariant()
    $view = if ($architecture -eq 'x86') { 'Registry32' } else { 'Registry64' }
    $subKey = "SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$architecture"
    $result = New-Vc14RegistryEvidence -View $view -Key "HKLM\$subKey" -Values $null

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        $result.status = 'Unsupported'
        $result.detail = 'The Windows registry is unavailable on this operating system.'
        return $result
    }
    if ($architecture -eq 'x64' -and -not [Environment]::Is64BitOperatingSystem) {
        $result.status = 'Unsupported'
        $result.detail = 'The x64 registry view is unavailable on 32-bit Windows.'
        return $result
    }

    $handle = $null
    $registryKey = $null
    $readingRegistry = $false
    try {
        # RegistryKey.OpenSubKey can return null for several Win32 errors. Keep the
        # native status so only a missing key is reported as absent.
        if (-not ('GISInternals.Vc14.RegistryNative' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace GISInternals.Vc14
{
    public static class RegistryNative
    {
        private const int KeyQueryValue = 0x0001;
        private static readonly IntPtr LocalMachine = new IntPtr(unchecked((int)0x80000002));

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int RegOpenKeyExW(IntPtr key, string subKey,
            int options, int access, out SafeRegistryHandle result);

        public static int OpenRuntimeKey(string subKey, int view, out SafeRegistryHandle result)
        {
            return RegOpenKeyExW(LocalMachine, subKey, 0, KeyQueryValue | view, out result);
        }
    }
}
'@
        }

        $registryView = [Microsoft.Win32.RegistryView]$view
        $readingRegistry = $true
        $errorCode = [GISInternals.Vc14.RegistryNative]::OpenRuntimeKey($subKey, [int]$registryView, [ref]$handle)
        if ($errorCode -in @(2, 3)) {
            return Resolve-Vc14RegistryEvidence -View $view -Key $result.key -Values $null
        }
        if ($errorCode -ne 0) {
            if ($errorCode -eq 5) { $result.status = 'AccessDenied' }
            $description = [ComponentModel.Win32Exception]::new($errorCode).Message
            $result.detail = "Registry open failed (Win32 $errorCode). $description"
            return $result
        }

        $registryKey = [Microsoft.Win32.RegistryKey]::FromHandle($handle, $registryView)
        $result.values = [ordered]@{}
        $names = $registryKey.GetValueNames()
        $missingData = [object]::new()
        foreach ($name in $valueNames) {
            if ($names -notcontains $name) { continue }
            $kind = $registryKey.GetValueKind($name)
            $result.values[$name] = [ordered]@{ kind = $kind.ToString(); value = $null }
            $value = $registryKey.GetValue($name, $missingData, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ([object]::ReferenceEquals($value, $missingData)) {
                if ($kind -ne [Microsoft.Win32.RegistryValueKind]::Unknown) {
                    throw [IO.IOException]::new("Could not read the $name registry value.")
                }
                $value = $null
            }
            $result.values[$name]['value'] = $value
        }
        return Resolve-Vc14RegistryEvidence -View $view -Key $result.key -Values $result.values
    }
    catch {
        $exception = $_.Exception.GetBaseException()
        if ($readingRegistry -and ($exception -is [UnauthorizedAccessException] -or $exception -is [Security.SecurityException])) {
            $result.status = 'AccessDenied'
        }
        $result.detail = $exception.Message
        return $result
    }
    finally {
        if ($null -ne $registryKey) {
            $registryKey.Dispose()
        } elseif ($null -ne $handle) {
            $handle.Dispose()
        }
    }
}

Export-ModuleMember -Function Get-Vc14RegistryEvidence, Resolve-Vc14RegistryEvidence
