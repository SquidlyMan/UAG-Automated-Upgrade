# UAG-Automated-Deploy.ps1: the cut-over by quiesce (the default) and the
# cycle.
# The quiesce reader and writer, the health probe and the row
# steps are stubbed so the order of the moves and the failure handling are
# tested on their own. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    # 0.11.7: a vCenter call no stub of a test answers ends here, never at a real web cmdlet.
    . $script:OfflineDefault
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-cycle-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
    # The appliances of the stub: quiesce state per base URI, health answer
    # per URL (a value, or a scriptblock evaluated per probe), and the event
    # log the order assertions read.
    $script:Q = @{}
    $script:Health = @{}
    $script:Log = [System.Collections.Generic.List[string]]::new()
    $script:NewBase = 'https://new.example.test:9443'; $script:OldBase = 'https://old.example.test:9443'
    $script:NewHealth = 'https://192.0.2.30/favicon.ico'; $script:OldHealth = 'https://192.0.2.50/favicon.ico'
    function Get-UagQuiesceMode { param([string]$Token) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("getq $b"); if ($script:Q.ContainsKey($b)) { return $script:Q[$b] }; return $null }
    function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("setq $b $($Enable.ToString().ToLower())"); $script:Q[$b] = $Enable }
    function Test-UagHealthUrl {
        param([string]$Uri, [switch]$SkipCertificateCheck)
        $v = $script:Health[$Uri]; if ($v -is [scriptblock]) { $v = & $v }
        $script:Log.Add("health $Uri $v")
        return [pscustomobject]@{ Status = [int]$v; Detail = "HTTP $v" }
    }
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    # The settle poll (Certificate Manager v1.08, lifted): logged, never waited on here.
    function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("settle $b $($Enable.ToString().ToLower())"); return $null }
    # 0.11.6: the live read of the new appliance's healthCheckUrl, which the sessions of
    # these tests (no web cmdlet behind them) cannot answer: the default URL, read, as before.
    # tests/UAD.Fix0116.Runs.Tests.ps1 tests the read itself.
    function Get-UagLiveHealthUri { param($Auth, [string]$Ip0, [int]$TimeoutSec) return [pscustomobject]@{ Uri = (Get-UagHealthUri -Ip0 $Ip0 -HealthCheckUrl ''); Setting = ''; Read = $true; Why = '' } }
    function Reset-Appliances([bool]$NewQuiesced = $true, [bool]$OldQuiesced = $false) {
        $script:Log.Clear()
        $script:Q = @{ $script:NewBase = $NewQuiesced; $script:OldBase = $OldQuiesced }
        # The default health answer follows the quiesce flag (2609: 200 active, 503 quiesced).
        $script:Health = @{ $script:NewHealth = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } }; $script:OldHealth = { if ($script:Q[$script:OldBase]) { 503 } else { 200 } } }
    }
    $script:NewAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:NewBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    $script:OldAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Plan([hashtable]$Over) {
        $row = New-Row $Over
        return (Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    function New-Run([object[]]$Rows) { return (Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows $Rows -Parameters @{}) }
    # Console lines wrap at 78 columns: a literal becomes a pattern tolerant of any whitespace run.
    function W([string]$s) { return ([regex]::Escape($s) -replace '\\ ', '\s+') }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Wait-UagHealthStatus' {
    It 'returns as soon as the wanted status answers and reports the last answer on a timeout' {
        Reset-Appliances
        $n = 0
        $script:Health['https://h/x'] = { $script:n2 = 1 + $(if (Test-Path variable:script:n2) { $script:n2 } else { 0 }); if ($script:n2 -ge 3) { 200 } else { 503 } }
        $r = Wait-UagHealthStatus -Uri 'https://h/x' -Want 200 -TimeoutSeconds 30 -PollSeconds 0
        $r.Ok | Should -BeTrue; $r.Status | Should -Be 200
        @($script:Log | Where-Object { $_ -like 'health https://h/x*' }).Count | Should -Be 3
        $script:Health['https://h/y'] = 503
        $t = Wait-UagHealthStatus -Uri 'https://h/y' -Want 200 -TimeoutSeconds 1 -PollSeconds 0
        $t.Ok | Should -BeFalse; $t.Status | Should -Be 503; $t.Detail | Should -Be 'HTTP 503'; $t.Seconds | Should -BeGreaterOrEqual 1
        $n | Should -Be 0
    }
}

Describe 'Invoke-UagCutover (the traffic move, in this order and no other)' {
    It 'un-quiesces the new appliance, waits for its 200, then quiesces the old one and waits for its 503' {
        Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.NewQuiesced | Should -BeFalse; $r.OldQuiesced | Should -BeTrue
        $r.Detail | Should -Be 'traffic moved: the new appliance answers 200, the old one 503'
        @($script:Log) | Should -Be @("getq $($script:NewBase)", "setq $($script:NewBase) false", "settle $($script:NewBase) false", "health $($script:NewHealth) 200", "getq $($script:OldBase)", "setq $($script:OldBase) true", "settle $($script:OldBase) true", "health $($script:OldHealth) 503")
        ($r.Lines -join "`n") | Should -Match 'overall status not read from the stats \(advisory'
        $script:Q[$script:NewBase] | Should -BeFalse; $script:Q[$script:OldBase] | Should -BeTrue
        ($r.Lines -join "`n") | Should -Match 'new appliance: quiesceMode set to false[\s\S]*answered 200[\s\S]*old appliance: quiesceMode set to true[\s\S]*answered 503'
        $script:UagLiftedAuth | Should -BeNullOrEmpty -Because 'the lifted auth slot is cleared afterwards'
    }
    It 'leaves the old appliance active when the new one never answers 200' {
        Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $script:Health[$script:NewHealth] = 503
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 1
        $r.Ok | Should -BeFalse; $r.NewQuiesced | Should -BeFalse; $r.OldQuiesced | Should -BeNullOrEmpty
        $r.Detail | Should -Match 'did not answer 200 .* within 1 s .*the old appliance was left active'
        @($script:Log | Where-Object { $_ -like "*$($script:OldBase)*" -or $_ -like "*$($script:OldHealth)*" }).Count | Should -Be 0 -Because 'the old appliance is not touched'
        $script:Q[$script:OldBase] | Should -BeFalse
    }
    It 'changes nothing when the new appliance does not answer the quiesce read' {
        Reset-Appliances
        $script:Q.Remove($script:NewBase)
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 1
        $r.Ok | Should -BeFalse; $r.Detail | Should -Match 'did not answer the quiesce read .* nothing was changed'
        @($script:Log | Where-Object { $_ -like 'setq *' }).Count | Should -Be 0
    }
    It 'skips what is already in place on a resumed run' {
        Reset-Appliances -NewQuiesced $false -OldQuiesced $true
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 30
        $r.Ok | Should -BeTrue
        @($script:Log | Where-Object { $_ -like 'setq *' }).Count | Should -Be 0
        ($r.Lines -join "`n") | Should -Match 'new appliance: quiesceMode already false[\s\S]*old appliance: quiesceMode already true'
    }
    It 'reports both appliances answering when the old one does not reach 503, and says so' {
        Reset-Appliances
        $script:Health[$script:OldHealth] = 200
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 1
        $r.Ok | Should -BeFalse; $r.NewQuiesced | Should -BeFalse; $r.OldQuiesced | Should -BeTrue
        $r.Detail | Should -Match 'both appliances answer'
    }
    It 'puts the new appliance in service and leaves the old one to the operator without a session on it' {
        Reset-Appliances
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri '' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.OldQuiesced | Should -BeNullOrEmpty; $r.Detail | Should -Match 'quiesce it by hand'
        $script:Q[$script:OldBase] | Should -BeFalse
    }
    It 'is not done when the sign-in to the old appliance failed: both appliances serve, and the text says how to finish' {
        Reset-Appliances
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri $script:OldHealth -OldAuthFailure 'HTTP 401' -TimeoutSeconds 30
        $r.Ok | Should -BeFalse; $r.NewQuiesced | Should -BeFalse; $r.OldQuiesced | Should -BeNullOrEmpty
        $r.Detail | Should -Match ([regex]::Escape("the new appliance is in service (200 on $($script:NewHealth)); the sign-in to the old appliance failed (HTTP 401), so it was not quiesced and both appliances serve (200 on $($script:OldHealth)). A -Resume of the run"))
        $script:Q[$script:NewBase] | Should -BeFalse; $script:Q[$script:OldBase] | Should -BeFalse
    }
    It 'with no session on the old appliance its health URL decides: 503 is out of the pool, no answer is taken as off, anything else stays open' {
        Reset-Appliances
        $script:Health[$script:OldHealth] = 503
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri $script:OldHealth -OldAuthFailure 'HTTP 401' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.OldQuiesced | Should -BeTrue; $r.OldSilent | Should -BeFalse; $r.Detail | Should -Match 'the old one 503 \(it was quiesced already'
        Reset-Appliances
        $script:Health[$script:OldHealth] = 0
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri $script:OldHealth -OldAuthFailure 'No route to host' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.OldQuiesced | Should -BeNullOrEmpty; $r.OldSilent | Should -BeTrue
        $r.Detail | Should -Match 'taken as powered off\. Check in vCenter'; $r.Detail | Should -Not -Match 'both appliances serve'
        @($script:Log | Where-Object { $_ -like "health $($script:OldHealth)*" }).Count | Should -Be 3 -Because 'one lost answer is no proof'
        Reset-Appliances
        $script:Health[$script:OldHealth] = 502
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri $script:OldHealth -OldAuthFailure 'HTTP 401' -TimeoutSeconds 30
        $r.Ok | Should -BeFalse; $r.Detail | Should -Match 'answered HTTP 502, so whether it still takes traffic is not known'
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri '' -OldAuthFailure 'HTTP 401' -TimeoutSeconds 30
        $r.Ok | Should -BeFalse; $r.Detail | Should -Match 'both appliances serve\. A -Resume'
        # A sign-in the appliance itself refused is the answer of one which runs: never taken as powered off.
        foreach ($why in 'the JWT login was refused (HTTP 401)', 'the JWT login was redirected: the appliance sends the local admin to its SAML login page') {
            Reset-Appliances
            $script:Health[$script:OldHealth] = 0
            $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -OldHealthUri $script:OldHealth -OldAuthFailure $why -TimeoutSeconds 30
            $r.Ok | Should -BeFalse; $r.OldSilent | Should -BeFalse
            $r.Detail | Should -Match 'gave no answer to judge by .* while the appliance itself answers, so whether it still takes traffic is not known'
        }
    }
    It 'reports the 503 as not confirmed when the old appliance has no health URL' {
        Reset-Appliances
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri '' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.OldQuiesced | Should -BeTrue
        ($r.Lines -join "`n") | Should -Match 'no health URL known'
        $r.Detail | Should -Match 'its 503 is not confirmed' -Because 'a 503 nobody read is not claimed'
        $script:Q[$script:OldBase] | Should -BeTrue
    }
}

Describe 'Merge-UagHostHeaderList and Get-UagRetirementChecklist' {
    It 'keeps an empty list empty, unions the lists and the run address, and reports no change when nothing is new' {
        Merge-UagHostHeaderList -Old @() -New @('a.example.test') -Add @('198.51.100.30') | Should -BeNullOrEmpty
        Merge-UagHostHeaderList -Old $null -New $null -Add @('x') | Should -BeNullOrEmpty
        @(Merge-UagHostHeaderList -Old @('old.example.test', 'Shared.example.test') -New @('new.example.test', 'shared.example.test') -Add @('198.51.100.30')) | Should -Be @('old.example.test', 'Shared.example.test', 'new.example.test', '198.51.100.30')
        @(Merge-UagHostHeaderList -Old 'old.example.test, lb.example.test' -New '' -Add @('198.51.100.30')) | Should -Be @('old.example.test', 'lb.example.test', '198.51.100.30')
        Merge-UagHostHeaderList -Old @('a.example.test') -New @('A.EXAMPLE.TEST') -Add @('a.example.test') | Should -BeNullOrEmpty
    }
    It 'prints the retirement checklist with the old addresses and never a power action' {
        $plan = New-Plan @{}
        $lines = @(Get-UagRetirementChecklist -Plan $plan -OldIdentity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.50' }) -OldFqdn 'old1.example.test')
        $lines[0] | Should -Match 'UAG1 \(old1\.example\.test, 192\.0\.2\.50, 198\.51\.100\.50\)'
        ($lines -join "`n") | Should -Match 'export/UAG1/'
        ($lines -join "`n") | Should -Match 'This script never powers anything off'
        ($lines -join "`n") | Should -Match "to the new ones \($($plan.Ip0), $($plan.Ip1)\)"
        # 0.10.4: the last line says a workaround applied from the console is not in the new appliance.
        $lines[-1] | Should -Match "^  7\. Security workarounds are not carried over: a new appliance holds what its OVA holds.* is not in $([regex]::Escape([string]$plan.VmName)) \(for example the script of Omnissa KB 6001933 for CVE-2026-114938"
        $lines[-1] | Should -Match 'one appliance of a load-balanced pair at a time.*-Mode Verify'
    }
}

Describe 'Invoke-UagCycleMode (blocks)' {
    # 0.9.0: the rows sharing a Pair are one block replaced together; the
    # pair-stop rule of 0.8.x is gone. Invoke-UagCycleBlock is stubbed per block: every member is attempted, the
    # outcome per member comes from the test's table, and the gate between blocks is the function under test.
    BeforeAll {
        $script:Visited = [System.Collections.Generic.List[string]]::new()
        $script:BlockOutcome = @{}
        function Invoke-UagCycleBlock {
            param($Block, [int]$BlockCount, [hashtable]$Context, [bool]$Resuming, [int]$Limit, [bool]$Windows, [string]$TailOrder)
            $rows = [System.Collections.Generic.List[object]]::new(); $out = [ordered]@{}
            foreach ($m in @($Block.Members)) {
                $script:Visited.Add($m.Name)
                $o = if ($script:BlockOutcome.ContainsKey($m.Name)) { $script:BlockOutcome[$m.Name] } else { 'done' }
                $state = switch ($o) { 'done' { 'done' } 'review' { 'importedWithDifferences' } default { 'failed' } }
                $step = if ($o -eq 'review') { 'import' } else { 'cutover' }
                $result = switch ($o) { 'done' { 'ok' } 'review' { 'differences' } default { 'failed' } }
                $null = Write-UagState -RunDir $Context.RunDir -Row $m.Row -State $state -Step $step -Result $result -Detail 'stub'
                if ($o -eq 'actionNeeded') { $null = Write-UagState -RunDir $Context.RunDir -Row $m.Row -Step 'restore' -Result 'skipped' -Detail 'stub' }
                $rows.Add((Get-UagResultRow -Plan $m -Step $step -Result $result -Detail 'stub'))
                $out[[string]$m.Name] = (Get-UagCycleRowOutcome -State (Get-UagState -RunDir $Context.RunDir -Name $m.Name))
            }
            return [pscustomobject]@{ Rows = @($rows); Outcomes = $out; Minutes = 0.1 }
        }
        function New-BlockFleet {
            $rows = @((New-Row @{ Name = 'A1'; Fqdn = 'a1.example.test'; Pair = 'A'; Order = '1' }), (New-Row @{ Name = 'A2'; Fqdn = 'a2.example.test'; Pair = 'A'; Order = '2' }),
                      (New-Row @{ Name = 'A3'; Fqdn = 'a3.example.test'; Pair = 'A'; Order = '3' }), (New-Row @{ Name = 'B1'; Fqdn = 'b1.example.test'; Order = '4' }))
            $run = New-Run $rows
            $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
            return @{ Rows = $rows; Run = $run; Plans = $plans }
        }
        function Invoke-Mode([hashtable]$Fleet, [bool]$ContinueOnError = $false, [hashtable]$Extra = @{}) {
            $script:Visited.Clear()
            $ctx = @{ RunDir = $Fleet.Run } + $Extra
            $text = [System.Collections.Generic.List[string]]::new()
            $r = . { Invoke-UagCycleMode -Plans $Fleet.Plans -RunDir $Fleet.Run -Context $ctx -Resuming $false -ThrottleLimit 1 -ContinueOnError $ContinueOnError -Windows $false } 6>&1 |
                 ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
            return @{ Result = $r; Text = ($text -join "`n") }
        }
    }
    It 'attempts every member of a block, stops the run after a failed block and marks the later block not attempted with the new detail' {
        $script:BlockOutcome = @{ A2 = 'failed' }
        $f = New-BlockFleet
        $o = Invoke-Mode $f
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3') -Because 'a failed member leaves the rest of its block running; the next block is not attempted'
        @($o.Result.Rows | ForEach-Object { "$($_.Name):$($_.Step):$($_.Result)" }) | Should -Be @('A1:cutover:ok', 'A2:cutover:failed', 'A3:cutover:ok', 'B1:cycle:notAttempted')
        @($o.Result.Outcomes.Keys) | Should -Be @('A1', 'A2', 'A3', 'B1')
        $o.Result.Outcomes['A2'] | Should -Be 'failed'; $o.Result.Outcomes['B1'] | Should -Be 'notAttempted'
        $b1 = Get-UagState -RunDir $f.Run -Name 'B1'
        $b1.state | Should -Be 'pending'; $b1.steps.cycle.result | Should -Be 'pending'
        $b1.steps.cycle.detail | Should -Be 'block 2 not attempted: block 1 stopped the run at A2 (failed); -Resume picks up here'
        $o.Text | Should -Match 'block\s+1\s+stops\s+the\s+run\s+at\s+A2\s+\(failed\);\s+the\s+later\s+blocks\s+are\s+not\s+attempted\s+\(-ContinueOnError\s+would\s+go\s+on\s+after\s+a\s+failed\s+row\)'
        (Get-Content (Join-Path $f.Run 'run.log') -Raw) | Should -Match 'cycle block 2 NOT-ATTEMPTED after block 1 \(A2 failed\)'
        @((Get-UagCycleBlocks -Plans $f.Plans) | ForEach-Object { "$($_.Index):$($_.Key)" }) | Should -Be @('1:pair A', '2:row B1')
    }
    It 'goes on to the next block with -ContinueOnError after a failed row, never after a review stop or an action-needed row' {
        $script:BlockOutcome = @{ A2 = 'failed' }
        $f = New-BlockFleet
        $o = Invoke-Mode $f $true
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3', 'B1')
        $o.Result.Outcomes['B1'] | Should -Be 'done'
        $o.Text | Should -Match '-ContinueOnError: block 1 had a failed row \(A2\); the next block runs'
        $script:BlockOutcome = @{ A2 = 'review' }
        $f = New-BlockFleet
        $o = Invoke-Mode $f $true
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3')
        $o.Result.Outcomes['A2'] | Should -Be 'review'; $o.Result.Outcomes['B1'] | Should -Be 'notAttempted'
        (Get-UagState -RunDir $f.Run -Name 'B1').steps.cycle.detail | Should -Match 'block 1 stopped the run at A2 \(stopped for review\)'
        $script:BlockOutcome = @{ A3 = 'actionNeeded' }
        $f = New-BlockFleet
        $o = Invoke-Mode $f $true
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3')
        $o.Result.Outcomes['A3'] | Should -Be 'actionNeeded'; $o.Result.Outcomes['B1'] | Should -Be 'notAttempted'
        (Get-UagState -RunDir $f.Run -Name 'B1').steps.cycle.detail | Should -Match 'block 1 stopped the run at A3 \(needs action\)'
    }
    It 'runs every block when every row is done, and warns when the manifest blocks differ from the recomputation' {
        $script:BlockOutcome = @{}
        $f = New-BlockFleet
        $o = Invoke-Mode $f
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3', 'B1')
        @($o.Result.Outcomes.Values | Sort-Object -Unique) | Should -Be @('done')
        $o.Text | Should -Not -Match 'block composition differs'
        $f = New-BlockFleet
        $manifest = @(@{ key = 'pair A'; index = 1; members = @('A1', 'A2') }, @{ key = 'row A3'; index = 2; members = @('A3') }, @{ key = 'row B1'; index = 3; members = @('B1') })
        $o = Invoke-Mode $f $false @{ ManifestBlocks = $manifest }
        $o.Text | Should -Match '\[warn\]\s+the\s+block\s+composition\s+differs\s+from\s+the\s+run''s\s+manifest\s+\([\s\S]*A3[\s\S]*\);\s+the\s+recomputed\s+blocks\s+run'
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3', 'B1')
        $f = New-BlockFleet
        $o = Invoke-Mode $f $false @{ ManifestBlocks = @(@{ key = 'pair A'; index = 1; members = @('A1', 'A2', 'A3') }, @{ key = 'row B1'; index = 2; members = @('B1') }) }
        $o.Text | Should -Not -Match 'block composition differs'
    }
    It 'leaves a done row of a later block alone on a stop: no cycle pending marker, no notAttempted row, the outcome done' {
        # A done row lands in a later block after a -ContinueOnError run resumed without it, a widened -Only, or a
        # Pair or Order change (Compare-UagCycleBlockComposition only warns): the stop must not mark it.
        $script:BlockOutcome = @{ A2 = 'failed' }
        $f = New-BlockFleet
        $null = Write-UagState -RunDir $f.Run -Row $f.Rows[3] -State 'done' -Step 'cutover' -Result 'ok' -Detail 'done in an earlier run'
        $o = Invoke-Mode $f
        @($script:Visited) | Should -Be @('A1', 'A2', 'A3')
        $o.Result.Outcomes['B1'] | Should -Be 'done'
        @($o.Result.Rows | Where-Object { $_.Name -eq 'B1' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('cycle:skipped')
        $b1 = Get-UagState -RunDir $f.Run -Name 'B1'
        $b1.state | Should -Be 'done'; $b1.steps.PSObject.Properties['cycle'] | Should -BeNullOrEmpty -Because 'no marker is written on a done row'
        $o.Text | Should -Match (W '[4/4] B1: done earlier in this run')
        $o.Text | Should -Not -Match 'B1:\s+not\s+attempted'
        Get-UagCycleRowOutcome -State $b1 | Should -Be 'done'
    }
}

Describe 'Invoke-UagCycleRow (the steps, the address rule, the resume)' {
    BeforeAll {
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = "https://$($Row.Fqdn):$($Row.Port)"; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Get-UagStats { param([string]$Token) return [pscustomobject]@{ uagVersion = '26.06.1' } }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild) throw 'the deploy must not start' }
        $script:ExportIdentity = $null
        function Invoke-UagExportRow {
            param($Row, [hashtable]$Context)
            if ($null -eq $script:ExportIdentity) { throw 'the export must not run' }
            return [pscustomobject]@{ Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port; Status = 'OK'; IniStatus = 'OK'; Files = @(); Detail = 'stub export'; Identity = $script:ExportIdentity; DurationSec = 0.1; Lines = @('stub line'); Log = @() }
        }
        $script:Ctx = @{ Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261101-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                         BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $true; ManualCutover = $false; RetireOld = $true; CutoverWaitSeconds = 30 }
    }
    It 'refuses a replacement reusing an address of the running appliance after the export, with the release recorded' {
        $row = New-Row @{}
        $run = New-Run @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $script:ExportIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = $plan.Ip1 }
        $ctx = $script:Ctx.Clone(); $ctx.RunDir = $run
        $lines = . { $script:Res = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $false) } 6>&1 | ForEach-Object { "$_" }
        @($script:Res | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'deploy:failed')
        ($lines -join "`n") | Should -Match "release\s+of\s+the\s+appliance\s+being\s+replaced:\s+26\.06\.1;\s+the\s+OVA\s+of\s+its\s+replacement:\s+26\.09" -Because 'the line says whose release it reads (0.10.3)'
        ($lines -join "`n") | Should -Match "reuses\s+ip1\s+$($plan.Ip1)\s+of\s+the\s+running\s+appliance"
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'; $st.steps.export.result | Should -Be 'ok'; $st.steps.deploy.result | Should -Be 'failed'
        $st.release.before | Should -Be '26.06.1'; $st.release.ova | Should -Be '26.09.0'
        $st.quiesce.intended | Should -Be $plan.Quiesce; $st.quiesce.cleared | Should -BeFalse
        $st.identity.Ip1 | Should -Be $plan.Ip1; $st.oldIdentity.Ip0 | Should -Be '192.0.2.99'
    }
    It 'skips every step already done on a resumed row and prints the retirement checklist' {
        $row = New-Row @{}
        $run = New-Run @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $script:ExportIdentity = $null
        foreach ($step in 'export', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $null = Write-UagState -RunDir $run -Row $row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $row -State 'done' -Identity ([pscustomobject]@{ UagName = 'UAG1-NEW'; Ip0 = $plan.Ip0; Ip1 = $plan.Ip1 }) -Extra @{ oldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' } }
        $ctx = $script:Ctx.Clone(); $ctx.RunDir = $run
        $lines = . { $script:Res2 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true) } 6>&1 | ForEach-Object { "$_" }
        @($script:Res2 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:skipped', 'verify:skipped', 'import:skipped', 'verify2:skipped', 'cutover:skipped')
        ($lines -join "`n") | Should -Match '\[resume\] export done earlier[\s\S]*\[resume\] deployed and verified earlier[\s\S]*\[resume\] import done earlier[\s\S]*\[resume\] second verification done earlier[\s\S]*\[resume\] cut-over done earlier'
        ($lines -join "`n") | Should -Match 'Retirement\s+checklist\s+for\s+the\s+replaced\s+appliance\s+UAG1\s+\(old1\.example\.test,\s+192\.0\.2\.99,\s+198\.51\.100\.99\)'
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'done'
    }
    It 'records a manual cut-over as done without touching either appliance' {
        $row = New-Row @{}
        $run = New-Run @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        foreach ($step in 'export', 'deploy', 'verify', 'import', 'verify2') { $null = Write-UagState -RunDir $run -Row $row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $row -State 'imported'
        Reset-Appliances
        $ctx = $script:Ctx.Clone(); $ctx.RunDir = $run; $ctx.ManualCutover = $true; $ctx.RetireOld = $false
        $lines = . { $script:Res3 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true) } 6>&1 | ForEach-Object { "$_" }
        @($script:Res3 | Where-Object Step -eq 'cutover' | ForEach-Object Result) | Should -Be @('ok')
        ($lines -join "`n") | Should -Match 'cut-over left to the operator \(-ManualCutover\)'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'done'; $st.steps.cutover.detail | Should -Match 'the old appliance untouched'
        $st.quiesce.cleared | Should -BeFalse; $st.quiesce.oldQuiesced | Should -BeFalse
        @($script:Log).Count | Should -Be 0 -Because 'no quiesce read or write, no health probe'
    }
    It 'side by side: a failed sign-in to the old appliance leaves the row not done, its secret masked, and the resume quiesces it' {
        $row = New-Row @{}
        $run = New-Run @($row)
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        foreach ($step in 'export', 'deploy', 'verify', 'import', 'verify2') { $null = Write-UagState -RunDir $run -Row $row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $row -State 'imported' -Identity ([pscustomobject]@{ UagName = 'N'; Ip0 = '192.0.2.30'; Ip1 = '' }) -Extra @{ oldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '' } }
        Reset-Appliances
        $script:Health["https://$($plan.Ip0)/favicon.ico"] = $script:Health[$script:NewHealth]
        Register-Secret 'Old-Admin-Pw-77!'
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return $script:NewAuth }
        function Get-UagExportHealthUri { param() return [pscustomobject]@{ Uri = $script:OldHealth; Setting = ''; Read = $true; Why = '' } }
        $script:OldSignIn = $false
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) if (-not $script:OldSignIn) { throw 'login refused for Old-Admin-Pw-77!' }; return $script:OldAuth }
        $ctx = $script:Ctx.Clone(); $ctx.RunDir = $run; $ctx.RetireOld = $false
        $lines = . { $script:Res4 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true) } 6>&1 3>&1 | ForEach-Object { "$_" }
        @($script:Res4 | Where-Object Step -eq 'cutover' | ForEach-Object Result) | Should -Be @('failed') -Because ($lines -join "`n")
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Not -Be 'done'
        $st.steps.cutover.detail | Should -Match 'both appliances serve'
        ([IO.File]::ReadAllText((Get-UagStatePath -RunDir $run -Name 'UAG1')) + ($lines -join "`n")) | Should -Not -Match 'Old-Admin-Pw-77'
        $script:OldSignIn = $true
        $null = . { $script:Res5 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true) } 6>&1 3>&1
        @($script:Res5 | Where-Object Step -eq 'cutover' | ForEach-Object Result) | Should -Be @('ok')
        $script:Q[$script:OldBase] | Should -BeTrue
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'done'
    }
}

Describe 'vCenter power helpers (-InPlace, 0.8.0)' {
    BeforeAll {
        # The vSphere Automation API behind the helpers: a power state per VM
        # id, the guest shutdown and the hard actions as 204 answers.
        $script:VcCalls = [System.Collections.Generic.List[string]]::new()
        $script:Power = @{}
        $script:GuestRefused = $false; $script:GuestStays = $false; $script:StopStays = $false
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, [hashtable]$Headers, $Body, [string]$ExpectContentType = 'application/json', [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $script:VcCalls.Add("$Method $Uri")
            if ($Method -eq 'GET' -and $Uri -match '/api/vcenter/vm/([^/]+)/power$') { return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = (@{ state = $script:Power[$Matches[1]] } | ConvertTo-Json) } }
            if ($Uri -match '/api/vcenter/vm/([^/]+)/guest/power\?action=shutdown$') {
                if ($script:GuestRefused) { throw 'HTTP 400: POST guest/power failed. VMware Tools is not running' }
                if (-not $script:GuestStays) { $script:Power[$Matches[1]] = 'POWERED_OFF' }
                return [pscustomobject]@{ StatusCode = 204; ContentType = ''; Content = '' }
            }
            if ($Uri -match '/api/vcenter/vm/([^/]+)/power\?action=(stop|start)$') {
                if (-not ($script:StopStays -and $Matches[2] -eq 'stop')) { $script:Power[$Matches[1]] = $(if ($Matches[2] -eq 'stop') { 'POWERED_OFF' } else { 'POWERED_ON' }) }
                return [pscustomobject]@{ StatusCode = 204; ContentType = ''; Content = '' }
            }
            throw "STUB: unexpected $Method $Uri"
        }
        function Reset-Power([string]$State = 'POWERED_ON') { $script:VcCalls.Clear(); $script:Power = @{ 'vm-5' = $State }; $script:GuestRefused = $false; $script:GuestStays = $false; $script:StopStays = $false }
    }
    It 'reads the power state and leaves a VM already off alone' {
        Reset-Power 'POWERED_OFF'
        Get-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' | Should -Be 'POWERED_OFF'
        $r = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'already-off'
        @($script:VcCalls | Where-Object { $_ -match '^POST' }).Count | Should -Be 0
        $script:VcCalls[0] | Should -Be 'GET https://vc.example.test:443/api/vcenter/vm/vm-5/power'
    }
    It 'asks the guest to shut down and reports the guest method once the state reads POWERED_OFF' {
        Reset-Power
        $r = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'guest'
        ($r.Lines -join "`n") | Should -Match "UAG5: guest shutdown requested \(VMware Tools\); waiting up to 30 s[\s\S]*UAG5: powered off after \d+ s"
        @($script:VcCalls | Where-Object { $_ -eq 'POST https://vc.example.test:443/api/vcenter/vm/vm-5/guest/power?action=shutdown' }).Count | Should -Be 1
        @($script:VcCalls | Where-Object { $_ -match 'power\?action=stop$' }).Count | Should -Be 0
    }
    It 'falls back to the hard stop with -ForcePowerOff when the guest refuses or never powers off, and reports a VM still on after it' {
        # 0.10.0: the automatic hard stop of 0.8 and 0.9 is behind -ForcePowerOff.
        Reset-Power; $script:GuestRefused = $true
        $r = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 30 -ForcePowerOff
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'hard'
        ($r.Lines -join "`n") | Should -Match 'the guest shutdown was refused \(HTTP 400[^)]*\); hard stop[\s\S]*powered off \(hard stop\) after \d+ s'
        @($script:VcCalls | Where-Object { $_ -eq 'POST https://vc.example.test:443/api/vcenter/vm/vm-5/power?action=stop' }).Count | Should -Be 1
        Reset-Power; $script:GuestStays = $true
        $r2 = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 0 -ForcePowerOff
        $r2.Ok | Should -BeTrue; $r2.Method | Should -Be 'hard'
        ($r2.Lines -join "`n") | Should -Match 'still POWERED_ON after \d+ s; hard stop'
        Reset-Power; $script:GuestStays = $true; $script:StopStays = $true
        $r3 = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 0 -HardTimeoutSeconds 0 -ForcePowerOff
        $r3.Ok | Should -BeFalse
        ($r3.Lines -join "`n") | Should -Match 'still POWERED_ON \d+ s after the hard stop'
    }
    It 'powers a VM on again and reports the state' {
        Reset-Power 'POWERED_OFF'
        $r = Start-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 30
        $r.Ok | Should -BeTrue; $r.State | Should -Be 'POWERED_ON'
        ($r.Lines -join "`n") | Should -Match 'UAG5: powered on again after \d+ s'
        @($script:VcCalls | Where-Object { $_ -eq 'POST https://vc.example.test:443/api/vcenter/vm/vm-5/power?action=start' }).Count | Should -Be 1
    }
    It 'reads the old VM name from the VmName column, else from Name' {
        Get-UagOldVmName -Row ([pscustomobject]@{ Name = 'UAG1'; VmName = ' uag1-2606 ' }) | Should -Be 'uag1-2606'
        Get-UagOldVmName -Row ([pscustomobject]@{ Name = 'UAG1'; VmName = '' }) | Should -Be 'UAG1'
        Get-UagOldVmName -Row ([pscustomobject]@{ Name = 'UAG1' }) | Should -Be 'UAG1'
    }
}

Describe 'The dry run of -InPlace: the old VM lookup and the address probe (0.8.0)' {
    BeforeAll {
        $script:Vms = @{}
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-unit' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($script:Vms.ContainsKey($Name)) { return @([pscustomobject]@{ name = $Name; vm = $script:Vms[$Name].Id; power_state = $script:Vms[$Name].State }) }; return @() }
        function Test-UagAddressInUse { param([string]$Address) return @('answers ICMP', 'TCP 9443 open') }
        $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
        function New-PlanV([string]$VmName) {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue $VmName -Force
            return (Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
        }
    }
    It 'requires the old VM to exist and to run, records its id on the plan, and accepts one shut down earlier in the run' {
        $plan = New-PlanV 'UAG1-OLD'
        $script:Vms = @{}
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace
        @($look.Errors) | Should -HaveCount 1
        $look.Errors[0] | Should -Match "-InPlace: no VM named 'UAG1-OLD' in vCenter vcenter\.example\.test for the appliance being replaced \(old1\.example\.test\); put its vCenter name in the VmName column"
        $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' } }
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace
        @($look2.Errors) | Should -BeNullOrEmpty
        # One row of facts for the table of the pre-flight, where two sentences stood.
        @($look2.Rows) | Should -HaveCount 1
        $look2.Rows[0].NewVm | Should -Be 'UAG1'; $look2.Rows[0].NameFree | Should -Be 'yes' -Because 'no VM named UAG1 in this vCenter'
        $look2.Rows[0].OldVm | Should -Be 'UAG1-OLD (vm-9)'; $look2.Rows[0].OldVmState | Should -Be 'POWERED_ON'; $look2.Rows[0].VCenter | Should -Be 'vcenter.example.test'
        @($look2.Lines) | Should -BeNullOrEmpty -Because 'a row with nothing more to say has no line of its own'
        $shown = (. { Write-UagVCenterLookupReport -Look $look2 -InPlace -Width 100 } 6>&1 | ForEach-Object { "$_" }) -join "`n"
        $shown | Should -Match 'UAG1\s+yes\s+UAG1-OLD \(vm-9\)\s+POWERED_ON'
        $shown | Should -Match 'vCenter: vcenter\.example\.test'
        $shown | Should -Match (W 'Old VM: the VM of the appliance being replaced; one powered on is shut down after its export.')
        $plan.OldVmId | Should -Be 'vm-9'; $plan.OldVmName | Should -Be 'UAG1-OLD'
        $script:Vms['UAG1-OLD'].State = 'POWERED_OFF'
        $look3 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace
        @($look3.Errors) | Should -HaveCount 1
        $look3.Errors[0] | Should -Match "VM 'UAG1-OLD' of the appliance being replaced is POWERED_OFF; the export needs it running"
        $look4 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -OldVmDone @('UAG1')
        @($look4.Errors) | Should -BeNullOrEmpty
        ($look4.Lines -join "`n") | Should -Match "VM 'UAG1-OLD' is POWERED_OFF \(its export, or its shutdown, is done earlier in this run; nothing needs it running\)"
    }
    It 'warns instead of refusing when a VM under the replacement''s name is the one left by an earlier attempt of the run (-Redeploy, a cycle resume after a failed child)' {
        $plan = New-PlanV 'UAG1-OLD'
        $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' }; 'UAG1' = @{ Id = 'vm-10'; State = 'POWERED_OFF' } }
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace
        @($look.Errors) | Should -HaveCount 1
        $look.Errors[0] | Should -Match "a VM named 'UAG1' exists in vCenter vcenter\.example\.test \(power state POWERED_OFF\)[\s\S]*Use a new name, or pass -AllowOverwrite\."
        # The earlier attempt counts only for a row whose run folder shows a
        # launch (its child record), in place with the VM a restore recorded (leftoverVm); with no run folder no VM passes.
        $look1 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG1 = 'vm-9' }
        @($look1.Errors) | Should -HaveCount 1 -Because 'nothing shows a launch for the row'
        $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = ''; vmName = 'UAG1' }; leftoverVm = @{ id = 'vm-10'; name = 'UAG1'; powerState = 'POWERED_OFF' } }
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG1 = 'vm-9' } -RunDir $run
        @($look2.Errors) | Should -BeNullOrEmpty -Because 'the row''s earlier attempt failed at its deploy; the hit is not the old VM (vm-9)'
        @($look2.Warnings) | Should -HaveCount 1
        $look2.Warnings[0] | Should -Match "a VM named 'UAG1' exists in vCenter[\s\S]*; it is the VM left by the earlier attempt of this run \(the deploy step of UAG1 failed\), so ovftool --overwrite replaces the VM of the earlier attempt$"
        $look3 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG1 = 'vm-10' } -RunDir $run
        @($look3.Errors) | Should -HaveCount 1 -Because 'a hit with the old VM''s own id is never the earlier attempt''s replacement'
        $look4 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG2 = 'vm-9' } -RunDir $run
        @($look4.Errors) | Should -HaveCount 1 -Because 'another row''s redeploy does not excuse this one'
    }
    It 'refuses a replacement under the same VM name unless -AllowOverwrite, which turns it into one warning about the deletion' {
        $plan = New-PlanV 'UAG1'
        $script:Vms = @{ 'UAG1' = @{ Id = 'vm-1'; State = 'POWERED_ON' } }
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace
        @($look.Errors) | Should -HaveCount 1 -Because 'the generic same-name error is left out for the in-place one'
        $look.Errors[0] | Should -Match "-InPlace under the same VM name 'UAG1': after the export and the shutdown, ovftool --overwrite DELETES the old VM and deploys the replacement under its name; the export under export/<Name>/ \(with the previous OVA\) is the rollback\. Give the replacement another name in the INI \(the old VM then stays powered off as the rollback\), pass -RenameOld \(the old VM is renamed first and kept\), let the new VM go to another VM folder \(\[General\] folder; not yet proven in the lab\), or pass -AllowOverwrite\."
        @($look.Warnings) | Should -BeNullOrEmpty
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -AllowOverwrite
        @($look2.Errors) | Should -BeNullOrEmpty
        @($look2.Warnings) | Should -HaveCount 1
        $look2.Warnings[0] | Should -Match "DELETES the old VM[\s\S]*\(-AllowOverwrite given\)$"
    }
    It 'turns an address in use into a warning with -InPlace and keeps it an error without' {
        $plan = New-PlanV 'UAG1-OLD'
        $probe = Invoke-UagAddressProbe -Plans @($plan) -InPlace
        @($probe.Errors) | Should -BeNullOrEmpty
        @($probe.Warnings) | Should -HaveCount 2
        $probe.Warnings[0] | Should -Match "address 192\.0\.2\.10 is in use \(answers ICMP, TCP 9443 open\); expected with -InPlace: the appliance being replaced holds it until its shutdown, after which the addresses are probed again"
        $probe2 = Invoke-UagAddressProbe -Plans @($plan)
        @($probe2.Errors) | Should -HaveCount 2
    }
}

Describe 'Invoke-UagInPlaceShutdown, Invoke-UagInPlaceRestore and the in-place checklist (0.8.0)' {
    BeforeAll {
        $script:Vms = @{}
        $script:Busy = @()
        $script:PowerLog = [System.Collections.Generic.List[string]]::new()
        function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) $script:PowerLog.Add('open'); return [pscustomobject]@{ VcHost = 'vc.example.test'; Port = 443; Token = 'tok' } }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) $script:PowerLog.Add('close') }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($script:Vms.ContainsKey($Name)) { return @([pscustomobject]@{ name = $Name; vm = $script:Vms[$Name].Id; power_state = $script:Vms[$Name].State }) }; return @() }
        # 0.10.0: the old VM is looked up by its id once a run recorded it.
        function Get-UagVCenterVmById {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId)
            foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { return [pscustomobject]@{ vm = $VmId; name = $k; power_state = $script:Vms[$k].State } } }
        }
        function Stop-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds)
            $script:PowerLog.Add("stop $VmId $TimeoutSeconds")
            foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { $script:Vms[$k].State = 'POWERED_OFF' } }
            return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: guest shutdown requested (VMware Tools); waiting up to $TimeoutSeconds s", "${VmName}: powered off after 12 s") }
        }
        function Start-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
            $script:PowerLog.Add("start $VmId")
            foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { $script:Vms[$k].State = 'POWERED_ON' } }
            return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
        }
        function Test-UagAddressInUse { param([string]$Address) if ($Address -in $script:Busy) { return @('answers ICMP') }; return @() }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
        function New-PlanV([string]$VmName) {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue $VmName -Force
            return (Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        function New-InPlaceCtx([string]$RunDir, [hashtable]$Over) {
            $c = @{ RunDir = $RunDir; VcCred = $script:VcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                    InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 0; CutoverWaitSeconds = 30; NoAddressProbe = $false }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Reset-Vms { $script:PowerLog.Clear(); $script:Busy = @(); $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' } } }
        $script:OldId = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }
    }
    It 'shuts the old VM down, probes the addresses free and records oldVm in the state' {
        Reset-Vms
        $plan = New-PlanV 'UAG1-OLD'; $run = New-Run @($plan.Row)
        $ctx = New-InPlaceCtx $run @{}
        $lines = . { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId } 6>&1 | ForEach-Object { "$_" }
        $script:Sd.Ok | Should -BeTrue
        @($script:Sd.Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('shutdown:ok')
        @($script:PowerLog) | Should -Be @('open', 'stop vm-9 45', 'close')
        ($lines -join "`n") | Should -Match "shutdown\s+of\s+the\s+appliance\s+being\s+replaced:\s+VM\s+'UAG1-OLD'\s+through\s+vCenter[\s\S]*UAG1-OLD:\s+powered\s+off\s+after\s+12\s+s[\s\S]*the\s+addresses\s+of\s+the\s+replacement\s+are\s+free\s+\(192\.0\.2\.10,\s+198\.51\.100\.10\)"
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'exported'; $st.steps.shutdown.result | Should -Be 'ok'; $st.steps.shutdown.detail | Should -Match "'UAG1-OLD' powered off \(guest\) after 12 s"
        $st.oldVm.id | Should -Be 'vm-9'; $st.oldVm.name | Should -Be 'UAG1-OLD'; $st.oldVm.powerStateBefore | Should -Be 'POWERED_ON'
    }
    It 'leaves a VM already off alone, and powers the old VM on again when an address stays in use' {
        Reset-Vms; $script:Vms['UAG1-OLD'].State = 'POWERED_OFF'
        $plan = New-PlanV 'UAG1-OLD'; $run = New-Run @($plan.Row)
        $ctx = New-InPlaceCtx $run @{}
        $lines = . { $script:Sd2 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId } 6>&1 | ForEach-Object { "$_" }
        $script:Sd2.Ok | Should -BeTrue
        @($script:PowerLog) | Should -Be @('open', 'close') -Because 'no power action on a VM already off'
        ($lines -join "`n") | Should -Match "'UAG1-OLD' is already powered off \(shut down earlier\)"
        Reset-Vms; $script:Busy = @('198.51.100.10')
        $run2 = New-Run @($plan.Row)
        $ctx2 = New-InPlaceCtx $run2 @{}
        $lines2 = . { $script:Sd3 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx2 -OldIdentity $script:OldId } 6>&1 | ForEach-Object { "$_" }
        $script:Sd3.Ok | Should -BeFalse
        @($script:PowerLog) | Should -Be @('open', 'stop vm-9 45', 'start vm-9', 'close')
        $script:Vms['UAG1-OLD'].State | Should -Be 'POWERED_ON'
        ($lines2 -join "`n") | Should -Match 'address\(es\)\s+still\s+in\s+use\s+after\s+the\s+power-off:\s+198\.51\.100\.10\s+\(answers\s+ICMP\)[\s\S]*UAG1-OLD:\s+powered\s+on\s+again\s+after\s+3\s+s[\s\S]*\[FAILED\]\s+shutdown:\s+another\s+host\s+answers\s+on\s+198\.51\.100\.10\s+\(answers\s+ICMP\);\s+the\s+old\s+appliance\s+was\s+powered\s+on\s+again'
        $st = Get-UagState -RunDir $run2 -Name 'UAG1'
        $st.state | Should -Be 'failed'; $st.steps.shutdown.result | Should -Be 'failed'
    }
    It 'quiesces the old appliance, waits for its 503 and drains before the shutdown with -DrainSeconds' {
        Reset-Vms; Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $plan = New-PlanV 'UAG1-OLD'; $run = New-Run @($plan.Row)
        $ctx = New-InPlaceCtx $run @{ DrainSeconds = 20; NoAddressProbe = $true }
        $lines = . { $script:Sd4 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId } 6>&1 | ForEach-Object { "$_" }
        $script:Sd4.Ok | Should -BeTrue
        ($lines -join "`n") | Should -Match "after\s+a\s+drain\s+of\s+20\s+s[\s\S]*old1\.example\.test:\s+quiesceMode\s+set\s+to\s+true\s+\(drain\)[\s\S]*old1\.example\.test:\s+https://192\.0\.2\.50/favicon\.ico\s+answered\s+503\s+after\s+\d+\s+s\s+\(out\s+of\s+the\s+pool\)[\s\S]*draining\s+20\s+s\s+before\s+the\s+shutdown[\s\S]*UAG1-OLD:\s+powered\s+off\s+after\s+12\s+s"
        @($script:Log) | Should -Contain "setq $($script:OldBase) true"
        $idxQ = [array]::IndexOf(@($script:Log), "setq $($script:OldBase) true")
        $idxQ | Should -BeGreaterOrEqual 0
        @($script:PowerLog) | Should -Be @('open', 'stop vm-9 45', 'close')
    }
    It 'restores: powers the old VM on when the replacement is absent, hands over when it is powered on, names the export when the old VM is gone' {
        $plan = New-PlanV 'UAG1-OLD'
        # 1. The replacement is absent: the old VM comes back.
        Reset-Vms; $script:Vms['UAG1-OLD'].State = 'POWERED_OFF'
        $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
        $ctx = New-InPlaceCtx $run @{}
        $lines = . { $script:Rs1 = @(Invoke-UagInPlaceRestore -Plan $plan -Context $ctx -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1 | ForEach-Object { "$_" }
        @($script:Rs1 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:ok')
        @($script:PowerLog) | Should -Be @('open', 'start vm-9', 'close')
        ($lines -join "`n") | Should -Match "the\s+replacement\s+'UAG1'\s+is\s+absent;\s+powering\s+'UAG1-OLD'\s+on\s+again[\s\S]*\[restored\]\s+'UAG1-OLD'\s+powered\s+on\s+again\s+\(the\s+replacement\s+is\s+absent\);\s+-Resume\s+shuts\s+it\s+down\s+again\s+and\s+deploys"
        (Get-UagState -RunDir $run -Name 'UAG1').steps.restore.result | Should -Be 'ok'
        # 2. The replacement is powered on: both exist, the operator decides.
        Reset-Vms; $script:Vms['UAG1-OLD'].State = 'POWERED_OFF'; $script:Vms['UAG1'] = @{ Id = 'vm-10'; State = 'POWERED_ON' }
        $lines2 = . { $script:Rs2 = @(Invoke-UagInPlaceRestore -Plan $plan -Context $ctx -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1 | ForEach-Object { "$_" }
        @($script:Rs2 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:skipped')
        @($script:PowerLog) | Should -Be @('open', 'close')
        ($lines2 -join "`n") | Should -Match "\[action\s+needed\]\s+both\s+VMs\s+exist:\s+'UAG1'\s+is\s+powered\s+on\s+\(its\s+verification\s+failed\)\s+and\s+'UAG1-OLD'\s+is\s+powered\s+off\.\s+To\s+roll\s+back:\s+power\s+'UAG1'\s+off,\s+then\s+'UAG1-OLD'\s+on,\s+in\s+vCenter\.\s+To\s+go\s+on:\s+fix\s+the\s+cause\s+and\s+-Resume"
        # 3. The old VM is gone: the export is the rollback. 0.11.7: the old VM
        #    'UAG1-OLD' does not carry the replacement's name, so ovftool --overwrite never deleted it,
        #    and the text no longer says so (it did through 0.11.6).
        Reset-Vms; $script:Vms = @{}
        $lines3 = . { $script:Rs3 = @(Invoke-UagInPlaceRestore -Plan $plan -Context $ctx -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1 | ForEach-Object { "$_" }
        @($script:Rs3 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:skipped')
        ($lines3 -join "`n") | Should -Match "the\s+old\s+VM\s+'UAG1-OLD'\s+\(vm-9\)\s+is\s+no\s+longer\s+in\s+vCenter\s+\(nothing\s+of\s+this\s+run\s+deletes\s+a\s+VM\s+there;\s+the\s+tasks\s+and\s+events\s+of\s+vCenter\s+name\s+who\s+removed\s+it\)\s+and\s+the\s+replacement\s+'UAG1'\s+is\s+absent;\s+the\s+rollback\s+is\s+the\s+export\s+under\s+export/UAG1/"
        ($lines3 -join "`n") | Should -Not -Match 'deleted\s+by\s+ovftool'
        # 4. No record of the old VM.
        $run4 = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run4 -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        $lines4 = . { $script:Rs4 = @(Invoke-UagInPlaceRestore -Plan $plan -Context $ctx -State (Get-UagState -RunDir $run4 -Name 'UAG1')) } 6>&1 | ForEach-Object { "$_" }
        @($script:Rs4 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:failed')
        ($lines4 -join "`n") | Should -Match 'no record of the old VM in state/UAG1\.json'
    }
    It 'prints the in-place retirement checklist, and its same-name variant' {
        $plan = New-PlanV 'UAG1-OLD'
        $l = Get-UagRetirementChecklist -Plan $plan -OldIdentity ([pscustomobject]@{ Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' }) -OldFqdn 'old1.example.test' -InPlace -OldVmName 'UAG1-OLD'
        ($l -join "`n") | Should -Match "replaced appliance UAG1 \(old1\.example\.test, 192\.0\.2\.99, 198\.51\.100\.99; replaced in place by UAG1\):[\s\S]*1\. The old VM 'UAG1-OLD' is powered off in vCenter with its disks: it is the rollback \(power UAG1 off, then 'UAG1-OLD' on\)[\s\S]*3\. Delete the old VM by hand after the soak period\. This script never deletes a VM\." -Because 'the checklist lines are returned unwrapped'
        ($l -join "`n") | Should -Not -Match 'pool entry'
        $l[-1] | Should -Match '^  6\. Security workarounds are not carried over' -Because 'the in-place checklist ends with the same line (0.10.4)'
        $l2 = Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'old1.example.test' -InPlace -OldVmName 'UAG1'
        ($l2 -join "`n") | Should -Match "1\. The old VM had the same name and was deleted by ovftool --overwrite after the export and the shutdown \(-AllowOverwrite\); the rollback is the export below deployed with the previous OVA\.[\s\S]*3\. Nothing to delete: the old VM is gone"
    }
    It 'leaves the old VM off and writes restore skipped when a VM under the replacement''s name with another id holds the address (0.9.0); the same-name old VM counts as absent' {
        Reset-Vms; $script:Busy = @('198.51.100.10'); $script:Vms['UAG1'] = @{ Id = 'vm-10'; State = 'POWERED_ON' }
        $plan = New-PlanV 'UAG1-OLD'; $run = New-Run @($plan.Row)
        # 0.11.6: the VM of the earlier attempt is one the pre-flight named; a VM it did
        # not name stops the row before the shutdown (tests/UAD.Fix0116.FinalHazard.Tests.ps1).
        $plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-10') -Force
        $ctx = New-InPlaceCtx $run @{}
        $lines = . { $script:Sd5 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId } 6>&1 | ForEach-Object { "$_" }
        $script:Sd5.Ok | Should -BeFalse
        @($script:PowerLog) | Should -Be @('open', 'stop vm-9 45', 'close') -Because 'no power-on against a replacement holding the addresses'
        @($script:Sd5.Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('shutdown:failed', 'restore:skipped')
        ($lines -join "`n") | Should -Match (W "[action needed] another host answers on 198.51.100.10 (answers ICMP); the replacement VM 'UAG1' exists in vCenter (POWERED_ON), so the old VM stays off: check both by hand")
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'; $st.steps.shutdown.result | Should -Be 'failed'; $st.steps.restore.result | Should -Be 'skipped'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
        $script:Vms['UAG1-OLD'].State | Should -Be 'POWERED_OFF'
        # The same-name case: the only hit under the replacement's name is the old VM itself, so the power-on of 0.8.0 runs.
        Reset-Vms; $script:Busy = @('198.51.100.10'); $script:Vms = @{ 'UAG1' = @{ Id = 'vm-9'; State = 'POWERED_ON' } }
        $same = New-PlanV 'UAG1'; $run2 = New-Run @($same.Row)
        $null = . { $script:Sd6 = Invoke-UagInPlaceShutdown -Plan $same -Context (New-InPlaceCtx $run2 @{}) -OldIdentity $script:OldId } 6>&1
        $script:Sd6.Ok | Should -BeFalse
        @($script:PowerLog) | Should -Be @('open', 'stop vm-9 45', 'start vm-9', 'close')
        (Get-UagState -RunDir $run2 -Name 'UAG1').steps.PSObject.Properties['restore'] | Should -BeNullOrEmpty
        Get-UagCycleRowOutcome -State (Get-UagState -RunDir $run2 -Name 'UAG1') | Should -Be 'failed'
    }
    It 'with -ChildRunning the restore powers nothing and writes the step skipped with the action needed (0.9.0)' {
        Reset-Vms; $script:Vms['UAG1-OLD'].State = 'POWERED_OFF'
        $plan = New-PlanV 'UAG1-OLD'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'timed out' -Extra @{ oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' }; child = @{ pid = 4188; startedAt = (Get-Date).ToString('o'); timedOut = $true } }
        $lines = . { $script:Rs5 = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-InPlaceCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1') -ChildRunning) } 6>&1 | ForEach-Object { "$_" }
        @($script:Rs5 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:skipped')
        @($script:PowerLog) | Should -BeNullOrEmpty -Because 'no vCenter session is opened and nothing is powered'
        ($lines -join "`n") | Should -Match (W "[action needed] the child (pid 4188) still runs; when its window has ended, -Resume judges its transcript. No power change: the old VM 'UAG1-OLD' stays off while the replacement 'UAG1' may still be uploading")
        $script:Vms['UAG1-OLD'].State | Should -Be 'POWERED_OFF'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.result | Should -Be 'skipped'; $st.child.timedOut | Should -BeTrue
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
}

Describe 'Invoke-UagCycleRow with -InPlace (0.8.0)' {
    BeforeAll {
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = "https://$($Row.Fqdn):$($Row.Port)"; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Get-UagStats { param([string]$Token) return [pscustomobject]@{ uagVersion = '26.06.1' } }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild) throw 'the deploy must not start' }
        # The old appliance holds the very addresses of the INI: refused by a cycle, the point of -InPlace.
        $script:OldIdentity2 = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.10'; Ip1 = '198.51.100.10' }
        function Invoke-UagExportRow {
            param($Row, [hashtable]$Context)
            return [pscustomobject]@{ Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port; Status = 'OK'; IniStatus = 'OK'; Files = @(); Detail = 'stub export'; Identity = $script:OldIdentity2; DurationSec = 0.1; Lines = @() }
        }
        $script:SdOk = $true
        function Invoke-UagInPlaceShutdown {
            param($Plan, [hashtable]$Context, $OldIdentity)
            $script:Log.Add("shutdown $($OldIdentity.Ip0)")
            $res = if ($script:SdOk) { 'ok' } else { 'failed' }
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State $(if ($script:SdOk) { 'exported' } else { 'failed' }) -Step 'shutdown' -Result $res -Detail 'stub' -Extra @{ oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            return [pscustomobject]@{ Ok = $script:SdOk; Rows = @((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result $res -Detail 'stub')); OldVm = $null }
        }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return $script:NewAuth }
        $script:CtxIP = @{ Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261101-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                           BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $true; CutoverWaitSeconds = 30
                           InPlace = $true; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true }
    }
    It 'runs the shutdown after the export instead of the address rule, and stops the row when the shutdown fails' {
        $script:Log.Clear(); $script:SdOk = $false
        $row = New-Row @{}; $run = New-Run @($row); $plan = New-Plan @{}
        $ctx = $script:CtxIP.Clone(); $ctx.RunDir = $run
        $lines = . { $script:R1 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $false) } 6>&1 | ForEach-Object { "$_" }
        @($script:R1 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:failed')
        ($lines -join "`n") | Should -Not -Match 'reuses ip' -Because 'the address rule of the cycle is off in place'
        @($script:Log) | Should -Contain 'shutdown 192.0.2.10'
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'failed'
    }
    It 'skips the shutdown on a resumed row whose replacement is deployed, and puts the new appliance into service instead of a cut-over' {
        $script:Log.Clear(); Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $row = New-Row @{}; $run = New-Run @($row); $plan = New-Plan @{}
        $script:Health["https://$($plan.Ip0)/favicon.ico"] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } }
        foreach ($step in 'export', 'shutdown', 'deploy', 'verify', 'verify2') { $null = Write-UagState -RunDir $run -Row $row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $row -State 'verified' -Extra @{ oldIdentity = $script:OldIdentity2; oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
        $ctx = $script:CtxIP.Clone(); $ctx.RunDir = $run
        $lines = . { $script:R2 = @(Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true) } 6>&1 | ForEach-Object { "$_" }
        @($script:R2 | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:skipped', 'shutdown:skipped', 'verify:skipped', 'verify2:skipped', 'cutover:ok')
        ($lines -join "`n") | Should -Match "\[resume\]\s+shutdown\s+done\s+earlier\s+in\s+this\s+run\s+\(the\s+replacement\s+is\s+deployed\)[\s\S]*into\s+service:\s+un-quiesce\s+UAG1\s+and\s+require\s+200\s+on\s+https://192\.0\.2\.10/favicon\.ico\s+\(in\s+place:\s+the\s+old\s+VM\s+'UAG1-OLD'\s+stays\s+powered\s+off\)[\s\S]*new\s+appliance:\s+quiesceMode\s+set\s+to\s+false[\s\S]*answered\s+200\s+after\s+\d+\s+s\s+\(in\s+service\)[\s\S]*\[done\]\s+UAG1:\s+in\s+service:\s+UAG1\s+answers\s+200\s+on\s+https://192\.0\.2\.10/favicon\.ico;\s+the\s+old\s+VM\s+'UAG1-OLD'\s+stays\s+powered\s+off\s+as\s+the\s+rollback[\s\S]*replaced\s+in\s+place\s+by\s+UAG1\)"
        @($script:Log | Where-Object { $_ -like "setq $($script:OldBase)*" -or $_ -like "getq $($script:OldBase)*" }).Count | Should -Be 0 -Because 'nothing is read or quiesced on the old appliance'
        @($script:Log | Where-Object { $_ -like 'shutdown*' }).Count | Should -Be 0
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'done'; $st.steps.cutover.result | Should -Be 'ok'; $st.quiesce.cleared | Should -BeTrue; $st.quiesce.oldQuiesced | Should -BeFalse
        $st.steps.cutover.detail | Should -Match 'in service: UAG1 answers 200'
        Test-Path (Join-Path $run 'verify' 'UAG1' 'cutover.txt') | Should -BeTrue
        (Get-Content (Join-Path $run 'verify' 'UAG1' 'cutover.txt') -Raw) | Should -Match 'into service \(in place\) OK'
    }
}

Describe 'Get-UagStartupNotice (the note for the vCenter administrators, 0.8.3)' {
    It 'lists one old and one new VM per done row, from oldVm or VmName, and nothing when no row is done' {
        $row = New-Row @{}; $row | Add-Member -NotePropertyName VmName -NotePropertyValue 'UAG1-2606' -Force
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $run = New-Run @($row)
        @(Get-UagStartupNotice -Plans @($plan) -RunDir $run) | Should -BeNullOrEmpty -Because 'the row is pending'
        $null = Write-UagState -RunDir $run -Row $row -State 'done'
        $l = @(Get-UagStartupNotice -Plans @($plan) -RunDir $run)
        $l[0] | Should -Match '^ACTION FOR THE vCENTER ADMINISTRATORS: automatic startup of VMs\.'
        $l[0] | Should -Match 'The script cannot read or change this setting\.'
        ($l -join "`n") | Should -Match '\| OLD VM \(remove from automatic startup\) \| NEW VM \(add to automatic startup\) \|'
        ($l -join "`n") | Should -Match '\| UAG1-2606\s+\| UAG1\s+\|'
        $l[1] | Should -Match '^\+-+\+-+\+$'
        $null = Write-UagState -RunDir $run -Row $row -Extra @{ oldVm = @{ name = 'uag1-vm-old'; id = 'vm-1'; powerStateBefore = 'POWERED_ON' } }
        (@(Get-UagStartupNotice -Plans @($plan) -RunDir $run) -join "`n") | Should -Match '\| uag1-vm-old\s+\| UAG1\s+\|' -Because 'the in-place record wins over the column'
        $p = Write-UagStartupNotice -Plans @($plan) -RunDir $run 6>$null
        Test-Path $p | Should -BeTrue
        (Get-Content $p -Raw) | Should -Match 'uag1-vm-old'
    }
}

Describe 'A resumed row whose import ended with differences (0.8.14)' {
    It 'takes the import as reviewed on the resume, and only then' {
        $reviewed = [pscustomobject]@{ state = 'importedWithDifferences'; steps = [pscustomobject]@{ import = [pscustomobject]@{ result = 'differences'; files = @() } } }
        $ok = [pscustomobject]@{ state = 'imported'; steps = [pscustomobject]@{ import = [pscustomobject]@{ result = 'ok'; files = @() } } }
        $failed = [pscustomobject]@{ state = 'failed'; steps = [pscustomobject]@{ import = [pscustomobject]@{ result = 'failed'; files = @() } } }
        $none = [pscustomobject]@{ state = 'verified'; steps = [pscustomobject]@{ verify = [pscustomobject]@{ result = 'ok' } } }
        Test-UagImportReviewed -State $reviewed | Should -BeTrue
        Test-UagImportReviewed -State $ok | Should -BeFalse
        Test-UagImportReviewed -State $failed | Should -BeFalse
        Test-UagImportReviewed -State $none | Should -BeFalse
        Test-UagImportReviewed -State $null | Should -BeFalse
    }
}

# -----------------------------------------------------------------------------
#  0.9.0: the cycle in blocks
# -----------------------------------------------------------------------------

Describe 'Get-UagCycleBlocks (0.9.0)' {
    BeforeAll {
        function script:New-BlockPlans([object[]]$Rows) {
            $ordered = @(Get-UagOrderedRows -Rows $Rows)
            return @($ordered | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
        }
    }
    It 'ranks the blocks by their smallest Order (A at 1 and 3, B at 2 and 4: A then B), keeps Seq inside a block and numbers Pos over the run' {
        $rows = @((New-Row @{ Name = 'UAG1'; Fqdn = 'u1'; Pair = 'A'; Order = '1'; Line = 2 }), (New-Row @{ Name = 'UAG2'; Fqdn = 'u2'; Pair = 'B'; Order = '2'; Line = 3 }),
                  (New-Row @{ Name = 'UAG3'; Fqdn = 'u3'; Pair = 'A'; Order = '3'; Line = 4 }), (New-Row @{ Name = 'UAG4'; Fqdn = 'u4'; Pair = 'B'; Order = '4'; Line = 5 }))
        $plans = New-BlockPlans $rows
        $blocks = @(Get-UagCycleBlocks -Plans $plans)
        @($blocks | ForEach-Object { "$($_.Index):$($_.Key):$($_.Label):$($_.Size)" }) | Should -Be @('1:pair A:pair A:2', '2:pair B:pair B:2')
        @($blocks[0].Members | ForEach-Object { "$($_.Name) $($_.Block) b$($_.BlockIndex) s$($_.Seq) p$($_.Pos)" }) | Should -Be @('UAG1 pair A b1 s1 p1', 'UAG3 pair A b1 s2 p2')
        @($blocks[1].Members | ForEach-Object { "$($_.Name) $($_.Block) b$($_.BlockIndex) s$($_.Seq) p$($_.Pos)" }) | Should -Be @('UAG2 pair B b2 s1 p3', 'UAG4 pair B b2 s2 p4')
        $blocks[0].Rank | Should -Be 1; $blocks[1].Rank | Should -Be 2; $blocks[0].Line | Should -Be 2; $blocks[1].Line | Should -Be 3
        foreach ($p in $plans) { $p.BlockSize | Should -Be 2 }
    }
    It 'puts a blank Order last, breaks ties by the sheet line, makes a row without Pair a block of one, trims the Pair and keeps its case' {
        $rows = @((New-Row @{ Name = 'UAG7'; Fqdn = 'u7'; Line = 2 }), (New-Row @{ Name = 'UAG1'; Fqdn = 'u1'; Pair = ' A '; Order = '2'; Line = 3 }),
                  (New-Row @{ Name = 'UAG2'; Fqdn = 'u2'; Pair = 'a'; Order = '2'; Line = 4 }), (New-Row @{ Name = 'UAG3'; Fqdn = 'u3'; Pair = 'A'; Order = '5'; Line = 5 }), (New-Row @{ Name = 'UAG8'; Fqdn = 'u8'; Line = 6 }))
        $blocks = @(Get-UagCycleBlocks -Plans (New-BlockPlans $rows))
        @($blocks | ForEach-Object { $_.Key }) | Should -Be @('pair A', 'pair a', 'row UAG7', 'row UAG8')
        @($blocks[0].Members | ForEach-Object { $_.Name }) | Should -Be @('UAG1', 'UAG3')
        $blocks[0].Pair | Should -Be 'A'; $blocks[1].Pair | Should -Be 'a'; $blocks[2].Pair | Should -Be ''
        $blocks[2].Rank | Should -Be ([int]::MaxValue); $blocks[2].Line | Should -Be 2; $blocks[3].Line | Should -Be 6
        @($blocks | ForEach-Object { $_.Members } | ForEach-Object { $_.Pos }) | Should -Be @(1, 2, 3, 4, 5)
        $blocks[2].Members[0].Seq | Should -Be 1; $blocks[2].Members[0].BlockIndex | Should -Be 3; $blocks[2].Members[0].BlockSize | Should -Be 1
        @(Get-UagCycleBlocks -Plans @()) | Should -BeNullOrEmpty
    }
}

Describe 'Get-UagCycleRowConflicts (0.9.0)' {
    BeforeAll {
        function script:New-ConflictRow([string]$Name, [string]$Fqdn, [string]$VmName, [int]$Line) {
            $r = New-Row @{ Name = $Name; Fqdn = $Fqdn; Line = $Line }
            if ($VmName) { $r | Add-Member -NotePropertyName VmName -NotePropertyValue $VmName -Force }
            return $r
        }
    }
    It 'refuses two selected rows naming one appliance, case-insensitively' {
        $c = Get-UagCycleRowConflicts -Rows @((New-ConflictRow 'UAG1' 'Uag1.example.test' '' 2), (New-ConflictRow 'UAG9' 'uag1.example.test' '' 3))
        @($c.Errors) | Should -Be @('rows UAG1 and UAG9 name the same appliance (uag1.example.test)')
        @((Get-UagCycleRowConflicts -Rows @((New-ConflictRow 'UAG1' 'Uag1.example.test' '' 2), (New-ConflictRow 'UAG9' 'uag1.example.test' '' 3)) -InPlace).Errors).Count | Should -Be 1
    }
    It 'refuses two in-place rows naming one VM to shut down (one through VmName, one through Name), accepts the same side by side and distinct rows' {
        $rows = @((New-ConflictRow 'UAG1' 'a.example.test' '' 2), (New-ConflictRow 'UAG2' 'b.example.test' 'UAG1' 3))
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace).Errors) | Should -Be @("rows UAG1 and UAG2 name the same VM to shut down ('UAG1')")
        @((Get-UagCycleRowConflicts -Rows $rows).Errors) | Should -BeNullOrEmpty -Because 'side by side nothing is shut down'
        @((Get-UagCycleRowConflicts -Rows @((New-ConflictRow 'UAG1' 'a.example.test' 'uag1-old' 2), (New-ConflictRow 'UAG2' 'b.example.test' 'uag2-old' 3)) -InPlace).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows @() -InPlace).Errors) | Should -BeNullOrEmpty
    }
}

Describe 'Get-UagCycleBlockEstimate (0.9.0)' {
    It 'pins the figures of the estimate: a block of one 16, two members at limit 2 22 (down 16 and 21), four at limit 2 39 (waiting from 17), four at limit 4 33, the console path 16 per row' {
        $one = Get-UagCycleBlockEstimate -Size 1 -Limit 1 -Windows $false -InPlace $true -Import $true
        $one.Minutes | Should -Be 16 -Because '16.5 rounds to even'; $one.PerRow | Should -Be 16; $one.Members[0].Down | Should -Be 16
        $two = Get-UagCycleBlockEstimate -Size 2 -Limit 2 -Windows $true -InPlace $true -Import $true
        $two.Minutes | Should -Be 22; $two.Members[0].Down | Should -Be 16; $two.Members[1].Down | Should -Be 21
        $two.Members[0].ChildEnd | Should -Be 8.2; $two.Members[1].ChildEnd | Should -Be 8.9; $two.Members[1].TailStart | Should -Be 17 -Because 'tails run in strict Seq'
        $four2 = Get-UagCycleBlockEstimate -Size 4 -Limit 2 -Windows $true -InPlace $true -Import $true
        $four2.Minutes | Should -Be 39; $four2.WaitFor | Should -Be 17
        $four2.Members[2].Launch | Should -Be 17 -Because 'the third member is shut down only after the first tail'
        $four4 = Get-UagCycleBlockEstimate -Size 4 -Limit 4 -Windows $true -InPlace $true -Import $true
        $four4.Minutes | Should -Be 33; $four4.WaitFor | Should -Be 0
        $console = Get-UagCycleBlockEstimate -Size 2 -Limit 4 -Windows $false -InPlace $true -Import $true
        $console.PerRow | Should -Be 16; $console.Minutes | Should -Be 33 -Because 'one slot: two rows of 16.5 min'
        (Get-UagCycleBlockEstimate -Size 2 -Limit 2 -Windows $true -InPlace $true -Import $true -TailOrder Finish).Minutes | Should -Be 22
    }
    It 'drops the import minute without -ImportAfterDeploy, the shutdown side by side, and honors a timings table' {
        (Get-UagCycleBlockEstimate -Size 2 -Limit 2 -Windows $true -InPlace $true -Import $false).Minutes | Should -Be 20
        (Get-UagCycleBlockEstimate -Size 1 -Limit 1 -Windows $false -InPlace $true -Import $false).PerRow | Should -Be 16 -Because '15.5 rounds to even'
        $side = Get-UagCycleBlockEstimate -Size 1 -Limit 1 -Windows $false -InPlace $false -Import $true
        $side.Members[0].Down | Should -Be 0; $side.Members[0].Launch | Should -Be 0; $side.Minutes | Should -Be 16
        $t = Get-UagCycleTimings
        $t.childMinutesAlone | Should -Be 7.0; $t.childMinutesShared | Should -Be 7.5; $t.serviceWaitMinutes | Should -Be 1.0
        $fast = @{ shutdownMinutes = 1; childMinutesAlone = 10; childMinutesShared = 10; adminApiMinutes = 1; serviceWaitMinutes = 1; verifyMinutes = 1; importMinutes = 1; verify2Minutes = 1; intoServiceMinutes = 1 }
        (Get-UagCycleBlockEstimate -Size 1 -Limit 1 -Windows $false -InPlace $true -Import $true -Timings $fast).PerRow | Should -Be 17
        (Get-UagCycleBlockEstimate -Size 0 -Limit 1 -Windows $false -InPlace $true -Import $true).Minutes | Should -Be 0
    }
}

Describe 'Test-UagCycleBlockPlan (0.9.0)' {
    BeforeAll {
        # The rows are copied before every use: a plan test changes Pair values, and the shared rows must stay as declared.
        function script:Copy-Rows([object[]]$Rows) { return @($Rows | ForEach-Object { $_.PSObject.Copy() }) }
        function script:New-PlanBlocks([object[]]$Rows) {
            $ordered = @(Get-UagOrderedRows -Rows (Copy-Rows $Rows))
            $plans = @($ordered | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
            return @(Get-UagCycleBlocks -Plans $plans)
        }
        function script:Set-PairAll([object[]]$Rows, [string]$Pair) { $c = Copy-Rows $Rows; foreach ($r in $c) { $r.Pair = $Pair }; return $c }
        $script:PairRows = @((New-Row @{ Name = 'UAG1'; Fqdn = 'u1'; Pair = 'A'; Order = '1'; Line = 2 }), (New-Row @{ Name = 'UAG3'; Fqdn = 'u3'; Pair = 'A'; Order = '3'; Line = 4 }))
        $script:FourRows = $script:PairRows + @((New-Row @{ Name = 'UAG2'; Fqdn = 'u2'; Pair = 'B'; Order = '2'; Line = 3 }), (New-Row @{ Name = 'UAG4'; Fqdn = 'u4'; Pair = 'B'; Order = '4'; Line = 5 }))
    }
    It 'warns about the whole fleet only in place, on the windows path, with one block holding every selected row of two or more, and scopes the wording with -FleetCount' {
        $one = New-PlanBlocks $script:PairRows
        $w = Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        @($w.Warnings) | Should -Be @('block 1 (pair A) holds every selected row (2 of 2): the whole fleet is out of service until its first replacement is in service; split the rows over two Pair values unless this is intended')
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -FleetCount 4).Warnings) | Should -Be @('block 1 (pair A) holds every selected row (2 of 2): every selected appliance is out of service until its first replacement is in service; split the rows over two Pair values unless this is intended')
        $all = New-PlanBlocks (Set-PairAll $script:FourRows 'A')
        @((Test-UagCycleBlockPlan -Blocks $all -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Warnings) | Should -Be @('block 1 (pair A) holds every selected row (4 of 4): 2 of 4 appliances are out of service together from the first shutdown on and nothing else is selected to take their place; split the rows over two Pair values unless this is intended')
        @((Test-UagCycleBlockPlan -Blocks (New-PlanBlocks @($script:PairRows[0])) -Total 1 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Warnings) | Should -BeNullOrEmpty -Because 'one selected row'
        @((Test-UagCycleBlockPlan -Blocks (New-PlanBlocks $script:FourRows) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Warnings) | Should -BeNullOrEmpty -Because 'two blocks'
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true).Warnings) | Should -BeNullOrEmpty -Because 'the console path takes one appliance down at a time'
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $false -ImportAfterDeploy $true).Warnings) | Should -BeNullOrEmpty -Because 'side by side nothing is down together'
    }
    It 'writes one line per block by path and mode, the SAML clause on a later block and the tail order in effect' {
        $blocks = New-PlanBlocks ($script:FourRows + @((New-Row @{ Name = 'UAG7'; Fqdn = 'u7'; Line = 6 })))
        $inWin = Test-UagCycleBlockPlan -Blocks $blocks -Total 5 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        # One row per block for the block table of the plan (Block, Pair, Rows, Out of service together, About), where one sentence per block stood.
        $cells = { param($r) "$($r.Block)|$($r.Pair)|$($r.Rows)|$($r.OutOfService)|$($r.About)" }
        @($inWin.Table) | Should -HaveCount 3
        (& $cells $inWin.Table[0]) | Should -Be '1|A|UAG1, UAG3|2 of 5|22 min'
        (& $cells $inWin.Table[2]) | Should -Be '3|-|UAG7|1 of 5|16 min' -Because 'a row without a Pair is a block of its own'
        $inWin.TailOrder | Should -Be 'After its child, each row''s chain runs in Seq (the sheet order inside the block; -TailOrder Finish takes the order the children finish).'
        @($inWin.Remarks) | Should -BeNullOrEmpty
        $inCon = Test-UagCycleBlockPlan -Blocks $blocks -Total 5 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true -TailOrder Finish
        (& $cells $inCon.Table[0]) | Should -Be '1|A|UAG1, UAG3|one at a time|16 min each'
        (& $cells $inCon.Table[2]) | Should -Be '3|-|UAG7|1 of 5|16 min'
        $inCon.TailOrder | Should -Be 'After its child, each row''s chain runs in the order the children finish (-TailOrder Finish).'
        $side = Test-UagCycleBlockPlan -Blocks $blocks -Total 5 -Limit 2 -Windows $true -InPlace $false -ImportAfterDeploy $true
        (& $cells $side.Table[0]) | Should -Be '1|A|UAG1, UAG3|none|' -Because 'side by side nothing is out of service and no minutes are estimated'
        (& $cells $side.Table[2]) | Should -Be '3|-|UAG7|none|'
        @($side.Remarks) | Should -Be @("Side by side: every row of a block is replaced in its block; the old appliances keep serving until each row's cut-over.")
        $three = New-PlanBlocks (Set-PairAll $script:FourRows[0..2] 'A')
        (& $cells (Test-UagCycleBlockPlan -Blocks $three -Total 3 -Limit 2 -Windows $true -InPlace $false -ImportAfterDeploy $true).Table[0]) | Should -Be '1|A|UAG1, UAG2, UAG3|none|'
        $over = Test-UagCycleBlockPlan -Blocks (New-PlanBlocks (Set-PairAll $script:FourRows 'A')) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        (& $cells $over.Table[0]) | Should -Be '1|A|UAG1, UAG2, UAG3, UAG4|up to 2 of 4 at a time|39 min'
        $saml = Copy-Rows $script:FourRows
        foreach ($r in $saml) { $r.AuthMode = 'SAML' }
        $sl = Test-UagCycleBlockPlan -Blocks (New-PlanBlocks $saml) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        (& $cells $sl.Table[1]) | Should -Be '2|B|UAG2, UAG4|2 of 4|22 min'
        # 0.10.3: the browser sign-ins of a block are asked for at its start, so the plan says it once for every block
        # (a remark per later block had warned of a second login for a session expired since the prologue).
        $signIn = 'SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of every block.'
        @($sl.Remarks) | Should -Be @($signIn)
        ($sl.Remarks -join ' ') | Should -Not -Match 'may open again'
        # The table as printed: the columns of the plan, the remark and the tail order under it.
        $shown = (. { Write-UagCycleBlockTable -BlockPlan $sl -Width 100 } 6>&1 | ForEach-Object { "$_" }) -join "`n"
        $shown | Should -Match 'Block\s+Pair\s+Rows\s+Out of service together\s+About'
        $shown | Should -Match '2\s+B\s+UAG2, UAG4\s+2 of 4\s+22 min'
        $shown | Should -Match (W $signIn)
        @([regex]::Matches($shown, 'SAML rows:')).Count | Should -Be 1 -Because 'said once under the table, not per block'
    }
    It 'notes a block larger than the limit with its two figures, interleaved Order values (also on a narrowed selection) and rows without Pair' {
        $over = Test-UagCycleBlockPlan -Blocks (New-PlanBlocks (Set-PairAll $script:FourRows 'A')) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        @($over.Notes) | Should -Contain 'block 1 has 4 rows and -ThrottleLimit 2: rows 3 and 4 wait, still serving, until a window is free and the running row''s chain has ended (about 17 min after the block starts); the block takes about 39 min'
        $three = Test-UagCycleBlockPlan -Blocks (New-PlanBlocks (Set-PairAll $script:FourRows[0..2] 'A')) -Total 3 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true
        @($three.Notes | Where-Object { $_ -like 'block 1 has 3 rows and -ThrottleLimit 2: row 3 wait*' }).Count | Should -Be 1
        @((Test-UagCycleBlockPlan -Blocks (New-PlanBlocks $script:FourRows) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Notes) | Should -Contain 'the Order values of blocks 1 and 2 interleave; blocks run by their smallest Order'
        $narrow = New-PlanBlocks @($script:FourRows | Where-Object { $_.Name -ne 'UAG4' })
        @((Test-UagCycleBlockPlan -Blocks $narrow -Total 3 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Notes) | Should -Contain 'the Order values of blocks 1 and 2 interleave; blocks run by their smallest Order' -Because 'A at 1 and 3, B at 2, narrowed by -Only'
        $plain = Copy-Rows $script:FourRows; $plain[1].Order = '2'; $plain[2].Order = '3'
        @((Test-UagCycleBlockPlan -Blocks (New-PlanBlocks $plain) -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Notes) | Should -Not -Contain 'the Order values of blocks 1 and 2 interleave; blocks run by their smallest Order'
        $singles = New-PlanBlocks @((New-Row @{ Name = 'UAG7'; Fqdn = 'u7'; Line = 2 }), (New-Row @{ Name = 'UAG8'; Fqdn = 'u8'; Line = 3 }))
        @((Test-UagCycleBlockPlan -Blocks $singles -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Notes) | Should -Contain 'rows without Pair run one at a time (about 16 min each); give rows allowed to go down together one Pair value'
        @((Test-UagCycleBlockPlan -Blocks $singles -Total 2 -Limit 2 -Windows $true -InPlace $false -ImportAfterDeploy $true).Notes) | Should -Contain 'rows without Pair run one at a time; give rows allowed to go down together one Pair value'
        @((Test-UagCycleBlockPlan -Blocks $singles -Total 2 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true).Notes | Where-Object { $_ -like 'rows without Pair*' }).Count | Should -Be 0 -Because 'the console path runs one at a time anyway'
    }
    It 'notes the platform only with the limit bound, the prompts with and without -AllowChildPrompts, the no-prompt switch and -OvfToolPrompts with -InPlace' {
        $one = New-PlanBlocks $script:PairRows
        $platform = '-ThrottleLimit above 1 needs Windows (separate windows); on this platform the children run one after the other'
        $bound = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $false -InPlace $true -ImportAfterDeploy $true -LimitBound $true).Notes)
        if ($IsWindows) { $bound | Should -Not -Contain $platform } else { $bound | Should -Contain $platform }
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true -LimitBound $false).Notes) | Should -Not -Contain $platform
        $snmp = @('SNMP v1/v2c community name')
        $with = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -Prompts $snmp -AllowChildPrompts $true -LimitBound $true -ChildTimeoutGiven $false).Notes)
        $with | Should -Contain '-ChildTimeoutMinutes 30 in effect: child prompts are predicted; give the parameter to change it'
        $with | Should -Contain '-AllowChildPrompts with -InPlace: an appliance is powered off while its window waits on the keyboard; -ChildTimeoutMinutes 30 bounds the wait'
        $with | Should -Not -Contain '-AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run'
        $given = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -Prompts $snmp -AllowChildPrompts $true -LimitBound $true -ChildTimeoutGiven $true -ChildTimeoutMinutes 45).Notes)
        @($given | Where-Object { $_ -like '*in effect: child prompts are predicted*' }).Count | Should -Be 0 -Because 'the parameter was given'
        $given | Should -Contain '-AllowChildPrompts with -InPlace: an appliance is powered off while its window waits on the keyboard; -ChildTimeoutMinutes 45 bounds the wait'
        $side = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $false -ImportAfterDeploy $true -Prompts $snmp -AllowChildPrompts $true -LimitBound $true).Notes)
        @($side | Where-Object { $_ -like '*-AllowChildPrompts with -InPlace*' }).Count | Should -Be 0
        $without = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $false -InPlace $true -ImportAfterDeploy $true -Prompts $snmp -AllowChildPrompts $false -LimitBound $true).Notes)
        $promptNote = 'the INIs predict a child prompt (SNMP v1/v2c community name); without -AllowChildPrompts the children run one after the other in this console'
        if ($IsWindows) { $without | Should -Contain $promptNote } else { $without | Should -Not -Contain $promptNote -Because 'off Windows the platform keeps the children in this console; the platform note says so' }
        @($without | Where-Object { $_ -like '*-ChildTimeoutMinutes*' }).Count | Should -Be 0
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -Prompts @() -AllowChildPrompts $true -LimitBound $true).Notes) | Should -Contain '-AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run'
        $ovf = @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true -OvfToolPrompts $true).Notes)
        $ovf | Should -Contain '-OvfToolPrompts with -InPlace: ovftool asks for the vCenter password in this console after the old appliance is powered off; answer at once, or pass -VCenterCredential'
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 1 -Windows $false -InPlace $false -ImportAfterDeploy $true -OvfToolPrompts $true).Notes | Where-Object { $_ -like '-OvfToolPrompts with -InPlace*' }).Count | Should -Be 0
    }
    It 'writes the steps, the gate and the never lines by path and mode' {
        # The steps as a list (the name of each step, its remark, whether it is of the chain per row), where one sentence with arrows stood.
        $steps = { param($p) @($p.Steps | ForEach-Object { "$($_.Name)|$($_.Remark)|$($_.PerRow)" }) }
        $inCon = Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $true -CutoverWaitSeconds 300 -RetireOld $true -ManualCutover $false
        (& $steps $inCon) | Should -Be @('export|old, each row|False', 'shutdown|old, through vCenter, only when the console is free for its replacement|False', 'uagdeploy child|in this console|False',
                                         'verify||True', 'import|the export into the new appliance|True', 'second verification||True', 'into service|un-quiesce new, 200 within 300 s|True', 'retirement checklist||True')
        $inCon.PerRowLead | Should -Be 'per row in this console, in Seq'
        $inCon.Gate | Should -Be 'Next block only when every row of the block is done; a row stopped for review or needing action stops the run; a failed row stops it unless -ContinueOnError.'
        @($inCon.Never) | Should -Be @('a VM deleted', 'an appliance shut down before its export completed or before the console is free for its replacement', 'the old VM powered on again while its replacement is powered on or while its child may still run')
        $inWin = Get-UagCycleStepPlan -InPlace $true -Windows $true -DrainSeconds 60 -ImportAfterDeploy $false -CutoverWaitSeconds 120 -RetireOld $false -ManualCutover $false -TailOrder Finish
        (& $steps $inWin) | Should -Be @('export|old, each row|False', 'quiesce and drain|60 s|False', 'shutdown|old, through vCenter, only when a window slot is free for its replacement|False', 'uagdeploy child|in its own window|False',
                                         'verify||True', 'second verification||True', 'into service|un-quiesce new, 200 within 120 s|True')
        $inWin.PerRowLead | Should -Be 'per row in this console, in the order the children finish'
        $inWin.Never[1] | Should -Be 'an appliance shut down before its export completed or without a window slot for its replacement'
        $side = Get-UagCycleStepPlan -InPlace $false -Windows $true -DrainSeconds 0 -ImportAfterDeploy $true -CutoverWaitSeconds 300 -RetireOld $true -ManualCutover $false
        (& $steps $side) | Should -Be @('export|old, each row|False', "uagdeploy child|in its own window; the old appliances keep serving until each row's cut-over|False",
                                        'verify||True', 'import|the export into the new appliance|True', 'second verification||True', 'cut-over by quiesce|new 200, then old 503, 300 s each|True', 'retirement checklist||True')
        @($side.Never) | Should -Be @('the old VM powered off or deleted', 'the old appliance quiesced before the new one answers 200')
        (& $steps (Get-UagCycleStepPlan -InPlace $false -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $true))[-1] | Should -Be 'cut-over|left to the operator (-ManualCutover)|True'
        # The list as printed: one numbered step per line, the name in a left column, the gate, the never list as bullets.
        $shown = @(. { Write-UagCycleStepPlan -StepPlan $inCon } 6>&1 | ForEach-Object { "$_" })
        $shown | Should -Contain '    2. shutdown              old, through vCenter, only when the console is'
        $shown | Should -Contain '                             free for its replacement'
        $shown | Should -Contain '  Then per row in this console, in Seq:'
        $shown | Should -Contain '    4. verify'
        $shown | Should -Contain '    7. into service          un-quiesce new, 200 within 300 s'
        $shown | Should -Contain '  Never in this run:'
        $shown | Should -Contain '    - a VM deleted'
    }
}

Describe 'Get-UagCycleRowOutcome (0.9.0)' {
    BeforeAll {
        function script:St([hashtable]$h) { return ([pscustomobject]$h | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
        $script:T0 = (Get-Date).AddMinutes(-10).ToString('o'); $script:T1 = (Get-Date).AddMinutes(-5).ToString('o'); $script:T2 = (Get-Date).ToString('o')
    }
    It 'reads every row of the outcome table' {
        Get-UagCycleRowOutcome -State (St @{ state = 'done'; steps = @{} }) | Should -Be 'done'
        Get-UagCycleRowOutcome -State (St @{ state = 'importedWithDifferences'; steps = @{ import = @{ result = 'differences'; at = $script:T1 } } }) | Should -Be 'review'
        Get-UagCycleRowOutcome -State (St @{ state = 'importedWithDifferences'; steps = @{ import = @{ result = 'notSettled'; at = $script:T1 } } }) | Should -Be 'review'
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'failed'; at = $script:T1 } }; child = @{ pid = 5; timedOut = $true } }) | Should -Be 'actionNeeded' -Because 'a timed-out child'
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'ok'; at = $script:T0 }; verify = @{ result = 'failed'; at = $script:T1 }; restore = @{ result = 'skipped'; at = $script:T2 } } }) | Should -Be 'actionNeeded' -Because 'restore skipped'
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'failed'; at = $script:T1 }; restore = @{ result = 'failed'; at = $script:T2 } } }) | Should -Be 'actionNeeded' -Because 'restore failed'
        Get-UagCycleRowOutcome -State (St @{ state = 'exported'; steps = @{ deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 4120; timedOut = $false } }) | Should -Be 'actionNeeded' -Because 'a child in flight the run does not own'
        Get-UagCycleRowOutcome -State (St @{ state = 'exported'; steps = @{ deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; timedOut = $false } }) | Should -Be 'actionNeeded'
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'failed'; at = $script:T1 }; restore = @{ result = 'ok'; at = $script:T2 } } }) | Should -Be 'failed' -Because 'a restore ok is a plain failure'
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ export = @{ result = 'failed'; at = $script:T1 } } }) | Should -Be 'failed'
        Get-UagCycleRowOutcome -State (St @{ state = 'exported'; steps = @{ cycle = @{ result = 'pending'; at = $script:T1 } } }) | Should -Be 'notAttempted'
        Get-UagCycleRowOutcome -State (St @{ state = 'pending'; steps = @{ cycle = @{ result = 'pending'; at = $script:T1 } } }) | Should -Be 'notAttempted'
        Get-UagCycleRowOutcome -State (St @{ state = 'exported'; steps = @{ cycle = @{ result = 'attempted'; at = $script:T1 } } }) | Should -Be 'open'
        Get-UagCycleRowOutcome -State (St @{ state = 'exported'; steps = @{ export = @{ result = 'ok'; at = $script:T1 } } }) | Should -Be 'open'
        foreach ($w in 'pending', 'deployed', 'verified', 'imported') { Get-UagCycleRowOutcome -State (St @{ state = $w; steps = @{} }) | Should -Be 'open' }
        Get-UagCycleRowOutcome -State $null | Should -Be 'open'
    }
    It 'ignores a restore step older than the deploy step of a later attempt' {
        Get-UagCycleRowOutcome -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'failed'; at = $script:T2 }; restore = @{ result = 'skipped'; at = $script:T1 } }; child = @{ pid = 0; timedOut = $false } }) | Should -Be 'failed'
        Get-UagCycleRowOutcome -State (St @{ state = 'deployed'; steps = @{ deploy = @{ result = 'ok'; at = $script:T2 }; restore = @{ result = 'skipped'; at = $script:T1 } } }) | Should -Be 'open' -Because 'the earlier restore belongs to the attempt before the relaunch'
    }
}

Describe 'Invoke-UagCycleRow -Stage (0.9.0)' {
    BeforeAll {
        $script:StageLog = [System.Collections.Generic.List[string]]::new()
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = "https://$($Row.Fqdn):$($Row.Port)"; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Get-UagStats { param([string]$Token) return [pscustomobject]@{ uagVersion = '26.06.1' } }
        function Invoke-UagExportRow {
            param($Row, [hashtable]$Context)
            $script:StageLog.Add("export $($Row.Name)")
            return [pscustomobject]@{ Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port; Status = 'OK'; IniStatus = 'OK'; Files = @(); Detail = 'stub export'; Identity = ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' }); DurationSec = 0.1; Lines = @('stub line'); Log = @() }
        }
        function Invoke-UagInPlaceShutdown {
            param($Plan, [hashtable]$Context, $OldIdentity)
            $script:StageLog.Add("shutdown $($Plan.Name) oldIp0=$(Get-UagProp $OldIdentity 'Ip0')")
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            return [pscustomobject]@{ Ok = $true; Rows = @((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result 'ok' -Detail 'stub')); OldVm = $null }
        }
        # 0.10.0: the in-place Shutdown stage ends with the guard of the
        # launch (a vCenter lookup of the INI's name); this Describe stubs the shutdown, so the guard passes.
        $script:GuardCalls = 0
        function Test-UagInPlaceLaunchGuard { param($Plan, [hashtable]$Context, $State) $script:GuardCalls++; return [pscustomobject]@{ Ok = $true; Lines = @(); Detail = '' } }
        function Invoke-UagDeployRow {
            param($Plan, [hashtable]$Context, [bool]$SkipChild)
            $script:StageLog.Add("deployrow skipChild=$SkipChild")
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'stub'
            return @((Get-UagResultRow -Plan $Plan -Step 'verify' -Result 'ok' -Detail 'stub'))
        }
        $script:SeenAdminSaml = $null
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) $script:SeenAdminSaml = $AdminSamlOn; return $script:NewAuth }
        function New-StagePlan {
            $row = New-Row @{}
            $row | Add-Member -NotePropertyName VmName -NotePropertyValue 'UAG1-OLD' -Force
            $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $null = Get-UagCycleBlocks -Plans @($plan)
            return $plan
        }
        function New-StageCtx([string]$RunDir) {
            return @{ RunDir = $RunDir; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261107-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $true; CutoverWaitSeconds = 30
                      InPlace = $true; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true; Total = 2 }
        }
        function Invoke-Stage($Plan, [hashtable]$Ctx, [bool]$Resuming, [string]$Stage) {
            $text = [System.Collections.Generic.List[string]]::new()
            $rows = . { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $Resuming -Stage $Stage } 6>&1 |
                    ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
            return @{ Rows = @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }); Text = ($text -join "`n") }
        }
    }
    It 'Stage Export returns after the export row with the block record; a second call prints [done earlier in this run] without a row; Stage Shutdown passes the export silently' {
        $script:StageLog.Clear(); $script:GuardCalls = 0
        $plan = New-StagePlan; $run = New-Run @($plan.Row); $ctx = New-StageCtx $run
        $o = Invoke-Stage $plan $ctx $false 'Export'
        $o.Rows | Should -Be @('export:ok')
        @($script:StageLog) | Should -Be @('export UAG1')
        $o.Text | Should -Match (W '[1/2] UAG1 export (block 1, 1 of 1) export of the appliance being replaced (old1.example.test:9443)') -Because 'the sub-heading of the step, then its line'
        $o.Text | Should -Match (W 'release of the appliance being replaced: 26.06.1; the OVA of its replacement: 26.09')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'exported'; $st.steps.export.result | Should -Be 'ok'
        $st.block.key | Should -Be 'row UAG1'; $st.block.index | Should -Be 1; $st.block.seq | Should -Be 1; $st.block.pos | Should -Be 1
        $st.oldIdentity.Ip0 | Should -Be '192.0.2.99'; $st.release.before | Should -Be '26.06.1'
        $o2 = Invoke-Stage $plan $ctx $false 'Export'
        $o2.Rows | Should -BeNullOrEmpty -Because 'the step''s own row is already in this run''s results'
        $o2.Text | Should -Match (W '[done earlier in this run] export done earlier in this run')
        $o2.Text | Should -Not -Match '\[resume\]'
        @($script:StageLog) | Should -Be @('export UAG1') -Because 'no second export'
        $o3 = Invoke-Stage $plan $ctx $false 'Shutdown'
        $o3.Rows | Should -Be @('shutdown:ok')
        $o3.Text | Should -Not -Match 'export' -Because 'the export is before the stage''s entry point: silent'
        $o3.Text | Should -Match (W "[1/2] UAG1 shutdown 'UAG1-OLD' through vCenter")
        @($script:StageLog) | Should -Be @('export UAG1', 'shutdown UAG1 oldIp0=192.0.2.99') -Because 'the old identity loads from the state file'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.shutdown.result | Should -Be 'ok'
        $script:GuardCalls | Should -Be 1 -Because 'the in-place Shutdown stage ends with the guard of the launch (0.10.0)'
    }
    It 'Stage Finish on a fresh run never runs the child or the shutdown, loads the old identity and the admin SAML flag from the state and prints no resume line' {
        $script:StageLog.Clear(); $script:SeenAdminSaml = $null
        Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $plan = New-StagePlan; $run = New-Run @($plan.Row); $ctx = New-StageCtx $run
        $script:Health["https://$($plan.Ip0)/favicon.ico"] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } }
        foreach ($step in 'export', 'shutdown', 'deploy', 'verify2') { $null = Write-UagState -RunDir $run -Row $plan.Row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Extra @{ oldIdentity = ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' }); oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' }; adminSaml = @{ imported = $true } }
        $o = Invoke-Stage $plan $ctx $false 'Finish'
        $o.Rows | Should -Be @('verify:ok', 'cutover:ok')
        @($script:StageLog) | Should -Be @('deployrow skipChild=True')
        $script:SeenAdminSaml | Should -BeTrue -Because 'adminSaml.imported loads from the state'
        $o.Text | Should -Match (W '[1/2] UAG1 verification verification of UAG1 at 198.51.100.10:9443')
        $o.Text | Should -Not -Match 'deployed earlier in this run'
        $o.Text | Should -Not -Match 'shutdown'
        $o.Text | Should -Match (W '[done earlier in this run] second verification done earlier in this run')
        $o.Text | Should -Match (W "into service: un-quiesce UAG1 and require 200 on https://192.0.2.10/favicon.ico (in place: the old VM 'UAG1-OLD' stays powered off)")
        $o.Text | Should -Match (W 'Retirement checklist for the replaced appliance UAG1 (old1.example.test, 192.0.2.99, 198.51.100.99; replaced in place by UAG1)')
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'done'
    }
    It 'Stage Finish with -Resuming prints the [resume] lines of the steps in its range with skipped rows, and Stage All keeps the 0.8.x sequence' {
        $script:StageLog.Clear()
        Reset-Appliances -NewQuiesced $true -OldQuiesced $false
        $plan = New-StagePlan; $run = New-Run @($plan.Row); $ctx = New-StageCtx $run
        $script:Health["https://$($plan.Ip0)/favicon.ico"] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } }
        foreach ($step in 'export', 'shutdown', 'deploy', 'verify', 'verify2') { $null = Write-UagState -RunDir $run -Row $plan.Row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Extra @{ oldIdentity = ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' }); oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
        $o = Invoke-Stage $plan $ctx $true 'Finish'
        $o.Rows | Should -Be @('verify:skipped', 'verify2:skipped', 'cutover:ok')
        $o.Text | Should -Match ((W '[resume] deployed and verified earlier in this run') + '[\s\S]*' + (W '[resume] second verification done earlier in this run'))
        $o.Text | Should -Not -Match '\[resume\]\s+export\s+done\s+earlier' -Because 'the export is before the stage''s entry point'
        $o.Text | Should -Not -Match '\[resume\]\s+shutdown\s+done\s+earlier'
        @($script:StageLog).Count | Should -Be 0
        $run2 = New-Run @($plan.Row)
        foreach ($step in 'export', 'shutdown', 'deploy', 'verify', 'verify2', 'cutover') { $null = Write-UagState -RunDir $run2 -Row $plan.Row -Step $step -Result 'ok' -Detail 'earlier' -Files @() }
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -State 'done' -Extra @{ oldIdentity = ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' }) }
        $all = Invoke-Stage $plan (New-StageCtx $run2) $true 'All'
        $all.Rows | Should -Be @('export:skipped', 'shutdown:skipped', 'verify:skipped', 'verify2:skipped', 'cutover:skipped')
        $all.Text | Should -Match ((W '[resume] export done earlier in this run') + '[\s\S]*' + (W '[resume] shutdown done earlier in this run (the replacement is deployed)') + '[\s\S]*' + (W '[resume] deployed and verified earlier') + '[\s\S]*' + (W '[resume] second verification done earlier') + '[\s\S]*' + (W '[resume] cut-over done earlier'))
    }
}

Describe 'Invoke-UagCycleBlock (0.9.0, with fake child processes)' {
    # The real launcher pieces run (Start-UagChildWindow, Receive-UagChildJob, Save-UagChildRecord, Invoke-UagChildCollect,
    # the hook); Start-Process is shadowed by a function handing back a fake process whose exit the test flips at a chosen
    # poll (the shadowed Start-Sleep runs one timeline step per pass). The row stages, the vCenter power steps and the
    # verdict are stubs logging events.
    BeforeAll {
        $script:Events = [System.Collections.Generic.List[string]]::new()
        $script:Exited = @{}
        $script:PidOf = @{}
        $script:NextPid = 4000
        $script:Timeline = [System.Collections.Generic.Queue[scriptblock]]::new()
        $script:TimedOutPids = @()
        $script:FinishHook = $null
        $script:ShutdownHook = $null
        $script:RunB = ''
        $script:VcCredB = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        function Start-Process {
            param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [switch]$PassThru)
            $script:NextPid++
            $procId = $script:NextPid
            $cmd = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($ArgumentList[-1]))
            $envSet = @($script:UagChildEnvNames | Where-Object { [Environment]::GetEnvironmentVariable($_) }).Count
            $pending = @(Get-ChildItem (Join-Path $script:RunB 'state') -Filter '*.json' | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json -Depth 20 } |
                         Where-Object { $_.steps.PSObject.Properties['deploy'] -and $_.steps.deploy.result -eq 'running' -and $_.PSObject.Properties['child'] -and $_.child.pid -eq 0 } | ForEach-Object { $_.name })
            # 0.10.1: the command names the window from UAG_WINDOW_TITLE, the title itself is no text of the command.
            $title = if ($cmd -match 'WindowTitle = \[string\]\$env:UAG_WINDOW_TITLE') { [string]$env:UAG_WINDOW_TITLE } else { '' }
            $script:Events.Add("start pid=$procId envSet=$envSet pending=$($pending -join ',') launchIni=$(Test-Path -LiteralPath ([string]$env:UAG_INI)) title=$title cwd=$WorkingDirectory")
            if ($pending.Count -eq 1) { $script:PidOf[[string]$pending[0]] = $procId }
            if ($cmd -match 'VcPw1234|Root1234|Sup3rSecret') { $script:Events.Add('SECRET IN COMMAND') }
            $p = [pscustomobject]@{ Id = $procId; Handle = [IntPtr]1; ExitCode = 0; ExitTime = (Get-Date); Exits = $script:Exited }
            $p | Add-Member -MemberType ScriptProperty -Name HasExited -Value { [bool]$this.Exits[[int]$this.Id] }
            return $p
        }
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Events.Add('sleep'); if ($script:Timeline.Count -gt 0) { & $script:Timeline.Dequeue() } }
        function Invoke-UagCycleRow {
            param($Plan, [hashtable]$Context, [bool]$Resuming, [string]$Stage = 'All')
            $r = $Context.RunDir; $row = $Plan.Row
            $st = Get-UagState -RunDir $r -Name $Plan.Name
            $marker = if ($st -and $st.steps.PSObject.Properties['cycle']) { [string]$st.steps.cycle.result } else { '-' }
            $script:Events.Add("row $($Plan.Name) $Stage marker=$marker")
            switch ($Stage) {
                'Export' {
                    $ok = ($Plan.Name -notlike '*EXPFAIL*')
                    $null = Write-UagState -RunDir $r -Row $row -State $(if ($ok) { 'exported' } else { 'failed' }) -Step 'export' -Result $(if ($ok) { 'ok' } else { 'failed' }) -Detail 'stub' -ErrorText $(if ($ok) { '' } else { 'stub export failure' }) -Extra @{ block = @{ key = $Plan.Block; index = $Plan.BlockIndex; seq = $Plan.Seq; pos = $Plan.Pos } }
                    return @((Get-UagResultRow -Plan $Plan -Step 'export' -Result $(if ($ok) { 'ok' } else { 'failed' }) -Detail 'stub'))
                }
                'Shutdown' {
                    if ($Context.InPlace) { $sd = Invoke-UagInPlaceShutdown -Plan $Plan -Context $Context -OldIdentity $null; return @($sd.Rows) }
                    return @()
                }
                'Finish' {
                    if ($script:FinishHook) { & $script:FinishHook $Plan }
                    Invoke-UagBetweenPolls
                    $script:Events.Add("finish $($Plan.Name) hookSet=$($null -ne $script:UagBetweenPolls)")
                    $null = Write-UagState -RunDir $r -Row $row -State 'done' -Step 'cutover' -Result 'ok' -Detail 'stub'
                    return @((Get-UagResultRow -Plan $Plan -Step 'cutover' -Result 'ok' -Detail 'stub'))
                }
            }
            return @()
        }
        function Invoke-UagInPlaceShutdown {
            param($Plan, [hashtable]$Context, $OldIdentity)
            $script:Events.Add("shutdown $($Plan.Name)")
            if ($script:ShutdownHook) { & $script:ShutdownHook $Plan }
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = "$($Plan.Name)-OLD"; id = "vm-$($Plan.Name)"; powerStateBefore = 'POWERED_ON' } }
            return [pscustomobject]@{ Ok = $true; Rows = @((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result 'ok' -Detail 'stub')); OldVm = $null }
        }
        function Invoke-UagInPlaceRestore {
            param($Plan, [hashtable]$Context, $State, [switch]$ChildRunning)
            $script:Events.Add("restore $($Plan.Name) childRunning=$([bool]$ChildRunning) hookNullInside=$($null -eq $script:UagBetweenPolls)")
            $res = if ($ChildRunning) { 'skipped' } else { 'ok' }
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -Step 'restore' -Result $res -Detail 'stub'
            return @((Get-UagResultRow -Plan $Plan -Step 'restore' -Result $res -Detail 'stub'))
        }
        function Get-UagChildVerdict {
            param([int]$ExitCode, [string]$TranscriptPath, [string]$VmName, [string]$DeployDir, [string]$RunDir, [string]$SafeVm, [switch]$ExitUnknown)
            $name = Split-Path -Leaf $RunDir
            $script:Events.Add("verdict $name")
            $ok = ($name -notlike '*BAD*')
            return [pscustomobject]@{ Ok = $ok; Why = $(if ($ok) { '' } else { 'exit code 0 but no success line (stub)' }); OvfToolLog = ''; CfgNote = '' }
        }
        function Test-UagChildTimedOut { param($Job, [int]$TimeoutMinutes) return [bool]($script:TimedOutPids -contains [int]$Job.Proc.Id) }
        function New-BlockRows([string[]]$Names, [string]$Pair = 'A') {
            $i = 0
            return @($Names | ForEach-Object { $i++; New-Row @{ Name = $_; Fqdn = "$($_.ToLower()).example.test"; Pair = $Pair; Order = [string]$i; Line = $i + 1 } })
        }
        function New-BlockCtx([string]$RunDir, [int]$Total, [bool]$InPlace = $true, [int]$Timeout = 120) {
            return @{ RunDir = $RunDir; InPlace = $InPlace; DeployDir = $script:Pkg; DeployScriptPath = (Join-Path $script:Pkg 'uagdeploy.ps1'); PwshExe = 'pwsh'; ChildTimeoutMinutes = $Timeout
                      VcCred = $script:VcCredB; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; OvfToolPrompts = $false; Total = $Total; Credential = $null }
        }
        function Reset-Block { $script:Events.Clear(); $script:Exited = @{}; $script:PidOf = @{}; $script:Timeline.Clear(); $script:TimedOutPids = @(); $script:FinishHook = $null; $script:ShutdownHook = $null }
        function Invoke-Block([object[]]$Rows, [int]$Limit, [bool]$Windows, [bool]$InPlace = $true, [int]$Timeout = 120) {
            $plans = @($Rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
            $blocks = @(Get-UagCycleBlocks -Plans $plans)
            $run = New-Run $Rows
            $script:RunB = $run
            $ctx = New-BlockCtx $run $plans.Count $InPlace $Timeout
            $text = [System.Collections.Generic.List[string]]::new()
            $r = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 1 -Context $ctx -Resuming $false -Limit $Limit -Windows $Windows } 6>&1 |
                 ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
            return @{ Result = $r; Text = ($text -join "`n"); Run = $run; Plans = $plans; Events = @($script:Events | Where-Object { $_ -ne 'sleep' }) }
        }
        function Index([string[]]$List, [string]$Like) { for ($i = 0; $i -lt $List.Count; $i++) { if ($List[$i] -like $Like) { return $i } }; return -1 }
        function StartOf([string]$Name) { return "start pid=$($script:PidOf[$Name]) *" }
    }
    It 'limit 2, three members: the third shutdown waits for a collect; two children exited inside one poll are collected in Seq; the environment, the launch copies and the child records are right' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true; $script:Exited[$script:PidOf['UAG2']] = $true })
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG3']] = $true })
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2', 'UAG3')) 2 $true
        $e = $o.Events
        @($e | Where-Object { $_ -like 'row * Export*' }) | Should -Be @('row UAG1 Export marker=-', 'row UAG2 Export marker=-', 'row UAG3 Export marker=-') -Because 'the exports run in Seq'
        (Index $e 'shutdown UAG1') | Should -BeLessThan (Index $e (StartOf 'UAG1'))
        (Index $e (StartOf 'UAG1')) | Should -BeLessThan (Index $e 'shutdown UAG2')
        (Index $e 'shutdown UAG2') | Should -BeLessThan (Index $e (StartOf 'UAG2'))
        (Index $e 'verdict UAG1') | Should -BeLessThan (Index $e 'verdict UAG2') -Because 'one walk collects in Seq, not by exit time'
        (Index $e 'verdict UAG2') | Should -BeLessThan (Index $e 'finish UAG1*')
        (Index $e 'finish UAG1*') | Should -BeLessThan (Index $e 'shutdown UAG3') -Because 'the slot freed by the collect is filled after the running tail'
        (Index $e 'shutdown UAG3') | Should -BeLessThan (Index $e 'finish UAG2*')
        (Index $e 'finish UAG2*') | Should -BeLessThan (Index $e 'verdict UAG3')
        (Index $e 'verdict UAG3') | Should -BeLessThan (Index $e 'finish UAG3*')
        @($e | Where-Object { $_ -like 'start pid=*' }) | Should -HaveCount 3
        foreach ($s in @($e | Where-Object { $_ -like 'start pid=*' })) {
            $s | Should -Match 'envSet=6 ' -Because 'the variables are set around Start-Process (six of the ten for a plan without UEM; 0.10.1 adds the transcript path and the title)'
            $s | Should -Match 'launchIni=True' -Because 'the launch copy exists at launch time'
            $s | Should -Match "title=uagdeploy UAG1 \(good-twonic\.ini\): answer this window's prompts here"
            $s | Should -Match "cwd=$([regex]::Escape($script:Pkg))$"
        }
        $e | Should -Not -Contain 'SECRET IN COMMAND'
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty -Because "$v is cleared after every launch" }
        @(Get-ChildItem $o.Run -Recurse -Filter '*.launch.ini').Count | Should -Be 0 -Because 'Receive-UagChildJob deletes the launch copy at the exit'
        foreach ($n in 'UAG1', 'UAG2', 'UAG3') {
            $st = Get-UagState -RunDir $o.Run -Name $n
            $st.state | Should -Be 'done'; $st.steps.deploy.result | Should -Be 'ok'
            $st.child.pid | Should -Be $script:PidOf[$n]; $st.child.timedOut | Should -BeFalse; $st.child.startedAt | Should -Not -BeNullOrEmpty
            $st.block.key | Should -Be 'pair A'
            $st.steps.deploy.detail | Should -Match "^uagdeploy\.ps1 reported success for VM UAG1 after [\d.]+ min \(ovftool finished\); the verification decides whether the appliance is deployed$"
        }
        @($e | Where-Object { $_ -like 'start pid=*' } | ForEach-Object { $null = $_ -match 'pending=(\S+)'; $Matches[1] }) | Should -Be @('UAG1', 'UAG2', 'UAG3') -Because 'the pre-launch write (deploy running, pid 0) precedes every Start-Process'
        @($o.Result.Outcomes.Values) | Should -Be @('done', 'done', 'done')
        $o.Text | Should -Match ((W 'Block 1 of 1 (pair A): UAG1, UAG2, UAG3') + '\s+-+\s+' + (W 'Children: up to 2 at a time in separate windows'))
        $o.Text | Should -Match (W "[1/3] UAG1 deploy UAG1 started in its own window (pid $($script:PidOf['UAG1']))")
        $o.Text | Should -Match '\[2/3\]\s+UAG2:\s+\[OvfDeployed\]\s+UAG1\s+\([\d.]+\s+min\)'
        $o.Text | Should -Match ((W 'Block 1 done: 3 in service, 0 failed, 0 for review, 0 needing action, 0 not attempted (') + '[\d.]+\s+min\)')
        $log = Get-Content (Join-Path $o.Run 'run.log') -Raw
        $log | Should -Match 'cycle block 1 START key="pair A" rows=UAG1,UAG2,UAG3 limit=2 windows=true'
        $log | Should -Match "deploy UAG1 START window pid=$($script:PidOf['UAG1'])"
        $log | Should -Match 'deploy UAG2 OvfDeployed vm=UAG1 minutes='
        $log | Should -Match 'cycle block 1 END done=3 failed=0 review=0 action=0 notAttempted=0 minutes='
        @($o.Result.Rows | Where-Object { $_.Name -eq 'UAG1' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:ok', 'deploy:ok', 'cutover:ok')
    }
    It 'limit 1 on the windows path: the second shutdown waits for the first child''s exit and the first tail' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG2']] = $true })
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2')) 1 $true
        $e = $o.Events
        (Index $e 'verdict UAG1') | Should -BeLessThan (Index $e 'finish UAG1*')
        (Index $e 'finish UAG1*') | Should -BeLessThan (Index $e 'shutdown UAG2')
        (Index $e 'shutdown UAG2') | Should -BeLessThan (Index $e (StartOf 'UAG2'))
        $o.Text | Should -Match ((W 'Block 1 of 1 (pair A): UAG1, UAG2') + '\s+-+\s+' + (W 'Children: the child in its own window'))
        @($o.Result.Outcomes.Values) | Should -Be @('done', 'done')
    }
    It 'children ending in reverse order: verdicts and state writes in the order of the walks, tails in strict Seq (the second tail waits on the first child)' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG2']] = $true })
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2')) 2 $true
        $e = $o.Events
        (Index $e 'verdict UAG2') | Should -BeLessThan (Index $e 'verdict UAG1')
        (Index $e 'verdict UAG1') | Should -BeLessThan (Index $e 'finish UAG1*')
        (Index $e 'finish UAG1*') | Should -BeLessThan (Index $e 'finish UAG2*')
        $at2 = [datetime]::Parse((Get-UagState -RunDir $o.Run -Name 'UAG2').steps.deploy.at, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
        $at1 = [datetime]::Parse((Get-UagState -RunDir $o.Run -Name 'UAG1').steps.deploy.at, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
        $at2 | Should -BeLessOrEqual $at1
        @($script:Events | Where-Object { $_ -eq 'sleep' }).Count | Should -Be 2 -Because 'two polls: one per child exit'
        $o.Text | Should -Match '\[2/2\]\s+UAG2:\s+\[OvfDeployed\][\s\S]*\[1/2\]\s+UAG1:\s+\[OvfDeployed\]' -Because 'the second verdict prints first; its chain waits'
    }
    It 'the hook: a sibling exited during a tail is collected, judged and restored before the tail stub returns; the hook is $null after the tail and inside its own body; a failed child is restored while a sibling still runs' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        $script:FinishHook = { param($Plan) if ($Plan.Name -eq 'UAG1') { $script:Exited[$script:PidOf['UAGBAD']] = $true } }
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAGBAD')) 2 $true
        $e = $o.Events
        (Index $e 'verdict UAG1') | Should -BeLessThan (Index $e 'verdict UAGBAD')
        (Index $e 'verdict UAGBAD') | Should -BeLessThan (Index $e 'restore UAGBAD*')
        (Index $e 'restore UAGBAD*') | Should -BeLessThan (Index $e 'finish UAG1*') -Because 'the hook collected and restored the sibling inside the tail'
        @($e | Where-Object { $_ -like 'restore UAGBAD*' }) | Should -Be @('restore UAGBAD childRunning=False hookNullInside=True') -Because 'the hook body is re-entrancy safe'
        @($e | Where-Object { $_ -like 'finish UAG1*' }) | Should -Be @('finish UAG1 hookSet=True') -Because 'the hook stays set for the rest of the tail'
        $script:UagBetweenPolls | Should -BeNullOrEmpty; $script:UagCycleBlockState | Should -BeNullOrEmpty
        $o.Result.Outcomes['UAG1'] | Should -Be 'done'; $o.Result.Outcomes['UAGBAD'] | Should -Be 'failed'
        $sb = Get-UagState -RunDir $o.Run -Name 'UAGBAD'
        $sb.state | Should -Be 'failed'; $sb.steps.deploy.result | Should -Be 'failed'; $sb.steps.restore.result | Should -Be 'ok'; $sb.child.pid | Should -Be $script:PidOf['UAGBAD']
        $sb.steps.deploy.detail | Should -Match '^exit code 0 but no success line \(stub\)\. Transcript: '
        $o.Text | Should -Match (W '[2/2] UAGBAD: [FAILED] UAG1: exit code 0 but no success line')
        $o.Text | Should -Match (W 'Block 1 done: 1 in service, 1 failed, 0 for review, 0 needing action, 0 not attempted')
        # The collect pass: the failed child (Seq 1) exits while its sibling still uploads; the restore runs at once.
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAGBAD']] = $true })
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG2']] = $true })
        $o2 = Invoke-Block (New-BlockRows @('UAGBAD', 'UAG2')) 2 $true
        $e2 = $o2.Events
        (Index $e2 'restore UAGBAD*') | Should -BeLessThan (Index $e2 'verdict UAG2') -Because 'the sibling is still running at the restore'
        (Index $e2 'restore UAGBAD*') | Should -BeLessThan (Index $e2 'finish UAG2*')
        $o2.Result.Outcomes['UAGBAD'] | Should -Be 'failed'; $o2.Result.Outcomes['UAG2'] | Should -Be 'done'
    }
    It 'a timed-out child: deploy failed with child.timedOut, the restore skipped, no further launch, the queued member marked at once, the running sibling''s tail runs and the block ends' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true; $script:TimedOutPids = @($script:PidOf['UAG2']) })
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2', 'UAG3')) 2 $true -Timeout 5
        $e = $o.Events
        $p2 = $script:PidOf['UAG2']
        @($e | Where-Object { $_ -like 'start pid=*' }) | Should -HaveCount 2
        $e | Should -Not -Contain 'shutdown UAG3'
        @($e | Where-Object { $_ -like 'restore *' }) | Should -Be @('restore UAG2 childRunning=True hookNullInside=True')
        (Index $e 'restore UAG2*') | Should -BeLessThan (Index $e 'finish UAG1*')
        $o.Result.Outcomes['UAG1'] | Should -Be 'done'; $o.Result.Outcomes['UAG2'] | Should -Be 'actionNeeded'; $o.Result.Outcomes['UAG3'] | Should -Be 'notAttempted'
        $s2 = Get-UagState -RunDir $o.Run -Name 'UAG2'
        $s2.state | Should -Be 'failed'; $s2.steps.deploy.result | Should -Be 'failed'; $s2.child.timedOut | Should -BeTrue; $s2.child.pid | Should -Be $p2
        $s2.steps.deploy.detail | Should -Match "^still running after 5 min \(pid $p2\); left running\. Transcript: "
        $s2.steps.restore.result | Should -Be 'skipped'
        $s3 = Get-UagState -RunDir $o.Run -Name 'UAG3'
        $s3.state | Should -Be 'exported'; $s3.steps.cycle.result | Should -Be 'pending'
        $s3.steps.cycle.detail | Should -Be "not launched: UAG2's child timed out; the appliance keeps serving; -Resume launches it"
        $s3.steps.PSObject.Properties['shutdown'] | Should -BeNullOrEmpty
        @($o.Result.Rows | Where-Object { $_.Name -eq 'UAG3' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'cycle:notAttempted')
        @($o.Result.Rows | Where-Object { $_.Name -eq 'UAG2' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:ok', 'deploy:failed', 'restore:skipped')
        $o.Text | Should -Match (W "[2/3] UAG2: [TimedOut] UAG1 still running after 5 min (pid $p2); left running; no further launch in this block")
        $o.Text | Should -Match (W "[3/3] UAG3: not launched: UAG2's child timed out; the appliance keeps serving; -Resume launches it")
        # The live child as a block: the heading, what a -Resume does, then the list for a run never resumed.
        $o.Text | Should -Match (W "[warn] UAG1 (pid $p2) is still running in its own window")
        $o.Text | Should -Match (W 'A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript and the package log of passwords and deletes the .cfg')
        $o.Text | Should -Match ((W 'Without a resume, by hand, once the window has ended:') + '\s+' + (W '- scrub of passwords the transcript'))
        $o.Text | Should -Match (W 'Block 1 done: 1 in service, 0 failed, 0 for review, 1 needing action, 1 not attempted')
        @(Get-ChildItem $o.Run -Recurse -Filter '*.launch.ini').Count | Should -Be 0 -Because 'the finally deletes the timed-out child''s launch copy'
        (Get-Content (Join-Path $o.Run 'run.log') -Raw) | Should -Match "cycle UAG3 not-attempted not launched: UAG2's child timed out"
    }
    It 'a sibling''s timeout collected by the hook during a member''s shutdown stage stops its launch: the appliance just shut down is powered on again and the member is not attempted' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        # UAG3's shutdown runs after UAG1's tail, while UAG2 still uploads; its drain-time hook call finds UAG2 timed out.
        $script:ShutdownHook = { param($Plan) if ($Plan.Name -eq 'UAG3') { $script:TimedOutPids = @($script:PidOf['UAG2']); Invoke-UagBetweenPolls } }
        $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2', 'UAG3')) 2 $true -Timeout 5
        $e = $o.Events
        @($e | Where-Object { $_ -like 'start pid=*' }) | Should -HaveCount 2 -Because 'no launch for UAG3 after the timeout stopped the block'
        (Index $e 'shutdown UAG3') | Should -BeGreaterThan (Index $e 'finish UAG1*')
        (Index $e 'restore UAG2*') | Should -BeGreaterThan (Index $e 'shutdown UAG3') -Because 'the timeout is collected inside UAG3''s shutdown stage'
        (Index $e 'restore UAG3*') | Should -BeGreaterThan (Index $e 'restore UAG2*')
        @($e | Where-Object { $_ -like 'restore UAG3*' }) | Should -Be @('restore UAG3 childRunning=False hookNullInside=True')
        $o.Result.Outcomes['UAG1'] | Should -Be 'done'; $o.Result.Outcomes['UAG2'] | Should -Be 'actionNeeded'; $o.Result.Outcomes['UAG3'] | Should -Be 'notAttempted'
        $s3 = Get-UagState -RunDir $o.Run -Name 'UAG3'
        $s3.state | Should -Be 'exported'; $s3.steps.shutdown.result | Should -Be 'ok'; $s3.steps.restore.result | Should -Be 'ok'
        $s3.steps.cycle.result | Should -Be 'pending'
        $s3.steps.cycle.detail | Should -Be "not launched: UAG2's child timed out during the shutdown of 'UAG3'; the old VM is powered on again; -Resume launches it"
        $s3.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty -Because 'no pre-launch write: nothing was launched'
        @($o.Result.Rows | Where-Object { $_.Name -eq 'UAG3' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:ok', 'restore:ok', 'cycle:notAttempted')
        $o.Text | Should -Match (W "[3/3] UAG3: not launched: UAG2's child timed out during the shutdown of 'UAG3'; the old VM is powered on again; -Resume launches it")
        $o.Text | Should -Match (W 'Block 1 done: 1 in service, 0 failed, 0 for review, 1 needing action, 1 not attempted')
        (Get-Content (Join-Path $o.Run 'run.log') -Raw) | Should -Match "cycle UAG3 not-attempted not launched: UAG2's child timed out during the shutdown"
    }
    It 'a block loop ended by an exception names every child still running, with its launch copy, and keeps the copy on disk while the pid is alive' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        $script:FinishHook = { param($Plan) if ($Plan.Name -eq 'UAG1') { throw 'the tail broke' } }
        { Invoke-Block (New-BlockRows @('UAG1', 'UAG2')) 2 $true } | Should -Throw 'the tail broke'
        $run = $script:RunB
        $copy = Join-Path (Join-Path (Join-Path $run 'deploy') 'UAG2') 'UAG1.launch.ini'
        Test-Path -LiteralPath $copy | Should -BeTrue -Because 'the running child may not have read its INI yet; -Resume deletes the copy once the pid is gone'
        $log = Get-Content (Join-Path $run 'run.log') -Raw
        $log | Should -Match "deploy UAG2 still running pid=$($script:PidOf['UAG2']) when the block loop ended; launch copy kept: $([regex]::Escape($copy))"
        $log | Should -Not -Match 'deploy UAG1 still running'
        (Get-UagState -RunDir $run -Name 'UAG2').steps.deploy.result | Should -Be 'running' -Because 'the row is judged by the resume'
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty }
        $script:UagBetweenPolls | Should -BeNullOrEmpty; $script:UagCycleBlockState | Should -BeNullOrEmpty
        $plan2 = Get-UagDeployPlan -Row (New-BlockRows @('UAG2'))[0] -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        # The one line of the error log stays one line; the console shows the block (tests/UAD.Layout.Tests.ps1).
        # 0.10.3: the line of a cycle says first what a resume does with each file, then the list for a run nobody resumes
        # (it read 'when it ends, scrub ... and delete ...; then -Resume judges the row', as work for the operator).
        $one = Get-UagLiveChildWarning -Job ([pscustomobject]@{ Plan = $plan2; Proc = [pscustomobject]@{ Id = 77 }; Transcript = 't.txt'; LaunchIni = $copy }) -Context (New-BlockCtx $run 2) -ResumeJudges
        $one | Should -Match "^UAG1 \(pid 77\) is still running in its own window\. A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript t\.txt and the package log [\s\S]*log-UAG1\.txt of passwords and deletes the \.cfg [\s\S]*UAG1\.cfg and the launch copy $([regex]::Escape($copy)), which holds the vCenter password until the child ends\. Without a resume, by hand, once the window has ended: scrub the transcript and the package log of passwords, delete the \.cfg and the launch copy\.$"
        $one | Should -Not -Match "`n" -Because 'one line stays one line'
        $one.IndexOf('A -Resume of this run') | Should -BeLessThan $one.IndexOf('Without a resume') -Because 'what the resume does comes first'
        # Without a launch copy the line names none, and the line of Deploy (no -ResumeJudges) keeps its form.
        $noCopy = Get-UagLiveChildWarning -Job ([pscustomobject]@{ Plan = $plan2; Proc = [pscustomobject]@{ Id = 77 }; Transcript = 't.txt'; LaunchIni = '' }) -Context (New-BlockCtx $run 2) -ResumeJudges
        $noCopy | Should -Match 'deletes the \.cfg [\s\S]*UAG1\.cfg\. Without a resume, by hand, once the window has ended: scrub the transcript and the package log of passwords, delete the \.cfg\.$'
        $noCopy | Should -Not -Match 'launch copy'
        Get-UagLiveChildWarning -Job ([pscustomobject]@{ Plan = $plan2; Proc = [pscustomobject]@{ Id = 77 }; Transcript = 't.txt'; LaunchIni = $copy }) -Context (New-BlockCtx $run 2) |
            Should -Match "^UAG1 \(pid 77\) is still running: when it ends, scrub t\.txt and [\s\S]*log-UAG1\.txt of passwords and delete [\s\S]*UAG1\.cfg; its launch copy "
    }
    It 'a block whose only member is left action-needed by the interrupted-child judgement prints its summary and END line, not the nothing-left line; a block of done members keeps the one line' {
        Reset-Block
        $rows = New-BlockRows @('UAG1')
        $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
        $blocks = @(Get-UagCycleBlocks -Plans $plans)
        $run = New-Run $rows; $script:RunB = $run
        $null = Write-UagState -RunDir $run -Row $rows[0] -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
        $null = Write-UagState -RunDir $run -Row $rows[0] -Step 'shutdown' -Result 'ok' -Detail 'earlier' -Extra @{ oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
        $null = Write-UagState -RunDir $run -Row $rows[0] -Step 'deploy' -Result 'running' -Detail 'pid 4120 started' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).AddMinutes(-20).ToString('o'); timedOut = $false } }
        $ctx = New-BlockCtx $run 1; $ctx['ManifestHost'] = 'OTHERDESK'
        $text = [System.Collections.Generic.List[string]]::new()
        $r = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 2 -Context $ctx -Resuming $true -Limit 1 -Windows $false } 6>&1 |
             ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        $r.Outcomes['UAG1'] | Should -Be 'actionNeeded'
        ($text -join "`n") | Should -Not -Match 'nothing left to do'
        ($text -join "`n") | Should -Match (W 'Block 1 done: 0 in service, 0 failed, 0 for review, 1 needing action, 0 not attempted')
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle block 1 END done=0 failed=0 review=0 action=1 notAttempted=0 minutes='
        @($script:Events | Where-Object { $_ -ne 'sleep' }).Count | Should -Be 0 -Because 'no stage ran, nothing was powered'
        $run2 = New-Run $rows; $script:RunB = $run2
        $null = Write-UagState -RunDir $run2 -Row $rows[0] -State 'done' -Step 'cutover' -Result 'ok' -Detail 'earlier'
        $text2 = [System.Collections.Generic.List[string]]::new()
        $r2 = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 2 -Context (New-BlockCtx $run2 1) -Resuming $true -Limit 1 -Windows $false } 6>&1 |
              ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text2.Add([string]$_) } else { $_ } }
        $r2.Outcomes['UAG1'] | Should -Be 'done'
        ($text2 -join "`n") | Should -Match (W '[resume] block 1: nothing left to do')
        (Get-Content (Join-Path $run2 'run.log') -Raw) | Should -Match 'cycle block 1 END nothing-left'
    }
    It 'a resumed block whose members are all deployed says nothing about children; one member still to deploy keeps the line (0.11.4)' {
        # Before 0.11.4 a resume with only verifications left still said how its children run.
        Reset-Block
        $rows = New-BlockRows @('UAG1', 'UAG2')
        $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
        $blocks = @(Get-UagCycleBlocks -Plans $plans)
        function Set-Deployed([string]$Run, $Row) {
            $null = Write-UagState -RunDir $Run -Row $Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
            $null = Write-UagState -RunDir $Run -Row $Row -Step 'shutdown' -Result 'ok' -Detail 'earlier' -Extra @{ oldVm = @{ name = "$($Row.Name)-OLD"; id = "vm-$($Row.Name)"; powerStateBefore = 'POWERED_ON' } }
            $null = Write-UagState -RunDir $Run -Row $Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'earlier'
        }
        $run = New-Run $rows; $script:RunB = $run
        foreach ($row in $rows) { Set-Deployed $run $row }
        $text = [System.Collections.Generic.List[string]]::new()
        $r = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 1 -Context (New-BlockCtx $run 2) -Resuming $true -Limit 2 -Windows $true } 6>&1 |
             ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        $all = $text -join "`n"
        $all | Should -Match (W 'Block 1 of 1 (pair A): UAG1, UAG2')
        $all | Should -Not -Match 'Children:' -Because 'no child is launched in this block'
        $e = @($script:Events | Where-Object { $_ -ne 'sleep' })
        @($e | Where-Object { $_ -like 'start pid=*' }).Count | Should -Be 0
        @($e | Where-Object { $_ -like 'shutdown *' }).Count | Should -Be 0
        @($e | Where-Object { $_ -like 'finish *' }).Count | Should -Be 2 -Because 'the chains of both rows still run'
        @($r.Outcomes.Values) | Should -Be @('done', 'done')
        # One member deployed, the other still to deploy: the block launches a child and says how.
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG2']] = $true })
        $run2 = New-Run $rows; $script:RunB = $run2
        Set-Deployed $run2 $rows[0]
        $text2 = [System.Collections.Generic.List[string]]::new()
        $r2 = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 1 -Context (New-BlockCtx $run2 2) -Resuming $true -Limit 2 -Windows $true } 6>&1 |
              ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text2.Add([string]$_) } else { $_ } }
        ($text2 -join "`n") | Should -Match ((W 'Block 1 of 1 (pair A): UAG1, UAG2') + '\s+-+\s+' + (W 'Children: up to 2 at a time in separate windows'))
        @($script:Events | Where-Object { $_ -like 'start pid=*' }).Count | Should -Be 1 -Because 'the one member left is deployed'
        @($r2.Outcomes.Values) | Should -Be @('done', 'done')
    }
    It 'side by side: launches in Seq with no shutdown call and no restore for a failed child; a cycle pending marker is rewritten to attempted before the first stage' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true; $script:Exited[$script:PidOf['UAGBAD']] = $true })
        $rows = New-BlockRows @('UAG1', 'UAGBAD')
        $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
        $blocks = @(Get-UagCycleBlocks -Plans $plans)
        $run = New-Run $rows; $script:RunB = $run
        $null = Write-UagState -RunDir $run -Row $rows[1] -Step 'cycle' -Result 'pending' -Detail 'block 1 not attempted: an earlier stop'
        $ctx = New-BlockCtx $run 2 $false
        $r = Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 1 -Context $ctx -Resuming $true -Limit 2 -Windows $true 6>$null
        $e = @($script:Events | Where-Object { $_ -ne 'sleep' })
        @($e | Where-Object { $_ -like 'shutdown *' }).Count | Should -Be 0
        @($e | Where-Object { $_ -like 'restore *' }).Count | Should -Be 0 -Because 'nothing was shut down, nothing to restore'
        (Index $e (StartOf 'UAG1')) | Should -BeLessThan (Index $e (StartOf 'UAGBAD'))
        @($e | Where-Object { $_ -like 'row UAGBAD Export*' }) | Should -Be @('row UAGBAD Export marker=attempted') -Because 'the marker is rewritten before the first stage'
        @($e | Where-Object { $_ -like 'row UAG1 Export*' }) | Should -Be @('row UAG1 Export marker=-')
        $r.Outcomes['UAG1'] | Should -Be 'done'; $r.Outcomes['UAGBAD'] | Should -Be 'failed'
        $sb = Get-UagState -RunDir $run -Name 'UAGBAD'
        $sb.steps.cycle.result | Should -Be 'attempted'; $sb.steps.cycle.detail | Should -Match '^block 1, '
        $sb.steps.PSObject.Properties['restore'] | Should -BeNullOrEmpty
    }
    It 'an export failure removes the member, the block goes on, the outcome reads failed and the gate stops the run without -ContinueOnError' {
        Reset-Block
        $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
        $rows = @((New-BlockRows @('UAG1', 'UAGEXPFAIL') 'A') + (New-BlockRows @('UAG7') 'C'))
        $rows[2].Order = '3'; $rows[2].Line = 4
        $plans = @($rows | ForEach-Object { Get-UagDeployPlan -Row $_ -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09' })
        $run = New-Run $rows; $script:RunB = $run
        $ctx = New-BlockCtx $run 3
        $text = [System.Collections.Generic.List[string]]::new()
        $r = . { Invoke-UagCycleMode -Plans $plans -RunDir $run -Context $ctx -Resuming $false -ThrottleLimit 2 -ContinueOnError $false -Windows $true } 6>&1 |
             ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
        $e = @($script:Events | Where-Object { $_ -ne 'sleep' })
        @($e | Where-Object { $_ -like 'row UAGEXPFAIL *' }) | Should -Be @('row UAGEXPFAIL Export marker=-') -Because 'no shutdown, no launch for a failed export'
        @($e | Where-Object { $_ -like 'start pid=*' }) | Should -HaveCount 1
        @($e | Where-Object { $_ -like 'row UAG7 *' }).Count | Should -Be 0
        $r.Outcomes['UAG1'] | Should -Be 'done'; $r.Outcomes['UAGEXPFAIL'] | Should -Be 'failed'; $r.Outcomes['UAG7'] | Should -Be 'notAttempted'
        ($text -join "`n") | Should -Match (W 'block 1 stops the run at UAGEXPFAIL (failed); the later blocks are not attempted (-ContinueOnError would go on after a failed row)')
        (Get-UagState -RunDir $run -Name 'UAG7').steps.cycle.detail | Should -Be 'block 2 not attempted: block 1 stopped the run at UAGEXPFAIL (failed); -Resume picks up here'
        (Get-UagState -RunDir $run -Name 'UAGEXPFAIL').state | Should -Be 'failed'
    }
    It 'a member whose hard power-off is declined, or whose rename or guard fails, is not launched; its sibling goes on and the block reads failed (0.10.0)' {
        # The shutdown stage of one member ends with a failed step (the three ways of 0.10.0); the windows path
        # must launch no child for it and go on with the sibling whose child is already running or queued.
        foreach ($case in @(@{ Step = 'shutdown'; Detail = "shutdown declined: 'UAG2-OLD' left powered on: the hard power-off was declined at the question (-ForcePowerOff allows it without a question). Nothing is deployed for this row and the old appliance keeps serving" },
                            @{ Step = 'rename'; Detail = "'UAG2-OLD' (vm-UAG2) was not renamed to 'UAG2-OLD-old'; nothing was shut down and the old appliance keeps serving" },
                            @{ Step = 'guard'; Detail = "not launched: a VM named 'UAG1' exists in vCenter vcenter.example.test (vm-8 POWERED_ON)" })) {
            Reset-Block
            $script:FailStep = $case
            function Invoke-UagInPlaceShutdown {
                param($Plan, [hashtable]$Context, $OldIdentity)
                $script:Events.Add("shutdown $($Plan.Name)")
                if ($Plan.Name -eq 'UAG2') {
                    $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'failed' -Step $script:FailStep.Step -Result 'failed' -Detail $script:FailStep.Detail -ErrorText $script:FailStep.Detail
                    return [pscustomobject]@{ Ok = $false; Rows = @((Get-UagResultRow -Plan $Plan -Step $script:FailStep.Step -Result 'failed' -Detail $script:FailStep.Detail)); OldVm = $null }
                }
                $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = "$($Plan.Name)-OLD"; id = "vm-$($Plan.Name)"; powerStateBefore = 'POWERED_ON' } }
                return [pscustomobject]@{ Ok = $true; Rows = @((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result 'ok' -Detail 'stub')); OldVm = $null }
            }
            $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG1']] = $true })
            $script:Timeline.Enqueue({ $script:Exited[$script:PidOf['UAG3']] = $true })
            $o = Invoke-Block (New-BlockRows @('UAG1', 'UAG2', 'UAG3')) 2 $true
            $e = $o.Events
            @($e | Where-Object { $_ -like 'start pid=*' }) | Should -HaveCount 2 -Because "no child for the member failed at its $($case.Step)"
            $script:PidOf.ContainsKey('UAG2') | Should -BeFalse
            @($e | Where-Object { $_ -like 'row UAG2 Finish*' -or $_ -like 'finish UAG2*' -or $_ -like 'restore UAG2*' }).Count | Should -Be 0 -Because 'the stage puts the old VM back itself; the block loop adds no restore'
            $o.Result.Outcomes['UAG1'] | Should -Be 'done'; $o.Result.Outcomes['UAG3'] | Should -Be 'done'; $o.Result.Outcomes['UAG2'] | Should -Be 'failed'
            $s2 = Get-UagState -RunDir $o.Run -Name 'UAG2'
            $s2.state | Should -Be 'failed'; $s2.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty
            @($o.Result.Rows | Where-Object { $_.Name -eq 'UAG2' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', "$($case.Step):failed")
            $o.Text | Should -Match (W 'Block 1 done: 2 in service, 1 failed, 0 for review, 0 needing action, 0 not attempted (')
        }
    }
}

Describe 'Get-UagChildEvidence and Resolve-UagInterruptedChild (0.9.0)' {
    BeforeAll {
        $script:REvents = [System.Collections.Generic.List[string]]::new()
        $script:RVms = @{}
        $script:AlivePids = @()
        $script:AliveStart = (Get-Date).AddMinutes(-20)
        function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) $script:REvents.Add('open'); return [pscustomobject]@{ VcHost = 'vc.example.test'; Port = 443; Token = 'tok' } }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) $script:REvents.Add('close') }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($script:RVms.ContainsKey($Name)) { return @($script:RVms[$Name] | ForEach-Object { [pscustomobject]@{ name = $Name; vm = $_.Id; power_state = $_.State } }) }; return @() }
        function Start-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
            $script:REvents.Add("start $VmId")
            return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
        }
        function Get-Process { param([int]$Id, $ErrorAction) $script:REvents.Add("getproc $Id"); if ($script:AlivePids -contains $Id) { return [pscustomobject]@{ Id = $Id; ProcessName = 'pwsh'; StartTime = $script:AliveStart } }; return $null }
        $script:RCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
        function New-RPlan([string]$VmName = 'UAG1-OLD') {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue $VmName -Force
            $p = Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $null = Get-UagCycleBlocks -Plans @($p)
            return $p
        }
        function New-RCtx([string]$RunDir, [hashtable]$Over) {
            $c = @{ RunDir = $RunDir; InPlace = $true; VcCred = $script:RCred; DeployDir = $script:Pkg; ManifestHost = [Environment]::MachineName; Total = 1 }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Set-Running([string]$RunDir, $Plan, [int]$ProcId, [string]$StartedAt = '', [string]$OldVmName = 'UAG1-OLD') {
            if (-not $StartedAt) { $StartedAt = (Get-Date).AddMinutes(-20).ToString('o') }
            $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
            $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -Step 'shutdown' -Result 'ok' -Detail 'earlier' -Extra @{ oldVm = @{ name = $OldVmName; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -Step 'deploy' -Result 'running' -Detail "pid $ProcId started" -Extra @{ child = @{ pid = $ProcId; startedAt = $StartedAt; timedOut = $false } }
        }
        function Write-Transcript([string]$RunDir, [bool]$Success, [bool]$Ended = $true) {
            # The shape Start-Transcript / Stop-Transcript leave: the end marker is present unless -Ended $false (a child still writing, or killed).
            $dir = Join-Path (Join-Path $RunDir 'deploy') 'UAG1'
            $null = New-Item -ItemType Directory -Path $dir -Force
            $p = Join-Path $dir 'UAG1.transcript.txt'
            $footer = if ($Ended) { "**********************`nPowerShell transcript end`nEnd time: 20261107120000`n**********************`n" } else { '' }
            [IO.File]::WriteAllText($p, "FAKE uagdeploy`n$(if ($Success) { 'UAG virtual appliance UAG1 deployed successfully' } else { 'Error: ds missing' })`n$footer")
            return $p
        }
        function Invoke-Resolve($Plan, [hashtable]$Ctx) {
            $st = Get-UagState -RunDir $Ctx.RunDir -Name $Plan.Name
            $ev = Get-UagChildEvidence -Plan $Plan -State $st -RunDir $Ctx.RunDir
            $ev | Should -Not -BeNullOrEmpty
            $text = [System.Collections.Generic.List[string]]::new()
            $r = . { Resolve-UagInterruptedChild -Plan $Plan -Context $Ctx -State $st -Evidence $ev } 6>&1 |
                 ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord]) { $text.Add([string]$_) } else { $_ } }
            return @{ Result = $r; Text = ($text -join "`n"); Evidence = $ev }
        }
        function Reset-R { $script:REvents.Clear(); $script:RVms = @{ 'UAG1-OLD' = @(@{ Id = 'vm-9'; State = 'POWERED_OFF' }) }; $script:AlivePids = @() }
        function PowerEvents { return @($script:REvents | Where-Object { $_ -notlike 'getproc*' }) }
    }
    It 'reads the three evidence forms and nothing else' {
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run | Should -BeNullOrEmpty -Because 'a pending row'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'launch pending' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false } }
        $f1 = Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run
        $f1.Form | Should -Be 1; $f1.ProcessId | Should -Be 0; $f1.Transcript | Should -Be (Join-Path (Join-Path (Join-Path $run 'deploy') 'UAG1') 'UAG1.transcript.txt'); $f1.LaunchIni | Should -Match 'UAG1\.launch\.ini$'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'still running' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).ToString('o'); timedOut = $true } }
        $f2 = Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run
        $f2.Form | Should -Be 2; $f2.ProcessId | Should -Be 4120
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'plain failure' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).ToString('o'); timedOut = $false } }
        Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run | Should -BeNullOrEmpty -Because 'a plain deploy failed with no transcript is fresh'
        $t = Write-Transcript $run $false
        (Get-Item -LiteralPath $t).LastWriteTime = (Get-Date).AddMinutes(-5)
        Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run | Should -BeNullOrEmpty -Because 'the transcript is older than the deploy step: judged already'
        (Get-Item -LiteralPath $t).LastWriteTime = (Get-Date).AddMinutes(5)
        (Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run).Form | Should -Be 3 -Because 'a transcript newer than the deploy step'
        $run2 = New-Run @($plan.Row)
        $null = Write-Transcript $run2 $true
        (Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run2 -Name 'UAG1') -RunDir $run2).Form | Should -Be 3 -Because 'a transcript with no deploy step: the parent died before any deploy write'
    }
    It 'leaves a row alone whose child was started on another machine, for every evidence form, with no power change and no state write' {
        Reset-R
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Set-Running $run $plan 4120
        $before = (Get-UagState -RunDir $run -Name 'UAG1').updated
        $o = Invoke-Resolve $plan (New-RCtx $run @{ ManifestHost = 'OTHERDESK' })
        $o.Result.Outcome | Should -Be 'actionNeeded'; @($o.Result.Rows) | Should -BeNullOrEmpty
        $o.Text | Should -Match (W '[1/1] UAG1: [action needed] its child was started on OTHERDESK; this machine cannot see whether it still runs; resume on OTHERDESK once its window has ended')
        @($script:REvents).Count | Should -Be 0 -Because 'no pid test, no vCenter session, nothing powered'
        (Get-UagState -RunDir $run -Name 'UAG1').updated | Should -Be $before
        Get-UagCycleRowOutcome -State (Get-UagState -RunDir $run -Name 'UAG1') | Should -Be 'actionNeeded'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'timed out' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).ToString('o'); timedOut = $true } }
        (Invoke-Resolve $plan (New-RCtx $run @{ ManifestHost = 'OTHERDESK' })).Result.Outcome | Should -Be 'actionNeeded' -Because 'form 2'
        @($script:REvents).Count | Should -Be 0
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle UAG1 interrupted-child action-needed its child was started on OTHERDESK'
    }
    It 'leaves a row alone whose pid is alive (a pwsh started within 60 s of the record), treats pid 0 as gone' {
        Reset-R
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Set-Running $run $plan 4120 $script:AliveStart.ToString('o')
        $script:AlivePids = @(4120)
        $o = Invoke-Resolve $plan (New-RCtx $run @{})
        $o.Result.Outcome | Should -Be 'actionNeeded'
        $o.Text | Should -Match (W '[1/1] UAG1: [action needed] the child (pid 4120) still runs; resume when its window has ended')
        @($script:REvents) | Should -Be @('getproc 4120') -Because 'nothing powered, no vCenter session'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.deploy.result | Should -Be 'running'
        Test-UagChildProcessAlive -ProcessId 4120 -StartedAt $script:AliveStart.AddMinutes(-5).ToString('o') | Should -BeFalse -Because 'a start time more than 60 s away is another process'
        Test-UagChildProcessAlive -ProcessId 0 -StartedAt $script:AliveStart.ToString('o') | Should -BeFalse
        Reset-R
        $run0 = New-Run @($plan.Row)
        Set-Running $run0 $plan 0
        $null = Write-Transcript $run0 $false
        $o0 = Invoke-Resolve $plan (New-RCtx $run0 @{})
        $o0.Result.Outcome | Should -Be 'failed'
        @($script:REvents | Where-Object { $_ -like 'getproc*' }).Count | Should -Be 0 -Because 'pid 0 counts as gone without a lookup'
    }
    It 'leaves a pid-0 row alone while its transcript is still being written (no end marker, written within 10 minutes): no power change, the launch copy kept; judges it once the marker is there or the write is old' {
        Reset-R
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Set-Running $run $plan 0
        $t = Write-Transcript $run $false $false
        $li = Join-Path (Split-Path $t) 'UAG1.launch.ini'; [IO.File]::WriteAllText($li, "target=vi://u:VcPw1234%21@vc/`n")
        $o = Invoke-Resolve $plan (New-RCtx $run @{})
        $o.Result.Outcome | Should -Be 'actionNeeded'; @($o.Result.Rows) | Should -BeNullOrEmpty
        $o.Text | Should -Match (W '[1/1] UAG1: [action needed] a child may still run (pid unknown: the run was stopped before it recorded the pid); its transcript was written ')
        $o.Text | Should -Match (W 's ago and has no end marker; resume once its window has ended (after 10 min without a write the transcript is judged)')
        @(PowerEvents).Count | Should -Be 0 -Because 'nothing powered, no vCenter session'
        Test-Path -LiteralPath $li | Should -BeTrue -Because 'the child may not have read its INI yet'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.deploy.result | Should -Be 'running'
        (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle UAG1 interrupted-child action-needed a child may still run \(pid unknown'
        (Test-UagTranscriptOpen -Path $t).Open | Should -BeTrue
        # Aged past the window: judged (failed, the old VM powered on again), the launch copy deleted.
        (Get-Item -LiteralPath $t).LastWriteTime = (Get-Date).AddMinutes(-11)
        (Test-UagTranscriptOpen -Path $t).Open | Should -BeFalse
        $o2 = Invoke-Resolve $plan (New-RCtx $run @{})
        $o2.Result.Outcome | Should -Be 'failed'
        @(PowerEvents) | Should -Contain 'start vm-9'
        Test-Path -LiteralPath $li | Should -BeFalse
        # Fresh with the end marker: the child has ended, judged at once.
        Reset-R
        $run2 = New-Run @($plan.Row); Set-Running $run2 $plan 0; $null = Write-Transcript $run2 $false
        (Invoke-Resolve $plan (New-RCtx $run2 @{})).Result.Outcome | Should -Be 'failed'
        @(PowerEvents) | Should -Contain 'start vm-9'
        (Test-UagTranscriptOpen -Path (Join-Path $run2 'nowhere.txt')).Open | Should -BeFalse
        # A recorded pid never takes this path: gone is gone.
        Reset-R
        $run3 = New-Run @($plan.Row); Set-Running $run3 $plan 4120; $null = Write-Transcript $run3 $false $false
        (Invoke-Resolve $plan (New-RCtx $run3 @{})).Result.Outcome | Should -Be 'failed'
    }
    It 'judges a gone pid from the transcript with -ExitUnknown and the VM power state: deployed with the line and POWERED_ON, failed and restored otherwise' {
        Reset-R; $script:RVms['UAG1'] = @(@{ Id = 'vm-10'; State = 'POWERED_ON' })
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Set-Running $run $plan 4120
        $t = Write-Transcript $run $true
        [IO.File]::WriteAllText((Join-Path (Split-Path $t) 'UAG1.launch.ini'), "target=vi://u:VcPw1234%21@vc/`n")
        $o = Invoke-Resolve $plan (New-RCtx $run @{})
        $o.Result.Outcome | Should -Be 'ready'
        @($o.Result.Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('deploy:ok')
        $o.Text | Should -Match ((W 'the child (pid 4120) of an interrupted run has ended; judging its transcript') + '[\s\S]*' + (W '[1/1] UAG1: [OvfDeployed] UAG1 (judged from the transcript after an interrupted run)'))
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'deployed'; $st.steps.deploy.result | Should -Be 'ok'
        $st.steps.deploy.detail | Should -Be 'judged from the transcript after an interrupted run; exit code unknown (the window closed before the parent read it); the replacement is POWERED_ON'
        Test-Path (Join-Path (Split-Path $t) 'UAG1.launch.ini') | Should -BeFalse -Because 'the launch copy goes first'
        @(PowerEvents) | Should -Be @('open', 'close') -Because 'the VM half reads, powers nothing'
        # No success line: failed, and the restore powers the old VM on (the replacement absent).
        Reset-R
        $run2 = New-Run @($plan.Row); Set-Running $run2 $plan 4120; $null = Write-Transcript $run2 $false
        $o2 = Invoke-Resolve $plan (New-RCtx $run2 @{})
        $o2.Result.Outcome | Should -Be 'failed'
        @($o2.Result.Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('deploy:failed', 'restore:ok')
        $o2.Text | Should -Match (W 'no "UAG virtual appliance <name> deployed successfully" line in the transcript; exit code unknown (the window closed before the parent read it) (judged after an interrupted run). Transcript: ')
        @(PowerEvents) | Should -Be @('open', 'close', 'open', 'start vm-9', 'close')
        (Get-UagState -RunDir $run2 -Name 'UAG1').steps.deploy.detail | Should -Match 'exit code unknown \(the window closed before the parent read it\)'
        # No transcript at all: failed with the path named, restored.
        Reset-R
        $run3 = New-Run @($plan.Row); Set-Running $run3 $plan 4120
        $o3 = Invoke-Resolve $plan (New-RCtx $run3 @{})
        $o3.Result.Outcome | Should -Be 'failed'
        $o3.Text | Should -Match 'no\s+transcript\s+at\s+[\s\S]*UAG1\.transcript\.txt;\s+exit\s+code\s+unknown'
        @(PowerEvents) | Should -Contain 'start vm-9'
        # The line present but the replacement absent: failed.
        Reset-R
        $run4 = New-Run @($plan.Row); Set-Running $run4 $plan 4120; $null = Write-Transcript $run4 $true
        $o4 = Invoke-Resolve $plan (New-RCtx $run4 @{})
        $o4.Result.Outcome | Should -Be 'failed'
        $o4.Text | Should -Match (W "the success line is present but the replacement 'UAG1' is absent in vCenter")
        @(PowerEvents) | Should -Contain 'start vm-9'
    }
    It 'clears child.timedOut with the verdict, so a judged row reads failed (redeployed by the next resume), never action-needed again' {
        Reset-R
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        Set-Running $run $plan 4120
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'still running after 5 min' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).AddMinutes(-30).ToString('o'); timedOut = $true } }
        $null = Write-Transcript $run $false
        $o = Invoke-Resolve $plan (New-RCtx $run @{})
        $o.Evidence.Form | Should -Be 2
        $o.Result.Outcome | Should -Be 'failed'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.child.timedOut | Should -BeFalse; $st.child.pid | Should -Be 4120
        Get-UagChildEvidence -Plan $plan -State $st -RunDir $run | Should -BeNullOrEmpty -Because 'judged once; the next resume redeploys instead of judging again'
        $script:RVms['UAG1'] = @(@{ Id = 'vm-10'; State = 'POWERED_ON' })
        $run2 = New-Run @($plan.Row); Set-Running $run2 $plan 4120; $null = Write-Transcript $run2 $true
        $o2 = Invoke-Resolve $plan (New-RCtx $run2 @{})
        $o2.Result.Outcome | Should -Be 'ready'
        (Get-UagState -RunDir $run2 -Name 'UAG1').child.timedOut | Should -BeFalse
    }
    It 'filters the hits under the replacement''s name by id: the old VM itself is the same-name case and counts as absent; another id powered on with the line is the replacement' {
        Reset-R
        $same = New-RPlan 'UAG1'
        $run = New-Run @($same.Row); Set-Running $run $same 4120 '' 'UAG1'; $null = Write-Transcript $run $true
        $script:RVms = @{ 'UAG1' = @(@{ Id = 'vm-9'; State = 'POWERED_OFF' }) }
        $o = Invoke-Resolve $same (New-RCtx $run @{})
        $o.Result.Outcome | Should -Be 'failed'
        $o.Text | Should -Match (W "the replacement 'UAG1' is absent in vCenter")
        @(PowerEvents) | Should -Contain 'start vm-9' -Because 'the restore finds the old VM under its id and powers it on'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.restore.result | Should -Be 'ok'
        Reset-R
        $run2 = New-Run @($same.Row); Set-Running $run2 $same 4120 '' 'UAG1'; $null = Write-Transcript $run2 $true
        $script:RVms = @{ 'UAG1' = @(@{ Id = 'vm-9'; State = 'POWERED_OFF' }, @{ Id = 'vm-10'; State = 'POWERED_ON' }) }
        $o2 = Invoke-Resolve $same (New-RCtx $run2 @{})
        $o2.Result.Outcome | Should -Be 'ready'
        (Get-UagState -RunDir $run2 -Name 'UAG1').state | Should -Be 'deployed'
        @(PowerEvents) | Should -Be @('open', 'close')
    }
    It 'without a vCenter session (side by side) the transcript alone decides and nothing is restored; transcript-only evidence is judged the same way' {
        Reset-R
        $plan = New-RPlan; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
        $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'deploy' -Result 'running' -Detail 'launch pending' -Extra @{ child = @{ pid = 4120; startedAt = (Get-Date).AddMinutes(-20).ToString('o'); timedOut = $false } }
        $null = Write-Transcript $run $true
        $o = Invoke-Resolve $plan (New-RCtx $run @{ InPlace = $false; VcCred = $null })
        $o.Result.Outcome | Should -Be 'ready'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.deploy.detail | Should -Match 'the replacement is not checked \(no vCenter session\)'
        @(PowerEvents).Count | Should -Be 0
        $run2 = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
        $null = Write-Transcript $run2 $false
        $o2 = Invoke-Resolve $plan (New-RCtx $run2 @{ InPlace = $false; VcCred = $null })
        $o2.Evidence.Form | Should -Be 3
        $o2.Result.Outcome | Should -Be 'failed'
        @($o2.Result.Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('deploy:failed') -Because 'no restore side by side'
        $o2.Text | Should -Match (W 'the child (pid 0) of an interrupted run has ended')
        @(PowerEvents).Count | Should -Be 0
    }
}

Describe 'The hard power-off question (0.10.0)' {
    BeforeAll {
        # The vSphere Automation API behind Stop-UagVCenterVm: a power state per VM id; the guest shutdown
        # refused, or accepted and never finished; the hard stop.
        $script:HsCalls = [System.Collections.Generic.List[string]]::new()
        $script:HsPower = @{}
        $script:HsGuestRefused = $false
        # HsOffAtRead: the guest finishes by itself at this read of the power state (0: never).
        $script:HsReads = 0; $script:HsOffAtRead = 0
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, [hashtable]$Headers, $Body, [string]$ExpectContentType = 'application/json', [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $script:HsCalls.Add("$Method $Uri")
            if ($Method -eq 'GET' -and $Uri -match '/api/vcenter/vm/([^/]+)/power$') {
                $id = $Matches[1]; $script:HsReads++
                if ($script:HsOffAtRead -gt 0 -and $script:HsReads -ge $script:HsOffAtRead) { $script:HsPower[$id] = 'POWERED_OFF' }
                return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = (@{ state = $script:HsPower[$id] } | ConvertTo-Json) }
            }
            if ($Uri -match '/guest/power\?action=shutdown$') { if ($script:HsGuestRefused) { throw 'HTTP 400: POST guest/power failed. VMware Tools is not running' }; return [pscustomobject]@{ StatusCode = 204; ContentType = ''; Content = '' } }
            if ($Uri -match '/api/vcenter/vm/([^/]+)/power\?action=stop$') { $script:HsPower[$Matches[1]] = 'POWERED_OFF'; return [pscustomobject]@{ StatusCode = 204; ContentType = ''; Content = '' } }
            throw "STUB: unexpected $Method $Uri"
        }
        # The question itself: the answer of the test, and what was asked.
        $script:HsAsked = [System.Collections.Generic.List[string]]::new()
        $script:HsAnswer = $false; $script:HsInteractive = $true; $script:HsOffWhileAsked = $false
        function Test-UiInteractive { return $script:HsInteractive }
        function Read-UiYesNo { param([string]$Prompt, [bool]$Default, [switch]$Explicit) $script:HsAsked.Add("$Prompt|$Default|$Explicit"); if ($script:HsOffWhileAsked) { $script:HsPower['vm-5'] = 'POWERED_OFF' }; return $script:HsAnswer }
        function Reset-HardStop { $script:HsCalls.Clear(); $script:HsPower = @{ 'vm-5' = 'POWERED_ON' }; $script:HsAsked.Clear(); $script:HsGuestRefused = $false; $script:HsAnswer = $false; $script:HsInteractive = $true; $script:HsOffWhileAsked = $false; $script:UagNoGuide = $false; $script:HsReads = 0; $script:HsOffAtRead = 0 }
        # The window and the grace period of the tests are 0 s: one read of the power state each.
        function Invoke-HardStop([switch]$Force) { return (Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 0 -GraceSeconds 0 -ForcePowerOff:$Force) }
    }
    AfterAll { $script:UagNoGuide = $false }
    It 'yes at the question: the hard stop; the question names the VM and the seconds waited and takes only the whole word' {
        Reset-HardStop; $script:HsAnswer = $true
        $r = Invoke-HardStop
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'hard'
        $script:HsAsked.Count | Should -Be 1
        $script:HsAsked[0] | Should -Match "^'UAG5' is still powered on after \d+ s\. Force a hard power-off\?\|False\|True$" -Because 'the default is no and the form is the explicit one (yes/no)'
        ($r.Lines -join "`n") | Should -Match 'still POWERED_ON after \d+ s[\s\S]*hard power-off confirmed at the question; hard stop[\s\S]*powered off \(hard stop\)'
        @($script:HsCalls | Where-Object { $_ -match 'power\?action=stop$' }).Count | Should -Be 1
    }
    It 'no at the question after a refused guest shutdown: the method declined, the VM left running, no stop request sent' {
        Reset-HardStop; $script:HsAnswer = $false; $script:HsGuestRefused = $true
        $r = Invoke-HardStop
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'; $r.GuestRequested | Should -BeFalse -Because 'vCenter refused the guest shutdown: nothing was started'
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
        $script:HsPower['vm-5'] | Should -Be 'POWERED_ON'
        $r.Lines[-1] | Should -Be 'UAG5: left powered on: the hard power-off was declined at the question (-ForcePowerOff allows it without a question)'
    }
    It 'no at the question after an ACCEPTED guest shutdown: declined, and the VM is not said to be left powered on (the guest may still finish)' {
        Reset-HardStop; $script:HsAnswer = $false
        $r = Invoke-HardStop
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'; $r.GuestRequested | Should -BeTrue
        @($script:HsCalls | Where-Object { $_ -match 'guest/power\?action=shutdown$' }).Count | Should -Be 1
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
        $r.Lines[-1] | Should -Match '^UAG5: no hard power-off: declined at the question \(-ForcePowerOff allows it without a question\)\. The guest shutdown requested \d+ s ago was accepted and may still complete: the VM may power off by itself$'
        ($r.Lines -join "`n") | Should -Not -Match 'left powered on'
    }
    It 'no console and no switch: the answer is no, nothing is asked, and the last line names -ForcePowerOff' {
        Reset-HardStop; $script:HsInteractive = $false; $script:HsGuestRefused = $true
        $r = Invoke-HardStop
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'; $script:HsAsked.Count | Should -Be 0
        $r.GuestRequested | Should -BeFalse
        $r.Lines[-1] | Should -Be 'UAG5: left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question'
        ($r.Lines -join "`n") | Should -Match 'the guest shutdown was refused \(HTTP 400'
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
        $script:HsReads | Should -Be 1 -Because 'nothing was started, so there is nothing to wait for: the state is read once, at the start'
    }
    It '-NoGuide on a console after a refused guest shutdown: declined without a question, the line says why' {
        Reset-HardStop; $script:UagNoGuide = $true; $script:HsGuestRefused = $true
        $r = Invoke-HardStop
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'; $script:HsAsked.Count | Should -Be 0
        $r.Lines[-1] | Should -Be 'UAG5: left powered on: -NoGuide asks no question before a hard power-off; -ForcePowerOff allows it without a question'
    }
    It 'no question to ask after an ACCEPTED guest shutdown: the state is read again after the grace period, and a VM still on is reported as one which may power off by itself' {
        foreach ($case in @(@{ I = $false; N = $false; Why = 'no console to ask for the hard power-off' }, @{ I = $true; N = $true; Why = '-NoGuide asks no question before a hard power-off' })) {
            Reset-HardStop; $script:HsInteractive = $case.I; $script:UagNoGuide = $case.N
            $r = Invoke-HardStop
            $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'; $script:HsAsked.Count | Should -Be 0
            $r.GuestRequested | Should -BeTrue
            $script:HsReads | Should -Be 3 -Because 'the start, the window, and once more after the grace period'
            $r.Lines[-1] | Should -Match ('^UAG5: no hard power-off: ' + [regex]::Escape($case.Why) + '; -ForcePowerOff allows it without a question\. The guest shutdown requested \d+ s ago was accepted and may still complete: the VM may power off by itself$')
            ($r.Lines -join "`n") | Should -Not -Match 'left powered on' -Because 'a guest shutdown in flight is not an appliance left serving'
            @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
        }
    }
    It 'a guest finishing inside the grace period reads as a guest shutdown, not as a declined one' {
        Reset-HardStop; $script:HsInteractive = $false; $script:HsOffAtRead = 3
        $r = Invoke-HardStop
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'guest'; $r.GuestRequested | Should -BeTrue
        $r.Lines[-1] | Should -Match '^UAG5: powered off by the guest after \d+ s, behind the window of 0 s$'
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
    }
    It '-ForcePowerOff: no question, the hard stop as in 0.8 and 0.9, with or without a console, also under -NoGuide' {
        foreach ($case in @(@{ I = $true; N = $false }, @{ I = $false; N = $false }, @{ I = $true; N = $true })) {
            Reset-HardStop; $script:HsInteractive = $case.I; $script:UagNoGuide = $case.N
            $r = Invoke-HardStop -Force
            $r.Ok | Should -BeTrue; $r.Method | Should -Be 'hard'; $script:HsAsked.Count | Should -Be 0
            ($r.Lines -join "`n") | Should -Match 'still POWERED_ON after \d+ s; hard stop[\s\S]*powered off \(hard stop\)'
        }
    }
    It 'a refused guest shutdown has its own question text (no wait happened)' {
        Reset-HardStop; $script:HsAnswer = $true; $script:HsGuestRefused = $true
        $r = Invoke-HardStop
        $r.Method | Should -Be 'hard'
        $script:HsAsked[0] | Should -Be "'UAG5' is still powered on: the guest shutdown was refused. Force a hard power-off?|False|True"
    }
    It 'a guest finishing while the question is open reads as a guest shutdown, whatever the answer' {
        Reset-HardStop; $script:HsAnswer = $false; $script:HsOffWhileAsked = $true
        $r = Invoke-HardStop
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'guest' -Because 'a no on a VM already off must not read as an appliance still serving'
        $r.Lines[-1] | Should -Be 'UAG5: powered off by the guest while the question was open'
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
    }
    It 'with the real question: (yes/no) is shown, y and Enter are asked again, the whole word yes stops hard; a closed input reads no' {
        Reset-HardStop
        # The real Read-UiYesNo of the script, under the name the function calls; the keyboard is a queue.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
        . ([scriptblock]::Create($ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Read-UiYesNo' }, $true).Extent.Text))
        $script:HsPrompts = [System.Collections.Generic.List[string]]::new(); $script:HsTyped = [System.Collections.Generic.Queue[string]]::new()
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString) $script:HsPrompts.Add($Prompt); $script:UiInputEnded = $false; if ($script:HsTyped.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:HsTyped.Dequeue() }
        'y', '', 'yes' | ForEach-Object { $script:HsTyped.Enqueue($_) }
        $r = . { Invoke-HardStop } 6>$null
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'hard'
        $script:HsPrompts.Count | Should -Be 3
        $script:HsPrompts[0] | Should -Match "^'UAG5' is still powered on after \d+ s\. Force a hard power-off\? \(yes/no\)$"
        Reset-HardStop; $script:HsPrompts.Clear(); $script:HsTyped.Clear(); $script:HsTyped.Enqueue('no')
        $r2 = . { Invoke-HardStop } 6>$null
        $r2.Ok | Should -BeFalse; $r2.Method | Should -Be 'declined'; $script:HsPower['vm-5'] | Should -Be 'POWERED_ON'
        Reset-HardStop; $script:HsPrompts.Clear(); $script:HsTyped.Clear()
        $r3 = . { Invoke-HardStop } 6>$null
        $r3.Ok | Should -BeFalse; $r3.Method | Should -Be 'declined' -Because 'an input closed at the question confirms nothing'
        @($script:HsCalls | Where-Object { $_ -match 'action=stop' }).Count | Should -Be 0
    }
}

Describe 'The old VM by its id, -RenameOld, the guard before the child and the restore (0.10.0)' {
    BeforeAll {
        # A vCenter with a state: VM id -> name and power state. The rename changes the name of an id.
        $script:VmById = @{}
        $script:RLog = [System.Collections.Generic.List[string]]::new()
        $script:RenameOk = $true
        $script:StopResult = $null
        $script:RVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) return [pscustomobject]@{ VcHost = 'vcenter.example.test'; Port = 443; Token = 'tok' } }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) $script:RLog.Add("find $Name"); return @($script:VmById.Keys | Sort-Object | Where-Object { $script:VmById[$_].Name -eq $Name } | ForEach-Object { [pscustomobject]@{ name = $script:VmById[$_].Name; vm = $_; power_state = $script:VmById[$_].State } }) }
        function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) $script:RLog.Add("byid $VmId"); if ($script:VmById.ContainsKey($VmId)) { return [pscustomobject]@{ vm = $VmId; name = $script:VmById[$VmId].Name; power_state = $script:VmById[$VmId].State } } }
        function Rename-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [pscredential]$Credential, [string]$VmId, [string]$NewName)
            $script:RLog.Add("rename $VmId -> $NewName")
            $old = $script:VmById[$VmId].Name
            if (-not $script:RenameOk) { return [pscustomobject]@{ Ok = $false; Name = $old; Seconds = 1; Lines = @("'$old' ($VmId): the rename to '$NewName' failed: vCenter refused Login: nope") } }
            $script:VmById[$VmId].Name = $NewName
            return [pscustomobject]@{ Ok = $true; Name = $NewName; Seconds = 2; Lines = @("'$old' ($VmId): rename to '$NewName' requested (vSphere Web Services, Rename_Task)", "'$NewName' ($VmId): the new name reads back after 2 s (was '$old')") }
        }
        function Stop-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff)
            $script:RLog.Add("stop $VmId force=$([bool]$ForcePowerOff)")
            if ($script:StopResult) { return (& $script:StopResult $VmName) }
            $script:VmById[$VmId].State = 'POWERED_OFF'
            return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") }
        }
        # StartOk: the power-on takes ($false: vCenter refuses it). BusyAddresses: the addresses another host answers on.
        $script:StartOk = $true; $script:BusyAddresses = @()
        function Start-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
            $script:RLog.Add("start $VmId")
            if (-not $script:StartOk) { return [pscustomobject]@{ Ok = $false; State = ''; Lines = @("${VmName}: the power-on failed (HTTP 500: no host is available); power it on in vCenter by hand") } }
            $script:VmById[$VmId].State = 'POWERED_ON'; return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
        }
        function Test-UagAddressInUse { param([string]$Address) if ($Address -in $script:BusyAddresses) { return @('TCP 443 open') }; return @() }
        function New-RPlan([string]$OldVm) {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue $OldVm -Force
            return (Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        function New-RRun($Row) {
            $run = Join-Path $script:Work ("rrun-" + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            return $run
        }
        function New-RCtx([string]$Run, [hashtable]$Over) {
            $c = @{ RunDir = $Run; VcCred = $script:RVcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                    InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 0; CutoverWaitSeconds = 30; NoAddressProbe = $false }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Reset-Vc([hashtable]$V) { $script:VmById = $V; $script:RLog.Clear(); $script:RenameOk = $true; $script:StopResult = $null; $script:StartOk = $true; $script:BusyAddresses = @() }
        function StepsOf($Rows) { return @($Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) }
    }
    Context 'the pre-flight (Invoke-UagVCenterLookup)' {
        It 'with -RenameOld lets the INI name equal the old VM name, wants the suffixed name free, and marks no VM for an overwrite' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'
            $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld
            @($look.Errors) | Should -BeNullOrEmpty; @($look.Warnings) | Should -BeNullOrEmpty
            ($look.Lines -join "`n") | Should -Match "-RenameOld: the old VM 'UAG1' \(vm-1\) is renamed to 'UAG1-old' after its export, before its shutdown; the name 'UAG1-old' is free, and the replacement takes the name 'UAG1'"
            $plan.OldVmId | Should -Be 'vm-1'; $plan.OldVmOriginalName | Should -Be 'UAG1'; $plan.OldVmRenameTo | Should -Be 'UAG1-old'
            @($plan.OverwriteVmIds) | Should -BeNullOrEmpty -Because 'with a rename OVF Tool may never replace the old VM'
        }
        It 'takes the original name from vCenter, not from the workbook spelling of it: the suffixed name is built on the name the VM carries' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'uag1'
            $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld
            @($look.Errors) | Should -BeNullOrEmpty
            $plan.OldVmName | Should -BeExactly 'UAG1'
            $plan.OldVmOriginalName | Should -BeExactly 'UAG1' -Because 'the lookup matches without regard to letter case; the name to rename back to is the VM''s own'
            $plan.OldVmRenameTo | Should -BeExactly 'UAG1-old'
            ($look.Lines -join "`n") | Should -MatchExactly "-RenameOld: the old VM 'UAG1' \(vm-1\) is renamed to 'UAG1-old' after its export"
            # Without -RenameOld the same-name rule reads the VM's own name too.
            ((Invoke-UagVCenterLookup -Plans @(New-RPlan 'uag1') -Credential $script:RVcCred -InPlace).Errors -join "`n") | Should -MatchExactly "-InPlace under the same VM name 'UAG1'"
        }
        It 'stops the row when the suffixed name is taken, and accepts another suffix' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' }; 'vm-7' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1'
            $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld
            @($look.Errors).Count | Should -Be 1
            # 0.11.7: the check of the suffixed name stays whole-vCenter, and the words say so.
            $look.Errors[0] | Should -Match "-RenameOld: a VM named 'UAG1-old' exists in vCenter vcenter\.example\.test \(vm-7 POWERED_OFF\)\. The check of the suffixed name looks at the whole vCenter, as the rename may fail on such a VM \(a rename which fails stops the row before any downtime\)\. Pass another -OldVmSuffix"
            @((Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld -OldVmSuffix '_prev').Errors) | Should -BeNullOrEmpty
            $plan.OldVmRenameTo | Should -Be 'UAG1_prev'
        }
        It 'refuses -RenameOld together with -AllowOverwrite, an empty suffix, and a suffixed name over 80 characters' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'
            ((Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld -AllowOverwrite).Errors -join "`n") | Should -Match '-RenameOld and -AllowOverwrite exclude each other'
            ((Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld -OldVmSuffix ('x' * 80)).Errors -join "`n") | Should -Match 'vCenter takes 80 for a VM name'
            ((Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld -OldVmSuffix '').Errors -join "`n") | Should -Match "-OldVmSuffix is empty, so the old VM would keep its name 'UAG1'"
        }
        It 'without -RenameOld the same VM name is still refused as in 0.9.0' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $look = Invoke-UagVCenterLookup -Plans @(New-RPlan 'UAG1') -Credential $script:RVcCred -InPlace
            ($look.Errors -join "`n") | Should -Match "-InPlace under the same VM name 'UAG1'"
        }
        It 'lists several VMs under the old name with their ids and does not choose between them' {
            Reset-Vc @{ 'vm-2' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-3' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
            $look = Invoke-UagVCenterLookup -Plans @(New-RPlan 'UAG1-OLDVM') -Credential $script:RVcCred -InPlace
            ($look.Errors -join "`n") | Should -Match "-InPlace: 2 VMs are named 'UAG1-OLDVM' in vCenter vcenter\.example\.test \(vm-2 POWERED_ON, vm-3 POWERED_OFF\); the script does not choose between them"
        }
        It 'on a resume finds the old VM by its recorded id under whatever name it carries, and never takes another VM for an id which is gone' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'
            $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -RenameOld -OldVm @{ UAG1 = @{ id = 'vm-1'; name = 'UAG1'; renamedTo = 'UAG1-old' } }
            @($look.Errors) | Should -BeNullOrEmpty -Because 'the suffixed name is this row''s own old VM, by id'
            ($look.Lines -join "`n") | Should -Match "-RenameOld: the old VM \(vm-1\) carries the suffixed name 'UAG1-old' already"
            $look.Rows[0].OldVm | Should -Be 'UAG1-old (vm-1)'; $look.Rows[0].OldVmState | Should -Be 'POWERED_ON' -Because 'the row of the pre-flight table shows the old VM under the name it carries now'
            $plan.OldVmName | Should -Be 'UAG1-old'; $plan.OldVmOriginalName | Should -Be 'UAG1'
            # Renamed by hand to something else: the id still finds it.
            $script:VmById['vm-1'].Name = 'UAG1-manual'; $script:RLog.Clear()
            $null = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -OldVm @{ UAG1 = @{ id = 'vm-1'; name = 'UAG1'; renamedTo = 'UAG1-old' } }
            @($script:RLog) | Should -Contain 'byid vm-1'
            $plan.OldVmName | Should -Be 'UAG1-manual'
            # The recorded VM is gone: a VM under its name with another id is not taken for it.
            Reset-Vc @{ 'vm-2' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
            $plan3 = New-RPlan 'UAG1-OLDVM'
            $look3 = Invoke-UagVCenterLookup -Plans @($plan3) -Credential $script:RVcCred -InPlace -OldVm @{ UAG1 = @{ id = 'vm-1'; name = 'UAG1-OLDVM'; renamedTo = '' } }
            ($look3.Errors -join "`n") | Should -Match "-InPlace: the VM of the appliance being replaced \(vm-1, last known as 'UAG1-OLDVM'\) no longer exists in vCenter"
        }
        It 'reads the records of a resumed run from its state files, and lets OVF Tool replace only the VM the restore recorded as left behind' {
            Reset-Vc @{ 'vm-9' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-10' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1-OLDVM'
            $run = New-RRun $plan.Row
            # 0.11.6: a leftover comes with the child record of the launch which left it.
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-9'; powerStateBefore = 'POWERED_ON'; renamedTo = '' }; leftoverVm = @{ id = 'vm-10'; name = 'UAG1'; powerState = 'POWERED_OFF' }
                                                                                                                                                              child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = ''; vmName = 'UAG1' } }
            $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -Redeploy @{ UAG1 = 'vm-9' } -RunDir $run
            @($look.Errors) | Should -BeNullOrEmpty
            @($plan.OverwriteVmIds) | Should -Be @('vm-10')
            $script:VmById.Remove('vm-10'); $script:VmById['vm-11'] = @{ Name = 'UAG1'; State = 'POWERED_OFF' }
            $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -Redeploy @{ UAG1 = 'vm-9' } -RunDir $run
            ($look2.Errors -join "`n") | Should -Match "It is not the VM the earlier attempt of this run left behind \(vm-10\): rename or remove it in vCenter, or pass -AllowOverwrite\."
            @($plan.OverwriteVmIds) | Should -BeNullOrEmpty
            # 0.11.6: another VM which is not powered off is refused whatever the switches,
            # and on this resume the advice of another name says the run launched the replacement already.
            $script:VmById['vm-11'].State = 'POWERED_ON'
            $look3 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -AllowOverwrite -Redeploy @{ UAG1 = 'vm-9' } -RunDir $run
            @($look3.Errors) | Should -HaveCount 1
            $look3.Errors[0] | Should -Match ([regex]::Escape("So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row. Power it off first (-AllowOverwrite then replaces it), or give the replacement another name (the NewName column, or name= of its INI; not on this resume, since the run launched the replacement of this row as 'UAG1' already: another name needs a new run)"))
            @($plan.OverwriteVmIds) | Should -BeNullOrEmpty
        }
    }
    Context 'the rename step' {
        It 'renames by id, records oldVm with id, name and renamedTo, and is skipped on a resumed row; the shutdown then finds the VM by id' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            $out = . { $script:Rn = Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1 | ForEach-Object { "$_" }
            $script:Rn.Ok | Should -BeTrue
            (StepsOf $script:Rn.Rows) | Should -Be @('rename:ok')
            $script:VmById['vm-1'].Name | Should -Be 'UAG1-old'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.state | Should -Be 'exported'; $st.steps.rename.result | Should -Be 'ok'
            $st.oldVm.id | Should -Be 'vm-1'; $st.oldVm.name | Should -Be 'UAG1'; $st.oldVm.renamedTo | Should -Be 'UAG1-old'
            ((($out -join ' ') -replace '\s+', ' ')) | Should -Match "\[renamed\] 'UAG1' \(vm-1\) renamed to 'UAG1-old' after 2 s; the name 'UAG1' is free for the replacement"
            (Get-Content (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle UAG1 rename OK '
            # Again (a resume): the VM carries the suffixed name already.
            $script:RLog.Clear()
            $null = . { $script:Rn2 = Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            (StepsOf $script:Rn2.Rows) | Should -Be @('rename:skipped')
            @($script:RLog | Where-Object { $_ -like 'rename*' }).Count | Should -Be 0
            # The shutdown finds the VM by id under its new name and keeps the record.
            $null = . { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            $script:Sd.Ok | Should -BeTrue
            $st2 = Get-UagState -RunDir $run -Name 'UAG1'
            $st2.oldVm.name | Should -Be 'UAG1'; $st2.oldVm.renamedTo | Should -Be 'UAG1-old'; $st2.steps.shutdown.detail | Should -Match "'UAG1-old' powered off \(guest\)"
            Get-UagOldVmDisplayName -State $st2 -Row $plan.Row | Should -Be 'UAG1-old'
            $script:VmById['vm-1'].State | Should -Be 'POWERED_OFF'
        }
        It 'a VmName column differing from the VM name in letter case only: the rename, the record and the rename back keep the name vCenter holds' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'uag1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            # A plan carrying the workbook spelling as the original (a pre-flight of an earlier build, or none at all): the live name wins.
            $plan | Add-Member -NotePropertyName OldVmId -NotePropertyValue 'vm-1' -Force
            $plan | Add-Member -NotePropertyName OldVmName -NotePropertyValue 'UAG1' -Force
            $plan | Add-Member -NotePropertyName OldVmOriginalName -NotePropertyValue 'uag1' -Force
            $null = . { $script:RnC = Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            $script:RnC.Ok | Should -BeTrue
            $script:VmById['vm-1'].Name | Should -BeExactly 'UAG1-old'
            (Get-UagState -RunDir $run -Name 'UAG1').oldVm.name | Should -BeExactly 'UAG1'
            # A declined hard power-off takes the rename back: the VM gets its own name, not the workbook's spelling.
            $script:StopResult = { param($n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 0; Lines = @("${n}: left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question") } }
            $null = . { Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            $script:VmById['vm-1'].Name | Should -BeExactly 'UAG1'
            @($script:RLog | Where-Object { $_ -like 'rename*' }) | Should -BeExactly @('rename vm-1 -> UAG1-old', 'rename vm-1 -> UAG1')
            # No pre-flight at all (no OldVmOriginalName on the plan): the same.
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan2 = New-RPlan 'uag1'; $run2 = New-RRun $plan2.Row
            $null = . { Invoke-UagInPlaceRename -Plan $plan2 -Context (New-RCtx $run2 @{ RenameOld = $true }) } 6>&1
            $script:VmById['vm-1'].Name | Should -BeExactly 'UAG1-old'
            (Get-UagState -RunDir $run2 -Name 'UAG1').oldVm.name | Should -BeExactly 'UAG1'
        }
        It 'takes another suffix from the context' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context (New-RCtx $run @{ RenameOld = $true; OldVmSuffix = '_2606' }) } 6>&1
            $script:VmById['vm-1'].Name | Should -Be 'UAG1_2606'
            (Get-UagState -RunDir $run -Name 'UAG1').oldVm.renamedTo | Should -Be 'UAG1_2606'
        }
        It 'a rename which fails stops the row before any downtime: nothing is shut down and the old appliance keeps serving' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }; $script:RenameOk = $false
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $null = . { $script:Rn3 = Invoke-UagInPlaceRename -Plan $plan -Context (New-RCtx $run @{ RenameOld = $true; OldVmSuffix = '_x' }) } 6>&1
            $script:Rn3.Ok | Should -BeFalse
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.state | Should -Be 'failed'; $st.steps.rename.result | Should -Be 'failed'; $st.oldVm.renamedTo | Should -Be ''
            $st.steps.rename.detail | Should -Match "'UAG1' \(vm-1\) was not renamed to 'UAG1_x' \(.*vCenter refused Login: nope\); the vCenter privilege is Virtual machine > Edit inventory > Rename; nothing was shut down and the old appliance keeps serving"
            @($script:RLog | Where-Object { $_ -like 'stop*' }).Count | Should -Be 0
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
            Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
        }
        It 'refuses a suffixed name another VM holds before any Web Services call, and several VMs under the old name' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' }; 'vm-7' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $null = . { $script:Rn4 = Invoke-UagInPlaceRename -Plan $plan -Context (New-RCtx $run @{ RenameOld = $true }) } 6>&1
            $script:Rn4.Ok | Should -BeFalse
            (Get-UagState -RunDir $run -Name 'UAG1').steps.rename.detail | Should -Match "a VM named 'UAG1-old' exists in vCenter vcenter\.example\.test \(vm-7 POWERED_OFF\); the check of the suffixed name looks at the whole vCenter, so 'UAG1' is not renamed"
            @($script:RLog | Where-Object { $_ -like 'rename*' }).Count | Should -Be 0
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $run2 = New-RRun $plan.Row
            $null = . { $script:Rn5 = Invoke-UagInPlaceRename -Plan $plan -Context (New-RCtx $run2 @{ RenameOld = $true }) } 6>&1
            $script:Rn5.Ok | Should -BeFalse
            (Get-UagState -RunDir $run2 -Name 'UAG1').steps.rename.detail | Should -Match "2 VMs are named 'UAG1' in vCenter vcenter\.example\.test \(vm-1 POWERED_ON, vm-2 POWERED_OFF\); the script does not choose between them"
        }
    }
    Context 'a declined hard power-off' {
        It 'fails the row at the step shutdown with the method declined, takes the rename back and leaves the VM running; nothing is deployed' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            $script:StopResult = { param($n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 45; Lines = @("${n}: still POWERED_ON after 45 s", "${n}: left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question") } }
            $null = . { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            $script:Sd.Ok | Should -BeFalse
            (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed')
            $script:VmById['vm-1'].Name | Should -Be 'UAG1' -Because 'a rename already done is taken back'
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.shutdown.detail | Should -Match "^shutdown declined: 'UAG1-old' left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question\. Nothing is deployed for this row and the old appliance keeps serving; the old VM carries its own name 'UAG1' again$"
            $st.oldVm.renamedTo | Should -Be ''
            $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty
            Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
            @($script:RLog | Where-Object { $_ -like 'stop*' }) | Should -Be @('stop vm-1 force=False')
        }
        It 'declined after an ACCEPTED guest shutdown: the appliance is not said to serve, the rename is taken back, and the row reads action needed with both facts' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            $script:StopResult = { param($n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 75; GuestRequested = $true
                                                                 Lines = @("${n}: guest shutdown requested (VMware Tools); waiting up to 45 s", "${n}: still POWERED_ON after 45 s", "${n}: no hard power-off: no console to ask for the hard power-off; -ForcePowerOff allows it without a question. The guest shutdown requested 75 s ago was accepted and may still complete: the VM may power off by itself") } }
            $out = . { $script:SdG = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1 | ForEach-Object { "$_" }
            $script:SdG.Ok | Should -BeFalse
            (StepsOf $script:SdG.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.shutdown.detail | Should -Match "^shutdown declined: 'UAG1-old' no hard power-off: no console to ask for the hard power-off; -ForcePowerOff allows it without a question\. The guest shutdown requested 75 s ago was accepted and may still complete: the VM may power off by itself\. Nothing is deployed for this row; the old VM carries its own name 'UAG1' again$"
            $st.steps.shutdown.detail | Should -Not -Match 'keeps serving' -Because 'a guest shutdown in flight may still take the appliance down'
            $st.steps.restore.result | Should -Be 'partial'
            $st.steps.restore.detail | Should -Be "a guest shutdown was requested for the old VM 'UAG1' (vm-1) and may still complete: the VM may power off by itself, with nothing deployed for this row. Check its power state in vCenter; when it is off, power it on again by hand, or -Resume (the run finds it off and goes on with the deploy)"
            $script:VmById['vm-1'].Name | Should -Be 'UAG1' -Because 'the rename is taken back all the same'
            $st.oldVm.renamedTo | Should -Be ''
            Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded' -Because 'the state of the VM is not known to be stable'
            (($out -join ' ') -replace '\s+', ' ') | Should -Match '\[action needed\] a guest shutdown was requested for the old VM'
            # The VM powers off by itself afterwards: a resume renames again, finds it off and goes on.
            $script:VmById['vm-1'].State = 'POWERED_OFF'; $script:StopResult = $null; $script:RLog.Clear()
            $null = . { $script:RnR = Invoke-UagInPlaceRename -Plan $plan -Context $ctx; $script:SdR = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            $script:RnR.Ok | Should -BeTrue; $script:SdR.Ok | Should -BeTrue
            (Get-UagState -RunDir $run -Name 'UAG1').steps.shutdown.detail | Should -Be "'UAG1-old' already powered off"
            @($script:RLog | Where-Object { $_ -like 'stop*' }).Count | Should -Be 0 -Because 'a VM found off is left alone'
        }
        It 'another host on the addresses and a power-on which fails: the detail says so, the suffixed name is named, and the row reads action needed' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            $script:BusyAddresses = @([string]$plan.Ip0); $script:StartOk = $false
            $out = . { $script:SdB = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1 | ForEach-Object { "$_" }
            $script:SdB.Ok | Should -BeFalse
            (StepsOf $script:SdB.Rows) | Should -Be @('shutdown:failed', 'restore:failed')
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.shutdown.detail | Should -Match ("^another host answers on " + [regex]::Escape([string]$plan.Ip0) + " \(TCP 443 open\); the old appliance could NOT be powered on again \(the power-on failed \(HTTP 500: no host is available\); power it on in vCenter by hand\)$")
            $st.steps.shutdown.detail | Should -Not -Match 'was powered on again'
            $st.steps.restore.result | Should -Be 'failed'
            $st.steps.restore.detail | Should -Match "^the old VM 'UAG1-old' \(vm-1\) is powered off and could not be powered on again \(.*\); it still carries the suffixed name 'UAG1-old' of -RenameOld \(its own name is 'UAG1'\)\. Power it on in vCenter by hand"
            $script:VmById['vm-1'].State | Should -Be 'POWERED_OFF'; $script:VmById['vm-1'].Name | Should -Be 'UAG1-old'
            $st.oldVm.renamedTo | Should -Be 'UAG1-old'
            Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded' -Because 'an appliance down under a suffixed name is not a plain failure a next block may run past'
            (($out -join ' ') -replace '\s+', ' ') | Should -Match '\[action needed\] the old VM ''UAG1-old'' \(vm-1\) is powered off and could not be powered on again'
            # The power-on taking: the old wording, a plain failure, the rename taken back.
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $run2 = New-RRun $plan.Row; $ctx2 = New-RCtx $run2 @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx2 } 6>&1
            $script:BusyAddresses = @([string]$plan.Ip0)
            $null = . { $script:SdB2 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx2 -OldIdentity $null } 6>&1
            (StepsOf $script:SdB2.Rows) | Should -Be @('shutdown:failed')
            $st2 = Get-UagState -RunDir $run2 -Name 'UAG1'
            $st2.steps.shutdown.detail | Should -Match "; the old appliance was powered on again; the old VM carries its own name 'UAG1' again$"
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'; $script:VmById['vm-1'].Name | Should -Be 'UAG1'
            Get-UagCycleRowOutcome -State $st2 | Should -Be 'failed'
        }
        It 'Context.ForcePowerOff reaches Stop-UagVCenterVm' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
            $null = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ ForcePowerOff = $true }) -OldIdentity $null } 6>&1
            @($script:RLog | Where-Object { $_ -like 'stop*' }) | Should -Be @('stop vm-1 force=True')
        }
        It 'when the original name is taken meanwhile the VM keeps serving under its suffixed name: restore partial, action needed, both names in the detail' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row; $ctx = New-RCtx $run @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx } 6>&1
            $script:VmById['vm-5'] = @{ Name = 'UAG1'; State = 'POWERED_OFF' }
            # 0.11.6: the VM of the earlier attempt, named by the pre-flight; a VM it did
            # not name stops the row before the shutdown (tests/UAD.Fix0116.FinalHazard.Tests.ps1).
            $plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-5') -Force
            $script:StopResult = { param($n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 0; Lines = @("${n}: left powered on: the hard power-off was declined at the question (-ForcePowerOff allows it without a question)") } }
            $null = . { $script:Sd3 = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            (StepsOf $script:Sd3.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.restore.detail | Should -Match "the old VM \(vm-1\) serves under its suffixed name 'UAG1-old': a VM named 'UAG1' \(vm-5 POWERED_OFF\) holds the original name"
            $st.oldVm.renamedTo | Should -Be 'UAG1-old'
            Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
        }
        It 'takes a quiesce set for -DrainSeconds back: the appliance never went down, so it serves again' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }; Reset-Appliances -NewQuiesced $true -OldQuiesced $false
            function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
            $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
            $script:StopResult = { param($n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 45; Lines = @("${n}: left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question") } }
            $out = . { $script:Sd4 = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 20; NoAddressProbe = $true }) -OldIdentity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }) } 6>&1 | ForEach-Object { "$_" }
            $script:Sd4.Ok | Should -BeFalse
            $setq = @($script:Log | Where-Object { $_ -like "setq $($script:OldBase) *" })
            $setq | Should -Be @("setq $($script:OldBase) true", "setq $($script:OldBase) false") -Because 'the drain quiesced it, the declined shutdown puts it back'
            (($out -join ' ') -replace '\s+', ' ') | Should -Match 'old1\.example\.test: quiesceMode set back to false \(the appliance serves again\)'
            $script:Q[$script:OldBase] | Should -BeFalse
        }
    }
    Context 'the guard right before the child' {
        It 'lets a free name pass, and stops a launch under a name a VM holds: nothing is launched and the old VM is put back' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $ctx = New-RCtx $run @{ RenameOld = $true }
            $null = . { Invoke-UagInPlaceRename -Plan $plan -Context $ctx; Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>&1
            $script:VmById['vm-1'].State | Should -Be 'POWERED_OFF'
            $g = Test-UagInPlaceLaunchGuard -Plan $plan -Context $ctx -State (Get-UagState -RunDir $run -Name 'UAG1')
            $g.Ok | Should -BeTrue; ($g.Lines -join "`n") | Should -Match "no VM named 'UAG1' in vCenter vcenter\.example\.test: the name is free"
            # A VM this run was not told to replace appears under the INI's name.
            $script:VmById['vm-8'] = @{ Name = 'UAG1'; State = 'POWERED_ON' }
            $null = . { $script:G = Invoke-UagInPlaceLaunchGuard -Plan $plan -Context $ctx } 6>&1
            $script:G.Ok | Should -BeFalse
            (StepsOf $script:G.Rows) | Should -Be @('guard:failed', 'restore:partial')
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON' -Because 'the old VM is put back whatever the other VM does'
            $script:VmById['vm-1'].Name | Should -Be 'UAG1-old' -Because 'its own name is taken, so it keeps the suffix'
            $script:VmById['vm-8'].State | Should -Be 'POWERED_ON' -Because 'the guard reads only'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.state | Should -Be 'failed'
            $st.steps.guard.detail | Should -Match "^not launched: a VM named 'UAG1' exists in vCenter vcenter\.example\.test \(vm-8 POWERED_ON\); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it\. It is not a VM this run made or was told to replace"
            $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty -Because 'with a deploy step the next resume would take the VM for a leftover of this run'
            $st.PSObject.Properties['leftoverVm'] | Should -BeNullOrEmpty -Because 'nothing was launched, so nothing is a leftover'
            Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
        }
        It 'runs for a row without -RenameOld too: the old VM under the INI name stops the row, and the old VM is powered on again' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'x' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = '' } }
            $null = . { $script:G2 = Invoke-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{}) } 6>&1
            $script:G2.Ok | Should -BeFalse
            (Get-UagState -RunDir $run -Name 'UAG1').steps.guard.detail | Should -Match 'It is the VM of the appliance being replaced: its name was not freed\. Give the replacement another name in the INI, or pass -RenameOld \(the old VM is renamed and kept\) or -AllowOverwrite \(ovftool deletes it\)'
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
        }
        It 'lets pass the VM the pre-flight named, every VM with -AllowOverwrite, and fails closed when the name cannot be looked up' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' }; 'vm-10' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-10') -Force
            (Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{}) -State $st).Ok | Should -BeTrue
            $plan.OverwriteVmIds = @('vm-99')
            (Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{}) -State $st).Ok | Should -BeFalse
            (Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{ AllowOverwrite = $true }) -State $st).Ok | Should -BeTrue
            $closed = Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{ VcCred = $null }) -State $st
            $closed.Ok | Should -BeFalse
            $closed.Detail | Should -Match "could not be looked up in vCenter before the launch \(no vCenter credential in this run\)"
            function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) throw 'HTTP 503: vCenter is busy' }
            $busy = Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{}) -State $st
            $busy.Ok | Should -BeFalse; $busy.Detail | Should -Match "^not launched: the name 'UAG1' could not be looked up in vCenter before the launch \(HTTP 503.*a VM holding it would be deleted by ovftool --overwrite$"
            (Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-RCtx $run @{ AllowOverwrite = $true }) -State $st).Ok | Should -BeFalse -Because 'without the lookup nothing says what the launch would delete, whatever the switches'
        }
    }
    Context 'the restore' {
        It 'after a guard stop with the name free again: the old VM is powered on and renamed back' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'x' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old' } }
            $null = . { $script:R = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1
            (StepsOf $script:R) | Should -Be @('restore:ok')
            $script:VmById['vm-1'].Name | Should -Be 'UAG1'; $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
            @($script:RLog | Where-Object { $_ -match '^(start|rename)' }) | Should -Be @('start vm-1', 'rename vm-1 -> UAG1') -Because 'powered on first, then renamed back'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.restore.detail | Should -Be "'UAG1' powered on again and renamed back from 'UAG1-old' (the replacement is absent); -Resume renames it, shuts it down again and deploys"
            $st.oldVm.renamedTo | Should -Be ''
        }
        It 'after a failed child whose half-made VM holds the name: the old VM serves again under its suffixed name, action needed, the leftover recorded' {
            $plan = New-RPlan 'UAG1'
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' }; 'vm-10' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old' } }
            $null = . { $script:R = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1
            (StepsOf $script:R) | Should -Be @('restore:partial')
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'; $script:VmById['vm-1'].Name | Should -Be 'UAG1-old'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.restore.detail | Should -Match "the old VM \(vm-1\) is powered on again and serves, but keeps its suffixed name 'UAG1-old': a VM named 'UAG1' \(vm-10 POWERED_OFF\) holds the original name \(the rename back looks at the whole vCenter: when this VM sits in another folder, the rename back can be done by hand in vCenter\)\. Its own name is 'UAG1'\. -Resume goes on from here and replaces the VM under 'UAG1' through ovftool --overwrite"
            $st.leftoverVm.id | Should -Be 'vm-10'; $st.oldVm.renamedTo | Should -Be 'UAG1-old'
            Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
            (Get-UagStartupNotice -Plans @($plan) -RunDir $run) | Should -BeNullOrEmpty
        }
        It 'when the replacement runs: nothing is powered or renamed, and the detail gives the rollback with both names' {
            $plan = New-RPlan 'UAG1'
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' }; 'vm-10' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'verification failed' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old' } }
            $null = . { $script:R2 = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) } 6>&1
            (StepsOf $script:R2) | Should -Be @('restore:skipped')
            (Get-UagState -RunDir $run -Name 'UAG1').steps.restore.detail | Should -Match "both VMs exist: 'UAG1' is powered on \(its verification failed\) and the old VM 'UAG1-old' \(renamed from 'UAG1'\) is powered off\. To roll back: power 'UAG1' off, rename it or delete it, rename 'UAG1-old' back to 'UAG1' and power it on, in vCenter"
            @($script:RLog | Where-Object { $_ -like 'start*' -or $_ -like 'rename*' }).Count | Should -Be 0
        }
    }
    Context 'what the operator reads' {
        It 'the checklist and the startup notice name the renamed VM, with the rollback of a rename' {
            $plan = New-RPlan 'UAG1'
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' }; 'vm-10' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'done' -Step 'cutover' -Result 'ok' -Detail 'x' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old' } }
            ((Get-UagStartupNotice -Plans @($plan) -RunDir $run) -join "`n") | Should -Match '\| UAG1-old\s+\| UAG1\s+\|'
            $l = Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'old1.example.test' -InPlace -OldVmName 'UAG1-old' -RenamedFrom 'UAG1'
            ($l -join "`n") | Should -Match "1\. The old VM is powered off in vCenter with its disks under the name 'UAG1-old' \(renamed from 'UAG1' by -RenameOld\): it is the rollback \(power the new UAG1 off, rename it or delete it, rename 'UAG1-old' back to 'UAG1', power it on\)"
            ($l -join "`n") | Should -Match "5\. Automatic startup in vCenter: remove 'UAG1-old' from the host's VM startup list and add UAG1"
            Get-UagInPlaceRollbackText | Should -Be 'The rollback: power the new VM off, then the old one on.'
            Get-UagInPlaceRollbackText -RenameOld | Should -Be 'The rollback: power the new VM off, rename it or delete it, rename the old VM back to its own name, power it on.'
        }
        It 'the plan lines name the rename, the hard power-off behavior and the rollback only when asked' {
            $s0 = Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false
            ((@($s0.Steps | ForEach-Object { "$($_.Name) $($_.Remark)" }) + @($s0.Never)) -join "`n") | Should -Not -Match 'rename'
            $s = Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -RenameOld $true -OldVmSuffix '-old'
            @($s.Steps | Select-Object -First 3 | ForEach-Object { "$($_.Name)|$($_.Remark)" }) | Should -Be @('export|old, each row', 'rename|the old VM to <its name>-old, through vCenter', 'shutdown|old, through vCenter, only when the console is free for its replacement')
            $s.Never[0] | Should -Be 'a VM deleted'
            # 0.11.7: the guard judges the name in the VM folder the replacement goes to.
            $s.Never[-1] | Should -Be 'a child launched while a VM the pre-flight did not name holds the name of its replacement in the VM folder it goes to'
            # The pre-flight named a VM for ovftool --overwrite (the leftover of an earlier attempt, or -AllowOverwrite): the never list promises no more than the guard keeps.
            $so = Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -RenameOld $true -OldVmSuffix '-old' -Overwrite $true
            $so.Never[0] | Should -Be 'a VM deleted, but for each VM the pre-flight above names as replaced by ovftool --overwrite (a VM of the name in another VM folder is left alone: read from the stock script and the OVF Tool options, not yet proven in the lab)'
            @($so.Never) | Should -Not -Contain 'a VM deleted'
            @((Get-UagCycleStepPlan -InPlace $false -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -Overwrite $true).Never) | Should -Be @('the old VM powered off or deleted', 'the old appliance quiesced before the new one answers 200') -Because 'side by side nothing is shut down'
            $plans = @(New-RPlan 'UAG1'); $blocks = @(Get-UagCycleBlocks -Plans $plans)
            $b0 = Test-UagCycleBlockPlan -Blocks $blocks -Total 1 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $false
            foreach ($mode in @(@{ H = 'ask'; T = 'is followed by a question in this console before any hard power-off \(the whole word yes allows it\)' },
                                @{ H = 'force'; T = '-ForcePowerOff: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a hard power-off without a question' },
                                @{ H = 'decline'; T = 'no console to ask at: a guest shutdown refused[\s\S]*-ForcePowerOff allows the hard power-off' },
                                @{ H = 'noguide'; T = '^-NoGuide: no question is asked, so a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off' })) {
                $b = Test-UagCycleBlockPlan -Blocks $blocks -Total 1 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $false -HardStop $mode.H
                (@($b.Notes).Count - @($b0.Notes).Count) | Should -Be 1 -Because $mode.H
                (@($b.Notes | Where-Object { $_ -notin @($b0.Notes) }) -join "`n") | Should -Match $mode.T
            }
            $br = Test-UagCycleBlockPlan -Blocks $blocks -Total 1 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $false -HardStop decline -RenameOld $true
            (@($br.Notes).Count - @($b0.Notes).Count) | Should -Be 2
            ($br.Notes -join "`n") | Should -Match '-RenameOld: each old VM is renamed to <its name>-old[\s\S]*The rollback: power the new VM off, rename it or delete it, rename the old VM back to its own name, power it on\.'
            (Test-UagCycleBlockPlan -Blocks $blocks -Total 1 -Limit 1 -Windows $false -InPlace $false -HardStop 'noguide' -RenameOld $true).Notes | Should -Be @($((Test-UagCycleBlockPlan -Blocks $blocks -Total 1 -Limit 1 -Windows $false -InPlace $false).Notes)) -Because 'side by side nothing is shut down and nothing renamed'
        }
    }
    Context 'the row: export, rename, shutdown, guard, child' {
        BeforeAll {
            function Invoke-UagExportRow { param($Row, [hashtable]$Context) return [pscustomobject]@{ Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port; Status = 'OK'; IniStatus = 'OK'; Files = @(); Detail = 'stub export'; Identity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.10'; Ip1 = '198.51.100.10' }; DurationSec = 0.1; Lines = @() } }
            function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = 'https://x'; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
            function Get-UagStats { param([string]$Token) return [pscustomobject]@{ uagVersion = '26.06.1' } }
            function Close-UagAuth { param($Auth) }
            function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild) $script:RLog.Add("deployrow skipChild=$SkipChild"); $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'stub child failed'; return @((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail 'stub')) }
            function New-RowCtx([string]$Run, [hashtable]$Over) { return (New-RCtx $Run (@{ NewCredential = $null; Stamp = '20261117-120000'; BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false } + $Over)) }
        }
        It 'runs the steps in this order; a failed child powers the old VM on again and renames it back' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1'
            $run = Join-Path $script:Work 'rrow1'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = . { $script:Rows = @(Invoke-UagCycleRow -Plan $plan -Context (New-RowCtx $run @{ RenameOld = $true }) -Resuming $false) } 6>&1
            (StepsOf $script:Rows) | Should -Be @('export:ok', 'rename:ok', 'shutdown:ok', 'deploy:failed', 'restore:ok')
            @($script:RLog | Where-Object { $_ -match '^(rename|stop|deployrow|start)' }) | Should -Be @('rename vm-1 -> UAG1-old', 'stop vm-1 force=False', 'deployrow skipChild=False', 'start vm-1', 'rename vm-1 -> UAG1')
            $guardAt = [array]::LastIndexOf(@($script:RLog), 'find UAG1', [array]::IndexOf(@($script:RLog), 'deployrow skipChild=False'))
            $guardAt | Should -BeGreaterThan ([array]::IndexOf(@($script:RLog), 'stop vm-1 force=False')) -Because 'the guard looks the INI name up after the shutdown, right before the child'
            $script:VmById['vm-1'].Name | Should -Be 'UAG1'; $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
        }
        It 'a rename which fails ends the row before the shutdown; a guard which refuses ends it before the child' {
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }; $script:RenameOk = $false
            $plan = New-RPlan 'UAG1'
            $run = Join-Path $script:Work 'rrow2'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = . { $script:Rows = @(Invoke-UagCycleRow -Plan $plan -Context (New-RowCtx $run @{ RenameOld = $true }) -Resuming $false) } 6>&1
            (StepsOf $script:Rows) | Should -Be @('export:ok', 'rename:failed')
            @($script:RLog | Where-Object { $_ -match '^(stop|deployrow)' }).Count | Should -Be 0
            # The guard, without a rename: a VM under the INI's name which is not the old VM.
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-8' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
            $plan2 = New-RPlan 'UAG1-OLDVM'
            $run2 = Join-Path $script:Work 'rrow3'; $null = New-Item -ItemType Directory -Path (Join-Path $run2 'state') -Force
            $ctx2 = New-RowCtx $run2 @{}
            $null = . { $script:Rows2 = @(Invoke-UagCycleRow -Plan $plan2 -Context $ctx2 -Resuming $false -Stage Export) + @(Invoke-UagCycleRow -Plan $plan2 -Context $ctx2 -Resuming $false -Stage Shutdown) } 6>&1
            # 0.11.6: a VM in the way before the shutdown stops the row there, and nothing is shut down.
            (StepsOf $script:Rows2) | Should -Be @('export:ok', 'shutdown:skipped', 'guard:failed')
            @($script:RLog | Where-Object { $_ -like 'deployrow*' -or $_ -like 'stop*' -or $_ -like 'start*' }).Count | Should -Be 0
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
            $script:VmById['vm-8'].State | Should -Be 'POWERED_OFF' -Because 'the VM in the way is never touched'
            # A VM which takes the name after the shutdown is met by the guard right before the child: the old VM is powered on again.
            Reset-Vc @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
            $script:StopResult = { param($n) $script:VmById['vm-1'].State = 'POWERED_OFF'; $script:VmById['vm-8'] = @{ Name = 'UAG1'; State = 'POWERED_OFF' }; [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${n}: powered off after 12 s") } }
            $plan3 = New-RPlan 'UAG1-OLDVM'
            $run3 = Join-Path $script:Work 'rrow3b'; $null = New-Item -ItemType Directory -Path (Join-Path $run3 'state') -Force
            $ctx3 = New-RowCtx $run3 @{}
            $null = . { $script:Rows3 = @(Invoke-UagCycleRow -Plan $plan3 -Context $ctx3 -Resuming $false -Stage Export) + @(Invoke-UagCycleRow -Plan $plan3 -Context $ctx3 -Resuming $false -Stage Shutdown) } 6>&1
            (StepsOf $script:Rows3) | Should -Be @('export:ok', 'shutdown:ok', 'guard:failed', 'restore:ok')
            @($script:RLog | Where-Object { $_ -like 'deployrow*' }).Count | Should -Be 0
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
            $script:VmById['vm-8'].State | Should -Be 'POWERED_OFF' -Because 'the VM in the way is never touched'
        }
    }
}

Describe 'Restore-UagDrainQuiesce: a drained old appliance back in service after a restore (0.10.1)' {
    BeforeEach {
        $script:Rq = [System.Collections.Generic.List[string]]::new()
        $script:Probe = [System.Collections.Generic.Queue[string]]::new()
        $script:LoginFail = ''
        function Invoke-UagBetweenPolls { $script:Rq.Add('poll') }
        function Start-Sleep { param([int]$Seconds) $script:Rq.Add("sleep $Seconds") }
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, $Headers, $Body, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $script:Rq.Add("$Method $Uri")
            $next = if ($script:Probe.Count -gt 0) { $script:Probe.Dequeue() } else { '401' }
            if ($next -eq 'refused') { throw 'GET failed: Connection refused' }
            if ($next -eq '401') { throw "HTTP 401: GET $Uri failed." }
            if ($next -eq 'redirect') { throw "REDIRECT: GET $Uri answered 302" }
            return [pscustomobject]@{ StatusCode = 200; Content = '<accessPointStatusAndStats/>' }
        }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri)
            $script:Rq.Add('login')
            if ($script:LoginFail) { $f = $script:LoginFail; throw $f }
            return [pscustomobject]@{ BaseUri = "https://$($Row.Fqdn):$($Row.Port)" } }
        function Close-UagAuth { param($Auth) }
        function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $script:Rq.Add("setq $($Enable.ToString().ToLower())") }
        $script:DRow = [pscustomobject]@{ Fqdn = 'old1.example.test'; Port = 9443; Name = 'UAG1'; AuthMode = 'JWT' }
    }
    It 'waits while the appliance boots, then logs in once and sets quiesceMode back to false' {
        $script:Probe.Enqueue('refused'); $script:Probe.Enqueue('refused'); $script:Probe.Enqueue('401')
        $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{ SkipCertificateCheck = $true } -TimeoutMinutes 5 -PollSeconds 15
        $r.Ok | Should -BeTrue
        @($script:Rq | Where-Object { $_ -eq 'login' }).Count | Should -Be 1
        @($script:Rq | Where-Object { $_ -eq 'poll' }).Count | Should -Be 3 -Because 'every round calls the between-polls hook'
        $script:Rq[-1] | Should -Be 'setq false'
        @($script:Rq | Where-Object { $_ -like 'GET *' })[0] | Should -Be 'GET https://old1.example.test:9443/rest/v1/monitor/stats'
    }
    It 'takes a redirect to the SAML login as an admin service up' {
        $script:Probe.Enqueue('redirect')
        (Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 5).Ok | Should -BeTrue
    }
    It 'never sends a refused login a second time' {
        $script:LoginFail = 'HTTP 401: POST https://old1.example.test:9443/rest/v1/jwt/login failed.'
        $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 5
        $r.Ok | Should -BeFalse
        $r.Why | Should -Match '^HTTP 401'
        @($script:Rq | Where-Object { $_ -eq 'login' }).Count | Should -Be 1
        @($script:Rq | Where-Object { $_ -like 'setq*' }).Count | Should -Be 0
    }
    It 'retries a login answered with a 5xx while the services start' {
        $script:LoginFail = 'HTTP 503: POST https://old1.example.test:9443/rest/v1/jwt/login failed.'
        $script:Rq2 = 0
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri)
            $script:Rq.Add('login'); $script:Rq2++
            if ($script:Rq2 -lt 3) { throw $script:LoginFail }
            return [pscustomobject]@{ BaseUri = 'x' } }
        (Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 5).Ok | Should -BeTrue
        @($script:Rq | Where-Object { $_ -eq 'login' }).Count | Should -Be 3
    }
    It 'gives up after the window with the reason' {
        for ($i = 0; $i -lt 500; $i++) { $script:Probe.Enqueue('refused') }
        function Get-Date { param([string]$Format) if ($Format) { return 'x' } ; $script:Clock = if ($null -eq $script:Clock) { [datetime]'2026-11-18T10:00:00' } else { $script:Clock.AddSeconds(30) }; return $script:Clock }
        $script:Clock = $null
        $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 1
        $r.Ok | Should -BeFalse
        $r.Why | Should -Match 'the admin API did not answer \(GET failed: Connection refused\); waited 1 min'
        @($script:Rq | Where-Object { $_ -eq 'login' }).Count | Should -Be 0
    }
    It 'waits -BootTimeoutMinutes of the run, 10 minutes without one' {
        Get-UagDrainRestoreMinutes -Context @{ BootTimeoutMinutes = 20 } | Should -Be 20
        Get-UagDrainRestoreMinutes -Context @{} | Should -Be 10
    }
}

Describe 'Get-UagManifestIntelligence: the credentials files a run keeps for -Resume (0.10.1)' {
    It 'keeps the table given and adds each file answered at the credentials question, never twice for one name' {
        $ctx = @{ Answers = @{ Intelligence = @{ 'intel b' = @{ File = '/x/b.json'; Row = 'UAG2'; Name = 'Intel B' }; 'intel a' = @{ File = '/x/other.json'; Row = 'UAG1'; Name = 'Intel A' }; 'intel c' = @{ File = ''; Row = 'UAG3'; Name = 'Intel C' } } } }
        $t = Get-UagManifestIntelligence -Given ([ordered]@{ 'Intel A' = '/x/a.json' }) -Context $ctx
        $t['Intel A'] | Should -Be '/x/a.json' -Because 'the parameter wins over an answer for the same name'
        $t['Intel B'] | Should -Be '/x/b.json'
        $t.Contains('Intel C') | Should -BeFalse -Because 'a no at the question records no file'
        (Get-UagManifestIntelligence -Given $null -Context $null).Count | Should -Be 0
    }
}
