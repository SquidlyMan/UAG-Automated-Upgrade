# UAG-Automated-Deploy.ps1 0.10.4: the browser of a run, with a real browser.
# The unit tests of UAD.Fix0104.Browser.Tests.ps1 stub the debug port; this
# file starts Chrome (or Chromium) on a virtual display and signs in to two
# stand-in appliances through a stand-in identity provider, all three on
# loopback addresses (tests/fixtures/samlstub/saml_stub.py). It proves what
# no stub can: a second start on the run's profile hands its address over to
# the browser already open, the second sign-in rides the session of the
# first, the tabs of a sign-in are closed and the window stays, and the end
# of the run closes the browser and deletes the profile.
#
# Nothing here is a UAG, an identity provider or any system outside this
# computer. The tests run only on Linux with Chrome or Chromium, Xvfb,
# python3 and openssl installed; anywhere else every test is skipped.
BeforeDiscovery {
    $script:CanRun = $false
    if ($IsLinux) {
        $need = @('Xvfb', 'python3', 'openssl')
        $have = @($need | Where-Object { Get-Command -Name $_ -CommandType Application -ErrorAction SilentlyContinue })
        $chrome = @('google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser') | Where-Object { Get-Command -Name $_ -CommandType Application -ErrorAction SilentlyContinue } | Select-Object -First 1
        $script:CanRun = [bool]($have.Count -eq $need.Count -and $chrome)
    }
}

Describe 'The browser of a run with a real browser on loopback stand-ins' -Skip:(-not $script:CanRun) {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
        $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
        . (Get-ScriptFunctionScriptBlock $script:Script)
        $script:ScriptPath = $script:Script
        Initialize-UiStyle
        function Test-UiInteractive { return $true }
        # The three loopback addresses never go through a proxy of the machine (.NET reads no
        # address range from NO_PROXY, so each address is named), set before the first web call.
        $script:NoProxyWas = $env:NO_PROXY; $script:NoProxyLowerWas = $env:no_proxy
        $env:NO_PROXY = '127.0.0.1,127.0.0.2,127.0.0.3' + $(if ($env:NO_PROXY) { ',' + $env:NO_PROXY }); $env:no_proxy = $env:NO_PROXY
        $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0104-real-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:Work -Force
        function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
        function Reset-Browser {
            $script:UagSamlProfileMode = 'Run'; $script:UagSamlProfileGiven = ''; $script:UagSamlProfile = $null
            $script:UagSamlProfileOff = ''; $script:UagSamlBrowserChoice = $null; $script:UagNoBell = $false
            $script:UagBellSink = { }; $script:UagNoGuide = $false
        }
        function Get-FreePort([string]$Address) {
            $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse($Address), 0)
            try { $l.Start(); return [int]$l.LocalEndpoint.Port } finally { $l.Stop() }
        }
        function Get-Counts { return (Invoke-RestMethod "https://127.0.0.3:$($script:PortI)/counts" -SkipCertificateCheck -NoProxy -TimeoutSec 5) }
        function Set-IdpPersist([bool]$On) { $null = Invoke-RestMethod "https://127.0.0.3:$($script:PortI)/mode?persist=$([int]$On)" -SkipCertificateCheck -NoProxy -TimeoutSec 5 }
        # 0.11.16: the host names of the cookies in the cookie file of a profile folder at rest (the
        # browser closed), read with python3's sqlite3 from a copy. Chrome keeps the file at
        # Default/Cookies on Linux, at Default/Network/Cookies elsewhere.
        function Get-CookieFileHosts([string]$ProfileDir) {
            $file = @('Default/Network/Cookies', 'Default/Cookies' | ForEach-Object { Join-Path $ProfileDir $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) | Select-Object -First 1
            if (-not $file) { throw "no cookie file in $ProfileDir" }
            $copy = Join-Path $script:Work 'cookies-at-rest.sqlite'
            Copy-Item -LiteralPath $file -Destination $copy -Force
            try { return @(& python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); print("\n".join(sorted({r[0].lstrip(".") for r in c.execute("select host_key from cookies")})))' $copy | Where-Object { $_ }) }
            finally { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
        }

        # A virtual display for the browser window.
        $n = 90; while (Test-Path "/tmp/.X11-unix/X$n") { $n++ }
        $script:Xvfb = Start-Process -FilePath 'Xvfb' -ArgumentList @(":$n", '-screen', '0', '1280x800x24', '-nolisten', 'tcp') -PassThru -RedirectStandardOutput (Join-Path $script:Work 'xvfb.out') -RedirectStandardError (Join-Path $script:Work 'xvfb.err')
        $script:DisplayWas = $env:DISPLAY; $env:DISPLAY = ":$n"
        for ($i = 0; $i -lt 40 -and -not (Test-Path "/tmp/.X11-unix/X$n"); $i++) { Start-Sleep -Milliseconds 100 }

        # The browser as -Browser takes it: a path. The wrapper keeps the browser off the network (no
        # background calls, no proxy, and no host reached but the three
        # loopback addresses of the stand-ins: every other name and address fails at once), and gives up its sandbox only for
        # root, whom the browser refuses to start for with one.
        $chrome = (@('google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser') | ForEach-Object { Get-Command -Name $_ -CommandType Application -ErrorAction SilentlyContinue } | Select-Object -First 1).Source
        $script:Wrapper = Join-Path $script:Work 'browser-under-test'
        [IO.File]::WriteAllText($script:Wrapper, "#!/bin/sh`nsandbox=''`n[ `"`$(id -u)`" = 0 ] && sandbox='--no-sandbox'`nexec '$chrome' `$sandbox --disable-background-networking --disable-component-update --disable-sync --no-default-browser-check --no-proxy-server --host-resolver-rules='MAP * ~NOTFOUND , EXCLUDE 127.0.0.1 , EXCLUDE 127.0.0.2 , EXCLUDE 127.0.0.3' `"`$@`"`n")
        & chmod 755 $script:Wrapper

        # The certificate of the stand-ins: made here, for this run, in the work folder.
        $cert = Join-Path $script:Work 'cert.pem'; $key = Join-Path $script:Work 'key.pem'
        & openssl req -x509 -newkey rsa:2048 -nodes -keyout $key -out $cert -days 1 -subj '/CN=loopback-stand-in' 2>$null | Out-Null
        $script:PortA = Get-FreePort '127.0.0.1'; $script:PortB = Get-FreePort '127.0.0.2'; $script:PortI = Get-FreePort '127.0.0.3'
        $script:Stub = Start-Process -FilePath 'python3' -ArgumentList @((Get-FixturePath 'samlstub/saml_stub.py'), $cert, $key, $script:PortA, $script:PortB, $script:PortI) -PassThru `
            -RedirectStandardOutput (Join-Path $script:Work 'stub.out') -RedirectStandardError (Join-Path $script:Work 'stub.err')
        $up = $false
        for ($i = 0; $i -lt 50 -and -not $up; $i++) { try { $null = Get-Counts; $up = $true } catch { Start-Sleep -Milliseconds 200 } }
        if (-not $up) { throw "the stand-in server did not start: $(Get-Content (Join-Path $script:Work 'stub.err') -Raw)" }
        Reset-Browser
    }
    AfterAll {
        try { $null = Out-Lines { Close-UagSamlProfile } } catch { $null = $_ }
        # Read through Get-Variable: a BeforeAll which failed early has set none of these, and under
        # strict mode a plain read would end this block before anything is stopped.
        $was = { param([string]$n) return (Get-Variable -Scope Script -Name $n -ValueOnly -ErrorAction SilentlyContinue) }
        foreach ($p in @((& $was 'Stub'), (& $was 'Xvfb'))) { if ($p) { try { if (-not $p.HasExited) { $p.Kill($true) } } catch { $null = $_ } } }
        if (Get-Variable -Scope Script -Name DisplayWas -ErrorAction SilentlyContinue) { $env:DISPLAY = (& $was 'DisplayWas') }
        if (Get-Variable -Scope Script -Name NoProxyWas -ErrorAction SilentlyContinue) { $env:NO_PROXY = (& $was 'NoProxyWas'); $env:no_proxy = (& $was 'NoProxyLowerWas') }
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'the first sign-in starts the browser of the run on its temporary profile and asks the identity provider for a sign-in' {
        $null = Out-Lines { $script:S1 = Get-UagSamlSession -HostName '127.0.0.1' -Port $script:PortA -Browser $script:Wrapper -SkipCertificateCheck }
        $script:S1.Kind | Should -Be 'Cookie'
        $script:S1.Headers['Cookie'] | Should -Match 'JSESSIONID=[0-9a-f]{16}'
        $script:S1.Headers['X-XSRF-TOKEN'] | Should -Match '^[0-9a-f]{16}$'
        $c = Get-Counts
        $c.interactive | Should -Be 1; $c.silent | Should -Be 0
        $p = $script:UagSamlProfile
        $p | Should -Not -BeNullOrEmpty
        $p.Used | Should -BeTrue; $p.Logins | Should -Be 1
        (Test-UagSamlBrowserUp -Port $p.Port) | Should -BeTrue -Because 'the browser stays open for the next sign-in'
        (Split-Path -Leaf $p.Dir) | Should -Match '^uag-saml-run-'
    }
    It 'the tab of the sign-in is closed and the page of the run stays, so the window stays' {
        $pages = @(Get-UagSamlPages -Port $script:UagSamlProfile.Port)
        $pages.Count | Should -Be 1
        [string]$pages[0].url | Should -Match 'uag-signin\.html$'
    }
    It 'the second sign-in opens in the same browser and rides the session: the identity provider asks for nothing' {
        $proc = $script:UagSamlProfile.Proc
        $null = Out-Lines { $script:S2 = Get-UagSamlSession -HostName '127.0.0.2' -Port $script:PortB -Browser $script:Wrapper -SkipCertificateCheck }
        $script:S2.Kind | Should -Be 'Cookie'
        $script:S2.Headers['Cookie'] | Should -Match 'JSESSIONID=[0-9a-f]{16}'
        $script:S2.Headers['Cookie'] | Should -Not -Be $script:S1.Headers['Cookie'] -Because 'each appliance has a session of its own'
        $script:S2.Headers['Cookie'] | Should -Not -Match 'IDPSESSION' -Because 'the cookie of the identity provider never leaves the browser'
        $c = Get-Counts
        $c.interactive | Should -Be 1 -Because 'no second sign-in at the identity provider'
        $c.silent | Should -Be 1
        [object]::ReferenceEquals($script:UagSamlProfile.Proc, $proc) | Should -BeTrue -Because 'the browser of the first sign-in is the browser of the run'
        $script:UagSamlProfile.Logins | Should -Be 2
        @(Get-UagSamlPages -Port $script:UagSamlProfile.Port).Count | Should -Be 1
    }
    It 'a third sign-in to the first appliance again works the same way (a session dropped mid-run is opened again)' {
        $null = Out-Lines { $script:S3 = Get-UagSamlSession -HostName '127.0.0.1' -Port $script:PortA -Browser $script:Wrapper -SkipCertificateCheck }
        $script:S3.Kind | Should -Be 'Cookie'
        $c = Get-Counts
        $c.interactive | Should -Be 1; $c.silent | Should -Be 2
    }
    It 'a tab somebody opened in the window of the run is left alone by a sign-in, one on the admin interface of the appliance included (0.10.5)' {
        $port = [int]$script:UagSamlProfile.Port
        # Two tabs of the operator: any page, and the admin interface of the appliance about to be signed in to.
        $mine = Invoke-RestMethod -Method Put "http://127.0.0.1:$port/json/new?$([uri]::EscapeDataString('about:blank'))" -NoProxy -TimeoutSec 5
        $admin = Invoke-RestMethod -Method Put "http://127.0.0.1:$port/json/new?$([uri]::EscapeDataString("https://127.0.0.2:$($script:PortB)/admin/index.html"))" -NoProxy -TimeoutSec 5
        Start-Sleep -Milliseconds 800
        $null = Out-Lines { $script:S4 = Get-UagSamlSession -HostName '127.0.0.2' -Port $script:PortB -Browser $script:Wrapper -SkipCertificateCheck }
        $script:S4.Kind | Should -Be 'Cookie' -Because 'the tab open before the sign-in was not taken for its admin page'
        $ids = @(Get-UagSamlPages -Port $port | ForEach-Object { [string]$_.id })
        $ids | Should -Contain ([string]$mine.id) -Because 'a tab of the operator is not closed'
        $ids | Should -Contain ([string]$admin.id)
        $ids.Count | Should -Be 3 -Because 'the page of the run, the two tabs of the operator, and nothing of the sign-in'
        (Get-Counts).interactive | Should -Be 1
    }
    It 'the end of the run closes the browser and deletes its profile' {
        $p = $script:UagSamlProfile; $dir = [string]$p.Dir; $port = [int]$p.Port
        Test-Path -LiteralPath $dir | Should -BeTrue
        $out = Out-Lines { Close-UagSamlProfile }
        (Test-UagSamlBrowserUp -Port $port) | Should -BeFalse
        Test-Path -LiteralPath $dir | Should -BeFalse
        (($out -join ' ') -replace '\s+', ' ') | Should -Match 'Browser of this run closed; its temporary profile is deleted'
        # Nothing but console lines comes out of the end. An object on the
        # output (the result of an await) would end the finally of a run being stopped.
        ($out -join ' ') | Should -Not -Match 'VoidTaskResult'
    }
    It '-FreshBrowserProfile: every sign-in is a browser of its own and a sign-in of its own, and no browser is left open' {
        Reset-Browser; $script:UagSamlProfileMode = 'Fresh'
        $before = Get-Counts
        $null = Out-Lines { $script:F1 = Get-UagSamlSession -HostName '127.0.0.1' -Port $script:PortA -Browser $script:Wrapper -SkipCertificateCheck }
        $null = Out-Lines { $script:F2 = Get-UagSamlSession -HostName '127.0.0.2' -Port $script:PortB -Browser $script:Wrapper -SkipCertificateCheck }
        $script:F1.Kind | Should -Be 'Cookie'; $script:F2.Kind | Should -Be 'Cookie'
        $after = Get-Counts
        ($after.interactive - $before.interactive) | Should -Be 2
        ($after.silent - $before.silent) | Should -Be 0
        $script:UagSamlProfile | Should -BeNullOrEmpty
        (Test-UagSamlBrowserUp -Port 19843) | Should -BeFalse
    }
    It '-BrowserProfileDir: the folder is used and kept, and the browser is closed at the end' {
        Reset-Browser
        # 0.11.16: an identity provider which remembers the browser in a persistent cookie. Chrome 158
        # and later drop a cookie with no expiry at the next start after a graceful close (Chrome 153
        # kept it), so only a persistent cookie carries a sign-in to the next run on any version.
        Set-IdpPersist $true
        $kept = Join-Path $script:Work 'kept-profile'
        $script:UagSamlProfileMode = 'Kept'; $script:UagSamlProfileGiven = (Resolve-UagBrowserProfileDir -Path $kept)
        $null = Out-Lines { $script:K1 = Get-UagSamlSession -HostName '127.0.0.1' -Port $script:PortA -Browser $script:Wrapper -SkipCertificateCheck }
        $script:K1.Kind | Should -Be 'Cookie'
        $script:UagSamlProfile.Dir | Should -Be $kept
        $port = [int]$script:UagSamlProfile.Port
        # A run which ended without its finally leaves the browser open on the kept folder. The next run
        # takes the port this browser has (a new start would only hand its address over to it).
        $before = Get-Counts
        $script:UagSamlProfile = $null
        $null = Out-Lines { $script:K2 = Get-UagSamlSession -HostName '127.0.0.2' -Port $script:PortB -Browser $script:Wrapper -SkipCertificateCheck }
        $script:K2.Kind | Should -Be 'Cookie'
        [int]$script:UagSamlProfile.Port | Should -Be $port -Because 'the browser left open is the browser of the folder'
        $after = Get-Counts
        ($after.interactive - $before.interactive) | Should -Be 0 -Because 'its session is still there'
        ($after.silent - $before.silent) | Should -Be 1
        # 0.10.5: before the close, the cookies of the appliances signed in to leave the kept folder;
        # the cookie of the identity provider stays.
        @($script:UagSamlProfile['Hosts']) | Should -Contain '127.0.0.2'
        $script:UagSamlProfile['Hosts'].Add('127.0.0.1')    # the appliance of the run which ended without its finally
        $end = Out-Lines { Close-UagSamlProfile }
        (($end -join ' ') -replace '\s+', ' ') | Should -Match 'its profile folder is kept: \S+\. The cookies of the appliances signed in to were deleted from it \(\d+\); what the identity provider keeps stays\.'
        (Test-UagSamlBrowserUp -Port $port) | Should -BeFalse
        Test-Path -LiteralPath $kept -PathType Container | Should -BeTrue
        @(Get-ChildItem -LiteralPath $kept).Count | Should -BeGreaterThan 1 -Because 'the browser wrote its profile there'
        # 0.11.16: the folder at rest, read from its cookie file: the identity provider's cookie is
        # there and no cookie of an appliance signed in to (the browser writes even a cookie with
        # no expiry into the file at a graceful close, so the deletion is what keeps them out).
        $atRest = Get-CookieFileHosts -ProfileDir $kept
        $atRest | Should -Contain '127.0.0.3' -Because 'what the identity provider keeps stays in the folder'
        $atRest | Should -Not -Contain '127.0.0.2' -Because 'the cookies of the appliance signed in to were deleted before the close'
        $atRest | Should -Not -Contain '127.0.0.1' -Because 'the cookies of the appliance of the run before were deleted before the close'
        # The next run on the folder: the identity provider still knows the browser, and no cookie of an appliance came back with it.
        $before = Get-Counts
        $script:UagSamlProfile = $null
        $null = Out-Lines { $script:K3 = Get-UagSamlSession -HostName '127.0.0.1' -Port $script:PortA -Browser $script:Wrapper -SkipCertificateCheck }
        $script:K3.Kind | Should -Be 'Cookie'
        $after = Get-Counts
        ($after.interactive - $before.interactive) | Should -Be 0 -Because 'what the identity provider keeps in a persistent cookie stayed in the folder'
        $left = Clear-UagSamlApplianceCookies -Port ([int]$script:UagSamlProfile.Port) -Hosts @('127.0.0.2')
        $left.Deleted | Should -Be 0 -Because 'the cookies of the appliance of the run before were deleted before its close'
        $left.Left | Should -Contain '127.0.0.3' -Because 'the cookie of the identity provider is left alone'
        $left.Left | Should -Contain '127.0.0.1' -Because 'the appliance just signed in to has its session until the end of this run'
        $null = Out-Lines { Close-UagSamlProfile }
        (Test-UagSamlBrowserUp -Port ([int]$port)) | Should -BeFalse
        Set-IdpPersist $false
    }
}
