# The guarded request, the structure check,
# redaction on parsed JSON, the read-back comparison and the stats parser.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    Initialize-UiStyle
    $script:Calls = [System.Collections.Generic.List[hashtable]]::new()
}

Describe 'Invoke-UagRequest' {
    BeforeEach { $script:Calls.Clear() }
    It 'never follows a redirect: -MaximumRedirection 0 is passed on every call' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add(@{ Uri = $Uri; Method = $Method; MaxRedir = $MaximumRedirection; Accept = $Headers['Accept'] })
            New-StubResponse -Content '{"a":1}' }
        $null = Invoke-UagRequest -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings' -Headers @{ Authorization = 'Basic x' }
        $script:Calls[0].MaxRedir | Should -Be 0
        $script:Calls[0].Accept | Should -Be 'application/json'
    }
    It 'treats a 302 on GET as a failure naming the Location, and does not follow it' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add(@{ Uri = $Uri }); throw (New-StubHttpError -StatusCode 302 -Location 'https://uag1.example.test:9443/admin/login') }
        { Invoke-UagRequest -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings' -Headers @{} } |
            Should -Throw -ExpectedMessage '*REDIRECT*302*admin/login*'
        $script:Calls.Count | Should -Be 1
    }
    It 'treats a 302 on PUT as a failure and sends the body once only' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add(@{ Uri = $Uri; Method = $Method; Body = $Body }); throw (New-StubHttpError -StatusCode 302 -Location 'https://elsewhere.example.test/') }
        { Invoke-UagRequest -Method PUT -Uri 'https://uag1.example.test:9443/rest/v1/config/settings' -Headers @{} -Body '{"x":1}' } | Should -Throw -ExpectedMessage '*REDIRECT*'
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Method | Should -Be 'PUT'
    }
    It 'refuses a 200 whose Content-Type is text/html (a login page)' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            New-StubResponse -ContentType 'text/html;charset=UTF-8' -Content (Get-FixtureText 'xml/login.html') }
        { Invoke-UagRequest -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings' -Headers @{} } | Should -Throw -ExpectedMessage '*Content-Type*text/html*'
    }
    It 'reports a 401 with the local-admin hint and masks the error body' {
        Register-Secret 'Sup3rSecretPw!'
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            throw (New-StubHttpError -StatusCode 401 -Body '{"error":"bad Sup3rSecretPw!"}') }
        $err = { Invoke-UagRequest -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings' -Headers @{} } | Should -Throw -PassThru
        $err.Exception.Message | Should -Match 'HTTP 401'
        $err.Exception.Message | Should -Match 'local admin'
        $err.Exception.Message | Should -Not -Match 'Sup3rSecretPw'
    }
    It 'returns the body text with a leading BOM removed' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            New-StubResponse -ContentType 'text/plain' -Content ([char]0xFEFF + "[General]`nname=`n") }
        $r = Invoke-UagRequest -Method GET -Uri 'https://u/rest/v1/config/settings?format=INI' -Headers @{} -Accept '*/*' -ExpectContentType ''
        $r.Content | Should -Match '^\[General\]'
    }
    It 'sends the PUT body as UTF-8 bytes with the JSON content type' {
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add(@{ Body = $Body; ContentType = $ContentType }); New-StubResponse -Content '{}' }
        $null = Invoke-UagRequest -Method PUT -Uri 'https://u/rest/v1/config/settings' -Headers @{} -Body '{"b":"ü"}'
        $script:Calls[0].Body | Should -BeOfType [byte]
        [Text.Encoding]::UTF8.GetString($script:Calls[0].Body) | Should -Be '{"b":"ü"}'
        $script:Calls[0].ContentType | Should -Match '^application/json'
    }
}

Describe 'JWT authentication (no password on every request)' {
    BeforeAll {
        $script:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        $script:JwtCalls = [System.Collections.Generic.List[hashtable]]::new()
        $script:JwtFeed = [System.Collections.Generic.Queue[object]]::new()
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:JwtCalls.Add(@{ Uri = "$Uri"; Method = "$Method"; Auth = [string]$Headers['Authorization']; Body = $(if ($Body) { [Text.Encoding]::UTF8.GetString($Body) } else { '' }); ContentType = "$ContentType" })
            if ($script:JwtFeed.Count -gt 0) { $item = $script:JwtFeed.Dequeue(); if ($item -is [System.Management.Automation.ErrorRecord]) { throw $item }; return $item }
            if ("$Uri" -like '*/rest/v1/jwt/login') { return New-StubResponse -Content '{"accessToken":"tok-abc123xyz","refreshToken":"ref-1"}' }
            if ("$Uri" -like '*/rest/v1/jwt/invalidate') { return New-StubResponse -ContentType 'text/plain' -Content '' }
            return New-StubResponse -Content '{"ok":true}' }
    }
    BeforeEach { $script:JwtCalls.Clear(); $script:JwtFeed.Clear() }
    It 'logs in once with the password in the JSON body and uses a bearer token afterwards' {
        $auth = Get-UagAuth -BaseUri 'https://uag1.example.test:9443' -Credential $script:Cred
        $auth.Mode | Should -Be 'JWT'
        $auth.Headers['Authorization'] | Should -Be 'Bearer tok-abc123xyz'
        $script:JwtCalls.Count | Should -Be 1
        $script:JwtCalls[0].Method | Should -Be 'POST'
        $script:JwtCalls[0].Uri | Should -Be 'https://uag1.example.test:9443/rest/v1/jwt/login'
        $script:JwtCalls[0].Auth | Should -Be ''
        $b = $script:JwtCalls[0].Body | ConvertFrom-Json
        $b.username | Should -Be 'admin'; $b.password | Should -Be 'Sup3rSecretPw!'; $b.refreshTokenExpiryInHours | Should -Be 3
        $null = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings'
        $script:JwtCalls[1].Auth | Should -Be 'Bearer tok-abc123xyz'
        $script:JwtCalls[1].Body | Should -Be ''
        Protect-Text 'token tok-abc123xyz and password Sup3rSecretPw!' | Should -Be 'token ******** and password ********'
    }
    It 'invalidates the token at the end and forgets it' {
        $auth = Get-UagAuth -BaseUri 'https://uag1.example.test:9443' -Credential $script:Cred
        Close-UagAuth -Auth $auth
        $last = $script:JwtCalls[$script:JwtCalls.Count - 1]
        $last.Method | Should -Be 'DELETE'; $last.Uri | Should -Be 'https://uag1.example.test:9443/rest/v1/jwt/invalidate'; $last.Auth | Should -Be 'Bearer tok-abc123xyz'
        $auth.Token | Should -Be ''
        $auth.Headers.ContainsKey('Authorization') | Should -BeFalse
    }
    It 'logs in again once on a 401 and retries the call' {
        $auth = Get-UagAuth -BaseUri 'https://uag1.example.test:9443' -Credential $script:Cred
        $script:JwtFeed.Enqueue((New-StubHttpError -StatusCode 401))
        $script:JwtFeed.Enqueue((New-StubResponse -Content '{"accessToken":"tok-second"}'))
        $script:JwtFeed.Enqueue((New-StubResponse -Content '{"ok":true}'))
        $r = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/monitor/stats' -ExpectContentType ''
        $r.StatusCode | Should -Be 200
        $auth.Headers['Authorization'] | Should -Be 'Bearer tok-second'
        $auth.Logins | Should -Be 2
        ($script:JwtCalls | Where-Object { $_.Method -eq 'POST' }).Count | Should -Be 2
    }
    It 'explains a refused login, a missing endpoint and a SAML redirect' {
        $script:JwtFeed.Enqueue((New-StubHttpError -StatusCode 401))
        { Get-UagAuth -BaseUri 'https://u:9443' -Credential $script:Cred } | Should -Throw -ExpectedMessage '*login refused*local admin is disabled*'
        $script:JwtFeed.Enqueue((New-StubHttpError -StatusCode 404))
        { Get-UagAuth -BaseUri 'https://u:9443' -Credential $script:Cred } | Should -Throw -ExpectedMessage '*-AuthMode Basic*'
        $script:JwtFeed.Enqueue((New-StubHttpError -StatusCode 302 -Location 'https://u:9443/login/saml2/sso/admin'))
        { Get-UagAuth -BaseUri 'https://u:9443' -Credential $script:Cred } | Should -Throw -ExpectedMessage '*SAML login page*'
        $script:JwtFeed.Enqueue((New-StubResponse -Content '{"refreshToken":"only"}'))
        { Get-UagAuth -BaseUri 'https://u:9443' -Credential $script:Cred } | Should -Throw -ExpectedMessage '*carries no accessToken*'
    }
    It '-AuthMode Basic sends no login and uses the Basic header on every request' {
        $auth = Get-UagAuth -BaseUri 'https://uag1.example.test:9443' -Credential $script:Cred -Mode Basic
        $script:JwtCalls.Count | Should -Be 0
        $auth.Headers['Authorization'] | Should -Match '^Basic '
        $null = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri 'https://uag1.example.test:9443/rest/v1/config/settings'
        $script:JwtCalls[0].Auth | Should -Match '^Basic '
        Close-UagAuth -Auth $auth
        $script:JwtCalls.Count | Should -Be 1
    }
}

Describe 'Test-UagSettingsStructure' {
    It 'accepts the fixture aggregate' {
        $r = Test-UagSettingsStructure -Json (Get-FixtureText 'json/settings-uag1.json')
        $r.Ok | Should -BeTrue
        $r.Object.systemSettings.uagName | Should -Be 'UAG1'
    }
    It 'rejects <Case>' -ForEach @(
        @{ Case = 'null';         Json = 'null' }
        @{ Case = 'a number';     Json = '42' }
        @{ Case = 'a string';     Json = '"text"' }
        @{ Case = 'an array';     Json = '[]' }
        @{ Case = 'an empty object'; Json = '{}' }
        @{ Case = 'a lone edgeServiceSettingsList'; Json = '{"edgeServiceSettingsList":{}}' }
        @{ Case = 'HTML';         Json = '<html>login</html>' }
        @{ Case = 'an empty body'; Json = '' }
    ) {
        (Test-UagSettingsStructure -Json $Json).Ok | Should -BeFalse
    }
    It 'names the missing pieces' {
        $r = Test-UagSettingsStructure -Json (Get-FixtureText 'json/not-an-aggregate.json')
        $r.Problems -join ';' | Should -Match 'systemSettings is missing'
        $r.Problems -join ';' | Should -Match 'known aggregate keys'
    }
}

Describe 'Identity and flags' {
    It 'reads uagName, ip0 and ip1' {
        $o = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $id = Get-UagIdentity $o
        $id.UagName | Should -Be 'UAG1'; $id.Ip0 | Should -Be '192.0.2.10'; $id.Ip1 | Should -Be '198.51.100.10'
    }
    It 'reads quiesceMode and adminSAMLSettings.enable' {
        $o = (Get-FixtureText 'json/settings-uag2-quiesced-saml.json') | ConvertFrom-Json
        Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode' | Should -BeTrue
        Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable' | Should -BeTrue
        Get-UagSettingsFlag -Settings $o -Path 'systemSettings.missing' | Should -BeNullOrEmpty
    }
}

Describe 'Redaction' {
    It 'replaces only the values of the explicit key list, at any depth' {
        $o = (Get-FixtureText 'json/settings-uag2-quiesced-saml.json') | ConvertFrom-Json
        $o.systemSettings | Add-Member -NotePropertyName adminPasswordExpirationDays -NotePropertyValue 90
        $n = Protect-UagSettings -Object $o
        $n | Should -Be 1
        $o.kerberosKeyTabSettingsList.kerberosKeyTabSettings[0].keyTab | Should -Be '[REDACTED]'
        $o.systemSettings.adminPasswordExpirationDays | Should -Be 90
        $o.adminSAMLSettings.entityId | Should -Be 'https://idp.example.test'
    }
    It 'keeps the JSON valid when a value holds an escaped quote' {
        $o = '{"systemSettings":{"uagName":"x"},"edgeServiceSettingsList":{"edgeServiceSettingsList":[{"apiServerPassword":"ab\"cd"}]}}' | ConvertFrom-Json
        $null = Protect-UagSettings -Object $o
        { $o | ConvertTo-Json -Depth 10 | ConvertFrom-Json } | Should -Not -Throw
    }
    It 'the import check finds [REDACTED] only as a secret value, not in text' {
        $bad = (Get-FixtureText 'json/redacted.json') | ConvertFrom-Json
        @(Test-UagRedactedValues -Object $bad) | Should -Be @('edgeServiceSettingsList.edgeServiceSettingsList[0].apiServerPassword')
        $banner = '{"systemSettings":{"uagName":"x","adminDisclaimerText":"files marked [REDACTED] are public"},"edgeServiceSettingsList":{}}' | ConvertFrom-Json
        @(Test-UagRedactedValues -Object $banner).Count | Should -Be 0
    }
}

Describe 'Compare-UagSettings (read-back)' {
    It 'is empty for an equal read-back and ignores warnMessages and hasErrorHappened' {
        $a = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $b = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $b.hasErrorHappened = $true
        $b.systemSettings.warnMessages = [pscustomobject]@{ UAGW00384 = 'General Settings could not be modified' }
        @(Compare-UagSettings -Sent $a -Stored $b).Count | Should -Be 0
    }
    It 'lists a changed value, a dropped list item and a dropped key by path' {
        $a = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $b = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $b.systemSettings.sshEnabled = $false
        $b.systemSettings.allowedHostHeaderValues = @('uag1.example.test')
        $b.systemSettings.PSObject.Properties.Remove('fipsEnabled')
        $d = @(Compare-UagSettings -Sent $a -Stored $b)
        $d | Should -Contain 'systemSettings.sshEnabled: True -> False'
        $d | Should -Contain 'systemSettings.allowedHostHeaderValues[1]: uag1-adm.example.test -> <absent>'
        $d | Should -Contain 'systemSettings.fipsEnabled: False -> <absent>'
    }
}

Describe 'ConvertFrom-UagStats' {
    It 'reads the version and every edgeServiceStatus/status' {
        $s = ConvertFrom-UagStats -Xml (Get-FixtureText 'xml/stats-running.xml')
        $s.Version | Should -Be '26.09.0'
        $s.Services.Count | Should -Be 2
        @($s.Services | Where-Object Status -ne 'RUNNING').Count | Should -Be 0
    }
    It 'sees a NOT_RUNNING service' {
        $s = ConvertFrom-UagStats -Xml (Get-FixtureText 'xml/stats-partial.xml')
        @($s.Services | Where-Object Status -ne 'RUNNING').Node | Should -Be 'tunnelGatewayEdgeServiceStats'
    }
    It 'rejects HTML and another root' {
        { ConvertFrom-UagStats -Xml (Get-FixtureText 'xml/login.html') } | Should -Throw
        { ConvertFrom-UagStats -Xml '<other/>' } | Should -Throw -ExpectedMessage '*accessPointStatusAndStats*'
    }
}

Describe 'Secrets and files' {
    It 'masks a registered secret and the Basic header in text' {
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        $h = Get-UagBasicHeader -Credential $cred
        $h.Authorization | Should -Match '^Basic '
        Protect-Text "pw=Sup3rSecretPw! hdr=$($h.Authorization)" | Should -Be 'pw=******** hdr=Basic ********'
    }
    It 'writes BOM-less UTF-8 and reads a BOM file back without the BOM' {
        $p = Join-Path ([IO.Path]::GetTempPath()) ("uag-" + [guid]::NewGuid().ToString('n') + '.txt')
        try {
            Write-Utf8File -Path $p -Text 'Grüße'
            $bytes = [IO.File]::ReadAllBytes($p)
            $bytes[0] | Should -Not -Be 0xEF
            [IO.File]::WriteAllText($p, 'x', [Text.UTF8Encoding]::new($true))
            Read-Utf8File -Path $p | Should -BeExactly 'x'
        } finally { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Protect-UagIniText (INI side)' {
    It 'redacts only password, secret and passphrase lines' {
        $ini = "[General]`nname=UAG1`napiServerPassword=*****`nadminPasswordExpirationDays=90`npasswordPolicyMinLen=8`nsshPasswordAccessEnabled=true`n[RADIUSAuth]`nsharedSecret=abc`nradiusCustomPassphraseHint=hint`n"
        $out = Protect-UagIniText -Text $ini
        $out | Should -Match '(?m)^apiServerPassword=\[REDACTED\]$'
        $out | Should -Match '(?m)^sharedSecret=\[REDACTED\]$'
        $out | Should -Match '(?m)^adminPasswordExpirationDays=90$'
        $out | Should -Match '(?m)^passwordPolicyMinLen=8$'
        $out | Should -Match '(?m)^sshPasswordAccessEnabled=true$'
        $out | Should -Match '(?m)^radiusCustomPassphraseHint=hint$'
    }
}

Describe 'Get-UagConnectionHint (workbook Fqdn)' {
    It 'adds the management-interface hint on a connection failure only' {
        Get-UagConnectionHint -Message 'GET https://x failed: No such host is known.' | Should -Match 'MANAGEMENT interface'
        Get-UagConnectionHint -Message 'The operation has timed out.' | Should -Match 'ip1 on a two- or three-NIC'
        Get-UagConnectionHint -Message 'HTTP 401: GET https://x failed' | Should -Be ''
        Get-UagConnectionHint -Message 'REDIRECT: GET https://x answered HTTP 302' | Should -Be ''
    }
}
