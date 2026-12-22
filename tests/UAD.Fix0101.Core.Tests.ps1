# UAG-Automated-Deploy.ps1 0.10.1: the REST calls, the import, the export
# and the verification. Nothing reaches a network: the request guard
# Invoke-UagRequest is replaced by a stub answering from a rule file, in
# this process and, through a copy of the assembled script, in the parallel
# runspaces of the fleet loop (which define their functions from the script
# file named by $script:ScriptPath).
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0101-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force

    # The stub of the request guard: the first rule whose method (when set)
    # and URI pattern match answers; a status of 300 or more is thrown as the
    # real guard throws it; no rule is an HTTP 404. Every call leaves one
    # file in the log folder (parallel runspaces never share a file handle).
    $script:StubText = @'
function Invoke-UagRequest {
    param([string]$Method, [string]$Uri, [hashtable]$Headers = @{}, [string]$Body, [string]$Accept = 'application/json',
          [string]$ExpectContentType = 'application/json', [int]$TimeoutSec = 120, [switch]$SkipCertificateCheck)
    if ($env:UAG_FIX_LOGDIR) { [IO.File]::WriteAllText((Join-Path $env:UAG_FIX_LOGDIR ("{0:d19}-{1}.txt" -f [DateTime]::UtcNow.Ticks, [guid]::NewGuid().ToString('n'))), "$Method $Uri") }
    $rules = [IO.File]::ReadAllText($env:UAG_FIX_RULES) | ConvertFrom-Json
    foreach ($r in @($rules)) {
        if ($r.method -and $r.method -ne $Method) { continue }
        if ($Uri -notmatch $r.match) { continue }
        $status = [int]$r.status
        if ($status -ge 300) { throw "HTTP ${status}: $Method $Uri failed. $($r.body)" }
        $content = if ($r.file) { [IO.File]::ReadAllText($r.file) } else { [string]$r.body }
        $ct = [string]$r.ct
        if ($ExpectContentType -and -not $ct.StartsWith($ExpectContentType)) { throw "Content-Type '$ct' from $Method $Uri is not '$ExpectContentType'" }
        return [pscustomobject]@{ StatusCode = $status; ContentType = $ct; Content = $content }
    }
    throw "HTTP 404: $Method $Uri failed."
}
'@
    # The copy of the assembled script with the stub in place of the guard.
    $tokens = $null; $errors = $null
    $text = [IO.File]::ReadAllText($script:Script)
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Invoke-UagRequest' }, $false)
    $script:StubCopy = Join-Path $script:Work 'UAG-Automated-Deploy.ps1'
    [IO.File]::WriteAllText($script:StubCopy, $text.Substring(0, $fn.Extent.StartOffset) + $script:StubText + $text.Substring($fn.Extent.EndOffset), [Text.UTF8Encoding]::new($false))
    $script:ScriptPath = $script:StubCopy
    . ([scriptblock]::Create($script:StubText))

    function Set-StubRules {
        # Writes the rule file and empties the call log; returns nothing.
        param([object[]]$Rules)
        $env:UAG_FIX_RULES = Join-Path $script:Work 'rules.json'
        $env:UAG_FIX_LOGDIR = Join-Path $script:Work 'calls'
        if (Test-Path -LiteralPath $env:UAG_FIX_LOGDIR) { Remove-Item -LiteralPath $env:UAG_FIX_LOGDIR -Recurse -Force }
        $null = New-Item -ItemType Directory -Path $env:UAG_FIX_LOGDIR -Force
        [IO.File]::WriteAllText($env:UAG_FIX_RULES, (ConvertTo-Json -InputObject @($Rules) -Depth 5))
    }
    function Get-StubCalls {
        return @(Get-ChildItem -LiteralPath $env:UAG_FIX_LOGDIR -File | Sort-Object Name | ForEach-Object { [IO.File]::ReadAllText($_.FullName) })
    }
    function New-Rule { param([string]$Match, [string]$Method = '', [int]$Status = 200, [string]$Ct = 'application/json', [string]$Body = '', [string]$File = '')
        return [ordered]@{ match = $Match; method = $Method; status = $Status; ct = $Ct; body = $Body; file = $File } }

    # Two appliances of the stub: the aggregate with an ip0, the stats per release.
    $agg = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json -Depth 100
    $agg.generalSettings | Add-Member -NotePropertyName ip0 -NotePropertyValue '192.0.2.11' -Force
    $script:AggA = Join-Path $script:Work 'agg-a.json'
    [IO.File]::WriteAllText($script:AggA, ($agg | ConvertTo-Json -Depth 100))
    $agg.generalSettings.ip0 = '192.0.2.12'
    $script:AggB = Join-Path $script:Work 'agg-b.json'
    [IO.File]::WriteAllText($script:AggB, ($agg | ConvertTo-Json -Depth 100))
    # The export reads the aggregate through the lifted INI builder, which
    # needs the full shape: the full made-up aggregate
    # (settings-uag3-full.json).
    $script:FullA = Join-Path $script:Work 'full-a.json'
    [IO.File]::WriteAllText($script:FullA, (Get-FixtureText 'json/settings-uag3-full.json'))
    $script:Stats2609 = Get-FixturePath 'xml/stats-running.xml'
    $script:Stats2606 = Join-Path $script:Work 'stats-2606.xml'
    [IO.File]::WriteAllText($script:Stats2606, ([IO.File]::ReadAllText($script:Stats2609).Replace('<uagVersion>26.09.0</uagVersion>', '<uagVersion>26.06.0</uagVersion>')))
    $script:ApplianceRules = @(
        (New-Rule -Match '/rest/v1/jwt/login$' -Method POST -Body '{"accessToken":"stub-jwt-token-abc"}'),
        (New-Rule -Match '/rest/v1/jwt/invalidate$' -Method DELETE -Ct ''),
        (New-Rule -Match '^https://a\.example\.test:9443/rest/v1/config/settings$' -Method GET -File $script:AggA),
        (New-Rule -Match '^https://b\.example\.test:9443/rest/v1/config/settings$' -Method GET -File $script:AggB),
        (New-Rule -Match '^https://a\.example\.test:9443/rest/v1/monitor/stats$' -Ct 'application/xml' -File $script:Stats2609),
        (New-Rule -Match '^https://b\.example\.test:9443/rest/v1/monitor/stats$' -Ct 'application/xml' -File $script:Stats2606),
        (New-Rule -Match '/rest/v1/config/system$' -Method GET -Body '{"quiesceMode":false,"uagName":"UAG1"}'),
        (New-Rule -Match 'favicon\.ico$' -Ct 'image/x-icon')
    )
    $script:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Adm1nStubPass!' -AsPlainText -Force))

    function New-Run {
        $run = Join-Path $script:Work ("run-" + [guid]::NewGuid().ToString('n'))
        foreach ($d in 'state', 'export', 'import', 'verify') { $null = New-Item -ItemType Directory -Path (Join-Path $run $d) -Force }
        return $run
    }
}

AfterAll {
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item env:UAG_FIX_RULES, env:UAG_FIX_LOGDIR -ErrorAction SilentlyContinue
}

Describe 'every function a parallel worker calls is in its function list (a static closure over the AST)' {
    BeforeAll {
        $t = $null; $e = $null
        $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$t, [ref]$e)
        $script:AllFns = @{}
        foreach ($f in $script:Ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $script:AllFns[$f.Name] = $f }
        $lifted = ($script:Ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$script:UagLiftedFunctionNames' }, $true) | Select-Object -First 1).Right.Extent.Text
        $script:LiftedNames = @([regex]::Matches($lifted, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
        function Get-WorkerListMissing {
            # The script functions called by the functions of the list of
            # -Mode, but absent from it. Not counted: a function defined inside
            # a listed function, a call guarded by Get-Command of its name in
            # the caller, and Get-UagSamlSession, which Connect-UagAuth calls
            # only in-process (it throws first when CanReauth is false, the
            # case of every parallel worker). 0.10.3: nor the three
            # functions standing in front of the cmdlets Write-Host,
            # Write-Warning and Read-Host for the console log of the main
            # process: a worker defines none of them, so the same calls of
            # the lifted blocks reach the cmdlets there, as before.
            param([string]$ModeFunction)
            $fnsAst = $script:AllFns[$ModeFunction].FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$fns' }, $true) | Select-Object -First 1
            $names = @([regex]::Matches($fnsAst.Right.Extent.Text, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }) + $script:LiftedNames
            $set = [System.Collections.Generic.HashSet[string]]::new([string[]]$names, [StringComparer]::OrdinalIgnoreCase)
            $missing = [System.Collections.Generic.List[string]]::new()
            foreach ($n in $names) {
                $def = $script:AllFns[$n]
                if (-not $def) { $missing.Add("$n (listed, not defined)"); continue }
                $nested = @($def.Body.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object Name)
                foreach ($c in $def.FindAll({ param($a) $a -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    $cn = $c.GetCommandName()
                    if (-not $cn -or $set.Contains($cn) -or -not $script:AllFns.ContainsKey($cn)) { continue }
                    if ($cn -in $nested) { continue }
                    if ($cn -in @('Write-Host', 'Write-Warning', 'Read-Host')) { continue }
                    if ($def.Extent.Text -match ('Get-Command\s+' + [regex]::Escape($cn))) { continue }
                    if ($cn -eq 'Get-UagSamlSession' -and $n -eq 'Connect-UagAuth' -and $def.Extent.Text -match 'CanReauth\)\s*\{\s*throw') { continue }
                    if (-not $missing.Contains("$cn <- $n")) { $missing.Add("$cn <- $n") }
                }
            }
            return @($missing)
        }
    }
    It 'the Verify list is closed (check 4 calls Invoke-UagBetweenPolls and Format-UagServiceList, Open-UagRowAuth calls Get-UagSamlSessionField)' {
        @(Get-WorkerListMissing -ModeFunction 'Invoke-UagVerifyMode') | Should -BeNullOrEmpty
    }
    It 'the Export list is closed (Open-UagRowAuth, the redaction helpers, the side-read register)' {
        @(Get-WorkerListMissing -ModeFunction 'Invoke-UagExportMode') | Should -BeNullOrEmpty
    }
    It 'no worker list names a stand-in of the console log, and each stand-in is a function of the script calling its cmdlet (0.10.3)' {
        foreach ($mode in 'Invoke-UagVerifyMode', 'Invoke-UagExportMode') {
            $fnsAst = $script:AllFns[$mode].FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$fns' }, $true) | Select-Object -First 1
            foreach ($n in 'Write-Host', 'Write-Warning', 'Read-Host') { $fnsAst.Right.Extent.Text | Should -Not -Match "'$n'" -Because 'a worker prints nothing itself: its lines come back to the main process, which logs them' }
        }
        foreach ($n in 'Write-Host', 'Write-Warning', 'Read-Host') {
            $script:AllFns.ContainsKey($n) | Should -BeTrue
            $script:AllFns[$n].Extent.Text | Should -Match ([regex]::Escape("Microsoft.PowerShell.Utility\$n @PSBoundParameters"))
        }
    }
}

Describe 'Verify with two parallel workers on the stubbed web layer' {
    BeforeAll {
        # The script parameters Invoke-UagVerifyMode reads from the scope of the run.
        $script:UagSamlSessions = @{}
        $script:VcSkipCert = $true
    }
    It 'one row failing check 3 ends failed without a verified state, the other verified; both reached their checks' {
        Set-StubRules -Rules $script:ApplianceRules
        $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = '26.09'; $NoVCenterCheck = $true; $VCenterCredential = $null
        $run = New-Run
        $rows = @([pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = '' },
                  [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = '' })
        $res = @(. { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $script:Cred -ThrottleLimit 2 -Resuming $false } 6>$null)
        ($res | Where-Object Name -eq 'UAGA').Result | Should -Be 'ok'
        ($res | Where-Object Name -eq 'UAGB').Result | Should -Be 'failed'
        ($res | Where-Object Name -eq 'UAGB').Detail | Should -Match '3\. release: uagVersion ''26\.06\.0'' is not release 26\.09'
        ($res | Where-Object Name -eq 'UAGB').Detail | Should -Not -Match 'Invoke-UagBetweenPolls|Format-UagServiceList|is not recognized'
        (Get-UagState -RunDir $run -Name 'UAGA').state | Should -Be 'verified'
        (Get-UagState -RunDir $run -Name 'UAGB').state | Should -Be 'failed'
        $checksA = (Get-Content -LiteralPath (Join-Path $run 'verify' 'UAGA' 'checks.json') -Raw | ConvertFrom-Json).checks
        ($checksA | Where-Object Number -eq 4).Result | Should -Be 'ok' -Because 'check 4 ran in the worker (it failed on the missing functions before 0.10.1)'
        @(Get-StubCalls | Where-Object { $_ -like 'GET https://b.example.test:9443/rest/v1/monitor/stats' }).Count | Should -BeGreaterOrEqual 2
    }
}

Describe 'SAML rows in a parallel Export; a failed side read is a counted warning' {
    It 'both SAML rows export through their prologue sessions; the 500 of a side read is named in the detail of its row only' {
        $rules = @(
            (New-Rule -Match '^https://[ab]\.example\.test:9443/rest/v1/config/settings$' -Method GET -File $script:FullA),
            (New-Rule -Match '^https://b\.example\.test:9443/rest/v1/config/system$' -Method GET -Status 500 -Body 'internal error'),
            (New-Rule -Match '^https://b\.example\.test:9443/rest/v1/config/authmethod/radius-auth$' -Method GET -Status 500 -Body 'internal error')
        ) + $script:ApplianceRules
        Set-StubRules -Rules $rules
        $script:UagSamlSessions = @{
            UAGA = @{ HostName = 'a.example.test'; Port = 9443; Headers = @{ Cookie = 'JSESSIONID=stubA'; 'X-XSRF-TOKEN' = 'xsrfA' }; Kind = 'Cookie'; Error = '' }
            UAGB = @{ HostName = 'b.example.test'; Port = 9443; Headers = @{ Cookie = 'JSESSIONID=stubB'; 'X-XSRF-TOKEN' = 'xsrfB' }; Kind = 'Cookie'; Error = '' }
        }
        $Browser = ''; $SkipCertificateCheck = $false; $NoIni = $true; $Redact = $false; $AdminUIINI = $false; $NoCertificates = $true; $NoSamlMetadata = $true; $SamlSpHostName = ''
        $run = New-Run
        $rows = @([pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = 'SAML' },
                  [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = 'SAML' })
        $res = @(. { Invoke-UagExportMode -Rows $rows -RunDir $run -Cred $null -Stamp '20261118-120000' -ThrottleLimit 2 -Resuming $false } 6>$null)
        ($res | Where-Object Name -eq 'UAGA').Result | Should -Be 'ok' -Because "$(($res | Where-Object Name -eq 'UAGA').Detail)"
        ($res | Where-Object Name -eq 'UAGB').Result | Should -Be 'ok' -Because 'a missing side part is a warning, not a failed export'
        ($res | Where-Object Name -eq 'UAGA').Detail | Should -Not -Match 'side read'
        $db = ($res | Where-Object Name -eq 'UAGB').Detail
        $db | Should -Match 'side read\(s\) failed'
        $db | Should -Match 'v1/config/authmethod/radius-auth: HTTP 500'
        $db | Should -Match 'v1/config/system: HTTP 500'
        $db | Should -Not -Match 'Get-UagSamlSessionField|is not recognized'
        @(Get-StubCalls | Where-Object { $_ -like 'POST *jwt/login' }).Count | Should -Be 0 -Because 'the SAML rows use the sessions of the prologue'
    }
    It 'Get-UagAuthMethodSettings notes a 500 and not a 404' {
        Set-StubRules -Rules @((New-Rule -Match 'authmethod/securid-auth$' -Status 500 -Body 'boom'))
        $script:UagLiftedAuth = [pscustomobject]@{ BaseUri = 'https://a.example.test:9443'; Mode = 'Basic'; Headers = @{}; SkipCertificateCheck = $false }
        $script:UagSideReadFailures = [System.Collections.Generic.List[string]]::new()
        Get-UagAuthMethodSettings -Token '' -Method 'radius-auth' | Should -BeNullOrEmpty
        Get-UagAuthMethodSettings -Token '' -Method 'securid-auth' | Should -BeNullOrEmpty
        @($script:UagSideReadFailures) | Should -HaveCount 1
        $script:UagSideReadFailures[0] | Should -Match '^GET /rest/v1/config/authmethod/securid-auth: HTTP 500'
        $script:UagLiftedAuth = $null; $script:UagSideReadFailures = $null
    }
}

Describe 'One vCenter login per vCenter in Verify; an ambiguous VM name fails check 1' {
    BeforeAll {
        $script:UagSamlSessions = @{}
        $script:VcSkipCert = $true
        $script:IniPath = Get-FixturePath 'ini/good-twonic.ini'
        $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcStubPass!9' -AsPlainText -Force))
    }
    It 'a refused vCenter login is sent once for two parallel rows, and check 1 of both reads not run' {
        Set-StubRules -Rules (@((New-Rule -Match '^https://vcenter\.example\.test:443/api/session$' -Method POST -Status 401 -Body 'refused')) + $script:ApplianceRules)
        $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $script:VcCred
        $run = New-Run
        $rows = @([pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $script:IniPath },
                  [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $script:IniPath })
        $null = . { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $script:Cred -ThrottleLimit 2 -Resuming $false } 6>$null
        @(Get-StubCalls | Where-Object { $_ -like '* https://vcenter.example.test:443/*session' }).Count | Should -Be 1 -Because 'each failed login counts against the vCenter account'
        foreach ($n in 'UAGA', 'UAGB') {
            $c1 = ((Get-Content -LiteralPath (Join-Path $run 'verify' $n 'checks.json') -Raw | ConvertFrom-Json).checks | Where-Object Number -eq 1)
            $c1.Result | Should -Be 'failed'
            $c1.Detail | Should -Match 'not run: the vCenter login to vcenter\.example\.test was refused once'
        }
    }
    It 'an accepted login is shared by the workers and closed once after the loop' {
        Set-StubRules -Rules (@(
            (New-Rule -Match '^https://vcenter\.example\.test:443/api/session$' -Method POST -Body '"vc-stub-session-1"'),
            (New-Rule -Match '^https://vcenter\.example\.test:443/api/session$' -Method DELETE -Ct ''),
            (New-Rule -Match '^https://vcenter\.example\.test:443/api/vcenter/vm\?names=UAG1$' -Method GET -Body '[{"name":"UAG1","vm":"vm-101","power_state":"POWERED_ON"}]')
        ) + $script:ApplianceRules)
        $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $script:VcCred
        $run = New-Run
        $rows = @([pscustomobject]@{ Name = 'UAGA'; Fqdn = 'a.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $script:IniPath },
                  [pscustomobject]@{ Name = 'UAGB'; Fqdn = 'b.example.test'; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $script:IniPath })
        $null = . { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $script:Cred -ThrottleLimit 2 -Resuming $false } 6>$null
        $calls = Get-StubCalls
        @($calls | Where-Object { $_ -eq 'POST https://vcenter.example.test:443/api/session' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -eq 'DELETE https://vcenter.example.test:443/api/session' }).Count | Should -Be 1
        @($calls | Where-Object { $_ -like 'GET https://vcenter.example.test:443/api/vcenter/vm*' }).Count | Should -Be 2
        foreach ($n in 'UAGA', 'UAGB') {
            ((Get-Content -LiteralPath (Join-Path $run 'verify' $n 'checks.json') -Raw | ConvertFrom-Json).checks | Where-Object Number -eq 1).Result | Should -Be 'ok'
        }
    }
    It 'two VMs under the INI name fail check 1 as ambiguous, naming both ids' {
        Set-StubRules -Rules @((New-Rule -Match '/api/vcenter/vm\?names=UAG1$' -Method GET -Body '[{"name":"UAG1","vm":"vm-101","power_state":"POWERED_ON"},{"name":"UAG1","vm":"vm-202","power_state":"POWERED_OFF"}]'))
        $dir = Join-Path $script:Work ("amb-" + [guid]::NewGuid().ToString('n'))
        $auth = [pscustomobject]@{ BaseUri = 'https://a.example.test:9443'; Mode = 'Basic'; Headers = @{}; SkipCertificateCheck = $false; Token = '' }
        $res = . { Test-UagDeployed -Auth $auth -Dir $dir -Expected @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = ''; HealthCheckUrl = '' } -PollSeconds 1 -ServiceWaitSeconds 0 `
                       -VCenter @{ HostName = 'vcenter.example.test'; Port = 443; Credential = $script:VcCred; VmName = 'UAG1'; Token = 'vc-stub-session-1'; Flavor = 'api' } } 6>$null
        $c1 = $res.Checks | Where-Object Number -eq 1
        $c1.Result | Should -Be 'failed'
        $c1.Detail | Should -Match 'ambiguous: 2 VMs'
        $c1.Detail | Should -Match 'vm-101 POWERED_ON, vm-202 POWERED_OFF'
        @(Get-StubCalls | Where-Object { $_ -like '*session*' }).Count | Should -Be 0 -Because 'a session handed in is neither opened nor closed by the check'
    }
}

Describe '-Resume never sends the aggregate PUT of an import twice' {
    It 'the PUT is recorded when accepted; after a failed settle poll the resume goes on at the poll and the read-back' {
        Set-StubRules -Rules (@((New-Rule -Match '^https://a\.example\.test:9443/rest/v1/config/settings$' -Method PUT -File $script:AggA)) + $script:ApplianceRules)
        $Browser = ''; $SkipCertificateCheck = $false; $AllowCrossAppliance = $false; $AllowAdminSamlChange = $false; $ClearQuiesceMode = $false; $NoSideObjects = $true
        $SettleTimeoutMinutes = 1; $SettleStableCount = 1; $SettlePollSeconds = 1; $NoCertificates = $true; $NoSamlMetadata = $true; $SamlSpHostName = ''; $NoIni = $true; $ContinueOnError = $false
        $script:UagSamlSessions = @{}
        $run = New-Run
        $bkFile = Join-Path $run 'pre-change-backup.json'; [IO.File]::WriteAllText($bkFile, '{}')
        function Save-UagApplianceBackup { param($Auth, $Settings, $Dir, $HostToken, $Name, $Options) return [pscustomobject]@{ Lines = @(); Files = @($bkFile); IniStatus = 'NotRequested'; Warnings = 0; Detail = ''; JsonPath = $bkFile; IniPath = '' } }
        $text = [IO.File]::ReadAllText($script:AggA)
        $newRow = { [pscustomobject]@{ Line = 2; Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'a.example.test'; Port = 9443; AuthMode = ''; Json = $script:AggA; Text = $text; Object = ($text | ConvertFrom-Json -Depth 100); AuthMethodFiles = @(); QuiesceMode = $false } }
        $script:SettleCalls = 0
        function Wait-UagSettled { param($Auth, $TimeoutMinutes, $Stable, $PollSeconds, $ExpectedServices) $script:SettleCalls++; if ($script:SettleCalls -eq 1) { throw 'the console of the test closed during the settle poll' }; return $true }
        $first = @(. { Invoke-UagImportMode -Rows @(& $newRow) -RunDir $run -Cred $script:Cred -Stamp '20261118-120000' -Resuming $false } 6>$null)
        $first[0].Result | Should -Be 'failed'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'
        $st.importPut.status | Should -Be 200
        $st.importPut.backup | Should -Be $bkFile
        $second = @(. { Invoke-UagImportMode -Rows @(& $newRow) -RunDir $run -Cred $script:Cred -Stamp '20261118-120000' -Resuming $true } 6>$null)
        $second[0].Result | Should -Be 'ok'
        $second[0].Detail | Should -Match 'not sent again'
        @(Get-StubCalls | Where-Object { $_ -like 'PUT *' }).Count | Should -Be 1 -Because 'the second PUT would restart the services again'
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'imported'
    }
}

Describe '-Redact covers every secret key of the INI, its side files, and keeps the encoding' {
    It 'redacts the keys the old pattern left in clear, and the user information of a locator' {
        $ini = "[SnmpSettings]`r`ncommunityName=s3cretComm`r`nauthPassword=AuthPw1`r`nprivacyPassword=PrivPw1`r`n[OutboundProxySettings1]`r`npassword=ProxyPw`r`noutboundProxyPassword=ProxyPw2`r`n[SecurIDAuth]`r`naccessKey=Ak1`r`n[RADIUSAuth]`r`nsharedSecret_2=Rad2`r`n[General]`r`nsource=https://svc:Pa/ssw0rd@files.example.test/uag.ova`r`npasswordPolicyMinLen=8`r`nsshPasswordAccessEnabled=true`r`n"
        $out = Protect-UagIniText -Text $ini
        foreach ($k in 'communityName', 'authPassword', 'privacyPassword', 'password', 'outboundProxyPassword', 'accessKey', 'sharedSecret_2') { $out | Should -Match "(?m)^$k=\[REDACTED\]\r?$" }
        $out | Should -Not -Match 's3cretComm|AuthPw1|PrivPw1|ProxyPw|Ak1|Rad2|ssw0rd'
        $out | Should -Match '(?m)^source=https://\*\*\*@files\.example\.test/uag\.ova\r?$'
        $out | Should -Match '(?m)^passwordPolicyMinLen=8\r?$'
        $out | Should -Match '(?m)^sshPasswordAccessEnabled=true\r?$'
        $out.Contains("`r`n") | Should -BeTrue -Because 'the line ends stay as they are'
    }
    It 'keeps a missing BOM missing, keeps a BOM, and redacts a side file named for a secret key' {
        $dir = Join-Path $script:Work ("red-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir
        $stem = 'uag1.example.test-settings-20261118-120000'
        $iniNoBom = Join-Path $dir "$stem.ini"
        [IO.File]::WriteAllText($iniNoBom, "[General]`r`nname=UAG1`r`n[SnmpSettings]`r`ncommunityName=s3cretComm`r`n", [Text.UTF8Encoding]::new($false))
        $secretSide = Join-Path $dir "$stem-General-mqttClientCertKeyPem.pem"; [IO.File]::WriteAllText($secretSide, "SECRET-MATERIAL`n")
        $publicSide = Join-Path $dir "$stem-Horizon-proxyBlastPemCert.pem"; [IO.File]::WriteAllText($publicSide, "PUBLIC-CERT`n")
        $json = Join-Path $dir "$stem.json"; [IO.File]::WriteAllText($json, '{"systemSettings":{"uagName":"UAG1"},"snmpSettings":{"communityName":"s3cretComm"}}')
        $r = Protect-UagExportFiles -JsonPath $json -IniPath $iniNoBom
        $bytes = [IO.File]::ReadAllBytes($iniNoBom)
        $bytes[0] | Should -Not -Be 0xEF -Because 'the 2609 Admin UI export has no BOM; the redaction added one before 0.10.1'
        [IO.File]::ReadAllText($iniNoBom) | Should -Match '(?m)^communityName=\[REDACTED\]\r?$'
        [IO.File]::ReadAllText($secretSide) | Should -Not -Match 'SECRET-MATERIAL'
        [IO.File]::ReadAllText($publicSide) | Should -Match 'PUBLIC-CERT'
        @($r.SideFiles) | Should -Be @($secretSide)
        [IO.File]::ReadAllText($json) | Should -Not -Match 's3cretComm'
        [IO.File]::WriteAllText($iniNoBom, "[General]`r`npassword=x1y2z3`r`n", [Text.UTF8Encoding]::new($true))
        $null = Protect-UagExportFiles -JsonPath (Join-Path $dir 'none.json') -IniPath $iniNoBom
        $b2 = [IO.File]::ReadAllBytes($iniNoBom)
        @($b2[0], $b2[1], $b2[2]) | Should -Be @(0xEF, 0xBB, 0xBF) -Because 'a file with a BOM keeps it'
        ([Text.Encoding]::UTF8.GetString($b2, 3, $b2.Length - 3)) | Should -Not -Match 'x1y2z3'
    }
}

Describe 'the admin SAML guard looks both ways' {
    It 'a file turning admin SAML off on an appliance with it on is a change, marked Off' {
        $on = '{"systemSettings":{"uagName":"UAG2"},"edgeServiceSettingsList":{},"adminSAMLSettings":{"enable":true,"entityId":"https://idp.example.test"}}' | ConvertFrom-Json
        $off = '{"systemSettings":{"uagName":"UAG2"},"edgeServiceSettingsList":{},"adminSAMLSettings":{"enable":false}}' | ConvertFrom-Json
        $p = Get-UagAdminIdpMetadataPlan -FileSettings $off -LiveSettings $on
        $p.Off | Should -BeTrue
        $p.Reason | Should -Match "turns admin SAML off while the appliance has it on \(IdP 'https://idp\.example\.test'\)"
        (Get-UagAdminIdpMetadataPlan -FileSettings $off -LiveSettings $off).Reason | Should -BeNullOrEmpty
        (Get-UagAdminIdpMetadataPlan -FileSettings $on -LiveSettings $off).Off | Should -BeFalse
    }
}

Describe 'the settle poll stops at once on a refused re-login' {
    It 'one stats call, then the error, no further poll' {
        $script:StatsCalls = 0
        function Invoke-UagAuthRequest { param($Auth, $Method, $Uri, $Body, $Accept, $ExpectContentType, $TimeoutSec) $script:StatsCalls++; throw "login refused for 'admin' on https://a.example.test:9443: wrong password, or the local admin is disabled because admin SAML is on." }
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
        { . { Wait-UagSettled -Auth ([pscustomobject]@{ BaseUri = 'https://a.example.test:9443' }) -TimeoutMinutes 5 -Stable 2 -PollSeconds 1 -ExpectedServices 1 } 6>$null } | Should -Throw '*re-login during the settle poll was refused*'
        $script:StatsCalls | Should -Be 1
    }
}

Describe 'the read-back diff never shows a secret in clear' {
    It 'masks both sides of a secret key, keeps the mask and an empty value readable, and still counts the difference' {
        $sent = '{"systemSettings":{"uagName":"u1"},"edgeServiceSettingsList":{"edgeServiceSettingsList":[{"identifier":"TUNNEL_GATEWAY","apiServerPassword":"RealUemPassw0rd!"}]},"authMethodSettingsList":{"authMethodSettingsList":[{"name":"radius-auth","sharedSecret":"Rad1usSharedSecret"}]}}' | ConvertFrom-Json
        $stored = '{"systemSettings":{"uagName":"u1"},"edgeServiceSettingsList":{"edgeServiceSettingsList":[{"identifier":"TUNNEL_GATEWAY","apiServerPassword":"*****"}]},"authMethodSettingsList":{"authMethodSettingsList":[{"name":"radius-auth","sharedSecret":""}]}}' | ConvertFrom-Json
        $d = @(Compare-UagSettings -Sent $sent -Stored $stored)
        $d | Should -HaveCount 2
        ($d -join "`n") | Should -Not -Match 'RealUemPassw0rd|Rad1usSharedSecret'
        $d | Should -Contain 'edgeServiceSettingsList.edgeServiceSettingsList[0].apiServerPassword: [secret] -> *****'
        $d | Should -Contain 'authMethodSettingsList.authMethodSettingsList[0].sharedSecret: [secret] -> '
    }
}

Describe 'the user information of a locator holding / ? # or @ in its password' {
    It 'is detected, hidden whole and registered as a secret' {
        foreach ($u in 'https://svc:Pa/ssw0rd@files.example.test/uag.ova', 'https://svc:Pa#ssw0rd@files.example.test/uag.ova', 'https://svc:Pa?ssw0rd@files.example.test/uag.ova', 'https://svc:Pa@ssw0rd@files.example.test/uag.ova') {
            Test-UagUrlUserInfo -Text $u | Should -BeTrue -Because $u
            Hide-UagUrlUserInfo $u | Should -Be 'https://***@files.example.test/uag.ova'
        }
        Hide-UagUrlUserInfo 'source "https://u:p/q@h.example.test/x.ova" and admin@corp.example' | Should -Be 'source "https://***@h.example.test/x.ova" and admin@corp.example'
        Test-UagUrlUserInfo -Text 'https://files.example.test/uag.ova' | Should -BeFalse
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-UagUrlSecret 'https://svc:Pa/ssw0rd@files.example.test/uag.ova'
        Protect-Text 'pw=Pa/ssw0rd' | Should -Be 'pw=********'
    }
    It 'a password holding a quote or a blank is detected, registered and, as one value, hidden whole' {
        $sq = "https://svc:Pa'ssw0rd@files.example.test/uag.ova"
        $two = "https://svc:P@ss'w0rd@files.example.test/uag.ova"
        $blank = 'https://svc:Pa ssw0rd@files.example.test/uag.ova'
        $dq = 'https://svc:Pa"ssw0rd@files.example.test/uag.ova'
        foreach ($u in $sq, $two, $blank, $dq) {
            Test-UagUrlUserInfo -Text $u | Should -BeTrue -Because $u
            Hide-UagUrlUserInfo $u -Value | Should -Be 'https://***@files.example.test/uag.ova' -Because $u
        }
        # Inside a sentence a single quote no longer ends the locator.
        Hide-UagUrlUserInfo "the source $sq was read" | Should -Be 'the source https://***@files.example.test/uag.ova was read'
        Hide-UagUrlUserInfo "the source $two was read" | Should -Be 'the source https://***@files.example.test/uag.ova was read'
        # A quoted value keeps its quotes; a sentence keeps its words, also with -Value.
        Hide-UagUrlUserInfo '"https://svc:pw@files.example.test/uag.ova"' -Value | Should -Be '"https://***@files.example.test/uag.ova"'
        Hide-UagUrlUserInfo 'https://vc.example.test:443/api answered 401 for administrator@vsphere.local' | Should -Be 'https://vc.example.test:443/api answered 401 for administrator@vsphere.local'
        Hide-UagUrlUserInfo '/data/ova/euc-uag.ova' -Value | Should -Be '/data/ova/euc-uag.ova'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-UagUrlSecret $sq
        Register-UagUrlSecret $blank
        Protect-Text "a=Pa'ssw0rd b=Pa ssw0rd" | Should -Be 'a=******** b=********'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
}

Describe 'short secrets and secrets inside secrets' {
    It 'masks a 5-character password and the longest secret first' {
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-Secret 'Uem12'
        Register-Secret 'Root#Pass1'
        Register-Secret 'Root#Pass1-vcenter'
        Register-Secret 'ab'
        Protect-Text 'uem=Uem12 vc=Root#Pass1-vcenter root=Root#Pass1 tab' | Should -Be 'uem=******** vc=******** root=******** tab'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
    It 'masks two secrets whose ends overlap as one span, and each occurrence of a repeated one' {
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-Secret 'K3yOne-Shared'
        Register-Secret 'Shared-K3yTwo!'
        Protect-Text 'a=K3yOne-Shared-K3yTwo! b' | Should -Be 'a=******** b' -Because 'the head of the first secret stays hidden when its tail starts the second'
        Protect-Text 'x K3yOne-Shared y Shared-K3yTwo! z K3yOne-Shared' | Should -Be 'x ******** y ******** z ********'
        Protect-Text 'K3yOne-SharedShared-K3yTwo!' | Should -Be '****************' -Because 'two secrets side by side are two masks'
        Protect-Text 'nothing here' | Should -Be 'nothing here'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-Secret 'aaa'
        Protect-Text 'aaaa b aaa' | Should -Be '******** b ********'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
    It 'registers the password of a locator in both readings of an @' {
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-UagUrlSecret 'https://svc:Secret0101@files.example.test/a/file@2x.ova'
        $script:SecretValues | Should -Contain 'Secret0101' -Because 'the password itself, up to the @ in front of the host'
        Protect-Text 'pw Secret0101 alone' | Should -Be 'pw ******** alone'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-UagUrlSecret 'https://svc:P@s/s0101@files.example.test/uag.ova'
        $script:SecretValues | Should -Contain 'P@s/s0101' -Because 'the whole password when the @ sits inside it'
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-UagUrlSecret 'https://files.example.test/a/file@2x.ova'
        $script:SecretValues.Count | Should -Be 0
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
    It 'never registers the mask of the appliance (asterisks only) as a secret' {
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
        Register-Secret '*****'
        Register-Secret '***'
        $script:SecretValues.Count | Should -Be 0
        Protect-Text '"apiServerPassword": "*****"' | Should -Be '"apiServerPassword": "*****"'
        Register-Secret 'ab*c'
        $script:SecretValues.Count | Should -Be 1
        $script:SecretValues = [System.Collections.Generic.List[string]]::new()
    }
}

Describe 'paths the administrator types' {
    It 'Resolve-UagUserPath expands ~ and takes a relative path from the PowerShell location' {
        Resolve-UagUserPath -Path '~' | Should -Be ([IO.Path]::GetFullPath($HOME))
        Resolve-UagUserPath -Path '~/UAG-Automation' | Should -Be ([IO.Path]::GetFullPath((Join-Path $HOME 'UAG-Automation')))
        $here = Join-Path $script:Work ("loc-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $here
        Push-Location -LiteralPath $here
        try {
            [Environment]::CurrentDirectory | Should -Not -Be $here -Because 'the test needs the two folders apart'
            Resolve-UagUserPath -Path 'out/a[1]' | Should -Be (Join-Path $here 'out' 'a[1]')
        } finally { Pop-Location }
    }
    It 'Initialize-UagRun with a relative -OutputRoot creates the run under the PowerShell location, never a literal ~ folder' {
        $here = Join-Path $script:Work ("run-loc-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $here
        $wb = Join-Path $here 'w.csv'; [IO.File]::WriteAllText($wb, "Fqdn,Name,Enabled`na.example.test,UAG1,Y`n")
        Push-Location -LiteralPath $here
        try {
            $run = . { Initialize-UagRun -OutputRoot 'out' -Mode 'Export' -WorkbookPath $wb -Rows @() } 6>$null
            $run | Should -BeLike (Join-Path $here 'out' 'runs' '*')
            Test-Path -LiteralPath (Join-Path $run 'manifest.json') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $here '~') | Should -BeFalse
        } finally { Pop-Location }
    }
    It 'Resolve-LogPath creates the folder where the log is written, and Write-Utf8File writes a relative path there' {
        $here = Join-Path $script:Work ("log-loc-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $here
        Push-Location -LiteralPath $here
        try {
            $p = Resolve-LogPath -Value 'logs/audit.log' -DefaultName 'x.log'
            $p | Should -Be (Join-Path $here 'logs' 'audit.log')
            Test-Path -LiteralPath (Join-Path $here 'logs') -PathType Container | Should -BeTrue
            Write-Utf8File -Path 'logs/note.txt' -Text 'ok'
            Read-Utf8File -Path 'logs/note.txt' | Should -Be 'ok'
            Test-Path -LiteralPath (Join-Path $here 'logs' 'note.txt') | Should -BeTrue
        } finally { Pop-Location }
    }
}

Describe 'no prompt under pwsh -NonInteractive, no colors under TERM=dumb' {
    It 'Test-UiNonInteractiveHost reads the switches of pwsh only' {
        Test-UiNonInteractiveHost -CommandLine @('pwsh', '-NoProfile', '-NonInteractive', '-File', 'x.ps1') | Should -BeTrue
        Test-UiNonInteractiveHost -CommandLine @('pwsh', '-noni', '-c', 'x') | Should -BeTrue
        Test-UiNonInteractiveHost -CommandLine @('pwsh', '-ExecutionPolicy', 'Bypass', '-nonint', '-File', 'x.ps1') | Should -BeTrue
        Test-UiNonInteractiveHost -CommandLine @('pwsh', '-NoProfile', '-File', 'x.ps1', '-NonInteractive') | Should -BeFalse -Because 'an argument after -File belongs to the script'
        Test-UiNonInteractiveHost -CommandLine @('pwsh', './UAG-Automated-Deploy.ps1', '-NoIni') | Should -BeFalse -Because "the script's -NoIni is not pwsh's -noni"
        Test-UiNonInteractiveHost -CommandLine @('pwsh', '-NoProfile') | Should -BeFalse
    }
    It 'on a real terminal (a pty through script(1)) -NonInteractive turns the questions off and TERM=dumb the colors' -Skip:(-not $IsLinux -or -not (Get-Command script -ErrorAction SilentlyContinue)) {
        $t = $null; $e = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$t, [ref]$e)
        $txt = ($ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -in 'Test-UiNonInteractiveHost', 'Test-UiInteractive', 'Initialize-UiStyle' }, $false) | ForEach-Object { $_.Extent.Text }) -join "`n"
        $probe = Join-Path $script:Work 'pty-probe.ps1'
        [IO.File]::WriteAllText($probe, $txt + "`nWrite-Output ('INTERACTIVE=' + (Test-UiInteractive)); Initialize-UiStyle; Write-Output ('COLOR=' + [bool]`$script:ui.Reset)`n")
        $saved = @{ OMNISSA_UI_COLOR = $env:OMNISSA_UI_COLOR; TERM = $env:TERM }
        try {
            Remove-Item env:OMNISSA_UI_COLOR -ErrorAction SilentlyContinue
            $env:TERM = 'xterm'
            $plain = (& script -qec "pwsh -NoProfile -File '$probe'" /dev/null) -join "`n"
            $noni = (& script -qec "pwsh -NoProfile -NonInteractive -File '$probe'" /dev/null) -join "`n"
            $env:TERM = 'dumb'
            $dumb = (& script -qec "pwsh -NoProfile -File '$probe'" /dev/null) -join "`n"
        } finally {
            if ($null -ne $saved.OMNISSA_UI_COLOR) { $env:OMNISSA_UI_COLOR = $saved.OMNISSA_UI_COLOR }
            if ($null -ne $saved.TERM) { $env:TERM = $saved.TERM } else { Remove-Item env:TERM -ErrorAction SilentlyContinue }
        }
        $plain | Should -Match 'INTERACTIVE=True'
        $plain | Should -Match 'COLOR=True'
        $noni | Should -Match 'INTERACTIVE=False'
        $dumb | Should -Match 'COLOR=False'
    }
}

Describe 'workbooks with brackets in the path, and CSV files of other languages' {
    It 'reads an .xlsx and a .csv whose path holds brackets' {
        $dir = Join-Path $script:Work ("wb[1]-" + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $dir
        $xlsx = Join-Path $dir 'uags[prod].xlsx'
        # The template sits under package/ in the repository and at the root of a built package.
        $template = @((Join-Path $script:RepoRoot 'package' 'uags-template.xlsx'), (Join-Path $script:RepoRoot 'uags-template.xlsx')) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
        $template | Should -Not -BeNullOrEmpty
        Copy-Item -LiteralPath $template -Destination $xlsx
        $expected = @(. { Import-UagWorkbook -Path $template } 3>$null).Count
        @(. { Import-UagWorkbook -Path $xlsx } 3>$null).Count | Should -Be $expected
        $expected | Should -BeGreaterThan 0
        @(. { Test-UagWorkbookColumns -Path $xlsx } 3>$null) | Should -BeNullOrEmpty
        $csv = Join-Path $dir 'uags[prod].csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1.x,uag1,prod,9443,a.ini,Y`n")
        @(Import-UagWorkbook -Path $csv).Count | Should -Be 1
    }
    It 'reads a semicolon CSV and a tab CSV with the columns apart' {
        $semi = Join-Path $script:Work 'semi.csv'
        [IO.File]::WriteAllText($semi, "Fqdn;Name;Environment;Port;IniFile;Enabled`nuag1.x;uag1;prod;9443;a.ini;Y`n")
        $r = @(Import-UagWorkbook -Path $semi)
        $r.Count | Should -Be 1
        $r[0].Fqdn | Should -Be 'uag1.x'; $r[0].Enabled | Should -Be 'Y'; $r[0].HasEnabled | Should -BeTrue
        @(Test-UagWorkbookColumns -Path $semi) | Should -BeNullOrEmpty
        $tab = Join-Path $script:Work 'tab.csv'
        [IO.File]::WriteAllText($tab, "Fqdn`tName`tEnabled`nuag2.x`tuag2`tY`n")
        (@(Import-UagWorkbook -Path $tab))[0].Name | Should -Be 'uag2'
    }
}

Describe 'a run folder on a network share keeps its permissions' {
    It 'returns the note and changes nothing for a UNC path' {
        Protect-RunFolder -Path '\\fileserver\share\runs\20261118-120000-export' | Should -Match 'network share \(a UNC path or a mapped drive\) and is not restricted'
    }
    It 'tells a share from a local path on each system' {
        Test-UagSharePath -Path '\\fileserver\share\runs' -OnWindows $true | Should -BeTrue
        Test-UagSharePath -Path '//fileserver/share/runs' -OnWindows $true | Should -BeTrue
        Test-UagSharePath -Path '\\?\C:\runs\x' -OnWindows $true | Should -BeFalse -Because 'the long form of a local path is no share'
        Test-UagSharePath -Path '\\.\C:\runs\x' -OnWindows $true | Should -BeFalse
        Test-UagSharePath -Path 'runs\x' -OnWindows $true | Should -BeFalse
        Test-UagSharePath -Path '//srv/runs/x' -OnWindows $false | Should -BeFalse -Because 'on macOS and Linux a path starting // is local'
        Test-UagSharePath -Path '/home/admin/runs' -OnWindows $false | Should -BeFalse
        Test-UagSharePath -Path '\\fileserver\share\runs' -OnWindows $false | Should -BeTrue
    }
    It 'takes a drive letter mapped to a share as a share' -Skip:(-not $IsWindows) {
        $net = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq [IO.DriveType]::Network } | Select-Object -First 1)
        if ($net.Count -eq 0) { Set-ItResult -Skipped -Because 'no mapped network drive on this machine'; return }
        Test-UagSharePath -Path (Join-Path $net[0].Name 'runs') | Should -BeTrue
        Test-UagSharePath -Path (Join-Path $env:SystemDrive 'runs') | Should -BeFalse
    }
}

Describe 'an -Only entry naming no row' {
    It 'is named in a warning and returned' {
        $rows = @([pscustomobject]@{ Line = 2; Fqdn = 'a.x'; Name = 'UAG1'; Environment = 'P'; Port = ''; IniFile = 'a.ini'; Enabled = 'Y'; HasEnabled = $true })
        $s = Select-UagRows -Rows $rows -Only @('UAG1', 'UAG9') -Quiet
        @($s.UnmatchedOnly) | Should -Be @('UAG9')
        @($s.Selected).Count | Should -Be 1
        $out = . { $null = Select-UagRows -Rows $rows -Only @('uag1', 'nope') } 6>&1 | ForEach-Object { "$_" }
        ($out -join ' ') | Should -Match "-Only 'nope' names no row of the workbook"
        ($out -join ' ') | Should -Not -Match "-Only 'uag1'"
    }
}
