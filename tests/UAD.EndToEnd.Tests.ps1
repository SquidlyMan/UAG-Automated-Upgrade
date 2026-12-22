# UAG-Automated-Deploy.ps1 end to end: Export, resume, Verify, Import (dry
# run, apply, cross-appliance, rollback, side objects), results, exit codes.
# Stubs for every web cmdlet; the stub keeps a store per appliance so a PUT is
# read back, and one vCenter with a state (the name and the power state of
# each VM id, the inventory lists, the Web Services endpoint of the rename,
# both API generations). Since 0.10.0 some runs have a console:
# Invoke-ScriptOnConsole (tests/Helpers) answers the questions of
# the script from a queue. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-e2e-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Agg1 = Get-FixtureText 'json/settings-uag3-full.json'
    $script:Sys1 = Get-FixtureText 'xml/system-uag3.json'
    $script:Sp1 = Get-FixtureText 'xml/sp-metadata-list.json'
    $script:Stats1 = Get-FixtureText 'xml/stats-running.xml'
    $script:Chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem'))
    $script:Stats4 = Get-FixtureText 'xml/stats-running-four.xml'
    $script:Radius = Get-FixtureText 'json/authmethod-radius.json'
    # Two more appliances, derived from the full aggregate (the lifted INI
    # builder reads every list of a real aggregate): UAG5 with its own
    # identity, UAG6 quiesced with admin SAML on.
    $a5 = $script:Agg1 | ConvertFrom-Json -Depth 100
    $a5.systemSettings.uagName = 'UAG5'; $a5.generalSettings.ip0 = '192.0.2.50'; $a5.generalSettings.ip1 = '198.51.100.50'
    $script:Agg5 = $a5 | ConvertTo-Json -Depth 100
    $a6 = $script:Agg1 | ConvertFrom-Json -Depth 100
    $a6.systemSettings.uagName = 'UAG6'; $a6.generalSettings.ip0 = '192.0.2.60'; $a6.generalSettings.ip1 = '198.51.100.60'
    $a6.systemSettings.quiesceMode = $true; $a6.adminSAMLSettings.enable = $true; $a6.adminSAMLSettings.entityId = 'https://idp.example.test/SAAS/API/1.0/GET/metadata/idp.xml'
    $script:Agg6 = $a6 | ConvertTo-Json -Depth 100
    # The second replacement slot (0.9.0): the new appliance taking UAG6's addresses in place (uag6new, 192.0.2.60 and
    # 198.51.100.60, its own system store), so a block of two successes is provable on the windows path.
    $a6n = $script:Agg1 | ConvertFrom-Json -Depth 100
    $a6n.generalSettings.ip0 = '192.0.2.60'; $a6n.generalSettings.ip1 = '198.51.100.60'
    $script:Agg6New = $a6n | ConvertTo-Json -Depth 100
    $script:Prelude = @'
function global:New-StubResponse([int]$Code, [string]$Ct, [string]$Body) { [pscustomobject]@{ StatusCode = $Code; Headers = @{ 'Content-Type' = @($Ct) }; Content = $Body } }
function global:New-StubHttpError([int]$Code, [string]$Location) {
    $msg = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$Code)
    if ($Location) { $msg.Headers.Location = [uri]$Location }
    throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Code", $msg)
}
$global:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
$global:Live = @{}
$global:FakePkg = ''
$global:Store = @{ uag1 = $global:Live['uag1']; sys1 = $global:Live['sys1']; am1 = $global:Live['radius']; uag5 = $global:Live['agg5']; uag6 = $global:Live['agg6']; sys5 = $global:Live['sys1']; sys6 = $global:Live['sys1']; uag6new = $global:Live['agg6new']; sys6new = $global:Live['sys1'] }
$global:Calls = [System.Collections.Generic.List[string]]::new()
# The certificate flag of every request: "<method> <uri> skip=True|False" (0.10.0: the vCenter calls skip by default, the appliance calls do not).
$global:Tls = [System.Collections.Generic.List[string]]::new()
# ---- The stub vCenter (vcenter.example.test) ----------------------------------------------------
# The name and the power state each VM id holds: the appliances being replaced (vm-5, vm-6) and one
# VM in the way (vm-1). The Web Services rename changes the name of an id. A replacement exists once
# the stand-in package has "deployed" it (its log-<name>.txt in the package folder), under the id of
# NewVmIds; under an old VM's own name only after the old VM gave the name up.
$global:VmNames = @{ 'vm-5' = 'UAG5'; 'vm-6' = 'UAG6'; 'vm-1' = 'EXISTING' }
$global:Power = @{ 'vm-5' = 'POWERED_ON'; 'vm-6' = 'POWERED_ON'; 'vm-1' = 'POWERED_ON' }
$global:NewVmIds = @{ UAG3DEPLOY = 'vm-77'; UAG5NEW = 'vm-55'; UAG6NEW = 'vm-66'; UAG5 = 'vm-50'; UAG6 = 'vm-60' }
# Where every VM lives: datacenter-2 (DC Two), cluster domain-c8 (Cluster B, DRS off), host-12 (esx2).
$global:VcPlace = @{ Datacenter = 'datacenter-2'; Cluster = 'domain-c8'; Host = 'host-12' }
# The VM folders (0.11.3): group-v3 is the VM folder at the top of every datacenter. VcFolders maps a
# folder id to the folders directly inside it (folder, name); VcVmFolder is the folder every VM sits
# in. By default the datacenter holds no folder of its own and the VMs sit at its top.
$global:VcFolders = @{}
$global:VcVmFolder = 'group-v3'
# 0.11.7: the folder of one VM id, when it is not VcVmFolder. A VM is
# listed for the folder it sits in (the reading "directly in" of 'folders=').
$global:VmFolderOf = @{}
function global:Get-StubVmFolder([string]$Id) { if ($global:VmFolderOf.ContainsKey($Id)) { return [string]$global:VmFolderOf[$Id] } return [string]$global:VcVmFolder }
# The API generation: 'api' is vSphere 7 and 8. 'rest' is vSphere 6.5 to 6.7: every /api path answers
# 404 and the same vCenter sits behind /rest with the filter. prefix, the value wrapper, /power/stop
# and /power/start, the VM detail as lists of key and value (shapes not yet proven, as in the script).
$global:VcGen = 'api'
# An HTTP status code the guest shutdown answers (0: accepted; 400: no VMware Tools; 404: a 6.x vCenter without the call).
$global:RefuseGuest = 0
# VMs appearing right after a guest shutdown (id -> name): a VM taking a name between the pre-flight and the launch.
$global:AppearAfterShutdown = @{}
# The password the vCenter accepts (HTTP Basic at the session endpoint, and the Login of the Web Services API): any other
# is refused (HTTP 401, or the login fault). The Web Services operations the endpoint saw.
$global:VcPassword = 'VcPw1234!'
$global:Soap = [System.Collections.Generic.List[string]]::new()
# A replacement left half made by a failed deploy: $global:Power holds its state when set (a VM never powered on); a name
# in $global:HalfMade is powered off until the stand-in package deploys it again in this process (its log is rewritten).
$global:HalfMade = @()
$global:StubStarted = [datetime]::UtcNow
# 0.11.7: the names whose replacement appears beside a VM holding the name already (two VMs of one name in
# two folders), and the VMs gone once the stand-in package has deployed a named VM (id -> the name deployed):
# a VM kept outside the folder of a new VM, removed while its child ran.
$global:Coexist = @()
$global:GoneOnDeploy = @{}
function global:Test-StubGone([string]$Id) { if (-not $global:GoneOnDeploy.ContainsKey($Id) -or -not $global:FakePkg) { return $false }; return (Test-Path (Join-Path $global:FakePkg "log-$($global:GoneOnDeploy[$Id]).txt")) }
function global:Get-StubVms([string]$Name) {
    $hits = @()
    foreach ($id in @($global:VmNames.Keys | Sort-Object)) { if ($global:VmNames[$id] -ceq $Name -and -not (Test-StubGone $id)) { $hits += [pscustomobject]@{ name = $Name; vm = $id; power_state = [string]$global:Power[$id] } } }
    $log = if ($global:FakePkg) { Join-Path $global:FakePkg "log-$Name.txt" } else { '' }
    if (($hits.Count -eq 0 -or $global:Coexist -contains $Name) -and $global:NewVmIds.ContainsKey($Name) -and $log -and (Test-Path $log) -and @($hits | Where-Object { $_.vm -eq $global:NewVmIds[$Name] }).Count -eq 0) {
        $nid = $global:NewVmIds[$Name]
        $state = if ($global:Power.ContainsKey($nid)) { [string]$global:Power[$nid] } else { 'POWERED_ON' }
        if ($global:HalfMade -contains $Name) { $state = if ((Get-Item $log).LastWriteTimeUtc -gt $global:StubStarted) { 'POWERED_ON' } else { 'POWERED_OFF' } }
        $hits += [pscustomobject]@{ name = $Name; vm = $nid; power_state = $state }
    }
    return @($hits)
}
function global:Get-StubVmDetail([string]$Id, [bool]$AsList) {
    # The VM detail: one disk on "Datastore <n>", NIC 1 on a standard port group (its name in the backing), NIC 2
    # on a distributed one (the id only: the name comes from the network list). The 7 and 8 API returns disks and
    # NICs as a map keyed by id (here NIC 2 first, as a map has no order), the 6.x API as a list of key and value.
    if (Test-StubGone $Id) { return $null }
    $name = $global:VmNames[$Id]; $state = [string]$global:Power[$Id]
    if (-not $name) { foreach ($k in @($global:NewVmIds.Keys)) { if ($global:NewVmIds[$k] -eq $Id -and @(Get-StubVms $k | Where-Object { $_.vm -eq $Id }).Count -gt 0) { $name = $k; $state = 'POWERED_ON' } } }
    if (-not $name) { return $null }
    $disks = [ordered]@{ '2000' = [ordered]@{ label = 'Hard disk 1'; backing = [ordered]@{ type = 'VMDK_FILE'; vmdk_file = "[Datastore $($Id.Substring(3))] UAG/UAG.vmdk" } } }
    $nics = [ordered]@{ '4001' = [ordered]@{ label = 'Network adapter 2'; backing = [ordered]@{ type = 'DISTRIBUTED_PORTGROUP'; network = 'dvportgroup-9' } }
                        '4000' = [ordered]@{ label = 'Network adapter 1'; backing = [ordered]@{ type = 'STANDARD_PORTGROUP'; network = 'network-1'; network_name = 'DMZ-Internet' } } }
    if ($AsList) {
        $disks = @($disks.Keys | ForEach-Object { [ordered]@{ key = $_; value = $disks[$_] } })
        $nics = @($nics.Keys | Sort-Object | ForEach-Object { [ordered]@{ key = $_; value = $nics[$_] } })
    }
    return ([ordered]@{ name = $name; power_state = $state; disks = $disks; nics = $nics } | ConvertTo-Json -Depth 8 -Compress)
}
function global:Invoke-StubVCenterApi([string]$u, [string]$Method, $Headers, [bool]$AsList) {
    # The vSphere Automation API in its 7 and 8 form; the 6.x form is translated into it (Invoke-StubVCenter).
    switch -Regex ($u) {
        '/api/session$' {
            if ($Method -eq 'DELETE') { return New-StubResponse 200 'text/plain' '' }
            $pw = ''
            try { $pw = ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([string]$Headers['Authorization'] -replace '^Basic ', ''))) -split ':', 2)[1] } catch { $pw = '' }
            if ($pw -cne $global:VcPassword) { New-StubHttpError 401 '' }
            return New-StubResponse 201 'application/json' '"tok-123"'
        }
        '/api/vcenter/vm\?names=([^&]+)(?:&(datacenters|clusters|hosts|folders)=([^&]+))?$' {
            $m = $Matches
            $hits = @(Get-StubVms ([uri]::UnescapeDataString($m[1])))
            if ($m[2] -eq 'folders') { $hits = @($hits | Where-Object { (Get-StubVmFolder ([string]$_.vm)) -eq $m[3] }) }
            elseif ($m[2]) { $want = @{ datacenters = $global:VcPlace.Datacenter; clusters = $global:VcPlace.Cluster; hosts = $global:VcPlace.Host }[$m[2]]; if ($m[3] -ne $want) { $hits = @() } }
            return New-StubResponse 200 'application/json' (ConvertTo-Json -InputObject @($hits) -Compress)
        }
        '/api/vcenter/datacenter/(datacenter-\d+)$' { return New-StubResponse 200 'application/json' '{"name":"DC","datastore_folder":"group-s5","host_folder":"group-h4","network_folder":"group-n6","vm_folder":"group-v3"}' }
        '/api/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=([^&]+)$' {
            $kids = @(if ($global:VcFolders.ContainsKey($Matches[1])) { $global:VcFolders[$Matches[1]] | ForEach-Object { [ordered]@{ folder = $_.folder; name = $_.name; type = 'VIRTUAL_MACHINE' } } })
            return New-StubResponse 200 'application/json' (ConvertTo-Json -InputObject @($kids) -Compress)
        }
        '/api/vcenter/vm/(vm-\d+)/power$' {
            $id = $Matches[1]
            $state = if ($global:Power.ContainsKey($id)) { [string]$global:Power[$id] } elseif ($global:NewVmIds.Values -contains $id) { 'POWERED_ON' } else { '' }
            if (-not $state) { New-StubHttpError 404 '' }
            return New-StubResponse 200 'application/json' ('{"state":"' + $state + '"}')
        }
        '/api/vcenter/vm/(vm-\d+)/guest/power\?action=shutdown$' {
            $id = $Matches[1]
            if ($global:RefuseGuest) { New-StubHttpError $global:RefuseGuest '' }
            $global:Power[$id] = 'POWERED_OFF'
            foreach ($k in @($global:AppearAfterShutdown.Keys)) { $global:VmNames[$k] = $global:AppearAfterShutdown[$k]; $global:Power[$k] = 'POWERED_ON' }
            return New-StubResponse 204 'text/plain' ''
        }
        '/api/vcenter/vm/(vm-\d+)/power\?action=(stop|start)$' { $global:Power[$Matches[1]] = $(if ($Matches[2] -eq 'stop') { 'POWERED_OFF' } else { 'POWERED_ON' }); return New-StubResponse 204 'text/plain' '' }
        '/api/vcenter/vm/(vm-\d+)$' {
            $d = Get-StubVmDetail $Matches[1] $AsList
            if (-not $d) { New-StubHttpError 404 '' }
            return New-StubResponse 200 'application/json' $d
        }
        '/api/vcenter/datacenter(\?.*)?$' { return New-StubResponse 200 'application/json' '[{"datacenter":"datacenter-1","name":"DC One"},{"datacenter":"datacenter-2","name":"DC Two"}]' }
        '/api/vcenter/cluster(\?.*)?$' { return New-StubResponse 200 'application/json' '[{"cluster":"domain-c7","name":"Cluster A","drs_enabled":true,"ha_enabled":true},{"cluster":"domain-c8","name":"Cluster B","drs_enabled":false,"ha_enabled":true}]' }
        '/api/vcenter/host(\?.*)?$' { return New-StubResponse 200 'application/json' '[{"host":"host-11","name":"esx1.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"},{"host":"host-12","name":"esx2.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"}]' }
        '/api/vcenter/network(\?.*)?$' { return New-StubResponse 200 'application/json' '[{"network":"network-1","name":"DMZ-Internet","type":"STANDARD_PORTGROUP"},{"network":"dvportgroup-9","name":"DMZ-Mgmt","type":"DISTRIBUTED_PORTGROUP"}]' }
        '/api/vcenter/datastore(\?.*)?$' { return New-StubResponse 200 'application/json' '[{"datastore":"datastore-1","name":"Datastore 5","type":"VMFS","free_space":107374182400,"capacity":214748364800}]' }
        default { throw "STUB: unexpected $Method $u" }
    }
}
function global:Invoke-StubSoap([string]$u, $Headers, [string]$BodyText) {
    # POST /sdk, the vSphere Web Services API (the rename): a fault answers HTTP 500 with its text in faultstring.
    $op = [regex]::Match($BodyText, '<soapenv:Body><([A-Za-z_]+)').Groups[1].Value
    $global:Soap.Add("$op cookie=$([bool]$Headers['Cookie']) action=$($Headers['SOAPAction'])")
    $hdr = @{ 'Content-Type' = @('text/xml; charset=utf-8') }
    $code = 200
    switch ($op) {
        'RetrieveServiceContent' { $x = '<RetrieveServiceContentResponse><returnval><sessionManager type="SessionManager">SessionManager</sessionManager></returnval></RetrieveServiceContentResponse>' }
        'Login' {
            if ($BodyText -notmatch ('<password>' + [regex]::Escape([System.Security.SecurityElement]::Escape($global:VcPassword)) + '</password>')) { $code = 500; $x = '<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>Cannot complete login due to an incorrect user name or password.</faultstring></soapenv:Fault>' }
            else { $hdr['Set-Cookie'] = @('vmware_soap_session="soap-cookie-123456"; Path=/; HttpOnly; Secure'); $x = '<LoginResponse><returnval><key>k</key></returnval></LoginResponse>' }
        }
        'Rename_Task' {
            if ([string]$Headers['Cookie'] -notmatch 'soap-cookie-123456') { $code = 500; $x = '<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>The session is not authenticated.</faultstring></soapenv:Fault>' }
            else {
                $id = [regex]::Match($BodyText, '<_this type="VirtualMachine">([^<]+)<').Groups[1].Value
                $global:VmNames[$id] = [System.Net.WebUtility]::HtmlDecode([regex]::Match($BodyText, '<newName>([^<]+)<').Groups[1].Value)
                $x = '<Rename_TaskResponse><returnval type="Task">task-1</returnval></Rename_TaskResponse>'
            }
        }
        'Logout' { $x = '<LogoutResponse/>' }
        default { throw "STUB: unexpected SOAP operation '$op'" }
    }
    return [pscustomobject]@{ StatusCode = $code; Headers = $hdr; Content = ('<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>' + $x + '</soapenv:Body></soapenv:Envelope>') }
}
function global:Invoke-StubVCenter([string]$u, [string]$Method, $Headers, [string]$BodyText) {
    if ($u -match '^https://[^/]+/sdk$') { return Invoke-StubSoap $u $Headers $BodyText }
    $rest = [bool]($u -match '^https://[^/]+/rest/')
    if ($rest -ne ($global:VcGen -eq 'rest')) { New-StubHttpError 404 '' }      # the paths of the other generation do not exist on this vCenter
    if (-not $rest) { return Invoke-StubVCenterApi $u $Method $Headers $false }
    $api = $u -replace '/rest/com/vmware/cis/session$', '/api/session' -replace '^(https://[^/]+)/rest/', '$1/api/' -replace 'filter\.', '' -replace '/power/(stop|start)$', '/power?action=$1'
    $r = Invoke-StubVCenterApi $api $Method $Headers $true
    if ($r.Content -and "$($r.Headers['Content-Type'])" -match 'json') { $r = New-StubResponse 200 'application/json' ('{"value":' + $r.Content + '}') }
    return $r
}
function global:Get-StubBody($Body) { if ($Body -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($Body) } return [string]$Body }
# The stub appliance keeps the Kerberos realms it holds: a PUT never replaces them (a duplicate is refused, a missing one stays), as the appliance does (0.8.8).
function global:Merge-StubRealms([string]$BodyText, [string]$StoreText) {
    $sent = $BodyText | ConvertFrom-Json -Depth 100
    $held = if ($StoreText) { ($StoreText | ConvertFrom-Json -Depth 100).PSObject.Properties['kerberosRealmSettingsList'] } else { $null }
    if ($null -ne $held) { if ($sent.PSObject.Properties['kerberosRealmSettingsList']) { $sent.kerberosRealmSettingsList = $held.Value } else { $sent | Add-Member -NotePropertyName kerberosRealmSettingsList -NotePropertyValue $held.Value } }
    return ($sent | ConvertTo-Json -Depth 100)
}
function global:Add-StubStatus([string]$Xml, [string]$SysKey) {
    # overAllStatus/status follows the appliance's quiesce flag (2609: QUIESCE when quiesced, RUNNING otherwise).
    $q = ($global:Store[$SysKey] | ConvertFrom-Json).quiesceMode -eq $true
    return ($Xml -replace '(<accessPointStatusAndStats[^>]*>)', ('$1<overAllStatus><status>' + $(if ($q) { 'QUIESCE' } else { 'RUNNING' }) + '</status></overAllStatus>'))
}
function global:Invoke-WebRequest {
    param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
    if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
    $soapOp = if ("$Uri" -match '/sdk$') { ' soap=' + [regex]::Match((Get-StubBody $Body), '<soapenv:Body><([A-Za-z_]+)').Groups[1].Value } else { '' }
    $global:Calls.Add("$Method $Uri auth=$([string]$Headers['Authorization'])$soapOp")
    $global:Tls.Add("$Method $Uri skip=$([bool]$SkipCertificateCheck)")
    if ("$Uri" -match '^https://vcenter\.[^/]+/') { return Invoke-StubVCenter "$Uri" "$Method" $Headers (Get-StubBody $Body) }
    switch -Regex ("$Uri") {
        '/rest/v1/jwt/login$' { $req = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json; if ($req.password -ne 'Sup3rSecretPw!') { New-StubHttpError 401 '' }; return New-StubResponse 200 'application/json' '{"accessToken":"tok-e2e","refreshToken":"r"}' }
        '/rest/v1/jwt/invalidate$' { return New-StubResponse 200 'text/plain' '' }
        '^https://198\.51\.100\.30:9443/' {
            # The new appliance's management address answers as uag1-adm does.
            return Invoke-WebRequest -Uri ("$Uri" -replace '^https://198\.51\.100\.30:9443', 'https://uag1-adm.example.test:9443') -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -MaximumRedirection $MaximumRedirection -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
        }
        '^https://198\.51\.100\.50:9443/' {
            # In place: the old appliance (uag5) holds the address until its VM is powered off; then the replacement answers as uag1-adm does.
            $to = if ($global:Power['vm-5'] -eq 'POWERED_ON') { 'https://uag5-adm.example.test:9443' } else { 'https://uag1-adm.example.test:9443' }
            return Invoke-WebRequest -Uri ("$Uri" -replace '^https://198\.51\.100\.50:9443', $to) -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -MaximumRedirection $MaximumRedirection -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
        }
        '^https://198\.51\.100\.60:9443/' {
            # The second slot side by side: the old appliance (uag6) holds the address until its VM is powered off; then the replacement (uag6new).
            $to = if ($global:Power['vm-6'] -eq 'POWERED_ON') { 'https://uag6-adm.example.test:9443' } else { 'https://uag6new.example.test:9443' }
            return Invoke-WebRequest -Uri ("$Uri" -replace '^https://198\.51\.100\.60:9443', $to) -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -MaximumRedirection $MaximumRedirection -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
        }
        '^https://uag6new\.[^/]+/rest/v1/' {
            # The replacement of UAG6 (0.9.0): its own aggregate and system stores, un-quiesced from the first boot.
            switch -Regex ("$Uri") {
                '/config/settings\?format=INI$' { return New-StubResponse 200 'text/plain' "[General]`nname=`n" }
                '/config/settings$' { if ($Method -eq 'PUT') { $global:Store['uag6new'] = Merge-StubRealms (Get-StubBody $Body) $global:Store['uag6new'] }; return New-StubResponse 200 'application/json' $global:Store['uag6new'] }
                '/config/system$' { if ($Method -eq 'PUT') { $global:Store['sys6new'] = Get-StubBody $Body }; return New-StubResponse 200 'application/json' $global:Store['sys6new'] }
                '/config/authmethod/' { New-StubHttpError 404 '' }
                '/config/sp-metadata$' { return New-StubResponse 200 'application/json' '{"items":[]}' }
                '/config/certs/ssl/(end_user|admin)$' { return New-StubResponse 200 'application/json' ($global:Live['chain1'] | ConvertTo-Json) }
                '/monitor/stats$' { return New-StubResponse 200 'application/xml' (Add-StubStatus $global:Live['stats4'] 'sys6new') }
                default { throw "STUB: unexpected $Method $Uri" }
            }
        }
        '^https://192\.0\.2\.60/favicon\.ico$' {
            if ($Headers -and $Headers['Authorization']) { throw 'STUB: the health URL must be read without credentials' }
            $sk = if ($global:Power['vm-6'] -eq 'POWERED_ON') { 'sys6' } else { 'sys6new' }
            if (($global:Store[$sk] | ConvertFrom-Json).quiesceMode -eq $true) { New-StubHttpError 503 '' }
            return New-StubResponse 200 'image/x-icon' 'ico'
        }
        '^https://uag1-adm\.[^/]+/rest/v1/config/settings\?format=INI$' { return New-StubResponse 200 'text/plain' "[General]`nname=`nsecurityHeaders=`"a; b`"`n" }
        '^https://uag1-adm\.[^/]+/rest/v1/config/settings$' { if ($Method -eq 'PUT') { $global:Store['uag1'] = Merge-StubRealms (Get-StubBody $Body) $global:Store['uag1'] }; return New-StubResponse 200 'application/json' $global:Store['uag1'] }
        '^https://uag1-adm\.[^/]+/rest/v1/config/system$' { if ($Method -eq 'PUT') { $global:Store['sys1'] = Get-StubBody $Body }; return New-StubResponse 200 'application/json' $global:Store['sys1'] }
        '^https://uag1-adm\.[^/]+/rest/v1/config/authmethod/radius-auth$' { if ($Method -eq 'PUT') { $global:Store['am1'] = Get-StubBody $Body }; return New-StubResponse 200 'application/json' $global:Store['am1'] }
        '^https://uag1-adm\.[^/]+/rest/v1/config/authmethod/' { New-StubHttpError 404 '' }
        '^https://uag1-adm\.[^/]+/rest/v1/config/sp-metadata$' { return New-StubResponse 200 'application/json' $global:Live['sp1'] }
        '^https://uag1-adm\.[^/]+/rest/v1/config/certs/ssl/(end_user|admin)$' { return New-StubResponse 200 'application/json' ($global:Live['chain1'] | ConvertTo-Json) }
        '^https://uag1-adm\.[^/]+/rest/v1/monitor/stats$' { return New-StubResponse 200 'application/xml' (Add-StubStatus $global:Live['stats1'] 'sys1') }
        '^https://192\.0\.2\.(30|50)/favicon\.ico$' {
            # The health URL follows the quiesce flag of the appliance's system object (2609: 200 active, 503 quiesced).
            if ($Headers -and $Headers['Authorization']) { throw 'STUB: the health URL must be read without credentials' }
            $sk = if ("$Uri" -match '\.30/' -or $global:Power['vm-5'] -ne 'POWERED_ON') { 'sys1' } else { 'sys5' }
            if (($global:Store[$sk] | ConvertFrom-Json).quiesceMode -eq $true) { New-StubHttpError 503 '' }
            return New-StubResponse 200 'image/x-icon' 'ico'
        }
        '^https://uag2-adm\.[^/]+/rest/v1/config/settings' { New-StubHttpError 302 'https://uag2-adm.example.test:9443/admin/login' }
        '^https://uag3-adm\.[^/]+/rest/v1/config/settings$' { return New-StubResponse 200 'text/html;charset=UTF-8' '<html>login</html>' }
        '^https://(uag5|uag6)-adm\.[^/]+/rest/v1/' {
            # Two appliances with a store: a PUT is what the next GET returns.
            $h = [regex]::Match("$Uri", '^https://(uag[56])-adm').Groups[1].Value
            if ($h -eq 'uag5' -and $global:Power['vm-5'] -eq 'POWERED_OFF') {
                # In place: the replacement took uag5's addresses, so the old name now answers as the new appliance (the uag1 store).
                return Invoke-WebRequest -Uri ("$Uri" -replace '^https://uag5-adm\.example\.test:9443', 'https://uag1-adm.example.test:9443') -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -MaximumRedirection $MaximumRedirection -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
            }
            if ($h -eq 'uag6' -and $global:Power['vm-6'] -eq 'POWERED_OFF' -and $global:FakePkg -and (Test-Path (Join-Path $global:FakePkg 'log-UAG6NEW.txt'))) {
                # In place, the second slot (0.9.0): once UAG6NEW is deployed the old name answers as the new appliance (the uag6new store).
                return Invoke-WebRequest -Uri ("$Uri" -replace '^https://uag6-adm\.example\.test:9443', 'https://uag6new.example.test:9443') -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -MaximumRedirection $MaximumRedirection -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
            }
            if ($global:Power["vm-$($h.Substring(3))"] -eq 'POWERED_OFF') { throw [System.Net.Http.HttpRequestException]::new("Connection refused ($h is powered off)") }
            switch -Regex ("$Uri") {
                '/config/settings\?format=INI$' { return New-StubResponse 200 'text/plain' "[General]`nname=`n" }
                '/config/settings$' { if ($Method -eq 'PUT') { $global:Store[$h] = Merge-StubRealms (Get-StubBody $Body) $global:Store[$h] }; return New-StubResponse 200 'application/json' $global:Store[$h] }
                '/config/system$' { if ($Method -eq 'PUT') { $global:Store["sys$($h.Substring(3))"] = Get-StubBody $Body }; return New-StubResponse 200 'application/json' $global:Store["sys$($h.Substring(3))"] }
                '/config/authmethod/' { New-StubHttpError 404 '' }
                '/config/sp-metadata$' { return New-StubResponse 200 'application/json' '{"items":[]}' }
                '/config/certs/ssl/(end_user|admin)$' { return New-StubResponse 200 'application/json' ($global:Live['chain1'] | ConvertTo-Json) }
                '/monitor/stats$' { return New-StubResponse 200 'application/xml' (Add-StubStatus $global:Live['stats4'] "sys$($h.Substring(3))") }
                default { throw "STUB: unexpected $Method $Uri" }
            }
        }
        default { throw "STUB: unexpected $Method $Uri" }
    }
}
function global:Save-StubStore([string]$Path) { $o = [ordered]@{}; foreach ($k in ($global:Store.Keys | Sort-Object)) { $o[$k] = $global:Store[$k] }; [IO.File]::WriteAllText($Path, ($o | ConvertTo-Json -Depth 5)) }
'@
    $script:Prelude = $script:Prelude.Replace("`$global:Live = @{}", "`$global:Live = @{ uag1 = @'`n$($script:Agg1)`n'@; sys1 = @'`n$($script:Sys1)`n'@; sp1 = @'`n$($script:Sp1)`n'@; stats1 = @'`n$($script:Stats1)`n'@; chain1 = @'`n$($script:Chain1)`n'@; stats4 = @'`n$($script:Stats4)`n'@; radius = @'`n$($script:Radius)`n'@; agg5 = @'`n$($script:Agg5)`n'@; agg6 = @'`n$($script:Agg6)`n'@; agg6new = @'`n$($script:Agg6New)`n'@ }")
    [IO.File]::WriteAllText((Join-Path $script:Work 'uags.csv'), @"
Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName
uag2-adm.example.test,UAG2,Prod,9443,,Y,,,2,,
uag1-adm.example.test,UAG1,Prod,9443,uag1.ini,Y,,,1,,
uag3-adm.example.test,UAG3,DR,9443,,Y,Basic,,,,
uag4-adm.example.test,UAG4,DR,9443,,N,,,,,
"@)
    [IO.File]::WriteAllText((Join-Path $script:Work 'uag1.ini'), "[General]`nname=UAG1-2609`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n`n[Airwatch]`ntunnelGatewayEnabled=true`n")
    $script:Out = Join-Path $script:Work 'out'
    # The replacement appliance's INI, consistent with the stub's live aggregate (the full fixture) so check 7 passes; shared by Deploy and Cycle.
    $script:DeployIniBase = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`nblastExternalUrl=https://uag3.example.test:8443`ntunnelExternalUrl=https://uag3.example.test:443`n`n[WebReverseProxy1]`ninstanceId=intranet`nproxyDestinationUrl=https://intranet.example.test`nproxyPattern=(/|/intranet(.*))`n`n[AirwatchTunnelGateway]`napiServerUsername=uagsvc`napiServerUrl=https://uem.example.test`ntunnelConfigurationId=tunnel-cfg-1`n"
    $script:PwD = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); $uem = @{ AirwatchTunnelGateway = (ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force) }'
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'UAG-Automated-Deploy.ps1 -Mode Export' {
    It 'exports in Order, writes the run folder, states and results, exits 1 on a failed appliance' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Export -Workbook '$($script:Work)/uags.csv' -OutputRoot '$($script:Out)' -Credential `$global:Cred -ThrottleLimit 1 -AuditLog '$($script:Work)/logs/' -ErrorLog '$($script:Work)/logs/'; `$global:Calls | Out-File '$($script:Work)/calls.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "row 5 \[UAG4\]: Enabled is 'N'"
        $r.Output | Should -Match '\[1/3\] UAG1'
        $r.Output | Should -Match '\[2/3\] UAG2'
        $r.Output | Should -Match 'Settings exported \(JSON\)\s*:\s*\S*uag1-adm\.example\.test-settings-\d{8}-\d{6}\.json'
        $r.Output | Should -Match 'settings exported: JSON, deployable INI and 5 side\s+file\(s\)'
        $r.Output | Should -Match 'auth method saved:\s+\S*uag1-adm\.example\.test-authmethod-radius-auth-\d{8}-\d{6}\.json'
        $r.Output | Should -Match 'Admin UI INI saved:\s+\S*UAG1\.adminui-export\.ini'
        $r.Output | Should -Match 'Certificate inventory: 3 PEM file\(s\) written'
        $r.Output | Should -Match 'SAML metadata: 2 XML file\(s\) written'
        $r.Output | Should -Match 'REDIRECT:'
        $r.Output | Should -Match "Content-Type 'text/html"
        $calls = Get-Content (Join-Path $script:Work 'calls.txt')
        $run = Get-ChildItem (Join-Path $script:Out 'runs') | Select-Object -First 1
        $run.Name | Should -Match '^\d{8}-\d{6}-export$'
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.mode | Should -Be 'Export'; @($m.appliances).Count | Should -Be 3; $m.parameters.ThrottleLimit | Should -Be 1
        $s1 = Get-Content (Join-Path $run.FullName 'state' 'UAG1.json') -Raw | ConvertFrom-Json
        $s1.state | Should -Be 'exported'; $s1.steps.export.result | Should -Be 'ok'; $s1.identity.UagName | Should -Be 'UAG3'
        $exportDir = Join-Path $run.FullName 'export' 'UAG1'
        $names = @(Get-ChildItem $exportDir -File | ForEach-Object Name)
        $names.Count | Should -Be 16
        $stampRx = '\d{8}-\d{6}'
        foreach ($pattern in @("^uag1-adm\.example\.test-settings-$stampRx\.json$", "^uag1-adm\.example\.test-settings-$stampRx\.ini$",
                "^uag1-adm\.example\.test-settings-$stampRx-General-sshPublicKey1\.pub$", "^uag1-adm\.example\.test-settings-$stampRx-Horizon-proxyBlastPemCert\.pem$",
                "^uag1-adm\.example\.test-settings-$stampRx-Horizon-trustedCert1\.pem$", "^uag1-adm\.example\.test-settings-$stampRx-IDPExternalMetadata1-metadataXmlFile\.xml$",
                "^uag1-adm\.example\.test-settings-$stampRx-SAMLServiceProviderMetadata-metadataXml1\.xml$",
                "^uag1-adm\.example\.test-Internet_Interface-$stampRx\.pem$", "^uag1-adm\.example\.test-Admin_Interface-$stampRx\.pem$",
                "^uag1-adm\.example\.test-Horizon-corp-root-$stampRx\.pem$", "^uag1-adm\.example\.test-ProxyCert-Blast-Proxy-$stampRx\.pem$",
                "^uag1-adm\.example\.test-IdP-.*-signing-$stampRx\.pem$", "^uag1-adm\.example\.test-SAML-IdP-.*-$stampRx\.xml$",
                "^uag1-adm\.example\.test-SAML-SP-vidm-$stampRx\.xml$", '^UAG1\.adminui-export\.ini$',
                "^uag1-adm\.example\.test-authmethod-radius-auth-$stampRx\.json$")) {
            @($names | Where-Object { $_ -match $pattern }).Count | Should -Be 1 -Because "one file should match $pattern"
        }
        $ini = [IO.File]::ReadAllText((Join-Path $exportDir ($names | Where-Object { $_ -match "^uag1-adm\.example\.test-settings-$stampRx\.ini$" })))
        $ini | Should -Match '(?m)^\[SAMLServiceProviderMetadata\]\r?$'
        $ini | Should -Match '(?m)^sshInterface=eth1\r?$'
        @($s1.steps.export.files).Count | Should -Be 16
        (Get-Content (Join-Path $exportDir ($names | Where-Object { $_ -match '-authmethod-radius-auth-' })) -Raw | ConvertFrom-Json).sharedSecret | Should -Be '*****'
        @($calls | Where-Object { $_ -match 'certs/ssl/(end_user|admin)' }).Count | Should -Be 2
        @($calls | Where-Object { $_ -match 'certs/ssl/pfx|privateKey|/certs/ssl/[a-z_]+/key' }).Count | Should -Be 0
        (Get-Content (Join-Path $run.FullName 'state' 'UAG2.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed'
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        ($csv | Where-Object Name -eq 'UAG1').Result | Should -Be 'ok'
        ($csv | Where-Object Name -eq 'UAG3').Result | Should -Be 'failed'
        @($calls | Where-Object { $_ -match '^POST .*jwt/login' }).Count | Should -Be 2
        @($calls | Where-Object { $_ -match 'uag3-adm.*auth=Basic ' }).Count | Should -Be 1
        Get-ChildItem $script:Work -Recurse -File | ForEach-Object { Select-String -Path $_.FullName -Pattern 'Sup3rSecretPw|tok-e2e' -SimpleMatch -Quiet | Should -BeFalse }
        @(Select-String -Path (Join-Path $script:Work 'logs' 'uag-automated-deploy-audit.log') -Pattern '^time=.*outcome=PARTIAL.*credential=admin rows=3').Count | Should -Be 1
    }
    It 'resumes the run, skipping the exported appliance and retrying the failed ones' {
        $run = Get-ChildItem (Join-Path $script:Out 'runs') | Select-Object -First 1
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Resume '$($run.FullName)' -Credential `$global:Cred -ThrottleLimit 1; `$global:Calls | Out-File '$($script:Work)/calls2.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'Resuming run[\s\S]*-export\s+\(mode Export'
        $r.Output | Should -Match '\[resume\] UAG1:\s+exported earlier in this run,\s+files present;\s+skipped'
        $calls = Get-Content (Join-Path $script:Work 'calls2.txt')
        @($calls | Where-Object { $_ -match 'uag1-adm' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match 'uag2-adm' }).Count | Should -BeGreaterThan 0
        @(Get-ChildItem (Join-Path $script:Out 'runs')).Count | Should -Be 1
    }
    It 'takes -Only back from the manifest on a resume, so the other enabled rows stay out (0.8.13, seen live)' {
        $outOnly = Join-Path $script:Work 'out-only'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Export -Workbook '$($script:Work)/uags.csv' -Only UAG1 -OutputRoot '$outOnly' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0
        $run = Get-ChildItem (Join-Path $outOnly 'runs') | Select-Object -First 1
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Resume '$($run.FullName)' -Credential `$global:Cred -ThrottleLimit 1; `$global:Calls | Out-File '$($script:Work)/calls-only.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match '\[resume\]\s+-Only\s+from\s+the\s+run:\s+UAG1'
        $r.Output | Should -Match "row 2 \[UAG2\]:\s+not named in -Only"
        $r.Output | Should -Not -Match '\[\d/\d\] UAG2'
        @(Get-Content (Join-Path $script:Work 'calls-only.txt') | Where-Object { $_ -match 'uag2-adm' }).Count | Should -Be 0
    }
    It 'verifies an appliance against its INI intent: checks 2 to 6 pass, the evidence lands under verify, exit 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Verify -Workbook '$($script:Work)/uags.csv' -Only UAG1 -OutputRoot '$($script:Out)' -Credential `$global:Cred -ThrottleLimit 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0; `$global:Calls | Out-File '$($script:Work)/calls3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'intent\s+from\s+uag1\.ini:\s+services\s+VIEW,\s+TUNNEL_GATEWAY;\s+release\s+26\.09\.0;\s+quiesceMode\s+false'
        $r.Output | Should -Match '\[ok\] 2\. stats answer'
        $r.Output | Should -Match '\[ok\] 6\. health URL'
        $r.Output | Should -Match '\[not run\] 1\. VM in vCenter'
        $r.Output | Should -Match '\[ok\] 7\. configuration against the INI:\s+\d+\s+key\(s\)\s+read\s+back\s+equal'
        $run = Get-ChildItem (Join-Path $script:Out 'runs') | Where-Object Name -like '*-verify' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $chk = Get-Content (Join-Path $run.FullName 'verify' 'UAG1' 'checks.json') -Raw | ConvertFrom-Json
        $chk.ok | Should -BeTrue
        @($chk.checks | Where-Object Result -eq 'ok' | ForEach-Object Number) | Should -Be @(2, 3, 4, 5, 6, 7)
        @($chk.checks | Where-Object Result -eq 'notRun' | ForEach-Object Number) | Should -Be @(1)
        (Get-Content (Join-Path $run.FullName 'state' 'UAG1.json') -Raw | ConvertFrom-Json).state | Should -Be 'verified'
        (Import-Csv (Join-Path $run.FullName 'results.csv'))[0].Step | Should -Be 'verify'
        $calls = Get-Content (Join-Path $script:Work 'calls3.txt')
        @($calls | Where-Object { $_ -match 'monitor/stats' }).Count | Should -Be 2
        @($calls | Where-Object { $_ -match 'favicon\.ico auth=$' }).Count | Should -Be 1
    }
    It 'stops before any work when a row names an INI which is not there' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'bad.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,missing.ini,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Verify -Workbook '$($script:Work)/bad.csv' -OutputRoot '$($script:Out)' -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'IniFile not found'
    }
    It 'refuses Cycle without a package, an unknown mode and -Resume with a different mode' {
        $rc = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Cycle -Workbook '$($script:Work)/uags.csv' -Credential `$global:Cred" -WorkingDirectory $script:Work
        $rc.ExitCode | Should -Be 1; $rc.Output | Should -Match 'No deployment script'
        $rc.Output | Should -Not -Match 'arrives in phase'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Fly -Workbook '$($script:Work)/uags.csv'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1; $r2.Output | Should -Match "unknown mode 'Fly'"
        $run = Get-ChildItem (Join-Path $script:Out 'runs') | Select-Object -First 1
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Resume '$($run.FullName)' -Mode Verify -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1; $r3.Output | Should -Match 'does not match the run'
    }
    It 'exits 2 when nothing is selected and keeps the notice first and the help within 78 columns' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Workbook '$($script:Work)/uags.csv' -Environment Nowhere -OutputRoot '$($script:Work)/out2'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help'
        ($h.Lines | Where-Object { $_.Trim() } | Select-Object -First 1) | Should -Match '^\s*UNSUPPORTED - provided "AS IS"'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $h.Output | Should -Match 'WORKBOOK COLUMNS'
        $h.Output | Should -Match '(?m)^  -Mode <name>\s{2,}Export, Verify' -Because 'a short name keeps its description on the same line'
        $h.Output | Should -Match '(?m)^  -OutputRoot <folder>\s*$' -Because 'a 20-character name puts the description on the next line'
    }
}

Describe 'UAG-Automated-Deploy.ps1 the baseline: an export saved, and a row deployed from it (0.11.0)' {
    BeforeAll {
        $script:BWork = Join-Path $script:Work 'bl'; $null = New-Item -ItemType Directory -Path $script:BWork -Force
        # A workbook of its own, so its baseline folder (next to the workbook) is its own too.
        [IO.File]::WriteAllText((Join-Path $script:BWork 'uags.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName,CloneFrom,[General] ip0,[General] ip1`nuag1-adm.example.test,UAG1,Prod,9443,,Y,,,1,,UAG1-NEW,,,,`nuag9-adm.example.test,UAG9,Prod,9443,,Y,,,2,,UAG9-NEW,,UAG1,192.0.2.91,198.51.100.91`nuag8-adm.example.test,UAG8,Prod,9443,,Y,,,3,,,,,,`n")
        $script:BOut = Join-Path $script:BWork 'out'
        $script:BPkg = Join-Path $script:BWork 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:BPkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:BPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:BDeploy = "-Mode Deploy -Workbook '$($script:BWork)/uags.csv' -UagDeployScript '$($script:BPkg)/uagdeploy.ps1' -OvaPath '$($script:BPkg)/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova' -PackageRelease 26.09 -OutputRoot '$($script:BOut)' -NoAddressProbe -NoVCenterCheck -OvfToolPrompts -ThrottleLimit 1"
    }
    It 'refuses a row with a blank IniFile while it has no export, and names the command' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$($script:BDeploy) -Only UAG1" -WorkingDirectory $script:BWork
        $r.ExitCode | Should -Be 1
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'row 2 \[UAG1\]: IniFile is blank and no export of UAG1 was found: no baseline \(.*baseline.UAG1\) and no export in a run folder under .*runs\. Save one with -Mode Export -SaveBaseline -Only UAG1, or name a kept INI in IniFile'
        $r.Output | Should -Not -Match 'IniFile is blank; Deploy needs'
    }
    It 'refuses -SaveBaseline with an export which is not complete, and ignores it outside Export' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Workbook '$($script:BWork)/uags.csv' -Only UAG1 -OutputRoot '$($script:BOut)' -Credential `$global:Cred -ThrottleLimit 1 -SaveBaseline -Redact" -WorkingDirectory $script:BWork
        $r.ExitCode | Should -Be 1
        ($r.Output -replace '\s+', ' ') | Should -Match '-SaveBaseline keeps the complete, deployable export of each appliance: it cannot be combined with -NoIni, -Redact or -AdminUIINI\. Nothing was done\.'
        Test-Path (Join-Path $script:BWork 'baseline') | Should -BeFalse
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Verify -Workbook '$($script:BWork)/uags.csv' -Environment Nowhere -OutputRoot '$($script:BOut)' -SaveBaseline -BaselineFolder '$($script:BWork)/elsewhere'" -WorkingDirectory $script:BWork
        ($r2.Output -replace '\s+', ' ') | Should -Match '\[ignored\] -SaveBaseline: an Export switch'
        ($r2.Output -replace '\s+', ' ') | Should -Match '\[ignored\] -BaselineFolder: read by Deploy and Cycle, written by Export with -SaveBaseline\.'
    }
    It 'saves the export of a row as its baseline with -SaveBaseline, next to the workbook' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Workbook '$($script:BWork)/uags.csv' -Only UAG1 -OutputRoot '$($script:BOut)' -Credential `$global:Cred -ThrottleLimit 1 -SaveBaseline" -WorkingDirectory $script:BWork
        $r.ExitCode | Should -Be 0
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'Baselines \(-SaveBaseline\), under .*bl.baseline:'
        $flat | Should -Match 'UAG1: \d+ file\(s\) saved as its baseline'
        $dir = Join-Path (Join-Path $script:BWork 'baseline') 'UAG1'
        @(Get-ChildItem -LiteralPath $dir -File -Filter '*-settings-*.ini').Count | Should -Be 1
        Test-Path (Join-Path $dir 'baseline.json') | Should -BeTrue
        $run = @(Get-ChildItem (Join-Path $script:BOut 'runs') -Directory)[0].FullName
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.SaveBaseline | Should -BeTrue
        @(Get-ChildItem -LiteralPath $dir -File).Count | Should -Be (@(Get-ChildItem -LiteralPath (Join-Path (Join-Path $run 'export') 'UAG1') -File).Count + 1) -Because 'every file of the export, and the record'
    }
    It 'plans a row with a blank IniFile from its baseline, and a new appliance from the baseline of the row CloneFrom names' {
        # The run folder of the export is taken away: the baseline stands alone.
        Remove-Item -LiteralPath (Join-Path $script:BOut 'runs') -Recurse -Force
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$($script:BDeploy) -Only UAG1,UAG9" -WorkingDirectory $script:BWork
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match 'deploys from the baseline of UAG1 \(saved \d{4}-\d{2}-\d{2} \d{2}:\d{2}\)'
        $flat | Should -Match '\[note\] override columns: \[General\] ip0, \[General\] ip1'
        $flat | Should -Not -Match 'IniFile is blank'
        $flat | Should -Not -Match 'not found \(' -Because 'the side files are read from the baseline folder'
        $flat | Should -Match 'name no certificate: an export never holds a private key'
        $flat | Should -Match 'this INI comes from the export of UAG1: it carries the system settings'
        # Both rows read one export; the clone has its own addresses, so only the missing placement stops the plan here.
        $flat | Should -Not -Match 'address \S+ is used by'
        $flat | Should -Match '\[General\] target is missing'
        # A row with no export of its own is still refused.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$($script:BDeploy) -Only UAG8" -WorkingDirectory $script:BWork
        ($r2.Output -replace '\s+', ' ') | Should -Match 'row 4 \[UAG8\]: IniFile is blank and no export of UAG8 was found'
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Import' {
    BeforeAll {
        $script:Json = Join-Path $script:Work 'json'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Json 'DR') -Force
        [IO.File]::WriteAllText((Join-Path $script:Json 'DR' 'UAG5.json'), $script:Agg1)   # another appliance's export (UAG3's)
        [IO.File]::WriteAllText((Join-Path $script:Json 'UAG6.json'), $script:Agg6)        # UAG6's own export, quiesced, admin SAML on
        [IO.File]::WriteAllText((Join-Path $script:Work 'import.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag5-adm.example.test,UAG5,DR,9443,,Y,`nuag6-adm.example.test,UAG6,DR,9443,,Y,Basic`nuag7-adm.example.test,UAG7,DR,9443,,Y,`n")
        $script:Out3 = Join-Path $script:Work 'out3'
        $script:Settle = '-SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1'
    }
    It 'needs exactly one source and -Apply or a console' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; $r.Output | Should -Match 'Import needs a source'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -JsonFolder '$($script:Json)' -FromRun '$($script:Json)' -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1; $r2.Output | Should -Match 'exclude each other'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -JsonFolder '$($script:Json)' -OutputRoot '$($script:Out3)' -Credential `$global:Cred -Apply; `$global:Calls | Out-File '$($script:Work)/calls-i0.txt'" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1; $r3.Output | Should -Match 'confirmation phrase needs a console'
        @(Get-Content (Join-Path $script:Work 'calls-i0.txt') | Where-Object { $_ -match '^PUT' }).Count | Should -Be 0
    }
    It 'dry run: lists the plan and the appliance without a file, warns about quiesceMode, sends nothing, makes no run folder, exits 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -JsonFolder '$($script:Json)' -OutputRoot '$($script:Out3)' -Credential `$global:Cred -TestConnection; `$global:Calls | Out-File '$($script:Work)/calls-i1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'quiesceMode=true'
        $r.Output | Should -Match 'SKIPPED, no export file for 1 appliance'
        $r.Output | Should -Match 'UAG7'
        $r.Output | Should -Match '\[reachable,\s+IDENTITY\s+DIFFERS\]\s+UAG5[\s\S]*would\s+be\s+refused'
        $r.Output | Should -Match '\[reachable,\s+same\s+appliance\]\s+UAG6'
        $r.Output | Should -Match 'DRY RUN: nothing was sent to any appliance\. 2 would be imported, 1 skipped'
        $calls = Get-Content (Join-Path $script:Work 'calls-i1.txt')
        @($calls | Where-Object { $_ -match '^(PUT|POST .*config)' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match '^GET https://uag[56]-adm[^ ]*/config/settings ' }).Count | Should -Be 2
        Test-Path (Join-Path $script:Out3 'runs') | Should -BeFalse
    }
    It 'applies with -ContinueOnError: UAG5 refused at the identity match and unchanged, UAG6 imported with quiesceMode cleared, exit 1' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -JsonFolder '$($script:Json)' -OutputRoot '$($script:Out3)' -Credential `$global:Cred -Apply -Force -ContinueOnError -ClearQuiesceMode $($script:Settle) -AuditLog '$($script:Work)/logs/' -ErrorLog '$($script:Work)/logs/'; `$global:Calls | Out-File '$($script:Work)/calls-i2.txt'; Save-StubStore '$($script:Work)/store-i2.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '\[1/2\] UAG5'
        $r.Output | Should -Match 'backup\s+saved:\s+\d+\s+file\(s\)\s+under\s+\S*import[\\/]UAG5[\\/]backup'
        $r.Output | Should -Match "\[FAILED\]\s+UAG5\s+at\s+step\s+'identity':\s+the\s+file\s+is\s+not\s+an\s+export\s+of\s+this\s+appliance"
        $r.Output | Should -Match '\[2/2\] UAG6'
        $r.Output | Should -Match 'quiesceMode set to false in the body \(-ClearQuiesceMode\)'
        $r.Output | Should -Match 'PUT accepted \(HTTP 200\)'
        $r.Output | Should -Match 'the body enables 4 edge service\(s\)'
        $r.Output | Should -Match '(?m)^\s*settled'
        $r.Output | Should -Match 'read-back equals the file'
        $r.Output | Should -Match 'ssh keys applied through /v1/config/system'
        $r.Output | Should -Match 'Rollback: -Mode Import -FromRun'
        $calls = Get-Content (Join-Path $script:Work 'calls-i2.txt')
        @($calls | Where-Object { $_ -match '^PUT https://uag5-adm' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match '^PUT https://uag6-adm[^ ]*/config/settings ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^PUT https://uag6-adm[^ ]*/config/system ' }).Count | Should -Be 1
        $store = Get-Content (Join-Path $script:Work 'store-i2.json') -Raw | ConvertFrom-Json
        ($store.uag6 | ConvertFrom-Json).systemSettings.quiesceMode | Should -BeFalse
        ($store.uag5 | ConvertFrom-Json).systemSettings.uagName | Should -Be 'UAG5' -Because 'the refused appliance is unchanged'
        $run = Get-ChildItem (Join-Path $script:Out3 'runs') | Where-Object Name -like '*-import' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $script:ImportRun = $run.FullName
        (Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'failed'
        $s6 = Get-Content (Join-Path $run.FullName 'state' 'UAG6.json') -Raw | ConvertFrom-Json
        $s6.state | Should -Be 'imported'; $s6.steps.import.result | Should -Be 'ok'
        $bk = Join-Path $run.FullName 'import' 'UAG6' 'backup'
        @(Get-ChildItem $bk -File | Where-Object { $_.Name -match '^uag6-adm\.example\.test-settings-\d{8}-\d{6}\.json$' }).Count | Should -Be 1
        (Get-Content (Get-ChildItem $bk -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' }).FullName -Raw | ConvertFrom-Json).systemSettings.quiesceMode | Should -BeTrue -Because 'the backup is the state before the PUT'
        Test-Path (Join-Path $bk 'UAG6.adminui-export.ini') | Should -BeTrue
        foreach ($f in 'UAG6.put-response.json', 'UAG6.readback.json', 'UAG6.diff.txt') { Test-Path (Join-Path $run.FullName 'import' 'UAG6' $f) | Should -BeTrue -Because $f }
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        ($csv | Where-Object Name -eq 'UAG5').Result | Should -Be 'failed'
        ($csv | Where-Object Name -eq 'UAG6').Result | Should -Be 'ok'
        ($csv | Where-Object Name -eq 'UAG7').Result | Should -Be 'noJson'
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.JsonFolder | Should -Be $script:Json; $m.parameters.Apply | Should -BeTrue; $m.parameters.ClearQuiesceMode | Should -BeTrue
        Get-ChildItem $script:Work -Recurse -File | ForEach-Object { Select-String -Path $_.FullName -Pattern 'Sup3rSecretPw|tok-e2e' -SimpleMatch -Quiet | Should -BeFalse }
    }
    It 'resumes with -AllowCrossAppliance: UAG6 skipped, UAG5 imported from another appliance''s export with the ssh side object, exit 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Resume '$($script:ImportRun)' -Credential `$global:Cred -Apply -Force -AllowCrossAppliance $($script:Settle); `$global:Calls | Out-File '$($script:Work)/calls-i3.txt'; Save-StubStore '$($script:Work)/store-i3.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match '\[resume\] UAG6:\s+imported earlier in this run; skipped'
        $r.Output | Should -Match "importing another appliance's export"
        $r.Output | Should -Match 'the body enables 4 edge service\(s\)'
        $r.Output | Should -Match 'ssh\s+keys\s+applied\s+through\s+/v1/config/system\s+\(sshEnabled,\s+sshKeyAccessEnabled,\s+sshPasswordAccessEnabled,\s+sshPort,\s+sshPublicKeys\)\s+and\s+read\s+back:\s+equal'
        $calls = Get-Content (Join-Path $script:Work 'calls-i3.txt')
        @($calls | Where-Object { $_ -match '^PUT https://uag5-adm[^ ]*/config/settings ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^PUT https://uag5-adm[^ ]*/config/system ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match 'uag6-adm' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match '^GET https://uag5-adm[^ ]*/monitor/stats ' }).Count | Should -BeGreaterOrEqual 1
        $store = Get-Content (Join-Path $script:Work 'store-i3.json') -Raw | ConvertFrom-Json
        ($store.uag5 | ConvertFrom-Json).systemSettings.uagName | Should -Be 'UAG3'
        ($store.sys5 | ConvertFrom-Json).sshEnabled | Should -BeTrue
        (Get-Content (Join-Path $script:ImportRun 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        @(Get-ChildItem (Join-Path $script:Out3 'runs')).Count | Should -Be 1
    }
    It 'rolls UAG6 back from the import run: the pre-change backup under import/UAG6/backup/ is the source' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") `
                -Arguments "-Mode Import -Workbook '$($script:Work)/import.csv' -FromRun '$($script:ImportRun)' -Only UAG6 -OutputRoot '$($script:Out3)' -Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 0; `$global:Calls | Out-File '$($script:Work)/calls-i4.txt'; Save-StubStore '$($script:Work)/store-i4.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'the file carries systemSettings\.quiesceMode=true'
        $r.Output | Should -Match 'WARNING: the body carries quiesceMode=true'
        $r.Output | Should -Match 'ssh keys applied through /v1/config/system'
        $store = Get-Content (Join-Path $script:Work 'store-i4.json') -Raw | ConvertFrom-Json
        ($store.uag6 | ConvertFrom-Json).systemSettings.quiesceMode | Should -BeTrue
        $runs = @(Get-ChildItem (Join-Path $script:Out3 'runs') | Where-Object Name -like '*-import' | Sort-Object Name)
        $runs.Count | Should -Be 2
        $m = Get-Content (Join-Path $runs[1].FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.FromRun | Should -Be $script:ImportRun
        Test-Path (Join-Path $runs[1].FullName 'import' 'UAG6' 'backup') | Should -BeTrue
    }
    It 'imports the export of the Export run back into UAG1: the auth-method side object before the aggregate, the ssh keys after, every read-back equal' {
        $exportRun = Get-ChildItem (Join-Path $script:Out 'runs') | Where-Object Name -like '*-export' | Select-Object -First 1
        $prelude = $script:Prelude + "`n`$global:Live['stats1'] = `$global:Live['stats4']`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude `
                -Arguments "-Mode Import -Workbook '$($script:Work)/uags.csv' -FromRun '$($exportRun.FullName)' -Only UAG1 -OutputRoot '$($script:Out)' -Credential `$global:Cred -Apply -Force $($script:Settle); `$global:Calls | Out-File '$($script:Work)/calls-i5.txt'; Save-StubStore '$($script:Work)/store-i5.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'auth\s+method\s+radius-auth\s+updated\s+and\s+read\s+back:\s+equal;\s+1\s+masked\s+secret\(s\)\s+\(kept\s+by\s+the\s+appliance\)'
        $r.Output | Should -Match 'read-back equals the file'
        $r.Output | Should -Match 'ssh keys applied through /v1/config/system'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-i5.txt') | Where-Object { $_ -match '^PUT ' } | ForEach-Object { ($_ -split ' ')[1] })
        $calls | Should -Be @('https://uag1-adm.example.test:9443/rest/v1/config/authmethod/radius-auth', 'https://uag1-adm.example.test:9443/rest/v1/config/settings', 'https://uag1-adm.example.test:9443/rest/v1/config/system')
        $store = Get-Content (Join-Path $script:Work 'store-i5.json') -Raw | ConvertFrom-Json
        ($store.am1 | ConvertFrom-Json).sharedSecret | Should -Be '*****'
        ($store.uag1 | ConvertFrom-Json).systemSettings.sshInterface | Should -Be 'eth1' -Because 'the export merged the system keys into the aggregate'
        $run = Get-ChildItem (Join-Path $script:Out 'runs') | Where-Object Name -like '*-import' | Select-Object -First 1
        $s1 = Get-Content (Join-Path $run.FullName 'state' 'UAG1.json') -Raw | ConvertFrom-Json
        $s1.state | Should -Be 'imported'
        @($s1.steps.import.files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.authmethod-radius-auth.readback.json'
        @($s1.steps.import.files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'UAG1.system-readback.json'
        Get-ChildItem $script:Work -Recurse -File | ForEach-Object { Select-String -Path $_.FullName -Pattern 'Sup3rSecretPw|tok-e2e' -SimpleMatch -Quiet | Should -BeFalse }
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Deploy' {
    BeforeAll {
        $script:Pkg = Join-Path $script:Work 'fakepkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:DIni = Join-Path $script:Work 'dini'
        $null = New-Item -ItemType Directory -Path $script:DIni -Force
        # The replacement appliance's INI, consistent with the stub's live aggregate (the full fixture) so check 7 passes.
        $base = $script:DeployIniBase
        [IO.File]::WriteAllText((Join-Path $script:DIni 'deploy-uag3.ini'), $base.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        [IO.File]::WriteAllText((Join-Path $script:DIni 'fail.ini'), $base.Replace('%NAME%', 'UAGFAIL').Replace('%IP0%', '192.0.2.31').Replace('%IP1%', '198.51.100.31'))
        [IO.File]::WriteAllText((Join-Path $script:DIni 'existing.ini'), $base.Replace('%NAME%', 'EXISTING').Replace('%IP0%', '192.0.2.32').Replace('%IP1%', '198.51.100.32'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName`nuag1-adm.example.test,UAG3,Prod,9443,deploy-uag3.ini,Y,,,1,,UAG3DEPLOY`nuagfail.example.test,UAGFAIL,Prod,9443,fail.ini,Y,,,2,,`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-bad.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,deploy-uag3.ini,Y,UAG3-OTHER`nuagx.example.test,UAGX,Prod,9443,existing.ini,Y,`n")
        $script:PreludeD = $script:Prelude + "`n`$global:FakePkg = '$($script:Pkg)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n"
        $script:Out4 = Join-Path $script:Work 'out4'
        $script:DArgs = "-Mode Deploy -Workbook '$($script:Work)/deploy.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Out4)' -ThrottleLimit 1"
    }
    It 'refuses before any work: no package without a console, an existing VM without -AllowOverwrite, -Apply without -Force or a console; a NewName different from the INI names the VM (0.10.7)' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy.csv' -IniFolder '$($script:DIni)' -NoAddressProbe -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; $r.Output | Should -Match 'No deployment script'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-bad.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -NoAddressProbe -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1 -Because 'the second row names a VM vCenter already holds'
        $r2.Output | Should -Not -Match "NewName\s+'UAG3-OTHER'\s+differs" -Because 'since 0.10.7 a NewName different from the INI is no error: it names the VM'
        $r2.Output | Should -Not -Match 'Validation passed'
        # The row with the NewName alone: the dry run passes, the VM is looked up and planned under the NewName, and the plan says where the name comes from.
        $r2b = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-bad.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -VCenterCredential `$vc -Only UAG3 -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r2b.ExitCode | Should -Be 0
        $r2b.Output | Should -Match 'Validation passed'
        $r2b.Output | Should -Match 'UAG3\s+UAG3-OTHER\s+yes'
        (($r2b.Output -join ' ') -replace '\s+', ' ') | Should -Match 'Prepared INI for UAG3: 1 key set \(deploy-uag3\.ini is the source; it is not written\) From the NewName column: name UAG3-OTHER \(the INI says UAG3DEPLOY\)'
        [IO.File]::ReadAllText((Join-Path $script:DIni 'deploy-uag3.ini')) | Should -Match '(?m)^name=UAG3DEPLOY\r?$' -Because 'the INI of the administrator is never written'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-bad.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -NoAddressProbe -VCenterCredential `$vc -Only UAGX" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        $r3.Output | Should -Match "a VM named 'EXISTING' exists in vCenter vcenter\.example\.test[\s\S]*pass -AllowOverwrite"
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "$($script:DArgs) -VCenterCredential `$vc -Apply -RootPassword `$root -AdminPassword `$admin; `$global:Calls | Out-File '$($script:Work)/calls-d0.txt'" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 1; $r4.Output | Should -Match 'confirmation phrase needs a console'
        $r4.Output | Should -Not -Match 'FAKE uagdeploy'
        Test-Path (Join-Path $script:Out4 'runs') | Should -BeFalse
    }
    It 'dry run of a template: two rows on one INI, each with its NewName and its override columns (0.10.8)' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-tpl.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] ip0,[General] ip1,Color`nuagt1.example.test,TPL1,Prod,9443,deploy-uag3.ini,Y,TPL1VM,192.0.2.61,198.51.100.61,red`nuagt2.example.test,TPL2,Prod,9443,deploy-uag3.ini,Y,TPL2VM,192.0.2.62,198.51.100.62,blue`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-tpl.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -VCenterCredential `$vc -ThrottleLimit 1" -WorkingDirectory $script:Work
        $flat = ($r.Output -replace '\s+', ' ')
        $r.ExitCode | Should -Be 0
        $flat | Should -Match '\[note\] columns ignored: Color'
        $flat | Should -Match '\[note\] override columns: \[General\] ip0, \[General\] ip1 \(a filled cell sets this key for its row; the INI itself is not written\)'
        $r.Output | Should -Match 'Validation passed for 2 INI file\(s\)'
        $r.Output | Should -Match 'TPL1\s+TPL1VM\s+yes'
        $r.Output | Should -Match 'TPL2\s+TPL2VM\s+yes'
        $flat | Should -Match 'From the workbook column \[General\] ip0: ip0 192\.0\.2\.61 \(the INI says 192\.0\.2\.30\)'
        $flat | Should -Match 'From the workbook column \[General\] ip1: ip1 198\.51\.100\.62 \(the INI says 198\.51\.100\.30\)'
        [IO.File]::ReadAllText((Join-Path $script:DIni 'deploy-uag3.ini')) | Should -Match '(?m)^ip0=192\.0\.2\.30\r?$' -Because 'the template is never written'
        # Without the columns the two rows would deploy one name and one address: the dry run stops.
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-tpl-bad.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuagt1.example.test,TPL1,Prod,9443,deploy-uag3.ini,Y`nuagt2.example.test,TPL2,Prod,9443,deploy-uag3.ini,Y`n")
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-tpl-bad.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -VCenterCredential `$vc -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        ($r2.Output -replace '\s+', ' ') | Should -Match "VM name 'UAG3DEPLOY' is used by deploy-uag3\.ini \(row TPL1\), deploy-uag3\.ini \(row TPL2\)"
        $r2.Output | Should -Not -Match 'INI listed more than once'
        # A mode which reads no INI says so.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Mode Export -Workbook '$($script:Work)/deploy-tpl.csv' -Environment Nowhere -OutputRoot '$($script:Work)/out-tpl'" -WorkingDirectory $script:Work
        ($r3.Output -replace '\s+', ' ') | Should -Match '\[note\] override columns not read by -Mode Export: \[General\] ip0, \[General\] ip1'
    }
    It 'dry run: lints the INIs, looks the VM names up, prints the plan and the serial decision, creates nothing, exits 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "$($script:DArgs) -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-d1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        # The vCenter lookup as a table: the row by its Name, the name of the new VM, the name free (0.10.3: headed Name, as the other tables).
        $r.Output | Should -Match '(?m)^\s+Name\s+New VM\s+Name free\s*$'
        $r.Output | Should -Not -Match '(?m)^\s+Row\s+New VM'
        $r.Output | Should -Match 'UAG3\s+UAG3DEPLOY\s+yes'
        ($r.Output -replace '\s+', ' ') | Should -Match 'Name free: yes when no VM in the folder the new VM goes to holds its name\.'
        $r.Output | Should -Match 'vCenter: vcenter\.example\.test'
        $r.Output | Should -Match 'Validation passed for 2 INI file\(s\)'
        $r.Output | Should -Match 'UAG3DEPLOY\s+twonic\s+192\.0\.2\.30\s+198\.51\.100\.30'
        $r.Output | Should -Match 'vCenter target: vcenter\.example\.test'
        # 0.10.3: the reasons stand behind 'Why:', in one pair of parentheses at most.
        (($r.Output -replace '\s+', ' ')) | Should -Match 'Children: one after the other in this console\. Why: [^()]*(\([^()]*\)[^()]*)*\. Every new appliance is verified in this console\.'
        $r.Output | Should -Match 'DRY RUN: nothing was created'
        $r.Output | Should -Not -Match 'FAKE uagdeploy'
        $r.Output | Should -Not -Match 'VcPw1234'
        $r.Output | Should -Not -Match 'Resuming the run started' -Because 'a fresh run prints no resume table'
        $calls = Get-Content (Join-Path $script:Work 'calls-d1.txt')
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG3DEPLOY\s' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^(PUT|POST .*jwt)' }).Count | Should -Be 0
        Test-Path (Join-Path $script:Out4 'runs') | Should -BeFalse
    }
    It 'applies: the stand-in child, the launch copy scrubbed and deleted, the verdict, the wait, the seven checks, states deployed then verified; the failing child stops only its own row' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "$($script:DArgs) -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -AuditLog '$($script:Work)/logs/' -ErrorLog '$($script:Work)/logs/'; `$global:Calls | Out-File '$($script:Work)/calls-d2.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'Passwords captured once \(root, admin, UEM: AirwatchTunnelGateway\)'
        $r.Output | Should -Match 'vCenter password captured once'
        $r.Output | Should -Match 'FAKE uagdeploy: ini=\S*UAG3DEPLOY\.launch\.ini ceipEnabled=false rootPwdLen=9 adminPwdLen=14 awTG=True'
        $r.Output | Should -Match 'targetHasPassword=True'
        $r.Output | Should -Match '\[OvfDeployed\] UAG3DEPLOY'
        $r.Output | Should -Match 'admin API up after \d+ s'
        $r.Output | Should -Match "intent\s+from\s+deploy-uag3\.ini:\s+services\s+VIEW,\s+WEB_REVERSE_PROXY,\s+TUNNEL_GATEWAY;\s+release\s+26\.09\.0;\s+quiesceMode\s+false;\s+\d+\s+key\(s\)\s+to\s+compare,\s+0\s+unmapped"
        # 0.11.7: the record nameSeen of the run names the VM new since the launch (the longer line wraps).
        ($r.Output -replace '\s+', ' ') | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG3DEPLOY' \(vm-77, new since the launch\) is POWERED_ON"
        $r.Output | Should -Match '\[ok\] 4\. edge services'
        $r.Output | Should -Match '\[ok\] 6\. health URL'
        $r.Output | Should -Match '\[ok\] 7\. configuration against the INI:\s+\d+\s+key\(s\)\s+read\s+back\s+equal'
        $r.Output | Should -Match '\[verified\] UAG3DEPLOY'
        $r.Output | Should -Match '\[FAILED\] UAGFAIL: exit code 0 but no "UAG virtual appliance <name>\s+deployed\s+successfully" line'
        $run = Get-ChildItem (Join-Path $script:Out4 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $script:DeployRun = $run.FullName
        $s3 = Get-Content (Join-Path $run.FullName 'state' 'UAG3.json') -Raw | ConvertFrom-Json
        $s3.state | Should -Be 'verified'; $s3.steps.deploy.result | Should -Be 'ok'; $s3.steps.verify.result | Should -Be 'ok'
        $s3.identity.UagName | Should -Be 'UAG3'
        $sf = Get-Content (Join-Path $run.FullName 'state' 'UAGFAIL.json') -Raw | ConvertFrom-Json
        $sf.state | Should -Be 'failed'; $sf.steps.deploy.result | Should -Be 'failed'; $sf.steps.PSObject.Properties['verify'] | Should -BeNullOrEmpty
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        @($csv | Where-Object { $_.Name -eq 'UAG3' -and $_.Step -eq 'deploy' }).Result | Should -Be 'ok'
        @($csv | Where-Object { $_.Name -eq 'UAG3' -and $_.Step -eq 'verify' }).Result | Should -Be 'ok'
        @($csv | Where-Object { $_.Name -eq 'UAGFAIL' }).Result | Should -Be @('failed')
        Test-Path (Join-Path $run.FullName 'deploy' 'UAG3' 'UAG3DEPLOY.transcript.txt') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'deploy' 'UAG3' 'UAG3DEPLOY.ovftool-log.txt') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'verify' 'UAG3' 'config-check.json') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'verify' 'UAG3' 'vcenter.json') | Should -BeTrue
        @(Get-ChildItem $run.FullName -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        $omnissa = if ($IsWindows) { Join-Path $env:APPDATA 'Omnissa' } else { '/tmp/Omnissa' }
        Test-Path (Join-Path $omnissa 'UAG3DEPLOY.cfg') | Should -BeFalse
        Test-Path (Join-Path $omnissa 'UAGFAIL.cfg') | Should -BeFalse
        (Get-Content (Join-Path $run.FullName 'deploy' 'UAG3' 'UAG3DEPLOY.transcript.txt') -Raw) | Should -Match 'RAW TARGET: vi://administrator%40vsphere.local:\*\*\*\*\*\*\*\*@vcenter.example.test/'
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.VCenterUser | Should -Be 'administrator@vsphere.local'; $m.parameters.PackageRelease | Should -Be '26.09'; $m.parameters.Apply | Should -BeTrue
        $calls = Get-Content (Join-Path $script:Work 'calls-d2.txt')
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG3DEPLOY\s' }).Count | Should -Be 2 -Because 'the pre-flight lookup and check 1'
        @($calls | Where-Object { $_ -match '^POST https://198\.51\.100\.30:9443/rest/v1/jwt/login' }).Count | Should -BeGreaterOrEqual 1 -Because 'the new appliance is verified at its management address'
        @($calls | Where-Object { $_ -match '^PUT ' }).Count | Should -Be 0
        # (the calls-*.txt files are the stub's own request log, bearer tokens included; everything else is the script's output)
        foreach ($f in (Get-ChildItem $script:Work -Recurse -File | Where-Object { $_.Name -notlike 'calls*.txt' })) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'VcPw1234%21', 'UemPw1234', 'tok-e2e') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
        @(Select-String -Path (Join-Path $script:Work 'logs' 'uag-automated-deploy-audit.log') -Pattern '^time=.*outcome=PARTIAL.*rows=2').Count | Should -BeGreaterOrEqual 1
    }
    It 'resumes the run: the verified appliance is skipped and left out of the vCenter lookup, the failed one is deployed again' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Resume '$($script:DeployRun)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0; `$global:Calls | Out-File '$($script:Work)/calls-d3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '\[resume\] UAG3: verified earlier in this run; skipped'
        $r.Output | Should -Match '\[FAILED\] UAGFAIL'
        # 0.10.3: the plan and the confirmation of a resume say what is left, from the state files.
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Resume: where each row stands and where this resume continues it, from the state files of the run: Name So far Continues at -+ -+ -+ UAG3 verified nothing left UAGFAIL deploy failed deploy and verification'
        $flat | Should -Match 'Resuming run \S+ \(mode Deploy, started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\)' -Because 'the start of the run reads in one form here and in the confirmation'
        $flat | Should -Match 'About to CONTINUE the run started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \(2 UAG VM\(s\); 1 verified\): - UAG3DEPLOY \(verified\) - UAGFAIL Left for this resume: - CREATES 1 virtual machine \(UAGFAIL\)'
        $flat | Should -Not -Match 'About to deploy 2 UAG VM' -Because 'one of the two is verified: the resume creates one'
        $flat | Should -Not -Match 'verifies \d+ deployed appliance' -Because 'a count of zero has no line'
        $calls = Get-Content (Join-Path $script:Work 'calls-d3.txt')
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG3DEPLOY\s' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAGFAIL\s' }).Count | Should -Be 1
        @(Get-ChildItem (Join-Path $script:Out4 'runs')).Count | Should -Be 1
        (Get-Content (Join-Path $script:DeployRun 'state' 'UAG3.json') -Raw | ConvertFrom-Json).state | Should -Be 'verified'
    }
    It 'resumes after a failed verification: the deployed appliance is verified again, not deployed again, and stays out of the vCenter lookup (0.7.3)' {
        $sp = Join-Path $script:DeployRun 'state' 'UAG3.json'
        $s = Get-Content $sp -Raw | ConvertFrom-Json -Depth 20
        $s.state = 'failed'
        $s.steps.PSObject.Properties.Remove('verify')
        [IO.File]::WriteAllText($sp, ($s | ConvertTo-Json -Depth 20))
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "-Resume '$($script:DeployRun)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0; `$global:Calls | Out-File '$($script:Work)/calls-d4.txt'" -WorkingDirectory $script:Work
        $r.Output | Should -Match '\[resume\]\s+UAG3:\s+deployed\s+earlier\s+in\s+this\s+run\s+\(its\s+verification\s+failed\);\s+the\s+verification\s+runs\s+again'
        $r.Output | Should -Not -Match 'FAKE uagdeploy: ini=\S*UAG3DEPLOY'
        # 0.10.3: the table and the counts of the resume: UAG3 is verified again, not created again.
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Name So far Continues at -+ -+ -+ UAG3 deployed, verification failed verification UAGFAIL deploy failed deploy and verification'
        $flat | Should -Match 'Left for this resume: - CREATES 1 virtual machine \(UAGFAIL\) - verifies 1 deployed appliance again \(UAG3DEPLOY\)'
        $calls = Get-Content (Join-Path $script:Work 'calls-d4.txt')
        # 0.11.7: check 1 reads the VM by the id its first verification recorded (newVm), not by its name.
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG3DEPLOY\s' }).Count | Should -Be 0 -Because 'the pre-flight lookup leaves a deployed appliance out, and check 1 reads the record newVm'
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/vm/vm-77\s' }).Count | Should -Be 1 -Because 'check 1 only'
        (Get-Content $sp -Raw | ConvertFrom-Json).newVm.id | Should -Be 'vm-77'
        (Get-Content $sp -Raw | ConvertFrom-Json).state | Should -Be 'verified'
    }
    It 'Verify mode: check 1 calls vCenter without the certificate check by default and says so once; -SkipCertificateCheck governs the appliance calls only; -VerifyVCenterCertificate turns the vCenter calls back (0.10.0)' {
        $v = "-Mode Verify -Workbook '$($script:Work)/deploy.csv' -IniFolder '$($script:DIni)' -Only UAG3 -OutputRoot '$($script:Work)/outvc' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $note = [regex]::Escape("[note] vCenter certificate not verified (the default): the script's vCenter calls and OVF Tool accept any certificate. -VerifyVCenterCertificate verifies both.")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "$v; `$global:Tls | Out-File '$($script:Work)/tls-v1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        ([regex]::Matches($flat, $note)).Count | Should -Be 1
        $flat | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG3DEPLOY' \(vm-77\) is POWERED_ON"
        $tls = @(Get-Content (Join-Path $script:Work 'tls-v1.txt'))
        $vcCalls = @($tls | Where-Object { $_ -match ' https://vcenter\.' }); $appCalls = @($tls | Where-Object { $_ -notmatch ' https://vcenter\.' })
        # 0.11.7: the VM folder of the row is read once before the checks (Get-UagVerifyVmScopes); for one VM
        # of the name it decides nothing, and its requests skip the certificate check as every vCenter call.
        $walk = @($vcCalls | Where-Object { $_ -match ' https://vcenter\.[^ ]*/api/vcenter/(datacenter|folder)' })
        ($vcCalls.Count - $walk.Count) | Should -Be 3 -Because 'the login, the name query and the logout of check 1'
        # 0.11.7: pinned exactly, and before the name query of check 1.
        $walk.Count | Should -Be 1 -Because "the datacenter list, which does not hold the datacenter of this INI, so no detail follows: $($walk -join ' | ')"
        $walk[0] | Should -Match '/api/vcenter/datacenter '
        $firstName = 0; for ($i = 0; $i -lt $vcCalls.Count; $i++) { if ($vcCalls[$i] -match 'names=') { $firstName = $i; break } }
        $lastWalk = 0; for ($i = 0; $i -lt $vcCalls.Count; $i++) { if ($vcCalls[$i] -match '/api/vcenter/(datacenter|folder)') { $lastWalk = $i } }
        $lastWalk | Should -BeLessThan $firstName -Because 'the folder is read in the main process before the checks'
        @($vcCalls | Where-Object { $_ -match 'folders=' }) | Should -BeNullOrEmpty -Because 'one VM of the name needs no folder to tell it apart'
        @($vcCalls | Where-Object { $_ -notmatch 'skip=True$' }) | Should -BeNullOrEmpty
        $appCalls.Count | Should -BeGreaterThan 3
        @($appCalls | Where-Object { $_ -notmatch 'skip=False$' }) | Should -BeNullOrEmpty -Because 'the calls to the appliance verify its certificate unless -SkipCertificateCheck'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments "$v -VerifyVCenterCertificate -SkipCertificateCheck; `$global:Tls | Out-File '$($script:Work)/tls-v2.txt'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        ($r2.Output -replace '\s+', ' ') | Should -Not -Match 'vCenter certificate not verified'
        $tls2 = @(Get-Content (Join-Path $script:Work 'tls-v2.txt'))
        @($tls2 | Where-Object { $_ -match ' https://vcenter\.' -and $_ -notmatch 'skip=False$' }) | Should -BeNullOrEmpty -Because '-VerifyVCenterCertificate: trusted certificates only for the vCenter calls'
        @($tls2 | Where-Object { $_ -notmatch ' https://vcenter\.' -and $_ -notmatch 'skip=True$' }) | Should -BeNullOrEmpty -Because '-SkipCertificateCheck governs the calls to the appliances'
        # Without a vCenter credential check 1 is not run and nothing is said about the vCenter certificate.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeD -Arguments $v.Replace(' -VCenterCredential $vc', '') -WorkingDirectory $script:Work
        ($r3.Output -replace '\s+', ' ') | Should -Not -Match 'vCenter certificate not verified'
        $r3.Output | Should -Match '\[not run\] 1\. VM in vCenter'
    }
    It 'Windows: with -ThrottleLimit 2 and every prompt answered, the children run in separate windows, each transcript carries its child output, the verdicts and the verifications follow in the console (0.8.15)' -Skip:(-not $IsWindows) {
        # Two console windows open on the desktop for the stand-in package (the default of -ThrottleLimit on Windows).
        # 0.11.20: a stand-in package of its own. The stub vCenter holds a replacement once its package folder has its
        # log-<name>.txt, so the package of the tests above (which deployed UAG3DEPLOY) made the name taken and the dry
        # run refused the row. This test runs on Windows alone.
        $pkg5 = Join-Path $script:Work 'fakepkg-win'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg5 -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg5 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $prelude5 = $script:Prelude + "`n`$global:FakePkg = '$pkg5'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n"
        # A folder of its own: the cycle tests below read out5 and expect no run folder before theirs.
        $out5 = Join-Path $script:Work 'out-win2'
        $args5 = "-Mode Deploy -Workbook '$($script:Work)/deploy.csv' -IniFolder '$($script:DIni)' -UagDeployScript '$pkg5/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out5' -ThrottleLimit 2"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude5 -Arguments "$args5 -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -ChildTimeoutMinutes 5" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'Children: up to 2 at a time in separate windows'
        $r.Output | Should -Match '2 child\(ren\) in separate windows, up to 2 at a time'
        $r.Output | Should -Match 'UAG3DEPLOY \(deploy-uag3\.ini\) started in its own window \(pid \d+\)'
        $r.Output | Should -Not -Match 'FAKE uagdeploy' -Because 'the child output goes to its own window and its transcript'
        $r.Output | Should -Match '\[OvfDeployed\] UAG3DEPLOY'
        $r.Output | Should -Match '\[FAILED\] UAGFAIL: exit code 0 but no "UAG virtual appliance <name>\s+deployed\s+successfully" line'
        $r.Output | Should -Match '\[verified\] UAG3DEPLOY'
        $run = Get-ChildItem (Join-Path $out5 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $t = Get-Content (Join-Path $run.FullName 'deploy' 'UAG3' 'UAG3DEPLOY.transcript.txt') -Raw
        $t | Should -Match 'FAKE uagdeploy: ini=\S*UAG3DEPLOY\.launch\.ini ceipEnabled=false rootPwdLen=9 adminPwdLen=14 awTG=True'
        $t | Should -Match 'RAW TARGET: vi://administrator%40vsphere.local:\*\*\*\*\*\*\*\*@vcenter.example.test/'
        (Get-Content (Join-Path $run.FullName 'state' 'UAG3.json') -Raw | ConvertFrom-Json).state | Should -Be 'verified'
        @(Get-ChildItem $run.FullName -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'VcPw1234%21', 'UemPw1234') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Deploy into service (0.11.2)' {
    BeforeAll {
        # A stand-in package of its own, and an INI which boots quiesced.
        $script:Pkg3 = Join-Path $script:Work 'fakepkg-svc'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg3 -Recurse
        [IO.File]::WriteAllText((Join-Path $script:Pkg3 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:SIni = Join-Path $script:Work 'sini'
        $null = New-Item -ItemType Directory -Path $script:SIni -Force
        [IO.File]::WriteAllText((Join-Path $script:SIni 'svc-uag3.ini'), $script:DeployIniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'svc.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName`nuag1-adm.example.test,UAG3,Prod,9443,svc-uag3.ini,Y,,,1,,UAG3DEPLOY`n")
        # The stores of the new appliance start quiesced in every process (the appliance honors the INI,
        # and stays quiesced until something un-quiesces it).
        $quiesced = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
'@
        $script:PreludeSActive = $script:Prelude + "`n`$global:FakePkg = '$($script:Pkg3)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n"
        $script:PreludeS = $script:PreludeSActive + $quiesced + "`n"
        $script:Out6 = Join-Path $script:Work 'out-svc'
        $script:SArgs = "-Mode Deploy -Workbook '$($script:Work)/svc.csv' -IniFolder '$($script:SIni)' -UagDeployScript '$($script:Pkg3)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1"
        $script:SPw = "-VCenterCredential `$vc -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -CutoverWaitSeconds 30"
    }
    It 'without the switch a run ends verified and quiesced, changes no quiesce state, and prints the command which finishes it' {
        # A dry run first, with -StayQuiesced: its plan says so, and nothing is asked or written.
        $d = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeS -Arguments "$($script:SArgs) -OutputRoot '$($script:Out6)' -VCenterCredential `$vc -StayQuiesced" -WorkingDirectory $script:Work
        ($d.Output -replace '\s+', ' ') | Should -Match 'then each stays quiesced, out of service \(-StayQuiesced\), until it is un-quiesced: a -Resume of this run with -IntoService does it\.'
        Test-Path (Join-Path $script:Out6 'runs') | Should -BeFalse
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeS -Arguments "$($script:SArgs) -OutputRoot '$($script:Out6)' $($script:SPw) -Apply -Force; `$global:Calls | Out-File '$($script:Work)/calls-s1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'quiesceMode=true rows boot quiesced by design: the verification expects 503 from the health URL; then each stays quiesced, out of service, unless -IntoService is given \(an apply on a console asks once\)\.'
        $flat | Should -Not -Match 'Put each new appliance into service once it is verified\?' -Because 'with nobody to ask nothing is asked'
        $flat | Should -Match '\[ok\] 5\. quiesce mode: quiesceMode=true as intended'
        $flat | Should -Match '\[verified\] UAG3DEPLOY'
        $flat | Should -Not -Match '\[in service\]'
        $flat | Should -Match 'Rows: 1 of 1 verified \(done\), 1 of them still quiesced \(out of service\)\.'
        $flat | Should -Match 'Next: 1 appliance\(s\) verified and still quiesced, so out of service: UAG3DEPLOY\. To put it into service \(un-quiesce, 200 on the health URL, the seven checks once more\):'
        $run = Get-ChildItem (Join-Path $script:Out6 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $script:SvcRun = $run.FullName
        $flat | Should -Match ("-Resume '?" + [regex]::Escape($script:SvcRun) + "'? .*-IntoService -Apply") -Because 'the command is typed out, the switch before -Apply'
        $flat | Should -Not -Match '(?i)temporary credentials'
        $m = Get-Content (Join-Path $script:SvcRun 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.IntoService | Should -BeFalse; $m.parameters.StayQuiesced | Should -BeFalse
        [int]$m.parameters.CutoverWaitSeconds | Should -Be 30
        $calls = Get-Content (Join-Path $script:Work 'calls-s1.txt')
        @($calls | Where-Object { $_ -match '^PUT ' }).Count | Should -Be 0 -Because 'a Deploy without the switch changes nothing on the appliance'
        $s3 = Get-Content (Join-Path $script:SvcRun 'state' 'UAG3.json') -Raw | ConvertFrom-Json
        $s3.state | Should -Be 'verified'; $s3.steps.PSObject.Properties['service'] | Should -BeNullOrEmpty
    }
    It 'the resume with -IntoService puts the verified appliance into service: no child, no second verification first, one PUT, the seven checks in service, and no root or UEM password' {
        # The command as the run before printed it, plus what a person would be asked for: the
        # vCenter credential (check 1) and the admin password of the new appliance (its local admin is on).
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeS -Arguments "-Resume '$($script:SvcRun)' -IntoService -Apply -Force -VCenterCredential `$vc -AdminPassword `$admin; `$global:Calls | Out-File '$($script:Work)/calls-s2.txt'; `$global:Store['sys1'] | Out-File '$($script:Work)/sys1-s2.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Name So far Continues at -+ -+ -+ UAG3 verified, not in service into service'
        $flat | Should -Match 'About to CONTINUE the run started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \(1 UAG VM\(s\); 0 in service\): - UAG3DEPLOY Left for this resume: - puts 1 appliance INTO SERVICE \(un-quiesce\) \(UAG3DEPLOY\)'
        $flat | Should -Match 'no deployment is left in this run, so no root and no UEM password is asked for'
        $flat | Should -Match '\[resume\] UAG3: verified earlier in this run; it goes into service now'
        $flat | Should -Match '\[1/1\] UAG3\s+into service'
        $flat | Should -Not -Match 'FAKE uagdeploy' -Because 'nothing is deployed again'
        $flat | Should -Not -Match 'waiting for the admin API' -Because 'the appliance is not verified a second time first'
        $flat | Should -Match 'into service: un-quiesce UAG3DEPLOY and require 200 on https://192\.0\.2\.30/favicon\.ico within 30 s' -Because '-CutoverWaitSeconds comes back from the manifest'
        $flat | Should -Match 'quiesceMode set to false'
        # 0.11.4: the write is printed before the settle wait it starts, not below its lines.
        $flat.IndexOf('quiesceMode set to false') | Should -BeLessThan $flat.IndexOf('Waiting for the appliance to settle') -Because $r.Output
        $flat.IndexOf('Waiting for the appliance to settle') | Should -BeLessThan $flat.IndexOf('answered 200 after')
        # 0.11.4: no child is left to run, so the plan says nothing about children or their prompts.
        $flat | Should -Not -Match 'Children:'
        $flat | Should -Not -Match 'separate windows'
        $flat | Should -Match 'quiesceMode false \(in service expected, whatever the INI says\)'
        $flat | Should -Match '\[ok\] 5\. quiesce mode: quiesceMode=false as intended'
        $flat | Should -Match '\[ok\] 6\. health URL: https://192\.0\.2\.30/favicon\.ico answered 200 \(in service\)'
        $flat | Should -Match '\[ok\] 7\. configuration against the INI'
        $flat | Should -Match '\[in service\] UAG3DEPLOY'
        $flat | Should -Match 'Rows: 1 of 1 in service \(done\)\.'
        $flat | Should -Not -Match 'What failed'
        $calls = Get-Content (Join-Path $script:Work 'calls-s2.txt')
        # (the stub logs a request at the management address a second time under the name it answers as)
        @($calls | Where-Object { $_ -match '^PUT https://198\.51\.100\.30:9443/rest/v1/config/system ' }).Count | Should -Be 1 -Because 'the one write is the un-quiesce'
        @($calls | Where-Object { $_ -match '^PUT ' -and $_ -notmatch '/rest/v1/config/system ' }).Count | Should -Be 0 -Because 'nothing else is written to the appliance'
        ((Get-Content (Join-Path $script:Work 'sys1-s2.json') -Raw) | ConvertFrom-Json).quiesceMode | Should -BeFalse
        $s3 = Get-Content (Join-Path $script:SvcRun 'state' 'UAG3.json') -Raw | ConvertFrom-Json
        $s3.state | Should -Be 'verified'; $s3.steps.service.result | Should -Be 'ok'; $s3.steps.verify.result | Should -Be 'ok'
        Test-Path (Join-Path $script:SvcRun 'verify' 'UAG3' 'service' 'into-service.txt') | Should -BeTrue
        Test-Path (Join-Path $script:SvcRun 'verify' 'UAG3' 'service' 'checks.json') | Should -BeTrue
        Test-Path (Join-Path $script:SvcRun 'verify' 'UAG3' 'checks.json') | Should -BeTrue -Because 'the evidence of the first verification stays'
        (Get-Content (Join-Path $script:SvcRun 'manifest.json') -Raw | ConvertFrom-Json).parameters.IntoService | Should -BeTrue -Because 'the switch first given on a resume is kept with the run'
        $csv = Import-Csv (Join-Path $script:SvcRun 'results.csv')
        @($csv | Where-Object { $_.Step -eq 'service' }).Result | Should -Be 'ok'
        @($csv | Where-Object { $_.Step -eq 'service' }).Process | Should -Be 'this'
        @($csv | Where-Object { $_.Step -eq 'verify' }).Process | Should -Be 'earlier'
        foreach ($f in (Get-ChildItem $script:SvcRun -Recurse -File)) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'UemPw1234', 'tok-e2e') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
    }
    It 'a plain resume takes the decision back from the manifest, skips the appliance in service and asks for no password' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeSActive -Arguments "-Resume '$($script:SvcRun)' -Apply -Force; `$global:Calls | Out-File '$($script:Work)/calls-s3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'UAG3 in service nothing left'
        $flat | Should -Match 'Passwords: none is asked for; every row of the run is done\.'
        $flat | Should -Not -Match 'Children:' -Because 'a resume with no child left says nothing about children (0.11.4)'
        $flat | Should -Match 'Nothing is left: every row of the run is in service\.'
        $flat | Should -Match '\[resume\] UAG3: in service earlier in this run; skipped'
        $flat | Should -Match 'Rows: 1 of 1 in service \(done\)\.'
        @(Get-Content (Join-Path $script:Work 'calls-s3.txt') | Where-Object { $_ -match '^(PUT|POST) ' }).Count | Should -Be 0 -Because 'nothing is signed in to and nothing is changed'
    }
    It 'a fresh run with -IntoService deploys, verifies the quiesced appliance, puts it into service and checks it again' {
        # A stand-in package of its own: the stub's vCenter holds a VM once the package of a run has "deployed" it.
        $pkg4 = Join-Path $script:Work 'fakepkg-svc2'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg4 -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg4 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-svc2'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeS.Replace($script:Pkg3, $pkg4) -Arguments "$($script:SArgs.Replace($script:Pkg3, $pkg4)) -OutputRoot '$out' $($script:SPw) -IntoService -Apply -Force; `$global:Calls | Out-File '$($script:Work)/calls-s4.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'then each is put into service \(-IntoService\): un-quiesced, 200 on its health URL within 30 s, and the seven checks once more\.'
        $flat | Should -Match 'This run: - CREATES virtual machines - puts each new one INTO SERVICE after its verification \(un-quiesce\)'
        $flat | Should -Match '\[1/1\] UAG3\s+deploy, verification, into service'
        $flat | Should -Match '\[OvfDeployed\] UAG3DEPLOY.*quiesceMode=true as intended.*\[verified\] UAG3DEPLOY.*quiesceMode set to false.*quiesceMode=false as intended.*\[in service\] UAG3DEPLOY' -Because 'the order: deployed, verified as it booted, un-quiesced, checked again'
        $flat | Should -Match 'Rows: 1 of 1 in service \(done\)\.'
        $flat | Should -Match 'Next: an appliance in service answers 200 on its health URL'
        $run = Get-ChildItem (Join-Path $out 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $s3 = Get-Content (Join-Path $run.FullName 'state' 'UAG3.json') -Raw | ConvertFrom-Json
        $s3.state | Should -Be 'verified'; $s3.steps.deploy.result | Should -Be 'ok'; $s3.steps.verify.result | Should -Be 'ok'; $s3.steps.service.result | Should -Be 'ok'
        (Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json).parameters.IntoService | Should -BeTrue
        @(Import-Csv (Join-Path $run.FullName 'results.csv') | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('deploy=ok', 'verify=ok', 'service=ok')
        (Get-Content (Join-Path $run.FullName 'summary.txt') -Raw) | Should -Match 'service'
        $calls = Get-Content (Join-Path $script:Work 'calls-s4.txt')
        @($calls | Where-Object { $_ -match '^PUT https://198\.51\.100\.30:9443/rest/v1/config/system ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^PUT ' -and $_ -notmatch '/rest/v1/config/system ' }).Count | Should -Be 0
    }
    It 'on a console an apply with neither switch asks ONE question before its plan; yes puts the appliance into service and is kept with the run' {
        $pkg5 = Join-Path $script:Work 'fakepkg-svc3'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg5 -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg5 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-svc4'
        $r = Invoke-ScriptOnConsole -Prelude $script:PreludeS.Replace($script:Pkg3, $pkg5) -Arguments "$($script:SArgs.Replace($script:Pkg3, $pkg5)) -OutputRoot '$out' $($script:SPw) -Apply" -Answers @('yes', 'DEPLOY 1') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Output | Should -Not -Match '<<END>>' -Because 'every question had its answer'
        $r.Flat | Should -Match 'Into service -+ 1 appliance\(s\) boot quiesced from their INI \(UAG3\)\. Verified, each stays out of service until it is un-quiesced\.'
        $r.Flat | Should -Match 'Put each new appliance into service once it is verified\? \(yes/no\): <<yes>>'
        ([regex]::Matches($r.Flat, 'Put each new appliance into service once it is verified\?')).Count | Should -Be 1 -Because 'the question is asked once'
        $r.Flat.IndexOf('Put each new appliance into service') | Should -BeLessThan $r.Flat.IndexOf('then each is put into service (-IntoService)') -Because 'the plan states the answer'
        $r.Flat | Should -Match 'This run: - CREATES virtual machines - puts each new one INTO SERVICE after its verification \(un-quiesce\)'
        $r.Flat.IndexOf('Put each new appliance into service') | Should -BeLessThan $r.Flat.IndexOf("Type 'DEPLOY 1' to continue") -Because 'the phrase confirms a run which says what it does'
        $r.Flat | Should -Match '\[verified\] UAG3DEPLOY.*\[in service\] UAG3DEPLOY'
        $r.Flat | Should -Match 'Rows: 1 of 1 in service \(done\)\.'
        $run = Get-ChildItem (Join-Path $out 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.IntoService | Should -BeTrue -Because 'the answer is kept with the run: its resume asks nothing again'
        $m.parameters.StayQuiesced | Should -BeFalse
        (Get-Content (Join-Path $run.FullName 'console.log') -Raw) | Should -Match 'Put each new appliance into service once it is verified\?'
    }
    It 'on a console no leaves the appliance quiesced, is kept with the run, and the closing lines still name the command' {
        $pkg6 = Join-Path $script:Work 'fakepkg-svc4'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg6 -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg6 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-svc5'
        $r = Invoke-ScriptOnConsole -Prelude $script:PreludeS.Replace($script:Pkg3, $pkg6) -Arguments "$($script:SArgs.Replace($script:Pkg3, $pkg6)) -OutputRoot '$out' $($script:SPw) -Apply; `$global:Calls | Out-File '$($script:Work)/calls-s6.txt'" -Answers @('no', 'DEPLOY 1') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Flat | Should -Match 'Put each new appliance into service once it is verified\? \(yes/no\): <<no>>'
        $r.Flat | Should -Match 'then each stays quiesced, out of service \(-StayQuiesced\)'
        $r.Flat | Should -Not -Match '\[in service\]'
        $r.Flat | Should -Match 'Rows: 1 of 1 verified \(done\), 1 of them still quiesced \(out of service\)\.'
        $r.Flat | Should -Match 'To put it into service .*-IntoService -Apply'
        @(Get-Content (Join-Path $script:Work 'calls-s6.txt') | Where-Object { $_ -match '^PUT ' }).Count | Should -Be 0
        $run = Get-ChildItem (Join-Path $out 'runs') | Where-Object Name -like '*-deploy' | Select-Object -First 1
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.StayQuiesced | Should -BeTrue; $m.parameters.IntoService | Should -BeFalse
        # The command of the closing lines, on the same console: the switch wins over the no on record, and nothing is asked again.
        $r2 = Invoke-ScriptOnConsole -Prelude $script:PreludeS.Replace($script:Pkg3, $pkg6) -Arguments "-Resume '$($run.FullName)' -IntoService -Apply -VCenterCredential `$vc -AdminPassword `$admin" -Answers @('DEPLOY 1') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $r2.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r2.Flat | Should -Not -Match 'Put each new appliance into service once it is verified\?'
        $r2.Flat | Should -Match '\[in service\] UAG3DEPLOY'
        $m2 = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m2.parameters.IntoService | Should -BeTrue; $m2.parameters.StayQuiesced | Should -BeFalse -Because 'the decision of the resume replaces the one on record'
    }
    It 'Verify -InService expects the appliance in service whatever its INI says; without the switch the INI decides' {
        # The appliance is in service here; its INI says quiesceMode=true.
        $v = "-Mode Verify -Workbook '$($script:Work)/svc.csv' -IniFolder '$($script:SIni)' -OutputRoot '$($script:Work)/out-svc3' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeSActive -Arguments $v -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        ($r.Output -replace '\s+', ' ') | Should -Match '\[FAILED\] 5\. quiesce mode: quiesceMode=false, intended true'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeSActive -Arguments "$v -InService" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $flat = $r2.Output -replace '\s+', ' '
        $flat | Should -Match '\[note\] -InService: every appliance is expected in service \(quiesceMode false, 200 on its health URL\), whatever its INI says\.'
        $flat | Should -Match 'quiesceMode false \(in service expected, whatever the INI says\)'
        $flat | Should -Match '\[ok\] 5\. quiesce mode: quiesceMode=false as intended'
        $flat | Should -Match '\[ok\] 6\. health URL: https://192\.0\.2\.30/favicon\.ico answered 200 \(in service\)'
        $flat | Should -Match '\[ok\] 7\. configuration against the INI'
        # And the other way round: a quiesced appliance fails a verification which expects it in service.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeS -Arguments "$v -InService" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1 -Because $r3.Output
        ($r3.Output -replace '\s+', ' ') | Should -Match '\[FAILED\] 5\. quiesce mode: quiesceMode=true, intended false'
    }
    Context 'a VM of the name in another folder (0.11.7)' {
        BeforeAll {
            # DC Two holds Prod (group-v11) > UAG (group-v21) and Lab (group-v10). vm-9, a VM named UAG3DEPLOY
            # powered off in Lab, is not the appliance; the new UAG3DEPLOY (vm-77) goes to Prod/UAG.
            $ini = $script:DeployIniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30').Replace('quiesceMode=false', 'quiesceMode=true').Replace('DC1/host/Cluster1', 'DC%20Two/host/Cluster%20B')
            $ini = $ini.Replace("`nds=Datastore1", "`nfolder=Prod/UAG`nds=Datastore1")
            $script:EIni = Join-Path $script:Work 'eini'
            $null = New-Item -ItemType Directory -Path $script:EIni -Force
            [IO.File]::WriteAllText((Join-Path $script:EIni 'else-uag3.ini'), $ini)
            [IO.File]::WriteAllText((Join-Path $script:Work 'else.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,else-uag3.ini,Y,UAG3DEPLOY`n")
            $script:ElseVc = @'
$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) }
$global:VmNames['vm-9'] = 'UAG3DEPLOY'; $global:Power['vm-9'] = 'POWERED_OFF'; $global:VmFolderOf['vm-9'] = 'group-v10'; $global:VmFolderOf['vm-77'] = 'group-v21'
$global:Coexist = @('UAG3DEPLOY')
'@
            function New-ElsePkg([string]$Name) {
                $p = Join-Path $script:Work $Name
                Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
                [IO.File]::WriteAllText((Join-Path $p 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
                return $p
            }
            function Get-ElsePrelude([string]$Pkg, [string]$Extra = '') { return ($script:PreludeS.Replace("`$global:FakePkg = '$($script:Pkg3)'", "`$global:FakePkg = '$Pkg'") + $script:ElseVc + "`n" + $Extra + "`n") }
        }
        It 'the dry run names the VM elsewhere; -IntoService: the guard, the VM kept untouched, check 1 new since the launch, the step service by the id of the record' {
            $pkg = New-ElsePkg 'fakepkg-else1'; $out = Join-Path $script:Work 'out-else1'
            $args0 = "-Mode Deploy -Workbook '$($script:Work)/else.csv' -IniFolder '$($script:EIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out'"
            $d = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg) -Arguments "$args0 -VCenterCredential `$vc" -WorkingDirectory $script:Work
            $d.ExitCode | Should -Be 0 -Because $d.Output
            $fd = $d.Output -replace '\s+', ' '
            $fd | Should -Match 'UAG3 UAG3DEPLOY yes \(1 elsewhere\)'
            $fd | Should -Match ([regex]::Escape("'UAG3DEPLOY' is free in the folder 'Prod/UAG' of datacenter 'DC Two', the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: vm-9 (POWERED_OFF) in another folder of datacenter 'DC Two'"))
            $fd | Should -Not -MatchExactly 'REPLACES' -Because 'no VM of the folder is replaced'
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg) -Arguments "$args0 $($script:SPw) -IntoService -Apply -Force; `$global:Calls | Out-File '$($script:Work)/calls-else1.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-else1.json'" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $f = $r.Output -replace '\s+', ' '
            $f | Should -Match ([regex]::Escape("the name 'UAG3DEPLOY' is free in the folder 'Prod/UAG' of datacenter 'DC Two', the folder the new VM goes to; the VMs of the name elsewhere stay as they are: vm-9 POWERED_OFF"))
            $f | Should -Match ([regex]::Escape("the VMs of the name 'UAG3DEPLOY' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC Two') are still in vCenter as they were before the launch (vm-9)"))
            $f | Should -Match ([regex]::Escape("[ok] 1. VM in vCenter: VM 'UAG3DEPLOY' (vm-77, new since the launch) is POWERED_ON in vCenter vcenter.example.test"))
            $f | Should -Match ([regex]::Escape("[ok] 1. VM in vCenter: VM 'UAG3DEPLOY' (vm-77, the VM this run identified after its launch) is POWERED_ON in vCenter vcenter.example.test")) -Because 'the step service reads the VM by the id of the record'
            $f | Should -Match 'Rows: 1 of 1 in service \(done\)'
            $run = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
            $st = Get-Content (Join-Path $run 'state' 'UAG3.json') -Raw | ConvertFrom-Json
            $st.state | Should -Be 'verified'; $st.steps.service.result | Should -Be 'ok'; $st.steps.untouched.result | Should -Be 'ok'
            $st.nameSeen.by | Should -Be 'guard'; @($st.nameSeen.kept) | Should -Be @('vm-9'); @($st.nameSeen.ids) | Should -Be @('vm-9')
            $st.newVm.id | Should -Be 'vm-77'; $st.newVm.how | Should -Be 'new'
            (Get-Content (Join-Path $script:Work 'power-else1.json') -Raw | ConvertFrom-Json).'vm-9' | Should -Be 'POWERED_OFF'
            $calls = @(Get-Content (Join-Path $script:Work 'calls-else1.txt'))
            @($calls | Where-Object { $_ -match 'vm/vm-9/power\?' }).Count | Should -Be 0 -Because 'nothing of this run touches the VM elsewhere'
            @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/vm/vm-9\s' }).Count | Should -Be 1 -Because 'it is read by its id once, after the child'
        }
        It 'a VM kept outside the folder gone after the child: the row goes on into service, the step untouched failed, What failed names it, exit 1' {
            $pkg = New-ElsePkg 'fakepkg-else2'; $out = Join-Path $script:Work 'out-else2'
            $args0 = "-Mode Deploy -Workbook '$($script:Work)/else.csv' -IniFolder '$($script:EIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out'"
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg "`$global:GoneOnDeploy['vm-9'] = 'UAG3DEPLOY'") -Arguments "$args0 $($script:SPw) -IntoService -Apply -Force" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 1 -Because $r.Output
            $f = $r.Output -replace '\s+', ' '
            $f | Should -Match ([regex]::Escape("[FAILED] untouched: the VMs of the name 'UAG3DEPLOY' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC Two') did not stay as they were after the child: vm-9 is no longer in vCenter."))
            $f | Should -Match 'Rows: 1 of 1 in service \(done\)' -Because 'the row of the child goes on: its own chain is not stopped'
            $f | Should -Match ([regex]::Escape('UAG3: a VM kept outside the folder of its new VM is gone, changed or not readable after the child'))
            $run = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
            (Get-Content (Join-Path $run 'state' 'UAG3.json') -Raw | ConvertFrom-Json).steps.untouched.result | Should -Be 'failed'
            (Get-Content (Join-Path $run 'summary.txt') -Raw) | Should -Match ([regex]::Escape('a VM kept outside the folder of its new VM is gone, changed or not readable after the child'))
            # 0.11.7: the row is done, so nothing is offered to resume; a later process
            # of the run says nothing more about it, and its records agree with its exit code 0.
            $f | Should -Match ([regex]::Escape('Every row of the run is done, so nothing is left to resume.'))
            $f | Should -Not -MatchExactly 'To resume \('
            $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg) -Arguments "-Resume '$run' -IntoService -Apply -Force -VCenterCredential `$vc -AdminPassword `$admin" -WorkingDirectory $script:Work
            $r2.ExitCode | Should -Be 0 -Because $r2.Output
            ($r2.Output -replace '\s+', ' ') | Should -Not -Match 'kept outside the folder of its new VM'
            (Get-Content (Join-Path $run 'summary.txt') -Raw) | Should -Not -Match 'kept outside the folder of its new VM'
        }
        It 'two rows, the kept VM of the first gone after its child: the second is not launched, and the resume judges its name on the whole vCenter' {
            # UAG4 names its new VM UAG4DEPLOY, a name vm-8 holds in Lab: let through by the per-folder rule in the first process.
            $ini4 = $script:DeployIniBase.Replace('%NAME%', 'UAG4DEPLOY').Replace('%IP0%', '192.0.2.31').Replace('%IP1%', '198.51.100.31').Replace('DC1/host/Cluster1', 'DC%20Two/host/Cluster%20B').Replace("`nds=Datastore1", "`nfolder=Prod/UAG`nds=Datastore1")
            [IO.File]::WriteAllText((Join-Path $script:EIni 'else-uag4.ini'), $ini4)
            [IO.File]::WriteAllText((Join-Path $script:Work 'else2.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,else-uag3.ini,Y,UAG3DEPLOY`nuag4-adm.example.test,UAG4,Prod,9443,else-uag4.ini,Y,UAG4DEPLOY`n")
            $two = "`$global:VmNames['vm-8'] = 'UAG4DEPLOY'; `$global:Power['vm-8'] = 'POWERED_OFF'; `$global:VmFolderOf['vm-8'] = 'group-v10'; `$global:GoneOnDeploy['vm-9'] = 'UAG3DEPLOY'"
            $pkg = New-ElsePkg 'fakepkg-else3'; $out = Join-Path $script:Work 'out-else3'
            $args0 = "-Mode Deploy -Workbook '$($script:Work)/else2.csv' -IniFolder '$($script:EIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out'"
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg $two) -Arguments "$args0 $($script:SPw) -IntoService -Apply -Force" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 1 -Because $r.Output
            $f = $r.Output -replace '\s+', ' '
            $f | Should -Match 'UAG4 UAG4DEPLOY yes \(1 elsewhere\)' -Because 'the first process lets the row through'
            $f | Should -Match ([regex]::Escape('[not launched] UAG4DEPLOY: a VM kept outside the folder of an earlier new VM is gone, changed or not readable; -Resume launches it'))
            (Test-Path (Join-Path $pkg 'log-UAG4DEPLOY.txt')) | Should -BeFalse -Because 'no child ran for the second row'
            $f | Should -Match ([regex]::Escape('the resume judges every name of this run on the whole vCenter, as through 0.11.6'))
            $run = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
            $st4 = Get-Content (Join-Path $run 'state' 'UAG4.json') -Raw | ConvertFrom-Json
            $st4.steps.deploy.result | Should -Be 'skipped'
            $st4.steps.deploy.detail | Should -Match '^not launched: no further launch in this run, since a VM kept outside the folder of an earlier new VM is gone, changed or not readable'
            # The resume: the per-folder rule is closed for the run folder, so the row is refused and nothing is launched; vm-8 is a
            # VM the run kept for the row, so no switch replaces it.
            $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-ElsePrelude $pkg $two) -Arguments "-Resume '$run' $($script:SPw) -IntoService -Apply -Force" -WorkingDirectory $script:Work
            $r2.ExitCode | Should -Not -Be 0 -Because $r2.Output
            $f2 = $r2.Output -replace '\s+', ' '
            $f2 | Should -Match ([regex]::Escape('Name free: the step untouched of row UAG3 reads failed in this run folder (a VM kept outside the folder of a new VM was gone, changed or not readable after a child), so the folder of a new VM decides nothing for the rest of this run; the name of each new VM is checked in the whole vCenter, as through 0.11.6'))
            $f2 | Should -Match ([regex]::Escape("a VM named 'UAG4DEPLOY' exists in vCenter vcenter.example.test (power state POWERED_OFF); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it. This run kept it for this row (vm-8): a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, so no switch lets OVF Tool replace it, -AllowOverwrite included. Rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI)."))
            $f2 | Should -Match 'UAG4 UAG4DEPLOY no: vm-8 POWERED_OFF'
            (Test-Path (Join-Path $pkg 'log-UAG4DEPLOY.txt')) | Should -BeFalse -Because 'the resume launches nothing on the reading again'
        }
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Cycle' {
    BeforeAll {
        # A fresh stand-in package (the Deploy run above left its log in the other copy).
        $script:Pkg2 = Join-Path $script:Work 'fakepkg2'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg2 -Recurse
        [IO.File]::WriteAllText((Join-Path $script:Pkg2 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:CIni = Join-Path $script:Work 'cini'
        $null = New-Item -ItemType Directory -Path $script:CIni -Force
        # The replacement of UAG5 boots quiesced by design (quiesceMode=true); its
        # addresses are the stub's uag1 store (198.51.100.30 answers as uag1-adm).
        $base = $script:DeployIniBase
        [IO.File]::WriteAllText((Join-Path $script:CIni 'cycle-uag3.ini'), $base.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:CIni 'fail.ini'), $base.Replace('%NAME%', 'UAGFAIL').Replace('%IP0%', '192.0.2.31').Replace('%IP1%', '198.51.100.31'))
        [IO.File]::WriteAllText((Join-Path $script:CIni 'third.ini'), $base.Replace('%NAME%', 'UAGTHIRD').Replace('%IP0%', '192.0.2.33').Replace('%IP1%', '198.51.100.33'))
        # UAG5 (block 1, pair A) is replaced by UAG3DEPLOY; block 2 (pair B): UAG6's child fails, so block 3
        # (pair C, UAG7) is never attempted (0.9.0: the Pair column is a block replaced together).
        [IO.File]::WriteAllText((Join-Path $script:Work 'cycle.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName`nuag5-adm.example.test,UAG5,Prod,9443,cycle-uag3.ini,Y,,,1,A,UAG3DEPLOY`nuag6-adm.example.test,UAG6,Prod,9443,fail.ini,Y,Basic,,2,B,`nuag7-adm.example.test,UAG7,Prod,9443,third.ini,Y,,,3,C,`n")
        # The stores of the new appliance start quiesced (the appliance honors the INI).
        $quiesced = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
'@
        # The old UAG6 carries no admin SAML here, as its replacement's INI: since 0.10.1 a cycle with
        # -ImportAfterDeploy refuses a row whose export and INI disagree on admin SAML right after the
        # export, and these runs are about the child of UAG6 failing, not about the refusal.
        $script:Uag6NoAdminSaml = "`$a6 = `$global:Store['uag6'] | ConvertFrom-Json -Depth 100; `$a6.adminSAMLSettings.enable = `$false; `$global:Store['uag6'] = (`$a6 | ConvertTo-Json -Depth 100)"
        $script:PreludeC = $script:Prelude + "`n`$global:FakePkg = '$($script:Pkg2)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n" + $quiesced + "`n" + $script:Uag6NoAdminSaml + "`n"
        $script:Out5 = Join-Path $script:Work 'out5'
        $script:CArgs = "-Mode Cycle -Workbook '$($script:Work)/cycle.csv' -IniFolder '$($script:CIni)' -UagDeployScript '$($script:Pkg2)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Out5)' -Credential `$global:Cred -VCenterCredential `$vc"
        # Every apply and resume pins -ThrottleLimit 1 (the default on Windows is separate windows); the dry run leaves
        # it out to assert the not-given reason.
        $script:CPw = "-ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30"
        # Console lines wrap: a literal becomes a pattern tolerant of any whitespace run.
        $script:WC = { param([string]$s) return ([regex]::Escape($s) -replace '\\ ', '\s+') }
        # 0.11.20: Windows gives no platform reason (Test-UagDeployParallel).
        $script:NotWin = if ($IsWindows) { '' } else { '; separate windows need Windows' }
    }
    It 'dry run: the Deploy checks, the cycle plan in blocks and the steps per block; nothing created, nothing sent, exit 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "$($script:CArgs) -ImportAfterDeploy -RetireOld; `$global:Calls | Out-File '$($script:Work)/calls-c1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'Validation passed for 3 INI file\(s\)'
        # 0.10.7: the dry run of a cycle with the import says who is the master of the settings afterwards.
        $r.Output | Should -Match (& $script:WC '[note] -ImportAfterDeploy: after its deployment each new appliance takes the configuration of the appliance it replaces, so the import sets a setting of the INI back to the old value')
        $r.Output | Should -Match (& $script:WC 'Each row lists the settings its INI sets differently right after its export, before anything is shut down.')
        $r.Output | Should -Match (& $script:WC "Children: one after the other in this console. Why: -ThrottleLimit not given (the default keeps a cycle in this console)$($script:NotWin). Every other step runs in this console.")
        $r.Output | Should -Match (& $script:WC 'Cycle plan (3 replacements in 3 blocks; blocks one after the other, the rows of a block together):')
        $r.Output | Should -Match '1\s+1\s+1\s+UAG5\s+A\s+1\s+uag5-adm\.example\.test\s+JWT\s+UAG3DEPLOY\s+198\.51\.100\.30\s+yes'
        $r.Output | Should -Match '2\s+1\s+2\s+UAG6\s+B\s+2\s+uag6-adm\.example\.test\s+Basic\s+UAGFAIL\s+198\.51\.100\.31\s+no'
        $r.Output | Should -Match '3\s+1\s+3\s+UAG7\s+C\s+3\s+uag7-adm\.example\.test\s+JWT\s+UAGTHIRD\s+198\.51\.100\.33\s+no'
        # The blocks as a table (Block, Pair, Rows, Out of service together); side by side nothing is out of service, said once under it.
        $r.Output | Should -Match 'Block\s+Pair\s+Rows\s+Out of service together'
        $r.Output | Should -Match '(?m)^\s+1\s+A\s+UAG5\s+none\s*$'
        $r.Output | Should -Match '(?m)^\s+3\s+C\s+UAG7\s+none\s*$'
        $r.Output | Should -Match (& $script:WC "Side by side: every row of a block is replaced in its block; the old appliances keep serving until each row's cut-over.")
        $r.Output | Should -Match (& $script:WC "After its child, each row's chain runs in Seq (the sheet order inside the block; -TailOrder Finish takes the order the children finish).")
        # The steps as a numbered list, one per line, the name in a left column and its remark beside it.
        $r.Output | Should -Match ((& $script:WC 'Steps per block: 1. export old, each row') + '\s+' + (& $script:WC "2. uagdeploy child in this console; the old appliances keep serving until each row's cut-over") + '\s+' +
                                   (& $script:WC 'Then per row in this console, in Seq: 3. verify 4. import the export into the new appliance 5. second verification 6. cut-over by quiesce new 200, then old 503, 300 s each 7. retirement checklist'))
        $r.Output | Should -Match '(?m)^    1\. export                old, each row$'
        $r.Output | Should -Match '(?m)^    6\. cut-over by quiesce   new 200, then old 503, 300 s each$'
        $r.Output | Should -Match (& $script:WC 'Next block only when every row of the block is done; a row stopped for review or needing action stops the run; a failed row stops it unless -ContinueOnError.')
        $r.Output | Should -Match (& $script:WC 'Never in this run: - the old VM powered off or deleted - the old appliance quiesced before the new one answers 200')
        $r.Output | Should -Match 'quiesceMode=true rows boot quiesced by design: both verifications expect 503'
        $r.Output | Should -Match 'DRY RUN: nothing was created, nothing was sent to any appliance'
        $r.Output | Should -Not -Match 'FAKE uagdeploy'
        $calls = Get-Content (Join-Path $script:Work 'calls-c1.txt')
        @($calls | Where-Object { $_ -match '^(PUT|POST .*jwt)' }).Count | Should -Be 0
        @($calls | Where-Object { $_ -match 'uag5-adm|uag6-adm|uag7-adm' }).Count | Should -Be 0 -Because 'the old appliances are not contacted before -Apply'
        Test-Path (Join-Path $script:Out5 'runs') | Should -BeFalse
    }
    It 'refuses a replacement at the Fqdn of the old appliance and names the Cycle switches outside Cycle' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'cycle-bad.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`n198.51.100.30,UAG5,Prod,9443,cycle-uag3.ini,Y,UAG3DEPLOY`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Mode Cycle -Workbook '$($script:Work)/cycle-bad.csv' -IniFolder '$($script:CIni)' -UagDeployScript '$($script:Pkg2)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Out5)' -Credential `$global:Cred -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "management\s+address\s+198\.51\.100\.30\s+equals\s+the\s+Fqdn\s+of\s+the\s+appliance\s+being\s+replaced"
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Workbook '$($script:Work)/uags.csv' -Environment Nowhere -OutputRoot '$($script:Work)/out2' -ImportAfterDeploy -ManualCutover -RetireOld -CutoverWaitSeconds 60" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 2
        foreach ($sw in '-ImportAfterDeploy', '-ManualCutover', '-RetireOld', '-CutoverWaitSeconds') { $r2.Output | Should -Match "\[ignored\] $sw`: a Cycle switch" }
    }
    It 'applies: export, deploy and verify, import into the new appliance, second verification, the cut-over in order, the checklist; block 2 fails and stops the run, block 3 is not attempted; exit 1' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "$($script:CArgs) -ImportAfterDeploy -RetireOld -Apply -Force $($script:CPw) -AuditLog '$($script:Work)/logs/' -ErrorLog '$($script:Work)/logs/'; `$global:Calls | Out-File '$($script:Work)/calls-c2.txt'; Save-StubStore '$($script:Work)/store-c2.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match (& $script:WC "Children: one after the other in this console. Why: -ThrottleLimit 1$($script:NotWin). Every other step runs in this console.")
        $r.Output | Should -Match ((& $script:WC 'Block 1 of 3 (pair A): UAG5') + '\s+-+\s+' + (& $script:WC 'Children: one after the other in this console'))
        $r.Output | Should -Match (& $script:WC '[1/3] UAG5 export (block 1, 1 of 1) export of the appliance being replaced (uag5-adm.example.test:9443)')
        $r.Output | Should -Match (& $script:WC '[1/3] UAG5 deploy UAG3DEPLOY in this console (uagdeploy.ps1 from')
        $r.Output | Should -Match (& $script:WC '[1/3] UAG5 verification verification of UAG3DEPLOY at 198.51.100.30:9443')
        $r.Output | Should -Match (& $script:WC 'Block 1 done: 1 in service, 0 failed, 0 for review, 0 needing action, 0 not attempted (')
        $r.Output | Should -Match 'release\s+of\s+the\s+appliance\s+being\s+replaced:\s+26\.09\.0;\s+the\s+OVA\s+of\s+its\s+replacement:\s+26\.09'
        # 0.10.7: right after the export, what the import will set back to the old appliance's value; the file holds every key.
        $r.Output | Should -Match 'the\s+import\s+after\s+the\s+deployment(:\s+the\s+INI\s+of\s+the\s+replacement\s+and\s+the\s+export\s+agree|\s+sets\s+\d+\s+of\s+the\s+\d+\s+setting\(s\)\s+compared)'
        $r.Output | Should -Match '(?s)\[1/3\]\s+UAG5\s+export.*the\s+import\s+after\s+the\s+deployment.*\[1/3\]\s+UAG5\s+deploy' -Because 'the list stands between the export and the deployment'
        $r.Output | Should -Match '\[OvfDeployed\] UAG3DEPLOY'
        $r.Output | Should -Match '\[ok\] 5\. quiesce mode: quiesceMode=true as intended'
        $r.Output | Should -Match '\[ok\] 6\. health URL: https://192\.0\.2\.30/favicon\.ico answered 503 \(quiesced'
        $r.Output | Should -Match '(?m)^\s*\[verified\] UAG3DEPLOY\s*$' -Because 'the first verification'
        $r.Output | Should -Match 'import\s+of\s+the\s+export\s+into\s+the\s+new\s+appliance\s+\(198\.51\.100\.30\):\s+uagName\s+UAG3,\s+quiesceMode\s+true\s+kept\s+until\s+the\s+cut-over,\s+the\s+network\s+block\s+the\s+new\s+appliance''s\s+own;\s+allowedHostHeaderValues\s+extended\s+to\s+uag3-adm\.example\.test,\s+uag3\.example\.test,\s+198\.51\.100\.30'
        $r.Output | Should -Match 'second\s+verification:\s+the\s+enabled\s+services\s+of\s+the\s+live\s+configuration\s+RUNNING\s+\(VIEW,\s+WEB_REVERSE_PROXY,\s+TUNNEL_GATEWAY,\s+SEG\);\s+release\s+26\.09\.0\s+from\s+the\s+OVA;\s+quiesceMode\s+true\s+as\s+intended'
        $r.Output | Should -Match '\[ok\] 4\. edge services: VIEW=RUNNING WEB_REVERSE_PROXY=RUNNING\s+TUNNEL_GATEWAY=RUNNING SEG=RUNNING'
        # 0.10.3: check 7 of the second verification says why it is not run (it read 'no IniFile on the row' for a row which has one).
        $r.Output | Should -Match (& $script:WC "[not run] 7. configuration against the INI: not compared after an import (the live configuration is the export's; the import's read-back is its comparison)")
        $r.Output | Should -Not -Match 'no IniFile on the row'
        $r.Output | Should -Match '\[verified\] UAG3DEPLOY with its imported configuration'
        $r.Output | Should -Match 'cut-over:\s+un-quiesce\s+UAG3DEPLOY\s+and\s+require\s+200\s+on\s+https://192\.0\.2\.30/favicon\.ico,\s+then\s+quiesce\s+uag5-adm\.example\.test\s+and\s+require\s+503\s+on\s+https://192\.0\.2\.50/favicon\.ico'
        $r.Output | Should -Match 'new appliance: quiesceMode set to false[\s\S]*answered\s+200\s+after\s+\d+\s+s\s+\(in\s+service\)[\s\S]*old appliance: quiesceMode set to true[\s\S]*answered\s+503\s+after\s+\d+\s+s\s+\(out\s+of\s+the\s+pool\)'
        $r.Output | Should -Match '\[done\] UAG5: traffic moved: the new appliance answers 200, the old one 503'
        $r.Output | Should -Match 'Retirement\s+checklist\s+for\s+the\s+replaced\s+appliance\s+UAG5\s+\(uag5-adm\.example\.test,\s+192\.0\.2\.50,\s+198\.51\.100\.50\)'
        $r.Output | Should -Match ((& $script:WC 'Block 2 of 3 (pair B): UAG6') + '\s+-+\s+' + (& $script:WC 'Children: one after the other in this console'))
        $r.Output | Should -Match (& $script:WC '[2/3] UAG6 export (block 2, 1 of 1) export of the appliance being replaced (uag6-adm.example.test:9443)')
        $r.Output | Should -Match (& $script:WC '[2/3] UAG6: [FAILED] UAGFAIL:')
        $r.Output | Should -Match (& $script:WC 'Block 2 done: 0 in service, 1 failed, 0 for review, 0 needing action, 0 not attempted (')
        $r.Output | Should -Match (& $script:WC 'block 2 stops the run at UAG6 (failed); the later blocks are not attempted (-ContinueOnError would go on after a failed row)')
        $r.Output | Should -Match (& $script:WC '[3/3] UAG7: not attempted; block 3 not attempted: block 2 stopped the run at UAG6 (failed); -Resume picks up here')
        $r.Output | Should -Not -Match 'uag7-adm\.example\.test:9443\)' -Because 'a row of a block after the stop is never exported'
        # 0.10.3: the closing line follows the result: one row of three is in service.
        $r.Output | Should -Match (& $script:WC 'Next: the appliances replaced by the 1 row in service are quiesced (503) and still running')
        $r.Output | Should -Match (& $script:WC 'Rows: 1 of 3 in service (done); 2 not done (failed, for review, needing action or not attempted).')
        $r.Output | Should -Match 'ACTION FOR THE vCENTER ADMINISTRATORS: automatic startup of VMs'
        $r.Output | Should -Match '\| UAG5\s+\| UAG3DEPLOY\s+\|' -Because 'the done row names the old VM (Name) and the new VM'
        $r.Output | Should -Not -Match '\| UAG6\s+\|' -Because 'a failed row is not listed'
        $run = Get-ChildItem (Join-Path $script:Out5 'runs') | Where-Object Name -like '*-cycle' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        $script:CycleRun = $run.FullName
        $s5 = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $s5.state | Should -Be 'done'
        foreach ($step in 'export', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $s5.steps.$step.result | Should -Be 'ok' -Because $step }
        $s5.oldIdentity.UagName | Should -Be 'UAG5'; $s5.oldIdentity.Ip0 | Should -Be '192.0.2.50'
        $s5.identity.UagName | Should -Be 'UAG3'; $s5.identity.Ip0 | Should -Be '192.0.2.30' -Because 'identity follows the new appliance after the deploy'
        $s5.release.before | Should -Be '26.09.0'; $s5.release.ova | Should -Be '26.09.0'
        $s5.quiesce.intended | Should -BeTrue; $s5.quiesce.cleared | Should -BeTrue; $s5.quiesce.oldQuiesced | Should -BeTrue
        $s5.adminSaml.imported | Should -BeFalse
        $s6 = Get-Content (Join-Path $run.FullName 'state' 'UAG6.json') -Raw | ConvertFrom-Json
        $s6.state | Should -Be 'failed'; $s6.steps.export.result | Should -Be 'ok'; $s6.steps.deploy.result | Should -Be 'failed'
        $s7 = Get-Content (Join-Path $run.FullName 'state' 'UAG7.json') -Raw | ConvertFrom-Json
        $s7.state | Should -Be 'pending'; $s7.steps.cycle.result | Should -Be 'pending'
        $s7.steps.cycle.detail | Should -Match 'block 3 not attempted: block 2 stopped the run at UAG6 \(failed\); -Resume picks up here'
        $m5 = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m5.version | Should -Be ([regex]::Match([IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1')), "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value); $m5.parameters.ThrottleLimitBound | Should -BeTrue; $m5.parameters.Windows | Should -BeFalse; $m5.parameters.TailOrder | Should -Be 'Seq'
        @($m5.parameters.Blocks | ForEach-Object { "$($_.index):$($_.key):$(@($_.members) -join ',')" }) | Should -Be @('1:pair A:UAG5', '2:pair B:UAG6', '3:pair C:UAG7')
        (Get-Content (Join-Path $run.FullName 'run.log') -Raw) | Should -Match 'cycle block 3 NOT-ATTEMPTED after block 2 \(UAG6 failed\)'
        (Get-Content (Join-Path $run.FullName 'run.log') -Raw) | Should -Match 'end outcome=PARTIAL ok=\d+ failed=\d+ review=0 action=0 notAttempted=1'
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        @($csv | Where-Object Name -eq 'UAG5' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'deploy:ok', 'verify:ok', 'import:ok', 'verify2:ok', 'cutover:ok')
        @($csv | Where-Object Name -eq 'UAG6' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'deploy:failed')
        @($csv | Where-Object Name -eq 'UAG7' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('cycle:notAttempted')
        Test-Path (Join-Path $run.FullName 'export' 'UAG5') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'verify' 'UAG5' 'checks.json') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'verify' 'UAG5' 'second' 'checks.json') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'verify' 'UAG5' 'cutover.txt') | Should -BeTrue
        Test-Path (Join-Path $run.FullName 'import' 'UAG5' 'backup') | Should -BeTrue
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.ImportAfterDeploy | Should -BeTrue; $m.parameters.RetireOld | Should -BeTrue; $m.parameters.ManualCutover | Should -BeFalse; $m.parameters.CutoverWaitSeconds | Should -Be 30
        # The stores: the new appliance carries the old configuration under its own network block, in service; the old one is quiesced and otherwise untouched.
        $store = Get-Content (Join-Path $script:Work 'store-c2.json') -Raw | ConvertFrom-Json
        $new = $store.uag1 | ConvertFrom-Json -Depth 100
        $new.systemSettings.uagName | Should -Be 'UAG3'; $new.generalSettings.ip0 | Should -Be '192.0.2.30'; $new.generalSettings.ip1 | Should -Be '198.51.100.30'
        @($new.systemSettings.allowedHostHeaderValues) | Should -Be @('uag3-adm.example.test', 'uag3.example.test', '198.51.100.30')
        ($store.sys1 | ConvertFrom-Json).quiesceMode | Should -BeFalse
        ($store.sys5 | ConvertFrom-Json).quiesceMode | Should -BeTrue
        ($store.uag5 | ConvertFrom-Json -Depth 100).systemSettings.uagName | Should -Be 'UAG5'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-c2.txt'))
        @($calls | Where-Object { $_ -match '^PUT https://uag5-adm[^ ]*/rest/v1/config/settings' }).Count | Should -Be 0 -Because 'the old appliance is never imported into'
        @($calls | Where-Object { $_ -match '^PUT https://uag6-adm' }).Count | Should -Be 0
        $lastNewSys = ($calls | Select-String -Pattern '^PUT https://(uag1-adm|198\.51\.100\.30)[^ ]*/rest/v1/config/system' | Select-Object -Last 1).LineNumber
        $oldSys = ($calls | Select-String -Pattern '^PUT https://uag5-adm[^ ]*/rest/v1/config/system' | Select-Object -First 1).LineNumber
        $new200 = ($calls | Select-String -Pattern '^GET https://192\.0\.2\.30/favicon\.ico' | Select-Object -Last 1).LineNumber
        $old503 = ($calls | Select-String -Pattern '^GET https://192\.0\.2\.50/favicon\.ico' | Select-Object -First 1).LineNumber
        $lastNewSys | Should -BeLessThan $new200
        $new200 | Should -BeLessThan $oldSys -Because 'the old appliance is quiesced only after the new one answered 200'
        $oldSys | Should -BeLessThan $old503
        @($calls | Where-Object { $_ -match '^PUT https://uag5-adm[^ ]*/rest/v1/config/system' }).Count | Should -Be 1
        foreach ($f in (Get-ChildItem $script:Work -Recurse -File | Where-Object { $_.Name -notlike 'calls*.txt' })) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'VcPw1234%21', 'UemPw1234', 'tok-e2e') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
    }
    It 'resumes the run: the done row skipped with one line, the failed block deployed again and stopped again, the switches from the manifest' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$($script:CycleRun)' -NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:CPw); `$global:Calls | Out-File '$($script:Work)/calls-c3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match (& $script:WC '[resume] UAG5: done earlier in this run')
        $r.Output | Should -Not -Match 'cut-over done earlier in this run' -Because 'a done row prints one line, not the five per-step lines of 0.8.x'
        # 0.10.3: the plan and the confirmation of a resume describe the rest of the run, side by side too.
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Resume: where each row stands and where this resume continues it, from the state files of the run: Name So far Continues at -+ -+ -+ UAG5 cut over nothing left UAG6 deploy failed deploy UAG7 not started export'
        $r.Output | Should -Match '(?m)^\s+1\s+A\s+UAG5\s+done\s*$' -Because 'a block whose rows are all done reads done'
        $r.Output | Should -Match '(?m)^\s+2\s+B\s+UAG6\s+none\s*$'
        $flat | Should -Match 'About to CONTINUE the run started \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \(3 appliances in 3 blocks, the largest holds 1 row; 1 done\): uag5-adm\.example\.test -> UAG3DEPLOY \(done\) uag6-adm\.example\.test -> UAGFAIL uag7-adm\.example\.test -> UAGTHIRD Left for this resume: - CREATES 2 virtual machines \(UAGFAIL, UAGTHIRD\) - IMPORTS the saved configuration into 2 new appliances \(UAGFAIL, UAGTHIRD\) - MOVES TRAFFIC by quiesce for 2 rows \(UAG6, UAG7\)'
        $flat | Should -Not -Match 'About to REPLACE 3 appliances'
        $flat | Should -Not -Match 'SHUTS DOWN' -Because 'side by side nothing is shut down, on a resume as on a fresh run'
        $r.Output | Should -Match 'retirement checklist' -Because '-RetireOld comes back from the manifest (the steps line names it)'
        $r.Output | Should -Match '\[2/3\]\s+UAG6\s+export\s+\(block\s+2,\s+1\s+of\s+1\)[\s\S]*\[resume\]\s+export\s+done\s+earlier[\s\S]*\[FAILED\]\s+UAGFAIL[\s\S]*\[3/3\]\s+UAG7:\s+not\s+attempted'
        $csv3 = Import-Csv (Join-Path $script:CycleRun 'results.csv')
        @($csv3 | Where-Object { $_.Name -eq 'UAG5' -and $_.Process -eq 'this' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('cycle:skipped') -Because 'the done row adds one cycle skipped row on a resume'
        # 0.10.3: the results are the whole run. The steps of the first process are rows too, read from the state file and marked earlier.
        @($csv3 | Where-Object { $_.Name -eq 'UAG5' -and $_.Process -eq 'earlier' } | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'deploy:ok', 'verify:ok', 'import:ok', 'verify2:ok', 'cutover:ok')
        $calls = @(Get-Content (Join-Path $script:Work 'calls-c3.txt'))
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG3DEPLOY\s' }).Count | Should -Be 0 -Because 'a row whose deploy step is ok is left out of the lookup'
        @($calls | Where-Object { $_ -match '^PUT ' }).Count | Should -Be 0 -Because 'nothing is sent again'
        @($calls | Where-Object { $_ -match 'uag5-adm|198\.51\.100\.30' }).Count | Should -Be 0 -Because 'the done row is not touched'
        (Get-Content (Join-Path $script:CycleRun 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'done'
        @(Get-ChildItem (Join-Path $script:Out5 'runs')).Count | Should -Be 1
    }
    It 'leaves both quiesce states alone with -ManualCutover and records the hand-over' {
        $out6 = Join-Path $script:Work 'out6'
        $pkg3 = Join-Path $script:Work 'fakepkg3'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg3 -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg3 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $prelude = $script:PreludeC.Replace("`$global:FakePkg = '$($script:Pkg2)'", "`$global:FakePkg = '$pkg3'")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$($script:CArgs.Replace($script:Out5, $out6).Replace($script:Pkg2, $pkg3)) -Only UAG5 -ManualCutover -Apply -Force $($script:CPw); Save-StubStore '$($script:Work)/store-c4.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match '\[ignored\] -CutoverWaitSeconds: -ManualCutover moves no traffic'
        $r.Output | Should -Match 'without\s+-ImportAfterDeploy\s+the\s+new\s+appliance\s+keeps\s+the\s+configuration\s+of\s+its\s+INI\s+only'
        $r.Output | Should -Match 'cut-over\s+left\s+to\s+the\s+operator\s+\(-ManualCutover\):\s+the\s+new\s+appliance\s+is\s+quiesced=true,\s+the\s+old\s+appliance\s+untouched'
        $r.Output | Should -Match 'Next: the replaced appliances are untouched; move the pool by hand'
        $store = Get-Content (Join-Path $script:Work 'store-c4.json') -Raw | ConvertFrom-Json
        ($store.sys1 | ConvertFrom-Json).quiesceMode | Should -BeTrue
        ($store.sys5 | ConvertFrom-Json).quiesceMode | Should -BeFalse
        ($store.uag1 | ConvertFrom-Json -Depth 100).systemSettings.uagName | Should -Be 'UAG3' -Because 'no import: the new appliance keeps its INI configuration'
        $run = Get-ChildItem (Join-Path $out6 'runs') | Select-Object -First 1
        $s5 = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $s5.state | Should -Be 'done'; $s5.steps.PSObject.Properties['import'] | Should -BeNullOrEmpty; $s5.steps.verify2.result | Should -Be 'ok'; $s5.steps.cutover.result | Should -Be 'ok'
        $s5.quiesce.cleared | Should -BeFalse; $s5.quiesce.oldQuiesced | Should -BeFalse
    }
    It 'resumes a row carrying child evidence (0.9.0): the pre-flight lookup leaves it out and Resolve-UagInterruptedChild judges it; another machine''s child is left alone' {
        # A copy of the cycle run folder per case, with the UAG6 state (and once the manifest) planted.
        $script:PlantRun = {
            param([string]$Tag, [scriptblock]$EditState, [scriptblock]$EditManifest)
            $copy = Join-Path $script:Work "plant-$Tag"
            Copy-Item -LiteralPath $script:CycleRun -Destination $copy -Recurse; Protect-TestRunFolder -Path $copy
            $sp = Join-Path $copy 'state' 'UAG6.json'
            $s = Get-Content $sp -Raw | ConvertFrom-Json -Depth 20
            if ($EditState) { & $EditState $s }
            [IO.File]::WriteAllText($sp, ($s | ConvertTo-Json -Depth 20))
            if ($EditManifest) { $mp = Join-Path $copy 'manifest.json'; $m = Get-Content $mp -Raw | ConvertFrom-Json -Depth 20; & $EditManifest $m; [IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 20)) }
            return $copy
        }
        $script:ResumeArgs = "-NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:CPw)"
        $running = { param($s, [int]$ProcId, [string]$StartedAt) $s.state = 'exported'; $s.steps.deploy.result = 'running'; $s.steps.deploy.at = (Get-Date).ToString('o'); $s.steps.deploy.detail = 'launch pending'
                     $s | Add-Member -NotePropertyName child -NotePropertyValue ([pscustomobject]@{ pid = $ProcId; startedAt = $StartedAt; timedOut = $false }) -Force }
        # 1. deploy running with pid 0 (a parent killed around the launch): judged from the transcript, failed, the row left out of the lookup.
        $copy1 = & $script:PlantRun 'running0' { param($s) & $running $s 0 ((Get-Date).AddMinutes(-20).ToString('o')) }
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy1' $($script:ResumeArgs); `$global:Calls | Out-File '$($script:Work)/calls-p1.txt'" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 1
        $r1.Output | Should -Match (& $script:WC '[2/3] UAG6: the child (pid 0) of an interrupted run has ended; judging its transcript')
        $r1.Output | Should -Match (& $script:WC '[2/3] UAG6: [FAILED] UAGFAIL: no "UAG virtual appliance <name> deployed successfully" line in the transcript; exit code unknown (the window closed before the parent read it) (judged after an interrupted run). Transcript:')
        $r1.Output | Should -Not -Match 'UAG6\s+UAGFAIL\s+yes' -Because 'a row carrying child evidence leaves the pre-flight lookup (no line for it in the table)'
        $r1.Output | Should -Match 'UAG7\s+UAGTHIRD\s+yes' -Because 'the fresh row is looked up: its line of the table says the name is free'
        $r1.Output | Should -Not -Match 'FAKE uagdeploy: ini=\S*UAGFAIL' -Because 'a judged-failed interrupted child is not relaunched in the same run'
        $r1.Output | Should -Match (& $script:WC '[3/3] UAG7: not attempted; block 3 not attempted: block 2 stopped the run at UAG6 (failed); -Resume picks up here')
        @(Get-Content (Join-Path $script:Work 'calls-p1.txt') | Where-Object { $_ -match 'api/vcenter/vm\?names=UAGFAIL\s' }).Count | Should -Be 1 -Because 'the judgement''s own lookup of the replacement, not the pre-flight''s'
        $s6 = Get-Content (Join-Path $copy1 'state' 'UAG6.json') -Raw | ConvertFrom-Json
        $s6.state | Should -Be 'failed'; $s6.steps.deploy.result | Should -Be 'failed'; $s6.steps.deploy.detail | Should -Match 'judged after an interrupted run'
        $s6.PSObject.Properties['restore'] | Should -BeNullOrEmpty
        # 2. deploy running with a live pid (this test host, a pwsh started when its record says): left alone, nothing judged, action needed.
        $me = Get-Process -Id $PID
        $copy2 = & $script:PlantRun 'alive' { param($s) & $running $s $PID $me.StartTime.ToString('o') }
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy2' $($script:ResumeArgs); `$global:Calls | Out-File '$($script:Work)/calls-p2.txt'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $r2.Output | Should -Match (& $script:WC "[2/3] UAG6: [action needed] the child (pid $PID) still runs; resume when its window has ended")
        $r2.Output | Should -Not -Match 'judging its transcript'
        $r2.Output | Should -Match (& $script:WC '[resume] block 1: nothing left to do') -Because 'UAG5 is done: the one-line skip is for a block of done rows'
        $r2.Output | Should -Not -Match 'block 2: nothing left to do' -Because 'an action-needed row is not done'
        $r2.Output | Should -Match (& $script:WC 'Block 2 done: 0 in service, 0 failed, 0 for review, 1 needing action, 0 not attempted') -Because 'the row leaves the block as action-needed; the summary and END line are still owed'
        (Get-Content (Join-Path $copy2 'run.log') -Raw) | Should -Match 'cycle block 2 END done=0 failed=0 review=0 action=1 notAttempted=0'
        $r2.Output | Should -Match (& $script:WC 'block 2 stops the run at UAG6 (needs action); the later blocks are not attempted')
        $r2.Output | Should -Match (& $script:WC 'Rows needing action: 1 Rows not attempted: 1')
        @(Get-Content (Join-Path $script:Work 'calls-p2.txt') | Where-Object { $_ -match 'api/vcenter/vm\?names=UAGFAIL\s' }).Count | Should -Be 0
        (Get-Content (Join-Path $copy2 'state' 'UAG6.json') -Raw | ConvertFrom-Json).steps.deploy.result | Should -Be 'running' -Because 'no state write for a row left alone'
        (Get-Content (Join-Path $copy2 'run.log') -Raw) | Should -Match 'end outcome=PARTIAL ok=\d+ failed=0 review=0 action=1 notAttempted=1'
        # 3. deploy failed with child.timedOut (the pid long gone): judged from the transcript, out of the lookup.
        $copy3 = & $script:PlantRun 'timedout' { param($s) $s.steps.deploy.at = (Get-Date).ToString('o'); $s | Add-Member -NotePropertyName child -NotePropertyValue ([pscustomobject]@{ pid = 999999; startedAt = (Get-Date).AddMinutes(-30).ToString('o'); timedOut = $true }) -Force }
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy3' $($script:ResumeArgs)" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        $r3.Output | Should -Match (& $script:WC '[2/3] UAG6: the child (pid 999999) of an interrupted run has ended; judging its transcript')
        $r3.Output | Should -Not -Match 'UAG6\s+UAGFAIL\s+yes'
        (Get-Content (Join-Path $copy3 'state' 'UAG6.json') -Raw | ConvertFrom-Json).child.timedOut | Should -BeFalse -Because 'Save-UagChildRecord rewrites the child record with the new verdict'
        # 4. A transcript newer than the deploy failed step (the parent died before the next write): judged, out of the lookup.
        $copy4 = & $script:PlantRun 'transcript' $null
        (Get-Item (Join-Path $copy4 'deploy' 'UAG6' 'UAGFAIL.transcript.txt')).LastWriteTime = (Get-Date).AddMinutes(2)
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy4' $($script:ResumeArgs)" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 1
        $r4.Output | Should -Match (& $script:WC 'the child (pid 0) of an interrupted run has ended; judging its transcript')
        $r4.Output | Should -Not -Match 'UAG6\s+UAGFAIL\s+yes'
        # 5. The child was started on another machine: left alone this run, no judgement, no power change.
        $copy5 = & $script:PlantRun 'otherhost' { param($s) & $running $s 0 ((Get-Date).AddMinutes(-20).ToString('o')) } { param($m) $m.host = 'OTHERDESK' }
        $r5 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy5' $($script:ResumeArgs); `$global:Calls | Out-File '$($script:Work)/calls-p5.txt'" -WorkingDirectory $script:Work
        $r5.ExitCode | Should -Be 1
        $r5.Output | Should -Match (& $script:WC '[2/3] UAG6: [action needed] its child was started on OTHERDESK; this machine cannot see whether it still runs; resume on OTHERDESK once its window has ended')
        $r5.Output | Should -Not -Match 'judging its transcript'
        @(Get-Content (Join-Path $script:Work 'calls-p5.txt') | Where-Object { $_ -match 'api/vcenter/vm\?names=UAGFAIL\s' }).Count | Should -Be 0
        (Get-Content (Join-Path $copy5 'state' 'UAG6.json') -Raw | ConvertFrom-Json).steps.deploy.result | Should -Be 'running'
        (Get-Content (Join-Path $copy5 'state' 'UAG7.json') -Raw | ConvertFrom-Json).steps.cycle.detail | Should -Match 'block 2 stopped the run at UAG6 \(needs action\)'
    }
    It 'resumes with the four block switches from the manifest when not given again, recomputes the path on this platform and goes on to the next block with -ContinueOnError (0.9.0)' -Skip:$IsWindows {
        # The manifest says: -ThrottleLimit 2 given, -AllowChildPrompts, -ContinueOnError, -TailOrder Finish, the windows path taken (a
        # Windows run); this resume runs on macOS or Linux without those switches, so the children stay in this console and the
        # note says so. UAG6 keeps its plain failure, so it is deployed again, fails again, and block 3 runs after it.
        $copy = & $script:PlantRun 'switches' $null { param($m) $m.parameters.ThrottleLimit = 2; $m.parameters.ThrottleLimitBound = $true; $m.parameters.ChildTimeoutMinutes = 7; $m.parameters.ChildTimeoutMinutesGiven = $true
                                                       $m.parameters.ContinueOnError = $true; $m.parameters.AllowChildPrompts = $true; $m.parameters.Windows = $true; $m.parameters.TailOrder = 'Finish' }
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy' -ChildTimeoutMinutes 9 $($script:ResumeArgs.Replace('-ThrottleLimit 1 ', ''))" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match (& $script:WC 'Children: one after the other in this console. Why: separate windows need Windows. Every other step runs in this console.') -Because 'the limit comes back bound at 2: no not-given reason, no -ThrottleLimit 1 reason'
        $r.Output | Should -Match (& $script:WC '[note] this resume runs the children in this console; the run started in separate windows. Why: separate windows need Windows')
        $r.Output | Should -Match (& $script:WC '[note] -ThrottleLimit above 1 needs Windows (separate windows); on this platform the children run one after the other')
        $r.Output | Should -Match (& $script:WC '[note] -AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run')
        $r.Output | Should -Match (& $script:WC '[note] -ChildTimeoutMinutes applies to separate windows only (Windows, -ThrottleLimit given above 1).') -Because 'the value given again is taken'
        $r.Output | Should -Match (& $script:WC "After its child, each row's chain runs in the order the children finish (-TailOrder Finish).")
        $r.Output | Should -Match (& $script:WC '[note] -TailOrder Finish: in this console the children end one after the other, so the chains run in the row order anyway.')
        $r.Output | Should -Match (& $script:WC '[note] -ContinueOnError: Cycle: the next block runs after a block with a failed row; the import inside a cycle row is unchanged')
        $r.Output | Should -Match (& $script:WC '-ContinueOnError: block 2 had a failed row (UAG6); the next block runs')
        $r.Output | Should -Match (& $script:WC '[3/3] UAG7 export (block 3, 1 of 1) export of the appliance being replaced (uag7-adm.example.test:9443)')
        $r.Output | Should -Match (& $script:WC '[FAILED] export of UAG7') -Because 'the stub knows no uag7-adm; the point is the block ran'
        $r.Output | Should -Not -Match 'block composition differs' -Because 'the selection is the manifest''s'
        (Get-Content (Join-Path $copy 'state' 'UAG7.json') -Raw | ConvertFrom-Json).steps.cycle.result | Should -Be 'attempted'
    }
    It 'resumes a run folder written before 0.9.0 with the earlier-version note and no composition warning, and warns when -Only narrows a block' {
        $copy = & $script:PlantRun 'v08' $null { param($m) $m.version = '0.8.17'; $m.parameters.PSObject.Properties.Remove('Blocks'); $m.parameters.PSObject.Properties.Remove('Windows'); $m.parameters.PSObject.Properties.Remove('ThrottleLimitBound'); $m.parameters.PSObject.Properties.Remove('AllowChildPrompts') }
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy' $($script:ResumeArgs)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match (& $script:WC '[note] the run folder was written by 0.8.17; the blocks are computed from the selected rows and the new cycle switches take their defaults')
        $r.Output | Should -Not -Match 'block composition differs'
        $r.Output | Should -Match ((& $script:WC 'Block 2 of 3 (pair B): UAG6') + '\s+-+\s+' + (& $script:WC 'Children: one after the other in this console'))
        $copy2 = & $script:PlantRun 'narrow' $null { param($m) $m.parameters.Blocks = @([pscustomobject]@{ key = 'pair A'; index = 1; members = @('UAG5') }, [pscustomobject]@{ key = 'pair B'; index = 2; members = @('UAG6', 'UAG7') }) }
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeC -Arguments "-Resume '$copy2' -Only UAG5,UAG6 $($script:ResumeArgs)" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $r2.Output | Should -Match (& $script:WC "[warn] the block composition differs from the run's manifest (block 2 lost UAG7); the recomputed blocks run")
        $r2.Output | Should -Match (& $script:WC 'row 4 [UAG7]: not named in -Only')
        $r2.Output | Should -Not -Match 'UAG7:\s+not\s+attempted' -Because 'a manifest row outside -Only is left untouched: no marker, no result row'
        @(Import-Csv (Join-Path $copy2 'results.csv') | Where-Object { $_.Name -eq 'UAG7' -and $_.Process -eq 'this' }).Count | Should -Be 0
        # 0.10.3: the results are the whole run, so the row of the first process stands, marked earlier: UAG7 is still not attempted.
        @(Import-Csv (Join-Path $copy2 'results.csv') | Where-Object Name -eq 'UAG7' | ForEach-Object { "$($_.Step):$($_.Result):$($_.Process)" }) | Should -Be @('cycle:notAttempted:earlier')
        (Get-Content (Join-Path $copy2 'state' 'UAG7.json') -Raw | ConvertFrom-Json).steps.cycle.detail | Should -Match 'block 3 not attempted: block 2 stopped the run at UAG6 \(failed\)' -Because 'the earlier marker is kept'
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace (0.8.0)' {
    BeforeAll {
        $script:Pkg4 = Join-Path $script:Work 'fakepkg4'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg4 -Recurse
        [IO.File]::WriteAllText((Join-Path $script:Pkg4 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:IIni = Join-Path $script:Work 'iini'
        $null = New-Item -ItemType Directory -Path $script:IIni -Force
        $base = $script:DeployIniBase
        # The replacements take the addresses of the appliances they replace (UAG5: .50, UAG6: .60); UAG5's boots quiesced.
        [IO.File]::WriteAllText((Join-Path $script:IIni 'inplace5.ini'), $base.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:IIni 'inplace6.ini'), $base.Replace('%NAME%', 'UAGFAIL').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:IIni 'same5.ini'), $base.Replace('%NAME%', 'UAG5').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,,,1,A,UAG5NEW,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,inplace6.ini,Y,Basic,,2,B,,UAG6`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace-same.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,same5.ini,Y,UAG5`n")
        $quiesced = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $a1.generalSettings.ip0 = '192.0.2.50'; $a1.generalSettings.ip1 = '198.51.100.50'; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
'@
        # PreludeIPSaml keeps the old UAG6 with admin SAML on (the stub's own): the refusal before any downtime.
        $script:PreludeIPSaml = $script:Prelude + "`n`$global:FakePkg = '$($script:Pkg4)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n" + $quiesced + "`n"
        $script:PreludeIP = $script:PreludeIPSaml + $script:Uag6NoAdminSaml + "`n"
        $script:Out7 = Join-Path $script:Work 'out7'
        $script:IArgs = "-Mode Cycle -Workbook '$($script:Work)/inplace.csv' -IniFolder '$($script:IIni)' -UagDeployScript '$($script:Pkg4)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Out7)' -Credential `$global:Cred -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld"
        # Every apply and resume pins -ThrottleLimit 1 (the default on Windows is separate windows); the dry runs leave
        # it out (the console path either way).
        $script:IPw = "-ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30"
        # Console lines wrap: a literal becomes a pattern tolerant of any whitespace run.
        $script:W = { param([string]$s) return ([regex]::Escape($s) -replace '\\ ', '\s+') }
        # 0.11.20: Windows gives no platform reason (Test-UagDeployParallel).
        $script:NotWin = if ($IsWindows) { '' } else { '; separate windows need Windows' }
    }
    It 'dry run: the old VMs looked up and running, the in-place plan, nothing powered off, exit 0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments "$($script:IArgs); `$global:Calls | Out-File '$($script:Work)/calls-i1.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        # The vCenter lookup as a table: the old VM with its id and its power state; what holds for every row once under it.
        $r.Output | Should -Match '(?m)^\s+Name\s+New VM\s+Name free\s+Old VM\s+Old VM state\s*$'
        $r.Output | Should -Match 'UAG5\s+UAG5NEW\s+yes\s+UAG5 \(vm-5\)\s+POWERED_ON'
        $r.Output | Should -Match 'UAG6\s+UAGFAIL\s+yes\s+UAG6 \(vm-6\)\s+POWERED_ON'
        $r.Output | Should -Match 'vCenter: vcenter\.example\.test'
        $r.Output | Should -Match (& $script:W 'Old VM: the VM of the appliance being replaced; one powered on is shut down after its export.')
        # In place as a table (Name, Old VM, New VM, Addresses); when the old VM goes down, once under it.
        $r.Output | Should -Match '(?m)^\s+Name\s+Old VM\s+New VM\s+Addresses\s*$' -Because 'a fresh run has no Now column, and the first column is headed Name (0.10.3)'
        $r.Output | Should -Not -Match '(?m)^\s+Row\s+(Old|New) VM'
        $r.Output | Should -Match 'UAG5\s+UAG5\s+UAG5NEW\s+192\.0\.2\.50, 198\.51\.100\.50'
        $r.Output | Should -Match (& $script:W 'Each old VM is shut down after its export, when the console is free; its new VM is deployed on its addresses.')
        $r.Output | Should -Match (& $script:W "Children: one after the other in this console. Why: -ThrottleLimit not given (the default keeps a cycle in this console)$($script:NotWin). Every other step runs in this console.")
        $r.Output | Should -Match (& $script:W 'Cycle plan (2 replacements in 2 blocks; blocks one after the other, the rows of a block together):')
        $r.Output | Should -Match '1\s+1\s+1\s+UAG5\s+A\s+1\s+uag5-adm\.example\.test\s+JWT\s+UAG5NEW\s+\(in place\)\s+yes' -Because 'in place the new appliance is reached at the row Fqdn (0.8.2); the table says so'
        $r.Output | Should -Match 'Block\s+Pair\s+Rows\s+Out of service together\s+About'
        $r.Output | Should -Match '(?m)^\s+1\s+A\s+UAG5\s+1 of 2\s+16 min\s*$'
        $r.Output | Should -Match '(?m)^\s+2\s+B\s+UAG6\s+1 of 2\s+16 min\s*$'
        $r.Output | Should -Match ((& $script:W 'Steps per block: 1. export old, each row 2. shutdown old, through vCenter, only when the console is free for its replacement 3. uagdeploy child in this console') + '\s+' +
                                   (& $script:W 'Then per row in this console, in Seq: 4. verify 5. import the export into the new appliance 6. second verification 7. into service un-quiesce new, 200 within 300 s 8. retirement checklist'))
        $r.Output | Should -Match (& $script:W 'Next block only when every row of the block is done; a row stopped for review or needing action stops the run; a failed row stops it unless -ContinueOnError.')
        $r.Output | Should -Match (& $script:W "Never in this run: - a VM deleted - an appliance shut down before its export completed or before the console is free for its replacement - the old VM powered on again while its replacement is powered on or while its child may still run")
        $r.Output | Should -Match 'DRY RUN: nothing was created, nothing was sent to any appliance'
        $calls = Get-Content (Join-Path $script:Work 'calls-i1.txt')
        @($calls | Where-Object { $_ -match '/power' }).Count | Should -Be 0 -Because 'the dry run reads the VM list only'
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG5\s' }).Count | Should -Be 1
    }
    It 'dry run: a replacement under the same VM name is refused, and allowed with -AllowOverwrite as a warning about the deletion' {
        $args = "-Mode Cycle -Workbook '$($script:Work)/inplace-same.csv' -IniFolder '$($script:IIni)' -UagDeployScript '$($script:Pkg4)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Out7)' -Credential `$global:Cred -VCenterCredential `$vc -InPlace"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments $args -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match (& $script:W "-InPlace under the same VM name 'UAG5': after the export and the shutdown, ovftool --overwrite DELETES the old VM and deploys the replacement under its name")
        $r.Output | Should -Match 'Pre-deployment checks failed'
        $r.Output | Should -Not -Match "a VM named 'UAG5' exists in vCenter"
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments "$args -AllowOverwrite" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0
        $r2.Output | Should -Match (& $script:W "DELETES the old VM and deploys the replacement under its name; the export under export/<Name>/ (with the previous OVA) is the rollback (-AllowOverwrite given)")
        $r2.Output | Should -Match 'DRY RUN: nothing was created'
    }
    It 'names the switches outside Cycle and refuses -InPlace with -NoVCenterCheck' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Workbook '$($script:Work)/uags.csv' -Environment Nowhere -OutputRoot '$($script:Work)/out2' -InPlace -ShutdownWaitSeconds 60 -DrainSeconds 5" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2
        $r.Output | Should -Match '\[ignored\] -InPlace: a Cycle switch'
        $r.Output | Should -Match '\[ignored\] -ShutdownWaitSeconds: a Cycle switch'
        $r.Output | Should -Match '\[ignored\] -DrainSeconds: a Cycle switch'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments "$($script:IArgs) -NoVCenterCheck" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $r2.Output | Should -Match (& $script:W "-InPlace needs the vCenter API for the shutdown of the old appliance; it cannot be combined with -NoVCenterCheck")
    }
    It 'applies: export, shutdown through vCenter, deploy on the old addresses, import, second verification, into service; the failed member restored; exit 1' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments "$($script:IArgs) -Apply -Force $($script:IPw) -AuditLog '$($script:Work)/logs-ip/' -ErrorLog '$($script:Work)/logs-ip/'; `$global:Calls | Out-File '$($script:Work)/calls-i3.txt'; Save-StubStore '$($script:Work)/store-i3.json'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-i3.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match ((& $script:W 'About to REPLACE 2 appliances in 2 blocks (the largest holds 1 row):') + '\s+' + (& $script:W 'uag5-adm.example.test -> UAG5NEW') + '\s+' + (& $script:W 'uag6-adm.example.test -> UAGFAIL'))
        $r.Output | Should -Match (& $script:W "This run: - CREATES virtual machines - SHUTS DOWN the appliances being replaced after their export - IMPORTS the saved configuration into the new ones - puts the new ones INTO SERVICE on the old addresses")
        $r.Output | Should -Match (& $script:W "Children: one after the other in this console. Why: -ThrottleLimit 1$($script:NotWin). Every other step runs in this console.")
        $r.Output | Should -Match ((& $script:W 'Block 1 of 2 (pair A): UAG5') + '\s+-+\s+' + (& $script:W 'Children: one after the other in this console'))
        $r.Output | Should -Match (& $script:W "[1/2] UAG5 export (block 1, 1 of 1) export of the appliance being replaced (uag5-adm.example.test:9443)")
        $r.Output | Should -Match (& $script:W "[1/2] UAG5 shutdown 'UAG5' through vCenter")
        $r.Output | Should -Match (& $script:W "shutdown of the appliance being replaced: VM 'UAG5' through vCenter")
        $r.Output | Should -Match (& $script:W "[1/2] UAG5 deploy UAG5NEW in this console (uagdeploy.ps1 from")
        $r.Output | Should -Match (& $script:W "[1/2] UAG5 verification verification of UAG5NEW at uag5-adm.example.test:9443")
        $r.Output | Should -Match (& $script:W "UAG5: guest shutdown requested (VMware Tools); waiting up to 30 s")
        $r.Output | Should -Match 'UAG5:\s+powered\s+off\s+after\s+\d+\s+s'
        $r.Output | Should -Match '\[OvfDeployed\] UAG5NEW'
        $r.Output | Should -Match '\[ok\] 6\. health URL: https://192\.0\.2\.50/favicon\.ico answered 503 \(quiesced'
        $r.Output | Should -Match '(?m)^\s*\[verified\] UAG5NEW\s*$'
        $r.Output | Should -Match (& $script:W "import of the export into the new appliance (uag5-adm.example.test): uagName UAG3")
        $r.Output | Should -Match '\[verified\] UAG5NEW with its imported configuration'
        $r.Output | Should -Match (& $script:W "into service: un-quiesce UAG5NEW and require 200 on https://192.0.2.50/favicon.ico (in place: the old VM 'UAG5' stays powered off)")
        $r.Output | Should -Match 'new appliance: quiesceMode set to false[\s\S]*answered 200 after \d+ s \(in\s+service\)'
        $r.Output | Should -Match (& $script:W "[done] UAG5: in service: UAG5NEW answers 200 on https://192.0.2.50/favicon.ico; the old VM 'UAG5' stays powered off as the rollback")
        $r.Output | Should -Match (& $script:W "replaced in place by UAG5NEW):")
        $r.Output | Should -Match (& $script:W "1. The old VM 'UAG5' is powered off in vCenter with its disks: it is the rollback (power UAG5NEW off, then 'UAG5' on).")
        $r.Output | Should -Match (& $script:W 'Block 1 done: 1 in service, 0 failed, 0 for review, 0 needing action, 0 not attempted (')
        $r.Output | Should -Match ((& $script:W 'Block 2 of 2 (pair B): UAG6') + '\s+-+\s+' + (& $script:W 'Children: one after the other in this console'))
        $r.Output | Should -Match (& $script:W "[2/2] UAG6 export (block 2, 1 of 1) export of the appliance being replaced (uag6-adm.example.test:9443)")
        $r.Output | Should -Match (& $script:W "shutdown of the appliance being replaced: VM 'UAG6' through vCenter")
        $r.Output | Should -Match (& $script:W '[2/2] UAG6: [FAILED] UAGFAIL:')
        $r.Output | Should -Match (& $script:W 'Block 2 done: 0 in service, 1 failed, 0 for review, 0 needing action, 0 not attempted (')
        $r.Output | Should -Match (& $script:W "the replacement 'UAGFAIL' is absent; powering 'UAG6' on again")
        $r.Output | Should -Match (& $script:W "[restored] 'UAG6' powered on again (the replacement is absent); -Resume shuts it down again and deploys")
        $r.Output | Should -Match (& $script:W "Next: the appliances replaced by the 1 row in service are powered off in vCenter (the rollback: power the new VM off, then the old one on); keep them for the soak period, then delete them by hand")
        $r.Output | Should -Match '\| UAG5\s+\| UAG5NEW\s+\|' -Because 'the startup notice names the old VM from the oldVm record and the new VM'
        $run = Get-ChildItem (Join-Path $script:Out7 'runs') | Where-Object Name -like '*-cycle' | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty
        Test-Path (Join-Path $run.FullName 'vcenter-startup-notice.txt') | Should -BeTrue
        $script:InPlaceRun = $run.FullName
        $s5 = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $s5.state | Should -Be 'done'
        foreach ($step in 'export', 'shutdown', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $s5.steps.$step.result | Should -Be 'ok' -Because $step }
        $s5.oldVm.name | Should -Be 'UAG5'; $s5.oldVm.id | Should -Be 'vm-5'; $s5.oldVm.powerStateBefore | Should -Be 'POWERED_ON'
        $s5.oldIdentity.UagName | Should -Be 'UAG5'; $s5.oldIdentity.Ip0 | Should -Be '192.0.2.50'
        $s5.quiesce.cleared | Should -BeTrue; $s5.quiesce.oldQuiesced | Should -BeFalse
        $s6 = Get-Content (Join-Path $run.FullName 'state' 'UAG6.json') -Raw | ConvertFrom-Json
        $s6.state | Should -Be 'failed'; $s6.steps.export.result | Should -Be 'ok'; $s6.steps.shutdown.result | Should -Be 'ok'; $s6.steps.deploy.result | Should -Be 'failed'; $s6.steps.restore.result | Should -Be 'ok'
        $s6.oldVm.id | Should -Be 'vm-6'
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        @($csv | Where-Object Name -eq 'UAG5' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:ok', 'deploy:ok', 'verify:ok', 'import:ok', 'verify2:ok', 'cutover:ok')
        @($csv | Where-Object Name -eq 'UAG6' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'shutdown:ok', 'deploy:failed', 'restore:ok')
        Test-Path (Join-Path $run.FullName 'verify' 'UAG5' 'cutover.txt') | Should -BeTrue
        (Get-Content (Join-Path $run.FullName 'verify' 'UAG5' 'cutover.txt') -Raw) | Should -Match 'into service \(in place\) OK'
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.InPlace | Should -BeTrue; $m.parameters.ShutdownWaitSeconds | Should -Be 30; $m.parameters.DrainSeconds | Should -Be 0; $m.parameters.ManualCutover | Should -BeFalse
        $power = Get-Content (Join-Path $script:Work 'power-i3.json') -Raw | ConvertFrom-Json
        $power.'vm-5' | Should -Be 'POWERED_OFF' -Because 'the replaced appliance stays off'
        $power.'vm-6' | Should -Be 'POWERED_ON' -Because 'the failed member was restored'
        $store = Get-Content (Join-Path $script:Work 'store-i3.json') -Raw | ConvertFrom-Json
        ($store.sys1 | ConvertFrom-Json).quiesceMode | Should -BeFalse -Because 'the new appliance is in service'
        ($store.sys5 | ConvertFrom-Json).quiesceMode | Should -BeFalse -Because 'the old appliance was never quiesced, only shut down'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-i3.txt'))
        $shut = ($calls | Select-String -Pattern '^POST https://vcenter[^ ]*/api/vcenter/vm/vm-5/guest/power\?action=shutdown' | Select-Object -First 1).LineNumber
        @($calls | Select-String -Pattern '^PUT https://uag5-adm' | Where-Object { $_.LineNumber -lt $shut }).Count | Should -Be 0 -Because 'the old appliance is never written to; after the shutdown the name is the new appliance'
        @($calls | Where-Object { $_ -match '198\.51\.100\.50' }).Count | Should -Be 0 -Because 'in place the new appliance is reached at the row Fqdn, never at the bare address'
        $lastExport = ($calls | Select-String -Pattern '^GET https://uag5-adm' | Where-Object { $_.LineNumber -lt $shut } | Select-Object -Last 1).LineNumber
        $firstNew = ($calls | Select-String -Pattern '^POST https://uag5-adm[^ ]*/rest/v1/jwt/login' | Where-Object { $_.LineNumber -gt $shut } | Select-Object -First 1).LineNumber
        $unquiesce = ($calls | Select-String -Pattern '^PUT https://uag5-adm[^ ]*/rest/v1/config/system' | Select-Object -Last 1).LineNumber
        $h200 = ($calls | Select-String -Pattern '^GET https://192\.0\.2\.50/favicon\.ico' | Select-Object -Last 1).LineNumber
        $lastExport | Should -BeLessThan $shut -Because 'the shutdown follows the export'
        $shut | Should -BeLessThan $firstNew -Because 'the replacement is reached only after the old VM is off'
        $firstNew | Should -BeLessThan $unquiesce
        $unquiesce | Should -BeLessThan $h200
        @($calls | Where-Object { $_ -match 'vm-5/guest/power\?action=shutdown' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match 'vm-6/guest/power\?action=shutdown' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match 'vm-6/power\?action=start' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match 'vm-5/power\?action=start' }).Count | Should -Be 0
        foreach ($f in (Get-ChildItem $script:Work -Recurse -File | Where-Object { $_.Name -notlike 'calls*.txt' })) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'UemPw1234', 'tok-e2e', 'tok-123') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
    }
    It 'refuses a row whose export and INI disagree on admin SAML right after its export: nothing shut down, nothing deployed (0.10.1)' {
        $out = Join-Path $script:Work 'out-saml-early'
        $a = $script:IArgs.Replace("-OutputRoot '$($script:Out7)'", "-OutputRoot '$out'")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIPSaml -Arguments "$a -Only UAG6 -Apply -Force $($script:IPw); `$global:Calls | Out-File '$($script:Work)/calls-saml-early.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-saml-early.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = ($r.Output -replace '\s+', ' ')
        $flat | Should -Match "\[FAILED\] UAGFAIL: the export of UAG6 has admin SAML on and the INI of its replacement 'UAGFAIL' leaves it off: the import \(-ImportAfterDeploy\) would turn admin SAML on on the replacement, which the admin SAML guard refuses without -AllowAdminSamlChange\. Refused here, before anything is changed"
        $flat | Should -Not -Match "shutdown of the appliance being replaced: VM 'UAG6'"
        $flat | Should -Not -Match 'UAGFAIL in this console'
        @(Get-Content (Join-Path $script:Work 'calls-saml-early.txt') | Where-Object { $_ -match '/power' }).Count | Should -Be 0 -Because 'no power call reaches vCenter'
        (Get-Content (Join-Path $script:Work 'power-saml-early.json') -Raw | ConvertFrom-Json).'vm-6' | Should -Be 'POWERED_ON'
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $st = Get-Content (Join-Path $run 'state/UAG6.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'failed'
        $st.steps.export.result | Should -Be 'ok'
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.PSObject.Properties['shutdown'] | Should -BeNullOrEmpty
        Test-Path (Join-Path $run 'deploy/UAG6') | Should -BeFalse -Because 'no child was started'
    }
    It 'resumes: the done row untouched, the restored member shut down again, deployed again and restored again' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeIP -Arguments "-Resume '$($script:InPlaceRun)' -NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force $($script:IPw); `$global:Calls | Out-File '$($script:Work)/calls-i4.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-i4.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match 'UAG6\s+UAGFAIL\s+yes\s+UAG6 \(vm-6\)\s+POWERED_ON' -Because 'the old VM of the restored member runs again: its line of the pre-flight table'
        $r.Output | Should -Match (& $script:W '[resume] UAG5: done earlier in this run')
        $r.Output | Should -Not -Match 'cut-over done earlier in this run' -Because 'a done row prints one line, not the six per-step lines of 0.8.x'
        $r.Output | Should -Match '\[2/2\]\s+UAG6\s+export\s+\(block\s+2,\s+1\s+of\s+1\)[\s\S]*\[resume\]\s+export\s+done\s+earlier[\s\S]*UAG6:\s+guest\s+shutdown\s+requested[\s\S]*\[FAILED\]\s+UAGFAIL[\s\S]*\[restored\]'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-i4.txt'))
        @($calls | Where-Object { $_ -match 'api/vcenter/vm\?names=UAG5\s' }).Count | Should -Be 0 -Because 'a row whose deploy step is ok is left out of the lookup'
        @($calls | Where-Object { $_ -match 'uag5-adm|198\.51\.100\.50|vm-5/' }).Count | Should -Be 0 -Because 'the done row is not touched'
        @($calls | Where-Object { $_ -match 'vm-6/guest/power\?action=shutdown' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match 'vm-6/power\?action=start' }).Count | Should -Be 1
        $power = Get-Content (Join-Path $script:Work 'power-i4.json') -Raw | ConvertFrom-Json
        $power.'vm-6' | Should -Be 'POWERED_ON'
        (Get-Content (Join-Path $script:InPlaceRun 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'done'
        @(Get-ChildItem (Join-Path $script:Out7 'runs')).Count | Should -Be 1
    }
    It 'Windows: a block of two in place with -ThrottleLimit 2 -AllowChildPrompts runs both children in separate windows, both shutdowns before any login on a replacement, both rows in service (0.9.0)' -Skip:(-not $IsWindows) {
        # Two console windows open on the desktop for the stand-in package (UAG_FAKE_SLEEP_SECONDS keeps them open long enough to overlap).
        [IO.File]::WriteAllText((Join-Path $script:IIni 'inplace6ok.ini'), $script:DeployIniBase.Replace('%NAME%', 'UAG6NEW').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace-block.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,,,1,A,UAG5NEW,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,inplace6ok.ini,Y,Basic,,2,A,UAG6NEW,UAG6`n")
        $pkg = Join-Path $script:Work 'fakepkg-block'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-block'
        # The old UAG6 of this block carries no admin SAML and runs un-quiesced (its export is imported into UAG6NEW).
        $prelude = $script:PreludeIP.Replace("`$global:FakePkg = '$($script:Pkg4)'", "`$global:FakePkg = '$pkg'") + @'
$env:UAG_FAKE_SLEEP_SECONDS = '3'
$a6 = $global:Store['uag6'] | ConvertFrom-Json -Depth 100; $a6.adminSAMLSettings.enable = $false; $a6.systemSettings.quiesceMode = $false; $global:Store['uag6'] = ($a6 | ConvertTo-Json -Depth 100)
'@
        $args = "-Mode Cycle -Workbook '$($script:Work)/inplace-block.csv' -IniFolder '$($script:IIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out' -Credential `$global:Cred -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld -ThrottleLimit 2 -AllowChildPrompts -ChildTimeoutMinutes 5 -Apply -Force $($script:IPw.Replace('-ThrottleLimit 1 ', ''))"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$args; `$global:Calls | Out-File '$($script:Work)/calls-b1.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-b1.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match (& $script:W 'Children: up to 2 at a time in separate windows per block (-ThrottleLimit 2); every other step runs in this console.')
        $r.Output | Should -Match (& $script:W '[note] -AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run')
        $r.Output | Should -Match ((& $script:W 'Block 1 of 1 (pair A): UAG5, UAG6') + '\s+-+\s+' + (& $script:W 'Children: up to 2 at a time in separate windows'))
        $r.Output | Should -Match (& $script:W '[1/2] UAG5 export (block 1, 1 of 2) export of the appliance being replaced (uag5-adm.example.test:9443)')
        $r.Output | Should -Match (& $script:W '[2/2] UAG6 export (block 1, 2 of 2) export of the appliance being replaced (uag6-adm.example.test:9443)')
        $r.Output | Should -Match '\[1/2\]\s+UAG5\s+deploy\s+UAG5NEW\s+started\s+in\s+its\s+own\s+window\s+\(pid\s+\d+\)'
        $r.Output | Should -Match '\[2/2\]\s+UAG6\s+deploy\s+UAG6NEW\s+started\s+in\s+its\s+own\s+window\s+\(pid\s+\d+\)'
        $r.Output | Should -Not -Match 'FAKE uagdeploy' -Because 'the child output goes to its own window and its transcript'
        $r.Output | Should -Match '\[1/2\]\s+UAG5:\s+\[OvfDeployed\]\s+UAG5NEW'
        $r.Output | Should -Match '\[2/2\]\s+UAG6:\s+\[OvfDeployed\]\s+UAG6NEW'
        ($r.Output.IndexOf('UAG6NEW started in its own window')) | Should -BeLessThan ($r.Output.IndexOf('[OvfDeployed] UAG5NEW')) -Because 'both children are launched before either verdict'
        $r.Output | Should -Match (& $script:W '[1/2] UAG5 verification verification of UAG5NEW at uag5-adm.example.test:9443')
        $r.Output | Should -Match (& $script:W '[2/2] UAG6 verification verification of UAG6NEW at uag6-adm.example.test:9443')
        $r.Output | Should -Match (& $script:W "[done] UAG5: in service: UAG5NEW answers 200 on https://192.0.2.50/favicon.ico")
        $r.Output | Should -Match (& $script:W "[done] UAG6: in service: UAG6NEW answers 200 on https://192.0.2.60/favicon.ico")
        $r.Output | Should -Match (& $script:W 'Block 1 done: 2 in service, 0 failed, 0 for review, 0 needing action, 0 not attempted (')
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        foreach ($n in 'UAG5', 'UAG6') {
            $s = Get-Content (Join-Path $run.FullName 'state' "$n.json") -Raw | ConvertFrom-Json
            $s.state | Should -Be 'done' -Because $n
            foreach ($step in 'export', 'shutdown', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $s.steps.$step.result | Should -Be 'ok' -Because "$n $step" }
            $s.child.pid | Should -BeGreaterThan 0; $s.child.timedOut | Should -BeFalse; $s.block.key | Should -Be 'pair A'
        }
        $power = Get-Content (Join-Path $script:Work 'power-b1.json') -Raw | ConvertFrom-Json
        $power.'vm-5' | Should -Be 'POWERED_OFF'; $power.'vm-6' | Should -Be 'POWERED_OFF'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-b1.txt'))
        $shut5 = ($calls | Select-String -Pattern 'vm/vm-5/guest/power\?action=shutdown' | Select-Object -First 1).LineNumber
        $shut6 = ($calls | Select-String -Pattern 'vm/vm-6/guest/power\?action=shutdown' | Select-Object -First 1).LineNumber
        $login5 = ($calls | Select-String -Pattern '^POST https://uag5-adm[^ ]*/rest/v1/jwt/login' | Where-Object { $_.LineNumber -gt $shut5 } | Select-Object -First 1).LineNumber
        $login6 = ($calls | Select-String -Pattern '^POST https://uag6-adm[^ ]*/rest/v1/jwt/login' | Where-Object { $_.LineNumber -gt $shut6 } | Select-Object -First 1).LineNumber
        $shut5 | Should -BeLessThan $shut6
        $shut6 | Should -BeLessThan $login5 -Because 'both shutdowns happen before any login on a replacement'
        $login5 | Should -BeLessThan $login6 -Because 'the chains run in Seq'
        foreach ($p in @(@('uag5-adm', '192\.0\.2\.50', $shut5), @('uag6-adm', '192\.0\.2\.60', $shut6))) {
            $lastExport = ($calls | Select-String -Pattern "^GET https://$($p[0])" | Where-Object { $_.LineNumber -lt $p[2] } | Select-Object -Last 1).LineNumber
            $firstNew = ($calls | Select-String -Pattern "^POST https://$($p[0])[^ ]*/rest/v1/jwt/login" | Where-Object { $_.LineNumber -gt $p[2] } | Select-Object -First 1).LineNumber
            $lastSys = ($calls | Select-String -Pattern "^PUT https://$($p[0])[^ ]*/rest/v1/config/system" | Select-Object -Last 1).LineNumber
            $h200 = ($calls | Select-String -Pattern "^GET https://$($p[1])/favicon\.ico" | Select-Object -Last 1).LineNumber
            $lastExport | Should -BeLessThan $p[2]; $p[2] | Should -BeLessThan $firstNew; $firstNew | Should -BeLessThan $lastSys; $lastSys | Should -BeLessThan $h200
        }
        @(Get-ChildItem $run.FullName -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        foreach ($t in @((Join-Path $run.FullName 'deploy' 'UAG5' 'UAG5NEW.transcript.txt'), (Join-Path $run.FullName 'deploy' 'UAG6' 'UAG6NEW.transcript.txt'))) {
            Test-Path $t | Should -BeTrue
            (Get-Content $t -Raw) | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*\*\*\*\*\*\*\*@vcenter\.example\.test/'
        }
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) {
            foreach ($needle in 'Root1234', 'Sup3rSecretPw', 'VcPw1234', 'VcPw1234%21', 'UemPw1234', 'tok-e2e', 'tok-123') {
                (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle must not be in $($f.FullName)"
            }
        }
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.Windows | Should -BeTrue; $m.parameters.ThrottleLimitBound | Should -BeTrue; $m.parameters.AllowChildPrompts | Should -BeTrue
        (Get-Content (Join-Path $run.FullName 'run.log') -Raw) | Should -Match 'cycle block 1 START key="pair A" rows=UAG5,UAG6 limit=2 windows=true'
    }
    It 'Windows: a block of two in place where the second child fails: its old VM is powered on again while the first row''s chain runs, the first row in service, the block failed, exit 1 (0.9.0)' -Skip:(-not $IsWindows) {
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace-blockfail.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,,,1,A,UAG5NEW,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,inplace6.ini,Y,Basic,,2,A,,UAG6`n")
        $pkg = Join-Path $script:Work 'fakepkg-blockfail'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-blockfail'
        $prelude = $script:PreludeIP.Replace("`$global:FakePkg = '$($script:Pkg4)'", "`$global:FakePkg = '$pkg'") + "`n`$env:UAG_FAKE_SLEEP_SECONDS = '3'`n"
        $args = "-Mode Cycle -Workbook '$($script:Work)/inplace-blockfail.csv' -IniFolder '$($script:IIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out' -Credential `$global:Cred -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld -ThrottleLimit 2 -AllowChildPrompts -ChildTimeoutMinutes 5 -Apply -Force $($script:IPw.Replace('-ThrottleLimit 1 ', ''))"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$args; `$global:Calls | Out-File '$($script:Work)/calls-b2.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-b2.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match '\[2/2\]\s+UAG6:\s+\[FAILED\]\s+UAGFAIL:'
        $r.Output | Should -Match (& $script:W "[restored] 'UAG6' powered on again (the replacement is absent); -Resume shuts it down again and deploys")
        $r.Output | Should -Match (& $script:W "[done] UAG5: in service: UAG5NEW answers 200 on https://192.0.2.50/favicon.ico")
        $r.Output | Should -Match (& $script:W 'Block 1 done: 1 in service, 1 failed, 0 for review, 0 needing action, 0 not attempted (')
        $power = Get-Content (Join-Path $script:Work 'power-b2.json') -Raw | ConvertFrom-Json
        $power.'vm-5' | Should -Be 'POWERED_OFF'; $power.'vm-6' | Should -Be 'POWERED_ON'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-b2.txt'))
        $restore = ($calls | Select-String -Pattern 'vm/vm-6/power\?action=start' | Select-Object -First 1).LineNumber
        $unquiesce5 = ($calls | Select-String -Pattern '^PUT https://uag5-adm[^ ]*/rest/v1/config/system' | Select-Object -Last 1).LineNumber
        $restore | Should -BeLessThan $unquiesce5 -Because 'the failed sibling is restored on the collect pass or through the hook, never after the chain'
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        (Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'done'
        $s6 = Get-Content (Join-Path $run.FullName 'state' 'UAG6.json') -Raw | ConvertFrom-Json
        $s6.state | Should -Be 'failed'; $s6.steps.deploy.result | Should -Be 'failed'; $s6.steps.restore.result | Should -Be 'ok'; $s6.child.pid | Should -BeGreaterThan 0
        @(Get-ChildItem $run.FullName -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        (Get-Content (Join-Path $run.FullName 'run.log') -Raw) | Should -Match 'end outcome=PARTIAL ok=\d+ failed=\d+ review=0 action=0 notAttempted=0'
    }
    It '0.11.7: the replacement under the old VM''s name into another folder, through every step, with no switch for the name' {
        # DC Two holds Prod (group-v11) > UAG (group-v21) and Prod > Old (group-v31). The old UAG5 (vm-5) sits in
        # Prod/Old; its replacement, named UAG5 too, goes to Prod/UAG (vm-50 once the stand-in deployed it).
        # It boots quiesced, as inplace5.ini does (the stores of this prelude answer quiesced).
        $ini = $script:DeployIniBase.Replace('%NAME%', 'UAG5').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('DC1/host/Cluster1', 'DC%20Two/host/Cluster%20B').Replace('quiesceMode=false', 'quiesceMode=true')
        [IO.File]::WriteAllText((Join-Path $script:IIni 's29.ini'), $ini.Replace("`nds=Datastore1", "`nfolder=Prod/UAG`nds=Datastore1"))
        [IO.File]::WriteAllText((Join-Path $script:Work 's29.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,s29.ini,Y,UAG5`n")
        $pkg = Join-Path $script:Work 'fakepkg-s29'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $out = Join-Path $script:Work 'out-s29'
        $tree = @'
$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }, @{ folder = 'group-v31'; name = 'Old' }) }
$global:VmFolderOf['vm-5'] = 'group-v31'; $global:VmFolderOf['vm-6'] = 'group-v31'; $global:VmFolderOf['vm-50'] = 'group-v21'
$global:Coexist = @('UAG5')
'@
        $prelude = $script:PreludeIP.Replace("`$global:FakePkg = '$($script:Pkg4)'", "`$global:FakePkg = '$pkg'") + $tree + "`n"
        $args0 = "-Mode Cycle -Workbook '$($script:Work)/s29.csv' -IniFolder '$($script:IIni)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out' -Credential `$global:Cred -VCenterCredential `$vc -InPlace -ImportAfterDeploy -RetireOld"
        $d = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments $args0 -WorkingDirectory $script:Work
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $fd = $d.Output -replace '\s+', ' '
        $fd | Should -Match 'UAG5 UAG5 yes \(1 elsewhere\) UAG5 \(vm-5\) POWERED_ON'
        $fd | Should -Match ([regex]::Escape("-InPlace under the same VM name 'UAG5': the old VM (vm-5) sits in the folder 'Prod/Old' of datacenter 'DC Two', outside the folder the replacement goes to (the folder 'Prod/UAG' of datacenter 'DC Two'), so it is neither renamed nor deleted (OVF Tool replaces a VM of the name in the folder of the new VM only: not yet proven in the lab): it stays powered off as the rollback under its own name."))
        $fd | Should -Not -Match 'DELETES the old VM'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$args0 $($script:IPw) -Apply -Force; `$global:Calls | Out-File '$($script:Work)/calls-s29.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-s29.json'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $f = $r.Output -replace '\s+', ' '
        $f | Should -Match ([regex]::Escape("the name 'UAG5' is free in the folder 'Prod/UAG' of datacenter 'DC Two', the folder the new VM goes to; the VMs of the name elsewhere stay as they are: vm-5 POWERED_OFF"))
        $f | Should -Match ([regex]::Escape("the VMs of the name 'UAG5' kept outside the folder the new VM went to (the folder 'Prod/UAG' of datacenter 'DC Two') are still in vCenter as they were before the launch (vm-5)"))
        $f | Should -Match ([regex]::Escape("[ok] 1. VM in vCenter: VM 'UAG5' (vm-50, new since the launch) is POWERED_ON in vCenter vcenter.example.test"))
        $f | Should -Match ([regex]::Escape("[ok] 1. VM in vCenter: VM 'UAG5' (vm-50, the VM this run identified after its launch) is POWERED_ON in vCenter vcenter.example.test")) -Because 'the second verification reads the record newVm'
        $f | Should -Match '\[done\] UAG5: in service'
        $f | Should -Match ([regex]::Escape("1. Two VMs carry the name 'UAG5' now: the old VM, vm-5 in the folder 'Prod/Old' of datacenter 'DC Two', is powered off in vCenter with its disks and is the rollback; the new VM is vm-50 in the folder 'Prod/UAG' of datacenter 'DC Two'."))
        $f | Should -Match ([regex]::Escape("3. Delete the old VM (vm-5) by hand after the soak period, or rename it: the next cycle of this row stops at two VMs of one name."))
        $f | Should -Match ([regex]::Escape("| UAG5 (vm-5, in the folder 'Prod/Old' of datacenter 'DC Two') | UAG5 (vm-50, in the folder 'Prod/UAG' of datacenter 'DC Two') |"))
        $run = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $st = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'done'; $st.steps.untouched.result | Should -Be 'ok'
        $st.nameSeen.by | Should -Be 'guard'; @($st.nameSeen.kept) | Should -Be @('vm-5')
        $st.newVm.id | Should -Be 'vm-50'
        $st.oldVm.id | Should -Be 'vm-5'; $st.oldVm.afterChild | Should -Be 'present'; $st.oldVm.inTarget | Should -Be 'no'
        $st.oldVm.folder | Should -Be "the folder 'Prod/Old' of datacenter 'DC Two'"; $st.oldVm.powerStateBefore | Should -Be 'POWERED_ON' -Because 'the other fields of the record are kept'
        $power = Get-Content (Join-Path $script:Work 'power-s29.json') -Raw | ConvertFrom-Json
        $power.'vm-5' | Should -Be 'POWERED_OFF' -Because 'the old VM stays off as the rollback'
        # A dry run of the same row afterwards meets two VMs of one name, and says where both sit.
        $again = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($prelude + "`$global:Power['vm-5'] = 'POWERED_OFF'`n") -Arguments $args0.Replace("-OutputRoot '$out'", "-OutputRoot '$out-2'") -WorkingDirectory $script:Work
        $again.ExitCode | Should -Be 1 -Because $again.Output
        $fa = $again.Output -replace '\s+', ' '
        $fa | Should -Match ([regex]::Escape("vm-5 (POWERED_OFF) in the folder 'Prod/Old' of datacenter 'DC Two'"))
        $fa | Should -Match ([regex]::Escape("vm-50 (POWERED_ON) in the folder 'Prod/UAG' of datacenter 'DC Two'"))
    }
}

Describe 'UAG-Automated-Deploy.ps1 guided input on a console (0.10.0)' {
    BeforeAll {
        # A console for the script: Invoke-ScriptOnConsole (tests/Helpers) injects Test-UiInteractive, the keyboard
        # (a queue of answers, each echoed as <<answer>>) and a Browse window which answers nothing.
        $script:GSrc = Join-Path $script:Work 'jsonsrc'; $null = New-Item -ItemType Directory -Path $script:GSrc -Force
        [IO.File]::WriteAllText((Join-Path $script:GSrc 'UAG1.json'), $script:Agg1)
        $script:GOut = Join-Path $script:Work 'outw'
    }
    It 'no parameter at all starts the full walk, prints the same run as one command line and the dry run; no at "Run it now?" ends as a dry run' {
        # The mode from the list (3: Import), the workbook by Enter (uags.csv of the current folder), the output folder, the source, the rows, no.
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments '' -Answers @('3', '', $script:GOut, $script:GSrc, 'UAG1', 'no') -WorkingDirectory $script:Work -CopyDir $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Guided run: one question at a time'
        $r.Flat | Should -Match 'What should this run do\?'
        $r.Flat | Should -Match 'Workbook listing the appliances \(\.xlsx or \.csv\) \[[^\]]*uags\.csv\] \(type \? for a Browse window\): '
        $r.Flat | Should -Match 'To repeat this run without questions:'
        # A path is written bare, or in single quotes when it holds a blank.
        $path = { param([string]$leaf) "(?:'[^']*$leaf'|\S*$leaf)" }
        $r.Flat | Should -Match ("UAG-Automated-Deploy\.ps1'?" + '( `)? -Mode Import( `)? -Workbook ' + (& $path 'uags\.csv') + '( `)? -OutputRoot ' + (& $path 'outw') + '( `)? -JsonFolder ' + (& $path 'jsonsrc') + '( `)? -Only UAG1')
        if (-not $IsWindows) { $r.Flat | Should -Match ([regex]::Escape('To repeat this run without questions: ./UAG-Automated-Deploy.ps1 -Mode Import')) -Because 'the script sits in the current folder, so the line names it as ./<name>' }
        $r.Flat | Should -Match 'This line is the dry run: it shows the plan and changes nothing\. Add -Apply to do the work\.'
        $r.Flat | Should -Match 'DRY RUN: nothing was sent to any appliance\. 1 would be imported'
        $r.Output | Should -Match 'Run it now\? \(yes/no\): '
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Output | Should -Not -Match 'Going on in this process'
        $r.Flat | Should -Match 'Ended as a dry run: nothing was sent and nothing was changed\.'
        ($r.Flat.IndexOf('To repeat this run without questions:')) | Should -BeLessThan ($r.Flat.IndexOf('DRY RUN:')) -Because 'the command line comes before the dry run'
        $r.Output | Should -Not -Match '(?i)password' -Because 'the walk asks no password and the command line holds none'
        Test-Path $script:GOut | Should -BeFalse -Because 'a dry run creates nothing'
    }
    It 'yes at "Run it now?" goes on into the apply of the same process, with the confirmation phrase as always; a credential given is named below the command line, never in it' {
        # -Guide starts the walk with parameters given; the three settle switches keep the import short and are never asked for.
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n`$global:Live['stats1'] = `$global:Live['stats4']`n") -Arguments '-Guide -Credential $global:Cred -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1' `
                -Answers @('Import', '', $script:GOut, $script:GSrc, 'UAG1', 'yes', 'IMPORT 1') -WorkingDirectory $script:Work -CopyDir $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Not in the line above, because a credential, a password or a table holding one is never printed: -Credential\. Pass each again in the same way, or answer its prompt\.'
        $r.Output | Should -Not -Match 'User name' -Because 'a credential given is never asked for'
        $r.Flat | Should -Match '-Only UAG1( `)? -SettleTimeoutMinutes 1( `)? -SettlePollSeconds 5( `)? -SettleStableCount 1' -Because 'a parameter given stays in the command line, behind the answers'
        $r.Flat | Should -Not -Match '-Guide' -Because '-Guide is not part of the run to repeat'
        $r.Flat | Should -Match 'Run it now\? \(yes/no\): <<yes>> Going on in this process, as with -Apply\.'
        $r.Flat | Should -Match 'About to OVERWRITE the live configuration of 1 appliance'
        $r.Output | Should -Match "Type 'IMPORT 1' to continue"
        ($r.Flat.IndexOf('Going on in this process')) | Should -BeLessThan ($r.Flat.IndexOf("Type 'IMPORT 1' to continue")) -Because 'the confirmation phrase follows the yes'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $run = Get-ChildItem (Join-Path $script:GOut 'runs') | Select-Object -First 1
        $run.Name | Should -Match '-import$'
        (Get-Content (Join-Path $run.FullName 'state' 'UAG1.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.Apply | Should -BeTrue; $m.parameters.JsonFolder | Should -Be $script:GSrc; $m.parameters.Only | Should -Be @('UAG1')
        $r.Output | Should -Not -Match 'Sup3rSecretPw'
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'Sup3rSecretPw' -SimpleMatch -Quiet) | Should -BeFalse -Because $f.FullName }
    }
    It 'outside the full walk only the missing value is asked for: the workbook, with ? for the Browse window; no command line, no "Run it now?"' {
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments "-Mode Verify -Only UAG1 -OutputRoot '$($script:Work)/outv' -Credential `$global:Cred -ThrottleLimit 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0" -Answers @('?', '') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Workbook listing the appliances \(\.xlsx or \.csv\) \[[^\]]*uags\.csv\] \(type \? for a Browse window\): <<\?>> <<browse>>' -Because '? opens the Browse window'
        ([regex]::Matches($r.Output, 'Workbook listing the appliances')).Count | Should -Be 2 -Because 'a Browse window closed without a choice asks again'
        $r.Output | Should -Not -Match 'To repeat this run|What should this run do|Run it now|Guided run'
        $r.Output | Should -Match '\[ok\] 2\. stats answer'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
    It 'the mode alone missing is asked from the numbered list' {
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments "-Workbook '$($script:Work)/uags.csv' -Environment Nowhere -OutputRoot '$($script:Work)/outm' -Credential `$global:Cred" -Answers @('2') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2 -Because $r.Output
        $r.Flat | Should -Match 'What should this run do\?.*1\) Export.*2\) Verify.*3\) Import.*4\) Deploy.*5\) Cycle.*Enter a number \(1-5\) \[1\]: <<2>>'
        $r.Output | Should -Not -Match 'To repeat this run'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
    It '-NoGuide asks nothing on a console: a missing value is the error of 0.9.0; -Guide with -NoGuide is ignored' {
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments '-NoGuide' -Answers @('1') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $r.Flat | Should -Match 'No mode: pass -Mode Export, Verify, Import, Deploy or Cycle, or -Resume <run folder>\.'
        $r.Output | Should -Match 'ANSWERS-LEFT: 1' -Because 'nothing was asked'
        $r2 = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments '-Mode Export -NoGuide -Guide' -Answers @('1') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $r2.Flat | Should -Match '\[ignored\] -Guide: -NoGuide was given and wins'
        $r2.Flat | Should -Match 'No workbook: pass -Workbook <file>\.'
        $r3 = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments "-Mode Deploy -Workbook '$($script:Work)/uags.csv' -NoGuide" -Answers @('1') -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        $r3.Flat | Should -Match 'No deployment script: pass -UagDeployScript <path to uagdeploy\.ps1>\.'
        $r3.Output | Should -Match 'ANSWERS-LEFT: 1'
    }
    It 'with no console nothing is asked: no parameter is the error of 0.9.0, and -Guide is ignored with a note' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments '' -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        ($r.Output -replace '\s+', ' ') | Should -Match 'No mode: pass -Mode Export, Verify, Import, Deploy or Cycle, or -Resume <run folder>\.'
        $r.Output | Should -Not -Match 'Guided run|What should this run do'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments '-Guide -Mode Export' -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        ($r2.Output -replace '\s+', ' ') | Should -Match '\[ignored\] -Guide: this session has no console to ask at; a missing value is an error\.'
        ($r2.Output -replace '\s+', ' ') | Should -Match 'No workbook: pass -Workbook <file>\.'
    }
    It '-Guide with -Resume is ignored, on a console too: a resumed run takes its values from its run folder' {
        $run = Get-ChildItem (Join-Path $script:GOut 'runs') | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty -Because 'the walk above left an import run'
        $r = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments "-Resume '$($run.FullName)' -Guide -Credential `$global:Cred" -Answers @('1') -WorkingDirectory $script:Work
        $r.Flat | Should -Match '\[ignored\] -Guide: a resumed run takes its values from its run folder\.'
        $r.Output | Should -Not -Match 'Guided run|What should this run do|To repeat this run'
        $r.Flat | Should -Match 'Resuming run'
        $r.Output | Should -Match 'ANSWERS-LEFT: 1' -Because 'nothing was asked'
    }
}

Describe 'UAG-Automated-Deploy.ps1 the switches of 0.10.0 outside their modes' {
    It 'refuses -RenameOld outside Cycle in place and with -AllowOverwrite, and a suffix vCenter stores in another form' {
        $a = "-Workbook '$($script:Work)/uags.csv' -Credential `$global:Cred"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Deploy -RenameOld $a" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; ($r.Output -replace '\s+', ' ') | Should -Match '-RenameOld belongs to -Mode Cycle with -InPlace .* it cannot be used with -Mode Deploy'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Cycle -RenameOld $a" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; ($r.Output -replace '\s+', ' ') | Should -Match '-RenameOld needs -InPlace'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Cycle -InPlace -RenameOld -AllowOverwrite $a" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; ($r.Output -replace '\s+', ' ') | Should -Match '-RenameOld and -AllowOverwrite exclude each other'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Cycle -InPlace -RenameOld -OldVmSuffix 'a/b' $a" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1; ($r.Output -replace '\s+', ' ') | Should -Match "-OldVmSuffix 'a/b' cannot be used: it holds a slash"
    }
    It 'names each new switch in an [ignored] note outside the modes it belongs to, and checks -OvaPath, -VCenter and -IntelligenceCredentials before any row' {
        $a = "-Workbook '$($script:Work)/uags.csv' -Credential `$global:Cred"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "-Mode Export -Environment Nowhere -OutputRoot '$($script:Work)/out2' -OvaPath x.ova -VCenter vc -NoPlacementDiscovery -NoIntelligence -ForcePowerOff -OldVmSuffix _x -VerifyVCenterCertificate -DatacenterFolder P $a" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2
        $flat = $r.Output -replace '\s+', ' '
        foreach ($sw in '-OvaPath', '-VCenter', '-DatacenterFolder', '-NoPlacementDiscovery', '-NoIntelligence') { $flat | Should -Match "\[ignored\] ${sw}: a Deploy or Cycle switch" }
        $flat | Should -Match '\[ignored\] -ForcePowerOff: a Cycle switch'
        $flat | Should -Match '\[ignored\] -OldVmSuffix: a Cycle switch'
        $flat | Should -Match '\[ignored\] -VerifyVCenterCertificate: a Verify, Deploy or Cycle switch'
        $d = "-Mode Deploy -UagDeployScript '$(Get-FixturePath 'fakepkg')/uagdeploy.ps1' $a"
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$d -OvaPath '$($script:Work)/no-such.ova'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1; ($r2.Output -replace '\s+', ' ') | Should -Match '-OvaPath: Not found: .*no-such\.ova'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$d -OvaPath 'https://user:UrlPw1234@files.example.test/uag.ova'" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1; ($r3.Output -replace '\s+', ' ') | Should -Match '-OvaPath: the URL carries a user name or a password before its host'
        $r3.Output | Should -Not -Match 'UrlPw1234' -Because 'the refused URL is never printed'
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$d -VCenter 'not a host'" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 1; ($r4.Output -replace '\s+', ' ') | Should -Match "-VCenter 'not a host' is not a host name or host:port"
        $r5 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments "$d -IntelligenceCredentials @{ intel1 = '$($script:Work)/gone.json' }" -WorkingDirectory $script:Work
        $r5.ExitCode | Should -Be 1; ($r5.Output -replace '\s+', ' ') | Should -Match "-IntelligenceCredentials\['intel1'\]: Not found: .*gone\.json"
    }
    It 'refuses a -VCenter or -OvaPath value carrying a user name or a password in every mode, before anything is echoed or recorded, and never repeats it' {
        $a = "-Workbook '$($script:Work)/uags.csv' -Credential `$global:Cred"
        $logs = Join-Path $script:Work 'logs-sec'
        $d = "-Mode Deploy -UagDeployScript '$(Get-FixturePath 'fakepkg')/uagdeploy.ps1' $a -AuditLog '$logs/' -ErrorLog '$logs/'"
        $cases = @(
            @{ Tag = 'vc-deploy'; Args = "$d -OutputRoot '$($script:Work)/out-sec1' -VCenter 'vi://administrator:VcSecret77@vcenter.example.test/DC1'"; Text = '-VCenter carries a user name or a password before its host \(the value is not repeated here\)\. Give the host name alone, or host:port' }
            @{ Tag = 'vc-export'; Args = "-Mode Export $a -AuditLog '$logs/' -ErrorLog '$logs/' -OutputRoot '$($script:Work)/out-sec2' -VCenter 'adm:VcSecret77@vcenter.example.test'"; Text = '-VCenter carries a user name or a password before its host' }
            @{ Tag = 'vc-colon';  Args = "$d -OutputRoot '$($script:Work)/out-sec3' -VCenter 'adm:VcSecret77'"; Text = '-VCenter is not a host name or host:port \(for example vc\.example\.test or vc\.example\.test:443\)' }
            @{ Tag = 'ova-export'; Args = "-Mode Export $a -AuditLog '$logs/' -ErrorLog '$logs/' -OutputRoot '$($script:Work)/out-sec4' -OvaPath 'https://user:VcSecret77@files.example.test/uag.ova'"; Text = '-OvaPath: the URL carries a user name or a password before its host' }
            @{ Tag = 'ova-verify'; Args = "-Mode Verify $a -AuditLog '$logs/' -ErrorLog '$logs/' -OutputRoot '$($script:Work)/out-sec5' -OvaPath 'vi://adm:VcSecret77@vcenter.example.test/DC1/vm/x'"; Text = '-OvaPath: the URL carries a user name or a password before its host' }
        )
        foreach ($c in $cases) {
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n") -Arguments $c.Args -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 1 -Because "$($c.Tag): $($r.Output)"
            ($r.Output -replace '\s+', ' ') | Should -Match $c.Text -Because $c.Tag
            $r.Output | Should -Not -Match 'VcSecret77' -Because "$($c.Tag): the refused value is never printed"
            $r.Output | Should -Not -Match '\[ignored\] -(OvaPath|VCenter)' -Because "$($c.Tag): the value is judged before the notes of the mode"
        }
        foreach ($n in 1..5) { Test-Path (Join-Path $script:Work "out-sec$n") | Should -BeFalse -Because 'no run folder, hence no manifest, was written' }
        foreach ($f in (Get-ChildItem $logs -File)) { (Select-String -Path $f.FullName -Pattern 'VcSecret77' -SimpleMatch -Quiet) | Should -BeFalse -Because "the refused value must not be in $($f.Name)" }
        @(Get-ChildItem $logs -File).Count | Should -BeGreaterThan 0 -Because 'the refusals were logged'
        # On a console with -Guide: nothing is asked and no command line is echoed before the refusal.
        foreach ($bad in "-OvaPath 'https://user:VcSecret77@files.example.test/uag.ova'", "-VCenter 'vi://administrator:VcSecret77@vc.example.test/DC1'") {
            $rc = Invoke-ScriptOnConsole -Prelude ($script:Prelude + "`n") -Arguments "-Guide $d -OutputRoot '$($script:Work)/out-sec6' $bad" -Answers @('never asked') -WorkingDirectory $script:Work
            $rc.ExitCode | Should -Be 1 -Because $rc.Output
            $rc.Output | Should -Not -Match 'VcSecret77'
            $rc.Output | Should -Not -Match 'To repeat this run|Guided run' -Because 'the value is judged before the walk'
            $rc.Output | Should -Match 'ANSWERS-LEFT: 1' -Because 'nothing was asked'
        }
        Test-Path (Join-Path $script:Work 'out-sec6') | Should -BeFalse
    }
}

Describe 'UAG-Automated-Deploy.ps1 placement discovery and the prepared INI (0.10.0)' {
    BeforeAll {
        function New-StandInPackage { param([string]$Leaf)
            $p = Join-Path $script:Work $Leaf
            Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
            [IO.File]::WriteAllText((Join-Path $p 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
            return $p
        }
        $script:PkgD = New-StandInPackage 'pkg-disc'
        $script:DIni2 = Join-Path $script:Work 'dini2'; $null = New-Item -ItemType Directory -Path $script:DIni2 -Force
        # The administrator's INI lacks source, target, ds and both networks; the appliance it replaces is the VM UAG5.
        $lacking = (($script:DeployIniBase -split "`n") | Where-Object { $_ -notmatch '^(source|target|ds|netInternet|netManagementNetwork)=' }) -join "`n"
        $script:DiscIni = Join-Path $script:DIni2 'disc.ini'
        [IO.File]::WriteAllText($script:DiscIni, $lacking.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        $script:DiscHash = (Get-FileHash $script:DiscIni).Hash
        [IO.File]::WriteAllText((Join-Path $script:Work 'disc.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName`nuag1-adm.example.test,UAG5,Prod,9443,disc.ini,Y,,,1,,UAG3DEPLOY`n")
        $script:Ova = Join-Path $script:PkgD 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        $script:PreludeX = $script:Prelude + "`n`$global:FakePkg = '$($script:PkgD)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n"
        $script:OutD = Join-Path $script:Work 'outd'
        $script:XArgs = "-Mode Deploy -Workbook '$($script:Work)/disc.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$($script:PkgD)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:OutD)' -ThrottleLimit 1"
        $script:XApply = "-Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        # A complete INI for the runs without discovery.
        $script:FullIni = Join-Path $script:DIni2 'full.ini'
        [IO.File]::WriteAllText($script:FullIni, $script:DeployIniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'full.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,full.ini,Y,UAG3DEPLOY`n")
        function Get-PreparedTempDirs { return @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'uag-prepared-*' -Directory -ErrorAction SilentlyContinue | ForEach-Object Name) }
        $script:CertNote = [regex]::Escape("[note] vCenter certificate not verified (the default): the script's vCenter calls and OVF Tool accept any certificate. -VerifyVCenterCertificate verifies both.")
    }
    It 'unattended dry run: -OvaPath and -VCenter fill the prepared INI from the placement of the VM being replaced; the plan names every fill; nothing is written' {
        $tempBefore = @(Get-PreparedTempDirs)
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-x1.txt'" -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 0 -Because $r.Output
        ([regex]::Matches($flat, $script:CertNote)).Count | Should -Be 1 -Because 'every Deploy and Cycle run prints the note of the certificate default once'
        $flat | Should -Match ([regex]::Escape("disc.ini: [General] target, ds, netInternet, netManagementNetwork missing; reading the placement of VM 'UAG5' from vCenter vcenter.example.test"))
        # 0.11.5: the block of the plan, every fill under its source, the place of the target in the heading of its VM.
        $flat | Should -Match ([regex]::Escape("Prepared INI for UAG5: 5 keys set (disc.ini is the source; it is not written) From -OvaPath: source $($script:Ova) From VM UAG5 (DC Two, Cluster B, host esx2.example.test, DRS off): target vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B/esx2.example.test ds Datastore 5 netInternet DMZ-Internet (NIC 1) netManagementNetwork DMZ-Mgmt (NIC 2)")) -Because 'the port group id of NIC 2 is resolved through the network list'
        $r.Output | Should -Match '(?m)^      target                vi://administrator%40vsphere\.local@vcenter\.example\.test/DC%20Two/host/Cluster%20B/esx2\.example\.test\r?$' -Because 'the console prints the line as it is: the value is never wrapped'
        $flat | Should -Match "Notes: - target: the datacenter 'DC Two' is taken at the top level of vCenter" -Because 'with no console and no -DatacenterFolder the top level is assumed and the plan says so'
        $flat | Should -Match 'vCenter target: vcenter\.example\.test'
        $flat | Should -Match 'DRY RUN: nothing was created'
        $r.Output | Should -Not -Match 'VcPw1234'
        Test-Path $script:OutD | Should -BeFalse -Because 'a dry run writes nothing under the output folder'
        (Get-FileHash $script:DiscIni).Hash | Should -Be $script:DiscHash -Because 'the administrator''s INI is never written'
        @(Get-PreparedTempDirs | Where-Object { $_ -notin $tempBefore }).Count | Should -Be 0 -Because 'the temporary file of the lint is deleted'
        $calls = Get-Content (Join-Path $script:Work 'calls-x1.txt')
        @($calls | Where-Object { $_ -match '^POST https://vcenter[^ ]*/api/session' }).Count | Should -Be 2 -Because 'one session of the preparation, one of the VM-name lookup'
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/vm/vm-5 ' }).Count | Should -Be 1 -Because 'the VM detail is read once'
        @($calls | Where-Object { $_ -match '^(PUT|POST .*jwt|POST .*/sdk)' }).Count | Should -Be 0
    }
    It 'vCenter 6.5 to 6.7: the same discovery through the 6.x login, the filter. prefix and the value wrapper' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:PreludeX + "`$global:VcGen = 'rest'`n") -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-x6.txt'" -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat | Should -Match 'Prepared INI for UAG5: 5 keys set \('
        $flat | Should -Match ([regex]::Escape("From VM UAG5 (DC Two, Cluster B, host esx2.example.test, DRS off): target vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B/esx2.example.test"))
        $flat | Should -Match ([regex]::Escape("netManagementNetwork DMZ-Mgmt (NIC 2)")) -Because 'the 6.x VM detail holds the NICs as a list of key and value'
        $flat | Should -Match 'UAG5 UAG3DEPLOY yes' -Because 'the row of the lookup table: no VM of this name in vCenter'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-x6.txt'))
        $first = ($calls | Select-String -Pattern '^POST https://vcenter[^ ]*/api/session' | Select-Object -First 1).LineNumber
        $calls[$first] | Should -Match '^POST https://vcenter[^ ]*/rest/com/vmware/cis/session' -Because 'the 6.x login follows the 404 of /api/session at once'
        @($calls | Where-Object { $_ -match 'vcenter[^ ]*/api/' -and $_ -notmatch '/api/session' }).Count | Should -Be 0 -Because 'after the login every call takes the 6.x paths'
        @($calls | Where-Object { $_ -match '/rest/vcenter/vm\?filter\.names=UAG5&filter\.datacenters=datacenter-2 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/rest/vcenter/vm\?filter\.names=UAG3DEPLOY ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^DELETE https://vcenter[^ ]*/rest/com/vmware/cis/session' }).Count | Should -Be 2
    }
    It 'the VM folder of the VM being replaced goes into the prepared INI with its target (0.11.3), on both API generations; a VM at the top of its datacenter gets none' {
        # Lab and Prod at the top of the datacenter, UAG inside Prod; every VM sits in Prod/UAG.
        $folders = "`$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }, @{ folder = 'group-v10'; name = 'Lab' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) }`n`$global:VcVmFolder = 'group-v21'`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:PreludeX + $folders) -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-x8.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Prepared INI for UAG5: 6 keys set \('
        $flat | Should -Match ([regex]::Escape("netManagementNetwork DMZ-Mgmt (NIC 2) folder Prod/UAG")) -Because 'the folder is the last key of the group of its VM'
        $flat | Should -Match ([regex]::Escape("From VM UAG5 (DC Two, Cluster B, host esx2.example.test, DRS off): target vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B/esx2.example.test ds")) -Because 'the target is built as before; the folder is a key of its own'
        $flat | Should -Not -Match 'the VM folder was not read'
        Test-Path $script:OutD | Should -BeFalse -Because 'a dry run writes nothing'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-x8.txt'))
        @($calls | Where-Object { $_ -match '^GET https://vcenter[^ ]*/api/vcenter/datacenter/datacenter-2 ' }).Count | Should -Be 1 -Because 'the VM folder at the top of the datacenter is read once'
        @($calls | Where-Object { $_ -match '/api/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v3 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/api/vcenter/vm\?names=UAG5&folders=group-v21 ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^(PUT|POST .*jwt|POST .*/sdk)' }).Count | Should -Be 0
        # vCenter 6.5 to 6.7: the same folder through the filter. prefix and the value wrapper.
        $r6 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:PreludeX + $folders + "`$global:VcGen = 'rest'`n") -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc; `$global:Calls | Out-File '$($script:Work)/calls-x9.txt'" -WorkingDirectory $script:Work
        $r6.ExitCode | Should -Be 0 -Because $r6.Output
        ($r6.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape("netManagementNetwork DMZ-Mgmt (NIC 2) folder Prod/UAG"))
        $calls6 = @(Get-Content (Join-Path $script:Work 'calls-x9.txt'))
        @($calls6 | Where-Object { $_ -match '/rest/vcenter/folder\?filter\.type=VIRTUAL_MACHINE&filter\.parent_folders=group-v3 ' }).Count | Should -Be 1
        @($calls6 | Where-Object { $_ -match '/rest/vcenter/vm\?filter\.names=UAG5&filter\.folders=group-v21 ' }).Count | Should -Be 1
        # The default of this stand-in: no folder in the datacenter, the VM at its top. No folder key, one note.
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $flat0 = $r0.Output -replace '\s+', ' '
        $flat0 | Should -Match 'Prepared INI for UAG5: 5 keys set \('
        $flat0 | Should -Match '- folder: no VM folder; the new UAG3DEPLOY is created at the top level of its datacenter, as the placement it copies'
        $flat0 | Should -Not -Match 'netManagementNetwork DMZ-Mgmt \(NIC 2\) folder ' -Because 'no folder key is filled'
    }
    It 'apply with a VM folder (0.11.3): the prepared INI of the run folder carries the folder, the child deploys from it and the seven checks pass' {
        $pkgF = New-StandInPackage 'pkg-fold'
        $outF = Join-Path $script:Work 'out-fold'
        $folders = "`$global:VcFolders = @{ 'group-v3' = @(@{ folder = 'group-v11'; name = 'Prod' }); 'group-v11' = @(@{ folder = 'group-v21'; name = 'UAG' }) }`n`$global:VcVmFolder = 'group-v21'`n"
        $argsF = $script:XArgs.Replace($script:PkgD, $pkgF).Replace($script:OutD, $outF)
        $ovaF = Join-Path $pkgF 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:PreludeX.Replace($script:PkgD, $pkgF) + $folders) -Arguments "$argsF -OvaPath '$ovaF' -VCenter vcenter.example.test -VCenterCredential `$vc $($script:XApply)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match '\[OvfDeployed\] UAG3DEPLOY'
        $flat | Should -Match '\[ok\] 7\. configuration against the INI' -Because 'folder is an OVF property: listed, not compared'
        $flat | Should -Match '\[verified\] UAG3DEPLOY'
        $run = Get-ChildItem (Join-Path $outF 'runs') | Select-Object -First 1
        $text = [IO.File]::ReadAllText((Join-Path $run.FullName 'deploy' 'UAG5' 'UAG3DEPLOY.prepared.ini'))
        $text | Should -Match '(?m)^folder=Prod/UAG$'
        $text | Should -Match '(?m)^target=vi://administrator%40vsphere\.local@vcenter\.example\.test/DC%20Two/host/Cluster%20B/esx2\.example\.test$'
        $st = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        @($st.prepared.fills).Count | Should -Be 6
        @($st.prepared.fills | Where-Object { $_.key -eq 'folder' })[0].value | Should -Be 'Prod/UAG'
        (Get-FileHash $script:DiscIni).Hash | Should -Be $script:DiscHash -Because 'the INI of the administrator is never written'
    }
    It 'with no console and no -VCenter, or with -NoPlacementDiscovery, a missing key is an error as in 0.9.0' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'the INI names no vCenter in target and -VCenter was not given; the placement is not discovered'
        $flat | Should -Match '\[General\] target is missing'
        $flat | Should -Match 'validation error\(s\)\. Nothing was done'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc -NoPlacementDiscovery; `$global:Calls | Out-File '$($script:Work)/calls-x2.txt'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        $flat2 = $r2.Output -replace '\s+', ' '
        $flat2 | Should -Match '\[ignored\] -VCenter: -NoPlacementDiscovery reads no placement from vCenter'
        $flat2 | Should -Match '\[General\] target is missing'; $flat2 | Should -Match '\[General\] ds is missing'
        @(Get-Content (Join-Path $script:Work 'calls-x2.txt') | Where-Object { $_ -match 'vcenter' }).Count | Should -Be 0 -Because 'no vCenter call without a target and without the discovery'
        # A row without a source and no -OvaPath: the error of 0.9.0.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -VCenter vcenter.example.test -VCenterCredential `$vc" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        ($r3.Output -replace '\s+', ' ') | Should -Match '\[General\] source is missing'
    }
    It 'a refused vCenter login is sent once: not repeated at the 6.x endpoint, and not a second time by the VM-name lookup after the discovery' {
        # Only the network keys are missing in this INI, so the dry run has no error of its own and reaches the lookup.
        $netOnly = (($script:DeployIniBase -split "`n") | Where-Object { $_ -notmatch '^(netInternet|netManagementNetwork)=' }) -join "`n"
        [IO.File]::WriteAllText((Join-Path $script:DIni2 'netonly.ini'), $netOnly.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'netonly.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG5,Prod,9443,netonly.ini,Y,UAG3DEPLOY`n")
        $wrong = '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "WrongPw99!" -AsPlainText -Force))' + "`n"
        $a = "-Mode Deploy -Workbook '$($script:Work)/netonly.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$($script:PkgD)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:OutD)n' -ThrottleLimit 1 -VCenterCredential `$vc"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:PreludeX + $wrong) -Arguments "$a; `$global:Calls | Out-File '$($script:Work)/calls-x7.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match ([regex]::Escape('ERROR: vCenter API login at vcenter.example.test:443 failed: HTTP 401: POST https://vcenter.example.test:443/api/session failed (the vCenter login was refused: wrong user name or password). (seen by the placement discovery; not tried a second time).'))
        $flat | Should -Not -Match 'admin SAML' -Because 'a refused vCenter login is not explained as an appliance''s'
        $flat | Should -Not -Match 'Validation passed' -Because 'the run stops before the plan'
        $r.Output | Should -Not -Match 'WrongPw99'
        $calls = @(Get-Content (Join-Path $script:Work 'calls-x7.txt'))
        @($calls | Where-Object { $_ -match '^POST https://vcenter[^ ]*/api/session' }).Count | Should -Be 1 -Because 'a wrong password is sent once per run'
        @($calls | Where-Object { $_ -match '/rest/com/vmware/cis/session' }).Count | Should -Be 0 -Because 'only HTTP 404 leads to the 6.x endpoint'
        @($calls | Where-Object { $_ -match 'vcenter' }).Count | Should -Be 1
        Test-Path "$($script:OutD)n" | Should -BeFalse
    }
    It 'apply: the prepared INI is written to the run folder, the child reads its launch copy with -noSSLVerify, the vCenter calls skip the certificate check and the appliance calls do not' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "$($script:XArgs) -OvaPath '$($script:Ova)' -VCenter vcenter.example.test -VCenterCredential `$vc $($script:XApply); `$global:Tls | Out-File '$($script:Work)/tls-x3.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Prepared INI of UAG5: .*UAG3DEPLOY\.prepared\.ini'
        $flat | Should -Match 'FAKE uagdeploy: ini=\S*UAG3DEPLOY\.launch\.ini'
        $flat | Should -Match 'FAKE uagdeploy: noSSLVerify=True' -Because '-noSSLVerify is passed to the stock script by default'
        $flat | Should -Match 'RAW TARGET: vi://administrator%40vsphere\.local:\*{8}@vcenter\.example\.test/DC%20Two/host/Cluster%20B/esx2\.example\.test' -Because 'the launch copy adds the password to the built target, and the console relay masks it'
        $flat | Should -Match '\[ok\] 7\. configuration against the INI' -Because 'check 7 reads the prepared INI'
        $flat | Should -Match '\[ok\] 1\. VM in vCenter'
        $r.Output | Should -Not -Match 'VcPw1234'
        $run = Get-ChildItem (Join-Path $script:OutD 'runs') | Select-Object -First 1
        $script:DiscRun = $run.FullName
        $pp = Join-Path $run.FullName 'deploy' 'UAG5' 'UAG3DEPLOY.prepared.ini'
        Test-Path $pp | Should -BeTrue
        $text = [IO.File]::ReadAllText($pp)
        $text | Should -Match '(?m)^target=vi://administrator%40vsphere\.local@vcenter\.example\.test/DC%20Two/host/Cluster%20B/esx2\.example\.test$'
        $text | Should -Match '(?m)^ds=Datastore 5$'
        # Every line of the administrator's INI is in the prepared one, unchanged and in order: the fills are additions.
        $prepLines = @($text -split "`n"); $at = -1
        foreach ($l in @([IO.File]::ReadAllText($script:DiscIni) -split "`n")) { $at = [array]::IndexOf($prepLines, $l, $at + 1); $at | Should -BeGreaterThan -1 -Because "the line '$l' of the administrator's INI is kept" }
        $st = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'verified'; $st.steps.prepare.result | Should -Be 'ok'; @($st.prepared.fills).Count | Should -Be 5
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.version | Should -Be ([regex]::Match([IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1')), "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value)
        $m.parameters.OvaPath | Should -Be $script:Ova; $m.parameters.VCenter | Should -Be 'vcenter.example.test'; $m.parameters.DatacenterFolder | Should -Be ''
        $m.parameters.NoPlacementDiscovery | Should -BeFalse; $m.parameters.RenameOld | Should -BeFalse; $m.parameters.OldVmSuffix | Should -Be '-old'; $m.parameters.ForcePowerOff | Should -BeFalse
        $m.parameters.VerifyVCenterCertificate | Should -BeFalse; $m.parameters.NoIntelligence | Should -BeFalse; @($m.parameters.IntelligenceCredentials.PSObject.Properties).Count | Should -Be 0 -Because 'no credentials file in this run: the name-to-path table of 0.10.1 is empty'
        (Get-FileHash $script:DiscIni).Hash | Should -Be $script:DiscHash
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'VcPw1234' -SimpleMatch -Quiet) | Should -BeFalse -Because $f.FullName }
        @(Get-ChildItem $run.FullName -Recurse -Filter '*.launch.ini').Count | Should -Be 0
        $tls = @(Get-Content (Join-Path $script:Work 'tls-x3.txt'))
        $vc = @($tls | Where-Object { $_ -match ' https://vcenter\.' }); $app = @($tls | Where-Object { $_ -match ' https://(uag1-adm\.|198\.51\.100\.30|192\.0\.2\.30)' })
        $vc.Count | Should -BeGreaterThan 5; $app.Count | Should -BeGreaterThan 5
        @($vc | Where-Object { $_ -notmatch 'skip=True$' }) | Should -BeNullOrEmpty -Because 'the script''s vCenter calls skip the certificate check by default'
        @($app | Where-Object { $_ -notmatch 'skip=False$' }) | Should -BeNullOrEmpty -Because 'the calls to the appliances keep verifying unless -SkipCertificateCheck'
    }
    It '-Resume restores the values from the manifest and reuses the prepared INI of the run folder: the same placement, no placement call, nothing asked' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "-Resume '$($script:DiscRun)' -NoAddressProbe -VCenterCredential `$vc $($script:XApply) -ThrottleLimit 1; `$global:Calls | Out-File '$($script:Work)/calls-x4.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'Prepared INI for UAG5: 5 keys set \(disc\.ini is the source; it is not written; reused from the run folder, nothing asked again\)'
        $flat | Should -Match ([regex]::Escape("From VM UAG5 (DC Two, Cluster B, host esx2.example.test, DRS off): target vi://")) -Because 'the state record keeps the source of each fill: the block of the resume has the form of the dry run'
        $calls = Get-Content (Join-Path $script:Work 'calls-x4.txt')
        @($calls | Where-Object { $_ -match '/api/vcenter/(datacenter|cluster|host|network)|/api/vcenter/vm/vm-5 ' }).Count | Should -Be 0
    }
    It '-VerifyVCenterCertificate turns both back: the vCenter calls verify, uagdeploy.ps1 is started without -noSSLVerify, the note of the switch replaces the note of the default' {
        $pkg = New-StandInPackage 'pkg-verify'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$pkg'") `
                -Arguments "-Mode Deploy -Workbook '$($script:Work)/full.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Work)/outverify' -ThrottleLimit 1 -VCenterCredential `$vc -VerifyVCenterCertificate $($script:XApply); `$global:Tls | Out-File '$($script:Work)/tls-x5.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match '\[note\] -VerifyVCenterCertificate: the script''s vCenter calls accept a trusted certificate only, and uagdeploy\.ps1 is started without -noSSLVerify'
        $flat | Should -Not -Match 'vCenter certificate not verified'
        $flat | Should -Match 'FAKE uagdeploy: noSSLVerify=False'
        $tls = @(Get-Content (Join-Path $script:Work 'tls-x5.txt'))
        $vc = @($tls | Where-Object { $_ -match ' https://vcenter\.' })
        $vc.Count | Should -BeGreaterThan 2
        @($vc | Where-Object { $_ -notmatch 'skip=False$' }) | Should -BeNullOrEmpty
        $m = Get-Content (Join-Path (Get-ChildItem (Join-Path $script:Work 'outverify' 'runs') | Select-Object -First 1).FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.VerifyVCenterCertificate | Should -BeTrue
        @(Get-ChildItem (Join-Path $script:Work 'outverify') -Recurse -Filter '*.prepared.ini').Count | Should -Be 0 -Because 'a complete INI is deployed as it is: no prepared INI'
    }
    It 'with -VerifyVCenterCertificate the plan predicts the fingerprint prompt of OVF Tool; without it, none' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "-Mode Deploy -Workbook '$($script:Work)/full.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$($script:PkgD)/uagdeploy.ps1' -NoAddressProbe -OutputRoot '$($script:OutD)x' -ThrottleLimit 1 -VerifyVCenterCertificate -NoVCenterCheck" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match '- OVF Tool may ask to accept the vCenter certificate fingerprint'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX -Arguments "-Mode Deploy -Workbook '$($script:Work)/full.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$($script:PkgD)/uagdeploy.ps1' -NoAddressProbe -OutputRoot '$($script:OutD)x' -ThrottleLimit 1 -NoVCenterCheck" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        ($r2.Output -replace '\s+', ' ') | Should -Not -Match 'certificate fingerprint'
    }
    It 'a uagdeploy.ps1 which declares no -noSSLVerify gets a note, and the note of the default speaks for the vCenter calls only' {
        $old = New-StandInPackage 'pkg-old'
        $f = Join-Path $old 'uagdeploy.ps1'
        # The stand-in as an older package: no -noSSLVerify in its parameter block; it prints what arrives unbound.
        $t = [IO.File]::ReadAllText($f).Replace('[switch] $noSSLVerify, ', '').Replace('Write-Host "FAKE uagdeploy: noSSLVerify=$([bool]$noSSLVerify)"', 'Write-Host "FAKE uagdeploy: extra arguments: [$($args -join '' '')]"')
        $t = $t -replace '(?m)^# The stock switch of uagdeploy\.ps1[^\n]*\n', ''
        $t | Should -Not -Match 'noSSLVerify'
        [IO.File]::WriteAllText($f, $t)
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$old'") `
                -Arguments "-Mode Deploy -Workbook '$($script:Work)/full.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$old/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Work)/outold' -ThrottleLimit 1 -VCenterCredential `$vc $($script:XApply)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match ([regex]::Escape("[note] vCenter certificate not verified (the default): the script's vCenter calls accept any certificate. -VerifyVCenterCertificate verifies them."))
        $flat | Should -Match 'the uagdeploy\.ps1 in use declares no -noSSLVerify parameter \(the 26\.09 script does\), so the switch is not passed'
        $flat | Should -Match 'FAKE uagdeploy: extra arguments: \[\]' -Because 'a parameter the script in use does not declare is never passed'
        $r.Output | Should -Not -Match 'and OVF Tool accept any certificate'
    }
    It 'on a console: the OVA, the vCenter and its credential are asked, the placement is shown, a no opens the numbered lists, the folder above the datacenter is asked once' {
        # A package of its own: the apply above left the VM UAG3DEPLOY in the first one.
        $script:PkgC = New-StandInPackage 'pkg-disc-console'
        $script:PreludeXC = $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$($script:PkgC)'")
        $script:XArgsC = $script:XArgs.Replace("'$($script:PkgD)/uagdeploy.ps1'", "'$($script:PkgC)/uagdeploy.ps1'").Replace("'$($script:OutD)'", "'$($script:OutD)c'")
        $script:OvaC = Join-Path $script:PkgC 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        $r = Invoke-ScriptOnConsole -Prelude $script:PreludeXC -Arguments $script:XArgsC -Answers @(
            $script:OvaC,                      # the OVA for disc.ini
            'vcenter.example.test',            # the vCenter Server
            'administrator@vsphere.local', 'SECURE:VcPw1234!',
            'n',                               # the same placement? no: the lists
            '2',                               # datacenter: DC Two
            '1',                               # cluster: Cluster A (DRS on, so no host question)
            '',                                # datastore: the one entry, by Enter
            '1',                               # Internet (NIC 1): DMZ-Internet
            '2',                               # Management (NIC 2): DMZ-Mgmt
            'Prod/Site A'                      # the folder above the datacenter
        ) -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Flat | Should -Match "The appliance being replaced, VM 'UAG5' \(vm-5, POWERED_ON\), in vCenter vcenter\.example\.test:"
        $r.Flat | Should -Match 'cluster : Cluster B \(DRS off: OVF Tool needs the ESXi host\)'
        $r.Flat | Should -Match 'Deploy the new UAG3DEPLOY to the same placement\? \(Y/n\): <<n>>'
        $r.Flat | Should -Match 'One choice only; press Enter to take it: <<>>' -Because 'a list of one entry is shown and confirmed'
        $r.Flat | Should -Match ([regex]::Escape('From the numbered lists (DC Two in the vCenter folder Prod/Site A, Cluster A, DRS on): target vi://administrator%40vsphere.local@vcenter.example.test/Prod/Site%20A/DC%20Two/host/Cluster%20A'))
        $r.Flat | Should -Match ([regex]::Escape("From the OVA question: source $($script:OvaC)"))
        $r.Flat | Should -Match 'DRY RUN: nothing was created'
        $r.Output | Should -Not -Match 'To repeat this run' -Because 'only the full walk prints the command line'
        $r.Output | Should -Not -Match 'VcPw1234'
        (Get-FileHash $script:DiscIni).Hash | Should -Be $script:DiscHash
    }
    It 'on a console: Enter at the one question deploys to the same placement, with the ESXi host since DRS is off there' {
        $r = Invoke-ScriptOnConsole -Prelude $script:PreludeXC -Arguments "$($script:XArgsC) -OvaPath '$($script:OvaC)' -VCenter vcenter.example.test -VCenterCredential `$vc -DatacenterFolder ''" -Answers @('') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Flat | Should -Match 'Deploy the new UAG3DEPLOY to the same placement\? \(Y/n\): <<>>'
        $r.Flat | Should -Match ([regex]::Escape("From VM UAG5 (DC Two, Cluster B, host esx2.example.test, DRS off): target vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B/esx2.example.test"))
        $r.Flat | Should -Not -Match 'vCenter folder above the datacenter' -Because '-DatacenterFolder given (also empty: the top level) is never asked for'
    }
    It '-VCenter written as a URL is kept as host[:port]: in the plan, in the command line of a guided run and in the manifest' {
        $pkg = New-StandInPackage 'pkg-vcform'; $out = Join-Path $script:Work 'out-vcform'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$pkg'") `
                -Arguments "-Mode Deploy -Workbook '$($script:Work)/disc.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$out' -ThrottleLimit 1 -OvaPath '$pkg/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova' -VCenter 'https://vcenter.example.test:443/ui' -VCenterCredential `$vc $($script:XApply)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        ($r.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape('target vi://administrator%40vsphere.local@vcenter.example.test/DC%20Two/host/Cluster%20B/esx2.example.test'))
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.VCenter | Should -BeExactly 'vcenter.example.test' -Because 'the manifest keeps the host, never the text as typed'
        (Get-Content (Join-Path $run.FullName 'manifest.json') -Raw) | Should -Not -Match 'https://vcenter\.example\.test:443/ui'
        # The full walk echoes the same form (every value of the walk is given, so nothing is asked).
        $rc = Invoke-ScriptOnConsole -Prelude $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$pkg'") `
                -Arguments "-Guide -Mode Deploy -Workbook '$($script:Work)/disc.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($out)c' -ThrottleLimit 1 -OvaPath '$pkg/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova' -VCenter 'https://vcenter.example.test:8443/ui' -NoVCenterCheck -NoPlacementDiscovery -Only NoSuchRow" -Answers @() -WorkingDirectory $script:Work
        $rc.Flat | Should -Match 'To repeat this run without questions:.* -VCenter vcenter\.example\.test:8443( `)? '
        $rc.Output | Should -Not -Match 'https://vcenter\.example\.test:8443/ui'
    }
    It 'a password inside an INI''s own source URL is in no console line and in no file of the run, deployed as it is or replaced by -OvaPath' {
        $pkg = New-StandInPackage 'pkg-urlpw'
        $ini = Join-Path $script:DIni2 'urlpw.ini'
        [IO.File]::WriteAllText($ini, ($script:DeployIniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30') -replace '(?m)^source=.*$', 'source=https://dluser:IniUrlPw55@files.example.test/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'urlpw.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,urlpw.ini,Y,UAG3DEPLOY`n")
        $prelude = $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$pkg'")
        $base = "-Mode Deploy -Workbook '$($script:Work)/urlpw.csv' -IniFolder '$($script:DIni2)' -UagDeployScript '$pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -VCenterCredential `$vc"
        # Deployed as it is: the dry run warns, the apply runs; the value is hidden everywhere.
        $logs = Join-Path $script:Work 'logs-urlpw'
        $out1 = Join-Path $script:Work 'out-urlpw1'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $prelude -Arguments "$base -OutputRoot '$out1' -AuditLog '$logs/' -ErrorLog '$logs/' $($script:XApply)" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match 'source is a URL with a user name or a password before its host \(hidden\)'
        $flat | Should -Match ([regex]::Escape('[General] source is a URL (https://***@files.example.test/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova)'))
        $r.Output | Should -Not -Match 'IniUrlPw55'
        $run1 = Get-ChildItem (Join-Path $out1 'runs') | Select-Object -First 1
        foreach ($f in (@(Get-ChildItem $run1.FullName -Recurse -File) + @(Get-ChildItem $logs -File) + @(Get-ChildItem $pkg -File))) { (Select-String -Path $f.FullName -Pattern 'IniUrlPw55' -SimpleMatch -Quiet) | Should -BeFalse -Because "the password of the source URL must not be in $($f.FullName)" }
        @(Get-ChildItem $run1.FullName -Recurse -Filter '*.prepared.ini').Count | Should -Be 0 -Because 'nothing was filled, so the child read a launch copy of the INI as it is'
        # Replaced by -OvaPath: the plan, the state file and the run log name the replaced source without its user information.
        # (A package of its own: the stub vCenter knows a VM by the log the stand-in child left in its package.)
        $out2 = Join-Path $script:Work 'out-urlpw2'; $pkg2 = New-StandInPackage 'pkg-urlpw2'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeX.Replace("`$global:FakePkg = '$($script:PkgD)'", "`$global:FakePkg = '$pkg2'") `
                -Arguments "$($base.Replace("'$pkg/uagdeploy.ps1'", "'$pkg2/uagdeploy.ps1'")) -OutputRoot '$out2' -OvaPath '$pkg2/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova' $($script:XApply)" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        # 0.11.20: the script prints the full path of -OvaPath, with the separators of the platform.
        ($r2.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape("From -OvaPath: source $([IO.Path]::GetFullPath("$pkg2/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova")) (the INI says https://***@files.example.test/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova)"))
        $r2.Output | Should -Not -Match 'IniUrlPw55'
        $run2 = Get-ChildItem (Join-Path $out2 'runs') | Select-Object -First 1
        foreach ($f in (Get-ChildItem $run2.FullName -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'IniUrlPw55' -SimpleMatch -Quiet) | Should -BeFalse -Because "the password of the replaced URL must not be in $($f.FullName)" }
        $st = Get-Content (Join-Path $run2.FullName 'state' 'UAG3.json') -Raw | ConvertFrom-Json
        $st.prepared.fills[0].previous | Should -Be 'https://***@files.example.test/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        (Get-Content (Join-Path $run2.FullName 'run.log') -Raw) | Should -Match ([regex]::Escape("in place of the INI's own source 'https://***@files.example.test/"))
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Mode Cycle -InPlace with -RenameOld, the hard power-off question and the guard (0.10.0)' {
    BeforeAll {
        function New-StandInPackage { param([string]$Leaf)
            $p = Join-Path $script:Work $Leaf
            Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
            [IO.File]::WriteAllText((Join-Path $p 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
            return $p
        }
        $script:RIni = Join-Path $script:Work 'rini'; $null = New-Item -ItemType Directory -Path $script:RIni -Force
        # The replacement takes the addresses AND the VM name of the appliance it replaces; it boots quiesced.
        [IO.File]::WriteAllText((Join-Path $script:RIni 'same5.ini'), $script:DeployIniBase.Replace('%NAME%', 'UAG5').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'rename.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,same5.ini,Y,UAG5`n")
        # Two rows under new VM names for the guard and the restore: UAG5 -> UAG5NEW, UAG6 -> UAGFAIL (its child fails).
        [IO.File]::WriteAllText((Join-Path $script:RIni 'new5.ini'), $script:DeployIniBase.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('quiesceMode=false', 'quiesceMode=true'))
        [IO.File]::WriteAllText((Join-Path $script:RIni 'fail6.ini'), $script:DeployIniBase.Replace('%NAME%', 'UAGFAIL').Replace('%IP0%', '192.0.2.60').Replace('%IP1%', '198.51.100.60'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'guard.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,Order,VmName`nuag5-adm.example.test,UAG5,Prod,9443,new5.ini,Y,1,UAG5`nuag6-adm.example.test,UAG6,Prod,9443,fail6.ini,Y,2,UAG6`n")
        $script:RQuiesced = @'
$s1 = $global:Store['sys1'] | ConvertFrom-Json; $s1.quiesceMode = $true; $global:Store['sys1'] = ($s1 | ConvertTo-Json -Depth 20)
$a1 = $global:Store['uag1'] | ConvertFrom-Json -Depth 100; $a1.systemSettings.quiesceMode = $true; $a1.generalSettings.ip0 = '192.0.2.50'; $a1.generalSettings.ip1 = '198.51.100.50'; $global:Store['uag1'] = ($a1 | ConvertTo-Json -Depth 100)
'@
        function Get-RenamePrelude { param([string]$Pkg, [string]$More = '') return ($script:Prelude + "`n`$global:FakePkg = '$Pkg'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n" + $script:RQuiesced + "`n" + $More + "`n") }
        function Get-RenameArgs { param([string]$Pkg, [string]$Out, [string]$Workbook = 'rename.csv') return "-Mode Cycle -Workbook '$($script:Work)/$Workbook' -IniFolder '$($script:RIni)' -UagDeployScript '$Pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$Out' -Credential `$global:Cred -VCenterCredential `$vc -ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30" }
        function Get-StubDump { param([string]$Tag) return "; `$global:Soap | Out-File '$($script:Work)/soap$Tag.txt'; `$global:Calls | Out-File '$($script:Work)/calls$Tag.txt'; `$global:VmNames | ConvertTo-Json | Out-File '$($script:Work)/names$Tag.json'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power$Tag.json'" }
    }
    It 'dry run: the pre-flight wants the suffixed name free and one VM under the old name, listing the VMs in the way with their ids; another suffix passes' {
        $pkg = New-StandInPackage 'pkg-ren0'; $out = Join-Path $script:Work 'out-ren0'
        $taken = "`$global:VmNames['vm-7'] = 'UAG5-old'; `$global:Power['vm-7'] = 'POWERED_OFF'"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg $taken) -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld") -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        ($r.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape("-RenameOld: a VM named 'UAG5-old' exists in vCenter vcenter.example.test (vm-7 POWERED_OFF). The check of the suffixed name looks at the whole vCenter, as the rename may fail on such a VM (a rename which fails stops the row before any downtime)"))
        $r.Output | Should -Match 'Pre-deployment checks failed'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg $taken) -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld -OldVmSuffix _2606") -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        ($r2.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape("-RenameOld: the old VM 'UAG5' (vm-5) is renamed to 'UAG5_2606' after its export, before its shutdown; the name 'UAG5_2606' is free, and the replacement takes the name 'UAG5'"))
        ($r2.Output -replace '\s+', ' ') | Should -Match '2\. rename the old VM to <its name>_2606, through vCenter 3\. shutdown'
        ($r2.Output -replace '\s+', ' ') | Should -Match 'Name Old VM Renamed to New VM Addresses -+ -+ -+ -+ -+ UAG5 UAG5 UAG5_2606 UAG5 192\.0\.2\.50, 198\.51\.100\.50' -Because 'the in-place table names the rename of each row'
        ($r2.Output -replace '\s+', ' ') | Should -Match 'UAG5 UAG5 after the rename of the old VM UAG5 \(vm-5\) POWERED_ON' -Because 'the lookup table: the name of the new VM is free once the old VM is renamed'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg "`$global:VmNames['vm-9'] = 'UAG5'; `$global:Power['vm-9'] = 'POWERED_OFF'") -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld; `$global:Calls | Out-File '$($script:Work)/calls-ren0.txt'") -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1 -Because $r3.Output
        ($r3.Output -replace '\s+', ' ') | Should -Match ([regex]::Escape("-InPlace: 2 VMs are named 'UAG5' in vCenter vcenter.example.test (vm-5 POWERED_ON, vm-9 POWERED_OFF); the script does not choose between them"))
        @(Get-Content (Join-Path $script:Work 'calls-ren0.txt') | Where-Object { $_ -match '/sdk|/power' }).Count | Should -Be 0 -Because 'a dry run renames nothing and powers nothing'
        Test-Path $out | Should -BeFalse
    }
    It 'the whole walk for a cycle under the old VM name, every credential typed: the questions, the plan and the phrase with the rename, yes; export, rename, shutdown, guard, child, import, into service' {
        $pkg = New-StandInPackage 'pkg-ren7'; $out = Join-Path $script:Work 'out-ren7'
        # Only the switches which keep the run short and offline are given; the walk asks for everything else, and never for these.
        $given = "-Guide -NoAddressProbe -ThrottleLimit 1 -PackageRelease 26.09 -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -SettleTimeoutMinutes 1 -SettlePollSeconds 5 -SettleStableCount 1 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30"
        $r = Invoke-ScriptOnConsole -Prelude (Get-RenamePrelude $pkg) -Arguments ($given + (Get-StubDump '7')) -Answers @(
            'Cycle', (Join-Path $script:Work 'rename.csv'), $out, (Join-Path $pkg 'uagdeploy.ps1'), '', $script:RIni,   # the mode, the workbook, the output folder, uagdeploy.ps1, the OVA (Enter keeps the INI's), the INI folder
            '2', 'y', 'y', '',                                                                                       # in place, rename yes, import yes, the checklist yes (Enter)
            '', 'SECURE:VcPw1234!',                                                                                  # the vCenter credential at the plan: the user of the target by Enter
            'yes', 'CYCLE 1',                                                                                        # "Run it now?", the confirmation phrase
            'SECURE:Root1234!', 'SECURE:Root1234!', 'SECURE:Sup3rSecretPw!', 'SECURE:Sup3rSecretPw!', 'SECURE:UemPw1234!',  # root twice, admin twice, the UEM console password
            '', 'SECURE:Sup3rSecretPw!'                                                                              # the UAG local admin of the appliance being replaced (admin by Enter)
        ) -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Output | Should -Not -Match '<<END>>' -Because 'every question had its answer'
        # The walk: every question once, in its order; one enabled row needs no rows question.
        $at = foreach ($q in 'What should this run do?', 'Workbook listing the appliances', 'Output folder of the run folders', "Omnissa's uagdeploy.ps1 (uagdeploy.psm1", 'OVA of the new appliances', 'Folder of the deployment INI files',
                             'How are the appliances replaced?', 'Rename the old VMs? (y/N)', 'Import the export into each new appliance', 'Print the retirement checklist', 'One enabled row: the run takes UAG5.', 'To repeat this run without questions:') { $r.Flat.IndexOf($q) }
        $at | ForEach-Object { $_ | Should -BeGreaterThan -1 }
        ($at -join ',') | Should -Be (($at | Sort-Object) -join ',')
        $r.Flat | Should -Match 'To repeat this run without questions:.*-Mode Cycle.*-InPlace( `)? -RenameOld( `)? -ImportAfterDeploy( `)? -RetireOld.*-NoAddressProbe.*-ShutdownWaitSeconds 30'
        # One prompt per credential: the vCenter credential typed at the plan serves the lookup, the rename, the guard, the launch copy and check 1.
        foreach ($once in 'Password for user administrator@vsphere\.local: ', 'Password for user admin: ', '(?m)^\s*root password for NEW appliances', '(?m)^\s*admin password for NEW appliances', 'UEM console password for the \[AirwatchTunnelGateway\] sections') {
            ([regex]::Matches($r.Output, $once)).Count | Should -Be 1 -Because "one prompt for: $once"
        }
        # The plan and the phrase name the rename.
        $r.Flat | Should -Match ([regex]::Escape("-RenameOld: the old VM 'UAG5' (vm-5) is renamed to 'UAG5-old' after its export, before its shutdown; the name 'UAG5-old' is free, and the replacement takes the name 'UAG5'"))
        $r.Flat | Should -Match 'Name Old VM Renamed to New VM Addresses -+ -+ -+ -+ -+ UAG5 UAG5 UAG5-old UAG5 192\.0\.2\.50, 198\.51\.100\.50'
        $r.Flat | Should -Match ([regex]::Escape('Each old VM is renamed and shut down after its export, when the console is free; its new VM is deployed on its addresses.'))
        $r.Flat | Should -Match 'Steps per block: 1\. export old, each row 2\. rename the old VM to <its name>-old, through vCenter 3\. shutdown'
        $r.Flat | Should -Match 'a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a question in this console'
        $r.Flat | Should -Match '\[note\] -RenameOld: each old VM is renamed to <its name>-old after its export'
        $r.Flat | Should -Match 'DRY RUN: nothing was created, nothing was sent to any appliance'
        $r.Flat | Should -Match 'Run it now\? \(yes/no\): <<yes>> Going on in this process, as with -Apply\.'
        # The confirmation: the replacement on a line of its own, what the run does as bullets, then the phrase.
        $r.Flat | Should -Match 'About to REPLACE 1 appliance in 1 block \(the largest holds 1 row\): uag5-adm\.example\.test -> UAG5 This run: - CREATES virtual machines - RENAMES each old VM to <its name>-old - SHUTS DOWN the appliances being replaced after their export - IMPORTS the saved configuration into the new ones - puts the new ones INTO SERVICE on the old addresses'
        # The run.
        $r.Flat | Should -Match ([regex]::Escape("[renamed] 'UAG5' (vm-5) renamed to 'UAG5-old'"))
        $r.Flat | Should -Match ([regex]::Escape("no VM named 'UAG5' in vCenter vcenter.example.test: the name is free for the replacement")) -Because 'the guard looks the INI name up right before the launch'
        $r.Flat | Should -Match 'FAKE uagdeploy: noSSLVerify=True'
        # 0.11.7: the guard wrote the record nameSeen right before the launch, so the VM is new since the launch.
        $r.Flat | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG5' \(vm-50, new since the launch\) is POWERED_ON" -Because 'the replacement carries the old VM''s own name'
        $r.Flat | Should -Match '\[done\] UAG5: in service'
        $r.Flat | Should -Match ([regex]::Escape("1. The old VM is powered off in vCenter with its disks under the name 'UAG5-old' (renamed from 'UAG5' by -RenameOld): it is the rollback"))
        $r.Flat | Should -Match '\| UAG5-old\s+\| UAG5\s+\|' -Because 'the startup notice names the old VM under the name it carries now'
        $r.Flat | Should -Match ([regex]::Escape("Next: the replaced appliances are powered off in vCenter under their suffixed names (the rollback: power the new VM off, rename it or delete it, rename the old VM back to its own name, power it on); keep them for the soak period"))
        (Get-Content (Join-Path $script:Work 'soap7.txt')) | Should -Be @('RetrieveServiceContent cookie=False action=urn:vim25/6.5', 'Login cookie=False action=urn:vim25/6.5', 'Rename_Task cookie=True action=urn:vim25/6.5', 'Logout cookie=True action=urn:vim25/6.5')
        (Get-Content (Join-Path $script:Work 'names7.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5-old'
        (Get-Content (Join-Path $script:Work 'power7.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_OFF'
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        $script:RenRun = $run.FullName; $script:RenPkg = $pkg
        $st = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'done'
        foreach ($step in 'export', 'rename', 'shutdown', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $st.steps.$step.result | Should -Be 'ok' -Because $step }
        $st.steps.PSObject.Properties['guard'] | Should -BeNullOrEmpty -Because 'a launch let pass writes no step'
        $st.oldVm.id | Should -Be 'vm-5'; $st.oldVm.name | Should -Be 'UAG5'; $st.oldVm.renamedTo | Should -Be 'UAG5-old'
        @((Import-Csv (Join-Path $run.FullName 'results.csv')) | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'rename:ok', 'shutdown:ok', 'deploy:ok', 'verify:ok', 'import:ok', 'verify2:ok', 'cutover:ok')
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.RenameOld | Should -BeTrue; $m.parameters.OldVmSuffix | Should -Be '-old'; $m.parameters.ForcePowerOff | Should -BeFalse; $m.parameters.InPlace | Should -BeTrue
        $m.parameters.ImportAfterDeploy | Should -BeTrue; $m.parameters.RetireOld | Should -BeTrue; $m.parameters.Apply | Should -BeTrue -Because 'yes at "Run it now?" is the -Apply run'
        $calls = @(Get-Content (Join-Path $script:Work 'calls7.txt'))
        $iExport = ($calls | Select-String -Pattern '^GET https://uag5-adm[^ ]*/rest/v1/config/settings ' | Select-Object -First 1).LineNumber
        $iRename = ($calls | Select-String -Pattern '/sdk auth= soap=Rename_Task' | Select-Object -First 1).LineNumber
        $iShut = ($calls | Select-String -Pattern 'vm-5/guest/power\?action=shutdown' | Select-Object -First 1).LineNumber
        $iGuard = ($calls | Select-String -Pattern 'api/vcenter/vm\?names=UAG5 ' | Where-Object { $_.LineNumber -gt $iShut } | Select-Object -First 1).LineNumber
        $iExport | Should -BeLessThan $iRename -Because 'the rename follows the export'
        $iRename | Should -BeLessThan $iShut -Because 'the rename comes before any downtime'
        $iShut | Should -BeLessThan $iGuard
        @($calls | Where-Object { $_ -match '/sdk auth= soap=Login' }).Count | Should -Be 1
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) { foreach ($needle in 'VcPw1234', 'soap-cookie-123456', 'Root1234', 'Sup3rSecretPw', 'UemPw1234') { (Select-String -Path $f.FullName -Pattern $needle -SimpleMatch -Quiet) | Should -BeFalse -Because "$needle in $($f.FullName)" } }
        $r.Output | Should -Not -Match 'soap-cookie-123456|VcPw1234|Root1234|Sup3rSecretPw|UemPw1234' -Because 'no typed secret is echoed; the session cookie and the launch target of the child are masked'
    }
    It 'a run folder written before 0.10.0 keeps the automatic hard stop on -Resume, with a note; the rename switch comes back from the manifest' {
        $mf = Join-Path $script:RenRun 'manifest.json'
        $m = Get-Content $mf -Raw | ConvertFrom-Json -Depth 20
        $m.version = '0.9.0'; $m.parameters.PSObject.Properties.Remove('ForcePowerOff')
        [IO.File]::WriteAllText($mf, ($m | ConvertTo-Json -Depth 20))
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $script:RenPkg) -Arguments "-Resume '$($script:RenRun)' -NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -ThrottleLimit 1" -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat | Should -Match '\[note\] the run folder was written by 0\.9\.0, before the question of the hard power-off: this resume keeps the automatic hard stop the run started with, as with -ForcePowerOff'
        $flat | Should -Match '-ForcePowerOff: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a hard power-off without a question'
        $flat | Should -Match '2\. rename the old VM to <its name>-old, through vCenter' -Because '-RenameOld comes back from the manifest'
        $flat | Should -Match '\[resume\] UAG5: done earlier in this run'
    }
    It 'a refused guest shutdown on a console: the question takes only the whole word; no leaves the VM running, takes the rename back and deploys nothing' {
        $pkg = New-StandInPackage 'pkg-ren10'; $out = Join-Path $script:Work 'out-ren10'
        $r = Invoke-ScriptOnConsole -Prelude (Get-RenamePrelude $pkg '$global:RefuseGuest = 400') -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld -Apply" + (Get-StubDump '10')) -Answers @('CYCLE 1', 'y', 'no') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $r.Flat | Should -Match "'UAG5-old' is still powered on: the guest shutdown was refused\. Force a hard power-off\? \(yes/no\): <<y>> Type the whole word: yes or no\."
        $r.Flat | Should -Match 'shutdown declined:'
        $r.Flat | Should -Match 'the hard power-off was declined at the question \(-ForcePowerOff allows it without a question\)'
        $r.Flat | Should -Match "the old VM carries its own name 'UAG5' again"
        $r.Output | Should -Not -Match 'FAKE uagdeploy' -Because 'nothing is deployed for the row'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        (Get-Content (Join-Path $script:Work 'names10.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5' -Because 'the rename is taken back'
        (Get-Content (Join-Path $script:Work 'power10.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON' -Because 'the old appliance keeps serving'
        @(Get-Content (Join-Path $script:Work 'soap10.txt') | Where-Object { $_ -like 'Rename_Task*' }).Count | Should -Be 2
        @(Get-Content (Join-Path $script:Work 'calls10.txt') | Where-Object { $_ -match 'power\?action=stop' }).Count | Should -Be 0
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        $script:DeclinedRun = $run.FullName; $script:DeclinedPkg = $pkg
        $st = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'failed'; $st.steps.shutdown.result | Should -Be 'failed'; $st.steps.shutdown.detail | Should -Match '^shutdown declined:'
        $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty
        $st.oldVm.renamedTo | Should -Be ''
        (Import-Csv (Join-Path $run.FullName 'results.csv') | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'rename:ok', 'shutdown:failed')
    }
    It 'the resume after a declined hard power-off: the rename runs again, yes at the question powers the VM off hard, and the cycle goes on to the end' {
        $r = Invoke-ScriptOnConsole -Prelude (Get-RenamePrelude $script:DeclinedPkg '$global:RefuseGuest = 400') `
                -Arguments ("-Resume '$($script:DeclinedRun)' -NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30" + (Get-StubDump '10r')) `
                -Answers @('CYCLE 1', 'yes') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r.Flat | Should -Match '2\. rename the old VM to <its name>-old, through vCenter' -Because '-RenameOld comes back from the manifest'
        $r.Flat | Should -Match '\[resume\] export done earlier'
        $r.Flat | Should -Match ([regex]::Escape("[renamed] 'UAG5' (vm-5) renamed to 'UAG5-old'"))
        $r.Flat | Should -Match "'UAG5-old' is still powered on: the guest shutdown was refused\. Force a hard power-off\? \(yes/no\): <<yes>>"
        $r.Flat | Should -Match 'hard power-off confirmed at the question; hard stop'
        $r.Flat | Should -Match 'powered off \(hard stop\)'
        $r.Flat | Should -Match '\[done\] UAG5: in service'
        (Get-Content (Join-Path $script:Work 'names10r.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5-old'
        (Get-Content (Join-Path $script:Work 'power10r.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_OFF'
        @(Get-Content (Join-Path $script:Work 'calls10r.txt') | Where-Object { $_ -match 'vm-5/power\?action=stop' }).Count | Should -Be 1
        $st = Get-Content (Join-Path $script:DeclinedRun 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.state | Should -Be 'done'; $st.steps.shutdown.result | Should -Be 'ok'; $st.steps.shutdown.detail | Should -Match 'powered off \(hard\)'
        $st.oldVm.id | Should -Be 'vm-5'; $st.oldVm.renamedTo | Should -Be 'UAG5-old'
    }
    It 'with no console, and with -NoGuide on a console, the hard power-off is declined without a question and the switch is named' {
        $pkg = New-StandInPackage 'pkg-ren10b'; $out = Join-Path $script:Work 'out-ren10b'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg '$global:RefuseGuest = 400') -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld -Apply -Force" + (Get-StubDump '10b')) -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat | Should -Match 'no console to ask at: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off'
        $flat | Should -Match 'left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question'
        $r.Output | Should -Not -Match 'FAKE uagdeploy'
        (Get-Content (Join-Path $script:Work 'power10b.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON'
        $out2 = Join-Path $script:Work 'out-ren10n'
        $r2 = Invoke-ScriptOnConsole -Prelude (Get-RenamePrelude $pkg '$global:RefuseGuest = 400') -Arguments ((Get-RenameArgs $pkg $out2) + " -InPlace -RenameOld -Apply -Force -NoGuide" + (Get-StubDump '10n')) -Answers @('yes') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1 -Because $r2.Output
        $r2.Flat | Should -Match '\[note\] -NoGuide: no question is asked, so a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off'
        $r2.Flat | Should -Match 'left powered on: -NoGuide asks no question before a hard power-off; -ForcePowerOff allows it without a question'
        $r2.Output | Should -Not -Match 'Force a hard power-off\?'
        $r2.Output | Should -Match 'ANSWERS-LEFT: 1' -Because 'nothing was asked'
        (Get-Content (Join-Path $script:Work 'power10n.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON'
        @(Get-Content (Join-Path $script:Work 'calls10n.txt') | Where-Object { $_ -match 'power\?action=stop' }).Count | Should -Be 0
    }
    It 'vCenter 6.5 to 6.7 with -ForcePowerOff: the 6.x login, a 404 on the guest shutdown taken as refused, the hard stop at /power/stop without a question, the rename, the cycle to the end' {
        $pkg = New-StandInPackage 'pkg-ren6x'; $out = Join-Path $script:Work 'out-ren6x'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg "`$global:VcGen = 'rest'; `$global:RefuseGuest = 404") -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld -ForcePowerOff -Apply -Force" + (Get-StubDump '6x')) -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat | Should -Match '-ForcePowerOff: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a hard power-off without a question'
        $flat | Should -Match 'the guest shutdown was refused \(HTTP 404[^)]*\); hard stop'
        $flat | Should -Match 'powered off \(hard stop\)'
        $flat | Should -Match ([regex]::Escape("[renamed] 'UAG5' (vm-5) renamed to 'UAG5-old'"))
        $flat | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG5' \(vm-50, new since the launch\) is POWERED_ON" -Because 'check 1 reads the 6.x list under value'
        $flat | Should -Match '\[done\] UAG5: in service'
        $calls = @(Get-Content (Join-Path $script:Work 'calls6x.txt'))
        @($calls | Where-Object { $_ -match 'vcenter[^ ]*/api/' -and $_ -notmatch '/api/session' }).Count | Should -Be 0 -Because 'every helper takes the 6.x paths'
        @($calls | Where-Object { $_ -match '^POST https://vcenter[^ ]*/rest/vcenter/vm/vm-5/guest/power\?action=shutdown' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '^POST https://vcenter[^ ]*/rest/vcenter/vm/vm-5/power/stop ' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -match '/rest/vcenter/vm\?filter\.names=UAG5-old ' }).Count | Should -BeGreaterThan 0
        (Get-Content (Join-Path $script:Work 'names6x.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5-old'
        (Get-Content (Join-Path $script:Work 'power6x.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_OFF'
        $m = Get-Content (Join-Path (Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1).FullName 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.ForcePowerOff | Should -BeTrue
    }
    It 'a failed child under the old VM name leaves a half-made VM holding it: the old VM serves again under its suffixed name (action needed); -Resume lets OVF Tool replace this one VM and finishes the cycle' {
        $pkg = New-StandInPackage 'pkg-half'; $out = Join-Path $script:Work 'out-half'
        # The stand-in fails this once: it leaves its log (the half-made VM 'UAG5', vm-50, never powered on) and no success line.
        $f = Join-Path $pkg 'uagdeploy.ps1'; $good = [IO.File]::ReadAllText($f)
        $bad = $good.Replace("if (`$name -eq 'UAGFAIL')", 'if ($true)')
        $bad | Should -Not -Be $good
        [IO.File]::WriteAllText($f, $bad)
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg "`$global:Power['vm-50'] = 'POWERED_OFF'") -Arguments ((Get-RenameArgs $pkg $out) + " -InPlace -RenameOld -Apply -Force" + (Get-StubDump 'h1')) -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat | Should -Match ([regex]::Escape("[action needed] the old VM (vm-5) is powered on again and serves, but keeps its suffixed name 'UAG5-old': a VM named 'UAG5' (vm-50 POWERED_OFF) holds the original name (the rename back looks at the whole vCenter: when this VM sits in another folder, the rename back can be done by hand in vCenter). Its own name is 'UAG5'."))
        $flat | Should -Match 'Needing action: 1'
        (Get-Content (Join-Path $script:Work 'namesh1.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5-old'
        (Get-Content (Join-Path $script:Work 'powerh1.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON' -Because 'the old appliance serves again'
        @(Get-Content (Join-Path $script:Work 'soaph1.txt') | Where-Object { $_ -like 'Rename_Task*' }).Count | Should -Be 1 -Because 'no rename back onto a name another VM holds'
        $run = (Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1).FullName
        @((Import-Csv (Join-Path $run 'results.csv')) | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'rename:ok', 'shutdown:ok', 'deploy:failed', 'restore:partial')
        $st = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.oldVm.id | Should -Be 'vm-5'; $st.oldVm.renamedTo | Should -Be 'UAG5-old'; $st.leftoverVm.id | Should -Be 'vm-50'
        # The resume: the stand-in works again; vCenter is as the first run left it (the old VM under its suffixed name, the half-made VM under 'UAG5').
        [IO.File]::WriteAllText($f, $good)
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg "`$global:VmNames['vm-5'] = 'UAG5-old'; `$global:HalfMade = @('UAG5')") `
                -Arguments ("-Resume '$run' -NoAddressProbe -Credential `$global:Cred -VCenterCredential `$vc -Apply -Force -ThrottleLimit 1 -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -CutoverWaitSeconds 30 -ShutdownWaitSeconds 30" + (Get-StubDump 'h2')) -WorkingDirectory $script:Work
        $flat2 = $r2.Output -replace '\s+', ' '
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $flat2 | Should -Match ([regex]::Escape("-RenameOld: the old VM (vm-5) carries the suffixed name 'UAG5-old' already"))
        $flat2 | Should -Match "a VM named 'UAG5' exists in vCenter.*it is the VM left by the earlier attempt of this run" -Because 'the pre-flight names the one VM OVF Tool may replace'
        $flat2 | Should -Match ([regex]::Escape("a VM named 'UAG5' (vm-50 POWERED_OFF) exists in vCenter vcenter.example.test and ovftool --overwrite replaces it: the VM left by the earlier attempt of this row, named in the pre-flight")) -Because 'the guard lets pass the VM the pre-flight named, by its id'
        $flat2 | Should -Match 'FAKE uagdeploy: ini=.*UAG5\.launch\.ini'
        # 0.11.7: the stand-in keeps the id of the VM it replaces, the one the guard let ovftool --overwrite replace.
        $flat2 | Should -Match "\[ok\] 1\. VM in vCenter: VM 'UAG5' \(vm-50, under the id of the VM the run let ovftool --overwrite replace\) is POWERED_ON"
        $flat2 | Should -Match '\[done\] UAG5: in service'
        @(Get-Content (Join-Path $script:Work 'soaph2.txt') | Where-Object { $_ -like 'Rename_Task*' }).Count | Should -Be 0 -Because 'the old VM carries the suffixed name already: the rename is skipped'
        (Get-Content (Join-Path $script:Work 'namesh2.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'UAG5-old'
        (Get-Content (Join-Path $script:Work 'powerh2.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_OFF' -Because 'the old VM is the rollback again'
        $st2 = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st2.state | Should -Be 'done'; $st2.steps.rename.result | Should -Be 'skipped'; $st2.steps.deploy.result | Should -Be 'ok'
    }
    It 'the guard stops a launch when a VM holds the name of the replacement, and a failed child is followed by the power-on and the rename back' {
        # Row 1 (UAG5 -> UAG5NEW): a VM named UAG5NEW appears between the pre-flight and the launch. Row 2
        # (UAG6 -> UAGFAIL): the child fails after the rename and the shutdown.
        $pkg = New-StandInPackage 'pkg-guard'; $out = Join-Path $script:Work 'out-guard'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-RenamePrelude $pkg "`$global:AppearAfterShutdown = @{ 'vm-88' = 'UAG5NEW' }") -Arguments ((Get-RenameArgs $pkg $out 'guard.csv') + " -InPlace -RenameOld -ContinueOnError -Apply -Force" + (Get-StubDump 'g')) -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $flat | Should -Match ([regex]::Escape("not launched: a VM named 'UAG5NEW' exists in vCenter vcenter.example.test (vm-88 POWERED_ON); uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. It is not a VM this run made or was told to replace"))
        $r.Output | Should -Not -Match 'FAKE uagdeploy: ini=\S*UAG5NEW' -Because 'nothing is launched for the row the guard stopped'
        $flat | Should -Match 'FAKE uagdeploy: ini=\S*UAGFAIL\.launch\.ini'
        $flat | Should -Match ([regex]::Escape("[restored] 'UAG6' powered on again and renamed back from 'UAG6-old' (the replacement is absent); -Resume renames it, shuts it down again and deploys"))
        $names = Get-Content (Join-Path $script:Work 'namesg.json') -Raw | ConvertFrom-Json
        $power = Get-Content (Join-Path $script:Work 'powerg.json') -Raw | ConvertFrom-Json
        $names.'vm-5' | Should -Be 'UAG5' -Because 'the old VM of the stopped launch carries its own name again'
        $power.'vm-5' | Should -Be 'POWERED_ON' -Because 'the old VM of the stopped launch is put back'
        $names.'vm-88' | Should -Be 'UAG5NEW'; $power.'vm-88' | Should -Be 'POWERED_ON' -Because 'the VM in the way is never touched'
        $names.'vm-6' | Should -Be 'UAG6'; $power.'vm-6' | Should -Be 'POWERED_ON'
        $run = Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1
        $csv = Import-Csv (Join-Path $run.FullName 'results.csv')
        @($csv | Where-Object Name -eq 'UAG5' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'rename:ok', 'shutdown:ok', 'guard:failed', 'restore:ok')
        @($csv | Where-Object Name -eq 'UAG6' | ForEach-Object { "$($_.Step):$($_.Result)" }) | Should -Be @('export:ok', 'rename:ok', 'shutdown:ok', 'deploy:failed', 'restore:ok')
        $s5 = Get-Content (Join-Path $run.FullName 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $s5.state | Should -Be 'failed'; $s5.steps.guard.result | Should -Be 'failed'; $s5.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty
        $s5.oldVm.renamedTo | Should -Be ''
        @(Get-Content (Join-Path $script:Work 'soapg.txt') | Where-Object { $_ -like 'Rename_Task*' }).Count | Should -Be 4 -Because 'two renames and two renames back'
        @(Get-Content (Join-Path $script:Work 'soapg.txt') | Where-Object { $_ -like 'Logout*' }).Count | Should -Be 4 -Because 'every Web Services session is logged out'
        @(Get-Content (Join-Path $script:Work 'callsg.txt') | Where-Object { $_ -match 'vm-88/' }).Count | Should -Be 0
    }
}

Describe 'UAG-Automated-Deploy.ps1 Workspace ONE Intelligence credentials (0.10.0)' {
    BeforeAll {
        $script:PkgI = Join-Path $script:Work 'pkg-intel'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:PkgI -Recurse
        [IO.File]::WriteAllText((Join-Path $script:PkgI 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:IIni2 = Join-Path $script:Work 'intel-ini'; $null = New-Item -ItemType Directory -Path $script:IIni2 -Force
        $ini = $script:DeployIniBase.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30') + "`n[WorkspaceOneIntelligenceDataSettings]`nname=intel1`nenabled=true`n"
        $script:IntelIni = Join-Path $script:IIni2 'intel.ini'
        [IO.File]::WriteAllText($script:IntelIni, $ini)
        $script:IntelHash = (Get-FileHash $script:IntelIni).Hash
        $script:IntelFile = Join-Path $script:Work 'intel-credentials.json'
        [IO.File]::WriteAllText($script:IntelFile, '{"content":"IntelFileContent-never-read"}')
        [IO.File]::WriteAllText((Join-Path $script:Work 'intel.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,intel.ini,Y,UAG3DEPLOY`n")
        $script:PreludeI = $script:Prelude + "`n`$global:FakePkg = '$($script:PkgI)'`n`$global:Live['stats1'] = `$global:Live['stats4']`n" + $script:PwD + "`n"
        $script:IArgs2 = "-Mode Deploy -Workbook '$($script:Work)/intel.csv' -IniFolder '$($script:IIni2)' -UagDeployScript '$($script:PkgI)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -OutputRoot '$($script:Work)/out-intel' -ThrottleLimit 1 -VCenterCredential `$vc"
    }
    It 'with no console a missing credentials file is the dry-run error naming both parameters' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeI -Arguments $script:IArgs2 -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 1
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match "names the Workspace ONE Intelligence settings 'intel1'"
        $flat | Should -Match "Name the file with -IntelligenceCredentials @\{ 'intel1' = '<file>' \}, or pass -NoIntelligence"
        $flat | Should -Match 'validation error\(s\)\. Nothing was done'
    }
    It '-IntelligenceCredentials fills the pointer and creates the settings section; -NoIntelligence leaves the dependent section out with its warning; the INI is never written' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeI -Arguments "$($script:IArgs2) -IntelligenceCredentials @{ INTEL1 = '$($script:IntelFile)' }" -WorkingDirectory $script:Work
        $flat = $r.Output -replace '\s+', ' '
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat | Should -Match ([regex]::Escape("Prepared INI for UAG3: 2 keys set (intel.ini is the source; it is not written) From -IntelligenceCredentials: [WorkspaceOneIntelligenceSettings1] name intel1 (the settings section is created) [WorkspaceOneIntelligenceSettings1] encodedCredentialsFile $([IO.Path]::GetFullPath($script:IntelFile))"))
        $r.Output | Should -Not -Match 'IntelFileContent' -Because 'only the path travels; the file is never read'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeI -Arguments "$($script:IArgs2) -NoIntelligence" -WorkingDirectory $script:Work
        $flat2 = $r2.Output -replace '\s+', ' '
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $flat2 | Should -Match '\[note\] -NoIntelligence: a Workspace ONE Intelligence section whose credentials file is missing is left out of the prepared INI'
        $flat2 | Should -Match ([regex]::Escape("[WorkspaceOneIntelligenceDataSettings] is left out of the prepared INI: no credentials file for the Workspace ONE Intelligence settings 'intel1' (-NoIntelligence); configure it in the Admin UI after the deployment"))
        $flat2 | Should -Match ([regex]::Escape("Prepared INI for UAG3: 0 keys set, 1 section left out (intel.ini is the source; it is not written) Left out: [WorkspaceOneIntelligenceDataSettings] no credentials file for the Workspace ONE Intelligence settings 'intel1' (-NoIntelligence)"))
        (Get-FileHash $script:IntelIni).Hash | Should -Be $script:IntelHash
    }
    It 'on a console the script asks for the file; an apply writes the pointer into the prepared INI, and the manifest holds the name and the path of the file (0.10.1)' {
        $r = Invoke-ScriptOnConsole -Prelude $script:PreludeI -Arguments $script:IArgs2 -Answers @('y', $script:IntelFile) -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match "Do you have the Workspace ONE Intelligence credentials file for 'intel1'\? \(y/N\): <<y>>"
        $r.Flat | Should -Match ([regex]::Escape("From the credentials question: [WorkspaceOneIntelligenceSettings1] name intel1 (the settings section is created) [WorkspaceOneIntelligenceSettings1] encodedCredentialsFile $([IO.Path]::GetFullPath($script:IntelFile))"))
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r1 = Invoke-ScriptOnConsole -Prelude $script:PreludeI -Arguments $script:IArgs2 -Answers @('') -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $r1.Flat | Should -Match ([regex]::Escape("(no at the credentials question); configure it in the Admin UI after the deployment")) -Because 'Enter is no (y/N): Intelligence is left off'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:PreludeI -Arguments "$($script:IArgs2) -IntelligenceCredentials @{ intel1 = '$($script:IntelFile)' } -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0" -WorkingDirectory $script:Work
        $run = Get-ChildItem (Join-Path $script:Work 'out-intel' 'runs') | Select-Object -First 1
        $run | Should -Not -BeNullOrEmpty -Because $r2.Output
        $m = Get-Content (Join-Path $run.FullName 'manifest.json') -Raw | ConvertFrom-Json
        # 0.10.1: the manifest keeps the name and the path, never the file's content.
        @($m.parameters.IntelligenceCredentials.PSObject.Properties.Name) | Should -Be @('intel1')
        [string]$m.parameters.IntelligenceCredentials.intel1 | Should -Be ([IO.Path]::GetFullPath($script:IntelFile))
        $credText = [IO.File]::ReadAllText($script:IntelFile)
        if ($credText.Trim()) { (Get-Content (Join-Path $run.FullName 'manifest.json') -Raw) | Should -Not -Match ([regex]::Escape($credText.Trim())) -Because 'the file is never read' }
        $pp = Join-Path $run.FullName 'deploy' 'UAG3' 'UAG3DEPLOY.prepared.ini'
        Test-Path $pp | Should -BeTrue
        $created = ([IO.File]::ReadAllText($pp) -split '(?m)^\[WorkspaceOneIntelligenceSettings1\]\r?\n')[1]
        $created | Should -Match '(?m)^name=intel1$' -Because 'the settings section is created at the end of the prepared INI'
        $created | Should -Match ('(?m)^encodedCredentialsFile=' + [regex]::Escape($script:IntelFile) + '$')
        ($r2.Output -replace '\s+', ' ') | Should -Match 'FAKE uagdeploy: ini=.*UAG3DEPLOY\.launch\.ini'
        foreach ($f in (Get-ChildItem $run.FullName -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'IntelFileContent' -SimpleMatch -Quiet) | Should -BeFalse -Because "the content of the credentials file is never copied ($($f.FullName))" }
    }
}
