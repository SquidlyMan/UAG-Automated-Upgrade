# UAG-Automated-Deploy.ps1 0.10.0: guided
# input. The yes or no question, the numbered list, the path question with
# its Browse window, the run as one command line, the full walk and the value
# checks of the new parameters. Read-Host and the Browse window are stubs with
# scripted answers; no window opens and nothing reaches a network. The walk
# through the real dispatch (a console injected into the script) is in
# tests/UAD.EndToEnd.Tests.ps1.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-ask-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    # The full path in the form the questions return it.
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $null = New-Item -ItemType Directory -Path (Join-Path $script:Work 'ini dir') -Force
    [IO.File]::WriteAllText((Join-Path $script:Work 'a b.ova'), 'x')
    [IO.File]::WriteAllText((Join-Path $script:Work 'uags.csv'), 'x')
    [IO.File]::WriteAllText((Join-Path $script:Work 'new.ova'), '')
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,Pair`nuag1-adm.example.test,UAG1,Prod,9443,a.ini,Y,A`nuag2-adm.example.test,UAG2,Prod,9443,b.ini,Y,B`nuag3-adm.example.test,UAG3,DR,9443,c.ini,N,`n")
    $script:Pkg = Join-Path $script:Work 'pkg'; $null = New-Item -ItemType Directory -Path $script:Pkg
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'uagdeploy.ps1'), 'param([switch]$noSSLVerify)')
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'uagdeploy.psm1'), '')
    $script:Ini = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:Ini
    # The keyboard: a queue of answers; an empty queue is the end of the input (Read-Host returns nothing).
    $script:Answers = [System.Collections.Generic.Queue[object]]::new()
    function Read-Host { param([switch]$AsSecureString) if ($script:Answers.Count -eq 0) { return $null }; return $script:Answers.Dequeue() }
    function Set-Answers { $script:Answers.Clear(); foreach ($a in $args) { $script:Answers.Enqueue($a) } }
    $script:BrowseCalls = [System.Collections.Generic.List[object]]::new()
    $script:BrowseResult = $null
    function Show-UiBrowseDialog { param($Kind, $Title, $Filter, $StartDir) $script:BrowseCalls.Add([pscustomobject]@{ Kind = $Kind; Title = $Title; Filter = $Filter; StartDir = $StartDir }); return $script:BrowseResult }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Read-UiYesNo: the yes or no question' {
    It 'takes the default on Enter and shows it as the capital letter' {
        Set-Answers ''
        $out = . { $script:r = Read-UiYesNo -Prompt 'Deploy the new UAG1 to the same placement?' -Default $true } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeTrue; $script:r | Should -BeOfType [bool]
        ($out -join '') | Should -Be '  Deploy the new UAG1 to the same placement? (Y/n): '
        Set-Answers ''
        $out = . { $script:r = Read-UiYesNo -Prompt 'Do you have the file?' } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeFalse
        ($out -join '') | Should -Be '  Do you have the file? (y/N): '
    }
    It 'reads y, yes, n, no in any letter case and asks again for anything else' {
        Set-Answers 'YES'; (Read-UiYesNo -Prompt 'q' 6>$null) | Should -BeTrue
        Set-Answers ' n '; (Read-UiYesNo -Prompt 'q' -Default $true 6>$null) | Should -BeFalse
        Set-Answers 'maybe' 'y'
        $out = . { $script:r = Read-UiYesNo -Prompt 'q' } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeTrue
        ($out -join "`n") | Should -Match 'Type y or n'
    }
    It 'does not repeat a hint the caller wrote' {
        Set-Answers ''
        $out = . { $null = Read-UiYesNo -Prompt 'Same placement? (Y/n)' -Default $true } 6>&1 | ForEach-Object { "$_" }
        ($out -join '') | Should -Be '  Same placement? (Y/n): '
    }
    It '-Explicit takes only the whole word: y and Enter are asked again' {
        Set-Answers 'y' '' 'Yes'
        $out = . { $script:r = Read-UiYesNo -Prompt "'UAG1' is still powered on after 180 s. Force a hard power-off?" -Explicit } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeTrue
        ($out -join "`n") | Should -Match 'Force a hard power-off\? \(yes/no\): '
        @($out | Where-Object { $_ -match 'whole word' }).Count | Should -Be 2
        Set-Answers 'no'; (Read-UiYesNo -Prompt 'q' -Explicit 6>$null) | Should -BeFalse
        Set-Answers 'NO'; (Read-UiYesNo -Prompt 'q' -Default $true -Explicit 6>$null) | Should -BeFalse -Because '-Default is not read with -Explicit'
    }
    It 'stops when the input ended: an error in the default form (a default is never taken for nobody), no in the explicit form' {
        Set-Answers
        { Read-UiYesNo -Prompt 'q' -Default $true 6>$null } | Should -Throw "No answer to 'q': the input ended before an answer arrived*"
        Set-Answers
        $out = . { $script:r = Read-UiYesNo -Prompt 'q' -Default $true -Explicit } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeFalse
        (Flat $out) | Should -Match 'No answer to this question \(the input ended before an answer arrived \(no console to ask at\)\); it is taken as no'
    }
    It 'never asks without end: after the ask limit the default form throws and the explicit form reads no' {
        $script:UiAskLimit = 3
        try {
            Set-Answers 'x' 'x' 'x' 'y'
            { Read-UiYesNo -Prompt 'q' 6>$null } | Should -Throw '*no usable answer after 3 attempts*'
            Set-Answers 'x' 'x' 'x' 'yes'
            (Read-UiYesNo -Prompt 'q' -Explicit 6>$null) | Should -BeFalse
        } finally { $script:UiAskLimit = 20 }
    }
}

Describe 'Read-UiChoice: the numbered list' {
    It 'prints the numbered list and returns the item itself' {
        $items = @([pscustomobject]@{ name = 'DC1'; id = 'datacenter-1' }, [pscustomobject]@{ name = 'DC2'; id = 'datacenter-2' })
        Set-Answers '2'
        $out = . { $script:r = Read-UiChoice -Title 'Datacenter' -Items $items } 6>&1 | ForEach-Object { "$_" }
        $script:r.id | Should -Be 'datacenter-2'
        $out | Should -Contain '  Datacenter'
        $out | Should -Contain '    1) DC1'
        $out | Should -Contain '    2) DC2'
        ($out -join "`n") | Should -Match 'Enter a number \(1-2\): '
    }
    It 'takes the default on Enter, shows its number in brackets, and describes the entries with -Describe' {
        $items = @('Export', 'Verify', 'Cycle')
        Set-Answers ''
        $out = . { $script:r = Read-UiChoice -Title 'Mode' -Items $items -Default 2 -Describe { param($m) "$m   ($($_.Length) letters)" } } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be 'Cycle'
        $out | Should -Contain '    3) Cycle   (5 letters)'
        ($out -join "`n") | Should -Match 'Enter a number \(1-3\) \[3\]: '
    }
    It 'asks again without a default, for a number out of range and for a text; takes the name of one entry' {
        Set-Answers '' '9' 'abc' 'verify'
        $out = . { $script:r = Read-UiChoice -Title 'Mode' -Items @('Export', 'Verify') } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be 'Verify'
        @($out | Where-Object { $_ -match 'Type a number from 1 to 2' }).Count | Should -Be 3
    }
    It 'shows a list of one entry and confirms it with Enter' {
        Set-Answers ''
        $out = . { $script:r = Read-UiChoice -Title 'Cluster' -Items @([pscustomobject]@{ name = 'C1' }) } 6>&1 | ForEach-Object { "$_" }
        $script:r.name | Should -Be 'C1'
        $out | Should -Contain '    1) C1'
        ($out -join "`n") | Should -Match 'One choice only; press Enter to take it: '
    }
    It 'offers the skip entry as 0 and returns SKIP for it' {
        Set-Answers '0'
        $out = . { $script:r = Read-UiChoice -Title 'Port group for NIC 3' -Items @('pg-a', 'pg-b') -AllowSkip -SkipLabel 'no third NIC' } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be 'SKIP'
        $out | Should -Contain '    0) no third NIC'
        ($out -join "`n") | Should -Match 'Enter a number \(0-2\): '
        Set-Answers ''
        (Read-UiChoice -Title 't' -Items @('only') -AllowSkip 6>$null) | Should -Be 'only'
    }
    It 'returns an array item whole, nothing for an empty list with one note, and throws at the end of the input' {
        Set-Answers '1'
        $r = Read-UiChoice -Title 't' -Items @(, @('a', 'b')) -Describe { param($x) $x -join '+' } 6>$null
        @($r).Count | Should -Be 2
        $out = . { $script:r = Read-UiChoice -Title 'Datastore' -Items @() } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -BeNullOrEmpty
        ($out -join "`n") | Should -Match 'Nothing to choose from for: Datastore'
        Set-Answers
        { Read-UiChoice -Title 't' -Items @('a', 'b') -Default 0 6>$null } | Should -Throw "No choice made for 't': the input ended*"
    }
    It 'wraps a long entry under its own first line and right-aligns the numbers of a long list' {
        Set-Answers '10'
        $items = 1..10 | ForEach-Object { "item $_" }
        $items[0] = ('word ' * 30).Trim()
        $out = . { $script:r = Read-UiChoice -Title 't' -Items $items } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be 'item 10'
        $out | Should -Contain '    10) item 10'
        $out | Should -Contain '     2) item 2'
        @($out | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        @($out | Where-Object { $_ -match '^\s{8}word' }).Count | Should -BeGreaterThan 0
    }
}

Describe 'Read-UiPath: the path question' {
    BeforeEach { $script:BrowseCalls.Clear(); $script:BrowseResult = $null }
    It 'returns a typed path resolved, with its surrounding quotes removed' {
        Set-Answers ('"' + (Join-Path $script:Work 'a b.ova') + '"')
        $out = . { $script:r = Read-UiPath -Prompt 'OVA file' -Kind File -MustExist } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'a b.ova')
        ($out -join '') | Should -Be '  OVA file (type ? for a Browse window): '
    }
    It 'takes the default shown in brackets on Enter and resolves a relative path' {
        Push-Location $script:Work
        try {
            Set-Answers ''
            $out = . { $script:r = Read-UiPath -Prompt 'Workbook' -Default './uags.csv' -MustExist } 6>&1 | ForEach-Object { "$_" }
            $script:r | Should -Be (Join-Path $script:Work 'uags.csv')
            ($out -join '') | Should -Match 'Workbook \[\./uags\.csv\] \(type \? for a Browse window\): '
        } finally { Pop-Location }
    }
    It 'asks again for a file not found and for a path of the wrong kind, each with one plain line' {
        Set-Answers (Join-Path $script:Work 'nope.ova') (Join-Path $script:Work 'ini dir') (Join-Path $script:Work 'uags.csv')
        $out = . { $script:r = Read-UiPath -Prompt 'File' -MustExist } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'uags.csv')
        (Flat $out) | Should -Match 'Not found: .*nope\.ova'
        (Flat $out) | Should -Match 'is a folder; a file is asked for here'
        @($out | Where-Object { $_ -match 'File \(type \? for a Browse window\): ' }).Count | Should -Be 3 -Because 'the question is asked three times'
    }
    It 'opens the Browse window on ? with the kind, the title, the filter and the folder of the default, and judges its answer' {
        $script:BrowseResult = Join-Path $script:Work 'uags.csv'
        Set-Answers '?'
        $r = Read-UiPath -Prompt 'Workbook' -Filter 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv' -Default (Join-Path $script:Work 'other.xlsx') -MustExist 6>$null
        $r | Should -Be (Join-Path $script:Work 'uags.csv')
        $script:BrowseCalls.Count | Should -Be 1
        $script:BrowseCalls[0].Kind | Should -Be 'File'; $script:BrowseCalls[0].Title | Should -Be 'Workbook'
        $script:BrowseCalls[0].Filter | Should -Be 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv'
        $script:BrowseCalls[0].StartDir | Should -Be $script:Work
        # A browsed path of the wrong kind is refused like a typed one.
        $script:BrowseCalls.Clear(); $script:BrowseResult = Join-Path $script:Work 'ini dir'
        Set-Answers '?' (Join-Path $script:Work 'uags.csv')
        $out = . { $script:r = Read-UiPath -Prompt 'Workbook' -MustExist } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'uags.csv')
        (Flat $out) | Should -Match 'is a folder; a file is asked for here'
    }
    It 'asks again when the Browse window gives nothing (closed, or no window on this machine)' {
        Set-Answers '?' (Join-Path $script:Work 'ini dir')
        $r = Read-UiPath -Prompt 'INI folder' -Kind Folder -MustExist 6>$null
        $r | Should -Be (Join-Path $script:Work 'ini dir')
        $script:BrowseCalls.Count | Should -Be 1; $script:BrowseCalls[0].Kind | Should -Be 'Folder'
    }
    It 'accepts an http(s) URL only with -AllowUrl, and never one with a user name or a password before its host' {
        Set-Answers 'https://dl.example.test/euc-unified-access-gateway-26.09.ova'
        (Read-UiPath -Prompt 'OVA' -MustExist -AllowUrl 6>$null) | Should -Be 'https://dl.example.test/euc-unified-access-gateway-26.09.ova'
        Set-Answers 'https://dl.example.test/x.ova' (Join-Path $script:Work 'a b.ova')
        $out = . { $script:r = Read-UiPath -Prompt 'OVA' -MustExist } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'a b.ova')
        (Flat $out) | Should -Match 'A URL is not accepted here'
        Set-Answers 'https://u:UrlPw1234@files.example.test/uag.ova' 'https://files.example.test/uag.ova'
        $out = . { $script:r = Read-UiPath -Prompt 'OVA' -Kind File -MustExist -AllowUrl } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be 'https://files.example.test/uag.ova'
        (Flat $out) | Should -Match 'A URL with a user name or a password before its host is not accepted here'
        (Flat $out) | Should -Not -Match 'UrlPw1234' -Because 'the refused URL is never repeated'
    }
    It 'accepts a folder still to create with -CreateOk without creating it, never below a file' {
        Set-Answers (Join-Path $script:Work 'uags.csv' 'sub') (Join-Path $script:Work 'new' 'out')
        $out = . { $script:r = Read-UiPath -Prompt 'Output folder' -Kind Folder -CreateOk } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'new' 'out')
        Test-Path -LiteralPath (Join-Path $script:Work 'new') | Should -BeFalse -Because 'a question writes nothing to disk'
        (Flat $out) | Should -Match 'no folder can be created below it'
    }
    It 'returns an empty text on Enter with -AllowEmpty, and asks again without it' {
        Set-Answers ''
        (Read-UiPath -Prompt 'OVA (Enter keeps the source of each INI)' -AllowEmpty 6>$null) | Should -Be ''
        Set-Answers '' (Join-Path $script:Work 'uags.csv')
        $out = . { $script:r = Read-UiPath -Prompt 'Workbook' -MustExist } 6>&1 | ForEach-Object { "$_" }
        $script:r | Should -Be (Join-Path $script:Work 'uags.csv')
        ($out -join "`n") | Should -Match 'A path is needed here'
    }
    It 'throws when the input ended, never taking the default' {
        Set-Answers
        { Read-UiPath -Prompt 'Workbook' -Default (Join-Path $script:Work 'uags.csv') 6>$null } | Should -Throw "No path for 'Workbook': the input ended*"
    }
    It 'takes a path with escaped spaces, as dragged into a terminal on macOS and Linux' -Skip:$IsWindows {
        Set-Answers ((Join-Path $script:Work 'a b.ova') -replace ' ', '\ ')
        (Read-UiPath -Prompt 'OVA' -MustExist 6>$null) | Should -Be (Join-Path $script:Work 'a b.ova')
        $r = Resolve-UiPathAnswer -Text ((Join-Path $script:Work 'new out') -replace ' ', '\ ') -Kind Folder -CreateOk
        $r.Ok | Should -BeTrue; $r.Path | Should -Be (Join-Path $script:Work 'new out')
    }
    It 'expands the home folder' {
        Set-Answers '~'
        (Read-UiPath -Prompt 'Folder' -Kind Folder -MustExist 6>$null) | Should -Be ([IO.Path]::TrimEndingDirectorySeparator((Resolve-Path -LiteralPath $HOME).ProviderPath))
    }
    It 'judges an answer on its own (Resolve-UiPathAnswer): the kinds, -MustExist, -CreateOk, a URL, a path outside the file system' {
        (Resolve-UiPathAnswer -Text '').Ok | Should -BeFalse
        (Resolve-UiPathAnswer -Text 'env:PATH' -MustExist).Problem | Should -Match 'outside the file system'
        (Resolve-UiPathAnswer -Text 'ftp://x.example.test/a.ova' -AllowUrl).Problem | Should -Match 'Not a usable URL'
        (Resolve-UiPathAnswer -Text 'https://files.example.test/uag.ova' -Kind File -AllowUrl).Ok | Should -BeTrue
        (Resolve-UiPathAnswer -Text 'https://files.example.test/a@b/uag.ova' -Kind File -AllowUrl).Ok | Should -BeTrue -Because 'an @ inside the path is no user information'
        $cred = Resolve-UiPathAnswer -Text 'https://user:UrlPw1234@files.example.test/uag.ova' -Kind File -AllowUrl
        $cred.Ok | Should -BeFalse; $cred.Problem | Should -Not -Match 'UrlPw1234'
        (Resolve-UiPathAnswer -Text (Join-Path $script:Work 'ini dir' '') -Kind Folder -MustExist).Path | Should -Be (Join-Path $script:Work 'ini dir')
        (Resolve-UiPathAnswer -Text (Join-Path $script:Work 'missing.txt')).Ok | Should -BeTrue -Because 'without -MustExist a missing path is the caller''s to judge'
        (Resolve-UiPathAnswer -Text (Join-Path $script:Work 'missing') -Kind File -CreateOk -MustExist).Ok | Should -BeFalse
        (Resolve-UiPathAnswer -Text (Join-Path $script:Work 'missing') -Kind Folder -CreateOk -MustExist).Ok | Should -BeTrue
        (Resolve-UiPathAnswer -Text (Join-Path $script:Work 'ini dir' '..' 'a b.ova') -MustExist).Path | Should -Be (Join-Path $script:Work 'a b.ova')
    }
}

Describe 'The Browse window: the helpers and the tools of macOS and Linux (no window opens here)' {
    BeforeAll {
        # The real dispatcher, under another name: the file-level stub of Show-UiBrowseDialog answers the path questions above.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Show-UiBrowseDialog' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text.Replace('function Show-UiBrowseDialog', 'function Show-RealBrowseDialog')))
        $script:ToolCalls = [System.Collections.Generic.List[string]]::new()
        $script:SavedDisplay = $env:DISPLAY; $script:SavedWayland = $env:WAYLAND_DISPLAY
    }
    AfterAll { $env:DISPLAY = $script:SavedDisplay; $env:WAYLAND_DISPLAY = $script:SavedWayland }
    It 'reads the filter pairs and the extensions of a Windows Forms filter' {
        $p = @(Get-UiBrowseFilterPairs -Filter 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv|All files (*.*)|*.*')
        $p.Count | Should -Be 2; $p[0].Label | Should -Be 'Workbook (*.xlsx;*.csv)'; $p[0].Patterns | Should -Be @('*.xlsx', '*.csv')
        @(Get-UiBrowseFilterPairs -Filter 'broken').Count | Should -Be 0
        @(Get-UiBrowseFilterPairs -Filter '').Count | Should -Be 0
        @(Get-UiBrowseExtensions -Filter 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv') | Should -Be @('xlsx', 'csv')
        @(Get-UiBrowseExtensions -Filter 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv|All files (*.*)|*.*').Count | Should -Be 0 -Because 'a pattern for every file means no extension list'
    }
    It 'builds the AppleScript of the macOS dialog with escaped text' {
        Get-UiBrowseAppleScript -Kind File -Title 'The "new" OVA' -Extensions @('ova') -StartDir '/Users/a b' |
            Should -Be 'POSIX path of (choose file with prompt "The \"new\" OVA" of type {"ova"} default location (POSIX file "/Users/a b"))'
        Get-UiBrowseAppleScript -Kind Folder -Title 'INI folder' | Should -Be 'POSIX path of (choose folder with prompt "INI folder")'
    }
    It 'builds the zenity arguments of the Linux dialog' {
        @(Get-UiBrowseZenityArguments -Kind File -Title 'OVA' -Filter 'OVA (*.ova)|*.ova|All files (*.*)|*.*' -StartDir '/data/ova') |
            Should -Be @('--file-selection', '--title=OVA', '--filename=/data/ova/', '--file-filter=OVA (*.ova) | *.ova', '--file-filter=All files (*.*) | *')
        @(Get-UiBrowseZenityArguments -Kind Folder -Title 'F' -Filter 'x|*.x') | Should -Be @('--file-selection', '--title=F', '--directory')
    }
    It 'macOS: runs osascript with the script text and returns the path it prints (a function stands in for the tool)' {
        function osascript { $script:ToolCalls.Add("osascript $($args -join ' | ')"); '/Users/admin/My Files/uags.xlsx' }
        $script:ToolCalls.Clear()
        # 0.10.1: a session reached over SSH gets no dialog; this test runs as if at the Mac's own keyboard.
        $sshC = $env:SSH_CONNECTION; $sshT = $env:SSH_TTY; $env:SSH_CONNECTION = ''; $env:SSH_TTY = ''
        try { Show-UiBrowseMac -Kind File -Title 'Workbook' -Filter 'Workbook (*.xlsx)|*.xlsx' -StartDir '' | Should -Be '/Users/admin/My Files/uags.xlsx' }
        finally { $env:SSH_CONNECTION = $sshC; $env:SSH_TTY = $sshT }
        $script:ToolCalls[0] | Should -Be 'osascript -e | POSIX path of (choose file with prompt "Workbook" of type {"xlsx"})'
    }
    It 'Linux: runs zenity when the session has a display, and refuses without one before any tool runs' {
        function zenity { $script:ToolCalls.Add("zenity $($args -join ' | ')"); '/data/ova/uag.ova' }
        $script:ToolCalls.Clear()
        $env:DISPLAY = ':0'; $env:WAYLAND_DISPLAY = ''
        Show-UiBrowseLinux -Kind File -Title 'OVA' -Filter 'OVA (*.ova)|*.ova' -StartDir '/data/ova' | Should -Be '/data/ova/uag.ova'
        $script:ToolCalls[0] | Should -Be 'zenity --file-selection | --title=OVA | --filename=/data/ova/ | --file-filter=OVA (*.ova) | *.ova'
        $env:DISPLAY = ''; $env:WAYLAND_DISPLAY = ''
        { Show-UiBrowseLinux -Kind File -Title 'OVA' } | Should -Throw 'this session has no desktop display'
        $script:ToolCalls.Count | Should -Be 1
    }
    It 'the dispatcher never throws: one note and nothing when no window can open, the path when one is picked (Linux)' -Skip:(-not $IsLinux) {
        function zenity { $script:ToolCalls.Add('zenity'); "$($script:Work)/" }
        $env:DISPLAY = ''; $env:WAYLAND_DISPLAY = ''
        $out = . { $script:b = Show-RealBrowseDialog -Kind File -Title 'OVA' } 6>&1 | ForEach-Object { "$_" }
        $script:b | Should -BeNullOrEmpty
        (Flat $out) | Should -Be '[note] No Browse window: this session has no desktop display. Type the path instead.'
        $env:DISPLAY = ':0'
        $out = . { $script:b = Show-RealBrowseDialog -Kind Folder -Title 'INI folder' -StartDir $script:Work } 6>&1 | ForEach-Object { "$_" }
        $script:b | Should -Be $script:Work -Because 'the trailing separator of a picked folder is removed'
        $out | Should -BeNullOrEmpty
        $out = . { $script:b = Show-RealBrowseDialog -Kind 'Disk' -Title 'x' } 6>&1 | ForEach-Object { "$_" }
        $script:b | Should -BeNullOrEmpty
        (Flat $out) | Should -Match "No Browse window: the kind 'Disk' is not File, Folder or Any"
    }
    It 'the dispatcher asks for a file first and for a folder next with -Kind Any (Linux)' -Skip:(-not $IsLinux) {
        $script:ToolCalls.Clear()
        function zenity { $script:ToolCalls.Add("$($args -join ' | ')"); if ($args -contains '--directory') { '/data/folder' } }
        $env:DISPLAY = ':0'
        $null = . { $script:b = Show-RealBrowseDialog -Kind Any -Title 'Source' } 6>&1
        $script:b | Should -Be '/data/folder'
        $script:ToolCalls.Count | Should -Be 2
        $script:ToolCalls[0] | Should -Match '--title=Source \(a file; Cancel to pick a folder instead\)'
        $script:ToolCalls[1] | Should -Match '--title=Source \(a folder\) \| --directory'
    }
    It 'the dispatcher takes the path osascript prints (macOS)' -Skip:(-not $IsMacOS) {
        function osascript { '/Users/admin/ova/' }
        $null = . { $script:b = Show-RealBrowseDialog -Kind Folder -Title 'OVA folder' } 6>&1
        $script:b | Should -Be '/Users/admin/ova'
    }
}

Describe 'Get-UagGuideCommandLine: the run as one command line' {
    It 'writes switches bare, text quoted where PowerShell needs it, lists with commas, the Intelligence table as a literal, and never a credential, a password or another table' {
        Register-Secret 'Sup3rSecretPw!'
        $p = [ordered]@{
            Mode = 'Cycle'; Workbook = '/data/my fleet/uags.xlsx'; InPlace = [switch]$true; RenameOld = $true; Apply = [switch]$false
            OldVmSuffix = '-old'; Only = @('UAG1', 'UAG 2'); ThrottleLimit = 2; IniFolder = './ini'; OvaPath = ''
            VCenterCredential = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
            RootPassword = (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force)
            IntelligenceCredentials = @{ intel = '/x/cred.json' }; Environment = $null; Note = "it's"; Leak = 'has Sup3rSecretPw! inside'
        }
        $r = Get-UagGuideCommandLine -Parameters $p
        # 0.10.1: the -IntelligenceCredentials table, names and paths, is printed as a literal.
        $r.CommandLine | Should -Be "./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook '/data/my fleet/uags.xlsx' -InPlace -RenameOld -OldVmSuffix '-old' -Only UAG1,'UAG 2' -ThrottleLimit 2 -IniFolder ./ini -IntelligenceCredentials @{ 'intel' = '/x/cred.json' } -Note 'it''s' -Leak 'has ******** inside'"
        $r.Omitted | Should -Be @('-VCenterCredential', '-RootPassword')
        $r.Note | Should -Match 'a credential, a password or a table holding one is never printed: -VCenterCredential, -RootPassword\.'
        ($r.CommandLine + $r.Note + ($r.Lines -join "`n")) | Should -Not -Match 'Sup3rSecretPw|administrator@vsphere'
        @($r.Lines | Where-Object { $_.Length -gt 76 }).Count | Should -Be 0
        (($r.Lines | ForEach-Object { $_.TrimEnd('`').Trim() }) -join ' ') | Should -Be $r.CommandLine -Because 'the wrapped lines are the same command'
        @($r.Lines)[0] | Should -Match ' `$'
        @($r.Lines)[-1] | Should -Not -Match '`$'
    }
    It 'never prints a value with a user name or a password before a host, alone or in a list, and names its parameter in the note' {
        $p = [ordered]@{ Mode = 'Deploy'; OvaPath = 'https://user:UrlPw1234@files.example.test/uag.ova'; VCenter = 'vi://administrator:VcPw9999@vc.example.test/DC1'
                         Only = @('UAG1', 'ftp://u:ListPw77@h.example.test/x'); IniFolder = './ini'; Workbook = 'https://files.example.test/a@b.csv' }
        $r = Get-UagGuideCommandLine -Parameters $p
        $r.CommandLine | Should -Be "./UAG-Automated-Deploy.ps1 -Mode Deploy -IniFolder ./ini -Workbook 'https://files.example.test/a@b.csv'"
        $r.Omitted | Should -Be @('-OvaPath', '-VCenter', '-Only')
        $r.Note | Should -Match 'A value with a user name or a password before a host counts as one \(-OvaPath, -VCenter, -Only\)\.'
        ($r.CommandLine + $r.Note + ($r.Lines -join "`n")) | Should -Not -Match 'UrlPw1234|VcPw9999|ListPw77|administrator'
    }
    It 'reads back through the PowerShell parser as the same values' {
        $p = [ordered]@{ Mode = 'Deploy'; OldVmSuffix = '-old'; Only = @('a b', "o'x", 'c', '007'); Workbook = 'C:\Users\me\My Docs\uags.xlsx'; V = '$x;y'; N = 15 }
        $r = Get-UagGuideCommandLine -Parameters $p -ScriptName 'Test-Echo'
        function Test-Echo { param($Mode, $OldVmSuffix, [string[]]$Only, $Workbook, $V, [int]$N) [pscustomobject]$PSBoundParameters }
        $back = Invoke-Expression $r.CommandLine
        $back.Mode | Should -Be 'Deploy'; $back.OldVmSuffix | Should -Be '-old'; $back.Only | Should -Be @('a b', "o'x", 'c', '007')
        $back.Workbook | Should -Be 'C:\Users\me\My Docs\uags.xlsx'; $back.V | Should -Be '$x;y'; $back.N | Should -Be 15
    }
    It 'gives one line and an empty note for a short run, and the script name alone for an empty map' {
        $r = Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export'; Workbook = './uags.xlsx' })
        $r.CommandLine | Should -Be './UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx'
        @($r.Lines) | Should -Be @('./UAG-Automated-Deploy.ps1 -Mode Export -Workbook ./uags.xlsx')
        $r.Note | Should -Be ''; @($r.Omitted).Count | Should -Be 0
        (Get-UagGuideCommandLine -Parameters ([ordered]@{})).CommandLine | Should -Be './UAG-Automated-Deploy.ps1'
        (Get-UagGuideCommandLine -Parameters @{}).Note | Should -Be ''
    }
}

Describe 'Test-UagGuide: when a guided question may be asked' {
    It 'needs a console and no -NoGuide' {
        function Test-UiInteractive { return $true }
        $script:UagNoGuide = $false; Test-UagGuide | Should -BeTrue
        $script:UagNoGuide = $true; Test-UagGuide | Should -BeFalse
        $script:UagNoGuide = $false
        function Test-UiInteractive { return $false }
        Test-UagGuide | Should -BeFalse
    }
}

Describe 'Invoke-UagGuidedWalk: the full walk with scripted answers' {
    It 'Export: the mode by Enter, the workbook typed, the default output folder, no baseline and every enabled row by Enter' {
        Set-Answers '' (Join-Path $script:Work 'fleet.csv') '' 'no' ''
        $script:w = $null
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        $script:w.Answers.Mode | Should -Be 'Export'
        $script:w.Answers.Workbook | Should -Be (Join-Path $script:Work 'fleet.csv')
        $script:w.Answers.Contains('OutputRoot') | Should -BeFalse -Because 'Enter takes the default, which the command line leaves out'
        $script:w.Answers.Contains('Only') | Should -BeFalse -Because 'Enter means every enabled row'
        $script:w.Answers.Contains('SaveBaseline') | Should -BeFalse -Because 'no at the baseline question (0.11.6)'
        @($script:w.Parameters.Keys) | Should -Be @('Mode', 'Workbook')
        $text = $o -join "`n"
        $text | Should -Match 'Keep this export as the baseline of each appliance\? \(yes/no\)' -Because 'only the whole word counts'
        $text.IndexOf('Output folder') | Should -BeLessThan $text.IndexOf('Keep this export as the baseline')
        $text.IndexOf('Keep this export as the baseline') | Should -BeLessThan $text.IndexOf('The enabled rows of the workbook')
        $text | Should -Match 'What should this run do\?'
        foreach ($m in 'Export', 'Verify', 'Import', 'Deploy', 'Cycle') { $text | Should -Match "\d\) $m\s+\S" -Because "the list has one line for $m" }
        $text | Should -Match 'The enabled rows of the workbook \(2\)'
        $text | Should -Match '1\) UAG1\s+uag1-adm\.example\.test, Prod, Pair A'
        $text | Should -Not -Match 'UAG3' -Because 'a row not enabled is not offered'
        $script:Answers.Count | Should -Be 0
        Test-Path (Join-Path $script:Work 'out') | Should -BeFalse -Because 'the walk creates nothing'
    }
    It 'Cycle in place with a rename: every question in its order, and the command line of the same run without a secret' {
        Set-Answers 'Cycle' (Join-Path $script:Work 'fleet.csv') (Join-Path $script:Work 'out2') (Join-Path $script:Pkg 'uagdeploy.ps1') (Join-Path $script:Work 'new.ova') $script:Ini '2' 'y' 'yes' '' '2'
        $script:w = $null
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        $a = $script:w.Answers
        @($a.Keys) | Should -Be @('Mode', 'Workbook', 'OutputRoot', 'UagDeployScript', 'OvaPath', 'IniFolder', 'InPlace', 'RenameOld', 'ImportAfterDeploy', 'RetireOld', 'Only')
        $a.Mode | Should -Be 'Cycle'; $a.InPlace | Should -BeTrue; $a.RenameOld | Should -BeTrue; $a.ImportAfterDeploy | Should -BeTrue; $a.RetireOld | Should -BeTrue
        $a.Only | Should -Be @('UAG2')
        $a.OvaPath | Should -Be (Join-Path $script:Work 'new.ova')
        $text = $o -join "`n"
        $at = foreach ($q in 'What should this run do?', 'Workbook listing', 'Output folder', "Omnissa's uagdeploy.ps1 (uagdeploy.psm1", 'OVA of the new appliances', 'Folder of the deployment INI',
                             'How are the appliances replaced?', 'Rename the old VMs?', 'Import the export into each new appliance', 'Print the retirement checklist', 'Rows to run') { $text.IndexOf($q) }
        $at | ForEach-Object { $_ | Should -BeGreaterThan -1 }
        ($at -join ',') | Should -Be (($at | Sort-Object) -join ',') -Because 'the questions come in their order'
        $cl = Get-UagGuideCommandLine -Parameters $script:w.Parameters
        # A path is written bare, or in single quotes when it holds a blank (a temporary folder below a user name with one).
        $path = { param([string]$leaf) "(?:'[^']*$leaf'|\S*$leaf)" }
        $cl.CommandLine | Should -Match ('^\./UAG-Automated-Deploy\.ps1 -Mode Cycle -Workbook ' + (& $path 'fleet\.csv') + ' -OutputRoot ' + (& $path 'out2') + ' -UagDeployScript ' + (& $path 'uagdeploy\.ps1') + ' -OvaPath ' + (& $path 'new\.ova') + ' -IniFolder ' + (& $path 'ini') + ' -InPlace -RenameOld -ImportAfterDeploy -RetireOld -Only UAG2$')
        $cl.Note | Should -Be ''
        $script:Answers.Count | Should -Be 0
    }
    It 'never asks for a parameter given, keeps the given ones in the command line, and names a credential in the note only' {
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        Register-Secret 'Sup3rSecretPw!'
        $given = [ordered]@{ Guide = [switch]$true; Mode = 'cycle'; Workbook = (Join-Path $script:Work 'fleet.csv'); OutputRoot = (Join-Path $script:Work 'o3'); UagDeployScript = (Join-Path $script:Pkg 'uagdeploy.ps1')
                             IniFolder = $script:Ini; InPlace = [switch]$true; RenameOld = [switch]$true; ImportAfterDeploy = [switch]$false; RetireOld = [switch]$true; Only = @('UAG1'); Credential = $cred; PackageRelease = '26.09'; ThrottleLimit = 1 }
        Set-Answers ''   # the one question left: the OVA (Enter keeps the source of each INI)
        $script:w = $null
        $o = . { $script:w = Invoke-UagGuidedWalk -Given $given } 6>&1 | ForEach-Object { "$_" }
        @($script:w.Answers.Keys).Count | Should -Be 0
        $script:Answers.Count | Should -Be 0
        ($o -join "`n") | Should -Not -Match 'What should this run do|Workbook listing|Output folder|uagdeploy\.psm1 sits|Folder of the deployment INI|How are the appliances replaced|Rename the old VMs|Import the export|retirement checklist|Rows to run'
        ($o -join "`n") | Should -Match 'OVA of the new appliances'
        $cl = Get-UagGuideCommandLine -Parameters $script:w.Parameters
        $cl.CommandLine | Should -Match '-Mode cycle .* -InPlace -RenameOld -RetireOld -Only UAG1 -PackageRelease 26\.09 -ThrottleLimit 1$'
        $cl.CommandLine | Should -Not -Match ' -Guide| -NoGuide|Credential|Sup3r|ImportAfterDeploy'
        $cl.Omitted | Should -Be @('-Credential')
        $cl.Note | Should -Match '-Credential'
    }
    It 'asks no password and no credential in any walk' {
        # Every question of the walk goes through Read-Host without -AsSecureString.
        $script:Secure = 0
        function Read-Host { param([switch]$AsSecureString) if ($AsSecureString) { $script:Secure++ }; if ($script:Answers.Count -eq 0) { return $null }; return $script:Answers.Dequeue() }
        Set-Answers 'Cycle' (Join-Path $script:Work 'fleet.csv') '' (Join-Path $script:Pkg 'uagdeploy.ps1') '' $script:Ini '2' '' '' '' ''
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        $script:Secure | Should -Be 0
        ($o -join "`n") | Should -Not -Match '(?i)password for|user name'
        @($script:w.Answers.Keys) | Should -Be @('Mode', 'Workbook', 'UagDeployScript', 'IniFolder', 'InPlace', 'RetireOld') -Because 'Enter at the Cycle questions: no rename, no import, the checklist'
    }
    It 'Import: asks for the source and tells a run folder from a folder of JSON files' {
        $run = Join-Path $script:Work 'runs' '20261117-120000-export'; $null = New-Item -ItemType Directory -Path $run -Force
        [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), '{}')
        Set-Answers '3' (Join-Path $script:Work 'fleet.csv') '' $run ''
        $script:w = $null
        $null = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1
        $script:w.Answers.Mode | Should -Be 'Import'; $script:w.Answers.FromRun | Should -Be $run; $script:w.Answers.Contains('JsonFolder') | Should -BeFalse
        Set-Answers 'Import' (Join-Path $script:Work 'fleet.csv') '' $script:Ini '1,2'
        $null = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1
        $script:w.Answers.JsonFolder | Should -Be $script:Ini; $script:w.Answers.Contains('FromRun') | Should -BeFalse
        $script:w.Answers.Contains('Only') | Should -BeFalse -Because 'every enabled row named is the run of every enabled row'
    }
    It 'side by side: no rename question; a workbook not found is asked again; the walk throws when the input ends' {
        Set-Answers '5' (Join-Path $script:Work 'nope.csv') (Join-Path $script:Work 'fleet.csv') '' (Join-Path $script:Pkg 'uagdeploy.ps1') '' $script:Ini '' 'n' 'n' 'UAG1, 2'
        $script:w = $null
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        (Flat $o) | Should -Match 'Not found: .*nope\.csv'
        ($o -join "`n") | Should -Not -Match 'Rename the old VMs'
        @($script:w.Answers.Keys) | Should -Be @('Mode', 'Workbook', 'UagDeployScript', 'IniFolder')
        Set-Answers '5'
        { $null = . { Invoke-UagGuidedWalk -Given @{} } 6>&1 } | Should -Throw '*No path for*the input ended*'
    }
    It 'Export: yes at the baseline question puts -SaveBaseline behind the output folder; a switch the baseline refuses, or -SaveBaseline given, asks nothing (0.11.6)' {
        Set-Answers 'Export' (Join-Path $script:Work 'fleet.csv') (Join-Path $script:Work 'out4') 'yes' ''
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        @($script:w.Answers.Keys) | Should -Be @('Mode', 'Workbook', 'OutputRoot', 'SaveBaseline')
        $script:w.Answers.SaveBaseline | Should -BeTrue
        $cl = Get-UagGuideCommandLine -Parameters $script:w.Parameters
        $cl.CommandLine | Should -Match "-OutputRoot (?:'[^']*out4'|\S*out4) -SaveBaseline$"
        (Flat $o) | Should -Match ([regex]::Escape("It is kept under $(Join-Path $script:Work 'baseline'), one folder per appliance"))
        $script:Answers.Count | Should -Be 0
        Set-Answers 'Export' (Join-Path $script:Work 'fleet.csv') '' 'yes' ''
        $o2 = . { $script:w = Invoke-UagGuidedWalk -Given @{ BaselineFolder = (Join-Path $script:Work 'shared base') } -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        (Flat $o2) | Should -Match ([regex]::Escape("It is kept under $(Join-Path $script:Work 'shared base'), one folder per appliance")) -Because 'the text names the folder of -BaselineFolder'
        foreach ($sw in 'NoIni', 'Redact', 'AdminUIINI', 'SaveBaseline') {
            Set-Answers ''
            $given = @{ Mode = 'Export'; Workbook = (Join-Path $script:Work 'fleet.csv'); OutputRoot = (Join-Path $script:Work 'out5'); $sw = [switch]$true }
            $o3 = . { $script:w = Invoke-UagGuidedWalk -Given $given } 6>&1 | ForEach-Object { "$_" }
            ($o3 -join "`n") | Should -Not -Match 'Keep this export as the baseline' -Because "-$sw was given"
            $script:Answers.Count | Should -Be 0
        }
    }
    It 'Export: one letter is no answer at the baseline question; Enter is asked again, and an input which ends reads no' {
        Set-Answers 'Export' (Join-Path $script:Work 'fleet.csv') '' 'y' '' 'no' ''
        $script:w = $null
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        $script:w.Answers.Contains('SaveBaseline') | Should -BeFalse
        @($o | Where-Object { $_ -match 'Type the whole word: yes or no' }).Count | Should -Be 2 -Because 'y and Enter are asked again'
        $script:Answers.Count | Should -Be 0
        # A workbook of one enabled row: no rows question follows, so the walk ends with the input.
        [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,a.ini,Y`n")
        Set-Answers 'Export' (Join-Path $script:Work 'one.csv') '' 'y'
        $script:w = $null
        $o2 = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        (Flat $o2) | Should -Match 'No answer to this question \(the input ended before an answer arrived \(no console to ask at\)\); it is taken as no'
        $script:w | Should -Not -BeNullOrEmpty
        $script:w.Answers.Contains('SaveBaseline') | Should -BeFalse -Because 'nothing was confirmed'
    }
    It 'no walk asks about the browser of the sign-ins, the way into service or a baseline outside Export (0.11.6: left out by design)' {
        Set-Answers 'Deploy' (Join-Path $script:Work 'fleet.csv') '' (Join-Path $script:Pkg 'uagdeploy.ps1') '' $script:Ini ''
        $o = . { $script:w = Invoke-UagGuidedWalk -Given @{} -DefaultOutputRoot (Join-Path $script:Work 'out') } 6>&1 | ForEach-Object { "$_" }
        ($o -join "`n") | Should -Not -Match '(?i)browser|quiesc|baseline|Put each new appliance into service'
        @($script:w.Answers.Keys) | Should -Not -Contain 'SharedBrowserProfile'
        @($script:w.Answers.Keys) | Should -Not -Contain 'SaveBaseline'
        $script:Answers.Count | Should -Be 0
    }
    It 'offers the uagdeploy.ps1 found next to the script or in the current folder as the default of its question' {
        Find-UagGuideDeployScript -Folders @($script:Work, $script:Pkg) | Should -Be (Join-Path $script:Pkg 'uagdeploy.ps1')
        Find-UagGuideDeployScript -Folders @($script:Work) | Should -Be '' -Because 'a uagdeploy.ps1 needs uagdeploy.psm1 next to it'
        Push-Location $script:Pkg
        try {
            Set-Answers ''
            $o = . { $script:p = Read-UagGuidedDeployScript } 6>&1 | ForEach-Object { "$_" }
            $script:p | Should -Be (Join-Path $script:Pkg 'uagdeploy.ps1')
            (Flat $o) | Should -Match ([regex]::Escape("[$(Join-Path $script:Pkg 'uagdeploy.ps1')]"))
        } finally { Pop-Location }
    }
}

Describe 'Read-UagGuidedRows: the rows question' {
    It 'takes numbers and names, refuses an unknown token and asks again' {
        Set-Answers 'UAG9' '2, uag1-adm.example.test'
        $script:r = $null
        $o = . { $script:r = @(Read-UagGuidedRows -Workbook (Join-Path $script:Work 'fleet.csv')) } 6>&1 | ForEach-Object { "$_" }
        (Flat $o) | Should -Match "'UAG9' is neither a number from 1 to 2 nor the Name or Fqdn"
        $script:r.Count | Should -Be 0 -Because 'both rows named is every enabled row'
        Set-Answers '1'
        $null = . { $script:r = @(Read-UagGuidedRows -Workbook (Join-Path $script:Work 'fleet.csv')) } 6>&1
        $script:r | Should -Be @('UAG1')
    }
    It 'asks nothing for one enabled row and leaves a workbook it cannot read to the run, with one note' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,a.ini,Y`n")
        Set-Answers
        $o = . { $script:r = @(Read-UagGuidedRows -Workbook (Join-Path $script:Work 'one.csv')) } 6>&1 | ForEach-Object { "$_" }
        $script:r.Count | Should -Be 0
        (Flat $o) | Should -Match 'One enabled row: the run takes UAG1\.'
        $script:r = 'x'
        $o = . { $script:r = @(Read-UagGuidedRows -Workbook (Join-Path $script:Work 'missing.csv')) } 6>&1 | ForEach-Object { "$_" }
        $script:r.Count | Should -Be 0
        (Flat $o) | Should -Match 'The rows of the workbook cannot be listed here \(Workbook not found'
    }
}

Describe 'The value checks of the 0.10.0 parameters' {
    It 'Resolve-UagOvaPath: a file resolved, a URL as typed, a URL with a password refused without printing it, another locator refused' {
        Push-Location $script:Work
        try { Resolve-UagOvaPath -Value './new.ova' | Should -Be (Join-Path $script:Work 'new.ova') } finally { Pop-Location }
        Resolve-UagOvaPath -Value 'https://files.example.test/ova/uag.ova' | Should -Be 'https://files.example.test/ova/uag.ova'
        $err = $null
        try { Resolve-UagOvaPath -Value 'https://user:UrlPw1234@files.example.test/uag.ova' } catch { $err = $_.Exception.Message }
        $err | Should -Match 'carries a user name or a password'; $err | Should -Not -Match 'UrlPw1234'
        { Resolve-UagOvaPath -Value 'vi://vc.example.test/DC/vm/x' } | Should -Throw '*a file or an http(s) URL*'
        # A locator of another scheme with a password is refused for the password first, and not repeated either.
        foreach ($bad in 'vi://adm:OtherPw99@vc.example.test/DC/vm/x', " 'HTTPS://user:OtherPw99@files.example.test/uag.ova' ") {
            $err2 = $null
            try { Resolve-UagOvaPath -Value $bad } catch { $err2 = $_.Exception.Message }
            $err2 | Should -Be $script:UagOvaUrlSecretText -Because $bad
            $err2 | Should -Not -Match 'OtherPw99'
        }
        { Resolve-UagOvaPath -Value (Join-Path $script:Work 'no.ova') } | Should -Throw '*-OvaPath: Not found:*'
    }
    It 'Resolve-UagIntelligenceCredentials: names and full paths; a missing file and a value of another kind refused; no file opened' {
        $t = Resolve-UagIntelligenceCredentials -Table @{ 'intel1' = (Join-Path $script:Work 'new.ova') }
        $t['intel1'] | Should -Be (Join-Path $script:Work 'new.ova')
        (Resolve-UagIntelligenceCredentials -Table $null).Count | Should -Be 0
        { Resolve-UagIntelligenceCredentials -Table @{ a = (Join-Path $script:Work 'gone.json') } } | Should -Throw "*-IntelligenceCredentials*a*: Not found*"
        { Resolve-UagIntelligenceCredentials -Table @{ a = 5 } } | Should -Throw '*must be the path*'
    }
    It 'Test-UagOldVmSuffix: the forms vCenter stores as written, and the reasons for the others' {
        Test-UagOldVmSuffix -Suffix '-old' | Should -Be ''
        Test-UagOldVmSuffix -Suffix '_2509' | Should -Be ''
        Test-UagOldVmSuffix -Suffix '' | Should -Match 'empty'
        Test-UagOldVmSuffix -Suffix 'a/b' | Should -Match 'slash'
        Test-UagOldVmSuffix -Suffix 'a\b' | Should -Match 'backslash'
        Test-UagOldVmSuffix -Suffix '50%' | Should -Match 'percent'
        Test-UagOldVmSuffix -Suffix "x`ny" | Should -Match 'line break'
        Test-UagOldVmSuffix -Suffix ' old' | Should -Match 'space'
        Test-UagOldVmSuffix -Suffix ('x' * 41) | Should -Match '41 characters'
    }
}

Describe 'Get-UagGuideParametersAfterDryRun: the line of the walk completed after the dry run (0.10.1)' {
    It 'adds the OVA, the vCenter as host[:port] and the Intelligence files answered inside the dry run, and never replaces a value of the walk' {
        $walkP = [ordered]@{ Mode = 'Cycle'; Workbook = '/w/uags.xlsx'; InPlace = $true }
        $ctx = @{ Answers = @{ OvaPath = '/o/uag-26.09.ova'; VCenter = 'vc.example.test'; Intelligence = @{ 'intel a' = @{ File = '/x/a.json'; Row = 'UAG1'; Name = 'Intel A' } }; Placement = @{ 'vc.example.test:443' = @{ Row = 'UAG1' } } } }
        # 0.10.1: -OvaPath only when every row took its source from the OVA answer.
        $plan = [pscustomobject]@{ Name = 'UAG1'; Prepared = [pscustomobject]@{ Fills = @([pscustomobject]@{ Section = 'General'; Key = 'source'; Origin = 'the OVA question' }) } }
        $r = Get-UagGuideParametersAfterDryRun -Parameters $walkP -Context $ctx -Plans @($plan)
        @($r.Added) | Should -Be @('-OvaPath', '-VCenter', '-IntelligenceCredentials')
        $r.Parameters['VCenter'] | Should -Be 'vc.example.test' -Because 'the port 443 is left out, as in the manifest'
        $r.PlacementAnswered | Should -BeTrue
        $cl = Get-UagGuideCommandLine -Parameters $r.Parameters -ScriptName './UAG-Automated-Deploy.ps1'
        $cl.CommandLine | Should -Be "./UAG-Automated-Deploy.ps1 -Mode Cycle -Workbook /w/uags.xlsx -InPlace -OvaPath /o/uag-26.09.ova -VCenter vc.example.test -IntelligenceCredentials @{ 'Intel A' = '/x/a.json' }" -Because 'the Intelligence table, names and paths, is printed as a literal (0.10.1)'
        @($r.StillAsked) | Should -Be @('the placement')
        $given = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy'; OvaPath = '/mine.ova' }) -Context $ctx
        $given.Parameters['OvaPath'] | Should -Be '/mine.ova'
        @($given.Added) | Should -Not -Contain '-OvaPath'
    }
    It 'turns answers which were all no into -NoIntelligence, and adds nothing without answers' {
        $ctx = @{ Answers = @{ Intelligence = @{ 'intel a' = @{ File = ''; Row = 'UAG1'; Name = 'Intel A' } } } }
        $r = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context $ctx
        @($r.Added) | Should -Be @('-NoIntelligence')
        (Get-UagGuideCommandLine -Parameters $r.Parameters -ScriptName './x.ps1').CommandLine | Should -Be './x.ps1 -Mode Deploy -NoIntelligence'
        $none = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context @{}
        @($none.Added).Count | Should -Be 0; $none.PlacementAnswered | Should -BeFalse
    }
}
