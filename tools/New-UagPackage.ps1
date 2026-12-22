#Requires -Version 7.3
<#
.SYNOPSIS
    Builds the customer package of UAG-Automated-Deploy.ps1: one folder (and,
    with -Zip, one archive) a customer unzips and runs.
.DESCRIPTION
    The package holds the script, the short README (package/README.md,
    or README.md at the root), the full guide (GETTING-STARTED.md with its
    Word and PDF forms when tools/New-UagReadmeDocs.py built them), the
    LICENSE, the CHANGELOG and the workbook template (xlsx and csv): what a
    run needs, with the full documentation, and nothing else (0.11.22). It
    leaves out everything else of the repository. -IncludeTests adds the
    offline test suite with the fixtures it ships.

    Before staging, unless -SkipChecks: the script parses, every -Help line
    is 78 characters or fewer and the disclaimer prints first, the CHANGELOG
    carries an entry for the script's version, the README names it, LICENSE
    is the MIT License of Dean Flaming and contributors (0.11.10), and no
    staged text file carries a lab host name, a private lab address or a
    private key body. The lab names and addresses are read from an untracked
    file (-LabSweepFile, default tools/lab-sweep.local.txt: one regular
    expression per line, # for a comment), so no tracked file names them;
    without the file the sweep uses its generic pattern (a home folder of a
    named user) and prints one note. The staging folder is <Destination>/<name>-<version>/;
    an existing one is replaced only when it is a package folder of an
    earlier build (PACKAGE.txt present) or empty. PACKAGE.txt lists the
    contents, SHA256SUMS.txt their hashes.
.PARAMETER Destination
    Where the package folder is built. Default: dist/ at the repository root
    (ignored by git).
.PARAMETER Zip
    Also write <Destination>/<name>-<version>.zip.
.PARAMETER IncludeTests
    Add the offline tests, in a folder (and a zip) of its own name,
    <name>-<version>-with-tests: for a check of the package by a developer,
    never the package of a release.
.PARAMETER LabSweepFile
    The untracked file of lab patterns for the privacy sweep. Default:
    tools/lab-sweep.local.txt next to this script (ignored by git).
.PARAMETER SkipChecks
    Stage without the checks (for a quick look at the layout only).
.PARAMETER PassThru
    Return an object with Folder, Zip, Version and Files.
.EXAMPLE
    pwsh -File tools/New-UagPackage.ps1 -Zip
#>
param(
    [string]$Destination = (Join-Path (Split-Path -Parent $PSScriptRoot) 'dist'),
    [switch]$Zip,
    [switch]$IncludeTests,
    [string]$LabSweepFile = (Join-Path $PSScriptRoot 'lab-sweep.local.txt'),
    [switch]$SkipChecks,
    [switch]$PassThru
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $root 'UAG-Automated-Deploy.ps1'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw "script not found: $scriptPath" }
$scriptText = [IO.File]::ReadAllText($scriptPath)
if ($scriptText -notmatch "(?m)^\`$script:Version\s*=\s*'([^']+)'") { throw 'the version line ($script:Version = ...) was not found in the script' }
$version = $Matches[1]
$name = "UAG-Automated-Deploy-$version" + $(if ($IncludeTests) { '-with-tests' } else { '' })
$stage = Join-Path $Destination $name

# ---- The file set: published path -> source path ------------------------------
# A customer file sits under package/, or at the root of a published
# tree (0.11.21: a download of the public repository has the layout of the package), so each is
# taken from package/ when it is there, else from the root.
function Get-PackageSource {
    param([string]$Name)
    $inPackage = Join-Path $root 'package' $Name
    if (Test-Path -LiteralPath $inPackage -PathType Leaf) { return $inPackage }
    return (Join-Path $root $Name)
}
$files = [ordered]@{
    'UAG-Automated-Deploy.ps1' = $scriptPath
    'README.md'                = Get-PackageSource 'README.md'
    'LICENSE'                  = Get-PackageSource 'LICENSE'
    'SECURITY.md'              = Get-PackageSource 'SECURITY.md'
    'CHANGELOG.md'             = Join-Path $root 'CHANGELOG.md'
    'uags-template.xlsx'       = Get-PackageSource 'uags-template.xlsx'
    'uags-template.csv'        = Get-PackageSource 'uags-template.csv'
}
# The full guide: the Markdown source, and its Word and PDF forms (tools/New-UagReadmeDocs.py) when built.
$files['GETTING-STARTED.md'] = Get-PackageSource 'GETTING-STARTED.md'
# The open readings the script and the guide cite by id (0.11.11).
$files['docs/NOT-YET-PROVEN.md'] = Join-Path $root 'docs' 'NOT-YET-PROVEN.md'
foreach ($ext in 'docx', 'pdf') {
    $p = Get-PackageSource "Getting-Started.$ext"
    if (Test-Path -LiteralPath $p -PathType Leaf) { $files["Getting-Started.$ext"] = $p }
}
# The offline tests, only when asked for (0.11.22): a run needs none of them, and a customer reads
# the short folder. They stand in the repository, for a clone.
# The test files and fixture folders which are not part of a package stand in an optional
# local file (tools/package-forbidden.local.txt, one path per line, # for a comment).
$leaveOut = @()
$leaveOutFile = Join-Path $PSScriptRoot 'package-forbidden.local.txt'
if (Test-Path -LiteralPath $leaveOutFile -PathType Leaf) {
    $leaveOut = @(Get-Content -LiteralPath $leaveOutFile -Encoding utf8 | ForEach-Object { $_.Trim().TrimEnd('/') } | Where-Object { $_ -and -not $_.StartsWith('#') })
}
$testsRoot = Join-Path $root 'tests'
foreach ($f in @(if ($IncludeTests) { Get-ChildItem -LiteralPath $testsRoot -Recurse -File | Sort-Object FullName })) {
    $rel = [IO.Path]::GetRelativePath($testsRoot, $f.FullName) -replace '\\', '/'
    if ($f.Name -eq '.DS_Store' -or $f.Name -like '~$*') { continue }
    $skip = $false
    foreach ($p in $leaveOut) { if ("tests/$rel" -eq $p -or "tests/$rel".StartsWith("$p/")) { $skip = $true } }
    if ($skip) { continue }
    $files["tests/$rel"] = $f.FullName
}
foreach ($k in @($files.Keys)) { if (-not (Test-Path -LiteralPath $files[$k] -PathType Leaf)) { throw "package source missing: $($files[$k]) (for $k)" } }

# ---- Checks ----------------------------------------------------------------------
$problems = [System.Collections.Generic.List[string]]::new()
if (-not $SkipChecks) {
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { $problems.Add("the script does not parse: $($errors[0].Message) (line $($errors[0].Extent.StartLineNumber))") }
    $pwshExe = [Environment]::ProcessPath
    if (-not $pwshExe -or (Split-Path -Leaf $pwshExe) -notmatch '^pwsh') { $pwshExe = 'pwsh' }
    $help = @(& $pwshExe -NoLogo -NoProfile -File $scriptPath -Help 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) { $problems.Add("-Help exited with $LASTEXITCODE") }
    $wide = @($help | Where-Object { $_.Length -gt 78 })
    if ($wide.Count -gt 0) { $problems.Add("$($wide.Count) -Help line(s) wider than 78 characters; the first: $($wide[0])") }
    $first = ($help | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ("$first" -notmatch '^\s*UNSUPPORTED') { $problems.Add("the disclaimer is not the first line of -Help (got: $first)") }
    if (-not ($help -join "`n").Contains("UAG-Automated-Deploy.ps1 $version")) { $problems.Add("-Help does not show version $version") }
    $changelog = [IO.File]::ReadAllText($files['CHANGELOG.md'])
    if ($changelog -notmatch "(?m)^## UAG-Automated-Deploy\.ps1 $([regex]::Escape($version)) ") { $problems.Add("CHANGELOG.md has no entry for version $version") }
    $readme = [IO.File]::ReadAllText($files['README.md'])
    if (-not $readme.Contains($version)) { $problems.Add("README.md of the package does not name version $version") }
    # The license (0.11.10): the MIT License in the name of the authors, the
    # same text as the root LICENSE of the repository.
    $license = [IO.File]::ReadAllText($files['LICENSE'])
    if ($license -notmatch '^MIT License\r?\n' -or -not $license.Contains('Copyright (c) 2026 Dean Flaming and contributors')) {
        $problems.Add('the LICENSE of the package is not the MIT License with the copyright line of Dean Flaming and contributors')
    }
    $rootLicense = Join-Path $root 'LICENSE'
    if ($rootLicense -ne $files['LICENSE'] -and (Test-Path -LiteralPath $rootLicense -PathType Leaf) -and [IO.File]::ReadAllText($rootLicense) -cne $license) {
        $problems.Add('package/LICENSE and the root LICENSE differ')
    }
    # Nothing private and no key material in the package. The lab patterns come from the untracked
    # file; the generic pattern (a home folder of a named user, beside the placeholders the guide
    # and the tests use) holds without it.
    $labRx = $null
    if ($LabSweepFile -and (Test-Path -LiteralPath $LabSweepFile -PathType Leaf)) {
        $pats = @(Get-Content -LiteralPath $LabSweepFile -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
        if ($pats.Count -gt 0) { $labRx = '(?i)' + (($pats | ForEach-Object { "(?:$_)" }) -join '|') }
    } else {
        Write-Host "  [note] no lab sweep file ($(Split-Path -Leaf $LabSweepFile)): the privacy sweep uses the generic pattern only" -ForegroundColor Yellow
    }
    $homeRx = '(?:/Users/|/home/|[A-Za-z]:\\Users\\)(?!(?:admin|a|user|runner|example|me)\b)[A-Za-z][A-Za-z0-9._-]*'
    $textExt = @('.ps1', '.psd1', '.psm1', '.md', '.txt', '.csv', '.json', '.ini', '.xml', '.pem', '.pub')
    # The Word and PDF forms are built from GETTING-STARTED.md, so the sweep of the Markdown covers their text.
    foreach ($k in $files.Keys) {
        if ([IO.Path]::GetExtension($k).ToLowerInvariant() -notin $textExt) { continue }
        $t = [IO.File]::ReadAllText($files[$k])
        if ($labRx -and $t -match $labRx) { $problems.Add("lab host name or private address in $k") }
        if ($t -match $homeRx) { $problems.Add("a home folder of a named user in $k ($($Matches[0]))") }
        if ($t -match 'BEGIN (RSA |EC )?PRIVATE KEY-----\s*[A-Za-z0-9+/=\r\n]{200,}') { $problems.Add("private key material in $k") }
    }
    if ($problems.Count -gt 0) {
        foreach ($p in $problems) { Write-Host "  [check] $p" -ForegroundColor Red }
        throw "$($problems.Count) check(s) failed; nothing was built."
    }
}

# ---- Stage ----------------------------------------------------------------------
if (Test-Path -LiteralPath $stage) {
    $marker = Join-Path $stage 'PACKAGE.txt'
    $any = Get-ChildItem -LiteralPath $stage -Force | Select-Object -First 1
    if ((Test-Path -LiteralPath $marker -PathType Leaf) -or $null -eq $any) { Remove-Item -LiteralPath $stage -Recurse -Force }
    else { throw "refusing to replace $stage`: it is not a package folder of an earlier build (no PACKAGE.txt) and not empty" }
}
$null = New-Item -ItemType Directory -Path $stage -Force
foreach ($k in $files.Keys) {
    $target = Join-Path $stage ($k -replace '/', [IO.Path]::DirectorySeparatorChar)
    $dir = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    Copy-Item -LiteralPath $files[$k] -Destination $target -Force
}
$commit = 'unknown'
try { $c = (& git -C $root rev-parse --short HEAD 2>$null); if ($LASTEXITCODE -eq 0 -and $c) { $commit = "$c".Trim() } } catch { $commit = 'unknown' }
$listing = foreach ($k in $files.Keys) { '{0,10}  {1}' -f (Get-Item -LiteralPath $files[$k]).Length, $k }
$packageTxt = @(
    "UAG-Automated-Deploy $version",
    "Built $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')) UTC from commit $commit",
    'Unsupported community tool under the MIT License; see LICENSE and README.md.',
    '',
    'Contents (bytes, path):'
) + @($listing) + @('', 'Verify with SHA256SUMS.txt (GETTING-STARTED.md, section 3.4).')
[IO.File]::WriteAllText((Join-Path $stage 'PACKAGE.txt'), (($packageTxt -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
$sums = foreach ($k in (@($files.Keys) + 'PACKAGE.txt' | Sort-Object)) { '{0}  {1}' -f (Get-FileHash -LiteralPath (Join-Path $stage ($k -replace '/', [IO.Path]::DirectorySeparatorChar)) -Algorithm SHA256).Hash.ToLowerInvariant(), $k }
[IO.File]::WriteAllText((Join-Path $stage 'SHA256SUMS.txt'), (($sums -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

$zipPath = ''
if ($Zip) {
    $zipPath = Join-Path $Destination "$name.zip"
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    Compress-Archive -LiteralPath $stage -DestinationPath $zipPath -CompressionLevel Optimal
    # The archive's own checksum next to it (0.10.1, SECURITY.md): the line a recipient compares with
    # Get-FileHash -Algorithm SHA256, sent to the recipient through a second channel.
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$zipPath.sha256", "$zipHash  $name.zip`n", [Text.UTF8Encoding]::new($false))
}
Write-Host "  Package: $stage ($($files.Count) file(s), version $version)"
if ($zipPath) { Write-Host "  Archive: $zipPath"; Write-Host "  SHA-256: $zipHash ($name.zip.sha256)" }
if ($PassThru) { [pscustomobject]@{ Folder = $stage; Zip = $zipPath; Version = $version; Files = $files.Count } }
