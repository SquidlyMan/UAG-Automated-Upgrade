# UAG-Automated-Deploy.ps1: the Import helpers (the side objects) with the web
# cmdlet shadowed. The file search, the identity match and the settle poll
# have their tests in tests/Import.Tests.ps1. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-import-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null; User = 'admin'; TimeoutSec = 30; Logins = 0 }
    $script:UagLiftedAuth = $script:Auth
    $script:RequestTimeout = 30
    $SkipCertificateCheck = $false
    $script:Full = Get-FixtureText 'json/settings-uag3-full.json'
    $script:Sys = Get-FixtureText 'xml/system-uag3.json'
    $script:Radius = Get-FixtureText 'json/authmethod-radius.json'
    $script:Routes = [ordered]@{}
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $script:Bodies = @{}
    function script:Set-Routes([hashtable]$Map) { $script:Routes = [ordered]@{}; foreach ($k in $Map.Keys) { $script:Routes[$k] = $Map[$k] }; $script:Calls.Clear(); $script:Bodies = @{} }
    function script:Get-BodyText($Body) { if ($Body -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($Body) } return [string]$Body }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-UagRunExportFiles (-FromRun)' {
    BeforeAll {
        $script:Run = Join-Path $script:Work 'run-a'
        foreach ($d in 'state', 'export/UAG2', 'import/UAG3/backup', 'elsewhere') { $null = New-Item -ItemType Directory -Path (Join-Path $script:Run $d) -Force }
        # UAG1: the state file lists the files (kept outside export/).
        $j1 = Join-Path $script:Run 'elsewhere' 'uag1-adm.example.test-settings-20261101-090000.json'
        $a1 = Join-Path $script:Run 'elsewhere' 'uag1-adm.example.test-authmethod-radius-auth-20261101-090000.json'
        [IO.File]::WriteAllText($j1, '{}'); [IO.File]::WriteAllText($a1, '{}')
        [IO.File]::WriteAllText((Join-Path $script:Run 'state' 'UAG1.json'), (@{ name = 'UAG1'; state = 'exported'; steps = @{ export = @{ result = 'ok'; files = @($j1, $a1, (Join-Path $script:Run 'elsewhere' 'gone.json')) } } } | ConvertTo-Json -Depth 5))
        # UAG2: on disk under export/, two stamps; the auth-method file of the older stamp is not taken.
        foreach ($n in 'uag2-adm.example.test-settings-20261101-080000.json', 'uag2-adm.example.test-authmethod-certificate-auth-20261101-080000.json',
                       'uag2-adm.example.test-settings-20261101-100000.json', 'uag2-adm.example.test-settings-20261101-100000.ini', 'UAG2.adminui-export.ini') {
            [IO.File]::WriteAllText((Join-Path $script:Run 'export' 'UAG2' $n), '{}')
        }
        # UAG3: an Import run's pre-change backup (the rollback source).
        [IO.File]::WriteAllText((Join-Path $script:Run 'import' 'UAG3' 'backup' 'uag3-adm.example.test-settings-20261101-110000.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $script:Run 'import' 'UAG3' 'backup' 'uag3-adm.example.test-authmethod-securid-auth-20261101-110000.json'), '{}')
    }
    It 'takes the files the state file lists, skipping the ones no longer there' {
        $r = Get-UagRunExportFiles -RunDir $script:Run -Name 'UAG1'
        $r.Json | Should -Match 'uag1-adm\.example\.test-settings-20261101-090000\.json$'
        $r.Stamp | Should -Be '20261101-090000'
        @($r.AuthMethods).Count | Should -Be 1
        $r.AuthMethods[0] | Should -Match 'authmethod-radius-auth-20261101-090000\.json$'
    }
    It 'falls back to the export folder of the appliance and takes the newest stamp with the side files of the same stamp only' {
        $r = Get-UagRunExportFiles -RunDir $script:Run -Name 'UAG2'
        $r.Json | Should -Match '-settings-20261101-100000\.json$'
        @($r.AuthMethods).Count | Should -Be 0
    }
    It 'falls back to the pre-change backup folder of an Import run (a rollback)' {
        $r = Get-UagRunExportFiles -RunDir $script:Run -Name 'UAG3'
        $r.Json | Should -Match 'import[\\/]UAG3[\\/]backup[\\/]uag3-adm\.example\.test-settings-20261101-110000\.json$'
        @($r.AuthMethods).Count | Should -Be 1
    }
    It 'is null for an appliance the run never exported' {
        Get-UagRunExportFiles -RunDir $script:Run -Name 'UAG4' | Should -BeNullOrEmpty
    }
}

Describe 'Get-UagSshKeys and Compare-UagImportReadback' {
    It 'lists the ssh* keys of systemSettings in order, none for a file without them' {
        $k = Get-UagSshKeys -Settings ($script:Full | ConvertFrom-Json -Depth 50)
        @($k.Keys) | Should -Be @('sshEnabled', 'sshKeyAccessEnabled', 'sshPasswordAccessEnabled', 'sshPort', 'sshPublicKeys')
        (Get-UagSshKeys -Settings ((Get-FixtureText 'json/settings-uag2-quiesced-saml.json') | ConvertFrom-Json)).Count | Should -Be 0
        (Get-UagSshKeys -Settings $null).Count | Should -Be 0
    }
    It 'sets the ssh* and SP metadata lines apart as notes, counts the rest' {
        $sent = $script:Full | ConvertFrom-Json -Depth 50
        $stored = $script:Full | ConvertFrom-Json -Depth 50
        $stored.systemSettings.sshPort = 2222
        $stored.systemSettings.uagName = 'OTHER'
        $stored.serviceProviderMetadataList = [pscustomobject]@{ serviceProviderMetadataList = @() }
        $r = Compare-UagImportReadback -Sent $sent -Stored $stored -SideObjects
        $r.Diff | Should -Be @('systemSettings.uagName: UAG3 -> OTHER')
        $r.Ssh | Should -Be 1
        $r.Sp | Should -BeGreaterThan 0
        $r.Notes.Count | Should -Be 2
        $r.Notes[0] | Should -Match '/v1/config/system'
        $r.Notes[1] | Should -Match 'SAML-SP-\*\.xml'
        # without the side objects an ssh difference is a difference
        $r2 = Compare-UagImportReadback -Sent $sent -Stored $stored
        $r2.Diff | Should -Contain 'systemSettings.sshPort: 22 -> 2222'
        $r2.Ssh | Should -Be 0
        (Compare-UagImportReadback -Sent $sent -Stored $sent -SideObjects).Diff | Should -BeNullOrEmpty
    }
    It 'sets a key the appliance added with its default apart as a note, keeps a new list item and a changed value as differences (0.8.13, seen live: a 26.06 Horizon export into 26.09)' {
        $sent = $script:Full | ConvertFrom-Json -Depth 50
        $stored = $script:Full | ConvertFrom-Json -Depth 50
        $svc = $stored.edgeServiceSettingsList.edgeServiceSettingsList[0]
        $svc | Add-Member -NotePropertyName lbmAuthenticatedProxyPattern -NotePropertyValue '/broker/xml(.*)|/portal/v\d+/users(.*)'
        $svc | Add-Member -NotePropertyName lbmUnauthenticatedProxyPattern -NotePropertyValue '/appblast/webclient(.*)'
        $adds = @(Get-UagReadbackAdditions -Sent $sent -Stored $stored)
        $adds | Should -Be @('edgeServiceSettingsList.edgeServiceSettingsList[0].lbmAuthenticatedProxyPattern', 'edgeServiceSettingsList.edgeServiceSettingsList[0].lbmUnauthenticatedProxyPattern')
        $r = Compare-UagImportReadback -Sent $sent -Stored $stored -SideObjects
        $r.Diff | Should -BeNullOrEmpty -Because 'defaults a newer release adds lose nothing of the file'
        $r.Added.Count | Should -Be 2
        ($r.Notes -join "`n") | Should -Match '2 key\(s\) the appliance added with their defaults'
        ($r.Notes -join "`n") | Should -Match 'lbmAuthenticatedProxyPattern = /broker/xml'
        # a whole new list item and a changed value stay differences
        $stored2 = $script:Full | ConvertFrom-Json -Depth 50
        $stored2.edgeServiceSettingsList.edgeServiceSettingsList += ($script:Full | ConvertFrom-Json -Depth 50).edgeServiceSettingsList.edgeServiceSettingsList[0]
        $stored2.systemSettings.uagName = 'OTHER'
        @(Get-UagReadbackAdditions -Sent $sent -Stored $stored2) | Should -BeNullOrEmpty
        $r2 = Compare-UagImportReadback -Sent $sent -Stored $stored2 -SideObjects
        $r2.Diff | Should -Contain 'systemSettings.uagName: UAG3 -> OTHER'
        @($r2.Diff | Where-Object { $_.StartsWith('edgeServiceSettingsList.edgeServiceSettingsList[4].') }).Count | Should -BeGreaterThan 0
        $r2.Added.Count | Should -Be 0
    }
}

Describe 'Side objects and the second session' {
    BeforeEach {
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            $script:Calls.Add("$Method $Uri")
            if ($Method -eq 'PUT') { $script:Bodies["$Uri"] = Get-BodyText $Body }
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:Dir = Join-Path $script:Work ([guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:Dir -Force
    }
    It 'applies the ssh* keys through a whole-object PUT of /v1/config/system and reads them back' {
        $script:SysStore = $script:Sys | ConvertFrom-Json -Depth 50
        $script:SysStore.sshEnabled = $false; $script:SysStore.sshPort = 2222; $script:SysStore.sshPublicKeys = @()
        Set-Routes @{ '/rest/v1/config/system$' = { param($u, $m)
                if ($m -eq 'PUT') { $script:SysStore = $script:Bodies["$u"] | ConvertFrom-Json -Depth 50; return (New-StubResponse -ContentType 'application/json' -Content $script:Bodies["$u"]) }
                return (New-StubResponse -ContentType 'application/json' -Content ($script:SysStore | ConvertTo-Json -Depth 50)) } }
        $r = Import-UagSystemSsh -Auth $script:Auth -FileSettings ($script:Full | ConvertFrom-Json -Depth 50) -Dir $script:Dir -Stem 'UAG1'
        $r.Skipped | Should -BeNullOrEmpty
        @($r.Applied) | Should -Be @('sshEnabled', 'sshKeyAccessEnabled', 'sshPasswordAccessEnabled', 'sshPort', 'sshPublicKeys')
        $r.Diff | Should -BeNullOrEmpty
        @($script:Calls) | Should -Be @('GET https://uag1-adm.example.test:9443/rest/v1/config/system', 'PUT https://uag1-adm.example.test:9443/rest/v1/config/system', 'GET https://uag1-adm.example.test:9443/rest/v1/config/system')
        $put = $script:Bodies['https://uag1-adm.example.test:9443/rest/v1/config/system'] | ConvertFrom-Json -Depth 50
        $put.sshEnabled | Should -BeTrue
        $put.sshPort | Should -Be 22
        @($put.sshPublicKeys).Count | Should -Be 1
        @($put.allowedHostHeaderValues) | Should -Be @('uag3-adm.example.test', 'uag3.example.test') -Because 'a partial PUT would reset the host header list: the whole object goes back'
        $put.snmpSettings.usmUser | Should -Be 'uagsnmp'
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('UAG1.system-put.json', 'UAG1.system-put-response.json', 'UAG1.system-readback.json')
        $r.Files | ForEach-Object { Test-Path -LiteralPath $_ | Should -BeTrue }
    }
    It 'reports a key the appliance did not store, and skips a file without ssh* keys without a call' {
        $live = $script:Sys | ConvertFrom-Json -Depth 50
        $live.sshPort = 2222
        Set-Routes @{ '/rest/v1/config/system$' = { param($u, $m)
                if ($m -eq 'PUT') { return (New-StubResponse -ContentType 'application/json' -Content '') }
                return (New-StubResponse -ContentType 'application/json' -Content ($live | ConvertTo-Json -Depth 50)) } }
        $r = Import-UagSystemSsh -Auth $script:Auth -FileSettings ($script:Full | ConvertFrom-Json -Depth 50) -Dir $script:Dir -Stem 'UAG1'
        $r.Diff | Should -Be @("systemSettings.sshPort: sent '22' -> stored '2222'")
        @($r.Files).Count | Should -Be 2 -Because 'an empty PUT answer writes no response file'
        $script:Calls.Clear()
        $r2 = Import-UagSystemSsh -Auth $script:Auth -FileSettings ((Get-FixtureText 'json/settings-uag2-quiesced-saml.json') | ConvertFrom-Json) -Dir $script:Dir -Stem 'UAG2'
        $r2.Skipped | Should -Match 'no ssh\* key'
        $script:Calls.Count | Should -Be 0
    }
    It 'updates an existing auth method, counts its masked secret and reads it back equal' {
        $script:AmStore = $script:Radius
        Set-Routes @{ '/rest/v1/config/authmethod/radius-auth$' = { param($u, $m)
                if ($m -eq 'PUT') { $script:AmStore = $script:Bodies["$u"]; return (New-StubResponse -ContentType 'application/json' -Content $script:AmStore) }
                if ($null -eq $script:AmStore) { throw (New-StubHttpError -StatusCode 404) }
                return (New-StubResponse -ContentType 'application/json' -Content $script:AmStore) } }
        $p = Join-Path $script:Dir 'uag1-adm.example.test-authmethod-radius-auth-20261101-090000.json'
        [IO.File]::WriteAllText($p, $script:Radius)
        $r = Import-UagAuthMethod -Auth $script:Auth -Method 'radius-auth' -Path $p -Dir $script:Dir -Stem 'UAG1'
        $r.Existed | Should -BeTrue
        @($r.Masked) | Should -Be @('sharedSecret')
        $r.Diff | Should -BeNullOrEmpty
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('UAG1.authmethod-radius-auth.put-response.json', 'UAG1.authmethod-radius-auth.readback.json')
        ($script:Bodies.Keys | Where-Object { $_ -match 'authmethod/radius-auth$' }) | Should -Not -BeNullOrEmpty
        ($script:Bodies['https://uag1-adm.example.test:9443/rest/v1/config/authmethod/radius-auth'] | ConvertFrom-Json).sharedSecret | Should -Be '*****' -Because 'the mask goes back as the appliance expects (the stored secret is kept)'
    }
    It 'creates a method the target lacks (404 before the PUT) and refuses a redacted file' {
        $script:AmStore = $null
        Set-Routes @{ '/rest/v1/config/authmethod/radius-auth$' = { param($u, $m)
                if ($m -eq 'PUT') { $script:AmStore = $script:Bodies["$u"]; return (New-StubResponse -ContentType 'application/json' -Content $script:AmStore) }
                if ($null -eq $script:AmStore) { throw (New-StubHttpError -StatusCode 404) }
                return (New-StubResponse -ContentType 'application/json' -Content $script:AmStore) } }
        $p = Join-Path $script:Dir 'x-authmethod-radius-auth-20261101-090000.json'
        [IO.File]::WriteAllText($p, $script:Radius)
        $r = Import-UagAuthMethod -Auth $script:Auth -Method 'radius-auth' -Path $p -Dir $script:Dir -Stem 'UAG1'
        $r.Existed | Should -BeFalse
        $r.Diff | Should -BeNullOrEmpty
        $red = Join-Path $script:Dir 'x-authmethod-securid-auth-20261101-090000.json'
        [IO.File]::WriteAllText($red, ($script:Radius -replace '\*\*\*\*\*', '[REDACTED]'))
        $script:Calls.Clear()
        { Import-UagAuthMethod -Auth $script:Auth -Method 'securid-auth' -Path $red -Dir $script:Dir -Stem 'UAG1' } | Should -Throw '*[REDACTED]*'
        @($script:Calls | Where-Object { $_ -match '^PUT' }).Count | Should -Be 0
    }
    It 'proves a second local admin session (JWT) after the PUT and closes it; false when the login fails' {
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        Set-Routes @{ '/rest/v1/jwt/login$' = { New-StubResponse -ContentType 'application/json' -Content '{"accessToken":"tok-second","refreshToken":"r"}' }
                      '/rest/v1/jwt/invalidate$' = { New-StubResponse -ContentType 'text/plain' -Content '' }
                      '/rest/v1/config/system$' = { New-StubResponse -ContentType 'application/json' -Content $script:Sys } }
        Test-UagSecondLogin -BaseUri 'https://uag1-adm.example.test:9443' -Credential $cred -Mode JWT -TimeoutSec 10 | Should -BeTrue
        @($script:Calls) | Should -Be @('POST https://uag1-adm.example.test:9443/rest/v1/jwt/login', 'GET https://uag1-adm.example.test:9443/rest/v1/config/system', 'DELETE https://uag1-adm.example.test:9443/rest/v1/jwt/invalidate')
        Set-Routes @{ '/rest/v1/jwt/login$' = { throw (New-StubHttpError -StatusCode 401) } }
        Test-UagSecondLogin -BaseUri 'https://uag1-adm.example.test:9443' -Credential $cred -Mode JWT -TimeoutSec 10 | Should -BeFalse
        Set-Routes @{ '/rest/v1/config/system$' = { throw (New-StubHttpError -StatusCode 302 -Location 'https://uag1-adm.example.test:9443/login/saml2/sso/admin') } }
        Test-UagSecondLogin -BaseUri 'https://uag1-adm.example.test:9443' -Credential $cred -Mode Basic -TimeoutSec 10 | Should -BeFalse -Because 'a redirect to the SAML login is not a working local admin'
    }
}

Describe 'Invoke-UagImportRow refusals leave the appliance unchanged' {
    BeforeAll {
        $script:Ctx = @{ RunDir = (Join-Path $script:Work 'run-row'); Credential = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force)); Stamp = '20261101-120000'
                         TimeoutSec = 30; SkipCertificateCheck = $false; AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $false
                         SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                         BackupOptions = @{ Stamp = '20261101-120000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Work 'run-row' 'state') -Force
        # The stub appliance keeps the realms it holds: a body never replaces them (a duplicate is refused, a missing one stays).
        function script:Merge-StoredRealms([string]$BodyText, [string]$StoreText) {
            $sent = $BodyText | ConvertFrom-Json -Depth 100
            $held = ($StoreText | ConvertFrom-Json -Depth 100).kerberosRealmSettingsList
            if ($null -ne $held) { $sent.kerberosRealmSettingsList = $held }
            return ($sent | ConvertTo-Json -Depth 100)
        }
        function script:New-Row([string]$Name, [string]$Json) {
            $o = $Json | ConvertFrom-Json -Depth 100
            return [pscustomobject]@{ Name = $Name; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'Basic'; Line = 2
                                      Json = 'x.json'; Text = $Json; Object = $o; AuthMethodFiles = @(); QuiesceMode = (Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode')
                                      AdminSaml = (Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $o) }
        }
    }
    BeforeEach {
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            $script:Calls.Add("$Method $Uri")
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        Set-Routes @{ '/rest/v1/config/settings\?format=INI$' = { New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
                      '/rest/v1/config/settings$' = { param($u, $m) if ($m -ne 'GET') { throw 'STUB: the appliance must not be written' }; New-StubResponse -ContentType 'application/json' -Content $script:Full }
                      '/rest/v1/config/system$' = { New-StubResponse -ContentType 'application/json' -Content $script:Sys }
                      '/rest/v1/config/authmethod/' = { throw (New-StubHttpError -StatusCode 404) }
                      '/rest/v1/config/sp-metadata$' = { New-StubResponse -ContentType 'application/json' -Content (Get-FixtureText 'xml/sp-metadata-list.json') } }
    }
    It 'refuses another appliance''s export at the identity step, after the backup, without -AllowCrossAppliance' {
        $row = New-Row -Name 'UAG1' -Json (Get-FixtureText 'json/settings-uag1.json')
        $r = Invoke-UagImportRow -Row $row -Context $script:Ctx
        $r.Status | Should -Be 'FAILED'
        $r.Step | Should -Be 'identity'
        $r.Detail | Should -Match 'not an export of this appliance'
        $r.Detail | Should -Match 'uagName'
        $r.Detail | Should -Match 'Appliance unchanged'
        @($script:Calls | Where-Object { $_ -match '^(PUT|POST|DELETE)' }).Count | Should -Be 0
        $r.Backup | Should -Match 'import[\\/]UAG1[\\/]backup[\\/]uag1-adm\.example\.test-settings-20261101-120000\.json$'
        Test-Path -LiteralPath $r.Backup | Should -BeTrue
        @($r.Files | Where-Object { $_ -like '*UAG1.adminui-export.ini' }).Count | Should -Be 1
    }
    It 'refuses a file which turns admin SAML on without -AllowAdminSamlChange' {
        $o = $script:Full | ConvertFrom-Json -Depth 100
        $o.adminSAMLSettings.enable = $true; $o.adminSAMLSettings.entityId = 'https://idp.example.test'
        $row = New-Row -Name 'UAG1' -Json ($o | ConvertTo-Json -Depth 100)
        $r = Invoke-UagImportRow -Row $row -Context $script:Ctx
        $r.Status | Should -Be 'FAILED'
        $r.Step | Should -Be 'admin-saml'
        $r.Detail | Should -Match 'adminreset --adminSaml'
        @($script:Calls | Where-Object { $_ -match '^PUT' }).Count | Should -Be 0
    }
    It 'keeps the appliance''s own admin IdP metadata when the file''s copy is CA:TRUE with the same signing key: the PUT carries the appliance''s copy, Imported, noted (0.8.17)' {
        function New-Cert([System.Security.Cryptography.RSA]$Key, [bool]$Ca) {
            $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=idp', $Key, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $req.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($Ca, $false, 0, $true))
            $x = $req.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(30)); try { return [Convert]::ToBase64String($x.RawData) } finally { $x.Dispose() }
        }
        # The fixture's own IdP entry (every field the lifted INI builder reads) with its metadata replaced.
        $eid = ($script:Full | ConvertFrom-Json -Depth 100).idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].entityID
        function New-Meta([string]$CertB64) { return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("<md:EntityDescriptor xmlns:md=`"urn:oasis:names:tc:SAML:2.0:metadata`" entityID=`"$eid`"><md:IDPSSODescriptor><md:KeyDescriptor use=`"signing`"><ds:KeyInfo xmlns:ds=`"http://www.w3.org/2000/09/xmldsig#`"><ds:X509Data><ds:X509Certificate>$CertB64</ds:X509Certificate></ds:X509Data></ds:KeyInfo></md:KeyDescriptor></md:IDPSSODescriptor></md:EntityDescriptor>")) }
        $key = [System.Security.Cryptography.RSA]::Create(2048)
        try {
            $orig = New-Meta (New-Cert $key $true); $fixed = New-Meta (New-Cert $key $false)
            $withIdp = { param($meta)
                $o = $script:Full | ConvertFrom-Json -Depth 100
                $o.adminSAMLSettings.enable = $true; $o.adminSAMLSettings.entityId = $eid
                $o.idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata = $meta
                return ($o | ConvertTo-Json -Depth 100) }
            $script:Store = & $withIdp $fixed
            $script:SysStore = $script:Sys
            Set-Routes @{ '/rest/v1/config/settings\?format=INI$' = { New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
                          '/rest/v1/config/settings$' = { param($u, $m) if ($m -eq 'PUT') { $script:Store = Merge-StoredRealms (Get-BodyText $script:LastBody) $script:Store }; New-StubResponse -ContentType 'application/json' -Content $script:Store }
                          '/rest/v1/config/system$' = { param($u, $m) if ($m -eq 'PUT') { $script:SysStore = Get-BodyText $script:LastBody }; New-StubResponse -ContentType 'application/json' -Content $script:SysStore }
                          '/rest/v1/config/authmethod/' = { throw (New-StubHttpError -StatusCode 404) }
                          '/rest/v1/config/sp-metadata$' = { New-StubResponse -ContentType 'application/json' -Content '{"items":[]}' } }
            function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
                $script:Calls.Add("$Method $Uri"); $script:LastBody = $Body
                if ($Method -eq 'PUT' -and "$Uri" -match '/rest/v1/config/settings$') { $script:PutBodies.Add((Get-BodyText $Body)) }
                foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
                throw "STUB: unexpected $Method $Uri" }
            $script:PutBodies = [System.Collections.Generic.List[string]]::new()
            $row = New-Row -Name 'UAG1' -Json (& $withIdp $orig)
            $lines = . { $script:Ri = Invoke-UagImportRow -Row $row -Context $script:Ctx } 6>&1 | ForEach-Object { "$_" }
            $script:Ri.Status | Should -Be 'Imported' -Because "step $($script:Ri.Step): $($script:Ri.Detail)"
            $script:Ri.DiffCount | Should -Be 0
            $script:Ri.Detail | Should -Match "admin IdP '$([regex]::Escape($eid))' metadata kept as the appliance holds it"
            ($lines -join "`n") | Should -Match "keeps\s+the\s+appliance's\s+own\s+metadata"
            $script:PutBodies.Count | Should -Be 1
            ($script:PutBodies[0] | ConvertFrom-Json -Depth 100).idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[0].metadata | Should -Be $fixed -Because 'the body carries the appliance''s copy, never the CA:TRUE one'
            $script:PutBodies[0].Contains($orig) | Should -BeFalse
        } finally { $key.Dispose() }
    }
    It 'imports the same appliance''s export with the settle poll off: PUT, read-back, ssh side object, status Imported' {
        $script:Store = $script:Full
        $script:SysStore = $script:Sys
        Set-Routes @{ '/rest/v1/config/settings\?format=INI$' = { New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
                      '/rest/v1/config/settings$' = { param($u, $m) if ($m -eq 'PUT') { $script:Store = Merge-StoredRealms (Get-BodyText $script:LastBody) $script:Store }; New-StubResponse -ContentType 'application/json' -Content $script:Store }
                      '/rest/v1/config/system$' = { param($u, $m) if ($m -eq 'PUT') { $script:SysStore = Get-BodyText $script:LastBody }; New-StubResponse -ContentType 'application/json' -Content $script:SysStore }
                      '/rest/v1/config/authmethod/' = { throw (New-StubHttpError -StatusCode 404) }
                      '/rest/v1/config/sp-metadata$' = { New-StubResponse -ContentType 'application/json' -Content '{"items":[]}' } }
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add("$Method $Uri"); $script:LastBody = $Body
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $row = New-Row -Name 'UAG1' -Json $script:Full
        $r = Invoke-UagImportRow -Row $row -Context $script:Ctx
        $r.Detail | Should -Match "realm 'EXAMPLE\.TEST' already held, left out" -Because 'the appliance holds the realm the file carries (0.8.8)'
        $r.Detail | Should -Not -Match 'FAILED|step '
        $r.Status | Should -Be 'Imported'
        $r.DiffCount | Should -Be 0
        $r.SideDiff | Should -Be 0
        $r.Settled | Should -BeTrue
        $seq = @($script:Calls | Where-Object { $_ -match '^PUT' })
        $seq | Should -Be @('PUT https://uag1-adm.example.test:9443/rest/v1/config/settings', 'PUT https://uag1-adm.example.test:9443/rest/v1/config/system')
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.put-response.json'
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.readback.json'
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.diff.txt'
        @($r.Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.system-readback.json'
        (Get-Content ($r.Files | Where-Object { $_ -like '*UAG1.diff.txt' }) -Raw) | Should -Match 'differences between the file sent and the read-back \(0\)'
        Get-ChildItem (Join-Path $script:Work 'run-row') -Recurse -File | ForEach-Object { Select-String -Path $_.FullName -Pattern 'Sup3rSecretPw' -SimpleMatch -Quiet | Should -BeFalse }
    }
    It 'leaves a Kerberos realm the appliance already holds out of the body and reads back equal; a realm held with other settings is a warning and a difference (0.8.8)' {
        $script:Store = $script:Full
        $script:SysStore = $script:Sys
        Set-Routes @{ '/rest/v1/config/settings\?format=INI$' = { New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
                      '/rest/v1/config/settings$' = { param($u, $m)
                          if ($m -eq 'PUT') {
                              # The appliance keeps its realms whatever the body carries (a duplicate is refused; this body carries none).
                              $script:Store = Merge-StoredRealms (Get-BodyText $script:LastBody) $script:Store
                          }
                          New-StubResponse -ContentType 'application/json' -Content $script:Store }
                      '/rest/v1/config/system$' = { param($u, $m) if ($m -eq 'PUT') { $script:SysStore = Get-BodyText $script:LastBody }; New-StubResponse -ContentType 'application/json' -Content $script:SysStore }
                      '/rest/v1/config/authmethod/' = { throw (New-StubHttpError -StatusCode 404) }
                      '/rest/v1/config/sp-metadata$' = { New-StubResponse -ContentType 'application/json' -Content '{"items":[]}' } }
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add("$Method $Uri"); $script:LastBody = $Body
            if ($Method -eq 'PUT' -and "$Uri" -match '/rest/v1/config/settings$') { $script:PutBodies.Add((Get-BodyText $Body)) }
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:PutBodies = [System.Collections.Generic.List[string]]::new()
        # the same realm as the appliance holds
        $same = Get-UagStoredRealmOverlap -FileSettings ($script:Full | ConvertFrom-Json -Depth 100) -LiveSettings ($script:Full | ConvertFrom-Json -Depth 100)
        @($same).Count | Should -Be 1; $same[0].Same | Should -BeTrue; $same[0].Name | Should -Be 'EXAMPLE.TEST'
        $o = $script:Full | ConvertFrom-Json -Depth 100
        [array]::Reverse($o.kerberosRealmSettingsList.kerberosRealmSettingsList[0].kdcHostNameList)
        (Get-UagStoredRealmOverlap -FileSettings $o -LiveSettings ($script:Full | ConvertFrom-Json -Depth 100))[0].Same | Should -BeTrue -Because 'the KDC list is compared as a set'
        $row = New-Row -Name 'UAG1' -Json $script:Full
        $lines = . { $script:Rf = Invoke-UagImportRow -Row $row -Context $script:Ctx } 6>&1 | ForEach-Object { "$_" }
        $script:Rf.Status | Should -Be 'Imported'
        $script:Rf.DiffCount | Should -Be 0
        $script:Rf.Detail | Should -Match "realm 'EXAMPLE\.TEST' already held, left out"
        ($lines -join "`n") | Should -Match "realm\s+'EXAMPLE\.TEST'\s+is\s+already\s+on\s+the\s+appliance\s+with\s+the\s+same\s+settings"
        $script:PutBodies.Count | Should -Be 1
        ($script:PutBodies[0] | ConvertFrom-Json -Depth 100).kerberosRealmSettingsList.kerberosRealmSettingsList.Count | Should -Be 0 -Because 'the held realm is left out of the body'
        $script:PutBodies[0] | Should -Not -Match '"name":\s*"EXAMPLE\.TEST"'
        # the same realm with another kdcTimeout: a warning, left out, a read-back difference
        $script:Store = $script:Full; $script:PutBodies.Clear(); $script:Calls.Clear()
        $o2 = $script:Full | ConvertFrom-Json -Depth 100
        $o2.kerberosRealmSettingsList.kerberosRealmSettingsList[0].kdcTimeout = 9
        $row2 = New-Row -Name 'UAG1' -Json ($o2 | ConvertTo-Json -Depth 100)
        $lines2 = . { $script:Rf2 = Invoke-UagImportRow -Row $row2 -Context $script:Ctx } 6>&1 | ForEach-Object { "$_" }
        $script:Rf2.Status | Should -Be 'ImportedWithDifferences'
        $script:Rf2.DiffCount | Should -BeGreaterOrEqual 1
        $script:Rf2.Detail | Should -Match "realm 'EXAMPLE\.TEST' already held with other settings \(kdcTimeout\), left out"
        ($lines2 -join "`n") | Should -Match 'with\s+other\s+settings\s+\(kdcTimeout\);\s+left\s+out\s+of\s+the\s+body'
        $script:PutBodies[0] | Should -Not -Match '"name":\s*"EXAMPLE\.TEST"'
        # a realm the appliance lacks is sent
        $script:Store = $script:Full; $script:PutBodies.Clear(); $script:Calls.Clear()
        $o3 = $script:Full | ConvertFrom-Json -Depth 100
        $o3.kerberosRealmSettingsList.kerberosRealmSettingsList[0].name = 'NEW.TEST'
        $row3 = New-Row -Name 'UAG1' -Json ($o3 | ConvertTo-Json -Depth 100)
        $null = . { $script:Rf3 = Invoke-UagImportRow -Row $row3 -Context $script:Ctx } 6>&1
        $script:PutBodies[0] | Should -Match '"name":\s*"NEW\.TEST"'
        $script:Rf3.Detail | Should -Not -Match 'realm'
    }
    It 'goes on to the read-back when the appliance answers the PUT with hasErrorHappened=true and no message (0.8.6, seen live: a refused section)' {
        $script:Store = $script:Full
        $script:SysStore = $script:Sys
        Set-Routes @{ '/rest/v1/config/settings\?format=INI$' = { New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n" }
                      '/rest/v1/config/settings$' = { param($u, $m)
                          if ($m -eq 'PUT') {
                              # The appliance keeps the body but flags the refused section; the response is the aggregate with the flag.
                              $script:Store = Merge-StoredRealms (Get-BodyText $script:LastBody) $script:Store
                              $flagged = $script:Store | ConvertFrom-Json -Depth 100; $flagged.hasErrorHappened = $true
                              return (New-StubResponse -ContentType 'application/json' -Content ($flagged | ConvertTo-Json -Depth 100))
                          }
                          New-StubResponse -ContentType 'application/json' -Content $script:Store }
                      '/rest/v1/config/system$' = { param($u, $m) if ($m -eq 'PUT') { $script:SysStore = Get-BodyText $script:LastBody }; New-StubResponse -ContentType 'application/json' -Content $script:SysStore }
                      '/rest/v1/config/authmethod/' = { throw (New-StubHttpError -StatusCode 404) }
                      '/rest/v1/config/sp-metadata$' = { New-StubResponse -ContentType 'application/json' -Content '{"items":[]}' } }
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Calls.Add("$Method $Uri"); $script:LastBody = $Body
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $row = New-Row -Name 'UAG1' -Json $script:Full
        $lines = . { $script:Rf = Invoke-UagImportRow -Row $row -Context $script:Ctx } 6>&1 | ForEach-Object { "$_" }
        $script:Rf.Status | Should -Be 'Imported' -Because 'the read-back equals the file'
        $script:Rf.DiffCount | Should -Be 0
        $script:Rf.Detail | Should -Match 'hasErrorHappened=true \(a refused section; admin\.log names it\)'
        ($lines -join "`n") | Should -Match 'hasErrorHappened=true\s+and\s+no\s+message;\s+it\s+applies\s+the\s+body\s+section\s+by\s+section[\s\S]*the\s+read-back\s+decides'
        ($lines -join "`n") | Should -Match 'PUT\s+answered\s+HTTP\s+200\s+with\s+the\s+error\s+flag;\s+settle\s+poll\s+and\s+read-back\s+follow'
        @($script:Calls | Where-Object { $_ -match '^GET https://uag1-adm[^ ]*/rest/v1/config/settings$' }).Count | Should -BeGreaterOrEqual 2 -Because 'the read-back GET follows the PUT'
    }
}
