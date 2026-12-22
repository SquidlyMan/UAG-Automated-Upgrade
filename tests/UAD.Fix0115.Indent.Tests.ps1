# UAG-Automated-Deploy.ps1 0.11.5: the lines of the adapted blocks stand under
# the line which started them (in 0.11.4 a Deploy with -IntoService printed the lines of the browser
# login at the first column and the lines of the settle wait at two blanks,
# among the lines of its row at four and six). The lead is
# $script:UagLiftedLead, read through Get-UagLiftedLead by the adapted CDP
# login (Get-UagJwtViaSamlCdp, and the notes on the profile and the browser it
# prints) and by the adapted settle wait (Wait-UagQuiesceSettle), set for one
# call by Get-UagSamlSession -LiftedLead and Invoke-UagCutover -LiftedLead.
# With no lead every line is the reference's, the lines of 0.11.4 byte for
# byte. No browser starts: the program is a stand-in, its debug port a stub,
# the CDP methods stubs. The one connection the adapted login opens itself,
# its WebSocket, goes to a stand-in on the loopback address which answers the
# opening and the closing handshake and nothing else. Nothing reaches a
# network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0115-indent-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    # The dash of the reference's two sign-in lines, kept out of this file's own bytes.
    $script:Dash = [string][char]0x2014
    $script:Six = ' ' * 6
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    # A clock the stubbed sleeps move on, so a wait reads as it does live ('[10s]', 'Settled after 20s').
    $script:Clock = [datetime]'2026-11-23T10:00:00'
    function Get-Date { param([string]$Format) if ($Format) { return $script:Clock.ToString($Format) } return $script:Clock }
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Clock = $script:Clock.AddSeconds($Seconds).AddMilliseconds($Milliseconds) }

    # No request of the script leaves this file: the readers of an appliance are stubs below, and
    # a call reaching the web layer all the same fails here.
    function Invoke-WebRequest { throw 'STUB: no network in this test' }

    # ---- The browser login: a stand-in program, its debug port, the CDP methods ----
    $script:Http = [System.Collections.Generic.List[string]]::new()
    $script:Started = [System.Collections.Generic.List[string]]::new()
    $script:Cdp = [System.Collections.Generic.List[string]]::new()
    $script:WsPort = 0
    function Invoke-RestMethod {
        param([string]$Uri, [string]$Method = 'Get', $Body, [string]$ContentType, [int]$MaximumRedirection, [int]$TimeoutSec, [switch]$NoProxy, [switch]$SkipCertificateCheck, $ErrorAction)
        $script:Http.Add("$Method $Uri")
        # The probe of the dispatcher: admin SAML on, so the local login is sent to the SAML login page.
        if ($Uri -match '/rest/v1/jwt/login$') { throw (New-StubHttpError -StatusCode 302 -Location 'https://uag1-adm.example.test:9443/saml2/authenticate?registrationId=admin') }
        if ($Uri -match '^http://127\.0\.0\.1:\d+/json/version$') { return [pscustomobject]@{ Browser = 'Stand-in/1'; webSocketDebuggerUrl = 'ws://127.0.0.1:1/devtools/browser/stand-in' } }
        # As the cmdlet does: a JSON list comes back as ONE object.
        if ($Uri -match '^http://127\.0\.0\.1:\d+/json/list$') { return , @([pscustomobject]@{ id = 'ADMIN'; type = 'page'; url = 'https://uag1-adm.example.test:9443/admin/index.html'; webSocketDebuggerUrl = "ws://127.0.0.1:$($script:WsPort)/devtools/page/ADMIN" }) }
        throw "STUB: unexpected $Method $Uri"
    }
    function Start-Process {
        param([string]$FilePath, $ArgumentList, [switch]$PassThru, [string]$RedirectStandardOutput, [string]$RedirectStandardError)
        $script:Started.Add($FilePath)
        $p = [pscustomobject]@{ Id = 4242; HasExited = $false }
        $p | Add-Member -MemberType ScriptMethod -Name Kill -Value { $null = $args }
        return $p
    }
    function Invoke-CdpMethod {
        param([string]$Method, [hashtable]$Params = @{})
        $script:Cdp.Add($Method)
        $value = { param($v) [pscustomobject]@{ result = [pscustomobject]@{ result = [pscustomobject]@{ value = $v } } } }
        if ($Method -eq 'Runtime.evaluate') {
            $e = [string]$Params['expression']
            if ($e -like 'location.href*') { return (& $value 'https://uag1-adm.example.test:9443/admin/index.html | Unified Access Gateway') }
            if ($e -match 'jwt/login') { return (& $value '__SAML_REDIRECT') }
            if ($e -match 'certs/ssl/details') { return (& $value '200') }
            return (& $value $null)
        }
        if ($Method -eq 'Network.getCookies') {
            return [pscustomobject]@{ result = [pscustomobject]@{ cookies = @([pscustomobject]@{ name = 'JSESSIONID'; value = 'stand-in-session' }, [pscustomobject]@{ name = 'XSRF-TOKEN'; value = 'stand-in-xsrf' }) } }
        }
        return [pscustomobject]@{ result = [pscustomobject]@{} }
    }
    function Start-WsStandIn {
        # The WebSocket of the adapted login: a listener on the loopback address for one
        # connection, which answers the opening handshake and the closing handshake and ends
        # (30 s at most). Its own runspace, so it runs while the sign-in waits for it.
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        $ps = [powershell]::Create()
        $null = $ps.AddScript({
            param($Listener)
            $deadline = (Get-Date).AddSeconds(30)
            try {
                while (-not $Listener.Pending()) { if ((Get-Date) -gt $deadline) { return 'no connection' }; Start-Sleep -Milliseconds 20 }
                $client = $Listener.AcceptTcpClient()
                try {
                    $stream = $client.GetStream()
                    $head = [System.Text.StringBuilder]::new(); $one = [byte[]]::new(1)
                    while (-not $head.ToString().EndsWith("`r`n`r`n")) { if ($stream.Read($one, 0, 1) -le 0) { return 'closed in the handshake' }; $null = $head.Append([char]$one[0]) }
                    $key = ([regex]::Match($head.ToString(), '(?im)^Sec-WebSocket-Key:\s*(\S+)')).Groups[1].Value
                    $sha = [System.Security.Cryptography.SHA1]::Create()
                    $accept = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')))
                    $resp = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 101 Switching Protocols`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Accept: $accept`r`n`r`n")
                    $stream.Write($resp, 0, $resp.Length)
                    $ws = [System.Net.WebSockets.WebSocket]::CreateFromStream($stream, $true, [NullString]::Value, [TimeSpan]::FromSeconds(30))
                    $buf = [byte[]]::new(4096)
                    $cts = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(30))
                    while ($ws.State -eq 'Open') {
                        $r = $ws.ReceiveAsync([ArraySegment[byte]]::new($buf), $cts.Token).GetAwaiter().GetResult()
                        if ($r.MessageType -eq 'Close') { $null = $ws.CloseOutputAsync('NormalClosure', 'done', $cts.Token).GetAwaiter().GetResult(); return 'closed' }
                    }
                    return 'ended'
                } finally { $client.Dispose() }
            } finally { $Listener.Stop() }
        }).AddArgument($l)
        $h = $ps.BeginInvoke()
        $script:WsPort = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port
        $s = [pscustomobject]@{ Port = $script:WsPort; Listener = $l; Ps = $ps; Handle = $h; Stopped = $false }
        $script:WsAll.Add($s)
        return $s
    }
    function Stop-WsStandIn($S) {
        # What the stand-in saw ('closed' after a whole handshake), and it ended.
        if ($null -eq $S -or $S.Stopped) { return '' }
        $S.Stopped = $true
        try { $S.Listener.Stop() } catch { $null = $_ }
        $out = ''
        try { $out = (@($S.Ps.EndInvoke($S.Handle)) -join ' ') } catch { $out = "error: $($_.Exception.Message)" }
        $S.Ps.Dispose()
        return $out
    }
    # Every stand-in started, so one a failed test left open is ended with the file.
    $script:WsAll = [System.Collections.Generic.List[object]]::new()
    function Reset-SignIn {
        $script:Http.Clear(); $script:Started.Clear(); $script:Cdp.Clear()
        $script:UagSamlProfileMode = 'Fresh'; $script:UagSamlProfile = $null; $script:UagSamlProfileOff = ''
        $script:UagSamlBrowserChoice = [pscustomobject]@{ For = ''; Exe = '/stand-in/chrome'; Safari = $false }
        $script:UagNoBell = $true; $script:UagBellSink = $null; $script:UagNoGuide = $true
        $script:UagNewSamlSessions = @{}
        $script:UagLiftedLead = ''
        $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    }
    # The lines of one CDP login as the reference writes them, behind a lead (the nested one two blanks deeper).
    function Get-SignInLines([string]$Lead = '') {
        $deeper = if ($Lead) { $Lead + '  ' } else { '  ' }
        return @('', "${Lead}Opening browser for SAML authentication...", "${Lead}Log in, then wait $($script:Dash) the script continues automatically once detected.",
                 "${Lead}Admin page detected. Verifying and extracting API token...", "${deeper}Session cookie auth confirmed $($script:Dash) proceeding without JWT.")
    }
    # The lines of a browser login within a block of lines: from the empty line before it to its last line.
    function Select-SignIn([string[]]$Lines) {
        $i = [array]::FindIndex([string[]]$Lines, [Predicate[string]] { param($l) $l -match 'Opening browser for SAML authentication' })
        if ($i -lt 1) { return @() }
        return @($Lines[($i - 1)..([math]::Min($Lines.Count - 1, $i + 3))])
    }

    # ---- The two appliances of a cut-over: a quiesce flag each, a status lagging the flag ----
    $script:NewBase = 'https://uag1-adm.example.test:9443'; $script:OldBase = 'https://uag1old.example.test:9443'
    $script:NewHealth = 'https://192.0.2.10/favicon.ico'; $script:OldHealth = 'https://192.0.2.50/favicon.ico'
    $script:NewAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:NewBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    $script:OldAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    function Reset-Cutover([bool]$NewQuiesced = $true, [bool]$OldQuiesced = $false, [int]$Lag = 1) {
        $script:Q = @{ $script:NewBase = $NewQuiesced; $script:OldBase = $OldQuiesced }
        $script:Polls = @{ $script:NewBase = 0; $script:OldBase = 0 }
        $script:Lag = $Lag
        $script:UagBetweenPolls = $null
    }
    function Get-UagQuiesceMode { param([string]$Token) return $script:Q[$script:UagLiftedAuth.BaseUri] }
    function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $script:Q[$script:UagLiftedAuth.BaseUri] = $Enable }
    function Get-UagStats {
        # The overall status follows the flag after -Lag polls (the status can stay QUIESCE for about a minute after an un-quiesce).
        param([string]$Token)
        $b = $script:UagLiftedAuth.BaseUri
        $script:Polls[$b] = 1 + [int]$script:Polls[$b]
        $on = [bool]$script:Q[$b]
        $now = if ($script:Polls[$b] -le $script:Lag) { -not $on } else { $on }
        return [pscustomobject]@{ overAllStatus = [pscustomobject]@{ status = $(if ($now) { 'QUIESCE' } else { 'RUNNING' }) } }
    }
    function Test-UagHealthUrl {
        param([string]$Uri, [switch]$SkipCertificateCheck)
        $b = if ($Uri -eq $script:NewHealth) { $script:NewBase } else { $script:OldBase }
        $v = if ($script:Q[$b]) { 503 } else { 200 }
        return [pscustomobject]@{ Status = $v; Detail = "HTTP $v" }
    }
}
AfterAll {
    foreach ($s in @($script:WsAll)) { $null = Stop-WsStandIn $s }
    try { Close-UiConsoleLog } catch { $null = $_ }
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Get-UagLiftedLead: the blanks before one line of an adapted block' {
    BeforeEach { $script:UagLiftedLead = '' }
    AfterEach { $script:UagLiftedLead = '' }
    It 'with no lead: the blanks the reference writes there; with no argument the lead in effect, here none' {
        (Get-UagLiftedLead) | Should -BeExactly ''
        (Get-UagLiftedLead -Own '  ') | Should -BeExactly '  '
        (Get-UagLiftedLead -Own '  ' -Deeper 2) | Should -BeExactly '  '
    }
    It 'with a lead: the lead in place of the reference''s column, and a nested line two blanks deeper' {
        $script:UagLiftedLead = $script:Six
        (Get-UagLiftedLead) | Should -BeExactly $script:Six
        (Get-UagLiftedLead -Own '  ') | Should -BeExactly $script:Six -Because 'the settle wait starts its lines at two blanks in the reference'
        (Get-UagLiftedLead -Own '  ' -Deeper 2) | Should -BeExactly ($script:Six + '  ')
        (Get-UagLiftedLead -Deeper -3) | Should -BeExactly $script:Six
    }
    It 'never throws: where the variable is not there the line is the reference''s' {
        $saved = $script:UagLiftedLead
        Remove-Variable -Name UagLiftedLead -Scope Script
        try { (Get-UagLiftedLead -Own '  ') | Should -BeExactly '  ' }
        finally { $script:UagLiftedLead = $saved }
    }
}

Describe 'The browser login stands two blanks under the line which announced it' {
    BeforeEach { Reset-SignIn }
    AfterEach { $script:UagLiftedLead = '' }
    It 'the new appliance of a row: the lines at six blanks under the four of the row, the nested line at eight' {
        $ws = Start-WsStandIn
        $plan = [pscustomobject]@{ Name = 'UAG1'; VerifyTarget = 'uag1-adm.example.test'; Port = 9443 }
        $ctx = @{ Browser = ''; SkipCertificateCheck = $true; TimeoutSec = 5 }
        $lines = Out-Lines { $script:Auth = Open-UagNewApplianceAuth -Plan $plan -Context $ctx -AdminSamlOn $true }
        (Stop-WsStandIn $ws) | Should -Be 'closed' -Because 'the login opened its WebSocket and closed it with the whole handshake'
        $lines[0] | Should -BeExactly '    browser login on the new appliance uag1-adm.example.test:9443 (admin SAML'
        $lines[1] | Should -BeExactly '      on; the identity provider must know this host as a service provider)'
        @($lines | Select-Object -Skip 2) | Should -Be @(Get-SignInLines -Lead $script:Six)
        $script:Auth.Mode | Should -Be 'SAML'
        $script:Auth.Headers['Cookie'] | Should -Be 'JSESSIONID=stand-in-session; XSRF-TOKEN=stand-in-xsrf'
        @($script:Cdp) | Should -Contain 'Network.getCookies' -Because 'the login ran to its end on the stubbed methods'
        $script:UagLiftedLead | Should -BeExactly '' -Because 'the lead was set for the call only'
    }
    It 'the sign-ins of a block before its exports: two blanks under the line naming each login (-Indent of four)' {
        $ws = Start-WsStandIn
        $rows = @([pscustomobject]@{ Name = 'UAG1'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'SAML'; IdpGroup = '' })
        $lines = Out-Lines { $script:Map = Get-UagSamlSessionMap -Rows $rows -Browser '' -TimeoutSec 5 -Indent '    ' }
        (Stop-WsStandIn $ws) | Should -Be 'closed'
        $at = [array]::IndexOf([string[]]$lines, '    [(row UAG1)] browser login for UAG1 (uag1-adm.example.test:9443)')
        $at | Should -BeGreaterThan -1 -Because ($lines -join "`n")
        @($lines[($at + 1)..($at + 5)]) | Should -Be @(Get-SignInLines -Lead $script:Six)
        $script:Map['UAG1'].Kind | Should -Be 'Cookie'
    }
    It 'the prologue of an Export or a Verify run: two blanks under its lines at two (-Indent left as it is)' {
        $ws = Start-WsStandIn
        $rows = @([pscustomobject]@{ Name = 'UAG1'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'SAML'; IdpGroup = '' })
        $lines = Out-Lines { $null = Get-UagSamlSessionMap -Rows $rows -Browser '' -TimeoutSec 5 }
        (Stop-WsStandIn $ws) | Should -Be 'closed'
        $at = [array]::IndexOf([string[]]$lines, '  [(row UAG1)] browser login for UAG1 (uag1-adm.example.test:9443)')
        $at | Should -BeGreaterThan -1 -Because ($lines -join "`n")
        @($lines[($at + 1)..($at + 5)]) | Should -Be @(Get-SignInLines -Lead '    ')
    }
    It 'a re-login (Connect-UagAuth) announces nothing: six blanks, or the lead an enclosing call set; the lead is back after it' {
        $script:Seen = [System.Collections.Generic.List[string]]::new()
        function Get-UagJwtViaSaml { $script:Seen.Add("[$(Get-UagLiftedLead)]"); $script:_cookieAuthHdrs = @{ Cookie = 'JSESSIONID=stand-in-two'; 'X-XSRF-TOKEN' = 'stand-in-two' }; return '' }
        $auth = [pscustomobject]@{ BaseUri = $script:NewBase; Mode = 'SAML'; Headers = @{}; Logins = 1; SkipCertificateCheck = $true
                                   Saml = @{ HostName = 'uag1-adm.example.test'; Port = 9443; Browser = ''; CanReauth = $true; Kind = 'Cookie'; Session = $null } }
        Connect-UagAuth -Auth $auth
        $script:UagLiftedLead = ' ' * 8
        Connect-UagAuth -Auth $auth
        @($script:Seen) | Should -Be @("[$($script:Six)]", "[$(' ' * 8)]")
        $script:UagLiftedLead | Should -BeExactly (' ' * 8) -Because 'the lead of the enclosing call is put back'
        $auth.Headers['Cookie'] | Should -Be 'JSESSIONID=stand-in-two'
    }
    It 'the notes on the profile of the run and on the browser follow the lead, and keep their two blanks without one' {
        $script:UagSamlProfileMode = 'Run'
        try {
            $script:UagLiftedLead = $script:Six
            $with = @(Out-Lines { $null = Get-UagSamlProfileForLogin }) | Where-Object { $_ -match 'Browser of this run' }
            $null = Out-Lines { Close-UagSamlProfile }
            $script:UagLiftedLead = ''
            $without = @(Out-Lines { $null = Get-UagSamlProfileForLogin }) | Where-Object { $_ -match 'Browser of this run' }
            $null = Out-Lines { Close-UagSamlProfile }
            @($with)[0] | Should -Match '^ {6}Browser of this run: one window for every sign-in'
            @($without)[0] | Should -Match '^ {2}Browser of this run: one window for every sign-in'
            $exe = Join-Path $script:Work 'firefox'; [IO.File]::WriteAllText($exe, '')
            $script:UagSamlBrowserChoice = $null; $script:UagLiftedLead = $script:Six
            $note = @(Out-Lines { $null = Resolve-UagSamlBrowser -Browser $exe })
            $note[0] | Should -Match '^ {6}\[note\] Firefox is driven through WebDriver'
        } finally { $script:UagSamlProfileMode = 'Fresh'; $script:UagSamlProfile = $null; $script:UagLiftedLead = '' }
    }
    It 'Firefox without geckodriver: every line at the lead, the two nested lines two blanks deeper, the empty lines empty' {
        function Find-GeckoDriver { return $null }
        $script:UagLiftedLead = $script:Six
        $script:Err = ''
        $lines = @(Out-Lines { try { Get-UagJwtViaSamlCdp -AdminBase $script:NewBase -SamlUrl "$($script:NewBase)/saml2/authenticate?registrationId=admin" -BrowserExe '/stand-in/firefox' } catch { $script:Err = $_.Exception.Message } })
        $script:Err | Should -Match 'geckodriver not found'
        $lines | Should -Be @('', "$($script:Six)Firefox requires geckodriver for SAML authentication.", "$($script:Six)Firefox does not support Chrome DevTools Protocol (CDP);",
                              "$($script:Six)geckodriver provides the WebDriver bridge needed.", '', "$($script:Six)Install geckodriver:",
                              "$($script:Six)  macOS   : brew install geckodriver", "$($script:Six)  Windows : https://github.com/mozilla/geckodriver/releases", '',
                              "$($script:Six)Then re-run, or use -Browser Chrome or -Browser Edge instead.", '')
        @($script:Started).Count | Should -Be 0 -Because 'no browser starts without its driver'
    }
}

Describe 'The settle wait stands in the column of the lines of the cut-over' {
    BeforeEach { Reset-SignIn; Reset-Cutover }
    AfterEach { $script:UagBetweenPolls = $null; $script:UagLiftedLead = '' }
    It 'the un-quiesce of a cycle in place: the wait between quiesceMode set to false and overall status RUNNING, at six blanks' {
        $lines = Out-Lines { $script:R = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri '' -TimeoutSeconds 300 -OnLine { param($l) Write-UiText "      $l" } -LiftedLead $script:Six }
        $script:R.Ok | Should -BeTrue
        @($lines[0..4]) | Should -Be @(
            '      new appliance: quiesceMode set to false',
            '      Waiting for the appliance to settle (RUNNING, up to 300s)...',
            '      [10s]  status QUIESCE, quiesce disabled  (polling every 10s)',
            '      Settled after 20s: status RUNNING, quiesce disabled.',
            '      new appliance: overall status RUNNING')
        # The answer of the health URL is a line of the caller (Write-UiText wraps it under its label).
        $lines[5] | Should -Match ('^      new appliance: ' + [regex]::Escape($script:NewHealth) + ' answered 200 after 0 s')
        $script:UagLiftedLead | Should -BeExactly ''
    }
    It 'the cut-over of a cycle side by side: both waits, the new and the old appliance, in the column of the cut-over' {
        $lines = Out-Lines { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 300 -OnLine { param($l) Write-UiText "      $l" } -LiftedLead $script:Six }
        $waits = @($lines | Where-Object { $_ -match 'Waiting for the appliance to settle|Settled after|\[\d+s\]  status' })
        $waits | Should -Be @(
            '      Waiting for the appliance to settle (RUNNING, up to 300s)...',
            '      [10s]  status QUIESCE, quiesce disabled  (polling every 10s)',
            '      Settled after 20s: status RUNNING, quiesce disabled.',
            '      Waiting for the appliance to settle (QUIESCE, up to 300s)...',
            '      [10s]  status RUNNING, quiesce ENABLED  (polling every 10s)',
            '      Settled after 20s: status QUIESCE, quiesce ENABLED.')
        $o = [array]::IndexOf([string[]]$lines, '      old appliance: quiesceMode set to true')
        $o | Should -BeGreaterThan 0
        @($lines[($o + 1)..($o + 4)]) | Should -Be @(
            '      Waiting for the appliance to settle (QUIESCE, up to 300s)...',
            '      [10s]  status RUNNING, quiesce ENABLED  (polling every 10s)',
            '      Settled after 20s: status QUIESCE, quiesce ENABLED.',
            '      old appliance: overall status QUIESCE')
    }
    It 'a wait which runs out of time: Not settled at the lead, every word kept' {
        Reset-Cutover -Lag 99
        $lines = Out-Lines { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 20 -OnLine { param($l) Write-UiText "      $l" } -LiftedLead $script:Six }
        $lines | Should -Contain '      Not settled after 20s: status QUIESCE, quiesce disabled. Re-run Get mode to re-check.'
        $lines | Should -Contain '      [10s]  status QUIESCE, quiesce disabled  (polling every 10s)'
    }
    It 'with no -LiftedLead the wait takes the lead in effect' {
        $script:UagLiftedLead = '    '
        $lines = Out-Lines { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 300 }
        $lines[0] | Should -BeExactly '    Waiting for the appliance to settle (RUNNING, up to 300s)...'
        $script:UagLiftedLead | Should -BeExactly '    '
    }
}

Describe 'A Deploy row with -IntoService whose INI turns admin SAML on' {
    BeforeAll {
        $script:Pkg = Join-Path $script:Work 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
        $good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
        $quiesced = $good -replace '(?m)^\[General\]\r?$', "[General]`nquiesceMode=true"
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'saml.ini'), $quiesced + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n")
    }
    BeforeEach {
        Reset-SignIn; Reset-Cutover
        $script:RunDir = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $script:RunDir 'state') -Force
        function Wait-UagAdminApi {
            param([string]$BaseUri, [pscredential]$Credential, [string]$Mode, [int]$TimeoutMinutes, [int]$PollSeconds, [int]$TimeoutSec, [switch]$SkipCertificateCheck, [switch]$AdminSaml)
            return [pscustomobject]@{ Ok = $true; Seconds = 120; Last = 'admin service up (a redirect to the SAML login)'; Auth = $null; LocalAdminActive = $false }
        }
        function Get-UagAggregate {
            param($Auth)
            return [pscustomobject]@{ Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; healthCheckUrl = '/favicon.ico'; quiesceMode = [bool]$script:Q[$script:NewBase] }
                                                                generalSettings = [pscustomobject]@{ ip0 = '192.0.2.10'; ip1 = '198.51.100.10' } } }
        }
        function Get-UagCheckVCenter { param($Plan, $Context) return $null }
        function Test-UagDeployed {
            param($Auth, [string]$Dir, $Expected, $Intent, $Settings, $VCenter, [int]$PollSeconds, [int]$ServiceWaitSeconds, [switch]$SkipCertificateCheck)
            [IO.File]::WriteAllText((Join-Path $Dir 'checks.json'), '[]')
            return [pscustomobject]@{ Ok = $true; Checks = @(1..7 | ForEach-Object { [pscustomobject]@{ Number = $_; Name = "check $_"; Result = 'ok'; Detail = 'as intended'; Evidence = '' } }) }
        }
        $row = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'saml.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        $script:Plan = Get-UagDeployPlan -Row $row -IniPath (Join-Path $script:IniDir 'saml.ini') -DeployDir $script:Pkg
        # Main reaches such a row at its name (Get-UagDeployNameTarget, 0.10.6).
        $script:Plan | Add-Member -NotePropertyName ByName -NotePropertyValue $true -Force
        $script:Plan.VerifyTarget = 'uag1-adm.example.test'
        $script:Ctx = @{ RunDir = $script:RunDir; Credential = $null; BootTimeoutMinutes = 1; BootPollSeconds = 1; TimeoutSec = 5; SkipCertificateCheck = $true; ExpectRelease = ''
                         VerifyPollSeconds = 1; Browser = ''; IntoService = $true; CutoverWaitSeconds = 300 }
    }
    It 'the sign-in under the line of the row, the settle wait with the lines of the way into service' {
        $ws = Start-WsStandIn
        $script:Lines = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $script:Plan -Context $script:Ctx -SkipChild $true) }
        (Stop-WsStandIn $ws) | Should -Be 'closed'
        # The lines of the example, for the record of a test run (the debugging folder of the helpers).
        if ($env:UAG_TEST_DEBUG_DIR) {
            $null = New-Item -ItemType Directory -Path $env:UAG_TEST_DEBUG_DIR -Force
            [IO.File]::WriteAllText((Join-Path $env:UAG_TEST_DEBUG_DIR 'fix0115-indent-example.txt'), (($script:Lines -join "`n") + "`n"))
        }
        @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('verify=ok', 'service=ok')
        $at = [array]::IndexOf([string[]]$script:Lines, '    browser login on the new appliance uag1-adm.example.test:9443 (admin SAML')
        $at | Should -BeGreaterThan -1 -Because ($script:Lines -join "`n")
        @($script:Lines[$at..($at + 6)]) | Should -Be (@(
            '    browser login on the new appliance uag1-adm.example.test:9443 (admin SAML',
            '      on; the identity provider must know this host as a service provider)') + @(Get-SignInLines -Lead $script:Six))
        $script:Lines[$at + 7] | Should -Match '^    uag1-adm\.example\.test is the new appliance: it reports ip1=198\.51\.100\.10,' -Because 'the line of the row after the sign-in is back at four'
        $in = [array]::IndexOf([string[]]$script:Lines, '    into service: un-quiesce UAG1 and require 200 on')
        $in | Should -BeGreaterThan -1 -Because ($script:Lines -join "`n")
        @($script:Lines[$in..($in + 7)]) | Should -Be @(
            '    into service: un-quiesce UAG1 and require 200 on',
            '                  https://192.0.2.10/favicon.ico within 300 s',
            '      quiesceMode set to false',
            '      Waiting for the appliance to settle (RUNNING, up to 300s)...',
            '      [10s]  status QUIESCE, quiesce disabled  (polling every 10s)',
            '      Settled after 20s: status RUNNING, quiesce disabled.',
            '      overall status RUNNING',
            '      https://192.0.2.10/favicon.ico answered 200 after 0 s (in service)')
        @(Select-SignIn $script:Lines).Count | Should -Be 5
        @($script:Lines | Where-Object { $_ -match 'Opening browser for SAML' }).Count | Should -Be 1 -Because 'the way into service reuses the session of the verification'
        $script:UagLiftedLead | Should -BeExactly ''
    }
}

Describe 'With no lead every line is the line of 0.11.4' {
    BeforeEach { Reset-SignIn; Reset-Cutover }
    AfterEach { $script:UagBetweenPolls = $null; $script:UagLiftedLead = '' }
    It 'the CDP login: an empty line, three lines at the first column, the last at two blanks' {
        $ws = Start-WsStandIn
        $lines = Out-Lines { $null = Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 -LiftedLead '' }
        (Stop-WsStandIn $ws) | Should -Be 'closed'
        $lines | Should -Be @('', 'Opening browser for SAML authentication...', "Log in, then wait $($script:Dash) the script continues automatically once detected.",
                              'Admin page detected. Verifying and extracting API token...', "  Session cookie auth confirmed $($script:Dash) proceeding without JWT.")
    }
    It 'the settle wait: its lines at two blanks, Settled and Not settled' {
        $lines = Out-Lines { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 300 }
        $lines | Should -Be @('  Waiting for the appliance to settle (RUNNING, up to 300s)...', '  [10s]  status QUIESCE, quiesce disabled  (polling every 10s)', '  Settled after 20s: status RUNNING, quiesce disabled.')
        # The wait on its own, on the session a cut-over hands it (the slot of the lifted readers).
        Reset-Cutover -Lag 99
        $script:Q[$script:NewBase] = $false
        $script:UagLiftedAuth = $script:NewAuth
        try { $lines = Out-Lines { $null = Wait-UagQuiesceSettle -Token '' -Enable $false -TimeoutSeconds 10 } }
        finally { $script:UagLiftedAuth = $null }
        $lines | Should -Be @('  Waiting for the appliance to settle (RUNNING, up to 10s)...', '  Not settled after 10s: status QUIESCE, quiesce disabled. Re-run Get mode to re-check.')
    }
    It 'Firefox without geckodriver: the lines of the reference' {
        function Find-GeckoDriver { return $null }
        $lines = @(Out-Lines { try { Get-UagJwtViaSamlCdp -AdminBase $script:NewBase -SamlUrl "$($script:NewBase)/saml2/authenticate?registrationId=admin" -BrowserExe '/stand-in/firefox' } catch { $null = $_ } })
        $lines | Should -Be @('', 'Firefox requires geckodriver for SAML authentication.', 'Firefox does not support Chrome DevTools Protocol (CDP);', 'geckodriver provides the WebDriver bridge needed.', '',
                              'Install geckodriver:', '  macOS   : brew install geckodriver', '  Windows : https://github.com/mozilla/geckodriver/releases', '', 'Then re-run, or use -Browser Chrome or -Browser Edge instead.', '')
    }
}

Describe 'The lead before a call is back after it, an error included' {
    BeforeEach { Reset-SignIn; Reset-Cutover }
    AfterEach { $script:UagBetweenPolls = $null; $script:UagLiftedLead = '' }
    It 'a browser login which fails after its first lines: they stand at the lead, and the lead of before is back' {
        foreach ($before in '', '    ') {
            $script:UagLiftedLead = $before
            # No stand-in listens on the port of the WebSocket: the connection is refused after the admin page was found.
            $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $l.Start(); $script:WsPort = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port; $l.Stop()
            $script:Err = ''
            $lines = Out-Lines { try { $null = Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 -LiftedLead $script:Six } catch { $script:Err = $_.Exception.Message } }
            $script:Err | Should -Not -BeNullOrEmpty
            $lines | Should -Be @('', "$($script:Six)Opening browser for SAML authentication...", "$($script:Six)Log in, then wait $($script:Dash) the script continues automatically once detected.",
                                  "$($script:Six)Admin page detected. Verifying and extracting API token...")
            $script:UagLiftedLead | Should -BeExactly $before
            $script:UagHost | Should -BeExactly '' -Because 'the finally of the sign-in ran'
        }
    }
    It 'a settle wait which fails: its first line at the lead, the error thrown on, the lead of before back' {
        foreach ($before in '', '    ') {
            Reset-Cutover
            $script:UagLiftedLead = $before
            $script:UagBetweenPolls = { throw 'STUB: the hook failed' }
            $script:Err = ''
            $lines = Out-Lines { try { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 300 -OnLine { param($x) Write-UiText "      $x" } -LiftedLead $script:Six } catch { $script:Err = $_.Exception.Message } }
            $script:Err | Should -Match 'the hook failed'
            $lines | Should -Be @('      new appliance: quiesceMode set to false', '      Waiting for the appliance to settle (RUNNING, up to 300s)...')
            $script:UagLiftedLead | Should -BeExactly $before
            $script:UagLiftedAuth | Should -BeNullOrEmpty
        }
    }
}

Describe 'The console log keeps the lines as the console shows them' {
    BeforeEach { Reset-SignIn; Reset-Cutover }
    AfterEach { try { Close-UiConsoleLog } catch { $null = $_ }; $script:UagLiftedLead = '' }
    It 'a sign-in and a settle wait at their lead reach console.log with their blanks, through the stand-in of Write-Host' {
        $file = Join-Path $script:Work ('console-' + [guid]::NewGuid().ToString('n') + '.log')
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        $ws = Start-WsStandIn
        $null = Out-Lines { $null = Get-UagSamlSession -HostName 'uag1-adm.example.test' -Port 9443 -LiftedLead $script:Six }
        (Stop-WsStandIn $ws) | Should -Be 'closed'
        $null = Out-Lines { $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 300 -OnLine { param($l) Write-UiText "      $l" } -LiftedLead $script:Six }
        Close-UiConsoleLog
        $log = @([IO.File]::ReadAllLines($file) | Select-Object -Skip 1)
        @(Select-SignIn $log) | Should -Be @(Get-SignInLines -Lead $script:Six)
        $w = [array]::IndexOf([string[]]$log, '      Waiting for the appliance to settle (RUNNING, up to 300s)...')
        $w | Should -BeGreaterThan 0 -Because ($log -join "`n")
        $log[$w - 1] | Should -BeExactly '      new appliance: quiesceMode set to false'
        $log[$w + 1] | Should -BeExactly '      [10s]  status QUIESCE, quiesce disabled  (polling every 10s)'
        $log[$w + 2] | Should -BeExactly '      Settled after 20s: status RUNNING, quiesce disabled.'
        $log[$w + 3] | Should -BeExactly '      new appliance: overall status RUNNING'
        ($log -join "`n") | Should -Not -Match 'stand-in-session|stand-in-xsrf' -Because 'no cookie of the sign-in reaches the log'
    }
}

Describe 'The callers and the parallel workers' {
    BeforeAll {
        $tokens = $null; $errors = $null
        $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$tokens, [ref]$errors)
        $script:Fns = @{}
        foreach ($f in $script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if (-not $script:Fns.ContainsKey($f.Name)) { $script:Fns[$f.Name] = $f } }
        $script:Text = [IO.File]::ReadAllText($script:Script)
    }
    It 'every caller of the cut-over gives -LiftedLead the indent it prints the lines of -OnLine at (found in the syntax tree, whatever its layout)' {
        $CA = [System.Management.Automation.Language.CommandAst]; $PA = [System.Management.Automation.Language.CommandParameterAst]
        $def = $script:Fns['Invoke-UagCutover']
        $inside = { param($n, $f) $n.Extent.StartOffset -ge $f.Extent.StartOffset -and $n.Extent.EndOffset -le $f.Extent.EndOffset }
        # The value given to one parameter of a call, in either form: -Name value, or -Name:value.
        $argOf = {
            param($call, [string]$name)
            $els = @($call.CommandElements)
            for ($i = 0; $i -lt $els.Count; $i++) {
                if ($els[$i] -is $PA -and $els[$i].ParameterName -eq $name) { if ($null -ne $els[$i].Argument) { return $els[$i].Argument }; return $els[$i + 1] }
            }
            return $null
        }
        $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-UagCutover' }, $true) | Where-Object { -not (& $inside $_ $def) })
        $calls.Count | Should -Be 3 -Because 'the in-place finish, the cut-over of a cycle and the way into service of a Deploy'
        foreach ($c in $calls) {
            $at = "the call at line $($c.Extent.StartLineNumber)"
            $lead = & $argOf $c 'LiftedLead'
            $lead | Should -Not -BeNullOrEmpty -Because "$at gives -LiftedLead"
            $on = & $argOf $c 'OnLine'
            $on | Should -Not -BeNullOrEmpty -Because "$at prints its lines through -OnLine"
            $write = @($on.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Write-UiText' }, $true))[0]
            $write | Should -Not -BeNullOrEmpty -Because "$at prints with Write-UiText"
            $blanks = ([string]$write.CommandElements[1].Value -replace '^( *)[\s\S]*$', '$1')
            $blanks.Length | Should -BeGreaterThan 0
            [string]$lead.Value | Should -BeExactly $blanks -Because "$at sets the settle lines where its own lines stand"
        }
        # And every browser login gives its lead, but the re-login of Connect-UagAuth, which announces nothing.
        $conn = $script:Fns['Connect-UagAuth']
        $sessions = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-UagSamlSession' }, $true))
        $sessions.Count | Should -BeGreaterThan 0
        foreach ($c in $sessions) {
            $has = $null -ne (& $argOf $c 'LiftedLead')
            if (& $inside $c $conn) { $has | Should -BeFalse -Because 'the re-login keeps the lead in effect' }
            else { $has | Should -BeTrue -Because "the browser login at line $($c.Extent.StartLineNumber) gives -LiftedLead" }
        }
    }
    It 'the two callers announcing a sign-in give the lead two blanks under the line they announce it with' {
        $s = $script:Fns['Get-UagSamlSessionMap'].Extent.Text
        $s | Should -Match ([regex]::Escape('Write-UiText "${Indent}[$g] browser login for '))
        $s | Should -Match ([regex]::Escape('-LiftedLead "$Indent  "'))
        $n = $script:Fns['Open-UagNewApplianceAuth'].Extent.Text
        $n | Should -Match ([regex]::Escape('Write-UiText "    browser login on the new appliance '))
        $n | Should -Match ([regex]::Escape("-LiftedLead '      '"))
        @([regex]::Matches($script:Text, '(?m)^[^#\n]*\bGet-UagSamlSession -HostName ')).Count | Should -Be 3 -Because 'the session map, the new appliance and the re-login of Connect-UagAuth; no other sign-in'
    }
    It 'no worker list names a function which prints these lines or sets their lead, and no listed function reads the lead' {
        $listed = [System.Collections.Generic.List[string]]::new()
        foreach ($mode in 'Invoke-UagVerifyMode', 'Invoke-UagExportMode') {
            $fnsAst = $script:Fns[$mode].FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$fns' }, $true) | Select-Object -First 1
            foreach ($x in [regex]::Matches($fnsAst.Right.Extent.Text, "'([^']+)'")) { $listed.Add($x.Groups[1].Value) }
        }
        foreach ($n in @($script:UagLiftedFunctionNames)) { $listed.Add([string]$n) }
        foreach ($n in 'Get-UagLiftedLead', 'Wait-UagQuiesceSettle', 'Get-UagJwtViaSaml', 'Get-UagJwtViaSamlCdp', 'Get-UagSamlSession', 'Invoke-UagCutover', 'Get-UagSamlProfileForLogin', 'Resolve-UagSamlBrowser') {
            $listed | Should -Not -Contain $n
        }
        foreach ($n in ($listed | Select-Object -Unique)) {
            if ($script:Fns.ContainsKey($n)) { $script:Fns[$n].Extent.Text | Should -Not -Match 'UagLiftedLead' -Because "$n runs in a parallel worker, which prints none of these lines" }
        }
    }
    It 'the adapted blocks read the lead through Get-UagLiftedLead at each of their lines, the dispatcher prints none' {
        $cdp = $script:Fns['Get-UagJwtViaSamlCdp'].Extent.Text
        @([regex]::Matches($cdp, '(?m)^\s*Write-Host "[^"$]')).Count | Should -Be 0 -Because 'every line with words starts with the lead'
        @([regex]::Matches($cdp, '(?m)^\s*Write-Host "\$\(Get-UagLiftedLead')).Count | Should -Be 11
        @([regex]::Matches($cdp, '(?m)^\s*Write-Host ""')).Count | Should -Be 5 -Because 'the empty lines of the reference are printed as they are'
        $settle = $script:Fns['Wait-UagQuiesceSettle'].Extent.Text
        @([regex]::Matches($settle, 'Write-Host \(?"\$\(Get-UagLiftedLead -Own ''  ''\)')).Count | Should -Be 4
        $script:Fns['Get-UagJwtViaSaml'].Extent.Text | Should -Not -Match 'Write-Host'
    }
}
