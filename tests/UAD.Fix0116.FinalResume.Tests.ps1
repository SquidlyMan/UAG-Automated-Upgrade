# UAG-Automated-Deploy.ps1 0.11.6: what a resume reads, judges and says.
# Each test has the shape of a run which went wrong before:
# - An Import resume reports again a row its run had reported as SKIPPED for
#    want of an export file.
# - Under -NoVCenterCheck the judgment of an interrupted child makes no
#    vCenter call.
# - "Before" is told by the start each manifest records, never by the names
#    of the run folders alone.
# - The record adminSaml.imported is true only after an accepted PUT.
# - A resume with no child left and no vCenter credential states its own
#    rule, not the words of a deployment.
# Every web cmdlet is a stub or throws; the runs in a child process carry
# the stub prelude of the end-to-end tests, and nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $SkipCertificateCheck = $false
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    # No request of this file leaves the process: a call nobody stubbed fails loudly.
    function Invoke-WebRequest { throw 'STUB: no network in this test' }
    function Invoke-RestMethod { throw 'STUB: no network in this test' }
    # Never the machine-wide folder of the stand-in package for a unit test of this file.
    function Get-UagOmnissaDir { return (Join-Path $script:Work 'omnissa') }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116-fr-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Sec([string]$s) { return (ConvertTo-SecureString $s -AsPlainText -Force) }
    # The message of the error a script block ends with ('' when it ends without one).
    function Get-Thrown([scriptblock]$Block) { try { $null = & $Block } catch { return [string]$_.Exception.Message }; return '' }
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    # A plan of the good INI (VM UAG1 at vcenter.example.test, no password in its target);
    # -Blocks gives it the block fields of a cycle, as main does.
    function New-GoodPlan([switch]$Blocks) {
        $p = Get-UagDeployPlan -Row (New-Row @{}) -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
        if ($Blocks) { $null = Get-UagCycleBlocks -Plans @($p) }
        return $p
    }
    # The stub prelude of the end-to-end tests, taken from their file as UAD.Fix0116.Texts.Tests.ps1
    # takes it: two appliances with a store each (uag5-adm, uag6-adm), admin SAML off on both.
    $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
    $open = "`$script:Prelude = @'"
    $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
    $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
    $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
    $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
               chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
    foreach ($n in 5, 6) {
        $o = $agg1 | ConvertFrom-Json -Depth 100
        $o.systemSettings.uagName = "UAG$n"; $o.generalSettings.ip0 = "192.0.2.${n}0"; $o.generalSettings.ip1 = "198.51.100.${n}0"
        $o.adminSAMLSettings.enable = $false
        $live["agg$n"] = $o | ConvertTo-Json -Depth 100
    }
    $live['agg6new'] = $agg1
    $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
    $script:BasePrelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
    $script:PwD = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
    function Get-E2EPrelude([string]$Pkg = '') { return $script:BasePrelude + "`n`$global:FakePkg = '$Pkg'`n" + $script:PwD + "`n" }
    function Invoke-Run([string]$Arguments, [string]$Wd, [string]$Pkg = '') { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $Pkg) -Arguments $Arguments -WorkingDirectory $Wd) }
    # One row of a run set back (a resume then has it to do): the state word and the result of one step.
    function Set-RowState([string]$Run, [string]$Name, [string]$State, [string]$Step, [string]$Result) {
        $p = Join-Path $Run 'state' "$Name.json"
        $st = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $st.state = $State
        if ($Step) { $st.steps.$Step.result = $Result }
        [IO.File]::WriteAllText($p, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    }
    function Get-RunOf([string]$Out, [string]$Like) { return (Get-ChildItem (Join-Path $Out 'runs') -Directory | Where-Object Name -like $Like | Select-Object -First 1).FullName }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'an Import resume reports a row with no export file as its run did' {
    BeforeAll {
        $script:R1 = Join-Path $script:Work 'r1'; $null = New-Item -ItemType Directory -Path $script:R1 -Force
        [IO.File]::WriteAllText("$($script:R1)/exp.csv", "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        [IO.File]::WriteAllText("$($script:R1)/imp.csv", "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`nuag6-adm.example.test,UAG6,Prod,9443,,Y`n")
        $script:R1Export = Invoke-Run "-Mode Export -Workbook '$($script:R1)/exp.csv' -OutputRoot '$($script:R1)/out-exp' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" $script:R1
        $script:R1ExportRun = Get-RunOf "$($script:R1)/out-exp" '*-export'
        $script:ImpTail = "-Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -NoGuide"
        $script:Skipped = 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 3 UAG6 Prod uag6-adm\.example\.test 9443'
        $script:NotPart = 'row 3 \[UAG6\] is not part of the run being resumed and is left out'
        # What a run or a resume left behind for the row with no export file.
        function Assert-Reported($R, [string]$Run) {
            $R.ExitCode | Should -Be 0 -Because $R.Output
            $f = Flat $R.Lines
            $f | Should -Match $script:Skipped
            $f | Should -Not -Match 'is not part of the run being resumed'
            $f | Should -Match 'UAG6 uag6-adm\.example\.test import noJson'
            @(Get-Content (Join-Path $Run 'results.csv') | Where-Object { $_ -match '"UAG6".*"import","noJson".*"no export file for this appliance; appliance unchanged"' }).Count | Should -Be 1 -Because 'the results hold the whole run'
            @(Get-ChildItem (Join-Path $Run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json') -Because 'no state file is written for a row with nothing to import'
            @((Get-Content (Join-Path $Run 'manifest.json') -Raw | ConvertFrom-Json).appliances | ForEach-Object name) | Should -Be @('UAG5')
        }
        # A row which now has a file in the source and no record in the run: left out, nothing sent to it.
        function Assert-LeftOut($R, [string]$Run, [string]$CallsFile) {
            $R.ExitCode | Should -Be 0 -Because $R.Output
            $f = Flat $R.Lines
            $f | Should -Match "\[note\] $($script:NotPart): a resume continues the rows its run started with \(UAG5\)\. Start a new run for it\."
            $f | Should -Not -Match 'SKIPPED, no export file'
            $f | Should -Not -Match 'UAG6 uag6-adm\.example\.test import'
            @(Get-Content -LiteralPath $CallsFile | Where-Object { $_ -match 'uag6-adm' }).Count | Should -Be 0 -Because 'nothing is sent to an appliance the run never had'
            @(Get-Content -LiteralPath $CallsFile | Where-Object { $_ -match 'uag5-adm' }).Count | Should -BeGreaterThan 0 -Because 'the calls of the run are on record: the row of the run was continued'
            @(Get-ChildItem (Join-Path $Run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json')
        }
    }
    It 'with -FromRun: the SKIPPED table and the results row import/noJson come back on the resume, for a run folder of 0.11.6 and for one as 0.11.5 wrote it' {
        $script:R1Export.ExitCode | Should -Be 0 -Because $script:R1Export.Output
        $out = "$($script:R1)/out-a"
        $r1 = Invoke-Run "-Mode Import -Workbook '$($script:R1)/imp.csv' -OutputRoot '$out' -FromRun '$($script:R1ExportRun)' $($script:ImpTail)" $script:R1
        $run = Get-RunOf $out '*-import'
        Assert-Reported $r1 $run
        # The resume of the same run: the import of UAG5 set back.
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r2 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide" $script:R1
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: -FromRun'
        Assert-Reported $r2 $run
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        # The run folder as 0.11.5 wrote it: its version, and none of the six keys of 0.11.6.
        $mp = Join-Path $run 'manifest.json'
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json -Depth 20
        $m.version = '0.11.5'
        foreach ($k in 'WorksheetName', 'OutputRoot', 'AllowNewest', 'SecretName', 'RootSecretName', 'AdminSecretName') { if ($m.parameters.PSObject.Properties[$k]) { $m.parameters.PSObject.Properties.Remove($k) } }
        [IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r3 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide" $script:R1
        Assert-Reported $r3 $run
        # An export of UAG6 appears in the source: the row has a file and no record in the run, so
        # the rule of the rows of a run leaves it out; importing it on a resume would change an
        # appliance the run never had.
        $src5 = @(Get-ChildItem (Join-Path $script:R1ExportRun 'export' 'UAG5') -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' })[0]
        $dir6 = Join-Path $script:R1ExportRun 'export' 'UAG6'; $null = New-Item -ItemType Directory -Path $dir6 -Force
        Copy-Item -LiteralPath $src5.FullName -Destination (Join-Path $dir6 ($src5.Name -replace '^uag5-adm', 'uag6-adm'))
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $calls = "$($script:R1)/calls-a.txt"
        $r4 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide; `$global:Calls | Out-File '$calls'" $script:R1
        Assert-LeftOut $r4 $run $calls
    }
    It 'with -JsonFolder: the row with no file is reported again; once a file is there it is left out, never imported on a resume' {
        $json = "$($script:R1)/json"; $null = New-Item -ItemType Directory -Path $json -Force
        $src5 = @(Get-ChildItem (Join-Path $script:R1ExportRun 'export' 'UAG5') -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' })[0]
        Copy-Item -LiteralPath $src5.FullName -Destination (Join-Path $json 'UAG5.json')
        $out = "$($script:R1)/out-b"
        $r1 = Invoke-Run "-Mode Import -Workbook '$($script:R1)/imp.csv' -OutputRoot '$out' -JsonFolder '$json' $($script:ImpTail)" $script:R1
        $run = Get-RunOf $out '*-import'
        Assert-Reported $r1 $run
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r2 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide" $script:R1
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: -JsonFolder'
        Assert-Reported $r2 $run
        Copy-Item -LiteralPath $src5.FullName -Destination (Join-Path $json 'UAG6.json')
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $calls = "$($script:R1)/calls-b.txt"
        $r3 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide; `$global:Calls | Out-File '$calls'" $script:R1
        Assert-LeftOut $r3 $run $calls
    }
    It 'outside Import mode a row the run never had is left out as before' {
        $out = "$($script:R1)/out-exp"
        [IO.File]::WriteAllText("$($script:R1)/exp.csv", "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`nuag6-adm.example.test,UAG6,Prod,9443,,Y`n")
        $calls = "$($script:R1)/calls-c.txt"
        $r = Invoke-Run "-Resume '$($script:R1ExportRun)' -Credential `$global:Cred -NoGuide; `$global:Calls | Out-File '$calls'" $script:R1
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Match "\[note\] $($script:NotPart)"
        @(Get-Content -LiteralPath $calls | Where-Object { $_ -match 'uag6-adm' }).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:R1ExportRun 'state' 'UAG6.json') | Should -BeFalse
    }
}

Describe 'under -NoVCenterCheck the judgment of an interrupted child makes no vCenter call' {
    BeforeAll {
        $script:VcCalls = [System.Collections.Generic.List[string]]::new()
        $script:VcUp = $true
        # Every web call of the functions under test lands here: nothing reaches a network.
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
            $script:VcCalls.Add("$Method $Uri")
            if (-not $script:VcUp) { throw [System.Net.Http.HttpRequestException]::new('No route to host (vcenter.example.test:443)') }
            if ("$Uri" -match '/api/session$') { if ($Method -eq 'DELETE') { return (New-StubResponse 200 'text/plain' '') }; return (New-StubResponse 201 'application/json' '"tok-1"') }
            if ("$Uri" -match '/api/vcenter/vm\?names=') { return (New-StubResponse 200 'application/json' '[{"name":"UAG1","vm":"vm-77","power_state":"POWERED_ON"}]') }
            throw "STUB: unexpected $Method $Uri"
        }
        function Get-Process { param([int]$Id, $ErrorAction) return $null }
        $script:R2Plan = New-GoodPlan -Blocks
        $script:R2Cred = [pscredential]::new('administrator@vsphere.local', (Sec 'x'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'r2-fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
        # A side-by-side row whose parent was stopped while its console child ran: step deploy
        # 'running', pid 0, a transcript ended by its marker and holding the success line.
        function Invoke-Judge([hashtable]$Over, [bool]$VcUp) {
            $script:VcCalls.Clear(); $script:VcUp = $VcUp
            $plan = $script:R2Plan
            $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work ('r2-' + [guid]::NewGuid().ToString('n'))) -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'r2-fleet.csv') -Rows @($plan.Row) -Parameters @{}
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'earlier'
            $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).AddMinutes(-30).ToString('o'); timedOut = $false } }
            $dir = Join-Path (Join-Path $run 'deploy') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $dir "$(ConvertTo-UagFileToken -Value $plan.VmName).transcript.txt"), "FAKE uagdeploy`nUAG virtual appliance $($plan.VmName) deployed successfully`n**********************`nPowerShell transcript end`nEnd time: 20261124120000`n**********************`n")
            $ctx = @{ RunDir = $run; InPlace = $false; NoVCenterCheck = $true; DeployDir = $script:Pkg; ManifestHost = [Environment]::MachineName; Total = 1; VcCred = $null }
            foreach ($k in $Over.Keys) { $ctx[$k] = $Over[$k] }
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $ev = Get-UagChildEvidence -Plan $plan -State $st -RunDir $run
            $ev | Should -Not -BeNullOrEmpty
            $r = Resolve-UagInterruptedChild -Plan $plan -Context $ctx -State $st -Evidence $ev 6>$null 3>$null
            $now = Get-UagState -RunDir $run -Name 'UAG1'
            return [pscustomobject]@{ Outcome = [string]$r.Outcome; Deploy = [string]$now.steps.deploy.result; Detail = [string]$now.steps.deploy.detail; Calls = @($script:VcCalls) }
        }
    }
    AfterEach { $script:UagVcCredByHost = @{} }
    It 'the plan: a target with no password, so a credential in the process is one the script could log in with' {
        $script:R2Plan.TargetInfo.HostName | Should -Be 'vcenter.example.test'
        $script:R2Plan.TargetInfo.HasPassword | Should -BeFalse
    }
    It 'with the credential of the launch copies in the process: no web call, the transcript alone decides' {
        $o = Invoke-Judge @{ VcCred = $script:R2Cred } $true
        @($o.Calls).Count | Should -Be 0 -Because "the script makes no vCenter call of its own with -NoVCenterCheck; seen: $($o.Calls -join ' | ')"
        $o.Outcome | Should -Be 'ready'
        $o.Deploy | Should -Be 'ok'
        $o.Detail | Should -Match 'the replacement is not checked \(-NoVCenterCheck\)'
    }
    It 'on a computer which cannot reach the vCenter API the row is judged the same way, and is not failed and deployed again' {
        $o = Invoke-Judge @{ VcCred = $script:R2Cred } $false
        @($o.Calls).Count | Should -Be 0
        $o.Outcome | Should -Be 'ready'
        $o.Deploy | Should -Be 'ok'
    }
    It 'a credential of the table -VCenterCredentialByHost changes nothing either, and no credential at all reads as before' {
        $script:UagVcCredByHost = @{ 'vcenter.example.test' = $script:R2Cred }
        $o = Invoke-Judge @{} $true
        @($o.Calls).Count | Should -Be 0
        $o.Outcome | Should -Be 'ready'
        $script:UagVcCredByHost = @{}
        $a = Invoke-Judge @{} $true
        @($a.Calls).Count | Should -Be 0
        $a.Outcome | Should -Be 'ready'
    }
    It 'without the switch the replacement is still read in vCenter, as before: login, one lookup, logout' {
        $o = Invoke-Judge @{ NoVCenterCheck = $false; VcCred = $script:R2Cred } $true
        @($o.Calls | ForEach-Object { ($_ -split ' ')[0] }) | Should -Be @('POST', 'GET', 'DELETE')
        $o.Outcome | Should -Be 'ready'
        $o.Detail | Should -Match 'the replacement is POWERED_ON'
        $down = Invoke-Judge @{ NoVCenterCheck = $false; VcCred = $script:R2Cred } $false
        $down.Outcome | Should -Be 'failed' -Because 'with the lookup on, a replacement which cannot be read is not called deployed'
    }
}

Describe 'a resume tells the run folders before its own by the start each manifest records' {
    BeforeAll {
        # A run folder as the script leaves it: the manifest with its start, the state file of the
        # row with its export step ok, the deployment INI. -Started '' writes a manifest with no start.
        function New-RunFolder {
            param([string]$Out, [string]$Leaf, [string]$Mode, [string]$Started, [string]$Row = 'UAG5')
            $run = Join-Path (Join-Path $Out 'runs') $Leaf
            $exp = Join-Path (Join-Path $run 'export') $Row
            $null = New-Item -ItemType Directory -Path $exp -Force
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $stamp = if ($Leaf -match '^(\d{8}-\d{6})') { $Matches[1] } else { '20261124-090000' }
            [IO.File]::WriteAllText((Join-Path $exp "$($Row.ToLowerInvariant())-adm.example.test-settings-$stamp.ini"), "[General]`nuagName=$Leaf`n")
            $m = [ordered]@{ script = 'UAG-Automated-Deploy.ps1'; version = '0.11.6'; mode = $Mode }
            if ($Started) { $m['started'] = $Started }
            $m['parameters'] = [ordered]@{ Mode = $Mode; Redact = $false; AdminUIINI = $false }
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ($m | ConvertTo-Json -Depth 5))
            $st = [ordered]@{ name = $Row; state = 'exported'; steps = [ordered]@{ export = [ordered]@{ result = 'ok'; at = '2026-11-24T09:00:00Z'; detail = ''; files = @() } } }
            [IO.File]::WriteAllText((Join-Path $run "state/$Row.json"), ($st | ConvertTo-Json -Depth 6))
            return $run
        }
        # As main calls it on a resume: the name of the run folder and the folder itself.
        function Find-Before([string]$Out, [string]$Own) { return (Find-UagRunExportIni -OutputRoot $Out -Name 'UAG5' -BeforeRun (Split-Path -Leaf $Own) -BeforeRunDir $Own) }
        function Resolve-Before([string]$Out, [string]$Own) {
            return (Resolve-UagRowSource -Row ([pscustomobject]@{ Name = 'UAG5'; IniFile = ''; CloneFrom = '' }) -IniRoot $Out -BaselineRoot (Join-Path $Out 'baseline') -OutputRoot $Out -RowNames @('UAG5') -BeforeRun (Split-Path -Leaf $Own) -BeforeRunDir $Own)
        }
        function New-Out([string]$Tag) { return (Join-Path $script:Work ("r3-$Tag-" + [guid]::NewGuid().ToString('n'))) }
    }
    It 'reads the start of a run from its manifest as an instant, and nothing where none is recorded' {
        $out = New-Out 'inst'
        $a = New-RunFolder $out '20261124-180000-export' 'Export' '2026-11-24T18:00:00+09:00'
        (Get-UagRunStartInstant -RunDir $a) | Should -Be ([datetime]::new(2026, 11, 24, 9, 0, 0, [DateTimeKind]::Utc))
        (Get-UagRunStartInstant -RunDir $a).Kind | Should -Be 'Utc'
        $b = New-RunFolder $out '20261124-190000-export' 'Export' ''
        (Get-UagRunStartInstant -RunDir $b) | Should -Be ([datetime]::MinValue)
        (Get-UagRunStartInstant -RunDir (Join-Path $out 'runs' 'nope')) | Should -Be ([datetime]::MinValue)
        [IO.File]::WriteAllText((Join-Path $b 'manifest.json'), '{ not json')
        (Get-UagRunStartInstant -RunDir $b) | Should -Be ([datetime]::MinValue)
    }
    It 'the plain case: the export older than the run being resumed, never its own nor a later one' {
        $out = New-Out 'a'
        $old = New-RunFolder $out '20261120-100000-export' 'Export' '2026-11-20T10:00:00Z'
        $own = New-RunFolder $out '20261124-090000-cycle' 'Cycle' '2026-11-24T09:00:00Z'
        $null = New-RunFolder $out '20261124-120000-export' 'Export' '2026-11-24T12:00:00Z'
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG5').Run | Should -Match '20261124-120000-export$' -Because 'a fresh run takes the newest'
        $r = Find-Before $out $own
        $r.Run | Should -Be $old
        @($r.Skipped).Count | Should -Be 0 -Because 'no note for the run folders a resume does not read'
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG5' -BeforeRun (Split-Path -Leaf $own) -BeforeRunDir "$own/").Run | Should -Be $old -Because 'a trailing separator on the folder changes nothing'
    }
    It 'a run folder copied before its resume: the copy and the original start at one instant, so neither is a source' {
        $out = New-Out 'b'
        $old = New-RunFolder $out '20261120-100000-export' 'Export' '2026-11-20T10:00:00Z'
        $own = New-RunFolder $out '20261124-090000-cycle' 'Cycle' '2026-11-24T09:00:00Z'
        $null = New-RunFolder $out '20261124-120000-export' 'Export' '2026-11-24T12:00:00Z'
        $copy = Join-Path (Join-Path $out 'runs') 'cycle-uag5-copy'
        Copy-Item -LiteralPath $own -Destination $copy -Recurse; Protect-TestRunFolder -Path $copy
        (Find-Before $out $copy).Run | Should -Be $old -Because 'before 0.11.6 every name of a time stamp sorted before the name of the copy, and the run made after the plan was taken'
        # With the older export gone, nothing is left: the original folder of the run is not a source of its copy.
        Remove-Item -LiteralPath $old -Recurse -Force
        $r = Find-Before $out $copy
        [string]$r.Path | Should -Be ''
        $r.Later | Should -Be 2 -Because 'the original (the same start) and the later export; the copy itself is not counted'
    }
    It 'one output folder used from two time zones: the export the plan was made from is found again' {
        $out = New-Out 'c'
        # 09:00 UTC on a computer at UTC+9 names its folder 18:00; the cycle starts at 10:00 UTC on a computer at UTC.
        $exp = New-RunFolder $out '20261124-180000-export' 'Export' '2026-11-24T18:00:00+09:00'
        $own = New-RunFolder $out '20261124-100000-cycle' 'Cycle' '2026-11-24T10:00:00+00:00'
        (Find-Before $out $own).Run | Should -Be $exp
        $s = Resolve-Before $out $own
        $s.Kind | Should -Be 'run'
        $s.Error | Should -Be ''
    }
    It 'with only later run folders left the error counts them and no longer claims no export exists; still no note' {
        $out = New-Out 'd'
        $own = New-RunFolder $out '20261124-100000-cycle' 'Cycle' '2026-11-24T10:00:00Z'
        $null = New-RunFolder $out '20261124-120000-export' 'Export' '2026-11-24T12:00:00Z'
        $null = New-RunFolder $out '20261124-130000-export' 'Export' '2026-11-24T13:00:00Z'
        $null = New-RunFolder $out '20261124-140000-export' 'Export' '2026-11-24T14:00:00Z' -Row 'UAG9'
        $r = Find-Before $out $own
        [string]$r.Path | Should -Be ''
        $r.Later | Should -Be 2 -Because 'only the run folders holding an export of the row count'
        @($r.Skipped).Count | Should -Be 0
        $s = Resolve-Before $out $own
        $s.Kind | Should -Be 'none'
        @($s.Notes).Count | Should -Be 0 -Because 'no note for the folders a resume does not read'
        $runs = [regex]::Escape((Join-Path $out 'runs'))
        $s.Error | Should -Match "^IniFile is blank and no export of UAG5 from before the run being resumed was found: no baseline \(.*baseline.UAG5\), and 2 run folder\(s\) under $runs holding an export of it started at or after the run being resumed and were not read \(a resume deploys from what its dry run could read\)\. Save one with -Mode Export -SaveBaseline -Only UAG5, or name a kept INI in IniFile$"
        $s.Error | Should -Not -Match 'no export of UAG5 was found|no export in a run folder'
        # The folder being resumed reached by another spelling of its path (a link here; a share and
        # a drive letter elsewhere): the same name and the same start, so it is not counted.
        $alias = Join-Path $out 'alias'
        $linked = $false
        try { $null = New-Item -ItemType SymbolicLink -Path $alias -Target (Join-Path $out 'runs') -ErrorAction Stop; $linked = $true } catch { $linked = $false }
        if ($linked) {
            $viaLink = Find-Before $out (Join-Path $alias (Split-Path -Leaf $own))
            [string]$viaLink.Path | Should -Be ''
            $viaLink.Later | Should -Be 2 -Because 'the run being resumed is not one of the run folders left out'
        }
    }
    It 'counts the older run folders passed over next to the later ones, each with its note' {
        $out = New-Out 'e'
        $red = New-RunFolder $out '20261120-100000-export' 'Export' '2026-11-20T10:00:00Z'
        $m = Get-Content (Join-Path $red 'manifest.json') -Raw | ConvertFrom-Json; $m.parameters.Redact = $true
        [IO.File]::WriteAllText((Join-Path $red 'manifest.json'), ($m | ConvertTo-Json -Depth 5))
        $own = New-RunFolder $out '20261124-100000-cycle' 'Cycle' '2026-11-24T10:00:00Z'
        $null = New-RunFolder $out '20261124-120000-export' 'Export' '2026-11-24T12:00:00Z'
        $s = Resolve-Before $out $own
        $s.Kind | Should -Be 'none'
        @($s.Notes).Count | Should -Be 1
        $s.Notes[0] | Should -Match '^run folder 20261120-100000-export is passed over: its exports were made with -Redact'
        $s.Error | Should -Match 'and 1 run folder\(s\) under .* started at or after the run being resumed and were not read \(a resume deploys from what its dry run could read\)\. 1 older run folder\(s\) holding one were passed over \(the notes of the INI checks say why\)\. Save one with'
    }
    It 'a manifest recording no start: the names decide, as before; a folder being resumed whose name is no time stamp is placed by its start' {
        $out = New-Out 'f'
        $old = New-RunFolder $out '20261120-100000-export' 'Export' ''
        $own = New-RunFolder $out '20261124-090000-cycle' 'Cycle' '2026-11-24T09:00:00Z'
        $null = New-RunFolder $out '20261125-100000-export' 'Export' ''
        (Find-Before $out $own).Run | Should -Be $old
        (Find-Before $out $own).Later | Should -Be 1 -Because 'the walk goes newest first: the later folder is passed, by its name, before the older one is used'
        @((Find-Before $out $own).Skipped).Count | Should -Be 0
        # The folder renamed: its start, written as the stamp of a name, stands in for its name.
        $renamed = Join-Path (Join-Path $out 'runs') 'my-cycle'
        Rename-Item -LiteralPath $own -NewName 'my-cycle'
        (Find-Before $out $renamed).Run | Should -Be $old
        # Neither manifest records a start: the plain comparison of the two names.
        $out2 = New-Out 'g'
        $old2 = New-RunFolder $out2 '20261120-100000-export' 'Export' ''
        $own2 = New-RunFolder $out2 '20261124-090000-cycle' 'Cycle' ''
        $null = New-RunFolder $out2 '20261125-100000-export' 'Export' '2026-11-19T10:00:00Z'
        (Find-Before $out2 $own2).Run | Should -Be $old2
    }
    It 'with the name alone (-BeforeRun and no folder) the names are compared as before the fix' {
        $out = New-Out 'h'
        $old = New-RunFolder $out '20261120-100000-export' 'Export' '2026-11-20T10:00:00Z'
        $own = New-RunFolder $out '20261124-090000-cycle' 'Cycle' '2026-11-24T09:00:00Z'
        $null = New-RunFolder $out '20261124-120000-export' 'Export' '2026-11-24T12:00:00Z'
        $r = Find-UagRunExportIni -OutputRoot $out -Name 'UAG5' -BeforeRun (Split-Path -Leaf $own)
        $r.Run | Should -Be $old
        $out2 = New-Out 'i'
        $only = New-RunFolder $out2 '20261124-090000-cycle' 'Cycle' '2026-11-24T09:00:00Z'
        Find-UagRunExportIni -OutputRoot $out2 -Name 'UAG5' -BeforeRun (Split-Path -Leaf $only) | Should -BeNullOrEmpty -Because 'the run being resumed is not counted: its dry run found no export'
        Find-UagRunExportIni -OutputRoot $out2 -Name 'UAG5' -BeforeRun (Split-Path -Leaf $only) -BeforeRunDir $only | Should -BeNullOrEmpty
    }
    It 'main hands the folder of the resume over with its name' {
        $main = [IO.File]::ReadAllText($script:Script)
        $main | Should -Match ([regex]::Escape('$beforeRunDir = if ($beforeRun) { [string]$runDir } else { '''' }'))
        $main | Should -Match ([regex]::Escape('-RowNames $allRowNames -BeforeRun $beforeRun -BeforeRunDir $beforeRunDir'))
        $main | Should -Match ([regex]::Escape('Find-UagRunExportIni -OutputRoot $OutputRoot -Name $source -BeforeRun $BeforeRun -BeforeRunDir $BeforeRunDir'))
        (Get-Command Find-UagRunExportIni).Parameters.Keys | Should -Contain 'BeforeRun' -Because 'the parameter -BeforeRun stays'
        (Get-Command Resolve-UagRowSource).Parameters.Keys | Should -Contain 'BeforeRunDir'
    }
}

Describe 'the record adminSaml of a cycle row says imported only after an accepted PUT' {
    BeforeAll {
        # The import of a cycle row with everything around it a stub: the export of the old
        # appliance turns admin SAML on, the INI of the replacement leaves it off.
        $script:R5Out = $null
        $script:R5Seen = [System.Collections.Generic.List[string]]::new()
        function Test-UiInteractive { return $false }
        function Get-UagRunExportFiles { param([string]$RunDir, [string]$Name, [switch]$ExportOnly) return [pscustomobject]@{ Json = (Join-Path $RunDir 'x.json'); AuthMethods = @() } }
        function Read-Utf8File { param([string]$Path) if ($Path -like '*x.json') { return '{}' }; return [IO.File]::ReadAllText($Path) }
        function Test-UagSettingsStructure { param($Json) return [pscustomobject]@{ Ok = $true; Problems = @(); Object = ('{"systemSettings":{"uagName":"old","quiesceMode":false},"generalSettings":{"ip0":"203.0.113.1"},"adminSAMLSettings":{"enable":true}}' | ConvertFrom-Json) } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, $AdminSamlOn) $script:R5Seen.Add("auth saml=$([bool]$AdminSamlOn)"); return [pscustomobject]@{ Mode = 'JWT'; Token = ''; Headers = @{}; BaseUri = 'https://new' } }
        function Close-UagAuth { param($Auth) }
        function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Object = ('{"systemSettings":{"uagName":"new"},"generalSettings":{"ip0":"203.0.113.2"}}' | ConvertFrom-Json); Text = '' } }
        function Get-UagNewAdminCredential { param($Given, [string]$Target) return $Given }
        function Invoke-UagImportRow { param($Row, [hashtable]$Context) $script:R5Seen.Add("import fileSaml=$($Row.AdminSaml) resume=$([bool]($Context.ContainsKey('ResumePut') -and $Context.ResumePut))"); return $script:R5Out }
        # One row past its first verification; -Before is the record adminSaml the state holds
        # ($null: none), -Put a record importPut newer than the deploy step.
        function Invoke-Import($Out, $Before = $null, [switch]$Put) {
            $plan = New-GoodPlan
            $run = Join-Path $script:Work ('r5-' + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'ok'
            if ($null -ne $Before) { $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ adminSaml = @{ imported = [bool]$Before } } }
            if ($Put) { $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ importPut = [ordered]@{ at = (Get-Date).AddMinutes(5).ToString('o'); status = 200; file = ''; backup = '' } } }
            $script:R5Out = $Out; $script:R5Seen.Clear()
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $false
                      ImportAfterDeploy = $true; AllowAdminSamlChange = $true; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 1; BackupOptions = @{}; Stamp = 'x' }
            $null = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage Finish } 6>&1 3>&1
            return (Get-UagState -RunDir $run -Name 'UAG1')
        }
        function New-ImportOut([string]$Status, [string]$Step, $PutStatus = $null) {
            $o = [ordered]@{ Status = $Status; Step = $Step; Detail = "stub at $Step"; Files = @() }
            if ($null -ne $PutStatus) { $o['PutStatus'] = [int]$PutStatus }
            return [pscustomobject]$o
        }
    }
    It 'an import which failed before its PUT leaves the record as it was: none stays none, false stays false' {
        foreach ($step in 'login', 'backup', 'admin-saml', 'body') {
            $st = Invoke-Import (New-ImportOut 'FAILED' $step 0)
            @($script:R5Seen | Where-Object { $_ -like 'import *' }) | Should -Be @('import fileSaml=True resume=False') -Because 'the file of the import turns admin SAML on'
            $st.steps.import.result | Should -Be 'failed'
            $st.state | Should -Be 'failed'
            [bool]($st.PSObject.Properties['adminSaml'] -and $st.adminSaml -and [bool]$st.adminSaml.imported) | Should -BeFalse -Because "an import which failed at '$step' changed nothing of the admin login"
        }
        $st2 = Invoke-Import (New-ImportOut 'FAILED' 'backup' 0) -Before $false
        $st2.adminSaml.imported | Should -BeFalse
    }
    It 'the resume after such a failure signs in to the replacement with its local admin, not through a browser' {
        $plan = New-GoodPlan
        $run = Join-Path $script:Work ('r5b-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        foreach ($s in 'export', 'deploy', 'verify') { $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Mode 'Cycle' -Step $s -Result 'ok' -Detail 'stub' }
        $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $false
                  ImportAfterDeploy = $true; AllowAdminSamlChange = $true; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 1; BackupOptions = @{}; Stamp = 'x' }
        $script:R5Out = New-ImportOut 'FAILED' 'backup' 0
        $null = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage Finish } 6>&1 3>&1
        $script:R5Seen.Clear()
        $null = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage Finish } 6>&1 3>&1
        @($script:R5Seen)[0] | Should -Be 'auth saml=False' -Because 'the local admin of the replacement is still on'
    }
    It 'an accepted PUT writes it, whatever followed: a later failure of the same import, differences, a resume past the PUT' {
        (Invoke-Import (New-ImportOut 'FAILED' 'settle' 200)).adminSaml.imported | Should -BeTrue -Because 'the local admin is off once the appliance took the body'
        (Invoke-Import (New-ImportOut 'FAILED' 'read-back' 200)).adminSaml.imported | Should -BeTrue
        (Invoke-Import (New-ImportOut 'ImportedWithDifferences' 'system-ssh' 200)).adminSaml.imported | Should -BeTrue
        (Invoke-Import (New-ImportOut 'ImportedNotSettled' 'system-ssh')).adminSaml.imported | Should -BeTrue -Because 'an import which ended had its PUT accepted, with or without the status handed back'
        $st = Invoke-Import (New-ImportOut 'FAILED' 'settle') -Put
        @($script:R5Seen | Where-Object { $_ -like 'import *' }) | Should -Be @('import fileSaml=True resume=True')
        $st.adminSaml.imported | Should -BeTrue -Because 'the PUT of this replacement was accepted in the process before'
    }
}

Describe 'Invoke-UagImportRow hands the status of its PUT back' {
    BeforeAll {
        $script:Full = Get-FixtureText 'json/settings-uag3-full.json'
        $script:Sys = Get-FixtureText 'xml/system-uag3.json'
        $script:ICtx = @{ RunDir = (Join-Path $script:Work 'r5-row'); Credential = [pscredential]::new('admin', (Sec 'Sup3rSecretPw!')); Stamp = '20261124-120000'
                          TimeoutSec = 30; SkipCertificateCheck = $false; AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $false
                          SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                          BackupOptions = @{ Stamp = '20261124-120000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Work 'r5-row' 'state') -Force
        function New-ImportRow([string]$Json) {
            $o = $Json | ConvertFrom-Json -Depth 100
            return [pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'Basic'; Line = 2
                                      Json = 'x.json'; Text = $Json; Object = $o; AuthMethodFiles = @(); QuiesceMode = (Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode')
                                      AdminSaml = (Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $o) }
        }
        $script:Puts = 0; $script:FailAfterPut = $false; $script:Store = $script:Full
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            switch -Regex ("$Uri") {
                '/rest/v1/config/settings\?format=INI$' { return (New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n") }
                '/rest/v1/config/settings$' {
                    if ($Method -eq 'PUT') { $script:Puts++; return (New-StubResponse -ContentType 'application/json' -Content $script:Store) }
                    if ($script:Puts -gt 0 -and $script:FailAfterPut) { throw [System.Net.Http.HttpRequestException]::new('Connection reset (stub)') }
                    return (New-StubResponse -ContentType 'application/json' -Content $script:Store)
                }
                '/rest/v1/config/system$' { return (New-StubResponse -ContentType 'application/json' -Content $script:Sys) }
                '/rest/v1/config/authmethod/' { throw (New-StubHttpError -StatusCode 404) }
                '/rest/v1/config/sp-metadata$' { return (New-StubResponse -ContentType 'application/json' -Content '{"items":[]}') }
                default { throw "STUB: unexpected $Method $Uri" }
            }
        }
    }
    BeforeEach { $script:Puts = 0; $script:FailAfterPut = $false }
    It 'is 0 for an import refused before its PUT (the admin SAML guard), and nothing was written to the appliance' {
        $o = $script:Full | ConvertFrom-Json -Depth 100
        $o.adminSAMLSettings.enable = $true; $o.adminSAMLSettings.entityId = 'https://idp.example.test'
        $r = . { Invoke-UagImportRow -Row (New-ImportRow ($o | ConvertTo-Json -Depth 100)) -Context $script:ICtx } 6>$null 3>$null
        $r.Status | Should -Be 'FAILED'
        $r.Step | Should -Be 'admin-saml'
        $r.PutStatus | Should -Be 0
        $script:Puts | Should -Be 0
    }
    It 'is the HTTP status of the PUT for an import which failed after it' {
        $script:FailAfterPut = $true
        $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:Full) -Context $script:ICtx } 6>$null 3>$null
        $r.Status | Should -Be 'FAILED' -Because $r.Detail
        $r.Step | Should -Be 'read-back'
        $script:Puts | Should -Be 1
        $r.PutStatus | Should -Be 200
    }
}

Describe 'the error of a resume with no child left names the true reason for the vCenter credential' {
    BeforeAll {
        $script:Interactive = $false
        function Test-UiInteractive { return $script:Interactive }
        function Read-UiCredential { param([string]$Message, [string]$UserName) $script:R6Asked.Add($Message); return $null }
        function Write-UagVCenterHostList { param($Targets, $UserName) }
        $script:R6Asked = [System.Collections.Generic.List[string]]::new()
        $script:R6Plan = New-GoodPlan
        $script:R6Text = "A resume takes a vCenter credential while a row is not done, for the script's own checks of the VMs where a step left has one (vCenter vcenter.example.test; rows not done: UAG1; no deployment is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers). Nothing was done."
        $script:R6Old = 'The vCenter password is needed for ovftool: pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers), or -OvfToolPrompts to let ovftool ask in the console. Nothing was deployed.'
    }
    BeforeEach { $script:R6Asked.Clear(); $script:Interactive = $false; $script:UagVcCredByHost = @{} }
    It 'with nobody to ask and no child left: the credential is for the checks of the VMs; no ovftool, no -OvfToolPrompts, no Nothing was deployed' {
        $m = Get-Thrown { Get-UagDeployCredentials -Plans @($script:R6Plan) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:R6Plan) }
        $m | Should -Be $script:R6Text
        $m | Should -Not -Match 'ovftool|OvfToolPrompts|Nothing was deployed'
    }
    It 'with a child still to run the error is the one of a deployment, as before' {
        $m = Get-Thrown { Get-UagDeployCredentials -Plans @($script:R6Plan) -ChildPlans @($script:R6Plan) -AdminPlans @($script:R6Plan) -OpenPlans @($script:R6Plan) -RootPassword (Sec 'Root1234!') -AdminPassword (Sec 'Sup3rSecretPw!') }
        $m | Should -Be $script:R6Old
    }
    It 'on a console, a credential not entered: Nothing was done with no child left, Nothing was deployed with one' {
        $script:Interactive = $true
        $m = Get-Thrown { Get-UagDeployCredentials -Plans @($script:R6Plan) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:R6Plan) }
        $m | Should -Be 'No vCenter credential entered. Nothing was done.'
        @($script:R6Asked) | Should -Be @('vCenter vcenter.example.test (for the checks of the VMs; no deployment is left, so nothing is handed to ovftool)') -Because 'the question says what the credential is for, as before'
        $m2 = Get-Thrown { Get-UagDeployCredentials -Plans @($script:R6Plan) -ChildPlans @($script:R6Plan) -AdminPlans @($script:R6Plan) -OpenPlans @($script:R6Plan) -RootPassword (Sec 'Root1234!') -AdminPassword (Sec 'Sup3rSecretPw!') }
        $m2 | Should -Be 'No vCenter credential entered. Nothing was deployed.'
    }
    It 'a resumed Deploy with only its verification left, no console and no vCenter credential stops with this error' {
        $wd = Join-Path $script:Work 'r6'; $null = New-Item -ItemType Directory -Path $wd -Force
        $pkg = Join-Path $wd 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $ini = Join-Path $wd 'ini'; $null = New-Item -ItemType Directory -Path $ini -Force
        # The new VM of the stub vCenter (UAG3DEPLOY, vm-77) at the address the stub answers as an appliance.
        [IO.File]::WriteAllText((Join-Path $ini 'newD.ini'), "[General]`nname=UAG3DEPLOY`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        [IO.File]::WriteAllText((Join-Path $wd 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newD.ini,Y`n")
        $out = Join-Path $wd 'out'
        $a = "-Mode Deploy -Workbook '$wd/deploy.csv' -IniFolder '$ini' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out' -VCenterCredential `$vc -RootPassword `$root -AdminPassword `$admin -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r1 = Invoke-Run $a $wd $pkg
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = Get-RunOf $out '*-deploy'
        # The verification set back: the row is deployed and open, and no child is left to run.
        Set-RowState $run 'UAG5' 'deployed' '' ''
        $r2 = Invoke-Run "-Resume '$run' -Apply -Force -AdminPassword `$admin" $wd $pkg
        $r2.ExitCode | Should -Be 1 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match ([regex]::Escape("A resume takes a vCenter credential while a row is not done, for the script's own checks of the VMs where a step left has one (vCenter vcenter.example.test; rows not done: UAG5; no deployment is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers). Nothing was done."))
        $f | Should -Not -Match 'The vCenter password is needed for ovftool|-OvfToolPrompts to let ovftool ask|Nothing was deployed'
        $f | Should -Not -Match 'FAKE uagdeploy' -Because 'nothing is deployed again'
        # With the credential given the same resume finishes.
        $r3 = Invoke-Run "-Resume '$run' -Apply -Force -AdminPassword `$admin -VCenterCredential `$vc" $wd $pkg
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        (Flat $r3.Lines) | Should -Match '\[verified\] UAG3DEPLOY'
        "$($r2.Output)$($r3.Output)" | Should -Not -Match 'VcPw1234|Sup3rSecretPw|Root1234'
    }
}

# ---- Further cases ----
Describe 'the rows of an Import resume with no export file' {
    BeforeAll {
        $script:S1 = Join-Path $script:Work 's1'; $null = New-Item -ItemType Directory -Path $script:S1 -Force
        $script:S1Head = "Fqdn,Name,Environment,Port,IniFile,Enabled`n"
        [IO.File]::WriteAllText("$($script:S1)/exp.csv", $script:S1Head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $script:S1Export = Invoke-Run "-Mode Export -Workbook '$($script:S1)/exp.csv' -OutputRoot '$($script:S1)/out-exp' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" $script:S1
        $script:S1ExportRun = Get-RunOf "$($script:S1)/out-exp" '*-export'
        $script:S1Json5 = @(Get-ChildItem (Join-Path $script:S1ExportRun 'export' 'UAG5') -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' })[0].FullName
        $script:S1Tail = "-Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -NoGuide"
        function Get-StateNames([string]$Run) { return @(Get-ChildItem (Join-Path $Run 'state') -File | ForEach-Object Name) }
        function Get-ResultRows([string]$Run, [string]$Name) { return @(Get-Content (Join-Path $Run 'results.csv') | Where-Object { $_ -match "^`"$Name`"," }) }
    }
    It 'the export of the source ran (the stub appliance of UAG5)' {
        $script:S1Export.ExitCode | Should -Be 0 -Because $script:S1Export.Output
        $script:S1Json5 | Should -Not -BeNullOrEmpty
    }
    It 'with -JsonFolder and a blank Environment cell the row with no file is reported again, read as Default; with a file there it is left out and nothing is sent' {
        $json = "$($script:S1)/json-a"; $null = New-Item -ItemType Directory -Path $json -Force
        Copy-Item -LiteralPath $script:S1Json5 -Destination (Join-Path $json 'UAG5.json')
        [IO.File]::WriteAllText("$($script:S1)/imp-a.csv", $script:S1Head + "uag5-adm.example.test,UAG5,,9443,,Y`nuag6-adm.example.test,UAG6,,9443,,Y`n")
        $out = "$($script:S1)/out-a"
        $skipped = 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 3 UAG6 Default uag6-adm\.example\.test 9443'
        $r1 = Invoke-Run "-Mode Import -Workbook '$($script:S1)/imp-a.csv' -OutputRoot '$out' -JsonFolder '$json' $($script:S1Tail)" $script:S1
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        (Flat $r1.Lines) | Should -Match $skipped
        $run = Get-RunOf $out '*-import'
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r2 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide" $script:S1
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f2 = Flat $r2.Lines
        $f2 | Should -Match $skipped -Because 'a blank Environment cell is read as Default in the lookup, as main reads it for the folder of an export'
        $f2 | Should -Not -Match 'is not part of the run being resumed'
        $f2 | Should -Match 'UAG6 uag6-adm\.example\.test import noJson'
        @(Get-ResultRows $run 'UAG6' | Where-Object { $_ -match '"Default".*"import","noJson"' }).Count | Should -Be 1 -Because 'the results hold the whole run'
        Get-StateNames $run | Should -Be @('UAG5.json')
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        # A file for the row appears in the source: a row with a file and no record in the run is
        # left out, and nothing is sent to its appliance.
        Copy-Item -LiteralPath $script:S1Json5 -Destination (Join-Path $json 'UAG6.json')
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $calls = "$($script:S1)/calls-a.txt"
        $r3 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide; `$global:Calls | Out-File '$calls'" $script:S1
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        $f3 = Flat $r3.Lines
        $f3 | Should -Match '\[note\] row 3 \[UAG6\] is not part of the run being resumed and is left out: a resume continues the rows its run started with \(UAG5\)\. Start a new run for it\.'
        $f3 | Should -Not -Match 'SKIPPED, no export file'
        @(Get-Content -LiteralPath $calls | Where-Object { $_ -match 'uag6-adm' }).Count | Should -Be 0 -Because 'nothing is sent to an appliance the run never had'
        @(Get-Content -LiteralPath $calls | Where-Object { $_ -match 'uag5-adm' }).Count | Should -BeGreaterThan 0
        Get-StateNames $run | Should -Be @('UAG5.json')
    }
    It 'a row added after the start which fails its row checks is left out with the note and adds no validation error; a sound one with no file is still reported as SKIPPED' {
        [IO.File]::WriteAllText("$($script:S1)/imp-b.csv", $script:S1Head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $out = "$($script:S1)/out-b"
        $r1 = Invoke-Run "-Mode Import -Workbook '$($script:S1)/imp-b.csv' -OutputRoot '$out' -FromRun '$($script:S1ExportRun)' $($script:S1Tail)" $script:S1
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = Get-RunOf $out '*-import'
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        # Four rows the run never had, none with an export in the source: a Port which is no port,
        # no Fqdn, an AuthMode the row contract refuses, and one sound row.
        [IO.File]::WriteAllText("$($script:S1)/imp-b.csv", "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag5-adm.example.test,UAG5,Prod,9443,,Y,`nuag7-adm.example.test,UAG7,Prod,abc,,Y,`n,UAG8,Prod,9443,some.ini,Y,`nuag9-adm.example.test,UAG9,Prod,9443,,Y,`nuag10-adm.example.test,UAG10,Prod,9443,,Y,Kerberos`n")
        $calls = "$($script:S1)/calls-b.txt"
        $r2 = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide; `$global:Calls | Out-File '$calls'" $script:S1
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match '\[note\] row 3 \[UAG7\], row 4 \[UAG8\], row 6 \[UAG10\] are not part of the run being resumed and are left out: a resume continues the rows its run started with \(UAG5\)\. Start a new run for them\.'
        $f | Should -Not -Match 'Validation failed|validation error|is not a whole number|Fqdn is blank|is not JWT, SAML or Basic' -Because 'a row the run cannot have reported never adds a validation error to a resume'
        $f | Should -Match 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 5 UAG9 Prod uag9-adm\.example\.test 9443' -Because 'a sound new row with no export file is reported as 0.11.5 reported it'
        $f | Should -Match 'UAG9 uag9-adm\.example\.test import noJson'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported' -Because 'the row of the run is continued'
        Get-StateNames $run | Should -Be @('UAG5.json')
        @(Get-Content -LiteralPath $calls | Where-Object { $_ -match 'uag(7|8|9|10)-adm' }).Count | Should -Be 0 -Because 'nothing is sent to a row the run never had'
    }
    It '-Only typed again on the resume accepts the row the run reported as SKIPPED, by its Name or its Fqdn; a name of no row and a row with a file are still refused' {
        [IO.File]::WriteAllText("$($script:S1)/imp-c.csv", $script:S1Head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`nuag6-adm.example.test,UAG6,Prod,9443,,Y`n")
        $out = "$($script:S1)/out-c"
        # A source of its own for this test: a file is added to it below.
        $src = "$($script:S1)/src-c"; Copy-Item -LiteralPath $script:S1ExportRun -Destination $src -Recurse
        $skipped = 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 3 UAG6 Prod uag6-adm\.example\.test 9443'
        $r1 = Invoke-Run "-Mode Import -Workbook '$($script:S1)/imp-c.csv' -OutputRoot '$out' -FromRun '$src' -Only UAG5,UAG6 $($script:S1Tail)" $script:S1
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        (Flat $r1.Lines) | Should -Match $skipped
        $run = Get-RunOf $out '*-import'
        foreach ($only in 'UAG5,UAG6', 'UAG5,uag6-adm.example.test') {
            Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
            $r2 = Invoke-Run "-Resume '$run' -Only $only -Credential `$global:Cred -Apply -Force -NoGuide" $script:S1
            $r2.ExitCode | Should -Be 0 -Because $r2.Output
            $f2 = Flat $r2.Lines
            $f2 | Should -Not -Match 'names no row of the run being resumed' -Because "the selection of the run can be typed again (-Only $only)"
            $f2 | Should -Match $skipped
            $f2 | Should -Match 'UAG6 uag6-adm\.example\.test import noJson'
            (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        }
        Get-StateNames $run | Should -Be @('UAG5.json')
        # A name of no row of the workbook is refused as before.
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r3 = Invoke-Run "-Resume '$run' -Only UAG5,UAG9 -Credential `$global:Cred -Apply -Force -NoGuide" $script:S1
        $r3.ExitCode | Should -Be 1 -Because $r3.Output
        (Flat $r3.Lines) | Should -Match '-Only UAG9: names no row of the run being resumed \(its rows: UAG5\)\. A resume continues the rows its run started with; start a new run for another row\.'
        # Once the source holds a file for the row it would be imported: no row of the run, by any name.
        $src5 = @(Get-ChildItem (Join-Path $src 'export' 'UAG5') -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' })[0]
        $dir6 = Join-Path $src 'export' 'UAG6'; $null = New-Item -ItemType Directory -Path $dir6 -Force
        Copy-Item -LiteralPath $src5.FullName -Destination (Join-Path $dir6 ($src5.Name -replace '^uag5-adm', 'uag6-adm'))
        $calls = "$($script:S1)/calls-c.txt"
        $r4 = Invoke-Run "-Resume '$run' -Only UAG5,UAG6 -Credential `$global:Cred -Apply -Force -NoGuide; `$global:Calls | Out-File '$calls'" $script:S1
        $r4.ExitCode | Should -Be 1 -Because $r4.Output
        (Flat $r4.Lines) | Should -Match '-Only UAG6: names no row of the run being resumed \(its rows: UAG5\)'
        @(Get-Content -LiteralPath $calls -ErrorAction SilentlyContinue | Where-Object { $_ -match 'uag6-adm' }).Count | Should -Be 0
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed' -Because 'nothing was done'
    }
}

Describe 'the admin login of a replacement after the PUT of its import' {
    BeforeAll {
        # The import step of a cycle row with everything around it a stand-in: the INI of the
        # replacement leaves admin SAML off, the export of the old appliance turns it on
        # (P5FileSaml), and the replacement refuses its local admin once it took the file
        # (P5LocalRefused), in the words of the real login (Connect-UagAuth).
        $script:P5Seen = [System.Collections.Generic.List[string]]::new()
        $script:P5Out = $null; $script:P5LocalRefused = $false; $script:P5FileSaml = $true; $script:P5LocalError = ''
        $script:P5Refusal = "login refused for 'admin' on https://new.example.test:9443: wrong password, or the local admin is disabled because admin SAML is on. HTTP 401: POST https://new.example.test:9443/rest/v1/jwt/login failed"
        function Test-UiInteractive { return $false }
        function Get-UagRunExportFiles { param([string]$RunDir, [string]$Name, [switch]$ExportOnly) return [pscustomobject]@{ Json = (Join-Path $RunDir 'x.json'); AuthMethods = @() } }
        function Read-Utf8File { param([string]$Path) if ($Path -like '*x.json') { return '{}' }; return [IO.File]::ReadAllText($Path) }
        function Test-UagSettingsStructure { param($Json) return [pscustomobject]@{ Ok = $true; Problems = @(); Object = ("{`"systemSettings`":{`"uagName`":`"old`",`"quiesceMode`":false},`"generalSettings`":{`"ip0`":`"203.0.113.1`"},`"adminSAMLSettings`":{`"enable`":$(([bool]$script:P5FileSaml).ToString().ToLower())}}" | ConvertFrom-Json) } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, $AdminSamlOn)
            $script:P5Seen.Add("auth saml=$([bool]$AdminSamlOn)")
            if (-not $AdminSamlOn -and $script:P5LocalError) { throw $script:P5LocalError }
            if (-not $AdminSamlOn -and $script:P5LocalRefused) { throw $script:P5Refusal }
            return [pscustomobject]@{ Mode = $(if ($AdminSamlOn) { 'SAML' } else { 'JWT' }); Token = ''; Headers = @{}; BaseUri = 'https://new' }
        }
        function Close-UagAuth { param($Auth) }
        function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Object = ('{"systemSettings":{"uagName":"new"},"generalSettings":{"ip0":"203.0.113.2"}}' | ConvertFrom-Json); Text = '' } }
        function Get-UagNewAdminCredential { param($Given, [string]$Target) return $Given }
        function Invoke-UagImportRow { param($Row, [hashtable]$Context) $script:P5Seen.Add("import mode=$($Row.AuthMode) resume=$([bool]($Context.ContainsKey('ResumePut') -and $Context.ResumePut))"); return $script:P5Out }
        # One row past its first verification, as a resume finds it.
        function New-P5Row {
            $plan = New-GoodPlan
            $run = Join-Path $script:Work ('p5-' + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'ok'
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $false
                      ImportAfterDeploy = $true; AllowAdminSamlChange = $true; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 1; BackupOptions = @{}; Stamp = 'x' }
            return [pscustomobject]@{ Plan = $plan; Run = $run; Ctx = $ctx }
        }
        # The record importPut as Invoke-UagImportRow writes it, -Minutes after (or before) now.
        function Set-P5Put($S, [int]$Minutes, [string]$Change, [bool]$Off) {
            $null = Write-UagState -RunDir $S.Run -Row $S.Plan.Row -Extra @{ importPut = [ordered]@{ at = (Get-Date).AddMinutes($Minutes).ToString('o'); status = 200; file = ''; backup = ''; adminSamlChange = $Change; adminSamlOff = $Off; cross = $true } }
        }
        # One call of the row as a resume makes it; the lines of the console come back with the state.
        function Invoke-P5($S, $Out) {
            $script:P5Out = $Out; $script:P5Seen.Clear()
            $all = . { Invoke-UagCycleRow -Plan $S.Plan -Context $S.Ctx -Resuming $true -Stage Finish } 6>&1 3>&1
            return [pscustomobject]@{ State = (Get-UagState -RunDir $S.Run -Name 'UAG1'); Seen = @($script:P5Seen); Text = (Flat @($all | ForEach-Object { "$_" })) }
        }
        function New-P5Out([string]$Status, [string]$Step, [int]$PutStatus = 0, [bool]$Unanswered = $false) {
            return [pscustomobject]@{ Status = $Status; Step = $Step; Detail = "stub at $Step"; Files = @(); PutStatus = $PutStatus; PutUnanswered = $Unanswered }
        }
        $script:P5Change = 'the file enables admin SAML and the appliance has it off: the local admin is disabled at once, without the admin-server restart the UI toggle performs'
    }
    BeforeEach { $script:P5LocalRefused = $false; $script:P5FileSaml = $true; $script:P5LocalError = '' }
    It 'an accepted PUT on record which changed the admin login with SAML on means a browser sign-in, with no record adminSaml written yet' {
        # The parent stopped between the accepted PUT and the end of the import (the settle poll):
        # the record importPut is there, the record adminSaml is not.
        $s = New-P5Row
        Set-P5Put $s 5 $script:P5Change $false
        $script:P5LocalRefused = $true
        $r = Invoke-P5 $s (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
        $r.Seen[0] | Should -Be 'auth saml=True' -Because 'the appliance took a file turning admin SAML on: its local admin is off'
        $r.Seen | Should -Contain 'import mode=SAML resume=True'
        $r.Seen | Should -Not -Contain 'auth saml=False'
        $r.State.steps.import.result | Should -Be 'notSettled'
        $r.State.adminSaml.imported | Should -BeTrue
    }
    It 'a PUT on record which turned admin SAML off, one which changed nothing of the admin login and one older than the deploy step leave the local admin' {
        foreach ($case in @(@{ Min = 5; Change = 'the file turns admin SAML off while the appliance has it on'; Off = $true; Resume = $true },
                            @{ Min = 5; Change = ''; Off = $false; Resume = $true },
                            @{ Min = -5; Change = $script:P5Change; Off = $false; Resume = $false })) {
            $s = New-P5Row
            Set-P5Put $s $case.Min $case.Change $case.Off
            $script:P5FileSaml = $false
            $r = Invoke-P5 $s (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
            $r.Seen[0] | Should -Be 'auth saml=False' -Because "case: $($case.Min) min, off=$($case.Off), change='$($case.Change)'"
            $r.Seen | Should -Contain "import mode=JWT resume=$($case.Resume)"
        }
    }
    It 'an import whose PUT got no answer the script could read is on record for the row when its file turns admin SAML on; a refusal with an HTTP status, and a file leaving admin SAML off, record nothing' {
        $s = New-P5Row
        $before = Get-Date
        $r = Invoke-P5 $s (New-P5Out 'FAILED' 'import' 0 $true)
        $r.Seen | Should -Be @('auth saml=False', 'import mode=JWT resume=False')
        $r.State.steps.import.result | Should -Be 'failed'
        $r.State.state | Should -Be 'failed'
        $r.State.adminSaml.imported | Should -BeFalse -Because 'nobody knows whether the appliance took the body'
        (ConvertTo-UagStateTime -Value $r.State.adminSaml.putUnanswered).ToUniversalTime() | Should -BeGreaterOrEqual $before.ToUniversalTime().AddSeconds(-1)
        $r.Text | Should -Match ([regex]::Escape('[note] the PUT of this import got no answer the script could read (a time limit, a lost or refused connection), and the file turns admin SAML on: the next resume signs in to the new appliance with its local admin first and, when the appliance refuses it, through the browser.'))
        # A refusal by the appliance (4xx, 5xx: PutUnanswered false) stays not accepted: no record.
        $s2 = New-P5Row
        $r2 = Invoke-P5 $s2 (New-P5Out 'FAILED' 'import' 0 $false)
        [bool]($r2.State.PSObject.Properties['adminSaml'] -and $r2.State.adminSaml) | Should -BeFalse
        $r2.Text | Should -Not -Match 'got no answer the script could read'
        # A file leaving admin SAML off cannot change the admin login: nothing to find out later.
        $s3 = New-P5Row
        $script:P5FileSaml = $false
        $r3 = Invoke-P5 $s3 (New-P5Out 'FAILED' 'import' 0 $true)
        [bool]($r3.State.PSObject.Properties['adminSaml'] -and $r3.State.adminSaml) | Should -BeFalse
    }
    It 'on the next resume the row tries the local admin first; refused, it opens the browser sign-in in its place with one note, and records what worked' {
        $s = New-P5Row
        $null = Invoke-P5 $s (New-P5Out 'FAILED' 'import' 0 $true)
        # The appliance took the body: its local admin is off. The import of the resume fails
        # before its PUT here, so the record is the one of the sign-in alone.
        $script:P5LocalRefused = $true
        $r = Invoke-P5 $s (New-P5Out 'FAILED' 'backup' 0 $false)
        $r.Seen | Should -Be @('auth saml=False', 'auth saml=True', 'import mode=SAML resume=False')
        $note = '[note] the local admin sign-in to 198.51.100.10 was refused. The PUT of an earlier import of this row to this appliance got no answer the script could read (a time limit, a lost or refused connection), and the file of the import turns admin SAML on: the appliance may hold it, so the browser sign-in is opened in its place.'
        ([regex]::Matches($r.Text, [regex]::Escape($note))).Count | Should -Be 1
        $r.State.adminSaml.imported | Should -BeTrue -Because 'a browser sign-in which worked on an appliance whose INI leaves admin SAML off: the appliance took the file'
        [bool]$r.State.adminSaml.PSObject.Properties['putUnanswered'] | Should -BeFalse
        # The resume after it goes straight to the browser, as after any accepted PUT.
        $r2 = Invoke-P5 $s (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
        $r2.Seen | Should -Be @('auth saml=True', 'import mode=SAML resume=False')
        $r2.Text | Should -Not -Match 'the local admin sign-in to'
    }
    It 'when the local admin still works the appliance did not take the body, and the row goes on with it: no browser, no note' {
        $s = New-P5Row
        $null = Invoke-P5 $s (New-P5Out 'FAILED' 'import' 0 $true)
        $r = Invoke-P5 $s (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
        $r.Seen | Should -Be @('auth saml=False', 'import mode=JWT resume=False')
        $r.Text | Should -Not -Match 'the local admin sign-in to|browser sign-in is opened'
        $r.State.adminSaml.imported | Should -BeTrue -Because 'the PUT of this resume was accepted'
        [bool]$r.State.adminSaml.PSObject.Properties['putUnanswered'] | Should -BeFalse
    }
    It 'no browser sign-in without the record, for a replacement deployed after it, or for a failure which is no refusal of the login' {
        # No record: a refused local admin fails the import as before.
        $s = New-P5Row
        $script:P5LocalRefused = $true
        $r = Invoke-P5 $s (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
        $r.Seen | Should -Be @('auth saml=False')
        $r.State.steps.import.result | Should -Be 'failed'
        $r.State.steps.import.detail | Should -Match '^login refused for'
        # The record belongs to the replacement before this one (its deploy step is newer).
        $s2 = New-P5Row
        $script:P5LocalRefused = $false
        $null = Invoke-P5 $s2 (New-P5Out 'FAILED' 'import' 0 $true)
        $st = Get-Content (Join-Path $s2.Run 'state' 'UAG1.json') -Raw | ConvertFrom-Json -Depth 20
        $st.adminSaml.putUnanswered = (Get-Date).AddMinutes(-30).ToString('o')
        [IO.File]::WriteAllText((Join-Path $s2.Run 'state' 'UAG1.json'), ($st | ConvertTo-Json -Depth 20))
        $script:P5LocalRefused = $true
        (Invoke-P5 $s2 (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)).Seen | Should -Be @('auth saml=False')
        # The record current, the local sign-in failing for another reason: no browser either.
        $s3 = New-P5Row
        $script:P5LocalRefused = $false
        $null = Invoke-P5 $s3 (New-P5Out 'FAILED' 'import' 0 $true)
        $script:P5LocalError = 'POST https://new.example.test:9443/rest/v1/jwt/login failed: No route to host'
        $r3 = Invoke-P5 $s3 (New-P5Out 'ImportedNotSettled' 'system-ssh' 200)
        $r3.Seen | Should -Be @('auth saml=False')
        $r3.State.steps.import.detail | Should -Match 'No route to host'
        $r3.State.adminSaml.imported | Should -BeFalse
    }
}

Describe 'Invoke-UagImportRow says when its PUT got no answer it could read' {
    BeforeAll {
        $script:U5Full = Get-FixtureText 'json/settings-uag3-full.json'
        $script:U5Sys = Get-FixtureText 'xml/system-uag3.json'
        $script:U5Ctx = @{ RunDir = (Join-Path $script:Work 'u5-row'); Credential = [pscredential]::new('admin', (Sec 'Sup3rSecretPw!')); Stamp = '20261124-120000'
                           TimeoutSec = 30; SkipCertificateCheck = $false; AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $false
                           SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                           BackupOptions = @{ Stamp = '20261124-120000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Work 'u5-row' 'state') -Force
        function New-U5Row {
            $o = $script:U5Full | ConvertFrom-Json -Depth 100
            return [pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'Basic'; Line = 2
                                      Json = 'x.json'; Text = $script:U5Full; Object = $o; AuthMethodFiles = @(); QuiesceMode = (Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode')
                                      AdminSaml = (Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $o) }
        }
        $script:U5Puts = 0; $script:U5PutMode = 'ok'
        # The appliance of this Describe: every answer of the PUT the script can meet.
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            switch -Regex ("$Uri") {
                '/rest/v1/config/settings\?format=INI$' { return (New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n") }
                '/rest/v1/config/settings$' {
                    if ($Method -eq 'PUT') {
                        $script:U5Puts++
                        switch ($script:U5PutMode) {
                            'timeout'  { throw [System.Threading.Tasks.TaskCanceledException]::new('The request was canceled due to the configured HttpClient.Timeout of 30 seconds elapsing.') }
                            'reset'    { throw [System.Net.Http.HttpRequestException]::new('An error occurred while sending the request. Connection reset by peer') }
                            'refused'  { throw [System.Net.Http.HttpRequestException]::new('Connection refused (uag1-adm.example.test:9443)', [System.Net.Sockets.SocketException]::new(111)) }
                            'http400'  { throw (New-StubHttpError -StatusCode 400 -Body '{"errorCode":"UAGE00001"}') }
                            'http500'  { throw (New-StubHttpError -StatusCode 500) }
                            'redirect' { throw (New-StubHttpError -StatusCode 302 -Location 'https://uag1-adm.example.test:9443/login/saml2/sso/admin') }
                            'html'     { return (New-StubResponse -ContentType 'text/html' -Content '<html></html>') }
                        }
                    }
                    return (New-StubResponse -ContentType 'application/json' -Content $script:U5Full)
                }
                '/rest/v1/config/system$' { return (New-StubResponse -ContentType 'application/json' -Content $script:U5Sys) }
                '/rest/v1/config/authmethod/' { throw (New-StubHttpError -StatusCode 404) }
                '/rest/v1/config/sp-metadata$' { return (New-StubResponse -ContentType 'application/json' -Content '{"items":[]}') }
                default { throw "STUB: unexpected $Method $Uri" }
            }
        }
        function Invoke-U5([string]$PutMode) {
            $script:U5Puts = 0; $script:U5PutMode = $PutMode
            return (. { Invoke-UagImportRow -Row (New-U5Row) -Context $script:U5Ctx } 6>$null 3>$null)
        }
        $script:U5Tail = ' The PUT got no answer the script could read (a time limit, a lost or refused connection): the appliance may hold the file, or not.'
    }
    It 'a PUT which timed out or lost its connection: no answer read; the detail of the step says so' {
        foreach ($mode in 'timeout', 'reset') {
            $r = Invoke-U5 $mode
            $r.Status | Should -Be 'FAILED' -Because $r.Detail
            $r.Step | Should -Be 'import'
            $script:U5Puts | Should -Be 1
            $r.PutStatus | Should -Be 0
            $r.PutUnanswered | Should -BeTrue -Because "PUT mode $mode"
            $r.Detail | Should -Match "^step 'import': PUT https://uag1-adm\.example\.test:9443/rest/v1/config/settings failed: "
            $r.Detail.EndsWith($script:U5Tail) | Should -BeTrue -Because $r.Detail
        }
    }
    It 'a PUT which never left (a refused connection) is not said to be sent; the same words cover every case of no answer' {
        $r = Invoke-U5 'refused'
        $r.Status | Should -Be 'FAILED' -Because $r.Detail
        $r.PutUnanswered | Should -BeTrue -Because 'the words of the failure do not tell a refused connection from a lost one, so the logic stays'
        $r.Detail.EndsWith($script:U5Tail) | Should -BeTrue -Because $r.Detail
        $r.Detail | Should -Not -Match 'was sent'
        $m = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
        $m | Should -Not -Match 'was sent and its answer was not read' -Because 'no text claims a PUT left which may never have left'
    }
    It 'a 2xx answer the script could not read (no JSON) is the same case: the appliance may have taken the body' {
        $r = Invoke-U5 'html'
        $r.Status | Should -Be 'FAILED'
        $r.Step | Should -Be 'import'
        $r.PutStatus | Should -Be 0
        $r.PutUnanswered | Should -BeTrue
        $r.Detail.EndsWith($script:U5Tail) | Should -BeTrue -Because $r.Detail
    }
    It 'a refusal by the appliance with an HTTP status (400, 500, a redirect) stays not accepted and is no such case' {
        foreach ($mode in 'http400', 'http500', 'redirect') {
            $r = Invoke-U5 $mode
            $r.Status | Should -Be 'FAILED'
            $r.Step | Should -Be 'import'
            $script:U5Puts | Should -Be 1
            $r.PutStatus | Should -Be 0
            $r.PutUnanswered | Should -BeFalse -Because "PUT mode $mode"
            $r.Detail | Should -Not -Match 'got no answer the script could read'
        }
    }
    It 'an accepted PUT and an import which ended before its PUT are no such case either' {
        $ok = Invoke-U5 'ok'
        $ok.Status | Should -Be 'Imported' -Because $ok.Detail
        $ok.PutStatus | Should -Be 200
        $ok.PutUnanswered | Should -BeFalse
        # Refused at the identity match: nothing was sent.
        $script:U5Puts = 0; $script:U5PutMode = 'timeout'
        $row = New-U5Row
        $row.Object.systemSettings.uagName = 'ANOTHER'; $row.Text = $row.Object | ConvertTo-Json -Depth 100
        $r = . { Invoke-UagImportRow -Row $row -Context $script:U5Ctx } 6>$null 3>$null
        $r.Status | Should -Be 'FAILED'
        $r.Step | Should -Be 'identity'
        $script:U5Puts | Should -Be 0
        $r.PutUnanswered | Should -BeFalse
    }
}

Describe 'the refusal of the real local login opens the browser sign-in' {
    BeforeAll {
        # The same resume with the real sign-in functions (Open-UagNewApplianceAuth, Get-UagAuth,
        # Connect-UagAuth, Invoke-UagRequest): only the web cmdlet, the browser and the import
        # are stand-ins, so the words of the real refusal are the ones the row reads.
        $script:Q5Calls = [System.Collections.Generic.List[string]]::new()
        $script:Q5Login = 401
        function Test-UiInteractive { return $false }
        function Get-UagRunExportFiles { param([string]$RunDir, [string]$Name, [switch]$ExportOnly) return [pscustomobject]@{ Json = (Join-Path $RunDir 'x.json'); AuthMethods = @() } }
        function Read-Utf8File { param([string]$Path) if ($Path -like '*x.json') { return '{}' }; return [IO.File]::ReadAllText($Path) }
        function Test-UagSettingsStructure { param($Json) return [pscustomobject]@{ Ok = $true; Problems = @(); Object = ('{"systemSettings":{"uagName":"old","quiesceMode":false},"generalSettings":{"ip0":"203.0.113.1"},"adminSAMLSettings":{"enable":true}}' | ConvertFrom-Json) } }
        function Get-UagAggregate { param($Auth) $script:Q5Calls.Add("aggregate as $($Auth.Mode)"); return [pscustomobject]@{ Object = ('{"systemSettings":{"uagName":"new"},"generalSettings":{"ip0":"203.0.113.2"}}' | ConvertFrom-Json); Text = '' } }
        function Get-UagSamlSession { param($HostName, $Port, $Browser, [switch]$SkipCertificateCheck, $LiftedLead) $script:Q5Calls.Add("browser $HostName"); return [pscustomobject]@{ Headers = @{ Cookie = 'JSESSIONID=stub'; 'X-XSRF-TOKEN' = 'stub' }; Kind = 'cookie' } }
        function Invoke-UagImportRow { param($Row, [hashtable]$Context) $script:Q5Calls.Add("import mode=$($Row.AuthMode)"); return [pscustomobject]@{ Status = 'FAILED'; Step = 'backup'; Detail = 'stub at backup'; Files = @(); PutStatus = 0; PutUnanswered = $false } }
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            $script:Q5Calls.Add("$Method $Uri")
            if ("$Uri" -match '/rest/v1/jwt/login$') {
                if ($script:Q5Login -eq 302) { throw (New-StubHttpError -StatusCode 302 -Location 'https://198.51.100.10:9443/login/saml2/sso/admin') }
                throw (New-StubHttpError -StatusCode $script:Q5Login)
            }
            throw "STUB: unexpected $Method $Uri"
        }
        function Invoke-Q5([int]$Login) {
            $script:Q5Login = $Login
            $script:UagNewSamlSessions = @{}; $script:UagNewAdminCredential = $null
            $plan = New-GoodPlan
            $run = Join-Path $script:Work ('q5-' + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'import' -Result 'failed' -Detail 'stub' -Extra @{ adminSaml = @{ imported = $false; putUnanswered = (Get-Date).AddMinutes(1).ToString('o') } }
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = [pscredential]::new('admin', (Sec 'Sup3rSecretPw!')); SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $false
                      ImportAfterDeploy = $true; AllowAdminSamlChange = $true; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 1; BackupOptions = @{}; Stamp = 'x' }
            $script:Q5Calls.Clear()
            $all = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage Finish } 6>&1 3>&1
            return [pscustomobject]@{ State = (Get-UagState -RunDir $run -Name 'UAG1'); Calls = @($script:Q5Calls); Text = (Flat @($all | ForEach-Object { "$_" })) }
        }
    }
    AfterAll { $script:UagNewSamlSessions = @{} }
    It 'HTTP 401 at the login of the local admin, and a redirect to the SAML login page: one try of the local admin, then the browser' {
        foreach ($login in 401, 403, 302) {
            $r = Invoke-Q5 $login
            $r.Calls | Should -Be @('POST https://198.51.100.10:9443/rest/v1/jwt/login', 'browser 198.51.100.10', 'aggregate as SAML', 'import mode=SAML') -Because "the login answered HTTP $login"
            $r.Text | Should -Match 'the local admin sign-in to 198\.51\.100\.10 was refused\.'
            $r.State.adminSaml.imported | Should -BeTrue
            "$($r.Text)$($r.State | ConvertTo-Json -Depth 20)" | Should -Not -Match 'Sup3rSecretPw'
        }
    }
    It 'a login which fails for another reason (HTTP 500) opens no browser: the import fails with its message' {
        $r = Invoke-Q5 500
        $r.Calls | Should -Be @('POST https://198.51.100.10:9443/rest/v1/jwt/login')
        $r.State.steps.import.result | Should -Be 'failed'
        $r.State.adminSaml.imported | Should -BeFalse
    }
}

Describe 'the error is worded as the rule of a resume, not as a need of the steps left' {
    BeforeAll {
        function Test-UiInteractive { return $false }
        function Write-UagVCenterHostList { param($Targets, $UserName) }
        $script:F6Plan = New-GoodPlan
        $script:F6Rule = "A resume takes a vCenter credential while a row is not done, for the script's own checks of the VMs where a step left has one (vCenter vcenter.example.test; rows not done: UAG1; no deployment is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers). Nothing was done."
        $script:F6Child = 'The vCenter password is needed for ovftool: pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers), or -OvfToolPrompts to let ovftool ask in the console. Nothing was deployed.'
    }
    BeforeEach { $script:UagVcCredByHost = @{} }
    It 'with nobody to ask and no child left the error states the rule; it claims no check the steps left may not have' {
        $m = Get-Thrown { Get-UagDeployCredentials -Plans @($script:F6Plan) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:F6Plan) }
        $m | Should -Be $script:F6Rule
        $m | Should -Not -Match 'is needed for|ovftool|OvfToolPrompts|Nothing was deployed'
    }
    It 'where a child is still to run the words of a deployment stay' {
        $m = Get-Thrown { Get-UagDeployCredentials -Plans @($script:F6Plan) -ChildPlans @($script:F6Plan) -AdminPlans @($script:F6Plan) -OpenPlans @($script:F6Plan) -RootPassword (Sec 'Root1234!') -AdminPassword (Sec 'Sup3rSecretPw!') }
        $m | Should -Be $script:F6Child
    }
    It 'under -OvfToolPrompts and under -NoVCenterCheck the same resume asks for nothing and stops for nothing, as before' {
        $a = Get-UagDeployCredentials -Plans @($script:F6Plan) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:F6Plan) -OvfToolPrompts
        $a.VcCred | Should -BeNullOrEmpty
        $b = Get-UagDeployCredentials -Plans @($script:F6Plan) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:F6Plan) -NoVCenterCheck
        $b.VcCred | Should -BeNullOrEmpty
    }
}

Describe '-Only on an Import resume accepts a row with no export file only when the selection of the run selects it' {
    BeforeAll {
        $script:R3 = Join-Path $script:Work 'r3'; $null = New-Item -ItemType Directory -Path $script:R3 -Force
        $script:R3Head = "Fqdn,Name,Environment,Port,IniFile,Enabled`n"
        [IO.File]::WriteAllText("$($script:R3)/exp.csv", $script:R3Head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $script:R3Export = Invoke-Run "-Mode Export -Workbook '$($script:R3)/exp.csv' -OutputRoot '$($script:R3)/out-exp' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" $script:R3
        $script:R3ExportRun = Get-RunOf "$($script:R3)/out-exp" '*-export'
        # UAG6 (Prod) and UAG7 (Lab) have no export in the source.
        [IO.File]::WriteAllText("$($script:R3)/imp.csv", $script:R3Head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`nuag6-adm.example.test,UAG6,Prod,9443,,Y`nuag7-adm.example.test,UAG7,Lab,9443,,Y`n")
        $script:R3Tail = "-Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -NoGuide"
        function Start-R3Run([string]$Select, [string]$Tag) {
            $out = "$($script:R3)/out-$Tag"
            $r = Invoke-Run "-Mode Import -Workbook '$($script:R3)/imp.csv' -OutputRoot '$out' -FromRun '$($script:R3ExportRun)' $Select $($script:R3Tail)" $script:R3
            $r.ExitCode | Should -Be 0 -Because $r.Output
            return (Get-RunOf $out '*-import')
        }
        function Resume-R3([string]$Run, [string]$Only) {
            Set-RowState $Run 'UAG5' 'failed' 'import' 'failed'
            return (Invoke-Run "-Resume '$Run' -Only $Only -Credential `$global:Cred -Apply -Force -NoGuide" $script:R3)
        }
    }
    It 'a run started with -Only UAG5: -Only UAG6 names no row of the run, as in 0.11.5; -Only UAG5 goes on' {
        $script:R3Export.ExitCode | Should -Be 0 -Because $script:R3Export.Output
        $run = Start-R3Run '-Only UAG5' 'only'
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.Only | Should -Be @('UAG5')
        $r = Resume-R3 $run 'UAG6'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match '-Only UAG6: names no row of the run being resumed \(its rows: UAG5\)\. A resume continues the rows its run started with; start a new run for another row\.'
        (Flat $r.Lines) | Should -Not -Match 'SKIPPED, no export file'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed' -Because 'nothing was done'
        $ok = Resume-R3 $run 'UAG5'
        $ok.ExitCode | Should -Be 0 -Because $ok.Output
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
    }
    It 'a run started with -Environment Prod: its row with no file is accepted again, the Lab row with no file is not' {
        $run = Start-R3Run '-Environment Prod' 'env'
        $r = Resume-R3 $run 'UAG5,UAG6'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Match 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 3 UAG6 Prod uag6-adm\.example\.test 9443'
        $lab = Resume-R3 $run 'UAG5,UAG7'
        $lab.ExitCode | Should -Be 1 -Because $lab.Output
        (Flat $lab.Lines) | Should -Match '-Only UAG7: names no row of the run being resumed \(its rows: UAG5\)'
    }
    It 'a run with no selection on record: every row with no file is accepted' {
        $run = Start-R3Run '' 'all'
        $r = Resume-R3 $run 'UAG5,UAG7'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Not -Match 'names no row of the run being resumed'
        (Flat $r.Lines) | Should -Match 'SKIPPED, no export file for 1 appliance\(s\) \(unchanged\):.* 4 UAG7 Lab uag7-adm\.example\.test 9443'
    }
}

Describe 'an Enabled cell with no known value stops an Import resume as in 0.11.5, and main says so' {
    It 'a row added after the start with no file and Enabled maybe: one validation error, nothing done; the comment of the source names the case' {
        $dir = Join-Path $script:Work 'r2'; $null = New-Item -ItemType Directory -Path $dir -Force
        $head = "Fqdn,Name,Environment,Port,IniFile,Enabled`n"
        [IO.File]::WriteAllText("$dir/exp.csv", $head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $e = Invoke-Run "-Mode Export -Workbook '$dir/exp.csv' -OutputRoot '$dir/out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" $dir
        $e.ExitCode | Should -Be 0 -Because $e.Output
        $exp = Get-RunOf "$dir/out" '*-export'
        [IO.File]::WriteAllText("$dir/imp.csv", $head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $i = Invoke-Run "-Mode Import -Workbook '$dir/imp.csv' -OutputRoot '$dir/out' -FromRun '$exp' -Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -NoGuide" $dir
        $i.ExitCode | Should -Be 0 -Because $i.Output
        $run = Get-RunOf "$dir/out" '*-import'
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        [IO.File]::WriteAllText("$dir/imp.csv", $head + "uag5-adm.example.test,UAG5,Prod,9443,,Y`nuag7-adm.example.test,UAG7,Prod,abc,,maybe`n")
        $r = Invoke-Run "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide" $dir
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match ([regex]::Escape("row 3 [UAG7]: Enabled 'maybe' is not recognized; use Y, Yes, True or 1 to run the row, N, No, False, 0 or a blank cell to leave it out"))
        (Flat $r.Lines) | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed'
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Not -Match ([regex]::Escape('cannot have reported never adds a validation error to a resume'))
        $m | Should -Match ([regex]::Escape('An Enabled cell with') + '\s+#\s+' + [regex]::Escape('no known value is not one of them: Select-UagRows raises it for every row of the') + '\s+#\s+' + [regex]::Escape('workbook, so it stops a resume as in 0.11.5'))
    }
}

Describe 'a second import of a row in one run folder never overwrites its first pre-change backup' {
    # The first PUT times out after the appliance took the file (PutUnanswered); the resume has no
    # record importPut, so the row runs again from its backup. Before the fix the second backup was
    # written under the same names (the stamp of the run) and held the imported state: the one copy
    # of the appliance before the import, and with it the rollback, was lost.
    BeforeAll {
        $script:R7Orig = Get-FixtureText 'json/settings-uag3-full.json'
        $o = $script:R7Orig | ConvertFrom-Json -Depth 100
        $o.systemSettings.adminPasswordExpirationDays = 77
        $script:R7File = $o | ConvertTo-Json -Depth 100
        $script:R7Sys = Get-FixtureText 'xml/system-uag3.json'
        $script:R7Run = Join-Path $script:Work 'r7-run'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:R7Run 'state') -Force
        $script:R7Ctx = @{ RunDir = $script:R7Run; Credential = [pscredential]::new('admin', (Sec 'Sup3rSecretPw!')); Stamp = '20261124-130000'
                           TimeoutSec = 30; SkipCertificateCheck = $false; AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $true
                           SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                           BackupOptions = @{ Stamp = '20261124-130000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        function New-R7Row {
            $f = $script:R7File | ConvertFrom-Json -Depth 100
            return [pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'uag1-adm.example.test'; Port = 9443; AuthMode = 'Basic'; Line = 2
                                      Json = 'x.json'; Text = $script:R7File; Object = $f; AuthMethodFiles = @(); QuiesceMode = (Get-UagSettingsFlag -Settings $f -Path 'systemSettings.quiesceMode')
                                      AdminSaml = (Get-UagSettingsFlag -Settings $f -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $f) }
        }
        # The appliance: it holds the original aggregate until a PUT; a PUT in mode 'taken' stores
        # the body and then times out, as a lost answer does.
        $script:R7Live = $script:R7Orig; $script:R7PutMode = 'taken'
        function Invoke-WebRequest { param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
            if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
            switch -Regex ("$Uri") {
                '/rest/v1/config/settings\?format=INI$' { return (New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n") }
                '/rest/v1/config/settings$' {
                    if ($Method -eq 'PUT') {
                        $script:R7Live = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
                        if ($script:R7PutMode -eq 'taken') { throw [System.Threading.Tasks.TaskCanceledException]::new('The request was canceled due to the configured HttpClient.Timeout of 30 seconds elapsing.') }
                    }
                    return (New-StubResponse -ContentType 'application/json' -Content $script:R7Live)
                }
                '/rest/v1/config/system$' { return (New-StubResponse -ContentType 'application/json' -Content $script:R7Sys) }
                '/rest/v1/config/authmethod/' { throw (New-StubHttpError -StatusCode 404) }
                '/rest/v1/config/sp-metadata$' { return (New-StubResponse -ContentType 'application/json' -Content '{"items":[]}') }
                default { throw "STUB: unexpected $Method $Uri" }
            }
        }
        function Get-R7Days([string]$Path) { return [int](([IO.File]::ReadAllText($Path) | ConvertFrom-Json -Depth 100).systemSettings.adminPasswordExpirationDays) }
        $script:R7Backup = Join-Path $script:R7Run 'import' 'UAG1' 'backup'
        $script:R7First = . { Invoke-UagImportRow -Row (New-R7Row) -Context $script:R7Ctx } 6>$null 3>$null
        $script:R7FirstBytes = @{}
        foreach ($f in Get-ChildItem -LiteralPath $script:R7Backup -File) { $script:R7FirstBytes[$f.Name] = [IO.File]::ReadAllText($f.FullName) }
        $script:R7PutMode = 'ok'
        $script:R7Out = @(. { $script:R7Second = Invoke-UagImportRow -Row (New-R7Row) -Context $script:R7Ctx } 6>&1 3>&1 | ForEach-Object { "$_" })
    }
    It 'the first import ended with a PUT nobody read an answer of, and the appliance holds the file' {
        $script:R7First.PutUnanswered | Should -BeTrue -Because $script:R7First.Detail
        ($script:R7Live | ConvertFrom-Json -Depth 100).systemSettings.adminPasswordExpirationDays | Should -Be 77
        $script:R7Second.Status | Should -Be 'Imported' -Because $script:R7Second.Detail
    }
    It 'every file of the first backup is left as it was, and its settings JSON still holds the appliance before the import' {
        $now = @(Get-ChildItem -LiteralPath $script:R7Backup -File)
        @($now.Name | Sort-Object) | Should -Be @($script:R7FirstBytes.Keys | Sort-Object)
        foreach ($f in $now) { [IO.File]::ReadAllText($f.FullName) | Should -BeExactly $script:R7FirstBytes[$f.Name] -Because $f.Name }
        $json = @($now | Where-Object Name -like '*-settings-*.json')
        $json.Count | Should -Be 1
        Get-R7Days $json[0].FullName | Should -Not -Be 77
    }
    It 'the second backup goes to a folder of its own under backup/, and holds what the appliance held then' {
        $subs = @(Get-ChildItem -LiteralPath $script:R7Backup -Directory)
        $subs.Count | Should -Be 1
        $subs[0].Name | Should -Match '^retry-\d{8}-\d{6}(-\d+)?$'
        $j = @(Get-ChildItem -LiteralPath $subs[0].FullName -File -Filter '*-settings-*.json')
        $j.Count | Should -Be 1
        Get-R7Days $j[0].FullName | Should -Be 77
        (Flat $script:R7Out) | Should -Match ([regex]::Escape("an earlier backup of this row in this run folder is kept as it is: it holds the appliance before the first import attempt, and a rollback reads it; this backup goes to $($subs[0].Name)/ inside it"))
    }
    It 'the rollback (-FromRun of this run) and the result of the row name the first backup' {
        $src = Get-UagRunExportFiles -RunDir $script:R7Run -Name 'UAG1'
        $src | Should -Not -BeNullOrEmpty
        (Split-Path -Parent $src.Json) | Should -Be $script:R7Backup
        Get-R7Days $src.Json | Should -Not -Be 77
        $script:R7Second.Backup | Should -Be $src.Json
    }
    It 'a third attempt in the same second makes one more folder and touches neither earlier backup' {
        $before = @(Get-ChildItem -LiteralPath $script:R7Backup -Recurse -File | ForEach-Object { "$($_.FullName)|$([IO.File]::ReadAllText($_.FullName).Length)" })
        $null = . { Invoke-UagImportRow -Row (New-R7Row) -Context $script:R7Ctx } 6>$null 3>$null
        $null = . { Invoke-UagImportRow -Row (New-R7Row) -Context $script:R7Ctx } 6>$null 3>$null
        @(Get-ChildItem -LiteralPath $script:R7Backup -Directory).Count | Should -Be 3
        foreach ($b in $before) {
            $p = $b.Split('|')[0]
            Test-Path -LiteralPath $p | Should -BeTrue
            "$p|$([IO.File]::ReadAllText($p).Length)" | Should -Be $b
        }
        (Split-Path -Parent (Get-UagRunExportFiles -RunDir $script:R7Run -Name 'UAG1').Json) | Should -Be $script:R7Backup
    }
}
