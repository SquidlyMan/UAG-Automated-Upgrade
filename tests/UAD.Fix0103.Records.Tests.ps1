# UAG-Automated-Deploy.ps1 0.10.3, the records of a run: the results
# of the whole run built from the state files and the rows of the process,
# written at every end and every stop; the section 'What failed' at the end
# of the console output; summary.txt, console.log and errors.log in the run
# folder; -NoConsoleLog. Unit tests of the builders on state files written
# here, then end-to-end runs with the stub prelude of
# tests/UAD.EndToEnd.Tests.ps1: a cycle in place with one failed row and its
# resume, a run stopped in its middle and resumed, a run killed and resumed,
# a dry run, the switch, the prompts on a console. A stop is made by a stub
# throwing PipelineStoppedException, which PowerShell treats as it treats
# Ctrl+C: no catch block runs, every finally does. Stubs stand in for every
# web cmdlet and every tool; nothing reaches a network, and every run pins
# -ThrottleLimit 1 (no parallel worker without the stubs).
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0103-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = Resolve-TestRealPath -Path $script:Work
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    # 0.11.20: one field of the head of summary.txt (Mode, Run folder, Started, Written, Why, Rows) with
    # the lines it wraps onto (twelve blanks), flattened: a long computer name or path wraps the field.
    function Get-HeadField([object[]]$Lines, [string]$Label) {
        $l = @($Lines | ForEach-Object { [string]$_ })
        $at = -1; for ($i = 0; $i -lt $l.Count; $i++) { if ($l[$i].StartsWith("${Label}:")) { $at = $i; break } }
        if ($at -lt 0) { return '' }
        $field = @($l[$at]); for ($i = $at + 1; $i -lt $l.Count -and $l[$i] -match '^ {12}\S'; $i++) { $field += $l[$i] }
        return (Flat $field)
    }
    # 0.11.20: a line of summary.txt over 100 columns holds one path or one part of a command which does
    # not fit the room left of it, never cut: after its indent, its head label or the name of its
    # parameter, one token alone.
    $script:LongLineOk = '^(\s+|[A-Z][a-z]+( [a-z]+)?: +|  [A-Za-z]+ = )(\S+|-Resume ''[^'']+'')( `)?$'
    # What a block printed, as lines; nothing of it reaches the console of the test run.
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    # A console line wraps: a literal becomes a pattern tolerant of any whitespace run.
    $script:W = { param([string]$s) return ([regex]::Escape($s) -replace '\\ ', '\s+') }

    # ---- A run folder written by hand: the manifest and one state file per row ----
    function New-TestRun {
        param([string]$Name, [string]$Mode = 'Cycle', [string[]]$Rows = @('UAG1', 'UAG2'), [hashtable]$Parameters = @{})
        $run = Join-Path $script:Work $Name
        foreach ($d in '', 'state', 'export', 'deploy', 'verify', 'import') { $null = New-Item -ItemType Directory -Path (Join-Path $run $d) -Force }
        $m = [ordered]@{ script = 'UAG-Automated-Deploy.ps1'; version = '0.10.2'; mode = $Mode; stamp = '20261119-120000'; started = '2026-11-19T12:00:00.0000000+00:00'; user = 'tester'; host = 'DESK1'
                         workbook = [ordered]@{ path = '/data/uags.xlsx'; sha256 = 'ab12' }; parameters = $Parameters
                         appliances = @($Rows | ForEach-Object { [ordered]@{ name = $_; fqdn = "$($_.ToLower())-adm.example.test"; environment = 'Prod'; port = 9443 } }) }
        [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ($m | ConvertTo-Json -Depth 10))
        return $run
    }
    function Set-TestState {
        # One state file: the state word, the steps as step = @(result, time, detail, files), and extra top-level records.
        param([string]$Run, [string]$Name, [string]$State, [System.Collections.IDictionary]$Steps = @{}, [hashtable]$Extra = @{})
        $st = [ordered]@{ name = $Name; fqdn = "$($Name.ToLower())-adm.example.test"; environment = 'Prod'; port = 9443; mode = 'Cycle'; state = $State; updated = ''; steps = [ordered]@{}; identity = $null; errors = @() }
        foreach ($k in $Steps.Keys) {
            $v = @($Steps[$k])
            $at = if ($v[1] -is [datetime]) { $v[1].ToString('o') } else { [string]$v[1] }
            $st.steps[$k] = [ordered]@{ result = $v[0]; at = $at; detail = $(if ($v.Count -gt 2) { $v[2] } else { '' }); files = @($(if ($v.Count -gt 3) { $v[3] } else { @() })) }
        }
        foreach ($k in $Extra.Keys) { $st[$k] = $Extra[$k] }
        [IO.File]::WriteAllText((Join-Path $Run "state/$Name.json"), ($st | ConvertTo-Json -Depth 20))
    }
    function New-TestRow([string]$Name, [string]$Step, [string]$Result, [double]$Sec = 0, [string]$Detail = '') {
        return [pscustomobject]@{ Name = $Name; Environment = 'Prod'; Fqdn = "$($Name.ToLower())-adm.example.test"; Step = $Step; Result = $Result; DurationSec = $Sec; Files = @(); Detail = $Detail; Timestamp = (Get-Date -Format 's') }
    }
    # The console log of a test: on, with its file; returns the path. Read-ConsoleLog ends the log and returns its lines.
    function Start-TestConsoleLog([string]$Name) {
        $file = Join-Path $script:Work $Name
        Initialize-UiConsoleLog
        Open-UiConsoleLogFile -Path $file
        return $file
    }
    function Read-ConsoleLog([string]$File) { Close-UiConsoleLog; return @([IO.File]::ReadAllLines($File)) }

    # ---- The end-to-end runs: the stub prelude of tests/UAD.EndToEnd.Tests.ps1, taken from its file so the two stay one ----
    $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
    $open = "`$script:Prelude = @'"
    $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
    $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
    $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
    $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
               chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
    $a5 = $agg1 | ConvertFrom-Json -Depth 100
    $a5.systemSettings.uagName = 'UAG5'; $a5.generalSettings.ip0 = '192.0.2.50'; $a5.generalSettings.ip1 = '198.51.100.50'
    $a6 = $agg1 | ConvertFrom-Json -Depth 100
    $a6.systemSettings.uagName = 'UAG6'; $a6.generalSettings.ip0 = '192.0.2.60'; $a6.generalSettings.ip1 = '198.51.100.60'
    $live['agg5'] = $a5 | ConvertTo-Json -Depth 100; $live['agg6'] = $a6 | ConvertTo-Json -Depth 100; $live['agg6new'] = $a6 | ConvertTo-Json -Depth 100
    $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
    $script:BasePrelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:PwD = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); $uem = @{ AirwatchTunnelGateway = (ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force) }'
    # The replacement of UAG5 boots quiesced and answers from the stub's uag1 store at UAG5's addresses (in place).
    $quiesced = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $a1.generalSettings.ip0 = '192.0.2.50'; $a1.generalSettings.ip1 = '198.51.100.50'; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
'@
    $script:Prelude = $script:BasePrelude + "`n`$global:FakePkg = '$($script:Pkg)'`n" + $script:PwD + "`n" + $quiesced + "`n"
    # A stop in the middle of a run: once the old VM of UAG5 is powered off, the first request matching
    # $global:StopAt ends the pipeline as Ctrl+C does (no catch block runs, every finally does), or, with
    # $global:StopHard, kills the process (nothing runs any more).
    $script:StopStub = @'
$global:StopAt = ''; $global:StopHard = $false
$global:InnerWebRequest = ${function:global:Invoke-WebRequest}
function global:Invoke-WebRequest {
    param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
    if ($global:StopAt -and "$Method $Uri" -match $global:StopAt -and $global:Power['vm-5'] -eq 'POWERED_OFF') {
        if ($global:StopHard) { Stop-Process -Id $PID -Force; Start-Sleep -Seconds 30 }
        throw [System.Management.Automation.PipelineStoppedException]::new()
    }
    & $global:InnerWebRequest @PSBoundParameters
}
'@
    $script:Ini = Join-Path $script:Work 'ini'
    $null = New-Item -ItemType Directory -Path $script:Ini -Force
    $iniBase = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`nblastExternalUrl=https://uag3.example.test:8443`ntunnelExternalUrl=https://uag3.example.test:443`n`n[WebReverseProxy1]`ninstanceId=intranet`nproxyDestinationUrl=https://intranet.example.test`nproxyPattern=(/|/intranet(.*))`n`n[AirwatchTunnelGateway]`napiServerUsername=uagsvc`napiServerUrl=https://uem.example.test`ntunnelConfigurationId=tunnel-cfg-1`n"
    [IO.File]::WriteAllText((Join-Path $script:Ini 'inplace5.ini'), $iniBase.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('quiesceMode=false', 'quiesceMode=true'))
    [IO.File]::WriteAllText((Join-Path $script:Ini 'inplace6.ini'), $iniBase.Replace('%NAME%', 'UAGFAIL').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
    # UAG5 (block A) is replaced; the child of UAG6 (block B) fails and its old VM is powered on again.
    [IO.File]::WriteAllText((Join-Path $script:Work 'two.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,,,1,A,UAG5NEW,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,inplace6.ini,Y,Basic,,2,B,,UAG6`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,,,1,A,UAG5NEW,UAG5`n")
    # Export: UAG1 answers, UAG2 answers with a redirect to the login page (a failed row).
    [IO.File]::WriteAllText((Join-Path $script:Work 'exp.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`nuag2-adm.example.test,UAG2,Prod,9443,,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'exp-one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`n")
    function Get-CycleArgs([string]$Workbook, [string]$Out) {
        return "-Mode Cycle -Workbook '$($script:Work)/$Workbook' -IniFolder '$($script:Ini)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$Out' -Credential `$global:Cred -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld"
    }
    $script:Pw = "-ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30"
    $script:Secrets = @('Root1234', 'Sup3rSecretPw', 'VcPw1234', 'UemPw1234', 'tok-e2e', 'tok-123')
    # The stand-in package starts fresh for a new run (its log of an earlier run would read as a VM already there).
    function Reset-Pkg { Get-ChildItem -LiteralPath $script:Pkg -Filter 'log-*.txt' -File | Remove-Item -Force }
    function Get-RunDir([string]$Out) { return (Get-ChildItem (Join-Path $Out 'runs') | Select-Object -First 1).FullName }
    function Assert-NoSecret([string]$Folder) {
        foreach ($f in (Get-ChildItem -LiteralPath $Folder -Recurse -File)) {
            foreach ($needle in $script:Secrets) { (Select-String -LiteralPath $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)" }
        }
    }
}
AfterAll {
    if ($env:UAD_RECORDS_KEEP) { $null = New-Item -ItemType Directory -Path $env:UAD_RECORDS_KEEP -Force; Copy-Item -Path (Join-Path $script:Work '*') -Destination $env:UAD_RECORDS_KEEP -Recurse -Force }
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'The results of the whole run: the state files plus the rows of this process' {
    It 'reads a step record of a state file as it is: the result, the time, the detail and the files; a record holds no duration' {
        $run = New-TestRun 'r-steps'
        Set-TestState $run 'UAG1' 'exported' ([ordered]@{
            deploy = @('running', '2026-11-19T12:07:00.0000000+00:00', 'pid 4242 started 2026-11-19T12:07:00')
            export = @('ok', '2026-11-19T12:05:00.0000000+00:00', 'exported 5 file(s)', @('/x/a.json', '/x/b.ini'))
        })
        $s = @(Get-UagStateSteps -State (Get-UagState -RunDir $run -Name 'UAG1'))
        @($s | ForEach-Object Step) | Should -Be @('export', 'deploy') -Because 'oldest first'
        $s[0].Result | Should -Be 'ok'; $s[0].Detail | Should -Be 'exported 5 file(s)'; $s[0].Files | Should -Be @('/x/a.json', '/x/b.ini')
        $s[0].Known | Should -BeTrue
        $s[0].At.ToUniversalTime().ToString('s') | Should -Be '2026-11-19T12:05:00'
        @($s[0].PSObject.Properties.Name) | Should -Not -Contain 'DurationSec' -Because 'Write-UagState records result, at, detail and files, nothing else'
        @((Get-UagState -RunDir $run -Name 'UAG1').steps.export.PSObject.Properties.Name) | Should -Be @('result', 'at', 'detail', 'files')
        @(Get-UagStateSteps -State $null).Count | Should -Be 0
    }
    It 'lists every step an earlier process recorded, marked earlier and with no duration, before the rows of this process' {
        $run = New-TestRun 'r-merge' -Rows @('UAG1', 'UAG2', 'UAG3', 'UAG4')
        $started = (Get-Date).AddMinutes(-1)
        $t0 = $started.AddMinutes(-30)
        # UAG1: export, shutdown and deploy by the earlier process; the verification by this one.
        Set-TestState $run 'UAG1' 'verified' ([ordered]@{
            cycle = @('attempted', $t0.AddSeconds(5), 'block 1')
            export = @('ok', $t0.AddSeconds(10), 'exported 5 file(s)', @('/r/export/UAG1/a.json'))
            shutdown = @('ok', $t0.AddSeconds(40), "'UAG1' powered off (guest) after 30 s")
            deploy = @('ok', $t0.AddMinutes(9), 'uagdeploy.ps1 reported success for VM UAG1NEW after 10 min')
            verify = @('ok', (Get-Date), 'every check passed (7 ok)')
        })
        # UAG2: a child in flight, written by this process, with no row of its own.
        Set-TestState $run 'UAG2' 'exported' ([ordered]@{ export = @('ok', $t0.AddSeconds(20), 'exported 9 file(s)'); deploy = @('running', (Get-Date).AddSeconds(-20), 'pid 4242 started') })
        # UAG3: never launched. UAG4: done, with a stale marker.
        Set-TestState $run 'UAG3' 'pending' ([ordered]@{ cycle = @('pending', $t0.AddMinutes(10), 'block 2 not attempted: block 1 stopped the run at UAG2 (failed); -Resume picks up here') })
        Set-TestState $run 'UAG4' 'done' ([ordered]@{ cutover = @('ok', $t0.AddMinutes(5), 'in service'); cycle = @('pending', $t0.AddMinutes(1), 'stale') })
        $mine = @((New-TestRow 'UAG1' 'export' 'skipped' 0 'already exported (resume)'), (New-TestRow 'UAG1' 'verify' 'ok' 12.5 'every check passed (7 ok)'))
        $all = @(Get-UagRunResults -RunDir $run -Rows $mine -ProcessStarted $started)
        @($all | ForEach-Object { "$($_.Name):$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @(
            'UAG1:export:ok:earlier', 'UAG2:export:ok:earlier', 'UAG1:shutdown:ok:earlier', 'UAG4:cutover:ok:earlier', 'UAG1:deploy:ok:earlier', 'UAG3:cycle:notAttempted:earlier',
            'UAG2:deploy:running:this', 'UAG1:export:skipped:this', 'UAG1:verify:ok:this')
        $e = $all | Where-Object { $_.Name -eq 'UAG1' -and $_.Step -eq 'export' -and $_.Process -eq 'earlier' }
        $e.DurationSec | Should -BeNullOrEmpty -Because 'a state file keeps no duration: unknown, never 0'
        $e.Detail | Should -Be 'exported 5 file(s)'; $e.Files | Should -Be @('/r/export/UAG1/a.json'); $e.Fqdn | Should -Be 'uag1-adm.example.test'; $e.Environment | Should -Be 'Prod'
        $e.Timestamp | Should -Be (ConvertTo-UagLocalTime -Value $t0.AddSeconds(10)).ToString('s')
        ($all | Where-Object { $_.Step -eq 'verify' }).DurationSec | Should -Be 12.5
        ($all | Where-Object { $_.Result -eq 'running' }).DurationSec | Should -BeNullOrEmpty
        @($all | Where-Object { $_.Name -eq 'UAG4' -and $_.Step -eq 'cycle' }).Count | Should -Be 0 -Because 'the marker of a done row is no step'
        @($all | Where-Object { $_.Result -eq 'attempted' }).Count | Should -Be 0
        # With no row at all (a process killed, then asked for its results): every step comes from the state files.
        @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted (Get-Date).AddMinutes(5) | ForEach-Object Process | Sort-Object -Unique) | Should -Be @('earlier')
    }
    It 'takes the duration of an earlier step from the results the earlier process wrote, and only for the very step the state record describes' {
        $run = New-TestRun 'r-carry' -Rows @('UAG1')
        $started = Get-Date
        $t0 = $started.AddMinutes(-30)
        Set-TestState $run 'UAG1' 'failed' ([ordered]@{ export = @('ok', $t0, 'exported'); shutdown = @('ok', $t0.AddSeconds(60), 'off'); verify = @('ok', $t0.AddMinutes(2), 'x'); deploy = @('failed', $t0.AddMinutes(20), 'exit code 1') })
        $prev = @(
            [pscustomobject]@{ Name = 'UAG1'; Step = 'export'; Result = 'ok'; DurationSec = 6.7; Timestamp = $t0.AddSeconds(1).ToString('s') }       # made right after its state write: the same execution
            [pscustomobject]@{ Name = 'UAG1'; Step = 'shutdown'; Result = 'ok'; DurationSec = $null; Timestamp = $t0.AddSeconds(60).ToString('s') }  # itself without a duration
            [pscustomobject]@{ Name = 'UAG1'; Step = 'deploy'; Result = 'failed'; DurationSec = 530; Timestamp = $t0.AddMinutes(9).ToString('s') }   # the step ran again since: its record is newer
            [pscustomobject]@{ Name = 'UAG1'; Step = 'verify'; Result = 'failed'; DurationSec = 99; Timestamp = $t0.AddMinutes(2).ToString('s') }    # another result
            [pscustomobject]@{ Name = 'UAG2'; Step = 'export'; Result = 'ok'; DurationSec = 1; Timestamp = $t0.AddSeconds(1).ToString('s') })       # another row
        $all = @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted $started -Previous $prev)
        # The verify record is older than the deploy record: it belongs to the replacement before it and reads superseded (Test-UagStepCurrent).
        @($all | ForEach-Object { "$($_.Step):$($_.Result):$($_.DurationSec)" }) | Should -Be @('export:ok:6.7', 'shutdown:ok:', 'verify:superseded:', 'deploy:failed:')
        @($all | ForEach-Object Process | Sort-Object -Unique) | Should -Be @('earlier')
        # Not given: results.json of the run folder as the earlier process left it, so a second resume keeps the duration too.
        @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted $started | Where-Object { $null -ne $_.DurationSec }).Count | Should -Be 0 -Because 'a process which wrote no results (killed) leaves no duration: unknown, never 0'
        Write-UagResults -RunDir $run -Results $all
        @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted $started | ForEach-Object { "$($_.Step):$($_.DurationSec)" }) | Should -Be @('export:6.7', 'shutdown:', 'verify:', 'deploy:')
        # A results file of one row holds one object, an unreadable one gives nothing.
        Write-UagResults -RunDir $run -Results @($all[0])
        @(Get-UagWrittenResults -RunDir $run).Count | Should -Be 1
        [IO.File]::WriteAllText((Join-Path $run 'results.json'), '{ not json')
        @(Get-UagWrittenResults -RunDir $run).Count | Should -Be 0
        @(Get-UagRunResults -RunDir $run -Rows @() -ProcessStarted $started).Count | Should -Be 4
    }
    It 'places a step this process recorded in a state file alone among its rows by the time each was made' {
        $run = New-TestRun 'r-order' -Rows @('UAG1')
        $started = (Get-Date).AddSeconds(-30)
        $script:UagRunRows.Clear()
        $first = Add-UagRunRow -Row (New-TestRow 'UAG1' 'export' 'ok' 2.5)
        Start-Sleep -Milliseconds 30
        $mid = Get-Date
        Start-Sleep -Milliseconds 30
        $second = Add-UagRunRow -Row (New-TestRow 'UAG1' 'shutdown' 'ok' 21)
        Set-TestState $run 'UAG1' 'exported' ([ordered]@{ prepare = @('ok', $started.AddSeconds(1), '2 key(s) set'); export = @('ok', $mid.AddMilliseconds(-20), 'x'); rename = @('ok', $mid, 'renamed'); shutdown = @('ok', (Get-Date), 'off'); deploy = @('running', (Get-Date).AddSeconds(1), 'pid 7') })
        @(Get-UagRunResults -RunDir $run -Rows @($first, $second) -ProcessStarted $started | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('prepare:ok', 'export:ok', 'rename:ok', 'shutdown:ok', 'deploy:running')
        $script:UagRunRows.Count | Should -Be 2 -Because 'every result row is noted the moment it is made'
        [object]::ReferenceEquals($script:UagRunRows[0].Row, $first) | Should -BeTrue
        $script:UagRunRows.Clear()
    }
    It 'writes the nine columns of before and Process as the tenth; an unknown duration is empty in the CSV and null in the JSON' {
        $run = New-TestRun 'r-write'
        $rows = @(
            [pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Step = 'export'; Result = 'ok'; DurationSec = $null; Files = @('/r/a.json', '/r/b.ini'); Detail = 'exported'; Timestamp = '2026-11-19T12:05:00'; Process = 'earlier' }
            [pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Step = 'verify'; Result = 'ok'; DurationSec = 12.5; Files = @(); Detail = 'every check passed'; Timestamp = '2026-11-19T12:40:00'; Process = 'this' }
            (New-TestRow 'UAG2' 'export' 'failed' 0.4 'REDIRECT'))
        Write-UagResults -RunDir $run -Results $rows
        $lines = @([IO.File]::ReadAllLines((Join-Path $run 'results.csv')))
        $lines[0] | Should -Be '"Name","Environment","Fqdn","Step","Result","DurationSec","Evidence","Detail","Timestamp","Process"'
        $csv = @(Import-Csv (Join-Path $run 'results.csv'))
        $csv[0].DurationSec | Should -Be ''; $csv[0].Process | Should -Be 'earlier'; $csv[0].Evidence | Should -Be '/r/a.json;/r/b.ini'
        $csv[1].DurationSec | Should -Be '12.5'; $csv[1].Process | Should -Be 'this'
        $csv[2].Process | Should -Be 'this' -Because 'a row without the property is a row of this process'
        $json = Get-Content (Join-Path $run 'results.json') -Raw | ConvertFrom-Json
        $json[0].DurationSec | Should -BeNullOrEmpty; $json[0].Process | Should -Be 'earlier'; $json[1].DurationSec | Should -Be 12.5
        # A run stopped before its first step: the header line alone, and an empty list.
        Write-UagResults -RunDir $run -Results @()
        @([IO.File]::ReadAllLines((Join-Path $run 'results.csv'))) | Should -Be @($lines[0])
        (Get-Content (Join-Path $run 'results.json') -Raw).Trim() | Should -Be '[]'
    }
}

Describe 'Where a row stands, and what failed' {
    BeforeAll {
        $script:Run2 = New-TestRun 'r-stand' -Rows @('UAG1', 'UAG2', 'UAG3', 'UAG4', 'UAG5', 'UAG6', 'UAG7')
        $r = $script:Run2
        $t = (Get-Date).AddMinutes(-20)
        $null = New-Item -ItemType Directory -Path (Join-Path $r 'deploy/UAG2'), (Join-Path $r 'import/UAG3') -Force
        $script:Transcript = Join-Path $r 'deploy/UAG2/UAG2NEW.transcript.txt'; [IO.File]::WriteAllText($script:Transcript, 'transcript')
        $script:Diff = Join-Path $r 'import/UAG3/UAG3.diff.txt'; [IO.File]::WriteAllText($script:Diff, '# diff')
        Set-TestState $r 'UAG1' 'done' ([ordered]@{ export = @('ok', $t); cutover = @('ok', $t.AddMinutes(9), 'in service') })
        Set-TestState $r 'UAG2' 'failed' ([ordered]@{ export = @('ok', $t); shutdown = @('ok', $t.AddMinutes(1)); deploy = @('failed', $t.AddMinutes(2), "exit code 1 and no success line. Transcript: $($script:Transcript)", @($script:Transcript))
                                                    restore = @('ok', $t.AddMinutes(3), "'UAG2' powered on again (the replacement is absent); -Resume shuts it down again and deploys") })
        Set-TestState $r 'UAG3' 'importedWithDifferences' ([ordered]@{ export = @('ok', $t); deploy = @('ok', $t.AddMinutes(2)); verify = @('ok', $t.AddMinutes(3)); import = @('differences', $t.AddMinutes(4), 'HTTP 200; diff=2; side diff=0', @((Join-Path $r 'import/UAG3/backup.json'), $script:Diff)) })
        Set-TestState $r 'UAG4' 'failed' ([ordered]@{ export = @('ok', $t); shutdown = @('ok', $t.AddMinutes(1)); deploy = @('failed', $t.AddMinutes(2), 'exit code 1'); restore = @('partial', $t.AddMinutes(3), "'UAG4-old' serves again under its suffixed name; a half-made VM holds 'UAG4': delete it in vCenter, rename 'UAG4-old' back, then -Resume") })
        Set-TestState $r 'UAG5' 'exported' ([ordered]@{ export = @('ok', $t); shutdown = @('ok', $t.AddMinutes(1)); deploy = @('running', $t.AddMinutes(2), 'pid 4242 started 2026-11-19T12:07:00') }) @{ child = @{ pid = 4242; startedAt = $t.AddMinutes(2).ToString('o'); timedOut = $false } }
        Set-TestState $r 'UAG6' 'exported' ([ordered]@{ export = @('ok', $t); shutdown = @('ok', $t.AddMinutes(1), "'UAG6' powered off (guest) after 30 s") })
        Set-TestState $r 'UAG7' 'pending' ([ordered]@{ cycle = @('pending', $t.AddMinutes(5), 'block 3 not attempted: block 2 stopped the run at UAG4 (needs action); -Resume picks up here') })
        $script:Standings = @(Get-UagRunStandings -RunDir $r -Mode 'Cycle')
    }
    It 'reads the standing of a cycle row from its state file: done, failed, for review, action needed, in progress, not attempted' {
        @($script:Standings | ForEach-Object { "$($_.Name):$($_.Standing)" }) | Should -Be @('UAG1:done', 'UAG2:failed', 'UAG3:review', 'UAG4:actionNeeded', 'UAG5:actionNeeded', 'UAG6:inProgress', 'UAG7:notAttempted')
        $s = @{}; foreach ($x in $script:Standings) { $s[$x.Name] = $x }
        # Failed: the step which failed, not the restore after it; the transcript to open; what the restore did.
        $s.UAG2.Step | Should -Be 'deploy'; $s.UAG2.StepResult | Should -Be 'failed'; $s.UAG2.Reason | Should -Match '^exit code 1 and no success line'
        $s.UAG2.File | Should -Be $script:Transcript
        $s.UAG2.Restore | Should -Match "^ok: 'UAG2' powered on again"
        $s.UAG2.LastStep | Should -Be 'restore'; $s.UAG2.LastResult | Should -Be 'ok'
        # For review: the import and its diff.
        $s.UAG3.Step | Should -Be 'import'; $s.UAG3.StepResult | Should -Be 'differences'; $s.UAG3.File | Should -Be $script:Diff
        # Action needed: the restore left undone names the by-hand steps; a child in flight is named as one.
        $s.UAG4.Step | Should -Be 'restore'; $s.UAG4.Reason | Should -Match "delete it in vCenter, rename 'UAG4-old' back"
        $s.UAG4.File | Should -Be (Join-Path (Join-Path $script:Run2 'state') 'UAG4.json') -Because 'no evidence file of the step: the state file of the row'
        $s.UAG5.Step | Should -Be 'deploy'; $s.UAG5.Reason | Should -Be 'the uagdeploy child of this row was running when the run stopped (pid 4242 started 2026-11-19T12:07:00)'
        # In progress: a row neither done nor failed, with its last step.
        $s.UAG6.LastStep | Should -Be 'shutdown'; $s.UAG6.Step | Should -Be 'shutdown'
        $s.UAG7.Reason | Should -Match '^block 3 not attempted'
    }
    It 'reads the other modes from the state word' {
        $st = { param([string]$word, [System.Collections.IDictionary]$steps = @{}, [hashtable]$extra = @{})
            $o = [ordered]@{ name = 'UAGX'; fqdn = 'x.example.test'; state = $word; steps = [pscustomobject]@{}; errors = @('the last error') }
            $sx = [ordered]@{}; foreach ($k in $steps.Keys) { $sx[$k] = [pscustomobject]@{ result = $steps[$k][0]; at = (Get-Date).ToString('o'); detail = $steps[$k][1]; files = @() } }
            $o.steps = [pscustomobject]$sx
            foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
            return [pscustomobject]$o }
        (Get-UagRowStanding -Mode Export -State (& $st 'exported' @{ export = @('ok', 'x') })).Standing | Should -Be 'done'
        $f = Get-UagRowStanding -Mode Export -State (& $st 'failed' @{ export = @('failed', 'REDIRECT: the appliance answered 302') })
        $f.Standing | Should -Be 'failed'; $f.Step | Should -Be 'export'; $f.Reason | Should -Be 'REDIRECT: the appliance answered 302'
        (Get-UagRowStanding -Mode Export -State (& $st 'pending')).Standing | Should -Be 'notAttempted'
        (Get-UagRowStanding -Mode Verify -State (& $st 'verified' @{ verify = @('ok', 'x') })).Standing | Should -Be 'done'
        (Get-UagRowStanding -Mode Deploy -State (& $st 'deployed' @{ deploy = @('ok', 'x') })).Standing | Should -Be 'inProgress' -Because 'deployed and not verified yet'
        (Get-UagRowStanding -Mode Deploy -State (& $st 'verified' @{ deploy = @('ok', 'x'); verify = @('ok', 'y') })).Standing | Should -Be 'done'
        (Get-UagRowStanding -Mode Import -State (& $st 'importedWithDifferences' @{ import = @('notSettled', 'settle poll timed out') })).Standing | Should -Be 'review'
        $p = Get-UagRowStanding -Mode Import -State (& $st 'pending' @{} @{ importPut = @{ at = (Get-Date).ToString('o'); status = 200 } })
        $p.Standing | Should -Be 'inProgress'; $p.Reason | Should -Match 'accepted the aggregate PUT'
        (Get-UagRowStanding -Mode Import -State (& $st 'failed')).Reason | Should -Be 'the last error' -Because 'a failed row without a failed step record: its last error'
    }
    It 'lays out one block per row which is not done, the rows not attempted on one line, then the command which resumes the run' {
        $lines = @(Get-UagWhatFailedLines -Standings $script:Standings -Mode 'Cycle' -RunDir $script:Run2 -Width 78)
        $text = @($lines | ForEach-Object Text)
        @($lines | Where-Object { $_.Kind -in @('warn', 'note') } | ForEach-Object Text) | Should -Be @(
            '  UAG2: failed at deploy', '  UAG3: for review after import', '  UAG4: action needed at restore', '  UAG5: action needed at deploy',
            '  UAG6: in progress, last step shutdown (ok): the run ended before the row did', '  Not attempted: UAG7 (the run stopped before this row started; the resume')
        @($lines | Where-Object Kind -eq 'warn').Count | Should -Be 3 -Because 'failed and action needed read as failures; a review and a row in progress as notices'
        $flat = Flat $text
        # Per row: the reason, the file to open by its path under the run folder, what the restore did, what to do next.
        $flat | Should -Match ([regex]::Escape('UAG2: failed at deploy Reason: exit code 1 and no success line. Transcript: deploy/UAG2/UAG2NEW.transcript.txt Open: deploy/UAG2/UAG2NEW.transcript.txt Restore: ok: ''UAG2'' powered on again') -replace '/', '[\\/]')
        $flat | Should -Match 'Next: fix the cause, then resume \(the command below\): the row continues at its first step not done\.'
        $flat | Should -Match 'UAG3: for review after import Reason: HTTP 200; diff=2; side diff=0 Open: import[\\/]UAG3[\\/]UAG3\.diff\.txt Next: read the file above first\. When the differences are acceptable, resume \(the command below\): the resume is the go-ahead, and the row goes on at the second verification\.'
        $flat | Should -Match "UAG4: action needed at restore Reason: 'UAG4-old' serves again under its suffixed name; .* Open: state[\\/]UAG4\.json Next: do the by-hand steps the reason names, then resume \(the command below\)\."
        # A child in flight: let it end, then the resume judges it. In place, past the shutdown: the old VM is off, said plainly.
        $down = 'Old VM: powered off by this run at \d\d:\d\d:\d\d; the row is back in service only when its replacement is, or when a resume powers the old VM on again '
        $flat | Should -Match (([regex]::Escape('UAG5: action needed at deploy Reason: the uagdeploy child of this row was running when the run stopped (pid 4242 started 2026-11-19T12:07:00) Open: state/UAG5.json ') -replace '/', '[\\/]') + $down +
                               [regex]::Escape('Next: let the child end (one in a window of its own runs on; one in this console ended with the run), then resume on this computer (the command below): the resume judges the row from the transcript of the child.'))
        $flat | Should -Match ("UAG6: in progress, last step shutdown \(ok\): the run ended before the row did Last: 'UAG6' powered off \(guest\) after 30 s Open: state[\\/]UAG6\.json " + $down + 'Next: resume \(the command below\): the row continues at its first step not done\.')
        @([regex]::Matches($flat, 'Old VM: powered off')).Count | Should -Be 2 -Because 'a row whose restore ran after its shutdown (UAG2, UAG4) says where its old VM stands in the restore itself'
        $flat | Should -Match 'Not attempted: UAG7 \(the run stopped before this row started; the resume below picks it up\)'
        $flat | Should -Not -Match 'UAG1' -Because 'a done row has no block'
        # The command: the run folder in single quotes, -Apply for a mode which changes something.
        $flat | Should -Match ('To resume \(the passwords and credentials still needed are asked for again\): .*' + [regex]::Escape("-Resume '$($script:Run2)'") + ' (` )?-Apply$')
        @($lines | Where-Object Kind -eq 'cmd').Count | Should -BeGreaterThan 0
        foreach ($l in @($lines | Where-Object { $_.Kind -ne 'cmd' })) { $l.Text.Length | Should -BeLessOrEqual 78 -Because $l.Text }
        # Every row done: no section at all.
        @(Get-UagWhatFailedLines -Standings @($script:Standings | Where-Object Standing -eq 'done') -Mode 'Cycle' -RunDir $script:Run2).Count | Should -Be 0
        # Two rows not attempted are one line together.
        $two = @($script:Standings | Where-Object Name -eq 'UAG7'), ([pscustomobject]@{ Name = 'UAG8'; Standing = 'notAttempted'; Step = ''; StepResult = ''; Reason = ''; File = ''; Restore = ''; LastStep = ''; LastResult = '' })
        (Flat @(Get-UagWhatFailedLines -Standings $two -Mode 'Cycle' -RunDir $script:Run2 -NoResume | ForEach-Object Text)) | Should -Be 'Not attempted: UAG7, UAG8 (the run stopped before these rows started; the resume below picks them up)'
    }
    It 'gives the resume command as it is typed: no -Apply for Export and Verify, a quote in the folder doubled, a long command on continued lines' {
        (Get-UagResumeCommand -RunDir '/data/runs/20261119-120000-cycle' -Mode 'Cycle').Line | Should -Match ([regex]::Escape("-Resume '/data/runs/20261119-120000-cycle' -Apply") + '$')
        (Get-UagResumeCommand -RunDir '/data/runs/20261119-120000-export' -Mode 'Export').Line | Should -Match ([regex]::Escape("-Resume '/data/runs/20261119-120000-export'") + '$')
        (Get-UagResumeCommand -RunDir '/data/O''Neil runs/x' -Mode 'Verify').Line | Should -Match ([regex]::Escape("-Resume '/data/O''Neil runs/x'") + '$')
        $l = @(Get-UagCommandLines -Units @('./UAG-Automated-Deploy.ps1', "-Resume '/data/runs/20261119-120000-cycle'", '-Apply') -Width 60 -Indent '    ')
        $l | Should -Be @('    ./UAG-Automated-Deploy.ps1 `', "        -Resume '/data/runs/20261119-120000-cycle' -Apply")
        @(Get-UagCommandLines -Units @('./x.ps1', '-Resume ''/a''', '-Apply') -Width 78) | Should -Be @("    ./x.ps1 -Resume '/a' -Apply")
        # In Import mode a row for review is not imported again by a resume; the rollback is named.
        $imp = @([pscustomobject]@{ Name = 'UAG9'; Standing = 'review'; Step = 'import'; StepResult = 'differences'; Reason = 'diff=1'; File = ''; Restore = ''; LastStep = 'import'; LastResult = 'differences' })
        $flat = Flat @(Get-UagWhatFailedLines -Standings $imp -Mode 'Import' -RunDir '/data/runs/r1' | ForEach-Object Text)
        $flat | Should -Match ([regex]::Escape("A resume does not import this row again (it counts as imported). To put the earlier configuration back: -Mode Import -FromRun '/data/runs/r1' -Only 'UAG9' -Apply."))
        $flat | Should -Not -Match 'To resume'
    }
}

Describe 'summary.txt' {
    BeforeAll {
        $script:Run3 = New-TestRun 'r-sum' -Rows @('UAG1', 'UAG2', 'UAG3') -Parameters @{
            Mode = 'Cycle'; InPlace = $true; ImportAfterDeploy = $true; RetireOld = $false; Only = @('UAG1', 'UAG2', 'UAG3'); Environment = @(); ThrottleLimit = 2; OvaPath = 'https://user:Url-S3cret@files.example.test/uag.ova'
            ErrorLog = ''; VCenterUser = 'administrator@vsphere.local'; IntelligenceCredentials = @{ intel1 = '/data/intel1.json' }
            Blocks = @(@{ key = 'pair A'; index = 1; members = @('UAG1', 'UAG3') }, @{ key = 'pair B'; index = 2; members = @('UAG2') }) }
        $t = (Get-Date).AddMinutes(-20)
        $script:SumSecret = 'Zx9-summary-S3cret'
        Register-Secret $script:SumSecret
        Set-TestState $script:Run3 'UAG1' 'done' ([ordered]@{ export = @('ok', $t); cutover = @('ok', $t.AddMinutes(9), 'in service') })
        Set-TestState $script:Run3 'UAG2' 'failed' ([ordered]@{ export = @('ok', $t); verify = @('failed', $t.AddMinutes(2), "4. edge services: VIEW=NOT_RUNNING; the appliance said $($script:SumSecret)") })
        Set-TestState $script:Run3 'UAG3' 'pending'
        $script:SumResults = @(
            [pscustomobject]@{ Name = 'UAG1'; Step = 'export'; Result = 'ok'; DurationSec = $null; Process = 'earlier' }
            [pscustomobject]@{ Name = 'UAG1'; Step = 'cutover'; Result = 'ok'; DurationSec = 130.4; Process = 'this' }
            [pscustomobject]@{ Name = 'UAG1'; Step = 'verify'; Result = 'ok'; DurationSec = 12; Process = 'this' }
            [pscustomobject]@{ Name = 'UAG2'; Step = 'export'; Result = 'ok'; DurationSec = $null; Process = 'earlier' })
        $script:PathWas = $script:ScriptPath
        $script:ScriptPath = '/opt/uag/UAG-Automated-Deploy.ps1'
        $end = [pscustomobject]@{ Kind = 'ended'; Text = 'the run ended: some rows are not done'; ExitCode = 1 }
        $script:Sum = @(Get-UagRunSummaryLines -RunDir $script:Run3 -Mode 'Cycle' -Manifest (Read-UagRunManifest -RunDir $script:Run3) -Standings @(Get-UagRunStandings -RunDir $script:Run3 -Mode 'Cycle') -Results $script:SumResults `
                            -End $end -Resumed $true -ConsoleLog (Join-Path $script:Run3 'console.log') -ErrorLog (Join-Path $script:Run3 'errors.log') -Now ([datetime]'2026-11-19T12:46:00'))
        $script:SumFlat = Flat $script:Sum
    }
    AfterAll { $script:ScriptPath = $script:PathWas; $null = $script:SecretValues.Remove($script:SumSecret) }
    It 'is plain text of 100 columns at most, without a color code, with every line through the mask' {
        foreach ($l in $script:Sum) { if ($l.Length -gt 100) { $l | Should -Match $script:LongLineOk -Because $l } }
        ($script:Sum -join "`n") | Should -Not -Match ([char]27)
        ($script:Sum -join "`n") | Should -Not -Match ([regex]::Escape($script:SumSecret))
        $script:SumFlat | Should -Match 'the appliance said \*{8}'
        ($script:Sum -join "`n") | Should -Not -Match 'Url-S3cret' -Because 'a locator of the manifest is shown with its user information hidden'
        $script:SumFlat | Should -Match ([regex]::Escape('OvaPath = https://***@files.example.test/uag.ova'))
    }
    It 'says what ran, when the file was written and why, on which computer' {
        $script:Sum[0] | Should -Be "UAG-Automated-Deploy.ps1 $($script:Version): summary of a run"
        $script:Sum | Should -Contain 'Mode:       Cycle'
        $script:Sum | Should -Contain "Run folder: $($script:Run3)"
        ($script:Sum | Where-Object { $_ -like 'Started:*' }) | Should -Match '^Started:    \d{4}-\d\d-\d\d \d\d:\d\d:\d\d, by tester on DESK1, with version 0\.10\.2$'
        (Get-HeadField $script:Sum 'Written') | Should -Be "Written: 2026-11-19 12:46:00, on $([Environment]::MachineName), by a resume of the run"
        $script:Sum | Should -Contain 'Why:        the run ended: some rows are not done; exit code 1.'
        $script:Sum | Should -Contain 'Rows:       3 (1 done, 1 failed, 1 not attempted)'
    }
    It 'has one line per row: where it stands, its last step, the time of its steps where a duration is known' {
        $script:Sum | Should -Contain '  Name  Result         Last step        Time'
        ($script:Sum | Where-Object { $_ -match '^  UAG1 ' }) | Should -Match '^  UAG1  done           cutover \(ok\)     2\.4 min \(1 step not timed\)$'
        ($script:Sum | Where-Object { $_ -match '^  UAG2 ' }) | Should -Match '^  UAG2  failed         verify \(failed\)$' -Because 'no duration is known for its steps: the column is empty, never 0'
        ($script:Sum | Where-Object { $_ -match '^  UAG3 ' }) | Should -Match '^  UAG3  not attempted$'
    }
    It 'holds what failed, the command to resume, the parameters of the manifest and the map of the files' {
        $script:SumFlat | Should -Match 'What failed, and what to do next -+ UAG2: failed at verify Reason: 4\. edge services: VIEW=NOT_RUNNING; .* Open: state[\\/]UAG2\.json Next: fix the cause, then resume'
        $script:SumFlat | Should -Match 'Not attempted: UAG3 \(the run stopped before this row started'
        $script:SumFlat | Should -Match ('To resume -+ Passwords and credentials are asked for again; every other parameter of the run comes back from manifest\.json\. /opt/uag/UAG-Automated-Deploy\.ps1 (` )?' + [regex]::Escape("-Resume '$($script:Run3)'") + ' (` )?-Apply')
        $script:SumFlat | Should -Match 'The parameters of the run \(manifest\.json; no password and no credential is recorded\)'
        $script:Sum | Should -Contain '  Workbook = /data/uags.xlsx (SHA-256 ab12)'
        $script:Sum | Should -Contain '  Blocks = block 1 (pair A): UAG1, UAG3; block 2 (pair B): UAG2'
        $script:Sum | Should -Contain '  ImportAfterDeploy = on'
        $script:Sum | Should -Contain '  InPlace = on'
        $script:Sum | Should -Contain '  IntelligenceCredentials = intel1 -> /data/intel1.json'
        $script:Sum | Should -Contain '  Only = UAG1; UAG2; UAG3'
        $script:Sum | Should -Contain '  ThrottleLimit = 2'
        $script:Sum | Should -Contain '  VCenterUser = administrator@vsphere.local'
        ($script:Sum -join "`n") | Should -Not -Match '(?m)^  (RetireOld|ErrorLog|Environment) =' -Because 'a switch which is off and an empty value are left out'
        $script:SumFlat | Should -Match 'The files of the run folder, and the question each answers'
        foreach ($f in 'summary.txt', 'console.log', 'errors.log', 'results.csv', 'results.json', 'run.log', 'manifest.json', 'state/<Name>.json') { ($script:Sum | Where-Object { $_ -match ('^  ' + [regex]::Escape($f) + '\s') }) | Should -Not -BeNullOrEmpty -Because $f }
        ($script:Sum -join "`n") | Should -Not -Match '(?m)^  (export|deploy|verify|import)/<Name>/' -Because 'a folder of the run with nothing in it is not listed'
    }
    It 'says nothing failed and nothing is to resume when every row is done, and why the file was written after a stop' {
        $run = New-TestRun 'r-sum2' -Mode 'Export' -Rows @('UAG1')
        Set-TestState $run 'UAG1' 'exported' ([ordered]@{ export = @('ok', (Get-Date), 'exported 5 file(s)') })
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'export/UAG1') -Force; [IO.File]::WriteAllText((Join-Path $run 'export/UAG1/a.json'), '{}')
        $end = [pscustomobject]@{ Kind = 'stopped'; Text = 'the run was stopped before its end (Ctrl+C in its console)'; ExitCode = -1 }
        $s = @(Get-UagRunSummaryLines -RunDir $run -Mode 'Export' -Manifest (Read-UagRunManifest -RunDir $run) -Standings @(Get-UagRunStandings -RunDir $run -Mode 'Export') -Results @() -End $end -Resumed $false -ConsoleLog '' -ErrorLog '/logs/errors.log')
        $s | Should -Contain 'Why:        the run was stopped before its end (Ctrl+C in its console).' -Because 'no exit code is named when the script does not set it'
        (Get-HeadField $s 'Written') | Should -Match 'by the process which started the run$'
        $s | Should -Contain '  Nothing: every row is done.'
        $s | Should -Contain '  Nothing to resume: every row is done.'
        (Flat $s) | Should -Match 'console\.log Not kept in this run \(-NoConsoleLog, or the file could not be written\)\.'
        (Flat $s) | Should -Match '/logs/errors\.log Which failures and warnings were raised'
        ($s | Where-Object { $_ -match '^  export/<Name>/' }) | Should -Not -BeNullOrEmpty
    }
    It 'names how the run ended from the outcome its first audit call recorded' {
        $was = $script:UagRunOutcome
        try {
            $script:UagRunOutcome = $null
            (Get-UagRunEnd).Kind | Should -Be 'stopped' -Because 'Ctrl+C runs no catch block: no outcome is recorded'
            (Get-UagRunEnd).ExitCode | Should -Be -1
            $script:UagRunOutcome = $null; Write-AuditEntry -Outcome FAILED -Stage 'run' -Detail '3 pre-deployment error(s). Nothing was deployed.'
            $e = Get-UagRunEnd -ExitCode 1; $e.Kind | Should -Be 'error'; $e.Text | Should -Be 'the run stopped on an error: 3 pre-deployment error(s). Nothing was deployed.'; $e.ExitCode | Should -Be 1
            Write-AuditEntry -Outcome SUCCESS -Stage 'Cycle'
            (Get-UagRunEnd).Kind | Should -Be 'error' -Because 'the first outcome of the run stands'
            $script:UagRunOutcome = $null; Write-AuditEntry -Outcome NOTHING -Stage 'confirm' -Detail 'canceled at the confirmation phrase'
            (Get-UagRunEnd).Kind | Should -Be 'canceled'; (Get-UagRunEnd).ExitCode | Should -Be 2
            $script:UagRunOutcome = $null; Write-AuditEntry -Outcome PARTIAL -Stage 'Cycle' -Rows 4
            $e = Get-UagRunEnd -ExitCode 1; $e.Kind | Should -Be 'ended'; $e.Text | Should -Be 'the run ended: some rows are not done'; $e.ExitCode | Should -Be 1
            $script:UagRunOutcome = $null; Write-AuditEntry -Outcome SUCCESS -Stage 'Export'
            (Get-UagRunEnd -ExitCode 0).Text | Should -Be 'the run ended: every row it worked on reached its end'
        } finally { $script:UagRunOutcome = $was }
    }
}

Describe 'The console log: what reaches the screen reaches the file, without colors and through the mask' {
    BeforeEach { $script:UiLog = $null; $script:UiLogHold = 0; $script:UiLogRelay = $false }
    AfterEach { $script:UiLog = $null; $script:UiLogHold = 0; $script:UiLogRelay = $false }
    It 'gives a line as the console showed it at its end: no color code, a line written over itself in its last state' {
        $e = [char]27
        ConvertTo-UiLogLine -Text "$e[1;91m  [FAILED] UAG6$e[0m" | Should -Be '  [FAILED] UAG6'
        ConvertTo-UiLogLine -Text "`rDisk progress: 10%`rDisk progress: 55%`rDisk progress: 100%" | Should -Be 'Disk progress: 100%'
        ConvertTo-UiLogLine -Text "a long line here`rshort$e[K" | Should -Be 'short' -Because 'ESC[K erases what the longer text left behind'
        ConvertTo-UiLogLine -Text "a long line here`rshort" | Should -Be 'shortg line here' -Because 'with nothing erased, a terminal keeps the rest of the longer text'
        ConvertTo-UiLogLine -Text ("abcdef`rxy" + '    ' + ([string][char]8 * 4)) | Should -Be 'xy' -Because 'blanks and backspaces clear the rest where ESC[K is not taken'
        ConvertTo-UiLogLine -Text "$e]0;window title$([char]7)text  " | Should -Be 'text'
        ConvertTo-UiLogLine -Text "plain text`r" | Should -Be 'plain text' -Because 'a line end written as CR LF'
        ConvertTo-UiLogLine -Text 'no control character at all   ' | Should -Be 'no control character at all'
        ConvertTo-UiLogLine -Text '' | Should -Be ''
    }
    It 'keeps a registered secret out of the file on every path a line takes to the screen' {
        $secret = 'Tr0ub4dor-records-3'
        Register-Secret $secret
        try {
            $file = Start-TestConsoleLog 'paths-console.log'
            $dir = Join-Path $script:Work "chain-$secret"
            $script:_runStamp = '20261119-120000'
            $null = Out-Lines {
                # The writers of the run output.
                Write-UiRunSection -Title "Section $secret"
                Write-UiText "  text $secret"; Write-UiWarn "  warn $secret"; Write-UiNote "  [note] $secret"; Write-UiOk "  ok $secret"; Write-UiInfo "  info $secret"
                Write-UiLine -Text "  line $secret"; Write-UiCmd "cmd $secret"; Write-UiCaption "caption $secret"
                Write-UiStepHead -Lead '[1/1] UAG1' -Step 'export' -Remark "remark $secret"
                Write-UiTable -Rows @([pscustomobject]@{ Name = 'UAG1'; Value = $secret }) -Columns @('Name', 'Value') -Width 100
                Write-ErrorEntry -Message "  [FAILED] UAG1: the appliance said $secret" -Stage 'test'
                # A direct Write-Host of the authored parts, in color, and a line written in pieces.
                Write-Host "direct $secret" -ForegroundColor Cyan
                Write-Host 'pieces: ' -NoNewline; Write-Host $secret.Substring(0, 7) -NoNewline; Write-Host $secret.Substring(7)
                Write-Host 'several' 'arguments' $secret
                # The lifted region: a line of Save-RawChain (the folder name holds the secret) and a warning.
                Save-RawChain -Raw ([IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem'))) -TargetEntity 'end_user' -DisplayName 'Internet Interface' -Dir $dir -Hostname 'uag1.example.test'
                Write-Warning "lifted warning $secret"
                # The relay of a child in this console.
                "child says $secret", 'Disk progress: 10%', 'Disk progress: 55%', 'Disk progress: 100%', 'Transfer Completed', 'Task progress: 3%', 'Task Completed' | Write-UagChildOutput
            }
            $lines = Read-ConsoleLog $file
            ($lines -join "`n") | Should -Not -Match ([regex]::Escape($secret))
            ($lines -join "`n") | Should -Not -Match ([char]27) -Because 'no color code reaches the file'
            $lines[0] | Should -Match "^# ==== UAG-Automated-Deploy\.ps1 $([regex]::Escape($script:Version)): console log of a new run, \d{4}-\d\d-\d\d \d\d:\d\d:\d\d, computer .+, process \d+ ====$"
            foreach ($want in '  Section ********', '  text ********', '  warn ********', '  [note] ********', '  ok ********', '  info ********', '  line ********', '  cmd ********', '  caption ********',
                               '  [1/1] UAG1  export  remark ********', '  UAG1  ********', '  [FAILED] UAG1: the appliance said ********', 'direct ********', 'pieces: ********', 'several arguments ********',
                               'WARNING: lifted warning ********', 'child says ********', 'Disk progress: 100%', 'Transfer Completed', 'Task progress: 3%', 'Task Completed') {
                $lines | Should -Contain $want
            }
            @($lines | Where-Object { $_ -match '^  Backed up chain to .*chain-\*{8}.*uag1\.example\.test-Internet_Interface-20261119-120000\.pem$' }).Count | Should -Be 1 -Because 'a line of the lifted region is logged, masked'
            @($lines | Where-Object { $_ -like 'Disk progress:*' }).Count | Should -Be 1 -Because 'a progress line written over itself is logged once, in its last state'
        } finally { $null = $script:SecretValues.Remove($secret); $script:_runStamp = '' }
    }
    It 'logs a question with its typed answer, and a password as the word (hidden), never as asterisks' {
        $file = Start-TestConsoleLog 'prompt-console.log'
        $script:Typed = [System.Collections.Generic.Queue[object]]::new()
        foreach ($x in 'CYCLE 2', (ConvertTo-SecureString 'Pw-0f-the-root!' -AsPlainText -Force), '', (ConvertTo-SecureString 'Adm1n-pass!' -AsPlainText -Force), $null) { $script:Typed.Enqueue($x) }
        # The keyboard of the test echoes as a terminal does: the answer, and one asterisk per character of a password.
        function Read-Host { param([switch]$AsSecureString) $a = $script:Typed.Dequeue(); if ($a -is [securestring]) { Write-Host ('*' * $a.Length) } elseif ($null -ne $a) { Write-Host "$a" }; return $a }
        $null = Out-Lines {
            $script:A1 = Read-UiInput -Prompt "Type 'CYCLE 2' to continue (anything else cancels)"
            $script:A2 = Read-UiInput -Prompt 'root password for NEW appliances' -AsSecureString
            $script:A3 = Read-UiCredential -Message 'UAG local admin (used for every selected appliance)' -UserName 'admin'
            $script:A4 = Read-UiInput -Prompt 'Workbook (.xlsx or .csv)'
            Write-UiText '  after the prompts'
        }
        $lines = Read-ConsoleLog $file
        $script:A1 | Should -Be 'CYCLE 2'; $script:A3.UserName | Should -Be 'admin'; $script:A4 | Should -Be ''
        $lines | Should -Contain "  Type 'CYCLE 2' to continue (anything else cancels): CYCLE 2"
        $lines | Should -Contain '  root password for NEW appliances: (hidden)'
        $lines | Should -Contain '  UAG local admin (used for every selected appliance)'
        $lines | Should -Contain '  User name [admin]:' -Because 'Enter alone: the question with no answer'
        $lines | Should -Contain '  Password for user admin: (hidden)'
        $lines | Should -Contain '  Workbook (.xlsx or .csv): (no answer: the input ended)'
        $lines | Should -Contain '  after the prompts'
        ($lines -join "`n") | Should -Not -Match '\*{3,}' -Because 'the asterisks of a password tell its length'
        ($lines -join "`n") | Should -Not -Match 'Pw-0f-the-root|Adm1n-pass'
        $lines.Count | Should -Be 8 -Because 'the header and one line per question, message and text: the echo of the keyboard is not a line of its own'
    }
    It 'keeps a typed answer which may hold a secret out of the file' {
        ConvertTo-UiLoggedAnswer -Answer '/data/ova/uag-26.09.ova' | Should -Be '/data/ova/uag-26.09.ova'
        ConvertTo-UiLoggedAnswer -Answer 'administrator@vsphere.local' | Should -Be 'administrator@vsphere.local' -Because 'a user name is no secret (the manifest records it)'
        ConvertTo-UiLoggedAnswer -Answer 'C:\ova\uag@2x.ova' | Should -Be 'C:\ova\uag@2x.ova' -Because 'the colon of a drive letter does not count'
        ConvertTo-UiLoggedAnswer -Answer 'https://user:Url-S3cret@files.example.test/uag.ova' | Should -Be 'https://***@files.example.test/uag.ova'
        ConvertTo-UiLoggedAnswer -Answer 'administrator:Vc-S3cret@vcenter.example.test' | Should -Match '^\(not logged: ' -Because 'the vCenter question refuses such an answer without repeating it'
        ConvertTo-UiLoggedAnswer -Answer 'yes' | Should -Be 'yes'
        ConvertTo-UiLoggedAnswer -Answer '' | Should -Be ''
        Register-Secret 'Typed-S3cret-by-mistake'
        try { ConvertTo-UiLoggedAnswer -Answer 'Typed-S3cret-by-mistake' | Should -Be '********' } finally { $null = $script:SecretValues.Remove('Typed-S3cret-by-mistake') }
    }
    It 'logs the echo of a password typed at a prompt of a child as (hidden), whole lines and a prompt arriving in pieces alike' {
        $file = Start-TestConsoleLog 'relay-console.log'
        $null = Out-Lines {
            'Enter the PFX password: *********', 'Deploying: 3 of 5 *** done' | Write-UagChildOutput
            # The character relay: the prompt stands open, the asterisks arrive one by one, then the line ends.
            $state = New-UagChildRelayState
            Add-UagChildRelayChunk -State $state -Chunk 'Enter the SNMP v1/v2c community name: '
            Write-UagChildRelayPending -State $state
            foreach ($c in 1..6) { Add-UagChildRelayChunk -State $state -Chunk '*'; Write-UagChildRelayPending -State $state }
            Add-UagChildRelayChunk -State $state -Chunk "`nUAG virtual appliance UAG5NEW deployed successfully`n"
            Complete-UagChildRelay -State $state
            # The same text outside the relay is a line of the script: it stays as it is.
            Write-UiText '  stars of the script: ***'
        }
        $lines = Read-ConsoleLog $file
        $lines | Should -Contain 'Enter the PFX password: (hidden)'
        $lines | Should -Contain 'Enter the SNMP v1/v2c community name: (hidden)'
        $lines | Should -Contain 'Deploying: 3 of 5 *** done' -Because 'only a run of asterisks at the end of a line behind a colon is an echo'
        $lines | Should -Contain 'UAG virtual appliance UAG5NEW deployed successfully'
        $lines | Should -Contain '  stars of the script: ***'
        $script:UiLogRelay | Should -BeFalse
    }
    It 'holds the lines in memory until the run has a run folder, then writes them in order, masked once more; a run without one writes none' {
        $file = Join-Path $script:Work 'buffer-console.log'
        $late = 'Late-registered-S3cret'
        Initialize-UiConsoleLog
        $null = Out-Lines { Write-UiText '  first line'; Write-UiText "  a value shown before it was known as a secret: $late"; Write-UiText '  third line' }
        Test-Path -LiteralPath $file | Should -BeFalse
        $script:UiLog.Buffer.Count | Should -Be 3
        Register-Secret $late
        try {
            Open-UiConsoleLogFile -Path $file
            $null = Out-Lines { Write-UiText '  after the run folder' }
            $lines = Read-ConsoleLog $file
            $lines[1..4] | Should -Be @('  first line', '  a value shown before it was known as a secret: ********', '  third line', '  after the run folder')
        } finally { $null = $script:SecretValues.Remove($late) }
        # A dry run: the log is on, nothing is written, the lines go with the process.
        $before = @(Get-ChildItem -LiteralPath $script:Work -Recurse -File).Count
        Initialize-UiConsoleLog
        $null = Out-Lines { Write-UiText '  a dry run line' }
        Close-UiConsoleLog
        @(Get-ChildItem -LiteralPath $script:Work -Recurse -File).Count | Should -Be $before
        $script:UiLog | Should -BeNullOrEmpty
        # Off (-NoConsoleLog, -Help): the writers write to the console alone.
        $out = Out-Lines { Write-UiText '  with the log off' }
        $out | Should -Be @('  with the log off')
    }
    It 'appends under a header of its own on a resume' {
        $file = Start-TestConsoleLog 'resume-console.log'
        $null = Out-Lines { Write-UiText '  the first process' }
        Close-UiConsoleLog
        Initialize-UiConsoleLog
        $null = Out-Lines { Write-UiText '  Resuming run' }
        Open-UiConsoleLogFile -Path $file -Resumed
        $null = Out-Lines { Write-UiText '  the second process' }
        $lines = Read-ConsoleLog $file
        $lines[0] | Should -Match '^# ==== .*console log of a new run, '
        $lines[1] | Should -Be '  the first process'
        $lines[2] | Should -Be ''
        $lines[3] | Should -Match '^# ==== .*console log of a resume of the run, \d{4}-\d\d-\d\d \d\d:\d\d:\d\d, '
        $lines[4..5] | Should -Be @('  Resuming run', '  the second process')
    }
    It 'does not log what a caller captures to print later, and never stops a run when the file cannot be written' {
        $file = Start-TestConsoleLog 'hold-console.log'
        # The capture of Save-UagApplianceBackup: the log is held, the caller prints the lines afterwards.
        $script:UiLogHold++
        try { $cap = @(. { Write-Host '  Backed up chain to x.pem' -ForegroundColor DarkCyan; Write-Warning 'a warning of a lifted block' } 6>&1 3>&1) } finally { $script:UiLogHold-- }
        $cap.Count | Should -Be 2
        $null = Out-Lines { Write-UiText '      Backed up chain to x.pem' }
        $lines = Read-ConsoleLog $file
        @($lines | Where-Object { $_ -match 'Backed up chain' }) | Should -Be @('      Backed up chain to x.pem')
        ($lines -join "`n") | Should -Not -Match 'a warning of a lifted block'
        # A file which cannot be opened: one warning, the log off, the run goes on.
        Initialize-UiConsoleLog
        $out = Out-Lines { Open-UiConsoleLogFile -Path (Join-Path $script:Work 'no-such-folder/sub/console.log'); Write-UiText '  the run goes on' }
        @([regex]::Matches((Flat $out), '\[warn\] the console log \S+console\.log cannot be written')).Count | Should -Be 1
        (Flat $out) | Should -Match 'the run goes on without it the run goes on$'
        $script:UiLog | Should -BeNullOrEmpty
        # A file which stops taking lines in the middle of a run: the same.
        $file2 = Start-TestConsoleLog 'broken-console.log'
        $script:UiLog.Path = $script:Work      # a folder: every append fails from here on
        $out2 = Out-Lines { Write-UiText '  line one'; Write-UiText '  line two'; Write-UiText '  line three' }
        @([regex]::Matches((Flat $out2), '\[warn\] the console log')).Count | Should -Be 1 -Because 'one warning, then no more attempts'
        @($out2 | Where-Object { $_ -match 'line (one|two|three)' }).Count | Should -Be 3 -Because 'the console itself is not touched'
        $script:UiLog | Should -BeNullOrEmpty
    }
    It 'the three functions in front of the cmdlets pass every argument on: the console shows what it showed before' {
        (Get-Command Write-Host).CommandType | Should -Be 'Function'
        (Get-Command Write-Warning).CommandType | Should -Be 'Function'
        (Get-Command Read-Host).CommandType | Should -Be 'Function'
        $rec = @(. { Write-Host 'a' 'b' -Separator '+'; Write-Host 'no line end' -NoNewline; Write-Host @('x', 'y'); Write-Host; 'piped' | Write-Host; Write-Host 42 -ForegroundColor Green } 6>&1)
        @($rec | ForEach-Object { "$_" }) | Should -Be @('a+b', 'no line end', 'x y', '', 'piped', '42')
        $rec[1].MessageData.NoNewLine | Should -BeTrue
        $rec[5].MessageData.ForegroundColor | Should -Be 'Green'
        $w = @(. { Write-Warning 'careful' } 3>&1)
        $w[0] | Should -BeOfType [System.Management.Automation.WarningRecord]
        "$($w[0])" | Should -Be 'careful'
    }
    It 'the lifted prompts ask through Read-Host of this script: the question with its answer is a line of the log' {
        # The real Read-Host needs an input: a child pwsh reads its answers from a pipe, with the two prompts of the lifted
        # region as the lifted code calls them (the browser search which found no browser; the WebDriver login).
        $file = Join-Path $script:Work 'lifted-console.log'
        $child = Join-Path $script:Work 'lifted-prompt.ps1'
        [IO.File]::WriteAllText($child, @"
. '$(Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')'
. (Get-ScriptFunctionScriptBlock '$($script:Script)')
Initialize-UiStyle
Initialize-UiConsoleLog
Open-UiConsoleLogFile -Path '$file'
Write-Host 'No supported browser was found automatically.' -ForegroundColor Yellow
`$p = Read-Host "Path to chrome / msedge / firefox executable (Enter to abort)"
`$null = Read-Host "  Press ENTER when authentication is complete"
`$e = Read-Host 'asked after the input ended'
Close-UiConsoleLog
"ANSWER=`$p ENDED=`$(`$null -eq `$e)"
"@)
        $out = @('/opt/chrome/chrome', '' | & pwsh -NoLogo -NoProfile -File $child 2>&1 | ForEach-Object { "$_" })
        ($out -join "`n") | Should -Match 'ANSWER=/opt/chrome/chrome ENDED=True' -Because 'the answer comes back as the cmdlet gave it'
        $lines = @([IO.File]::ReadAllLines($file))
        $lines | Should -Contain 'No supported browser was found automatically.'
        $lines | Should -Contain 'Path to chrome / msedge / firefox executable (Enter to abort): /opt/chrome/chrome'
        $lines | Should -Contain '  Press ENTER when authentication is complete:'
        $lines | Should -Contain 'asked after the input ended: (no answer: the input ended)'
        # A secure or masked entry cannot be typed into a pipe; its line is the word (hidden), whatever was entered.
        $file2 = Start-TestConsoleLog 'secure-console.log'
        Write-UiConsoleLogPrompt -Text 'Vault passphrase' -Answer (ConvertTo-SecureString 'Passphr4se-typed' -AsPlainText -Force) -Secret
        (Read-ConsoleLog $file2)[1] | Should -Be 'Vault passphrase: (hidden)'
        (Get-Command Read-Host).Definition | Should -Match ([regex]::Escape('-Secret:($AsSecureString -or $MaskInput)'))
    }
}

Describe 'The error log on by default' {
    BeforeEach { $script:PathWas = $script:ErrorPath; $script:ErrorPath = $null; $script:ErrorHeld = $null; $script:ErrorPathDefault = $false }
    AfterEach { $script:ErrorPath = $script:PathWas; $script:ErrorHeld = $null; $script:ErrorPathDefault = $false }
    It 'holds the entries raised before the run folder exists and writes them, in the format of before, the moment it does' {
        $run = New-TestRun 'r-err'
        $script:ErrorHeld = [System.Collections.Generic.List[string]]::new()
        $null = Out-Lines {
            Write-ErrorEntry -Message '[warn] row 2 [UAG5]: quiesceMode=true' -Stage 'validation' -Quiet
            try { throw 'the first boot did not answer' } catch { Write-ErrorEntry -Message "  [FAILED] UAG5: $($_.Exception.Message)" -Stage 'verify' -Record $_ }
        }
        Test-Path -LiteralPath (Join-Path $run 'errors.log') | Should -BeFalse -Because 'nothing is written before the run folder is the run''s'
        $script:ErrorHeld.Count | Should -BeGreaterThan 2
        Open-UagErrorLog -RunDir $run
        $script:ErrorPath | Should -Be (Join-Path $run 'errors.log'); $script:ErrorPathDefault | Should -BeTrue
        $null = Out-Lines { Write-ErrorEntry -Message '  [FAILED] UAG6: exit code 1' -Stage 'child' }
        $lines = @(Get-Content (Join-Path $run 'errors.log'))
        $lines[0] | Should -Match '^# UAG-Automated-Deploy\.ps1 error log - append only - created \d{4}-'
        $lines[1] | Should -Match '^\d{4}-\d\d-\d\dT[\d:.]+[+-]\d\d:\d\d \[ERROR\] \[validation\] \[warn\] row 2 \[UAG5\]: quiesceMode=true$'
        $lines[2] | Should -Match '\[ERROR\] \[verify\]   \[FAILED\] UAG5: the first boot did not answer$'
        @($lines | Where-Object { $_ -match '\[ERROR\]   at line \d+: ' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -match '\[TRACE\]' }).Count | Should -BeGreaterThan 0
        $lines[-1] | Should -Match '\[ERROR\] \[child\]   \[FAILED\] UAG6: exit code 1$'
        $script:ErrorHeld.Count | Should -Be 0
    }
    It 'writes the header of the default log at once (a file with its header alone: nothing failed), and appends on a resume' {
        $run = New-TestRun 'r-err2'
        $script:ErrorHeld = [System.Collections.Generic.List[string]]::new()
        Open-UagErrorLog -RunDir $run
        $first = @(Get-Content (Join-Path $run 'errors.log'))
        $first.Count | Should -Be 1; $first[0] | Should -Match '^# UAG-Automated-Deploy\.ps1 error log'
        # The next process of the run: the same file, no second header.
        $script:ErrorPath = $null; $script:ErrorPathDefault = $false; $script:ErrorHeld = [System.Collections.Generic.List[string]]::new()
        Open-UagErrorLog -RunDir $run
        $null = Out-Lines { Write-ErrorEntry -Message 'ERROR: on the resume' -Stage 'run' }
        $second = @(Get-Content (Join-Path $run 'errors.log'))
        $second.Count | Should -Be 2; $second[0] | Should -Be $first[0]; $second[1] | Should -Match '\[ERROR\] \[run\] ERROR: on the resume$'
    }
    It '-ErrorLog keeps its meaning and wins: its file from the first entry, nothing held, no errors.log in the run folder' {
        $run = New-TestRun 'r-err3'
        $own = Join-Path $script:Work 'own-errors.log'
        $script:ErrorPath = $own
        $null = Out-Lines { Write-ErrorEntry -Message '[warn] before the run folder' -Stage 'validation' -Quiet }
        @(Get-Content $own).Count | Should -Be 2 -Because 'the header and the entry, written at once'
        Open-UagErrorLog -RunDir $run
        $script:ErrorPath | Should -Be $own; $script:ErrorPathDefault | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $run 'errors.log') | Should -BeFalse
        # With no log at all (the unit tests, -Help): an entry is a console line and nothing else.
        $script:ErrorPath = $null; $script:ErrorHeld = $null
        (Out-Lines { Write-ErrorEntry -Message '  only on the console' -Stage 'x' }) | Should -Be @('  only on the console')
    }
    It 'a default log which cannot be written is one warning and never an error of the run' {
        $script:ErrorPath = Join-Path $script:Work 'no-such-folder/errors.log'; $script:ErrorPathDefault = $true
        $out = Out-Lines { Write-ErrorEntry -Message '  [FAILED] first' -Stage 'x'; Write-ErrorEntry -Message '  [FAILED] second' -Stage 'x' }
        @([regex]::Matches((Flat $out), '\[warn\] the error log \S+errors\.log cannot be written')).Count | Should -Be 1
        @($out | Where-Object { $_ -match '\[FAILED\] (first|second)' }).Count | Should -Be 2
        $script:ErrorPath | Should -BeNullOrEmpty
    }
}

Describe 'A cycle in place with one failed row, end to end: the records of the run' {
    BeforeAll {
        Reset-Pkg
        $script:Out1 = Join-Path $script:Work 'out1'
        $script:R1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$(Get-CycleArgs 'two.csv' $script:Out1) -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $script:Run1 = Get-RunDir $script:Out1
        $script:F1 = ($script:R1.Output -replace '\s+', ' ')
        # The results as the first process wrote them, for the resume below.
        Copy-Item -LiteralPath (Join-Path $script:Run1 'results.json') -Destination (Join-Path $script:Work 'results-first.json')
    }
    It 'ends as before: exit code 1, UAG5 in service, UAG6 failed and restored' {
        $script:R1.ExitCode | Should -Be 1 -Because $script:R1.Output
        $script:F1 | Should -Match 'Rows: 1 of 2 in service \(done\); 1 not done \(failed, for review, needing action or not attempted\)\.'
        (Get-Content (Join-Path $script:Run1 'state/UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'done'
        (Get-Content (Join-Path $script:Run1 'state/UAG6.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed'
    }
    It 'the closing figures say steps and rows; the run folder line is followed by where the three records are' {
        $script:F1 | Should -Match 'Done\. Steps OK or skipped: 10 Steps failed, not settled or with differences: 1 Rows for review: 0 Rows needing action: 0 Rows not attempted: 0 Rows: 1 of 2 in service'
        $script:F1 | Should -Not -Match 'Steps of earlier processes' -Because 'a new run has none'
        $script:F1 | Should -Match ([regex]::Escape("Run folder: $($script:Run1) Summary: summary.txt (what ran, where each row stands, what is next) Console log: console.log (what this console showed) Error log: errors.log (every failure and warning, with its stage)"))
        $script:R1.Output | Should -Match '(?m)^  Name  Fqdn                   Step      Result  DurationSec$' -Because 'the table of a new run has no Process column'
    }
    It 'ends the console output with What failed: the step, the reason, the file to open, what the restore did, what to do next, the exact resume command' {
        # The heading with its rule: the closing Next line names the section too.
        $tail = $script:F1.Substring($script:F1.LastIndexOf('What failed -'))
        $tail | Should -Match '^What failed -+ UAG6: failed at deploy Reason: exit code 0 but no "UAG virtual appliance <name> deployed successfully" line'
        $tail | Should -Match 'Open: deploy[\\/]UAG6[\\/]UAGFAIL\.transcript\.txt Says: Error: ds missing Restore: ok: ''UAG6'' powered on again \(the replacement is absent\); -Resume shuts it down again and deploys Next: fix the cause, then resume \(the command below\): the row continues at its first step not done\.'
        $tail | Should -Match ('To resume \(the passwords and credentials still needed are asked for again\): ' + [regex]::Escape($script:Script) + ' ` ' + [regex]::Escape("-Resume '$($script:Run1)'") + ' ` -Apply$') -Because 'the section is the last thing on the console'
        $tail | Should -Not -Match 'UAG5' -Because 'a done row has no block'
        Test-Path -LiteralPath (Join-Path $script:Run1 'deploy/UAG6/UAGFAIL.transcript.txt') | Should -BeTrue
    }
    It 'writes summary.txt: the whole run on one page, in plain text' {
        $sum = @([IO.File]::ReadAllLines((Join-Path $script:Run1 'summary.txt')))
        $bytes = [IO.File]::ReadAllBytes((Join-Path $script:Run1 'summary.txt'))
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should -BeFalse -Because 'no byte order mark'
        ($sum -join "`n") | Should -Not -Match ([char]27)
        foreach ($l in $sum) { if ($l.Length -gt 100) { $l | Should -Match $script:LongLineOk -Because 'only a path or a command part too long for a line exceeds 100 columns, and it is never cut' } }
        $sum[0] | Should -Be "UAG-Automated-Deploy.ps1 $($script:Version): summary of a run"
        $sum | Should -Contain 'Mode:       Cycle'
        (Get-HeadField $sum 'Written') | Should -Match "on $([regex]::Escape([Environment]::MachineName)), by the process which started the run$"
        $sum | Should -Contain 'Why:        the run ended: some rows are not done; exit code 1.'
        $sum | Should -Contain 'Rows:       2 (1 done, 1 failed)'
        ($sum | Where-Object { $_ -match '^  UAG5 ' }) | Should -Match '^  UAG5  done    cutover \(ok\)  \d+ s$'
        ($sum | Where-Object { $_ -match '^  UAG6 ' }) | Should -Match '^  UAG6  failed  restore \(ok\)  \d+ s$'
        $flat = Flat $sum
        $flat | Should -Match 'What failed, and what to do next -+ UAG6: failed at deploy Reason: exit code 0 but no .* Open: deploy[\\/]UAG6[\\/]UAGFAIL\.transcript\.txt Says: Error: ds missing Restore: ok: ''UAG6'' powered on again'
        $flat | Should -Match ('To resume -+ Passwords and credentials are asked for again; .* ' + [regex]::Escape("-Resume '$($script:Run1)'") + ' ` -Apply')
        $sum | Should -Contain '  InPlace = on'
        $sum | Should -Contain '  ImportAfterDeploy = on'
        $sum | Should -Contain '  VCenterUser = administrator@vsphere.local'
        $sum | Should -Contain '  Blocks = block 1 (pair A): UAG5; block 2 (pair B): UAG6'
        foreach ($f in 'summary.txt', 'console.log', 'errors.log', 'results.csv', 'results.json', 'run.log', 'manifest.json', 'state/<Name>.json', 'export/<Name>/', 'deploy/<Name>/', 'verify/<Name>/', 'import/<Name>/') {
            ($sum | Where-Object { $_ -match ('^  ' + [regex]::Escape($f) + '\s') }) | Should -Not -BeNullOrEmpty -Because $f
        }
    }
    It 'writes console.log: every line the console showed, from the first one, the lines of before the run folder in their order' {
        $log = @([IO.File]::ReadAllLines((Join-Path $script:Run1 'console.log')))
        $log[0] | Should -Match '^# ==== UAG-Automated-Deploy\.ps1 .*console log of a new run, '
        $text = $log -join "`n"
        $text | Should -Not -Match ([char]27)
        # The order of the run, the part before the run folder included.
        $at = { param([string]$needle) $i = [array]::IndexOf($log, $needle); if ($i -lt 0) { throw "not in console.log: $needle" }; return $i }
        $order = @((& $at '  UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither'), (& $at '  INI checks'), (& $at '  Plan'), (& $at '  Confirmation'), (& $at '  Run folder'), (& $at "  Run folder: $($script:Run1)"),
                   (& $at '  Block 1 of 2 (pair A): UAG5'), (& $at '  Block 2 of 2 (pair B): UAG6'), (& $at '  Results'), (& $at '  What failed'))
        ($order -join ',') | Should -Be ((@($order | Sort-Object)) -join ',')
        # Every line of the console is a line of the file (the output of the child test process, without the lines pwsh adds itself).
        $shown = @($script:R1.Lines | ForEach-Object { ([string]$_).TrimEnd() } | Where-Object { $_ })
        $missing = @($shown | Where-Object { $log -notcontains $_ })
        $missing | Should -BeNullOrEmpty -Because 'what the operator saw is what the file holds'
        # The relay of the child, masked by the relay and by the log; a line captured from a lifted block, once.
        $log | Should -Contain 'RAW TARGET: vi://administrator%40vsphere.local:********@vcenter.example.test/DC1/host/Cluster1'
        @($log | Where-Object { $_ -match 'Backed up chain to' }).Count | Should -Be 4 -Because 'two chains per export, each logged once, when it is shown'
        $log | Should -Contain '  UAG6: failed at deploy'
        $log[-1] | Should -Be '        -Apply'
    }
    It 'writes errors.log without -ErrorLog: the warnings raised before the run folder existed, then the failure' {
        $err = @(Get-Content (Join-Path $script:Run1 'errors.log'))
        $err[0] | Should -Match '^# UAG-Automated-Deploy\.ps1 error log - append only - created '
        # 0.11.6: in a cycle the quiesceMode line of UAG5 is a note, which goes to no log.
        $err[1] | Should -Match "\[ERROR\] \[validation\] \[warn\] row 3 \[UAG6\]: workbook Name 'UAG6' differs from the INI VM name 'UAGFAIL'"
        @($err | Where-Object { $_ -match 'quiesceMode=true: the 26\.09 package honors it' }).Count | Should -Be 0
        @($err | Where-Object { $_ -match '\[ERROR\] \[child\]   \[2/2\] UAG6: \[FAILED\] UAGFAIL: exit code 0 but no' }).Count | Should -Be 1
        (Get-Content (Join-Path $script:Run1 'manifest.json') -Raw | ConvertFrom-Json).parameters.ErrorLog | Should -Be '' -Because 'the default log needs no record: a resume finds it in the run folder'
    }
    It 'writes the results of the run with the column Process; no secret is in any file of the run' {
        $csv = @(Import-Csv (Join-Path $script:Run1 'results.csv'))
        @($csv | ForEach-Object { "$($_.Name):$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @(
            'UAG5:export:ok:this', 'UAG5:shutdown:ok:this', 'UAG5:deploy:ok:this', 'UAG5:verify:ok:this', 'UAG5:import:ok:this', 'UAG5:verify2:ok:this', 'UAG5:cutover:ok:this',
            'UAG6:export:ok:this', 'UAG6:shutdown:ok:this', 'UAG6:deploy:failed:this', 'UAG6:restore:ok:this')
        @($csv | Where-Object { $_.DurationSec -eq '' }).Count | Should -Be 0 -Because 'every step of this process is timed'
        (Get-Content (Join-Path $script:Run1 'manifest.json') -Raw | ConvertFrom-Json).parameters.NoConsoleLog | Should -BeFalse
        Assert-NoSecret $script:Out1
    }
    It 'a resume lists every step of the run, the earlier ones marked, appends to console.log and rewrites summary.txt for the whole run' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$($script:Run1)' -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = ($r.Output -replace '\s+', ' ')
        # The table: the steps of the first process marked earlier, each with the duration the first process wrote into its
        # results; the rows of the resume as before.
        $r.Output | Should -Match '(?m)^  Name  Fqdn                   Step      Result   DurationSec  Process$'
        $r.Output | Should -Match '(?m)^  UAG5  uag5-adm\.example\.test  cutover   ok        +\d+\.\d\d  earlier$'
        $r.Output | Should -Match '(?m)^  UAG6  uag6-adm\.example\.test  shutdown  ok        +\d+\.\d\d$'
        $flat | Should -Match "Process: 'earlier' marks a step an earlier process of this run ran, read from the state file of its row\. Its duration is the one the earlier process wrote into its results; it is empty where none was written\."
        $flat | Should -Match 'Steps OK or skipped: \d+ Steps failed, not settled or with differences: 1 Rows for review: 0 Rows needing action: 0 Rows not attempted: 0 Steps of earlier processes of this run: 8 Rows: 1 of 2 in service'
        $flat | Should -Match 'What failed -+ UAG6: failed at deploy'
        $csv = @(Import-Csv (Join-Path $script:Run1 'results.csv'))
        @($csv | Where-Object Process -eq 'earlier' | ForEach-Object { "$($_.Name):$($_.Step):$($_.Result)" }) | Should -Be @(
            'UAG5:export:ok', 'UAG5:shutdown:ok', 'UAG5:deploy:ok', 'UAG5:verify:ok', 'UAG5:import:ok', 'UAG5:verify2:ok', 'UAG5:cutover:ok', 'UAG6:export:ok') -Because 'the steps the resume ran again (shutdown, deploy, restore of UAG6) are its own rows now'
        $first = @(Get-Content (Join-Path $script:Work 'results-first.json') -Raw | ConvertFrom-Json)
        foreach ($e in @($csv | Where-Object Process -eq 'earlier')) {
            $was = $first | Where-Object { $_.Name -eq $e.Name -and $_.Step -eq $e.Step }
            [double]$e.DurationSec | Should -Be ([double]$was.DurationSec) -Because "the duration of $($e.Name) $($e.Step) is the one the first process wrote; the state file keeps none"
        }
        @($csv | Where-Object Process -eq 'this' | ForEach-Object { "$($_.Name):$($_.Step):$($_.Result)" }) | Should -Be @('UAG5:cycle:skipped', 'UAG6:export:skipped', 'UAG6:shutdown:ok', 'UAG6:deploy:failed', 'UAG6:restore:ok')
        ($csv | Where-Object { $_.Name -eq 'UAG5' -and $_.Step -eq 'export' }).Evidence | Should -Match 'export[\\/]UAG5[\\/]' -Because 'the evidence of an earlier step comes from its state record'
        # console.log: two processes, two headers, the first process untouched.
        $log = @([IO.File]::ReadAllLines((Join-Path $script:Run1 'console.log')))
        $heads = @($log | Where-Object { $_ -like '# ==== *' })
        $heads.Count | Should -Be 2
        $heads[0] | Should -Match 'console log of a new run'; $heads[1] | Should -Match 'console log of a resume of the run'
        $second = [array]::IndexOf($log, $heads[1])
        $log[$second - 1] | Should -Be ''
        $log[$second - 2] | Should -Be '        -Apply' -Because 'the lines of the first process stand as they were'
        (Flat @($log | Select-Object -Skip ($second + 1) -First 12)) | Should -Match ('Run settings -+ Resuming run ' + [regex]::Escape($script:Run1) + ' \(mode Cycle, started ') -Because 'the lines of the resume shown before its records opened are in the file too, in their order'
        # summary.txt and errors.log of the whole run.
        $sum = @([IO.File]::ReadAllLines((Join-Path $script:Run1 'summary.txt')))
        (Get-HeadField $sum 'Written') | Should -Match 'by a resume of the run$'
        ($sum | Where-Object { $_ -match '^  UAG5 ' }) | Should -Match '^  UAG5  done    cutover \(ok\)  \d+ s$' -Because 'the steps of UAG5 ran in the first process, which wrote their durations'
        @(Get-Content (Join-Path $script:Run1 'errors.log') | Where-Object { $_ -like '# *' }).Count | Should -Be 1 -Because 'one error log for the run: the resume appends'
        @(Get-Content (Join-Path $script:Run1 'errors.log') | Where-Object { $_ -match '\[child\].*UAG6: \[FAILED\] UAGFAIL' }).Count | Should -Be 2
        Assert-NoSecret $script:Out1
    }
    It 'a resume refused before its first step is on record too: the error, the console text, the summary' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$($script:Run1)' -Only NOPE -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'ERROR: 1 validation error\(s\) against the run being resumed\. Nothing was done\.'
        $flat | Should -Match 'Run stopped -+ \[stopped\] The run stopped on an error: 1 validation error\(s\) against the run being resumed\. Nothing was done\. What the run did so far is recorded; the rows not done: UAG6: failed at deploy'
        $flat | Should -Match ([regex]::Escape("Run folder: $($script:Run1) Summary: summary.txt"))
        $sum = @([IO.File]::ReadAllLines((Join-Path $script:Run1 'summary.txt')))
        (Get-HeadField $sum 'Why') | Should -Match '^Why: the run stopped on an error: 1 validation error\(s\) against the run being resumed\. Nothing was done; exit code 1\.'
        @(Get-Content (Join-Path $script:Run1 'errors.log') | Where-Object { $_ -match '\[ERROR\] \[run\] ERROR: 1 validation error\(s\) against the run being resumed' }).Count | Should -Be 1
        @([IO.File]::ReadAllLines((Join-Path $script:Run1 'console.log')) | Where-Object { $_ -like '# ==== *' }).Count | Should -Be 3
        # The results still hold the whole run, every step from the state files.
        @(Import-Csv (Join-Path $script:Run1 'results.csv') | ForEach-Object Process | Sort-Object -Unique) | Should -Be @('earlier')
        # A resume without -Apply is a dry run: nothing of the run folder changes.
        $before = @(Get-ChildItem -LiteralPath $script:Run1 -Recurse -File | ForEach-Object { "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" })
        $d = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$($script:Run1)' -Credential `$global:Cred -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $d.Output | Should -Match 'DRY RUN: nothing was created'
        @(Get-ChildItem -LiteralPath $script:Run1 -Recurse -File | ForEach-Object { "$($_.FullName) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" }) | Should -Be $before
    }
}

Describe 'A run stopped in its middle, then resumed: complete results' {
    BeforeAll {
        # The stop falls in the verification of the new appliance: export, shutdown and deploy are done.
        $script:StopAt = "`$global:StopAt = '^GET https://uag5-adm\.example\.test:9443/rest/v1/config/settings`$'`n"
        $script:OffPrelude = $script:Prelude + "`$global:Power['vm-5'] = 'POWERED_OFF'`n"
    }
    It 'Ctrl+C: the finally of the run writes the results with their durations, summary.txt and the section on the console; no catch block ran' {
        Reset-Pkg
        $script:Out2 = Join-Path $script:Work 'out2'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + $script:StopStub + $script:StopAt) -Arguments "$(Get-CycleArgs 'one.csv' $script:Out2) -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $script:Run2s = Get-RunDir $script:Out2
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Not -Match 'ERROR:' -Because 'a stopped pipeline runs no catch block'
        $flat | Should -Not -Match ' Results -+ ' -Because 'nothing after the try of the run is reached'
        $flat | Should -Match 'Run stopped -+ \[stopped\] The run was stopped before its end \(Ctrl\+C in its console\)\. What the run did so far is recorded; the rows not done: UAG5: in progress, last step deploy \(ok\): the run ended before the row did'
        $flat | Should -Match 'Open: deploy[\\/]UAG5[\\/]UAG5NEW\.transcript\.txt Old VM: powered off by this run at \d\d:\d\d:\d\d; the row is back in service only when its replacement is, or when a resume powers the old VM on again' -Because 'in place, a stop past the shutdown leaves the old VM off: the console says so'
        $flat | Should -Match ('Next: resume \(the command below\): the row continues at its first step not done\. To resume \(the passwords and credentials still needed are asked for again\): .*' + [regex]::Escape("-Resume '$($script:Run2s)'") + ' ` -Apply')
        $flat | Should -Match ([regex]::Escape("Run folder: $($script:Run2s) Summary: summary.txt (what ran, where each row stands, what is next) Console log: console.log (what this console showed) Error log: errors.log"))
        $st = Get-Content (Join-Path $script:Run2s 'state/UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'deployed'; $st.steps.PSObject.Properties['verify'] | Should -BeNullOrEmpty
        # The rows the cycle never handed to main are written all the same, with their durations.
        $csv = @(Import-Csv (Join-Path $script:Run2s 'results.csv'))
        @($csv | ForEach-Object { "$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @('export:ok:this', 'shutdown:ok:this', 'deploy:ok:this')
        @($csv | Where-Object { $_.DurationSec -eq '' }).Count | Should -Be 0
        $script:StoppedCsv = $csv
        $sum = @([IO.File]::ReadAllLines((Join-Path $script:Run2s 'summary.txt')))
        $sum | Should -Contain 'Why:        the run was stopped before its end (Ctrl+C in its console).'
        $sum | Should -Contain 'Rows:       1 (1 in progress)'
        ($sum | Where-Object { $_ -match '^  UAG5 ' }) | Should -Match '^  UAG5  in progress  deploy \(ok\)  \d+ s$'
        $log = @([IO.File]::ReadAllLines((Join-Path $script:Run2s 'console.log')))
        $log | Should -Contain '  Run stopped'
        $log[-1] | Should -Be '    Error log:   errors.log (every failure and warning, with its stage)' -Because 'the last line the console showed'
        @(Get-Content (Join-Path $script:Run2s 'run.log') | Where-Object { $_ -match ' end outcome=' }).Count | Should -Be 0 -Because 'run.log is written as before: a stopped run has no end line'
    }
    It 'the resume writes the whole run: the steps of the stopped process from the state files, then its own' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:OffPrelude -Arguments "-Resume '$($script:Run2s)' -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'Rows: 1 of 1 in service \(done\)\.'
        $flat | Should -Not -Match 'What failed' -Because 'every row is done'
        $flat | Should -Not -Match 'Run stopped'
        $flat | Should -Match 'Steps of earlier processes of this run: 3'
        $csv = @(Import-Csv (Join-Path $script:Run2s 'results.csv'))
        @($csv | ForEach-Object { "$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @('export:ok:earlier', 'shutdown:ok:earlier', 'deploy:ok:earlier', 'verify:ok:this', 'import:ok:this', 'verify2:ok:this', 'cutover:ok:this')
        foreach ($e in @($csv | Where-Object Process -eq 'earlier')) {
            [double]$e.DurationSec | Should -Be ([double]($script:StoppedCsv | Where-Object Step -eq $e.Step).DurationSec) -Because "the stopped process wrote the duration of its $($e.Step) at Ctrl+C; the state file keeps none"
        }
        ($csv | Where-Object Step -eq 'shutdown').Detail | Should -Match "^'UAG5' powered off"
        $json = @(Get-Content (Join-Path $script:Run2s 'results.json') -Raw | ConvertFrom-Json)
        $json.Count | Should -Be 7; $json[0].Process | Should -Be 'earlier'
        $sum = @([IO.File]::ReadAllLines((Join-Path $script:Run2s 'summary.txt')))
        $sum | Should -Contain 'Why:        the run ended: every row it worked on reached its end; exit code 0.'
        $sum | Should -Contain '  Nothing: every row is done.'
        $sum | Should -Contain '  Nothing to resume: every row is done.'
        ($sum | Where-Object { $_ -match '^  UAG5 ' }) | Should -Match '^  UAG5  done    cutover \(ok\)  \d+ s$' -Because 'every step of the run is timed: three by the stopped process, four by the resume'
        Assert-NoSecret $script:Out2
    }
    It 'a process killed outright writes nothing more: the console log holds the lines up to the kill, and the resume still gives complete results' {
        Reset-Pkg
        $out = Join-Path $script:Work 'out3'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + $script:StopStub + $script:StopAt + "`$global:StopHard = `$true`n") -Arguments "$(Get-CycleArgs 'one.csv' $out) -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Not -Be 0
        $run = Get-RunDir $out
        Test-Path -LiteralPath (Join-Path $run 'summary.txt') | Should -BeFalse -Because 'nothing runs after a kill'
        Test-Path -LiteralPath (Join-Path $run 'results.csv') | Should -BeFalse
        $log = @([IO.File]::ReadAllLines((Join-Path $run 'console.log')))
        @($log | Where-Object { $_ -match '^  \[1/1\] UAG5: \[OvfDeployed\] UAG5NEW \(0(\.\d)? min\)$' }).Count | Should -Be 1 -Because 'each line is appended the moment it ends'
        @($log | Where-Object { $_ -match 'waiting for the admin API at https://uag5-adm\.example\.test:9443' }).Count | Should -Be 1
        $log | Should -Not -Contain '  Run stopped'
        @(Get-Content (Join-Path $run 'errors.log')).Count | Should -BeGreaterThan 0
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:OffPrelude -Arguments "-Resume '$run' -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:Pw)" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $csv = @(Import-Csv (Join-Path $run 'results.csv'))
        @($csv | ForEach-Object { "$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @('export:ok:earlier', 'shutdown:ok:earlier', 'deploy:ok:earlier', 'verify:ok:this', 'import:ok:this', 'verify2:ok:this', 'cutover:ok:this')
        @($csv | Where-Object Process -eq 'earlier' | Where-Object { $_.DurationSec -ne '' }).Count | Should -Be 0 -Because 'the killed process wrote no results, and a state file keeps no duration: unknown, never 0'
        @(Get-Content (Join-Path $run 'results.json') -Raw | ConvertFrom-Json)[0].DurationSec | Should -BeNullOrEmpty
        ([IO.File]::ReadAllLines((Join-Path $run 'summary.txt')) | Where-Object { $_ -match '^  UAG5 ' }) | Should -Match '^  UAG5  done    cutover \(ok\)  \d+ s \(3 steps not timed\)$'
    }
}

Describe 'A dry run, -NoConsoleLog, -ErrorLog and the prompts of a console, end to end' {
    It 'a dry run writes nothing under the output folder: no run folder, no console log, no error log' {
        Reset-Pkg
        $out = Join-Path $script:Work 'out-dry'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments (Get-CycleArgs 'two.csv' $out) -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'DRY RUN: nothing was created'
        Test-Path -LiteralPath $out | Should -BeFalse
        $r.Output | Should -Not -Match 'console\.log|summary\.txt|errors\.log'
        # With -ErrorLog a dry run still writes the file the parameter names, as before.
        $logs = Join-Path $script:Work 'dry-logs'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$(Get-CycleArgs 'two.csv' $out) -ErrorLog '$logs/'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0
        Test-Path -LiteralPath $out | Should -BeFalse
        @(Get-Content (Join-Path $logs 'uag-automated-deploy-errors.log') | Where-Object { $_ -match '\[validation\] \[warn\] row 3 \[UAG6\]: workbook Name' }).Count | Should -Be 1
    }
    It 'Export with a failed row: What failed in the words of the mode, the resume command without -Apply, the records in the run folder' {
        $out = Join-Path $script:Work 'out-exp'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $run = Get-RunDir $out
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'Done\. Steps OK or skipped: 1 Steps failed, not settled or with differences: 1 Run folder:'
        $flat | Should -Match 'What failed -+ UAG2: failed at export Reason: REDIRECT: .* Open: state[\\/]UAG2\.json Next: fix the cause, then resume \(the command below\): the row runs again\.'
        $flat | Should -Match ([regex]::Escape("-Resume '$run'") + '$') -Because 'Export has no -Apply'
        foreach ($f in 'summary.txt', 'console.log', 'errors.log', 'results.csv', 'results.json') { Test-Path -LiteralPath (Join-Path $run $f) | Should -BeTrue -Because $f }
        @(Get-Content (Join-Path $run 'errors.log') | Where-Object { $_ -match '\[ERROR\] \[export\] export UAG2: REDIRECT' }).Count | Should -Be 1
        @([IO.File]::ReadAllLines((Join-Path $run 'summary.txt'))) | Should -Contain 'Rows:       2 (1 done, 1 failed)'
        Assert-NoSecret $out
    }
    It '-NoConsoleLog keeps no console log, is recorded in the manifest and comes back on a resume; -ErrorLog names the error log and wins' {
        $out = Join-Path $script:Work 'out-nolog'
        $logs = Join-Path $script:Work 'own-logs'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp.csv' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -NoConsoleLog -ErrorLog '$logs/'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $run = Get-RunDir $out
        Test-Path -LiteralPath (Join-Path $run 'console.log') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $run 'errors.log') | Should -BeFalse -Because '-ErrorLog names the error log'
        @(Get-Content (Join-Path $logs 'uag-automated-deploy-errors.log') | Where-Object { $_ -match '\[export\] export UAG2' }).Count | Should -Be 1
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match ('Console log: not kept \(-NoConsoleLog, or it could not be written\) Error log: ' + [regex]::Escape((Join-Path $logs 'uag-automated-deploy-errors.log')) + ' \(-ErrorLog\)')
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.NoConsoleLog | Should -BeTrue
        (Flat @([IO.File]::ReadAllLines((Join-Path $run 'summary.txt')))) | Should -Match 'console\.log Not kept in this run'
        # The resume: the switch comes back with the others, and no console log is written.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        ($r2.Output -replace '\s+', ' ') | Should -Match '\[resume\] from the run, not given again: .*-NoConsoleLog'
        Test-Path -LiteralPath (Join-Path $run 'console.log') | Should -BeFalse
        # Given again with the other value, it is the resume's own choice: the console log starts with this process.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -ThrottleLimit 1 -NoConsoleLog:`$false" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        @([IO.File]::ReadAllLines((Join-Path $run 'console.log')))[0] | Should -Match 'console log of a resume of the run'
    }
    It 'on a console: a question with its typed answer and a password as (hidden) are lines of console.log; the typed password is in no file' {
        $out = Join-Path $script:Work 'out-con'
        $c = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/exp-one.csv' -OutputRoot '$out' -ThrottleLimit 1" -Answers @('', 'SECURE:Sup3rSecretPw!') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 0 -Because $c.Output
        $c.Output | Should -Match 'ANSWERS-LEFT: 0'
        $c.Flat | Should -Not -Match 'What failed' -Because 'every row is done'
        $run = Get-RunDir $out
        $log = @([IO.File]::ReadAllLines((Join-Path $run 'console.log')))
        $log | Should -Contain '  UAG local admin (used for every selected appliance)'
        $log | Should -Contain '  User name [admin]:'
        $log | Should -Contain '  Password for user admin: (hidden)'
        ($log -join "`n") | Should -Not -Match '<<secret>>|\*{3,}' -Because 'the echo of the keyboard is not a line of the log'
        @([IO.File]::ReadAllLines((Join-Path $run 'summary.txt'))) | Should -Contain '  Nothing: every row is done.'
        Assert-NoSecret $out
    }
    It 'the help names the switch and the default of the error log' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help' -WorkingDirectory $script:Work
        $flat = ($h.Output -replace '\s+', ' ')
        $flat | Should -Match '-NoConsoleLog Keep no console\.log in the run folder\.'
        $flat | Should -Match '-ErrorLog <path> Error log \(file or folder; a folder gets uag-automated-deploy-errors\.log\)\. Default since 0\.10\.3: errors\.log in the run folder'
        $flat | Should -Match 'summary\.txt: what ran, where each row stands, what failed and what to do next'
        foreach ($l in $h.Lines) { ([string]$l).Length | Should -BeLessOrEqual 78 -Because $l }
    }
}
