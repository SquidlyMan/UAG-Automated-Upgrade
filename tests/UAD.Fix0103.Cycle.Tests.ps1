# UAG-Automated-Deploy.ps1 0.10.3: the flow of -Mode Cycle as an
# operator meets it. The browser
# sign-ins of a block right before its exports, no local admin prompt nobody
# needs, check 7 after an import saying why it is not run, a resume saying
# what is left (the table of the plan, the In place and Blocks tables, the
# counts of the confirmation), the two [resume] lines, and the wording. Unit tests of the pure functions first, then runs end
# to end on a console standing in for the keyboard and the browser. Stubs
# stand in for every web cmdlet, for the browser login and for the
# deployment package; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0103-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
    # What a writer printed, as lines; a text on one line, every whitespace run one blank.
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    # A state object as a state file gives it back (the times as ConvertFrom-Json reads them).
    function St([hashtable]$h) { return ([pscustomobject]$h | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
    $now = Get-Date
    $script:T0 = $now.AddMinutes(-40).ToString('o'); $script:T1 = $now.AddMinutes(-30).ToString('o'); $script:T2 = $now.AddMinutes(-20).ToString('o')
    $script:T3 = $now.AddMinutes(-10).ToString('o'); $script:T4 = $now.AddMinutes(-5).ToString('o')
    function Ok([string]$At) { return @{ result = 'ok'; at = $At; detail = 'earlier'; files = @() } }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Run([object[]]$Rows) { return (Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows $Rows -Parameters @{}) }
    # A plan as light as the block loop and the standing need it (no INI is read).
    function New-LightPlan([string]$Name, [hashtable]$RowOver = @{}) {
        $row = New-Row (@{ Name = $Name; Fqdn = "$($Name.ToLower())-adm.example.test" } + $RowOver)
        return [pscustomobject]@{ Name = $Name; VmName = "${Name}NEW"; Environment = 'Prod'; Fqdn = $row.Fqdn; Port = 9443; Row = $row; Prompts = @(); Label = "$Name.ini" }
    }
    # Writes the steps of a state object into the state file of a row of a run folder.
    function Set-RowState([string]$Run, $Row, [hashtable]$State) {
        $p = Get-UagStatePath -RunDir $Run -Name $Row.Name
        $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json -Depth 20
        foreach ($k in $State.Keys) { if ($s.PSObject.Properties[$k]) { $s.$k = $State[$k] } else { $s | Add-Member -NotePropertyName $k -NotePropertyValue $State[$k] } }
        [IO.File]::WriteAllText($p, ($s | ConvertTo-Json -Depth 20))
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-UagCycleRowStanding: where a resumed row stands and where it continues' {
    BeforeAll {
        # In place, with -ImportAfterDeploy: a run.
        function Standing($State, [hashtable]$Over = @{}) {
            $a = @{ State = $State; InPlace = $true; ImportAfterDeploy = $true; ManualCutover = $false; RenameOld = $false }
            foreach ($k in $Over.Keys) { $a[$k] = $Over[$k] }
            return (Get-UagCycleRowStanding @a)
        }
        function Texts($s) { return "$($s.SoFar) -> $($s.ContinuesAt)" }
        $script:OldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' }
    }
    It 'reads a row never started, an export failed and an export done' {
        (Texts (Standing $null)) | Should -Be 'not started -> export'
        (Texts (Standing (St @{ state = 'pending'; steps = @{} }))) | Should -Be 'not started -> export'
        (Texts (Standing (St @{ state = 'pending'; steps = @{ cycle = @{ result = 'pending'; at = $script:T1 } } }))) | Should -Be 'not started -> export' -Because 'a row of a block after a stop was never started'
        (Texts (Standing (St @{ state = 'failed'; steps = @{ export = @{ result = 'failed'; at = $script:T1 } } }))) | Should -Be 'export failed -> export'
        $x = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } })
        (Texts $x) | Should -Be 'exported -> shutdown'
        $x.Next | Should -Be 'shutdown'; $x.Now | Should -Be 'old VM on, no replacement'
        $x.CreateLeft | Should -BeTrue; $x.ShutdownLeft | Should -BeTrue; $x.ImportLeft | Should -BeTrue; $x.FinishLeft | Should -BeTrue; $x.Done | Should -BeFalse
        (Texts (Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) @{ RenameOld = $true })) | Should -Be 'exported -> rename and shutdown'
        (Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) @{ RenameOld = $true }).RenameLeft | Should -BeTrue
    }
    It 'reads the steps between the export and the child: the rename, the shutdown, the guard' {
        $renamed = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1); rename = (Ok $script:T2) }; oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = 'UAG5-old' } }) @{ RenameOld = $true }
        (Texts $renamed) | Should -Be 'exported, old VM renamed -> rename and shutdown'
        $renamed.RenameLeft | Should -BeFalse -Because 'the old VM carries the suffixed name already'
        (Texts (Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); rename = @{ result = 'failed'; at = $script:T2 } } }) @{ RenameOld = $true })) | Should -Be 'exported, rename failed -> rename and shutdown'
        # The run stopped between the power-off and the launch write: the old VM is off, nothing is deployed.
        $off = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2) }; oldVm = $script:OldVm })
        (Texts $off) | Should -Be 'old VM off, nothing deployed -> deploy (the old VM is off)'
        $off.CreateLeft | Should -BeTrue; $off.ShutdownLeft | Should -BeFalse -Because 'an old VM off is not shut down again'
        $off.Now | Should -Be 'old VM off, no replacement'
        # A declined hard power-off: the old appliance serves, the row failed at its shutdown.
        (Texts (Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = @{ result = 'failed'; at = $script:T2 } } }))) | Should -Be 'shutdown failed, old VM on -> shutdown'
        # The same with a restore left partial (a guest shutdown accepted may still complete): the operator checks.
        $partial = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = @{ result = 'failed'; at = $script:T2 }; restore = @{ result = 'partial'; at = $script:T3 } } })
        (Texts $partial) | Should -Be 'shutdown failed, old VM to check in vCenter -> shutdown'
        $partial.Outcome | Should -Be 'actionNeeded'; $partial.ShutdownLeft | Should -BeTrue
        # A launch stop of the block (a sibling's child timed out): not shut down, not launched.
        $put = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1); shutdown = @{ result = 'skipped'; at = $script:T2 }; cycle = @{ result = 'pending'; at = $script:T3 } } })
        (Texts $put) | Should -Be 'exported, shutdown put off -> shutdown'; $put.Outcome | Should -Be 'notAttempted'
        # The guard stopped the launch and the old VM was powered on again.
        $guard = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); guard = @{ result = 'failed'; at = $script:T3 }; restore = (Ok $script:T4) }; oldVm = $script:OldVm })
        (Texts $guard) | Should -Be 'launch stopped by the guard, old VM powered on again -> shutdown'
        $guard.ShutdownLeft | Should -BeTrue; $guard.Outcome | Should -Be 'failed'
    }
    It 'reads the child of an interrupted run in its three forms, and a child timed out' {
        $running = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'running'; at = $script:T3 } }; child = @{ pid = 4120; timedOut = $false }; oldVm = $script:OldVm })
        (Texts $running) | Should -Be 'old VM off, replacement deploying -> the judgment of its child, then the verification'
        $running.Next | Should -Be 'judge'; $running.Judge | Should -BeTrue; $running.Now | Should -Be 'old VM off, replacement deploying'
        $running.CreateLeft | Should -BeFalse -Because 'the child ran, or runs: this resume uploads nothing for the row'
        $running.ShutdownLeft | Should -BeFalse; $running.ImportLeft | Should -BeTrue; $running.FinishLeft | Should -BeTrue
        $timed = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = @{ result = 'skipped'; at = $script:T4 } }; child = @{ pid = 4120; timedOut = $true }; oldVm = $script:OldVm })
        (Texts $timed) | Should -Be 'old VM off, replacement deploying (its child timed out) -> the judgment of its child, then the verification'
        # Form 3 is seen by the caller only: a transcript newer than the deploy step.
        $st = St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = (Ok $script:T4) }; oldVm = $script:OldVm }
        (Standing $st).Next | Should -Be 'shutdown'
        (Standing $st @{ ChildEvidence = 3 }).Next | Should -Be 'judge'
        # Side by side the old appliance serves on.
        (Texts (Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T3 } }; child = @{ pid = 0; timedOut = $false } }) @{ InPlace = $false })) | Should -Be 'exported, replacement deploying -> the judgment of its child, then the verification'
    }
    It 'reads a failed deploy with each restore: powered on again, left off, left for the operator, nothing shut down' {
        $restored = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = (Ok $script:T4) }; oldVm = $script:OldVm })
        (Texts $restored) | Should -Be 'deploy failed, old VM powered on again -> shutdown'
        $restored.CreateLeft | Should -BeTrue; $restored.ShutdownLeft | Should -BeTrue; $restored.Outcome | Should -Be 'failed'
        $restored.Now | Should -Be 'old VM powered on again, no replacement'
        $left = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = (Ok $script:T4) }; oldVm = $script:OldVm; leftoverVm = @{ id = 'vm-55'; name = 'UAG5NEW'; powerState = 'POWERED_OFF' } })
        $left.Replacement | Should -Be 'left over'; $left.Now | Should -Be 'old VM powered on again, a VM left by the failed deploy'
        $off = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = @{ result = 'failed'; at = $script:T4 } }; oldVm = $script:OldVm })
        (Texts $off) | Should -Be 'deploy failed, old VM off (action needed) -> deploy (the old VM is off)'
        $off.ShutdownLeft | Should -BeFalse; $off.Outcome | Should -Be 'actionNeeded'
        $check = Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); shutdown = (Ok $script:T2); deploy = @{ result = 'failed'; at = $script:T3 }; restore = @{ result = 'partial'; at = $script:T4 } }; oldVm = $script:OldVm })
        (Texts $check) | Should -Be 'deploy failed, old VM to check in vCenter -> shutdown'
        # Refused before any shutdown (the admin SAML question of the import, asked right after the export).
        (Texts (Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); deploy = @{ result = 'failed'; at = $script:T2 } } }))) | Should -Be 'deploy failed, old VM on -> shutdown'
        # A restore of an earlier attempt does not outlive a later shutdown step.
        $again = Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T0); deploy = @{ result = 'failed'; at = $script:T1 }; restore = (Ok $script:T2); shutdown = (Ok $script:T3) }; oldVm = $script:OldVm })
        $again.OldVm | Should -Be 'off' -Because 'the shutdown of the later attempt is newer than the restore'
        (Texts $again) | Should -Be 'old VM off, nothing deployed -> deploy (the old VM is off)'
        # Side by side nothing is shut down: the resume deploys again.
        (Texts (Standing (St @{ state = 'failed'; steps = @{ export = (Ok $script:T1); deploy = @{ result = 'failed'; at = $script:T2 } } }) @{ InPlace = $false })) | Should -Be 'deploy failed -> deploy'
        (Texts (Standing (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) @{ InPlace = $false })) | Should -Be 'exported -> deploy'
    }
    It 'reads the chain after the child at its first step not ok' {
        $base = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) }
        $deployed = Standing (St @{ state = 'deployed'; steps = $base; oldVm = $script:OldVm })
        (Texts $deployed) | Should -Be 'deployed, not verified -> verification'
        $deployed.Next | Should -Be 'verify'; $deployed.Deployed | Should -BeTrue; $deployed.CreateLeft | Should -BeFalse; $deployed.ShutdownLeft | Should -BeFalse
        $deployed.Now | Should -Be 'old VM off, replacement deployed'
        # Its verification failed with both VMs left for the operator (the replacement on, the old VM off).
        $both = Standing (St @{ state = 'failed'; steps = ($base + @{ verify = @{ result = 'failed'; at = $script:T3 }; restore = @{ result = 'skipped'; at = $script:T4 } }); oldVm = $script:OldVm })
        (Texts $both) | Should -Be 'deployed, verification failed (action needed) -> the check of both VMs in vCenter, then verification'
        $both.Now | Should -Be 'old VM to check in vCenter, replacement deployed'
        $verified = Standing (St @{ state = 'verified'; steps = ($base + @{ verify = (Ok $script:T3) }); oldVm = $script:OldVm })
        (Texts $verified) | Should -Be 'verified, import pending -> import'; $verified.ImportLeft | Should -BeTrue
        (Texts (Standing (St @{ state = 'verified'; steps = ($base + @{ verify = (Ok $script:T3) }) }) @{ ImportAfterDeploy = $false })) | Should -Be 'verified, second verification pending -> second verification'
        (Texts (Standing (St @{ state = 'failed'; steps = ($base + @{ verify = (Ok $script:T3); import = @{ result = 'failed'; at = $script:T4 } }) }))) | Should -Be 'verified, import failed -> import'
        # An accepted PUT newer than the deploy step is not sent again.
        $put = Standing (St @{ state = 'failed'; steps = ($base + @{ verify = (Ok $script:T3); import = @{ result = 'failed'; at = $script:T4 } }); importPut = @{ at = $script:T4; status = 200 } })
        (Texts $put) | Should -Be 'verified, import failed -> import (the settle poll and the read-back; no second PUT)'
        $notSettled = Standing (St @{ state = 'importedWithDifferences'; steps = ($base + @{ verify = (Ok $script:T3); import = @{ result = 'notSettled'; at = $script:T4 } }); importPut = @{ at = $script:T4; status = 200 } })
        (Texts $notSettled) | Should -Be 'imported, not settled -> import (the settle poll and the read-back; no second PUT)'; $notSettled.Outcome | Should -Be 'review'
        # A row stopped for review: the resume is the go-ahead, the import is not sent again.
        $review = Standing (St @{ state = 'importedWithDifferences'; steps = ($base + @{ verify = (Ok $script:T3); import = @{ result = 'differences'; at = $script:T4 } }) })
        (Texts $review) | Should -Be 'imported with differences (reviewed), second verification pending -> second verification'
        $review.Outcome | Should -Be 'review'; $review.ImportLeft | Should -BeFalse
        (Texts (Standing (St @{ state = 'failed'; steps = ($base + @{ verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = @{ result = 'failed'; at = $script:T4 } }) }))) | Should -Be 'imported, second verification failed -> second verification'
        $twice = Standing (St @{ state = 'imported'; steps = ($base + @{ verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = (Ok $script:T4) }) })
        (Texts $twice) | Should -Be 'verified twice, not in service -> into service'; $twice.Next | Should -Be 'cutover'; $twice.ImportLeft | Should -BeFalse; $twice.FinishLeft | Should -BeTrue
        (Texts (Standing (St @{ state = 'failed'; steps = ($base + @{ verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = (Ok $script:T3); cutover = @{ result = 'failed'; at = $script:T4 } }) }))) | Should -Be 'verified twice, into service failed -> into service'
        $sideBase = @{ export = (Ok $script:T0); deploy = (Ok $script:T2); verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = (Ok $script:T4) }
        (Texts (Standing (St @{ state = 'imported'; steps = $sideBase }) @{ InPlace = $false })) | Should -Be 'verified twice, cut-over pending -> cut-over'
        (Texts (Standing (St @{ state = 'imported'; steps = $sideBase }) @{ InPlace = $false; ManualCutover = $true })) | Should -Be 'verified twice, cut-over pending -> cut-over (left to the operator)'
        (Texts (Standing (St @{ state = 'failed'; steps = ($sideBase + @{ cutover = @{ result = 'failed'; at = $script:T4 } }) }) @{ InPlace = $false })) | Should -Be 'verified twice, cut-over failed -> cut-over'
    }
    It 'reads a row done: nothing is left for it' {
        $done = Standing (St @{ state = 'done'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2); verify = (Ok $script:T3); cutover = (Ok $script:T4) }; oldVm = $script:OldVm })
        (Texts $done) | Should -Be 'in service -> nothing left'
        $done.Next | Should -Be 'none'; $done.Done | Should -BeTrue; $done.Now | Should -Be 'old VM off, replacement in service'
        foreach ($f in 'CreateLeft', 'ShutdownLeft', 'RenameLeft', 'ImportLeft', 'FinishLeft') { $done.$f | Should -BeFalse -Because $f }
        (Texts (Standing (St @{ state = 'done'; steps = @{} }) @{ InPlace = $false })) | Should -Be 'cut over -> nothing left'
        (Texts (Standing (St @{ state = 'done'; steps = @{} }) @{ InPlace = $false; ManualCutover = $true })) | Should -Be 'verified, the cut-over handed over -> nothing left'
    }
}

Describe 'The plan of a resume and the loop cannot disagree: the done-tests are one function' {
    It 'Test-UagStepOk is the done-test of a step, and the row function, the block loop and the standing read it' {
        Test-UagStepOk -State $null -Step 'export' | Should -BeFalse
        Test-UagStepOk -State (St @{ state = 'pending'; steps = @{} }) -Step 'export' | Should -BeFalse
        Test-UagStepOk -State (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) -Step 'export' | Should -BeTrue
        foreach ($r in 'failed', 'running', 'skipped', 'pending', 'differences') { Test-UagStepOk -State (St @{ state = 'x'; steps = @{ deploy = @{ result = $r; at = $script:T1 } } }) -Step 'deploy' | Should -BeFalse -Because "$r is not ok" }
        (Get-Command Invoke-UagCycleRow).Definition | Should -Match '\$isDone = \{ param\(\[string\]\$step\) return \(Test-UagStepOk -State \$st -Step \$step\) \}'
        (Get-Command Invoke-UagCycleBlock).Definition | Should -Match "\`$deployOk = Test-UagStepOk -State \`$st -Step 'deploy'"
        (Get-Command Get-UagCycleRowStanding).Definition | Should -Match 'Test-UagStepOk -State \$State -Step \$n'
        (Get-Command Invoke-UagDeployMode).Definition | Should -Match 'Get-UagDeployRowStanding -State \$st'
    }
    It 'the block loop enters every member where its standing says: nothing, the judgment, the export, the shutdown stage, the chain' {
        $script:Ev = [System.Collections.Generic.List[string]]::new()
        function Invoke-UagCycleStage { param([hashtable]$State, $Plan, [string]$Stage) $script:Ev.Add("$Stage $($Plan.Name)") }
        function Invoke-UagCycleTopUp { param([hashtable]$State, $Plan) $script:Ev.Add("topup $($Plan.Name)"); $State.Outcomes[[string]$Plan.Name] = 'failed' }
        function Resolve-UagInterruptedChild { param($Plan, [hashtable]$Context, $State, $Evidence, [switch]$DeferDrainRestore) $script:Ev.Add("judge $($Plan.Name)"); return [pscustomobject]@{ Outcome = 'failed'; Rows = @() } }
        $names = 'DONE', 'NEW', 'EXPORTED', 'RESTORED', 'RUNNING', 'DEPLOYED', 'VERIFIED', 'TWICE'
        $plans = @($names | ForEach-Object { $i = [array]::IndexOf($names, $_) + 1; New-LightPlan $_ @{ Pair = 'A'; Order = [string]$i; Line = $i + 1 } })
        $run = New-Run @($plans | ForEach-Object { $_.Row })
        $states = @{
            DONE     = @{ state = 'done'; steps = @{ export = (Ok $script:T0); deploy = (Ok $script:T1); cutover = (Ok $script:T2) } }
            EXPORTED = @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }
            RESTORED = @{ state = 'failed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'failed'; at = $script:T2 }; restore = (Ok $script:T3) } }
            RUNNING  = @{ state = 'exported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; startedAt = $script:T2; timedOut = $false } }
            DEPLOYED = @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) } }
            VERIFIED = @{ state = 'verified'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2); verify = (Ok $script:T3) } }
            TWICE    = @{ state = 'imported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2); verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = (Ok $script:T4) } }
        }
        foreach ($n in $states.Keys) { Set-RowState $run ($plans | Where-Object Name -eq $n).Row $states[$n] }
        $standing = Get-UagCycleStandings -Plans $plans -RunDir $run -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false
        @($standing.Keys) | Should -Be $names -Because 'one standing per plan, in the order of the plans'
        $blocks = @(Get-UagCycleBlocks -Plans $plans)
        $ctx = @{ RunDir = $run; InPlace = $true; Total = $plans.Count; ChildTimeoutMinutes = 120 }
        $null = . { Invoke-UagCycleBlock -Block $blocks[0] -BlockCount 1 -Context $ctx -Resuming $true -Limit 1 -Windows $false } 6>&1
        # What the loop did first for each member, against the stage its standing names.
        $entry = @{ none = ''; judge = 'judge'; export = 'Export'; shutdown = 'Export,topup'; deploy = 'Export,topup'; verify = 'Finish'; import = 'Finish'; verify2 = 'Finish'; cutover = 'Finish' }
        foreach ($n in $names) {
            $did = @($script:Ev | Where-Object { $_ -like "* $n" } | ForEach-Object { ($_ -split ' ')[0] }) -join ','
            $did | Should -Be $entry[[string]$standing[$n].Next] -Because "$n stands at '$($standing[$n].SoFar)' and continues at '$($standing[$n].ContinuesAt)'"
        }
        @($names | ForEach-Object { [string]$standing[$_].Next }) | Should -Be @('none', 'export', 'shutdown', 'shutdown', 'judge', 'verify', 'import', 'cutover')
        # The rows whose deploy step was complete before this process started, and no other.
        @($ctx['DeployedBefore']) | Should -Be @('DEPLOYED', 'VERIFIED', 'TWICE')
    }
    It 'the chain of a resumed row runs first the step its standing names' {
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = 'https://old'; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = 'https://new'; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Close-UagAuth { param($Auth) }
        function Test-UagInPlaceFinishReady { param($Plan, [hashtable]$Context, $State) return [pscustomobject]@{ Ok = $true; Lookup = $true; Detail = '' } }
        function Invoke-UagInPlaceRestore { param($Plan, [hashtable]$Context, $State, [switch]$ChildRunning, [switch]$NotLaunched, [switch]$DeferDrainRestore) return @() }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild)
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail 'stub'
            return @((Get-UagResultRow -Plan $Plan -Step 'verify' -Result 'failed' -Detail 'stub')) }
        function Get-UagRunExportFiles { param([string]$RunDir, [string]$Name, [switch]$ExportOnly) return $null }
        function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Text = '{}'; Object = [pscustomobject]@{} } }
        function Get-UagVerifyExpectation { param($Settings, [string]$IniPath, [string]$ExpectRelease) return [pscustomobject]@{ Expected = @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = ''; HealthCheckUrl = '' }; Intent = $null; Line = '' } }
        function Get-UagCheckVCenter { param($Plan, [hashtable]$Context) return $null }
        function Test-UagDeployed { param($Auth, $Dir, $Expected, $PollSeconds, $ServiceWaitSeconds, [switch]$SkipCertificateCheck, $VCenter, $Intent, $Settings, [string]$NoIntentReason) return [pscustomobject]@{ Ok = $false; Checks = @(); Version = ''; QuiesceMode = $null } }
        function Invoke-UagCutover { param($NewAuth, [string]$NewHealthUri, $OldAuth, [string]$OldHealthUri, [int]$TimeoutSeconds, [switch]$SkipCertificateCheck, [scriptblock]$OnLine) return [pscustomobject]@{ Ok = $false; NewQuiesced = $null; OldQuiesced = $null; Lines = @(); Detail = 'stub' } }
        # 0.11.6: the live read of the health URL before the cut-over; the stub session answers nothing.
        function Get-UagLiveHealthUri { param($Auth, [string]$Ip0, [int]$TimeoutSec) return [pscustomobject]@{ Uri = (Get-UagHealthUri -Ip0 $Ip0 -HealthCheckUrl ''); Setting = ''; Read = $true; Why = '' } }
        $base = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) }
        $cases = [ordered]@{
            verify  = @{ state = 'deployed'; steps = $base }
            import  = @{ state = 'verified'; steps = ($base + @{ verify = (Ok $script:T3) }) }
            verify2 = @{ state = 'imported'; steps = ($base + @{ verify = (Ok $script:T3); import = (Ok $script:T3) }) }
            cutover = @{ state = 'imported'; steps = ($base + @{ verify = (Ok $script:T3); import = (Ok $script:T3); verify2 = (Ok $script:T4) }) }
        }
        foreach ($want in $cases.Keys) {
            $row = New-Row @{}
            $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $run = New-Run @($row)
            Set-RowState $run $row $cases[$want]
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261119-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $true; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30
                      InPlace = $true; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true; VerifyPollSeconds = 1; ExpectRelease = ''; AllowAdminSamlChange = $false }
            $standing = Get-UagCycleRowStanding -State (Get-UagState -RunDir $run -Name $row.Name) -InPlace $true -ImportAfterDeploy $true
            $standing.Next | Should -Be $want
            $rows = @(. { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage 'Finish' } 6>&1 | Where-Object { $_ -isnot [string] -and $_ -isnot [System.Management.Automation.InformationRecord] })
            $first = @($rows | Where-Object { $_.Result -ne 'skipped' } | Select-Object -First 1)
            $first.Count | Should -Be 1 -Because "the chain runs a step for '$($standing.SoFar)'"
            $first[0].Step | Should -Be $want -Because "the row stands at '$($standing.SoFar)' and continues at '$($standing.ContinuesAt)'"
        }
    }
}

Describe 'The plan and the confirmation of a resume: tables and counts' {
    BeforeAll {
        # A run at its resume: block A interrupted in its uploads, block B not started.
        $script:Names = 'UAG1', 'UAG3', 'UAG2', 'UAG4'
        $script:RPlans = @(
            (New-LightPlan 'UAG1' @{ Pair = 'A'; Order = '1'; Line = 2; AuthMode = 'SAML' }), (New-LightPlan 'UAG3' @{ Pair = 'A'; Order = '3'; Line = 4; AuthMode = 'SAML' }),
            (New-LightPlan 'UAG2' @{ Pair = 'B'; Order = '2'; Line = 3; AuthMode = 'SAML' }), (New-LightPlan 'UAG4' @{ Pair = 'B'; Order = '4'; Line = 5; AuthMode = 'SAML' }))
        $script:RBlocks = @(Get-UagCycleBlocks -Plans $script:RPlans)
        $script:RRun = New-Run @($script:RPlans | ForEach-Object { $_.Row })
        $interrupted = @{ state = 'exported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; startedAt = $script:T2; timedOut = $false }; oldVm = @{ id = 'vm-1'; name = 'UAG1'; renamedTo = '' } }
        Set-RowState $script:RRun $script:RPlans[0].Row $interrupted
        Set-RowState $script:RRun $script:RPlans[1].Row $interrupted
        $script:RStanding = Get-UagCycleStandings -Plans $script:RPlans -RunDir $script:RRun -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false
    }
    It 'the table of the plan: one line per row, where it stands and where it continues, under the start of the run' {
        $rows = @(Get-UagResumeTableRows -Plans $script:RPlans -Standing $script:RStanding)
        @($rows | ForEach-Object { "$($_.Name)|$($_.SoFar)|$($_.ContinuesAt)" }) | Should -Be @(
            'UAG1|old VM off, replacement deploying|the judgment of its child, then the verification',
            'UAG3|old VM off, replacement deploying|the judgment of its child, then the verification',
            'UAG2|not started|export', 'UAG4|not started|export')
        $script:UiPendingSection = ''; $script:UiSectionEmpty = $true
        $l = Out-Lines { Write-UagResumeTable -Plans $script:RPlans -Standing $script:RStanding -Width 120 }
        (Flat $l) | Should -Match '^Resume: where each row stands and where this resume continues it, from the state files of the run: Name So far Continues at '
        $l | Should -Contain '  Name  So far                             Continues at'
        $l | Should -Contain '  UAG1  old VM off, replacement deploying  the judgment of its child, then the verification'
        $l | Should -Contain '  UAG2  not started                        export'
        # The start of the run, in one form wherever a resume names it (the line 'Resuming run ...' and the confirmation).
        Get-UagRunStartText -Started ([datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00', [DateTimeKind]::Local)) | Should -Be '2026-11-19 12:00:00'
        Get-UagRunStartText -Started ((Get-Date '2026-11-19T12:00:00').ToString('o') | ConvertTo-Json | ConvertFrom-Json) | Should -Be '2026-11-19 12:00:00' -Because 'the manifest gives the time back as a date'
        Get-UagRunStartText -Started 'not a date' | Should -Be 'not a date'
    }
    It 'the counts of the confirmation: what is left, each with its names, and no line for a count of zero' {
        $left = @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $script:RStanding -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false)
        $left | Should -Be @('CREATES 2 virtual machines (UAG2NEW, UAG4NEW)', 'SHUTS DOWN 2 appliances being replaced (UAG2, UAG4)',
                             'IMPORTS the saved configuration into 4 new appliances (UAG1NEW, UAG3NEW, UAG2NEW, UAG4NEW)',
                             'puts 4 new appliances INTO SERVICE on the old addresses (UAG1NEW, UAG3NEW, UAG2NEW, UAG4NEW)')
        # Every child deployed: nothing to create, nothing to shut down; the two lines are gone.
        $all = [ordered]@{}
        foreach ($n in $script:Names) { $all[$n] = Get-UagCycleRowStanding -State (St @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) } }) -InPlace $true -ImportAfterDeploy $true }
        $all['UAG4'] = Get-UagCycleRowStanding -State (St @{ state = 'done'; steps = @{} }) -InPlace $true -ImportAfterDeploy $true
        @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $all -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false) |
            Should -Be @('IMPORTS the saved configuration into 3 new appliances (UAG1NEW, UAG3NEW, UAG2NEW)', 'puts 3 new appliances INTO SERVICE on the old addresses (UAG1NEW, UAG3NEW, UAG2NEW)')
        # One of each: the singular.
        $one = [ordered]@{}
        foreach ($n in $script:Names) { $one[$n] = Get-UagCycleRowStanding -State (St @{ state = 'done'; steps = @{} }) -InPlace $true -ImportAfterDeploy $true -RenameOld $true }
        $one['UAG2'] = Get-UagCycleRowStanding -State (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) -InPlace $true -ImportAfterDeploy $true -RenameOld $true
        @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $one -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $true -OldVmSuffix '_2606') |
            Should -Be @('CREATES 1 virtual machine (UAG2NEW)', 'RENAMES 1 old VM to <its name>_2606 (UAG2)', 'SHUTS DOWN 1 appliance being replaced (UAG2)',
                         'IMPORTS the saved configuration into 1 new appliance (UAG2NEW)', 'puts 1 new appliance INTO SERVICE on the old addresses (UAG2NEW)')
        # Every row done: no line at all.
        $none = [ordered]@{}
        foreach ($n in $script:Names) { $none[$n] = Get-UagCycleRowStanding -State (St @{ state = 'done'; steps = @{} }) -InPlace $true -ImportAfterDeploy $true }
        @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $none -InPlace $true -ImportAfterDeploy $true -ManualCutover $false -RenameOld $false).Count | Should -Be 0
        # Side by side: no shutdown line; the cut-over by quiesce, or left to the operator; no import line without -ImportAfterDeploy.
        $side = [ordered]@{}
        foreach ($n in $script:Names) { $side[$n] = Get-UagCycleRowStanding -State (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) -InPlace $false }
        @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $side -InPlace $false -ImportAfterDeploy $false -ManualCutover $false -RenameOld $false) |
            Should -Be @('CREATES 4 virtual machines (UAG1NEW, UAG3NEW, UAG2NEW, UAG4NEW)', 'MOVES TRAFFIC by quiesce for 4 rows (UAG1, UAG3, UAG2, UAG4)')
        @(Get-UagCycleResumeLeft -Plans $script:RPlans -Standing $side -InPlace $false -ImportAfterDeploy $false -ManualCutover $true -RenameOld $false)[-1] | Should -Be 'leaves the cut-over of 4 rows to the operator (UAG1, UAG3, UAG2, UAG4)'
    }
    It 'the Blocks table of a resume: a block done reads done, a block with no child left to run has no minutes for the upload' {
        $cells = { param($r) "$($r.Block)|$($r.Pair)|$($r.Rows)|$($r.OutOfService)|$($r.About)" }
        $p = Test-UagCycleBlockPlan -Blocks $script:RBlocks -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -Standing $script:RStanding -SignInNames @('UAG2', 'UAG4')
        (& $cells $p.Table[0]) | Should -Be '1|A|UAG1, UAG3|2 of 4|10 min (no upload left)' -Because 'both old VMs are off and both children ran: the chains alone, 5.2 min each'
        (& $cells $p.Table[1]) | Should -Be '2|B|UAG2, UAG4|2 of 4|22 min' -Because 'the block not started reads as on a fresh run'
        @($p.Remarks) | Should -Be @('SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of block 2.') -Because 'no sign-in is opened for the rows of block 1, past their export in place'
        # Block 1 done, block 2 half done: done, and the figures of the one row left.
        $mixed = [ordered]@{}
        foreach ($n in 'UAG1', 'UAG3', 'UAG2') { $mixed[$n] = Get-UagCycleRowStanding -State (St @{ state = 'done'; steps = @{} }) -InPlace $true -ImportAfterDeploy $true }
        $mixed['UAG4'] = Get-UagCycleRowStanding -State (St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }) -InPlace $true -ImportAfterDeploy $true
        $q = Test-UagCycleBlockPlan -Blocks $script:RBlocks -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true -Standing $mixed -SignInNames @('UAG4')
        (& $cells $q.Table[0]) | Should -Be '1|A|UAG1, UAG3|done|'
        (& $cells $q.Table[1]) | Should -Be '2|B|UAG2, UAG4|1 of 4|16 min'
        # Side by side a block done reads done too; a block not done keeps none.
        $s = Test-UagCycleBlockPlan -Blocks $script:RBlocks -Total 4 -Limit 1 -Windows $false -InPlace $false -ImportAfterDeploy $true -Standing $mixed -SignInNames @()
        (& $cells $s.Table[0]) | Should -Be '1|A|UAG1, UAG3|done|'; (& $cells $s.Table[1]) | Should -Be '2|B|UAG2, UAG4|none|'
        @($s.Remarks | Where-Object { $_ -like 'SAML rows*' }).Count | Should -Be 0 -Because 'no row is left to sign in to'
        # A fresh run (no -Standing) reads as before 0.10.3.
        (& $cells (Test-UagCycleBlockPlan -Blocks $script:RBlocks -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Table[0]) | Should -Be '1|A|UAG1, UAG3|2 of 4|22 min'
    }
    It 'the sign-in remark of the plan: once, naming every block, one block or the blocks holding a SAML row' {
        $all = 'SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of every block.'
        @((Test-UagCycleBlockPlan -Blocks $script:RBlocks -Total 4 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Remarks) | Should -Be @($all)
        # One block in all.
        $one = @(Get-UagCycleBlocks -Plans @((New-LightPlan 'UAG1' @{ Pair = 'A'; AuthMode = 'SAML' }), (New-LightPlan 'UAG3' @{ Pair = 'A' })))
        @((Test-UagCycleBlockPlan -Blocks $one -Total 2 -Limit 2 -Windows $true -InPlace $true -ImportAfterDeploy $true).Remarks) | Should -Be @('SAML rows: the browser sign-ins are asked for at the start of the block, right before its exports.')
        # Three blocks, SAML rows in the first and the third.
        $three = @(Get-UagCycleBlocks -Plans @((New-LightPlan 'UAG1' @{ Pair = 'A'; Order = '1'; AuthMode = 'SAML' }), (New-LightPlan 'UAG2' @{ Pair = 'B'; Order = '2' }), (New-LightPlan 'UAG3' @{ Pair = 'C'; Order = '3'; AuthMode = 'SAML' })))
        @((Test-UagCycleBlockPlan -Blocks $three -Total 3 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true).Remarks) | Should -Be @('SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of blocks 1 and 3.')
        # No SAML row: no remark.
        $jwt = @(Get-UagCycleBlocks -Plans @((New-LightPlan 'UAG1' @{ Pair = 'A' }), (New-LightPlan 'UAG2' @{ Pair = 'B' })))
        @((Test-UagCycleBlockPlan -Blocks $jwt -Total 2 -Limit 1 -Windows $false -InPlace $true -ImportAfterDeploy $true).Remarks).Count | Should -Be 0
    }
    It 'a resumed Deploy run: the standing of a row is what the loop does with it' {
        (Get-UagDeployRowStanding -State $null | ForEach-Object { "$($_.SoFar) -> $($_.ContinuesAt)" }) | Should -Be 'not started -> deploy and verification'
        $verified = Get-UagDeployRowStanding -State (St @{ state = 'verified'; steps = @{ deploy = (Ok $script:T1); verify = (Ok $script:T2) } })
        "$($verified.SoFar) -> $($verified.ContinuesAt)" | Should -Be 'verified -> nothing left'; $verified.Done | Should -BeTrue; $verified.CreateLeft | Should -BeFalse
        $deployed = Get-UagDeployRowStanding -State (St @{ state = 'deployed'; steps = @{ deploy = (Ok $script:T1) } })
        "$($deployed.SoFar) -> $($deployed.ContinuesAt)" | Should -Be 'deployed, not verified -> verification'; $deployed.Deployed | Should -BeTrue; $deployed.CreateLeft | Should -BeFalse
        (Get-UagDeployRowStanding -State (St @{ state = 'failed'; steps = @{ deploy = (Ok $script:T1); verify = @{ result = 'failed'; at = $script:T2 } } })).SoFar | Should -Be 'deployed, verification failed'
        $failed = Get-UagDeployRowStanding -State (St @{ state = 'failed'; steps = @{ deploy = @{ result = 'failed'; at = $script:T1 } } })
        "$($failed.SoFar) -> $($failed.ContinuesAt)" | Should -Be 'deploy failed -> deploy and verification'; $failed.CreateLeft | Should -BeTrue
        @(Get-UagResumeLeftLines -Items @([pscustomobject]@{ Text = 'CREATES {0}'; One = 'virtual machine'; Many = 'virtual machines'; Names = @('UAGFAIL') },
                                          [pscustomobject]@{ Text = 'verifies {0} again'; One = 'deployed appliance'; Many = 'deployed appliances'; Names = @() })) | Should -Be @('CREATES 1 virtual machine (UAGFAIL)')
    }
}

Describe 'No local admin prompt nobody needs: which rows can still log in to their old appliance with it' {
    BeforeAll {
        $script:Exported = St @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }
        $script:Deployed = St @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) } }
    }
    It 'in place: the export, the quiesce of -DrainSeconds while the shutdown stage is ahead, and a drain quiesce of this run to take back' {
        Test-UagCycleOldApplianceAhead -State $null -InPlace $true | Should -BeTrue -Because 'no state: the export is ahead'
        Test-UagCycleOldApplianceAhead -State (St @{ state = 'pending'; steps = @{} }) -InPlace $true | Should -BeTrue
        Test-UagCycleOldApplianceAhead -State (St @{ state = 'failed'; steps = @{ export = @{ result = 'failed'; at = $script:T1 } } }) -InPlace $true | Should -BeTrue
        Test-UagCycleOldApplianceAhead -State $script:Exported -InPlace $true | Should -BeFalse -Because 'past its export, with no drain, nothing logs in to the old appliance: it is shut down through vCenter'
        Test-UagCycleOldApplianceAhead -State $script:Exported -InPlace $true -DrainSeconds 60 | Should -BeTrue -Because 'the shutdown stage quiesces the old appliance first'
        Test-UagCycleOldApplianceAhead -State $script:Deployed -InPlace $true -DrainSeconds 60 | Should -BeFalse -Because 'the replacement is deployed: no shutdown stage in this run'
        $running = St @{ state = 'exported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; timedOut = $false } }
        Test-UagCycleOldApplianceAhead -State $running -InPlace $true -DrainSeconds 60 | Should -BeFalse -Because 'a child to judge: no shutdown stage for the row in this run'
        Test-UagCycleOldApplianceAhead -State $script:Exported -InPlace $true -DrainSeconds 60 -ChildEvidence 3 | Should -BeFalse
        # A drain quiesce of this run on record: a restore of this process takes it back through the row's login.
        $flag = St @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) }; oldVm = @{ id = 'vm-5'; name = 'UAG5'; drainQuiesced = $true } }
        Test-UagCycleOldApplianceAhead -State $flag -InPlace $true | Should -BeTrue
        Test-UagCycleOldApplianceAhead -State (St @{ state = 'done'; steps = @{}; oldVm = @{ id = 'vm-5'; drainQuiesced = $true } }) -InPlace $true -DrainSeconds 60 | Should -BeFalse -Because 'a row done has no step left'
    }
    It 'side by side: until the cut-over quiesces the old appliance, unless -ManualCutover leaves it to the operator' {
        Test-UagCycleOldApplianceAhead -State $script:Exported -InPlace $false | Should -BeTrue
        Test-UagCycleOldApplianceAhead -State $script:Deployed -InPlace $false | Should -BeTrue
        Test-UagCycleOldApplianceAhead -State $script:Deployed -InPlace $false -ManualCutover $true | Should -BeFalse
        Test-UagCycleOldApplianceAhead -State (St @{ state = 'pending'; steps = @{} }) -InPlace $false -ManualCutover $true | Should -BeTrue -Because 'the export is ahead'
        Test-UagCycleOldApplianceAhead -State (St @{ state = 'done'; steps = @{} }) -InPlace $false | Should -BeFalse
    }
    It 'names the rows the prompt is for: AuthMode JWT or Basic with a step on the old appliance ahead; a SAML row never' {
        $plans = @((New-LightPlan 'UAG1' @{ AuthMode = 'SAML' }), (New-LightPlan 'UAG2' @{ AuthMode = '' }), (New-LightPlan 'UAG3' @{ AuthMode = 'Basic' }), (New-LightPlan 'UAG4' @{ AuthMode = 'JWT' }))
        $run = New-Run @($plans | ForEach-Object { $_.Row })
        @(Get-UagCycleLocalAdminRows -Plans $plans -RunDir $run -InPlace $true | ForEach-Object { $_.Name }) | Should -Be @('UAG2', 'UAG3', 'UAG4') -Because 'a fresh run: every export is ahead'
        @(Get-UagCycleLocalAdminRows -Plans @($plans[0]) -RunDir $run -InPlace $true).Count | Should -Be 0 -Because 'every row SAML: the prompt has nobody to serve'
        # A resume in place: UAG2 is past its export, UAG3 is done, UAG4 not started.
        Set-RowState $run $plans[1].Row @{ state = 'exported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; startedAt = $script:T2; timedOut = $false } }
        Set-RowState $run $plans[2].Row @{ state = 'done'; steps = @{ export = (Ok $script:T0); cutover = (Ok $script:T3) } }
        @(Get-UagCycleLocalAdminRows -Plans $plans -RunDir $run -InPlace $true | ForEach-Object { $_.Name }) | Should -Be @('UAG4')
        Set-RowState $run $plans[3].Row @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) } }
        @(Get-UagCycleLocalAdminRows -Plans $plans -RunDir $run -InPlace $true).Count | Should -Be 0 -Because 'no JWT or Basic row has a step on its old appliance left: nothing is asked'
        @(Get-UagCycleLocalAdminRows -Plans $plans -RunDir $run -InPlace $false | ForEach-Object { $_.Name }) | Should -Be @('UAG2', 'UAG4') -Because 'side by side the cut-over of a row not done quiesces its old appliance'
        @(Get-UagCycleLocalAdminRows -Plans $plans -InPlace $true | ForEach-Object { $_.Name }) | Should -Be @('UAG2', 'UAG3', 'UAG4') -Because 'without a run folder every JWT or Basic row counts'
    }
    It 'a row logging in without a credential fails with the way out, and a SAML row never reads the credential' {
        { Get-UagAuth -BaseUri 'https://uag9-adm.example.test:9443' -Mode JWT } | Should -Throw '*this run holds no UAG local admin credential (pass -Credential or -SecretName)*'
        $session = @{ HostName = 'uag1-adm.example.test'; Port = 9443; Headers = @{ Cookie = 'SESSION=stub'; 'X-XSRF-TOKEN' = 'stub' }; Kind = 'Cookie'; Error = '' }
        $a = Open-UagRowAuth -Row (New-Row @{ Name = 'UAG1'; Fqdn = 'uag1-adm.example.test'; AuthMode = 'SAML' }) -Context @{ Credential = $null; SamlSessions = @{ UAG1 = $session }; TimeoutSec = 15; SkipCertificateCheck = $false; InProcess = $true }
        $a.Mode | Should -Be 'SAML'; $a.Headers['Cookie'] | Should -Be 'SESSION=stub'
    }
}

Describe 'The browser sign-ins of a block right before its exports' {
    BeforeAll {
        $script:Logins = [System.Collections.Generic.List[string]]::new()
        $script:Probes = [System.Collections.Generic.List[string]]::new()
        $script:Accept = $false
        $script:FailFor = @()
        function Test-UiInteractive { return $true }
        function Get-UagSamlSession { param([string]$HostName, [int]$Port = 9443, [string]$Browser, [switch]$SkipCertificateCheck)
            $script:Logins.Add($HostName)
            if ($script:FailFor -contains $HostName) { throw 'the sign-in was abandoned (test)' }
            return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = @{ Cookie = "SESSION=stub-$HostName"; 'X-XSRF-TOKEN' = "stub-$HostName" }; Kind = 'Cookie'; At = 'now' } }
        function Test-UagSamlSessionReuse { param($Session, [string]$BaseUri, [int]$TimeoutSec, [switch]$SkipCertificateCheck) $script:Probes.Add("$BaseUri with $([string]$Session.Headers['Cookie'])"); return $script:Accept }
        function New-Block([int]$Index, [object[]]$Plans) { return [pscustomobject]@{ Index = $Index; Members = @($Plans) } }
        function Reset-SignIn { $script:Logins.Clear(); $script:Probes.Clear(); $script:Accept = $false; $script:FailFor = @(); $script:UiPendingSection = ''; $script:UiSectionEmpty = $false; $script:UiLeadWidth = 0 }
    }
    It 'signs in the SAML rows of the block under a sub-heading, into the table of the context, and prints nothing for a block without one' {
        Reset-SignIn
        $p1 = New-LightPlan 'UAG1' @{ AuthMode = 'SAML' }; $p2 = New-LightPlan 'UAG2' @{ AuthMode = 'SAML' }; $p3 = New-LightPlan 'UAG3' @{}
        $table = @{}
        $ctx = @{ RunDir = (New-Run @($p1.Row, $p2.Row, $p3.Row)); InPlace = $true; SamlSessions = $table; Browser = 'chrome'; TimeoutSec = 15; SkipCertificateCheck = $false }
        @(Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 1 @($p3)) -Context $ctx -Resuming $false }).Count | Should -Be 0 -Because 'a block of JWT rows has no sign-in'
        $script:Logins.Count | Should -Be 0
        $l = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 2 @($p1, $p2, $p3)) -Context $ctx -Resuming $false }
        $l[0] | Should -Be ''
        $l[1] | Should -Be '  Sign-ins of block 2  (2 SAML rows, right before the exports of the block)'
        $l[2] | Should -Match '^    SAML login: 2 appliance\(s\) in 2 IdP group\(s\); a browser window opens per' -Because 'the lines of the sign-ins sit under their sub-heading'
        $l | Should -Contain '    [(row UAG1)] browser login for UAG1 (uag1-adm.example.test:9443)'
        @($script:Logins) | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test')
        [object]::ReferenceEquals($ctx['SamlSessions'], $table) | Should -BeTrue -Because 'the row functions hold this table: it is filled, never replaced'
        @($table.Keys | Sort-Object) | Should -Be @('UAG1', 'UAG2')
        $table['UAG1']['Kind'] | Should -Be 'Cookie'; $table['UAG1']['Headers']['Cookie'] | Should -Be 'SESSION=stub-uag1-adm.example.test'
        (Get-Content (Join-Path $ctx.RunDir 'run.log') -Raw) | Should -Match 'cycle block 2 sign-ins rows=UAG1,UAG2 sessions=2'
        # A session the run holds is not asked for again.
        $script:Logins.Clear()
        @(Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 2 @($p1, $p2)) -Context $ctx -Resuming $false }).Count | Should -Be 0
        $script:Logins.Count | Should -Be 0
    }
    It 'a sign-in which fails marks its row only: the table holds the failure, the other row its session' {
        Reset-SignIn
        $script:FailFor = @('uag1-adm.example.test')
        $p1 = New-LightPlan 'UAG1' @{ AuthMode = 'SAML' }; $p2 = New-LightPlan 'UAG2' @{ AuthMode = 'SAML' }
        $ctx = @{ RunDir = (New-Run @($p1.Row, $p2.Row)); InPlace = $true; SamlSessions = @{}; TimeoutSec = 15; SkipCertificateCheck = $false; InProcess = $true }
        $l = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 1 @($p1, $p2)) -Context $ctx -Resuming $false }
        (Flat $l) | Should -Match '\[\(row UAG1\)\] UAG1: the browser login failed \(the sign-in was abandoned \(test\)\); the row will be FAILED, the rest of the fleet goes on'
        $ctx['SamlSessions']['UAG1']['Kind'] | Should -Be 'failed'; $ctx['SamlSessions']['UAG2']['Kind'] | Should -Be 'Cookie'
        { Open-UagRowAuth -Row $p1.Row -Context $ctx } | Should -Throw '*the SAML login of UAG1 failed*the sign-in was abandoned (test)*'
        (Open-UagRowAuth -Row $p2.Row -Context $ctx).Mode | Should -Be 'SAML'
    }
    It 'tries the session a group got in an earlier block before a browser opens, and never under -SkipCertificateCheck' {
        Reset-SignIn
        $p1 = New-LightPlan 'UAG1' @{ AuthMode = 'SAML'; IdpGroup = 'lab' }; $p2 = New-LightPlan 'UAG2' @{ AuthMode = 'SAML'; IdpGroup = 'lab' }; $p4 = New-LightPlan 'UAG4' @{ AuthMode = 'SAML'; IdpGroup = 'lab' }
        $ctx = @{ RunDir = (New-Run @($p1.Row, $p2.Row, $p4.Row)); InPlace = $true; SamlSessions = @{}; TimeoutSec = 15; SkipCertificateCheck = $false }
        $null = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 1 @($p1)) -Context $ctx -Resuming $false }
        $ctx['SamlGroupLeads']['lab'] | Should -Be 'UAG1'
        # Block 2, the cookies accepted: no browser.
        $script:Accept = $true
        $l = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 2 @($p2)) -Context $ctx -Resuming $false }
        $l | Should -Contain '    [lab] the session of UAG1, held since an earlier block, is tried first'
        $l | Should -Contain "    [lab] UAG2 accepts the group's session cookies"
        @($script:Logins) | Should -Be @('uag1-adm.example.test') -Because 'no second browser login'
        @($script:Probes) | Should -Be @('https://uag2-adm.example.test:9443 with SESSION=stub-uag1-adm.example.test')
        $ctx['SamlSessions']['UAG2']['Headers']['Cookie'] | Should -Be 'SESSION=stub-uag1-adm.example.test'
        # Block 3, the cookies refused (an expired session): one browser login, and the group's entry follows it.
        $script:Accept = $false
        $l3 = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 3 @($p4)) -Context $ctx -Resuming $false }
        (Flat $l3) | Should -Match '\[lab\] UAG4 refuses the cookies of UAG1: one browser login per appliance for the rest of the group'
        @($script:Logins) | Should -Be @('uag1-adm.example.test', 'uag4-adm.example.test')
        $ctx['SamlGroupLeads']['lab'] | Should -Be 'UAG4' -Because 'the newest login of the group is the one a later block tries first'
        # Without certificate checks no cookie of one appliance is sent to another, held or not.
        Reset-SignIn
        $skip = @{ RunDir = $ctx.RunDir; InPlace = $true; SamlSessions = @{}; TimeoutSec = 15; SkipCertificateCheck = $true }
        $null = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 1 @($p1)) -Context $skip -Resuming $false }
        $script:Accept = $true
        $null = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 2 @($p2)) -Context $skip -Resuming $false }
        $script:Probes.Count | Should -Be 0
        @($script:Logins) | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test')
    }
    It 'on a resume signs in only for the rows whose old appliance is still contacted, and names the true reason for the others' {
        Reset-SignIn
        $p1 = New-LightPlan 'UAG1' @{ AuthMode = 'SAML' }; $p3 = New-LightPlan 'UAG3' @{ AuthMode = 'SAML' }; $p5 = New-LightPlan 'UAG5' @{ AuthMode = 'SAML' }; $p2 = New-LightPlan 'UAG2' @{ AuthMode = 'SAML' }
        $run = New-Run @($p1.Row, $p3.Row, $p5.Row, $p2.Row)
        $past = @{ state = 'exported'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = @{ result = 'running'; at = $script:T2 } }; child = @{ pid = 0; startedAt = $script:T2; timedOut = $false } }
        Set-RowState $run $p1.Row $past; Set-RowState $run $p3.Row $past
        Set-RowState $run $p5.Row @{ state = 'done'; steps = @{ export = (Ok $script:T0); cutover = (Ok $script:T3) } }
        $ctx = @{ RunDir = $run; InPlace = $true; SamlSessions = @{}; TimeoutSec = 15; SkipCertificateCheck = $false }
        $l = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 1 @($p1, $p3, $p5)) -Context $ctx -Resuming $true }
        (Flat $l) | Should -Be '[resume] no browser login for UAG1, UAG3: past their export in place (the old appliances are off, and each replacement has a sign-in of its own at its verification)'
        $script:Logins.Count | Should -Be 0 -Because 'no row of the block is signed in to'
        (Flat $l) | Should -Not -Match 'Sign-ins of block' -Because 'a block with no sign-in has no sub-heading'
        (Flat $l) | Should -Not -Match 'already finished'
        $l2 = Out-Lines { Invoke-UagCycleSignIn -Block (New-Block 2 @($p2)) -Context $ctx -Resuming $true }
        (Flat $l2) | Should -Match '^Sign-ins of block 2 \(1 SAML row, right before the exports of the block\)'
        @($script:Logins) | Should -Be @('uag2-adm.example.test')
        # The lines by reason, for the prologue of the other modes too.
        @(Get-UagSamlLoginSkipLines -Rows @($p1.Row, $p3.Row, $p5.Row, $p2.Row) -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true) | Should -Be @(
            '[resume] no browser login for UAG5: done earlier in this run',
            '[resume] no browser login for UAG1, UAG3: past their export in place (the old appliances are off, and each replacement has a sign-in of its own at its verification)')
        @(Get-UagSamlLoginSkipLines -Rows @($p1.Row, $p5.Row) -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true -NoDone) | Should -Be @(
            '[resume] no browser login for UAG1: past its export in place (the old appliance is off, and its replacement has a sign-in of its own at its verification)')
        @(Get-UagSamlLoginSkipLines -Rows @($p1.Row, $p5.Row) -Mode 'Cycle' -RunDir $run -Resuming $false -InPlace $true).Count | Should -Be 0 -Because 'a fresh run has no such line'
        Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $run -Name 'UAG1') -Mode 'Cycle' -InPlace $true | Should -Be 'pastExport'
        Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $run -Name 'UAG1') -Mode 'Cycle' -InPlace $false | Should -Be '' -Because 'side by side the cut-over still quiesces the old appliance'
        Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $run -Name 'UAG5') -Mode 'Cycle' -InPlace $true | Should -Be 'done'
        Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $run -Name 'UAG2') -Mode 'Cycle' -InPlace $true | Should -Be ''
        Get-UagSamlLoginSkipReason -State $null -Mode 'Cycle' -InPlace $true | Should -Be ''
        # Export, Verify and Import keep their prologue; its line names the rows done, by name.
        $pe = New-LightPlan 'UAG8' @{ AuthMode = 'SAML' }; $pf = New-LightPlan 'UAG9' @{ AuthMode = 'SAML' }
        $runE = New-Run @($pe.Row, $pf.Row)
        Set-RowState $runE $pe.Row @{ state = 'exported'; steps = @{ export = (Ok $script:T1) } }
        @(Get-UagSamlLoginSkipLines -Rows @($pe.Row, $pf.Row) -Mode 'Export' -RunDir $runE -Resuming $true) | Should -Be @('[resume] no browser login for UAG8: done earlier in this run')
        @(Select-UagRowsForSamlLogin -Rows @($pe.Row, $pf.Row) -Mode 'Export' -RunDir $runE -Resuming $true | ForEach-Object { $_.Name }) | Should -Be @('UAG9') -Because 'the selection and its lines read one rule'
    }
    It 'refuses with the words of the prologue when no console can open a browser' {
        function Test-UiInteractive { return $false }
        $p1 = New-LightPlan 'UAG1' @{ AuthMode = 'SAML' }
        $ctx = @{ RunDir = (New-Run @($p1.Row)); InPlace = $true; SamlSessions = @{}; TimeoutSec = 15; SkipCertificateCheck = $false }
        { Invoke-UagCycleSignIn -Block (New-Block 1 @($p1)) -Context $ctx -Resuming $false 6> $null } | Should -Throw '1 row(s) use AuthMode SAML: the browser login needs a console; run the script interactively, or set those rows to JWT with the local admin enabled'
        Get-UagSamlNoConsoleText -Count 4 | Should -Be '4 row(s) use AuthMode SAML: the browser login needs a console; run the script interactively, or set those rows to JWT with the local admin enabled'
    }
}

Describe 'The [resume] line of a deployed row is for a row deployed before this process started' {
    BeforeAll {
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Stub'; BaseUri = 'https://old'; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Test-UagInPlaceFinishReady { param($Plan, [hashtable]$Context, $State) return [pscustomobject]@{ Ok = $true; Lookup = $true; Detail = '' } }
        function Invoke-UagInPlaceRestore { param($Plan, [hashtable]$Context, $State, [switch]$ChildRunning, [switch]$NotLaunched, [switch]$DeferDrainRestore) return @() }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild)
            $null = Write-UagState -RunDir $Context.RunDir -Row $Plan.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail 'stub'
            return @((Get-UagResultRow -Plan $Plan -Step 'verify' -Result 'failed' -Detail 'stub')) }
        function Invoke-Finish([hashtable]$Extra) {
            $row = New-Row @{}
            $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $run = New-Run @($row)
            Set-RowState $run $row @{ state = 'deployed'; steps = @{ export = (Ok $script:T0); shutdown = (Ok $script:T1); deploy = (Ok $script:T2) } }
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261119-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30; InPlace = $true; DrainSeconds = 0; VcCred = $null }
            foreach ($k in $Extra.Keys) { $ctx[$k] = $Extra[$k] }
            return (Flat (Out-Lines { $null = Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage 'Finish' }))
        }
    }
    It 'prints it for a row the block loop found deployed, and nothing of the kind for a row this process deployed or judged' {
        $before = [System.Collections.Generic.List[string]]::new(); $before.Add('UAG1')
        (Invoke-Finish @{ DeployedBefore = $before }) | Should -Match '\[resume\] deployed earlier in this run; the verification runs again'
        $here = [System.Collections.Generic.List[string]]::new(); $here.Add('UAG9')
        (Invoke-Finish @{ DeployedBefore = $here }) | Should -Not -Match 'deployed earlier in this run' -Because 'UAG1 is not among the rows deployed before this process started'
        (Invoke-Finish @{ DeployedBefore = [System.Collections.Generic.List[string]]::new() }) | Should -Not -Match 'deployed earlier in this run'
        (Invoke-Finish @{}) | Should -Match '\[resume\] deployed earlier in this run; the verification runs again' -Because 'a call outside the block loop keeps the line for a resumed row past its child'
    }
}

Describe 'Check 7 says why it is not run' {
    BeforeEach {
        $script:Routes = [ordered]@{
            'monitor/stats$' = { New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml') }
            'config/system$' = { New-StubResponse -Content '{"uagName":"UAG1","quiesceMode":false}' }
            '^https://192\.0\.2\.30/favicon\.ico$' = { New-StubResponse -ContentType 'image/x-icon' -Content 'ico' }
        }
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            foreach ($k in $script:Routes.Keys) { if ("$Uri" -match $k) { return (& $script:Routes[$k] $Uri) } }
            throw "STUB: unexpected $Method $Uri" }
        $script:Auth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://uag1-adm.example.test:9443'; Headers = @{ Authorization = 'Basic eDp5' }; SkipCertificateCheck = $false; Token = ''; Credential = $null }
        $script:Expected = @{ Release = '26.09'; Services = @('VIEW', 'TUNNEL_GATEWAY'); Quiesce = $false; Ip0 = '192.0.2.30'; HealthCheckUrl = '' }
    }
    It 'a row without an INI keeps its text; a caller leaving the INI out on purpose states its reason, on the line and in the record' {
        $dir = Join-Path $script:Work ('chk-' + [guid]::NewGuid().ToString('n'))
        $plain = Test-UagDeployed -Auth $script:Auth -Dir $dir -Expected $script:Expected -PollSeconds 0
        ($plain.Checks | Where-Object Number -eq 7).Result | Should -Be 'notRun'
        ($plain.Checks | Where-Object Number -eq 7).Detail | Should -Be 'no IniFile on the row'
        @(Get-UagCheckLines -Checks $plain.Checks) | Should -Contain '[not run] 7. configuration against the INI: no IniFile on the row'
        $why = "not compared after an import (the live configuration is the export's; the import's read-back is its comparison)"
        $dir2 = Join-Path $script:Work ('chk-' + [guid]::NewGuid().ToString('n'))
        $r = Test-UagDeployed -Auth $script:Auth -Dir $dir2 -Expected $script:Expected -PollSeconds 0 -NoIntentReason $why
        $r.Ok | Should -BeTrue -Because 'a check not run fails nothing'
        @(Get-UagCheckLines -Checks $r.Checks) | Should -Contain "[not run] 7. configuration against the INI: $why"
        ((Get-Content (Join-Path $dir2 'checks.json') -Raw | ConvertFrom-Json).checks | Where-Object Number -eq 7).Detail | Should -Be $why -Because 'the evidence carries the reason'
        # The second verification of a cycle states it, with and without an import.
        (Get-Command Invoke-UagCycleRow).Definition | Should -Match '-NoIntentReason \$why7'
        (Get-Command Invoke-UagCycleRow).Definition | Should -Match ([regex]::Escape("'not compared again (the first verification of this row compared it, and nothing was imported since)'"))
    }
}

Describe 'The flow of a cycle end to end, on a console standing in for the keyboard and the browser' {
    BeforeAll {
        # The stub prelude of the end-to-end tests, taken from their file so the two stay one: every web
        # cmdlet, a vCenter with a state, and a store per appliance.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
        $mk = { param([string]$Name, [string]$Ip0, [string]$Ip1)
            $x = $agg1 | ConvertFrom-Json -Depth 100
            if ($Name) { $x.systemSettings.uagName = $Name; }
            $x.generalSettings.ip0 = $Ip0; $x.generalSettings.ip1 = $Ip1
            return ($x | ConvertTo-Json -Depth 100) }
        $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running.xml')
                   chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json')
                   agg5 = (& $mk 'UAG5' '192.0.2.50' '198.51.100.50'); agg6 = (& $mk 'UAG6' '192.0.2.60' '198.51.100.60'); agg6new = (& $mk '' '192.0.2.60' '198.51.100.60') }
        $liveText = '$global:Live = @{ ' + (@($live.Keys | Sort-Object | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; ') + ' }'
        $pre = $pre.Replace('$global:Live = @{}', $liveText)
        $script:EPkg = Join-Path $script:Work 'epkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:EPkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:EPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:EIni = Join-Path $script:Work 'eini'; $null = New-Item -ItemType Directory -Path $script:EIni -Force
        $iniBase = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`nblastExternalUrl=https://uag3.example.test:8443`ntunnelExternalUrl=https://uag3.example.test:443`n`n[WebReverseProxy1]`ninstanceId=intranet`nproxyDestinationUrl=https://intranet.example.test`nproxyPattern=(/|/intranet(.*))`n`n[AirwatchTunnelGateway]`napiServerUsername=uagsvc`napiServerUrl=https://uem.example.test`ntunnelConfigurationId=tunnel-cfg-1`n"
        # The replacements take the addresses of the appliances they replace (UAG5: .50, UAG6: .60, UAG7: .70); UAG5's boots quiesced.
        [IO.File]::WriteAllText((Join-Path $script:EIni 'new5.ini'), $iniBase.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:EIni 'new6.ini'), $iniBase.Replace('%NAME%', 'UAG6NEW').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:EIni 'new7.ini'), $iniBase.Replace('%NAME%', 'UAG7NEW').Replace('%IP0%', '192.0.2.70').Replace('%IP1%', '198.51.100.70'))
        $head = "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`n"
        # Two blocks of one row each, every row SAML.
        [IO.File]::WriteAllText((Join-Path $script:Work 'saml.csv'), $head + "uag5-adm.example.test,UAG5,Prod,9443,new5.ini,Y,SAML,,1,A,UAG5NEW,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,new6.ini,Y,SAML,,2,B,UAG6NEW,UAG6`n")
        # A JWT row in the first block, a SAML row in the second.
        [IO.File]::WriteAllText((Join-Path $script:Work 'mixed.csv'), $head + "uag7-adm.example.test,UAG7,Prod,9443,new7.ini,Y,,,1,A,UAG7NEW,UAG7`nuag5-adm.example.test,UAG5,Prod,9443,new5.ini,Y,SAML,,2,B,UAG5NEW,UAG5`n")
        $pwd0 = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); $uem = @{ AirwatchTunnelGateway = (ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force) }'
        # The stores of the stub: the replacement of UAG5 boots quiesced on UAG5's addresses; the old UAG6 serves, without admin SAML;
        # a third old VM for the mixed fleet.
        $stores = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $a1.generalSettings.ip0 = '192.0.2.50'; $a1.generalSettings.ip1 = '198.51.100.50'; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
$a6 = $global:Store['uag6'] | ConvertFrom-Json -Depth 100; $a6.adminSAMLSettings.enable = $false; $a6.systemSettings.quiesceMode = $false; $global:Store['uag6'] = ($a6 | ConvertTo-Json -Depth 100)
$global:VmNames['vm-7'] = 'UAG7'; $global:Power['vm-7'] = 'POWERED_ON'
$global:SignInFails = @()
'@
        $script:EPrelude = $pre + "`n`$global:FakePkg = '$($script:EPkg)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $pwd0 + "`n" + $stores + "`n"
        # The browser login of the script, replaced right before the main entry: no browser opens, the sign-in joins the call list.
        $script:EInject = @'
function Get-UagSamlSession {
    param([string]$HostName, [int]$Port = 9443, [string]$Browser, [switch]$SkipCertificateCheck)
    $global:Calls.Add("SIGNIN $HostName")
    if ($global:SignInFails -contains $HostName) { throw 'the sign-in was abandoned (test)' }
    return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = @{ Cookie = "SESSION=stub-$HostName"; 'X-XSRF-TOKEN' = "stub-$HostName" }; Kind = 'Cookie'; At = (Get-Date).ToString('o') }
}
$script:UiTableWidth = 140
'@
        $script:EOut = Join-Path $script:Work 'eout'
        $script:EArgs = "-IniFolder '$($script:EIni)' -UagDeployScript '$($script:EPkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -VCenterCredential `$vc"
        $script:EPw = "-ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30"
        # A copy of the assembled script with a console (the keyboard a queue of answers) and the browser stub right
        # before its main entry, run in a child pwsh: Invoke-ScriptOnConsole of the helpers with one more function.
        function Invoke-CycleOnConsole {
            param([string]$Name, [string]$Arguments, [object[]]$Answers = @(), [string]$More = '')
            $text = [IO.File]::ReadAllText($script:Script)
            $i = $text.LastIndexOf('Initialize-UiStyle -Off:$NoColor')
            if ($i -lt 0) { throw 'the main entry of UAG-Automated-Deploy.ps1 was not found' }
            $dir = Join-Path $script:Work "copy-$Name"; $null = New-Item -ItemType Directory -Path $dir -Force
            $copy = Join-Path $dir 'UAG-Automated-Deploy.ps1'
            [IO.File]::WriteAllText($copy, $text.Substring(0, $i) + $script:ConsoleInject + "`n" + $script:EInject + "`n" + $text.Substring($i), [Text.UTF8Encoding]::new($true))
            $q = "`$global:Answers = [System.Collections.Generic.Queue[object]]::new()`n`$global:AnswerEnds = 0`n"
            foreach ($a in $Answers) {
                if ([string]$a -like 'SECURE:*') { $q += "`$global:Answers.Enqueue((ConvertTo-SecureString '$(([string]$a).Substring(7))' -AsPlainText -Force))`n" }
                else { $q += "`$global:Answers.Enqueue('$a')`n" }
            }
            $dump = "`$global:Calls | Out-File '$($script:Work)/calls-$Name.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-$Name.json'"
            $tmp = Join-Path $dir 'run.ps1'
            [IO.File]::WriteAllText($tmp, "$($script:EPrelude)`n$More`n$q`n& '$copy' $Arguments; `$code = `$LASTEXITCODE; $dump; Write-Host `"ANSWERS-LEFT: `$(`$global:Answers.Count)`"; exit `$code", [Text.UTF8Encoding]::new($false))
            Push-Location -LiteralPath $script:Work
            try { $out = '' | & pwsh -NoLogo -NoProfile -File $tmp 2>&1 | ForEach-Object { "$_" }; $code = $LASTEXITCODE } finally { Pop-Location }
            # Debugging aid, as in the helpers: the console of every run in the folder named by UAG_TEST_DEBUG_DIR.
            if ($env:UAG_TEST_DEBUG_DIR) {
                $null = New-Item -ItemType Directory -Path $env:UAG_TEST_DEBUG_DIR -Force
                [IO.File]::WriteAllText((Join-Path $env:UAG_TEST_DEBUG_DIR "fix0103-$Name.txt"), "exit $code`nargs: $Arguments`n`n" + ($out -join "`n"))
            }
            $callsFile = Join-Path $script:Work "calls-$Name.txt"
            return [pscustomobject]@{ Lines = @($out); Output = ($out -join "`n"); Flat = (Flat $out); ExitCode = $code
                                      Calls = @(if (Test-Path -LiteralPath $callsFile) { Get-Content -LiteralPath $callsFile }) }
        }
        function IndexOfCall([object[]]$Calls, [string]$Pattern, [switch]$Last) {
            $hit = -1
            for ($i = 0; $i -lt $Calls.Count; $i++) { if ([string]$Calls[$i] -match $Pattern) { $hit = $i; if (-not $Last) { break } } }
            return $hit
        }
    }
    It 'dry run: the plan says once where the sign-ins are asked for; the tables are headed Name; nothing is contacted and nobody signs in' {
        $r = Invoke-CycleOnConsole -Name 'dry' -Arguments "-Mode Cycle -Workbook '$($script:Work)/saml.csv' $($script:EArgs) -OutputRoot '$($script:EOut)-dry' -InPlace -ImportAfterDeploy -RetireOld"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        @($r.Lines | Where-Object { $_ -match 'SAML rows:' }).Count | Should -Be 1 -Because 'said once, under the Blocks table'
        $r.Flat | Should -Match 'SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of every block\.'
        $r.Flat | Should -Not -Match 'may open again for an expired session'
        $blocks = [array]::IndexOf($r.Lines, '  Blocks:'); $children = @($r.Lines | Where-Object { $_ -match '^\s+Children:' })[0]
        ([array]::IndexOf($r.Lines, @($r.Lines | Where-Object { $_ -match 'SAML rows:' })[0])) | Should -BeGreaterThan $blocks
        ([array]::IndexOf($r.Lines, @($r.Lines | Where-Object { $_ -match 'SAML rows:' })[0])) | Should -BeLessThan ([array]::IndexOf($r.Lines, $children))
        # The first column of the vCenter and In place tables is headed Name; a fresh run has no Now column and no
        # resume table.
        $r.Lines | Should -Contain '  Name  New VM   Name free  Old VM       Old VM state'
        $r.Lines | Should -Contain '  Name  Old VM  New VM   Addresses'
        $r.Flat | Should -Not -Match 'Resume: where each row stands'
        # The Children line: its reasons behind 'Why:', no pair of parentheses inside another.
        $r.Flat | Should -Match ('Children: one after the other in this console\. Why: -ThrottleLimit not given \(the default keeps a cycle in this console\)' + $(if ($IsWindows) { '' } else { '; separate windows need Windows' }) + '\. Every other step runs in this console\.')
        $r.Flat | Should -Match 'DRY RUN: nothing was created, nothing was sent to any appliance'
        @($r.Calls | Where-Object { $_ -match 'SIGNIN|-adm\.example\.test|/power' }).Count | Should -Be 0 -Because 'a dry run signs in nowhere and contacts no appliance'
        $r.Output | Should -Not -Match 'UAG local admin'
    }
    It 'with no console the run stops before its first block, as the prologue did: nothing exported, nothing shut down' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:EPrelude -Arguments "-Mode Cycle -Workbook '$($script:Work)/saml.csv' $($script:EArgs) -OutputRoot '$($script:EOut)-nocon' -InPlace -ImportAfterDeploy -Apply -Force $($script:EPw); `$global:Calls | Out-File '$($script:Work)/calls-nocon.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        ($r.Output -replace '\s+', ' ') | Should -Match 'ERROR: 2 row\(s\) use AuthMode SAML: the browser login needs a console; run the script interactively, or set those rows to JWT with the local admin enabled'
        $r.Output | Should -Not -Match 'Block 1 of 2'
        @(Get-Content (Join-Path $script:Work 'calls-nocon.txt') | Where-Object { $_ -match '-adm\.example\.test|/power|/guest/' }).Count | Should -Be 0
    }
    It 'apply, every row SAML, two blocks: the sign-ins of block 1, block 1, the sign-ins of block 2, block 2; no local admin prompt; check 7 says why' {
        $r = Invoke-CycleOnConsole -Name 'apply' -Arguments "-Mode Cycle -Workbook '$($script:Work)/saml.csv' $($script:EArgs) -OutputRoot '$($script:EOut)' -InPlace -ImportAfterDeploy -RetireOld -Apply -Force $($script:EPw)"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $script:ERun = (Get-ChildItem (Join-Path $script:EOut 'runs') | Select-Object -First 1).FullName
        # Nobody is asked for a credential no row reads.
        $r.Output | Should -Not -Match 'UAG local admin'
        $r.Output | Should -Not -Match '<<' -Because 'nothing was asked at the keyboard'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        # On the console: the sub-heading of each block inside its section, before its export.
        $at = foreach ($t in 'Block 1 of 2 (pair A): UAG5', 'Sign-ins of block 1 (1 SAML row, right before the exports of the block)', '[(row UAG5)] browser login for UAG5 (uag5-adm.example.test:9443)', '[1/2] UAG5 export (block 1, 1 of 1)',
                             '[done] UAG5: in service', 'Block 1 done: 1 in service', 'Block 2 of 2 (pair B): UAG6', 'Sign-ins of block 2 (1 SAML row, right before the exports of the block)',
                             '[(row UAG6)] browser login for UAG6 (uag6-adm.example.test:9443)', '[2/2] UAG6 export (block 2, 1 of 1)', '[done] UAG6: in service', 'Block 2 done: 1 in service') { $r.Flat.IndexOf($t) }
        $at | ForEach-Object { $_ | Should -BeGreaterThan -1 }
        ($at -join ',') | Should -Be (($at | Sort-Object) -join ',') -Because 'the sign-ins of a block come right before its own exports'
        $r.Flat | Should -Not -Match 'Sign-ins -+ SAML login' -Because 'no sign-in before the first block'
        # On the wire: each sign-in right before the first call to its appliance, the second one after block 1 has
        # ended.
        $c = $r.Calls
        @($c | Where-Object { $_ -like 'SIGNIN *' }) | Should -Be @('SIGNIN uag5-adm.example.test', 'SIGNIN uag6-adm.example.test') -Because 'one sign-in per old appliance, none twice'
        $sign5 = IndexOfCall $c '^SIGNIN uag5-adm'; $first5 = IndexOfCall $c '^GET https://uag5-adm'; $last5 = IndexOfCall $c '192\.0\.2\.50/favicon\.ico' -Last
        $sign6 = IndexOfCall $c '^SIGNIN uag6-adm'; $first6 = IndexOfCall $c '^(GET|POST|PUT) https://uag6-adm'
        $sign5 | Should -BeLessThan $first5; ($first5 - $sign5) | Should -Be 1 -Because 'nothing lies between the sign-in of block 1 and its export'
        $last5 | Should -BeLessThan $sign6 -Because 'the sign-in of block 2 waits for the end of block 1'
        $sign6 | Should -BeLessThan $first6; ($first6 - $sign6) | Should -Be 1
        @($c | Where-Object { $_ -match '^POST https://uag[56]-adm[^ ]*/rest/v1/jwt/login' -and [array]::IndexOf($c, $_) -lt $first5 }).Count | Should -Be 0
        # The export of a SAML row uses its browser session, never a local login.
        $shut5 = IndexOfCall $c 'vm-5/guest/power\?action=shutdown'
        @($c | Select-Object -First $shut5 | Where-Object { $_ -match 'jwt/login' }).Count | Should -Be 0 -Because 'no JWT login reaches an old appliance of a SAML row'
        # The second verification after the import.
        $r.Flat | Should -Match ([regex]::Escape("[not run] 7. configuration against the INI: not compared after an import (the live configuration is the export's; the import's read-back is its comparison)"))
        $r.Output | Should -Not -Match 'no IniFile on the row'
        $s5 = Get-Content (Join-Path $script:ERun 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $s5.state | Should -Be 'done'
        $s5.steps.verify2.detail | Should -Match "^every check passed \(\d+ ok\); check 7 \(configuration against the INI\) not compared after an import \(the live configuration is the export's; the import's read-back is its comparison\)$"
        ((Get-Content (Join-Path $script:ERun 'verify' 'UAG5' 'second' 'checks.json') -Raw | ConvertFrom-Json).checks | Where-Object number -eq 7).detail | Should -Match '^not compared after an import'
        (Import-Csv (Join-Path $script:ERun 'results.csv') | Where-Object { $_.Name -eq 'UAG5' -and $_.Step -eq 'verify2' }).Detail | Should -Match 'check 7 \(configuration against the INI\) not compared after an import'
        (Get-Content (Join-Path $script:ERun 'state' 'UAG6.json') -Raw | ConvertFrom-Json).state | Should -Be 'done'
        # Whose release the line of the export reads.
        $r.Flat | Should -Match 'release of the appliance being replaced: 26\.09\.0; the OVA of its replacement: 26\.09'
        $r.Flat | Should -Not -Match '\[resume\]' -Because 'a fresh run has no resume line'
        $log = Get-Content (Join-Path $script:ERun 'run.log') -Raw
        $log | Should -Match 'start mode=Cycle user=saml rows=2 resume=False saml=per-block'
        $log | Should -Match 'cycle block 1 sign-ins rows=UAG5 sessions=1'
        $log | Should -Match 'cycle block 2 sign-ins rows=UAG6 sessions=1'
        foreach ($f in (Get-ChildItem $script:ERun -Recurse -File)) { foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'UemPw1234', 'tok-e2e') { (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)" } }
    }
    It 'a JWT row with its export ahead brings the prompt, once; a block never started asks for no sign-in' {
        # UAG7 (JWT) is the first block; the stub knows no uag7-adm, so its export fails and the run stops before block 2.
        # A stand-in package of its own: the apply above left its replacements in the other one, where the stub vCenter finds them.
        $pkg = Join-Path $script:Work 'epkg-mixed'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $r = Invoke-CycleOnConsole -Name 'mixed' -More "`$global:FakePkg = '$pkg'" -Arguments "-Mode Cycle -Workbook '$($script:Work)/mixed.csv' $($script:EArgs.Replace($script:EPkg, $pkg)) -OutputRoot '$($script:EOut)-mixed' -InPlace -Apply -Force $($script:EPw)" -Answers @('', 'SECURE:Sup3rSecretPw!')
        $r.ExitCode | Should -Be 1 -Because $r.Output
        @([regex]::Matches($r.Output, 'UAG local admin of the appliances being replaced \(the new ones use the deploy admin password\)')).Count | Should -Be 1
        $r.Flat | Should -Match 'User name \[admin\]: <<>> Password for user admin: <<secret>>'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Flat.IndexOf('UAG local admin of the appliances being replaced') | Should -BeLessThan $r.Flat.IndexOf('Block 1 of 2 (pair A): UAG7') -Because 'one prompt per credential, before any block'
        @($r.Calls | Where-Object { $_ -match '^POST https://uag7-adm[^ ]*/rest/v1/jwt/login' }).Count | Should -Be 1 -Because 'the JWT row logs in with the credential typed'
        $r.Flat | Should -Match '\[FAILED\] export of UAG7'
        $r.Flat | Should -Match 'block 1 stops the run at UAG7 \(failed\); the later blocks are not attempted'
        $r.Flat | Should -Match '\[2/2\] UAG5: not attempted'
        @($r.Calls | Where-Object { $_ -like 'SIGNIN *' }).Count | Should -Be 0 -Because 'the sign-ins of a block are asked for at its start, and block 2 never started'
        $r.Output | Should -Not -Match 'Sup3rSecretPw'
    }
    It 'a resume after an interrupted child says what is left: the table, the In place and Blocks tables, the counts; it signs in for block 2 only and prints no stale [resume] line' {
        $script:ERun | Should -Not -BeNullOrEmpty
        # The run folder of the apply above as a kill left it: UAG5 (block 1) with its child in flight after its shutdown, UAG6 (block 2) not started.
        $copy = Join-Path $script:Work 'resume-run'
        Copy-Item -LiteralPath $script:ERun -Destination $copy -Recurse; Protect-TestRunFolder -Path $copy
        $p5 = Join-Path $copy 'state' 'UAG5.json'
        $s5 = Get-Content $p5 -Raw | ConvertFrom-Json -Depth 20
        $s5.state = 'exported'
        foreach ($n in 'verify', 'import', 'verify2', 'cutover') { $s5.steps.PSObject.Properties.Remove($n) }
        foreach ($n in 'importPut', 'adminSaml') { if ($s5.PSObject.Properties[$n]) { $s5.PSObject.Properties.Remove($n) } }
        $s5.steps.deploy.result = 'running'; $s5.steps.deploy.at = (Get-Date).ToString('o'); $s5.steps.deploy.detail = 'launch pending'
        $s5 | Add-Member -NotePropertyName child -NotePropertyValue ([pscustomobject]@{ pid = 0; startedAt = (Get-Date).AddMinutes(-20).ToString('o'); timedOut = $false }) -Force
        [IO.File]::WriteAllText($p5, ($s5 | ConvertTo-Json -Depth 20))
        $p6 = Join-Path $copy 'state' 'UAG6.json'
        $s6 = Get-Content $p6 -Raw | ConvertFrom-Json -Depth 20
        [IO.File]::WriteAllText($p6, ([pscustomobject]@{ name = $s6.name; fqdn = $s6.fqdn; environment = $s6.environment; port = $s6.port; mode = 'Cycle'; state = 'pending'; updated = $s6.updated; steps = [pscustomobject]@{}; identity = $null; errors = @() } | ConvertTo-Json -Depth 20))
        foreach ($d in 'export/UAG6', 'deploy/UAG6', 'verify/UAG6', 'import/UAG6', 'verify/UAG5', 'import/UAG5') { Remove-Item -LiteralPath (Join-Path $copy $d) -Recurse -Force -ErrorAction SilentlyContinue }
        # In vCenter: the old UAG5 is off and its replacement runs; UAG6NEW does not exist yet.
        Remove-Item -LiteralPath (Join-Path $script:EPkg 'log-UAG6NEW.txt') -Force
        $r = Invoke-CycleOnConsole -Name 'resume' -More "`$global:Power['vm-5'] = 'POWERED_OFF'" -Arguments "-Resume '$copy' -NoAddressProbe -VCenterCredential `$vc -Apply $($script:EPw)" -Answers @('CYCLE 2')
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Output | Should -Not -Match 'UAG local admin' -Because 'every row is SAML'
        # 0.10.5: a row whose deployment is still to be judged or to run keeps the warnings of its INI.
        $r.Flat | Should -Match 'quiesceMode=true: the 26\.09 package honors it'
        $r.Flat | Should -Not -Match 'The INI warnings of \d row\(s\) deployed earlier'
        # The plan: the table of the resume first. The run and its start are named once above it, in one form.
        $r.Flat | Should -Match 'Resuming run .+?resume-run \(mode Cycle, started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\)'
        $r.Flat | Should -Match 'Resume: where each row stands and where this resume continues it, from the state files of the run: Name So far Continues at'
        $r.Lines | Should -Contain '  Name  So far                             Continues at'
        $r.Lines | Should -Contain '  UAG5  old VM off, replacement deploying  the judgment of its child, then the verification'
        $r.Lines | Should -Contain '  UAG6  not started                        export'
        [array]::IndexOf($r.Lines, '  Name  So far                             Continues at') | Should -BeLessThan ([array]::IndexOf($r.Lines, @($r.Lines | Where-Object { $_ -match '^\s+Cycle plan \(' })[0])) -Because 'a resume opens its plan with where each row continues'
        # In place: what is true now, and only the old VM still on is shut down.
        $r.Lines | Should -Contain '  Name  Old VM  New VM   Addresses                  Now'
        $r.Lines | Should -Contain '  UAG5  UAG5    UAG5NEW  192.0.2.50, 198.51.100.50  old VM off, replacement deploying'
        $r.Lines | Should -Contain '  UAG6  UAG6    UAG6NEW  192.0.2.60, 198.51.100.60  old VM on, no replacement'
        $r.Flat | Should -Match 'Now: as the state files of the run record it\. Each old VM still on \(UAG6\) is shut down after its export, when the console is free; its new VM is deployed on its addresses\.'
        $r.Flat | Should -Not -Match 'Each old VM is shut down after its export' -Because 'the sentence of a fresh run would shut UAG5 down a second time'
        # The blocks: no upload left in block 1; block 2 as on a fresh run; the sign-in remark names block 2 only.
        $r.Lines | Should -Contain '  1      A     UAG5  1 of 2                   5 min (no upload left)'
        $r.Lines | Should -Contain '  2      B     UAG6  1 of 2                   16 min'
        $r.Flat | Should -Match 'so somebody must be at the console at the start of block 2\.'
        # The confirmation: it continues a run, counts what is left, and says what the phrase counts.
        $r.Flat | Should -Match 'About to CONTINUE the run started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \(2 appliances in 2 blocks, the largest holds 1 row; 0 done\): uag5-adm\.example\.test -> UAG5NEW uag6-adm\.example\.test -> UAG6NEW Left for this resume: - CREATES 1 virtual machine \(UAG6NEW\) - SHUTS DOWN 1 appliance being replaced \(UAG6\) - IMPORTS the saved configuration into 2 new appliances \(UAG5NEW, UAG6NEW\) - puts 2 new appliances INTO SERVICE on the old addresses \(UAG5NEW, UAG6NEW\) The number in the phrase counts every selected row of the run \(2\), the rows already done included\.'
        $r.Flat | Should -Match "Type 'CYCLE 2' to continue \(anything else cancels\): <<CYCLE 2>>" -Because 'the phrase is computed as before'
        $r.Flat | Should -Not -Match 'About to REPLACE'
        $r.Flat | Should -Not -Match 'CREATES virtual machines'
        $r.Flat | Should -Not -Match 'SHUTS DOWN the appliances being replaced after their export'
        # The two [resume] lines.
        $r.Flat | Should -Match '\[resume\] no browser login for UAG5: past its export in place \(the old appliance is off, and its replacement has a sign-in of its own at its verification\)'
        $r.Flat | Should -Not -Match 'already finished'
        $r.Flat | Should -Match '\[1/2\] UAG5: \[OvfDeployed\] UAG5NEW \(judged from the transcript after an interrupted run\)'
        $r.Flat | Should -Not -Match 'deployed earlier in this run; the verification runs again' -Because 'UAG5 was judged by this process and UAG6 deployed by it: neither was deployed before it started'
        # The sign-ins: none for block 1, one for block 2 right before its export.
        $r.Flat | Should -Not -Match 'Sign-ins of block 1'
        @($r.Calls | Where-Object { $_ -like 'SIGNIN *' }) | Should -Be @('SIGNIN uag6-adm.example.test')
        $sign6 = IndexOfCall $r.Calls '^SIGNIN uag6-adm'; $last5 = IndexOfCall $r.Calls '192\.0\.2\.50/favicon\.ico' -Last
        $last5 | Should -BeLessThan $sign6
        # The run: no second upload for UAG5, one shutdown (UAG6), both rows in service.
        @($r.Calls | Where-Object { $_ -match 'vm-5/guest/power|vm-5/power\?action' }).Count | Should -Be 0 -Because 'the old UAG5 is off already'
        @($r.Calls | Where-Object { $_ -match 'vm-6/guest/power\?action=shutdown' }).Count | Should -Be 1
        $r.Output | Should -Not -Match 'FAKE uagdeploy: ini=.*UAG5NEW' -Because 'no child runs again for a replacement judged deployed'
        $r.Flat | Should -Match '\[done\] UAG5: in service'; $r.Flat | Should -Match '\[done\] UAG6: in service'
        $r.Flat | Should -Match 'Rows: 2 of 2 in service \(done\)'
        foreach ($n in 'UAG5', 'UAG6') { (Get-Content (Join-Path $copy 'state' "$n.json") -Raw | ConvertFrom-Json).state | Should -Be 'done' -Because $n }
        @(Get-ChildItem $copy -Recurse -Filter '*.launch.ini').Count | Should -Be 0
    }
    # 0.10.4, credentials by need (a resume): every replacement is
    # deployed and the old VMs are off, so a resume asks for no password of a deployment.
    It 'a resume with every replacement deployed asks for no root and no UEM password: the admin password once, to sign in to the new appliances (0.10.4)' {
        $script:ERun | Should -Not -BeNullOrEmpty
        # The run folder of the apply above with both rows right after their child: deployed, nothing verified.
        function Copy-RunDeployed([string]$Name) {
            $copy = Join-Path $script:Work $Name
            Copy-Item -LiteralPath $script:ERun -Destination $copy -Recurse; Protect-TestRunFolder -Path $copy
            foreach ($n in 'UAG5', 'UAG6') {
                $p = Join-Path $copy 'state' "$n.json"
                $s = Get-Content $p -Raw | ConvertFrom-Json -Depth 20
                $s.state = 'deployed'
                foreach ($k in 'verify', 'import', 'verify2', 'cutover') { $s.steps.PSObject.Properties.Remove($k) }
                foreach ($k in 'importPut', 'adminSaml') { if ($s.PSObject.Properties[$k]) { $s.PSObject.Properties.Remove($k) } }
                [IO.File]::WriteAllText($p, ($s | ConvertTo-Json -Depth 20))
                foreach ($d in "verify/$n", "import/$n") { Remove-Item -LiteralPath (Join-Path $copy $d) -Recurse -Force -ErrorAction SilentlyContinue }
            }
            return $copy
        }
        $script:CopyRunDeployed = ${function:Copy-RunDeployed}
        $copy = Copy-RunDeployed 'resume-deployed'
        $off = "`$global:Power['vm-5'] = 'POWERED_OFF'; `$global:Power['vm-6'] = 'POWERED_OFF'"
        $script:ENoPw = $script:EPw.Replace('-RootPassword $root -AdminPassword $admin -UemPassword $uem ', '')
        $script:ENoPw | Should -Not -Match 'Password' -Because 'this resume is given no password of a deployment'
        $r = Invoke-CycleOnConsole -Name 'resume-deployed' -More $off -Arguments "-Resume '$copy' -NoAddressProbe -VCenterCredential `$vc -Apply $($script:ENoPw)" -Answers @('CYCLE 2', 'SECURE:Sup3rSecretPw!')
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        # 0.10.5: the INI warnings of rows deployed already are not repeated; one line says so.
        $r.Flat | Should -Match 'The INI warnings of \d row\(s\) deployed earlier in this run are not repeated \(UAG5(, UAG6)?\): each INI was judged before its deployment\.'
        $r.Flat | Should -Not -Match 'quiesceMode=true: the 26\.09 package honors it' -Because 'the INI of UAG5 was judged when it was deployed'
        # The plan says what is asked for and what is not.
        $r.Flat | Should -Match 'Passwords: no deployment is left in this run, so no root and no UEM password is asked for; the admin password of the new appliances is asked for once, to sign in to UAG5NEW, UAG6NEW\.'
        $r.Flat | Should -Not -Match 'UEM sections in use'
        $r.Flat | Should -Not -Match 'handed to ovftool at launch through a launch copy'
        # 0.11.4: no child is left to run, so neither the plan nor the heading of a block says how children run.
        $r.Flat | Should -Not -Match 'Children:'
        $r.Flat | Should -Match 'Block 1 of 2 \(pair A\): UAG5' -Because 'the block still has its heading'
        # The prompts: the phrase and one password, typed once.
        $r.Flat | Should -Not -Match 'root password'
        $r.Flat | Should -Not -Match 'UEM console password'
        $r.Flat | Should -Not -Match 'Confirm '
        @([regex]::Matches($r.Flat, '<<secret>>')).Count | Should -Be 1
        $r.Flat | Should -Match 'admin password of the NEW appliances, as set at their deployment \(used to sign in to them\): <<secret>>'
        $r.Flat | Should -Match 'No deployment is left in this run: no root and no UEM password was asked for\. The admin password signs in to the new appliances already deployed\.'
        $r.Flat | Should -Not -Match 'Passwords captured once'
        # The run: no child, no shutdown, both rows verified, imported and in service.
        $r.Output | Should -Not -Match 'FAKE uagdeploy'
        @($r.Calls | Where-Object { $_ -match '/guest/power|/power\?action' }).Count | Should -Be 0
        @($r.Calls | Where-Object { $_ -like 'SIGNIN *' }).Count | Should -Be 0 -Because 'the old appliances are off, and the new ones answer with their local admin'
        $r.Flat | Should -Match '\[done\] UAG5: in service'; $r.Flat | Should -Match '\[done\] UAG6: in service'
        $r.Flat | Should -Match 'Rows: 2 of 2 in service \(done\)'
        foreach ($n in 'UAG5', 'UAG6') { (Get-Content (Join-Path $copy 'state' "$n.json") -Raw | ConvertFrom-Json).state | Should -Be 'done' -Because $n }
        $r.Output | Should -Not -Match 'Sup3rSecretPw'
        foreach ($f in (Get-ChildItem $copy -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'Sup3rSecretPw' -SimpleMatch -Quiet) | Should -BeFalse -Because "the password typed must not be in $($f.FullName)" }
    }
    It 'the same resume with no console: the admin password given is enough, no root and no UEM password is demanded; without it the run stops before any step (0.10.4)' {
        $script:CopyRunDeployed | Should -Not -BeNullOrEmpty
        $copy = & $script:CopyRunDeployed 'resume-deployed-nocon'
        $off = "`$global:Power['vm-5'] = 'POWERED_OFF'; `$global:Power['vm-6'] = 'POWERED_OFF'"
        $bare = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:EPrelude + "`n" + $off) -Arguments "-Resume '$copy' -NoAddressProbe -VCenterCredential `$vc -Apply -Force $($script:ENoPw); `$global:Calls | Out-File '$($script:Work)/calls-nocon-bare.txt'" -WorkingDirectory $script:Work
        $bare.ExitCode | Should -Not -Be 0 -Because $bare.Output
        ($bare.Output -replace '\s+', ' ') | Should -Match 'No admin password: pass it as a SecureString parameter or a secret name when the session cannot prompt'
        ($bare.Output -replace '\s+', ' ') | Should -Not -Match 'No root password'
        @(Get-Content (Join-Path $script:Work 'calls-nocon-bare.txt') | Where-Object { $_ -match '-adm\.example\.test|/power|/guest/' }).Count | Should -Be 0 -Because 'the run stops before any step'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:EPrelude + "`n" + $off) -Arguments "-Resume '$copy' -NoAddressProbe -VCenterCredential `$vc -Apply -Force -AdminPassword `$admin $($script:ENoPw)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'No deployment is left in this run: no root and no UEM password was asked for\.'
        $flat | Should -Match 'Rows: 2 of 2 in service \(done\)'
        $r.Output | Should -Not -Match 'FAKE uagdeploy'
    }
}
