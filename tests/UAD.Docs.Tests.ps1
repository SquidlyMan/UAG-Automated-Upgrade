# The administrator's documentation of UAG-Automated-Deploy.ps1 (0.11.21): every parameter has
# an entry on the PARAMETERS page of -Help and a row in the parameter reference of the guide
# (section 14, built from the same page), every mode is named in the table of section 1, and
# every workbook column is named in the guide and on the README sheet of the template. A new
# parameter, mode or column fails here until its documentation is written and the guide is built
# again (tools/New-UagReadmeDocs.py). Since 0.11.22 the README is checked too: its links, its
# commands and its order, and every section number the documents name.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
    $script:Params = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })

    # The guide and the template sit under package/, or at the root of a published tree
    # and of a package.
    $script:Guide = @((Join-Path $script:RepoRoot 'package' 'GETTING-STARTED.md'), (Join-Path $script:RepoRoot 'GETTING-STARTED.md')) |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    $script:Template = @((Join-Path $script:RepoRoot 'package' 'uags-template.xlsx'), (Join-Path $script:RepoRoot 'uags-template.xlsx')) |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    $script:GuideText = if ($script:Guide) { [IO.File]::ReadAllText($script:Guide) -replace "`r`n", "`n" } else { '' }

    $run = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
    $script:HelpExit = $run.ExitCode
    $lines = @($run.Lines | ForEach-Object { "$_".TrimEnd() })
    $trimmed = @($lines | ForEach-Object { $_.Trim() })
    $from = [array]::IndexOf($trimmed, 'PARAMETERS'); $to = [array]::IndexOf($trimmed, 'EXAMPLES')
    $script:ParamPage = if ($from -gt 0 -and $to -gt $from) { @($lines[$from..$to]) } else { @() }

    $b = $script:GuideText.IndexOf('<!-- parameters:begin -->'); $e = $script:GuideText.IndexOf('<!-- parameters:end -->')
    $script:Reference = if ($b -ge 0 -and $e -gt $b) { $script:GuideText.Substring($b, $e - $b) } else { '' }
    $s1 = [regex]::Match($script:GuideText, '(?ms)^## 1\. .*?(?=^## 2\. )')
    $script:Section1 = if ($s1.Success) { $s1.Value } else { '' }
}

Describe 'The documentation of every parameter, mode and column' {
    It 'finds the script, the guide, the template and the PARAMETERS page' {
        $script:Params.Count | Should -BeGreaterThan 50
        $script:Guide | Should -Not -BeNullOrEmpty
        $script:Template | Should -Not -BeNullOrEmpty
        $script:HelpExit | Should -Be 0
        $script:ParamPage.Count | Should -BeGreaterThan 100
        $script:Reference | Should -Not -BeNullOrEmpty
        $script:Section1 | Should -Not -BeNullOrEmpty
    }

    It 'gives every parameter an entry with a meaning on the PARAMETERS page of -Help' {
        # An entry names one parameter or several sharing one meaning (-RootPassword, -AdminPassword).
        $entries = @{}
        for ($i = 0; $i -lt $script:ParamPage.Count; $i++) {
            $m = [regex]::Match($script:ParamPage[$i], '^\s{2}(-\w+(?:,\s*-\w+)*)(\s+<[^>]+>)?(.*)$')
            if (-not $m.Success) { continue }
            $next = if ($i + 1 -lt $script:ParamPage.Count) { $script:ParamPage[$i + 1] } else { '' }
            # The meaning stands on the line of the name or on the indented line after it.
            $hasMeaning = [bool]$m.Groups[3].Value.Trim() -or $next -match '^\s{10,}\S'
            foreach ($n in ($m.Groups[1].Value -split ',\s*')) { $entries[$n.Substring(1)] = $hasMeaning }
        }
        $missing = foreach ($p in $script:Params) {
            if (-not $entries.ContainsKey($p)) { "-$p (no entry)" } elseif (-not $entries[$p]) { "-$p (no meaning)" }
        }
        @($missing) | Should -BeNullOrEmpty
    }

    It 'gives every parameter a row with a meaning in the parameter reference of the guide' {
        $rows = @{}
        foreach ($m in [regex]::Matches($script:Reference, '(?m)^\| `(-\w+(?:, -\w+)*)[^|]*?`(?:\\\|`[^`]*`)? \| (\S?)')) {
            foreach ($n in ($m.Groups[1].Value -split ',\s*')) { $rows[$n.Substring(1)] = [bool]$m.Groups[2].Value }
        }
        $missing = foreach ($p in $script:Params) { if (-not $rows[$p]) { "-$p" } }
        @($missing) | Should -BeNullOrEmpty -Because 'tools/New-UagReadmeDocs.py builds the reference from -Help; run it after a change of the PARAMETERS page'
    }

    It 'names every mode of -Mode in the table of section 1 of the guide' {
        $modeLine = @($script:ParamPage | Where-Object { $_ -cmatch '^\s{2}-Mode\s' }) | Select-Object -First 1
        $modes = @([regex]::Matches("$modeLine", '\b(Export|Verify|Import|Deploy|Cycle)\b') | ForEach-Object Value)
        $modes.Count | Should -Be 5
        foreach ($m in $modes) { $script:Section1 | Should -Match ("(?m)^\| ``$m`` \|") -Because "the mode $m" }
    }

    It 'names every workbook column in the guide and on the README sheet of the template' {
        $script:UagKnownColumns.Count | Should -BeGreaterOrEqual 13
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($script:Template)
        try {
            $sheetText = (@($zip.Entries | Where-Object { $_.FullName -match '^xl/(sharedStrings|worksheets/sheet\d+)\.xml$' }) | ForEach-Object {
                    $sr = [IO.StreamReader]::new($_.Open()); try { $sr.ReadToEnd() } finally { $sr.Close() }
                }) -join "`n"
        } finally { $zip.Dispose() }
        $missingGuide = @($script:UagKnownColumns | Where-Object { $script:GuideText -cnotmatch ('`' + [regex]::Escape($_) + '`') })
        $missingTemplate = @($script:UagKnownColumns | Where-Object { $sheetText -cnotmatch ('>' + [regex]::Escape($_) + '<') })
        $missingGuide | Should -BeNullOrEmpty
        $missingTemplate | Should -BeNullOrEmpty
    }
}

Describe 'The README and the section numbers of the documents (0.11.22)' {
    BeforeAll {
        $script:DocsRoot = if ($script:Guide) { Split-Path -Parent $script:Guide } else { $script:RepoRoot }
        function Get-DocPath([string]$Name) {
            # The customer files sit next to the guide; the rest of the package at the root of the tree.
            foreach ($r in $script:DocsRoot, $script:RepoRoot) { $p = Join-Path $r $Name; if (Test-Path -LiteralPath $p -PathType Leaf) { return $p } }
        }
        function Get-HeadingAnchor([string]$Text) {
            # The anchors GitHub gives the headings of a page (the code blocks left out).
            $plain = [regex]::Replace(($Text -replace "`r`n", "`n"), '(?ms)^[ ]*```.*?^[ ]*```[ ]*$', '')
            foreach ($m in [regex]::Matches($plain, '(?m)^#{1,6} (.+?)[ ]*$')) {
                ([regex]::Replace($m.Groups[1].Value.ToLowerInvariant(), '[^\p{L}\p{N}\- _]', '')) -replace ' ', '-'
            }
        }
        $script:ReadmePath = Get-DocPath 'README.md'
        $script:Readme = [IO.File]::ReadAllText($script:ReadmePath) -replace "`r`n", "`n"
        $script:Blocks = @([regex]::Matches($script:Readme, '(?ms)^[ ]*```powershell\n(.*?)^[ ]*```') | ForEach-Object { $_.Groups[1].Value })
    }

    It 'every link of the README leads to a file of the download, and to a heading in it' {
        $links = @([regex]::Matches($script:Readme, '(?s)\]\(([^)\s]+)\)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^https?://' })
        $links.Count | Should -BeGreaterThan 25
        $anchors = @{}
        $bad = foreach ($l in $links) {
            $file, $anchor = $l -split '#', 2
            $path = if ($file) { Get-DocPath $file } else { $script:ReadmePath }
            if (-not $path) { "$l (no such file)"; continue }
            if (-not $anchor) { continue }
            if (-not $anchors.ContainsKey($path)) { $anchors[$path] = @(Get-HeadingAnchor ([IO.File]::ReadAllText($path))) }
            if ($anchors[$path] -cnotcontains $anchor) { "$l (no such heading)" }
        }
        @($bad) | Should -BeNullOrEmpty
    }

    It 'every command of the README parses, and names parameters and modes of the script' {
        $script:Blocks.Count | Should -BeGreaterThan 10
        $calls = 0
        $bad = foreach ($b in $script:Blocks) {
            $errs = $null
            $tree = [System.Management.Automation.Language.Parser]::ParseInput($b, [ref]$null, [ref]$errs)
            if ($errs) { "does not parse: $b" }
            # The table of shared values, handed over by splatting.
            foreach ($h in $tree.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
                foreach ($k in $h.KeyValuePairs) { if ($script:Params -notcontains $k.Item1.Value) { "no parameter: $($k.Item1.Value)" } }
            }
            foreach ($c in $tree.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                if ("$($c.GetCommandName())" -notlike '*UAG-Automated-Deploy.ps1') { continue }
                $calls++
                for ($i = 0; $i -lt $c.CommandElements.Count; $i++) {
                    $e = $c.CommandElements[$i]
                    if ($e -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                    if ($e.ParameterName -eq 'Help') { continue }
                    if ($script:Params -notcontains $e.ParameterName) { "no parameter: -$($e.ParameterName)" }
                    if ($e.ParameterName -eq 'Mode' -and $c.CommandElements[$i + 1].Value -notin 'Export', 'Verify', 'Import', 'Deploy', 'Cycle') { "no mode: $($c.CommandElements[$i + 1])" }
                }
            }
        }
        @($bad) | Should -BeNullOrEmpty
        $calls | Should -BeGreaterThan 9
    }

    It 'the README leads a newcomer: the first run stands early, and no version history stands in it' {
        $lines = $script:Readme -split "`n"
        $first = [array]::IndexOf(@($lines | ForEach-Object { $_ -match '^## First run' }), $true)
        $first | Should -BeGreaterThan 0
        $first | Should -BeLessThan 130
        $lines.Count | Should -BeLessThan 450
        $script:Readme | Should -Not -Match '(?m)^New in \d'
        foreach ($m in 'Export', 'Verify', 'Import', 'Deploy', 'Cycle') { $script:Readme | Should -Match "(?m)^\| ``$m`` \|" -Because "the mode $m" }
        $script:Readme | Should -Match 'Unsupported community tool'
    }

    It 'every section number the documents name is a section of the guide' {
        $have = @([regex]::Matches($script:GuideText, '(?m)^#{2,3} (\d+(?:\.\d+)?)\.? ') | ForEach-Object { $_.Groups[1].Value })
        $have.Count | Should -BeGreaterThan 60
        $bad = foreach ($n in 'README.md', 'GETTING-STARTED.md', 'SECURITY.md', 'docs/NOT-YET-PROVEN.md') {
            $path = Get-DocPath $n
            if (-not $path) { "$n is missing"; continue }
            $text = [IO.File]::ReadAllText($path) -replace "`r`n", "`n"
            foreach ($m in [regex]::Matches($text, '(?i)\bsections?\s+(\d+(?:\.\d+)?(?:(?:,\s+|\s+and\s+|\s+to\s+|,\s+and\s+)\d+(?:\.\d+)?)*)')) {
                foreach ($x in [regex]::Matches($m.Groups[1].Value, '\d+(?:\.\d+)?')) { if ($have -notcontains $x.Value) { "${n}: section $($x.Value)" } }
            }
        }
        @($bad | Select-Object -Unique) | Should -BeNullOrEmpty
    }
}
