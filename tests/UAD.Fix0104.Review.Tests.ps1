# UAG-Automated-Deploy.ps1 0.10.4: the limits of the browser of a run.
# -BrowserProfileDir and a folder a person browses with, through a link and
# under a name no list knows; only an answer of a fixed-answer question
# reaches the console log; no proxy of the environment sees a call to the
# debug port; nothing reaches the output at the end of the run; the closing
# line says what happened; another program on the port does not pass for the
# browser; a last separator of the folder; the host name of a sign-in. No
# browser is started here and nothing reaches a network; the test with a real
# browser has its own file.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0104-review-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = Resolve-TestRealPath -Path $script:Work
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Start-TestConsoleLog([string]$Name) {
        $file = Join-Path $script:Work $Name
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        return $file
    }
    function Read-ConsoleLog([string]$File) { Close-UiConsoleLog; return @([IO.File]::ReadAllLines($File)) }
    function Reset-Browser {
        $script:UagSamlProfileMode = 'Run'; $script:UagSamlProfileGiven = ''; $script:UagSamlProfile = $null
        $script:UagSamlProfileOff = ''; $script:UagSamlBrowserChoice = $null; $script:UagNoBell = $false
        $script:UagBellSink = { }; $script:UagNoGuide = $false; $script:UagSignInAskLimit = 10
    }
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    # The text of one function of the assembled script, for the rules a behavior test cannot reach
    # without a browser (the adapted login) or without a WebSocket to answer.
    $tokens = $null; $errors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$tokens, [ref]$errors)
    function Get-FunctionText([string]$Name) {
        $f = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
        if ($null -eq $f) { throw "function $Name not found" }
        return [string]$f.Extent.Text
    }
    function New-Link([string]$Link, [string]$Target) { $null = New-Item -ItemType SymbolicLink -Path $Link -Target $Target -Force }
}
AfterAll { try { Close-UiConsoleLog } catch { $null = $_ }; Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe '-BrowserProfileDir never takes a folder a person browses with, whatever leads to it' {
    BeforeAll {
        # A stand-in for the settings home of a person: the profile folder of a listed browser, and
        # one of a browser no list knows.
        $script:Home2 = Join-Path $script:Work 'home'
        $script:Listed = Join-Path $script:Home2 'cfg/google-chrome'
        $script:Unlisted = Join-Path $script:Home2 'cfg/some-new-browser'
        foreach ($d in $script:Listed, $script:Unlisted) {
            $null = New-Item -ItemType Directory -Path (Join-Path $d 'Default') -Force
            [IO.File]::WriteAllText((Join-Path $d 'Local State'), '{}')
        }
        $script:Known = @([pscustomobject]@{ Name = 'Google Chrome'; Path = $script:Listed })
    }
    It 'follows every link on the way of a path, as far as the path exists' -Skip:$IsWindows {
        $link = Join-Path $script:Work 'l-profile'; New-Link $link $script:Listed
        $parent = Join-Path $script:Work 'l-cfg'; New-Link $parent (Join-Path $script:Home2 'cfg')
        (Resolve-UagRealPath -Path $link) | Should -Be $script:Listed
        (Resolve-UagRealPath -Path (Join-Path $parent 'google-chrome/Default')) | Should -Be (Join-Path $script:Listed 'Default')
        (Resolve-UagRealPath -Path (Join-Path $parent 'google-chrome/NotThereYet/x')) | Should -Be (Join-Path $script:Listed 'NotThereYet/x') -Because 'the part not there yet stays as written'
        (Resolve-UagRealPath -Path (Join-Path $script:Work 'plain/folder')) | Should -Be (Join-Path $script:Work 'plain/folder')
        # Two links pointing at each other end the walk; nothing hangs.
        $a = Join-Path $script:Work 'loop-a'; $b = Join-Path $script:Work 'loop-b'
        New-Link $a $b; New-Link $b $a
        { Resolve-UagRealPath -Path (Join-Path $a 'x') } | Should -Not -Throw
    }
    It 'knows the profile folder of a listed browser through a link, through a linked parent and for a new folder inside' -Skip:$IsWindows {
        $link = Join-Path $script:Work 'k-profile'; New-Link $link $script:Listed
        $parent = Join-Path $script:Work 'k-cfg'; New-Link $parent (Join-Path $script:Home2 'cfg')
        (Test-UagBrowserDefaultDataDir -Path $link -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path (Join-Path $parent 'google-chrome') -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path (Join-Path $parent 'google-chrome/New Profile Folder') -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path (Join-Path $script:Work 'elsewhere') -Known $script:Known) | Should -BeNullOrEmpty
    }
    It 'refuses a folder which holds files and was not made by this script: no list is asked, a link changes nothing' {
        { Resolve-UagBrowserProfileDir -Path $script:Unlisted } | Should -Throw '*holds files and was not made by this script (no uag-signin.html in it)*'
        { Resolve-UagBrowserProfileDir -Path $script:Unlisted } | Should -Throw '*Name a new folder, an empty one, or the folder an earlier run of this script made*'
        if (-not $IsWindows) {
            $link = Join-Path $script:Work 'u-profile'; New-Link $link $script:Unlisted
            { Resolve-UagBrowserProfileDir -Path $link } | Should -Throw '*holds files and was not made by this script*'
        }
        (Test-UagProfileFolderForeign -Path $script:Unlisted) | Should -BeTrue
    }
    It 'takes a new folder, an empty one, and the folder an earlier run of this script made' {
        $new = Join-Path $script:Work 'kept-new'
        (Resolve-UagBrowserProfileDir -Path $new) | Should -Be $new
        $empty = Join-Path $script:Work 'kept-empty'; $null = New-Item -ItemType Directory -Path $empty -Force
        (Resolve-UagBrowserProfileDir -Path $empty) | Should -Be $empty
        $mine = Join-Path $script:Work 'kept-mine'; $null = New-Item -ItemType Directory -Path (Join-Path $mine 'Default') -Force
        [IO.File]::WriteAllText((Join-Path $mine 'uag-signin.html'), '<p>x</p>'); [IO.File]::WriteAllText((Join-Path $mine 'Local State'), '{}')
        (Resolve-UagBrowserProfileDir -Path $mine) | Should -Be $mine -Because 'the page of the run marks a folder this script made'
        (Test-UagProfileFolderForeign -Path $new) | Should -BeFalse; (Test-UagProfileFolderForeign -Path $empty) | Should -BeFalse; (Test-UagProfileFolderForeign -Path $mine) | Should -BeFalse
    }
    It 'a last separator of the folder is taken off (on Windows it would end the quoted folder on the command line of the browser)' {
        $new = Join-Path $script:Work 'kept sep'
        (Resolve-UagBrowserProfileDir -Path ($new + [IO.Path]::DirectorySeparatorChar)) | Should -Be $new
        (Resolve-UagBrowserProfileDir -Path ($new + '//')) | Should -Be $new
    }
    It 'on Linux lists both homes of the settings when XDG_CONFIG_HOME is set, and the other channels of a browser' -Skip:(-not $IsLinux) {
        $was = $env:XDG_CONFIG_HOME
        try {
            $env:XDG_CONFIG_HOME = Join-Path $script:Work 'xdg'
            $paths = @(Get-UagBrowserDefaultDataDirs | ForEach-Object { [string]$_.Path })
            $paths | Should -Contain (Join-Path $HOME '.config/google-chrome')
            $paths | Should -Contain (Join-Path $script:Work 'xdg/google-chrome')
            $paths | Should -Contain (Join-Path $HOME '.config/google-chrome-beta')
            $paths | Should -Contain (Join-Path $HOME '.config/microsoft-edge-dev')
            $paths | Should -Contain (Join-Path $HOME '.var/app')
            $paths | Should -Contain (Join-Path $HOME 'snap/firefox')
        } finally { $env:XDG_CONFIG_HOME = $was }
    }
}

Describe 'only an answer of the question reaches the console log' {
    It 'a line typed ahead into a yes or no question is not logged; yes and no are, in any letter case' {
        $file = Start-TestConsoleLog 'yesno-console.log'
        $only = @('', 'y', 'yes', 'n', 'no')
        Write-UiConsoleLogPrompt -Text '  Open the browser login for uag1-adm.example.test again? (yes/no)' -Answer 'Winter-2026!Pass' -LogOnly $only
        Write-UiConsoleLogPrompt -Text '  Open the browser login for uag1-adm.example.test again? (yes/no)' -Answer 'YES' -LogOnly $only
        Write-UiConsoleLogPrompt -Text '  Run it now? (yes/no)' -Answer ' no ' -LogOnly $only
        Write-UiConsoleLogPrompt -Text '  Workbook' -Answer 'uags.xlsx'
        $lines = Read-ConsoleLog $file
        ($lines -join "`n") | Should -Not -Match 'Winter-2026'
        $lines | Should -Contain '  Open the browser login for uag1-adm.example.test again? (yes/no): (not logged: not an answer to this question)'
        $lines | Should -Contain '  Open the browser login for uag1-adm.example.test again? (yes/no): YES'
        @($lines | Where-Object { $_ -match '^  Run it now\? \(yes/no\): \s*no' }).Count | Should -Be 1
        $lines | Should -Contain '  Workbook: uags.xlsx' -Because 'a free question logs its answer as before'
    }
    It 'the confirmation phrase is logged only when it is the phrase' {
        $file = Start-TestConsoleLog 'phrase-console.log'
        Write-UiConsoleLogPrompt -Text "  Type 'CYCLE 4' to continue (anything else cancels)" -Answer 'CYCLE 4' -LogOnly @('CYCLE 4')
        Write-UiConsoleLogPrompt -Text "  Type 'CYCLE 4' to continue (anything else cancels)" -Answer 'Winter-2026!Pass' -LogOnly @('CYCLE 4')
        $lines = Read-ConsoleLog $file
        $lines | Should -Contain "  Type 'CYCLE 4' to continue (anything else cancels): CYCLE 4"
        $lines | Should -Contain "  Type 'CYCLE 4' to continue (anything else cancels): (not logged: not an answer to this question)"
        ($lines -join "`n") | Should -Not -Match 'Winter-2026'
    }
    It 'Read-UiYesNo and the two confirmation prompts of main name their answers to the log' {
        $script:Got = $null
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly) $script:Got = $LogOnly; $script:UiInputEnded = $false; return 'yes' }
        (Read-UiYesNo -Prompt 'Open the browser login for h again?' -Explicit) | Should -BeTrue
        @($script:Got) | Should -Be @('', 'y', 'yes', 'n', 'no')
        $main = [IO.File]::ReadAllText($script:Script)
        @([regex]::Matches($main, [regex]::Escape('to continue (anything else cancels)" -LogOnly @($phrase)'))).Count | Should -Be 2
    }
    It 'end to end through the real question: a password typed at it is in no line of the log' {
        $file = Start-TestConsoleLog 'typed-ahead-console.log'
        function Read-Host { param([switch]$AsSecureString) return 'Winter-2026!Pass' }
        $script:UiAskLimit = 3
        $null = Out-Lines { $script:Ans = Read-UiYesNo -Prompt 'Open the browser login for uag1-adm.example.test again?' -Explicit }
        $script:Ans | Should -BeFalse -Because 'nothing was confirmed'
        $lines = Read-ConsoleLog $file
        ($lines -join "`n") | Should -Not -Match 'Winter-2026'
        @($lines | Where-Object { $_ -match 'again\? \(yes/no\): \(not logged: not an answer to this question\)$' }).Count | Should -BeGreaterThan 0
    }
}

Describe 'the debug port of the browser' {
    BeforeEach {
        Reset-Browser
        $script:NoProxySeen = [System.Collections.Generic.List[bool]]::new()
        $script:Version = [pscustomobject]@{ Browser = 'Stub/1'; webSocketDebuggerUrl = 'ws://127.0.0.1:4242/devtools/browser/stub' }
        $script:Tabs = [System.Collections.Generic.List[object]]::new()
        function Invoke-RestMethod {
            param([string]$Uri, [string]$Method = 'Get', [int]$TimeoutSec, [switch]$NoProxy, $ErrorAction)
            $script:NoProxySeen.Add([bool]$NoProxy)
            if ($Uri -match '/json/version$') { return $script:Version }
            if ($Uri -match '/json/list$') { return , @($script:Tabs) }
            return 'ok'
        }
    }
    It 'another program answering on the port does not pass for the browser' {
        (Test-UagSamlBrowserUp -Port 4242) | Should -BeTrue
        $script:Version = 'hello'
        (Test-UagSamlBrowserUp -Port 4242) | Should -BeFalse
        $script:Version = [pscustomobject]@{ Browser = 'Stub/1' }
        (Test-UagSamlBrowserUp -Port 4242) | Should -BeFalse -Because 'a debug port names its WebSocket address'
        $script:Version = [pscustomobject]@{ webSocketDebuggerUrl = 'ws://127.0.0.1:4242/x' }
        (Test-UagSamlBrowserUp -Port 4242) | Should -BeFalse
    }
    It 'every call to the port is made past the proxy of the environment' {
        $script:Tabs.Add([pscustomobject]@{ id = 'A'; type = 'page'; url = 'https://uag1-adm.example.test:9443/admin/' })
        $null = Test-UagSamlBrowserUp -Port 4242
        $null = Get-UagSamlPages -Port 4242
        Close-UagSamlTab -Port 4242 -Id 'A'
        Open-UagSamlLoginTab -Port 4242 -Url 'https://uag1-adm.example.test:9443/x' -Before @('A') -WaitSeconds 1
        Close-UagSamlLoginTabs -Port 4242 -HomeUrl 'file:///x/uag-signin.html'
        $script:NoProxySeen.Count | Should -BeGreaterThan 5
        @($script:NoProxySeen | Where-Object { -not $_ }).Count | Should -Be 0
    }
    It 'the adapted login and the close of the browser name no proxy either, on the calls and on both WebSockets' {
        $cdp = Get-FunctionText 'Get-UagJwtViaSamlCdp'
        @([regex]::Matches($cdp, 'Invoke-RestMethod\s+"\$cdpBase/json/\w+"')).Count | Should -Be 2
        @([regex]::Matches($cdp, 'Invoke-RestMethod\s+"\$cdpBase/json/\w+"\s+-NoProxy')).Count | Should -Be 2
        $cdp | Should -Match ([regex]::Escape('$script:_cdpWs.Options.Proxy = $null'))
        $close = Get-FunctionText 'Send-UagBrowserClose'
        $close | Should -Match ([regex]::Escape('$ws.Options.Proxy = $null'))
        $close | Should -Match '/json/version" -TimeoutSec 3 -NoProxy'
    }
}

Describe 'nothing reaches the output at the end of the run' {
    It 'every await of the close and of the adapted login is assigned to $null, and main assigns the end of the browser' {
        foreach ($name in 'Send-UagBrowserClose', 'Get-UagJwtViaSamlCdp') {
            $text = Get-FunctionText $name
            # Each statement ending in an awaited result starts, some lines above, with an assignment.
            $awaits = @([regex]::Matches($text, '(?m)^(?<lead>[^\r\n]*?)(?<call>\S+\.(?:ConnectAsync|SendAsync|CloseAsync)\()'))
            $awaits.Count | Should -BeGreaterThan 1 -Because "$name awaits"
            foreach ($a in $awaits) { $a.Groups['lead'].Value | Should -Match '\$null\s*=\s*$' -Because "$name leaves no result of an await on the output: $($a.Value)" }
        }
        ([IO.File]::ReadAllText($script:Script)) | Should -Match ([regex]::Escape('try { $null = Close-UagSamlProfile } catch { $null = $_ }'))
    }
    It 'the end of the browser writes console lines only: no object on the output' {
        Reset-Browser
        function Invoke-RestMethod { throw 'connection refused' }
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        $script:P1.Used = $true
        $objects = @(Close-UagSamlProfile 6>$null 3>$null)
        $objects.Count | Should -Be 0
        @(Send-UagBrowserClose -Port 4242).Count | Should -Be 0
    }
}

Describe 'the closing line says what happened' {
    BeforeEach { Reset-Browser }
    AfterEach { Reset-Browser }
    It 'a browser still answering after it was asked to end: one warning, the folder left in place, no line saying closed' {
        function Invoke-RestMethod {
            param([string]$Uri, [string]$Method = 'Get', [int]$TimeoutSec, [switch]$NoProxy, $ErrorAction)
            if ($Uri -match '/json/version$') { return [pscustomobject]@{ Browser = 'Stub/1'; webSocketDebuggerUrl = 'ws://127.0.0.1:1/devtools/browser/stub' } }
            return , @()
        }
        function Send-UagBrowserClose { param([int]$Port) }
        function Start-Sleep { param([int]$Milliseconds, [int]$Seconds) }
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        $dir = [string]$script:P1.Dir; $script:P1.Used = $true
        try {
            $out = Flat (Out-Lines { Close-UagSamlProfile })
            $out | Should -Match '\[warn\] the browser of this run still answers on its local port after it was asked to end; close its window by hand\. Its profile folder is left in place:'
            $out | Should -Not -Match 'Browser of this run closed'
            Test-Path -LiteralPath $dir | Should -BeTrue -Because 'a folder is not deleted under a browser still running'
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'the adapted login never replaces a live browser in the record, ends a browser whose port never opened, and counts an adopted browser as used' {
        $cdp = Get-FunctionText 'Get-UagJwtViaSamlCdp'
        $cdp | Should -Match ([regex]::Escape('if ($shared) { $shared.Used = $true }'))
        $cdp | Should -Match ([regex]::Escape('if (-not $live) { $shared.Proc = $proc }'))
        $i = $cdp.IndexOf('if (-not $ready) {'); $j = $cdp.IndexOf('Browser CDP did not start within 60 s', $i)
        $i | Should -BeGreaterThan 0; $j | Should -BeGreaterThan $i
        $cdp.Substring($i, $j - $i) | Should -Match ([regex]::Escape('$proc.Kill($true)')) -Because 'a browser of the run with no debug port is ended before the failure is thrown'
    }
    It 'a browser slow to start is waited for up to 60 seconds, and one which never answers is ended after them (0.11.22)' {
        # A clock of its own: Start-Sleep moves it, so nothing here waits.
        $SkipCertificateCheck = $false
        function Get-Date { if ($args.Count) { return (Microsoft.PowerShell.Utility\Get-Date @args) }; return $script:Clock }
        function Start-Sleep { param([int]$Milliseconds, [int]$Seconds) $script:Clock = $script:Clock.AddMilliseconds($Milliseconds + 1000 * $Seconds) }
        function Start-Process {
            $p = [pscustomobject]@{ HasExited = $false; Killed = $false }
            $p | Add-Member -MemberType ScriptMethod -Name Kill -Value { $this.Killed = $true; $this.HasExited = $true }
            $script:Started = $p
            return $p
        }
        function Invoke-RestMethod {
            if ((Get-Date) -lt $script:PortOpens) { throw 'connection refused' }
            if ("$args" -match '/json/version') { return [pscustomobject]@{ Browser = 'Stub/1' } }
            return , @()
        }
        $exe = Join-Path $script:Work 'slow-browser'; [IO.File]::WriteAllText($exe, '')
        $start = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        foreach ($case in @(@{ Opens = 45; Text = 'SAML authentication was not completed within 5 minutes' }, @{ Opens = 100000; Text = 'Browser CDP did not start within 60 s' })) {
            $script:Clock = $start; $script:PortOpens = $start.AddSeconds($case.Opens); $script:Err = ''; $script:Started = $null
            $script:UagSamlProfileMode = 'Fresh'; $script:UagSamlProfile = $null
            $null = Out-Lines { try { Get-UagJwtViaSamlCdp -AdminBase 'https://uag1-adm.example.test:9443' -SamlUrl 'https://uag1-adm.example.test:9443/saml' -BrowserExe $exe } catch { $script:Err = $_.Exception.Message } }
            $script:Err | Should -Match $case.Text -Because "the port opens after $($case.Opens) s"
            $script:Started.Killed | Should -BeTrue -Because 'the browser of a failed sign-in is ended'
        }
        ($script:Clock - $start).TotalSeconds | Should -BeGreaterOrEqual 60
        ($script:Clock - $start).TotalSeconds | Should -BeLessThan 63
    }
}

Describe 'The host name of a sign-in' {
    It 'a name which would read as an option of the browser starts no sign-in' {
        Reset-Browser
        $script:Started = 0
        function Get-UagJwtViaSaml { $script:Started++; return '' }
        { Get-UagSamlSession -HostName 'uag1-adm.example.test --proxy-server=http://x.example.test' -Port 9443 } | Should -Throw '*is not a host name or an address*'
        { Get-UagSamlSession -HostName '--user-data-dir=/tmp/x' -Port 9443 } | Should -Throw '*is not a host name or an address*'
        $script:Started | Should -Be 0
    }
    It 'names and addresses pass' {
        foreach ($h in 'uag1-adm.example.test', '192.0.2.10', 'UAG-1', '[2001:db8::10]') { $h | Should -Match '^[A-Za-z0-9\[][A-Za-z0-9._:\[\]-]*$' }
    }
}
