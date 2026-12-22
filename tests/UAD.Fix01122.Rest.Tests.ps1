# UAG-Automated-Deploy.ps1 0.11.22: the export, the import, the verification,
# the INI parser and the workbook, one Describe per defect fixed.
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
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-r22-" + [guid]::NewGuid().ToString('n').Substring(0, 8))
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

Describe 'the INI of an export says whether the appliance runs in the OS compliance mode' {
    BeforeAll {
        # The run folder of an Export run with the export of UAG1 in it, and its state file.
        function New-ExportRun([string]$Name, [hashtable]$Options = @{}) {
            $run = New-RunDir (Join-Path 'ri1' (Join-Path $Name (Join-Path 'runs' '20261222-100000-export')))
            $dir = Join-Path (Join-Path $run 'export') 'UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), '{"mode":"Export","parameters":{"Mode":"Export","Redact":false,"AdminUIINI":false}}')
            $bk = Save-StubExport $dir $Options
            $extra = @{}
            if (Get-Command Get-UagExportRecord -ErrorAction SilentlyContinue) { $extra = Get-UagExportRecord -Result $bk }
            $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Mode 'Export' -Step 'export' -Result 'ok' -Detail ([string]$bk.Detail) -Files $bk.Files -Extra $extra
            return [pscustomobject]@{ Run = $run; Out = (Split-Path -Parent (Split-Path -Parent $run)); Backup = $bk }
        }
        function Get-ExportWarnings([string]$Ini, [object[]]$Overrides = @()) {
            $row = New-Row @{ IniPath = $Ini; SourceKind = 'run'; SourceName = 'UAG1'; Overrides = $Overrides }
            $ctx = @{ Interactive = $false; DeployDir = $script:Work; NoVCenterCheck = $true; NoPlacementDiscovery = $true; OvaPath = ''; Answers = @{}; Sessions = @{} }
            return (Get-UagPreparedIni -Row $row -IniPath $Ini -Context $ctx 6>$null)
        }
    }
    BeforeEach { Reset-App }
    It 'writes the value of the system settings, true or false, with no word about it' {
        foreach ($v in $true, $false) {
            $s = Copy-Json $script:SysText; Set-Prop $s @{ dsComplianceOS = $v }; $script:App.Sys = $s | ConvertTo-Json -Depth 50
            $e = New-ExportRun "known-$v"
            (Get-IniValue $e.Backup.IniPath 'dsComplianceOS') | Should -BeExactly ([string]$v).ToLowerInvariant()
            $e.Backup.OsCompliance | Should -BeExactly ([string]$v).ToLowerInvariant()
            ($e.Backup.Lines -join "`n") | Should -Not -Match 'OS compliance'
            ((Get-ExportWarnings $e.Backup.IniPath).Warnings -join "`n") | Should -Not -Match 'OS compliance' -Because 'the export knows the mode of its appliance'
        }
    }
    It 'leaves the key empty and warns when the system settings could not be read, and the plan of a row deployed from it names the key' {
        $script:App.Fail = '/config/system$'
        $e = New-ExportRun 'unread'
        (Get-IniValue $e.Backup.IniPath 'dsComplianceOS') | Should -BeExactly ''
        @($e.Backup.Lines | Where-Object { $_ -like '[[]warn]*compliance (STIG) mode is on is not known (GET /rest/v1/config/system gave no settings): the key [[]General] dsComplianceOS*' }).Count | Should -Be 1
        $p = Get-ExportWarnings $e.Backup.IniPath
        @($p.Warnings | Where-Object { $_ -match 'compliance \(STIG\) mode is not known from this export \(the export could not read it' }).Count | Should -Be 1
        # A workbook column which sets the key ends the warning.
        $set = Get-ExportWarnings $e.Backup.IniPath @([pscustomobject]@{ Section = 'General'; Key = 'dsComplianceOS'; Value = 'true'; Header = '[General] dsComplianceOS' })
        ($set.Warnings -join "`n") | Should -Not -Match 'OS compliance'
        $set.Text | Should -Match '(?m)^dsComplianceOS=true\r?$'
    }
    It 'warns once in the plan of a row deployed from an export of an earlier version, whose INI says false for every appliance' {
        $e = New-ExportRun 'old'
        # The export as an earlier version left it: the fixed value, and no record in the state file.
        $ini = $e.Backup.IniPath
        [IO.File]::WriteAllText($ini, ([IO.File]::ReadAllText($ini) -replace '(?m)^dsComplianceOS=.*?(\r?)$', 'dsComplianceOS=false$1'), $script:Utf8)
        $sp = Join-Path (Join-Path $e.Run 'state') 'UAG1.json'
        $st = [IO.File]::ReadAllText($sp) | ConvertFrom-Json; $st.PSObject.Properties.Remove('exportInfo'); [IO.File]::WriteAllText($sp, ($st | ConvertTo-Json -Depth 10), $script:Utf8)
        $w = @((Get-ExportWarnings $ini).Warnings | Where-Object { $_ -match 'OS compliance' })
        $w.Count | Should -Be 1
        $w[0] | Should -Match ([regex]::Escape("whether UAG1 runs in the OS compliance (STIG) mode is not known from this export (an export made before 0.11.22 writes [General] dsComplianceOS=false for every appliance)"))
        $w[0] | Should -Match ([regex]::Escape("[General] dsComplianceOS"))
    }
    It 'keeps what the export knows in the record of a baseline, so the plan stays silent once the run folder is gone' {
        $s = Copy-Json $script:SysText; Set-Prop $s @{ dsComplianceOS = $false }; $script:App.Sys = $s | ConvertTo-Json -Depth 50
        $e = New-ExportRun 'base'
        $root = Join-Path $script:Work 'ri1-baseline'
        $b = Save-UagBaseline -BaselineRoot $root -Name 'UAG1' -RunDir $e.Run
        (Get-UagBaselineInfo -Dir $b.Dir).osCompliance | Should -BeExactly 'false'
        Remove-Item -LiteralPath $e.Run -Recurse -Force
        ((Get-ExportWarnings (Find-UagExportIni -Dir $b.Dir)).Warnings -join "`n") | Should -Not -Match 'OS compliance'
    }
    It 'names the advanced features somebody switched on, which no export carries, and is silent for none' {
        foreach ($v in '', $null) {
            $s = Copy-Json $script:SysText; Set-Prop $s @{ dsComplianceOS = $false; enabledAdvancedFeatures = $v }; $script:App.Sys = $s | ConvertTo-Json -Depth 50
            ((New-ExportRun "feat-$([string]$v)").Backup.Lines -join "`n") | Should -Not -Match 'advanced features'
        }
        $s = Copy-Json $script:SysText; Set-Prop $s @{ dsComplianceOS = $false; enabledAdvancedFeatures = 'featureOne,featureTwo' }; $script:App.Sys = $s | ConvertTo-Json -Depth 50
        $e = New-ExportRun 'feat-on'
        @($e.Backup.Lines | Where-Object { $_ -like '[[]warn] the appliance has advanced features switched on (featureOne,featureTwo), which this export does not carry*' }).Count | Should -Be 1
        (Get-IniValue $e.Backup.IniPath 'enabledAdvancedFeatures') | Should -BeExactly ''
        $e.Backup.FailedReads.Count | Should -Be 0 -Because 'the read itself worked, so the export is complete'
    }
    It 'leaves the Admin UI form of the INI as the certificate tool writes it (since its 1.09 with the value of the appliance)' {
        $s = Copy-Json $script:SysText; Set-Prop $s @{ dsComplianceOS = $true }; $script:App.Sys = $s | ConvertTo-Json -Depth 50
        $d = Join-Path $script:Work 'ri1-adminui'; $null = New-Item -ItemType Directory -Path $d -Force
        $bk = Save-StubExport $d @{ AdminUIINI = $true }
        ([IO.File]::ReadAllText($bk.IniPath)) | Should -Match '(?m)^dsComplianceOS=true\r?$'
        $bk.OsCompliance | Should -BeExactly ''
    }
    It 'refuses the mode with a root password policy the deployment package stops at' {
        $ini = @{ General = @{ name = 'X'; ds = 'd'; target = 'vi://u@h/d/host/c'; source = 'x.ova'; dsComplianceOS = 'true'; passwordPolicyMinLen = '8' } }
        $r = Test-UagIniPlan -Ini $ini -Label 'x' -DeployDir $script:Work
        ($r.Errors -join "`n") | Should -Match ([regex]::Escape("[General] passwordPolicyMinLen is '8' with dsComplianceOS=true; the deployment package stops unless it is 15"))
        ($r.Errors -join "`n") | Should -Match ([regex]::Escape("[General] passwordPolicyMinClass is missing with dsComplianceOS=true; the deployment package stops unless it is 4"))
        $ini.General.passwordPolicyMinLen = '15'; $ini.General.passwordPolicyMinClass = '4'
        ((Test-UagIniPlan -Ini $ini -Label 'x' -DeployDir $script:Work).Errors -join "`n") | Should -Not -Match 'passwordPolicy'
    }
}

Describe 'the network keys of an export are written in the words of the deployment package, and the dry run checks them' {
    BeforeAll {
        $script:HasModule = Test-Path -LiteralPath (Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1') -PathType Leaf
        function Get-NetErrors([hashtable]$General) {
            $g = @{ name = 'X'; ds = 'd'; target = 'vi://u@h/d/host/c'; source = 'x.ova' }
            foreach ($k in $General.Keys) { $g[$k] = $General[$k] }
            return @((Test-UagIniPlan -Ini @{ General = $g } -Label 'x' -DeployDir $script:Work).Errors | Where-Object { $_ -match 'ipMode|v6ip' })
        }
        # What the network function of the deployment package says of the same keys: its error lines.
        function Get-ModuleErrors([hashtable]$General, [int]$Nic) {
            $text = (Get-PsmFunctionScriptBlock -Name 'GetNetOptions').ToString() -replace '\bExit\b', 'return "STOP"'
            $settings = @{ General = $General }
            return @(& { param($t, $s, $n) Set-StrictMode -Off; function WriteErrorString($x) { "ERR $x" }; . ([scriptblock]::Create($t)); GetNetOptions $s $n } $text $settings $Nic | Where-Object { "$_" -match '^(ERR|STOP)' })
        }
    }
    BeforeEach { Reset-App }
    It 'normalizes the mode of the third interface' {
        $a = Copy-Json $script:FullText
        Set-Prop $a.generalSettings @{ deploymentOption = 'threenic'; ipMode2 = 'IPv4'; ip2 = '203.0.113.30'; netmask2 = '255.255.255.0'; ip2AllocationMode = 'STATICV4' }
        $script:App.Agg = $a | ConvertTo-Json -Depth 100
        $d = Join-Path $script:Work 'ri2-three'; $null = New-Item -ItemType Directory -Path $d -Force
        $ini = (Save-StubExport $d).IniPath
        foreach ($n in 0, 1, 2) { (Get-IniValue $ini "ipMode$n") | Should -BeExactly 'STATICV4' -Because "interface $n" }
        $p = ConvertFrom-UagDeployIni -file $ini
        @((Test-UagIniPlan -Ini $p -Label 'x' -DeployDir $d).Errors | Where-Object { $_ -match 'ipMode|v6ip' }) | Should -BeNullOrEmpty
        if ($script:HasModule) { Get-ModuleErrors $p.General 2 | Should -BeNullOrEmpty }
    }
    It 'writes the IPv6 prefix under the name the package reads' {
        $a = Copy-Json $script:FullText
        Set-Prop $a.generalSettings @{ ipMode0 = 'IPv6'; ip0AllocationMode = 'STATICV6'; v6ip0 = '2001:db8::5'; ipv6prefix0 = '64'; forceIpv6Prefix0 = '64'; ip0 = ''; netmask0 = '' }
        $script:App.Agg = $a | ConvertTo-Json -Depth 100
        $d = Join-Path $script:Work 'ri2-v6'; $null = New-Item -ItemType Directory -Path $d -Force
        $ini = (Save-StubExport $d).IniPath
        (Get-IniValue $ini 'ipMode0') | Should -BeExactly 'STATICV6'
        (Get-IniValue $ini 'v6ipprefix0') | Should -BeExactly '64'
        $p = ConvertFrom-UagDeployIni -file $ini
        @((Test-UagIniPlan -Ini $p -Label 'x' -DeployDir $d).Errors | Where-Object { $_ -match 'ipMode|v6ip' }) | Should -BeNullOrEmpty
        if ($script:HasModule) { Get-ModuleErrors $p.General 0 | Should -BeNullOrEmpty }
    }
    It 'refuses in the dry run a mode the package does not know, for the interfaces of the deploymentOption alone' {
        $e = @(Get-NetErrors @{ deploymentOption = 'threenic'; ip0 = '192.0.2.1'; netmask0 = '255.255.255.0'; ipMode0 = 'STATICV4'; ipMode2 = 'IPv4'; ip2 = '203.0.113.1'; netmask2 = '255.255.255.0' })
        $e.Count | Should -Be 1
        $e[0] | Should -Match ([regex]::Escape("[General] ipMode2 'IPv4' is no address mode the deployment package knows (it stops, or hands the unknown word to OVF Tool): use STATICV4. An INI exported by a version before 0.11.22 holds the word of the REST API here"))
        @(Get-NetErrors @{ deploymentOption = 'threenic'; ipMode1 = 'BANANA' })[0] | Should -Match "ipMode1 'BANANA' is no address mode .* use STATICV4, DHCPV4, STATICV6"
        Get-NetErrors @{ deploymentOption = 'twonic'; ip0 = '192.0.2.1'; netmask0 = '255.255.255.0'; ipMode2 = 'IPv4' } | Should -BeNullOrEmpty -Because 'the package reads two interfaces'
    }
    It 'refuses in the dry run an IPv6 address without its prefix, and a static IPv6 mode without its address' {
        @(Get-NetErrors @{ ipMode0 = 'STATICV6'; v6ip0 = '2001:db8::5'; ipv6prefix0 = '64' })[0] | Should -Match ([regex]::Escape('[General] v6ip0 is set and v6ipprefix0 is missing; the deployment package stops there. The INI holds the prefix under ipv6prefix0, the name of the REST API'))
        @(Get-NetErrors @{ ipMode0 = 'STATICV4+STATICV6'; ip0 = '192.0.2.1'; netmask0 = '255.255.255.0' })[0] | Should -Match ([regex]::Escape("[General] ipMode0 'STATICV4+STATICV6' needs the IPv6 address v6ip0 (with v6ipprefix0)"))
        Get-NetErrors @{ ipMode0 = 'STATICV4+STATICV6'; ip0 = '192.0.2.1'; netmask0 = '255.255.255.0'; v6ip0 = '2001:db8::5'; v6ipprefix0 = '64' } | Should -BeNullOrEmpty
    }
    It 'agrees with the package on every mode it knows, in any letter case, and refuses none of them' {
        if (-not $script:HasModule) { Set-ItResult -Skipped -Because 'the deployment package is not part of this tree'; return }
        $full = @{ ip0 = '192.0.2.1'; netmask0 = '255.255.255.0'; forceNetmask0 = '255.255.255.0'; v6ip0 = '2001:db8::5'; v6ipprefix0 = '64'; forceIpv6Prefix0 = '64' }
        foreach ($m in '', 'DHCPV4', 'dhcpv4', 'DHCPV4+DHCPV6', 'DHCPV4+AUTOV6', 'DHCPV4+STATICV6', 'DHCPV6', 'AUTOV6', 'STATICV6', 'STATICV4', 'staticv4', 'STATICV4+DHCPV6', 'STATICV4+AUTOV6', 'STATICV4+STATICV6') {
            $g = $full.Clone(); $g['ipMode0'] = $m
            Get-ModuleErrors $g 0 | Should -BeNullOrEmpty -Because "the package takes '$m'"
            Get-NetErrors $g | Should -BeNullOrEmpty -Because "the dry run takes '$m'"
        }
        # The three cases of the dry run are cases the package stops at.
        (Get-ModuleErrors @{ ipMode2 = 'IPv4'; ip2 = '203.0.113.1'; netmask2 = '255.255.255.0' } 2) | Should -Not -BeNullOrEmpty
        (Get-ModuleErrors @{ ipMode0 = 'STATICV6'; v6ip0 = '2001:db8::5' } 0) | Should -Not -BeNullOrEmpty
        (Get-ModuleErrors @{ ipMode0 = 'STATICV6' } 0) | Should -Not -BeNullOrEmpty
    }
    It 'compares the mode of a new appliance in its own words (check 7)' {
        foreach ($c in @(@('STATICV4', 'STATICV4'), @('IPv4', 'STATICV4'), @('STATICV4+STATICV6', 'STATICV4_STATICV6'), @('staticv4+dhcpv6', 'STATICV4_DHCPV6'))) {
            (Test-UagIntentValue -Rule 'ipmode' -Expected $c[0] -Actual $c[1]) | Should -BeTrue -Because "$($c -join ' / ')"
        }
        (Test-UagIntentValue -Rule 'ipmode' -Expected 'STATICV4' -Actual 'DHCPV4') | Should -BeFalse
    }
}

Describe 'a workbook row whose Fqdn was forgotten is named, never dropped' {
    BeforeAll {
        $script:Head = 'Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,CloneFrom,Remark,[General] ip0'
        function New-Csv([string]$Leaf, [string]$Text, [Text.Encoding]$Encoding = $script:Utf8) { $p = Join-Path $script:Work $Leaf; [IO.File]::WriteAllText($p, $Text, $Encoding); return $p }
    }
    It 'reads a row with any cell the script knows, and skips a row with none' {
        $p = New-Csv 'ri3.csv' "$($script:Head)`nu1.example.test,UAG1,Prod,9443,,Y,,,,`n,UAG9,Prod,9443,,Y,UAG9-NEW,UAG1,,192.0.2.9`n,,,,,,,,only a remark,`n,,,,,,,,,192.0.2.7`n"
        $r = @(Import-UagWorkbook -Path $p)
        @($r | ForEach-Object { [string]$_.Name }) | Should -Be @('UAG1', 'UAG9', '')
        @($r | ForEach-Object { [int]$_.Line }) | Should -Be @(2, 3, 5)
    }
    It 'stops the run with an error naming the row' {
        $d = New-Appliance 'ri3-run'
        [IO.File]::WriteAllText((Join-Path $d 'uags.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,,Y`n,UAG9,Prod,9443,,Y`n", $script:Utf8)
        $r = Invoke-Run $d "-Mode Export -Workbook '$d/uags.csv' -OutputRoot '$d/out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match 'row 3 \[UAG9\]: Fqdn is blank'
        Test-Path -LiteralPath (Join-Path $d 'out') | Should -BeFalse -Because 'nothing was exported'
    }
}

Describe 'a resume of Verify keeps the expectation of its run' {
    BeforeAll {
        $script:VDir = New-Appliance 'ri4'
        $v = Invoke-Run $script:VDir "-Mode Verify -Workbook '$($script:VDir)/uags.csv' -OutputRoot '$($script:VDir)/out' -Credential `$global:Cred -ThrottleLimit 1 -ServiceWaitMinutes 0 -ExpectRelease 26.09 -NoGuide"
        $script:VRun = Get-RunOf $script:VDir '*-verify'
        $script:VFirst = $v
        function Resume-Verify([string]$More) { return (Invoke-Run $script:VDir "-Resume '$($script:VRun)' -Credential `$global:Cred -NoGuide $More") }
    }
    It 'refuses another -InService, naming what the run was started with, and does nothing' {
        $script:VRun | Should -Not -BeNullOrEmpty -Because $script:VFirst.Output
        $r = Resume-Verify '-InService'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match ([regex]::Escape('-Resume: -InService (the run was started without it) contradicts the run being resumed, whose switches decide what its appliances are judged against. Leave the switch out (the run''s value comes back from its manifest), or start a new run. Nothing was done.'))
        (Flat $r.Lines) | Should -Not -Match 'verified earlier in this run'
    }
    It 'refuses another -ExpectRelease the same way' {
        $r = Resume-Verify '-ExpectRelease 26.12'
        $r.ExitCode | Should -Be 1 -Because $r.Output
        (Flat $r.Lines) | Should -Match ([regex]::Escape('-Resume: -ExpectRelease 26.12 (the run was started with 26.09) contradicts the run being resumed'))
    }
    It 'takes the values of the run, given again or left out' {
        foreach ($m in '', '-ExpectRelease 26.09', '-InService:$false') { (Flat (Resume-Verify $m).Lines) | Should -Not -Match 'contradicts the run being resumed' -Because "with '$m'" }
    }
}

Describe 'an import stopped while its PUT is under way never reads as a row not started' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $script:InProgress = 'in progress when the run stopped: the appliance may have been changed; its backup is under import/UAG1/backup'
        $script:PutFile = Join-Path $script:Work 'ri5-uag1-authmethod-radius-auth-20261222-090000.json'
        [IO.File]::WriteAllText($script:PutFile, $script:RadiusText, $script:Utf8)
        $script:StateAt = $null
    }
    BeforeEach { Reset-App; $script:StateAt = $null }
    It 'writes the record before the first PUT: the aggregate, or an authentication method before it' {
        foreach ($c in @(@{ N = 'agg'; Side = $true; Files = @(); First = '/config/settings$' }, @{ N = 'am'; Side = $false; Files = @($script:PutFile); First = '/authmethod/radius-auth$' })) {
            Reset-App; $script:StateAt = $null
            $script:Ri5Run = New-RunDir "ri5-$($c.N)"
            $script:App.OnPut = { param($u) if ($null -eq $script:StateAt) { $script:StateAt = [pscustomobject]@{ Uri = $u; State = (Get-UagState -RunDir $script:Ri5Run -Name 'UAG1') } } }
            $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText $c.Files) -Context (New-ImportCtx $script:Ri5Run @{ NoSideObjects = $c.Side }) } 6>$null 3>$null
            $r.Status | Should -Be 'Imported' -Because $r.Detail
            $script:StateAt.Uri | Should -Match $c.First
            $script:StateAt.State | Should -Not -BeNullOrEmpty -Because 'the state file was not touched before the PUT'
            $script:StateAt.State.steps.import.result | Should -Be 'running'
            $script:StateAt.State.steps.import.detail | Should -BeExactly $script:InProgress
            $script:StateAt.State.state | Should -Be 'pending'
        }
    }
    It 'reads such a row as in progress: the sentence, the way back and a resume' {
        $run = New-RunDir 'ri5-standing'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'pending' -Mode 'Import' -Step 'import' -Result 'running' -Detail $script:InProgress
        $s = Get-UagRowStanding -Mode 'Import' -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run
        $s.Standing | Should -Be 'inProgress'
        $s.Reason | Should -BeExactly $script:InProgress
        $t = Flat @(Get-UagWhatFailedLines -Standings @($s) -Mode 'Import' -RunDir $run -Width 78 | ForEach-Object { $_.Text })
        $t | Should -Match 'UAG1: in progress, last step import \(running\): the run ended before the row did'
        $t | Should -Match ([regex]::Escape($script:InProgress))
        $t | Should -Match 'Next: look at the appliance \(its Admin UI, or -Mode Verify\): the import may have changed it\. Then resume'
        $t | Should -Match "-Mode Import -FromRun '[^']+' -Only 'UAG1' -Apply"
        $t | Should -Not -Match 'Not attempted'
        # Past an accepted PUT the standing says so.
        $null = Write-UagState -RunDir $run -Row (New-Row) -Extra @{ importPut = [ordered]@{ at = (Get-Date).ToString('o'); status = 200 } }
        (Get-UagRowStanding -Mode 'Import' -State (Get-UagState -RunDir $run -Name 'UAG1') -RunDir $run).Reason | Should -Match 'backup\. The appliance accepted the aggregate PUT; the settle poll and the read-back did not end$'
    }
    It 'imports the row again on a resume after the process died in the PUT, with the first backup kept' {
        $d = New-Appliance 'ri5-die'
        $e = Invoke-Run $d "-Mode Export -Workbook '$d/uags.csv' -OutputRoot '$d/out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        $e.ExitCode | Should -Be 0 -Because $e.Output
        $exp = Get-RunOf $d '*-export'
        $i = Invoke-Run $d "-Mode Import -Workbook '$d/uags.csv' -OutputRoot '$d/out' -FromRun '$exp' -Credential `$global:Cred -Apply -Force -SettleTimeoutMinutes 0 -NoGuide" '$global:DieInPut = $true'
        $i.ExitCode | Should -Be 77 -Because 'the process ended inside the PUT'
        $run = Get-RunOf $d '*-import'
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        $st.steps.PSObject.Properties['import'] | Should -Not -BeNullOrEmpty -Because 'the appliance took a PUT and the state file says nothing'
        $st.steps.import.result | Should -Be 'running'
        $r = Invoke-Run $d "-Resume '$run' -Credential `$global:Cred -Apply -Force -NoGuide"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Get-UagState -RunDir $run -Name 'UAG1').state | Should -Be 'imported'
        @([IO.File]::ReadAllLines((Join-Path $d 'puts.txt')) | Where-Object { $_ -match '/config/settings$' }).Count | Should -Be 2
        @(Get-ChildItem -LiteralPath (Join-Path $run 'import' 'UAG1' 'backup') -Directory -Filter 'retry-*').Count | Should -Be 1
    }
    It 'reads a cycle row the same way: the import was interrupted, and it runs again' {
        $st = [pscustomobject]@{ name = 'UAG1'; state = 'verified'; steps = [pscustomobject]@{
            export = [pscustomobject]@{ result = 'ok'; at = '2026-12-22T09:00:00.0000000+00:00'; detail = ''; files = @() }
            deploy = [pscustomobject]@{ result = 'ok'; at = '2026-12-22T09:10:00.0000000+00:00'; detail = ''; files = @() }
            verify = [pscustomobject]@{ result = 'ok'; at = '2026-12-22T09:20:00.0000000+00:00'; detail = ''; files = @() }
            import = [pscustomobject]@{ result = 'running'; at = '2026-12-22T09:25:00.0000000+00:00'; detail = $script:InProgress; files = @() } } }
        (Get-UagCycleRowOutcome -State $st) | Should -Be 'open'
        $s = Get-UagCycleRowStanding -State $st -ImportAfterDeploy $true
        $s.SoFar | Should -Be 'verified, import interrupted'
        $s.Next | Should -Be 'import'
        (Get-UagRowStanding -Mode 'Cycle' -State $st).Reason | Should -BeExactly $script:InProgress
    }
}

Describe 'a setting which survived an import is a difference, not a default the appliance added' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $script:Sent = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; locale = 'en_US' } }
        $script:Stored = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; locale = 'en_US'; adminDisclaimerText = 'Set after the export'; newKey = 'default' } }
        $script:Held = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1'; locale = 'de_DE'; adminDisclaimerText = 'Set after the export' } }
    }
    BeforeEach { Reset-App }
    It 'counts a key held before the import with the same value, and keeps the note for a key absent before' {
        $c = Compare-UagImportReadback -Sent $script:Sent -Stored $script:Stored -Before $script:Held
        $c.Diff | Should -Be @('systemSettings.adminDisclaimerText: <absent> -> Set after the export (kept from before the import, absent from the file)')
        @($c.Added) | Should -Be @('systemSettings.newKey: <absent> -> default')
        ($c.Notes -join "`n") | Should -Match '1 of the differences are key\(s\) kept from before the import: the file does not carry them \(a setting made after the export, or a default of a release newer than the export\)'
        ($c.Notes -join "`n") | Should -Match '1 key\(s\) the appliance added with their defaults, absent from the file .*newKey = default'
    }
    It 'keeps the note of before for a key whose value the import changed, and with nothing known of the appliance before' {
        $other = [pscustomobject]@{ systemSettings = [pscustomobject]@{ adminDisclaimerText = 'another text' } }
        (Compare-UagImportReadback -Sent $script:Sent -Stored $script:Stored -Before $other).Diff | Should -BeNullOrEmpty
        @((Compare-UagImportReadback -Sent $script:Sent -Stored $script:Stored).Added).Count | Should -Be 2
    }
    It 'names such keys in a note, uncounted, for a replacement just deployed (a cycle)' {
        $c = Compare-UagImportReadback -Sent $script:Sent -Stored $script:Stored -Before $script:Held -Fresh
        $c.Diff | Should -BeNullOrEmpty
        ($c.Notes -join "`n") | Should -Match '1 key\(s\) the new appliance held before the import \(defaults of its release, or settings of its INI\), absent from the file and kept: systemSettings\.adminDisclaimerText = Set after the export'
    }
    It 'ends an import which left a later setting in place with differences, on the first attempt and on a resume past the PUT' {
        $now = Copy-Json $script:FullText; Set-Prop $now.systemSettings @{ adminDisclaimerText = 'Set after the export' }
        $script:App.Agg = $now | ConvertTo-Json -Depth 100; $script:App.Merge = $true
        $run = New-RunDir 'ri6-row'
        $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context (New-ImportCtx $run) } 6>$null 3>$null
        $r.Status | Should -Be 'ImportedWithDifferences' -Because $r.Detail
        $r.DiffCount | Should -Be 1
        ([IO.File]::ReadAllText((Join-Path $run 'import' 'UAG1' 'UAG1.diff.txt'))) | Should -Match 'adminDisclaimerText: <absent> -> Set after the export \(kept from before the import'
        # The resume compares with the first backup: the appliance holds the file by now.
        $rec = (Get-UagState -RunDir $run -Name 'UAG1').importPut
        $r2 = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context (New-ImportCtx $run @{ ResumePut = $rec }) } 6>$null 3>$null
        $r2.DiffCount | Should -Be 1 -Because $r2.Detail
        # In a cycle the same read-back is no difference.
        $script:App.Agg = $now | ConvertTo-Json -Depth 100
        $r3 = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context (New-ImportCtx (New-RunDir 'ri6-fresh') @{ FreshAppliance = $true }) } 6>$null 3>$null
        $r3.Status | Should -Be 'Imported' -Because $r3.Detail
    }
    It 'reads the first backup on a second attempt, so what the first one added is not called kept' {
        # The first PUT was taken and its answer lost: the appliance holds the file and one new default.
        $run = New-RunDir 'ri6-retry'
        $script:App.OnPut = { throw [System.Threading.Tasks.TaskCanceledException]::new('The request was canceled due to the configured HttpClient.Timeout of 30 seconds elapsing.') }
        $null = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context (New-ImportCtx $run) } 6>$null 3>$null
        $script:App.OnPut = $null; $script:App.Merge = $true
        $now = Copy-Json $script:FullText; Set-Prop $now.systemSettings @{ keyOfTheNewRelease = 'default' }
        $script:App.Agg = $now | ConvertTo-Json -Depth 100
        $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context (New-ImportCtx $run) } 6>$null 3>$null
        $r.Status | Should -Be 'Imported' -Because $r.Detail
        $r.Detail | Should -Match 'the appliance added with their defaults'
    }
}

Describe 'an export which lacks a part of the appliance is no baseline and no stand-in for one' {
    BeforeAll {
        $script:SideText = "side read(s) failed, the parts are missing from the backup: /rest/v1/config/sp-metadata (HTTP 500)"
    }
    BeforeEach { Reset-App }
    It 'names the failed side reads in the result of the export and in the state file' {
        $script:App.Fail = '/authmethod/|/sp-metadata$'
        $d = Join-Path $script:Work 'ri7-reads'; $null = New-Item -ItemType Directory -Path $d -Force
        $bk = Save-StubExport $d
        @($bk.FailedReads).Count | Should -BeGreaterThan 1
        (@($bk.FailedReads) -join ' ') | Should -Match 'sp-metadata'
        $run = New-RunDir 'ri7-state'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Step 'export' -Result 'ok' -Detail $bk.Detail -Extra (Get-UagExportRecord -Result $bk)
        @(Get-UagExportFailedReads -State (Get-UagState -RunDir $run -Name 'UAG1')).Count | Should -Be @($bk.FailedReads).Count
    }
    It 'reads the detail of a run folder written before, and says nothing of a complete export' {
        $run = New-RunDir 'ri7-old'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Step 'export' -Result 'ok' -Detail $script:SideText
        @(Get-UagExportFailedReads -State (Get-UagState -RunDir $run -Name 'UAG1')) | Should -Be @('/rest/v1/config/sp-metadata (HTTP 500)')
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Step 'export' -Result 'ok' -Detail '1 warning(s); see the row lines'
        @(Get-UagExportFailedReads -State (Get-UagState -RunDir $run -Name 'UAG1')).Count | Should -Be 0
    }
    It 'passes such an export over in the run-folder fallback, with its note' {
        $run = New-RunDir (Join-Path 'ri7-verdict' '20261222-100000-export')
        [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), '{"mode":"Export","parameters":{"Mode":"Export","Redact":false,"AdminUIINI":false}}')
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Step 'export' -Result 'ok' -Detail $script:SideText
        $v = Get-UagRunExportVerdict -RunDir $run -Name 'UAG1'
        $v.Use | Should -BeFalse
        $v.Why | Should -BeExactly 'run folder 20261222-100000-export is passed over: the export of UAG1 in it lacks a part of the appliance (side read(s) failed: /rest/v1/config/sp-metadata (HTTP 500))'
        $null = Write-UagState -RunDir $run -Row (New-Row) -State 'exported' -Step 'export' -Result 'ok' -Detail ''
        (Get-UagRunExportVerdict -RunDir $run -Name 'UAG1').Use | Should -BeTrue
    }
    It 'keeps the baseline before, in a run, with one warning naming the parts' {
        $d = New-Appliance 'ri7-run'
        $a = "-Mode Export -Workbook '$d/uags.csv' -OutputRoot '$d/out' -BaselineFolder '$d/base' -SaveBaseline -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        (Invoke-Run $d $a).ExitCode | Should -Be 0
        $good = [IO.File]::ReadAllText((Join-Path $d 'base' 'UAG1' 'baseline.json'))
        $b = Invoke-Run $d $a "`$global:FailPath = '/config/sp-metadata`$|/config/authmethod/'"
        $b.ExitCode | Should -Be 0 -Because $b.Output
        [IO.File]::ReadAllText((Join-Path $d 'base' 'UAG1' 'baseline.json')) | Should -BeExactly $good
        Test-Path -LiteralPath (Join-Path $d 'base' 'UAG1.previous') | Should -BeFalse
        $t = Flat $b.Lines
        ([regex]::Matches($t, 'so it is not saved as the baseline')).Count | Should -Be 1
        $t | Should -Match 'UAG1: the export lacks a part of the appliance \(side read\(s\) failed: .*sp-metadata.*\), so it is not saved as the baseline; the baseline of UAG1 is left as it is\. Export it again with -SaveBaseline when the appliance answers'
        [IO.File]::ReadAllText((Join-Path (Get-RunOf $d '*-export') 'errors.log')) | Should -Match 'baseline of UAG1 not saved'
    }
}

Describe 'errors.log holds the warnings of an export and of a pre-change backup' {
    It 'writes one entry per [warn] line, with its stage, and none for another line' {
        $script:Entries = [System.Collections.Generic.List[string]]::new()
        function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record, [switch]$Quiet) $script:Entries.Add("$Stage|$Quiet|$Message") }
        Write-UagRowWarningEntries -Name 'UAG1' -Lines @('exported 7 file(s)', '[warn] side read failed: x', 'warned nobody', 'a line', '[note] y') -Stage 'export'
        $script:Entries | Should -Be @('export|True|[warn] export UAG1: side read failed: x')
        Write-UagRowWarningEntries -Name 'UAG1' -Lines @() -Stage 'export'
        $script:Entries.Count | Should -Be 1
    }
    It 'names a failed side read of an Export run' {
        $d = New-Appliance 'ri8-run'
        $r = Invoke-Run $d "-Mode Export -Workbook '$d/uags.csv' -OutputRoot '$d/out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" "`$global:FailPath = '/config/system`$'"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Match '\[warn\] side read failed'
        $log = [IO.File]::ReadAllText((Join-Path (Get-RunOf $d '*-export') 'errors.log'))
        $log | Should -Match '\[warn\] export UAG1: side read failed, its part is missing from this backup: .*config/system'
        $log | Should -Match '\[warn\] export UAG1: whether the OS compliance \(STIG\) mode is on is not known'
    }
    It 'prints and records the warnings of the pre-change backup of an import' {
        # The console lines of the backup were picked by a pattern which matched other letters and never the tag.
        Reset-App
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $script:Entries = [System.Collections.Generic.List[string]]::new()
        function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record, [switch]$Quiet) $script:Entries.Add("$Stage|$Message") }
        $script:App.Fail = '/sp-metadata$'
        $ctx = New-ImportCtx (New-RunDir 'ri8-import')
        $out = Flat (Out-Lines { $script:Ri8 = Invoke-UagImportRow -Row (New-ImportRow $script:FullText) -Context $ctx })
        $script:Ri8.Status | Should -Be 'Imported' -Because $script:Ri8.Detail
        $out | Should -Match '\[warn\] side read failed'
        $out | Should -Not -Match 'redacted 0|raw settings'
        @($script:Entries | Where-Object { $_ -match '^backup\|\[warn\] pre-change backup of UAG1: side read failed, its part is missing' }).Count | Should -BeGreaterThan 0
    }
}

Describe '-Redact replaces every value inside a secret key which holds an object' {
    BeforeAll {
        $script:Intel = '{"workspaceOneIntelligenceSettingsList":[{"name":"intel1","encodedCredentialsFileContent":"ZZZZ","ws1IntelligenceCredentials":{"data":{"oauth_client":{"client_id":"cid","client_secret":"S3CRET-VALUE","scopes":["a","b",""],"empty":""}}}}],"password":["P1","P2"],"plain":{"client_id":"stays"}}'
    }
    It 'replaces every value below the key, whatever its own name, and nothing elsewhere' {
        $o = Copy-Json $script:Intel
        $n = Protect-UagSettings -Object $o
        $t = $o | ConvertTo-Json -Depth 50 -Compress
        $t | Should -Not -Match 'S3CRET-VALUE|ZZZZ|"cid"|"P1"|"P2"'
        $o.plain.client_id | Should -Be 'stays'; $o.workspaceOneIntelligenceSettingsList[0].name | Should -Be 'intel1'
        $o.workspaceOneIntelligenceSettingsList[0].ws1IntelligenceCredentials.data.oauth_client.empty | Should -Be ''
        $n | Should -Be 7
    }
    It 'is seen by the import, which refuses such a file' {
        $o = Copy-Json $script:Intel; $null = Protect-UagSettings -Object $o
        $hits = @(Test-UagRedactedValues -Object $o)
        $hits | Should -Contain 'workspaceOneIntelligenceSettingsList[0].ws1IntelligenceCredentials.data.oauth_client.client_secret'
        $hits | Should -Contain 'workspaceOneIntelligenceSettingsList[0].ws1IntelligenceCredentials.data.oauth_client.client_id'
        $hits | Should -Contain 'password[0]'
        # The word under a key which is no secret is a value like any other.
        @(Test-UagRedactedValues -Object ('{"plain":{"client_id":"[REDACTED]"}}' | ConvertFrom-Json)).Count | Should -Be 0
    }
}

Describe 'an import which changes what the appliance presents at its identity provider says so' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $a = Copy-Json $script:FullText
        Set-Prop $a.adminSAMLSettings @{ enable = $true; entityId = 'https://idp.example.test'; spEntityId = 'https://uag1.example.test:9443/admin'; signAuthNRequestWithAdminCert = $true }
        $script:SamlLive = $a | ConvertTo-Json -Depth 100
        function Get-SamlFile([hashtable]$Over) { $f = Copy-Json $script:SamlLive; foreach ($k in $Over.Keys) { if ($null -eq $Over[$k]) { $f.adminSAMLSettings.PSObject.Properties.Remove($k) } else { Set-Prop $f.adminSAMLSettings @{ $k = $Over[$k] } } }; return ($f | ConvertTo-Json -Depth 100) }
    }
    BeforeEach { Reset-App }
    It 'warns once, naming the keys, and imports' {
        $script:App.Agg = $script:SamlLive
        $file = Get-SamlFile @{ spEntityId = 'https://other.example.test:9443/admin'; signAuthNRequestWithAdminCert = $false }
        $out = Flat (Out-Lines { $script:Ri10 = Invoke-UagImportRow -Row (New-ImportRow $file) -Context (New-ImportCtx (New-RunDir 'ri10')) })
        $script:Ri10.Status | Should -Be 'Imported' -Because $script:Ri10.Detail
        ([regex]::Matches($out, '\[warn\] UAG1: the import changes what the appliance presents to the identity provider of its admin login')).Count | Should -Be 1
        $out | Should -Match "spEntityId 'https://uag1\.example\.test:9443/admin' -> 'https://other\.example\.test:9443/admin', signAuthNRequestWithAdminCert 'true' -> 'false'"
        $script:Ri10.Detail | Should -Match 'admin SAML login keys changed: spEntityId'
    }
    It 'says nothing for the same values, for a key the file does not carry, and with admin SAML off on one side' {
        $live = Copy-Json $script:SamlLive
        @(Get-UagAdminSamlLoginKeyChanges -FileSettings (Copy-Json $script:SamlLive) -LiveSettings $live).Count | Should -Be 0
        @(Get-UagAdminSamlLoginKeyChanges -FileSettings (Copy-Json (Get-SamlFile @{ spEntityId = $null; signAuthNRequestWithAdminCert = $null })) -LiveSettings $live).Count | Should -Be 0
        @(Get-UagAdminSamlLoginKeyChanges -FileSettings (Copy-Json (Get-SamlFile @{ enable = $false; spEntityId = 'x' })) -LiveSettings $live).Count | Should -Be 0
        @(Get-UagAdminSamlLoginKeyChanges -FileSettings $live -LiveSettings (Copy-Json $script:FullText)).Count | Should -Be 0
    }
}

Describe 'an import whose file cannot be matched to the appliance is refused as a mismatch is' {
    BeforeAll {
        function Invoke-WebRequest { Invoke-StubAppliance @args }
        $n = Copy-Json $script:FullText
        $n.systemSettings.uagName = ''; $n.generalSettings.ip0 = ''; $n.generalSettings.ip1 = ''
        $script:Nameless = $n | ConvertTo-Json -Depth 100
        function New-Id([string]$Name, [string]$Ip0, [string]$Ip1, [string]$Ip2) { return [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = $Name }; generalSettings = [pscustomobject]@{ ip0 = $Ip0; ip1 = $Ip1; ip2 = $Ip2 } } }
    }
    BeforeEach { Reset-App }
    It 'has one line when no field holds a value on both sides, and none when one matches' {
        @(Compare-UagIdentity -FileSettings (New-Id '' '' '' '') -LiveSettings (New-Id '' '' '' '')) | Should -Be @('nothing to compare: uagName, ip0 and ip1 are blank in the file and on the appliance')
        @(Compare-UagIdentity -FileSettings (New-Id 'UAG1' '' '' '') -LiveSettings (New-Id 'UAG1' '' '' '')).Count | Should -Be 0
        @(Compare-UagIdentity -FileSettings (New-Id 'UAG1' '' '' '') -LiveSettings (New-Id '' '' '' '')) | Should -Be @("uagname: file 'UAG1' / appliance ''")
    }
    It 'compares ip2 when both sides hold one' {
        @(Compare-UagIdentity -FileSettings (New-Id 'UAG1' '192.0.2.1' '' '203.0.113.1') -LiveSettings (New-Id 'UAG1' '192.0.2.1' '' '203.0.113.2')) | Should -Be @("ip2: file '203.0.113.1' / appliance '203.0.113.2'")
        @(Compare-UagIdentity -FileSettings (New-Id 'UAG1' '192.0.2.1' '' '') -LiveSettings (New-Id 'UAG1' '192.0.2.1' '' '203.0.113.2')).Count | Should -Be 0
        @(Compare-UagIdentity -FileSettings (New-Id '' '' '' '203.0.113.1') -LiveSettings (New-Id '' '' '' '203.0.113.1')).Count | Should -Be 0
    }
    It 'refuses the import with nothing sent, and -AllowCrossAppliance lifts it with a warning' {
        $script:App.Agg = $script:Nameless
        $r = . { Invoke-UagImportRow -Row (New-ImportRow $script:Nameless) -Context (New-ImportCtx (New-RunDir 'ri11-a')) } 6>$null 3>$null
        $r.Status | Should -Be 'FAILED'; $r.Step | Should -Be 'identity'
        $r.Detail | Should -Match ([regex]::Escape('the file cannot be matched to this appliance (nothing to compare: uagName, ip0 and ip1 are blank in the file and on the appliance). Pass -AllowCrossAppliance'))
        $script:App.Puts.Count | Should -Be 0
        $out = Flat (Out-Lines { $script:Ri11 = Invoke-UagImportRow -Row (New-ImportRow $script:Nameless) -Context (New-ImportCtx (New-RunDir 'ri11-b') @{ AllowCrossAppliance = $true }) })
        $script:Ri11.Status | Should -Be 'Imported' -Because $script:Ri11.Detail
        $out | Should -Match 'UAG1: importing an export which cannot be matched to this appliance \(nothing to compare'
    }
}

Describe 'a CSV workbook is read by its own lines, its headers and its letters' {
    BeforeAll {
        $script:H12 = 'Fqdn,Name,Environment,Port,IniFile,Enabled'
        function New-Csv12([string]$Text, [Text.Encoding]$Encoding = $script:Utf8) { $p = Join-Path $script:Work "ri12-$([guid]::NewGuid().ToString('n')).csv"; [IO.File]::WriteAllText($p, $Text, $Encoding); return $p }
    }
    It 'names each row by its line of the file, past empty lines and quoted cells over several lines' {
        foreach ($nl in "`n", "`r`n") {
            $p = New-Csv12 (@($script:H12, 'u1.example.test,UAG1,Prod,9443,,Y', '', '', 'u2.example.test,UAG2,Prod,9443,,Y', "`"u3.example.test`",`"UAG3`",`"a${nl}b`",9443,,Y", 'u4.example.test,UAG4,Prod,9443,,Y') -join $nl)
            @(Import-UagWorkbook -Path $p | ForEach-Object { [int]$_.Line }) | Should -Be @(2, 5, 6, 8)
        }
    }
    It 'takes a header with a blank at its end for the column it names' {
        $p = New-Csv12 "Fqdn ,Name , Enabled,[General] ip0 `nu1.example.test,UAG1,Y,192.0.2.7`n"
        $r = @(Import-UagWorkbook -Path $p)
        $r.Count | Should -Be 1
        $r[0].Fqdn | Should -Be 'u1.example.test'; $r[0].Name | Should -Be 'UAG1'; $r[0].Enabled | Should -Be 'Y'
        @($r[0].Overrides).Count | Should -Be 1
        @(Test-UagWorkbookColumns -Path $p).Count | Should -Be 0
    }
    It 'warns once for a file saved in another encoding, naming the cell' {
        $script:Warned = [System.Collections.Generic.List[string]]::new()
        function Write-RowWarning { param([string]$Message, [string]$Indent) $script:Warned.Add($Message) }
        $p = New-Csv12 "$($script:H12)`nu1.example.test,M$([char]0xFC)nchen,Prod,9443,,Y`n" ([Text.Encoding]::Latin1)
        $null = Import-UagWorkbook -Path $p; $null = Import-UagWorkbook -Path $p
        $script:Warned.Count | Should -Be 1
        $script:Warned[0] | Should -Match ([regex]::Escape("the workbook holds letters which cannot be read (row 2, column Name): the file is not saved as UTF-8. Save it in Excel as 'CSV UTF-8 (Comma delimited)'"))
        $null = Import-UagWorkbook -Path (New-Csv12 "$($script:H12)`nu1.example.test,M$([char]0xFC)nchen,Prod,9443,,Y`n")
        $script:Warned.Count | Should -Be 1 -Because 'the same letters in UTF-8 are fine'
    }
}

Describe 'an Excel workbook on a computer without ImportExcel is one plain error' {
    It 'names the module at the first reader of the sheet, before any command of it' {
        function Get-Module { param([string]$Name, [switch]$ListAvailable) }
        $p = Join-Path $script:Work 'mt5.xlsx'; [IO.File]::WriteAllText($p, 'not read')
        foreach ($c in { Test-UagWorkbookColumns -Path $p }, { Import-UagWorkbook -Path $p }, { Get-UagWorkbookOverrideColumns -Path $p }) {
            $c | Should -Throw 'The ImportExcel module is not installed. Install it with: Install-Module ImportExcel -Scope CurrentUser (or pass a .csv with the same columns).'
        }
    }
}

Describe 'one INI matcher behind both readers' {
    BeforeAll {
        $script:Odd = @('; a line which is no key', '[Zero]', '; a line which is data = 1', '# a comment=2', '[General]', 'name=UAG1', 'key = spaced', ' lead=x', 'url=https://h/?a=b=c', 'quoted="a;b"', 'empty=', 'Name=again', '[ Odd ]', 'k=v', '[General] trailing', 'z=1', '[A][B]', 'y=2', 'no equals sign', '=novalue', "tab`t=x")
        function ConvertTo-Text($Table) { return (@(foreach ($s in @($Table.Keys | Sort-Object { "$_" })) { "[$s]"; foreach ($k in @($Table[$s].Keys | Sort-Object { "$_" })) { "$k=$($Table[$s][$k])" } }) -join "`n") }
    }
    It 'reads a file and the lines of a file to the same table' {
        $p = Join-Path $script:Work 'mt6.ini'; [IO.File]::WriteAllText($p, ($script:Odd -join "`n"), $script:Utf8)
        $one = ConvertTo-Text (ConvertFrom-UagDeployIni -file $p)
        $two = ConvertTo-Text (ConvertFrom-UagIniLines -Lines ([string[]]$script:Odd))
        $one | Should -BeExactly $two
        $one | Should -Match '(?m)^url=https://h/\?a=b=c$'
        $one | Should -Match '(?m)^quoted="a;b"$'
        foreach ($f in 'ConvertFrom-UagDeployIni', 'ConvertFrom-UagIniLines') { (Get-Command $f).Definition | Should -Match 'ConvertTo-UagIniTable' -Because "$f has no matcher of its own" }
    }
    It 'agrees with the reader of the deployment package' {
        if (-not (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1') -PathType Leaf)) { Set-ItResult -Skipped -Because 'the deployment package is not part of this tree'; return }
        . (Get-PsmFunctionScriptBlock -Name 'ImportIni')
        $p = Join-Path $script:Work 'mt6-stock.ini'
        foreach ($nl in "`n", "`r`n") {
            [IO.File]::WriteAllText($p, ($script:Odd -join $nl), $script:Utf8)
            $stock = & { Set-StrictMode -Off; ImportIni $p }
            (ConvertTo-Text (ConvertFrom-UagDeployIni -file $p)) | Should -BeExactly (ConvertTo-Text $stock)
        }
    }
    It 'stops both readers at a key before the first section header' {
        $p = Join-Path $script:Work 'mt6-stray.ini'; [IO.File]::WriteAllText($p, "stray=x`n[General]`nname=UAG1`n", $script:Utf8)
        { ConvertFrom-UagDeployIni -file $p } | Should -Throw '*INI line 1: a key before the first section header*'
        { ConvertFrom-UagIniLines -Lines @('stray=x', '[General]') } | Should -Throw '*INI line 1: a key before the first section header*'
    }
    It 'has one place which decides what a line is: no reader has a switch or a pattern of its own' {
        foreach ($f in 'ConvertFrom-UagDeployIni', 'ConvertFrom-UagIniLines', 'ConvertTo-UagIniTable') {
            $ast = (Get-Command $f).ScriptBlock.Ast
            @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.SwitchStatementAst] }, $true)).Count | Should -Be 0 -Because $f
            if ($f -ne 'ConvertTo-UagIniTable') { $ast.Extent.Text | Should -Not -Match '\(\.\+\)' -Because "$f hands its lines to the matcher" }
        }
    }
}

Describe 'quiesceMode: a value which is no boolean is named' {
    It 'warns for every value but true and false, which are taken in any letter case' {
        $hit = { param([string]$v)
            $p = Join-Path $script:Work 'quiesce.ini'; [IO.File]::WriteAllText($p, "[General]`nname=X`nquiesceMode=$v`n", $script:Utf8)
            return @((Get-UagIniLint -Path $p).Warnings | Where-Object { $_ -match 'is not true or false' }) }
        foreach ($v in 'yes', '1', 'on') {
            $w = @(& $hit $v)
            $w.Count | Should -Be 1 -Because "'$v'"
            $w[0] | Should -Match ([regex]::Escape("quiesceMode '$v' is not true or false; the 26.09 package honors true alone, so the new appliance boots in service. Write quiesceMode=true to have it boot quiesced"))
        }
        foreach ($v in 'true', 'TRUE', 'true ', 'false', 'False', '') { @(& $hit $v).Count | Should -Be 0 -Because "'$v'" }
    }
}
