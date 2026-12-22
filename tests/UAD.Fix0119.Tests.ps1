# UAG-Automated-Deploy.ps1 0.11.9: the names of vault secrets are hidden by
# default (a placeholder at each print site, -ShowSecretNames to print them,
# the manifest keeping them), and the rows chosen at the rows question of the
# guided walk are the selection, as -Pick takes them. Nothing here reaches a
# network, an appliance, a vCenter or OVF Tool: the vault is a stub, the
# children are the stand-in package of tests/fixtures/fakepkg, the web cmdlets
# are stubs, and every password and secret name is made up for the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0119-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    # The files of a folder (recursively) holding a text, by their path under the folder.
    function Get-Hits([string]$Dir, [string]$Text) {
        if (-not (Test-Path -LiteralPath $Dir)) { return @() }
        return @(Get-ChildItem -LiteralPath $Dir -Recurse -File | Where-Object { Select-String -LiteralPath $_.FullName -Pattern $Text -SimpleMatch -Quiet } |
                 ForEach-Object { [IO.Path]::GetRelativePath($Dir, $_.FullName) })
    }
    $script:NoNet = "function global:Invoke-RestMethod { throw 'no network in a test' }`nfunction global:Invoke-WebRequest { throw [System.Net.Http.HttpRequestException]::new('TEST: connection refused') }`n"
}

AfterAll {
    $script:UagShowSecretNames = $false
    if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'the helpers of the placeholder' {
    AfterEach { $script:UagShowSecretNames = $false; $script:UagVaultReadNames.Clear() }
    It 'Format-UagSecretName: the placeholder by default, the name in quotes with -ShowSecretNames once the vault read it' {
        $script:UagShowSecretNames = $false
        Format-UagSecretName -Name 'zz-vault-name-7' | Should -BeExactly '(name hidden)'
        Format-UagSecretName -Name '' | Should -BeExactly '(name hidden)'
        $script:UagShowSecretNames = $true
        Format-UagSecretName -Name 'zz-vault-name-7' | Should -BeExactly '(name hidden)' -Because 'the vault has not read it'
        [void]$script:UagVaultReadNames.Add('zz-vault-name-7')
        Format-UagSecretName -Name 'zz-vault-name-7' | Should -BeExactly "'zz-vault-name-7'"
    }
    It 'Format-UagSecretNameTable: the user names visible, each secret name a placeholder' {
        Format-UagSecretNameTable -Table @{ monitor = 'zz-mon-1'; alice = 'zz-alice-2' } | Should -BeExactly 'alice -> (name hidden); monitor -> (name hidden)'
        Format-UagSecretNameTable -Table ([pscustomobject]@{ alice = 'zz-alice-2' }) | Should -BeExactly 'alice -> (name hidden)'
        $script:UagShowSecretNames = $true; [void]$script:UagVaultReadNames.Add('zz-alice-2')
        Format-UagSecretNameTable -Table @{ alice = 'zz-alice-2' } | Should -BeExactly "alice -> 'zz-alice-2'"
    }
    It 'Hide-UagSecretNameText: a literal replace without regard to letter case, quotes with it, the longest name first, no pattern' {
        Hide-UagSecretNameText -Text 'The secret ZZ-Vault-Name-7 was not found.' -Names @('zz-vault-name-7') | Should -BeExactly 'The secret (name hidden) was not found.'
        Hide-UagSecretNameText -Text "Secret 'zz-a' and `"zz-a`"" -Names @('zz-a') | Should -BeExactly 'Secret (name hidden) and (name hidden)'
        Hide-UagSecretNameText -Text 'x zz-a-long y zz-a' -Names @('zz-a', 'zz-a-long') | Should -BeExactly 'x (name hidden) y (name hidden)'
        # A name full of the characters of a pattern is replaced as written, and nothing else.
        Hide-UagSecretNameText -Text 'The secret a.b*(c) was not found; abbbc stays.' -Names @('a.b*(c)') | Should -BeExactly 'The secret (name hidden) was not found; abbbc stays.'
        Hide-UagSecretNameText -Text '' -Names @('x') | Should -Be ''
        Hide-UagSecretNameText -Text 'no name here' -Names @() | Should -BeExactly 'no name here'
        $script:UagShowSecretNames = $true
        Hide-UagSecretNameText -Text 'The secret zz-vault-name-7 was not found.' -Names @('zz-vault-name-7') | Should -BeExactly 'The secret (name hidden) was not found.' -Because 'a name the vault did not read stays hidden with the switch'
        [void]$script:UagVaultReadNames.Add('zz-vault-name-7')
        Hide-UagSecretNameText -Text 'The secret zz-vault-name-7 was not found.' -Names @('zz-vault-name-7') | Should -BeExactly 'The secret zz-vault-name-7 was not found.'
    }
}

Describe 'the readers of the vault' {
    BeforeAll {
        function Test-UagSecretManagement { return $true }
        function Get-Secret {
            param([string]$Name, $ErrorAction)
            if ($Name -eq 'zz-cred-name-3') { return [pscredential]::new('admin', (ConvertTo-SecureString 'Fix0119-Cred-Pw!' -AsPlainText -Force)) }
            if ($Name -eq 'zz-note-name-4') { return 'a note' }
            throw "The secret $Name was not found."
        }
    }
    AfterEach { $script:UagShowSecretNames = $false; $script:UagVaultNameOrigin = @{}; $script:UagVaultReadNames.Clear() }
    It 'a name the vault does not hold: the text of the vault with the placeholder, the name never registered with the mask' {
        $before = @($script:SecretValues)
        { Get-UagCredential -SecretName 'zz-vault-name-7' -Message 'm' } | Should -Throw '-SecretName: The secret (name hidden) was not found.'
        { Resolve-UagSecret -SecretName 'zz-root-name-9' -Label 'root' } | Should -Throw '-RootSecretName: The secret (name hidden) was not found.'
        { Resolve-UagAdminUserSecret -User 'alice' -SecretName 'zz-alice-name-6' -Vms 'UAG1' } | Should -Throw "-AdminUserSecretName (user 'alice'): The secret (name hidden) was not found."
        { Get-UagCredential -SecretName 'zz-note-name-4' -Message 'm' } | Should -Throw '-SecretName: Secret (name hidden) is not a PSCredential (user name plus password).'
        { Resolve-UagSecret -SecretName 'zz-note-name-4' -Label 'root' } | Should -Throw '-RootSecretName: Secret (name hidden) is neither a SecureString nor a PSCredential.'
        foreach ($n in 'zz-vault-name-7', 'zz-root-name-9', 'zz-alice-name-6', 'zz-note-name-4') { $script:SecretValues | Should -Not -Contain $n }
        @($script:SecretValues).Count | Should -Be $before.Count
        (Get-UagCredential -SecretName 'zz-cred-name-3' -Message 'm').UserName | Should -Be 'admin'
    }
    It 'with -ShowSecretNames a text names a secret the vault read, and never one it could not read' {
        $script:UagShowSecretNames = $true
        { Get-UagCredential -SecretName 'zz-vault-name-7' -Message 'm' } | Should -Throw '-SecretName: The secret (name hidden) was not found.'
        { Resolve-UagSecret -SecretName 'zz-note-name-4' -Label 'root' } | Should -Throw "-RootSecretName: Secret 'zz-note-name-4' is neither a SecureString nor a PSCredential."
    }
    It 'a name read by need (the manifest, the settings file): the note and the error name the parameter and the origin, never the name' {
        function Test-UagGuide { return $false }
        { Get-UagCredential -SecretName 'zz-vault-name-7' -FromManifest } | Should -Throw "the secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (The secret (name hidden) was not found), and nobody can be asked*"
        $script:UagVaultNameOrigin = @{ RootSecretName = 'the settings file /x/s.json' }
        { Resolve-UagSecret -SecretName 'zz-root-name-9' -Label 'root' -FromManifest } | Should -Throw "the root secret (name hidden) named in the settings file /x/s.json (-RootSecretName) cannot be read on this computer (The secret (name hidden) was not found)*"
        { Resolve-UagAdminUserSecret -User 'alice' -SecretName 'zz-alice-name-6' -Vms 'UAG1' -FromManifest } | Should -Throw "the secret (name hidden) of the Admin UI user 'alice' named in the manifest of the run being resumed (-AdminUserSecretName)*"
        function Test-UagGuide { return $true }
        function Test-UiInteractive { return $true }
        function Read-UiCredential { param($Message, $UserName) return [pscredential]::new('admin', (ConvertTo-SecureString 'Asked-Pw-0119!' -AsPlainText -Force)) }
        $lines = Out-Lines { $script:Got = Get-UagCredential -SecretName 'zz-vault-name-7' -FromManifest -Message 'm' }
        (Flat $lines) | Should -Match ([regex]::Escape('[note] the secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (The secret (name hidden) was not found); the credential is asked for instead.'))
        (Flat $lines) | Should -Not -Match 'zz-vault-name-7'
    }
    It 'the late sign-in of a resume: the note and the text of the row hide the name' {
        function Test-UiInteractive { return $false }
        $script:UagNewAdminCredential = $null; $script:UagNewAdminDeclined = $false; $script:UagNoGuide = $true
        $script:UagNewAdminSecretName = 'zz-admin-name-8'; $script:UagNewAdminSecretFailed = ''
        try {
            $lines = Out-Lines { $script:Got = Get-UagNewAdminCredential -Target 'uag2-adm.example.test' }
            $script:Got | Should -BeNullOrEmpty
            (Flat $lines) | Should -Match ([regex]::Escape('[note] the admin password of the new appliances could not be read from the vault secret (name hidden) of the run: -AdminSecretName: The secret (name hidden) was not found.'))
            (Get-UagNewAdminMissingText -Target 'uag2-adm.example.test') | Should -Match ([regex]::Escape('and the vault secret (name hidden) the run named (-AdminSecretName) cannot be read on this computer'))
            (Flat $lines) | Should -Not -Match 'zz-admin-name-8'
        } finally { $script:UagNewAdminSecretFailed = ''; $script:UagNewAdminSecretName = ''; $script:UagNoGuide = $false }
    }
}

Describe 'the records and the lines of a run' {
    AfterEach { $script:UagShowSecretNames = $false; $script:UagVaultReadNames.Clear() }
    It 'summary.txt: the names of the manifest through the placeholder, the user names of the table visible' {
        $p = [pscustomobject]@{ SecretName = 'zz-vault-name-7'; RootSecretName = 'zz-root-name-9'; AdminSecretName = ''; AdminUserSecretName = [pscustomobject]@{ alice = 'zz-alice-name-6' }; Mode = 'Deploy'; NoBell = $true }
        $l = @(Get-UagManifestParameterLines -Parameters $p)
        $l | Should -Contain 'SecretName = (name hidden)'
        $l | Should -Contain 'RootSecretName = (name hidden)'
        $l | Should -Contain 'AdminUserSecretName = alice -> (name hidden)'
        @($l | Where-Object { $_ -match '^AdminSecretName' }).Count | Should -Be 0 -Because 'an empty name is left out, as every empty value'
        ($l -join "`n") | Should -Not -Match 'zz-'
        $script:UagShowSecretNames = $true; [void]$script:UagVaultReadNames.Add('zz-vault-name-7')
        @(Get-UagManifestParameterLines -Parameters $p) | Should -Contain "SecretName = 'zz-vault-name-7'"
    }
    It 'the note of a resume: a name taken back reads the placeholder; the switch itself comes back in every mode' {
        $rec = [pscustomobject]@{ SecretName = 'zz-vault-name-7'; RootSecretName = 'zz-root-name-9'; AdminSecretName = 'zz-admin-name-8'; ShowSecretNames = $false }
        $r = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded $rec)
        @($r | ForEach-Object { $_.Shown }) | Should -Be @('-SecretName (name hidden)', '-RootSecretName (name hidden)', '-AdminSecretName (name hidden)')
        @($r | Where-Object { $_.Name -eq 'SecretName' }).Value | Should -Be 'zz-vault-name-7' -Because 'the name itself comes back for the readers'
        foreach ($m in 'Export', 'Verify', 'Import', 'Deploy', 'Cycle') {
            @(Get-UagResumeRestore -Mode $m -Recorded ([pscustomobject]@{ ShowSecretNames = $true }) | ForEach-Object { $_.Shown }) | Should -Be @('-ShowSecretNames') -Because $m
        }
        $script:UagShowSecretNames = $true
        @(Get-UagResumeRestore -Mode 'Export' -Recorded $rec | ForEach-Object { $_.Shown }) | Should -Be @('-SecretName (name hidden)') -Because 'the vault has not read the name yet'
        [void]$script:UagVaultReadNames.Add('zz-vault-name-7')
        @(Get-UagResumeRestore -Mode 'Export' -Recorded $rec | ForEach-Object { $_.Shown }) | Should -Be @("-SecretName 'zz-vault-name-7'") -Because 'a sentence quotes a name shown'
    }
    It 'the settings file: the placeholder in Defaults from, the switch no key of the file' {
        Format-UagSettingsValue -Value 'zz-file-name-5' -Key 'SecretName' | Should -BeExactly 'the vault secret (name hidden)'
        Format-UagSettingsValue -Value @{ alice = 'zz-alice-name-6' } -Key 'AdminUserSecretName' | Should -BeExactly 'the vault secrets of the users: alice -> (name hidden)'
        $script:UagSettingsKeys.Contains('ShowSecretNames') | Should -BeFalse
        $f = Join-Path $script:Work 'show.json'; [IO.File]::WriteAllText($f, '{ "ShowSecretNames": true }')
        { Read-UagSettingsFile -Path $f } | Should -Throw "*holds the key 'ShowSecretNames'*"
    }
    It 'the command line of a guided run leaves a vault name out with one note, and prints it with -ShowSecretNames' {
        $cl = Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export'; SecretName = 'zz-vault-name-7' })
        $cl.CommandLine | Should -Be './UAG-Automated-Deploy.ps1 -Mode Export'
        $cl.Note | Should -BeExactly 'Not in the line above, because the names of vault secrets are hidden (-ShowSecretNames prints a name once the vault has read its secret): -SecretName. Pass each again with its name.'
        @($cl.Omitted) | Should -Be @('-SecretName')
        $script:UagShowSecretNames = $true
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export'; SecretName = 'zz-vault-name-7'; ShowSecretNames = $true })).CommandLine | Should -Be './UAG-Automated-Deploy.ps1 -Mode Export -ShowSecretNames' -Because 'the vault has not read the name yet'
        [void]$script:UagVaultReadNames.Add('zz-vault-name-7')
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export'; SecretName = 'zz-vault-name-7'; ShowSecretNames = $true })).CommandLine | Should -Be './UAG-Automated-Deploy.ps1 -Mode Export -SecretName zz-vault-name-7 -ShowSecretNames'
    }
    It 'the help names the switch with a worked example, and the full walk is not stopped by it' {
        $run = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor' -WorkingDirectory $script:Work
        $lines = @($run.Lines)
        @($lines | Where-Object { $_.Length -gt 78 }) | Should -BeNullOrEmpty
        (Flat $lines) | Should -Match '-ShowSecretNames Every mode: print the names of the vault secrets'
        (Flat $lines) | Should -Match ([regex]::Escape('-SecretName uag-local-admin -ShowSecretNames'))
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape("`$_ -notin @('NoColor', 'Guide', 'NoGuide', 'ShowSecretNames')"))
        $m | Should -Match ([regex]::Escape('ShowSecretNames = [bool]$script:UagShowSecretNames'))
    }
}

Describe 'every print site of a vault name goes through the helper' {
    It 'no string built for output in the authored parts names a vault name outside Format-UagSecretName, Format-UagSecretNameTable or Hide-UagSecretNameText' {
        # The parameters and the variables holding the name of a vault secret. A user name of the
        # table (its Keys) is no secret name and may be printed.
        $names = @('SecretName', 'RootSecretName', 'AdminSecretName', 'AdminUserSecretName', 'ExtraAdminSecretName', 'UagNewAdminSecretName',
                   'UagNewAdminSecretFailed', 'vaultSecretName', 'failedSecretName', 'restoredAu')
        $helpers = @('Format-UagSecretName', 'Format-UagSecretNameTable', 'Hide-UagSecretNameText')
        $parts = Join-Path $script:RepoRoot 'src' 'parts'
        if (-not (Test-Path -LiteralPath $parts)) { Set-ItResult -Skipped -Because 'the part files are not shipped in the package'; return }
        $bad = [System.Collections.Generic.List[string]]::new()
        $sites = 0
        foreach ($f in Get-ChildItem -LiteralPath $parts -Filter '*.ps1' | Where-Object { $_.Name -ne 'uad-e1-lifted.ps1' }) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
            # Expandable strings, and the operands of a + or a -f, are the strings built for output.
            $holders = @($ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or
                ($n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -in @('Plus', 'Format')) }, $true))
            foreach ($h in $holders) {
                $vars = @($h.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and (($n.VariablePath.UserPath -replace '^script:', '') -in $names) }, $true))
                foreach ($v in $vars) {
                    $sites++
                    $ok = $false
                    $p = $v.Parent
                    # $table.Keys names the users.
                    if ($p -is [System.Management.Automation.Language.MemberExpressionAst] -and [string]$p.Member -eq 'Keys') { $ok = $true }
                    while (-not $ok -and $null -ne $p -and $p -ne $h.Parent) {
                        if ($p -is [System.Management.Automation.Language.CommandAst] -and $p.GetCommandName() -in $helpers) { $ok = $true; break }
                        $p = $p.Parent
                    }
                    if (-not $ok) { $bad.Add("$($f.Name):$($v.Extent.StartLineNumber): $($v.Extent.Text)") }
                }
            }
        }
        $sites | Should -BeGreaterThan 10 -Because 'the walk finds the print sites it judges'
        @($bad | Sort-Object -Unique) | Should -BeNullOrEmpty
    }
    It 'no name of a vault secret is registered with the mask of the secret values any more' {
        $parts = Join-Path $script:RepoRoot 'src' 'parts'
        if (-not (Test-Path -LiteralPath $parts)) { Set-ItResult -Skipped -Because 'the part files are not shipped in the package'; return }
        $text = (@(Get-ChildItem -LiteralPath $parts -Filter '*.ps1' | Where-Object { $_.Name -ne 'uad-e1-lifted.ps1' } | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n")
        $text | Should -Not -Match 'Register-Secret \$SecretName'
        $text | Should -Not -Match ([regex]::Escape('if (@($adminUserRead.Values | Where-Object { [string]$_ -ceq $v }).Count -eq 0) { Register-Secret $v }'))
        $text | Should -Not -Match 'if \(\$origin\.File -and -not \$read\)'
    }
}

Describe 'end to end, the names in no file of the run folder but the manifest' {
    BeforeAll {
        # The stub prelude of the end-to-end tests (its appliance answers JWT at the INI's address),
        # the stand-in package, and a vault noting each read by the name of the secret.
        $e2e = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'UAD.EndToEnd.Tests.ps1'))
        $open = "`$script:Prelude = @'"
        $a = $e2e.IndexOf($open); $b = $e2e.IndexOf("`n'@", $a)
        $pre = $e2e.Substring($a + $open.Length + 1, $b - $a - $open.Length - 1)
        $agg1 = Get-FixtureText 'json/settings-uag3-full.json'
        $live = @{ uag1 = $agg1; sys1 = (Get-FixtureText 'xml/system-uag3.json'); sp1 = (Get-FixtureText 'xml/sp-metadata-list.json'); stats1 = (Get-FixtureText 'xml/stats-running-four.xml')
                   chain1 = [IO.File]::ReadAllText((Get-FixturePath 'pem/test-chain.pem')); stats4 = (Get-FixtureText 'xml/stats-running-four.xml'); radius = (Get-FixtureText 'json/authmethod-radius.json') }
        $liveText = ($live.Keys | ForEach-Object { "$_ = @'`n$($live[$_])`n'@" }) -join '; '
        $script:E = Join-Path $script:Work 'e2e'; $null = New-Item -ItemType Directory -Path $script:E -Force
        $script:EReads = Join-Path $script:Work 'vault-reads.txt'
        $vault = "function global:Get-Secret { param([string]`$Name, `$ErrorAction) [IO.File]::AppendAllText('$($script:EReads)', `"`$Name``n`"); " +
                 "if (`$Name -eq 'zz-admin-name-8') { return `$global:Cred }; if (`$Name -eq 'zz-root-name-9') { return (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) }; " +
                 "if (`$Name -eq 'zz-alice-name-6') { return (ConvertTo-SecureString 'Al1ce!Passw0rd' -AsPlainText -Force) }; throw `"The secret `$Name was not found.`" }`n"
        $script:EPreBase = $pre.Replace("`$global:Live = @{}", "`$global:Live = @{ $liveText }")
        $script:EVault = '$vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))' + "`n" + $vault
        # One stand-in package per run: the stub vCenter keeps the VMs a run deployed next to it.
        function New-ERun([string]$Tag) {
            $pkg = Join-Path $script:E "pkg-$Tag"
            Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $pkg -Recurse
            [IO.File]::WriteAllText((Join-Path $pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
            $prelude = $script:EPreBase + "`n`$global:FakePkg = '$pkg'`n" + $script:EVault
            $args0 = $script:EArgs.Replace('@@PKG@@', $pkg)
            return [pscustomobject]@{ Prelude = $prelude; Args = $args0; Out = (Join-Path $script:E "out-$Tag") }
        }
        $ini = "[General]`nname=UAG3DEPLOY`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=192.0.2.30`nnetmask0=255.255.255.0`nip1=198.51.100.30`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n`n[AdminUser]`nname=alice`n"
        $null = New-Item -ItemType Directory -Path (Join-Path $script:E 'ini') -Force
        [IO.File]::WriteAllText((Join-Path $script:E 'ini/newD.ini'), $ini)
        [IO.File]::WriteAllText((Join-Path $script:E 'deploy.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newD.ini,Y`n")
        $script:EArgs = "-Mode Deploy -Workbook '$($script:E)/deploy.csv' -IniFolder '$($script:E)/ini' -UagDeployScript '@@PKG@@/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1 -VCenterCredential `$vc -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -NoGuide" +
                        " -RootSecretName zz-root-name-9 -AdminSecretName zz-admin-name-8 -AdminUserSecretName @{ alice = 'zz-alice-name-6' }"
        $script:ENames = @('zz-root-name-9', 'zz-admin-name-8', 'zz-alice-name-6')
        function Get-OnlyRun([string]$Root) { return @(Get-ChildItem -LiteralPath (Join-Path $Root 'runs') -Directory)[0].FullName }
    }
    It 'a Deploy with three vault names: the run reads them, and only manifest.json names them; its resume shows the placeholder too' -Skip:$IsWindows {
        $x = New-ERun 'one'; $out = $x.Out
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $x.Prelude -Arguments "$($x.Args) -OutputRoot '$out' -AuditLog '$out/audit.log'" -WorkingDirectory $script:E
        $r.ExitCode | Should -Be 0 -Because $r.Output
        @(Get-Content -LiteralPath $script:EReads) | Should -Contain 'zz-alice-name-6'
        $run = Get-OnlyRun $out
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.RootSecretName | Should -Be 'zz-root-name-9'; $m.parameters.AdminSecretName | Should -Be 'zz-admin-name-8'
        $m.parameters.AdminUserSecretName.alice | Should -Be 'zz-alice-name-6'
        $m.parameters.ShowSecretNames | Should -BeFalse
        foreach ($n in $script:ENames) {
            @(Get-Hits $out $n) | Should -Be @("runs$([IO.Path]::DirectorySeparatorChar)$(Split-Path -Leaf $run)$([IO.Path]::DirectorySeparatorChar)manifest.json") -Because "$n is kept by the manifest alone"
            $r.Output | Should -Not -Match ([regex]::Escape($n))
        }
        (Get-Content (Join-Path $run 'summary.txt') -Raw) | Should -Match 'RootSecretName = \(name hidden\)'
        (Get-Content (Join-Path $run 'summary.txt') -Raw) | Should -Match 'AdminUserSecretName = alice -> \(name hidden\)'
        # The resume: the names come back from the restricted run folder and read the placeholder.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $x.Prelude -Arguments "-Resume '$run' -Apply -Force -NoGuide" -WorkingDirectory $script:E
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-RootSecretName \(name hidden\), -AdminSecretName \(name hidden\)'
        (Flat $r2.Lines) | Should -Match ([regex]::Escape('-AdminUserSecretName (the secrets of alice)'))
        foreach ($n in $script:ENames) {
            @(Get-Hits $out $n).Count | Should -Be 1 -Because "$n, after the resume too"
            $r2.Output | Should -Not -Match ([regex]::Escape($n))
        }
    }
    It 'the same with -ShowSecretNames: the names stand in the lines and the records, and the resume shows them as its run did; no value is printed' -Skip:$IsWindows {
        $x = New-ERun 'two'; $out = $x.Out
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $x.Prelude -Arguments "$($x.Args) -OutputRoot '$out' -ShowSecretNames" -WorkingDirectory $script:E
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $run = Get-OnlyRun $out
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.ShowSecretNames | Should -BeTrue
        $sum = Get-Content (Join-Path $run 'summary.txt') -Raw
        $sum | Should -Match "RootSecretName = 'zz-root-name-9'"
        $sum | Should -Match "AdminUserSecretName = alice -> 'zz-alice-name-6'"
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $x.Prelude -Arguments "-Resume '$run' -Apply -Force -NoGuide" -WorkingDirectory $script:E
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        # The resume has no child left and reads no secret, so its note keeps the placeholder.
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-RootSecretName \(name hidden\), -AdminSecretName \(name hidden\).*-ShowSecretNames'
        foreach ($v in 'Root1234!', 'Sup3rSecretPw!', 'Al1ce!Passw0rd', 'VcPw1234!') {
            (@($r.Output, $r2.Output) -join "`n") | Should -Not -Match ([regex]::Escape($v))
            @(Get-Hits $out $v) | Should -Be @() -Because "the value $v"
        }
    }
    It 'a name equal to a common word which the vault does not hold: the error reads the placeholder, and no other text is blanked' -Skip:$IsWindows {
        $x = New-ERun 'three'; $out = $x.Out
        $args3 = $x.Args.Replace('-RootSecretName zz-root-name-9', '-RootSecretName admin')
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $x.Prelude -Arguments "$args3 -OutputRoot '$out' -ErrorLog '$out/errors-own.log'" -WorkingDirectory $script:E
        $r.ExitCode | Should -Be 1 -Because $r.Output
        $f = Flat $r.Lines
        $f | Should -Match ([regex]::Escape('ERROR: -RootSecretName: The secret (name hidden) was not found.'))
        $f | Should -Match ([regex]::Escape("(user 'administrator@vsphere.local')")) -Because 'the word admin is no secret: a name is never registered with the mask (0.11.8 had blanked it here)'
        $f | Should -Not -Match '\*{8}istrator'
        # The root and admin secrets are read before the run folder exists: the error log of -ErrorLog records it.
        @(Get-Hits $out 'The secret (name hidden) was not found') | Should -Contain 'errors-own.log' -Because 'the error log records the error with the placeholder'
        @(Get-Hits $out 'The secret admin was not found') | Should -Be @()
    }
    It 'an Export with a vault name of the settings file: Defaults from shows the placeholder, and the name is in the manifest alone' -Skip:$IsWindows {
        $d = Join-Path $script:Work 'exp'; $null = New-Item -ItemType Directory -Path $d -Force
        [IO.File]::WriteAllText((Join-Path $d 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $set = Join-Path $d 's.json'; [IO.File]::WriteAllText($set, '{ "SecretName": "zz-file-name-5" }')
        $vault = "function global:Get-Secret { param([string]`$Name, `$ErrorAction) if (`$Name -eq 'zz-file-name-5') { return [pscredential]::new('admin', (ConvertTo-SecureString 'Fix0119-Exp-Pw!' -AsPlainText -Force)) }; throw `"The secret `$Name was not found.`" }`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude ($script:NoNet + $vault) -Arguments "-Mode Export -Workbook '$d/wb.csv' -OutputRoot '$d/out' -SettingsFile '$set' -ThrottleLimit 1 -NoGuide -AuditLog '$d/audit.log'" -WorkingDirectory $d
        $r.ExitCode | Should -Be 1 -Because 'the appliance does not answer'
        (Flat $r.Lines) | Should -Match ([regex]::Escape('SecretName = the vault secret (name hidden)'))
        $run = Get-OnlyRun (Join-Path $d 'out')
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'zz-file-name-5'
        @(Get-Hits (Join-Path $d 'out') 'zz-file-name-5') | Should -Be @("runs$([IO.Path]::DirectorySeparatorChar)$(Split-Path -Leaf $run)$([IO.Path]::DirectorySeparatorChar)manifest.json")
        @(Get-Hits $d 'zz-file-name-5') | Should -Be @('s.json', "out$([IO.Path]::DirectorySeparatorChar)runs$([IO.Path]::DirectorySeparatorChar)$(Split-Path -Leaf $run)$([IO.Path]::DirectorySeparatorChar)manifest.json") -Because 'the audit log names no secret either'
        $r.Output | Should -Not -Match 'zz-file-name-5'
        $r.Output | Should -Not -Match 'Fix0119-Exp-Pw'
    }
}

Describe 'the rows question of the guided walk selects exactly the rows chosen' {
    BeforeAll {
        # Two rows on one INI (uag1.ini): -Only uag1 matches the second by the name of its IniFile.
        $script:WalkCsv = Join-Path $script:Work 'walk.csv'
        [IO.File]::WriteAllText($script:WalkCsv, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,uag1,Prod,9443,uag1.ini,Y`nuag1n.example.test,uag1-new,Prod,9443,uag1.ini,Y`nuag2-adm.example.test,uag2,Prod,9443,uag2.ini,Y`n")
        function Invoke-Walk([string[]]$Answers) {
            $script:Q = [System.Collections.Generic.Queue[string]]::new(); foreach ($x in $Answers) { $script:Q.Enqueue($x) }
            function Read-UiInput { param([string]$Prompt) if ($script:Q.Count -gt 0) { return $script:Q.Dequeue() }; return '' }
            $given = @{ Mode = 'Export'; Workbook = $script:WalkCsv; OutputRoot = (Join-Path $script:Work 'out-walk') }
            $script:Lines = Out-Lines { $script:Walk = Invoke-UagGuidedWalk -Given $given }
            return $script:Walk
        }
    }
    It 'Get-UagGuidedRowsSelection: -Only when it selects the same rows, else -Pick with the reason' {
        $rows = @((Select-UagRows -Rows @(Import-UagWorkbook -Path $script:WalkCsv) -Quiet).Selected)
        $one = Get-UagGuidedRowsSelection -Rows $rows -Picked @($rows[0])
        $one.Exact | Should -BeFalse
        @($one.Names) | Should -Be @('uag1')
        @($one.Lines) | Should -Be @([int]$rows[0].Line)
        $one.Note | Should -BeExactly 'The line above has -Pick in place of -Only uag1: -Only matches a row by its Name, Fqdn, IniFile or the name of its IniFile, and would also select uag1-new (a row sharing the INI of a row chosen). This run takes exactly the rows chosen; a repeat with -Pick asks for them again.'
        $two = Get-UagGuidedRowsSelection -Rows $rows -Picked @($rows[2])
        $two.Exact | Should -BeTrue
        $two.Note | Should -Be ''
        (Get-UagGuidedRowsSelection -Rows $rows -Picked @($rows[0], $rows[1])).Exact | Should -BeTrue -Because 'both rows of the INI chosen: -Only selects the same'
    }
    It 'a number naming a row whose INI another row shares: the walk keeps the line of the row, and the command line writes -Pick with the note' {
        $w = Invoke-Walk @('no', '1')
        @($w.Answers['Only']) | Should -Be @('uag1')
        @($w.PickedLines) | Should -Be @(2)
        $w.Parameters.Contains('Only') | Should -BeFalse
        $w.Parameters['Pick'] | Should -BeTrue
        $w.PickNote | Should -Match 'would also select uag1-new'
        (Get-UagGuideCommandLine -Parameters $w.Parameters).CommandLine | Should -Match ' -Pick$'
    }
    It 'a name, or the pick list: the same; a row with an INI of its own keeps -Only' {
        $w = Invoke-Walk @('no', 'uag1')
        @($w.PickedLines) | Should -Be @(2)
        $w.Parameters['Pick'] | Should -BeTrue
        $script:UagPickHook = { param($Rows) @($Rows | Where-Object { $_.Name -eq 'uag1' }) }
        try {
            $w = Invoke-Walk @('no', 'pick')
            @($w.PickedLines) | Should -Be @(2)
            $w.Parameters['Pick'] | Should -BeTrue
        } finally { $script:UagPickHook = $null }
        $w = Invoke-Walk @('no', '3')
        @($w.PickedLines) | Should -Be @(4)
        @($w.Parameters['Only']) | Should -Be @('uag2')
        $w.Parameters.Contains('Pick') | Should -BeFalse
        $w.PickNote | Should -Be ''
        $w = Invoke-Walk @('no', '')
        @($w.PickedLines).Count | Should -Be 0 -Because 'Enter is every enabled row'
        $w.Parameters.Contains('Only') | Should -BeFalse
    }
    It 'end to end on a console: the row chosen alone runs, its run records OnlyPicked, and the command line carries -Pick with the note' -Skip:$IsWindows {
        $d = Join-Path $script:Work 'walk-e2e'; $null = New-Item -ItemType Directory -Path $d -Force
        Copy-Item -LiteralPath $script:WalkCsv -Destination (Join-Path $d 'walk.csv')
        $pre = $script:NoNet + '$cred = [pscredential]::new("admin", (ConvertTo-SecureString "Fix0119-Walk-Pw!" -AsPlainText -Force))' + "`n"
        $r = Invoke-ScriptOnConsole -Prelude $pre -Arguments "-Guide -Mode Export -Workbook '$d/walk.csv' -OutputRoot '$d/out' -Credential `$cred -ThrottleLimit 1" -Answers @('no', '1') -WorkingDirectory $d
        $r.Flat | Should -Match 'Export, 1 appliance\(s\)' -Because $r.Output
        $r.Flat | Should -Match ([regex]::Escape('would also select uag1-new'))
        $r.Flat | Should -Match ' -Pick '
        $run = @(Get-ChildItem -LiteralPath (Join-Path $d 'out/runs') -Directory)[0].FullName
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        @($m.parameters.Only) | Should -Be @('uag1')
        $m.parameters.OnlyPicked | Should -BeTrue
        @($m.appliances | ForEach-Object { $_.name }) | Should -Be @('uag1')
        $r.Output | Should -Not -Match 'Fix0119-Walk-Pw'
    }
}

Describe 'Further cases of 0.11.9' {
    AfterEach { $script:UagShowSecretNames = $false; $script:UagVaultReadNames.Clear(); $script:UagVaultNameOrigin = @{} }

    It 'a manifest of a run folder others can reach turns -ShowSecretNames on no more; one note, with no name in it' -Skip:$IsWindows {
        $w = Join-Path $script:Work 'f1'; $null = New-Item -ItemType Directory -Path $w -Force
        [IO.File]::WriteAllText((Join-Path $w 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $pre = $script:NoNet + "function global:Get-Secret { param([string]`$Name, `$ErrorAction) if (`$Name -eq 'zz-cred-ok-1') { return [pscredential]::new('admin', (ConvertTo-SecureString 'F1-Pw-Value!' -AsPlainText -Force)) }; throw `"The secret `$Name was not found.`" }`nfunction global:Get-SecretVault { 'v' }`n"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Mode Export -Workbook '$w/wb.csv' -OutputRoot '$w/out' -SecretName zz-cred-ok-1 -ThrottleLimit 1 -NoGuide -NoSettingsFile" -WorkingDirectory $w
        $run = @(Get-ChildItem -LiteralPath "$w/out/runs" -Directory)[0].FullName
        # A manifest planted to turn the names on, in a folder the group and others may write.
        $mf = Join-Path $run 'manifest.json'
        $j = Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json
        $j.parameters | Add-Member -NotePropertyName ShowSecretNames -NotePropertyValue $true -Force
        [IO.File]::WriteAllText($mf, ($j | ConvertTo-Json -Depth 20))
        & chmod 777 $run
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $pre -Arguments "-Resume '$run' -Workbook '$w/wb.csv' -SecretName zz-typed-pw-42 -NoGuide -NoSettingsFile" -WorkingDirectory $w
        $f = Flat $r2.Lines
        $f | Should -Match ([regex]::Escape('[note] ' + (Get-UagShowNamesNotTakenText)).Replace('\ ', '\s+'))
        $f | Should -Not -Match '\[resume\] from the run, not given again: [^\[]*-ShowSecretNames'
        $f | Should -Match ([regex]::Escape('-SecretName: The secret (name hidden) was not found.'))
        $r2.Output | Should -Not -Match 'zz-typed-pw-42'
        $r2.Output | Should -Not -Match 'zz-cred-ok-1'
        @(Get-Hits $run 'zz-typed-pw-42') | Should -Be @()
        (Get-UagShowNamesNotTakenText) | Should -Not -Match 'zz-'
    }

    It 'with -ShowSecretNames a name prints only once the vault has read it; a password typed as a name stays hidden, in the vault text too' {
        function Test-UagSecretManagement { return $true }
        function Get-Secret { param([string]$Name, $ErrorAction)
            if ($Name -eq 'zz-real-name-2') { return (ConvertTo-SecureString 'F2-Pw-Value!' -AsPlainText -Force) }
            throw "The secret $Name was not found. Unable to get secret $Name from vault V." }
        $script:UagShowSecretNames = $true
        $typed = 'Typed-As-Name-Pw0119!'
        $e = $null; try { $null = Resolve-UagSecret -SecretName $typed -Label 'root' } catch { $e = $_.Exception.Message }
        $e | Should -BeExactly '-RootSecretName: The secret (name hidden) was not found. Unable to get secret (name hidden) from vault V.'
        Format-UagSecretName -Name $typed | Should -BeExactly '(name hidden)'
        $script:UagVaultReadNames.Contains($typed) | Should -BeFalse
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Deploy'; RootSecretName = $typed; ShowSecretNames = $true })).CommandLine | Should -Not -Match ([regex]::Escape($typed))
        $null = Resolve-UagSecret -SecretName 'zz-real-name-2' -Label 'root'
        $script:UagVaultReadNames.Contains('zz-real-name-2') | Should -BeTrue
        Format-UagSecretName -Name 'zz-real-name-2' | Should -BeExactly "'zz-real-name-2'"
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Deploy'; RootSecretName = 'zz-real-name-2' })).CommandLine | Should -Match ([regex]::Escape('-RootSecretName zz-real-name-2'))
        $script:UagShowSecretNames = $false
        Format-UagSecretName -Name 'zz-real-name-2' | Should -BeExactly '(name hidden)' -Because 'without the switch every name is hidden'
    }

    It 'an error of a hidden name says which secret failed, by its parameter and for an Admin UI user by the user' {
        function Test-UagSecretManagement { return $true }
        function Get-Secret { param([string]$Name, $ErrorAction) throw "The secret $Name was not found." }
        { Get-UagCredential -SecretName 'zz-f3-a' -Message 'm' } | Should -Throw '-SecretName: The secret (name hidden) was not found.'
        { Resolve-UagSecret -SecretName 'zz-f3-b' -Label 'root' } | Should -Throw '-RootSecretName: The secret (name hidden) was not found.'
        { Resolve-UagSecret -SecretName 'zz-f3-c' -Label 'admin' -Existing } | Should -Throw '-AdminSecretName: The secret (name hidden) was not found.'
        { Resolve-UagAdminUserSecret -User 'alice' -SecretName 'zz-f3-d' -Vms 'UAG1' } | Should -Throw "-AdminUserSecretName (user 'alice'): The secret (name hidden) was not found."
        Add-UagVaultParameterLead -Text '-RootSecretName needs the module.' -Parameter 'RootSecretName' | Should -BeExactly '-RootSecretName needs the module.'
        function Test-UiInteractive { return $false }
        $script:UagNewAdminCredential = $null; $script:UagNewAdminDeclined = $false; $script:UagNoGuide = $true
        $script:UagNewAdminSecretName = 'zz-f3-e'; $script:UagNewAdminSecretFailed = ''
        try {
            $lines = Out-Lines { $null = Get-UagNewAdminCredential -Target 'uag2-adm.example.test' }
            (Flat $lines) | Should -Match ([regex]::Escape('of the run: -AdminSecretName: The secret (name hidden) was not found.'))
        } finally { $script:UagNewAdminSecretFailed = ''; $script:UagNewAdminSecretName = ''; $script:UagNoGuide = $false }
    }

    It 'a name equal to a common word leaves the rest of the vault text whole' {
        foreach ($n in 'secret', 'The', 'a', 'was', 'not found', 'name', 'hidden', '1') {
            Hide-UagSecretNameText -Text "The secret $n was not found." -Names @($n) | Should -BeExactly 'The secret (name hidden) was not found.' -Because "the name '$n'"
        }
        Hide-UagSecretNameText -Text "Unable to get secret zz-leak-42 from vault V. Secret 'ZZ-LEAK-42' not found" -Names @('zz-leak-42') |
            Should -BeExactly 'Unable to get secret (name hidden) from vault V. Secret (name hidden) not found'
        Hide-UagSecretNameText -Text 'A secret with name a exists; a vault and an area stay.' -Names @('a') | Should -BeExactly 'A secret with name (name hidden) exists; (name hidden) vault and an area stay.'
        Hide-UagSecretNameText -Text 'abc and xabcx stay, abc goes.' -Names @('abc') | Should -BeExactly '(name hidden) and xabcx stay, (name hidden) goes.'
        Hide-UagSecretNameText -Text 'The secret a.b*(c) was not found; abbbc stays.' -Names @('a.b*(c)') | Should -BeExactly 'The secret (name hidden) was not found; abbbc stays.'
    }

    It 'a name shown is quoted in every sentence and bare on a command line, and a line with -Pick has its own heading' {
        $script:UagShowSecretNames = $true; [void]$script:UagVaultReadNames.Add('zz-f5-name')
        @(Get-UagResumeRestore -Mode 'Export' -Recorded ([pscustomobject]@{ SecretName = 'zz-f5-name' }) | ForEach-Object { $_.Shown }) | Should -Be @("-SecretName 'zz-f5-name'")
        Format-UagSecretName -Name 'zz-f5-name' | Should -BeExactly "'zz-f5-name'"
        (Get-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Export'; SecretName = 'zz-f5-name' })).CommandLine | Should -Be './UAG-Automated-Deploy.ps1 -Mode Export -SecretName zz-f5-name'
        Get-UagGuideCommandHeading -Parameters ([ordered]@{ Mode = 'Deploy'; Pick = $true }) | Should -BeExactly 'To repeat this run (-Pick asks for the rows again):'
        Get-UagGuideCommandHeading -Parameters ([ordered]@{ Mode = 'Deploy'; Only = @('UAG1') }) | Should -BeExactly 'To repeat this run without questions:'
        $lines = Out-Lines { Write-UagGuideCommandLine -Parameters ([ordered]@{ Mode = 'Deploy'; Pick = $true }) }
        (Flat $lines) | Should -Match ([regex]::Escape('To repeat this run (-Pick asks for the rows again):'))
        (Flat $lines) | Should -Not -Match 'without questions'
    }

    It 'a value of another kind given to -AdminUserSecretName is refused by the script, never repeated' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
        $prm = @($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'AdminUserSecretName' })[0]
        $prm.StaticType | Should -Be ([object])
        $w = Join-Path $script:Work 'f6'; $null = New-Item -ItemType Directory -Path $w -Force
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -AdminUserSecretName 'Typed-F6-Pw0119!' -NoGuide -NoSettingsFile" -WorkingDirectory $w
        $r.ExitCode | Should -Not -Be 0
        (Flat $r.Lines) | Should -Match ([regex]::Escape("-AdminUserSecretName takes a table, @{ '<user>' = '<secret name>' }; the value given is not one (it is not shown). Nothing was done."))
        $r.Output | Should -Not -Match 'Typed-F6-Pw0119'
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1') -Raw) | Should -Match ([regex]::Escape("Write-UiParam '-AdminUserSecretName <hashtable>'"))
    }

    It 'the warnings of the vault pass the placeholder, its verbose lines are off, and Get-Secret is called in one place' {
        function Get-Secret { [CmdletBinding()] param([string]$Name)
            Write-Warning "Vault V: secret $Name is stale."; Write-Verbose "Reading secret $Name"
            return (ConvertTo-SecureString 'F7-Pw-Value!' -AsPlainText -Force) }
        $VerbosePreference = 'Continue'
        try { $lines = @(& { $null = Get-UagVaultSecret -Name 'zz-f7-name' } 3>&1 4>&1 6>&1 | ForEach-Object { "$_" }) } finally { $VerbosePreference = 'SilentlyContinue' }
        (Flat $lines) | Should -Match ([regex]::Escape('Vault V: secret (name hidden) is stale.'))
        (Flat $lines) | Should -Not -Match 'zz-f7-name'
        function Get-Secret { param([string]$Name, $ErrorAction) Write-Warning "plain $Name warning"; return 'x' }
        $lines = @(& { $null = Get-UagVaultSecret -Name 'zz-f7-two' } 3>&1 6>&1 | ForEach-Object { "$_" })
        (Flat $lines) | Should -Match ([regex]::Escape('plain (name hidden) warning'))
        $parts = Join-Path $script:RepoRoot 'src' 'parts'
        if (-not (Test-Path -LiteralPath $parts)) { return }
        $calls = foreach ($f in Get-ChildItem -LiteralPath $parts -Filter '*.ps1' | Where-Object { $_.Name -ne 'uad-e1-lifted.ps1' }) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
            @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-Secret' }, $true)) |
                ForEach-Object { $fn = $_; while ($fn -and $fn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }; [string]$fn.Name }
        }
        @($calls) | Should -Be @('Get-UagVaultSecret')
    }
}
