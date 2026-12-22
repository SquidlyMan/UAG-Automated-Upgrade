# UAG-Automated-Deploy.ps1 0.11.22: what an export or a backup lacks, what a
# redacted file may not do, the records of a run and the names and addresses
# two rows share. One Describe per rule.
# Nothing here reaches a network: the web cmdlets are stubs, in this process
# and in the child processes; a child runs with -ThrottleLimit 1, since the
# runspaces of a parallel run would start without the stubs.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-s22-" + [guid]::NewGuid().ToString('n').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = Resolve-TestRealPath $script:Work
    $script:Utf8 = [Text.UTF8Encoding]::new($false)
    $script:FullText = Get-FixtureText 'json/settings-uag3-full.json'
    $script:SysText = Get-FixtureText 'xml/system-uag3.json'
    $script:RadiusText = Get-FixtureText 'json/authmethod-radius.json'
    $script:Pw = ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Copy-Json([string]$Text) { return ($Text | ConvertFrom-Json -Depth 100) }
    function Set-Prop($Object, [hashtable]$Values) { foreach ($k in $Values.Keys) { $Object | Add-Member -NotePropertyName $k -NotePropertyValue $Values[$k] -Force } }

    # ---- The stand-in appliance of this process: what it holds, what fails, what a PUT does.
    $script:App = @{ Agg = $script:FullText; Sys = $script:SysText; Radius = ''; Fail = ''; FailCode = 500; OnPut = $null; Merge = $false; Puts = [System.Collections.Generic.List[string]]::new() }
    function Reset-App { $script:App.Agg = $script:FullText; $script:App.Sys = $script:SysText; $script:App.Radius = ''; $script:App.Fail = ''; $script:App.FailCode = 500; $script:App.OnPut = $null; $script:App.Merge = $false; $script:App.Puts.Clear() }
    function Invoke-StubAppliance {
        param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck)
        if ($MaximumRedirection -ne 0) { throw 'STUB: MaximumRedirection was not 0' }
        $u = "$Uri"
        if ($script:App.Fail -and $u -match $script:App.Fail) { throw (New-StubHttpError -StatusCode $script:App.FailCode) }
        $text = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
        if ($Method -eq 'PUT') { $script:App.Puts.Add($u); if ($script:App.OnPut) { & $script:App.OnPut $u } }
        switch -Regex ($u) {
            '/rest/v1/config/settings\?format=INI$' { return (New-StubResponse -ContentType 'text/plain' -Content "[General]`nname=`n") }
            '/rest/v1/config/settings$' {
                if ($Method -eq 'PUT') {
                    if ($script:App.Merge) {
                        # An appliance which keeps a key the body leaves out.
                        $new = $text | ConvertFrom-Json -Depth 100
                        foreach ($p in (Copy-Json $script:App.Agg).systemSettings.PSObject.Properties) { if (-not $new.systemSettings.PSObject.Properties[$p.Name]) { $new.systemSettings | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value } }
                        $text = $new | ConvertTo-Json -Depth 100
                    }
                    # A Kerberos realm the appliance holds is left out of the body and stays stored.
                    $o = $text | ConvertFrom-Json -Depth 100; $held = $script:App.Agg | ConvertFrom-Json -Depth 100
                    $o.kerberosRealmSettingsList = $held.kerberosRealmSettingsList
                    $script:App.Agg = $o | ConvertTo-Json -Depth 100
                }
                return (New-StubResponse -Content $script:App.Agg)
            }
            '/rest/v1/config/system$' { if ($Method -eq 'PUT') { $script:App.Sys = $text }; return (New-StubResponse -Content $script:App.Sys) }
            '/rest/v1/config/authmethod/radius-auth$' {
                if ($Method -eq 'PUT') { $script:App.Radius = $text }
                if (-not $script:App.Radius) { throw (New-StubHttpError -StatusCode 404) }
                return (New-StubResponse -Content $script:App.Radius)
            }
            '/rest/v1/config/authmethod/' { throw (New-StubHttpError -StatusCode 404) }
            '/rest/v1/config/sp-metadata$' { return (New-StubResponse -Content '{"items":[]}') }
            '/rest/v1/monitor/stats$' { return (New-StubResponse -ContentType 'application/xml' -Content (Get-FixtureText 'xml/stats-running.xml')) }
            default { throw (New-StubHttpError -StatusCode 404) }
        }
    }
    function New-Row([hashtable]$Over = @{}) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = ''; Enabled = 'Y'; AuthMode = 'Basic'; IdpGroup = ''; Order = ''; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r | Add-Member -NotePropertyName $k -NotePropertyValue $Over[$k] -Force }
        return $r
    }
    # A row of an import with the file it sends, as main hands it to Invoke-UagImportRow.
    function New-ImportRow([string]$Json, [string[]]$AuthMethodFiles = @()) {
        $o = Copy-Json $Json
        return (New-Row @{ Json = 'x.json'; Text = $Json; Object = $o; AuthMethodFiles = @($AuthMethodFiles); QuiesceMode = (Get-UagSettingsFlag -Settings $o -Path 'systemSettings.quiesceMode')
                           AdminSaml = (Get-UagSettingsFlag -Settings $o -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $o) })
    }
    function New-RunDir([string]$Name) {
        $d = Join-Path $script:Work $Name
        $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        return $d
    }
    function New-ImportCtx([string]$RunDir, [hashtable]$Over = @{}) {
        $c = @{ RunDir = $RunDir; Credential = [pscredential]::new('admin', $script:Pw); Stamp = '20261222-100000'; TimeoutSec = 30; SkipCertificateCheck = $false
                AllowCrossAppliance = $false; AllowAdminSamlChange = $false; ClearQuiesceMode = $false; NoSideObjects = $true; SettleTimeoutMinutes = 0; SettleStableCount = 1; SettlePollSeconds = 5
                RecordPut = $true
                BackupOptions = @{ Stamp = '20261222-100000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $false } }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    # One export of the stand-in appliance into -Dir, as the script makes it.
    function Save-StubExport([string]$Dir, [hashtable]$Options = @{}) {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $script:_runStamp = '20261222-100000'
        $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
        $auth = Get-UagAuth -BaseUri 'https://uag1-adm.example.test:9443' -Credential ([pscredential]::new('admin', $script:Pw)) -Mode Basic -TimeoutSec 30
        $script:UagLiftedAuth = $auth
        $o = @{ Stamp = '20261222-100000'; TimeoutSec = 30; Redact = $false; AdminUIINI = $false; NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = ''; NoIni = $true }
        foreach ($k in $Options.Keys) { $o[$k] = $Options[$k] }
        try { return (Save-UagApplianceBackup -Auth $auth -Settings (Copy-Json $script:App.Agg) -Dir $Dir -HostToken 'uag1-adm.example.test' -Name 'UAG1' -Options $o) }
        finally { $script:UagLiftedAuth = $null }
    }
    function Get-IniValue([string]$Path, [string]$Key) { $m = [regex]::Match([IO.File]::ReadAllText($Path), "(?m)^$([regex]::Escape($Key))=(.*?)\r?$"); if ($m.Success) { return $m.Groups[1].Value } return $null }

    # ---- The stand-in appliance of a child process: its settings are files, so they outlive the child.
    $script:Prelude = @'
$global:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
$global:FailPath = ''
$global:DieInPut = $false
function global:New-R([string]$Ct, [string]$Body) { [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @($Ct) }; Content = $Body } }
function global:Stop-R([int]$Code) { $m = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$Code); throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Code", $m) }
function global:Invoke-RestMethod { throw 'STUB: Invoke-RestMethod is not expected' }
function global:Invoke-WebRequest {
    param($Uri, $Method = 'GET', $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, $UseBasicParsing, $SkipCertificateCheck, $SkipHttpErrorCheck)
    $u = "$Uri"; $app = $global:AppDir
    if ($global:FailPath -and $u -match $global:FailPath) { Stop-R 500 }
    $text = if ($Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($Body) } else { [string]$Body }
    if ($Method -eq 'PUT') { [IO.File]::AppendAllText("$app/puts.txt", "$u`n") }
    switch -Regex ($u) {
        '/jwt/login$' { return (New-R 'application/json' '{"accessToken":"tok-1","tokenType":"Bearer"}') }
        '/jwt/logout' { return (New-R 'application/json' '{}') }
        '/rest/v1/config/settings\?format=INI$' { return (New-R 'text/plain' "[General]`nname=`n") }
        '/rest/v1/config/settings$' {
            if ($Method -eq 'PUT') {
                $o = $text | ConvertFrom-Json -Depth 100; $o.kerberosRealmSettingsList = ([IO.File]::ReadAllText("$app/agg.json") | ConvertFrom-Json -Depth 100).kerberosRealmSettingsList
                [IO.File]::WriteAllText("$app/agg.json", ($o | ConvertTo-Json -Depth 100))
                if ($global:DieInPut) { [Environment]::Exit(77) }
            }
            return (New-R 'application/json' ([IO.File]::ReadAllText("$app/agg.json")))
        }
        '/rest/v1/config/system$' { if ($Method -eq 'PUT') { [IO.File]::WriteAllText("$app/sys.json", $text) }; return (New-R 'application/json' ([IO.File]::ReadAllText("$app/sys.json"))) }
        '/rest/v1/config/sp-metadata$' { return (New-R 'application/json' '{"items":[]}') }
        '/rest/v1/monitor/stats$' { return (New-R 'application/xml' ([IO.File]::ReadAllText("$app/stats.xml"))) }
        default { Stop-R 404 }
    }
}
'@
    function New-Appliance([string]$Name) {
        $d = Join-Path $script:Work $Name
        $null = New-Item -ItemType Directory -Path $d -Force
        [IO.File]::WriteAllText((Join-Path $d 'agg.json'), $script:FullText, $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $d 'sys.json'), $script:SysText, $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $d 'stats.xml'), (Get-FixtureText 'xml/stats-running.xml'), $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $d 'uags.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`n", $script:Utf8)
        return $d
    }
    function Invoke-Run([string]$Dir, [string]$Arguments, [string]$Pre = '') {
        return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`n`$global:AppDir = '$Dir'`n" + $Pre + "`n") -Arguments $Arguments -WorkingDirectory $Dir)
    }
    function Get-RunOf([string]$Dir, [string]$Filter) { return [string](Get-ChildItem -LiteralPath (Join-Path (Join-Path $Dir 'out') 'runs') -Directory -Filter $Filter | Sort-Object Name | Select-Object -Last 1).FullName }
}
AfterAll { if ($script:Work) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue } }

Describe 'The network keys the deployment package stops at are errors of the dry run, and no others' {
    BeforeAll {
        $script:HasModule = Test-Path -LiteralPath (Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1') -PathType Leaf
        function Get-NetErrors([hashtable]$General) { return @(Get-UagIniNetworkProblems -Ini @{ General = $General }) }
    }
    It 'names an IPv4 address without its netmask, whatever the mode' {
        foreach ($m in '', 'STATICV4', 'DHCPV4') { @(Get-NetErrors @{ ipMode0 = $m; ip0 = '192.0.2.1' }) | Should -Be @("[General] ip0 is set and netmask0 is missing; the deployment package stops there: set netmask0 in the INI or in a workbook column '[General] netmask0'") -Because "mode '$m'" }
    }
    It 'names a static IPv4 mode without its address' {
        foreach ($m in 'STATICV4', 'staticv4', 'STATICV4+DHCPV6', 'STATICV4+AUTOV6') { @(Get-NetErrors @{ ipMode0 = $m }) | Should -Be @("[General] ipMode0 '$m' needs the IPv4 address ip0 (with netmask0); the deployment package stops without it") }
        Get-NetErrors @{ ipMode0 = 'DHCPV4' } | Should -BeNullOrEmpty
        Get-NetErrors @{ deploymentOption = 'onenic'; ip0 = '192.0.2.1'; netmask0 = '255.255.255.0'; ip1 = '198.51.100.1' } | Should -BeNullOrEmpty -Because 'the package reads one interface'
    }
    It 'agrees with the network function of the package on every combination of a mode, the addresses and their masks' {
        if (-not $script:HasModule) { Set-ItResult -Skipped -Because 'the deployment package is not part of this tree'; return }
        $fn = [scriptblock]::Create(((Get-PsmFunctionScriptBlock -Name 'GetNetOptions').ToString() -replace '\bExit\b', 'return "STOP"'))
        $known = 'STATICV4', 'DHCPV4', 'STATICV6', 'DHCPV6', 'AUTOV6', 'STATICV4+STATICV6', 'STATICV4+DHCPV6', 'STATICV4+AUTOV6', 'DHCPV4+STATICV6', 'DHCPV4+DHCPV6', 'DHCPV4+AUTOV6'
        $wrong = [System.Collections.Generic.List[string]]::new(); $count = 0
        foreach ($mode in @('') + $known + @('staticv4', 'IPv4', 'IPv6', 'STATICV4_STATICV6', 'Static', 'Dynamic', 'foo')) {
            foreach ($ip in '', '192.0.2.5') { foreach ($mask in '', '255.255.255.0') { foreach ($v6 in '', '2001:db8::5') { foreach ($prefix in '', '64') {
                $g = @{ ipMode0 = $mode; ip0 = $ip; netmask0 = $mask; v6ip0 = $v6; v6ipprefix0 = $prefix }
                $said = @(& { param($f, $s) Set-StrictMode -Off; function WriteErrorString($x) { "ERR $x" }; . $f; GetNetOptions $s 0 } $fn @{ General = $g })
                # The package hands a mode it does not know on to OVF Tool.
                $stops = @($said | Where-Object { "$_" -match '^STOP' }).Count -gt 0 -or ($mode -and $mode -notin $known)
                $refused = @(Get-NetErrors $g).Count -gt 0
                $count++
                if ($stops -ne $refused) { $wrong.Add("mode='$mode' ip='$ip' mask='$mask' v6='$v6' prefix='$prefix': the package stops: $stops, the dry run refuses: $refused") }
            } } } }
        }
        $count | Should -Be 304
        ($wrong -join "`n") | Should -BeExactly ''
    }
}

Describe '-Redact covers the user information of a URL, and marks the file it wrote' {
    BeforeAll {
        $script:UrlJson = '{"systemSettings":{"uagName":"UAG1","syslogUrl":"syslog://logs.example.test:514","hopUrl":"https://svc:URL-SECRET@proxy.example.test:8443/a@b","list":["https://ok.example.test","see https://u:URL-SECRET@in.example.test/x and more"],"port":443,"none":null,"flag":true}}'
        # An export of the stand-in appliance whose aggregate and RADIUS object hold such a URL.
        function New-UrlExport([string]$Leaf, [hashtable]$Options) {
            Reset-App
            $a = Copy-Json $script:FullText
            Set-Prop $a.systemSettings @{ hopUrl = 'https://svc:URL-SECRET@proxy.example.test:8443/' }
            $script:App.Agg = $a | ConvertTo-Json -Depth 100
            $r = Copy-Json $script:RadiusText; Set-Prop $r @{ hopUrl = 'https://svc:URL-SECRET@radius.example.test/' }
            $script:App.Radius = $r | ConvertTo-Json -Depth 50
            $d = Join-Path $script:Work $Leaf; $null = New-Item -ItemType Directory -Path $d -Force
            return (Save-StubExport $d $Options)
        }
        function Get-FilesWith([string]$Dir, [string]$Text) { return @(Get-ChildItem -LiteralPath $Dir -File -Recurse | Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($Text) } | ForEach-Object { $_.Name }) }
    }
    It 'hides it in a value and in an item of a list, counts it, and leaves every other value alone' {
        $o = Copy-Json $script:UrlJson
        (Protect-UagSettings -Object $o) | Should -Be 2
        $o.systemSettings.hopUrl | Should -Match '^https://\*\*\*@'
        $t = $o | ConvertTo-Json -Depth 10
        $t | Should -Not -Match 'URL-SECRET'
        $o.systemSettings.syslogUrl | Should -BeExactly 'syslog://logs.example.test:514'
        $o.systemSettings.list[0] | Should -BeExactly 'https://ok.example.test'
        $o.systemSettings.port | Should -Be 443; $o.systemSettings.flag | Should -BeTrue; $o.systemSettings.none | Should -BeNullOrEmpty
        @(Test-UagRedactedValues -Object $o) | Should -Be @('systemSettings.hopUrl (the user information of a URL)', 'systemSettings.list[1] (the user information of a URL)')
        @(Test-UagRedactedValues -Object (Copy-Json $script:UrlJson)) | Should -BeNullOrEmpty
    }
    It 'leaves no such text in any file of a redacted export, the INI and its side files included' {
        $bk = New-UrlExport 'url-redacted' @{ Redact = $true; NoIni = $false }
        Get-FilesWith (Join-Path $script:Work 'url-redacted') 'URL-SECRET' | Should -BeNullOrEmpty -Because ($bk.Files -join ', ')
        $bk = New-UrlExport 'url-plain' @{ Redact = $false; NoIni = $false }
        @(Get-FilesWith (Join-Path $script:Work 'url-plain') 'URL-SECRET').Count | Should -BeGreaterThan 1 -Because 'without the switch the export holds what the appliance gave'
        # A side file of the INI: any value spanning lines, whatever its key.
        $d = Join-Path $script:Work 'url-side'; $null = New-Item -ItemType Directory -Path $d -Force
        $ini = Join-Path $d 'h-settings-1.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=`n[Horizon]`nnote=see https://u:URL-SECRET@in.example.test/x`n", $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $d 'h-settings-1-Horizon-hostMap.txt'), "a https://u:URL-SECRET@one.example.test/`nb`n", $script:Utf8)
        [IO.File]::WriteAllText((Join-Path $d 'h-settings-1-SSLcert-pemCerts.pem'), "nothing to hide`n", $script:Utf8)
        $r = Protect-UagExportFiles -JsonPath (Join-Path $d 'none.json') -IniPath $ini
        Get-FilesWith $d 'URL-SECRET' | Should -BeNullOrEmpty
        @($r.SideFiles | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('h-settings-1-Horizon-hostMap.txt')
        $r.Count | Should -Be 1
        [IO.File]::ReadAllText((Join-Path $d 'h-settings-1-Horizon-hostMap.txt')) | Should -BeExactly "a https://***@one.example.test/`nb`n"
    }
    It 'marks the settings file and the authentication-method files, with nothing of a value replaced too' {
        Reset-App
        # The settings of an appliance which holds none of the secrets -Redact knows.
        $clear = { param($o) if ($o -is [array]) { foreach ($x in $o) { & $clear $x } } elseif ($o -is [pscustomobject]) { foreach ($q in @($o.PSObject.Properties)) { if ($q.Name -in $script:UagSecretKeys) { $q.Value = '' } else { & $clear $q.Value } } } }
        $a = Copy-Json $script:FullText; & $clear $a
        (Protect-UagSettings -Object (Copy-Json ($a | ConvertTo-Json -Depth 100))) | Should -Be 0
        $script:App.Agg = $a | ConvertTo-Json -Depth 100
        $script:App.Radius = '{"enabled":false,"hostName":"radius.example.test"}'
        $d = Join-Path $script:Work 'mark'; $null = New-Item -ItemType Directory -Path $d -Force
        $null = Save-StubExport $d @{ Redact = $true }
        $json = @(Get-ChildItem -LiteralPath $d -Filter '*.json' | Where-Object { $_.Name -match '-settings-|-authmethod-' })
        $json.Count | Should -Be 2
        foreach ($f in $json) { @(Test-UagRedactedValues -Object (Copy-Json ([IO.File]::ReadAllText($f.FullName)))) | Should -Be @('redactedExport') -Because $f.Name }
        $d = Join-Path $script:Work 'nomark'; $null = New-Item -ItemType Directory -Path $d -Force
        $null = Save-StubExport $d
        Get-FilesWith $d 'redactedExport' | Should -BeNullOrEmpty
    }
}

Describe 'A redacted source is refused before the first request of its row' {
    BeforeAll {
        function Invoke-WebRequest { $script:Asked.Add("$($args -join ' ')"); Invoke-StubAppliance @args }
        $script:RedactedRadius = Join-Path $script:Work 'uag1-authmethod-radius-auth-20261222-090000.json'
        $o = Copy-Json $script:RadiusText; Set-Prop $o @{ sharedSecret = '[REDACTED]' }
        [IO.File]::WriteAllText($script:RedactedRadius, ($o | ConvertTo-Json -Depth 50), $script:Utf8)
        $script:GoodCert = Join-Path $script:Work 'uag1-authmethod-certificate-auth-20261222-090000.json'
        [IO.File]::WriteAllText($script:GoodCert, '{"enabled":false}', $script:Utf8)
    }
    BeforeEach { Reset-App; $script:Asked = [System.Collections.Generic.List[string]]::new() }
    It 'names the file and the place, whichever file of the row holds it' {
        $clean = Copy-Json $script:FullText
        Get-UagImportFileProblem -Object $clean -Path 'x.json' -AuthMethodFiles @($script:GoodCert) | Should -BeExactly ''
        Get-UagImportFileProblem -Object $clean -Path 'x.json' -AuthMethodFiles @($script:GoodCert, $script:RedactedRadius) | Should -BeLike "$([WildcardPattern]::Escape($script:RedactedRadius)) carries ``[REDACTED``] at *sharedSecret* (exported with -Redact); importing it would overwrite stored secrets. Export again without -Redact."
        $marked = Copy-Json $script:FullText; Set-Prop $marked @{ redactedExport = '[REDACTED]' }
        Get-UagImportFileProblem -Object $marked -Path 'x.json' | Should -BeExactly 'x.json carries [REDACTED] at redactedExport (exported with -Redact); importing it would overwrite stored secrets. Export again without -Redact.'
        $bad = Join-Path $script:Work 'uag1-authmethod-securid-auth-1.json'; [IO.File]::WriteAllText($bad, '[1]')
        Get-UagImportFileProblem -Object $clean -AuthMethodFiles @($bad) | Should -BeLike '*is not the JSON object of an authentication method'
    }
    It 'sends nothing for such a row, not even the file before the redacted one' {
        $run = New-RunDir 'redacted-row'
        $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText @($script:GoodCert, $script:RedactedRadius)) -Context (New-ImportCtx $run @{ NoSideObjects = $false }) } 6>$null 3>$null
        $r.Status | Should -Be 'Failed'
        $r.Detail | Should -Match "step 'files'"
        $r.Detail | Should -Match 'Appliance unchanged\.$'
        $script:App.Puts.Count | Should -Be 0
        $script:Asked.Count | Should -Be 0 -Because 'the files are judged before the sign-in'
    }
    It 'refuses the run folder of an Export run made with -Redact in the dry run, by its manifest' {
        $run = New-RunDir 'redacted-run'
        foreach ($c in @(@('Export', 'true', $true), @('Export', 'false', $false), @('Import', 'true', $false), @('Cycle', 'true', $false))) {
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), "{`"mode`":`"$($c[0])`",`"parameters`":{`"Mode`":`"$($c[0])`",`"Redact`":$($c[1])}}")
            $t = Get-UagRedactedRunText -RunDir $run
            if ($c[2]) { $t | Should -BeExactly '-FromRun: the exports of the run folder redacted-run were made with -Redact: the secrets in them read [REDACTED], and an import would overwrite the ones the appliance stores. Export again without -Redact. Nothing was done.' }
            else { $t | Should -BeExactly '' -Because "$($c[0]) with Redact $($c[1])" }
        }
    }
    It 'stops a dry run and an apply end to end, with no request sent' {
        $d = New-Appliance 'redact-e2e'
        $e = Invoke-Run $d "-Mode Export -Redact -Workbook '$d/uags.csv' -OutputRoot '$d/out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        $e.ExitCode | Should -Be 0 -Because $e.Output
        $exp = Get-RunOf $d '*-export'
        foreach ($apply in '', '-Apply -Force') {
            $r = Invoke-Run $d "-Mode Import -Workbook '$d/uags.csv' -OutputRoot '$d/out' -FromRun '$exp' -Credential `$global:Cred -SettleTimeoutMinutes 0 -NoGuide $apply"
            $r.ExitCode | Should -Be 1 -Because $r.Output
            (Flat $r.Lines) | Should -Match 'were made with -Redact: the secrets in them read \[REDACTED\]'
        }
        Test-Path -LiteralPath (Join-Path $d 'puts.txt') | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $d 'out' 'runs') -Directory -Filter '*-import').Count | Should -Be 0
        # The file alone, handed over by its folder: the mark in it says the same.
        $src = Join-Path $d 'files'; $null = New-Item -ItemType Directory -Path $src -Force
        Copy-Item -LiteralPath @(Get-ChildItem -LiteralPath (Join-Path $exp 'export' 'UAG1') -Filter '*-settings-*.json')[0].FullName -Destination (Join-Path $src 'UAG1.json')
        $r = Invoke-Run $d "-Mode Import -Workbook '$d/uags.csv' -OutputRoot '$d/out' -JsonFolder '$src' -Credential `$global:Cred -NoGuide"
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match 'carries \[REDACTED\] at .*redactedExport'
    }
}

Describe 'An import whose backup lacks a part it is about to overwrite stops before its first PUT' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $script:RadiusFile = Join-Path $script:Work 'h-authmethod-radius-auth-20261222-090000.json'
        [IO.File]::WriteAllText($script:RadiusFile, $script:RadiusText, $script:Utf8)
        $o = Copy-Json $script:RadiusText; Set-Prop $o @{ hostName = 'before.example.test' }
        $script:HeldRadius = $o | ConvertTo-Json -Depth 50
        function Invoke-Import([string]$Run, [hashtable]$Over = @{ NoSideObjects = $false }, [string]$Json = $script:FullText, [string[]]$Files = @($script:RadiusFile)) {
            return (. { Invoke-UagImportRow -Row (New-ImportRow $Json $Files) -Context (New-ImportCtx $Run $Over) } 6>$null 3>$null)
        }
        # A settings file with no ssh key in it, so the import writes no part of the system settings.
        $a = Copy-Json $script:FullText
        foreach ($k in @((Get-UagSshKeys -Settings $a).Keys)) { $a.systemSettings.PSObject.Properties.Remove([string]$k) }
        $script:NoSsh = $a | ConvertTo-Json -Depth 100
    }
    BeforeEach { Reset-App; $script:App.Radius = $script:HeldRadius }
    It 'names the part and the cause, sends nothing, and the next attempt makes the complete backup' {
        $run = New-RunDir 'gap-radius'; $backup = Join-Path $run 'import' 'UAG1' 'backup'
        $script:App.Fail = '/authmethod/radius-auth$'; $script:App.FailCode = 503
        $r = Invoke-Import $run
        $r.Status | Should -Be 'Failed'
        $script:App.Puts.Count | Should -Be 0
        $r.Detail | Should -Match "step 'backup': the backup lacks what this import would overwrite: the authentication method radius-auth \(GET /rest/v1/config/authmethod/radius-auth: HTTP 503"
        $r.Detail | Should -Match 'Nothing was sent; the incomplete backup is under import/UAG1/backup/incomplete-\d{8}-\d{6}\. Resume when the appliance answers, or import with -NoSideObjects, which leaves the authentication methods and the ssh keys as they are\. Appliance unchanged\.$'
        @(Get-ChildItem -LiteralPath $backup -File).Count | Should -Be 0 -Because 'a rollback reads the files of this folder'
        @(Get-ChildItem -LiteralPath @(Get-ChildItem -LiteralPath $backup -Directory -Filter 'incomplete-*')[0].FullName -File).Count | Should -BeGreaterThan 0
        Get-UagRunExportFiles -RunDir $run -Name 'UAG1' | Should -BeNullOrEmpty
        foreach ($f in @($r.Files)) { Test-Path -LiteralPath $f | Should -BeTrue -Because "$f is named in the record" }
        # The appliance answers again.
        $script:App.Fail = ''
        $r2 = Invoke-Import $run
        $r2.Status | Should -Match '^Imported' -Because $r2.Detail
        $script:App.Puts[0] | Should -Match '/authmethod/radius-auth$'
        $src = Get-UagRunExportFiles -RunDir $run -Name 'UAG1'
        [IO.File]::ReadAllText(@($src.AuthMethods)[0]) | Should -Match 'before\.example\.test' -Because 'the first complete backup holds what the import replaced'
        @(Get-ChildItem -LiteralPath $backup -Directory -Filter 'retry-*').Count | Should -Be 0
    }
    It 'stops for the ssh keys behind the system settings, and not when the file carries none' {
        $script:App.Fail = '/config/system$'
        $r = Invoke-Import (New-RunDir 'gap-ssh') @{ NoSideObjects = $false } $script:FullText @()
        $r.Status | Should -Be 'Failed'
        $r.Detail | Should -Match 'would overwrite: the ssh keys of the system settings \(GET /rest/v1/config/system'
        $script:App.Puts.Count | Should -Be 0
        $r = Invoke-Import (New-RunDir 'gap-ssh-none') @{ NoSideObjects = $false } $script:NoSsh @()
        $r.Status | Should -Match '^Imported' -Because $r.Detail
    }
    It 'keeps a part the import does not write a warning' {
        $script:App.Fail = '/authmethod/securid-auth$'
        (Invoke-Import (New-RunDir 'gap-other')).Status | Should -Match '^Imported'
        Reset-App; $script:App.Fail = '/authmethod/radius-auth$'
        $r = Invoke-Import (New-RunDir 'gap-noside') @{ NoSideObjects = $true }
        $r.Status | Should -Match '^Imported' -Because $r.Detail
        @($script:App.Puts | Where-Object { $_ -match 'authmethod' }).Count | Should -Be 0
    }
    It 'stops for uploaded service-provider metadata the file carries, with no word about -NoSideObjects' {
        $a = Copy-Json $script:FullText; $a.serviceProviderMetadataList.items = @([pscustomobject]@{ spName = 'sp1'; metadata = 'PHg+' })
        $script:App.Fail = '/sp-metadata$'
        $r = Invoke-Import (New-RunDir 'gap-sp') @{ NoSideObjects = $false } ($a | ConvertTo-Json -Depth 100) @()
        $r.Status | Should -Be 'Failed'
        $r.Detail | Should -Match 'would overwrite: the uploaded service-provider metadata \(GET /rest/v1/config/sp-metadata'
        $r.Detail | Should -Not -Match 'NoSideObjects'
        $script:App.Puts.Count | Should -Be 0
    }
    It 'takes only a 404 for a method the appliance does not hold, right before its PUT as well' {
        # The first backup is complete; the read before the PUT of the second attempt fails.
        $run = New-RunDir 'gap-late'
        (Invoke-Import $run).Status | Should -Match '^Imported'
        $script:App.Puts.Clear(); $script:App.Fail = '/authmethod/radius-auth$'
        $r = Invoke-Import $run
        $r.Status | Should -Be 'Failed'
        $r.Detail | Should -Match 'whether the appliance holds the authentication method radius-auth could not be read \(GET /rest/v1/config/authmethod/radius-auth: HTTP 500.*\); nothing of it was sent'
        @($script:App.Puts | Where-Object { $_ -match 'authmethod' }).Count | Should -Be 0
    }
}

Describe 'A cycle stops a row whose export lacks a part the run needs, before anything is changed' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        function Invoke-UagInPlaceShutdown { throw 'STUB: nothing is shut down here' }
        function New-CyclePlan([hashtable]$Over = @{}) {
            $row = New-Row @{ Order = 1 }
            $p = [pscustomobject]@{ Row = $row; Name = 'UAG1'; Environment = 'Prod'; VmName = 'UAG1-new'; Fqdn = $row.Fqdn; Ini = @{ General = @{ name = 'UAG1-new'; ip0 = '192.0.2.99' } }; IniPath = 'x.ini'
                                    Source = 'euc-unified-access-gateway-26.09.1.0-1_OVF10.ova'; Quiesce = $true; VerifyTarget = '192.0.2.99'; VerifyUri = 'https://192.0.2.99:9443'; Ip0 = '192.0.2.99' }
            foreach ($k in $Over.Keys) { $p.$k = $Over[$k] }
            return $p
        }
        function New-CycleCtx([string]$Run, [hashtable]$Over = @{}) {
            $c = @{ RunDir = $Run; Credential = [pscredential]::new('admin', $script:Pw); SamlSessions = @{}; Browser = ''; Stamp = '20261222-100000'; TimeoutSec = 30; SkipCertificateCheck = $false; InPlace = $true
                    ImportAfterDeploy = $true; AllowAdminSamlChange = $true; ManualCutover = $false; NewCredential = $null; NoSideObjects = $false; AllowOverwrite = $false
                    BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' } }
            foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
            return $c
        }
        $script:RadiusFailed = 'GET /rest/v1/config/authmethod/radius-auth: HTTP 503'
        $script:SpFailed = 'GET /rest/v1/config/sp-metadata: HTTP 500'
    }
    BeforeEach { Reset-App }
    It 'fails the export step of the row with the part and the cause, and exports again on the next call' {
        $run = New-RunDir 'cycle-gap'
        $script:App.Fail = '/authmethod/radius-auth$'; $script:App.FailCode = 503
        $rows = @(. { Invoke-UagCycleRow -Plan (New-CyclePlan) -Context (New-CycleCtx $run) -Resuming $false -Stage 'Export' } 6>$null 3>$null)
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('export=failed')
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.state | Should -Be 'failed'; $st.steps.export.result | Should -Be 'failed'
        $st.steps.export.detail | Should -Match 'the export lacks a part the import into the replacement needs: the authentication method radius-auth \(GET /rest/v1/config/authmethod/radius-auth: HTTP 503.*\)\. Nothing was changed\. Resume when the appliance answers: the row is exported again\. With -NoSideObjects the import leaves these parts out'
        $script:App.Fail = ''
        $rows = @(. { Invoke-UagCycleRow -Plan (New-CyclePlan) -Context (New-CycleCtx $run) -Resuming $true -Stage 'Export' } 6>$null 3>$null)
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('export=ok')
    }
    It 'takes back an export an earlier version recorded as done, while the row is still unchanged' {
        $run = New-RunDir 'cycle-old'
        $old = 'side read(s) failed, the parts are missing from the backup: /rest/v1/config/authmethod/radius-auth (HTTP 503)'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail $old
        $rows = @(. { Invoke-UagCycleRow -Plan (New-CyclePlan) -Context (New-CycleCtx $run) -Resuming $true -Stage 'Export' } 6>$null 3>$null)
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('export=failed')
        # Past its shutdown the old appliance cannot be exported again: the row goes on.
        $run = New-RunDir 'cycle-old-off'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Mode 'Cycle' -Step 'export' -Result 'ok' -Detail $old
        $null = Write-UagState -RunDir $run -Row (New-Row) -Step 'shutdown' -Result 'ok'
        $rows = @(. { Invoke-UagCycleRow -Plan (New-CyclePlan) -Context (New-CycleCtx $run) -Resuming $true -Stage 'Export' } 6>$null 3>$null)
        @($rows | ForEach-Object { "$($_.Step)=$($_.Result)" }) | Should -Be @('export=skipped')
    }
    It 'stays a warning where the run does not need the part' {
        $gap = { param([string[]]$f, [hashtable]$ctx, [hashtable]$plan = @{}) return (Get-UagCycleExportGap -FailedReads $f -Plan (New-CyclePlan $plan) -Context (New-CycleCtx 'x' $ctx)) }
        (& $gap @($script:RadiusFailed) @{ ImportAfterDeploy = $false }) | Should -BeExactly ''
        (& $gap @($script:RadiusFailed) @{ NoSideObjects = $true }) | Should -BeExactly ''
        (& $gap @($script:SpFailed) @{}) | Should -BeExactly '' -Because 'the import sends the list of the aggregate'
        (& $gap @() @{ AllowOverwrite = $true } @{ VmName = 'UAG1' }) | Should -BeExactly ''
        (& $gap @('GET /rest/v1/config/system: HTTP 500') @{ InPlace = $false }) | Should -Match 'needs: the ssh keys of the system settings'
    }
    It 'stops for any part when OVF Tool deletes the old VM, with the way which keeps it' {
        $t = Get-UagCycleExportGap -FailedReads @($script:SpFailed) -Plan (New-CyclePlan @{ VmName = 'uag1' }) -Context (New-CycleCtx 'x' @{ AllowOverwrite = $true; ImportAfterDeploy = $false })
        $t | Should -BeExactly 'the export is incomplete (GET /rest/v1/config/sp-metadata: HTTP 500), and with -AllowOverwrite OVF Tool deletes the old VM, so the parts missing would be lost. Nothing was changed. Resume when the appliance answers: the row is exported again. Or start a new run with -RenameOld in place of -AllowOverwrite, which keeps the old VM'
        Get-UagCycleExportGap -FailedReads @($script:SpFailed) -Plan (New-CyclePlan) -Context (New-CycleCtx 'x' @{ AllowOverwrite = $true; ImportAfterDeploy = $false }) | Should -BeExactly '' -Because 'a replacement under another name leaves the old VM'
    }
}

Describe 'A record a resume depends on is never destroyed by a write which fails' {
    BeforeEach {
        $script:Rec = Join-Path $script:Work ('rec-' + [guid]::NewGuid().ToString('n').Substring(0, 6) + '.json')
        [IO.File]::WriteAllText($script:Rec, 'the record before', $script:Utf8)
    }
    It 'keeps the record before and throws when the new text cannot be written next to it' {
        $null = New-Item -ItemType Directory -Path "$($script:Rec).part"
        { Write-UagRecordFile -Path $script:Rec -Text 'new' } | Should -Throw '*was not written (*); the record before stays as it was'
        [IO.File]::ReadAllText($script:Rec) | Should -BeExactly 'the record before'
        { Write-UagRecordFile -Path "$($script:Rec).none/x.json" -Text 'new' } | Should -Throw '*was not written (*); it does not exist yet'
    }
    It 'keeps it on a disk with no room left, and leaves no half file' {
        if (-not $IsLinux -or -not (Test-Path -LiteralPath '/dev/full')) { Set-ItResult -Skipped -Because 'the device which is always full is a thing of Linux'; return }
        $null = New-Item -ItemType SymbolicLink -Path "$($script:Rec).part" -Target '/dev/full'
        { Write-UagRecordFile -Path $script:Rec -Text ('x' * 20000) } | Should -Throw '*was not written (*); the record before stays as it was'
        [IO.File]::ReadAllText($script:Rec) | Should -BeExactly 'the record before'
        @(Get-ChildItem -LiteralPath $script:Work -Filter "$(Split-Path -Leaf $script:Rec).part").Count | Should -Be 0
    }
    It 'keeps the new text next to the record when neither the move nor the write in place works' {
        $dir = Join-Path $script:Work ('dir-' + [guid]::NewGuid().ToString('n').Substring(0, 6))
        $null = New-Item -ItemType Directory -Path (Join-Path $dir 'inside') -Force
        { Write-UagRecordFile -Path $dir -Text 'the whole text' } | Should -Throw "*was not written (*); what it should hold is in $dir.part"
        [IO.File]::ReadAllText("$dir.part") | Should -BeExactly 'the whole text'
    }
    It 'writes in place when a program holds the file open and refuses the move alone (Windows)' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'only Windows refuses to replace an open file'; return }
        $h = [IO.File]::Open($script:Rec, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { Write-UagRecordFile -Path $script:Rec -Text 'new' } finally { $h.Dispose() }
        [IO.File]::ReadAllText($script:Rec) | Should -BeExactly 'new'
        Test-Path -LiteralPath "$($script:Rec).part" | Should -BeFalse
    }
    It 'replaces the record, and a .part a stopped process left, in the usual case' {
        [IO.File]::WriteAllText("$($script:Rec).part", 'half')
        Write-UagRecordFile -Path $script:Rec -Text 'new'
        [IO.File]::ReadAllText($script:Rec) | Should -BeExactly 'new'
        Test-Path -LiteralPath "$($script:Rec).part" | Should -BeFalse
    }
}

Describe 'A setting kept from before an import is found again when its list item moved' {
    BeforeAll {
        function New-Settings([object[]]$Services, [object[]]$Idps = @()) {
            return (Copy-Json ([pscustomobject]@{ edgeServiceSettingsList = [pscustomobject]@{ edgeServiceSettingsList = @($Services) }; idPExternalMetadataSettingsList = [pscustomobject]@{ idPExternalMetadataSettingsList = @($Idps) } } | ConvertTo-Json -Depth 20))
        }
    }
    It 'names an edge service by identifier and instance, another item by its name' {
        $kept = @{ identifier = 'WEB_REVERSE_PROXY'; instanceId = 'b'; enabled = $true; extra = 'set by hand' }
        $before = New-Settings @($kept) @(@{ entityID = 'https://idp2.example.test'; note = 'n' })
        $sent = New-Settings @(@{ identifier = 'WEB_REVERSE_PROXY'; instanceId = 'a'; enabled = $true }, @{ identifier = 'WEB_REVERSE_PROXY'; instanceId = 'b'; enabled = $true }) @(@{ entityID = 'https://idp1.example.test' }, @{ entityID = 'https://idp2.example.test' })
        $stored = New-Settings @(@{ identifier = 'WEB_REVERSE_PROXY'; instanceId = 'a'; enabled = $true; extra = 'default' }, $kept) @(@{ entityID = 'https://idp1.example.test' }, @{ entityID = 'https://idp2.example.test'; note = 'n' })
        $c = Compare-UagImportReadback -Sent $sent -Stored $stored -Before $before
        $c.Diff | Should -Be @('edgeServiceSettingsList.edgeServiceSettingsList[1].extra: <absent> -> set by hand (kept from before the import, absent from the file)', 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[1].note: <absent> -> n (kept from before the import, absent from the file)')
        @($c.Added) | Should -Be @('edgeServiceSettingsList.edgeServiceSettingsList[0].extra: <absent> -> default') -Because 'the service of the file held no such key before'
    }
    It 'keeps the place of an item with no name, and tells two items of one name apart' {
        $m = ConvertTo-UagIdentityPaths -Object (Copy-Json '{"l":[{"x":1},{"name":"a","x":1},{"name":"a","x":2},"text",[]],"e":{},"s":5}')
        $m['l[0].x'] | Should -BeExactly 'l[0].x'
        $m['l[1].x'] | Should -BeExactly 'l[name=a].x'
        $m['l[2].x'] | Should -BeExactly 'l[name=a#2].x'
        $m['l[3]'] | Should -BeExactly 'l[3]'
        $all = Copy-Json $script:FullText
        @((ConvertTo-UagIdentityPaths -Object $all).Keys | Sort-Object) | Should -Be @((ConvertTo-UagFlatMap -Object $all -Map @{}).Keys | Sort-Object) -Because 'both walk the same settings'
    }
}

Describe 'The baseline of another row is neither overwritten nor deployed from' {
    BeforeAll {
        # An Export run folder with one deployment INI per row, as -SaveBaseline finds it.
        function New-NamesRun([string]$Root, [string]$Leaf, [string[]]$Names) {
            $run = Join-Path $script:Work $Root 'runs' $Leaf
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), '{"mode":"Export","parameters":{"Mode":"Export","Redact":false,"AdminUIINI":false}}')
            foreach ($n in $Names) {
                $d = Join-Path $run 'export' (ConvertTo-UagFileToken -Value $n); $null = New-Item -ItemType Directory -Path $d -Force
                $ini = Join-Path $d 'h.example.test-settings-20261222-100000.ini'
                [IO.File]::WriteAllText($ini, "[General]`nname=`nip0=192.0.2.1`n", $script:Utf8)
                $null = Write-UagState -RunDir $run -Row (New-Row @{ Name = $n }) -State 'exported' -Mode 'Export' -Step 'export' -Result 'ok' -Files @($ini)
            }
            return $run
        }
    }
    It 'saves nothing over the folder of a row whose name gives the same folder name' {
        $root = Join-Path $script:Work 'names1' 'baseline'
        $null = Save-UagBaseline -BaselineRoot $root -Name 'uag/1' -RunDir (New-NamesRun 'names1' '20261222-100000-export' @('uag/1'))
        $run2 = New-NamesRun 'names1' '20261222-100100-export' @('uag_1')
        { Save-UagBaseline -BaselineRoot $root -Name 'uag_1' -RunDir $run2 } | Should -Throw "the folder * holds the baseline of the row 'uag/1', and saving one for 'uag_1' would replace or delete it: the two names give one folder name. Rename one of the two rows, or delete the folder when 'uag/1' is no longer a row. Nothing was changed"
        (Get-UagBaselineInfo -Dir (Join-Path $root 'uag_1')).name | Should -BeExactly 'uag/1'
        # The same row in another letter case is the same row.
        { Save-UagBaseline -BaselineRoot $root -Name 'UAG_1' -RunDir $run2 } | Should -Throw
        $null = Save-UagBaseline -BaselineRoot $root -Name 'UAG/1' -RunDir (New-NamesRun 'names1' '20261222-100200-export' @('UAG/1'))
    }
    It 'keeps the baseline of a row named like the folder kept or made next to another one' {
        $root = Join-Path $script:Work 'names2' 'baseline'
        $run = New-NamesRun 'names2' '20261222-100000-export' @('UAG1', 'UAG1.new', 'UAG1.previous')
        foreach ($n in 'UAG1.new', 'UAG1.previous') { $null = Save-UagBaseline -BaselineRoot $root -Name $n -RunDir $run }
        { Save-UagBaseline -BaselineRoot $root -Name 'UAG1' -RunDir $run } | Should -Throw "*holds the baseline of the row 'UAG1.new'*"
        foreach ($n in 'UAG1.new', 'UAG1.previous') { (Get-UagBaselineInfo -Dir (Join-Path $root $n)).name | Should -BeExactly $n }
        # The other way around: the folder kept for UAG1 is no baseline of the row UAG1.previous.
        $root = Join-Path $script:Work 'names2' 'other'
        foreach ($i in 1, 2) { $null = Save-UagBaseline -BaselineRoot $root -Name 'UAG1' -RunDir $run }
        Get-UagExportIniProblem -IniPath (Find-UagExportIni -Dir (Join-Path $root 'UAG1.previous')) -Name 'UAG1.previous' | Should -Match "holds the baseline of the row 'UAG1', not of UAG1\.previous"
        { Save-UagBaseline -BaselineRoot $root -Name 'UAG1.previous' -RunDir $run } | Should -Throw "*holds the baseline of the row 'UAG1'*"
    }
    It 'deploys no row from the baseline or the export of another one' {
        $base = Join-Path $script:Work 'names3'; $root = Join-Path $base 'baseline'
        $run = New-NamesRun 'names3' '20261222-100000-export' @('uag_1')
        $null = Save-UagBaseline -BaselineRoot $root -Name 'uag_1' -RunDir $run
        $one = New-Row @{ Name = 'uag/1' }; $two = New-Row @{ Name = 'uag_1'; Line = 3 }
        $get = { param($r, [string]$b) return (Resolve-UagRowSource -Row $r -RowNames @('uag/1', 'uag_1') -IniRoot $base -BaselineRoot $b -OutputRoot $base) }
        (& $get $two $root).Kind | Should -Be 'baseline'
        $s = & $get $one $root
        [string]$s.Path | Should -BeExactly ''
        (@($s.Error) + @($s.Notes) -join ' ') | Should -Match "holds the baseline of the row 'uag_1', not of uag/1"
        # With no baseline: the run folder holds an export of the other row alone.
        (& $get $two (Join-Path $base 'none')).Kind | Should -Be 'run'
        $s = & $get $one (Join-Path $base 'none')
        [string]$s.Path | Should -BeExactly ''
        (Get-UagRunExportVerdict -RunDir $run -Name 'uag/1').Why | Should -BeLike "*: the export in it is of the row 'uag_1', whose name gives the folder name of uag/1"
    }
}

Describe 'The next step after an import stopped in its PUT says what the resume sends' {
    It 'says the file is sent again with no answer on record, and only with one the PUT is not repeated' {
        $run = New-RunDir 'whatnext'
        $say = {
            $s = Get-UagRowStanding -Mode 'Import' -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run
            return (Flat @(Get-UagWhatFailedLines -Standings @($s) -Mode 'Import' -RunDir $run -Width 78 | ForEach-Object { $_.Text }))
        }
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'pending' -Mode 'Import' -Step 'import' -Result 'running' -Detail 'in progress'
        $t = & $say
        $t | Should -Match ([regex]::Escape('the import of this row runs again, no answer to its PUT is on record, so the file is sent again, over whatever was changed by hand since, and the first backup is kept. To put the earlier configuration back:'))
        $t | Should -Not -Match 'not sent a second time'
        $null = Write-UagState -RunDir $run -Row (New-Row) -Extra @{ importPut = [ordered]@{ at = (Get-Date).ToString('o'); status = 200 } }
        (& $say) | Should -Match 'the import of this row runs again, the PUT the appliance accepted is not sent a second time, and the first backup is kept\.'
    }
}

Describe 'Two appliances never share an IPv6 address unseen' {
    BeforeAll {
        function New-V6Row([int]$N, [string]$V6) {
            $p = Join-Path $script:Work "v6-$N.ini"
            [IO.File]::WriteAllText($p, "[General]`nname=NEW$N`nip0=192.0.2.1$N`nnetmask0=255.255.255.0`nv6ip0=$V6`nv6ipprefix0=64`n", $script:Utf8)
            return (New-Row @{ Line = $N + 1; Name = "UAG$N"; Fqdn = "old$N.example.test"; IniFile = "v6-$N.ini"; IniPath = $p })
        }
        function Get-Conflicts([object[]]$Rows) { return (Get-UagDeployConflicts -EnabledRows $Rows -IniRoot $script:Work -Plans @($Rows | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Path = $_.IniPath } })) }
    }
    It 'finds two rows with one address, whatever its spelling' {
        $c = Get-Conflicts @((New-V6Row 1 '2001:db8::10'), (New-V6Row 2 '2001:0DB8:0:0::0010'))
        @($c.Errors).Count | Should -Be 1
        @($c.Errors)[0] | Should -Match '2001:db8::10.*v6ip0.*v6ip0'
        @((Get-Conflicts @((New-V6Row 1 '2001:db8::10'), (New-V6Row 2 '2001:db8::11'))).Errors).Count | Should -Be 0
    }
    It 'finds an address of the running appliance on its replacement side by side, on any interface' {
        $id = Get-UagIdentity (Copy-Json '{"systemSettings":{"uagName":"UAG1"},"generalSettings":{"ip0":"192.0.2.50","ip1":"198.51.100.50","v6ip0":"2001:db8::10"}}')
        $id.V6Ip0 | Should -BeExactly '2001:db8::10'
        $plan = [pscustomobject]@{ Ip0 = '192.0.2.60'; Ip1 = '198.51.100.60'; Ip2 = ''; Ini = @{ General = @{ v6ip1 = '2001:DB8:0::10' } } }
        @(Get-UagAddressClash -Plan $plan -Identity $id) | Should -Be @('v6ip1 2001:DB8:0::10')
        $plan.Ip1 = '192.0.2.50'; $plan.Ini = $null
        @(Get-UagAddressClash -Plan $plan -Identity $id) | Should -Be @('ip1 192.0.2.50')
        # The record of an earlier version holds no IPv6 address; a plan with no address clashes with nothing.
        @(Get-UagAddressClash -Plan ([pscustomobject]@{ Ip0 = '' }) -Identity ([pscustomobject]@{ UagName = 'x'; Ip0 = ''; Ip1 = '' })).Count | Should -Be 0
    }
}
