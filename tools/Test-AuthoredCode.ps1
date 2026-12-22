#Requires -Version 7.3
<#
.SYNOPSIS
    Runs the authored-code checks (the analyzer and the voice) on the AUTHORED part of
    UAG-Automated-Deploy.ps1: the file with its lifted Certificate Manager
    region removed.
.DESCRIPTION
    The lifted blocks (between "# region Lifted" and "# endregion Lifted")
    are byte-for-byte copies of Get-UAGServerCertificate.ps1 and, in the
    last sub-section, of Repair-UagIdpMetadata.ps1 (the two companion tools,
    under Reference/ or companions/); they
    carry their author's voice and their analyzer warnings, and are proven by
    tools/Compare-LiftedBlocks.ps1 instead. This script strips the region,
    then runs PSScriptAnalyzer with the project settings and the
    documentation-voice check (the relative pronoun matched by t[h]at) on
    what remains. Exit code 0 when both are clean, 1 otherwise. -PassThru
    returns the findings.
#>
param(
    [string]$Path = (Join-Path (Split-Path -Parent $PSScriptRoot) 'UAG-Automated-Deploy.ps1'),
    [string]$Settings = (Join-Path (Split-Path -Parent $PSScriptRoot) 'PSScriptAnalyzerSettings.psd1'),
    [switch]$PassThru,
    [switch]$Quiet
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$lines = [IO.File]::ReadAllLines($Path)
$kept = [System.Collections.Generic.List[string]]::new()
$skip = $false; $removed = 0
foreach ($l in $lines) {
    if ($l -match '^# region Lifted') { $skip = $true; $kept.Add('# (lifted region removed by Test-AuthoredCode.ps1)'); continue }
    if ($l -match '^# endregion Lifted') { $skip = $false; continue }
    if ($skip) { $removed++; continue }
    $kept.Add($l)
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("uad-authored-" + [guid]::NewGuid().ToString('n') + '.ps1')
[IO.File]::WriteAllText($tmp, ($kept -join "`n") + "`n", [Text.UTF8Encoding]::new($true))
$findings = [System.Collections.Generic.List[object]]::new()
try {
    Import-Module PSScriptAnalyzer -ErrorAction Stop
    foreach ($r in @(Invoke-ScriptAnalyzer -Path $tmp -Settings $Settings)) {
        $findings.Add([pscustomobject]@{ Check = 'analyzer'; Rule = $r.RuleName; Line = $r.Line; Text = $r.Message })
    }
    $n = 0
    foreach ($l in $kept) {
        $n++
        if ($l -match '(?i)\bt[h]at\b') { $findings.Add([pscustomobject]@{ Check = 'voice'; Rule = 'relative pronoun'; Line = $n; Text = $l.Trim() }) }
    }
} finally {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}
if (-not $Quiet) {
    Write-Host ("Authored part of {0}: {1} line(s) checked, {2} lifted line(s) excluded." -f (Split-Path -Leaf $Path), $kept.Count, $removed)
    if ($findings.Count -eq 0) { Write-Host 'Analyzer clean; documentation voice clean.' }
    else { $findings | Format-Table Check, Rule, Line, Text -AutoSize -Wrap | Out-String -Width 160 | Write-Host }
}
if ($PassThru) { return @($findings) }
exit $(if ($findings.Count -gt 0) { 1 } else { 0 })
