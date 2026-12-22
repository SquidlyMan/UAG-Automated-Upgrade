# UAG-Automated-Deploy.ps1 0.11.6: the VM names and folders. 1. uagdeploy.ps1
# starts OVF Tool with --powerOffTarget --overwrite, so a cycle side by side
# refuses a replacement under the name of the VM it replaces, with or without
# -AllowOverwrite and under -NoVCenterCheck, and every cycle refuses a
# replacement under the name of the old VM of another enabled row; -Mode
# Deploy keeps -AllowOverwrite. 2. The dry run of a Deploy or a Cycle
# resolves a VM folder an INI or a workbook column names ([General] folder,
# OVF Tool's --vmFolder) in the datacenter of the target: a folder vCenter
# does not hold stops the dry run, every doubt is a warning, and a folder the
# placement discovery read from vCenter is not asked about again. The unit
# tests stub Invoke-WebRequest with a route table, as
# tests/UAD.Fix0113.Tests.ps1 does; the end-to-end runs take the stub prelude
# of tests/UAD.EndToEnd.Tests.ps1, as tests/UAD.VcCredential.Tests.ps1 does.
# Every password here is made up in the test. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116n-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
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
    # A complete INI of two NICs: the VM name, the target, a folder line (none when blank) and the two addresses.
    $script:TargetTwo = 'vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B'
    $script:IniBase = "[General]`nname=%NAME%`nsource=./$($script:OvaLeaf)`ntarget=%TARGET%`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nquiesceMode=false`n%FOLDER%`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    function Get-IniText([string]$Name, [string]$Folder = '', [string]$Target = $script:TargetTwo, [string]$Ip0 = '192.0.2.30', [string]$Ip1 = '198.51.100.30') {
        return $script:IniBase.Replace('%NAME%', $Name).Replace('%TARGET%', $Target).Replace('%FOLDER%', $(if ($Folder) { "folder=$Folder" } else { '' })).Replace('%IP0%', $Ip0).Replace('%IP1%', $Ip1)
    }

    # ---- The web layer of the unit tests: a route table, as in UAD.Fix0113.Tests.ps1 ----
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
    # The stand-in vCenter: datacenter-2 'DC Two' (and datacenter-1 'DC 1'), group-v3 the VM folder at the top of
    # either; Prod (group-v11) and Lab (group-v10) at the top, Prod/UAG (group-v21), Prod/Horizon (group-v20),
    # Prod/UAG/Old (group-v30).
    $script:DefaultTree = [ordered]@{
        'group-v3'  = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' })
        'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }, @{ folder = 'group-v20'; name = 'Horizon' })
        'group-v21' = @(@{ folder = 'group-v30'; name = 'Old' })
    }
    function Set-Vc {
        # -Rest: the 6.x generation. -Datacenters: the answer of the datacenter list. -FailList: the list answers
        # HTTP 500. -NoRoot: the datacenter detail names no VM folder. -FailDetail: the detail answers HTTP 403.
        # -FailFolders: the folder list answers HTTP 403. -Tree: another folder tree. -Boom: the folder list throws
        # an exception of no HTTP kind.
        param([switch]$Rest, [string]$Datacenters = '[{"datacenter":"datacenter-1","name":"DC 1"},{"datacenter":"datacenter-2","name":"DC Two"}]',
              [switch]$FailList, [switch]$NoRoot, [switch]$FailDetail, [switch]$FailFolders, [System.Collections.IDictionary]$Tree, [switch]$Boom)
        $script:Calls.Clear(); $script:Routes = [ordered]@{}
        $script:UagVcFlavor = @{}; if ($Rest) { $script:UagVcFlavor['vcenter.example.test:443'] = 'rest' }
        $script:RestGen = [bool]$Rest
        $script:Tree = if ($Tree) { $Tree } else { $script:DefaultTree }
        $script:DcJson = $Datacenters
        $base = if ($Rest) { '/rest' } else { '/api' }
        $f = if ($Rest) { 'filter\.' } else { '' }
        $script:Wrap = { param([string]$json) if ($script:RestGen) { return (JsonText ('{"value":' + $json + '}')) } return (JsonText $json) }
        $script:Routes["^GET https://vcenter\.example\.test:443$base/vcenter/datacenter/(datacenter-\d+)$"] = if ($FailDetail) { { throw (New-StubHttpError -StatusCode 403) } } elseif ($NoRoot) { { & $script:Wrap '{"name":"DC Two"}' } } else { { & $script:Wrap '{"name":"DC Two","host_folder":"group-h4","vm_folder":"group-v3"}' } }
        $script:Routes["^GET https://vcenter\.example\.test:443$base/vcenter/datacenter$"] = if ($FailList) { { throw (New-StubHttpError -StatusCode 500) } } else { { & $script:Wrap $script:DcJson } }
        $script:Routes["^GET https://vcenter\.example\.test:443$base/vcenter/folder\?${f}type=VIRTUAL_MACHINE&${f}parent_folders=([^&]+)$"] = if ($FailFolders) { { throw (New-StubHttpError -StatusCode 403) } } elseif ($Boom) { { throw [System.InvalidOperationException]::new('the stand-in broke') } } else {
            {
                param([string]$u)
                $id = [regex]::Match($u, 'parent_folders=([^&]+)$').Groups[1].Value
                $kids = @(if ($script:Tree.Contains($id)) { $script:Tree[$id] | ForEach-Object { [ordered]@{ folder = $_.folder; name = $_.name; type = 'VIRTUAL_MACHINE' } } })
                & $script:Wrap (ConvertTo-Json -InputObject @($kids) -Compress)
            }
        }
    }

    # ---- The end-to-end runs: the stub prelude of tests/UAD.EndToEnd.Tests.ps1, as tests/UAD.VcCredential.Tests.ps1 takes it ----
    # Its vCenter (vcenter.example.test) holds vm-5 'UAG5', vm-6 'UAG6' and vm-1 'EXISTING', the datacenters
    # datacenter-1 'DC One' and datacenter-2 'DC Two' (each with the VM folder group-v3 at its top) and the VM
    # folders of $global:VcFolders.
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
    # The passwords of the prelude: not $script:PwD. Variable names ignore letter
    # case, so in the script scope a test file has under the runner the name shadows the automatic
    # $PWD for the whole file, and in a body run at the global scope (a hand run) it IS $PWD, which
    # every Push-Location of Invoke-ScriptInChild replaces with a path.
    $script:PwLines = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; ' +
                  '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
    function New-E2EPackage([string]$Name) {
        # A package folder of its own per Describe: the stand-in leaves log-<name>.txt behind, which the stub vCenter reads as a deployed VM.
        $p = Join-Path $script:Work $Name
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
        [IO.File]::WriteAllText((Join-Path $p $script:OvaLeaf), '')
        return $p
    }
    function Get-E2EPrelude([string]$PkgDir, [string]$Extra = '') { return ($script:BasePrelude + "`n`$global:FakePkg = '$PkgDir'`n" + $script:PwLines + "`n" + $Extra + "`n") }
    # The folders of the stub vCenter for the runs with a folder check: Prod and Lab at the top of every datacenter, UAG
    # inside Prod.
    $script:E2EFolders = "`$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) }"
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'a replacement side by side under the name of the VM it replaces (Get-UagSideBySideNameProblem)' {
    BeforeAll {
        function New-NPlan([string]$Name, [string]$VmName) { return [pscustomobject]@{ Name = $Name; VmName = $VmName } }
        $script:Tail = 'Side by side the old appliance keeps serving until its cut-over, and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the serving appliance off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck. Give the replacement a name of its own (the NewName column, or name= of its INI), or name the old VM in the VmName column by the name it carries in vCenter (renamed there first, when it carries this one), or replace the appliance in place with -InPlace -RenameOld (the INI then takes the addresses of the old appliance)'
    }
    It 'refuses the name of the row when VmName is blank, and says why and the three ways out' {
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan (New-NPlan 'UAG5' 'UAG5') |
            Should -BeExactly ("the replacement would take the VM name 'UAG5', the name of the VM it replaces (the Name of the row; VmName is blank). " + $script:Tail)
    }
    It 'refuses the name in the VmName column, the VM the row names in vCenter' {
        Get-UagSideBySideNameProblem -Row (New-Row @{ VmName = 'uag5-vm' }) -Plan (New-NPlan 'UAG5' 'uag5-vm') |
            Should -BeExactly ("the replacement would take the VM name 'uag5-vm', the name of the VM it replaces (the VmName column). " + $script:Tail)
    }
    It 'compares without regard to letter case and without the blanks at the ends, and shows both spellings' {
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan (New-NPlan 'UAG5' 'uag5') |
            Should -BeExactly ("the replacement would take the VM name 'uag5', the name of the VM it replaces ('UAG5' in the Name of the row, VmName being blank; names compare without regard to letter case). " + $script:Tail)
        Get-UagSideBySideNameProblem -Row (New-Row @{ VmName = ' UAG5-VM ' }) -Plan (New-NPlan 'UAG5' 'uag5-vm') |
            Should -BeExactly ("the replacement would take the VM name 'uag5-vm', the name of the VM it replaces ('UAG5-VM' in the VmName column; names compare without regard to letter case). " + $script:Tail)
    }
    It 'passes the old VM renamed in vCenter first, its new name in VmName, the replacement under the original name' {
        Get-UagSideBySideNameProblem -Row (New-Row @{ VmName = 'UAG5-old' }) -Plan (New-NPlan 'UAG5' 'UAG5') | Should -BeExactly ''
    }
    It 'passes a name of its own, and a plan naming no VM' {
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan (New-NPlan 'UAG5' 'UAG5NEW') | Should -BeExactly ''
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan (New-NPlan 'UAG5' '') | Should -BeExactly ''
        Get-UagSideBySideNameProblem -Row (New-Row @{}) -Plan ([pscustomobject]@{ Name = 'UAG5' }) | Should -BeExactly '' -Because 'a plan of an earlier shape has no VmName'
    }
}

Describe 'a replacement under the name of the old VM of another row (Get-UagCycleRowConflicts -Plans)' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [string]$VmName = '') { return (New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-adm.example.test"; VmName = $VmName }) }
        function New-NPlan([string]$Name, [string]$VmName) { return [pscustomobject]@{ Name = $Name; VmName = $VmName } }
    }
    It 'side by side: refuses the replacement of UAG5 named like the serving old VM of UAG6, whatever the switches' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $c = Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG6NEW'))
        @($c.Errors) | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG6', the name of the old VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank), which keeps serving until the cut-over of UAG6. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power this VM off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell")
    }
    It 'in place: the old VM of the other row is its rollback, and -RenameOld does not lift the refusal either' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $c = Get-UagCycleRowConflicts -Rows $rows -InPlace -Plans @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG6NEW'))
        @($c.Errors) | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG6', the name of the old VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank), which serves until its own shutdown and then stays powered off as the rollback of UAG6. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power this VM off and delete it. This is refused with or without -AllowOverwrite and -RenameOld. The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell")
    }
    It 'a swap of two names is two refusals, one per row' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $c = Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG5'))
        @($c.Errors).Count | Should -Be 2
        $c.Errors[0] | Should -Match ('^' + [regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG6', the name of the old VM of row 3 [UAG6] "))
        $c.Errors[1] | Should -Match ('^' + [regex]::Escape("row 3 [UAG6]: the replacement would take the VM name 'UAG5', the name of the old VM of row 2 [UAG5] "))
    }
    It 'reads the old VM of the other row from its VmName column, else its Name, without regard to letter case' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3 'uag6-vm'))
        @((Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG6'), (New-NPlan 'UAG6' 'UAG6NEW'))).Errors).Count | Should -Be 0 -Because 'the old VM of UAG6 is uag6-vm; the name UAG6 belongs to no VM of the run'
        $e = @((Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG6-VM'), (New-NPlan 'UAG6' 'UAG6NEW'))).Errors)
        @($e).Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape("the name of the old VM of row 3 [UAG6] ('uag6-vm' in its VmName column; names compare without regard to letter case), which keeps serving"))
    }
    It 'leaves the own old VM of a row to the rule of its mode, and distinct names alone' {
        $rows = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        @((Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG5'), (New-NPlan 'UAG6' 'UAG6'))).Errors).Count | Should -Be 0 -Because 'side by side Get-UagSideBySideNameProblem judges it'
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace -Plans @((New-NPlan 'UAG5' 'UAG5'), (New-NPlan 'UAG6' 'UAG6'))).Errors).Count | Should -Be 0 -Because 'in place the vCenter lookup judges it (-AllowOverwrite or -RenameOld)'
        @((Get-UagCycleRowConflicts -Rows $rows -Plans @((New-NPlan 'UAG5' 'UAG5NEW'), (New-NPlan 'UAG6' 'UAG6NEW'))).Errors).Count | Should -Be 0
    }
    It 'does what it did in 0.9.0 without -Plans, or with plans naming no VM' {
        $rows = @((New-CRow 'UAG1' 2), (New-CRow 'UAG2' 3 'UAG1'))
        @((Get-UagCycleRowConflicts -Rows $rows -InPlace).Errors) | Should -Be @("rows UAG1 and UAG2 name the same VM to shut down ('UAG1')")
        @((Get-UagCycleRowConflicts -Rows $rows).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3)) -Plans @((New-NPlan 'UAG5' ''), $null)).Errors) | Should -BeNullOrEmpty
        @((Get-UagCycleRowConflicts -Rows @() -InPlace -Plans @()).Errors) | Should -BeNullOrEmpty
    }
}

Describe 'the datacenter a target names (Get-UagTargetDatacenter)' {
    It 'reads the datacenter right before host, each part percent-decoded' {
        $r = Get-UagTargetDatacenter -Path '/DC%20Two/host/Cluster%20B/esx2.example.test'
        $r.Datacenter | Should -BeExactly 'DC Two'; @($r.Folders).Count | Should -Be 0; $r.Problem | Should -BeExactly ''
        (Get-UagTargetDatacenter -Path '/DC1/host/C1').Datacenter | Should -BeExactly 'DC1'
    }
    It 'reads the vCenter folders above the datacenter; %2F is a slash inside a name' {
        $r = Get-UagTargetDatacenter -Path '/Site%20A/Region%2F1/DC1/host/C1'
        $r.Datacenter | Should -BeExactly 'DC1'
        @($r.Folders) | Should -Be @('Site A', 'Region/1')
    }
    It 'leaves a query of the locator out' {
        (Get-UagTargetDatacenter -Path '/DC1/host/C1?ip=192.0.2.9').Datacenter | Should -BeExactly 'DC1'
        (Get-UagTargetDatacenter -Path '/DC1/host/C1/?dns=esx1.example.test').Datacenter | Should -BeExactly 'DC1'
    }
    It 'guesses at nothing: no host folder, host twice, nothing before it, Host in another letter case, an empty path' {
        foreach ($p in '/host/C1', '/DC1/Cluster1', '/host/host/C1', '/DC1/host/host', '/DC1/Host/C1', '', $null, '/?dns=esx1.example.test') {
            $r = Get-UagTargetDatacenter -Path $p
            $r.Datacenter | Should -BeExactly '' -Because "'$p'"
            $r.Problem | Should -BeExactly 'the target names no datacenter in the form vi://<user>@<vCenter>/<datacenter>/host/<cluster>' -Because "'$p'"
        }
    }
    It 'reads back what New-UagTargetLocator builds' {
        $loc = New-UagTargetLocator -VcHost 'vcenter.example.test' -User 'administrator@vsphere.local' -Datacenter 'DC/1 %x' -DatacenterFolder 'Site A/Sub' -Cluster 'C 1'
        $r = Get-UagTargetDatacenter -Path (Get-UagTargetInfo -Target $loc).Path
        $r.Datacenter | Should -BeExactly 'DC/1 %x'; @($r.Folders) | Should -Be @('Site A', 'Sub')
    }
}

Describe 'a VM folder path in one datacenter (Resolve-UagVcVmFolderPath)' {
    BeforeAll {
        function Resolve-Folder([string]$Path, [string]$Dc = 'DC Two', [hashtable]$Cache = @{}) { return (Resolve-UagVcVmFolderPath -VcHost 'vcenter.example.test' -Port 443 -Token 't' -Datacenter $Dc -FolderPath $Path -Cache $Cache) }
    }
    It 'finds a path two folders down: the datacenter list, its detail, then one folder list per part, in this order' {
        Set-Vc
        $r = Resolve-Folder 'Prod/UAG'
        $r.State | Should -Be 'found'; $r.FolderId | Should -Be 'group-v21'; $r.Path | Should -Be 'Prod/UAG'; $r.Irregular | Should -BeFalse
        $r.DatacenterId | Should -Be 'datacenter-2'; $r.RootId | Should -Be 'group-v3'; $r.Note | Should -Be ''
        @($script:Calls) | Should -Be @('GET https://vcenter.example.test:443/api/vcenter/datacenter',
                                        'GET https://vcenter.example.test:443/api/vcenter/datacenter/datacenter-2',
                                        'GET https://vcenter.example.test:443/api/vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=group-v3',
                                        'GET https://vcenter.example.test:443/api/vcenter/folder?type=VIRTUAL_MACHINE&parent_folders=group-v11') -Because 'the datacenter is matched by name on the list of 0.10.0: no name filter is sent'
        (Resolve-Folder 'Prod/UAG/Old').FolderId | Should -Be 'group-v30'
    }
    It 'calls a folder missing only when the folder above it was listed without it' {
        Set-Vc
        $r = Resolve-Folder 'Nope'
        $r.State | Should -Be 'absent'; $r.Missing | Should -Be 'Nope'; $r.Parent | Should -Be ''; $r.Hint | Should -Be ''; $r.RootId | Should -Be 'group-v3'
        $r2 = Resolve-Folder 'Prod/Nope'
        $r2.State | Should -Be 'absent'; $r2.Missing | Should -Be 'Nope'; $r2.Parent | Should -Be 'Prod'
        $r3 = Resolve-Folder 'Prod/UAG/Old/Gone'
        $r3.State | Should -Be 'absent'; $r3.Missing | Should -Be 'Gone'; $r3.Parent | Should -Be 'Prod/UAG/Old'
    }
    It 'names what vCenter holds near a missing name: another letter case, a blank at an end, a backslash, a path written from vm' {
        Set-Vc
        (Resolve-Folder 'prod/UAG').Hint | Should -BeExactly "vCenter spells it 'Prod'"
        (Resolve-Folder 'Prod /UAG').Hint | Should -BeExactly "vCenter spells it 'Prod'"
        (Resolve-Folder 'Prod\UAG').Hint | Should -BeExactly "the parts of a path are separated by '/'"
        (Resolve-Folder 'vm/Prod').Hint | Should -BeExactly "the path starts below 'vm', the VM folder of the datacenter itself"
        foreach ($p in 'prod/UAG', 'Prod /UAG', 'Prod\UAG', 'vm/Prod') { (Resolve-Folder $p).State | Should -Be 'absent' -Because "'$p' is written another way than vCenter holds it" }
    }
    It 'marks a path with an empty part, and reads the empty path as the top of the datacenter' {
        Set-Vc
        $r = Resolve-Folder '/Prod/UAG/'
        $r.State | Should -Be 'found'; $r.Path | Should -Be 'Prod/UAG'; $r.Irregular | Should -BeTrue
        (Resolve-Folder 'Prod//UAG').Irregular | Should -BeTrue
        $top = Resolve-Folder ''
        $top.State | Should -Be 'found'; $top.FolderId | Should -Be 'group-v3'; $top.Path | Should -Be ''; $top.Irregular | Should -BeFalse
        (Resolve-Folder '/').Irregular | Should -BeTrue
    }
    It 'cannot tell, and says why, for the datacenter: not listed, another letter case, two of one name, none at all, a list refused' {
        Set-Vc
        (Resolve-Folder 'Prod' 'DC 3').Note | Should -BeExactly "no datacenter named 'DC 3' is listed for the vCenter account of this run"
        (Resolve-Folder 'Prod' 'dc two').Note | Should -BeExactly "no datacenter is named 'dc two' as written (vCenter lists 'DC Two')"
        (Resolve-Folder 'Prod' '').Note | Should -BeExactly 'no datacenter name to look for'
        Set-Vc -Datacenters '[{"datacenter":"datacenter-2","name":"DC Two"},{"datacenter":"datacenter-7","name":"DC Two"}]'
        (Resolve-Folder 'Prod').Note | Should -BeExactly "2 datacenters are named 'DC Two' (in different vCenter folders), and the check does not choose between them"
        Set-Vc -Datacenters '[]'
        (Resolve-Folder 'Prod').Note | Should -BeExactly 'vCenter lists no datacenter for the vCenter account of this run'
        Set-Vc -FailList
        $r = Resolve-Folder 'Prod'
        $r.State | Should -Be 'unknown'; $r.Note | Should -BeLike 'the datacenter list could not be read (HTTP 500*'
    }
    It 'cannot tell, and says why, for the folders: a detail refused or naming no VM folder, a list refused' {
        Set-Vc -FailDetail
        $r = Resolve-Folder 'Prod'
        $r.State | Should -Be 'unknown'; $r.DatacenterId | Should -Be 'datacenter-2'; $r.Note | Should -BeLike "the detail of datacenter 'DC Two' could not be read (HTTP 403*"
        Set-Vc -NoRoot
        (Resolve-Folder 'Prod').Note | Should -BeExactly "the detail of datacenter 'DC Two' names no VM folder"
        Set-Vc -FailFolders
        $r2 = Resolve-Folder 'Prod/UAG'
        $r2.State | Should -Be 'unknown'; $r2.RootId | Should -Be 'group-v3'
        $r2.Note | Should -BeLike "the VM folders at the top level of datacenter 'DC Two' could not be listed (HTTP 403*"
    }
    It 'cannot tell when an answer shows a filter not applied: the folder asked about listed inside itself, a loop on the path' {
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v3'; name = 'vm' }, @{ folder = 'group-v11'; name = 'Prod' }) })
        (Resolve-Folder 'Prod').Note | Should -BeExactly "the VM folders at the top level of datacenter 'DC Two' could not be listed (vCenter vcenter.example.test listed the folder 'group-v3' among the folders inside it: its folder list did not apply the filter parent_folders)"
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }); 'group-v21' = @(@{ folder = 'group-v11'; name = 'Again' }) })
        (Resolve-Folder 'Prod/UAG/Again').Note | Should -BeExactly "the folder list named the folder 'Again' (group-v11) a second time on the path, so it did not apply its filter parent_folders"
    }
    It 'cannot tell between two folders of one name side by side, nor read a folder whose name holds a slash' {
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v12'; name = 'Prod' }) })
        (Resolve-Folder 'Prod/UAG').Note | Should -BeExactly "2 VM folders named 'Prod' sit at the top level of datacenter 'DC Two'"
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v13'; name = 'Prod/UAG' }) })
        foreach ($p in 'Prod/UAG', 'Prod/UAG/Old') {
            (Resolve-Folder $p).Note | Should -BeExactly "the VM folder 'Prod/UAG' at the top level of datacenter 'DC Two' holds a '/' in its name and reads as the path, and how OVF Tool reads such a name is not known" -Because "'$p'"
        }
    }
    It 'speaks the 6.x generation: the filter prefix and the value wrapper' {
        Set-Vc -Rest
        $r = Resolve-Folder 'Prod/UAG'
        $r.State | Should -Be 'found'; $r.FolderId | Should -Be 'group-v21'
        @($script:Calls) | Should -Be @('GET https://vcenter.example.test:443/rest/vcenter/datacenter',
                                        'GET https://vcenter.example.test:443/rest/vcenter/datacenter/datacenter-2',
                                        'GET https://vcenter.example.test:443/rest/vcenter/folder?filter.type=VIRTUAL_MACHINE&filter.parent_folders=group-v3',
                                        'GET https://vcenter.example.test:443/rest/vcenter/folder?filter.type=VIRTUAL_MACHINE&filter.parent_folders=group-v11')
        (Resolve-Folder 'Prod/Nope').State | Should -Be 'absent'
    }
    It 'asks vCenter once per answer for every path of one cache, and sends a failed call no second time' {
        Set-Vc
        $cache = @{}
        (Resolve-Folder 'Prod/UAG' -Cache $cache).State | Should -Be 'found'
        (Resolve-Folder 'Prod/Horizon' -Cache $cache).State | Should -Be 'found'
        (Resolve-Folder 'Lab' -Cache $cache).State | Should -Be 'found'
        @($script:Calls).Count | Should -Be 4 -Because 'the list, the detail, the folders of group-v3 and of group-v11, each once'
        Set-Vc -FailFolders
        $cache2 = @{}
        (Resolve-Folder 'Prod' -Cache $cache2).State | Should -Be 'unknown'
        (Resolve-Folder 'Lab' -Cache $cache2).State | Should -Be 'unknown'
        @($script:Calls | Where-Object { $_ -match '/vcenter/folder\?' }).Count | Should -Be 1
    }
    It 'never throws: an exception of no HTTP kind is a doubt' {
        Set-Vc -Boom
        { $script:Rb = Resolve-Folder 'Prod' } | Should -Not -Throw
        $script:Rb.State | Should -Be 'unknown'
        $script:Rb.Note | Should -BeLike "the VM folders at the top level of datacenter 'DC Two' could not be listed (*the stand-in broke*"
    }
}

Describe 'the folder of one plan (Get-UagPlanFolderCheck)' {
    BeforeAll {
        function New-FPlan([string]$Folder = 'Prod/UAG', [string]$Target = $script:TargetTwo, [string]$Leaf = 'f.ini') {
            $p = Write-Ini $Leaf (Get-IniText 'UAG3DEPLOY' -Folder $Folder -Target $Target)
            return (Get-UagDeployPlan -Row (New-Row @{ Name = 'UAG3'; IniFile = $Leaf }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        function Get-Check($Plan, [switch]$InPlace) { return (Get-UagPlanFolderCheck -Plan $Plan -VcHost 'vcenter.example.test' -Port 443 -Token 't' -InPlace:$InPlace) }
    }
    It 'asks vCenter nothing for a plan with no folder, no target, no INI, or a folder the placement discovery read' {
        Set-Vc
        Get-Check (New-FPlan -Folder '') | Should -BeNullOrEmpty
        $noTarget = New-FPlan
        $noTarget.TargetInfo = $null
        Get-Check $noTarget | Should -BeNullOrEmpty
        Get-Check ([pscustomobject]@{ Label = 'x.ini'; Ini = $null; TargetInfo = $null }) | Should -BeNullOrEmpty
        $read = New-FPlan
        $read | Add-Member -NotePropertyName Prepared -NotePropertyValue ([pscustomobject]@{ FolderFromVCenter = $true; Reused = $false; Fills = @() }) -Force
        Get-Check $read | Should -BeNullOrEmpty -Because 'the folder was read from vCenter a moment before'
        @($script:Calls).Count | Should -Be 0
    }
    It 'checks a folder of a prepared INI reused on a resume: it was read in an earlier process' {
        Set-Vc
        $plan = New-FPlan -Folder 'Prod/UAG'
        $plan | Add-Member -NotePropertyName Prepared -NotePropertyValue ([pscustomobject]@{ Reused = $true; PreparedPath = '/runs/r1/deploy/UAG3/UAG3DEPLOY.prepared.ini'; Fills = @() }) -Force
        (Get-Check $plan).Line | Should -BeExactly "VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test"
        @($script:Calls).Count | Should -Be 4
    }
    It 'a folder found is one line without the label of its INI: the lookup adds the rows naming it' {
        Set-Vc
        $c = Get-Check (New-FPlan)
        $c.Error | Should -BeExactly ''; $c.Warning | Should -BeExactly ''
        $c.Line | Should -BeExactly "VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test"
        $c.Result.FolderId | Should -Be 'group-v21'
    }
    It 'a folder missing is an error naming the folder, the datacenter, the vCenter and the way out; in place it says when OVF Tool would stop' {
        Set-Vc
        (Get-Check (New-FPlan -Folder 'Prod/New')).Error |
            Should -BeExactly "[f.ini] [General] folder 'Prod/New' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'New' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct [General] folder of the INI"
        (Get-Check (New-FPlan -Folder 'Prod/New') -InPlace).Error |
            Should -BeExactly "[f.ini] [General] folder 'Prod/New' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'New' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment, in place after the old appliance is shut down. Create the folder in vCenter first, or correct [General] folder of the INI"
        $c = Get-Check (New-FPlan -Folder 'prod')
        $c.Error | Should -BeExactly "[f.ini] [General] folder 'prod' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'prod' at its top level which the vCenter account of this run can see (vCenter spells it 'Prod'), so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct [General] folder of the INI"
        $c.Warning | Should -BeExactly ''; $c.Line | Should -BeExactly ''
    }
    It 'names the workbook column when a cell of [General] folder set the folder, and the prepared INI of the run folder on a resume' {
        Set-Vc
        $col = New-FPlan -Folder 'Prod/New'
        $col | Add-Member -NotePropertyName Prepared -NotePropertyValue ([pscustomobject]@{ Reused = $false; FolderFromVCenter = $false
            Fills = @([pscustomobject]@{ Section = 'General'; Key = 'folder'; Value = 'Prod/New'; Origin = 'the column [General] folder of the workbook (the INI holds no value)' }) }) -Force
        (Get-Check $col).Error | Should -BeLike '*, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct the cell of the workbook column `[General`] folder of this row'
        $again = New-FPlan -Folder 'Prod/New'
        $again | Add-Member -NotePropertyName Prepared -NotePropertyValue ([pscustomobject]@{ Reused = $true; PreparedPath = '/runs/r1/deploy/UAG3/UAG3DEPLOY.prepared.ini'; Fills = @() }) -Force
        (Get-Check $again).Error | Should -BeLike '*. Create the folder in vCenter first; or correct the path and delete the prepared INI of this run folder (/runs/r1/deploy/UAG3/UAG3DEPLOY.prepared.ini), so the resume prepares the row again'
    }
    It 'a check which cannot tell is a warning, and the row goes on' {
        Set-Vc
        $c = Get-Check (New-FPlan -Target 'vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1')
        $c.Error | Should -BeExactly ''
        $c.Warning | Should -BeExactly "[f.ini] [General] folder 'Prod/UAG' could not be checked in vCenter vcenter.example.test: no datacenter named 'DC1' is listed for the vCenter account of this run. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder"
        (Get-Check (New-FPlan -Target 'vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1') -InPlace).Warning | Should -BeLike '*. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder, in place after the old appliance is shut down'
        Set-Vc
        $t = Get-Check (New-FPlan -Target 'vi://administrator%40vsphere.local@vcenter.example.test/DC1/Cluster1')
        $t.Warning | Should -BeExactly "[f.ini] [General] folder 'Prod/UAG' could not be checked in vCenter vcenter.example.test: the target names no datacenter in the form vi://<user>@<vCenter>/<datacenter>/host/<cluster>. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder"
        @($script:Calls).Count | Should -Be 0 -Because 'a target naming no datacenter asks nothing'
    }
    It 'a path with an empty part is a warning naming the form to write' {
        Set-Vc
        $c = Get-Check (New-FPlan -Folder 'Prod//UAG')
        $c.Error | Should -BeExactly ''; $c.Line | Should -BeExactly ''
        $c.Warning | Should -BeExactly "[f.ini] [General] folder 'Prod//UAG': the VM folder Prod/UAG exists in datacenter 'DC Two' of vCenter vcenter.example.test, but the path holds an empty part (a '/' at its start or its end, or two in a row), and how OVF Tool reads it is not known. Write it as Prod/UAG"
    }
    It 'reads the INI as deployed: the folder of the prepared text, a workbook column included' {
        Set-Vc
        $src = Write-Ini 'g.ini' (Get-IniText 'UAG3DEPLOY' -Folder 'Prod/UAG')
        $row = New-Row @{ Name = 'UAG3'; IniFile = 'g.ini'; Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Lab/New' }) }
        $ctx = @{ Interactive = $false; DeployDir = $script:Pkg; NoPlacementDiscovery = $true }
        $plan = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext $ctx
        $plan.Prepared.FolderFromVCenter | Should -BeFalse
        (Get-Check $plan).Error | Should -BeExactly "[g.ini] [General] folder 'Lab/New' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'New' inside 'Lab' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct the cell of the workbook column [General] folder of this row"
    }
}

Describe 'the folder check inside the vCenter lookup (Invoke-UagVCenterLookup)' {
    BeforeAll {
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-0116' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) return @() }
        $script:LCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0116!' -AsPlainText -Force))
        function New-LPlan([string]$Name, [string]$Folder, [string]$Leaf) {
            $p = Write-Ini $Leaf (Get-IniText "${Name}NEW" -Folder $Folder)
            return (Get-UagDeployPlan -Row (New-Row @{ Name = $Name; IniFile = $Leaf }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
        }
    }
    It 'two rows naming one folder: one line naming both rows, and the folder asked about once' {
        Set-Vc
        $look = Invoke-UagVCenterLookup -Plans @((New-LPlan 'UAG1' 'Prod/UAG' 'l1.ini'), (New-LPlan 'UAG2' 'Prod/UAG' 'l2.ini')) -Credential $script:LCred 6>$null
        @($look.Errors) | Should -BeNullOrEmpty; @($look.Warnings) | Should -BeNullOrEmpty
        @($look.Lines) | Should -Be @("VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test (rows UAG1, UAG2)")
        @($script:Calls).Count | Should -Be 4 -Because 'the list, the detail and two folder lists, once for both rows'
    }
    It 'a folder missing is an error of the lookup, with the label of its INI' {
        Set-Vc
        $look = Invoke-UagVCenterLookup -Plans @((New-LPlan 'UAG1' 'Prod/Nope' 'l3.ini')) -Credential $script:LCred -InPlace:$false 6>$null
        @($look.Errors).Count | Should -Be 1
        $look.Errors[0] | Should -Match ('^' + [regex]::Escape("[l3.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod'"))
        @($look.Warnings) | Should -BeNullOrEmpty; @($look.Lines) | Should -BeNullOrEmpty
    }
    It 'a doubt is a warning of the lookup; a plan with no folder makes no folder call' {
        Set-Vc -FailList
        $look = Invoke-UagVCenterLookup -Plans @((New-LPlan 'UAG1' 'Prod/UAG' 'l4.ini')) -Credential $script:LCred 6>$null
        @($look.Errors) | Should -BeNullOrEmpty
        @($look.Warnings).Count | Should -Be 1
        $look.Warnings[0] | Should -Match ('^' + [regex]::Escape("[l4.ini] [General] folder 'Prod/UAG' could not be checked in vCenter vcenter.example.test: the datacenter list could not be read (HTTP 500"))
        Set-Vc
        $look2 = Invoke-UagVCenterLookup -Plans @((New-LPlan 'UAG1' '' 'l5.ini')) -Credential $script:LCred 6>$null
        @($look2.Lines) | Should -BeNullOrEmpty
        @($script:Calls).Count | Should -Be 0
    }
}

Describe 'the preparation says when it read the folder from vCenter (Get-UagPreparedIni, FolderFromVCenter)' {
    BeforeAll {
        $script:PVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0116!' -AsPlainText -Force))
        $script:Placement = $null
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-prep' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Get-UagVmPlacement { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId, [switch]$WithFolder) return $script:Placement }
        function Get-UagVCenterList {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$Kind, [string]$DatacenterId, [string]$ClusterId)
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
            return [pscustomobject]@{ RootId = 'group-v3'; Truncated = $false; Folders = @([pscustomobject]@{ Id = 'group-v10'; Name = 'Lab'; Path = 'Lab' }, [pscustomobject]@{ Id = 'group-v21'; Name = 'UAG'; Path = 'Prod/UAG' }) }
        }
        function Test-UiInteractive { return $false }
        $script:PAnswers = [System.Collections.Generic.Queue[string]]::new()
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly) $script:UiInputEnded = $false; if ($script:PAnswers.Count -eq 0) { $script:UiInputEnded = $true; return '' }; return $script:PAnswers.Dequeue() }
        function Set-PAnswers([string[]]$A) { $script:PAnswers.Clear(); foreach ($x in $A) { $script:PAnswers.Enqueue($x) } }
        function New-Placement([hashtable]$Over) {
            $p = [ordered]@{ Found = $true; VmId = 'vm-5'; VmName = 'UAG1'; PowerState = 'POWERED_ON'; Datacenter = 'DC 1'; DatacenterId = 'datacenter-1'; Cluster = 'C1'; ClusterId = 'domain-c8'; DrsEnabled = $true
                             HostName = 'esx1.example.test'; HostId = 'host-20'; Datastore = 'DS1'; Networks = [ordered]@{ netInternet = 'DMZ-Internet'; netManagementNetwork = 'DMZ-Mgmt'; netBackendNetwork = '' }
                             VmFolderAsked = $true; VmFolderKnown = $true; VmFolder = 'Prod/UAG'; VmFolderNote = ''; Candidates = @(); Notes = @() }
            foreach ($k in $Over.Keys) { $p[$k] = $Over[$k] }
            return [pscustomobject]$p
        }
        function New-PCtx([hashtable]$Over) {
            $c = @{ Interactive = $false; DeployDir = $script:Pkg; VcCred = $script:PVcCred; VCenter = 'vcenter.example.test'; DatacenterFolderGiven = $true }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function New-PRow([hashtable]$Over) { $r = New-Row @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'b.ini' }; foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }; return $r }
        # An INI lacking target, ds and both networks of its option, and naming no folder.
        $script:Bare = "[General]`nname=UAG1NEW`nsource=./$($script:OvaLeaf)`ndeploymentOption=twonic`nip0=192.0.2.10`nnetmask0=255.255.255.0`nip1=198.51.100.10`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    }
    It 'is true for the folder of the VM being replaced, filled with its target' {
        $script:Placement = New-Placement @{}
        $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-Ini 'b1.ini' $script:Bare) -Context (New-PCtx @{}) 6>$null
        @($p.Fills | Where-Object { $_.Key -eq 'folder' })[0].Value | Should -Be 'Prod/UAG'
        $p.FolderFromVCenter | Should -BeTrue
    }
    It 'is true for a folder picked from the numbered list of VM folders' {
        $script:Placement = New-Placement @{}
        Set-PAnswers @('n', '1', '2', '1', '1', '2')     # no; cluster 1; folder 2 (Prod/UAG); datastore 1; Internet 1; Management 2
        $p = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-Ini 'b2.ini' $script:Bare) -Context (New-PCtx @{ Interactive = $true }) 6>$null
        @($p.Fills | Where-Object { $_.Key -eq 'folder' })[0].Origin | Should -Be 'chosen from the lists (VM folder Prod/UAG)'
        $p.FolderFromVCenter | Should -BeTrue
    }
    It 'is false for a folder the INI names, a folder a workbook column sets, a VM at the top of its datacenter and a reused preparation' {
        $script:Placement = New-Placement @{}
        $own = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-Ini 'b3.ini' ($script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`nfolder=Mine/Own`n"))) -Context (New-PCtx @{}) 6>$null
        $own.FolderFromVCenter | Should -BeFalse
        $col = Get-UagPreparedIni -Row (New-PRow @{ Overrides = @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Site B/UAG' }) }) -IniPath (Write-Ini 'b4.ini' $script:Bare) -Context (New-PCtx @{}) 6>$null
        @($col.Fills | Where-Object { $_.Key -eq 'folder' })[0].Value | Should -Be 'Site B/UAG'
        $col.FolderFromVCenter | Should -BeFalse
        $script:Placement = New-Placement @{ VmFolder = '' }
        $top = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-Ini 'b5.ini' $script:Bare) -Context (New-PCtx @{}) 6>$null
        $top.FolderFromVCenter | Should -BeFalse
        $run = Join-Path $script:Work 'run-reused'
        $pp = Get-UagPreparedIniPath -RunDir $run -Name 'UAG1' -VmName 'UAG1NEW'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $pp) -Force
        [IO.File]::WriteAllText($pp, $script:Bare.Replace("deploymentOption=twonic`n", "deploymentOption=twonic`nfolder=Prod/UAG`n"))
        $again = Get-UagPreparedIni -Row (New-PRow @{}) -IniPath (Write-Ini 'b6.ini' $script:Bare) -Context (New-PCtx @{ Resuming = $true; RunDir = $run }) 6>$null
        $again.Reused | Should -BeTrue
        $again.FolderFromVCenter | Should -BeFalse -Because 'a folder read in an earlier process is checked again'
    }
}

Describe 'End to end: the refusals of a cycle, and Deploy left alone' {
    BeforeAll {
        $script:GPkg = New-E2EPackage 'pkg-g1'
        $script:GIni = Join-Path $script:Work 'gini'
        $null = New-Item -ItemType Directory -Path $script:GIni -Force
        # Side by side the replacements take addresses of their own; in place the addresses of the appliances they replace.
        [IO.File]::WriteAllText((Join-Path $script:GIni 'repl5.ini'), (Get-IniText 'UAG5NEW'))
        [IO.File]::WriteAllText((Join-Path $script:GIni 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $script:GIni 'ip6.ini'), (Get-IniText 'UAG6NEW' -Ip0 '192.0.2.60' -Ip1 '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:GIni 'dep.ini'), (Get-IniText 'UAG3DEPLOY'))
        $script:GOut = Join-Path $script:Work 'out-g1'
        function Write-GCsv([string]$Leaf, [string]$Rows) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName`n$Rows"); return $p }
        function Get-GArgs([string]$Csv, [string]$Mode = 'Cycle') { return "-Mode $Mode -Workbook '$Csv' -IniFolder '$($script:GIni)' -UagDeployScript '$($script:GPkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:GOut)' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1" }
        function Get-GCalls([string]$Leaf) { return @(Get-Content (Join-Path $script:Work $Leaf)) }
        $script:G1Text = "row 2 [UAG5]: the replacement would take the VM name 'UAG5', the name of the VM it replaces (the Name of the row; VmName is blank). Side by side the old appliance keeps serving until its cut-over, and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the serving appliance off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck."
    }
    It 'side by side: a replacement named like the old VM stops the dry run before any vCenter call' {
        $csv = Write-GCsv 'g-same.csv' "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg) -Arguments "$(Get-GArgs $csv); `$global:Calls | Out-File '$($script:Work)/calls-g1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape($script:G1Text))
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $flat | Should -Not -Match 'equals the workbook Name of the old appliance' -Because 'the warning of 0.11.5 is gone'
        @(Get-GCalls 'calls-g1.txt' | Where-Object { $_ -match '^POST https://vcenter[^ ]*/api/session' }).Count | Should -Be 0
        Test-Path (Join-Path $script:GOut 'runs') | Should -BeFalse
    }
    It 'side by side: -AllowOverwrite lifts nothing' {
        $csv = Write-GCsv 'g-same2.csv' "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg) -Arguments "$(Get-GArgs $csv) -AllowOverwrite" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape($script:G1Text))
        Flat $r.Lines | Should -Not -Match 'DRY RUN: nothing was created'
    }
    It 'side by side: -NoVCenterCheck lifts nothing, and the refusal reads no vCenter' {
        $csv = Write-GCsv 'g-same3.csv' "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg) -Arguments "$(Get-GArgs $csv) -NoVCenterCheck; `$global:Calls | Out-File '$($script:Work)/calls-g3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape($script:G1Text))
        @(Get-GCalls 'calls-g3.txt' | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0
    }
    It 'side by side: passes with the old VM renamed by hand and named in VmName, the replacement under the original name' {
        $csv = Write-GCsv 'g-s23.csv' "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,UAG5-old`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg "`$global:VmNames['vm-5'] = 'UAG5-old'") -Arguments (Get-GArgs $csv) -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match 'Validation passed'
        $flat | Should -Match 'UAG5 UAG5 yes' -Because 'the lookup table: no VM in vCenter holds the name UAG5 any more'
        $flat | Should -Match 'DRY RUN: nothing was created'
    }
    It 'in place: a replacement named like the old VM of another row stops an apply before any shutdown, with -AllowOverwrite too' {
        $csv = Write-GCsv 'g-cross.csv' "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,UAG6NEW,`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg) `
                -Arguments "$(Get-GArgs $csv) -InPlace -AllowOverwrite -Apply -Force -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$($script:Work)/calls-g5.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG6', the name of the old VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank), which serves until its own shutdown and then stays powered off as the rollback of UAG6. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power this VM off and delete it. This is refused with or without -AllowOverwrite and -RenameOld."))
        $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $calls = Get-GCalls 'calls-g5.txt'
        @($calls | Where-Object { $_ -match 'guest/power|power\?action=|/power/(stop|start)' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match 'uag5-adm|uag6-adm' }).Count | Should -Be 0 -Because 'nothing is exported'
        Test-Path (Join-Path $script:GOut 'runs') | Should -BeFalse
    }
    It 'Deploy is left alone: a VM of the same name is replaced with -AllowOverwrite' {
        $csv = Write-GCsv 'g-dep.csv' "uag1-adm.example.test,UAG3,Prod,9443,dep.ini,Y,EXISTING,`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:GPkg) -Arguments "$(Get-GArgs $csv 'Deploy') -AllowOverwrite" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("a VM named 'EXISTING' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it (-AllowOverwrite given)"))
    }
}

Describe 'End to end: the VM folder of an INI or a workbook column, checked in the dry run' {
    BeforeAll {
        $script:FPkg = New-E2EPackage 'pkg-g11'
        $script:FIni = Join-Path $script:Work 'fini'
        $null = New-Item -ItemType Directory -Path $script:FIni -Force
        [IO.File]::WriteAllText((Join-Path $script:FIni 'fold.ini'), (Get-IniText 'UAG3DEPLOY' -Folder 'Prod/UAG'))
        [IO.File]::WriteAllText((Join-Path $script:FIni 'nope.ini'), (Get-IniText 'UAG3DEPLOY' -Folder 'Prod/Nope'))
        [IO.File]::WriteAllText((Join-Path $script:FIni 'nofold.ini'), (Get-IniText 'UAG3DEPLOY'))
        [IO.File]::WriteAllText((Join-Path $script:FIni 'site.ini'), (Get-IniText 'UAG3DEPLOY' -Folder 'Prod/UAG' -Target 'vi://administrator%40vsphere.local@vcenter.example.test/Site%20A/DC%20Two/host/Cluster%20B'))
        [IO.File]::WriteAllText((Join-Path $script:FIni 'dc1.ini'), (Get-IniText 'UAG3DEPLOY' -Folder 'Prod/UAG' -Target 'vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1'))
        [IO.File]::WriteAllText((Join-Path $script:FIni 'ipf.ini'), (Get-IniText 'UAG5NEW' -Folder 'Prod/Nope' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        # The administrator's INI lacking source, target, ds and both networks (the placement discovery fills them, the folder among them).
        [IO.File]::WriteAllText((Join-Path $script:FIni 'disc.ini'), ((($script:IniBase -split "`n") | Where-Object { $_ -notmatch '^(source|target|ds|netInternet|netManagementNetwork)=' }) -join "`n").Replace('%NAME%', 'UAG3DEPLOY').Replace('%FOLDER%', '').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        $script:FOut = Join-Path $script:Work 'out-g11'
        function Write-FCsv([string]$Leaf, [string]$Ini, [string]$Extra = '', [string]$Name = 'UAG3') {
            # One Deploy row; -Extra: the cell of a workbook column [General] folder. The row UAG5 is the VM vm-5 of the stub.
            $p = Join-Path $script:Work $Leaf
            $head = 'Fqdn,Name,Environment,Port,IniFile,Enabled,NewName' + $(if ($Extra) { ',[General] folder' })
            [IO.File]::WriteAllText($p, "$head`nuag1-adm.example.test,$Name,Prod,9443,$Ini,Y,UAG3DEPLOY$(if ($Extra) { ",$Extra" })`n")
            return $p
        }
        function Get-FArgs([string]$Csv) { return "-Mode Deploy -Workbook '$Csv' -IniFolder '$($script:FIni)' -UagDeployScript '$($script:FPkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:FOut)' -VCenterCredential `$vc -ThrottleLimit 1" }
        function Invoke-FRun([string]$Csv, [string]$More = '', [string]$Extra = '', [string]$Calls = '') {
            $tail = if ($Calls) { "; `$global:Calls | Out-File '$($script:Work)/$Calls'" } else { '' }
            return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:FPkg ($script:E2EFolders + "`n" + $Extra)) -Arguments "$(Get-FArgs $Csv) $More$tail" -WorkingDirectory $script:Work)
        }
        function Get-FCalls([string]$Leaf) { return @(Get-Content (Join-Path $script:Work $Leaf)) }
        $script:NopeText = "[nope.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct [General] folder of the INI"
    }
    It 'a folder vCenter holds: one line under the vCenter table naming the row, and the folder read with the calls of record' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-ok.csv' 'fold.ini') -Calls 'calls-f1.txt'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test (row UAG3)"))
        $flat | Should -Match 'DRY RUN: nothing was created'
        $calls = Get-FCalls 'calls-f1.txt'
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/datacenter ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/datacenter/datacenter-2 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/api/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v3 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/api/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v11 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^(PUT|POST .*jwt|POST .*/sdk)' }).Count | Should -Be 0
    }
    It 'a folder vCenter does not hold stops the dry run, with the folder, the datacenter and the vCenter named' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-nope.csv' 'nope.ini')
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape($script:NopeText))
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
        Test-Path (Join-Path $script:FOut 'runs') | Should -BeFalse
    }
    It 'a folder of a workbook column is checked the same way, and the error names the column' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-col.csv' 'nofold.ini' 'Prod/Nope')
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("[nofold.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct the cell of the workbook column [General] folder of this row"))
    }
    It 'vCenter 6.5 to 6.7: the same folder through the filter. prefix and the value wrapper' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-rest.csv' 'fold.ini') -Extra "`$global:VcGen = 'rest'" -Calls 'calls-f4.txt'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test (row UAG3)"))
        $calls = Get-FCalls 'calls-f4.txt'
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/rest/vcenter/datacenter ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/rest/vcenter/datacenter/datacenter-2 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/rest/vcenter/folder\?filter\.type=VIRTUAL_MACHINE&filter\.parent_folders=group-v3 ' }).Count | Should -Be 1
    }
    It '-NoVCenterCheck checks no folder and makes no vCenter call' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-novc.csv' 'nope.ini') -More '-NoVCenterCheck' -Calls 'calls-f5.txt'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Flat $r.Lines | Should -Not -Match '\[General\] folder|VM folder:'
        @(Get-FCalls 'calls-f5.txt' | Where-Object { $_ -match 'vcenter\.' }).Count | Should -Be 0
    }
    It 'a datacenter inside a vCenter folder is found by its name' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-site.csv' 'site.ini')
        $r.ExitCode | Should -Be 0 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("VM folder: 'Prod/UAG' ([General] folder) exists in datacenter 'DC Two' of vCenter vcenter.example.test (row UAG3)"))
    }
    It 'a check which cannot tell is a warning under its row, and the dry run goes on' {
        $r = Invoke-FRun -Csv (Write-FCsv 'f-dc1.csv' 'dc1.ini')
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("[General] folder 'Prod/UAG' could not be checked in vCenter vcenter.example.test: no datacenter named 'DC1' is listed for the vCenter account of this run. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder"))
        $flat | Should -Match 'DRY RUN: nothing was created'
    }
    It 'a folder the placement discovery read from the VM being replaced is not asked about again' {
        $ova = Join-Path $script:FPkg $script:OvaLeaf
        $r = Invoke-FRun -Csv (Write-FCsv 'f-disc.csv' 'disc.ini' -Name 'UAG5') -More "-OvaPath '$ova' -VCenter vcenter.example.test" -Extra "`$global:VcVmFolder = 'group-v21'" -Calls 'calls-f8.txt'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape('netManagementNetwork DMZ-Mgmt (NIC 2) folder Prod/UAG')) -Because 'the discovery filled the folder of the VM being replaced'
        $flat | Should -Not -Match ([regex]::Escape("VM folder: 'Prod/UAG'")) -Because 'no line of the folder check: the folder was read from vCenter a moment before'
        $calls = Get-FCalls 'calls-f8.txt'
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/datacenter/datacenter-2 ' }).Count | Should -Be 1 -Because 'the detail is read once, by the discovery'
        @($calls | Where-Object { $_ -match '/api/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v3 ' }).Count | Should -Be 1
    }
    It 'in place: a missing folder stops an apply before the export and the shutdown of the old appliance' {
        $csv = Join-Path $script:Work 'f-ip.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,ipf.ini,Y,UAG5NEW,UAG5`n")
        $more = "-Credential `$global:Cred -InPlace -Apply -Force -RootPassword `$root -AdminPassword `$admin"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:FPkg $script:E2EFolders) `
                -Arguments ((Get-FArgs $csv).Replace('-Mode Deploy', '-Mode Cycle') + " $more; `$global:Calls | Out-File '$($script:Work)/calls-f9.txt'") -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("[ipf.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment, in place after the old appliance is shut down. Create the folder in vCenter first, or correct [General] folder of the INI"))
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
        $calls = Get-FCalls 'calls-f9.txt'
        @($calls | Where-Object { $_ -match 'guest/power|power\?action=|/power/(stop|start)' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match 'uag5-adm' }).Count | Should -Be 0 -Because 'nothing is exported'
        Test-Path (Join-Path $script:FOut 'runs') | Should -BeFalse
    }
}

# ---- Further cases ----

Describe 'side by side, vCenter backs the rule of the workbook (Get-UagSideBySideHitProblem)' {
    BeforeAll {
        $script:HitMsg = "[r.ini] a VM named 'UAG5' exists in vCenter vc.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it"
        function New-Vm([string]$Id, [string]$State = 'POWERED_ON', [string]$Name = 'UAG5') { return [pscustomobject]@{ name = $Name; vm = $Id; power_state = $State } }
        function New-Own([string]$Name, [object[]]$Vms = @(), [switch]$Given) { return [pscustomobject]@{ Name = $Name; Given = [bool]$Given; Vms = @($Vms) } }
        function Get-Hit([object[]]$Hits, [hashtable]$Kept = @{}, $Own = $null, [switch]$Earlier) {
            return (Get-UagSideBySideHitProblem -Message $script:HitMsg -VcHost 'vc.example.test' -VcKey 'VC.example.test:443' -Hits $Hits -Kept $Kept -OwnOld $Own -RowName 'UAG5' -Earlier:$Earlier)
        }
        $script:RunningText = "$($script:HitMsg). Side by side the cycle keeps every old appliance serving, and the script knows them only by the names the workbook gives them (VmName, else Name), so no switch lets OVF Tool replace a VM which is not powered off: this one may be one of them"
        $script:RunningWay = 'Give the replacement a name of its own (the NewName column, or name= of its INI); or, when the VM is no appliance of the workbook, power it off first and pass -AllowOverwrite'
    }
    It 'refuses an old VM of a row under the name of a replacement, powered off or not, and names the row' {
        $kept = @{ 'vc.example.test:443|vm-6' = [pscustomobject]@{ Row = 'UAG6'; Name = 'UAG6'; Given = $false }; 'vc.example.test:443|vm-5' = [pscustomobject]@{ Row = 'UAG5'; Name = 'uag5-vm'; Given = $true } }
        Get-Hit -Hits @(New-Vm 'vm-6' 'POWERED_OFF' 'UAG6') -Kept $kept -Own (New-Own 'UAG5' @(New-Vm 'vm-5')) |
            Should -BeExactly "$($script:HitMsg). It is the old VM of row UAG6 (vm-6, found under 'UAG6', its Name, VmName being blank), which a cycle side by side never powers off or deletes; OVF Tool would do both. This is refused with or without -AllowOverwrite. Give the replacement a name of its own (the NewName column, or name= of its INI)"
        Get-Hit -Hits @(New-Vm 'vm-5') -Kept $kept -Own (New-Own 'uag5-vm' @(New-Vm 'vm-5') -Given) -Earlier |
            Should -Match ([regex]::Escape("It is the old VM of this row (vm-5, found under 'uag5-vm', its VmName column), which a cycle side by side never powers off or deletes")) -Because 'not even as the leftover of an earlier attempt'
    }
    It 'refuses a running VM which is no old VM it knows of, and asks for the vCenter name when the old VM of the row is not found under its name' {
        Get-Hit -Hits @(New-Vm 'vm-9') -Own (New-Own 'UAG5' @(New-Vm 'vm-5')) | Should -BeExactly "$($script:RunningText). $($script:RunningWay)"
        Get-Hit -Hits @(New-Vm 'vm-5') -Own (New-Own 'UAG5-old' -Given) |
            Should -BeExactly "$($script:RunningText) (vCenter vc.example.test holds no VM named 'UAG5-old', the VmName column of this row, so the script cannot tell a running VM from the appliance this row replaces: put the name vCenter gives the old VM in the VmName column, after renaming the old VM there first when it carries the name of the replacement). $($script:RunningWay)"
        Get-Hit -Hits @(New-Vm 'vm-5') -Own (New-Own 'UAG5') | Should -Match ([regex]::Escape("holds no VM named 'UAG5', the Name of this row, VmName being blank, so the script cannot tell"))
        Get-Hit -Hits @((New-Vm 'vm-8' 'POWERED_OFF'), (New-Vm 'vm-9' 'SUSPENDED')) -Own (New-Own 'UAG5' @(New-Vm 'vm-5')) | Should -Match 'no switch lets OVF Tool replace a VM which is not powered off' -Because 'a VM suspended is not powered off'
    }
    It 'leaves a VM powered off to the rules of 0.10.0: -AllowOverwrite, the earlier attempt, the plain error' {
        Get-Hit -Hits @(New-Vm 'vm-9' 'POWERED_OFF') -Own (New-Own 'UAG5' @(New-Vm 'vm-5')) | Should -BeExactly ''
        Get-Hit -Hits @(New-Vm 'vm-9' 'POWERED_OFF') -Own (New-Own 'UAG5-old' -Given) | Should -BeExactly '' -Because 'a VM powered off serves nothing, whichever VM it is'
    }
    It 'lets the running leftover of an earlier attempt through only when the old VM of the row was found under its name' {
        Get-Hit -Hits @(New-Vm 'vm-55') -Own (New-Own 'UAG5' @(New-Vm 'vm-5')) -Earlier | Should -BeExactly ''
        $e = Get-Hit -Hits @(New-Vm 'vm-55') -Own (New-Own 'UAG5') -Earlier
        $e | Should -Match ([regex]::Escape("holds no VM named 'UAG5', the Name of this row")) -Because 'the running VM may be the appliance the row replaces'
        $e | Should -Match ([regex]::Escape('Give the replacement a name of its own (the NewName column, or name= of its INI); or, when the VM is no appliance of the workbook (the VM the earlier attempt of this row left, for one), power it off first: the resume then replaces it')) -Because 'the leftover of the earlier attempt is replaced with no switch once it is off'
        Get-Hit -Hits @(New-Vm 'vm-55' 'POWERED_OFF') -Own (New-Own 'UAG5') -Earlier | Should -BeExactly '' -Because 'powered off, the resume replaces it as the VM of the earlier attempt'
    }
}

Describe 'the vCenter lookup side by side (Invoke-UagVCenterLookup -SideBySide)' {
    BeforeAll {
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-sbs' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        $script:SVms = @{}
        $script:SCalls = [System.Collections.Generic.List[string]]::new()
        function Find-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name)
            $script:SCalls.Add($Name)
            return @($script:SVms.Keys | Sort-Object | Where-Object { [string]$script:SVms[$_].Name -eq $Name } | ForEach-Object { [pscustomobject]@{ name = [string]$script:SVms[$_].Name; vm = $_; power_state = [string]$script:SVms[$_].State } })
        }
        function Set-SVms([hashtable]$Map) { $script:SVms = $Map; $script:SCalls.Clear() }
        $script:SCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0116!' -AsPlainText -Force))
        function New-SPlan([string]$Name, [string]$VmName, [string]$OldVm = '', [int]$Line = 2) {
            $leaf = "s-$($Name.ToLowerInvariant())-$($VmName.ToLowerInvariant()).ini"
            $p = Write-Ini $leaf (Get-IniText $VmName)
            return (Get-UagDeployPlan -Row (New-Row @{ Name = $Name; Line = $Line; IniFile = $leaf; VmName = $OldVm; Fqdn = "$($Name.ToLowerInvariant())-adm.example.test" }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09')
        }
    }
    It 'looks up the old VM of every row under its workbook name before it judges a replacement' {
        Set-SVms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-6' = @{ Name = 'uag6-vm'; State = 'POWERED_ON' } }
        $look = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW'), (New-SPlan 'UAG6' 'UAG6NEW' 'uag6-vm' 3)) -Credential $script:SCred -SideBySide 6>$null
        @($look.Errors) | Should -BeNullOrEmpty; @($look.Warnings) | Should -BeNullOrEmpty
        @($script:SCalls) | Should -Be @('UAG5', 'uag6-vm', 'UAG5NEW', 'UAG6NEW')
        Set-SVms @{}
        $null = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred 6>$null
        @($script:SCalls) | Should -Be @('UAG5NEW') -Because 'Deploy and a cycle in place make no lookup of their own for it'
    }
    It 'refuses -AllowOverwrite over a running VM side by side, and keeps it for Deploy' {
        Set-SVms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $look = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred -SideBySide -AllowOverwrite 6>$null
        @($look.Errors).Count | Should -Be 1
        $look.Errors[0] | Should -Match ([regex]::Escape("a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. Side by side the cycle keeps every old appliance serving"))
        @($look.Warnings) | Should -BeNullOrEmpty
        $dep = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred -AllowOverwrite 6>$null
        @($dep.Errors) | Should -BeNullOrEmpty
        $dep.Warnings[0] | Should -Match '\(-AllowOverwrite given\)$'
    }
    It 'lets -AllowOverwrite replace a VM powered off which is no old VM, and names the switch without it' {
        Set-SVms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-9' = @{ Name = 'UAG5NEW'; State = 'POWERED_OFF' } }
        $look = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred -SideBySide -AllowOverwrite 6>$null
        @($look.Errors) | Should -BeNullOrEmpty
        $look.Warnings[0] | Should -BeExactly "[s-uag5-uag5new.ini] a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it (-AllowOverwrite given)"
        $no = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred -SideBySide 6>$null
        $no.Errors[0] | Should -Match 'would replace it\. Use a new name, or pass -AllowOverwrite\.$'
    }
    It 'refuses a replacement under the name of the old VM of another row, whatever the switches' {
        Set-SVms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-6' = @{ Name = 'UAG6'; State = 'POWERED_OFF' } }
        $look = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG6'), (New-SPlan 'UAG6' 'UAG6NEW' '' 3)) -Credential $script:SCred -SideBySide -AllowOverwrite 6>$null
        @($look.Errors).Count | Should -Be 1
        $look.Errors[0] | Should -Match ([regex]::Escape("It is the old VM of row UAG6 (vm-6, found under 'UAG6', its Name, VmName being blank), which a cycle side by side never powers off or deletes; OVF Tool would do both. This is refused with or without -AllowOverwrite."))
    }
    It 'on a resume after a failed deploy, lets the running leftover through when the old VM was found, and refuses it when not' {
        # The leftover counts only for a row whose run folder shows a launch (its child record here).
        $run = Join-Path $script:Work ('run-left-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $plan = New-SPlan 'UAG5' 'UAG5NEW'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Mode 'Cycle' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = ''; vmName = 'UAG5NEW' } }
        Set-SVms @{ 'vm-5' = @{ Name = 'UAG5'; State = 'POWERED_ON' }; 'vm-55' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:SCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($look.Errors) | Should -BeNullOrEmpty
        $look.Warnings[0] | Should -Match 'it is the VM left by the earlier attempt of this run \(the deploy step of UAG5 failed\)'
        Set-SVms @{ 'vm-55' = @{ Name = 'UAG5NEW'; State = 'POWERED_ON' } }
        $look2 = Invoke-UagVCenterLookup -Plans @((New-SPlan 'UAG5' 'UAG5NEW')) -Credential $script:SCred -SideBySide -Redeploy @{ UAG5 = '' } -RunDir $run 6>$null
        @($look2.Errors).Count | Should -Be 1
        $look2.Errors[0] | Should -Match ([regex]::Escape("holds no VM named 'UAG5', the Name of this row, VmName being blank"))
    }
}

Describe 'the rule across rows counts every enabled row (Get-UagCycleRowConflicts -OldVmRows)' {
    BeforeAll {
        function New-CRow([string]$Name, [int]$Line, [string]$VmName = '') { return (New-Row @{ Name = $Name; Line = $Line; Fqdn = "$($Name.ToLowerInvariant())-adm.example.test"; VmName = $VmName }) }
        function New-NPlan([string]$Name, [string]$VmName) { return [pscustomobject]@{ Name = $Name; VmName = $VmName } }
        # The refusal says what the workbook names, not what the VM does, and every way on.
        $script:OutsideMid = 'This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select. uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power a VM of this name off and delete it; this is refused with or without'
        $script:OutsideWays = 'The ways on: a name of its own for the replacement (the NewName column, or name= of its INI); or, when the VM of row 3 carries another name in vCenter, this name in its VmName cell; or, when row 3 describes the appliance this cycle creates, its row left not enabled until the cycle is done'
    }
    It 'refuses a replacement named like the old VM of an enabled row left out by -Only or -Environment, side by side and in place' {
        $sel = @(New-CRow 'UAG5' 2)
        $all = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $sbs = @((Get-UagCycleRowConflicts -Rows $sel -Plans @(New-NPlan 'UAG5' 'uag6') -OldVmRows $all).Errors)
        $sbs | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'uag6', which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank; names compare without regard to letter case). $($script:OutsideMid) -AllowOverwrite and -NoVCenterCheck. $($script:OutsideWays)")
        $ip = @((Get-UagCycleRowConflicts -Rows $sel -InPlace -Plans @(New-NPlan 'UAG5' 'UAG6') -OldVmRows $all).Errors)
        $ip | Should -Be @("row 2 [UAG5]: the replacement would take the VM name 'UAG6', which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank). $($script:OutsideMid) -AllowOverwrite and -RenameOld. $($script:OutsideWays)")
    }
    It 'reads the old VM of a row outside the selection from its VmName column, and names a selected row once' {
        $sel = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3))
        $all = @((New-CRow 'UAG5' 2), (New-CRow 'UAG6' 3), (New-CRow 'UAG7' 4 'uag7-vm'))
        @((Get-UagCycleRowConflicts -Rows $sel -Plans @((New-NPlan 'UAG5' 'UAG7'), (New-NPlan 'UAG6' 'UAG6NEW')) -OldVmRows $all).Errors) | Should -BeNullOrEmpty -Because 'the old VM of UAG7 is uag7-vm'
        $e = @((Get-UagCycleRowConflicts -Rows $sel -Plans @((New-NPlan 'UAG5' 'uag7-vm'), (New-NPlan 'UAG6' 'UAG5')) -OldVmRows $all).Errors)
        @($e).Count | Should -Be 2
        $e[0] | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'uag7-vm', which the workbook names as the VM of row 4 [UAG7] ('uag7-vm' in its VmName column). This row is enabled and not selected in this run"))
        $e[1] | Should -Match ([regex]::Escape("row 3 [UAG6]: the replacement would take the VM name 'UAG5', the name of the old VM of row 2 [UAG5] ('UAG5' in its Name, VmName being blank), which keeps serving until the cut-over of UAG5."))
    }
}

Describe 'the texts and the doubts of the folder check' {
    BeforeAll {
        function Resolve-RFolder([string]$Path) { return (Resolve-UagVcVmFolderPath -VcHost 'vcenter.example.test' -Port 443 -Token 't' -Datacenter 'DC Two' -FolderPath $Path -Cache @{}) }
        function New-RPlan([string]$Folder, [object[]]$Overrides = @(), [string]$Leaf = 'r.ini') {
            $p = Write-Ini $Leaf (Get-IniText 'UAG3DEPLOY' -Folder $Folder)
            $row = New-Row @{ Name = 'UAG3'; IniFile = $Leaf; Overrides = @($Overrides) }
            return (Get-UagDeployPlan -Row $row -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09' -PrepareContext @{ Interactive = $false; DeployDir = $script:Pkg; NoPlacementDiscovery = $true })
        }
    }
    It 'a path of slashes alone names the top of the datacenter, and the warning says to leave the key out' {
        Set-Vc
        foreach ($f in '/', '//') {
            $c = Get-UagPlanFolderCheck -Plan (New-RPlan $f) -VcHost 'vcenter.example.test' -Port 443 -Token 't'
            $c.Error | Should -BeExactly ''; $c.Line | Should -BeExactly ''
            $c.Warning | Should -BeExactly "[r.ini] [General] folder '$f': the path names no folder, only the top level of datacenter 'DC Two' of vCenter vcenter.example.test, and how OVF Tool reads it is not known. Leave [General] folder out to deploy at the top level of the datacenter"
        }
    }
    It 'a folder whose name holds a slash beside the walk turns an absent path into a doubt, at any level' {
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v13'; name = 'Prod/UAG' }); 'group-v11' = @() })
        $r = Resolve-RFolder 'Prod/UAG'
        $r.State | Should -Be 'unknown'
        $r.Note | Should -BeExactly "the VM folder 'Prod/UAG' at the top level of datacenter 'DC Two' holds a '/' in its name and reads as the path, and how OVF Tool reads such a name is not known"
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v10'; name = 'Lab' }); 'group-v10' = @(@{ folder = 'group-v14'; name = 'Prod' }, @{ folder = 'group-v15'; name = 'Prod/UAG' }); 'group-v14' = @() })
        (Resolve-RFolder 'Lab/Prod/UAG/Old').Note | Should -BeExactly "the VM folder 'Prod/UAG' inside 'Lab' in datacenter 'DC Two' holds a '/' in its name and reads as the rest of the path, and how OVF Tool reads such a name is not known"
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v13'; name = 'Prod/UAG' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) })
        $f = Resolve-RFolder 'Prod/UAG'
        $f.State | Should -Be 'found' -Because 'the path exists as written; OVF Tool finds a folder either way'
        $f.FolderId | Should -Be 'group-v21'
        Set-Vc -Tree ([ordered]@{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v13'; name = 'Lab/UAG' }); 'group-v11' = @() })
        (Resolve-RFolder 'Prod/UAG').State | Should -Be 'absent' -Because 'a folder with a slash which reads as no part of the path changes nothing'
    }
    It 'a workbook column holding the value of the INI names both places in the way out' {
        Set-Vc
        $cell = [pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Prod/Nope' }
        $plan = New-RPlan 'Prod/Nope' @($cell) 'r6.ini'
        @($plan.Prepared.Fills | Where-Object { $_.Key -eq 'folder' }).Count | Should -Be 0 -Because 'a cell equal to the INI sets nothing'
        (Get-UagPlanFolderCheck -Plan $plan -VcHost 'vcenter.example.test' -Port 443 -Token 't').Error |
            Should -BeExactly "[r6.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment. Create the folder in vCenter first, or correct [General] folder in both places naming it: the INI and the cell of the workbook column [General] folder of this row"
        $other = New-RPlan 'Prod/UAG' @([pscustomobject]@{ Header = '[General] folder'; Section = 'General'; Key = 'folder'; Value = 'Prod/Nope' }) 'r6b.ini'
        (Get-UagPlanFolderCheck -Plan $other -VcHost 'vcenter.example.test' -Port 443 -Token 't').Error | Should -Match 'or correct the cell of the workbook column \[General\] folder of this row$' -Because 'the column replaces the value of the INI'
    }
    It 'in place, a resumed row whose old VM is off already is told so, and how the appliance comes back' {
        Set-Vc
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok-0116' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        $script:R7State = 'POWERED_OFF'
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($Name -eq 'UAG5') { return @([pscustomobject]@{ name = 'UAG5'; vm = 'vm-5'; power_state = $script:R7State }) }; return @() }
        $p = Write-Ini 'r7.ini' (Get-IniText 'UAG5NEW' -Folder 'Prod/Nope' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50')
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'r7.ini' }) -IniPath $p -DeployDir $script:Pkg -PackageRelease '26.09'
        $cred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw0116!' -AsPlainText -Force))
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $cred -InPlace -OldVmDone @('UAG5') 6>$null
        @($look.Errors) | Should -Be @("[r7.ini] [General] folder 'Prod/Nope' is not in vCenter vcenter.example.test: datacenter 'DC Two' holds no VM folder 'Nope' inside 'Prod' which the vCenter account of this run can see, so OVF Tool would stop at the deployment, and the old appliance is out of service already (VM 'UAG5', vm-5, is POWERED_OFF). Create the folder in vCenter first, or correct [General] folder of the INI. Until then the old appliance stays off: -Resume deploys its replacement once the folder is right, or power the old VM on again in vCenter by hand")
        $script:R7State = 'POWERED_ON'
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $cred -InPlace -OldVmDone @('UAG5') 6>$null
        $look2.Errors[0] | Should -Match ([regex]::Escape('so OVF Tool would stop at the deployment, in place after the old appliance is shut down. Create the folder in vCenter first, or correct [General] folder of the INI')) -Because 'an old VM still running is shut down by this run first'
        $c = Get-UagPlanFolderCheck -Plan (New-RPlan 'Prod/UAG' @() 'r7b.ini') -VcHost 'vcenter.example.test' -Port 443 -Token 't' -InPlace -OldVmOff "VM 'UAG5', vm-5, is POWERED_OFF"
        $c.Line | Should -Match '^VM folder:' -Because 'a folder found says nothing of the old VM'
        Set-Vc -FailList
        (Get-UagPlanFolderCheck -Plan (New-RPlan 'Prod/UAG' @() 'r7c.ini') -VcHost 'vcenter.example.test' -Port 443 -Token 't' -InPlace -OldVmOff "VM 'UAG5', vm-5, is POWERED_OFF").Warning |
            Should -Match ([regex]::Escape("The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder, and the old appliance is out of service already (VM 'UAG5', vm-5, is POWERED_OFF)") + '$')
    }
}

Describe 'the refusals, what still passes, the help and the notes' {
    BeforeAll {
        $script:RPkg = New-E2EPackage 'pkg-r12'
        $script:RIni = Join-Path $script:Work 'rini'
        $null = New-Item -ItemType Directory -Path $script:RIni -Force
        [IO.File]::WriteAllText((Join-Path $script:RIni 'repl5.ini'), (Get-IniText 'UAG5NEW'))
        [IO.File]::WriteAllText((Join-Path $script:RIni 'sbs6.ini'), (Get-IniText 'UAG6NEW' -Ip0 '192.0.2.61' -Ip1 '198.51.100.61'))
        [IO.File]::WriteAllText((Join-Path $script:RIni 'ip5.ini'), (Get-IniText 'UAG5NEW' -Ip0 '192.0.2.50' -Ip1 '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $script:RIni 'ip6.ini'), (Get-IniText 'UAG6NEW' -Ip0 '192.0.2.60' -Ip1 '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:RIni 'dep.ini'), (Get-IniText 'UAG3DEPLOY'))
        $script:ROut = Join-Path $script:Work 'out-r12'
        function Write-RCsv([string]$Leaf, [string]$Rows) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName`n$Rows"); return $p }
        function Invoke-RRun([string]$Rows, [string]$More = '', [string]$Extra = '', [string]$Mode = 'Cycle', [string]$Leaf = 'r.csv') {
            $csv = Write-RCsv $Leaf $Rows
            $a = "-Mode $Mode -Workbook '$csv' -IniFolder '$($script:RIni)' -UagDeployScript '$($script:RPkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:ROut)' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1 $More"
            return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:RPkg $Extra) -Arguments $a -WorkingDirectory $script:Work)
        }
        $script:RunningCore = 'Side by side the cycle keeps every old appliance serving, and the script knows them only by the names the workbook gives them (VmName, else Name), so no switch lets OVF Tool replace a VM which is not powered off: this one may be one of them'
    }
    It 'the serving VM named otherwise in vCenter than in the workbook, taken as the new name with -AllowOverwrite, stops the dry run' {
        $r = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,uag5-orig,`n" -More '-AllowOverwrite' -Extra "`$global:VmNames['vm-5'] = 'uag5-orig'" -Leaf 'r1.csv'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("[repl5.ini] a VM named 'uag5-orig' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. $($script:RunningCore) (vCenter vcenter.example.test holds no VM named 'UAG5', the Name of this row, VmName being blank, so the script cannot tell a running VM from the appliance this row replaces"))
        $flat | Should -Match '1 pre-deployment error\(s\)\. Nothing was deployed\.'
        $flat | Should -Not -Match '\(-AllowOverwrite given\)'
        Test-Path (Join-Path $script:ROut 'runs') | Should -BeFalse
    }
    It 'the rename by hand not done yet (VmName names a VM vCenter does not hold) stops the dry run, with -AllowOverwrite and without' {
        foreach ($more in '-AllowOverwrite', '') {
            $r = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,UAG5-old`n" -More $more -Leaf 'r2.csv'
            $r.ExitCode | Should -Be 1 -Because $r.Output
            Flat $r.Lines | Should -Match ([regex]::Escape("holds no VM named 'UAG5-old', the VmName column of this row, so the script cannot tell a running VM from the appliance this row replaces: put the name vCenter gives the old VM in the VmName column, after renaming the old VM there first when it carries the name of the replacement)"))
        }
    }
    It 'the old VM of another row named otherwise in vCenter, taken as the new name with -AllowOverwrite, stops the dry run' {
        $r = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,uag6-orig,`nuag6-adm.example.test,UAG6,Prod,9443,sbs6.ini,Y,,`n" -More '-AllowOverwrite' -Extra "`$global:VmNames['vm-6'] = 'uag6-orig'" -Leaf 'r3.csv'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        Flat $r.Lines | Should -Match ([regex]::Escape("[repl5.ini] a VM named 'uag6-orig' exists in vCenter vcenter.example.test (power state POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. $($script:RunningCore). Give the replacement a name of its own"))
    }
    It 'a VM powered off under the new name passes with -AllowOverwrite side by side, and so does a replacement under the original name after the rename by hand' {
        $off = "`$global:VmNames['vm-9'] = 'UAG5NEW'; `$global:Power['vm-9'] = 'POWERED_OFF'"
        $r = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,,`n" -More '-AllowOverwrite' -Extra $off -Leaf 'r4.csv'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape("UAG5 [warn] a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it (-AllowOverwrite given)")) -Because 'the warning stands under its row'
        $flat | Should -Match 'DRY RUN: nothing was created'
        $r2 = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,,`n" -Extra $off -Leaf 'r4b.csv'
        $r2.ExitCode | Should -Be 1
        Flat $r2.Lines | Should -Match 'would replace it\. Use a new name, or pass -AllowOverwrite\.'
        $r3 = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,UAG5-old`n" -More '-AllowOverwrite' -Extra "`$global:VmNames['vm-5'] = 'UAG5-old'" -Leaf 'r4c.csv'
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        Flat $r3.Lines | Should -Match 'UAG5 UAG5 yes'
    }
    It 'under -NoVCenterCheck the notes say the workbook is the one guard left' {
        $r = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,,`n" -More '-NoVCenterCheck -AllowOverwrite' -Leaf 'r5.csv'
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        $flat | Should -Match ([regex]::Escape('[note] -AllowOverwrite: without the vCenter lookup every same-named VM is replaced anyway; a cycle still refuses a replacement under a name the workbook gives a VM of any row: its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), with the switch or without it.'))
        $flat | Should -Match ([regex]::Escape('[note] -NoVCenterCheck: same-named VMs are not looked up, no VM folder is checked and check 1 is not run; uagdeploy replaces a same-named VM without a question. The one guard of the appliances in service left is the workbook: a replacement under a name the workbook gives a VM is refused, for every row with a Name, enabled or not. A row gives a VM its VmName, else its Name, and the name of its deployment (a filled NewName, else name= of its INI), so these names must be the names vCenter holds.'))
        $d = Invoke-RRun -Rows "uag1-adm.example.test,UAG3,Prod,9443,dep.ini,Y,,`n" -More '-NoVCenterCheck -AllowOverwrite' -Mode 'Deploy' -Leaf 'r5d.csv'
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $fd = Flat $d.Lines
        $fd | Should -Match ([regex]::Escape('[note] -AllowOverwrite: without the vCenter lookup every same-named VM is replaced anyway.'))
        $fd | Should -Match ([regex]::Escape('[note] -NoVCenterCheck: same-named VMs are not looked up, no VM folder is checked and check 1 is not run; uagdeploy replaces a same-named VM without a question.'))
        $fd | Should -Not -Match 'The one guard of the appliances in service'
    }
    It '-Only and -Environment do not switch the rule across rows off' {
        $ip = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,ip5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,ip6.ini,Y,UAG6NEW,`n" -More '-InPlace -AllowOverwrite -Only UAG5' -Leaf 'r6.csv'
        $ip.ExitCode | Should -Be 1 -Because $ip.Output
        Flat $ip.Lines | Should -Match ([regex]::Escape("row 2 [UAG5]: the replacement would take the VM name 'UAG6', which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank). This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select."))
        Flat $ip.Lines | Should -Match '1 validation error\(s\)\. Nothing was done\.'
        $nv = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Prod,9443,sbs6.ini,Y,UAG6NEW,`n" -More '-NoVCenterCheck -Only UAG5' -Leaf 'r6b.csv'
        $nv.ExitCode | Should -Be 1 -Because $nv.Output
        Flat $nv.Lines | Should -Match ([regex]::Escape('this is refused with or without -AllowOverwrite and -NoVCenterCheck. The ways on:'))
        $env = Invoke-RRun -Rows "uag5-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG6,`nuag6-adm.example.test,UAG6,Lab,9443,sbs6.ini,Y,UAG6NEW,`n" -More '-AllowOverwrite -Environment Prod' -Leaf 'r6c.csv'
        $env.ExitCode | Should -Be 1 -Because $env.Output
        Flat $env.Lines | Should -Match ([regex]::Escape("which the workbook names as the VM of row 3 [UAG6] ('UAG6' in its Name, VmName being blank). This row is enabled and not selected in this run"))
        Test-Path (Join-Path $script:ROut 'runs') | Should -BeFalse
    }
    It 'the help says what -AllowOverwrite does in a cycle and names the folder check among the stops of a Deploy' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $f = Flat $h.Lines
        $f | Should -Match ([regex]::Escape('-AllowOverwrite Deploy and Cycle: replace a VM of the same name in the VM folder the new VM goes to (warning instead of error; since 0.11.7 a VM of the name in another folder needs no switch: OVF Tool leaves it alone, read from the stock script and the OVF Tool options, not yet proven in the lab). Read section 9.2 of the guide first: a new name is the rule, since OVF Tool powers the VM off and deletes it. A cycle never replaces the old VM of another row with it, and the vCenter lookup of a cycle lets it replace only a VM which is powered off: side by side never the old VM of the row; in place also the old VM of the row itself (a replacement under its name) and the VM an earlier attempt of the row left. In place the guard before each launch applies the same rule, and the shutdown step asks it first, so no appliance is shut down for a launch the guard would stop. Not with -RenameOld.'))
        $f | Should -Match ([regex]::Escape('a VM of the same name in the VM folder the new VM goes to (-AllowOverwrite; since 0.11.7 a VM of the name in another folder is left alone and named in a note, read from the stock script and the OVF Tool options and not yet proven in the lab; a vCenter 6.5 to 6.7 or any doubt about the folder judges the name in the whole vCenter, as before), a VM folder the INI or a workbook column names which the datacenter of the target does not hold (since 0.11.6), an address answering (-AllowAddressInUse).'))
    }
}

Describe 'the refusal of the name of the old VM holds on a resume too' {
    # A resume of a run folder holding such a row is refused the same way; every run above is a
    # fresh one. Here a cycle side by side stops at its export (the old appliance answers
    # a redirect), the workbook then gives its replacement the name of the VM it replaces, and the
    # resume is asked for: the same text, before any vCenter call, and nothing is done.
    BeforeAll {
        $script:RPkg = New-E2EPackage 'pkg-g1r'
        $script:RIni = Join-Path $script:Work 'rini'
        $null = New-Item -ItemType Directory -Path $script:RIni -Force
        [IO.File]::WriteAllText((Join-Path $script:RIni 'repl5.ini'), (Get-IniText 'UAG5NEW'))
        $script:ROut = Join-Path $script:Work 'out-g1r'
        $script:RCsv = Join-Path $script:Work 'g1-resume.csv'
        $script:RHead = "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,VmName`n"
        $script:RPasswords = "-Credential `$global:Cred -VCenterCredential `$vc -RootPassword `$root -AdminPassword `$admin"
    }
    It 'a cycle stopped at its export, its row then named like the VM it replaces: the resume stops with the refusal, as a dry run and as an apply, with -AllowOverwrite too' {
        [IO.File]::WriteAllText($script:RCsv, $script:RHead + "uag2-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,,`n")
        $first = "-Mode Cycle -Workbook '$($script:RCsv)' -IniFolder '$($script:RIni)' -UagDeployScript '$($script:RPkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:ROut)' -ThrottleLimit 1 $($script:RPasswords) -Apply -Force"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:RPkg) -Arguments $first -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 1 -Because $r1.Output
        (Flat $r1.Lines) | Should -Not -Match 'the replacement would take the VM name' -Because 'the run starts with a replacement under a name of its own (UAG5NEW, the name of its INI)'
        $run = (Get-ChildItem (Join-Path $script:ROut 'runs') -Directory)[0].FullName
        $statePath = Join-Path $run 'state' 'UAG5.json'
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).steps.export.result | Should -Be 'failed' -Because 'the old appliance answers a redirect: the run stops at its export'
        $before = Get-Content -LiteralPath $statePath -Raw
        # The workbook of the run before its resume: NewName takes the name of the old VM.
        [IO.File]::WriteAllText($script:RCsv, $script:RHead + "uag2-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,UAG5,`n")
        $text = "row 2 [UAG5]: the replacement would take the VM name 'UAG5', the name of the VM it replaces (the Name of the row; VmName is blank). Side by side the old appliance keeps serving until its cut-over, and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the serving appliance off and delete it. This is refused with or without -AllowOverwrite and -NoVCenterCheck."
        foreach ($more in '', ' -Apply -Force', ' -AllowOverwrite', ' -AllowOverwrite -Apply -Force') {
            $calls = Join-Path $script:Work 'calls-g1r.txt'
            if (Test-Path -LiteralPath $calls) { Remove-Item -LiteralPath $calls -Force }
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:RPkg) -Arguments "-Resume '$run' $($script:RPasswords)$more; `$global:Calls | Out-File '$calls'" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 1 -Because "the resume with '$more': $($r.Output)"
            $flat = Flat $r.Lines
            $flat | Should -Match 'Resuming run ' -Because "the resume with '$more'"
            $flat | Should -Match ([regex]::Escape($text)) -Because "the resume with '$more'"
            $flat | Should -Match '1 validation error\(s\)\. Nothing was done\.'
            $flat | Should -Not -Match 'DRY RUN: nothing was created'
            @(Get-Content -LiteralPath $calls | Where-Object { $_ -match '^POST https://vcenter[^ ]*/api/session' }).Count | Should -Be 0 -Because 'the workbook is refused before any vCenter call, as on a fresh run'
            @(Get-Content -LiteralPath $calls | Where-Object { $_ -match 'uag2-adm' }).Count | Should -Be 0 -Because 'nothing is sent to the old appliance'
        }
        (Get-Content -LiteralPath $statePath -Raw) | Should -Be $before -Because 'a refused resume changes no record of the row'
        # The workbook put back: the resume goes on, to the export it stopped at.
        [IO.File]::WriteAllText($script:RCsv, $script:RHead + "uag2-adm.example.test,UAG5,Prod,9443,repl5.ini,Y,,`n")
        $ok = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $script:RPkg) -Arguments "-Resume '$run' $($script:RPasswords)" -WorkingDirectory $script:Work
        $ok.ExitCode | Should -Be 0 -Because $ok.Output
        (Flat $ok.Lines) | Should -Not -Match 'the replacement would take the VM name'
        (Flat $ok.Lines) | Should -Match 'DRY RUN: nothing was created'
    }
}
