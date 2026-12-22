#Requires -Version 7.3
<#
.SYNOPSIS
    Assembles UAG-Automated-Deploy.ps1 from its part files under src/parts.
.DESCRIPTION
    The one script is edited as part files (src/parts/uad-*.ps1) and joined in
    a fixed order into UAG-Automated-Deploy.ps1, written as UTF-8 with a byte
    order mark. The part files are the source of record; the assembled script
    is what the package ships and what the tests load. uad-e1-lifted.ps1 is the
    lifted region (the Certificate Manager blocks and, in its last
    sub-section, the IdP metadata repair blocks) and is never edited by hand:
    a block is lifted by script from its reference file
    (tools/Compare-LiftedBlocks.ps1 proves it).

    -Check assembles in memory and compares with the script on disk: exit code
    0 when they are equal, 1 when they differ. Nothing is written.
.EXAMPLE
    pwsh -NoProfile -File tools/Join-UagParts.ps1
.EXAMPLE
    pwsh -NoProfile -File tools/Join-UagParts.ps1 -Check
#>
[CmdletBinding()]
param(
    [string]$PartsDir = (Join-Path $PSScriptRoot '..' 'src' 'parts'),
    [string]$OutFile = (Join-Path $PSScriptRoot '..' 'UAG-Automated-Deploy.ps1'),
    [switch]$Check
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# The order of the parts. Every function and every top-level $script: table
# sits before uad-main, whose first statement is the main entry point.
$order = @('uad-head', 'uad-a', 'uad-w', 'uad-b', 'uad-c', 'uad-d', 'uad-e0-adapters', 'uad-e1-lifted',
           'uad-k', 'uad-l', 'uad-export', 'uad-g0', 'uad-p', 'uad-g1', 'uad-h', 'uad-f', 'uad-i', 'uad-main')

$sb = [System.Text.StringBuilder]::new()
foreach ($name in $order) {
    $path = Join-Path $PartsDir "$name.ps1"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "part file not found: $path" }
    [void]$sb.Append([IO.File]::ReadAllText($path).TrimStart([char]0xFEFF))
}
$text = $sb.ToString()
$known = @(Get-ChildItem -LiteralPath $PartsDir -Filter 'uad-*.ps1' -File | ForEach-Object { $_.BaseName })
$stray = @($known | Where-Object { $_ -notin $order })
if ($stray.Count -gt 0) { throw "part file(s) not in the order list of tools/Join-UagParts.ps1: $($stray -join ', ')" }

if ($Check) {
    $onDisk = if (Test-Path -LiteralPath $OutFile -PathType Leaf) { [IO.File]::ReadAllText($OutFile).TrimStart([char]0xFEFF) } else { '' }
    if ($onDisk -ceq $text) { Write-Host "parts and $(Split-Path -Leaf $OutFile) are equal ($($order.Count) parts)"; exit 0 }
    Write-Host "parts and $(Split-Path -Leaf $OutFile) DIFFER: run tools/Join-UagParts.ps1" -ForegroundColor Red
    exit 1
}
[IO.File]::WriteAllText($OutFile, $text, [System.Text.UTF8Encoding]::new($true))
Write-Host "assembled $(Split-Path -Leaf $OutFile) from $($order.Count) parts ($($text.Length) characters)"
