# UAG-Automated-Deploy.ps1 0.11.8: three features for a large fleet. One Describe per item:
# the [AdminUserN] passwords, the settings file and -Pick. Nothing here
# reaches a network, an appliance, a vCenter or OVF Tool: the children are
# the stand-in package of tests/fixtures/fakepkg, the web cmdlets are stubs,
# and every password is made up for the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0118-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $script:Good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'uag1.ini'), $script:Good)
    $script:NoNet = "function global:Invoke-WebRequest { throw 'no network in a test' }`nfunction global:Invoke-RestMethod { throw 'no network in a test' }"
    $script:DArgs = "-UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1"
    [IO.File]::WriteAllText((Join-Path $script:Work 'one.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n198.51.100.10,UAG1,Prod,9443,uag1.ini,Y`n")
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = '198.51.100.10'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'uag1.ini'; Enabled = 'Y'; HasEnabled = $true; AuthMode = ''; IdpGroup = ''; Order = ''; Pair = ''; NewName = ''; VmName = ''; CloneFrom = ''; Overrides = @() }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
}

AfterAll {
    if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'the passwords of the [AdminUserN] users' {
    BeforeAll {
        $script:AuIni = $script:Good + "`n[AdminUser]`nname=alice`n`n[AdminUser2]`nname=bob`nenabled=true`n"
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'au.ini'), $script:AuIni)
        $script:AuPlan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'au.ini' }) -IniPath (Join-Path $script:IniDir 'au.ini') -DeployDir $script:Pkg -PackageRelease '26.09'
        function Test-UagSecretManagement { return $true }
        function Get-Secret {
            param([string]$Name)
            if ($Name -eq 'vault-alice') { return (ConvertTo-SecureString 'Al1ce!Passw0rd' -AsPlainText -Force) }
            if ($Name -eq 'vault-bad') { return (ConvertTo-SecureString 'Bad;Pass1!word' -AsPlainText -Force) }
            if ($Name -eq 'vault-bob') { return [pscredential]::new('bob', (ConvertTo-SecureString 'B0b!Passw0rdX' -AsPlainText -Force)) }
            throw "The secret $Name was not found."
        }
    }
    It 'the plan finds the users the module walks, in its order, and predicts one prompt per user' {
        @($script:AuPlan.AdminUsers) | Should -Be @('alice', 'bob')
        @($script:AuPlan.AdminUserPrompts) | Should -Be @('Admin UI password of the user alice ([AdminUser])', 'Admin UI password of the user bob ([AdminUser2])')
        @($script:AuPlan.Prompts) | Should -Contain 'Admin UI password of the user bob ([AdminUser2])'
    }
    It 'a name the module refuses is an error, a user named twice a warning, an empty name nothing' {
        $ini = ConvertFrom-UagIniLines -Lines ([string[]](($script:Good + "`n[AdminUser1]`nname=bad-name`n[AdminUser3]`nname=carol`n[AdminUser4]`nname=carol`n[AdminUser5]`nname=`n[AdminUser6]`nname=$('x' * 36)`n") -split "`n"))
        $pl = Test-UagIniPlan -Ini $ini -Label 'x.ini' -DeployDir $script:Pkg
        @($pl.AdminUsers) | Should -Be @('carol')
        ($pl.Errors -join ' ') | Should -Match "\[AdminUser1\] name 'bad-name' holds a character other than a letter"
        ($pl.Errors -join ' ') | Should -Match '\[AdminUser6\] name .* is longer than 35 characters'
        ($pl.Warnings -join ' ') | Should -Match "\[AdminUser4\] name 'carol' is the user of \[AdminUser3\] again"
    }
    It 'the child command names the variable and never a password' {
        $c = Get-UagChildCommand -UemKinds @() -NewAdminUserPwd
        $c | Should -Match '-newAdminUserPwd \$env:UAG_ADMINUSER_PWD'
        $script:UagChildEnvNames | Should -Contain 'UAG_ADMINUSER_PWD'
    }
    It 'one password per user from the vault, the policy and the separators checked' {
        $c = Get-UagDeployCredentials -Plans @($script:AuPlan) -RootPassword (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) -AdminPassword (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) `
                 -VCenterCredential ([pscredential]::new('u', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))) -ExtraAdminSecretName @{ ALICE = 'vault-alice'; bob = 'vault-bob' } -ExtraAdminPreAnswer
        @($c.AdminUsers) | Should -Be @('alice', 'bob')
        $c.AdminUserPlain['alice'] | Should -Be 'Al1ce!Passw0rd'
        { Get-UagDeployCredentials -Plans @($script:AuPlan) -RootPassword (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) -AdminPassword (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) `
                 -VCenterCredential ([pscredential]::new('u', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))) -ExtraAdminSecretName @{ alice = 'vault-bad'; bob = 'vault-bob' } -ExtraAdminPreAnswer } |
            Should -Throw "*Admin UI user 'alice' cannot be used: contains ';' or ':'*"
    }
    It 'with nobody to ask a user with no vault secret is an error naming the parameter' {
        $script:UagNoGuide = $true
        try {
            { Get-UagDeployCredentials -Plans @($script:AuPlan) -RootPassword (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) -AdminPassword (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) `
                     -VCenterCredential ([pscredential]::new('u', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))) -ExtraAdminSecretName @{ alice = 'vault-alice' } -ExtraAdminPreAnswer } |
                Should -Throw "*No password for the Admin UI user 'bob'*-AdminUserSecretName*"
        } finally { $script:UagNoGuide = $false }
    }
    It 'credentials by need: no child left asks for no Admin UI user, and a stock script without the parameter asks for none' {
        $c = Get-UagDeployCredentials -Plans @($script:AuPlan) -ChildPlans @() -AdminPlans @() -OpenPlans @() -ExtraAdminPreAnswer
        @($c.AdminUsers).Count | Should -Be 0
        $c2 = Get-UagDeployCredentials -Plans @($script:AuPlan) -RootPassword (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) -AdminPassword (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) `
                  -VCenterCredential ([pscredential]::new('u', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force)))
        @($c2.AdminUsers).Count | Should -Be 0
    }
    It 'the empty-password guard covers the users of the row' {
        $ctx = @{ RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}; AdminUserPreAnswer = $true; AdminUserPlain = @{ alice = 'Al1ce!Passw0rd' } }
        Get-UagChildSecretGap -Plan $script:AuPlan -Context $ctx | Should -Match "Admin UI user 'bob'"
        $ctx.AdminUserPlain['bob'] = 'B0b!Passw0rdX'
        Get-UagChildSecretGap -Plan $script:AuPlan -Context $ctx | Should -BeNullOrEmpty
    }
    It 'the child gets the passwords of its own users through the environment, and the variable is cleared after it' {
        $run = Join-Path $script:Work 'au-run'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        $dir = Join-Path $run 'deploy' 'UAG1'
        $ctx = @{ RunDir = $run; DeployScriptPath = (Join-Path $script:Pkg 'uagdeploy.ps1'); DeployDir = $script:Pkg; PwshExe = [Environment]::ProcessPath; RootPlain = 'Root1234!'; AdminPlain = 'Sup3rSecretPw!'; UemPlain = @{}
                  VcCred = $null; OvfToolPrompts = $true; AdminUserPreAnswer = $true; AdminUserPlain = [ordered]@{ alice = 'Al1ce!Passw0rd'; bob = 'B0b!Passw0rdX'; carol = 'C4rol!Passw0rd' } }
        foreach ($x in 'Root1234!', 'Sup3rSecretPw!', 'Al1ce!Passw0rd', 'B0b!Passw0rdX') { Register-Secret $x }
        try { $null = . { $script:AuChild = Invoke-UagDeployChild -Plan $script:AuPlan -Context $ctx -Dir $dir } 6>&1 }
        finally { Remove-Item -LiteralPath (Join-Path (Get-UagOmnissaDir) 'UAG1.cfg') -Force -ErrorAction SilentlyContinue }
        $t = Get-Content $script:AuChild.Transcript -Raw
        $t | Should -Match 'FAKE uagdeploy: newAdminUsers=alice,bob newAdminUserPwdParts=2'
        $t | Should -Not -Match 'Al1ce|B0b!'
        [Environment]::GetEnvironmentVariable('UAG_ADMINUSER_PWD') | Should -BeNullOrEmpty
    }
    It 'a dry run with nobody to ask stops on a user with no vault secret; a package without the parameter keeps the prompt' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'au.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n198.51.100.10,UAG1,Prod,9443,au.ini,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/au.csv' -IniFolder '$($script:IniDir)' $($script:DArgs) -OutputRoot '$($script:Work)/out3'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Not -Be 0
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match "the INI names the Admin UI user 'alice' \(\[AdminUserN\]\), and nobody can be asked for its password here \(no console, or -NoGuide\): pass -AdminUserSecretName"
        $old = Join-Path $script:Work 'pkg-old'; Copy-Item -Path $script:Pkg -Destination $old -Recurse
        # 0.11.20: the line end of the stand-in as checked out (CRLF on Windows).
        $text = [IO.File]::ReadAllText((Join-Path $old 'uagdeploy.ps1')) -replace ',\r?\n {7}\[string\] \$newAdminUserPwd\)', ')'
        $text | Should -Not -Match 'newAdminUserPwd\)' -Because 'the parameter is gone from the copy'
        [IO.File]::WriteAllText((Join-Path $old 'uagdeploy.ps1'), $text)
        (Test-UagScriptParameter -Path (Join-Path $old 'uagdeploy.ps1') -Name 'newAdminUserPwd') | Should -BeFalse
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/au.csv' -IniFolder '$($script:IniDir)' -UagDeployScript '$old/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1 -OutputRoot '$($script:Work)/out3b'" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        ($r2.Output -replace '\s+', ' ') | Should -Match '- Admin UI password of the user alice \(\[AdminUser\]\)'
    }
}

Describe 'the settings file' {
    BeforeAll {
        $script:SetDir = Join-Path $script:Work 'settings'; $null = New-Item -ItemType Directory -Path $script:SetDir -Force
        function Write-Settings([string]$Name, [string]$Json) { $p = Join-Path $script:SetDir $Name; [IO.File]::WriteAllText($p, $Json); return $p }
    }
    It 'reads paths, numbers and vault names; a relative path resolves from the folder of the file' {
        $p = Write-Settings 'good.json' '{ "IniFolder": "ini", "ThrottleLimit": 2, "VCenter": "vcenter.example.test", "AdminSecretName": "uag-admin", "AdminUserSecretName": { "alice": "vault-alice" } }'
        $v = Read-UagSettingsFile -Path $p
        $v['IniFolder'] | Should -Be ([IO.Path]::GetFullPath((Join-Path $script:SetDir 'ini')))
        $v['ThrottleLimit'] | Should -BeOfType [int]
        $v['ThrottleLimit'] | Should -Be 2
        $v['VCenter'] | Should -Be 'vcenter.example.test'
        $v['AdminUserSecretName']['alice'] | Should -Be 'vault-alice'
        # 0.11.9: the placeholder of every vault name; the user names stay visible.
        Format-UagSettingsValue -Value $v['AdminUserSecretName'] -Key 'AdminUserSecretName' | Should -Be 'the vault secrets of the users: alice -> (name hidden)'
        Format-UagSettingsValue -Value $v['AdminSecretName'] -Key 'AdminSecretName' | Should -Be 'the vault secret (name hidden)'
    }
    It 'an unknown key, a switch and a value of the wrong kind are errors naming the key' {
        { Read-UagSettingsFile -Path (Write-Settings 'u.json' '{ "Apply": true }') } | Should -Throw "*the unknown key 'Apply'*"
        { Read-UagSettingsFile -Path (Write-Settings 'b.json' '{ "Workbook": true }') } | Should -Throw "*'Workbook' a value of the wrong kind: a text is expected (a switch is never a key of the file)*"
        { Read-UagSettingsFile -Path (Write-Settings 'n.json' '{ "ThrottleLimit": "4" }') } | Should -Throw "*'ThrottleLimit' a value of the wrong kind: a whole number is expected*"
        { Read-UagSettingsFile -Path (Write-Settings 'f.json' '{ "ThrottleLimit": 2.5 }') } | Should -Throw '*a whole number is expected*'
        { Read-UagSettingsFile -Path (Write-Settings 'a.json' '[1, 2]') } | Should -Throw '*holds no JSON object*'
        { Read-UagSettingsFile -Path (Write-Settings 'j.json' '{ nope') } | Should -Throw '*is not JSON*'
    }
    It 'a key naming a secret is refused without its value' {
        $p = Write-Settings 's.json' '{ "RootPassword": "Root1234!Made-Up" }'
        $msg = ''
        try { $null = Read-UagSettingsFile -Path $p } catch { $msg = $_.Exception.Message }
        $msg | Should -Match "holds the key 'RootPassword', which names a password, a secret, a token or a credential \(its value is not shown\)"
        $msg | Should -Not -Match 'Root1234'
        Protect-Text 'x Root1234!Made-Up y' | Should -Not -Match 'Root1234' -Because 'the value is registered with the mask'
        { Read-UagSettingsFile -Path (Write-Settings 't.json' '{ "ApiToken": "abc" }') } | Should -Throw "*the key 'ApiToken', which names*"
    }
    It 'which file is read: given, none, the default next to the script, the one a resume recorded' {
        { Resolve-UagSettingsPath -Given (Join-Path $script:SetDir 'missing.json') } | Should -Throw '*-SettingsFile: file not found*'
        { Resolve-UagSettingsPath -Given 'x.json' -NoSettingsFile } | Should -Throw '*-SettingsFile and -NoSettingsFile exclude each other*'
        (Resolve-UagSettingsPath -NoSettingsFile -ScriptPath (Join-Path $script:SetDir 'UAG-Automated-Deploy.ps1')).Path | Should -BeNullOrEmpty
        $def = Write-Settings 'uad-settings.json' '{ "ThrottleLimit": 3 }'
        (Resolve-UagSettingsPath -ScriptPath (Join-Path $script:SetDir 'UAG-Automated-Deploy.ps1')).Path | Should -Be $def
        (Resolve-UagSettingsPath -Recorded '' -ScriptPath (Join-Path $script:SetDir 'UAG-Automated-Deploy.ps1')).Path | Should -BeNullOrEmpty -Because 'the run read none'
        $gone = Resolve-UagSettingsPath -Recorded (Join-Path $script:SetDir 'gone.json') -ScriptPath (Join-Path $script:SetDir 'UAG-Automated-Deploy.ps1')
        $gone.Path | Should -BeNullOrEmpty
        $gone.Note | Should -Match 'is not found; this resume reads none'
        Remove-Item -LiteralPath $def
    }
    It 'every key of the table is a parameter of the script, and no key is a switch' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
        $params = @{}
        foreach ($pa in $ast.ParamBlock.Parameters) { $params[[string]$pa.Name.VariablePath.UserPath] = [string]$pa.StaticType.Name }
        foreach ($k in @($script:UagSettingsKeys.Keys)) {
            $params.ContainsKey($k) | Should -BeTrue -Because "$k is a key of the settings file"
            $params[$k] | Should -Not -Be 'SwitchParameter'
        }
    }
    It 'a Deploy dry run takes the file, names its values, and the command line wins' {
        $p = Write-Settings 'run.json' (ConvertTo-Json @{ IniFolder = $script:IniDir; UagDeployScript = (Join-Path $script:Pkg 'uagdeploy.ps1'); ChildTimeoutMinutes = 45; BootTimeoutMinutes = 30 })
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/one.csv' -SettingsFile '$p' -BootTimeoutMinutes 25 -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1 -OutputRoot '$($script:Work)/out4'" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $flat = $r.Output -replace '\s+', ' '
        $flat | Should -Match ([regex]::Escape("Defaults from $p"))
        $flat | Should -Match ([regex]::Escape("IniFolder = $($script:IniDir)"))
        $flat | Should -Match 'ChildTimeoutMinutes = 45'
        $flat | Should -Not -Match 'BootTimeoutMinutes = 30' -Because 'the command line wins'
    }
    It 'a value out of the range of its parameter, and a secret key, stop the run before any work' {
        $p = Write-Settings 'range.json' '{ "ThrottleLimit": 99 }'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Verify -Workbook '$($script:Work)/one.csv' -SettingsFile '$p' -NoVCenterCheck -NoGuide" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Not -Be 0
        ($r.Output -replace '\s+', ' ') | Should -Match "gives 'ThrottleLimit' a value the parameter refuses"
        $p2 = Write-Settings 'secret.json' '{ "VCenterPassword": "VcPw1234!Made-Up" }'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Verify -Workbook '$($script:Work)/one.csv' -SettingsFile '$p2' -NoVCenterCheck -NoGuide" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Not -Be 0
        $r2.Output | Should -Match "the key 'VCenterPassword'"
        $r2.Output | Should -Not -Match 'VcPw1234'
    }
}

Describe '-Pick' {
    BeforeAll {
        $script:PickRows = @((New-Row @{ Line = 2; Name = 'UAG1'; Fqdn = 'uag1.example.test' }), (New-Row @{ Line = 3; Name = 'UAG2'; Fqdn = 'uag2.example.test'; Pair = 'A' }), (New-Row @{ Line = 4; Name = 'UAG3'; Fqdn = 'uag3.example.test' }))
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'uag2.ini'), $script:Good.Replace('name=UAG1', 'name=UAG2').Replace('ip0=192.0.2.10', 'ip0=192.0.2.20').Replace('ip1=198.51.100.10', 'ip1=198.51.100.20'))
        [IO.File]::WriteAllText((Join-Path $script:Work 'two.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n198.51.100.10,UAG1,Prod,9443,uag1.ini,Y`n198.51.100.20,UAG2,Prod,9443,uag2.ini,Y`n")
        # The grid module is never found in a test: the numbered list stands in (the prelude shadows Get-Module for its name alone).
        $script:NoGrid = $script:NoNet + "`nfunction global:Get-Module { [CmdletBinding()] param([switch]`$ListAvailable, [string[]]`$Name) if (`$Name -contains 'Microsoft.PowerShell.ConsoleGuiTools') { return } Microsoft.PowerShell.Core\Get-Module @PSBoundParameters }"
    }
    AfterEach { $script:UagPickHook = $null }
    It 'the answers of the numbered list: numbers, ranges, all, Enter; anything else asks again' {
        $x = ConvertFrom-UagPickAnswer -Answer '1,3-4' -Count 5; $x | Should -Be @(0, 2, 3)
        $x = ConvertFrom-UagPickAnswer -Answer '3 1' -Count 3; $x | Should -Be @(0, 2)
        $x = ConvertFrom-UagPickAnswer -Answer 'ALL' -Count 3; $x | Should -Be @(0, 1, 2)
        $x = ConvertFrom-UagPickAnswer -Answer '' -Count 3; $x.Count | Should -Be 0
        ConvertFrom-UagPickAnswer -Answer '4' -Count 3 | Should -BeNullOrEmpty
        ConvertFrom-UagPickAnswer -Answer '2-1' -Count 3 | Should -BeNullOrEmpty
        ConvertFrom-UagPickAnswer -Answer 'UAG1' -Count 3 | Should -BeNullOrEmpty
    }
    It 'the hook stands in for the grid and the list' {
        $script:UagPickHook = { param($Rows) @($Rows[1]) }
        @(Invoke-UagRowPicker -Rows $script:PickRows).Name | Should -Be @('UAG2')
    }
    It 'the grid shows its columns, numbered' {
        $i = @(Get-UagPickItems -Rows $script:PickRows)
        @($i[0].PSObject.Properties.Name) | Should -Be @('#', 'Name', 'Fqdn', 'Environment', 'Pair', 'Order', 'Enabled', 'IniFile')
        $i[1].'#' | Should -Be 2; $i[1].Pair | Should -Be 'A'
    }
    It 'without the grid module the numbered list names the module once and takes the answer' {
        function Get-Module { param([switch]$ListAvailable, [string[]]$Name) return }
        $script:Ans = [System.Collections.Generic.Queue[string]]::new(); foreach ($a in 'x', '1,3') { $script:Ans.Enqueue($a) }
        function Read-UiInput { param([string]$Prompt) return $script:Ans.Dequeue() }
        $lines = Out-Lines { $script:Got = @(Invoke-UagRowPicker -Rows $script:PickRows) }
        @($script:Got.Name) | Should -Be @('UAG1', 'UAG3')
        $text = Flat $lines
        $text | Should -Match 'the grid of -Pick needs the module Microsoft\.PowerShell\.ConsoleGuiTools \(Install-Module Microsoft\.PowerShell\.ConsoleGuiTools -Scope CurrentUser\)'
        $text | Should -Match "'x' is not a list of numbers from 1 to 3"
    }
    It 'the rows question of the guided walk takes pick for the picker' {
        $script:UagPickHook = { param($Rows) @($Rows | Where-Object { $_.Name -eq 'UAG2' }) }
        function Read-UiInput { param([string]$Prompt) return 'pick' }
        $null = Out-Lines { $script:Names = @(Read-UagGuidedRows -Workbook (Join-Path $script:Work 'two.csv')) }
        $script:Names | Should -Be @('UAG2')
    }
    It 'the main path takes the rows picked as the selection, never widened by the filter of -Only' {
        $text = [IO.File]::ReadAllText($script:Script)
        $text | Should -Match ([regex]::Escape('$sel.Selected = @($picked)'))
        $text | Should -Not -Match ([regex]::Escape('$sel.Selected = @((Select-UagRows -Rows @($sel.Selected) -Only $Only -Quiet).Selected)'))
    }
    It 'with no console, with -NoGuide or with -Only it stops before any work' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/two.csv' -IniFolder '$($script:IniDir)' $($script:DArgs) -Pick" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Not -Be 0
        ($r.Output -replace '\s+', ' ') | Should -Match '-Pick needs a console to pick the rows at, and -NoGuide asks nothing'
        $r2 = Invoke-ScriptOnConsole -Prelude $script:NoGrid -Arguments "-Mode Deploy -Workbook '$($script:Work)/two.csv' -IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -ThrottleLimit 1 -Pick -Only UAG1" -WorkingDirectory $script:Work
        $r2.Flat | Should -Match '-Pick and -Only exclude each other'
    }
    It 'on a console the numbered list picks the rows of a dry run' {
        $r = Invoke-ScriptOnConsole -Prelude $script:NoGrid -Arguments "-Mode Deploy -Workbook '$($script:Work)/two.csv' -IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -ThrottleLimit 1 -Pick -OutputRoot '$($script:Work)/out6'" -Answers @('2') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match '-Pick: 1 row\(s\) picked: UAG2'
        $r.Flat | Should -Match 'Deploy, 1 appliance\(s\)'
        $r2 = Invoke-ScriptOnConsole -Prelude $script:NoGrid -Arguments "-Mode Deploy -Workbook '$($script:Work)/two.csv' -IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -ThrottleLimit 1 -Pick -OutputRoot '$($script:Work)/out6b'" -Answers @('') -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 2
        $r2.Flat | Should -Match '-Pick: no row picked\. Nothing to do\.'
    }
}

Describe 'Further cases of 0.11.8' {
    BeforeAll {
        # Whole runs of the script in a child process where a run shows the case. The vault is a stub noting each read
        # by the NAME of the secret, never its value; every web call is refused, so a row of an Export stays to do and
        # its run folder stays.
        $script:RvReads = Join-Path $script:Work 'rv-vault.txt'
        $script:RvVault = $script:NoNet + "`nfunction global:Get-Secret { param([string]`$Name, `$ErrorAction) [IO.File]::AppendAllText('$($script:RvReads)', `"`$Name``n`"); if (`$Name -in @('uag-admin', 'other-secret')) { return [pscredential]::new('admin', (ConvertTo-SecureString 'Rv-Vault-Pw-0118!' -AsPlainText -Force)) }; throw `"The secret `$Name was not found.`" }`n"
        function Get-RvReads { if (Test-Path -LiteralPath $script:RvReads) { return @(Get-Content -LiteralPath $script:RvReads) }; return @() }
        function Reset-RvReads { if (Test-Path -LiteralPath $script:RvReads) { Remove-Item -LiteralPath $script:RvReads -Force } }
        function New-RvDir { $d = Join-Path $script:Work ('rv-' + [guid]::NewGuid().ToString('n')); $null = New-Item -ItemType Directory -Path $d -Force; return $d }
        function Write-RvCsv([string]$Dir, [string]$Rows = 'uag5-adm.example.test,UAG5,Prod,9443,,Y,') { [IO.File]::WriteAllText((Join-Path $Dir 'wb.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`n$Rows`n") }
        function Get-RvRun([string]$Dir) { return @(Get-ChildItem (Join-Path $Dir 'out/runs') -Directory)[0].FullName }
        $script:NoGrid = $script:NoNet + "`nfunction global:Get-Module { [CmdletBinding()] param([switch]`$ListAvailable, [string[]]`$Name) if (`$Name -contains 'Microsoft.PowerShell.ConsoleGuiTools') { return } Microsoft.PowerShell.Core\Get-Module @PSBoundParameters }"
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'au.ini'), $script:Good + "`n[AdminUser]`nname=alice`n`n[AdminUser2]`nname=bob`nenabled=true`n")
    }
    AfterEach { $script:UagVaultNameOrigin = @{}; $script:UagNoGuide = $false }

    It 'a resume reads the settings file its manifest records only from a run folder restricted to the current user' -Skip:$IsWindows {
        Reset-RvReads
        $d = New-RvDir; Write-RvCsv $d
        $safe = Join-Path $d 'safe.json'; [IO.File]::WriteAllText($safe, '{ "TimeoutSec": 31 }')
        $planted = Join-Path $d 'planted.json'; [IO.File]::WriteAllText($planted, '{ "SecretName": "other-secret" }')
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d/wb.csv' -OutputRoot '$d/out' -SettingsFile '$safe' -SecretName uag-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        $r0.ExitCode | Should -Be 1 -Because 'nothing answered, so the row stays to do'
        $run = Get-RvRun $d
        $mp = Join-Path $run 'manifest.json'
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
        $m.parameters.SettingsFile | Should -Be $safe
        # A writer of the run folder points the recorded path at a file naming another secret.
        $m.parameters.SettingsFile = $planted; $m.parameters.SecretName = ''
        [IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 12))
        & chmod 750 $run
        Reset-RvReads
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Resume '$run' -Workbook '$d/wb.csv' -NoGuide" -WorkingDirectory $d
        $f1 = Flat $r1.Lines
        $f1 | Should -Match ([regex]::Escape("[note] $(Get-UagSettingsNotTakenText)"))
        $f1 | Should -Not -Match 'planted\.json' -Because 'a path a manifest others can write records is not repeated'
        $f1 | Should -Not -Match 'Defaults from'
        @(Get-RvReads) | Should -Not -Contain 'other-secret' -Because 'the planted file is not read, so its secret name is never read either'
        # Restricted again: the recorded file is read, as before the fix.
        & chmod 700 $run
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $d
        (Flat $r2.Lines) | Should -Match ([regex]::Escape("Defaults from $planted"))
        (Flat $r2.Lines) | Should -Not -Match 'not restricted to the current user'
        (Get-UagSettingsNotTakenText) | Should -Not -Match '[\\/]' -Because 'the note names no path'
    }

    It 'a vault name of the settings file is read by need, and one this computer cannot read is no hard error on a console' {
        Reset-RvReads
        # An Export whose every row signs in through SAML reads no local admin: the name of the file is not read.
        $d = New-RvDir; Write-RvCsv $d 'uag5-adm.example.test,UAG5,Prod,9443,,Y,SAML'
        $set = Join-Path $d 's.json'; [IO.File]::WriteAllText($set, '{ "SecretName": "uag-admin" }')
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d/wb.csv' -OutputRoot '$d/out' -SettingsFile '$set' -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        @(Get-RvReads) | Should -Be @() -Because 'no row needs the secret'
        (Flat $r.Lines) | Should -Match 'SecretName = the vault secret \(name hidden\)'
        # A JWT row and a name of the file the vault cannot read: with nobody to ask, the error names the file, never the vault's raw error.
        $d2 = New-RvDir; Write-RvCsv $d2
        $set2 = Join-Path $d2 's.json'; [IO.File]::WriteAllText($set2, '{ "SecretName": "Typed-As-Name-Pw0118!" }')
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d2/wb.csv' -OutputRoot '$d2/out' -SettingsFile '$set2' -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d2
        $r2.ExitCode | Should -Not -Be 0
        $f2 = Flat $r2.Lines
        $f2 | Should -Match ([regex]::Escape("named in the settings file $set2 (-SecretName) cannot be read on this computer"))
        $f2 | Should -Match ([regex]::Escape('Give -SecretName on the command line with a secret this computer can read, or run on a console without -NoGuide, where the credential is asked for (a script passes -Credential).'))
        $r2.Output | Should -Not -Match 'Typed-As-Name-Pw0118' -Because 'every vault name prints as the placeholder (0.11.9)'
        # In this process: a console turns the same failure into one note and the question of 0.11.5.
        function Test-UagSecretManagement { return $true }
        function Get-Secret { param([string]$Name, $ErrorAction) throw "The secret $Name was not found." }
        function Test-UagGuide { return $true }
        function Test-UiInteractive { return $true }
        $script:UagVaultNameOrigin = @{ RootSecretName = "the settings file $set2" }
        function Read-UagNewPassword { param([string]$Label) return (ConvertTo-SecureString 'Asked-Root-Pw1!' -AsPlainText -Force) }
        $lines = Out-Lines { $script:Got = Resolve-UagSecret -SecretName 'file-root' -Label 'root' -FromManifest }
        (Flat $lines) | Should -Match ([regex]::Escape("[note] the root secret (name hidden) named"))
        (Flat $lines) | Should -Match ([regex]::Escape("named in the settings file $set2 (-RootSecretName) cannot be read on this computer"))
        (ConvertFrom-UagSecureString $script:Got) | Should -Be 'Asked-Root-Pw1!'
        # A name of the command line keeps the error of the vault (0.11.6).
        { Resolve-UagSecret -SecretName 'cli-root' -Label 'root' } | Should -Throw '*The secret (name hidden) was not found*' -Because 'the text of the vault, with the name hidden since 0.11.9'
        # Main: the names of the file are handed to the readers as names read by need.
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape('elseif ($vaultFromManifest -notcontains $vn) { $vaultFromManifest = @(@($vaultFromManifest) + $vn) }'))
    }

    It '-Pick selects exactly the rows picked, and a resume reads them back by Name alone' {
        $mk = { param($l, $n, $ini) New-Row @{ Line = $l; Name = $n; Fqdn = "$n.example.test"; IniFile = $ini } }
        $rows = @((& $mk 2 'uag1' 'uag1.ini'), (& $mk 3 'uag1-new' 'uag1.ini'), (& $mk 4 'uag2' 'uag2.ini'))
        # The filter of -Only also matches the name of an IniFile.
        @((Select-UagRows -Rows $rows -Only @('uag1') -Quiet).Selected.Name) | Should -Be @('uag1', 'uag1-new')
        @(Select-UagPickedRows -Rows $rows -Names @('UAG1')).Name | Should -Be @('uag1')
        @(Select-UagPickedRows -Rows $rows -Names @()).Count | Should -Be 0
        # A dry run on a console: two rows on one INI, the first picked; one appliance is planned.
        [IO.File]::WriteAllText((Join-Path $script:Work 'shared.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,NewName,[General] ip0,[General] ip1`n198.51.100.10,uag1,Prod,9443,uag1.ini,Y,,,`n198.51.100.20,UAG2,Prod,9443,uag1.ini,Y,UAG2,192.0.2.20,198.51.100.20`n")
        $r = Invoke-ScriptOnConsole -Prelude $script:NoGrid -Arguments "-Mode Deploy -Workbook '$($script:Work)/shared.csv' -IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -ThrottleLimit 1 -Pick -OutputRoot '$($script:Work)/out-rv3'" -Answers @('1') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match '-Pick: 1 row\(s\) picked: uag1'
        $r.Flat | Should -Match 'Deploy, 1 appliance\(s\)'
        # Main records the picked Names with OnlyPicked, and a resume of such a run reads -Only by Name alone.
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape('Only = @($Only); OnlyPicked = [bool]$onlyPicked;'))
        $m | Should -Match ([regex]::Escape('if ($runPicked -and $resumedOnly) { $sel.Selected = @(Select-UagPickedRows -Rows @($sel.Selected) -Names @($Only)) }'))
    }

    It 'the guided walk asks no rows question when -Pick is given' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'walk.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n198.51.100.10,UAG1,Prod,9443,uag1.ini,Y`n198.51.100.20,UAG2,Prod,9443,uag2.ini,Y`n")
        $script:Prompts = [System.Collections.Generic.List[string]]::new()
        function Read-UiInput { param([string]$Prompt) $script:Prompts.Add($Prompt); if ($Prompt -match '^Rows to run') { return '' }; return 'no' }
        $given = @{ Mode = 'Export'; Workbook = (Join-Path $script:Work 'walk.csv'); OutputRoot = (Join-Path $script:Work 'out-walk'); Pick = [switch]$true }
        $null = Out-Lines { $script:Walk = Invoke-UagGuidedWalk -Given $given }
        @($script:Prompts | Where-Object { $_ -match '^Rows to run' }).Count | Should -Be 0
        $script:Walk.Answers.Contains('Only') | Should -BeFalse
        $script:Prompts.Clear(); $given.Remove('Pick')
        $null = Out-Lines { $script:Walk = Invoke-UagGuidedWalk -Given $given }
        @($script:Prompts | Where-Object { $_ -match '^Rows to run' }).Count | Should -Be 1 -Because 'without -Pick the question stands'
    }

    It 'only the Admin UI user entries whose secret was read are recorded; since 0.11.9 no name is masked, every name is hidden where printed' {
        function Test-UagSecretManagement { return $true }
        function Get-Secret { param([string]$Name, $ErrorAction) if ($Name -eq 'vault-alice') { return (ConvertTo-SecureString 'Al1ce!Passw0rd' -AsPlainText -Force) }; throw "The secret $Name was not found." }
        [IO.File]::WriteAllText((Join-Path $script:IniDir 'au5.ini'), $script:Good + "`n[AdminUser]`nname=alice`n")
        $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 'au5.ini' }) -IniPath (Join-Path $script:IniDir 'au5.ini') -DeployDir $script:Pkg -PackageRelease '26.09'
        $c = Get-UagDeployCredentials -Plans @($plan) -RootPassword (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) -AdminPassword (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) `
                 -VCenterCredential ([pscredential]::new('u', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))) -ExtraAdminSecretName @{ alice = 'vault-alice'; zed = 'Zed-Typed-As-Name-Pw2!' } -ExtraAdminPreAnswer
        @($c.AdminUserSecretRead.Keys) | Should -Be @('alice')
        $c.AdminUserSecretRead['alice'] | Should -Be 'vault-alice'
        # 0.11.9: no name is registered with the mask of the secret values.
        (Protect-Text 'x Zed-Typed-As-Name-Pw2! y') | Should -Be 'x Zed-Typed-As-Name-Pw2! y' -Because 'the placeholder hides a name where it is printed'
        (Protect-Text 'x vault-alice y') | Should -Match 'vault-alice'
        $m = [IO.File]::ReadAllText($script:Script)
        $m | Should -Match ([regex]::Escape("foreach (`$k in @(`$deployCreds['AdminUserSecretRead'].Keys | Sort-Object))"))
        $m | Should -Not -Match ([regex]::Escape('foreach ($k in @($AdminUserSecretName.Keys | Sort-Object)) { $au0[[string]$k] = [string]$AdminUserSecretName[$k] }'))
    }

    It 'the customer pages say uagdeploy.ps1 writes the Admin UI user passwords into its .cfg while OVF Tool runs' {
        # The customer pages sit under package/, or at the root of a published tree and of
        # a package (0.11.21); every copy present is read.
        $pages = @('SECURITY.md', 'package/SECURITY.md', 'package/GETTING-STARTED.md', 'GETTING-STARTED.md') | Where-Object { Test-Path -LiteralPath (Join-Path $script:RepoRoot $_) -PathType Leaf }
        @($pages).Count | Should -BeGreaterOrEqual 2
        @($pages | Where-Object { $_ -like '*GETTING-STARTED.md' }).Count | Should -Be 1
        foreach ($f in $pages) {
            $t = (([IO.File]::ReadAllText((Join-Path $script:RepoRoot $f))) -replace '\s+', ' ')
            $t | Should -Not -Match 'users of an INI never reach a file|the passwords never reach a file, a log or a command line\.' -Because $f
            $t | Should -Match ([regex]::Escape('<name>.cfg')) -Because $f
            $t | Should -Match 'configFile' -Because $f
        }
    }

    It 'a value of the settings file sets off no [ignored] note in a mode which does not read it' {
        $d = New-RvDir; Write-RvCsv $d
        $set = Join-Path $d 's.json'
        [IO.File]::WriteAllText($set, (ConvertTo-Json @{ OvaPath = (Join-Path $d 'x.ova'); IniFolder = $d; AdminSecretName = 'uag-admin'; AdminUserSecretName = @{ alice = 'vault-alice' }; BaselineFolder = $d }))
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d/wb.csv' -OutputRoot '$d/out' -SettingsFile '$set' -SecretName uag-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        $f = Flat $r.Lines
        $f | Should -Match ([regex]::Escape("Defaults from $set"))
        $f | Should -Not -Match '\[ignored\] -(OvaPath|AdminSecretName|AdminUserSecretName|IniFolder|BaselineFolder)'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d/wb.csv' -OutputRoot '$d/out2' -NoSettingsFile -OvaPath '$d/x.ova' -SecretName uag-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        (Flat $r2.Lines) | Should -Match ([regex]::Escape('[ignored] -OvaPath: a Deploy or Cycle switch.')) -Because 'a value of the command line keeps its note'
    }

    It 'a table of -AdminUserSecretName the resume takes back is not listed among the defaults of the file' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'au8.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`n198.51.100.10,UAG1,Prod,9443,au.ini,Y`n")
        $row = New-Row @{ IniFile = 'au.ini' }
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-rv8') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'au8.csv') -Rows @($row) `
                   -Parameters @{ Mode = 'Deploy'; IniFolder = $script:IniDir; UagDeployScript = (Join-Path $script:Pkg 'uagdeploy.ps1'); PackageRelease = '26.09'; NoVCenterCheck = $true; NoAddressProbe = $true; ThrottleLimit = 1
                                  AdminUserSecretName = [ordered]@{ alice = 'run-alice'; bob = 'run-bob' } }
        $set = Join-Path $script:Work 'rv8.json'
        [IO.File]::WriteAllText($set, '{ "AdminUserSecretName": { "alice": "file-alice" }, "SignInAnswerMinutes": 7 }')
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Resume '$run' -SettingsFile '$set' -NoGuide" -WorkingDirectory $script:Work
        $f = Flat $r.Lines
        $f | Should -Match '\[resume\] from the run, not given again: .*-AdminUserSecretName \(the secrets of alice, bob\)'
        $f | Should -Match ([regex]::Escape("Defaults from $set"))
        $f | Should -Match 'SignInAnswerMinutes = 7'
        $f | Should -Not -Match 'AdminUserSecretName = ' -Because 'the table of the run won over the file'
    }

    It 'a log path and an output folder of the settings file are recorded as given ones, and Browser is read as written' {
        Reset-RvReads
        $d = New-RvDir; Write-RvCsv $d
        $set = Join-Path $d 's.json'
        [IO.File]::WriteAllText($set, '{ "OutputRoot": "out", "AuditLog": "logs/audit.log", "ErrorLog": "logs/errors.log", "Browser": "bin/chrome" }')
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:RvVault -Arguments "-Mode Export -Workbook '$d/wb.csv' -SettingsFile '$set' -SecretName uag-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        $run = Get-RvRun $d
        $mp = (Get-Content -LiteralPath (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters
        $mp.OutputRoot | Should -Be (Join-Path $d 'out')
        $mp.AuditLog | Should -Be (Join-Path $d 'logs/audit.log')
        $mp.ErrorLog | Should -Be (Join-Path $d 'logs/errors.log')
        (Read-UagSettingsFile -Path $set)['Browser'] | Should -Be 'bin/chrome' -Because 'a browser is a name or a path, taken as written'
        $h = Flat (Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor').Lines
        $h | Should -Match 'VCenter and Browser \(as written: a relative browser path is not resolved from the file\)'
        $h | Should -Match '-AuditLog <path> .* Recorded in the manifest when given \(on the command line or in the settings file\)'
    }

    It 'the numbered list of -Pick takes the digits 0 to 9 alone' {
        ConvertFrom-UagPickAnswer -Answer ([string][char]0xFF14) -Count 4 | Should -BeNullOrEmpty
        ConvertFrom-UagPickAnswer -Answer ("1-" + [char]0x0663) -Count 4 | Should -BeNullOrEmpty
        $x = ConvertFrom-UagPickAnswer -Answer '1-3' -Count 4; $x | Should -Be @(0, 1, 2)
    }
}
