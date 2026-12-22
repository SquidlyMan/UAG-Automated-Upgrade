# UAG-Automated-Deploy.ps1: the dry-run checks, the CEIP parameter, the
# password policy and the child verdict.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    . (Get-ScriptFunctionScriptBlock (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    Initialize-UiStyle
    $script:DeployDir = Join-Path ([IO.Path]::GetTempPath()) ("uag-pkg-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:DeployDir -Force
    foreach ($f in 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', 'euc-unified-access-gateway-26.06.0.0-24570563_OVF10.ova', 'new.ova') {
        [IO.File]::WriteAllText((Join-Path $script:DeployDir $f), '')
    }
    function Invoke-Lint([string]$Fixture, [string]$Release = '26.09') {
        $lint = Get-UagIniLint -Path (Get-FixturePath "ini/$Fixture")
        $plan = $null
        if ($lint.Ini) { $plan = Test-UagIniPlan -Ini $lint.Ini -Label $Fixture -DeployDir $script:DeployDir -PackageRelease $Release -Path (Get-FixturePath "ini/$Fixture") }
        $errs = @($lint.Errors) + @($(if ($plan) { $plan.Errors } else { @() }))
        $warns = @($lint.Warnings) + @($(if ($plan) { $plan.Warnings } else { @() }))
        return [pscustomobject]@{ Lint = $lint; Plan = $plan; Errors = $errs; Warnings = $warns; Text = (($errs + $warns) -join "`n") }
    }
}
AfterAll { Remove-Item -LiteralPath $script:DeployDir -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Dry-run lint' {
    It 'passes the good two-NIC INI, whose target carries no password' {
        $r = Invoke-Lint 'good-twonic.ini'
        $r.Errors | Should -BeNullOrEmpty
        $r.Plan.VmName | Should -Be 'UAG1'
        $r.Plan.TargetInfo.HasPassword | Should -BeFalse
        $r.Plan.Prompts -join ';' | Should -Not -Match 'vCenter'
        $r.Plan.TargetInfo.HostName | Should -Be 'vcenter.example.test'
        $r.Plan.TargetInfo.User | Should -Be 'administrator%40vsphere.local'
    }
    It 'refuses double-quoted values (UAG-14474)' {
        $r = Invoke-Lint 'quoted-values.ini'
        @($r.Errors | Where-Object { $_ -match 'UAG-14474' }).Count | Should -Be 2
    }
    It 'refuses the combined [Airwatch] SEG and Content Gateway flags' {
        $r = Invoke-Lint 'seg-cg-combined.ini'
        $r.Text | Should -Match 'secureEmailGatewayEnabled=true'
        $r.Text | Should -Match 'contentGatewayEnabled=true'
        $r.Plan.UemKinds | Should -Be @('Airwatch')
    }
    It 'refuses boolean spellings other than true/false and the PASSWORD placeholder, warns on quiesceMode and " #"' {
        $r = Invoke-Lint 'bad-booleans.ini'
        @($r.Errors | Where-Object { $_ -match 'is not true or false; uagdeploy\.ps1 26\.09 stops on it' }).Count | Should -Be 3
        @($r.Errors | Where-Object { $_ -match 'PASSWORD placeholder' }).Count | Should -Be 1
        $r.Text | Should -Match 'quiesceMode=true'
        $r.Text | Should -Match "contains ' #'"
        $r.Plan.Quiesce | Should -BeTrue
    }
    It 'refuses ip1 without a two-NIC deploymentOption' {
        $r = Invoke-Lint 'nic-mismatch.ini'
        $r.Text | Should -Match 'drops the management NIC'
    }
    It 'refuses missing file pointers from the uagdeploy folder and lists the prompts' {
        $r = Invoke-Lint 'file-pointers.ini'
        foreach ($k in 'sshPublicKey1', 'pemCerts', 'pemPrivKey', 'metadataXmlFile', 'trustedCert1') { $r.Text | Should -Match "\b$k=" }
        $r.Plan.UemKinds | Should -Be @('AirwatchTunnelGateway')
        $r.Plan.Prompts -join ';' | Should -Match 'SNMP v1/v2c community name'
    }
    It 'reports the parser forms the module reads differently' {
        $r = Invoke-Lint 'parser-forms.ini'
        # 0.10.1: the key and the line number only, never the value or the whole line.
        $r.Text | Should -Match "line 3: the key 'name' is skipped by the module"
        $r.Text | Should -Match "line 4: the key 'ds' is skipped by the module"
        (@($r.Lint.Errors) + @($r.Lint.Warnings)) -join "`n" | Should -Not -Match 'UAG9|DS1|UAG8|plain line without equals'
        $r.Text | Should -Match "';' is not a comment"
        $r.Text | Should -Match "reads this line as the key 'name' \(the text before '=' is 'foo\.name'"
        $r.Text | Should -Match "reads this line as the key 'key' \(the text before '=' is 'my key'"
        $r.Text | Should -Match 'empty value'
        $r.Text | Should -Match "has no '='"
    }
    It 'reports a key before any header, a header with whitespace and a repeated header' {
        $r = Invoke-Lint 'header-forms.ini'
        $r.Text | Should -Match 'before any \[Section\] header'
        $r.Text | Should -Match 'surrounding whitespace'
        $r.Text | Should -Match 'appears again'
        $r.Lint.Ini | Should -BeNullOrEmpty
        $r2 = Invoke-Lint 'repeated-header.ini'
        $r2.Text | Should -Match 'surrounding whitespace'
        $r2.Text | Should -Match '\[General\] appears again'
    }
    It 'refuses an OVA older than the package and only warns without -PackageRelease' {
        (Invoke-Lint 'old-ova.ini' '26.09').Text | Should -Match 'older than the package'
        $r = Invoke-Lint 'old-ova.ini' ''
        $r.Errors | Should -BeNullOrEmpty
        $r.Text | Should -Match 'pass -PackageRelease'
    }
    It 'refuses a target with a slash after the PASSWORD placeholder, and a password inside target=' {
        $tmp = Join-Path $script:DeployDir 'target.ini'
        [IO.File]::WriteAllText($tmp, "[General]`nname=T`nsource=./new.ova`ntarget=vi://administrator@vsphere.local:PASSWORD/@vcenter.example.com/DC1/host/Cluster1`nds=D`ndeploymentOption=onenic`n")
        $lint = Get-UagIniLint -Path $tmp
        ($lint.Errors -join ';') | Should -Match "PASSWORD placeholder.*remove ':PASSWORD'"
        $plan = Test-UagIniPlan -Ini $lint.Ini -Label 't' -DeployDir $script:DeployDir -PackageRelease '' -Path $tmp
        ($plan.Errors -join ';') | Should -Match "stray '/'"
        [IO.File]::WriteAllText($tmp, "[General]`nname=T`nsource=./new.ova`ntarget=vi://admin:Secret1!@vc.example.test/DC1/host/C`nds=D`ndeploymentOption=onenic`nadminPasswordExpirationDays=90`npasswordPolicyMinLen=12`n")
        $lint = Get-UagIniLint -Path $tmp
        ($lint.Errors -join ';') | Should -Match 'vCenter password inside the INI.*pass -AllowPasswordInTarget'
        ($lint.Warnings -join ';') | Should -Not -Match 'ExpirationDays|passwordPolicyMinLen'
        $lint2 = Get-UagIniLint -Path $tmp -AllowPasswordInTarget
        $lint2.Errors | Should -BeNullOrEmpty
        ($lint2.Warnings -join ';') | Should -Match 'AllowPasswordInTarget given'
    }
}

Describe 'vCenter password at launch' {
    BeforeAll {
        $script:Out = Join-Path ([IO.Path]::GetTempPath()) ("uag-launch-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:Out -Force
        $script:VcCred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'Vc@Pw:1!/x' -AsPlainText -Force))
    }
    AfterAll { Remove-Item -LiteralPath $script:Out -Recurse -Force -ErrorAction SilentlyContinue }
    It 'writes a launch copy with the password percent-encoded in target= and every other line unchanged' {
        $src = Get-FixturePath 'ini/good-twonic.ini'
        $dest = Write-UagLaunchIni -Path $src -Credential $script:VcCred -OutDir $script:Out -SafeVm 'UAG1'
        $dest | Should -Be (Join-Path $script:Out 'UAG1.launch.ini')
        $a = [IO.File]::ReadAllLines($src); $b = [IO.File]::ReadAllLines($dest)
        $b.Count | Should -Be $a.Count
        for ($i = 0; $i -lt $a.Count; $i++) {
            if ($a[$i] -like 'target=*') { $b[$i] | Should -Be 'target=vi://administrator%40vsphere.local:Vc%40Pw%3A1%21%2Fx@vcenter.example.test/DC1/host/Cluster1' }
            else { $b[$i] | Should -BeExactly $a[$i] }
        }
        [IO.File]::ReadAllBytes($dest)[0] | Should -Not -Be 0xEF
    }
    It 'takes the user name from the credential when target= has none, and registers both password forms for masking' {
        $tmp = Join-Path $script:Out 'nouser.ini'
        [IO.File]::WriteAllText($tmp, "[General]`nname=T`ntarget=vi://vc.example.test:8443/DC1/host/C`n")
        $dest = Write-UagLaunchIni -Path $tmp -Credential $script:VcCred -OutDir $script:Out -SafeVm 'T'
        [IO.File]::ReadAllLines($dest)[2] | Should -Be 'target=vi://administrator%40vsphere.local:Vc%40Pw%3A1%21%2Fx@vc.example.test:8443/DC1/host/C'
        Protect-Text 'Vc@Pw:1!/x and Vc%40Pw%3A1%21%2Fx' | Should -Be '******** and ********'
    }
    It 'rewrites an indented target= line too (the module reads it)' {
        $tmp = Join-Path $script:Out 'indent.ini'
        [IO.File]::WriteAllText($tmp, "[General]`nname=T`n   target=vi://u@vc.example.test/DC`n")
        $dest = Write-UagLaunchIni -Path $tmp -Credential $script:VcCred -OutDir $script:Out -SafeVm 'I'
        [IO.File]::ReadAllLines($dest)[2] | Should -Be '   target=vi://u:Vc%40Pw%3A1%21%2Fx@vc.example.test/DC'
    }
    It 'scrubs a transcript of every registered password' {
        $t = Join-Path $script:Out 'transcript.txt'
        [IO.File]::WriteAllText($t, "Opening VI target: vi://administrator%40vsphere.local:Vc%40Pw%3A1%21%2Fx@vc/DC`nplain Vc@Pw:1!/x`n")
        Protect-UagFile -Path $t
        [IO.File]::ReadAllText($t) | Should -Not -Match 'Vc%40Pw|Vc@Pw'
        [IO.File]::ReadAllText($t) | Should -Match 'vi://administrator%40vsphere.local:\*\*\*\*\*\*\*\*@vc/DC'
    }
}

Describe 'Workbook Fqdn against the management NIC' {
    BeforeAll {
        $script:Three = [pscustomobject]@{ Option = 'threenic'; Ip0 = '192.0.2.10'; Ip1 = '198.51.100.10'; Ip2 = '203.0.113.10' }
        $script:One = [pscustomobject]@{ Option = ''; Ip0 = '192.0.2.10'; Ip1 = ''; Ip2 = '' }
    }
    It 'accepts the management address on three NICs and the only address on one NIC' {
        Get-UagWorkbookAddressWarning -Fqdn '198.51.100.10' -Plan $script:Three | Should -BeNullOrEmpty
        Get-UagWorkbookAddressWarning -Fqdn '192.0.2.10' -Plan $script:One | Should -BeNullOrEmpty
        Get-UagWorkbookAddressWarning -Fqdn 'uag3-adm.example.test' -Plan $script:Three | Should -BeNullOrEmpty
    }
    It 'names the NIC when the workbook holds the Internet or the back-end address' {
        Get-UagWorkbookAddressWarning -Fqdn '192.0.2.10' -Plan $script:Three | Should -Match 'Internet-facing address \(ip0\).*management NIC \(eth1\), ip1=198\.51\.100\.10'
        Get-UagWorkbookAddressWarning -Fqdn '203.0.113.10' -Plan $script:Three | Should -Match 'back-end address \(ip2\)'
        Get-UagWorkbookAddressWarning -Fqdn '203.0.113.99' -Plan $script:Three | Should -Match 'not one of the INI addresses'
        Get-UagWorkbookAddressWarning -Fqdn '203.0.113.99' -Plan $script:One | Should -Match 'eth0, the only NIC, ip0=192\.0\.2\.10'
    }
}

Describe 'Get-UagTargetInfo' {
    It 'parses <Target>' -ForEach @(
        @{ Target = 'vi://user@vc.example.test/DC/host/C'; User = 'user'; HostName = 'vc.example.test'; Pwd = $false; Port = 443 }
        @{ Target = 'vi://administrator%40vsphere.local:pw@vc.example.test:8443/DC'; User = 'administrator%40vsphere.local'; HostName = 'vc.example.test'; Pwd = $true; Port = 8443 }
        @{ Target = 'vi://administrator@vsphere.local@vc.example.test/DC'; User = 'administrator@vsphere.local'; HostName = 'vc.example.test'; Pwd = $false; Port = 443 }
        @{ Target = 'vi://vc.example.test/'; User = $null; HostName = 'vc.example.test'; Pwd = $false; Port = 443 }
    ) {
        $t = Get-UagTargetInfo -Target $Target
        $t.User | Should -Be $User; $t.HostName | Should -Be $HostName; $t.HasPassword | Should -Be $Pwd; $t.Port | Should -Be $Port
    }
    It 'rejects a non-vi locator' { Get-UagTargetInfo -Target 'https://vc' | Should -BeNullOrEmpty }
}

Describe 'Password policy before launch' {
    BeforeAll { $script:Plans = @([pscustomobject]@{ RootMinLen = 8; RootMinClass = 3; AdminMinLen = 14 }, [pscustomobject]@{ RootMinLen = 6; RootMinClass = 1; AdminMinLen = 8 }) }
    It 'applies the strictest root policy across the INIs' {
        @(Test-UagPasswordPolicy -Plain 'abcdefgh' -Kind root -Plans $script:Plans) -join ';' | Should -Match 'passwordPolicyMinClass 3'
        @(Test-UagPasswordPolicy -Plain 'Abc1!' -Kind root -Plans $script:Plans) -join ';' | Should -Match 'passwordPolicyMinLen 8'
        @(Test-UagPasswordPolicy -Plain 'Abcdefg1!' -Kind root -Plans $script:Plans).Count | Should -Be 0
    }
    It 'applies the module''s admin rules (length, digit, upper, lower, special from !@#$%^&*())' {
        @(Test-UagPasswordPolicy -Plain 'Short1!' -Kind admin -Plans $script:Plans) -join ';' | Should -Match 'adminPasswordPolicyMinLen 14'
        @(Test-UagPasswordPolicy -Plain 'abcdefghijklmn1' -Kind admin -Plans $script:Plans) -join ';' | Should -Match 'no upper-case'
        @(Test-UagPasswordPolicy -Plain 'Abcdefghijklm1-' -Kind admin -Plans $script:Plans) -join ';' | Should -Match 'special character'
        @(Test-UagPasswordPolicy -Plain 'Abcdefghijklm1!' -Kind admin -Plans $script:Plans).Count | Should -Be 0
    }
    It 'rejects quotes, backslashes, backticks and whitespace on either path' {
        foreach ($pw in "Ab1!x'y", 'Ab1!x"y', 'Ab1!x\y', 'Ab1!x y', 'Ab1!x`y') {
            @(Test-UagPasswordPolicy -Plain $pw -Kind root -Plans @()) -join ';' | Should -Match 'does not escape'
        }
    }
}

Describe 'Child command' {
    It 'passes -ceipEnabled false as a named parameter and reads every secret from the environment' {
        $c = Get-UagChildCommand -UemKinds @('AirwatchTunnelGateway', 'AirwatchSecureEmailGateway')
        $c | Should -Match '-ceipEnabled false'
        $c | Should -Not -Match 'ceip-no'
        $c | Should -Match '-rootPwd \$env:UAG_ROOT_PWD -adminPwd \$env:UAG_ADMIN_PWD'
        $c | Should -Match '-awTunnelGatewayAPIServerPwd \$env:UAG_AWTG_PWD'
        $c | Should -Match '-awSEGAPIServerPwd \$env:UAG_AWSEG_PWD'
        $c | Should -Not -Match 'awCGAPIServerPwd'
        $c | Should -Match 'Start-Transcript -LiteralPath'
        $c | Should -Match 'exit 3'
    }
    It 'binds against the stock uagdeploy.ps1 parameter block: -ceipEnabled false turns CEIP off' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..' 'Reference' 'uagdeploy-2609' 'uagdeploy.ps1'))) {
        $ps1 = Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($ps1, [ref]$tokens, [ref]$errors)
        $names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Contain 'ceipEnabled'
        $names | Should -Contain 'awTunnelGatewayAPIServerPwd'
        # The test uagdeploy.ps1 makes itself (line 371): 'false' -eq $false is true, 'ceip-no' -eq $false is false.
        ('false' -eq $false) | Should -BeTrue
        ('ceip-no' -eq $false) | Should -BeFalse
    }
}

Describe 'Child verdict' {
    BeforeAll {
        $script:Run = Join-Path ([IO.Path]::GetTempPath()) ("uag-run-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:Run -Force
    }
    AfterAll { Remove-Item -LiteralPath $script:Run -Recurse -Force -ErrorAction SilentlyContinue }
    It 'needs exit 0 AND the anchored success line' {
        $t = Join-Path $script:Run 'a.txt'
        [IO.File]::WriteAllText($t, "noise`nUAG virtual appliance UAG1 deployed successfully`n")
        (Get-UagChildVerdict -ExitCode 0 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG1').Ok | Should -BeTrue
        (Get-UagChildVerdict -ExitCode 1 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG1').Ok | Should -BeFalse
        (Get-UagChildVerdict -ExitCode 0 -TranscriptPath $t -VmName 'UAG10' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG10').Ok | Should -BeFalse
        [IO.File]::WriteAllText($t, "UAG virtual appliance UAG1 deployed successfully was not printed`n")
        (Get-UagChildVerdict -ExitCode 0 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG1').Ok | Should -BeFalse
    }
    It 'copies the ovftool log into the run folder and reports exit 3 as a transcript failure' {
        [IO.File]::WriteAllText((Join-Path $script:DeployDir 'log-UAG1.txt'), 'ovftool log')
        $t = Join-Path $script:Run 'b.txt'
        [IO.File]::WriteAllText($t, "UAG virtual appliance UAG1 deployed successfully`n")
        $v = Get-UagChildVerdict -ExitCode 0 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG1'
        $v.OvfToolLog | Should -Be (Join-Path $script:Run 'UAG1.ovftool-log.txt')
        Test-Path $v.OvfToolLog | Should -BeTrue
        (Get-UagChildVerdict -ExitCode 3 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:Run -SafeVm 'UAG1').Why | Should -Match 'transcript'
    }
}

Describe 'The child prompts the module raises (0.9.0)' {
    # The prediction follows uagdeploy.psm1 26.09: the v1/v2c community name
    # is asked only inside the [General] snmpEnabled=true test (4207-4208);
    # the v3 passwords under securityLevel alone (4171, 4184), with no
    # snmpEnabled test between 4132 and 4206.
    BeforeAll {
        $script:SnmpDir = Join-Path $script:DeployDir 'snmp-ini'
        $null = New-Item -ItemType Directory -Path $script:SnmpDir -Force
        $script:GoodText = Get-FixtureText 'ini/good-twonic.ini'
        function script:Get-SnmpPrompts([string]$Name, [string]$Text) {
            $p = Join-Path $script:SnmpDir $Name
            [IO.File]::WriteAllText($p, $Text)
            $lint = Get-UagIniLint -Path $p
            $lint.Errors | Should -BeNullOrEmpty
            $plan = Test-UagIniPlan -Ini $lint.Ini -Label $Name -DeployDir $script:DeployDir -PackageRelease '26.09' -Path $p
            return @($plan.Prompts)
        }
    }
    It 'predicts the v1/v2c community name only with snmpEnabled=true in [General]' {
        $on = $script:GoodText -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=true"
        @(Get-SnmpPrompts 'v12-on.ini' ($on + "`n[SnmpSettings]`nversion=V1_V2C`n")) | Should -Contain 'SNMP v1/v2c community name'
        $off = $script:GoodText -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=false"
        @(Get-SnmpPrompts 'v12-off.ini' ($off + "`n[SnmpSettings]`nversion=V1_V2C`n")) | Should -Not -Contain 'SNMP v1/v2c community name'
        @(Get-SnmpPrompts 'v12-none.ini' ($script:GoodText + "`n[SnmpSettings]`nversion=V1_V2C`n")) | Should -Not -Contain 'SNMP v1/v2c community name'
    }
    It 'predicts the v3 passwords under AUTH_PRIV or AUTH_NO_PRIV with or without snmpEnabled, nothing under NO_AUTH_NO_PRIV' {
        @(Get-SnmpPrompts 'v3-priv.ini' ($script:GoodText + "`n[SnmpSettings]`nversion=V3`nsecurityLevel=AUTH_PRIV`n")) | Should -Contain 'SNMP v3 passwords'
        $on = $script:GoodText -replace '(?m)^\[General\]\s*$', "[General]`nsnmpEnabled=true"
        @(Get-SnmpPrompts 'v3-priv-on.ini' ($on + "`n[SnmpSettings]`nversion=V3`nsecurityLevel=AUTH_PRIV`n")) | Should -Contain 'SNMP v3 passwords'
        @(Get-SnmpPrompts 'v3-nopriv.ini' ($script:GoodText + "`n[SnmpSettings]`nversion=V3`nsecurityLevel=AUTH_NO_PRIV`n")) | Should -Contain 'SNMP v3 passwords'
        $none = @(Get-SnmpPrompts 'v3-none.ini' ($script:GoodText + "`n[SnmpSettings]`nversion=V3`nsecurityLevel=NO_AUTH_NO_PRIV`n"))
        $none | Should -Not -Contain 'SNMP v3 passwords'
        $none | Should -Not -Contain 'SNMP v1/v2c community name'
        @(Get-SnmpPrompts 'v3-blank.ini' ($script:GoodText + "`n[SnmpSettings]`nversion=V3`n")) | Should -Not -Contain 'SNMP v3 passwords'
    }
}

Describe 'Child command -Titled (0.9.0; 0.10.1: the title and the transcript path from the environment)' {
    It 'names the window first from UAG_WINDOW_TITLE, expands no environment value into the text and leaves the call itself unchanged' {
        $plain = Get-UagChildCommand -UemKinds @('AirwatchTunnelGateway')
        $titled = Get-UagChildCommand -UemKinds @('AirwatchTunnelGateway') -Titled
        $prefix = 'try { $Host.UI.RawUI.WindowTitle = [string]$env:UAG_WINDOW_TITLE } catch { }; '
        $titled.StartsWith($prefix) | Should -BeTrue -Because "the command starts with the title block: $titled"
        $titled.Substring($titled.IndexOf('$ErrorActionPreference')) | Should -Be $plain -Because 'nothing but the title prefix changes'
        $titled | Should -Match '-rootPwd \$env:UAG_ROOT_PWD -adminPwd \$env:UAG_ADMIN_PWD'
        $plain | Should -Match 'Start-Transcript -LiteralPath \$env:UAG_TRANSCRIPT -Force'
        $env:UAG_ROOT_PWD = 'Root1234!'
        try { (Get-UagChildCommand -UemKinds @() -Titled) | Should -Not -Match 'Root1234' } finally { Remove-Item Env:UAG_ROOT_PWD -ErrorAction SilentlyContinue }
        $titled | Should -Not -Match '(?i)password\s*=\s*[^*$]'
        (Get-UagChildCommand -UemKinds @()) | Should -Not -Match 'WindowTitle' -Because 'without a title the command names no window'
    }
}

Describe 'Child verdict -ExitUnknown (0.9.0)' {
    BeforeAll {
        $script:RunU = Join-Path ([IO.Path]::GetTempPath()) ("uag-run-" + [guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $script:RunU -Force
    }
    AfterAll { Remove-Item -LiteralPath $script:RunU -Recurse -Force -ErrorAction SilentlyContinue }
    It 'passes on the anchored line alone, whatever exit code is handed in, and names the unknown exit code on a failure' {
        $t = Join-Path $script:RunU 'u.txt'
        [IO.File]::WriteAllText($t, "noise`nUAG virtual appliance UAG1 deployed successfully`n")
        (Get-UagChildVerdict -ExitUnknown -ExitCode 1 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:RunU -SafeVm 'UAG1').Ok | Should -BeTrue
        (Get-UagChildVerdict -ExitUnknown -ExitCode 3 -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:RunU -SafeVm 'UAG1').Ok | Should -BeTrue -Because 'exit 3 is not judged either'
        [IO.File]::WriteAllText($t, "noise only`n")
        $v = Get-UagChildVerdict -ExitUnknown -TranscriptPath $t -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:RunU -SafeVm 'UAG1'
        $v.Ok | Should -BeFalse
        $v.Why | Should -Be 'no "UAG virtual appliance <name> deployed successfully" line in the transcript; exit code unknown (the window closed before the parent read it)'
        $missing = Join-Path $script:RunU 'absent.txt'
        $v2 = Get-UagChildVerdict -ExitUnknown -TranscriptPath $missing -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:RunU -SafeVm 'UAG1'
        $v2.Ok | Should -BeFalse
        $v2.Why | Should -Be "no transcript at $missing; exit code unknown (the window closed before the parent read it)"
        (Get-UagChildVerdict -ExitCode 0 -TranscriptPath $missing -VmName 'UAG1' -DeployDir $script:DeployDir -RunDir $script:RunU -SafeVm 'UAG1').Why | Should -Be "no transcript at $missing" -Because 'without the switch the detail is the 0.8.x one'
    }
}

Describe 'Child command -NoSslVerify and the parameter test of the package script (0.10.0)' {
    It 'adds -noSSLVerify only with the switch, behind the UEM parameters, and leaves the 0.9.0 text alone without it' {
        $plain = Get-UagChildCommand -UemKinds @('AirwatchTunnelGateway')
        $ssl = Get-UagChildCommand -UemKinds @('AirwatchTunnelGateway') -NoSslVerify
        $plain | Should -Not -Match 'noSSLVerify'
        $ssl | Should -Match '-awTunnelGatewayAPIServerPwd \$env:UAG_AWTG_PWD -noSSLVerify; \$c = \$LASTEXITCODE'
        $ssl.Replace(' -noSSLVerify', '') | Should -BeExactly $plain -Because 'the switch adds one parameter and changes nothing else'
        (Get-UagChildCommand -UemKinds @() -NoSslVerify) | Should -Match '-adminPwd \$env:UAG_ADMIN_PWD -noSSLVerify; \$c = \$LASTEXITCODE'
        ($ssl -split '-noSSLVerify').Count | Should -Be 2 -Because 'the parameter is passed once'
    }
    It 'reads the parameter block of a script by parsing it, never running it' {
        $tmp = Join-Path $script:DeployDir 'old-uagdeploy.ps1'
        $flag = Join-Path $script:DeployDir 'ran.flag'
        [IO.File]::WriteAllText($tmp, "param([string]`$iniFile, [string]`$rootPwd)`nSet-Content -Path '$flag' -Value 'ran'`nthrow 'must never run'`n")
        Test-UagScriptParameter -Path $tmp -Name 'noSSLVerify' | Should -BeFalse
        Test-UagScriptParameter -Path $tmp -Name 'rootPwd' | Should -BeTrue
        Test-UagScriptParameter -Path $tmp -Name '-ROOTPWD' | Should -BeTrue -Because 'the name is taken with or without its dash, in any letter case'
        @(Get-UagScriptParameterNames -Path $tmp) | Should -Be @('iniFile', 'rootPwd')
        Test-Path $flag | Should -BeFalse -Because 'the script is parsed, not run'
        Test-UagScriptParameter -Path (Join-Path $script:DeployDir 'absent.ps1') -Name 'a' | Should -BeFalse
        @(Get-UagScriptParameterNames -Path (Join-Path $script:DeployDir 'absent.ps1')).Count | Should -Be 0
        [IO.File]::WriteAllText($tmp, "Write-Host 'no parameter block'`n")
        @(Get-UagScriptParameterNames -Path $tmp).Count | Should -Be 0
    }
    It 'finds -noSSLVerify in the stock uagdeploy.ps1 26.09' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..' 'Reference' 'uagdeploy-2609' 'uagdeploy.ps1'))) {
        $stock = Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.ps1'
        Test-UagScriptParameter -Path $stock -Name 'noSSLVerify' | Should -BeTrue
        Test-UagScriptParameter -Path $stock -Name 'noSuchThing' | Should -BeFalse
        @(Get-UagScriptParameterNames -Path $stock) | Should -Contain 'awSEGAPIServerPwd'
    }
    It 'the stand-in package declares the stock switch and says whether it arrived' {
        $pkg = Join-Path $script:DeployDir 'fakepkg-ssl'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
        Test-UagScriptParameter -Path (Join-Path $pkg 'uagdeploy.ps1') -Name 'noSSLVerify' | Should -BeTrue
        $ini = Join-Path $script:DeployDir 'fake-ssl.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=UAGSSLX`ntarget=vi://u@vc.example.test/DC/host/C`n")
        Push-Location $pkg
        try {
            $with = @('' | & pwsh -NoLogo -NoProfile -File (Join-Path $pkg 'uagdeploy.ps1') -iniFile $ini -ceipEnabled false -noSSLVerify 2>&1 | ForEach-Object { "$_" })
            $without = @('' | & pwsh -NoLogo -NoProfile -File (Join-Path $pkg 'uagdeploy.ps1') -iniFile $ini -ceipEnabled false 2>&1 | ForEach-Object { "$_" })
        } finally {
            Pop-Location
            Remove-Item -LiteralPath (Join-Path (Get-UagOmnissaDir) 'UAGSSLX.cfg') -Force -ErrorAction SilentlyContinue
        }
        ($with -join "`n") | Should -Match 'FAKE uagdeploy: noSSLVerify=True'
        ($without -join "`n") | Should -Match 'FAKE uagdeploy: noSSLVerify=False'
        ($with -join "`n") | Should -Match 'UAG virtual appliance UAGSSLX deployed successfully'
    }
}

Describe 'Dry-run lint: Workspace ONE Intelligence credentials (0.10.0)' {
    BeforeAll {
        [IO.File]::WriteAllText((Join-Path $script:DeployDir 'creds.json'), '{}')
        $script:IntelBase = @('[General]', 'name=UAG1', 'source=euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova', 'target=vi://u@vc.example.test/DC/host/C', 'ds=ds1', 'deploymentOption=onenic', 'netInternet=VM Network')
        function Get-IntelPlan([string[]]$More) { return (Test-UagIniPlan -Ini (ConvertFrom-UagIniLines -Lines ($script:IntelBase + $More)) -Label 'x.ini' -DeployDir $script:DeployDir -PackageRelease '26.09' -Path 'x.ini') }
    }
    It 'passes an INI without Intelligence, and one whose settings name is served by a file which exists' {
        @((Get-IntelPlan @()).Errors).Count | Should -Be 0
        @((Get-IntelPlan @('[WorkspaceOneIntelligenceDataSettings]', 'name=Intel', '[WorkspaceOneIntelligenceSettings1]', 'name=Intel', 'encodedCredentialsFile=creds.json')).Errors).Count | Should -Be 0
    }
    It 'names both parameters for a pointer to a missing file: one error, the error of 0.9.0 with the two ways on' {
        $e = @((Get-IntelPlan @('[WorkspaceOneIntelligenceDataSettings]', 'name=Intel', '[WorkspaceOneIntelligenceSettings1]', 'name=Intel', 'encodedCredentialsFile=missing.json')).Errors)
        $e.Count | Should -Be 1
        $e[0] | Should -Match "^\[WorkspaceOneIntelligenceSettings1\] encodedCredentialsFile=missing\.json not found .*Name the file with -IntelligenceCredentials @\{ 'Intel' = '<file>' \}, or pass -NoIntelligence to leave Workspace ONE Intelligence off$"
    }
    It 'refuses a settings name no settings section serves with a credentials pointer: one error naming the dependent sections and both parameters' {
        $e = @((Get-IntelPlan @('[WorkspaceOneIntelligenceDataSettings]', 'name=Intel', '[EICEndpointComplianceCheckSettings]', 'workspaceOneIntelligenceSettingsName=Intel')).Errors)
        $e.Count | Should -Be 1
        $e[0] | Should -Match "^\[WorkspaceOneIntelligenceDataSettings\], \[EICEndpointComplianceCheckSettings\] names the Workspace ONE Intelligence settings 'Intel', but no \[WorkspaceOneIntelligenceSettingsN\] section holds this name with an encodedCredentialsFile; the module exits the deployment on it\. Name the file with -IntelligenceCredentials @\{ 'Intel' = '<file>' \}, or pass -NoIntelligence"
        $e2 = @((Get-IntelPlan @('[WorkspaceOneIntelligenceDataSettings]', 'name=Intel', '[WorkspaceOneIntelligenceSettings1]', 'name=Intel')).Errors)
        $e2.Count | Should -Be 1 -Because 'a settings section without a pointer serves no name (the module takes a section only with both keys)'
    }
}

Describe 'Test-UagIniCredentialKey: the keys whose value is a credential (0.10.0: the prepared INI holds no secret)' {
    It 'takes a key ending in password, secret, passphrase or pwd, and no policy key' {
        foreach ($k in 'clientSecret', 'apiServerPassword', 'PFXPASSPHRASE', 'awPwd') { Test-UagIniCredentialKey -Key $k | Should -BeTrue -Because $k }
        foreach ($k in 'passwordPolicyMinLen', 'rootPasswordExpirationDays', 'sshPasswordAccessEnabled', 'target', 'name') { Test-UagIniCredentialKey -Key $k | Should -BeFalse -Because $k }
    }
    It 'is the rule behind the lint warning, which never shows the value' {
        $p = Join-Path $script:DeployDir 'cred-key.ini'
        [IO.File]::WriteAllText($p, "[General]`nname=UAG1`n[OpswatEndpointComplianceCheckSettings]`nclientSecret=Sup3rSecretValue`n")
        $lint = Get-UagIniLint -Path $p
        ($lint.Warnings -join "`n") | Should -Match 'clientSecret holds a credential-like value \(hidden\)'
        (($lint.Warnings + $lint.Errors) -join "`n") | Should -Not -Match 'Sup3rSecretValue'
    }
}
