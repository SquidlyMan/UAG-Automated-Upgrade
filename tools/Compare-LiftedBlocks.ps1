#Requires -Version 7.3
<#
.SYNOPSIS
    Reports drift between the lifted blocks of UAG-Automated-Deploy.ps1 and
    their reference copies: Get-UAGServerCertificate.ps1 (the Certificate
    Manager) and Repair-UagIdpMetadata.ps1 (the IdP metadata repair tool),
    the two companion tools the lifted region is copied from.
.DESCRIPTION
    Every lifted function in the suite is preceded by a line of the form
      # Source: Get-UAGServerCertificate.ps1 v1.09, lines a-b
    or, for a function whose request path was rewritten onto the guard,
      # Source: Get-UAGServerCertificate.ps1 v1.09, lines a-b, adapted: <why>
    The file named is looked for by its file name in the folder of
    -Reference, then in Reference/ and in companions/ at the repository
    root, so each block is compared against the
    reference file its own Source line names, and the Source lines need no
    folder. A verbatim block must be byte-identical to the reference function
    of the same name; an adapted block must keep the reference's parameter
    names; both must cite the reference function's actual line extent and the
    version the reference file itself declares ($script:ScriptVersion or
    $script:Version). Exit code 0 when nothing drifted, 1 otherwise.
    -PassThru returns the rows (Name, Line, Mode, Source, Version, Cited,
    Actual, Result).
#>
param(
    [string]$Suite = (Join-Path (Split-Path -Parent $PSScriptRoot) 'UAG-Automated-Deploy.ps1'),
    [string]$Reference = '',
    [switch]$PassThru,
    [switch]$Quiet
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# The folders a reference file is looked for in, by its file name: the folder of -Reference when
# given, then Reference/ and companions/ at the repository root.
$repoRoot = Split-Path -Parent $PSScriptRoot
$script:ReferenceDirs = [System.Collections.Generic.List[string]]::new()
if ($Reference) { $script:ReferenceDirs.Add((Split-Path -Parent $Reference)) }
foreach ($d in 'Reference', 'companions') { $script:ReferenceDirs.Add((Join-Path $repoRoot $d)) }

function Get-FunctionMap {
    param([string]$Path)
    $t = $null; $e = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$t, [ref]$e)
    if ($e.Count -gt 0) { throw "$Path does not parse: $($e[0].Message)" }
    $map = @{}
    foreach ($f in $ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
        if (-not $map.ContainsKey($f.Name)) { $map[$f.Name] = $f }
    }
    return $map
}
function Get-ParameterNames {
    param($Function)
    $pb = $Function.Body.ParamBlock
    if ($null -eq $pb) { return @() }
    return @($pb.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
}
function Get-ReferenceInfo {
    # One reference file, read once: its path, whether it is there, the
    # version it declares and its functions by name.
    param([string]$FileName)
    if ($script:References.ContainsKey($FileName)) { return $script:References[$FileName] }
    $path = ''
    if ($Reference -and $FileName -ieq (Split-Path -Leaf $Reference)) { $path = $Reference }
    else {
        foreach ($d in $script:ReferenceDirs) {
            $c = Join-Path $d $FileName
            if (Test-Path -LiteralPath $c -PathType Leaf) { $path = $c; break }
        }
        if (-not $path) { $path = Join-Path $script:ReferenceDirs[0] $FileName }
    }
    $info = [pscustomobject]@{ FileName = $FileName; Path = $path; Found = (Test-Path -LiteralPath $path -PathType Leaf); Version = ''; Functions = @{} }
    if ($info.Found) {
        $m = [regex]::Match([IO.File]::ReadAllText($path), "(?m)^\`$script:(?:Script)?Version\s*=\s*'([^']+)'")
        if ($m.Success) { $info.Version = $m.Groups[1].Value }
        $info.Functions = Get-FunctionMap -Path $path
    }
    $script:References[$FileName] = $info
    return $info
}

$script:References = @{}
$suiteFns = Get-FunctionMap -Path $Suite
$ordered  = @($suiteFns.Values | Sort-Object { $_.Extent.StartLineNumber })
$lines    = [IO.File]::ReadAllLines($Suite)
$rows     = [System.Collections.Generic.List[object]]::new()
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -notmatch '^# Source: (?<file>[\w.\-]+\.ps1) v(?<v>[\d.]+), lines (?<a>\d+)-(?<b>\d+)(?<adapted>, adapted\b.*)?$') { continue }
    $cite = $Matches
    $file = [string]$cite['file']; $cited = "$($cite['a'])-$($cite['b'])"
    $mode = if ($cite['adapted']) { 'adapted' } else { 'verbatim' }
    $row = { param([string]$Name, [int]$Line, [string]$Actual, [string]$Result) [pscustomobject]@{ Name = $Name; Line = $Line; Mode = $mode; Source = $file; Version = [string]$cite['v']; Cited = $cited; Actual = $Actual; Result = $Result } }
    $fn = $ordered | Where-Object { $_.Extent.StartLineNumber -gt ($i + 1) } | Select-Object -First 1
    if ($null -eq $fn) { $rows.Add((& $row '?' ($i + 1) '' 'NO FUNCTION after the Source line')); continue }
    $info = Get-ReferenceInfo -FileName $file
    if (-not $info.Found) { $rows.Add((& $row $fn.Name $fn.Extent.StartLineNumber '' "MISSING reference file $file (looked for in Reference/ and companions/)")); continue }
    $ref = $info.Functions[$fn.Name]
    if ($null -eq $ref) { $rows.Add((& $row $fn.Name $fn.Extent.StartLineNumber '' 'MISSING in the reference')); continue }
    $actual = "$($ref.Extent.StartLineNumber)-$($ref.Extent.EndLineNumber)"
    $result = 'same'
    if ($actual -ne $cited) { $result = "STALE citation (reference is $actual)" }
    if ($info.Version -ne [string]$cite['v']) { $result = "STALE version (reference is $(if ($info.Version) { "v$($info.Version)" } else { 'of an unreadable version' }))" }
    if ($mode -eq 'verbatim') {
        $a = $fn.Extent.Text -replace "`r`n", "`n"
        $b = $ref.Extent.Text -replace "`r`n", "`n"
        if ($a -ne $b) {
            $al = $a -split "`n"; $bl = $b -split "`n"; $first = 0
            while ($first -lt $al.Count -and $first -lt $bl.Count -and $al[$first] -eq $bl[$first]) { $first++ }
            $result = "DRIFT at function line $($first + 1)"
        }
    } else {
        $pa = @(Get-ParameterNames $fn); $pb = @(Get-ParameterNames $ref)
        if (($pa -join ',') -ne ($pb -join ',')) { $result = "DRIFT: parameters [$($pa -join ',')] vs reference [$($pb -join ',')]" }
        elseif ($result -eq 'same') { $result = 'adapted, parameters equal' }
    }
    $rows.Add((& $row $fn.Name $fn.Extent.StartLineNumber $actual $result))
}
$good = @('same', 'adapted, parameters equal')
$bad = @($rows | Where-Object { $_.Result -notin $good })
if (-not $Quiet) {
    $rows | Format-Table Name, Line, Mode, Source, Cited, Actual, Result -AutoSize | Out-String -Width 200 | Write-Host
    # One line per reference file, then the total.
    foreach ($g in @($rows | Group-Object Source | Sort-Object Name)) {
        $info = Get-ReferenceInfo -FileName ([string]$g.Name)
        Write-Host ("{0} v{1}: {2} lifted block(s): {3} verbatim, {4} adapted, {5} with drift or a stale citation." -f $g.Name, $info.Version, $g.Count,
            @($g.Group | Where-Object Mode -eq 'verbatim').Count, @($g.Group | Where-Object Mode -eq 'adapted').Count, @($g.Group | Where-Object { $_.Result -notin $good }).Count)
    }
    Write-Host ("{0} lifted block(s) in all: {1} verbatim, {2} adapted, {3} with drift or a stale citation." -f $rows.Count,
        @($rows | Where-Object Mode -eq 'verbatim').Count, @($rows | Where-Object Mode -eq 'adapted').Count, $bad.Count)
}
if ($PassThru) { return $rows }
exit $(if ($bad.Count -gt 0) { 1 } else { 0 })
