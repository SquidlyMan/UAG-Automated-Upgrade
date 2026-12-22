# UAG-Automated-Deploy.ps1 0.10.2, two rules.
# 1. Per-host vCenter credentials: the table of -VCenterCredentialByHost, the
#    resolver, the rule on several vCenter servers (asked per server on a
#    console, refused with none), every point where a host meets a credential
#    (the session logins, the Web Services login of the rename, the launch
#    copy, check 1 of Verify), the host list and the guided command line.
# 2. In place, a missing network key of the INI's deploymentOption is a
#    dry-run error also with -NoPlacementDiscovery.
# The vCenter of the unit tests is a stub of Invoke-WebRequest which records
# the user each host saw; the end-to-end runs use the stub prelude of
# tests/UAD.EndToEnd.Tests.ps1 (its vCenter answers every host named
# vcenter.*). Every password here is made up in the test. Nothing reaches a
# network, and no test path reaches a login endpoint.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-vccred-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:RequestTimeout = 30
    $script:VcSkipCert = $false
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    function New-TestCred([string]$User, [string]$Password) { return [pscredential]::new($User, (ConvertTo-SecureString $Password -AsPlainText -Force)) }
    function Get-Message([scriptblock]$Action) { try { $null = & $Action } catch { return [string]$_.Exception.Message }; return '' }
    $script:Default = New-TestCred 'administrator@vsphere.local' 'DefaultPw-1!'
    $script:CredA = New-TestCred 'svc-a@vsphere.local' 'PwOfSiteA-2!'
    $script:CredB = New-TestCred 'svc-b@vsphere.local' 'PwOfSiteB-3!'

    # The console of the unit tests: present or not, -NoGuide or not, and a
    # keyboard answering from a queue (an empty queue is the end of the input).
    $script:Console = $false
    function Test-UiInteractive { return [bool]$script:Console }
    $script:Answers = [System.Collections.Generic.Queue[object]]::new()
    $script:Reads = 0
    function Read-Host { param([switch]$AsSecureString) $script:Reads++; if ($script:Answers.Count -eq 0) { return $null }; return $script:Answers.Dequeue() }
    function Set-Answers { $script:Answers.Clear(); $script:Reads = 0; foreach ($a in $args) { $script:Answers.Enqueue($a) } }

    # The stub vCenter: every host answers; each login is recorded with the
    # host, the user and the password it carried (the session login in the
    # Authorization header, the Web Services login in its body).
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $script:Seen = [System.Collections.Generic.List[object]]::new()
    $script:VmNames = @{}
    function Invoke-WebRequest {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $u = [uri]"$Uri"
        $where = "$($u.Host):$($u.Port)".ToLowerInvariant()
        $bodyText = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
        $script:Calls.Add("$Method $Uri")
        if ($u.AbsolutePath -eq '/api/session') {
            if ($Method -eq 'DELETE') { return New-StubResponse -StatusCode 204 -ContentType '' -Content '' }
            $pair = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([string]$Headers['Authorization'] -replace '^Basic ', ''))) -split ':', 2
            $script:Seen.Add([pscustomobject]@{ Host = $where; Kind = 'session'; User = $pair[0]; Pw = $pair[1] })
            return New-StubResponse -StatusCode 201 -ContentType 'application/json' -Content ('"tok-' + $u.Host + '"')
        }
        if ($u.AbsolutePath -eq '/sdk') {
            $op = [regex]::Match($bodyText, '<soapenv:Body><([A-Za-z_]+)').Groups[1].Value
            $hdr = @{ 'Content-Type' = @('text/xml; charset=utf-8') }
            $x = "<${op}Response/>"
            if ($op -eq 'RetrieveServiceContent') { $x = '<RetrieveServiceContentResponse><returnval><sessionManager type="SessionManager">SessionManager</sessionManager></returnval></RetrieveServiceContentResponse>' }
            if ($op -eq 'Login') {
                $script:Seen.Add([pscustomobject]@{ Host = $where; Kind = 'soap'; User = [System.Net.WebUtility]::HtmlDecode([regex]::Match($bodyText, '<userName>([^<]*)<').Groups[1].Value)
                                                    Pw = [System.Net.WebUtility]::HtmlDecode([regex]::Match($bodyText, '<password>([^<]*)<').Groups[1].Value) })
                $hdr['Set-Cookie'] = @('vmware_soap_session="stub-soap-cookie-77"; Path=/; HttpOnly; Secure')
            }
            if ($op -eq 'Rename_Task') { $script:VmNames[[regex]::Match($bodyText, '<_this type="VirtualMachine">([^<]+)<').Groups[1].Value] = [System.Net.WebUtility]::HtmlDecode([regex]::Match($bodyText, '<newName>([^<]+)<').Groups[1].Value) }
            return [pscustomobject]@{ StatusCode = 200; Headers = $hdr; Content = ('<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>' + $x + '</soapenv:Body></soapenv:Envelope>') }
        }
        if ($u.AbsolutePath -eq '/api/vcenter/vm') {
            $name = [uri]::UnescapeDataString(([string]$u.Query -replace '^\?names=', ''))
            $hits = @($script:VmNames.Keys | Sort-Object | Where-Object { $script:VmNames[$_] -ceq $name } | ForEach-Object { [ordered]@{ name = $name; vm = $_; power_state = 'POWERED_ON' } })
            return New-StubResponse -ContentType 'application/json' -Content (ConvertTo-Json -InputObject @($hits) -Compress)
        }
        if ($u.AbsolutePath -match '^/api/vcenter/vm/(vm-\d+)$') {
            $id = $Matches[1]
            if (-not $script:VmNames.ContainsKey($id)) { throw (New-StubHttpError -StatusCode 404) }
            return New-StubResponse -ContentType 'application/json' -Content ('{"name":"' + $script:VmNames[$id] + '","power_state":"POWERED_ON"}')
        }
        throw "STUB: unexpected $Method $Uri"
    }
    # The users one host saw at a login of one kind, in order.
    function Get-SeenUsers([string]$Where, [string]$Kind = 'session') { return @($script:Seen | Where-Object { $_.Host -eq $Where -and $_.Kind -eq $Kind } | ForEach-Object { $_.User }) }
    function Reset-Vc {
        # The state of a fresh process: no table, no server noted for the default, the rule of main off, no console.
        $script:UagVcCredByHost = @{}; $script:UagVcDefaultHosts = @{}; $script:UagVcRuleOn = $false; $script:UagVcHostsShown = @{}
        $script:UagNoGuide = $false; $script:Console = $false; $script:UagVcFlavor = @{}
        $script:Answers.Clear(); $script:Reads = 0; $script:Calls.Clear(); $script:Seen.Clear(); $script:VmNames = @{}
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Plan([string]$Name, [string]$Target) {
        return [pscustomobject]@{ Name = $Name; Label = "$Name.ini"; VmName = "${Name}NEW"; Row = (New-Row @{ Name = $Name }); TargetInfo = (Get-UagTargetInfo -Target $Target) }
    }
    function Write-TestIni([string]$Name, [string]$Text) { $p = Join-Path $script:Work $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,x.ini,Y`n")

    # ---- The end-to-end runs: the stub prelude of tests/UAD.EndToEnd.Tests.ps1 (as tests/UAD.Fix0101.Main.Tests.ps1 takes it),
    # two vCenter hosts behind its one stub vCenter, and a second credential with the password the stub accepts.
    $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
    $open = "`$script:Prelude = @'"
    $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
    $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
    $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
    $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
               chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
    $a5 = $agg1 | ConvertFrom-Json -Depth 100
    $a5.systemSettings.uagName = 'UAG5'; $a5.generalSettings.ip0 = '192.0.2.50'; $a5.generalSettings.ip1 = '198.51.100.50'
    $a6n = $agg1 | ConvertFrom-Json -Depth 100
    $a6n.generalSettings.ip0 = '192.0.2.60'; $a6n.generalSettings.ip1 = '198.51.100.60'
    $live['agg5'] = $a5 | ConvertTo-Json -Depth 100; $live['agg6'] = $agg1; $live['agg6new'] = $a6n | ConvertTo-Json -Depth 100
    $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
    $script:BasePrelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
    $script:PwD = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; ' +
                  '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); ' +
                  '$vc2 = [pscredential]::new("svc-site2@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
    function New-E2EPackage([string]$Name) {
        # A package folder of its own per run: the stand-in leaves log-<name>.txt behind, which the stub vCenter reads as a deployed VM.
        $p = Join-Path $script:Work $Name
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
        [IO.File]::WriteAllText((Join-Path $p $script:OvaLeaf), '')
        return $p
    }
    function Get-E2EPrelude([string]$PkgDir, [string]$Extra = '') { return ($script:BasePrelude + "`n`$global:FakePkg = '$PkgDir'`n" + $script:PwD + "`n" + $Extra + "`n") }
    # The user each vCenter host saw at its session login, from the stub's call list ("POST <uri> auth=Basic <base64>").
    function Get-E2ELoginUsers([string[]]$CallLines, [string]$HostName) {
        return @($CallLines | Where-Object { $_ -match ('^POST https://' + [regex]::Escape($HostName) + ':443/api/session auth=Basic (\S+)') } |
                 ForEach-Object { ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1])) -split ':', 2)[0] })
    }
    $script:E2EIni = Join-Path $script:Work 'e2e-ini'; $null = New-Item -ItemType Directory -Path $script:E2EIni -Force
    $iniBase = "[General]`nname=%NAME%`nsource=./$($script:OvaLeaf)`ntarget=%TARGET%`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    # Site 1 names its user in the target; site 2 names none, so the launch copy takes the user of the credential.
    [IO.File]::WriteAllText((Join-Path $script:E2EIni 'site1.ini'), $iniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%TARGET%', 'vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
    [IO.File]::WriteAllText((Join-Path $script:E2EIni 'site2.ini'), $iniBase.Replace('%NAME%', 'UAG6NEW').Replace('%TARGET%', 'vi://vcenter.site2.test/DC1/host/Cluster1').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
    [IO.File]::WriteAllText((Join-Path $script:Work 'two.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,site1.ini,Y,UAG3DEPLOY`nuag6-adm.example.test,UAG6,Prod,9443,site2.ini,Y,UAG6NEW`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,site1.ini,Y,UAG3DEPLOY`n")
    function Get-DeployArgs([string]$PkgDir, [string]$Out, [string]$Workbook = 'two.csv') {
        return "-Mode Deploy -Workbook '$($script:Work)/$Workbook' -IniFolder '$($script:E2EIni)' -UagDeployScript '$PkgDir/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$Out'"
    }
    $script:Refusal = "2 vCenter servers (vcenter.example.test, vcenter.site2.test) would receive the one credential of 'administrator@vsphere.local'. Name each in -VCenterCredentialByHost @{ 'vcenter.example.test' = `$cred; ... } (the same credential may be given for several), or run on a console to be asked per server. Nothing was sent to any vCenter."
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe '-VCenterCredentialByHost: the table judged before anything is echoed (ConvertTo-UagVcCredentialTable)' {
    It 'takes host and host:port keys without regard to letter case, and the same credential for several hosts' {
        $t = ConvertTo-UagVcCredentialTable -Table @{ 'VC1.Example.Test' = $script:CredA; 'vc2.example.test:8443' = $script:CredB; ' vc3.example.test ' = $script:CredA }
        @($t.Keys | Sort-Object) | Should -Be @('vc1.example.test', 'vc2.example.test:8443', 'vc3.example.test')
        [object]::ReferenceEquals($t['vc1.example.test'], $t['vc3.example.test']) | Should -BeTrue -Because 'the same credential may be given for several hosts'
        $t['vc2.example.test:8443'].UserName | Should -Be 'svc-b@vsphere.local'
        @((ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test:443' = $script:CredA }).Keys) | Should -Be @('vc1.example.test:443') -Because 'a port written is this port alone, 443 too'
        (ConvertTo-UagVcCredentialTable -Table $null).Count | Should -Be 0
        (ConvertTo-UagVcCredentialTable -Table @{}).Count | Should -Be 0
    }
    It 'refuses a value which is no credential, naming the host and never the value' {
        $plain = Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test' = 'PlainTextPw-9!' } }
        $plain | Should -Be "-VCenterCredentialByHost: the value for 'vc1.example.test' is not a credential (a PSCredential, as Get-Credential returns one)."
        $secure = Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test:8443' = (ConvertTo-SecureString 'PlainTextPw-9!' -AsPlainText -Force) } }
        $secure | Should -Match "the value for 'vc1\.example\.test:8443' is not a credential"
        (Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test' = $null } }) | Should -Match 'is not a credential'
    }
    It 'refuses a key with a user name, a scheme or a path, and never repeats it' {
        foreach ($bad in 'adm:KeySecret77@vc1.example.test', 'vi://adm:KeySecret77@vc1.example.test/DC1', 'https://vc1.example.test', 'vc1.example.test/sdk', 'adm:KeySecret77', 'vc1.example.test:99999') {
            $err = Get-Message { ConvertTo-UagVcCredentialTable -Table @{ $bad = $script:CredA } }
            $err | Should -Match '^-VCenterCredentialByHost: key 1 ' -Because $bad
            $err | Should -Not -Match 'KeySecret77|adm|vc1' -Because "the key is not repeated ($bad)"
        }
        (Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'adm:KeySecret77@vc1.example.test' = $script:CredA } }) | Should -Match 'carries a user name or a password before its host \(the value is not repeated here\)'
        (Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'https://vc1.example.test' = $script:CredA } }) | Should -Match 'holds a scheme or a path \(the value is not repeated here\)'
        # A key naming no host is repeated only when it holds no colon (it cannot be a user:password then).
        (Get-Message { ConvertTo-UagVcCredentialTable -Table @{ 'not a host' = $script:CredA } }) | Should -Be "-VCenterCredentialByHost: key 1 'not a host' is not a host name or host:port (for example vc.example.test or vc.example.test:443)."
    }
    It 'refuses a host named twice in a table which tells letter case apart' {
        $t = [hashtable]::new([StringComparer]::Ordinal)
        $t['VC1.example.test'] = $script:CredA; $t['vc1.example.test'] = $script:CredB
        (Get-Message { ConvertTo-UagVcCredentialTable -Table $t }) | Should -Be "-VCenterCredentialByHost names 'vc1.example.test' more than once."
    }
}

Describe 'Resolve-UagVcCredential: the credential of the host, else the default' {
    BeforeEach { Reset-Vc }
    It 'a host entry serves every port, a host:port entry its port alone; the exact entry wins; letter case does not count; no match is the default' {
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test' = $script:CredA; 'vc1.example.test:8443' = $script:CredB; 'vc2.example.test:443' = $script:CredB }
        (Resolve-UagVcCredential -VcHost 'VC1.EXAMPLE.TEST' -Port 443 -Default $script:Default).UserName | Should -Be 'svc-a@vsphere.local'
        (Resolve-UagVcCredential -VcHost 'vc1.example.test' -Port 9443 -Default $script:Default).UserName | Should -Be 'svc-a@vsphere.local' -Because 'the host entry covers every port'
        (Resolve-UagVcCredential -VcHost 'vc1.example.test' -Port 8443 -Default $script:Default).UserName | Should -Be 'svc-b@vsphere.local' -Because 'host:port wins over host'
        (Resolve-UagVcCredential -VcHost 'Vc2.Example.Test' -Port 443 -Default $script:Default).UserName | Should -Be 'svc-b@vsphere.local'
        (Resolve-UagVcCredential -VcHost 'vc2.example.test' -Port 8443 -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local' -Because 'host:port names exactly one port'
        (Resolve-UagVcCredential -VcHost 'vc3.example.test' -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        Resolve-UagVcCredential -VcHost 'vc3.example.test' | Should -BeNullOrEmpty -Because 'no entry and no default'
        (Resolve-UagVcCredential -VcHost 'vc1.example.test').UserName | Should -Be 'svc-a@vsphere.local' -Because 'the table is read without a default too'
        # The read-only lookup of the table.
        (Get-UagVcMappedCredential -VcHost 'VC1.example.test' -Port 8443).UserName | Should -Be 'svc-b@vsphere.local'
        Get-UagVcMappedCredential -VcHost 'vc9.example.test' -Port 443 | Should -BeNullOrEmpty
    }
    It 'called on its own (a test, a worker) the default goes wherever it is asked for: the rule belongs to a run of main' {
        (Resolve-UagVcCredential -VcHost 'vc1.example.test' -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        (Resolve-UagVcCredential -VcHost 'vc2.example.test' -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        $script:UagVcDefaultHosts.Count | Should -Be 0
        $script:Reads | Should -Be 0
    }
    It 'inside a run the first server takes the default; a further one is refused with no console, nothing asked and nothing sent' {
        $script:UagVcRuleOn = $true
        (Resolve-UagVcCredential -VcHost 'vc1.example.test' -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        $err = Get-Message { Resolve-UagVcCredential -VcHost 'vc2.example.test' -Port 8443 -Default $script:Default }
        $err | Should -Be "vCenter vc2.example.test:8443 would receive the one credential of 'administrator@vsphere.local', in use for vc1.example.test already. Name each in -VCenterCredentialByHost @{ 'vc2.example.test:8443' = `$cred; ... } (the same credential may be given for several), or run on a console to be asked per server. Nothing was sent to vCenter vc2.example.test:8443."
        (Resolve-UagVcCredential -VcHost 'VC1.example.test' -Port 443 -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local' -Because 'the first server keeps the default'
        Resolve-UagVcCredential -VcHost 'vc2.example.test' -Port 8443 | Should -BeNullOrEmpty -Because 'without a default nothing is decided and nothing is refused'
        $script:Reads | Should -Be 0
        $script:Calls.Count | Should -Be 0
    }
    It 'inside a run on a console a further server is asked about: yes uses the default there, no takes a credential of its own' {
        $script:UagVcRuleOn = $true; $script:Console = $true
        $null = Resolve-UagVcCredential -VcHost 'vc1.example.test' -Default $script:Default
        Set-Answers 'yes'
        $out = . { $script:R = Resolve-UagVcCredential -VcHost 'vc2.example.test' -Default $script:Default } 6>&1 | ForEach-Object { "$_" }
        [object]::ReferenceEquals($script:R, $script:Default) | Should -BeTrue
        (Flat $out) | Should -Match "vCenter vc2\.example\.test was not among the vCenter servers named before the first login; the credential of 'administrator@vsphere\.local' is in use for vc1\.example\.test\."
        (Flat $out) | Should -Match "vCenter vc2\.example\.test: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\):"
        Set-Answers 'no' 'svc-own@vsphere.local' (ConvertTo-SecureString 'OwnPw-4455!' -AsPlainText -Force)
        $null = . { $script:R = Resolve-UagVcCredential -VcHost 'vc3.example.test' -Default $script:Default } 6>&1
        $script:R.UserName | Should -Be 'svc-own@vsphere.local'
        # Both answers hold for the rest of the run: nothing is asked a second time.
        $script:Reads = 0
        (Resolve-UagVcCredential -VcHost 'vc2.example.test' -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        (Resolve-UagVcCredential -VcHost 'vc3.example.test' -Default $script:Default).UserName | Should -Be 'svc-own@vsphere.local'
        $script:Reads | Should -Be 0
    }
}

Describe 'Invoke-UagVcCredentialRule: one vCenter credential never reaches several vCenter servers unnoticed' {
    BeforeEach { Reset-Vc }
    It 'one server in all: nothing is asked and nothing is refused, with or without a console' {
        Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'VC1.example.test:443', 'vc1.example.test') -Default $script:Default
        @($script:UagVcDefaultHosts.Keys) | Should -Be @('vc1.example.test:443')
        $script:UagVcCredByHost.Count | Should -Be 0
        $script:Console = $true
        Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443') -Default $script:Default
        Invoke-UagVcCredentialRule -Targets @() -Default $script:Default
        $script:Reads | Should -Be 0
    }
    It 'two servers and one credential with no console: the error names the servers and the parameter, and nothing is noted' {
        $err = Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:8443') -Default $script:Default }
        $err | Should -Be "2 vCenter servers (vc1.example.test, vc2.example.test:8443) would receive the one credential of 'administrator@vsphere.local'. Name each in -VCenterCredentialByHost @{ 'vc1.example.test' = `$cred; ... } (the same credential may be given for several), or run on a console to be asked per server. Nothing was sent to any vCenter."
        $err | Should -Not -Match 'DefaultPw'
        $script:UagVcDefaultHosts.Count | Should -Be 0; $script:UagVcCredByHost.Count | Should -Be 0
        $script:Reads | Should -Be 0; $script:Calls.Count | Should -Be 0
    }
    It 'two servers and one credential on a console with -NoGuide: the same refusal, pointing at the switch' {
        $script:Console = $true; $script:UagNoGuide = $true
        $err = Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default }
        $err | Should -Match "^2 vCenter servers \(vc1\.example\.test, vc2\.example\.test\) would receive the one credential of 'administrator@vsphere\.local'\."
        $err | Should -Match 'or leave -NoGuide out to be asked per server\. Nothing was sent to any vCenter\.$'
        $script:Reads | Should -Be 0
    }
    It 'on a console answering yes: one question per server, each mapped to the one credential' {
        $script:Console = $true
        Set-Answers 'yes' 'YES'
        $out = . { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:8443') -Default $script:Default } 6>&1 | ForEach-Object { "$_" }
        $flat = Flat $out
        $flat | Should -Match 'This run names 2 vCenter servers without a credential of their own \(vc1\.example\.test, vc2\.example\.test:8443\): each is asked for before a login to it\.'
        $flat | Should -Match "vCenter vc1\.example\.test: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\):"
        $flat | Should -Match "vCenter vc2\.example\.test:8443: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\):"
        $flat | Should -Not -Match 'DefaultPw'
        $script:Reads | Should -Be 2
        [object]::ReferenceEquals($script:UagVcCredByHost['vc1.example.test:443'], $script:Default) | Should -BeTrue
        [object]::ReferenceEquals($script:UagVcCredByHost['vc2.example.test:8443'], $script:Default) | Should -BeTrue
        # The run goes on without a further question for these two.
        $script:UagVcRuleOn = $true; $script:Reads = 0
        (Resolve-UagVcCredential -VcHost 'vc2.example.test' -Port 8443 -Default $script:Default).UserName | Should -Be 'administrator@vsphere.local'
        Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:8443') -Default $script:Default
        $script:Reads | Should -Be 0
    }
    It 'answering no asks for a credential for this server alone and maps it; its password is masked from then on' {
        $script:Console = $true
        Set-Answers 'yes' 'no' '' (ConvertTo-SecureString 'TypedPw-77!x' -AsPlainText -Force)
        $out = . { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default -UserHints @{ 'vc2.example.test:443' = 'hint@vsphere.local' } } 6>&1 | ForEach-Object { "$_" }
        $flat = Flat $out
        $flat | Should -Match 'vCenter vc2\.example\.test \(the credential of this vCenter Server alone, for this run\)'
        $flat | Should -Match 'User name \[hint@vsphere\.local\]:' -Because 'the user of the INI''s target is offered'
        [object]::ReferenceEquals($script:UagVcCredByHost['vc1.example.test:443'], $script:Default) | Should -BeTrue
        $own = $script:UagVcCredByHost['vc2.example.test:443']
        $own.UserName | Should -Be 'hint@vsphere.local'
        $own.GetNetworkCredential().Password | Should -Be 'TypedPw-77!x'
        (Protect-Text 'x TypedPw-77!x y') | Should -Be 'x ******** y'
        $flat | Should -Not -Match 'TypedPw'
        @($script:UagVcDefaultHosts.Keys) | Should -Be @('vc1.example.test:443') -Because 'the default goes to the server answered yes alone'
    }
    It 'an answer which is neither yes nor no is asked again; a closed input is taken as no, and no credential stops the run' {
        $script:Console = $true
        Set-Answers 'yes' 'maybe' 'y' 'yes'
        $out = . { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default } 6>&1 | ForEach-Object { "$_" }
        ([regex]::Matches((Flat $out), 'Type the whole word: yes or no\.')).Count | Should -Be 2
        $script:UagVcCredByHost.Count | Should -Be 2
        Reset-Vc; $script:Console = $true
        Set-Answers
        $script:Err = ''
        $out2 = . { $script:Err = Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default } } 6>&1 | ForEach-Object { "$_" }
        $script:Err | Should -Be 'No vCenter credential entered for vc1.example.test. Nothing was sent to any vCenter.'
        (Flat $out2) | Should -Match '\[note\] No answer to this question \(.*\); it is taken as no\.'
        $script:Reads | Should -BeLessThan 5 -Because 'a closed input never repeats a question without end'
        $script:UagVcCredByHost.Count | Should -Be 0
        # As many unusable answers as the question allows stop it as well (taken as no; then no credential is entered).
        Reset-Vc; $script:Console = $true
        Set-Answers
        foreach ($i in 1..$script:UiAskLimit) { $script:Answers.Enqueue('perhaps') }
        $script:Err = ''
        $out3 = . { $script:Err = Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default } } 6>&1 | ForEach-Object { "$_" }
        $script:Err | Should -Be 'No vCenter credential entered for vc1.example.test. Nothing was sent to any vCenter.'
        (Flat $out3) | Should -Match "\[note\] No answer to this question \(no usable answer after $($script:UiAskLimit) attempts\); it is taken as no\."
        $script:Answers.Count | Should -Be 0
    }
    It 'two servers fully mapped, and every server but one mapped: nothing is asked and nothing is refused, console or not' {
        foreach ($console in $false, $true) {
            Reset-Vc; $script:Console = $console
            $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test' = $script:CredA; 'vc2.example.test:8443' = $script:CredB }
            Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:8443') -Default $script:Default
            $script:UagVcDefaultHosts.Count | Should -Be 0
            Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:8443', 'vc3.example.test:443') -Default $script:Default
            @($script:UagVcDefaultHosts.Keys) | Should -Be @('vc3.example.test:443') -Because 'the one server left takes the default'
            $script:Reads | Should -Be 0
        }
        # A host entry does not cover another host, and a host:port entry not another port of its host.
        Reset-Vc
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vc2.example.test:8443' = $script:CredB }
        (Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default }) | Should -Match '^2 vCenter servers \(vc1\.example\.test, vc2\.example\.test\)'
    }
    It 'with no default yet, a console is asked for the credential of the first server and offers it to the others' {
        $script:Console = $true
        Set-Answers 'first@vsphere.local' (ConvertTo-SecureString 'FirstPw-11!' -AsPlainText -Force) 'yes' 'no' 'third@vsphere.local' (ConvertTo-SecureString 'ThirdPw-33!' -AsPlainText -Force)
        $out = . { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443', 'vc3.example.test:443') } 6>&1 | ForEach-Object { "$_" }
        $flat = Flat $out
        $flat | Should -Match 'vCenter vc1\.example\.test \(the credential of this vCenter Server; it is offered for the others next\)'
        $flat | Should -Match "vCenter vc2\.example\.test: use the credential of 'first@vsphere\.local' here\? \(yes/no\):"
        $flat | Should -Match "vCenter vc3\.example\.test: use the credential of 'first@vsphere\.local' here\? \(yes/no\):"
        $script:UagVcCredByHost['vc1.example.test:443'].UserName | Should -Be 'first@vsphere.local'
        [object]::ReferenceEquals($script:UagVcCredByHost['vc1.example.test:443'], $script:UagVcCredByHost['vc2.example.test:443']) | Should -BeTrue
        $script:UagVcCredByHost['vc3.example.test:443'].UserName | Should -Be 'third@vsphere.local'
        $script:UagVcDefaultHosts.Count | Should -Be 0 -Because 'the run has no default credential'
        (Protect-Text 'FirstPw-11! ThirdPw-33!') | Should -Be '******** ********'
    }
    It 'with no default yet: -NoGuide on a console refuses, no console refuses nothing, and -DefaultOnly asks nothing' {
        $script:Console = $true; $script:UagNoGuide = $true
        $err = Get-Message { Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') }
        $err | Should -Be "2 vCenter servers (vc1.example.test, vc2.example.test) would receive the one vCenter credential entered at the prompt. Name each in -VCenterCredentialByHost @{ 'vc1.example.test' = `$cred; ... } (the same credential may be given for several), or leave -NoGuide out to be asked per server. Nothing was sent to any vCenter."
        Reset-Vc
        Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443')
        $script:UagVcCredByHost.Count | Should -Be 0 -Because 'with no console and no credential nothing can be sent: the step needing one says so'
        Reset-Vc; $script:Console = $true
        Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -DefaultOnly
        $script:Reads | Should -Be 0 -Because 'Verify never prompts for a vCenter credential'
        # -DefaultOnly with a default applies the rule as ever.
        (Get-Message { $script:Console = $false; Invoke-UagVcCredentialRule -Targets @('vc1.example.test:443', 'vc2.example.test:443') -Default $script:Default -DefaultOnly }) | Should -Match '^2 vCenter servers'
    }
}

Describe 'Every point where a host meets a credential takes the credential of the host' {
    BeforeEach {
        Reset-Vc
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vcb.example.test' = $script:CredB }
        $script:PlanA = New-Plan 'UAGA' 'vi://vca.example.test/DC/host/C'
        $script:PlanB = New-Plan 'UAGB' 'vi://VCB.example.test/DC/host/C'
    }
    It 'the session login (Open-UagVCenterForPlan): the mapped user at the mapped host, the default elsewhere; a table alone needs no default' {
        $a = Open-UagVCenterForPlan -Plan $script:PlanA -Credential $script:Default
        $b = Open-UagVCenterForPlan -Plan $script:PlanB -Credential $script:Default
        $a.Token | Should -Be 'tok-vca.example.test'; $b.VcHost | Should -Be 'VCB.example.test'
        Get-SeenUsers 'vca.example.test:443' | Should -Be @('administrator@vsphere.local')
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        @($script:Seen | Where-Object { $_.Host -eq 'vcb.example.test:443' })[0].Pw | Should -Be 'PwOfSiteB-3!'
        @($script:Seen | Where-Object { $_.Pw -eq 'DefaultPw-1!' } | ForEach-Object Host) | Should -Be @('vca.example.test:443') -Because 'the default password never reaches the mapped host'
        # No default at all: the mapped host logs in, the other one sends nothing.
        $script:Seen.Clear(); $script:Calls.Clear()
        $null = Open-UagVCenterForPlan -Plan $script:PlanB -Credential $null
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        { Open-UagVCenterForPlan -Plan $script:PlanA -Credential $null } | Should -Throw '*no vCenter credential for vca.example.test in this run*'
        @($script:Calls | Where-Object { $_ -match 'vca\.example\.test' }).Count | Should -Be 0
        # The read-only test the cycle steps ask before they call vCenter.
        Test-UagVcCredential -Plan $script:PlanB | Should -BeTrue
        Test-UagVcCredential -Plan $script:PlanA | Should -BeFalse
        Test-UagVcCredential -Plan $script:PlanA -Default $script:Default | Should -BeTrue
    }
    It 'the VM-name lookup logs in to each vCenter with its credential and prompts for none the table holds' {
        $out = . { $script:Look = Invoke-UagVCenterLookup -Plans @($script:PlanA, $script:PlanB) -Credential $script:Default } 6>&1 | ForEach-Object { "$_" }
        @($script:Look.Errors) | Should -BeNullOrEmpty
        Get-SeenUsers 'vca.example.test:443' | Should -Be @('administrator@vsphere.local')
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        (Flat $out) | Should -Match "vCenter logins: vca\.example\.test:443 \(user 'administrator@vsphere\.local'\), vcb\.example\.test:443 \(user 'svc-b@vsphere\.local'\)"
        [object]::ReferenceEquals($script:Look.Credential, $script:Default) | Should -BeTrue -Because 'the default stays the default of the run'
        # Every host in the table, no default, no console: nothing to ask for.
        Reset-Vc
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vca.example.test' = $script:CredA; 'vcb.example.test:443' = $script:CredB }
        $null = . { $script:Look = Invoke-UagVCenterLookup -Plans @($script:PlanA, $script:PlanB) } 6>&1
        Get-SeenUsers 'vca.example.test:443' | Should -Be @('svc-a@vsphere.local')
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        $script:Look.Credential | Should -BeNullOrEmpty
        $script:Reads | Should -Be 0
        # A host the table does not hold, no default, no console: the error names both parameters and nothing is sent to it.
        Reset-Vc
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vcb.example.test' = $script:CredB }
        $script:Err = ''
        $null = . { $script:Err = Get-Message { Invoke-UagVCenterLookup -Plans @($script:PlanB, $script:PlanA) } } 6>&1
        $script:Err | Should -Be 'The vCenter lookup needs a credential for vca.example.test: pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers), or -NoVCenterCheck to skip it.'
        @($script:Calls | Where-Object { $_ -match 'vca\.example\.test' }).Count | Should -Be 0
    }
    It 'warns when the user in an INI''s target is not the user of the credential for its vCenter (the launch copy keeps the target''s user)' {
        Reset-Vc
        $other = New-Plan 'UAGC' 'vi://other%40vsphere.local@vca.example.test/DC/host/C'
        $same = New-Plan 'UAGD' 'vi://Administrator%40VSPHERE.local@vca.example.test/DC/host/C'
        $null = . { $script:Look = Invoke-UagVCenterLookup -Plans @($other, $same) -Credential $script:Default } 6>&1
        $w = @($script:Look.Warnings | Where-Object { $_ -match "the INI's target names the user" })
        $w.Count | Should -Be 1 -Because 'one account written in another letter case is the same account'
        $w[0] | Should -Match "names the user 'other@vsphere\.local' for vCenter vca\.example\.test, and the credential of this run for it is of 'administrator@vsphere\.local': the launch copy keeps the user of the target and takes only the password"
        $w[0] | Should -Not -Match 'DefaultPw' -Because 'a warning names users, never a password'
    }
    It 'the placement discovery logs in with the credential of its vCenter and builds the target with its user' {
        function Get-UagVmPlacement { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId)
            return [pscustomobject]@{ Found = $true; VmId = 'vm-12'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC1'; DatacenterId = 'datacenter-2'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                                      HostName = 'esx1.example.test'; HostId = 'host-10'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }; Candidates = @(); Notes = @() } }
        $bare = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ndeploymentOption=twonic`nip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`n"
        $src = Write-TestIni 'bare-b.ini' $bare
        $ctx = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:Default; VCenter = 'vcb.example.test'; DatacenterFolderGiven = $true; DatacenterFolder = '' }
        $p = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $src -Context $ctx 6>$null
        @($p.Errors) | Should -BeNullOrEmpty
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        $p.Text | Should -Match 'target=vi://svc-b%40vsphere\.local@vcb\.example\.test/DC1/host/C1' -Because 'the built target names the user of this vCenter''s credential'
        $p.Text | Should -Not -Match 'administrator|PwOfSiteB|DefaultPw'
        Close-UagPreparationSessions -Context $ctx
        # Another vCenter in the same run takes the default.
        $ctx2 = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:Default; VCenter = 'vca.example.test'; DatacenterFolderGiven = $true; DatacenterFolder = '' }
        $p2 = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $src -Context $ctx2 6>$null
        Get-SeenUsers 'vca.example.test:443' | Should -Be @('administrator@vsphere.local')
        $p2.Text | Should -Match 'target=vi://administrator%40vsphere\.local@vca\.example\.test/'
        # The table alone: the mapped vCenter is discovered without a default and without a prompt.
        $script:Seen.Clear()
        $ctx3 = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $null; VCenter = 'vcb.example.test'; DatacenterFolderGiven = $true; DatacenterFolder = '' }
        $p3 = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $src -Context $ctx3 6>$null
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        @($p3.Fills | ForEach-Object Key) | Should -Contain 'target'
        $ctx3['VcCred'] | Should -BeNullOrEmpty
    }
    It 'the Web Services login of the rename (Rename-UagVCenterVm) and of the rename back' {
        $script:VmNames = @{ 'vm-5' = 'UAG5'; 'vm-6' = 'UAG6' }
        $r = Rename-UagVCenterVm -VcHost 'vcb.example.test' -Port 443 -Token 't' -Credential $script:Default -VmId 'vm-5' -NewName 'UAG5-old'
        $r.Ok | Should -BeTrue -Because ($r.Lines -join '; ')
        Get-SeenUsers 'vcb.example.test:443' 'soap' | Should -Be @('svc-b@vsphere.local')
        @($script:Seen | Where-Object Kind -eq 'soap')[0].Pw | Should -Be 'PwOfSiteB-3!'
        $r2 = Rename-UagVCenterVm -VcHost 'vca.example.test' -Port 443 -Token 't' -Credential $script:Default -VmId 'vm-6' -NewName 'UAG6-old'
        $r2.Ok | Should -BeTrue
        Get-SeenUsers 'vca.example.test:443' 'soap' | Should -Be @('administrator@vsphere.local')
        @($script:Seen | Where-Object { $_.Pw -eq 'DefaultPw-1!' } | ForEach-Object Host) | Should -Be @('vca.example.test:443')
        # No credential for the host: nothing is sent and nothing is renamed.
        $script:Calls.Clear()
        $n = Rename-UagVCenterVm -VcHost 'vca.example.test' -Port 443 -Token 't' -VmId 'vm-6' -NewName 'UAG6'
        $n.Ok | Should -BeFalse
        ($n.Lines -join "`n") | Should -Match "no vCenter credential for vca\.example\.test in this run \(-VCenterCredential, or -VCenterCredentialByHost\); nothing renamed"
        @($script:Calls | Where-Object { $_ -match '/sdk$' }).Count | Should -Be 0
        # The rename back with the table alone (no default in the run).
        $script:Seen.Clear()
        $back = Invoke-UagOldVmRenameBack -Vc ([pscustomobject]@{ VcHost = 'vcb.example.test'; Port = 443; Token = 't' }) -Credential $null -Record @{ name = 'UAG5'; id = 'vm-5'; renamedTo = 'UAG5-old' }
        $back.Done | Should -BeTrue -Because $back.Why
        Get-SeenUsers 'vcb.example.test:443' 'soap' | Should -Be @('svc-b@vsphere.local')
        $none = Invoke-UagOldVmRenameBack -Vc ([pscustomobject]@{ VcHost = 'vca.example.test'; Port = 443; Token = 't' }) -Credential $null -Record @{ name = 'UAG6'; id = 'vm-6'; renamedTo = 'UAG6-old' }
        $none.Done | Should -BeFalse; $none.Why | Should -Be 'no vCenter credential for the rename back'
    }
    It 'the launch copy carries the user and the password of the host in its target, for the serial child and the window child; none with -OvfToolPrompts' {
        $iniA = Write-TestIni 'launch-a.ini' "[General]`nname=UAGANEW`ntarget=vi://vca.example.test/DC/host/C`n"
        $iniB = Write-TestIni 'launch-b.ini' "[General]`nname=UAGBNEW`ntarget=vi://VCB.example.test/DC/host/C`n"
        $rowA = New-Row @{ Name = 'UAGA' }; $rowB = New-Row @{ Name = 'UAGB' }
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-launch') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($rowA, $rowB)
        $mk = { param($row, [string]$vm, [string]$ini) [pscustomobject]@{ Name = $row.Name; Label = (Split-Path -Leaf $ini); VmName = $vm; Row = $row; Path = $ini; PreparedPath = ''; Prepared = $null; UemKinds = @()
                                                                         TargetInfo = (Get-UagTargetInfo -Target (([IO.File]::ReadAllLines($ini) | Where-Object { $_ -like 'target=*' }) -replace '^target=', '')) } }
        $planA = & $mk $rowA 'UAGANEW' $iniA; $planB = & $mk $rowB 'UAGBNEW' $iniB
        $ctx = @{ RunDir = $run; VcCred = $script:Default; OvfToolPrompts = $false; PwshExe = 'pwsh'; DeployDir = $script:Work; DeployScriptPath = 'x.ps1'; RootPlain = 'r'; AdminPlain = 'a'; UemPlain = @{} }
        $script:AtLaunch = @{}
        function Invoke-UagChildProcess { param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [int]$IdleMilliseconds)
            $script:AtLaunch[$env:UAG_INI] = [IO.File]::ReadAllText($env:UAG_INI); $script:LastIni = $env:UAG_INI; return 1 }
        function Get-UagChildVerdict { param([int]$ExitCode, [string]$TranscriptPath, [string]$VmName, [string]$DeployDir, [string]$RunDir, [string]$SafeVm, [switch]$ExitUnknown) return [pscustomobject]@{ Ok = $false; Why = 'exit 1'; OvfToolLog = ''; CfgNote = '' } }
        $dirA = Join-Path $run 'deploy' 'UAGA'; $dirB = Join-Path $run 'deploy' 'UAGB'
        $null = Invoke-UagDeployChild -Plan $planB -Context $ctx -Dir $dirB
        $script:LastIni | Should -BeLike '*UAGBNEW.launch.ini'
        $script:AtLaunch[$script:LastIni] | Should -Match 'target=vi://svc-b%40vsphere\.local:PwOfSiteB-3%21@VCB\.example\.test/DC/host/C'
        Test-Path -LiteralPath $script:LastIni | Should -BeFalse -Because 'the copy is deleted when the child ends'
        $null = Invoke-UagDeployChild -Plan $planA -Context $ctx -Dir $dirA
        $script:AtLaunch[$script:LastIni] | Should -Match 'target=vi://administrator%40vsphere\.local:DefaultPw-1%21@vca\.example\.test/DC/host/C'
        @($script:AtLaunch.Values | Where-Object { $_ -match 'DefaultPw' -and $_ -match 'VCB\.example' }).Count | Should -Be 0 -Because 'the default password never goes to the mapped host'
        # The table alone: the mapped host gets its launch copy, the other host none (ovftool would ask).
        $noDefault = $ctx.Clone(); $noDefault['VcCred'] = $null
        $null = Invoke-UagDeployChild -Plan $planB -Context $noDefault -Dir $dirB
        $script:AtLaunch[$script:LastIni] | Should -Match 'svc-b%40vsphere\.local:PwOfSiteB-3%21@VCB'
        $null = Invoke-UagDeployChild -Plan $planA -Context $noDefault -Dir $dirA
        $script:LastIni | Should -Be $iniA -Because 'no credential for this vCenter: the child reads the INI itself'
        # -OvfToolPrompts: no launch copy, whatever the table holds.
        $prompts = $ctx.Clone(); $prompts['OvfToolPrompts'] = $true
        $null = Invoke-UagDeployChild -Plan $planB -Context $prompts -Dir $dirB
        $script:LastIni | Should -Be $iniB
        Get-UagLaunchCredential -Plan $planB -Context $prompts | Should -BeNullOrEmpty
        # The window child takes the same credential.
        function Start-Process { param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [switch]$PassThru) return [pscustomobject]@{ Id = 4120; Handle = [IntPtr]1; ExitCode = 0; HasExited = $true } }
        $job = Start-UagChildWindow -Plan $planB -Context $ctx -WindowTitle 'w' -Confirm:$false
        try { [IO.File]::ReadAllText($job.LaunchIni) | Should -Match 'target=vi://svc-b%40vsphere\.local:PwOfSiteB-3%21@VCB\.example\.test/' }
        finally { Remove-UagLaunchIni -Path $job.LaunchIni }
        @(Get-ChildItem $run -Recurse -Filter '*.launch.ini').Count | Should -Be 0
    }
    It 'check 1 after a deploy logs in with the credential of the host in the plan''s target (Get-UagCheckVCenter)' {
        $ctx = @{ NoVCenterCheck = $false; VcCred = $script:Default }
        $b = Get-UagCheckVCenter -Plan $script:PlanB -Context $ctx
        $b.Credential.UserName | Should -Be 'svc-b@vsphere.local'; $b.HostName | Should -Be 'VCB.example.test'; $b.Port | Should -Be 443; $b.VmName | Should -Be 'UAGBNEW'
        (Get-UagCheckVCenter -Plan $script:PlanA -Context $ctx).Credential.UserName | Should -Be 'administrator@vsphere.local'
        Get-UagCheckVCenter -Plan $script:PlanA -Context @{ NoVCenterCheck = $false; VcCred = $null } | Should -BeNullOrEmpty -Because 'no credential for this vCenter: check 1 is not run'
        (Get-UagCheckVCenter -Plan $script:PlanB -Context @{ NoVCenterCheck = $false; VcCred = $null }).Credential.UserName | Should -Be 'svc-b@vsphere.local'
        Get-UagCheckVCenter -Plan $script:PlanB -Context @{ NoVCenterCheck = $true; VcCred = $script:Default } | Should -BeNullOrEmpty
        Get-UagCheckVCenter -Plan ([pscustomobject]@{ Name = 'X'; VmName = 'X'; TargetInfo = $null }) -Context $ctx | Should -BeNullOrEmpty
        # The check itself, through the stub: the mapped user at the mapped host.
        $script:VmNames = @{ 'vm-9' = 'UAGBNEW' }
        $auth = [pscustomobject]@{ BaseUri = 'https://new.example.test:9443'; Mode = 'Basic'; Headers = @{}; SkipCertificateCheck = $false; Token = '' }
        $res =. { Test-UagDeployed -Auth $auth -Dir (Join-Path $script:Work 'chk1') -Expected @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = ''; HealthCheckUrl = '' } -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter $b } 6>$null
        ($res.Checks | Where-Object Number -eq 1).Result | Should -Be 'ok'
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
    }
    It 'Verify: one login per vCenter with the credential of each host; a vCenter without a credential gets no login and no check 1' {
        $va = Write-TestIni 'verify-a.ini' "[General]`nname=UAGA`ntarget=vi://vca.example.test/DC/host/C`n"
        $vb = Write-TestIni 'verify-b.ini' "[General]`nname=UAGB`ntarget=vi://vcb.example.test/DC/host/C`n"
        $rows = @([pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $va },
                  [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $vb },
                  [pscustomobject]@{ Name = 'UAGB2'; Fqdn = 'b2.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $vb })
        $s = Get-UagVerifyVcSession -Rows $rows -Credential $script:Default 6>$null
        Get-SeenUsers 'vca.example.test:443' | Should -Be @('administrator@vsphere.local')
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local') -Because 'one login per vCenter, with its own credential'
        $s['vcb.example.test:443'].Token | Should -Be 'tok-vcb.example.test'; $s['vcb.example.test:443'].NoCredential | Should -BeFalse
        # The table alone: the mapped vCenter is logged in to, the other one is left alone.
        $script:Seen.Clear(); $script:Calls.Clear()
        $s2 = Get-UagVerifyVcSession -Rows $rows 6>$null
        Get-SeenUsers 'vcb.example.test:443' | Should -Be @('svc-b@vsphere.local')
        $s2['vca.example.test:443'].NoCredential | Should -BeTrue; $s2['vca.example.test:443'].Token | Should -BeNullOrEmpty
        @($script:Calls | Where-Object { $_ -match 'vca\.example\.test' }).Count | Should -Be 0
        # The mode hands the sessions to its workers and says whether check 1 calls vCenter at all.
        $script:Fleet = $null
        function Invoke-UagFleet { param($Rows, $Worker, $Context, $ThrottleLimit, $FunctionNames) $script:Fleet = $Context; return @() }
        $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $null
        $run = Join-Path $script:Work ("verify-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $script:UagSamlSessions = @{}
        $null = . { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $null -ThrottleLimit 1 -Resuming $false } 6>&1
        $script:Fleet.VcCheck | Should -BeTrue -Because 'an entry of the table is enough for check 1'
        $script:Fleet.VcSessions['vcb.example.test:443'].Token | Should -Be 'tok-vcb.example.test'
        $script:UagVcCredByHost = @{}
        $null = . { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $null -ThrottleLimit 1 -Resuming $false } 6>&1
        $script:Fleet.VcCheck | Should -BeFalse -Because 'no default and no table: check 1 is not run'
        $script:Fleet.VcSessions.Count | Should -Be 0
    }
    It 'a Verify row takes the session of the mode and never logs in on its own' {
        $vb = Write-TestIni 'verify-row-b.ini' "[General]`nname=UAGB`ntarget=vi://vcb.example.test/DC/host/C`n"
        $va = Write-TestIni 'verify-row-a.ini' "[General]`nname=UAGA`ntarget=vi://vca.example.test/DC/host/C`n"
        $script:Given = [System.Collections.Generic.List[object]]::new()
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ BaseUri = $BaseUri } }
        function Invoke-UagAuthRequest { param($Auth, $Method, $Uri, $TimeoutSec) return [pscustomobject]@{ Content = '{}' } }
        function Test-UagSettingsStructure { param($Json) return [pscustomobject]@{ Ok = $true; Object = [pscustomobject]@{}; Problems = @() } }
        function Get-UagIdentity { param($Settings) return $null }
        function Get-UagVerifyExpectation { param($Settings, $IniPath, $ExpectRelease) return [pscustomobject]@{ Expected = @{}; Intent = $null; Line = 'intent' } }
        function Test-UagDeployed { param($Auth, $Dir, $Expected, $PollSeconds, $ServiceWaitSeconds, [switch]$SkipCertificateCheck, $VCenter, $Intent, $Settings) $script:Given.Add($VCenter); return [pscustomobject]@{ Ok = $true; Checks = @() } }
        function Close-UagAuth { param($Auth) }
        $run = Join-Path $script:Work ("verify-row-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $run -Force
        $base = @{ RunDir = $run; Credential = $null; TimeoutSec = 30; SkipCertificateCheck = $false; PollSeconds = 1; ExpectRelease = ''; NoVCenterCheck = $false; VCenterCredential = $script:Default; VcCheck = $true
                   VcSessions = @{ 'vcb.example.test:443' = @{ HostName = 'vcb.example.test'; Port = 443; Token = 'tok-b'; Flavor = 'api'; Refused = ''; NoCredential = $false }
                                   'vca.example.test:443' = @{ HostName = 'vca.example.test'; Port = 443; Token = ''; Flavor = ''; Refused = ''; NoCredential = $true } } }
        $rowB = [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $vb }
        $rowA = [pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $va }
        $null = Invoke-UagVerifyRow -Row $rowB -Context $base
        $script:Given[0].Token | Should -Be 'tok-b'; $script:Given[0].Credential | Should -BeNullOrEmpty -Because 'a worker holds a session, never a credential'
        $null = Invoke-UagVerifyRow -Row $rowA -Context $base
        $script:Given[1] | Should -BeNullOrEmpty -Because 'no credential for this vCenter: check 1 is not run'
        # A vCenter the mode opened no session for is not logged in to by the row.
        $noEntry = $base.Clone(); $noEntry['VcSessions'] = @{}
        $null = Invoke-UagVerifyRow -Row $rowB -Context $noEntry
        $script:Given[2].Refused | Should -Be 'no session was opened for this vCenter before the checks'
        # The mode says no vCenter call: no check 1, whatever credential the context holds.
        $off = $base.Clone(); $off['VcCheck'] = $false
        $null = Invoke-UagVerifyRow -Row $rowB -Context $off
        $script:Given[3] | Should -BeNullOrEmpty
        # Called without the mode (no VcCheck, no sessions): the row holds no session, so it is handed no credential and check 1 fails without a login.
        $alone = @{ RunDir = $run; Credential = $null; TimeoutSec = 30; SkipCertificateCheck = $false; PollSeconds = 1; ExpectRelease = ''; NoVCenterCheck = $false; VCenterCredential = $script:Default }
        $null = Invoke-UagVerifyRow -Row $rowB -Context $alone
        $script:Given[4].Refused | Should -Be 'no session was opened for this vCenter before the checks'
        $script:Given[4].Credential | Should -BeNullOrEmpty
        $script:Calls.Count | Should -Be 0 -Because 'the row itself sent nothing'
        # The worker's own text names no function of the per-host table: a parallel runspace needs none of them.
        ${function:Invoke-UagVerifyRow}.ToString() | Should -Not -Match 'Resolve-UagVcCredential|Get-UagVcMappedCredential'
    }
}

Describe 'The host list names the user going to each server (Write-UagVCenterHostList)' {
    BeforeEach { Reset-Vc }
    It 'prints each server with its user: the one of the table, else the default; one server keeps the line of 0.10.1' {
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vcb.example.test' = $script:CredB }
        $out = . { Write-UagVCenterHostList -Targets @('VCB.example.test:443', 'vca.example.test:443', 'vca.example.test:443') -UserName 'administrator@vsphere.local' } 6>&1 | ForEach-Object { "$_" }
        (Flat $out) | Should -Be "vCenter logins: vca.example.test:443 (user 'administrator@vsphere.local'), vcb.example.test:443 (user 'svc-b@vsphere.local')"
        $one = . { Write-UagVCenterHostList -Targets @('vcc.example.test:8443') -UserName 'administrator@vsphere.local' } 6>&1 | ForEach-Object { "$_" }
        (Flat $one) | Should -Be "vCenter login: vcc.example.test:8443 (user 'administrator@vsphere.local')"
        $script:UagVcHostsShown = @{}
        $none = . { Write-UagVCenterHostList -Targets @('vcb.example.test:443', 'vcd.example.test:443') } 6>&1 | ForEach-Object { "$_" }
        (Flat $none) | Should -Be "vCenter logins: vcb.example.test:443 (user 'svc-b@vsphere.local'), vcd.example.test:443 (the user still to be entered)"
        ((@($out) + @($one) + @($none)) -join ' ') | Should -Not -Match 'PwOfSiteB|DefaultPw'
        # A host named before is not repeated alone.
        (. { Write-UagVCenterHostList -Targets @('vcb.example.test:443') -UserName 'x' } 6>&1) | Should -BeNullOrEmpty
    }
}

Describe 'Get-UagRunVcTargets: the vCenter servers a run names, before any login' {
    It 'the host of each target once, in the order of the rows; -VCenter for an INI naming none; the user of a target as the hint; never a password' {
        $dir = Join-Path $script:Work 'targets'; $null = New-Item -ItemType Directory -Path $dir -Force
        [IO.File]::WriteAllText((Join-Path $dir 't1.ini'), "[General]`nname=N1`ntarget=vi://adm%40vsphere.local:InTargetPw9@vc1.example.test/DC/host/C`n")
        [IO.File]::WriteAllText((Join-Path $dir 't2.ini'), "[General]`nname=N2`ntarget=vi://vc2.example.test:8443/DC/host/C`n")
        [IO.File]::WriteAllText((Join-Path $dir 't3.ini'), "[General]`nname=N3`nds=DS1`n")
        [IO.File]::WriteAllText((Join-Path $dir 't4.ini'), "[General]`nname=N4`ntarget=vi://other@VC1.example.test/DC/host/C`n")
        $rows = @((New-Row @{ Name = 'R2'; IniFile = 't2.ini' }), (New-Row @{ Name = 'R1'; IniFile = 't1' }), (New-Row @{ Name = 'R3'; IniFile = 't3.ini' }), (New-Row @{ Name = 'R4'; IniFile = 't4.ini' }),
                  (New-Row @{ Name = 'R5'; IniFile = '' }), (New-Row @{ Name = 'R6'; IniFile = 'missing.ini' }), (New-Row @{ Name = 'R7'; IniFile = 't*.ini' }))
        $r = Get-UagRunVcTargets -Rows $rows -IniRoot $dir -VCenter 'vc9.example.test'
        @($r.Targets) | Should -Be @('vc2.example.test:8443', 'vc1.example.test:443', 'vc9.example.test:443')
        $r.Users['vc1.example.test:443'] | Should -Be 'adm@vsphere.local'
        $r.Users.ContainsKey('vc2.example.test:8443') | Should -BeFalse
        ($r | ConvertTo-Json -Depth 4) | Should -Not -Match 'InTargetPw9'
        @((Get-UagRunVcTargets -Rows $rows -IniRoot $dir).Targets) | Should -Be @('vc2.example.test:8443', 'vc1.example.test:443') -Because 'without -VCenter an INI naming no target names no vCenter'
        @((Get-UagRunVcTargets -Rows @() -IniRoot $dir -VCenter 'vc9.example.test').Targets).Count | Should -Be 0
    }
    It 'reads the target as the plan of the row does: [General] target through the module''s reader' {
        $dir = Join-Path $script:Work 'targets-m'; $null = New-Item -ItemType Directory -Path $dir -Force
        # A ';target=' line is data to the module; a target= of another section is not the deployment target.
        [IO.File]::WriteAllText((Join-Path $dir 'semi.ini'), "[General]`nname=N1`n;target=vi://vc5.example.test/DC/host/C`n")
        [IO.File]::WriteAllText((Join-Path $dir 'other.ini'), "[Other]`ntarget=vi://vc6.example.test/DC`n[General]`nname=N2`ntarget=vi://vc7.example.test/DC/host/C`n")
        [IO.File]::WriteAllText((Join-Path $dir 'nogen.ini'), "[Other]`ntarget=vi://vc6.example.test/DC`n[General]`nname=N3`n")
        # A key before any header: the module's reader fails, and the line starting with target= is read.
        [IO.File]::WriteAllText((Join-Path $dir 'broken.ini'), "target=vi://vc8.example.test/DC/host/C`n[General]`nname=N4`n")
        $rows = @('semi.ini', 'other.ini', 'nogen.ini', 'broken.ini' | ForEach-Object { New-Row @{ Name = $_; IniFile = $_ } })
        @((Get-UagRunVcTargets -Rows $rows -IniRoot $dir).Targets) | Should -Be @('vc5.example.test:443', 'vc7.example.test:443', 'vc8.example.test:443')
        foreach ($f in 'semi.ini', 'other.ini') {
            $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = $f }) -IniPath (Join-Path $dir $f) -DeployDir $script:Pkg
            "$($plan.TargetInfo.HostName):$($plan.TargetInfo.Port)" | Should -Be @((Get-UagRunVcTargets -Rows @(New-Row @{ IniFile = $f }) -IniRoot $dir).Targets)[0] -Because "the list and the plan name one host ($f)"
        }
    }
    It 'on a resume the prepared INI of a row stands in for an INI without a target' {
        $dir = Join-Path $script:Work 'targets-r'; $null = New-Item -ItemType Directory -Path $dir -Force
        [IO.File]::WriteAllText((Join-Path $dir 'bare.ini'), "[General]`nname=UAG1NEW`nds=DS1`n")
        $run = Join-Path $script:Work 'targets-run'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'deploy' 'UAG1') -Force
        [IO.File]::WriteAllText((Join-Path $run 'deploy' 'UAG1' 'UAG1NEW.prepared.ini'), "[General]`nname=UAG1NEW`ntarget=vi://built%40vsphere.local@vc7.example.test/DC/host/C`nds=DS1`n")
        $rows = @((New-Row @{ Name = 'UAG1'; IniFile = 'bare.ini' }))
        @((Get-UagRunVcTargets -Rows $rows -IniRoot $dir -RunDir $run).Targets) | Should -Be @('vc7.example.test:443')
        @((Get-UagRunVcTargets -Rows $rows -IniRoot $dir).Targets).Count | Should -Be 0
    }
    It 'names the entries of the table no selected row uses (a mistyped host)' {
        Reset-Vc
        $script:UagVcCredByHost = ConvertTo-UagVcCredentialTable -Table @{ 'vc1.example.test' = $script:CredA; 'vc2.example.test:8443' = $script:CredB; 'vc2.example.test:9443' = $script:CredB; 'vc-typo.example.test' = $script:CredA }
        @(Get-UagVcUnusedKeys -Targets @('VC1.example.test:443', 'vc2.example.test:8443')) | Should -Be @('vc-typo.example.test', 'vc2.example.test:9443')
        Reset-Vc
        @(Get-UagVcUnusedKeys -Targets @('vc1.example.test:443')).Count | Should -Be 0
    }
}

Describe 'The guided command line and the resume never carry the table' {
    It 'leaves -VCenterCredentialByHost out of the line and names it in the note, as -VCenterCredential' {
        $cl = Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Deploy'; VCenterCredential = $script:Default; VCenterCredentialByHost = @{ 'vcb.example.test' = $script:CredB }; NoGuide = $true }) -ScriptName './x.ps1'
        $cl.CommandLine | Should -Be './x.ps1 -Mode Deploy -NoGuide'
        @($cl.Omitted) | Should -Be @('-VCenterCredential', '-VCenterCredentialByHost')
        $cl.Note | Should -Match 'Not in the line above, because a credential, a password or a table holding one is never printed: -VCenterCredential, -VCenterCredentialByHost\.'
        ($cl.CommandLine + ' ' + $cl.Note + ' ' + ($cl.Lines -join ' ')) | Should -Not -Match 'svc-b|PwOfSiteB|vcb\.example'
    }
    It 'is no parameter a resume takes back: nothing of a credential is recorded' {
        @($script:UagResumeParameters | ForEach-Object { $_.N }) | Should -Not -Contain 'VCenterCredentialByHost'
        @($script:UagResumeParameters | ForEach-Object { $_.N }) | Should -Not -Contain 'VCenterCredential'
    }
}

Describe 'in place, a missing network key is a dry-run error also with -NoPlacementDiscovery' {
    BeforeAll {
        $script:NetIni = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ntarget=vi://u@vc.example.test/DC1/host/C1`nds=DS1`ndeploymentOption=%OPT%`n%NET%ip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`n"
        function New-NetIni([string]$Name, [string]$Option, [string]$Net) { return (Write-TestIni $Name ($script:NetIni.Replace('%OPT%', $Option).Replace('%NET%', $Net))) }
        function New-NetCtx([hashtable]$Over) {
            $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:Default; VCenter = '' }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        $script:Tail = '; in place the old appliance would be shut down first: write the network keys into the INI, or leave -NoPlacementDiscovery out'
    }
    BeforeEach { Reset-Vc }
    It 'in place with the discovery off: the error names the missing network keys of the deploymentOption, and no vCenter is asked' {
        $two = New-NetIni 'net-two.ini' 'twonic' "netInternet=DMZ-Internet`n"
        $p = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $two -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
        @($p.Errors) | Should -Be @("-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled ([General] netManagementNetwork unset)$($script:Tail)")
        $p.Changed | Should -BeFalse; @($p.Warnings) | Should -BeNullOrEmpty
        $script:Calls.Count | Should -Be 0
        $plan = Get-UagDeployPlan -Row (New-Row @{}) -IniPath $two -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
        ($plan.AllErrors -join "`n") | Should -Match '-NoPlacementDiscovery: the placement discovery is off' -Because 'the preparation error joins the plan, so the dry run refuses the row'
        $none = New-NetIni 'net-none.ini' 'threenic' ''
        $p3 = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $none -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
        @($p3.Errors) | Should -Be @("-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled ([General] netInternet, netManagementNetwork, netBackendNetwork unset)$($script:Tail)")
        # A missing option reads onenic: netInternet alone is asked for.
        $one = Write-TestIni 'net-one.ini' ($script:NetIni.Replace("deploymentOption=%OPT%`n", '').Replace('%NET%', ''))
        $p1 = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $one -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
        @($p1.Errors) | Should -Be @("-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled ([General] netInternet unset)$($script:Tail)")
    }
    It 'in place with the discovery off and every network key of the option present: no error; a missing target or ds stays the lint''s error' {
        $full = New-NetIni 'net-full.ini' 'twonic' "netInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`n"
        $p = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $full -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
        @($p.Errors) | Should -BeNullOrEmpty
        # A key beyond the NICs of the option is never asked for.
        $oneNic = New-NetIni 'net-onenic.ini' 'onenic' "netInternet=DMZ-Internet`n"
        @((Get-UagPreparedIni -Row (New-Row @{}) -IniPath $oneNic -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null).Errors) | Should -BeNullOrEmpty
        $noDs = Write-TestIni 'net-nods.ini' ($script:NetIni.Replace('%OPT%', 'onenic').Replace('%NET%', "netInternet=DMZ-Internet`n").Replace("ds=DS1`n", ''))
        $pd = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $noDs -Context (New-NetCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
        @($pd.Errors) | Should -BeNullOrEmpty -Because 'the rule speaks of the network keys; ds is the lint''s'
        ((Get-UagDeployPlan -Row (New-Row @{}) -IniPath $noDs -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $pd).AllErrors -join "`n") | Should -Match '\[General\] ds is missing'
    }
    It 'side by side with the discovery off: unchanged, the key stays as the INI has it, with no error and no warning' {
        $two = New-NetIni 'net-side.ini' 'twonic' "netInternet=DMZ-Internet`n"
        $p = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $two -Context (New-NetCtx @{ NoPlacementDiscovery = $true }) 6>$null
        @($p.Errors) | Should -BeNullOrEmpty; @($p.Warnings) | Should -BeNullOrEmpty; $p.Changed | Should -BeFalse
        $script:Calls.Count | Should -Be 0
    }
    It 'in place with the discovery on: unchanged (a key found is filled; a key not found is the error of 0.10.1)' {
        $script:Net = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }
        function Get-UagVmPlacement { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId)
            return [pscustomobject]@{ Found = $true; VmId = 'vm-12'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC1'; DatacenterId = 'datacenter-2'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                                      HostName = 'esx1.example.test'; HostId = 'host-10'; Datastore = 'DS1'; Networks = $script:Net; Candidates = @(); Notes = @() } }
        $two = New-NetIni 'net-disc.ini' 'twonic' "netInternet=DMZ-Internet`n"
        $found = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $two -Context (New-NetCtx @{ InPlace = $true }) 6>$null
        @($found.Errors) | Should -BeNullOrEmpty
        @($found.Fills | ForEach-Object Key) | Should -Be @('netManagementNetwork')
        $script:Net = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = ''; netBackendNetwork = '' }
        $missing = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $two -Context (New-NetCtx @{ InPlace = $true }) 6>$null
        ($missing.Errors -join "`n") | Should -Match '\[General\] netManagementNetwork not discovered for the new UAG1NEW.*in place the old appliance would be shut down first: write the network keys into the INI, or answer the placement questions'
        ($missing.Errors -join "`n") | Should -Not -Match '-NoPlacementDiscovery'
        $side = Get-UagPreparedIni -Row (New-Row @{}) -IniPath $two -Context (New-NetCtx @{}) 6>$null
        @($side.Errors) | Should -BeNullOrEmpty
        ($side.Warnings -join "`n") | Should -Match '\[General\] netManagementNetwork not discovered for the new UAG1NEW' -Because 'side by side a key not discovered stays a warning'
    }
}

Describe 'UAG-Automated-Deploy.ps1 end to end: two vCenter servers and their credentials' {
    It 'no console, one credential, two servers: the dry run stops before any login, naming the servers and the parameter' {
        $pkg = New-E2EPackage 'pkg-refuse'; $out = Join-Path $script:Work 'out-refuse'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-refuse.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("ERROR: $($script:Refusal)"))
        $flat | Should -Not -Match 'vCenter logins?:' -Because 'no login is announced'
        $flat | Should -Not -Match 'VcPw1234'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-refuse.txt') | Where-Object { $_ })
        @($calls | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0 -Because 'nothing was sent to any vCenter'
        $calls.Count | Should -Be 0 -Because 'nothing was sent anywhere'
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
        # The apply stops the same way, before a password is asked for and before a child starts.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$($script:Work)/calls-refuse2.txt'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        (Flat $r2.Lines) | Should -Match ([regex]::Escape($script:Refusal))
        $r2.Output | Should -Not -Match 'FAKE uagdeploy'
        @(Get-Content (Join-Path $script:Work 'calls-refuse2.txt') | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0
        # One server in all: the same command line as ever, nothing asked and nothing refused.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out 'one.csv') -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-one.txt'" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        (Flat $r3.Lines) | Should -Match "vCenter login: vcenter\.example\.test:443 \(user 'administrator@vsphere\.local'\)"
        Get-E2ELoginUsers (Get-Content (Join-Path $script:Work 'calls-one.txt')) 'vcenter.example.test' | Should -Be @('administrator@vsphere.local')
    }
    It 'the table names the second server: the dry run logs in to each vCenter with its own user; a key no row uses is noted' {
        $pkg = New-E2EPackage 'pkg-map'; $out = Join-Path $script:Work 'out-map'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) `
                -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredential `$vc -VCenterCredentialByHost @{ 'VCENTER.Site2.test' = `$vc2; 'vcenter.typo.test' = `$vc2 }; `$global:Calls | Out-File '$($script:Work)/calls-map.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match "vCenter logins: vcenter\.example\.test:443 \(user 'administrator@vsphere\.local'\), vcenter\.site2\.test:443 \(user 'svc-site2@vsphere\.local'\)"
        $flat | Should -Match "\[note\] -VCenterCredentialByHost: 'vcenter\.typo\.test' is none of the vCenter servers the selected rows name; its entry is used only when the run meets this server\."
        $flat | Should -Match "vCenter password: the one of each vCenter Server \(-VCenterCredentialByHost or the answers of this run; else -VCenterCredential or one prompt\)"
        $flat | Should -Match 'DRY RUN: nothing was created'
        $flat | Should -Not -Match 'VcPw1234'
        $calls = Get-Content (Join-Path $script:Work 'calls-map.txt')
        Get-E2ELoginUsers $calls 'vcenter.example.test' | Should -Be @('administrator@vsphere.local')
        Get-E2ELoginUsers $calls 'vcenter.site2.test' | Should -Be @('svc-site2@vsphere.local')
        @($calls | Where-Object { $_ -match 'vcenter\.typo' }).Count | Should -Be 0
        $flat.IndexOf('vCenter logins:') | Should -BeGreaterThan -1
        $flat.IndexOf('Name New VM Name free vCenter') | Should -BeGreaterThan -1 -Because 'the first column of the lookup table is headed Name (0.10.3)'
        $flat.IndexOf('vCenter logins:') | Should -BeLessThan $flat.IndexOf('Name New VM Name free vCenter') -Because 'the servers are named before the first login (the table of the lookup follows it)'
        # Two vCenter servers: the lookup table names the vCenter of each row.
        $flat | Should -Match 'UAG3 UAG3DEPLOY yes vcenter\.example\.test'
        $flat | Should -Match 'UAG6 UAG6NEW yes vcenter\.site2\.test'
    }
    It 'the apply with the table alone: each launch copy and each check 1 take the credential of their vCenter, and nothing of a credential is recorded' {
        $pkg = New-E2EPackage 'pkg-apply'; $out = Join-Path $script:Work 'out-apply'
        # vm-6 is powered off, so the stub answers at the second replacement's addresses as the new appliance.
        $pre = Get-E2EPrelude $pkg "`$global:Power['vm-6'] = 'POWERED_OFF'"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre `
                -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredentialByHost @{ 'vcenter.example.test' = `$vc; 'vcenter.site2.test:443' = `$vc2 } -Apply -Force -RootPassword `$root -AdminPassword `$admin -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0; `$global:Calls | Out-File '$($script:Work)/calls-apply.txt'" -WorkingDirectory $script:Work
        $flat = Flat $r.Lines
        $flat | Should -Match 'vCenter password captured once' -Because $r.Output
        $flat | Should -Match '\[OvfDeployed\] UAG3DEPLOY'
        $flat | Should -Match '\[OvfDeployed\] UAG6NEW'
        # 0.11.7: the record nameSeen of the run names the VM new since the launch.
        $flat | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG3DEPLOY' \(vm-77, new since the launch\) is POWERED_ON in vCenter vcenter\.example\.test"
        $flat | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG6NEW' \(vm-66, new since the launch\) is POWERED_ON in vCenter vcenter\.site2\.test"
        $r.Output | Should -Not -Match 'VcPw1234'
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $t1 = [IO.File]::ReadAllText((Join-Path $run 'deploy' 'UAG3' 'UAG3DEPLOY.transcript.txt'))
        $t2 = [IO.File]::ReadAllText((Join-Path $run 'deploy' 'UAG6' 'UAG6NEW.transcript.txt'))
        $t1 | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*+@vcenter\.example\.test/DC1/host/Cluster1'
        $t2 | Should -Match 'RAW TARGET: vi://svc-site2%40vsphere\.local:\*+@vcenter\.site2\.test/DC1/host/Cluster1' -Because 'the target names no user: the launch copy takes the user of this vCenter''s credential'
        $calls = Get-Content (Join-Path $script:Work 'calls-apply.txt')
        @(Get-E2ELoginUsers $calls 'vcenter.example.test' | Select-Object -Unique) | Should -Be @('administrator@vsphere.local')
        @(Get-E2ELoginUsers $calls 'vcenter.site2.test' | Select-Object -Unique) | Should -Be @('svc-site2@vsphere.local')
        @(Get-E2ELoginUsers $calls 'vcenter.site2.test').Count | Should -BeGreaterThan 1 -Because 'the lookup and check 1 both log in'
        foreach ($f in (Get-ChildItem $run -Recurse -File)) {
            (Select-String -Path $f.FullName -Pattern 'VcPw1234' -SimpleMatch -Quiet) | Should -BeFalse -Because "no password in $($f.FullName)"
            # 0.10.3: console.log keeps the lines the console showed, and its notes name the switch; the table itself is in no
            # file (no password, above; no user name of the second server outside the console lines and the transcripts).
            if ($f.Name -eq 'console.log') { continue }
            (Select-String -Path $f.FullName -Pattern 'VCenterCredentialByHost' -SimpleMatch -Quiet) | Should -BeFalse -Because "the table is not recorded ($($f.FullName))"
        }
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.PSObject.Properties['VCenterCredentialByHost'] | Should -BeNullOrEmpty
        (Select-String -Path (Join-Path $run 'summary.txt') -Pattern 'svc-site2' -SimpleMatch -Quiet) | Should -BeFalse -Because 'the summary lists the parameters of the manifest, and the table is not one of them'
        @(Get-ChildItem $run -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        $script:ApplyRun = $run; $script:ApplyPkg = $pkg
        # A resume applies the rule again: the table was not recorded, so one credential for two servers is refused before any login.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Resume '$run' -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$($script:Work)/calls-resume.txt'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        (Flat $r2.Lines) | Should -Match ([regex]::Escape($script:Refusal))
        (Flat $r2.Lines) | Should -Not -Match 'from the run, not given again: [^.]*VCenterCredential'
        @(Get-Content (Join-Path $script:Work 'calls-resume.txt') | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0
    }
    It 'on a console the servers are asked about one by one before the first login: yes, then no and a credential of its own' {
        $pkg = New-E2EPackage 'pkg-ask'; $out = Join-Path $script:Work 'out-ask'
        $r = Invoke-ScriptOnConsole -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-ask.txt'" `
                -Answers @('yes', 'no', 'svc-typed@vsphere.local', 'SECURE:VcPw1234!') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'This run names 2 vCenter servers without a credential of their own \(vcenter\.example\.test, vcenter\.site2\.test\): each is asked for before a login to it\.'
        $r.Flat | Should -Match "vCenter vcenter\.example\.test: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\): <<yes>>"
        $r.Flat | Should -Match "vCenter vcenter\.site2\.test: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\): <<no>>"
        $r.Flat | Should -Match 'vCenter vcenter\.site2\.test \(the credential of this vCenter Server alone, for this run\)'
        $r.Flat | Should -Match "vCenter logins: vcenter\.example\.test:443 \(user 'administrator@vsphere\.local'\), vcenter\.site2\.test:443 \(user 'svc-typed@vsphere\.local'\)"
        $r.Flat | Should -Match 'ANSWERS-LEFT: 0'
        $r.Output | Should -Not -Match 'VcPw1234'
        $calls = Get-Content (Join-Path $script:Work 'calls-ask.txt')
        Get-E2ELoginUsers $calls 'vcenter.example.test' | Should -Be @('administrator@vsphere.local')
        Get-E2ELoginUsers $calls 'vcenter.site2.test' | Should -Be @('svc-typed@vsphere.local')
        $r.Flat.IndexOf('use the credential of') | Should -BeLessThan $r.Flat.IndexOf('vCenter logins:')
        # -NoGuide on a console asks nothing and refuses, pointing at the switch.
        $r2 = Invoke-ScriptOnConsole -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredential `$vc -NoGuide; `$global:Calls | Out-File '$($script:Work)/calls-noguide.txt'" -Answers @('yes', 'yes') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $r2.Flat | Should -Match 'would receive the one credential of ''administrator@vsphere\.local''\..*or leave -NoGuide out to be asked per server\. Nothing was sent to any vCenter\.'
        $r2.Flat | Should -Match 'ANSWERS-LEFT: 2'
        @(Get-Content (Join-Path $script:Work 'calls-noguide.txt') | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0
    }
    It 'on a console with no credential given: the first server is asked for its credential, which is offered to the second' {
        $pkg = New-E2EPackage 'pkg-ask2'; $out = Join-Path $script:Work 'out-ask2'
        $r = Invoke-ScriptOnConsole -Prelude (Get-E2EPrelude $pkg) -Arguments "$(Get-DeployArgs $pkg $out); `$global:Calls | Out-File '$($script:Work)/calls-ask2.txt'" `
                -Answers @('', 'SECURE:VcPw1234!', 'yes') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'vCenter vcenter\.example\.test \(the credential of this vCenter Server; it is offered for the others next\)'
        $r.Flat | Should -Match 'User name \[administrator@vsphere\.local\]:' -Because 'the user of the INI''s target is offered'
        $r.Flat | Should -Match "vCenter vcenter\.site2\.test: use the credential of 'administrator@vsphere\.local' here\? \(yes/no\): <<yes>>"
        $r.Flat | Should -Match 'ANSWERS-LEFT: 0'
        $calls = Get-Content (Join-Path $script:Work 'calls-ask2.txt')
        Get-E2ELoginUsers $calls 'vcenter.example.test' | Should -Be @('administrator@vsphere.local')
        Get-E2ELoginUsers $calls 'vcenter.site2.test' | Should -Be @('administrator@vsphere.local')
        $r.Output | Should -Not -Match 'VcPw1234'
    }
    It 'Verify: one credential for two servers is refused with no console; with the table each login of check 1 carries its own user' {
        # Every Verify run here keeps its rows in this process (-ThrottleLimit 1): a parallel runspace starts without the stub of
        # the web cmdlet. The sessions a parallel worker takes are covered by the unit tests above and by tests/UAD.Fix0101.Core.Tests.ps1.
        $vdir = Join-Path $script:Work 'verify-ini'; $null = New-Item -ItemType Directory -Path $vdir -Force
        [IO.File]::WriteAllText((Join-Path $vdir 'v1.ini'), "[General]`nname=UAG5`nsource=./$($script:OvaLeaf)`ntarget=vi://vcenter.example.test/DC1/host/Cluster1`nquiesceMode=false`n")
        [IO.File]::WriteAllText((Join-Path $vdir 'v2.ini'), "[General]`nname=UAG6`nsource=./$($script:OvaLeaf)`ntarget=vi://vcenter.site2.test/DC1/host/Cluster1`nquiesceMode=false`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'verify.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,v1.ini,Y`nuag5-adm.example.test,UAG5,Prod,9443,v2.ini,Y`n")
        $pkg = New-E2EPackage 'pkg-verify'; $out = Join-Path $script:Work 'out-verify'
        $v = "-Mode Verify -Workbook '$($script:Work)/verify.csv' -IniFolder '$vdir' -OutputRoot '$out' -Credential `$global:Cred -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -ThrottleLimit 1"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$v -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-v1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        (Flat $r.Lines) | Should -Match ([regex]::Escape($script:Refusal))
        @(Get-Content (Join-Path $script:Work 'calls-v1.txt') | Where-Object { $_ }).Count | Should -Be 0 -Because 'neither a vCenter nor an appliance was called'
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) `
                -Arguments "$v -VCenterCredential `$vc -VCenterCredentialByHost @{ 'vcenter.site2.test' = `$vc2 }; `$global:Calls | Out-File '$($script:Work)/calls-v2.txt'" -WorkingDirectory $script:Work
        $f2 = Flat $r2.Lines
        $f2 | Should -Match "vCenter logins: vcenter\.example\.test:443 \(user 'administrator@vsphere\.local'\), vcenter\.site2\.test:443 \(user 'svc-site2@vsphere\.local'\)" -Because $r2.Output
        $f2 | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG5' \(vm-5\) is POWERED_ON in vCenter vcenter\.example\.test"
        $f2 | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG6' \(vm-6\) is POWERED_ON in vCenter vcenter\.site2\.test"
        $calls = Get-Content (Join-Path $script:Work 'calls-v2.txt')
        Get-E2ELoginUsers $calls 'vcenter.example.test' | Should -Be @('administrator@vsphere.local') -Because 'one login per vCenter'
        Get-E2ELoginUsers $calls 'vcenter.site2.test' | Should -Be @('svc-site2@vsphere.local')
        # The table alone, one server in it: the other server is not logged in to and its check 1 is not run.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) `
                -Arguments "$v -VCenterCredentialByHost @{ 'vcenter.site2.test' = `$vc2 }; `$global:Calls | Out-File '$($script:Work)/calls-v3.txt'" -WorkingDirectory $script:Work
        $f3 = Flat $r3.Lines
        $f3 | Should -Match "vCenter login: vcenter\.site2\.test:443 \(user 'svc-site2@vsphere\.local'\)"
        $f3 | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG6' \(vm-6\)"
        $f3 | Should -Match '\[not run\] 1\. VM in vCenter: no vCenter lookup \(no vi:// target in the INI, -NoVCenterCheck, or no credential for its vCenter: -VCenterCredential or -VCenterCredentialByHost\)'
        @(Get-Content (Join-Path $script:Work 'calls-v3.txt') | Where-Object { $_ -match 'vcenter\.example\.test' }).Count | Should -Be 0
    }
    It 'names what each mode ignores, and refuses a bad table before anything is echoed' {
        $pkg = New-E2EPackage 'pkg-notes'; $out = Join-Path $script:Work 'out-notes'
        $pre = Get-E2EPrelude $pkg
        $re = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Mode Export -Workbook '$($script:Work)/two.csv' -OutputRoot '$out' -Only NOPE -VCenterCredentialByHost @{ 'vcenter.example.test' = `$vc }" -WorkingDirectory $script:Work
        $re.ExitCode | Should -Be 2
        (Flat $re.Lines) | Should -Match '\[ignored\] -VCenterCredentialByHost: a Verify, Deploy or Cycle switch \(the vCenter logins\)\.'
        $rv = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Mode Verify -Workbook '$($script:Work)/two.csv' -OutputRoot '$out' -Only NOPE -NoVCenterCheck -VCenterCredentialByHost @{ 'vcenter.example.test' = `$vc }" -WorkingDirectory $script:Work
        $rv.ExitCode | Should -Be 2
        (Flat $rv.Lines) | Should -Match '\[ignored\] -VCenterCredentialByHost: -NoVCenterCheck skips check 1, the one vCenter call of Verify\.'
        $d = "$(Get-DeployArgs $pkg $out) -Only NOPE -VCenterCredentialByHost @{ 'vcenter.example.test' = `$vc }"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$d -NoVCenterCheck" -WorkingDirectory $script:Work
        (Flat $r1.Lines) | Should -Match '\[note\] -VCenterCredentialByHost with -NoVCenterCheck: the script makes no vCenter call; the table still decides the vCenter password of each launch copy\.'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$d -OvfToolPrompts" -WorkingDirectory $script:Work
        (Flat $r2.Lines) | Should -Match "\[note\] -VCenterCredentialByHost with -OvfToolPrompts: no vCenter password goes into a launch copy; the table still decides the script's own vCenter logins\."
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$d -NoVCenterCheck -OvfToolPrompts" -WorkingDirectory $script:Work
        (Flat $r3.Lines) | Should -Match '\[ignored\] -VCenterCredentialByHost: -NoVCenterCheck makes no vCenter call, and -OvfToolPrompts leaves the vCenter password to ovftool\.'
        foreach ($x in $re, $rv, $r1, $r2, $r3) { (Flat $x.Lines) | Should -Not -Match 'is none of the vCenter servers' -Because 'with no row selected no entry is called unused' }
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$(Get-DeployArgs $pkg $out 'one.csv') -VCenterCredentialByHost @{ 'vcenter.example.test' = `$vc }" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 0 -Because $r4.Output
        (Flat $r4.Lines) | Should -Not -Match '\[(note|ignored)\] -VCenterCredentialByHost' -Because 'used as given, the parameter needs no note'
        (Flat $r4.Lines) | Should -Match "vCenter login: vcenter\.example\.test:443 \(user 'administrator@vsphere\.local'\)"
        # A bad key stops the run before the mode is read, and the key is never repeated.
        $rb = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Mode Export -Workbook '$($script:Work)/two.csv' -OutputRoot '$out' -VCenterCredentialByHost @{ 'adm:TableSecret88@vcenter.example.test' = `$vc }; `$global:Calls | Out-File '$($script:Work)/calls-bad.txt'" -WorkingDirectory $script:Work
        $rb.ExitCode | Should -Be 1
        (Flat $rb.Lines) | Should -Match 'ERROR: -VCenterCredentialByHost: key 1 carries a user name or a password before its host \(the value is not repeated here\)'
        $rb.Output | Should -Not -Match 'TableSecret88|adm:'
        @(Get-Content (Join-Path $script:Work 'calls-bad.txt') | Where-Object { $_ }).Count | Should -Be 0
        $rc = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$(Get-DeployArgs $pkg $out) -VCenterCredentialByHost @{ 'vcenter.example.test' = 'NotACredential-1!' }" -WorkingDirectory $script:Work
        $rc.ExitCode | Should -Be 1
        (Flat $rc.Lines) | Should -Match "ERROR: -VCenterCredentialByHost: the value for 'vcenter\.example\.test' is not a credential"
        $rc.Output | Should -Not -Match 'NotACredential'
    }
    It 'the help page names the parameter and the rule within 78 columns' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $f = Flat $h.Lines
        $f | Should -Match '-VCenterCredentialByHost <hashtable> Verify, Deploy and Cycle: the credential of each vCenter Server'
        $f | Should -Match "vCenter <host>: use the credential of '<user>' here\? \(yes/no\)"
        $f | Should -Match 'With no console, or with -NoGuide, the run stops before any login, naming the servers and the parameter'
        $f | Should -Match 'a missing network key is left to the INI as it is side by side and is an error in place'
        $f | Should -Match 'a missing network key stays as the INI has it \(Cycle -InPlace: an error\)'
    }
}

Describe 'UAG-Automated-Deploy.ps1 end to end: in place with -NoPlacementDiscovery' {
    It 'the dry run refuses a row whose INI lacks a network key of its deploymentOption, before anything is shut down; side by side the same INI passes' {
        $idir = Join-Path $script:Work 'inplace-ini'; $null = New-Item -ItemType Directory -Path $idir -Force
        $ini = "[General]`nname=UAG5NEW`nsource=./$($script:OvaLeaf)`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nip0=192.0.2.50`nnetmask0=255.255.255.0`nip1=198.51.100.50`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        [IO.File]::WriteAllText((Join-Path $idir 'nonet.ini'), $ini)
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,nonet.ini,Y,UAG5`n")
        $pkg = New-E2EPackage 'pkg-inplace'; $out = Join-Path $script:Work 'out-inplace'
        $c = "-Mode Cycle -Workbook '$($script:Work)/inplace.csv' -IniFolder '$idir' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out' -VCenterCredential `$vc -Credential `$global:Cred -NoPlacementDiscovery"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$c -InPlace; `$global:Calls | Out-File '$($script:Work)/calls-inplace.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-inplace.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match 'Validation failed:'
        $flat | Should -Match 'row 2 \[UAG5\]: -NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled \(\[General\] netManagementNetwork unset\); in place the old appliance would be shut down first: write the network keys into the INI, or leave -NoPlacementDiscovery out'
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        @(Get-Content (Join-Path $script:Work 'calls-inplace.txt') | Where-Object { $_ -match 'power|/config/settings' }).Count | Should -Be 0 -Because 'nothing was exported or shut down'
        (Get-Content (Join-Path $script:Work 'power-inplace.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON'
        # Side by side the INI is left as it is: no such error (the replacement shares the old addresses here, which the cycle refuses for its own reason).
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments $c -WorkingDirectory $script:Work
        (Flat $r2.Lines) | Should -Not -Match 'the placement discovery is off'
    }
}
