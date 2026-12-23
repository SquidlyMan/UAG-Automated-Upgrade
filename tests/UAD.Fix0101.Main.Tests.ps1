# UAG-Automated-Deploy.ps1 0.10.1: the dispatch, -Resume, the
# guided walk and the help page: every recorded parameter comes back on a
# resume, a resume contradicting its run is refused, the second command line
# of a guided dry run, no console and a child prompt, the notes on ignored
# switches, the exit codes, the Verify walk, the Intelligence files on a
# resume, the old VM of an in-place resume, the Browse window. Stubs stand in
# for every web cmdlet and every tool; nothing reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0101-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    # The stub prelude of the end-to-end tests, taken from their file so the
    # two stay one: the appliances, the vCenter and its Web Services endpoint.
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
    $script:Agg1 = $agg1
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:Ova = Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText($script:Ova, '')
    $script:PwD = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); $uem = @{ AirwatchTunnelGateway = (ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force) }'
    $script:Prelude = $script:BasePrelude + "`n`$global:FakePkg = '$($script:Pkg)'`n" + $script:PwD + "`n"
    # INIs: a complete one at the stub's uag1 addresses, one without a source, one without source and target.
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $full = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    $script:FullIni = $full
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'newA.ini'), $full.Replace('%NAME%', 'UAGANEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'newC.ini'), (($full.Replace('%NAME%', 'UAGBNEW').Replace('%IP0%', '192.0.2.31').Replace('%IP1%', '198.51.100.31') -split "`n") | Where-Object { $_ -notmatch '^source=' }) -join "`n")
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'nosrc.ini'), (($full.Replace('%NAME%', 'UAGANEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30') -split "`n") | Where-Object { $_ -notmatch '^(source|target)=' }) -join "`n")
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'snmp.ini'), $full.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50').Replace('sshEnabled=true', "sshEnabled=true`nsnmpEnabled=true") + "`n[SnmpSettings]`nversion=V1_V2C`n")
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'samladmin.ini'), $full.Replace('%NAME%', 'UAGANEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30') + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test/metadata`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag2-adm.example.test,UAG5,Prod,9443,newA.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'mixed.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newA.ini,Y`nuag6.example.test,UAG6,Prod,9443,newC.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'nosrc.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,nosrc.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'complete.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newA.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'snmp.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,snmp.ini,Y,UAG5`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'saml.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,samladmin.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'empty.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n,,,,,`n")
    $script:DArgs = "-IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1"
    $script:Apply = "-Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-UagResumeRestore: the table of the parameters a resume takes back' {
    It 'takes back the switches, texts and numbers of the mode, never a parameter given again, never another mode''s' {
        $rec = [pscustomobject]@{ ClearQuiesceMode = $true; AllowCrossAppliance = $true; NoIni = $true; ContinueOnError = $true; SettleTimeoutMinutes = 3; JsonFolder = '/data/json'; FromRun = ''
                                  TimeoutSec = 60; SkipCertificateCheck = $false; AuditLog = '/logs/a.log'; Only = @('UAG1'); InPlace = $true }
        $cur = @{ TimeoutSec = 120; SettleTimeoutMinutes = 10 }
        $r = @(Get-UagResumeRestore -Mode Import -Recorded $rec -Bound @('Resume', 'Apply', 'ContinueOnError') -Current $cur)
        $names = @($r | ForEach-Object Name)
        $names | Should -Contain 'ClearQuiesceMode'
        $names | Should -Contain 'AllowCrossAppliance'
        $names | Should -Contain 'JsonFolder'
        $names | Should -Contain 'SettleTimeoutMinutes'
        $names | Should -Contain 'TimeoutSec'
        $names | Should -Contain 'AuditLog'
        $names | Should -Contain 'Only'
        $names | Should -Not -Contain 'ContinueOnError' -Because 'given again on the resume'
        $names | Should -Not -Contain 'NoIni' -Because 'an Export switch'
        $names | Should -Not -Contain 'InPlace' -Because 'a Cycle switch'
        $names | Should -Not -Contain 'SkipCertificateCheck' -Because 'recorded off'
        $names | Should -Not -Contain 'FromRun' -Because 'empty'
        ($r | Where-Object Name -eq 'ClearQuiesceMode').Value | Should -BeOfType [System.Management.Automation.SwitchParameter]
        ($r | Where-Object Name -eq 'SettleTimeoutMinutes').Shown | Should -Be '-SettleTimeoutMinutes 3'
        ($r | Where-Object Name -eq 'Only').Value | Should -Be @('UAG1')
    }
    It 'leaves both import sources alone when the resume gives one, a value equal to the one in effect, a number below its floor, a path not on this machine and a value outside its list' {
        $rec = [pscustomobject]@{ FromRun = '/runs/a'; JsonFolder = '/data/json' }
        @(Get-UagResumeRestore -Mode Import -Recorded $rec -Bound @('JsonFolder')).Count | Should -Be 0
        $rec2 = [pscustomobject]@{ TimeoutSec = 120; CutoverWaitSeconds = 10; OvfToolPath = (Join-Path $script:Work 'no-such-ovftool'); TailOrder = 'Sideways'; ShutdownWaitSeconds = 60 }
        $r = @(Get-UagResumeRestore -Mode Cycle -Recorded $rec2 -Current @{ TimeoutSec = 120; ShutdownWaitSeconds = 180 })
        @($r | ForEach-Object Name) | Should -Be @('ShutdownWaitSeconds')
        @(Get-UagResumeRestore -Mode Export -Recorded $null).Count | Should -Be 0
    }
    It 'hides the user information of a URL in the note' {
        $r = @(Get-UagResumeRestore -Mode Deploy -Recorded ([pscustomobject]@{ OvaPath = 'https://u:p@files.example.test/uag.ova' }))
        $r[0].Shown | Should -Not -Match 'u:p@'
        $r[0].Value | Should -Be 'https://u:p@files.example.test/uag.ova'
    }
}

Describe 'The second command line after a guided dry run' {
    It 'adds -OvaPath only when every row took its source from the answer, and says so when not' {
        $ctx = @{ Answers = @{ OvaPath = '/ova/old.ova' } }
        $fromAnswer = [pscustomobject]@{ Name = 'UAG6'; Prepared = [pscustomobject]@{ Fills = @([pscustomobject]@{ Section = 'General'; Key = 'source'; Origin = 'the OVA question' }) } }
        $own = [pscustomobject]@{ Name = 'UAG5'; Prepared = [pscustomobject]@{ Fills = @() } }
        $mixed = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context $ctx -Plans @($own, $fromAnswer)
        @($mixed.Added) | Should -Not -Contain '-OvaPath'
        $mixed.Parameters.Contains('OvaPath') | Should -BeFalse
        @($mixed.StillAsked) | Should -Be @('the OVA')
        (Flat $mixed.Notes) | Should -Match '-OvaPath is not in the line: the OVA answered serves only the rows without a source of their own \(UAG6\).*\(UAG5\)\. A repeat of the line asks the OVA question again\.'
        $all = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context $ctx -Plans @($fromAnswer)
        @($all.Added) | Should -Be @('-OvaPath')
        $all.Parameters['OvaPath'] | Should -Be '/ova/old.ova'
        @($all.StillAsked).Count | Should -Be 0
    }
    It 'turns the Intelligence answers into the table, -NoIntelligence or both, and the table is printed as a literal' {
        $ctx = @{ Answers = @{ Intelligence = @{ wsi1 = @{ File = '/creds/wsi1.json'; Row = 'UAG5'; Name = 'wsi1' }; wsi2 = @{ File = ''; Row = 'UAG5'; Name = 'wsi2' } } } }
        $r = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context $ctx -Plans @()
        @($r.Added) | Should -Be @('-IntelligenceCredentials', '-NoIntelligence')
        (Flat $r.Notes) | Should -Match 'names the files answered \(wsi1\); -NoIntelligence leaves out the sections of the names answered no \(wsi2\)'
        $cl = Get-UagGuideCommandLine -Parameters $r.Parameters -ScriptName './UAG-Automated-Deploy.ps1'
        $cl.CommandLine | Should -Match ([regex]::Escape("-IntelligenceCredentials @{ 'wsi1' = '/creds/wsi1.json' } -NoIntelligence"))
        @($cl.Omitted) | Should -Not -Contain '-IntelligenceCredentials'
        # The literal reads back as the table.
        $ast = [System.Management.Automation.Language.Parser]::ParseInput(($cl.CommandLine -replace '^.*-IntelligenceCredentials ', '' -replace ' -NoIntelligence$', ''), [ref]$null, [ref]$null)
        $ast.Find({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] }, $true) | Should -Not -BeNullOrEmpty
        $none = Get-UagGuideParametersAfterDryRun -Parameters ([ordered]@{ Mode = 'Deploy' }) -Context @{ Answers = @{ Intelligence = @{ wsi2 = @{ File = ''; Row = 'UAG5'; Name = 'wsi2' } } } }
        @($none.Added) | Should -Be @('-NoIntelligence')
    }
    It 'never prints a table holding a user name or a password before a host, and quotes a quote' {
        ConvertTo-UagGuideTableLiteral -Table @{ a = "/x/it's.json" } | Should -Be "@{ 'a' = '/x/it''s.json' }"
        ConvertTo-UagGuideTableLiteral -Table @{ a = 'https://u:p@h/x' } | Should -Be ''
        $cl = Get-UagGuideCommandLine -Parameters ([ordered]@{ IntelligenceCredentials = @{ a = 'https://u:p@h/x' } }) -ScriptName './x.ps1'
        $cl.CommandLine | Should -Not -Match 'u:p'
        @($cl.Omitted) | Should -Contain '-IntelligenceCredentials'
    }
    It 'leaves out a value whose password holds a quote or a blank, and quotes the script path like any argument' {
        $cl = Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Deploy'; OvaPath = "https://svc:Pa'ss w0rd@files.example.test/uag.ova" }) -ScriptName './x.ps1'
        $cl.CommandLine | Should -Not -Match 'Pa|w0rd'
        @($cl.Omitted) | Should -Contain '-OvaPath'
        $t = Get-UagGuideCommandLine -Parameters ([ordered]@{ IntelligenceCredentials = @{ a = "https://u:p'q r@h.example.test/x" } }) -ScriptName './x.ps1'
        $t.CommandLine | Should -Not -Match "p'q"
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export' }) -ScriptName '/opt/uag tools/UAG-Automated-Deploy.ps1').CommandLine | Should -Be "& '/opt/uag tools/UAG-Automated-Deploy.ps1' -Mode Export"
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export' }) -ScriptName "/opt/admin$([char]0x2019)s/x.ps1").CommandLine | Should -Be "& '/opt/admin$([char]0x2019)$([char]0x2019)s/x.ps1' -Mode Export"
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export' }) -ScriptName './x.ps1').CommandLine | Should -Be './x.ps1 -Mode Export'
    }
}

Describe 'The guided walk for Verify asks for the INI folder' {
    It 'asks it when a selected row names an IniFile, and not when none does' {
        $wb = Join-Path $script:Work 'verify.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,newA.ini,Y`nuag2-adm.example.test,UAG2,Prod,9443,,Y`n")
        $script:Answers = [System.Collections.Generic.Queue[object]]::new()
        function Read-Host { param([switch]$AsSecureString) if ($script:Answers.Count -eq 0) { return $null }; return $script:Answers.Dequeue() }
        foreach ($x in @('UAG1', $script:IniDir)) { $script:Answers.Enqueue($x) }
        $out = . { $script:w = Invoke-UagGuidedWalk -Given @{ Mode = 'Verify'; Workbook = $wb; OutputRoot = $script:Work } } 6>&1 | ForEach-Object { "$_" }
        (Flat $out) | Should -Match 'Folder of the INI files the workbook names'
        $script:w.Answers['IniFolder'] | Should -Be $script:IniDir
        @($script:w.Parameters.Keys) | Should -Contain 'IniFolder'
        foreach ($x in @('UAG2')) { $script:Answers.Enqueue($x) }
        $out2 = . { $script:w2 = Invoke-UagGuidedWalk -Given @{ Mode = 'Verify'; Workbook = $wb; OutputRoot = $script:Work } } 6>&1 | ForEach-Object { "$_" }
        (Flat $out2) | Should -Not -Match 'Folder of the INI files'
        $script:w2.Answers.Contains('IniFolder') | Should -BeFalse
    }
}

Describe 'The Browse window' {
    BeforeAll {
        $script:SavedDisplay = $env:DISPLAY; $script:SavedWayland = $env:WAYLAND_DISPLAY; $script:SavedSshC = $env:SSH_CONNECTION; $script:SavedSshT = $env:SSH_TTY
        $script:Started = [System.Collections.Generic.List[string]]::new()
    }
    AfterAll { $env:DISPLAY = $script:SavedDisplay; $env:WAYLAND_DISPLAY = $script:SavedWayland; $env:SSH_CONNECTION = $script:SavedSshC; $env:SSH_TTY = $script:SavedSshT }
    It 'Linux with no display: Show-UiBrowseDialog under its real name refuses with one note and starts no process' -Skip:(-not $IsLinux) {
        $env:DISPLAY = ''; $env:WAYLAND_DISPLAY = ''
        function zenity { $script:Started.Add('zenity'); '/picked' }
        function Invoke-UiBrowseTool { param($Command, $Arguments, $TimeoutSeconds) $script:Started.Add("tool $($Command.Name)"); return [pscustomobject]@{ Output = '/picked'; Error = ''; ExitCode = 0 } }
        $out = . { $script:b = Show-UiBrowseDialog -Kind File -Title 'OVA' } 6>&1 | ForEach-Object { "$_" }
        $script:b | Should -BeNullOrEmpty
        (Flat $out) | Should -Be '[note] No Browse window: this session has no desktop display. Type the path instead.'
        $script:Started.Count | Should -Be 0
    }
    It 'macOS over SSH: no dialog is started' {
        $env:SSH_CONNECTION = '192.0.2.9 50000 192.0.2.10 22'
        function osascript { $script:Started.Add('osascript'); '/picked' }
        { Show-UiBrowseMac -Kind File -Title 'Workbook' } | Should -Throw '*runs over SSH*'
        $env:SSH_CONNECTION = ''; $env:SSH_TTY = '/dev/ttys001'
        { Show-UiBrowseMac -Kind File -Title 'Workbook' } | Should -Throw '*runs over SSH*'
        $env:SSH_TTY = ''
        $script:Started | Should -Not -Contain 'osascript'
    }
    It 'a dialog program which never answers is stopped after its timeout' -Skip:$IsWindows {
        $sleep = Get-Command -Name sleep -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $sleep) { Set-ItResult -Skipped -Because 'no sleep program'; return }
        $t = [Diagnostics.Stopwatch]::StartNew()
        { Invoke-UiBrowseTool -Command $sleep -Arguments @('30') -TimeoutSeconds 1 } | Should -Throw '*no answer within 1 s*'
        $t.Elapsed.TotalSeconds | Should -BeLessThan 15
        $r = Invoke-UiBrowseTool -Command (Get-Command -Name echo -CommandType Application | Select-Object -First 1) -Arguments @('/data/x.ova') -TimeoutSeconds 5
        $r.Output | Should -Be '/data/x.ova'; $r.ExitCode | Should -Be 0
    }
    It 'Windows: a typed %VARIABLE% is expanded' -Skip:(-not $IsWindows) {
        Get-UiFullPath -Text '%TEMP%\x.ova' | Should -Be ([IO.Path]::GetFullPath((Join-Path $env:TEMP 'x.ova')))
    }
}

Describe 'UAG-Automated-Deploy.ps1 -Resume takes the run''s parameters back and refuses a contradiction' {
    It 'an Import resume keeps -ClearQuiesceMode: the appliance imported on the resume is not quiesced' {
        $jq = Join-Path $script:Work 'jq'; $null = New-Item -ItemType Directory -Path $jq -Force
        $o = $script:Agg1 | ConvertFrom-Json -Depth 100; $o.systemSettings.quiesceMode = $true
        foreach ($n in 'UAG1', 'UAGF') { [IO.File]::WriteAllText((Join-Path $jq "$n.json"), ($o | ConvertTo-Json -Depth 100)) }
        [IO.File]::WriteAllText((Join-Path $script:Work 'imp.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,Order`nuag2-adm.example.test,UAGF,Prod,9443,,Y,1`nuag1-adm.example.test,UAG1,Prod,9443,,Y,2`n")
        $out = Join-Path $script:Work 'out-imp'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Import -Workbook '$($script:Work)/imp.csv' -JsonFolder '$jq' -OutputRoot '$out' -Credential `$global:Cred -ClearQuiesceMode -AllowCrossAppliance -SettleTimeoutMinutes 0 -Apply -Force" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 1 -Because 'UAGF answers a redirect and the run stops there'
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Only UAG1 -Credential `$global:Cred -Apply -Force; Save-StubStore '$($script:Work)/store-imp.json'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $flat = Flat $r2.Lines
        $flat | Should -Match '\[resume\] from the run, not given again: .*-AllowCrossAppliance, -ClearQuiesceMode, -SettleTimeoutMinutes 0'
        $flat | Should -Match 'quiesceMode set to false in the body \(-ClearQuiesceMode\)'
        $flat | Should -Not -Match 'Pass -ClearQuiesceMode'
        ((Get-Content (Join-Path $script:Work 'store-imp.json') -Raw | ConvertFrom-Json).uag1 | ConvertFrom-Json).systemSettings.quiesceMode | Should -BeFalse
    }
    It 'refuses a cycle resume giving -InPlace, -ImportAfterDeploy:$false, another workbook, a changed Fqdn or -Only naming a row the run never had; the same workbook under another path is a note' {
        $wb = Join-Path $script:Work 'cyc.csv'; Copy-Item (Join-Path $script:Work 'one.csv') $wb
        $out = Join-Path $script:Work 'out-cyc'
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Cycle -Workbook '$wb' $($script:DArgs) -OutputRoot '$out' -VCenterCredential `$vc -Credential `$global:Cred -ImportAfterDeploy $($script:Apply)" -WorkingDirectory $script:Work
        $r0.ExitCode | Should -Be 1 -Because 'the export of the old appliance answers a redirect'
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $res = "-Credential `$global:Cred -VCenterCredential `$vc $($script:Apply)"
        $ra = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -InPlace $res" -WorkingDirectory $script:Work
        $ra.ExitCode | Should -Be 1
        (Flat $ra.Lines) | Should -Match '-Resume: -InPlace \(the run was started without it\) contradicts the run being resumed.*Nothing was done\.'
        $rb = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -ImportAfterDeploy:`$false $res" -WorkingDirectory $script:Work
        $rb.ExitCode | Should -Be 1
        (Flat $rb.Lines) | Should -Match '-ImportAfterDeploy:\$false \(the run was started with it\) contradicts'
        $other = Join-Path $script:Work 'cyc-other.csv'
        [IO.File]::WriteAllText($other, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag2-adm.example.test,UAG5,Prod,9443,newA.ini,Y`nuag6.example.test,UAG6,Prod,9443,newC.ini,N`n")
        $rc = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Workbook '$other' $res" -WorkingDirectory $script:Work
        $rc.ExitCode | Should -Be 1
        (Flat $rc.Lines) | Should -Match 'is not the workbook of the run being resumed .* and its content differs\..*Nothing was done\.'
        $moved = Join-Path $script:Work 'moved'; $null = New-Item -ItemType Directory -Path $moved -Force
        Copy-Item $wb (Join-Path $moved 'cyc.csv')
        $rd = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Workbook '$moved/cyc.csv' $res" -WorkingDirectory $script:Work
        (Flat $rd.Lines) | Should -Match "\[note\] -Workbook: another path with the content of the run's workbook \(moved or copied\)"
        (Flat $rd.Lines) | Should -Match '\[resume\] from the run, not given again: .*-ImportAfterDeploy' -Because 'the cycle switches come back from the table'
        $re = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Only NOPE $res" -WorkingDirectory $script:Work
        $re.ExitCode | Should -Be 1
        (Flat $re.Lines) | Should -Match '-Only NOPE: names no row of the run being resumed \(its rows: UAG5\)'
        [IO.File]::WriteAllText($wb, ([IO.File]::ReadAllText($wb)).Replace('uag2-adm.example.test', 'uag9-adm.example.test'))
        $rf = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' $res" -WorkingDirectory $script:Work
        $rf.ExitCode | Should -Be 1
        (Flat $rf.Lines) | Should -Match 'Fqdn uag9-adm\.example\.test is not the appliance of this row in the run being resumed \(uag2-adm\.example\.test\)'
        (Flat $rf.Lines) | Should -Match 'validation error\(s\) against the run being resumed\. Nothing was done\.'
    }
    It 'keeps the Workspace ONE Intelligence files on a resume: no section left out, the name and path in the manifest, the file never copied; a moved file names the manifest' {
        $iniDir = Join-Path $script:Work 'intel-ini'; $null = New-Item -ItemType Directory -Path $iniDir -Force
        [IO.File]::WriteAllText((Join-Path $iniDir 'intel.ini'), $script:FullIni.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30') + "`n[WorkspaceOneIntelligenceDataSettings]`nname=intel1`nenabled=true`n")
        $cred = Join-Path $script:Work 'intel-cred.json'
        [IO.File]::WriteAllText($cred, '{"content":"SentinelIntel0101-never-read"}')
        [IO.File]::WriteAllText((Join-Path $script:Work 'intel.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG3,Prod,9443,intel.ini,Y,UAG3DEPLOY`n")
        $out = Join-Path $script:Work 'out-intel'
        $pre = $script:Prelude + "`$global:Live['stats1'] = `$global:Live['stats4']`n"
        $args1 = "-Mode Deploy -Workbook '$($script:Work)/intel.csv' -IniFolder '$iniDir' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out' -VCenterCredential `$vc"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "$args1 -IntelligenceCredentials @{ intel1 = '$cred' } $($script:Apply)" -WorkingDirectory $script:Work
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $run | Should -Not -BeNullOrEmpty -Because $r1.Output
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Resume '$run' -NoGuide -VCenterCredential `$vc $($script:Apply)" -WorkingDirectory $script:Work
        $flat = Flat $r2.Lines
        $flat | Should -Match '\[resume\] from the run, not given again: .*-IntelligenceCredentials \(the files of intel1\)'
        $flat | Should -Not -Match 'is left out of the prepared INI'
        $flat | Should -Not -Match "names the Workspace ONE Intelligence settings 'intel1'"
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        [string]$m.parameters.IntelligenceCredentials.intel1 | Should -Be ([IO.Path]::GetFullPath($cred))
        foreach ($f in (Get-ChildItem $run -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'SentinelIntel0101' -SimpleMatch -Quiet) | Should -BeFalse -Because "the credentials file is never copied ($($f.FullName))" }
        Move-Item $cred "$cred.moved"
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Resume '$run' -NoGuide -VCenterCredential `$vc $($script:Apply)" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        (Flat $r3.Lines) | Should -Match 'the Workspace ONE Intelligence credentials files recorded in the manifest of the run being resumed \([^)]*manifest\.json\) cannot be used'
    }
}

Describe 'UAG-Automated-Deploy.ps1 with no console and a child prompt' {
    It 'an in-place apply is refused before anything is shut down; the dry run warns' {
        $out = Join-Path $script:Work 'out-snmp'
        $args1 = "-Mode Cycle -InPlace -Workbook '$($script:Work)/snmp.csv' $($script:DArgs) -OutputRoot '$out' -VCenterCredential `$vc -Credential `$global:Cred"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$args1; `$global:Calls | Out-File '$($script:Work)/calls-snmp0.txt'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Match '\[warn\] \[snmp\.ini\] the child would ask for SNMP v1/v2c community name, and this session has no console to answer at \(in place the old appliance would be shut down first\).*an apply without a console is refused\.'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$args1 $($script:Apply); `$global:Calls | Out-File '$($script:Work)/calls-snmp.txt'; `$global:Power | ConvertTo-Json | Out-File '$($script:Work)/power-snmp.json'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 1
        (Flat $r2.Lines) | Should -Match 'pre-deployment error\(s\): a child prompt with no console to answer it\. Nothing was deployed\.'
        $calls = Get-Content (Join-Path $script:Work 'calls-snmp.txt')
        @($calls | Where-Object { $_ -match 'power|/config/settings' }).Count | Should -Be 0 -Because 'nothing was exported or shut down'
        (Get-Content (Join-Path $script:Work 'power-snmp.json') -Raw | ConvertFrom-Json).'vm-5' | Should -Be 'POWERED_ON'
        Test-Path (Join-Path $out 'runs') | Should -BeFalse
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$out' -VCenterCredential `$vc -OvfToolPrompts -Apply -Force -RootPassword `$root -AdminPassword `$admin" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1
        (Flat $r3.Lines) | Should -Match 'the vCenter password \(-OvfToolPrompts: ovftool asks in this console\)'
    }
    It 'a resume which launches no child is not refused for a prompt its INI predicts' {
        $iniDir = Join-Path $script:Work 'ini-r'; $null = New-Item -ItemType Directory -Path $iniDir -Force
        $plain = $script:FullIni.Replace('%NAME%', 'UAGANEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30')
        [IO.File]::WriteAllText((Join-Path $iniDir 'r.ini'), $plain)
        [IO.File]::WriteAllText((Join-Path $script:Work 'r.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,r.ini,Y`n")
        $out = Join-Path $script:Work 'out-r'
        $d = "-IniFolder '$iniDir' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/r.csv' $d -OutputRoot '$out' -VCenterCredential `$vc $($script:Apply)" -WorkingDirectory $script:Work
        (Flat $r1.Lines) | Should -Match 'UAG5 uag1-adm\.example\.test deploy ok' -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        # The INI now predicts the SNMP question; the row is deployed, so the resume starts no child and nothing is asked.
        [IO.File]::WriteAllText((Join-Path $iniDir 'r.ini'), $plain.Replace('sshEnabled=true', "sshEnabled=true`nsnmpEnabled=true") + "`n[SnmpSettings]`nversion=V1_V2C`n")
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -VCenterCredential `$vc $($script:Apply)" -WorkingDirectory $script:Work
        $flat = Flat $r2.Lines
        $flat | Should -Not -Match 'a child prompt with no console'
        $flat | Should -Not -Match 'Pre-deployment checks failed'
        $flat | Should -Match 'UAG5 uag1-adm\.example\.test verify' -Because 'the deployed row is verified again'
    }
}

Describe 'UAG-Automated-Deploy.ps1 notes, exit codes and the help page' {
    It 'names what each mode ignores, once' {
        $d = "-Mode Deploy -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-n' -VCenterCredential `$vc"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$d -Credential `$global:Cred -SecretName vault1 -NoIntelligence -IntelligenceCredentials @{ x = '$($script:Ova)' } -Browser chrome -WorksheetName Sheet9" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $f = Flat $r.Lines
        $f | Should -Match '\[ignored\] -Credential, -SecretName: Deploy verifies with the admin password of the deploy\.'
        $f | Should -Not -Match '-Credential was given and wins'
        $f | Should -Match '\[note\] -NoIntelligence with -IntelligenceCredentials: the table wins for the names it holds \(x\)'
        $f | Should -Match '\[ignored\] -Browser: no selected row uses AuthMode SAML, and no INI turns admin SAML on\.'
        $f | Should -Match '\[ignored\] -WorksheetName: a \.csv workbook has no sheets\.'
        $rs = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/saml.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-n' -VCenterCredential `$vc -Browser chrome" -WorkingDirectory $script:Work
        (Flat $rs.Lines) | Should -Not -Match '\[ignored\] -Browser' -Because 'the INI turns admin SAML on: the verification is a browser login'
        $rv = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Verify -Workbook '$($script:Work)/complete.csv' -OutputRoot '$($script:Work)/out-n' -NoVCenterCheck -VCenterCredential `$vc -VerifyVCenterCertificate -Credential `$global:Cred -Only NOPE" -WorkingDirectory $script:Work
        $rv.ExitCode | Should -Be 2
        (Flat $rv.Lines) | Should -Match '\[ignored\] -VCenterCredential: -NoVCenterCheck skips check 1'
        (Flat $rv.Lines) | Should -Match '\[ignored\] -VerifyVCenterCertificate: -NoVCenterCheck makes no vCenter call\.'
        $ri = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Import -Workbook '$($script:Work)/complete.csv' -JsonFolder '$($script:Work)' -OutputRoot '$($script:Work)/out-n' -ThrottleLimit 2 -Redact" -WorkingDirectory $script:Work
        $fi = Flat $ri.Lines
        $fi | Should -Match '\[ignored\] -ThrottleLimit: Import changes one appliance at a time\.'
        ([regex]::Matches($fi, '-Redact')).Count | Should -Be 1 -Because 'one note names -Redact'
        $rc = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Cycle -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-n' -VCenterCredential `$vc -Redact" -WorkingDirectory $script:Work
        ([regex]::Matches((Flat $rc.Lines), '\[ignored\][^\[]*-Redact')).Count | Should -Be 1
    }
    It 'exits 2 for a workbook with no filled row and for a canceled confirmation phrase' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/empty.csv' -OutputRoot '$($script:Work)/out-e'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2
        (Flat $r.Lines) | Should -Match "No row with an Fqdn in '.*empty\.csv'\. Nothing to do\."
        $jq = Join-Path $script:Work 'jqc'; $null = New-Item -ItemType Directory -Path $jq -Force
        [IO.File]::WriteAllText((Join-Path $jq 'UAG5.json'), $script:Agg1)
        $c = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Mode Import -Workbook '$($script:Work)/complete.csv' -JsonFolder '$jq' -OutputRoot '$($script:Work)/out-e' -Credential `$global:Cred -Apply -NoGuide" -Answers @('import 1') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 2
        $c.Flat | Should -Match 'Canceled\. Nothing was sent\.'
    }
    It 'the help page: exit code 2 for a cancel, the modes of the parameters, the network keys, the second command line, the resume, the date' {
        $h = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help'
        @($h.Lines | Where-Object { $_.Length -gt 78 }).Count | Should -Be 0
        $f = Flat $h.Lines
        $f | Should -Match 'or the confirmation phrase was not typed \(canceled, nothing changed\)'
        $f | Should -Match '-IniFolder <folder> Verify, Deploy and Cycle'
        $f | Should -Match '-ExpectRelease <YY\.MM\[\.P\]> Verify, Deploy and Cycle'
        $f | Should -Match '-NoVCenterCheck Verify, Deploy and Cycle'
        $f | Should -Match '-VerifyPollSeconds <n> Verify, Deploy and Cycle'
        $f | Should -Match '-AllowOverwrite Deploy and Cycle'
        $f | Should -Match 'Only rows whose Name, Fqdn, IniFile or IniFile name without its extension is listed'
        $f | Should -Match 'A network key not found is a warning side by side'
        $f | Should -Not -Match 'a key not found stays an error'
        $f | Should -Match 'With the answers of the dry run'
        $f | Should -Match 'Since 0\.10\.1 every parameter the manifest recorded comes back'
        $f | Should -Match 'bounds the wait for the old appliance''s admin API after a restore'
        $f | Should -Not -Match 'Cancelled'
        # The notes of the comment-based help: the head of the assembled script (a built package ships no part file).
        # The date of the release is read once, from the head, and the ABOUT line of the help must carry the same
        # one. The version is read from the script as well, so a release moves no pin here.
        $text = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
        $head = ($text -split "`n" | Select-Object -First 60) -join "`n"
        $version = [regex]::Match($text, "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value
        $version | Should -Not -BeNullOrEmpty
        $release = [regex]::Match($head, ('Version ' + [regex]::Escape($version) + ' \((\d{4}-\d\d-\d\d)\)'))
        $release.Success | Should -BeTrue -Because 'the head of the script names the version with the date of its release'
        $f | Should -Match ([regex]::Escape($release.Value + '. The one-script successor')) -Because "the ABOUT line of the help and the head of the script name one date ($($release.Groups[1].Value))"
    }
}

Describe 'UAG-Automated-Deploy.ps1 guided dry run on a console: the second command line' {
    It 'prints the line again with -OvaPath and -VCenter host[:port] when every row lacked them, with no secret; a mixed workbook keeps -OvaPath out; nothing answered, no second line' {
        $out = Join-Path $script:Work 'out-g'
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Guide -NoAddressProbe -VCenterCredential `$vc -PackageRelease 26.09" `
                -Answers @('Deploy', "$($script:Work)/nosrc.csv", $out, "$($script:Pkg)/uagdeploy.ps1", '', $script:IniDir, $script:Ova, 'vcenter.example.test', 'y', '', 'no') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'With the answers of the dry run \(-OvaPath, -VCenter\)'
        $after = $r.Flat.Substring($r.Flat.IndexOf('With the answers of the dry run'))
        $after | Should -Match ('-OvaPath ''?' + [regex]::Escape($script:Ova) + '''?') -Because 'a path holding a blank is printed in quotes'
        $after | Should -Match '-VCenter vcenter\.example\.test'
        $r.Output | Should -Not -Match 'VcPw1234|Root1234|Sup3rSecretPw'
        $r2 = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Guide -NoAddressProbe -VCenterCredential `$vc -PackageRelease 26.09" `
                -Answers @('Deploy', "$($script:Work)/mixed.csv", $out, "$($script:Pkg)/uagdeploy.ps1", '', $script:IniDir, '', $script:Ova, 'no') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $r2.Flat | Should -Not -Match 'With the answers of the dry run'
        $r2.Flat | Should -Match '\[note\] -OvaPath is not in the line: the OVA answered serves only the rows without a source of their own \(UAG6\)'
        $r3 = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Guide -NoAddressProbe -VCenterCredential `$vc -PackageRelease 26.09" `
                -Answers @('Deploy', "$($script:Work)/complete.csv", $out, "$($script:Pkg)/uagdeploy.ps1", '', $script:IniDir, 'no') -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        $r3.Flat | Should -Match 'To repeat this run without questions:'
        $r3.Flat | Should -Not -Match 'With the answers of the dry run'
    }
}

Describe 'UAG-Automated-Deploy.ps1 in-place resume after the export: a powered-off old VM is this run''s' {
    It 'the pre-flight of the resume accepts the old VM powered off once the export is done' {
        $iniDir = Join-Path $script:Work 'iini'; $null = New-Item -ItemType Directory -Path $iniDir -Force
        [IO.File]::WriteAllText((Join-Path $iniDir 'inplace5.ini'), $script:FullIni.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'inplace.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,UAG5`n")
        $out = Join-Path $script:Work 'out-c7'
        $args1 = "-Mode Cycle -InPlace -Workbook '$($script:Work)/inplace.csv' -IniFolder '$iniDir' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -OutputRoot '$out' -VCenterCredential `$vc -Credential `$global:Cred -ShutdownWaitSeconds 30 $($script:Apply)"
        # The guest shutdown is refused and nobody may answer the question: the row fails at its shutdown, after its export.
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`$global:RefuseGuest = 400`n") -Arguments $args1 -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 1 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs'))[0].FullName
        $st = Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json
        $st.steps.export.result | Should -Be 'ok'
        $st.steps.shutdown.result | Should -Be 'failed'
        # The VM went off afterwards (the guest finished, or an operator stopped it): the resume's pre-flight accepts it.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:Prelude + "`$global:Power['vm-5'] = 'POWERED_OFF'`n") -Arguments "-Resume '$run' -VCenterCredential `$vc -Credential `$global:Cred $($script:Apply)" -WorkingDirectory $script:Work
        $f = Flat $r2.Lines
        $f | Should -Not -Match 'the export needs it running'
        $f | Should -Match "the appliance being replaced: VM 'UAG5' is POWERED_OFF \(its export, or its shutdown, is done earlier in this run; nothing needs it running\)"
    }
}
