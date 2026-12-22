# UAG-Automated-Deploy.ps1 0.11.7: the name of a new VM checked in its own VM
# folder, the cases a run can meet. One Describe per case. The launch stops: a
# cycle member whose Shutdown stage is under way, the Deploy windows loop, a
# child left running after its time. The identification of a VM and the VMs
# kept outside the folder. The records and the texts of a run. The unit tests
# use the stand-in vCenter of tests/Helpers/UagVcFolderStub.ps1. Nothing
# reaches a network. Every password here is made up in the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Sleeps = 0
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Sleeps++ }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0117r-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova'
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Write-Ini([string]$Leaf, [string]$Text) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag5-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''
                                Order = $null; Pair = ''; NewName = ''; VmName = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    $script:Target1 = 'vi://administrator%40vsphere.local@vc.example.test/DC%201/host/Cluster%20B'
    $script:IniBase = "[General]`nname=%NAME%`nsource=./$($script:OvaLeaf)`ntarget=%TARGET%`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.50`nnetmask0=255.255.255.0`nip1=198.51.100.50`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG5`nquiesceMode=false`n%FOLDER%`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    $script:PlanNo = 0
    function New-NPlan([string]$VmName, [string]$Folder = '', [hashtable]$Row = @{}, [string]$Target = $script:Target1) {
        $script:PlanNo++
        $leaf = "r$($script:PlanNo).ini"
        $p = Write-Ini $leaf ($script:IniBase.Replace('%NAME%', $VmName).Replace('%TARGET%', $Target).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })))
        return (Get-UagDeployPlan -Row (New-Row (@{ IniFile = $leaf } + $Row)) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    . (Join-Path $PSScriptRoot 'Helpers' 'UagVcFolderStub.ps1')
    $script:Logins = 0; $script:RefuseLogin = $false
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) $script:Logins++; if ($script:RefuseLogin) { throw 'HTTP 401: the vCenter login was refused' }; return 'tok-0117r' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    # No appliance in these tests: a drain finds none to quiesce and goes on.
    function Open-UagRowAuth { param($Row, [hashtable]$Context) throw 'STUB: no appliance in this test' }
    # The power calls of the shutdown and the restore, on the VMs of the stand-in (logged in $script:Power).
    # $script:OnStop: what happens while a guest shutdown is waited for (the between-polls hook runs there).
    $script:OnStop = $null
    function Stop-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff)
        $script:Power.Add("stop $VmId"); $script:Vms[$VmId].state = 'POWERED_OFF'
        if ($null -ne $script:OnStop) { & $script:OnStop }
        return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") }
    }
    function Start-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
        $script:Power.Add("start $VmId"); $script:Vms[$VmId].state = 'POWERED_ON'
        return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
    }
    function Test-UagAddressInUse { param([string]$Address) return @() }
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0117!' -AsPlainText -Force))
    function Invoke-Look([object[]]$Plans, [hashtable]$More = @{}) {
        $a = @{ Plans = @($Plans); Credential = $script:VcCred }
        foreach ($k in $More.Keys) { $a[$k] = $More[$k] }
        return (Invoke-UagVCenterLookup @a 6>$null)
    }
    function New-Run([object[]]$Rows, [string]$Mode = 'Cycle') {
        $d = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        foreach ($r in $Rows) { $null = Write-UagState -RunDir $d -Row $r -State 'pending' -Mode $Mode }
        return $d
    }
    function New-Ctx([string]$RunDir, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $RunDir; VcCred = $script:VcCred; AllowOverwrite = $false; InPlace = $true; DeployDir = $script:Pkg; ManifestHost = [Environment]::MachineName
                ShutdownWaitSeconds = 45; DrainSeconds = 0; NoAddressProbe = $false; ForcePowerOff = $true; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30
                ChildTimeoutMinutes = 120; CutoverWaitSeconds = 30; RootPlain = 'made-up-root-1'; AdminPlain = 'made-up-admin-2'; UemPlain = @{}; PwshExe = 'pwsh' }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function Vm([string]$Name, [string]$State, [string]$Folder) { return @{ name = $Name; state = $State; folder = $Folder } }
    # The record nameSeen as the state file holds it; -States: the power state of each id before the launch.
    function SeenRec([string]$Name, [string[]]$Ids = @(), [string[]]$Replaceable = @(), [string[]]$Kept = @(), [hashtable]$States = @{}, [string]$FolderId = 'group-v21', [string]$Where = "the folder 'Prod/UAG' of datacenter 'DC 1'") {
        return @{ name = $Name; vcenter = 'vc.example.test:443'; at = (Get-Date).ToString('o'); by = 'guard'; ids = @($Ids); replaceable = @($Replaceable); kept = @($Kept); states = $States; folderId = $FolderId; where = $Where }
    }
    function Find([string]$Name, [hashtable]$More = @{}) { $a = @{ VcHost = 'vc.example.test'; Port = 443; Token = 't'; Name = $Name }; foreach ($k in $More.Keys) { $a[$k] = $More[$k] }; return (Find-UagDeployedVm @a) }
    # An in-place row: the old VM vm-5 'UAG5' recorded; -Deployed: past its child (the deploy step ok).
    function New-Past([string]$VmName = 'UAG5N', [hashtable]$OldExtra = @{}, $NameSeen, [bool]$Deployed = $true, [hashtable]$Row = @{}) {
        $plan = New-NPlan $VmName 'Prod/UAG' -Row $Row
        $run = New-Run @($plan.Row)
        $old = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false }
        foreach ($k in $OldExtra.Keys) { $old[$k] = $OldExtra[$k] }
        $extra = @{ oldVm = $old }
        if ($null -ne $NameSeen) { $extra['nameSeen'] = $NameSeen }
        if ($Deployed) { $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub' -Extra $extra }
        else { $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra $extra }
        return [pscustomobject]@{ Plan = $plan; Run = $run }
    }
    function Get-St($Past, [string]$Name = 'UAG5') { return (Get-UagState -RunDir $Past.Run -Name $Name) }
    # A child of a block or of a Deploy in a window, as the launcher hands it back: -Exited $false is still running.
    function New-Job($Plan, [bool]$Exited = $true) {
        return [pscustomobject]@{ Plan = $Plan; Proc = [pscustomobject]@{ Id = 4242; HasExited = $Exited; ExitCode = 0 }; Started = (Get-Date); TimedOut = $false; Transcript = ''; LaunchIni = ''; Dir = ''; SafeVm = '' }
    }
    # The state of a block as Invoke-UagCycleBlock builds it.
    function New-BlockState([hashtable]$Context, [bool]$Windows = $true) {
        return @{ Context = $Context; Resuming = $false; Windows = $Windows; Limit = 2; TailOrder = 'Finish'; InPlace = $true
                  Rows = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{}
                  Queue = [System.Collections.Generic.List[object]]::new(); Running = [System.Collections.Generic.List[object]]::new()
                  Ready = [System.Collections.Generic.List[object]]::new(); TimedOut = [System.Collections.Generic.List[object]]::new()
                  LaunchesStopped = $false; StoppedBy = ''; Started = (Get-Date); DrainPending = [System.Collections.Generic.List[object]]::new() }
    }
    function Reset-Flags { $script:UagLaunchStop = $null; $script:UagNameRuleClosed = ''; $script:RefuseLogin = $false; $script:OnStop = $null; $script:Logins = 0; $script:Sleeps = 0; $script:UagBetweenPolls = $null; $script:UagCycleBlockState = $null }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Deploy in windows: the check after a child comes before the next launch' {
    BeforeAll {
        $script:Launched = [System.Collections.Generic.List[string]]::new()
        $script:RowCalls = [System.Collections.Generic.List[string]]::new()
        $script:GoneAfter = @{}
        function Save-UagChildLaunchRecord { param($RunDir, $Plan, [switch]$New, $ProcessId, $LaunchIni) }
        function Get-UagChildWindowTitle { param($Plan) return 'w' }
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle) $script:Launched.Add([string]$Plan.Name); return (New-Job $Plan) }
        # The child of a row named in $script:GoneAfter removed a VM kept outside its folder (the reading of --overwrite not holding).
        function Receive-UagChildJob {
            param($Job, [hashtable]$Context)
            $n = [string]$Job.Plan.Name
            if ($script:GoneAfter.ContainsKey($n)) { $null = $script:Vms.Remove([string]$script:GoneAfter[$n]) }
            return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 }
        }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild, [bool]$SkipVerify) $script:RowCalls.Add("$($Plan.Name) skipChild=$SkipChild"); return @() }
        # Three Deploy rows, each with a VM of its name kept outside its folder (in Lab).
        function New-Three {
            Set-Vc117 -Vms @{ 'vm-71' = (Vm 'UAGANEW' 'POWERED_ON' 'group-v10'); 'vm-72' = (Vm 'UAGBNEW' 'POWERED_ON' 'group-v10'); 'vm-73' = (Vm 'UAGCNEW' 'POWERED_ON' 'group-v10') }
            $pa = New-NPlan 'UAGANEW' 'Prod/UAG' @{ Name = 'UAGA'; Fqdn = 'uaga-adm.example.test' }
            $pb = New-NPlan 'UAGBNEW' 'Prod/UAG' @{ Name = 'UAGB'; Fqdn = 'uagb-adm.example.test' }
            $pc = New-NPlan 'UAGCNEW' 'Prod/UAG' @{ Name = 'UAGC'; Fqdn = 'uagc-adm.example.test' }
            $run = New-Run @($pa.Row, $pb.Row, $pc.Row) 'Deploy'
            $i = 70
            foreach ($p in @($pa, $pb, $pc)) { $i++; $null = Write-UagState -RunDir $run -Row $p.Row -Extra @{ nameSeen = (SeenRec ([string]$p.VmName) @("vm-$i") @() @("vm-$i") @{ "vm-$i" = 'POWERED_ON' }) } }
            return [pscustomobject]@{ Plans = @($pa, $pb, $pc); Run = $run; Ctx = @{ RunDir = $run; VcCred = $script:VcCred; AllowOverwrite = $false; DeployDir = $script:Pkg; ChildTimeoutMinutes = 120 } }
        }
    }
    BeforeEach { Reset-Flags; $script:Launched.Clear(); $script:RowCalls.Clear(); $script:GoneAfter = @{} }
    AfterEach { Reset-Flags }
    It 'three rows, one slot, the kept VM of the first gone after its child: the second and the third are not launched' {
        $t = New-Three
        $script:GoneAfter = @{ UAGA = 'vm-71' }
        $recs = @(Invoke-UagDeployWindows -Plans $t.Plans -Context $t.Ctx -ThrottleLimit 1 6>$null 3>$null)
        @($script:Launched) | Should -Be @('UAGA') -Because 'the stop of the check after the child of UAGA is set before the slot is filled again'
        @($recs).Count | Should -Be 3
        $recs[0].Ok | Should -BeTrue
        @($recs[0].SavedRows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=ok', 'untouched=failed')
        [bool]$recs[1].NotLaunched | Should -BeTrue; [bool]$recs[2].NotLaunched | Should -BeTrue
        $script:UagLaunchStop | Should -Match 'vm-71 is no longer in vCenter'
        (Get-UagState -RunDir $t.Run -Name 'UAGA').steps.untouched.result | Should -Be 'failed'
    }
    It 'through Invoke-UagDeployMode: the rows not launched read deploy skipped, nothing is written twice, the first row goes on' {
        $t = New-Three
        $script:GoneAfter = @{ UAGA = 'vm-71' }
        $rows = @(Invoke-UagDeployMode -Plans $t.Plans -RunDir $t.Run -Context $t.Ctx -Resuming $false -Parallel $true -ThrottleLimit 1 6>$null 3>$null)
        @($script:Launched) | Should -Be @('UAGA')
        @($script:RowCalls) | Should -Be @('UAGA skipChild=True') -Because 'the chain of the row whose child ran goes on; no other row is deployed'
        @($rows | Where-Object { $_.Name -eq 'UAGA' } | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=ok', 'untouched=failed')
        foreach ($n in 'UAGB', 'UAGC') {
            $st = Get-UagState -RunDir $t.Run -Name $n
            $st.steps.deploy.result | Should -Be 'skipped'
            $st.steps.deploy.detail | Should -Match '^not launched: no further launch in this run, since a VM kept outside the folder of an earlier new VM is gone, changed or not readable \('
            @($rows | Where-Object { $_.Name -eq $n } | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=skipped')
        }
        [bool]$script:UagLaunchStop | Should -BeTrue -Because 'main turns the flag into the exit code 1'
    }
    It 'every kept VM still there: every row is launched, each with its step untouched ok' {
        $t = New-Three
        $null = @(Invoke-UagDeployMode -Plans $t.Plans -RunDir $t.Run -Context $t.Ctx -Resuming $false -Parallel $true -ThrottleLimit 1 6>$null 3>$null)
        @($script:Launched) | Should -Be @('UAGA', 'UAGB', 'UAGC')
        foreach ($n in 'UAGA', 'UAGB', 'UAGC') { (Get-UagState -RunDir $t.Run -Name $n).steps.untouched.result | Should -Be 'ok' }
        $script:UagLaunchStop | Should -BeNullOrEmpty
    }
}

Describe 'A child left running after its time, and the VMs kept outside its folder' {
    BeforeAll {
        $script:Launched = [System.Collections.Generic.List[string]]::new()
        $script:RowCalls = [System.Collections.Generic.List[string]]::new()
        $script:Running = @(); $script:EndsLater = $false
        function Save-UagChildLaunchRecord { param($RunDir, $Plan, [switch]$New, $ProcessId, $LaunchIni) }
        function Get-UagChildWindowTitle { param($Plan) return 'w' }
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle) $script:Launched.Add([string]$Plan.Name); return (New-Job $Plan ([string]$Plan.Name -notin $script:Running)) }
        function Receive-UagChildJob { param($Job, [hashtable]$Context) return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 } }
        # A child still running is past its time at once; with $script:EndsLater it has ended by the end of the loop.
        function Test-UagChildTimedOut { param($Job, [int]$TimeoutMinutes) if ($script:EndsLater) { $Job.Proc.HasExited = $true }; return $true }
        function Get-UagChildVerdict { return [pscustomobject]@{ Ok = $false; Why = 'no success line in the transcript'; OvfToolLog = ''; CfgNote = '' } }
        function Write-UagLiveChildWarning { param($Job, [hashtable]$Context, [switch]$ResumeJudges) }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild, [bool]$SkipVerify) $script:RowCalls.Add("$($Plan.Name) skipChild=$SkipChild"); return @() }
        function Invoke-UagLaunchGuard { param($Plan, [hashtable]$Context) return [pscustomobject]@{ Ok = $true; Detail = ''; Rows = @() } }
        # UAGA and UAGB: rows the per-folder rule let through (a VM of the name in Lab); UAGC: no VM of its name anywhere.
        function New-Held {
            Set-Vc117 -Vms @{ 'vm-71' = (Vm 'UAGANEW' 'POWERED_ON' 'group-v10'); 'vm-72' = (Vm 'UAGBNEW' 'POWERED_ON' 'group-v10') }
            $pa = New-NPlan 'UAGANEW' 'Prod/UAG' @{ Name = 'UAGA'; Fqdn = 'uaga-adm.example.test' }
            $pb = New-NPlan 'UAGBNEW' 'Prod/UAG' @{ Name = 'UAGB'; Fqdn = 'uagb-adm.example.test' }
            $pc = New-NPlan 'UAGCNEW' 'Prod/UAG' @{ Name = 'UAGC'; Fqdn = 'uagc-adm.example.test' }
            foreach ($p in @($pa, $pb)) { $p | Add-Member -NotePropertyName NameRelaxed -NotePropertyValue $true -Force }
            $run = New-Run @($pa.Row, $pb.Row, $pc.Row) 'Deploy'
            $null = Write-UagState -RunDir $run -Row $pa.Row -Extra @{ nameSeen = (SeenRec 'UAGANEW' @('vm-71') @() @('vm-71') @{ 'vm-71' = 'POWERED_ON' }) }
            $null = Write-UagState -RunDir $run -Row $pb.Row -Extra @{ nameSeen = (SeenRec 'UAGBNEW' @('vm-72') @() @('vm-72') @{ 'vm-72' = 'POWERED_ON' }) }
            return [pscustomobject]@{ Plans = @($pa, $pb, $pc); Run = $run; Ctx = @{ RunDir = $run; VcCred = $script:VcCred; AllowOverwrite = $false; DeployDir = $script:Pkg; ChildTimeoutMinutes = 1 } }
        }
    }
    BeforeEach { Reset-Flags; $script:Launched.Clear(); $script:RowCalls.Clear(); $script:Running = @('UAGA'); $script:EndsLater = $false }
    AfterEach { Reset-Flags }
    It 'Deploy in windows, the child still running: no later row the per-folder rule let through is launched, its kept VMs are not read' {
        $t = New-Held
        $rows = @(Invoke-UagDeployMode -Plans $t.Plans -RunDir $t.Run -Context $t.Ctx -Resuming $false -Parallel $true -ThrottleLimit 1 6>$null 3>$null)
        @($script:Launched) | Should -Be @('UAGA', 'UAGC') -Because 'UAGB shares the risk of UAGA; UAGC met no VM of its name elsewhere'
        $b = Get-UagState -RunDir $t.Run -Name 'UAGB'
        $b.steps.deploy.result | Should -Be 'skipped'
        $b.steps.deploy.detail | Should -Be 'not launched: the child of UAGA timed out while VMs of its name kept outside its folder may still be replaced by its OVF Tool, so no row whose name a VM in another folder holds is launched after it in this run'
        $a = Get-UagState -RunDir $t.Run -Name 'UAGA'
        $a.steps.deploy.result | Should -Be 'failed'; $a.steps.deploy.detail | Should -Match '^still running after 1 min'
        $a.steps.untouched.result | Should -Be 'skipped'
        $a.steps.untouched.detail | Should -Match "^the VMs of the name 'UAGANEW' kept outside the folder the new VM went to \(the folder 'Prod/UAG' of datacenter 'DC 1'\) were not read: the child of this row was left running after its time and may still upload"
        @(Get-VcCalls '/vcenter/vm/vm-71$').Count | Should -Be 0 -Because 'a child which may still upload proves nothing yet'
        @($rows | Where-Object { $_.Name -eq 'UAGA' } | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=failed', 'untouched=skipped')
        @($script:RowCalls) | Should -Be @('UAGC skipChild=True')
        $script:UagLaunchStop | Should -BeNullOrEmpty
        # A later process of the run: every name on the whole vCenter until the VMs are read.
        Get-UagNameRuleClosedReason -RunDir $t.Run | Should -Match '^the step untouched of row UAGA reads skipped in this run folder \(the VMs kept outside the folder of its new VM were not read: its child was left running after its time, or still ran when a resume began\)'
    }
    It 'Deploy in windows, the child ended by the end of the loop: its kept VMs are read then' {
        $t = New-Held
        $script:EndsLater = $true
        $null = @(Invoke-UagDeployMode -Plans $t.Plans -RunDir $t.Run -Context $t.Ctx -Resuming $false -Parallel $true -ThrottleLimit 1 6>$null 3>$null)
        $a = Get-UagState -RunDir $t.Run -Name 'UAGA'
        $a.steps.untouched.result | Should -Be 'ok'
        @(Get-VcCalls '/vcenter/vm/vm-71$').Count | Should -Be 1
        Get-UagNameRuleClosedReason -RunDir $t.Run | Should -Be ''
    }
    It 'a cycle: the end of the block reads the kept VMs of a timed-out child which has ended, and not those of one still running' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $seen = SeenRec 'UAG5N' @('vm-60') @() @('vm-60') @{ 'vm-60' = 'POWERED_ON' }
        $p = New-Past -NameSeen $seen -Deployed $false
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'still running after 1 min (pid 4242); left running'
        $state = New-BlockState (New-Ctx $p.Run)
        $state.TimedOut.Add((New-Job $p.Plan $true))
        $null = . { Complete-UagCycleChildren -State $state } 6>$null 3>$null
        (Get-St $p).steps.untouched.result | Should -Be 'ok'
        @($state.Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('untouched=ok')
        $q = New-Past -NameSeen $seen -Deployed $false
        $script:Calls.Clear()
        $state2 = New-BlockState (New-Ctx $q.Run)
        $state2.TimedOut.Add((New-Job $q.Plan $false))
        $null = . { Complete-UagCycleChildren -State $state2 } 6>$null 3>$null
        (Get-St $q).steps.untouched.result | Should -Be 'skipped'
        @(Get-VcCalls '/vcenter/vm/vm-60$').Count | Should -Be 0
    }
}

Describe 'A cycle member whose Shutdown stage is under way when the stop is set' {
    BeforeAll {
        $script:Windows = 0
        function Save-UagChildLaunchRecord { param($RunDir, $Plan, [switch]$New, $ProcessId, $LaunchIni) }
        function Get-UagChildWindowTitle { param($Plan) return 'w' }
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle) $script:Windows++; return (New-Job $Plan $false) }
        # The child of the sibling removed the VM kept outside its folder.
        function Receive-UagChildJob {
            param($Job, [hashtable]$Context)
            $null = $script:Vms.Remove('vm-71')
            return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 }
        }
        # A block of two in windows: the child of UAGA (a VM of its name kept in Lab) has exited and waits
        # for its collect; UAG5 (old VM vm-5, powered on) is next in the queue.
        function New-Two([int]$DrainSeconds = 0) {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-71' = (Vm 'UAGANEW' 'POWERED_ON' 'group-v10') }
            $p = New-Past -Deployed $false
            $pa = New-NPlan 'UAGANEW' 'Prod/UAG' @{ Name = 'UAGA'; Fqdn = 'uaga-adm.example.test' }
            $null = Write-UagState -RunDir $p.Run -Row $pa.Row -State 'exported' -Mode 'Cycle' -Step 'deploy' -Result 'running' -Detail 'pid 4242' -Extra @{ nameSeen = (SeenRec 'UAGANEW' @('vm-71') @() @('vm-71') @{ 'vm-71' = 'POWERED_ON' }) }
            $state = New-BlockState (New-Ctx $p.Run @{ DrainSeconds = $DrainSeconds })
            $state.Running.Add((New-Job $pa $true))
            return [pscustomobject]@{ Plan = $p.Plan; Run = $p.Run; State = $state; Sibling = $pa }
        }
    }
    BeforeEach { Reset-Flags; $script:Windows = 0 }
    AfterEach { Reset-Flags }
    It 'the stop set during the drain: the old appliance is not shut down and nothing is launched' {
        $t = New-Two -DrainSeconds 5
        $null = . { Invoke-UagCycleTopUp -State $t.State -Plan $t.Plan } 6>$null 3>$null
        (Get-UagState -RunDir $t.Run -Name 'UAGA').steps.untouched.result | Should -Be 'failed' -Because 'the hook of the drain collected the sibling and read its kept VM'
        [bool]$script:UagLaunchStop | Should -BeTrue
        @($script:Power) | Should -BeNullOrEmpty -Because 'no later shutdown of the run takes place'
        $script:Windows | Should -Be 0 -Because 'no later launch of the run takes place'
        $st = Get-UagState -RunDir $t.Run -Name 'UAG5'
        $st.steps.shutdown.result | Should -Be 'skipped'
        $st.steps.shutdown.detail | Should -Be "not shut down: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child, so no further launch or shutdown takes place in this run and the old appliance 'UAG5' keeps serving; -Resume launches it"
        $st.steps.cycle.result | Should -Be 'pending'
        $st.steps.cycle.detail | Should -Be "not launched: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child (found during the shutdown of 'UAG5'), so no further launch or shutdown takes place in this run; the old VM was not shut down; -Resume launches it"
        $t.State.Outcomes['UAG5'] | Should -Be 'notAttempted'
        $script:Vms['vm-5'].state | Should -Be 'POWERED_ON'
    }
    It 'the stop set while the guest shutdown is waited for: the old VM is powered on again, no guard runs and nothing is launched' {
        $t = New-Two
        $script:OnStop = { Invoke-UagBetweenPolls }
        $null = . { Invoke-UagCycleTopUp -State $t.State -Plan $t.Plan } 6>$null 3>$null
        [bool]$script:UagLaunchStop | Should -BeTrue
        @($script:Power) | Should -Be @('stop vm-5', 'start vm-5') -Because 'the appliance just shut down has no replacement coming'
        $script:Windows | Should -Be 0
        $st = Get-UagState -RunDir $t.Run -Name 'UAG5'
        $st.steps.shutdown.result | Should -Be 'ok'
        $st.steps.PSObject.Properties['guard'] | Should -BeNullOrEmpty
        $st.PSObject.Properties['nameSeen'] | Should -BeNullOrEmpty -Because 'the guard of a launch which will not take place is not run'
        $st.steps.cycle.result | Should -Be 'pending'
        $st.steps.cycle.detail | Should -Match "found during the shutdown of 'UAG5'\), so no further launch or shutdown takes place in this run; the old VM is powered on again; -Resume launches it$"
        $t.State.Outcomes['UAG5'] | Should -Be 'notAttempted'
        $script:Vms['vm-5'].state | Should -Be 'POWERED_ON'
    }
    It 'a member replaced under its own name with -AllowOverwrite: the old VM is powered on again too, and the cycle step says what happened' {
        # The untouched old VM is never taken for a replacement which kept its id.
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v21'); 'vm-71' = (Vm 'UAGANEW' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG' @{ VmName = 'UAG5' }
        (Invoke-Look @($plan) @{ InPlace = $true; AllowOverwrite = $true }).Errors | Should -BeNullOrEmpty
        $run = New-Run @($plan.Row)
        Save-UagNameSeenRecord -RunDir $run -Plan $plan
        @((Get-UagState -RunDir $run -Name 'UAG5').nameSeen.replaceable) | Should -Be @('vm-5')
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub'
        $pa = New-NPlan 'UAGANEW' 'Prod/UAG' @{ Name = 'UAGA'; Fqdn = 'uaga-adm.example.test' }
        $null = Write-UagState -RunDir $run -Row $pa.Row -State 'exported' -Mode 'Cycle' -Step 'deploy' -Result 'running' -Detail 'pid 4242' -Extra @{ nameSeen = (SeenRec 'UAGANEW' @('vm-71') @() @('vm-71') @{ 'vm-71' = 'POWERED_ON' }) }
        $state = New-BlockState (New-Ctx $run @{ AllowOverwrite = $true })
        $state.Running.Add((New-Job $pa $true))
        $script:OnStop = { Invoke-UagBetweenPolls }
        $null = . { Invoke-UagCycleTopUp -State $state -Plan $plan } 6>$null 3>$null
        [bool]$script:UagLaunchStop | Should -BeTrue
        @($script:Power) | Should -Be @('stop vm-5', 'start vm-5') -Because 'the appliance just shut down has no replacement coming'
        $script:Windows | Should -Be 0
        $script:Vms['vm-5'].state | Should -Be 'POWERED_ON'
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.steps.restore.result | Should -Be 'ok'
        $st.steps.restore.detail | Should -Be "'UAG5' powered on again (nothing was launched); -Resume shuts it down again and deploys"
        $st.steps.cycle.detail | Should -Match "found during the shutdown of 'UAG5'\), so no further launch or shutdown takes place in this run; the old VM is powered on again; -Resume launches it$"
        $state.Outcomes['UAG5'] | Should -Be 'notAttempted'
    }
    It 'an old VM which does not power on again after the stop: the cycle step says so and points at the step restore' {
        $t = New-Two
        $script:OnStop = { Invoke-UagBetweenPolls }
        function Start-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
            $script:Power.Add("start $VmId")
            return [pscustomobject]@{ Ok = $false; State = 'POWERED_OFF'; Lines = @("${VmName}: still POWERED_OFF after 60 s") }
        }
        $null = . { Invoke-UagCycleTopUp -State $t.State -Plan $t.Plan } 6>$null 3>$null
        @($script:Power) | Should -Be @('stop vm-5', 'start vm-5')
        $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
        $st = Get-UagState -RunDir $t.Run -Name 'UAG5'
        $st.steps.restore.result | Should -Be 'failed'
        $st.steps.cycle.detail | Should -Be "not launched: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child (found during the shutdown of 'UAG5'), so no further launch or shutdown takes place in this run; the old VM was NOT powered on again (the step restore of this row says why); -Resume launches it"
        $script:Windows | Should -Be 0
    }
    It 'no stop: the same member is shut down, guarded and launched' {
        $t = New-Two
        $script:Vms['vm-71'].name = 'UAGANEW'
        function Receive-UagChildJob { param($Job, [hashtable]$Context) return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 } }
        $script:OnStop = { Invoke-UagBetweenPolls }
        $null = . { Invoke-UagCycleTopUp -State $t.State -Plan $t.Plan } 6>$null 3>$null
        $script:UagLaunchStop | Should -BeNullOrEmpty
        @($script:Power) | Should -Be @('stop vm-5')
        $script:Windows | Should -Be 1
    }
    It 'the shutdown itself, with the stop set and no drain: the VM is left running' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
        $p = New-Past -Deployed $false
        $script:UagLaunchStop = 'a VM kept outside the folder is gone'
        $sd = . { Invoke-UagInPlaceShutdown -Plan $p.Plan -Context (New-Ctx $p.Run) -OldIdentity $null } 6>$null 3>$null
        $sd.Ok | Should -BeFalse; $sd.Stopped | Should -BeTrue
        @($script:Power) | Should -BeNullOrEmpty
        (Get-St $p).steps.shutdown.result | Should -Be 'skipped'
    }
}

Describe 'A recorded id answering 404 is gone only when no VM carries the name either' {
    BeforeAll {
        $script:Auth = [pscustomobject]@{ BaseUri = 'https://uag5-adm.example.test:9443'; Mode = 'Basic'; Headers = @{}; SkipCertificateCheck = $false; Token = '' }
        function Invoke-Check1([hashtable]$Vc) {
            $dir = Join-Path $script:Work ('chk-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
            $base = @{ HostName = 'vc.example.test'; Port = 443; Credential = $script:VcCred; Token = 'tok-check-0117r'; Flavor = 'api' }
            foreach ($k in $Vc.Keys) { $base[$k] = $Vc[$k] }
            $res = . { Test-UagDeployed -Auth $script:Auth -Dir $dir -Expected @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = ''; HealthCheckUrl = '' } -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter $base } 6>$null
            return [pscustomobject]@{ Res = $res; C1 = @($res.Checks | Where-Object Number -eq 1)[0] }
        }
        # An in-place row verified once: the record newVm names vm-60, which vCenter no longer holds.
        function New-Recorded {
            $p = New-Past -NameSeen (SeenRec 'UAG5N' @() @() @())
            $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -Extra @{ newVm = (New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-60'; name = 'UAG5N' }) -Plan $p.Plan -State (Get-St $p)) }
            (Get-UagNewVmRecord -State (Get-St $p) -Plan $p.Plan).Id | Should -Be 'vm-60'
            return $p
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'Find-UagDeployedVm: one VM of the name is taken as through 0.11.6, several are a doubt, none is gone' {
        Set-Vc117 -Vms @{ 'vm-61' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $one = Find 'X' @{ RecordId = 'vm-60'; RecordName = 'X' }
        $one.Vm.vm | Should -Be 'vm-61'; $one.How | Should -Be 'reregistered'; $one.RecordGone | Should -BeTrue; $one.Gone | Should -BeFalse
        Set-Vc117 -Vms @{ 'vm-61' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-62' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $two = Find 'X' @{ RecordId = 'vm-60'; RecordName = 'X' }
        $two.Vm | Should -BeNullOrEmpty; $two.RecordGone | Should -BeTrue; $two.Gone | Should -BeFalse
        $two.Doubt | Should -Be 'the VM this run identified after its launch (vm-60) is no longer in vCenter under its id, and vm-61 POWERED_ON, vm-62 POWERED_OFF carry the name now (a VM registered again gets a new id)'
        # A VM listed under the name before the launch is no candidate: the record is gone.
        Set-Vc117 -Vms @{ 'vm-62' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $g = Find 'X' @{ RecordId = 'vm-60'; RecordName = 'X'; Seen = [pscustomobject]@{ Ids = @('vm-62'); Replaceable = @(); Kept = @('vm-62'); States = @{ 'vm-62' = 'POWERED_OFF' } } }
        $g.Gone | Should -BeTrue; $g.Absent | Should -BeTrue; $g.Vm | Should -BeNullOrEmpty
    }
    It 'in place, the replacement registered again and running: the row is ready, as through 0.11.6' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-61' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Recorded
        $fr = . { Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $fr.Ok | Should -BeTrue; $fr.ReplacementId | Should -Be 'vm-61'; $fr.ReplacementHow | Should -Be 'reregistered'
    }
    It 'in place, such a VM powered off: nothing is set back, nothing is powered, and it is never recorded as the VM left behind' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-61' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21') }
        $p = New-Recorded
        $fr = . { Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $fr.Ok | Should -BeFalse
        $fr.Lookup | Should -BeFalse -Because 'step 1c of the row then writes restore skipped (action needed) and changes nothing'
        $fr.Detail | Should -Be "the VM this run identified after its launch is no longer in vCenter vc.example.test under its id, and vm-61 POWERED_OFF carries the name 'UAG5N' now (a VM registered again gets a new id), so the replacement is not told apart with certainty"
        # Step 1c of the row on this answer: the deploy step stays ok, the records stay, no power call.
        $rows = . { @(Invoke-UagCycleRow -Plan $p.Plan -Context (New-Ctx $p.Run) -Resuming $true -Stage 'Finish') } 6>$null 3>$null
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('restore=skipped')
        $st = Get-St $p
        $st.steps.deploy.result | Should -Be 'ok'
        $st.newVm.id | Should -Be 'vm-60' -Because 'nothing was set back'
        $st.PSObject.Properties['leftoverVm'] | Should -BeNullOrEmpty
        @($script:Power) | Should -BeNullOrEmpty
    }
    It 'the restore beside such a VM powers nothing, records no id, and the next resume lets ovftool replace no VM' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-61' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Recorded
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null 3>$null
        @($script:Power) | Should -BeNullOrEmpty -Because 'the old VM is never powered on beside a running VM of the name'
        $st = Get-St $p
        $st.steps.restore.result | Should -Be 'skipped'
        $st.leftoverVm.id | Should -Be ''
        @($st.leftoverVm.doubt) | Should -Be @('vm-61')
        # The pre-flight of the resume after a deploy step set back: the VM in the folder is an error, never replaced
        # unasked (the reason says what the restore saw). The run folder shows the launch (the child record), and a VM
        # which is not powered off is refused first by the in-place rule of 0.11.6; powered off, the reason with what
        # the restore saw is given.
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'set back' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
        $look = Invoke-Look @($p.Plan) @{ InPlace = $true; RunDir = $p.Run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        @($p.Plan.OverwriteVmIds) | Should -BeNullOrEmpty
        (Flat $look.Errors) | Should -Match ([regex]::Escape('So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row.'))
        $script:Vms['vm-61'].state = 'POWERED_OFF'
        $look = Invoke-Look @($p.Plan) @{ InPlace = $true; RunDir = $p.Run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        @($p.Plan.OverwriteVmIds) | Should -BeNullOrEmpty
        (Flat $look.Errors) | Should -Match ([regex]::Escape('It is not the VM the earlier attempt of this run left behind (the restore saw vm-61 under the name and could not tell which was the replacement): rename or remove it in vCenter, or pass -AllowOverwrite.'))
    }
    It 'check 1 names the VM taken, and fails naming the VMs when several carry the name' {
        Set-Vc117 -Vms @{ 'vm-61' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $c = Invoke-Check1 @{ VmName = 'X'; VmId = 'vm-60'; VmRecordName = 'X' }
        $c.C1.Result | Should -Be 'ok'
        $c.C1.Detail | Should -Be "VM 'X' (vm-61, the only VM of the name now: the VM this run identified after its launch (vm-60) is no longer in vCenter under its id, so this one is taken as through 0.11.6) is POWERED_ON in vCenter vc.example.test"
        $c.Res.Vm.How | Should -Be 'reregistered'
        Set-Vc117 -Vms @{ 'vm-61' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-62' = (Vm 'X' 'POWERED_ON' 'group-v10') }
        $d = Invoke-Check1 @{ VmName = 'X'; VmId = 'vm-60'; VmRecordName = 'X' }
        $d.C1.Result | Should -Be 'failed'
        $d.C1.Detail | Should -Be "the VM this run identified after its launch (vm-60, 'X') is no longer in vCenter vc.example.test under its id, and 2 VMs carry the name 'X' now (vm-61 POWERED_ON, vm-62 POWERED_ON): check in vCenter whether one of them is this VM registered again (vcenter.json lists them)"
    }
    It 'a VM taken after its record is gone is never written as the record newVm' {
        Set-Vc117 -Vms @{ 'vm-61' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21'); 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30') }
        $p = New-Recorded
        $vc = Get-UagCheckVCenter -Plan $p.Plan -Context (New-Ctx $p.Run)
        $c = Invoke-Check1 $vc
        $c.Res.Vm.Id | Should -Be 'vm-61'
        Save-UagNewVmRecord -RunDir $p.Run -Plan $p.Plan -Result $c.Res
        (Get-St $p).newVm.id | Should -Be 'vm-60'
    }
}

Describe 'The check after a child tries for about a minute, and a read which still fails stops the launches' {
    BeforeAll {
        $script:DetailKey = '^GET https://vc\.example\.test:443/api/vcenter/vm/(vm-\d+)$'
        # The detail of a VM answers HTTP 503 for the first -Times requests.
        function Set-DetailFailing([int]$Times) {
            $script:Routes.Contains($script:DetailKey) | Should -BeTrue
            $script:FailLeft = $Times; $script:RealDetail = $script:Routes[$script:DetailKey]
            $script:Routes[$script:DetailKey] = { param([string]$u) if ($script:FailLeft -gt 0) { $script:FailLeft--; throw (New-StubHttpError -StatusCode 503) }; & $script:RealDetail $u }
        }
        function New-Kept { return (New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60') @{ 'vm-60' = 'POWERED_ON' })) }
        # The seconds the tries wait, summed (no test sleeps).
        $script:SleepSeconds = 0
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Sleeps++; $script:SleepSeconds += $Seconds }
        # The check with its console lines: R (the result row) and Notes (the lines, each on one line).
        function Invoke-Kept($Past) {
            $all = @(. { Test-UagKeptVms -Plan $Past.Plan -Context (New-Ctx $Past.Run) -State (Get-St $Past) } 6>&1 3>&1)
            $isLine = { param($x) $x -is [System.Management.Automation.InformationRecord] -or $x -is [System.Management.Automation.WarningRecord] }
            return [pscustomobject]@{ R = @($all | Where-Object { -not (& $isLine $_) })[-1]; Notes = (Flat @($all | Where-Object { & $isLine $_ } | ForEach-Object { "$_" })) }
        }
    }
    BeforeEach { Reset-Flags; $script:SleepSeconds = 0; Set-Vc117 -Vms @{ 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') } }
    AfterEach { Reset-Flags }
    It 'a vCenter failing for a moment: the second try reads the VMs and nothing is stopped' {
        $p = New-Kept
        Set-DetailFailing 1
        $k = Invoke-Kept $p
        $k.R.Result | Should -Be 'ok'
        $script:Logins | Should -Be 2; $script:Sleeps | Should -Be 1
        $script:UagLaunchStop | Should -BeNullOrEmpty
        $k.Notes | Should -Match ([regex]::Escape("[note] the VMs of the name 'UAG5N' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC 1') could not be read in vCenter after the child (HTTP 503: GET https://vc.example.test:443/api/vcenter/vm/vm-60 failed.); the read is tried again, up to 6 times over about a minute"))
    }
    It 'a vCenter busy for most of a minute after the child: the sixth try reads the VMs, nothing is stopped and the rule stays open' {
        # Three tries within ten seconds wrote untouched failed and closed the per-folder rule for the run folder.
        $p = New-Kept
        Set-DetailFailing 5
        $k = Invoke-Kept $p
        $k.R.Result | Should -Be 'ok'
        $script:Logins | Should -Be 6; $script:Sleeps | Should -Be 5
        $script:SleepSeconds | Should -Be 60 -Because 'the window of the other waits of a cycle, about a minute'
        $script:UagLaunchStop | Should -BeNullOrEmpty
        (Get-St $p).steps.untouched.result | Should -Be 'ok'
        Get-UagNameRuleClosedReason -RunDir $p.Run | Should -BeNullOrEmpty
        ([regex]::Matches($k.Notes, 'the read is tried again')).Count | Should -Be 1 -Because 'one note, after the first failure'
    }
    It 'six failures: the VMs are not known to be there, so the step fails and the launches stop' {
        $p = New-Kept
        Set-DetailFailing 99
        $k = Invoke-Kept $p
        $k.R.Result | Should -Be 'failed'
        $script:Logins | Should -Be 6; $script:Sleeps | Should -Be 5
        $d = (Get-St $p).steps.untouched.detail
        $d | Should -Match "^the VMs of the name 'UAG5N' kept outside the folder the new VM went to \(the folder 'Prod/UAG' of datacenter 'DC 1'\) could not be read in vCenter after the child \(.*; 6 tries\): whether they are still there is not known, so no later launch and no later shutdown of this run takes place\. -Resume goes on with the rows not launched$"
        $script:UagLaunchStop | Should -Be $d
        Get-UagNameRuleClosedReason -RunDir $p.Run | Should -Match '^the step untouched of row UAG5 reads failed in this run folder'
    }
    It 'a login refused is never sent twice' {
        $p = New-Kept
        $script:RefuseLogin = $true
        $k = Invoke-Kept $p
        $k.R.Result | Should -Be 'failed'
        $script:Logins | Should -Be 1 -Because 'each failed login counts against the account'
        $script:Sleeps | Should -Be 0
        (Get-St $p).steps.untouched.detail | Should -Not -Match 'tries'
        $k.Notes | Should -Not -Match 'tried again'
    }
    It 'a login refused on a later try ends the tries' {
        $p = New-Kept
        Set-DetailFailing 99
        # The second login is refused: the first try failed on its read, the second is the last.
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) $script:Logins++; if ($script:Logins -ge 2) { throw 'HTTP 401: the vCenter login was refused' }; return 'tok-0117r' }
        $k = Invoke-Kept $p
        $k.R.Result | Should -Be 'failed'
        $script:Logins | Should -Be 2; $script:Sleeps | Should -Be 1
        (Get-St $p).steps.untouched.detail | Should -Match ([regex]::Escape('(HTTP 401: the vCenter login was refused; 2 tries)'))
    }
}

Describe 'A VM kept outside the folder which changed across the child counts as one gone' {
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the lookup and the guard record the power state of every VM of the name, and the state file keeps it' {
        Set-Vc117 -Vms @{ 'vm-9' = (Vm 'X' 'POWERED_OFF' 'group-v10'); 'vm-8' = (Vm 'X' 'POWERED_ON' 'group-v20') }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        $look.Errors | Should -BeNullOrEmpty
        $plan.NameSeen.states['vm-9'] | Should -Be 'POWERED_OFF'; $plan.NameSeen.states['vm-8'] | Should -Be 'POWERED_ON'
        $run = New-Run @($plan.Row) 'Deploy'
        Save-UagNameSeenRecord -RunDir $run -Plan $plan -By 'lookup'
        $rec = Get-UagNameSeenRecord -State (Get-UagState -RunDir $run -Name 'UAG5') -Plan $plan
        [string](Get-UagProp $rec.States 'vm-9') | Should -Be 'POWERED_OFF'; [string](Get-UagProp $rec.States 'vm-8') | Should -Be 'POWERED_ON'
        $g = Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-Ctx $run @{ InPlace = $false }) -State (Get-UagState -RunDir $run -Name 'UAG5')
        $g.Ok | Should -BeTrue
        $g.Seen.states['vm-9'] | Should -Be 'POWERED_OFF'
    }
    It 'a kept VM powered on, or renamed, since the launch: untouched failed and the launches stop' {
        Set-Vc117 -Vms @{ 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-77') @() @('vm-77') @{ 'vm-77' = 'POWERED_OFF' })
        $r = . { Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $r.Result | Should -Be 'failed'
        (Get-St $p).steps.untouched.detail | Should -Match ([regex]::Escape("did not stay as they were after the child: vm-77 changed (POWERED_OFF before the launch, POWERED_ON now). OVF Tool may replace a VM of the name outside its --vmFolder after all"))
        [bool]$script:UagLaunchStop | Should -BeTrue
        Reset-Flags
        Set-Vc117 -Vms @{ 'vm-77' = (Vm 'Other' 'POWERED_OFF' 'group-v10') }
        $q = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-77') @() @('vm-77') @{ 'vm-77' = 'POWERED_OFF' })
        $r2 = . { Test-UagKeptVms -Plan $q.Plan -Context (New-Ctx $q.Run) -State (Get-St $q) } 6>$null
        $r2.Result | Should -Be 'failed'
        (Get-St $q).steps.untouched.detail | Should -Match ([regex]::Escape("vm-77 changed (named 'Other' now)"))
    }
    It 'a record with no power states (written by an earlier version): the presence alone decides' {
        Set-Vc117 -Vms @{ 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $seen = SeenRec 'UAG5N' @('vm-77') @() @('vm-77'); $seen.Remove('states')
        $p = New-Past -NameSeen $seen
        $r = . { Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $r.Result | Should -Be 'ok'
    }
    It 'the identification keeps such a VM among the candidates, so the old VM is never powered on beside it' {
        # The kept vm-77 was off at the launch and runs now (OVF Tool replaced it and kept its id); the old VM vm-5 is off.
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $seen = [pscustomobject]@{ Ids = @('vm-77'); Replaceable = @(); Kept = @('vm-77'); States = @{ 'vm-77' = 'POWERED_OFF' } }
        $fd = Find 'UAG5N' @{ Seen = $seen }
        $fd.Vm.vm | Should -Be 'vm-77'; $fd.How | Should -Be 'changed'
        $same = Find 'UAG5N' @{ Seen = ([pscustomobject]@{ Ids = @('vm-77'); Replaceable = @(); Kept = @('vm-77'); States = @{ 'vm-77' = 'POWERED_ON' } }) }
        $same.Absent | Should -BeTrue -Because 'a kept VM as it was is left out, as before'
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-77') @() @('vm-77') @{ 'vm-77' = 'POWERED_OFF' })
        $fr = . { Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $fr.Ok | Should -BeTrue; $fr.ReplacementId | Should -Be 'vm-77'; $fr.ReplacementHow | Should -Be 'changed'
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null 3>$null
        @($script:Power) | Should -BeNullOrEmpty -Because 'two appliances never answer on one address'
        (Get-St $p).steps.restore.result | Should -Be 'skipped'
    }
}

Describe 'A replacement under the id of the old VM is the old VM replaced, never a second VM' {
    BeforeAll {
        # In place under the same name with -AllowOverwrite, the old VM vm-5 in the folder of its replacement; OVF Tool kept the id.
        function New-KeptId([string]$State = 'POWERED_ON') {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' $State 'group-v21') }
            $p = New-Past -VmName 'UAG5' -OldExtra @{ inTarget = 'yes'; folder = '' } -NameSeen (SeenRec 'UAG5' @('vm-5') @('vm-5') @() @{ 'vm-5' = 'POWERED_OFF' })
            $p.Plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-5') -Force
            return $p
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the check before the verification: ready, the old VM read as gone, one VM named once' {
        $p = New-KeptId
        $fr = . { Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run @{ AllowOverwrite = $true }) -State (Get-St $p) } 6>$null
        $fr.Ok | Should -BeTrue -Because 'the VM under the old id is the replacement: no second VM runs beside it'
        $fr.ReplacementId | Should -Be 'vm-5'; $fr.ReplacementHow | Should -Be 'replaced'; $fr.OldAfter | Should -Be 'gone'; $fr.OldState | Should -Be ''
    }
    It 'the restore: nothing is powered, and the text says the replacement carries the id' {
        $p = New-KeptId
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run @{ AllowOverwrite = $true }) -State (Get-St $p) } 6>$null 3>$null
        @($script:Power) | Should -BeNullOrEmpty
        $st = Get-St $p
        $st.steps.restore.result | Should -Be 'skipped'
        $st.steps.restore.detail | Should -Match ([regex]::Escape("the old VM 'UAG5' (vm-5) no longer exists as the rollback: ovftool --overwrite replaced it under the same name and kept its id, which the replacement carries now and the replacement 'UAG5' is POWERED_ON"))
    }
}

Describe 'A VM under the old id is the replacement only on evidence' {
    BeforeAll {
        # The row of the Describe above: the old VM vm-5 under its own name in the folder of its
        # replacement, replaceable (-AllowOverwrite), powered off right before the launch unless -Before says otherwise.
        function New-UnderOldId([string]$State = 'POWERED_ON', [string]$Before = 'POWERED_OFF', [bool]$Deployed = $true) {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' $State 'group-v21') }
            $p = New-Past -VmName 'UAG5' -Deployed $Deployed -OldExtra @{ inTarget = 'yes'; folder = '' } -NameSeen (SeenRec 'UAG5' @('vm-5') @('vm-5') @() @{ 'vm-5' = $Before })
            $p.Plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-5') -Force
            return $p
        }
        # The same row through the real lookup, shutdown and (-Guarded) guard: the record nameSeen is the one the
        # guard writes right before the launch, and the old VM is off as the shutdown step leaves it.
        function New-SameName([switch]$Guarded) {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v21') }
            $plan = New-NPlan 'UAG5' 'Prod/UAG' @{ VmName = 'UAG5' }
            (Invoke-Look @($plan) @{ InPlace = $true; AllowOverwrite = $true }).Errors | Should -BeNullOrEmpty
            $run = New-Run @($plan.Row)
            Save-UagNameSeenRecord -RunDir $run -Plan $plan
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub'
            $ctx = New-Ctx $run @{ AllowOverwrite = $true }
            $sd = . { Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $null } 6>$null 3>$null
            $sd.Ok | Should -BeTrue
            if ($Guarded) { $gd = . { Invoke-UagInPlaceLaunchGuard -Plan $plan -Context $ctx } 6>$null 3>$null; $gd.Ok | Should -BeTrue }
            $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
            $script:Power.Clear()
            return [pscustomobject]@{ Plan = $plan; Run = $run; Ctx = $ctx }
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the rule: powered on, told apart as replaced or by its record, and not seen running right before the launch' {
        $on = [pscustomobject]@{ vm = 'vm-5'; power_state = 'POWERED_ON' }; $off = [pscustomobject]@{ vm = 'vm-5'; power_state = 'POWERED_OFF' }
        $wasOff = [pscustomobject]@{ States = @{ 'vm-5' = 'POWERED_OFF' } }; $wasOn = [pscustomobject]@{ States = @{ 'vm-5' = 'POWERED_ON' } }
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'replaced' }) -OldId 'vm-5' -Seen $wasOff | Should -BeTrue
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'record' }) -OldId 'vm-5' -Seen $null | Should -BeTrue -Because 'a record with no power states: powered on alone decides'
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $off; How = 'replaced' }) -OldId 'vm-5' -Seen $wasOff | Should -BeFalse -Because 'the shutdown step left the old VM off, and it still is'
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = ([pscustomobject]@{ vm = 'vm-5'; power_state = 'SUSPENDED' }); How = 'replaced' }) -OldId 'vm-5' -Seen $wasOff | Should -BeFalse
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'replaced' }) -OldId 'vm-5' -Seen $wasOn | Should -BeFalse -Because 'no change to see'
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'only' }) -OldId 'vm-5' -Seen $null | Should -BeFalse
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'replaced' }) -OldId 'vm-9' -Seen $wasOff | Should -BeFalse
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $on; How = 'replaced' }) -OldId '' -Seen $wasOff | Should -BeFalse
        Test-UagReplacedUnderOldId -Found ([pscustomobject]@{ Vm = $null; How = '' }) -OldId 'vm-5' -Seen $wasOff | Should -BeFalse
    }
    It 'a child which fails with nothing changed: the old VM, still off under its own id, is powered on again' {
        $t = New-SameName -Guarded
        $seen = (Get-UagState -RunDir $t.Run -Name 'UAG5').nameSeen
        $seen.by | Should -Be 'guard'
        @($seen.replaceable) | Should -Be @('vm-5') -Because 'the untouched old VM reads as the VM OVF Tool was told to replace'
        $seen.states.'vm-5' | Should -Be 'POWERED_OFF'
        # The child fails at once (a wrong datastore): nothing in vCenter changed.
        $null = Write-UagState -RunDir $t.Run -Row $t.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'exit code 1: the datastore NoSuchDatastore was not found' -ErrorText 'stub'
        $rows = . { @(Invoke-UagInPlaceRestore -Plan $t.Plan -Context $t.Ctx -State (Get-UagState -RunDir $t.Run -Name 'UAG5')) } 6>$null 3>$null
        @($script:Power) | Should -Be @('start vm-5') -Because 'the appliance serves again while the cause is fixed, as through 0.11.6'
        $script:Vms['vm-5'].state | Should -Be 'POWERED_ON'
        $rows[-1].Result | Should -Be 'ok'
        $st = Get-UagState -RunDir $t.Run -Name 'UAG5'
        $st.steps.restore.detail | Should -Be "'UAG5' powered on again (the replacement is absent); -Resume shuts it down again and deploys"
        $st.leftoverVm.id | Should -Be '' -Because 'the old VM is never recorded as the VM a child left behind'
        $st.leftoverVm.powerState | Should -Be 'absent'
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
    }
    It 'the restore of a launch which never took place: the old VM is powered on again, and no VM under its id is a replacement' {
        $t = New-SameName
        $rows = . { @(Invoke-UagInPlaceRestore -Plan $t.Plan -Context $t.Ctx -State (Get-UagState -RunDir $t.Run -Name 'UAG5') -NotLaunched) } 6>$null 3>$null
        @($script:Power) | Should -Be @('start vm-5')
        $rows[-1].Result | Should -Be 'ok'
        $st = Get-UagState -RunDir $t.Run -Name 'UAG5'
        $st.steps.restore.detail | Should -Be "'UAG5' powered on again (nothing was launched); -Resume shuts it down again and deploys"
        $st.PSObject.Properties['leftoverVm'] | Should -BeNullOrEmpty
        # Past its guard, and powered on by hand meanwhile: with nothing launched it is still the old VM.
        $g = New-SameName -Guarded
        $script:Vms['vm-5'].state = 'POWERED_ON'
        $null = . { Invoke-UagInPlaceRestore -Plan $g.Plan -Context $g.Ctx -State (Get-UagState -RunDir $g.Run -Name 'UAG5') -NotLaunched } 6>$null 3>$null
        @($script:Power) | Should -BeNullOrEmpty
        $sg = Get-UagState -RunDir $g.Run -Name 'UAG5'
        $sg.steps.restore.result | Should -Be 'ok'
        $sg.steps.restore.detail | Should -Be "'UAG5' is powered on already (nothing was launched); -Resume shuts it down again and deploys"
    }
    It 'past a deploy step ok, a VM under the old id still off: the replacement reads as absent, the VM is named once and powered on again' {
        $p = New-UnderOldId 'POWERED_OFF'
        $ctx = New-Ctx $p.Run @{ AllowOverwrite = $true }
        $fr = . { Test-UagInPlaceFinishReady -Plan $p.Plan -Context $ctx -State (Get-St $p) } 6>$null
        $fr.Ok | Should -BeFalse; $fr.Lookup | Should -BeTrue; $fr.ReplacementOn | Should -BeFalse
        $fr.ReplacementId | Should -Be ''; $fr.ReplacementState | Should -Be 'absent'; $fr.ReplacementHow | Should -Be ''
        $fr.OldState | Should -Be 'POWERED_OFF'; $fr.OldAfter | Should -Be 'present'
        $fr.Detail | Should -Be "the replacement 'UAG5' is not in vCenter vc.example.test and the old VM 'UAG5' (vm-5) is POWERED_OFF: nothing of this row serves at $($p.Plan.VerifyTarget), so nothing is verified or imported there. The deploy step is set back: -Resume runs the shutdown and the child again"
        ([regex]::Matches($fr.Detail, 'vm-5')).Count | Should -Be 1 -Because 'no text names one VM twice'
        # Step 1c of the row on this answer: the deploy step set back, the VM read by its id and powered on again.
        $rows = . { @(Invoke-UagCycleRow -Plan $p.Plan -Context $ctx -Resuming $true -Stage 'Finish') } 6>$null 3>$null
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=failed', 'restore=ok')
        @($script:Power) | Should -Be @('start vm-5')
        (Get-St $p).steps.restore.detail | Should -Be "'UAG5' powered on again (the replacement is absent); -Resume shuts it down again and deploys"
    }
    It 'a VM under the old id which ran right before the launch as well: no change is seen, so it is the old VM, powered on already' {
        $p = New-UnderOldId 'POWERED_ON' -Before 'POWERED_ON' -Deployed $false
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'exit code 1' -ErrorText 'stub'
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run @{ AllowOverwrite = $true }) -State (Get-St $p) } 6>$null 3>$null
        @($script:Power) | Should -BeNullOrEmpty
        $st = Get-St $p
        $st.steps.restore.result | Should -Be 'ok'
        $st.steps.restore.detail | Should -Be "'UAG5' is powered on already (the replacement is absent); -Resume shuts it down again and deploys"
    }
}

Describe 'The launch source is compared on the vCenter and the datacenter of its target too' {
    BeforeAll {
        $script:Proc = 0
        function Invoke-UagChildProcess { param($FilePath, $ArgumentList, $WorkingDirectory) $script:Proc++; return 0 }
        function Edit-Ini($Plan, [string]$From, [string]$To) {
            $path = Get-UagPlanIniPath -Plan $Plan
            $text = [IO.File]::ReadAllText($path)
            $text.Contains($From) | Should -BeTrue
            [IO.File]::WriteAllText($path, $text.Replace($From, $To), [Text.UTF8Encoding]::new($false))
            return $path
        }
    }
    BeforeEach { Reset-Flags; $script:Proc = 0 }
    AfterEach { Reset-Flags }
    It 'another datacenter, or another vCenter, after the plan: nothing is launched, and no user name is printed' {
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $path = Edit-Ini $plan '/DC%201/' '/DC%202/'
        $err = $null
        try { $null = Get-UagLaunchSource -Plan $plan -Context @{ RunDir = $script:Work } } catch { $err = [string]$_.Exception.Message }
        $err | Should -Be "the INI the child would deploy from ($path) names another vCenter or datacenter in [General] target than the checks of this run judged (vCenter vc.example.test:443, datacenter 'DC 1'): it changed after the plan was made, so nothing is launched. Run the dry run again, or -Resume"
        $err | Should -Not -Match 'administrator'
        $other = New-NPlan 'UAG5N' 'Prod/UAG'
        $null = Edit-Ini $other '@vc.example.test/' '@vc2.example.test/'
        { Get-UagLaunchSource -Plan $other -Context @{ RunDir = $script:Work } } | Should -Throw '*names another vCenter or datacenter in*'
    }
    It 'the same datacenter written another way, or another cluster: the launch goes on' {
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $path = Edit-Ini $plan '/DC%201/host/Cluster%20B' '/DC%201/host/Cluster%20C'
        Get-UagLaunchSource -Plan $plan -Context @{ RunDir = $script:Work } | Should -Be $path
        $user = New-NPlan 'UAG5N' 'Prod/UAG'
        $path2 = Edit-Ini $user 'administrator%40vsphere.local@' 'operator%40vsphere.local@'
        Get-UagLaunchSource -Plan $user -Context @{ RunDir = $script:Work } | Should -Be $path2 -Because 'the folder OVF Tool lands in is the same'
    }
    It 'a cycle in place: the throw fails the deploy step, no child process starts and the old VM is powered on again' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
        $p = New-Past -Deployed $false
        $null = Edit-Ini $p.Plan '/DC%201/' '/DC%202/'
        $state = New-BlockState (New-Ctx $p.Run) $false
        $null = . { Invoke-UagCycleTopUp -State $state -Plan $p.Plan } 6>$null 3>$null
        $script:Proc | Should -Be 0
        $st = Get-St $p
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.deploy.detail | Should -Match '^could not start: the INI the child would deploy from .* names another vCenter or datacenter in \[General\] target'
        @($script:Power) | Should -Be @('stop vm-5', 'start vm-5')
        $st.steps.restore.result | Should -Be 'ok'
    }
}

Describe 'A resume of a run folder with a step untouched failed or skipped judges every name on the whole vCenter' {
    BeforeAll {
        # A run folder whose row UAGX holds the step untouched with -Result.
        function New-ClosedRun([string]$Result) {
            $row = New-Row @{ Name = 'UAGX'; Fqdn = 'uagx-adm.example.test' }
            $run = New-Run @($row) 'Deploy'
            $null = Write-UagState -RunDir $run -Row $row -Step 'untouched' -Result $Result -Detail 'stub'
            return $run
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the reason: none for a run folder with no such step, the row and the way out for failed and for skipped' {
        Get-UagNameRuleClosedReason -RunDir '' | Should -Be ''
        Get-UagNameRuleClosedReason -RunDir (New-ClosedRun 'ok') | Should -Be ''
        Get-UagNameRuleClosedReason -RunDir (New-ClosedRun 'failed') | Should -Be 'the step untouched of row UAGX reads failed in this run folder (a VM kept outside the folder of a new VM was gone, changed or not readable after a child), so the folder of a new VM decides nothing for the rest of this run'
        Get-UagNameRuleClosedReason -RunDir (New-ClosedRun 'skipped') | Should -Be 'the step untouched of row UAGX reads skipped in this run folder (the VMs kept outside the folder of its new VM were not read: its child was left running after its time, or still ran when a resume began), so the folder of a new VM decides nothing until they are read. A cycle reads them when it resumes this row alone (-Only UAGX, once its child has ended); a Deploy starts a new run for the rows left'
    }
    It 'main sets the rule on a resume, before the lookup' {
        $text = [IO.File]::ReadAllText($script:Script)
        $set = $text.IndexOf('if ($resuming) { $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $runDir }')
        $look = $text.IndexOf('$look = Invoke-UagVCenterLookup @lookArgs')
        $set | Should -BeGreaterThan 0
        $look | Should -BeGreaterThan $set
    }
    It 'the scope of a launch decision is a doubt while the rule is closed; the identification past a child keeps the folder' {
        Set-Vc117 -Vms @{}
        $plan = New-NPlan 'X' 'Prod/UAG'
        $script:UagNameRuleClosed = 'the reason'
        $s = Get-UagLaunchNameScope -Plan $plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache @{}
        $s.Known | Should -BeFalse; $s.Kind | Should -Be 'closed'; $s.Why | Should -Be 'the reason'
        (Get-UagPlanNameScope -Plan $plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache @{}).Known | Should -BeTrue
        $script:UagNameRuleClosed = ''
        (Get-UagLaunchNameScope -Plan $plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache @{}).Known | Should -BeTrue
    }
    It 'the dry run of such a resume: a VM of the name in another folder is the error of 0.11.6, the old VM''s name in another folder is refused, one line says why' {
        Set-Vc117 -Vms @{ 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v10'); 'vm-3' = (Vm 'Y' 'POWERED_OFF' 'group-v10') }
        $px = New-NPlan 'X' 'Prod/UAG' @{ Name = 'UAG7'; Fqdn = 'uag7-adm.example.test' }
        $py = New-NPlan 'Y' 'Prod/UAG' @{ Name = 'UAG8'; Fqdn = 'uag8-adm.example.test' }
        $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir (New-ClosedRun 'failed')
        $look = Invoke-Look @($px, $py)
        @($look.Errors).Count | Should -Be 2
        $look.Errors[0] | Should -Be "[$($px.Label)] a VM named 'X' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. Use a new name, or pass -AllowOverwrite."
        [bool]$px.NameRelaxed | Should -BeFalse; @($px.NameSeen.kept) | Should -BeNullOrEmpty
        @($look.Rows | ForEach-Object { [string]$_.NameFree }) | Should -Be @('no: vm-2 POWERED_OFF', 'no: vm-3 POWERED_OFF')
        $why = @($look.Lines | Where-Object { $_ -like 'Name free: the step untouched of row UAGX reads failed*' })
        $why.Count | Should -Be 1 -Because 'one line for the run, not one per row'
        $why[0] | Should -Match '; the name of each new VM is checked in the whole vCenter, as through 0\.11\.6$'
        @(Get-VcCalls '&folders=').Count | Should -Be 0 -Because 'the folder decides nothing'
        # The old VM outside the folder of its replacement: the rule of 0.11.6.
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
        $s29 = New-NPlan 'UAG5' 'Prod/UAG'
        $look2 = Invoke-Look @($s29) @{ InPlace = $true }
        (Flat $look2.Errors) | Should -Match ([regex]::Escape("-InPlace under the same VM name 'UAG5': after the export and the shutdown, ovftool --overwrite DELETES the old VM"))
        $look2.Rows[0].NameFree | Should -Be 'no: the old VM holds it'
        # The same rows with the rule open: the folder decides again.
        $script:UagNameRuleClosed = ''
        Set-Vc117 -Vms @{ 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $open = New-NPlan 'X' 'Prod/UAG' @{ Name = 'UAG7'; Fqdn = 'uag7-adm.example.test' }
        (Invoke-Look @($open)).Errors | Should -BeNullOrEmpty
        [bool]$open.NameRelaxed | Should -BeTrue
    }
    It 'the guard before a launch under the closed rule: a VM of the name anywhere stops the launch, with one try' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-2' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v10') }
        $p = New-Past -Deployed $false
        $script:UagNameRuleClosed = 'the reason'
        $g = Test-UagInPlaceLaunchGuard -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p)
        $g.Ok | Should -BeFalse
        $g.Detail | Should -Match "^not launched: a VM named 'UAG5N' exists in vCenter vc\.example\.test \(vm-2 POWERED_OFF\); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it\."
        $script:Sleeps | Should -Be 0 -Because 'a second try cannot lift this doubt'
    }
}

Describe 'What failed names a step untouched failed only while it has something to say' {
    BeforeAll {
        # A Deploy run folder with a manifest: -Steps is a list of (step, result, state).
        function New-DeployRun([object[]]$Steps) {
            $run = Join-Path $script:Work ('runw-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $row = New-Row @{}
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ([ordered]@{ mode = 'Deploy'; started = (Get-Date).ToString('o'); parameters = @{ IntoService = $false }; appliances = @(@{ name = 'UAG5' }) } | ConvertTo-Json -Depth 5))
            $null = Write-UagState -RunDir $run -Row $row -State 'pending' -Mode 'Deploy'
            foreach ($s in $Steps) {
                $a = @{ RunDir = $run; Row = $row; Step = [string]$s[0]; Result = [string]$s[1]; Detail = "detail of $($s[0])" }
                if ($s.Count -gt 2 -and $s[2]) { $a['State'] = [string]$s[2] }
                $null = Write-UagState @a
            }
            return $run
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'every row done in a later process: nothing is said and no resume is offered' {
        $run = New-DeployRun @(@('deploy', 'ok', 'deployed'), @('untouched', 'failed', ''), @('verify', 'ok', 'verified'))
        $st = @(Get-UagRunStandings -RunDir $run -Mode 'Deploy')
        @($st | ForEach-Object { "$($_.Name)=$($_.Standing)" }) | Should -Be @('UAG5=done')
        @(Get-UagWhatFailedLines -Standings $st -Mode 'Deploy' -RunDir $run -Width 100).Count | Should -Be 0 -Because 'the exit code of such a process is 0, and its records agree'
    }
    It 'every row done in the process which stopped its launches: the block, the exit code 1 of main, and nothing to resume' {
        $run = New-DeployRun @(@('deploy', 'ok', 'deployed'), @('untouched', 'failed', ''), @('verify', 'ok', 'verified'))
        $script:UagLaunchStop = 'detail of untouched'
        $f = Flat (@(Get-UagWhatFailedLines -Standings @(Get-UagRunStandings -RunDir $run -Mode 'Deploy') -Mode 'Deploy' -RunDir $run -Width 100) | ForEach-Object Text)
        $f | Should -Match ([regex]::Escape('UAG5: a VM kept outside the folder of its new VM is gone, changed or not readable after the child'))
        $f | Should -Match ([regex]::Escape('Every row of the run is done, so nothing is left to resume.'))
        $f | Should -Not -MatchExactly 'To resume \('
        $f | Should -Not -MatchExactly '-Resume'
    }
    It 'a row of the run not done: the block, with what the resume will judge' {
        $run = New-DeployRun @(@('deploy', 'ok', 'deployed'), @('untouched', 'failed', ''), @('verify', 'failed', 'failed'))
        $f = Flat (@(Get-UagWhatFailedLines -Standings @(Get-UagRunStandings -RunDir $run -Mode 'Deploy') -Mode 'Deploy' -RunDir $run -Width 100) | ForEach-Object Text)
        $f | Should -Match ([regex]::Escape('UAG5: failed at verify'))
        $f | Should -Match ([regex]::Escape('the resume judges every name of this run on the whole vCenter, as through 0.11.6, so a row whose name a VM in another folder holds is refused then until it gets a name no other VM of vCenter carries.'))
        $f | Should -Match 'To resume'
    }
    It 'a failed child with its step untouched failed after it: the deploy step is the one which failed' {
        $run = New-DeployRun @(@('deploy', 'failed', 'failed'), @('untouched', 'failed', ''))
        $st = @(Get-UagRunStandings -RunDir $run -Mode 'Deploy')
        $st[0].Standing | Should -Be 'failed'
        $st[0].Step | Should -Be 'deploy' -Because 'the check after the child says nothing about where the row stands'
        $st[0].Reason | Should -Be 'detail of deploy'
    }
}

Describe 'Name free is yes (N elsewhere) only when the name is free in the folder' {
    BeforeEach { Reset-Flags }
    It 'the old VM holding the name in the folder of its replacement, another VM of the name elsewhere: the cell of 0.11.6 stays' -TestCases @(
        @{ Case = 'no switch'; More = @{}; Cell = 'no: the old VM holds it' }
        @{ Case = '-AllowOverwrite'; More = @{ AllowOverwrite = $true }; Cell = 'no: the old VM holds it' }
        @{ Case = '-RenameOld'; More = @{ RenameOld = $true }; Cell = 'after the rename of the old VM' }
    ) {
        param($Case, $More, $Cell)
        # A resume: the old VM vm-5 by its recorded id in Prod/UAG, the folder of its replacement; vm-7 of the name in Lab.
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v21'); 'vm-7' = (Vm 'UAG5' 'POWERED_OFF' 'group-v10') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $a = @{ InPlace = $true; OldVm = @{ UAG5 = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = '' } }; OldVmDone = @('UAG5') }
        foreach ($k in $More.Keys) { $a[$k] = $More[$k] }
        $look = Invoke-Look @($plan) $a
        $look.Rows[0].NameFree | Should -Be $Cell -Because "ovftool --overwrite deletes the old VM, or the rename frees the name first ($Case)"
        @($look.Lines) | Should -Contain "[$($plan.Label)] vCenter holds the name 'UAG5' outside the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, as well, and none of these VMs is replaced: vm-7 (POWERED_OFF) in another folder of datacenter 'DC 1'"
        @($look.Lines | Where-Object { $_ -like "*'UAG5' is free in*" }) | Should -BeNullOrEmpty
    }
}

Describe 'The line of a name taken in the folder' {
    BeforeEach { Reset-Flags }
    It 'side by side, the old VM of the row in another folder: the refusal stands with no line saying the folder lists it' {
        Set-Vc117 -Vms @{ 'vm-9' = (Vm 'UAG5' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ SideBySide = $true }
        (Flat $look.Errors) | Should -Match 'It is the old VM of this row'
        @($look.Lines | Where-Object { $_ -like '*is taken in*' }) | Should -BeNullOrEmpty -Because 'vm-9 is not listed for the folder: it sits in Lab'
        (Flat $look.Lines) | Should -Not -Match 'do not count'
    }
    It 'side by side, one VM in the folder and the old VM of the row elsewhere: the line names the first and says the second counts' {
        Set-Vc117 -Vms @{ 'vm-3' = (Vm 'UAG5' 'POWERED_OFF' 'group-v21'); 'vm-9' = (Vm 'UAG5' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ SideBySide = $true }
        @($look.Errors).Count | Should -BeGreaterThan 0
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'UAG5' is taken in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, or in a folder below it: vCenter lists vm-3 POWERED_OFF for this folder. When the VM sits in a folder below, moving it beside this folder frees the name; side by side the old VM of a row counts wherever it sits (vm-9 POWERED_ON)"
    }
    It 'a Deploy: the advice to move the VM only where ovftool --overwrite is not let replace it' {
        Set-Vc117 -Vms @{ 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v21') }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'X' is taken in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, or in a folder below it: vCenter lists vm-2 POWERED_OFF for this folder. When the VM sits in a folder below, moving it beside this folder frees the name; VMs of the name in other folders do not count"
        $over = New-NPlan 'X' 'Prod/UAG'
        $look2 = Invoke-Look @($over) @{ AllowOverwrite = $true }
        @($look2.Lines) | Should -Contain "[$($over.Label)] 'X' is taken in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, or in a folder below it: vCenter lists vm-2 POWERED_OFF for this folder"
    }
    It 'one VM of the name in the folder and another elsewhere: the name is called taken, never free as well' -TestCases @(
        @{ More = @{}; Errors = 1; Tail = '. When the VM sits in a folder below, moving it beside this folder frees the name; VMs of the name in other folders do not count' }
        @{ More = @{ AllowOverwrite = $true }; Errors = 0; Tail = '' }
    ) {
        # The row had the two lines 'is taken in the folder' and 'is free in the folder'.
        Set-Vc117 -Vms @{ 'vm-8' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21'); 'vm-7' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $look = Invoke-Look @($plan) $More
        @($look.Errors).Count | Should -Be $Errors
        $look.Rows[0].NameFree | Should -Be 'no: vm-8 POWERED_OFF'
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'UAG5N' is taken in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, or in a folder below it: vCenter lists vm-8 POWERED_OFF for this folder$Tail"
        @($look.Lines) | Should -Contain "[$($plan.Label)] vCenter holds the name 'UAG5N' outside the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, as well, and none of these VMs is replaced: vm-7 (POWERED_ON) in another folder of datacenter 'DC 1'"
        @($look.Lines | Where-Object { $_ -like "*'UAG5N' is free in*" }) | Should -BeNullOrEmpty
        @($plan.NameSeen.kept) | Should -Be @('vm-7') -Because 'the VM elsewhere is kept, whatever the line says'
    }
    It 'a name free in the folder keeps its line: is free in, with the VMs elsewhere' {
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Errors) | Should -BeNullOrEmpty
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'UAG5N' is free in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: vm-7 (POWERED_ON) in another folder of datacenter 'DC 1'"
        @($look.Lines | Where-Object { $_ -like '*as well, and none of these VMs is replaced*' }) | Should -BeNullOrEmpty
    }
}

Describe 'The line of the check after a child stands under the verdict of its row' {
    BeforeAll {
        function Save-UagChildLaunchRecord { param($RunDir, $Plan, [switch]$New, $ProcessId, $LaunchIni) }
        function Receive-UagChildJob { param($Job, [hashtable]$Context) return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 } }
        function Invoke-UagDeployChild { param($Plan, [hashtable]$Context, [string]$Dir) return [pscustomobject]@{ Plan = $Plan; Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 } }
        function Index-Of([string[]]$Lines, [string]$Pattern) { for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match $Pattern) { return $i } }; return -1 }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the collect of a child in a window' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60') @{ 'vm-60' = 'POWERED_ON' }) -Deployed $false
        $state = New-BlockState (New-Ctx $p.Run)
        $state.Running.Add((New-Job $p.Plan $true))
        $out = @(. { Invoke-UagChildCollect -State $state } 6>&1 3>&1 | ForEach-Object { "$_" })
        $v = Index-Of $out '\[OvfDeployed\] UAG5N'; $u = Index-Of $out 'kept outside the folder the new VM went to'
        $v | Should -BeGreaterOrEqual 0; $u | Should -BeGreaterThan $v
    }
    It 'the child of the console path' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -Deployed $false
        $state = New-BlockState (New-Ctx $p.Run) $false
        $out = @(. { Invoke-UagCycleTopUp -State $state -Plan $p.Plan } 6>&1 3>&1 | ForEach-Object { "$_" })
        $v = Index-Of $out '\[OvfDeployed\] UAG5N'; $u = Index-Of $out 'kept outside the folder the new VM went to'
        $v | Should -BeGreaterOrEqual 0; $u | Should -BeGreaterThan $v
        (Get-St $p).nameSeen.by | Should -Be 'guard'
    }
}

Describe 'The texts of an old VM gone' {
    BeforeEach { Reset-Flags }
    It 'the checklist of two VMs of one name with the old VM gone after the child names neither -AllowOverwrite nor a deletion by this run' {
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $old = [pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; inTarget = 'no'; folder = "the folder 'Prod/UAG/Old' of datacenter 'DC 1'"; afterChild = 'gone' }
        $l = @(Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'uag5-adm.example.test' -InPlace -OldVmName 'UAG5' -OldVm $old)
        $l[1] | Should -Be '  1. The old VM had the same name and sat outside the folder of its replacement, and it is no longer in vCenter after the child (the step untouched of this row says more): OVF Tool may replace a VM of the name outside its --vmFolder after all, or it was removed by hand. The rollback is the export below deployed with the previous OVA.'
        $l[3] | Should -Be '  3. Nothing to delete: the old VM is gone; the tasks and events of vCenter name who removed it. This script never deletes a VM.'
        (Flat $l) | Should -Not -Match '-AllowOverwrite'
        # In the folder of its replacement, gone: the one case of -AllowOverwrite, as through 0.11.6.
        $in = [pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; inTarget = 'yes'; afterChild = 'gone' }
        @(Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'uag5-adm.example.test' -InPlace -OldVmName 'UAG5' -OldVm $in)[1] | Should -Match 'deleted by ovftool --overwrite after the export and the shutdown \(-AllowOverwrite\)'
    }
    It 'the restore of a row whose old VM this run renamed (-RenameOld): ovftool --overwrite could not have deleted it' {
        # The old VM carried 'UAG5-old' at the launch; the replacement took 'UAG5'. The old VM is gone.
        Set-Vc117 -Vms @{}
        $p = New-Past -VmName 'UAG5' -OldExtra @{ renamedTo = 'UAG5-old'; inTarget = '' }
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null 3>$null
        $d = (Get-St $p).steps.restore.detail
        $d | Should -Match ([regex]::Escape('is no longer in vCenter (nothing of this run deletes a VM there; the tasks and events of vCenter name who removed it)'))
        $d | Should -Not -Match 'deleted by ovftool'
    }
}

Describe 'The reading the per-folder rule rests on is named as not yet proven in the lab' {
    BeforeEach { Reset-Flags }
    It 'the never list of a cycle with -AllowOverwrite, and the stop it promises for a run the rule let through' {
        $n = @((Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -Overwrite $true -Relaxed $true).Never)
        $n[0] | Should -Be 'a VM deleted, but for each VM the pre-flight above names as replaced by ovftool --overwrite (a VM of the name in another VM folder is left alone: read from the stock script and the OVF Tool options, not yet proven in the lab)'
        $n | Should -Contain 'a further launch or shutdown once a VM of the name kept outside the folder of a new VM is found gone, changed or not readable after a child'
    }
    It 'a new VM at the top level of its datacenter (an INI naming no folder): the note, and the line under the table with the tag' {
        Set-Vc117 -Vms @{ 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v21') }
        $plan = New-NPlan 'X'
        $look = Invoke-Look @($plan)
        $look.Errors | Should -BeNullOrEmpty
        $look.Rows[0].NameFree | Should -Be 'yes (1 elsewhere)'
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'X' is free in the top level of datacenter 'DC 1', the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: vm-2 (POWERED_OFF) in another folder of datacenter 'DC 1'"
        $out = Flat (@(. { Write-UagVCenterLookupReport -Look $look -Width 100 } 6>&1 | ForEach-Object { "$_" }))
        $out | Should -Match ([regex]::Escape('(N elsewhere): VMs of the name in other folders, named below, none of them replaced (OVF Tool replaces a VM of the name in the folder of the new VM only, the top level of the datacenter for an INI naming no folder: read from the stock script and the OVF Tool options, not yet proven in the lab; the check after each child reads these VMs by their ids).'))
    }
    It 'the old VM''s name in another folder: the line of the dry run carries the tag' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ InPlace = $true }
        $look.Errors | Should -BeNullOrEmpty
        (Flat $look.Lines) | Should -Match ([regex]::Escape('so it is neither renamed nor deleted (OVF Tool replaces a VM of the name in the folder of the new VM only: not yet proven in the lab): it stays powered off as the rollback under its own name.'))
    }
    It 'the help: the rows of -NoVCenterCheck and -AllowOverwrite, the stops of a dry run and the top level, every line 78 characters or fewer' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $f = Flat $h.Lines
        $f | Should -Match ([regex]::Escape("Deploy then replaces a same-named VM without a question (uagdeploy's --overwrite)"))
        $f | Should -Not -Match ([regex]::Escape('a VM of the name in another folder is never replaced'))
        $f | Should -Match ([regex]::Escape('a VM of the name in another folder needs no switch: OVF Tool leaves it alone, read from the stock script and the OVF Tool options, not yet proven in the lab'))
        $f | Should -Match ([regex]::Escape('a VM of the name in another folder is left alone and named in a note, read from the stock script and the OVF Tool options and not yet proven in the lab'))
        $f | Should -Match ([regex]::Escape('replacement goes to (the top level of the datacenter for an INI naming no folder)'))
        $f | Should -Match ([regex]::Escape('one gone, changed or not readable stops every later launch and shutdown of the run, the exit code is 1, and a resume of the run judges every name on the whole vCenter'))
    }
}

Describe 'Side by side: a VM the run kept outside the folder is never the VM an earlier attempt left' {
    # The launch is on record, as a real failed child leaves it (the child record is written before every launch): the
    # dry run let the row through on the per-folder ground and kept vm-72 (in Lab); the child ran and failed; the check
    # after it closed the rule. The resume judges the name on the whole vCenter, where vm-72 is the one VM of the name.
    # Before the fix the earlier-attempt rule took it for the VM the child left (a warning, vm-72 on OverwriteVmIds),
    # running or powered off.
    BeforeAll {
        function Set-B([string]$State72, [hashtable]$More = @{}) {
            $vms = @{ 'vm-9' = (Vm 'UAGB' 'POWERED_ON' 'group-v20'); 'vm-72' = (Vm 'UAGBNEW' $State72 'group-v10') }
            foreach ($k in $More.Keys) { $vms[$k] = $More[$k] }
            Set-Vc117 -Vms $vms
            return (New-NPlan 'UAGBNEW' 'Prod/UAG' @{ Name = 'UAGB'; Fqdn = 'uagb-adm.example.test' })
        }
        # The run folder after the first process: the record nameSeen of its lookup, the launch, the deploy step failed,
        # and the step untouched with -Untouched.
        function New-FailedRun($Plan, [string]$Untouched) {
            $run = New-Run @($Plan.Row)
            Save-UagNameSeenRecord -RunDir $run -Plan $Plan
            $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAGBNEW' } }
            $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool failed' -ErrorText 'ovftool failed'
            $null = Write-UagState -RunDir $run -Row $Plan.Row -Step 'untouched' -Result $Untouched -Detail 'stub'
            return $run
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the resume under the closed rule refuses the kept VM, running or powered off, -AllowOverwrite or not' {
        $plan = Set-B 'POWERED_ON'
        $first = Invoke-Look @($plan) @{ SideBySide = $true }
        $first.Errors | Should -BeNullOrEmpty
        [bool]$plan.NameRelaxed | Should -BeTrue
        @($plan.NameSeen.kept) | Should -Be @('vm-72')
        $run = New-FailedRun $plan 'failed'
        $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $run
        $script:UagNameRuleClosed | Should -Not -BeNullOrEmpty
        # Running: the refusal of a running VM side by side, whatever the switches; never the warning of the earlier
        # attempt.
        foreach ($ao in $false, $true) {
            $p2 = Set-B 'POWERED_ON'
            $look = Invoke-Look @($p2) @{ SideBySide = $true; RunDir = $run; Redeploy = @{ UAGB = '' }; AllowOverwrite = $ao }
            @($look.Errors).Count | Should -Be 1
            $look.Errors[0] | Should -Match ([regex]::Escape('so no switch lets OVF Tool replace a VM which is not powered off: this one may be one of them'))
            @($look.Warnings | Where-Object { $_ -match 'earlier attempt' }).Count | Should -Be 0
            @($p2.OverwriteVmIds).Count | Should -Be 0
            [string]$p2.EarlierVmId | Should -Be ''
        }
        # Powered off: the refusal of a VM the run kept, with -AllowOverwrite too.
        $want = "a VM named 'UAGBNEW' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. This run kept it for this row (vm-72): a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, so no switch lets OVF Tool replace it, -AllowOverwrite included. Rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI; not on this resume, since the run launched the replacement of this row as 'UAGBNEW' already: another name needs a new run)."
        foreach ($ao in $false, $true) {
            $p3 = Set-B 'POWERED_OFF'
            $look3 = Invoke-Look @($p3) @{ SideBySide = $true; RunDir = $run; Redeploy = @{ UAGB = '' }; AllowOverwrite = $ao }
            @($look3.Errors) | Should -Be @("[$($p3.Label)] $want")
            @($look3.Warnings | Where-Object { $_ -match 'AllowOverwrite given' }).Count | Should -Be 0
            @($p3.OverwriteVmIds).Count | Should -Be 0
        }
    }
    It 'a VM the child left in the folder is still the VM of the earlier attempt, beside the kept VM' {
        $plan = Set-B 'POWERED_ON'
        $null = Invoke-Look @($plan) @{ SideBySide = $true }
        $run = New-FailedRun $plan 'ok'
        $p2 = Set-B 'POWERED_ON' @{ 'vm-80' = (Vm 'UAGBNEW' 'POWERED_OFF' 'group-v21') }
        $look = Invoke-Look @($p2) @{ SideBySide = $true; RunDir = $run; Redeploy = @{ UAGB = '' } }
        $look.Errors | Should -BeNullOrEmpty
        @($look.Warnings | Where-Object { $_ -match 'it is the VM left by the earlier attempt of this run' }).Count | Should -Be 1
        @($p2.OverwriteVmIds) | Should -Be @('vm-80') -Because 'vm-80 was not under the name before the launch; vm-72 stays kept'
        [string]$p2.EarlierVmId | Should -Be 'vm-80'
        @($p2.NameSeen.kept) | Should -Be @('vm-72')
    }
}

Describe 'In place: a kept VM changed across a failed child is never recorded as the VM left behind' {
    # The launch is on record: the kept vm-77 (running, in Lab) is powered off by the child (--powerOffTarget reaching
    # outside its folder, the case the check after a child exists for), and the child fails. Before the fix the restore
    # recorded vm-77 as leftoverVm.id, and the next resume let OVF Tool replace it as the VM of the earlier attempt
    # (OverwriteVmIds vm-77, the guard confirming it).
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the restore names it in doubt with no id, and the resume refuses it with the record and without it' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -VmName 'UAG5N' -NameSeen (SeenRec 'UAG5N' @('vm-77') @() @('vm-77') @{ 'vm-77' = 'POWERED_ON' }) -Deployed $false
        $ctx = New-Ctx $p.Run
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
        $script:Vms['vm-77'].state = 'POWERED_OFF'
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool: the datastore was not found' -ErrorText 'ovftool failed'
        $kr = . { Test-UagKeptVms -Plan $p.Plan -Context $ctx -State (Get-St $p) } 6>$null 3>$null
        $kr.Result | Should -Be 'failed'
        [bool]$script:UagLaunchStop | Should -BeTrue
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context $ctx -State (Get-St $p) } 6>$null 3>$null
        $st = Get-St $p
        $st.leftoverVm.id | Should -Be '' -Because 'vm-77 was under the name before the launch'
        @($st.leftoverVm.doubt) | Should -Be @('vm-77')
        @($script:Power) | Should -Be @('start vm-5') -Because 'the VM of the name is powered off, so the old VM serves again'
        # The next process: -Resume as summary.txt prints it.
        $script:UagLaunchStop = $null
        $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $p.Run
        $want = "a VM named 'UAG5N' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. This run kept it for this row (vm-77): a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, so no switch lets OVF Tool replace it, -AllowOverwrite included. Rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI; not on this resume, since the run launched the replacement of this row as 'UAG5N' already: another name needs a new run)."
        $plan2 = Get-UagDeployPlan -Row $p.Plan.Row -IniPath (Get-UagPlanIniPath -Plan $p.Plan) -DeployDir $script:Pkg -PackageRelease '26.09'
        $look = Invoke-Look @($plan2) @{ InPlace = $true; RunDir = $p.Run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        @($look.Errors) | Should -Be @("[$($plan2.Label)] $want")
        @($look.Warnings | Where-Object { $_ -match 'earlier attempt' }).Count | Should -Be 0
        @($plan2.OverwriteVmIds).Count | Should -Be 0
        (Test-UagInPlaceLaunchGuard -Plan $plan2 -Context (New-Ctx $p.Run) -State (Get-St $p)).Ok | Should -BeFalse
        # A run folder whose restore recorded vm-77 by its id (written before the fix): the record nameSeen still refuses it.
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -Extra @{ leftoverVm = @{ id = 'vm-77'; name = 'UAG5N'; powerState = 'POWERED_OFF'; at = (Get-Date).ToString('o') } }
        $plan3 = Get-UagDeployPlan -Row $p.Plan.Row -IniPath (Get-UagPlanIniPath -Plan $p.Plan) -DeployDir $script:Pkg -PackageRelease '26.09'
        $look3 = Invoke-Look @($plan3) @{ InPlace = $true; RunDir = $p.Run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        @($look3.Errors) | Should -Be @("[$($plan3.Label)] $want")
        @($plan3.OverwriteVmIds).Count | Should -Be 0
    }
    It 'a VM the child left in the folder is still recorded by its id' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10'); 'vm-80' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21') }
        $p = New-Past -VmName 'UAG5N' -NameSeen (SeenRec 'UAG5N' @('vm-77') @() @('vm-77') @{ 'vm-77' = 'POWERED_ON' }) -Deployed $false
        $null = Write-UagState -RunDir $p.Run -Row $p.Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool failed' -ErrorText 'ovftool failed' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null 3>$null
        (Get-St $p).leftoverVm.id | Should -Be 'vm-80'
        $plan2 = Get-UagDeployPlan -Row $p.Plan.Row -IniPath (Get-UagPlanIniPath -Plan $p.Plan) -DeployDir $script:Pkg -PackageRelease '26.09'
        $look = Invoke-Look @($plan2) @{ InPlace = $true; RunDir = $p.Run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        $look.Errors | Should -BeNullOrEmpty
        @($plan2.OverwriteVmIds) | Should -Be @('vm-80')
    }
}

Describe 'A VM the run kept for a row is never replaceable on its run folder, with or without a switch' {
    # A run with -AllowOverwrite: the dry run keeps a running VM of the new name in another folder (Lab); the child
    # powers it off (OVF Tool reaching outside its --vmFolder); the check after the child fails and closes the
    # per-folder rule. Before the fix a plain -Resume restored -AllowOverwrite, judged the name on the whole vCenter and
    # put the kept VM, now powered off, on OverwriteVmIds; the guard passed it, and main rewrote the record nameSeen,
    # losing the earlier kept list.
    BeforeAll {
        function Get-KeptText([string]$Id, [string]$Launched) {
            return ("This run kept it for this row ($Id): a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, " +
                    "so no switch lets OVF Tool replace it, -AllowOverwrite included. Rename or remove it in vCenter, or give the replacement another name " +
                    "(the NewName column, or name= of its INI; not on this resume, since the run launched the replacement of this row as '$Launched' already: another name needs a new run)")
        }
        # The first process: the lookup keeps -Kept in Lab, the record, the launch, the child changes the kept VM and
        # fails, the check after it fails. Returns the run folder.
        function Invoke-FirstProcess($Plan, [string]$Kept, [hashtable]$Look, [hashtable]$Ctx, [scriptblock]$Before = {}) {
            $first = Invoke-Look @($Plan) $Look
            $first.Errors | Should -BeNullOrEmpty
            @($Plan.NameSeen.kept) | Should -Be @($Kept)
            @($Plan.OverwriteVmIds).Count | Should -Be 0
            $run = New-Run @($Plan.Row) $(if ($Look.ContainsKey('InPlace') -or $Look.ContainsKey('SideBySide')) { 'Cycle' } else { 'Deploy' })
            & $Before $run
            Save-UagNameSeenRecord -RunDir $run -Plan $Plan
            $c = New-Ctx $run $Ctx
            $null = Write-UagState -RunDir $run -Row $Plan.Row -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 1; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = [string]$Plan.VmName } }
            $script:Vms[$Kept].state = 'POWERED_OFF'
            $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool failed' -ErrorText 'ovftool failed'
            $kr = . { Test-UagKeptVms -Plan $Plan -Context $c -State (Get-UagState -RunDir $run -Name ([string]$Plan.Name)) } 6>$null 3>$null
            $kr.Result | Should -Be 'failed'
            $script:UagLaunchStop = $null
            $script:UagNameRuleClosed = Get-UagNameRuleClosedReason -RunDir $run
            $script:UagNameRuleClosed | Should -Not -BeNullOrEmpty
            return $run
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'side by side: the resume with -AllowOverwrite refuses the kept VM, and the record rewritten by main keeps it for the guard' {
        Set-Vc117 -Vms @{ 'vm-9' = (Vm 'UAGB' 'POWERED_ON' 'group-v20'); 'vm-72' = (Vm 'UAGBNEW' 'POWERED_ON' 'group-v10') }
        $row = @{ Name = 'UAGB'; Fqdn = 'uagb-adm.example.test' }
        $plan = New-NPlan 'UAGBNEW' 'Prod/UAG' $row
        $run = Invoke-FirstProcess $plan 'vm-72' @{ SideBySide = $true; AllowOverwrite = $true } @{ InPlace = $false; AllowOverwrite = $true }
        $plan2 = New-NPlan 'UAGBNEW' 'Prod/UAG' $row
        $look = Invoke-Look @($plan2) @{ SideBySide = $true; AllowOverwrite = $true; RunDir = $run; Redeploy = @{ UAGB = '' } }
        @($look.Errors) | Should -Be @("[$($plan2.Label)] a VM named 'UAGBNEW' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. $(Get-KeptText 'vm-72' 'UAGBNEW').")
        @($look.Warnings | Where-Object { $_ -match 'AllowOverwrite given' }).Count | Should -Be 0
        @($plan2.OverwriteVmIds).Count | Should -Be 0
        @($plan2.NameSeen.keptBefore) | Should -Be @('vm-72')
        # Main rewrites the record at apply: the earlier kept id stays, as keptBefore.
        Save-UagNameSeenRecord -RunDir $run -Plan $plan2
        $rec = Get-UagNameSeenRecord -State (Get-UagState -RunDir $run -Name 'UAGB') -Plan $plan2
        @($rec.Kept).Count | Should -Be 0
        @($rec.KeptBefore) | Should -Be @('vm-72')
        @($rec.EverKept) | Should -Be @('vm-72')
        $g = Test-UagInPlaceLaunchGuard -Plan $plan2 -Context (New-Ctx $run @{ InPlace = $false; AllowOverwrite = $true }) -State (Get-UagState -RunDir $run -Name 'UAGB')
        $g.Ok | Should -BeFalse
        $g.Detail | Should -Be "not launched: a VM named 'UAGBNEW' exists in vCenter vc.example.test (vm-72 POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $(Get-KeptText 'vm-72' 'UAGBNEW')"
    }
    It 'in place: the resume with -AllowOverwrite refuses the kept VM; the guard and the early stop refuse it too' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-77' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $old = { param($r) $null = Write-UagState -RunDir $r -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } } }
        $run = Invoke-FirstProcess $plan 'vm-77' @{ InPlace = $true; AllowOverwrite = $true } @{ AllowOverwrite = $true } $old
        $plan2 = New-NPlan 'UAG5N' 'Prod/UAG'
        $look = Invoke-Look @($plan2) @{ InPlace = $true; AllowOverwrite = $true; RunDir = $run; Redeploy = @{ UAG5 = 'vm-5' }; OldVmDone = @('UAG5') }
        @($look.Errors) | Should -Be @("[$($plan2.Label)] a VM named 'UAG5N' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. $(Get-KeptText 'vm-77' 'UAG5N').")
        @($plan2.OverwriteVmIds).Count | Should -Be 0
        Save-UagNameSeenRecord -RunDir $run -Plan $plan2
        $ctx = New-Ctx $run @{ AllowOverwrite = $true }
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $g = Test-UagInPlaceLaunchGuard -Plan $plan2 -Context $ctx -State $st
        $g.Ok | Should -BeFalse
        $g.Detail | Should -Match ([regex]::Escape("(vm-77 POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $(Get-KeptText 'vm-77' 'UAG5N')"))
        $d = Get-UagEarlyGuardStop -Plan $plan2 -Context $ctx -Vc @{ VcHost = 'vc.example.test'; Port = 443; Token = 't' } -OldVmId 'vm-5' -State $st
        $d | Should -Match ([regex]::Escape("$(Get-KeptText 'vm-77' 'UAG5N'). Seen before the shutdown of the old appliance"))
    }
    It 'Deploy: the resume with -AllowOverwrite refuses the kept VM, and the guard of a Deploy keeps it' {
        Set-Vc117 -Vms @{ 'vm-72' = (Vm 'UAGDNEW' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAGDNEW' 'Prod/UAG' @{ Name = 'UAGD'; Fqdn = 'uagd-adm.example.test' }
        $run = Invoke-FirstProcess $plan 'vm-72' @{ AllowOverwrite = $true } @{ AllowOverwrite = $true }
        $plan2 = New-NPlan 'UAGDNEW' 'Prod/UAG' @{ Name = 'UAGD'; Fqdn = 'uagd-adm.example.test' }
        $look = Invoke-Look @($plan2) @{ AllowOverwrite = $true; RunDir = $run; Redeploy = @{ UAGD = '' } }
        @($look.Errors) | Should -Be @("[$($plan2.Label)] a VM named 'UAGDNEW' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. $(Get-KeptText 'vm-72' 'UAGDNEW').")
        @($plan2.OverwriteVmIds).Count | Should -Be 0
        $c = New-Ctx $run @{ AllowOverwrite = $true }; $c.Remove('InPlace')
        $g = Test-UagInPlaceLaunchGuard -Plan $plan2 -Context $c -State (Get-UagState -RunDir $run -Name 'UAGD') -DeployRule
        $g.Ok | Should -BeFalse
        $g.Detail | Should -Match ([regex]::Escape((Get-KeptText 'vm-72' 'UAGDNEW')))
    }
    It 'the record carries the kept ids of every earlier record on the same vCenter, and never those of another vCenter' {
        Set-Vc117 -Vms @{ 'vm-72' = (Vm 'UAGDNEW' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAGDNEW' 'Prod/UAG' @{ Name = 'UAGD'; Fqdn = 'uagd-adm.example.test' }
        $run = New-Run @($plan.Row) 'Deploy'
        Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAGDNEW' @('vm-72') @() @('vm-72'))
        Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAGDNEW' @('vm-73') @() @('vm-73'))
        Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAGDNEW' @() @() @())
        $rec = Get-UagNameSeenRecord -State (Get-UagState -RunDir $run -Name 'UAGD') -Plan $plan
        @($rec.KeptBefore) | Should -Be @('vm-73', 'vm-72')
        @($rec.EverKept) | Should -Be @('vm-73', 'vm-72')
        $other = SeenRec 'UAGDNEW' @() @() @(); $other.vcenter = 'vc2.example.test:443'
        Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen $other
        @((Get-UagState -RunDir $run -Name 'UAGD').nameSeen.keptBefore).Count | Should -Be 0
    }
}

Describe 'One VM of the new name outside the folder is never the VM of the deployment' {
    # In place, a child which created nothing; meanwhile a VM of the new name appears in Lab, outside the folder the new
    # VM goes to. Before the fix Find-UagDeployedVm took the single candidate as How 'new' without asking the folder:
    # the restore recorded it as leftoverVm.id (and, powered on, left the old appliance off: 'both VMs exist'), and a
    # resume in doubt let OVF Tool replace it.
    BeforeAll {
        # The first process: the dry run, the record, the shutdown of the old VM, the launch, a VM of the name
        # appearing in Lab (-Xs its power state), the failed child, the restore (-FailFolder: the folder VM list fails).
        function Invoke-D2First([string]$Xs, [switch]$FailFolder) {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $look = Invoke-Look @($plan) @{ InPlace = $true }
            $look.Errors | Should -BeNullOrEmpty
            $run = New-Run @($plan.Row)
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }
            Save-UagNameSeenRecord -RunDir $run -Plan $plan
            $script:Vms['vm-5'].state = 'POWERED_OFF'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 1; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
            $script:Vms['vm-88'] = (Vm 'UAG5N' $Xs 'group-v10')
            if ($FailFolder) { Set-Vc117 -Vms $script:Vms -FailFolderVm }
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool: the datastore was not found' -ErrorText 'ovftool failed'
            $null = . { Invoke-UagInPlaceRestore -Plan $plan -Context (New-Ctx $run) -State (Get-UagState -RunDir $run -Name 'UAG5') } 6>$null 3>$null
            return [pscustomobject]@{ Plan = $plan; Run = $run; State = (Get-UagState -RunDir $run -Name 'UAG5') }
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    # Powered on, the VM in Lab is a doubt (its own Describe below).
    foreach ($x0 in @('POWERED_OFF')) {
    It "the restore takes the replacement for absent and powers the old VM on again, the VM in Lab $x0" -ForEach @(@{ Xs = $x0 }) {
        $f = Invoke-D2First $Xs
        $f.State.steps.restore.result | Should -Be 'ok'
        $f.State.steps.restore.detail | Should -Be "'UAG5' powered on again (the replacement is absent); -Resume shuts it down again and deploys"
        $f.State.leftoverVm.id | Should -Be ''
        $f.State.leftoverVm.powerState | Should -Be 'absent'
        $f.State.leftoverVm.PSObject.Properties['doubt'] | Should -BeNullOrEmpty
        @($script:Power) | Should -Be @('start vm-5')
        # The resume: the folder known, the folder VM list failing, the rule closed. The VM in Lab is never replaced.
        foreach ($mode in 'known', 'folder list fails', 'rule closed') {
            $script:UagNameRuleClosed = ''
            if ($mode -eq 'folder list fails') { Set-Vc117 -Vms $script:Vms -FailFolderVm } else { Set-Vc117 -Vms $script:Vms }
            if ($mode -eq 'rule closed') { $script:UagNameRuleClosed = 'the step untouched of row UAGX reads failed in this run folder (test)' }
            $script:Vms['vm-5'].state = 'POWERED_ON'
            $p2 = Get-UagDeployPlan -Row $f.Plan.Row -IniPath (Get-UagPlanIniPath -Plan $f.Plan) -DeployDir $script:Pkg -PackageRelease '26.09'
            $look = Invoke-Look @($p2) @{ InPlace = $true; RunDir = $f.Run; Redeploy = @{ UAG5 = 'vm-5' } }
            @($p2.OverwriteVmIds).Count | Should -Be 0 -Because $mode
            [string]$p2.EarlierVmId | Should -Be '' -Because $mode
            @($look.Warnings | Where-Object { $_ -match 'earlier attempt' }).Count | Should -Be 0 -Because $mode
            if ($mode -eq 'known') {
                $look.Errors | Should -BeNullOrEmpty
                $script:Vms['vm-5'].state = 'POWERED_OFF'
                $g = Test-UagInPlaceLaunchGuard -Plan $p2 -Context (New-Ctx $f.Run) -State (Get-UagState -RunDir $f.Run -Name 'UAG5')
                $g.Ok | Should -BeTrue
                @($g.Lines) | Should -Be @("the name 'UAG5N' is free in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to; the VMs of the name elsewhere stay as they are: vm-88 $Xs")
            } else {
                @($look.Errors).Count | Should -Be 1 -Because $mode
            }
        }
    }
    }
    foreach ($c0 in @(@{ Xs = 'POWERED_OFF'; Result = 'ok'; Power = @('start vm-5') }, @{ Xs = 'POWERED_ON'; Result = 'skipped'; Power = @() })) {
    It "the folder VM list fails at the restore: the VM in Lab stays a doubt with no id, $($c0.Xs)" -ForEach @($c0) {
        $f = Invoke-D2First $Xs -FailFolder
        $f.State.steps.restore.result | Should -Be $Result
        $f.State.leftoverVm.id | Should -Be ''
        @($f.State.leftoverVm.doubt) | Should -Be @('vm-88')
        @($script:Power) | Should -Be @($Power)
    }
    }
    It 'a single new VM the folder lists is still the VM of the deployment, How new' {
        Set-Vc117 -Vms @{ 'vm-80' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $null = Invoke-Look @($plan) @{}
        $seen = [pscustomobject]@{ Ids = @(); Replaceable = @(); States = $null }
        $sc = Get-UagPlanNameScope -Plan $plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache @{}
        $sc.Known | Should -BeTrue
        $fd = Find-UagDeployedVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG5N' -Seen $seen -Scope $sc
        [string]$fd.Vm.vm | Should -Be 'vm-80'
        $fd.How | Should -Be 'new'
        @($fd.InFolder | ForEach-Object { [string]$_.vm }) | Should -Be @('vm-80')
        # Outside the folder: absent, with the reason; without a scope: as through 0.11.7 before the fix.
        $script:Vms['vm-80'].folder = 'group-v10'; $script:Vms['vm-80'].state = 'POWERED_OFF'
        $fd2 = Find-UagDeployedVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG5N' -Seen $seen -Scope $sc
        $fd2.Vm | Should -BeNullOrEmpty
        $fd2.Absent | Should -BeTrue
        $fd2.Doubt | Should -Be 'the only VM of the name (vm-80) is not listed for the folder the new VM goes to'
        @($fd2.Excluded | ForEach-Object { "$($_.vm): $($_.why)" }) | Should -Be @('vm-80: not in the folder the new VM goes to')
        (Find-UagDeployedVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG5N' -Seen $seen).How | Should -Be 'new'
        # Find-UagPlanVm resolves the scope for one candidate too.
        $st = [pscustomobject]@{ nameSeen = [ordered]@{ name = 'UAG5N'; vcenter = 'vc.example.test:443'; ids = @(); replaceable = @(); kept = @(); states = @{} } }
        $pv = Find-UagPlanVm -Plan $plan -State $st -Vc @{ VcHost = 'vc.example.test'; Port = 443; Token = 't' }
        $pv.Vm | Should -BeNullOrEmpty
        $pv.Absent | Should -BeTrue
    }
}

Describe 'A resumed Deploy row whose child belonged to a stopped process has its kept VMs read first' {
    # A Deploy row launched by a process which stopped (the child record written, the deploy step running): the
    # resume took it for a row not started, rewrote its record nameSeen and launched again, and the check after
    # the earlier child (Test-UagKeptVms) never ran. The state shapes are the ones of the cycle tests above.
    BeforeAll {
        function New-M3Run([string]$KeptState = 'POWERED_ON', [hashtable]$Child, [string]$UntouchedAt = '') {
            Set-Vc117 -Vms @{ 'vm-72' = (Vm 'UAG5N' $KeptState 'group-v10') }
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $run = New-Run @($plan.Row) 'Deploy'
            Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAG5N' @('vm-72') @() @('vm-72') @{ 'vm-72' = 'POWERED_ON' })
            if ($null -ne $Child) { $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = $Child } }
            if ($UntouchedAt) {
                $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'untouched' -Result 'ok' -Detail 'stub'
                $p0 = Join-Path $run 'state' 'UAG5.json'
                $j = Get-Content -LiteralPath $p0 -Raw | ConvertFrom-Json; $j.steps.untouched.at = $UntouchedAt
                [IO.File]::WriteAllText($p0, ($j | ConvertTo-Json -Depth 20))
            }
            return [pscustomobject]@{ Plan = $plan; Run = $run }
        }
        function Get-Child([int]$MinutesAgo = 5, $Started) {
            $c = @{ pid = 4242; startedAt = (Get-Date).AddMinutes(-$MinutesAgo).ToString('o'); timedOut = $false; vmName = 'UAG5N' }
            if ($null -ne $Started) { $c['started'] = [bool]$Started }
            return $c
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'a kept VM changed by the earlier child: the step untouched fails, the launches stop and the per-folder rule closes' {
        $m = New-M3Run -KeptState 'POWERED_OFF' -Child (Get-Child)
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows.Count | Should -Be 1
        $rows[0].Result | Should -Be 'failed'
        [string]$script:UagLaunchStop | Should -Match ([regex]::Escape('vm-72 changed (POWERED_ON before the launch, POWERED_OFF now)'))
        (Get-UagState -RunDir $m.Run -Name 'UAG5').steps.untouched.result | Should -Be 'failed'
        Get-UagNameRuleClosedReason -RunDir $m.Run | Should -Not -BeNullOrEmpty
    }
    It 'a kept VM as it was: the step untouched reads ok and nothing stops' {
        $m = New-M3Run -Child (Get-Child)
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows.Count | Should -Be 1
        $rows[0].Result | Should -Be 'ok'
        $script:UagLaunchStop | Should -BeNullOrEmpty
    }
    It 'no launch on record, a launch which could not start, or a step untouched newer than the child: nothing is read' {
        $cases = @(
            (New-M3Run -KeptState 'POWERED_OFF'),
            (New-M3Run -KeptState 'POWERED_OFF' -Child (Get-Child -Started $false)),
            (New-M3Run -KeptState 'POWERED_OFF' -Child (Get-Child -MinutesAgo 10) -UntouchedAt (Get-Date).ToString('o'))
        )
        foreach ($m in $cases) {
            $script:Calls.Clear()
            $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
            $rows.Count | Should -Be 0
            $script:UagLaunchStop | Should -BeNullOrEmpty
            @($script:Calls | Where-Object { $_ -match '/vcenter/vm/vm-72' }).Count | Should -Be 0
        }
        # A step untouched older than the child is read again.
        $old = New-M3Run -KeptState 'POWERED_OFF' -Child (Get-Child -MinutesAgo 1) -UntouchedAt (Get-Date).AddMinutes(-30).ToString('o')
        @(. { Invoke-UagDeployResumeKeptCheck -Plans @($old.Plan) -RunDir $old.Run -VcCred $script:VcCred } 6>$null 3>$null)[0].Result | Should -Be 'failed'
    }
    It 'main runs the check for a resumed Deploy before it rewrites the record nameSeen' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $check = $text.IndexOf('Invoke-UagDeployResumeKeptCheck -Plans @($ordered')
        $rewrite = $text.IndexOf("foreach (`$p in @(`$fresh | Where-Object { `$_ -and -not `$script:UagEarlierChildRuns.ContainsKey([string]`$_.Name) })) { Save-UagNameSeenRecord -RunDir `$runDir -Plan `$p -By 'lookup' }")
        $check | Should -BeGreaterThan 0
        $rewrite | Should -BeGreaterThan $check
        $text.Substring($check - 420, 420) | Should -Match ([regex]::Escape("`$Mode -eq 'Deploy' -and `$resuming"))
    }
}

Describe 'One VM of the new name, powered on and not listed for the folder, is a doubt' {
    # In place, the child failed; a VM of the new name runs and the folder the new VM goes to does not list it (in Lab;
    # or the replacement in its folder, then the folder renamed and the path resolved afresh naming another folder).
    # Before the fix Find-UagDeployedVm read it as Absent, and the restore powered the old VM on beside the running VM.
    BeforeAll {
        function Invoke-F1([string]$ReplFolder, [scriptblock]$BeforeRestore = {}) {
            Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $null = Invoke-Look @($plan) @{ InPlace = $true }
            $run = New-Run @($plan.Row)
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }
            Save-UagNameSeenRecord -RunDir $run -Plan $plan
            $script:Vms['vm-5'].state = 'POWERED_OFF'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 1; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
            $script:Vms['vm-88'] = (Vm 'UAG5N' 'POWERED_ON' $ReplFolder)
            & $BeforeRestore
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool failed' -ErrorText 'ovftool failed'
            $null = . { Invoke-UagInPlaceRestore -Plan $plan -Context (New-Ctx $run) -State (Get-UagState -RunDir $run -Name 'UAG5') } 6>$null 3>$null
            return (Get-UagState -RunDir $run -Name 'UAG5')
        }
    }
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    It 'the VM in Lab: the restore powers nothing and reads action needed' {
        $st = Invoke-F1 'group-v10'
        $st.steps.restore.result | Should -Be 'skipped'
        $st.steps.restore.detail | Should -BeLike "the replacement cannot be told apart: the only VM named 'UAG5N' (vm-88) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch), while the old VM 'UAG5' (vm-5) is powered off. Nothing is powered by the script*"
        @($script:Power).Count | Should -Be 0
        $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
        $st.leftoverVm.id | Should -Be ''
        @($st.leftoverVm.doubt) | Should -Be @('vm-88')
    }
    It 'the replacement in its folder, then the folder renamed and another folder taking the path: nothing is powered' {
        $st = Invoke-F1 'group-v21' {
            $script:Tree['group-v11'] = @(@{ folder = 'group-v21'; name = 'UAG-renamed' }, @{ folder = 'group-v20'; name = 'Horizon' }, @{ folder = 'group-v99'; name = 'UAG' })
            $script:Parent['group-v99'] = 'group-v11'
        }
        $st.steps.restore.result | Should -Be 'skipped'
        @($script:Power).Count | Should -Be 0
        $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
    }
    It 'Find-UagDeployedVm: powered on is a doubt with the VM a candidate, powered off is absent; check 1 names it once' {
        Set-Vc117 -Vms @{ 'vm-80' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'
        $null = Invoke-Look @($plan) @{}
        $seen = [pscustomobject]@{ Ids = @(); Replaceable = @(); States = $null }
        $sc = Get-UagPlanNameScope -Plan $plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache @{}
        $fd = Find-UagDeployedVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG5N' -Seen $seen -Scope $sc
        $fd.Vm | Should -BeNullOrEmpty
        $fd.Absent | Should -BeFalse
        @($fd.Candidates | ForEach-Object { [string]$_.vm }) | Should -Be @('vm-80')
        $fd.Doubt | Should -Be "the only VM named 'UAG5N' (vm-80) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch)"
        $script:Vms['vm-80'].state = 'POWERED_OFF'
        (Find-UagDeployedVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG5N' -Seen $seen -Scope $sc).Absent | Should -BeTrue
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match ([regex]::Escape("'failed' `"not told apart: `$(`$fd.Doubt) in vCenter `$hc"))
    }
}

Describe 'A resumed Deploy row whose earlier child still runs is neither read nor launched' {
    # A Deploy row launched by a process which stopped while its child runs on (the pid of the child record alive, here
    # this test process). Before the fix the resume read its kept VMs as if the child had ended (the step untouched ok),
    # rewrote its record nameSeen and launched a second child.
    BeforeAll {
        function New-F2Run([hashtable]$Child, [switch]$Transcript, [switch]$Untouched) {
            Set-Vc117 -Vms @{ 'vm-72' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $run = New-Run @($plan.Row) 'Deploy'
            Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAG5N' @('vm-72') @() @('vm-72') @{ 'vm-72' = 'POWERED_ON' })
            $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'deploy' -Result 'running' -Detail 'window child started' -Extra @{ child = $Child }
            if ($Transcript) {
                $d = Join-Path $run 'deploy' 'UAG5'; $null = New-Item -ItemType Directory -Path $d -Force
                [IO.File]::WriteAllText((Join-Path $d 'UAG5N.transcript.txt'), "PowerShell transcript start`nuploading`n")
            }
            # A step untouched written after the start of the child (an earlier resume) hides nothing.
            if ($Untouched) { $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'untouched' -Result 'ok' -Detail 'stub' }
            return [pscustomobject]@{ Plan = $plan; Run = $run }
        }
        $script:Me = Get-Process -Id $PID
    }
    BeforeEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    AfterEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    foreach ($u0 in $false, $true) {
    It "the pid alive: the step untouched skipped, the rule closed, the row named for no launch (untouched before: $u0)" -ForEach @(@{ U = $u0 }) {
        $m = New-F2Run -Child @{ pid = $PID; startedAt = $script:Me.StartTime.ToString('o'); timedOut = $false; vmName = 'UAG5N' } -Untouched:$U
        $script:Calls.Clear()
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows.Count | Should -Be 1
        $rows[0].Result | Should -Be 'skipped'
        $rows[0].Detail | Should -Be "the VMs of the name 'UAG5N' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC 1') were not read: the child an earlier process started for this row still runs (pid $PID), so every later process of this run judges each name on the whole vCenter"
        @($script:Calls | Where-Object { $_ -match '/vcenter/vm/vm-72' }).Count | Should -Be 0
        (Get-UagState -RunDir $m.Run -Name 'UAG5').steps.untouched.result | Should -Be 'skipped'
        Get-UagNameRuleClosedReason -RunDir $m.Run | Should -Not -BeNullOrEmpty
        $script:UagEarlierChildRuns['UAG5'] | Should -Be "UAG5N: the child an earlier process started for this row still runs (pid $PID), so nothing is launched for this row in this process; -Resume again once it has ended"
    }
    }
    It 'no pid, the transcript still being written: the same' {
        $m = New-F2Run -Child @{ pid = 0; startedAt = (Get-Date).AddMinutes(-2).ToString('o'); timedOut = $false; vmName = 'UAG5N' } -Transcript
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows[0].Result | Should -Be 'skipped'
        $script:UagEarlierChildRuns['UAG5'] | Should -BeLike 'UAG5N: the child an earlier process started for this row may still run (its transcript is still being written), so nothing is launched*'
    }
    It 'a child which has ended: read as before, nobody named' {
        $m = New-F2Run -Child @{ pid = 999999; startedAt = (Get-Date).AddMinutes(-5).ToString('o'); timedOut = $false; vmName = 'UAG5N' }
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows[0].Result | Should -Be 'ok'
        $script:UagEarlierChildRuns.Count | Should -Be 0
    }
    It 'Invoke-UagDeployMode launches nothing for a named row and says so in one line' {
        $m = New-F2Run -Child @{ pid = $PID; startedAt = $script:Me.StartTime.ToString('o'); timedOut = $false; vmName = 'UAG5N' }
        $null = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $script:Launched = 0
        function Invoke-UagDeployRow { param($Plan, $Context, $SkipChild, $SkipVerify) $script:Launched++ }
        $out = @(. { Invoke-UagDeployMode -Plans @($m.Plan) -RunDir $m.Run -Context (New-Ctx $m.Run @{ InPlace = $null }) -Resuming $true -Parallel $false -ThrottleLimit 1 } 6>$null 3>$null)
        $script:Launched | Should -Be 0
        @($out | Where-Object { $_.Step -eq 'deploy' -and $_.Result -eq 'skipped' }).Count | Should -Be 1
        (Get-Content -LiteralPath (Join-Path $m.Run 'run.log') -Raw) | Should -Match ([regex]::Escape('deploy UAG5 not-launched UAG5N: the child an earlier process started for this row still runs'))
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match ([regex]::Escape('Write-UiWarn "  [not launched] $why"'))
    }
}

Describe 'The row''s own old VM is never a VM the run kept before' {
    # In place, the old VM named like the replacement sits outside the folder the new VM goes to, so the record nameSeen
    # keeps it; on a resume with the per-folder rule closed the record was rewritten with the old VM in keptBefore, and
    # after its shutdown the guard refused it with the text of a kept VM, advising to remove the rollback in vCenter.
    BeforeEach { Reset-Flags }
    AfterEach { Reset-Flags }
    foreach ($a0 in $false, $true) {
    It "the rule closed, -AllowOverwrite $($a0): keptBefore holds no old VM and the guard keeps the rule of the old VM" -ForEach @(@{ Ao = $a0 }) {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $null = Invoke-Look @($plan) @{ InPlace = $true }
        @($plan.NameSeen.kept) | Should -Be @('vm-5')
        $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; inTarget = 'no' } }
        Save-UagNameSeenRecord -RunDir $run -Plan $plan
        $script:UagNameRuleClosed = 'the step untouched of row UAGX reads failed in this run folder (test)'
        $p2 = Get-UagDeployPlan -Row $plan.Row -IniPath (Get-UagPlanIniPath -Plan $plan) -DeployDir $script:Pkg -PackageRelease '26.09'
        $null = Invoke-Look @($p2) @{ InPlace = $true; RunDir = $run; AllowOverwrite = $Ao }
        @($p2.NameSeen.keptBefore) | Should -BeNullOrEmpty
        Save-UagNameSeenRecord -RunDir $run -Plan $p2
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        @($st.nameSeen.keptBefore) | Should -BeNullOrEmpty
        $rec = Get-UagNameSeenRecord -State $st -Plan $p2
        @($rec.EverKept) | Should -BeNullOrEmpty
        @(Get-UagKeptBeforeIds -Plan $p2 -State $st) | Should -BeNullOrEmpty
        $ctx = New-Ctx $run @{ AllowOverwrite = $Ao }
        Get-UagEarlyGuardStop -Plan $p2 -Context $ctx -Vc @{ VcHost = 'vc.example.test'; Port = 443; Token = 't' } -OldVmId 'vm-5' -State $st | Should -BeNullOrEmpty
        $script:Vms['vm-5'].state = 'POWERED_OFF'
        $g = Test-UagInPlaceLaunchGuard -Plan $p2 -Context $ctx -State $st
        if ($Ao) { $g.Ok | Should -BeTrue }
        else {
            $g.Ok | Should -BeFalse
            $g.Detail | Should -Be "not launched: a VM named 'UAG5' exists in vCenter vc.example.test (vm-5 POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is the VM of the appliance being replaced: its name was not freed. Give the replacement another name in the INI, or pass -RenameOld (the old VM is renamed and kept) or -AllowOverwrite (ovftool deletes it)"
        }
    }
    }
    It 'a VM kept before which is not the old VM stays kept before' {
        $st = [pscustomobject]@{ oldVm = [pscustomobject]@{ id = 'vm-5' }; nameSeen = [pscustomobject]@{ name = 'UAG5'; vcenter = 'vc.example.test:443'; ids = @('vm-5', 'vm-9'); replaceable = @(); kept = @('vm-5'); keptBefore = @('vm-5', 'vm-9'); states = @{} } }
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $rec = Get-UagNameSeenRecord -State $st -Plan $plan
        @($rec.Kept) | Should -Be @('vm-5')
        @($rec.KeptBefore) | Should -Be @('vm-9')
        @($rec.EverKept) | Should -Be @('vm-9')
        @(Get-UagKeptBeforeIds -Plan $plan -State $st) | Should -Be @('vm-9')
    }
}

Describe 'A resumed Deploy row deployed already has its kept VMs read when the check after its child never ran' {
    # A kill between Save-UagChildRecord and Test-UagKeptVms in the windows loop: the deploy step reads ok, the child
    # record is there and no step untouched is newer than the start of the child. With the rows still to launch alone
    # handed to the check, such a row was never read.
    BeforeAll {
        function New-F4Run([string]$KeptState, [switch]$Untouched, [int]$ChildPid = 999999) {
            Set-Vc117 -Vms @{ 'vm-72' = (Vm 'UAG5N' $KeptState 'group-v10') }
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $run = New-Run @($plan.Row) 'Deploy'
            Save-UagNameSeenRecord -RunDir $run -Plan $plan -Seen (SeenRec 'UAG5N' @('vm-72') @() @('vm-72') @{ 'vm-72' = 'POWERED_ON' })
            $start = if ($ChildPid -eq $PID) { (Get-Process -Id $PID).StartTime.ToString('o') } else { (Get-Date).AddMinutes(-20).ToString('o') }
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'window child: deployed' -Extra @{ child = @{ pid = $ChildPid; startedAt = $start; timedOut = $false; vmName = 'UAG5N' } }
            if ($Untouched) { $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'untouched' -Result 'ok' -Detail 'stub' }
            return [pscustomobject]@{ Plan = $plan; Run = $run }
        }
    }
    BeforeEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    AfterEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    It 'a kept VM changed: the step untouched fails and the launches stop' {
        $m = New-F4Run 'POWERED_OFF'
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows.Count | Should -Be 1
        $rows[0].Result | Should -Be 'failed'
        [string]$script:UagLaunchStop | Should -Match ([regex]::Escape('vm-72 changed (POWERED_ON before the launch, POWERED_OFF now)'))
    }
    It 'a step untouched newer than the child: nothing is read' {
        $m = New-F4Run 'POWERED_OFF' -Untouched
        @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null).Count | Should -Be 0
        $script:UagLaunchStop | Should -BeNullOrEmpty
    }
    It 'a deployed row is never named for no launch, whatever its pid' {
        $m = New-F4Run 'POWERED_ON' -ChildPid $PID
        $rows = @(. { Invoke-UagDeployResumeKeptCheck -Plans @($m.Plan) -RunDir $m.Run -VcCred $script:VcCred } 6>$null 3>$null)
        $rows[0].Result | Should -Be 'ok'
        $script:UagEarlierChildRuns.Count | Should -Be 0
    }
    It 'main hands the check every row of the run' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match ([regex]::Escape('Invoke-UagDeployResumeKeptCheck -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir'))
    }
}

Describe '-NoVCenterCheck added on a resume of a cycle with kept VMs is refused before anything is done' {
    # A cycle started with the vCenter lookup whose state files hold VMs the run kept outside the folder of a new VM
    # (nameSeen kept or keptBefore): a resume with -NoVCenterCheck would let OVF Tool meet them unguarded.
    BeforeAll {
        $script:F5Prelude = 'function global:Invoke-WebRequest { throw "STUB: no network in this test" }; function global:Invoke-RestMethod { throw "STUB: no network in this test" }'
        function New-F5Run([hashtable]$Seen, [bool]$Recorded = $false) {
            $dir = Join-Path $script:Work ('f5-' + [guid]::NewGuid().ToString('n').Substring(0, 8)); $null = New-Item -ItemType Directory -Path $dir -Force
            $wb = Join-Path $dir 'uags.csv'
            [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,x.ini,Y`n")
            $run = Join-Path $dir 'run-20261125-010000'
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $m = [ordered]@{ mode = 'Cycle'; started = (Get-Date).ToString('o'); workbook = [ordered]@{ path = $wb }; parameters = [ordered]@{ NoVCenterCheck = $Recorded; InPlace = $false }; appliances = @([ordered]@{ name = 'UAG5' }) }
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ($m | ConvertTo-Json -Depth 6))
            $row = New-Row @{}
            $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra $(if ($null -ne $Seen) { @{ nameSeen = $Seen } } else { @{} })
            return [pscustomobject]@{ Dir = $dir; Run = $run }
        }
        function Get-F5Snapshot([string]$Run) { return (@(Get-ChildItem -LiteralPath $Run -Recurse -File | Where-Object { $_.Name -ne 'run.log' } | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n") }
    }
    foreach ($k0 in 'kept', 'keptBefore') {
    It "a record nameSeen with $k0 ids: refused in the words of the other contradictions" -ForEach @(@{ K = $k0 }) {
        $seen = @{ name = 'UAG5N'; vcenter = 'vc.example.test:443'; ids = @('vm-72'); replaceable = @(); kept = @(); keptBefore = @() }
        $seen[$K] = @('vm-72')
        $f = New-F5Run -Seen $seen
        $before = Get-F5Snapshot $f.Run
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:F5Prelude -Arguments "-Resume '$($f.Run)' -NoVCenterCheck -NoGuide" -WorkingDirectory $f.Dir
        $r.ExitCode | Should -Be 1
        (Flat $r.Lines) | Should -Match ([regex]::Escape("-Resume: -NoVCenterCheck (the run was started without it, and a resume of this run folder needs the vCenter lookup to protect the VMs it kept for UAG5) contradicts the run being resumed, whose switches decide how its appliances are replaced. Leave the switch out (the run's value comes back from its manifest), or start a new run. Nothing was done."))
        (Get-F5Snapshot $f.Run) | Should -Be $before
    }
    }
    It 'no VM kept, or a run started with the switch: not refused for it' {
        $f = New-F5Run -Seen @{ name = 'UAG5N'; vcenter = 'vc.example.test:443'; ids = @(); replaceable = @(); kept = @(); keptBefore = @() }
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:F5Prelude -Arguments "-Resume '$($f.Run)' -NoVCenterCheck -NoGuide" -WorkingDirectory $f.Dir
        (Flat $r.Lines) | Should -Not -Match 'needs the vCenter lookup to protect'
        $g = New-F5Run -Seen @{ name = 'UAG5N'; vcenter = 'vc.example.test:443'; ids = @('vm-72'); replaceable = @(); kept = @('vm-72'); keptBefore = @() } -Recorded $true
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:F5Prelude -Arguments "-Resume '$($g.Run)' -NoVCenterCheck -NoGuide" -WorkingDirectory $g.Dir
        (Flat $r2.Lines) | Should -Not -Match 'needs the vCenter lookup to protect'
    }
}

Describe 'The shutdown of a resume keeps the old VM off beside a VM of the new name it cannot place' {
    # In place, the child made the replacement in Prod/UAG and it booted, the child failed, the restore left the old VM
    # off, then the folder was renamed and another folder took the path. On the resume the shutdown step runs again: the
    # old VM is off and the addresses answer (held by the replacement). Before the fix the split with the folder
    # resolved afresh put the replacement elsewhere, and the old VM was powered on beside it: two appliances on one
    # address.
    BeforeAll {
        $script:Busy = @()
        function Test-UagAddressInUse { param([string]$Address) if ($Address -in $script:Busy) { return @('answers ICMP') }; return @() }
        function Invoke-F1Busy([switch]$Rewrite, [switch]$NoLaunch, [string]$SeenId = '') {
            $vms = @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30') }
            if ($SeenId) { $vms[$SeenId] = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
            Set-Vc117 -Vms $vms
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $null = Invoke-Look @($plan) @{ InPlace = $true }
            $run = New-Run @($plan.Row)
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }
            Save-UagNameSeenRecord -RunDir $run -Plan $plan
            $script:Vms['vm-5'].state = 'POWERED_OFF'
            if (-not $NoLaunch) {
                $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'c' -Extra @{ child = @{ pid = 1; startedAt = (Get-Date).AddMinutes(-1).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
                $script:Vms['vm-88'] = (Vm 'UAG5N' 'POWERED_ON' 'group-v21')
                $script:Tree['group-v11'] = @(@{ folder = 'group-v21'; name = 'UAG-renamed' }, @{ folder = 'group-v20'; name = 'Horizon' }, @{ folder = 'group-v99'; name = 'UAG' })
                $script:Parent['group-v99'] = 'group-v11'
                $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'x' -ErrorText 'x'
            }
            $p2 = Get-UagDeployPlan -Row $plan.Row -IniPath (Get-UagPlanIniPath -Plan $plan) -DeployDir $script:Pkg -PackageRelease '26.09'
            $null = Invoke-Look @($p2) @{ InPlace = $true; RunDir = $run; OldVmDone = @('UAG5'); Redeploy = (Select-UagRedeployRows -Redeploy @{ UAG5 = 'vm-5' } -RunDir $run -InPlace) }
            # Main writes the record nameSeen again for a row still to deploy, after the earlier child.
            if ($Rewrite) { Save-UagNameSeenRecord -RunDir $run -Plan $p2 -By 'lookup' }
            $script:Power.Clear()
            $sd = . { Invoke-UagInPlaceShutdown -Plan $p2 -Context (New-Ctx $run) } 6>$null 3>$null
            return [pscustomobject]@{ Sd = $sd; St = (Get-UagState -RunDir $run -Name 'UAG5') }
        }
    }
    BeforeEach { Reset-Flags; $script:Busy = @('192.0.2.50', '198.51.100.50') }
    AfterEach { Reset-Flags; $script:Busy = @() }
    foreach ($rw in $false, $true) {
    It "the replacement outside the folder resolved afresh: nothing is powered on, the row reads action needed (the record written again: $rw)" -ForEach @(@{ Rw = $rw }) {
        $r = Invoke-F1Busy -Rewrite:$Rw
        $r.Sd.Ok | Should -BeFalse
        @($script:Power).Count | Should -Be 0
        $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
        $r.St.steps.shutdown.detail | Should -Be "another host answers on 192.0.2.50 (answers ICMP); 198.51.100.50 (answers ICMP); the replacement cannot be told apart: the only VM named 'UAG5N' (vm-88) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch), while the old VM 'UAG5' (vm-5) is powered off. Nothing is powered by the script, so two appliances never answer on one address. Check in vCenter which VM is the replacement: to roll back, power it off, then 'UAG5' on; to go on, fix the cause and -Resume"
    }
    }
    It 'no launch on record and a VM of the name elsewhere: not a replacement of this run, the old VM is powered on again' {
        $r = Invoke-F1Busy -NoLaunch -SeenId 'vm-60'
        @($script:Power) | Should -Be @('start vm-5')
        $r.St.steps.shutdown.detail | Should -Be 'another host answers on 192.0.2.50 (answers ICMP); 198.51.100.50 (answers ICMP); the old appliance was powered on again'
    }
    It 'a launch on record and a VM elsewhere the record nameSeen listed before the child: let go, the old VM is powered on again' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'x' -ErrorText 'x' -Extra @{
            oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' }
            nameSeen = (SeenRec 'UAG5N' @('vm-60') @() @('vm-60') @{ 'vm-60' = 'POWERED_ON' })
            child = @{ pid = 1; startedAt = (Get-Date).AddMinutes(5).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
        $script:Power.Clear()
        $null = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run) } 6>$null 3>$null
        @($script:Power) | Should -Be @('start vm-5')
        # The same record written after the start of the child proves nothing: the old VM stays off.
        $run2 = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'x' -ErrorText 'x' -Extra @{
            oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON' }
            nameSeen = (SeenRec 'UAG5N' @('vm-60') @() @('vm-60') @{ 'vm-60' = 'POWERED_ON' })
            child = @{ pid = 1; startedAt = (Get-Date).AddMinutes(-5).ToString('o'); timedOut = $false; vmName = 'UAG5N' } }
        $script:Vms['vm-5'].state = 'POWERED_OFF'; $script:Power.Clear()
        $null = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run2) } 6>$null 3>$null
        @($script:Power).Count | Should -Be 0
        $script:Vms['vm-5'].state | Should -Be 'POWERED_OFF'
    }
}

Describe 'A Deploy resume under -NoVCenterCheck launches nothing for a row whose earlier child still runs' {
    # Invoke-UagDeployResumeKeptCheck reads VMs in vCenter, so main skips it under -NoVCenterCheck; the earlier child
    # was then not seen and a second child under its name was launched. Register-UagEarlierChildRuns tells it with
    # no vCenter call.
    BeforeAll {
        function New-M1Run([hashtable]$Child, [string]$Result = 'running') {
            Set-Vc117 -Vms @{}
            $plan = New-NPlan 'UAG5N' 'Prod/UAG'
            $run = New-Run @($plan.Row) 'Deploy'
            $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'deploy' -Result $Result -Detail 'window child started' -Extra @{ child = $Child }
            return [pscustomobject]@{ Plan = $plan; Run = $run }
        }
        $script:Me = Get-Process -Id $PID
    }
    BeforeEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    AfterEach { Reset-Flags; $script:UagEarlierChildRuns = @{} }
    It 'the pid alive: the row named with the line of an earlier child, no vCenter call, and Invoke-UagDeployMode launches nothing' {
        $m = New-M1Run -Child @{ pid = $PID; startedAt = $script:Me.StartTime.ToString('o'); timedOut = $false; vmName = 'UAG5N' }
        $script:Calls.Clear()
        Register-UagEarlierChildRuns -Plans @($m.Plan) -RunDir $m.Run
        $script:Calls.Count | Should -Be 0
        $script:UagEarlierChildRuns['UAG5'] | Should -Be "UAG5N: the child an earlier process started for this row still runs (pid $PID), so nothing is launched for this row in this process; -Resume again once it has ended"
        $script:Launched = 0
        function Invoke-UagDeployRow { param($Plan, $Context, $SkipChild, $SkipVerify) $script:Launched++ }
        $out = @(. { Invoke-UagDeployMode -Plans @($m.Plan) -RunDir $m.Run -Context (New-Ctx $m.Run @{ InPlace = $null; NoVCenterCheck = $true }) -Resuming $true -Parallel $false -ThrottleLimit 1 } 6>$null 3>$null)
        $script:Launched | Should -Be 0
        @($out | Where-Object { $_.Step -eq 'deploy' -and $_.Result -eq 'skipped' }).Count | Should -Be 1
        (Get-Content -LiteralPath (Join-Path $m.Run 'run.log') -Raw) | Should -Match ([regex]::Escape('deploy UAG5 not-launched UAG5N: the child an earlier process started for this row still runs'))
    }
    It 'a child which has ended, a deploy step ok, or a launch which could not start: nobody named' {
        $m = New-M1Run -Child @{ pid = 999999; startedAt = (Get-Date).AddMinutes(-5).ToString('o'); timedOut = $false; vmName = 'UAG5N' }
        Register-UagEarlierChildRuns -Plans @($m.Plan) -RunDir $m.Run
        $script:UagEarlierChildRuns.Count | Should -Be 0
        $m = New-M1Run -Child @{ pid = $PID; startedAt = $script:Me.StartTime.ToString('o'); timedOut = $false; vmName = 'UAG5N' } -Result 'ok'
        Register-UagEarlierChildRuns -Plans @($m.Plan) -RunDir $m.Run
        $script:UagEarlierChildRuns.Count | Should -Be 0
        $m = New-M1Run -Child @{ pid = $PID; startedAt = $script:Me.StartTime.ToString('o'); timedOut = $false; vmName = 'UAG5N'; started = $false }
        Register-UagEarlierChildRuns -Plans @($m.Plan) -RunDir $m.Run
        $script:UagEarlierChildRuns.Count | Should -Be 0
    }
    It 'main calls it for a Deploy resume under -NoVCenterCheck, where the kept check is not called' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match ([regex]::Escape("} elseif (`$Mode -eq 'Deploy' -and `$resuming) {"))
        $text | Should -Match ([regex]::Escape('Register-UagEarlierChildRuns -Plans @($ordered | ForEach-Object { $deployPlans[$_.Name] } | Where-Object { $_ }) -RunDir $runDir'))
    }
}
