# UAG-Automated-Deploy.ps1 0.11.0: a row deployed
# from an export, with no hand-made INI.
# 1. The baseline: the export of each appliance the administrator saved as
#    right (-Mode Export -SaveBaseline), one folder per row.
# 2. Where a row takes its INI from: a kept INI (IniFile), else the export of
#    the row CloneFrom names, else its own; from the baseline, else from the
#    newest run folder, else an error naming the command.
# 3. A row deployed from an export: the side files are read from the folder
#    of the INI, and the plan says what an export cannot give.
# Nothing here reaches a network: every function under test works on files of
# a temporary folder.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0110-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:Ova = Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText($script:Ova, '')
    $script:Golden = Get-Content (Get-FixturePath 'ini-golden/uag3-full.deploy.ini') -Raw
    $script:IdpXml = '<EntityDescriptor xmlns="urn:oasis:names:tc:SAML:2.0:metadata" entityID="https://idp.example.test"><IDPSSODescriptor/></EntityDescriptor>'
    # A stand-in export of one row in a run folder: the golden deployment INI with its side-file
    # pointers written as an export writes them, by the full path of the export folder.
    # 0.11.6: the run folder as the script leaves it, so the fallback reads it as an
    # export fit to deploy from: manifest.json (the mode from the name of the run, neither export
    # switch) and the state file of the row with its export step ok (Set-ExportState).
    function New-Export([string]$OutputRoot, [string]$RunName, [string]$Name, [string]$Stamp = '20261122-090000', [string]$Marker = '') {
        $run = Join-Path (Join-Path $OutputRoot 'runs') $RunName
        $exp = Join-Path (Join-Path $run 'export') $Name
        $null = New-Item -ItemType Directory -Path $exp -Force
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $mode = if ($RunName -match '-cycle$') { 'Cycle' } else { 'Export' }
        [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ([ordered]@{ script = 'UAG-Automated-Deploy.ps1'; mode = $mode; parameters = [ordered]@{ Mode = $mode; Redact = $false; AdminUIINI = $false } } | ConvertTo-Json -Depth 5))
        Set-ExportState $run $Name 'ok'
        $stem = Join-Path $exp "$($Name.ToLowerInvariant())-adm.example.test-settings-$Stamp"
        $text = $script:Golden.Replace('STEM-', "$stem-")
        if ($Marker) { $text = $text.Replace('healthCheckUrl=/favicon.ico', "healthCheckUrl=/$Marker") }
        [IO.File]::WriteAllText("$stem.ini", $text, [Text.UTF8Encoding]::new($false))
        foreach ($m in [regex]::Matches($text, [regex]::Escape($stem) + '-[A-Za-z0-9.-]+')) {
            if ($m.Value -notmatch '\.ini$') { [IO.File]::WriteAllText($m.Value, $(if ($m.Value -match '\.xml$') { $script:IdpXml } else { 'side file' })) }
        }
        [IO.File]::WriteAllText("$stem.json", '{}')
        [IO.File]::WriteAllText((Join-Path $exp "$Name.adminui-export.ini"), "[General]`n")
        return [pscustomobject]@{ Run = $run; Dir = $exp; Ini = "$stem.ini" }
    }
    function Set-ExportState([string]$Run, [string]$Name, [string]$Result) {
        Write-Utf8File -Path (Join-Path (Join-Path $Run 'state') "$Name.json") -Text ([ordered]@{ name = $Name; state = $(if ($Result -eq 'ok') { 'exported' } else { 'failed' }); steps = [ordered]@{ export = [ordered]@{ result = $Result; files = @() } } } | ConvertTo-Json -Depth 6)
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag3-adm.example.test'; Name = 'UAG3'; Environment = 'Prod'; Port = 9443; IniFile = ''; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = ''; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Over([string]$Section, [string]$Key, [string]$Value) { return [pscustomobject]@{ Section = $Section; Key = $Key; Value = $Value; Header = "[$Section] $Key" } }
    function New-Ctx([hashtable]$Over) {
        $c = @{ Interactive = $false; DeployDir = $script:Pkg; NoVCenterCheck = $true; NoPlacementDiscovery = $true; OvaPath = $script:Ova; Answers = @{}; Sessions = @{} }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    # A row with its source resolved, as main does it.
    function Set-Source($Row, $Source) {
        foreach ($kv in @{ IniPath = [string]$Source.Path; SourceKind = [string]$Source.Kind; SourceName = [string]$Source.SourceName }.GetEnumerator()) { $Row | Add-Member -NotePropertyName $kv.Key -NotePropertyValue $kv.Value -Force }
        return $Row
    }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The baseline folder' {
    It 'is a folder named baseline next to the workbook, or the folder given' {
        $wbDir = Join-Path $script:Work 'wb1'; $null = New-Item -ItemType Directory -Path $wbDir -Force
        $wb = Join-Path $wbDir 'uags.csv'; [IO.File]::WriteAllText($wb, "Fqdn,Name`n")
        (Resolve-UagBaselineRoot -BaselineFolder '' -Workbook $wb) | Should -Be (Join-Path $wbDir 'baseline')
        (Resolve-UagBaselineRoot -BaselineFolder (Join-Path $script:Work 'elsewhere') -Workbook $wb) | Should -Be (Join-Path $script:Work 'elsewhere')
        (Get-UagBaselineDir -BaselineRoot (Join-Path $wbDir 'baseline') -Name 'UAG3') | Should -Be (Join-Path (Join-Path $wbDir 'baseline') 'UAG3')
    }
    It 'finds the deployment INI of an export: the newest stamp, never the Admin UI record' {
        $d = Join-Path $script:Work 'find'; $null = New-Item -ItemType Directory -Path $d -Force
        (Find-UagExportIni -Dir $d) | Should -Be ''
        (Find-UagExportIni -Dir (Join-Path $d 'missing')) | Should -Be ''
        foreach ($n in 'h-settings-20261101-080000.ini', 'h-settings-20261122-090000.ini', 'h-settings-20261110-235959.ini', 'UAG3.adminui-export.ini', 'h-settings-20261122-090000.json', 'zzz.ini') { [IO.File]::WriteAllText((Join-Path $d $n), '') }
        (Split-Path -Leaf (Find-UagExportIni -Dir $d)) | Should -Be 'h-settings-20261122-090000.ini'
    }
    It 'saves the export of a row as its baseline, with every file and a record, and keeps the one before once' {
        $out = Join-Path $script:Work 'save-out'; $root = Join-Path $script:Work 'save-base'
        $e1 = New-Export $out '20261122-090000-export' 'UAG3' '20261122-090000' 'first'
        $b1 = Save-UagBaseline -BaselineRoot $root -Name 'UAG3' -RunDir $e1.Run
        $b1.Dir | Should -Be (Join-Path $root 'UAG3'); $b1.Previous | Should -BeFalse
        $b1.Files | Should -Be @(Get-ChildItem -LiteralPath $e1.Dir -File).Count
        @(Get-ChildItem -LiteralPath $b1.Dir -File | ForEach-Object Name | Sort-Object) | Should -Be (@(@(Get-ChildItem -LiteralPath $e1.Dir -File | ForEach-Object Name) + 'baseline.json') | Sort-Object)
        $info = Get-UagBaselineInfo -Dir $b1.Dir
        $info.name | Should -Be 'UAG3'; $info.fromRun | Should -Be '20261122-090000-export'; $info.version | Should -Be $script:Version
        [string]$info.savedAt | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$'
        @($info.files).Count | Should -Be $b1.Files
        # A second and a third save: one baseline before is kept, the older one goes.
        $e2 = New-Export $out '20261123-090000-export' 'UAG3' '20261123-090000' 'second'
        (Save-UagBaseline -BaselineRoot $root -Name 'UAG3' -RunDir $e2.Run).Previous | Should -BeTrue
        $e3 = New-Export $out '20261124-090000-export' 'UAG3' '20261124-090000' 'third'
        $null = Save-UagBaseline -BaselineRoot $root -Name 'UAG3' -RunDir $e3.Run
        @(Get-ChildItem -LiteralPath $root -Directory | ForEach-Object Name | Sort-Object) | Should -Be @('UAG3', 'UAG3.previous')
        (Get-Content -LiteralPath (Find-UagExportIni -Dir (Join-Path $root 'UAG3')) -Raw) | Should -Match 'healthCheckUrl=/third'
        (Get-Content -LiteralPath (Find-UagExportIni -Dir (Join-Path $root 'UAG3.previous')) -Raw) | Should -Match 'healthCheckUrl=/second'
    }
    It 'refuses an export with no deployment INI and leaves the baseline as it was' {
        $out = Join-Path $script:Work 'noini-out'; $root = Join-Path $script:Work 'noini-base'
        $e1 = New-Export $out '20261122-090000-export' 'UAG3'
        $null = Save-UagBaseline -BaselineRoot $root -Name 'UAG3' -RunDir $e1.Run
        $e2 = New-Export $out '20261123-090000-export' 'UAG3' '20261123-090000'
        Remove-Item -LiteralPath $e2.Ini -Force
        { Save-UagBaseline -BaselineRoot $root -Name 'UAG3' -RunDir $e2.Run } | Should -Throw '*holds no deployment INI*'
        (Split-Path -Leaf (Find-UagExportIni -Dir (Join-Path $root 'UAG3'))) | Should -Match '20261122-090000'
        Test-Path (Join-Path $root 'UAG3.previous') | Should -BeFalse
    }
    It 'saves the baselines of an Export run: the rows exported, never a row which failed' {
        $out = Join-Path $script:Work 'run-out'; $root = Join-Path $script:Work 'run-base'
        $e = New-Export $out '20261122-090000-export' 'UAG3'
        $null = New-Export $out '20261122-090000-export' 'UAG4'
        Set-ExportState $e.Run 'UAG3' 'ok'; Set-ExportState $e.Run 'UAG4' 'failed'
        $rows = @((New-Row @{ Name = 'UAG3' }), (New-Row @{ Name = 'UAG4' }), (New-Row @{ Name = 'UAG5' }))
        $flat = Flat (Out-Lines { Save-UagRunBaselines -Rows $rows -RunDir $e.Run -BaselineRoot $root })
        $flat | Should -Match 'Baselines \(-SaveBaseline\), under '
        $flat | Should -Match 'UAG3: \d+ file\(s\) saved as its baseline'
        $flat | Should -Match 'UAG4: not exported in this run; its baseline is left as it is'
        $flat | Should -Match 'UAG5: not exported in this run'
        Test-Path (Join-Path $root 'UAG3') | Should -BeTrue
        Test-Path (Join-Path $root 'UAG4') | Should -BeFalse
        (Get-Content -LiteralPath (Join-Path $e.Run 'run.log') -Raw) | Should -Match 'baseline UAG3 saved '
    }
    It 'finds the newest export of a row in the run folders' {
        $out = Join-Path $script:Work 'runs-out'
        $null = New-Export $out '20261120-080000-export' 'UAG3' '20261120-080000'
        $new = New-Export $out '20261122-100000-cycle' 'UAG3' '20261122-100500'
        $null = New-Export $out '20261123-100000-export' 'UAG4' '20261123-100000'
        $hit = Find-UagRunExportIni -OutputRoot $out -Name 'UAG3'
        $hit.Path | Should -Be $new.Ini; $hit.Run | Should -Be $new.Run
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG9') | Should -BeNullOrEmpty
        (Find-UagRunExportIni -OutputRoot (Join-Path $script:Work 'no-such') -Name 'UAG3') | Should -BeNullOrEmpty
    }
}

Describe 'Where a row takes its INI from' {
    BeforeAll {
        $script:SOut = Join-Path $script:Work 'src-out'; $script:SBase = Join-Path $script:Work 'src-base'
        $script:SIni = Join-Path $script:Work 'src-ini'; $null = New-Item -ItemType Directory -Path $script:SIni -Force
        [IO.File]::WriteAllText((Join-Path $script:SIni 'kept.ini'), "[General]`nname=KEPT`n")
        $e = New-Export $script:SOut '20261122-090000-export' 'UAG3'
        $null = Save-UagBaseline -BaselineRoot $script:SBase -Name 'UAG3' -RunDir $e.Run
        $null = New-Export $script:SOut '20261122-110000-export' 'UAG5' '20261122-110000'
        $script:Names = @('UAG3', 'UAG5', 'UAG7', 'UAG9')
        function Get-Source($Row) { return (Resolve-UagRowSource -Row $Row -IniRoot $script:SIni -BaselineRoot $script:SBase -OutputRoot $script:SOut -RowNames $script:Names) }
    }
    It 'takes the kept INI when IniFile names one, as before, and says a CloneFrom next to it is not used' {
        $s = Get-Source (New-Row @{ IniFile = 'kept.ini' })
        $s.Kind | Should -Be 'ini'; $s.Path | Should -Be (Join-Path $script:SIni 'kept.ini'); $s.SourceName | Should -Be ''; $s.Error | Should -Be ''
        @($s.Notes).Count | Should -Be 0
        $s2 = Get-Source (New-Row @{ IniFile = 'kept'; CloneFrom = 'UAG5' })
        $s2.Kind | Should -Be 'ini'
        $s2.Notes | Should -Be @("CloneFrom 'UAG5' is not used: IniFile names the INI of the row")
        (Get-Source (New-Row @{ IniFile = 'nope.ini' })).Error | Should -Match '^IniFile not found: .*nope\.ini$'
        (Get-Source (New-Row @{ IniFile = 'k*.ini' })).Error | Should -Be 'IniFile holds a wildcard character; name one file'
    }
    It 'takes the baseline of the row itself when IniFile is blank' {
        $s = Get-Source (New-Row @{ Name = 'UAG3' })
        $s.Kind | Should -Be 'baseline'; $s.SourceName | Should -Be 'UAG3'; $s.Error | Should -Be ''
        $s.Path | Should -Be (Find-UagExportIni -Dir (Join-Path $script:SBase 'UAG3'))
        $s.Notes[0] | Should -Match '^deploys from the baseline of UAG3 \(saved \d{4}-\d{2}-\d{2} \d{2}:\d{2}\): '
    }
    It 'takes the baseline of the row CloneFrom names, whatever the letter case, and its own when it names itself' {
        $s = Get-Source (New-Row @{ Name = 'UAG9'; CloneFrom = 'uag3' })
        $s.Kind | Should -Be 'baseline'; $s.SourceName | Should -Be 'UAG3'
        $self = Get-Source (New-Row @{ Name = 'UAG3'; CloneFrom = 'UAG3' })
        $self.Kind | Should -Be 'baseline'; $self.SourceName | Should -Be 'UAG3'
    }
    It 'refuses a CloneFrom naming no row' {
        $s = Get-Source (New-Row @{ Name = 'UAG9'; CloneFrom = 'NOPE' })
        $s.Kind | Should -Be 'none'
        $s.Error | Should -Be "CloneFrom 'NOPE' names no row of the workbook (the Name of a row is expected)"
    }
    It 'falls back on the newest export of a run folder when the row has no baseline, and says so' {
        $s = Get-Source (New-Row @{ Name = 'UAG5' })
        $s.Kind | Should -Be 'run'; $s.SourceName | Should -Be 'UAG5'
        $s.Path | Should -Match '20261122-110000-export'
        $s.Notes[0] | Should -Match '^no baseline of UAG5 yet: the newest export of a run folder is used \(.*\)\. -Mode Export -SaveBaseline makes an export the baseline$'
    }
    It 'names the command when the row has no export at all' {
        $s = Get-Source (New-Row @{ Name = 'UAG7' })
        $s.Kind | Should -Be 'none'; $s.Path | Should -Be ''
        $s.Error | Should -Match '^IniFile is blank and no export of UAG7 was found: no baseline \(.*UAG7\) and no export in a run folder under .*runs\. Save one with -Mode Export -SaveBaseline -Only UAG7, or name a kept INI in IniFile$'
    }
    It 'gives the checks of every enabled row the INI main resolved, and a name for it' {
        $row = Set-Source (New-Row @{ Name = 'UAG9'; CloneFrom = 'UAG3' }) (Get-Source (New-Row @{ Name = 'UAG9'; CloneFrom = 'UAG3' }))
        (Get-UagRowIniPath -Row $row -IniRoot $script:SIni) | Should -Be $row.IniPath
        (Get-UagRowIniLabel -Row $row) | Should -Be 'the export of UAG3'
        (Get-UagRowIniPath -Row (New-Row @{ IniFile = 'kept.ini' }) -IniRoot $script:SIni) | Should -Be (Join-Path $script:SIni 'kept.ini')
        (Get-UagRowIniLabel -Row (New-Row @{ IniFile = 'kept.ini' })) | Should -Be 'kept.ini'
        (Get-UagRowIniPath -Row (New-Row @{}) -IniRoot $script:SIni) | Should -Be ''
    }
}

Describe 'A row deployed from an export' {
    BeforeAll {
        $script:DOut = Join-Path $script:Work 'dep-out'; $script:DBase = Join-Path $script:Work 'dep-base'
        $e = New-Export $script:DOut '20261122-090000-export' 'UAG3'
        $null = Save-UagBaseline -BaselineRoot $script:DBase -Name 'UAG3' -RunDir $e.Run
        # The run folder is gone (another machine, or cleaned up): the baseline stands alone.
        Remove-Item -LiteralPath $script:DOut -Recurse -Force
        $script:Names = @('UAG3', 'UAG9')
        function Get-Row([hashtable]$Over) {
            $r = New-Row $Over
            return (Set-Source $r (Resolve-UagRowSource -Row $r -IniRoot $script:Work -BaselineRoot $script:DBase -OutputRoot $script:DOut -RowNames $script:Names))
        }
    }
    It 'reads the side files from the folder of the baseline, wherever the export was written' {
        $row = Get-Row @{ NewName = 'UAG3-2609' }
        $p = Get-UagPreparedIni -Row $row -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        $p.Errors | Should -BeNullOrEmpty
        $ptr = @($p.Fills | Where-Object { $_.Origin -like 'the side file next to the INI of the export*' })
        @($ptr | ForEach-Object { "[$($_.Section)] $($_.Key)" }) | Should -Be @('[General] sshPublicKey1', '[Horizon] proxyBlastPemCert', '[Horizon] trustedCert1', '[IDPExternalMetadata1] metadataXmlFile')
        $dir = Join-Path $script:DBase 'UAG3'
        foreach ($f in $ptr) { (Split-Path -Parent $f.Value) | Should -Be $dir; Test-Path -LiteralPath $f.Value -PathType Leaf | Should -BeTrue }
        # 0.11.5: one group in the block of the plan, the reason said once in its heading.
        foreach ($f in $ptr) { $f.Source | Should -BeExactly 'the side files next to the INI of the export'; $f.SourceDetail | Should -BeExactly 'the export named each under the folder it was written to' }
        $block = @(Get-UagPreparedLines -Plans @([pscustomobject]@{ Name = 'UAG3'; Prepared = $p }))
        $at = [array]::IndexOf($block, '    From the side files next to the INI of the export')
        $at | Should -BeGreaterThan 0
        $block[$at + 1] | Should -BeExactly '    (the export named each under the folder it was written to):' -Because 'the detail of a heading is wrapped as one part, its words kept together'
        $block[$at + 2] | Should -Match '^      sshPublicKey1 +' -Because 'the fills of the group follow in their order'
        $block[$at + 2] | Should -Match ([regex]::Escape($dir))
        $p.Text | Should -Not -Match ([regex]::Escape($script:DOut)) -Because 'nothing points into the run folder any more'
        # The plan: no file is missing; what is left is the placement this test turned off.
        $plan = Get-UagDeployPlan -Row $row -IniPath $row.IniPath -DeployDir $script:Pkg -Prepared $p 6>$null
        @($plan.AllErrors | Where-Object { $_ -match 'not found' }).Count | Should -Be 0
        [string]$plan.VmName | Should -BeExactly 'UAG3-2609'
        ($plan.AllWarnings -join "`n") | Should -Not -Match 'key\(s\) with an empty value' -Because 'the INI of an export always holds empty keys; the list says nothing about such a row'
        (Get-Content -LiteralPath $row.IniPath -Raw) | Should -Match ([regex]::Escape($script:DOut)) -Because 'the INI of the baseline itself is never written'
    }
    It 'follows a pointer written on another system by its file name' {
        $root = Join-Path $script:Work 'win-base'; $dir = Join-Path $root 'UAG3'; $null = New-Item -ItemType Directory -Path $dir -Force
        $stem = 'uag3-adm.example.test-settings-20261122-090000'
        [IO.File]::WriteAllText((Join-Path $dir "$stem.ini"), $script:Golden.Replace('STEM-', "C:\Users\admin\UAG-Automation\runs\20261122-090000-export\export\UAG3\$stem-"), [Text.UTF8Encoding]::new($false))
        foreach ($n in 'General-sshPublicKey1.pub', 'Horizon-proxyBlastPemCert.pem', 'Horizon-trustedCert1.pem') { [IO.File]::WriteAllText((Join-Path $dir "$stem-$n"), 'side file') }
        [IO.File]::WriteAllText((Join-Path $dir "$stem-IDPExternalMetadata1-metadataXmlFile.xml"), $script:IdpXml)
        $row = New-Row @{}
        $row = Set-Source $row (Resolve-UagRowSource -Row $row -IniRoot $script:Work -BaselineRoot $root -OutputRoot '' -RowNames @('UAG3'))
        $p = Get-UagPreparedIni -Row $row -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        @($p.Fills | Where-Object { $_.Origin -like 'the side file next to*' }).Count | Should -Be 4
        # 0.11.20: the pointers of the other system are gone (the temporary folder of a Windows runner sits under C:\Users too).
        $p.Text | Should -Not -Match ([regex]::Escape('C:\Users\admin\UAG-Automation\runs'))
    }
    It 'changes no pointer of an export read where it was written, and none of a kept INI' {
        $out = Join-Path $script:Work 'inplace-out'
        $e = New-Export $out '20261122-090000-export' 'UAG3'
        $row = New-Row @{}
        $row = Set-Source $row (Resolve-UagRowSource -Row $row -IniRoot $script:Work -BaselineRoot (Join-Path $script:Work 'no-base') -OutputRoot $out -RowNames @('UAG3'))
        $row.SourceKind | Should -Be 'run'
        $p = Get-UagPreparedIni -Row $row -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        @($p.Fills | Where-Object { $_.Origin -like 'the side file next to*' }).Count | Should -Be 0
        # A kept INI whose pointer is not found stays an error: nothing is guessed for it.
        $keptDir = Join-Path $script:Work 'kept'; $null = New-Item -ItemType Directory -Path $keptDir -Force
        $kept = Join-Path $keptDir 'kept.ini'
        [IO.File]::WriteAllText($kept, $script:Golden.Replace('STEM-', '/nowhere/x-'), [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $keptDir 'x-Horizon-trustedCert1.pem'), 'side file')
        $krow = New-Row @{ IniFile = 'kept.ini' }
        $krow = Set-Source $krow (Resolve-UagRowSource -Row $krow -IniRoot $keptDir -BaselineRoot '' -OutputRoot '' -RowNames @('UAG3'))
        $kp = Get-UagPreparedIni -Row $krow -IniPath $krow.IniPath -Context (New-Ctx @{}) 6>$null
        @($kp.Fills | Where-Object { $_.Origin -like 'the side file next to*' }).Count | Should -Be 0
    }
    It 'never moves a pointer an override column of the row set, whatever the baseline folder holds' {
        # A file of the administrator, outside the baseline, whose name a side file of the baseline shares.
        $mine = Join-Path $script:Work 'mine'; $null = New-Item -ItemType Directory -Path $mine -Force
        $side = @(Get-ChildItem -LiteralPath (Join-Path $script:DBase 'UAG3') -File | Where-Object { $_.Name -like '*-Horizon-trustedCert1.pem' })[0]
        $own = Join-Path $mine $side.Name
        [IO.File]::WriteAllText($own, 'the file of the administrator')
        $row = Get-Row @{ Overrides = @((New-Over 'Horizon' 'trustedCert1' $own)) }
        $p = Get-UagPreparedIni -Row $row -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        $p.Errors | Should -BeNullOrEmpty
        $set = @($p.Fills | Where-Object { $_.Section -eq 'Horizon' -and $_.Key -eq 'trustedCert1' })
        $set.Count | Should -Be 1 -Because 'the cell of the row is the one edit of this key'
        $set[0].Value | Should -BeExactly $own
        $set[0].Origin | Should -Not -BeLike 'the side file next to*'
        $p.Text | Should -Match ([regex]::Escape("trustedCert1=$own"))
        # The other pointers of the export still follow the baseline.
        @($p.Fills | Where-Object { $_.Origin -like 'the side file next to*' }).Count | Should -Be 3
    }
    It 'says what an export cannot give: the two interface certificates and the settings its INI does not carry' {
        $row = Get-Row @{}
        $p = Get-UagPreparedIni -Row $row -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        $w = $p.Warnings -join "`n"
        $w | Should -Match '\[SSLCert\] and \[SSLCertAdmin\] name no certificate: an export never holds a private key, so the new appliance generates its own self-signed certificate for the Internet and the Admin interface'
        $w | Should -Match 'this INI comes from the export of UAG3: it carries the system settings, the edge services'
        $w | Should -Match 'It does not carry authentication methods \(certificate, RADIUS, RSA SecurID\), JWT, outbound proxy, endpoint compliance, Workspace ONE Intelligence and OIDC settings or Kerberos keytabs\. A cycle with -ImportAfterDeploy brings them'
        # With the import of a cycle the same warning says the import brings them.
        $p2 = Get-UagPreparedIni -Row (Get-Row @{}) -IniPath $row.IniPath -Context (New-Ctx @{ ImportAfterDeploy = $true }) 6>$null
        ($p2.Warnings -join "`n") | Should -Match 'Kerberos keytabs; the import after the deployment brings them \(but for secrets and keytabs\)'
        # A certificate named by an override column: only the other interface is said.
        $pfx = Join-Path $script:Work 'internet.pfx'; [IO.File]::WriteAllText($pfx, 'not a real pfx')
        $p3 = Get-UagPreparedIni -Row (Get-Row @{ Overrides = @((New-Over 'SSLCert' 'pfxCerts' $pfx)) }) -IniPath $row.IniPath -Context (New-Ctx @{}) 6>$null
        ($p3.Warnings -join "`n") | Should -Match '\[SSLCertAdmin\] names no certificate: .* self-signed certificate for the Admin interface'
        ($p3.Warnings -join "`n") | Should -Not -Match '\[SSLCert\] and'
        # A kept INI gets neither warning.
        $keptIni = Join-Path $script:Work 'plain.ini'; [IO.File]::WriteAllText($keptIni, (Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw))
        $kp = Get-UagPreparedIni -Row (New-Row @{ IniFile = 'plain.ini'; NewName = 'X1' }) -IniPath $keptIni -Context (New-Ctx @{}) 6>$null
        ($kp.Warnings -join "`n") | Should -Not -Match 'name no certificate|comes from the export'
    }
    It 'makes a new appliance like a sibling: the export of the sibling with the values of the row' {
        $clone = Get-Row @{ Name = 'UAG9'; Fqdn = 'uag9-adm.example.test'; Line = 3; CloneFrom = 'UAG3'; NewName = 'UAG9-2609'
                            Overrides = @((New-Over 'General' 'ip0' '192.0.2.39'), (New-Over 'General' 'ip1' '198.51.100.39'), (New-Over 'General' 'uagName' 'uag9')) }
        $clone.SourceName | Should -Be 'UAG3'
        $plan = Get-UagDeployPlan -Row $clone -IniPath $clone.IniPath -DeployDir $script:Pkg -PrepareContext (New-Ctx @{}) 6>$null
        [string]$plan.VmName | Should -BeExactly 'UAG9-2609'
        [string]$plan.Ip0 | Should -Be '192.0.2.39'; [string]$plan.ManagementAddress | Should -Be '198.51.100.39'
        $lines = @(Get-UagPreparedLines -Plans @($plan))
        $lines[0] | Should -Match '^  Prepared INI for UAG9: \d+ keys set$'
        ((@($lines[1..2]) -join ' ') -replace '\s+', ' ').Trim() | Should -BeExactly '(uag3-adm.example.test-settings-20261122-090000.ini is the source; it is not written)'
        $at = [array]::IndexOf($lines, '    From the workbook column [General] uagName:')
        $at | Should -BeGreaterThan 2
        $lines[$at + 1] | Should -Match '^      uagName +uag9 \(the INI says UAG3\)$'
        # The sibling and its clone are two rows on one export: each is judged by what it would deploy.
        $self = Get-Row @{ Name = 'UAG3'; NewName = 'UAG3-2609' }
        $c = Get-UagDeployConflicts -EnabledRows @($self, $clone) -IniRoot $script:Work -Plans @($plan)
        $c.Errors | Should -BeNullOrEmpty; $c.Warnings | Should -BeNullOrEmpty
        $lazy = Get-Row @{ Name = 'UAG9'; Line = 3; CloneFrom = 'UAG3'; NewName = 'UAG9-2609' }
        $c2 = Get-UagDeployConflicts -EnabledRows @($self, $lazy) -IniRoot $script:Work -Plans @($plan)
        ($c2.Warnings -join "`n") | Should -Match 'address 192\.0\.2\.30 is used by the export of UAG3 \(row UAG3\) ip0, the export of UAG3 \(row UAG9\) ip0 \(the other row is outside the selection\)'
    }
}

Describe 'The parameters of the baseline' {
    It 'come back on a resume: the folder for Export, Deploy and Cycle, the switch for Export' {
        $f = @($script:UagResumeParameters | Where-Object { $_.N -eq 'BaselineFolder' })[0]
        $f.K | Should -Be 'Text'; @($f.M) | Should -Be @('Export', 'Deploy', 'Cycle')
        $s = @($script:UagResumeParameters | Where-Object { $_.N -eq 'SaveBaseline' })[0]
        $s.K | Should -Be 'Switch'; @($s.M) | Should -Be @('Export')
        $rec = [pscustomobject]@{ BaselineFolder = '/share/baseline'; SaveBaseline = $true }
        @(Get-UagResumeRestore -Mode 'Export' -Recorded $rec -Bound @() -Current @{ BaselineFolder = ''; SaveBaseline = $false } | ForEach-Object Name) | Should -Be @('BaselineFolder', 'SaveBaseline')
        @(Get-UagResumeRestore -Mode 'Cycle' -Recorded $rec -Bound @() -Current @{ BaselineFolder = ''; SaveBaseline = $false } | ForEach-Object Name) | Should -Be @('BaselineFolder')
        @(Get-UagResumeRestore -Mode 'Verify' -Recorded $rec -Bound @() -Current @{ BaselineFolder = ''; SaveBaseline = $false }).Count | Should -Be 0
    }
    It 'knows the CloneFrom column of the workbook' {
        $script:UagKnownColumns | Should -Contain 'CloneFrom'
        $csv = Join-Path $script:Work 'clone.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,CloneFrom`nuag9m.example.test,UAG9,Prod,9443,,Y,UAG9-2609, UAG3 `nuag3m.example.test,UAG3,Prod,9443,,Y,,`n")
        (Test-UagWorkbookColumns -Path $csv) | Should -BeNullOrEmpty
        $rows = @(Import-UagWorkbook -Path $csv)
        $rows[0].CloneFrom | Should -BeExactly 'UAG3'; $rows[1].CloneFrom | Should -Be ''
        $rows.Count | Should -Be 2 -Because 'a row with an Fqdn and a blank IniFile is a row'
    }
}
