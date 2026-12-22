# UAG-Automated-Deploy.ps1: the package (tools/New-UagPackage.ps1)
# and the workbook template. The package is built into a temporary folder,
# its contents, hashes and privacy are checked, and nine of its own test files
# run from the package root to prove the suite works where a customer unzips
# it. Every test file the package ships is read once more through its syntax
# tree: a path it builds into the repository is in the package, or stands
# behind a skip for what is missing (0.11.6: three tests read part files, and
# the self-check of a customer no longer ended with Failed: 0). The build tool
# is not part of the package, so this file skips there. Nothing reaches a
# network.
BeforeDiscovery {
    $script:HasTool = Test-Path (Join-Path $PSScriptRoot '..' 'tools' 'New-UagPackage.ps1')
}
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-pkg-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:TemplateCsv = if (Test-Path (Join-Path $script:RepoRoot 'package' 'uags-template.csv')) { Join-Path $script:RepoRoot 'package' 'uags-template.csv' } else { Join-Path $script:RepoRoot 'uags-template.csv' }
    # The lab patterns of the privacy checks come from the untracked file the package tool reads
    # (tools/lab-sweep.local.txt, 0.11.11), so no tracked file names them; without it the checks
    # match nothing here and the package tool runs its generic pattern.
    $script:LabRx = '(?!)'
    $sweep = Join-Path $script:RepoRoot 'tools' 'lab-sweep.local.txt'
    if (Test-Path -LiteralPath $sweep -PathType Leaf) {
        $pats = @(Get-Content -LiteralPath $sweep -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
        if ($pats.Count -gt 0) { $script:LabRx = '(?i)' + (($pats | ForEach-Object { "(?:$_)" }) -join '|') }
    }
    # Further paths a package must never carry may stand in a local file of the development tree
    # (tools/package-forbidden.local.txt, one path per line, # for a comment); without it the
    # generic list below stands, and the root check of the test admits only the files the package
    # is made of.
    $script:Forbidden = @('Reference', 'tools', 'package', 'src', 'README-template.docx')
    $forbidFile = Join-Path $script:RepoRoot 'tools' 'package-forbidden.local.txt'
    if (Test-Path -LiteralPath $forbidFile -PathType Leaf) {
        $script:Forbidden += @(Get-Content -LiteralPath $forbidFile -Encoding utf8 | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
    }
    $script:TemplateXlsx = if (Test-Path (Join-Path $script:RepoRoot 'package' 'uags-template.xlsx')) { Join-Path $script:RepoRoot 'package' 'uags-template.xlsx' } else { Join-Path $script:RepoRoot 'uags-template.xlsx' }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The workbook template' {
    It 'reads through Import-UagWorkbook with the thirteen columns, every row valid and no unknown column' {
        $rows = @(Import-UagWorkbook -Path $script:TemplateCsv)
        $rows.Count | Should -Be 4
        @(Test-UagWorkbookColumns -Path $script:TemplateCsv) | Should -BeNullOrEmpty
        foreach ($r in $rows) {
            $r.Port = Resolve-UagPort -Text $r.Port
            @(Test-UagRowContract -Row $r) | Should -BeNullOrEmpty -Because "row $($r.Line)"
            $r.Fqdn | Should -Match '\.example\.com$'
        }
        @($rows | ForEach-Object AuthMode) | Should -Be @('JWT', 'JWT', 'SAML', 'SAML')
        # 0.9.0: the Pair column is a block; the example splits each load-balanced pair over two blocks (UAG1 and UAG3 in A, UAG2 and UAG4 in B).
        @($rows | ForEach-Object Pair) | Should -Be @('A', 'B', 'A', 'B')
        @($rows | ForEach-Object Order) | Should -Be @('1', '3', '2', '4')
        @((Select-UagRows -Rows $rows -Quiet).Selected | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3')
        @(Get-UagOrderedRows -Rows $rows | ForEach-Object Name) | Should -Be @('UAG1', 'UAG3', 'UAG2', 'UAG4') -Because 'block A (Orders 1 and 2) before block B (3 and 4)'
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace).Errors) | Should -BeNullOrEmpty
    }
    It 'is an xlsx with the UAGs and README sheets, the same header and every column documented' {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead($script:TemplateXlsx)
        try {
            $read = { param($n) $e = $z.GetEntry($n); if ($null -eq $e) { throw "no $n in the workbook" }; $r = [IO.StreamReader]::new($e.Open()); try { $r.ReadToEnd() } finally { $r.Close() } }
            $wb = & $read 'xl/workbook.xml'
            $wb | Should -Match 'name="UAGs"'
            $wb | Should -Match 'name="README"'
            # openpyxl writes the strings inline in the sheets; Excel writes a shared-string table. Read both.
            $ss = ''
            if ($z.GetEntry('xl/sharedStrings.xml')) { $ss += & $read 'xl/sharedStrings.xml' }
            $ss += (& $read 'xl/worksheets/sheet1.xml') + (& $read 'xl/worksheets/sheet2.xml')
            foreach ($c in 'Fqdn', 'Name', 'Environment', 'Port', 'IniFile', 'Enabled', 'AuthMode', 'IdpGroup', 'Order', 'Pair', 'NewName', 'VmName') {
                ([regex]::Matches($ss, "<t[^>]*>$c</t>")).Count | Should -BeGreaterOrEqual 2 -Because "$c is a header cell and a README row"
            }
            $ss | Should -Match 'example\.com is a placeholder domain'
            $ss | Should -Match 'Do not store passwords or secrets in this file'
            $ss | Should -Not -Match $script:LabRx
        } finally { $z.Dispose() }
    }
}

Describe 'tools/New-UagPackage.ps1' -Skip:(-not $script:HasTool) {
    BeforeAll {
        $script:Tool = Join-Path $script:RepoRoot 'tools' 'New-UagPackage.ps1'
        $script:Dest = Join-Path $script:Work 'dist'
        $script:Built = & $script:Tool -Destination $script:Dest -Zip -PassThru 6>$null
        $script:Folder = $script:Built.Folder
        # The package with the offline tests, for the tests about the shipped test files (0.11.22).
        $script:Full = (& $script:Tool -Destination $script:Dest -IncludeTests -SkipChecks -PassThru 6>$null).Folder
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        # What a customer downloads, as the zip of a release or with "Download ZIP".
        $script:Download = [string[]]@('CHANGELOG.md', 'GETTING-STARTED.md', 'Getting-Started.docx', 'Getting-Started.pdf', 'LICENSE', 'PACKAGE.txt', 'README.md', 'SECURITY.md', 'SHA256SUMS.txt',
                                       'UAG-Automated-Deploy.ps1', 'docs/NOT-YET-PROVEN.md', 'uags-template.csv', 'uags-template.xlsx')
        function Get-RelativeFile {
            param([Parameter(Mandatory)][string]$Dir)
            [string[]]$rel = @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force | ForEach-Object { [IO.Path]::GetRelativePath($Dir, $_.FullName) -replace '\\', '/' })
            [Array]::Sort($rel, [StringComparer]::Ordinal)
            return $rel
        }
        $script:Version = (Select-String -Path $script:Script -Pattern "^\`$script:Version\s*=\s*'([^']+)'" | Select-Object -First 1).Matches[0].Groups[1].Value

        # Every path the test files of a folder build into the repository, read through the syntax tree and never
        # run: a Join-Path starting at $script:RepoRoot or at $PSScriptRoot (the tests folder; '..' leads out of
        # it), and a fixture named to Get-FixturePath or Get-FixtureText, each by its constant parts. A path
        # starting elsewhere, or whose first part is no constant, is not read. For each one: whether the package
        # holds it and, when not, the skip it stands behind (empty: none was found).
        #   - the path is what a Test-Path probes, or its statement calls Test-Path;
        #   - a Describe, a Context or an It above it carries -Skip (the way tests/UAD.Lint.Tests.ps1 skips);
        #   - an if above it asks Test-Path in a condition;
        #   - its block returns earlier under an if on Test-Path (a skip inside an It);
        #   - the path is kept in a variable which a Test-Path of the same block probes.
        function Get-ShippedTestPath {
            param([Parameter(Mandatory)][string]$TestsDir, [Parameter(Mandatory)][string]$PackageRoot)
            $isProbe = { param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Test-Path' }
            $relOf = {
                param($cmd)
                $name = $cmd.GetCommandName()
                $given = @($cmd.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [System.Management.Automation.Language.CommandParameterAst] })
                if ($given.Count -eq 0) { return $null }
                $parts = [System.Collections.Generic.List[string]]::new()
                $rest = $given
                if ($name -eq 'Join-Path') {
                    $first = $given[0]; $rest = @($given | Select-Object -Skip 1)
                    if ($first -is [System.Management.Automation.Language.ParenExpressionAst]) {
                        $inner = $first.Find({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Join-Path' }, $false)
                        $base = if ($inner) { & $relOf $inner } else { $null }
                        if ($null -eq $base) { return $null }
                        foreach ($p in ($base -split '/')) { if ($p) { $parts.Add($p) } }
                    } elseif ($first -is [System.Management.Automation.Language.VariableExpressionAst] -and $first.VariablePath.UserPath -ieq 'PSScriptRoot') { $parts.Add('tests') }
                    elseif ($first -isnot [System.Management.Automation.Language.VariableExpressionAst] -or $first.VariablePath.UserPath -ine 'script:RepoRoot') { return $null }
                } else { $parts.Add('tests'); $parts.Add('fixtures') }
                $constant = 0
                foreach ($a in $rest) {
                    if ($a -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { break }
                    foreach ($p in ($a.Value -split '[/\\]')) {
                        if (-not $p -or $p -eq '.') { continue }
                        if ($p -eq '..') { if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) } } else { $parts.Add($p) }
                    }
                    $constant++
                }
                if ($constant -eq 0) { return $null }
                return ($parts -join '/')
            }
            $out = [System.Collections.Generic.List[object]]::new()
            foreach ($file in @(Get-ChildItem -LiteralPath $TestsDir -Filter '*.Tests.ps1' -File | Sort-Object Name)) {
                $errs = $null
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errs)
                if (@($errs).Count -gt 0) { throw "$($file.Name) does not parse: $($errs[0].Message)" }
                foreach ($cmd in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'Join-Path', 'Get-FixturePath', 'Get-FixtureText' }, $true))) {
                    $rel = & $relOf $cmd
                    if (-not $rel) { continue }
                    $held = Test-Path -LiteralPath (Join-Path $PackageRoot $rel)
                    $guard = ''
                    $child = $cmd; $p = $cmd.Parent; $inStatement = $true
                    while ($p -and -not $held -and -not $guard) {
                        if ($p -is [System.Management.Automation.Language.CommandAst]) {
                            $cn = $p.GetCommandName()
                            if ($cn -eq 'Test-Path') { $guard = 'the probe itself' }
                            elseif ($cn -in 'Describe', 'Context', 'It' -and @($p.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Skip' }).Count -gt 0) { $guard = "$cn -Skip" }
                        } elseif ($p -is [System.Management.Automation.Language.IfStatementAst]) {
                            foreach ($c in $p.Clauses) { if ($null -ne $c.Item1.Find($isProbe, $true)) { $guard = 'an if on Test-Path' } }
                        } elseif ($p -is [System.Management.Automation.Language.NamedBlockAst] -or
                                  ($p -is [System.Management.Automation.Language.StatementBlockAst] -and $p.Parent -isnot [System.Management.Automation.Language.ArrayExpressionAst] -and $p.Parent -isnot [System.Management.Automation.Language.SubExpressionAst])) {
                            # $child is the statement of this block which holds the path (the first block above it), or a statement around it.
                            if ($inStatement) {
                                $inStatement = $false
                                if ($null -ne $child.Find($isProbe, $true)) { $guard = 'a statement calling Test-Path' }
                                elseif ($child -is [System.Management.Automation.Language.AssignmentStatementAst] -and $child.Left -is [System.Management.Automation.Language.VariableExpressionAst]) {
                                    $v = $child.Left.VariablePath.UserPath
                                    foreach ($t in @($p.FindAll($isProbe, $true))) {
                                        if (@($t.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | Where-Object { $_.VariablePath.UserPath -ieq $v }).Count -gt 0) { $guard = "Test-Path on `$$v in its block"; break }
                                    }
                                }
                            }
                            if (-not $guard) {
                                foreach ($s in $p.Statements) {
                                    if ($s.Extent.StartOffset -ge $child.Extent.StartOffset) { break }
                                    if ($s -is [System.Management.Automation.Language.IfStatementAst] -and $null -ne $s.Clauses[0].Item1.Find($isProbe, $true) -and
                                        $null -ne $s.Clauses[0].Item2.Find({ param($n) $n -is [System.Management.Automation.Language.ReturnStatementAst] }, $true)) { $guard = 'an earlier if on Test-Path which returns' }
                                }
                            }
                        }
                        $child = $p; $p = $p.Parent
                    }
                    $out.Add([pscustomobject]@{ File = $file.Name; Line = $cmd.Extent.StartLineNumber; Path = $rel; Held = $held; Guard = $guard; Text = $cmd.Extent.Text })
                }
            }
            return $out
        }
    }
    It 'builds the versioned folder with the thirteen files of a download and nothing else: no test, no source, no tool (0.11.22)' {
        $script:Built.Version | Should -Be $script:Version
        (Split-Path -Leaf $script:Folder) | Should -Be "UAG-Automated-Deploy-$($script:Version)"
        @(Get-RelativeFile $script:Folder) | Should -Be $script:Download
        # The zip holds the same files, in the one folder it unzips to.
        Test-Path $script:Built.Zip | Should -BeTrue
        $out = Join-Path $script:Work 'unzipped'
        [IO.Compression.ZipFile]::ExtractToDirectory($script:Built.Zip, $out)
        @(Get-ChildItem -LiteralPath $out -Force | ForEach-Object Name) | Should -Be @("UAG-Automated-Deploy-$($script:Version)")
        @(Get-RelativeFile (Join-Path $out "UAG-Automated-Deploy-$($script:Version)")) | Should -Be $script:Download
    }
    It 'carries the script unchanged, the customer README, the guide with its parameter reference and the MIT License' {
        (Get-FileHash (Join-Path $script:Folder 'UAG-Automated-Deploy.ps1')).Hash | Should -Be (Get-FileHash $script:Script).Hash
        (Get-Content (Join-Path $script:Folder 'README.md') -Raw) | Should -Match '^# UAG Automated Deployment Tool'
        (Get-Content (Join-Path $script:Folder 'GETTING-STARTED.md') -Raw) | Should -Match '^# Getting Started with the UAG Automated Deployment Tool'
        (Get-Content (Join-Path $script:Folder 'GETTING-STARTED.md') -Raw) | Should -Match '(?m)^\| `-Mode <name>` \| Export, Verify' -Because 'the parameter reference comes from -Help'
        (Get-Content (Join-Path $script:Folder 'PACKAGE.txt') -Raw) | Should -Match "^UAG-Automated-Deploy $([regex]::Escape($script:Version))"
        # 0.11.10: the MIT License in the name of the authors, no other license or holder.
        $lic = Get-Content (Join-Path $script:Folder 'LICENSE') -Raw
        $lic | Should -Match '^MIT License\r?\n'
        $lic | Should -Match ([regex]::Escape('Copyright (c) 2026 Dean Flaming and contributors'))
        $lic | Should -Not -Match 'BSD|2-Clause|Copyright \(c\) 2026 Omnissa'
        $lic | Should -Match 'Unsupported community tool' -Because 'the statement and the trademark line close the file'
        (Get-Content (Join-Path $script:Folder 'PACKAGE.txt') -Raw) | Should -Match 'MIT License'
    }
    It 'every file the README names in its contents table is in the package, and the check of the guide passes on it' {
        $readme = (Get-Content (Join-Path $script:Folder 'README.md') -Raw) -replace "`r`n", "`n"
        $table = $readme.Substring($readme.IndexOf('## What is in the download')); $table = $table.Substring(0, $table.IndexOf("`n## ", 5))
        $named = @([regex]::Matches($table, '(?m)^\| (`[^|]+`) \|') | ForEach-Object { [regex]::Matches($_.Groups[1].Value, '`([^`]+)`') } | ForEach-Object { $_.Groups[1].Value })
        $named.Count | Should -BeGreaterThan 8
        foreach ($n in $named) { Test-Path -LiteralPath (Join-Path $script:Folder $n) | Should -BeTrue -Because "the README names $n" }
        # The command of section 3.4, taken from the guide: nothing for the package, one line for a changed file.
        $guide = (Get-Content (Join-Path $script:Folder 'GETTING-STARTED.md') -Raw) -replace "`r`n", "`n"
        $code = [regex]::Match($guide, '(?s)### 3\.4 .*?```powershell\n(.*?)```').Groups[1].Value
        $code | Should -Match 'SHA256SUMS\.txt'
        $copy = Join-Path $script:Work 'checked'
        Copy-Item -LiteralPath $script:Folder -Destination $copy -Recurse
        Push-Location -LiteralPath $copy
        try {
            @(& ([scriptblock]::Create($code))) | Should -BeNullOrEmpty
            [IO.File]::AppendAllText((Join-Path $copy 'README.md'), 'x')
            @(& ([scriptblock]::Create($code))) | Should -Be @('differs: README.md')
        } finally { Pop-Location }
    }
    It 'Download ZIP gives the same files: .gitattributes lets in the file list of the package, by name' {
        $attr = @((Join-Path $script:RepoRoot 'public' '.gitattributes'), (Join-Path $script:RepoRoot '.gitattributes')) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
        if (-not $attr) { Set-ItResult -Skipped -Because 'a package holds no .gitattributes'; return }
        $lines = @(Get-Content -LiteralPath $attr | Where-Object { $_.Trim() -and -not $_.StartsWith('#') })
        $lines[0] | Should -Be '* export-ignore' -Because 'everything stays out until it is let in by name'
        $in = @($lines | Select-Object -Skip 1 | ForEach-Object { $_ | Should -Match '^/\S+ -export-ignore$'; $_ -replace '^/(\S+) -export-ignore$', '$1' })
        [string[]]$files = @($in | Where-Object { $_ -ne 'docs' }); [Array]::Sort($files, [StringComparer]::Ordinal)
        $files | Should -Be $script:Download
        $in | Should -Contain 'docs' -Because 'git leaves out a folder whole unless the folder itself is let in'
    }
    It 'git archive of the checkout, made as GitHub makes a download, holds the files of the package' {
        if (-not (Test-Path -LiteralPath (Join-Path $script:RepoRoot '.gitattributes')) -or -not (Test-Path -LiteralPath (Join-Path $script:RepoRoot '.git')) -or -not (Get-Command git -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because 'this is no checkout of the public repository'; return
        }
        $zip = Join-Path $script:Work 'archive.zip'
        & git -C $script:RepoRoot archive --format=zip -o $zip HEAD; $LASTEXITCODE | Should -Be 0
        $z = [IO.Compression.ZipFile]::OpenRead($zip)
        try { [string[]]$got = @($z.Entries | Where-Object { -not $_.FullName.EndsWith('/') } | ForEach-Object FullName) } finally { $z.Dispose() }
        [Array]::Sort($got, [StringComparer]::Ordinal)
        $got | Should -Be $script:Download
    }
    It '-IncludeTests adds the offline tests in a folder of its own name; neither build carries the reference material, the tools, a lab fixture or a lab name' {
        (Split-Path -Leaf $script:Full) | Should -Be "UAG-Automated-Deploy-$($script:Version)-with-tests"
        foreach ($f in 'tests/Helpers/UagTestSupport.ps1', 'tests/UAD.Core.Tests.ps1', 'tests/UAD.Cycle.Tests.ps1', 'tests/UAD.Guide.Tests.ps1', 'tests/UAD.Placement.Tests.ps1', 'tests/Workbook.Tests.ps1', 'tests/PSScriptAnalyzerSettings.psd1',
                       'tests/fixtures/workbook.csv', 'tests/fixtures/fakepkg/uagdeploy.ps1', 'tests/fixtures/json/settings-uag3-full.json') {
            Test-Path (Join-Path $script:Full $f) | Should -BeTrue -Because $f
        }
        @(Get-RelativeFile $script:Full | Where-Object { $_ -notlike 'tests/*' }) | Should -Be $script:Download
        foreach ($d in $script:Forbidden) { Test-Path (Join-Path $script:Full $d) | Should -BeFalse -Because $d }
        @(Get-ChildItem -LiteralPath (Join-Path $script:Full 'tests') -File | Where-Object { $_.Name -notlike '*.Tests.ps1' -and $_.Name -ne 'PSScriptAnalyzerSettings.psd1' } | ForEach-Object Name) | Should -BeNullOrEmpty
        $hits = @(Get-ChildItem $script:Full -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psd1', '.md', '.txt', '.csv', '.json', '.ini', '.xml', '.pem' } |
                  Select-String -Pattern $script:LabRx -List)
        @($hits | ForEach-Object Path) | Should -BeNullOrEmpty
    }
    It 'lists every file in SHA256SUMS.txt with its hash' {
        $sums = @(Get-Content (Join-Path $script:Folder 'SHA256SUMS.txt') | Where-Object { $_ })
        $all = @(Get-ChildItem $script:Folder -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' })
        $sums.Count | Should -Be $all.Count
        foreach ($line in $sums) {
            $h, $rel = $line -split '  ', 2
            (Get-FileHash (Join-Path $script:Folder ($rel -replace '/', [IO.Path]::DirectorySeparatorChar))).Hash.ToLowerInvariant() | Should -Be $h
        }
    }
    It 'replaces an earlier build of the same version and refuses a folder which is not one' {
        $again = & $script:Tool -Destination $script:Dest -SkipChecks -PassThru 6>$null
        $again.Folder | Should -Be $script:Folder
        $foreign = Join-Path $script:Work 'foreign'
        $null = New-Item -ItemType Directory -Path (Join-Path $foreign "UAG-Automated-Deploy-$($script:Version)") -Force
        [IO.File]::WriteAllText((Join-Path $foreign "UAG-Automated-Deploy-$($script:Version)" 'keep.txt'), 'mine')
        { & $script:Tool -Destination $foreign -SkipChecks 6>$null } | Should -Throw '*refusing to replace*'
    }
    It 'runs its own tests from the package root (nine files), with every test needing the reference material, the tools or the part files skipped' {
        $runner = Join-Path $script:Work 'run-packaged.ps1'
        [IO.File]::WriteAllText($runner, @"
Import-Module Pester -MinimumVersion 5
`$c = New-PesterConfiguration
`$c.Run.Path = @('$($script:Full)/tests/UAD.Core.Tests.ps1', '$($script:Full)/tests/Workbook.Tests.ps1', '$($script:Full)/tests/UAD.Verify.Tests.ps1', '$($script:Full)/tests/IniParity.Tests.ps1', '$($script:Full)/tests/UAD.Lifted.Tests.ps1', '$($script:Full)/tests/DeployLint.Tests.ps1', '$($script:Full)/tests/UAD.Lint.Tests.ps1', '$($script:Full)/tests/UAD.Guide.Tests.ps1', '$($script:Full)/tests/UAD.Placement.Tests.ps1')
`$c.Run.Exit = `$false
`$c.Run.PassThru = `$true
`$c.Output.Verbosity = 'None'
`$r = Invoke-Pester -Configuration `$c
"RESULT passed=`$(`$r.PassedCount) failed=`$(`$r.FailedCount) skipped=`$(`$r.SkippedCount)"
foreach (`$t in `$r.Failed) { "FAILED `$(`$t.ExpandedPath): `$(`$t.ErrorRecord.Exception.Message)" }
"@, [Text.UTF8Encoding]::new($false))
        $out = @('' | & pwsh -NoLogo -NoProfile -File $runner 2>&1 | ForEach-Object { "$_" })
        $line = $out | Where-Object { $_ -like 'RESULT *' } | Select-Object -First 1
        $line | Should -Not -BeNullOrEmpty -Because ($out -join "`n")
        $line | Should -Match 'failed=0'
        $line | Should -Match 'skipped=([6-9]|\d\d)' -Because 'the parity, drift, stock-block and analyzer tests have no reference material or tools in the package, and the test of the part files has no src folder (0.10.0)'
        [int]([regex]::Match($line, 'passed=(\d+)').Groups[1].Value) | Should -BeGreaterThan 100
    }
    It 'ships no test which needs a file the package does not hold: each path a shipped test builds into the repository is in the package, or stands behind a skip for what is missing' {
        # The nine files above are a part of the suite; this search reads every test file the package ships, at the
        # cost of one parse each. It finds the test which reads a part file, a tool, the reference material or a lab
        # fixture with no skip before a customer does (package/GETTING-STARTED.md: the self-check ends with Failed: 0).
        $paths = @(Get-ShippedTestPath -TestsDir (Join-Path $script:Full 'tests') -PackageRoot $script:Full)
        $paths.Count | Should -BeGreaterThan 100 -Because 'a search which reads no path proves nothing'
        @($paths | Where-Object { -not $_.Held -and $_.Guard } | ForEach-Object File | Sort-Object -Unique) | Should -Contain 'UAD.Lint.Tests.ps1' -Because 'the skips for the tools and the part files are found as skips'
        $open = @($paths | Where-Object { -not $_.Held -and -not $_.Guard } | ForEach-Object { "$($_.File) line $($_.Line): $($_.Path)" })
        $open | Should -BeNullOrEmpty -Because 'the package holds none of these and no skip for a missing file or folder stands before them: read the text from the assembled script, or skip where the folder is missing'
    }
    It 'the search tells a path behind a skip from one a customer would trip over (its own cases, one of each kind)' {
        # A test file made for the search alone: it is parsed, never run.
        $dir = Join-Path $script:Work 'guard-cases'
        $null = New-Item -ItemType Directory -Path $dir -Force
        [IO.File]::WriteAllText((Join-Path $dir 'Cases.Tests.ps1'), @'
BeforeDiscovery {
    $script:HasParts = Test-Path (Join-Path $PSScriptRoot '..' 'src' 'parts')
    $dir = Join-Path $PSScriptRoot 'fixtures' 'no-such-fixtures'
    if (Test-Path $dir) { $script:Cases = @(Get-ChildItem $dir) }
}
BeforeAll { $script:Tool = Join-Path $script:RepoRoot 'tools' 'No-Such-Tool.ps1' }
Describe 'open' {
    It 'reads a part file' { [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src/parts/uad-i.ps1')) | Should -Not -BeNullOrEmpty }
    It 'reads the parts folder in two steps' { $parts = Join-Path (Join-Path $script:RepoRoot 'src') 'parts'; Get-ChildItem $parts | Should -Not -BeNullOrEmpty }
    It 'reads a fixture the package leaves out' { Get-FixtureText 'ini-none/none.ini' | Should -Not -BeNullOrEmpty }
    It 'reads the script and a fixture' { (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1') | Should -Exist; Get-FixturePath 'workbook.csv' | Should -Exist }
    It 'builds a path this search cannot read' { $leaf = 'README.md'; Join-Path $script:RepoRoot $leaf | Should -Exist }
}
Describe 'skipped as a whole' -Skip:(-not $script:HasParts) {
    It 'reads a part file' { [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src' 'parts' 'uad-i.ps1')) | Should -Not -BeNullOrEmpty }
}
Describe 'skipped inside' {
    It 'returns early' {
        if (-not (Test-Path (Join-Path $PSScriptRoot '..' 'Reference'))) { Set-ItResult -Skipped -Because 'no reference material'; return }
        Get-ChildItem (Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609') | Should -Not -BeNullOrEmpty
    }
    It 'asks first' { if (Test-Path (Join-Path $script:RepoRoot 'old-tools')) { Get-ChildItem (Join-Path $script:RepoRoot 'old-tools' 'README.md') | Should -Not -BeNullOrEmpty } }
    It 'picks the one which is there' { @((Join-Path $script:RepoRoot 'package' 'uags-template.csv'), (Join-Path $script:RepoRoot 'uags-template.csv')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1 | Should -Exist }
}
'@)
        $r = @(Get-ShippedTestPath -TestsDir $dir -PackageRoot $script:Full)
        @($r | Where-Object { -not $_.Held -and -not $_.Guard } | ForEach-Object { "$($_.Line): $($_.Path)" }) |
            Should -Be @('6: tools/No-Such-Tool.ps1', '8: src/parts/uad-i.ps1', '9: src/parts', '9: src', '10: tests/fixtures/ini-none/none.ini') -Because 'no skip stands before these five'
        @($r | Where-Object Held | ForEach-Object { "$($_.Line): $($_.Path)" }) | Should -Be @('11: UAG-Automated-Deploy.ps1', '11: tests/fixtures/workbook.csv', '23: uags-template.csv') -Because 'the package holds these'
        @($r | Where-Object { -not $_.Held -and $_.Guard } | ForEach-Object { "$($_.Line): $($_.Guard)" }) | Should -Be @(
            '2: the probe itself', '3: Test-Path on $dir in its block', '15: Describe -Skip', '19: the probe itself', '20: an earlier if on Test-Path which returns',
            '22: the probe itself', '22: an if on Test-Path', '23: a statement calling Test-Path')
        @($r | Where-Object { $_.Line -eq 12 }).Count | Should -Be 0 -Because 'a path whose first part is no constant is not read'
    }
}
