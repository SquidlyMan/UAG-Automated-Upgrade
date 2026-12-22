# UAG-Automated-Deploy.ps1 0.11.6: the run folders an INI comes from, the
# warnings around the INIs and the health URL.
# 1. A row with no baseline took the newest export of any run folder, a
#    -Redact or -AdminUIINI export included; the manifest of each run folder
#    is read now. An export which did not complete is passed over too.
# 2. An unattended Deploy of INIs turning admin SAML on deploys, then stops
#    at every verification; the dry run says so up front.
# 3. A cycle row booting in service takes traffic before its checks and its
#    import; the dry run says so.
# 4. A cycle row whose old appliance signs in with JWT or Basic while its
#    INI turns admin SAML on: a warning, and with no console the warning once
#    more before the first block; no refusal: the administrator chooses.
# 5. A cycle probed /favicon.ico whatever healthCheckUrl the appliances
#    hold; it reads the setting now, the new appliance live and the old one
#    from its export of the run.
# Every web cmdlet is a stub or throws; nothing reaches a network, and the
# runs in a child process carry a prelude in which any web call throws.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    # No request of this file leaves the process: a call nobody stubbed fails loudly.
    function Invoke-WebRequest { throw 'STUB: no network in this test' }
    function Invoke-RestMethod { throw 'STUB: no network in this test' }
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116r-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $script:GoodText = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    $script:SamlOn = "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n"
    # One INI per appliance n: its own VM name and addresses; -Quiesced boots it quiesced, -Saml turns admin SAML on.
    function Write-TestIni([string]$Leaf, [int]$N, [switch]$Quiesced, [switch]$Saml) {
        $t = $script:GoodText.Replace('name=UAG1', "name=UAG$N").Replace('ip0=192.0.2.10', "ip0=192.0.2.1$N").Replace('ip1=198.51.100.10', "ip1=198.51.100.1$N")
        # 0.11.20: the line end of the fixture as checked out (CRLF on Windows); line 3 stays quiesceMode.
        if ($Quiesced) { $t = $t -replace '(?m)^\[General\](\r?\n)', '[General]$1quiesceMode=true$1' }
        if ($Saml) { $t += $script:SamlOn }
        $p = Join-Path $script:IniDir $Leaf
        [IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))
        return $p
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'x.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    # A plan of row n from an INI of this file, as main builds it (no preparation).
    function New-TestPlan([int]$N, [string]$Leaf, [hashtable]$Over = @{}) {
        $h = @{ Line = $N + 1; Name = "UAG$N"; Fqdn = "old$N.example.test"; IniFile = $Leaf }
        foreach ($k in $Over.Keys) { $h[$k] = $Over[$k] }
        return (Get-UagDeployPlan -Row (New-Row $h) -IniPath (Join-Path $script:IniDir $Leaf) -DeployDir $script:Pkg)
    }
    # The index of the first console line matching a pattern, and the heading of the group of
    # warnings above it (the nearest line at two blanks which is no tag of its own).
    function Get-GroupHeading([string[]]$Lines, [string]$Pattern) {
        $i = -1
        for ($k = 0; $k -lt $Lines.Count; $k++) { if ($Lines[$k] -match $Pattern) { $i = $k; break } }
        if ($i -lt 0) { return $null }
        for ($j = $i - 1; $j -ge 0; $j--) { if ($Lines[$j] -match '^  [^ \[]') { return $Lines[$j].Trim() } }
        return ''
    }
    function New-Run([object[]]$Rows, [string]$Mode = 'Cycle') {
        $wb = Join-Path $script:Work 'fleet.csv'
        if (-not (Test-Path -LiteralPath $wb)) { [IO.File]::WriteAllText($wb, "Fqdn,Name`n") }
        return (Initialize-UagRun -OutputRoot (Join-Path $script:Work ('out-' + [guid]::NewGuid().ToString('n'))) -Mode $Mode -WorkbookPath $wb -Rows $Rows -Parameters @{})
    }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Texts($Items) { return @(@($Items) | ForEach-Object { "$($_.Prefix)$($_.Message)" }) }
    $null = Write-TestIni 'local1.ini' 1
    $null = Write-TestIni 'saml1.ini' 1 -Saml
    $null = Write-TestIni 'saml2.ini' 2 -Saml
    $null = Write-TestIni 'local3.ini' 3
    $null = Write-TestIni 'samlq2.ini' 2 -Saml -Quiesced
    $null = Write-TestIni 'quiet3.ini' 3 -Quiesced
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'the run-folder fallback reads the records of each run folder' {
    BeforeAll {
        $script:Ini0 = "[General]`nname=`n"
        # A run folder as the script leaves it: the manifest (-Mode and the two export switches, or
        # what -Parameters says), the state file of the row with its export step, the export INI.
        function New-RunFolder {
            param([string]$Out, [string]$Name, [string]$Mode = 'Export', [hashtable]$Parameters = @{}, [string]$ExportResult = 'ok',
                  [string]$Manifest = '', [string]$State = '', [switch]$NoManifest, [switch]$NoState, [string]$Row = 'UAG3')
            $run = Join-Path (Join-Path $Out 'runs') $Name
            $exp = Join-Path (Join-Path $run 'export') $Row
            $null = New-Item -ItemType Directory -Path $exp -Force
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            [IO.File]::WriteAllText((Join-Path $exp "$($Row.ToLowerInvariant())-adm.example.test-settings-$($Name.Substring(0, 15)).ini"), $script:Ini0)
            if ($Manifest) { [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), $Manifest) }
            elseif (-not $NoManifest) {
                $p = [ordered]@{ Mode = $Mode; Redact = $false; AdminUIINI = $false }
                foreach ($k in $Parameters.Keys) { if ($null -eq $Parameters[$k]) { $p.Remove($k) } else { $p[$k] = $Parameters[$k] } }
                [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ([ordered]@{ script = 'UAG-Automated-Deploy.ps1'; version = '0.11.5'; mode = $Mode; parameters = $p } | ConvertTo-Json -Depth 5))
            }
            if ($State) { [IO.File]::WriteAllText((Join-Path $run "state/$Row.json"), $State) }
            elseif (-not $NoState) {
                $st = [ordered]@{ name = $Row; state = $(if ($ExportResult -eq 'ok') { 'exported' } else { 'failed' }); steps = [ordered]@{ export = [ordered]@{ result = $ExportResult; at = (Get-Date).ToString('o'); detail = ''; files = @() } } }
                [IO.File]::WriteAllText((Join-Path $run "state/$Row.json"), ($st | ConvertTo-Json -Depth 6))
            }
            return $run
        }
        function New-Out { return (Join-Path $script:Work ('g7-' + [guid]::NewGuid().ToString('n'))) }
        function Verdict([string]$Run, [string]$Name = 'UAG3') { return (Get-UagRunExportVerdict -RunDir $Run -Name $Name) }
    }
    It 'uses an Export run with neither switch, and a Cycle run whatever its manifest records' {
        $out = New-Out
        $v = Verdict (New-RunFolder $out '20261120-080000-export')
        $v.Use | Should -BeTrue; $v.Mode | Should -Be 'Export'; $v.Why | Should -Be ''
        $c = Verdict (New-RunFolder $out '20261121-080000-cycle' -Mode 'Cycle' -Parameters @{ Redact = $true; AdminUIINI = $true })
        $c.Use | Should -BeTrue -Because 'a cycle exports with neither switch, whatever its command line said'
        $c.Mode | Should -Be 'Cycle'
        (Get-Command Invoke-UagCycleRow).Definition | Should -Match ([regex]::Escape('NoIni = $false; Redact = $false; AdminUIINI = $false')) -Because 'the rule on a Cycle run rests on the export context of the cycle'
    }
    It 'passes over an Export run made with -Redact, with -AdminUIINI and with both, naming the run folder' {
        $out = New-Out
        (Verdict (New-RunFolder $out '20261120-080000-export' -Parameters @{ Redact = $true })).Why | Should -BeExactly 'run folder 20261120-080000-export is passed over: its exports were made with -Redact (each secret value reads [REDACTED]), so its INIs are not fit to deploy from'
        (Verdict (New-RunFolder $out '20261121-080000-export' -Parameters @{ AdminUIINI = $true })).Why | Should -BeExactly 'run folder 20261121-080000-export is passed over: its exports were made with -AdminUIINI (the Admin UI form of the INI: empty OVF keys, values in quotes), so its INIs are not fit to deploy from'
        $both = Verdict (New-RunFolder $out '20261122-080000-export' -Parameters @{ Redact = $true; AdminUIINI = $true })
        $both.Use | Should -BeFalse
        $both.Why | Should -BeExactly 'run folder 20261122-080000-export is passed over: its exports were made with -Redact and -AdminUIINI, so its INIs are not fit to deploy from'
    }
    It 'passes over, fail safe, a run folder whose manifest cannot tell' {
        $out = New-Out
        (Verdict (New-RunFolder $out '20261120-080000-export' -NoManifest)).Why | Should -BeExactly 'run folder 20261120-080000-export is passed over: it holds no manifest.json, so how its exports were made is not known'
        foreach ($bad in '{oops', '[]', '"text"', '') {
            $n = "20261121-0800$('{0:d2}' -f [array]::IndexOf(@('{oops', '[]', '"text"', ''), $bad))-export"
            (Verdict (New-RunFolder $out $n -Manifest $(if ($bad) { $bad } else { ' ' }))).Why | Should -BeExactly "run folder $n is passed over: its manifest.json cannot be read, so how its exports were made is not known" -Because "the manifest '$bad'"
        }
        (Verdict (New-RunFolder $out '20261122-080000-export' -Manifest '{"parameters":{"Redact":false,"AdminUIINI":false}}')).Why | Should -BeExactly 'run folder 20261122-080000-export is passed over: its manifest.json records no mode or no parameters, so how its exports were made is not known'
        (Verdict (New-RunFolder $out '20261123-080000-export' -Manifest '{"mode":"Export"}')).Why | Should -BeExactly 'run folder 20261123-080000-export is passed over: its manifest.json records no mode or no parameters, so how its exports were made is not known'
        (Verdict (New-RunFolder $out '20261124-080000-export' -Parameters @{ Redact = 'false' })).Why | Should -BeExactly 'run folder 20261124-080000-export is passed over: its manifest.json does not record -Redact and -AdminUIINI as true or false, so how its exports were made is not known' -Because 'the text false is no boolean'
        (Verdict (New-RunFolder $out '20261125-080000-export' -Parameters @{ AdminUIINI = $null })).Why | Should -BeExactly 'run folder 20261125-080000-export is passed over: its manifest.json does not record -Redact and -AdminUIINI as true or false, so how its exports were made is not known' -Because 'a key missing is unknown, never false'
        (Verdict (New-RunFolder $out '20261126-080000-deploy' -Mode 'Deploy')).Why | Should -BeExactly 'run folder 20261126-080000-deploy is passed over: its manifest names the mode Deploy, which writes no export'
        # The mode read from the parameters when the top-level record lacks it.
        (Verdict (New-RunFolder $out '20261127-080000-export' -Manifest '{"parameters":{"Mode":"Export","Redact":false,"AdminUIINI":false}}')).Use | Should -BeTrue
    }
    It 'passes over a run folder whose export of the row did not complete, or whose state file cannot tell' {
        $out = New-Out
        (Verdict (New-RunFolder $out '20261120-080000-export' -ExportResult 'failed')).Why | Should -BeExactly 'run folder 20261120-080000-export is passed over: the export of UAG3 in it did not complete'
        (Verdict (New-RunFolder $out '20261121-080000-cycle' -Mode 'Cycle' -ExportResult 'failed')).Why | Should -BeExactly 'run folder 20261121-080000-cycle is passed over: the export of UAG3 in it did not complete'
        (Verdict (New-RunFolder $out '20261122-080000-export' -State '{"name":"UAG3","state":"pending","steps":{}}')).Why | Should -BeExactly 'run folder 20261122-080000-export is passed over: the export of UAG3 in it did not complete' -Because 'an interrupted export leaves no step ok'
        (Verdict (New-RunFolder $out '20261123-080000-export' -NoState)).Why | Should -BeExactly 'run folder 20261123-080000-export is passed over: it holds no state file of UAG3, so whether its export completed is not known'
        (Verdict (New-RunFolder $out '20261124-080000-export' -State '{broken')).Why | Should -BeExactly 'run folder 20261124-080000-export is passed over: the state file of UAG3 in it cannot be read, so whether its export completed is not known'
        # The manifest is judged first: a redacted run says so, whatever its state file holds.
        (Verdict (New-RunFolder $out '20261125-080000-export' -Parameters @{ Redact = $true } -ExportResult 'failed')).Why | Should -Match 'made with -Redact'
    }
    It 'passes a redacted newest run and an Admin UI run over for an older complete one, the notes newest first' {
        $out = New-Out
        $old = New-RunFolder $out '20261120-080000-export'
        $null = New-RunFolder $out '20261121-080000-export' -Parameters @{ Redact = $true }
        $null = New-RunFolder $out '20261122-080000-export' -Parameters @{ AdminUIINI = $true }
        $hit = Find-UagRunExportIni -OutputRoot $out -Name 'UAG3'
        $hit.Run | Should -Be $old
        $hit.Path | Should -Be (Find-UagExportIni -Dir (Join-Path (Join-Path $old 'export') 'UAG3'))
        @($hit.Skipped).Count | Should -Be 2
        $hit.Skipped[0] | Should -Match '^run folder 20261122-080000-export is passed over: its exports were made with -AdminUIINI'
        $hit.Skipped[1] | Should -Match '^run folder 20261121-080000-export is passed over: its exports were made with -Redact'
    }
    It 'passes a newest run with an unreadable manifest over, and a run with no export of the row is not looked at' {
        $out = New-Out
        $old = New-RunFolder $out '20261120-080000-export'
        $null = New-RunFolder $out '20261123-080000-export' -Manifest 'not json'
        # The newest folder holds the export of another row only: its records are not read for UAG3.
        $null = New-RunFolder $out '20261124-080000-export' -Row 'UAG4' -NoManifest
        $hit = Find-UagRunExportIni -OutputRoot $out -Name 'UAG3'
        $hit.Run | Should -Be $old
        @($hit.Skipped) | Should -Be @('run folder 20261123-080000-export is passed over: its manifest.json cannot be read, so how its exports were made is not known')
    }
    It 'returns an empty path and the notes when every run folder is passed over, and nothing when no run folder holds an export' {
        $out = New-Out
        $null = New-RunFolder $out '20261120-080000-export' -Parameters @{ Redact = $true }
        $hit = Find-UagRunExportIni -OutputRoot $out -Name 'UAG3'
        $hit.Path | Should -Be ''; $hit.Run | Should -Be ''
        @($hit.Skipped).Count | Should -Be 1
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG9') | Should -BeNullOrEmpty
        (Find-UagRunExportIni -OutputRoot (Join-Path $script:Work 'no-such-out') -Name 'UAG3') | Should -BeNullOrEmpty
    }
    It 'Resolve-UagRowSource: the notes of the run folders passed over first, then the note of the one used' {
        $out = New-Out
        $null = New-RunFolder $out '20261120-080000-export'
        $null = New-RunFolder $out '20261121-080000-export' -Parameters @{ Redact = $true }
        $s = Resolve-UagRowSource -Row (New-Row @{ Name = 'UAG3'; IniFile = '' }) -IniRoot $script:Work -BaselineRoot (Join-Path $out 'no-base') -OutputRoot $out -RowNames @('UAG3')
        $s.Kind | Should -Be 'run'; $s.Error | Should -Be ''
        @($s.Notes).Count | Should -Be 2
        $s.Notes[0] | Should -Match '^run folder 20261121-080000-export is passed over: its exports were made with -Redact'
        $s.Notes[1] | Should -Match '^no baseline of UAG3 yet: the newest export of a run folder is used \(.*20261120-080000-export.*\)\. -Mode Export -SaveBaseline makes an export the baseline$' -Because 'the note of the fallback is unchanged'
    }
    It 'Resolve-UagRowSource: with every run folder passed over the error counts them; with none at all the error is the one of 0.11.0' {
        $out = New-Out
        $null = New-RunFolder $out '20261120-080000-export' -ExportResult 'failed'
        $null = New-RunFolder $out '20261121-080000-export' -Parameters @{ AdminUIINI = $true }
        $s = Resolve-UagRowSource -Row (New-Row @{ Name = 'UAG3'; IniFile = '' }) -IniRoot $script:Work -BaselineRoot (Join-Path $out 'no-base') -OutputRoot $out -RowNames @('UAG3')
        $s.Kind | Should -Be 'none'
        @($s.Notes).Count | Should -Be 2
        $s.Error | Should -Match ('^IniFile is blank and no export of UAG3 fit to deploy from was found: no baseline \(.*no-base.UAG3\), and the 2 run folder\(s\) under ' + [regex]::Escape((Join-Path $out 'runs')) + ' holding an export of it were passed over \(the notes of the INI checks say why\)\. Save one with -Mode Export -SaveBaseline -Only UAG3, or name a kept INI in IniFile$')
        $none = Resolve-UagRowSource -Row (New-Row @{ Name = 'UAG7'; IniFile = '' }) -IniRoot $script:Work -BaselineRoot (Join-Path $out 'no-base') -OutputRoot $out -RowNames @('UAG7')
        $none.Error | Should -Match '^IniFile is blank and no export of UAG7 was found: no baseline \(.*UAG7\) and no export in a run folder under .*runs\. Save one with -Mode Export -SaveBaseline -Only UAG7, or name a kept INI in IniFile$'
        @($none.Notes).Count | Should -Be 0
    }
}

Describe 'End to end: the manifests real Export runs write' {
    BeforeAll {
        # The stub prelude of tests/UAD.EndToEnd.Tests.ps1, taken from its file as
        # tests/UAD.Fix0103.Records.Tests.ps1 takes it: the stub appliance uag1-adm answers an export.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $live = [ordered]@{ uag1 = (Get-FixtureText 'json/settings-uag3-full.json'); sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json')
                            stats1 = (Get-FixtureText 'xml/stats-running.xml'); chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = (@($live.Keys) | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        $script:E2EPrelude = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
        $script:G7Work = Join-Path $script:Work 'g7e2e'; $null = New-Item -ItemType Directory -Path $script:G7Work -Force
        # The row gets what the INI of an export lacks (the two override columns), so its dry run reaches a plan.
        [IO.File]::WriteAllText((Join-Path $script:G7Work 'uags.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] target,[General] ds`nuag1-adm.example.test,UAG1,Prod,9443,,Y,UAG1-NEW,vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1,Datastore1`n")
        $script:G7Out = Join-Path $script:G7Work 'out'
        $script:G7Export = "-Mode Export -Workbook '$($script:G7Work)/uags.csv' -OutputRoot '$($script:G7Out)' -Credential `$global:Cred -ThrottleLimit 1"
        $script:G7Deploy = "-Mode Deploy -Workbook '$($script:G7Work)/uags.csv' -BaselineFolder '$($script:G7Work)/no-baseline' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -OvaPath '$($script:Pkg)/euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova' -PackageRelease 26.09 -OutputRoot '$($script:G7Out)' -NoAddressProbe -NoVCenterCheck -OvfToolPrompts -NoGuide -ThrottleLimit 1"
        function Run-G7([string]$Arguments) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:E2EPrelude + "`n") -Arguments $Arguments -WorkingDirectory $script:G7Work) }
        # The two Export runs both tests read, a complete one and then one with -Redact, are made here and not
        # by the first test, so each test passes alone and one failure shows as one.
        # The run folders are named by the second they start in.
        $script:G7First = Run-G7 $script:G7Export
        [System.Threading.Thread]::Sleep(1100)
        $script:G7Second = Run-G7 "$($script:G7Export) -Redact"
        $script:G7Runs = @(Get-ChildItem (Join-Path $script:G7Out 'runs') -Directory -ErrorAction SilentlyContinue | Sort-Object Name)
    }
    It 'an Export with -Redact after a complete one: the Deploy dry run passes the redacted run over and plans from the complete one' {
        $script:G7First.ExitCode | Should -Be 0 -Because $script:G7First.Output
        $script:G7Second.ExitCode | Should -Be 0 -Because $script:G7Second.Output
        $runs = $script:G7Runs
        $runs.Count | Should -Be 2
        (Get-Content (Join-Path $runs[1].FullName 'manifest.json') -Raw | ConvertFrom-Json).parameters.Redact | Should -BeTrue
        $d = Run-G7 $script:G7Deploy
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $flat = Flat $d.Lines
        $flat | Should -Match 'DRY RUN: nothing was created' -Because 'the row is planned to the end from the INI of the complete run'
        $flat | Should -Match ([regex]::Escape("run folder $($runs[1].Name) is passed over: its exports were made with -Redact (each secret value reads [REDACTED]), so its INIs are not fit to deploy from"))
        # The path of the run folder is printed whole: a pattern for it allows a blank (a temporary folder under a profile named with one).
        $flat | Should -Match ('no baseline of UAG1 yet: the newest export of a run folder is used \([^)]*' + [regex]::Escape($runs[0].Name) + '[^)]*\)')
        $flat | Should -Not -Match 'IniFile is blank and no export'
    }
    It 'with the complete run gone, the dry run stops and counts the run folder passed over' {
        $script:G7Runs.Count | Should -Be 2 -Because 'the BeforeAll made two Export runs'
        # An output folder of its own holding the redacted run alone: the folder of the test above stays as it is.
        $out = Join-Path $script:G7Work 'out-gone'
        $null = New-Item -ItemType Directory -Path (Join-Path $out 'runs') -Force
        Copy-Item -LiteralPath $script:G7Runs[1].FullName -Destination (Join-Path $out 'runs') -Recurse
        $deploy = $script:G7Deploy.Replace("-OutputRoot '$($script:G7Out)'", "-OutputRoot '$out'")
        $deploy | Should -Not -Be $script:G7Deploy
        $d = Run-G7 $deploy
        $d.ExitCode | Should -Be 1 -Because $d.Output
        (Flat $d.Lines) | Should -Not -Match 'DRY RUN: nothing was created'
        (Flat $d.Lines) | Should -Match 'row 2 \[UAG1\]: IniFile is blank and no export of UAG1 fit to deploy from was found: no baseline \(.*no-baseline.UAG1\), and the 1 run folder\(s\) under .+? holding an export of it were passed over \(the notes of the INI checks say why\)'
    }
}

Describe 'an unattended Deploy of INIs turning admin SAML on says so up front' {
    BeforeAll {
        $script:P1 = New-TestPlan 1 'saml1.ini'
        $script:P2 = New-TestPlan 2 'saml2.ini'
        $script:P3 = New-TestPlan 3 'local3.ini'
        $script:NoConsoleText = 'admin SAML on, and this session has no console: the appliance is deployed, then its verification needs a browser sign-in at a console, so the row stops there. A -Resume of the run on a console signs in and finishes it; nothing is deployed again'
        # 0.11.6: with -NoGuide the row stops only when nobody finishes the sign-in, and no time is named.
        $script:NoGuideText = 'admin SAML on, with -NoGuide: the appliance is deployed, then its verification opens a browser sign-in here, and a sign-in nobody finishes stops the row there (with -NoGuide it is not offered again). A -Resume of the run on a console signs in and finishes it; nothing is deployed again'
    }
    It 'with no console: one warning per row whose INI turns admin SAML on, none for a row keeping the local admin' {
        $w = @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P2, $script:P3) -Console $false -NoGuide $false)
        (Texts $w) | Should -Be @("row 2 [UAG1]: $($script:NoConsoleText)", "row 3 [UAG2]: $($script:NoConsoleText)")
        @($w | ForEach-Object Row) | Should -Be @('UAG1', 'UAG2')
    }
    It 'with -NoGuide on a console: the sign-in opens here, and one nobody finishes is not offered again' {
        (Texts @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P3) -Console $true -NoGuide $true)) | Should -Be @("row 2 [UAG1]: $($script:NoGuideText)")
        # 0.11.6: no fixed figure for the wait of a sign-in, in no form of the warning.
        foreach ($c in @(@($false, $false), @($true, $true))) {
            foreach ($t in (Texts @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1) -Console $c[0] -NoGuide $c[1]))) { $t | Should -Not -Match 'minute' }
        }
    }
    It 'with a console and without -NoGuide: nothing, the person at the console signs in' {
        @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P2) -Console $true -NoGuide $false).Count | Should -Be 0
    }
    It 'never in a Cycle: there the replacement''s sign-in has a warning of its own' {
        (Texts @(Get-UagRunPlanWarnings -Mode Cycle -Plans @($script:P1) -Console $false -NoGuide $false)) | Should -Not -Contain "row 2 [UAG1]: $($script:NoConsoleText)"
    }
    It 'on a resume: a row done is left out, a row deployed or verified earlier stops at its next sign-in' {
        $run = New-Run @($script:P1.Row, $script:P2.Row, $script:P3.Row) -Mode 'Deploy'
        $null = Write-UagState -RunDir $run -Row $script:P1.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
        $null = Write-UagState -RunDir $run -Row $script:P1.Row -State 'verified' -Step 'verify' -Result 'ok' -Detail 'seven checks'
        $null = Write-UagState -RunDir $run -Row $script:P2.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
        $null = Write-UagState -RunDir $run -Row $script:P2.Row -State 'failed' -Step 'verify' -Result 'failed' -Detail 'the SAML login for uag2 needs a console and a browser'
        $plain = @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P2, $script:P3) -RunDir $run -Console $false -NoGuide $false)
        (Texts $plain) | Should -Be @('row 3 [UAG2]: admin SAML on, and this session has no console: the verification of the appliance deployed earlier in this run needs a browser sign-in at a console, so the row stops there. A -Resume of the run on a console signs in and finishes it') -Because 'UAG1 is verified, so done without -IntoService'
        $svc = @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P2) -RunDir $run -IntoService $true -Console $false -NoGuide $false)
        (Texts $svc)[0] | Should -BeExactly 'row 2 [UAG1]: admin SAML on, and this session has no console: the way into service of the appliance verified earlier in this run needs a browser sign-in at a console, so the row stops there. A -Resume of the run on a console signs in and finishes it'
        $null = Write-UagState -RunDir $run -Row $script:P1.Row -State 'verified' -Step 'service' -Result 'ok' -Detail 'in service'
        @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1) -RunDir $run -IntoService $true -Console $false -NoGuide $false).Count | Should -Be 0 -Because 'in service is done'
    }
    It 'rows sharing the warning are named once under it' {
        $w = @(Get-UagRunPlanWarnings -Mode Deploy -Plans @($script:P1, $script:P2, $script:P3) -Console $false -NoGuide $false)
        $g = @(Get-UiWarningGroups -Items $w -AllRows @('UAG1', 'UAG2', 'UAG3'))
        $g.Count | Should -Be 1
        $g[0].Heading | Should -Be 'UAG1, UAG2'
        @($g[0].Messages).Count | Should -Be 1
        $g[0].Messages[0].Text | Should -BeExactly $script:NoConsoleText
    }
    It 'main calls the function once, after the plans of the rows and before their warnings are printed' {
        $text = [IO.File]::ReadAllText($script:Script)
        @([regex]::Matches($text, 'Get-UagRunPlanWarnings -Mode ')).Count | Should -Be 1
        $at = $text.IndexOf('Get-UagRunPlanWarnings -Mode ')
        $text.LastIndexOf('$plan.Add($r)', $at) | Should -BeGreaterThan 0
        $text.IndexOf('$null = Write-RowWarningGroups -AllRows $allRowNames', $at) | Should -BeGreaterThan $at
        @([regex]::Matches($text, 'Get-UagDeployNameTarget -Plan')).Count | Should -Be 1 -Because 'the rule for a Deploy row reached by its name keeps its one call site'
    }
}

Describe 'a cycle row whose replacement boots in service' {
    BeforeAll {
        $script:Q1 = New-TestPlan 1 'local1.ini'
        $script:Q2 = New-TestPlan 2 'samlq2.ini'
        $script:Q3 = New-TestPlan 3 'quiet3.ini'
        $script:Q4 = New-TestPlan 4 'local1.ini'
        $script:Fix = 'add a workbook column headed [General] quiesceMode with true in the cell of the row, or set quiesceMode=true in [General] of a kept INI'
        $script:Head = 'the replacement boots in service (no quiesceMode=true in its INI, the override columns included)'
        function G9([hashtable]$A) { return @(@(Get-UagRunPlanWarnings @A -Console $true -NoGuide $false) | Where-Object { $_.Message -like 'the replacement boots in service*' }) }
    }
    It 'in place: the traffic of the old addresses reaches the replacement from its first boot; the import clause with -ImportAfterDeploy' {
        $w = G9 @{ Mode = 'Cycle'; Plans = @($script:Q1, $script:Q3); InPlace = $true; ImportAfterDeploy = $true }
        (Texts $w) | Should -Be @("row 2 [UAG1]: $($script:Head), and in place it takes the addresses of the appliance being replaced, so their traffic reaches it from its first boot, before its seven checks and before the import of the configuration of the old appliance. To keep it out of service until then, $($script:Fix): the cycle then puts it into service after its checks")
        $w2 = G9 @{ Mode = 'Cycle'; Plans = @($script:Q1); InPlace = $true }
        $w2[0].Message | Should -BeExactly "$($script:Head), and in place it takes the addresses of the appliance being replaced, so their traffic reaches it from its first boot, before its seven checks. To keep it out of service until then, $($script:Fix): the cycle then puts it into service after its checks"
    }
    It 'side by side: the cut-over text, and the text of -ManualCutover' {
        (G9 @{ Mode = 'Cycle'; Plans = @($script:Q1) })[0].Message | Should -BeExactly "$($script:Head), so a load balancer whose pool holds its address already, as the cut-over by quiesce expects, sends it traffic from its first boot, before its seven checks. To keep it out of service until then, $($script:Fix): the cut-over then puts it into service after its checks"
        (G9 @{ Mode = 'Cycle'; Plans = @($script:Q1); ManualCutover = $true; ImportAfterDeploy = $true })[0].Message | Should -BeExactly "$($script:Head), so a load balancer whose pool holds its address already sends it traffic from its first boot, before its seven checks and before the import of the configuration of the old appliance. To keep it out of service, $($script:Fix): with -ManualCutover it then stays quiesced until the operator un-quiesces it"
        (G9 @{ Mode = 'Cycle'; Plans = @($script:Q1); InPlace = $true; ManualCutover = $true })[0].Message | Should -Match 'and in place it takes the addresses' -Because 'main ignores -ManualCutover in place'
    }
    It 'no warning for a row booting quiesced, nor in a Deploy' {
        @(G9 @{ Mode = 'Cycle'; Plans = @($script:Q2, $script:Q3) }).Count | Should -Be 0
        @(G9 @{ Mode = 'Deploy'; Plans = @($script:Q1) }).Count | Should -Be 0
    }
    It 'no warning for a row an override column boots quiesced: the plan reads the prepared text' {
        $row = New-Row @{ Name = 'UAG1'; IniFile = 'local1.ini'; Overrides = @([pscustomobject]@{ Section = 'General'; Key = 'quiesceMode'; Value = 'true'; Header = '[General] quiesceMode' }) }
        $ctx = @{ Interactive = $false; DeployDir = $script:Pkg; NoVCenterCheck = $true; NoPlacementDiscovery = $true; OvaPath = ''; Answers = @{}; Sessions = @{} }
        $p = Get-UagDeployPlan -Row $row -IniPath (Join-Path $script:IniDir 'local1.ini') -DeployDir $script:Pkg -PrepareContext $ctx 6>$null
        [bool]$p.Quiesce | Should -BeTrue
        @(G9 @{ Mode = 'Cycle'; Plans = @($p) }).Count | Should -Be 0
    }
    It 'on a resume a row whose replacement is deployed is left out: it has booted already' {
        $run = New-Run @($script:Q1.Row, $script:Q4.Row)
        $null = Write-UagState -RunDir $run -Row $script:Q1.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
        $null = Write-UagState -RunDir $run -Row $script:Q4.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail 'child failed'
        @(G9 @{ Mode = 'Cycle'; Plans = @($script:Q1, $script:Q4); RunDir = $run } | ForEach-Object Row) | Should -Be @('UAG4')
    }
    It 'rows booting in service share one text, said once under their names' {
        $w = G9 @{ Mode = 'Cycle'; Plans = @($script:Q1, $script:Q3, $script:Q4) }
        $g = @(Get-UiWarningGroups -Items $w -AllRows @('UAG1', 'UAG3', 'UAG4'))
        $g.Count | Should -Be 1; $g[0].Heading | Should -Be 'UAG1, UAG4'
    }
}

Describe 'a cycle row whose old appliance signs in with JWT or Basic while its INI turns admin SAML on' {
    BeforeAll {
        # UAG1 and UAG2 share a block (Pair A), so the texts below name both;
        # the texts of rows in several blocks are in UAD.Fix0116.FinalCycle.Tests.ps1.
        $script:S1 = New-TestPlan 1 'saml1.ini' @{ Pair = 'A' }
        $script:S2 = New-TestPlan 2 'samlq2.ini' @{ AuthMode = 'Basic'; Pair = 'A' }
        $script:S3 = New-TestPlan 3 'local3.ini' @{ AuthMode = 'JWT' }
        $script:S4 = New-TestPlan 4 'saml1.ini' @{ AuthMode = 'SAML' }
        $script:Head = "the replacement's INI turns admin SAML on, so the run signs in to it through a browser at"
        $script:NoConsole = 'with no console the sign-in cannot open, so the row stops there'
        $script:AN = 'the row then reads action needed, which stops the run at the end of its block even with -ContinueOnError'
        $script:Failed = 'a row stopped so stops the run at the end of its block unless -ContinueOnError'
        $script:Until = 'until a -Resume of the run at a console signs in'
        function G17([hashtable]$A) { return @(@(Get-UagRunPlanWarnings @A) | Where-Object { $_.Message -like "the replacement's INI turns admin SAML on*" }) }
        # A resumed row of a cycle: the steps given are ok, in this order, then one failed.
        function Set-Steps([string]$Run, $Row, [string[]]$Ok, [string]$Failed = '') {
            foreach ($s in $Ok) { $null = Write-UagState -RunDir $Run -Row $Row -Step $s -Result 'ok' -Detail 'earlier' }
            if ($Failed) { $null = Write-UagState -RunDir $Run -Row $Row -State 'failed' -Step $Failed -Result 'failed' -Detail 'the SAML login needs a console and a browser' }
        }
    }
    It 'with no console, in place: the stop at the verification after the deployment, the old VM shut down, the addresses out of service or served unverified; action needed' {
        $w = G17 @{ Mode = 'Cycle'; Plans = @($script:S1, $script:S2, $script:S3, $script:S4); InPlace = $true; Console = $false; NoGuide = $false }
        (Texts $w) | Should -Be @(
            "row 2 [UAG1]: $($script:Head) its verification, after its deployment; $($script:NoConsole), its old VM shut down by then and its addresses served by the replacement, unverified (it boots in service), $($script:Until). The run is not refused: $($script:AN)",
            "row 3 [UAG2]: $($script:Head) its verification, after its deployment; $($script:NoConsole), its old VM shut down by then and its addresses out of service, $($script:Until). The run is not refused: $($script:AN)")
    }
    It 'with -NoGuide on a console, side by side: the stop when nobody finishes the sign-in, the old appliance still serving; a failed row' {
        (Texts (G17 @{ Mode = 'Cycle'; Plans = @($script:S1); Console = $true; NoGuide = $true })) | Should -Be @("row 2 [UAG1]: $($script:Head) its verification, after its deployment; with -NoGuide a sign-in nobody finishes stops the row there (it is not offered again), the old appliance still serving, $($script:Until). The run is not refused: $($script:Failed)")
    }
    It 'with a console and without -NoGuide: the reminder, with the question asked before the stop' {
        (Texts (G17 @{ Mode = 'Cycle'; Plans = @($script:S2); InPlace = $true; Console = $true; NoGuide = $false })) | Should -Be @("row 3 [UAG2]: $($script:Head) its verification, after its deployment, and somebody has to sit at the console then; a sign-in nobody finishes, the question to open it again left unanswered, stops the row there, its old VM shut down by then and its addresses out of service, $($script:Until). The row then reads action needed, which stops the run at the end of its block even with -ContinueOnError")
        @(Texts (G17 @{ Mode = 'Cycle'; Plans = @($script:S1); Console = $true; NoGuide = $false }))[0] | Should -Match ([regex]::Escape('the old appliance still serving, until a -Resume of the run at a console signs in. A row stopped so stops the run at the end of its block unless -ContinueOnError') + '$')
        foreach ($c in @(@($false, $false), @($true, $true), @($true, $false))) {
            foreach ($t in (Texts (G17 @{ Mode = 'Cycle'; Plans = @($script:S1, $script:S2); InPlace = $true; Console = $c[0]; NoGuide = $c[1] }))) { $t | Should -Not -Match 'minute' }
        }
    }
    It 'on a resume the stop is the step the row continues at, from its standing' {
        $run = New-Run @($script:S1.Row, $script:S2.Row)
        # UAG1 verified, imported, its second verification failed: it stops there next; UAG2 deployed and verified: it stops at its import.
        Set-Steps $run $script:S1.Row @('export', 'deploy', 'verify', 'import') -Failed 'verify2'
        Set-Steps $run $script:S2.Row @('export', 'deploy', 'verify')
        $a = @{ Mode = 'Cycle'; Plans = @($script:S1, $script:S2); RunDir = $run; ImportAfterDeploy = $true; Console = $false; NoGuide = $false }
        (Texts (G17 $a)) | Should -Be @(
            "row 2 [UAG1]: $($script:Head) its second verification; $($script:NoConsole), the old appliance still serving, $($script:Until). The run is not refused: $($script:Failed)",
            "row 3 [UAG2]: $($script:Head) its import; $($script:NoConsole), the old appliance still serving, $($script:Until). The run is not refused: $($script:Failed)")
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1, $script:S2) -RunDir $run -ImportAfterDeploy $true) | Should -BeExactly 'with no console the replacement of UAG1 stops at its second verification; the replacement of UAG2 stops at its import: each INI turns admin SAML on, so the run signs in to each replacement through a browser, at a console. A -Resume of the run at a console signs in and finishes them. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError'
        # Past the second verification: the cut-over side by side, the way into service in place, a failed row both ways.
        Set-Steps $run $script:S1.Row @('verify2')
        (Get-UagCycleSignInStop -State (Get-UagState -RunDir $run -Name 'UAG1') -ImportAfterDeploy $true).At | Should -Be 'its cut-over'
        $ip = Get-UagCycleSignInStop -State (Get-UagState -RunDir $run -Name 'UAG1') -ImportAfterDeploy $true -InPlace $true
        $ip.At | Should -Be 'its way into service'; $ip.ActionNeeded | Should -BeFalse -Because 'no restore runs after the verification'
        # With -ManualCutover the cut-over signs in to nothing: the row has no sign-in left and no warning.
        (Get-UagCycleSignInStop -State (Get-UagState -RunDir $run -Name 'UAG1') -ImportAfterDeploy $true -ManualCutover $true) | Should -BeNullOrEmpty
        @(Get-UagCycleReplacementSamlPlans -Plans @($script:S1, $script:S2) -RunDir $run -ImportAfterDeploy $true -ManualCutover $true | ForEach-Object Name) | Should -Be @('UAG2')
        # Deployed earlier and not verified: the verification, and in place action needed.
        $run2 = New-Run @($script:S2.Row)
        Set-Steps $run2 $script:S2.Row @('export', 'shutdown', 'deploy')
        $v = Get-UagCycleSignInStop -State (Get-UagState -RunDir $run2 -Name 'UAG2') -InPlace $true
        $v.Next | Should -Be 'verify'; $v.At | Should -Be 'its verification, deployed earlier in this run'; $v.ActionNeeded | Should -BeTrue
        # A fresh row: after its deployment; in place action needed, side by side a failed row.
        (Get-UagCycleSignInStop -State $null -InPlace $true).ActionNeeded | Should -BeTrue
        (Get-UagCycleSignInStop -State $null).One | Should -Be 'stops after its deployment, at its verification'
    }
    It 'in place, rows stopping at the verification and later: the line says what each makes of the run' {
        $run = New-Run @($script:S1.Row, $script:S2.Row)
        Set-Steps $run $script:S2.Row @('export', 'shutdown', 'deploy', 'verify', 'import') -Failed 'verify2'
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1, $script:S2) -RunDir $run -InPlace $true -ImportAfterDeploy $true) | Should -BeExactly 'with no console the replacement of UAG1 stops after its deployment, at its verification; the replacement of UAG2 stops at its second verification: each INI turns admin SAML on, so the run signs in to each replacement through a browser, at a console; in place their old VMs are shut down by then. A -Resume of the run at a console signs in and finishes them. The run is not refused: a row stopped at its verification reads action needed in place, which stops the run at the end of its block even with -ContinueOnError, and a row stopped later stops it there unless -ContinueOnError'
        (Get-UagCycleSignInStopRunText -Stops @()) | Should -Be $script:Failed
    }
    It 'never on a fresh run for a row with AuthMode SAML (the refusal of its old appliance covers it), a row keeping the local admin, or a Deploy' {
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:S3, $script:S4); Console = $false; NoGuide = $false }).Count | Should -Be 0
        @(G17 @{ Mode = 'Deploy'; Plans = @($script:S1); Console = $false; NoGuide = $false }).Count | Should -Be 0
        @(Get-UagCycleReplacementSamlPlans -Plans @($script:S1, $script:S2, $script:S3, $script:S4) | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2')
    }
    It 'on a resume a row done gives none; a row not done keeps it' {
        $run = New-Run @($script:S1.Row, $script:S2.Row)
        $null = Write-UagState -RunDir $run -Row $script:S1.Row -State 'done' -Step 'cutover' -Result 'ok' -Detail 'in service'
        $null = Write-UagState -RunDir $run -Row $script:S2.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub'
        $null = Write-UagState -RunDir $run -Row $script:S2.Row -State 'exported' -Step 'shutdown' -Result 'ok' -Detail 'stub'
        $null = Write-UagState -RunDir $run -Row $script:S2.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail 'child ok'
        @(G17 @{ Mode = 'Cycle'; Plans = @($script:S1, $script:S2); RunDir = $run; InPlace = $true; Console = $false; NoGuide = $false } | ForEach-Object Row) | Should -Be @('UAG2')
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1, $script:S2) -RunDir $run -InPlace $true) | Should -Match '^with no console the replacement of UAG2 stops at its verification, deployed earlier in this run:'
    }
    It 'the line said once more before the first block of an apply with no console: one row, several rows, none' {
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1, $script:S3) -InPlace $false) | Should -BeExactly 'with no console the replacement of UAG1 stops after its deployment, at its verification: its INI turns admin SAML on, so the run signs in to it through a browser, at a console. A -Resume of the run at a console signs in and finishes it. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError'
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1, $script:S2, $script:S4) -InPlace $true) | Should -BeExactly 'with no console the replacements of UAG1, UAG2 stop after their deployment, at their verification: each INI turns admin SAML on, so the run signs in to each replacement through a browser, at a console; in place their old VMs are shut down by then. A -Resume of the run at a console signs in and finishes them. The run is not refused: each then reads action needed, which stops the run at the end of its block even with -ContinueOnError'
        (Get-UagCycleReplacementSamlLine -Plans @($script:S3, $script:S4) -InPlace $true) | Should -Be ''
        (Get-UagCycleReplacementSamlLine -Plans @($script:S1) -InPlace $true) | Should -Match 'The run is not refused: the row then reads action needed'
    }
    It 'main prints the line in the Sign-ins section, after the refusal of the AuthMode SAML rows, which stays as it is' {
        $text = [IO.File]::ReadAllText($script:Script)
        @([regex]::Matches($text, 'Get-UagCycleReplacementSamlLine -Plans ')).Count | Should -Be 1
        $at = $text.IndexOf('Get-UagCycleReplacementSamlLine -Plans ')
        $refusal = $text.LastIndexOf('if ($samlAhead.Count -gt 0 -and -not (Test-UiInteractive)) { throw (Get-UagSamlNoConsoleText -Count $samlAhead.Count) }', $at)
        $refusal | Should -BeGreaterThan 0
        $text.LastIndexOf("Write-UiRunSection -Title 'Sign-ins' -Lazy", $at) | Should -BeLessThan $refusal
        $text.IndexOf('} elseif ($script:UagSamlSessions.Count -eq 0) {', $at) | Should -BeGreaterThan $at
        $text.Substring($at, 500) | Should -Match ([regex]::Escape("-ImportAfterDeploy ([bool]`$ImportAfterDeploy) -ManualCutover ([bool]`$ManualCutover)")) -Because 'the stop of a resumed row needs both switches'
        $text.Substring($at, 500) | Should -Match ([regex]::Escape("Write-ErrorEntry -Message `"[warn] `$g17`" -Stage 'sign-in' -Quiet"))
    }
}

Describe 'The runs end to end: the warnings in a dry run and in an apply with no console' {
    BeforeAll {
        # Any web call throws: the dry runs and the apply below contact nothing.
        $script:NoNet = "function global:Invoke-WebRequest { throw 'no network in a test' }`nfunction global:Invoke-RestMethod { throw 'no network in a test' }"
        $script:Creds = "`$global:Cred = [pscredential]::new('admin', (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force)); `$root = ConvertTo-SecureString 'Root1234!' -AsPlainText -Force; `$admin = ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force; `$vc = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))"
        $script:Base = "-IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1"
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1.example.test,UAG1,Prod,9443,saml1.ini,Y`nuag2.example.test,UAG2,Prod,9443,saml2.ini,Y`nuag3.example.test,UAG3,Prod,9443,local3.ini,Y`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-local.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1.example.test,UAG1,Prod,9443,local1.ini,Y`nuag3.example.test,UAG3,Prod,9443,local3.ini,Y`n")
        # The replacements of a cycle get names of their own (NewName): side by side, a VM named
        # like the VM it replaces is no part of these tests.
        [IO.File]::WriteAllText((Join-Path $script:Work 'cycle.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nold1.example.test,UAG1,Prod,9443,local1.ini,Y,UAG1-NEW`nold3.example.test,UAG3,Prod,9443,quiet3.ini,Y,UAG3-NEW`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'cycle-saml.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,NewName`nold1.example.test,UAG1,Prod,9443,saml1.ini,Y,JWT,UAG1-NEW`n")
        [IO.File]::WriteAllText((Join-Path $script:Work 'cycle-mixed.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,NewName`nold1.example.test,UAG1,Prod,9443,saml1.ini,Y,JWT,UAG1-NEW`nold2.example.test,UAG2,Prod,9443,samlq2.ini,Y,SAML,UAG2-NEW`n")
        function Run-Child([string]$Arguments) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:NoNet + "`n" + $script:Creds) -Arguments $Arguments -WorkingDirectory $script:Work) }
    }
    It 'a Deploy dry run with no console: the warning once, under the names of the rows whose INI turns admin SAML on' {
        $r = Run-Child "-Mode Deploy -Workbook '$($script:Work)/deploy.csv' $($script:Base) -OutputRoot '$($script:Work)/out-g8'"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        @([regex]::Matches($flat, [regex]::Escape('admin SAML on, and this session has no console: the appliance is deployed, then its verification needs a browser sign-in at a console'))).Count | Should -Be 1
        (Get-GroupHeading -Lines $r.Lines -Pattern '\[warn\] admin SAML on, and this') | Should -Be 'UAG1, UAG2' -Because 'said once, under the names of its rows'
        $l = Run-Child "-Mode Deploy -Workbook '$($script:Work)/deploy-local.csv' $($script:Base) -OutputRoot '$($script:Work)/out-g8l'"
        $l.ExitCode | Should -Be 0 -Because $l.Output
        (Flat $l.Lines) | Should -Not -Match 'admin SAML on, and this session has no console'
    }
    It 'a side-by-side Cycle dry run: the row booting in service warned once, the quiesced row not' {
        $r = Run-Child "-Mode Cycle -Workbook '$($script:Work)/cycle.csv' $($script:Base) -OutputRoot '$($script:Work)/out-g9'"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = Flat $r.Lines
        @([regex]::Matches($flat, [regex]::Escape('the replacement boots in service (no quiesceMode=true in its INI, the override columns included), so a load balancer whose pool holds its address already, as the cut-over by quiesce expects'))).Count | Should -Be 1
        (Get-GroupHeading -Lines $r.Lines -Pattern '\[warn\] the replacement boots in service') | Should -Be 'UAG1' -Because 'under the heading of UAG1 alone'
        $flat | Should -Match 'DRY RUN: nothing was created'
        # 0.11.6: the quiesced row of the cycle carries the quiesceMode line as a note.
        $flat | Should -Match ([regex]::Escape('[note] line 3: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; the cut-over un-quiesces it after its checks'))
        $flat | Should -Not -Match 'un-quiesce it after verification'
        (Get-GroupHeading -Lines $r.Lines -Pattern '\[note\] line 3: quiesceMode=true') | Should -Be 'UAG3'
    }
    It 'a Deploy dry run keeps the quiesceMode line as the warning it was' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-quiet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag3.example.test,UAG3,Prod,9443,quiet3.ini,Y`n")
        $r = Run-Child "-Mode Deploy -Workbook '$($script:Work)/deploy-quiet.csv' $($script:Base) -OutputRoot '$($script:Work)/out-g7q'"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Match ([regex]::Escape('[warn] line 3: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification'))
    }
    It 'an apply with no console: the warning of a replacement turning admin SAML on in the plan and once more before the first block, in console.log and errors.log; the run is not refused' {
        $out = Join-Path $script:Work 'out-g17'
        $r = Run-Child "-Mode Cycle -Workbook '$($script:Work)/cycle-saml.csv' $($script:Base) -OutputRoot '$out' -Credential `$global:Cred -RootPassword `$root -AdminPassword `$admin -VCenterCredential `$vc -Apply -Force"
        $flat = Flat $r.Lines
        $once = 'with no console the replacement of UAG1 stops after its deployment, at its verification: its INI turns admin SAML on, so the run signs in to it through a browser, at a console. A -Resume of the run at a console signs in and finishes it. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError'
        @([regex]::Matches($flat, [regex]::Escape($once))).Count | Should -Be 1 -Because $r.Output
        @([regex]::Matches($flat, [regex]::Escape("the replacement's INI turns admin SAML on, so the run signs in to it through a browser at its verification, after its deployment; with no console the sign-in cannot open, so the row stops there"))).Count | Should -Be 1 -Because 'the plan of the apply says it too'
        $warnAt = -1; for ($k = 0; $k -lt $r.Lines.Count; $k++) { if ($r.Lines[$k] -match '\[warn\] with no console the replacement') { $warnAt = $k; break } }
        $warnAt | Should -BeGreaterThan ([array]::IndexOf($r.Lines, '  Sign-ins')) -Because 'in the section of the sign-ins'
        ([array]::IndexOf($r.Lines, '  Sign-ins')) | Should -BeGreaterThan 0
        $flat.IndexOf($once) | Should -BeLessThan $flat.IndexOf('Block 1 of 1') -Because 'the run is not refused: its first block starts after the line'
        $flat | Should -Not -Match 'use AuthMode SAML: the browser login needs a console'
        $run = (Get-ChildItem (Join-Path $out 'runs') | Select-Object -First 1).FullName
        @(Get-Content (Join-Path $run 'errors.log') | Where-Object { $_ -match ('\[sign-in\] \[warn\] ' + [regex]::Escape($once)) }).Count | Should -Be 1
        @(Get-Content (Join-Path $run 'console.log') | Where-Object { $_ -match '\[warn\] with no console the replacement of UAG1 stops' }).Count | Should -Be 1
        $r.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234'
    }
    It 'an AuthMode SAML row with no console is still refused before the first block, as before' {
        $r = Run-Child "-Mode Cycle -Workbook '$($script:Work)/cycle-mixed.csv' $($script:Base) -OutputRoot '$($script:Work)/out-g17m' -Credential `$global:Cred -RootPassword `$root -AdminPassword `$admin -VCenterCredential `$vc -Apply -Force"
        $r.ExitCode | Should -Be 1
        (Flat $r.Lines) | Should -Match 'ERROR: 1 row\(s\) use AuthMode SAML: the browser login needs a console'
        $r.Output | Should -Not -Match 'Block 1 of'
    }
}

Describe 'a cycle reads the health URL the appliances hold' {
    BeforeAll {
        # The appliances: the system object per base URI (JSON text, or a scriptblock throwing), the
        # quiesce flag per base URI, the health answer per URL, and the log the assertions read.
        $script:NewBase = 'https://new.example.test:9443'; $script:OldBase = 'https://old.example.test:9443'
        $script:Sys = @{}; $script:Q = @{}; $script:Health = @{}
        $script:Log = [System.Collections.Generic.List[string]]::new()
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $script:Log.Add("$Method $Uri")
            foreach ($b in @($script:Sys.Keys)) {
                if ($Uri -eq "$b/rest/v1/config/system") { $v = $script:Sys[$b]; if ($v -is [scriptblock]) { & $v }; return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = [string]$v } }
            }
            throw "STUB: unexpected $Method $Uri"
        }
        function Get-UagQuiesceMode { param([string]$Token) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("getq $b"); if ($script:Q.ContainsKey($b)) { return $script:Q[$b] }; return $null }
        function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $b = $script:UagLiftedAuth.BaseUri; $script:Log.Add("setq $b $($Enable.ToString().ToLower())"); $script:Q[$b] = $Enable }
        function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) return $null }
        function Test-UagHealthUrl {
            param([string]$Uri, [switch]$SkipCertificateCheck)
            $v = if ($script:Health.ContainsKey($Uri)) { $script:Health[$Uri] } else { 404 }
            if ($v -is [scriptblock]) { $v = & $v }
            $script:Log.Add("health $Uri $v")
            return [pscustomobject]@{ Status = [int]$v; Detail = "HTTP $v" }
        }
        $script:NewAuth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:NewBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
        $script:OldAuth = [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:OldBase; Headers = @{}; Token = ''; SkipCertificateCheck = $false }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return $script:NewAuth }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return $script:OldAuth }
        function Close-UagAuth { param($Auth) }
        function Reset-Appliances([string]$NewSetting = '/health-new', [bool]$NewQuiesced = $true) {
            $script:Log.Clear()
            $script:Sys = @{ $script:NewBase = ([ordered]@{ quiesceMode = $NewQuiesced; healthCheckUrl = $NewSetting } | ConvertTo-Json) }
            $script:Q = @{ $script:NewBase = $NewQuiesced; $script:OldBase = $false }
            # The health answer follows the quiesce flag on every URL of an appliance (2609: 200 active, 503 quiesced).
            $script:Health = @{}
            foreach ($u in 'https://192.0.2.10/health-new', 'https://192.0.2.10/favicon.ico') { $script:Health[$u] = { if ($script:Q[$script:NewBase]) { 503 } else { 200 } } }
            foreach ($u in 'https://192.0.2.50/health-old', 'https://192.0.2.50/favicon.ico') { $script:Health[$u] = { if ($script:Q[$script:OldBase]) { 503 } else { 200 } } }
        }
        # The export of the old appliance in a run folder, as the step export records it.
        function Write-OldExport([string]$Run, [string]$Setting = '/health-old') {
            $dir = Join-Path (Join-Path $Run 'export') 'UAG1'
            $null = New-Item -ItemType Directory -Path $dir -Force
            $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
            $sys = [ordered]@{ uagName = 'UAG1'; quiesceMode = $false }
            if ($null -ne $Setting) { $sys['healthCheckUrl'] = $Setting }
            [IO.File]::WriteAllText($json, ([ordered]@{ systemSettings = $sys; generalSettings = [ordered]@{ ip0 = '192.0.2.50'; ip1 = '198.51.100.50' } } | ConvertTo-Json -Depth 5))
            return $json
        }
        $script:OldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.50' }
        # The replacement of the fixture INI: ip0 192.0.2.10, not quiesced; the old VM 'UAG1-OLD'.
        function New-G14Plan {
            $row = New-Row @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'good-twonic.ini'; VmName = 'UAG1-OLD' }
            return (Get-UagDeployPlan -Row $row -IniPath (Get-FixturePath 'ini/good-twonic.ini') -DeployDir $script:Pkg -PackageRelease '26.09')
        }
        # A row past its second verification: the finish (in place) or the cut-over (side by side) is next.
        function New-FinishRun($Plan, [switch]$NoExport, [string]$Setting = '/health-old') {
            $run = New-Run @($Plan.Row)
            $files = @()
            if (-not $NoExport) { $files = @(Write-OldExport $run $Setting) }
            $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files $files
            foreach ($s in 'shutdown', 'deploy', 'verify', 'verify2') { $null = Write-UagState -RunDir $run -Row $Plan.Row -Step $s -Result 'ok' -Detail 'earlier' }
            $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'verified' -Extra @{ oldIdentity = $script:OldIdentity; oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            return $run
        }
        function New-FinishCtx([string]$Run, [bool]$InPlace) {
            return @{ RunDir = $Run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261124-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30
                      InPlace = $InPlace; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true }
        }
        function Invoke-Finish($Plan, [hashtable]$Ctx) {
            $text = [System.Collections.Generic.List[string]]::new()
            $rows = . { Invoke-UagCycleRow -Plan $Plan -Context $Ctx -Resuming $true -Stage 'Finish' } 6>&1 3>&1 |
                    ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord] -or $_ -is [System.Management.Automation.WarningRecord]) { $text.Add([string]$_) } else { $_ } }
            return [pscustomobject]@{ Rows = @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }); Lines = @($text); Flat = (Flat @($text)) }
        }
    }
    It 'Get-UagLiveHealthUri: the setting as a path on ip0, a full URL as its path on ip0; the default when the setting is absent or empty; never a throw' {
        Reset-Appliances
        $a = Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10'
        $a.Uri | Should -Be 'https://192.0.2.10/health-new'; $a.Setting | Should -Be '/health-new'; $a.Read | Should -BeTrue; $a.Why | Should -Be ''
        @($script:Log) | Should -Be @("GET $($script:NewBase)/rest/v1/config/system")
        $script:Sys[$script:NewBase] = '{"healthCheckUrl":"https://lb.example.test/ping"}'
        # A cycle judges each appliance on its own address; the host of a full URL is never probed.
        (Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10').Uri | Should -Be 'https://192.0.2.10/ping'
        foreach ($body in '{"quiesceMode":true}', '{"healthCheckUrl":""}', '{"healthCheckUrl":"  "}') {
            $script:Sys[$script:NewBase] = $body
            $d = Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10'
            $d.Uri | Should -Be 'https://192.0.2.10/favicon.ico' -Because $body; $d.Read | Should -BeTrue -Because 'the default counts as read'
        }
    }
    It 'Get-UagLiveHealthUri: a read which fails keeps /favicon.ico and says why' {
        Reset-Appliances
        $script:Sys[$script:NewBase] = { throw 'HTTP 500: GET https://new.example.test:9443/rest/v1/config/system failed.' }
        $f = Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10'
        $f.Uri | Should -Be 'https://192.0.2.10/favicon.ico'; $f.Read | Should -BeFalse; $f.Why | Should -Match '^HTTP 500: GET https://new\.example\.test:9443/rest/v1/config/system failed'
        # 0.11.6: a refused session is said as such, and the read signs in to nothing.
        $script:Sys[$script:NewBase] = { throw 'HTTP 401: GET https://new.example.test:9443/rest/v1/config/system failed (HTTP Basic refused: wrong password, or the local admin is disabled because admin SAML is enabled on the appliance).' }
        (Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10').Why | Should -BeExactly 'HTTP 401, the session was refused; this read does not sign in again'
        $script:Sys[$script:NewBase] = { throw "REDIRECT: GET https://new.example.test:9443/rest/v1/config/system answered HTTP 302 to 'https://new.example.test:9443/saml/login'. A redirect is never success." }
        (Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10').Why | Should -BeExactly 'HTTP 302, a redirect, never followed (the answer to a session the appliance refuses); this read does not sign in again'
        foreach ($body in '[]', '', '"text"') {
            $script:Sys[$script:NewBase] = $body
            $g = Get-UagLiveHealthUri -Auth $script:NewAuth -Ip0 '192.0.2.10'
            $g.Read | Should -BeFalse -Because "the body '$body'"; $g.Why | Should -Be 'the answer is not the system settings object'
        }
        { Get-UagLiveHealthUri -Auth ([pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://nowhere.example.test:9443'; Headers = @{}; SkipCertificateCheck = $false }) -Ip0 '192.0.2.10' } | Should -Not -Throw
    }
    It 'Get-UagExportHealthUri: the setting of the export of the row in the run, the default when it is absent, and why when there is no export' {
        Reset-Appliances
        $plan = New-G14Plan
        $run = New-Run @($plan.Row)
        $none = Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50'
        $none.Uri | Should -Be 'https://192.0.2.50/favicon.ico'; $none.Read | Should -BeFalse; $none.Why | Should -Be 'this run holds no settings export of the row'
        $json = Write-OldExport $run
        $null = Write-UagState -RunDir $run -Row $plan.Row -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
        $e = Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50'
        $e.Uri | Should -Be 'https://192.0.2.50/health-old'; $e.Read | Should -BeTrue
        $null = Write-OldExport $run $null
        (Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50').Uri | Should -Be 'https://192.0.2.50/favicon.ico'
        [IO.File]::WriteAllText($json, '{ not json')
        $b = Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50'
        $b.Read | Should -BeFalse; $b.Uri | Should -Be 'https://192.0.2.50/favicon.ico'
        @($script:Log) | Should -Be @() -Because 'nothing is sent to the old appliance for its URL'
    }
    It 'Get-UagHealthUnreadNote: nothing when each was read, one note naming what could not be read' {
        $ok = [pscustomobject]@{ Read = $true; Why = '' }; $bad = [pscustomobject]@{ Read = $false; Why = 'HTTP 503' }; $bad2 = [pscustomobject]@{ Read = $false; Why = 'no export' }
        (Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $ok; 'the export of the old appliance' = $ok })) | Should -Be ''
        (Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $ok; 'the export of the old appliance' = $null })) | Should -Be ''
        (Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $bad })) | Should -BeExactly 'healthCheckUrl not read from the new appliance (HTTP 503); /favicon.ico, the default, is probed in place of what could not be read'
        (Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $bad; 'the export of the old appliance' = $bad2 })) | Should -BeExactly 'healthCheckUrl not read from the new appliance (HTTP 503) or from the export of the old appliance (no export); /favicon.ico, the default, is probed in place of what could not be read'
        (Get-UagHealthUnreadNote -Reads $null) | Should -Be ''
    }
    It 'the in-place finish probes the URL the new appliance holds' {
        Reset-Appliances
        $plan = New-G14Plan
        $o = Invoke-Finish $plan (New-FinishCtx (New-FinishRun $plan) $true)
        $o.Rows | Should -Be @('verify:skipped', 'verify2:skipped', 'cutover:ok')
        $o.Flat | Should -Match ([regex]::Escape("into service: un-quiesce UAG1 and require 200 on https://192.0.2.10/health-new (in place: the old VM 'UAG1-OLD' stays powered off)"))
        $o.Flat | Should -Match ([regex]::Escape("[done] UAG1: in service: UAG1 answers 200 on https://192.0.2.10/health-new; the old VM 'UAG1-OLD' stays powered off as the rollback"))
        @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/health-new 200')
        $o.Flat | Should -Not -Match 'healthCheckUrl not read'
        # The read comes before the quiesce write, and the line of the write after the line naming the URL.
        ([array]::IndexOf(@($script:Log), "GET $($script:NewBase)/rest/v1/config/system")) | Should -BeLessThan ([array]::IndexOf(@($script:Log), "setq $($script:NewBase) false"))
        $o.Flat.IndexOf('into service: un-quiesce') | Should -BeLessThan $o.Flat.IndexOf('new appliance: quiesceMode set to false')
    }
    It 'the in-place finish with a setting it cannot read: the note before the line, and /favicon.ico as before' {
        Reset-Appliances
        $script:Sys[$script:NewBase] = { throw 'HTTP 500: GET https://new.example.test:9443/rest/v1/config/system failed.' }
        $plan = New-G14Plan
        $o = Invoke-Finish $plan (New-FinishCtx (New-FinishRun $plan) $true)
        $o.Rows[-1] | Should -Be 'cutover:ok'
        $note = '[note] healthCheckUrl not read from the new appliance (HTTP 500: GET https://new.example.test:9443/rest/v1/config/system failed.); /favicon.ico, the default, is probed in place of what could not be read'
        $o.Flat | Should -Match ([regex]::Escape($note))
        $o.Flat.IndexOf($note) | Should -BeLessThan $o.Flat.IndexOf('into service: un-quiesce')
        @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/favicon.ico 200')
    }
    It 'the cut-over side by side: the new URL read live, the old one from its export, the 503 awaited on the old URL' {
        Reset-Appliances
        $plan = New-G14Plan
        $o = Invoke-Finish $plan (New-FinishCtx (New-FinishRun $plan) $false)
        $o.Rows[-1] | Should -Be 'cutover:ok'
        $o.Flat | Should -Match ([regex]::Escape('cut-over: un-quiesce UAG1 and require 200 on https://192.0.2.10/health-new, then quiesce old1.example.test and require 503 on https://192.0.2.50/health-old'))
        @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/health-new 200', 'health https://192.0.2.50/health-old 503')
        @($script:Log | Where-Object { $_ -like "GET $($script:OldBase)*" }).Count | Should -Be 0 -Because 'the old appliance is asked nothing for its URL'
        $o.Flat | Should -Not -Match 'healthCheckUrl not read'
    }
    It 'the cut-over side by side with neither URL readable: one note naming both, before the line; /favicon.ico on both' {
        Reset-Appliances
        $script:Sys[$script:NewBase] = '[]'
        $plan = New-G14Plan
        $o = Invoke-Finish $plan (New-FinishCtx (New-FinishRun $plan -NoExport) $false)
        $o.Rows[-1] | Should -Be 'cutover:ok'
        $note = '[note] healthCheckUrl not read from the new appliance (the answer is not the system settings object) or from the export of the old appliance (this run holds no settings export of the row); /favicon.ico, the default, is probed in place of what could not be read'
        $o.Flat | Should -Match ([regex]::Escape($note))
        $o.Flat.IndexOf($note) | Should -BeLessThan $o.Flat.IndexOf('cut-over: un-quiesce')
        @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/favicon.ico 200', 'health https://192.0.2.50/favicon.ico 503')
    }
    Context 'the drain before an in-place shutdown' {
        BeforeAll {
            $script:Vms = @{}
            function Open-UagVCenterForPlan { param($Plan, [pscredential]$Credential) return [pscustomobject]@{ VcHost = 'vc.example.test'; Port = 443; Token = 'tok' } }
            function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
            function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($script:Vms.ContainsKey($Name)) { return @([pscustomobject]@{ name = $Name; vm = $script:Vms[$Name].Id; power_state = $script:Vms[$Name].State }) }; return @() }
            function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { return [pscustomobject]@{ vm = $VmId; name = $k; power_state = $script:Vms[$k].State } } } }
            function Stop-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds) foreach ($k in @($script:Vms.Keys)) { if ($script:Vms[$k].Id -eq $VmId) { $script:Vms[$k].State = 'POWERED_OFF' } }; return [pscustomobject]@{ Ok = $true; Method = 'guest'; Seconds = 12; Lines = @("${VmName}: powered off after 12 s") } }
            function Test-UagAddressInUse { param([string]$Address) return @() }
            $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
            function New-DrainCtx([string]$Run) {
                return @{ RunDir = $Run; VcCred = $script:VcCred; Credential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                          InPlace = $true; ShutdownWaitSeconds = 45; DrainSeconds = 20; CutoverWaitSeconds = 30; NoAddressProbe = $true }
            }
        }
        It 'waits for 503 on the URL of the export of the old appliance' {
            Reset-Appliances; $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' } }
            $plan = New-G14Plan; $run = New-Run @($plan.Row)
            $json = Write-OldExport $run
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            $lines = Out-Lines { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-DrainCtx $run) -OldIdentity $script:OldIdentity }
            $script:Sd.Ok | Should -BeTrue
            (Flat $lines) | Should -Match ([regex]::Escape('old1.example.test: quiesceMode set to true (drain)') + '.*' + [regex]::Escape('old1.example.test: https://192.0.2.50/health-old answered 503 after'))
            @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.50/health-old 503')
            (Flat $lines) | Should -Not -Match 'healthCheckUrl not read'
        }
        It 'with no export to read: one line, and /favicon.ico as before' {
            Reset-Appliances; $script:Vms = @{ 'UAG1-OLD' = @{ Id = 'vm-9'; State = 'POWERED_ON' } }
            $plan = New-G14Plan; $run = New-Run @($plan.Row)
            $lines = Out-Lines { $script:Sd = Invoke-UagInPlaceShutdown -Plan $plan -Context (New-DrainCtx $run) -OldIdentity $script:OldIdentity }
            $script:Sd.Ok | Should -BeTrue
            (Flat $lines) | Should -Match ([regex]::Escape('old1.example.test: healthCheckUrl not read from the export of the old appliance (this run holds no settings export of the row); /favicon.ico, the default, is probed in place of what could not be read'))
            @($script:Log | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.50/favicon.ico 503')
        }
    }
    It 'the cycle reads the setting at each of its three probes, and no probe of a cycle takes the default unread' {
        # Counted in the assembled script, which a built package holds too (it ships no part file): the
        # two readers are called by the cycle alone (Invoke-UagCycleRow, Invoke-UagInPlaceShutdown).
        $i = [IO.File]::ReadAllText($script:Script)
        @([regex]::Matches($i, 'Get-UagLiveHealthUri -Auth ')).Count | Should -Be 2 -Because 'the new appliance at the in-place finish and at the cut-over side by side'
        @([regex]::Matches($i, 'Get-UagExportHealthUri -RunDir ')).Count | Should -Be 3 -Because 'the old appliance at the cut-over side by side and at the drain, and at the in-place finish for the comparison of the two settings'
        $i | Should -Not -Match "-HealthCheckUrl ''"
        (Get-Command Get-UagLiveHealthUri).Definition | Should -Not -Match 'Invoke-UagAuthRequest -' -Because 'the read never signs in again'
    }
    Context '0.11.6: the two settings compared, the note and the warning in the records, the export alone read' {
        It 'Get-UagHealthCheckPath: the path a load balancer probes for a setting' {
            (Get-UagHealthCheckPath -Setting '') | Should -Be '/favicon.ico'
            (Get-UagHealthCheckPath -Setting '  ') | Should -Be '/favicon.ico'
            (Get-UagHealthCheckPath -Setting 'health') | Should -Be '/health'
            (Get-UagHealthCheckPath -Setting '/hc?x=1') | Should -Be '/hc?x=1'
            (Get-UagHealthCheckPath -Setting 'https://192.0.2.10/hc') | Should -Be '/hc' -Because 'the host of a full URL is each appliance''s own'
            (Get-UagHealthCheckPath -Setting 'https://192.0.2.10') | Should -Be '/'
        }
        It 'Get-UagHealthMismatchText: a warning only when both were read and their paths differ' {
            $r = { param([string]$s, [bool]$read = $true) [pscustomobject]@{ Setting = $s; Read = $read; Why = '' } }
            (Get-UagHealthMismatchText -New (& $r '/a') -Old (& $r '/a')) | Should -Be ''
            (Get-UagHealthMismatchText -New (& $r '') -Old (& $r '/favicon.ico')) | Should -Be '' -Because 'no setting is the default'
            (Get-UagHealthMismatchText -New (& $r 'https://192.0.2.10/hc') -Old (& $r '/hc')) | Should -Be ''
            (Get-UagHealthMismatchText -New (& $r '/a' $false) -Old (& $r '/b')) | Should -Be '' -Because 'a read which failed has its note'
            (Get-UagHealthMismatchText -New (& $r '/a') -Old $null) | Should -Be ''
            (Get-UagHealthMismatchText -New (& $r '/a') -Old (& $r '/A')) | Should -Not -Be '' -Because 'the case of a path is kept'
            (Get-UagHealthMismatchText -New (& $r '') -Old (& $r '/health-old')) | Should -BeExactly "healthCheckUrl differs: the new appliance holds no setting (the default, /favicon.ico), the old appliance '/health-old' (its export of this run). A load balancer probes one URL on every member of its pool, while the cut-over judges each appliance on its own: give both the same setting, or check the monitor of the pool"
            (Get-UagHealthMismatchText -New (& $r '/health-new') -Old (& $r '') -InPlace $true) | Should -BeExactly "healthCheckUrl differs: the new appliance holds '/health-new', the appliance it replaces held no setting (the default, /favicon.ico) (its export of this run). The load balancer keeps probing these addresses on the URL its monitor names, while the way into service is judged on the URL of the new appliance: give the new appliance the setting of the old one, or check the monitor of the pool"
        }
        It 'the in-place finish warns before the un-quiesce when the two settings differ, and keeps the warning in cutover.txt and run.log' {
            Reset-Appliances
            $plan = New-G14Plan
            $run = New-FinishRun $plan
            $o = Invoke-Finish $plan (New-FinishCtx $run $true)
            $o.Rows[-1] | Should -Be 'cutover:ok' -Because 'a warning, no stop'
            $w = "[warn] healthCheckUrl differs: the new appliance holds '/health-new', the appliance it replaces held '/health-old' (its export of this run)."
            $o.Flat | Should -Match ([regex]::Escape($w))
            $o.Flat.IndexOf($w) | Should -BeLessThan $o.Flat.IndexOf('into service: un-quiesce')
            $ev = @(Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/cutover.txt'))
            $ev[0] | Should -Match '^# UAG1 into service \(in place\) OK at '
            $ev[1] | Should -Match ('^' + [regex]::Escape($w))
            $ev[2] | Should -Be 'new appliance: quiesceMode set to false' -Because 'the lines of the cut-over follow'
            @(Get-Content -LiteralPath (Join-Path $run 'run.log') | Where-Object { $_ -match ([regex]::Escape("cycle UAG1 into-service: $w")) }).Count | Should -Be 1
            # The same setting on both: no warning.
            Reset-Appliances
            $same = New-FinishRun $plan -Setting '/health-new'
            (Invoke-Finish $plan (New-FinishCtx $same $true)).Flat | Should -Not -Match 'healthCheckUrl differs'
        }
        It 'the cut-over side by side warns before the un-quiesce when the two settings differ; the old appliance is asked nothing for it' {
            Reset-Appliances
            $plan = New-G14Plan
            $run = New-FinishRun $plan
            $o = Invoke-Finish $plan (New-FinishCtx $run $false)
            $o.Rows[-1] | Should -Be 'cutover:ok'
            $w = "[warn] healthCheckUrl differs: the new appliance holds '/health-new', the old appliance '/health-old' (its export of this run). A load balancer probes one URL on every member of its pool"
            $o.Flat | Should -Match ([regex]::Escape($w))
            $o.Flat.IndexOf($w) | Should -BeLessThan $o.Flat.IndexOf('cut-over: un-quiesce')
            @($script:Log | Where-Object { $_ -like "GET $($script:OldBase)*" }).Count | Should -Be 0
            (Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/cutover.txt'))[1] | Should -Match ('^' + [regex]::Escape($w))
            @(Get-Content -LiteralPath (Join-Path $run 'run.log') | Where-Object { $_ -match ([regex]::Escape("cycle UAG1 cutover: $w")) }).Count | Should -Be 1
        }
        It 'the note of a setting not read stands in cutover.txt and run.log' {
            Reset-Appliances
            $script:Sys[$script:NewBase] = { throw 'HTTP 500: GET https://new.example.test:9443/rest/v1/config/system failed.' }
            $plan = New-G14Plan
            $run = New-FinishRun $plan
            $o = Invoke-Finish $plan (New-FinishCtx $run $true)
            $o.Rows[-1] | Should -Be 'cutover:ok'
            $note = '[note] healthCheckUrl not read from the new appliance (HTTP 500: GET https://new.example.test:9443/rest/v1/config/system failed.); /favicon.ico, the default, is probed in place of what could not be read'
            $ev = @(Get-Content -LiteralPath (Join-Path $run 'verify/UAG1/cutover.txt'))
            $ev[1] | Should -BeExactly $note
            @(Get-Content -LiteralPath (Join-Path $run 'run.log') | Where-Object { $_ -match ([regex]::Escape("cycle UAG1 into-service: $note")) }).Count | Should -Be 1
            $o.Flat | Should -Not -Match 'healthCheckUrl differs' -Because 'a setting not read is not compared'
            # Side by side: the note of both reads.
            Reset-Appliances
            $script:Sys[$script:NewBase] = '[]'
            $run2 = New-FinishRun $plan -NoExport
            $null = Invoke-Finish $plan (New-FinishCtx $run2 $false)
            (Get-Content -LiteralPath (Join-Path $run2 'verify/UAG1/cutover.txt'))[1] | Should -Match '^\[note\] healthCheckUrl not read from the new appliance \(the answer is not the system settings object\) or from the export of the old appliance'
            @(Get-Content -LiteralPath (Join-Path $run2 'run.log') | Where-Object { $_ -match 'cycle UAG1 cutover: \[note\] healthCheckUrl not read' }).Count | Should -Be 1
        }
        It 'the URL of the appliance being replaced is read from its export alone, never from the backup the import made of the replacement' {
            $plan = New-G14Plan
            $run = New-Run @($plan.Row)
            $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @()
            # The pre-change backup of the import: the replacement's own settings.
            $bk = Join-Path $run 'import/UAG1/backup'; $null = New-Item -ItemType Directory -Path $bk -Force
            [IO.File]::WriteAllText((Join-Path $bk 'new.example.test-settings-20261124-130000.json'), '{"systemSettings":{"uagName":"UAG1","healthCheckUrl":"/the-replacement"}}')
            $e = Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50'
            $e.Read | Should -BeFalse; $e.Setting | Should -Be ''; $e.Why | Should -Be 'this run holds no settings export of the row'
            (Get-UagRunExportFiles -RunDir $run -Name 'UAG1' -ExportOnly) | Should -BeNullOrEmpty
            (Get-UagRunExportFiles -RunDir $run -Name 'UAG1').Json | Should -Match 'new\.example\.test-settings' -Because 'an Import run read with -FromRun keeps the backup as its source'
            # The export folder is read when the step records no files.
            $null = Write-OldExport $run '/health-old'
            (Get-UagExportHealthUri -RunDir $run -Name 'UAG1' -Ip0 '192.0.2.50').Setting | Should -Be '/health-old'
        }
    }
}

Describe 'a session refused at the finish costs one browser sign-in, as in 0.11.5' {
    BeforeAll {
        # Every request with the stale cookie of the session answers 401 (a browser session which
        # expired); the sign-in either fails (nobody finished it) or hands a fresh cookie over.
        $script:Reqs = [System.Collections.Generic.List[string]]::new()
        $script:SignIns = 0; $script:SignInWorks = $false; $script:Q1 = $true
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            $c = if ($Headers -is [System.Collections.IDictionary] -and $Headers.Contains('Cookie')) { [string]$Headers['Cookie'] } else { '' }
            $script:Reqs.Add("$Method $Uri $c")
            if ($Uri -like 'https://old.example.test*') { throw "STUB: the old appliance is asked $Method $Uri" }
            if ($c -ne 'fresh') { throw "HTTP 401: $Method $Uri failed (HTTP Basic refused: wrong password, or the local admin is disabled because admin SAML is enabled on the appliance)." }
            if ($Uri -like '*/rest/v1/config/system' -and $Method -eq 'GET') { return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = ([ordered]@{ quiesceMode = $script:Q1; healthCheckUrl = '/health-new' } | ConvertTo-Json) } }
            if ($Uri -like '*/rest/v1/config/system' -and $Method -eq 'PUT') { $script:Q1 = [bool](($Body | ConvertFrom-Json).quiesceMode); return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = '{}' } }
            throw "STUB: unexpected $Method $Uri"
        }
        function Get-UagSamlSession {
            param([string]$HostName, [int]$Port, [string]$Browser, [switch]$SkipCertificateCheck, [string]$LiftedLead)
            $script:SignIns++
            if (-not $script:SignInWorks) { throw 'SAML authentication was not completed within 5 minutes. (stub)' }
            return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = @{ Cookie = 'fresh' }; Kind = 'Cookie'; At = '' }
        }
        function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) return $null }
        function Test-UagHealthUrl { param([string]$Uri, [switch]$SkipCertificateCheck) $v = if ($script:Q1) { 503 } else { 200 }; $script:Reqs.Add("health $Uri $v"); return [pscustomobject]@{ Status = $v; Detail = "HTTP $v" } }
        function New-SamlAuth { return [pscustomobject]@{ Mode = 'SAML'; BaseUri = 'https://new.example.test:9443'; User = 'saml'; Credential = $null; Headers = @{ Cookie = 'stale' }; Token = ''; SkipCertificateCheck = $false; Logins = 1; TimeoutSec = 30
                                                       Saml = @{ CanReauth = $true; HostName = 'new.example.test'; Port = 9443; Browser = ''; Kind = 'Cookie'; Session = $null } } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return $script:NewSaml }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Basic'; BaseUri = 'https://old.example.test:9443'; Headers = @{}; Token = ''; SkipCertificateCheck = $false; Logins = 0 } }
        function Close-UagAuth { param($Auth) }
        function New-F1Run([bool]$InPlace) {
            $row = New-Row @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'good-twonic.ini'; VmName = 'UAG1-OLD' }
            $plan = Get-UagDeployPlan -Row $row -IniPath (Get-FixturePath 'ini/good-twonic.ini') -DeployDir $script:Pkg -PackageRelease '26.09'
            $run = New-Run @($row)
            $dir = Join-Path $run 'export/UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
            $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
            [IO.File]::WriteAllText($json, '{"systemSettings":{"uagName":"UAG1","quiesceMode":false,"healthCheckUrl":"/health-new"},"generalSettings":{"ip0":"192.0.2.50"}}')
            $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            foreach ($s in @(if ($InPlace) { 'shutdown' }) + @('deploy', 'verify', 'verify2')) { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail 'earlier' }
            $null = Write-UagState -RunDir $run -Row $row -State 'verified' -Extra @{ oldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.50' }; oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            $ctx = @{ RunDir = $run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261124-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30
                      InPlace = $InPlace; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true }
            return [pscustomobject]@{ Plan = $plan; Ctx = $ctx; Run = $run }
        }
        function Invoke-F1($F) {
            $script:Reqs.Clear(); $script:SignIns = 0; $script:Q1 = $true; $script:NewSaml = New-SamlAuth
            $text = [System.Collections.Generic.List[string]]::new()
            $rows = . { Invoke-UagCycleRow -Plan $F.Plan -Context $F.Ctx -Resuming $true -Stage 'Finish' } 6>&1 3>&1 |
                    ForEach-Object { if ($_ -is [string] -or $_ -is [System.Management.Automation.InformationRecord] -or $_ -is [System.Management.Automation.WarningRecord]) { $text.Add([string]$_) } else { $_ } }
            return [pscustomobject]@{ Rows = @($rows | ForEach-Object { "$($_.Step):$($_.Result)" }); Flat = (Flat @($text)) }
        }
    }
    It 'in place, nobody finishes the sign-in: one sign-in, at the quiesce read, and the note before the line' {
        $script:SignInWorks = $false
        $o = Invoke-F1 (New-F1Run $true)
        $script:SignIns | Should -Be 1 -Because 'the read of the health URL opens no sign-in; the quiesce read opens the one re-login of the step, as in 0.11.5'
        @($script:Reqs) | Should -Be @('GET https://new.example.test:9443/rest/v1/config/system stale', 'GET https://new.example.test:9443/rest/v1/config/system stale')
        $o.Rows[-1] | Should -Be 'cutover:failed'
        $o.Flat | Should -Match ([regex]::Escape('[note] healthCheckUrl not read from the new appliance (HTTP 401, the session was refused; this read does not sign in again); /favicon.ico, the default, is probed in place of what could not be read'))
        $o.Flat | Should -Match 'the new appliance did not answer the quiesce read'
        $o.Flat.IndexOf('[note] healthCheckUrl not read') | Should -BeLessThan $o.Flat.IndexOf('into service: un-quiesce')
    }
    It 'side by side, nobody finishes the sign-in: one sign-in, and the old appliance is asked nothing' {
        $script:SignInWorks = $false
        $o = Invoke-F1 (New-F1Run $false)
        $script:SignIns | Should -Be 1
        $o.Rows[-1] | Should -Be 'cutover:failed'
        @($script:Reqs | Where-Object { $_ -like '*old.example.test*' }).Count | Should -Be 0 -Because 'the old appliance is quiesced only after the new one answers 200'
    }
    It 'in place, the sign-in at the quiesce read succeeds: one sign-in, the way into service on /favicon.ico as in 0.11.5' {
        $script:SignInWorks = $true
        $o = Invoke-F1 (New-F1Run $true)
        $script:SignIns | Should -Be 1
        $o.Rows[-1] | Should -Be 'cutover:ok'
        $script:Reqs[0] | Should -Be 'GET https://new.example.test:9443/rest/v1/config/system stale' -Because 'the read of the health URL'
        $script:Reqs[1] | Should -Be 'GET https://new.example.test:9443/rest/v1/config/system stale' -Because 'the quiesce read, refused, then the re-login'
        $script:Reqs[2] | Should -Be 'GET https://new.example.test:9443/rest/v1/config/system fresh'
        @($script:Reqs | Where-Object { $_ -like 'health *' }) | Should -Be @('health https://192.0.2.10/favicon.ico 200')
        $o.Flat | Should -Match ([regex]::Escape('[done] UAG1: in service: UAG1 answers 200 on https://192.0.2.10/favicon.ico'))
    }
    It 'a JWT session refused at the read: no login is sent by the read' {
        $auth = [pscustomobject]@{ Mode = 'JWT'; BaseUri = 'https://new.example.test:9443'; User = 'admin'; Credential = [pscredential]::new('admin', (ConvertTo-SecureString 'x' -AsPlainText -Force)); Headers = @{ Authorization = 'Bearer stale' }; Token = 'stale'; SkipCertificateCheck = $false; Logins = 1; TimeoutSec = 30; Saml = $null }
        $script:Reqs.Clear()
        $r = Get-UagLiveHealthUri -Auth $auth -Ip0 '192.0.2.10'
        $r.Read | Should -BeFalse; $r.Uri | Should -Be 'https://192.0.2.10/favicon.ico'
        @($script:Reqs) | Should -Be @('GET https://new.example.test:9443/rest/v1/config/system ') -Because 'no POST /rest/v1/jwt/login'
    }
}

Describe 'the help, the quiesceMode line of a cycle, the import turning admin SAML on' {
    It 'the help of DEPLOYING FROM AN EXPORT says which run folders are passed over' {
        $h = Flat (Out-Lines { Show-Help })
        $h | Should -Match ([regex]::Escape('A row with no baseline yet takes the newest export of the row in a run folder under -OutputRoot, with a note. A run folder is passed over, with a note naming it, when its export was made with -Redact or -AdminUIINI or did not complete, or when its records cannot tell; with none left the dry run stops and names the command.'))
    }
    It 'ConvertTo-UagCycleQuiesceNote: the line of the lint as a note of a cycle; the warning with -ManualCutover side by side' {
        $lint = Get-UagIniLint -Text ($script:GoodText -replace '(?m)^\[General\](\r?\n)', '[General]$1quiesceMode=true$1')
        $w = @($lint.Warnings | Where-Object { $_ -match 'quiesceMode=true: the 26\.09 package honors it' })
        $w.Count | Should -Be 1
        $w[0] | Should -BeExactly 'line 3: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification' -Because 'the text a Deploy keeps, and the one the note is made from'
        (ConvertTo-UagCycleQuiesceNote -Text $w[0]) | Should -BeExactly 'line 3: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; the cut-over un-quiesces it after its checks'
        (ConvertTo-UagCycleQuiesceNote -Text $w[0] -InPlace $true) | Should -BeExactly 'line 3: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; the cycle puts it into service after its checks'
        (ConvertTo-UagCycleQuiesceNote -Text $w[0] -InPlace $true -ManualCutover $true) | Should -Match 'the cycle puts it into service' -Because 'main ignores -ManualCutover in place'
        (ConvertTo-UagCycleQuiesceNote -Text $w[0] -ManualCutover $true) | Should -Be '' -Because 'with -ManualCutover the operator un-quiesces it: the warning stays'
        (ConvertTo-UagCycleQuiesceNote -Text 'added line 3 of the prepared INI: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification') | Should -Match '^added line 3 of the prepared INI: quiesceMode=true: .+the cut-over un-quiesces it after its checks$'
        (ConvertTo-UagCycleQuiesceNote -Text "line 9: [Horizon] blastExternalUrl contains ' #'; both readers keep it as part of the value (no inline comments)") | Should -Be ''
        # Main hands the line over as a note in a cycle only.
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape("`$cq = if (`$Mode -eq 'Cycle') { ConvertTo-UagCycleQuiesceNote -Text ([string]`$w) -InPlace ([bool]`$InPlace) -ManualCutover ([bool]`$ManualCutover) } else { '' }"))
    }
    Context 'the import of a cycle turning admin SAML on, with no console' {
        BeforeAll {
            $script:Touched = [System.Collections.Generic.List[string]]::new()
            function Invoke-UagInPlaceShutdown { param($Plan, [hashtable]$Context, $OldIdentity) $script:Touched.Add('shutdown'); return [pscustomobject]@{ Ok = $false; Rows = @(); OldVm = $null; Stopped = $false } }
            function New-ImpRun($Plan, $ExportOn, [switch]$BackupOnly) {
                $run = New-Run @($Plan.Row)
                $obj = [ordered]@{ systemSettings = [ordered]@{ uagName = 'UAG1' } }
                if ($null -ne $ExportOn) { $obj['adminSAMLSettings'] = [ordered]@{ enable = [bool]$ExportOn } }
                $dir = if ($BackupOnly) { Join-Path $run 'import/UAG1/backup' } else { Join-Path $run 'export/UAG1' }
                $null = New-Item -ItemType Directory -Path $dir -Force
                $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
                [IO.File]::WriteAllText($json, ($obj | ConvertTo-Json -Depth 5))
                $null = Write-UagState -RunDir $run -Row $Plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @(if (-not $BackupOnly) { $json })
                return $run
            }
            function New-ImpCtx([string]$Run, [bool]$Allow = $true) {
                return @{ RunDir = $Run; VcCred = $null; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                          InPlace = $true; BootTimeoutMinutes = 1; ImportAfterDeploy = $true; AllowAdminSamlChange = $Allow }
            }
            $script:LocalPlan = New-TestPlan 1 'local1.ini' @{ AuthMode = 'JWT' }
            $script:SamlPlan = New-TestPlan 1 'saml1.ini' @{ AuthMode = 'JWT' }
            $script:ImpText = "the export of UAG1 has admin SAML on and the INI of its replacement 'UAG1' leaves it off: the import (-ImportAfterDeploy -AllowAdminSamlChange) turns admin SAML on on the replacement, so the run signs in to it through a browser at its second verification; with no console the sign-in cannot open, so the row stops there, its old VM shut down by then and its addresses served by the replacement (it boots in service), until a -Resume of the run at a console signs in. The run is not refused: a row stopped so stops the run at the end of its block unless -ContinueOnError"
        }
        It 'Get-UagCycleImportSamlOnText: the export with admin SAML on and the INI leaving it off; nothing otherwise' {
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:LocalPlan $true) -Name 'UAG1' -Plan $script:LocalPlan -InPlace $true) | Should -BeExactly $script:ImpText
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:LocalPlan $true) -Name 'UAG1' -Plan $script:LocalPlan) | Should -Match ', the old appliance still serving, until a -Resume'
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:LocalPlan $false) -Name 'UAG1' -Plan $script:LocalPlan) | Should -Be ''
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:LocalPlan $null) -Name 'UAG1' -Plan $script:LocalPlan) | Should -Be '' -Because 'an export without the flag says nothing'
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:SamlPlan $true) -Name 'UAG1' -Plan $script:SamlPlan) | Should -Be '' -Because 'an INI turning admin SAML on has its warning in the plan'
            (Get-UagCycleImportSamlOnText -RunDir (New-ImpRun $script:LocalPlan $true -BackupOnly) -Name 'UAG1' -Plan $script:LocalPlan) | Should -Be '' -Because 'the backup of the replacement is never read for the old appliance'
        }
        It 'with no console the row says it once, right after its export, in run.log too, and goes on to its shutdown' {
            function Test-UiInteractive { return $false }
            $script:Touched.Clear()
            $run = New-ImpRun $script:LocalPlan $true
            $lines = Out-Lines { $null = Invoke-UagCycleRow -Plan $script:LocalPlan -Context (New-ImpCtx $run) -Resuming $false -Stage Shutdown }
            @($lines | Where-Object { $_ -match '\[warn\] the export of UAG1 has admin SAML on' }).Count | Should -Be 1
            (Flat $lines) | Should -Match ([regex]::Escape("[warn] $($script:ImpText)"))
            $script:Touched | Should -Contain 'shutdown' -Because 'nothing is refused'
            @(Get-Content -LiteralPath (Join-Path $run 'run.log') | Where-Object { $_ -match 'cycle UAG1 import-admin-saml the export of UAG1 has admin SAML on' }).Count | Should -Be 1
        }
        It 'on a console, and without -AllowAdminSamlChange, the warning is not said' {
            function Test-UiInteractive { return $true }
            $run = New-ImpRun $script:LocalPlan $true
            (Flat (Out-Lines { $null = Invoke-UagCycleRow -Plan $script:LocalPlan -Context (New-ImpCtx $run) -Resuming $false -Stage Shutdown })) | Should -Not -Match 'turns admin SAML on on the replacement, so the run signs in'
            function Test-UiInteractive { return $false }
            $run2 = New-ImpRun $script:LocalPlan $true
            $f = Flat (Out-Lines { $null = Invoke-UagCycleRow -Plan $script:LocalPlan -Context (New-ImpCtx $run2 $false) -Resuming $false -Stage Shutdown })
            $f | Should -Match 'which the admin SAML guard refuses without -AllowAdminSamlChange' -Because 'the refusal of 0.10.1 comes first, as before'
            $f | Should -Not -Match 'turns admin SAML on on the replacement, so the run signs in'
        }
    }
}

Describe 'the warnings of a cycle row are kept in the error log of the run' {
    # Three warnings have an entry in the error log next to their console line (the two health URL
    # settings which differ, at the finish in place and at the cut-over side by side; the import
    # turning admin SAML on with no console). The tests above read the console, cutover.txt and
    # run.log; these read the error log. The stand-ins are the ones of the health URL tests above,
    # as far as a finish and a shutdown stage need them.
    BeforeAll {
        $script:New8 = 'https://new.example.test:9443'; $script:Old8 = 'https://old.example.test:9443'
        $script:Q8 = @{}
        function Invoke-UagRequest {
            param([string]$Method, [string]$Uri, $Headers, $Body, [string]$Accept, [string]$ExpectContentType, [int]$TimeoutSec, [switch]$SkipCertificateCheck)
            if ($Method -eq 'GET' -and $Uri -eq "$($script:New8)/rest/v1/config/system") { return [pscustomobject]@{ StatusCode = 200; ContentType = 'application/json'; Content = ([ordered]@{ quiesceMode = $true; healthCheckUrl = '/health-new' } | ConvertTo-Json) } }
            throw "STUB: unexpected $Method $Uri"
        }
        function Get-UagQuiesceMode { param([string]$Token) return $script:Q8[$script:UagLiftedAuth.BaseUri] }
        function Set-UagQuiesceMode { param([string]$Token, [bool]$Enable) $script:Q8[$script:UagLiftedAuth.BaseUri] = $Enable }
        function Wait-UagQuiesceSettle { param([string]$Token, [bool]$Enable, [int]$TimeoutSeconds, [int]$PollSeconds) return $null }
        # The health answer follows the quiesce flag of the appliance the URL belongs to (ip0 192.0.2.10: the new one).
        function Test-UagHealthUrl { param([string]$Uri, [switch]$SkipCertificateCheck) $b = if ($Uri -like 'https://192.0.2.10/*') { $script:New8 } else { $script:Old8 }; $v = if ($script:Q8[$b]) { 503 } else { 200 }; return [pscustomobject]@{ Status = $v; Detail = "HTTP $v" } }
        function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) return [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:New8; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Open-UagRowAuth { param($Row, [hashtable]$Context, [string]$BaseUri) return [pscustomobject]@{ Mode = 'Basic'; BaseUri = $script:Old8; Headers = @{}; Token = ''; SkipCertificateCheck = $false } }
        function Close-UagAuth { param($Auth) }
        function Invoke-UagInPlaceShutdown { param($Plan, [hashtable]$Context, $OldIdentity) return [pscustomobject]@{ Ok = $false; Rows = @(); OldVm = $null; Stopped = $false } }
        # A row past its second verification, its export holding another health URL than the new appliance.
        function New-Row8 {
            $row = New-Row @{ Name = 'UAG1'; Fqdn = 'old1.example.test'; IniFile = 'good-twonic.ini'; VmName = 'UAG1-OLD' }
            $plan = Get-UagDeployPlan -Row $row -IniPath (Get-FixturePath 'ini/good-twonic.ini') -DeployDir $script:Pkg -PackageRelease '26.09'
            $run = New-Run @($row)
            $dir = Join-Path $run 'export/UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
            $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
            [IO.File]::WriteAllText($json, '{"systemSettings":{"uagName":"UAG1","quiesceMode":false,"healthCheckUrl":"/health-old"},"generalSettings":{"ip0":"192.0.2.50","ip1":"198.51.100.50"}}')
            $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
            foreach ($s in 'shutdown', 'deploy', 'verify', 'verify2') { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail 'earlier' }
            $null = Write-UagState -RunDir $run -Row $row -State 'verified' -Extra @{ oldIdentity = [pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.50'; Ip1 = '198.51.100.50' }; oldVm = @{ name = 'UAG1-OLD'; id = 'vm-9'; powerStateBefore = 'POWERED_ON' } }
            return [pscustomobject]@{ Plan = $plan; Run = $run }
        }
        function Invoke-Finish8($F, [bool]$InPlace) {
            $script:Q8 = @{ $script:New8 = $true; $script:Old8 = $false }
            $ctx = @{ RunDir = $F.Run; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; Stamp = '20261124-120000'; TimeoutSec = 30; SkipCertificateCheck = $false
                      BackupOptions = @{ NoCertificates = $true; NoSamlMetadata = $true; SamlSpHostName = '' }; ImportAfterDeploy = $false; ManualCutover = $false; RetireOld = $false; CutoverWaitSeconds = 30
                      InPlace = $InPlace; ShutdownWaitSeconds = 60; DrainSeconds = 0; VcCred = $null; NoAddressProbe = $true }
            $rows = @(. { Invoke-UagCycleRow -Plan $F.Plan -Context $ctx -Resuming $true -Stage 'Finish' } 6>$null 3>$null | Where-Object { $_ -isnot [string] })
            return @($rows | ForEach-Object { "$($_.Step):$($_.Result)" })
        }
        # The error log of a run folder, where Open-UagErrorLog puts it; the entries of the other tests of this file go nowhere.
        function Use-ErrorLog([string]$Run) { $script:ErrorPath = Join-Path $Run 'errors.log'; $script:ErrorHeld = $null; return $script:ErrorPath }
    }
    BeforeEach { $script:ErrorPathWas = $script:ErrorPath; $script:ErrorHeldWas = $script:ErrorHeld }
    AfterEach { $script:ErrorPath = $script:ErrorPathWas; $script:ErrorHeld = $script:ErrorHeldWas }
    It 'the finish in place: the two health URL settings which differ, one entry at the stage cutover' {
        $f = New-Row8
        $log = Use-ErrorLog $f.Run
        (Invoke-Finish8 $f $true)[-1] | Should -Be 'cutover:ok' -Because 'a warning, no stop'
        $hit = @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'healthCheckUrl differs' })
        $hit.Count | Should -Be 1 -Because 'the warning of the finish is kept where a run is read afterwards'
        $hit[0] | Should -Match ('\[ERROR\] \[cutover\] ' + [regex]::Escape("[warn] UAG1: healthCheckUrl differs: the new appliance holds '/health-new', the appliance it replaces held '/health-old' (its export of this run)."))
    }
    It 'the cut-over side by side: the same warning in its side-by-side words, one entry at the stage cutover' {
        $f = New-Row8
        $log = Use-ErrorLog $f.Run
        (Invoke-Finish8 $f $false)[-1] | Should -Be 'cutover:ok'
        $hit = @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'healthCheckUrl differs' })
        $hit.Count | Should -Be 1
        $hit[0] | Should -Match ('\[ERROR\] \[cutover\] ' + [regex]::Escape("[warn] UAG1: healthCheckUrl differs: the new appliance holds '/health-new', the old appliance '/health-old' (its export of this run). A load balancer probes one URL on every member of its pool"))
    }
    It 'the same setting on both appliances: no entry' {
        $f = New-Row8
        $json = @(Get-ChildItem -LiteralPath (Join-Path $f.Run 'export/UAG1') -Filter '*.json')[0].FullName
        [IO.File]::WriteAllText($json, [IO.File]::ReadAllText($json).Replace('/health-old', '/health-new'))
        $log = Use-ErrorLog $f.Run
        (Invoke-Finish8 $f $true)[-1] | Should -Be 'cutover:ok'
        @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | Where-Object { $_ -match 'healthCheckUrl differs' } }).Count | Should -Be 0
    }
    It 'the import of a cycle turning admin SAML on, with no console: one entry at the stage pre-deploy, right after the export' {
        function Test-UiInteractive { return $false }
        $plan = New-TestPlan 1 'local1.ini' @{ AuthMode = 'JWT' }
        $run = New-Run @($plan.Row)
        $dir = Join-Path $run 'export/UAG1'; $null = New-Item -ItemType Directory -Path $dir -Force
        $json = Join-Path $dir 'old1.example.test-settings-20261124-120000.json'
        [IO.File]::WriteAllText($json, '{"systemSettings":{"uagName":"UAG1"},"adminSAMLSettings":{"enable":true}}')
        $null = Write-UagState -RunDir $run -Row $plan.Row -State 'exported' -Step 'export' -Result 'ok' -Detail 'stub' -Files @($json)
        $log = Use-ErrorLog $run
        $ctx = @{ RunDir = $run; VcCred = $null; Credential = $null; NewCredential = $null; SamlSessions = @{}; Browser = ''; InProcess = $true; TimeoutSec = 30; SkipCertificateCheck = $false
                  InPlace = $true; BootTimeoutMinutes = 1; ImportAfterDeploy = $true; AllowAdminSamlChange = $true }
        $null = . { Invoke-UagCycleRow -Plan $plan -Context $ctx -Resuming $false -Stage Shutdown } 6>$null 3>$null
        $hit = @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'the export of UAG1 has admin SAML on' })
        $hit.Count | Should -Be 1
        $hit[0] | Should -Match ('\[ERROR\] \[pre-deploy\] ' + [regex]::Escape("[warn] the export of UAG1 has admin SAML on and the INI of its replacement 'UAG1' leaves it off: the import (-ImportAfterDeploy -AllowAdminSamlChange) turns admin SAML on on the replacement"))
    }
}
