# UAG-Automated-Deploy.ps1 0.11.6: the pre-change backup of an import is the
# complete export whatever Export switches the command line carries, as the
# cycle's own export is; before 0.11.6 -NoIni, -NoCertificates,
# -NoSamlMetadata and -SamlSpHostName shaped it while the run called each of
# them ignored. Nothing here reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
    $script:FunctionOf = {
        param([string]$Name)
        return @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true))
    }
}

Describe 'the pre-change backup of an import is the complete export' {
    It 'asks for every part of the export, and for nothing an Export switch would leave out or add' {
        $o = Get-UagImportBackupOptions -Stamp '20261124-010203' -TimeoutSec 77
        $o.Stamp | Should -Be '20261124-010203'
        $o.TimeoutSec | Should -Be 77
        foreach ($k in 'NoIni', 'NoCertificates', 'NoSamlMetadata', 'Redact', 'AdminUIINI') { $o[$k] | Should -BeFalse -Because "$k leaves a part of the backup out" }
        $o.SamlSpHostName | Should -Be ''
    }

    It 'gives the cycle and the import the same options' {
        # The export of a cycle row is its rollback and the backup of its import. With a second
        # table written out in main the two could part with no failure (a key added to one of them,
        # an Export switch read again by the cycle). Main calls the function, and the test reads the
        # call through the syntax tree: outside every function the key BackupOptions is set once, in
        # the context of the cycle, and its value is the call with the stamp and the time limit of
        # the run, nothing else.
        $entries = @(foreach ($h in @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
                foreach ($kv in $h.KeyValuePairs) {
                    if ($kv.Item1.Extent.Text -ne 'BackupOptions') { continue }
                    $p = $h.Parent
                    while ($p -and $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $p = $p.Parent }
                    [pscustomobject]@{ Fn = $(if ($p) { $p.Name } else { '' }); Keys = @($h.KeyValuePairs | ForEach-Object { $_.Item1.Extent.Text }); Value = $kv.Item2.Extent.Text }
                }
            })
        $inMain = @($entries | Where-Object { -not $_.Fn })
        $inMain.Count | Should -Be 1
        $inMain[0].Keys | Should -Contain 'ImportAfterDeploy' -Because 'the table is the context of the cycle'
        $inMain[0].Value | Should -Be '(Get-UagImportBackupOptions -Stamp $stamp -TimeoutSec $script:RequestTimeout)'
        # The import builds its own by the same call, and a cycle row hands the table of its context on.
        @($entries | Where-Object Fn | ForEach-Object { "$($_.Fn): $($_.Value)" } | Sort-Object) | Should -Be @(
            'Invoke-UagCycleRow: $Context.BackupOptions',
            'Invoke-UagImportMode: (Get-UagImportBackupOptions -Stamp $Stamp -TimeoutSec $script:RequestTimeout)')
    }

    It 'is the one source of the import context: Invoke-UagImportMode reads none of the four switches' {
        $f = @(& $script:FunctionOf 'Invoke-UagImportMode')
        $f.Count | Should -Be 1
        $text = $f[0].Extent.Text
        $text | Should -Match 'Get-UagImportBackupOptions'
        foreach ($v in 'NoIni', 'NoCertificates', 'NoSamlMetadata', 'SamlSpHostName') {
            $text | Should -Not -Match ('\$' + $v + '\b') -Because "the variable `$$v of the run must not shape the backup"
        }
    }

    It 'is defined once' {
        @(& $script:FunctionOf 'Get-UagImportBackupOptions').Count | Should -Be 1
    }
}

Describe 'a resume reads only the run folders before its own' {
    BeforeAll {
        $script:Work = Join-Path ([IO.Path]::GetTempPath()) ('uad-int0116-' + [guid]::NewGuid().ToString('n'))
        # A run folder as the script leaves it: the manifest, the state file of the row with its
        # export step ok, the deployment INI.
        function New-RunFolder {
            param([string]$Out, [string]$Name, [string]$Mode = 'Export', [string]$Row = 'UAG3')
            $run = Join-Path (Join-Path $Out 'runs') $Name
            $exp = Join-Path (Join-Path $run 'export') $Row
            $null = New-Item -ItemType Directory -Path $exp -Force
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            [IO.File]::WriteAllText((Join-Path $exp "$($Row.ToLowerInvariant())-adm.example.test-settings-$($Name.Substring(0, 15)).ini"), "[General]`nname=`n")
            $p = [ordered]@{ Mode = $Mode; Redact = $false; AdminUIINI = $false }
            [IO.File]::WriteAllText((Join-Path $run 'manifest.json'), ([ordered]@{ script = 'UAG-Automated-Deploy.ps1'; version = '0.11.6'; mode = $Mode; parameters = $p } | ConvertTo-Json -Depth 5))
            $st = [ordered]@{ name = $Row; state = 'exported'; steps = [ordered]@{ export = [ordered]@{ result = 'ok'; at = (Get-Date).ToString('o'); detail = ''; files = @() } } }
            [IO.File]::WriteAllText((Join-Path $run "state/$Row.json"), ($st | ConvertTo-Json -Depth 6))
            return $run
        }
    }
    AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

    It 'takes the newest export outside a resume, and passes over the run being resumed and every later one' {
        $out = Join-Path $script:Work 'a'
        $a = New-RunFolder $out '20261120-080000-export'
        $b = New-RunFolder $out '20261121-080000-cycle' -Mode 'Cycle'
        $null = New-RunFolder $out '20261122-080000-export'
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG3').Run | Should -Match '20261122-080000-export$'
        $r = Find-UagRunExportIni -OutputRoot $out -Name 'UAG3' -BeforeRun (Split-Path -Leaf $b)
        $r.Run | Should -Be $a -Because 'the run being resumed exported the old appliance itself, and a later run holds an INI its plan never saw'
        @($r.Skipped).Count | Should -Be 0 -Because 'the run being resumed was never a source of its own plan, so no note names it'
    }

    It 'finds nothing when the run being resumed holds the only export, as its dry run found none' {
        $out = Join-Path $script:Work 'b'
        $b = New-RunFolder $out '20261121-080000-cycle' -Mode 'Cycle'
        Find-UagRunExportIni -OutputRoot $out -Name 'UAG3' -BeforeRun (Split-Path -Leaf $b) | Should -BeNullOrEmpty
        $s = Resolve-UagRowSource -Row ([pscustomobject]@{ Name = 'UAG3'; IniFile = ''; CloneFrom = '' }) -IniRoot $out -BaselineRoot (Join-Path $out 'baseline') -OutputRoot $out -RowNames @('UAG3') -BeforeRun (Split-Path -Leaf $b)
        $s.Kind | Should -Be 'none'
        $s.Error | Should -Match '^IniFile is blank and no export of UAG3 was found'
    }

    It 'is passed by main on a resume, from the run folder of the resume' {
        $t = (& $script:FunctionOf 'Resolve-UagRowSource')[0].Extent.Text
        $t | Should -Match 'Find-UagRunExportIni -OutputRoot \$OutputRoot -Name \$source -BeforeRun \$BeforeRun'
        $main = [IO.File]::ReadAllText($script:Script)
        $main | Should -Match ([regex]::Escape('$beforeRun = if ($resuming -and $runDir) { Split-Path -Leaf $runDir } else { '''' }'))
        $main | Should -Match ([regex]::Escape('-RowNames $allRowNames -BeforeRun $beforeRun'))
    }
}

Describe 'The readers of an old appliance export in a cycle never read the backup of the replacement' {
    # Get-UagRunExportFiles has the switch -ExportOnly, and every reader of a cycle passes it (the
    # health URL, the two admin SAML checks, the overwrite list, the import source of step 4). In a
    # cycle import/<Name>/backup/ is the pre-change backup of the replacement. The Import mode alone
    # reads it: -FromRun of an Import run is a rollback.
    It 'passes -ExportOnly at every call inside a function, and at neither call of main, the two readers of the Import mode' {
        $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-UagRunExportFiles' }, $true))
        $calls.Count | Should -BeGreaterOrEqual 7
        $inMain = @(); $inFunctions = @()
        foreach ($c in $calls) {
            $p = $c.Parent
            while ($p -and $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $p = $p.Parent }
            if ($p) { $inFunctions += [pscustomobject]@{ Fn = $p.Name; Text = $c.Extent.Text } } else { $inMain += $c.Extent.Text }
        }
        # Two calls in main, both of the Import mode and on the source of the run (-FromRun): the
        # reader of each row, and the rule of a resume asking whether
        # a row its run never recorded has a file there. The two must agree, backup included.
        $inMain.Count | Should -Be 2
        @($inMain | Where-Object { $_ -match '-RunDir \$importRunDir' }).Count | Should -Be 1
        @($inMain | Where-Object { $_ -match '-RunDir \(Resolve-Path -LiteralPath \$FromRun' }).Count | Should -Be 1
        foreach ($t in $inMain) { $t | Should -Not -Match '-ExportOnly' }
        foreach ($c in $inFunctions) { $c.Text | Should -Match '-ExportOnly' -Because "$($c.Fn) reads the export of the appliance being replaced" }
        @($inFunctions.Fn | Sort-Object -Unique) | Should -Be @('Get-UagCycleAdminSamlConflict', 'Get-UagCycleIdpRepairConflict', 'Get-UagCycleImportSamlOnText', 'Get-UagExportHealthUri', 'Invoke-UagCycleRow', 'Write-UagCycleImportOverwrite')
    }

    It 'reads nothing from the backup folder of the import with -ExportOnly' {
        $run = Join-Path ([IO.Path]::GetTempPath()) ('uad-int0116-bk-' + [guid]::NewGuid().ToString('n'))
        try {
            $bk = Join-Path (Join-Path (Join-Path $run 'import') 'UAG1') 'backup'
            $null = New-Item -ItemType Directory -Path $bk -Force
            [IO.File]::WriteAllText((Join-Path $bk 'uag1-adm.example.test-settings-20261124-010203.json'), '{}')
            Get-UagRunExportFiles -RunDir $run -Name 'UAG1' -ExportOnly | Should -BeNullOrEmpty
            (Get-UagRunExportFiles -RunDir $run -Name 'UAG1').Json | Should -Match 'settings-20261124-010203\.json$' -Because 'the Import mode keeps its rollback'
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'The record of an admin SAML import belongs to the replacement which took it' {
    It 'is cleared with the other records of the replacement before, and kept when it says nothing' {
        $run = Join-Path ([IO.Path]::GetTempPath()) ('uad-int0116-as-' + [guid]::NewGuid().ToString('n'))
        try {
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
            $row = [pscustomobject]@{ Line = 2; Name = 'UAG1'; Fqdn = 'uag1-adm.example.test'; Environment = 'Lab'; Port = 9443 }
            foreach ($s in 'export', 'deploy', 'verify') { $null = Write-UagState -RunDir $run -Row $row -Step $s -Result 'ok' -Detail "the $s of the first VM" -Files @() }
            $null = Write-UagState -RunDir $run -Row $row -State 'imported' -Step 'import' -Result 'ok' -Detail 'the import of the first VM' -Files @() -Extra @{ adminSaml = @{ imported = $true } }
            (Get-UagState -RunDir $run -Name 'UAG1').adminSaml.imported | Should -BeTrue
            $changed = @(Close-UagReplacementRecords -RunDir $run -Row $row -Why 'the deploy step was set back')
            $changed | Should -Contain 'adminSaml'
            (Get-UagState -RunDir $run -Name 'UAG1').adminSaml | Should -BeNullOrEmpty -Because 'the next replacement is deployed from its INI and not yet imported'
            # A record saying the import left admin SAML off is no stale claim: nothing to clear.
            $null = Write-UagState -RunDir $run -Row $row -Step 'import' -Result 'ok' -Detail 'the import of the second VM' -Files @() -Extra @{ adminSaml = @{ imported = $false } }
            @(Close-UagReplacementRecords -RunDir $run -Row $row -Why 'again') | Should -Not -Contain 'adminSaml'
            (Get-UagState -RunDir $run -Name 'UAG1').adminSaml.imported | Should -BeFalse
        } finally { Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'is what a cycle row reads at its start' {
        $t = (& $script:FunctionOf 'Invoke-UagCycleRow')[0].Extent.Text
        $t | Should -Match ([regex]::Escape("`$adminSamlOn = [bool](Get-UagProp `$st.adminSaml 'imported')"))
    }
}

Describe 'the note of -NoAddressProbe names the probe an in-place cycle skips' {
    It 'has an in-place form under the test of a cycle in place, and keeps the plain form' {
        $strings = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -like '*-NoAddressProbe: INI addresses are not probed*' }, $true))
        $strings.Count | Should -Be 2
        $inPlace = @($strings | Where-Object { $_.Value -like '*in place not after the old VM is off either*' })
        $inPlace.Count | Should -Be 1
        @($strings | Where-Object { $_.Value -eq '  [note] -NoAddressProbe: INI addresses are not probed.' }).Count | Should -Be 1
        # The in-place form stands in the branch of an if whose condition is a cycle in place.
        $node = $inPlace[0].Parent
        while ($node -and $node -isnot [System.Management.Automation.Language.IfStatementAst]) { $node = $node.Parent }
        $node | Should -Not -BeNullOrEmpty
        $clause = @($node.Clauses | Where-Object { $_.Item2.Extent.StartOffset -le $inPlace[0].Extent.StartOffset -and $_.Item2.Extent.EndOffset -ge $inPlace[0].Extent.EndOffset })
        $clause.Count | Should -Be 1
        $clause[0].Item1.Extent.Text | Should -Match "\`$Mode -eq 'Cycle' -and \`$InPlace"
    }
}

Describe 'the source of a resume and the note of -NoAddressProbe, shown by runs' {
    # Two rules (a resume reads only the run folders before its own; the note of -NoAddressProbe in place) are pinned
    # above by the text and the syntax tree of main alone: a change keeping the pinned lines and breaking their effect
    # passed (a second assignment of the cut-off, a condition which is never true). Here the script runs. Every web
    # cmdlet is the stand-in of the end-to-end prelude, or throws; the names are under .example.test; -ThrottleLimit 1;
    # no child is launched.
    BeforeAll {
        $script:FWork = Join-Path ([IO.Path]::GetTempPath()) ('uad-int0116-run-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:FWork -Force
        $script:FWork = (Resolve-Path -LiteralPath $script:FWork).ProviderPath
        function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
        $script:FPkg = Join-Path $script:FWork 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:FPkg -Recurse
        $script:FOva = Join-Path $script:FPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        [IO.File]::WriteAllText($script:FOva, '')
        # The stub prelude of tests/UAD.EndToEnd.Tests.ps1, taken from its file.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $live = [ordered]@{ uag1 = (Get-FixtureText 'json/settings-uag3-full.json'); sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json')
                            stats1 = (Get-FixtureText 'xml/stats-running.xml'); chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = (@($live.Keys) | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        # The passwords of the prelude, made up here (the name is not $script:PwD: tests/UAD.Fix0116.Names.Tests.ps1 says why).
        $pwLines = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); ' +
                   '$uemPw = ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force; $uem = @{ Airwatch = $uemPw; AirwatchTunnelGateway = $uemPw; AirwatchSecureEmailGateway = $uemPw; AirwatchContentGateway = $uemPw; AirwatchTunnelProxy = $uemPw }'
        $script:FGood = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }") + "`n`$global:FakePkg = '$($script:FPkg)'`n$pwLines`n"
        # The same prelude with an appliance which does not answer: every web call throws (defined last, so these win).
        $script:FDead = $script:FGood + "function global:Invoke-WebRequest { throw 'STUB: the appliance does not answer' }`nfunction global:Invoke-RestMethod { throw 'STUB: the appliance does not answer' }`n"
        function Invoke-FRun([string]$Prelude, [string]$Arguments) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $Prelude -Arguments $Arguments -WorkingDirectory $script:FWork) }
        # The path the plan names as the source of the row UAG1 (the note of a row with no baseline).
        function Get-FSource($Run) { return @([regex]::Matches((Flat $Run.Lines), 'no baseline of UAG1 yet: the newest export of a run folder is used \(([^)]*)\)') | ForEach-Object { $_.Groups[1].Value }) }
    }
    AfterAll { Remove-Item -LiteralPath $script:FWork -Recurse -Force -ErrorAction SilentlyContinue }

    It 'a cycle stopped at its own export is resumed from the run folder its dry run named, never from its own' {
        # The row deploys from an export (no IniFile, no baseline); what an export lacks comes from override
        # columns, and the SNMP column leaves the child no question to ask (an apply with no console).
        $wb = Join-Path $script:FWork 'uags.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] target,[General] ds,[SnmpSettings] securityLevel`nuag1-adm.example.test,UAG1,Prod,9443,,Y,UAG1-NEW,vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1,Datastore1,NO_AUTH_NO_PRIV`n")
        $out = Join-Path $script:FWork 'out'
        # 1. An Export run: run folder A, the export before the cycle.
        $x = Invoke-FRun $script:FGood "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        $x.ExitCode | Should -Be 0 -Because $x.Output
        $runA = @(Get-ChildItem (Join-Path $out 'runs') -Directory)
        $runA.Count | Should -Be 1
        $runA = $runA[0]
        # The run folders are named by the second they start in.
        [System.Threading.Thread]::Sleep(1100)
        $cycle = "-Mode Cycle -Workbook '$wb' -BaselineFolder '$($script:FWork)/no-baseline' -UagDeployScript '$($script:FPkg)/uagdeploy.ps1' -OvaPath '$($script:FOva)' -PackageRelease 26.09 -OutputRoot '$out' -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1 -Credential `$global:Cred -VCenterCredential `$vc"
        # 2. The dry run of the cycle plans from run folder A.
        $d = Invoke-FRun $script:FGood $cycle
        $d.ExitCode | Should -Be 0 -Because $d.Output
        $src = @(Get-FSource $d)
        $src.Count | Should -BeGreaterThan 0 -Because $d.Output
        foreach ($s in $src) { $s | Should -Match ([regex]::Escape($runA.Name)) }
        # 3. The apply, stopped at its own export by an appliance which does not answer: run folder B, the row failed at export.
        $ap = Invoke-FRun $script:FDead "$cycle -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem"
        $ap.ExitCode | Should -Be 1 -Because $ap.Output
        $runB = @(Get-ChildItem (Join-Path $out 'runs') -Directory | Where-Object { $_.Name -ne $runA.Name })
        $runB.Count | Should -Be 1 -Because $ap.Output
        $runB = $runB[0]
        $runB.Name | Should -BeGreaterThan $runA.Name -Because 'the run folder of the cycle is the later one'
        $statePath = Join-Path $runB.FullName 'state' 'UAG1.json'
        $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $st.steps.export.result | Should -Be 'failed'
        $ap.Output | Should -Not -Match 'FAKE uagdeploy' -Because 'no child is launched for a row whose export failed'
        # 4. An export of the row in B, as a completed export of the cycle leaves it: the INI and the step ok. The INI
        #    names itself, so a plan made from it would say so.
        $expB = Join-Path $runB.FullName 'export' 'UAG1'
        $null = New-Item -ItemType Directory -Path $expB -Force
        $iniA = @(Get-ChildItem (Join-Path $runA.FullName 'export' 'UAG1') -Filter '*-settings-*.ini')[0]
        Copy-Item -LiteralPath $iniA.FullName -Destination (Join-Path $expB "uag1-adm.example.test-settings-$($runB.Name.Substring(0, 15)).ini")
        $st.state = 'exported'; $st.steps.export.result = 'ok'
        [IO.File]::WriteAllText($statePath, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        # Outside a resume the export of B is the newest of the row: the fallback of a fresh run finds it.
        (Find-UagRunExportIni -OutputRoot $out -Name 'UAG1').Run | Should -Be $runB.FullName -Because 'the test would prove nothing with no export in the run folder of the cycle'
        # 5. The resume, as a dry run: the plan the run was started with, from run folder A.
        $rs = Invoke-FRun $script:FGood "-Resume '$($runB.FullName)' -NoGuide -Credential `$global:Cred -VCenterCredential `$vc"
        $rs.ExitCode | Should -Be 0 -Because $rs.Output
        (Flat $rs.Lines) | Should -Match 'Resuming run '
        $again = @(Get-FSource $rs)
        $again.Count | Should -BeGreaterThan 0 -Because $rs.Output
        foreach ($s in $again) {
            $s | Should -Match ([regex]::Escape($runA.Name)) -Because 'a resume deploys what its dry run planned'
            $s | Should -Not -Match ([regex]::Escape($runB.Name)) -Because 'the export a cycle made of the old appliance is its record and its rollback, never the INI it deploys'
        }
        $rs.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234|UemPw1234'
    }

    It 'the note of -NoAddressProbe in a dry run, the in-place form in place and the plain form side by side' {
        $ini = Join-Path $script:FWork 'ini'; $null = New-Item -ItemType Directory -Path $ini -Force
        # A complete INI at the addresses of the appliance the stand-in vCenter holds as the VM UAG5 (in place the
        # replacement takes them), and one at addresses of its own (side by side).
        $full = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
        [IO.File]::WriteAllText((Join-Path $ini 'inplace5.ini'), $full.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.50').Replace('%IP1%', '198.51.100.50'))
        [IO.File]::WriteAllText((Join-Path $ini 'beside5.ini'), $full.Replace('%NAME%', 'UAG5NEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
        [IO.File]::WriteAllText((Join-Path $script:FWork 'inplace.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,inplace5.ini,Y,UAG5`n")
        [IO.File]::WriteAllText((Join-Path $script:FWork 'beside.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,VmName`nuag5-adm.example.test,UAG5,Prod,9443,beside5.ini,Y,UAG5`n")
        $common = "-IniFolder '$ini' -UagDeployScript '$($script:FPkg)/uagdeploy.ps1' -PackageRelease 26.09 -ThrottleLimit 1 -NoGuide -OutputRoot '$($script:FWork)/out-g13' -VCenterCredential `$vc -Credential `$global:Cred"
        $inPlaceNote = '[note] -NoAddressProbe: INI addresses are not probed, in place not after the old VM is off either: each new appliance is deployed onto its addresses whatever answers there.'
        $plainNote = '[note] -NoAddressProbe: INI addresses are not probed.'
        $ip = Invoke-FRun $script:FGood "-Mode Cycle -InPlace -Workbook '$($script:FWork)/inplace.csv' $common -NoAddressProbe"
        $ip.ExitCode | Should -Be 0 -Because $ip.Output
        $f = Flat $ip.Lines
        $f | Should -Match 'DRY RUN: nothing was created'
        $f | Should -Match ([regex]::Escape($inPlaceNote)) -Because 'in place the switch also skips the one probe which finds another host on an address of the row'
        $f | Should -Not -Match ([regex]::Escape($plainNote))
        $sb = Invoke-FRun $script:FGood "-Mode Cycle -Workbook '$($script:FWork)/beside.csv' $common -NoAddressProbe"
        $sb.ExitCode | Should -Be 0 -Because $sb.Output
        $f2 = Flat $sb.Lines
        $f2 | Should -Match 'DRY RUN: nothing was created'
        $f2 | Should -Match ([regex]::Escape($plainNote))
        $f2 | Should -Not -Match 'in place not after the old VM is off either' -Because 'side by side no old VM goes off before the deployment'
    }
}

Describe 'a resume whose row has lost its source deploys the INI its run prepared' {
    # Since 0.11.6 a resume reads only the run folders before its own; a cycle whose row has no IniFile and no baseline,
    # and whose Export run folder is gone since, stopped at its validation although the prepared INI of the row sits in
    # its own run folder. Dry runs of the resume; every web cmdlet is the stand-in of the end-to-end prelude, or throws;
    # the names are under .example.test; -ThrottleLimit 1; no child is launched.
    BeforeAll {
        $script:IWork = Join-Path ([IO.Path]::GetTempPath()) ('uad-int0116-i7-' + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:IWork -Force
        $script:IWork = (Resolve-Path -LiteralPath $script:IWork).ProviderPath
        function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
        $script:IPkg = Join-Path $script:IWork 'pkg'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:IPkg -Recurse
        $script:IOva = Join-Path $script:IPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
        [IO.File]::WriteAllText($script:IOva, '')
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $live = [ordered]@{ uag1 = (Get-FixtureText 'json/settings-uag3-full.json'); sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json')
                            stats1 = (Get-FixtureText 'xml/stats-running.xml'); chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = (@($live.Keys) | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        # The passwords of the prelude, made up here.
        $pwLines = '$root = ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force)); ' +
                   '$uemPw = ConvertTo-SecureString "UemPw1234!" -AsPlainText -Force; $uem = @{ Airwatch = $uemPw; AirwatchTunnelGateway = $uemPw; AirwatchSecureEmailGateway = $uemPw; AirwatchContentGateway = $uemPw; AirwatchTunnelProxy = $uemPw }'
        $script:IGood = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }") + "`n`$global:FakePkg = '$($script:IPkg)'`n$pwLines`n"
        $script:IDead = $script:IGood + "function global:Invoke-WebRequest { throw 'STUB: the appliance does not answer' }`nfunction global:Invoke-RestMethod { throw 'STUB: the appliance does not answer' }`n"
        function Invoke-IRun([string]$Prelude, [string]$Arguments) { return (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $Prelude -Arguments $Arguments -WorkingDirectory $script:IWork) }
    }
    AfterAll { Remove-Item -LiteralPath $script:IWork -Recurse -Force -ErrorAction SilentlyContinue }

    It 'Resolve-UagRowSource says when the source is a file not found, and Find-UagRunPreparedIni takes exactly one prepared INI' {
        $root = Join-Path $script:IWork 'unit'; $null = New-Item -ItemType Directory -Path $root -Force
        $none = Resolve-UagRowSource -Row ([pscustomobject]@{ Name = 'UAG3'; IniFile = ''; CloneFrom = '' }) -IniRoot $root -BaselineRoot (Join-Path $root 'baseline') -OutputRoot $root -RowNames @('UAG3')
        $none.Kind | Should -Be 'none'
        $none.Missing | Should -Be 'no baseline and no export of UAG3 in a run folder'
        $gone = Resolve-UagRowSource -Row ([pscustomobject]@{ Name = 'UAG3'; IniFile = 'gone.ini'; CloneFrom = '' }) -IniRoot $root -BaselineRoot '' -OutputRoot $root -RowNames @('UAG3')
        $gone.Missing | Should -Be "IniFile not found: $(Join-Path $root 'gone.ini')"
        foreach ($row in @([pscustomobject]@{ Name = 'UAG3'; IniFile = 'a*.ini'; CloneFrom = '' }, [pscustomobject]@{ Name = 'UAG3'; IniFile = ''; CloneFrom = 'UAG9' }, [pscustomobject]@{ Name = ''; IniFile = ''; CloneFrom = '' })) {
            $w = Resolve-UagRowSource -Row $row -IniRoot $root -BaselineRoot '' -OutputRoot $root -RowNames @('UAG3')
            $w.Kind | Should -Be 'none'
            $w.Missing | Should -Be '' -Because "an error of the workbook is no file gone: $($w.Error)"
        }
        $run = Join-Path $root 'run'
        $dir = Join-Path (Join-Path $run 'deploy') 'UAG3'; $null = New-Item -ItemType Directory -Path $dir -Force
        Find-UagRunPreparedIni -RunDir $run -Name 'UAG3' | Should -Be ''
        [IO.File]::WriteAllText((Join-Path $dir 'UAG3-NEW.prepared.ini'), "[General]`nname=UAG3-NEW`n")
        Find-UagRunPreparedIni -RunDir $run -Name 'UAG3' | Should -Be (Join-Path $dir 'UAG3-NEW.prepared.ini')
        [IO.File]::WriteAllText((Join-Path $dir 'UAG3-OTHER.prepared.ini'), "[General]`nname=UAG3-OTHER`n")
        Find-UagRunPreparedIni -RunDir $run -Name 'UAG3' | Should -Be '' -Because 'which of two the run deploys is not known'
        Find-UagRunPreparedIni -RunDir $run -Name 'UAG4' | Should -Be ''
        Find-UagRunPreparedIni -RunDir '' -Name 'UAG3' | Should -Be ''
    }

    It 'a cycle stopped at its own export, its Export run folder deleted: the resume takes the prepared INI of its run with one note and names each side file of the deleted folder; with no prepared INI the error of the source stands' {
        $wb = Join-Path $script:IWork 'uags.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] target,[General] ds,[SnmpSettings] securityLevel`nuag1-adm.example.test,UAG1,Prod,9443,,Y,UAG1-NEW,vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1,Datastore1,NO_AUTH_NO_PRIV`n")
        $out = Join-Path $script:IWork 'out'
        # 1. An Export run: run folder A, the only export of the row.
        $x = Invoke-IRun $script:IGood "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide"
        $x.ExitCode | Should -Be 0 -Because $x.Output
        $runA = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0]
        [System.Threading.Thread]::Sleep(1100)
        $cycle = "-Mode Cycle -Workbook '$wb' -BaselineFolder '$($script:IWork)/no-baseline' -UagDeployScript '$($script:IPkg)/uagdeploy.ps1' -OvaPath '$($script:IOva)' -PackageRelease 26.09 -OutputRoot '$out' -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1 -Credential `$global:Cred -VCenterCredential `$vc"
        # 2. The apply, stopped at its own export (the appliance does not answer): run folder B, its prepared INI written.
        $ap = Invoke-IRun $script:IDead "$cycle -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem"
        $ap.ExitCode | Should -Be 1 -Because $ap.Output
        $ap.Output | Should -Not -Match 'FAKE uagdeploy'
        $runB = @(Get-ChildItem (Join-Path $out 'runs') -Directory | Where-Object { $_.Name -ne $runA.Name })[0]
        $prepared = Join-Path $runB.FullName 'deploy' 'UAG1' 'UAG1-NEW.prepared.ini'
        Test-Path -LiteralPath $prepared | Should -BeTrue -Because 'the apply writes the prepared INI of every row before the first child'
        # 3. The Export run folder is deleted: no source of the row is left. The prepared INI is taken, and the side
        #    files of the export it names (they were written into run folder A) are each named as not found.
        Remove-Item -LiteralPath $runA.FullName -Recurse -Force
        $rs = Invoke-IRun $script:IGood "-Resume '$($runB.FullName)' -NoGuide -Credential `$global:Cred -VCenterCredential `$vc"
        $rs.ExitCode | Should -Be 1 -Because $rs.Output
        $f = Flat $rs.Lines
        $f | Should -Match ([regex]::Escape("the source of UAG1 is no longer found (no baseline and no export of UAG1 in a run folder); this resume deploys the INI its run prepared: $prepared"))
        $f | Should -Not -Match 'IniFile is blank and no export of UAG1'
        $f | Should -Match ([regex]::Escape((Join-Path $runA.FullName 'export' 'UAG1') + [IO.Path]::DirectorySeparatorChar)) -Because 'the side files the prepared INI points at were in the deleted folder'
        $f | Should -Match 'not found \(trusted certificate'
        $rs.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234|UemPw1234'
        # 4. With no prepared INI either, the error of the source stands.
        Remove-Item -LiteralPath $prepared -Force
        $rn = Invoke-IRun $script:IGood "-Resume '$($runB.FullName)' -NoGuide -Credential `$global:Cred -VCenterCredential `$vc"
        $rn.ExitCode | Should -Be 1 -Because $rn.Output
        (Flat $rn.Lines) | Should -Match 'row 2 \[UAG1\]: IniFile is blank and no export of UAG1 was found: no baseline'
        (Flat $rn.Lines) | Should -Not -Match 'is no longer found'
    }

    It 'a cycle whose kept INI was deleted after its apply started: the resume deploys the prepared INI of its run with one note; with no prepared INI the error stands' {
        $ini = Join-Path $script:IWork 'kini'; $null = New-Item -ItemType Directory -Path $ini -Force
        $kept = Join-Path $ini 'k1.ini'
        [IO.File]::WriteAllText($kept, "[General]`nname=UAG1NEXT`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG1`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n")
        $wb = Join-Path $script:IWork 'kept.csv'
        # The NewName cell changes the INI, so the apply writes a prepared INI for the row.
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName`nuag1-adm.example.test,UAG1,Prod,9443,k1.ini,Y,UAG1-KEPT`n")
        $out = Join-Path $script:IWork 'out-kept'
        $cycle = "-Mode Cycle -Workbook '$wb' -IniFolder '$ini' -UagDeployScript '$($script:IPkg)/uagdeploy.ps1' -PackageRelease 26.09 -OutputRoot '$out' -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1 -Credential `$global:Cred -VCenterCredential `$vc"
        $ap = Invoke-IRun $script:IDead "$cycle -Apply -Force -RootPassword `$root -AdminPassword `$admin -UemPassword `$uem"
        $ap.ExitCode | Should -Be 1 -Because $ap.Output
        $ap.Output | Should -Not -Match 'FAKE uagdeploy'
        $run = @(Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $prepared = Join-Path $run 'deploy' 'UAG1' 'UAG1-KEPT.prepared.ini'
        Test-Path -LiteralPath $prepared | Should -BeTrue -Because $ap.Output
        Remove-Item -LiteralPath $kept -Force
        $rs = Invoke-IRun $script:IGood "-Resume '$run' -NoGuide -Credential `$global:Cred -VCenterCredential `$vc"
        $rs.ExitCode | Should -Be 0 -Because $rs.Output
        $f = Flat $rs.Lines
        $f | Should -Match ([regex]::Escape("the source of UAG1 is no longer found (IniFile not found: $kept); this resume deploys the INI its run prepared: $prepared"))
        $f | Should -Not -Match 'the INI changed since this run prepared it' -Because 'the prepared INI is the source: nothing to compare it with'
        $f | Should -Match 'UAG1-KEPT'
        $f | Should -Match 'DRY RUN'
        $rs.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234|UemPw1234'
        Remove-Item -LiteralPath $prepared -Force
        $rn = Invoke-IRun $script:IGood "-Resume '$run' -NoGuide -Credential `$global:Cred -VCenterCredential `$vc"
        $rn.ExitCode | Should -Be 1 -Because $rn.Output
        (Flat $rn.Lines) | Should -Match ([regex]::Escape("row 2 [UAG1]: IniFile not found: $kept"))
        (Flat $rn.Lines) | Should -Not -Match 'is no longer found'
    }
}
