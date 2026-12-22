# UAG-Automated-Deploy.ps1 0.11.7, the name of a new VM checked in its own VM
# folder. These tests pin the primitives and the dry run: the folder
# query of the VM list (Find-UagVCenterVmInFolder), the scope of a plan
# (Get-UagPlanNameScope), the split of the whole-vCenter answer into the VMs
# of the folder and the VMs elsewhere (Split-UagNameHits), and the judgment
# of Invoke-UagVCenterLookup built on them. Every assertion involving the
# filter 'folders=' runs under three stand-ins of vCenter: Direct (a VM is
# listed for the folder it sits in), Deep (for every folder above it too)
# and Ignored (the filter is not applied: every VM of the name is listed,
# and the control question about the host folder is refused). The web
# cmdlet is a stub with a route table, as in tests/UAD.Fix0113.Tests.ps1 and
# tests/UAD.Fix0116.Names.Tests.ps1; nothing reaches a network. Every
# password here is made up in the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0117n-" + [guid]::NewGuid().ToString('n'))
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
    function Get-IniText([string]$Name, [string]$Folder = '', [string]$Target = $script:Target1, [string]$Ip0 = '192.0.2.30', [string]$Ip1 = '198.51.100.30') {
        return $script:IniBase.Replace('%NAME%', $Name).Replace('%TARGET%', $Target).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })).Replace('%IP0%', $Ip0).Replace('%IP1%', $Ip1)
    }
    $script:PlanNo = 0
    function New-NPlan([string]$VmName, [string]$Folder = '', [string]$Target = $script:Target1, [hashtable]$Row = @{}, [string]$Ip0 = '192.0.2.30', [string]$Ip1 = '198.51.100.30') {
        $script:PlanNo++
        $leaf = "n$($script:PlanNo).ini"
        $p = Write-Ini $leaf (Get-IniText $VmName -Folder $Folder -Target $Target -Ip0 $Ip0 -Ip1 $Ip1)
        $r = New-Row (@{ IniFile = $leaf } + $Row)
        return (Get-UagDeployPlan -Row $r -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
    }

    # ---- The stand-in vCenter (vc.example.test): tests/Helpers/UagVcFolderStub.ps1 ----
    . (Join-Path $PSScriptRoot 'Helpers' 'UagVcFolderStub.ps1')
    # One VM of the name X in four places: the folder Prod/UAG (vm-1), its sibling Prod/Horizon (vm-2), the folder below it
    # Prod/UAG/Old (vm-3), and Prod/UAG of the other datacenter (vm-4).
    $script:Four = @{ 'vm-1' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v21' }; 'vm-2' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v20' }
                      'vm-3' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v30' }; 'vm-4' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v121' } }

    # ---- The vCenter lookup of the dry run: the session stubbed, every VM call through the route table ----
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-0117' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    $script:LCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0117!' -AsPlainText -Force))
    function Invoke-Look([object[]]$Plans, [hashtable]$More = @{}) {
        $a = @{ Plans = @($Plans); Credential = $script:LCred }
        foreach ($k in $More.Keys) { $a[$k] = $More[$k] }
        return (Invoke-UagVCenterLookup @a 6>$null)
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Find-UagVCenterVmInFolder: the folder query of the VM list' {
    It 'builds the URI of both API generations and keeps the entries of the name' {
        Set-Vc117 -Vms @{ 'vm-1' = @{ name = 'UAG 5'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $r = @(Find-UagVCenterVmInFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG 5' -FolderId 'group-v21')
        @($r | ForEach-Object { $_.vm }) | Should -Be @('vm-1')
        @($script:Calls) | Should -Be @('GET https://vc.example.test:443/api/vcenter/vm?names=UAG%205&folders=group-v21')
        Set-Vc117 -Rest -Vms @{ 'vm-1' = @{ name = 'UAG 5'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $r6 = @(Find-UagVCenterVmInFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG 5' -FolderId 'group-v21')
        @($r6 | ForEach-Object { $_.vm }) | Should -Be @('vm-1') -Because 'the 6.x answer is unwrapped from value'
        @($script:Calls) | Should -Be @('GET https://vc.example.test:443/rest/vcenter/vm?filter.names=UAG%205&filter.folders=group-v21')
    }
    It 'calls nothing but the request guard, so a Verify worker can define it by name' {
        $ast = (Get-Command Find-UagVCenterVmInFolder).ScriptBlock.Ast
        $called = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
        $called | Should -Be @('ConvertFrom-Json', 'Invoke-UagRequest', 'Where-Object')
        (Get-Command Find-UagVCenterVm).Parameters.Keys | Should -Not -Contain 'FolderId' -Because 'Find-UagVCenterVm keeps its parameters (the stand-ins of other tests define it with -Name alone)'
    }
}

Describe 'Get-UagPlanNameScope: the folder a new VM goes to, or a doubt' {
    It 'is known for a folder of the INI and for no folder (the top of the datacenter)' {
        Set-Vc117
        $s = Get-Scope (New-NPlan 'X' 'Prod/UAG')
        $s.Known | Should -BeTrue; $s.Why | Should -BeExactly ''
        $s.FolderId | Should -Be 'group-v21'; $s.Path | Should -Be 'Prod/UAG'; $s.Top | Should -BeFalse
        $s.Datacenter | Should -Be 'DC 1'; $s.DatacenterId | Should -Be 'datacenter-1'; $s.VcKey | Should -Be 'vc.example.test:443'
        Get-UagNameScopeText -Scope $s | Should -BeExactly "the folder 'Prod/UAG' of datacenter 'DC 1'"
        $t = Get-Scope (New-NPlan 'X')
        $t.Known | Should -BeTrue; $t.FolderId | Should -Be 'group-v3'; $t.Path | Should -Be ''; $t.Top | Should -BeTrue
        Get-UagNameScopeText -Scope $t | Should -BeExactly "the top level of datacenter 'DC 1'"
    }
    It 'reads the folder of the INI as deployed: a workbook column of the prepared text included' {
        Set-Vc117
        $src = Write-Ini 'col.ini' (Get-IniText 'X' -Folder 'Lab')
        $row = New-Row @{ IniFile = 'col.ini'; Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Prod/UAG' }) }
        $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext @{ Interactive = $false; DeployDir = $script:Pkg; NoPlacementDiscovery = $true }
        (Get-Scope $plan).FolderId | Should -Be 'group-v21'
    }
    It 'is a doubt for the /rest generation, a target naming no datacenter, two datacenters of the name, an irregular path, an absent folder' {
        Set-Vc117 -Rest
        $r = Get-Scope (New-NPlan 'X' 'Prod/UAG')
        $r.Known | Should -BeFalse; $r.Kind | Should -Be 'rest'
        $r.Why | Should -BeExactly 'vCenter vc.example.test answers under /rest (vSphere 6.5 to 6.7), where the folder filter of the VM list is not proven yet'
        @($script:Calls).Count | Should -Be 0 -Because 'the generation alone decides'
        Set-Vc117
        (Get-Scope (New-NPlan 'X' 'Prod' 'vi://administrator%40vsphere.local@vc.example.test/DC1/Cluster1')).Why | Should -BeExactly 'the target names no datacenter in the form vi://<user>@<vCenter>/<datacenter>/host/<cluster>'
        Set-Vc117 -Datacenters '[{"datacenter":"datacenter-1","name":"DC 1"},{"datacenter":"datacenter-2","name":"DC 1"}]'
        (Get-Scope (New-NPlan 'X' 'Prod')).Why | Should -BeExactly "2 datacenters are named 'DC 1' (in different vCenter folders), and the check does not choose between them"
        Set-Vc117
        (Get-Scope (New-NPlan 'X' 'Prod//UAG')).Why | Should -BeExactly "the folder path 'Prod//UAG' holds an empty part, and how OVF Tool reads it is not known"
        $a = Get-Scope (New-NPlan 'X' 'Prod/Nope')
        $a.Known | Should -BeFalse; $a.Kind | Should -Be 'absent' -Because 'the check of a named folder reports a missing folder; the name check prints no second line'
        $a.Why | Should -BeExactly "the VM folder 'Prod/Nope' is not in datacenter 'DC 1'"
    }
    It 'is a doubt for names differing in letter case only: a datacenter, a folder of the path' {
        Set-Vc117 -Datacenters '[{"datacenter":"datacenter-1","name":"DC 1"},{"datacenter":"datacenter-2","name":"dc 1"}]'
        (Get-Scope (New-NPlan 'X' 'Prod/UAG')).Why | Should -BeExactly "the datacenters 'DC 1' and 'dc 1' differ in letter case only, and how OVF Tool matches a name is not known"
        $tree = [ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }, @{ folder = 'group-v22'; name = 'uag' }) }
        Set-Vc117 -Tree $tree
        $c = Get-Scope (New-NPlan 'X' 'Prod/UAG')
        $c.Known | Should -BeFalse
        $c.Why | Should -BeExactly "the VM folders 'UAG' and 'uag' sit side by side inside 'Prod' of datacenter 'DC 1' and differ in letter case only, and how OVF Tool matches a name is not known"
        @($script:Calls | Where-Object { $_ -match 'parent_folders=group-v11' }).Count | Should -Be 1 -Because 'the letter case is read again from the cache, with no new request'
    }
    It 'is a doubt when a request fails, and never throws' {
        $script:Routes = [ordered]@{}
        Set-Vc117
        $script:Routes.Insert(0, 'parent_folders=group-v3$', { throw [System.InvalidOperationException]::new('the stand-in broke') })
        $script:Sb = $null
        { $script:Sb = Get-Scope (New-NPlan 'X' 'Prod/UAG') } | Should -Not -Throw
        $script:Sb.Known | Should -BeFalse
        $script:Sb.Why | Should -BeLike "the VM folders at the top level of datacenter 'DC 1' could not be listed (*the stand-in broke*"
    }
    It 'asks vCenter nothing more for a folder the cache holds' {
        Set-Vc117
        $cache = @{}
        $null = Get-Scope (New-NPlan 'X' 'Prod/UAG') $cache
        $n = $script:Calls.Count
        $null = Get-Scope (New-NPlan 'Y' 'Prod/UAG') $cache
        $script:Calls.Count | Should -Be $n -Because 'one walk per folder and lookup'
        $null = Get-UagPlanFolderCheck -Plan (New-NPlan 'Z' 'Prod/UAG') -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache $cache
        $script:Calls.Count | Should -Be $n -Because 'the check of a named folder reads the same cache'
    }
}

Describe 'Split-UagNameHits: never looser than vCenter' {
    It 'one VM of the name in four places, under each of the three stand-ins' {
        $want = @{ Direct = @('vm-1'); Deep = @('vm-1', 'vm-3'); Ignored = @('vm-1', 'vm-2', 'vm-3', 'vm-4') }
        foreach ($m in 'Direct', 'Deep', 'Ignored') {
            Set-Vc117 -Mode $m -Vms $script:Four
            $scope = Get-Scope (New-NPlan 'X' 'Prod/UAG')
            $s = Get-Split (Get-Whole) $scope
            $s.Doubt | Should -BeExactly '' -Because $m
            @($s.InFolder | ForEach-Object { $_.vm } | Sort-Object) | Should -Be $want[$m] -Because "$m lists these for the folder"
            @($s.Elsewhere | ForEach-Object { $_.vm } | Sort-Object) | Should -Be @(@('vm-1', 'vm-2', 'vm-3', 'vm-4') | Where-Object { $_ -notin $want[$m] }) -Because $m
            $s.Asked | Should -BeTrue
        }
    }
    It 'a failing folder request is a doubt and every hit is in the folder' {
        Set-Vc117 -Vms $script:Four -FailFolderVm
        $s = Get-Split (Get-Whole) (Get-Scope (New-NPlan 'X' 'Prod/UAG'))
        $s.Doubt | Should -BeLike "the VMs of the folder 'Prod/UAG' of datacenter 'DC 1' could not be listed (HTTP 500*"
        @($s.InFolder).Count | Should -Be 4; @($s.Elsewhere).Count | Should -Be 0
    }
    It 'no known scope: every hit is in the folder, with no request' {
        Set-Vc117 -Vms $script:Four
        $hits = Get-Whole
        $script:Calls.Clear()
        $s = Get-Split $hits ([pscustomobject]@{ Known = $false; Why = 'a reason' })
        $s.Doubt | Should -BeExactly 'a reason'; @($s.InFolder).Count | Should -Be 4; $s.Asked | Should -BeFalse
        @($script:Calls).Count | Should -Be 0
        (Get-Split $hits $null).Doubt | Should -BeExactly 'the folder the new VM goes to is not known'
    }
    It 'an entry of the folder answer missing from the whole answer is still in the folder' {
        Set-Vc117 -Vms $script:Four
        $scope = Get-Scope (New-NPlan 'X' 'Prod/UAG')
        $s = Get-Split @() $scope
        @($s.InFolder | ForEach-Object { $_.vm }) | Should -Be @('vm-1') -Because 'a VM listed for the folder blocks, whatever the whole answer said'
    }
}

Describe 'The chain case: the folder answer decides, never a walk' {
    It 'a VM directly in Chain is in the folder under Ignored, where a walk names Chain/One/Two' {
        $tree = [ordered]@{ 'group-v3' = @(@{ folder = 'group-v40'; name = 'Chain' }); 'group-v40' = @(@{ folder = 'group-v41'; name = 'One' }); 'group-v41' = @(@{ folder = 'group-v42'; name = 'Two' }) }
        Set-Vc117 -Mode Ignored -Tree $tree -Vms @{ 'vm-8' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v40' } }
        $walk = Get-UagVmFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'X' -VmId 'vm-8' -DatacenterId 'datacenter-1'
        $walk.Known | Should -BeTrue
        $walk.Path | Should -Be 'Chain/One/Two' -Because 'the control question is refused (counted as a no) and each level has one folder saying yes'
        $s = Get-Split (Get-Whole) (Get-Scope (New-NPlan 'X' 'Chain'))
        @($s.InFolder | ForEach-Object { $_.vm }) | Should -Be @('vm-8') -Because 'a walk would call it elsewhere, and OVF Tool would delete it'
        @($s.Elsewhere).Count | Should -Be 0
    }
}

Describe 'Invoke-UagVCenterLookup: the name judged in its folder' {
    It 'a free name sends no request of the name check: only the check of a named folder reads the folder the INI names' {
        Set-Vc117 -Vms @{}
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Errors) | Should -BeNullOrEmpty
        $look.Rows[0].NameFree | Should -BeExactly 'yes'
        @($script:Calls) | Should -Be @('GET https://vc.example.test:443/api/vcenter/vm?names=X',
                                        'GET https://vc.example.test:443/api/vcenter/datacenter',
                                        'GET https://vc.example.test:443/api/vcenter/datacenter/datacenter-1',
                                        'GET https://vc.example.test:443/api/vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=group-v3',
                                        'GET https://vc.example.test:443/api/vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=group-v11')
        $plan.NameRelaxed | Should -BeFalse; $null -eq $plan.NameScope | Should -BeTrue
    }
    It 'a free name and no folder: nothing but the name query' {
        Set-Vc117 -Vms @{}
        $null = Invoke-Look @(New-NPlan 'X')
        @($script:Calls) | Should -Be @('GET https://vc.example.test:443/api/vcenter/vm?names=X')
    }
    It 'one VM elsewhere: yes (1 elsewhere), the note with its place, no id on OverwriteVmIds, the row relaxed' {
        Set-Vc117 -Vms @{ 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Errors) | Should -BeNullOrEmpty; @($look.Warnings) | Should -BeNullOrEmpty
        $look.Rows[0].NameFree | Should -BeExactly 'yes (1 elsewhere)'
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'X' is free in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: vm-2 (POWERED_ON) in another folder of datacenter 'DC 1'"
        @($plan.OverwriteVmIds).Count | Should -Be 0
        $plan.NameRelaxed | Should -BeTrue
        @($plan.ElsewhereVms | ForEach-Object { $_.vm }) | Should -Be @('vm-2')
        @($plan.NameSeen.ids) | Should -Be @('vm-2'); @($plan.NameSeen.kept) | Should -Be @('vm-2'); @($plan.NameSeen.replaceable).Count | Should -Be 0
        $plan.NameSeen.folderId | Should -Be 'group-v21'
        @(Get-VcCalls 'names=X&datacenters=datacenter-1$').Count | Should -Be 1 -Because 'one request per row tells another folder from another datacenter'
    }
    It 'a VM in another datacenter is named so' {
        Set-Vc117 -Vms @{ 'vm-4' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v121' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Lines) -join ' ' | Should -Match ([regex]::Escape('vm-4 (POWERED_OFF) in another datacenter'))
    }
    It 'one VM in the folder: the error of 0.11.6, word for word, and the folder named under the table' {
        Set-Vc117 -Vms @{ 'vm-1' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan)
        @($look.Errors) | Should -Be @("[$($plan.Label)] a VM named 'X' exists in vCenter vc.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. Use a new name, or pass -AllowOverwrite.")
        $look.Rows[0].NameFree | Should -BeExactly 'no: vm-1 POWERED_ON'
        @($look.Lines) | Should -Contain "[$($plan.Label)] 'X' is taken in the folder 'Prod/UAG' of datacenter 'DC 1', the folder the new VM goes to, or in a folder below it: vCenter lists vm-1 POWERED_ON for this folder. When the VM sits in a folder below, moving it beside this folder frees the name; VMs of the name in other folders do not count"
        $plan.NameRelaxed | Should -BeFalse
    }
    It 'under the reading anywhere below, a VM in a folder below blocks, with the way out named' {
        Set-Vc117 -Mode Deep -Vms @{ 'vm-3' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v30' } }
        $look = Invoke-Look @(New-NPlan 'X' 'Prod/UAG')
        @($look.Errors).Count | Should -Be 1
        (@($look.Lines) -join ' ') | Should -Match 'moving it beside this folder frees the name'
        Set-Vc117 -Mode Direct -Vms @{ 'vm-3' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v30' } }
        $look2 = Invoke-Look @(New-NPlan 'X' 'Prod/UAG')
        @($look2.Errors) | Should -BeNullOrEmpty -Because 'under the reading directly in, the folder below is another folder'
        $look2.Rows[0].NameFree | Should -BeExactly 'yes (1 elsewhere)'
    }
    It '-AllowOverwrite with one VM in and one out: one id on OverwriteVmIds, one warning, one note' {
        Set-Vc117 -Vms @{ 'vm-1' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v21' }; 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ AllowOverwrite = $true }
        @($look.Errors) | Should -BeNullOrEmpty
        @($look.Warnings) | Should -Be @("[$($plan.Label)] a VM named 'X' exists in vCenter vc.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it (-AllowOverwrite given)")
        @($plan.OverwriteVmIds) | Should -Be @('vm-1') -Because 'the VM elsewhere is not replaced'
        @($look.Lines | Where-Object { $_ -match 'none of these VMs is replaced: vm-2 ' }).Count | Should -Be 1
        $look.Rows[0].NameFree | Should -BeExactly 'no: vm-1 POWERED_OFF'
        @($plan.NameSeen.replaceable) | Should -Be @('vm-1'); @($plan.NameSeen.kept) | Should -Be @('vm-2')
    }
    It 'the earlier-attempt rule of a cycle resume reads the VMs in the folder only' {
        Set-Vc117 -Vms @{ 'vm-55' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v21' }; 'vm-56' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v10' } }
        $plan = New-NPlan 'X' 'Prod/UAG' -Row @{ Name = 'UAG5' }
        # The earlier attempt counts only for a row whose run folder shows a launch.
        $run = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'ovftool failed' -ErrorText 'ovftool failed' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; vmName = 'X' } }
        $look = Invoke-Look @($plan) @{ Redeploy = @{ UAG5 = 'vm-5' }; RunDir = $run }
        @($look.Errors) | Should -BeNullOrEmpty -Because 'vm-55 is the one VM of the name in the folder: the VM of the earlier attempt'
        $look.Warnings[0] | Should -Match 'it is the VM left by the earlier attempt of this run'
        @($plan.OverwriteVmIds) | Should -Be @('vm-55')
        Set-Vc117 -Vms @{ 'vm-56' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v10' } }
        $plan2 = New-NPlan 'X' 'Prod/UAG' -Row @{ Name = 'UAG5' }
        $look2 = Invoke-Look @($plan2) @{ Redeploy = @{ UAG5 = 'vm-5' }; RunDir = $run }
        @($look2.Warnings | Where-Object { $_ -match 'earlier attempt' }).Count | Should -Be 0 -Because 'a VM elsewhere is never taken for the VM of the earlier attempt (OVF Tool made it in the folder)'
        @($plan2.OverwriteVmIds).Count | Should -Be 0
        $look2.Rows[0].NameFree | Should -BeExactly 'yes (1 elsewhere)'
    }
    It 'side by side, a running VM elsewhere is a note, and a VM in the folder is judged by the rule side by side' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' }; 'vm-9' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $plan = New-NPlan 'X' 'Prod/UAG'
        $look = Invoke-Look @($plan) @{ SideBySide = $true; AllowOverwrite = $true }
        @($look.Errors) | Should -BeNullOrEmpty -Because 'OVF Tool leaves a VM outside its folder alone'
        $look.Rows[0].NameFree | Should -BeExactly 'yes (1 elsewhere)'
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' }; 'vm-9' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $look2 = Invoke-Look @(New-NPlan 'X' 'Prod/UAG') @{ SideBySide = $true; AllowOverwrite = $true }
        @($look2.Errors).Count | Should -Be 1
        $look2.Errors[0] | Should -Match 'no switch lets OVF Tool replace a VM which is not powered off'
    }
    It 'side by side, an old VM of another row counts wherever it sits: the refusal stays a name rule' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' }; 'vm-6' = @{ name = 'UAG6'; state = 'POWERED_OFF'; folder = 'group-v10' } }
        # The old VM of UAG6 sits in Lab, outside the folder the replacement of UAG5 goes to (Prod/UAG), and powered off.
        $p6 = New-NPlan 'UAG6NEW' 'Prod/UAG' -Row @{ Name = 'UAG6'; Line = 3; Fqdn = 'uag6-adm.example.test' } -Ip0 '192.0.2.61' -Ip1 '198.51.100.61'
        $p5 = New-NPlan 'UAG6' 'Prod/UAG' -Row @{ Name = 'UAG5' }
        $look = Invoke-Look @($p5, $p6) @{ SideBySide = $true; AllowOverwrite = $true }
        @($look.Errors | Where-Object { $_ -match "It is the old VM of row UAG6 \(vm-6, found under 'UAG6'" }).Count | Should -Be 1 -Because 'the old VM of a row is refused wherever it sits'
        $look.Rows[0].NameFree | Should -BeExactly 'no: vm-6 POWERED_OFF'
        @($p5.NameSeen.kept).Count | Should -Be 0 -Because 'a refused VM is never called elsewhere'
    }
    It 'without a known scope every text and request is the one of 0.11.6' {
        Set-Vc117 -Vms @{ 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $plan = New-NPlan 'X' 'Prod/UAG' 'vi://administrator%40vsphere.local@vc.example.test/DC%203/host/C1'
        $look = Invoke-Look @($plan)
        @($look.Errors) | Should -Contain "[$($plan.Label)] a VM named 'X' exists in vCenter vc.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. Use a new name, or pass -AllowOverwrite."
        $look.Rows[0].NameFree | Should -BeExactly 'no: vm-2 POWERED_ON'
        @(Get-VcCalls '&folders=').Count | Should -Be 0
        @($look.Lines) | Should -Contain "Name free of row UAG5: checked in the whole vCenter, since no datacenter named 'DC 3' is listed for the vCenter account of this run"
        $plan.NameRelaxed | Should -BeFalse
        @($plan.NameSeen.kept).Count | Should -Be 0; $plan.NameSeen.folderId | Should -BeExactly ''
    }
    It 'the /rest generation: one note per vCenter and the judgment of 0.11.6' {
        Set-Vc117 -Rest -Vms @{ 'vm-2' = @{ name = 'X'; state = 'POWERED_ON'; folder = 'group-v20' } }
        $p1 = New-NPlan 'X' 'Prod/UAG'
        $p2 = New-NPlan 'X' 'Prod/UAG' -Row @{ Name = 'UAG6'; Line = 3; Fqdn = 'uag6-adm.example.test' } -Ip0 '192.0.2.61' -Ip1 '198.51.100.61'
        $look = Invoke-Look @($p1, $p2)
        @($look.Errors).Count | Should -BeGreaterThan 1
        @($look.Lines | Where-Object { $_ -like 'Name free: vCenter vc.example.test answers under /rest*' }).Count | Should -Be 1
        @(Get-VcCalls 'names=[^&]+&(filter\.)?folders=').Count | Should -Be 0
    }
    It 'the doubt lines name the rows of one reason once' {
        Set-Vc117 -Vms @{ 'vm-2' = @{ name = 'X'; state = 'POWERED_OFF'; folder = 'group-v20' }; 'vm-3' = @{ name = 'Y'; state = 'POWERED_OFF'; folder = 'group-v20' } }
        $t3 = 'vi://administrator%40vsphere.local@vc.example.test/DC%203/host/C1'
        $look = Invoke-Look @((New-NPlan 'X' 'Prod' $t3), (New-NPlan 'Y' 'Prod' $t3 -Row @{ Name = 'UAG6'; Line = 3; Fqdn = 'uag6-adm.example.test' } -Ip0 '192.0.2.61' -Ip1 '198.51.100.61'))
        @($look.Lines | Where-Object { $_ -like 'Name free of rows UAG5, UAG6: checked in the whole vCenter, since *' }).Count | Should -Be 1
    }
}

Describe 'In place: a replacement under the name of the old VM' {
    BeforeAll {
        function New-IPlan([string]$Folder = 'Prod/UAG') { return (New-NPlan 'UAG5' $Folder -Ip0 '192.0.2.50' -Ip1 '198.51.100.50') }
    }
    It 'the old VM in another folder: no error, the line naming where it sits, OldVmInTarget no, OverwriteVmIds empty' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' } }
        $plan = New-IPlan
        $look = Invoke-Look @($plan) @{ InPlace = $true }
        @($look.Errors) | Should -BeNullOrEmpty; @($look.Warnings) | Should -BeNullOrEmpty
        @($look.Lines) | Should -Contain "[$($plan.Label)] -InPlace under the same VM name 'UAG5': the old VM (vm-5) sits in the folder 'Prod/UAG/Old' of datacenter 'DC 1', outside the folder the replacement goes to (the folder 'Prod/UAG' of datacenter 'DC 1'), so it is neither renamed nor deleted (OVF Tool replaces a VM of the name in the folder of the new VM only: not yet proven in the lab): it stays powered off as the rollback under its own name. Once the replacement is in service two VMs carry the name 'UAG5'; delete or rename the old one after the soak period, before the next cycle of this row."
        $plan.OldVmInTarget | Should -Be 'no'
        $plan.OldVmWhere | Should -BeExactly "the folder 'Prod/UAG/Old' of datacenter 'DC 1'"
        @($plan.OverwriteVmIds).Count | Should -Be 0
        $look.Rows[0].NameFree | Should -BeExactly 'yes (1 elsewhere)'
        @($plan.NameSeen.kept) | Should -Be @('vm-5'); @($plan.NameSeen.ids) | Should -Be @('vm-5')
        $plan.NameRelaxed | Should -BeTrue
        $plan.OldVmId | Should -Be 'vm-5'
    }
    It 'the old VM in the folder: the error of 0.11.6' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' } }
        $plan = New-IPlan
        $look = Invoke-Look @($plan) @{ InPlace = $true }
        @($look.Errors) | Should -Be @("[$($plan.Label)] -InPlace under the same VM name 'UAG5': after the export and the shutdown, ovftool --overwrite DELETES the old VM and deploys the replacement under its name; the export under export/<Name>/ (with the previous OVA) is the rollback. Give the replacement another name in the INI (the old VM then stays powered off as the rollback), pass -RenameOld (the old VM is renamed first and kept), let the new VM go to another VM folder ([General] folder; not yet proven in the lab), or pass -AllowOverwrite.")
        $plan.OldVmInTarget | Should -Be 'yes'
        $look.Rows[0].NameFree | Should -BeExactly 'no: the old VM holds it'
    }
    It '-AllowOverwrite with the old VM elsewhere: no DELETES warning, and the old VM is not on OverwriteVmIds' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v10' } }
        $plan = New-IPlan
        $look = Invoke-Look @($plan) @{ InPlace = $true; AllowOverwrite = $true }
        @($look.Warnings | Where-Object { $_ -match 'DELETES' }).Count | Should -Be 0
        @($look.Lines) | Should -Contain "[$($plan.Label)] -AllowOverwrite: ovftool --overwrite does not delete the old VM (vm-5), which sits outside the folder the replacement goes to"
        @($plan.OverwriteVmIds).Count | Should -Be 0
    }
    It '-RenameOld is judged as in 0.11.6' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' } }
        $plan = New-IPlan
        $look = Invoke-Look @($plan) @{ InPlace = $true; RenameOld = $true }
        @($look.Errors) | Should -BeNullOrEmpty
        $look.Rows[0].NameFree | Should -BeExactly 'after the rename of the old VM'
        @($look.Lines | Where-Object { $_ -match 'is renamed to .UAG5-old.' }).Count | Should -Be 1
        @(Get-VcCalls '&folders=').Count | Should -Be 0 -Because 'no scope is needed: the rename frees the name'
    }
    It 'a resume finds and judges the old VM by its recorded id' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v30' }; 'vm-7' = @{ name = 'UAG5'; state = 'POWERED_OFF'; folder = 'group-v10' } }
        $plan = New-IPlan
        $look = Invoke-Look @($plan) @{ InPlace = $true; OldVm = @{ UAG5 = @{ id = 'vm-5'; name = 'UAG5'; renamedTo = '' } } }
        @($look.Errors) | Should -BeNullOrEmpty -Because 'the id decides which VM is the old VM; the other one sits elsewhere'
        $plan.OldVmId | Should -Be 'vm-5'
        $look.Rows[0].NameFree | Should -BeExactly 'yes (2 elsewhere)'
        @($plan.NameSeen.kept | Sort-Object) | Should -Be @('vm-5', 'vm-7')
    }
}

Describe 'Two VMs under the name of the old VM: the refusal says where each sits' {
    It 'the first sentence of 0.11.6, then the places, then what follows; never the advice to rename the VM of the appliance' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' }; 'vm-7' = @{ name = 'UAG5'; state = 'POWERED_OFF'; folder = 'group-v30' } }
        $plan = New-NPlan 'UAG5NEW' 'Prod/UAG' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'
        $look = Invoke-Look @($plan) @{ InPlace = $true }
        @($look.Errors).Count | Should -Be 1
        $e = $look.Errors[0]
        $e | Should -Match ('^' + [regex]::Escape("[$($plan.Label)] -InPlace: 2 VMs are named 'UAG5' in vCenter vc.example.test (vm-5 POWERED_ON, vm-7 POWERED_OFF); the script does not choose between them. "))
        $e | Should -Match ([regex]::Escape("Where they sit: vm-5 (POWERED_ON) in the folder 'Prod/UAG' of datacenter 'DC 1'; vm-7 (POWERED_OFF) in the folder 'Prod/UAG/Old' of datacenter 'DC 1'. The one powered off may be the rollback of an earlier cycle of this row: delete or rename it in vCenter once it is no longer needed"))
        $e | Should -Not -Match 'a name of its own in vCenter' -Because 'the script never tells the administrator to rename a VM because its name exists somewhere in vCenter'
    }
    It 'a VM whose folder is not read says so' {
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' }; 'vm-7' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v121' } }
        $look = Invoke-Look @(New-NPlan 'UAG5NEW' 'Prod/UAG' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50') @{ InPlace = $true }
        $look.Errors[0] | Should -Match ([regex]::Escape('vm-7 (POWERED_ON) with its folder not read. The script finds the old VM by the name in the VmName column, so this name has to belong to one VM of vCenter alone'))
    }
    It 'the placement note says the same, with no id to name' {
        $tok = 't'
        Set-Vc117 -Vms @{ 'vm-5' = @{ name = 'UAG5'; state = 'POWERED_ON'; folder = 'group-v21' }; 'vm-7' = @{ name = 'UAG5'; state = 'POWERED_OFF'; folder = 'group-v30' } }
        $pl = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token $tok -VmName 'UAG5'
        $pl.Found | Should -BeFalse
        @($pl.Notes) | Should -Be @("2 VMs are named 'UAG5' in vCenter vc.example.test: vm-5 (POWERED_ON), vm-7 (POWERED_OFF); the script does not choose between them, so no placement is read. The one powered off may be the rollback of an earlier cycle of this row: delete or rename it in vCenter once it is no longer needed, and the next run finds the VM of the appliance under its name")
    }
}

Describe 'The refusal of the old VM''s name and the checks between rows are unchanged' {
    It 'side by side, a replacement named like the VM it replaces is refused, whatever folder it goes to' {
        $plan = [pscustomobject]@{ Name = 'UAG5'; VmName = 'UAG5' }
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan $plan | Should -Match '^the replacement would take the VM name .UAG5., the name of the VM it replaces'
    }
    It 'two rows with one NewName into two folders are still refused' {
        $src = Write-Ini 'two.ini' (Get-IniText 'TEMPLATE')
        $r1 = New-Row @{ Name = 'A'; IniFile = 'two.ini'; NewName = 'SAME'; Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Prod/UAG' }, [pscustomobject]@{ Header = '[General] ip0'; Section = 'General'; Key = 'ip0'; Value = '192.0.2.71' }) }
        $r2 = New-Row @{ Name = 'B'; Line = 3; IniFile = 'two.ini'; NewName = 'SAME'; Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Lab' }, [pscustomobject]@{ Header = '[General] ip0'; Section = 'General'; Key = 'ip0'; Value = '192.0.2.72' }) }
        foreach ($r in $r1, $r2) { $r | Add-Member -NotePropertyName IniPath -NotePropertyValue $src -Force }
        $c = Get-UagDeployConflicts -EnabledRows @($r1, $r2) -IniRoot $script:Work -Plans @([pscustomobject]@{ Name = 'A'; Path = $src }, [pscustomobject]@{ Name = 'B'; Path = $src })
        @($c.Errors | Where-Object { $_ -match "^VM name 'SAME' is used by " }).Count | Should -Be 1 -Because 'the stock package keys log-<name>.txt and <name>.cfg on the VM name'
    }
}

Describe 'The table: yes (N elsewhere) in green, and the line under it' {
    BeforeAll {
        function Set-Colors([bool]$On) { $env:OMNISSA_UI_COLOR = $(if ($On) { '1' } else { '0' }); Initialize-UiStyle }
        function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
        function Strip([string]$Text) { return ($Text -replace "$([char]27)\[[0-9;]*m", '') }
        $script:Look9 = [pscustomobject]@{ Lines = @(); Rows = @(
            [pscustomobject]@{ Row = 'UAG1'; Label = 'u1.ini'; NewVm = 'uag1_26.09.1'; NameFree = 'yes (1 elsewhere)'; OldVm = ''; OldVmState = ''; VCenter = 'vc.example.test' },
            [pscustomobject]@{ Row = 'UAG2'; Label = 'u2.ini'; NewVm = 'uag2_26.09.1'; NameFree = 'no: vm-41 POWERED_OFF'; OldVm = ''; OldVmState = ''; VCenter = 'vc.example.test' },
            [pscustomobject]@{ Row = 'UAG3'; Label = 'u3.ini'; NewVm = 'uag3_26.09.1'; NameFree = 'yes'; OldVm = ''; OldVmState = ''; VCenter = 'vc.example.test' }) }
        $script:UiPendingSection = ''; $script:UiSectionEmpty = $false
    }
    AfterAll { Set-Colors $false }
    It 'green for yes (N elsewhere) and for yes, red for a no, in the colored, plain and stacked forms' {
        foreach ($w in 160, 40) {
            Set-Colors $true
            $c = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look9 -Width $w }
            Set-Colors $false
            $p = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look9 -Width $w }
            for ($i = 0; $i -lt $p.Count; $i++) { (Strip $c[$i]) | Should -BeExactly $p[$i] -Because "line $i at width $w" }
            Set-Colors $true
            $ok = $script:ui.Ok; $warn = $script:ui.Warn; $r = $script:ui.Reset
            @($c | Where-Object { $_.Contains("$($ok)yes (1 elsewhere)$($r)") }).Count | Should -Be 1 -Because "width $w"
            @($c | Where-Object { $_.Contains("$($ok)yes$($r)") }).Count | Should -Be 1
            @($c | Where-Object { $_.Contains("$($warn)no: vm-41 POWERED_OFF$($r)") }).Count | Should -Be 1
            Set-Colors $false
        }
    }
    It 'the line under the table keeps its prefix and explains (N elsewhere) only when a row reads so' {
        Set-Colors $false
        $l = Out-Lines { Write-UagVCenterLookupReport -Look $script:Look9 -Width 160 }
        $at = [array]::IndexOf($l, @($l | Where-Object { $_ -like '  Name free: *' })[0])
        $at | Should -BeGreaterThan 0 -Because 'the prefix of the line stays'
        Flat $l[$at..($l.Count - 1)] | Should -BeExactly 'Name free: yes when no VM in the folder the new VM goes to holds its name; (N elsewhere): VMs of the name in other folders, named below, none of them replaced (OVF Tool replaces a VM of the name in the folder of the new VM only, the top level of the datacenter for an INI naming no folder: read from the stock script and the OVF Tool options, not yet proven in the lab; the check after each child reads these VMs by their ids).'
        $plain = [pscustomobject]@{ Lines = @(); Rows = @($script:Look9.Rows[1], $script:Look9.Rows[2]) }
        (Out-Lines { Write-UagVCenterLookupReport -Look $plain -Width 160 }) | Should -Contain '  Name free: yes when no VM in the folder the new VM goes to holds its name.'
    }
}
