# UAG-Automated-Deploy.ps1 0.10.4: the browser of a run. One browser on one
# profile made for the run takes every SAML sign-in (the first asks for the
# password and the second factor, the later ones open as tabs and ride the
# session at the identity provider); -BrowserProfileDir keeps a folder
# between runs and never takes the profile folder of an installed browser;
# -FreshBrowserProfile is a profile per sign-in, the default since 0.10.5.
# -Browser is a name or a path, on Windows, macOS and Linux. The console rings
# when a window opens, and a sign-in nobody finished in time is asked for
# again. No browser opens in this file and nothing reaches a network: the
# debug port is a stub. The file UAD.Fix0104.RealBrowser.Tests.ps1 drives a
# real browser on loopback stand-ins where one is installed.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0104-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Reset-Browser {
        $script:UagSamlProfileMode = 'Run'; $script:UagSamlProfileGiven = ''; $script:UagSamlProfile = $null
        $script:UagSamlProfileOff = ''; $script:UagSamlBrowserChoice = $null; $script:UagNoBell = $false
        $script:UagBellSink = $null; $script:UagNoGuide = $false; $script:UagSignInAskLimit = 10
        # 0.10.6: no window to show a question ahead on, whatever console runs the suite.
        $script:UiPreviewWidth = -1; $script:UiPreviewSink = $null
    }
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe '-Browser: a name or a path, judged before the run does anything' {
    It 'takes the names in any letter case and gives them back in one spelling; a path stays as given; nothing stays nothing' {
        (Resolve-UagBrowserArgument -Browser 'chrome') | Should -BeExactly 'Chrome'
        (Resolve-UagBrowserArgument -Browser 'EDGE') | Should -BeExactly 'Edge'
        (Resolve-UagBrowserArgument -Browser ' Brave ') | Should -BeExactly 'Brave'
        foreach ($n in 'Firefox', 'Chromium', 'Vivaldi', 'Opera', 'Arc', 'Safari') { (Resolve-UagBrowserArgument -Browser $n.ToLowerInvariant()) | Should -BeExactly $n }
        (Resolve-UagBrowserArgument -Browser '') | Should -Be ''
        (Resolve-UagBrowserArgument -Browser '/opt/browsers/chrome') | Should -Be '/opt/browsers/chrome'
        (Resolve-UagBrowserArgument -Browser '"C:\Program Files\Google\Chrome\Application\chrome.exe"') | Should -Be 'C:\Program Files\Google\Chrome\Application\chrome.exe'
        (Resolve-UagBrowserArgument -Browser 'MyBrowser.app') | Should -Be 'MyBrowser.app'
    }
    It 'refuses a name it does not know, naming the names' {
        { Resolve-UagBrowserArgument -Browser 'netscape' } | Should -Throw "*-Browser 'netscape' is not a browser this script knows*Chrome, Edge, Firefox, Chromium, Safari, Brave, Vivaldi, Opera, Arc*path*"
    }
}

Describe 'The browser of the run is found once (Resolve-UagSamlBrowser)' {
    BeforeEach { Reset-Browser }
    It 'a path: the program itself; a path with nothing there is refused with the way out' {
        $exe = Join-Path $script:Work 'my-browser'; [IO.File]::WriteAllText($exe, '')
        $c = Resolve-UagSamlBrowser -Browser $exe
        $c.Exe | Should -Be $exe; $c.Safari | Should -BeFalse
        Reset-Browser
        { Resolve-UagSamlBrowser -Browser (Join-Path $script:Work 'none/chrome') } | Should -Throw '*no browser program at*'
    }
    It 'asks the discovery once per run, however many sign-ins follow' {
        $script:Probes = 0
        function Find-UagBrowserProgram { param([string]$Name) $script:Probes++; if ($Name -eq 'Brave') { return '/fake/brave' } return '' }
        (Resolve-UagSamlBrowser -Browser 'Brave').Exe | Should -Be '/fake/brave'
        (Resolve-UagSamlBrowser -Browser 'Brave').Exe | Should -Be '/fake/brave'
        (Resolve-UagSamlBrowser -Browser 'Brave').Exe | Should -Be '/fake/brave'
        $script:Probes | Should -Be 1
    }
    It 'a browser named and not installed is refused with the three ways out' {
        function Find-UagBrowserProgram { param([string]$Name) return '' }
        { Resolve-UagSamlBrowser -Browser 'Vivaldi' } | Should -Throw '*Vivaldi was not found on this computer*-Browser <path>*omit -Browser*'
    }
    It 'on Linux: the first found in the order Chrome, Edge, Chromium, Brave, Vivaldi, Opera, Firefox, from the PATH' -Skip:(-not $IsLinux) {
        $bin = Join-Path $script:Work 'bin'; $null = New-Item -ItemType Directory -Path $bin -Force
        foreach ($n in 'firefox', 'chromium') { $f = Join-Path $bin $n; [IO.File]::WriteAllText($f, "#!/bin/sh`n"); & chmod 755 $f }
        $was = $env:PATH
        try {
            $env:PATH = $bin
            (Find-UagBrowserProgram -Name 'Chromium') | Should -Be (Join-Path $bin 'chromium')
            (Find-UagBrowserProgram -Name 'Firefox') | Should -Be (Join-Path $bin 'firefox')
            (Find-UagBrowserProgram -Name 'Edge') | Should -Match '^$|microsoft-edge' -Because 'only a real install outside the PATH may answer'
            # No -Browser: Chromium comes before Firefox, which needs geckodriver.
            $found = (Resolve-UagSamlBrowser -Browser '').Exe
            if (-not (Test-Path '/usr/bin/google-chrome') -and -not (Test-Path '/usr/bin/microsoft-edge')) { $found | Should -Be (Join-Path $bin 'chromium') }
            else { $found | Should -Not -BeNullOrEmpty }
        } finally { $env:PATH = $was }
    }
    It 'says once when the browser found cannot share a profile (Firefox, Safari), and nothing with -FreshBrowserProfile' {
        $exe = Join-Path $script:Work 'firefox'; [IO.File]::WriteAllText($exe, '')
        $out = Out-Lines { $null = Resolve-UagSamlBrowser -Browser $exe; $null = Resolve-UagSamlBrowser -Browser $exe }
        ([regex]::Matches((($out -join ' ') -replace '\s+', ' '), 'Firefox is driven through WebDriver')).Count | Should -Be 1
        Reset-Browser; $script:UagSamlProfileMode = 'Fresh'
        (Out-Lines { $null = Resolve-UagSamlBrowser -Browser $exe }) -join ' ' | Should -Not -Match 'WebDriver'
    }
}

Describe '-BrowserProfileDir never names the profile a person browses with' {
    BeforeAll {
        $script:Own = Join-Path $script:Work 'config/google-chrome'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Own 'Default') -Force
        $script:Known = @([pscustomobject]@{ Name = 'Google Chrome'; Path = $script:Own })
    }
    It 'knows the folder itself and every folder inside it, and no folder which only starts alike' {
        (Test-UagBrowserDefaultDataDir -Path $script:Own -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path ($script:Own + [IO.Path]::DirectorySeparatorChar) -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path (Join-Path $script:Own 'Default') -Known $script:Known) | Should -Be 'Google Chrome'
        (Test-UagBrowserDefaultDataDir -Path ($script:Own + '-for-uag') -Known $script:Known) | Should -Be ''
        (Test-UagBrowserDefaultDataDir -Path (Join-Path $script:Work 'elsewhere') -Known $script:Known) | Should -Be ''
    }
    It 'lists the profile folders of the browsers of this platform, each with its browser' {
        $dirs = @(Get-UagBrowserDefaultDataDirs)
        $dirs.Count | Should -BeGreaterThan 5
        @($dirs | Where-Object { $_.Name -eq 'Google Chrome' }).Count | Should -BeGreaterThan 0
        @($dirs | Where-Object { $_.Name -eq 'Microsoft Edge' }).Count | Should -BeGreaterThan 0
        @($dirs | Where-Object { -not [IO.Path]::IsPathRooted([string]$_.Path) }).Count | Should -Be 0
    }
    It 'refuses the profile folder of an installed browser with the reason and an example, a file too; takes a folder of its own' {
        $chrome = [string](@(Get-UagBrowserDefaultDataDirs) | Where-Object { $_.Name -eq 'Google Chrome' } | Select-Object -First 1).Path
        { Resolve-UagBrowserProfileDir -Path $chrome } | Should -Throw '*is the profile folder of Google Chrome on this computer*never drives the profile a person browses with*browser-profile*'
        { Resolve-UagBrowserProfileDir -Path (Join-Path $chrome 'Default') } | Should -Throw '*profile folder of Google Chrome*'
        { Resolve-UagBrowserProfileDir -Path ((Join-Path $script:Work 'p') + '" --remote-debugging-address=0.0.0.0 "') } | Should -Throw '*double quote or a control character*' -Because 'the folder travels on the command line of the browser'
        $file = Join-Path $script:Work 'a-file'; [IO.File]::WriteAllText($file, '')
        { Resolve-UagBrowserProfileDir -Path $file } | Should -Throw '*is a file*'
        $mine = Join-Path $script:Work 'kept-profile'
        (Resolve-UagBrowserProfileDir -Path $mine) | Should -Be $mine
        Test-Path -LiteralPath $mine | Should -BeFalse -Because 'the folder is made at the first sign-in, not when the parameter is judged'
    }
}

Describe 'The profile of the run: made at the first sign-in, ended with the run' {
    BeforeEach { Reset-Browser }
    AfterEach { $null = Out-Lines { Close-UagSamlProfile }; Reset-Browser }
    It 'the default: one temporary folder for the current user alone, the page of the run in it, a port of its own; the same for every sign-in' {
        $out = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin; $script:P2 = Get-UagSamlProfileForLogin }
        $p = $script:P1
        [object]::ReferenceEquals($p, $script:P2) | Should -BeTrue -Because 'every sign-in of a run gets the one profile'
        $flat = ($out -join ' ') -replace '\s+', ' '
        ([regex]::Matches($flat, 'Browser of this run: one window for every sign-in, on a temporary profile of its own \(never a profile of this computer\)')).Count | Should -Be 1 -Because 'said once, at the first sign-in'
        $p.Mode | Should -Be 'Run'; $p.Kept | Should -BeFalse
        (Split-Path -Leaf $p.Dir) | Should -Match '^uag-saml-run-[0-9a-f]{32}$'
        ([IO.Path]::GetFullPath((Split-Path -Parent $p.Dir)).TrimEnd('/', '\')) | Should -Be ([IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/', '\'))
        Test-Path -LiteralPath (Join-Path $p.Dir 'uag-signin.html') -PathType Leaf | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $p.Dir 'uag-signin.html') -Raw) | Should -Match 'Leave it open'
        $p.HomeUrl | Should -Match '^file:///.*uag-signin\.html$'
        [int]$p.Port | Should -BeGreaterThan 1023
        $p.Logins | Should -Be 0
        if (-not $IsWindows) { ((Get-Item -LiteralPath $p.Dir).UnixFileMode -band ([IO.UnixFileMode]'GroupRead, GroupWrite, GroupExecute, OtherRead, OtherWrite, OtherExecute')) | Should -Be ([IO.UnixFileMode]::None) }
    }
    It 'the end of the run deletes the temporary folder and forgets the profile; a second end does nothing' {
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        $dir = [string]$script:P1.Dir
        $script:P1.Used = $true     # a sign-in started the browser
        $out = Out-Lines { Close-UagSamlProfile }
        Test-Path -LiteralPath $dir | Should -BeFalse
        $script:UagSamlProfile | Should -BeNullOrEmpty
        (($out -join ' ') -replace '\s+', ' ') | Should -Match 'Browser of this run closed; its temporary profile is deleted'
        @(Out-Lines { Close-UagSamlProfile }).Count | Should -Be 0
        # A profile no sign-in ever started a browser on: the folder goes, and nothing is said of a browser.
        $null = Out-Lines { $script:P2 = Get-UagSamlProfileForLogin }
        $dir2 = [string]$script:P2.Dir
        @(Out-Lines { Close-UagSamlProfile }).Count | Should -Be 0 -Because 'no browser was closed'
        Test-Path -LiteralPath $dir2 | Should -BeFalse
    }
    It '-FreshBrowserProfile: no profile of the run at all' {
        $script:UagSamlProfileMode = 'Fresh'
        (Get-UagSamlProfileForLogin) | Should -BeNullOrEmpty
        $script:UagSamlProfile | Should -BeNullOrEmpty
    }
    It '-BrowserProfileDir: the folder is made at the first sign-in, used as it is, and kept at the end' {
        $kept = Join-Path $script:Work 'kept-one'
        $script:UagSamlProfileMode = 'Kept'; $script:UagSamlProfileGiven = $kept
        $out = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        $script:P1.Dir | Should -Be $kept; $script:P1.Kept | Should -BeTrue
        Test-Path -LiteralPath $kept -PathType Container | Should -BeTrue
        (($out -join ' ') -replace '\s+', ' ') | Should -Match 'kept after the run'
        [IO.File]::WriteAllText((Join-Path $kept 'Cookies'), 'stand-in for what the browser keeps')
        $script:P1.Used = $true     # a sign-in started the browser
        $end = Out-Lines { Close-UagSamlProfile }
        Test-Path -LiteralPath (Join-Path $kept 'Cookies') | Should -BeTrue
        (($end -join ' ') -replace '\s+', ' ') | Should -Match 'its profile folder is kept'
    }
    It 'a run which cannot make a restricted folder says so once and signs in with a profile per sign-in' {
        function New-UagSamlProfile { throw 'no folder restricted to the current user for the browser profile of the run: chmod refused' }
        $out = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin; $script:P2 = Get-UagSamlProfileForLogin }
        $script:P1 | Should -BeNullOrEmpty; $script:P2 | Should -BeNullOrEmpty
        ([regex]::Matches((($out -join ' ') -replace '\s+', ' '), '\[warn\] no browser profile for the whole run')).Count | Should -Be 1
    }
    It 'deletes the temporary profiles runs left behind half a day ago, and no newer one' {
        $old = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        $new = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $old, $new -Force
        (Get-Item -LiteralPath $old).LastWriteTime = (Get-Date).AddHours(-13)
        try {
            Remove-UagStaleSamlProfile
            Test-Path -LiteralPath $old | Should -BeFalse
            Test-Path -LiteralPath $new | Should -BeTrue
        } finally { Remove-Item -LiteralPath $old, $new -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'A profile folder records the port of its browser' {
    BeforeEach {
        Reset-Browser
        $script:Up = @{}       # port -> the page list a browser on it would give
        function Invoke-RestMethod {
            param([string]$Uri, [string]$Method = 'Get', [int]$TimeoutSec, $ErrorAction)
            if ($Uri -match '^http://127\.0\.0\.1:(\d+)/json/(version|list)$') {
                $port = [int]$Matches[1]
                if (-not $script:Up.ContainsKey($port)) { throw 'connection refused' }
                if ($Matches[2] -eq 'version') { return [pscustomobject]@{ Browser = 'Stub/1'; webSocketDebuggerUrl = 'ws://127.0.0.1:1/devtools/browser/stub' } }
                return , @($script:Up[$port])
            }
            throw "unexpected $Uri"
        }
    }
    AfterEach { $null = Out-Lines { Close-UagSamlProfile }; Reset-Browser }
    It 'the temporary profile writes its port next to the page of the run' {
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        (Get-UagSamlProfilePort -Dir $script:P1.Dir) | Should -Be ([int]$script:P1.Port)
        (Get-UagSamlProfilePort -Dir (Join-Path $script:Work 'no-such-folder')) | Should -Be 0
    }
    It 'the sweep leaves an old folder whose browser still answers with the page of this folder, and deletes one whose browser is gone' {
        $alive = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        $dead = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        $other = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $alive, $dead, $other -Force
        [IO.File]::WriteAllText((Join-Path $alive 'uag-signin.port'), '41001')
        [IO.File]::WriteAllText((Join-Path $dead 'uag-signin.port'), '41002')
        [IO.File]::WriteAllText((Join-Path $other 'uag-signin.port'), '41003')
        $script:Up[41001] = @([pscustomobject]@{ id = 'H'; type = 'page'; url = [uri]::new((Join-Path $alive 'uag-signin.html')).AbsoluteUri })
        # A browser answers on the port of the third folder, yet it is not the browser of this folder.
        $script:Up[41003] = @([pscustomobject]@{ id = 'X'; type = 'page'; url = 'https://elsewhere.example.test/' })
        foreach ($d in $alive, $dead, $other) { (Get-Item -LiteralPath $d).LastWriteTime = (Get-Date).AddHours(-13) }
        try {
            Remove-UagStaleSamlProfile
            Test-Path -LiteralPath $alive | Should -BeTrue -Because 'a run longer than half a day still uses its profile'
            Test-Path -LiteralPath $dead | Should -BeFalse
            Test-Path -LiteralPath $other | Should -BeFalse
        } finally { Remove-Item -LiteralPath $alive, $dead, $other -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'a profile folder gone in the middle of a run is made anew, restricted, with one note; a folder whose browser still answers is kept' {
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        $first = [string]$script:P1.Dir
        Remove-Item -LiteralPath $first -Recurse -Force
        $out = Out-Lines { $script:P2 = Get-UagSamlProfileForLogin }
        (($out -join ' ') -replace '\s+', ' ') | Should -Match '\[note\] the profile folder of the browser of this run is gone; a new one is made'
        [string]$script:P2.Dir | Should -Not -Be $first
        Test-Path -LiteralPath $first | Should -BeFalse -Because 'nothing is started on the name of the folder which went'
        Test-Path -LiteralPath (Join-Path $script:P2.Dir 'uag-signin.html') -PathType Leaf | Should -BeTrue
        if (-not $IsWindows) { ((Get-Item -LiteralPath $script:P2.Dir).UnixFileMode -band ([IO.UnixFileMode]'GroupRead, GroupWrite, GroupExecute, OtherRead, OtherWrite, OtherExecute')) | Should -Be ([IO.UnixFileMode]::None) }
        # The page of the run deleted while the browser of the folder still answers: the profile stays.
        Remove-Item -LiteralPath (Join-Path $script:P2.Dir 'uag-signin.html') -Force
        $script:Up[[int]$script:P2.Port] = @([pscustomobject]@{ id = 'H'; type = 'page'; url = 'about:blank' })
        $out = Out-Lines { $script:P3 = Get-UagSamlProfileForLogin }
        [object]::ReferenceEquals($script:P3, $script:P2) | Should -BeTrue
        @($out).Count | Should -Be 0
    }
    It 'a kept folder whose browser is still open keeps the port of this browser; one with no browser gets a new port' {
        $kept = Join-Path $script:Work 'kept-adopt'; $null = New-Item -ItemType Directory -Path $kept -Force
        [IO.File]::WriteAllText((Join-Path $kept 'uag-signin.port'), '41010')
        $script:Up[41010] = @([pscustomobject]@{ id = 'H'; type = 'page'; url = [uri]::new((Join-Path $kept 'uag-signin.html')).AbsoluteUri })
        $script:UagSamlProfileMode = 'Kept'; $script:UagSamlProfileGiven = $kept
        $null = Out-Lines { $script:P1 = Get-UagSamlProfileForLogin }
        [int]$script:P1.Port | Should -Be 41010
        $script:UagSamlProfile = $null; $script:Up.Clear()
        $null = Out-Lines { $script:P2 = Get-UagSamlProfileForLogin }
        [int]$script:P2.Port | Should -Not -Be 41010
        (Get-UagSamlProfilePort -Dir $kept) | Should -Be ([int]$script:P2.Port)
        $script:UagSamlProfile = $null
    }
}

Describe 'The tabs of the run''s browser, through its debug port (a stub here)' {
    BeforeEach {
        Reset-Browser
        $script:Tabs = [System.Collections.Generic.List[object]]::new()
        $script:Http = [System.Collections.Generic.List[string]]::new()
        $script:NextId = 100
        function Invoke-RestMethod {
            param([string]$Uri, [string]$Method = 'Get', [int]$TimeoutSec, $ErrorAction)
            $script:Http.Add("$Method $Uri")
            # As the cmdlet does: a JSON list comes back as ONE object, not as its items.
            if ($Uri -match '/json/list$') { return , @($script:Tabs) }
            if ($Uri -match '/json/close/(.+)$') { $id = $Matches[1]; $t = $script:Tabs | Where-Object { $_.id -eq $id } | Select-Object -First 1; if ($t) { $null = $script:Tabs.Remove($t) }; return 'Target is closing' }
            if ($Uri -match '/json/new\?(.+)$') { $u = [uri]::UnescapeDataString($Matches[1]); $t = [pscustomobject]@{ id = "T$($script:NextId)"; type = 'page'; url = $u }; $script:NextId++; $script:Tabs.Add($t); return $t }
            if ($Uri -match '/json/version$') { return [pscustomobject]@{ Browser = 'Stub/1'; webSocketDebuggerUrl = 'ws://127.0.0.1:1/devtools/browser/stub' } }
            throw "unexpected $Uri"
        }
        function Tab([string]$Id, [string]$Url, [string]$Type = 'page') { $script:Tabs.Add([pscustomobject]@{ id = $Id; type = $Type; url = $Url }) }
    }
    It 'before a sign-in the open tabs are named and none is closed, a tab on the admin interface of this appliance included (0.10.5)' {
        Tab 'H' 'file:///tmp/uag-saml-run-x/uag-signin.html'
        Tab 'A' 'https://uag1-adm.example.test:9443/admin/index.html'
        Tab 'B' 'https://vcenter.example.test/ui/'
        Tab 'S' 'chrome-extension://x/worker.js' 'service_worker'
        $open = @(Get-UagSamlOpenTabIds -Port 4242)
        $open | Should -Be @('H', 'A', 'B') -Because 'the pages, not the workers'
        @($script:Tabs | ForEach-Object id) | Should -Be @('H', 'A', 'B', 'S')
        @($script:Http | Where-Object { $_ -like '*json/close*' }).Count | Should -Be 0
        (Get-Command Close-UagSamlStaleTabs -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty -Because 'nothing of the operator is closed before a login any more'
    }
    It 'a second start which handed its address over needs nothing; one which did not gets its tab through the port' {
        Tab 'H' 'file:///tmp/uag-saml-run-x/uag-signin.html'
        Tab 'N' 'https://idp.example.test/login'
        Open-UagSamlLoginTab -Port 4242 -Url 'https://uag1-adm.example.test:9443/saml2/authenticate?registrationId=admin' -Before @('H') -WaitSeconds 1
        @($script:Http | Where-Object { $_ -like 'Put *' }).Count | Should -Be 0
        $null = $script:Tabs.Remove(($script:Tabs | Where-Object id -eq 'N'))
        Open-UagSamlLoginTab -Port 4242 -Url 'https://uag1-adm.example.test:9443/saml2/authenticate?registrationId=admin' -Before @('H') -WaitSeconds 1
        @($script:Http | Where-Object { $_ -like 'Put *' }).Count | Should -Be 1
        ($script:Tabs | Select-Object -Last 1).url | Should -Be 'https://uag1-adm.example.test:9443/saml2/authenticate?registrationId=admin' -Because 'the address reaches the browser whole, its query included'
    }
    It 'after a sign-in: the tabs this sign-in opened are closed, the page of the run stays, and so does every tab open before it (0.10.5)' {
        $homeUrl = 'file:///tmp/uag-saml-run-x/uag-signin.html'
        Tab 'H' $homeUrl; Tab 'V' 'https://vcenter.example.test/ui/'; Tab 'A' 'https://uag1-adm.example.test:9443/admin/index.html'; Tab 'L' 'https://idp.example.test/login'
        # H and V were open before the sign-in; A and L are the sign-in's own.
        Close-UagSamlLoginTabs -Port 4242 -HomeUrl $homeUrl -Before @('H', 'V')
        @($script:Tabs | ForEach-Object id) | Should -Be @('H', 'V') -Because 'a tab the operator opened in this window is left alone'
        # The first sign-in of a run: nothing was open before it.
        $script:Tabs.Clear(); Tab 'H' $homeUrl; Tab 'A' 'https://uag1-adm.example.test:9443/admin/index.html'
        Close-UagSamlLoginTabs -Port 4242 -HomeUrl $homeUrl
        @($script:Tabs | ForEach-Object id) | Should -Be @('H')
    }
    It 'the page of the run somebody closed is opened again before the others are closed: the last tab is never closed' {
        $homeUrl = 'file:///tmp/uag-saml-run-x/uag-signin.html'
        Tab 'A' 'https://uag1-adm.example.test:9443/admin/index.html'
        Close-UagSamlLoginTabs -Port 4242 -HomeUrl $homeUrl
        $script:Tabs.Count | Should -Be 1
        $script:Tabs[0].url | Should -Be $homeUrl
        $put = [array]::IndexOf(@($script:Http), ($script:Http | Where-Object { $_ -like 'Put *' } | Select-Object -First 1))
        $close = [array]::IndexOf(@($script:Http), ($script:Http | Where-Object { $_ -like '*json/close/A' } | Select-Object -First 1))
        $put | Should -BeLessThan $close
    }
    It 'a browser which does not answer is no error: no tab, nothing closed, not up' {
        function Invoke-RestMethod { throw 'connection refused' }
        (Test-UagSamlBrowserUp -Port 4242) | Should -BeFalse
        @(Get-UagSamlPages -Port 4242).Count | Should -Be 0
        { Close-UagSamlLoginTabs -Port 4242 -HomeUrl 'file:///x/uag-signin.html' } | Should -Not -Throw
        { Open-UagSamlLoginTab -Port 4242 -Url 'https://x.example.test' -WaitSeconds 1 } | Should -Not -Throw
    }
}

Describe 'The bell when a window opens' {
    BeforeEach { Reset-Browser; $script:Rang = 0; $script:UagBellSink = { $script:Rang++ }; $script:Interactive = $true }
    AfterEach { $script:Interactive = $true }
    It 'sends no bell character into output which goes to a file or a pipe' {
        $script:UagBellSink = $null
        if ([Console]::IsOutputRedirected) { (Invoke-UagSignInBell) | Should -BeFalse }
        else { Set-ItResult -Skipped -Because 'the output of this test run is a console' }
    }
    It 'the wait for the first key of an answer returns at once where the console has no key buffer to ask' {
        if (-not [Console]::IsInputRedirected) { Set-ItResult -Skipped -Because 'the input of this test run is a keyboard'; return }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Wait-UagAnswerKey
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 2
    }
    It 'rings on a console, not with -NoBell, and never with nobody at a console' {
        (Invoke-UagSignInBell) | Should -BeTrue; $script:Rang | Should -Be 1
        $script:UagNoBell = $true
        (Invoke-UagSignInBell) | Should -BeFalse; $script:Rang | Should -Be 1
        $script:UagNoBell = $false; $script:Interactive = $false
        (Invoke-UagSignInBell) | Should -BeFalse; $script:Rang | Should -Be 1
    }
}

Describe 'A sign-in nobody finished in time is asked for again' {
    BeforeEach {
        Reset-Browser; $script:Interactive = $true; $script:UagBellSink = { }
        $script:Asked = [System.Collections.Generic.List[string]]::new(); $script:Answer = $true
        function Read-UiYesNo { param([string]$Prompt, [bool]$Default, [switch]$Explicit) $script:Asked.Add("$Prompt|explicit=$([bool]$Explicit)"); return $script:Answer }
        $script:Timeout = 'SAML authentication was not completed within 5 minutes. Complete the login in the browser window before the timer expires.'
    }
    AfterEach { $script:Interactive = $true }
    It 'asks only after a sign-in which ran out of time, with the whole word, and takes the answer' {
        $null = Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }
        $script:R | Should -BeTrue
        $script:Asked | Should -Be @('Open the browser login for uag1-adm.example.test again?|explicit=True')
        $script:Answer = $false
        $null = Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }
        $script:R | Should -BeFalse
        $script:Asked.Clear()
        (Test-UagSignInAgain -Message 'Cannot connect to uag1-adm.example.test on port 9443.' -HostName 'uag1-adm.example.test') | Should -BeFalse
        $script:Asked.Count | Should -Be 0 -Because 'an appliance not reachable is no question'
    }
    It 'on a keyboard the line before the question says what to type and waits for the first key; with no key buffer the row just waits' {
        $script:Waited = 0; $script:WaitLimit = -1; $script:UagSignInAnswerMinutes = 10
        function Wait-UagAnswerKey { param([int]$HookSeconds, [int]$BellSeconds, [int]$TimeoutSeconds, [string]$Preview) $script:Waited++; $script:WaitLimit = $TimeoutSeconds; return $true }
        function Test-UagConsoleKeys { return $true }
        $text = ((Out-Lines { $null = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }) -join ' ') -replace '\s+', ' '
        $text | Should -Match 'Type yes to open it again, or no, then press Enter \(the question shows at the first key\)'
        $text | Should -Match 'still judged, and the bell rings every minute\.'
        $script:Waited | Should -Be 1
        $script:UagNoBell = $true
        $text = ((Out-Lines { $null = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }) -join ' ') -replace '\s+', ' '
        $text | Should -Match 'still judged\.'
        $text | Should -Not -Match 'bell'
        $script:UagNoBell = $false
        function Test-UagConsoleKeys { return $false }
        $text = ((Out-Lines { $null = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }) -join ' ') -replace '\s+', ' '
        $text | Should -Match 'this row waits for the answer below'
        $text | Should -Not -Match 'first key'
        $script:Waited | Should -Be 2 -Because 'with no key buffer nothing waits for a key'
        $script:Asked.Count | Should -Be 3
    }
    It 'the question waits -SignInAnswerMinutes for its first key, then the failure stands; 0 waits with no limit (0.10.5)' {
        $script:WaitLimit = -1; $script:Key = $false
        function Wait-UagAnswerKey { param([int]$HookSeconds, [int]$BellSeconds, [int]$TimeoutSeconds, [string]$Preview) $script:WaitLimit = $TimeoutSeconds; return $script:Key }
        function Test-UagConsoleKeys { return $true }
        $script:UagSignInAnswerMinutes = 10
        $text = ((Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }) -join ' ') -replace '\s+', ' '
        $script:R | Should -BeFalse -Because 'nobody pressed a key in time'
        $script:WaitLimit | Should -Be 600
        $script:Asked.Count | Should -Be 0 -Because 'the question is not read after its time'
        $text | Should -Match 'With no key within 10 minute\(s\) the sign-in is not opened again and its failure stands \(-SignInAnswerMinutes; 0 waits with no limit\)'
        $text | Should -Match '\[note\] no answer within 10 minute\(s\): the browser login for uag1-adm\.example\.test is not opened again'
        # A key in time: the question is read as before.
        $script:Key = $true
        $null = Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }
        $script:R | Should -BeTrue; $script:Asked.Count | Should -Be 1
        # No limit: the wait is told so, and the line names no time.
        $script:UagSignInAnswerMinutes = 0
        $text = ((Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' }) -join ' ') -replace '\s+', ' '
        $script:WaitLimit | Should -Be 0
        $text | Should -Not -Match 'With no key within'
        $script:UagSignInAnswerMinutes = 10
    }
    It 'asks nothing with -NoGuide, with nobody at a console, and past the limit of openings' {
        $script:UagNoGuide = $true
        (Test-UagSignInAgain -Message $script:Timeout -HostName 'h.example.test') | Should -BeFalse
        $script:UagNoGuide = $false; $script:Interactive = $false
        (Test-UagSignInAgain -Message $script:Timeout -HostName 'h.example.test') | Should -BeFalse
        $script:Interactive = $true
        (Test-UagSignInAgain -Message $script:Timeout -HostName 'h.example.test' -Attempt 10) | Should -BeFalse
        $script:Asked.Count | Should -Be 0
    }
    It 'Get-UagSamlSession opens the login again after a yes and hands back the session; the bell rings before every window' {
        $script:Rang = 0; $script:UagBellSink = { $script:Rang++ }
        $script:Opened = 0
        function Get-UagJwtViaSaml { $script:Opened++; if ($script:Opened -eq 1) { throw $script:Timeout }; $script:_cookieAuthHdrs = @{ Cookie = 'JSESSIONID=sess-two; XSRF-TOKEN=xsrf-two'; 'X-XSRF-TOKEN' = 'xsrf-two' }; return '' }
        $null = Out-Lines { $script:S = Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 }
        $script:Opened | Should -Be 2
        $script:S.Kind | Should -Be 'Cookie'
        $script:S.Headers['Cookie'] | Should -Match 'JSESSIONID=sess-two'
        $script:Asked.Count | Should -Be 1
        $script:Rang | Should -BeGreaterOrEqual 2 -Because 'once before each window (and once at the question)'
    }
    It 'after a no the failure is the one of before, for the row to carry; any other failure is thrown at once' {
        $script:Answer = $false; $script:Opened = 0
        function Get-UagJwtViaSaml { $script:Opened++; throw $script:Timeout }
        { $null = Out-Lines { Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 } } | Should -Throw '*was not completed within 5 minutes*'
        $script:Opened | Should -Be 1
        $script:Asked.Clear(); $script:Opened = 0
        function Get-UagJwtViaSaml { $script:Opened++; throw "Cannot connect to 'uag1-adm.example.test' on port 9443." }
        { $null = Out-Lines { Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 } } | Should -Throw '*Cannot connect*'
        $script:Opened | Should -Be 1; $script:Asked.Count | Should -Be 0
    }
}

Describe 'The parameters of the run and of a resume' {
    It 'the resume takes the browser, its profile and the bell back, the two kinds of profile as one group' {
        $by = @{}; foreach ($e in $script:UagResumeParameters) { $by[[string]$e.N] = $e }
        foreach ($n in 'Browser', 'BrowserProfileDir', 'SharedBrowserProfile', 'FreshBrowserProfile', 'NoBell', 'SignInAnswerMinutes') { $by.ContainsKey($n) | Should -BeTrue -Because "$n is recorded and comes back" }
        $by['SharedBrowserProfile'].Group | Should -Be 'BrowserProfile'
        $by['BrowserProfileDir'].Group | Should -Be 'BrowserProfile'
        $by['FreshBrowserProfile'].Group | Should -Be 'BrowserProfile'
        $recorded = [pscustomobject]@{ Browser = 'Edge'; BrowserProfileDir = '/kept/profile'; FreshBrowserProfile = $false; NoBell = $true }
        $back = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded $recorded -Bound @() -Current @{})
        @($back | ForEach-Object { [string]$_.Name }) | Should -Contain 'Browser'
        @($back | ForEach-Object { [string]$_.Name }) | Should -Contain 'BrowserProfileDir'
        @($back | ForEach-Object { [string]$_.Name }) | Should -Contain 'NoBell'
        # A resume giving the other kind of profile does not get the recorded kind back with it.
        $other = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded $recorded -Bound @('FreshBrowserProfile') -Current @{})
        @($other | ForEach-Object { [string]$_.Name }) | Should -Not -Contain 'BrowserProfileDir'
    }
    It 'the script refuses a browser it does not know, both kinds of profile at once, and a browser''s own profile folder, before any work' {
        $csv = Join-Path $script:Work 'fleet.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag1-adm.example.test,UAG1,Prod,9443,,Y,SAML`n")
        # No web cmdlet may answer in this child: a refusal comes before any request, and a mistake here must not send one.
        $noNet = "function global:Invoke-WebRequest { throw 'no network in a test' }`nfunction global:Invoke-RestMethod { throw 'no network in a test' }"
        $base = "-Mode Verify -Workbook '$csv' -OutputRoot '$(Join-Path $script:Work 'out')' -NoGuide -ThrottleLimit 1"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $noNet -Arguments "$base -Browser netscape"
        $r.ExitCode | Should -Not -Be 0
        ($r.Output -replace '\s+', ' ') | Should -Match "-Browser 'netscape' is not a browser this script knows"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $noNet -Arguments "$base -FreshBrowserProfile -BrowserProfileDir '$(Join-Path $script:Work 'p')'"
        ($r.Output -replace '\s+', ' ') | Should -Match '-FreshBrowserProfile excludes -SharedBrowserProfile and -BrowserProfileDir'
        $chrome = [string](@(Get-UagBrowserDefaultDataDirs) | Where-Object { $_.Name -eq 'Google Chrome' } | Select-Object -First 1).Path
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $noNet -Arguments "$base -BrowserProfileDir '$chrome'"
        ($r.Output -replace '\s+', ' ') | Should -Match 'is the profile folder of Google Chrome on this computer'
        Test-Path -LiteralPath (Join-Path $script:Work 'out') | Should -BeFalse -Because 'nothing was started'
    }
    It 'the help names the four parameters and says what the run''s browser is' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help'
        $flat = ($r.Output -replace '\x1b\[[0-9;]*m', '') -replace '\s+', ' '
        foreach ($p in '-Browser <name>', '-SharedBrowserProfile', '-BrowserProfileDir <folder>', '-FreshBrowserProfile', '-NoBell', '-SignInAnswerMinutes <n>') { $flat | Should -Match ([regex]::Escape($p)) }
        $flat | Should -Match 'By default every sign-in opens a browser of its own on a new, empty profile'
        $flat | Should -Match 'With -SharedBrowserProfile the sign-ins of a run share one browser on a temporary profile made for the run \(never a profile of this computer\)'
        $flat | Should -Match 'It is opt-in since 0\.10\.5'
        $flat | Should -Match 'Brave, Vivaldi, Opera, Arc, Safari'
    }
}
