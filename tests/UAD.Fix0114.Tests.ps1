# UAG-Automated-Deploy.ps1 0.11.4: three console texts. 1. The plan of a
# resume with no deployment left said how its children run ('Children: up to 4
# at a time in separate windows'). 2. The lines of the un-quiesce printed
# after the live lines of the settle wait, so 'quiesceMode set to false' read
# below 'Settled after 62s'. 3. The intent line named an edge service once per
# instance ('WEB_REVERSE_PROXY' three times).
# Nothing here changes what a run does: the tests pin the order of the lines,
# the form of the list and the heading of a block. The plan of a resume (main)
# is pinned in the end-to-end tests (UAD.EndToEnd.Tests.ps1, the resume with
# -IntoService; UAD.Fix0103.Cycle.Tests.ps1, the resume with every replacement
# deployed). The quiesce reader and writer, the settle wait and the health
# probe are stubs; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0114-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath

    # ---- The two appliances of the cut-over: a quiesce flag per base URI, one event list ----
    $script:Events = [System.Collections.Generic.List[string]]::new()
    $script:Q = @{}
    $script:WriteFails = $false; $script:SettleFails = $false; $script:HealthOf = @{}
    $script:NewBase = 'https://new.example.test:9443'; $script:OldBase = 'https://old.example.test:9443'
    $script:NewHealth = 'https://192.0.2.30/favicon.ico'; $script:OldHealth = 'https://192.0.2.50/favicon.ico'
    $script:NewAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:NewBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    $script:OldAuth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
    function Side { if ($script:UagLiftedAuth.BaseUri -eq $script:NewBase) { 'new' } else { 'old' } }
    function Get-UagQuiesceMode { param([string]$Token) return $script:Q[$script:UagLiftedAuth.BaseUri] }
    function Set-UagQuiesceMode {
        param([string]$Token, [bool]$Enable)
        $script:Events.Add("WRITE $(Side) $($Enable.ToString().ToLower())")
        if ($script:WriteFails) { throw 'STUB: the write was refused' }
        $script:Q[$script:UagLiftedAuth.BaseUri] = $Enable
    }
    # The settle wait prints its own lines while it waits (the lifted function writes them to the host):
    # the stand-in records when it ran, which is what the order of the console depends on.
    function Wait-UagQuiesceSettle {
        param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds)
        $script:Events.Add("SETTLE $(Side)")
        if ($script:SettleFails) { throw 'STUB: the stats did not answer' }
        return [pscustomobject]@{ overAllStatus = [pscustomobject]@{ status = $(if ($Enable) { 'QUIESCE' } else { 'RUNNING' }) } }
    }
    function Test-UagHealthUrl {
        param([string]$Uri, [switch]$SkipCertificateCheck)
        $side = if ($Uri -eq $script:NewHealth) { 'new' } else { 'old' }
        $script:Events.Add("HEALTH $side")
        $v = if ($script:HealthOf.ContainsKey($Uri)) { [int]$script:HealthOf[$Uri] } elseif ($script:Q[$(if ($side -eq 'new') { $script:NewBase } else { $script:OldBase })]) { 503 } else { 200 }
        return [pscustomobject]@{ Status = $v; Detail = "HTTP $v" }
    }
    function Reset-Cutover([bool]$NewQuiesced = $true, [bool]$OldQuiesced = $false) {
        $script:Events.Clear(); $script:WriteFails = $false; $script:SettleFails = $false; $script:HealthOf = @{}
        $script:Q = @{ $script:NewBase = $NewQuiesced; $script:OldBase = $OldQuiesced }
    }
    # The caller of the cut-over: each line it is handed goes into the same list as the events.
    $script:OnLine = { param($l) $script:Events.Add("LINE $l") }
    function IndexOf([string]$Like) { for ($i = 0; $i -lt $script:Events.Count; $i++) { if ($script:Events[$i] -like $Like) { return $i } }; return -1 }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Invoke-UagCutover hands each line over when it is made' {
    It 'an un-quiesce alone: the write is said before the settle wait starts, the status after it, the health answer last' {
        Reset-Cutover -NewQuiesced $true
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 30 -OnLine $script:OnLine
        $r.Ok | Should -BeTrue
        @($script:Events) | Should -Be @(
            'WRITE new false',
            'LINE new appliance: quiesceMode set to false',
            'SETTLE new',
            'LINE new appliance: overall status RUNNING',
            'HEALTH new',
            "LINE new appliance: $($script:NewHealth) answered 200 after 0 s (in service)")
    }
    It 'the lines handed over are the lines returned, in the same order: the evidence file and the console agree' {
        Reset-Cutover -NewQuiesced $true
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 30 -OnLine $script:OnLine
        $r.Ok | Should -BeTrue
        $said = @($script:Events | Where-Object { $_ -like 'LINE *' } | ForEach-Object { $_.Substring(5) })
        $said | Should -Be @($r.Lines)
        $said.Count | Should -Be 6
    }
    It 'the cut-over of a cycle: the write on the old appliance is said before its settle wait too' {
        Reset-Cutover -NewQuiesced $true -OldQuiesced $false
        $null = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 30 -OnLine $script:OnLine
        (IndexOf 'LINE new appliance: quiesceMode set to false') | Should -BeLessThan (IndexOf 'SETTLE new')
        (IndexOf 'SETTLE new') | Should -BeLessThan (IndexOf 'LINE new appliance: overall status RUNNING')
        (IndexOf 'WRITE old true') | Should -BeLessThan (IndexOf 'LINE old appliance: quiesceMode set to true')
        (IndexOf 'LINE old appliance: quiesceMode set to true') | Should -BeLessThan (IndexOf 'SETTLE old')
        (IndexOf 'SETTLE old') | Should -BeLessThan (IndexOf 'LINE old appliance: overall status QUIESCE')
        (IndexOf 'LINE old appliance: overall status QUIESCE') | Should -BeLessThan (IndexOf "LINE old appliance: $($script:OldHealth) answered 503 *")
    }
    It 'nothing to change: one line, no write, no settle wait' {
        Reset-Cutover -NewQuiesced $false
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 30 -OnLine $script:OnLine
        $r.Ok | Should -BeTrue
        @($script:Events) | Should -Be @('LINE new appliance: quiesceMode already false', 'HEALTH new', "LINE new appliance: $($script:NewHealth) answered 200 after 0 s (in service)")
    }
    It 'a settle wait which fails: the write was said before it, so the console shows what was changed' {
        Reset-Cutover -NewQuiesced $true
        $script:SettleFails = $true
        { Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 30 -OnLine $script:OnLine } | Should -Throw '*the stats did not answer*'
        @($script:Events) | Should -Be @('WRITE new false', 'LINE new appliance: quiesceMode set to false', 'SETTLE new')
        $script:UagLiftedAuth | Should -BeNullOrEmpty -Because 'the lifted auth slot is cleared after a failure too'
    }
    It 'a write which is refused: no line claims the write' {
        Reset-Cutover -NewQuiesced $true
        $script:WriteFails = $true
        { Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 30 -OnLine $script:OnLine } | Should -Throw '*the write was refused*'
        @($script:Events | Where-Object { $_ -like 'LINE *' }).Count | Should -Be 0
    }
    It 'a health URL which never answers 200: its line is handed over and returned, and the old appliance is not touched' {
        Reset-Cutover -NewQuiesced $true
        $script:HealthOf[$script:NewHealth] = 503
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $script:OldAuth -OldHealthUri $script:OldHealth -TimeoutSeconds 0 -OnLine $script:OnLine
        $r.Ok | Should -BeFalse
        $script:Events[-1] | Should -Be "LINE new appliance: $($script:NewHealth) answered HTTP 503 after 0 s, 200 required; the old appliance stays active"
        @($r.Lines)[-1] | Should -Be "new appliance: $($script:NewHealth) answered HTTP 503 after 0 s, 200 required; the old appliance stays active"
        @($script:Events | Where-Object { $_ -match '^(WRITE|SETTLE|HEALTH) old' }).Count | Should -Be 0
    }
    It 'without -OnLine the function works as before: the lines come back, nothing else is called' {
        Reset-Cutover -NewQuiesced $true
        $r = Invoke-UagCutover -NewAuth $script:NewAuth -NewHealthUri $script:NewHealth -OldAuth $null -TimeoutSeconds 30
        $r.Ok | Should -BeTrue
        @($r.Lines) | Should -Be @('new appliance: quiesceMode set to false', 'new appliance: overall status RUNNING', "new appliance: $($script:NewHealth) answered 200 after 0 s (in service)")
        @($script:Events | Where-Object { $_ -like 'LINE *' }).Count | Should -Be 0
    }
    It 'every caller of the cut-over prints through -OnLine and none prints the returned lines a second time' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        @([regex]::Matches($text, '(?m)^\s*\$co = Invoke-UagCutover ')).Count | Should -Be 3 -Because 'the in-place finish, the cut-over of a cycle and the way into service of a Deploy'
        @([regex]::Matches($text, '(?m)^\s*\$co = Invoke-UagCutover [^\n]*`\r?\n\s*-OnLine \{')).Count | Should -Be 3
        $text | Should -Not -Match 'foreach \(\$l in @?\(?\$co\.Lines\)?\) \{ Write-Ui' -Because 'a caller which gives -OnLine does not print Lines again'
    }
}

Describe 'The intent line names an edge service once' {
    BeforeAll {
        $script:Live = [pscustomobject]@{
            generalSettings = [pscustomobject]@{ ip0 = '192.0.2.37'; ip1 = '198.51.100.37' }
            systemSettings  = [pscustomobject]@{ uagName = 'uag7'; healthCheckUrl = '/favicon.ico' }
            edgeServiceSettingsList = [pscustomobject]@{ edgeServiceSettingsList = @(
                [pscustomobject]@{ identifier = 'VIEW'; enabled = $true },
                [pscustomobject]@{ identifier = 'WEB_REVERSE_PROXY'; enabled = $true },
                [pscustomobject]@{ identifier = 'WEB_REVERSE_PROXY'; enabled = $true },
                [pscustomobject]@{ identifier = 'WEB_REVERSE_PROXY'; enabled = $false },
                [pscustomobject]@{ identifier = 'WEB_REVERSE_PROXY'; enabled = $true },
                [pscustomobject]@{ identifier = 'TUNNEL_GATEWAY'; enabled = $true }) }
        }
        # An INI with Horizon, three reverse proxy instances and the Tunnel.
        $ini = [System.Text.StringBuilder]::new()
        $null = $ini.Append("[General]`nname=UAG7`nsource=euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova`ndeploymentOption=twonic`nip0=192.0.2.37`nip1=198.51.100.37`nquiesceMode=true`n")
        $null = $ini.Append("[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        foreach ($n in 1..3) { $null = $ini.Append("[WebReverseProxy$n]`ninstanceId=rp$n`nproxyDestinationUrl=https://app$n.example.test`nproxyPattern=/app$n(.*)`n") }
        $null = $ini.Append("[AirwatchTunnelGateway]`napiServerUsername=svc`napiServerUrl=https://uem.example.test`norganizationGroupCode=og`nairwatchServerHostname=tunnel.example.test`n")
        $script:Three = Join-Path $script:Work 'three.ini'
        [IO.File]::WriteAllText($script:Three, $ini.ToString())
        $script:One = Join-Path $script:Work 'one.ini'
        [IO.File]::WriteAllText($script:One, "[General]`nname=UAG8`nsource=euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova`nip0=192.0.2.38`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        $script:None = Join-Path $script:Work 'none.ini'
        [IO.File]::WriteAllText($script:None, "[General]`nname=UAG9`nsource=euc-unified-access-gateway-26.09.1.0-40481840070_OVF10.ova`nip0=192.0.2.39`n")
    }
    It 'an INI with three reverse proxy instances: the line says WEB_REVERSE_PROXY once, with its count' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Three
        $e.Line | Should -Match '^intent from three\.ini: services VIEW, WEB_REVERSE_PROXY \(3\), TUNNEL_GATEWAY; release 26\.09\.1; quiesceMode true; '
        @([regex]::Matches($e.Line, 'WEB_REVERSE_PROXY')).Count | Should -Be 1
    }
    It 'the list check 4 works on is unchanged: one entry per instance' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Three
        @($e.Expected.Services).Count | Should -Be 5
        @($e.Expected.Services | Where-Object { $_ -eq 'WEB_REVERSE_PROXY' }).Count | Should -Be 3
        @($e.Expected.Services)[0] | Should -Be 'VIEW'; @($e.Expected.Services)[-1] | Should -Be 'TUNNEL_GATEWAY'
    }
    It 'a service with one instance carries no count, and an INI which builds no service reads none' {
        (Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:One).Line | Should -Match '^intent from one\.ini: services VIEW; release '
        (Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:None).Line | Should -Match '^intent from none\.ini: services none; release '
    }
    It 'with no INI the live services are named the same way: three enabled instances, the one turned off not counted' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath ''
        $e.Line | Should -Be 'no IniFile on the row: the enabled services of the live configuration are expected RUNNING (VIEW, WEB_REVERSE_PROXY (3), TUNNEL_GATEWAY); release and quiesce are reported, not judged'
        @($e.Expected.Services).Count | Should -Be 5
    }
    It 'the line of an appliance expected in service keeps the form (-InService)' {
        $e = Get-UagVerifyExpectation -Settings $script:Live -IniPath $script:Three -InService
        $e.Line | Should -Match 'services VIEW, WEB_REVERSE_PROXY \(3\), TUNNEL_GATEWAY; '
        $e.Line | Should -Match 'quiesceMode false \(in service expected, whatever the INI says\)'
    }
    It 'Format-UagServiceList: first-seen order, a count behind a repeated name, none for nothing, one definition in the script' {
        Format-UagServiceList -Services @('B', 'A', 'B', 'B', 'C', 'A') | Should -Be 'B (3), A (2), C'
        Format-UagServiceList -Services @('VIEW') | Should -Be 'VIEW'
        Format-UagServiceList -Services @() | Should -Be 'none'
        Format-UagServiceList -Services $null | Should -Be 'none'
        Format-UagServiceList -Services @('VIEW=RUNNING', 'SEG=RUNNING') -Separator ' ' | Should -Be 'VIEW=RUNNING SEG=RUNNING' -Because 'check 4 joins its states with a blank'
        @([regex]::Matches((Get-Content -LiteralPath $script:Script -Raw), '(?m)^function Format-UagServiceList ')).Count | Should -Be 1
    }
}
