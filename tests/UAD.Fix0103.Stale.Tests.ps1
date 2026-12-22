# UAG-Automated-Deploy.ps1 0.10.3: the steps of an earlier replacement count
# for nothing. In place the deploy step of a row can be set back after its
# verification and its import (the replacement found off or gone, or the old
# VM powered on again by a restore); the resume then deploys a new VM. Before
# 0.10.3 the verification and the import recorded for the VM before it stayed
# ok, and the new VM went to the second verification and into service with no
# check and no import. The rule: a record of the steps verify, import, verify2
# and cutover older than the deploy step is not ok (Test-UagStepCurrent), the
# rule the record importPut follows since 0.10.1. Stubs stand in for vCenter,
# for the appliance and for the deployment package; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0103-stale-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
    # A state object as a state file gives it back (the times as ConvertFrom-Json reads them).
    function St([hashtable]$h) { return ([pscustomobject]$h | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
    $now = Get-Date
    $script:T0 = $now.AddMinutes(-50).ToString('o'); $script:T1 = $now.AddMinutes(-40).ToString('o'); $script:T2 = $now.AddMinutes(-30).ToString('o')
    $script:T3 = $now.AddMinutes(-20).ToString('o'); $script:T4 = $now.AddMinutes(-10).ToString('o'); $script:T5 = $now.AddMinutes(-5).ToString('o')
    function Ok([string]$At) { return @{ result = 'ok'; at = $At; detail = 'earlier'; files = @() } }
    function New-Row {
        return [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Test-UagStepCurrent: a record older than the deploy step belongs to the replacement before it' {
    It 'the four steps of the replacement are stale when the deploy step was written after them, and only on evidence' {
        # verify and import at T2, the deploy step written again at T4 (set back, or a child run again).
        $st = St @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); verify = (Ok $script:T2); import = (Ok $script:T2); verify2 = (Ok $script:T3); cutover = (Ok $script:T3); deploy = (Ok $script:T4) } }
        foreach ($s in 'verify', 'import', 'verify2', 'cutover') {
            (Test-UagStepCurrent -State $st -Step $s) | Should -BeFalse -Because "$s was recorded before the deploy step"
            (Test-UagStepOk -State $st -Step $s) | Should -BeFalse -Because "$s of an earlier replacement is not done"
        }
        # The steps before the child are older than the deploy step by nature.
        foreach ($s in 'export', 'shutdown', 'deploy') {
            (Test-UagStepCurrent -State $st -Step $s) | Should -BeTrue
            (Test-UagStepOk -State $st -Step $s) | Should -BeTrue
        }
    }
    It 'a record newer than the deploy step counts, as it always did' {
        $st = St @{ state = 'imported'; steps = @{ export = (Ok $script:T0); deploy = (Ok $script:T2); verify = (Ok $script:T3); import = (Ok $script:T4); verify2 = (Ok $script:T5) } }
        foreach ($s in 'verify', 'import', 'verify2') { (Test-UagStepOk -State $st -Step $s) | Should -BeTrue }
        # Written in the same instant as the deploy step: not older, so it counts.
        (Test-UagStepOk -State (St @{ steps = @{ deploy = (Ok $script:T2); verify = (Ok $script:T2) } }) -Step 'verify') | Should -BeTrue
    }
    It 'a row without a deploy step (Import and Verify), and a record without a readable time, are judged as before' {
        (Test-UagStepOk -State (St @{ state = 'imported'; steps = @{ import = (Ok $script:T2) } }) -Step 'import') | Should -BeTrue
        (Test-UagStepOk -State (St @{ state = 'verified'; steps = @{ verify = (Ok $script:T2) } }) -Step 'verify') | Should -BeTrue
        (Test-UagStepOk -State (St @{ steps = @{ deploy = (Ok $script:T4); verify = @{ result = 'ok' } } }) -Step 'verify') | Should -BeTrue
        (Test-UagStepOk -State (St @{ steps = @{ deploy = @{ result = 'ok' }; verify = (Ok $script:T2) } }) -Step 'verify') | Should -BeTrue
        (Test-UagStepOk -State (St @{ steps = @{ deploy = @{ result = 'ok'; at = 'no time' }; verify = (Ok $script:T2) } }) -Step 'verify') | Should -BeTrue
        (Test-UagStepCurrent -State $null -Step 'verify') | Should -BeTrue
        (Test-UagStepOk -State $null -Step 'verify') | Should -BeFalse
    }
    It 'instants are compared, not wall-clock times' {
        # 12:30 at +02:00 is 10:30 UTC, older than 11:00 UTC although the clock reads later.
        $st = St @{ steps = @{ deploy = @{ result = 'ok'; at = '2026-10-25T11:00:00.0000000+00:00' }; verify = @{ result = 'ok'; at = '2026-10-25T12:30:00.0000000+02:00' } } }
        (Test-UagStepOk -State $st -Step 'verify') | Should -BeFalse
    }
    It 'an import reviewed with differences counts only for the replacement the row holds now' {
        $before = St @{ state = 'failed'; steps = @{ deploy = (Ok $script:T4); verify = (Ok $script:T2); import = @{ result = 'differences'; at = $script:T3 } } }
        (Test-UagImportReviewed -State $before) | Should -BeFalse
        $after = St @{ state = 'importedWithDifferences'; steps = @{ deploy = (Ok $script:T2); verify = (Ok $script:T3); import = @{ result = 'differences'; at = $script:T4 } } }
        (Test-UagImportReviewed -State $after) | Should -BeTrue
    }
}

Describe 'The plan of a resume after the deploy step was set back' {
    It 'a row deployed again continues at its verification, not at the step after the records of the VM before it' {
        $steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); verify = (Ok $script:T2); import = (Ok $script:T2); verify2 = @{ result = 'failed'; at = $script:T3 }; deploy = (Ok $script:T4) }
        $s = Get-UagCycleRowStanding -State (St @{ state = 'deployed'; steps = $steps; oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }) -InPlace $true -ImportAfterDeploy $true
        $s.Next | Should -Be 'verify'
        $s.ImportLeft | Should -BeTrue
    }
}

Describe 'The chain of a row deployed again runs the verification and the import again' {
    BeforeAll {
        $script:Gone = $true
        $script:VerifyRuns = 0
        function Test-UagInPlaceFinishReady { param($Plan, [hashtable]$Context, $State)
            if ($script:Gone) { return [pscustomobject]@{ Ok = $false; Lookup = $true; Detail = 'the replacement is not in vCenter (stub)'; ReplacementOn = $false } }
            return [pscustomobject]@{ Ok = $true; Lookup = $true; Detail = '' } }
        function Invoke-UagInPlaceRestore { param($Plan, [hashtable]$Context, $State, [switch]$ChildRunning, [switch]$NotLaunched, [switch]$DeferDrainRestore) return @() }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild)
            $script:VerifyRuns++
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail 'stub'
            return @((Get-UagResultRow -Plan $Plan -Step 'verify' -Result 'failed' -Detail 'stub')) }
        function Run-Finish($Plan, [hashtable]$Ctx) {
            $all = @(. { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $true -Stage 'Finish' } 6>&1)
            return [pscustomobject]@{
                Rows = @($all | Where-Object { $_ -isnot [string] -and $_ -isnot [System.Management.Automation.InformationRecord] })
                Text = ((@($all | Where-Object { $_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { "$_" }) -join ' ') -replace '\s+', ' ')
            }
        }
    }
    It 'verify and import ok, the second verification failed, the replacement gone: the set-back, the redeploy, then the verification runs' {
        $row = New-Row
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out') -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row) -Parameters @{}
        foreach ($s in 'export', 'shutdown', 'deploy', 'verify', 'import') { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail 'earlier' -Files @(); Start-Sleep -Milliseconds 15 }
        $null = Write-UagState -RunDir $run -Row $row -State 'failed' -Step 'verify2' -Result 'failed' -Detail 'earlier'
        Start-Sleep -Milliseconds 15
        $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261119-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                  BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $true; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30
                  InPlace = $true; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true; VerifyPollSeconds = 1; ExpectRelease = ''; AllowAdminSamlChange = $false }

        # Before the set-back the records count: the row stands at its second verification.
        $st = Get-UagState -RunDir $run -Name $row.Name
        (Test-UagStepOk -State $st -Step 'verify') | Should -BeTrue
        (Test-UagStepOk -State $st -Step 'import') | Should -BeTrue

        # Resume 1: the replacement is gone. The deploy step is set back; nothing is verified.
        $script:Gone = $true; $script:VerifyRuns = 0
        $r1 = Run-Finish $plan $ctx
        $script:VerifyRuns | Should -Be 0
        @($r1.Rows | Where-Object { $_.Step -eq 'deploy' -and $_.Result -eq 'failed' }).Count | Should -Be 1
        $st = Get-UagState -RunDir $run -Name $row.Name
        [string]$st.steps.deploy.result | Should -Be 'failed'
        # The records are kept in the file, marked, and count for nothing from here on.
        [string]$st.steps.verify.result | Should -Be 'superseded'
        [string]$st.steps.import.result | Should -Be 'superseded'
        [string]$st.steps.verify.detail | Should -Match 'the deploy step was set back: the replacement was off or gone'
        (Test-UagStepOk -State $st -Step 'verify') | Should -BeFalse
        (Test-UagStepOk -State $st -Step 'import') | Should -BeFalse

        # Resume 2: the child ran again (its record, as Save-UagChildRecord writes it), then the chain.
        Start-Sleep -Milliseconds 15
        $null = Write-UagState -RunDir $run -Row $row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'deployed again'
        $script:Gone = $false; $script:VerifyRuns = 0
        $r2 = Run-Finish $plan $ctx
        $script:VerifyRuns | Should -Be 1 -Because 'the new VM was never verified'
        $r2.Text | Should -Not -Match 'deployed and verified earlier in this run'
        $r2.Text | Should -Not -Match 'import done earlier in this run'
        @($r2.Rows | Where-Object { $_.Result -eq 'skipped' -and $_.Step -in @('verify', 'import') }).Count | Should -Be 0
        @($r2.Rows | Where-Object { $_.Step -eq 'verify' }).Count | Should -Be 1
    }
}

Describe 'A verification failing with an exception says so once (seen live)' {
    BeforeAll {
        function Wait-UagAdminApi { param($BaseUri, $Credential, $Mode, $TimeoutMinutes, $PollSeconds, $TimeoutSec, [switch]$SkipCertificateCheck, [switch]$AdminSaml)
            return [pscustomobject]@{ Ok = $true; Seconds = 1; Last = 'admin service up (stub)'; Auth = $null; LocalAdminActive = $false } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) throw 'SAML authentication was not completed within 5 minutes. (stub)' }
        function Close-UagAuth { param($Auth) }
    }
    It 'the browser login nobody answered: one [FAILED] line, one failed row, the state failed' {
        $row = New-Row
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-once') -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row) -Parameters @{}
        $null = Write-UagState -RunDir $run -Row $row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'earlier'
        $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261119-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                  BootTimeoutMinutes = 1; BootPollSeconds = 1; VerifyPollSeconds = 1; ExpectRelease = '' }
        $all = @(. { Invoke-UagDeployRow -Plan $plan -Context $ctx -SkipChild $true } 6>&1 2>&1)
        $lines = @($all | Where-Object { $_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord] -or $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
        @($lines | Where-Object { $_ -match '\[FAILED\] verification of' }).Count | Should -Be 1
        $rows = @($all | Where-Object { $_ -isnot [string] -and $_ -isnot [System.Management.Automation.InformationRecord] -and $_ -isnot [System.Management.Automation.ErrorRecord] })
        @($rows | Where-Object { $_.Step -eq 'verify' -and $_.Result -eq 'failed' }).Count | Should -Be 1
        [string](Get-UagState -RunDir $run -Name $row.Name).state | Should -Be 'failed'
    }
}

Describe 'The results of a run name a record of the replacement before the last deploy step' {
    It 'the row of such a step reads superseded and says why; the steps before the child and the newer ones keep their result' {
        $row = New-Row
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-results') -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row) -Parameters @{}
        foreach ($s in 'export', 'shutdown', 'deploy', 'verify', 'import') { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail "the $s of the first VM" -Files @(); Start-Sleep -Milliseconds 15 }
        # The deploy step set back, then a child run again: its record is the newest.
        $null = Write-UagState -RunDir $run -Row $row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'deployed again'
        $rows = @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted (Get-Date).AddMinutes(1) -Previous @())
        $by = @{}; foreach ($r in $rows) { $by[[string]$r.Step] = $r }
        [string]$by['export'].Result | Should -Be 'ok'
        [string]$by['shutdown'].Result | Should -Be 'ok'
        [string]$by['deploy'].Result | Should -Be 'ok'
        [string]$by['verify'].Result | Should -Be 'superseded'
        [string]$by['import'].Result | Should -Be 'superseded'
        [string]$by['verify'].Detail | Should -Match '^recorded for the replacement before the last deploy step; not counted, the step runs again: the verify of the first VM$'
        # The verification of the new VM, recorded after its deploy step, is a plain row again.
        Start-Sleep -Milliseconds 15
        $null = Write-UagState -RunDir $run -Row $row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'the verify of the second VM'
        $again = @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted (Get-Date).AddMinutes(1) -Previous @() | Where-Object { $_.Step -eq 'verify' })
        [string]$again[0].Result | Should -Be 'ok'
        [string]$again[0].Detail | Should -Be 'the verify of the second VM'
    }
}
