# UAG-Automated-Deploy.ps1: the file search, the identity match, the settle
# poll and the quiesceMode of an import.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    Initialize-UiStyle
    $script:Tree = Join-Path ([IO.Path]::GetTempPath()) ("uag-json-" + [guid]::NewGuid().ToString('n'))
    foreach ($d in 'Prod', 'backup', 'run1', 'run2', 'run2/backup') { $null = New-Item -ItemType Directory -Path (Join-Path $script:Tree $d) -Force }
    $agg = Get-FixtureText 'json/settings-uag1.json'
    [IO.File]::WriteAllText((Join-Path $script:Tree 'backup' 'UAG1.json'), $agg)
    [IO.File]::WriteAllText((Join-Path $script:Tree 'run1' 'UAG2.json'), $agg)
    [IO.File]::WriteAllText((Join-Path $script:Tree 'run2' 'UAG2.json'), $agg)
    [IO.File]::WriteAllText((Join-Path $script:Tree 'run2' 'backup' 'UAG2.json'), $agg)
    [IO.File]::WriteAllText((Join-Path $script:Tree 'Prod' 'UAG3.json'), $agg)
    $SkipCertificateCheck = $false
    $script:RequestTimeout = 30
}
AfterAll { Remove-Item -LiteralPath $script:Tree -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Find-UagJsonFile' {
    It 'never picks a file under a backup folder' {
        Find-UagJsonFile -Folder $script:Tree -SafeName 'UAG1' -SafeEnv 'Prod' | Should -BeNullOrEmpty
    }
    It 'reports every recursive match so the caller can refuse without -AllowNewest' {
        $f = Find-UagJsonFile -Folder $script:Tree -SafeName 'UAG2' -SafeEnv 'Prod'
        $f.Others.Count | Should -Be 1
        @($f.Path) + $f.Others | ForEach-Object { $_ | Should -Not -Match 'backup' }
    }
    It 'prefers the Environment subfolder' {
        (Find-UagJsonFile -Folder $script:Tree -SafeName 'UAG3' -SafeEnv 'Prod').Path | Should -Be (Join-Path $script:Tree 'Prod' 'UAG3.json')
    }
}

Describe 'Compare-UagIdentity' {
    It 'is empty for the same appliance and names each differing field' {
        $a = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $b = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        @(Compare-UagIdentity -FileSettings $a -LiveSettings $b).Count | Should -Be 0
        $b.systemSettings.uagName = 'UAG4'; $b.generalSettings.ip0 = '192.0.2.40'
        $d = @(Compare-UagIdentity -FileSettings $a -LiveSettings $b)
        $d.Count | Should -Be 2
        $d[0] | Should -Match "uagname: file 'UAG1' / appliance 'UAG4'"
    }
}

Describe 'Wait-UagSettled' {
    BeforeAll {
        $script:Feed = [System.Collections.Generic.Queue[object]]::new()
        $script:Slept = 0
        function Start-Sleep { param($Seconds) $script:Slept += $Seconds }
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($script:Feed.Count -eq 0) { throw 'feed exhausted' }
            $item = $script:Feed.Dequeue()
            if ($item -is [System.Management.Automation.ErrorRecord]) { throw $item }
            if ($item -is [string] -and $item -eq 'down') { throw [System.Net.Http.HttpRequestException]::new('Connection refused') }
            return $item }
        $script:Hdr = @{ Authorization = 'Basic x' }
        $script:Auth = [pscustomobject]@{ BaseUri = 'https://uag1.example.test:9443'; Mode = 'Basic'; User = 'admin'; Credential = $null; Headers = $script:Hdr; Token = ''; TimeoutSec = 30; SkipCertificateCheck = $false; Logins = 0 }
    }
    BeforeEach { $script:Feed.Clear(); $script:Slept = 0 }
    It 'returns true after the stable count of all-RUNNING polls, counting restarts from zero' {
        foreach ($x in 'down', (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-partial.xml')),
                       (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')),
                       (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-partial.xml')),
                       (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')),
                       (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml'))) { $script:Feed.Enqueue($x) }
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 -ExpectedServices 2 | Should -BeTrue
        $script:Feed.Count | Should -Be 0
        $script:Slept | Should -Be 50
    }
    It 'returns false when the timeout passes before the services settle' {
        for ($i = 0; $i -lt 50; $i++) { $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-partial.xml'))) }
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 0 -Stable 2 -PollSeconds 10 | Should -BeFalse
    }
    It 'stops at once on a redirect (the import disabled the local admin)' {
        $script:Feed.Enqueue((New-StubHttpError -StatusCode 302 -Location 'https://uag1.example.test:9443/login/saml2/sso/admin'))
        { Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 } |
            Should -Throw -ExpectedMessage '*adminreset --adminSaml*'
    }
    It 'treats a non-stats 200 (login HTML) as not settled' {
        $script:Feed.Enqueue((New-StubResponse -ContentType 'text/html' -Content (Get-FixtureText 'xml/login.html')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 -ExpectedServices 2 | Should -BeTrue
        $script:Slept | Should -Be 20
    }
    It 'never counts an empty stats document as settled while the body enables services' {
        for ($i = 0; $i -lt 10; $i++) { $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-empty.xml'))) }
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 0 -Stable 2 -PollSeconds 10 -ExpectedServices 1 | Should -BeFalse
        $script:Feed.Clear()
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-empty.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 -ExpectedServices 2 | Should -BeTrue
        $script:Feed.Count | Should -Be 0
    }
    It 'logs in again when the token died with the admin service (JWT) and goes on polling' {
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        $jwt = [pscustomobject]@{ BaseUri = 'https://uag1.example.test:9443'; Mode = 'JWT'; User = 'admin'; Credential = $cred; Headers = @{ Authorization = 'Bearer old' }; Token = 'old'; TimeoutSec = 30; SkipCertificateCheck = $false; Logins = 1 }
        $script:Feed.Enqueue((New-StubHttpError -StatusCode 401))
        $script:Feed.Enqueue((New-StubResponse -Content '{"accessToken":"tok-new"}'))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')))
        Wait-UagSettled -Auth $jwt -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 -ExpectedServices 2 | Should -BeTrue
        $jwt.Headers['Authorization'] | Should -Be 'Bearer tok-new'
        $script:Feed.Count | Should -Be 0
    }
    It 'settles on an empty stats document only when the body enables no service' {
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-empty.xml')))
        $script:Feed.Enqueue((New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-empty.xml')))
        Wait-UagSettled -Auth $script:Auth -TimeoutMinutes 5 -Stable 2 -PollSeconds 10 -ExpectedServices 0 | Should -BeTrue
    }
}

Describe 'Get-UagEnabledServiceCount' {
    It 'counts the enabled edge services of the body' {
        Get-UagEnabledServiceCount -Settings ((Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json) | Should -Be 1
        Get-UagEnabledServiceCount -Settings ((Get-FixtureText 'json/settings-uag2-quiesced-saml.json') | ConvertFrom-Json) | Should -Be 0
        $o = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        $o.edgeServiceSettingsList.edgeServiceSettingsList[0].enabled = $false
        Get-UagEnabledServiceCount -Settings $o | Should -Be 0
    }
}

Describe 'Get-UagAdminSamlChange (lockout guard)' {
    BeforeAll {
        $script:SamlOn = '{"systemSettings":{"uagName":"UAG2"},"edgeServiceSettingsList":{},"adminSAMLSettings":{"enable":true,"entityId":"https://idp.example.test"},"idPExternalMetadataSettingsList":{"idPExternalMetadataSettingsList":[{"entityID":"https://idp.example.test","metadata":"PEVudGl0eURlc2NyaXB0b3I+QTwvRW50aXR5RGVzY3JpcHRvcj4="}]}}'
    }
    It 'is quiet when nothing about admin SAML changes' {
        Get-UagAdminSamlChange -FileSettings ($script:SamlOn | ConvertFrom-Json) -LiveSettings ($script:SamlOn | ConvertFrom-Json) | Should -BeNullOrEmpty
        $off = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        # 0.10.1: a file turning admin SAML off on an appliance with it on is a change now.
        Get-UagAdminSamlChange -FileSettings $off -LiveSettings ($script:SamlOn | ConvertFrom-Json) | Should -Match 'turns admin SAML off'
        Get-UagAdminSamlChange -FileSettings $off -LiveSettings $off | Should -BeNullOrEmpty
    }
    It 'names the enable transition, a different IdP and different metadata' {
        $off = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json
        Get-UagAdminSamlChange -FileSettings ($script:SamlOn | ConvertFrom-Json) -LiveSettings $off | Should -Match 'enables admin SAML and the appliance has it off'
        $other = $script:SamlOn.Replace('"entityId":"https://idp.example.test"', '"entityId":"https://idp2.example.test"') | ConvertFrom-Json
        Get-UagAdminSamlChange -FileSettings $other -LiveSettings ($script:SamlOn | ConvertFrom-Json) | Should -Match "points admin SAML at IdP 'https://idp2.example.test'"
        $meta = $script:SamlOn.Replace('PEVudGl0eURlc2NyaXB0b3I+QTwvRW50aXR5RGVzY3JpcHRvcj4=', 'PEVudGl0eURlc2NyaXB0b3I+QjwvRW50aXR5RGVzY3JpcHRvcj4=') | ConvertFrom-Json
        Get-UagAdminSamlChange -FileSettings $meta -LiveSettings ($script:SamlOn | ConvertFrom-Json) | Should -Match 'different metadata.*UAG-14582'
    }
}

Describe 'Admin IdP metadata by signing key (0.8.17)' {
    BeforeAll {
        # One IdP key, three certificates with it (the original CA:TRUE, two
        # re-wraps CA:FALSE with other bytes) and one certificate of another key.
        function script:New-TestCert([System.Security.Cryptography.RSA]$Key, [bool]$Ca, [string]$Cn) {
            $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=$Cn", $Key, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $req.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($Ca, $false, 0, $true))
            $x = $req.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(30))
            try { return [Convert]::ToBase64String($x.RawData) } finally { $x.Dispose() }
        }
        function script:New-Metadata([string]$Entity, [string]$CertB64) {
            $xml = "<md:EntityDescriptor xmlns:md=`"urn:oasis:names:tc:SAML:2.0:metadata`" entityID=`"$Entity`"><md:IDPSSODescriptor><md:KeyDescriptor use=`"signing`"><ds:KeyInfo xmlns:ds=`"http://www.w3.org/2000/09/xmldsig#`"><ds:X509Data><ds:X509Certificate>$CertB64</ds:X509Certificate></ds:X509Data></ds:KeyInfo></md:KeyDescriptor></md:IDPSSODescriptor></md:EntityDescriptor>"
            return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($xml))
        }
        function script:New-SamlJson([string]$MetaB64) {
            return ('{"systemSettings":{"uagName":"UAG2"},"edgeServiceSettingsList":{},"adminSAMLSettings":{"enable":true,"entityId":"https://idp.example.test"},"idPExternalMetadataSettingsList":{"idPExternalMetadataSettingsList":[{"entityID":"https://idp.example.test","metadata":"' + $MetaB64 + '"}]}}') | ConvertFrom-Json -Depth 20
        }
        $script:K1 = [System.Security.Cryptography.RSA]::Create(2048); $script:K2 = [System.Security.Cryptography.RSA]::Create(2048)
        $script:Orig = New-Metadata 'https://idp.example.test' (New-TestCert $script:K1 $true 'idp')
        $script:Fix1 = New-Metadata 'https://idp.example.test' (New-TestCert $script:K1 $false 'idp')
        $script:Fix2 = New-Metadata 'https://idp.example.test' (New-TestCert $script:K1 $false 'idp')
        $script:Other = New-Metadata 'https://idp.example.test' (New-TestCert $script:K2 $true 'idp')
    }
    AfterAll { $script:K1.Dispose(); $script:K2.Dispose() }
    It 'reads the signing keys and the CA flag of a metadata document; a re-wrap keeps the key' {
        $a = Get-UagIdpSigningKeys -Metadata $script:Orig
        $a.Count | Should -Be 1; $a.AnyCa | Should -BeTrue; @($a.Keys).Count | Should -Be 1; $a.Keys[0] | Should -Match '^[0-9a-f]{64}$'
        $b = Get-UagIdpSigningKeys -Metadata $script:Fix1
        $b.AnyCa | Should -BeFalse; @($b.Keys) | Should -Be @($a.Keys) -Because 'a re-wrap keeps the public key'
        @((Get-UagIdpSigningKeys -Metadata $script:Other).Keys) | Should -Not -Be @($a.Keys)
        (Get-UagIdpSigningKeys -Metadata 'PEVudGl0eURlc2NyaXB0b3I+QTwvRW50aXR5RGVzY3JpcHRvcj4=').Count | Should -Be 0
        $script:Orig | Should -Not -Be $script:Fix1; $script:Fix1 | Should -Not -Be $script:Fix2
        $st = Get-UagAdminSamlState (New-SamlJson $script:Orig)
        @($st.SigningKeys) | Should -Be @($a.Keys); $st.SigningCa | Should -BeTrue
    }
    It 'keeps the appliance''s own metadata when the file''s copy is CA:TRUE with the same signing key' {
        $plan = Get-UagAdminIdpMetadataPlan -FileSettings (New-SamlJson $script:Orig) -LiveSettings (New-SamlJson $script:Fix1)
        $plan.Reason | Should -BeNullOrEmpty; $plan.KeepLive | Should -BeTrue; $plan.EntityId | Should -Be 'https://idp.example.test'
        $plan.Note | Should -Match 'CA:TRUE signing certificate \(UAG-14582\).*keeps the appliance''s own metadata'
        Get-UagAdminSamlChange -FileSettings (New-SamlJson $script:Orig) -LiveSettings (New-SamlJson $script:Fix1) | Should -BeNullOrEmpty
    }
    It 'is quiet for the same IdP with other bytes and refuses another signing key' {
        $p = Get-UagAdminIdpMetadataPlan -FileSettings (New-SamlJson $script:Fix2) -LiveSettings (New-SamlJson $script:Fix1)
        $p.Reason | Should -BeNullOrEmpty; $p.KeepLive | Should -BeFalse; $p.Note | Should -Match 'the same signing key, other bytes'
        $p2 = Get-UagAdminIdpMetadataPlan -FileSettings (New-SamlJson $script:Orig) -LiveSettings (New-SamlJson $script:Orig)
        $p2.Reason | Should -BeNullOrEmpty; $p2.KeepLive | Should -BeFalse; $p2.Note | Should -BeNullOrEmpty -Because 'the same bytes need no note'
        $p3 = Get-UagAdminIdpMetadataPlan -FileSettings (New-SamlJson $script:Other) -LiveSettings (New-SamlJson $script:Fix1)
        $p3.Reason | Should -Match "different metadata for the admin IdP 'https://idp\.example\.test' \(another signing key.*UAG-14582"
        $p3.KeepLive | Should -BeFalse
        $p4 = Get-UagAdminIdpMetadataPlan -FileSettings (New-SamlJson $script:Orig) -LiveSettings (New-SamlJson (New-Metadata 'https://idp.example.test' (New-TestCert $script:K1 $true 'idp2')))
        $p4.Reason | Should -BeNullOrEmpty; $p4.KeepLive | Should -BeFalse; $p4.Note | Should -Match 'both copies carry a CA:TRUE'
    }
    It 'replaces the file entry''s metadata by the appliance''s own' {
        $file = New-SamlJson $script:Orig; $live = New-SamlJson $script:Fix1
        Merge-UagAdminIdpMetadataFromLive -FileSettings $file -LiveSettings $live -EntityId 'https://idp.example.test' | Should -BeTrue
        $file.idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata | Should -Be $script:Fix1
        Merge-UagAdminIdpMetadataFromLive -FileSettings $file -LiveSettings $live -EntityId 'https://nobody.example.test' | Should -BeFalse
    }
}

Describe 'Get-UagWarnMessages' {
    It 'lists the appliance warnings of a PUT response' {
        $o = '{"systemSettings":{"warnMessages":{"UAGW00384":"General Settings could not be modified"}}}' | ConvertFrom-Json
        @(Get-UagWarnMessages $o) | Should -Be @('UAGW00384: General Settings could not be modified')
        @(Get-UagWarnMessages ('{"systemSettings":{}}' | ConvertFrom-Json)).Count | Should -Be 0
    }
}
