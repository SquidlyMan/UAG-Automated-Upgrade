# UAG-Automated-Deploy.ps1 0.11.2: a Deploy finishes in service (before, it
# ended with its appliances verified and still quiesced, and no step of the
# script un-quiesced them). -IntoService puts each new appliance into service
# after its verification: un-quiesced, 200 on its health URL, the seven checks
# once more. The decision is kept with the run, so the resume command the
# script prints carries on to the same end after a sign-in nobody finished.
# -Mode Verify -InService checks an appliance as it is meant to run. Nothing
# here reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0112-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    # The fixture boots in service; an INI with quiesceMode=true boots
    # quiesced.
    $quiesced = if ($good -match '(?m)^quiesceMode=') { $good -replace '(?m)^quiesceMode=.*$', 'quiesceMode=true' } else { $good -replace '(?m)^\[General\]\r?$', "[General]`nquiesceMode=true" }
    $active = $good -replace '(?m)^quiesceMode=.*\r?\n', ''
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'quiesced.ini'), $quiesced)
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'active.ini'), $active)
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'saml.ini'), $quiesced + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n")
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'quiesced.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Plan([string]$Ini = 'quiesced.ini', [string]$Name = 'UAG1') {
        return (Get-UagDeployPlan -Row (New-Row @{ Name = $Name; IniFile = $Ini }) -IniPath (Join-Path $script:IniDir $Ini) -DeployDir $script:Pkg)
    }
    function New-RunDir {
        $d = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        return $d
    }
    function Set-Steps([string]$RunDir, $Plan, [string]$State, [object[]]$Steps) {
        # -Steps: pairs of a step name and its result, written in order.
        for ($i = 0; $i -lt $Steps.Count; $i += 2) {
            $last = ($i + 2 -ge $Steps.Count)
            $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -State $(if ($last) { $State } else { 'pending' }) -Step ([string]$Steps[$i]) -Result ([string]$Steps[$i + 1]) -Detail "$($Steps[$i]) $($Steps[$i + 1])"
        }
        return (Get-UagState -RunDir $RunDir -Name $Plan.Name)
    }
    function Set-Manifest([string]$RunDir, [hashtable]$Parameters) {
        $m = [ordered]@{ version = $script:Version; mode = 'Deploy'; started = (Get-Date).ToString('o'); parameters = $Parameters }
        [IO.File]::WriteAllText((Join-Path $RunDir 'manifest.json'), ($m | ConvertTo-Json -Depth 6))
    }
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The fixtures of this file' {
    It 'has an INI which boots quiesced and one which does not' {
        [bool](New-Plan 'quiesced.ini').Quiesce | Should -BeTrue
        [bool](New-Plan 'active.ini').Quiesce | Should -BeFalse
    }
}

Describe 'Where a row of a Deploy stands (Get-UagDeployRowStanding)' {
    BeforeAll { $script:P = New-Plan }
    It 'without -IntoService a verified row is done, as before 0.11.2' {
        $run = New-RunDir
        $st = Set-Steps $run $script:P 'verified' @('deploy', 'ok', 'verify', 'ok')
        $s = Get-UagDeployRowStanding -State $st
        $s.Done | Should -BeTrue
        $s.SoFar | Should -Be 'verified'
        $s.ContinuesAt | Should -Be 'nothing left'
        $s.ServiceLeft | Should -BeFalse
    }
    It 'with -IntoService a verified row is not done: it goes into service' {
        $run = New-RunDir
        $st = Set-Steps $run $script:P 'verified' @('deploy', 'ok', 'verify', 'ok')
        $s = Get-UagDeployRowStanding -State $st -IntoService $true
        $s.Done | Should -BeFalse
        $s.Verified | Should -BeTrue
        $s.Deployed | Should -BeTrue
        $s.CreateLeft | Should -BeFalse -Because 'no child runs for an appliance which exists'
        $s.ServiceLeft | Should -BeTrue
        $s.SoFar | Should -Be 'verified, not in service'
        $s.ContinuesAt | Should -Be 'into service'
    }
    It 'with -IntoService a row whose service step is ok is done' {
        $run = New-RunDir
        $st = Set-Steps $run $script:P 'verified' @('deploy', 'ok', 'verify', 'ok', 'service', 'ok')
        $s = Get-UagDeployRowStanding -State $st -IntoService $true
        $s.Done | Should -BeTrue
        $s.SoFar | Should -Be 'in service'
        $s.ContinuesAt | Should -Be 'nothing left'
    }
    It 'a failed way into service goes on at this step, never at the verification' {
        $run = New-RunDir
        $st = Set-Steps $run $script:P 'failed' @('deploy', 'ok', 'verify', 'ok', 'service', 'failed')
        $s = Get-UagDeployRowStanding -State $st -IntoService $true
        $s.Done | Should -BeFalse
        $s.Verified | Should -BeTrue
        $s.SoFar | Should -Be 'verified, into service failed'
        $s.ContinuesAt | Should -Be 'into service'
        # Without the aim the row is verified: the plan of 0.11.1 for it.
        (Get-UagDeployRowStanding -State $st).Done | Should -BeTrue
    }
    It 'names all the steps left for a row deployed and for a row not started' {
        $run = New-RunDir
        $dep = Set-Steps $run $script:P 'failed' @('deploy', 'ok', 'verify', 'failed')
        $s = Get-UagDeployRowStanding -State $dep -IntoService $true
        $s.SoFar | Should -Be 'deployed, verification failed'
        $s.ContinuesAt | Should -Be 'verification, into service'
        $s.Verified | Should -BeFalse
        (Get-UagDeployRowStanding -State $dep).ContinuesAt | Should -Be 'verification'
        $none = Get-UagDeployRowStanding -State $null -IntoService $true
        $none.ContinuesAt | Should -Be 'deploy, verification, into service'
        $none.CreateLeft | Should -BeTrue
        (Get-UagDeployRowStanding -State $null).ContinuesAt | Should -Be 'deploy and verification'
    }
}

Describe 'The expectation of an appliance in service (Get-UagVerifyExpectation -InService)' {
    BeforeAll {
        $script:Live = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; quiesceMode = $false; healthCheckUrl = '/favicon.ico' }; generalSettings = [pscustomobject]@{ ip0 = '192.0.2.10'; ip1 = '198.51.100.10' } }
        $script:Ini = Join-Path $script:IniDir 'quiesced.ini'
    }
    It 'follows the INI without the switch: quiesced expected, the key compared' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Ini
        $e.Expected.Quiesce | Should -BeTrue
        @($e.Intent.Entries | Where-Object { [string]$_.Section -eq 'General' -and [string]$_.Key -eq 'quiesceMode' }).Count | Should -Be 1
        $e.Line | Should -Match 'quiesceMode true'
    }
    It 'expects in service with the switch, whatever the INI says, and leaves the one key out of check 7' {
        $plain = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Ini
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Ini -InService
        $e.Expected.Quiesce | Should -BeFalse
        $e.Expected.Quiesce | Should -BeOfType ([bool]) -Because 'false is an intent check 5 judges; null would only report'
        @($e.Intent.Entries | Where-Object { [string]$_.Section -eq 'General' -and [string]$_.Key -eq 'quiesceMode' }).Count | Should -Be 0
        @($e.Intent.Entries).Count | Should -Be (@($plain.Intent.Entries).Count - 1) -Because 'every other key of the INI is still compared'
        $e.Line | Should -Match 'quiesceMode false \(in service expected, whatever the INI says\)'
        $e.Line | Should -Match "$(@($e.Intent.Entries).Count) key\(s\) to compare"
        $e.Expected.Release | Should -Be $plain.Expected.Release
        @($e.Expected.Services) | Should -Be @($plain.Expected.Services)
    }
    It 'judges the quiesce state of a row with no INI too' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -InService
        $e.Expected.Quiesce | Should -BeFalse
        $e.Intent | Should -BeNullOrEmpty
        $e.Line | Should -Match 'in service expected \(quiesceMode false\)'
        (Get-UagVerifyExpectation -Settings $script:Live).Expected.Quiesce | Should -BeNullOrEmpty -Because 'without the switch a row with no INI reports its quiesce state'
    }
}

Describe 'The step into service of a Deploy row' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:CutOk = $true; $script:ChecksOk = $true; $script:Ip0 = '192.0.2.10'; $script:SignInFails = $false
        $script:RunDir = New-RunDir
        function Wait-UagAdminApi {
            param([string]$BaseUri, $Credential, [string]$Mode, [int]$TimeoutMinutes, [int]$PollSeconds, [int]$TimeoutSec, [switch]$SkipCertificateCheck, [switch]$AdminSaml)
            $script:Calls.Add('wait')
            return [pscustomobject]@{ Ok = $true; Seconds = 1; Last = 'admin service up'; Auth = $null; LocalAdminActive = $false }
        }
        function Open-UagNewApplianceAuth {
            param($Plan, [hashtable]$Context, [bool]$AdminSamlOn)
            $script:Calls.Add("signin saml=$AdminSamlOn")
            if ($script:SignInFails) { throw 'SAML authentication was not completed within 5 minutes. Complete the login in the browser window before the timer expires.' }
            return [pscustomobject]@{ BaseUri = "https://$($Plan.VerifyTarget):9443"; Mode = 'SAML' }
        }
        function Get-UagAggregate { param($Auth) $script:Calls.Add('aggregate'); return [pscustomobject]@{ Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; healthCheckUrl = '/favicon.ico' }; generalSettings = [pscustomobject]@{ ip0 = $script:Ip0; ip1 = '198.51.100.10' } } } }
        function Get-UagVerifyExpectation { param($Settings, [string]$IniPath, [string]$ExpectRelease, $RowIni, [switch]$InService) $script:Calls.Add("expectation inService=$([bool]$InService)"); return [pscustomobject]@{ Line = "expecting inService=$([bool]$InService)"; Expected = @{}; Intent = $null } }
        function Get-UagCheckVCenter { param($Plan, $Context) return $null }
        function Test-UagDeployed {
            param($Auth, [string]$Dir, $Expected, $Intent, $Settings, $VCenter, [int]$PollSeconds, [int]$ServiceWaitSeconds, [switch]$SkipCertificateCheck)
            $script:Calls.Add("checks $(Split-Path -Leaf $Dir)")
            [IO.File]::WriteAllText((Join-Path $Dir 'checks.json'), '[]')
            return [pscustomobject]@{ Ok = $script:ChecksOk; Checks = @([pscustomobject]@{ Number = 6; Name = 'health'; Result = $(if ($script:ChecksOk) { 'ok' } else { 'failed' }); Detail = $(if ($script:ChecksOk) { '200' } else { 'the health URL answered 503' }); Evidence = '' }) }
        }
        function Get-UagCheckLines { param($Checks) return @($(if ($script:ChecksOk) { '[ok] 6. health' } else { '[FAILED] 6. health' })) }
        function Close-UagAuth { param($Auth) $script:Calls.Add('close') }
        function Invoke-UagCutover {
            param($NewAuth, [string]$NewHealthUri, $OldAuth, [string]$OldHealthUri, [int]$TimeoutSeconds, [switch]$SkipCertificateCheck, [scriptblock]$OnLine)
            $script:Calls.Add("cutover $NewHealthUri old=$($null -ne $OldAuth) wait=$TimeoutSeconds")
            # As the function does since 0.11.4: each line goes to -OnLine when it is made, and Lines holds them all.
            $lines = if ($script:CutOk) { @('new appliance: quiesceMode set to false', 'new appliance: health URL answered 200') } else { @('new appliance: quiesceMode set to false', 'new appliance: health URL answered 503') }
            foreach ($l in $lines) { if ($null -ne $OnLine) { & $OnLine $l } }
            if ($script:CutOk) { return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $null; Lines = $lines; Detail = 'new appliance active' } }
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $null; Lines = $lines; Detail = 'the health URL of the new appliance did not answer 200 within 300 s (last: 503); the old appliance stays active' }
        }
        $script:Ctx = @{ RunDir = $script:RunDir; Credential = $null; BootTimeoutMinutes = 1; BootPollSeconds = 1; TimeoutSec = 5; SkipCertificateCheck = $true; ExpectRelease = ''; VerifyPollSeconds = 1; Browser = ''; IntoService = $true; CutoverWaitSeconds = 240 }
    }

    It 'un-quiesces, requires 200, then runs the seven checks as in service' {
        $p = New-Plan
        $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployService -Plan $p -Context $script:Ctx) })
        @($script:Calls) | Should -Be @('signin saml=False', 'aggregate', 'cutover https://192.0.2.10/favicon.ico old=False wait=240', 'aggregate', 'expectation inService=True', 'checks service', 'close')
        $text | Should -Match 'into service: un-quiesce \S+ and require 200 on https://192\.0\.2\.10/favicon\.ico within 240 s'
        $text | Should -Match 'quiesceMode set to false'
        $text | Should -Not -Match 'new appliance: ' -Because 'a Deploy has one appliance per row; the words of a cut-over are left out'
        $text | Should -Match '\[in service\] '
        $script:Rows.Count | Should -Be 1
        $script:Rows[0].Step | Should -Be 'service'
        $script:Rows[0].Result | Should -Be 'ok'
        $script:Rows[0].Detail | Should -Match '^in service: quiesceMode false, 200 on https://192\.0\.2\.10/favicon\.ico; every check passed'
        $st = Get-UagState -RunDir $script:RunDir -Name 'UAG1'
        $st.state | Should -Be 'verified'
        (Test-UagStepOk -State $st -Step 'service') | Should -BeTrue
        $ev = Join-Path $script:RunDir 'verify' 'UAG1' 'service' 'into-service.txt'
        (Test-Path -LiteralPath $ev -PathType Leaf) | Should -BeTrue
        (Get-Content -LiteralPath $ev -Raw) | Should -Match 'UAG1 into service OK'
        (Get-Content -LiteralPath (Join-Path $script:RunDir 'run.log') -Raw) | Should -Match 'service UAG1 OK 6=ok'
    }
    It 'uses 300 s when the context names no wait' {
        $script:Ctx.Remove('CutoverWaitSeconds')
        $null = Out-Lines { $null = Invoke-UagDeployService -Plan (New-Plan) -Context $script:Ctx }
        @($script:Calls | Where-Object { $_ -like 'cutover *' })[0] | Should -Match 'wait=300$'
    }
    It 'signs in through the browser for a row whose INI turns admin SAML on' {
        $null = Out-Lines { $null = Invoke-UagDeployService -Plan (New-Plan 'saml.ini') -Context $script:Ctx }
        $script:Calls[0] | Should -Be 'signin saml=True'
    }
    It 'fails at the step service when the health URL never answers 200, and runs no check' {
        $script:CutOk = $false
        $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployService -Plan (New-Plan) -Context $script:Ctx) })
        @($script:Calls) | Should -Not -Contain 'checks service'
        $script:Rows[0].Result | Should -Be 'failed'
        $script:Rows[0].Detail | Should -Match '^the appliance is not in service: the health URL of the new appliance did not answer 200'
        $script:Rows[0].Detail | Should -Not -Match 'old appliance' -Because 'a Deploy row has no old appliance'
        $text | Should -Match '\[FAILED\] into service, '
        $st = Get-UagState -RunDir $script:RunDir -Name 'UAG1'
        $st.state | Should -Be 'failed'
        [string]$st.steps.service.result | Should -Be 'failed'
        (Get-Content -LiteralPath (Join-Path $script:RunDir 'verify' 'UAG1' 'service' 'into-service.txt') -Raw) | Should -Match 'UAG1 into service FAILED'
    }
    It 'fails at the step service when a check fails once the appliance is in service' {
        $script:ChecksOk = $false
        $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployService -Plan (New-Plan) -Context $script:Ctx) })
        $script:Rows[0].Result | Should -Be 'failed'
        $script:Rows[0].Detail | Should -Match '^un-quiesced, 200 on the health URL, and then: 6\. health: the health URL answered 503'
        $text | Should -Match '\[FAILED\] 6\. health'
        (Get-UagState -RunDir $script:RunDir -Name 'UAG1').state | Should -Be 'failed'
    }
    It 'changes nothing when the appliance reports no address for its health URL' {
        $script:Ip0 = ''
        $null = Out-Lines { $script:Rows = @(Invoke-UagDeployService -Plan (New-Plan) -Context $script:Ctx) }
        @($script:Calls | Where-Object { $_ -like 'cutover *' }).Count | Should -Be 0
        $script:Rows[0].Result | Should -Be 'failed'
        $script:Rows[0].Detail | Should -Match 'no health URL is known'
    }
    It 'a sign-in nobody finished fails the step with the words of the sign-in' {
        $script:SignInFails = $true
        $null = Out-Lines { $script:Rows = @(Invoke-UagDeployService -Plan (New-Plan 'saml.ini') -Context $script:Ctx) }
        @($script:Calls | Where-Object { $_ -like 'cutover *' }).Count | Should -Be 0 -Because 'nothing is changed on an appliance nobody signed in to'
        $script:Rows[0].Step | Should -Be 'service'
        $script:Rows[0].Detail | Should -Match 'SAML authentication was not completed'
    }

    Context 'in the row of a Deploy (Invoke-UagDeployRow)' {
        It 'goes into service after a verification which passed' {
            $p = New-Plan
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) })
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('verify=ok', 'service=ok')
            @($script:Calls | Where-Object { $_ -like 'expectation *' }) | Should -Be @('expectation inService=False', 'expectation inService=True') -Because 'the first verification follows the INI, the second expects in service'
            @($script:Calls | Where-Object { $_ -like 'checks *' }) | Should -Be @('checks UAG1', 'checks service')
            $text | Should -Match '\[verified\] .*\[in service\] '
        }
        It 'leaves the appliance alone after a verification which failed' {
            $script:ChecksOk = $false
            $null = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan (New-Plan) -Context $script:Ctx -SkipChild $true) }
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('verify=failed')
            @($script:Calls | Where-Object { $_ -like 'cutover *' }).Count | Should -Be 0 -Because 'an appliance which failed a check is never put into service'
        }
        It 'stops at verified without the aim, as before 0.11.2' {
            $script:Ctx.IntoService = $false
            $null = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan (New-Plan) -Context $script:Ctx -SkipChild $true) }
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('verify=ok')
            @($script:Calls | Where-Object { $_ -like 'cutover *' }).Count | Should -Be 0
            $ctx2 = @{} + $script:Ctx; $ctx2.Remove('IntoService')
            $null = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan (New-Plan) -Context $ctx2 -SkipChild $true) }
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('verify=ok') -Because 'a context of an earlier caller has no such key'
        }
        It 'goes straight to the service step for a row verified earlier' {
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan (New-Plan) -Context $script:Ctx -SkipChild $true -SkipVerify $true) })
            @($script:Calls) | Should -Not -Contain 'wait' -Because 'the admin API is not waited for a second time'
            @($script:Calls | Where-Object { $_ -like 'checks *' }) | Should -Be @('checks service') -Because 'the verification of the quiesced appliance is not run again'
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('service=ok')
            $text | Should -Match 'verified earlier in this run; into service follows'
        }
    }

    Context 'in the loop of a resumed Deploy (Invoke-UagDeployMode)' {
        BeforeEach {
            function Clear-UagStaleLaunchCopy { param($RunDir, $Plans) return @() }
            $script:A = New-Plan 'quiesced.ini' 'UAGA'; $script:B = New-Plan 'quiesced.ini' 'UAGB'; $script:C = New-Plan 'quiesced.ini' 'UAGC'
            $null = Set-Steps $script:RunDir $script:A 'verified' @('deploy', 'ok', 'verify', 'ok', 'service', 'ok')
            $null = Set-Steps $script:RunDir $script:B 'verified' @('deploy', 'ok', 'verify', 'ok')
            $null = Set-Steps $script:RunDir $script:C 'failed' @('deploy', 'ok', 'verify', 'failed')
        }
        It 'skips a row in service, puts a verified row into service, verifies a deployed row first' {
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployMode -Plans @($script:A, $script:B, $script:C) -RunDir $script:RunDir -Context $script:Ctx -Resuming $true) })
            @($script:Rows | ForEach-Object { "$($_.Name) $($_.Step)=$($_.Result)" }) | Should -Be @('UAGA service=skipped', 'UAGB service=ok', 'UAGC verify=ok', 'UAGC service=ok')
            $text | Should -Match '\[resume\] UAGA: in service earlier in this run; skipped'
            $text | Should -Match '\[resume\] UAGB: verified earlier in this run; it goes into service now'
            $text | Should -Match '\[resume\] UAGC: deployed earlier in this run \(its verification failed\); the verification runs again'
            $text | Should -Match '\[1/2\] UAGB\s+into service'
            $text | Should -Match '\[2/2\] UAGC\s+verification, into service'
            @($script:Calls) | Should -Not -Contain 'checks UAGB' -Because 'UAGB is not verified a second time before it goes into service'
        }
        It 'says a way into service failed before, and tries it again' {
            $null = Set-Steps $script:RunDir $script:B 'failed' @('service', 'failed')
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployMode -Plans @($script:B) -RunDir $script:RunDir -Context $script:Ctx -Resuming $true) })
            $text | Should -Match '\[resume\] UAGB: verified earlier in this run \(its way into service failed\); it goes into service now'
            @($script:Rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('service=ok')
            (Get-UagState -RunDir $script:RunDir -Name 'UAGB').state | Should -Be 'verified'
        }
        It 'without the aim it skips every verified row, as before 0.11.2' {
            $script:Ctx.IntoService = $false
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployMode -Plans @($script:A, $script:B) -RunDir $script:RunDir -Context $script:Ctx -Resuming $true) })
            @($script:Rows | ForEach-Object { "$($_.Name) $($_.Step)=$($_.Result)" }) | Should -Be @('UAGA verify=skipped', 'UAGB verify=skipped')
            $text | Should -Match '\[resume\] UAGB: verified earlier in this run; skipped'
            @($script:Calls).Count | Should -Be 0
        }
    }
}

Describe 'Whether a Deploy puts its appliances into service (Resolve-UagDeployService)' {
    BeforeEach {
        $script:Asked = [System.Collections.Generic.List[string]]::new(); $script:Answer = $true
        function Read-UiYesNo { param([string]$Prompt, [bool]$Default, [switch]$Explicit) $script:Asked.Add("$Prompt explicit=$([bool]$Explicit)"); return $script:Answer }
        $script:Q = New-Plan 'quiesced.ini' 'UAGQ'; $script:N = New-Plan 'active.ini' 'UAGN'
        $script:RunDir = New-RunDir
    }
    It 'a switch decides and nothing is asked' {
        $r = Resolve-UagDeployService -Plans @($script:Q) -IntoService $true -StayQuiesced $false -Apply $true -Resuming $false -RunDir '' -MayAsk $true
        $r.IntoService | Should -BeTrue; $r.StayQuiesced | Should -BeFalse; $r.Asked | Should -BeFalse
        $r = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $true -Apply $true -Resuming $false -RunDir '' -MayAsk $true
        $r.IntoService | Should -BeFalse; $r.StayQuiesced | Should -BeTrue
        $script:Asked.Count | Should -Be 0
    }
    It 'a dry run asks nothing' {
        $r = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $false -Apply $false -Resuming $false -RunDir '' -MayAsk $true
        $r.IntoService | Should -BeFalse; $r.StayQuiesced | Should -BeFalse; $r.Asked | Should -BeFalse
        $script:Asked.Count | Should -Be 0
    }
    It 'with nobody to ask nothing is asked and the appliances stay as their INI says' {
        $r = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $false -RunDir '' -MayAsk $false
        $r.IntoService | Should -BeFalse; $r.Asked | Should -BeFalse
        $script:Asked.Count | Should -Be 0
    }
    It 'asks nothing when no row boots quiesced' {
        $r = Resolve-UagDeployService -Plans @($script:N) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $false -RunDir '' -MayAsk $true
        $r.Asked | Should -BeFalse
        $script:Asked.Count | Should -Be 0
    }
    It 'asks ONE question for an apply with a quiesced row, and the whole word yes puts them into service' {
        $text = Flat (Out-Lines { $script:R = Resolve-UagDeployService -Plans @($script:Q, $script:N) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $false -RunDir '' -MayAsk $true })
        $script:Asked.Count | Should -Be 1
        $script:Asked[0] | Should -Be 'Put each new appliance into service once it is verified? explicit=True' -Because 'no default is taken for a person who did not answer'
        $script:R.IntoService | Should -BeTrue; $script:R.StayQuiesced | Should -BeFalse; $script:R.Asked | Should -BeTrue
        $text | Should -Match '1 appliance\(s\) boot quiesced from their INI \(UAGQ\)'
        $text | Should -Not -Match 'UAGN' -Because 'a row which boots in service is not part of the question'
    }
    It 'no leaves them quiesced, and is a decision of its own' {
        $script:Answer = $false
        $null = Out-Lines { $script:R = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $false -RunDir '' -MayAsk $true }
        $script:R.IntoService | Should -BeFalse; $script:R.StayQuiesced | Should -BeTrue; $script:R.Asked | Should -BeTrue
    }
    It 'on a resume it asks for a verified row still quiesced, and not for a row in service' {
        $null = Set-Steps $script:RunDir $script:Q 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Out-Lines { $script:R = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $true -RunDir $script:RunDir -MayAsk $true }
        $script:R.Asked | Should -BeTrue -Because 'every row verified, every appliance still quiesced'
        $null = Set-Steps $script:RunDir $script:Q 'verified' @('service', 'ok')
        $script:Asked.Clear()
        $null = Out-Lines { $script:R = Resolve-UagDeployService -Plans @($script:Q) -IntoService $false -StayQuiesced $false -Apply $true -Resuming $true -RunDir $script:RunDir -MayAsk $true }
        $script:R.Asked | Should -BeFalse
        $script:Asked.Count | Should -Be 0
    }
}

Describe 'The closing lines of a Deploy' {
    BeforeEach {
        $script:RunDir = New-RunDir
        Set-Manifest $script:RunDir @{ Workbook = 'uags.xlsx' }
        $script:Q1 = New-Plan 'quiesced.ini' 'UAGQ1'; $script:Q2 = New-Plan 'quiesced.ini' 'UAGQ2'; $script:N = New-Plan 'active.ini' 'UAGN'
    }
    It 'names the appliances verified and still quiesced, and types out the command which finishes them' {
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Set-Steps $script:RunDir $script:Q2 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Set-Steps $script:RunDir $script:N 'verified' @('deploy', 'ok', 'verify', 'ok')
        $lines = @(Get-UagDeployNextLines -Plans @($script:Q1, $script:Q2, $script:N) -RunDir $script:RunDir -IntoService $false -Width 200)
        $lines[0].Kind | Should -Be 'text'
        $lines[0].Text | Should -Match "Next: 2 appliance\(s\) verified and still quiesced, so out of service: $([regex]::Escape([string]$script:Q1.VmName)), $([regex]::Escape([string]$script:Q2.VmName))\. To put them into service"
        $cmd = (@($lines | Where-Object { $_.Kind -eq 'cmd' } | ForEach-Object { $_.Text.Trim() }) -join ' ')
        $cmd | Should -Match '-Resume '
        $cmd | Should -Match ([regex]::Escape($script:RunDir))
        $cmd | Should -Match '-IntoService -Apply$' -Because 'the command is the resume of this run with the one switch, before -Apply'
        $cmd | Should -Not -Match '(?i)password'
        $lines[$lines.Count - 1].Text | Should -Match 'A row not verified yet is verified first by the same command'
    }
    It 'says it for one appliance in the singular' {
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('deploy', 'ok', 'verify', 'ok')
        $lines = @(Get-UagDeployNextLines -Plans @($script:Q1) -RunDir $script:RunDir -IntoService $false)
        $lines[0].Text | Should -Match '1 appliance\(s\) verified and still quiesced.*To put it into service'
    }
    It 'has the plain line when nothing is verified and quiesced' {
        $null = Set-Steps $script:RunDir $script:N 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Set-Steps $script:RunDir $script:Q1 'failed' @('deploy', 'ok', 'verify', 'failed')
        $lines = @(Get-UagDeployNextLines -Plans @($script:N, $script:Q1) -RunDir $script:RunDir -IntoService $false)
        $lines.Count | Should -Be 1
        $lines[0].Text | Should -Match 'Next: -Resume re-verifies a deployed appliance and skips a verified one\.'
        @($lines | Where-Object { $_.Kind -eq 'cmd' }).Count | Should -Be 0 -Because 'a failed row has its command under What failed'
    }
    It 'says what in service means for a run which put its appliances there' {
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('deploy', 'ok', 'verify', 'ok', 'service', 'ok')
        $lines = @(Get-UagDeployNextLines -Plans @($script:Q1) -RunDir $script:RunDir -IntoService $true)
        $lines.Count | Should -Be 1
        $lines[0].Text | Should -Match 'an appliance in service answers 200 on its health URL'
    }
    It 'no longer tells the administrator to change temporary credentials' {
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('deploy', 'ok', 'verify', 'ok')
        $all = (@(Get-UagDeployNextLines -Plans @($script:Q1) -RunDir $script:RunDir -IntoService $false) + @(Get-UagDeployNextLines -Plans @($script:Q1) -RunDir $script:RunDir -IntoService $true) | ForEach-Object { $_.Text }) -join ' '
        $all | Should -Not -Match '(?i)temporary'
    }
    It 'counts the rows, and says how many are verified yet out of service' {
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Set-Steps $script:RunDir $script:Q2 'failed' @('deploy', 'ok', 'verify', 'failed')
        $null = Set-Steps $script:RunDir $script:N 'verified' @('deploy', 'ok', 'verify', 'ok')
        (Get-UagDeployRowsLine -Plans @($script:Q1, $script:Q2, $script:N) -RunDir $script:RunDir -IntoService $false) | Should -Be '  Rows: 2 of 3 verified (done), 1 of them still quiesced (out of service); 1 not done.'
        (Get-UagDeployRowsLine -Plans @($script:N) -RunDir $script:RunDir -IntoService $false) | Should -Be '  Rows: 1 of 1 verified (done).'
        (Get-UagDeployRowsLine -Plans @($script:Q1, $script:Q2, $script:N) -RunDir $script:RunDir -IntoService $true) | Should -Be '  Rows: 0 of 3 in service (done); 3 not done.'
        $null = Set-Steps $script:RunDir $script:Q1 'verified' @('service', 'ok')
        (Get-UagDeployRowsLine -Plans @($script:Q1, $script:N) -RunDir $script:RunDir -IntoService $true) | Should -Be '  Rows: 1 of 2 in service (done); 1 not done.'
        (Get-UagDeployRowsLine -Plans @($script:Q1) -RunDir $script:RunDir -IntoService $false) | Should -Be '  Rows: 1 of 1 verified (done).' -Because 'a row put into service earlier is not counted as quiesced'
    }
}

Describe 'The records of a Deploy run which puts its appliances into service' {
    BeforeEach {
        $script:RunDir = New-RunDir
        $script:P = New-Plan
    }
    It 'a verified row is in progress while its way into service is left, and done without the aim' {
        $st = Set-Steps $script:RunDir $script:P 'verified' @('deploy', 'ok', 'verify', 'ok')
        (Get-UagRowStanding -Mode 'Deploy' -State $st -RunDir $script:RunDir).Standing | Should -Be 'done'
        $s = Get-UagRowStanding -Mode 'Deploy' -State $st -RunDir $script:RunDir -IntoService $true
        $s.Standing | Should -Be 'inProgress'
        $s.LastStep | Should -Be 'verify'
        $st = Set-Steps $script:RunDir $script:P 'verified' @('service', 'ok')
        (Get-UagRowStanding -Mode 'Deploy' -State $st -RunDir $script:RunDir -IntoService $true).Standing | Should -Be 'done'
    }
    It 'reads the aim of the run from its manifest' {
        $null = Set-Steps $script:RunDir $script:P 'verified' @('deploy', 'ok', 'verify', 'ok')
        Set-Manifest $script:RunDir @{ IntoService = $true }
        @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy')[0].Standing | Should -Be 'inProgress'
        Set-Manifest $script:RunDir @{ IntoService = $false }
        @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy')[0].Standing | Should -Be 'done'
        Set-Manifest $script:RunDir @{ Workbook = 'uags.xlsx' }
        @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy')[0].Standing | Should -Be 'done' -Because 'a run folder of an earlier version records no such parameter'
        Remove-Item -LiteralPath (Join-Path $script:RunDir 'manifest.json') -Force
        @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy')[0].Standing | Should -Be 'done' -Because 'a manifest which cannot be read says no'
    }
    It 'a failed way into service is a failed row at the step service, with the file of its un-quiesce' {
        $dir = Join-Path $script:RunDir 'verify' 'UAG1' 'service'; $null = New-Item -ItemType Directory -Path $dir -Force
        $ev = Join-Path $dir 'into-service.txt'; [IO.File]::WriteAllText($ev, 'x')
        $null = Set-Steps $script:RunDir $script:P 'verified' @('deploy', 'ok', 'verify', 'ok')
        $null = Write-UagState -RunDir $script:RunDir -Row $script:P.Row -State 'failed' -Step 'service' -Result 'failed' -Detail 'the appliance is not in service: last 503' -Files @($ev) -ErrorText 'the appliance is not in service: last 503'
        $s = Get-UagRowStanding -Mode 'Deploy' -State (Get-UagState -RunDir $script:RunDir -Name 'UAG1') -RunDir $script:RunDir -IntoService $true
        $s.Standing | Should -Be 'failed'
        $s.Step | Should -Be 'service'
        $s.File | Should -Be $ev
        Set-Manifest $script:RunDir @{ IntoService = $true }
        $text = Flat (@(Get-UagWhatFailedLines -Standings @($s) -Mode 'Deploy' -RunDir $script:RunDir -Width 200) | ForEach-Object { $_.Text })
        $text | Should -Match 'UAG1: failed at service'
        $text | Should -Match 'the row goes on at its way into service; nothing is deployed or verified a second time first'
        $text | Should -Match 'To resume'
    }
    It 'a sign-in nobody finished is nothing to fix: the next step is the resume and the sign-in' {
        $why = 'SAML authentication was not completed within 5 minutes. Complete the login in the browser window before the timer expires.'
        $null = Set-Steps $script:RunDir $script:P 'deployed' @('deploy', 'ok')
        $null = Write-UagState -RunDir $script:RunDir -Row $script:P.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail $why -ErrorText $why
        Set-Manifest $script:RunDir @{ IntoService = $true }
        $lines = @(Get-UagWhatFailedLines -Standings @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy') -Mode 'Deploy' -RunDir $script:RunDir -Width 200)
        $text = Flat ($lines | ForEach-Object { $_.Text })
        $text | Should -Match 'UAG1: failed at verify'
        $text | Should -Match 'Next: nothing is to be fixed: resume \(the command below\) and finish the browser sign-in when it opens'
        $text | Should -Match 'A VM already deployed is not deployed again'
        $text | Should -Match '-SignInAnswerMinutes 0'
        $text | Should -Not -Match 'fix the cause'
        (@($lines | Where-Object { $_.Kind -eq 'cmd' } | ForEach-Object { $_.Text.Trim() }) -join ' ') | Should -Match '-Resume .* -Apply$'
    }
    It 'any other failed verification still says to fix the cause' {
        $null = Set-Steps $script:RunDir $script:P 'deployed' @('deploy', 'ok')
        $null = Write-UagState -RunDir $script:RunDir -Row $script:P.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail '4. services: Horizon is not RUNNING' -ErrorText '4. services: Horizon is not RUNNING'
        Set-Manifest $script:RunDir @{ Workbook = 'uags.xlsx' }
        $text = Flat (@(Get-UagWhatFailedLines -Standings @(Get-UagRunStandings -RunDir $script:RunDir -Mode 'Deploy') -Mode 'Deploy' -RunDir $script:RunDir -Width 200) | ForEach-Object { $_.Text })
        $text | Should -Match 'fix the cause, then resume \(the command below\): a VM already deployed is verified again'
    }
}

Describe 'A decision of a resume is kept with the run (Write-UagRunManifestParameter)' {
    It 'adds the two parameters and keeps every other one' {
        $run = New-RunDir
        Set-Manifest $run @{ Workbook = 'uags.xlsx'; ThrottleLimit = 4 }
        Write-UagRunManifestParameter -RunDir $run -Values @{ IntoService = $true; StayQuiesced = $false }
        $m = Get-Content -LiteralPath (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.IntoService | Should -BeTrue
        $m.parameters.StayQuiesced | Should -BeFalse
        $m.parameters.Workbook | Should -Be 'uags.xlsx'
        $m.parameters.ThrottleLimit | Should -Be 4
        $m.mode | Should -Be 'Deploy'
        $m.version | Should -Be $script:Version
    }
    It 'gives a manifest with no parameters its first ones' {
        $run = New-RunDir
        [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), '{"mode":"Deploy","version":"0.10.6"}')
        Write-UagRunManifestParameter -RunDir $run -Values @{ IntoService = $true }
        (Get-Content -LiteralPath (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.IntoService | Should -BeTrue
    }
    It 'is one note when the manifest cannot be written, never an error' {
        $run = Join-Path $script:Work 'no-such-run'
        $text = Flat (Out-Lines { { Write-UagRunManifestParameter -RunDir $run -Values @{ IntoService = $true } } | Should -Not -Throw })
        $text | Should -Match 'the manifest of the run could not take the decision of this resume'
    }
}

Describe 'The parameters of 0.11.2 on a resume' {
    It 'records the two Deploy switches as one group, and -InService for Verify' {
        $into = @($script:UagResumeParameters | Where-Object { $_.N -eq 'IntoService' })[0]
        $stay = @($script:UagResumeParameters | Where-Object { $_.N -eq 'StayQuiesced' })[0]
        $into | Should -Not -BeNullOrEmpty; $stay | Should -Not -BeNullOrEmpty
        $into.K | Should -Be 'Switch'; @($into.M) | Should -Be @('Deploy'); $into.Group | Should -Be 'Service'
        $stay.Group | Should -Be 'Service' -Because 'a resume giving one of the two does not take the other back from the manifest'
        $ins = @($script:UagResumeParameters | Where-Object { $_.N -eq 'InService' })[0]
        @($ins.M) | Should -Be @('Verify')
        @(@($script:UagResumeParameters | Where-Object { $_.N -eq 'CutoverWaitSeconds' })[0].M) | Should -Contain 'Deploy'
    }
}

Describe 'The switches of 0.11.2 on the command line' {
    BeforeAll {
        $script:Csv = Join-Path $script:Work 'rows.csv'
        [IO.File]::WriteAllText($script:Csv, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,quiesced.ini,Y`n")
        function Invoke-Script([string[]]$More) {
            $argList = @('-NoProfile', '-File', $script:Script, '-Workbook', $script:Csv, '-OutputRoot', (Join-Path $script:Work 'out'), '-NoColor', '-NoGuide', '-ThrottleLimit', '1') + $More
            $out = & pwsh @argList 2>&1 | ForEach-Object { "$_" }
            return [pscustomobject]@{ Text = ((@($out) -join ' ') -replace '\s+', ' '); Exit = $LASTEXITCODE }
        }
    }
    It 'refuses -IntoService with -StayQuiesced before any work' {
        # The refusal comes before the workbook is read: no INI is parsed, nothing is looked up.
        $r = Invoke-Script @('-Mode', 'Deploy', '-UagDeployScript', (Join-Path $script:Pkg 'uagdeploy.ps1'), '-IniFolder', $script:IniDir, '-IntoService', '-StayQuiesced')
        $r.Exit | Should -Not -Be 0
        $r.Text | Should -Match '-IntoService and -StayQuiesced exclude each other'
        $r.Text | Should -Not -Match 'INI checks'
        (Test-Path -LiteralPath (Join-Path $script:Work 'out')) | Should -BeFalse
    }
    It 'names the three switches in the help, inside 78 columns' {
        $out = & pwsh -NoProfile -File $script:Script -Help -NoColor 2>&1 | ForEach-Object { "$_" }
        @($out | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $text = (@($out) -join ' ') -replace '\s+', ' '
        $text | Should -Match '-IntoService'
        $text | Should -Match '-StayQuiesced'
        $text | Should -Match '-InService'
        $text | Should -Match 'Into service \(0\.11\.2\)'
    }
}
