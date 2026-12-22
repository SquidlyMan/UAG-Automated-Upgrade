# UAG-Automated-Deploy.ps1: -Mode Verify (checks 2 to 6; checks 1 and 7 are in tests/UAD.Deploy.Tests.ps1) with the web
# cmdlet shadowed. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-verify-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null }
    $script:Running = Get-FixtureText 'xml/stats-running.xml'
    $script:Partial = Get-FixtureText 'xml/stats-partial.xml'
    # A scripted web stub: $script:Routes maps a regex to a scriptblock
    # returning a response; $script:Calls records every request.
    $script:Routes = [ordered]@{}
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    function script:Set-Routes([hashtable]$Map) { $script:Routes = [ordered]@{}; foreach ($k in $Map.Keys) { $script:Routes[$k] = $Map[$k] }; $script:Calls.Clear() }
    function script:New-Expected([hashtable]$Over) {
        $e = @{ Release = '26.09'; Services = @('VIEW', 'TUNNEL_GATEWAY'); Quiesce = $false; Ip0 = '192.0.2.30'; HealthCheckUrl = '' }
        foreach ($k in $Over.Keys) { $e[$k] = $Over[$k] }
        return $e
    }
    [IO.File]::WriteAllText((Join-Path $script:Work 'uag1.ini'), "[General]`nname=UAG1-2609`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`nquiesceMode=true`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n`n[Airwatch]`ntunnelGatewayEnabled=true`n`n[AirwatchContentGateway]`napiServerUsername=svc`ncgConfigId=cg1`n`n[WebReverseProxy1]`nproxyDestinationUrl=https://x`n")
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Intent readers' {
    It 'derives the expected services from the INI sections under the conditions the module applies' {
        $ini = ConvertFrom-UagDeployIni (Join-Path $script:Work 'uag1.ini')
        @(Get-UagIniServices -Ini $ini | Sort-Object) | Should -Be @('CONTENT_GATEWAY', 'TUNNEL_GATEWAY', 'VIEW', 'WEB_REVERSE_PROXY')
        (Get-UagOvaRelease -Source (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'source')).Text | Should -Be '26.09'
        $noTunnel = @{ General = @{}; Airwatch = @{ tunnelGatewayEnabled = 'false' } }
        @(Get-UagIniServices -Ini $noTunnel) | Should -BeNullOrEmpty
        # a header alone builds nothing; Horizon counts with an external URL only
        $empty = @{ General = @{}; Horizon = @{}; WebReverseProxy1 = @{}; WebReverseProxy2 = @{ healthCheckUrl = '/' }; Airwatch = @{}; AirwatchSecureEmailGateway = @{} }
        @(Get-UagIniServices -Ini $empty) | Should -BeNullOrEmpty
        $blastOnly = @{ General = @{}; Horizon = @{ blastExternalUrl = 'https://d.example.test:8443' }; WebReverseProxy = @{ proxyDestinationUrl = 'https://a' }; WebReverseProxy3 = @{ proxyDestinationUrl = 'https://b' }
                        AirwatchTunnelGateway = @{ apiServerUsername = 'svc' }; AirwatchContentGateway = @{ apiServerUsername = 'svc' } }
        @(Get-UagIniServices -Ini $blastOnly) | Should -Be @('VIEW', 'WEB_REVERSE_PROXY', 'WEB_REVERSE_PROXY', 'TUNNEL_GATEWAY', 'CONTENT_GATEWAY')
        # the combined [Airwatch] flags never build SEG or Content Gateway (a defect of the module); a combined flag
        # also blocks the separate section
        $combined = @{ General = @{}; Airwatch = @{ tunnelGatewayEnabled = 'true'; secureEmailGatewayEnabled = 'true' }; AirwatchSecureEmailGateway = @{ apiServerUsername = 'svc' } }
        @(Get-UagIniServices -Ini $combined) | Should -Be @('TUNNEL_GATEWAY')
    }
    It 'derives the expected services from the live aggregate (enabled or no flag)' {
        $s = Get-Content (Get-FixturePath 'json/settings-uag3-full.json') -Raw | ConvertFrom-Json -Depth 100
        @(Get-UagSettingsServices -Settings $s) | Should -Be @('VIEW', 'WEB_REVERSE_PROXY', 'TUNNEL_GATEWAY', 'SEG')
        $s.edgeServiceSettingsList.edgeServiceSettingsList[3].enabled = $false
        @(Get-UagSettingsServices -Settings $s) | Should -Not -Contain 'SEG'
    }
    It 'builds the health URL from ip0 and the appliance setting' {
        Get-UagHealthUri -Ip0 '192.0.2.30' -HealthCheckUrl '' | Should -Be 'https://192.0.2.30/favicon.ico'
        Get-UagHealthUri -Ip0 '192.0.2.30' -HealthCheckUrl '/favicon.ico' | Should -Be 'https://192.0.2.30/favicon.ico'
        Get-UagHealthUri -Ip0 '192.0.2.30' -HealthCheckUrl 'health' | Should -Be 'https://192.0.2.30/health'
        Get-UagHealthUri -Ip0 '192.0.2.30' -HealthCheckUrl 'https://lb.example.test/favicon.ico' | Should -Be 'https://lb.example.test/favicon.ico'
        Get-UagHealthUri -Ip0 '2001:db8::30' -HealthCheckUrl '' | Should -Be 'https://[2001:db8::30]/favicon.ico'
        Get-UagHealthUri -Ip0 '' -HealthCheckUrl '' | Should -Be ''
    }
    It 'reads the service states by node map or by identifier child' {
        $root = ([xml]$script:Partial).accessPointStatusAndStats
        $st = @(Get-UagServiceStates -StatsRoot $root -Expected @('VIEW', 'TUNNEL_GATEWAY', 'SEG'))
        ($st | Where-Object Identifier -eq 'VIEW').Status | Should -Be 'RUNNING'
        ($st | Where-Object Identifier -eq 'VIEW').Node | Should -Be 'viewEdgeServiceStats'
        ($st | Where-Object Identifier -eq 'TUNNEL_GATEWAY').Status | Should -Be 'NOT_RUNNING'
        ($st | Where-Object Identifier -eq 'TUNNEL_GATEWAY').Node | Should -Be 'tunnelGatewayEdgeServiceStats'
        ($st | Where-Object Identifier -eq 'SEG').Status | Should -Be 'not reported'
        ($st | Where-Object Identifier -eq 'SEG').Ok | Should -BeFalse
        @(Get-UagServiceStates -StatsRoot $null -Expected @('VIEW'))[0].Status | Should -Be 'not reported'
    }
}

Describe 'Test-UagDeployed (checks 2 to 6)' {
    BeforeEach {
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            $script:Calls.Add("$Method $Uri")
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:Dir = Join-Path $script:Work ([guid]::NewGuid().ToString('n'))
    }
    It 'passes every check on a running appliance with the INI intent met, and writes the evidence' {
        Set-Routes @{
            'monitor/stats$'         = { New-StubResponse -ContentType 'application/xml' -Content $script:Running }
            'config/system$'         = { New-StubResponse -Content '{"uagName":"UAG1","quiesceMode":false}' }
            '^https://192\.0\.2\.30/favicon\.ico$' = { New-StubResponse -ContentType 'image/x-icon' -Content 'ico' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{}) -PollSeconds 0
        $r.Ok | Should -BeTrue
        @($r.Checks | Where-Object Result -eq 'ok' | ForEach-Object Number) | Should -Be @(2, 3, 4, 5, 6)
        @($r.Checks | Where-Object Result -eq 'notRun' | ForEach-Object Number) | Should -Be @(1, 7)
        foreach ($f in 'stats-1.xml', 'stats-2.xml', 'quiesce.txt', 'health.txt', 'checks.json') { Test-Path (Join-Path $script:Dir $f) | Should -BeTrue }
        @($script:Calls | Where-Object { $_ -match 'monitor/stats' }).Count | Should -Be 2
        ($script:Calls | Where-Object { $_ -match 'favicon' }) | Should -Match '^GET https://192\.0\.2\.30/favicon\.ico$'
        (Get-Content (Join-Path $script:Dir 'checks.json') -Raw | ConvertFrom-Json).ok | Should -BeTrue
    }
    It 'expects 503 from the health URL while the INI intends quiesce' {
        Set-Routes @{
            'monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content $script:Running }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":true}' }
            'favicon'        = { throw (New-StubHttpError -StatusCode 503) }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{ Quiesce = $true }) -PollSeconds 0
        $r.Ok | Should -BeTrue
        ($r.Checks | Where-Object Number -eq 6).Detail | Should -Match 'answered 503 \(quiesced'
        ($r.Checks | Where-Object Number -eq 5).Detail | Should -Match 'quiesceMode=true as intended'
    }
    It 'fails on a release mismatch, a service down on either read, a wrong quiesce state and a redirected health URL' {
        $n = 0
        Set-Routes @{
            'monitor/stats$' = { $script:n = $script:n + 1; New-StubResponse -ContentType 'application/xml' -Content $(if ($script:n -eq 1) { $script:Running } else { $script:Partial }) }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":true}' }
            'favicon'        = { throw (New-StubHttpError -StatusCode 302 -Location 'https://192.0.2.30/portal') }
        }
        $script:n = 0
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{ Release = '26.06' }) -PollSeconds 0 -ServiceWaitSeconds 0
        $r.Ok | Should -BeFalse
        ($r.Checks | Where-Object Number -eq 3).Result | Should -Be 'failed'
        ($r.Checks | Where-Object Number -eq 3).Detail | Should -Match "not release 26\.06"
        ($r.Checks | Where-Object Number -eq 4).Result | Should -Be 'failed'
        ($r.Checks | Where-Object Number -eq 4).Detail | Should -Match 'TUNNEL_GATEWAY=NOT_RUNNING'
        ($r.Checks | Where-Object Number -eq 5).Result | Should -Be 'failed'
        ($r.Checks | Where-Object Number -eq 6).Result | Should -Be 'failed'
        ($r.Checks | Where-Object Number -eq 6).Detail | Should -Match 'REDIRECT:'
    }
    It 'reports instead of judging when no intent is given, and fails the stats check on a login page' {
        Set-Routes @{
            'monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content $script:Running }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'        = { New-StubResponse -Content 'ico' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{ Release = ''; Quiesce = $null; Services = @() }) -PollSeconds 0
        $r.Ok | Should -BeTrue
        ($r.Checks | Where-Object Number -eq 3).Result | Should -Be 'reported'
        ($r.Checks | Where-Object Number -eq 4).Result | Should -Be 'reported'
        ($r.Checks | Where-Object Number -eq 5).Result | Should -Be 'reported'
        Set-Routes @{
            'monitor/stats$' = { New-StubResponse -ContentType 'text/html' -Content '<html>login</html>' }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'        = { New-StubResponse -Content 'ico' }
        }
        $r2 = Test-UagDeployed -Auth $script:Auth -Dir (Join-Path $script:Work 'b') -Expected (New-Expected @{}) -PollSeconds 0
        $r2.Ok | Should -BeFalse
        ($r2.Checks | Where-Object Number -eq 2).Result | Should -Be 'failed'
        ($r2.Checks | Where-Object Number -eq 2).Detail | Should -Match 'not XML|not accessPointStatusAndStats'
        ($r2.Checks | Where-Object Number -eq 4).Result | Should -Be 'notRun'
    }
    It 'waits for an expected service the stats do not carry yet, then confirms it (0.7.3, seen live after a first boot)' {
        $noView = [regex]::Replace($script:Running, '(?s)<viewEdgeServiceStats>.*?</viewEdgeServiceStats>', '')
        $script:n = 0
        Set-Routes @{
            'monitor/stats$' = { $script:n = $script:n + 1; New-StubResponse -ContentType 'application/xml' -Content $(if ($script:n -le 2) { $noView } else { $script:Running }) }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'        = { New-StubResponse -Content 'ico' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{}) -PollSeconds 0 -ServiceWaitSeconds 20 6> $null
        $r.Ok | Should -BeTrue
        ($r.Checks | Where-Object Number -eq 4).Result | Should -Be 'ok'
        ($r.Checks | Where-Object Number -eq 4).Detail | Should -Match 'reported after \d+ s'
        $script:n | Should -Be 4 -Because 'two reads without the service, the read which carried it, the confirmation'
    }
    It 'starts the pair over when a service drops out between the two reads, within the window (0.8.7, seen live after an import)' {
        $noTunnel = [regex]::Replace($script:Running, '(?s)<tunnelGatewayEdgeServiceStats>.*?</tunnelGatewayEdgeServiceStats>', '')
        $noTunnel | Should -Not -Match 'TUNNEL_GATEWAY' -Because 'the fixture carries the Tunnel Gateway node'
        $script:n = 0
        Set-Routes @{
            'monitor/stats$' = { $script:n = $script:n + 1; New-StubResponse -ContentType 'application/xml' -Content $(if ($script:n -eq 2) { $noTunnel } else { $script:Running }) }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'        = { New-StubResponse -Content 'ico' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{}) -PollSeconds 0 -ServiceWaitSeconds 20 6> $null
        $r.Ok | Should -BeTrue
        ($r.Checks | Where-Object Number -eq 4).Result | Should -Be 'ok'
        ($r.Checks | Where-Object Number -eq 4).Detail | Should -Match 'dropped out once between reads and came back: TUNNEL_GATEWAY=not reported'
        $script:n | Should -Be 4 -Because 'a good read, the read without the service, a good read, its confirmation'
        # outside the window the broken pair is the verdict
        $script:n = 0
        $r2 = Test-UagDeployed -Auth $script:Auth -Dir (Join-Path $script:Work 'drop0') -Expected (New-Expected @{}) -PollSeconds 0 -ServiceWaitSeconds 0 6> $null
        ($r2.Checks | Where-Object Number -eq 4).Result | Should -Be 'failed'
        ($r2.Checks | Where-Object Number -eq 4).Detail | Should -Match 'not RUNNING on both reads 0 s apart: TUNNEL_GATEWAY=not reported \(2 read\(s\)\)'
    }
    It 'reads each WEB_REVERSE_PROXY instance from its own node (0.8.7)' {
        $wrp = { param($s) "<webReverseProxyStats><identifier>WEB_REVERSE_PROXY</identifier><edgeServiceStatus><status>$s</status></edgeServiceStatus></webReverseProxyStats>" }
        $two = $script:Running.Replace('</accessPointStatusAndStats>', (& $wrp 'RUNNING') + (& $wrp 'STOPPED') + '</accessPointStatusAndStats>')
        $root = ([xml]$two).accessPointStatusAndStats
        $st = @(Get-UagServiceStates -StatsRoot $root -Expected @('WEB_REVERSE_PROXY', 'WEB_REVERSE_PROXY', 'WEB_REVERSE_PROXY'))
        @($st | ForEach-Object Status) | Should -Be @('RUNNING', 'STOPPED', 'not reported')
        Format-UagServiceList -Services @('WEB_REVERSE_PROXY', 'WEB_REVERSE_PROXY', 'TUNNEL_GATEWAY') | Should -Be 'WEB_REVERSE_PROXY (2), TUNNEL_GATEWAY'
        Format-UagServiceList -Services @() | Should -Be 'none'
    }
    It 'gives up on a service still not reported at the end of the window (0.7.3)' {
        $noView = [regex]::Replace($script:Running, '(?s)<viewEdgeServiceStats>.*?</viewEdgeServiceStats>', '')
        Set-Routes @{
            'monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content $noView }
            'config/system$' = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'        = { New-StubResponse -Content 'ico' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{}) -PollSeconds 0 -ServiceWaitSeconds 2 6> $null
        ($r.Checks | Where-Object Number -eq 4).Result | Should -Be 'failed'
        ($r.Checks | Where-Object Number -eq 4).Detail | Should -Match 'after waiting \d+ s of 2'
        ($r.Checks | Where-Object Number -eq 4).Detail | Should -Match 'VIEW=not reported'
    }
    It 'lists the legacy TLS keys instead of judging them and reads the SP metadata from its own endpoint (0.7.3, seen live)' {
        $iniPath = Join-Path $script:Work 'legacy.ini'
        [IO.File]::WriteAllText($iniPath, "[General]`nname=UAG1-2609`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntls11Enabled=false`nssl30Enabled=false`ntls12Enabled=true`n`n[SAMLServiceProviderMetadata]`nspName1=sp.example.test`nmetadataXml1=sp.xml`n")
        $intent = Get-UagIniIntent -Ini (ConvertFrom-UagDeployIni $iniPath)
        @($intent.Legacy).Count | Should -Be 2
        ($intent.Legacy -join "`n") | Should -Match '\[General\] tls11Enabled=false: TLS 1\.1'
        @($intent.Entries | Where-Object { $_.Key -in @('tls11Enabled', 'ssl30Enabled') }).Count | Should -Be 0
        @($intent.Entries | Where-Object { $_.Key -eq 'tls12Enabled' }).Count | Should -Be 1
        $settings = [pscustomobject]@{ systemSettings = [pscustomobject]@{ ceipEnabled = $false; tls12Enabled = $true }; serviceProviderMetadataList = [pscustomobject]@{ items = @() } }
        Set-Routes @{
            'monitor/stats$'      = { New-StubResponse -ContentType 'application/xml' -Content $script:Running }
            'config/system$'      = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'             = { New-StubResponse -Content 'ico' }
            'config/sp-metadata$' = { New-StubResponse -Content '{"items":[{"spName":"sp.example.test","encryptAssertion":false,"metadataXml":"<x/>"}]}' }
        }
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected (New-Expected @{}) -PollSeconds 0 -Intent $intent -Settings $settings
        $c7 = $r.Checks | Where-Object Number -eq 7
        $c7.Result | Should -Be 'ok'
        $c7.Detail | Should -Match '2 legacy key\(s\) the appliance no longer stores \(\[General\] (tls11Enabled|ssl30Enabled), \[General\] (tls11Enabled|ssl30Enabled)\)'
        $c7.Detail | Should -Match 'SP list read from /v1/config/sp-metadata \(1 item\(s\)\)'
        @($settings.serviceProviderMetadataList.items).Count | Should -Be 0 -Because 'the caller''s aggregate is left as it was'
        @((Get-Content (Join-Path $script:Dir 'config-check.json') -Raw | ConvertFrom-Json).legacy).Count | Should -Be 2
        Set-Routes @{
            'monitor/stats$'      = { New-StubResponse -ContentType 'application/xml' -Content $script:Running }
            'config/system$'      = { New-StubResponse -Content '{"quiesceMode":false}' }
            'favicon'             = { New-StubResponse -Content 'ico' }
            'config/sp-metadata$' = { New-StubResponse -Content '{"items":[]}' }
        }
        $r2 = Test-UagDeployed -Auth $script:Auth -Dir (Join-Path $script:Work 'sp2') -Expected (New-Expected @{}) -PollSeconds 0 -Intent $intent -Settings $settings
        $c7b = $r2.Checks | Where-Object Number -eq 7
        $c7b.Result | Should -Be 'failed'
        $c7b.Detail | Should -Match "spName1: INI 'sp\.example\.test', appliance <absent>"
        $c7b.Detail | Should -Match 'UAGW00384'
    }
}
