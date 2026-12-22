# UAG-Automated-Deploy.ps1 0.10.8: one INI for several rows.
# 1. Override columns: a workbook column headed '[Section] key' sets this
#    key in the prepared INI of each row whose cell is filled. A password or
#    a secret is refused as a column, and its cell never travels.
# 2. One INI may serve several rows (a template): each row deploys it with
#    its own VM name (NewName) and its own values (the override columns), and
#    the checks before the plan read what each row would deploy.
# 3. -Mode Verify reads the INI with the edits of the row.
# Nothing here reaches a network: every function under test is pure or works
# on files of a temporary folder.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0108-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    $script:OvaLeaf = 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'
    [IO.File]::WriteAllText((Join-Path $script:Pkg $script:OvaLeaf), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $script:Good = (Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw)
    function Write-Ini([string]$Name, [string]$Text) { $p = Join-Path $script:IniDir $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    function New-Over([string]$Section, [string]$Key, [string]$Value) { return [pscustomobject]@{ Section = $Section; Key = $Key; Value = $Value; Header = "[$Section] $Key" } }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag7-adm.example.test'; Name = 'UAG7'; Environment = 'Prod'; Port = 9443; IniFile = 't.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = ''; Pair = ''; NewName = ''; VmName = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Ctx([hashtable]$Over) {
        $c = @{ Interactive = $false; DeployDir = $script:Pkg; NoVCenterCheck = $true; NoPlacementDiscovery = $true; Answers = @{}; Sessions = @{} }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function New-Plan($Row, [string]$IniPath, [hashtable]$Ctx = (New-Ctx @{})) {
        return (Get-UagDeployPlan -Row $Row -IniPath $IniPath -DeployDir $script:Pkg -PrepareContext $Ctx 6>$null)
    }
    $script:Tpl = Write-Ini 't.ini' $script:Good
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'An override column is a column headed [Section] key' {
    It 'reads the header as the module reads an INI, blanks around the two parts ignored' {
        foreach ($h in '[General] ip0', '[General]ip0', '  [ General ]   ip0  ') {
            $o = ConvertFrom-UagOverrideHeader -Header $h
            $o.Section | Should -BeExactly 'General' -Because "'$h'"; $o.Key | Should -BeExactly 'ip0'; $o.Header | Should -BeExactly '[General] ip0'
        }
        (ConvertFrom-UagOverrideHeader -Header '[WebReverseProxy1] proxyDestinationUrl').Header | Should -BeExactly '[WebReverseProxy1] proxyDestinationUrl'
        (ConvertFrom-UagOverrideHeader -Header '[SSLCert] pfxCerts').Key | Should -BeExactly 'pfxCerts'
        foreach ($h in 'NewName', 'Fqdn', '[General]', 'ip0', '[General] ip 0', '[General] ip0 extra', '[] ip0', '', 'General ip0', '[General] ip0=1') {
            (ConvertFrom-UagOverrideHeader -Header $h) | Should -BeNullOrEmpty -Because "'$h' is no override header"
        }
    }
    It 'takes the filled cells of a row, trimmed, in the order of the columns' {
        $r = [pscustomobject]@{ Fqdn = 'a'; Name = 'A'; '[General] ip0' = ' 192.0.2.37 '; '[General] ip1' = ''; '[Horizon] blastExternalUrl' = 'https://uag7.example.test:8443'; '[General] uagName' = $null; NewName = 'X' }
        $o = @(Get-UagRowOverrides -Row $r)
        @($o | ForEach-Object { "$($_.Header)=$($_.Value)" }) | Should -Be @('[General] ip0=192.0.2.37', '[Horizon] blastExternalUrl=https://uag7.example.test:8443')
        @(Get-UagRowOverrides -Row $null).Count | Should -Be 0
    }
    It 'loads them from a workbook: every row carries its own cells, and the columns are not called unknown' {
        $csv = Join-Path $script:Work 'w.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] ip0,[General]ip1,[Horizon] proxyDestinationUrl,Color`nuag7m.example.test,UAG7,Prod,9443,t.ini,Y,UAG7-2609,192.0.2.37,198.51.100.37,,red`nuag8m.example.test,UAG8,Prod,9443,t.ini,Y,UAG8-2609,192.0.2.38,198.51.100.38,https://cs2.example.test,blue`n")
        (Get-UagWorkbookOverrideColumns -Path $csv) | Should -Be @('[General] ip0', '[General] ip1', '[Horizon] proxyDestinationUrl')
        (Test-UagWorkbookColumns -Path $csv) | Should -Be @('Color') -Because 'an override column is read, a column of another kind is still named as ignored'
        $rows = @(Import-UagWorkbook -Path $csv)
        @($rows[0].Overrides | ForEach-Object { "$($_.Header)=$($_.Value)" }) | Should -Be @('[General] ip0=192.0.2.37', '[General] ip1=198.51.100.37')
        @($rows[1].Overrides | ForEach-Object { $_.Key }) | Should -Be @('ip0', 'ip1', 'proxyDestinationUrl')
        foreach ($r in $rows) { (Test-UagRowContract -Row $r) | Should -BeNullOrEmpty }
    }
    It 'gives a workbook without such a column rows with no override' {
        $csv = Join-Path $script:Work 'plain.csv'
        [IO.File]::WriteAllText($csv, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag7m.example.test,UAG7,Prod,9443,t.ini,Y`n")
        @((Import-UagWorkbook -Path $csv)[0].Overrides).Count | Should -Be 0
        @(Get-UagWorkbookOverrideColumns -Path $csv).Count | Should -Be 0
    }
}

Describe 'A password or a secret is refused as a column, and its cell never travels' {
    It 'refuses a credential-like key, the VM name, a target with a password, a source with a user name, a line break' {
        $cases = @(
            @{ O = (New-Over 'AirwatchTunnelGateway' 'apiServerPassword' 'Sup3rSecretCell'); Text = "column '\[AirwatchTunnelGateway\] apiServerPassword' names a credential-like key; a password or a secret never belongs in the workbook" },
            @{ O = (New-Over 'SecurIDAuth' 'accessKey' 'AccessKeyCell99'); Text = 'names a credential-like key' },
            @{ O = (New-Over 'RADIUSAuth' 'sharedSecret_2' 'SharedCell99'); Text = 'names a credential-like key' },
            @{ O = (New-Over 'General' 'name' 'UAG9'); Text = "column '\[General\] name': the VM is named by the NewName column" },
            @{ O = (New-Over 'General' 'target' 'vi://admin:TargetPwCell1@vc.example.test/DC1/host/C1'); Text = "the cell of column '\[General\] target' carries a vCenter password \(the value is not repeated here\)" },
            @{ O = (New-Over 'General' 'target' 'vi://admin:PASSWORD@vc.example.test/DC1/host/C1'); Text = 'carries a vCenter password' },
            @{ O = (New-Over 'General' 'source' 'https://user:UrlPwCell77@files.example.test/uag.ova'); Text = "the cell of column '\[General\] source' is a URL with a user name or a password before its host" },
            @{ O = (New-Over 'General' 'ip0' "192.0.2.37`nrootPassword=x"); Text = "the cell of column '\[General\] ip0' holds a line break" })
        foreach ($c in $cases) {
            $why = Get-UagOverrideProblem -Override $c.O
            $why | Should -Match $c.Text
            $why | Should -Not -Match 'Sup3rSecretCell|AccessKeyCell99|SharedCell99|TargetPwCell1|UrlPwCell77' -Because 'no message repeats the cell of a refused column'
        }
    }
    It 'registers a refused secret with the mask, so no later line can show it' {
        $null = Get-UagOverrideProblem -Override (New-Over 'AirwatchTunnelGateway' 'apiServerPassword' 'MaskMeCell4242')
        (Protect-Text 'a line holding MaskMeCell4242 by accident') | Should -Not -Match 'MaskMeCell4242'
        $null = Get-UagOverrideProblem -Override (New-Over 'General' 'target' 'vi://admin:TgtCellPw8855@vc.example.test/DC1/host/C1')
        (Protect-Text 'target vi://admin:TgtCellPw8855@vc.example.test') | Should -Not -Match 'TgtCellPw8855'
    }
    It 'lets every other cell pass, a target without a password and a file pointer included' {
        foreach ($o in (New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'General' 'target' 'vi://administrator%40vsphere.local@vc.example.test/DC1/host/C1'),
                       (New-Over 'General' 'source' 'https://files.example.test/uag.ova'), (New-Over 'SSLCert' 'pfxCerts' 'certs/uag7.pfx'),
                       (New-Over 'General' 'passwordPolicyMinLen' '12'), (New-Over 'General' 'sshPasswordAccessEnabled' 'false')) {
            (Get-UagOverrideProblem -Override $o) | Should -Be '' -Because $o.Header
        }
    }
    It 'reports the problems of a row with its line and label, and two columns naming one key' {
        $row = New-Row @{ Overrides = @((New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'general' 'IP0' '192.0.2.99'), (New-Over 'General' 'name' 'X')) }
        $row.Overrides[1].Header = '[general] IP0'
        $e = @(Test-UagRowContract -Row $row)
        $e.Count | Should -Be 2
        $e[0] | Should -Be "row 2 [UAG7]: the columns '[General] ip0' and '[general] IP0' name the same key; keep one"
        $e[1] | Should -Match "^row 2 \[UAG7\]: column '\[General\] name': the VM is named by the NewName column"
    }
    It 'leaves a refused cell and a second column of one key out of the edits of the row' {
        $row = New-Row @{ NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'General' 'ip0' '192.0.2.99'),
                                                              (New-Over 'AirwatchTunnelGateway' 'apiServerPassword' 'NeverTravels55'), (New-Over 'General' 'name' 'X')) }
        $ed = @(Get-UagRowIniEdits -Row $row -Ini $null)
        @($ed | ForEach-Object { "$($_.Kind):$($_.Key)=$($_.Value)" }) | Should -Be @('NewName:name=UAG7-2609', 'Override:ip0=192.0.2.37')
        $p = Get-UagPreparedIni -Row $row -IniPath $script:Tpl -Context (New-Ctx @{}) 6>$null
        $p.Text | Should -Not -Match 'NeverTravels55|192\.0\.2\.99'
    }
}

Describe 'The edits of a row: the NewName column, then the override columns' {
    It 'returns only what differs from the INI, the NewName first, each with the origin the plan prints' {
        $ini = ConvertFrom-UagIniLines -Lines (Split-UagIniText -Text $script:Good)
        $row = New-Row @{ NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'General' 'dns' '198.51.100.2'), (New-Over 'General' 'uagName' 'uag7'),
                                                              (New-Over 'General' 'target' 'vi://svc@vc2.example.test/DC2/host/C2')) }
        $ed = @(Get-UagRowIniEdits -Row $row -Ini $ini)
        @($ed | ForEach-Object { $_.Key }) | Should -Be @('name', 'ip0', 'uagName', 'target') -Because 'dns equals the value of the INI and is no edit'
        $ed[0].Origin | Should -Be "the NewName column of the workbook, in place of the INI's own name 'UAG1'"
        $ed[1].Origin | Should -Be "the column [General] ip0 of the workbook, in place of the INI's own '192.0.2.10'"
        $ed[2].Origin | Should -Be 'the column [General] uagName of the workbook (the INI holds no value)'
        $ed[3].Origin | Should -Be "the column [General] target of the workbook, in place of the INI's own value" -Because 'a target of the INI may carry a password and is never repeated'
        # 0.11.5: the same facts for the block of the plan, the source and the detail of each edit.
        @($ed | ForEach-Object { $_.Source }) | Should -Be @('the NewName column', 'the workbook column [General] ip0', 'the workbook column [General] uagName', 'the workbook column [General] target')
        @($ed | ForEach-Object { $_.Detail }) | Should -Be @('the INI says UAG1', 'the INI says 192.0.2.10', 'the INI holds no value', 'the INI holds a value of its own, not shown here')
        @(Get-UagRowIniEdits -Row (New-Row @{}) -Ini $ini).Count | Should -Be 0
    }
    It 'gives the INI as the row would deploy it, in memory, the file unchanged' {
        $before = [IO.File]::ReadAllText($script:Tpl)
        $row = New-Row @{ NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'Horizon' 'proxyDestinationUrl' 'https://cs2.example.test'), (New-Over 'NewSection' 'k' 'v')) }
        $ini = Get-UagRowIni -Row $row -IniPath $script:Tpl
        (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'name') | Should -BeExactly 'UAG7-2609'
        (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'ip0') | Should -BeExactly '192.0.2.37'
        (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'ip1') | Should -BeExactly '198.51.100.10' -Because 'a key with no override keeps the value of the INI'
        (Get-UagSectionValue -Ini $ini -Section 'Horizon' -Key 'proxyDestinationUrl') | Should -BeExactly 'https://cs2.example.test'
        (Get-UagSectionValue -Ini $ini -Section 'NewSection' -Key 'k') | Should -BeExactly 'v' -Because 'a section the INI lacks is added'
        [IO.File]::ReadAllText($script:Tpl) | Should -BeExactly $before
        $plain = Get-UagRowIni -Row (New-Row @{}) -IniPath $script:Tpl
        (Get-UagSectionValue -Ini $plain -Section 'General' -Key 'name') | Should -BeExactly 'UAG1'
    }
}

Describe 'One INI serves several rows, each with its own name and its own values' {
    BeforeAll {
        $script:R7 = New-Row @{ Name = 'UAG7'; Fqdn = 'uag7-adm.example.test'; NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.37'), (New-Over 'General' 'ip1' '198.51.100.37'), (New-Over 'General' 'uagName' 'uag7')) }
        $script:R8 = New-Row @{ Name = 'UAG8'; Fqdn = 'uag8-adm.example.test'; Line = 3; NewName = 'UAG8-2609'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.38'), (New-Over 'General' 'ip1' '198.51.100.38'), (New-Over 'General' 'uagName' 'uag8'),
                                                                                                                         (New-Over 'Horizon' 'proxyDestinationUrl' 'https://cs2.example.test')) }
    }
    It 'plans each row from the template with its own VM name and addresses, and says where each value comes from' {
        $before = [IO.File]::ReadAllText($script:Tpl)
        $p7 = New-Plan $script:R7 $script:Tpl; $p8 = New-Plan $script:R8 $script:Tpl
        $p7.AllErrors | Should -BeNullOrEmpty; $p8.AllErrors | Should -BeNullOrEmpty
        [string]$p7.VmName | Should -BeExactly 'UAG7-2609'; [string]$p8.VmName | Should -BeExactly 'UAG8-2609'
        [string]$p7.Ip0 | Should -Be '192.0.2.37'; [string]$p7.ManagementAddress | Should -Be '198.51.100.37'
        [string]$p8.Ip0 | Should -Be '192.0.2.38'; [string]$p8.ManagementAddress | Should -Be '198.51.100.38'
        # 0.11.5: each column of the workbook is a group of its own, the value of the INI behind the value.
        $lines = @(Get-UagPreparedLines -Plans @($p7, $p8))
        @($lines[0..11]) | Should -Be @(
            '  Prepared INI for UAG7: 4 keys set',
            '    (t.ini is the source; it is not written)',
            '',
            '    From the NewName column:',
            '      name     UAG7-2609 (the INI says UAG1)',
            '    From the workbook column [General] ip0:',
            '      ip0      192.0.2.37 (the INI says 192.0.2.10)',
            '    From the workbook column [General] ip1:',
            '      ip1      198.51.100.37 (the INI says 198.51.100.10)',
            '    From the workbook column [General] uagName:',
            '      uagName  uag7 (the INI holds no value)',
            '')
        $lines[12] | Should -BeExactly '  Prepared INI for UAG8: 5 keys set'
        $at = [array]::IndexOf($lines, '    From the workbook column [Horizon] proxyDestinationUrl:')
        $at | Should -BeGreaterThan 12
        $lines[$at + 1] | Should -BeExactly '      [Horizon] proxyDestinationUrl  https://cs2.example.test'
        $lines[$at + 2] | Should -BeExactly '                                     (the INI says https://cs.example.test)' -Because 'the detail goes under the value, in its column, when the line would pass the width'
        $lines | Should -Contain '      uagName                        uag8 (the INI holds no value)' -Because 'one key column across the block of a row'
        [IO.File]::ReadAllText($script:Tpl) | Should -BeExactly $before -Because 'the template is never written'
        # The checks before the plan read what each row would deploy: no clash.
        $c = Get-UagDeployConflicts -EnabledRows @($script:R7, $script:R8) -IniRoot $script:IniDir -Plans @($p7, $p8)
        $c.Errors | Should -BeNullOrEmpty; $c.Warnings | Should -BeNullOrEmpty
    }
    It 'finds two rows left on one address or one name, and names the INI with its row' {
        $r8 = New-Row @{ Name = 'UAG8'; Line = 3; NewName = 'UAG8-2609'; Overrides = @((New-Over 'General' 'ip1' '198.51.100.38')) }
        $p7 = New-Plan $script:R7 $script:Tpl; $p8 = New-Plan $r8 $script:Tpl
        $c = Get-UagDeployConflicts -EnabledRows @($script:R7, $r8) -IniRoot $script:IniDir -Plans @($p7, $p8)
        @($c.Errors).Count | Should -Be 0 -Because 'row 7 has its own ip0 and row 8 keeps the template value: two addresses'
        $r7b = New-Row @{ Name = 'UAG7'; NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'ip1' '198.51.100.37')) }
        $c2 = Get-UagDeployConflicts -EnabledRows @($r7b, $r8) -IniRoot $script:IniDir -Plans @((New-Plan $r7b $script:Tpl), $p8)
        ($c2.Errors -join "`n") | Should -Match 'address 192\.0\.2\.10 is used by t\.ini \(row UAG7\) ip0, t\.ini \(row UAG8\) ip0'
        # No NewName on either: both would deploy the VM name of the template.
        $a = New-Row @{ Name = 'A'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.41'), (New-Over 'General' 'ip1' '198.51.100.41')) }
        $b = New-Row @{ Name = 'B'; Overrides = @((New-Over 'General' 'ip0' '192.0.2.42'), (New-Over 'General' 'ip1' '198.51.100.42')) }
        $c3 = Get-UagDeployConflicts -EnabledRows @($a, $b) -IniRoot $script:IniDir -Plans @((New-Plan $a $script:Tpl), (New-Plan $b $script:Tpl))
        ($c3.Errors -join "`n") | Should -Match "VM name 'UAG1' is used by t\.ini \(row A\), t\.ini \(row B\)"
        # A row outside the selection is a warning, by its Name.
        $c4 = Get-UagDeployConflicts -EnabledRows @($a, $b) -IniRoot $script:IniDir -Plans @((New-Plan $a $script:Tpl))
        $c4.Errors | Should -BeNullOrEmpty
        ($c4.Warnings -join "`n") | Should -Match "VM name 'UAG1' is used by .* \(the other row is outside the selection\)"
    }
    It 'reads no placement for a key an override column sets' {
        $src = Write-Ini 'nods.ini' ($script:Good -replace '(?m)^ds=Datastore1\r?\n', '')
        $bare = New-Plan (New-Row @{ IniFile = 'nods.ini' }) $src
        ($bare.AllErrors -join "`n") | Should -Match '\[General\] ds'
        $plan = New-Plan (New-Row @{ IniFile = 'nods.ini'; Overrides = @((New-Over 'General' 'ds' 'Datastore7')) }) $src
        $plan.AllErrors | Should -BeNullOrEmpty
        @($plan.Prepared.Fills | ForEach-Object { "$($_.Key)=$($_.Value) [$($_.Action)]" }) | Should -Be @('ds=Datastore7 [inserted]')
    }
    It 'lets -OvaPath win over a cell of the column [General] source, with a note' {
        $ova = Join-Path $script:Pkg $script:OvaLeaf
        $row = New-Row @{ Overrides = @((New-Over 'General' 'source' '/somewhere/else.ova'), (New-Over 'General' 'ip0' '192.0.2.37')) }
        $p = Get-UagPreparedIni -Row $row -IniPath $script:Tpl -Context (New-Ctx @{ OvaPath = $ova }) 6>$null
        $p.Text | Should -Not -Match 'somewhere/else\.ova'
        @($p.Fills | ForEach-Object { $_.Key }) | Should -Be @('ip0', 'source')
        @($p.Fills | Where-Object { $_.Key -eq 'source' })[0].Value | Should -Be $ova
        ($p.Notes -join "`n") | Should -Match 'the column \[General\] source of the workbook is not used for this row: -OvaPath names the OVA of the run'
        # Without -OvaPath the cell names the OVA of the row.
        $p2 = Get-UagPreparedIni -Row (New-Row @{ Overrides = @((New-Over 'General' 'source' $ova)) }) -IniPath $script:Tpl -Context (New-Ctx @{}) 6>$null
        @($p2.Fills | Where-Object { $_.Key -eq 'source' })[0].Value | Should -Be $ova
        @($p2.Notes).Count | Should -Be 0
    }
    It 'files each row its own prepared INI, and a resume finds it with its fills' {
        $run = Join-Path $script:Work 'run-tpl'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $p7 = New-Plan $script:R7 $script:Tpl; $p8 = New-Plan $script:R8 $script:Tpl
        $f7 = Save-UagPreparedIni -Plan $p7 -RunDir $run; $f8 = Save-UagPreparedIni -Plan $p8 -RunDir $run
        $f7 | Should -Be (Join-Path (Join-Path (Join-Path $run 'deploy') 'UAG7') 'UAG7-2609.prepared.ini')
        $f8 | Should -Be (Join-Path (Join-Path (Join-Path $run 'deploy') 'UAG8') 'UAG8-2609.prepared.ini')
        (Get-Content -LiteralPath $f7 -Raw) | Should -Match '(?m)^ip0=192\.0\.2\.37\r?$'
        (Get-Content -LiteralPath $f8 -Raw) | Should -Match '(?m)^ip0=192\.0\.2\.38\r?$'
        (Get-Content -LiteralPath $f8 -Raw) | Should -Match '(?m)^uagName=uag8\r?$'
        $again = Get-UagPreparedIni -Row $script:R7 -IniPath $script:Tpl -Context (New-Ctx @{ Resuming = $true; RunDir = $run }) 6>$null
        $again.Reused | Should -BeTrue
        @($again.Fills | ForEach-Object { $_.Key }) | Should -Be @('name', 'ip0', 'ip1', 'uagName')
    }
}

Describe 'The checks before a plan, and Verify, read what the row would deploy' {
    It 'names the vCenter of a row by the target its override column sets' {
        $row = New-Row @{ Overrides = @((New-Over 'General' 'target' 'vi://svc@vc2.example.test:8443/DC2/host/C2')) }
        $t = Get-UagRunVcTargets -Rows @($row, (New-Row @{ Name = 'PLAIN' })) -IniRoot $script:IniDir
        $t.Targets | Should -Be @('vc2.example.test:8443', 'vcenter.example.test:443')
        $t.Users['vc2.example.test:8443'] | Should -Be 'svc'
    }
    It 'takes the intent of a Verify row from the INI given to it, in place of the file' {
        $settings = [pscustomobject]@{ generalSettings = [pscustomobject]@{ ip0 = '192.0.2.37'; ip1 = '198.51.100.37' }; systemSettings = [pscustomobject]@{ uagName = 'uag7'; healthCheckUrl = '/favicon.ico' } }
        $row = New-Row @{ Overrides = @((New-Over 'General' 'quiesceMode' 'true'), (New-Over 'General' 'ip0' '192.0.2.37')) }
        $fromFile = Get-UagVerifyExpectation -Settings $settings -IniPath $script:Tpl
        $fromFile.Expected.Quiesce | Should -BeFalse
        $fromRow = Get-UagVerifyExpectation -Settings $settings -IniPath $script:Tpl -RowIni (Get-UagRowIni -Row $row -IniPath $script:Tpl)
        $fromRow.Expected.Quiesce | Should -BeTrue -Because 'the override column of the row sets quiesceMode'
        @($fromRow.Intent.Entries | Where-Object { $_.Key -eq 'quiesceMode' }).Count | Should -Be 1
        $fromRow.Line | Should -Match '^intent from t\.ini:'
    }
    It 'opens the vCenter session of a Verify run by the INI of the row' {
        $row = New-Row @{ NewName = 'UAG7-2609'; Overrides = @((New-Over 'General' 'target' 'vi://svc@vc2.example.test/DC2/host/C2')) }
        $row | Add-Member -NotePropertyName IniPath -NotePropertyValue $script:Tpl
        $row | Add-Member -NotePropertyName IniEffective -NotePropertyValue (Get-UagRowIni -Row $row -IniPath $script:Tpl)
        function Resolve-UagVcCredential { param($VcHost, $Port, $Default) return $null }
        @((Get-UagVerifyVcSession -Rows @($row) -Credential $null).Keys) | Should -Be @('vc2.example.test:443')
    }
}
