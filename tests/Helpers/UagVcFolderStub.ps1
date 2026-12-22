# A stand-in vCenter for the tests of 0.11.7 (the name of a new VM checked in
# its own VM folder): Invoke-WebRequest as a route table, as in
# tests/UAD.Fix0113.Tests.ps1, with two datacenters, a tree of VM folders and
# VMs of one name in several folders. Dot-sourced by the test files
# tests/UAD.Fix0117.*.Tests.ps1 after tests/Helpers/UagTestSupport.ps1 and the
# functions of the script. The filter 'folders=' is answered in one of three
# ways (Set-Vc117 -Mode): Direct (a VM is listed for the folder it sits in),
# Deep (for every folder above it too) and Ignored (the filter is not applied:
# every VM of the name is listed, and the control question about the host
# folder is refused). Every route the table does not know throws. Nothing
# reaches a network.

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

# DC 1 (datacenter-1): group-v3 at its top; Prod (v11) > UAG (v21) > Old (v30); Prod > Horizon (v20); Lab (v10);
# Chain (v40) > One (v41) > Two (v42). DC 2 (datacenter-2): group-v103 at its top; Prod (v111) > UAG (v121).
$script:DefaultTree = [ordered]@{
    'group-v3'   = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' }, @{ folder = 'group-v40'; name = 'Chain' })
    'group-v11'  = @(@{ folder = 'group-v21'; name = 'UAG' }, @{ folder = 'group-v20'; name = 'Horizon' })
    'group-v21'  = @(@{ folder = 'group-v30'; name = 'Old' })
    'group-v40'  = @(@{ folder = 'group-v41'; name = 'One' })
    'group-v41'  = @(@{ folder = 'group-v42'; name = 'Two' })
    'group-v103' = @(@{ folder = 'group-v111'; name = 'Prod' })
    'group-v111' = @(@{ folder = 'group-v121'; name = 'UAG' })
}
$script:DcRoots = @{ 'datacenter-1' = @{ vm = 'group-v3'; host = 'group-h4'; name = 'DC 1' }; 'datacenter-2' = @{ vm = 'group-v103'; host = 'group-h104'; name = 'DC 2' } }

function Set-Vc117 {
    # -Mode: Direct, Deep or Ignored. -Vms: id -> @{ name; state; folder }. -Rest: the 6.x generation.
    # -Datacenters: the answer of the datacenter list. -Tree: another folder tree. -FailFolderVm: the VM
    # list with a folder filter answers HTTP 500. -FailDcVm: the VM list with a datacenter filter answers
    # HTTP 500. -FailDetail: GET /vcenter/vm/{vm} answers HTTP 500. -FailNames: the first N whole-vCenter
    # name queries answer HTTP 503. The power routes change the state of a VM of -Vms (Power: a log).
    param([ValidateSet('Direct', 'Deep', 'Ignored')][string]$Mode = 'Direct', [hashtable]$Vms = @{}, [switch]$Rest,
          [string]$Datacenters = '[{"datacenter":"datacenter-1","name":"DC 1"},{"datacenter":"datacenter-2","name":"DC 2"}]',
          [System.Collections.IDictionary]$Tree, [switch]$FailFolderVm, [switch]$FailDcVm, [switch]$FailDetail, [int]$FailNames = 0)
    $script:Calls.Clear(); $script:Routes = [ordered]@{}
    $script:UagVcFlavor = @{}; if ($Rest) { $script:UagVcFlavor['vc.example.test:443'] = 'rest' }
    $script:RestGen = [bool]$Rest; $script:VcMode = $Mode; $script:Vms = $Vms; $script:FailNamesLeft = $FailNames
    $script:Power = [System.Collections.Generic.List[string]]::new()
    # A copy, so a test which edits the tree (a folder renamed or gone) leaves the next test the default one.
    $from = if ($Tree) { $Tree } else { $script:DefaultTree }
    $script:Tree = [ordered]@{}
    foreach ($k in @($from.Keys)) { $script:Tree[$k] = @($from[$k] | ForEach-Object { @{ folder = $_.folder; name = $_.name } }) }
    $script:Parent = @{}
    foreach ($k in @($script:Tree.Keys)) { foreach ($c in @($script:Tree[$k])) { $script:Parent[[string]$c.folder] = [string]$k } }
    $script:DcJson = $Datacenters
    $base = if ($Rest) { '/rest' } else { '/api' }
    $f = if ($Rest) { 'filter\.' } else { '' }
    $script:Wrap = { param([string]$json) if ($script:RestGen) { return (JsonText ('{"value":' + $json + '}')) } return (JsonText $json) }
    $script:VmOut = { param([object[]]$ids) & $script:Wrap (ConvertTo-Json -Compress -InputObject @(@($ids) | ForEach-Object { [ordered]@{ name = [string]$script:Vms[$_].name; vm = $_; power_state = [string]$script:Vms[$_].state } })) }
    $script:DcOf = { param([string]$fid) $x = $fid; while ($script:Parent.ContainsKey($x)) { $x = $script:Parent[$x] }; foreach ($d in $script:DcRoots.Keys) { if ($script:DcRoots[$d].vm -eq $x) { return $d } }; return '' }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/datacenter$"] = { & $script:Wrap $script:DcJson }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/datacenter/(datacenter-\d+)$"] = {
        param([string]$u)
        $id = [regex]::Match($u, '(datacenter-\d+)$').Groups[1].Value
        $d = $script:DcRoots[$id]
        & $script:Wrap ('{"name":"' + $d.name + '","host_folder":"' + $d.host + '","vm_folder":"' + $d.vm + '"}')
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/folder\?${f}type=VIRTUAL_MACHINE&${f}parent_folders=([^&]+)$"] = {
        param([string]$u)
        $id = [regex]::Match($u, 'parent_folders=([^&]+)$').Groups[1].Value
        $kids = @(if ($script:Tree.Contains($id)) { $script:Tree[$id] | ForEach-Object { [ordered]@{ folder = $_.folder; name = $_.name; type = 'VIRTUAL_MACHINE' } } })
        & $script:Wrap (ConvertTo-Json -InputObject @($kids) -Compress)
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm\?${f}names=([^&]+)&${f}folders=([^&]+)$"] = if ($FailFolderVm) { { throw (New-StubHttpError -StatusCode 500) } } else {
        {
            param([string]$u)
            $m = [regex]::Match($u, 'names=([^&]+)&(?:filter\.)?folders=([^&]+)$')
            $name = [uri]::UnescapeDataString($m.Groups[1].Value); $fid = [uri]::UnescapeDataString($m.Groups[2].Value)
            $isHost = @($script:DcRoots.Values | Where-Object { $_.host -eq $fid }).Count -gt 0
            if ($isHost) { if ($script:VcMode -eq 'Ignored') { throw (New-StubHttpError -StatusCode 400) }; return (& $script:VmOut @()) }
            $ids = @($script:Vms.Keys | Sort-Object | Where-Object { [string]$script:Vms[$_].name -eq $name } | Where-Object {
                $at = [string]$script:Vms[$_].folder
                if ($script:VcMode -eq 'Ignored') { return $true }
                if ($at -eq $fid) { return $true }
                if ($script:VcMode -eq 'Deep') { $x = $at; while ($script:Parent.ContainsKey($x)) { $x = $script:Parent[$x]; if ($x -eq $fid) { return $true } } }
                return $false })
            & $script:VmOut $ids
        }
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm\?${f}names=([^&]+)&${f}datacenters=([^&]+)$"] = if ($FailDcVm) { { throw (New-StubHttpError -StatusCode 500) } } else {
        {
            param([string]$u)
            $m = [regex]::Match($u, 'names=([^&]+)&(?:filter\.)?datacenters=([^&]+)$')
            $name = [uri]::UnescapeDataString($m.Groups[1].Value); $dc = [uri]::UnescapeDataString($m.Groups[2].Value)
            & $script:VmOut @($script:Vms.Keys | Sort-Object | Where-Object { [string]$script:Vms[$_].name -eq $name -and (& $script:DcOf ([string]$script:Vms[$_].folder)) -eq $dc })
        }
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm\?${f}names=([^&]+)$"] = {
        param([string]$u)
        if ($script:FailNamesLeft -gt 0) { $script:FailNamesLeft--; throw (New-StubHttpError -StatusCode 503) }
        $name = [uri]::UnescapeDataString([regex]::Match($u, 'names=([^&]+)$').Groups[1].Value)
        & $script:VmOut @($script:Vms.Keys | Sort-Object | Where-Object { [string]$script:Vms[$_].name -eq $name })
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm/(vm-\d+)/power$"] = {
        param([string]$u)
        $id = [regex]::Match($u, '(vm-\d+)/power$').Groups[1].Value
        if (-not $script:Vms.ContainsKey($id)) { throw (New-StubHttpError -StatusCode 404) }
        & $script:Wrap ('{"state":"' + $script:Vms[$id].state + '"}')
    }
    $script:Routes["^POST https://vc\.example\.test:443$base/vcenter/vm/(vm-\d+)/(power\?action=|power/)(start|stop)$"] = {
        param([string]$u)
        $m = [regex]::Match($u, '(vm-\d+)/(?:power\?action=|power/)(start|stop)$')
        $id = $m.Groups[1].Value; $act = $m.Groups[2].Value
        $script:Power.Add("$act $id")
        if ($script:Vms.ContainsKey($id)) { $script:Vms[$id].state = $(if ($act -eq 'start') { 'POWERED_ON' } else { 'POWERED_OFF' }) }
        return (New-StubResponse -StatusCode 204 -ContentType 'text/plain' -Content '')
    }
    $script:Routes["^POST https://vc\.example\.test:443$base/vcenter/vm/(vm-\d+)/guest/power\?action=shutdown$"] = {
        param([string]$u)
        $id = [regex]::Match($u, '(vm-\d+)/guest').Groups[1].Value
        $script:Power.Add("shutdown $id")
        if ($script:Vms.ContainsKey($id)) { $script:Vms[$id].state = 'POWERED_OFF' }
        return (New-StubResponse -StatusCode 204 -ContentType 'text/plain' -Content '')
    }
    $script:Routes["^GET https://vc\.example\.test:443$base/vcenter/vm/(vm-\d+)$"] = if ($FailDetail) { { throw (New-StubHttpError -StatusCode 500) } } else {
        {
            param([string]$u)
            $id = [regex]::Match($u, '(vm-\d+)$').Groups[1].Value
            if (-not $script:Vms.ContainsKey($id)) { throw (New-StubHttpError -StatusCode 404) }
            & $script:Wrap ('{"name":"' + $script:Vms[$id].name + '","power_state":"' + $script:Vms[$id].state + '"}')
        }
    }
}
function Get-Scope($Plan, [hashtable]$Cache = @{}) { return (Get-UagPlanNameScope -Plan $Plan -VcHost 'vc.example.test' -Port 443 -Token 't' -Cache $Cache) }
function Get-Split([object[]]$Hits, $Scope, [string]$Name = 'X') { return (Split-UagNameHits -Hits $Hits -Scope $Scope -VcHost 'vc.example.test' -Port 443 -Token 't' -Name $Name) }
function Get-Whole([string]$Name = 'X') { return @(Find-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name $Name) }
function Get-VcCalls([string]$Pattern) { return @($script:Calls | Where-Object { $_ -match $Pattern }) }
