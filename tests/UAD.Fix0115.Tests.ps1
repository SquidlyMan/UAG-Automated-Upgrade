# UAG-Automated-Deploy.ps1 0.11.5: two console changes. (A) The vCenter table
# of the pre-flight colors its column Name free: green
#     for yes, red for a no ('no: <ids>', 'no: the old VM holds it'), any
#     other value as before. The layout is the layout without colors, the
#     codes stand around the text of the cell only, the console log keeps
#     the plain lines, and with the colors off the table is the table of
#     0.11.4 byte for byte.
# (B) The typed answer of a question is green again. The host
#     puts its colors back after every Write-Host, which undid the green the
#     prompt ends with; the green is now set past the host right before
#     Read-Host and taken back in the finally. The host color and the raw
#     writes are stubs in the unit tests; one test runs pwsh in a
#     pseudo-terminal of Linux (util-linux script) and reads the bytes the
#     echo stands in. Nothing here reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    $script:E = [char]27
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0115-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    # The colors on, as on a console (the suite runs with OMNISSA_UI_COLOR=0), and off again.
    function Set-Colors([bool]$On) { $env:OMNISSA_UI_COLOR = $(if ($On) { '1' } else { '0' }); Initialize-UiStyle }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    function Strip([string]$Text) { return ($Text -replace "$([char]27)\[[0-9;]*m", '') }
    # The facts of the lookup as Invoke-UagVCenterLookup gives them: every form of Name free.
    $script:Look = [pscustomobject]@{ Lines = @(); Rows = @(
        [pscustomobject]@{ Row = 'UAG1'; Label = 'uag1.ini'; NewVm = 'uag1_26.09.1'; NameFree = 'yes'; OldVm = 'uag1 (vm-11)'; OldVmState = 'POWERED_ON'; VCenter = 'vc1.example.test' },
        [pscustomobject]@{ Row = 'UAG2'; Label = 'uag2.ini'; NewVm = 'uag2_26.09.1'; NameFree = 'no: vm-41 POWERED_OFF'; OldVm = 'uag2 (vm-12)'; OldVmState = 'POWERED_ON'; VCenter = 'vc1.example.test' },
        [pscustomobject]@{ Row = 'UAG3'; Label = 'uag3.ini'; NewVm = 'uag3'; NameFree = 'no: the old VM holds it'; OldVm = 'uag3 (vm-13)'; OldVmState = 'POWERED_ON'; VCenter = 'vc1.example.test' },
        [pscustomobject]@{ Row = 'UAG4'; Label = 'uag4.ini'; NewVm = 'uag4'; NameFree = 'after the rename of the old VM'; OldVm = 'uag4 (vm-14)'; OldVmState = 'POWERED_ON'; VCenter = 'vc1.example.test' }) }
    $script:UiPendingSection = ''; $script:UiSectionEmpty = $false
}
AfterAll {
    Set-Colors $false
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'The column Name free of the vCenter table in color (A)' {
    AfterEach { Set-Colors $false }
    It 'the colors on: yes in green, each form of no in red, every other cell, the heading and the rule as before' {
        Set-Colors $true
        $l = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 160 }
        $ok = $script:ui.Ok; $warn = $script:ui.Warn; $r = $script:ui.Reset
        $ok | Should -Be "$($script:E)[92m"; $warn | Should -Be "$($script:E)[1;91m"
        $l[0] | Should -Not -Match "$($script:E)" -Because 'the heading is never colored'
        $l[1] | Should -Not -Match "$($script:E)" -Because 'nor the rule'
        $l[2].Contains("  $($ok)yes$($r) ") | Should -BeTrue
        $l[3].Contains("  $($warn)no: vm-41 POWERED_OFF$($r) ") | Should -BeTrue
        $l[4].Contains("  $($warn)no: the old VM holds it$($r) ") | Should -BeTrue
        $l[5] | Should -Not -Match "$($script:E)" -Because 'after the rename of the old VM is neither yes nor no'
        foreach ($row in 2..4) { @([regex]::Matches($l[$row], "$($script:E)\[")).Count | Should -Be 2 -Because 'one code before the cell, one reset after it, nothing else in the line' }
    }
    It 'a colored line with its codes taken out is the line without colors, byte for byte, in every form of the table' {
        foreach ($width in 160, 40, 0) {
            # 40: the stacked form. 0: the width of the table form with one blank between the columns, worked out below.
            Set-Colors $false
            $w = $width
            if ($w -eq 0) {
                $two = @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NewVm', 'NameFree', 'OldVm', 'OldVmState') -Headers @{ Row = 'Name'; NewVm = 'New VM'; NameFree = 'Name free'; OldVm = 'Old VM'; OldVmState = 'Old VM state' } -Width 500)
                $w = ($two | Measure-Object -Property Length -Maximum).Maximum - 1
            }
            $plain = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width $w }
            Set-Colors $true
            $color = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width $w }
            $color.Count | Should -Be $plain.Count
            for ($i = 0; $i -lt $plain.Count; $i++) { (Strip $color[$i]) | Should -BeExactly $plain[$i] -Because "line $i at width $w" }
            @($color | Where-Object { $_ -match "$($script:E)\[92m" }).Count | Should -Be 1 -Because 'one row has a free name'
            @($color | Where-Object { $_ -match "$($script:E)\[1;91m" }).Count | Should -Be 2 -Because "two rows have a taken name, at width $w"
            # The lines of the table itself: up to the lines said under it, which carry the text color of every line of the run.
            $end = 0
            while ($end -lt $color.Count -and (Strip $color[$end]) -notmatch '^  (vCenter: |Name free: yes when)') { $end++ }
            $table = @($color[0..($end - 1)])
            @($table | Where-Object { $_ -match "$($script:E)\[" }).Count | Should -Be 3 -Because "no other line of the table carries a code, at width $w"
        }
        # The second form above is the one with one blank between the columns.
        Set-Colors $false
        $plainOne = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width $w }
        $plainOne[0] | Should -Match '^  Name New VM'
    }
    It 'the form is chosen on the plain lines: a window as wide as the plain table keeps the table form with the colors on' {
        Set-Colors $false
        $plain = @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers @{ Row = 'Name'; NameFree = 'Name free' } -Width 500)
        $w = ($plain | Measure-Object -Property Length -Maximum).Maximum
        Set-Colors $true
        $judge = @{ NameFree = { param($v) if ($v -eq 'yes') { $script:ui.Ok } else { $script:ui.Warn } } }
        $color = @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NewVm', 'NameFree') -Headers @{ Row = 'Name'; NameFree = 'Name free' } -Width $w -CellColor $judge)
        $color[0] | Should -BeExactly $plain[0] -Because 'the table form, not the stacked one, although the colored lines hold more characters than the window is wide'
        @($color | Where-Object { $_.Length -gt $w }).Count | Should -BeGreaterThan 0
        for ($i = 0; $i -lt $plain.Count; $i++) { (Strip $color[$i]) | Should -BeExactly $plain[$i] }
    }
    It 'the stacked form colors the value behind the colon of Name free and nothing else' {
        Set-Colors $true
        $l = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 40 }
        $l | Should -Contain "  Name free    : $($script:ui.Ok)yes$($script:ui.Reset)"
        $l | Should -Contain "  Name free    : $($script:ui.Warn)no: vm-41 POWERED_OFF$($script:ui.Reset)"
        $l | Should -Contain "  Name free    : $($script:ui.Warn)no: the old VM holds it$($script:ui.Reset)"
        $l | Should -Contain '  Name free    : after the rename of the old VM'
        $l | Should -Contain '  Name         : UAG1' -Because 'the other lines of a row have no color'
        $l | Should -Contain '  Old VM state : POWERED_ON'
    }
    It 'the colors off (-NoColor, OMNISSA_UI_COLOR=0): the table of 0.11.4, byte for byte' {
        Set-Colors $false
        $l = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 160 }
        $l[0..5] | Should -Be @(
            '  Name  New VM        Name free                       Old VM        Old VM state',
            '  ----  ------------  ------------------------------  ------------  ------------',
            '  UAG1  uag1_26.09.1  yes                             uag1 (vm-11)  POWERED_ON',
            '  UAG2  uag2_26.09.1  no: vm-41 POWERED_OFF           uag2 (vm-12)  POWERED_ON',
            '  UAG3  uag3          no: the old VM holds it         uag3 (vm-13)  POWERED_ON',
            '  UAG4  uag4          after the rename of the old VM  uag4 (vm-14)  POWERED_ON')
        # -NoColor itself (Initialize-UiStyle -Off) wins over OMNISSA_UI_COLOR=1.
        $env:OMNISSA_UI_COLOR = '1'; Initialize-UiStyle -Off
        (Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 160 }) | Should -Be $l
        # And a table given -CellColor with the colors off is the table without it.
        $judge = @{ NameFree = { param($v) $script:ui.Warn } }
        @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NameFree') -Width 160 -CellColor $judge) | Should -Be @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NameFree') -Width 160)
        @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NameFree') -Width 10 -CellColor $judge) | Should -Be @(Get-UiTableLines -Rows $script:Look.Rows -Columns @('Row', 'NameFree') -Width 10)
    }
    It 'the console log keeps the lines without a code: what console.log gets of a colored table is the plain table' {
        Set-Colors $false
        $plain = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 160 }
        Set-Colors $true
        $file = Join-Path $script:Work 'console.log'
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        try { $shown = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look -InPlace -Width 160 } } finally { Close-UiConsoleLog }
        @($shown | Where-Object { $_ -match "$($script:E)\[92m" }).Count | Should -Be 1 -Because 'the console showed the colors'
        $bytes = [IO.File]::ReadAllBytes($file)
        @($bytes | Where-Object { $_ -eq 27 }).Count | Should -Be 0 -Because 'no escape character reaches the file'
        $logged = @([IO.File]::ReadAllLines($file) | Select-Object -Skip 1)
        $logged | Should -Be $plain
    }
    It 'the color judges the whole value, wraps the text a cap leaves, and leaves the blanks of a right-aligned column before it' {
        Set-Colors $true
        $rows = @([pscustomobject]@{ A = 'x'; B = 'no: ' + ('v' * 30); N = '7' }, [pscustomobject]@{ A = 'yy'; B = 'yes'; N = '12' })
        $judge = @{ B = { param($v) if ($v.Length -gt 20) { $script:ui.Warn } else { '' } }; N = { $script:ui.Ok } }
        $t = @(Format-UagTextTable -Rows $rows -Columns @('A', 'B', 'N') -MaxWidth @{ B = 12 } -Right @('N') -Gap 2 -CellColor $judge)
        $p = @(Format-UagTextTable -Rows $rows -Columns @('A', 'B', 'N') -MaxWidth @{ B = 12 } -Right @('N') -Gap 2)
        $t[2] | Should -BeExactly ("x   $($script:ui.Warn)no: vvvvv...$($script:ui.Reset)   $($script:ui.Ok)7$($script:ui.Reset)") -Because 'the judge saw 34 characters, the cell shows 12; the figure keeps its blank before it'
        $t[3] | Should -BeExactly ("yy  yes           $($script:ui.Ok)12$($script:ui.Reset)")
        for ($i = 0; $i -lt $p.Count; $i++) { (Strip $t[$i]) | Should -BeExactly $p[$i] }
    }
    It 'a cell of blanks, a value ending in blanks and a judge which fails change nothing a reader sees' {
        Set-Colors $true
        $rows = @([pscustomobject]@{ A = 'a'; B = 'yes  ' }, [pscustomobject]@{ A = 'b'; B = '   ' }, [pscustomobject]@{ A = 'c'; B = '' })
        $judge = @{ B = { $script:ui.Ok } }
        $t = @(Format-UagTextTable -Rows $rows -Columns @('A', 'B') -CellColor $judge)
        $p = @(Format-UagTextTable -Rows $rows -Columns @('A', 'B'))
        for ($i = 0; $i -lt $p.Count; $i++) { (Strip $t[$i]) | Should -BeExactly $p[$i] }
        $t[2] | Should -BeExactly "a $($script:ui.Ok)yes$($script:ui.Reset)" -Because 'the reset stands right after the last character, the blanks behind it are trimmed as before'
        $t[3] | Should -BeExactly 'b' -Because 'a cell of blanks gets no code'
        Add-UiCellColor -Text 'yes  ' -Code $script:ui.Ok | Should -BeExactly "$($script:ui.Ok)yes$($script:ui.Reset)  "
        Add-UiCellColor -Text 'yes' -Code '' | Should -BeExactly 'yes'
        $bad = @{ B = { throw 'STUB: the judge fails' } }
        @(Format-UagTextTable -Rows $rows -Columns @('A', 'B') -CellColor $bad) | Should -Be $p
        Get-UiCellColorCode -Judge 'not a script block' -Value 'yes' | Should -BeExactly ''
        Get-UiCellColorCode -Judge { param($v) $null } -Value 'yes' | Should -BeExactly ''
        Get-UiCellColorCode -Judge { if ($_ -eq 'yes') { 'G' } } -Value 'yes' | Should -BeExactly 'G' -Because 'the value is handed over as $_ too'
    }
    It 'only the vCenter table colors cells: every other table of the script is written as before' {
        $text = [IO.File]::ReadAllText($script:Script)
        $calls = @([regex]::Matches($text, '(?m)^\s*Write-UiTable [^\n]*'))
        $calls.Count | Should -BeGreaterThan 8
        @($calls | Where-Object { $_.Value -match '-CellColor' }).Count | Should -Be 1
        @($calls | Where-Object { $_.Value -match '-CellColor \$nameFree' }).Count | Should -Be 1
        @([regex]::Matches($text, '-CellColor \$nameFree')).Count | Should -Be 1
        (Get-Command Write-UagVCenterLookupReport).Definition | Should -Match '-CellColor \$nameFree'
    }
}

Describe 'The typed answer stays green (B)' {
    BeforeAll {
        $script:Events = [System.Collections.Generic.List[string]]::new()
        function Show([string]$Text) { return ($Text -replace "$([char]27)\[([0-9;]*)m", '<$1>') }
        # The host: its foreground color, read and set through the one function, and the raw writes.
        function Test-UiEntryColorHost { return $script:HostOk }
        function Switch-UiHostForeground {
            param([object]$Color, [switch]$Reset)
            if ($Reset) { $script:Events.Add('RESET'); if ($script:ResetFails) { throw 'STUB: no reset' }; $script:HostColor = 'default'; return }
            $script:Events.Add("SET $Color")
            if ($script:SetFails -contains [string]$Color) { throw "STUB: the host refuses $Color" }
            $before = $script:HostColor
            $script:HostColor = $Color
            return $before
        }
        function Write-UiConsoleRaw { param([string]$Text) $script:Events.Add('RAW ' + (Show $Text)); if ($script:RawFails) { throw 'STUB: the console cannot be written' } }
        function Write-Host { param([object]$Object, [switch]$NoNewline) $script:Events.Add('HOST ' + (Show ([string]$Object)) + $(if ($NoNewline) { ' -NoNewline' })) }
        function Read-Host {
            param([switch]$AsSecureString)
            $script:Events.Add("READ$(if ($AsSecureString) { ' secure' })")
            switch ($script:ReadMode) {
                'ended' { return $null }
                'throw' { throw 'STUB: the pipeline was stopped' }
                default { if ($AsSecureString) { return (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) }; return $script:Answer }
            }
        }
        function Reset-Keyboard {
            $script:Events.Clear(); $script:HostOk = $true; $script:HostColor = [ConsoleColor]::Gray
            $script:SetFails = @(); $script:ResetFails = $false; $script:RawFails = $false; $script:ReadMode = 'line'; $script:Answer = 'abc'
            $script:UiLog = $null; $script:UiLogHold = 0
        }
        $script:PromptOn = 'HOST   <1;35>Q: <0><92> -NoNewline'
    }
    BeforeEach { Set-Colors $true; Reset-Keyboard }
    AfterAll { Set-Colors $false; $script:UiLog = $null; $script:UiLogHold = 0 }
    It 'an answer: the prompt as before, the green past the host, the read, the color of the host back, the resets' {
        $a = Read-UiInput -Prompt 'Q'
        $a | Should -BeExactly 'abc'
        $script:UiInputEnded | Should -BeFalse
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET Gray', 'RAW <0>', 'HOST <0> -NoNewline')
        $script:HostColor | Should -Be ([ConsoleColor]::Gray)
    }
    It 'a password: the asterisks green the same way, the SecureString returned' {
        $s = Read-UiInput -Prompt 'Q' -AsSecureString
        $s | Should -BeOfType [securestring]
        $s.Length | Should -Be 14
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ secure', 'SET Gray', 'RAW <0>', 'HOST <0> -NoNewline')
    }
    It 'an input which ends: the same restore, the flag set, an empty answer (a password: nothing)' {
        $script:ReadMode = 'ended'
        Read-UiInput -Prompt 'Q' | Should -BeExactly ''
        $script:UiInputEnded | Should -BeTrue
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET Gray', 'RAW <0>', 'HOST <0> -NoNewline')
        Reset-Keyboard
        $script:ReadMode = 'ended'
        Read-UiInput -Prompt 'Q' -AsSecureString | Should -BeNullOrEmpty
        $script:UiInputEnded | Should -BeTrue
        $script:Events[-3] | Should -Be 'SET Gray'
    }
    It 'a read which throws (Ctrl+C, a NonInteractive host): the error goes on, the color of the host is back first' {
        $script:ReadMode = 'throw'
        { Read-UiInput -Prompt 'Q' } | Should -Throw '*the pipeline was stopped*'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET Gray', 'RAW <0>', 'HOST <0> -NoNewline')
        $script:UiLogHold | Should -Be 0 -Because 'the hold of the console log is let go too'
    }
    It 'the unknown color of the host (-1 on macOS and Linux) is set back as it was, which keeps the background; a reset only when this fails' {
        $script:HostColor = [Enum]::ToObject([ConsoleColor], -1)
        $null = Read-UiInput -Prompt 'Q'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET -1', 'RAW <0>', 'HOST <0> -NoNewline')
        $script:HostColor | Should -Be ([Enum]::ToObject([ConsoleColor], -1))
        Reset-Keyboard
        $script:HostColor = [Enum]::ToObject([ConsoleColor], -1); $script:SetFails = @('-1')
        $null = Read-UiInput -Prompt 'Q'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET -1', 'RESET', 'RAW <0>', 'HOST <0> -NoNewline')
    }
    It 'a color which cannot be set back falls back to the reset, and a reset which fails stops nothing' {
        $script:SetFails = @('Gray')
        $null = Read-UiInput -Prompt 'Q'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET Gray', 'RESET', 'RAW <0>', 'HOST <0> -NoNewline')
        Reset-Keyboard
        $script:SetFails = @('Gray'); $script:ResetFails = $true
        Read-UiInput -Prompt 'Q' | Should -BeExactly 'abc'
        $script:Events[-1] | Should -Be 'HOST <0> -NoNewline'
    }
    It 'a host which refuses the green: nothing to set back; the raw green and its reset still written' {
        $script:SetFails = @('Green')
        Read-UiInput -Prompt 'Q' | Should -BeExactly 'abc'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'RAW <0>', 'HOST <0> -NoNewline')
    }
    It 'a console which cannot be written: the answer arrives, the color of the host is set back, no raw reset is tried' {
        $script:RawFails = $true
        Read-UiInput -Prompt 'Q' | Should -BeExactly 'abc'
        @($script:Events) | Should -Be @($script:PromptOn, 'SET Green', 'RAW <92>', 'READ', 'SET Gray', 'HOST <0> -NoNewline')
    }
    It 'the colors off: no call to the host color, no raw write, the prompt of 0.11.4' {
        Set-Colors $false
        Read-UiInput -Prompt 'Q' | Should -BeExactly 'abc'
        @($script:Events) | Should -Be @('HOST   Q:  -NoNewline', 'READ')
        Reset-Keyboard
        $env:OMNISSA_UI_COLOR = '1'; Initialize-UiStyle -Off
        $null = Read-UiInput -Prompt 'Q' -AsSecureString
        @($script:Events) | Should -Be @('HOST   Q:  -NoNewline', 'READ secure')
    }
    It 'another host, a redirected output or input: the prompt of 0.11.4 with its colors, nothing past the host' {
        $script:HostOk = $false
        $null = Read-UiInput -Prompt 'Q'
        @($script:Events) | Should -Be @($script:PromptOn, 'READ', 'HOST <0> -NoNewline')
    }
    It 'the console log keeps the question and its answer as before, without a code' {
        $file = Join-Path $script:Work 'prompt.log'
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        try {
            $script:Answer = 'yes'
            $null = Read-UiInput -Prompt "Type 'yes' to continue" -LogOnly @('yes')
            $script:Answer = 'something typed ahead'
            $null = Read-UiInput -Prompt 'Continue? (yes/no)' -LogOnly @('yes', 'no')
            $null = Read-UiInput -Prompt 'Password' -AsSecureString
        } finally { Close-UiConsoleLog }
        $logged = @([IO.File]::ReadAllLines($file) | Select-Object -Skip 1)
        $logged | Should -Be @("  Type 'yes' to continue: yes", '  Continue? (yes/no): (not logged: not an answer to this question)', '  Password: (hidden)')
        @($script:Events | Where-Object { $_ -eq 'SET Green' }).Count | Should -Be 3 -Because 'the green was set for each of the three'
        @([IO.File]::ReadAllBytes($file) | Where-Object { $_ -eq 27 }).Count | Should -Be 0
    }
}

Describe 'Which questions take the green (B)' {
    It 'every keyboard read of the authored parts is the Read-Host of Read-UiInput; the stand-in and the lifted region keep their own' {
        $text = [IO.File]::ReadAllText($script:Script)
        $a = $text.IndexOf("`n# region Lifted"); $b = $text.IndexOf("`n# endregion Lifted")
        $a | Should -BeGreaterThan 0; $b | Should -BeGreaterThan $a
        $authored = $text.Substring(0, $a) + $text.Substring($b)
        $reads = @($authored -split "`n" | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\bRead-Host\b' } | ForEach-Object { $_.Trim() })
        $reads | Should -Be @('$secure = Read-Host -AsSecureString', '$line = Read-Host', 'function Read-Host {', '$answer = Microsoft.PowerShell.Utility\Read-Host @PSBoundParameters')
        $authored | Should -Not -Match '\[Console\]::ReadKey|\[Console\]::ReadLine|\$Host\.UI\.ReadLine' -Because 'no other reader of the keyboard'
        # The lifted region asks twice with Read-Host (the browser path when none is found, the Enter of the Safari login).
        @([regex]::Matches($text.Substring($a, $b - $a), '(?m)^[^#\n]*\bRead-Host\b')).Count | Should -Be 2
    }
    It 'the questions of the script go through Read-UiInput: yes or no, the lists, the paths, the credentials, the confirmation phrase, the timed question' {
        foreach ($f in 'Read-UiYesNo', 'Read-UiChoice', 'Read-UiCredential') { (Get-Command $f).Definition | Should -Match '\bRead-UiInput\b' -Because $f }
        (Get-Command Read-UagPlacementAnswers).Definition | Should -Match '\bRead-UiChoice\b'
        (Get-Command Test-UagSignInAgain).Definition | Should -Match '\bRead-UiYesNo\b' -Because 'the timed question waits for the first key, then reads its answer through Read-UiYesNo'
        $code = @((Get-Command Wait-UagAnswerKey).Definition -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
        $code | Should -Not -Match 'Read-Host|ReadKey|Read-UiInput' -Because 'the wait for the first key reads no key'
        $code | Should -Match 'Test-UagKeyWaiting'
        $text = [IO.File]::ReadAllText($script:Script)
        @([regex]::Matches($text, [regex]::Escape('Read-UiInput -Prompt "Type ''$phrase'' to continue (anything else cancels)" -LogOnly @($phrase)'))).Count | Should -Be 2 -Because 'the confirmation phrase of an apply and of a resume'
    }
    It 'the green is set past the host only on the console host with a console for its output and its input' {
        (Get-Command Test-UiEntryColorHost).Definition | Should -Match "'ConsoleHost'"
        (Get-Command Test-UiEntryColorHost).Definition | Should -Match 'IsOutputRedirected'
        (Get-Command Test-UiEntryColorHost).Definition | Should -Match 'IsInputRedirected'
        $expected = ([string]$Host.Name -eq 'ConsoleHost') -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected -and
                    [bool]$Host.UI.SupportsVirtualTerminal -and ([string]$PSStyle.OutputRendering -ne 'PlainText')
        Test-UiEntryColorHost | Should -Be $expected
    }
    It 'no green past a host which writes no escape sequence: PlainText rendering (NO_COLOR in pwsh) or a console without virtual terminal processing' {
        $ok = @{ Name = 'ConsoleHost'; OutRedirected = $false; InRedirected = $false; Vt = $true; Rendering = 'Host' }
        Test-UiEntryColorHost -Facts $ok | Should -BeTrue
        Test-UiEntryColorHost -Facts (@{} + $ok + @{}) | Should -BeTrue
        $plain = $ok.Clone(); $plain.Rendering = 'PlainText'
        Test-UiEntryColorHost -Facts $plain | Should -BeFalse -Because 'PowerShell strips the codes of every Write-Host: the answer alone would be green'
        $noVt = $ok.Clone(); $noVt.Vt = $false
        Test-UiEntryColorHost -Facts $noVt | Should -BeFalse -Because 'the escape sequences would print as text'
        $ansi = $ok.Clone(); $ansi.Rendering = 'Ansi'
        Test-UiEntryColorHost -Facts $ansi | Should -BeTrue
        foreach ($k in 'OutRedirected', 'InRedirected') { $r = $ok.Clone(); $r[$k] = $true; Test-UiEntryColorHost -Facts $r | Should -BeFalse -Because $k }
        $other = $ok.Clone(); $other.Name = 'Visual Studio Code Host'
        Test-UiEntryColorHost -Facts $other | Should -BeFalse
    }
}

Describe 'The echo of a typed answer in a pseudo-terminal (B, Linux)' {
    BeforeAll {
        $script:PtyOk = [bool]($IsLinux -and (Get-Command script -CommandType Application -ErrorAction SilentlyContinue) -and (Get-Command bash -CommandType Application -ErrorAction SilentlyContinue))
        if ($script:PtyOk) { $script:PtyOk = [bool]((& script --version 2>&1 | Out-String) -match 'util-linux') }
        $script:Probe = Join-Path $script:Work 'probe.ps1'
        $helper = Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1'
        # The probe loads the functions of the script as the tests do, then asks one question with the colors on (or off).
        $body = @"
param([string]`$Kind = 'line', [string]`$Color = '1')
. '$($helper.Replace("'", "''"))'
. (Get-ScriptFunctionScriptBlock '$($script:Script.Replace("'", "''"))')
`$env:OMNISSA_UI_COLOR = `$Color
Initialize-UiStyle
if (`$Kind -eq 'plain') { `$PSStyle.OutputRendering = 'PlainText' }
[Console]::Out.Write('<A>')
if (`$Kind -eq 'background') { `$Host.UI.RawUI.BackgroundColor = 'DarkBlue' }
if (`$Kind -eq 'secure') { `$s = Read-UiInput -Prompt 'Q' -AsSecureString; [Console]::Out.Write('<B>'); Write-Host ('LEN=' + `$s.Length) }
else { `$x = Read-UiInput -Prompt 'Q'; [Console]::Out.Write('<B>'); Write-Host ('GOT=' + `$x) }
if (`$Kind -eq 'background') { [Console]::Out.Write('BG=' + [string]`$Host.UI.RawUI.BackgroundColor) }
"@
        [IO.File]::WriteAllText($script:Probe, $body, [Text.UTF8Encoding]::new($false))
        # One run of the probe in a pseudo-terminal: the keys 'abc' and Enter typed, the bytes of the terminal returned.
        function Invoke-Pty([string]$Kind, [string]$Color = '1') {
            $out = Join-Path $script:Work ("pty-$Kind-$Color-" + [guid]::NewGuid().ToString('n') + '.bin')
            $cmd = "printf 'abc\r' | TERM=xterm-256color script -q -c `"pwsh -NoProfile -NoLogo -File '$($script:Probe)' -Kind $Kind -Color $Color`" /dev/null > '$out'"
            & bash -c $cmd
            return [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($out))
        }
        # The part of the bytes between the question and the end of the read, and the color in effect where the echo starts.
        function Read-Echo([string]$Bytes, [string]$First) {
            $ord = [StringComparison]::Ordinal
            $a = $Bytes.IndexOf('<A>', $ord); $b = $Bytes.IndexOf('<B>', $ord)
            $seg = $Bytes.Substring($a, $b - $a)
            $q = $seg.IndexOf('Q: ', $ord)
            $rest = $seg.Substring($q)
            $i = $rest.IndexOf($First, $ord)
            $before = @([regex]::Matches($rest.Substring(0, $i), "$([char]27)\[[0-9;]*m") | ForEach-Object { $_.Value })
            $lastEcho = $rest.LastIndexOf($First, $ord)
            $after = @([regex]::Matches($rest.Substring($lastEcho), "$([char]27)\[[0-9;]*m") | ForEach-Object { $_.Value })
            return [pscustomobject]@{ Question = $seg.Substring(0, $q + 3); Segment = $rest; Before = $before; After = $after; Echoed = ($i -ge 0) }
        }
    }
    It 'the characters typed are echoed after the green, and the colors are reset after the answer' -Skip:(-not $IsLinux) {
        if (-not $script:PtyOk) { Set-ItResult -Skipped -Because 'util-linux script or bash is not here'; return }
        $r = Read-Echo (Invoke-Pty 'line') 'a'
        $r.Echoed | Should -BeTrue
        $r.Before[-1] | Should -BeExactly "$($script:E)[92m" -Because 'the last color written before the echo is the entry color (the host had put its colors back right after the prompt)'
        $r.Question.EndsWith("$($script:E)[1;35mQ: ", [StringComparison]::Ordinal) | Should -BeTrue -Because 'the question stays bold purple'
        @($r.After | Where-Object { $_ -in "$($script:E)[0m", "$($script:E)[39;49m", "$($script:E)[39m" }).Count | Should -BeGreaterThan 0 -Because 'the green ends with the answer'
    }
    It 'the asterisks of a password are echoed after the green too' -Skip:(-not $IsLinux) {
        if (-not $script:PtyOk) { Set-ItResult -Skipped -Because 'util-linux script or bash is not here'; return }
        $r = Read-Echo (Invoke-Pty 'secure') '*'
        $r.Echoed | Should -BeTrue
        $r.Before[-1] | Should -BeExactly "$($script:E)[92m"
        $r.Segment | Should -Not -Match 'abc' -Because 'a password is never echoed'
    }
    It 'PlainText rendering (what NO_COLOR makes of pwsh): no green written past the host, no code around the answer' -Skip:(-not $IsLinux) {
        if (-not $script:PtyOk) { Set-ItResult -Skipped -Because 'util-linux script or bash is not here'; return }
        $r = Read-Echo (Invoke-Pty 'plain') 'a'
        $r.Echoed | Should -BeTrue
        $r.Segment | Should -Not -Match ([regex]::Escape("$($script:E)[92m")) -Because 'the answer must not be the one green thing of a plain console'
        $r.Question | Should -Not -Match ([regex]::Escape("$($script:E)[1;35m")) -Because 'PowerShell took the codes of the prompt out'
    }
    It 'the background color of the console survives the question on Linux (the unknown foreground set back, no reset of the console)' -Skip:(-not $IsLinux) {
        if (-not $script:PtyOk) { Set-ItResult -Skipped -Because 'util-linux script or bash is not here'; return }
        $bytes = Invoke-Pty 'background'
        $bytes | Should -Match 'BG=DarkBlue' -Because 'the background set before the question is still the background after it'
    }
    It 'the colors off: no color written around the question or the echo' -Skip:(-not $IsLinux) {
        if (-not $script:PtyOk) { Set-ItResult -Skipped -Because 'util-linux script or bash is not here'; return }
        $r = Read-Echo (Invoke-Pty 'line' '0') 'a'
        $r.Echoed | Should -BeTrue
        $r.Segment | Should -Not -Match ([regex]::Escape("$($script:E)[92m"))
        $r.Question | Should -Not -Match ([regex]::Escape("$($script:E)[1;35m"))
        $r.Question.EndsWith('  Q: ', [StringComparison]::Ordinal) | Should -BeTrue
    }
}
