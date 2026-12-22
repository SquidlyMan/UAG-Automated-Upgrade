# UAG-Automated-Deploy.ps1 0.10.1: the in-place cycle and the drain restore.
# The vCenter calls, the appliance's quiesce reader and writer and the row
# login are stubbed; the login path of the first Describe is the real one
# with Invoke-WebRequest stubbed. Nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    Initialize-UiStyle
    # 0.11.7: a vCenter call no stub of a test answers ends here, never at a real web cmdlet.
    . $script:OfflineDefault
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0101-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:Good = Get-FixturePath 'ini/good-twonic.ini'
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    # Console lines wrap at 78 columns: a literal becomes a pattern tolerant of any whitespace run.
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ') }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Restore-UagDrainQuiesce: the login answer classed final first, the session put back, the identity checked' {
    It 'stops at the first login Connect-UagAuth reports refused (HTTP 401): one POST, never a second (the real login path)' {
        $script:Web = [System.Collections.Generic.List[string]]::new()
        function Invoke-WebRequest {
            param($Uri, $Method, $Headers, $MaximumRedirection, $TimeoutSec, $ErrorAction, [switch]$UseBasicParsing, $Body, $ContentType, [switch]$SkipCertificateCheck)
            $script:Web.Add("$Method $Uri")
            $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Unauthorized)
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 401 (Unauthorized).', $resp)
        }
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
        # A clock moving 15 s per read, so a loop which retried would still end.
        $script:Clock = [datetime]'2026-11-18T10:00:00'
        function Get-Date { param([string]$Format) if ($Format) { return 'x' }; $script:Clock = $script:Clock.AddSeconds(15); return $script:Clock }
        $cred = [pscredential]::new('admin', (ConvertTo-SecureString 'NotTheRealOne1!' -AsPlainText -Force))
        $row = [pscustomobject]@{ Fqdn = 'old1.example.test'; Port = 9443; Name = 'UAG1'; AuthMode = 'JWT' }
        $r = Restore-UagDrainQuiesce -Row $row -Context @{ Credential = $cred; TimeoutSec = 30; SkipCertificateCheck = $false } -TimeoutMinutes 5 -PollSeconds 15
        $r.Ok | Should -BeFalse
        $r.Why | Should -Match "^login refused for 'admin' on https://old1\.example\.test:9443"
        @($script:Web | Where-Object { $_ -like 'POST *jwt/login' }).Count | Should -Be 1 -Because 'each failed login counts against the account'
    }
    Context 'with the probe and the login stubbed' {
        BeforeEach {
            $script:Ev = [System.Collections.Generic.List[string]]::new()
            $script:Live = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }
            function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
            function Invoke-UagRequest { param([string]$Method, [string]$Uri, $Headers, $Body, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck) $script:Ev.Add("probe $Uri"); throw "HTTP 401: GET $Uri failed." }
            function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) $script:Ev.Add('login'); return [pscustomobject]@{ Mode = 'Stub'; BaseUri = "https://$($Row.Fqdn):$($Row.Port)"; Headers = @{}; Token = '' } }
            function Close-UagAuth { param($Auth) }
            function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $script:Ev.Add("setq $($script:UagLiftedAuth.BaseUri) $($Enable.ToString().ToLower())") }
            function Get-UagAggregate { param($Auth) $script:Ev.Add('aggregate'); return [pscustomobject]@{ Text = ''; Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = $script:Live.UagName }; generalSettings = [pscustomobject]@{ ip0 = $script:Live.Ip0; ip1 = $script:Live.Ip1 } } } }
            $script:DRow = [pscustomobject]@{ Fqdn = 'old1.example.test'; Port = 9443; Name = 'UAG1'; AuthMode = 'JWT' }
        }
        It 'puts the lifted session it found back, so a call from the between-polls hook leaves the row in progress intact' {
            $held = [pscustomobject]@{ Mode = 'JWT'; BaseUri = 'https://newB.example.test:9443'; Token = 't'; Headers = @{} }
            $script:UagLiftedAuth = $held
            (Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 1).Ok | Should -BeTrue
            [object]::ReferenceEquals($script:UagLiftedAuth, $held) | Should -BeTrue
            $script:Ev | Should -Contain 'setq https://old1.example.test:9443 false'
            $script:UagLiftedAuth = $null
        }
        It 'writes nothing on an appliance whose identity is not the one recorded at the export' {
            $script:Live = [pscustomobject]@{ UagName = 'OTHER'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.10' }
            $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 1 -ExpectIdentity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' })
            $r.Ok | Should -BeFalse
            $r.Why | Should -Match "is not the old appliance \(uagname 'OTHER' \(the export: 'UAG1'\), ip0 '192\.0\.2\.99' \(the export: '192\.0\.2\.50'\)\); nothing was changed"
            @($script:Ev | Where-Object { $_ -like 'setq*' }).Count | Should -Be 0
            @($script:Ev | Where-Object { $_ -eq 'login' }).Count | Should -Be 1
        }
        It 'un-quiesces the appliance whose identity matches the export' {
            $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 1 -ExpectIdentity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' })
            $r.Ok | Should -BeTrue
            @($script:Ev) | Should -Be @('probe https://old1.example.test:9443/rest/v1/monitor/stats', 'login', 'aggregate', 'setq https://old1.example.test:9443 false')
        }
        It 'words a missing SAML session of a resumed row as such and never retries it' {
            function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) $script:Ev.Add('login'); throw "no SAML session for $($Row.Name); the browser login happens before the fleet loop" }
            $r = Restore-UagDrainQuiesce -Row $script:DRow -Context @{} -TimeoutMinutes 5
            $r.Ok | Should -BeFalse
            $r.Why | Should -Match '^no SAML session for UAG1 in this run \(the old appliance was not up when the run signed in\)'
            @($script:Ev | Where-Object { $_ -eq 'login' }).Count | Should -Be 1
        }
    }
}

Describe 'The drain flag and the restore in place' {
    BeforeAll {
        $script:VmById = @{}
        $script:Ev = [System.Collections.Generic.List[string]]::new()
        $script:RVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Write-UagVcFlavorNote { param([string]$VcHost, [int]$Port) }
        function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) return [pscustomobject]@{ VcHost = 'vcenter.example.test'; Port = 443; Token = 'tok' } }
        function Find-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name)
            if ($script:FindThrowsFor -and $Name -eq $script:FindThrowsFor) { throw 'HTTP 401: GET https://vcenter.example.test:443/api/vcenter/vm failed (the vCenter session expired)' }
            return @($script:VmById.Keys | Sort-Object | Where-Object { $script:VmById[$_].Name -eq $Name } | ForEach-Object { [pscustomobject]@{ name = $script:VmById[$_].Name; vm = $_; power_state = $script:VmById[$_].State } })
        }
        function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) if ($script:VmById.ContainsKey($VmId)) { return [pscustomobject]@{ vm = $VmId; name = $script:VmById[$VmId].Name; power_state = $script:VmById[$VmId].State } } }
        function Get-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) $script:Ev.Add("power? $VmId"); if ($script:PowerReadFails) { throw 'HTTP 401: the vCenter session expired' }; return [string]$script:VmById[$VmId].State }
        function Rename-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [pscredential]$Credential, [string]$VmId, [string]$NewName)
            $script:Ev.Add("rename $VmId -> $NewName")
            $old = $script:VmById[$VmId].Name
            if (-not $script:RenameOk) { return [pscustomobject]@{ Ok = $false; Name = $old; Seconds = 1; Lines = @("'$old' ($VmId): the rename to '$NewName' failed: vCenter answered a fault (InvalidName)") } }
            $script:VmById[$VmId].Name = $NewName
            return [pscustomobject]@{ Ok = $true; Name = $NewName; Seconds = 2; Lines = @("'$old' renamed to '$NewName'") }
        }
        function Stop-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff)
            $script:Ev.Add("stop $VmId")
            if ($script:StopResult) { return (& $script:StopResult $VmId $VmName) }
            $script:VmById[$VmId].State = 'POWERED_OFF'
            return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; GuestRequested = $true; Lines = @("${VmName}: powered off after 12 s") }
        }
        function Start-UagVCenterVm {
            param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName)
            $script:Ev.Add("start $VmId")
            $script:VmById[$VmId].State = 'POWERED_ON'
            return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") }
        }
        function Test-UagAddressInUse { param([string]$Address) if ($Address -in $script:BusyAddresses) { return @('TCP 443 open') }; return @() }
        # The old appliance: its quiesce flag, the login (LoginFailFrom: the n-th login and later fail), the probe, the identity.
        function Open-UagRowAuth {
            param($Row, [hashtable]$Context, [string]$BaseUri)
            $script:Logins++
            $script:Ev.Add("login $($Row.Fqdn)")
            if ($script:LoginFailFrom -gt 0 -and $script:Logins -ge $script:LoginFailFrom) { throw "POST https://$($Row.Fqdn):9443/rest/v1/jwt/login failed: The operation has timed out." }
            return [pscustomobject]@{ Mode = 'Stub'; BaseUri = "https://$($Row.Fqdn):$($Row.Port)"; Headers = @{}; Token = '' }
        }
        function Close-UagAuth { param($Auth) }
        # QReadFails: the read answers $null, as the adapter does on a failed GET.
        function Get-UagQuiesceMode { param([string]$Token) if ($script:QReadFails) { return $null }; return [bool]$script:Q }
        function Set-UagQuiesceMode {
            param([string]$Token, [bool]$Enable)
            $script:Ev.Add("setq $($Enable.ToString().ToLower())")
            if ($Enable -and $script:RunNow) { $script:FlagAtPut = [bool](Get-UagState -RunDir $script:RunNow -Name 'UAG1').oldVm.drainQuiesced }
            $script:Q = $Enable
        }
        function Get-UagHealthUri { param([string]$Ip0, [string]$HealthCheckUrl) return '' }
        function Invoke-UagRequest { param([string]$Method, [string]$Uri, $Headers, $Body, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck) $script:Ev.Add('probe'); throw "HTTP 401: GET $Uri failed." }
        function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Text = ''; Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = $script:Live.UagName }; generalSettings = [pscustomobject]@{ ip0 = $script:Live.Ip0; ip1 = $script:Live.Ip1 } } } }
        $script:OldId = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }
        function New-RPlan([string]$OldVm) {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue $OldVm -Force
            return (Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        function New-RRun($Row, [switch]$NoIdentity) {
            $run = Join-Path $script:Work ("rrun-" + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $x = if ($NoIdentity) { $null } else { @{ oldIdentity = $script:OldId } }
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub' -Extra $x
            $script:RunNow = $run
            return $run
        }
        function New-RCtx([string]$Run, [hashtable]$Over) {
            # RootPlain, AdminPlain, UemPlain: a process which launches a child holds its passwords (0.10.4, Get-UagChildSecretGap).
            $c = @{ RunDir = $Run; VcCred = $script:RVcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                    RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}
                    InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 0; CutoverWaitSeconds = 30; NoAddressProbe = $true; BootTimeoutMinutes = 1 }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        function Reset-All([hashtable]$V) {
            $script:VmById = $V; $script:Ev.Clear(); $script:RenameOk = $true; $script:StopResult = $null; $script:BusyAddresses = @()
            $script:Q = $false; $script:Logins = 0; $script:LoginFailFrom = 0; $script:FlagAtPut = $null; $script:FindThrowsFor = ''; $script:PowerReadFails = $false; $script:QReadFails = $false
            $script:Live = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }
            $script:UagCycleBlockState = $null; $script:UagBetweenPolls = $null; $script:UagLiftedAuth = $null
        }
        function StepsOf($Rows) { return @($Rows | ForEach-Object { "$($_.Step):$($_.Result)" }) }
        function Run-Quiet([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    }

    It 'round trip (2): the flag is in the state before the quiesce PUT, a resumed rename keeps it, and the restore clears it after the power-on (1)' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -OldIdentity $script:OldId }
        $script:Sd.Ok | Should -BeTrue
        $script:FlagAtPut | Should -BeTrue -Because 'the flag is written before the quiesce PUT (a run stopped during the drain keeps it)'
        (Get-UagState -RunDir $run -Name 'UAG1').oldVm.drainQuiesced | Should -BeTrue
        # A resume renames the VM (-RenameOld): the record is passed back whole.
        $null = Run-Quiet { Invoke-UagInPlaceRename -Plan $plan -Context (New-RCtx $run @{ RenameOld = $true }) }
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.oldVm.renamedTo | Should -Be 'UAG1-OLDVM-old'
        $st.oldVm.drainQuiesced | Should -BeTrue -Because 'the rename step keeps the drain flag'
        $st.oldVm.powerStateBefore | Should -Be 'POWERED_ON' -Because 'the power state before the run touched the VM is kept'
        # The child fails: the restore powers the old VM on, renames it back and un-quiesces it.
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        $script:Ev.Clear()
        $out = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:ok')
        $iStart = $script:Ev.IndexOf('start vm-1'); $iSet = $script:Ev.IndexOf('setq false')
        $iStart | Should -BeGreaterOrEqual 0; $iSet | Should -BeGreaterThan $iStart
        $st2 = Get-UagState -RunDir $run -Name 'UAG1'
        $st2.oldVm.drainQuiesced | Should -BeFalse
        $st2.oldVm.renamedTo | Should -Be ''
        $st2.oldVm.name | Should -Be 'UAG1-OLDVM'
        (Flat $out) | Should -Match 'old1\.example\.test: quiesceMode set back to false after \d+ s \(the appliance serves again\)'
        Get-UagCycleRowOutcome -State $st2 | Should -Be 'failed' -Because 'the old appliance serves again: a plain failure'
    }
    It 'a restore without the flag never logs in or un-quiesces (1)' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $false } }
        $null = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:ok')
        @($script:Ev | Where-Object { $_ -like 'setq*' -or $_ -like 'login*' }).Count | Should -Be 0
    }
    It 'takes back a quiesce an earlier attempt recorded when the drain reads already true and the hard power-off is declined' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $script:Q = $true
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'shutdown' -Result 'failed' -Detail 'attempt 1' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
        $script:StopResult = { param($id, $n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 0; GuestRequested = $false; Lines = @("${n}: the guest shutdown was refused (HTTP 503)", "${n}: left powered on: the hard power-off was declined at the question") } }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -OldIdentity $script:OldId }
        $script:Sd.Ok | Should -BeFalse
        @($script:Ev | Where-Object { $_ -like 'setq*' }) | Should -Be @('setq false') -Because 'the recorded flag says this run quiesced it'
        $script:Q | Should -BeFalse
        (Get-UagState -RunDir $run -Name 'UAG1').oldVm.drainQuiesced | Should -BeFalse
    }
    It 'after a busy address powers the drained appliance on again but never logs in to un-quiesce it: restore partial, the flag kept' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:BusyAddresses = @([string]$plan.Ip0)
        $out = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10; NoAddressProbe = $false }) -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
        $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
        @($script:Ev | Where-Object { $_ -like 'setq*' }) | Should -Be @('setq true') -Because 'only the drain wrote; no un-quiesce goes to the address another host answers on'
        @($script:Ev | Where-Object { $_ -like 'login*' }).Count | Should -Be 1 -Because 'the drain login only'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.oldVm.drainQuiesced | Should -BeTrue
        $st.steps.restore.detail | Should -Match 'boots quiesced, out of the load balancer''s pool; another host answers on its addresses, so the run does not log in there: once the address conflict is cleared, un-quiesce it in the Admin UI'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'refuses the un-quiesce in the restore when another appliance answers at the address, or when no identity was recorded' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
        $script:Live = [pscustomobject]@{ UagName = 'UAG9'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.10' }
        $null = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:partial')
        @($script:Ev | Where-Object { $_ -like 'setq*' }).Count | Should -Be 0
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.detail | Should -Match "is not the old appliance \(uagname 'UAG9' \(the export: 'UAG1'\)\)"
        $st.oldVm.drainQuiesced | Should -BeTrue
        # No identity recorded at the export: nothing is sent at all.
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
        $run2 = New-RRun $plan.Row -NoIdentity
        $null = Write-UagState -RunDir $run2 -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
        $null = Run-Quiet { $script:Rs2 = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run2 @{}) -State (Get-UagState -RunDir $run2 -Name 'UAG1')) }
        (StepsOf $script:Rs2) | Should -Be @('restore:partial')
        @($script:Ev | Where-Object { $_ -like 'login*' -or $_ -eq 'probe' }).Count | Should -Be 0
        (Get-UagState -RunDir $run2 -Name 'UAG1').steps.restore.detail | Should -Match 'no identity of the old appliance was recorded at its export'
    }
    It 'writes restore partial when the take-back un-quiesce after a declined hard power-off fails' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $script:LoginFailFrom = 2
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:StopResult = { param($id, $n) [pscustomobject]@{ Ok = $false; Method = 'declined'; Seconds = 0; GuestRequested = $false; Lines = @("${n}: the guest shutdown was refused (HTTP 503)", "${n}: left powered on: no console to ask for the hard power-off; -ForcePowerOff allows it without a question") } }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.detail | Should -Match 'old1\.example\.test is still quiesced by the drain, out of the load balancer''s pool: un-quiesce it in the Admin UI'
        $st.oldVm.drainQuiesced | Should -BeTrue
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'reads the power state again when the shutdown call ends in an error: on means partial with the take-back, off means restore failed' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
        $ctx = New-RCtx $run @{ RenameOld = $true; DrainSeconds = 10 }
        $null = Run-Quiet { Invoke-UagInPlaceRename -Plan $plan -Context $ctx }
        $script:StopResult = { param($id, $n) throw 'HTTP 401: GET https://vcenter.example.test:443/api/vcenter/vm/vm-1/power failed.' }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
        @($script:Ev | Where-Object { $_ -like 'setq*' }) | Should -Be @('setq true', 'setq false') -Because 'the drain is taken back'
        $script:VmById['vm-1'].Name | Should -Be 'UAG1' -Because 'the rename is taken back'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.shutdown.detail | Should -Match "the shutdown of 'UAG1-old' ended in an error \(HTTP 401: [^)]*\); the VM reads POWERED_ON now\. Nothing is deployed for this row"
        $st.steps.restore.detail | Should -Match "the shutdown of the old VM 'UAG1' \(vm-1\) ended in an error and a guest shutdown may have been requested: the VM may power off by itself"
        $st.steps.shutdown.detail | Should -Not -Match 'keeps serving'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
        # The same error with the VM off by now: nothing deployed, the old VM off: restore failed.
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan2 = New-RPlan 'UAG1-OLDVM'; $run2 = New-RRun $plan2.Row
        $script:StopResult = { param($id, $n) $script:VmById[$id].State = 'POWERED_OFF'; throw 'HTTP 503: vCenter is busy' }
        $null = Run-Quiet { $script:Sd2 = Invoke-UagInPlaceShutdown -Plan $plan2 -Context (New-RCtx $run2 @{}) -OldIdentity $script:OldId }
        (StepsOf $script:Sd2.Rows) | Should -Be @('shutdown:failed', 'restore:failed')
        (Get-UagState -RunDir $run2 -Name 'UAG1').steps.restore.detail | Should -Match "^the old VM 'UAG1-OLDVM' \(vm-1\) is powered off and nothing is deployed for this row \(the shutdown of 'UAG1-OLDVM' ended in an error \(HTTP 503: vCenter is busy\); the VM reads POWERED_OFF now\)\. Power it on in vCenter by hand, then -Resume \(the shutdown runs again\)$"
    }
    It 'writes restore failed when the replacement lookup fails after a busy address with the old VM off' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:BusyAddresses = @([string]$plan.Ip0); $script:FindThrowsFor = [string]$plan.VmName
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ NoAddressProbe = $false }) -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:failed')
        $script:VmById['vm-1'].State | Should -Be 'POWERED_OFF'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.detail | Should -Match "^the old VM 'UAG1-OLDVM' \(vm-1\) is powered off and nothing is deployed for this row \(HTTP 401: "
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'reads a failed lookup after a rename of this run as action needed, not as a plain failure (the general rule)' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
        $ctx = New-RCtx $run @{ RenameOld = $true }
        $null = Run-Quiet { Invoke-UagInPlaceRename -Plan $plan -Context $ctx }
        function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) throw 'Cannot connect to vcenter.example.test' }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context $ctx -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.detail | Should -Match "^the old VM carries the suffixed name 'UAG1-old' of -RenameOld \(its own name is 'UAG1'\) and its power state was not read"
        $st.oldVm.id | Should -Be 'vm-1' -Because 'a failed lookup never wipes the record'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'reads a hard stop which failed behind an accepted guest shutdown like a declined one: partial, never "keeps serving"' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:StopResult = { param($id, $n) [pscustomobject]@{ Ok = $false; Method = 'hard'; Seconds = 45; GuestRequested = $true; Lines = @("${n}: guest shutdown requested (VMware Tools); waiting up to 45 s", "${n}: still POWERED_ON after 45 s; hard stop", "${n}: the hard stop failed (HTTP 500: the task failed)") } }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ ForcePowerOff = $true }) -OldIdentity $script:OldId }
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:failed', 'restore:partial')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.shutdown.detail | Should -Be "'UAG1-OLDVM' did not power off (the hard stop failed (HTTP 500: the task failed)). Nothing is deployed for this row"
        $st.steps.restore.detail | Should -Match "^a guest shutdown was requested for the old VM 'UAG1-OLDVM' \(vm-1\) and may still complete"
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'a rename back refused during a restore leaves the row partial with both names and asks once (8)' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-old'; State = 'POWERED_OFF' } }
        $plan = New-RPlan 'UAG1'; $run = New-RRun $plan.Row
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed' -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old'; drainQuiesced = $false } }
        $script:RenameOk = $false
        $out = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{ RenameOld = $true }) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:partial')
        @($script:Ev | Where-Object { $_ -like 'rename*' }) | Should -Be @('rename vm-1 -> UAG1') -Because 'one rename back, no second attempt'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.detail | Should -Match "the old VM \(vm-1\) is powered on again and serves, but keeps its suffixed name 'UAG1-old': the rename back to 'UAG1' failed .*Its own name is 'UAG1'"
        $st.oldVm.renamedTo | Should -Be 'UAG1-old'
        (Flat $out) | Should -Match '\[action needed\] the old VM \(vm-1\)'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'a restore powering the old VM on after a deploy step ok sets the deploy step back, so -Resume deploys again' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'deployed' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $false } }
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail 'check 4 failed'
        $null = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{}) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:ok')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.deploy.result | Should -Be 'failed'
        $st.steps.deploy.detail | Should -Match '^set back by the restore: the replacement ''UAG1'' was deployed, but its verification failed and the old VM is powered on again'
        $st.steps.restore.detail | Should -Match '-Resume shuts it down again and deploys$'
        $st.leftoverVm.id | Should -Be 'vm-2'
    }
    It 'leaves the VM running when a sibling''s timeout stopped the launches during the drain: no stop call, the step skipped, the quiesce taken back' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:UagCycleBlockState = @{ LaunchesStopped = $false; StoppedBy = '' }
        $script:UagBetweenPolls = { $script:UagCycleBlockState.LaunchesStopped = $true; $script:UagCycleBlockState.StoppedBy = 'UAG2' }
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -OldIdentity $script:OldId }
        $script:UagCycleBlockState = $null; $script:UagBetweenPolls = $null
        $script:Sd.Ok | Should -BeFalse; $script:Sd.Stopped | Should -BeTrue
        (StepsOf $script:Sd.Rows) | Should -Be @('shutdown:skipped')
        @($script:Ev | Where-Object { $_ -like 'stop*' }).Count | Should -Be 0
        @($script:Ev | Where-Object { $_ -like 'setq*' }) | Should -Be @('setq true', 'setq false')
        $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'exported'
        $st.steps.shutdown.detail | Should -Match "^not shut down: UAG2's child timed out during the drain of 'UAG1-OLDVM'"
        $st.oldVm.drainQuiesced | Should -BeFalse
    }
    It 'sets no drain flag and sends no quiesce when quiesceMode cannot be read, so a later restore leaves an appliance the operator quiesced alone' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $script:Q = $true; $script:QReadFails = $true
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $out = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -OldIdentity $script:OldId }
        $script:Sd.Ok | Should -BeTrue
        @($script:Ev | Where-Object { $_ -like 'setq*' }).Count | Should -Be 0
        (Flat $out) | Should -Match 'old1\.example\.test: no quiesce before the shutdown \(quiesceMode could not be read, so the run does not change it\)'
        (Get-UagState -RunDir $run -Name 'UAG1').oldVm.drainQuiesced | Should -BeFalse
        # The child fails: the restore powers the old VM on and never un-quiesces it.
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        $script:QReadFails = $false; $script:Ev.Clear()
        $null = Run-Quiet { $script:Rs = @(Invoke-UagInPlaceRestore -Plan $plan -Context (New-RCtx $run @{ DrainSeconds = 10 }) -State (Get-UagState -RunDir $run -Name 'UAG1')) }
        (StepsOf $script:Rs) | Should -Be @('restore:ok')
        @($script:Ev | Where-Object { $_ -like 'setq*' -or $_ -like 'login*' }).Count | Should -Be 0
        $script:Q | Should -BeTrue -Because 'the operator quiesced it; the run never did'
    }
    It 'writes the record oldVm to the state before the stop request without -DrainSeconds and -RenameOld' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
        $script:StopResult = {
            param($id, $n)
            # The parent stopped here would leave this record for the resume.
            $script:RecAtStop = Get-UagProp (Get-UagState -RunDir $script:RunNow -Name 'UAG1') 'oldVm'
            $script:VmById[$id].State = 'POWERED_OFF'
            return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; GuestRequested = $true; Lines = @("${n}: powered off after 12 s") }
        }
        $script:RecAtStop = $null
        $null = Run-Quiet { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-RCtx $run @{}) -OldIdentity $script:OldId }
        $script:Sd.Ok | Should -BeTrue
        $script:RecAtStop | Should -Not -BeNullOrEmpty
        $script:RecAtStop.id | Should -Be 'vm-1'
        $script:RecAtStop.name | Should -Be 'UAG1-OLDVM'
        $script:RecAtStop.powerStateBefore | Should -Be 'POWERED_ON'
    }
    It 'powers every failed child''s old VM on before any wait for an admin API in one collect pass of the block loop, then runs the waits' {
        Reset-All @{ 'vm-UAG1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-UAG2' = @{ Name = 'UAG2-OLDVM'; State = 'POWERED_OFF' } }
        function Restore-UagDrainQuiesce { param($Row, [hashtable]$Context, [int]$TimeoutMinutes, [int]$PollSeconds, $ExpectIdentity) $script:Ev.Add("wait $($Row.Fqdn)"); return [pscustomobject]@{ Ok = $true; Seconds = 180; Why = '' } }
        function Receive-UagChildJob { param($Job, [hashtable]$Context) return [pscustomobject]@{ Plan = $Job.Plan; Ok = $false; Why = 'exit code 1 (datastore full)'; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 1 } }
        function Save-UagChildRecord { param($Plan, $Record, [string]$RunDir, $Rows, [hashtable]$Extra) $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $Record.Why }
        $run = Join-Path $script:Work ("rrun-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $plans = foreach ($n in 'UAG1', 'UAG2') {
            $r = New-Row @{ Name = $n; Fqdn = "$($n.ToLower()).example.test" }
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue "$n-OLDVM" -Force
            $p = Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $null = Write-UagState -RunDir $run -Row $r -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldIdentity = @{ UagName = $n; Ip0 = '192.0.2.1'; Ip1 = '' } }
            $null = Write-UagState -RunDir $run -Row $r -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'off' -Extra @{ oldVm = @{ name = "$n-OLDVM"; id = "vm-$n"; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
            $p
        }
        $state = @{ Context = (New-RCtx $run @{ ChildTimeoutMinutes = 120; BootTimeoutMinutes = 20; DrainSeconds = 60 }); Rows = [System.Collections.Generic.List[object]]::new(); InPlace = $true; LaunchesStopped = $false; StoppedBy = ''; Windows = $true; Outcomes = [ordered]@{}
                    Running = [System.Collections.Generic.List[object]]::new(); Queue = [System.Collections.Generic.List[object]]::new(); Ready = [System.Collections.Generic.List[object]]::new(); TimedOut = [System.Collections.Generic.List[object]]::new()
                    DrainPending = [System.Collections.Generic.List[object]]::new() }
        foreach ($p in $plans) { $state.Running.Add([pscustomobject]@{ Plan = $p; Proc = [pscustomobject]@{ HasExited = $true; Id = 1 }; Started = (Get-Date); TimedOut = $false; Transcript = ''; LaunchIni = '' }) }
        $null = Run-Quiet { Invoke-UagChildCollect -State $state }
        @($script:Ev | Where-Object { $_ -like 'start*' -or $_ -like 'wait*' }) | Should -Be @('start vm-UAG1', 'start vm-UAG2', 'wait uag1.example.test', 'wait uag2.example.test')
        @($state.DrainPending).Count | Should -Be 0 -Because 'the collect of the block loop runs the queue at the end of its pass'
        foreach ($n in 'UAG1', 'UAG2') {
            $st = Get-UagState -RunDir $run -Name $n
            $st.steps.restore.result | Should -Be 'ok'
            $st.oldVm.drainQuiesced | Should -BeFalse
            $state.Outcomes[$n] | Should -Be 'failed'
        }
    }
    It 'the console path: the restore of a failed child, then the queue at once, before the block goes on' {
        Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
        function Restore-UagDrainQuiesce { param($Row, [hashtable]$Context, [int]$TimeoutMinutes, [int]$PollSeconds, $ExpectIdentity) $script:Ev.Add("wait $($Row.Fqdn)"); return [pscustomobject]@{ Ok = $true; Seconds = 180; Why = '' } }
        function Invoke-UagCycleStage {
            param([hashtable]$State, $Plan, [string]$Stage)
            $script:Ev.Add("stage $Stage")
            $r = $State.Context.RunDir
            if ($Stage -eq 'Export') { $null = Write-UagState -RunDir $r -Row $Plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub' -Extra @{ oldIdentity = $script:OldId } }
            if ($Stage -eq 'Shutdown') {
                $script:VmById['vm-1'].State = 'POWERED_OFF'
                $null = Write-UagState -RunDir $r -Row $Plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
            }
            $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step $Stage.ToLowerInvariant() -Result 'ok' -Detail 'stub'))
        }
        function Invoke-UagDeployChild { param($Plan, [hashtable]$Context, [string]$Dir) $script:Ev.Add('child'); return [pscustomobject]@{ Ok = $false; Why = 'exit code 1'; Transcript = ''; OvfToolLog = ''; CfgNote = ''; ExitCode = 1; Minutes = 1 } }
        $plan = New-RPlan 'UAG1-OLDVM'
        $plan | Add-Member -NotePropertyName Seq -NotePropertyValue 1 -Force
        $run = Join-Path $script:Work ("rrun-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $script:Blk = [pscustomobject]@{ Index = 1; Key = ''; Label = 'UAG1'; Members = @($plan) }
        $null = Run-Quiet { $script:Br = Invoke-UagCycleBlock -Block $script:Blk -Context (New-RCtx $run @{ ChildTimeoutMinutes = 120; DrainSeconds = 60; DeployDir = $script:Pkg }) -Resuming $false -Limit 1 -Windows $false }
        @($script:Ev | Where-Object { $_ -notlike 'stage Finish' }) | Should -Be @('stage Export', 'stage Shutdown', 'child', 'start vm-1', 'wait old1.example.test')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.restore.result | Should -Be 'ok'
        $st.drainRestore.pending | Should -BeFalse
        $script:Br.Outcomes['UAG1'] | Should -Be 'failed'
    }
    Context 'Invoke-UagCycleTopUp after a launch stop' {
        BeforeEach {
            function Invoke-UagCycleStage {
                param([hashtable]$State, $Plan, [string]$Stage)
                $r = $State.Context.RunDir
                if ($script:StageResult -eq 'ok') { $script:VmById['vm-1'].State = 'POWERED_OFF' }
                $null = Write-UagState -RunDir $r -Row $Plan.Row -State 'exported' -Step 'shutdown' -Result $script:StageResult -Detail 'stub' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $false } }
                $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result $script:StageResult -Detail 'stub'))
                $State.LaunchesStopped = $true; $State.StoppedBy = 'UAG2'
            }
        }
        It 'powers an old VM it shut down on again with -NotLaunched (no leftover VM recorded) and marks the member not attempted' {
            Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-7' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
            $script:StageResult = 'ok'
            $state = @{ Context = (New-RCtx $run @{}); Rows = [System.Collections.Generic.List[object]]::new(); InPlace = $true; LaunchesStopped = $false; StoppedBy = ''; Windows = $true; Running = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{} }
            $null = Run-Quiet { Invoke-UagCycleTopUp -State $state -Plan $plan }
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON' -Because '-NotLaunched puts the old VM back whatever the VM under the INI''s name is'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.PSObject.Properties['leftoverVm'] | Should -BeNullOrEmpty -Because 'nothing was launched, so no VM is a leftover of this row'
            $st.steps.cycle.result | Should -Be 'pending'
            $st.steps.cycle.detail | Should -Match 'the old VM is powered on again; -Resume launches it$'
            $state.Outcomes['UAG1'] | Should -Be 'notAttempted'
        }
        It 'powers nothing when the shutdown stage left the VM running (the step skipped)' {
            Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' } }
            $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
            $script:StageResult = 'skipped'
            $state = @{ Context = (New-RCtx $run @{}); Rows = [System.Collections.Generic.List[object]]::new(); InPlace = $true; LaunchesStopped = $false; StoppedBy = ''; Windows = $true; Running = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{} }
            $null = Run-Quiet { Invoke-UagCycleTopUp -State $state -Plan $plan }
            @($script:Ev | Where-Object { $_ -like 'start*' }).Count | Should -Be 0
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.cycle.detail | Should -Match 'the old VM was not shut down; -Resume launches it$'
            $state.Outcomes['UAG1'] | Should -Be 'notAttempted'
        }
    }
    Context 'the restore from the between-polls hook' {
        It 'leaves the un-quiesce pending, keeps the lifted session of the row in progress, and the queue completes it at the safe point' {
            Reset-All @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
            $plan = New-RPlan 'UAG1-OLDVM'; $run = New-RRun $plan.Row
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'powered off' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
            function Receive-UagChildJob { param($Job, [hashtable]$Context) return [pscustomobject]@{ Plan = $Job.Plan; Ok = $false; Why = 'exit code 1'; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 1 } }
            function Save-UagChildRecord { param($Plan, $Record, [string]$RunDir, $Rows, [hashtable]$Extra) $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $Record.Why; $Rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $Record.Why)) }
            $job = [pscustomobject]@{ Plan = $plan; Proc = [pscustomobject]@{ HasExited = $true; Id = 4711 }; Started = (Get-Date); TimedOut = $false; Transcript = ''; LaunchIni = '' }
            $ctx = New-RCtx $run @{ ChildTimeoutMinutes = 120 }
            $state = @{ Context = $ctx; Rows = [System.Collections.Generic.List[object]]::new(); InPlace = $true; LaunchesStopped = $false; StoppedBy = ''; Windows = $true; Outcomes = [ordered]@{}
                        Running = [System.Collections.Generic.List[object]]::new(); Queue = [System.Collections.Generic.List[object]]::new(); Ready = [System.Collections.Generic.List[object]]::new(); TimedOut = [System.Collections.Generic.List[object]]::new()
                        DrainPending = [System.Collections.Generic.List[object]]::new() }
            $state.Running.Add($job)
            # Another row's chain holds the lifted session; the hook runs inside it.
            $held = [pscustomobject]@{ Mode = 'JWT'; BaseUri = 'https://newB.example.test:9443'; Token = 't'; Headers = @{} }
            $script:UagLiftedAuth = $held
            $null = Run-Quiet { Invoke-UagChildCollect -State $state -FromHook }
            [object]::ReferenceEquals($script:UagLiftedAuth, $held) | Should -BeTrue
            $script:UagLiftedAuth = $null
            $script:VmById['vm-1'].State | Should -Be 'POWERED_ON' -Because 'the power-on is quick and runs at once'
            @($script:Ev | Where-Object { $_ -like 'login*' -or $_ -eq 'probe' -or $_ -like 'setq*' }).Count | Should -Be 0 -Because 'nothing waits for the admin API inside the hook'
            $st = Get-UagState -RunDir $run -Name 'UAG1'
            $st.steps.restore.result | Should -Be 'partial'
            $st.steps.restore.detail | Should -Match 'Un-quiesce pending: old1\.example\.test boots quiesced from the drain'
            $st.drainRestore.pending | Should -BeTrue
            @($state.DrainPending).Count | Should -Be 1
            $state.Outcomes['UAG1'] | Should -Be 'actionNeeded'
            # The safe point of the block loop.
            $null = Run-Quiet { Invoke-UagDrainRestoreQueue -State $state }
            @($state.DrainPending).Count | Should -Be 0
            @($script:Ev | Where-Object { $_ -like 'setq*' }) | Should -Be @('setq false')
            $st2 = Get-UagState -RunDir $run -Name 'UAG1'
            $st2.steps.restore.result | Should -Be 'ok'
            $st2.steps.restore.detail | Should -Match "^'UAG1-OLDVM' powered on again \(the replacement is absent\); -Resume shuts it down again and deploys; old1\.example\.test: quiesceMode set back to false"
            $st2.oldVm.drainQuiesced | Should -BeFalse
            $st2.drainRestore.pending | Should -BeFalse
            $state.Outcomes['UAG1'] | Should -Be 'failed' -Because 'the old appliance serves again: a plain failure'
        }
    }
}

Describe 'In place past the child: the replacement on and the old VM off before anything reaches the address' {
    BeforeAll {
        $script:VmById = @{}
        $script:RVcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        $script:Sleeps = [System.Collections.Generic.List[int]]::new()
        $script:Pw = [System.Collections.Generic.List[string]]::new()
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) $script:Sleeps.Add($Seconds) }
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Write-UagVcFlavorNote { param([string]$VcHost, [int]$Port) }
        # VcFail: the first n calls throw VcFailText (an endless outage with a large n).
        function Open-UagVCenterForPlan {
            param($Plan, [pscredential]$Credential)
            $script:VcOpens++
            if ($script:VcOpens -le $script:VcFail) { throw $script:VcFailText }
            return [pscustomobject]@{ VcHost = 'vcenter.example.test'; Port = 443; Token = 'tok' }
        }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) return @($script:VmById.Keys | Sort-Object | Where-Object { $script:VmById[$_].Name -eq $Name } | ForEach-Object { [pscustomobject]@{ name = $script:VmById[$_].Name; vm = $_; power_state = $script:VmById[$_].State } }) }
        function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) if ($script:VmById.ContainsKey($VmId)) { return [pscustomobject]@{ vm = $VmId; name = $script:VmById[$VmId].Name; power_state = $script:VmById[$VmId].State } } }
        function Start-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName) $script:Pw.Add("start $VmId"); $script:VmById[$VmId].State = 'POWERED_ON'; return [pscustomobject]@{ Ok = $true; State = 'POWERED_ON'; Lines = @("${VmName}: powered on again after 3 s") } }
        function Stop-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds, [switch]$ForcePowerOff) $script:Pw.Add("stop $VmId"); throw 'no power-off in these tests' }
        function Test-UagAddressInUse { param([string]$Address) return @() }
        function Invoke-UagDeployRow { param($Plan, [hashtable]$Context, [bool]$SkipChild) $script:DeployRowCalls++; return @() }
        function New-FPlan {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue 'UAG1-OLDVM' -Force
            return (Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        function New-FRun($Row, [hashtable]$Leftover) {
            $run = Join-Path $script:Work ("frun-" + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = 'UAG1-OLDVM'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $false } }
            # An earlier attempt's restore and its record of the VM seen under the replacement's name.
            if ($Leftover) { $null = Write-UagState -RunDir $run -Row $Row -Step 'restore' -Result 'ok' -Detail 'attempt 1' -Extra @{ leftoverVm = $Leftover } }
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub, attempt 2'
            # 0.11.6: a deploy step ok comes with the child record of its launch, as every launch writes one.
            $null = Write-UagState -RunDir $run -Row $Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'stub' -Extra @{ child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = ''; vmName = 'UAG1' } }
            return $run
        }
        function New-FCtx([string]$Run) { return @{ RunDir = $Run; VcCred = $script:RVcCred; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $true; BootTimeoutMinutes = 1 } }
        function Reset-F([hashtable]$Vms) {
            $script:VmById = $Vms; $script:DeployRowCalls = 0; $script:VcOpens = 0; $script:VcFail = 0
            $script:VcFailText = 'HTTP 503: POST https://vcenter.example.test:443/api/session failed.'
            $script:Sleeps.Clear(); $script:Pw.Clear()
        }
        function Invoke-F($Plan, [string]$Run) {
            $all = @(. { Invoke-UagCycleRow -Plan $Plan -Context (New-FCtx $Run) -Resuming $true -Stage Finish } 6>&1 3>&1)
            $isRow = { param($o) return ($o -isnot [string] -and $null -ne $o.PSObject.Properties['Step'] -and $null -ne $o.PSObject.Properties['Result']) }
            $script:FOut = Flat @($all | Where-Object { -not (& $isRow $_) } | ForEach-Object { "$_" })
            return @($all | Where-Object { & $isRow $_ } | ForEach-Object { "$($_.Step):$($_.Result)" })
        }
        function StepResults([string]$Run) { $s = Get-UagState -RunDir $Run -Name 'UAG1'; return @($s.steps.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value.result)" }) }
    }
    It 'the replacement off and the old VM on again (a rollback by hand): the deploy step set back, the old VM left on, the leftover VM recorded, so the pre-flight of the next resume lets ovftool replace it (3, 4)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-60' = @{ Name = 'UAG1'; State = 'POWERED_OFF' } }
        $plan = New-FPlan
        # attempt 1 left a record without an id: before the fix the pre-flight refused vm-60.
        $run = New-FRun $plan.Row @{ id = ''; name = 'UAG1'; powerState = 'absent'; at = (Get-Date).ToString('o') }
        (Invoke-F $plan $run) | Should -Be @('deploy:failed', 'restore:ok')
        $script:DeployRowCalls | Should -Be 0
        @($script:Pw) | Should -Be @() -Because 'the old VM runs already; nothing is powered'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.deploy.detail | Should -Match "^the replacement 'UAG1' \(vm-60\) is POWERED_OFF and the old VM 'UAG1-OLDVM' \(vm-1\) is POWERED_ON: the old appliance, not the replacement, is the one at 198\.51\.100\.10, so nothing is verified or imported there\. The deploy step is set back: -Resume runs the shutdown and the child again \(ovftool --overwrite replaces the VM left under 'UAG1'\)$"
        $st.steps.restore.detail | Should -Be "'UAG1-OLDVM' is powered on already (the replacement is POWERED_OFF); -Resume shuts it down again and deploys"
        $st.leftoverVm.id | Should -Be 'vm-60'
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed' -Because 'the old appliance serves: a plain failure'
        # The next resume's pre-flight, as uad-main calls it (-Redeploy: the rows whose deploy step is not ok).
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $script:RVcCred -InPlace -OldVmDone @('UAG1') -Redeploy @{ 'UAG1' = 'vm-1' } -RunDir $run 6>$null
        @($look.Errors) | Should -Be @()
        @($plan.OverwriteVmIds) | Should -Be @('vm-60')
    }
    It 'the replacement gone and the old VM off: the deploy step set back, the restore powers the old VM on and records no leftover id (3)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' } }
        $plan = New-FPlan; $run = New-FRun $plan.Row
        (Invoke-F $plan $run) | Should -Be @('deploy:failed', 'restore:ok')
        @($script:Pw) | Should -Be @('start vm-1')
        $script:VmById['vm-1'].State | Should -Be 'POWERED_ON'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.deploy.detail | Should -Match "^the replacement 'UAG1' is not in vCenter vcenter\.example\.test and the old VM 'UAG1-OLDVM' \(vm-1\) is POWERED_OFF: nothing of this row serves at 198\.51\.100\.10"
        $st.steps.deploy.detail | Should -Not -Match 'ovftool --overwrite' -Because 'no VM is left under the replacement''s name'
        $st.steps.restore.detail | Should -Be "'UAG1-OLDVM' powered on again (the replacement is absent); -Resume shuts it down again and deploys"
        $st.leftoverVm.id | Should -Be ''
        $st.leftoverVm.powerState | Should -Be 'absent'
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
    }
    It 'both VMs on: the deploy step kept, restore skipped names both VMs and the two ways on, nothing powered (3)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_ON' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $plan = New-FPlan; $run = New-FRun $plan.Row
        (Invoke-F $plan $run) | Should -Be @('restore:skipped')
        $script:DeployRowCalls | Should -Be 0
        @($script:Pw) | Should -Be @()
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.deploy.result | Should -Be 'ok' -Because 'nothing says the replacement is bad'
        $st.steps.restore.detail | Should -Match "^the replacement 'UAG1' \(vm-2\) is POWERED_ON and the old VM 'UAG1-OLDVM' \(vm-1\) is POWERED_ON: either appliance may answer at 198\.51\.100\.10, so nothing is verified or imported there\. Nothing is powered by the script\. To go on with the replacement: power the old VM 'UAG1-OLDVM' off in vCenter, then -Resume .* To roll back: power 'UAG1' off in vCenter, then -Resume"
        $script:FOut | Should -Match '\[action needed\] the replacement ''UAG1'' \(vm-2\) is POWERED_ON'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'lets the verification run with the replacement on and the old VM off' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $plan = New-FPlan; $run = New-FRun $plan.Row
        $f = Test-UagInPlaceFinishReady -Plan $plan -Context (New-FCtx $run) -State (Get-UagState -RunDir $run -Name 'UAG1')
        $f.Ok | Should -BeTrue; $f.Tries | Should -Be 1; $f.ReplacementId | Should -Be 'vm-2'
        $null = Invoke-F $plan $run
        $script:DeployRowCalls | Should -Be 1
    }
    It 'the lookup failing three times: no step overwritten, restore skipped, the row action needed (1)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $script:VcFail = 99
        $plan = New-FPlan; $run = New-FRun $plan.Row
        # A row verified and imported whose second verification failed (scenario a).
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'seven checks'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'imported' -Step 'import' -Result 'ok' -Detail 'read-back equal'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'verify2' -Result 'failed' -Detail 'tunnel not running yet'
        $before = Get-UagState -RunDir $run -Name 'UAG1'
        (Invoke-F $plan $run) | Should -Be @('restore:skipped')
        $script:VcOpens | Should -Be 3
        @($script:Sleeps) | Should -Be @(5, 5)
        $script:DeployRowCalls | Should -Be 0
        @($script:Pw) | Should -Be @()
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        (StepResults $run) | Should -Be @('export=ok', 'shutdown=ok', 'deploy=ok', 'verify=ok', 'import=ok', 'verify2=failed', 'restore=skipped')
        foreach ($n in 'deploy', 'verify', 'import', 'verify2') { $st.steps.$n.detail | Should -Be $before.steps.$n.detail -Because "the step $n is not overwritten" }
        $st.state | Should -Be $before.state
        $st.steps.restore.detail | Should -Match "^the VMs could not be looked up in vCenter after 3 tries \(HTTP 503: [^)]*\); nothing was changed\. In place the replacement 'UAG1' must be powered on and the old VM 'UAG1-OLDVM' off before anything is sent to 198\.51\.100\.10: check both in vCenter, then -Resume \(the check runs again\)$"
        $script:FOut | Should -Match '\[action needed\] the VMs could not be looked up in vCenter after 3 tries'
        Get-UagCycleRowOutcome -State $st | Should -Be 'actionNeeded'
    }
    It 'a vCenter login refused with HTTP 401 is not sent again (1)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $script:VcFail = 99; $script:VcFailText = 'HTTP 401: POST https://vcenter.example.test:443/api/session failed.'
        $plan = New-FPlan; $run = New-FRun $plan.Row
        (Invoke-F $plan $run) | Should -Be @('restore:skipped')
        $script:VcOpens | Should -Be 1 -Because 'each failed login counts against the account'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.restore.detail | Should -Match '^the VMs could not be looked up in vCenter: the login was refused, so it is not sent again \(HTTP 401: '
    }
    It 'the lookup failing once, then answering: the row goes on (1)' {
        Reset-F @{ 'vm-1' = @{ Name = 'UAG1-OLDVM'; State = 'POWERED_OFF' }; 'vm-2' = @{ Name = 'UAG1'; State = 'POWERED_ON' } }
        $script:VcFail = 1
        $plan = New-FPlan; $run = New-FRun $plan.Row
        $null = Invoke-F $plan $run
        $script:DeployRowCalls | Should -Be 1 -Because 'the verification runs'
        @($script:Sleeps) | Should -Be @(5)
        $script:FOut | Should -Not -Match 'could not be looked up'
        (Get-UagState -RunDir $run -Name 'UAG1').steps.deploy.result | Should -Be 'ok'
    }
}

Describe 'The admin SAML guard of the cycle import, asked before anything is changed' {
    BeforeAll {
        $script:SamlIni = Join-Path $script:Work 'saml-on.ini'
        [IO.File]::WriteAllText($script:SamlIni, [IO.File]::ReadAllText($script:Good) + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test/metadata`n")
        $script:Touched = [System.Collections.Generic.List[string]]::new()
        function Invoke-UagInPlaceRename { param($Plan, [hashtable]$Context) $script:Touched.Add('rename'); throw 'no rename in these tests' }
        function Invoke-UagInPlaceShutdown { param($Plan, [hashtable]$Context, $OldIdentity) $script:Touched.Add('shutdown'); return [pscustomobject]@{ Ok = $false; Rows = @() } }
        function New-SPlan([string]$Ini) {
            $r = New-Row @{}
            $r | Add-Member -NotePropertyName VmName -NotePropertyValue 'UAG1-OLDVM' -Force
            return (Get-UagDeployPlan -Row $r -IniPath $Ini -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        # A run with the export of UAG1 done; -ExportOn is adminSAMLSettings.enable of the export ($null: the flag absent).
        function New-SRun($Row, $ExportOn) {
            $run = Join-Path $script:Work ("srun-" + [guid]::NewGuid().ToString('n'))
            $dir = Join-Path (Join-Path $run 'export') 'UAG1'
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = New-Item -ItemType Directory -Path $dir -Force
            $json = Join-Path $dir 'old1.example.test-settings-20261118-120000.json'
            $obj = [ordered]@{ systemSettings = [ordered]@{ uagName = 'UAG1' } }
            if ($null -ne $ExportOn) { $obj['adminSAMLSettings'] = [ordered]@{ enable = [bool]$ExportOn } }
            [IO.File]::WriteAllText($json, ($obj | ConvertTo-Json -Depth 5))
            $null = Write-UagState -RunDir $run -Row $Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            return $run
        }
        function New-SCtx([string]$Run, [bool]$Allow, [bool]$Import = $true) {
            return @{ RunDir = $Run; VcCred = $null; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                      InPlace = $true; BootTimeoutMinutes = 1; ImportAfterDeploy = $Import; AllowAdminSamlChange = $Allow }
        }
        function Invoke-S($Plan, [hashtable]$Ctx) {
            $script:Touched.Clear()
            $all = @(. { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $false -Stage Shutdown } 6>&1 3>&1)
            $isRow = { param($o) return ($o -isnot [string] -and $null -ne $o.PSObject.Properties['Step'] -and $null -ne $o.PSObject.Properties['Result']) }
            $script:SOut = Flat @($all | Where-Object { -not (& $isRow $_) } | ForEach-Object { "$_" })
            return @($all | Where-Object { & $isRow $_ } | ForEach-Object { "$($_.Step):$($_.Result)" })
        }
    }
    It 'Get-UagCycleAdminSamlConflict names both directions, and nothing when the two agree or the export says nothing' {
        $on = New-SPlan $script:SamlIni; $off = New-SPlan $script:Good
        Get-UagCycleAdminSamlConflict -RunDir (New-SRun $on.Row $false) -Name 'UAG1' -Plan $on | Should -Match "^the export of UAG1 has admin SAML off and the INI of its replacement '.+' turns it on: the import \(-ImportAfterDeploy\) would turn admin SAML off on the replacement, which the admin SAML guard refuses without -AllowAdminSamlChange\. Refused here, before anything is changed"
        Get-UagCycleAdminSamlConflict -RunDir (New-SRun $off.Row $true) -Name 'UAG1' -Plan $off | Should -Match 'has admin SAML on and the INI of its replacement .+ leaves it off: the import \(-ImportAfterDeploy\) would turn admin SAML on on the replacement'
        Get-UagCycleAdminSamlConflict -RunDir (New-SRun $on.Row $true) -Name 'UAG1' -Plan $on | Should -Be ''
        Get-UagCycleAdminSamlConflict -RunDir (New-SRun $off.Row $false) -Name 'UAG1' -Plan $off | Should -Be ''
        Get-UagCycleAdminSamlConflict -RunDir (New-SRun $on.Row $null) -Name 'UAG1' -Plan $on | Should -Be '' -Because 'an export without the flag leaves the decision to the import'
        $empty = Join-Path $script:Work ("srun-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path (Join-Path $empty 'state') -Force
        Get-UagCycleAdminSamlConflict -RunDir $empty -Name 'UAG1' -Plan $on | Should -Be ''
    }
    It 'stops the row before the rename and the shutdown: step deploy failed, a plain failure, the old appliance untouched' {
        $plan = New-SPlan $script:SamlIni
        $run = New-SRun $plan.Row $false
        $res = Invoke-S $plan (New-SCtx $run $false)
        $res | Should -Be @('deploy:failed')
        $script:Touched.Count | Should -Be 0 -Because 'nothing is renamed or shut down'
        $script:SOut | Should -Match '\[FAILED\] .+: the export of UAG1 has admin SAML off .+ Give -AllowAdminSamlChange on a -Resume of this run'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'
        $st.steps.export.result | Should -Be 'ok'
        $st.steps.PSObject.Properties['shutdown'] | Should -BeNullOrEmpty
        Get-UagCycleRowOutcome -State $st | Should -Be 'failed'
        # The resume without the switch stops at the same place again.
        (Invoke-S $plan (New-SCtx $run $false)) | Should -Be @('deploy:failed')
        $script:Touched.Count | Should -Be 0
    }
    It 'goes on to the shutdown with -AllowAdminSamlChange, without -ImportAfterDeploy, and when the two agree' {
        $plan = New-SPlan $script:SamlIni
        $null = Invoke-S $plan (New-SCtx (New-SRun $plan.Row $false) $true)
        $script:Touched | Should -Contain 'shutdown'
        $null = Invoke-S $plan (New-SCtx (New-SRun $plan.Row $false) $false $false)
        $script:Touched | Should -Contain 'shutdown'
        $null = Invoke-S $plan (New-SCtx (New-SRun $plan.Row $true) $false)
        $script:Touched | Should -Contain 'shutdown'
    }
    It 'leaves a row left action needed to its own flow: the check does not write over the restore record' {
        $plan = New-SPlan $script:SamlIni
        $run = New-SRun $plan.Row $false
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'shutdown' -Result 'ok' -Detail 'stub'
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'restore' -Result 'failed' -Detail 'stub: the old VM is off'
        $null = Invoke-S $plan (New-SCtx $run $false)
        $script:Touched | Should -Contain 'shutdown' -Because 'the flow of the row decides, not the early check'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.PSObject.Properties['deploy'] | Should -BeNullOrEmpty
    }
}

Describe 'The import PUT record of the cycle compared as instants' {
    BeforeAll {
        # The hour the clocks go back in US Eastern time; the zone of this process is set for the
        # Describe and put back after it (TZ is read by .NET on macOS and Linux).
        $script:TzBefore = $env:TZ
        $env:TZ = 'America/New_York'
        [TimeZoneInfo]::ClearCachedData()
        $script:TzOk = ([TimeZoneInfo]::Local.IsAmbiguousTime([datetime]'2026-11-01T01:30:00'))
        $script:Seen = [System.Collections.Generic.List[string]]::new()
        function Get-UagRunExportFiles { param([string]$RunDir, [string]$Name, [switch]$ExportOnly) return [pscustomobject]@{ Json = (Join-Path $RunDir 'x.json'); AuthMethods = @() } }
        function Read-Utf8File { param([string]$Path) if ($Path -like '*x.json') { return '{}' }; return [IO.File]::ReadAllText($Path) }
        function Test-UagSettingsStructure { param($Json) return [pscustomobject]@{ Ok = $true; Problems = @(); Object = ('{"systemSettings":{"uagName":"old","quiesceMode":false},"generalSettings":{"ip0":"203.0.113.1"}}' | ConvertFrom-Json) } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, $AdminSamlOn) return [pscustomobject]@{ Mode = 'JWT'; Token = ''; Headers = @{}; BaseUri = 'https://new' } }
        function Close-UagAuth { param($Auth) }
        function Get-UagAggregate { param($Auth) return [pscustomobject]@{ Object = ('{"systemSettings":{"uagName":"new"},"generalSettings":{"ip0":"203.0.113.2"}}' | ConvertFrom-Json); Text = '' } }
        function Invoke-UagImportRow { param($Row, [hashtable]$Context) $script:Seen.Add($(if ($Context.ContainsKey('ResumePut') -and $Context.ResumePut) { 'resume' } else { 'put' })); return [pscustomobject]@{ Status = 'FAILED'; Step = 'settle'; Detail = 'stub'; Files = @() } }
        function Invoke-Case([string]$DeployAt, [string]$PutAt) {
            $r = New-Row @{}
            $plan = Get-UagDeployPlan -Row $r -IniPath $script:Good -DeployDir $script:Pkg -PackageRelease '26.09'
            $run = Join-Path $script:Work ("irun-" + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'ok'
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'failed' -Step 'import' -Result 'failed' -Detail 'settle' -Extra @{ importPut = [ordered]@{ at = 'x'; status = 200; file = ''; backup = '' } }
            # The two times as another process wrote them, with their offsets.
            $p = Get-UagStatePath -RunDir $run -Name 'UAG1'
            $j = [IO.File]::ReadAllText($p) | ConvertFrom-Json -Depth 20 -DateKind String
            $j.steps.deploy.at = $DeployAt; $j.importPut.at = $PutAt
            [IO.File]::WriteAllText($p, ($j | ConvertTo-Json -Depth 20))
            $script:Seen.Clear()
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $false
                      ImportAfterDeploy = $true; AllowAdminSamlChange = $false; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 1; BackupOptions = @{}; Stamp = 'x' }
            $null = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $true -Stage Finish } 6>&1 3>&1
            return @($script:Seen)
        }
    }
    AfterAll {
        if ($null -eq $script:TzBefore) { Remove-Item Env:TZ -ErrorAction SilentlyContinue } else { $env:TZ = $script:TzBefore }
        [TimeZoneInfo]::ClearCachedData()
    }
    It 'resumes at the settle poll for a PUT accepted 20 minutes after the deploy across the change back from daylight time' {
        if (-not $script:TzOk) { Set-ItResult -Skipped -Because 'the local time zone of this process cannot be set to America/New_York (TZ is not read on Windows)'; return }
        # deploy 01:50 EDT (05:50Z), the PUT 01:10 EST (06:10Z): the wall clock reads the PUT as older.
        (Invoke-Case '2026-11-01T01:50:00.0000000-04:00' '2026-11-01T01:10:00.0000000-05:00') | Should -Be @('resume')
    }
    It 'sends the PUT again to an appliance deployed again after the record across the same hour' {
        if (-not $script:TzOk) { Set-ItResult -Skipped -Because 'the local time zone of this process cannot be set to America/New_York (TZ is not read on Windows)'; return }
        # the PUT 01:50 EDT (05:50Z), deployed again 01:20 EST (06:20Z): the wall clock reads the PUT as newer.
        (Invoke-Case '2026-11-01T01:20:00.0000000-05:00' '2026-11-01T01:50:00.0000000-04:00') | Should -Be @('put')
    }
    It 'keeps the plain cases: a record newer than the deploy resumes, an unreadable time sends the PUT' {
        (Invoke-Case '2026-11-18T10:00:00.0000000+01:00' '2026-11-18T10:20:00.0000000+01:00') | Should -Be @('resume')
        (Invoke-Case '2026-11-18T10:00:00.0000000+01:00' 'not a time') | Should -Be @('put')
    }
}

Describe 'Select-UagRowsForSamlLogin: the drain flag of a resumed in-place row' {
    It 'keeps the login of a row a restore powered on again while still quiesced by the drain, with or without -DrainSeconds, and none while its old VM is off' {
        $run = Join-Path $script:Work ("srun-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $r1 = New-Row @{ Name = 'UAG1'; AuthMode = 'SAML' }; $r2 = New-Row @{ Name = 'UAG2'; Fqdn = 'old2.example.test'; AuthMode = 'SAML' }
        foreach ($r in $r1, $r2) {
            $null = Write-UagState -RunDir $run -Row $r -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail 'stub'
            $null = Write-UagState -RunDir $run -Row $r -State 'failed' -Step 'shutdown' -Result 'ok' -Detail 'stub' -Extra @{ oldVm = @{ name = "$($r.Name)-OLD"; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = ''; drainQuiesced = $true } }
        }
        $null = Write-UagState -RunDir $run -Row $r1 -Step 'restore' -Result 'partial' -Detail 'still quiesced'
        @(Select-UagRowsForSamlLogin -Rows @($r1, $r2) -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true).Name | Should -Be @('UAG1') -Because 'UAG1 serves again, quiesced by this run; UAG2 is off'
        @(Select-UagRowsForSamlLogin -Rows @($r1, $r2) -Mode 'Cycle' -RunDir $run -Resuming $true -InPlace $true -DrainSeconds 60).Name | Should -Be @('UAG1')
    }
}

Describe 'Get-UagSamlSessionMap: no reuse probe without certificate checks' {
    BeforeAll {
        function Test-UiInteractive { return $true }
        function Get-UagSamlSession { param([string]$HostName, [int]$Port, [string]$Browser, [switch]$SkipCertificateCheck) $script:Logins.Add($HostName); return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = @{ Cookie = "SESSION=s-$HostName"; 'X-XSRF-TOKEN' = "x-$HostName" }; Kind = 'Cookie'; At = 'now' } }
        function Invoke-UagRequest { param([string]$Method, [string]$Uri, $Headers, $Body, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck) $script:Calls.Add("$Method $Uri cookie=$($Headers['Cookie'])"); return [pscustomobject]@{ StatusCode = 200; Content = '{}' } }
        function New-SRow([string]$Name, [string]$Fqdn) { return [pscustomobject]@{ Name = $Name; Fqdn = $Fqdn; Port = 9443; AuthMode = 'SAML'; IdpGroup = 'lab' } }
    }
    BeforeEach { $script:Logins = [System.Collections.Generic.List[string]]::new(); $script:Calls = [System.Collections.Generic.List[string]]::new() }
    It 'never sends one appliance''s cookies to another under -SkipCertificateCheck: one browser login per appliance, with a note' {
        $rows = @((New-SRow 'UAG1' 'uag1-adm.example.test'), (New-SRow 'UAG2' 'uag2-adm.example.test'), (New-SRow 'UAG3' 'uag3-adm.example.test'))
        $lines = @(. { $script:Map = Get-UagSamlSessionMap -Rows $rows -TimeoutSec 15 -SkipCertificateCheck } 6>&1 3>&1 | ForEach-Object { "$_" })
        @($script:Logins) | Should -Be @('uag1-adm.example.test', 'uag2-adm.example.test', 'uag3-adm.example.test')
        $script:Calls.Count | Should -Be 0 -Because 'no reuse probe at all'
        $script:Map['UAG2'].Headers['Cookie'] | Should -Be 'SESSION=s-uag2-adm.example.test'
        (Flat $lines) | Should -Match '\[lab\] certificate checks are off \(-SkipCertificateCheck\): the session cookies of one appliance are never sent to another; one browser login per appliance'
    }
    It 'keeps the probe of the IdpGroup with certificate checks on' {
        $rows = @((New-SRow 'UAG1' 'uag1-adm.example.test'), (New-SRow 'UAG2' 'uag2-adm.example.test'))
        $null = . { $script:Map = Get-UagSamlSessionMap -Rows $rows -TimeoutSec 15 } 6>&1 3>&1
        @($script:Logins) | Should -Be @('uag1-adm.example.test')
        @($script:Calls) | Should -Be @('GET https://uag2-adm.example.test:9443/rest/v1/config/system cookie=SESSION=s-uag1-adm.example.test')
    }
}
