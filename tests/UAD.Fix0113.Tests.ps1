# UAG-Automated-Deploy.ps1 0.11.3: the VM folder joins the placement discovery:
# the new appliance goes to the same location in vCenter as
# the one it replaces. The discovery read the datacenter, the cluster, the host, the
# datastore and the port groups, and no VM folder. Three calls of the vSphere
# Automation API are new (docs/NOT-YET-PROVEN.md, 113-1 and 113-3): the VM
# folder at the top of a datacenter, the folders inside a folder, and whether
# a folder holds a VM. These tests pin the shapes the code was written for,
# with a stand-in folder tree which answers both ways a vCenter may read 'a VM
# in a folder'. Invoke-WebRequest is a stub with a route table; nothing
# reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0113-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')

    # ---- The web layer: a route table, as in UAD.Placement.Tests.ps1 ----
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $script:Routes = [ordered]@{}
    function Invoke-WebRequest {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $script:Calls.Add("$Method $Uri")
        foreach ($k in $script:Routes.Keys) { if ("$Method $Uri" -match $k) { return (& $script:Routes[$k] "$Uri") } }
        throw "STUB: unexpected $Method $Uri"
    }
    function JsonText([string]$t) { return New-StubResponse -ContentType 'application/json' -Content $t }

    # ---- The stand-in vCenter: one datacenter, a tree of VM folders, one VM ----
    # group-v3 is the VM folder at the top of datacenter-1. Lab, Prod, Prod/Horizon, Prod/UAG, Prod/UAG/Old.
    $script:Tree = [ordered]@{
        'group-v3'  = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' })
        'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }, @{ folder = 'group-v20'; name = 'Horizon' })
        'group-v21' = @(@{ folder = 'group-v30'; name = 'Old' })
    }
    $script:Parent = @{ 'group-v11' = 'group-v3'; 'group-v10' = 'group-v3'; 'group-v21' = 'group-v11'; 'group-v20' = 'group-v11'; 'group-v30' = 'group-v21' }
    function Set-Vc {
        # -VmFolder: the folder vm-5 (UAG1) sits in; '' for a VM no folder lists. -Deep: vCenter answers
        # yes for every folder above the VM too. -Rest: the 6.x generation. -NoRoot: the datacenter
        # detail names no VM folder. -FailFolders: the folder list answers HTTP 403.
        # -AllYes: the VM list ignores its folder filter and names the VM for every folder asked about.
        # -NoHostFolder: the datacenter detail names no host folder (no control question is asked).
        # -FailHostFolder: the VM list refuses the question about the host folder (HTTP 400).
        param([string]$VmFolder = 'group-v21', [switch]$Deep, [switch]$Rest, [switch]$NoRoot, [switch]$FailFolders, [switch]$AllYes, [switch]$NoHostFolder, [switch]$FailHostFolder)
        $script:Calls.Clear(); $script:Routes = [ordered]@{}
        $script:UagVcFlavor = @{}; if ($Rest) { $script:UagVcFlavor['vc.example.test:443'] = 'rest' }
        $script:VmFolder = $VmFolder; $script:Deep = [bool]$Deep; $script:RestGen = [bool]$Rest; $script:AllYes = [bool]$AllYes; $script:FailHostFolder = [bool]$FailHostFolder
        $base = if ($Rest) { '/rest' } else { '/api' }
        $f = if ($Rest) { 'filter\.' } else { '' }
        $wrap = { param([string]$json) if ($script:RestGen) { return (JsonText ('{"value":' + $json + '}')) } return (JsonText $json) }
        $script:Wrap = $wrap
        $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/datacenter/datacenter-1$"] = if ($NoRoot) { { & $script:Wrap '{"name":"DC 1"}' } } elseif ($NoHostFolder) { { & $script:Wrap '{"name":"DC 1","vm_folder":"group-v3"}' } } else { { & $script:Wrap '{"name":"DC 1","datastore_folder":"group-s5","host_folder":"group-h4","network_folder":"group-n6","vm_folder":"group-v3"}' } }
        $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/folder\?${f}type=VIRTUAL_MACHINE&${f}parent_folders=([^&]+)$"] = if ($FailFolders) { { throw (New-StubHttpError -StatusCode 403) } } else {
            {
                param([string]$u)
                $id = [regex]::Match($u, 'parent_folders=([^&]+)$').Groups[1].Value
                $kids = if ($script:Tree.Contains($id)) { @($script:Tree[$id] | ForEach-Object { [ordered]@{ folder = $_.folder; name = $_.name; type = 'VIRTUAL_MACHINE' } }) } else { @() }
                & $script:Wrap (ConvertTo-Json -InputObject @($kids) -Compress)
            }
        }
        $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm\?${f}names=UAG1&${f}folders=([^&]+)$"] = {
            param([string]$u)
            $id = [regex]::Match($u, 'folders=([^&]+)$').Groups[1].Value
            if ($script:FailHostFolder -and $id -eq 'group-h4') { throw (New-StubHttpError -StatusCode 400) }
            $in = ($script:AllYes -or ($script:VmFolder -and $id -eq $script:VmFolder))
            if (-not $in -and $script:Deep -and $script:VmFolder) {
                $up = $script:VmFolder
                while ($script:Parent.ContainsKey($up)) { $up = $script:Parent[$up]; if ($up -eq $id) { $in = $true; break } }
            }
            # Another VM of the same name sits at the top and in Lab: the VM id decides, never the name.
            $list = @()
            if ($id -in @('group-v3', 'group-v10')) { $list += [ordered]@{ name = 'UAG1'; vm = 'vm-99'; power_state = 'POWERED_OFF' } }
            if ($in) { $list += [ordered]@{ name = 'UAG1'; vm = 'vm-5'; power_state = 'POWERED_ON' } }
            & $script:Wrap (ConvertTo-Json -InputObject @($list) -Compress)
        }
    }
    function Get-FolderOf { return (Get-UagVmFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1' -VmId 'vm-5' -DatacenterId 'datacenter-1') }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The VM folders of a datacenter (the three calls of 0.11.3)' {
    It 'reads the VM folder at the top of a datacenter from its detail' {
        Set-Vc
        Get-UagVcVmRootFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1' | Should -Be 'group-v3'
        $script:Calls[0] | Should -Be 'GET https://vc.example.test:443/api/vcenter/datacenter/datacenter-1'
        Set-Vc -NoRoot
        Get-UagVcVmRootFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1' | Should -Be '' -Because 'a detail with no vm_folder names none'
    }
    It 'lists the VM folders inside one folder, sorted by name' {
        Set-Vc
        $k = @(Get-UagVcChildFolders -VcHost 'vc.example.test' -Port 443 -Token 't' -ParentId 'group-v3')
        @($k | ForEach-Object { "$($_.Id)=$($_.Name)" }) | Should -Be @('group-v10=Lab', 'group-v11=Prod')
        $script:Calls[0] | Should -Be 'GET https://vc.example.test:443/api/vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=group-v3' -Because 'only VM folders are asked for, and only the ones directly inside'
        @(Get-UagVcChildFolders -VcHost 'vc.example.test' -Port 443 -Token 't' -ParentId 'group-v10').Count | Should -Be 0
    }
    It 'leaves out an entry with no id or no name' {
        Set-Vc
        $script:Routes.Insert(0, 'parent_folders=group-x$', { JsonText '[{"folder":"","name":"NoId"},{"folder":"group-y","name":""},{"folder":"group-z","name":"Good"}]' })
        @(Get-UagVcChildFolders -VcHost 'vc.example.test' -Port 443 -Token 't' -ParentId 'group-x' | ForEach-Object { $_.Name }) | Should -Be @('Good')
    }
    It 'refuses a list which names the folder asked about: the parent filter was not applied, and no path can be trusted' {
        Set-Vc
        $script:Routes.Insert(0, 'parent_folders=group-x$', { JsonText '[{"folder":"group-z","name":"Good"},{"folder":"group-x","name":"Self"}]' })
        { Get-UagVcChildFolders -VcHost 'vc.example.test' -Port 443 -Token 't' -ParentId 'group-x' } | Should -Throw "*listed the folder 'group-x' among the folders inside it*did not apply the filter parent_folders*"
        # A vCenter which answers every VM folder for every parent: the list of the numbered lists throws, the folder of a VM is not known.
        $script:Routes.Insert(0, 'parent_folders=', { JsonText '[{"folder":"group-v3","name":"vm"},{"folder":"group-v11","name":"Prod"},{"folder":"group-v21","name":"UAG"}]' })
        { Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1' } | Should -Throw '*did not apply the filter parent_folders*'
        $r = Get-FolderOf
        $r.Known | Should -BeFalse -Because 'a flat list would turn Prod/UAG into UAG, a folder OVF Tool does not find'
        $r.Note | Should -Match 'could not be read .*did not apply the filter parent_folders'
    }
    It 'lists every VM folder of a datacenter with its path, for the numbered list' {
        Set-Vc
        $l = Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1'
        $l.RootId | Should -Be 'group-v3'
        @($l.Folders | ForEach-Object { $_.Path }) | Should -Be @('Lab', 'Prod', 'Prod/Horizon', 'Prod/UAG', 'Prod/UAG/Old')
        @($l.Folders | Where-Object { $_.Path -eq 'Prod/UAG' })[0].Id | Should -Be 'group-v21'
        $l.Truncated | Should -BeFalse
    }
    It 'stops at the limit and says so' {
        Set-Vc
        $l = Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1' -Limit 2
        @($l.Folders).Count | Should -Be 2
        $l.Truncated | Should -BeTrue
    }
    It 'returns no folder when the datacenter names no VM folder, and throws when the list cannot be read' {
        Set-Vc -NoRoot
        $l = Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1'
        $l.RootId | Should -Be ''; @($l.Folders).Count | Should -Be 0
        @($script:Calls | Where-Object { $_ -match '/vcenter/folder' }).Count | Should -Be 0
        Set-Vc -FailFolders
        { Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1' } | Should -Throw '*HTTP 403*'
    }
    It 'speaks the 6.x generation: the filter prefix and the value wrapper' {
        Set-Vc -Rest
        $l = Get-UagVcVmFolderList -VcHost 'vc.example.test' -Port 443 -Token 't' -DatacenterId 'datacenter-1'
        @($l.Folders | ForEach-Object { $_.Path }) | Should -Be @('Lab', 'Prod', 'Prod/Horizon', 'Prod/UAG', 'Prod/UAG/Old')
        $script:Calls[0] | Should -Be 'GET https://vc.example.test:443/rest/vcenter/datacenter/datacenter-1'
        $script:Calls[1] | Should -Be 'GET https://vc.example.test:443/rest/vcenter/folder?filter.type=VIRTUAL_MACHINE&filter.parent_folders=group-v3'
    }
}

Describe 'The VM folder of one VM (Get-UagVmFolder)' {
    It 'finds the folder of a VM two folders down, when a folder says yes only for a VM directly in it' {
        Set-Vc -VmFolder 'group-v21'
        $r = Get-FolderOf
        $r.Known | Should -BeTrue; $r.Path | Should -Be 'Prod/UAG'; $r.FolderId | Should -Be 'group-v21'; $r.Note | Should -Be ''
        @($script:Calls | Where-Object { $_ -match 'names=UAG1&folders=group-v30$' }).Count | Should -Be 1 -Because 'the folders inside the one found are asked too: a yes there would lead further down'
    }
    It 'finds the same folder when vCenter says yes for every folder above the VM too' {
        Set-Vc -VmFolder 'group-v21' -Deep
        $r = Get-FolderOf
        $r.Known | Should -BeTrue; $r.Path | Should -Be 'Prod/UAG' -Because 'the chain of yes is followed down to the last folder which says yes'
        $r.FolderId | Should -Be 'group-v21'
    }
    It 'reads a VM at the top of its datacenter as no folder, both ways' {
        Set-Vc -VmFolder 'group-v3'
        $r = Get-FolderOf
        $r.Known | Should -BeTrue; $r.Path | Should -Be ''; $r.FolderId | Should -Be 'group-v3'
        Set-Vc -VmFolder 'group-v3' -Deep
        (Get-FolderOf).Path | Should -Be ''
    }
    It 'finds a folder at the first level and one at the third' {
        Set-Vc -VmFolder 'group-v10'
        (Get-FolderOf).Path | Should -Be 'Lab'
        Set-Vc -VmFolder 'group-v30'
        (Get-FolderOf).Path | Should -Be 'Prod/UAG/Old'
        Set-Vc -VmFolder 'group-v30' -Deep
        (Get-FolderOf).Path | Should -Be 'Prod/UAG/Old'
    }
    It 'matches the VM by its id: another VM of the same name in a folder does not answer for it' {
        # vm-99, also named UAG1, sits at the top and in Lab; vm-5 sits in Prod/Horizon.
        Set-Vc -VmFolder 'group-v20'
        $r = Get-FolderOf
        $r.Path | Should -Be 'Prod/Horizon'
    }
    It 'says so when no folder lists the VM, and when the limit is reached' {
        Set-Vc -VmFolder ''
        $r = Get-FolderOf
        $r.Known | Should -BeFalse; $r.Path | Should -Be ''
        $r.Note | Should -Be "no VM folder of its datacenter lists 'UAG1' (vm-5)"
        Set-Vc -VmFolder 'group-v30'
        $r2 = Get-UagVmFolder -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1' -VmId 'vm-5' -DatacenterId 'datacenter-1' -Limit 2
        $r2.Known | Should -BeFalse
        $r2.Note | Should -Be "the VM folder of 'UAG1' was not found in the first 2 VM folders of its datacenter"
    }
    It 'never throws: a request which fails, and a datacenter with no VM folder, are a note' {
        Set-Vc -FailFolders
        $r = $null
        { $script:Rf = Get-FolderOf } | Should -Not -Throw
        $script:Rf.Known | Should -BeFalse
        $script:Rf.Note | Should -Match '^the VM folders of vCenter vc\.example\.test could not be read \(HTTP 403'
        Set-Vc -NoRoot
        $r = Get-FolderOf
        $r.Known | Should -BeFalse
        $r.Note | Should -Be "vCenter vc.example.test names no VM folder for the datacenter of 'UAG1'"
    }
    It 'names no folder when the VM list does not apply its folder filter: the host folder says yes' {
        Set-Vc -VmFolder 'group-v21' -AllYes
        $r = Get-FolderOf
        $r.Known | Should -BeFalse
        $r.Note | Should -Be "vCenter vc.example.test lists 'UAG1' in folders it cannot be in at once: its VM list does not apply the folder filter, so the VM folder cannot be told"
        @($script:Calls | Where-Object { $_ -match 'folders=group-h4$' }).Count | Should -Be 1 -Because 'the host folder, which holds no VM, is asked about once, first'
        @($script:Calls | Where-Object { $_ -match 'folders=group-v' }).Count | Should -Be 0 -Because 'nothing more is asked once the filter is known not to work'
    }
    It 'names no folder when two folders side by side both say yes (a datacenter detail with no host folder)' {
        Set-Vc -VmFolder 'group-v21' -AllYes -NoHostFolder
        $r = Get-FolderOf
        $r.Known | Should -BeFalse
        $r.Note | Should -Match 'its VM list does not apply the folder filter'
    }
    It 'takes a refusal of the question about the host folder as a no, and goes on' {
        Set-Vc -VmFolder 'group-v21' -FailHostFolder
        $r = Get-FolderOf
        $r.Known | Should -BeTrue; $r.Path | Should -Be 'Prod/UAG' -Because 'a vCenter which refuses the control question still gets its folder read'
    }
    It 'asks the control question, then the folders, with a VM where it belongs' {
        Set-Vc -VmFolder 'group-v21'
        $r = Get-FolderOf
        $r.Known | Should -BeTrue
        $script:Calls[0] | Should -Be 'GET https://vc.example.test:443/api/vcenter/datacenter/datacenter-1'
        $script:Calls[1] | Should -Be 'GET https://vc.example.test:443/api/vcenter/vm?names=UAG1&folders=group-h4'
    }
    It 'speaks the 6.x generation' {
        Set-Vc -VmFolder 'group-v21' -Rest
        $r = Get-FolderOf
        $r.Known | Should -BeTrue; $r.Path | Should -Be 'Prod/UAG'
        @($script:Calls | Where-Object { $_ -match '/rest/vcenter/vm\?filter\.names=UAG1&filter\.folders=group-v21$' }).Count | Should -Be 1
    }
}

Describe 'The placement of a VM with its folder (Get-UagVmPlacement -WithFolder)' {
    BeforeAll {
        function Set-PlacementRoutes {
            # The routes of the placement of 0.10.0 for vm-5 (UAG1) in DC 1, cluster C1, host esx1.
            $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
            $script:Routes['^GET .*/api/vcenter/vm/vm-5$'] = { JsonText '{"name":"UAG1","power_state":"POWERED_ON","disks":{"2000":{"label":"Hard disk 1","backing":{"vmdk_file":"[DS One] UAG1/UAG1.vmdk"}}},"nics":{"4000":{"label":"Network adapter 1","backing":{"type":"STANDARD_PORTGROUP","network":"network-11","network_name":"DMZ Internet"}}}}' }
            $script:Routes['^GET .*/api/vcenter/datacenter$'] = { JsonText '[{"datacenter":"datacenter-1","name":"DC 1"}]' }
            $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&datacenters=datacenter-1$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
            $script:Routes['^GET .*/api/vcenter/cluster\?datacenters=datacenter-1$'] = { JsonText '[{"cluster":"domain-c8","name":"C1","drs_enabled":true,"ha_enabled":true}]' }
            $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&clusters=domain-c8$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
            $script:Routes['^GET .*/api/vcenter/host\?clusters=domain-c8$'] = { JsonText '[{"host":"host-20","name":"esx1.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"}]' }
            $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&hosts=host-20$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        }
    }
    It 'reads no folder unless asked: not one folder call, and the placement says it was not asked' {
        Set-Vc; Set-PlacementRoutes
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1'
        $p.Found | Should -BeTrue; $p.Datacenter | Should -Be 'DC 1'
        $p.VmFolderAsked | Should -BeFalse; $p.VmFolderKnown | Should -BeFalse; $p.VmFolder | Should -Be ''
        @($script:Calls | Where-Object { $_ -match '/vcenter/folder|/vcenter/datacenter/|folders=' }).Count | Should -Be 0 -Because 'a run which fills no target makes the calls of 0.11.2, no more'
    }
    It 'reads the folder with -WithFolder, after the datacenter is known' {
        Set-Vc -VmFolder 'group-v21'; Set-PlacementRoutes
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1' -WithFolder
        $p.VmFolderAsked | Should -BeTrue; $p.VmFolderKnown | Should -BeTrue; $p.VmFolder | Should -Be 'Prod/UAG'; $p.VmFolderNote | Should -Be ''
        $p.Cluster | Should -Be 'C1'; $p.Datastore | Should -Be 'DS One' -Because 'the rest of the placement is read as before'
        @($p.Notes).Count | Should -Be 0
    }
    It 'a folder which cannot be read leaves the rest of the placement whole, with its own note' {
        Set-Vc -FailFolders; Set-PlacementRoutes
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1' -WithFolder
        $p.Found | Should -BeTrue; $p.Datacenter | Should -Be 'DC 1'; $p.Cluster | Should -Be 'C1'; $p.Datastore | Should -Be 'DS One'
        $p.VmFolderAsked | Should -BeTrue; $p.VmFolderKnown | Should -BeFalse
        $p.VmFolderNote | Should -Match 'could not be read'
        @($p.Notes).Count | Should -Be 0 -Because 'Notes explain a key which could not be filled; a folder not read stops nothing'
    }
    It 'does not look for a folder when the datacenter is not known' {
        Set-Vc; Set-PlacementRoutes
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&datacenters=datacenter-1$'] = { JsonText '[]' }
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1' -WithFolder
        $p.VmFolderKnown | Should -BeFalse
        $p.VmFolderNote | Should -Be "the datacenter of 'UAG1' is not known, so its VM folder was not looked for"
        @($script:Calls | Where-Object { $_ -match '/vcenter/folder|folders=' }).Count | Should -Be 0
    }
}

Describe 'The placement on the console' {
    BeforeAll {
        function New-Pl([hashtable]$Over) {
            $p = [ordered]@{ Found = $true; VmId = 'vm-5'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; DatacenterId = 'datacenter-1'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                             HostName = 'esx1.example.test'; HostId = 'host-20'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }
                             VmFolderAsked = $true; VmFolderKnown = $true; VmFolder = 'Prod/UAG'; VmFolderNote = ''; Candidates = @(); Notes = @() }
            foreach ($k in $Over.Keys) { $p[$k] = $Over[$k] }
            return [pscustomobject]$p
        }
    }
    It 'shows the VM folder under the datacenter' {
        $l = @(Get-UagPlacementLines -Placement (New-Pl @{}) -VcHost 'vc.example.test')
        $l[1] | Should -Be '    datacenter : DC 1'
        $l[2] | Should -Be '    VM folder  : Prod/UAG'
        $l[3] | Should -Be '    cluster    : C1 (DRS on)'
    }
    It 'says the top level for a VM in no folder, and not read for a folder which could not be read' {
        @(Get-UagPlacementLines -Placement (New-Pl @{ VmFolder = '' }) -VcHost 'vc.example.test')[2] | Should -Be '    VM folder  : (none: the top level of the datacenter)'
        @(Get-UagPlacementLines -Placement (New-Pl @{ VmFolderKnown = $false; VmFolder = '' }) -VcHost 'vc.example.test')[2] | Should -Be '    VM folder  : not read'
    }
    It 'has no folder line for a placement read without it, as before 0.11.3' {
        $l = @(Get-UagPlacementLines -Placement (New-Pl @{ VmFolderAsked = $false }) -VcHost 'vc.example.test')
        ($l -join "`n") | Should -Not -Match 'VM folder'
        $l[2] | Should -Be '    cluster    : C1 (DRS on)'
        $old = [pscustomobject]@{ VmName = 'UAG1'; VmId = 'vm-5'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; Cluster = 'C1'; DrsEnabled = $true; HostName = 'h'; Datastore = 'd'; Networks = [ordered]@{ netInternet = 'n' } }
        (@(Get-UagPlacementLines -Placement $old -VcHost 'vc.example.test') -join "`n") | Should -Not -Match 'VM folder' -Because 'a placement object of an earlier shape has no such property'
    }
    It 'names the folder in the one-line summary' {
        Get-UagPlacementSummary -Placement (New-Pl @{}) | Should -Be 'datacenter DC 1, VM folder Prod/UAG, cluster C1, host esx1.example.test, datastore DS1, netInternet = DMZ-Internet, netManagementNetwork = DMZ-Mgmt'
        Get-UagPlacementSummary -Placement (New-Pl @{ VmFolder = '' }) | Should -Not -Match 'VM folder'
    }
}

Describe 'The prepared INI: [General] folder goes with a target taken from a placement' {
    BeforeAll {
        $script:PVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        $script:Placement = $null
        $script:FolderList = $null; $script:FolderListFails = $false
        $script:VcCalls = [System.Collections.Generic.List[string]]::new()
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) $script:VcCalls.Add("login $VcHost"); return 'tok-prep' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Get-UagVmPlacement {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId, [switch]$WithFolder)
            $script:VcCalls.Add("placement $VmName folder=$([bool]$WithFolder)")
            return $script:Placement
        }
        function Get-UagVCenterList {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$Kind, [string]$DatacenterId, [string]$ClusterId)
            $script:VcCalls.Add("list $Kind")
            switch ($Kind) {
                'datacenter' { return @([pscustomobject]@{ Kind = 'datacenter'; Id = 'datacenter-1'; Name = 'DC 1' }) }
                'cluster'    { return @([pscustomobject]@{ Kind = 'cluster'; Id = 'domain-c8'; Name = 'C1'; DrsEnabled = $true; HaEnabled = $true }) }
                'host'       { return @([pscustomobject]@{ Kind = 'host'; Id = 'host-20'; Name = 'esx1.example.test'; ConnectionState = 'CONNECTED'; PowerState = 'POWERED_ON' }) }
                'datastore'  { return @([pscustomobject]@{ Kind = 'datastore'; Id = 'datastore-1'; Name = 'DS1'; Type = 'VMFS'; FreeSpaceGB = 100.5; CapacityGB = 200 }) }
                'network'    { return @([pscustomobject]@{ Kind = 'network'; Id = 'network-1'; Name = 'DMZ-Internet'; Type = 'STANDARD_PORTGROUP' }, [pscustomobject]@{ Kind = 'network'; Id = 'network-2'; Name = 'DMZ-Mgmt'; Type = 'DISTRIBUTED_PORTGROUP' }) }
            }
        }
        function Get-UagVcVmFolderList {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$DatacenterId, [int]$Limit)
            $script:VcCalls.Add("folders $DatacenterId")
            if ($script:FolderListFails) { throw 'HTTP 403: no right to read folders' }
            return $script:FolderList
        }
        function New-FolderList([string[]]$Paths, [switch]$Truncated, [string]$Root = 'group-v3') {
            $i = 0
            return [pscustomobject]@{ RootId = $Root; Truncated = [bool]$Truncated; Folders = @(foreach ($p in $Paths) { $i++; [pscustomobject]@{ Id = "group-v$i"; Name = @($p -split '/')[-1]; Path = $p } }) }
        }
        function Test-UiInteractive { return $false }
        $script:PAnswers = [System.Collections.Generic.Queue[string]]::new()
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString) $script:Asked.Add($Prompt); $script:UiInputEnded = $false; if ($script:PAnswers.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:PAnswers.Dequeue() }
        function Set-PAnswers([string[]]$A) { $script:PAnswers.Clear(); $script:Asked.Clear(); foreach ($x in $A) { $script:PAnswers.Enqueue($x) } }
        function New-PRow([hashtable]$Over) {
            $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = ''; Overrides = @() }
            foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
            return $r
        }
        function Write-PIni([string]$Name, [string]$Text) { $p = Join-Path $script:Work $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
        function New-Placement([hashtable]$Over) {
            $p = [ordered]@{ Found = $true; VmId = 'vm-5'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; DatacenterId = 'datacenter-1'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                             HostName = 'esx1.example.test'; HostId = 'host-20'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }
                             VmFolderAsked = $true; VmFolderKnown = $true; VmFolder = 'Prod/UAG'; VmFolderNote = ''; Candidates = @(); Notes = @() }
            foreach ($k in $Over.Keys) { $p[$k] = $Over[$k] }
            return [pscustomobject]$p
        }
        function New-PCtx([hashtable]$Over) {
            $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:PVcCred; VCenter = 'vc.example.test'; DatacenterFolderGiven = $true }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        # An INI lacking target, ds and both networks of its option, and naming no folder.
        $script:Bare = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ndeploymentOption=twonic`nip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        function Get-Fills($p) { $f = @{}; foreach ($x in $p.Fills) { $f[$x.Key] = $x }; return $f }
    }
    BeforeEach { $script:VcCalls.Clear(); $script:FolderListFails = $false; $script:FolderList = New-FolderList @('Lab', 'Prod', 'Prod/UAG') }

    Context 'with no console' {
        It 'fills the folder of the VM being replaced, next to the target it comes with' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'f1.ini' $script:Bare
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            @($p.Errors) | Should -BeNullOrEmpty
            $f = Get-Fills $p
            @($f.Keys | Sort-Object) | Should -Be @('ds', 'folder', 'netInternet', 'netManagementNetwork', 'target')
            $f['folder'].Value | Should -Be 'Prod/UAG'
            $f['folder'].Origin | Should -Be "discovered from VM 'UAG1' (VM folder Prod/UAG)"
            $f['folder'].Section | Should -Be 'General'
            $p.Text | Should -Match '(?m)^folder=Prod/UAG\r?$'
            @($script:VcCalls) | Should -Contain 'placement UAG1 folder=True'
            [IO.File]::ReadAllText($src) | Should -BeExactly $script:Bare -Because 'the INI of the administrator is never written'
            $plan = Get-UagDeployPlan -Row (New-PRow @{}) -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $p
            $plan.AllErrors | Should -BeNullOrEmpty
            $plan.Ini['General']['folder'] | Should -Be 'Prod/UAG' -Because 'the child reads the folder from the prepared INI, and the stock script hands it to OVF Tool as --vmFolder'
            # 0.11.5: the folder is one key of the group of its VM, after the four keys of 0.11.2.
            $block = @(Get-UagPreparedLines -Plans @($plan))
            $at = [array]::IndexOf($block, '    From VM UAG1 (DC 1, C1, DRS on):')
            $at | Should -BeGreaterThan 0
            $block[$at + 5] | Should -BeExactly '      folder                Prod/UAG'
            $f['folder'].Source | Should -BeExactly 'VM UAG1'; $f['folder'].Detail | Should -BeExactly ''
        }
        It 'never changes a folder the INI names, and does not read one for it' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'f2.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`nfolder=Mine/Own`n"))
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            (Get-Fills $p).ContainsKey('folder') | Should -BeFalse
            $p.Text | Should -Match '(?m)^folder=Mine/Own\r?$'
            @($script:VcCalls) | Should -Contain 'placement UAG1 folder=False'
        }
        It 'leaves the folder to an INI which names its own target' {
            # The INI names where the VM goes; only ds is missing. The folder of another VM is not put under this target.
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'f3.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://u@vc.example.test/DC0/host/C0`nnetInternet=N1`nnetManagementNetwork=N2`n"))
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            @((Get-Fills $p).Keys) | Should -Be @('ds')
            @($script:VcCalls) | Should -Contain 'placement UAG1 folder=False'
            ($p.Notes -join "`n") | Should -Not -Match 'folder'
        }
        It 'a workbook column [General] folder names the folder, and none is read' {
            $script:Placement = New-Placement @{}
            $src = Write-PIni 'f4.ini' $script:Bare
            $row = New-PRow @{ Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Site B/UAG' }) }
            $p = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-PCtx @{}) 6>$null
            @($p.Errors) | Should -BeNullOrEmpty
            $folderFills = @($p.Fills | Where-Object { $_.Key -eq 'folder' })
            $folderFills.Count | Should -Be 1
            $folderFills[0].Value | Should -Be 'Site B/UAG'
            @($script:VcCalls) | Should -Contain 'placement UAG1 folder=False' -Because 'the cell of the row is the word of the administrator'
        }
        It 'writes no folder key for a VM at the top of its datacenter, and says so' {
            $script:Placement = New-Placement @{ VmFolder = '' }
            $src = Write-PIni 'f5.ini' $script:Bare
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            (Get-Fills $p).ContainsKey('folder') | Should -BeFalse
            $p.Text | Should -Not -Match '(?m)^folder='
            ($p.Notes -join "`n") | Should -Match 'folder: no VM folder; the new UAG1NEW is created at the top level of its datacenter, as the placement it copies'
        }
        It 'goes on as before 0.11.3 when the folder cannot be read, with one note' {
            $script:Placement = New-Placement @{ VmFolderKnown = $false; VmFolder = ''; VmFolderNote = 'the VM folders of vCenter vc.example.test could not be read (HTTP 403: Forbidden)' }
            $src = Write-PIni 'f6.ini' $script:Bare
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath $src -Context (New-PCtx @{}) 6>$null
            @($p.Errors) | Should -BeNullOrEmpty
            @((Get-Fills $p).Keys | Sort-Object) | Should -Be @('ds', 'netInternet', 'netManagementNetwork', 'target') -Because 'the keys of 0.11.2 are filled as before'
            ($p.Notes -join "`n") | Should -Match 'folder: the VM folder was not read \(the VM folders of vCenter vc\.example\.test could not be read \(HTTP 403: Forbidden\)\); the new UAG1NEW is created at the top level of its datacenter unless a folder is named, in the INI \(\[General\] folder\) or in a workbook column of this name'
            ($p.Warnings -join "`n") | Should -Not -Match 'folder'
        }
        It 'a placement of an earlier shape (no folder fields) fills what it filled' {
            $old = [pscustomobject]@{ Found = $true; VmId = 'vm-5'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; DatacenterId = 'datacenter-1'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                                      HostName = 'esx1.example.test'; HostId = 'host-20'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }; Candidates = @(); Notes = @() }
            $script:Placement = $old
            $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'f7.ini' $script:Bare) -Context (New-PCtx @{}) 6>$null
            @((Get-Fills $p).Keys | Sort-Object) | Should -Be @('ds', 'netInternet', 'netManagementNetwork', 'target')
            ($p.Notes -join "`n") | Should -Not -Match 'folder'
        }
    }

    Context 'the guided questions' {
        It 'shows the folder in the placement and takes it with yes at the one question' {
            $script:Placement = New-Placement @{}
            Set-PAnswers @('')      # Enter = yes, the same placement
            $out = Out-Lines { $script:P1 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g1.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            $flat = Flat $out
            $flat | Should -Match 'datacenter : DC 1 VM folder : Prod/UAG cluster : C1 \(DRS on\)'
            $flat | Should -Match 'Missing in x\.ini: \[General\] target, ds, netInternet, netManagementNetwork\. The INI names no VM folder either \(\[General\] folder\)\.'
            $script:Asked[0] | Should -Be 'Deploy the new UAG1NEW to the same placement? (Y/n)'
            @($script:Asked).Count | Should -Be 1 -Because 'the folder is part of the same placement: no question of its own'
            (Get-Fills $script:P1)['folder'].Value | Should -Be 'Prod/UAG'
            @($script:VcCalls | Where-Object { $_ -like 'folders*' }).Count | Should -Be 0 -Because 'the list of folders is read only for the numbered lists'
        }
        It 'says under the placement why a folder was not read' {
            $script:Placement = New-Placement @{ VmFolderKnown = $false; VmFolder = ''; VmFolderNote = 'no VM folder of its datacenter lists ''UAG1'' (vm-5)' }
            Set-PAnswers @('')
            $out = Out-Lines { $script:P2 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g2.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            $flat = Flat $out
            $flat | Should -Match 'VM folder : not read'
            $flat | Should -Match "\[note\] VM folder: no VM folder of its datacenter lists 'UAG1' \(vm-5\)"
            (Get-Fills $script:P2).ContainsKey('folder') | Should -BeFalse
        }
        It 'after a no the numbered lists offer the VM folders by their path, the folder of the old VM as the default' {
            $script:Placement = New-Placement @{}
            # no; cluster 1; the VM folder: Enter takes the default; datastore 1; Internet 1; Management 2.
            Set-PAnswers @('n', '1', '', '1', '1', '2')
            $out = Out-Lines { $script:P3 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g3.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            $flat = Flat $out
            $flat | Should -Match "VM folder in datacenter 'DC 1' for the new UAG1NEW 1\) Lab 2\) Prod 3\) Prod/UAG 0\) no folder: the top level of datacenter 'DC 1'"
            ($script:Asked -join "`n") | Should -Match 'Enter a number \(0-3\) \[3\]' -Because 'the folder of the VM being replaced is the default'
            $f = Get-Fills $script:P3
            $f['folder'].Value | Should -Be 'Prod/UAG'
            $f['folder'].Origin | Should -Be 'chosen from the lists (VM folder Prod/UAG)'
            $f['target'].Origin | Should -Match '^chosen from the lists'
            # 0.11.5: the group of the block of the plan, the place of the target in its heading.
            $f['folder'].Source | Should -BeExactly 'the numbered lists'; $f['target'].Source | Should -BeExactly 'the numbered lists'
            $f['target'].SourceDetail | Should -BeExactly 'DC 1, C1, DRS on'
            # The order of the lists: the cluster, then the folder, then the datastore and the port groups.
            $at = @('list cluster', 'folders datacenter-1', 'list datastore', 'list network') | ForEach-Object { $script:VcCalls.IndexOf($_) }
            ($at -join ',') | Should -Be (($at | Sort-Object) -join ',')
            @($at | Where-Object { $_ -lt 0 }).Count | Should -Be 0
        }
        It 'another folder is chosen by its number, and entry 0 is the top level of the datacenter' {
            $script:Placement = New-Placement @{}
            Set-PAnswers @('n', '1', '1', '1', '1', '2')
            $null = Out-Lines { $script:P4 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g4.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            (Get-Fills $script:P4)['folder'].Value | Should -Be 'Lab'
            Set-PAnswers @('n', '1', '0', '1', '1', '2')
            $null = Out-Lines { $script:P5 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g5.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            (Get-Fills $script:P5).ContainsKey('folder') | Should -BeFalse
            $script:P5.Text | Should -Not -Match '(?m)^folder='
            ($script:P5.Notes -join "`n") | Should -Match 'folder: no VM folder; the new UAG1NEW is created at the top level of its datacenter'
        }
        It 'with no VM to copy from, the lists offer the folders with no default' {
            $script:Placement = [pscustomobject]@{ Found = $false; VmId = ''; VmName = 'UAG1'; PowerState = ''; Datacenter = ''; DatacenterId = ''; Cluster = ''; ClusterId = ''; DrsEnabled = $null; HostName = ''; HostId = ''; Datastore = ''
                                                   Networks = [ordered]@{ netInternet = ''; netManagementNetwork = ''; netBackendNetwork = '' }; VmFolderAsked = $true; VmFolderKnown = $false; VmFolder = ''; VmFolderNote = ''; Candidates = @(); Notes = @("no VM named 'UAG1' in vCenter vc.example.test") }
            Set-PAnswers @('1', '2', '1', '1', '2')      # cluster 1, folder 2 (Prod), datastore 1, Internet 1, Management 2
            $null = Out-Lines { $script:P6 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g6.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            ($script:Asked -join "`n") | Should -Match 'Enter a number \(0-3\)(\r?\n|$)' -Because 'with no VM to copy from there is no default folder'
            (Get-Fills $script:P6)['folder'].Value | Should -Be 'Prod'
        }
        It 'asks nothing about a folder when the datacenter holds none, or when the list cannot be read' {
            $script:Placement = New-Placement @{}
            $script:FolderList = New-FolderList @()
            Set-PAnswers @('n', '1', '1', '1', '2')      # no folder question: cluster, datastore, the two port groups
            $out = Out-Lines { $script:P7 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g7.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            (Flat $out) | Should -Match "VM folder: datacenter 'DC 1' holds no VM folder; the new UAG1NEW goes to its top level"
            ($script:Asked -join "`n") | Should -Not -Match 'VM folder'
            (Get-Fills $script:P7).ContainsKey('folder') | Should -BeFalse
            @($script:P7.Errors) | Should -BeNullOrEmpty
            $script:FolderListFails = $true
            Set-PAnswers @('n', '1', '1', '1', '2')
            $null = Out-Lines { $script:P8 = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g8.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            @((Get-Fills $script:P8).Keys | Sort-Object) | Should -Be @('ds', 'netInternet', 'netManagementNetwork', 'target') -Because 'the lists of 0.11.2 still fill their keys'
            ($script:P8.Notes -join "`n") | Should -Match "folder: the VM folder was not read \(the VM folders of datacenter 'DC 1' could not be read \(HTTP 403: no right to read folders\)\)"
        }
        It 'says when a datacenter holds more folders than the list shows' {
            $script:Placement = New-Placement @{}
            $script:FolderList = New-FolderList @('Lab', 'Prod', 'Prod/UAG') -Truncated
            Set-PAnswers @('n', '1', '3', '1', '1', '2')
            $out = Out-Lines { $null = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'g9.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) }
            (Flat $out) | Should -Match "\[note\] datacenter 'DC 1' holds more VM folders than the 3 listed here; a folder not listed is named in the INI \(\[General\] folder\) or in a workbook column of this name"
        }
        It 'offers the answers of the lists, the folder among them, to the following row' {
            $script:Placement = New-Placement @{}
            $ctx = New-PCtx @{ Interactive = $true }
            Set-PAnswers @('n', '1', '1', '1', '1', '2')     # row 1: folder 1 (Lab)
            $null = Out-Lines { $null = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-PIni 'h1.ini' $script:Bare) -Context $ctx }
            Set-PAnswers @('n', '')                           # row 2: no to its own placement, Enter = the same answers
            $out = Out-Lines { $script:P9 = Get-UagPreparedIni -Row (New-PRow @{ Name = 'UAG2' }) -IniPath (Write-PIni 'h2.ini' $script:Bare) -Context $ctx }
            (Flat $out) | Should -Match 'Chosen for UAG1: datacenter DC 1, VM folder Lab, cluster C1'
            $f = Get-Fills $script:P9
            $f['folder'].Value | Should -Be 'Lab'
            $f['folder'].Origin | Should -Be 'chosen from the lists (as for UAG1) (VM folder Lab)'
            $f['folder'].Source | Should -BeExactly 'the numbered lists, as answered for UAG1'
        }
    }
}
