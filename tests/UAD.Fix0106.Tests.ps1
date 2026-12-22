# UAG-Automated-Deploy.ps1 0.10.6. 1. -Mode Deploy opened the browser login of
# a new appliance at the management address of its INI, and the identity
# provider, which knows the appliance by its name, refused the sign-in. A
# Deploy row whose INI turns admin SAML on is now signed in to and verified at
# the Fqdn of its row; the wait for its admin service stays at the address,
# and the appliance behind the name must report this address before any check
# counts. 2. The question after a sign-in nobody finished showed only
# once a key was pressed. It now stands on the console while the script waits.
# Nothing here starts a browser, looks a name up or reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0106-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    $script:Pkg = Join-Path $script:Work 'pkg'
    Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:Pkg -Recurse
    [IO.File]::WriteAllText((Join-Path $script:Pkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
    $samlOn = "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n"
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'local.ini'), $good)
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'saml.ini'), $good + $samlOn)
    # One NIC: the management address is ip0.
    $one = (($good -split "`n") | Where-Object { $_ -notmatch '^(ip1|netmask1|netManagementNetwork)=' }) -join "`n"
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'saml-onenic.ini'), $one.Replace('deploymentOption=twonic', 'deploymentOption=onenic') + $samlOn)
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'local.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
    function New-Plan([string]$Ini, [string]$Fqdn = 'uag1-adm.example.test') {
        return (Get-UagDeployPlan -Row (New-Row @{ Fqdn = $Fqdn; IniFile = $Ini }) -IniPath (Join-Path $script:IniDir $Ini) -DeployDir $script:Pkg)
    }
    $script:Interactive = $true
    function Test-UiInteractive { return $script:Interactive }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'A Deploy row whose INI turns admin SAML on is reached by its name' {
    It 'tells an address from a name' {
        (Test-UagAddressText -Text '192.0.2.10') | Should -BeTrue
        (Test-UagAddressText -Text '2001:db8::10') | Should -BeTrue
        (Test-UagAddressText -Text '[2001:db8::10]') | Should -BeTrue
        (Test-UagAddressText -Text 'uag1-adm.example.test') | Should -BeFalse
        (Test-UagAddressText -Text 'uag1') | Should -BeFalse
        (Test-UagAddressText -Text '1') | Should -BeFalse -Because 'a bare number is a host label here, not the address 0.0.0.1'
        (Test-UagAddressText -Text '') | Should -BeFalse
    }
    It 'takes the Fqdn of the row when the INI turns admin SAML on and the Fqdn is a name' {
        $p = New-Plan 'saml.ini'
        [string]$p.ManagementAddress | Should -Be '198.51.100.10'
        [string]$p.VerifyTarget | Should -Be '198.51.100.10' -Because 'the plan itself still names the address; main applies the rule for -Mode Deploy alone'
        (Get-UagDeployNameTarget -Plan $p -Fqdn 'uag1-adm.example.test') | Should -Be 'uag1-adm.example.test'
        (Get-UagDeployNameTarget -Plan $p -Fqdn '  uag1-adm.example.test ') | Should -Be 'uag1-adm.example.test'
    }
    It 'changes nothing with admin SAML off, with an address as the Fqdn, or with no Fqdn' {
        (Get-UagDeployNameTarget -Plan (New-Plan 'local.ini') -Fqdn 'uag1-adm.example.test') | Should -Be '' -Because 'the local admin answers at the address'
        $p = New-Plan 'saml.ini'
        (Get-UagDeployNameTarget -Plan $p -Fqdn '198.51.100.10') | Should -Be ''
        (Get-UagDeployNameTarget -Plan $p -Fqdn '198.51.100.99') | Should -Be '' -Because 'an address is never taken for the name the identity provider knows'
        (Get-UagDeployNameTarget -Plan $p -Fqdn '2001:db8::10') | Should -Be ''
        (Get-UagDeployNameTarget -Plan $p -Fqdn '') | Should -Be ''
    }
    It 'changes nothing for an INI with no management address: the Fqdn is the target already' {
        $p = New-Plan 'saml.ini'
        $p.ManagementAddress = ''
        (Get-UagDeployNameTarget -Plan $p -Fqdn 'uag1-adm.example.test') | Should -Be ''
    }
    It 'the appliance behind the name proves itself by the management address of the INI' {
        $p = New-Plan 'saml.ini'; $p.VerifyTarget = 'uag1-adm.example.test'
        $same = Get-UagNameProof -Plan $p -Identity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.10'; Ip1 = '198.51.100.10' })
        $same.Result | Should -Be 'same'
        $same.Text | Should -Match 'uag1-adm\.example\.test is the new appliance: it reports ip1=198\.51\.100\.10'
        $other = Get-UagNameProof -Plan $p -Identity ([pscustomobject]@{ UagName = 'UAG9'; Ip0 = '192.0.2.99'; Ip1 = '198.51.100.99' })
        $other.Result | Should -Be 'other'
        $other.Text | Should -Match 'leads to another appliance: it reports ip1=198\.51\.100\.99, and the INI deployed ip1=198\.51\.100\.10'
        $other.Text | Should -Match 'Nothing was checked on it'
        $none = Get-UagNameProof -Plan $p -Identity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.10'; Ip1 = '' })
        $none.Result | Should -Be 'unknown'
        $none.Text | Should -Match 'reports no ip1'
        (Get-UagNameProof -Plan $p -Identity $null).Result | Should -Be 'unknown'
    }
    It 'reads ip0 for an appliance with one NIC' {
        $p = New-Plan 'saml-onenic.ini'; $p.VerifyTarget = 'uag1.example.test'
        [string]$p.ManagementAddress | Should -Be '192.0.2.10'
        (Get-UagNameProof -Plan $p -Identity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.10'; Ip1 = '' })).Result | Should -Be 'same'
        (Get-UagNameProof -Plan $p -Identity ([pscustomobject]@{ UagName = 'UAG1'; Ip0 = '192.0.2.77'; Ip1 = '' })).Text | Should -Match 'reports ip0=192\.0\.2\.77'
    }

    Context 'the row of a Deploy run' {
        BeforeEach {
            $script:Calls = [System.Collections.Generic.List[string]]::new()
            $script:WaitAuth = $null
            $script:LiveIp1 = '198.51.100.10'
            $script:RunDir = Join-Path $script:Work ('run-' + [guid]::NewGuid().ToString('n'))
            $null = New-Item -ItemType Directory -Path (Join-Path $script:RunDir 'state') -Force
            function Wait-UagAdminApi {
                param([string]$BaseUri, $Credential, [string]$Mode, [int]$TimeoutMinutes, [int]$PollSeconds, [int]$TimeoutSec, [switch]$SkipCertificateCheck, [switch]$AdminSaml)
                $script:Calls.Add("wait $BaseUri saml=$([bool]$AdminSaml)")
                return [pscustomobject]@{ Ok = $true; Seconds = 1; Last = 'admin service up'; Auth = $script:WaitAuth; LocalAdminActive = ($null -ne $script:WaitAuth) }
            }
            function Open-UagNewApplianceAuth { param($Plan, [hashtable]$Context, [bool]$AdminSamlOn) $script:Calls.Add("signin $($Plan.VerifyTarget)"); return [pscustomobject]@{ BaseUri = "https://$($Plan.VerifyTarget):9443"; Mode = 'SAML' } }
            function Get-UagAggregate { param($Auth) $script:Calls.Add("aggregate $($Auth.BaseUri)"); return [pscustomobject]@{ Object = [pscustomobject]@{ systemSettings = [pscustomobject]@{ uagName = 'UAG1' }; generalSettings = [pscustomobject]@{ ip0 = '192.0.2.10'; ip1 = $script:LiveIp1 } } } }
            function Get-UagVerifyExpectation { param($Settings, [string]$IniPath, [string]$ExpectRelease) $script:Calls.Add('expectation'); return [pscustomobject]@{ Line = 'expecting the services of the INI'; Expected = @{}; Intent = $null } }
            function Get-UagCheckVCenter { param($Plan, $Context) return $null }
            function Test-UagDeployed { $script:Calls.Add('checks'); return [pscustomobject]@{ Ok = $true; Checks = @([pscustomobject]@{ Number = 1; Name = 'vm'; Result = 'ok'; Detail = 'ok'; Evidence = '' }) } }
            function Get-UagCheckLines { param($Checks) return @('[ok] 1. vm') }
            function Close-UagAuth { param($Auth) }
            $script:Ctx = @{ RunDir = $script:RunDir; Credential = $null; BootTimeoutMinutes = 1; BootPollSeconds = 1; TimeoutSec = 5; SkipCertificateCheck = $true; ExpectRelease = ''; VerifyPollSeconds = 1; Browser = '' }
            function New-NamedPlan {
                $p = New-Plan 'saml.ini'
                $p | Add-Member -NotePropertyName ByName -NotePropertyValue $true -Force
                $p.VerifyTarget = 'uag1-adm.example.test'
                return $p
            }
        }
        It 'waits at the address of the INI, signs in at the name, proves the appliance, then checks' {
            $p = New-NamedPlan
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) })
            @($script:Calls) | Should -Be @('wait https://198.51.100.10:9443 saml=True', 'signin uag1-adm.example.test', 'aggregate https://uag1-adm.example.test:9443', 'expectation', 'checks')
            $text | Should -Match 'waiting for the admin API at https://198\.51\.100\.10:9443'
            $text | Should -Match 'uag1-adm\.example\.test is the new appliance: it reports ip1=198\.51\.100\.10, the management address of the INI'
            @($script:Rows | Where-Object { $_.Step -eq 'verify' })[0].Result | Should -Be 'ok'
        }
        It 'fails the row before any check when the name leads to another appliance' {
            $script:LiveIp1 = '198.51.100.99'
            $p = New-NamedPlan
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) })
            @($script:Calls) | Should -Not -Contain 'checks' -Because 'nothing is checked on an appliance the row did not deploy'
            @($script:Calls) | Should -Not -Contain 'expectation'
            $v = @($script:Rows | Where-Object { $_.Step -eq 'verify' })[0]
            $v.Result | Should -Be 'failed'
            [string]$v.Detail | Should -Match 'leads to another appliance: it reports ip1=198\.51\.100\.99'
            $text | Should -Match '\[FAILED\] verification of'
            (Get-UagState -RunDir $script:RunDir -Name 'UAG1').state | Should -Be 'failed'
        }
        It 'goes on with a warning when the appliance reports no address to compare' {
            $script:LiveIp1 = ''
            $p = New-NamedPlan
            $text = Flat (Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) })
            $text | Should -Match '\[warn\] the appliance at uag1-adm\.example\.test reports no ip1'
            @($script:Calls) | Should -Contain 'checks'
        }
        It 'asks for no proof when the wait itself signed in with the local admin at the address' {
            $script:WaitAuth = [pscustomobject]@{ BaseUri = 'https://198.51.100.10:9443'; Mode = 'JWT' }
            $script:LiveIp1 = '198.51.100.99'
            $p = New-NamedPlan
            $null = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) }
            @($script:Calls | Where-Object { $_ -like 'signin*' }).Count | Should -Be 0
            @($script:Calls) | Should -Contain 'checks' -Because 'the session is at the address, the one known to be the new VM'
        }
        It 'a row not reached by name is waited for and signed in to where its plan says, as before' {
            $p = New-Plan 'saml.ini'
            $null = Out-Lines { $script:Rows = @(Invoke-UagDeployRow -Plan $p -Context $script:Ctx -SkipChild $true) }
            @($script:Calls)[0] | Should -Be 'wait https://198.51.100.10:9443 saml=True'
            @($script:Calls)[1] | Should -Be 'signin 198.51.100.10'
            @($script:Calls) | Should -Contain 'checks'
        }
    }

    Context 'the plan of a run' {
        BeforeAll {
            $script:NoNet = "function global:Invoke-WebRequest { throw 'no network in a test' }`nfunction global:Invoke-RestMethod { throw 'no network in a test' }"
            $script:DArgs = "-IniFolder '$($script:IniDir)' -UagDeployScript '$($script:Pkg)/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -NoVCenterCheck -NoGuide -ThrottleLimit 1"
            [IO.File]::WriteAllText((Join-Path $script:Work 'saml.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`nuag1-adm.example.test,UAG1,Prod,9443,saml.ini,Y,SAML`n")
            [IO.File]::WriteAllText((Join-Path $script:Work 'local.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG1,Prod,9443,local.ini,Y`n")
            [IO.File]::WriteAllText((Join-Path $script:Work 'address.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode`n198.51.100.10,UAG1,Prod,9443,saml.ini,Y,SAML`n")
        }
        It 'a Deploy dry run names the Fqdn as the place of the verification and says why' {
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/saml.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-saml'" -WorkingDirectory $script:Work
            $flat = $r.Output -replace '\s+', ' '
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $flat | Should -Match 'admin SAML on: the browser login and the verification use the Fqdn of the row \(uag1-adm\.example\.test\)'
            $flat | Should -Match 'the wait for the admin service uses the management address of the INI \(198\.51\.100\.10\)'
            ($r.Lines | Where-Object { $_ -match '^\s*UAG1\s+saml\.ini\s' }) | Should -Match 'uag1-adm\.example\.test\s*$' -Because 'the column VerifyAt of the validation table'
        }
        It 'with admin SAML off the address of the INI stays the place of the verification' {
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/local.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-local'" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 0 -Because $r.Output
            ($r.Output -replace '\s+', ' ') | Should -Not -Match 'use the Fqdn of the row'
            ($r.Lines | Where-Object { $_ -match '^\s*UAG1\s+local\.ini\s' }) | Should -Match '198\.51\.100\.10\s*$'
        }
        It 'an address in the Fqdn column stays an address' {
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoNet -Arguments "-Mode Deploy -Workbook '$($script:Work)/address.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-addr'" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 0 -Because $r.Output
            ($r.Output -replace '\s+', ' ') | Should -Not -Match 'use the Fqdn of the row'
        }
        It 'only -Mode Deploy applies the rule: one place in main, none in a cycle' {
            # 0.11.20: the line ends of the checkout (CRLF on Windows) read as LF.
            $text = [IO.File]::ReadAllText($script:Script) -replace "`r`n", "`n"
            @([regex]::Matches($text, 'Get-UagDeployNameTarget -Plan')).Count | Should -Be 1
            $text | Should -Match ([regex]::Escape("if (`$Mode -eq 'Deploy') {`n                # 0.10.6: an appliance whose INI turns admin SAML on"))
        }
    }
}

Describe 'The question after a sign-in stands on the console while the script waits' {
    BeforeEach {
        $script:Shown = [System.Collections.Generic.List[string]]::new()
        $script:UiPreviewSink = { param($t) $script:Shown.Add([string]$t) }
        $script:UiPreviewWidth = 100
        $script:Interactive = $true; $script:UagNoGuide = $false; $script:UagNoBell = $true; $script:UagBellSink = { }
        $script:UagSignInAskLimit = 10; $script:UagSignInAnswerMinutes = 10
        $script:Timeout = 'SAML authentication was not completed within 5 minutes. Complete the login in the browser window before the timer expires.'
        $script:Q = 'Open the browser login for uag1-adm.example.test again? (yes/no)'
    }
    AfterEach { $script:UiPreviewSink = $null; $script:UiPreviewWidth = 0; $script:UagNoBell = $false; $script:UagBellSink = $null }

    It 'writes the question as the prompt will write it, with no line end, past the console log' {
        $out = Out-Lines { $script:R = Show-UiPromptPreview -Prompt $script:Q }
        $script:R | Should -BeTrue
        @($out).Count | Should -Be 0 -Because 'nothing of the preview goes through Write-Host, so the console log gets the question once, with its answer'
        $script:Shown.Count | Should -Be 1
        $plain = $script:Shown[0] -replace "`e\[[0-9;]*m", ''
        $plain | Should -Be "  $($script:Q): "
        $script:Shown[0] | Should -Not -Match "`n"
    }
    It 'takes the question away again with blanks over its whole length' {
        $null = Show-UiPromptPreview -Prompt $script:Q -Hide
        $script:Shown[0] | Should -Be ("`r" + (' ' * ("  $($script:Q): ").Length) + "`r")
    }
    It 'shows nothing where there is no window, or where the line would wrap' {
        $script:UiPreviewWidth = -1
        (Test-UiPromptPreview -Prompt $script:Q) | Should -BeFalse
        (Show-UiPromptPreview -Prompt $script:Q) | Should -BeFalse
        $script:UiPreviewWidth = ("  $($script:Q): ").Length
        (Test-UiPromptPreview -Prompt $script:Q) | Should -BeFalse -Because 'a line as wide as the window wraps'
        $script:UiPreviewWidth = ("  $($script:Q): ").Length + 1
        (Test-UiPromptPreview -Prompt $script:Q) | Should -BeTrue
        $script:Shown.Count | Should -Be 0
    }

    Context 'the wait for the first key' {
        BeforeEach {
            $script:Keys = 0; $script:KeyAt = 45; $script:Hook = 0
            function Test-UagConsoleKeys { return $true }
            function Test-UagKeyWaiting { $script:Keys++; return ($script:Keys -gt $script:KeyAt) }
            function Start-Sleep { param([int]$Milliseconds, [int]$Seconds) }
            function Invoke-UagBetweenPolls { $script:Hook++; $script:Shown.Add('<hook>') }
        }
        It 'shows the question at once, takes it away around the hook and before the answer is read' {
            (Wait-UagAnswerKey -Preview $script:Q) | Should -BeTrue
            $hide = "`r" + (' ' * ("  $($script:Q): ").Length) + "`r"
            $seq = @($script:Shown | ForEach-Object { if ($_ -eq '<hook>') { 'hook' } elseif ($_ -eq $hide) { 'hide' } else { 'show' } })
            $seq | Should -Be @('show', 'hide', 'hook', 'show', 'hide', 'hook', 'show', 'hide') -Because 'two hooks in 45 polls of half a second, then the key'
            $script:Hook | Should -Be 2
        }
        It 'takes the question away when the time runs out with no key' {
            $script:KeyAt = [int]::MaxValue
            function Invoke-UagBetweenPolls { }
            (Wait-UagAnswerKey -Preview $script:Q -TimeoutSeconds 1 -HookSeconds 0 -BellSeconds 0) | Should -BeFalse
            $script:Shown[0] | Should -Match 'Open the browser login'
            $script:Shown[$script:Shown.Count - 1] | Should -Be ("`r" + (' ' * ("  $($script:Q): ").Length) + "`r")
        }
        It 'without a preview it waits as before and writes nothing' {
            (Wait-UagAnswerKey) | Should -BeTrue
            @($script:Shown | Where-Object { $_ -ne '<hook>' }).Count | Should -Be 0
        }
    }

    Context 'the question of a sign-in' {
        BeforeEach {
            $script:Preview = $null; $script:Asked = [System.Collections.Generic.List[string]]::new()
            function Test-UagConsoleKeys { return $true }
            function Wait-UagAnswerKey { param([int]$HookSeconds, [int]$BellSeconds, [int]$TimeoutSeconds, [string]$Preview) $script:Preview = $Preview; return $true }
            function Read-UiYesNo { param([string]$Prompt, [bool]$Default, [switch]$Explicit) $script:Asked.Add($Prompt); return $true }
        }
        It 'hands the question to the wait and no longer says it shows at the first key' {
            $text = Flat (Out-Lines { $script:R = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' })
            $script:R | Should -BeTrue
            $script:Preview | Should -Be $script:Q
            $text | Should -Match 'Type yes to open it again, or no, then press Enter\. With no key within 10 minute\(s\)'
            $text | Should -Not -Match 'shows at the first key'
            $script:Asked[0] | Should -Be 'Open the browser login for uag1-adm.example.test again?' -Because 'the prompt read is the question shown'
        }
        It 'keeps the words of 0.10.5 where the question cannot be shown ahead' {
            $script:UiPreviewWidth = -1
            $text = Flat (Out-Lines { $null = Test-UagSignInAgain -Message $script:Timeout -HostName 'uag1-adm.example.test' })
            $script:Preview | Should -Be ''
            $text | Should -Match 'then press Enter \(the question shows at the first key\)\.'
        }
    }
}
