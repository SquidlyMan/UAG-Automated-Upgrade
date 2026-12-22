# UAG-Automated-Deploy.ps1: the Deploy plan rules, the pre-flight
# helpers, the wait for the new appliance, and checks 1 and 7 of
# Test-UagDeployed. The checks of an INI have their tests in
# tests/DeployLint.Tests.ps1. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-deploy-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'
    Copy-Item -Path (Get-FixturePath 'ini') -Destination $script:IniDir -Recurse
    $script:RequestTimeout = 30
    $SkipCertificateCheck = $false
    $script:VcSkipCert = $false
    $script:Routes = [ordered]@{}
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    function script:Set-Routes([hashtable]$Map) { $script:Routes = [ordered]@{}; foreach ($k in $Map.Keys) { $script:Routes[$k] = $Map[$k] }; $script:Calls.Clear() }
    function script:New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function script:Write-Ini([string]$Name, [string]$Text) { $p = Join-Path $script:IniDir $Name; [IO.File]::WriteAllText($p, $Text); return $p }
    $script:Good = Join-Path $script:IniDir 'good-twonic.ini'
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Resolve-UagDeployPackage and Resolve-UagIniPath' {
    It 'finds the package, its folder and an OVF Tool path; refuses a lone uagdeploy.ps1' {
        $p = Resolve-UagDeployPackage -UagDeployScript (Join-Path $script:Pkg 'uagdeploy.ps1')
        $p.Dir | Should -Be $script:Pkg
        $p.ScriptPath | Should -Be (Join-Path $script:Pkg 'uagdeploy.ps1')
        $p.OvfToolPath | Should -Not -BeNullOrEmpty
        $lone = Join-Path $script:Work 'lone'; $null = New-Item -ItemType Directory -Path $lone -Force
        Copy-Item (Join-Path $script:Pkg 'uagdeploy.ps1') $lone
        { Resolve-UagDeployPackage -UagDeployScript (Join-Path $lone 'uagdeploy.ps1') } | Should -Throw '*uagdeploy.psm1 is not next to*'
        { Resolve-UagDeployPackage -UagDeployScript (Join-Path $script:Work 'missing.ps1') } | Should -Throw '*not found*'
    }
    It 'reads the OVF Tool path from the uagdeploy.ps1 in use and notes it only when the file is missing (0.7.2)' {
        $edited = Join-Path $script:Work 'edited'; $null = New-Item -ItemType Directory -Path $edited -Force
        Copy-Item (Join-Path $script:Pkg 'uagdeploy.psm1') $edited
        $tool = Join-Path $script:Work 'ovftool-here'; [IO.File]::WriteAllText($tool, '')
        [IO.File]::WriteAllText((Join-Path $edited 'uagdeploy.ps1'), ((Get-Content (Join-Path $script:Pkg 'uagdeploy.ps1') -Raw) + "`n`$winOvftoolPath=`"$tool`"`n`$unixOvftoolPath=`"$tool`"`n"))
        $p = Resolve-UagDeployPackage -UagDeployScript (Join-Path $edited 'uagdeploy.ps1')
        $p.Notes | Should -BeNullOrEmpty
        $p.OvfToolPath | Should -Be $tool
        Remove-Item -LiteralPath $tool -Force
        $p2 = Resolve-UagDeployPackage -UagDeployScript (Join-Path $edited 'uagdeploy.ps1')
        @($p2.Notes | Where-Object { $_ -match [regex]::Escape($tool) }).Count | Should -Be 1
    }
    It 'resolves a workbook IniFile rooted, relative, with a missing suffix, and empty when absent' {
        Resolve-UagIniPath -IniFile 'good-twonic.ini' -IniRoot $script:IniDir | Should -Be $script:Good
        Resolve-UagIniPath -IniFile 'good-twonic' -IniRoot $script:IniDir | Should -Be $script:Good
        Resolve-UagIniPath -IniFile $script:Good -IniRoot '/nowhere' | Should -Be $script:Good
        Resolve-UagIniPath -IniFile 'nope.ini' -IniRoot $script:IniDir | Should -Be ''
        Resolve-UagIniPath -IniFile '' -IniRoot $script:IniDir | Should -Be ''
    }
}

Describe 'Get-UagDeployPlan (the one-script rules on top of the first checks)' {
    It 'passes the good two-NIC INI and verifies at the management address (ip1)' {
        $plan = Get-UagDeployPlan -Row (New-Row @{}) -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $plan.AllErrors | Should -BeNullOrEmpty
        $plan.VmName | Should -Be 'UAG1'
        $plan.ManagementAddress | Should -Be '198.51.100.10'
        $plan.VerifyTarget | Should -Be '198.51.100.10'
        $plan.Name | Should -Be 'UAG1'; $plan.Port | Should -Be 9443
        $plan.Ini.ContainsKey('Horizon') | Should -BeTrue
    }
    It 'keeps a NewName different from the INI name an error for a plan made without a preparation (0.10.7: with one, the name goes into the prepared INI) and warns when Name differs' {
        $plan = Get-UagDeployPlan -Row (New-Row @{ NewName = 'UAG1-NEW' }) -IniPath $script:Good -DeployDir $script:Pkg
        @($plan.AllErrors | Where-Object { $_ -match "NewName 'UAG1-NEW' differs from the INI name 'UAG1' and this plan was made without the preparation" }).Count | Should -Be 1
        $plan2 = Get-UagDeployPlan -Row (New-Row @{ Name = 'GATEWAY1' }) -IniPath $script:Good -DeployDir $script:Pkg
        $plan2.AllErrors | Should -BeNullOrEmpty
        @($plan2.AllWarnings | Where-Object { $_ -match "Name 'GATEWAY1' differs from the INI VM name 'UAG1'" }).Count | Should -Be 1
        $plan3 = Get-UagDeployPlan -Row (New-Row @{ Name = 'GATEWAY1'; NewName = 'UAG1' }) -IniPath $script:Good -DeployDir $script:Pkg
        $plan3.AllErrors | Should -BeNullOrEmpty
        @($plan3.AllWarnings | Where-Object { $_ -match 'differs from the INI VM name' }).Count | Should -Be 0
    }
    It 'verifies at ip0 on one NIC and warns about a workbook Fqdn on the wrong NIC' {
        $one = Write-Ini 'one.ini' ((Get-Content $script:Good -Raw) -replace 'deploymentOption=twonic', 'deploymentOption=onenic' -replace '(?m)^(ip1|netmask1|netManagementNetwork)=.*\r?\n', '')
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'one.ini'; Fqdn = '192.0.2.10' }) -IniPath $one -DeployDir $script:Pkg
        $plan.AllErrors | Should -BeNullOrEmpty
        $plan.VerifyTarget | Should -Be '192.0.2.10'
        $plan2 = Get-UagDeployPlan -Row (New-Row @{ Fqdn = '192.0.2.10' }) -IniPath $script:Good -DeployDir $script:Pkg
        @($plan2.AllWarnings | Where-Object { $_ -match 'Internet-facing address \(ip0\)' }).Count | Should -Be 1
    }
    It 'refuses the layouts on which the module exits inside the child: a proxy without proxyPattern, a Tunnel without an id' {
        $wrp = Write-Ini 'wrp.ini' ((Get-Content $script:Good -Raw) + "`n[WebReverseProxy1]`nproxyDestinationUrl=https://intranet.example.test`n")
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'wrp.ini' }) -IniPath $wrp -DeployDir $script:Pkg
        @($plan.AllErrors | Where-Object { $_ -match '\[WebReverseProxy1\] proxyPattern is missing' }).Count | Should -Be 1
        $tun = Write-Ini 'tun.ini' ((Get-Content $script:Good -Raw) + "`n[AirwatchTunnelGateway]`napiServerUsername=svc`napiServerUrl=https://uem.example.test`nairwatchServerHostname=uem.example.test`n")
        $plan2 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'tun.ini' }) -IniPath $tun -DeployDir $script:Pkg
        @($plan2.AllErrors | Where-Object { $_ -match '\[AirwatchTunnelGateway\] needs tunnelConfigurationId or organizationGroupCode' }).Count | Should -Be 1
        $plan2.UemKinds | Should -Be @('AirwatchTunnelGateway')
    }
    It 'warns when the INI turns admin SAML on (the local admin is off at first boot): the browser login on the new appliance' {
        $saml = Write-Ini 'saml.ini' ((Get-Content $script:Good -Raw) + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n")
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'saml.ini' }) -IniPath $saml -DeployDir $script:Pkg
        $hits = @($plan.AllWarnings | Where-Object { $_ -match 'adminSAMLSettings\] enable=true' })
        $hits.Count | Should -Be 1
        $hits[0] | Should -Match 'browser login on the new appliance'
    }
    It 'collapses the keys with an empty value into one warning per INI (0.7.2)' {
        $empty = Write-Ini 'empty.ini' ((Get-Content $script:Good -Raw) + "`ntrustedCert1=`ntrustedCert2=`n")
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'empty.ini' }) -IniPath $empty -DeployDir $script:Pkg
        $hits = @($plan.AllWarnings | Where-Object { $_ -match 'empty value' })
        $hits.Count | Should -Be 1
        $hits[0] | Should -Match '2 key\(s\) with an empty value'
        $hits[0] | Should -Match 'trustedCert1 \(line \d+\), trustedCert2 \(line \d+\)'
    }
    It 'carries the first refusals (UAG-14474, the combined SEG flag) as errors' {
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'quoted-values.ini' }) -IniPath (Join-Path $script:IniDir 'quoted-values.ini') -DeployDir $script:Pkg
        ($plan.AllErrors -join "`n") | Should -Match 'UAG-14474'
        $plan2 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'seg-cg-combined.ini' }) -IniPath (Join-Path $script:IniDir 'seg-cg-combined.ini') -DeployDir $script:Pkg
        ($plan2.AllErrors -join "`n") | Should -Match 'secureEmailGatewayEnabled=true'
    }
}

Describe 'Get-UagDeployConflicts' {
    It 'errors on two selected rows sharing a VM name or an address, warns when the other row is outside the selection' {
        $rows = @((New-Row @{ IniFile = 'dup-name-a.ini'; Name = 'A' }), (New-Row @{ IniFile = 'dup-name-b.ini'; Name = 'B'; Line = 3 }))
        $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath (Join-Path $script:IniDir $_.IniFile) -DeployDir $script:Pkg })
        $c = Get-UagDeployConflicts -EnabledRows $rows -IniRoot $script:IniDir -Plans $plans
        @($c.Errors | Where-Object { $_ -match "^VM name '" }).Count | Should -Be 1
        $c2 = Get-UagDeployConflicts -EnabledRows $rows -IniRoot $script:IniDir -Plans @($plans[0])
        $c2.Errors | Should -BeNullOrEmpty
        @($c2.Warnings | Where-Object { $_ -match 'outside the selection' }).Count | Should -BeGreaterThan 0
    }
}

Describe 'Test-UagDeployParallel' {
    It 'is serial below two, off Windows, with -OvfToolPrompts, or when the child would prompt' {
        $plan = Get-UagDeployPlan -Row (New-Row @{}) -IniPath $script:Good -DeployDir $script:Pkg
        (Test-UagDeployParallel -Plans @($plan) -ThrottleLimit 1).Parallel | Should -BeFalse
        $r = Test-UagDeployParallel -Plans @($plan) -ThrottleLimit 4
        if ($IsWindows) { $r.Parallel | Should -BeTrue } else { $r.Parallel | Should -BeFalse; $r.Reason | Should -Match 'Windows' }
        (Test-UagDeployParallel -Plans @($plan) -ThrottleLimit 4 -OvfToolPrompts).Reason | Should -Match 'OvfToolPrompts'
        # 0.9.0: the community prompt is predicted only as the module raises it,
        # [SnmpSettings] version=V1_V2C AND [General] snmpEnabled=true (uagdeploy.psm1 26.09, 4207-4208).
        $snmp = Write-Ini 'snmp.ini' (((Get-Content $script:Good -Raw) -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=true") + "`n[SnmpSettings]`nversion=V1_V2C`n")
        $p2 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'snmp.ini' }) -IniPath $snmp -DeployDir $script:Pkg
        $r2 = Test-UagDeployParallel -Plans @($p2) -ThrottleLimit 4
        $r2.Reason | Should -Match 'the child would prompt \(SNMP v1/v2c community name\); -AllowChildPrompts puts the prompts in the windows'
        @($r2.Prompts) | Should -Be @('SNMP v1/v2c community name')
        $snmpOff = Write-Ini 'snmp-off.ini' ((Get-Content $script:Good -Raw) + "`n[SnmpSettings]`nversion=V1_V2C`n")
        $p3 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'snmp-off.ini' }) -IniPath $snmpOff -DeployDir $script:Pkg
        (Test-UagDeployParallel -Plans @($p3) -ThrottleLimit 4).Reason | Should -Not -Match 'SNMP' -Because 'without snmpEnabled=true the module never asks for the community name'
        @((Test-UagDeployParallel -Plans @($p3) -ThrottleLimit 4).Prompts).Count | Should -Be 0
    }
    It 'with -AllowChildPrompts the prompts become a note, and -LimitNotGiven names the not-given default first (0.9.0)' {
        $snmp = Write-Ini 'snmp2.ini' (((Get-Content $script:Good -Raw) -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=true") + "`n[SnmpSettings]`nversion=V1_V2C`n")
        $p2 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'snmp2.ini' }) -IniPath $snmp -DeployDir $script:Pkg
        $r = Test-UagDeployParallel -Plans @($p2) -ThrottleLimit 4 -AllowChildPrompts
        $r.Reason | Should -Not -Match 'SNMP'
        @($r.Prompts) | Should -Be @('SNMP v1/v2c community name')
        if ($IsWindows) { $r.Parallel | Should -BeTrue } else { $r.Reason | Should -Be 'separate windows need Windows' }
        $n = Test-UagDeployParallel -Plans @($p2) -ThrottleLimit 1 -LimitNotGiven
        $n.Parallel | Should -BeFalse
        $n.Reason | Should -Match '^-ThrottleLimit not given \(the default keeps a cycle in this console\)'
        $n.Reason | Should -Not -Match '-ThrottleLimit 1'
        $notes = @(Get-UagChildPromptNotes -Prompts @('SNMP v1/v2c community name') -AllowChildPrompts -Windows -Cycle -InPlace -ChildTimeoutMinutes 30)
        $notes | Should -Contain '[note] -ChildTimeoutMinutes 30 in effect: child prompts are predicted; give the parameter to change it'
        $notes | Should -Contain '[note] -AllowChildPrompts with -InPlace: an appliance is powered off while its window waits on the keyboard; -ChildTimeoutMinutes 30 bounds the wait'
        @(Get-UagChildPromptNotes -Prompts @() -AllowChildPrompts) | Should -Be @('[note] -AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run')
        @(Get-UagChildPromptNotes -Prompts @('SNMP v1/v2c community name') -LimitAboveOne) | Should -Be @('[note] the INIs predict a child prompt (SNMP v1/v2c community name); without -AllowChildPrompts the children run one after the other in this console')
    }
}

Describe 'Wait-UagAdminApi' {
    BeforeEach {
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            $script:Calls.Add("$Method $Uri")
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
    }
    It 'returns an open session once the login and the stats root answer, after connection failures' {
        $script:Attempts = 0
        Set-Routes @{ '/rest/v1/jwt/login$' = { $script:Attempts++; if ($script:Attempts -lt 3) { throw [System.Net.Http.HttpRequestException]::new('Connection refused') }; New-StubResponse -ContentType 'application/json' -Content '{"accessToken":"tok-boot","refreshToken":"r"}' }
                      '/rest/v1/monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml') }
                      '/rest/v1/jwt/invalidate$' = { New-StubResponse -ContentType 'text/plain' -Content '' } }
        $w = Wait-UagAdminApi -BaseUri 'https://198.51.100.10:9443' -Credential $script:Cred -TimeoutMinutes 1 -PollSeconds 1 -TimeoutSec 5
        $w.Ok | Should -BeTrue
        $w.Last | Should -Match 'uagVersion 26\.09'
        $w.Auth.Token | Should -Be 'tok-boot'
        $script:Attempts | Should -Be 3
        Close-UagAuth -Auth $w.Auth
    }
    It 'stops at once on a redirect (the INI enabled admin SAML) and gives up at the timeout' {
        Set-Routes @{ '/rest/v1/jwt/login$' = { throw (New-StubHttpError -StatusCode 302 -Location 'https://198.51.100.10:9443/login/saml2/sso/admin') } }
        $w = Wait-UagAdminApi -BaseUri 'https://198.51.100.10:9443' -Credential $script:Cred -TimeoutMinutes 5 -PollSeconds 1 -TimeoutSec 5
        $w.Ok | Should -BeFalse
        $w.Last | Should -Match 'admin SAML'
        $script:Calls.Count | Should -Be 1
        Set-Routes @{ '/rest/v1/jwt/login$' = { throw (New-StubHttpError -StatusCode 503) } }
        $started = Get-Date
        $w2 = Wait-UagAdminApi -BaseUri 'https://198.51.100.10:9443' -Credential $script:Cred -TimeoutMinutes 0 -PollSeconds 1 -TimeoutSec 5
        $w2.Ok | Should -BeFalse
        $w2.Last | Should -Match '503'
        ((Get-Date) - $started).TotalSeconds | Should -BeLessThan 10
    }
    It 'with -AdminSaml: a redirect on the unauthenticated probe means up, without any login (0.7.2)' {
        $script:Probes = 0
        Set-Routes @{ '/rest/v1/config/system$' = { $script:Probes++; if ($script:Probes -lt 3) { throw [System.Net.Http.HttpRequestException]::new('Connection refused') }; throw (New-StubHttpError -StatusCode 302 -Location 'https://198.51.100.10:9443/login/saml2/sso/admin') } }
        $w = Wait-UagAdminApi -BaseUri 'https://198.51.100.10:9443' -Credential $script:Cred -TimeoutMinutes 1 -PollSeconds 1 -TimeoutSec 5 -AdminSaml
        $w.Ok | Should -BeTrue
        $w.Auth | Should -BeNullOrEmpty
        $w.LocalAdminActive | Should -BeFalse
        $w.Last | Should -Match 'redirects to the SAML login'
        $script:Probes | Should -Be 3
        @($script:Calls | Where-Object { $_ -match '/rest/v1/jwt/login' }).Count | Should -Be 0 -Because 'the local admin is never tried when the INI turns admin SAML on'
    }
    It 'with -AdminSaml: a 401 on the probe means the local admin still answers, so the JWT round runs and says so (0.7.2)' {
        Set-Routes @{ '/rest/v1/config/system$' = { throw (New-StubHttpError -StatusCode 401) }
                      '/rest/v1/jwt/login$' = { New-StubResponse -ContentType 'application/json' -Content '{"accessToken":"tok-boot","refreshToken":"r"}' }
                      '/rest/v1/monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml') }
                      '/rest/v1/jwt/invalidate$' = { New-StubResponse -ContentType 'text/plain' -Content '' } }
        $w = Wait-UagAdminApi -BaseUri 'https://198.51.100.10:9443' -Credential $script:Cred -TimeoutMinutes 1 -PollSeconds 1 -TimeoutSec 5 -AdminSaml
        $w.Ok | Should -BeTrue
        $w.Auth.Token | Should -Be 'tok-boot'
        $w.LocalAdminActive | Should -BeTrue
        $w.Last | Should -Match 'local admin answers although the INI turns admin SAML on'
        Close-UagAuth -Auth $w.Auth
    }
}

Describe 'Check 7: the INI intent against the aggregate' {
    It 'names a mismatch, an absent service and a wrong address; the WRP default instanceId and the Airwatch gate hold' {
        $ini = @{ General = @{ uagName = 'other.example.test'; ip0 = '192.0.2.99'; deploymentOption = 'twonic-L'; sshEnabled = 'true' }
                  Horizon = @{ proxyDestinationUrl = 'https://cs.example.test/' }
                  WebReverseProxy = @{ proxyDestinationUrl = 'https://x.example.test'; proxyPattern = '(/x(.*))' }
                  WebReverseProxy1 = @{ proxyDestinationUrl = 'https://intranet.example.test'; proxyPattern = '(/|/intranet(.*))' }
                  Airwatch = @{ apiServerUrl = 'https://uem.example.test'; tunnelGatewayEnabled = 'false' } }
        $full = Get-Content (Get-FixturePath 'json/settings-uag3-full.json') -Raw | ConvertFrom-Json -Depth 100
        $sys = Get-Content (Get-FixturePath 'xml/system-uag3.json') -Raw | ConvertFrom-Json -Depth 100
        $intent = Get-UagIniIntent -Ini $ini
        @($intent.Entries | Where-Object { $_.Section -eq 'WebReverseProxy' }).Path | Should -Match 'instanceId=0\]'
        @($intent.Entries | Where-Object { $_.Section -eq 'WebReverseProxy1' }).Path | Should -Match 'instanceId=1\]'
        @($intent.Entries | Where-Object { $_.Section -eq 'Airwatch' }).Count | Should -Be 0
        @($intent.Skipped | Where-Object { $_.StartsWith('[Airwatch] apiServerUrl:') -and $_ -match 'tunnelGatewayEnabled' }).Count | Should -Be 1
        $cmp = Compare-UagIniIntent -Intent $intent -Settings $full -System $sys
        ($cmp.Results | Where-Object { $_.Key -eq 'uagName' }).Result | Should -Be 'mismatch'
        ($cmp.Results | Where-Object { $_.Key -eq 'ip0' }).Result | Should -Be 'mismatch'
        ($cmp.Results | Where-Object { $_.Key -eq 'deploymentOption' }).Result | Should -Be 'mismatch' -Because 'twonic-L means twonic-large, the appliance says twonic'
        ($cmp.Results | Where-Object { $_.Section -eq 'Horizon' -and $_.Key -eq 'proxyDestinationUrl' }).Result | Should -Be 'ok' -Because 'a trailing slash is ignored'
        ($cmp.Results | Where-Object { $_.Section -eq 'WebReverseProxy' }).Result | Should -Be @('absent', 'absent')
        ($cmp.Results | Where-Object { $_.Section -eq 'WebReverseProxy1' -and $_.Key -eq 'proxyDestinationUrl' }).Result | Should -Be 'absent' -Because 'the fixture names its instance intranet, not 1'
        ($cmp.Results | Where-Object { $_.Key -eq 'sshEnabled' }).Result | Should -Be 'ok'
        ($cmp.Results | Where-Object { $_.Section -eq '(deploy)' }).Result | Should -Be 'ok'
        $cmpNoSys = Compare-UagIniIntent -Intent $intent -Settings $full
        ($cmpNoSys.Results | Where-Object { $_.Key -eq 'sshEnabled' }).Result | Should -Be 'absent'
    }
    It 'applies the value rules: bool, int, url, ip, option, thumbprints, istring' {
        Test-UagIntentValue -Expected 'true' -Actual $true -Rule 'bool' | Should -BeTrue
        Test-UagIntentValue -Expected 'TRUE' -Actual 'false' -Rule 'bool' | Should -BeFalse
        Test-UagIntentValue -Expected '22' -Actual '22' -Rule 'int' | Should -BeTrue
        Test-UagIntentValue -Expected '022' -Actual 22 -Rule 'int' | Should -BeTrue
        Test-UagIntentValue -Expected 'https://A.Example.test/' -Actual 'https://a.example.test' -Rule 'url' | Should -BeTrue
        Test-UagIntentValue -Expected '2001:0db8:0000:0000:0000:0000:0000:0001' -Actual '2001:db8::1' -Rule 'ip' | Should -BeTrue
        Test-UagIntentValue -Expected '192.0.2.10' -Actual '192.0.2.11' -Rule 'ip' | Should -BeFalse
        Test-UagIntentValue -Expected 'onenic-L' -Actual 'onenic-large' -Rule 'option' | Should -BeTrue
        Test-UagIntentValue -Expected 'sha256=AB:CD,sha1=12 34' -Actual 'sha1=1234,sha256=abcd' -Rule 'thumbprints' | Should -BeTrue
        Test-UagIntentValue -Expected 'OPENSSL' -Actual 'openssl' -Rule 'istring' | Should -BeTrue
        Test-UagIntentValue -Expected 'UAG3' -Actual 'uag3' -Rule 'string' | Should -BeFalse
        Test-UagIntentValue -Expected 'x' -Actual $null -Rule 'string' | Should -BeFalse
    }
}

Describe 'Test-UagDeployed checks 1 and 7 (with the web cmdlet shadowed)' {
    BeforeEach {
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            $script:Calls.Add("$Method $Uri")
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri $Method) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:Dir = Join-Path $script:Work ([guid]::NewGuid().ToString('n'))
        $script:Auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null; User = 'admin'; TimeoutSec = 30; Logins = 0 }
        $script:Full = Get-Content (Get-FixturePath 'json/settings-uag3-full.json') -Raw | ConvertFrom-Json -Depth 100
        Set-Routes @{ '/rest/v1/monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml') }
                      '/rest/v1/config/system$' = { New-StubResponse -ContentType 'application/json' -Content (Get-FixtureText 'xml/system-uag3.json') }
                      '^https://192\.0\.2\.30/favicon\.ico$' = { New-StubResponse -ContentType 'image/x-icon' -Content 'ico' }
                      '^https://vcenter\.[^/]+/api/session$' = { param($u, $m) if ($m -eq 'DELETE') { New-StubResponse -ContentType '' -Content '' } else { New-StubResponse -StatusCode 201 -ContentType 'application/json' -Content '"tok-123"' } }
                      '^https://vcenter\.[^/]+/api/vcenter/vm\?names=UAG1$' = { New-StubResponse -ContentType 'application/json' -Content '[{"name":"UAG1","vm":"vm-42","power_state":"POWERED_ON"}]' }
                      '^https://vcenter\.[^/]+/api/vcenter/vm\?names=OFF$' = { New-StubResponse -ContentType 'application/json' -Content '[{"name":"OFF","vm":"vm-43","power_state":"POWERED_OFF"}]' }
                      '^https://vcenter\.[^/]+/api/vcenter/vm\?names=(?!UAG1$|OFF$)' = { New-StubResponse -ContentType 'application/json' -Content '[]' } }
        $script:Expected = @{ Release = '26.09'; Services = @('VIEW', 'TUNNEL_GATEWAY'); Quiesce = $false; Ip0 = '192.0.2.30'; HealthCheckUrl = '' }
        $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
    }
    It 'passes check 1 for a powered-on VM, fails it for a powered-off or missing one, skips it without a vCenter' {
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $script:Expected -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter @{ HostName = 'vcenter.example.test'; Port = 443; Credential = $script:VcCred; VmName = 'UAG1' }
        ($r.Checks | Where-Object Number -eq 1).Result | Should -Be 'ok' -Because (($r.Checks | Where-Object Number -eq 1).Detail)
        ($r.Checks | Where-Object Number -eq 1).Detail | Should -Match 'vm-42.*POWERED_ON'
        Test-Path (Join-Path $script:Dir 'vcenter.json') | Should -BeTrue
        @($script:Calls | Where-Object { $_ -match '^DELETE .*api/session' }).Count | Should -Be 1
        $r2 = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $script:Expected -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter @{ HostName = 'vcenter.example.test'; Port = 443; Credential = $script:VcCred; VmName = 'OFF' }
        ($r2.Checks | Where-Object Number -eq 1).Result | Should -Be 'failed'; ($r2.Checks | Where-Object Number -eq 1).Detail | Should -Match 'POWERED_OFF'
        $r3 = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $script:Expected -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter @{ HostName = 'vcenter.example.test'; Port = 443; Credential = $script:VcCred; VmName = 'GHOST' }
        ($r3.Checks | Where-Object Number -eq 1).Result | Should -Be 'failed'; ($r3.Checks | Where-Object Number -eq 1).Detail | Should -Match "no VM named 'GHOST'"
        $r4 = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $script:Expected -PollSeconds 1 -ServiceWaitSeconds 0
        ($r4.Checks | Where-Object Number -eq 1).Result | Should -Be 'notRun'
        ($r4.Checks | Where-Object Number -eq 7).Result | Should -Be 'notRun'
        $r4.Ok | Should -BeTrue
    }
    It 'passes check 7 when the INI agrees with the appliance, fails it on a differing key, writes config-check.json, reads the system object for the ssh keys' {
        $ini = Write-Ini 'agree.ini' "[General]`nname=UAG3`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ndeploymentOption=twonic`nip0=192.0.2.30`nip1=198.51.100.30`nuagName=UAG3`nsshEnabled=true`nsshPort=22`nclockSkewTolerance=600`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`nblastExternalUrl=https://uag3.example.test:8443`n`n[WebReverseProxy1]`ninstanceId=intranet`nproxyDestinationUrl=https://intranet.example.test`nproxyPattern=(/|/intranet(.*))`n`n[AirwatchTunnelGateway]`napiServerUsername=uagsvc`napiServerUrl=https://uem.example.test`ntunnelConfigurationId=tunnel-cfg-1`n"
        $exp = Get-UagVerifyExpectation -Settings $script:Full -IniPath $ini -ExpectRelease ''
        $exp.Line | Should -Match 'key\(s\) to compare, 1 unmapped'
        $r = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $exp.Expected -Intent $exp.Intent -Settings $script:Full -PollSeconds 1 -ServiceWaitSeconds 0
        $c7 = $r.Checks | Where-Object Number -eq 7
        $c7.Result | Should -Be 'ok' -Because $c7.Detail
        $c7.Detail | Should -Match '^\d+ key\(s\) read back equal to the INI; 2 OVF properties'
        $c7.Detail | Should -Match '1 key\(s\) without a mapping'
        @($script:Calls | Where-Object { $_ -match 'config/system' }).Count | Should -Be 2 -Because 'check 5 reads the system object for quiesceMode, check 7 for the ssh keys'
        $ev = Get-Content (Join-Path $script:Dir 'config-check.json') -Raw | ConvertFrom-Json
        $ev.systemObjectRead | Should -BeTrue
        @($ev.results | Where-Object { $_.Key -eq 'sshPort' }).Result | Should -Be 'ok'
        $ev.unmapped | Should -Be @('[General] clockSkewTolerance')
        $bad = Write-Ini 'disagree.ini' ((Get-Content $ini -Raw) -replace 'uagName=UAG3', 'uagName=UAG9' -replace 'https://cs.example.test', 'https://cs9.example.test')
        $exp2 = Get-UagVerifyExpectation -Settings $script:Full -IniPath $bad -ExpectRelease ''
        $r2 = Test-UagDeployed -Auth $script:Auth -Dir $script:Dir -Expected $exp2.Expected -Intent $exp2.Intent -Settings $script:Full -PollSeconds 1 -ServiceWaitSeconds 0
        $c72 = $r2.Checks | Where-Object Number -eq 7
        $c72.Result | Should -Be 'failed'
        $c72.Detail | Should -Match "2 key\(s\) differ, 0 absent"
        $c72.Detail | Should -Match "\[General\] uagName: INI 'UAG9', appliance UAG3"
        $r2.Ok | Should -BeFalse
    }
}

Describe 'The UEM configuration ID keys the module reads (Certificate Manager v1.08)' {
    BeforeAll {
        $script:Base = [IO.File]::ReadAllText($script:Good)
        function script:New-UemPlan([string]$Name, [string]$Section, [string]$IdLine) {
            $text = $script:Base + "`n[$Section]`napiServerUrl=https://uem.example.test`napiServerUsername=svc`nairwatchServerHostname=cg.example.test`n$IdLine`n"
            $path = Write-Ini $Name $text
            return (Get-UagDeployPlan -Row (New-Row @{ IniFile = $Name }) -IniPath $path -DeployDir $script:Pkg -PackageRelease '26.09')
        }
    }
    It 'refuses cgConfigurationId in a Content Gateway section and accepts cgConfigId, whatever the case of the section name' {
        $bad = New-UemPlan 'cg-rest-name.ini' 'AirwatchContentGateway' 'cgConfigurationId=cg-1'
        ($bad.AllErrors -join "`n") | Should -Match 'cgConfigurationId is the REST name; the module reads cgConfigId only'
        $good = New-UemPlan 'cg-module-name.ini' 'AirwatchContentGateway' 'cgConfigId=cg-1'
        ($good.AllErrors -join "`n") | Should -Not -Match 'cgConfigurationId'
        $ui = New-UemPlan 'cg-ui-case.ini' 'AirWatchContentGateway' 'cgConfigId=cg-1'
        ($ui.AllErrors -join "`n") | Should -Not -Match 'cgConfigurationId'
        @(Get-UagIniServices -Ini $ui.Ini) | Should -Contain 'CONTENT_GATEWAY' -Because 'the module reads section names case-insensitively'
        $ui.UemKinds | Should -Contain 'AirwatchContentGateway'
    }
    It 'refuses memConfigId in a Secure Email Gateway section and accepts memConfigurationId' {
        $bad = New-UemPlan 'seg-short-name.ini' 'AirwatchSecureEmailGateway' 'memConfigId=mem-1'
        ($bad.AllErrors -join "`n") | Should -Match 'memConfigId is not read by the module \(memConfigurationId is\)'
        $good = New-UemPlan 'seg-module-name.ini' 'AirwatchSecureEmailGateway' 'memConfigurationId=mem-1'
        ($good.AllErrors -join "`n") | Should -Not -Match 'memConfigId'
        @(Get-UagIniServices -Ini $good.Ini) | Should -Contain 'SEG'
    }
}

Describe 'SAML metadata kind under its two sections (0.7.3)' {
    It 'refuses identity-provider metadata under [SAMLServiceProviderMetadata], accepts the right kinds, refuses the reverse under [IDPExternalMetadata1], and reads with DTDs prohibited' {
        $idp = Join-Path $script:Pkg 'idp.xml'; [IO.File]::WriteAllText($idp, '<md:EntityDescriptor xmlns:md="urn:oasis:names:tc:SAML:2.0:metadata" entityID="idp.example.test"><md:IDPSSODescriptor protocolSupportEnumeration="urn:oasis:names:tc:SAML:2.0:protocol"/></md:EntityDescriptor>')
        $sp = Join-Path $script:Pkg 'sp.xml'; [IO.File]::WriteAllText($sp, '<md:EntityDescriptor xmlns:md="urn:oasis:names:tc:SAML:2.0:metadata" entityID="sp.example.test"><md:SPSSODescriptor protocolSupportEnumeration="urn:oasis:names:tc:SAML:2.0:protocol"/></md:EntityDescriptor>')
        $bad = Write-Ini 'sp-wrong.ini' ((Get-Content $script:Good -Raw) + "`n[SAMLServiceProviderMetadata]`nspName1=idp.example.test`nmetadataXml1=idp.xml`n")
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'sp-wrong.ini' }) -IniPath $bad -DeployDir $script:Pkg
        @($plan.AllErrors | Where-Object { $_ -match 'metadataXml1=idp\.xml points at identity-provider metadata \(IDPSSODescriptor, no SPSSODescriptor\)' }).Count | Should -Be 1
        ($plan.AllErrors -join "`n") | Should -Match 'UAGW00384'
        $good = Write-Ini 'sp-right.ini' ((Get-Content $script:Good -Raw) + "`n[SAMLServiceProviderMetadata]`nspName1=sp.example.test`nmetadataXml1=sp.xml`n`n[IDPExternalMetadata1]`nentityID=idp.example.test`nmetadataXmlFile=idp.xml`n")
        $plan2 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'sp-right.ini' }) -IniPath $good -DeployDir $script:Pkg
        @($plan2.AllErrors | Where-Object { $_ -match 'SSODescriptor' }).Count | Should -Be 0
        $rev = Write-Ini 'idp-wrong.ini' ((Get-Content $script:Good -Raw) + "`n[IDPExternalMetadata1]`nentityID=sp.example.test`nmetadataXmlFile=sp.xml`n")
        $plan3 = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'idp-wrong.ini' }) -IniPath $rev -DeployDir $script:Pkg
        @($plan3.AllErrors | Where-Object { $_ -match 'metadataXmlFile=sp\.xml is not identity-provider metadata \(SPSSODescriptor, no IDPSSODescriptor\)' }).Count | Should -Be 1
        $dtd = Join-Path $script:Pkg 'dtd.xml'; [IO.File]::WriteAllText($dtd, '<!DOCTYPE x [<!ENTITY e "x">]><md:EntityDescriptor xmlns:md="urn:oasis:names:tc:SAML:2.0:metadata"><md:SPSSODescriptor/></md:EntityDescriptor>')
        @(Get-UagSamlMetadataDescriptors -Path $dtd | Where-Object { $_ -like 'unreadable:*' }).Count | Should -Be 1 -Because 'DTDs are prohibited'
    }
}

Describe 'boolTrueOnly: keys uagdeploy writes only when true (0.8.4, seen live on airwatchOutboundProxy)' {
    It 'accepts an absent value for an INI false, demands the key for an INI true, and compares a stored value as a bool' {
        $e = [pscustomobject]@{ Section = 'Airwatch'; Key = 'airwatchOutboundProxy'; Rule = 'boolTrueOnly'; Path = 'systemSettings.airwatchOutboundProxy'; Value = 'false'; Note = '' }
        $settings = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'x' } }
        $intent = [pscustomobject]@{ Entries = @($e) }
        $cmp = Compare-UagIniIntent -Intent $intent -Settings $settings
        $cmp.Results[0].Result | Should -Be 'ok'; $cmp.Results[0].Actual | Should -Be '<absent: not stored when false>'; $cmp.Absent | Should -Be 0
        $e.Value = 'true'
        (Compare-UagIniIntent -Intent $intent -Settings $settings).Results[0].Result | Should -Be 'absent'
        $settings.systemSettings | Add-Member -NotePropertyName airwatchOutboundProxy -NotePropertyValue $true
        (Compare-UagIniIntent -Intent $intent -Settings $settings).Results[0].Result | Should -Be 'ok'
        $e.Value = 'false'
        (Compare-UagIniIntent -Intent $intent -Settings $settings).Results[0].Result | Should -Be 'mismatch'
    }
    It 'maps the module''s write-when-true keys to the rule' {
        foreach ($k in 'airwatchOutboundProxy', 'snmpEnabled', 'enableHTTPHealthMonitor', 'extendedServerCertValidationEnabled', 'forceAuthN', 'allowUnencrypted', 'hostRedirectionEnabled', 'logoutOnCertRemoval', 'pcoipDisableLegacyCertificate', 'enableAuthOnRedirectedSite', 'disableAutoConfigUpdate') {
            @($script:UagIniIntentMap | Where-Object { $_.Key -eq $k -and $_.Rule -eq 'boolTrueOnly' }).Count | Should -BeGreaterOrEqual 1 -Because $k
        }
    }
}

Describe 'The child output relay (0.8.9)' {
    It 'rewrites the OVF Tool progress lines in place and ends a progress run on its own line' {
        $cr = [string][char]13
        $lines = @('Opening OVA source: x.ova', 'Disk progress: 1%', 'Disk progress: 2%', 'Transfer Completed      ', 'Powering on VM: UAG1', 'Task progress: 66%', 'Task progress: 100%', 'Task Completed      ', 'Completed successfully')
        $out = @(. { $lines | Write-UagChildOutput } 6>&1 | ForEach-Object { "$_" })
        $out[0] | Should -Be 'Opening OVA source: x.ova'
        $out[1] | Should -Be ($cr + 'Disk progress: 1%')
        $out[2] | Should -Be ($cr + 'Disk progress: 2%')
        $out[3] | Should -Be '' -Because 'the progress run ends on its own line, the last percentage stays readable (0.8.11)'
        $out[4] | Should -Be 'Transfer Completed      '
        $out[5] | Should -Be 'Powering on VM: UAG1'
        $out[6] | Should -Be ($cr + 'Task progress: 66%')
        $out[7] | Should -Be ($cr + 'Task progress: 100%')
        $out[8] | Should -Be ''
        $out[9] | Should -Be 'Task Completed      '
        $out[10] | Should -Be 'Completed successfully'
        $out.Count | Should -Be 11
        # a run ending on a progress line gets its newline
        $tail = @(. { @('Disk progress: 50%') | Write-UagChildOutput } 6>&1 | ForEach-Object { "$_" })
        $tail.Count | Should -Be 2
        $tail[1] | Should -Be ''
    }
}

Describe 'The validation table (0.8.12)' {
    It 'keeps every header whole and one row per plan for long INI paths, the target once below, an ellipsis for a long file name' {
        $folder = '/srv/share/example-folder/a-long-path-to-the-tool-folder/ini/example-files/2609/'
        $mk = { param($n, $vm, $ip, $at, $file)
            [pscustomobject]@{ Name = $n; Label = "$folder$file"; Path = "$folder$file"; VmName = "$vm-new-appliance"; Option = 'twonic'; Ip0 = $ip; VerifyTarget = $at
                               TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } } }
        $plans = @((& $mk 'uag1-orig' 'uag1' '192.0.2.41' 'uag1-adm.example.test' 'Settings of gate no 1.ini'), (& $mk 'uag2-orig' 'uag2' '192.0.2.42' 'uag2-adm.example.test' 'Settings of gate no 2.ini'))
        $plans[0].Path.Length | Should -BeGreaterOrEqual 95
        # The width is passed in (100): the table is indented two columns like the text around it, and takes one blank
        # between its columns where two would run past the width.
        $lines = @(. { Write-UagPlanTable -Plans $plans -Width 100 } 6>&1 | ForEach-Object { "$_" })
        $lines.Count | Should -Be 6 -Because 'a header, a rule, two rows, a blank line, one target line'
        $lines[0] | Should -Match '^  Name\s+Ini\s+VmName\s+Option\s+Ip0\s+VerifyAt$'
        @($lines | Where-Object { $_ -match '^\s*\S\s*$' }).Count | Should -Be 0 -Because 'no lone letter on a line'
        $lines[2] | Should -Match '^  uag1-orig\s+Settings of gate no 1\.ini\s+uag1\-new-appliance\s+twonic\s+192\.0\.2\.41\s+uag1-adm\.example\.test$'
        $lines[3] | Should -Match '^  uag2-orig\s+Settings of gate no 2\.ini\s'
        foreach ($l in $lines) { $l.Length | Should -BeLessOrEqual 100 }
        $lines[4] | Should -Be ''
        $lines[5] | Should -Be '  vCenter target: vcenter.example.test'
        # A window too narrow for the table: the stacked form, one 'Heading : value' line per column, nothing cut.
        $narrow = @(. { Write-UagPlanTable -Plans $plans -Width 60 } 6>&1 | ForEach-Object { "$_" })
        $narrow | Should -Contain '  Name     : uag1-orig'
        $narrow | Should -Contain '  VerifyAt : uag2-adm.example.test'
        @($narrow | Where-Object { $_.Length -gt 60 }).Count | Should -Be 0
        $p3 = & $mk 'uag3-orig' 'uag3' '192.0.2.43' 'uag3-adm.example.test' ('Gate ' + ('x' * 50) + ' Advanced.ini')
        $t3 = @(. { Write-UagPlanTable -Plans @($p3) -Width 120 } 6>&1 | ForEach-Object { "$_" })
        $m3 = [regex]::Match($t3[2], '^  uag3-orig\s+(Gate x+\.\.\.)\s+uag3\-new-appliance\s')
        $m3.Success | Should -BeTrue
        $m3.Groups[1].Value.Length | Should -Be 40 -Because 'the Ini column is capped at 40 with an ellipsis'
        # a plain text table on its own: widths from the data, no cap
        $plain = @(Format-UagTextTable -Rows @([pscustomobject]@{ A = 'x'; B = 'longer value' }, [pscustomobject]@{ A = 'yy'; B = '' }) -Columns @('A', 'B'))
        $plain | Should -Be @('A  B', '-- ------------', 'x  longer value', 'yy')
    }
}

Describe 'The launcher pieces (0.9.0): Save-UagChildRecord, Start-UagChildWindow, Receive-UagChildJob, the timeout record' {
    BeforeAll {
        [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
        $script:LaunchLog = [System.Collections.Generic.List[string]]::new()
        # The shadowed Start-Process hands back a fake process: the real launcher around it is under test.
        function Start-Process {
            param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [switch]$PassThru)
            if ($script:LaunchThrows) { throw 'STUB: the window could not open' }
            $script:LaunchLog.Add("start file=$FilePath ini=$env:UAG_INI script=$env:UAG_DEPLOY_SCRIPT root=$([bool]$env:UAG_ROOT_PWD) cwd=$WorkingDirectory args=$($ArgumentList.Count)")
            $p = [pscustomobject]@{ Id = 4120; Handle = [IntPtr]1; ExitCode = 0; ExitTime = (Get-Date).AddMinutes(3); HasExited = $true }
            return $p
        }
        $script:LaunchThrows = $false
        $script:VcCredL = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        function New-LaunchRun([object[]]$Rows) { return (Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows $Rows -Parameters @{}) }
        function New-LaunchCtx([string]$RunDir, [hashtable]$Over) {
            $c = @{ RunDir = $RunDir; DeployDir = $script:Pkg; DeployScriptPath = (Join-Path $script:Pkg 'uagdeploy.ps1'); PwshExe = 'pwsh'; ChildTimeoutMinutes = 120
                    VcCred = $script:VcCredL; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; OvfToolPrompts = $false }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
    }
    It 'Save-UagChildRecord writes deployed or failed from both record shapes with one detail shape, the files present, and keeps the child record with timedOut set' {
        $row = New-Row @{}; $run = New-LaunchRun @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $t = Join-Path $dir 'UAG1.transcript.txt'; [IO.File]::WriteAllText($t, "transcript`n")
        $ovf = Join-Path $dir 'UAG1.ovftool-log.txt'; [IO.File]::WriteAllText($ovf, "ovftool log`n")
        $started = (Get-Date).ToString('o')
        $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'pid 4120 started' -Extra @{ child = @{ pid = 4120; startedAt = $started; timedOut = $false } }
        $rows = [System.Collections.Generic.List[object]]::new()
        # The shape of Invoke-UagDeployChild and Receive-UagChildJob: ExitCode present, no TimedOut.
        $okRec = [pscustomobject]@{ Ok = $true; Why = ''; Transcript = $t; OvfToolLog = $ovf; CfgNote = 'deleted /tmp/Omnissa/UAG1.cfg (left behind by uagdeploy; it holds the settings JSON with secrets)'; ExitCode = 0; Minutes = 7.4 }
        $st = Save-UagChildRecord -Plan $plan -Record $okRec -RunDir $run -Rows $rows
        $st.state | Should -Be 'deployed'; $st.steps.deploy.result | Should -Be 'ok'
        $st.steps.deploy.detail | Should -Be 'uagdeploy.ps1 reported success for VM UAG1 after 7.4 min (ovftool finished); the verification decides whether the appliance is deployed. deleted /tmp/Omnissa/UAG1.cfg (left behind by uagdeploy; it holds the settings JSON with secrets)'
        @($st.steps.deploy.files) | Should -Be @($t, $ovf)
        $st.child.pid | Should -Be 4120; $st.child.timedOut | Should -BeFalse
        ([datetime]$st.child.startedAt).ToUniversalTime() | Should -Be ([datetime]::Parse($started, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()) -Because 'the launch record is kept'
        $rows.Count | Should -Be 1; $rows[0].Step | Should -Be 'deploy'; $rows[0].Result | Should -Be 'ok'; $rows[0].DurationSec | Should -Be 444
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'deploy UAG1 OvfDeployed vm=UAG1 minutes=7\.4'
        # The timed-out shape: TimedOut true, ExitCode null; the ovftool log absent.
        $toRec = [pscustomobject]@{ Plan = $plan; Ok = $false; Why = 'still running after 5 min (pid 4120); left running'; Transcript = $t; OvfToolLog = ''; CfgNote = ''; Minutes = 5.1; TimedOut = $true; ExitCode = $null }
        $st2 = Save-UagChildRecord -Plan $plan -Record $toRec -RunDir $run -Rows $rows -Extra @{ note = @{ kind = 'extra' } }
        $st2.state | Should -Be 'failed'; $st2.steps.deploy.result | Should -Be 'failed'
        $st2.steps.deploy.detail | Should -Be "still running after 5 min (pid 4120); left running. Transcript: $t"
        @($st2.steps.deploy.files) | Should -Be @($t)
        $st2.child.pid | Should -Be 4120; $st2.child.timedOut | Should -BeTrue; $st2.note.kind | Should -Be 'extra'
        @($st2.errors) | Should -Contain "still running after 5 min (pid 4120); left running. Transcript: $t"
        $rows.Count | Should -Be 2; $rows[1].Result | Should -Be 'failed'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'deploy UAG1 FAILED still running after 5 min'
        # A minimal record (neither TimedOut nor ExitCode) on a state without a child record: no child record appears.
        $run2 = New-LaunchRun @($row)
        $min = [pscustomobject]@{ Ok = $false; Why = 'exit code 1'; Transcript = $t; OvfToolLog = ''; CfgNote = ''; Minutes = 0.2 }
        $st3 = Save-UagChildRecord -Plan $plan -Record $min -RunDir $run2
        $st3.state | Should -Be 'failed'; $st3.steps.deploy.detail | Should -Be "exit code 1. Transcript: $t"
        $st3.PSObject.Properties['child'] | Should -BeNullOrEmpty -Because 'the console path of Deploy mode writes none'
    }
    It 'Start-UagChildWindow writes the launch copy only without -OvfToolPrompts, sets and clears the eight variables around Start-Process, names the window, and deletes the copy when the launch throws' {
        $script:LaunchLog.Clear(); $script:LaunchThrows = $false
        $row = New-Row @{}; $run = New-LaunchRun @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $job = Start-UagChildWindow -Plan $plan -Context (New-LaunchCtx $run @{}) -WindowTitle 'uagdeploy UAG1 (good-twonic.ini): answer this window''s prompts here'
        $job.Proc.Id | Should -Be 4120; $job.SafeVm | Should -Be 'UAG1'; $job.TimedOut | Should -BeFalse; $job.Started | Should -BeOfType [datetime]
        $job.Dir | Should -Be (Join-Path (Join-Path $run 'deploy') 'UAG1')
        $job.Transcript | Should -Be (Join-Path $job.Dir 'UAG1.transcript.txt')
        $job.LaunchIni | Should -Be (Join-Path $job.Dir 'UAG1.launch.ini')
        Test-Path $job.LaunchIni | Should -BeTrue -Because 'the copy lives until the child ends (Receive-UagChildJob deletes it)'
        (Get-Content $job.LaunchIni -Raw) | Should -Match 'target=vi://administrator%40vsphere\.local:VcPw1234%21@vcenter\.example\.test/'
        $script:LaunchLog.Count | Should -Be 1
        $script:LaunchLog[0] | Should -Match "^start file=pwsh ini=$([regex]::Escape($job.LaunchIni)) script=$([regex]::Escape((Join-Path $script:Pkg 'uagdeploy.ps1'))) root=True cwd=$([regex]::Escape($script:Pkg)) args=7$"
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty -Because "$v is cleared in the same finally" }
        Remove-Item -LiteralPath $job.LaunchIni -Force
        # -OvfToolPrompts: no launch copy, the operator's INI itself.
        $script:LaunchLog.Clear()
        $job2 = Start-UagChildWindow -Plan $plan -Context (New-LaunchCtx $run @{ OvfToolPrompts = $true }) -WindowTitle 'w'
        $job2.LaunchIni | Should -BeNullOrEmpty
        @(Get-ChildItem $run -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        $script:LaunchLog[0] | Should -Match "ini=$([regex]::Escape($plan.Path)) "
        # The launch throws: the copy is deleted on the way out and the error reaches the caller.
        $script:LaunchLog.Clear(); $script:LaunchThrows = $true
        { Start-UagChildWindow -Plan $plan -Context (New-LaunchCtx $run @{}) -WindowTitle 'w' } | Should -Throw '*the window could not open*'
        @(Get-ChildItem $run -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty }
        $script:LaunchThrows = $false
    }
    It 'Receive-UagChildJob deletes the launch copy, takes the minutes from the exit time and the verdict from the transcript; the timeout helpers read the age' {
        $row = New-Row @{}; $run = New-LaunchRun @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $t = Join-Path $dir 'UAG1.transcript.txt'; [IO.File]::WriteAllText($t, "FAKE uagdeploy`nUAG virtual appliance UAG1 deployed successfully`n")
        $li = Join-Path $dir 'UAG1.launch.ini'; [IO.File]::WriteAllText($li, "target=vi://u:VcPw1234%21@vc/`n")
        $started = Get-Date
        $proc = [pscustomobject]@{ Id = 4120; Handle = [IntPtr]1; ExitCode = 0; ExitTime = $started.AddMinutes(3); HasExited = $true }
        $job = [pscustomobject]@{ Plan = $plan; Proc = $proc; Transcript = $t; SafeVm = 'UAG1'; Dir = $dir; Started = $started; TimedOut = $false; LaunchIni = $li }
        $rec = Receive-UagChildJob -Job $job -Context (New-LaunchCtx $run @{})
        $rec.Ok | Should -BeTrue; $rec.ExitCode | Should -Be 0; $rec.TimedOut | Should -BeFalse; $rec.Minutes | Should -Be 3 -Because 'ExitTime minus Started, not now'
        $rec.Transcript | Should -Be $t; $rec.Plan.Name | Should -Be 'UAG1'
        Test-Path $li | Should -BeFalse; $job.LaunchIni | Should -BeNullOrEmpty
        $proc.ExitCode = 1
        $rec2 = Receive-UagChildJob -Job $job -Context (New-LaunchCtx $run @{})
        $rec2.Ok | Should -BeFalse; $rec2.Why | Should -Be 'exit code 1'; $rec2.ExitCode | Should -Be 1
        $old = [pscustomobject]@{ Plan = $plan; Proc = $proc; Transcript = $t; SafeVm = 'UAG1'; Dir = $dir; Started = (Get-Date).AddMinutes(-10); TimedOut = $false; LaunchIni = $null }
        Test-UagChildTimedOut -Job $old -TimeoutMinutes 5 | Should -BeTrue
        Test-UagChildTimedOut -Job $old -TimeoutMinutes 120 | Should -BeFalse
        $tr = Get-UagChildTimedOutRecord -Job $old -TimeoutMinutes 5
        $tr.Ok | Should -BeFalse; $tr.TimedOut | Should -BeTrue; $tr.ExitCode | Should -BeNullOrEmpty; $tr.Why | Should -Be 'still running after 5 min (pid 4120); left running'; $tr.Minutes | Should -BeGreaterOrEqual 10
    }
    It 'Complete-UagChildJobs clears the environment, judges a timed-out child whose process ended and names a live one for the scrubbing by hand' {
        $row = New-Row @{}; $run = New-LaunchRun @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $t = Join-Path $dir 'UAG1.transcript.txt'; [IO.File]::WriteAllText($t, "UAG virtual appliance UAG1 deployed successfully`n")
        $li = Join-Path $dir 'UAG1.launch.ini'; [IO.File]::WriteAllText($li, "target=vi://u:VcPw1234%21@vc/`n")
        $env:UAG_ROOT_PWD = 'Root1234!'
        $ended = [pscustomobject]@{ Plan = $plan; Proc = ([pscustomobject]@{ Id = 4120; ExitCode = 0; HasExited = $true }); Transcript = $t; SafeVm = 'UAG1'; Dir = $dir; Started = (Get-Date).AddMinutes(-10); TimedOut = $true; LaunchIni = $li }
        $live = [pscustomobject]@{ Plan = $plan; Proc = ([pscustomobject]@{ Id = 4121; ExitCode = $null; HasExited = $false }); Transcript = $t; SafeVm = 'UAG1'; Dir = $dir; Started = (Get-Date).AddMinutes(-10); TimedOut = $true; LaunchIni = $null }
        $text = [System.Collections.Generic.List[string]]::new()
        $notes = . { Complete-UagChildJobs -TimedOut @($ended, $live) -Context (New-LaunchCtx $run @{}) } 6>&1 |
                 ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        [Environment]::GetEnvironmentVariable('UAG_ROOT_PWD') | Should -BeNullOrEmpty
        Test-Path $li | Should -BeFalse
        @($notes).Count | Should -Be 2
        $notes[0].Exited | Should -BeTrue; $notes[0].Ok | Should -BeTrue
        $notes[0].Text | Should -Match '^Ended after the timeout: success line present \(the row keeps its timeout verdict; -Mode Verify checks the appliance\); transcript and ovftool log scrubbed'
        $notes[1].Exited | Should -BeFalse
        $notes[1].Text | Should -Match "^Still running \(pid 4121\) when the run ended; scrub $([regex]::Escape($t)) and $([regex]::Escape((Join-Path $script:Pkg 'log-UAG1.txt'))) by hand and delete "
        # The console shows the live child as a block (0.10.2 layout): the heading, what a Deploy resume
        # does (it judges no child: the scrub stays by hand), one bullet per file, each path on its own line.
        $shown = @($text)
        $shown | Should -Contain '  [warn] UAG1 (pid 4121) is still running in its own window'
        $shown | Should -Contain '    A -Resume of this run judges no child and scrubs none of these files.'
        $shown | Should -Contain '    By hand, once the window has ended:'
        $shown | Should -Contain '    - scrub of passwords  the transcript'
        $shown | Should -Contain "        $t"
        $shown | Should -Contain '    - scrub of passwords  the package log'
        $shown | Should -Contain "        $(Join-Path $script:Pkg 'log-UAG1.txt')"
        $shown | Should -Contain '    - delete              the .cfg (it holds the settings JSON with secrets)'
        @($shown | Where-Object { $_ -match 'the launch copy' }).Count | Should -Be 0 -Because 'the launch copy of a timed-out child is deleted before the warning'
    }
    It 'Complete-UagChildJobs names a child still in the running list (the loop ended early) with its launch copy and keeps the copy on disk while the pid is alive' {
        $row = New-Row @{}; $run = New-LaunchRun @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $t = Join-Path $dir 'UAG1.transcript.txt'; [IO.File]::WriteAllText($t, "FAKE uagdeploy`n")
        $li = Join-Path $dir 'UAG1.launch.ini'; [IO.File]::WriteAllText($li, "target=vi://u:VcPw1234%21@vc/`n")
        $live = [pscustomobject]@{ Plan = $plan; Proc = ([pscustomobject]@{ Id = 4122; ExitCode = $null; HasExited = $false }); Transcript = $t; SafeVm = 'UAG1'; Dir = $dir; Started = (Get-Date).AddMinutes(-2); TimedOut = $false; LaunchIni = $li }
        $text = [System.Collections.Generic.List[string]]::new()
        $notes = . { Complete-UagChildJobs -TimedOut @() -Context (New-LaunchCtx $run @{}) -Running @($live) } 6>&1 |
                 ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        @($notes).Count | Should -Be 0 -Because 'a running child has no record to extend; the resume judges its row'
        Test-Path $li | Should -BeTrue -Because 'the child may not have read its INI yet'
        # The block of the console: with a launch copy on disk a Deploy resume deletes it once the child
        # has ended (Clear-UagStaleLaunchCopy), and the copy is the last bullet, its path never wrapped.
        $shown = @($text)
        $shown | Should -Contain '  [warn] UAG1 (pid 4122) is still running in its own window'
        ($shown -join ' ') | Should -Match 'A -Resume of this run on this computer deletes the launch copy once the\s+child has ended\. It judges no child and scrubs none of these files\.'
        $shown | Should -Contain "        $t"
        $shown | Should -Contain "        $(Join-Path $script:Pkg 'log-UAG1.txt')"
        @($shown | Where-Object { $_ -match '^        .*UAG1\.cfg$' }).Count | Should -Be 1
        ($shown -join "`n") | Should -Match '    - delete              the launch copy \(it holds the vCenter password until\s+the child ends\)'
        $shown[-1] | Should -Be "        $li" -Because 'each path stands on a line of its own'
        ($text -join "`n") | Should -Not -Match 'VcPw1234'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match "deploy UAG1 still running pid=4122 when the loop ended; launch copy kept: $([regex]::Escape($li))"
    }
}

Describe 'Invoke-UagDeployWindows with the stand-in package and the real Start-Process (0.9.0; the Linux proof of the windows path)' {
    # No platform check lives in the launcher: pwsh's Start-Process on Linux hands back a System.Diagnostics.Process with
    # Handle, Id, HasExited, ExitCode and ExitTime, so the real pieces run here against tests/fixtures/fakepkg. The
    # children's console lines land in this console (no window exists off Windows); their transcripts carry them too.
    BeforeAll {
        $script:WPkg = Join-Path $script:Work 'winpkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:WPkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:WPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        [IO.File]::WriteAllText((Join-Path $script:Work 'winfleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,good-twonic.ini,Y`nuagf.example.test,UAGF,Prod,9443,fail-win.ini,Y`nuags.example.test,UAGS,Prod,9443,snmp-win.ini,Y`n")
        $good = Get-Content $script:Good -Raw
        $null = Write-Ini 'fail-win.ini' ($good.Replace('name=UAG1', 'name=UAGFAIL').Replace('192.0.2.10', '192.0.2.11').Replace('198.51.100.10', '198.51.100.11'))
        $null = Write-Ini 'snmp-win.ini' ((($good.Replace('name=UAG1', 'name=UAGSNMP').Replace('192.0.2.10', '192.0.2.12').Replace('198.51.100.10', '198.51.100.12')) -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=true") + "`n[SnmpSettings]`nversion=V1_V2C`n")
        $script:WRows = @((New-Row @{}), (New-Row @{ Name = 'UAGF'; Fqdn = 'uagf.example.test'; IniFile = 'fail-win.ini'; Line = 3 }), (New-Row @{ Name = 'UAGS'; Fqdn = 'uags.example.test'; IniFile = 'snmp-win.ini'; Line = 4 }))
        $script:WPlans = @($script:WRows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath (Join-Path $script:IniDir $_.IniFile) -DeployDir $script:WPkg -PackageRelease '26.09' })
        $script:WRun = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'winout') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'winfleet.csv') -Rows $script:WRows -Parameters @{}
        $script:WCtx = @{ RunDir = $script:WRun; DeployDir = $script:WPkg; DeployScriptPath = (Join-Path $script:WPkg 'uagdeploy.ps1'); PwshExe = [Environment]::ProcessPath; ChildTimeoutMinutes = 5
                          VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force)); RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; OvfToolPrompts = $false }
    }
    AfterAll { Remove-Item Env:UAG_FAKE_SLEEP_SECONDS -ErrorAction SilentlyContinue }
    It 'runs three stand-in children two at a time, scrubs and deletes what holds a password, and names the prompts on the launch line' {
        $env:UAG_FAKE_SLEEP_SECONDS = '2'
        $text = [System.Collections.Generic.List[string]]::new()
        $records = . { Invoke-UagDeployWindows -Plans $script:WPlans -Context $script:WCtx -ThrottleLimit 2 } 6>&1 |
                   ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        $out = $text -join "`n"
        @($records).Count | Should -Be 3
        $byName = @{}; foreach ($r in $records) { $byName[[string]$r.Plan.Name] = $r }
        $byName['UAG1'].Ok | Should -BeTrue; $byName['UAG1'].ExitCode | Should -Be 0; $byName['UAG1'].TimedOut | Should -BeFalse; $byName['UAG1'].Minutes | Should -BeGreaterOrEqual 0
        $byName['UAGS'].Ok | Should -BeTrue
        $byName['UAGF'].Ok | Should -BeFalse; $byName['UAGF'].ExitCode | Should -Be 0
        $byName['UAGF'].Why | Should -Be 'exit code 0 but no "UAG virtual appliance <name> deployed successfully" line (uagdeploy.ps1 exits 0 on its own validation errors)'
        $out | Should -Match '\[1/3\] UAG1 \(good-twonic\.ini\) started in its own window \(pid \d+\)'
        $out | Should -Match '\[2/3\] UAGFAIL \(fail-win\.ini\) started in its own window \(pid \d+\)'
        $out | Should -Match '\[3/3\]\s+UAGSNMP\s+\(snmp-win\.ini\)\s+started\s+in\s+its\s+own\s+window\s+\(pid\s+\d+\);\s+answer\s+its\s+prompts\s+there:\s+SNMP\s+v1/v2c\s+community\s+name'
        $out | Should -Match '\[OvfDeployed\] UAG1 \([\d.]+ min\)'
        $out | Should -Match '\[FAILED\] UAGFAIL: exit code 0 but no'
        $out | Should -Match '\[OvfDeployed\] UAGSNMP'
        # Which of the two real processes ends first is up to the computer (a slow first start: a Windows runner,
        # 2026-12-22), so the order is proven with stand-in processes in the next test; here the free slot alone.
        $firstVerdict = [Math]::Min($out.IndexOf('[OvfDeployed] UAG1'), $out.IndexOf('[FAILED] UAGFAIL'))
        $firstVerdict | Should -BeLessThan ($out.IndexOf('UAGSNMP (snmp-win.ini) started')) -Because 'the third child waits for a free slot'
        foreach ($pair in @(@('UAG1', 'UAG1'), @('UAGF', 'UAGFAIL'), @('UAGS', 'UAGSNMP'))) {
            $t = Join-Path (Join-Path (Join-Path $script:WRun 'deploy') $pair[0]) "$($pair[1]).transcript.txt"
            Test-Path $t | Should -BeTrue -Because "the child wrote $t"
            $tt = Get-Content $t -Raw
            $tt | Should -Match "FAKE uagdeploy: ini=\S*$($pair[1])\.launch\.ini ceipEnabled=false rootPwdLen=9 adminPwdLen=14 awTG=False"
            $tt | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*\*\*\*\*\*\*\*@vcenter\.example\.test/'
            Test-Path (Join-Path (Join-Path (Join-Path $script:WRun 'deploy') $pair[0]) "$($pair[1]).ovftool-log.txt") | Should -BeTrue -Because 'log-<name>.txt is copied and scrubbed'
        }
        $byName['UAGF'].Transcript | Should -Match 'UAGFAIL\.transcript\.txt$'
        @(Get-ChildItem $script:WRun -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        $omnissa = Get-UagOmnissaDir
        foreach ($n in 'UAG1', 'UAGFAIL', 'UAGSNMP') { Test-Path (Join-Path $omnissa "$n.cfg") | Should -BeFalse -Because 'the verdict deletes the settings JSON uagdeploy leaves behind' }
        foreach ($f in (Get-ChildItem $script:WRun -Recurse -File) + (Get-ChildItem $script:WPkg -File)) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'VcPw1234%21') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty }
        (Get-Content (Join-Path $script:WRun 'run.log') -Raw) | Should -Match 'deploy UAG1 START window pid=\d+'
        # Save-UagChildRecord on the records, as Invoke-UagDeployMode does: one state and one results row per child.
        $rows = [System.Collections.Generic.List[object]]::new()
        foreach ($r in $records) { $null = Save-UagChildRecord -Plan $r.Plan -Record $r -RunDir $script:WRun -Rows $rows }
        (Get-UagState -RunDir $script:WRun -Name 'UAG1').state | Should -Be 'deployed'
        (Get-UagState -RunDir $script:WRun -Name 'UAGS').state | Should -Be 'deployed'
        $sf = Get-UagState -RunDir $script:WRun -Name 'UAGF'
        $sf.state | Should -Be 'failed'; $sf.steps.deploy.detail | Should -Match '^exit code 0 but no "UAG virtual appliance <name> deployed successfully" line \(uagdeploy\.ps1 exits 0 on its own validation errors\)\. Transcript: '
        @($rows | ForEach-Object { "$($_.Name):$($_.Result)" } | Sort-Object) | Should -Be @('UAG1:ok', 'UAGF:failed', 'UAGS:ok')
    }
    It 'collects the children which have ended by the same look in launch order, and one which ended earlier first (<Case>)' -TestCases @(
        @{ Case = 'both by the first look'; EndsAt = @{ UAG1 = 1; UAGFAIL = 1; UAGSNMP = 2 }; Expected = @('start UAG1', 'start UAGFAIL', 'end UAG1', 'end UAGFAIL', 'start UAGSNMP', 'end UAGSNMP') }
        @{ Case = 'the second one look before the first'; EndsAt = @{ UAG1 = 2; UAGFAIL = 1; UAGSNMP = 3 }; Expected = @('start UAG1', 'start UAGFAIL', 'end UAGFAIL', 'start UAGSNMP', 'end UAG1', 'end UAGSNMP') }
        @{ Case = 'the first one look before the second'; EndsAt = @{ UAG1 = 1; UAGFAIL = 2; UAGSNMP = 3 }; Expected = @('start UAG1', 'start UAGFAIL', 'end UAG1', 'start UAGSNMP', 'end UAGFAIL', 'end UAGSNMP') }
    ) {
        # The clock of the loop is the count of its own waits; a stand-in process has ended from the look its case names on.
        $script:Looks = 0; $script:Seen = [System.Collections.Generic.List[string]]::new(); $script:EndsAt = $EndsAt
        function Start-Sleep { param([int]$Seconds) $null = $Seconds; $script:Looks++; if ($script:Looks -gt 20) { throw 'the loop did not end' } }
        function Start-UagChildWindow {
            param($Plan, $Context, $WindowTitle)
            $null = $Context, $WindowTitle
            $script:Seen.Add("start $($Plan.VmName)")
            $proc = [pscustomobject]@{ Id = 4200; ExitCode = 0; At = [int]$script:EndsAt[[string]$Plan.VmName] }
            $proc | Add-Member -MemberType ScriptProperty -Name HasExited -Value { $script:Looks -ge $this.At }
            return [pscustomobject]@{ Plan = $Plan; Proc = $proc; Transcript = ''; SafeVm = [string]$Plan.VmName; Dir = ''; Started = (Get-Date); TimedOut = $false; LaunchIni = $null }
        }
        function Receive-UagChildJob {
            param($Job, $Context)
            $null = $Context
            $script:Seen.Add("end $($Job.Plan.VmName)")
            return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 0; TimedOut = $false; ExitCode = 0 }
        }
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work ('order-' + [guid]::NewGuid().ToString('n'))) -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'winfleet.csv') -Rows $script:WRows -Parameters @{}
        $ctx = @{ RunDir = $run; DeployDir = $script:WPkg; ChildTimeoutMinutes = 5 }
        $records = @(Invoke-UagDeployWindows -Plans $script:WPlans -Context $ctx -ThrottleLimit 2 6>$null)
        $records.Count | Should -Be 3
        @($script:Seen) | Should -Be $Expected
    }
}

Describe 'The prepared INI (0.10.0)' {
    BeforeAll {
        # The vCenter of these tests: one session per login, the placement of the
        # reference VM as the test sets it, the inventory lists of the questions.
        $script:OvaLeaf = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        $script:PVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        $script:Placement = $null
        $script:VcCalls = [System.Collections.Generic.List[string]]::new()
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) $script:VcCalls.Add("login $VcHost $Port"); if ($VcHost -like 'bad*') { throw 'HTTP 401: nope' }; return 'tok-prep' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) $script:VcCalls.Add("logout $VcHost") }
        function Get-UagVmPlacement { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId) $script:VcCalls.Add("placement $VmName id=$VmId"); return $script:Placement }
        function Get-UagVCenterList {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$Kind, [string]$DatacenterId, [string]$ClusterId)
            $script:VcCalls.Add("list $Kind dc=$DatacenterId cl=$ClusterId")
            switch ($Kind) {
                'datacenter' { return @([pscustomobject]@{ Kind = 'datacenter'; Id = 'datacenter-2'; Name = 'DC 1' }) }
                'cluster'    { return @([pscustomobject]@{ Kind = 'cluster'; Id = 'domain-c8'; Name = 'C1'; DrsEnabled = $true; HaEnabled = $true }, [pscustomobject]@{ Kind = 'cluster'; Id = 'domain-c9'; Name = 'C2'; DrsEnabled = $false; HaEnabled = $false }) }
                'host'       { return @([pscustomobject]@{ Kind = 'host'; Id = 'host-10'; Name = 'esx1.example.test'; ConnectionState = 'CONNECTED'; PowerState = 'POWERED_ON' }, [pscustomobject]@{ Kind = 'host'; Id = 'host-11'; Name = 'esx2.example.test'; ConnectionState = 'CONNECTED'; PowerState = 'POWERED_ON' }) }
                'datastore'  { return @([pscustomobject]@{ Kind = 'datastore'; Id = 'datastore-1'; Name = 'DS1'; Type = 'VMFS'; FreeSpaceGB = 100.5; CapacityGB = 200 }, [pscustomobject]@{ Kind = 'datastore'; Id = 'datastore-2'; Name = 'DS2'; Type = 'VSAN'; FreeSpaceGB = $null; CapacityGB = $null }) }
                'network'    { return @([pscustomobject]@{ Kind = 'network'; Id = 'network-1'; Name = 'DMZ-Internet'; Type = 'STANDARD_PORTGROUP' }, [pscustomobject]@{ Kind = 'network'; Id = 'network-2'; Name = 'DMZ-Mgmt'; Type = 'DISTRIBUTED_PORTGROUP' }) }
            }
        }
        # 0.11.3: the VM folders of the numbered lists. The vCenter of these tests names no VM folder,
        # so the lists ask for none here (tests/UAD.Fix0113.Tests.ps1 has the folder); without this
        # stand-in the real reader would run and reach for a network.
        function Get-UagVcVmFolderList { param([string]$VcHost, [int]$Port, [string]$Token, [string]$DatacenterId, [int]$Limit) return [pscustomobject]@{ RootId = ''; Folders = @(); Truncated = $false } }
        function Test-UiInteractive { return $false }
        # The keyboard of the guided questions: scripted answers; an empty queue is the end of the input.
        $script:PAnswers = [System.Collections.Generic.Queue[string]]::new()
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString) $script:Asked.Add($Prompt); $script:UiInputEnded = $false; if ($script:PAnswers.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:PAnswers.Dequeue() }
        function Set-PAnswers([string[]]$A) { $script:PAnswers.Clear(); $script:Asked.Clear(); foreach ($x in $A) { $script:PAnswers.Enqueue($x) } }
        function New-PRow([hashtable]$Over) {
            $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
            foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
            return $r
        }
        function Write-PIni([string]$Name, [string]$Text) { $p = Join-Path $script:Work $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
        function New-Placement([hashtable]$Over) {
            $p = [ordered]@{ Found = $true; VmId = 'vm-12'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; DatacenterId = 'datacenter-2'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                             HostName = 'esx1.example.test'; HostId = 'host-10'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = 'Backend' }; Candidates = @(); Notes = @() }
            foreach ($k in $Over.Keys) { $p[$k] = $Over[$k] }
            return [pscustomobject]$p
        }
        function New-PCtx([hashtable]$Over) {
            $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:PVcCred; VCenter = 'vc.example.test' }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Get-PreparedTempDirs { return @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'uag-prepared-*' -Directory -ErrorAction SilentlyContinue | ForEach-Object Name) }
        # An INI of the administrator lacking target, ds and both networks of its option (a ' #' in a value on line 14 for the lint).
        $script:Bare = "# a bare INI`n[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ndeploymentOption=twonic`nip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nsshEnabled=true`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test #x`n"
        $script:Intel = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ntarget=vi://u@vc.example.test/DC1/host/C1`nds=DS1`ndeploymentOption=onenic`nnetInternet=N1`nip0=192.0.2.10`nnetmask0=255.255.255.0`n`n[WorkspaceOneIntelligenceDataSettings]`nname=intel1`nenabled=true`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        $script:CredFile = Join-Path $script:Work 'intel-creds.json'
        [IO.File]::WriteAllText($script:CredFile, '{}')
    }
    Context 'nothing to prepare, and -OvaPath' {
        It 'leaves a complete INI alone and calls no vCenter' {
            $script:VcCalls.Clear()
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $script:Good -Context (New-PCtx @{}) 6>$null
            $p.Changed | Should -BeFalse; $p.Reused | Should -BeFalse
            $p.Text | Should -BeExactly ([IO.File]::ReadAllText($script:Good))
            @($script:VcCalls) | Should -BeNullOrEmpty
            @($p.Errors) | Should -BeNullOrEmpty; @($p.Warnings) | Should -BeNullOrEmpty
            # The plan of such a row is the plan of 0.9.0: the administrator's INI is what the child reads.
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'good-twonic.ini' }) -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $plan.AllErrors | Should -BeNullOrEmpty; $plan.PreparedPath | Should -Be ''
            Get-UagPlanIniPath -Plan $plan | Should -Be $script:Good
            @(Get-UagPreparedLines -Plans @($plan)) | Should -BeNullOrEmpty
        }
        It '-OvaPath replaces source and the plan names the INI''s own; every other byte stays and the INI is not written' {
            $ova = Join-Path $script:Pkg $script:OvaLeaf
            $before = [IO.File]::ReadAllText($script:Good)
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $script:Good -Context (New-PCtx @{ OvaPath = $ova }) 6>$null
            $p.Changed | Should -BeTrue
            @($p.Fills).Count | Should -Be 1
            $p.Fills[0].Key | Should -Be 'source'; $p.Fills[0].Action | Should -Be 'replaced'; $p.Fills[0].Value | Should -Be $ova
            $p.Fills[0].Origin | Should -Be "-OvaPath, in place of the INI's own source './$($script:OvaLeaf)'"
            $p.Text | Should -BeExactly $before.Replace("source=./$($script:OvaLeaf)", "source=$ova")
            [IO.File]::ReadAllText($script:Good) | Should -BeExactly $before -Because 'the administrator''s INI is never written'
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'good-twonic.ini' }) -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            # 0.11.5: the block groups the key under its source and names the INI's own value behind it.
            $shownOva = @(Get-UagPreparedLines -Plans @($plan))
            $shownOva | Should -Contain '    From -OvaPath:'
            $at = [array]::IndexOf($shownOva, '    From -OvaPath:')
            $shownOva[$at + 1] | Should -BeExactly "      source  $ova"
            $shownOva[$at + 2] | Should -BeExactly "              (the INI says ./$($script:OvaLeaf))"
            # A row without a source gets the plain origin.
            # 0.11.20: the line end of the fixture as checked out (CRLF on Windows).
            $noSrc = Write-PIni 'nosrc.ini' ($before -replace ('(?m)^source=\./' + [regex]::Escape($script:OvaLeaf) + '\r?\n'), '')
            $p0 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $noSrc -Context (New-PCtx @{ OvaPath = $ova }) 6>$null
            $p0.Fills[0].Origin | Should -Be '-OvaPath'; $p0.Fills[0].Action | Should -Be 'inserted'
        }
        It 'takes an http(s) URL as the source: the dry run warns, OVF Tool reads it in the child' {
            $p2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $script:Good -Context (New-PCtx @{ OvaPath = 'https://dl.example.test/ova/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova' }) 6>$null
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'good-twonic.ini' }) -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p2
            $plan.AllErrors | Should -BeNullOrEmpty
            ($plan.AllWarnings -join "`n") | Should -Match '\[General\] source is a URL \(https://dl\.example\.test/'
            $plan.Source | Should -Match '^https://'
        }
        It 'a password inside the INI''s own source URL reaches no plan line, no state file and no run log when -OvaPath replaces it' {
            $ova = Join-Path $script:Pkg $script:OvaLeaf
            $src = Write-PIni 'urlpw.ini' ([IO.File]::ReadAllText($script:Good).Replace("source=./$($script:OvaLeaf)", 'source=https://dluser:IniUrlPw55@files.example.test/euc-unified-access-gateway-26.06.0.0-1_OVF10.ova'))
            $row = New-PRow @{ IniFile = 'urlpw.ini' }
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext (New-PCtx @{ OvaPath = $ova }) 6>$null
            @($plan.AllErrors) | Should -BeNullOrEmpty -Because 'the prepared INI holds the new source only'
            $plan.Prepared.Changed | Should -BeTrue
            $plan.Prepared.Fills[0].Origin | Should -Be "-OvaPath, in place of the INI's own source 'https://***@files.example.test/euc-unified-access-gateway-26.06.0.0-1_OVF10.ova'"
            $plan.Prepared.Fills[0].Previous | Should -Be 'https://***@files.example.test/euc-unified-access-gateway-26.06.0.0-1_OVF10.ova'
            $shown = @(Get-UagPreparedLines -Plans @($plan)) + @($plan.AllWarnings) + @($plan.AllErrors)
            ($shown -join "`n") | Should -Not -Match 'IniUrlPw55|dluser'
            $run = Join-Path $script:Work 'run-urlpw'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $written = Save-UagPreparedIni -Plan $plan -RunDir $run
            [IO.File]::ReadAllText($written) | Should -Match ('(?m)^source=' + [regex]::Escape($ova) + '\r?$')
            foreach ($f in (Get-ChildItem $run -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'IniUrlPw55' -SimpleMatch -Quiet) | Should -BeFalse -Because "the password of the replaced URL must not be in $($f.FullName)" }
            (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match ([regex]::Escape("prepare UAG1 source: -OvaPath, in place of the INI's own source 'https://***@files.example.test/"))
            ((Get-Content (Join-Path $run 'state' 'UAG1.json') -Raw | ConvertFrom-Json).prepared.fills[0].previous) | Should -Be 'https://***@files.example.test/euc-unified-access-gateway-26.06.0.0-1_OVF10.ova'
            # The password is registered, so a line it reaches by another way (the transcript of the child) is masked too.
            (Protect-Text 'ovftool: opening https://dluser:IniUrlPw55@files.example.test/x.ova') | Should -Not -Match 'IniUrlPw55'
        }
        It 'an INI deployed as it is with such a source: the lint warns with the value hidden and the URL warning shows no user and no password' {
            $src = Write-PIni 'urlpw2.ini' ([IO.File]::ReadAllText($script:Good).Replace("source=./$($script:OvaLeaf)", 'source=https://dluser:IniUrlPw66@files.example.test/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova'))
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'urlpw2.ini' }) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext (New-PCtx @{}) 6>$null
            @($plan.AllErrors) | Should -BeNullOrEmpty
            $plan.Prepared.Changed | Should -BeFalse
            $w = $plan.AllWarnings -join "`n"
            $w | Should -Match 'line \d+: \[General\] source is a URL with a user name or a password before its host \(hidden\), a secret at rest in a plain file'
            $w | Should -Match ([regex]::Escape('[General] source is a URL (https://***@files.example.test/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova): OVF Tool reads the OVA from it inside the child'))
            $w | Should -Not -Match 'IniUrlPw66|dluser'
            $plan.Source | Should -Be 'https://dluser:IniUrlPw66@files.example.test/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova' -Because 'the plan keeps the value OVF Tool is handed; only the lines and the records hide it'
            (Protect-Text 'IniUrlPw66') | Should -Be '********' -Because 'the lint registered the password'
        }
        It 'Hide-UagUrlUserInfo and Test-UagUrlUserInfo: the user information of a locator, wherever it stands in a text' {
            Hide-UagUrlUserInfo 'https://u:p@h.example.test/a.ova' | Should -Be 'https://***@h.example.test/a.ova'
            Hide-UagUrlUserInfo "did not accept https://u:p%40x@h.example.test:8443/a.ova (and vi://adm%40vsphere.local:pw@vc.example.test/DC)" | Should -Be 'did not accept https://***@h.example.test:8443/a.ova (and vi://***@vc.example.test/DC)'
            Hide-UagUrlUserInfo 'https://h.example.test/path/file@2x.ova' | Should -Be 'https://h.example.test/path/file@2x.ova' -Because 'an @ behind the first slash is no user information'
            Hide-UagUrlUserInfo './local.ova' | Should -Be './local.ova'; Hide-UagUrlUserInfo '' | Should -Be ''
            Test-UagUrlUserInfo -Text 'https://u:p@h.example.test/a.ova' | Should -BeTrue
            Test-UagUrlUserInfo -Text " 'vi://adm@vc.example.test/DC' " | Should -BeTrue
            Test-UagUrlUserInfo -Text 'https://h.example.test/a@b.ova' | Should -BeFalse
            Test-UagUrlUserInfo -Text 'C:\ova\a.ova' | Should -BeFalse
        }
        It 'keeps a byte order mark and the CR LF line ends of the source: one line differs' {
            $src = Join-Path $script:IniDir 'bom-crlf.ini'
            $bytes = [IO.File]::ReadAllBytes($src)
            $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF) -Because 'the fixture starts with a byte order mark'
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ OvaPath = 'https://dl.example.test/a.ova' }) 6>$null
            $p.Changed | Should -BeTrue
            $out = [Text.UTF8Encoding]::new($false).GetBytes($p.Text)
            $out[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
            $inLines = @([Text.Encoding]::UTF8.GetString($bytes) -split "(?<=\n)"); $outLines = @([Text.Encoding]::UTF8.GetString($out) -split "(?<=\n)")
            $outLines.Count | Should -BeIn @($inLines.Count, ($inLines.Count + 1))
            $changed = @($outLines | Where-Object { $_ -cnotin $inLines })
            $changed.Count | Should -Be 1 -Because 'one line changed or was added'
            $changed[0] | Should -Match '^source=https://dl\.example\.test/a\.ova\r\n$'
        }
        It 'refuses to copy an INI which is not UTF-8 text, naming the line; the lint warns about the replacement character either way' {
            # Windows-1252: 0xFC is u-umlaut. A comment on line 1 and a port group on line 4.
            $bytes = [Text.Encoding]::ASCII.GetBytes("# B`0ro`n[General]`nname=UAG1NEW`nnetInternet=DMZ-M`0nchen`nsource=./$($script:OvaLeaf)`ntarget=vi://u@vc.example.test/DC1/host/C1`nds=DS1`ndeploymentOption=onenic`nip0=192.0.2.10`nnetmask0=255.255.255.0`n")
            for ($i = 0; $i -lt $bytes.Length; $i++) { if ($bytes[$i] -eq 0) { $bytes[$i] = 0xFC } }
            $src = Join-Path $script:Work 'cp1252.ini'; [IO.File]::WriteAllBytes($src, $bytes)
            Get-UagIniEncodingProblem -Path $src | Should -Be 'line 1 holds a byte which is no UTF-8 text'
            Get-UagIniEncodingProblem -Path $script:Good | Should -Be ''
            Get-UagIniEncodingProblem -Path (Join-Path $script:IniDir 'bom-crlf.ini') | Should -Be ''
            $ova = Join-Path $script:Pkg $script:OvaLeaf
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ OvaPath = $ova }) 6>$null
            ($p.Errors -join "`n") | Should -Match 'the INI is not UTF-8 text \(line 1 holds a byte which is no UTF-8 text; saved in another encoding, such as Windows-1252\?\) and the preparation changes the INI \(source\)'
            ($p.Errors -join "`n") | Should -Match 'Save the INI as UTF-8, or write the keys the preparation sets into the INI by hand'
            # Nothing to change: the INI is deployed as it is, and the lint says which line the module will misread.
            $p0 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $p0.Changed | Should -BeFalse; @($p0.Errors) | Should -BeNullOrEmpty
            $lint = Get-UagIniLint -Path $src
            ($lint.Warnings -join "`n") | Should -Match '^line 4 holds the replacement character U\+FFFD: the file is not UTF-8 text there'
            ($lint.Warnings -join "`n") | Should -Not -Match 'line 1 holds the replacement' -Because 'a comment line is not read by the module'
            ((Get-UagIniLint -Path $script:Good).Warnings -join "`n") | Should -Not -Match 'U\+FFFD'
        }
    }
    Context 'placement discovery with no console' {
        It 'fills target, ds and the network keys of the deploymentOption from the VM being replaced, each fill with its origin' {
            $script:VcCalls.Clear(); $script:Placement = New-Placement @{}
            $src = Write-PIni 'bare.ini' $script:Bare
            $ctx = New-PCtx @{}
            $tempBefore = @(Get-PreparedTempDirs)
            $p = Get-UagPreparedIni -Row (New-PRow @{ IniFile = 'bare.ini' }) -IniPath $src -Context $ctx 6>$null
            @($p.Errors) | Should -BeNullOrEmpty
            $f = @{}; foreach ($x in $p.Fills) { $f[$x.Key] = $x }
            @($f.Keys | Sort-Object) | Should -Be @('ds', 'netInternet', 'netManagementNetwork', 'target')
            $f['target'].Value | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/DC%201/host/C1'
            $f['target'].Origin | Should -Be "discovered from VM 'UAG1' (datacenter DC 1, cluster C1)"
            $f['ds'].Value | Should -Be 'DS1'; $f['ds'].Origin | Should -Be "discovered from VM 'UAG1' (datastore DS1)"
            $f['netInternet'].Origin | Should -Be "discovered from VM 'UAG1' (Internet (NIC 1), port group DMZ-Internet)"
            $f['netManagementNetwork'].Value | Should -Be 'DMZ-Mgmt'
            ($p.Notes -join "`n") | Should -Match "the datacenter 'DC 1' is taken at the top level of vCenter; -DatacenterFolder" -Because 'with no console and no parameter the top level is assumed and said'
            $p.Text | Should -Not -Match 'VcPw1234' -Because 'a built target holds no password'
            $p.Text | Should -Not -Match 'netBackendNetwork' -Because 'a twonic INI gets no third network, whatever the reference VM has'
            @($script:VcCalls) | Should -Be @('login vc.example.test 443', 'placement UAG1 id=')
            # A second row uses the same session; the dispatch logs it out once after the last row.
            $null = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2'; IniFile = 'bare.ini' }) -IniPath $src -Context $ctx 6>$null
            @($script:VcCalls | Where-Object { $_ -like 'login*' }).Count | Should -Be 1
            Close-UagPreparationSessions -Context $ctx
            @($script:VcCalls | Where-Object { $_ -like 'logout*' }).Count | Should -Be 1
            # The plan reads the prepared text; the path of the plan stays the administrator's INI.
            $plan = Get-UagDeployPlan -Row (New-PRow @{ IniFile = 'bare.ini' }) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $plan.AllErrors | Should -BeNullOrEmpty
            $plan.Path | Should -Be $src; $plan.SourcePath | Should -Be $src; $plan.PreparedPath | Should -Be ''
            $plan.TargetInfo.HostName | Should -Be 'vc.example.test'
            $plan.Ini['General']['ds'] | Should -Be 'DS1'
            ($plan.AllWarnings -join "`n") | Should -Match "line 14: \[Horizon\] proxyDestinationUrl contains ' #'" -Because 'line numbers stay the lines of the administrator''s INI'
            @(Get-PreparedTempDirs | Where-Object { $_ -notin $tempBefore }).Count | Should -Be 0 -Because 'the temporary file of the lint is deleted'
            $lines = @(Get-UagPreparedLines -Plans @($plan))
            $lines[0] | Should -BeExactly '  Prepared INI for UAG1: 4 keys set'
            $lines[1] | Should -BeExactly '    (bare.ini is the source; it is not written)'
            $lines[3] | Should -BeExactly '    From VM UAG1 (DC 1, C1, DRS on):' -Because 'the datacenter and the cluster of the target, said once for the group'
            $lines[4] | Should -BeExactly '      target                vi://administrator%40vsphere.local@vc.example.test/DC%201/host/C1'
            $lines[5] | Should -BeExactly '      ds                    DS1'
            $lines[6] | Should -BeExactly '      netInternet           DMZ-Internet (NIC 1)'
            $lines[7] | Should -BeExactly '      netManagementNetwork  DMZ-Mgmt (NIC 2)'
            $lines[8] | Should -BeExactly '    Notes:'
            $lines[9] | Should -Match "^      - target: the datacenter 'DC 1' is taken at the top level of vCenter;"
            [IO.File]::ReadAllText($src) | Should -BeExactly $script:Bare
        }
        It 'reads the VM named in the VmName column, else the row Name' {
            $script:VcCalls.Clear(); $script:Placement = New-Placement @{ VmName = 'uag1-2606' }
            $src = Write-PIni 'bare-vm.ini' $script:Bare
            $p = Get-UagPreparedIni -Row (New-PRow @{ VmName = 'uag1-2606' }) -IniPath $src -Context (New-PCtx @{}) 6>$null
            @($script:VcCalls) | Should -Contain 'placement uag1-2606 id='
            @($p.Fills | Where-Object { $_.Key -eq 'ds' })[0].Origin | Should -Be "discovered from VM 'uag1-2606' (datastore DS1)"
        }
        It 'appends the ESXi host when DRS is off, takes -DatacenterFolder, and reads the vCenter from the target of the INI; a key present is never changed' {
            $script:Placement = New-Placement @{ DrsEnabled = $false }
            $src = Write-PIni 'bare2.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://svc%40vsphere.local@vc9.example.test:8443/DC0/host/C0`n"))
            $script:VcCalls.Clear()
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ VCenter = '' }) 6>$null
            @($p.Fills | ForEach-Object { $_.Key } | Sort-Object) | Should -Be @('ds', 'netInternet', 'netManagementNetwork') -Because 'target is present: it stays as the administrator wrote it'
            $p.Text | Should -Match 'target=vi://svc%40vsphere\.local@vc9\.example\.test:8443/DC0/host/C0\n'
            $script:VcCalls[0] | Should -Be 'login vc9.example.test 8443'
            $src2 = Write-PIni 'bare3.ini' $script:Bare
            $p2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src2 -Context (New-PCtx @{ DatacenterFolder = '/Prod/Site A/' }) 6>$null
            $t = @($p2.Fills | Where-Object { $_.Key -eq 'target' })[0]
            $t.Value | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/Prod/Site%20A/DC%201/host/C1/esx1.example.test'
            $t.Origin | Should -Be "discovered from VM 'UAG1' (folder Prod/Site A, datacenter DC 1, cluster C1, host esx1.example.test since DRS is off)"
            ($p2.Notes -join "`n") | Should -Not -Match 'top level'
            # Keys present and not empty are left alone, one by one.
            $src3 = Write-PIni 'bare5.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`nds=MyOwnDS`nnetInternet=MyOwnNet`n"))
            $script:Placement = New-Placement @{}
            $p3 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src3 -Context (New-PCtx @{}) 6>$null
            @($p3.Fills | ForEach-Object { $_.Key } | Sort-Object) | Should -Be @('netManagementNetwork', 'target')
            $p3.Text | Should -Match 'ds=MyOwnDS\n'; $p3.Text | Should -Match 'netInternet=MyOwnNet\n'
        }
        It 'a network key not discovered is an error for an in-place row and a warning otherwise (0.10.1)' {
            $src = Write-PIni 'bare-net.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://u@vc.example.test/DC1/host/C1`nds=DS1`n"))
            $script:Placement = New-Placement @{ Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = ''; netBackendNetwork = '' } }
            $side = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            @($side.Fills | ForEach-Object Key) | Should -Be @('netInternet')
            @($side.Errors) | Should -BeNullOrEmpty
            ($side.Warnings -join "`n") | Should -Match '\[General\] netManagementNetwork not discovered for the new UAG1NEW' -Because 'side by side the old appliance keeps serving: a warning'
            $script:Placement = New-Placement @{ Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = ''; netBackendNetwork = '' } }
            $inPlace = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ InPlace = $true }) 6>$null
            ($inPlace.Errors -join "`n") | Should -Match '\[General\] netManagementNetwork not discovered for the new UAG1NEW.*in place the old appliance would be shut down first'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $inPlace
            ($plan.AllErrors -join "`n") | Should -Match 'netManagementNetwork not discovered' -Because 'the preparation errors join the plan, so the dry run refuses the row'
            $noVc = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ InPlace = $true; NoVCenterCheck = $true }) 6>$null
            ($noVc.Errors -join "`n") | Should -Match '-NoVCenterCheck: no vCenter call is made' -Because 'a discovery which cannot run leaves the network keys unset: an error in place too'
            # In place the missing network key is an error also with the discovery off; side by side it stays as the INI has it.
            $noDisc = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ InPlace = $true; NoPlacementDiscovery = $true }) 6>$null
            ($noDisc.Errors -join "`n") | Should -Match '-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled \(\[General\] netInternet, netManagementNetwork unset\); in place the old appliance would be shut down first'
            $noDiscSide = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoPlacementDiscovery = $true }) 6>$null
            @($noDiscSide.Errors) | Should -BeNullOrEmpty -Because 'side by side -NoPlacementDiscovery restores 0.9.0, which deployed such an INI'
        }
        It 'leaves the keys missing with -NoPlacementDiscovery, -NoVCenterCheck, no VM to copy from, a refused login or no credential: the errors of 0.9.0 follow' {
            $src = Write-PIni 'bare4.ini' $script:Bare
            $script:Placement = New-Placement @{}
            $script:VcCalls.Clear()
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoPlacementDiscovery = $true }) 6>$null
            $p.Changed | Should -BeFalse; @($script:VcCalls) | Should -BeNullOrEmpty; @($p.Warnings) | Should -BeNullOrEmpty
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            ($plan.AllErrors -join "`n") | Should -Match '\[General\] target is missing[\s\S]*\[General\] ds is missing' -Because 'a missing key is an error, as in 0.9.0'
            $p2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoVCenterCheck = $true }) 6>$null
            $p2.Changed | Should -BeFalse; ($p2.Warnings -join "`n") | Should -Match '-NoVCenterCheck: no vCenter call is made'
            @($script:VcCalls) | Should -BeNullOrEmpty
            $script:Placement = [pscustomobject]@{ Found = $false; VmId = ''; VmName = 'UAG1'; PowerState = ''; Datacenter = ''; DatacenterId = ''; Cluster = ''; ClusterId = ''; DrsEnabled = $null; HostName = ''; HostId = ''; Datastore = ''
                                                   Networks = [ordered]@{ netInternet = ''; netManagementNetwork = ''; netBackendNetwork = '' }; Candidates = @(); Notes = @("no VM named 'UAG1' in vCenter vc.example.test (or the vCenter account cannot see it)") }
            $p3 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $p3.Changed | Should -BeFalse
            ($p3.Warnings -join "`n") | Should -Match "\[General\] target, ds, netInternet, netManagementNetwork not discovered for the new UAG1NEW: no VM named 'UAG1' in vCenter"
            ($( (Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p3).AllErrors) -join "`n") | Should -Match '\[General\] target is missing'
            $ctx = New-PCtx @{ VCenter = 'bad.example.test' }
            $script:VcCalls.Clear()
            $p4 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context $ctx 6>$null
            ($p4.Warnings -join "`n") | Should -Match 'the vCenter API login at bad\.example\.test:443 failed \(HTTP 401: nope\)'
            $null = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath $src -Context $ctx 6>$null
            @($script:VcCalls | Where-Object { $_ -like 'login*' }).Count | Should -Be 1 -Because 'a refused login is never tried again for a later row'
            $p5 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ VCenter = 'not a host' }) 6>$null
            ($p5.Errors -join "`n") | Should -Match "'not a host' is not a vCenter host name or host:port"
            # A value with a user name or a password is refused and never repeated; so is one which may be a 'user:password'.
            foreach ($bad in 'vi://administrator%40vsphere.local:VcSecret77@vc.example.test/DC1', 'adm:VcSecret77@vc.example.test', 'adm:VcSecret77') {
                $script:VcCalls.Clear()
                $pb = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ VCenter = $bad }) 6>$null
                @($pb.Errors).Count | Should -Be 1 -Because $bad
                ($pb.Errors -join "`n") | Should -Match 'the placement is not discovered'
                ((@($pb.Errors) + @($pb.Warnings) + @($pb.Notes)) -join "`n") | Should -Not -Match 'VcSecret77|adm' -Because 'the value is not repeated'
                @($script:VcCalls) | Should -BeNullOrEmpty -Because 'no login is sent for such a value'
            }
            $p6 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ VcCred = $null }) 6>$null
            ($p6.Warnings -join "`n") | Should -Match 'no vCenter credential \(pass -VCenterCredential\)'
            $p7 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ VCenter = '' }) 6>$null
            ($p7.Warnings -join "`n") | Should -Match 'the INI names no vCenter in target and -VCenter was not given; the placement is not discovered'
        }
        It 'a login refused during the preparation is not sent a second time by the VM-name lookup: one failed login per run' {
            # Only the network keys are missing, so the dry run has no error and goes on to the lookup of the VM names.
            $src = Write-PIni 'net-only.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://u@bad.example.test/DC0/host/C0`nds=DS9`n"))
            $ctx = New-PCtx @{ VCenter = '' }
            $script:VcCalls.Clear()
            $row = New-PRow @{ IniFile = 'net-only.ini' }
            $p = Get-UagPreparedIni -Row $row -IniPath $src -Context $ctx 6>$null
            $p.Changed | Should -BeFalse
            ((@($p.Warnings) + @($p.Notes)) -join "`n") | Should -Match 'the vCenter API login at bad\.example\.test:443 failed \(HTTP 401: nope\)'
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $plan.AllErrors | Should -BeNullOrEmpty -Because 'the stock script requires no network key'
            Close-UagPreparationSessions -Context $ctx
            { Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:PVcCred -PrepareContext $ctx } | Should -Throw 'vCenter API login at bad.example.test:443 failed: HTTP 401: nope (seen by the placement discovery; not tried a second time).*'
            @($script:VcCalls | Where-Object { $_ -like 'login*' }) | Should -Be @('login bad.example.test 443') -Because 'every failed login counts against the account'
            # Without the record of the preparation the lookup logs in itself (and reports its own failure).
            { Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:PVcCred } | Should -Throw 'vCenter API login at bad.example.test:443 failed: HTTP 401: nope. An ESXi host has no vCenter API*'
            @($script:VcCalls | Where-Object { $_ -like 'login*' }).Count | Should -Be 2
        }
    }
    Context 'the guided questions' {
        It 'prints the placement and asks the one question; a no opens the numbered lists; the answers are offered to the following row' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'g1.ini' $script:Bare
            $ctx = New-PCtx @{ Interactive = $true }
            Set-PAnswers @('', '')     # Enter = yes, the same placement; Enter = the top-level folder
            $out = . { $script:P1 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context $ctx } 6>&1 | ForEach-Object { "$_" }
            ($out -join "`n") | Should -Match "The appliance being replaced, VM 'UAG1' \(vm-12, POWERED_ON\), in vCenter vc\.example\.test:[\s\S]*datacenter : DC 1[\s\S]*cluster    : C1 \(DRS on\)[\s\S]*Missing in x\.ini: \[General\] target, ds, netInternet, netManagementNetwork\."
            $script:Asked[0] | Should -Be 'Deploy the new UAG1NEW to the same placement? (Y/n)'
            $script:Asked[1] | Should -Match "^vCenter folder above the datacenter 'DC 1'"
            @($script:P1.Fills).Count | Should -Be 4
            @($script:P1.Fills | Where-Object { $_.Key -eq 'target' })[0].Value | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/DC%201/host/C1'
            # A second row of the same datacenter: the folder is not asked again.
            Set-PAnswers @('')
            $null = . { $script:P1b = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath $src -Context $ctx } 6>&1
            @($script:Asked).Count | Should -Be 1 -Because 'the folder above a datacenter is asked once per datacenter'
            # no -> the lists: one datacenter (taken), cluster 2 (DRS off) -> host 2, datastore 2, the port groups 1 and 0 (skip).
            $ctx2 = New-PCtx @{ Interactive = $true; DatacenterFolder = 'F' }
            Set-PAnswers @('n', '2', '2', '2', '1', '0')
            $null = . { $script:P2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context $ctx2 } 6>&1
            $f = @{}; foreach ($x in $script:P2.Fills) { $f[$x.Key] = $x }
            $f['target'].Value | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/F/DC%201/host/C2/esx2.example.test'
            $f['target'].Origin | Should -Be 'chosen from the lists (folder F, datacenter DC 1, cluster C2, host esx2.example.test since DRS is off)'
            $f['ds'].Value | Should -Be 'DS2'; $f['netInternet'].Value | Should -Be 'DMZ-Internet'
            $f.ContainsKey('netManagementNetwork') | Should -BeFalse -Because 'entry 0 leaves the key unset'
            # The following row: the reference VM declined, the earlier answers accepted, the key they lack asked with its list.
            Set-PAnswers @('n', '', '2')
            $null = . { $script:P3 = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath $src -Context $ctx2 } 6>&1
            $g = @{}; foreach ($x in $script:P3.Fills) { $g[$x.Key] = $x }
            $g['target'].Origin | Should -Match '^chosen from the lists \(as for UAG1\)'
            $g['ds'].Value | Should -Be 'DS2'
            $g['netManagementNetwork'].Value | Should -Be 'DMZ-Mgmt'
            ($script:Asked -join "`n") | Should -Match 'Use the same answers for the new UAG1NEW\? \(Y/n\)'
        }
        It 'shows the lists at once when there is no VM to copy from' {
            $script:Placement = [pscustomobject]@{ Found = $false; VmId = ''; VmName = 'UAG1'; PowerState = ''; Datacenter = ''; DatacenterId = ''; Cluster = ''; ClusterId = ''; DrsEnabled = $null; HostName = ''; HostId = ''; Datastore = ''
                                                   Networks = [ordered]@{ netInternet = ''; netManagementNetwork = ''; netBackendNetwork = '' }; Candidates = @(); Notes = @("no VM named 'UAG1' in vCenter vc.example.test (or the vCenter account cannot see it)") }
            $src = Write-PIni 'g4.ini' $script:Bare
            Set-PAnswers @('1', '1', '1', '2')    # cluster C1 (DRS on), datastore DS1, Internet 1, Management 2
            $out = . { $script:P7 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ Interactive = $true; DatacenterFolderGiven = $true }) } 6>&1 | ForEach-Object { "$_" }
            (($out -join ' ') -replace '\s+', ' ') | Should -Match "no placement to copy for x\.ini: no VM named 'UAG1' in vCenter vc\.example\.test.*The lists follow\."
            ($script:Asked -join "`n") | Should -Not -Match 'the same placement'
            $f = @{}; foreach ($x in $script:P7.Fills) { $f[$x.Key] = $x }
            $f['target'].Value | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/DC%201/host/C1'
            $f['ds'].Value | Should -Be 'DS1'; $f['netInternet'].Value | Should -Be 'DMZ-Internet'; $f['netManagementNetwork'].Value | Should -Be 'DMZ-Mgmt'
            @($script:VcCalls | Where-Object { $_ -like 'list host*' -and $_ -eq $script:VcCalls[-1] }).Count | Should -Be 0
        }
        It 'asks for the OVA once per run and for the vCenter once per run; a closed input becomes a clean warning, never a hang' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'g2.ini' ($script:Bare.Replace("source=./$($script:OvaLeaf)`n", ''))
            $ova = Join-Path $script:Pkg $script:OvaLeaf
            $ctx = New-PCtx @{ Interactive = $true; VCenter = ''; DatacenterFolderGiven = $true }
            Set-PAnswers @($ova, 'vc5.example.test:444', 'y')
            $script:VcCalls.Clear()
            $null = . { $script:P4 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context $ctx } 6>&1
            $f = @{}; foreach ($x in $script:P4.Fills) { $f[$x.Key] = $x }
            $f['source'].Value | Should -Be $ova; $f['source'].Origin | Should -Be 'the OVA question'
            $f['target'].Value | Should -Be 'vi://administrator%40vsphere.local@vc5.example.test:444/DC%201/host/C1'
            $script:VcCalls[0] | Should -Be 'login vc5.example.test 444'
            Set-PAnswers @('y')
            $null = . { $script:P5 = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath $src -Context $ctx } 6>&1
            @($script:Asked).Count | Should -Be 1 -Because 'the OVA and the vCenter are asked once per run'
            @($script:P5.Fills | Where-Object { $_.Key -eq 'source' })[0].Origin | Should -Be 'the OVA question (answered for UAG1)'
            Set-PAnswers @()
            $null = . { $script:P6 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g3.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) } 6>&1
            $script:P6.Changed | Should -BeFalse
            ($script:P6.Warnings -join "`n") | Should -Match 'the placement questions for x\.ini ended without an answer'
        }
    }
    Context '-VCenter judged before it is used, echoed or recorded' {
        It 'keeps the host and the port, takes a scheme and a path off, and writes one form' {
            (Resolve-UagVCenterAddress -Text 'vc.example.test').Address | Should -Be 'vc.example.test'
            (Resolve-UagVCenterAddress -Text 'vc.example.test:443').Address | Should -Be 'vc.example.test'
            (Resolve-UagVCenterAddress -Text ' https://VC.example.test:8443/ui ').Address | Should -Be 'VC.example.test:8443'
            $r = Resolve-UagVCenterAddress -Text 'vi://vc.example.test/DC1/host/C1'
            $r.Ok | Should -BeTrue; $r.HostName | Should -Be 'vc.example.test'; $r.Port | Should -Be 443; $r.Problem | Should -Be ''
        }
        It 'refuses a value with a user name or a password before its host, and never repeats it' {
            foreach ($bad in 'vi://administrator%40vsphere.local:VcPw1234!@vcenter.example.test/DC/host/C1', 'admin:VcPw1234!@vcenter.example.test', 'https://u:VcPw1234!@vcenter.example.test:8443/ui', 'administrator@vcenter.example.test') {
                $r = Resolve-UagVCenterAddress -Text $bad
                $r.Ok | Should -BeFalse -Because $bad; $r.Address | Should -Be ''
                $r.Problem | Should -Match '^-VCenter carries a user name or a password before its host \(the value is not repeated here\)\. Give the host name alone, or host:port'
                $r.Problem | Should -Not -Match 'VcPw1234|admin|vcenter\.example'
                ConvertTo-UagVCenterAddress -Text $bad | Should -BeNullOrEmpty -Because 'a user is never taken off in silence'
            }
        }
        It 'repeats a value naming no host only when it can hold no password' {
            (Resolve-UagVCenterAddress -Text 'not a host').Problem | Should -Be "-VCenter 'not a host' is not a host name or host:port (for example vc.example.test or vc.example.test:443)"
            $r = Resolve-UagVCenterAddress -Text 'admin:VcPw1234!'
            $r.Ok | Should -BeFalse
            $r.Problem | Should -Be '-VCenter is not a host name or host:port (for example vc.example.test or vc.example.test:443)'
            (Resolve-UagVCenterAddress -Text 'vc.example.test:99999').Ok | Should -BeFalse
            (Resolve-UagVCenterAddress -Text '').Ok | Should -BeFalse
        }
        It 'the typed answer of the vCenter question is held to the same rule' {
            $src = Write-PIni 'bare-q.ini' $script:Bare
            Set-PAnswers @('adm:VcSecret77@vc.example.test')
            $null = . { $script:Qv = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ Interactive = $true; VCenter = '' }) } 6>&1
            ($script:Qv.Errors -join "`n") | Should -Match '^the vCenter given carries a user name or a password before its host \(the value is not repeated here\)'
            ($script:Qv.Errors -join "`n") | Should -Not -Match 'VcSecret77'
            $script:Asked[0] | Should -Match '^vCenter Server for x\.ini, whose INI names none in target \(host or host:port, no user name;'
        }
    }
    Context 'Workspace ONE Intelligence' {
        It 'with no console and no parameter leaves the INI alone, and the dry run names both parameters in one error' {
            $src = Write-PIni 'i1.ini' $script:Intel
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $p.Changed | Should -BeFalse
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $e = @($plan.AllErrors | Where-Object { $_ -match 'Intelligence' })
            $e.Count | Should -Be 1
            $e[0] | Should -Match "-IntelligenceCredentials @\{ 'intel1' = '<file>' \}, or pass -NoIntelligence"
        }
        It '-IntelligenceCredentials creates the settings section and fills the pointer; only the path travels' {
            $src = Write-PIni 'i2.ini' $script:Intel
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ IntelligenceCredentials = @{ INTEL1 = $script:CredFile } }) 6>$null
            @($p.Fills | ForEach-Object { "$($_.Section)/$($_.Key)/$($_.Action)" }) | Should -Be @('WorkspaceOneIntelligenceSettings1/name/section-added', 'WorkspaceOneIntelligenceSettings1/encodedCredentialsFile/inserted')
            $p.Text.StartsWith($script:Intel) | Should -BeTrue -Because 'the section is added at the end; every byte of the source stays'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            @($plan.AllErrors) | Should -BeNullOrEmpty
            $plan.Ini['WorkspaceOneIntelligenceSettings1']['encodedCredentialsFile'] | Should -Be $script:CredFile
            $plan.Ini['WorkspaceOneIntelligenceSettings1']['name'] | Should -Be 'intel1'
            # A pointer to a file not found is replaced, and the plan says so.
            $src2 = Write-PIni 'i3.ini' ($script:Intel + "`n[WorkspaceOneIntelligenceSettings3]`nname=intel1`nencodedCredentialsFile=gone.json`n")
            $p2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src2 -Context (New-PCtx @{ IntelligenceCredentials = @{ intel1 = $script:CredFile } }) 6>$null
            $p2.Fills[0].Section | Should -Be 'WorkspaceOneIntelligenceSettings3'; $p2.Fills[0].Action | Should -Be 'replaced'
            $p2.Fills[0].Origin | Should -Be "-IntelligenceCredentials, in place of the INI's pointer 'gone.json' (a file not found)"
        }
        It '-NoIntelligence leaves the dependent sections out with one warning per section, and the import note with -ImportAfterDeploy' {
            $src = Write-PIni 'i4.ini' ($script:Intel + "`n[WorkspaceOneIntelligenceSettings3]`nname=intel1`nencodedCredentialsFile=gone.json`n")
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoIntelligence = $true; ImportAfterDeploy = $true }) 6>$null
            @($p.Dropped | ForEach-Object { $_.Section }) | Should -Be @('WorkspaceOneIntelligenceDataSettings', 'WorkspaceOneIntelligenceSettings3')
            @($p.Warnings).Count | Should -Be 2
            $p.Warnings[0] | Should -Be "[WorkspaceOneIntelligenceDataSettings] is left out of the prepared INI: no credentials file for the Workspace ONE Intelligence settings 'intel1' (-NoIntelligence); configure it in the Admin UI after the deployment"
            ($p.Notes -join "`n") | Should -Match '-ImportAfterDeploy: the import brings the Workspace ONE Intelligence settings of the export back'
            $p.Text | Should -Not -Match 'Intelligence'
            $p.Text | Should -Match '\[Horizon\]\nproxyDestinationUrl=https://cs\.example\.test\n'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            @($plan.AllErrors) | Should -BeNullOrEmpty
            $dropLines = @(Get-UagPreparedLines -Plans @($plan))
            $dropLines[0] | Should -BeExactly '  Prepared INI for UAG1: 0 keys set, 2 sections left out'
            $at = [array]::IndexOf($dropLines, '    Left out:')
            $at | Should -BeGreaterThan 0
            $dropLines[$at + 1] | Should -BeExactly '      [WorkspaceOneIntelligenceDataSettings]' -Because 'a section name longer than the key column stands on a line of its own'
            ((@($dropLines[($at + 2)..($at + 3)]) -join ' ') -replace '\s+', ' ').Trim() | Should -BeExactly "no credentials file for the Workspace ONE Intelligence settings 'intel1' (-NoIntelligence)"
            $dropLines[$at + 4] | Should -BeExactly '      [WorkspaceOneIntelligenceSettings3]'
            $o = @($p.Origin)
            $o[0] | Should -Be 1; ($o -contains 12) | Should -BeFalse -Because 'line 12 of the source is the removed name= line'
            # Without -ImportAfterDeploy no import note.
            $pn = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoIntelligence = $true }) 6>$null
            ($pn.Notes -join "`n") | Should -Not -Match 'ImportAfterDeploy'
        }
        It 'refuses the row when a section left out defines the compliance check provider an edge service still names' {
            $risk = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ntarget=vi://u@vc.example.test/DC1/host/C1`nds=DS1`ndeploymentOption=onenic`nnetInternet=N1`nip0=192.0.2.10`nnetmask0=255.255.255.0`n`n[WorkspaceOneIntelligenceSettings1]`nname=Intel A`nencodedCredentialsFile=missing.json`n`n[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings]`nworkspaceOneIntelligenceSettingsName=intel a`nallowLow=true`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`nendpointComplianceCheckProvider=workspace_one_intelligence_risk_score`n"
            $src = Write-PIni 'i-risk.ini' $risk
            $ini = ConvertFrom-UagIniLines -Lines (Split-UagIniText -Text $risk)
            $u = @(Get-UagComplianceProviderUsers -Ini $ini -Section 'WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings')
            $u.Count | Should -Be 1; $u[0].Section | Should -Be 'Horizon'; $u[0].Key | Should -Be 'endpointComplianceCheckProvider'
            @(Get-UagComplianceProviderUsers -Ini $ini -Section 'WorkspaceOneIntelligenceSettings1') | Should -BeNullOrEmpty -Because 'a settings section defines no provider'
            @(Get-UagComplianceProviderUsers -Ini $ini -Section 'EICEndpointComplianceCheckSettings') | Should -BeNullOrEmpty -Because '[Horizon] names another provider'
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ NoIntelligence = $true }) 6>$null
            @($p.Dropped | ForEach-Object { $_.Section }) | Should -Be @('WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings', 'WorkspaceOneIntelligenceSettings1')
            @($p.Errors).Count | Should -Be 1
            $p.Errors[0] | Should -Match '^\[Horizon\] endpointComplianceCheckProvider=workspace_one_intelligence_risk_score names the compliance check provider of \[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings\], a section left out of the prepared INI \(-NoIntelligence\)'
            $p.Errors[0] | Should -Match 'what the appliance does then is not known \(not verified in the lab\)\. Take this key out of the INI as well and set the provider in the Admin UI after the deployment, or name the credentials file with -IntelligenceCredentials @\{ ''Intel A'' = ''<file>'' \}$'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            ($plan.AllErrors -join "`n") | Should -Match 'names the compliance check provider of'
            # The EIC provider, by its own name; a Horizon section naming another provider (OPSWAT) is no reference.
            $eic = $risk.Replace('[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings]', '[EICEndpointComplianceCheckSettings]').Replace('endpointComplianceCheckProvider=workspace_one_intelligence_risk_score', 'endpointComplianceCheckProvider=EIC')
            $pe = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'i-eic.ini' $eic) -Context (New-PCtx @{ NoIntelligence = $true }) 6>$null
            ($pe.Errors -join "`n") | Should -Match '^\[Horizon\] endpointComplianceCheckProvider=EIC names the compliance check provider of \[EICEndpointComplianceCheckSettings\]'
            $ops = $risk.Replace('endpointComplianceCheckProvider=workspace_one_intelligence_risk_score', 'endpointComplianceCheckProvider=OPSWAT')
            $po = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'i-ops.ini' $ops) -Context (New-PCtx @{ NoIntelligence = $true }) 6>$null
            @($po.Errors) | Should -BeNullOrEmpty; @($po.Dropped).Count | Should -Be 2
            # With the credentials file named nothing is left out, so nothing is refused.
            $pf = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ IntelligenceCredentials = @{ 'Intel A' = $script:CredFile } }) 6>$null
            @($pf.Errors) | Should -BeNullOrEmpty; @($pf.Dropped) | Should -BeNullOrEmpty
        }
        It 'asks on a console: yes and the path fills the pointer, no leaves Intelligence off; an answer is reused for the same settings name' {
            $src = Write-PIni 'i5.ini' $script:Intel
            $ctx = New-PCtx @{ Interactive = $true }
            Set-PAnswers @('y', $script:CredFile)
            $null = . { $script:Q1 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context $ctx } 6>&1
            $script:Asked[0] | Should -Be "Do you have the Workspace ONE Intelligence credentials file for 'intel1'? (y/N)"
            $script:Asked[1] | Should -Match "^Workspace ONE Intelligence credentials file for 'intel1'"
            @($script:Q1.Fills | Where-Object { $_.Key -eq 'encodedCredentialsFile' })[0].Value | Should -Be $script:CredFile
            @($script:Q1.Fills | Where-Object { $_.Key -eq 'encodedCredentialsFile' })[0].Origin | Should -Be 'the credentials question'
            Set-PAnswers @()
            $null = . { $script:Q2 = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath $src -Context $ctx } 6>&1
            @($script:Asked).Count | Should -Be 0
            @($script:Q2.Fills | Where-Object { $_.Key -eq 'encodedCredentialsFile' })[0].Origin | Should -Be 'the credentials question (answered for UAG1)'
            Set-PAnswers @('')      # Enter is no (y/N)
            $null = . { $script:Q3 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{ Interactive = $true }) } 6>&1
            @($script:Q3.Dropped | ForEach-Object { $_.Section }) | Should -Be @('WorkspaceOneIntelligenceDataSettings')
            $script:Q3.Warnings[0] | Should -Match '\(no at the credentials question\); configure it in the Admin UI after the deployment'
        }
    }
    Context 'the run folder: the writer, the launch copy, the resume' {
        It 'writes the prepared INI under deploy once with its state record, and a resumed run reads it again without a vCenter call or a question' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'w1.ini' $script:Bare
            $row = New-PRow @{ IniFile = 'w1.ini' }
            $p = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{}) 6>$null
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $run = Join-Path $script:Work 'prep-run1'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            @(Get-ChildItem $run -Recurse -File).Count | Should -Be 0 -Because 'the plan of a dry run writes nothing'
            Get-UagPlanIniPath -Plan $plan | Should -Be $src
            $path = Get-UagLaunchSource -Plan $plan -Context @{ RunDir = $run } -Dir (Join-Path $run 'deploy' 'UAG1')
            $path | Should -Be (Join-Path $run 'deploy' 'UAG1' 'UAG1NEW.prepared.ini')
            $path | Should -Be (Get-UagPreparedIniPath -RunDir $run -Name 'UAG1' -VmName 'UAG1NEW')
            [IO.File]::ReadAllText($path) | Should -BeExactly $p.Text
            $plan.PreparedPath | Should -Be $path
            Get-UagPlanIniPath -Plan $plan | Should -Be $path -Because 'the launch copy and check 7 read the prepared INI'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.prepare.result | Should -Be 'ok'
            $st.steps.prepare.detail | Should -Match '^4 key\(s\) set \(target, ds, netInternet, netManagementNetwork\), 0 section\(s\) left out; source '
            @($st.prepared.fills).Count | Should -Be 4; $st.prepared.source | Should -Be $src; $st.prepared.sourceSha256 | Should -Match '^[0-9a-fA-F]{64}$'
            ([IO.File]::ReadAllText((Join-Path $run 'state' 'UAG1.json'))) | Should -Not -Match 'VcPw1234'
            (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'prepare UAG1 OK 4 key\(s\) set'
            Save-UagPreparedIni -Plan $plan -RunDir $run | Should -Be $path -Because 'the writer is idempotent'
            # The launch copy is made from the prepared INI and gets the password as before.
            $launch = Write-UagLaunchIni -Path $path -Credential $script:PVcCred -OutDir (Join-Path $run 'deploy' 'UAG1') -SafeVm 'UAG1NEW'
            (Get-Content $launch -Raw) | Should -Match 'target=vi://administrator%40vsphere\.local:VcPw1234%21@vc\.example\.test/DC%201/host/C1'
            Remove-Item $launch -Force
            # The resume: the same placement, no vCenter call, nothing asked, also on a console.
            $script:VcCalls.Clear(); Set-PAnswers @()
            $p2 = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{ Resuming = $true; RunDir = $run; Interactive = $true }) 6>$null
            $p2.Reused | Should -BeTrue; $p2.PreparedPath | Should -Be $path; $p2.Text | Should -BeExactly $p.Text
            @($p2.Fills).Count | Should -Be 4; $p2.Fills[0].Origin | Should -Match '^discovered from VM'
            @($script:VcCalls) | Should -BeNullOrEmpty; @($script:Asked) | Should -BeNullOrEmpty
            $plan2 = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p2
            $plan2.AllErrors | Should -BeNullOrEmpty; $plan2.PreparedPath | Should -Be $path; $plan2.Path | Should -Be $src
            ($plan2.AllWarnings -join "`n") | Should -Match "line \d+ of the prepared INI: \[Horizon\] proxyDestinationUrl contains ' #'"
            $reusedLines = @(Get-UagPreparedLines -Plans @($plan2))
            $reusedLines[0] | Should -BeExactly '  Prepared INI for UAG1: 4 keys set'
            $reusedLines[1] | Should -BeExactly '    (w1.ini is the source; it is not written; reused from the run folder,'
            $reusedLines[2] | Should -BeExactly '    nothing asked again)'
            # 0.11.5: the state record keeps the source of each fill, so the block of a resume has the form of the dry run.
            ($reusedLines -join "`n") | Should -Match '    From VM UAG1 \(DC 1, C1, DRS on\):\n      target  +vi://'
            # The INI changed since: the resume still deploys what the run prepared, and says so.
            [IO.File]::AppendAllText($src, "# edited`n")
            $p3 = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{ Resuming = $true; RunDir = $run }) 6>$null
            $p3.Reused | Should -BeTrue
            ($p3.Warnings -join "`n") | Should -Match 'the INI changed since this run prepared it'
            # A new run (not a resume) prepares from the INI again.
            $p4 = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{ RunDir = $run }) 6>$null
            $p4.Reused | Should -BeFalse
        }
        It 'refuses to write a preparation with errors' {
            $src = Write-PIni 'w2.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://u:Secret9@vc.example.test/DC0/host/C0`n"))
            $script:Placement = New-Placement @{}
            $row = New-PRow @{ IniFile = 'w2.ini' }
            $p = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{}) 6>$null
            ($p.Errors -join "`n") | Should -Match 'target= carries a vCenter password and the preparation changes the INI \(ds, netInternet, netManagementNetwork\)'
            ($p.Errors -join "`n") | Should -Not -Match 'Secret9'
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p -AllowPasswordInTarget
            $run = Join-Path $script:Work 'prep-run2'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            { Save-UagPreparedIni -Plan $plan -RunDir $run } | Should -Throw '*the prepared INI of UAG1 is not written*'
            @(Get-ChildItem $run -Recurse -Filter '*.prepared.ini').Count | Should -Be 0
        }
    }
    Context 'no secret in a prepared INI' {
        It 'refuses to prepare an INI holding a credential-like value, naming the key and never the value' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'cred.ini' ($script:Bare + "`n[OpswatEndpointComplianceCheckSettings]`nclientKey=abc`nclientSecret=Sup3rSecretValue`n")
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $e = $p.Errors -join "`n"
            $e | Should -Match 'the INI holds a credential-like value \(\[OpswatEndpointComplianceCheckSettings\] clientSecret; hidden\) and the preparation changes the INI \(target, ds, netInternet, netManagementNetwork\)'
            $e | Should -Not -Match 'Sup3rSecretValue'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -Prepared $p
            ($plan.AllErrors -join "`n") | Should -Match 'credential-like value'
            (($plan.AllErrors + $plan.AllWarnings) -join "`n") | Should -Not -Match 'Sup3rSecretValue'
        }
        It 'knows the secrets the module reads under a name which does not end like one: [SecurIDAuth] accessKey and communityName' {
            Test-UagIniCredentialKey -Key 'accessKey' | Should -BeTrue
            Test-UagIniCredentialKey -Key 'communityName' | Should -BeTrue
            Test-UagIniCredentialKey -Key 'AccessKey' | Should -BeTrue -Because 'the module reads INI keys without regard to letter case'
            Test-UagIniCredentialKey -Key 'clientSecret' | Should -BeTrue
            foreach ($k in 'target', 'passwordPolicyMinLen', 'rootPasswordExpirationDays', 'sshPasswordAccessEnabled', 'clientKey', 'name', 'accessKeyFile') { Test-UagIniCredentialKey -Key $k | Should -BeFalse -Because $k }
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'cred3.ini' ($script:Bare + "`n[SecurIDAuth]`nserverHostname=rsa.example.test`naccessKey=FAKEACCESSKEY-0123456789`n`n[SnmpSettings]`nversion=V1_V2C`ncommunityName=FAKE-COMMUNITY`n")
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $e = $p.Errors -join "`n"
            $e | Should -Match 'the INI holds credential-like values \(\[SecurIDAuth\] accessKey, \[SnmpSettings\] communityName; hidden\) and the preparation changes the INI \(target, ds, netInternet, netManagementNetwork\)'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -Prepared $p
            $all = (@($plan.AllErrors) + @($plan.AllWarnings)) -join "`n"
            $all | Should -Not -Match 'FAKEACCESSKEY|FAKE-COMMUNITY'
            $run = Join-Path $script:Work 'prep-run-cred3'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            { Save-UagPreparedIni -Plan $plan -RunDir $run } | Should -Throw '*the prepared INI of UAG1 is not written*'
            @(Get-ChildItem $run -Recurse -Filter '*.prepared.ini').Count | Should -Be 0 -Because 'no copy of the access key may rest in the run folder'
            # The lint of the administrator's INI warns about both, the values hidden.
            $lw = (Get-UagIniLint -Path $src).Warnings -join "`n"
            $lw | Should -Match 'line \d+: \[SecurIDAuth\] accessKey holds a credential-like value \(hidden\); a secret at rest in a plain file'
            $lw | Should -Match 'line \d+: \[SnmpSettings\] communityName holds a credential-like value \(hidden\)'
            $lw | Should -Not -Match 'FAKEACCESSKEY|FAKE-COMMUNITY'
        }
        It 'deploys such an INI as it is when nothing has to be changed' {
            $full = $script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://u@vc.example.test/DC0/host/C0`nds=DS9`nnetInternet=A`nnetManagementNetwork=B`npasswordPolicyMinLen=8`nrootPasswordExpirationDays=0`n")
            $src = Write-PIni 'cred2.ini' ($full + "`n[OpswatEndpointComplianceCheckSettings]`nclientSecret=Sup3rSecretValue`n")
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            $p.Changed | Should -BeFalse; @($p.Errors).Count | Should -Be 0
        }
        It 'refuses a source URL with a user name or a password in an INI it would change' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'url.ini' ($script:Bare.Replace("source=./$($script:OvaLeaf)", 'source=https://user:UrlPw1234@files.example.test/uag.ova'))
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            ($p.Errors -join "`n") | Should -Match '\[General\] source \(a URL with a user name or a password before its host\)'
            ($p.Errors -join "`n") | Should -Not -Match 'UrlPw1234'
        }
    }
    Context 'the child deploys from the prepared INI (the stand-in package)' {
        It 'a dry run writes nothing under the output folder; the apply writes the prepared INI, the child reads its launch copy, and no file left holds a password' {
            $pkg = Join-Path $script:Work 'pkg-child'
            Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
            [IO.File]::WriteAllText((Join-Path $pkg $script:OvaLeaf), '')
            $script:Placement = New-Placement @{ Datacenter = 'DC1'; Cluster = 'Cluster1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' } }
            $bare = "[General]`nname=UAGPREP`ndeploymentOption=twonic`nip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
            $src = Write-PIni 'child-bare.ini' $bare
            $row = New-PRow @{ IniFile = 'child-bare.ini'; NewName = 'UAGPREP' }
            $out = Join-Path $script:Work 'child-out'; $null = New-Item -ItemType Directory -Path $out -Force
            $prepCtx = @{ Interactive = $false; DeployDir = $pkg; VcCred = $script:PVcCred; VCenter = 'vcenter.example.test'; OvaPath = (Join-Path $pkg $script:OvaLeaf) }
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $pkg -PackageRelease '26.09' -PrepareContext $prepCtx 6>$null
            Close-UagPreparationSessions -Context $prepCtx
            $plan.AllErrors | Should -BeNullOrEmpty
            @($plan.Prepared.Fills | ForEach-Object { $_.Key }) | Should -Be @('source', 'target', 'ds', 'netInternet', 'netManagementNetwork')
            @(Get-ChildItem $out -Recurse -Force).Count | Should -Be 0 -Because 'a dry run writes nothing under the output folder'
            [IO.File]::ReadAllText($src) | Should -BeExactly $bare
            # The apply.
            $run = Join-Path $out 'runs' 'r1'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $dir = Join-Path $run 'deploy' 'UAG1'
            $ctx = @{ RunDir = $run; DeployScriptPath = (Join-Path $pkg 'uagdeploy.ps1'); DeployDir = $pkg; PwshExe = [Environment]::ProcessPath; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}
                      VcCred = $script:PVcCred; OvfToolPrompts = $false; NoSslVerify = $true }
            Register-Secret 'VcPw1234!'; Register-Secret 'Root1234!'; Register-Secret 'Sup3rSecretPw!'
            try {
                $console = . { $script:Child = Invoke-UagDeployChild -Plan $plan -Context $ctx -Dir $dir } 6>&1 | ForEach-Object { "$_" }
            } finally { Remove-Item -LiteralPath (Join-Path (Get-UagOmnissaDir) 'UAGPREP.cfg') -Force -ErrorAction SilentlyContinue }
            $script:Child.Ok | Should -BeTrue
            $prepared = Join-Path $dir 'UAGPREP.prepared.ini'
            Test-Path $prepared | Should -BeTrue
            (Get-Content $prepared -Raw) | Should -Match 'target=vi://administrator%40vsphere\.local@vcenter\.example\.test/DC1/host/Cluster1'
            Test-Path (Join-Path $dir 'UAGPREP.launch.ini') | Should -BeFalse -Because 'the launch copy is deleted when the child ends'
            $t = Get-Content $script:Child.Transcript -Raw
            $t | Should -Match 'FAKE uagdeploy: ini=.*UAGPREP\.launch\.ini'
            $t | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*{8}@vcenter\.example\.test/DC1/host/Cluster1'
            $t | Should -Match 'FAKE uagdeploy: noSSLVerify=True' -Because 'Context.NoSslVerify reaches the child command'
            ($console -join "`n") | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*{8}@' -Because 'the console relay masks what the transcript masks'
            foreach ($f in (Get-ChildItem $out -Recurse -File)) {
                foreach ($needle in 'VcPw1234', 'Root1234', 'Sup3rSecret') { (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle in $($f.FullName)" }
            }
            ($console -join "`n") | Should -Not -Match 'VcPw1234|Root1234|Sup3rSecret'
            (Get-UagState -RunDir $run -Name 'UAG1').steps.prepare.result | Should -Be 'ok'
            [IO.File]::ReadAllText($src) | Should -BeExactly $bare
            Get-UagPlanIniPath -Plan $plan | Should -Be $prepared
            # Without Context.NoSslVerify the switch is not passed.
            $run2 = Join-Path $out 'runs' 'r2'; $null = New-Item -ItemType Directory -Path (Join-Path $run2 'state') -Force
            $plan2 = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $pkg -PackageRelease '26.09' -PrepareContext (@{ Interactive = $false; DeployDir = $pkg; VcCred = $script:PVcCred; VCenter = 'vcenter.example.test'; OvaPath = (Join-Path $pkg $script:OvaLeaf) }) 6>$null
            $ctx2 = $ctx.Clone(); $ctx2['RunDir'] = $run2; $ctx2['NoSslVerify'] = $false
            try { $null = . { $script:Child2 = Invoke-UagDeployChild -Plan $plan2 -Context $ctx2 -Dir (Join-Path $run2 'deploy' 'UAG1') } 6>&1 }
            finally { Remove-Item -LiteralPath (Join-Path (Get-UagOmnissaDir) 'UAGPREP.cfg') -Force -ErrorAction SilentlyContinue }
            (Get-Content $script:Child2.Transcript -Raw) | Should -Match 'FAKE uagdeploy: noSSLVerify=False'
        }
    }
}

Describe 'The OVF Tool certificate option and the package (0.10.0)' {
    It 'the package says whether the uagdeploy.ps1 in use declares -noSSLVerify; an older one gets a note and no switch' {
        $pk = Resolve-UagDeployPackage -UagDeployScript (Join-Path $script:Pkg 'uagdeploy.ps1')
        $pk.NoSslVerifySupported | Should -BeTrue; $pk.NoSslVerify | Should -BeTrue
        ($pk.Notes -join "`n") | Should -Not -Match 'noSSLVerify'
        (Resolve-UagDeployPackage -UagDeployScript (Join-Path $script:Pkg 'uagdeploy.ps1') -VerifyVCenterCertificate).NoSslVerify | Should -BeFalse -Because '-VerifyVCenterCertificate turns the switch off'
        $old = Join-Path $script:Work 'oldpkg'; $null = New-Item -ItemType Directory -Path $old -Force
        Copy-Item (Join-Path $script:Pkg 'uagdeploy.psm1') $old
        [IO.File]::WriteAllText((Join-Path $old 'uagdeploy.ps1'), 'param([string]$iniFile, [string]$rootPwd, [string]$adminPwd, [string]$ceipEnabled)' + "`n")
        $o = Resolve-UagDeployPackage -UagDeployScript (Join-Path $old 'uagdeploy.ps1')
        $o.NoSslVerifySupported | Should -BeFalse; $o.NoSslVerify | Should -BeFalse
        ($o.Notes -join "`n") | Should -Match 'declares no -noSSLVerify parameter \(the 26\.09 script does\), so the switch is not passed'
        ((Resolve-UagDeployPackage -UagDeployScript (Join-Path $old 'uagdeploy.ps1') -VerifyVCenterCertificate).Notes -join "`n") | Should -Not -Match 'noSSLVerify'
    }
    It 'the child arguments carry -noSSLVerify only when asked' {
        $dec = { param($a) [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($a[-1])) }
        (& $dec (Get-UagChildArguments -UemKinds @() -NoSslVerify)) | Should -Match '-adminPwd \$env:UAG_ADMIN_PWD -noSSLVerify; \$c = \$LASTEXITCODE'
        (& $dec (Get-UagChildArguments -UemKinds @())) | Should -Not -Match 'noSSLVerify'
    }
    It 'predicts the fingerprint prompt of OVF Tool for every -VerifyVCenterCertificate run with a vi:// target (0.10.1), and it keeps the children in this console' {
        $row = New-Row @{ IniFile = 'good-twonic.ini' }
        $a = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' -VerifyVCenterCertificate
        @($a.Prompts) | Should -Contain 'OVF Tool may ask to accept the vCenter certificate fingerprint'
        $b = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' -VerifyVCenterCertificate
        @($b.Prompts) | Should -Contain 'OVF Tool may ask to accept the vCenter certificate fingerprint' -Because 'predicted until OVF Tool with a trusted certificate is proven'
        $c = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        @($c.Prompts) | Should -BeNullOrEmpty
        (Test-UagDeployParallel -Plans @($a) -ThrottleLimit 2).Reason | Should -Match 'the child would prompt \(OVF Tool may ask to accept the vCenter certificate fingerprint\)'
    }
    It 'a missing -UagDeployScript is the error of 0.9.0 with no console, and with -NoGuide on a console' {
        function Test-UiInteractive { return $false }
        { Resolve-UagDeployPackage -UagDeployScript '' } | Should -Throw 'No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.'
        function Test-UiInteractive { return $true }
        $script:UagNoGuide = $true
        try { { Resolve-UagDeployPackage -UagDeployScript '' } | Should -Throw 'No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.' } finally { $script:UagNoGuide = $false }
    }
    It 'on a console the missing -UagDeployScript is asked for with the path question' {
        function Test-UiInteractive { return $true }
        $script:UagNoGuide = $false
        $script:Typed = [System.Collections.Generic.Queue[string]]::new(); $script:Typed.Enqueue((Join-Path $script:Pkg 'uagdeploy.ps1'))
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString) $script:LastPrompt = $Prompt; $script:UiInputEnded = $false; if ($script:Typed.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:Typed.Dequeue() }
        $null = . { $script:Pk = Resolve-UagDeployPackage -UagDeployScript '' } 6>&1
        $script:Pk.ScriptPath | Should -Be (Join-Path $script:Pkg 'uagdeploy.ps1')
        $script:LastPrompt | Should -Match "uagdeploy\.ps1.*\(type \? for a Browse window\)$"
    }
}

Describe 'The child output relay masks a registered secret (0.10.0)' {
    It 'prints a secret a package echoes as asterisks and keeps the progress handling' {
        Register-Secret 'VcPw1234%21'
        $out = @(. { @('RAW TARGET: vi://u:VcPw1234%21@vc.example.test/DC', 'Disk progress: 10%', 'Disk progress: 99%', 'done') | Write-UagChildOutput } 6>&1 | ForEach-Object { "$_" })
        ($out -join "`n") | Should -Match 'RAW TARGET: vi://u:\*{8}@vc\.example\.test/DC'
        ($out -join "`n") | Should -Not -Match 'VcPw1234'
        ($out -join "`n") | Should -Match 'Disk progress: 99%'
        $out[-1] | Should -Be 'done'
    }
}
