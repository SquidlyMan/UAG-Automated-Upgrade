# UAG-Automated-Deploy.ps1 0.11.6: a cycle never lets OVF Tool
# (--powerOffTarget --overwrite) power off or delete a VM which serves or
# which the run keeps.
# - Under -NoVCenterCheck the workbook is the one guard, so the rule across
#    rows counts every row with a Name, enabled or not, by its line, with
#    the name its NewName column gives a VM.
# - In place, -AllowOverwrite replaces only a VM which is powered off, the
#    old VM of the row and the VM a restore recorded; the dry run, the guard
#    before the launch and the shutdown step apply it.
# - A resume refuses a row whose plan names another VM than the one its run
#    launched; the child record names the VM.
# - A VM under the name of a replacement is "the VM left by the earlier
#    attempt" only with a launch on record.
# - The refusal across rows says what the workbook names and every way on,
#    and rows sharing one INI are named in the messages of the lookup.
# The unit tests replace the vCenter helpers by stand-ins; the end-to-end
# runs take the stub prelude of tests/UAD.EndToEnd.Tests.ps1, as
# tests/UAD.Fix0116.Names.Tests.ps1 does, and pin -NoAddressProbe and
# -ThrottleLimit 1. They are dry runs, resumes and runs with -Apply which
# stop before any launch, but one: the Deploy run which records the VM name launches the
# stand-in uagdeploy child of tests/fixtures/fakepkg for a VM named UAGFAIL,
# which writes log-UAGFAIL.txt into its package folder and UAGFAIL.cfg into
# the machine-wide folder of the stand-in (/tmp/Omnissa) before it fails, so
# this file runs as one Pester run at a time per machine. Every password
# here is made up in the test. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    function Invoke-RestMethod { throw 'STUB: Invoke-RestMethod reached' }
    function Invoke-WebRequest { throw 'STUB: Invoke-WebRequest reached' }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116h-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Write-Ini([string]$Leaf, [string]$Text) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag5-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; HasEnabled = $true; AuthMode = ''; IdpGroup = ''
                                Order = $null; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-NPlan([string]$Name, [string]$VmName) { return [pscustomobject]@{ Name = $Name; VmName = $VmName } }
    $script:TargetTwo = 'vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B'
    $script:IniBase = "[General]`nname=%NAME%`nsource=./$($script:OvaLeaf)`ntarget=%TARGET%`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nquiesceMode=true`n%FOLDER%`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    function Get-IniText([string]$Name, [string]$Folder = '', [string]$Target = $script:TargetTwo, [string]$Ip0 = '192.0.2.30', [string]$Ip1 = '198.51.100.30') {
        return $script:IniBase.Replace('%NAME%', $Name).Replace('%TARGET%', $Target).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })).Replace('%IP0%', $Ip0).Replace('%IP1%', $Ip1)
    }
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0116!' -AsPlainText -Force))
    function New-Plan([string]$Name, [string]$VmName, [string]$OldVm = '', [int]$Line = 2) {
        $leaf = "h-$($Name.ToLowerInvariant())-$($VmName.ToLowerInvariant()).ini"
        $p = Write-Ini $leaf (Get-IniText $VmName)
        return (Get-UagDeployPlan -Row (New-Row @{ Name = $Name; Line = $Line; IniFile = $leaf; VmName = $OldVm; Fqdn = "$($Name.ToLowerInvariant())-adm.example.test" }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    function New-RunDir([string]$Tag) {
        $run = Join-Path $script:Work ("run-$Tag-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        return $run
    }
    function New-ChildRecord([string]$VmName = '') { $c = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = '' }; if ($VmName) { $c['vmName'] = $VmName }; return $c }

    # The stand-in vCenter of the unit tests: VMs by id, the calls in a log.
    $script:VmById = @{}
    $script:VLog = [System.Collections.Generic.List[string]]::new()
    function Set-Vms([hashtable]$Map) { $script:VmById = $Map; $script:VLog.Clear() }
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-h' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    function Test-UagVcCredential { param($Plan, $Default) return $true }
    function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) return [pscustomobject]@{ VcHost = 'vcenter.example.test'; Port = 443; Token = 'tok-h' } }
    function Find-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name)
        $script:VLog.Add("find $Name")
        return @($script:VmById.Keys | Sort-Object | Where-Object { [string]$script:VmById[$_].Name -eq $Name } | ForEach-Object { [pscustomobject]@{ name = [string]$script:VmById[$_].Name; vm = $_; power_state = [string]$script:VmById[$_].State } })
    }
    function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) if ($script:VmById.ContainsKey($VmId)) { return [pscustomobject]@{ vm = $VmId; name = $script:VmById[$VmId].Name; power_state = $script:VmById[$VmId].State } } }
    function Stop-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff)
        $script:VLog.Add("stop $VmId"); $script:VmById[$VmId].State = 'POWERED_OFF'
        return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") }
    }
    function Start-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
        $script:VLog.Add("start $VmId"); $script:VmById[$VmId].State = 'POWERED_ON'
        return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
    }
    function Rename-UagVCenterVm {
        param([string]$VcHost, [int]$Port, [string]$Token, [pscredential]$Credential, [string]$VmId, [string]$NewName)
        $script:VLog.Add("rename $VmId -> $NewName"); $old = $script:VmById[$VmId].Name; $script:VmById[$VmId].Name = $NewName
        return [pscustomobject]@{ Ok = $true; Name = $NewName; Seconds = 2; Lines = @("'$old' ($VmId): rename to '$NewName' requested", "'$NewName' ($VmId): the new name reads back after 2 s (was '$old')") }
    }
    function Test-UagAddressInUse { param([string]$Address) return @() }
    function New-Ctx([string]$RunDir, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $RunDir; VcCred = $script:VcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 0; CutoverWaitSeconds = 30; NoAddressProbe = $false }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function StepsOf($Rows) { return @($Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) }

    # ---- The end-to-end runs: the stub prelude of tests/UAD.EndToEnd.Tests.ps1 ----
    # Its vCenter (vcenter.example.test) holds vm-5 'UAG5', vm-6 'UAG6' and vm-1 'EXISTING'.
    $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
    $open = "`$script:Prelude = @'"
    $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
    $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
    $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
    $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
               chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
    $a5 = $agg1 | ConvertFrom-Json -Depth 100
    $a5.systemSettings.uagName = 'UAG5'; $a5.generalSettings.ip0 = '192.0.2.50'; $a5.generalSettings.ip1 = '198.51.100.50'
    $live['agg5'] = $a5 | ConvertTo-Json -Depth 100; $live['agg6'] = $agg1; $live['agg6new'] = $agg1
    $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
    $script:BasePrelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
    $script:PwLines = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; ' +
                      '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
    function New-E2EPackage([string]$Name) {
        $p = Join-Path $script:Work $Name
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
        [IO.File]::WriteAllText((Join-Path $p $script:OvaLeaf), '')
        return $p
    }
    function Get-E2EPrelude([string]$PkgDir, [string]$Extra = '') { return ($script:BasePrelude + "`n`$global:FakePkg = '$PkgDir'`n" + $script:PwLines + "`n" + $Extra + "`n") }
    $script:CsvHead = "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName`n"
    function Write-Csv([string]$Leaf, [string]$Rows, [string]$Head = $script:CsvHead) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, $Head + $Rows); return $p }
    function Invoke-Run {
        # One run of the assembled script in a child pwsh with the stub prelude.
        param([string]$Csv, [string]$Pkg, [string]$IniDir, [string]$Out, [string]$Mode = 'Cycle', [string]$More = '', [string]$Extra = '')
        $a = "-Mode $Mode -Workbook '$Csv' -IniFolder '$IniDir' -UagDeployScript '$Pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$Out' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1 $More"
        return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $Pkg $Extra) -Arguments $a -WorkingDirectory $script:Work)
    }
    function Invoke-Resume {
        param([string]$Run, [string]$Pkg, [string]$More = '', [string]$Extra = '')
        return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $Pkg $Extra) -Arguments "-Resume '$Run' -Credential `$global:Cred -VCenterCredential `$vc $More" -WorkingDirectory $script:Work)
    }
    function Get-LastRun([string]$Out) { return (Get-ChildItem -LiteralPath (Join-Path $Out 'runs') -Directory | Sort-Object Name | Select-Object -Last 1).FullName }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'under -NoVCenterCheck every row of the workbook with a Name counts (Get-UagCycleRowConflicts -WorkbookRows)' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        $script:Ovf = 'uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power a VM of this name off and delete it;'
        $script:Own = 'a name of its own for the replacement (the NewName column, or name= of its INI)'
    }
    It 'refuses the name of a row which is not enabled, says so and names the three ways on' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3 @{ Enabled = 'N' }), (New-CRow 'UAG8' 4 @{ Enabled = ''; VmName = 'uag8-vm' }))
        $enabled = @((Select-UagRows -Rows $rows -Quiet).Selected)
        @($enabled | ForEach-Object { $_.Name }) | Should -Be @('UAG5') -Because 'main hands the enabled rows over as -OldVmRows'
        @((Get-UagCycleRowConflicts -Rows @($rows[0]) -Plans @(New-NPlan 'UAG5' 'UAG6') -OldVmRows $enabled).Errors) | Should -BeNullOrEmpty -Because 'with the vCenter lookup on the rule stays the one of the enabled rows'
        $e = @((Get-UagCycleRowConflicts -Rows @($rows[0]) -Plans @(New-NPlan 'UAG5' 'UAG6') -OldVmRows $enabled -WorkbookRows $rows).Errors)
        $e | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG6', which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not, by its VmName, else its Name, and by the name of its deployment (a filled NewName, else name= of its INI). $($script:Ovf) this is refused with or without -AllowOverwrite. The ways on: $($script:Own); or the cells of row 3 corrected (Name, VmName, NewName) when it describes no VM any more; or the run without -NoVCenterCheck, where vCenter decides")
        $e8 = @((Get-UagCycleRowConflicts -Rows @($rows[0]) -Plans @(New-NPlan 'UAG5' 'UAG8-VM') -OldVmRows $enabled -WorkbookRows $rows).Errors)
        @($e8).Count | Should -Be 1 -Because 'a blank Enabled cell leaves the row out of the run, not out of the workbook'
        $e8[0] | Should -Match ([regex]::Escape("which the workbook names as the VM of row 4 [UAG8] ('uag8-vm' in its VmName column; names compare without regard to letter case). This row is not enabled"))
    }
    It 'tells a row apart by its line: one sharing its Name with a selected row, of another Environment, counts too' {
        $sel = @((New-CRow 'UAG5' 2), (New-CRow 'UAG7' 3))
        $lab = New-CRow 'UAG5' 9 @{ Environment = 'Lab'; VmName = 'uag5-lab-vm' }
        $all = @($sel) + @($lab)
        $plans = @((New-NPlan 'UAG5' 'UAG5NEW'), (New-NPlan 'UAG7' 'uag5-lab-vm'))
        # With the vCenter lookup on the enabled rows are told apart by their line too.
        $lk = @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all).Errors)
        @($lk).Count | Should -Be 1
        $lk[0] | Should -Match ([regex]::Escape('or, when row 9 describes the appliance this cycle creates, its row left not enabled until the cycle is done') + '$')
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ('^' + [regex]::Escape("row 3 [UAG7]: the replacement would take the VM name 'uag5-lab-vm', which the workbook names as the VM of row 9 [UAG5] ('uag5-lab-vm' in its VmName column). This row is enabled and not selected in this run"))
        $e[0] | Should -Match ([regex]::Escape('or, when row 9 describes the appliance this cycle creates, the run without -NoVCenterCheck, its row left not enabled until the cycle is done: vCenter then decides') + '$')
    }
    It 'counts the name the NewName column of a row outside the selection gives a VM' {
        $sel = @(New-CRow 'UAG5' 2)
        $other = New-CRow 'UAG6' 3 @{ NewName = 'UAG6NEW' }
        $all = @($sel) + @($other)
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6NEW') -OldVmRows $all).Errors) | Should -BeNullOrEmpty
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6NEW') -OldVmRows $all -WorkbookRows $all).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape("which the workbook names as the VM of row 3 [UAG6] ('UAG6NEW' in its NewName column, the name it gives the VM of its deployment). This row is enabled and not selected in this run"))
    }
    It 'never counts a selected row against itself, and a row with no Name takes no part' {
        $sel = @((New-CRow 'UAG5' 2 @{ NewName = 'UAG5NEW' }), (New-CRow 'UAG6' 3 @{ NewName = 'UAG6NEW' }))
        $all = @($sel) + @(New-CRow '' 7 @{ VmName = 'UAG5NEW' })
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @((New-NPlan 'UAG5' 'UAG5NEW'), (New-NPlan 'UAG6' 'UAG6NEW')) -OldVmRows $sel -WorkbookRows $all).Errors) | Should -BeNullOrEmpty
    }
}

Describe 'the refusal across rows says what the workbook names, and every way on' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
    }
    It 'the row of the new appliance itself: no claim of a serving VM, and the row left not enabled as a way on' {
        $sel = @(New-CRow 'UAG5' 2)
        $all = @($sel) + @(New-CRow 'UAG5NEW' 3)
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG5NEW') -OldVmRows $all).Errors)
        $e | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG5NEW', which the workbook names as the VM of row 3 [UAG5NEW] ('UAG5NEW' in its Name, VmName being blank). This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power a VM of this name off and delete it; this is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell; or, when row 3 describes the appliance this cycle creates, its row left not enabled until the cycle is done")
        $e[0] | Should -Not -Match 'keeps serving'
    }
    It 'between two selected rows the VmName cell of the other row is the second way on' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $e = @((Get-UagCycleRowConflicts -Rows $rows -InPlace -Plans @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG6NEW'))).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape('This is refused with or without -AllowOverwrite and -RenameOld. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell') + '$')
    }
}

Describe 'in place, no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row' {
    BeforeAll {
        $script:NoSwitch = 'So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row. Power it off first (-AllowOverwrite then replaces it), or give the replacement another name (the NewName column, or name= of its INI)'
    }
    It 'the dry run refuses a running VM under the new name with -AllowOverwrite and without it' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG9'; State = 'POWERED_ON' } }
        $plan = New-Plan 'UAG5' 'UAG9'
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -AllowOverwrite 6>$null
        @($look.Warnings) | Should -BeNullOrEmpty
        @($look.Errors) | Should -Be @("[h-uag5-uag9.ini] a VM named 'UAG9' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. In place the cycle shuts down one VM for this row, its old VM, and this is another VM which is not powered off: it may serve, as the appliance of another row or of none. $($script:NoSwitch)")
        @($plan.OverwriteVmIds) | Should -BeNullOrEmpty -Because 'the guard before the launch lets no id of this lookup pass'
        $no = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG9') -Credential $script:VcCred -InPlace 6>$null
        @($no.Errors).Count | Should -Be 1
        $no.Errors[0] | Should -Match ([regex]::Escape($script:NoSwitch) + '$') -Because 'the advice of -AllowOverwrite would not help for a VM which is not powered off'
    }
    It 'the dry run lets -AllowOverwrite replace a VM powered off, and the old VM of the row under its own name' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG9'; State = 'POWERED_OFF' } }
        $plan = New-Plan 'UAG5' 'UAG9'
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -AllowOverwrite 6>$null
        @($look.Errors) | Should -BeNullOrEmpty
        $look.Warnings[0] | Should -Match '\(power state POWERED_OFF\)[\s\S]*\(-AllowOverwrite given\)$'
        @($plan.OverwriteVmIds) | Should -Be @('vm-9')
        $no = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG9') -Credential $script:VcCred -InPlace 6>$null
        $no.Errors[0] | Should -Match 'would replace it\. Use a new name, or pass -AllowOverwrite\.$'
        # The same-name replacement of 0.8.0: the old VM of the row itself, running, with -AllowOverwrite.
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' } }
        $same = New-Plan 'UAG5' 'UAG5'
        $look2 = Invoke-UagVCenterLookup -Plans @($same) -Credential $script:VcCred -InPlace -AllowOverwrite 6>$null
        @($look2.Errors) | Should -BeNullOrEmpty
        @($same.OverwriteVmIds) | Should -Be @('vm-5')
    }
    It 'the guard before the launch: -AllowOverwrite no longer lets every VM pass' {
        $plan = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG6'; OverwriteVmIds = @(); TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } }
        Set-Vms @{ 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_ON' } }
        $g = Test-UagInPlaceLaunchGuard -Plan $plan -Context @{ VcCred = $null; AllowOverwrite = $true } -State $null
        $g.Ok | Should -BeFalse
        $g.Detail | Should -BeExactly "not launched: a VM named 'UAG6' exists in vCenter vcenter.example.test (vm-6 POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is not powered off, and it is neither the old VM of this row nor the VM an earlier attempt of this row left: no switch lets OVF Tool replace such a VM, -AllowOverwrite included. Power it off in vCenter first (-AllowOverwrite then replaces it), or rename or remove it; then -Resume"
        # Powered off, it is replaced with -AllowOverwrite, as the dry run says.
        Set-Vms @{ 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_OFF' } }
        (Test-UagInPlaceLaunchGuard -Plan $plan -Context @{ VcCred = $null; AllowOverwrite = $true } -State $null).Ok | Should -BeTrue
        (Test-UagInPlaceLaunchGuard -Plan $plan -Context @{ VcCred = $null; AllowOverwrite = $false } -State $null).Ok | Should -BeFalse -Because 'without -AllowOverwrite only a VM the pre-flight named passes'
    }
    It 'the guard: a VM the dry run saw powered off and named, powered on since, stops the launch' {
        $plan = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG6'; OverwriteVmIds = @('vm-6'); TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } }
        Set-Vms @{ 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_ON' } }
        $g = Test-UagInPlaceLaunchGuard -Plan $plan -Context @{ VcCred = $null; AllowOverwrite = $true } -State $null
        $g.Ok | Should -BeFalse
        $g.Detail | Should -Match 'no switch lets OVF Tool replace such a VM, -AllowOverwrite included'
    }
    It 'the guard spares the old VM of the row and the VM a restore recorded, whatever their power state' {
        $plan = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG5'; OverwriteVmIds = @('vm-5'); OldVmId = 'vm-5'; TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } }
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' } }
        (Test-UagInPlaceLaunchGuard -Plan $plan -Context @{ VcCred = $null; AllowOverwrite = $true } -State $null).Ok | Should -BeTrue -Because 'the same-name replacement: the old VM of the row, by its id'
        $st = [pscustomobject]@{ oldVm = [pscustomobject]@{ id = 'vm-5'; name = 'UAG5-OLD' }; leftoverVm = [pscustomobject]@{ id = 'vm-77'; name = 'UAG5NEW'; powerState = 'POWERED_ON' } }
        $plan2 = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG5NEW'; OverwriteVmIds = @('vm-77'); TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } }
        Set-Vms @{ 'vm-77' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        (Test-UagInPlaceLaunchGuard -Plan $plan2 -Context @{ VcCred = $null; AllowOverwrite = $true } -State $st).Ok | Should -BeTrue -Because 'the VM of the earlier attempt, by the id on record'
        Get-UagGuardSparedIds -Plan $plan2 -State $st | Should -Be @('vm-5', 'vm-77')
        Set-Vms @{ 'vm-78' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        (Test-UagInPlaceLaunchGuard -Plan $plan2 -Context @{ VcCred = $null; AllowOverwrite = $true } -State $st).Ok | Should -BeFalse -Because 'another id is another VM'
    }
    It 'the shutdown step asks the rule first: a VM in the way stops the row before anything is shut down' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_ON' } }
        $plan = New-Plan 'UAG5' 'UAG6'
        $run = New-RunDir 'early'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
        $lines = . { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run @{ AllowOverwrite = $true }) -OldIdentity $null } 6>&1 3>&1 | ForEach-Object { "$_" }
        $script:Sd.Ok | Should -BeFalse
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:skipped', 'guard:failed')
        @($script:VLog | Where-Object { $_ -like 'stop*' -or $_ -like 'start*' }) | Should -BeNullOrEmpty -Because 'nothing is shut down for a launch which will not take place'
        $script:VmById['vm-5'].State | Should -Be 'POWERED_ON'; $script:VmById['vm-6'].State | Should -Be 'POWERED_ON'
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.state | Should -Be 'failed'
        $st.steps.shutdown.detail | Should -Be "not shut down: the guard before the launch would stop 'UAG6' (a VM holds its name), so the old appliance 'UAG5' keeps serving"
        $st.steps.guard.detail | Should -Be "not launched: a VM named 'UAG6' exists in vCenter vcenter.example.test (vm-6 POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is not powered off, and it is neither the old VM of this row nor the VM an earlier attempt of this row left: no switch lets OVF Tool replace such a VM, -AllowOverwrite included. Power it off in vCenter first (-AllowOverwrite then replaces it), or rename or remove it; then -Resume. Seen before the shutdown of the old appliance, which was not shut down and keeps serving"
        $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty -Because 'no child ran'
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed' -Because 'the old appliance serves: a plain failure'
        (Flat $lines) | Should -Match ([regex]::Escape("[FAILED] UAG6: not launched: a VM named 'UAG6' exists in vCenter vcenter.example.test (vm-6 POWERED_ON)"))
    }
    It 'the shutdown step goes on for a VM the rule lets pass, and with -RenameOld takes its rename back after a stop' {
        # Powered off and -AllowOverwrite: the dry run named it, the shutdown goes on.
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_OFF' } }
        $plan = New-Plan 'UAG5' 'UAG6'; $run = New-RunDir 'goes'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
        $null = . { $script:Sd2 = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-Ctx $run @{ AllowOverwrite = $true }) -OldIdentity $null } 6>&1 3>&1
        $script:Sd2.Ok | Should -BeTrue
        @($script:VLog | Where-Object { $_ -like 'stop*' }) | Should -Be @('stop vm-5')
        # -RenameOld: the old VM is renamed first; a VM which takes its name before the shutdown stops the row, and the rename back finds the name taken.
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' } }
        $same = New-Plan 'UAG5' 'UAG5'; $run2 = New-RunDir 'ren'
        $null = Write-UagState -RunDir $run2 -Row $same.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
        $same | Add-Member -NotePropertyName OldVmId -NotePropertyValue 'vm-5' -Force
        $same | Add-Member -NotePropertyName OldVmName -NotePropertyValue 'UAG5' -Force
        $same | Add-Member -NotePropertyName OldVmOriginalName -NotePropertyValue 'UAG5' -Force
        $same | Add-Member -NotePropertyName OldVmRenameTo -NotePropertyValue 'UAG5-old' -Force
        $ctx2 = New-Ctx $run2 @{ RenameOld = $true; OldVmSuffix = '-old' }
        $null = . { Invoke-UagInPlaceRename -Plan $same -Context $ctx2 } 6>&1 3>&1
        $script:VmById['vm-5'].Name | Should -Be 'UAG5-old'
        $script:VmById['vm-8'] = @{ Name = 'UAG5'; State = 'POWERED_ON' }
        $null = . { $script:Sd3 = Invoke-UagInPlaceShutdown -Plan $same -Context $ctx2 -OldIdentity $null } 6>&1 3>&1
        (StepsOf $script:Sd3.Rows) | Should -Be @('shutdown:skipped', 'guard:failed', 'restore:partial')
        @($script:VLog | Where-Object { $_ -like 'stop*' }) | Should -BeNullOrEmpty
        $st2 = Get-UagState -RunDir $run2 -Name 'UAG5'
        Get-UagCycleRowOutcome -State $st2 | Should -Be 'actionNeeded' -Because 'the old VM serves under its suffixed name: the restore step, written last, says so'
    }
}

Describe 'a VM under the new name is the VM left by the earlier attempt only with a launch on record' {
    It 'Test-UagRowLaunchSeen: the child record, a deploy step running or ok, a transcript or a launch copy; never a prepared INI or a deploy step failed alone' {
        $run = New-RunDir 'seen'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG5'; $null = New-Item -ItemType Directory -Path $dir -Force
        Test-UagRowLaunchSeen -State $null -RunDir $run -Name 'UAG5' | Should -BeFalse
        $failed = [pscustomobject]@{ steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'failed'; detail = 'the replacement reuses ip0' } } }
        Test-UagRowLaunchSeen -State $failed -RunDir $run -Name 'UAG5' | Should -BeFalse -Because 'the address rule, the admin SAML stop and the password gap write a deploy step failed with nothing launched'
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.prepared.ini'), "[General]`n")
        Test-UagRowLaunchSeen -State $failed -RunDir $run -Name 'UAG5' | Should -BeFalse -Because 'an apply writes the prepared INI before any child'
        Test-UagRowLaunchSeen -State ([pscustomobject]@{ child = [pscustomobject]@{ pid = 0 } }) | Should -BeTrue
        Test-UagRowLaunchSeen -State ([pscustomobject]@{ steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'running' } } }) | Should -BeTrue
        Test-UagRowLaunchSeen -State ([pscustomobject]@{ steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'ok' } } }) | Should -BeTrue
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.transcript.txt'), 'x')
        Test-UagRowLaunchSeen -State $failed -RunDir $run -Name 'UAG5' | Should -BeTrue
        Remove-Item -LiteralPath (Join-Path $dir 'UAG5NEW.transcript.txt'); [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.launch.ini'), 'x')
        Test-UagRowLaunchSeen -State $failed -RunDir $run -Name 'UAG5' | Should -BeTrue
    }
    It 'side by side: a resume whose row never launched a child refuses the running VM, as a fresh run does' {
        # A stale VM carries the Name of the row; the appliance in service is named otherwise and takes the name of the replacement.
        Set-Vms @{ 'vm-1' = @{ Name = 'UAG5'; State = 'POWERED_OFF' }; 'vm-5' = @{ Name = 'UAG5_26.09'; State = 'POWERED_ON' } }
        $plan = New-Plan 'UAG5' 'UAG5_26.09'
        $run = New-RunDir 'c1'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'the replacement reuses ip0 192.0.2.50 of the running appliance'
        $fresh = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5_26.09') -Credential $script:VcCred -SideBySide 6>$null
        @($fresh.Errors).Count | Should -Be 1
        $res = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($res.Warnings) | Should -BeNullOrEmpty
        @($res.Errors).Count | Should -Be 1 -Because 'the deploy step failed with nothing launched: no VM of this run can be under the name'
        $res.Errors[0] | Should -Match 'so no switch lets OVF Tool replace a VM which is not powered off'
        # With the launch on record the leftover counts again.
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ child = (New-ChildRecord 'UAG5_26.09') }
        $res2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($res2.Errors) | Should -BeNullOrEmpty
        $res2.Warnings[0] | Should -Match 'it is the VM left by the earlier attempt of this run'
    }
    It 'in place: only the VM a restore recorded passes, and nothing passes with no launch on record' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $plan = New-Plan 'UAG5' 'UAG5NEW'
        $run = New-RunDir 'e1'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'the admin SAML guard stopped the row'
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($look.Errors).Count | Should -Be 1
        @($look.Warnings) | Should -BeNullOrEmpty
        @($plan.OverwriteVmIds) | Should -BeNullOrEmpty
        $guardPlan = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG5NEW'; OverwriteVmIds = @($plan.OverwriteVmIds); TargetInfo = $plan.TargetInfo }
        (Test-UagInPlaceLaunchGuard -Plan $guardPlan -Context @{ VcCred = $null; AllowOverwrite = $false } -State (Get-UagState -RunDir $run -Name 'UAG5')).Ok | Should -BeFalse
        # A launch on record, but no VM recorded by a restore: still nothing passes in place.
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ child = (New-ChildRecord 'UAG5NEW') }
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($look2.Errors).Count | Should -Be 1
        # The restore recorded this VM: it passes, and no other.
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ leftoverVm = @{ id = 'vm-9'; name = 'UAG5NEW'; powerState = 'POWERED_ON' } }
        $look3 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($look3.Errors) | Should -BeNullOrEmpty
        @($plan.OverwriteVmIds) | Should -Be @('vm-9')
    }
    It 'Select-UagRedeployRows keeps a row by what its run folder shows, and none without a run folder' {
        $run = New-RunDir 'sel'
        $rowA = New-Row @{ Name = 'A' }; $rowB = New-Row @{ Name = 'B' }; $rowC = New-Row @{ Name = 'C' }
        $null = Write-UagState -RunDir $run -Row $rowA -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'stopped early'
        $null = Write-UagState -RunDir $run -Row $rowB -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ child = (New-ChildRecord 'B-NEW') }
        $null = Write-UagState -RunDir $run -Row $rowC -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ child = (New-ChildRecord 'C-NEW'); leftoverVm = @{ id = ''; name = 'C-NEW'; powerState = 'absent' } }
        $all = @{ A = 'vm-1'; B = 'vm-2'; C = 'vm-3' }
        @((Select-UagRedeployRows -Redeploy $all -RunDir $run).Keys | Sort-Object) | Should -Be @('B', 'C')
        @((Select-UagRedeployRows -Redeploy $all -RunDir $run -InPlace).Keys | Sort-Object) | Should -Be @('C') -Because 'in place the VM of a restore decides'
        (Select-UagRedeployRows -Redeploy $all -RunDir '').Count | Should -Be 0
    }
}

Describe 'a resume continues the replacement its run launched, under the name it launched' {
    It 'the child record names the VM of the launch, and the record of the verdict keeps it' {
        $plan = New-Plan 'UAG5' 'UAG5NEW'
        $run = New-RunDir 'child'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
        Save-UagChildLaunchRecord -RunDir $run -Plan $plan -New
        (Get-UagState -RunDir $run -Name 'UAG5').child.vmName | Should -Be 'UAG5NEW'
        Save-UagChildLaunchRecord -RunDir $run -Plan $plan -LaunchIni (Join-Path $run 'deploy/UAG5/UAG5NEW.launch.ini') -ProcessId 4242
        $c = (Get-UagState -RunDir $run -Name 'UAG5').child
        $c.vmName | Should -Be 'UAG5NEW'; $c.pid | Should -Be 4242
        $rec = [pscustomobject]@{ Ok = $true; Why = ''; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 6.0 }
        $null = Save-UagChildRecord -Plan $plan -Record $rec -RunDir $run
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.child.vmName | Should -Be 'UAG5NEW' -Because 'the record of the verdict replaces the child record whole and keeps the name'
        (Get-UagLaunchedVmName -State $st -RunDir $run -Name 'UAG5').Name | Should -Be 'UAG5NEW'
    }
    It 'Get-UagLaunchedVmName reads a run folder of an earlier version: the deploy step, the launch copy, the transcript, the prepared INI' {
        $run = New-RunDir 'older'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG5'; $null = New-Item -ItemType Directory -Path $dir -Force
        $child = [pscustomobject]@{ pid = 0; startedAt = '2026-11-20T10:00:00Z'; timedOut = $false; launchIni = '' }
        Get-UagLaunchedVmName -State ([pscustomobject]@{ steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'failed'; detail = 'stopped early' } } }) -RunDir $run -Name 'UAG5' | Should -BeNullOrEmpty -Because 'no launch on record: the row is not judged'
        $ok = [pscustomobject]@{ child = $child; steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'ok'; detail = 'uagdeploy.ps1 reported success for VM UAG5NEW after 6.0 min (ovftool finished); the verification decides whether the appliance is deployed' } } }
        $n = Get-UagLaunchedVmName -State $ok -RunDir $run -Name 'UAG5'
        $n.Name | Should -Be 'UAG5NEW'; $n.Exact | Should -BeTrue; $n.Source | Should -Be 'the deploy step of its state file'
        $back = [pscustomobject]@{ child = $child; steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'failed'; detail = "set back by the restore: the replacement 'UAG5NEW' was deployed, but its verification failed and the old VM is powered on again" } } }
        (Get-UagLaunchedVmName -State $back -RunDir $run -Name 'UAG5').Name | Should -Be 'UAG5NEW'
        $copy = [pscustomobject]@{ child = [pscustomobject]@{ pid = 0; launchIni = '/tmp/uag-launchcopy-0123/UAG5NEW.launch.ini' }; steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'running'; detail = 'launch pending' } } }
        $n2 = Get-UagLaunchedVmName -State $copy -RunDir $run -Name 'UAG5'
        $n2.Name | Should -Be 'UAG5NEW'; $n2.Exact | Should -BeFalse
        $bare = [pscustomobject]@{ child = $child; steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = 'failed'; detail = 'judged after an interrupted run' } } }
        Get-UagLaunchedVmName -State $bare -RunDir $run -Name 'UAG5' | Should -BeNullOrEmpty -Because 'a launch with no name on record is not judged'
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.prepared.ini'), "[General]`n")
        (Get-UagLaunchedVmName -State $bare -RunDir $run -Name 'UAG5').Source | Should -Be 'its prepared INI under deploy/UAG5/'
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.transcript.txt'), 'x')
        (Get-UagLaunchedVmName -State $bare -RunDir $run -Name 'UAG5').Source | Should -Be 'its transcript under deploy/UAG5/'
    }
    It 'Get-UagLaunchedNameProblem refuses another name in the words of the changed Fqdn, and passes the same one' {
        $was = [pscustomobject]@{ Name = 'UAG5NEW'; Exact = $true; Source = 'the child record of its state file' }
        Get-UagLaunchedNameProblem -Launched $was -Plan (New-NPlan 'UAG5' 'UAG5NEW') | Should -Be ''
        Get-UagLaunchedNameProblem -Launched $null -Plan (New-NPlan 'UAG5' 'UAG5B') | Should -Be ''
        Get-UagLaunchedNameProblem -Launched $was -Plan (New-NPlan 'UAG5' 'UAG5B') |
            Should -BeExactly "the VM name of the replacement of this row changed since the run launched it: it was 'UAG5NEW' (the child record of its state file) and is 'UAG5B' now. A resume continues the replacement its run deployed, and finds it by this name. Put the name back (the NewName column, or name= of the INI), or start a new run"
        Get-UagLaunchedNameProblem -Launched $was -Plan (New-NPlan 'UAG5' 'uag5new') | Should -Match "it was 'UAG5NEW'" -Because 'a change of letter case is a change'
        $token = [pscustomobject]@{ Name = 'UAG5_NEW'; Exact = $false; Source = 'its transcript under deploy/UAG5/' }
        Get-UagLaunchedNameProblem -Launched $token -Plan (New-NPlan 'UAG5' 'UAG5:NEW') | Should -Be '' -Because 'a name known by its file token compares with the file token of the name'
    }
    It 'a refusal advising another name says a resume cannot take one for a row launched already' {
        $clause = "; not on this resume, since the run launched the replacement of this row as 'UAG6' already: another name needs a new run"
        Get-UagLaunchedNameClause | Should -Be ''
        Get-UagLaunchedNameClause -Launched 'UAG6' | Should -BeExactly $clause
        $rows = @((New-Row @{ Name = 'UAG5'; Line = 2 }), (New-Row @{ Name = 'UAG6'; Line = 3; Fqdn = 'uag6-adm.example.test' }))
        $plans = @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG6NEW'))
        (Get-UagCycleRowConflicts -Rows $rows -Plans $plans).Errors[0] | Should -Not -Match 'not on this resume'
        (Get-UagCycleRowConflicts -Rows $rows -Plans $plans -Launched @{ UAG5 = 'UAG6' }).Errors[0] | Should -Match ([regex]::Escape("a name of its own for the replacement (the NewName column, or name= of its INI$clause)"))
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan (New-NPlan 'UAG5' 'UAG5') -Launched 'UAG6' | Should -Match ([regex]::Escape("Give the replacement a name of its own (the NewName column, or name= of its INI$clause), or name the old VM"))
        $hit = Get-UagSideBySideHitProblem -Message 'M' -VcHost 'vcenter.example.test' -VcKey 'vcenter.example.test:443' -Hits @([pscustomobject]@{ vm = 'vm-9'; name = 'X'; power_state = 'POWERED_ON' }) -RowName 'UAG5' -Launched 'UAG6'
        $hit | Should -Match ([regex]::Escape("Give the replacement a name of its own (the NewName column, or name= of its INI$clause); or, when the VM is no appliance of the workbook"))
        Get-UagInPlaceHitProblem -Message 'M' -Hits @([pscustomobject]@{ vm = 'vm-9'; name = 'X'; power_state = 'POWERED_ON' }) -Launched 'UAG6' | Should -Match ([regex]::Escape("or give the replacement another name (the NewName column, or name= of its INI$clause)") + '$')
    }
}

Describe 'rows sharing one INI are named in the messages of the vCenter lookup' {
    It 'labels each plan of a shared INI with its row for the time of the lookup, and puts the labels back' {
        # Two plans of one INI, as two rows of a template give them (here without the preparation, so both name the VM of the INI).
        Set-Vms @{ 'vm-8' = @{ Name = 'TEMPLATE'; State = 'POWERED_OFF' } }
        $p = Write-Ini 'template.ini' (Get-IniText 'TEMPLATE')
        $plans = @(foreach ($n in 'NEWA', 'NEWB') { Get-UagDeployPlan -Row (New-Row @{ Name = $n; Line = $(if ($n -eq 'NEWA') { 2 } else { 3 }); IniFile = 'template.ini'; Fqdn = "$($n.ToLowerInvariant()).example.test" }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09' })
        @($plans | ForEach-Object { $_.Label }) | Should -Be @('template.ini', 'template.ini')
        $look = Invoke-UagVCenterLookup -Plans $plans -Credential $script:VcCred 6>$null
        $tail = "a VM named 'TEMPLATE' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. Use a new name, or pass -AllowOverwrite."
        @($look.Errors) | Should -Be @("[template.ini (row NEWA)] $tail", "[template.ini (row NEWB)] $tail")
        @($plans | ForEach-Object { $_.Label }) | Should -Be @('template.ini', 'template.ini') -Because 'the plan table and the child windows name the INI as before'
        $one = Invoke-UagVCenterLookup -Plans @($plans[0]) -Credential $script:VcCred 6>$null
        $one.Errors[0] | Should -Match '^\[template\.ini\] ' -Because 'an INI of one row needs no row in its label'
    }
}

Describe 'End to end (dry runs, resumes and runs stopped before a launch; one Deploy test launches the stand-in child)' {
    BeforeAll {
        $script:EPkg = New-E2EPackage 'pkg-e2e'
        $script:EIni = Join-Path $script:Work 'eini'; $null = New-Item -ItemType Directory -Path $script:EIni -Force
        [IO.File]::WriteAllText((Join-Path $script:EIni 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $script:EIni 'ip6.ini'), (Get-IniText 'UAG6NEW' -Ip0 '192.0.2.60' -Ip1 '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:EIni 'sbs5.ini'), (Get-IniText 'UAG5NEW'))
        $script:EOut = Join-Path $script:Work 'out-e2e'
        function Invoke-E([string]$Leaf, [string]$Rows, [string]$More = '', [string]$Extra = '', [string]$Mode = 'Cycle', [string]$Head = $script:CsvHead) {
            return (Invoke-Run -Csv (Write-Csv $Leaf $Rows $Head) -Pkg $script:EPkg -IniDir $script:EIni -Out $script:EOut -Mode $Mode -More $More -Extra $Extra)
        }
    }
    It 'in place with -AllowOverwrite, the name of a running VM of a row not enabled stops the dry run' {
        $r = Invoke-E 'a.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,N,UAG6NEW,`n" '-InPlace -AllowOverwrite'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("[ip5.ini] a VM named 'UAG6' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. In place the cycle shuts down one VM for this row, its old VM, and this is another VM which is not powered off"))
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
        $flat | Should -Not -Match '\(-AllowOverwrite given\)'
        # The other row enabled and left out by -Only, its VM named otherwise in vCenter than in the workbook.
        $b = Invoke-E 'b.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,uag6-orig,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,UAG6NEW,`n" '-InPlace -AllowOverwrite -Only UAG5' "`$global:VmNames['vm-6'] = 'uag6-orig'"
        $b.ExitCode | Should -Be 1 -Because $b.Output
        Flat $b.Lines | Should -Match ([regex]::Escape("a VM named 'uag6-orig' exists in vCenter vcenter.example.test (power state POWERED_ON)") + '.*So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row')
        # Powered off, the same VM is replaced with -AllowOverwrite, and the plan says so.
        $c = Invoke-E 'a.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,N,UAG6NEW,`n" '-InPlace -AllowOverwrite' "`$global:Power['vm-6'] = 'POWERED_OFF'"
        $c.ExitCode | Should -Be 0 -Because $c.Output
        Flat $c.Lines | Should -Match ([regex]::Escape("a VM named 'UAG6' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it (-AllowOverwrite given)"))
    }
    It 'a VM which takes the name after the dry run stops the row before its old appliance is shut down' {
        # The VM appears while the row exports (after the pre-flight of the same process); the shutdown step meets it first.
        $appear = "`$global:OrigIwr = (Get-Item 'function:\Invoke-WebRequest').ScriptBlock`n" +
                  "function global:Invoke-WebRequest {`n" +
                  "    param(`$Uri, `$Method = 'GET', `$Headers, `$Body, `$ContentType, `$MaximumRedirection, `$TimeoutSec, `$ErrorAction, `$UseBasicParsing, `$SkipCertificateCheck, `$SkipHttpErrorCheck)`n" +
                  "    if (`"`$Uri`" -match 'uag5-adm\.example\.test:9443/rest/v1/config/settings') { `$global:VmNames['vm-9'] = 'UAG5NEW'; `$global:Power['vm-9'] = 'POWERED_ON' }`n" +
                  "    & `$global:OrigIwr @PSBoundParameters`n}"
        $out = Join-Path $script:Work 'out-h1b'
        $calls = Join-Path $script:Work 'calls-h1b.txt'
        $csv = Write-Csv 'h1b.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`n"
        $r = Invoke-Run -Csv $csv -Pkg $script:EPkg -IniDir $script:EIni -Out $out -Extra $appear -More "-InPlace -Apply -Force -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$calls'; `"POWER-AFTER vm-5=`$(`$global:Power['vm-5'])`""
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("[not shut down] not shut down: the guard before the launch would stop 'UAG5NEW' (a VM holds its name), so the old appliance 'UAG5' keeps serving"))
        $flat | Should -Match ([regex]::Escape("[FAILED] UAG5NEW: not launched: a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (vm-9 POWERED_ON)"))
        $flat | Should -Match 'Seen before the shutdown of the old appliance, which was not shut down and keeps serving'
        $flat | Should -Match 'POWER-AFTER vm-5=POWERED_ON'
        @(Get-Content $calls | Where-Object { $_ -match 'power\?action=|guest/power' }) | Should -BeNullOrEmpty -Because 'nothing is shut down, so nothing is powered on again'
        Test-Path (Join-Path $script:EPkg 'log-UAG5NEW.txt') | Should -BeFalse -Because 'no child was launched'
        $st = Get-Content -Raw (Join-Path (Get-LastRun $out) 'state/UAG5.json') | ConvertFrom-Json -Depth 20
        $st.steps.shutdown.result | Should -Be 'skipped'; $st.steps.guard.result | Should -Be 'failed'
        $st.steps.PSObject.Properties['restore'] | Should -BeNullOrEmpty
        $flat | Should -Match 'UAG5: failed at guard'
    }
    It 'side by side under -NoVCenterCheck, the name of a row not enabled, and the NewName of a row left out, stop the dry run' {
        $d = Invoke-E 'd.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,N,UAG6NEW,`n" '-NoVCenterCheck'
        $d.ExitCode | Should -Be 1 -Because $d.Output
        $flat = Flat $d.Lines
        $flat | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG6', which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not, by its VmName, else its Name, and by the name of its deployment (a filled NewName, else name= of its INI)."))
        $flat | Should -Match ([regex]::Escape('or the run without -NoVCenterCheck, where vCenter decides'))
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $f = Invoke-E 'f2.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG6NEW,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,UAG6NEW,`n" '-NoVCenterCheck -Only UAG5'
        $f.ExitCode | Should -Be 1 -Because $f.Output
        Flat $f.Lines | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG6NEW', which the workbook names as the VM of row 3 [UAG6] ('UAG6NEW' in its NewName column, the name it gives the VM of its deployment)."))
        Test-Path (Join-Path $script:EOut 'runs') | Should -BeFalse
    }
    It 'the row of the new appliance itself is refused with the ways on' {
        $r = Invoke-E 'two.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG5NEW,`nuag5new.example.test,UAG5NEW,Prod,9443,,Y,,`n" '-Only UAG5'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG5NEW', which the workbook names as the VM of row 3 [UAG5NEW] ('UAG5NEW' in its Name, VmName being blank). This row is enabled and not selected in this run"))
        $flat | Should -Match ([regex]::Escape('or, when row 3 describes the appliance this cycle creates, its row left not enabled until the cycle is done'))
        $flat | Should -Not -Match 'which keeps serving: the row is enabled'
    }
    It 'two rows on one template INI: the error names its row, and the warning is filed under its row' {
        [IO.File]::WriteAllText((Join-Path $script:EIni 'template.ini'), (Get-IniText 'TEMPLATE'))
        $folders = "`$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) }"
        $head = "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName,[General] ip0,[General] ip1,[General] folder,[General] target`n"
        $r = Invoke-E 't1.csv' "newa.example.test,NEWA,Prod,9443,template.ini,Y,NEWA-VM,,192.0.2.71,198.51.100.71,Prod/Missing,`nnewb.example.test,NEWB,Prod,9443,template.ini,Y,NEWB-VM,,192.0.2.72,198.51.100.72,Prod/UAG,`n" '' $folders 'Deploy' $head
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("[template.ini (row NEWA)] [General] folder 'Prod/Missing' is not in vCenter vcenter.example.test"))
        $t9 = 'vi://administrator%40vsphere.local@vcenter.example.test/DC%20Nine/host/Cluster%20B'
        $w = Invoke-E 't2.csv' "newa.example.test,NEWA,Prod,9443,template.ini,Y,NEWA-VM,,192.0.2.71,198.51.100.71,Prod/UAG,$t9`nnewb.example.test,NEWB,Prod,9443,template.ini,Y,NEWB-VM,,192.0.2.72,198.51.100.72,Prod/UAG,`n" '' $folders 'Deploy' $head
        $w.ExitCode | Should -Be 0 -Because $w.Output
        $flat = Flat $w.Lines
        $flat | Should -Match ([regex]::Escape("NEWA [warn] [General] folder 'Prod/UAG' could not be checked in vCenter vcenter.example.test: no datacenter named 'DC Nine' is listed"))
        $flat | Should -Not -Match ([regex]::Escape("NEWB [warn] [General] folder"))
    }
    It 'a row stopped before any launch, then a VM under the name of its replacement: the resume refuses it as a fresh run does' {
        # The replacement reuses ip0 of the old appliance: the first run stops after its export, at the address rule. No child is launched.
        [IO.File]::WriteAllText((Join-Path $script:EIni 'clash5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.31'))
        $out = Join-Path $script:Work 'out-h3'
        $csv = Write-Csv 'h3.csv' "uag5-adm.example.test,UAG5,Prod,9443,clash5.ini,Y,,`n"
        $r = Invoke-Run -Csv $csv -Pkg $script:EPkg -IniDir $script:EIni -Out $out -More '-Apply -Force -RootPassword $root -AdminPassword $admin'
        Flat $r.Lines | Should -Match '\[FAILED\] the replacement reuses ip0 192\.0\.2\.50'
        Test-Path (Join-Path $script:EPkg 'log-UAG5NEW.txt') | Should -BeFalse -Because 'no child was launched'
        $run = Get-LastRun $out
        $st = Get-Content -Raw (Join-Path $run 'state/UAG5.json') | ConvertFrom-Json
        $st.steps.deploy.result | Should -Be 'failed'; $st.PSObject.Properties['child'] | Should -BeNullOrEmpty
        # The INI is corrected; meanwhile a VM named UAG5NEW runs in vCenter, which this run did not make.
        [IO.File]::WriteAllText((Join-Path $script:EIni 'clash5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.31' -Ip1 '198.51.100.31'))
        $res = Invoke-Resume -Run $run -Pkg $script:EPkg -Extra "`$global:VmNames['vm-9'] = 'UAG5NEW'; `$global:Power['vm-9'] = 'POWERED_ON'"
        $res.ExitCode | Should -Be 1 -Because $res.Output
        $flat = Flat $res.Lines
        $flat | Should -Not -Match 'it is the VM left by the earlier attempt of this run'
        $flat | Should -Match 'so no switch lets OVF Tool replace a VM which is not powered off'
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
    }
    It 'a Deploy run records the VM name of its launch in the child record, and its resume refuses another name' {
        # The stand-in package fails the child of a VM named UAGFAIL at once: a launch with nothing to wait for.
        $pkg = New-E2EPackage 'pkg-dep'
        [IO.File]::WriteAllText((Join-Path $script:EIni 'fail.ini'), (Get-IniText 'UAGFAIL' -Ip0 '192.0.2.31' -Ip1 '198.51.100.31'))
        $out = Join-Path $script:Work 'out-h2d'
        $csv = Write-Csv 'h2d.csv' "uagfail.example.test,UAGFAIL,Prod,9443,fail.ini,Y,,`n"
        $r = Invoke-Run -Csv $csv -Pkg $pkg -IniDir $script:EIni -Out $out -Mode 'Deploy' -More '-Apply -Force -RootPassword $root -AdminPassword $admin'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match '\[FAILED\] UAGFAIL'
        $run = Get-LastRun $out
        $st = Get-Content -Raw (Join-Path $run 'state/UAGFAIL.json') | ConvertFrom-Json -Depth 20
        $st.steps.deploy.result | Should -Be 'failed'
        $st.child.vmName | Should -Be 'UAGFAIL' -Because 'every launch records the VM it is for'
        $null = Write-Csv 'h2d.csv' "uagfail.example.test,UAGFAIL,Prod,9443,fail.ini,Y,UAGOTHER,`n"
        $a = Invoke-Resume -Run $run -Pkg $pkg -More "-UagDeployScript '$pkg/uagdeploy.ps1'"
        $a.ExitCode | Should -Be 1 -Because $a.Output
        Flat $a.Lines | Should -Match ([regex]::Escape("row 2 [UAGFAIL]: the VM name of the replacement of this row changed since the run launched it: it was 'UAGFAIL' (the child record of its state file) and is 'UAGOTHER' now."))
        $null = Write-Csv 'h2d.csv' "uagfail.example.test,UAGFAIL,Prod,9443,fail.ini,Y,,`n"
        $b = Invoke-Resume -Run $run -Pkg $pkg -More "-UagDeployScript '$pkg/uagdeploy.ps1'"
        $b.ExitCode | Should -Be 0 -Because $b.Output
        Flat $b.Lines | Should -Match 'DRY RUN: nothing was created'
    }
    It 'in place, a NewName changed before a resume is refused before anything is done, and no VM is powered' {
        # Run 1: export and shutdown of UAG5 (vm-5); a VM takes the name after the shutdown, the guard stops the launch and the old VM is put back.
        $out = Join-Path $script:Work 'out-h2'
        $csv = Write-Csv 'h2.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`n"
        $r = Invoke-Run -Csv $csv -Pkg $script:EPkg -IniDir $script:EIni -Out $out -More '-InPlace -Apply -Force -RootPassword $root -AdminPassword $admin' -Extra "`$global:AppearAfterShutdown = @{ 'vm-9' = 'UAG5NEW' }"
        Flat $r.Lines | Should -Match "not launched: a VM named 'UAG5NEW' exists in vCenter"
        Test-Path (Join-Path $script:EPkg 'log-UAG5NEW.txt') | Should -BeFalse -Because 'no child was launched'
        $run = Get-LastRun $out
        $sp = Join-Path $run 'state/UAG5.json'
        # The state of a row whose child succeeded and whose verification failed, as a run of 0.11.5 leaves it (the two step
        # records and the child record are written here; the export, the record oldVm and the manifest are of the run).
        $st = Get-Content -Raw $sp | ConvertFrom-Json -Depth 20
        $now = (Get-Date).ToString('o')
        $steps = [ordered]@{}
        foreach ($p in $st.steps.PSObject.Properties) { if ($p.Name -notin 'guard', 'restore') { $steps[$p.Name] = $p.Value } }
        $steps['deploy'] = [pscustomobject]@{ result = 'ok'; at = $now; detail = 'uagdeploy.ps1 reported success for VM UAG5NEW after 6.0 min (ovftool finished); the verification decides whether the appliance is deployed'; files = @() }
        $steps['verify'] = [pscustomobject]@{ result = 'failed'; at = $now; detail = 'the browser sign-in was not finished'; files = @() }
        $st.steps = [pscustomobject]$steps
        $st.state = 'failed'
        if ($st.PSObject.Properties['leftoverVm']) { $st.PSObject.Properties.Remove('leftoverVm') }
        $st | Add-Member -NotePropertyName child -NotePropertyValue ([pscustomobject]@{ pid = 0; startedAt = $now; timedOut = $false; launchIni = '' }) -Force
        [IO.File]::WriteAllText($sp, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        # vCenter now: vm-5 off (shut down by the run), the replacement UAG5NEW running as vm-55.
        $vcNow = "`$global:Power['vm-5'] = 'POWERED_OFF'; `$global:VmNames['vm-55'] = 'UAG5NEW'; `$global:Power['vm-55'] = 'POWERED_ON'"
        $refusal = "row 2 [UAG5]: the VM name of the replacement of this row changed since the run launched it: it was 'UAG5NEW' (the deploy step of its state file) and is 'UAG5B' now. A resume continues the replacement its run deployed, and finds it by this name. Put the name back (the NewName column, or name= of the INI), or start a new run"
        # The NewName cell of the row is changed to UAG5B.
        $null = Write-Csv 'h2.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,UAG5B,`n"
        $a = Invoke-Resume -Run $run -Pkg $script:EPkg -Extra $vcNow
        $a.ExitCode | Should -Be 1 -Because $a.Output
        Flat $a.Lines | Should -Match ([regex]::Escape($refusal))
        Flat $a.Lines | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $calls = Join-Path $script:Work 'calls-h2.txt'
        $b = Invoke-Resume -Run $run -Pkg $script:EPkg -Extra $vcNow -More "-Apply -Force -AdminPassword `$admin; `$global:Calls | Out-File '$calls'; `"POWER-AFTER vm-5=`$(`$global:Power['vm-5']) vm-55=`$(`$global:Power['vm-55'])`""
        $b.ExitCode | Should -Be 1 -Because $b.Output
        Flat $b.Lines | Should -Match ([regex]::Escape($refusal))
        Flat $b.Lines | Should -Match 'POWER-AFTER vm-5=POWERED_OFF vm-55=POWERED_ON' -Because 'the old VM is never powered on beside the running replacement'
        Flat $b.Lines | Should -Not -Match "the replacement 'UAG5B' is not in vCenter"
        @(Get-Content $calls | Where-Object { $_ -match 'power\?action=|guest/power' }) | Should -BeNullOrEmpty
        (Get-Content -Raw $sp | ConvertFrom-Json -Depth 20).steps.deploy.result | Should -Be 'ok' -Because 'nothing was done: the state is as the run left it'
        # The same guard for a changed name= of an INI with no prepared INI.
        $null = Write-Csv 'h2.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`n"
        [IO.File]::WriteAllText((Join-Path $script:EIni 'ip5.ini'), (Get-IniText 'UAG5C' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        $c = Invoke-Resume -Run $run -Pkg $script:EPkg -Extra $vcNow
        $c.ExitCode | Should -Be 1 -Because $c.Output
        Flat $c.Lines | Should -Match ([regex]::Escape("it was 'UAG5NEW' (the deploy step of its state file) and is 'UAG5C' now"))
        # The name put back: the resume goes on to its plan.
        [IO.File]::WriteAllText((Join-Path $script:EIni 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        $d = Invoke-Resume -Run $run -Pkg $script:EPkg -Extra $vcNow
        $d.ExitCode | Should -Be 0 -Because $d.Output
        Flat $d.Lines | Should -Match 'DRY RUN: nothing was created'
    }
}

# ---- Further cases ----
# A launch which could not start is no launch. Under -NoVCenterCheck the name=
# of the INI of a row outside the selection counts when its NewName cell is
# blank, and the texts name the rows the workbook import reads. With the lookup
# on, an enabled row sharing its Name with a selected row counts. The second
# way on names the cell of the match. With -RenameOld there is no advice of
# -AllowOverwrite. The header of this file and the title of the end-to-end
# section say which test launches the stand-in child.
Describe 'a launch which could not start is no launch (Test-UagRowLaunchSeen, the three handlers)' {
    BeforeAll {
        function New-St([hashtable]$Child, [string]$Result, [string]$Detail) {
            return [pscustomobject]@{ child = $(if ($Child) { [pscustomobject]$Child } else { $null }); steps = [pscustomobject]@{ deploy = [pscustomobject]@{ result = $Result; detail = $Detail } } }
        }
        $script:ARec = @{ pid = 0; startedAt = '2026-11-24T10:00:00Z'; timedOut = $false; launchIni = ''; vmName = 'UAG5NEW' }
        $script:AMarked = @{ pid = 0; startedAt = '2026-11-24T10:00:00Z'; timedOut = $false; launchIni = ''; vmName = 'UAG5NEW'; started = $false }
        $script:AWhy = 'no folder restricted to the current user for the launch copy with the vCenter password'
    }
    It 'does not count the child record beside the words of a failed start, nor a marked record; a child which ran still counts' {
        Get-UagLaunchNotStartedLead | Should -BeExactly 'could not start'
        # A run folder of an earlier version: no mark, the words of the three handlers in the deploy step.
        foreach ($d in "could not start: $($script:AWhy)", "could not start the child: $($script:AWhy)", 'could not start: launch not confirmed. Transcript: /x/UAG5NEW.transcript.txt') {
            $old = New-St $script:ARec 'failed' $d
            Test-UagChildNotStarted -State $old | Should -BeTrue -Because $d
            Test-UagRowLaunchSeen -State $old | Should -BeFalse -Because $d
            Get-UagLaunchedVmName -State $old | Should -BeNullOrEmpty -Because 'no VM was launched under this name'
        }
        # The mark stays when a later early stop of the row rewrote the deploy step.
        $later = New-St $script:AMarked 'failed' 'the replacement reuses ip0 192.0.2.50 of the running appliance'
        Test-UagRowLaunchSeen -State $later | Should -BeFalse -Because 'the record is marked: it describes no child'
        (New-St $script:ARec 'failed' 'the replacement reuses ip0 192.0.2.50 of the running appliance') | ForEach-Object { Test-UagRowLaunchSeen -State $_ } | Should -BeTrue -Because 'an unmarked record beside another detail is the record of a launch'
        # A child which ran and failed, a child in flight and a child which reported success count, as before.
        Test-UagRowLaunchSeen -State (New-St $script:ARec 'failed' 'uagdeploy.ps1 ended with exit code 1. Transcript: /x/UAG5NEW.transcript.txt') | Should -BeTrue
        Test-UagRowLaunchSeen -State (New-St $script:ARec 'running' 'launch pending') | Should -BeTrue
        Test-UagRowLaunchSeen -State (New-St $null 'ok' 'reported success') | Should -BeTrue
        Test-UagChildNotStarted -State (New-St $null 'failed' "could not start: $($script:AWhy)") | Should -BeFalse -Because 'no child record, nothing to judge'
    }
    It 'a transcript or a launch copy under deploy/Name/, the signs of an earlier real launch, still count' {
        $run = New-RunDir 'nostart'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG5'; $null = New-Item -ItemType Directory -Path $dir -Force
        $st = New-St $script:AMarked 'failed' "could not start: $($script:AWhy)"
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeFalse
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.prepared.ini'), "[General]`n")
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeFalse -Because 'an apply writes the prepared INI before any child'
        [IO.File]::WriteAllText((Join-Path $dir 'UAG5OLDER.transcript.txt'), 'x')
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeTrue
        $n = Get-UagLaunchedVmName -State $st -RunDir $run -Name 'UAG5'
        $n.Name | Should -Be 'UAG5OLDER' -Because 'the record of the failed start names no launched VM; the transcript of the earlier launch does'
        $n.Source | Should -Be 'its transcript under deploy/UAG5/'
        Remove-Item -LiteralPath (Join-Path $dir 'UAG5OLDER.transcript.txt'); [IO.File]::WriteAllText((Join-Path $dir 'UAG5NEW.launch.ini'), 'x')
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeTrue
    }
    It 'the serial child of Deploy: the handler writes the words of the one place and marks the record' {
        function Invoke-UagDeployChild { param($Plan, [hashtable]$Context, [string]$Dir) throw $script:AWhy }
        $plan = New-Plan 'UAG5' 'UAG5NEW'; $run = New-RunDir 'a-dep'
        $rows = . { Invoke-UagDeployRow -Plan $plan -Context @{ RunDir = $run } -SkipChild $false -SkipVerify $false } 6>$null 3>$null
        (StepsOf $rows) | Should -Be @('deploy:failed')
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.steps.deploy.detail | Should -BeExactly "could not start the child: $($script:AWhy)"
        $st.child.started | Should -BeFalse; $st.child.started | Should -BeOfType [bool]
        $st.child.vmName | Should -Be 'UAG5NEW' -Because 'the record is kept whole'
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeFalse
        Get-UagLaunchedVmName -State $st -RunDir $run -Name 'UAG5' | Should -BeNullOrEmpty -Because 'a resume refuses no name for a row never launched'
    }
    It 'a window of Deploy: the record of a failed start carries NotStarted, and Save-UagChildRecord marks the child record' {
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle) throw $script:AWhy }
        $plan = New-Plan 'UAG5' 'UAG5NEW'; $run = New-RunDir 'a-win'
        $recs = @(. { Invoke-UagDeployWindows -Plans @($plan) -Context @{ RunDir = $run; ChildTimeoutMinutes = 5; DeployDir = $script:Pkg } -ThrottleLimit 1 } 6>$null 3>$null)
        $recs.Count | Should -Be 1
        $recs[0].Why | Should -BeExactly "could not start: $($script:AWhy)"
        $recs[0].NotStarted | Should -BeTrue
        $null = Save-UagChildRecord -Plan $recs[0].Plan -Record $recs[0] -RunDir $run
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.steps.deploy.detail | Should -Match ('^' + [regex]::Escape("could not start: $($script:AWhy). Transcript: "))
        $st.child.started | Should -BeFalse; $st.child.started | Should -BeOfType [bool]
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeFalse
        # The verdict of a child which ran marks nothing.
        $null = Save-UagChildRecord -Plan $plan -Record ([pscustomobject]@{ Ok = $false; Why = 'uagdeploy.ps1 ended with exit code 1'; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1 }) -RunDir $run
        (Get-UagState -RunDir $run -Name 'UAG5').child.PSObject.Properties['started'] | Should -BeNullOrEmpty
    }
    It 'the cycle: the handler marks the record, a later early stop leaves the mark, and a resume side by side refuses a running VM under the name' {
        function Invoke-UagCycleStage { param([hashtable]$State, $Plan, [string]$Stage) }
        function Invoke-UagDeployChild { param($Plan, [hashtable]$Context, [string]$Dir) throw $script:AWhy }
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $plan = New-Plan 'UAG5' 'UAG5NEW'; $run = New-RunDir 'a-cyc'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
        $state = @{ Context = @{ RunDir = $run; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; Total = 1; DeployDir = $script:Pkg }; InPlace = $false; Windows = $false; LaunchesStopped = $false; Resuming = $false
                    Rows = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{}; Running = [System.Collections.Generic.List[object]]::new()
                    Block = [pscustomobject]@{ Index = 1; Members = @($plan) } }
        $null = . { Invoke-UagCycleTopUp -State $state -Plan $plan } 6>&1 3>&1
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.deploy.detail | Should -BeExactly "could not start: $($script:AWhy)"
        $st.child.started | Should -BeFalse; $st.child.vmName | Should -Be 'UAG5NEW'
        $state.Outcomes['UAG5'] | Should -Be 'failed'
        Test-UagRowLaunchSeen -State $st -RunDir $run -Name 'UAG5' | Should -BeFalse
        $fresh = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -SideBySide 6>$null
        $res = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($res.Warnings) | Should -BeNullOrEmpty -Because 'no child ran: no VM under the name is a VM of the earlier attempt'
        @($res.Errors) | Should -Be @($fresh.Errors) -Because 'the resume refuses the running VM as a fresh run does'
        $res.Errors[0] | Should -Match 'so no switch lets OVF Tool replace a VM which is not powered off'
        # A later resume stopped early (the address rule): the deploy step is rewritten, the mark stays.
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'the replacement reuses ip0 192.0.2.50 of the running appliance'
        Test-UagRowLaunchSeen -State (Get-UagState -RunDir $run -Name 'UAG5') -RunDir $run -Name 'UAG5' | Should -BeFalse
        @((Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null).Errors).Count | Should -Be 1
        # The next launch writes a new record, with no mark: it counts.
        Save-UagChildLaunchRecord -RunDir $run -Plan $plan -New
        Test-UagRowLaunchSeen -State (Get-UagState -RunDir $run -Name 'UAG5') -RunDir $run -Name 'UAG5' | Should -BeTrue
    }
}

Describe 'End to end: a resume after a launch which could not start (dry runs and resumes, no child is launched)' {
    It 'refuses a running VM under the name as a fresh run does, and takes a new name for a row never launched' {
        $pkg = New-E2EPackage 'pkg-a'
        $ini = Join-Path $script:Work 'aini'; $null = New-Item -ItemType Directory -Path $ini -Force
        # Run 1 stops after its export, at the address rule: no child, no child record.
        [IO.File]::WriteAllText((Join-Path $ini 'clash5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.31'))
        $out = Join-Path $script:Work 'out-a'
        $csv = Write-Csv 'a5.csv' "uag5-adm.example.test,UAG5,Prod,9443,clash5.ini,Y,,`n"
        $r = Invoke-Run -Csv $csv -Pkg $pkg -IniDir $ini -Out $out -More '-Apply -Force -RootPassword $root -AdminPassword $admin'
        Flat $r.Lines | Should -Match '\[FAILED\] the replacement reuses ip0 192\.0\.2\.50'
        $run = Get-LastRun $out
        $sp = Join-Path $run 'state/UAG5.json'
        # The state in the form the handler of a failed start left it in 0.11.5: the child record written before the
        # launch, with no mark, and the words of the handler (the only made-up part; nothing was launched).
        $st = Get-Content -Raw $sp | ConvertFrom-Json -Depth 20
        $st.steps.deploy.detail = 'could not start: no folder restricted to the current user for the launch copy with the vCenter password'
        $st | Add-Member -NotePropertyName child -NotePropertyValue ([pscustomobject]@{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'UAG5NEW' }) -Force
        [IO.File]::WriteAllText($sp, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        @(Get-ChildItem -Recurse -File (Join-Path $run 'deploy') -ErrorAction SilentlyContinue).Count | Should -Be 0
        Test-Path (Join-Path $pkg 'log-UAG5NEW.txt') | Should -BeFalse -Because 'no child was launched'
        # The INI is corrected; meanwhile a VM named UAG5NEW runs in vCenter, which this run did not make.
        [IO.File]::WriteAllText((Join-Path $ini 'clash5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.31' -Ip1 '198.51.100.31'))
        $vm9 = "`$global:VmNames['vm-9'] = 'UAG5NEW'; `$global:Power['vm-9'] = 'POWERED_ON'"
        $res = Invoke-Resume -Run $run -Pkg $pkg -Extra $vm9
        $res.ExitCode | Should -Be 1 -Because $res.Output
        $flat = Flat $res.Lines
        $flat | Should -Not -Match 'it is the VM left by the earlier attempt of this run'
        $flat | Should -Match 'so no switch lets OVF Tool replace a VM which is not powered off'
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
        # The same row with the mark of 0.11.6 and its deploy step rewritten by a later early stop.
        $st.steps.deploy.detail = 'the replacement reuses ip0 192.0.2.50 of the running appliance'
        $st.child | Add-Member -NotePropertyName started -NotePropertyValue $false -Force
        [IO.File]::WriteAllText($sp, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        $res2 = Invoke-Resume -Run $run -Pkg $pkg -Extra $vm9
        $res2.ExitCode | Should -Be 1 -Because $res2.Output
        Flat $res2.Lines | Should -Not -Match 'it is the VM left by the earlier attempt of this run'
        # No child ran, so no name was launched: another name for the replacement is no changed name.
        $null = Write-Csv 'a5.csv' "uag5-adm.example.test,UAG5,Prod,9443,clash5.ini,Y,UAG5B,`n"
        $res3 = Invoke-Resume -Run $run -Pkg $pkg
        $res3.ExitCode | Should -Be 0 -Because $res3.Output
        Flat $res3.Lines | Should -Not -Match 'changed since the run launched it'
        Flat $res3.Lines | Should -Match 'DRY RUN: nothing was created'
    }
}

Describe 'under -NoVCenterCheck the name= of the INI of a row outside the selection counts when its NewName cell is blank' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        $script:BCounts = 'This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not, by its VmName, else its Name, and by the name of its deployment (a filled NewName, else name= of its INI).'
        $script:BOvf = 'uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power a VM of this name off and delete it;'
        $script:BOwn = 'a name of its own for the replacement (the NewName column, or name= of its INI)'
    }
    It 'Get-UagRowIniNames reads the name of an INI by the line of its row, for a blank NewName only, and gives none for a row with no readable INI' {
        $null = Write-Ini 'b-ini8.ini' (Get-IniText 'UAG8VM')
        [IO.File]::WriteAllBytes((Join-Path $script:Work 'b-bad.ini'), [byte[]](0x5B, 0x47, 0xFF, 0xFE, 0x00, 0xD8))
        $rows = @((New-Row @{ Name = 'UAG8'; Line = 3; IniFile = 'b-ini8.ini' }), (New-Row @{ Name = 'UAG9'; Line = 4; IniFile = 'b-ini8.ini'; NewName = 'UAG9NEW' }),
                  (New-Row @{ Name = 'UAG10'; Line = 5; IniFile = 'b-missing.ini' }), (New-Row @{ Name = 'UAG11'; Line = 6; IniFile = '' }), (New-Row @{ Name = 'UAG12'; Line = 7; IniFile = 'b-bad.ini' }))
        $t = Get-UagRowIniNames -Rows $rows -IniRoot $script:Work
        @($t.Keys) | Should -Be @('3') -Because 'a filled NewName names the VM; a missing, a blank and an unreadable INI give no name, and no error'
        $t['3'] | Should -Be 'UAG8VM'
        # The file main resolved for a row (the export it deploys from) is read before its IniFile.
        $src = New-Row @{ Name = 'UAG13'; Line = 8; IniFile = '' }
        $src | Add-Member -NotePropertyName IniPath -NotePropertyValue (Join-Path $script:Work 'b-ini8.ini')
        (Get-UagRowIniNames -Rows @($src) -IniRoot $script:Work)['8'] | Should -Be 'UAG8VM'
        (Get-UagRowIniNames -Rows @() -IniRoot $script:Work).Count | Should -Be 0
    }
    It 'counts it for a row which is not enabled, in its own words' {
        $sel = @(New-CRow 'UAG5' 2)
        $off = New-CRow 'UAG8' 3 @{ Enabled = 'N'; VmName = 'uag8-old' }
        $all = @($sel) + @($off)
        $plans = @(New-NPlan 'UAG5' 'UAG8VM')
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $sel -WorkbookRows $all).Errors) | Should -BeNullOrEmpty -Because 'without the table the name of the INI is not known'
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $sel -WorkbookRows $all -IniNames @{ '3' = 'UAG8VM' }).Errors)
        $e | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG8VM', which the workbook names as the VM of row 3 [UAG8] ('UAG8VM' in name= of its INI, the name it gives the VM of its deployment). $($script:BCounts) $($script:BOvf) this is refused with or without -AllowOverwrite. The ways on: $($script:BOwn); or the cells of row 3 corrected (Name, VmName, NewName, or name= of its INI) when it describes no VM any more; or the run without -NoVCenterCheck, where vCenter decides")
        $lc = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'uag8vm') -OldVmRows $sel -WorkbookRows $all -IniNames @{ 3 = 'UAG8VM' }).Errors)
        @($lc).Count | Should -Be 1 -Because 'the names compare without regard to letter case, and a line given as a number is read too'
        $lc[0] | Should -Match ([regex]::Escape("('UAG8VM' in name= of its INI, the name it gives the VM of its deployment; names compare without regard to letter case)"))
    }
    It 'counts it for an enabled row left out of the selection, and never beside a filled NewName or with the lookup on' {
        $sel = @(New-CRow 'UAG5' 2)
        $other = New-CRow 'UAG8' 3 @{ VmName = 'uag8-old' }
        $all = @($sel) + @($other)
        $plans = @(New-NPlan 'UAG5' 'UAG8VM')
        $names = @{ '3' = 'UAG8VM' }
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all -IniNames $names).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ('^' + [regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG8VM', which the workbook names as the VM of row 3 [UAG8] ('UAG8VM' in name= of its INI, the name it gives the VM of its deployment). This row is enabled and not selected in this run"))
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -IniNames $names).Errors) | Should -BeNullOrEmpty -Because 'with the vCenter lookup on the lookup backs the rule: the name of an INI is not counted'
        $other.NewName = 'UAG8_2609'
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all -IniNames $names).Errors) | Should -BeNullOrEmpty -Because 'a filled NewName cell names the VM of the deployment; the INI is not asked'
        # A selected row is never judged by the INI of its own line, and the INI name equal to the old VM is said once.
        $own = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG5NEW') -OldVmRows $sel -WorkbookRows $sel -IniNames @{ '2' = 'UAG5NEW' }).Errors)
        $own | Should -BeNullOrEmpty
        $other.NewName = ''; $other.VmName = 'UAG8VM'
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all -IniNames $names).Errors).Count | Should -Be 1
    }
}

Describe 'End to end: under -NoVCenterCheck the name of the INI of another row stops the dry run (dry runs only)' {
    It 'for a row which is not enabled and for an enabled row left out by -Only; a workbook naming other VMs passes' {
        $pkg = New-E2EPackage 'pkg-b'
        $ini = Join-Path $script:Work 'bini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'sbs5.ini'), (Get-IniText 'UAG5NEW'))
        [IO.File]::WriteAllText((Join-Path $ini 'ini8.ini'), (Get-IniText 'UAG8VM' -Ip0 '192.0.2.80' -Ip1 '198.51.100.80'))
        $out = Join-Path $script:Work 'out-b'
        $g = Invoke-Run -Csv (Write-Csv 'bg.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG8VM,`nuag8-adm.example.test,UAG8,Prod,9443,ini8.ini,N,,uag8-old`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck'
        $g.ExitCode | Should -Be 1 -Because $g.Output
        $flat = Flat $g.Lines
        $flat | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG8VM', which the workbook names as the VM of row 3 [UAG8] ('UAG8VM' in name= of its INI, the name it gives the VM of its deployment). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names"))
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $h = Invoke-Run -Csv (Write-Csv 'bh.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG8VM,`nuag8-adm.example.test,UAG8,Prod,9443,ini8.ini,Y,,uag8-old`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck -Only UAG5'
        $h.ExitCode | Should -Be 1 -Because $h.Output
        Flat $h.Lines | Should -Match ([regex]::Escape("which the workbook names as the VM of row 3 [UAG8] ('UAG8VM' in name= of its INI, the name it gives the VM of its deployment). This row is enabled and not selected in this run"))
        # A sound workbook: the other row deploys under another name. The note of the run says what counts.
        $i = Invoke-Run -Csv (Write-Csv 'bi.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,,`nuag8-adm.example.test,UAG8,Prod,9443,ini8.ini,N,,uag8-old`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck'
        $i.ExitCode | Should -Be 0 -Because $i.Output
        Flat $i.Lines | Should -Match 'DRY RUN: nothing was created'
        Flat $i.Lines | Should -Match ([regex]::Escape('A row gives a VM its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), so these names must be the names vCenter holds.'))
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
    }
}

Describe 'End to end: under -NoVCenterCheck the texts say which rows the rule can see (dry runs only)' {
    It 'a row with neither Fqdn nor IniFile counts as one with an Fqdn does; a workbook naming no such VM passes with the two notes' {
        $pkg = New-E2EPackage 'pkg-c'
        $ini = Join-Path $script:Work 'cini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'sbs5.ini'), (Get-IniText 'UAG5NEW'))
        $out = Join-Path $script:Work 'out-c'
        # The row of UAG9 has a Name and a VmName, and neither an Fqdn nor an IniFile: a row with any filled cell is read.
        $n = Invoke-Run -Csv (Write-Csv 'cn.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,uag9-vm,`n,UAG9,Prod,9443,,N,,uag9-vm`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck -AllowOverwrite'
        $n.ExitCode | Should -Be 1 -Because $n.Output
        Flat $n.Lines | Should -Match ([regex]::Escape("which the workbook names as the VM of row 3 [UAG9] ('uag9-vm' in its VmName column)"))
        $f = Invoke-Run -Csv (Write-Csv 'cf.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,uag5-new,`n,UAG9,Prod,9443,,N,,uag9-vm`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck -AllowOverwrite'
        $f.ExitCode | Should -Be 0 -Because $f.Output
        $flat = Flat $f.Lines
        $flat | Should -Match 'DRY RUN: nothing was created'
        $flat | Should -Match ([regex]::Escape('a replacement under a name the workbook gives a VM is refused, for every row with a Name, enabled or not.'))
        $flat | Should -Match ([regex]::Escape('[note] -AllowOverwrite: without the vCenter lookup every same-named VM is replaced anyway; a cycle still refuses a replacement under a name the workbook gives a VM of any row: its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), with the switch or without it.'))
        # The same row with an Fqdn is refused in the same words.
        $d = Invoke-Run -Csv (Write-Csv 'cd.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,uag9-vm,`nuag9-adm.example.test,UAG9,Prod,9443,,N,,uag9-vm`n") -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck'
        $d.ExitCode | Should -Be 1 -Because $d.Output
        Flat $d.Lines | Should -Match ([regex]::Escape("which the workbook names as the VM of row 3 [UAG9] ('uag9-vm' in its VmName column). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not"))
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
    }
}

Describe 'with the vCenter lookup on, an enabled row outside the selection sharing its Name with a selected row counts (Get-UagCycleRowConflicts -OldVmRows)' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
    }
    It 'refuses the name of its VM, tells it apart by its line, and never counts a selected row against itself' {
        $p5 = New-CRow 'UAG5' 2
        $p6 = New-CRow 'UAG6' 3 @{ NewName = 'uag5-lab-vm' }
        $lab = New-CRow 'UAG5' 4 @{ Environment = 'Lab'; VmName = 'uag5-lab-vm' }
        $sel = @($p5, $p6)
        $all = @($p5, $p6, $lab)
        $plans = @((New-NPlan 'UAG5' 'UAG5NEW'), (New-NPlan 'UAG6' 'uag5-lab-vm'))
        foreach ($ip in @($false, $true)) {
            $e = @((Get-UagCycleRowConflicts -Rows $sel -InPlace:$ip -Plans $plans -OldVmRows $all).Errors)
            @($e).Count | Should -Be 1 -Because "in place: $ip"
            $e[0] | Should -Match ('^' + [regex]::Escape("row 3 [UAG6]: the replacement would take the VM name 'uag5-lab-vm', which the workbook names as the VM of row 4 [UAG5] ('uag5-lab-vm' in its VmName column). This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select."))
        }
        # The selected row UAG5 and the Lab row share a Name; neither the old VM of the selected row (UAG5) nor its replacement is judged against itself.
        @((Get-UagCycleRowConflicts -Rows $sel -InPlace -Plans @((New-NPlan 'UAG5' 'UAG5'), (New-NPlan 'UAG6' 'UAG6NEW')) -OldVmRows $all).Errors) | Should -BeNullOrEmpty
        # The selected rows handed over again in -OldVmRows, as main does, count once.
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @((New-NPlan 'UAG5' 'UAG5NEW'), (New-NPlan 'UAG6' 'UAG6NEW')) -OldVmRows @($all + $sel)).Errors) | Should -BeNullOrEmpty
        # A row with no line number (a caller outside main) is still told apart by its Name.
        $nl = New-CRow 'UAG5' 0 @{ Environment = 'Lab'; VmName = 'uag5-lab-vm' }; $nl.Line = ''
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows @($p5, $p6, $nl)).Errors) | Should -BeNullOrEmpty
    }
}

Describe 'End to end: in place with -AllowOverwrite, a Lab row named like a selected Prod row (dry runs only)' {
    It 'refuses the replacement under the name of its VM in the validation, and a workbook naming another VM passes' {
        $pkg = New-E2EPackage 'pkg-d'
        $ini = Join-Path $script:Work 'dini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $ini 'ip6.ini'), (Get-IniText 'UAG6NEW' -Ip0 '192.0.2.60' -Ip1 '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $ini 'lab.ini'), (Get-IniText 'LABNEW' -Ip0 '192.0.2.90' -Ip1 '198.51.100.90'))
        $out = Join-Path $script:Work 'out-d'
        $vm8 = "`$global:VmNames['vm-8'] = 'uag5-lab-vm'; `$global:Power['vm-8'] = 'POWERED_OFF'"
        $r = Invoke-Run -Csv (Write-Csv 'd-same.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,uag5-lab-vm,`nuag5lab.example.test,UAG5,Lab,9443,lab.ini,Y,,uag5-lab-vm`n") -Pkg $pkg -IniDir $ini -Out $out -More '-InPlace -AllowOverwrite -Environment Prod' -Extra $vm8
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("row 3 [UAG6]: the replacement would take the VM name 'uag5-lab-vm', which the workbook names as the VM of row 4 [UAG5] ('uag5-lab-vm' in its VmName column). This row is enabled and not selected in this run"))
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $flat | Should -Not -Match '\(-AllowOverwrite given\)'
        $c = Invoke-Run -Csv (Write-Csv 'd-ok.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,,`nuag5lab.example.test,UAG5,Lab,9443,lab.ini,Y,,uag5-lab-vm`n") -Pkg $pkg -IniDir $ini -Out $out -More '-InPlace -AllowOverwrite -Environment Prod' -Extra $vm8
        $c.ExitCode | Should -Be 0 -Because $c.Output
        Flat $c.Lines | Should -Match 'DRY RUN: nothing was created'
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
    }
}

Describe 'the second way on names the cell which lifts the refusal (Get-UagCycleRowConflicts)' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        $script:EVmCell = 'or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell'
        $script:ENewCell = 'or, when the VM of the deployment of row 3 carries another name, this name in its NewName cell;'
    }
    It 'a match in the NewName cell of the other row names its NewName cell, and the way it names lifts the refusal' {
        $sel = @(New-CRow 'UAG5' 2)
        $other = New-CRow 'UAG6' 3 @{ NewName = 'UAG6NEW' }
        $all = @($sel) + @($other)
        $plans = @(New-NPlan 'UAG5' 'UAG6NEW')
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape($script:ENewCell))
        $e[0] | Should -Not -Match ([regex]::Escape($script:EVmCell))
        $other.VmName = 'uag6-as-vcenter-names-it'
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all).Errors).Count | Should -Be 1 -Because 'the VmName cell does not lift a match in the NewName cell'
        $other.VmName = ''; $other.NewName = 'UAG6-2609'
        @((Get-UagCycleRowConflicts -Rows $sel -Plans $plans -OldVmRows $all -WorkbookRows $all).Errors) | Should -BeNullOrEmpty -Because 'the NewName cell, as the way on says'
    }
    It 'a match in name= of the INI of the other row names its NewName cell too; a match in its old VM keeps the VmName cell' {
        $sel = @(New-CRow 'UAG5' 2)
        $other = New-CRow 'UAG8' 3 @{ VmName = 'uag8-old' }
        $all = @($sel) + @($other)
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG8VM') -OldVmRows $all -WorkbookRows $all -IniNames @{ '3' = 'UAG8VM' }).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape("('UAG8VM' in name= of its INI, the name it gives the VM of its deployment)"))
        $e[0] | Should -Match ([regex]::Escape($script:ENewCell))
        $other.NewName = 'UAG8-2609'
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG8VM') -OldVmRows $all -WorkbookRows $all -IniNames @{ '3' = 'UAG8VM' }).Errors) | Should -BeNullOrEmpty -Because 'a filled NewName cell names the VM of the deployment'
        $old = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'uag8-old') -OldVmRows $all -WorkbookRows $all).Errors)
        @($old).Count | Should -Be 1
        $old[0] | Should -Match ([regex]::Escape("('uag8-old' in its VmName column)"))
        $old[0] | Should -Match ([regex]::Escape($script:EVmCell))
    }
}

Describe 'in a run with -RenameOld the early stop and the guard before the launch advise no -AllowOverwrite' {
    BeforeAll {
        $script:FRen = 'It is not a VM this run made or was told to replace: rename or remove it in vCenter; then -Resume'
        $script:FVc = [pscustomobject]@{ VcHost = 'vcenter.example.test'; Port = 443; Token = 'tok-h' }
        function New-FPlan([string]$VmName) { return [pscustomobject]@{ Name = 'UAG5'; VmName = $VmName; OverwriteVmIds = @(); TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443 } } }
    }
    It 'the early stop: a running VM in the way, with -RenameOld and without it' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5-old'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5'; State = 'POWERED_ON' } }
        $d = Get-UagEarlyGuardStop -Plan (New-FPlan 'UAG5') -Context @{ RenameOld = $true } -Vc $script:FVc -OldVmId 'vm-5' -State $null
        $d | Should -BeExactly "not launched: a VM named 'UAG5' exists in vCenter vcenter.example.test (vm-9 POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $($script:FRen). Seen before the shutdown of the old appliance, which was not shut down and keeps serving"
        $d | Should -Not -Match 'AllowOverwrite'
        $n = Get-UagEarlyGuardStop -Plan (New-FPlan 'UAG5') -Context @{ RenameOld = $false } -Vc $script:FVc -OldVmId 'vm-5' -State $null
        $n | Should -Match ([regex]::Escape('rename or remove it in vCenter, or power it off and pass -AllowOverwrite; then -Resume.')) -Because 'without -RenameOld the switch is a way on'
    }
    It 'the guard before the launch: another VM, and the old VM of the row found under the name, with -RenameOld and without it' {
        Set-Vms @{ 'vm-9' = @{ Name = 'UAG5'; State = 'POWERED_OFF' } }
        $g = Test-UagInPlaceLaunchGuard -Plan (New-FPlan 'UAG5') -Context @{ VcCred = $null; RenameOld = $true } -State $null
        $g.Ok | Should -BeFalse
        $g.Detail | Should -BeExactly "not launched: a VM named 'UAG5' exists in vCenter vcenter.example.test (vm-9 POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $($script:FRen)"
        (Test-UagInPlaceLaunchGuard -Plan (New-FPlan 'UAG5') -Context @{ VcCred = $null } -State $null).Detail | Should -Match ([regex]::Escape('rename or remove it in vCenter, or pass -AllowOverwrite; then -Resume') + '$')
        # The old VM of the row under the name of the replacement (renamed back by hand, say): never to be removed, and no switch named.
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_OFF' } }
        $st = [pscustomobject]@{ oldVm = [pscustomobject]@{ id = 'vm-5'; name = 'UAG5'; renamedTo = 'UAG5-old' } }
        $o = Test-UagInPlaceLaunchGuard -Plan (New-FPlan 'UAG5') -Context @{ VcCred = $null; RenameOld = $true } -State $st
        $o.Detail | Should -Match ([regex]::Escape('It is the VM of the appliance being replaced: its name was not freed. Give the replacement another name in the INI, or rename the old VM in vCenter; then -Resume') + '$')
        $o.Detail | Should -Not -Match 'AllowOverwrite|pass -RenameOld'
        (Test-UagInPlaceLaunchGuard -Plan (New-FPlan 'UAG5') -Context @{ VcCred = $null } -State $st).Detail | Should -Match ([regex]::Escape('or pass -RenameOld (the old VM is renamed and kept) or -AllowOverwrite (ovftool deletes it)') + '$')
    }
}

Describe 'End to end: in place with -RenameOld, a VM which takes the name after the dry run' {
    It 'stops the row before the shutdown, takes the rename back and advises no -AllowOverwrite' {
        $pkg = New-E2EPackage 'pkg-f'
        $ini = Join-Path $script:Work 'fini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        $appear = "`$global:OrigIwr = (Get-Item 'function:\Invoke-WebRequest').ScriptBlock`n" +
                  "function global:Invoke-WebRequest {`n" +
                  "    param(`$Uri, `$Method = 'GET', `$Headers, `$Body, `$ContentType, `$MaximumRedirection, `$TimeoutSec, `$ErrorAction, `$UseBasicParsing, `$SkipCertificateCheck, `$SkipHttpErrorCheck)`n" +
                  "    if (`"`$Uri`" -match 'uag5-adm\.example\.test:9443/rest/v1/config/settings') { `$global:VmNames['vm-9'] = 'UAG5NEW'; `$global:Power['vm-9'] = 'POWERED_ON' }`n" +
                  "    & `$global:OrigIwr @PSBoundParameters`n}"
        $out = Join-Path $script:Work 'out-f'
        $calls = Join-Path $script:Work 'calls-f.txt'
        $r = Invoke-Run -Csv (Write-Csv 'f.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,,`n") -Pkg $pkg -IniDir $ini -Out $out -Extra $appear -More "-InPlace -RenameOld -Apply -Force -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$calls'; `"NAMES-AFTER vm-5=`$(`$global:VmNames['vm-5']) power=`$(`$global:Power['vm-5'])`""
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        # 0.11.7: the early stop follows the folder the new VM goes to and names it, as the guard does.
        $flat | Should -Match ([regex]::Escape("[FAILED] UAG5NEW: not launched: a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (vm-9 POWERED_ON) in the top level of datacenter 'DC Two', the folder the new VM goes to; uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is not a VM this run made or was told to replace: rename or remove it in vCenter; then -Resume. Seen before the shutdown of the old appliance, which was not shut down and keeps serving"))
        $flat | Should -Not -Match 'pass -AllowOverwrite'
        $flat | Should -Match 'NAMES-AFTER vm-5=UAG5 power=POWERED_ON'
        Test-Path (Join-Path $pkg 'log-UAG5NEW.txt') | Should -BeFalse -Because 'no child was launched'
        @(Get-Content $calls | Where-Object { $_ -match 'power\?action=|guest/power' }) | Should -BeNullOrEmpty -Because 'nothing is shut down'
        $st = Get-Content -Raw (Join-Path (Get-LastRun $out) 'state/UAG5.json') | ConvertFrom-Json -Depth 20
        $st.steps.guard.detail | Should -Not -Match 'AllowOverwrite'
    }
}

Describe 'the header of this file says which test launches the stand-in child' {
    It 'names the Deploy run which launches it, and no title claims more' {
        # 0.11.20: the line ends of the checkout (CRLF on Windows) read as LF.
        $text = [IO.File]::ReadAllText($PSCommandPath) -replace "`r`n", "`n"
        $head = ($text -split "`n" | Select-Object -First 40) -join "`n"
        $head | Should -Match 'the Deploy run which records the VM name launches the(?:\s+#)?\s+stand-in uagdeploy(?:\s+#)?\s+child'
        $head | Should -Not -Match 'launch no uagdeploy child'
        # Every Describe claiming no child is launched holds no run of the Deploy mode with -Apply (the
        # pattern is put together here, so this block does not hold it).
        $deployApply = [regex]::Escape("-Mode 'Deploy' " + "-More '-Apply")
        $blocks = [regex]::Split($text, '(?m)^Describe ')
        foreach ($b in $blocks | Where-Object { $_ -match '^''[^\r\n]*no child is launched' }) {
            $b | Should -Not -Match $deployApply -Because ($b -split "`n")[0]
        }
        @($blocks | Where-Object { $_ -match $deployApply } | ForEach-Object { ($_ -split "`n")[0] }) | Should -Be @("'End to end (dry runs, resumes and runs stopped before a launch; one Deploy test launches the stand-in child)' {")
    }
}

Describe 'in a run with -RenameOld the dry-run vCenter lookup advises no -AllowOverwrite' {
    BeforeAll {
        $script:H1Way = 'ename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI'
        $script:H1Hit = "a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it."
    }
    It 'a VM powered off under the name of the replacement: another name or the VM renamed, with -RenameOld; -AllowOverwrite without it' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_OFF' } }
        $ren = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -InPlace -RenameOld 6>$null
        @($ren.Errors) | Should -Be @("[h-uag5-uag5new.ini] $($script:H1Hit) R$($script:H1Way)).")
        $no = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -InPlace 6>$null
        @($no.Errors) | Should -Be @("[h-uag5-uag5new.ini] $($script:H1Hit) Use a new name, or pass -AllowOverwrite.") -Because 'without -RenameOld the switch is a way on'
    }
    It 'a running VM under the name of the replacement: no switch named with -RenameOld, and the switch for a VM powered off without it' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $ren = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -InPlace -RenameOld 6>$null
        @($ren.Errors).Count | Should -Be 1
        $ren.Errors[0] | Should -Match ([regex]::Escape("So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row. R$($script:H1Way))") + '$')
        $ren.Errors[0] | Should -Not -Match 'AllowOverwrite'
        $no = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -InPlace 6>$null
        $no.Errors[0] | Should -Match ([regex]::Escape('Power it off first (-AllowOverwrite then replaces it), or give the replacement another name') + '.*$')
        Get-UagInPlaceHitProblem -Message 'M' -Hits @([pscustomobject]@{ vm = 'vm-9'; name = 'X'; power_state = 'POWERED_ON' }) -Launched 'UAG6' -RenameOld |
            Should -Match ([regex]::Escape("R$($script:H1Way); not on this resume, since the run launched the replacement of this row as 'UAG6' already: another name needs a new run)") + '$')
    }
    It 'a resume: a VM powered off which is not the VM the earlier attempt left, with -RenameOld and without it' {
        Set-Vms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-8' = @{ Name = 'UAG5NEW'; State = 'POWERED_OFF' } }
        $plan = New-Plan 'UAG5' 'UAG5NEW'
        $run = New-RunDir 'lp-h1'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ child = (New-ChildRecord 'UAG5NEW'); leftoverVm = @{ id = 'vm-7'; name = 'UAG5NEW'; powerState = 'POWERED_OFF' } }
        $ren = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:VcCred -InPlace -RenameOld -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($ren.Errors).Count | Should -Be 1
        $clause = "; not on this resume, since the run launched the replacement of this row as 'UAG5NEW' already: another name needs a new run"
        $ren.Errors[0] | Should -Match ([regex]::Escape("It is not the VM the earlier attempt of this run left behind (vm-7): r$($script:H1Way)$clause).") + '$')
        $no = Invoke-UagVCenterLookup -Plans @(New-Plan 'UAG5' 'UAG5NEW') -Credential $script:VcCred -InPlace -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        $no.Errors[0] | Should -Match ([regex]::Escape('It is not the VM the earlier attempt of this run left behind (vm-7): rename or remove it in vCenter, or pass -AllowOverwrite.') + '$')
    }
}

Describe 'a name of the deployment of an enabled row outside the selection is lifted by the run without -NoVCenterCheck' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        $script:H2Own = 'a name of its own for the replacement (the NewName column, or name= of its INI)'
        $script:H2Tail = "this is refused with or without -AllowOverwrite. The ways on: $($script:H2Own); or, when the VM of the deployment of row 3 carries another name, this name in its NewName cell; or the run without -NoVCenterCheck: vCenter then decides"
    }
    It 'a match in the NewName cell, and in name= of the INI, of the other row: -NoVCenterCheck is no part of the claim, and its run without the switch is the third way' {
        $sel = @(New-CRow 'UAG5' 2)
        $other = New-CRow 'UAG6' 3 @{ NewName = 'UAG6NEW' }
        $all = @($sel) + @($other)
        $n = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6NEW') -OldVmRows $all -WorkbookRows $all).Errors)
        @($n).Count | Should -Be 1
        $n[0] | Should -Match ([regex]::Escape("delete it; $($script:H2Tail)") + '$')
        $n[0] | Should -Not -Match 'and -NoVCenterCheck'
        $other.NewName = ''
        $i = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6NEW') -OldVmRows $all -WorkbookRows $all -IniNames @{ '3' = 'UAG6NEW' }).Errors)
        @($i).Count | Should -Be 1
        $i[0] | Should -Match ([regex]::Escape("delete it; $($script:H2Tail)") + '$')
        # Without -NoVCenterCheck the same rows pass, as the third way says.
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6NEW') -OldVmRows $all -IniNames @{ '3' = 'UAG6NEW' }).Errors) | Should -BeNullOrEmpty
    }
    It 'a match in the old VM of the other row keeps its texts, with the lookup on and under -NoVCenterCheck' {
        $sel = @(New-CRow 'UAG5' 2)
        $all = @($sel) + @(New-CRow 'UAG6' 3)
        $o = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6') -OldVmRows $all -WorkbookRows $all).Errors)
        $o[0] | Should -Match ([regex]::Escape('this is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell; or, when row 3 describes the appliance this cycle creates, the run without -NoVCenterCheck, its row left not enabled until the cycle is done: vCenter then decides') + '$')
        $l = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'UAG6') -OldVmRows $all).Errors)
        $l[0] | Should -Match ([regex]::Escape('this is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell; or, when row 3 describes the appliance this cycle creates, its row left not enabled until the cycle is done') + '$')
    }
    It 'end to end: an enabled row left out by -Only whose INI names the VM of the replacement; the run without -NoVCenterCheck passes (dry runs only)' {
        $pkg = New-E2EPackage 'pkg-lp-h2'
        $ini = Join-Path $script:Work 'lp-h2ini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'sbs5.ini'), (Get-IniText 'UAG5NEW'))
        [IO.File]::WriteAllText((Join-Path $ini 'ini8.ini'), (Get-IniText 'UAG8VM' -Ip0 '192.0.2.80' -Ip1 '198.51.100.80'))
        $out = Join-Path $script:Work 'out-lp-h2'
        $csv = Write-Csv 'lp-h2.csv' "uag5-adm.example.test,UAG5,Prod,9443,sbs5.ini,Y,UAG8VM,`nuag8-adm.example.test,UAG8,Prod,9443,ini8.ini,Y,,uag8-old`n"
        $r = Invoke-Run -Csv $csv -Pkg $pkg -IniDir $ini -Out $out -More '-NoVCenterCheck -Only UAG5'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("('UAG8VM' in name= of its INI, the name it gives the VM of its deployment). This row is enabled and not selected in this run"))
        $flat | Should -Match ([regex]::Escape($script:H2Tail))
        $flat | Should -Not -Match 'refused with or without -AllowOverwrite and -NoVCenterCheck'
        $c = Invoke-Run -Csv $csv -Pkg $pkg -IniDir $ini -Out $out -More '-Only UAG5'
        $c.ExitCode | Should -Be 0 -Because $c.Output
        Flat $c.Lines | Should -Match 'DRY RUN: nothing was created'
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
    }
}

Describe 'a row whose INI targets another vCenter Server takes no part in the rule across rows' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [hashtable]$Over = @{}) { $r = New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-$Line.example.test" }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        function New-HPlan([string]$Name, [string]$VmName, [string]$VcHost) { return [pscustomobject]@{ Name = $Name; VmName = $VmName; TargetInfo = $(if ($VcHost) { [pscustomobject]@{ HostName = $VcHost; Port = 443 } } else { $null }) } }
        $script:H3Lab = 'vi://administrator%40vsphere.local@vclab.example.test/DC%20Lab/host/Cluster%20L'
    }
    It 'Get-UagRowTargetHosts reads the host of the target of each INI by the line of its row, in lower case, and gives none for a row with no target or no INI' {
        $null = Write-Ini 'lp-h3-lab.ini' (Get-IniText 'UAG5LABNEXT' -Target 'vi://administrator%40vsphere.local:Pw0116!@VCLab.Example.Test:8443/DC%20Lab/host/Cluster%20L')
        $null = Write-Ini 'lp-h3-none.ini' (Get-IniText 'UAG7NEXT' -Target '')
        $rows = @((New-Row @{ Name = 'UAG5'; Line = 3; IniFile = 'lp-h3-lab.ini' }), (New-Row @{ Name = 'UAG7'; Line = 4; IniFile = 'lp-h3-none.ini' }), (New-Row @{ Name = 'UAG8'; Line = 5; IniFile = 'lp-h3-missing.ini' }), (New-Row @{ Name = 'UAG9'; Line = 6; IniFile = '' }))
        $t = Get-UagRowTargetHosts -Rows $rows -IniRoot $script:Work
        @($t.Keys) | Should -Be @('3')
        $t['3'] | Should -BeExactly 'vclab.example.test' -Because 'the host alone, never the user, the password or the port'
        # An override column of the row sets the target it deploys to.
        $ov = New-Row @{ Name = 'UAG7'; Line = 4; IniFile = 'lp-h3-none.ini'; Overrides = @([pscustomobject]@{ Section = 'General'; Key = 'target'; Value = $script:H3Lab; Header = '[General] target' }) }
        (Get-UagRowTargetHosts -Rows @($ov) -IniRoot $script:Work)['4'] | Should -Be 'vclab.example.test'
    }
    It 'a row outside the selection on another vCenter: skipped when both hosts are known, compared when either is unknown' {
        $prod = New-CRow 'UAG5' 2
        $lab = New-CRow 'UAG5' 3 @{ Environment = 'Lab' }
        $all = @($prod, $lab)
        $plans = @(New-HPlan 'UAG5' 'UAG5' 'vcenter.example.test')
        @((Get-UagCycleRowConflicts -Rows @($prod) -InPlace -Plans $plans -OldVmRows $all).Errors).Count | Should -Be 1 -Because 'without the table the host of the Lab row is not known'
        @((Get-UagCycleRowConflicts -Rows @($prod) -InPlace -Plans $plans -OldVmRows $all -RowHosts @{ '3' = 'vclab.example.test' }).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows @($prod) -InPlace -Plans $plans -OldVmRows $all -RowHosts @{ 3 = 'VCenter.Example.Test' }).Errors).Count | Should -Be 1 -Because 'the same vCenter, whatever the letter case of its name'
        @((Get-UagCycleRowConflicts -Rows @($prod) -InPlace -Plans @(New-HPlan 'UAG5' 'UAG5' '') -OldVmRows $all -RowHosts @{ '3' = 'vclab.example.test' }).Errors).Count | Should -Be 1 -Because 'a plan naming no vCenter compares as before'
        # Under -NoVCenterCheck the same, side by side, for its VmName and for a name of its deployment.
        $lab2 = New-CRow 'UAG5LAB' 3 @{ Environment = 'Lab'; VmName = 'uag5-2609' }
        $w = @($prod, $lab2)
        $sp = @(New-HPlan 'UAG5' 'uag5-2609' 'vcenter.example.test')
        @((Get-UagCycleRowConflicts -Rows @($prod) -Plans $sp -OldVmRows $w -WorkbookRows $w).Errors).Count | Should -Be 1
        @((Get-UagCycleRowConflicts -Rows @($prod) -Plans $sp -OldVmRows $w -WorkbookRows $w -RowHosts @{ '3' = 'vclab.example.test' }).Errors) | Should -BeNullOrEmpty
        $lab2.VmName = ''
        @((Get-UagCycleRowConflicts -Rows @($prod) -Plans $sp -OldVmRows @($prod) -WorkbookRows $w -IniNames @{ '3' = 'uag5-2609' } -RowHosts @{ '3' = 'vclab.example.test' }).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows @($prod) -Plans $sp -OldVmRows @($prod) -WorkbookRows $w -IniNames @{ '3' = 'uag5-2609' }).Errors).Count | Should -Be 1
    }
    It 'two selected rows on two vCenter Servers: compared by the targets of their plans' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace -Plans @((New-HPlan 'UAG5' 'UAG6' 'vcenter.example.test'), (New-HPlan 'UAG6' 'UAG6NEW' 'vclab.example.test'))).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace -Plans @((New-HPlan 'UAG5' 'UAG6' 'vcenter.example.test'), (New-HPlan 'UAG6' 'UAG6NEW' 'vcenter.example.test'))).Errors).Count | Should -Be 1
    }
    It 'end to end: a Lab row mirroring the Prod row on another vCenter no longer refuses the in-place same-name replacement; a Lab INI naming no target still does (dry runs only)' {
        $pkg = New-E2EPackage 'pkg-lp-h3'
        $ini = Join-Path $script:Work 'lp-h3ini'; $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'prod5.ini'), (Get-IniText 'UAG5' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $ini 'lab5b.ini'), (Get-IniText 'UAG5LABNEXT' -Target $script:H3Lab -Ip0 '203.0.113.50' -Ip1 '203.0.113.150'))
        [IO.File]::WriteAllText((Join-Path $ini 'labnt.ini'), (Get-IniText 'UAG5LABNEXT' -Target '' -Ip0 '203.0.113.50' -Ip1 '203.0.113.150'))
        $out = Join-Path $script:Work 'out-lp-h3'
        $r = Invoke-Run -Csv (Write-Csv 'lp-h3.csv' "uag5-adm.example.test,UAG5,Prod,9443,prod5.ini,Y,,`nuag5lab.example.test,UAG5,Lab,9443,lab5b.ini,Y,,`n") -Pkg $pkg -IniDir $ini -Out $out -More '-InPlace -RenameOld -Environment Prod'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Flat $r.Lines | Should -Match 'DRY RUN: nothing was created'
        $n = Invoke-Run -Csv (Write-Csv 'lp-h3nt.csv' "uag5-adm.example.test,UAG5,Prod,9443,prod5.ini,Y,,`nuag5lab.example.test,UAG5,Lab,9443,labnt.ini,Y,,`n") -Pkg $pkg -IniDir $ini -Out $out -More '-InPlace -RenameOld -Environment Prod'
        $n.ExitCode | Should -Be 1 -Because $n.Output
        Flat $n.Lines | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG5', which the workbook names as the VM of row 3 [UAG5] ('UAG5' in its Name, VmName being blank). This row is enabled and not selected in this run"))
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
    }
}
