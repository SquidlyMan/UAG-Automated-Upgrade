# UAG-Automated-Deploy.ps1: the layout of the run output (the console of a
# run). The hanging indent of a wrapped item, the sections with their rule,
# the tables with the stacked form for a narrow window, the warnings of
# several rows said once, the lists of the plan, the sub-headings of an
# apply, the paths under the run folder, the live-child block, the progress
# bars of PowerShell turned off, and one dry run of a cycle end to end. No
# test reads the width of a real console: a width is passed in. Stubs stand
# in for every web cmdlet and every tool; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-layout-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    # What a writer printed, as lines (Write-Host lands in the information stream).
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    # A copy of the assembled script with functions put right before its main
    # entry (the script defines its own functions, so a stub of the prelude
    # cannot stand in for one of them), run in a child pwsh with no console.
    function Invoke-ScriptCopy {
        param([string]$Prelude = '', [string]$Inject = '', [string]$Arguments = '', [string]$Name = 'copy')
        $text = [IO.File]::ReadAllText($script:Script)
        $marker = 'Initialize-UiStyle -Off:$NoColor'
        $i = $text.LastIndexOf($marker)
        if ($i -lt 0) { throw 'the main entry of UAG-Automated-Deploy.ps1 was not found' }
        $dir = Join-Path $script:Work $Name
        $null = New-Item -ItemType Directory -Path $dir -Force
        $copy = Join-Path $dir 'UAG-Automated-Deploy.ps1'
        [IO.File]::WriteAllText($copy, $text.Substring(0, $i) + $Inject + "`n" + $text.Substring($i), [Text.UTF8Encoding]::new($true))
        $tmp = Join-Path $dir 'run.ps1'
        [IO.File]::WriteAllText($tmp, "$Prelude`n& '$copy' $Arguments; exit `$LASTEXITCODE", [Text.UTF8Encoding]::new($false))
        Push-Location -LiteralPath $script:Work
        try { $out = '' | & pwsh -NoLogo -NoProfile -File $tmp 2>&1 | ForEach-Object { "$_" }; $code = $LASTEXITCODE } finally { Pop-Location }
        return [pscustomobject]@{ Lines = @($out); Output = ($out -join "`n"); Flat = (Flat $out); ExitCode = $code }
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The hanging indent of a wrapped item' {
    It 'takes its depth from a leading tag, a leading bullet or a leading label, and has none for a plain paragraph' {
        Get-UiHang -Text '[warn] line 180: quiesceMode=true' | Should -Be 7
        Get-UiHang -Text '[note] a note' | Should -Be 7
        Get-UiHang -Text '[ignored] -Force: nothing deploys' | Should -Be 10
        Get-UiHang -Text '[1/4] UAG5: [OvfDeployed] UAG5NEW' | Should -Be 6
        Get-UiHang -Text '[12:00:00] running: UAG5NEW (1.5 min)' | Should -Be 11
        Get-UiHang -Text '[10s] status QUIESCE' | Should -Be 6
        Get-UiHang -Text '  [warn] with its own indent' | Should -Be 7 -Because 'the blanks before the item are its indent, not its head'
        Get-UiHang -Text '- a bullet' | Should -Be 2
        Get-UiHang -Text '1. a numbered step' | Should -Be 3
        Get-UiHang -Text '12. a later step' | Should -Be 4
        Get-UiHang -Text 'Run folder: /data/runs/x' | Should -Be 12
        Get-UiHang -Text 'row 3 [UAG6]: Enabled is blank' | Should -Be 14
        Get-UiHang -Text '-Only: names no row' | Should -Be 7
        Get-UiHang -Text 'intent from x.ini: services VIEW' | Should -Be 19 -Because 'a dot inside a word is part of the label'
        Get-UiHang -Text 'A plain paragraph with no head at all.' | Should -Be 0
        Get-UiHang -Text 'Done. OK or skipped: 3' | Should -Be 0 -Because 'a sentence is no label'
        Get-UiHang -Text 'https://uag1.example.test:9443/rest' | Should -Be 0 -Because 'a scheme is no label'
        Get-UiHang -Text 'the appliance being replaced, at this address: x' | Should -Be 0 -Because 'a label has 24 characters at most'
        Get-UiHang -Text 'Validation passed for 4 INI file(s):' | Should -Be 0 -Because 'nothing stands behind the colon'
        Get-UiHang -Text 'A plain item of a list' -Default 2 | Should -Be 2
        Get-UiHang -Text '[warn] a tag wins over the default' -Default 2 | Should -Be 7
    }
    It 'wraps a tagged item with its continuation lines under the text behind the tag' {
        $l = @(Get-UiItemLines -Text '  [warn] line 180: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification')
        $l | Should -Be @('  [warn] line 180: quiesceMode=true: the 26.09 package honors it and the',
                          '         appliance boots quiesced; un-quiesce it after verification')
        foreach ($x in $l) { $x.Length | Should -BeLessOrEqual 78 }
    }
    It 'wraps a bullet, a numbered step and a label the same way, each under its own text' {
        (Get-UiItemLines -Text '    - an appliance shut down before its export completed or before the console is free for its replacement') |
            Should -Be @('    - an appliance shut down before its export completed or before the console', '      is free for its replacement')
        (Get-UiItemLines -Text "      1. The old VM 'UAG5' is powered off in vCenter with its disks: it is the rollback (power UAG5NEW off, then 'UAG5' on).") |
            Should -Be @("      1. The old VM 'UAG5' is powered off in vCenter with its disks: it is the", "         rollback (power UAG5NEW off, then 'UAG5' on).")
        (Get-UiItemLines -Text '  Next: the replaced appliances are powered off in vCenter; keep them for the soak period, then delete them by hand.') |
            Should -Be @('  Next: the replaced appliances are powered off in vCenter; keep them for the', '        soak period, then delete them by hand.')
    }
    It 'keeps the indent of a plain paragraph, and hangs a plain line indented under another one by two columns' {
        (Get-UiItemLines -Text '  Next block only when every row of the block is done; a row stopped for review or needing action stops the run.') |
            Should -Be @('  Next block only when every row of the block is done; a row stopped for', '  review or needing action stops the run.')
        (Get-UiItemLines -Text '    waiting for the admin API at https://uag5-adm.example.test:9443 (up to 20 min; the first boot applies the INI)...') |
            Should -Be @('    waiting for the admin API at https://uag5-adm.example.test:9443 (up to 20', '      min; the first boot applies the INI)...')
        (Get-UiItemLines -Text '  A plain item of a list which runs past the width of the text and is wrapped once more.' -Item) |
            Should -Be @('  A plain item of a list which runs past the width of the text and is wrapped', '    once more.')
    }
    It 'takes the indent from the blanks of the text unless the caller gives one' {
        @(Get-UiItemLines -Text 'no blanks: two columns')[0] | Should -Be '  no blanks: two columns'
        @(Get-UiItemLines -Text '      six blanks')[0] | Should -Be '      six blanks'
        @(Get-UiItemLines -Text '      six blanks' -Indent '    ' -IndentGiven)[0] | Should -Be '    six blanks' -Because 'an indent given by the caller wins'
    }
    It 'keeps a path too long for any line next to its label, and never cuts a word' {
        $path = '/data/' + ('x' * 90) + '/run'
        $l = @(Get-UiItemLines -Text "  Run folder: $path (kept)")
        $l[0] | Should -Be "  Run folder: $path"
        $l[1] | Should -Be '              (kept)'
        # A long word in the middle of an item starts a line of its own, as before.
        $m = @(Get-UiItemLines -Text "  [note] the transcript is $path and stays")
        $m | Should -Be @('  [note] the transcript is', "         $path", '         and stays')
    }
    It 'wraps the help pages as before the layout: no hanging indent, the indent of the caller' {
        $legacy = { param([string]$Text, [int]$Width = 78, [string]$Indent = '')
            $out = [System.Collections.Generic.List[string]]::new(); $cur = ''
            foreach ($w in ($Text -split '\s+' | Where-Object { $_ })) {
                $cand = if ($cur) { "$cur $w" } else { "$Indent$w" }
                if ($cand.Length -le $Width) { $cur = $cand } else { if ($cur) { $out.Add($cur) }; $cur = "$Indent$w" }
            }
            if ($cur) { $out.Add($cur) }
            return $out }
        $samples = @('1. The full backup of Export under import/<Name>/backup/ (a failed backup leaves the appliance unchanged).',
                     '   IdP metadata repair (UAG-14582): UAG 26.06 and later drop an IdP signing certificate marked CA:TRUE from the admin SAML provider, and the admin SAML login then fails.',
                     'Export: per appliance, in parallel (reads only), the backup layout of the UAG Certificate Manager tool: the settings aggregate JSON and more.',
                     ('a ' + ('y' * 120) + ' b'))
        foreach ($t in $samples) {
            @(Get-WrappedLines -Text $t -Width 78 -Indent '  ') | Should -Be @(& $legacy $t 78 '  ') -Because 'Get-WrappedLines without -Hang is the reference wrap'
        }
        $script:UiHang = $false
        try { foreach ($t in $samples) { @(Get-UiItemLines -Text $t) | Should -Be @(& $legacy $t 78 '  ') } }
        finally { $script:UiHang = $true }
        # Show-Help turns the hanging indent off for its pages and back on.
        $help = Get-Command Show-Help
        $help.Definition | Should -Match '\$script:UiHang = \$false'
        $help.Definition | Should -Match '\$script:UiHang = \$true'
    }
    It 'the five writers print the same lines, each in its color, and print nothing for an empty text' {
        foreach ($w in 'Write-UiText', 'Write-UiWarn', 'Write-UiNote', 'Write-UiOk', 'Write-UiInfo') {
            (Out-Lines { & $w '  [note] a note long enough to be wrapped once: the script''s vCenter calls and OVF Tool accept any certificate.' }) |
                Should -Be @('  [note] a note long enough to be wrapped once: the script''s vCenter calls and', '         OVF Tool accept any certificate.')
            @(Out-Lines { & $w '' }).Count | Should -Be 0
        }
    }
}

Describe 'The sections of the run output' {
    BeforeEach { $script:UiPendingSection = ''; $script:UiSectionEmpty = $false }
    It 'prints a blank line, the title and a rule across the text width' {
        $l = Out-Lines { Write-UiRunSection -Title 'INI checks' }
        $l | Should -Be @('', '  INI checks', ('  ' + ('-' * 76)))
        $l[2].Length | Should -Be 78
    }
    It 'announces a section without printing it, prints its heading with the first line under it, and drops one with nothing to say' {
        $l = Out-Lines { Write-UiRunSection -Title 'Run settings' -Lazy; Write-UiRunSection -Title 'Workbook' -Lazy; Write-UiNote '  [note] columns ignored: Color'; Write-UiText '  a second line' }
        $l | Should -Be @('', '  Workbook', ('  ' + ('-' * 76)), '  [note] columns ignored: Color', '  a second line')
        @(Out-Lines { Write-UiRunSection -Title 'Run settings' -Lazy }).Count | Should -Be 0
        $script:UiPendingSection | Should -Be 'Run settings'
        # A table, a sub-heading and a line as it is print the heading too.
        $script:UiPendingSection = 'Rows'
        (Out-Lines { Write-UiTable -Rows @([pscustomobject]@{ A = 'x' }) -Columns @('A') -Width 80 })[1] | Should -Be '  Rows'
        $script:UiPendingSection = 'Export'
        (Out-Lines { Write-UiStepHead -Lead '[1/2] UAG1' -Step 'export' })[1] | Should -Be '  Export'
        $script:UiPendingSection = 'Results'
        (Out-Lines { Write-UiLine -Text '  as it is' })[1] | Should -Be '  Results'
    }
    It 'leaves a blank line out right under a heading, after another blank line and after the launch notice' {
        (Out-Lines { Write-UiRunSection -Title 'Plan'; Write-UiBlank; Write-UiText '  first'; Write-UiBlank; Write-UiBlank; Write-UiText '  second' }) |
            Should -Be @('', '  Plan', ('  ' + ('-' * 76)), '  first', '', '  second')
        $l = Out-Lines { Show-LaunchNotice; Write-UiRunSection -Title 'Run settings' }
        $l[-3] | Should -Be '' -Because 'the notice ends with one blank line'
        $l[-4] | Should -Not -Be '' -Because 'the first heading adds no second one'
        $l[-2] | Should -Be '  Run settings'
    }
    It 'the sub-heading of a step: the lead of the row, the step in a column of its own, a short remark behind it' {
        $script:UiLeadWidth = 0
        (Out-Lines { Write-UiText '  x'; Write-UiStepHead -Lead '[1/4] UAG5' -Step 'export' -Remark '(block 1, 1 of 2)' }) | Should -Be @('  x', '', '  [1/4] UAG5  export  (block 1, 1 of 2)')
        $script:UiLeadWidth = '[12/12] uag12-prod'.Length
        try {
            (Out-Lines { Write-UiStepHead -Lead '[1/12] uag1-orig' -Step 'verification' })[-1] | Should -Be '  [1/12] uag1-orig    verification'
            (Out-Lines { Write-UiStepHead -Lead '[12/12] uag12-prod' -Step 'import' })[-1] | Should -Be '  [12/12] uag12-prod  import' -Because 'the steps of every row stand in one column'
        } finally { $script:UiLeadWidth = 0 }
        # A remark too long for the line goes under the heading.
        $long = Out-Lines { Write-UiStepHead -Lead '[1/4] UAG5' -Step 'deploy' -Remark ('uag5-2609.ini -> VM UAG5NEW on ' + ('v' * 20) + '.example.test') }
        $long[-2] | Should -Be '  [1/4] UAG5  deploy'
        $long[-1] | Should -Match '^    uag5-2609\.ini -> VM UAG5NEW on v+\.example\.test$' -Because 'under the heading, where the lines of the step stand'
    }
}

Describe 'The tables of the run output' {
    BeforeAll {
        $script:Rows = @([pscustomobject]@{ Row = 'UAG5'; NewVm = 'UAG5NEW'; NameFree = 'yes'; Secs = '0.80' },
                         [pscustomobject]@{ Row = 'uag12-prod'; NewVm = 'uag12_26.09'; NameFree = 'no: vm-1 POWERED_ON'; Secs = '10.10' })
        $script:Heads = @{ NewVm = 'New VM'; NameFree = 'Name free' }
    }
    It 'aligns the columns, two blanks between them, behind an indent of two, with the headings of the caller' {
        $t = @(Get-UiTableLines -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads -Width 100)
        $t | Should -Be @('  Row         New VM       Name free',
                          '  ----------  -----------  -------------------',
                          '  UAG5        UAG5NEW      yes',
                          '  uag12-prod  uag12_26.09  no: vm-1 POWERED_ON')
        foreach ($c in 'New VM', 'UAG5NEW', 'uag12_26.09') { $t[0].IndexOf('New VM') | Should -Be ($t | Where-Object { $_.Contains($c) } | Select-Object -First 1).IndexOf($c) }
    }
    It 'puts the figures of a -Right column at the right edge of the column' {
        $t = @(Get-UiTableLines -Rows $script:Rows -Columns @('Row', 'Secs') -Right @('Secs') -Width 100)
        $t | Should -Be @('  Row          Secs', '  ----------  -----', '  UAG5         0.80', '  uag12-prod  10.10')
    }
    It 'takes one blank between the columns where two run past the width' {
        $two = @(Get-UiTableLines -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads -Width 46)
        $two[0] | Should -Be '  Row         New VM       Name free'
        $one = @(Get-UiTableLines -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads -Width 44)
        $one | Should -Be @('  Row        New VM      Name free',
                            '  ---------- ----------- -------------------',
                            '  UAG5       UAG5NEW     yes',
                            '  uag12-prod uag12_26.09 no: vm-1 POWERED_ON')
    }
    It 'falls back to the stacked form in a window too narrow for the table: one line per column, the headings aligned, nothing cut' {
        $s = @(Get-UiTableLines -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads -Width 40)
        $s | Should -Be @('  Row       : UAG5',
                          '  New VM    : UAG5NEW',
                          '  Name free : yes',
                          '',
                          '  Row       : uag12-prod',
                          '  New VM    : uag12_26.09',
                          '  Name free : no: vm-1 POWERED_ON')
        @($s | Where-Object { $_.Length -gt 40 }).Count | Should -Be 0
    }
    It 'leaves wide and narrow characters as they are: only blanks are added' {
        $rows = @([pscustomobject]@{ Row = 'UAG-東京'; Place = 'café à Zürich' }, [pscustomobject]@{ Row = 'i'; Place = 'WWWW' })
        $t = @(Get-UiTableLines -Rows $rows -Columns @('Row', 'Place') -Width 100)
        $t[2] | Should -Be '  UAG-東京  café à Zürich'
        $t[3] | Should -Be '  i       WWWW'
        (($t -join '') -replace '[ -]', '') | Should -Be 'RowPlaceUAG東京caféàZürichiWWWW' -Because 'no character is changed, folded or cut'
        $s = @(Get-UiTableLines -Rows $rows -Columns @('Row', 'Place') -Width 10)
        $s | Should -Contain '  Row   : UAG-東京'
        $s | Should -Contain '  Place : café à Zürich'
    }
    It 'caps a column of the table form with an ellipsis and shows the value whole in the stacked form' {
        $rows = @([pscustomobject]@{ Name = 'UAG1'; Ini = ('x' * 60) + '.ini' })
        (Get-UiTableLines -Rows $rows -Columns @('Name', 'Ini') -MaxWidth @{ Ini = 20 } -Width 100)[2] | Should -Be ('  UAG1  ' + ('x' * 17) + '...')
        (Get-UiTableLines -Rows $rows -Columns @('Name', 'Ini') -MaxWidth @{ Ini = 20 } -Width 12) | Should -Contain ('  Ini  : ' + ('x' * 60) + '.ini')
    }
    It 'reads the width a table may take from the value passed in, never from a real console in a test' {
        $script:UiTableWidth = 64
        try {
            Get-UiTableWidth | Should -Be 64
            (Out-Lines { Write-UiTable -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads })[0] | Should -Be '  Row         New VM       Name free'
            $script:UiTableWidth = 30
            (Out-Lines { Write-UiTable -Rows $script:Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers $script:Heads })[0] | Should -Be '  Row       : UAG5'
        } finally { $script:UiTableWidth = 0 }
        Get-UiTableWidth | Should -BeGreaterOrEqual 20
        (Get-Command Get-UiTableWidth).Definition | Should -Match 'IsOutputRedirected' -Because 'a redirected output has no window: the width is 100'
    }
    It 'keeps the plain table of 0.8.12 as it was when none of the new options is given' {
        @(Format-UagTextTable -Rows @([pscustomobject]@{ A = 'x'; B = 'longer value' }, [pscustomobject]@{ A = 'yy'; B = '' }) -Columns @('A', 'B')) | Should -Be @('A  B', '-- ------------', 'x  longer value', 'yy')
    }
}

Describe 'A warning of several rows is said once' {
    BeforeAll {
        $script:AllRows = @('UAG5', 'UAG6', 'UAG7', 'UAG8')
        $script:Q = 'line 180: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification'
        $script:O = 'OVA release 26.09; pass -PackageRelease to check it against the deployment package'
        $script:P = 'line 312: [Airwatch] apiServerPassword holds a credential-like value (hidden)'
        $script:H = "line 38: [WebReverseProxy2] proxyPattern contains ' #'"
        function New-Items {
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($r in $script:AllRows) {
                $items.Add([pscustomobject]@{ Row = $r; Message = $script:Q })
                if ($r -in 'UAG7', 'UAG8') { $items.Add([pscustomobject]@{ Row = $r; Message = $script:P }) }
                if ($r -eq 'UAG6') { $items.Add([pscustomobject]@{ Row = $r; Message = $script:H }) }
                $items.Add([pscustomobject]@{ Row = $r; Message = $script:O })
            }
            return @($items)
        }
    }
    It 'groups by the rows holding a warning: all rows first, then some rows, then each row with warnings of its own' {
        $g = @(Get-UiWarningGroups -Items (New-Items) -AllRows $script:AllRows)
        @($g | ForEach-Object { $_.Heading }) | Should -Be @('All 4 rows (UAG5, UAG6, UAG7, UAG8)', 'UAG7, UAG8', 'UAG6')
        @($g[0].Messages | ForEach-Object { $_.Text }) | Should -Be @($script:Q, $script:O) -Because 'each warning once, in the order it first appeared'
        @($g[1].Messages | ForEach-Object { $_.Text }) | Should -Be @($script:P)
        @($g[2].Messages | ForEach-Object { $_.Text }) | Should -Be @($script:H)
        @($g | ForEach-Object { $_.Messages } | ForEach-Object { $_.Kind } | Sort-Object -Unique) | Should -Be @('warn')
    }
    It 'heads one row by its name, never as "All 1 rows", and prints a warning of no row first without a heading' {
        $one = @(Get-UiWarningGroups -Items @([pscustomobject]@{ Row = 'UAG5'; Message = $script:Q }) -AllRows @('UAG5'))
        @($one | ForEach-Object { $_.Heading }) | Should -Be @('UAG5')
        $mixed = @(Get-UiWarningGroups -Items @([pscustomobject]@{ Row = 'UAG6'; Message = $script:H }, [pscustomobject]@{ Row = ''; Message = 'a VM name is used twice' }, [pscustomobject]@{ Row = 'UAG5'; Message = $script:H; Kind = 'note' }) -AllRows $script:AllRows)
        @($mixed | ForEach-Object { $_.Heading }) | Should -Be @('', 'UAG5', 'UAG6') -Because 'no row first, then the rows in their order'
        $mixed[1].Messages[0].Kind | Should -Be 'note' -Because 'a note and a warning of one text are two things'
        @(Get-UiWarningGroups -Items @() -AllRows $script:AllRows).Count | Should -Be 0
    }
    It 'prints each group under its heading, the warnings hanging under their text, a blank line between two groups' {
        $script:UiPendingSection = ''; $script:UiSectionEmpty = $true
        $l = Out-Lines { Write-UiWarningGroups -Groups @(Get-UiWarningGroups -Items (New-Items) -AllRows $script:AllRows) }
        $l | Should -Be @('  All 4 rows (UAG5, UAG6, UAG7, UAG8)',
                          '    [warn] line 180: quiesceMode=true: the 26.09 package honors it and the',
                          '           appliance boots quiesced; un-quiesce it after verification',
                          '    [warn] OVA release 26.09; pass -PackageRelease to check it against the',
                          '           deployment package',
                          '',
                          '  UAG7, UAG8',
                          '    [warn] line 312: [Airwatch] apiServerPassword holds a credential-like',
                          '           value (hidden)',
                          '',
                          '  UAG6',
                          "    [warn] line 38: [WebReverseProxy2] proxyPattern contains ' #'")
    }
    It 'holds a warning back for the grouped print, writes its line to the error log at once, per row and with the row label, and masks a secret' {
        $log = Join-Path $script:Work 'errors.log'
        $before = $script:ErrorPath; $script:ErrorPath = $log
        Register-Secret 'S3cretValue!'
        try {
            $script:UiRowWarnings = [System.Collections.Generic.List[object]]::new()
            $held = Out-Lines {
                Add-RowWarning -Row 'UAG5' -Prefix 'row 2 [UAG5]: ' -Message $script:O
                Add-RowWarning -Row 'UAG6' -Prefix 'row 3 [UAG6]: ' -Message $script:O
                Add-RowWarning -Row 'UAG6' -Prefix 'row 3 [UAG6]: ' -Message 'the value S3cretValue! is here'
                Add-RowWarning -Row 'UAG5' -Message 'a note of one row' -Note
            }
            @($held).Count | Should -Be 0 -Because 'nothing is printed before the grouped print'
            $text = [IO.File]::ReadAllText($log)
            $text | Should -Match ('\[ERROR\] \[validation\] \[warn\] row 2 \[UAG5\]: ' + [regex]::Escape($script:O))
            $text | Should -Match ('\[ERROR\] \[validation\] \[warn\] row 3 \[UAG6\]: ' + [regex]::Escape($script:O)) -Because 'the log keeps one line per row, as before'
            $text | Should -Not -Match 'S3cretValue' ; $text | Should -Not -Match 'a note of one row' -Because 'a note goes to no log'
            $script:UiSectionEmpty = $true
            $count = 0
            $shown = Out-Lines { $script:Count = Write-RowWarningGroups -AllRows @('UAG5', 'UAG6') }
            $script:Count | Should -Be 4
            ($shown -join "`n") | Should -Not -Match 'S3cretValue'
            @($shown | Where-Object { $_ -match 'OVA release 26\.09' }).Count | Should -Be 1 -Because 'the warning both rows hold is printed once'
            $shown[0] | Should -Be '  All 2 rows (UAG5, UAG6)'
            $shown | Should -Contain '    [note] a note of one row'
            $script:UiRowWarnings.Count | Should -Be 0
            @(Out-Lines { $null = Write-RowWarningGroups }).Count | Should -Be 0
        } finally { $script:ErrorPath = $before }
    }
}

Describe 'The lists of the plan and the paths under the run folder' {
    It 'numbers the steps, one per line, the name in a left column and a long remark wrapped under itself' {
        $steps = @([pscustomobject]@{ Name = 'export'; Remark = 'old, each row' }, [pscustomobject]@{ Name = 'shutdown'; Remark = 'old, through vCenter, only when a window slot is free for its replacement' }, [pscustomobject]@{ Name = 'uagdeploy child'; Remark = '' })
        (Get-UiStepLines -Steps $steps) | Should -Be @('    1. export           old, each row',
                                                      '    2. shutdown         old, through vCenter, only when a window slot is free',
                                                      '                        for its replacement',
                                                      '    3. uagdeploy child')
        # The second part of one list counts on and keeps the column of the first.
        @(Get-UiStepLines -Steps @([pscustomobject]@{ Name = 'verify'; Remark = '' }) -Start 10 -NameWidth 15 -Count 12)[0] | Should -Be '    10. verify'
        @(Get-UiStepLines -Steps @([pscustomobject]@{ Name = 'export'; Remark = 'old' }) -Start 1 -NameWidth 15 -Count 12)[0] | Should -Be '    1.  export           old'
    }
    It 'gives a path under the run folder relative to it, and leaves the folder itself and every other path as they are' {
        $run = Join-Path (Join-Path $script:Work 'runs') '20261119-120000-cycle'
        $file = Join-Path (Join-Path (Join-Path $run 'export') 'UAG5') 'uag5-adm.example.test-settings-20261119-120000.json'
        Format-UiRunPath -Text "Settings exported (JSON) : $file" -RunDir $run | Should -Be ("Settings exported (JSON) : " + (Join-Path (Join-Path 'export' 'UAG5') 'uag5-adm.example.test-settings-20261119-120000.json'))
        Format-UiRunPath -Text "Run folder: $run" -RunDir $run | Should -Be "Run folder: $run"
        Format-UiRunPath -Text 'deleted /tmp/Omnissa/UAG5NEW.cfg' -RunDir $run | Should -Be 'deleted /tmp/Omnissa/UAG5NEW.cfg'
        Format-UiRunPath -Text "x $file" -RunDir '' | Should -Be "x $file" -Because 'before the run has a folder nothing is shortened'
    }
    It 'the live child of a cycle as a block: the heading, what a resume does, one bullet per file, no path wrapped' {
        $deep = Join-Path $script:Work ('deep-' + ('d' * 70))
        $null = New-Item -ItemType Directory -Path $deep -Force
        $copy = Join-Path $deep 'UAG5NEW.launch.ini'; [IO.File]::WriteAllText($copy, "target=x`n")
        $job = [pscustomobject]@{ Plan = [pscustomobject]@{ VmName = 'UAG5NEW' }; Proc = [pscustomobject]@{ Id = 4120 }; Transcript = (Join-Path $deep 'UAG5NEW.transcript.txt'); LaunchIni = $copy }
        $l = @(Get-UagLiveChildLines -Job $job -Context @{ DeployDir = $deep } -ResumeJudges)
        $l[0] | Should -Be '  [warn] UAG5NEW (pid 4120) is still running in its own window'
        $l | Should -Contain '    Without a resume, by hand, once the window has ended:'
        $l | Should -Contain '    - scrub of passwords  the transcript'
        $l | Should -Contain "        $(Join-Path $deep 'UAG5NEW.transcript.txt')"
        $l | Should -Contain '    - scrub of passwords  the package log'
        $l | Should -Contain "        $(Join-Path $deep 'log-UAG5NEW.txt')"
        $l | Should -Contain '    - delete              the .cfg (it holds the settings JSON with secrets)'
        $l | Should -Contain "        $copy"
        (Join-Path $deep 'UAG5NEW.transcript.txt').Length | Should -BeGreaterThan 78 -Because 'the path is longer than a line and still stands whole'
        @($l | Where-Object { $_ -notmatch [regex]::Escape($deep) -and $_.Length -gt 78 }).Count | Should -Be 0 -Because 'only a path runs past the width'
        $at = { param([string]$needle) for ($i = 0; $i -lt $l.Count; $i++) { if ($l[$i].Contains($needle)) { return $i } }; return -1 }
        (& $at 'A -Resume of this run on this computer') | Should -Be 1 -Because 'what a resume does comes first'
        (& $at 'A -Resume of this run on this computer') | Should -BeLessThan (& $at 'Without a resume, by hand')
        (Flat $l) | Should -Match 'A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript and the package log of passwords and deletes the \.cfg and the launch copy\.'
        # The error log keeps its one line; the console block is written through the mask.
        $log = Join-Path $script:Work 'live-errors.log'
        $before = $script:ErrorPath; $script:ErrorPath = $log
        try {
            $script:UiPendingSection = ''; $script:UiSectionEmpty = $false
            $shown = Out-Lines { Write-UagLiveChildWarning -Job $job -Context @{ DeployDir = $deep } -ResumeJudges }
            $shown[0] | Should -Be ''
            $shown[1] | Should -Be '  [warn] UAG5NEW (pid 4120) is still running in its own window'
            # 0.10.3: the one line of a cycle says first what a resume does, then the list for a run nobody resumes.
            @([IO.File]::ReadAllLines($log) | Where-Object { $_ -match '\[warn\] UAG5NEW \(pid 4120\) is still running in its own window\. A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript .* Without a resume, by hand, once the window has ended: scrub the transcript and the package log of passwords, delete the \.cfg and the launch copy\.$' }).Count | Should -Be 1
            @([IO.File]::ReadAllLines($log) | Where-Object { $_ -match 'UAG5NEW \(pid 4120\)' }).Count | Should -Be 1 -Because 'one line stays one line'
        } finally { $script:ErrorPath = $before }
    }
}

Describe 'PowerShell''s own progress bars are off for the whole run' {
    It 'sets $ProgressPreference in the script''s own scope, before any function is defined and before the main entry' {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $set = @($ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -eq '$ProgressPreference' })
        $set.Count | Should -Be 1
        $set[0].Right.Extent.Text | Should -Be "'SilentlyContinue'"
        $firstFunction = @($ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] })[0]
        $main = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text -match '^\s*Initialize-UiStyle\b' })[0]
        $set[0].Extent.StartLineNumber | Should -BeLessThan $firstFunction.Extent.StartLineNumber
        $set[0].Extent.StartLineNumber | Should -BeLessThan $main.Extent.StartLineNumber
        # The browser login removes a browser profile with Remove-Item -Recurse and sets no preference of its own: it reads the
        # preference of the script. Since 0.10.4 the login is an adapted block in the adapters part (the profile of a run).
        # All of it is read from the assembled script, which a built package holds too (it ships no part file).
        $cdp = (Get-Command Get-UagJwtViaSamlCdp).Definition
        $cdp | Should -Match 'Remove-Item -Recurse -Force \$tmpDir'
        $cdp | Should -Not -Match 'ProgressPreference'
        (Get-Command Get-UagJwtViaSaml).Definition | Should -Not -Match 'ProgressPreference'
        $text = [IO.File]::ReadAllText($script:Script)
        $from = $text.IndexOf("`n# region Lifted"); $to = $text.IndexOf("`n# endregion Lifted")
        $from | Should -BeGreaterThan 0
        $to | Should -BeGreaterThan $from
        $text.Substring($from, $to - $from) | Should -Not -Match 'ProgressPreference'
        # A parallel worker starts with PowerShell's defaults and sets it too; no other function of the script does.
        (Get-Command Invoke-UagFleet).Definition | Should -Match "\`$ProgressPreference = 'SilentlyContinue'"
        $every = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$ProgressPreference' }, $true))
        $every.Count | Should -Be 2 -Because 'the script sets it once in its own scope and once in the parallel worker: no adapted block, and no block of the lifted region'
    }
    It 'the first SAML login of a run sees it: the lifted browser login is called with the progress bars off' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'saml.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag1-adm.example.test,UAG1,Prod,9443,,Y,SAML`n")
        # The lifted dispatcher of the browser login, replaced right before the main entry: no browser opens, it says what it sees.
        $inject = @'
function Test-UiInteractive { return $true }
function Get-UagJwtViaSaml { Write-Host "SAML-LOGIN-SEES ProgressPreference=$ProgressPreference"; throw 'the sign-in was abandoned (test)' }
'@
        $prelude = "function global:Invoke-WebRequest { throw 'STUB: no web call is expected' }`nfunction global:Invoke-RestMethod { throw 'STUB: no web call is expected' }`n"
        $r = Invoke-ScriptCopy -Name 'progress' -Prelude $prelude -Inject $inject -Arguments "-Mode Export -Workbook '$($script:Work)/saml.csv' -OutputRoot '$($script:Work)/out-progress' -ThrottleLimit 1"
        $r.Output | Should -Match 'SAML-LOGIN-SEES ProgressPreference=SilentlyContinue'
        $r.Flat | Should -Match 'UAG1: the browser login failed \(the sign-in was abandoned \(test\)\); the row will be FAILED'
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Not -Match 'STUB: no web call is expected' -Because 'a row without a session contacts nothing'
    }
}

Describe 'A dry run of a cycle in place, end to end: the sections in their order, the tables, the warnings said once' {
    BeforeAll {
        # The stub prelude of the end-to-end tests, taken from their file so the two stay one.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $pkg = Join-Path $script:Work 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $ini = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $ini -Force
        $base = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=true`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        $rows = @(@{ N = 'UAG5'; I0 = '192.0.2.50'; I1 = '198.51.100.50'; P = 'A'; X = '' }, @{ N = 'UAG6'; I0 = '192.0.2.60'; I1 = '198.51.100.60'; P = 'A'; X = '' },
                  @{ N = 'UAG7'; I0 = '192.0.2.70'; I1 = '198.51.100.70'; P = 'B'; X = "blastExternalUrl=https://uag.example.test:8443 #edge`n" }, @{ N = 'UAG8'; I0 = '192.0.2.80'; I1 = '198.51.100.80'; P = 'B'; X = "blastExternalUrl=https://uag.example.test:8443 #edge`n" })
        $csv = "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`n"
        $bad = $csv
        $n = 0
        foreach ($r in $rows) {
            $n++
            $low = $r.N.ToLowerInvariant()
            $text = $base.Replace('%NAME%', "$($r.N)NEW").Replace('%IP0%', $r.I0).Replace('%IP1%', $r.I1) + $r.X
            [IO.File]::WriteAllText((Join-Path $ini "$low.ini"), $text)
            # The same INI with a line the module's reader drops (a blank before '='): an error of the lint.
            [IO.File]::WriteAllText((Join-Path $ini "$low-bad.ini"), $text + "tunnelExternalUrl = https://uag.example.test:443`n")
            $csv += "${low}-adm.example.test,$($r.N),Prod,9443,$low.ini,Y,,,$n,$($r.P),,$($r.N)`n"
            if ($n -le 2) { $bad += "${low}-adm.example.test,$($r.N),Prod,9443,$low-bad.ini,Y,,,$n,$($r.P),,$($r.N)`n" }
        }
        [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), $csv)
        [IO.File]::WriteAllText((Join-Path $script:Work 'fleet-bad.csv'), $bad)
        # Four old VMs in the stub vCenter, powered on; no appliance is contacted by a dry run.
        $script:CyclePrelude = $pre + "`n`$global:FakePkg = '$pkg'`n`$global:VmNames['vm-7'] = 'UAG7'; `$global:VmNames['vm-8'] = 'UAG8'; `$global:Power['vm-7'] = 'POWERED_ON'; `$global:Power['vm-8'] = 'POWERED_ON'`n" +
            '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))' + "`n"
        # The address probe never reaches a network: every address of an old appliance answers. The width of the tables is passed in.
        $script:CycleInject = @'
function Test-UagAddressInUse { param([string]$Address) if ($Address -match '\.(50|60|70)$') { return @('answers ICMP', 'TCP 443 open') }; return @() }
$script:UiTableWidth = 120
'@
        $script:CycleArgs = "-Mode Cycle -IniFolder '$ini' -UagDeployScript '$pkg/uagdeploy.ps1' -OutputRoot '$($script:Work)/out-cycle' -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld; `$global:Calls | Out-File '$($script:Work)/calls.txt'"
    }
    It 'prints the sections in their order, each with its rule, and creates nothing' {
        $r = Invoke-ScriptCopy -Name 'cycle' -Prelude $script:CyclePrelude -Inject $script:CycleInject -Arguments "-Workbook '$($script:Work)/fleet.csv' $($script:CycleArgs)"
        $r.ExitCode | Should -Be 0
        $script:Dry = $r
        $titles = [System.Collections.Generic.List[string]]::new()
        for ($i = 1; $i -lt $r.Lines.Count; $i++) { if ($r.Lines[$i] -eq ('  ' + ('-' * 76))) { $titles.Add($r.Lines[$i - 1].Trim()); $r.Lines[$i - 2] | Should -Be '' -Because "a blank line stands before the heading '$($r.Lines[$i - 1].Trim())'" } }
        @($titles) | Should -Be @('Run settings', 'INI checks', 'Rows', 'vCenter', 'Address probes', 'Validation', 'Plan', 'What happens', 'Dry run')
        $wide = @($r.Lines | Where-Object { $_.Length -gt 78 -and $_ -notmatch '^\s+(Sheet row|Name|Block|-{3,}|\d+)\s' -and $_ -notmatch [regex]::Escape($script:Work) })
        $wide | Should -BeNullOrEmpty -Because 'only a table, or a line holding a path, runs past the width of the text'
        Test-Path (Join-Path $script:Work 'out-cycle') | Should -BeFalse
        @(Get-Content (Join-Path $script:Work 'calls.txt') | Where-Object { $_ -match '^(PUT|POST .*jwt)' -or $_ -match '-adm\.example\.test' }).Count | Should -Be 0 -Because 'no appliance is contacted before -Apply'
    }
    It 'says a warning of several rows once: every row, the two rows of one block, and a note on the hard power-off' {
        $r = $script:Dry
        $at = { param([string]$line) [array]::IndexOf($r.Lines, $line) }
        (& $at '  All 4 rows (UAG5, UAG6, UAG7, UAG8)') | Should -BeGreaterThan (& $at '  INI checks')
        (& $at '  UAG7, UAG8') | Should -BeGreaterThan (& $at '  All 4 rows (UAG5, UAG6, UAG7, UAG8)')
        (& $at '  UAG7, UAG8') | Should -BeLessThan (& $at '  Rows')
        @($r.Lines | Where-Object { $_ -match 'quiesceMode=true: the 26\.09 package honors it' }).Count | Should -Be 1 -Because 'four rows hold the warning and it is printed once'
        @($r.Lines | Where-Object { $_ -match "blastExternalUrl contains ' #'" }).Count | Should -Be 1
        # 0.11.6: in a cycle the quiesceMode line is a note, the cycle un-quiesces the replacement itself.
        $r.Lines | Should -Contain '    [note] line 16: quiesceMode=true: the 26.09 package honors it and the'
        $r.Lines | Should -Contain '           appliance boots quiesced; the cycle puts it into service after its'
        $r.Lines | Should -Contain '           checks'
        $r.Output | Should -Not -Match 'row \d+ \[UAG\d\]: line 16' -Because 'the label of the row is in the heading of the group'
        $r.Flat | Should -Match '\[note\] no console to ask at: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off'
    }
    It 'prints the per-row facts as tables: the rows, the vCenter lookup, the address probes, in place, the blocks' {
        $r = $script:Dry
        $r.Lines | Should -Contain '  Sheet row  Name  Environment  Fqdn                   Port  Auth  Order  Pair  IniFile'
        $r.Lines | Should -Contain '  2          UAG5  Prod         uag5-adm.example.test  9443  JWT   1      A     uag5.ini' -Because 'the row of the sheet a message names as row 2'
        # The vCenter lookup: one line per row where two sentences per row stood.
        # 0.10.3: the first column of these tables holds the Name of the row and is headed Name, as in the Rows table.
        $r.Lines | Should -Contain '  Name  New VM   Name free  Old VM       Old VM state'
        $r.Lines | Should -Contain '  UAG5  UAG5NEW  yes        UAG5 (vm-5)  POWERED_ON'
        $r.Lines | Should -Contain '  UAG8  UAG8NEW  yes        UAG8 (vm-8)  POWERED_ON'
        $r.Lines | Should -Contain '  vCenter: vcenter.example.test'
        $r.Flat | Should -Match 'Old VM: the VM of the appliance being replaced; one powered on is shut down after its export\.'
        $r.Output | Should -Not -Match 'the appliance being replaced: VM' -Because 'the sentence per row became the row of the table'
        # The address probes: one line per address, what an address in use means once under the table.
        $r.Lines | Should -Contain '  Name  Address        Answers'
        $r.Lines | Should -Contain '  UAG5  192.0.2.50     answers ICMP, TCP 443 open'
        $r.Lines | Should -Contain '  UAG8  198.51.100.80  no answer (ICMP, TCP 443, TCP 9443)'
        @($r.Lines | Where-Object { $_ -match 'expected with -InPlace' }).Count | Should -Be 1 -Because 'the explanation is given once, not per address'
        $r.Flat | Should -Match '\[warn\] an address in use is expected with -InPlace: the appliance being replaced holds it until its shutdown, after which the addresses are probed again'
        # In place and the blocks.
        $r.Lines | Should -Contain '  Name  Old VM  New VM   Addresses'
        @($r.Lines | Where-Object { $_ -match '^\s+Row\s' }).Count | Should -Be 0 -Because 'no table of the dry run heads its first column Row any more'
        $r.Lines | Should -Contain '  UAG6  UAG6    UAG6NEW  192.0.2.60, 198.51.100.60'
        $r.Flat | Should -Match 'Each old VM is shut down after its export, when the console is free; its new VM is deployed on its addresses\.'
        @($r.Lines | Where-Object { $_ -match 'when the console is free' }).Count | Should -Be 1 -Because 'the condition is said once under the table'
        $r.Lines | Should -Contain '  Block  Pair  Rows        Out of service together  About'
        $r.Lines | Should -Contain '  1      A     UAG5, UAG6  one at a time            16 min each'
        $r.Lines | Should -Contain '  2      B     UAG7, UAG8  one at a time            16 min each'
    }
    It 'prints the steps as a numbered list, the gate as a sentence and the never list as bullets' {
        $r = $script:Dry
        $from = [array]::IndexOf($r.Lines, '  What happens')
        $r.Lines[($from + 2)..($from + 12)] | Should -Be @('  Steps per block:',
            '    1. export                old, each row',
            '    2. shutdown              old, through vCenter, only when the console is',
            '                             free for its replacement',
            '    3. uagdeploy child       in this console',
            '  Then per row in this console, in Seq:',
            '    4. verify',
            '    5. import                the export into the new appliance',
            '    6. second verification',
            '    7. into service          un-quiesce new, 200 within 300 s',
            '    8. retirement checklist')
        $r.Flat | Should -Match 'Next block only when every row of the block is done; a row stopped for review or needing action stops the run; a failed row stops it unless -ContinueOnError\.'
        $r.Lines | Should -Contain '  Never in this run:'
        $r.Lines | Should -Contain '    - a VM deleted'
        $r.Lines | Should -Contain '    - the old VM powered on again while its replacement is powered on or while'
        $r.Lines | Should -Contain '      its child may still run'
        $r.Lines[-2] | Should -Be '  DRY RUN: nothing was created, nothing was sent to any appliance. Review the'
        $r.Lines[-1] | Should -Be '           plan, then re-run with -Apply.'
    }
    It 'keeps an error per row, with its row number, when two rows have the same error' {
        $r = Invoke-ScriptCopy -Name 'cycle-bad' -Prelude $script:CyclePrelude -Inject $script:CycleInject -Arguments "-Workbook '$($script:Work)/fleet-bad.csv' $($script:CycleArgs)"
        $r.ExitCode | Should -Be 1
        $r.Lines | Should -Contain '  Validation failed:'
        $e5 = @($r.Lines | Where-Object { $_ -match '^  row 2 \[UAG5\]: line 20: the key ''tunnelExternalUrl'' is skipped' })
        $e6 = @($r.Lines | Where-Object { $_ -match '^  row 3 \[UAG6\]: line 20: the key ''tunnelExternalUrl'' is skipped' })
        $e5.Count | Should -Be 1; $e6.Count | Should -Be 1 -Because 'an error is never folded into a group: each row keeps its own, with its row number'
        ([array]::IndexOf($r.Lines, '  All 2 rows (UAG5, UAG6)')) | Should -BeLessThan ([array]::IndexOf($r.Lines, '  Validation failed:')) -Because 'the warnings of the rows are shown before the errors'
        $r.Flat | Should -Match 'ERROR: 2 validation error\(s\)\. Nothing was done\.'
        @($r.Lines | Where-Object { $_ -eq ('  ' + ('-' * 76)) }).Count | Should -Be 2 -Because 'the run stops inside the INI checks: no later section is printed'
    }
}
