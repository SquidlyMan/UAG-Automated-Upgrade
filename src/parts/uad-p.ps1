
# =============================================================================
#  SECTION P - Placement discovery, the text edits of the prepared INI, the
#  rename of the old VM and the Workspace ONE Intelligence references (0.10.0). Function level only:
#  the plan, the cycle and the dispatch call these. Every vCenter shape here
#  is taken from UAG-Replace, unless its function says otherwise;
#  docs/NOT-YET-PROVEN.md names what is not yet proven.
# =============================================================================

# ---- P.1 The VM detail and the inventory lists ------------------------------

function ConvertTo-UagVcEntries {
    # The devices of a VM detail in one form. The 7 and 8 API answers 'disks'
    # and 'nics' as a map keyed by the device id ({"4000":{...}}), the 6.x
    # API as a list of key and value ([{"key":"4000","value":{...}}]); source:
    # UAG-Replace. Returns one object per device with
    # Key and Value, in the order of the numeric key (the device ids count up
    # per adapter, so 4000 is the first NIC and 4001 the second), or in the
    # given order when a key is not a number.
    param($Value)
    if ($null -eq $Value) { return @() }
    $out = [System.Collections.Generic.List[object]]::new()
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($k in @($Value.Keys)) { $out.Add([pscustomobject]@{ Key = [string]$k; Value = $Value[$k] }) }
    } elseif ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        foreach ($e in $Value) {
            if ($null -eq $e) { continue }
            if ($e -is [pscustomobject] -and $e.PSObject.Properties['value']) { $out.Add([pscustomobject]@{ Key = [string](Get-UagProp $e 'key'); Value = $e.value }) }
            else { $out.Add([pscustomobject]@{ Key = ''; Value = $e }) }
        }
    } elseif (@($Value.PSObject.Properties).Count -eq 2 -and $Value.PSObject.Properties['key'] -and $Value.PSObject.Properties['value']) {
        # One entry of the list form whose array PowerShell unrolled on the way here.
        $out.Add([pscustomobject]@{ Key = [string]$Value.key; Value = $Value.value })
    } else {
        foreach ($p in $Value.PSObject.Properties) { $out.Add([pscustomobject]@{ Key = [string]$p.Name; Value = $p.Value }) }
    }
    if ($out.Count -gt 1 -and @($out | Where-Object { $_.Key -notmatch '^\d+$' }).Count -eq 0) {
        return @($out | Sort-Object -Stable -Property @{ Expression = { [long]$_.Key } })
    }
    return @($out)
}

function ConvertTo-UagVmDetail {
    # The parsed answer of GET /vcenter/vm/{vm} in one form for both API
    # generations (pure: no request). Returns VmId, Name, PowerState, Disks
    # (Key, Label, VmdkFile, Datastore: the name between the brackets of
    # 'backing.vmdk_file', which reads '[datastore] folder/disk.vmdk') and
    # Nics in adapter order (Key, Label, NetworkName: 'backing.network_name',
    # the port group, empty for a distributed port group; NetworkId:
    # 'backing.network', the id to resolve through GET /vcenter/network;
    # BackingType). Source: UAG-Replace.
    param($Detail, [string]$VmId)
    # The two device properties are read from the object itself: a function
    # returning a list of one entry would hand over the entry, not the list.
    $rawDisks = $null; $rawNics = $null
    if ($Detail -is [System.Collections.IDictionary]) {
        if ($Detail.Contains('disks')) { $rawDisks = $Detail['disks'] }
        if ($Detail.Contains('nics')) { $rawNics = $Detail['nics'] }
    } elseif ($null -ne $Detail) {
        if ($Detail.PSObject.Properties['disks']) { $rawDisks = $Detail.disks }
        if ($Detail.PSObject.Properties['nics']) { $rawNics = $Detail.nics }
    }
    $disks = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @(ConvertTo-UagVcEntries -Value $rawDisks)) {
        $backing = Get-UagProp $e.Value 'backing'
        $file = [string](Get-UagProp $backing 'vmdk_file')
        $ds = ''
        if ($file -match '^\[(?<ds>.+?)\](?: |$)') { $ds = $Matches['ds'] }
        $disks.Add([pscustomobject]@{ Key = $e.Key; Label = [string](Get-UagProp $e.Value 'label'); VmdkFile = $file; Datastore = $ds })
    }
    $nics = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @(ConvertTo-UagVcEntries -Value $rawNics)) {
        $backing = Get-UagProp $e.Value 'backing'
        $nics.Add([pscustomobject]@{ Key = $e.Key; Label = [string](Get-UagProp $e.Value 'label'); NetworkName = [string](Get-UagProp $backing 'network_name')
                                    NetworkId = [string](Get-UagProp $backing 'network'); BackingType = [string](Get-UagProp $backing 'type') })
    }
    return [pscustomobject]@{ VmId = $VmId; Name = [string](Get-UagProp $Detail 'name'); PowerState = [string](Get-UagProp $Detail 'power_state')
                              Disks = @($disks); Nics = @($nics) }
}

function Get-UagVCenterVmDetail {
    # GET /vcenter/vm/{vm} on the generation of this vCenter, normalized by
    # ConvertTo-UagVmDetail. Throws when the request fails (HTTP 404: no VM
    # holds this id).
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$VmId)
    $d = Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path "/vcenter/vm/$([uri]::EscapeDataString($VmId))"
    return (ConvertTo-UagVmDetail -Detail $d -VmId $VmId)
}

function Get-UagVCenterList {
    # One list of the vCenter inventory for the numbered lists and the
    # placement search: GET /vcenter/datacenter, /cluster, /host, /datastore
    # or /network, filtered by 'datacenters=<id>' (-DatacenterId) or, for
    # hosts, by 'clusters=<id>' (-ClusterId, which wins over the datacenter);
    # the 6.x generation takes the same filters with the prefix 'filter.'.
    # Source: UAG-Replace (the list call, its filter names and the lists asked
    # for). Returns one object per entry, sorted by name: Kind, Id (the
    # managed object id), Name, and per kind DrsEnabled and HaEnabled
    # (cluster; $null when the answer does not carry the flag),
    # ConnectionState and PowerState (host), Type, FreeSpaceGB and CapacityGB
    # (datastore), Type (network: STANDARD_PORTGROUP, DISTRIBUTED_PORTGROUP or
    # OPAQUE_NETWORK).
    param([string]$VcHost, [int]$Port, [string]$Token,
          [Parameter(Mandatory)][ValidateSet('datacenter', 'cluster', 'host', 'datastore', 'network')][string]$Kind,
          [string]$DatacenterId, [string]$ClusterId, [string]$NetworkId)
    # -NetworkId (0.10.1): one network by its id, 'networks=<id>' (the
    # network kind only; it wins over the datacenter).
    $q = [ordered]@{}
    if ($Kind -eq 'network' -and $NetworkId) { $q['networks'] = $NetworkId }
    elseif ($Kind -eq 'host' -and $ClusterId) { $q['clusters'] = $ClusterId }
    elseif ($Kind -ne 'datacenter' -and $DatacenterId) { $q['datacenters'] = $DatacenterId }
    $flag = {
        param($o, [string]$n)
        $p = $o.PSObject.Properties[$n]
        if ($null -eq $p -or $null -eq $p.Value) { return $null }
        return [bool]$p.Value
    }
    $gb = {
        param($o, [string]$n)
        $v = Get-UagProp $o $n
        if ($null -eq $v) { return $null }
        return [math]::Round(([double]$v) / 1GB, 1)
    }
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($i in @(Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path "/vcenter/$Kind" -Query $q)) {
        if ($null -eq $i) { continue }
        $o = [ordered]@{ Kind = $Kind; Id = [string](Get-UagProp $i $Kind); Name = [string](Get-UagProp $i 'name') }
        switch ($Kind) {
            'cluster'   { $o['DrsEnabled'] = (& $flag $i 'drs_enabled'); $o['HaEnabled'] = (& $flag $i 'ha_enabled') }
            'host'      { $o['ConnectionState'] = [string](Get-UagProp $i 'connection_state'); $o['PowerState'] = [string](Get-UagProp $i 'power_state') }
            'datastore' { $o['Type'] = [string](Get-UagProp $i 'type'); $o['FreeSpaceGB'] = (& $gb $i 'free_space'); $o['CapacityGB'] = (& $gb $i 'capacity') }
            'network'   { $o['Type'] = [string](Get-UagProp $i 'type') }
        }
        $items.Add([pscustomobject]$o)
    }
    return @($items | Sort-Object -Stable -Property Name)
}

function Test-UagVmInContainer {
    # $true when the VM is inside one datacenter, cluster or host: GET
    # /vcenter/vm?names=<name>&datacenters=<id> (or clusters=, hosts=), one
    # candidate at a time and never without the filter (source: UAG-Replace). The answer is matched on the VM id, so a
    # second VM under the same name elsewhere cannot answer for this one.
    # 0.11.3: 'folders' asks the same of one VM folder (the VM list takes the
    # filter 'folders' as it takes 'datacenters'; not in UAG-Replace, written
    # from the published list of filters, confirmed on vSphere 8:
    # docs/NOT-YET-PROVEN.md, 113-3).
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$VmName, [Parameter(Mandatory)][string]$VmId,
          [Parameter(Mandatory)][ValidateSet('datacenters', 'clusters', 'hosts', 'folders')][string]$Filter, [Parameter(Mandatory)][string]$ContainerId)
    $q = [ordered]@{ names = $VmName }
    $q[$Filter] = $ContainerId
    $list = @(Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path '/vcenter/vm' -Query $q)
    return (@($list | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'vm') -eq $VmId }).Count -gt 0)
}

# ---- P.1b The VM folder (0.11.3) --------------------------------------------
# A VM name is unique only inside its VM folder, and the new appliance goes to
# the same location in vCenter as the one it replaces. UAG-Replace reads the
# datacenter, the cluster, the host, the datastore and the port groups, and no
# VM folder: a new VM so landed in the VM folder of its datacenter, whatever
# folder the old one sat in. The three calls below are NOT in UAG-Replace.
# They are written from the published shape of the vSphere Automation API and
# are confirmed on vSphere 8; what is open stands in docs/NOT-YET-PROVEN.md
# (113-1, 113-3, 113-6, 113-8). So every caller treats a failure here as 'the
# folder is not known' and goes on as before 0.11.3:
#   GET /vcenter/datacenter/{datacenter}            -> vm_folder, the id of
#       the VM folder at the top of the datacenter (the folder 'vm').
#   GET /vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=<id>
#       -> the VM folders directly inside one folder (folder, name).
#   GET /vcenter/vm?names=<name>&folders=<id>       -> the VM when it is in
#       the folder. Whether 'in' means directly in it, or anywhere below it,
#       is not known; Get-UagVmFolder is right in both cases.
# OVF Tool takes the folder as a path under the VM folder of the datacenter
# (--vmFolder=Prod/UAG, handed over by the stock uagdeploy.ps1 from [General]
# folder, lines 146 and 440 to 441). A folder name is joined as vCenter
# returns it; how OVF Tool reads a name holding a '/' is not known.
# Whether 'folders=' means directly in a folder or anywhere below it is still
# open, and so is vSphere 6.x. The folder check of the dry run
# (Resolve-UagVcVmFolderPath) uses the first two.

function Get-UagVcDatacenterFolders {
    # The folders at the top of one datacenter, from its detail: Vm, the id
    # of its VM folder ('' when the detail does not name it), and Host, the
    # id of its host folder ('' when not named). The host folder holds no VM:
    # Get-UagVmFolder asks about it once, as the proof the VM list applies
    # its folder filter.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$DatacenterId)
    $d = Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path "/vcenter/datacenter/$([uri]::EscapeDataString($DatacenterId))"
    return [pscustomobject]@{ Vm = [string](Get-UagProp $d 'vm_folder'); Host = [string](Get-UagProp $d 'host_folder') }
}

function Get-UagVcVmRootFolder {
    # The id of the VM folder at the top of one datacenter, or '' when the
    # datacenter detail does not name it.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$DatacenterId)
    return [string](Get-UagVcDatacenterFolders -VcHost $VcHost -Port $Port -Token $Token -DatacenterId $DatacenterId).Vm
}

function Get-UagVcChildFolders {
    # The VM folders directly inside one folder, sorted by name: Id and Name.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$ParentId)
    $q = [ordered]@{ type = 'VIRTUAL_MACHINE'; parent_folders = $ParentId }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($f in @(Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path '/vcenter/folder' -Query $q)) {
        if ($null -eq $f) { continue }
        $id = [string](Get-UagProp $f 'folder'); $nm = [string](Get-UagProp $f 'name')
        # A folder is never inside itself. A list which names the folder asked about was not
        # filtered by it (a vCenter which does not know the filter and answers every VM folder):
        # no path built from such a list can be trusted, so the caller gets an error, not a list.
        if ($id -and $id -eq $ParentId) { throw "vCenter $VcHost listed the folder '$ParentId' among the folders inside it: its folder list did not apply the filter parent_folders" }
        # A folder with no id or no name cannot be walked or named.
        if (-not $id -or -not $nm) { continue }
        $out.Add([pscustomobject]@{ Id = $id; Name = $nm })
    }
    return @($out | Sort-Object -Stable -Property Name)
}

function Get-UagVcVmFolderList {
    # Every VM folder of one datacenter with its path under the VM folder of
    # the datacenter ('Prod', 'Prod/UAG'), for the numbered list of a guided
    # run: breadth first from the top, at most -Limit folders (a vCenter can
    # hold thousands). Returns RootId, Folders (Id, Name, Path, sorted by
    # path) and Truncated. Throws when a request fails; an empty RootId means
    # the datacenter detail named no VM folder.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$DatacenterId, [int]$Limit = 300)
    $root = Get-UagVcVmRootFolder -VcHost $VcHost -Port $Port -Token $Token -DatacenterId $DatacenterId
    $folders = [System.Collections.Generic.List[object]]::new()
    $truncated = $false
    if ($root) {
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        $null = $seen.Add($root)
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue([pscustomobject]@{ Id = $root; Path = '' })
        while ($queue.Count -gt 0) {
            if ($folders.Count -ge $Limit) { $truncated = $true; break }
            $cur = $queue.Dequeue()
            foreach ($c in @(Get-UagVcChildFolders -VcHost $VcHost -Port $Port -Token $Token -ParentId $cur.Id)) {
                if (-not $seen.Add([string]$c.Id)) { continue }
                if ($folders.Count -ge $Limit) { $truncated = $true; break }
                $path = if ($cur.Path) { "$($cur.Path)/$($c.Name)" } else { [string]$c.Name }
                $item = [pscustomobject]@{ Id = [string]$c.Id; Name = [string]$c.Name; Path = $path }
                $folders.Add($item); $queue.Enqueue($item)
            }
        }
    }
    return [pscustomobject]@{ RootId = $root; Folders = @($folders | Sort-Object -Stable -Property Path); Truncated = $truncated }
}

function Get-UagVmFolder {
    # The VM folder one VM sits in, as a path under the VM folder of its
    # datacenter: '' for a VM at the top, 'Prod/UAG' for a VM two folders
    # down. The Automation API gives a VM no parent, so the folders are
    # asked one at a time whether they hold the VM (Test-UagVmInContainer,
    # matched on the VM id), breadth first from the top. The first folder
    # which says yes is followed down while one of its own folders says yes
    # too: this is right when 'folders=' means directly in the folder (the
    # first yes is the folder, none of its children says yes) and when it
    # means anywhere below it (the top says yes, and the chain of yes leads
    # to the folder). Two answers show a VM list which does not apply its
    # folder filter, and then no folder is named at all: a yes for the host
    # folder of the datacenter, which holds no VM (asked once, first; a
    # refusal of this one question counts as a no), and a yes from two
    # folders side by side (a VM is in one place). A wrong folder would send
    # OVF Tool to a folder which may not exist; no folder sends it to the top
    # level, as before 0.11.3. At most -Limit folders are asked. Returns
    # Known ($true with Path and FolderId; $false with Note saying why), and
    # Asked (the number of folders asked). Never throws.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$VmName, [Parameter(Mandatory)][string]$VmId,
          [Parameter(Mandatory)][string]$DatacenterId, [int]$Limit = 300)
    $asked = 0
    $unknown = { param([string]$why) return [pscustomobject]@{ Known = $false; Path = ''; FolderId = ''; Note = $why; Asked = $asked } }
    try {
        $top = Get-UagVcDatacenterFolders -VcHost $VcHost -Port $Port -Token $Token -DatacenterId $DatacenterId
        $root = [string]$top.Vm
        if (-not $root) { return (& $unknown "vCenter $VcHost names no VM folder for the datacenter of '$VmName'") }
        $holds = { param([string]$fid) return [bool](Test-UagVmInContainer -VcHost $VcHost -Port $Port -Token $Token -VmName $VmName -VmId $VmId -Filter folders -ContainerId $fid) }
        $unfiltered = "vCenter $VcHost lists '$VmName' in folders it cannot be in at once: its VM list does not apply the folder filter, so the VM folder cannot be told"
        # The control: the host folder holds no VM. A yes means the filter is not applied.
        if ([string]$top.Host -and [string]$top.Host -ne $root) {
            $inHostFolder = $false
            try { $inHostFolder = [bool](& $holds ([string]$top.Host)) } catch { $inHostFolder = $false }
            if ($inHostFolder) { return (& $unknown $unfiltered) }
        }
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        $null = $seen.Add($root)
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $queue.Enqueue([pscustomobject]@{ Id = $root; Path = '' })
        while ($queue.Count -gt 0) {
            if ($asked -ge $Limit) { return (& $unknown "the VM folder of '$VmName' was not found in the first $Limit VM folders of its datacenter") }
            $cur = $queue.Dequeue()
            $asked++
            $kids = @(Get-UagVcChildFolders -VcHost $VcHost -Port $Port -Token $Token -ParentId $cur.Id)
            if (& $holds $cur.Id) {
                # Followed down while a folder inside it holds the VM too. Every folder at a level
                # is asked: two saying yes side by side is the sign of a filter not applied.
                for (;;) {
                    $next = $null; $yes = 0
                    foreach ($c in $kids) {
                        if (-not $seen.Add([string]$c.Id)) { continue }
                        if ($asked -ge $Limit) { return (& $unknown "the VM folder of '$VmName' was not found in the first $Limit VM folders of its datacenter") }
                        $asked++
                        if (& $holds $c.Id) {
                            $yes++
                            if ($null -eq $next) { $next = [pscustomobject]@{ Id = [string]$c.Id; Path = $(if ($cur.Path) { "$($cur.Path)/$($c.Name)" } else { [string]$c.Name }) } }
                        }
                    }
                    if ($yes -gt 1) { return (& $unknown $unfiltered) }
                    if ($null -eq $next) { break }
                    $cur = $next
                    $kids = @(Get-UagVcChildFolders -VcHost $VcHost -Port $Port -Token $Token -ParentId $cur.Id)
                }
                return [pscustomobject]@{ Known = $true; Path = [string]$cur.Path; FolderId = [string]$cur.Id; Note = ''; Asked = $asked }
            }
            foreach ($c in $kids) {
                if (-not $seen.Add([string]$c.Id)) { continue }
                $queue.Enqueue([pscustomobject]@{ Id = [string]$c.Id; Path = $(if ($cur.Path) { "$($cur.Path)/$($c.Name)" } else { [string]$c.Name }) })
            }
        }
        return (& $unknown "no VM folder of its datacenter lists '$VmName' ($VmId)")
    } catch {
        return (& $unknown "the VM folders of vCenter $VcHost could not be read ($(Protect-Text ([string]$_.Exception.Message)))")
    }
}

function Get-UagVcFolderAnswer {
    # One answer of vCenter for the folder check (0.11.6), kept in
    # -Cache by vCenter and by question: the datacenter list (-What
    # datacenters), the VM folder at the top of one datacenter (root, -Id the
    # datacenter) or the VM folders directly inside one folder (folders, -Id
    # the folder). A failure is kept too, so it is not sent a second time.
    # Returns Ok, Value (the elements of the answer) and Error (the text of
    # the failure, masked). Never throws.
    param([hashtable]$Cache, [string]$VcHost, [int]$Port, [string]$Token,
          [Parameter(Mandatory)][ValidateSet('datacenters', 'root', 'folders')][string]$What, [string]$Id = '')
    $key = "$What|$("${VcHost}:$Port".ToLowerInvariant())|$Id"
    if (-not $Cache.ContainsKey($key)) {
        try {
            $value = @()
            switch ($What) {
                'datacenters' { $value = @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind datacenter) }
                'root'        { $value = @(Get-UagVcVmRootFolder -VcHost $VcHost -Port $Port -Token $Token -DatacenterId $Id) }
                'folders'     { $value = @(Get-UagVcChildFolders -VcHost $VcHost -Port $Port -Token $Token -ParentId $Id) }
            }
            $Cache[$key] = @{ Ok = $true; Value = $value; Error = '' }
        } catch { $Cache[$key] = @{ Ok = $false; Value = @(); Error = (Protect-Text ([string]$_.Exception.Message)) } }
    }
    return $Cache[$key]
}

function Resolve-UagVcVmFolderPath {
    # Whether a VM folder path exists in one datacenter (0.11.6). The path is [General] folder of a
    # deploy INI ('Prod/UAG'), which the stock uagdeploy.ps1 hands OVF Tool
    # as --vmFolder (lines 146 and 440 to 441): a path under the VM folder of
    # the datacenter the target names (docs/NOT-YET-PROVEN.md, 113-6). No call
    # here is new. The datacenter list of 0.10.0 (Get-UagVCenterList -Kind
    # datacenter, GET /vcenter/datacenter with no filter: from UAG-Replace;
    # confirmed on vSphere 8, docs/NOT-YET-PROVEN.md, 113-1), matched here by
    # its name, since a name filter on this list has no source on record; then
    # the two folder calls of 0.11.3, confirmed on vSphere 8
    # (docs/NOT-YET-PROVEN.md, 113-1 and 113-3): the detail of the datacenter
    # for its vm_folder (Get-UagVcVmRootFolder) and the folders directly
    # inside one folder (Get-UagVcChildFolders, which refuses a list naming
    # the folder asked about), one part of the path at a time, each name
    # compared as written. On 6.x the same calls take the 'filter.' prefix and
    # the 'value' wrapper (Get-UagVcUri, Invoke-UagVcGet), as little proven as
    # there. Fail safe both ways: 'absent' only when the folder above was
    # listed and holds no folder of the next name; every doubt is 'unknown'.
    # Returns State and its facts:
    #   'found'   FolderId (the folder at the end of the path), Path (the
    #             parts joined by '/'), Irregular ($true when the text holds
    #             an empty part: a '/' at its start or its end, or two in a
    #             row).
    #   'absent'  Missing (the name not found), Parent (the path above it, ''
    #             at the top of the datacenter) and Hint (what vCenter holds
    #             near it: a name differing in letter case or in blanks at
    #             its ends, a '\' written for '/', a path written from 'vm';
    #             '' when none).
    #   'unknown' Note: why the check cannot tell (no datacenter of the
    #             name, several, a call refused or failing, an answer showing
    #             a filter not applied, two folders of one name side by side,
    #             a folder whose name holds a '/' and reads as the rest of
    #             the path).
    # Every State carries DatacenterId and RootId once known. An empty
    # -FolderPath is the top of the datacenter: found, FolderId the RootId.
    # -Cache, a hashtable the caller keeps for one lookup, holds every answer
    # and every failure (Get-UagVcFolderAnswer), so rows naming one folder ask
    # vCenter once and a failed call is not sent again. Never throws.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][AllowEmptyString()][string]$Datacenter,
          [AllowEmptyString()][string]$FolderPath = '', [hashtable]$Cache = @{})
    $out = [ordered]@{ State = 'unknown'; DatacenterId = ''; RootId = ''; FolderId = ''; Path = ''; Irregular = $false; Missing = ''; Parent = ''; Hint = ''; Note = '' }
    $done = { param([hashtable]$Set) foreach ($k in @($Set.Keys)) { $out[$k] = $Set[$k] }; return [pscustomobject]$out }
    try {
        if (-not $Datacenter.Trim()) { return (& $done @{ Note = 'no datacenter name to look for' }) }
        $all = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What datacenters
        if (-not $all.Ok) { return (& $done @{ Note = "the datacenter list could not be read ($($all.Error))" }) }
        $dcs = @($all.Value | Where-Object { $null -ne $_ })
        if ($dcs.Count -eq 0) { return (& $done @{ Note = 'vCenter lists no datacenter for the vCenter account of this run' }) }
        $exact = @($dcs | Where-Object { [string]$_.Name -ceq $Datacenter })
        if ($exact.Count -gt 1) { return (& $done @{ Note = "$($exact.Count) datacenters are named '$Datacenter' (in different vCenter folders), and the check does not choose between them" }) }
        if ($exact.Count -eq 0) {
            $nearDc = @($dcs | Where-Object { ([string]$_.Name).Trim() -ieq $Datacenter.Trim() } | ForEach-Object { "'$($_.Name)'" })
            if ($nearDc.Count -gt 0) { return (& $done @{ Note = "no datacenter is named '$Datacenter' as written (vCenter lists $($nearDc -join ' and '))" }) }
            return (& $done @{ Note = "no datacenter named '$Datacenter' is listed for the vCenter account of this run" })
        }
        $dcId = [string]$exact[0].Id
        $rootAns = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What root -Id $dcId
        if (-not $rootAns.Ok) { return (& $done @{ DatacenterId = $dcId; Note = "the detail of datacenter '$Datacenter' could not be read ($($rootAns.Error))" }) }
        $root = [string](@($rootAns.Value) | Select-Object -First 1)
        if (-not $root) { return (& $done @{ DatacenterId = $dcId; Note = "the detail of datacenter '$Datacenter' names no VM folder" }) }
        $written = @(([string]$FolderPath) -split '/')
        $segs = @($written | Where-Object { $_ -ne '' })
        $irregular = ([string]$FolderPath -ne '' -and $written.Count -ne $segs.Count)
        $cur = $root; $path = ''
        $seen = [System.Collections.Generic.HashSet[string]]::new(); $null = $seen.Add($root)
        # A folder whose own name holds a '/' and reads as the rest of the path, or as its start, seen
        # at any level of the walk: how OVF Tool reads such a name is not known, so
        # a walk which would end absent ends unknown instead. A walk which finds the path ends found.
        $slashNote = ''
        for ($i = 0; $i -lt $segs.Count; $i++) {
            $seg = [string]$segs[$i]
            $in = if ($path) { "inside '$path' in datacenter '$Datacenter'" } else { "at the top level of datacenter '$Datacenter'" }
            $kidsAns = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What folders -Id $cur
            if (-not $kidsAns.Ok) { return (& $done @{ DatacenterId = $dcId; RootId = $root; Note = "the VM folders $in could not be listed ($($kidsAns.Error))" }) }
            $kids = @($kidsAns.Value | Where-Object { $null -ne $_ })
            if (-not $slashNote) {
                $rest = ($segs[$i..($segs.Count - 1)] -join '/')
                $slashed = @($kids | Where-Object { ([string]$_.Name).Contains('/') -and ($rest -ceq [string]$_.Name -or $rest.StartsWith([string]$_.Name + '/', [StringComparison]::Ordinal)) })
                if ($slashed.Count -gt 0) { $slashNote = "the VM folder '$($slashed[0].Name)' $in holds a '/' in its name and reads as $(if ($i -eq 0) { 'the path' } else { 'the rest of the path' }), and how OVF Tool reads such a name is not known" }
            }
            $hit = @($kids | Where-Object { [string]$_.Name -ceq $seg })
            if ($hit.Count -gt 1) { return (& $done @{ DatacenterId = $dcId; RootId = $root; Note = "$($hit.Count) VM folders named '$seg' sit $in" }) }
            if ($hit.Count -eq 1) {
                $id = [string]$hit[0].Id
                if (-not $seen.Add($id)) { return (& $done @{ DatacenterId = $dcId; RootId = $root; Note = "the folder list named the folder '$seg' ($id) a second time on the path, so it did not apply its filter parent_folders" }) }
                $cur = $id; $path = if ($path) { "$path/$seg" } else { $seg }
                continue
            }
            # No folder of this name: absent, unless a folder with a '/' in its name read as the path.
            if ($slashNote) { return (& $done @{ DatacenterId = $dcId; RootId = $root; Note = $slashNote }) }
            $near = @($kids | Where-Object { ([string]$_.Name).Trim() -ieq $seg.Trim() } | ForEach-Object { "'$($_.Name)'" })
            $hint = if ($near.Count -gt 0) { "vCenter spells it $($near -join ' or ')" }
                    elseif ($seg.Contains('\')) { "the parts of a path are separated by '/'" }
                    elseif ($i -eq 0 -and $seg -ieq 'vm') { "the path starts below 'vm', the VM folder of the datacenter itself" }
                    else { '' }
            return (& $done @{ State = 'absent'; DatacenterId = $dcId; RootId = $root; Missing = $seg; Parent = $path; Hint = $hint })
        }
        return (& $done @{ State = 'found'; DatacenterId = $dcId; RootId = $root; FolderId = $cur; Path = $path; Irregular = $irregular })
    } catch {
        return (& $done @{ Note = "the check stopped early ($(Protect-Text ([string]$_.Exception.Message)))" })
    }
}

function Get-UagVmPlacement {
    # Where a VM runs, for the keys of a deploy INI: the datastore of its first disk, the port group of
    # its first three NICs (NIC 1 Internet, NIC 2 Management, NIC 3 Backend),
    # its datacenter, its cluster with the DRS flag, and its ESXi host. The
    # VM is taken by -VmId when given (the id-first rule), else by -VmName;
    # several VMs under one name are not guessed between: Found stays false
    # and Candidates lists them (vm, name, power_state). The host is the one
    # running the VM now; a target names it only when DRS is off on the
    # cluster, or when there is no cluster (a standalone host). Each step is
    # on its own: a step which fails leaves its values empty and adds a note,
    # the rest is still returned. A VM id which no VM holds is not looked up
    # by name instead: another VM may hold the name by then. Returns Found,
    # VmId, VmName, PowerState, Datacenter, DatacenterId, Cluster, ClusterId,
    # DrsEnabled ($true, $false, or $null when unknown), HostName, HostId,
    # Datastore, Networks (an ordered map with the keys netInternet,
    # netManagementNetwork and netBackendNetwork, an empty value for a NIC
    # the VM lacks or a name not resolved), Candidates and Notes. Source: UAG-Replace.
    # 0.11.3, -WithFolder: the VM folder too (Get-UagVmFolder), once the
    # datacenter is known. VmFolderAsked: the folder was asked for.
    # VmFolderKnown: it was found. VmFolder: its path under the VM folder
    # of the datacenter ('' at the top). VmFolderNote: why it is not known. The note stays out of Notes: Notes explain a key which could
    # not be filled, and a folder not read stops nothing.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId, [switch]$WithFolder)
    $notes = [System.Collections.Generic.List[string]]::new()
    $p = [ordered]@{ Found = $false; VmId = ''; VmName = $VmName; PowerState = ''; Datacenter = ''; DatacenterId = ''; Cluster = ''; ClusterId = ''; DrsEnabled = $null
                     HostName = ''; HostId = ''; Datastore = ''; Networks = [ordered]@{ netInternet = ''; netManagementNetwork = ''; netBackendNetwork = '' }
                     VmFolderAsked = [bool]$WithFolder; VmFolderKnown = $false; VmFolder = ''; VmFolderNote = ''
                     Candidates = @(); Notes = @() }
    $vm = $null
    try {
        if ($VmId) {
            $vm = Get-UagVCenterVmById -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId
            if (-not $vm) { $notes.Add("no VM with the id '$VmId' in vCenter $VcHost") }
        } elseif ($VmName) {
            $found = @(Find-UagVCenterVm -VcHost $VcHost -Port $Port -Token $Token -Name $VmName)
            if ($found.Count -eq 0) { $notes.Add("no VM named '$VmName' in vCenter $VcHost (or the vCenter account cannot see it)") }
            elseif ($found.Count -gt 1) {
                $p['Candidates'] = @($found)
                # 0.11.7: no column takes a VM id, so the note says what follows instead.
                $notes.Add("$($found.Count) VMs are named '$VmName' in vCenter ${VcHost}: $(@($found | ForEach-Object { "$($_.vm) ($($_.power_state))" }) -join ', '); the script does not choose between them, so no placement is read. $(Get-UagSameNameNextText -Vms @($found))")
            } else { $vm = $found[0] }
        } else { $notes.Add('no VM name and no VM id to look up') }
    } catch { $notes.Add("the VM lookup in vCenter $VcHost failed: $(Protect-Text $_.Exception.Message)") }
    if (-not $vm) { $p['Notes'] = @($notes); return [pscustomobject]$p }
    $id = [string]$vm.vm; $name = [string]$vm.name
    $p['Found'] = $true; $p['VmId'] = $id; $p['VmName'] = $name; $p['PowerState'] = [string]$vm.power_state

    # The datastore and the port groups, from the VM detail.
    try {
        $detail = Get-UagVCenterVmDetail -VcHost $VcHost -Port $Port -Token $Token -VmId $id
        $firstDs = @($detail.Disks | Where-Object { $_.Datastore } | Select-Object -First 1)
        if ($firstDs.Count -gt 0) { $p['Datastore'] = [string]$firstDs[0].Datastore } else { $notes.Add("no datastore read from the disks of '$name' ($id)") }
        $netKeys = @('netInternet', 'netManagementNetwork', 'netBackendNetwork')
        $nics = @($detail.Nics)
        if ($nics.Count -gt 3) { $notes.Add("'$name' has $($nics.Count) NICs; the first three are read (Internet, Management, Backend)") }
        # 0.10.1: a port group without a name in the VM
        # detail is asked for by its id (GET /vcenter/network?networks=<id>,
        # 6.x: filter.networks=), one request per id, never the whole list
        # of a large vCenter. A failed request is one note per id.
        $netById = @{}
        for ($n = 0; $n -lt [math]::Min(3, $nics.Count); $n++) {
            $nm = [string]$nics[$n].NetworkName
            $nid = [string]$nics[$n].NetworkId
            if (-not $nm -and $nid) {
                if (-not $netById.ContainsKey($nid)) {
                    $netById[$nid] = ''
                    try { foreach ($x in @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind network -NetworkId $nid)) { if ($x.Id -eq $nid) { $netById[$nid] = [string]$x.Name } } }
                    catch { $notes.Add("the network list of vCenter $VcHost could not be read for '$nid': $(Protect-Text $_.Exception.Message)") }
                }
                $nm = [string]$netById[$nid]
            }
            if ($nm) { $p['Networks'][$netKeys[$n]] = $nm }
            else { $notes.Add("NIC $($n + 1) of '$name': the port group$(if ($nics[$n].NetworkId) { " '$($nics[$n].NetworkId)'" }) has no name in the answers of vCenter; $($netKeys[$n]) not discovered") }
        }
    } catch { $notes.Add("the detail of '$name' ($id) could not be read: $(Protect-Text $_.Exception.Message); datastore and networks not discovered") }

    # The datacenter, the cluster and the host: one filtered VM query per
    # candidate (the hosts of the cluster, or of the datacenter when the VM
    # is in no cluster).
    try {
        foreach ($dc in @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind datacenter)) {
            if (Test-UagVmInContainer -VcHost $VcHost -Port $Port -Token $Token -VmName $name -VmId $id -Filter datacenters -ContainerId $dc.Id) { $p['Datacenter'] = $dc.Name; $p['DatacenterId'] = $dc.Id; break }
        }
        if (-not $p['DatacenterId']) { $notes.Add("no datacenter of vCenter $VcHost lists '$name' ($id); target not discovered") }
        else {
            foreach ($cl in @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind cluster -DatacenterId $p['DatacenterId'])) {
                if (Test-UagVmInContainer -VcHost $VcHost -Port $Port -Token $Token -VmName $name -VmId $id -Filter clusters -ContainerId $cl.Id) {
                    $p['Cluster'] = $cl.Name; $p['ClusterId'] = $cl.Id; $p['DrsEnabled'] = $cl.DrsEnabled; break
                }
            }
            $hosts = if ($p['ClusterId']) { @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind host -ClusterId $p['ClusterId']) }
                     else { @(Get-UagVCenterList -VcHost $VcHost -Port $Port -Token $Token -Kind host -DatacenterId $p['DatacenterId']) }
            foreach ($h in $hosts) {
                if (Test-UagVmInContainer -VcHost $VcHost -Port $Port -Token $Token -VmName $name -VmId $id -Filter hosts -ContainerId $h.Id) { $p['HostName'] = $h.Name; $p['HostId'] = $h.Id; break }
            }
            if (-not $p['HostName']) { $notes.Add("no ESXi host of $(if ($p['Cluster']) { "cluster '$($p['Cluster'])'" } else { "datacenter '$($p['Datacenter'])'" }) lists '$name' ($id)") }
        }
    } catch { $notes.Add("the search for the datacenter, the cluster and the host of '$name' stopped early: $(Protect-Text $_.Exception.Message)") }
    # 0.11.3: the VM folder, inside the datacenter found.
    if ($WithFolder) {
        if ($p['DatacenterId']) {
            $vf = Get-UagVmFolder -VcHost $VcHost -Port $Port -Token $Token -VmName $name -VmId $id -DatacenterId ([string]$p['DatacenterId'])
            $p['VmFolderKnown'] = [bool]$vf.Known; $p['VmFolder'] = [string]$vf.Path; $p['VmFolderNote'] = [string]$vf.Note
        } else { $p['VmFolderNote'] = "the datacenter of '$name' is not known, so its VM folder was not looked for" }
    }
    $p['Notes'] = @($notes)
    return [pscustomobject]$p
}

# ---- P.2 The target locator -------------------------------------------------

function ConvertTo-UagLocatorSegment {
    # One segment of an OVF Tool locator, percent-encoded: every byte of the
    # UTF-8 text but letters, digits, '-', '.', '_' and '~' becomes %XX
    # (source: UAG-Replace). A '/' inside a name is
    # therefore %2F and never a path separator.
    param([AllowEmptyString()][string]$Text)
    $sb = [System.Text.StringBuilder]::new()
    foreach ($b in [Text.Encoding]::UTF8.GetBytes([string]$Text)) {
        if (($b -ge 48 -and $b -le 57) -or ($b -ge 65 -and $b -le 90) -or ($b -ge 97 -and $b -le 122) -or $b -in 45, 46, 95, 126) { [void]$sb.Append([char]$b) }
        else { [void]$sb.Append(('%{0:X2}' -f $b)) }
    }
    return $sb.ToString()
}

function New-UagTargetLocator {
    # The [General] target of a deploy INI, built from a placement and never
    # holding a password (the launch copy adds it, Write-UagLaunchIni):
    # vi://<user>@<vcenter>[:port]/<folder path>/<datacenter>/host/<cluster>,
    # with /<esxi host> appended when DRS is off on the cluster (-DrsOff;
    # OVF Tool then needs the host), or /host/<esxi host> for a standalone
    # host (no -Cluster). Every segment is percent-encoded on its own
    # (ConvertTo-UagLocatorSegment): the user, each part of -DatacenterFolder
    # (the vCenter folder above the datacenter, parts separated by '/'; the
    # API does not give it), the datacenter, the cluster, the host. The port
    # is written only when it is not 443. Returns '' when no target can be
    # named: neither cluster nor host, or DRS off and no host. Source: UAG-Replace.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'builds a text; nothing is changed')]
    param([Parameter(Mandatory)][string]$VcHost, [int]$Port = 443, [Parameter(Mandatory)][string]$User, [Parameter(Mandatory)][string]$Datacenter,
          [string]$DatacenterFolder, [string]$Cluster, [string]$HostName, [switch]$DrsOff)
    $leaf = ''
    if ($Cluster) {
        if ($DrsOff -and -not $HostName) { return '' }
        $leaf = ConvertTo-UagLocatorSegment -Text $Cluster
        if ($DrsOff) { $leaf += '/' + (ConvertTo-UagLocatorSegment -Text $HostName) }
    } elseif ($HostName) { $leaf = ConvertTo-UagLocatorSegment -Text $HostName }
    else { return '' }
    $segments = [System.Collections.Generic.List[string]]::new()
    foreach ($part in @(([string]$DatacenterFolder) -split '/' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) { $segments.Add((ConvertTo-UagLocatorSegment -Text $part)) }
    $segments.Add((ConvertTo-UagLocatorSegment -Text $Datacenter))
    $authority = if ($Port -and $Port -ne 443) { "${VcHost}:$Port" } else { $VcHost }
    return "vi://$(ConvertTo-UagLocatorSegment -Text $User)@$authority/$($segments -join '/')/host/$leaf"
}

function Get-UagTargetDatacenter {
    # The datacenter an OVF Tool target names (0.11.6), read back
    # the way New-UagTargetLocator writes it. The path of
    # vi://<user>@<vcenter>[:port]/<path>/host/<cluster>[/<esxi host>] (the
    # Path of Get-UagTargetInfo) holds the vCenter folders above the
    # datacenter, the datacenter, the folder 'host', then the cluster and the
    # ESXi host, or the standalone host. Each part is percent-decoded on its
    # own ('DC%20Two' is 'DC Two', '%2F' a '/' inside a name); a query of the
    # locator ('?ip=...') is left out. 'host' is matched as written, the way
    # the locator names the host folder; a path naming it twice, or not at
    # all, or with no part before it, is a problem, so a datacenter or a
    # folder named host is never guessed at. Pure. Returns Datacenter (the
    # part right before 'host'), Folders (the parts before it) and Problem
    # ('' when the datacenter is read; else why not, for the warning of the
    # caller).
    param([AllowNull()][AllowEmptyString()][string]$Path)
    $form = 'the target names no datacenter in the form vi://<user>@<vCenter>/<datacenter>/host/<cluster>'
    $none = [pscustomobject]@{ Datacenter = ''; Folders = @(); Problem = $form }
    $p = [string]$Path
    $q = $p.IndexOf('?')
    if ($q -ge 0) { $p = $p.Substring(0, $q) }
    $parts = @($p -split '/' | Where-Object { $_ -ne '' })
    $at = @(for ($i = 0; $i -lt $parts.Count; $i++) { if ([string]$parts[$i] -ceq 'host') { $i } })
    if ($at.Count -ne 1 -or $at[0] -lt 1) { return $none }
    $dec = { param([string]$s) try { return [uri]::UnescapeDataString($s) } catch { return $s } }
    $dc = [string](& $dec ([string]$parts[$at[0] - 1]))
    if (-not $dc.Trim()) { return $none }
    $folders = @(for ($i = 0; $i -lt $at[0] - 1; $i++) { [string](& $dec ([string]$parts[$i])) })
    return [pscustomobject]@{ Datacenter = $dc; Folders = $folders; Problem = '' }
}

# ---- P.3 The INI as text: the module's reading, line by line ----------------
# uagdeploy.psm1 26.09, ImportIni (lines 87 to 105), decides what a line
# means: a line starting with '#' (after optional blanks) is a comment; a line
# which is exactly [name] opens a section, and a section opened twice starts
# empty again; in every other line the first run of key characters followed
# by '=' and at least one more character is a key with its value (no trimming
# around '=', so 'key = value' is no key; a ';' before the key is part of the
# line, not a comment); 'key=' with nothing behind it sets nothing. Section
# and key names are read without regard to letter case. The edits below
# change single lines of the administrator's text and leave every other line
# byte for byte; the text is never parsed and written back as a whole.

function Split-UagIniText {
    # A text as its lines, each WITH its own line end (CR LF, LF or CR; the
    # last line may have none), so ($lines -join '') is the text again, byte
    # for byte, mixed line ends included. The edit functions also take lines
    # without line ends ([IO.File]::ReadAllLines) and then add none.
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $out = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrEmpty($Text)) {
        foreach ($m in [regex]::Matches($Text, '[^\r\n]*(?:\r\n|\n|\r)|[^\r\n]+\z')) { $out.Add($m.Value) }
    }
    return , ([string[]]$out.ToArray())
}

function Get-UagIniLineMap {
    # One record per line with the module's reading of it: Index, Kind
    # ('comment', 'header', 'key', 'empty' for 'key=' with nothing behind it,
    # 'blank', 'other'), Section (the section open at this line, $null before
    # the first header), Key, Value (trimmed, as the module stores it),
    # ValueAt (where the value starts inside Content), and the three parts of
    # the line: Bom (a byte order mark before the first line), Content and
    # LineEnd.
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)
    $map = [System.Collections.Generic.List[object]]::new()
    $section = $null
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $raw = [string]$Lines[$i]
        $bom = ''; $end = ''
        if ($i -eq 0 -and $raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $bom = [string][char]0xFEFF; $raw = $raw.Substring(1) }
        $e = [regex]::Match($raw, '(?:\r\n|\n|\r)\z')
        if ($e.Success) { $end = $e.Value; $raw = $raw.Substring(0, $e.Index) }
        if ($raw -match '[\r\n]') { throw "line $($i + 1) of the INI text holds a line break inside the line; split the text with Split-UagIniText first" }
        $kind = 'other'; $key = ''; $value = ''; $valueAt = -1
        if ($raw -match '^\s*#') { $kind = 'comment' }
        else {
            $h = [regex]::Match($raw, '^\[(.+)\]$')
            $k = [regex]::Match($raw, '([A-Za-z0-9#_-]+)=(.+)')
            if ($h.Success) { $kind = 'header'; $section = $h.Groups[1].Value }
            elseif ($k.Success) { $kind = 'key'; $key = $k.Groups[1].Value; $value = $k.Groups[2].Value.Trim(); $valueAt = $k.Groups[2].Index }
            else {
                $z = [regex]::Match($raw, '^\s*([A-Za-z0-9#_-]+)=\s*$')
                if ($z.Success) { $kind = 'empty'; $key = $z.Groups[1].Value; $valueAt = $raw.IndexOf('=') + 1 }
                elseif ([string]::IsNullOrWhiteSpace($raw)) { $kind = 'blank' }
            }
        }
        $map.Add([pscustomobject]@{ Index = $i; Kind = $kind; Section = $section; Key = $key; Value = $value; ValueAt = $valueAt; Bom = $bom; Content = $raw; LineEnd = $end })
    }
    return @($map)
}

function ConvertFrom-UagIniLines {
    # An INI text in memory as the deployment package would read it from a
    # file, so a prepared text is read without a temporary file: the matcher
    # of the file reader (ConvertTo-UagIniTable) on a line array. Line ends
    # and a leading byte order mark are taken off first. Returns the hashtable
    # of sections; throws, as the module does, on a key before any section
    # header.
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)
    $clean = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $l = ([string]$Lines[$i]) -replace '(?:\r\n|\n|\r)\z', ''
        if ($i -eq 0) { $l = $l.TrimStart([char]0xFEFF) }
        $clean.Add($l)
    }
    return (ConvertTo-UagIniTable -Lines $clean.ToArray())
}

function Set-UagIniLineValue {
    # One key of one section set in the INI text, as a line-level edit. The
    # line changed is the one the module takes the value from: the last line
    # of the section (its last header, when the header appears twice) reading
    # as this key, with a value or as 'key=' with nothing behind it; the text
    # up to and including '=' stays, the value behind it is replaced. A key
    # absent from the section is inserted as 'key=value' right after the
    # section header; a section absent from the text is added at the end
    # (after one empty line) with the key as its first line. An inserted line
    # takes the line end of the text. Every other line stays byte for byte.
    # Whether a key present may be changed is the caller's rule
    # (never, but for the named exceptions of Get-UagPreparedIni: -OvaPath on
    # 'source', -IntelligenceCredentials on a pointer to a missing file,
    # -RepairIdpMetadata on metadataXmlFile of the admin IdP, the NewName
    # column on 'name', an override column on its key, and a file pointer of
    # an exported INI whose file sits next to it). Returns Lines (the new
    # array), Action ('filled': an empty key got its value; 'replaced';
    # 'inserted'; 'section-added'), LineNumber (from 1) and Previous (the
    # value replaced, '' otherwise).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new line array; no file is written')]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines,
          [Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if ($Key -notmatch '^[A-Za-z0-9#_-]+$') { throw "'$Key' is not a key name the module reads (letters, digits, '#', '_' and '-')" }
    if ($Section -match '[\r\n]' -or $Value -match '[\r\n]') { throw "a line break cannot be written into [$Section] $Key" }
    $map = @(Get-UagIniLineMap -Lines $Lines)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($l in $Lines) { $out.Add([string]$l) }
    $ends = @($map | Where-Object { $_.LineEnd } | Select-Object -First 1)
    $eol = if ($ends.Count -gt 0) { [string]$ends[0].LineEnd } else { '' }
    $hdr = @($map | Where-Object { $_.Kind -eq 'header' -and $_.Section -ieq $Section } | Select-Object -Last 1)
    if ($hdr.Count -eq 0) {
        if ($out.Count -gt 0) {
            $last = $map[-1]
            if ($eol -and -not $last.LineEnd) { $out[$out.Count - 1] = $out[$out.Count - 1] + $eol }
            if ($last.Kind -ne 'blank') { $out.Add($eol) }
        }
        $out.Add("[$Section]$eol")
        $out.Add("$Key=$Value$eol")
        return [pscustomobject]@{ Lines = [string[]]$out.ToArray(); Action = 'section-added'; LineNumber = $out.Count; Previous = '' }
    }
    $h = $hdr[0]
    $target = $null
    for ($i = $h.Index + 1; $i -lt $map.Count; $i++) {
        if ($map[$i].Kind -eq 'header') { break }
        if ($map[$i].Kind -in @('key', 'empty') -and $map[$i].Key -ieq $Key) { $target = $map[$i] }
    }
    if ($null -ne $target) {
        $out[$target.Index] = $target.Bom + $target.Content.Substring(0, $target.ValueAt) + $Value + $target.LineEnd
        return [pscustomobject]@{ Lines = [string[]]$out.ToArray(); Action = $(if ($target.Value) { 'replaced' } else { 'filled' }); LineNumber = $target.Index + 1; Previous = [string]$target.Value }
    }
    if ($eol -and -not $h.LineEnd) {
        # The header is the last line of a text without a final line end: the
        # header gets the line end and the new last line stays without one.
        $out[$h.Index] = $out[$h.Index] + $eol
        $out.Insert($h.Index + 1, "$Key=$Value")
    } else { $out.Insert($h.Index + 1, "$Key=$Value$($h.LineEnd)") }
    return [pscustomobject]@{ Lines = [string[]]$out.ToArray(); Action = 'inserted'; LineNumber = $h.Index + 2; Previous = '' }
}

function Clear-UagIniLineKey {
    # Every line of one section reading as one key left empty in the INI
    # text, as a line-level edit (0.10.7): the text up to and including '='
    # stays, the value behind it goes, so the module's reader, which wants a
    # character behind '=', no longer takes the line. EVERY such line of
    # every header of this name is emptied, not the last one alone: the
    # reader would fall back on an earlier line of the key, and the text
    # would still hold its value. Every other line stays byte for byte and
    # no line is added or removed, so line numbers stay as they are.
    # Returns Lines (the new array) and Cleared (the number of lines
    # emptied). The values taken out are not returned: they may be secrets.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new line array; no file is written')]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines,
          [Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Key)
    $map = @(Get-UagIniLineMap -Lines $Lines)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($l in $Lines) { $out.Add([string]$l) }
    $cleared = 0
    foreach ($m in $map) {
        if ($m.Kind -ne 'key' -or -not ([string]$m.Section -ieq $Section) -or -not ([string]$m.Key -ieq $Key)) { continue }
        $out[$m.Index] = $m.Bom + $m.Content.Substring(0, $m.ValueAt) + $m.LineEnd
        $cleared++
    }
    return [pscustomobject]@{ Lines = [string[]]$out.ToArray(); Cleared = $cleared }
}

function Remove-UagIniLineSection {
    # One section taken out of the INI text, as a line-level edit: every
    # header of this name goes, with the lines below it up to the last line
    # the module could read as data (a key, or any other text which is no
    # comment and not blank), so nothing of the section is left for the
    # previous section to take. Comment lines and blank lines after this
    # point stay (they usually introduce the next section), as does every
    # line above the header. Every other line stays byte for byte. Returns
    # Lines (the new array), Found, Removed (the number of lines taken out)
    # and Keys (the key names the section held).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new line array; no file is written')]
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines, [Parameter(Mandatory)][string]$Section)
    $map = @(Get-UagIniLineMap -Lines $Lines)
    $drop = [System.Collections.Generic.HashSet[int]]::new()
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($h in @($map | Where-Object { $_.Kind -eq 'header' -and $_.Section -ieq $Section })) {
        $lastData = $h.Index
        for ($i = $h.Index + 1; $i -lt $map.Count; $i++) {
            if ($map[$i].Kind -eq 'header') { break }
            if ($map[$i].Kind -notin @('comment', 'blank')) { $lastData = $i }
            if ($map[$i].Kind -in @('key', 'empty') -and -not $keys.Contains($map[$i].Key)) { $keys.Add($map[$i].Key) }
        }
        for ($i = $h.Index; $i -le $lastData; $i++) { [void]$drop.Add($i) }
    }
    $out = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $Lines.Count; $i++) { if (-not $drop.Contains($i)) { $out.Add([string]$Lines[$i]) } }
    # A byte order mark before a first line taken out moves to the new first line.
    if ($drop.Contains(0) -and $map.Count -gt 0 -and $map[0].Bom -and $out.Count -gt 0) { $out[0] = $map[0].Bom + $out[0] }
    return [pscustomobject]@{ Lines = [string[]]$out.ToArray(); Found = ($drop.Count -gt 0); Removed = $drop.Count; Keys = @($keys) }
}

function Get-UagIniVSphereNeeds {
    # The vSphere keys of [General] a deploy INI needs and still lacks, for
    # its deploymentOption. What the stock
    # script does (uagdeploy.ps1 26.09): it exits on a
    # missing 'ds' (lines 57 to 62), a blank 'source' (148 to 151) and a
    # blank 'target' (166 to 169). It requires NONE of the three network
    # keys: each is handed to OVF Tool as --net:Internet=,
    # --net:ManagementNetwork= or --net:BackendNetwork= only when it has a
    # value (lines 416 to 426), whatever the option says. The option decides
    # the NICs (the switch at lines 242 to 262: onenic* one, twonic* two,
    # threenic* three; GetDeploymentSettingOption, psm1 6905, reads a missing
    # option as onenic), and OVF Tool has to map one vSphere network per NIC
    # of the option, so the keys named here are netInternet, then
    # netManagementNetwork from two NICs on, then netBackendNetwork with
    # three. A network key beyond the option's NICs is never named: the dry
    # run refuses netManagementNetwork without twonic or threenic and
    # netBackendNetwork without threenic. -Ini is the parsed INI
    # (ConvertFrom-UagDeployIni or ConvertFrom-UagIniLines). Returns Option
    # (as the module reads it), Nics, NetworkKeys, Keys (every key checked,
    # in the order source, target, ds, the network keys) and Missing (the
    # keys absent or empty, in this order).
    param([Parameter(Mandatory)]$Ini)
    $opt = [string](Get-UagSectionValue -Ini $Ini -Section 'General' -Key 'deploymentOption')
    $norm = $opt.ToLowerInvariant()
    $nics = if ($norm -like 'threenic*') { 3 } elseif ($norm -like 'twonic*') { 2 } else { 1 }
    $netKeys = @(@('netInternet', 'netManagementNetwork', 'netBackendNetwork') | Select-Object -First $nics)
    $keys = @('source', 'target', 'ds') + $netKeys
    $missing = @($keys | Where-Object { -not (Get-UagSectionValue -Ini $Ini -Section 'General' -Key $_) })
    return [pscustomobject]@{ Option = $(if ($opt) { $opt } else { 'onenic' }); Nics = $nics; NetworkKeys = @($netKeys); Keys = @($keys); Missing = @($missing) }
}

# ---- P.4 The rename of the old VM (vSphere Web Services) --------------------
# The vSphere Automation API has no rename, so -RenameOld goes through the
# vSphere Web Services API (SOAP) at https://<vcenter>/sdk, on the managed
# object id the REST lookup returns (vm-NNN). Shape (UAG-Replace; not yet
# proven, docs/NOT-YET-PROVEN.md: the rename of the old VM): Content-Type
# 'text/xml; charset=utf-8', the header 'SOAPAction: urn:vim25/6.5' (6.7 in
# UAG-Replace; 0.10.1 sends the oldest version this script supports), a SOAP
# 1.1 envelope; RetrieveServiceContent names the session manager, Login
# carries the user and the password in the body, Rename_Task starts the
# rename, Logout ends the session; a fault carries its text in <faultstring>.
# UAG-Replace lets a web session carry the cookie; here the cookie of every
# answer travels in a Cookie header and is registered as a secret.

function Get-UagSoapFault {
    # The <faultstring> of a SOAP answer, entities decoded; '' when the text
    # holds no fault.
    param([AllowNull()][AllowEmptyString()][string]$Xml)
    if ([string]::IsNullOrEmpty($Xml)) { return '' }
    $m = [regex]::Match($Xml, '<(?:[A-Za-z0-9_]+:)?faultstring[^>]*>(?<t>[^<]*)</(?:[A-Za-z0-9_]+:)?faultstring>')
    if (-not $m.Success) { return '' }
    $t = [System.Net.WebUtility]::HtmlDecode($m.Groups['t'].Value).Trim()
    if (-not $t) { $t = 'a SOAP fault without a text' }
    return $t
}

function Invoke-UagSoapRequest {
    # One vSphere Web Services call, with the locks of the request guard
    # (Invoke-UagRequest): no redirect is followed and any 3xx is
    # a failure; every non-2xx throws; the Content-Type of the answer must be
    # text/xml. The guard itself cannot send this call: it writes every body
    # as application/json, returns no answer header (the session cookie is
    # one) and shortens an error body before the fault text. The request body
    # is never logged and never part of an error text (the Login body holds
    # the password); a fault's <faultstring> is the error text. vCenter
    # answers a fault with HTTP 500, and PowerShell 7 then keeps only the
    # body with its tags taken off in the error record, the fault code glued
    # to the fault text; so the call asks the web cmdlet for the answer
    # itself (-SkipHttpErrorCheck) and judges the status code here. A
    # redirect then comes back as the cmdlet's MaximumRedirectExceeded error.
    # -Cookies: the cookies of the earlier answers (name -> value). Returns
    # StatusCode, Content and Cookies (the map with the cookies of this
    # answer added, each value registered as a secret). The certificate flag
    # is $script:VcSkipCert, as for every vCenter call.
    param([Parameter(Mandatory)][string]$VcHost, [int]$Port = 443, [Parameter(Mandatory)][string]$Operation, [Parameter(Mandatory)][string]$BodyXml,
          [hashtable]$Cookies = @{}, [int]$TimeoutSec = 60)
    $uri = "https://${VcHost}:${Port}/sdk"
    if ($null -eq $Cookies) { $Cookies = @{} }
    # 0.10.1 (not yet proven): the SOAPAction names the API version of the
    # request. 6.7, as UAG-Replace sends it, is newer than a vCenter 6.5 knows
    # and may be refused there; 6.5 is the oldest generation this script talks
    # to, and later releases take the older version (vSphere keeps the earlier
    # vim25 versions). Not read from RetrieveServiceContent (its apiVersion)
    # to keep the sequence UAG-Replace describes. docs/NOT-YET-PROVEN.md: the
    # rename on vCenter 6.5, 6.7, 7 and 8 with this header.
    $h = @{ SOAPAction = 'urn:vim25/6.5' }
    if ($Cookies.Count -gt 0) { $h['Cookie'] = (@($Cookies.Keys | Sort-Object | ForEach-Object { "$_=$($Cookies[$_])" }) -join '; ') }
    $envelope = '<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>' + $BodyXml + '</soapenv:Body></soapenv:Envelope>'
    $p = @{ Uri = $uri; Method = 'POST'; Headers = $h; Body = [Text.Encoding]::UTF8.GetBytes($envelope); ContentType = 'text/xml; charset=utf-8'
            MaximumRedirection = 0; TimeoutSec = $TimeoutSec; ErrorAction = 'Stop'; UseBasicParsing = $true; SkipHttpErrorCheck = $true }
    $envelope = $null
    if ($script:VcSkipCert) { $p['SkipCertificateCheck'] = $true }
    $redirect = "A redirect is never success. Nothing was followed."
    $r = $null
    try {
        $r = Invoke-WebRequest @p
    } catch {
        $sc = Get-UagHttpStatus $_
        if (($null -ne $sc -and $sc -ge 300 -and $sc -lt 400) -or [string]$_.FullyQualifiedErrorId -match '^(InsecureRedirection|MaximumRedirectExceeded)') {
            $loc = ''
            try { $loc = [string]$_.Exception.Response.Headers.Location } catch { $loc = '' }
            throw "REDIRECT: POST $uri ($Operation) answered $(if ($null -ne $sc) { "HTTP $sc" } else { 'a redirect' })$(if ($loc) { " to '$loc'" }). $redirect"
        }
        $detail = ''
        try { $detail = [string]$_.ErrorDetails.Message } catch { $detail = '' }
        $fault = Get-UagSoapFault -Xml $detail
        if ($fault) { throw "vCenter refused ${Operation}: $(Protect-Text $fault)" }
        if ($null -ne $sc) {
            # An error record of the cmdlet itself: its detail is the body without tags.
            if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) + '...' }
            throw "HTTP ${sc}: POST $uri ($Operation) failed. $(Protect-Text $detail)".TrimEnd()
        }
        throw "POST $uri ($Operation) failed: $(Protect-Text $_.Exception.Message)"
    } finally { $p['Body'] = $null }
    $code = [int]$r.StatusCode
    if ($code -ge 300 -and $code -lt 400) {
        $loc = ''
        try { $loc = [string](@($r.Headers['Location']) -join ';') } catch { $loc = '' }
        throw "REDIRECT: POST $uri ($Operation) answered HTTP $code$(if ($loc) { " to '$loc'" }). $redirect"
    }
    $text = if ($r.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Content) } else { [string]$r.Content }
    $fault = Get-UagSoapFault -Xml $text
    if ($fault) { throw "vCenter refused ${Operation}: $(Protect-Text $fault)" }
    if ($code -lt 200 -or $code -ge 300) { throw "HTTP ${code}: POST $uri ($Operation) failed." }
    $ct = ''
    try { $ct = [string](@($r.Headers['Content-Type']) -join ';') } catch { $ct = '' }
    if (-not $ct.Trim().StartsWith('text/xml', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Content-Type '$ct' from POST $uri ($Operation) is not 'text/xml'; the body is not a Web Services answer (a login page answers text/html)."
    }
    $jar = @{}
    foreach ($k in @($Cookies.Keys)) { $jar[$k] = [string]$Cookies[$k] }
    $set = @()
    try { $set = @($r.Headers['Set-Cookie']) } catch { $set = @() }
    foreach ($c in $set) {
        if ([string]$c -match '^\s*(?<n>[^=;\s]+)=(?<v>[^;]*)') {
            $jar[$Matches['n']] = $Matches['v']
            Register-Secret $Matches['v']
            Register-Secret ($Matches['v'].Trim('"'))
        }
    }
    return [pscustomobject]@{ StatusCode = $code; Content = $text; Cookies = $jar }
}

function Rename-UagVCenterVm {
    # The rename of one VM by its managed object id (-RenameOld and its
    # restore). The VM is read by id first
    # (REST, the session of -Token): a VM already under -NewName needs no
    # rename and is a success, so a resumed row repeats nothing. Then the
    # Web Services sequence: RetrieveServiceContent, Login (the user and the
    # password of -Credential, in the request body only), Rename_Task, and
    # Logout in a finally once the login succeeded. Rename_Task only starts a
    # task, so the rename is confirmed by reading the name back by id through
    # REST until it equals -NewName (letter case included) or
    # -TimeoutSeconds have passed; between two polls the block loop of a
    # cycle may collect an exited child. A task which fails inside vCenter
    # (a name taken in the VM folder, a missing privilege) shows as this
    # timeout. vCenter privilege: Virtual machine, Edit inventory, Rename.
    # Never throws: returns Ok, Name (the name the VM holds at the end, as
    # far as it could be read), Seconds and Lines.
    # The login is the one of -VcHost: the credential the table of
    # -VCenterCredentialByHost holds for the host, else -Credential, the
    # default credential of the run (Resolve-UagVcCredential). Without a
    # credential for this vCenter nothing is sent and nothing is renamed.
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$VcHost, [int]$Port = 443, [string]$Token, [pscredential]$Credential,
          [Parameter(Mandatory)][string]$VmId, [Parameter(Mandatory)][string]$NewName, [int]$TimeoutSeconds = 60, [int]$PollSeconds = 3)
    $lines = [System.Collections.Generic.List[string]]::new()
    $started = Get-Date; $name = ''
    $done = {
        param([bool]$ok)
        return [pscustomobject]@{ Ok = $ok; Name = $name; Seconds = [int]((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds; Lines = @($lines) }
    }
    $vm = $null
    try { $vm = Get-UagVCenterVmById -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId }
    catch { $lines.Add("${VmId}: the VM could not be read before the rename ($(Protect-Text $_.Exception.Message)); nothing renamed"); return (& $done $false) }
    if (-not $vm) { $lines.Add("${VmId}: no VM with this id in vCenter $VcHost; nothing renamed"); return (& $done $false) }
    $name = [string]$vm.name
    if ($name -ceq $NewName) { $lines.Add("'$NewName' ($VmId): already under this name; nothing to rename"); return (& $done $true) }
    $old = $name
    if (-not $PSCmdlet.ShouldProcess("VM '$old' ($VmId) in vCenter $VcHost", "rename to '$NewName'")) {
        $lines.Add("'$old' ($VmId): rename to '$NewName' not confirmed")
        return (& $done $false)
    }
    # The credential of this vCenter, in place of the default one handed in.
    $ofHost = $null
    try { $ofHost = Resolve-UagVcCredential -VcHost $VcHost -Port $Port -Default $Credential }
    catch { $lines.Add("'$old' ($VmId): the rename to '$NewName' failed: $(Protect-Text $_.Exception.Message)"); return (& $done $false) }
    if (-not $ofHost) { $lines.Add("'$old' ($VmId): no vCenter credential for $VcHost in this run (-VCenterCredential, or -VCenterCredentialByHost); nothing renamed"); return (& $done $false) }
    $Credential = $ofHost
    $esc = { param([string]$s) [System.Security.SecurityElement]::Escape($s) }
    $jar = @{}; $sm = 'SessionManager'; $loggedIn = $false; $requested = $false
    try {
        $r = Invoke-UagSoapRequest -VcHost $VcHost -Port $Port -Operation 'RetrieveServiceContent' -Cookies $jar `
                -BodyXml '<RetrieveServiceContent xmlns="urn:vim25"><_this type="ServiceInstance">ServiceInstance</_this></RetrieveServiceContent>'
        $jar = $r.Cookies
        if ($r.Content -match '<sessionManager[^>]*>(?<sm>[^<]+)</sessionManager>') { $sm = $Matches['sm'] }
        $plain = $Credential.GetNetworkCredential().Password
        Register-Secret $plain
        $pwdXml = [string](& $esc $plain)
        Register-Secret $pwdXml
        $login = '<Login xmlns="urn:vim25"><_this type="SessionManager">' + (& $esc $sm) + '</_this><userName>' + (& $esc $Credential.UserName) + '</userName><password>' + $pwdXml + '</password></Login>'
        $plain = $null; $pwdXml = $null
        try { $r = Invoke-UagSoapRequest -VcHost $VcHost -Port $Port -Operation 'Login' -BodyXml $login -Cookies $jar } finally { $login = $null }
        $jar = $r.Cookies; $loggedIn = $true
        $null = Invoke-UagSoapRequest -VcHost $VcHost -Port $Port -Operation 'Rename_Task' -Cookies $jar `
                    -BodyXml ('<Rename_Task xmlns="urn:vim25"><_this type="VirtualMachine">' + (& $esc $VmId) + '</_this><newName>' + (& $esc $NewName) + '</newName></Rename_Task>')
        $requested = $true
        $lines.Add("'$old' ($VmId): rename to '$NewName' requested (vSphere Web Services, Rename_Task)")
    } catch {
        $lines.Add("'$old' ($VmId): the rename to '$NewName' failed: $(Protect-Text $_.Exception.Message)")
    } finally {
        if ($loggedIn) {
            try { $null = Invoke-UagSoapRequest -VcHost $VcHost -Port $Port -Operation 'Logout' -Cookies $jar -BodyXml ('<Logout xmlns="urn:vim25"><_this type="SessionManager">' + (& $esc $sm) + '</_this></Logout>') }
            catch { $lines.Add("the Web Services session of the rename could not be logged out ($(Protect-Text $_.Exception.Message)); vCenter ends it after its idle time") }
        }
    }
    if (-not $requested) { return (& $done $false) }
    $sec = 0; $readError = ''
    while ($true) {
        try {
            $now = Get-UagVCenterVmById -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId
            if ($now) { $name = [string]$now.name; $readError = '' } else { $readError = 'no VM under this id' }
        } catch { $readError = Protect-Text $_.Exception.Message }
        $sec = [int]((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds
        if (-not $readError -and $name -ceq $NewName) {
            $lines.Add("'$NewName' ($VmId): the new name reads back after $sec s (was '$old')")
            return (& $done $true)
        }
        if ($sec -ge $TimeoutSeconds) { break }
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
    }
    $lines.Add("${VmId}: still '$name' $sec s after the rename request, '$NewName' expected$(if ($readError) { " (last read: $readError)" }). The rename task may have failed in vCenter (a name already taken in the VM folder, or the privilege Virtual machine > Edit inventory > Rename is missing): check the tasks of the VM in vCenter")
    return (& $done $false)
}

# ---- P.5 The Workspace ONE Intelligence references ---------------------------
# What uagdeploy.psm1 26.09 reads:
# GetWorkspaceOneIntelligenceSettings (lines 5614 to 5683) walks the sections
# [WorkspaceOneIntelligenceSettings1] to [WorkspaceOneIntelligenceSettings99]
# and takes a section only when BOTH 'name' and 'encodedCredentialsFile' have
# a value (5622); it then exits the deployment when the file is not found
# (5636 to 5639; the path resolves from the uagdeploy folder, where the child
# runs) and registers the name (5643). Three sections refer to such a name,
# and each exits the deployment on a name not registered: [WorkspaceOne
# IntelligenceDataSettings] 'name' (5826 to 5834), [WorkspaceONEIntelligence
# RiskScoreEndpointComplianceCheckSettings] 'workspaceOneIntelligenceSettings
# Name' (5035 to 5041) and [EICEndpointComplianceCheckSettings] 'workspaceOne
# IntelligenceSettingsName' (5360 to 5366). Names are compared without regard
# to letter case (-contains). So a name is served only by a settings section
# with a credentials file which exists.
$script:UagIntelligenceReferenceKeys = @(
    @{ Section = 'WorkspaceOneIntelligenceDataSettings'; Key = 'name' }
    @{ Section = 'WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings'; Key = 'workspaceOneIntelligenceSettingsName' }
    @{ Section = 'EICEndpointComplianceCheckSettings'; Key = 'workspaceOneIntelligenceSettingsName' }
)

# Two of the three sections define a compliance check provider, under a fixed
# name the module writes (uagdeploy.psm1 26.09: 'Workspace_ONE_Intelligence_
# Risk_Score', line 5043; 'EIC', line 5389). An edge service names its
# provider in one key the module reads: [Horizon] endpointComplianceCheck
# Provider, sent as devicePolicyServiceProvider of the Horizon edge service
# (2491 to 2494); no other edge service of the module carries such a key.
# When a provider section is left out of the prepared INI, a key still naming
# its provider would deploy an edge service referring to a provider the
# appliance does not hold. What the appliance does with such a reference is
# NOT KNOWN (never tried in the lab, docs/NOT-YET-PROVEN.md), so the preparation
# refuses the row (Get-UagPreparedIni).
$script:UagIntelligenceProviders = @{
    'WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings' = 'Workspace_ONE_Intelligence_Risk_Score'
    'EICEndpointComplianceCheckSettings'                               = 'EIC'
}
$script:UagComplianceProviderKeys = @(
    @{ Section = 'Horizon'; Key = 'endpointComplianceCheckProvider' }
)

function Get-UagComplianceProviderUsers {
    # The edge-service keys of a parsed INI naming the compliance check
    # provider which -Section defines ($script:UagIntelligenceProviders): one
    # object per key with Section (as spelled in the INI), Key and Value.
    # Nothing for a section defining no provider, and nothing when no key
    # names it. Names are compared without regard to letter case.
    param([Parameter(Mandatory)]$Ini, [Parameter(Mandatory)][string]$Section)
    $provider = ''
    foreach ($k in @($script:UagIntelligenceProviders.Keys)) { if ([string]$k -ieq $Section) { $provider = [string]$script:UagIntelligenceProviders[$k] } }
    if (-not $provider) { return @() }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($ref in $script:UagComplianceProviderKeys) {
        foreach ($sec in @($Ini.Keys | Where-Object { [string]$_ -ieq $ref.Section })) {
            $v = [string](Get-UagSectionValue -Ini $Ini -Section ([string]$sec) -Key $ref.Key)
            if ($v -and $v -ieq $provider) { $out.Add([pscustomobject]@{ Section = [string]$sec; Key = [string]$ref.Key; Value = $v }) }
        }
    }
    return @($out)
}

function Get-UagIntelligenceReferences {
    # The Workspace ONE Intelligence settings names a deploy INI depends on,
    # one object per name: the names the
    # three dependent sections refer to, then the names of settings sections
    # nobody refers to whose credentials file is missing (the module exits
    # on those as well). -Ini is the parsed INI; -DeployDir the uagdeploy
    # folder a relative file path resolves from. Only paths are handled: the
    # content of a credentials file is never read. Per name: Name;
    # DependentSections (as spelled in the INI); SettingsSection (the
    # [WorkspaceOneIntelligenceSettingsN] holding this name: the one whose
    # file exists, else the first one, else ''); CredentialsFile (its
    # pointer as written, possibly ''); CredentialsPath (the pointer
    # resolved); FileExists ($true only when a settings section of this name
    # has a pointer to a file which exists: the module then serves the
    # name); NewSection (the first free [WorkspaceOneIntelligenceSettingsN],
    # for a name without a settings section, else ''); SectionsToDrop (what
    # to leave out of the prepared INI when Intelligence stays off for this
    # name: the dependent sections, and every settings section of the name
    # with a pointer to a missing file).
    param([Parameter(Mandatory)]$Ini, [string]$DeployDir)
    $spelled = {
        param([string]$s)
        foreach ($k in @($Ini.Keys)) { if ([string]$k -ieq $s) { return [string]$k } }
        return ''
    }
    $settings = [System.Collections.Generic.List[object]]::new()
    $free = ''
    for ($i = 1; $i -lt 100; $i++) {
        $sec = & $spelled "WorkspaceOneIntelligenceSettings$i"
        if (-not $sec) { if (-not $free) { $free = "WorkspaceOneIntelligenceSettings$i" }; continue }
        $nm = [string](Get-UagSectionValue -Ini $Ini -Section $sec -Key 'name')
        $file = [string](Get-UagSectionValue -Ini $Ini -Section $sec -Key 'encodedCredentialsFile')
        $full = ''; $exists = $false
        if ($file) {
            $full = if ([IO.Path]::IsPathRooted($file) -or -not $DeployDir) { $file } else { Join-Path $DeployDir $file }
            $exists = [bool](Test-Path -LiteralPath $full -PathType Leaf)
        }
        $settings.Add([pscustomobject]@{ Section = $sec; Name = $nm; File = $file; Path = $full; Exists = $exists; Read = [bool]($nm -and $file) })
    }
    $order = [System.Collections.Generic.List[string]]::new()
    $deps = @{}
    foreach ($ref in $script:UagIntelligenceReferenceKeys) {
        $sec = & $spelled $ref.Section
        if (-not $sec) { continue }
        $nm = [string](Get-UagSectionValue -Ini $Ini -Section $sec -Key $ref.Key)
        if (-not $nm) { continue }
        $id = $nm.ToLowerInvariant()
        if (-not $deps.ContainsKey($id)) { $deps[$id] = @{ Name = $nm; Sections = [System.Collections.Generic.List[string]]::new() }; $order.Add($id) }
        $deps[$id].Sections.Add($sec)
    }
    foreach ($s in $settings) {
        if (-not $s.Read -or $s.Exists) { continue }
        $id = $s.Name.ToLowerInvariant()
        if (-not $deps.ContainsKey($id)) { $deps[$id] = @{ Name = $s.Name; Sections = [System.Collections.Generic.List[string]]::new() }; $order.Add($id) }
    }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($id in $order) {
        $mine = @($settings | Where-Object { $_.Name -ieq $deps[$id].Name })
        $good = @($mine | Where-Object { $_.Read -and $_.Exists } | Select-Object -First 1)
        $chosen = if ($good.Count -gt 0) { $good[0] } elseif ($mine.Count -gt 0) { $mine[0] } else { $null }
        $broken = @($mine | Where-Object { $_.Read -and -not $_.Exists } | ForEach-Object { $_.Section })
        $out.Add([pscustomobject]@{
            Name = [string]$deps[$id].Name; DependentSections = @($deps[$id].Sections)
            SettingsSection = $(if ($chosen) { [string]$chosen.Section } else { '' }); CredentialsFile = $(if ($chosen) { [string]$chosen.File } else { '' })
            CredentialsPath = $(if ($chosen) { [string]$chosen.Path } else { '' }); FileExists = ($good.Count -gt 0)
            NewSection = $(if ($chosen) { '' } else { $free }); SectionsToDrop = @(@($deps[$id].Sections) + $broken)
        })
    }
    return @($out)
}
