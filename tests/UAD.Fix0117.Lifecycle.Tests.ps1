# UAG-Automated-Deploy.ps1 0.11.7, past the child. Two VMs may carry one name in two
# folders, so the VM of a deployment is told apart by its id
# (Find-UagDeployedVm): the record newVm, check 1, the check before an
# in-place verification, the restore, the shutdown, the interrupted child,
# the check of the VMs kept outside the folder after a child
# (Test-UagKeptVms) with what it stops, and the checklist and the startup
# notice of two VMs of one name. The unit tests use the stand-in vCenter of
# tests/Helpers/UagVcFolderStub.ps1. Nothing reaches a network. Every
# password here is made up in the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0117c-" + [guid]::NewGuid().ToString('n'))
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
    function New-NPlan([string]$VmName, [string]$Folder = '', [hashtable]$Row = @{}) {
        $script:PlanNo++
        $leaf = "c$($script:PlanNo).ini"
        $p = Write-Ini $leaf ($script:IniBase.Replace('%NAME%', $VmName).Replace('%TARGET%', $script:Target1).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })))
        return (Get-UagDeployPlan -Row (New-Row (@{ IniFile = $leaf } + $Row)) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    . (Join-Path $PSScriptRoot 'Helpers' 'UagVcFolderStub.ps1')
    $script:RefuseLogin = $false
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) if ($script:RefuseLogin) { throw 'HTTP 401: the vCenter login was refused' }; return 'tok-0117c' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    # The power calls of the shutdown and the restore, on the VMs of the stand-in (logged in $script:Power).
    function Stop-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff)
        $script:Power.Add("stop $VmId"); $script:Vms[$VmId].state = 'POWERED_OFF'
        return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") }
    }
    function Start-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
        $script:Power.Add("start $VmId"); $script:Vms[$VmId].state = 'POWERED_ON'
        return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
    }
    $script:Busy = @()
    function Test-UagAddressInUse { param([string]$Address) if ($Address -in $script:Busy) { return @('answers ICMP') }; return @() }
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0117!' -AsPlainText -Force))
    function New-Run([object[]]$Rows) {
        $d = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        foreach ($r in $Rows) { $null = Write-UagState -RunDir $d -Row $r -State 'pending' -Mode 'Cycle' }
        return $d
    }
    function New-Ctx([string]$RunDir, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $RunDir; VcCred = $script:VcCred; AllowOverwrite = $false; InPlace = $true; DeployDir = $script:Pkg; ManifestHost = [Environment]::MachineName
                ShutdownWaitSeconds = 45; DrainSeconds = 0; NoAddressProbe = $false; ForcePowerOff = $true; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30 }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function Vm([string]$Name, [string]$State, [string]$Folder) { return @{ name = $Name; state = $State; folder = $Folder } }
    function Seen([string[]]$Ids = @(), [string[]]$Replaceable = @(), [string[]]$Kept = @()) { return [pscustomobject]@{ Ids = @($Ids); Replaceable = @($Replaceable); Kept = @($Kept) } }
    # The record nameSeen as the state file holds it.
    function SeenRec([string]$Name, [string[]]$Ids = @(), [string[]]$Replaceable = @(), [string[]]$Kept = @(), [string]$FolderId = 'group-v21', [string]$Where = "the folder 'Prod/UAG' of datacenter 'DC 1'") {
        return @{ name = $Name; vcenter = 'vc.example.test:443'; at = (Get-Date).ToString('o'); by = 'guard'; ids = @($Ids); replaceable = @($Replaceable); kept = @($Kept); folderId = $FolderId; where = $Where }
    }
    function Find([string]$Name, [hashtable]$More = @{}) { $a = @{ VcHost = 'vc.example.test'; Port = 443; Token = 't'; Name = $Name }; foreach ($k in $More.Keys) { $a[$k] = $More[$k] }; return (Find-UagDeployedVm @a) }
    $script:Auth = [pscustomobject]@{ BaseUri = 'https://uag5-adm.example.test:9443'; Mode = 'Basic'; Headers = @{}; SkipCertificateCheck = $false; Token = '' }
    function Invoke-Check1([hashtable]$Vc) {
        $dir = Join-Path $script:Work ('chk-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $base = @{ HostName = 'vc.example.test'; Port = 443; Credential = $script:VcCred; Token = 'tok-check-0117'; Flavor = 'api' }
        foreach ($k in $Vc.Keys) { $base[$k] = $Vc[$k] }
        $res = . { Test-UagDeployed -Auth $script:Auth -Dir $dir -Expected @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = ''; HealthCheckUrl = '' } -PollSeconds 1 -ServiceWaitSeconds 0 -VCenter $base } 6>$null
        return [pscustomobject]@{ Res = $res; C1 = @($res.Checks | Where-Object Number -eq 1)[0]; Dir = $dir }
    }
    # An in-place row past its child: the old VM vm-5 'UAG5' (Prod/UAG/Old) recorded, the deploy step ok.
    function New-Past([string]$VmName = 'UAG5N', [hashtable]$OldExtra = @{}, $NameSeen) {
        $plan = New-NPlan $VmName 'Prod/UAG'
        $run = New-Run @($plan.Row)
        $old = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false }
        foreach ($k in $OldExtra.Keys) { $old[$k] = $OldExtra[$k] }
        $extra = @{ oldVm = $old }
        if ($null -ne $NameSeen) { $extra['nameSeen'] = $NameSeen }
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub' -Extra $extra
        return [pscustomobject]@{ Plan = $plan; Run = $run }
    }
    function Get-St($Past) { return (Get-UagState -RunDir $Past.Run -Name 'UAG5') }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Find-UagDeployedVm: the VM of a deployment told apart by its id' {
    It 'a current record is read by its id with no names= request; HTTP 404 is gone only when no VM carries the name either' {
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $fd = Find 'X' @{ RecordId = 'vm-7'; RecordName = 'X' }
        $fd.How | Should -Be 'record'; $fd.Vm.vm | Should -Be 'vm-7'
        @(Get-VcCalls 'names=').Count | Should -Be 0
        @(Get-VcCalls '/api/vcenter/vm/vm-7$').Count | Should -Be 1
        # 0.11.7: the name is asked once, since a VM registered again carries a new id.
        Set-Vc117 -Vms @{ 'vm-9' = (Vm 'Y' 'POWERED_ON' 'group-v21') }
        $g = Find 'X' @{ RecordId = 'vm-8'; RecordName = 'X' }
        $g.Gone | Should -BeTrue; $g.Absent | Should -BeTrue; $g.Vm | Should -BeNullOrEmpty
        @(Get-VcCalls 'names=X').Count | Should -Be 1
    }
    It 'a record whose VM carries another name now passes: the id decides' {
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'X-moved' 'POWERED_ON' 'group-v21') }
        $fd = Find 'X' @{ RecordId = 'vm-7'; RecordName = 'X' }
        $fd.How | Should -Be 'record'; [string]$fd.Vm.name | Should -Be 'X-moved'
    }
    It 'the record nameSeen leaves out a VM listed before the launch and keeps an id OVF Tool was told to replace' {
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v10'); 'vm-2' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $fd = Find 'X' @{ Seen = (Seen @('vm-1')) }
        $fd.How | Should -Be 'new'; $fd.Vm.vm | Should -Be 'vm-2'
        @($fd.Excluded | ForEach-Object { "$($_.vm): $($_.why)" }) | Should -Be @('vm-1: listed under the name before the launch')
        Set-Vc117 -Vms @{ 'vm-2' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $r = Find 'X' @{ Seen = (Seen @('vm-2') @('vm-2')) }
        $r.How | Should -Be 'replaced' -Because 'OVF Tool was told to replace vm-2, and whether --overwrite keeps the id is not yet proven (docs/NOT-YET-PROVEN.md, 117-1)'
        $r.Vm.vm | Should -Be 'vm-2'
        $n = Find 'X' @{ Seen = (Seen @('vm-2')) }
        $n.Absent | Should -BeTrue; $n.Vm | Should -BeNullOrEmpty
    }
    It 'the old VM is left out by its id' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'X' 'POWERED_OFF' 'group-v30'); 'vm-6' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $fd = Find 'X' @{ Exclude = @('vm-5') }
        $fd.How | Should -Be 'only'; $fd.Vm.vm | Should -Be 'vm-6'
        @($fd.Excluded | ForEach-Object { "$($_.vm): $($_.why)" }) | Should -Be @('vm-5: the old VM')
    }
    It 'several candidates: the folder the VM goes to breaks the tie, never a guess (<Mode>)' -ForEach @(
        @{ Mode = 'Direct'; Want = 'vm-1' }, @{ Mode = 'Deep'; Want = 'vm-1' }, @{ Mode = 'Ignored'; Want = '' }
    ) {
        Set-Vc117 -Mode $Mode -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $sc = Get-Scope (New-NPlan 'X' 'Prod/UAG')
        $sc.Known | Should -BeTrue
        $fd = Find 'X' @{ Scope = $sc }
        if ($Want) { $fd.How | Should -Be 'folder'; $fd.Vm.vm | Should -Be $Want }
        else { $fd.Vm | Should -BeNullOrEmpty; $fd.Doubt | Should -Be '2 of them are listed for this folder' -Because 'a vCenter which ignores the filter lists both' }
        $none = Find 'X'
        $none.Vm | Should -BeNullOrEmpty; $none.Doubt | Should -Be 'the folder the VM goes to is not known'
        @($none.Candidates).Count | Should -Be 2
    }
}

Describe 'The record newVm' {
    It 'counts for the deploy step it names, the vCenter of the plan and an ok deploy step only' {
        Set-Vc117 -Vms @{}
        $plan = New-NPlan 'X' 'Prod/UAG'
        $mk = {
            $run = New-Run @($plan.Row)
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub'
            $rec = New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-7'; name = 'X' }) -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG5') -How 'new'
            $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ newVm = $rec }
            return $run
        }
        $run = & $mk
        $nv = Get-UagNewVmRecord -State (Get-UagState -RunDir $run -Name 'UAG5') -Plan $plan
        $nv.Id | Should -Be 'vm-7'; $nv.VCenter | Should -Be 'vc.example.test:443'; $nv.How | Should -Be 'new'; $nv.Name | Should -Be 'X'
        $other = New-NPlan 'X' 'Prod/UAG'; $other.TargetInfo.HostName = 'vc2.example.test'
        Get-UagNewVmRecord -State (Get-UagState -RunDir $run -Name 'UAG5') -Plan $other | Should -BeNullOrEmpty -Because 'a record of another vCenter does not apply'
        # A later deploy step: the record names the replacement before it.
        $run2 = & $mk; $p2 = Get-UagStatePath -RunDir $run2 -Name 'UAG5'
        $j = Get-Content -Raw -LiteralPath $p2 | ConvertFrom-Json -Depth 20
        $j.steps.deploy.at = (ConvertTo-UagStateTime -Value $j.steps.deploy.at -Default ([datetime]::MinValue)).AddSeconds(30).ToString('o')
        Write-Utf8File -Path $p2 -Text ($j | ConvertTo-Json -Depth 20)
        Get-UagNewVmRecord -State (Get-UagState -RunDir $run2 -Name 'UAG5') -Plan $plan | Should -BeNullOrEmpty
        # deployAt missing.
        $run3 = & $mk; $p3 = Get-UagStatePath -RunDir $run3 -Name 'UAG5'
        $j3 = Get-Content -Raw -LiteralPath $p3 | ConvertFrom-Json -Depth 20
        $j3.newVm.PSObject.Properties.Remove('deployAt')
        Write-Utf8File -Path $p3 -Text ($j3 | ConvertTo-Json -Depth 20)
        Get-UagNewVmRecord -State (Get-UagState -RunDir $run3 -Name 'UAG5') -Plan $plan | Should -BeNullOrEmpty
        # The deploy step failed afterwards.
        $run4 = & $mk
        $null = Write-UagState -RunDir $run4 -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        Get-UagNewVmRecord -State (Get-UagState -RunDir $run4 -Name 'UAG5') -Plan $plan | Should -BeNullOrEmpty
        # No ok deploy step: no record is made at all.
        $run5 = New-Run @($plan.Row)
        New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-7'; name = 'X' }) -Plan $plan -State (Get-UagState -RunDir $run5 -Name 'UAG5') | Should -BeNullOrEmpty
    }
    It 'Close-UagReplacementRecords clears newVm and leaves nameSeen' {
        $plan = New-NPlan 'X' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub'
        $rec = New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-7'; name = 'X' }) -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG5')
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ newVm = $rec; nameSeen = (SeenRec 'X' @('vm-1') @() @('vm-1')) }
        @(Close-UagReplacementRecords -RunDir $run -Row $plan.Row -Why 'a child was launched again') | Should -Contain 'newVm'
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.newVm | Should -BeNullOrEmpty
        $st.nameSeen.name | Should -Be 'X'; @($st.nameSeen.kept) | Should -Be @('vm-1')
    }
}

Describe 'Check 1 past the child' {
    It 'writes newVm on new and on folder, never on only, and says how the VM was told' {
        $plan = New-NPlan 'X' 'Prod/UAG'
        $deployed = { $r = New-Run @($plan.Row); $null = Write-UagState -RunDir $r -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub'; return $r }
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v10'); 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $run = & $deployed
        $c = Invoke-Check1 @{ VmName = 'X'; Seen = (Seen @('vm-1')) }
        $c.C1.Result | Should -Be 'ok'
        $c.C1.Detail | Should -Be "VM 'X' (vm-7, new since the launch) is POWERED_ON in vCenter vc.example.test"
        $c.Res.Vm.How | Should -Be 'new'
        Save-UagNewVmRecord -RunDir $run -Plan $plan -Result $c.Res
        (Get-UagState -RunDir $run -Name 'UAG5').newVm.id | Should -Be 'vm-7'
        $j = Get-Content -Raw -LiteralPath (Join-Path $c.Dir 'vcenter.json')
        $o = $j | ConvertFrom-Json
        $o.how | Should -Be 'new'; $o.chosen | Should -Be 'vm-7'; $o.record | Should -Be ''; @($o.excluded).vm | Should -Be 'vm-1'
        $j | Should -Not -Match 'tok-check-0117|VcPw0117' -Because 'the evidence holds names and ids, never a token'
        # Two candidates, the folder of the new VM breaks the tie.
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_OFF' 'group-v10'); 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $run2 = & $deployed
        $c2 = Invoke-Check1 @{ VmName = 'X'; Seen = (Seen @()); Scope = (Get-Scope $plan) }
        $c2.C1.Detail | Should -Be "VM 'X' (vm-7, the one of them in the folder 'Prod/UAG' of datacenter 'DC 1') is POWERED_ON in vCenter vc.example.test"
        (Get-Content -Raw -LiteralPath (Join-Path $c2.Dir 'vcenter.json') | ConvertFrom-Json).scope | Should -Be "the folder 'Prod/UAG' of datacenter 'DC 1'"
        Save-UagNewVmRecord -RunDir $run2 -Plan $plan -Result $c2.Res
        (Get-UagState -RunDir $run2 -Name 'UAG5').newVm.how | Should -Be 'folder'
        # The only VM of its name, with no record of the launch: the text of 0.11.6, and no record.
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $run3 = & $deployed
        $c3 = Invoke-Check1 @{ VmName = 'X' }
        $c3.C1.Detail | Should -Be "VM 'X' (vm-7) is POWERED_ON in vCenter vc.example.test"
        Save-UagNewVmRecord -RunDir $run3 -Plan $plan -Result $c3.Res
        (Get-UagState -RunDir $run3 -Name 'UAG5').PSObject.Properties['newVm'] | Should -BeNullOrEmpty -Because 'the only VM of a name proves nothing about the launch'
    }
    It 'a later step reads the VM by its record (Get-UagCheckVCenter), under whatever name it carries now; a VM gone fails' {
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-8' = (Vm 'X' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'X' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub'
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ newVm = (New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-7'; name = 'X' }) -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG5')) }
        $vc = Get-UagCheckVCenter -Plan $plan -Context (New-Ctx $run @{ InPlace = $false })
        $vc.VmId | Should -Be 'vm-7'; $vc.VmRecordName | Should -Be 'X'
        $script:Calls.Clear()
        $c = Invoke-Check1 $vc
        $c.C1.Detail | Should -Be "VM 'X' (vm-7, the VM this run identified after its launch) is POWERED_ON in vCenter vc.example.test"
        @(Get-VcCalls 'names=').Count | Should -Be 0 -Because 'two VMs carry the name, and the record names the one of this run'
        $script:Vms['vm-7'].name = 'X-renamed'
        (Invoke-Check1 $vc).C1.Detail | Should -Be "VM 'X-renamed' (vm-7, the VM this run identified after its launch under 'X') is POWERED_ON in vCenter vc.example.test"
        # 0.11.7: gone only when no VM carries the name either (vm-8 has another name by now).
        $script:Vms.Remove('vm-7'); $script:Vms['vm-8'].name = 'Other'
        $g = Invoke-Check1 $vc
        $g.C1.Result | Should -Be 'failed'
        $g.C1.Detail | Should -Be "the VM this run identified after its launch (vm-7, 'X') is no longer in vCenter vc.example.test"
    }
    It 'every VM of the name listed before the launch fails with the VMs left out' {
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v10') }
        $c = Invoke-Check1 @{ VmName = 'X'; Seen = (Seen @('vm-1')) }
        $c.C1.Result | Should -Be 'failed'
        $c.C1.Detail | Should -Be "no VM named 'X' in vCenter vc.example.test besides the VMs left out (vm-1 POWERED_ON: listed under the name before the launch)"
        $o = Get-Content -Raw -LiteralPath (Join-Path $c.Dir 'vcenter.json') | ConvertFrom-Json
        $o.chosen | Should -Be ''; @($o.found).vm | Should -Be 'vm-1'
    }
    It 'ambiguous: the ids, their states and the folder to look in, never advice to rename a VM' {
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $c = Invoke-Check1 @{ VmName = 'X' }
        $c.C1.Detail | Should -Be "ambiguous: 2 VMs are named 'X' in vCenter vc.example.test (vm-1 POWERED_ON, vm-2 POWERED_OFF); the folder the VM goes to is not known, so it does not tell them apart. Where each sits is for vCenter to show (vcenter.json lists them)"
        Set-Vc117 -Mode Ignored -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_ON' 'group-v21'); 'vm-2' = (Vm 'X' 'POWERED_OFF' 'group-v10') }
        $c2 = Invoke-Check1 @{ VmName = 'X'; Scope = (Get-Scope (New-NPlan 'X' 'Prod/UAG')) }
        $c2.C1.Detail | Should -Be "ambiguous: 2 VMs are named 'X' in vCenter vc.example.test (vm-1 POWERED_ON, vm-2 POWERED_OFF); the VM of this appliance goes to the folder 'Prod/UAG' of datacenter 'DC 1', and 2 of them are listed for this folder. Where each sits is for vCenter to show (vcenter.json lists them)"
        foreach ($d in $c.C1.Detail, $c2.C1.Detail) { $d | Should -Not -Match 'rename' }
    }
    It 'in Deploy and Cycle the folder is resolved once when a tie needs it (ScopePlan)' {
        Set-Vc117 -Vms @{ 'vm-1' = (Vm 'X' 'POWERED_OFF' 'group-v10'); 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $c = Invoke-Check1 @{ VmName = 'X'; Seen = (Seen @()); ScopePlan = $plan }
        $c.C1.Detail | Should -Be "VM 'X' (vm-7, the one of them in the folder 'Prod/UAG' of datacenter 'DC 1') is POWERED_ON in vCenter vc.example.test"
        @(Get-VcCalls '/vcenter/datacenter$').Count | Should -Be 1
        Set-Vc117 -Vms @{ 'vm-7' = (Vm 'X' 'POWERED_ON' 'group-v21') }
        $null = Invoke-Check1 @{ VmName = 'X'; Seen = (Seen @()); ScopePlan = $plan }
        @(Get-VcCalls '/vcenter/(datacenter|folder)').Count | Should -Be 0 -Because 'one candidate needs no folder'
    }
}

Describe 'The check before an in-place verification' {
    It 'an unrelated VM powered on elsewhere and the replacement off: the deploy step is set back (0.11.6 called it ready)' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-50' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $f = Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p)
        $f.Ok | Should -BeFalse; $f.Lookup | Should -BeTrue; $f.ReplacementOn | Should -BeFalse
        $f.ReplacementId | Should -Be 'vm-50'; $f.ReplacementHow | Should -Be 'new'; $f.OldAfter | Should -Be 'present'
        $f.Detail | Should -Match ([regex]::Escape("the replacement 'UAG5N' (vm-50) is POWERED_OFF and the old VM 'UAG5' (vm-5) is POWERED_OFF"))
        $f.Detail | Should -Match 'The deploy step is set back'
    }
    It 'with no record the folder breaks the tie; a vCenter which ignores the filter leaves the rule of 0.11.6' {
        $vms = @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-50' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        Set-Vc117 -Vms $vms
        $p = New-Past
        $f = Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p)
        $f.Ok | Should -BeFalse; $f.ReplacementHow | Should -Be 'folder'; $f.ReplacementId | Should -Be 'vm-50'
        Set-Vc117 -Mode Ignored -Vms $vms
        $f2 = Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p)
        $f2.Ok | Should -BeTrue -Because 'in doubt any VM of the name but the old one counts, as through 0.11.6'
        $f2.ReplacementHow | Should -Be 'doubt'; $f2.ReplacementId | Should -Be 'vm-60'
    }
    It 'the old VM read by its id: gone after the child reads gone' {
        Set-Vc117 -Vms @{ 'vm-50' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N')
        $f = Test-UagInPlaceFinishReady -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p)
        $f.Ok | Should -BeTrue; $f.OldAfter | Should -Be 'gone'; $f.ReplacementHow | Should -Be 'new'
    }
}

Describe 'The restore' {
    It 'an unrelated VM off listed first and the replacement on: both VMs exist, nothing is powered (0.11.6 powered the old VM on)' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-40' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v10'); 'vm-50' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-40') @() @('vm-40'))
        $rows = @(. { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null)
        @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:skipped')
        @($script:Power) | Should -BeNullOrEmpty
        $st = Get-St $p
        $st.steps.restore.detail | Should -Match "^both VMs exist: 'UAG5N' is powered on \(its verification failed\) and 'UAG5' is powered off"
        $st.leftoverVm.id | Should -Be 'vm-50'
    }
    It 'in doubt with a candidate powered on: nothing is powered, and leftoverVm names no VM' {
        Set-Vc117 -Mode Ignored -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-40' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v10'); 'vm-50' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Past
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        @($script:Power) | Should -BeNullOrEmpty
        $st = Get-St $p
        $st.steps.restore.result | Should -Be 'skipped'
        $st.steps.restore.detail | Should -Match ([regex]::Escape("the replacement cannot be told apart: 2 VMs are named 'UAG5N' (vm-40 POWERED_OFF, vm-50 POWERED_ON) and one of them is powered on"))
        $st.leftoverVm.id | Should -Be ''
    }
    It 'the replacement absent and an unrelated VM on elsewhere: the old VM is powered on again' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $rows = @(. { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null)
        @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('restore:ok')
        @($script:Power) | Should -Be @('start vm-5')
        (Get-St $p).leftoverVm.id | Should -Be ''
    }
    It 'the old VM gone: deleted by ovftool --overwrite only under the same name in the folder of its replacement' {
        Set-Vc117 -Vms @{}
        $p = New-Past -VmName 'UAG5' -OldExtra @{ inTarget = 'yes' }
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        (Get-St $p).steps.restore.detail | Should -Match ([regex]::Escape("the old VM 'UAG5' (vm-5) no longer exists (deleted by ovftool --overwrite under the same name) and the replacement 'UAG5' is absent"))
        $q = New-Past -VmName 'UAG5' -OldExtra @{ inTarget = 'no' }
        $null = . { Invoke-UagInPlaceRestore -Plan $q.Plan -Context (New-Ctx $q.Run) -State (Get-St $q) } 6>$null
        $d = (Get-St $q).steps.restore.detail
        # 0.11.7: under the same name outside the folder, neither "deleted by" nor "nothing deletes".
        $d | Should -Match ([regex]::Escape("the old VM 'UAG5' (vm-5) sat outside the folder of its replacement under the same name and is no longer in vCenter: OVF Tool may replace a VM of the name outside its --vmFolder after all (docs/NOT-YET-PROVEN.md, 117-1), or it was removed by hand"))
        $d | Should -Not -Match 'deleted by ovftool'
        $d | Should -Not -Match 'nothing of this run deletes'
    }
    It 'two VMs of one name: the text names both ids and folders' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-50' = (Vm 'UAG5' 'POWERED_ON' 'group-v21') }
        $p = New-Past -VmName 'UAG5' -OldExtra @{ inTarget = 'no'; folder = "the folder 'Prod/UAG/Old' of datacenter 'DC 1'" } -NameSeen (SeenRec 'UAG5' @('vm-5') @() @('vm-5'))
        $null = . { Invoke-UagInPlaceRestore -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        @($script:Power) | Should -BeNullOrEmpty
        (Get-St $p).steps.restore.detail | Should -Be "both VMs exist under the name 'UAG5': the replacement (vm-50 in the folder 'Prod/UAG' of datacenter 'DC 1') is powered on (its verification failed) and the old VM (vm-5 in the folder 'Prod/UAG/Old' of datacenter 'DC 1') is powered off. To roll back: power vm-50 off, then vm-5 on, in vCenter. To go on: fix the cause and -Resume (the verification runs again)"
    }
}

Describe 'The shutdown' {
    BeforeEach { $script:Busy = @('192.0.2.50') }
    AfterEach { $script:Busy = @() }
    It 'an address still in use and an unrelated VM of the name elsewhere: no replacement, the old VM is powered on again' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false } }
        $sd = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run) -OldIdentity $null } 6>$null
        $sd.Ok | Should -BeFalse
        @($script:Power) | Should -Be @('stop vm-5', 'start vm-5') -Because '0.11.6 took vm-60 in Lab for the replacement and left the appliance down'
        (Get-UagState -RunDir $run -Name 'UAG5').steps.shutdown.detail | Should -Be 'another host answers on 192.0.2.50 (answers ICMP); the old appliance was powered on again'
    }
    It 'the leftover of an earlier attempt in the folder keeps the old VM off; a folder request which fails keeps the rule of 0.11.6' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-50' = (Vm 'UAG5N' 'POWERED_OFF' 'group-v21') }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'; $run = New-Run @($plan.Row)
        # The shutdown asks the rule of the guard first (Get-UagEarlyGuardStop), so the plan carries what the pre-flight
        # puts on it: the leftover of the earlier attempt is the VM it named (OverwriteVmIds).
        $plan | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-50') -Force
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false } }
        $sd = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run) -OldIdentity $null } 6>$null
        $sd.Ok | Should -BeFalse
        @($script:Power) | Should -Be @('stop vm-5')
        (Get-UagState -RunDir $run -Name 'UAG5').steps.shutdown.detail | Should -Be "another host answers on 192.0.2.50 (answers ICMP); the replacement VM 'UAG5N' exists in vCenter (POWERED_OFF), so the old VM stays off: check both by hand"
        Set-Vc117 -FailFolderVm -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_ON' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        # The plan the pre-flight let through on the per-folder ground (vm-60 in Lab): the early stop leaves a doubt to the guard.
        $plan | Add-Member -NotePropertyName NameRelaxed -NotePropertyValue $true -Force
        $run2 = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false } }
        $null = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run2) -OldIdentity $null } 6>$null
        @($script:Power) | Should -Be @('stop vm-5') -Because 'in doubt every VM of the name counts, as through 0.11.6'
    }
    It 'with -AllowOverwrite an old VM of the same name gone: deleted by ovftool only in the folder of its replacement' {
        $script:Busy = @()
        Set-Vc117 -Vms @{}
        $plan = New-NPlan 'UAG5' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false; inTarget = 'no'; folder = '' } }
        $sd = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run @{ AllowOverwrite = $true }) -OldIdentity $null } 6>$null
        $sd.Ok | Should -BeFalse
        (Get-UagState -RunDir $run -Name 'UAG5').steps.shutdown.detail | Should -Be "the VM of the appliance being replaced (vm-5, last known as 'UAG5') is no longer in vCenter vc.example.test: it sat outside the folder of its replacement, so ovftool --overwrite did not delete it, and nothing of this run deletes a VM there; the tasks and events of vCenter name who removed it"
        $run2 = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false; inTarget = 'yes'; folder = '' } }
        $sd2 = . { Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run2 @{ AllowOverwrite = $true }) -OldIdentity $null } 6>$null
        $sd2.Ok | Should -BeTrue -Because 'the case of 0.11.6: the earlier attempt deleted it through ovftool --overwrite'
    }
}

Describe 'The interrupted child' {
    BeforeAll {
        function Set-Interrupted($Past) {
            $null = Write-UagState -RunDir $Past.Run -Row $Past.Plan.Row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'console child started' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).AddMinutes(-30).ToString('o'); timedOut = $false } }
            $dir = Join-Path (Join-Path $Past.Run 'deploy') 'UAG5'
            $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $dir 'UAG5N.transcript.txt'), "FAKE uagdeploy`nUAG virtual appliance UAG5N deployed successfully`n**********************`nPowerShell transcript end`nEnd time: 20261124120000`n**********************`n")
            $st = Get-St $Past
            $ev = Get-UagChildEvidence -Plan $Past.Plan -State $st -RunDir $Past.Run
            $ev | Should -Not -BeNullOrEmpty
            return (. { Resolve-UagInterruptedChild -Plan $Past.Plan -Context (New-Ctx $Past.Run) -State $st -Evidence $ev } 6>$null)
        }
    }
    It 'an unrelated VM on elsewhere and no new VM: failed (0.11.6 judged it deployed), and the old VM is powered on again' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $r = Set-Interrupted $p
        $st = Get-St $p
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.deploy.detail | Should -Match ([regex]::Escape("the success line is present but the replacement 'UAG5N' (it goes to the folder 'Prod/UAG' of datacenter 'DC 1') is absent in vCenter"))
        $st.steps.untouched.result | Should -Be 'ok' -Because 'vm-60 was kept outside the folder and is still there'
        @($script:Power) | Should -Be @('start vm-5')
        $r.Outcome | Should -Not -Be 'ready'
    }
    It 'the replacement told apart by the record nameSeen: deployed' {
        Set-Vc117 -Vms @{ 'vm-5' = (Vm 'UAG5' 'POWERED_OFF' 'group-v30'); 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10'); 'vm-70' = (Vm 'UAG5N' 'POWERED_ON' 'group-v21') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $r = Set-Interrupted $p
        $r.Outcome | Should -Be 'ready'
        (Get-St $p).steps.deploy.result | Should -Be 'ok'
        @($script:Power) | Should -BeNullOrEmpty
    }
}

Describe 'The VMs kept outside the folder, read after the child (Test-UagKeptVms)' {
    BeforeEach { $script:UagLaunchStop = $null; $script:RefuseLogin = $false }
    AfterEach { $script:UagLaunchStop = $null; $script:RefuseLogin = $false }
    It 'no kept id: no request and nothing written' {
        Set-Vc117 -Vms @{ 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @() @() @())
        Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) | Should -BeNullOrEmpty
        @($script:Calls) | Should -BeNullOrEmpty
        (Get-St $p).steps.PSObject.Properties['untouched'] | Should -BeNullOrEmpty
    }
    It 'a kept VM still there: untouched ok, nothing stopped' {
        Set-Vc117 -Vms @{ 'vm-60' = (Vm 'UAG5N' 'POWERED_ON' 'group-v10') }
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $r = . { Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $r.Result | Should -Be 'ok'
        (Get-St $p).steps.untouched.detail | Should -Be "the VMs of the name 'UAG5N' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC 1') are still in vCenter as they were before the launch (vm-60)"
        $script:UagLaunchStop | Should -BeNullOrEmpty
    }
    It 'a kept VM gone: untouched failed, no later launch or shutdown, and What failed names it' {
        Set-Vc117 -Vms @{}
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $r = . { Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $r.Result | Should -Be 'failed'
        $d = (Get-St $p).steps.untouched.detail
        $d | Should -Be "the VMs of the name 'UAG5N' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC 1') did not stay as they were after the child: vm-60 is no longer in vCenter. OVF Tool may replace a VM of the name outside its --vmFolder after all, so no later launch and no later shutdown of this run takes place. Check in vCenter whether it was removed or changed by hand during the run (its tasks and events name who did it); -Resume goes on with the rows not launched"
        $script:UagLaunchStop | Should -Be $d
        $w = @(Get-UagWhatFailedLines -Standings @([pscustomobject]@{ Name = 'UAG5'; Standing = 'done' }) -Mode 'Cycle' -RunDir $p.Run -Width 100 -NoResume)
        (Flat ($w | ForEach-Object Text)) | Should -Match ([regex]::Escape('UAG5: a VM kept outside the folder of its new VM is gone, changed or not readable after the child'))
        (Flat ($w | ForEach-Object Text)) | Should -Match ([regex]::Escape('Removed or changed by OVF Tool: the reading of --overwrite the folder check rests on does not hold (docs/NOT-YET-PROVEN.md, 117-1)'))
    }
    It 'a session refused: the VMs are not known to be there, so the step fails and the launches stop' {
        Set-Vc117 -Vms @{}
        $script:RefuseLogin = $true
        $p = New-Past -NameSeen (SeenRec 'UAG5N' @('vm-60') @() @('vm-60'))
        $r = . { Test-UagKeptVms -Plan $p.Plan -Context (New-Ctx $p.Run) -State (Get-St $p) } 6>$null
        $r.Result | Should -Be 'failed'
        $d = (Get-St $p).steps.untouched.detail
        $d | Should -Match 'could not be read in vCenter after the child \(HTTP 401: the vCenter login was refused\): whether they are still there is not known, so no later launch and no later shutdown of this run takes place'
        $script:UagLaunchStop | Should -Be $d
    }
    It 'with the stop set, a queued member of a block is marked not attempted and nothing of it is shut down' {
        $script:UagLaunchStop = 'a VM kept outside the folder is gone'
        $script:StageCalls = 0
        function Invoke-UagCycleStage { param([hashtable]$State, $Plan, [string]$Stage) $script:StageCalls++ }
        $plan = New-NPlan 'UAG5N' 'Prod/UAG'; $run = New-Run @($plan.Row)
        $state = @{ Context = (New-Ctx $run @{ RootPlain = 'made-up-1'; AdminPlain = 'made-up-2' }); Rows = [System.Collections.Generic.List[object]]::new(); InPlace = $true; LaunchesStopped = $false; StoppedBy = ''; Windows = $false
                    Running = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{} }
        $null = . { Invoke-UagCycleTopUp -State $state -Plan $plan } 6>$null
        $script:StageCalls | Should -Be 0 -Because 'the Shutdown stage is never reached'
        $state.Outcomes['UAG5'] | Should -Be 'notAttempted'
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.steps.cycle.result | Should -Be 'pending'
        $st.steps.cycle.detail | Should -Be 'not launched: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child, so no further launch or shutdown takes place in this run; the appliance keeps serving; -Resume launches it'
    }
    It 'with the stop set by a block, the later blocks are not attempted' {
        $script:Blocks = [System.Collections.Generic.List[int]]::new()
        $pa = New-NPlan 'UAGANEW' 'Prod/UAG' @{ Name = 'UAGA'; Order = 1 }; $pb = New-NPlan 'UAGBNEW' 'Prod/UAG' @{ Name = 'UAGB'; Order = 2; Fqdn = 'uagb-adm.example.test' }
        $run = New-Run @($pa.Row, $pb.Row)
        function Invoke-UagCycleBlock {
            param($Block, [int]$BlockCount, [hashtable]$Context, [bool]$Resuming, [int]$Limit, [bool]$Windows, [string]$TailOrder)
            $script:Blocks.Add([int]$Block.Index)
            $m = $Block.Members[0]
            $null = Write-UagState -RunDir $Context.RunDir -Row $m.Row -State 'done' -Step 'untouched' -Result 'failed' -Detail 'gone'
            $script:UagLaunchStop = 'gone'
            return [pscustomobject]@{ Rows = @(); Outcomes = [ordered]@{ ([string]$m.Name) = 'done' } }
        }
        $r = . { Invoke-UagCycleMode -Plans @($pa, $pb) -RunDir $run -Context (New-Ctx $run) -Resuming $false } 6>$null
        @($script:Blocks) | Should -Be @(1)
        $r.Outcomes['UAGB'] | Should -Be 'notAttempted'
        (Get-UagState -RunDir $run -Name 'UAGB').steps.cycle.detail | Should -Be 'block 2 not attempted: block 1 stopped the run at UAGA (a VM kept outside the folder is gone, changed or not readable); -Resume picks up here'
    }
}

Describe 'The checklist and the startup notice of two VMs of one name' {
    BeforeAll {
        $script:Scope22 = [pscustomobject]@{ Known = $true; Datacenter = 'DC 1'; Path = 'Prod/UAG'; FolderId = 'group-v21' }
        $script:OldFolder = "the folder 'Prod/UAG/Old' of datacenter 'DC 1'"
    }
    It 'items 1, 3 and 5 name both VMs by id and folder' {
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $old = [pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; inTarget = 'no'; folder = $script:OldFolder; afterChild = 'present' }
        $l = @(Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'uag5-adm.example.test' -InPlace -OldVmName 'UAG5' -OldVm $old -NewVmId 'vm-50' -NewVmWhere "the folder 'Prod/UAG' of datacenter 'DC 1'")
        $l[1] | Should -Be "  1. Two VMs carry the name 'UAG5' now: the old VM, vm-5 in the folder 'Prod/UAG/Old' of datacenter 'DC 1', is powered off in vCenter with its disks and is the rollback; the new VM is vm-50 in the folder 'Prod/UAG' of datacenter 'DC 1'. To roll back, power vm-50 off, then vm-5 on; tell the two apart by their ids. Keep the old VM for the soak period the change process names."
        $l[3] | Should -Be '  3. Delete the old VM (vm-5) by hand after the soak period, or rename it: the next cycle of this row stops at two VMs of one name. This script never deletes a VM.'
        $l[5] | Should -Be "  5. Automatic startup in vCenter: remove the old VM (vm-5) from the host's VM startup list and add the new VM (vm-50) (the notice at the end of the run lists every pair)."
        $l[-1] | Should -Match '^  6\. '
        # No reading after the child: the dry run's word (inTarget) decides.
        $l2 = @(Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'uag5-adm.example.test' -InPlace -OldVmName 'UAG5' -OldVm ([pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; inTarget = 'no'; folder = '' }))
        $l2[1] | Should -Be "  1. Two VMs carry the name 'UAG5' now: the old VM, vm-5, is powered off in vCenter with its disks and is the rollback; the new VM is the other VM of the name. To roll back, power the new VM off, then vm-5 on; tell the two apart by their ids. Keep the old VM for the soak period the change process names."
    }
    It 'the old VM gone after the child, and a run folder of 0.11.6 with no new field: the lines of 0.11.6' {
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        foreach ($old in @([pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; inTarget = 'yes'; afterChild = 'gone' }, [pscustomobject]@{ id = 'vm-5'; name = 'UAG5' }, $null)) {
            $l = @(Get-UagRetirementChecklist -Plan $plan -OldIdentity $null -OldFqdn 'old1.example.test' -InPlace -OldVmName 'UAG5' -OldVm $old)
            ($l -join "`n") | Should -Match '1\. The old VM had the same name and was deleted by ovftool --overwrite after the export and the shutdown \(-AllowOverwrite\)[\s\S]*3\. Nothing to delete: the old VM is gone'
        }
    }
    It 'the startup notice gives both cells their id and folder when the two share a name, and the plain names otherwise' {
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $plan | Add-Member -NotePropertyName NameScope -NotePropertyValue $script:Scope22 -Force
        $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub'
        $nv = New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = 'vm-50'; name = 'UAG5' }) -Plan $plan -State (Get-UagState -RunDir $run -Name 'UAG5')
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'done' -Extra @{ newVm = $nv; oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; inTarget = 'no'; folder = $script:OldFolder; afterChild = 'present' } }
        $n = (Flat (Get-UagStartupNotice -Plans @($plan) -RunDir $run))
        $n | Should -Match ([regex]::Escape("| UAG5 (vm-5, in the folder 'Prod/UAG/Old' of datacenter 'DC 1') | UAG5 (vm-50, in the folder 'Prod/UAG' of datacenter 'DC 1') |"))
        $q = New-NPlan 'UAG5N' 'Prod/UAG'; $run2 = New-Run @($q.Row)
        $null = Write-UagState -RunDir $run2 -Row $q.Row -State 'done' -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; inTarget = ''; folder = '' } }
        (Flat (Get-UagStartupNotice -Plans @($q) -RunDir $run2)) | Should -Match '\| UAG5 \| UAG5N \|' -Because 'two names: the table of 0.11.6'
    }
}

Describe 'The texts of main: the confirmation, the plan of a cycle and the help' {
    It 'the line REPLACES names the VMs ovftool --overwrite replaces by id, and none when no VM of the folder is replaced' {
        $a = New-NPlan 'UAG3NEW' 'Prod/UAG'; $a | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @('vm-1') -Force
        $b = New-NPlan 'UAG4NEW' 'Prod/UAG'; $b | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @() -Force
        Get-UagReplacesLine -Plans @($a, $b) -AllowOverwrite $true -NoVCenterCheck $false | Should -Be 'REPLACES a VM of the same name in the VM folder of a new VM: vm-1 (UAG3NEW)'
        $b.OverwriteVmIds = @('vm-2')
        Get-UagReplacesLine -Plans @($a, $b) -AllowOverwrite $true -NoVCenterCheck $false | Should -Be 'REPLACES 2 VMs of the same name in the VM folder of a new VM: vm-1 (UAG3NEW), vm-2 (UAG4NEW)'
        $a.OverwriteVmIds = @(); $b.OverwriteVmIds = @()
        Get-UagReplacesLine -Plans @($a, $b) -AllowOverwrite $true -NoVCenterCheck $false | Should -Be '' -Because 'a VM of the name in another folder is never replaced'
        Get-UagReplacesLine -Plans @($a, $b) -AllowOverwrite $true -NoVCenterCheck $true | Should -Be 'REPLACES same-named ones' -Because 'nothing was looked up: the line of 0.11.6'
        Get-UagReplacesLine -Plans @($a, $b) -AllowOverwrite $false -NoVCenterCheck $true | Should -Be ''
    }
    It 'the never list of a cycle names the folder of the guard, and the stop after a VM kept outside the folder is gone' {
        $kept = 'a further launch or shutdown once a VM of the name kept outside the folder of a new VM is found gone, changed or not readable after a child'
        $s = Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -Relaxed $true
        $s.Never[-1] | Should -Be $kept
        $s2 = Get-UagCycleStepPlan -InPlace $false -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false -Relaxed $true
        @($s2.Never) | Should -Contain $kept
        @((Get-UagCycleStepPlan -InPlace $true -Windows $false -DrainSeconds 0 -ImportAfterDeploy $false -CutoverWaitSeconds 300 -RetireOld $false -ManualCutover $false).Never) | Should -Not -Contain $kept
    }
    It 'the help says what the folder changes, every line 78 characters or fewer' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $f = Flat $h.Lines
        # 0.11.7: without the lookup nothing is promised about a VM of the name in another folder.
        $f | Should -Match ([regex]::Escape("-NoVCenterCheck Verify, Deploy and Cycle: no vCenter lookup, no check 1, no placement discovery. Deploy then replaces a same-named VM without a question (uagdeploy's --overwrite)"))
        $f | Should -Match ([regex]::Escape('since 0.11.7 a VM of the name in another folder needs no switch: OVF Tool leaves it alone, read from the stock script and the OVF Tool options, not yet proven in the lab'))
        $f | Should -Match ([regex]::Escape('Since 0.11.7 the guard judges the name in the VM folder the new VM goes to, resolved again right before the launch'))
        $f | Should -Match ([regex]::Escape('since 0.11.7 it is told apart by its id from a VM of the same name elsewhere'))
        $f | Should -Match ([regex]::Escape('Since 0.11.7 neither is needed when the old VM sits in another VM folder than the one the replacement goes to'))
        $f | Should -Match ([regex]::Escape('not yet proven in the lab'))
    }
}
