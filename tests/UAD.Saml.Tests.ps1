# UAG-Automated-Deploy.ps1: AuthMode SAML on top of the lifted browser login:
# the cookie header construction, the SAML auth object, the
# one-login-per-IdpGroup prologue with the reuse probe and its fallback, the
# in-process re-login and its refusal in a worker, and the row dispatcher. The
# browser login itself is stubbed: no browser opens, nothing reaches a
# network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $script:Logins = [System.Collections.Generic.List[string]]::new()
    $script:Refuse = @{}
    $script:Fail = @{}
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    function New-Session([string]$HostName, [int]$Port = 9443, [string]$Tag = 'one') {
        return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = @{ Cookie = "JSESSIONID=sess-$Tag; XSRF-TOKEN=xsrf-$Tag"; 'X-XSRF-TOKEN' = "xsrf-$Tag" }; Kind = 'Cookie'; At = (Get-Date).ToString('o') }
    }
    # The browser login, stubbed: one session per call, counted per host; a
    # host listed in $script:Fail throws its message (the appliance down, the
    # browser closed).
    function Get-UagSamlSession {
        param([string]$HostName, [int]$Port = 9443, [string]$Browser, [switch]$SkipCertificateCheck)
        if (-not (Test-UiInteractive)) { throw "the SAML login for $HostName needs a console and a browser; run the script interactively" }
        $script:Logins.Add($HostName)
        if ($script:Fail.ContainsKey($HostName)) { throw $script:Fail[$HostName] }
        return (New-Session -HostName $HostName -Port $Port -Tag "$HostName-$($script:Logins.Count)")
    }
    # The web stub: /rest/v1/config/system answers 200 for a known cookie,
    # 401 for a host listed in $script:Refuse with the lead's cookie, and
    # 302 for a host whose session was "dropped" (the admin server restart).
    function Invoke-WebRequest {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $cookie = if ($Headers -and $Headers.ContainsKey('Cookie')) { [string]$Headers['Cookie'] } else { '' }
        $script:Calls.Add("$Method $Uri cookie=$cookie xsrf=$([string]$Headers['X-XSRF-TOKEN']) auth=$([string]$Headers['Authorization'])")
        $hostName = ([uri]"$Uri").Host
        if ($script:Refuse.ContainsKey("down:$hostName")) { throw "Connection refused: $hostName" }
        if ($script:Refuse.ContainsKey($hostName) -and $cookie -match $script:Refuse[$hostName]) { throw (New-StubHttpError -StatusCode 401) }
        if ($script:Refuse.ContainsKey("redirect:$hostName") -and $cookie -match $script:Refuse["redirect:$hostName"]) { throw (New-StubHttpError -StatusCode 302 -Location "https://${hostName}:9443/saml2/authenticate?registrationId=admin") }
        if ("$Uri" -match '/rest/v1/config/system$') { return New-StubResponse -Content '{"uagName":"x","quiesceMode":false}' }
        if ("$Uri" -match '/rest/v1/jwt/login$') { return New-StubResponse -Content '{"accessToken":"tok-saml-test","refreshToken":"r"}' }
        throw "STUB: unexpected $Method $Uri"
    }
    function Reset-Stub { $script:Calls.Clear(); $script:Logins.Clear(); $script:Refuse = @{}; $script:Fail = @{}; $script:Interactive = $true }
    function New-Row([string]$Name, [string]$Fqdn, [string]$AuthMode = 'SAML', [string]$IdpGroup = '') {
        return [pscustomobject]@{ Line = 2; Fqdn = $Fqdn; Name = $Name; Environment = 'Prod'; Port = 9443; IniFile = ''; Enabled = 'Y'; AuthMode = $AuthMode; IdpGroup = $IdpGroup; Order = $null; Pair = ''; NewName = '' }
    }
}

Describe 'ConvertTo-UagSamlHeaders (the Certificate Manager rule)' {
    It 'joins every cookie into one Cookie header, copies XSRF-TOKEN into X-XSRF-TOKEN and registers the values as secrets' {
        $h = ConvertTo-UagSamlHeaders -Cookies @(@{ name = 'JSESSIONID'; value = 'abc123' }, [pscustomobject]@{ name = 'XSRF-TOKEN'; value = 'tok-xyz' })
        $h['Cookie'] | Should -Be 'JSESSIONID=abc123; XSRF-TOKEN=tok-xyz'
        $h['X-XSRF-TOKEN'] | Should -Be 'tok-xyz'
        Protect-Text 'cookie abc123 and tok-xyz here' | Should -Not -Match 'abc123|tok-xyz'
    }
    It 'never registers a short cookie of another kind, so a common word stays readable in the run' {
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        $null = ConvertTo-UagSamlHeaders -Cookies @(@{ name = 'JSESSIONID'; value = 'abc123' }, @{ name = 'XSRF-TOKEN'; value = 'tok-xyz' }, @{ name = 'lang'; value = 'true' }, @{ name = 'theme'; value = 'en-US' }, @{ name = 'route'; value = 'node-0123456789' })
        $script:SecretValues | Should -Contain 'abc123'
        $script:SecretValues | Should -Contain 'tok-xyz'
        $script:SecretValues | Should -Contain 'node-0123456789' -Because 'a long value of any cookie is masked'
        $script:SecretValues | Should -Not -Contain 'true'
        $script:SecretValues | Should -Not -Contain 'en-US'
        Protect-Text 'quiesceMode=true as intended' | Should -Be 'quiesceMode=true as intended'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
    It 'refuses a browser session without the XSRF-TOKEN cookie' {
        { ConvertTo-UagSamlHeaders -Cookies @(@{ name = 'JSESSIONID'; value = 'abc' }) } | Should -Throw '*no XSRF-TOKEN cookie*'
        { ConvertTo-UagSamlHeaders -Cookies @() } | Should -Throw '*no XSRF-TOKEN cookie*'
    }
}

Describe 'Get-UagAuth -Mode SAML and Close-UagAuth' {
    It 'builds the auth object from a session: the headers copied, the host and port from the base URI, the re-login flag as given' {
        $s = New-Session -HostName 'uag1-adm.example.test' -Tag 'a'
        $a = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession $s -Browser 'chrome' -CanReauth -TimeoutSec 15
        $a.Mode | Should -Be 'SAML'
        $a.Headers['Cookie'] | Should -Be $s.Headers['Cookie']
        $a.Headers['X-XSRF-TOKEN'] | Should -Be 'xsrf-a'
        $a.Saml.HostName | Should -Be 'uag1-adm.example.test'; $a.Saml.Port | Should -Be 9443; $a.Saml.Browser | Should -Be 'chrome'; $a.Saml.CanReauth | Should -BeTrue; $a.Saml.Kind | Should -Be 'Cookie'
        $a.Headers['Cookie'] = 'changed'
        $s.Headers['Cookie'] | Should -Not -Be 'changed' -Because 'the auth object owns a copy of the headers'
        $b = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession $s
        $b.Saml.CanReauth | Should -BeFalse
    }
    It 'needs a session for SAML and a credential for JWT or Basic' {
        { Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML } | Should -Throw '*no SAML session*'
        { Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode JWT } | Should -Throw '*credential is needed*'
    }
    It 'sends the cookie and the XSRF token on a request and closes without an invalidate call' {
        Reset-Stub
        $a = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession (New-Session -HostName 'uag1-adm.example.test' -Tag 'b')
        $r = Invoke-UagAuthRequest -Auth $a -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/system' -TimeoutSec 15
        $r.StatusCode | Should -Be 200
        $script:Calls[0] | Should -Match 'cookie=JSESSIONID=sess-b; XSRF-TOKEN=xsrf-b xsrf=xsrf-b auth=$'
        Close-UagAuth -Auth $a
        @($script:Calls | Where-Object { $_ -match 'invalidate' }).Count | Should -Be 0
        $a.Headers['Cookie'] | Should -Not -BeNullOrEmpty -Because 'a SAML session is not closed by this script'
    }
}

Describe 'Invoke-UagAuthRequest with a dropped SAML session' {
    It 'opens the browser login again in-process after a 401 and retries once with the new cookies' {
        Reset-Stub
        $script:Refuse['uag1-adm.example.test'] = 'sess-old'
        $s = New-Session -HostName 'uag1-adm.example.test' -Tag 'old'
        $a = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession $s -CanReauth
        $r = Invoke-UagAuthRequest -Auth $a -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/system' -TimeoutSec 15
        $r.StatusCode | Should -Be 200
        $script:Logins | Should -Be @('uag1-adm.example.test')
        $script:Calls.Count | Should -Be 2
        $script:Calls[0] | Should -Match 'cookie=JSESSIONID=sess-old'
        $script:Calls[1] | Should -Match 'cookie=JSESSIONID=sess-uag1-adm.example.test-1'
        $a.Headers['X-XSRF-TOKEN'] | Should -Be 'xsrf-uag1-adm.example.test-1'
    }
    It 'treats a redirect to the login page as a dropped session too' {
        Reset-Stub
        $script:Refuse['redirect:uag1-adm.example.test'] = 'sess-old'
        $a = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession (New-Session -HostName 'uag1-adm.example.test' -Tag 'old') -CanReauth
        (Invoke-UagAuthRequest -Auth $a -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/system' -TimeoutSec 15).StatusCode | Should -Be 200
        $script:Logins.Count | Should -Be 1
    }
    It 'refuses the re-login in a parallel worker and names -ThrottleLimit 1' {
        Reset-Stub
        $script:Refuse['uag1-adm.example.test'] = 'sess-old'
        $a = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Mode SAML -SamlSession (New-Session -HostName 'uag1-adm.example.test' -Tag 'old')
        { Invoke-UagAuthRequest -Auth $a -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/system' -TimeoutSec 15 } | Should -Throw '*parallel worker cannot open a browser*ThrottleLimit 1*'
        $script:Logins.Count | Should -Be 0
        $script:Calls.Count | Should -Be 1
    }
}

Describe 'Get-UagSamlSessionMap (one login per IdpGroup, the reuse probe, the fallback)' {
    It 'logs in once for a group whose members accept the cookies and once per group otherwise' {
        Reset-Stub
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'dr'),
                  (New-Row 'UAG4' 'uag4-adm.example.test' 'JWT'), (New-Row 'UAG5' 'uag5-adm.example.test' 'SAML'))
        $map = . { Get-UagSamlSessionMap -Rows $rows -Browser 'chrome' -TimeoutSec 15 } 6>&1 | Where-Object { $_ -is [hashtable] }
        $script:Logins | Should -Be @('uag1-adm.example.test', 'uag3-adm.example.test', 'uag5-adm.example.test')
        @($map.Keys | Sort-Object) | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG5')
        $map['UAG2'].Headers['Cookie'] | Should -Be $map['UAG1'].Headers['Cookie'] -Because 'UAG2 accepted the lead cookies'
        $map['UAG2'].HostName | Should -Be 'uag2-adm.example.test'
        $map['UAG3'].Headers['Cookie'] | Should -Not -Be $map['UAG1'].Headers['Cookie']
        @($script:Calls | Where-Object { $_ -match '^GET https://uag2-adm[^ ]*/rest/v1/config/system' }).Count | Should -Be 1 -Because 'the reuse probe'
        @($script:Calls | Where-Object { $_ -match '^GET https://(uag1|uag3|uag5)-adm' }).Count | Should -Be 0 -Because 'the lead of a group is never probed'
    }
    It 'falls back to one login per appliance for the rest of a group after a refusal' {
        Reset-Stub
        $script:Refuse['uag2-adm.example.test'] = 'sess-uag1-adm'
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'lab'))
        $lines = . { $script:Map2 = Get-UagSamlSessionMap -Rows $rows -TimeoutSec 15 } 6>&1 3>&1 | ForEach-Object { "$_" }
        $script:Logins | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test', 'uag3-adm.example.test')
        ($lines -join "`n") | Should -Match 'UAG2\s+refuses\s+the\s+cookies\s+of\s+UAG1:\s+one\s+browser\s+login\s+per\s+appliance\s+for\s+the\s+rest\s+of\s+the\s+group'
        @($script:Calls | Where-Object { $_ -match '^GET https://uag3-adm' }).Count | Should -Be 0 -Because 'after a refusal the rest of the group is not probed'
        $script:Map2['UAG3'].Headers['X-XSRF-TOKEN'] | Should -Be 'xsrf-uag3-adm.example.test-3'
    }
    It 'fails the row of an unreachable lead, makes the next member the lead and keeps the rest of the fleet (0.7.1, seen live)' {
        Reset-Stub
        $script:Fail['uag1-adm.example.test'] = "Cannot connect to 'uag1-adm.example.test' on port 9443. Check the hostname and network connectivity."
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'lab'))
        $lines = . { $script:Map3 = Get-UagSamlSessionMap -Rows $rows -TimeoutSec 15 } 6>&1 3>&1 | ForEach-Object { "$_" }
        $script:Logins | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test') -Because 'UAG3 accepted the cookies of the new lead UAG2'
        $script:Map3['UAG1'].Kind | Should -Be 'failed'; $script:Map3['UAG1'].Error | Should -Match 'Cannot connect'
        $script:Map3['UAG2'].Kind | Should -Be 'Cookie'
        $script:Map3['UAG3'].Headers['Cookie'] | Should -Be $script:Map3['UAG2'].Headers['Cookie']
        ($lines -join "`n") | Should -Match 'UAG1:\s+the\s+browser\s+login\s+failed\s+\(Cannot\s+connect'
        ($lines -join "`n") | Should -Match '1\s+of\s+3\s+appliance\(s\)\s+without\s+a\s+session'
        @($script:Calls | Where-Object { $_ -match '^GET https://uag3-adm[^ ]*/rest/v1/config/system' }).Count | Should -Be 1 -Because 'UAG3 was probed with the new lead''s cookies'
        @($script:Calls | Where-Object { $_ -match '^GET https://uag1-adm' }).Count | Should -Be 0
    }
    It 'treats a probe which cannot reach the appliance as a refusal and reports the failed login against the row only' {
        Reset-Stub
        $script:Refuse['down:uag2-adm.example.test'] = $true
        $script:Fail['uag2-adm.example.test'] = "Cannot connect to 'uag2-adm.example.test' on port 9443. Check the hostname and network connectivity."
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'lab'))
        $map = . { Get-UagSamlSessionMap -Rows $rows -TimeoutSec 15 } 6>&1 3>&1 | Where-Object { $_ -is [hashtable] }
        $script:Logins | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test', 'uag3-adm.example.test')
        $map['UAG1'].Kind | Should -Be 'Cookie'; $map['UAG2'].Kind | Should -Be 'failed'; $map['UAG3'].Kind | Should -Be 'Cookie'
        $map['UAG3'].Headers['Cookie'] | Should -Not -Be $map['UAG1'].Headers['Cookie'] -Because 'after the refusal the rest of the group logs in on its own'
    }
    It 'returns an empty map without SAML rows and refuses to run without a console' {
        Reset-Stub
        (Get-UagSamlSessionMap -Rows @((New-Row 'UAG4' 'uag4-adm.example.test' 'JWT')) -TimeoutSec 15).Count | Should -Be 0
        $script:Interactive = $false
        { Get-UagSamlSessionMap -Rows @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML')) -TimeoutSec 15 } | Should -Throw '*needs a console*'
        $script:Logins.Count | Should -Be 0
    }
    It 'flattens the map into plain tables a parallel worker can carry' {
        $m = @{ UAG1 = (New-Session -HostName 'uag1-adm.example.test' -Tag 't') }
        $t = ConvertTo-UagSamlSessionTable -Map $m
        $t['UAG1'] | Should -BeOfType [hashtable]
        $t['UAG1'].Headers | Should -BeOfType [hashtable]
        $t['UAG1'].Headers['X-XSRF-TOKEN'] | Should -Be 'xsrf-t'; $t['UAG1'].Port | Should -Be 9443; $t['UAG1'].Kind | Should -Be 'Cookie'; $t['UAG1'].Error | Should -Be ''
        (ConvertTo-UagSamlSessionTable -Map $null).Count | Should -Be 0
        $f = ConvertTo-UagSamlSessionTable -Map @{ UAG2 = [pscustomobject]@{ HostName = 'uag2-adm.example.test'; Port = 9443; Headers = @{}; Kind = 'failed'; At = 'x'; Error = 'Cannot connect' } }
        $f['UAG2'].Kind | Should -Be 'failed'; $f['UAG2'].Error | Should -Be 'Cannot connect'; $f['UAG2'].Headers.Count | Should -Be 0
    }
}

Describe 'Open-UagRowAuth (every row function opens its session here)' {
    It 'uses the prologue session for a SAML row, with the re-login allowed in-process only' {
        Reset-Stub
        $table = ConvertTo-UagSamlSessionTable -Map @{ UAG1 = (New-Session -HostName 'uag1-adm.example.test' -Tag 'p') }
        $row = New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'
        $a = Open-UagRowAuth -Row $row -Context @{ SamlSessions = $table; TimeoutSec = 15; SkipCertificateCheck = $false; Browser = 'edge'; InProcess = $true }
        $a.Mode | Should -Be 'SAML'; $a.BaseUri | Should -Be 'https://uag1-adm.example.test:9443'; $a.Saml.CanReauth | Should -BeTrue; $a.Saml.Browser | Should -Be 'edge'
        $w = Open-UagRowAuth -Row $row -Context @{ SamlSessions = $table; TimeoutSec = 15; SkipCertificateCheck = $false }
        $w.Saml.CanReauth | Should -BeFalse
        { Open-UagRowAuth -Row (New-Row 'UAG9' 'uag9-adm.example.test' 'SAML') -Context @{ SamlSessions = $table; TimeoutSec = 15; SkipCertificateCheck = $false } } | Should -Throw '*no SAML session for UAG9*'
        $script:Logins.Count | Should -Be 0 -Because 'the dispatcher never opens a browser'
    }
    It 'refuses a row whose prologue login failed, with the reason, and never opens a browser' {
        Reset-Stub
        $table = ConvertTo-UagSamlSessionTable -Map @{ UAG3 = [pscustomobject]@{ HostName = 'uag3-adm.example.test'; Port = 9443; Headers = @{}; Kind = 'failed'; At = 'x'; Error = "Cannot connect to 'uag3-adm.example.test' on port 9443." } }
        { Open-UagRowAuth -Row (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'lab') -Context @{ SamlSessions = $table; TimeoutSec = 15; SkipCertificateCheck = $false; InProcess = $true } } | Should -Throw '*the SAML login of UAG3 failed before the fleet loop: Cannot connect*'
        $script:Logins.Count | Should -Be 0
    }
    It 'logs the local admin in for a JWT row and sends the Basic header for a Basic row' {
        Reset-Stub
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Pw-for-test-1!' -AsPlainText -Force))
        $j = Open-UagRowAuth -Row (New-Row 'UAG4' 'uag4-adm.example.test' '') -Context @{ Credential = $cred; TimeoutSec = 15; SkipCertificateCheck = $false }
        $j.Mode | Should -Be 'JWT'; $j.Headers['Authorization'] | Should -Be 'Bearer tok-saml-test'
        $b = Open-UagRowAuth -Row (New-Row 'UAG4' 'uag4-adm.example.test' 'Basic') -Context @{ Credential = $cred; TimeoutSec = 15; SkipCertificateCheck = $false }
        $b.Mode | Should -Be 'Basic'; $b.Headers['Authorization'] | Should -Match '^Basic '
        Protect-Text $b.Headers['Authorization'] | Should -Not -Match 'Basic [A-Za-z0-9+/=]{8,}'
    }
}

Describe 'Open-UagNewApplianceAuth (0.7.2: one browser login per replacement, reused by every step of its row)' {
    It 'logs in once on a replacement whose admin SAML is on and hands the same session to the next step' {
        Reset-Stub
        $script:UagNewSamlSessions = @{}
        $plan = [pscustomobject]@{ Name = 'UAG1'; VerifyTarget = '198.51.100.21'; Port = 9443 }
        $ctx = @{ Browser = ''; TimeoutSec = 15; SkipCertificateCheck = $false }
        $a1 = Open-UagNewApplianceAuth -Plan $plan -Context $ctx -AdminSamlOn $true 6> $null
        $a2 = Open-UagNewApplianceAuth -Plan $plan -Context $ctx -AdminSamlOn $true 6> $null
        $script:Logins | Should -Be @('198.51.100.21')
        $a1.Mode | Should -Be 'SAML'; $a1.Saml.CanReauth | Should -BeTrue
        $a2.Headers['Cookie'] | Should -Be $a1.Headers['Cookie']
        $script:UagNewSamlSessions.ContainsKey('UAG1') | Should -BeTrue
        $other = [pscustomobject]@{ Name = 'UAG2'; VerifyTarget = '198.51.100.22'; Port = 9443 }
        $null = Open-UagNewApplianceAuth -Plan $other -Context $ctx -AdminSamlOn $true 6> $null
        $script:Logins.Count | Should -Be 2 -Because 'another replacement is another login'
    }
    It 'uses the local admin otherwise: the deploy credential, or the cycle''s NewCredential when present' {
        Reset-Stub
        $plan = [pscustomobject]@{ Name = 'UAG1'; VerifyTarget = '198.51.100.21'; Port = 9443 }
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Pw-for-test-1!' -AsPlainText -Force))
        $j = Open-UagNewApplianceAuth -Plan $plan -Context @{ Credential = $cred; TimeoutSec = 15; SkipCertificateCheck = $false } -AdminSamlOn $false
        $j.Mode | Should -Be 'JWT'; $j.Headers['Authorization'] | Should -Be 'Bearer tok-saml-test'
        $script:Logins.Count | Should -Be 0
    }
}

Describe 'Select-UagRowsForSamlLogin (0.7.1: a resume signs in only for the rows still to do)' {
    It 'keeps every row on a fresh run and drops the rows the loop will skip on a resume' {
        $run = Join-Path ([IO.Path]::GetTempPath()) "uad-saml-sel-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $present = Join-Path $run 'uag1.json'; Set-Content -LiteralPath $present -Value '{}'
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG3' 'uag3-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG4' 'uag4-adm.example.test' 'SAML' 'lab'))
        $null = Write-UagState -RunDir $run -Row $rows[0] -State 'exported' -Step 'export' -Result 'ok' -Detail 'ok' -Files @($present)
        $null = Write-UagState -RunDir $run -Row $rows[1] -State 'exported' -Step 'export' -Result 'ok' -Detail 'ok' -Files @((Join-Path $run 'gone.json'))
        $null = Write-UagState -RunDir $run -Row $rows[2] -State 'failed' -Step 'export' -Result 'failed' -Detail 'x' -ErrorText 'x'
        try {
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Export' -RunDir $run -Resuming $false).Name | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4')
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Export' -RunDir $run -Resuming $true).Name | Should -Be @('UAG2', 'UAG3', 'UAG4') -Because 'UAG1 is exported with its file present; UAG2 lost its file; UAG3 failed; UAG4 has no state'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true).Name | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4') -Because 'exported is not done for a side-by-side cycle (its cut-over quiesces the old appliance)'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true).Name | Should -Be @('UAG3', 'UAG4') -Because 'in place the old appliance is shut down after its export (0.8.5): UAG1 and UAG2 are past it, UAG3 failed its export, UAG4 has no state'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $false -InPlace $true).Name | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4') -Because 'a fresh run signs in for every row'
            # 0.9.0: with -DrainSeconds the in-place shutdown quiesces the old appliance through the row's session first.
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true -DrainSeconds 60).Name | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4') -Because 'UAG1 and UAG2 are exported but not yet shut down: the drain needs their session'
            $null = Write-UagState -RunDir $run -Row $rows[0] -Step 'shutdown' -Result 'ok' -Detail 'powered off'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true -DrainSeconds 60).Name | Should -Be @('UAG2', 'UAG3', 'UAG4') -Because 'UAG1 is shut down: nothing left to quiesce'
            $null = Write-UagState -RunDir $run -Row $rows[0] -Step 'restore' -Result 'ok' -Detail 'powered on again'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true -DrainSeconds 60).Name | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4') -Because 'a restore powered UAG1 on again: the shutdown and its drain run again'
            @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true).Name | Should -Be @('UAG3', 'UAG4') -Because 'without -DrainSeconds the 0.8.5 rule stands'
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'leaves an empty array when every row is done, and the prologue takes it without a prompt (0.7.2)' {
        Reset-Stub
        $run = Join-Path ([IO.Path]::GetTempPath()) "uad-saml-sel-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $present = Join-Path $run 'done.json'; Set-Content -LiteralPath $present -Value '{}'
        $rows = @((New-Row 'UAG1' 'uag1-adm.example.test' 'SAML' 'lab'), (New-Row 'UAG2' 'uag2-adm.example.test' 'SAML' 'lab'))
        foreach ($r in $rows) { $null = Write-UagState -RunDir $run -Row $r -State 'exported' -Step 'export' -Result 'ok' -Detail 'ok' -Files @($present) }
        try {
            $left = @(Select-UagRowsForSamlLogin -Rows $rows -Mode 'Export' -RunDir $run -Resuming $true)
            $left.Count | Should -Be 0
            (Get-UagSamlSessionMap -Rows $left -TimeoutSec 15).Count | Should -Be 0
            $script:Logins.Count | Should -Be 0
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
