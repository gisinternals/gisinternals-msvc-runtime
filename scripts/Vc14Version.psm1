Set-StrictMode -Version Latest

function ConvertTo-Vc14Version {
    param(
        $Value,
        [switch]$Registry,
        [switch]$AllowNonVc14
    )

    if ($Value -isnot [string]) { return }
    if ($Registry) { $Value = $Value -replace '^v', '' }
    if ($Value -cnotmatch '\A[0-9]+(?:\.[0-9]+){1,3}\z') { return }

    $parsed = $null
    if (-not [version]::TryParse($Value, [ref]$parsed)) { return }
    if (-not $AllowNonVc14 -and $parsed.Major -ne 14) { return }

    return [version]::new($parsed.Major, $parsed.Minor,
        [Math]::Max(0, $parsed.Build), [Math]::Max(0, $parsed.Revision))
}

Export-ModuleMember -Function ConvertTo-Vc14Version
