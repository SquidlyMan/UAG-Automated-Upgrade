# UAG-Automated-Deploy.ps1 0.11.5: the block of the plan on the prepared INIs.
# Before, one sentence per key ('target: discovered from VM ... -> vi://...')
# wrapped into a jumble on the console: a lone '->' line, a port group split
# in two. The layout of these tests: the fills grouped by their source, the
# detail of a source said once in its heading, keys and values in two columns,
# the detail of a key in parentheses behind its value or under it, a value
# never wrapped. The records keep their sentences (the run log, the state
# file). The tests reproduce the layout from a stubbed placement and pin every
# source of a fill. vCenter is a stub; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0115-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')

    # ---- The stand-in vCenter: the placement of each VM being replaced, by its name ----
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0115!' -AsPlainText -Force))
    $script:Placements = @{}
    function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-0115' }
    function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
    function Get-UagVmPlacement {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId, [switch]$WithFolder)
        if ($script:Placements.ContainsKey($VmName)) { return $script:Placements[$VmName] }
        return [pscustomobject]@{ Found = $false; VmName = $VmName; Notes = @("no VM named '$VmName' in vCenter $VcHost") }
    }
    # The numbered lists of a guided run, as in UAD.Fix0113.Tests.ps1: one entry per kind, the folders of one datacenter.
    function Get-UagVCenterList {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$Kind, [string]$DatacenterId, [string]$ClusterId)
        switch ($Kind) {
            'datacenter' { return @([pscustomobject]@{ Kind = 'datacenter'; Id = 'datacenter-1'; Name = 'LabDC' }) }
            'cluster'    { return @([pscustomobject]@{ Kind = 'cluster'; Id = 'domain-c8'; Name = 'Edge-Group1'; DrsEnabled = $true; HaEnabled = $true }) }
            'host'       { return @([pscustomobject]@{ Kind = 'host'; Id = 'host-20'; Name = 'esxa.example.test'; ConnectionState = 'CONNECTED'; PowerState = 'POWERED_ON' }) }
            'datastore'  { return @([pscustomobject]@{ Kind = 'datastore'; Id = 'datastore-1'; Name = 'Store1'; Type = 'VMFS'; FreeSpaceGB = 100.5; CapacityGB = 200 }) }
            'network'    { return @([pscustomobject]@{ Kind = 'network'; Id = 'network-1'; Name = 'DMZ-Network'; Type = 'STANDARD_PORTGROUP' }, [pscustomobject]@{ Kind = 'network'; Id = 'network-2'; Name = 'VM Network'; Type = 'DISTRIBUTED_PORTGROUP' }) }
        }
    }
    function Get-UagVcVmFolderList {
        param([string]$VcHost, [int]$Port, [string]$Token, [string]$DatacenterId, [int]$Limit)
        return [pscustomobject]@{ RootId = 'group-v3'; Truncated = $false; Folders = @(
            [pscustomobject]@{ Id = 'group-v1'; Name = 'Lab'; Path = 'Lab' },
            [pscustomobject]@{ Id = 'group-v2'; Name = 'Previous'; Path = 'Datacenter-VMs/UAG/Previous' }) }
    }
    function Test-UiInteractive { return $false }
    $script:Answers = [System.Collections.Generic.Queue[string]]::new()
    function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly) $script:UiInputEnded = $false; if ($script:Answers.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:Answers.Dequeue() }
    function Set-Answers([string[]]$A) { $script:Answers.Clear(); foreach ($x in $A) { $script:Answers.Enqueue($x) } }

    function New-Placement([string]$Vm, [string]$Esx, [string]$Ds, [hashtable]$Over = @{}) {
        $p = [ordered]@{ Found = $true; VmId = 'vm-1'; VmName = $Vm; PowerState = 'POWERED_ON'; Datacenter = 'LabDC'; DatacenterId = 'datacenter-1'; Cluster = 'Edge-Group1'; ClusterId = 'domain-c8'; DrsEnabled = $false
                         HostName = $Esx; HostId = 'host-20'; Datastore = $Ds; Networks = [ordered]@{ netInternet = 'DMZ-Network'; netManagementNetwork = 'VM Network'; netBackendNetwork = '' }
                         VmFolderAsked = $true; VmFolderKnown = $true; VmFolder = 'Datacenter-VMs/UAG/Previous'; VmFolderNote = ''; Candidates = @(); Notes = @() }
        foreach ($k in $Over.Keys) { $p[$k] = $Over[$k] }
        return [pscustomobject]$p
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1.example.test'; Name = 'edge-row-1'; Environment = 'Lab'; Port = 9443; IniFile = 'Edge appliance no 1.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''
                                Order = $null; Pair = ''; NewName = ''; VmName = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Ctx([hashtable]$Over) {
        $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:VcCred; VCenter = 'vcenter.example.test'; DatacenterFolderGiven = $true }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function New-Over([string]$Section, [string]$Key, [string]$Value) { return [pscustomobject]@{ Section = $Section; Key = $Key; Value = $Value; Header = "[$Section] $Key" } }
    function Write-Ini([string]$Leaf, [string]$Text) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    # An INI lacking target, ds, the two networks of its option and the folder.
    function Get-BareIni([int]$N) {
        return "[General]`nname=edge-appliance-built-no-$N`nsource=./$($script:OvaLeaf)`ndeploymentOption=twonic`nip0=192.0.2.1$N`nnetmask0=255.255.255.0`nip1=198.51.100.1$N`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    }
    # One row prepared from its INI: the row, its INI and the preparation, and the plan the dispatch prints the block of.
    function New-PlacedPlan([int]$N, [hashtable]$RowOver = @{}, [hashtable]$CtxOver = @{}, [string]$IniText = '', [hashtable]$Ctx = $null) {
        $leaf = "Edge appliance no $N.ini"
        $src = Write-Ini $leaf $(if ($IniText) { $IniText } else { Get-BareIni $N })
        $rowArgs = @{ Name = "edge-row-$N"; IniFile = $leaf; NewName = "edge-appliance-no-$N"; VmName = "old-edge-appliance-no-$N"; Fqdn = "uag$N.example.test" }
        foreach ($k in $RowOver.Keys) { $rowArgs[$k] = $RowOver[$k] }
        $row = New-Row $rowArgs
        $c = if ($null -ne $Ctx) { $Ctx } else { New-Ctx $CtxOver }
        $prep = Get-UagPreparedIni -Row $row -IniPath $src -Context $c 6>$null
        return [pscustomobject]@{ Row = $row; Path = $src; Prepared = $prep; Plan = (Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -Prepared $prep) }
    }
    # A plan of the block alone, for a preparation made by hand (a record of an earlier run folder, the IdP repair).
    function New-BlockPlan([string]$Name, $Fills, [string]$Source = '/ini/x.ini', $Notes = @()) {
        return [pscustomobject]@{ Name = $Name; Prepared = [pscustomobject]@{ Changed = $true; Reused = $false; SourcePath = $Source; Fills = @($Fills); Dropped = @(); Cleared = @(); Notes = @($Notes) } }
    }
    function Set-FourPlacements {
        $script:Placements = @{}
        foreach ($n in 1..4) {
            $esx = if ($n -le 2) { 'esxa.example.test' } else { 'esxb.example.test' }
            $ds = if ($n -le 2) { 'Store1' } else { 'Store2' }
            $script:Placements["old-edge-appliance-no-$n"] = New-Placement "old-edge-appliance-no-$n" $esx $ds
        }
    }
    function Get-Block([int]$N, [string]$Esx, [string]$Ds) {
        # The block of one row of the four, as the plan lays it out.
        return @(
            "  Prepared INI for edge-row-${N}: 6 keys set",
            "    (Edge appliance no $N.ini is the source; it is not written)",
            '',
            '    From the NewName column:',
            "      name                  edge-appliance-no-$N",
            "                            (the INI says edge-appliance-built-no-$N)",
            "    From VM old-edge-appliance-no-$N (LabDC, Edge-Group1,",
            "    host $Esx, DRS off):",
            "      target                vi://administrator%40vsphere.local@vcenter.example.test/LabDC/host/Edge-Group1/$Esx",
            "      ds                    $Ds",
            '      netInternet           DMZ-Network (NIC 1)',
            '      netManagementNetwork  VM Network (NIC 2)',
            '      folder                Datacenter-VMs/UAG/Previous')
    }
    $script:Target5 = 'vi://administrator%40vsphere.local@vcenter.example.test/LabDC/host/Edge-Group1/esxa.example.test'
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The block of the prepared INIs: its layout' {
    It 'four rows on two hosts with DRS off' {
        Set-FourPlacements
        $plans = @(foreach ($n in 1..4) { (New-PlacedPlan $n).Plan })
        foreach ($pl in $plans) { @($pl.AllErrors) | Should -BeNullOrEmpty }
        $lines = @(Get-UagPreparedLines -Plans $plans)
        $want = @((Get-Block 1 'esxa.example.test' 'Store1') + @('') + (Get-Block 2 'esxa.example.test' 'Store1') + @('') + (Get-Block 3 'esxb.example.test' 'Store2') + @('') + (Get-Block 4 'esxb.example.test' 'Store2'))
        $lines | Should -Be $want
        $lines.Count | Should -Be 55
    }
    It 'keeps the facts of every origin: the records still carry the sentence of each fill' {
        Set-FourPlacements
        $p = (New-PlacedPlan 1).Prepared
        $f = @{}; foreach ($x in $p.Fills) { $f[$x.Key] = $x }
        @($p.Fills | ForEach-Object { $_.Key }) | Should -Be @('name', 'target', 'ds', 'netInternet', 'netManagementNetwork', 'folder') -Because 'the order of the fills is the order of the block'
        $f['name'].Origin | Should -BeExactly "the NewName column of the workbook, in place of the INI's own name 'edge-appliance-built-no-1'"
        $f['name'].Source | Should -BeExactly 'the NewName column'; $f['name'].Detail | Should -BeExactly 'the INI says edge-appliance-built-no-1'
        $f['target'].Origin | Should -BeExactly "discovered from VM 'old-edge-appliance-no-1' (datacenter LabDC, cluster Edge-Group1, host esxa.example.test since DRS is off)"
        $f['target'].Source | Should -BeExactly 'VM old-edge-appliance-no-1'
        $f['target'].SourceDetail | Should -BeExactly 'LabDC, Edge-Group1, host esxa.example.test, DRS off'
        $f['ds'].Origin | Should -BeExactly "discovered from VM 'old-edge-appliance-no-1' (datastore Store1)"
        $f['netInternet'].Origin | Should -BeExactly "discovered from VM 'old-edge-appliance-no-1' (Internet (NIC 1), port group DMZ-Network)"
        $f['netInternet'].Detail | Should -BeExactly 'NIC 1'
        $f['netManagementNetwork'].Detail | Should -BeExactly 'NIC 2'
        $f['folder'].Origin | Should -BeExactly "discovered from VM 'old-edge-appliance-no-1' (VM folder Datacenter-VMs/UAG/Previous)"
        foreach ($k in 'ds', 'netInternet', 'netManagementNetwork', 'folder') { $f[$k].Source | Should -BeExactly 'VM old-edge-appliance-no-1' -Because "$k comes from the same VM" }
    }
    It 'a target of a cluster with DRS on names no host in the heading, and a DRS state not known names none' {
        $script:Placements = @{ 'old-edge-appliance-no-1' = (New-Placement 'old-edge-appliance-no-1' 'esxa.example.test' 'Store1' @{ DrsEnabled = $true }) }
        $lines = @(Get-UagPreparedLines -Plans @((New-PlacedPlan 1).Plan))
        $lines[6] | Should -BeExactly '    From VM old-edge-appliance-no-1 (LabDC, Edge-Group1, DRS on):'
        $lines[7] | Should -BeExactly '      target                vi://administrator%40vsphere.local@vcenter.example.test/LabDC/host/Edge-Group1' -Because 'with DRS on OVF Tool takes the cluster'
        ($lines -join "`n") | Should -Not -Match 'esxa\.example\.test' -Because 'no host is named, in the heading or in the target'
        $script:Placements = @{ 'old-edge-appliance-no-1' = (New-Placement 'old-edge-appliance-no-1' 'esxa.example.test' 'Store1' @{ DrsEnabled = $null }) }
        @(Get-UagPreparedLines -Plans @((New-PlacedPlan 1).Plan))[6] | Should -BeExactly '    From VM old-edge-appliance-no-1 (LabDC, Edge-Group1):'
    }
    It 'a datacenter in a vCenter folder (-DatacenterFolder) is named with its folder in the heading' {
        Set-FourPlacements
        $lines = @(Get-UagPreparedLines -Plans @((New-PlacedPlan 1 -CtxOver @{ DatacenterFolder = 'Prod/Site A' }).Plan))
        $lines[6] | Should -BeExactly '    From VM old-edge-appliance-no-1 (LabDC in the vCenter folder Prod/Site A,'
        $lines[7] | Should -BeExactly '    Edge-Group1, host esxa.example.test, DRS off):'
        $lines[8] | Should -BeExactly '      target                vi://administrator%40vsphere.local@vcenter.example.test/Prod/Site%20A/LabDC/host/Edge-Group1/esxa.example.test'
    }
    It 'an override column is a group of its own, the value of the INI behind the value' {
        Set-FourPlacements
        $row = @{ Overrides = @((New-Over 'General' 'ds' 'Override-DS'), (New-Over 'Horizon' 'proxyDestinationUrl' 'https://cs2.example.test')) }
        $r = New-PlacedPlan 1 -RowOver $row
        @($r.Plan.AllErrors) | Should -BeNullOrEmpty
        $lines = @(Get-UagPreparedLines -Plans @($r.Plan))
        $lines[0] | Should -BeExactly '  Prepared INI for edge-row-1: 7 keys set'
        @($lines[3..10]) | Should -Be @(
            '    From the NewName column:',
            '      name                           edge-appliance-no-1',
            '                                     (the INI says edge-appliance-built-no-1)',
            '    From the workbook column [General] ds:',
            '      ds                             Override-DS (the INI holds no value)',
            '    From the workbook column [Horizon] proxyDestinationUrl:',
            '      [Horizon] proxyDestinationUrl  https://cs2.example.test',
            '                                     (the INI says https://cs.example.test)')
        $lines[11] | Should -BeExactly '    From VM old-edge-appliance-no-1 (LabDC, Edge-Group1,'
        ($lines -join "`n") | Should -Not -Match '(?m)^      ds +Store1' -Because 'a key the workbook sets is not read from the placement'
    }
    It '-OvaPath is a group of its own, after the NewName and before the placement, with the source of the INI behind it' {
        Set-FourPlacements
        $ova = Join-Path $script:Pkg $script:OvaLeaf
        $lines = @(Get-UagPreparedLines -Plans @((New-PlacedPlan 1 -CtxOver @{ OvaPath = $ova }).Plan))
        $lines[0] | Should -BeExactly '  Prepared INI for edge-row-1: 7 keys set'
        @($lines[6..8]) | Should -Be @(
            '    From -OvaPath:',
            "      source                $ova",
            "                            (the INI says ./$($script:OvaLeaf))")
        $lines[9] | Should -BeExactly '    From VM old-edge-appliance-no-1 (LabDC, Edge-Group1,'
    }
    It 'the numbered lists: a group with the place of the target in its heading; the answers taken again for the next row' {
        $script:Placements = @{ 'old-edge-appliance-no-1' = (New-Placement 'old-edge-appliance-no-1' 'esxa.example.test' 'Store1' @{ DrsEnabled = $true }); 'old-edge-appliance-no-2' = (New-Placement 'old-edge-appliance-no-2' 'esxa.example.test' 'Store1' @{ DrsEnabled = $true }) }
        $ctx = New-Ctx @{ Interactive = $true }
        # no; the cluster; the VM folder by Enter (the folder of the old VM); the datastore; Internet 1; Management 2.
        Set-Answers @('n', '1', '', '1', '1', '2')
        $r1 = New-PlacedPlan 1 -Ctx $ctx
        # The second row: no to its own placement, Enter takes the answers of the first.
        Set-Answers @('n', '')
        $r2 = New-PlacedPlan 2 -Ctx $ctx
        $lines = @(Get-UagPreparedLines -Plans @($r1.Plan, $r2.Plan))
        $at = [array]::IndexOf($lines, '    From the numbered lists (LabDC, Edge-Group1, DRS on):')
        $at | Should -Be 6
        @($lines[7..11]) | Should -Be @(
            '      target                vi://administrator%40vsphere.local@vcenter.example.test/LabDC/host/Edge-Group1',
            '      ds                    Store1',
            '      netInternet           DMZ-Network (NIC 1)',
            '      netManagementNetwork  VM Network (NIC 2)',
            '      folder                Datacenter-VMs/UAG/Previous')
        $at2 = [array]::IndexOf($lines, '    From the numbered lists, as answered for edge-row-1 (LabDC, Edge-Group1,')
        $at2 | Should -BeGreaterThan 12 -Because 'the second row takes the answers of the first, and says so'
        $lines[$at2 + 1] | Should -BeExactly '    DRS on):'
        $lines[$at2 + 2] | Should -BeExactly '      target                vi://administrator%40vsphere.local@vcenter.example.test/LabDC/host/Edge-Group1'
        @($r2.Prepared.Fills | Where-Object { $_.Key -eq 'target' })[0].Origin | Should -BeExactly 'chosen from the lists (as for edge-row-1) (datacenter LabDC, cluster Edge-Group1)' -Because 'the record keeps its sentence'
    }
    It 'a repaired metadata pointer: the consent is the group, the facts of the re-wrap stand under the value' {
        $meta = Join-Path $script:Work 'idp.xml'; [IO.File]::WriteAllText($meta, '<md:EntityDescriptor entityID="https://idp.example.test/saml"/>')
        function Get-UagIniAdminIdpSection { param($Ini, [string]$DeployDir) return [pscustomobject]@{ Section = 'IDPExternalMetadata1'; EntityId = 'https://idp.example.test/saml'; File = 'idp.xml'; FullPath = $meta; KeyEntity = '' } }
        function Repair-UagIdpMetadataFile {
            param([string]$Path, [switch]$InspectOnly)
            if ($InspectOnly) { return [pscustomobject]@{ SigningNeeded = $true; HasSignature = $false } }
            return [pscustomobject]@{ EntityId = 'https://idp.example.test/saml'; Replaced = 1; SourcePath = $Path; Bytes = [byte[]](1..200); Sha256 = 'AB'
                                      Certificates = @([pscustomobject]@{ SpkiSha256 = '0123456789ABCDEF0123'; NotAfter = [datetime]'2027-01-01'; OriginalNotAfter = [datetime]'2030-01-01' }) }
        }
        function Get-UagIdpRepairConsent { param([bool]$MayAsk, [string]$About) return $true }
        # 0.11.17: the re-wrap is made for an OVA of 26.06 to 26.09.0 only (26.09.1 takes the certificate).
        $ini = ConvertFrom-UagIniLines -Lines (Split-UagIniText -Text "[General]`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`n")
        $script:UagIdpRepair = @{ Switch = $true; Answer = $null; NoteShown = $false }
        $work = @{ Fills = [System.Collections.Generic.List[object]]::new(); Warnings = [System.Collections.Generic.List[string]]::new(); Errors = [System.Collections.Generic.List[string]]::new(); Notes = [System.Collections.Generic.List[string]]::new() }
        Add-UagPreparedIdpRepair -Work $work -Ini $ini -Name 'edge-row-1' -Label 'saml.ini' -Context @{ Interactive = $false; DeployDir = $script:Pkg }
        @($work.Errors) | Should -BeNullOrEmpty
        $lines = @(Get-UagPreparedLines -Plans @(New-BlockPlan 'edge-row-1' $work.Fills '/ini/saml.ini' $work.Notes))
        @($lines[0..5]) | Should -Be @(
            '  Prepared INI for edge-row-1: 1 key set',
            '    (saml.ini is the source; it is not written)',
            '',
            '    From -RepairIdpMetadata:',
            '      [IDPExternalMetadata1] metadataXmlFile',
            '        deploy/edge-row-1/idp-rewrapped.xml in the run folder (written at apply; the INI and idp.xml stay as they are)')
        ((@($lines[6..($lines.Count - 1)]) -join ' ') -replace '\s+', ' ').Trim() | Should -BeExactly ("(the INI points at idp.xml; IdP 'https://idp.example.test/saml': 1 certificate value(s) re-wrapped as CA:FALSE over the same public key (SPKI SHA-256 0123456789ABCDEF...), valid until 2027-01-01 (the original until 2030-01-01)) Notes: - " + (@($work.Notes)[0]))
        foreach ($l in $lines[6..7]) { $l | Should -Match '^        \S' -Because 'the long detail wraps under the value, in its column' }
        # Consent by the question of the run: the group says so.
        $script:UagIdpRepair = @{ Switch = $false; Answer = $true; NoteShown = $true }
        $work2 = @{ Fills = [System.Collections.Generic.List[object]]::new(); Warnings = [System.Collections.Generic.List[string]]::new(); Errors = [System.Collections.Generic.List[string]]::new(); Notes = [System.Collections.Generic.List[string]]::new() }
        Add-UagPreparedIdpRepair -Work $work2 -Ini $ini -Name 'edge-row-1' -Label 'saml.ini' -Context @{ Interactive = $false; DeployDir = $script:Pkg }
        @(Get-UagPreparedLines -Plans @(New-BlockPlan 'edge-row-1' $work2.Fills '/ini/saml.ini'))[3] | Should -BeExactly '    From the re-wrap question of this run (answered yes):'
        $script:UagIdpRepair = @{ Switch = $false; Answer = $null; NoteShown = $false }
    }
    It 'keys left empty and sections left out: a group each, the reason as prose in the value column' {
        Set-FourPlacements
        $ini = (Get-BareIni 1) + "`n[AirwatchTunnelGateway]`napiServerUsername=svc`napiServerPassword=Real5ecret0115!`napiServerUrl=https://uem.example.test`n`n[WorkspaceOneIntelligenceDataSettings]`nname=intel1`nenabled=true`n"
        $r = New-PlacedPlan 1 -IniText $ini -CtxOver @{ NoIntelligence = $true }
        $lines = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'edge-row-1'; Prepared = $r.Prepared }))
        $lines[0] | Should -BeExactly '  Prepared INI for edge-row-1: 6 keys set, 1 section left out,' -Because 'the head wraps between its counts'
        $lines[1] | Should -BeExactly '    1 key left empty'
        $lines[2] | Should -BeExactly '    (Edge appliance no 1.ini is the source; it is not written)'
        $out = [array]::IndexOf($lines, '    Left out:')
        $empty = [array]::IndexOf($lines, '    Left empty:')
        $out | Should -BeGreaterThan 12 -Because 'the groups of the fills come first'
        $empty | Should -BeGreaterThan $out
        $lines[$out + 1] | Should -BeExactly '      [WorkspaceOneIntelligenceDataSettings]'
        ((@($lines[($out + 2)..($empty - 1)]) -join ' ') -replace '\s+', ' ').Trim() | Should -BeExactly "no credentials file for the Workspace ONE Intelligence settings 'intel1' (-NoIntelligence)"
        foreach ($l in $lines[($out + 2)..($empty - 1)]) { $l | Should -Match '^ {28}\S' -Because 'the reason stands in the value column' }
        $lines[$empty + 1] | Should -BeExactly '      [AirwatchTunnelGateway] apiServerPassword'
        ((@($lines[($empty + 2)..($lines.Count - 1)]) -join ' ') -replace '\s+', ' ').Trim() | Should -BeExactly 'a credential-like value the module never reads from an INI (it takes the value from a parameter or from its own question); the prepared INI holds no secret'
        ($lines -join "`n") | Should -Not -Match 'Real5ecret0115'
    }
    It 'a narrow width moves the detail of a key under its value and wraps the headings; a value is never wrapped' {
        Set-FourPlacements
        $plan = (New-PlacedPlan 1).Plan
        $lines = @(Get-UagPreparedLines -Plans @($plan) -Width 44)
        @($lines[0..2]) | Should -Be @('  Prepared INI for edge-row-1: 6 keys set', '    (Edge appliance no 1.ini is the source;', '    it is not written)') -Because 'the file name of the INI stays whole'
        @($lines[4..6]) | Should -Be @('    From the NewName column:', '      name                  edge-appliance-no-1', '                            (the INI says edge-appliance-built-no-1)') -Because 'a short detail stands whole under its value'
        @($lines[7..9]) | Should -Be @('    From VM old-edge-appliance-no-1 (LabDC,', '    Edge-Group1, host esxa.example.test,', '    DRS off):') -Because 'a heading breaks between the parts of its detail'
        $lines[10] | Should -BeExactly "      target                $($script:Target5)"
        $lines[10].Length | Should -BeGreaterThan 44 -Because 'a value is never wrapped; the terminal may wrap it'
        @($lines[12..15]) | Should -Be @('      netInternet           DMZ-Network', '                            (NIC 1)', '      netManagementNetwork  VM Network', '                            (NIC 2)')
        # At the width of the run the same details stand behind their values.
        @(Get-UagPreparedLines -Plans @($plan)) | Should -Contain '      netInternet           DMZ-Network (NIC 1)'
        $script:UiWidth | Should -Be 78 -Because 'the block wraps at the width of every text of the run'
    }
    It 'groups by source in the order of their first fill, and a detail of a source differing inside its group goes behind the key' {
        $fills = @(
            [pscustomobject]@{ Section = 'General'; Key = 'a'; Value = '1'; Origin = 'o'; Source = 'S1'; SourceDetail = ''; Detail = '' },
            [pscustomobject]@{ Section = 'General'; Key = 'b'; Value = '2'; Origin = 'o'; Source = 'S2'; SourceDetail = ''; Detail = '' },
            [pscustomobject]@{ Section = 'General'; Key = 'c'; Value = '3'; Origin = 'o'; Source = 'S1'; SourceDetail = 'X, Y'; Detail = 'k' },
            [pscustomobject]@{ Section = 'General'; Key = 'd'; Value = '4'; Origin = 'o'; Source = 'S1'; SourceDetail = 'Z'; Detail = '' })
        $lines = @(Get-UagPreparedLines -Plans @(New-BlockPlan 'R' $fills))
        @($lines[3..($lines.Count - 1)]) | Should -Be @('    From S1 (X, Y):', '      a  1', '      c  3 (k)', '      d  4 (Z)', '    From S2:', '      b  2') -Because 'nothing of a fill is lost: a second detail of its source goes behind its value'
    }
    It 'a fill recorded before 0.11.5 (no source) is listed with its origin, so nothing of it is lost' {
        $old = [pscustomobject]@{ Section = 'General'; Key = 'ds'; Value = 'DS1'; Origin = "discovered from VM 'UAG1' (datastore DS1)"; Action = 'inserted'; Previous = '' }
        $lines = @(Get-UagPreparedLines -Plans @(New-BlockPlan 'UAG1' @($old)))
        @($lines[3..4]) | Should -Be @('    From the record of the preparation:', "      ds  DS1 (discovered from VM 'UAG1' (datastore DS1))")
        # An origin too long to stand behind its value wraps under it at the width every time,
        # whatever its number of words (it is a sentence, not a value).
        $long = [pscustomobject]@{ Section = 'General'; Key = 'netInternet'; Value = 'FLAT.NET'; Action = 'inserted'; Previous = ''
                                   Origin = "discovered from VM 'old-edge-appliance-no-1' (Internet (NIC 1), port group FLAT.NET)" }
        $lines2 = @(Get-UagPreparedLines -Plans @(New-BlockPlan 'UAG1' @($long)))
        @($lines2 | Where-Object { $_.Length -gt 78 }) | Should -BeNullOrEmpty -Because 'the origin of an earlier run folder wraps at the width'
        ($lines2 -join ' ') -replace '\s+', ' ' | Should -Match ([regex]::Escape("(discovered from VM 'old-edge-appliance-no-1' (Internet (NIC 1), port group FLAT.NET))"))
    }
    It 'a plan with nothing prepared but notes says its notes behind its name; a plan with nothing prints nothing' {
        $p = [pscustomobject]@{ Name = 'UAG1'; Prepared = [pscustomobject]@{ Changed = $false; Reused = $false; SourcePath = '/ini/a.ini'; Fills = @(); Dropped = @(); Cleared = @(); Notes = @('the column [General] source of the workbook is not used for this row: -OvaPath names the OVA of the run') } }
        @(Get-UagPreparedLines -Plans @($p)) | Should -Be @('  UAG1: the column [General] source of the workbook is not used for this row:', '        -OvaPath names the OVA of the run')
        $p.Prepared.Notes = @()
        @(Get-UagPreparedLines -Plans @($p)) | Should -BeNullOrEmpty
    }
}

Describe 'The block of the prepared INIs: no secret, the records, the console' {
    It 'a vCenter password in the INI''s own target never reaches the block' {
        Set-FourPlacements
        $ini = (Get-BareIni 1).Replace("deploymentOption=twonic`n", "deploymentOption=twonic`ntarget=vi://administrator%40vsphere.local:T4rget0115Pw@vcenter.example.test/LabDC/host/Edge-Group1`n")
        $r = New-PlacedPlan 1 -IniText $ini
        ($r.Prepared.Errors -join "`n") | Should -Match 'target= carries a vCenter password and the preparation changes the INI' -Because 'such an INI is never copied'
        $lines = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'edge-row-1'; Prepared = $r.Prepared }))
        ($lines -join "`n") | Should -Not -Match 'T4rget0115Pw'
        @($lines | Where-Object { $_ -match '^      target ' }) | Should -BeNullOrEmpty -Because 'the target of the INI is kept, so it is no fill'
        # A target of an override column holding a password is refused by the row contract and never travels.
        $edits = @(Get-UagRowIniEdits -Row (New-Row @{ Overrides = @((New-Over 'General' 'target' 'vi://u:C3llPw0115@vc.example.test/DC/host/C')) }) -Ini $null)
        @($edits | Where-Object { $_.Key -eq 'target' }) | Should -BeNullOrEmpty
        # A target of an override column with no password: the target of the INI is named, never shown.
        $ok = New-PlacedPlan 1 -IniText $ini -RowOver @{ Overrides = @((New-Over 'General' 'target' 'vi://svc%40vsphere.local@vc2.example.test/DC2/host/C2')) }
        $shown = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'edge-row-1'; Prepared = $ok.Prepared }))
        ($shown -join "`n") | Should -Match '(?m)^ +\(the INI holds a value of its own, not shown here\)$'
        ($shown -join "`n") | Should -Not -Match 'T4rget0115Pw'
    }
    It 'a source URL with user information is shown with it hidden, as the detail of -OvaPath and as a value' {
        Set-FourPlacements
        $ini = (Get-BareIni 1).Replace("source=./$($script:OvaLeaf)", 'source=https://dluser:Src0115Pw@files.example.test/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova')
        $r = New-PlacedPlan 1 -IniText $ini -CtxOver @{ OvaPath = (Join-Path $script:Pkg $script:OvaLeaf) }
        $lines = @(Get-UagPreparedLines -Plans @($r.Plan))
        $lines | Should -Contain '                            (the INI says https://***@files.example.test/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova)'
        ($lines -join "`n") | Should -Not -Match 'Src0115Pw|dluser'
        # -OvaPath as a URL with user information: the row is refused for it, and the block hides it all the same.
        $u = New-PlacedPlan 1 -CtxOver @{ OvaPath = 'https://ovauser:0va0115Pw@dl.example.test/euc-unified-access-gateway-26.09.1.0-1_OVF10.ova' }
        ($u.Prepared.Errors -join "`n") | Should -Match '\[General\] source \(a URL with a user name or a password before its host\)'
        $shown = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'edge-row-1'; Prepared = $u.Prepared }))
        $shown | Should -Contain '      source                https://***@dl.example.test/euc-unified-access-gateway-26.09.1.0-1_OVF10.ova'
        ($shown -join "`n") | Should -Not -Match '0va0115Pw|ovauser'
    }
    It 'the run log keeps one sentence per fill, the state file the source and the details, and a resume shows the block of the dry run' {
        Set-FourPlacements
        $r = New-PlacedPlan 1
        $run = Join-Path $script:Work 'run-0115'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $path = Save-UagPreparedIni -Plan $r.Plan -RunDir $run
        $path | Should -Exist
        $log = Get-Content (Join-Path $run 'run.log') -Raw
        $log | Should -Match ([regex]::Escape("prepare edge-row-1 name: the NewName column of the workbook, in place of the INI's own name 'edge-appliance-built-no-1'"))
        $log | Should -Match ([regex]::Escape("prepare edge-row-1 target: discovered from VM 'old-edge-appliance-no-1' (datacenter LabDC, cluster Edge-Group1, host esxa.example.test since DRS is off)"))
        $log | Should -Match ([regex]::Escape("prepare edge-row-1 netManagementNetwork: discovered from VM 'old-edge-appliance-no-1' (Management (NIC 2), port group VM Network)"))
        $log | Should -Match ([regex]::Escape("prepare edge-row-1 folder: discovered from VM 'old-edge-appliance-no-1' (VM folder Datacenter-VMs/UAG/Previous)"))
        $log | Should -Match 'prepare edge-row-1 OK 6 key\(s\) set \(name, target, ds, netInternet, netManagementNetwork, folder\), 0 section\(s\) left out; source '
        $st = Get-UagState -RunDir $run -Name 'edge-row-1'
        $t = @($st.prepared.fills | Where-Object { $_.key -eq 'target' })[0]
        $t.source | Should -BeExactly 'VM old-edge-appliance-no-1'
        $t.sourceDetail | Should -BeExactly 'LabDC, Edge-Group1, host esxa.example.test, DRS off'
        @($st.prepared.fills | Where-Object { $_.key -eq 'netInternet' })[0].detail | Should -BeExactly 'NIC 1'
        $t.origin | Should -BeExactly "discovered from VM 'old-edge-appliance-no-1' (datacenter LabDC, cluster Edge-Group1, host esxa.example.test since DRS is off)"
        (Get-Content (Join-Path $run 'state' 'edge-row-1.json') -Raw) | Should -Not -Match 'VcPw0115'
        # The resume reads the record back: the block is the block of the dry run, the second line saying the file is reused.
        $again = Get-UagPreparedIni -Row $r.Row -IniPath $r.Path -Context (New-Ctx @{ Resuming = $true; RunDir = $run }) 6>$null
        $again.Reused | Should -BeTrue
        $dry = @(Get-UagPreparedLines -Plans @($r.Plan))
        $res = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'edge-row-1'; Prepared = $again }))
        @($res[1..2]) | Should -Be @('    (Edge appliance no 1.ini is the source; it is not written; reused from the', '    run folder, nothing asked again)')
        @($res[0]) + @($res[3..($res.Count - 1)]) | Should -Be (@($dry[0]) + @($dry[2..($dry.Count - 1)]))
    }
    It 'the dispatch prints each line of the block as it is, and the block has one caller' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        @([regex]::Matches($text, 'Get-UagPreparedLines -Plans')).Count | Should -Be 1
        $text | Should -Match ([regex]::Escape('foreach ($l in $prepLines) {') + '\s*' + [regex]::Escape('if ($l) { Write-UiLine -Color $script:ui.Text -Text $l } else { Write-UiBlank }'))
        $text | Should -Not -Match ([regex]::Escape("Write-UiText -T `$l.Trim() -I '    '")) -Because 'wrapped again, a long value broke the columns'
    }
    It 'the console of a row: every line printed as it is, colors aside' {
        Set-FourPlacements
        $plan = (New-PlacedPlan 1).Plan
        $script:UiPendingSection = ''; $script:UiSectionEmpty = $false
        $printed = @(& { foreach ($l in @(Get-UagPreparedLines -Plans @($plan))) { if ($l) { Write-UiLine -Color $script:ui.Text -Text $l } else { Write-UiBlank } } } 6>&1 | ForEach-Object { "$_" })
        $printed | Should -Be (Get-Block 1 'esxa.example.test' 'Store1')
    }
}
