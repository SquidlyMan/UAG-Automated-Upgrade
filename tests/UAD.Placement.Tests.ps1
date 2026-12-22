# UAG-Automated-Deploy.ps1 0.10.0: the vCenter client on both API generations, the certificate flag of
# the vCenter calls, the placement readers and the target builder, the
# line-level edits of an INI text, the rename through the vSphere Web
# Services API and the Workspace ONE Intelligence references. Invoke-WebRequest
# is a stub with a route table; nothing reaches a network. Every 6.x shape and
# the Web Services sequence are not yet proven (docs/NOT-YET-PROVEN.md); these
# tests pin the shapes, not a live vCenter.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    # The certificate default as the script sets it, before any test changes the flag.
    $script:VcSkipCertDefault = $script:VcSkipCert
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:Cred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'Vc<Secret>&Pw1' -AsPlainText -Force))
    $script:Calls = [System.Collections.Generic.List[object]]::new()
    $script:Routes = [ordered]@{}
    function Invoke-WebRequest {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $bodyText = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
        $script:Calls.Add([pscustomobject]@{ Line = "$Method $Uri"; Headers = $Headers; Body = $bodyText; ContentType = $ContentType; Skip = [bool]$SkipCertificateCheck })
        foreach ($k in $script:Routes.Keys) { if ("$Method $Uri" -match $k) { return (& $script:Routes[$k] "$Uri" $Method $bodyText $Headers) } }
        throw "STUB: unexpected $Method $Uri"
    }
    function Reset-Stub { $script:Calls.Clear(); $script:Routes = [ordered]@{}; $script:UagVcFlavor = @{}; $script:VcSkipCert = $false }
    function JsonText([string]$t) { return New-StubResponse -ContentType 'application/json' -Content $t }
    function NoContent { return New-StubResponse -StatusCode 204 -ContentType '' -Content '' }
}

Describe 'The vCenter session on two API generations (0.10.0)' {
    It 'logs in at /api/session and remembers the generation api' {
        Reset-Stub
        $script:Routes['^POST https://vc\.example\.test:443/api/session$'] = { New-StubResponse -StatusCode 201 -ContentType 'application/json' -Content '"tok-api-1234"' }
        Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred | Should -Be 'tok-api-1234'
        Get-UagVcFlavor -VcHost 'VC.example.test' -Port 443 | Should -Be 'api'
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Headers['Authorization'] | Should -Match '^Basic '
    }
    It 'falls back to the 6.x login only on HTTP 404, reads the token from the value wrapper and masks it' {
        Reset-Stub
        $script:Routes['^POST https://vc\.example\.test:443/api/session$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['^POST https://vc\.example\.test:443/rest/com/vmware/cis/session$'] = { JsonText '{"value":"tok-rest-1234"}' }
        Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred | Should -Be 'tok-rest-1234'
        Get-UagVcFlavor -VcHost 'vc.example.test' -Port 443 | Should -Be 'rest'
        @($script:Calls | ForEach-Object Line) | Should -Be @('POST https://vc.example.test:443/api/session', 'POST https://vc.example.test:443/rest/com/vmware/cis/session')
        (Protect-Text 'x tok-rest-1234 y') | Should -Be 'x ******** y'
    }
    It 'never tries the other endpoint after a 401: a wrong password is sent once' {
        Reset-Stub
        $script:Routes['^POST https://vc\.example\.test:443/api/session$'] = { throw (New-StubHttpError -StatusCode 401) }
        $script:Routes['/rest/com/vmware/cis/session$'] = { throw 'STUB: the 6.x login must not be tried after a 401' }
        { Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred } | Should -Throw '*HTTP 401*'
        $script:Calls.Count | Should -Be 1
        $script:UagVcFlavor.Count | Should -Be 0
    }
    It 'takes no other failure for a 6.x vCenter: a 403 and a 500 are final, a 401 on the 6.x endpoint is final too' {
        foreach ($code in 403, 500, 503) {
            Reset-Stub
            $script:Routes['/api/session$'] = [scriptblock]::Create("throw (New-StubHttpError -StatusCode $code)")
            { Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred } | Should -Throw "*HTTP $code*"
            $script:Calls.Count | Should -Be 1 -Because "HTTP $code is no sign of the 6.x generation"
        }
        Reset-Stub
        $script:Routes['/api/session$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['/rest/com/vmware/cis/session$'] = { throw (New-StubHttpError -StatusCode 401) }
        { Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred } | Should -Throw '*HTTP 401*'
        $script:Calls.Count | Should -Be 2
        $script:UagVcFlavor.Count | Should -Be 0 -Because 'a refused login remembers no generation'
    }
    It 'a refused vCenter login reads as one on both generations (not as an appliance with admin SAML on); an appliance keeps its own hint' {
        Reset-Stub
        $script:Routes['/api/session$'] = { throw (New-StubHttpError -StatusCode 401) }
        $err = ''
        try { $null = Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred } catch { $err = $_.Exception.Message }
        $err | Should -Be 'HTTP 401: POST https://vc.example.test:443/api/session failed (the vCenter login was refused: wrong user name or password).'
        Reset-Stub
        $script:Routes['/api/session$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['/rest/com/vmware/cis/session$'] = { throw (New-StubHttpError -StatusCode 401) }
        $err = ''
        try { $null = Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred } catch { $err = $_.Exception.Message }
        $err | Should -Be 'HTTP 401: POST https://vc.example.test:443/rest/com/vmware/cis/session failed (the vCenter login was refused: wrong user name or password).'
        $err | Should -Not -Match 'appliance|SAML|Vc<Secret>'
        Reset-Stub
        $script:Routes['^GET https://uag1-adm\.example\.test:9443/rest/v1/config/settings$'] = { throw (New-StubHttpError -StatusCode 401) }
        { Invoke-UagRequest -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/settings' -Headers @{} -TimeoutSec 30 } |
            Should -Throw '*HTTP Basic refused: wrong password, or the local admin is disabled because admin SAML is enabled on the appliance*'
    }
    It 'names both endpoints when both answer 404 (an ESXi host, or another server)' {
        Reset-Stub
        $script:Routes['session$'] = { throw (New-StubHttpError -StatusCode 404) }
        { Get-UagVCenterSession -VcHost 'esx.example.test' -Port 443 -Credential $script:Cred } | Should -Throw '*neither /api/session*nor /rest/com/vmware/cis/session*it is not a vCenter Server*'
        $script:Calls.Count | Should -Be 2
    }
    It 'remembers the generation per host and port' {
        Reset-Stub
        $script:Routes['^POST https://vc6\.example\.test:443/api/session$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['^POST https://vc6\.example\.test:443/rest/com/vmware/cis/session$'] = { JsonText '{"value":"tok-rest-0001"}' }
        $script:Routes['^POST https://vc8\.example\.test:8443/api/session$'] = { JsonText '"tok-api-0001"' }
        $null = Get-UagVCenterSession -VcHost 'vc6.example.test' -Port 443 -Credential $script:Cred
        $null = Get-UagVCenterSession -VcHost 'vc8.example.test' -Port 8443 -Credential $script:Cred
        Get-UagVcFlavor -VcHost 'vc6.example.test' -Port 443 | Should -Be 'rest'
        Get-UagVcFlavor -VcHost 'vc8.example.test' -Port 8443 | Should -Be 'api'
        Get-UagVcFlavor -VcHost 'never-seen.example.test' -Port 443 | Should -Be 'api' -Because 'a host never logged in reads as the 7 and 8 generation'
        Get-UagVcUri -VcHost 'vc6.example.test' -Port 443 -Path '/vcenter/vm' -Query ([ordered]@{ names = 'A B'; clusters = 'domain-c8' }) | Should -Be 'https://vc6.example.test:443/rest/vcenter/vm?filter.names=A%20B&filter.clusters=domain-c8'
        Get-UagVcUri -VcHost 'vc8.example.test' -Port 8443 -Path '/vcenter/vm' -Query ([ordered]@{ names = 'A B'; clusters = 'domain-c8' }) | Should -Be 'https://vc8.example.test:8443/api/vcenter/vm?names=A%20B&clusters=domain-c8'
    }
    It 'names the older API in the console once per vCenter, at the login of the preparation, and never for a vCenter under /api' {
        $script:Notes = [System.Collections.Generic.List[string]]::new()
        function Write-UiNote { param([string]$T, [string]$I = '  ') $script:Notes.Add($T) }
        Reset-Stub; $script:UagVcFlavorNoted = @{}
        $script:Routes['^POST https://vc6\.example\.test:443/api/session$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['^POST https://vc6\.example\.test:443/rest/com/vmware/cis/session$'] = { JsonText '{"value":"tok-rest-0002"}' }
        $script:Routes['^POST https://vc8\.example\.test:443/api/session$'] = { JsonText '"tok-api-0002"' }
        $ctx = @{}
        (Get-UagPreparationSession -Context $ctx -VcHost 'vc6.example.test' -Port 443 -Credential $script:Cred).Token | Should -Be 'tok-rest-0002'
        (Get-UagPreparationSession -Context $ctx -VcHost 'vc8.example.test' -Port 443 -Credential $script:Cred).Token | Should -Be 'tok-api-0002'
        $script:Notes.Count | Should -Be 1 -Because 'only the vCenter whose login fell back is named'
        $script:Notes[0] | Should -Match '^\[note\] vCenter vc6\.example\.test: the older API under /rest is in use \(vSphere 6\.5 to 6\.7; /api/session answered 404\)'
        $script:Notes[0] | Should -Match 'not yet proven in the authors'' lab'
        Write-UagVcFlavorNote -VcHost 'VC6.example.test' -Port 443
        Write-UagVcFlavorNote -VcHost 'never-seen.example.test' -Port 443
        $script:Notes.Count | Should -Be 1 -Because 'one note per vCenter and process, whatever the letter case of the host'
    }
}

Describe 'The vCenter helpers on both generations (0.10.0)' {
    It 'api (vSphere 7 and 8): the name query, the VM by id, the power state and actions, the logout' {
        Reset-Stub
        $script:Routes['^GET https://vc\.example\.test:443/api/vcenter/vm\?names=UAG%201$'] = { JsonText '[{"name":"UAG 1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET https://vc\.example\.test:443/api/vcenter/vm/vm-5$'] = { JsonText '{"name":"UAG 1","power_state":"POWERED_ON","disks":{},"nics":{}}' }
        $script:Routes['^GET https://vc\.example\.test:443/api/vcenter/vm/vm-9$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['^GET https://vc\.example\.test:443/api/vcenter/vm/vm-5/power$'] = { JsonText '{"state":"POWERED_ON"}' }
        $script:Routes['^POST https://vc\.example\.test:443/api/vcenter/vm/vm-5/(guest/power\?action=shutdown|power\?action=(stop|start))$'] = { NoContent }
        $script:Routes['^DELETE https://vc\.example\.test:443/api/session$'] = { NoContent }
        $f = @(Find-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 'tok-helper-1' -Name 'UAG 1')
        $f.Count | Should -Be 1; $f[0].vm | Should -Be 'vm-5'
        $script:Calls[0].Headers['vmware-api-session-id'] | Should -Be 'tok-helper-1'
        $v = Get-UagVCenterVmById -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5'
        $v.name | Should -Be 'UAG 1'; $v.power_state | Should -Be 'POWERED_ON'; $v.vm | Should -Be 'vm-5'
        Get-UagVCenterVmById -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-9' | Should -BeNullOrEmpty -Because 'HTTP 404 means no VM holds this id any more'
        Get-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' | Should -Be 'POWERED_ON'
        foreach ($a in 'shutdown', 'stop', 'start') { Invoke-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -Action $a }
        Close-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Token 't'
        @($script:Calls | ForEach-Object Line)[-4..-1] | Should -Be @(
            'POST https://vc.example.test:443/api/vcenter/vm/vm-5/guest/power?action=shutdown', 'POST https://vc.example.test:443/api/vcenter/vm/vm-5/power?action=stop',
            'POST https://vc.example.test:443/api/vcenter/vm/vm-5/power?action=start', 'DELETE https://vc.example.test:443/api/session')
    }
    It 'rest (vSphere 6.5 to 6.7): the base path /rest, the filter. prefix, the value wrapper, /power/stop and /power/start, the 6.x logout' {
        Reset-Stub; $script:UagVcFlavor['vc.example.test:443'] = 'rest'
        $script:Routes['^GET https://vc\.example\.test:443/rest/vcenter/vm\?filter\.names=UAG1$'] = { JsonText '{"value":[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]}' }
        $script:Routes['^GET https://vc\.example\.test:443/rest/vcenter/vm\?filter\.names=NONE$'] = { JsonText '{"value":[]}' }
        $script:Routes['^GET https://vc\.example\.test:443/rest/vcenter/vm/vm-5$'] = { JsonText '{"value":{"name":"UAG1","power_state":"POWERED_OFF","disks":[],"nics":[]}}' }
        $script:Routes['^GET https://vc\.example\.test:443/rest/vcenter/vm/vm-5/power$'] = { JsonText '{"value":{"state":"POWERED_OFF"}}' }
        $script:Routes['^POST https://vc\.example\.test:443/rest/vcenter/vm/vm-5/(guest/power\?action=shutdown|power/(stop|start))$'] = { New-StubResponse -StatusCode 200 -ContentType '' -Content '' }
        $script:Routes['^DELETE https://vc\.example\.test:443/rest/com/vmware/cis/session$'] = { New-StubResponse -StatusCode 200 -ContentType '' -Content '' }
        @(Find-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'UAG1')[0].vm | Should -Be 'vm-5'
        @(Find-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Name 'NONE').Count | Should -Be 0
        (Get-UagVCenterVmById -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5').power_state | Should -Be 'POWERED_OFF'
        Get-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' | Should -Be 'POWERED_OFF'
        foreach ($a in 'shutdown', 'stop', 'start') { Invoke-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -Action $a }
        Close-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Token 't'
        @($script:Calls | ForEach-Object Line)[-4..-1] | Should -Be @(
            'POST https://vc.example.test:443/rest/vcenter/vm/vm-5/guest/power?action=shutdown', 'POST https://vc.example.test:443/rest/vcenter/vm/vm-5/power/stop',
            'POST https://vc.example.test:443/rest/vcenter/vm/vm-5/power/start', 'DELETE https://vc.example.test:443/rest/com/vmware/cis/session')
        @($script:Calls | Where-Object { $_.Line -match '/api/' }).Count | Should -Be 0 -Because 'no helper mixes the generations'
    }
    It 'a 404 on the 6.x guest shutdown is a refused guest shutdown: the hard stop with -ForcePowerOff, declined without it' {
        function Test-UiInteractive { return $false }
        Reset-Stub; $script:UagVcFlavor['vc.example.test:443'] = 'rest'
        $script:Power = 'POWERED_ON'
        $script:Routes['^GET .*/rest/vcenter/vm/vm-5/power$'] = { JsonText ('{"value":{"state":"' + $script:Power + '"}}') }
        $script:Routes['^POST .*/rest/vcenter/vm/vm-5/guest/power\?action=shutdown$'] = { throw (New-StubHttpError -StatusCode 404) }
        $script:Routes['^POST .*/rest/vcenter/vm/vm-5/power/stop$'] = { $script:Power = 'POWERED_OFF'; New-StubResponse -StatusCode 200 -ContentType '' -Content '' }
        $r = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 0
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'declined'
        ($r.Lines -join "`n") | Should -Match 'UAG5: the guest shutdown was refused \(HTTP 404'
        $r.Lines[-1] | Should -Match '-ForcePowerOff allows it without a question$'
        @($script:Calls | Where-Object { $_.Line -match '/power/stop$' }).Count | Should -Be 0
        $r2 = Stop-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -TimeoutSeconds 0 -ForcePowerOff
        $r2.Ok | Should -BeTrue; $r2.Method | Should -Be 'hard'
        ($r2.Lines -join "`n") | Should -Match 'the guest shutdown was refused \(HTTP 404[^)]*\); hard stop[\s\S]*powered off \(hard stop\)'
        @($script:Calls | Where-Object { $_.Line -eq 'POST https://vc.example.test:443/rest/vcenter/vm/vm-5/power/stop' }).Count | Should -Be 1
    }
}

Describe 'The certificate flag of the vCenter calls (0.10.0)' {
    BeforeAll {
        # Every vCenter call of the script: the REST helpers and the Web Services request.
        $script:AllVcCalls = {
            $script:Routes['/api/session$'] = { param($u, $m) if ($m -eq 'DELETE') { NoContent } else { JsonText '"tok-cert-1234"' } }
            $script:Routes['/api/vcenter/vm\?names='] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
            $script:Routes['/api/vcenter/vm/vm-5/power$'] = { JsonText '{"state":"POWERED_ON"}' }
            $script:Routes['/api/vcenter/vm/vm-5/'] = { NoContent }
            $script:Routes['/api/vcenter/vm/vm-5$'] = { JsonText '{"name":"UAG1","power_state":"POWERED_ON","disks":{},"nics":{}}' }
            $script:Routes['/api/vcenter/(datacenter|cluster|host|datastore|network)'] = { JsonText '[]' }
            $script:Routes['/sdk$'] = { [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('text/xml; charset=utf-8') }; Content = '<soapenv:Envelope><soapenv:Body><X/></soapenv:Body></soapenv:Envelope>' } }
            $t = Get-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Credential $script:Cred
            $null = Find-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token $t -Name 'UAG1'
            $null = Get-UagVCenterVmById -VcHost 'vc.example.test' -Port 443 -Token $t -VmId 'vm-5'
            $null = Get-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token $t -VmId 'vm-5'
            foreach ($a in 'shutdown', 'stop', 'start') { Invoke-UagVCenterVmPower -VcHost 'vc.example.test' -Port 443 -Token $t -VmId 'vm-5' -Action $a }
            foreach ($k in 'datacenter', 'cluster', 'host', 'datastore', 'network') { $null = Get-UagVCenterList -VcHost 'vc.example.test' -Port 443 -Token $t -Kind $k }
            $null = Test-UagVmInContainer -VcHost 'vc.example.test' -Port 443 -Token $t -VmName 'UAG1' -VmId 'vm-5' -Filter clusters -ContainerId 'domain-c8'
            $null = Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'X' -BodyXml '<X/>'
            Close-UagVCenterSession -VcHost 'vc.example.test' -Port 443 -Token $t
        }
    }
    It 'is on by default: the script starts with $script:VcSkipCert = $true' {
        $script:VcSkipCertDefault | Should -BeTrue
    }
    It 'every vCenter call skips the certificate check while the flag is on' {
        Reset-Stub; $script:VcSkipCert = $true
        & $script:AllVcCalls
        $script:Calls.Count | Should -Be 15
        @($script:Calls | Where-Object { -not $_.Skip } | ForEach-Object Line) | Should -BeNullOrEmpty
    }
    It 'no vCenter call skips it with the flag off (-VerifyVCenterCertificate)' {
        Reset-Stub; $script:VcSkipCert = $false
        & $script:AllVcCalls
        $script:Calls.Count | Should -Be 15
        @($script:Calls | Where-Object { $_.Skip } | ForEach-Object Line) | Should -BeNullOrEmpty
    }
    It 'leaves the calls to an appliance to their own switch, whatever the vCenter flag says' {
        Reset-Stub; $script:VcSkipCert = $true
        $script:Routes['^GET https://uag1-adm\.example\.test:9443/rest/v1/config/settings$'] = { JsonText '{"systemSettings":{}}' }
        $null = Invoke-UagRequest -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/settings' -Headers @{} -TimeoutSec 30
        $script:Calls[0].Skip | Should -BeFalse -Because 'the appliances keep verifying unless -SkipCertificateCheck'
        $null = Invoke-UagRequest -Method GET -Uri 'https://uag1-adm.example.test:9443/rest/v1/config/settings' -Headers @{} -TimeoutSec 30 -SkipCertificateCheck
        $script:Calls[1].Skip | Should -BeTrue
    }
    It 'the Verify worker takes the flag from its context, not from -SkipCertificateCheck' {
        # Invoke-UagVerifyRow runs in a parallel runspace with its own script scope: the flag arrives as Context.VcSkipCert.
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) throw 'STUB: stop after the flag is set' }
        $row = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = ''; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        $run = Join-Path ([IO.Path]::GetTempPath()) ("uad-vc-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        try {
            $base = @{ RunDir = $run; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; Stamp = '20261117-120000'; VcCred = $null; NoVCenterCheck = $true; PollSeconds = 1; ServiceWaitMinutes = 0; Resuming = $false }
            $script:VcSkipCert = $true
            $null = . { Invoke-UagVerifyRow -Row $row -Context ($base + @{ SkipCertificateCheck = $true; VcSkipCert = $false }) } 6>&1
            $script:VcSkipCert | Should -BeFalse -Because 'the context of the worker decides'
            $null = . { Invoke-UagVerifyRow -Row $row -Context ($base + @{ SkipCertificateCheck = $false; VcSkipCert = $true }) } 6>&1
            $script:VcSkipCert | Should -BeTrue -Because '-SkipCertificateCheck governs the appliance calls only'
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'Verify mode puts the flag into the context of its workers and prints the note of the default once, only when check 1 will call vCenter' {
        $script:Fleet = $null
        function Invoke-UagFleet { param($Rows, $Worker, $Context, $ThrottleLimit, $FunctionNames) $script:Fleet = @{ Context = $Context; Names = @($FunctionNames) }; return @() }
        # The script parameters Invoke-UagVerifyMode reads from the scope of the run.
        $Browser = ''; $SkipCertificateCheck = $true; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $script:Cred
        $run = Join-Path ([IO.Path]::GetTempPath()) ("uad-vm-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $withIni = @([pscustomobject]@{ Name = 'UAG1'; Fqdn = 'uag1-adm.example.test'; Environment = 'Prod'; Port = 9443; IniPath = '/ini/uag1.ini' }, [pscustomobject]@{ Name = 'UAG2'; Fqdn = 'uag2-adm.example.test'; Environment = 'Prod'; Port = 9443; IniPath = '' })
        $noIni = @([pscustomobject]@{ Name = 'UAG2'; Fqdn = 'uag2-adm.example.test'; Environment = 'Prod'; Port = 9443; IniPath = '' })
        $note = [regex]::Escape("[note] vCenter certificate not verified (the default): the script's vCenter calls and OVF Tool accept any certificate. -VerifyVCenterCertificate verifies both.")
        $flat = { param($o) return ((@($o) -join ' ') -replace '\s+', ' ') }
        try {
            $script:VcSkipCert = $true
            $out = . { $null = Invoke-UagVerifyMode -Rows $withIni -RunDir $run -Cred $null -ThrottleLimit 2 -Resuming $false } 6>&1 | ForEach-Object { "$_" }
            $script:Fleet.Context.VcSkipCert | Should -BeTrue
            $script:Fleet.Context.SkipCertificateCheck | Should -BeTrue -Because 'the appliance flag travels on its own'
            ([regex]::Matches((& $flat $out), $note)).Count | Should -Be 1
            foreach ($f in 'Get-UagVCenterSession', 'Find-UagVCenterVm', 'Close-UagVCenterSession') { $script:Fleet.Names | Should -Contain $f -Because 'check 1 runs inside the worker' }
            # No vCenter call ahead: no note. A row without an INI, -NoVCenterCheck, no credential.
            $out = . { $null = Invoke-UagVerifyMode -Rows $noIni -RunDir $run -Cred $null -ThrottleLimit 2 -Resuming $false } 6>&1 | ForEach-Object { "$_" }
            (& $flat $out) | Should -Not -Match 'vCenter certificate'
            $NoVCenterCheck = $true
            $out = . { $null = Invoke-UagVerifyMode -Rows $withIni -RunDir $run -Cred $null -ThrottleLimit 2 -Resuming $false } 6>&1 | ForEach-Object { "$_" }
            (& $flat $out) | Should -Not -Match 'vCenter certificate'
            $NoVCenterCheck = $false; $VCenterCredential = $null
            $out = . { $null = Invoke-UagVerifyMode -Rows $withIni -RunDir $run -Cred $null -ThrottleLimit 2 -Resuming $false } 6>&1 | ForEach-Object { "$_" }
            (& $flat $out) | Should -Not -Match 'vCenter certificate'
            # -VerifyVCenterCertificate: the flag off travels to the workers, and the note of the default is not printed.
            $VCenterCredential = $script:Cred; $script:VcSkipCert = $false
            $out = . { $null = Invoke-UagVerifyMode -Rows $withIni -RunDir $run -Cred $null -ThrottleLimit 2 -Resuming $false } 6>&1 | ForEach-Object { "$_" }
            $script:Fleet.Context.VcSkipCert | Should -BeFalse
            (& $flat $out) | Should -Not -Match 'not verified \(the default\)'
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'a parallel worker starts with the default of the script and the generation table, and takes the flag of its context' {
        $rows = @([pscustomobject]@{ Name = 'A' }, [pscustomobject]@{ Name = 'B' })
        $worker = {
            param($Row, $Ctx)
            $before = $script:VcSkipCert
            if ($Ctx.ContainsKey('VcSkipCert')) { $script:VcSkipCert = [bool]$Ctx.VcSkipCert }
            [pscustomobject]@{ Name = $Row.Name; Default = $before; Flag = $script:VcSkipCert; Flavor = (Get-UagVcFlavor -VcHost 'vc.example.test' -Port 443) }
        }
        $script:VcSkipCert = $false   # the flag of this process is not what a fresh runspace starts with
        $r = @(Invoke-UagFleet -Rows $rows -Worker $worker -Context @{ VcSkipCert = $false } -ThrottleLimit 2 -FunctionNames @('Get-UagVcFlavor', 'Protect-Text', 'Register-Secret', 'Initialize-UiStyle', 'Get-WrappedLines'))
        $r.Count | Should -Be 2
        foreach ($o in $r) {
            $o.Default | Should -BeTrue -Because 'the worker gets the top-level tables of the script: the flag starts on'
            $o.Flag | Should -BeFalse -Because 'the context of the run decides'
            $o.Flavor | Should -Be 'api' -Because '$script:UagVcFlavor exists in the worker'
        }
    }
}

Describe 'Placement discovery: the readers (0.10.0)' {
    BeforeAll {
        # The VM detail as the 7 and 8 API returns it (disks and NICs as a map keyed by id, here out of order)
        # and as the 6.x API returns it (a list of key and value, the whole answer under value).
        $script:DetailMap = '{"name":"UAG1","power_state":"POWERED_ON","disks":{"2001":{"label":"Hard disk 2","backing":{"vmdk_file":"[ds-other] UAG1/UAG1_1.vmdk"}},"2000":{"label":"Hard disk 1","backing":{"vmdk_file":"[DS One] UAG1/UAG1.vmdk","type":"VMDK_FILE"}}},"nics":{"4001":{"label":"Network adapter 2","backing":{"type":"DISTRIBUTED_PORTGROUP","network":"dvportgroup-12"}},"4000":{"label":"Network adapter 1","backing":{"type":"STANDARD_PORTGROUP","network":"network-11","network_name":"DMZ Internet"}}}}'
        $script:DetailList = '{"value":{"name":"UAG1","power_state":"POWERED_ON","disks":[{"key":"2000","value":{"label":"Hard disk 1","backing":{"vmdk_file":"[DS One] UAG1/UAG1.vmdk"}}}],"nics":[{"key":"4000","value":{"label":"Network adapter 1","backing":{"type":"STANDARD_PORTGROUP","network":"network-11","network_name":"DMZ Internet"}}},{"key":"4001","value":{"label":"Network adapter 2","backing":{"type":"DISTRIBUTED_PORTGROUP","network":"dvportgroup-12"}}}]}}'
    }
    It 'reads the VM detail in the map form and in the list form alike: the datastore from the disk path, the NICs in order' {
        $a = ConvertTo-UagVmDetail -Detail ($script:DetailMap | ConvertFrom-Json) -VmId 'vm-5'
        $b = ConvertTo-UagVmDetail -Detail (($script:DetailList | ConvertFrom-Json).value) -VmId 'vm-5'
        $a.Disks[0].Datastore | Should -Be 'DS One' -Because 'the first disk by key, [datastore] path'
        $a.Disks[0].Key | Should -Be '2000'; $a.Disks.Count | Should -Be 2
        @($a.Nics | ForEach-Object Key) | Should -Be @('4000', '4001') -Because 'the map is sorted by its numeric keys: NIC 1, NIC 2'
        $a.Nics[0].NetworkName | Should -Be 'DMZ Internet'; $a.Nics[1].NetworkName | Should -Be ''; $a.Nics[1].NetworkId | Should -Be 'dvportgroup-12'
        $b.Disks[0].Datastore | Should -Be 'DS One'; @($b.Nics | ForEach-Object Key) | Should -Be @('4000', '4001'); $b.Nics[1].NetworkId | Should -Be 'dvportgroup-12'
        $b.Name | Should -Be 'UAG1'; $b.PowerState | Should -Be 'POWERED_ON'; $b.VmId | Should -Be 'vm-5'
    }
    It 'turns the map form, the list form and one list entry into the same entries' {
        @(ConvertTo-UagVcEntries -Value ('{"10":{"a":1},"9":{"a":2}}' | ConvertFrom-Json) | ForEach-Object Key) | Should -Be @('9', '10')
        @(ConvertTo-UagVcEntries -Value ('[{"key":"10","value":{"a":1}},{"key":"9","value":{"a":2}}]' | ConvertFrom-Json) | ForEach-Object Key) | Should -Be @('9', '10')
        $one = @(ConvertTo-UagVcEntries -Value ('{"key":"4000","value":{"a":1}}' | ConvertFrom-Json))
        $one.Count | Should -Be 1; $one[0].Key | Should -Be '4000'; $one[0].Value.a | Should -Be 1
        @(ConvertTo-UagVcEntries -Value $null).Count | Should -Be 0
    }
    It 'api: the datastore, the port groups by NIC, the datacenter, the cluster and the host; a port group id is resolved through the network list' {
        Reset-Stub
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/vm/vm-5$'] = { JsonText $script:DetailMap }
        $script:Routes['^GET .*/api/vcenter/network\?networks=dvportgroup-12$'] = { JsonText '[{"network":"network-11","name":"DMZ Internet","type":"STANDARD_PORTGROUP"},{"network":"dvportgroup-12","name":"DMZ Mgmt","type":"DISTRIBUTED_PORTGROUP"}]' }
        $script:Routes['^GET .*/api/vcenter/datacenter$'] = { JsonText '[{"datacenter":"datacenter-2","name":"DC2"},{"datacenter":"datacenter-1","name":"DC 1"}]' }
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&datacenters=datacenter-1$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&datacenters=datacenter-2$'] = { JsonText '[{"name":"UAG1","vm":"vm-99","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/cluster\?datacenters=datacenter-1$'] = { JsonText '[{"cluster":"domain-c8","name":"C1","drs_enabled":true,"ha_enabled":true},{"cluster":"domain-c9","name":"C0","drs_enabled":false,"ha_enabled":false}]' }
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&clusters=domain-c9$'] = { JsonText '[]' }
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&clusters=domain-c8$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/host\?clusters=domain-c8$'] = { JsonText '[{"host":"host-20","name":"esx1.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/vm\?names=UAG1&hosts=host-20$'] = { JsonText '[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]' }
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'UAG1'
        $p.Found | Should -BeTrue; $p.VmId | Should -Be 'vm-5'; $p.Datastore | Should -Be 'DS One'
        $p.Networks['netInternet'] | Should -Be 'DMZ Internet'; $p.Networks['netManagementNetwork'] | Should -Be 'DMZ Mgmt'; $p.Networks['netBackendNetwork'] | Should -Be ''
        @($p.Networks.Keys) | Should -Be @('netInternet', 'netManagementNetwork', 'netBackendNetwork')
        $p.Datacenter | Should -Be 'DC 1' -Because 'DC2 lists another VM of the same name (vm-99): the VM id decides'
        $p.Cluster | Should -Be 'C1'; $p.DrsEnabled | Should -BeTrue; $p.HostName | Should -Be 'esx1.example.test'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter $p.Datacenter -Cluster $p.Cluster -HostName $p.HostName -DrsOff:($p.DrsEnabled -eq $false) | Should -Be 'vi://u@vc.example.test/DC%201/host/C1' -Because 'with DRS on the cluster is the leaf'
        @($p.Notes).Count | Should -Be 0
    }
    It 'rest: the same placement by id through the 6.x shapes; DRS off appends the ESXi host and -DatacenterFolder the folder path' {
        Reset-Stub; $script:UagVcFlavor['vc.example.test:443'] = 'rest'
        $script:Routes['^GET .*/rest/vcenter/vm/vm-5$'] = { JsonText $script:DetailList }
        $script:Routes['^GET .*/rest/vcenter/network\?filter\.networks=dvportgroup-12$'] = { JsonText '{"value":[{"network":"dvportgroup-12","name":"DMZ Mgmt","type":"DISTRIBUTED_PORTGROUP"}]}' }
        $script:Routes['^GET .*/rest/vcenter/datacenter$'] = { JsonText '{"value":[{"datacenter":"datacenter-1","name":"DC 1"}]}' }
        $script:Routes['^GET .*/rest/vcenter/vm\?filter\.names=UAG1&filter\.datacenters=datacenter-1$'] = { JsonText '{"value":[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]}' }
        $script:Routes['^GET .*/rest/vcenter/cluster\?filter\.datacenters=datacenter-1$'] = { JsonText '{"value":[{"cluster":"domain-c9","name":"C0","drs_enabled":false,"ha_enabled":false}]}' }
        $script:Routes['^GET .*/rest/vcenter/vm\?filter\.names=UAG1&filter\.clusters=domain-c9$'] = { JsonText '{"value":[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]}' }
        $script:Routes['^GET .*/rest/vcenter/host\?filter\.clusters=domain-c9$'] = { JsonText '{"value":[{"host":"host-21","name":"esx2.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"},{"host":"host-20","name":"esx1.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"}]}' }
        $script:Routes['^GET .*/rest/vcenter/vm\?filter\.names=UAG1&filter\.hosts=host-20$'] = { JsonText '{"value":[]}' }
        $script:Routes['^GET .*/rest/vcenter/vm\?filter\.names=UAG1&filter\.hosts=host-21$'] = { JsonText '{"value":[{"name":"UAG1","vm":"vm-5","power_state":"POWERED_ON"}]}' }
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5'
        $p.Found | Should -BeTrue; $p.VmName | Should -Be 'UAG1'; $p.Cluster | Should -Be 'C0'; $p.DrsEnabled | Should -BeFalse; $p.HostName | Should -Be 'esx2.example.test'
        $p.Networks['netInternet'] | Should -Be 'DMZ Internet'; $p.Networks['netManagementNetwork'] | Should -Be 'DMZ Mgmt'
        $t = New-UagTargetLocator -VcHost 'vc.example.test' -User 'administrator@vsphere.local' -Datacenter $p.Datacenter -DatacenterFolder ' Prod/Site A/' -Cluster $p.Cluster -HostName $p.HostName -DrsOff:($p.DrsEnabled -eq $false)
        $t | Should -Be 'vi://administrator%40vsphere.local@vc.example.test/Prod/Site%20A/DC%201/host/C0/esx2.example.test'
        (Get-UagTargetInfo -Target $t).HasPassword | Should -BeFalse -Because 'a built target never holds a password'
        (Get-UagTargetInfo -Target $t).HostName | Should -Be 'vc.example.test'
    }
    It 'does not choose between several VMs of one name, reports a missing VM, and keeps what it read when a step fails' {
        Reset-Stub
        $script:Routes['names=TWO$'] = { JsonText '[{"name":"TWO","vm":"vm-1","power_state":"POWERED_ON"},{"name":"TWO","vm":"vm-2","power_state":"POWERED_OFF"}]' }
        $script:Routes['names=NONE$'] = { JsonText '[]' }
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'TWO'
        $p.Found | Should -BeFalse; @($p.Candidates).Count | Should -Be 2; $p.Notes[0] | Should -Match "2 VMs are named 'TWO'.*vm-1 \(POWERED_ON\), vm-2 \(POWERED_OFF\)"
        $q = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmName 'NONE'
        $q.Found | Should -BeFalse; $q.Notes[0] | Should -Match "no VM named 'NONE'"
        # The detail answers, the datacenter list does not: the datastore and the first network stay, the rest is a note.
        Reset-Stub
        $script:Routes['^GET .*/api/vcenter/vm/vm-5$'] = { JsonText $script:DetailMap }
        $script:Routes['^GET .*/api/vcenter/network\?networks=dvportgroup-12$'] = { throw (New-StubHttpError -StatusCode 403) }
        $script:Routes['^GET .*/api/vcenter/datacenter$'] = { throw (New-StubHttpError -StatusCode 500) }
        $h = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5'
        $h.Found | Should -BeTrue; $h.Datastore | Should -Be 'DS One'; $h.Networks['netInternet'] | Should -Be 'DMZ Internet'; $h.Networks['netManagementNetwork'] | Should -Be ''
        $h.Datacenter | Should -Be ''; $h.Cluster | Should -Be ''
        (@($h.Notes) -join "`n") | Should -Match 'the network list of vCenter vc\.example\.test could not be read'
        (@($h.Notes) -join "`n") | Should -Match 'the search for the datacenter, the cluster and the host of ''UAG1'' stopped early'
        # An id which is gone is never replaced by a VM found under a name.
        Reset-Stub
        $script:Routes['^GET .*/api/vcenter/vm/vm-404$'] = { throw (New-StubHttpError -StatusCode 404) }
        $g = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-404' -VmName 'UAG1'
        $g.Found | Should -BeFalse; $g.Notes[0] | Should -Match "no VM with the id 'vm-404'"
        @($script:Calls | Where-Object { $_.Line -match 'names=' }).Count | Should -Be 0
    }
    It 'builds the target locator: every segment percent-encoded, the port only when not 443, a standalone host, no leaf, never a password' {
        New-UagTargetLocator -VcHost 'vc.example.test' -Port 8443 -User 'DOM\svc' -Datacenter 'DC/1' -Cluster 'Clüster 1' | Should -Be 'vi://DOM%5Csvc@vc.example.test:8443/DC%2F1/host/Cl%C3%BCster%201'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' -HostName 'esx1.example.test' | Should -Be 'vi://u@vc.example.test/DC/host/esx1.example.test'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' -Cluster 'C' -HostName 'esx1' | Should -Be 'vi://u@vc.example.test/DC/host/C'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' -Cluster 'C' -HostName 'esx1' -DrsOff | Should -Be 'vi://u@vc.example.test/DC/host/C/esx1'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' -Cluster 'C' -DrsOff | Should -Be '' -Because 'with DRS off OVF Tool needs the host; a cluster alone would be refused'
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' | Should -Be ''
        New-UagTargetLocator -VcHost 'vc.example.test' -User 'u' -Datacenter 'DC' -DatacenterFolder 'A/B C/D' -Cluster 'C' | Should -Be 'vi://u@vc.example.test/A/B%20C/D/DC/host/C'
        ConvertTo-UagLocatorSegment -Text 'a b@c:d/e%f~g_h-i.j' | Should -BeExactly 'a%20b%40c%3Ad%2Fe%25f~g_h-i.j'
        (Get-Command New-UagTargetLocator).Parameters.Keys | Should -Not -Contain 'Password'
        (Get-Command New-UagTargetLocator).Parameters.Keys | Should -Not -Contain 'Credential'
    }
    It 'lists the inventory with the filters of each kind, sorted by name' {
        Reset-Stub
        $script:Routes['^GET .*/api/vcenter/datastore\?datacenters=datacenter-1$'] = { JsonText '[{"datastore":"datastore-2","name":"zz","type":"VMFS","free_space":107374182400,"capacity":214748364800},{"datastore":"datastore-1","name":"aa","type":"NFS"}]' }
        $script:Routes['^GET .*/api/vcenter/host\?clusters=domain-c8$'] = { JsonText '[{"host":"host-1","name":"esx1.example.test","connection_state":"CONNECTED","power_state":"POWERED_ON"}]' }
        $script:Routes['^GET .*/api/vcenter/cluster\?datacenters=datacenter-1$'] = { JsonText '[{"cluster":"domain-c8","name":"C1","drs_enabled":false,"ha_enabled":true},{"cluster":"domain-c7","name":"B0"}]' }
        $script:Routes['^GET .*/api/vcenter/datacenter$'] = { JsonText '[{"datacenter":"datacenter-1","name":"DC"}]' }
        $l = @(Get-UagVCenterList -VcHost 'vc.example.test' -Port 443 -Token 't' -Kind datastore -DatacenterId 'datacenter-1')
        @($l | ForEach-Object Name) | Should -Be @('aa', 'zz'); $l[1].FreeSpaceGB | Should -Be 100; $l[0].FreeSpaceGB | Should -BeNullOrEmpty; $l[1].Id | Should -Be 'datastore-2'
        $h = @(Get-UagVCenterList -VcHost 'vc.example.test' -Port 443 -Token 't' -Kind host -DatacenterId 'datacenter-1' -ClusterId 'domain-c8')
        $h[0].Name | Should -Be 'esx1.example.test'; $h[0].ConnectionState | Should -Be 'CONNECTED'
        $c = @(Get-UagVCenterList -VcHost 'vc.example.test' -Port 443 -Token 't' -Kind cluster -DatacenterId 'datacenter-1')
        @($c | ForEach-Object Name) | Should -Be @('B0', 'C1'); $c[1].DrsEnabled | Should -BeFalse; $c[0].DrsEnabled | Should -BeNullOrEmpty -Because 'a cluster without the flag is not taken for DRS off'
        @(Get-UagVCenterList -VcHost 'vc.example.test' -Port 443 -Token 't' -Kind datacenter -DatacenterId 'ignored')[0].Id | Should -Be 'datacenter-1'
    }
}

Describe 'Line-level edits of an INI text (0.10.0: the prepared INI)' {
    BeforeAll {
        $script:Text = "# top comment`r`n[General]`r`nname=UAG1`r`nds=`r`n;source=old.ova`r`nsource=cur.ova`r`ntarget = spaced`r`n`r`n# Intelligence block`r`n[WorkspaceOneIntelligenceDataSettings]`r`nname=Intel`r`n#updateInterval=10`r`nenabled=true`r`n`r`n# next`r`n[Horizon]`r`nproxyDestinationUrl=https://h.example.test`r`nlast=1"
    }
    It 'splits and joins a text byte for byte, mixed line ends included' {
        $mixed = "a`r`nb`nc`rd`n`n"
        $l = Split-UagIniText -Text $mixed
        $l.Count | Should -Be 5; ($l -join '') | Should -BeExactly $mixed
        (Split-UagIniText -Text $script:Text) -join '' | Should -BeExactly $script:Text
        (Split-UagIniText -Text '').Count | Should -Be 0
    }
    It 'reads lines as the module does: parity with ConvertFrom-UagDeployIni on every fixture INI' {
        $files = @(Get-ChildItem -Path $script:FixtureRoot -Recurse -Filter '*.ini')
        $files.Count | Should -BeGreaterThan 10
        foreach ($f in $files) {
            $a = $null; $b = $null; $ea = ''; $eb = ''
            try { $a = ConvertFrom-UagDeployIni -file $f.FullName } catch { $ea = 'throws' }
            try { $b = ConvertFrom-UagIniLines -Lines (Split-UagIniText -Text ([IO.File]::ReadAllText($f.FullName))) } catch { $eb = 'throws' }
            $eb | Should -Be $ea -Because $f.Name
            if (-not $ea) { ($b | ConvertTo-Json -Depth 5) | Should -BeExactly ($a | ConvertTo-Json -Depth 5) -Because $f.Name }
        }
    }
    It 'fills a key present and empty in place and keeps every other byte' {
        $l = Split-UagIniText -Text $script:Text
        $r = Set-UagIniLineValue -Lines $l -Section 'general' -Key 'DS' -Value 'DS One'
        $r.Action | Should -Be 'filled'; $r.LineNumber | Should -Be 4; $r.Previous | Should -Be ''
        ($r.Lines -join '') | Should -BeExactly $script:Text.Replace("ds=`r`n", "ds=DS One`r`n")
        (ConvertFrom-UagIniLines -Lines $r.Lines)['General']['ds'] | Should -Be 'DS One'
        ($l -join '') | Should -BeExactly $script:Text -Because 'the lines handed in are not changed'
    }
    It 'replaces the line the module reads for a key present, and inserts an absent key right after its section header' {
        $l = Split-UagIniText -Text $script:Text
        $r = Set-UagIniLineValue -Lines $l -Section 'General' -Key 'source' -Value '/ova/new.ova'
        $r.Action | Should -Be 'replaced'; $r.Previous | Should -Be 'cur.ova'
        ($r.Lines -join '') | Should -BeExactly $script:Text.Replace('source=cur.ova', 'source=/ova/new.ova') -Because 'the ;source line is data of another key and stays'
        # 'target = spaced' is a key named 'target ' to the module (no trimming around =): target itself is absent.
        $r2 = Set-UagIniLineValue -Lines $l -Section 'General' -Key 'target' -Value 'vi://u@vc/DC/host/C'
        $r2.Action | Should -Be 'inserted'; $r2.LineNumber | Should -Be 3
        ($r2.Lines -join '') | Should -BeExactly $script:Text.Replace("[General]`r`n", "[General]`r`ntarget=vi://u@vc/DC/host/C`r`n")
        (ConvertFrom-UagIniLines -Lines $r2.Lines)['General']['target'] | Should -Be 'vi://u@vc/DC/host/C'
    }
    It 'adds a section at the end, giving a last line without a line end its own' {
        $l = Split-UagIniText -Text $script:Text
        $r = Set-UagIniLineValue -Lines $l -Section 'WorkspaceOneIntelligenceSettings1' -Key 'name' -Value 'Intel'
        $r.Action | Should -Be 'section-added'
        ($r.Lines -join '') | Should -BeExactly ($script:Text + "`r`n`r`n[WorkspaceOneIntelligenceSettings1]`r`nname=Intel`r`n")
        $r2 = Set-UagIniLineValue -Lines $r.Lines -Section 'WorkspaceOneIntelligenceSettings1' -Key 'encodedCredentialsFile' -Value 'creds.json'
        $ini = ConvertFrom-UagIniLines -Lines $r2.Lines
        $ini['WorkspaceOneIntelligenceSettings1']['name'] | Should -Be 'Intel'; $ini['WorkspaceOneIntelligenceSettings1']['encodedCredentialsFile'] | Should -Be 'creds.json'
    }
    It 'works on lines without line ends and on an empty text, and refuses a line break in a value or a key the module cannot read' {
        $r = Set-UagIniLineValue -Lines @('[General]', 'name=x') -Section 'General' -Key 'ds' -Value 'd'
        $r.Lines | Should -Be @('[General]', 'ds=d', 'name=x')
        $r0 = Set-UagIniLineValue -Lines @() -Section 'General' -Key 'ds' -Value 'd'
        $r0.Lines | Should -Be @('[General]', 'ds=d')
        $rl = Set-UagIniLineValue -Lines (Split-UagIniText -Text "a=1`n[General]") -Section 'General' -Key 'ds' -Value 'd'
        ($rl.Lines -join '') | Should -BeExactly "a=1`n[General]`nds=d"
        { Set-UagIniLineValue -Lines @('[General]') -Section 'General' -Key 'ds' -Value "a`nb" } | Should -Throw '*line break*'
        { Set-UagIniLineValue -Lines @('[General]') -Section 'General' -Key 'bad key' -Value 'x' } | Should -Throw '*is not a key name the module reads*'
    }
    It 'removes a section up to its last data line and keeps the comments around it' {
        $l = Split-UagIniText -Text $script:Text
        $r = Remove-UagIniLineSection -Lines $l -Section 'workspaceoneintelligencedatasettings'
        $r.Found | Should -BeTrue; $r.Removed | Should -Be 4; $r.Keys | Should -Be @('name', 'enabled')
        ($r.Lines -join '') | Should -BeExactly $script:Text.Replace("[WorkspaceOneIntelligenceDataSettings]`r`nname=Intel`r`n#updateInterval=10`r`nenabled=true`r`n", '')
        (ConvertFrom-UagIniLines -Lines $r.Lines).ContainsKey('WorkspaceOneIntelligenceDataSettings') | Should -BeFalse
        $n = Remove-UagIniLineSection -Lines $l -Section 'Nope'
        $n.Found | Should -BeFalse; ($n.Lines -join '') | Should -BeExactly $script:Text
    }
    It 'names the vSphere keys the deploymentOption needs and those still missing' {
        $ini = ConvertFrom-UagIniLines -Lines @('[General]', 'name=x', 'deploymentOption=twonic-L', 'netInternet=VM Network', 'ds=')
        $n = Get-UagIniVSphereNeeds -Ini $ini
        $n.Nics | Should -Be 2; $n.NetworkKeys | Should -Be @('netInternet', 'netManagementNetwork'); $n.Missing | Should -Be @('source', 'target', 'ds', 'netManagementNetwork')
        (Get-UagIniVSphereNeeds -Ini (ConvertFrom-UagIniLines -Lines @('[General]', 'name=x'))).NetworkKeys | Should -Be @('netInternet') -Because 'a missing option is onenic to the module'
        (Get-UagIniVSphereNeeds -Ini (ConvertFrom-UagIniLines -Lines @('[General]', 'deploymentOption=THREENIC'))).NetworkKeys.Count | Should -Be 3
    }
}

Describe 'Rename of a VM through the vSphere Web Services API (0.10.0)' {
    BeforeAll {
        function Set-SoapStub {
            Reset-Stub
            $script:Names = @{ 'vm-5' = 'UAG5' }; $script:RenameApplies = $true; $script:LoginFault = $false; $script:RenameFault = $false
            $script:Routes['^GET .*/api/vcenter/vm/(vm-\d+)$'] = { param($u) $null = $u -match '/(vm-\d+)$'; JsonText ('{"name":"' + $script:Names[$Matches[1]] + '","power_state":"POWERED_ON"}') }
            $script:Routes['^POST https://vc\.example\.test:443/sdk$'] = {
                param($u, $m, $body, $h)
                $xml = { param([string]$inner, [string[]]$cookie, [int]$code = 200) [pscustomobject]@{ StatusCode = $code; Headers = @{ 'Content-Type' = @('text/xml; charset=utf-8'); 'Set-Cookie' = $cookie }; Content = "<soapenv:Envelope><soapenv:Body>$inner</soapenv:Body></soapenv:Envelope>" } }
                if ($body -match '<RetrieveServiceContent') { return (& $xml '<RetrieveServiceContentResponse><returnval><sessionManager type="SessionManager">SessMgr</sessionManager></returnval></RetrieveServiceContentResponse>' @()) }
                if ($body -match '<Login ') {
                    if ($script:LoginFault) { return (& $xml '<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>Cannot complete login due to an incorrect user name or password.</faultstring></soapenv:Fault>' @() 500) }
                    return (& $xml '<LoginResponse><returnval><key>k</key></returnval></LoginResponse>' @('vmware_soap_session="soap-cookie-0001"; Path=/; HttpOnly; Secure;'))
                }
                if ($body -match '<Rename_Task') {
                    if ($script:RenameFault) { return (& $xml '<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>Permission to perform this operation was denied.</faultstring></soapenv:Fault>' @() 500) }
                    if ($script:RenameApplies -and $body -match '<newName>([^<]+)</newName>') { $script:Names['vm-5'] = [System.Net.WebUtility]::HtmlDecode($Matches[1]) }
                    return (& $xml '<Rename_TaskResponse><returnval type="Task">task-1</returnval></Rename_TaskResponse>' @())
                }
                if ($body -match '<Logout') { return (& $xml '<LogoutResponse/>' @()) }
                throw 'STUB: unexpected SOAP body'
            }
        }
    }
    It 'runs RetrieveServiceContent, Login, Rename_Task, Logout; the password is in the Login body only; the cookie travels in a Cookie header; the name is read back by id' {
        Set-SoapStub
        $r = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-5' -NewName 'UAG5-old & co'
        $r.Ok | Should -BeTrue; $r.Name | Should -Be 'UAG5-old & co'
        $soap = @($script:Calls | Where-Object { $_.Line -eq 'POST https://vc.example.test:443/sdk' })
        $soap.Count | Should -Be 4
        $soap[0].Body | Should -Match '<RetrieveServiceContent xmlns="urn:vim25"><_this type="ServiceInstance">ServiceInstance</_this>'
        $soap[1].Body | Should -Match '<Login xmlns="urn:vim25"><_this type="SessionManager">SessMgr</_this><userName>administrator@vsphere.local</userName><password>Vc&lt;Secret&gt;&amp;Pw1</password></Login>'
        $soap[2].Body | Should -Match '<Rename_Task xmlns="urn:vim25"><_this type="VirtualMachine">vm-5</_this><newName>UAG5-old &amp; co</newName></Rename_Task>'
        $soap[3].Body | Should -Match '<Logout xmlns="urn:vim25"><_this type="SessionManager">SessMgr</_this></Logout>'
        foreach ($c in $soap) { $c.ContentType | Should -Be 'text/xml; charset=utf-8'; $c.Headers['SOAPAction'] | Should -Be 'urn:vim25/6.5' }
        $soap[0].Headers.ContainsKey('Cookie') | Should -BeFalse; $soap[1].Headers.ContainsKey('Cookie') | Should -BeFalse
        $soap[2].Headers['Cookie'] | Should -Be 'vmware_soap_session="soap-cookie-0001"'; $soap[3].Headers['Cookie'] | Should -Be 'vmware_soap_session="soap-cookie-0001"'
        @($soap | Where-Object { $_.Body -match 'Vc&lt;Secret' }).Count | Should -Be 1 -Because 'only the Login body holds the password'
        ($r.Lines -join "`n") | Should -Not -Match 'Secret|soap-cookie'
        (Protect-Text 'soap-cookie-0001') | Should -Be '********' -Because 'the session cookie is registered as a secret'
        (Protect-Text 'Vc<Secret>&Pw1 and Vc&lt;Secret&gt;&amp;Pw1') | Should -Be '******** and ********' -Because 'the password is masked in its plain and its XML form'
        ($r.Lines -join "`n") | Should -Match "'UAG5' \(vm-5\): rename to 'UAG5-old & co' requested[\s\S]*the new name reads back after \d+ s \(was 'UAG5'\)"
        $script:Calls[0].Line | Should -Be 'GET https://vc.example.test:443/api/vcenter/vm/vm-5' -Because 'the VM is read by id before the rename'
        $script:Calls[-1].Line | Should -Be 'GET https://vc.example.test:443/api/vcenter/vm/vm-5' -Because 'the rename is confirmed by reading the name back by id'
    }
    It 'reports the fault text of a refused login as the error and sends no logout' {
        Set-SoapStub; $script:LoginFault = $true
        $r = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-5' -NewName 'UAG5-old'
        $r.Ok | Should -BeFalse; $r.Name | Should -Be 'UAG5'
        $r.Lines[-1] | Should -Match "the rename to 'UAG5-old' failed: vCenter refused Login: Cannot complete login due to an incorrect user name or password\."
        @($script:Calls | Where-Object { $_.Body -match '<Logout' }).Count | Should -Be 0
        @($script:Calls | Where-Object { $_.Body -match '<Rename_Task' }).Count | Should -Be 0
        ($r.Lines -join "`n") | Should -Not -Match 'Vc<Secret>|Vc&lt;'
    }
    It 'logs out in a finally when Rename_Task faults, with the fault text as the error' {
        Set-SoapStub; $script:RenameFault = $true
        $r = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-5' -NewName 'UAG5-old'
        $r.Ok | Should -BeFalse; $r.Name | Should -Be 'UAG5'
        $r.Lines[-1] | Should -Match "the rename to 'UAG5-old' failed: vCenter refused Rename_Task: Permission to perform this operation was denied\."
        @($script:Calls | Where-Object { $_.Body -match '<Logout' }).Count | Should -Be 1 -Because 'the session of a successful login is always logged out'
        $script:Calls[-1].Body | Should -Match '<Logout' -Because 'no read-back follows a rename never requested'
    }
    It 'times out with the hint when the name never reads back, after the logout' {
        Set-SoapStub; $script:RenameApplies = $false
        $r = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-5' -NewName 'UAG5-old' -TimeoutSeconds 0
        $r.Ok | Should -BeFalse; $r.Name | Should -Be 'UAG5'
        $r.Lines[-1] | Should -Match "vm-5: still 'UAG5' \d+ s after the rename request, 'UAG5-old' expected.*Virtual machine > Edit inventory > Rename"
        @($script:Calls | Where-Object { $_.Body -match '<Logout' }).Count | Should -Be 1
    }
    It 'is a success without any Web Services call when the VM already holds the name, and fails on an id no VM holds' {
        Set-SoapStub; $script:Names['vm-5'] = 'UAG5-old'
        $r = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-5' -NewName 'UAG5-old'
        $r.Ok | Should -BeTrue; @($script:Calls | Where-Object { $_.Line -match '/sdk$' }).Count | Should -Be 0
        $script:Routes.Insert(0, '^GET .*/api/vcenter/vm/vm-404$', { throw (New-StubHttpError -StatusCode 404) })
        $n = Rename-UagVCenterVm -VcHost 'vc.example.test' -Port 443 -Token 't' -Credential $script:Cred -VmId 'vm-404' -NewName 'x'
        $n.Ok | Should -BeFalse; $n.Lines[-1] | Should -Match 'no VM with this id'
        @($script:Calls | Where-Object { $_.Line -match '/sdk$' }).Count | Should -Be 0
    }
    It 'the Web Services request keeps the locks of the request guard: a fault, a non-2xx, a redirect and a wrong content type all throw; the body is never in the error' {
        Reset-Stub
        $script:Routes['/sdk$'] = { [pscustomobject]@{ StatusCode = 500; Headers = @{ 'Content-Type' = @('text/xml; charset=utf-8') }; Content = '<soapenv:Envelope><soapenv:Body><soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>Permission to perform this operation was denied. &amp; more</faultstring></soapenv:Fault></soapenv:Body></soapenv:Envelope>' } }
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'Rename_Task' -BodyXml '<X/>' } | Should -Throw 'vCenter refused Rename_Task: Permission to perform this operation was denied. & more'
        Reset-Stub
        $script:Routes['/sdk$'] = { [pscustomobject]@{ StatusCode = 503; Headers = @{ 'Content-Type' = @('text/html') }; Content = '<html>busy</html>' } }
        $err = $null
        try { $null = Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'Login' -BodyXml '<Login><password>VcPw1234!</password></Login>' } catch { $err = $_.Exception.Message }
        $err | Should -Be 'HTTP 503: POST https://vc.example.test:443/sdk (Login) failed.'
        $err | Should -Not -Match 'VcPw1234'
        Reset-Stub
        $script:Routes['/sdk$'] = { $er = [System.Management.Automation.ErrorRecord]::new([InvalidOperationException]::new(), 'MaximumRedirectExceeded', 'InvalidOperation', $null); throw $er }
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'X' -BodyXml '<X/>' } | Should -Throw 'REDIRECT: POST https://vc.example.test:443/sdk (X) answered a redirect.*'
        Reset-Stub
        $script:Routes['/sdk$'] = { [pscustomobject]@{ StatusCode = 302; Headers = @{ 'Location' = @('https://vc.example.test/ui/') }; Content = '' } }
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'X' -BodyXml '<X/>' } | Should -Throw "REDIRECT: POST https://vc.example.test:443/sdk (X) answered HTTP 302 to 'https://vc.example.test/ui/'.*"
        Reset-Stub
        $script:Routes['/sdk$'] = { throw (New-StubHttpError -StatusCode 302 -Location 'https://vc.example.test/ui/') }
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'X' -BodyXml '<X/>' } | Should -Throw 'REDIRECT:*'
        Reset-Stub
        $script:Routes['/sdk$'] = { New-StubResponse -ContentType 'text/html' -Content '<html/>' }
        { Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'X' -BodyXml '<X/>' } | Should -Throw "*is not 'text/xml'*"
    }
}

Describe 'Workspace ONE Intelligence references (0.10.0)' {
    BeforeAll {
        $script:Dir = Join-Path ([IO.Path]::GetTempPath()) ("uad-intel-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:Dir -Force
        [IO.File]::WriteAllText((Join-Path $script:Dir 'creds.json'), '{}')
    }
    AfterAll { Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue }
    It 'reads the three references of an INI: per settings name the dependent sections, the settings section and whether its file exists' {
        $ini = ConvertFrom-UagIniLines -Lines @(
            '[General]', 'name=x',
            '[WorkspaceOneIntelligenceDataSettings]', 'name=Intel A', 'enabled=true',
            '[WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings]', 'workspaceOneIntelligenceSettingsName=intel a',
            '[EICEndpointComplianceCheckSettings]', 'workspaceOneIntelligenceSettingsName=Intel B', 'enabled=true',
            '[workspaceoneintelligencesettings1]', 'name=Intel A', 'encodedCredentialsFile=creds.json',
            '[WorkspaceOneIntelligenceSettings2]', 'name=Intel B', 'encodedCredentialsFile=missing.json',
            '[WorkspaceOneIntelligenceSettings4]', 'name=Orphan', 'encodedCredentialsFile=gone.json')
        $r = @(Get-UagIntelligenceReferences -Ini $ini -DeployDir $script:Dir)
        @($r | ForEach-Object Name) | Should -Be @('Intel A', 'Intel B', 'Orphan')
        $r[0].FileExists | Should -BeTrue; $r[0].SettingsSection | Should -Be 'workspaceoneintelligencesettings1'
        $r[0].DependentSections | Should -Be @('WorkspaceOneIntelligenceDataSettings', 'WorkspaceONEIntelligenceRiskScoreEndpointComplianceCheckSettings') -Because 'names compare without regard to letter case, as in the module'
        $r[1].FileExists | Should -BeFalse; $r[1].SettingsSection | Should -Be 'WorkspaceOneIntelligenceSettings2'; $r[1].CredentialsFile | Should -Be 'missing.json'
        $r[1].SectionsToDrop | Should -Be @('EICEndpointComplianceCheckSettings', 'WorkspaceOneIntelligenceSettings2'); $r[1].NewSection | Should -Be ''
        $r[2].DependentSections.Count | Should -Be 0; $r[2].SectionsToDrop | Should -Be @('WorkspaceOneIntelligenceSettings4') -Because 'the module exits on a settings section whose file is missing, referenced or not'
    }
    It 'names the first free settings section for a name without one, and nothing for an INI without Intelligence' {
        $ini = ConvertFrom-UagIniLines -Lines @('[General]', 'name=x', '[WorkspaceOneIntelligenceDataSettings]', 'name=Intel', '[WorkspaceOneIntelligenceSettings1]', 'name=Other', 'encodedCredentialsFile=creds.json')
        $r = @(Get-UagIntelligenceReferences -Ini $ini -DeployDir $script:Dir)
        $r.Count | Should -Be 1; $r[0].SettingsSection | Should -Be ''; $r[0].NewSection | Should -Be 'WorkspaceOneIntelligenceSettings2'; $r[0].FileExists | Should -BeFalse
        @(Get-UagIntelligenceReferences -Ini (ConvertFrom-UagIniLines -Lines @('[General]', 'name=x')) -DeployDir $script:Dir).Count | Should -Be 0
    }
    It 'matches the section and key names the stock module reads' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..' 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1'))) {
        $psm = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1'))
        foreach ($k in $script:UagIntelligenceReferenceKeys) {
            $psm | Should -Match ([regex]::Escape($k.Section)) -Because "the module reads [$($k.Section)]"
            $psm | Should -Match ([regex]::Escape($k.Key))
        }
        $psm | Should -Match 'WorkspaceOneIntelligenceSettings'
        $psm | Should -Match 'encodedCredentialsFile'
    }
}
