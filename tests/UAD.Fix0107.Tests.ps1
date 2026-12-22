# UAG-Automated-Deploy.ps1 0.10.7: one INI per appliance, kept.
# 1. The NewName column of the workbook names the VM: a NewName differing
#    from the name of the INI is written into the prepared INI, so one INI
#    is not copied for a name; Verify looks for the VM under it.
# 2. A value of asterisks is the mask of an export and no secret: no warning
#    where the module never reads the line, and no refusal of the prepared
#    INI. A real value in a line the module never reads is left empty in the
#    prepared INI; a real value in a line it reads still refuses the copy.
# 3. A cycle with -ImportAfterDeploy says, right after the export of a row,
#    which settings of its INI the import sets back to the old value.
# Nothing here reaches a network: every function under test is pure or works
# on files of a temporary folder.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0107-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    # 0.11.20: LF line ends whatever the checkout gives (CRLF on Windows): the tests edit the text by its lines.
    $script:Good = (Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw) -replace "`r`n", "`n"
    $script:Tunnel = "`n[AirwatchTunnelGateway]`napiServerUrl=https://uem.example.test`napiServerUsername=svc`n%PW%organizationGroupCode=og`ntunnelConfigurationId=abc`nairwatchServerHostname=tun.example.test`n"
    function Write-Ini([string]$Name, [string]$Text) { $p = Join-Path $script:IniDir $Name; [IO.File]::WriteAllText($p, $Text, [Text.UTF8Encoding]::new($false)); return $p }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'a.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = ''; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    # A preparation which makes no vCenter call and asks nothing: the INIs here hold every vSphere key.
    function New-Ctx([hashtable]$Over) {
        $c = @{ Interactive = $false; DeployDir = $script:Pkg; NoVCenterCheck = $true; NoPlacementDiscovery = $true; Answers = @{}; Sessions = @{} }
        foreach ($k in $Over.Keys) { $c[$k] = $Over[$k] }
        return $c
    }
    function New-Plan($Row, [string]$IniPath, [hashtable]$Ctx = (New-Ctx @{})) {
        return (Get-UagDeployPlan -Row $Row -IniPath $IniPath -DeployDir $script:Pkg -PrepareContext $Ctx 6>$null)
    }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The NewName column names the VM of the deployment' {
    It 'reads the VM name of a row: NewName when it is filled, else the name of the INI' {
        (Get-UagRowVmName -Row (New-Row @{ NewName = 'UAG1-NEW' }) -IniName 'UAG1') | Should -BeExactly 'UAG1-NEW'
        (Get-UagRowVmName -Row (New-Row @{ NewName = '  UAG1-NEW  ' }) -IniName 'UAG1') | Should -BeExactly 'UAG1-NEW'
        (Get-UagRowVmName -Row (New-Row @{ NewName = '' }) -IniName 'UAG1') | Should -BeExactly 'UAG1'
        (Get-UagRowVmName -Row (New-Row @{ NewName = '   ' }) -IniName 'UAG1') | Should -BeExactly 'UAG1'
        # A row object without the column (a workbook of the first versions).
        (Get-UagRowVmName -Row ([pscustomobject]@{ Name = 'X' }) -IniName 'UAG1') | Should -BeExactly 'UAG1'
    }
    It 'deploys under a NewName differing from the INI: the prepared text carries it, the INI is not written' {
        $src = Write-Ini 'a.ini' ($script:Good + "`n[KerberosRealmSettings1]`nname=EXAMPLE.TEST`nkdcTimeout=3`n")
        $before = [IO.File]::ReadAllBytes($src)
        $plan = New-Plan (New-Row @{ NewName = 'UAG1-2609T' }) $src
        $plan.AllErrors | Should -BeNullOrEmpty
        [string]$plan.VmName | Should -BeExactly 'UAG1-2609T'
        $plan.Prepared.Changed | Should -BeTrue
        $names = @(($plan.Prepared.Text -split "`n") | Where-Object { $_ -match '^name=' })
        $names | Should -Be @('name=UAG1-2609T', 'name=EXAMPLE.TEST') -Because 'the name of [General] is set, the name of another section is not'
        $f = @($plan.Prepared.Fills)
        $f.Count | Should -Be 1
        $f[0].Section | Should -Be 'General'; $f[0].Key | Should -Be 'name'; $f[0].Value | Should -BeExactly 'UAG1-2609T'
        $f[0].Action | Should -Be 'replaced'; $f[0].Previous | Should -BeExactly 'UAG1'
        $f[0].Origin | Should -Be "the NewName column of the workbook, in place of the INI's own name 'UAG1'"
        # Every other line is the administrator's, byte for byte.
        ($plan.Prepared.Text -replace 'name=UAG1-2609T', 'name=UAG1') | Should -BeExactly ([IO.File]::ReadAllText($src))
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($src)) | Should -BeExactly ([Convert]::ToBase64String($before)) -Because 'the INI of the administrator is never written'
        # 0.11.5: the block groups the key under its source, the name of the INI behind the value.
        $lines = @(Get-UagPreparedLines -Plans @($plan))
        $lines[0] | Should -BeExactly '  Prepared INI for UAG1: 1 key set'
        $lines[1] | Should -BeExactly '    (a.ini is the source; it is not written)'
        $lines[3] | Should -BeExactly '    From the NewName column:'
        $lines[4] | Should -BeExactly '      name  UAG1-2609T (the INI says UAG1)'
        $lines.Count | Should -Be 5
    }
    It 'changes nothing when NewName equals the name of the INI, and takes a change of letter case as a new name' {
        $src = Write-Ini 'a.ini' $script:Good
        $same = New-Plan (New-Row @{ NewName = 'UAG1' }) $src
        $same.AllErrors | Should -BeNullOrEmpty
        $same.Prepared.Changed | Should -BeFalse
        [string]$same.VmName | Should -BeExactly 'UAG1'
        $case = New-Plan (New-Row @{ NewName = 'uag1' }) $src
        $case.AllErrors | Should -BeNullOrEmpty
        [string]$case.VmName | Should -BeExactly 'uag1'
        @($case.Prepared.Fills).Count | Should -Be 1
    }
    It 'gives an INI with no name its VM name from the workbook' {
        $src = Write-Ini 'noname.ini' ($script:Good -replace '(?m)^name=UAG1\r?\n', '')
        $plan = New-Plan (New-Row @{ IniFile = 'noname.ini'; NewName = 'UAG9' }) $src
        $plan.AllErrors | Should -BeNullOrEmpty
        [string]$plan.VmName | Should -BeExactly 'UAG9'
        $plan.Prepared.Fills[0].Action | Should -Be 'inserted'
        $plan.Prepared.Fills[0].Origin | Should -Be 'the NewName column of the workbook (the INI names no VM)'
    }
    It 'judges a NewName as it judges a name of the INI: the length and the characters' {
        $src = Write-Ini 'a.ini' $script:Good
        $long = New-Plan (New-Row @{ NewName = ('U' * 33) }) $src
        ($long.AllErrors -join "`n") | Should -Match 'is longer than 32 characters'
        $dollar = New-Plan (New-Row @{ NewName = 'UAG$1' }) $src
        ($dollar.AllErrors -join "`n") | Should -Match "holds a quote, a backtick, a '\$' or a control character"
    }
    It 'refuses a NewName with a line break: nothing is written into the text' {
        $src = Write-Ini 'a.ini' $script:Good
        $row = New-Row @{}
        $row.NewName = "UAG1`nrootPassword=Injected1!"
        $p = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-Ctx @{}) 6>$null
        ($p.Errors -join "`n") | Should -Match 'the NewName of the workbook cannot be written into the prepared INI as \[General\] name: a line break cannot be written'
        @($p.Fills).Count | Should -Be 0
        $p.Text | Should -Not -Match 'Injected1'
    }
    It 'keeps the difference an error for a plan made without a preparation, which could not carry the name' {
        $src = Write-Ini 'a.ini' $script:Good
        $plan = Get-UagDeployPlan -Row (New-Row @{ NewName = 'UAG1-NEW' }) -IniPath $src -DeployDir $script:Pkg
        @($plan.AllErrors | Where-Object { $_ -match "workbook NewName 'UAG1-NEW' differs from the INI name 'UAG1' and this plan was made without the preparation" }).Count | Should -Be 1
    }
    It 'says where the VM name comes from when the workbook Name differs and NewName is blank' {
        $src = Write-Ini 'a.ini' $script:Good
        $plan = New-Plan (New-Row @{ Name = 'GATEWAY1' }) $src
        @($plan.AllWarnings | Where-Object { $_ -match "workbook Name 'GATEWAY1' differs from the INI VM name 'UAG1'; the VM takes the name of the INI\. To name it in the workbook, fill the NewName column" }).Count | Should -Be 1
        $named = New-Plan (New-Row @{ Name = 'GATEWAY1'; NewName = 'UAG1-NEW' }) $src
        @($named.AllWarnings | Where-Object { $_ -match 'differs from the INI VM name' }).Count | Should -Be 0
    }
    It 'finds two rows deploying under one VM name by the NewName, and lets two INIs of one name apart by it' {
        $a = Write-Ini 'c1.ini' $script:Good
        $b = Write-Ini 'c2.ini' ($script:Good.Replace('192.0.2.10', '192.0.2.20').Replace('198.51.100.10', '198.51.100.20'))
        $r1 = New-Row @{ Name = 'R1'; IniFile = 'c1.ini'; NewName = 'VM-A' }
        $r2 = New-Row @{ Name = 'R2'; IniFile = 'c2.ini'; NewName = 'VM-B' }
        $p1 = New-Plan $r1 $a; $p2 = New-Plan $r2 $b
        $ok = Get-UagDeployConflicts -EnabledRows @($r1, $r2) -IniRoot $script:IniDir -Plans @($p1, $p2)
        @($ok.Errors | Where-Object { $_ -match 'VM name' }).Count | Should -Be 0 -Because 'both INIs say name=UAG1 and the workbook names two VMs'
        $r2.NewName = 'VM-A'
        $clash = Get-UagDeployConflicts -EnabledRows @($r1, $r2) -IniRoot $script:IniDir -Plans @($p1, $p2)
        ($clash.Errors -join "`n") | Should -Match "VM name 'VM-A' is used by c1\.ini, c2\.ini"
    }
    It 'files the prepared INI under the NewName, and a resume finds it there without preparing again' {
        $src = Write-Ini 'a.ini' $script:Good
        $row = New-Row @{ NewName = 'UAG1-2609T' }
        $plan = New-Plan $row $src
        $run = Join-Path $script:Work 'run-newname'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $path = Save-UagPreparedIni -Plan $plan -RunDir $run
        $path | Should -Be (Join-Path (Join-Path (Join-Path $run 'deploy') 'UAG1') 'UAG1-2609T.prepared.ini')
        (Get-Content -LiteralPath $path -Raw) | Should -Match '(?m)^name=UAG1-2609T\r?$'
        [IO.File]::ReadAllText($src) | Should -BeExactly $script:Good
        $again = Get-UagPreparedIni -Row $row -IniPath $src -Context (New-Ctx @{ Resuming = $true; RunDir = $run }) 6>$null
        $again.Reused | Should -BeTrue
        $again.PreparedPath | Should -Be $path
        @($again.Fills | ForEach-Object { $_.Key }) | Should -Be @('name')
        $plan2 = Get-UagDeployPlan -Row $row -IniPath $src -DeployDir $script:Pkg -Prepared $again 6>$null
        $plan2.AllErrors | Should -BeNullOrEmpty
        [string]$plan2.VmName | Should -BeExactly 'UAG1-2609T'
        (Get-UagPlanIniPath -Plan $plan2) | Should -Be $path
    }
    It 'gives the workers of Verify the function which names the VM of check 1' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $m = [regex]::Match($text, "(?s)\`$fns = @\('Initialize-UiStyle', 'Get-WrappedLines'.*?'Invoke-UagVerifyRow'.*?\+ \`$script:UagLiftedFunctionNames")
        $m.Success | Should -BeTrue
        $m.Value | Should -Match "'Get-UagRowVmName'"
    }
    It 'opens the vCenter session of a Verify run for a row whose VM is named by the workbook' {
        # The INI names no VM: only the NewName of the row makes the row one with a VM to look up.
        $src = Write-Ini 'noname.ini' ($script:Good -replace '(?m)^name=UAG1\r?\n', '')
        $row = New-Row @{ IniFile = 'noname.ini'; NewName = 'UAG9' }
        $row | Add-Member -NotePropertyName IniPath -NotePropertyValue $src
        $bare = New-Row @{ IniFile = 'noname.ini' }
        $bare | Add-Member -NotePropertyName IniPath -NotePropertyValue $src
        function Resolve-UagVcCredential { param($VcHost, $Port, $Default) return $null }
        @((Get-UagVerifyVcSession -Rows @($bare) -Credential $null).Keys).Count | Should -Be 0
        $s = Get-UagVerifyVcSession -Rows @($row) -Credential $null
        @($s.Keys) | Should -Be @('vcenter.example.test:443')
        $s['vcenter.example.test:443']['NoCredential'] | Should -BeTrue -Because 'the test holds no credential, so no login is tried'
    }
}

Describe 'A mask of asterisks is no secret' {
    It 'tells a mask from a value' {
        foreach ($v in '*****', '*', ' *** ', '********************') { (Test-UagIniMask -Value $v) | Should -BeTrue -Because "'$v'" }
        foreach ($v in '', '   ', 'a***', '**a**', '*****x', 'Pa55*word') { (Test-UagIniMask -Value $v) | Should -BeFalse -Because "'$v'" }
    }
    It 'knows the two credential-like keys the module reads from an INI, by section' {
        (Test-UagIniSecretRead -Section 'SecurIDAuth' -Key 'accessKey') | Should -BeTrue
        (Test-UagIniSecretRead -Section 'securidauth' -Key 'ACCESSKEY') | Should -BeTrue -Because 'the module reads names without regard to letter case'
        (Test-UagIniSecretRead -Section 'OpswatEndpointComplianceCheckSettings' -Key 'clientSecret') | Should -BeTrue
        (Test-UagIniSecretRead -Section 'General' -Key 'accessKey') | Should -BeFalse
        (Test-UagIniSecretRead -Section 'AirwatchTunnelGateway' -Key 'apiServerPassword') | Should -BeFalse
        (Test-UagIniSecretRead -Section '' -Key '') | Should -BeFalse
    }
    It 'knows the credential-like keys the module never reads from an INI' {
        foreach ($k in 'apiServerPassword', 'outboundProxyPassword', 'sharedSecret', 'sharedSecret_2', 'APISERVERPASSWORD') { (Test-UagIniCredentialUnread -Key $k) | Should -BeTrue -Because $k }
        foreach ($k in 'accessKey', 'clientSecret', 'communityName', 'rootPassword', 'name', '') { (Test-UagIniCredentialUnread -Key $k) | Should -BeFalse -Because $k }
        # Every key of the list is one the lint reads as a credential.
        foreach ($k in $script:UagIniUnreadCredentialKeys) { (Test-UagIniCredentialKey -Key $k) | Should -BeTrue -Because $k }
    }
    It 'reads a numbered key as a credential too' {
        (Test-UagIniCredentialKey -Key 'sharedSecret_2') | Should -BeTrue
        (Test-UagIniCredentialKey -Key 'sharedSecret') | Should -BeTrue
        (Test-UagIniCredentialKey -Key 'passwordPolicyMinLen') | Should -BeFalse
    }
    It 'says nothing about the mask of an export in a line the module never reads' {
        $lint = Get-UagIniLint -Text ($script:Good + $script:Tunnel.Replace('%PW%', "apiServerPassword=*****`n"))
        ($lint.Warnings -join "`n") | Should -Not -Match 'apiServerPassword'
        $lint.Errors | Should -BeNullOrEmpty
        (Protect-Text 'the mask ***** stays readable') | Should -BeExactly 'the mask ***** stays readable' -Because 'a mask is never registered as a secret'
    }
    It 'warns about a mask where the module reads the line: the asterisks would reach the appliance' {
        $lint = Get-UagIniLint -Text ($script:Good + "`n[SecurIDAuth]`naccessKey=*****`n`n[OpswatEndpointComplianceCheckSettings]`nclientSecret=****`n`n[SnmpSettings]`ncommunityName=*****`n")
        $w = $lint.Warnings -join "`n"
        $w | Should -Match 'line \d+: \[SecurIDAuth\] accessKey holds asterisks, the mask an export writes in place of a stored secret: the module sends them to the appliance as the value'
        $w | Should -Match 'line \d+: \[OpswatEndpointComplianceCheckSettings\] clientSecret holds asterisks'
        $w | Should -Match 'line \d+: \[SnmpSettings\] communityName holds asterisks, the mask of an export and no community name'
        $w | Should -Not -Match 'holds a credential-like value'
    }
    It 'still warns about a real value, hides it, and says the module does not read the line' {
        $lint = Get-UagIniLint -Text ($script:Good + $script:Tunnel.Replace('%PW%', "apiServerPassword=Pl4inSecret!`n"))
        $w = $lint.Warnings -join "`n"
        $w | Should -Match 'line \d+: \[AirwatchTunnelGateway\] apiServerPassword holds a credential-like value \(hidden\); the module does not read this line'
        $w | Should -Match 'a prepared INI leaves the line empty'
        $w | Should -Not -Match 'Pl4inSecret'
        (Protect-Text 'x Pl4inSecret! y') | Should -Not -Match 'Pl4inSecret' -Because 'the lint registers the value as a secret'
    }
    It 'copies an INI holding only masks: the prepared text keeps the line byte for byte' {
        $src = Write-Ini 'mask.ini' ($script:Good + $script:Tunnel.Replace('%PW%', "apiServerPassword=*****`n"))
        $plan = New-Plan (New-Row @{ IniFile = 'mask.ini'; NewName = 'UAG1-2609T' }) $src
        $plan.AllErrors | Should -BeNullOrEmpty
        $plan.Prepared.Text | Should -Match '(?m)^apiServerPassword=\*{5}$'
        @($plan.Prepared.Cleared).Count | Should -Be 0
    }
}

Describe 'A real value in a line the module never reads is left empty in the prepared INI' {
    It 'empties every line of one key in one section and nothing else' {
        $lines = Split-UagIniText -Text "[A]`r`nk=1`r`napiServerPassword=first`r`n;apiServerPassword=second`r`nother=apiServerPassword`r`n[B]`r`napiServerPassword=third`r`n"
        $r = Clear-UagIniLineKey -Lines $lines -Section 'a' -Key 'APISERVERPASSWORD'
        $r.Cleared | Should -Be 2
        @($r.Lines).Count | Should -Be $lines.Count
        ($r.Lines -join '') | Should -BeExactly "[A]`r`nk=1`r`napiServerPassword=`r`n;apiServerPassword=`r`nother=apiServerPassword`r`n[B]`r`napiServerPassword=third`r`n"
        (Clear-UagIniLineKey -Lines $lines -Section 'C' -Key 'apiServerPassword').Cleared | Should -Be 0
    }
    It 'leaves the line empty in the prepared text, names the key and never the value' {
        $src = Write-Ini 'real.ini' ($script:Good + $script:Tunnel.Replace('%PW%', "apiServerPassword=Pl4inSecret!`napiServerPassword=Second0ne!`n"))
        $before = [IO.File]::ReadAllText($src)
        $plan = New-Plan (New-Row @{ IniFile = 'real.ini'; NewName = 'UAG1-2609T' }) $src
        $plan.AllErrors | Should -BeNullOrEmpty
        $plan.Prepared.Text | Should -Not -Match 'Pl4inSecret|Second0ne'
        @(($plan.Prepared.Text -split "`n") | Where-Object { $_ -eq 'apiServerPassword=' }).Count | Should -Be 2
        $c = @($plan.Prepared.Cleared)
        $c.Count | Should -Be 1
        $c[0].Section | Should -Be 'AirwatchTunnelGateway'; $c[0].Key | Should -Be 'apiServerPassword'
        ($plan.AllWarnings -join "`n") | Should -Match '\[AirwatchTunnelGateway\] apiServerPassword holds a credential-like value \(hidden\) in the INI; the prepared INI leaves the line empty'
        $block = @(Get-UagPreparedLines -Plans @($plan))
        $shown = (@($block) + @($plan.AllWarnings)) -join "`n"
        $block[0] | Should -BeExactly '  Prepared INI for UAG1: 1 key set, 1 key left empty'
        $at = [array]::IndexOf($block, '    Left empty:')
        $at | Should -BeGreaterThan 0
        $block[$at + 1] | Should -BeExactly '      [AirwatchTunnelGateway] apiServerPassword'
        ((@($block[($at + 2)..($block.Count - 1)]) -join ' ') -replace '\s+', ' ').Trim() | Should -Match '^a credential-like value the module never reads from an INI \(it takes the value from a parameter or from its own question\); the prepared INI holds no secret$'
        $shown | Should -Not -Match 'Pl4inSecret|Second0ne'
        [IO.File]::ReadAllText($src) | Should -BeExactly $before
        # The apply: the file, the state record and the run log hold the key and never the value.
        $run = Join-Path $script:Work 'run-real'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $path = Save-UagPreparedIni -Plan $plan -RunDir $run
        foreach ($f in @(Get-ChildItem -LiteralPath $run -Recurse -File)) { (Get-Content -LiteralPath $f.FullName -Raw) | Should -Not -Match 'Pl4inSecret|Second0ne' -Because $f.Name }
        $st = Get-UagState -RunDir $run -Name 'UAG1'
        @($st.prepared.cleared).Count | Should -Be 1
        $st.prepared.cleared[0].key | Should -Be 'apiServerPassword'
        [string]$st.steps.prepare.detail | Should -Match '1 credential line\(s\) left empty \(\[AirwatchTunnelGateway\] apiServerPassword\)'
        # A resume reads the record back.
        $again = Get-UagPreparedIni -Row (New-Row @{ IniFile = 'real.ini'; NewName = 'UAG1-2609T' }) -IniPath $src -Context (New-Ctx @{ Resuming = $true; RunDir = $run }) 6>$null
        $again.Reused | Should -BeTrue
        @($again.Cleared | ForEach-Object { "[$($_.Section)] $($_.Key)" }) | Should -Be @('[AirwatchTunnelGateway] apiServerPassword')
        $path | Should -Exist
    }
    It 'still refuses the copy for a real value in a line the module reads, and for any other credential-like key' {
        foreach ($case in @(@{ Tail = "`n[SecurIDAuth]`naccessKey=RealKey123`n"; Key = '\[SecurIDAuth\] accessKey' },
                            @{ Tail = "`n[OpswatEndpointComplianceCheckSettings]`nclientSecret=RealSecret123`n"; Key = '\[OpswatEndpointComplianceCheckSettings\] clientSecret' },
                            @{ Tail = "`n[SnmpSettings]`ncommunityName=public99`n"; Key = '\[SnmpSettings\] communityName' },
                            @{ Tail = "`n[SnmpSettings]`nauthPassword=SnmpAuth99`n"; Key = '\[SnmpSettings\] authPassword' })) {
            $src = Write-Ini 'held.ini' ($script:Good + $case.Tail)
            $p = Get-UagPreparedIni -Row (New-Row @{ IniFile = 'held.ini'; NewName = 'UAG1-2609T' }) -IniPath $src -Context (New-Ctx @{}) 6>$null
            $e = $p.Errors -join "`n"
            $e | Should -Match "the INI holds a credential-like value \($($case.Key); hidden\) and the preparation changes the INI \(name\)" -Because $case.Key
            $e | Should -Not -Match 'RealKey123|RealSecret123|public99|SnmpAuth99'
            @($p.Cleared).Count | Should -Be 0
        }
    }
    It 'makes no copy for the credential line alone: an INI nothing else changes is deployed as it is' {
        $src = Write-Ini 'asis.ini' ($script:Good + $script:Tunnel.Replace('%PW%', "apiServerPassword=Pl4inSecret!`n"))
        $plan = New-Plan (New-Row @{ IniFile = 'asis.ini' }) $src
        $plan.Prepared.Changed | Should -BeFalse
        @($plan.Prepared.Cleared).Count | Should -Be 0
        ($plan.AllWarnings -join "`n") | Should -Match 'apiServerPassword holds a credential-like value \(hidden\)'
        (Get-UagPlanIniPath -Plan $plan) | Should -Be $src
    }
}

Describe 'A cycle with -ImportAfterDeploy says what its import will overwrite' {
    BeforeAll {
        function New-Old([hashtable]$System = @{}, $View = 'https://cs.example.test') {
            $sys = [ordered]@{ uagName = 'OLDUAG'; quiesceMode = $false; ceipEnabled = $false; sessionTimeout = 36000000; tls12Enabled = $true; allowedHostHeaderValues = @('old.example.test')
                               dns = '198.51.100.2'; passwordPolicySettings = [pscustomobject]@{ passwordPolicyMinLen = 8 }; adminPasswordPolicySettings = [pscustomobject]@{ passwordPolicyMinLen = 8 } }
            foreach ($k in $System.Keys) { $sys[$k] = $System[$k] }
            return [pscustomobject]@{
                generalSettings = [pscustomobject]@{ ip0 = '192.0.2.99'; ip1 = '198.51.100.99'; dns = '198.51.100.9' }
                systemSettings = [pscustomobject]$sys
                edgeServiceSettingsList = [pscustomobject]@{ edgeServiceSettingsList = @([pscustomobject]@{ identifier = 'VIEW'; enabled = $true; proxyDestinationUrl = $View }) }
            }
        }
        function Get-Ini([string]$Extra = '') { return (ConvertFrom-UagIniLines -Lines (Split-UagIniText -Text ($script:Good.Replace("sshEnabled=true`n", "sshEnabled=true`nsessionTimeout=36000000`ntls12Enabled=true`nuagName=NEWUAG`nquiesceMode=true`n") + $Extra))) }
    }
    It 'agrees when the INI and the export say the same, and leaves out what the import keeps for the new appliance' {
        $r = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old)
        @($r.Differ).Count | Should -Be 0
        $r.Compared | Should -BeGreaterThan 2
        $r.Kept | Should -BeGreaterThan 1 -Because 'uagName and quiesceMode differ here and are kept for the new appliance; the ssh keys are not in this export'
        @($r.Lines).Count | Should -Be 1
        $r.Lines[0] | Should -Match '^the import after the deployment: the INI of the replacement and the export agree on the \d+ setting\(s\) compared, so the import changes none of them$'
    }
    It 'lists a setting the INI sets differently, with both values' {
        $r = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old -System @{ sessionTimeout = 600000; ceipEnabled = $true } -View 'https://old-cs.example.test')
        $keys = @($r.Differ | ForEach-Object { "[$($_.Section)] $($_.Key)" })
        $keys | Should -Contain '[General] sessionTimeout'
        $keys | Should -Contain '[Horizon] proxyDestinationUrl'
        $keys | Should -Contain '[(deploy)] -ceipEnabled false' -Because 'the import brings the CEIP setting of the old appliance back'
        $keys | Should -Not -Contain '[General] uagName'
        $keys | Should -Not -Contain '[General] quiesceMode'
        $text = $r.Lines -join "`n"
        $text | Should -Match "^the import after the deployment sets 3 of the \d+ setting\(s\) compared to the value of the old appliance, in place of the value of the INI:"
        $text | Should -Match "\[General\] sessionTimeout: INI '36000000', old appliance '600000'"
        $text | Should -Match "\[Horizon\] proxyDestinationUrl: INI 'https://cs\.example\.test', old appliance 'https://old-cs\.example\.test'"
    }
    It 'says so when the export holds no value for a setting of the INI' {
        $old = New-Old
        $old.systemSettings.PSObject.Properties.Remove('sessionTimeout')
        $r = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings $old
        $d = @($r.Differ | Where-Object { $_.Key -eq 'sessionTimeout' })
        $d.Count | Should -Be 1; $d[0].Absent | Should -BeTrue
        ($r.Lines -join "`n") | Should -Match "\[General\] sessionTimeout: INI '36000000', old appliance has no such value \(the appliance decides, usually its default\)"
    }
    It 'compares the ssh keys only when the export holds them' {
        $without = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old)
        @($without.Differ | Where-Object { $_.Key -eq 'sshEnabled' }).Count | Should -Be 0
        $with = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old -System @{ sshEnabled = $false })
        @($with.Differ | Where-Object { $_.Key -eq 'sshEnabled' }).Count | Should -Be 1
        $with.Compared | Should -Be ($without.Compared + 1)
    }
    It 'shortens a long list and a long value, and never shows a registered secret' {
        Register-Secret 'https://old-cs.example.test'
        $r = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old -System @{ sessionTimeout = 600000; ceipEnabled = $true; tls12Enabled = $false } -View 'https://old-cs.example.test') -Show 2
        @($r.Differ).Count | Should -Be 4
        @($r.Lines).Count | Should -Be 4
        $r.Lines[-1] | Should -BeExactly '  ... and 2 more'
        ($r.Lines -join "`n") | Should -Not -Match 'old-cs\.example\.test'
        $long = Get-UagCycleImportOverwrite -Ini (Get-Ini) -OldSettings (New-Old -View ('https://' + ('x' * 90) + '.example.test'))
        @($long.Lines | Where-Object { $_ -match 'proxyDestinationUrl' })[0] | Should -Match "old appliance 'https://x{49}\.\.\.'$"
    }
    It 'writes the report of a row: the console lines, the file with every key and one line in the run log' {
        $run = Join-Path $script:Work 'run-ow'
        $exp = Join-Path (Join-Path $run 'export') 'UAG1'; $null = New-Item -ItemType Directory -Path $exp -Force
        $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $json = Join-Path $exp 'old1.example.test-settings-20261121-101500.json'
        [IO.File]::WriteAllText($json, ((New-Old -System @{ sessionTimeout = 600000 }) | ConvertTo-Json -Depth 20))
        $plan = [pscustomobject]@{ Name = 'UAG1'; Path = (Join-Path $script:IniDir 'a.ini'); Ini = (Get-Ini) }
        $script:File = ''
        $out = Out-Lines { $script:File = Write-UagCycleImportOverwrite -RunDir $run -Name 'UAG1' -Plan $plan }
        $flat = Flat $out
        $flat | Should -Match '\[note\] the import after the deployment sets 1 of the \d+ setting\(s\) compared to the value of the old appliance'
        $flat | Should -Match "\[General\] sessionTimeout: INI '36000000', old appliance '600000'"
        $flat | Should -Match 'every key: import[\\/]UAG1[\\/]overwrite-preview\.json; to keep a value of the INI, change it on the old appliance before the cycle, or on the new one after it'
        $script:File | Should -Be (Join-Path (Join-Path (Join-Path $run 'import') 'UAG1') 'overwrite-preview.json')
        $rec = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($rec.differ).Count | Should -Be 1
        $rec.differ[0].Key | Should -Be 'sessionTimeout'; $rec.differ[0].Ini | Should -Be '36000000'; $rec.differ[0].Old | Should -Be '600000'
        @($rec.keptForTheNewAppliance) | Should -Contain 'systemSettings.uagName'
        (Get-Content -LiteralPath (Join-Path $run 'run.log') -Raw) | Should -Match 'cycle UAG1 import-overwrite-preview differ=1 compared=\d+ notCompared=\d+'
    }
    It 'never stops a row: no export, or a plan without an INI, is no report and no error' {
        $run = Join-Path $script:Work 'run-ow-none'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $plan = [pscustomobject]@{ Name = 'UAG1'; Path = 'a.ini'; Ini = (Get-Ini) }
        (Write-UagCycleImportOverwrite -RunDir $run -Name 'UAG1' -Plan $plan) | Should -Be ''
        (Write-UagCycleImportOverwrite -RunDir $run -Name 'UAG1' -Plan ([pscustomobject]@{ Name = 'UAG1'; Path = 'a.ini'; Ini = $null })) | Should -Be ''
        Test-Path (Join-Path $run 'import') | Should -BeFalse
    }
    It 'names the paths the import of a cycle keeps for the new appliance' {
        $script:UagCycleImportKeptPaths | Should -Be @('generalSettings.', 'systemSettings.uagName', 'systemSettings.quiesceMode', 'systemSettings.allowedHostHeaderValues', 'kerberosRealmSettingsList.')
    }
}
