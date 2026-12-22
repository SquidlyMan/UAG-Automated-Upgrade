# UAG-Automated-Deploy.ps1 0.11.6: a cycle and its secrets. One Describe per
# case:
# - Each appliance of a cycle is judged on its own ip0; a full URL in
#    healthCheckUrl had been probed as written for both.
# - The old half of a cut-over ends at a quiesce read which answers nothing:
#    no second browser sign-in, and the record of the un-quiesce is kept.
# - The sign-in warning holds for a resumed row with AuthMode SAML too, and
#    its sentences are true in every run.
# - -Redact, -AdminUIINI and -NoIni cannot change on a resume of an Export.
# - The warning of a replacement booting in service, with a reused prepared
#    INI on a resume.
# - A vault name comes back only from a run folder restricted to the current
#    user, and the name of the local admin secret is recorded once its read
#    succeeded.
# - One display form for a health URL in every line and record.
# Every web cmdlet is a stub or throws; nothing reaches a network, and the
# runs in a child process carry a prelude in which any web call throws.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    # No request of this file leaves the process: a call nobody stubbed fails loudly.
    function Invoke-WebRequest { throw 'STUB: no network in this test' }
    function Invoke-RestMethod { throw 'STUB: no network in this test' }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116f-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $script:GoodText = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    $script:SamlOn = "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n"
    # One INI per appliance n: its own VM name and addresses; -Quiesced boots it quiesced, -Saml turns admin SAML on.
    function Write-TestIni([string]$Leaf, [int]$N, [switch]$Quiesced, [switch]$Saml) {
        $t = $script:GoodText.Replace('name=UAG1', "name=UAG$N").Replace('ip0=192.0.2.10', "ip0=192.0.2.1$N").Replace('ip1=198.51.100.10', "ip1=198.51.100.1$N")
        # 0.11.20: the line end of the fixture as checked out (CRLF on Windows).
        if ($Quiesced) { $t = $t -replace '(?m)^\[General\](\r?\n)', '[General]$1quiesceMode=true$1' }
        if ($Saml) { $t += $script:SamlOn }
        $p = Join-Path $script:IniDir $Leaf
        [IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))
        return $p
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    # A plan of row n from an INI of this file, as main builds it (no preparation).
    function New-TestPlan([int]$N, [string]$Leaf, [hashtable]$Over = @{}) {
        $h = @{ Line = $N + 1; Name = "UAG$N"; Fqdn = "old$N.example.test"; IniFile = $Leaf }
        foreach ($k in $Over.Keys) { $h[$k] = $Over[$k] }
        return (Get-UagDeployPlan -Row (New-Row $h) -IniPath (Join-Path $script:IniDir $Leaf) -DeployDir $script:Pkg)
    }
    function New-Run([object[]]$Rows, [string]$Mode = 'Cycle', [hashtable]$Parameters = @{}) {
        $wb = Join-Path $script:Work 'fleet.csv'
        if (-not (Test-Path -LiteralPath $wb)) { [IO.File]::WriteAllText($wb, "Fqdn,Name`n") }
        return (Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode $Mode -WorkbookPath $wb -Rows $Rows -Parameters $Parameters)
    }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Texts($Items) { return @(@($Items) | ForEach-Object { "$($_.Prefix)$($_.Message)" }) }
    # The steps of a row as an earlier process left them: each named step ok, one failed.
    function Set-Steps([string]$Run, $Row, [string[]]$Ok, [string]$Failed = '') {
        foreach ($s in $Ok) { $null = Write-UagState -RunDir $Run -Row $Row -Step $s -Result 'ok' -Detail 'earlier' }
        if ($Failed) { $null = Write-UagState -RunDir $Run -Row $Row -State 'failed' -Step $Failed -Result 'failed' -Detail 'earlier' }
    }
    $null = Write-TestIni 'local1.ini' 1
    $null = Write-TestIni 'saml1.ini' 1 -Saml
    $null = Write-TestIni 'saml2.ini' 2 -Saml
    $null = Write-TestIni 'samlq1.ini' 1 -Saml -Quiesced
    $null = Write-TestIni 'samlq2.ini' 2 -Saml -Quiesced

    # The two appliances of a cycle row for the finish of a cycle: the system object per base URI,
    # the quiesce flag per base URI, the health answer per URL, and the log the assertions read.
    $script:NewBase = 'https://new.example.test:9443'; $script:OldBase = 'https://old.example.test:9443'
    $script:Sys = @{}; $script:Q = @{}; $script:Health = @{}
    $script:Log = [System.Collections.Generic.List[string]]::new()
    $script:NewAuth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:NewBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    $script:OldAuth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    $script:OldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.50' }
    # The stubs of the two appliances, dot-sourced by the Describes which run a finish.
    $script:ApplianceStubs = {
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $script:Log.Add("$Method $Uri")
            foreach ($b in @($script:Sys.Keys)) {
                if ($Uri -eq "$b/rest/v1/config/system") { $v = $script:Sys[$b]; if ($v -is [scriptblock]) { & $v }; return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = [string]$v } }
            }
            throw "STUB: unexpected $Method $Uri"
        }
        function Get-UagQuiesceMode { param([string]$Token) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("getq $b"); if ($script:Q.ContainsKey($b)) { return $script:Q[$b] }; return $null }
        function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("setq $b $($Enable.ToString().ToLower())"); $script:Q[$b] = $Enable }
        function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) return $null }
        function Test-UagHealthUrl {
            param([string]$Uri, [switch]$SkipCertificateCheck)
            $v = if ($script:Health.ContainsKey($Uri)) { $script:Health[$Uri] } else { 404 }
            if ($v -is [scriptblock]) { $v = & $v }
            $script:Log.Add("health $Uri $v")
            return [pscustomobject]@{ Status = [int]$v; Detail = "HTTP $v" }
        }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return $script:NewAuth }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return $script:OldAuth }
        function Close-UagAuth { param($Auth) }
    }
    # Each appliance answers on its own ip0 by its own quiesce flag (2609: 200 active, 503 quiesced).
    function Reset-Appliances([string]$NewSetting = '/favicon.ico', [bool]$NewQuiesced = $true) {
        $script:Log.Clear()
        $script:Sys = @{ $script:NewBase = ([ordered]@{ quiesceMode = $NewQuiesced; healthCheckUrl = $NewSetting } | ConvertTo-Json) }
        $script:Q = @{ $script:NewBase = $NewQuiesced; $script:OldBase = $false }
        $script:Health = @{}
        foreach ($u in 'https://192.0.2.10/favicon.ico', 'https://192.0.2.10/ping?m=1') { $script:Health[$u] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } } }
        foreach ($u in 'https://192.0.2.50/favicon.ico', 'https://192.0.2.50/ping?m=1') { $script:Health[$u] = { if ($script:Q[$script:OldBase]) { 503 } else { 200 } } }
    }
    # The export of the old appliance in a run folder, as the step export records it.
    function Write-OldExport([string]$Run, [string]$Setting = '/favicon.ico') {
        $dir = Join-Path (Join-Path $Run 'export') 'UAG1'
        $null = New-Item -ItemType Directory -Path $dir -Force
        $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
        $sys = [ordered]@{ uagName = 'UAG1'; quiesceMode = $false }
        if ($null -ne $Setting) { $sys['healthCheckUrl'] = $Setting }
        [IO.File]::WriteAllText($json, ([ordered]@{ systemSettings = $sys; generalSettings = [ordered]@{ ip0 = '192.0.2.50'; ip1 = '198.51.100.50' } } | ConvertTo-Json -Depth 5))
        return $json
    }
    # The replacement of the fixture INI: ip0 192.0.2.10, not quiesced; the old VM 'UAG1-OLD'.
    function New-FinishPlan([hashtable]$Over = @{}) {
        $h = @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'good-twonic.ini'; VmName = 'UAG1-OLD' }
        foreach ($k in $Over.Keys) { $h[$k] = $Over[$k] }
        return (Get-UagDeployPlan -Row (New-Row $h) -IniPath (Get-FixturePath 'ini/good-twonic.ini') -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    # A row past its second verification: the finish (in place) or the cut-over (side by side) is next.
    function New-FinishRun($Plan, [string]$Setting = '/favicon.ico') {
        $run = New-Run @($Plan.Row)
        $files = @(Write-OldExport $run $Setting)
        $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files $files
        foreach ($s in 'shutdown', 'deploy', 'verify', 'verify2') { $null = Write-UagState -RunDir $run -Row $Plan.Row -Step $s -Result 'ok' -Detail 'earlier' }
        $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'verified' -Extra @{ oldIdentity = $script:OldIdentity; oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
        return $run
    }
    # -CutoverWaitSeconds 0: a probe which does not answer as wanted fails at once (the stubbed sleep takes no time).
    function New-FinishCtx([string]$Run, [bool]$InPlace, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $Run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261124-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 0
                InPlace = $InPlace; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function Invoke-Finish($Plan, [hashtable]$Ctx) {
        $text = [System.Collections.Generic.List[string]]::new()
        $rows = . { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $true -Stage 'Finish' } 6>&1 3>&1 |
                ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord] -or $_ -is [System.Management.Automation.WarningRecord]) { $text.Add([string]$_) } else { $_ } }
        return [pscustomobject]@{ Rows = @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }); Lines = @($text); Flat = (Flat @($text)) }
    }
    # Every file of a run folder as one text, for the assertions on what a record must not hold.
    function Get-RunText([string]$Run) {
        return ((Get-ChildItem -LiteralPath $Run -Recurse -File | ForEach-Object { "### $($_.FullName)`n" + [IO.File]::ReadAllText($_.FullName) }) -join "`n")
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'in a cycle each appliance is judged on its own address' {
    BeforeAll { . $script:ApplianceStubs }
    It 'Resolve-UagCycleHealthProbe: a path on the ip0, the path and query of a full URL on the ip0, the default for a URL it cannot read' {
        $p = Resolve-UagCycleHealthProbe -Setting '/hc' -Ip0 '192.0.2.10'
        $p.Uri | Should -Be 'https://192.0.2.10/hc'; $p.FullUrl | Should -BeFalse; $p.Why | Should -Be ''
        (Resolve-UagCycleHealthProbe -Setting '' -Ip0 '192.0.2.10').Uri | Should -Be 'https://192.0.2.10/favicon.ico'
        foreach ($full in 'https://lb.example.test/ping?m=1', 'HTTPS://lb.example.test:8443/ping?m=1', 'http://probe:Hc-Pw-0116@lb.example.test/ping?m=1#top') {
            $f = Resolve-UagCycleHealthProbe -Setting $full -Ip0 '192.0.2.10'
            $f.Uri | Should -Be 'https://192.0.2.10/ping?m=1' -Because $full
            $f.FullUrl | Should -BeTrue; $f.Why | Should -Be ''
        }
        (Resolve-UagCycleHealthProbe -Setting 'https://lb.example.test' -Ip0 '2001:db8::10').Uri | Should -Be 'https://[2001:db8::10]/'
        $bad = Resolve-UagCycleHealthProbe -Setting 'https://' -Ip0 '192.0.2.10'
        $bad.Uri | Should -Be 'https://192.0.2.10/favicon.ico'; $bad.FullUrl | Should -BeFalse
        $bad.Why | Should -BeExactly 'the setting starts with http:// or https:// and is no URL this script can read'
        (Resolve-UagCycleHealthProbe -Setting 'https://lb.example.test/ping' -Ip0 '').Uri | Should -Be '' -Because 'no ip0, no URL: the host of the setting is never the fallback'
    }
    It 'both readers hand over a URL on the ip0 of the appliance for a full URL, and say so' {
        Reset-Appliances -NewSetting 'https://lb.example.test/ping?m=1'
        $n = Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10'
        $n.Uri | Should -Be 'https://192.0.2.10/ping?m=1'; $n.FullUrl | Should -BeTrue; $n.Read | Should -BeTrue; $n.Setting | Should -Be 'https://lb.example.test/ping?m=1'
        $plan = New-FinishPlan
        $run = New-FinishRun $plan 'https://lb.example.test/ping?m=1'
        $o = Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50'
        $o.Uri | Should -Be 'https://192.0.2.50/ping?m=1'; $o.FullUrl | Should -BeTrue; $o.Read | Should -BeTrue
        $n.Uri | Should -Not -Be $o.Uri -Because 'old and new never share one probe URL'
        # A path is no full URL, and a URL which cannot be read counts as not read, with the default.
        (Get-UagExportHealthUri -RunDir (New-FinishRun $plan '/hc') -Name 'UAG1' -Ip0 '192.0.2.50').FullUrl | Should -BeFalse
        $u = Get-UagExportHealthUri -RunDir (New-FinishRun $plan 'https://') -Name 'UAG1' -Ip0 '192.0.2.50'
        $u.Uri | Should -Be 'https://192.0.2.50/favicon.ico'; $u.Read | Should -BeFalse; $u.Setting | Should -Be ''
        (Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the export of the old appliance' = $u })) | Should -BeExactly 'healthCheckUrl not read from the export of the old appliance (the setting starts with http:// or https:// and is no URL this script can read); /favicon.ico, the default, is probed in place of what could not be read'
    }
    It 'Get-UagHealthFullUrlNote: nothing for paths, one note naming each full URL with its user information hidden' {
        $path = [pscustomobject]@{ Uri = 'https://192.0.2.10/hc'; Setting = '/hc'; Read = $true; Why = ''; FullUrl = $false }
        $new = [pscustomobject]@{ Uri = 'https://192.0.2.10/ping'; Setting = 'https://probe:Hc-Pw-0116@lb.example.test/ping'; Read = $true; Why = ''; FullUrl = $true }
        $old = [pscustomobject]@{ Uri = 'https://192.0.2.50/ping'; Setting = 'https://lb.example.test/ping'; Read = $true; Why = ''; FullUrl = $true }
        (Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = $path; 'the export of the old appliance' = $null })) | Should -Be ''
        (Get-UagHealthFullUrlNote -Reads $null) | Should -Be ''
        (Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = $new })) | Should -BeExactly "healthCheckUrl read from the new appliance ('https://***@lb.example.test/ping', probed as https://192.0.2.10/ping) is a full URL: a cycle judges each appliance on its own address, so only the path and query of the setting are probed, on the ip0 of the appliance; the host the setting names is not probed"
        (Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = $new; 'the export of the old appliance' = $old })) | Should -BeExactly "healthCheckUrl read from the new appliance ('https://***@lb.example.test/ping', probed as https://192.0.2.10/ping) and from the export of the old appliance ('https://lb.example.test/ping', probed as https://192.0.2.50/ping) is a full URL: a cycle judges each appliance on its own address, so only the path and query of the setting are probed, on the ip0 of the appliance; the host the setting names is not probed"
        # A result of 0.11.5 shape (no FullUrl) is no full URL.
        (Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = [pscustomobject]@{ Uri = 'x'; Setting = 'y'; Read = $true; Why = '' } })) | Should -Be ''
    }
    It 'side by side, one full URL on both appliances and a new appliance which never answers 200: the old appliance is not quiesced' {
        # After -ImportAfterDeploy both appliances hold the string of the old one.
        $full = 'https://uag-old.example.test/favicon.ico'
        Reset-Appliances -NewSetting $full
        # The name of the setting leads to the OLD appliance; the new appliance itself is sick.
        $script:Health[$full] = { if ($script:Q[$script:OldBase]) { 503 } else { 200 } }
        $script:Health['https://192.0.2.10/favicon.ico'] = 503
        $plan = New-FinishPlan
        $run = New-FinishRun $plan $full
        $o = Invoke-Finish $plan (New-FinishCtx $run $false)
        $o.Rows[-1] | Should -Be 'cutover:failed'
        $script:Q[$script:OldBase] | Should -BeFalse -Because 'the old appliance is never quiesced on a 200 the new one never gave'
        @($script:Log | Where-Object { $_ -like 'setq *' }) | Should -Be @("setq $($script:NewBase) false")
        @($script:Log | Where-Object { $_ -like "health $full*" }).Count | Should -Be 0 -Because 'the host the setting names is not probed'
        @($script:Log | Where-Object { $_ -like 'health *' } | Select-Object -Unique) | Should -Be @('health https://192.0.2.10/favicon.ico 503')
        $o.Flat | Should -Match ([regex]::Escape('[FAILED] cut-over: the new appliance did not answer 200 on https://192.0.2.10/favicon.ico within 0 s (HTTP 503); the old appliance was left active'))
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'failed'
    }
    It 'side by side, one full URL on both appliances, both healthy: each is probed on its own ip0, with one note on the console, in cutover.txt and in run.log' {
        $full = 'https://uag-old.example.test/ping?m=1'
        Reset-Appliances -NewSetting $full
        $plan = New-FinishPlan
        $run = New-FinishRun $plan $full
        $o = Invoke-Finish $plan (New-FinishCtx $run $false)
        $o.Rows[-1] | Should -Be 'cutover:ok'
        @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/ping?m=1 200', 'health https://192.0.2.50/ping?m=1 503')
        $note = "[note] healthCheckUrl read from the new appliance ('$full', probed as https://192.0.2.10/ping?m=1) and from the export of the old appliance ('$full', probed as https://192.0.2.50/ping?m=1) is a full URL: a cycle judges each appliance on its own address, so only the path and query of the setting are probed, on the ip0 of the appliance; the host the setting names is not probed"
        $o.Flat | Should -Match ([regex]::Escape($note))
        $o.Flat.IndexOf($note) | Should -BeLessThan $o.Flat.IndexOf('cut-over: un-quiesce') -Because 'the note stands before the line naming the URLs'
        $o.Flat | Should -Match ([regex]::Escape('cut-over: un-quiesce UAG1 and require 200 on https://192.0.2.10/ping?m=1, then quiesce old1.example.test and require 503 on https://192.0.2.50/ping?m=1'))
        (Flat @(Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/cutover.txt'))) | Should -Match ([regex]::Escape($note))
        (Flat @(Get-Content -LiteralPath (Join-Path $run 'run.log'))) | Should -Match ([regex]::Escape("cycle UAG1 cutover: $note"))
        $o.Flat | Should -Not -Match 'healthCheckUrl differs' -Because 'the two settings name one path'
    }
    It 'in place, a full URL naming a pool: the way into service is judged on the ip0 of the new appliance' {
        $vip = 'https://uag.example.test/favicon.ico'
        Reset-Appliances -NewSetting $vip
        # Another member of the pool answers 200 behind the name; the new appliance itself never does.
        $script:Health[$vip] = 200
        $script:Health['https://192.0.2.10/favicon.ico'] = 503
        $plan = New-FinishPlan
        $run = New-FinishRun $plan $vip
        $o = Invoke-Finish $plan (New-FinishCtx $run $true)
        $o.Rows[-1] | Should -Be 'cutover:failed'
        @($script:Log | Where-Object { $_ -like "health $vip*" }).Count | Should -Be 0
        $o.Flat | Should -Match ([regex]::Escape("[note] healthCheckUrl read from the new appliance ('$vip', probed as https://192.0.2.10/favicon.ico) is a full URL:"))
        $o.Flat | Should -Not -Match 'in service: UAG1 answers 200'
        # Healthy on its own address: in service, and the record names the URL probed.
        Reset-Appliances -NewSetting $vip
        $run2 = New-FinishRun $plan $vip
        $o2 = Invoke-Finish $plan (New-FinishCtx $run2 $true)
        $o2.Rows[-1] | Should -Be 'cutover:ok'
        $o2.Flat | Should -Match ([regex]::Escape("[done] UAG1: in service: UAG1 answers 200 on https://192.0.2.10/favicon.ico; the old VM 'UAG1-OLD' stays powered off as the rollback"))
        (Flat @(Get-Content -LiteralPath (Join-Path $run2 'run.log'))) | Should -Match ([regex]::Escape("cycle UAG1 into-service: [note] healthCheckUrl read from the new appliance ('$vip', probed as https://192.0.2.10/favicon.ico) is a full URL:"))
    }
    Context 'the drain before an in-place shutdown' {
        BeforeAll {
            $script:Vms = @{}
            function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) return [pscustomobject]@{ VcHost = 'vc.example.test'; Port = 443; Token = 'tok' } }
            function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
            function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($script:Vms.ContainsKey($Name)) { return @([pscustomobject]@{ name = $Name; vm = $script:Vms[$Name].Id; power_state = $script:Vms[$Name].State }) }; return @() }
            function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { return [pscustomobject]@{ vm = $VmId; name = $k; power_state = $script:Vms[$k].State } } } }
            function Stop-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds) foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { $script:Vms[$k].State = 'POWERED_OFF' } }; return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") } }
            function Test-UagAddressInUse { param([string]$Address) return @() }
            $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
        }
        It 'a full URL in the export: the 503 is awaited on the ip0 of the old appliance, with one line' {
            $full = 'https://probe:Hc-Pw-0116@uag.example.test/ping?m=1'
            Reset-Appliances; $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' } }
            $plan = New-FinishPlan; $run = New-Run @($plan.Row)
            $json = Write-OldExport $run $full
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            $ctx = @{ RunDir = $run; VcCred = $script:VcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                      InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 20; CutoverWaitSeconds = 0; NoAddressProbe = $true }
            $lines = Out-Lines { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldIdentity }
            $script:Sd.Ok | Should -BeTrue
            @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.50/ping?m=1 503')
            $note = "old1.example.test: healthCheckUrl read from the export of the old appliance ('https://***@uag.example.test/ping?m=1', probed as https://192.0.2.50/ping?m=1) is a full URL:"
            (Flat $lines) | Should -Match ([regex]::Escape($note))
            (Flat $lines) | Should -Match ([regex]::Escape('old1.example.test: https://192.0.2.50/ping?m=1 answered 503 after'))
            (Flat @(Get-Content -LiteralPath (Join-Path $run 'run.log'))) | Should -Match ([regex]::Escape($note)) -Because 'the lines of the shutdown go to run.log'
            # The password of the setting is in no line of the step and in no record but the export itself.
            (Flat $lines) | Should -Not -Match 'Hc-Pw-0116'
            foreach ($f in @(Get-ChildItem -LiteralPath $run -Recurse -File | Where-Object { $_.FullName -ne $json })) { [IO.File]::ReadAllText($f.FullName) | Should -Not -Match 'Hc-Pw-0116' -Because $f.Name }
        }
    }
    It 'Invoke-UagCutover: one URL for both appliances stops the cut-over before anything is changed' {
        Reset-Appliances
        $said = [System.Collections.Generic.List[string]]::new()
        foreach ($pair in @(@('https://192.0.2.10/favicon.ico', 'https://192.0.2.10/favicon.ico'), @('https://LB.example.test/favicon.ico', 'https://lb.example.test:443/favicon.ico'))) {
            $script:Log.Clear(); $said.Clear()
            $co = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $pair[0] -OldAuth $script:OldAuth -OldHealthUri $pair[1] -TimeoutSeconds 0 -OnLine { param($l) $said.Add($l) }
            $co.Ok | Should -BeFalse; $co.NewQuiesced | Should -BeNullOrEmpty; $co.OldQuiesced | Should -BeNullOrEmpty
            @($script:Log) | Should -Be @() -Because 'no quiesce state is read or written, and nothing is probed'
            $co.Detail | Should -BeExactly "both appliances would be judged on one URL ($($pair[0])): the 200 of the new appliance and the 503 of the old one could not be told apart, so nothing was changed and the old appliance stays active. The cut-over by quiesce needs an address of its own for each appliance: check ip0 in the INI of the replacement against the ip0 the old appliance reports"
            @($said) | Should -Be @("cut-over stopped: both appliances would be judged on one URL ($($pair[0])); nothing was changed")
            @($co.Lines) | Should -Be @($said)
        }
        $script:Q[$script:NewBase] | Should -BeTrue; $script:Q[$script:OldBase] | Should -BeFalse
        # Two URLs, and the way into service of one appliance (no old URL), go on as before.
        (Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $null -OldHealthUri '' -TimeoutSeconds 0).Ok | Should -BeTrue
        Reset-Appliances
        (Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $script:OldAuth -OldHealthUri 'https://192.0.2.50/favicon.ico' -TimeoutSeconds 0).Ok | Should -BeTrue
    }
    It 'the three probes of a cycle take the URL from the two readers; check 6 and the service step of a Deploy keep Get-UagHealthUri' {
        $i = [IO.File]::ReadAllText($script:Script)
        # The script holds three builders of a health URL: the cycle's one (Resolve-UagCycleHealthProbe),
        # check 6 (Test-UagDeployed) and the service step of a Deploy (Invoke-UagDeployService).
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($i, [ref]$null, [ref]$null)
        $builders = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Body.Extent.Text -match 'Get-UagHealthUri -Ip0 ' }, $true) | ForEach-Object { $_.Name } | Sort-Object)
        ($builders -join ',') | Should -Be 'Invoke-UagDeployService,Resolve-UagCycleHealthProbe,Test-UagDeployed' -Because 'in a cycle only Resolve-UagCycleHealthProbe builds a health URL'
        @([regex]::Matches($i, 'Get-UagHealthFullUrlNote -Reads ')).Count | Should -Be 3 -Because 'the drain, the in-place finish and the cut-over side by side each say the note'
        (Get-Command Resolve-UagCycleHealthProbe).Definition | Should -Match 'Get-UagHealthUri -Ip0 \$Ip0 -HealthCheckUrl \$s'
        (Get-UagHealthUri -Ip0 '192.0.2.30' -HealthCheckUrl 'https://lb.example.test/favicon.ico') | Should -Be 'https://lb.example.test/favicon.ico' -Because 'the reader of check 6 is unchanged (one appliance)'
    }
}

Describe 'the old half of a cut-over ends at a quiesce read which answers nothing' {
    Context 'the real quiesce functions and the real session, the wire and the browser as stubs' {
        BeforeAll {
            # Side by side, a row with AuthMode SAML whose session on the OLD
            # appliance expired by the cut-over, and nobody finishes the sign-in.
            $script:C3New = 'https://192.0.2.10:9443'; $script:C3Old = 'https://old1.example.test:9443'
            $script:C3Q = @{}
            $script:C3Log = [System.Collections.Generic.List[string]]::new()
            $script:SignIns = [System.Collections.Generic.List[string]]::new()
            function Invoke-UagRequest {
                param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
                if ($Uri -like "$($script:C3Old)/*") { $script:C3Log.Add("$Method $Uri -> 401"); throw 'HTTP 401 Unauthorized' }
                if ($Uri -eq "$($script:C3New)/rest/v1/config/system") {
                    if ($Method -eq 'PUT') { $script:C3Q[$script:C3New] = [bool](($Body | ConvertFrom-Json).quiesceMode); $script:C3Log.Add("PUT $Uri quiesceMode=$($script:C3Q[$script:C3New])"); return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = '{}' } }
                    $script:C3Log.Add("GET $Uri")
                    return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = ([ordered]@{ quiesceMode = $script:C3Q[$script:C3New]; uagName = 'UAG1' } | ConvertTo-Json) }
                }
                throw "STUB: unexpected $Method $Uri"
            }
            function Get-UagSamlSession {
                param([string]$HostName, [int]$Port, [string]$Browser, [switch]$SkipCertificateCheck, [string]$LiftedLead)
                $script:SignIns.Add($HostName)
                throw 'SAML authentication was not completed within 5 minutes.'
            }
            function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) return $null }
            function Test-UagHealthUrl { param([string]$Uri, [switch]$SkipCertificateCheck) $v = if ($Uri -like 'https://192.0.2.10/*') { if ($script:C3Q[$script:C3New]) { 503 } else { 200 } } else { 200 }; $script:C3Log.Add("health $Uri $v"); return [pscustomobject]@{ Status = [int]$v; Detail = "HTTP $v" } }
            $script:C3Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Placeholder-not-a-secret' -AsPlainText -Force))
            function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return (Get-UagAuth -BaseUri $script:C3New -Credential $script:C3Cred -Mode Basic) }
            function Close-UagAuth { param($Auth) }
        }
        It 'one browser sign-in, the lines of the new appliance in cutover.txt, and the record of the un-quiesce kept' {
            $script:C3Q = @{ $script:C3New = $true }; $script:C3Log.Clear(); $script:SignIns.Clear()
            $plan = New-FinishPlan @{ AuthMode = 'SAML'; VmName = '' }
            $run = New-FinishRun $plan
            $ctx = New-FinishCtx $run $false @{ Credential = $script:C3Cred; NewCredential = $script:C3Cred
                                                SamlSessions = @{ 'UAG1' = @{ Kind = 'cookie'; Headers = @{ Cookie = 'JSESSIONID=stale'; 'X-XSRF-TOKEN' = 'stale' } } } }
            $o = Invoke-Finish $plan $ctx
            $o.Rows[-1] | Should -Be 'cutover:failed'
            @($script:SignIns) | Should -Be @('old1.example.test') -Because 'the quiesce read tried the one re-login of the step; the write is not reached'
            @($script:C3Log | Where-Object { $_ -like "*$($script:C3Old)*" }) | Should -Be @("GET $($script:C3Old)/rest/v1/config/system -> 401")
            $detail = 'the new appliance is in service (200 on https://192.0.2.10/favicon.ico); the old appliance did not answer the quiesce read (GET /rest/v1/config/system: SAML authentication was not completed within 5 minutes.), so it was not quiesced and both appliances serve. A -Resume of the run reads both quiesce states and finishes the cut-over'
            $o.Flat | Should -Match ([regex]::Escape("[FAILED] cut-over: $detail"))
            $o.Flat | Should -Match ([regex]::Escape('old appliance: quiesceMode not read (GET /rest/v1/config/system); not quiesced, so both appliances serve'))
            $ev = @(Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/cutover.txt'))
            $ev[0] | Should -Match '^# UAG1 cut-over FAILED at '
            @($ev | Select-Object -Skip 1) | Should -Be @(
                'new appliance: quiesceMode set to false',
                'new appliance: overall status not read from the stats (advisory; the flag is set, the health URL decides)',
                'new appliance: https://192.0.2.10/favicon.ico answered 200 after 0 s (in service)',
                'old appliance: quiesceMode not read (GET /rest/v1/config/system); not quiesced, so both appliances serve',
                $detail)
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.state | Should -Be 'failed'
            [bool]$st.quiesce.cleared | Should -BeTrue -Because 'the new appliance was un-quiesced, and the record says so'
            [bool]$st.quiesce.oldQuiesced | Should -BeFalse
            [string]$st.steps.cutover.detail | Should -Be $detail
            $script:C3Q[$script:C3New] | Should -BeFalse
        }
    }
    Context 'the function alone' {
        BeforeAll { . $script:ApplianceStubs }
        It 'a quiesce read of the old appliance which answers nothing: Ok false, the lines so far, nothing written to it' {
            Reset-Appliances
            $script:Q.Remove($script:OldBase)
            $said = [System.Collections.Generic.List[string]]::new()
            $co = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $script:OldAuth -OldHealthUri 'https://192.0.2.50/favicon.ico' -TimeoutSeconds 0 -OnLine { param($l) $said.Add($l) }
            $co.Ok | Should -BeFalse; $co.NewQuiesced | Should -BeFalse; $co.OldQuiesced | Should -BeNullOrEmpty
            @($script:Log | Where-Object { $_ -like "*$($script:OldBase)*" }) | Should -Be @("getq $($script:OldBase)") -Because 'no write follows a read which answered nothing'
            @($co.Lines)[-1] | Should -BeExactly 'old appliance: quiesceMode not read (GET /rest/v1/config/system); not quiesced, so both appliances serve'
            @($co.Lines) | Should -Be @($said)
            $co.Detail | Should -BeExactly 'the new appliance is in service (200 on https://192.0.2.10/favicon.ico); the old appliance did not answer the quiesce read (GET /rest/v1/config/system), so it was not quiesced and both appliances serve. A -Resume of the run reads both quiesce states and finishes the cut-over'
        }
        It 'an exception of the old half is caught: the result says what was done, and the lines survive' {
            Reset-Appliances
            function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("setq $b $($Enable.ToString().ToLower())"); if ($b -eq $script:OldBase) { throw 'HTTP 500: PUT https://old.example.test:9443/rest/v1/config/system failed.' }; $script:Q[$b] = $Enable }
            $co = $null
            { $script:Co3 = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $script:OldAuth -OldHealthUri 'https://192.0.2.50/favicon.ico' -TimeoutSeconds 0 } | Should -Not -Throw
            $co = $script:Co3
            $co.Ok | Should -BeFalse; $co.NewQuiesced | Should -BeFalse; $co.OldQuiesced | Should -BeNullOrEmpty
            @($co.Lines)[0] | Should -Be 'new appliance: quiesceMode set to false'
            @($co.Lines)[-1] | Should -BeExactly 'old appliance: the cut-over stopped here (HTTP 500: PUT https://old.example.test:9443/rest/v1/config/system failed.)'
            $co.Detail | Should -BeExactly 'the new appliance is in service (200 on https://192.0.2.10/favicon.ico); the quiesce of the old appliance failed (HTTP 500: PUT https://old.example.test:9443/rest/v1/config/system failed.); whether it took is not known, so check its quiesce state in the Admin UI: unless it is quiesced both appliances serve. A -Resume of the run reads both quiesce states and finishes the cut-over'
            $script:UagLiftedAuth | Should -BeNullOrEmpty -Because 'the session of the lifted functions is cleared at every end'
            # After the write: the wait for the 503 fails with an exception; the old appliance is quiesced by then.
            . $script:ApplianceStubs
            Reset-Appliances
            function Wait-UagHealthStatus { param([string]$Uri, [int]$Want, [int]$TimeoutSeconds, [int]$PollSeconds, [switch]$SkipCertificateCheck) if ($Want -eq 503) { throw 'the probe broke' }; return [pscustomobject]@{ Ok = $true; Status = 200; Detail = 'HTTP 200'; Seconds = 0 } }
            $co2 = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $script:OldAuth -OldHealthUri 'https://192.0.2.50/favicon.ico' -TimeoutSeconds 0
            $co2.Ok | Should -BeFalse; $co2.OldQuiesced | Should -BeTrue
            $co2.Detail | Should -BeExactly 'the new appliance is in service (200 on https://192.0.2.10/favicon.ico); the old appliance is quiesced (quiesceMode true), and the wait for its 503 failed (the probe broke): check its quiesce state in the Admin UI. A -Resume of the run reads both quiesce states and finishes the cut-over'
        }
        It 'the adapted read keeps why it failed, for the caller which says it' {
            function Invoke-UagLiftedGet { param([string]$Path, [string]$Accept, [string]$ExpectContentType) throw 'HTTP 503: GET https://old.example.test:9443/rest/v1/config/system failed.' }
            $real = Get-ScriptFunctionScriptBlock $script:Script
            $text = [regex]::Match($real.ToString(), '(?s)function Get-UagQuiesceMode \{.*?\n\}').Value
            . ([scriptblock]::Create($text))
            $script:UagQuiesceReadError = ''
            (Get-UagQuiesceMode -Token '') | Should -BeNullOrEmpty
            $script:UagQuiesceReadError | Should -Be 'HTTP 503: GET https://old.example.test:9443/rest/v1/config/system failed.'
        }
    }
}

Describe 'one display form for a health URL in every line and record' {
    BeforeAll {
        $script:Hc = 'https://probe:Hc-Secret-77@lb.example.test/healthz'
        $script:HcShown = 'https://***@lb.example.test/healthz'
    }
    Context 'Invoke-UagCutover with the real probe' {
        BeforeAll {
            . $script:ApplianceStubs
            # The real Test-UagHealthUrl: the guard answers, or fails with a message naming the URL.
            $realText = [regex]::Match((Get-ScriptFunctionScriptBlock $script:Script).ToString(), '(?s)function Test-UagHealthUrl \{.*?\n\}').Value
            . ([scriptblock]::Create($realText))
            $script:HcStatus = 200
            $script:HcSent = [System.Collections.Generic.List[string]]::new()
            function Invoke-UagRequest {
                param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
                $script:HcSent.Add("$Method $Uri")
                if ($script:HcStatus -eq 200) { return [pscustomobject]@{ StatusCode = 200; ContentType = 'image/x-icon'; Content = 'ico' } }
                throw "HTTP $($script:HcStatus): $Method $Uri failed."
            }
        }
        It 'on a 200: the lines, the lines of -OnLine and the Detail hide the user information; the request keeps the URL' {
            Reset-Appliances; $script:HcStatus = 200; $script:HcSent.Clear()
            $said = [System.Collections.Generic.List[string]]::new()
            $co = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:Hc -OldAuth $null -TimeoutSeconds 0 -OnLine { param($l) $said.Add($l) }
            $co.Ok | Should -BeTrue
            @($script:HcSent) | Should -Be @("GET $($script:Hc)") -Because 'the probe goes to the URL as the appliance holds it'
            @($co.Lines)[-1] | Should -BeExactly "new appliance: $($script:HcShown) answered 200 after 0 s (in service)"
            foreach ($t in @($co.Lines) + @($said) + @([string]$co.Detail)) { $t | Should -Not -Match 'Hc-Secret-77|probe:' }
        }
        It 'on a 503: the URL stands twice in the failure, once in the message of the guard, and is hidden both times' {
            Reset-Appliances; $script:HcStatus = 503; $script:HcSent.Clear()
            $said = [System.Collections.Generic.List[string]]::new()
            $co = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:Hc -OldAuth $null -TimeoutSeconds 0 -OnLine { param($l) $said.Add($l) }
            $co.Ok | Should -BeFalse
            $co.Detail | Should -BeExactly "the new appliance did not answer 200 on $($script:HcShown) within 0 s (HTTP 503: GET $($script:HcShown) failed.); the old appliance was left active"
            @($co.Lines)[-1] | Should -BeExactly "new appliance: $($script:HcShown) answered HTTP 503: GET $($script:HcShown) failed. after 0 s, 200 required; the old appliance stays active"
            foreach ($t in @($co.Lines) + @($said) + @([string]$co.Detail)) { $t | Should -Not -Match 'Hc-Secret-77|probe:' }
            (Test-UagHealthUrl -Uri $script:Hc).Detail | Should -BeExactly "HTTP 503: GET $($script:HcShown) failed."
            (Test-UagHealthUrl -Uri $script:Hc).Status | Should -Be 503
        }
        It 'the old appliance: its URL in the line of the 503 and in the Detail of a 503 which does not come' {
            Reset-Appliances; $script:HcStatus = 200
            $old = 'https://mon:Old-Pw-77@192.0.2.50/favicon.ico'
            $co = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri 'https://192.0.2.10/favicon.ico' -OldAuth $script:OldAuth -OldHealthUri $old -TimeoutSeconds 0
            $co.Ok | Should -BeFalse -Because 'the stub answers 200 where 503 is wanted'
            $co.Detail | Should -BeExactly 'both appliances answer: the old one did not answer 503 on https://***@192.0.2.50/favicon.ico within 0 s (HTTP 200); check its quiesce state in the Admin UI'
            foreach ($t in @($co.Lines) + @([string]$co.Detail)) { $t | Should -Not -Match 'Old-Pw-77' }
        }
    }
    Context 'check 6 and the service step of a Deploy' {
        BeforeAll {
            $script:Calls6 = [System.Collections.Generic.List[string]]::new()
            $script:Hc6Status = 200
            function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
                $script:Calls6.Add("$Method $Uri")
                if ("$Uri" -match 'monitor/stats$') { return (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')) }
                if ("$Uri" -match 'config/system$') { return (New-StubResponse -Content '{"uagName":"UAG1","quiesceMode":false}') }
                if ("$Uri" -like 'https://*lb.example.test/healthz') { if ($script:Hc6Status -eq 200) { return (New-StubResponse -ContentType 'image/x-icon' -Content 'ico') }; throw (New-StubHttpError -StatusCode $script:Hc6Status) }
                throw "STUB: unexpected $Method $Uri" }
            $script:Auth6 = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null }
            $script:Expected6 = @{ Release = ''; Services = @(); Quiesce = $false; Ip0 = '192.0.2.30'; HealthCheckUrl = $script:Hc }
        }
        It 'check 6 prints and records the URL with its user information hidden, on a pass and on a failure' {
            foreach ($status in 200, 503) {
                $script:Hc6Status = $status; $script:Calls6.Clear()
                $dir = Join-Path $script:Work ("c6-" + [guid]::NewGuid().ToString('n'))
                $r = Test-UagDeployed -Auth $script:Auth6 -Dir $dir -Expected $script:Expected6 -PollSeconds 0 -ServiceWaitSeconds 0
                $c6 = @($r.Checks | Where-Object { $_.Number -eq 6 })[0]
                $c6.Result | Should -Be $(if ($status -eq 200) { 'ok' } else { 'failed' })
                $c6.Detail | Should -Match ('^' + [regex]::Escape($script:HcShown) + ' answered ')
                @($script:Calls6 | Where-Object { $_ -like '*healthz' }) | Should -Be @("GET $($script:Hc)") -Because 'check 6 keeps the URL the appliance holds for its request (older behavior, one appliance)'
                (Flat (Get-UagCheckLines -Checks @($r.Checks))) | Should -Not -Match 'Hc-Secret-77'
                foreach ($f in @(Get-ChildItem -LiteralPath $dir -File)) { [IO.File]::ReadAllText($f.FullName) | Should -Not -Match 'Hc-Secret-77' -Because "$($f.Name) at HTTP $status" }
                (Get-Content -LiteralPath (Join-Path $dir 'health.txt'))[0] | Should -BeExactly $script:HcShown
            }
        }
        It 'the worker list of -Mode Verify names the function check 6 prints the URL through' {
            $h = [IO.File]::ReadAllText($script:Script)
            $m = [regex]::Match($h, "(?s)\`$fns = @\('Initialize-UiStyle', 'Get-WrappedLines'.*?\+ \`$script:UagLiftedFunctionNames")
            $m.Success | Should -BeTrue
            $m.Value | Should -Match "'Hide-UagUrlUserInfo'" -Because 'a parallel worker defines only the functions named to it'
            (Get-Command Test-UagDeployed).Definition | Should -Match 'Hide-UagUrlUserInfo -Text \$uri -Value'
            (Get-Command Test-UagHealthUrl).Definition | Should -Match 'Hide-UagUrlUserInfo -Text '
        }
        It 'the service step of a Deploy: its line, its Detail and into-service.txt hide the user information' {
            $script:Sv = [System.Collections.Generic.List[string]]::new()
            function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return [pscustomobject]@{ BaseUri = 'https://192.0.2.10:9443'; Mode = 'Basic' } }
            function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; healthCheckUrl = $script:Hc }; generalSettings = [pscustomobject]@{ ip0 = '192.0.2.10'; ip1 = '198.51.100.10' } } } }
            function Get-UagVerifyExpectation { param($Settings, [string]$IniPath, [string]$ExpectRelease, $RowIni, [switch]$InService) return [pscustomobject]@{ Line = 'expecting in service'; Expected = @{}; Intent = $null } }
            function Get-UagCheckVCenter { param($Plan, $Context) return $null }
            function Test-UagDeployed { param($Auth, [string]$Dir, $Expected, $Intent, $Settings, $VCenter, [int]$PollSeconds, [int]$ServiceWaitSeconds, [switch]$SkipCertificateCheck) [IO.File]::WriteAllText((Join-Path $Dir 'checks.json'), '[]'); return [pscustomobject]@{ Ok = $true; Checks = @([pscustomobject]@{ Number = 6; Name = 'health'; Result = 'ok'; Detail = '200'; Evidence = '' }) } }
            function Get-UagCheckLines { param($Checks) return @('[ok] 6. health') }
            function Close-UagAuth { param($Auth) }
            function Invoke-UagCutover {
                param($NewAuth, [string]$NewHealthUri, $OldAuth, [string]$OldHealthUri, [int]$TimeoutSeconds, [switch]$SkipCertificateCheck, [scriptblock]$OnLine, [string]$LiftedLead)
                $script:Sv.Add("cutover $NewHealthUri")
                return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $null; Lines = @('new appliance: quiesceMode set to false'); Detail = 'new appliance in service' }
            }
            $plan = New-TestPlan 1 'local1.ini'
            $run = New-Run @($plan.Row) 'Deploy'
            foreach ($s in 'deploy', 'verify') { $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step $s -Result 'ok' -Detail 'earlier' }
            $ctx = @{ RunDir = $run; Credential = $null; BootTimeoutMinutes = 1; BootPollSeconds = 1; TimeoutSec = 5; SkipCertificateCheck = $true; ExpectRelease = ''; VerifyPollSeconds = 1; Browser = ''; IntoService = $true; CutoverWaitSeconds = 240 }
            $text = Flat (Out-Lines { $script:SvRows = @(Invoke-UagDeployService -Plan $plan -Context $ctx) })
            @($script:Sv) | Should -Be @("cutover $($script:Hc)") -Because 'the probe keeps the URL the appliance holds'
            $text | Should -Match ([regex]::Escape("into service: un-quiesce UAG1 and require 200 on $($script:HcShown) within 240 s"))
            $script:SvRows[0].Result | Should -Be 'ok'
            $script:SvRows[0].Detail | Should -Match ('^' + [regex]::Escape("in service: quiesceMode false, 200 on $($script:HcShown); every check passed"))
            $text | Should -Not -Match 'Hc-Secret-77'
            (Get-RunText $run) | Should -Not -Match 'Hc-Secret-77' -Because 'into-service.txt, the state file and run.log hold the display form'
            (Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/service/into-service.txt') -Raw) | Should -Match ([regex]::Escape("health URL: $($script:HcShown)"))
        }
    }
    Context 'a cycle whose appliances hold a full URL with user information' {
        BeforeAll { . $script:ApplianceStubs }
        It 'side by side: no console line, no line of cutover.txt, run.log or the state file carries it' {
            Reset-Appliances -NewSetting $script:Hc
            $script:Health['https://192.0.2.10/healthz'] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } }
            $script:Health['https://192.0.2.50/other'] = { if ($script:Q[$script:OldBase]) { 503 } else { 200 } }
            $plan = New-FinishPlan
            $run = New-FinishRun $plan 'https://mon:Old-Pw-77@lb.example.test/other'
            $o = Invoke-Finish $plan (New-FinishCtx $run $false)
            $o.Rows[-1] | Should -Be 'cutover:ok'
            $o.Flat | Should -Not -Match 'Hc-Secret-77|Old-Pw-77'
            $o.Flat | Should -Match ([regex]::Escape("healthCheckUrl differs: the new appliance holds '$($script:HcShown)', the old appliance 'https://***@lb.example.test/other'"))
            $export = Join-Path $run 'export/UAG1/old1.example.test-settings-20261124-120000.json'
            foreach ($f in @(Get-ChildItem -LiteralPath $run -Recurse -File | Where-Object { $_.FullName -ne $export })) { [IO.File]::ReadAllText($f.FullName) | Should -Not -Match 'Hc-Secret-77|Old-Pw-77' -Because $f.Name }
        }
    }
}

Describe 'the admin SAML warning for a resumed row with AuthMode SAML the refusal no longer covers' {
    BeforeAll {
        # The standard row: AuthMode SAML, its INI turning admin SAML on and booting quiesced.
        $script:C2Saml = New-TestPlan 1 'samlq1.ini' @{ AuthMode = 'SAML'; VmName = 'UAG1-OLD' }
        $script:C2Jwt = New-TestPlan 1 'samlq1.ini' @{ AuthMode = 'JWT'; VmName = 'UAG1-OLD' }
        function G17([hashtable]$A) { return @(@(Get-UagRunPlanWarnings @A) | Where-Object { $_.Message -like "the replacement's INI turns admin SAML on*" }) }
        # The rows the refusal of a cycle with no console counts (main: $samlAhead).
        function Get-Refused($Plan, [string]$Run, [bool]$InPlace, [int]$Drain = 0, [bool]$Resuming = $true) {
            return @(Select-UagRowsForSamlLogin -Rows @($Plan.Row) -Mode 'Cycle' -RunDir $Run -Resuming $Resuming -InPlace $InPlace -DrainSeconds $Drain | Where-Object { $_.AuthMode -eq 'SAML' })
        }
        $script:C2Warn = "row 2 [UAG1]: the replacement's INI turns admin SAML on, so the run signs in to it through a browser at its verification, after its deployment; with no console the sign-in cannot open, so the row stops there, its old VM shut down by then and its addresses out of service, until a -Resume of the run at a console signs in. The run is not refused: the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError"
        $script:C2Line = 'with no console the replacement of UAG1 stops after its deployment, at its verification: its INI turns admin SAML on, so the run signs in to it through a browser, at a console; in place its old VM is shut down by then. A -Resume of the run at a console signs in and finishes it. The run is not refused: the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError'
    }
    It 'in place, past its export with no drain ahead: not refused, and warned as a JWT row is' {
        # Process 1 exported at a console and stopped before the shutdown.
        $run = New-Run @($script:C2Saml.Row)
        $null = Write-UagState -RunDir $run -Row $script:C2Saml.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'exported at a console'
        (Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $run -Name 'UAG1') -Mode 'Cycle' -InPlace $true) | Should -Be 'pastExport'
        @(Get-Refused $script:C2Saml $run $true).Count | Should -Be 0 -Because 'no sign-in on the old appliance is ahead, so the refusal does not fire'
        $a = @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; RunDir = $run; Console = $false; NoGuide = $false }
        (Texts (G17 $a)) | Should -Be @($script:C2Warn)
        (Get-UagCycleReplacementSamlLine -Plans @($script:C2Saml) -RunDir $run -InPlace $true) | Should -BeExactly $script:C2Line
        # The same state with AuthMode JWT: the same two texts.
        $a['Plans'] = @($script:C2Jwt)
        (Texts (G17 $a)) | Should -Be @($script:C2Warn)
        (Get-UagCycleReplacementSamlLine -Plans @($script:C2Jwt) -RunDir $run -InPlace $true) | Should -BeExactly $script:C2Line
        # After a failed child and a restore: the same.
        foreach ($s in 'shutdown') { $null = Write-UagState -RunDir $run -Row $script:C2Saml.Row -Step $s -Result 'ok' -Detail 'earlier' }
        $null = Write-UagState -RunDir $run -Row $script:C2Saml.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        $null = Write-UagState -RunDir $run -Row $script:C2Saml.Row -Step 'restore' -Result 'ok' -Detail 'powered on again'
        @(Get-Refused $script:C2Saml $run $true).Count | Should -Be 0
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; RunDir = $run; Console = $false; NoGuide = $false }).Count | Should -Be 1
    }
    It 'stays left out while the refusal covers it: a fresh run, a resume with nothing exported, a drain ahead, side by side' {
        # A fresh run: no run folder yet (the dry run), and the new run folder of an apply.
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; Console = $false; NoGuide = $false }).Count | Should -Be 0
        $fresh = New-Run @($script:C2Saml.Row)
        @(Get-Refused $script:C2Saml $fresh $true 0 $false).Count | Should -Be 1
        (Get-UagCycleReplacementSamlLine -Plans @($script:C2Saml) -RunDir $fresh -InPlace $true) | Should -Be ''
        # A resume with nothing exported.
        @(Get-Refused $script:C2Saml $fresh $true).Count | Should -Be 1
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; RunDir = $fresh; Console = $false; NoGuide = $false }).Count | Should -Be 0
        # Past its export with a drain ahead: the sign-in on the old appliance is still to come, and refused.
        $run = New-Run @($script:C2Saml.Row)
        $null = Write-UagState -RunDir $run -Row $script:C2Saml.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'exported at a console'
        @(Get-Refused $script:C2Saml $run $true 30).Count | Should -Be 1
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; RunDir = $run; DrainSeconds = 30; Console = $false; NoGuide = $false }).Count | Should -Be 0
        (Get-UagCycleReplacementSamlLine -Plans @($script:C2Saml) -RunDir $run -InPlace $true -DrainSeconds 30) | Should -Be ''
        # Side by side the old appliance is signed in to until the row is done: refused, not warned.
        @(Get-Refused $script:C2Saml $run $false).Count | Should -Be 1
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $false; RunDir = $run; Console = $false; NoGuide = $false }).Count | Should -Be 0
        # In every case a row is either refused or warned, never neither.
        foreach ($c in @(@($true, 0), @($true, 30), @($false, 0))) {
            $refused = @(Get-Refused $script:C2Saml $run $c[0] $c[1]).Count
            $warned = @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $c[0]; RunDir = $run; DrainSeconds = $c[1]; Console = $false; NoGuide = $false }).Count
            ($refused + $warned) | Should -Be 1 -Because "in place $($c[0]), drain $($c[1])"
        }
        # A row done is neither refused nor warned.
        $done = New-Run @($script:C2Saml.Row)
        $null = Write-UagState -RunDir $done -Row $script:C2Saml.Row -State 'done' -Step 'cutover' -Result 'ok' -Detail 'in service'
        @(Get-Refused $script:C2Saml $done $true).Count | Should -Be 0
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:C2Saml); InPlace = $true; RunDir = $done; Console = $false; NoGuide = $false }).Count | Should -Be 0
    }
    It 'main hands the drain of the run to the warning of the plan and to the line before the first block' {
        $m = [IO.File]::ReadAllText($script:Script)
        $at = $m.IndexOf('Get-UagRunPlanWarnings -Mode ')
        $m.Substring($at, 700) | Should -Match ([regex]::Escape("-DrainSeconds `$(if (`$Mode -eq 'Cycle' -and `$InPlace) { [int]`$DrainSeconds } else { 0 })"))
        $at2 = $m.IndexOf('Get-UagCycleReplacementSamlLine -Plans ')
        $m.Substring($at2, 400) | Should -Match ([regex]::Escape('-ManualCutover ([bool]$ManualCutover) -DrainSeconds $drainOfRun;'))
    }
}

Describe 'two sentences of the admin SAML warning are true in every run' {
    BeforeAll {
        $null = Write-TestIni 'samlq3.ini' 3 -Saml -Quiesced
        $null = Write-TestIni 'samlq4.ini' 4 -Saml -Quiesced
        function G17([hashtable]$A) { return @(@(Get-UagRunPlanWarnings @A) | Where-Object { $_.Message -like "the replacement's INI turns admin SAML on*" }) }
        $script:C7Head = "the replacement's INI turns admin SAML on, so the run signs in to it through a browser at"
        $script:C7Later = 'A row of a later block: the run does not reach it while a row before it stops the run'
    }
    It '(a) a side-by-side row continuing at its cut-over: the record of the old appliance decides the words' {
        $p = New-TestPlan 1 'samlq1.ini'
        $run = New-Run @($p.Row)
        Set-Steps $run $p.Row @('export', 'deploy', 'verify', 'verify2')
        # The cut-over failed after the old appliance was quiesced (its 503 did not come): the record says so.
        $null = Write-UagState -RunDir $run -Row $p.Row -State 'failed' -Step 'cutover' -Result 'failed' -Detail 'both appliances answer' -Extra @{ quiesce = @{ intended = $true; cleared = $true; oldQuiesced = $true } }
        (Get-UagCycleSignInStop -State (Get-UagState -RunDir $run -Name 'UAG1')).Next | Should -Be 'cutover'
        $a = @{ Mode = 'Cycle'; Plans = @($p); RunDir = $run; Console = $false; NoGuide = $false }
        (Texts (G17 $a)) | Should -Be @("row 2 [UAG1]: $($script:C7Head) its cut-over; with no console the sign-in cannot open, so the row stops there, the old appliance quiesced already (earlier in this run; its 503 was not confirmed), until a -Resume of the run at a console signs in. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError")
        # The cut-over failed before the old appliance was touched: it serves.
        $null = Write-UagState -RunDir $run -Row $p.Row -State 'failed' -Step 'cutover' -Result 'failed' -Detail 'no 200' -Extra @{ quiesce = @{ intended = $true; cleared = $false; oldQuiesced = $false } }
        @(Texts (G17 $a))[0] | Should -Match ([regex]::Escape('so the row stops there, the old appliance still serving, until a -Resume'))
        # In place the words on the old VM stand, whatever the record holds.
        @(Texts (G17 @{ Mode = 'Cycle'; Plans = @($p); RunDir = $run; InPlace = $true; Console = $false; NoGuide = $false }))[0] | Should -Not -Match 'quiesced already'
    }
    It '(b) the block key of a plan is the key Get-UagCycleBlocks gives it' {
        $plans = @((New-TestPlan 1 'samlq1.ini' @{ Pair = ' A ' }), (New-TestPlan 2 'samlq2.ini'), (New-TestPlan 3 'samlq3.ini' @{ Pair = 'A' }), (New-TestPlan 4 'samlq4.ini' @{ Pair = 'a' }))
        $keys = @($plans | ForEach-Object { Get-UagCycleBlockKey -Plan $_ })
        $keys | Should -Be @('pair A', 'row UAG2', 'pair A', 'pair a')
        $null = Get-UagCycleBlocks -Plans $plans
        @($plans | ForEach-Object { [string]$_.Block }) | Should -Be $keys
    }
    It '(b) with no console the line names the rows of the first block, and the rows of later blocks in one closing sentence' {
        # Two rows, two blocks, in place, a fresh run.
        $s1 = New-TestPlan 1 'samlq1.ini'; $s2 = New-TestPlan 2 'samlq2.ini'
        (Get-UagCycleReplacementSamlLine -Plans @($s1, $s2) -InPlace $true) | Should -BeExactly 'with no console the replacement of UAG1 stops after its deployment, at its verification: its INI turns admin SAML on, so the run signs in to it through a browser, at a console; in place its old VM is shut down by then. A -Resume of the run at a console signs in and finishes it. The run is not refused: the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError. The same sign-in waits for UAG2 in a later block, which the run does not reach while a row before it stops the run'
        # A block of two, then two blocks of one: the first block in full, the rest by name.
        $a1 = New-TestPlan 1 'samlq1.ini' @{ Pair = 'A' }; $a2 = New-TestPlan 2 'samlq2.ini' @{ Pair = 'A' }; $b3 = New-TestPlan 3 'samlq3.ini'; $c4 = New-TestPlan 4 'samlq4.ini'
        (Get-UagCycleReplacementSamlLine -Plans @($a1, $a2, $b3, $c4) -InPlace $false) | Should -BeExactly 'with no console the replacements of UAG1, UAG2 stop after their deployment, at their verification: each INI turns admin SAML on, so the run signs in to each replacement through a browser, at a console. A -Resume of the run at a console signs in and finishes them. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError. The same sign-in waits for UAG3, UAG4 in later blocks, which the run does not reach while a row before them stops the run'
        # A member of the first block listed behind another block is still of the first block.
        $rows = @(Get-UagCycleReplacementSamlPlans -Plans @($a1, $b3, $a2))
        @($rows | ForEach-Object { "$($_.Name)=$($_.Later)" }) | Should -Be @('UAG1=False', 'UAG3=True', 'UAG2=False')
        # The Order column decides which block runs first, whatever the order of the sheet (the plans of
        # a dry run come in sheet order): UAG3, Order 1, runs before UAG1 and UAG2, and the rows keep the order given.
        $o1 = New-TestPlan 1 'samlq1.ini' @{ Order = '2' }; $o2 = New-TestPlan 2 'samlq2.ini'; $o3 = New-TestPlan 3 'samlq3.ini' @{ Order = '1' }
        @(Get-UagCycleReplacementSamlPlans -Plans @($o1, $o2, $o3) | ForEach-Object { "$($_.Name)=$($_.Later)" }) | Should -Be @('UAG1=True', 'UAG2=True', 'UAG3=False')
        (Get-UagCycleReplacementSamlLine -Plans @($o1, $o2, $o3) -InPlace $true) | Should -Match '^with no console the replacement of UAG3 stops after its deployment, at its verification: .* The same sign-in waits for UAG1, UAG2 in later blocks, which the run does not reach while a row before them stops the run$'
        $null = Get-UagCycleBlocks -Plans @(Get-UagOrderedRows -Rows @($o1.Row, $o2.Row, $o3.Row) | ForEach-Object { $n = $_.Name; @($o1, $o2, $o3) | Where-Object { $_.Name -eq $n } })
        @($o3.BlockIndex, $o1.BlockIndex, $o2.BlockIndex) | Should -Be @(1, 2, 3) -Because 'the blocks of the run are in the same order'
        # A first block with no such row: the first block holding one is named in full.
        $l0 = New-TestPlan 1 'local1.ini'
        (Get-UagCycleReplacementSamlLine -Plans @($l0, $b3, $c4) -InPlace $true) | Should -Match '^with no console the replacement of UAG3 stops after its deployment, at its verification: .* The same sign-in waits for UAG4 in a later block, which the run does not reach while a row before it stops the run$'
        # On a resume a row done counts for nothing: the first block with a row not done.
        $run = New-Run @($s1.Row, $s2.Row)
        $null = Write-UagState -RunDir $run -Row $s1.Row -State 'done' -Step 'cutover' -Result 'ok' -Detail 'in service'
        (Get-UagCycleReplacementSamlLine -Plans @($s1, $s2) -RunDir $run -InPlace $true) | Should -Match '^with no console the replacement of UAG2 stops after its deployment, at its verification: .* even with -ContinueOnError$'
    }
    It '(b) with no console the warning of a row of a later block says the run does not reach it; a console is told nothing of it' {
        $s1 = New-TestPlan 1 'samlq1.ini'; $s2 = New-TestPlan 2 'samlq2.ini'
        $w = Texts (G17 @{ Mode = 'Cycle'; Plans = @($s1, $s2); InPlace = $true; Console = $false; NoGuide = $false })
        $w[0] | Should -BeExactly "row 2 [UAG1]: $($script:C7Head) its verification, after its deployment; with no console the sign-in cannot open, so the row stops there, its old VM shut down by then and its addresses out of service, until a -Resume of the run at a console signs in. The run is not refused: the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError"
        $w[1] | Should -BeExactly "row 3 [UAG2]: $($script:C7Head) its verification, after its deployment; with no console the sign-in cannot open, so the row stops there, its old VM shut down by then and its addresses out of service, until a -Resume of the run at a console signs in. The run is not refused: the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError. $($script:C7Later)"
        foreach ($c in @(@($true, $true), @($true, $false))) {
            foreach ($t in (Texts (G17 @{ Mode = 'Cycle'; Plans = @($s1, $s2); InPlace = $true; Console = $c[0]; NoGuide = $c[1] }))) { $t | Should -Not -Match 'later block' -Because 'on a console the sign-in can be finished, and the run goes on' }
        }
        # Two rows of one block share the text: neither is of a later block.
        $a1 = New-TestPlan 1 'samlq1.ini' @{ Pair = 'A' }; $a2 = New-TestPlan 2 'samlq2.ini' @{ Pair = 'A' }
        foreach ($t in (Texts (G17 @{ Mode = 'Cycle'; Plans = @($a1, $a2); InPlace = $true; Console = $false; NoGuide = $false }))) { $t | Should -Not -Match 'later block' }
    }
}

Describe 'the warning of a row booting in service, and a reused prepared INI on a resume' {
    BeforeAll {
        $script:C6Ini = Join-Path $script:IniDir 'c6.ini'
        function New-C6Ctx([hashtable]$Over = @{}) {
            $c = @{ Interactive = $false; DeployDir = $script:Pkg; NoVCenterCheck = $true; NoPlacementDiscovery = $true; OvaPath = ''; Answers = @{}; Sessions = @{} }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function New-C6Row([object[]]$Overrides = @()) {
            return (New-Row @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'c6.ini'; NewName = 'UAG1-2609'; VmName = 'UAG1-OLD'; Overrides = @($Overrides) })
        }
        function New-C6Cell([string]$Section, [string]$Key, [string]$Value) { return [pscustomobject]@{ Section = $Section; Key = $Key; Value = $Value; Header = "[$Section] $Key" } }
        function Get-C6Plan($Row, [hashtable]$Ctx) { return (Get-UagDeployPlan -Row $Row -IniPath $script:C6Ini -DeployDir $script:Pkg -PrepareContext $Ctx 6>$null) }
        function G9($Plan, [string]$RunDir) { return @(@(Get-UagRunPlanWarnings -Mode 'Cycle' -Plans @($Plan) -InPlace $true -RunDir $RunDir -Console $true -NoGuide $false) | Where-Object { $_.Message -like 'the replacement boots in service*' }) }
        # Process 1: a row with a NewName (so a prepared INI is written at apply), prepared and exported.
        function Start-C6Run([object[]]$Overrides = @()) {
            [IO.File]::WriteAllText($script:C6Ini, $script:GoodText, [Text.UTF8Encoding]::new($false))
            $row = New-C6Row $Overrides
            $plan = Get-C6Plan $row (New-C6Ctx)
            $run = New-Run @($row)
            $file = Save-UagPreparedIni -Plan $plan -RunDir $run
            $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub'
            return [pscustomobject]@{ Run = $run; File = [string]$file; Plan = $plan }
        }
        $script:C6Fix = 'add a workbook column headed [General] quiesceMode with true in the cell of the row, or set quiesceMode=true in [General] of a kept INI'
    }
    It 'a column added between a run and its resume: one warning names the key, and the warning of the boot ends with what works on this resume' {
        $r = Start-C6Run
        [IO.Path]::GetFileName($r.File) | Should -Be 'UAG1-2609.prepared.ini'
        # The administrator followed the warning of process 1 (the row boots in service): the row
        # has the column now.
        $row2 = New-C6Row @((New-C6Cell 'General' 'quiesceMode' 'true'))
        $p2 = Get-C6Plan $row2 (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        [bool]$p2.Prepared.Reused | Should -BeTrue
        [bool]$p2.Quiesce | Should -BeFalse -Because 'the resume deploys the prepared INI of the run folder'
        $w = "the workbook row sets [General] quiesceMode, and the prepared INI of the run folder ($($r.File)) does not carry it: the resume deploys the prepared INI as the run prepared it. To prepare the row again from the workbook, delete this file and resume, or start a new run"
        @($p2.Prepared.Warnings) | Should -Be @($w)
        @($p2.AllWarnings | Where-Object { $_ -like '*does not carry it*' }).Count | Should -Be 1 -Because 'the warning of the preparation is a warning of the plan'
        $g = @(G9 $p2 $r.Run)
        $g.Count | Should -Be 1
        $g[0].Message | Should -BeExactly "the replacement boots in service (no quiesceMode=true in the prepared INI of its run folder), and in place it takes the addresses of the appliance being replaced, so their traffic reaches it from its first boot, before its seven checks. To keep it out of service until then, $($script:C6Fix): the cycle then puts it into service after its checks. This resume deploys the prepared INI of the run folder as the run prepared it, so a column or a line added now is not in it: delete this one file of the row (its .prepared.ini under deploy/ in the run folder) and resume to prepare the row again from the workbook, or start a new run"
        # What the text says works: with the one file deleted the resume prepares the row again, from the workbook.
        Remove-Item -LiteralPath $r.File -Force
        $p3 = Get-C6Plan $row2 (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        [bool]$p3.Prepared.Reused | Should -BeFalse; [bool]$p3.Quiesce | Should -BeTrue
        @(G9 $p3 $r.Run).Count | Should -Be 0
        @($p3.Prepared.Warnings | Where-Object { $_ -like '*does not carry*' }).Count | Should -Be 0
    }
    It 'on a fresh run, and on a resume of a row prepared anew, the warning of the boot has its usual text' {
        [IO.File]::WriteAllText($script:C6Ini, $script:GoodText, [Text.UTF8Encoding]::new($false))
        $fresh = Get-C6Plan (New-C6Row) (New-C6Ctx)
        $text = "the replacement boots in service (no quiesceMode=true in its INI, the override columns included), and in place it takes the addresses of the appliance being replaced, so their traffic reaches it from its first boot, before its seven checks. To keep it out of service until then, $($script:C6Fix): the cycle then puts it into service after its checks"
        (G9 $fresh '')[0].Message | Should -BeExactly $text
        # A resume whose run folder holds no prepared INI of the row prepares it anew: the column advice works there.
        $run = New-Run @($fresh.Row)
        $again = Get-C6Plan (New-C6Row) (New-C6Ctx @{ Resuming = $true; RunDir = $run })
        [bool]$again.Prepared.Reused | Should -BeFalse
        (G9 $again $run)[0].Message | Should -BeExactly $text
    }
    It 'names keys and never a value: a cell changed, two cells, a new name; nothing for what the run applied' {
        # The run applied two cells; the resume finds them in the reused text: no warning.
        $cells = @((New-C6Cell 'Horizon' 'proxyDestinationUrl' 'https://cs2.example.test'), (New-C6Cell 'General' 'dns' '198.51.100.3'))
        $r = Start-C6Run $cells
        $same = Get-C6Plan (New-C6Row $cells) (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        [bool]$same.Prepared.Reused | Should -BeTrue
        @($same.Prepared.Warnings).Count | Should -Be 0
        # One cell changed, one column added, since the run prepared the row: both keys, no value.
        $changed = @((New-C6Cell 'Horizon' 'proxyDestinationUrl' 'https://user:Cell-Pw-0116@cs3.example.test'), (New-C6Cell 'General' 'dns' '198.51.100.3'), (New-C6Cell 'General' 'quiesceMode' 'true'))
        $p = Get-C6Plan (New-C6Row $changed) (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        @($p.Prepared.Warnings) | Should -Be @("the workbook row sets [Horizon] proxyDestinationUrl, [General] quiesceMode, and the prepared INI of the run folder ($($r.File)) does not carry them: the resume deploys the prepared INI as the run prepared it. To prepare the row again from the workbook, delete this file and resume, or start a new run")
        (@($p.Prepared.Warnings) -join ' ') | Should -Not -Match 'Cell-Pw-0116|cs3\.example\.test'
        # A prepared INI with no record of its fills (a run folder which lost it) and another name than the NewName of the row.
        $row = New-C6Row
        $run2 = New-Run @($row)
        $file2 = Get-UagPreparedIniPath -RunDir $run2 -Name 'UAG1' -VmName 'UAG1-2609'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file2) -Force
        [IO.File]::WriteAllText($file2, $script:GoodText.Replace('name=UAG1', 'name=UAG1-HAND'), [Text.UTF8Encoding]::new($false))
        $n = Get-C6Plan $row (New-C6Ctx @{ Resuming = $true; RunDir = $run2 })
        @($n.Prepared.Warnings | Where-Object { $_ -like 'the workbook row sets*' }) | Should -Be @("the workbook row sets [General] name (the NewName column), and the prepared INI of the run folder ($file2) does not carry it: the resume deploys the prepared INI as the run prepared it. To prepare the row again from the workbook, delete this file and resume, or start a new run")
    }
    It 'says nothing of a key a later step of the preparation moved on purpose, nor of the source cell under -OvaPath' {
        # The run applied the cell (its fill is on record with the value of the cell); a later step of the
        # preparation then pointed the key elsewhere, as the IdP metadata repair does.
        $cells = @((New-C6Cell 'Horizon' 'proxyDestinationUrl' 'https://cs2.example.test'))
        $r = Start-C6Run $cells
        [IO.File]::WriteAllText($r.File, [IO.File]::ReadAllText($r.File).Replace('proxyDestinationUrl=https://cs2.example.test', 'proxyDestinationUrl=https://moved.example.test'), [Text.UTF8Encoding]::new($false))
        $p = Get-C6Plan (New-C6Row $cells) (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        [bool]$p.Prepared.Reused | Should -BeTrue
        @($p.Prepared.Warnings | Where-Object { $_ -like 'the workbook row sets*' }).Count | Should -Be 0
        # -OvaPath names the OVA of the run: the cell of [General] source is not used, on a fresh run and on a resume.
        $ova = Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        $src = @((New-C6Cell 'General' 'source' './another.ova'))
        $q = Get-C6Plan (New-C6Row $src) (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run; OvaPath = $ova })
        @($q.Prepared.Warnings | Where-Object { $_ -like 'the workbook row sets*' }).Count | Should -Be 0
        # Without -OvaPath the same cell is named.
        $q2 = Get-C6Plan (New-C6Row $src) (New-C6Ctx @{ Resuming = $true; RunDir = $r.Run })
        @($q2.Prepared.Warnings | Where-Object { $_ -like 'the workbook row sets `[General`] source,*' }).Count | Should -Be 1
    }
}

Describe 'the switches deciding what an export holds cannot change on a resume' {
    BeforeAll {
        # The stub prelude of tests/UAD.EndToEnd.Tests.ps1: with an empty table the stub appliance holds nothing and the
        # export of the row fails; with the fixtures it answers an export. Whole runs of the script in a child process,
        # -ThrottleLimit 1.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $script:C5Empty = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $live = [ordered]@{ uag1 = (Get-FixtureText 'json/settings-uag3-full.json'); sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json')
                            stats1 = (Get-FixtureText 'xml/stats-running.xml'); chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = (@($live.Keys) | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        $script:C5Live = $script:C5Empty.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
        function Run-C5([string]$Prelude, [string]$Arguments, [string]$Dir) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($Prelude + "`n") -Arguments $Arguments -WorkingDirectory $Dir) }
        # A new work folder with one row, and an Export run of it whose row failed (the appliance held nothing).
        function Start-C5Run([string]$Switches = '') {
            $dir = Join-Path $script:Work ('c5-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $dir 'uags.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`n")
            $r = Run-C5 $script:C5Empty "-Mode Export -Workbook '$dir/uags.csv' -OutputRoot '$dir/out' -Credential `$global:Cred -ThrottleLimit 1 $Switches" $dir
            $run = @(Get-ChildItem (Join-Path $dir 'out/runs') -Directory)[0].FullName
            return [pscustomobject]@{ Dir = $dir; Run = $run; First = $r }
        }
        # Every file of a run folder with its content hash: what a refusal must leave as it is. Left
        # out: run.log, in which main records the error of every run it stops (the refusal itself).
        function Get-C5Snapshot([string]$Run) { return (@(Get-ChildItem -LiteralPath $Run -Recurse -File | Where-Object { $_.Name -ne 'run.log' } | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n") }
        $script:C5Words = "contradicts the run being resumed, whose switches decide what the exports of its rows hold. Leave the switch out (the run's value comes back from its manifest), or start a new run. Nothing was done."
    }
    It 'a run started without them: -Redact, -AdminUIINI and -NoIni on its resume are refused before anything is done' {
        $s = Start-C5Run
        $s.First.ExitCode | Should -Be 1 -Because 'the appliance held nothing, so the export of the row failed'
        $m = Get-Content (Join-Path $s.Run 'manifest.json') -Raw | ConvertFrom-Json
        [bool]$m.parameters.Redact | Should -BeFalse; [bool]$m.parameters.AdminUIINI | Should -BeFalse; [bool]$m.parameters.NoIni | Should -BeFalse
        $before = Get-C5Snapshot $s.Run
        foreach ($sw in 'Redact', 'AdminUIINI', 'NoIni') {
            # The appliance answers now: an accepted resume would export the row.
            $r = Run-C5 $script:C5Live "-Resume '$($s.Run)' -$sw -Credential `$global:Cred -ThrottleLimit 1" $s.Dir
            $r.ExitCode | Should -Be 1 -Because "-$sw"
            (Flat $r.Lines) | Should -Match ([regex]::Escape("-Resume: -$sw (the run was started without it) $($script:C5Words)"))
            (Get-C5Snapshot $s.Run) | Should -Be $before -Because "the refusal of -$sw comes before anything is exported, recorded or sent"
            (Get-UagState -RunDir $s.Run -Name 'UAG1').steps.export.result | Should -Be 'failed'
            @(Get-Content -LiteralPath (Join-Path $s.Run 'run.log'))[-1] | Should -Match ([regex]::Escape("error -Resume: -$sw (the run was started without it) contradicts the run being resumed")) -Because 'the refusal is on record in run.log'
        }
        # Two of them at once are named in one refusal.
        $two = Run-C5 $script:C5Live "-Resume '$($s.Run)' -Redact -NoIni -Credential `$global:Cred -ThrottleLimit 1" $s.Dir
        (Flat $two.Lines) | Should -Match ([regex]::Escape("-Resume: -Redact (the run was started without it); -NoIni (the run was started without it) $($script:C5Words)"))
        # The resume with no such switch exports the row whole, and the run folder is fit to deploy from.
        $ok = Run-C5 $script:C5Live "-Resume '$($s.Run)' -Credential `$global:Cred -ThrottleLimit 1" $s.Dir
        $ok.ExitCode | Should -Be 0 -Because $ok.Output
        (Flat $ok.Lines) | Should -Not -Match 'contradicts'
        $ini = @(Get-ChildItem -LiteralPath (Join-Path $s.Run 'export/UAG1') -Filter '*.ini' -File)
        $ini.Count | Should -BeGreaterThan 0
        @($ini | ForEach-Object { Get-Content -LiteralPath $_.FullName } | Where-Object { $_ -match '\[REDACTED\]' }).Count | Should -Be 0
        (Get-UagRunExportVerdict -RunDir $s.Run -Name 'UAG1').Use | Should -BeTrue
    }
    It 'a run started with -Redact: -Redact:$false is refused, and the switch given again is the run''s own' {
        $s = Start-C5Run '-Redact'
        [bool](Get-Content (Join-Path $s.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.Redact | Should -BeTrue
        $before = Get-C5Snapshot $s.Run
        $r = Run-C5 $script:C5Live "-Resume '$($s.Run)' -Redact:`$false -Credential `$global:Cred -ThrottleLimit 1" $s.Dir
        $r.ExitCode | Should -Be 1
        (Flat $r.Lines) | Should -Match ([regex]::Escape("-Resume: -Redact:`$false (the run was started with it) $($script:C5Words)"))
        (Get-C5Snapshot $s.Run) | Should -Be $before
        # Given again with the value of the run it is accepted: the row is exported redacted, and the
        # verdict of the run folder (Get-UagRunExportVerdict) passes the folder over, as its manifest says.
        $ok = Run-C5 $script:C5Live "-Resume '$($s.Run)' -Redact -Credential `$global:Cred -ThrottleLimit 1" $s.Dir
        $ok.ExitCode | Should -Be 0 -Because $ok.Output
        (Flat $ok.Lines) | Should -Not -Match 'contradicts'
        $v = Get-UagRunExportVerdict -RunDir $s.Run -Name 'UAG1'
        $v.Use | Should -BeFalse; $v.Why | Should -Match '-Redact'
    }
    It 'the refusal stands with the one of a cycle, before the parameters of the run come back' {
        $m = [IO.File]::ReadAllText($script:Script)
        $at = $m.IndexOf("foreach (`$pn in 'Redact', 'AdminUIINI', 'NoIni') {")
        $at | Should -BeGreaterThan 0
        $m.LastIndexOf("foreach (`$pn in 'InPlace', 'RenameOld', 'ManualCutover', 'ImportAfterDeploy') {", $at) | Should -BeGreaterThan 0
        $m.IndexOf('$restored = @(Get-UagResumeRestore -Mode $Mode', $at) | Should -BeGreaterThan $at -Because 'nothing of the manifest is taken back before the refusal'
        $m.IndexOf('Open-UagRunRecords -RunDir $runDir -Mode $Mode -Resumed', $at) | Should -BeGreaterThan $at -Because 'no record of the run folder is opened before the refusal'
    }
}

Describe 'the name of a vault secret comes back only from a run folder restricted to the current user' {
    BeforeAll {
        # Whole runs of the script in a child process. Every web call is noted
        # and refused (the appliance does not answer, so the row of each run stays to do); the vault is
        # a stub noting each read by the name of the secret, never by its value. -ThrottleLimit 1.
        $script:S1Calls = Join-Path $script:Work 's1-calls.txt'; $script:S1Reads = Join-Path $script:Work 's1-vault.txt'
        $script:S1Prelude = @"
function global:Invoke-RestMethod { throw 'no network in a test' }
function global:Invoke-WebRequest {
    param(`$Uri, `$Method = 'GET', `$Headers, `$Body, `$ContentType, `$MaximumRedirection, `$TimeoutSec, `$ErrorAction, `$UseBasicParsing, `$SkipCertificateCheck, `$SkipHttpErrorCheck)
    [IO.File]::AppendAllText('$($script:S1Calls)', "`$Method `$Uri``n")
    throw [System.Net.Http.HttpRequestException]::new('TEST: connection refused')
}
function global:Get-Secret {
    param([string]`$Name, `$ErrorAction)
    [IO.File]::AppendAllText('$($script:S1Reads)', "`$Name``n")
    if (`$Name -in @('uag-admin', 'other-secret')) { return [pscredential]::new('admin', (ConvertTo-SecureString 'S1-Vault-Pw-0116!' -AsPlainText -Force)) }
    throw "no secret `$Name"
}
"@
        function Run-S1([string]$Arguments, [string]$Dir) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:S1Prelude + "`n") -Arguments $Arguments -WorkingDirectory $Dir) }
        function Get-S1Count([string]$File) { if (Test-Path -LiteralPath $File) { return @(Get-Content -LiteralPath $File).Count }; return 0 }
        # An Export run with -SecretName uag-admin whose row failed (nothing answered): its run folder stays.
        function Start-S1Run {
            foreach ($f in $script:S1Calls, $script:S1Reads) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
            $dir = Join-Path $script:Work ('s1-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $dir 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
            $r = Run-S1 "-Mode Export -Workbook '$dir/wb.csv' -OutputRoot '$dir/out' -SecretName uag-admin -ThrottleLimit 1 -NoGuide" $dir
            return [pscustomobject]@{ Dir = $dir; Run = @(Get-ChildItem (Join-Path $dir 'out/runs') -Directory)[0].FullName; First = $r }
        }
        $script:S1Note = 'the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read), so the name of the vault secret its manifest records is not taken back: whoever can write a run folder could name another secret of this vault in it. Give -SecretName again on this resume to read the secret; else the resume asks on a console for what its rows need, and stops where nobody can be asked'
    }
    It 'Test-UagFolderOwnerOnly: a live check of the folder itself, and not restricted whenever it cannot tell' -Skip:$IsWindows {
        $own = Join-Path $script:Work 's1-own'; $null = New-Item -ItemType Directory -Path $own -Force
        & chmod 700 $own
        (Test-UagFolderOwnerOnly -Path $own) | Should -BeTrue -Because 'mode 700, the owner the current user, a local file system: the folder as Protect-RunFolder leaves it'
        # The folder a run makes for itself passes.
        $made = Initialize-RunFolder -OutputRoot (Join-Path $script:Work 's1-made')
        (Test-UagFolderOwnerOnly -Path $made) | Should -BeTrue
        foreach ($mode in '750', '705', '770', '707', '755', '777', '710', '701') {
            & chmod $mode $own
            (Test-UagFolderOwnerOnly -Path $own) | Should -BeFalse -Because "mode $mode gives another account access"
        }
        & chmod 700 $own
        # A link to a restricted folder is not one: it can be pointed elsewhere.
        $link = Join-Path $script:Work 's1-link'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $own
        (Test-UagFolderOwnerOnly -Path $link) | Should -BeFalse
        # No folder, no path, a file, a share: not restricted.
        (Test-UagFolderOwnerOnly -Path (Join-Path $script:Work 's1-missing')) | Should -BeFalse
        (Test-UagFolderOwnerOnly -Path '') | Should -BeFalse
        (Test-UagFolderOwnerOnly -Path $null) | Should -BeFalse
        $file = Join-Path $own 'f.txt'; [IO.File]::WriteAllText($file, 'x')
        (Test-UagFolderOwnerOnly -Path $file) | Should -BeFalse
        (Test-UagFolderOwnerOnly -Path '\\fileserver\share\runs\20261124-120000-export') | Should -BeFalse
        # The permissions cannot be read (here: the Windows reading on a computer which has none): not restricted, and no throw.
        { $script:S1Win = Test-UagFolderOwnerOnly -Path $own -OnWindows $true } | Should -Not -Throw
        $script:S1Win | Should -BeFalse
        # The check reads the folder at this moment, and no file in it.
        [IO.File]::WriteAllText((Join-Path $own 'restricted.flag'), 'true')
        & chmod 755 $own
        (Test-UagFolderOwnerOnly -Path $own) | Should -BeFalse
    }
    It 'Test-UagFolderOwnerOnly on Windows: a folder Protect-RunFolder restricted passes, with one entry for the current user' -Skip:(-not $IsWindows) {
        # icacls /inheritance:r /grant:r left the entries of SYSTEM and Administrators on a GitHub runner, so the
        # folder a run made for itself failed the check and no resume took a vault name back (0.11.20).
        $own = Join-Path $script:Work ('s1-win-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $own -Force
        $null = Protect-RunFolder -Path $own
        $rules = @((Get-Acl -LiteralPath $own).Access)
        $rules.Count | Should -Be 1 -Because 'Protect-RunFolder leaves one entry, the current user'
        ($rules[0].IsInherited) | Should -BeFalse
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        ($rules[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value) | Should -Be $me
        (Test-UagFolderOwnerOnly -Path $own) | Should -BeTrue
        $made = Initialize-RunFolder -OutputRoot (Join-Path $script:Work ('s1-win-made-' + [guid]::NewGuid().ToString('n')))
        (Test-UagFolderOwnerOnly -Path $made) | Should -BeTrue -Because 'the folder a run makes for itself passes'
        # Another entry: not restricted.
        $acl = Get-Acl -LiteralPath $own
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-545'), 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        Set-Acl -LiteralPath $own -AclObject $acl
        (Test-UagFolderOwnerOnly -Path $own) | Should -BeFalse -Because 'the Users group has access'
    }
    It 'Get-UagVaultNotTakenText: one note naming the parameters to give again, never a name of the manifest' {
        (Get-UagVaultNotTakenText -Parameters @('-SecretName')) | Should -BeExactly $script:S1Note
        (Get-UagVaultNotTakenText -Parameters @('-RootSecretName', '-AdminSecretName')) | Should -BeExactly 'the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read), so the names of the vault secrets its manifest records are not taken back: whoever can write a run folder could name another secret of this vault in it. Give -RootSecretName, -AdminSecretName again on this resume to read the secrets; else the resume asks on a console for what its rows need, and stops where nobody can be asked'
        (Get-UagVaultNotTakenText -Parameters @()) | Should -Be ''
    }
    It 'an Export resume: from the restricted run folder the name comes back; from one another account has access to it does not, and the resume ends as 0.11.5 did' -Skip:$IsWindows {
        $s = Start-S1Run
        $s.First.ExitCode | Should -Be 1 -Because 'nothing answered, so the row failed and stays to do'
        (Get-Content (Join-Path $s.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'uag-admin'
        @(Get-Content -LiteralPath $script:S1Reads) | Should -Be @('uag-admin')
        (Test-UagFolderOwnerOnly -Path $s.Run) | Should -BeTrue -Because 'the script restricts the run folder it makes'
        # 1. The run folder as the script left it: the name comes back and the secret is read.
        $r1 = Run-S1 "-Resume '$($s.Run)' -NoGuide" $s.Dir
        # 0.11.9: the name comes back, and the note shows it as the placeholder of every vault name.
        (Flat $r1.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
        (Flat $r1.Lines) | Should -Not -Match 'not restricted to the current user'
        @(Get-Content -LiteralPath $script:S1Reads) | Should -Be @('uag-admin', 'uag-admin')
        # 2. Another account has access to the run folder: the name stays in the manifest, one note says
        #    so, no secret is read and nothing is sent; with nobody to ask the resume stops as 0.11.5 did.
        & chmod 750 $s.Run
        $calls = Get-S1Count $script:S1Calls
        $r2 = Run-S1 "-Resume '$($s.Run)' -Workbook '$($s.Dir)/wb.csv' -NoGuide" $s.Dir
        $r2.ExitCode | Should -Be 1
        $f2 = Flat $r2.Lines
        $f2 | Should -Match ([regex]::Escape("[note] $($script:S1Note)"))
        $f2 | Should -Not -Match '-SecretName (uag-admin|\(name hidden\))' -Because 'a name which is not taken back is not listed as taken back, and a manifest others can write is not quoted'
        $f2 | Should -Match ([regex]::Escape('No credential: pass -Credential or -SecretName when the session cannot prompt.'))
        (Get-S1Count $script:S1Reads) | Should -Be 2 -Because 'no secret is read for a name which was not taken back'
        (Get-S1Count $script:S1Calls) | Should -Be $calls -Because 'nothing is sent'
        # 3. The manifest names another secret of the vault now.
        $mp = Join-Path $s.Run 'manifest.json'
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
        $m.parameters.SecretName = 'other-secret'
        [IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 12))
        $r3 = Run-S1 "-Resume '$($s.Run)' -Workbook '$($s.Dir)/wb.csv' -NoGuide" $s.Dir
        $r3.ExitCode | Should -Be 1
        (Flat $r3.Lines) | Should -Not -Match 'other-secret'
        (Get-S1Count $script:S1Reads) | Should -Be 2 -Because 'the secret a changed manifest names is never read'
        (Get-S1Count $script:S1Calls) | Should -Be $calls
        # 4. A name given on the command line of the resume is used as before, with no note.
        $r4 = Run-S1 "-Resume '$($s.Run)' -Workbook '$($s.Dir)/wb.csv' -NoGuide -SecretName uag-admin" $s.Dir
        (Flat $r4.Lines) | Should -Not -Match ([regex]::Escape($script:S1Note))
        (Flat $r4.Lines) | Should -Match '\[warn\] the run folder is not restricted to the current user .* decides which appliances this resume signs in to' -Because 'an open run folder says so on every resume (0.11.22)'
        @(Get-Content -LiteralPath $script:S1Reads) | Should -Be @('uag-admin', 'uag-admin', 'uag-admin')
        (Get-S1Count $script:S1Calls) | Should -BeGreaterThan $calls -Because 'the credential of the secret given is used'
        # No file of the run folder and no output holds the value of a secret.
        foreach ($f in (Get-ChildItem $s.Run -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'S1-Vault-Pw-0116' -SimpleMatch -Quiet) | Should -BeFalse -Because $f.FullName }
        (@($r1.Output, $r2.Output, $r3.Output, $r4.Output) -join "`n") | Should -Not -Match 'S1-Vault-Pw-0116'
    }
    It 'a Deploy resume: the root and admin names stay in the manifest of a run folder another account has access to, in one note' -Skip:$IsWindows {
        # The stub prelude of the end-to-end tests with its appliance, the stand-in package, and a vault.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
        $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
                   chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        $dir = Join-Path $script:Work 's1-deploy'; $null = New-Item -ItemType Directory -Path $dir -Force
        $pkg = Join-Path $dir 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $reads = Join-Path $dir 'vault.txt'
        $prelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }") + "`n`$global:FakePkg = '$pkg'`n" +
                   '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))' + "`n" +
                   "function global:Get-Secret { param([string]`$Name, `$ErrorAction) [IO.File]::AppendAllText('$reads', `"`$Name``n`"); if (`$Name -like '*admin*') { return `$global:Cred }; return (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) }`n"
        # The new VM of the stub vCenter (UAG3DEPLOY) at the address the stub answers as an appliance.
        $ini = "[General]`nname=UAG3DEPLOY`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        $null = New-Item -ItemType Directory -Path (Join-Path $dir 'ini') -Force
        [IO.File]::WriteAllText((Join-Path $dir 'ini/newD.ini'), $ini)
        [IO.File]::WriteAllText((Join-Path $dir 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newD.ini,Y`n")
        $args1 = "-Mode Deploy -Workbook '$dir/deploy.csv' -IniFolder '$dir/ini' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$dir/out' -VCenterCredential `$vc -RootSecretName vault-root -AdminSecretName vault-admin -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments $args1 -WorkingDirectory $dir
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = @(Get-ChildItem (Join-Path $dir 'out/runs') -Directory)[0].FullName
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.RootSecretName | Should -Be 'vault-root'; $m.parameters.AdminSecretName | Should -Be 'vault-admin'
        @(Get-Content -LiteralPath $reads) | Should -Be @('vault-root', 'vault-admin')
        & chmod 770 $run
        # 0.11.22: the package its manifest names is not taken back from such a folder either, nor the workbook; both are given again.
        $rw = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "-Resume '$run' -Apply -Force" -WorkingDirectory $dir
        $rw.ExitCode | Should -Be 1
        (Flat $rw.Lines) | Should -Match '-Workbook is not taken back: give it again on this resume'
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "-Resume '$run' -Workbook '$dir/deploy.csv' -Apply -Force" -WorkingDirectory $dir
        $r0.ExitCode | Should -Be 1
        (Flat $r0.Lines) | Should -Match 'records for -UagDeployScript is not taken back\. Give -UagDeployScript again'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "-Resume '$run' -Workbook '$dir/deploy.csv' -Apply -Force -UagDeployScript '$pkg/uagdeploy.ps1'" -WorkingDirectory $dir
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match ([regex]::Escape('[note] ' + (Get-UagVaultNotTakenText -Parameters @('-RootSecretName', '-AdminSecretName'))))
        $f | Should -Match '\[resume\] from the run, not given again: '
        $f | Should -Not -Match '-RootSecretName (vault-root|\(name hidden\))|-AdminSecretName (vault-admin|\(name hidden\))'
        @(Get-Content -LiteralPath $reads).Count | Should -Be 2 -Because 'the resume reads no vault'
        # Restricted again, the names come back.
        & chmod 700 $run
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "-Resume '$run' -Apply -Force" -WorkingDirectory $dir
        (Flat $r3.Lines) | Should -Match '\[resume\] from the run, not given again: .*-RootSecretName \(name hidden\), -AdminSecretName \(name hidden\)' -Because 'the names are hidden in every line since 0.11.9'
        (Flat $r3.Lines) | Should -Not -Match 'not restricted to the current user'
    }
    It 'main leaves the three names out before any parameter of the manifest is set, and says so after the list of what came back' {
        $m = [IO.File]::ReadAllText($script:Script)
        $at = $m.IndexOf('(Test-UagFolderOwnerOnly -Path $runDir)')
        $at | Should -BeGreaterThan 0
        # Six sites: the three vault names here, the table of -AdminUserSecretName, the settings file
        # a manifest records, the two reads of -ShowSecretNames (0.11.9) and the values naming a
        # program or a host (0.11.22).
        @([regex]::Matches($m, 'Test-UagFolderOwnerOnly -Path ')).Count | Should -Be 6
        $m | Should -Match ([regex]::Escape('if (Test-UagFolderOwnerOnly -Path $runDir) {'))
        $m | Should -Match ([regex]::Escape('if ($recordedSettings -and -not (Test-UagFolderOwnerOnly -Path $Resume)) {'))
        $m.LastIndexOf('$restored = @(Get-UagResumeRestore -Mode $Mode', $at) | Should -BeGreaterThan 0
        $set = $m.IndexOf('foreach ($x in $restored) { Set-Variable -Name $x.Name -Value $x.Value }', $at)
        $set | Should -BeGreaterThan $at -Because 'the names are judged before any of them is set'
        $m.Substring($at, $set - $at) | Should -Match ([regex]::Escape("`$_.Name -notin @('SecretName', 'RootSecretName', 'AdminSecretName')"))
        $m.IndexOf('Get-UagVaultNotTakenText -Parameters $vaultNotTaken', $set) | Should -BeGreaterThan $set
    }
    It 'the help says where a vault name comes back from' {
        $h = Flat (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor').Lines
        $h | Should -Match ([regex]::Escape('The name of a vault secret is recorded once the secret was read, and comes back only from a run folder restricted to the current user at the time of the resume (a live check of the folder: one on a share or reached as a link, or one another account has access to, is not): whoever can write a run folder could name another secret of the vault in its manifest. Else one note names the parameter to give again, and the resume asks as it would with no vault.'))
        $h | Should -Match '-RootSecretName, -AdminSecretName <name> .* -Resume reads the same secrets where its rows still need them, from a run folder restricted to the current user;'
    }
}

Describe 'the name of the local admin secret is recorded once its read succeeded' {
    BeforeAll {
        $script:S3NoNet = "function global:Invoke-RestMethod { throw 'no network in a test' }`nfunction global:Invoke-WebRequest { throw 'no network in a test' }`n"
        # A vault holding one secret; a read of another name fails as the module says.
        $script:S3Vault = $script:S3NoNet + "function global:Get-Secret { param([string]`$Name, `$ErrorAction) if (`$Name -eq 'uag-admin') { return [pscredential]::new('admin', (ConvertTo-SecureString 'S3-Vault-Pw-0116!' -AsPlainText -Force)) }; throw `"The secret `$Name was not found.`" }`n"
        function Start-S3Run([string]$Prelude, [string]$Arguments, [string]$Rows = "uag5-adm.example.test,UAG5,Prod,9443,,Y,") {
            $dir = Join-Path $script:Work ('s3-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $dir 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`n$Rows`n")
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $Prelude -Arguments "-Mode Export -Workbook '$dir/wb.csv' -OutputRoot '$dir/out' -ThrottleLimit 1 -NoGuide $Arguments" -WorkingDirectory $dir
            $runs = @(Get-ChildItem (Join-Path $dir 'out/runs') -Directory -ErrorAction SilentlyContinue)
            return [pscustomobject]@{ Dir = $dir; Run = $(if ($runs.Count) { $runs[0].FullName } else { '' }); Result = $r }
        }
        function Get-S3Hits([string]$Run, [string]$Text) { return @(Get-ChildItem -LiteralPath $Run -Recurse -File | Where-Object { Select-String -Path $_.FullName -Pattern $Text -SimpleMatch -Quiet } | ForEach-Object { $_.Name }) }
    }
    It 'a text typed as a vault name on a computer with no vault stays in no file of the run folder' {
        $s = Start-S3Run $script:S3NoNet "-SecretName 'Winter-2026-Pw!'"
        $s.Result.ExitCode | Should -Be 1
        (Flat $s.Result.Lines) | Should -Match ([regex]::Escape('-SecretName needs the Microsoft.PowerShell.SecretManagement module'))
        $s.Run | Should -Not -BeNullOrEmpty -Because 'the run folder exists by the time the secret is read'
        (Get-Content (Join-Path $s.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be ''
        @(Get-S3Hits $s.Run 'Winter-2026-Pw!') | Should -Be @() -Because 'manifest.json and summary.txt held the text before the fix'
        $s.Result.Output | Should -Not -Match 'Winter-2026-Pw!'
    }
    It 'a name whose secret was read is recorded, in the manifest and in summary.txt, and its resume reads it again' {
        $s = Start-S3Run $script:S3Vault '-SecretName uag-admin'
        $s.Result.ExitCode | Should -Be 1 -Because 'nothing answered, so the row failed'
        (Get-Content (Join-Path $s.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'uag-admin'
        # 0.11.9: summary.txt names the parameter with the placeholder; the manifest keeps the name.
        (Get-Content (Join-Path $s.Run 'summary.txt') -Raw) | Should -Match 'SecretName\s*=\s*\(name hidden\)'
        (Get-Content (Join-Path $s.Run 'summary.txt') -Raw) | Should -Not -Match 'uag-admin'
        @(Get-S3Hits $s.Run 'S3-Vault-Pw-0116') | Should -Be @()
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:S3Vault -Arguments "-Resume '$($s.Run)' -NoGuide" -WorkingDirectory $s.Dir
        (Flat $r.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
    }
    It 'a name never read is not recorded: every row signs in through SAML, or a credential given beside it wins' {
        # Every row AuthMode SAML: no row needs the local admin, so no vault is read; with no console the sign-in is refused.
        $saml = Start-S3Run $script:S3Vault '-SecretName uag-admin' 'uag5-adm.example.test,UAG5,Prod,9443,,Y,SAML'
        $saml.Run | Should -Not -BeNullOrEmpty
        (Get-Content (Join-Path $saml.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be '' -Because 'the name of a secret the run did not read is no record of the run'
        $cred = "`$global:TestCred = [pscredential]::new('admin', (ConvertTo-SecureString 'S3-Given-Pw-0116!' -AsPlainText -Force))`n"
        $both = Start-S3Run ($script:S3Vault + $cred) '-SecretName uag-admin -Credential $global:TestCred'
        (Get-Content (Join-Path $both.Run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be ''
    }
    It 'main records the name after the read of the Sign-ins section, and only for a new run' {
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape("AllowNewest = [bool]`$AllowNewest; SecretName = ''"))
        $read = $m.IndexOf('$cred = Get-UagCredential -Credential $Credential -SecretName $SecretName')
        $rec = $m.IndexOf('if (-not $resuming -and $SecretName -and -not $Credential) { Write-UagRunManifestParameter -RunDir $runDir -Values @{ SecretName = [string]$SecretName } }')
        $read | Should -BeGreaterThan 0
        $rec | Should -BeGreaterThan $read -Because 'the name is written once the read returned'
    }
    It 'the help says when the name is recorded' {
        $h = Flat (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor').Lines
        $h | Should -Match ([regex]::Escape('names the vault parameter to give again. The name of a vault secret is recorded once the secret was read'))
        $h | Should -Match ([regex]::Escape('-SecretName <name> A PSCredential from a SecretManagement vault. Recorded in the manifest by its name once the secret was read, never the secret: -Resume reads the same secret where a row still needs it'))
    }
}

Describe 'The help on the health URLs, the cut-over and the Export switches of a resume' {
    BeforeAll {
        $script:HelpRun = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
        $script:HelpFlat = Flat $script:HelpRun.Lines
    }
    It 'the cut-over: each appliance on its own address, the full URL with one note, one URL for both stops it, and a failure at the old appliance' {
        $script:HelpFlat | Should -Match ([regex]::Escape('A failure between the two leaves the old appliance active and says so; a failure at the old appliance, once the new one answers 200, says the new appliance is in service and what became of the old one. When the sign-in to the old appliance fails there, both appliances serve, the row fails at its cut-over (0.11.22; it read done before), and a -Resume signs in again and finishes it. In a cycle each appliance is judged on its own address: the healthCheckUrl it holds gives the path on its ip0 (the new appliance read live, the old one from its export of the run), and of a setting which is a full URL only the path and query are probed there, with one note; should both URLs still be one, the cut-over stops before anything is changed. Both quiesce states are read first'))
    }
    It 'a resume of an Export: the three switches of what an export holds are refused with another value' {
        $script:HelpFlat | Should -Match ([regex]::Escape('A resume of an Export run given -Redact, -AdminUIINI or -NoIni with another value than its run is refused with nothing done, as the cycle switches named below are. -Apply, -Force and -NoGuide are given again'))
        $script:HelpFlat | Should -Match ([regex]::Escape('A resume is refused, with nothing done, when it gives -InPlace, -RenameOld, -ManualCutover or -ImportAfterDeploy')) -Because 'the cycle switches the sentence points at follow it'
    }
}

Describe 'on macOS a run folder with an access list entry is not restricted to the current user' {
    BeforeAll {
        $script:C1Me = [Environment]::UserName
        $script:C1Calls = [System.Collections.Generic.List[string]]::new()
        $script:C1Answer = $null
        function Set-C1Answer([int]$Code, [string[]]$Lines) { $script:C1Answer = [pscustomobject]@{ ExitCode = $Code; Lines = @($Lines) } }
    }
    It 'reads /bin/ls -led once, for a folder the other checks pass: a plus after the mode string, or an entry line, is an entry; so is any failure of the call' -Skip:$IsWindows {
        $own = Join-Path $script:Work 'c1-own'; $null = New-Item -ItemType Directory -Path $own -Force
        & chmod 700 $own
        # The stand-in of the one process start (the test runs on Linux, where /bin/ls has no -e).
        function Invoke-UagLsLed { param([string]$Path) $script:C1Calls.Add($Path); if ($null -eq $script:C1Answer) { throw 'the program could not be started' }; return $script:C1Answer }
        $plain = "drwx------  2 $($script:C1Me)  staff  64 Nov 24 12:00 $own"
        Set-C1Answer 0 @($plain)
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeTrue -Because 'no access list entry: the folder as Protect-RunFolder leaves it'
        @($script:C1Calls) | Should -Be @($own)
        Set-C1Answer 0 @("drwx------+ 2 $($script:C1Me)  staff  64 Nov 24 12:00 $own", ' 0: group:staff allow list,add_file,search,delete_child,file_inherit,directory_inherit')
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'an entry inherited from a team folder gives another account access'
        Set-C1Answer 0 @("drwx------+ 2 $($script:C1Me)  staff  64 Nov 24 12:00 $own")
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'the plus alone marks an entry'
        Set-C1Answer 0 @("drwx------@ 2 $($script:C1Me)  staff  64 Nov 24 12:00 $own", ' 0: user:other allow list,add_file,search')
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'extended attributes take the place of the plus; -e still prints the entry'
        Set-C1Answer 0 @("drwx------@ 2 $($script:C1Me)  staff  64 Nov 24 12:00 $own")
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeTrue -Because 'extended attributes with no entry give nobody access'
        # Any failure of the call: not restricted.
        Set-C1Answer 1 @($plain)
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'an exit code other than 0'
        Set-C1Answer 0 @()
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'no line to read'
        Set-C1Answer 0 @('total 0')
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'a first line which is no mode string'
        $script:C1Answer = $null
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse -Because 'the program could not be started'
        # No call where it is not needed: not on macOS, and not for a folder the mode bits refuse already.
        $script:C1Calls.Clear(); Set-C1Answer 0 @($plain)
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $false) | Should -BeTrue
        & chmod 750 $own
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse
        @($script:C1Calls) | Should -BeNullOrEmpty
        & chmod 700 $own
    }
    It 'the real call where /bin/ls reads no access list (GNU ls has no -e): a failure, so not restricted' -Skip:(-not $IsLinux) {
        $own = Join-Path $script:Work 'c1-real'; $null = New-Item -ItemType Directory -Path $own -Force
        & chmod 700 $own
        (Invoke-UagLsLed -Path $own).ExitCode | Should -Not -Be 0
        (Test-UagMacAclEntry -Path $own) | Should -BeTrue
        (Test-UagFolderOwnerOnly -Path $own -OnMacOS $true) | Should -BeFalse
        (Test-UagFolderOwnerOnly -Path $own) | Should -BeTrue -Because 'on Linux the call is not made'
    }
}

Describe 'a vault name given on the command line which the vault does not hold is the placeholder in every record' {
    BeforeAll {
        $script:C2NoNet = "function global:Invoke-RestMethod { throw 'no network in a test' }`nfunction global:Invoke-WebRequest { throw 'no network in a test' }`n"
        # A vault holding uag-admin (a PSCredential), vault-root (a SecureString) and plain-note (a string); any other name is not found, in the words of the module.
        $script:C2Get = "function global:Get-Secret { param([string]`$Name, `$ErrorAction) if (`$Name -eq 'uag-admin') { return [pscredential]::new('admin', (ConvertTo-SecureString 'C2-Vault-Pw-0116!' -AsPlainText -Force)) }; if (`$Name -eq 'vault-root') { return (ConvertTo-SecureString 'C2-Root-Pw-0116!' -AsPlainText -Force) }; if (`$Name -eq 'plain-note') { return 'a note' }; throw `"The secret `$Name was not found.`" }`n"
        function Get-C2Hits([string]$Dir, [string]$Text) { return @(Get-ChildItem -LiteralPath $Dir -Recurse -File | Where-Object { Select-String -Path $_.FullName -Pattern $Text -SimpleMatch -Quiet } | ForEach-Object { $_.Name }) }
    }
    It 'Get-UagCredential and Resolve-UagSecret rewrite the error of the vault with the placeholder and register no name with the mask' {
        function Test-UagSecretManagement { return $true }
        function Get-Secret { param([string]$Name, $ErrorAction) if ($Name -eq 'uag-admin') { return [pscredential]::new('admin', (ConvertTo-SecureString 'C2-Vault-Pw-0116!' -AsPlainText -Force)) }; if ($Name -eq 'vault-root') { return (ConvertTo-SecureString 'C2-Root-Pw-0116!' -AsPlainText -Force) }; if ($Name -eq 'plain-note') { return 'a note' }; throw "The secret $Name was not found." }
        $typed = @('C2-Typed-Pw-0116!', 'C2-Root-Typed-0116!', 'C2-Admin-Typed-0116!')
        try {
            # 0.11.9: the text of the vault reaches the run with the name replaced by the
            # placeholder, and no name joins the mask of the secret values.
            { Get-UagCredential -SecretName $typed[0] -Message 'm' } | Should -Throw '-SecretName: The secret (name hidden) was not found.'
            Protect-Text "x $($typed[0]) y" | Should -BeExactly "x $($typed[0]) y"
            { Resolve-UagSecret -SecretName $typed[1] -Label 'root' } | Should -Throw '-RootSecretName: The secret (name hidden) was not found.'
            Protect-Text $typed[1] | Should -BeExactly $typed[1]
            { Resolve-UagSecret -SecretName $typed[2] -Label 'admin' -Existing } | Should -Throw '-AdminSecretName: The secret (name hidden) was not found.'
            Protect-Text $typed[2] | Should -BeExactly $typed[2]
            # A name which reads is never masked: one with the secret, and one whose secret is of another kind.
            (Get-UagCredential -SecretName 'uag-admin' -Message 'm').UserName | Should -Be 'admin'
            (Resolve-UagSecret -SecretName 'vault-root' -Label 'root') | Should -BeOfType [securestring]
            { Get-UagCredential -SecretName 'plain-note' -Message 'm' } | Should -Throw '-SecretName: Secret (name hidden) is not a PSCredential (user name plus password).'
            { Resolve-UagSecret -SecretName 'plain-note' -Label 'root' } | Should -Throw '-RootSecretName: Secret (name hidden) is neither a SecureString nor a PSCredential.'
            foreach ($n in 'uag-admin', 'vault-root', 'plain-note') { Protect-Text "name $n" | Should -BeExactly "name $n" }
        } finally { foreach ($t in $typed) { $null = $script:SecretValues.Remove($t) } }
    }
    It 'an Export run with -SecretName naming no secret of the vault: the text is in no record and not on the console; a name which reads stays readable' {
        $dir = Join-Path $script:Work ('c2-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
        [IO.File]::WriteAllText((Join-Path $dir 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $base = "-Mode Export -Workbook '$dir/wb.csv' -ThrottleLimit 1 -NoGuide -AuditLog '$dir/audit.log' -ErrorLog '$dir/errors-own.log'"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:C2NoNet + $script:C2Get) -Arguments "$base -OutputRoot '$dir/out' -SecretName 'Winter-2026-Pw!'" -WorkingDirectory $dir
        $r.ExitCode | Should -Be 1
        (Flat $r.Lines) | Should -Match ([regex]::Escape('ERROR: -SecretName: The secret (name hidden) was not found.'))
        $r.Output | Should -Not -Match ([regex]::Escape('Winter-2026-Pw!'))
        @(Get-ChildItem -LiteralPath (Join-Path $dir 'out/runs') -Directory).Count | Should -Be 1 -Because 'the run folder exists by the time the secret is read'
        @(Get-C2Hits $dir 'Winter-2026-Pw!') | Should -Be @() -Because 'console.log, errors.log, run.log and summary.txt quoted it before the fix'
        @(Get-C2Hits $dir 'The secret (name hidden) was not found') | Should -Not -BeNullOrEmpty -Because 'the error is recorded, with the placeholder'
        # A name which reads is recorded in the manifest; summary.txt shows the placeholder (0.11.9).
        $ok = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:C2NoNet + $script:C2Get) -Arguments "$base -SecretName uag-admin -OutputRoot '$dir/out2'" -WorkingDirectory $dir
        $run2 = @(Get-ChildItem -LiteralPath (Join-Path $dir 'out2/runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run2 'summary.txt') -Raw) | Should -Match 'SecretName\s*=\s*\(name hidden\)'
        (Get-Content (Join-Path $run2 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'uag-admin'
        $ok.Output | Should -Not -Match 'C2-Vault-Pw-0116'
    }
    It 'a Deploy run with -RootSecretName and -AdminSecretName naming no secret: the texts are in no record, and nothing is launched' -Skip:$IsWindows {
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $dir = Join-Path $script:Work ('c2d-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir -Force
        $pkg = Join-Path $dir 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $prelude = $pre + "`n`$global:FakePkg = '$pkg'`n" + '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))' + "`n" + $script:C2Get
        $ini = "[General]`nname=UAG3DEPLOY`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        $null = New-Item -ItemType Directory -Path (Join-Path $dir 'ini') -Force
        [IO.File]::WriteAllText((Join-Path $dir 'ini/newD.ini'), $ini)
        [IO.File]::WriteAllText((Join-Path $dir 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newD.ini,Y`n")
        $base = "-Mode Deploy -Workbook '$dir/deploy.csv' -IniFolder '$dir/ini' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -VCenterCredential `$vc -Apply -Force -NoGuide"
        $root = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$base -OutputRoot '$dir/out' -RootSecretName 'Spring-2026-Root!' -AdminSecretName uag-admin" -WorkingDirectory $dir
        $root.ExitCode | Should -Be 1 -Because $root.Output
        (Flat $root.Lines) | Should -Match ([regex]::Escape('ERROR: -RootSecretName: The secret (name hidden) was not found.'))
        $adm = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$base -OutputRoot '$dir/out2' -RootSecretName vault-root -AdminSecretName 'Autumn-2026-Admin!'" -WorkingDirectory $dir
        $adm.ExitCode | Should -Be 1 -Because $adm.Output
        foreach ($t in 'Spring-2026-Root!', 'Autumn-2026-Admin!') {
            (@($root.Output, $adm.Output) -join "`n") | Should -Not -Match ([regex]::Escape($t))
            @(Get-C2Hits $dir $t) | Should -Be @()
        }
        Test-Path (Join-Path $pkg 'log-UAG3DEPLOY.txt') | Should -BeFalse -Because 'no child is launched without its passwords'
    }
}
