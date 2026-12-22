# UAG-Automated-Deploy.ps1 0.10.3: no secret in
# console.log, errors.log and summary.txt, and no step skipped or
# repeated. Each case with its test here: a typed answer holding a password
# with a blank; a password typed at the question for the user name; the
# transcript of a child left running read in Deploy mode; held entries of the
# error log not masked again; a transcript only touched later judged again; a
# deploy record stamped by a clock behind; advice which did not fit the state.
# Made-up secrets and names under example.test; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0103-review-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
    function St([hashtable]$h) { return ([pscustomobject]$h | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    function New-Row {
        return [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
    }
    function New-Run([string]$Name) { return (Initialize-UagRun -OutputRoot (Join-Path $script:Work $Name) -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @((New-Row)) -Parameters @{}) }
    function Start-TestConsoleLog([string]$Name) {
        $file = Join-Path $script:Work $Name
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        return $file
    }
    function Read-ConsoleLog([string]$File) { Close-UiConsoleLog; return @([IO.File]::ReadAllLines($File)) }
    $now = Get-Date
    $script:A = $now.AddMinutes(-40).ToString('o'); $script:B = $now.AddMinutes(-30).ToString('o'); $script:C = $now.AddMinutes(-20).ToString('o'); $script:D = $now.AddMinutes(-10).ToString('o')
}
AfterAll { try { Close-UiConsoleLog } catch { $null = $_ }; Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'a typed answer with a password inside is never logged, a blank in the password or not' {
    It 'an address with a password, and a sentence naming a locator with one, are not logged' {
        $not = '(not logged: the answer has a colon before an @, as a password inside an address has)'
        (ConvertTo-UiLoggedAnswer -Answer 'administrator:Pr0be-S3cret!@vcenter.example.test') | Should -Be $not
        (ConvertTo-UiLoggedAnswer -Answer 'administrator:Pr0be S3cret!@vcenter.example.test') | Should -Be $not -Because 'a password may hold a blank'
        (ConvertTo-UiLoggedAnswer -Answer 'the ova is at https://u:Pr0be S3cret!@h.example.test/x.ova') | Should -Be $not
        (ConvertTo-UiLoggedAnswer -Answer 'https://u:Pr0be S3cret!@h.example.test/x.ova') | Should -Be $not
    }
    It 'one locator with no blank keeps its host and hides its user information; a plain answer is logged as typed' {
        (ConvertTo-UiLoggedAnswer -Answer 'https://u:Pr0be-S3cret!@h.example.test/x.ova') | Should -Be 'https://***@h.example.test/x.ova'
        (ConvertTo-UiLoggedAnswer -Answer 'https://files.example.test/uag.ova') | Should -Be 'https://files.example.test/uag.ova'
        (ConvertTo-UiLoggedAnswer -Answer 'C:\Deploy\uags.xlsx') | Should -Be 'C:\Deploy\uags.xlsx'
        (ConvertTo-UiLoggedAnswer -Answer 'administrator@vsphere.local') | Should -Be 'administrator@vsphere.local'
        (ConvertTo-UiLoggedAnswer -Answer 'vcenter.example.test:443') | Should -Be 'vcenter.example.test:443'
        (ConvertTo-UiLoggedAnswer -Answer 'yes') | Should -Be 'yes'
    }
}

Describe 'the lines of a credential prompt reach the log only once its password is a registered secret' {
    It 'lines kept back pass the mask again when they are let go, in their order' {
        $file = Start-TestConsoleLog 'defer-console.log'
        Write-UiConsoleLogLine -Line 'before the prompt' -Relay $false
        Enter-UiConsoleLogDefer
        Write-UiConsoleLogLine -Line '  User name [admin]: Pr0be-A2-S3cret!' -Relay $false
        Write-UiConsoleLogLine -Line '  Password for user Pr0be-A2-S3cret!: (hidden)' -Relay $false
        @([IO.File]::ReadAllLines($file) | Where-Object { $_ -match 'User name' }).Count | Should -Be 0 -Because 'nothing of the prompt is in the file yet'
        Register-Secret 'Pr0be-A2-S3cret!'
        Exit-UiConsoleLogDefer
        Write-UiConsoleLogLine -Line 'after the prompt' -Relay $false
        $lines = Read-ConsoleLog $file
        ($lines -join "`n") | Should -Not -Match 'Pr0be-A2'
        $i = [array]::IndexOf($lines, 'before the prompt')
        $lines[$i + 1] | Should -Match '^  User name \[admin\]: \*+$'
        $lines[$i + 2] | Should -Match '^  Password for user \*+: \(hidden\)$'
        $lines[$i + 3] | Should -Be 'after the prompt'
    }
    It 'Read-UiCredential keeps its two questions back, registers the password and lets them go' {
        $file = Start-TestConsoleLog 'cred-console.log'
        # The person types the password at the question for the user name, then again as the password.
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString)
            if ($AsSecureString) { Write-UiConsoleLogPrompt -Text ('  ' + $Prompt) -Answer '' -Secret; return (ConvertTo-SecureString 'Pr0be-Slip-S3cret!' -AsPlainText -Force) }
            Write-UiConsoleLogPrompt -Text ('  ' + $Prompt) -Answer 'Pr0be-Slip-S3cret!'
            return 'Pr0be-Slip-S3cret!'
        }
        $cred = $null
        $null = Out-Lines { $script:CredOut = Read-UiCredential -Message 'UAG local admin' -UserName 'admin' }
        $cred = $script:CredOut
        $cred.UserName | Should -Be 'Pr0be-Slip-S3cret!'
        (Protect-Text 'x Pr0be-Slip-S3cret! y') | Should -Not -Match 'Pr0be-Slip' -Because 'the password is registered by the prompt itself'
        $lines = Read-ConsoleLog $file
        ($lines -join "`n") | Should -Not -Match 'Pr0be-Slip'
        @($lines | Where-Object { $_ -match '^  User name \[admin\]: \*+$' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -match 'Password for user \*+: \(hidden\)$' }).Count | Should -Be 1
    }
    It 'a prompt given up before its password logs none of its answers, says so in one line, and keeps nothing back' {
        $file = Start-TestConsoleLog 'cred2-console.log'
        # The slip, then Enter at the password: no password is registered, so nothing could mask the entry.
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString)
            if ($AsSecureString) { return $null }
            Write-UiConsoleLogPrompt -Text ('  ' + $Prompt) -Answer 'Pr0be-GivenUp-S3cret!'
            return 'Pr0be-GivenUp-S3cret!'
        }
        $null = Out-Lines { $script:CredOut = Read-UiCredential -Message 'vCenter' -UserName 'administrator@vsphere.local' }
        $script:CredOut | Should -BeNullOrEmpty
        $script:UiLog['Defer'] | Should -BeNullOrEmpty
        Write-UiConsoleLogLine -Line 'the run goes on' -Relay $false
        $lines = Read-ConsoleLog $file
        ($lines -join "`n") | Should -Not -Match 'Pr0be-GivenUp'
        @($lines | Where-Object { $_ -match 'User name' }).Count | Should -Be 0
        @($lines | Where-Object { $_ -eq '  (a credential prompt was given up before its password; its answers are not logged)' }).Count | Should -Be 1
        $lines[-1] | Should -Be 'the run goes on'
    }
}

Describe 'a child left running after its time is never read and never told to resume at once' {
    BeforeAll {
        $script:Run = Join-Path $script:Work 'run-a3'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Run 'deploy/UAG1') -Force
        $script:Tr = Join-Path $script:Run 'deploy/UAG1/UAG1NEW.transcript.txt'
        [IO.File]::WriteAllLines($script:Tr, @('Error: the appliance refused the admin password Pr0be-A3-S3cret! of the run'), [System.Text.UTF8Encoding]::new($false))
        $script:TimedOut = St @{ name = 'UAG1'; fqdn = 'uag1-adm.example.test'; state = 'failed'; errors = @(); child = @{ pid = 4242; startedAt = $script:A; timedOut = $true }
                                 steps = [ordered]@{ deploy = @{ result = 'failed'; at = $script:B; detail = 'still running after 120 min (pid 4242); left running'; files = @($script:Tr) } } }
    }
    It 'Deploy mode: action needed, no line of the transcript, the advice to let the child end and to look at the VM' {
        $s = Get-UagRowStanding -Mode 'Deploy' -State $script:TimedOut -RunDir $script:Run
        $s.Standing | Should -Be 'actionNeeded'
        $s.Step | Should -Be 'deploy'
        @($s.Says).Count | Should -Be 0
        $text = (@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Deploy' -RunDir $script:Run -Width 200 | ForEach-Object { [string]$_.Text }) -join "`n")
        $text | Should -Not -Match 'Pr0be-A3'
        $text | Should -Not -Match 'Says:'
        $text | Should -Match 'UAG1: action needed at deploy'
        $text | Should -Match 'let the child end \(its window runs on\); a resume of a Deploy run does not judge it'
        $text | Should -Match 'check the appliance with -Mode Verify'
        $text | Should -Not -Match 'fix the cause, then resume'
    }
    It 'a plain failed child of Deploy mode keeps its standing and its lines' {
        $plain = St @{ name = 'UAG1'; fqdn = 'uag1-adm.example.test'; state = 'failed'; errors = @(); child = @{ pid = 4242; startedAt = $script:A; timedOut = $false }
                       steps = [ordered]@{ deploy = @{ result = 'failed'; at = $script:B; detail = 'exit code 1'; files = @($script:Tr) } } }
        $s = Get-UagRowStanding -Mode 'Deploy' -State $plain -RunDir $script:Run
        $s.Standing | Should -Be 'failed'
        @($s.Says).Count | Should -Be 1
    }
}

Describe 'an entry of the error log held from before its file passes the mask again' {
    BeforeEach { $script:PathWas = $script:ErrorPath; $script:ErrorPath = $null; $script:ErrorHeld = $null; $script:ErrorPathDefault = $false }
    AfterEach { $script:ErrorPath = $script:PathWas; $script:ErrorHeld = $null; $script:ErrorPathDefault = $false }
    It 'a secret registered after the entry was raised is masked in the file' {
        $run = Join-Path $script:Work 'run-a4'; $null = New-Item -ItemType Directory -Path $run -Force
        $script:ErrorHeld = [System.Collections.Generic.List[string]]::new()
        $null = Out-Lines { Write-ErrorEntry -Message '[warn] row 2 [UAG1]: a value Pr0be-A4-S3cret! in a line raised early' -Stage 'validation' -Quiet }
        Register-Secret 'Pr0be-A4-S3cret!'
        Open-UagErrorLog -RunDir $run
        $text = Get-Content -LiteralPath (Join-Path $run 'errors.log') -Raw
        $text | Should -Not -Match 'Pr0be-A4'
        $text | Should -Match '\[ERROR\] \[validation\] \[warn\] row 2 \[UAG1\]: a value \*+ in a line raised early'
    }
}

Describe 'a transcript only touched later does not have a row with a verdict judged again' {
    It 'no evidence for a deploy step ok, whatever the time of the transcript; a failed step with a newer transcript is still judged' {
        $row = New-Row
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        $run = New-Run 'out-b1'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $t = Join-Path $dir "$(ConvertTo-UagFileToken -Value $plan.VmName).transcript.txt"
        [IO.File]::WriteAllText($t, "UAG virtual appliance $($plan.VmName) deployed successfully`n")
        $null = Write-UagState -RunDir $run -Row $row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'deployed'
        (Get-Item -LiteralPath $t).LastWriteTime = (Get-Date).AddMinutes(30)
        Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run | Should -BeNullOrEmpty -Because 'the deploy step holds the verdict ok'
        $null = Write-UagState -RunDir $run -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'exit code 1'
        (Get-Item -LiteralPath $t).LastWriteTime = (Get-Date).AddMinutes(30)
        (Get-UagChildEvidence -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run).Form | Should -Be 3
    }
}

Describe 'the records of the replacement before are marked where the replacement changes, with no clock involved' {
    It 'marks verify, import, verify2 and cutover as superseded, keeps their time and files, clears the accepted PUT, and does so once' {
        $row = New-Row
        $run = New-Run 'out-b2'
        foreach ($s in 'export', 'shutdown', 'deploy', 'verify', 'import') { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail "the $s of the first VM" -Files @() }
        $null = Write-UagState -RunDir $run -Row $row -State 'failed' -Step 'verify2' -Result 'failed' -Detail 'the second verification of the first VM' -Extra @{ importPut = @{ at = (Get-Date).ToString('o'); status = 200 } }
        $before = Get-UagState -RunDir $run -Name 'UAG1'
        $changed = @(Close-UagReplacementRecords -RunDir $run -Row $row -Why 'a child was launched again')
        $changed | Should -Be @('verify', 'import', 'verify2', 'importPut')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        foreach ($s in 'verify', 'import', 'verify2') { [string]$st.steps.$s.result | Should -Be 'superseded' }
        [string]$st.steps.verify.detail | Should -Be 'recorded for the replacement before this one (a child was launched again); not counted, the step runs again. It was ok: the verify of the first VM'
        [string]$st.steps.verify2.detail | Should -Match 'It was failed: the second verification of the first VM$'
        ([datetime]$st.steps.verify.at).ToUniversalTime() | Should -Be ([datetime]$before.steps.verify.at).ToUniversalTime()
        foreach ($s in 'export', 'shutdown', 'deploy') { [string]$st.steps.$s.result | Should -Be 'ok' }
        $st.importPut | Should -BeNullOrEmpty
        @(Close-UagReplacementRecords -RunDir $run -Row $row -Why 'again').Count | Should -Be 0 -Because 'nothing is left to mark'
        @(Close-UagReplacementRecords -RunDir $run -Row ([pscustomobject]@{ Name = 'NoSuchRow' })).Count | Should -Be 0
    }
    It 'a deploy record stamped by a clock behind the earlier records no longer makes them count for the new VM' {
        $row = New-Row
        $run = New-Run 'out-b2-clock'
        # verify at 10:10 and import at 10:15 for the first VM; the new child's record is stamped 10:12 by a clock behind.
        $p = Get-UagStatePath -RunDir $run -Name 'UAG1'
        $null = Write-UagState -RunDir $run -Row $row -State 'verified' -Step 'export' -Result 'ok' -Detail 'x'
        $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json -Depth 20
        $day = (Get-Date).Date.AddDays(-1)
        $s.steps | Add-Member -NotePropertyName 'verify' -NotePropertyValue ([pscustomobject]@{ result = 'ok'; at = $day.AddHours(10).AddMinutes(10).ToString('o'); detail = 'first VM'; files = @() })
        $s.steps | Add-Member -NotePropertyName 'import' -NotePropertyValue ([pscustomobject]@{ result = 'ok'; at = $day.AddHours(10).AddMinutes(15).ToString('o'); detail = 'first VM'; files = @() })
        [IO.File]::WriteAllText($p, ($s | ConvertTo-Json -Depth 20))
        # The launch marks the records first, then the child's record arrives with the earlier time.
        $null = Close-UagReplacementRecords -RunDir $run -Row $row -Why 'a child was launched again'
        $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json -Depth 20
        $s.steps | Add-Member -NotePropertyName 'deploy' -NotePropertyValue ([pscustomobject]@{ result = 'ok'; at = $day.AddHours(10).AddMinutes(12).ToString('o'); detail = 'second VM'; files = @() })
        [IO.File]::WriteAllText($p, ($s | ConvertTo-Json -Depth 20))
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        (Test-UagStepOk -State $st -Step 'verify') | Should -BeFalse
        (Test-UagStepOk -State $st -Step 'import') | Should -BeFalse -Because 'the import of the first VM is older than nothing by the clock, and still not the new VM''s'
        $standing = Get-UagCycleRowStanding -State $st -InPlace $true -ImportAfterDeploy $true
        $standing.Next | Should -Be 'verify'
        $standing.ImportLeft | Should -BeTrue
    }
}

Describe 'the advice of What failed fits the state' {
    BeforeAll { $script:RunC = Join-Path $script:Work "run c o'brien"; $null = New-Item -ItemType Directory -Path (Join-Path $script:RunC 'state') -Force }
    It 'a row failed past its shutdown says the old VM is off' {
        $st = St @{ name = 'UAG1'; fqdn = 'uag1-adm.example.test'; state = 'failed'; errors = @()
                    steps = [ordered]@{ export = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }; shutdown = @{ result = 'ok'; at = $script:B; detail = ''; files = @() }
                                         deploy = @{ result = 'ok'; at = $script:C; detail = ''; files = @() }; verify2 = @{ result = 'failed'; at = $script:D; detail = 'check 4 failed'; files = @() } } }
        $s = Get-UagRowStanding -Mode 'Cycle' -State $st -RunDir $script:RunC
        $s.Standing | Should -Be 'failed'
        [string]$s.OldVm | Should -Match '^powered off by this run'
        (@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Cycle' -RunDir $script:RunC -Width 200 | ForEach-Object { [string]$_.Text }) -join "`n") | Should -Match 'Old VM:\s+powered off by this run'
        # A failed child with its old VM powered on again has no such line.
        $back = St @{ name = 'UAG1'; fqdn = 'uag1-adm.example.test'; state = 'failed'; errors = @()
                      steps = [ordered]@{ shutdown = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }; deploy = @{ result = 'failed'; at = $script:B; detail = 'exit code 1'; files = @() }
                                           restore = @{ result = 'ok'; at = $script:C; detail = 'powered on again'; files = @() } } }
        [string](Get-UagRowStanding -Mode 'Cycle' -State $back -RunDir $script:RunC).OldVm | Should -BeNullOrEmpty
    }
    It 'an import which did not settle goes on at the import, never at the second verification' {
        $s = [pscustomobject]@{ Name = 'UAG1'; Fqdn = ''; Standing = 'review'; State = 'importedWithDifferences'; Step = 'import'; StepResult = 'notSettled'; Reason = 'the services did not settle'; File = ''; Restore = ''; OldVm = ''; LastStep = 'import'; LastResult = 'notSettled'; Says = @() }
        $text = (@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Cycle' -RunDir $script:RunC -Width 300 | ForEach-Object { [string]$_.Text }) -join "`n")
        $text | Should -Match 'the row goes on at its import, with the settle poll and the read-back; the PUT the appliance accepted is not sent a second time'
        $text | Should -Not -Match 'goes on at the second verification'
        $s.StepResult = 'differences'
        (@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Cycle' -RunDir $script:RunC -Width 300 | ForEach-Object { [string]$_.Text }) -join "`n") | Should -Match 'the resume is the go-ahead, and the row goes on at the second verification'
    }
    It 'the rollback command of an Import row runs as printed, a quote in the folder and a blank in the name included' {
        $s = [pscustomobject]@{ Name = 'UAG 1 (DMZ)'; Fqdn = ''; Standing = 'failed'; State = 'failed'; Step = 'import'; StepResult = 'failed'; Reason = 'HTTP 500'; File = ''; Restore = ''; OldVm = ''; LastStep = 'import'; LastResult = 'failed'; Says = @() }
        $text = ((@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Import' -RunDir $script:RunC -Width 400 -NoResume | ForEach-Object { [string]$_.Text }) -join ' ') -replace '\s+', ' ')
        $m = [regex]::Match($text, '(-Mode Import -FromRun .* -Apply)\.')
        $m.Success | Should -BeTrue
        $errors = $null; $tokens = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput("x $($m.Groups[1].Value)", [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0 -Because 'the command parses as printed'
        $strings = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.StringConstantType -eq 'SingleQuoted' }, $true) | ForEach-Object { $_.Value })
        $strings | Should -Contain $script:RunC
        $strings | Should -Contain 'UAG 1 (DMZ)'
    }
    It 'a state file which cannot be read is a row needing action, never a row left out' {
        $run = New-Run 'out-c6'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'done' -Step 'cutover' -Result 'ok' -Detail 'in service'
        [IO.File]::WriteAllText((Join-Path $run 'state/UAG9.json'), '{ this is not JSON')
        $all = @(Get-UagRunStandings -RunDir $run -Mode 'Cycle')
        $all.Count | Should -Be 2
        $bad = @($all | Where-Object { $_.Name -eq 'UAG9' })
        $bad.Count | Should -Be 1
        $bad[0].Standing | Should -Be 'actionNeeded'
        $text = (@(Get-UagWhatFailedLines -Standings $all -Mode 'Cycle' -RunDir $run -Width 300 | ForEach-Object { [string]$_.Text }) -join "`n")
        $text | Should -Match 'UAG9: action needed'
        $text | Should -Match 'the state file of this row cannot be read'
        $text | Should -Match 'Open:\s+state[\\/]UAG9\.json'
    }
}

Describe 'The results files are written one whatever became of the other' {
    It 'results.json is written although results.csv cannot be, and the caller hears of the failure' {
        $run = Join-Path $script:Work 'run-results'; $null = New-Item -ItemType Directory -Path $run -Force
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'results.csv') -Force   # a file cannot be written where a folder is
        $rows = @([pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Step = 'export'; Result = 'ok'; DurationSec = 1.5; Files = @(); Detail = 'x'; Timestamp = (Get-Date -Format 's') })
        { Write-UagResults -RunDir $run -Results $rows } | Should -Throw
        $json = Get-Content -LiteralPath (Join-Path $run 'results.json') -Raw | ConvertFrom-Json
        [string]@($json)[0].Step | Should -Be 'export'
    }
}
