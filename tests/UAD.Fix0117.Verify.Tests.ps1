# UAG-Automated-Deploy.ps1 0.11.7, -Mode Verify. Check 1 keeps the lookup of 0.11.6: one
# VM of the name decides, moved or not. Among several, the folder the INI of
# the row names (else the top of the datacenter its target names) chooses
# one, or check 1 fails as ambiguous. The folders are walked in the main
# process before the fleet loop (Get-UagVerifyVmScopes) and reach the workers
# as data. Nothing reaches a network: the request guard Invoke-UagRequest is
# replaced by a stub answering from a rule file, in this process and, through
# a copy of the assembled script, in the parallel runspaces of the fleet loop,
# as tests/UAD.Fix0101.Core.Tests.ps1 does. Every password here is made up.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:VcSkipCert = $true
    $script:UagSamlSessions = @{}
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0117v-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force

    # The stub of the request guard (tests/UAD.Fix0101.Core.Tests.ps1): the first rule whose method and
    # URI pattern match answers; a status of 300 or more is thrown as the real guard throws it; no rule is
    # an HTTP 404. Every call leaves one file in the log folder (parallel runspaces share no file handle).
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
    $tokens = $null; $errors = $null
    $text = [IO.File]::ReadAllText($script:Script)
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Invoke-UagRequest' }, $false)
    $script:StubCopy = Join-Path $script:Work 'UAG-Automated-Deploy.ps1'
    [IO.File]::WriteAllText($script:StubCopy, $text.Substring(0, $fn.Extent.StartOffset) + $script:StubText + $text.Substring($fn.Extent.EndOffset), [Text.UTF8Encoding]::new($false))
    $script:ScriptPath = $script:StubCopy
    . ([scriptblock]::Create($script:StubText))
    function Set-StubRules {
        param([object[]]$Rules)
        $env:UAG_FIX_RULES = Join-Path $script:Work 'rules.json'
        $env:UAG_FIX_LOGDIR = Join-Path $script:Work 'calls'
        if (Test-Path -LiteralPath $env:UAG_FIX_LOGDIR) { Remove-Item -LiteralPath $env:UAG_FIX_LOGDIR -Recurse -Force }
        $null = New-Item -ItemType Directory -Path $env:UAG_FIX_LOGDIR -Force
        [IO.File]::WriteAllText($env:UAG_FIX_RULES, (ConvertTo-Json -InputObject @($Rules) -Depth 5))
    }
    function Get-StubCalls { return @(Get-ChildItem -LiteralPath $env:UAG_FIX_LOGDIR -File | Sort-Object Name | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) }
    function New-Rule { param([string]$Match, [string]$Method = '', [int]$Status = 200, [string]$Ct = 'application/json', [string]$Body = '', [string]$File = '')
        return [ordered]@{ match = $Match; method = $Method; status = $Status; ct = $Ct; body = $Body; file = $File } }

    # Two appliances (a and b): the aggregate with an ip0, the stats of 26.09.
    $agg = (Get-FixtureText 'json/settings-uag1.json') | ConvertFrom-Json -Depth 100
    $agg.generalSettings | Add-Member -NotePropertyName ip0 -NotePropertyValue '192.0.2.11' -Force
    $script:AggA = Join-Path $script:Work 'agg-a.json'; [IO.File]::WriteAllText($script:AggA, ($agg | ConvertTo-Json -Depth 100))
    $agg.generalSettings.ip0 = '192.0.2.12'
    $script:AggB = Join-Path $script:Work 'agg-b.json'; [IO.File]::WriteAllText($script:AggB, ($agg | ConvertTo-Json -Depth 100))
    $script:Stats = Get-FixturePath 'xml/stats-running.xml'
    $script:ApplianceRules = @(
        (New-Rule -Match '/rest/v1/jwt/login$' -Method POST -Body '{"accessToken":"stub-jwt-0117v"}'),
        (New-Rule -Match '/rest/v1/jwt/invalidate$' -Method DELETE -Ct ''),
        (New-Rule -Match '^https://a\.example\.test:9443/rest/v1/config/settings$' -Method GET -File $script:AggA),
        (New-Rule -Match '^https://b\.example\.test:9443/rest/v1/config/settings$' -Method GET -File $script:AggB),
        (New-Rule -Match '^https://[ab]\.example\.test:9443/rest/v1/monitor/stats$' -Ct 'application/xml' -File $script:Stats),
        (New-Rule -Match '/rest/v1/config/system$' -Method GET -Body '{"quiesceMode":false,"uagName":"UAG1"}'),
        (New-Rule -Match 'favicon\.ico$' -Ct 'image/x-icon')
    )
    $script:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Adm1nStub0117!' -AsPlainText -Force))
    $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcStub0117!' -AsPlainText -Force))

    # The vCenter: datacenter DC1 (group-v3 at its top) holding Prod (group-v11) > UAG (group-v21) and Lab
    # (group-v10); the VMs named X: vm-21 in Prod/UAG and vm-10 in Lab ('folders=' read as "directly in").
    $script:VcRe = '^https://vcenter\.example\.test:443/api'
    $script:VcBase = @(
        (New-Rule -Match "$($script:VcRe)/session$" -Method POST -Body '"vc-0117v-session"'),
        (New-Rule -Match "$($script:VcRe)/session$" -Method DELETE -Ct ''),
        (New-Rule -Match "$($script:VcRe)/vcenter/datacenter$" -Method GET -Body '[{"datacenter":"datacenter-1","name":"DC1"}]'),
        (New-Rule -Match "$($script:VcRe)/vcenter/datacenter/datacenter-1$" -Method GET -Body '{"name":"DC1","host_folder":"group-h4","vm_folder":"group-v3"}'),
        (New-Rule -Match "$($script:VcRe)/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v3$" -Method GET -Body '[{"folder":"group-v11","name":"Prod","type":"VIRTUAL_MACHINE"},{"folder":"group-v10","name":"Lab","type":"VIRTUAL_MACHINE"}]'),
        (New-Rule -Match "$($script:VcRe)/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=group-v11$" -Method GET -Body '[{"folder":"group-v21","name":"UAG","type":"VIRTUAL_MACHINE"}]'),
        (New-Rule -Match "$($script:VcRe)/vcenter/folder\?type=VIRTUAL_MACHINE&parent_folders=[^&]+$" -Method GET -Body '[]')
    )
    $script:Vm21 = '{"name":"X","vm":"vm-21","power_state":"POWERED_ON"}'
    $script:Vm10 = '{"name":"X","vm":"vm-10","power_state":"POWERED_ON"}'
    function Get-VcRules([string[]]$Whole, [hashtable]$InFolder = @{}) {
        $r = @($script:VcBase)
        foreach ($f in $InFolder.Keys) { $r += (New-Rule -Match "$($script:VcRe)/vcenter/vm\?names=X&folders=$f$" -Method GET -Body ('[' + ($InFolder[$f] -join ',') + ']')) }
        $r += (New-Rule -Match "$($script:VcRe)/vcenter/vm\?names=X&folders=[^&]+$" -Method GET -Body '[]')
        $r += (New-Rule -Match "$($script:VcRe)/vcenter/vm\?names=X$" -Method GET -Body ('[' + ($Whole -join ',') + ']'))
        return @($r)
    }
    $fixture = [IO.File]::ReadAllText((Get-FixturePath 'ini/good-twonic.ini'))
    function Write-VIni([string]$Leaf, [string]$Folder) {
        # 0.11.20: a checkout with CRLF line ends (Windows) keeps them in the fixture.
        $t = $fixture -replace '(?m)^name=UAG1(?=\r?$)', 'name=X'
        $t = $t -replace '(?m)^source=.*\r?\n', ''
        if ($Folder) { $t = $t -replace '(?m)^(target=.*)$', "`$1`nfolder=$Folder" }
        $p = Join-Path $script:Work $Leaf
        [IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))
        return $p
    }
    $script:IniUag = Write-VIni 'v-uag.ini' 'Prod/UAG'
    $script:IniLab = Write-VIni 'v-lab.ini' 'Lab'
    $script:IniGone = Write-VIni 'v-gone.ini' 'Prod/Gone'
    function New-Run {
        $run = Join-Path $script:Work ("run-" + [guid]::NewGuid().ToString('n'))
        foreach ($d in 'state', 'verify') { $null = New-Item -ItemType Directory -Path (Join-Path $run $d) -Force }
        return $run
    }
    function New-VRow([string]$Name, [string]$Fqdn, [string]$Ini) { return [pscustomobject]@{ Name = $Name; Fqdn = $Fqdn; Environment = 'Prod'; Port = 9443; AuthMode = ''; IniPath = $Ini } }
    function Get-C1([string]$Run, [string]$Name) { return ((Get-Content -LiteralPath (Join-Path $Run 'verify' $Name 'checks.json') -Raw | ConvertFrom-Json).checks | Where-Object Number -eq 1) }
}

AfterAll {
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item env:UAG_FIX_RULES, env:UAG_FIX_LOGDIR -ErrorAction SilentlyContinue
}

Describe 'The workers of Verify' {
    It 'define the functions check 1 calls to tell the VM apart, and none of them walks a folder' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $m = [regex]::Match($text, "(?s)\`$fns = @\('Initialize-UiStyle', 'Get-WrappedLines'.*?'Invoke-UagVerifyRow'.*?\+ \`$script:UagLiftedFunctionNames")
        $m.Success | Should -BeTrue
        foreach ($n in 'Find-UagDeployedVm', 'Find-UagVCenterVmInFolder', 'Get-UagVCenterVmById', 'Invoke-UagVcGet', 'Get-UagVcUri', 'Get-UagVcFlavor', 'Get-UagNameScopeText') {
            $m.Value | Should -Match "'$n'"
        }
        foreach ($n in 'Get-UagPlanNameScope', 'Resolve-UagVcVmFolderPath', 'Get-UagVcFolderAnswer') { $m.Value | Should -Not -Match "'$n'" -Because 'the folders are walked in the main process' }
    }
}

Describe 'A parallel Verify of two rows of one VM name in two folders' {
    It 'each row passes with its own VM id; the folders are walked before the first name query, the datacenter list once' {
        Set-StubRules -Rules (@(Get-VcRules -Whole @($script:Vm21, $script:Vm10) -InFolder @{ 'group-v21' = @($script:Vm21); 'group-v10' = @($script:Vm10) }) + $script:ApplianceRules)
        $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $script:VcCred
        $run = New-Run
        $rows = @((New-VRow 'UAGA' 'a.example.test' $script:IniUag), (New-VRow 'UAGB' 'b.example.test' $script:IniLab))
        $null = . { Invoke-UagVerifyMode -Rows $rows -RunDir $run -Cred $script:Cred -ThrottleLimit 2 -Resuming $false } 6>$null
        (Get-C1 $run 'UAGA').Detail | Should -Be "VM 'X' (vm-21, the one of them in the folder 'Prod/UAG' of datacenter 'DC1') is POWERED_ON in vCenter vcenter.example.test"
        (Get-C1 $run 'UAGB').Detail | Should -Be "VM 'X' (vm-10, the one of them in the folder 'Lab' of datacenter 'DC1') is POWERED_ON in vCenter vcenter.example.test"
        foreach ($n in 'UAGA', 'UAGB') { (Get-C1 $run $n).Result | Should -Be 'ok' }
        $calls = @(Get-StubCalls)
        $walk = @(for ($i = 0; $i -lt $calls.Count; $i++) { if ($calls[$i] -match '/api/vcenter/(datacenter|folder)') { $i } })
        $names = @(for ($i = 0; $i -lt $calls.Count; $i++) { if ($calls[$i] -match '/api/vcenter/vm\?names=') { $i } })
        $walk.Count | Should -BeGreaterThan 0; $names.Count | Should -BeGreaterThan 0
        ($walk | Measure-Object -Maximum).Maximum | Should -BeLessThan ($names | Measure-Object -Minimum).Minimum -Because 'the workers get the folders as data'
        @($calls | Where-Object { $_ -match '/api/vcenter/datacenter$' }).Count | Should -Be 1 -Because 'one cache per vCenter'
        @($calls | Where-Object { $_ -match '^POST .*/api/session$' }).Count | Should -Be 1
    }
}

Describe 'Check 1 of Verify with one VM of the name, and in doubt' {
    BeforeEach { $Browser = ''; $SkipCertificateCheck = $false; $VerifyPollSeconds = 1; $ServiceWaitMinutes = 0; $ExpectRelease = ''; $NoVCenterCheck = $false; $VCenterCredential = $script:VcCred }
    It 'one VM of the name outside the folder its INI names: ok with the text of 0.11.6, and no folder filter asked' {
        Set-StubRules -Rules (@(Get-VcRules -Whole @($script:Vm10) -InFolder @{ 'group-v10' = @($script:Vm10) }) + $script:ApplianceRules)
        $run = New-Run
        $null = . { Invoke-UagVerifyMode -Rows @(New-VRow 'UAGA' 'a.example.test' $script:IniUag) -RunDir $run -Cred $script:Cred -ThrottleLimit 1 -Resuming $false } 6>$null
        $c1 = Get-C1 $run 'UAGA'
        $c1.Result | Should -Be 'ok'
        $c1.Detail | Should -Be "VM 'X' (vm-10) is POWERED_ON in vCenter vcenter.example.test"
        @(Get-StubCalls | Where-Object { $_ -match 'names=X&folders=' }) | Should -BeNullOrEmpty
    }
    It 'two VMs and a folder which is not in vCenter: ambiguous, the ids and their states, never advice to rename' {
        Set-StubRules -Rules (@(Get-VcRules -Whole @($script:Vm21, $script:Vm10)) + $script:ApplianceRules)
        $run = New-Run
        $null = . { Invoke-UagVerifyMode -Rows @(New-VRow 'UAGA' 'a.example.test' $script:IniGone) -RunDir $run -Cred $script:Cred -ThrottleLimit 1 -Resuming $false } 6>$null
        $c1 = Get-C1 $run 'UAGA'
        $c1.Result | Should -Be 'failed'
        $c1.Detail | Should -Be "ambiguous: 2 VMs are named 'X' in vCenter vcenter.example.test (vm-21 POWERED_ON, vm-10 POWERED_ON); the folder the VM goes to is not known, so it does not tell them apart. Where each sits is for vCenter to show (vcenter.json lists them)"
        $c1.Detail | Should -Not -Match 'rename'
    }
    It '-InService runs the same check 1' {
        Set-StubRules -Rules (@(Get-VcRules -Whole @($script:Vm21, $script:Vm10) -InFolder @{ 'group-v21' = @($script:Vm21); 'group-v10' = @($script:Vm10) }) + $script:ApplianceRules)
        $InService = $true
        $run = New-Run
        $null = . { Invoke-UagVerifyMode -Rows @(New-VRow 'UAGA' 'a.example.test' $script:IniUag) -RunDir $run -Cred $script:Cred -ThrottleLimit 1 -Resuming $false } 6>$null
        (Get-C1 $run 'UAGA').Detail | Should -Be "VM 'X' (vm-21, the one of them in the folder 'Prod/UAG' of datacenter 'DC1') is POWERED_ON in vCenter vcenter.example.test"
    }
}
