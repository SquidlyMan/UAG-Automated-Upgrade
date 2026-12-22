# UAG-Automated-Deploy.ps1 0.11.7, the records before the launch, the guard
# and the launch source.
# The record nameSeen keeps what vCenter listed
# under the name of a new VM before its launch; the guard right before a
# launch judges the name like the dry run, through the folder resolved again;
# a launch never deploys from an INI whose name or folder differ from what
# the checks judged. The unit tests use the stand-in vCenter of
# tests/Helpers/UagVcFolderStub.ps1; the run of the script takes the stub
# prelude of tests/UAD.EndToEnd.Tests.ps1, as tests/UAD.Fix0116.Names.Tests.ps1
# does. Nothing reaches a network. Every password here is made up in the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0117l-" + [guid]::NewGuid().ToString('n'))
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
    $script:IniBase = "[General]`nname=%NAME%`nsource=./$($script:OvaLeaf)`ntarget=%TARGET%`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG5`nquiesceMode=false`n%FOLDER%`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    function Get-IniText([string]$Name, [string]$Folder = '', [string]$Ip0 = '192.0.2.50', [string]$Ip1 = '198.51.100.50') {
        return $script:IniBase.Replace('%NAME%', $Name).Replace('%TARGET%', $script:Target1).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })).Replace('%IP0%', $Ip0).Replace('%IP1%', $Ip1)
    }
    $script:PlanNo = 0
    function New-NPlan([string]$VmName, [string]$Folder = '', [hashtable]$Row = @{}) {
        $script:PlanNo++
        $leaf = "l$($script:PlanNo).ini"
        $p = Write-Ini $leaf (Get-IniText $VmName -Folder $Folder)
        return (Get-UagDeployPlan -Row (New-Row (@{ IniFile = $leaf } + $Row)) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
    }
    . (Join-Path $PSScriptRoot 'Helpers' 'UagVcFolderStub.ps1')
    $script:Logins = 0; $script:RefuseLogin = $false
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) $script:Logins++; if ($script:RefuseLogin) { throw 'HTTP 401: the vCenter login was refused' }; return 'tok-0117' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0117!' -AsPlainText -Force))
    function Invoke-Look([object[]]$Plans, [hashtable]$More = @{}) {
        $a = @{ Plans = @($Plans); Credential = $script:VcCred }
        foreach ($k in $More.Keys) { $a[$k] = $More[$k] }
        return (Invoke-UagVCenterLookup @a 6>$null)
    }
    function New-Run([object[]]$Rows) {
        $d = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        foreach ($r in $Rows) { $null = Write-UagState -RunDir $d -Row $r -State 'pending' -Mode 'Cycle' }
        return $d
    }
    function New-Ctx([string]$RunDir, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $RunDir; VcCred = $script:VcCred; AllowOverwrite = $false; InPlace = $true }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    # The old VM vm-5 'UAG5' in Prod/UAG/Old, its replacement under its name into Prod/UAG; vm-9 another VM of the name
    # in Lab.
    function Get-SameNameVms { return @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' }; 'vm-9' = @{ name = 'UAG5'; state = 'POWERED_OFF'; folder = 'group-v10' } } }
    function New-SameNameRow {
        Set-Vc117 -Vms (Get-SameNameVms)
        $plan = New-NPlan 'UAG5' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ InPlace = $true; OldVm = @{ UAG5 = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = '' } } }
        $look.Errors | Should -BeNullOrEmpty
        $run = New-Run @($plan.Row)
        $null = Write-UagState -RunDir $run -Row $plan.Row -Extra @{ oldVm = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = ''; powerStateBefore = 'POWERED_ON'; drainQuiesced = $false } }
        $script:Vms['vm-5'].state = 'POWERED_OFF'   # the shutdown of the row
        return [pscustomobject]@{ Plan = $plan; Run = $run }
    }

    # ---- The run of the script: the stub prelude of tests/UAD.EndToEnd.Tests.ps1 ----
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
        [IO.File]::WriteAllText((Join-Path $p 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        return $p
    }
    function Get-E2EPrelude([string]$PkgDir, [string]$Extra = '') { return ($script:BasePrelude + "`n`$global:FakePkg = '$PkgDir'`n" + $script:PwLines + "`n" + $Extra + "`n") }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The record nameSeen' {
    It 'Save-UagNameSeenRecord writes the record of the lookup, names and ids only, and Get-UagNameSeenRecord reads it back for the same name and vCenter' {
        Set-Vc117 -Vms @{ 'vm-1' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v21' }; 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $null = Invoke-Look @($plan) @{ AllowOverwrite = $true }
        $run = New-Run @($plan.Row)
        Save-UagNameSeenRecord -RunDir $run -Plan $plan
        $st = Get-UagState -RunDir $run -Name 'UAG5'
        $st.nameSeen.name | Should -Be 'X'; $st.nameSeen.vcenter | Should -Be 'vc.example.test:443'; $st.nameSeen.by | Should -Be 'lookup'
        @($st.nameSeen.ids | Sort-Object) | Should -Be @('vm-1', 'vm-2')
        @($st.nameSeen.replaceable) | Should -Be @('vm-1'); @($st.nameSeen.kept) | Should -Be @('vm-2')
        $st.nameSeen.folderId | Should -Be 'group-v21'; $st.nameSeen.where | Should -Be "the folder 'Prod/UAG' of datacenter 'DC 1'"
        $text = Get-Content -Raw -LiteralPath (Get-UagStatePath -RunDir $run -Name 'UAG5')
        $text | Should -Not -Match 'VcPw0117|tok-0117' -Because 'the record holds names and ids, never a secret'
        $r = Get-UagNameSeenRecord -State $st -Plan $plan
        @($r.Kept) | Should -Be @('vm-2')
        $other = New-NPlan 'x' 'Prod/UAG'
        (Get-UagNameSeenRecord -State $st -Plan $other).Name | Should -Be 'X' -Because 'names compare without regard to letter case'
        $elsewhereVc = New-NPlan 'X' 'Prod/UAG'
        $elsewhereVc.TargetInfo.HostName = 'vc2.example.test'
        Get-UagNameSeenRecord -State $st -Plan $elsewhereVc | Should -BeNullOrEmpty -Because 'a record of another vCenter does not apply'
    }
    It 'main writes it for the rows whose child runs, a resume keeps it for a row deployed before, and a dry run writes no state' {
        $pkg = New-E2EPackage 'pkg-l10'
        $ini = Join-Path $script:Work 'ini-l10'
        $null = New-Item -ItemType Directory -Path $ini -Force
        [IO.File]::WriteAllText((Join-Path $ini 'dep.ini'), ($script:IniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%TARGET%', 'vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B').Replace('%FOLDER%', '').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30')).Replace('source=./', 'source=./').Replace($script:OvaLeaf, 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova').Replace('uagName=UAG5', 'uagName=UAG3'))
        $csv = Join-Path $script:Work 'l10.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,dep.ini,Y,EXISTING`n")
        $out = Join-Path $script:Work 'out-l10'
        $args0 = "-Mode Deploy -Workbook '$csv' -IniFolder '$ini' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out' -VCenterCredential `$vc -ThrottleLimit 1 -AllowOverwrite"
        $dry = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments $args0 -WorkingDirectory $script:Work
        $dry.ExitCode | Should -Be 0 -Because $dry.Output
        Test-Path (Join-Path $out 'runs') | Should -BeFalse -Because 'a dry run has no run folder'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "$args0 -Apply -Force -RootPassword `$root -AdminPassword `$admin" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $runDir = @(Get-ChildItem -LiteralPath (Join-Path $out 'runs') -Directory)[0].FullName
        $st = Get-UagState -RunDir $runDir -Name 'UAG3'
        $st.nameSeen.name | Should -Be 'EXISTING'; $st.nameSeen.by | Should -Be 'lookup'
        @($st.nameSeen.ids) | Should -Be @('vm-1'); @($st.nameSeen.replaceable) | Should -Be @('vm-1') -Because '-AllowOverwrite named it as replaced'
        $at = [string]$st.nameSeen.at
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "-Resume '$runDir' -Apply -Force -VCenterCredential `$vc -AdminPassword `$admin" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        [string](Get-UagState -RunDir $runDir -Name 'UAG3').nameSeen.at | Should -Be $at -Because 'a row outside the rows still to deploy keeps the record of the process which launched its child'
    }
}

Describe 'The guard before an in-place launch' {
    It 'passes: the old VM sits outside the folder, kept, and the snapshot says so' {
        $s = New-SameNameRow
        $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) -State (Get-UagState -RunDir $s.Run -Name 'UAG5')
        $g.Ok | Should -BeTrue -Because $g.Detail
        @($g.Seen.kept | Sort-Object) | Should -Be @('vm-5', 'vm-9')
        @($g.Seen.replaceable).Count | Should -Be 0
        $g.Seen.folderId | Should -Be 'group-v21'
        Flat $g.Lines | Should -Match ([regex]::Escape("the name 'UAG5' is free in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to; the VMs of the name elsewhere stay as they are: vm-5 POWERED_OFF, vm-9 POWERED_OFF"))
    }
    It 'the old VM moved into the folder after the dry run stops the launch, and the restore powers it on again' {
        $s = New-SameNameRow
        $script:Vms['vm-5'].folder = 'group-v21'
        $null = . { $script:G2 = Invoke-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) } 6>&1 3>&1
        $script:G2.Ok | Should -BeFalse
        $st = Get-UagState -RunDir $s.Run -Name 'UAG5'
        $st.steps.guard.result | Should -Be 'failed'
        $st.steps.guard.detail | Should -Match ([regex]::Escape("not launched: a VM named 'UAG5' exists in vCenter vc.example.test (vm-5 POWERED_OFF) in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to; uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is the VM of the appliance being replaced, which the dry run found outside the folder the replacement goes to and kept as the rollback: it sits in this folder now."))
        @($script:Power) | Should -Contain 'start vm-5'
        $st.steps.restore.result | Should -Be 'ok'
        $st.PSObject.Properties['nameSeen'] | Should -BeNullOrEmpty -Because 'a stop writes no record'
    }
    It 'another VM of the name moved into the folder stops the launch' {
        $s = New-SameNameRow
        $script:Vms['vm-9'].folder = 'group-v21'
        $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run -Over @{ AllowOverwrite = $true }) -State (Get-UagState -RunDir $s.Run -Name 'UAG5')
        $g.Ok | Should -BeFalse -Because 'a VM the dry run promised to keep never passes, -AllowOverwrite or not'
        $g.Detail | Should -Match ([regex]::Escape('The dry run found it outside the folder the new VM goes to and kept it: it sits in this folder now (moved or renamed into the folder, or the folder renamed or moved)'))
    }
    It 'the folder resolving to another id is a doubt, and the whole vCenter stops the launch' {
        $s = New-SameNameRow
        # Prod/UAG renamed to UAG-old in vCenter, and a new Prod/UAG made beside it.
        $script:Tree['group-v11'] = @(@{ folder = 'group-v21'; name = 'UAG-old' }, @{ folder = 'group-v22'; name = 'UAG' }, @{ folder = 'group-v20'; name = 'Horizon' })
        $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) -State (Get-UagState -RunDir $s.Run -Name 'UAG5')
        $g.Ok | Should -BeFalse
        Flat $g.Lines | Should -Match ([regex]::Escape("the name 'UAG5' is judged on the whole vCenter before the launch: the path of the folder 'Prod/UAG' of datacenter 'DC 1' leads to the folder group-v22 now, not to the folder the dry run judged (group-v21): renamed or moved since"))
        $g.Detail | Should -Match 'the folder could not be confirmed \(see above\)'
    }
    It 'the folder gone stops the launch' {
        $s = New-SameNameRow
        $script:Tree['group-v11'] = @(@{ folder = 'group-v20'; name = 'Horizon' })
        $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) -State (Get-UagState -RunDir $s.Run -Name 'UAG5')
        $g.Ok | Should -BeFalse
        $g.Detail | Should -BeExactly "not launched: the VM folder 'Prod/UAG' the new VM goes to ([General] folder) is no longer in datacenter 'DC 1' of vCenter vc.example.test, so OVF Tool would stop at the deployment. Create the folder again or correct [General] folder, then -Resume"
    }
    It 'two failing lookups, then an answer: the launch passes on the third try' {
        $s = New-SameNameRow
        $script:FailNamesLeft = 2
        $script:Logins = 0
        $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) -State (Get-UagState -RunDir $s.Run -Name 'UAG5')
        $g.Ok | Should -BeTrue -Because $g.Detail
        $g.Tries | Should -Be 3
        $script:Logins | Should -Be 3
    }
    It 'a refused login is not sent again' {
        $s = New-SameNameRow
        $script:Logins = 0; $script:RefuseLogin = $true
        try { $g = Test-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) -State (Get-UagState -RunDir $s.Run -Name 'UAG5') } finally { $script:RefuseLogin = $false }
        $g.Ok | Should -BeFalse
        $script:Logins | Should -Be 1
        $g.Detail | Should -Match "^not launched: the name 'UAG5' could not be looked up in vCenter before the launch"
    }
    It 'a pass rewrites the record nameSeen with what the guard saw' {
        $s = New-SameNameRow
        $null = . { $script:G8 = Invoke-UagInPlaceLaunchGuard -Plan $s.Plan -Context (New-Ctx $s.Run) } 6>&1
        $script:G8.Ok | Should -BeTrue
        $st = Get-UagState -RunDir $s.Run -Name 'UAG5'
        $st.nameSeen.by | Should -Be 'guard'
        @($st.nameSeen.kept | Sort-Object) | Should -Be @('vm-5', 'vm-9')
    }
    It 'a plan the per-folder rule did not relax, with no VM of its name: the request of 0.11.6 alone' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $plan = New-NPlan 'UAG5NEW' 'Prod/UAG'
        $null = Invoke-Look @($plan) @{ InPlace = $true }
        $plan.NameRelaxed | Should -BeFalse
        $run = New-Run @($plan.Row)
        $script:Calls.Clear()
        $g = Test-UagInPlaceLaunchGuard -Plan $plan -Context (New-Ctx $run) -State $null
        $g.Ok | Should -BeTrue
        @($script:Calls) | Should -Be @('GET https://vc.example.test:443/api/vcenter/vm?names=UAG5NEW')
    }
}

Describe 'The guard of Deploy and of a cycle side by side' {
    BeforeAll {
        $script:RowCalls = [System.Collections.Generic.List[string]]::new()
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild, [bool]$SkipVerify) $script:RowCalls.Add([string]$Plan.Name); return @() }
        function New-Relaxed {
            Set-Vc117 -Vms @{ 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
            $plan = New-NPlan 'X' 'Prod/UAG' -Row @{ Name = 'UAG7' }
            $null = Invoke-Look @($plan)
            $plan.NameRelaxed | Should -BeTrue
            return $plan
        }
    }
    It 'Deploy, the console path: a VM moved into the folder stops the launch, writes the step guard and starts no child' {
        $plan = New-Relaxed
        $run = New-Run @($plan.Row)
        $script:Vms['vm-2'].folder = 'group-v21'
        $script:RowCalls.Clear()
        $null = . { $script:R12 = @(Invoke-UagDeployMode -Plans @($plan) -RunDir $run -Context @{ RunDir = $run; VcCred = $script:VcCred; AllowOverwrite = $false } -Resuming $false -Parallel $false -ThrottleLimit 1) } 6>&1 3>&1
        @($script:RowCalls).Count | Should -Be 0
        @($script:R12 | Where-Object { $_.Step -eq 'guard' -and $_.Result -eq 'failed' }).Count | Should -Be 1
        (Get-UagState -RunDir $run -Name 'UAG7').steps.guard.detail | Should -Match "^not launched: a VM named 'X' exists in vCenter vc\.example\.test \(vm-2 POWERED_ON\) in the folder 'Prod/UAG'"
    }
    It 'Deploy, the console path: a pass writes nameSeen by the guard and launches the row' {
        $plan = New-Relaxed
        $run = New-Run @($plan.Row)
        $script:RowCalls.Clear()
        $null = . { Invoke-UagDeployMode -Plans @($plan) -RunDir $run -Context @{ RunDir = $run; VcCred = $script:VcCred; AllowOverwrite = $false } -Resuming $false -Parallel $false -ThrottleLimit 1 } 6>&1
        @($script:RowCalls) | Should -Be @('UAG7')
        (Get-UagState -RunDir $run -Name 'UAG7').nameSeen.by | Should -Be 'guard'
    }
    It 'Deploy, a plan the per-folder rule did not relax: no guard, no request before the row' {
        Set-Vc117 -Vms @{}
        $plan = New-NPlan 'X' 'Prod/UAG' -Row @{ Name = 'UAG7' }
        $null = Invoke-Look @($plan)
        $run = New-Run @($plan.Row)
        $script:Calls.Clear(); $script:RowCalls.Clear()
        $null = . { Invoke-UagDeployMode -Plans @($plan) -RunDir $run -Context @{ RunDir = $run; VcCred = $script:VcCred } -Resuming $false -Parallel $false -ThrottleLimit 1 } 6>&1
        @($script:Calls).Count | Should -Be 0
        @($script:RowCalls) | Should -Be @('UAG7')
    }
    It 'Deploy, the windows path: a guard stop is a record of its own, and no window is started' {
        $plan = New-Relaxed
        $run = New-Run @($plan.Row)
        $script:Vms['vm-2'].folder = 'group-v21'
        $script:Started = 0
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle) $script:Started++; throw 'STUB: no window in this test' }
        $recs = @(Invoke-UagDeployWindows -Plans @($plan) -Context @{ RunDir = $run; VcCred = $script:VcCred; ChildTimeoutMinutes = 5; DeployDir = $script:Pkg } -ThrottleLimit 2 6>$null 3>$null)
        $script:Started | Should -Be 0
        @($recs).Count | Should -Be 1
        $recs[0].Ok | Should -BeFalse; $recs[0].GuardStop | Should -BeTrue
        $recs[0].Why | Should -Match '^not launched: a VM named .X. exists'
        (Get-UagState -RunDir $run -Name 'UAG7').steps.guard.result | Should -Be 'failed'
    }
    It 'a cycle side by side: the stage Shutdown guards a relaxed row; a stop writes the step guard and nothing else' {
        $plan = New-Relaxed
        $run = New-Run @($plan.Row)
        $script:Vms['vm-2'].folder = 'group-v21'
        $null = . { $script:Rs = @(Invoke-UagCycleRow -Plan $plan -Context (New-Ctx $run -Over @{ InPlace = $false }) -Resuming $false -Stage 'Shutdown') } 6>&1 3>&1
        @($script:Rs | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('guard=failed')
        $st = Get-UagState -RunDir $run -Name 'UAG7'
        $st.state | Should -Be 'failed'
        $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty -Because 'no child ran'
        @($script:Power).Count | Should -Be 0 -Because 'side by side nothing is shut down'
    }
}

Describe 'The launch source' {
    BeforeAll {
        function New-Prepared([string]$Folder = 'Prod/UAG') {
            $src = Write-Ini 'src13.ini' (Get-IniText 'UAG5NEW' -Folder 'Lab')
            $row = New-Row @{ IniFile = 'src13.ini'; Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = $Folder }) }
            $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext @{ Interactive = $false; DeployDir = $script:Pkg; NoPlacementDiscovery = $true }
            $run = New-Run @($row)
            $pp = Save-UagPreparedIni -Plan $plan -RunDir $run
            return [pscustomobject]@{ Plan = $plan; Run = $run; Path = [string]$pp }
        }
    }
    It 'the prepared INI as judged: its path is returned' {
        $p = New-Prepared
        Get-UagLaunchSource -Plan $p.Plan -Context @{ RunDir = $p.Run } | Should -Be $p.Path
    }
    It 'a prepared INI deleted after the plan: nothing is launched' {
        $p = New-Prepared
        Remove-Item -LiteralPath $p.Path
        { Get-UagLaunchSource -Plan $p.Plan -Context @{ RunDir = $p.Run } } | Should -Throw "the prepared INI of UAG5 is missing ($($p.Path)): the child would deploy from another INI than the one the checks of this run judged, so nothing is launched. -Resume prepares the row again"
        $reused = [pscustomobject]@{ Name = 'UAG5'; Prepared = [pscustomobject]@{ Changed = $false; Reused = $true; PreparedPath = $p.Path }; PreparedPath = $p.Path; Path = (Join-Path $script:Work 'src13.ini'); Ini = $p.Plan.Ini }
        { Get-UagLaunchSource -Plan $reused -Context @{ RunDir = $p.Run } } | Should -Throw '*the prepared INI of UAG5 is missing*'
    }
    It 'a prepared INI edited to another folder, or to another name: nothing is launched' {
        $p = New-Prepared
        [IO.File]::WriteAllText($p.Path, ([IO.File]::ReadAllText($p.Path)).Replace('folder=Prod/UAG', 'folder=Lab/Other'))
        { Get-UagLaunchSource -Plan $p.Plan -Context @{ RunDir = $p.Run } } | Should -Throw ([WildcardPattern]::Escape("the INI the child would deploy from ($($p.Path)) names [General] folder 'Lab/Other', and the checks of this run judged 'Prod/UAG': it changed after the plan was made, so nothing is launched. Run the dry run again, or -Resume"))
        $q = New-Prepared
        [IO.File]::WriteAllText($q.Path, ([IO.File]::ReadAllText($q.Path)).Replace('name=UAG5NEW', 'name=UAG5'))
        { Get-UagLaunchSource -Plan $q.Plan -Context @{ RunDir = $q.Run } } | Should -Throw "*names ``[General``] name 'UAG5', and the checks of this run judged 'UAG5NEW'*"
    }
    It 'Deploy: the row fails at its deploy step and no child process is started' {
        $p = New-Prepared
        Remove-Item -LiteralPath $p.Path
        $script:Proc = 0
        function Invoke-UagChildProcess { param($FilePath, $ArgumentList, $WorkingDirectory) $script:Proc++; return 0 }
        $ctx = @{ RunDir = $p.Run; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; DeployDir = $script:Pkg; PwshExe = 'pwsh' }
        Register-Secret 'Root1234!'; Register-Secret 'Sup3rSecretPw!'
        $null = . { $script:R13 = @(Invoke-UagDeployRow -Plan $p.Plan -Context $ctx -SkipChild $false) } 6>&1 3>&1
        $script:Proc | Should -Be 0
        $st = Get-UagState -RunDir $p.Run -Name 'UAG5'
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.deploy.detail | Should -Match '^could not start the child: the prepared INI of UAG5 is missing'
    }
}
