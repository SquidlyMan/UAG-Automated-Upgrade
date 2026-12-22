# UAG-Automated-Deploy.ps1 0.10.4: credentials by need. A
# resume asks only for what its rows still need: the passwords of a
# deployment only while a child is still to run, the admin password alone
# for a deployed appliance signed in to with its local admin, the vCenter
# credential for the rows not done. A child is never launched with an empty
# password. Stubs stand in for every prompt and every web cmdlet; nothing
# reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0104-cred-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    # Three INIs: the local admin stays on; admin SAML on; a UEM section and the local admin.
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'local.ini'), $good)
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'saml.ini'), $good + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n")
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'uem.ini'), $good + "`n[AirwatchTunnelGateway]`ntunnelGatewayEnabled=true`napiServerUrl=https://uem.example.test`napiServerUsername=svc`norganizationGroupCode=og`nairwatchServerHostname=tunnel.example.test`n")
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'local.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Plan([string]$Name, [string]$Ini) {
        return (Get-UagDeployPlan -Row (New-Row @{ Name = $Name; Fqdn = "$($Name.ToLower())-adm.example.test"; IniFile = $Ini }) -IniPath (Join-Path $script:IniDir $Ini) -DeployDir $script:Pkg)
    }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Sec([string]$s) { return (ConvertTo-SecureString $s -AsPlainText -Force) }
    # The standing of a row as the two standing functions give it (the three facts the needs read).
    function Standing([bool]$Done, [bool]$CreateLeft) { return [pscustomobject]@{ Done = $Done; CreateLeft = $CreateLeft; Deployed = (-not $CreateLeft) } }
    # The keyboard: every prompt of Read-UiInput is noted with its kind, and answered from a queue.
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    function Reset-Keyboard([object[]]$Answers = @()) {
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        $script:Answers = [System.Collections.Generic.Queue[object]]::new(); foreach ($a in $Answers) { $script:Answers.Enqueue($a) }
        $script:UagNewAdminCredential = $null; $script:UagNewAdminDeclined = $false; $script:UagNoGuide = $false; $script:Interactive = $true
    }
    function Read-UiInput {
        param([string]$Prompt, [switch]$AsSecureString)
        $script:Asked.Add("$(if ($AsSecureString) { 'secret' } else { 'text' }): $Prompt")
        $script:UiInputEnded = $false
        if ($script:Answers.Count -eq 0) { $script:UiInputEnded = $true; if ($AsSecureString) { return $null } return '' }
        $a = $script:Answers.Dequeue()
        if ($AsSecureString) { return (Sec ([string]$a)) }
        return [string]$a
    }
    function Read-UiCredential {
        param([string]$Message, [string]$UserName)
        $script:Asked.Add("credential: $Message")
        return [pscredential]::new($(if ($UserName) { $UserName } else { 'administrator@vsphere.local' }), (Sec 'VcPw1234!'))
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-UagCredentialNeeds: which rows still need which credential' {
    BeforeAll {
        $script:PLocal = New-Plan 'UAG1' 'local.ini'; $script:PSaml = New-Plan 'UAG2' 'saml.ini'; $script:PUem = New-Plan 'UAG3' 'uem.ini'
        $script:All = @($script:PLocal, $script:PSaml, $script:PUem)
    }
    It 'knows an INI which turns admin SAML on' {
        (Test-UagPlanAdminSaml -Plan $script:PSaml) | Should -BeTrue
        (Test-UagPlanAdminSaml -Plan $script:PLocal) | Should -BeFalse
        (Test-UagPlanAdminSaml -Plan $null) | Should -BeFalse
    }
    It 'a fresh run needs everything for every row' {
        $n = Get-UagCredentialNeeds -Plans $script:All -Standing $null
        @($n.Open | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3')
        @($n.Child | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3')
        @($n.Admin | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3')
    }
    It 'a resume with every row deployed: no child; the admin only for the rows whose local admin stays on' {
        $st = @{ UAG1 = (Standing $false $false); UAG2 = (Standing $false $false); UAG3 = (Standing $false $false) }
        $n = Get-UagCredentialNeeds -Plans $script:All -Standing $st
        @($n.Open | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3')
        @($n.Child).Count | Should -Be 0
        @($n.Admin | ForEach-Object Name) | Should -Be @('UAG1', 'UAG3') -Because 'the new appliance of UAG2 is signed in to through the browser'
    }
    It 'a fleet with every INI turning admin SAML on and every row deployed: nothing of a deployment is needed' {
        $plans = @($script:PSaml, (New-Plan 'UAG4' 'saml.ini'))
        $n = Get-UagCredentialNeeds -Plans $plans -Standing @{ UAG2 = (Standing $false $false); UAG4 = (Standing $false $false) }
        @($n.Child).Count | Should -Be 0; @($n.Admin).Count | Should -Be 0; @($n.Open).Count | Should -Be 2
    }
    It 'a row done needs nothing; a row whose child is still to run needs everything; a row with no standing counts for everything' {
        $st = @{ UAG1 = (Standing $true $false); UAG2 = (Standing $false $true) }
        $n = Get-UagCredentialNeeds -Plans $script:All -Standing $st
        @($n.Open | ForEach-Object Name) | Should -Be @('UAG2', 'UAG3')
        @($n.Child | ForEach-Object Name) | Should -Be @('UAG2', 'UAG3') -Because 'UAG3 has no standing'
        @($n.Admin | ForEach-Object Name) | Should -Be @('UAG2', 'UAG3')
        $all = Get-UagCredentialNeeds -Plans $script:All -Standing @{ UAG1 = (Standing $true $false); UAG2 = (Standing $true $false); UAG3 = (Standing $true $false) }
        @($all.Open).Count | Should -Be 0; @($all.Child).Count | Should -Be 0; @($all.Admin).Count | Should -Be 0
    }
    It 'reads the standing the two standing functions write: a deployed row has no child left, a row never started has one' {
        $deployed = [pscustomobject]@{ state = 'deployed'; steps = [pscustomobject]@{ export = [pscustomobject]@{ result = 'ok'; at = (Get-Date).AddMinutes(-30).ToString('o') }
                                                                                      shutdown = [pscustomobject]@{ result = 'ok'; at = (Get-Date).AddMinutes(-25).ToString('o') }
                                                                                      deploy = [pscustomobject]@{ result = 'ok'; at = (Get-Date).AddMinutes(-20).ToString('o') } } }
        $fresh = [pscustomobject]@{ state = 'pending'; steps = [pscustomobject]@{} }
        $st = @{ UAG1 = (Get-UagCycleRowStanding -State $deployed -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false)
                 UAG2 = (Get-UagCycleRowStanding -State $fresh -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false) }
        $n = Get-UagCredentialNeeds -Plans @($script:PLocal, $script:PSaml) -Standing $st
        @($n.Child | ForEach-Object Name) | Should -Be @('UAG2')
        @($n.Admin | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2')
        $d = @{ UAG1 = (Get-UagDeployRowStanding -State ([pscustomobject]@{ state = 'deployed'; steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'ok'; at = (Get-Date).ToString('o') } } })) }
        @((Get-UagCredentialNeeds -Plans @($script:PSaml | ForEach-Object { $x = $_.PSObject.Copy(); $x.Name = 'UAG1'; $x }) -Standing $d).Child).Count | Should -Be 0
    }
}

Describe 'Get-UagDeployCredentials asks only for what is needed' {
    BeforeAll {
        $script:PLocal = New-Plan 'UAG1' 'local.ini'; $script:PSaml = New-Plan 'UAG2' 'saml.ini'; $script:PUem = New-Plan 'UAG3' 'uem.ini'
        $script:Vc = [pscredential]::new('administrator@vsphere.local', (Sec 'VcPw1234!'))
    }
    BeforeEach { Reset-Keyboard }
    It 'no child left and every open row through the browser: no root, no admin and no UEM password; the vCenter credential for the checks' {
        $plans = @($script:PSaml, $script:PUem)
        $c = Get-UagDeployCredentials -Plans $plans -ChildPlans @() -AdminPlans @() -OpenPlans @($script:PSaml)
        $c.Launch | Should -BeFalse
        $c.RootPlain | Should -BeNullOrEmpty; $c.AdminPlain | Should -BeNullOrEmpty; $c.AdminSecure | Should -BeNullOrEmpty
        @($c.UemKinds).Count | Should -Be 0; $c.UemPlain.Count | Should -Be 0
        @($script:Asked | Where-Object { $_ -like 'secret:*' }).Count | Should -Be 0 -Because 'no password of a deployment is asked for'
        @($script:Asked | Where-Object { $_ -like 'credential:*' }) | Should -Be @('credential: vCenter vcenter.example.test (for the checks of the VMs; no deployment is left, so nothing is handed to ovftool)')
        $c.VcCred.UserName | Should -Be 'administrator@vsphere.local'
    }
    It 'no child left, a deployed appliance with its local admin on: the admin password once, with no confirmation and no policy' {
        Reset-Keyboard @('weak')
        $c = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @() -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal) -VCenterCredential $script:Vc
        @($script:Asked) | Should -Be @('secret: admin password of the NEW appliances, as set at their deployment (used to sign in to them)')
        $c.AdminPlain | Should -Be 'weak' -Because 'the policy of a new password does not judge one which exists'
        $c.AdminSecure | Should -BeOfType [securestring]
        $c.RootPlain | Should -BeNullOrEmpty; $c.Launch | Should -BeFalse
        (Protect-Text 'the word weak here') | Should -Not -Match 'weak' -Because 'the password is registered for the mask'
    }
    It 'no child left: an admin password given is used without a question, and an empty answer stops before anything' {
        $c = Get-UagDeployCredentials -Plans @($script:PSaml) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:PSaml) -AdminPassword (Sec 'Sup3rSecretPw!') -VCenterCredential $script:Vc
        $script:Asked.Count | Should -Be 0
        $c.AdminPlain | Should -Be 'Sup3rSecretPw!'
        Reset-Keyboard
        { Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @() -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal) -VCenterCredential $script:Vc } | Should -Throw '*No admin password entered*'
    }
    It 'every row done: nothing at all is asked for' {
        $c = Get-UagDeployCredentials -Plans @($script:PLocal, $script:PUem) -ChildPlans @() -AdminPlans @() -OpenPlans @()
        $script:Asked.Count | Should -Be 0
        $c.VcCred | Should -BeNullOrEmpty; $c.Launch | Should -BeFalse
    }
    It 'a child left for one row: root and admin as before, the UEM password only for the kinds of the rows to deploy' {
        Reset-Keyboard @('Root1234!', 'Root1234!', 'Sup3rSecretPw!', 'Sup3rSecretPw!')
        $c = Get-UagDeployCredentials -Plans @($script:PLocal, $script:PUem) -ChildPlans @($script:PLocal) -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal, $script:PUem) -VCenterCredential $script:Vc
        $c.Launch | Should -BeTrue
        $c.RootPlain | Should -Be 'Root1234!'; $c.AdminPlain | Should -Be 'Sup3rSecretPw!'
        @($script:Asked | Where-Object { $_ -match 'UEM console password' }).Count | Should -Be 0 -Because 'the row with the UEM section is deployed already'
        @($script:Asked | Where-Object { $_ -match '^secret: Confirm ' }).Count | Should -Be 2 -Because 'a password set by this run is typed twice'
    }
    It 'without the three lists every plan counts for everything, as before 0.10.4' {
        Reset-Keyboard @('Root1234!', 'Root1234!', 'Sup3rSecretPw!', 'Sup3rSecretPw!', 'UemPw1234!')
        $c = Get-UagDeployCredentials -Plans @($script:PUem) -VCenterCredential $script:Vc
        $c.Launch | Should -BeTrue
        @($c.UemKinds) | Should -Be @('AirwatchTunnelGateway')
        $c.UemPlain['AirwatchTunnelGateway'] | Should -Be 'UemPw1234!'
        @($script:Asked | Where-Object { $_ -match 'for the checks of the VMs' }).Count | Should -Be 0
    }
    It 'with a child left the vCenter question names ovftool, as before' {
        Reset-Keyboard @('Root1234!', 'Root1234!', 'Sup3rSecretPw!', 'Sup3rSecretPw!')
        $null = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @($script:PLocal) -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal)
        @($script:Asked | Where-Object { $_ -like 'credential:*' }) | Should -Be @('credential: vCenter vcenter.example.test (handed to ovftool at launch, never written to the INI)')
    }
}

Describe 'A child is never launched with an empty password' {
    BeforeAll { $script:PUem = New-Plan 'UAG3' 'uem.ini'; $script:PLocal = New-Plan 'UAG1' 'local.ini' }
    AfterEach { Clear-UagChildEnvironment }
    It 'finds nothing missing in a full context, and names what is missing' {
        (Get-UagChildSecretGap -Plan $script:PUem -Context @{ RootPlain = 'r'; AdminPlain = 'a'; UemPlain = @{ AirwatchTunnelGateway = 'u' } }) | Should -BeNullOrEmpty
        (Get-UagChildSecretGap -Plan $script:PLocal -Context @{ RootPlain = 'r'; AdminPlain = 'a'; UemPlain = @{} }) | Should -BeNullOrEmpty
        $g = Get-UagChildSecretGap -Plan $script:PUem -Context @{ RootPlain = ''; AdminPlain = $null; UemPlain = @{} }
        $g | Should -Match 'this process holds no root, admin, UEM \[AirwatchTunnelGateway\] password for a deployment'
        $g | Should -Match 'nothing was shut down and nothing was deployed\. Run -Resume again'
    }
    It 'the environment of a child is not set without them' {
        { Set-UagChildEnvironment -Plan $script:PLocal -Context @{ DeployScriptPath = 'x'; RootPlain = ''; AdminPlain = ''; UemPlain = @{} } -IniPath 'x.ini' -TranscriptPath 't.txt' } | Should -Throw '*this process holds no root, admin password for a deployment*'
        $env:UAG_INI | Should -BeNullOrEmpty; $env:UAG_ROOT_PWD | Should -BeNullOrEmpty
        Set-UagChildEnvironment -Plan $script:PLocal -Context @{ DeployScriptPath = 'x'; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{} } -IniPath 'x.ini' -TranscriptPath 't.txt'
        $env:UAG_ROOT_PWD | Should -Be 'Root1234!'
    }
    It 'in a cycle the row fails before its shutdown stage: nothing is shut down, and the next resume deploys it' {
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode 'Cycle' -WorkbookPath (Join-Path $script:IniDir 'local.ini') -Rows @($script:PLocal.Row) -Parameters @{}
        $script:Stages = 0
        function Invoke-UagCycleStage { param($State, $Plan, $Stage) $script:Stages++ }
        $state = @{ Context = @{ RunDir = $run; RootPlain = ''; AdminPlain = ''; UemPlain = @{}; Total = 1 }; InPlace = $true; Windows = $false; LaunchesStopped = $false
                    Rows = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{}; Running = [System.Collections.Generic.List[object]]::new()
                    Block = [pscustomobject]@{ Index = 1; Members = @($script:PLocal) } }
        $out = Out-Lines { Invoke-UagCycleTopUp -State $state -Plan $script:PLocal }
        $script:Stages | Should -Be 0 -Because 'the test of the passwords comes before the shutdown stage'
        (Flat $out) | Should -Match '\[FAILED\] UAG1: this process holds no root, admin password for a deployment'
        $state.Outcomes['UAG1'] | Should -Be 'failed'
        @($state.Rows | Where-Object { $_.Step -eq 'deploy' -and $_.Result -eq 'failed' }).Count | Should -Be 1
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        [string]$st.steps.deploy.result | Should -Be 'failed'
        (Get-UagCycleRowStanding -State $st -InPlace $true -ImportAfterDeploy $false -ManualCutover $false -RenameOld $false).CreateLeft | Should -BeTrue -Because 'the next resume asks for the passwords and deploys the row'
    }
}

Describe 'The admin of the deployment asked for late, once (Get-UagNewAdminCredential)' {
    BeforeEach { Reset-Keyboard }
    It 'the one given, then the one of the run, without a question' {
        $given = [pscredential]::new('admin', (Sec 'given'))
        (Get-UagNewAdminCredential -Given $given -Target 'h.example.test').GetNetworkCredential().Password | Should -Be 'given'
        $script:UagNewAdminCredential = [pscredential]::new('admin', (Sec 'of-the-run'))
        (Get-UagNewAdminCredential -Target 'h.example.test').GetNetworkCredential().Password | Should -Be 'of-the-run'
        $script:Asked.Count | Should -Be 0
    }
    It 'on a console: one note, one question, kept for the run and registered for the mask' {
        Reset-Keyboard @('Sup3rSecretPw!')
        $out = Out-Lines { $script:C1 = Get-UagNewAdminCredential -Target 'uag5-adm.example.test'; $script:C2 = Get-UagNewAdminCredential -Target 'uag6-adm.example.test' }
        $script:C1.UserName | Should -Be 'admin'
        $script:C1.GetNetworkCredential().Password | Should -Be 'Sup3rSecretPw!'
        [object]::ReferenceEquals($script:C1, $script:C2) | Should -BeTrue
        @($script:Asked) | Should -Be @('secret: admin password of the NEW appliances, as set at their deployment')
        (Flat $out) | Should -Match '\[note\] the admin password of the new appliances is needed to sign in to uag5-adm\.example\.test, and this run has not asked for it \(no deployment was left when it started\)'
        (Protect-Text 'x Sup3rSecretPw! y') | Should -Not -Match 'Sup3rSecretPw'
    }
    It 'nobody to ask: nothing with no console and with -NoGuide; an empty answer is not asked for again' {
        $script:Interactive = $false
        (Get-UagNewAdminCredential -Target 'h.example.test') | Should -BeNullOrEmpty
        $script:Interactive = $true; $script:UagNoGuide = $true
        (Get-UagNewAdminCredential -Target 'h.example.test') | Should -BeNullOrEmpty
        $script:Asked.Count | Should -Be 0
        $script:UagNoGuide = $false
        $null = Out-Lines { $script:C1 = Get-UagNewAdminCredential -Target 'h.example.test'; $script:C2 = Get-UagNewAdminCredential -Target 'h.example.test' }
        $script:C1 | Should -BeNullOrEmpty; $script:C2 | Should -BeNullOrEmpty
        $script:Asked.Count | Should -Be 1 -Because 'an empty answer is the answer'
        (Get-UagNewAdminMissingText -Target 'h.example.test') | Should -Match 'Run -Resume on a console \(the password is asked for there\), or give -AdminPassword or -AdminSecretName'
    }
}

Describe 'The wait for a new appliance with no admin credential in the run (Wait-UagAdminApi)' {
    BeforeEach {
        Reset-Keyboard
        $script:Probe = 'redirect'; $script:Logins = 0
        function Invoke-UagRequest { param($Method, $Uri, $Headers, $ExpectContentType, $TimeoutSec, [switch]$SkipCertificateCheck)
            if ($script:Probe -eq 'redirect') { throw 'REDIRECT: 302 to https://uag5-adm.example.test:9443/saml2/authenticate' }
            throw 'HTTP 401 Unauthorized' }
        function Get-UagAuth { param($BaseUri, $Credential, $Mode, $TimeoutSec, [switch]$SkipCertificateCheck) $script:Logins++; return [pscustomobject]@{ Mode = 'JWT'; Pw = $Credential.GetNetworkCredential().Password } }
        function Invoke-UagAuthRequest { param($Auth, $Method, $Uri, $Accept, $ExpectContentType, $TimeoutSec) return [pscustomobject]@{ Content = '<x/>' } }
        function ConvertFrom-UagStats { param($Xml) return [pscustomobject]@{ Version = '26.09.0' } }
        function Close-UagAuth { param($Auth) }
    }
    It 'admin SAML on and the appliance redirects to its SAML login: up, with no question and no login' {
        $w = Wait-UagAdminApi -BaseUri 'https://uag5-adm.example.test:9443' -Credential $null -AdminSaml -TimeoutMinutes 1 -PollSeconds 1
        $w.Ok | Should -BeTrue; $w.Auth | Should -BeNullOrEmpty
        $script:Asked.Count | Should -Be 0; $script:Logins | Should -Be 0
    }
    It 'the local admin answers after all: one question on a console, then the login with the answer' {
        $script:Probe = 'challenge'; Reset-Keyboard @('Sup3rSecretPw!'); $script:Probe = 'challenge'
        $null = Out-Lines { $script:W = Wait-UagAdminApi -BaseUri 'https://uag5-adm.example.test:9443' -Credential $null -AdminSaml -TimeoutMinutes 1 -PollSeconds 1 }
        $script:W.Ok | Should -BeTrue; $script:W.LocalAdminActive | Should -BeTrue
        $script:W.Auth.Pw | Should -Be 'Sup3rSecretPw!'
        $script:Asked.Count | Should -Be 1; $script:Logins | Should -Be 1
    }
    It 'the local admin answers and nobody can be asked: the wait ends at once with the two ways out, not at its timeout' {
        $script:Probe = 'challenge'; $script:Interactive = $false
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $w = Wait-UagAdminApi -BaseUri 'https://uag5-adm.example.test:9443' -Credential $null -AdminSaml -TimeoutMinutes 5 -PollSeconds 30
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 10
        $w.Ok | Should -BeFalse
        $w.Last | Should -Match 'the admin password of the new appliances is needed to sign in to uag5-adm\.example\.test, and this run did not ask for it'
        $w.Last | Should -Match '-AdminPassword or -AdminSecretName'
        $script:Logins | Should -Be 0
    }
    It 'a credential given is used as before' {
        $script:Probe = 'challenge'
        $w = Wait-UagAdminApi -BaseUri 'https://uag5-adm.example.test:9443' -Credential ([pscredential]::new('admin', (Sec 'given'))) -TimeoutMinutes 1 -PollSeconds 1
        $w.Ok | Should -BeTrue; $w.Auth.Pw | Should -Be 'given'; $script:Asked.Count | Should -Be 0
    }
}

Describe 'The sign-in to a new appliance with its local admin on (Open-UagNewApplianceAuth)' {
    BeforeEach {
        Reset-Keyboard
        function Get-UagAuth { param($BaseUri, $Credential, $Mode, $TimeoutSec, [switch]$SkipCertificateCheck) return [pscustomobject]@{ Mode = $Mode; Pw = $Credential.GetNetworkCredential().Password } }
        $script:Plan = [pscustomobject]@{ Name = 'UAG5'; VerifyTarget = 'uag5-adm.example.test'; Port = 9443 }
    }
    It 'takes the admin of the deployment of the context, and asks late when the run holds none' {
        $ctx = @{ NewCredential = [pscredential]::new('admin', (Sec 'from-context')); Credential = $null; TimeoutSec = 15; SkipCertificateCheck = $false }
        (Open-UagNewApplianceAuth -Plan $script:Plan -Context $ctx -AdminSamlOn $false).Pw | Should -Be 'from-context'
        $script:Asked.Count | Should -Be 0
        Reset-Keyboard @('Sup3rSecretPw!')
        $null = Out-Lines { $script:A = Open-UagNewApplianceAuth -Plan $script:Plan -Context @{ NewCredential = $null; Credential = $null; TimeoutSec = 15; SkipCertificateCheck = $false } -AdminSamlOn $false }
        $script:A.Pw | Should -Be 'Sup3rSecretPw!'; $script:Asked.Count | Should -Be 1
    }
    It 'with nobody to ask the row gets the reason and the two ways out' {
        $script:Interactive = $false
        { Open-UagNewApplianceAuth -Plan $script:Plan -Context @{ NewCredential = $null; Credential = $null; TimeoutSec = 15; SkipCertificateCheck = $false } -AdminSamlOn $false } |
            Should -Throw '*the admin password of the new appliances is needed to sign in to uag5-adm.example.test*-AdminPassword or -AdminSecretName*'
    }
}
