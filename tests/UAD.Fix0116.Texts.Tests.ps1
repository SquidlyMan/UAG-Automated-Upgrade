# UAG-Automated-Deploy.ps1 0.11.6. The help and the notes say what the code does, the Credentials section of an apply with
# -OvfToolPrompts names no launch copy, a blank Environment cell reads
# Default, a resume takes back the sheet, the output folder, -AllowNewest and
# the names of the vault secrets, and an Export walk asks whether the export
# becomes the baseline (the walk itself is in UAD.Guide.Tests.ps1). Pinned
# too: a resume continues the rows of its own run and no other, another sheet
# is refused, a vault secret of the run this computer cannot read is asked for
# on a console and an error with nobody to ask, a resume with -NoVCenterCheck
# and no child left takes no vCenter credential, the baseline question takes
# the whole word, the texts of a vault which failed, the note on an unused
# -CutoverWaitSeconds and the names of the switches. Stubs stand in for every
# web cmdlet, for the vault and for the deployment package; nothing reaches a
# network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0116-texts-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = Resolve-TestRealPath -Path $script:Work
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function Sec([string]$s) { return (ConvertTo-SecureString $s -AsPlainText -Force) }
    # The stub prelude of the end-to-end tests, taken from their file as UAD.Fix0101.Main.Tests.ps1 takes it.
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
    # The passwords of the prelude; the name is not $script:PwD, which reads as the automatic $PWD
    # (tests/UAD.Fix0116.Names.Tests.ps1 says what follows from it).
    $script:PwLines = '$root =ConvertTo-SecureString "Root1234!" -AsPlainText -Force; $admin = ConvertTo-SecureString "Sup3rSecretPw!" -AsPlainText -Force; $vc = [pscredential]::new("administrator@vsphere.local", (ConvertTo-SecureString "VcPw1234!" -AsPlainText -Force))'
    # A vault of the stub (SecretManagement is not needed: a Get-Secret command is what the script
    # looks for). Every read is noted in a file by the name of the secret, never by its value.
    $script:VaultReads = Join-Path $script:Work 'vault-reads.txt'
    $vault = "function global:Get-Secret { param([string]`$Name, `$ErrorAction) [IO.File]::AppendAllText('$($script:VaultReads)', `"`$Name`n`"); if (`$Name -like '*admin*') { return `$global:Cred }; return (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) }"
    $script:Vault = $vault
    # A vault of another computer: it holds none of the secrets (every read is noted with FAIL:).
    $script:NoVaultPrelude = $script:BasePrelude + "`n`$global:FakePkg = ''`n" + $script:PwLines + "`nfunction global:Get-Secret { param([string]`$Name, `$ErrorAction) [IO.File]::AppendAllText('$($script:VaultReads)', `"FAIL:`$Name`n`"); throw 'no such secret in the vault' }`n"
    # One row of a run set back (a resume then has it to do): the state word and the result of one step.
    function Set-RowState([string]$Run, [string]$Name, [string]$State, [string]$Step, [string]$Result) {
        $p = Join-Path $Run 'state' "$Name.json"
        $st = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $st.state = $State
        if ($Step) { $st.steps.$Step.result = $Result }
        [IO.File]::WriteAllText($p, ($st | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    }
    # One stand-in package per run which deploys: a VM the stand-in deployed counts as existing
    # in the stub vCenter for every later run on the same package (its log-<name>.txt).
    function New-E2EPkg([string]$Name) {
        $p = Join-Path $script:Work $Name
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $p -Recurse
        [IO.File]::WriteAllText((Join-Path $p 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        return $p
    }
    function Get-E2EPrelude([string]$Pkg) { return $script:BasePrelude + "`n`$global:FakePkg = '$Pkg'`n" + $script:PwLines + "`n" + $script:Vault + "`n" }
    function Get-DArgs([string]$Pkg) { return "-IniFolder '$($script:IniDir)' -UagDeployScript '$Pkg/uagdeploy.ps1' -PackageRelease 26.09 -NoAddressProbe -ThrottleLimit 1" }
    $script:Pkg = New-E2EPkg 'pkg'
    $script:Prelude = Get-E2EPrelude $script:Pkg
    $script:IniDir = Join-Path $script:Work 'ini'; $null = New-Item -ItemType Directory -Path $script:IniDir -Force
    $full = "[General]`nname=%NAME%`nsource=./euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova`ntarget=vi://administrator%40vsphere.local@vcenter.example.test/DC1/host/Cluster1`nds=Datastore1`ndeploymentOption=twonic`nnetInternet=DMZ-Internet`nnetManagementNetwork=DMZ-Mgmt`nip0=%IP0%`nnetmask0=255.255.255.0`nip1=%IP1%`nnetmask1=255.255.255.0`ndefaultGateway=192.0.2.1`nuagName=UAG3`nsshEnabled=true`nquiesceMode=false`n`n[Horizon]`nproxyDestinationUrl=https://cs.example.test`n"
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'newA.ini'), $full.Replace('%NAME%', 'UAGANEW').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'newQ.ini'), $full.Replace('%NAME%', 'UAGQNEW').Replace('%IP0%', '192.0.2.31').Replace('%IP1%', '198.51.100.31').Replace('quiesceMode=false', 'quiesceMode=true'))
    # The new VM of the stub vCenter (UAG3DEPLOY, vm-77) at the address the stub answers as an appliance.
    [IO.File]::WriteAllText((Join-Path $script:IniDir 'newD.ini'), $full.Replace('%NAME%', 'UAG3DEPLOY').Replace('%IP0%', '192.0.2.30').Replace('%IP1%', '198.51.100.30'))
    [IO.File]::WriteAllText((Join-Path $script:Work 'complete.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newA.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'quiet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newA.ini,Y`nuag6.example.test,UAG6,Prod,9443,newQ.ini,Y`n")
    [IO.File]::WriteAllText((Join-Path $script:Work 'deploy-d.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,newD.ini,Y`n")
    $script:DArgs = Get-DArgs $script:Pkg
    $script:HelpRun = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
    $script:HelpFlat = Flat $script:HelpRun.Lines
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'The help says what the code does' {
    It 'prints within 78 columns' {
        $script:HelpRun.ExitCode | Should -Be 0
        @($script:HelpRun.Lines | Where-Object { $_.Length -gt 78 }) | Should -BeNullOrEmpty
    }
    It '-NoIni leaves out the Admin UI record, never the deployable INI' {
        $script:HelpFlat | Should -Match "-NoIni Export: leave out the record of the appliance's own Admin UI INI \(<Name>\.adminui-export\.ini, read through \?format=INI\)\. The JSON, the deployable INI and its side files are written all the same"
        $script:HelpFlat | Should -Match "the appliance's own Admin UI INI as a record \(-NoIni leaves the record out\)\. Never a private key or PFX\."
        $script:HelpFlat | Should -Not -Match 'save the JSON only'
    }
    It '-ExpectRelease replaces the release of the INI for every row' {
        $script:HelpFlat | Should -Match '-ExpectRelease <YY\.MM\[\.P\]> Verify, Deploy and Cycle: the release every selected appliance must report, in place of the release of the OVA its INI names'
        $script:HelpFlat | Should -Match 'or -ExpectRelease, which replaces it for every row'
        $script:HelpFlat | Should -Not -Match 'when its INI names none'
    }
    It 'a blank Environment cell reads Default' {
        $script:HelpFlat | Should -Match '-Environment <names> Only rows whose Environment is listed, without regard to letter case; a blank Environment cell reads Default, so -Environment Default selects it\.'
        $script:HelpFlat | Should -Match 'Environment: folder and filter; a blank cell reads Default\.'
    }
    It '-NoPlacementDiscovery reads no placement; the source still comes from -OvaPath or the OVA question' {
        $script:HelpFlat | Should -Match '-NoPlacementDiscovery Deploy and Cycle: no placement read from vCenter, so no target, ds, VM folder or network key is filled'
        $script:HelpFlat | Should -Match '-NoPlacementDiscovery turns the placement off: no target, ds, VM folder or network key is read from vCenter'
        $script:HelpFlat | Should -Match 'The source is no part of the placement: -OvaPath still sets it, and a row without one is asked for the OVA on a console; with no console, or with -NoGuide, a missing source is an error\.'
        $script:HelpFlat | Should -Match 'a missing network key stays as the INI has it \(Cycle -InPlace: an error\)' -Because 'UAD.VcCredential.Tests.ps1 pins it'
        $script:HelpFlat | Should -Match 'a missing network key is left to the INI as it is side by side and is an error in place' -Because 'UAD.VcCredential.Tests.ps1 pins it'
        $script:HelpFlat | Should -Not -Match 'never fill a missing vSphere key|turns the fills off|a missing source, target or ds'
    }
    It '-VCenterCredential with -NoVCenterCheck serves the launch copy alone in Deploy and Cycle' {
        $script:HelpFlat | Should -Match 'With -NoVCenterCheck, Verify ignores it, and Deploy and Cycle use it only for the launch copies of the children still to run \(a resume with no child left needs none\)\.'
    }
    It '-StayQuiesced on a row booting in service, -CutoverWaitSeconds with -StayQuiesced' {
        $script:HelpFlat | Should -Match '-StayQuiesced Deploy: leave the appliances quiesced after their verification, with no question\. An appliance whose INI sets no quiesceMode=true is in service from its first boot all the same\.'
        $script:HelpFlat | Should -Match '-StayQuiesced leaves the appliances quiesced; one whose INI sets no quiesceMode=true is in service from its first boot, with the switch or without it\.'
        $script:HelpFlat | Should -Match '-CutoverWaitSeconds <n> Cycle, and Deploy with -IntoService or a yes at its one question: .* Deploy with -StayQuiesced ignores it, and so does a Deploy with neither switch when its one question is not asked \(no console, -NoGuide, or no row booting quiesced\)\.'
    }
    It 'what a resume takes back, and what it never does' {
        $script:HelpFlat | Should -Match 'Since 0\.10\.1 every parameter the manifest recorded comes back' -Because 'UAD.Fix0101.Main.Tests.ps1 pins it'
        $script:HelpFlat | Should -Match 'since 0\.11\.6, the sheet of the workbook, the output folder of Deploy and Cycle, -AllowNewest and the names of the vault secrets'
        $script:HelpFlat | Should -Match '-Apply, -Force and -NoGuide are given again: a resume on a console may answer the questions its run had nobody for, and each run is confirmed on its own\.'
        $script:HelpFlat | Should -Match 'or read from the vault the run named \(0\.10\.4: .*; since 0\.11\.6 Export, Verify and Import read the local admin only for a row still to do\)\. A vault secret of the run this computer cannot read is named in a note and asked for on a console instead; with nobody to ask \(no console, or -NoGuide\) the resume stops, or the row whose sign-in needs it fails, and the text names the vault parameter to give again\.'
        $script:HelpFlat | Should -Not -Match 'stops the resume and names the parameter to give instead' -Because 'a console is asked'
        $script:HelpFlat | Should -Match 'Never taken back: -Apply, -Force and -NoGuide \(a resume on a console may answer the questions its run had nobody for, and each run is confirmed on its own\), the passwords and the credentials\.'
        foreach ($p in '-WorksheetName <n> Sheet to read\. Default: UAGs\. Recorded in the manifest: -Resume reads the same sheet and refuses another one \(letter case aside\)\.',
                       '-OutputRoot <folder> Root of the runs folder\. Default: ~/UAG-Automation\. Recorded in the manifest when given',
                       '-SecretName <name> A PSCredential from a SecretManagement vault\. Recorded in the manifest by its name once the secret was read, never the secret: -Resume reads the same secret where a row still needs it, from a run folder restricted to the current user',
                       '-RootSecretName, -AdminSecretName <name> .* Recorded in the manifest by their names, never the secrets',
                       '-AllowNewest Import with -JsonFolder: .* Recorded in the manifest: -Resume takes the newest too\.') { $script:HelpFlat | Should -Match $p }
    }
    It '-NoAddressProbe names the probe after the old VM is off' {
        $script:HelpFlat | Should -Match '-NoAddressProbe Deploy and Cycle: no ICMP or TCP probe of the INI addresses\. Cycle -InPlace: also no probe after the old VM is off'
        $script:HelpFlat | Should -Match 'its addresses are probed free \(unless -NoAddressProbe\)'
    }
    It 'the walk asks for the baseline of an Export, and nothing about the browser or the way into service' {
        $script:HelpFlat | Should -Match 'the output folder; for Export whether the export becomes the baseline of each appliance \(yes/no: only the whole word yes keeps it\); for Import the source'
        $script:HelpFlat | Should -Not -Match '\(Enter: no\)' -Because 'the whole word yes'
        $script:HelpFlat | Should -Match 'The walk asks nothing about the browser of the sign-ins \(one browser for the whole run is opt-in: -SharedBrowserProfile\) or about the way into service of a Deploy'
    }
}

Describe 'Select-UagRows: a blank Environment cell reads Default' {
    It 'is selected by -Environment Default in any letter case, left out by another with its reason; the cell is not written' {
        $rows = @(
            [pscustomobject]@{ Line = 2; Fqdn = 'a.example.test'; Name = 'A'; Environment = ''; IniFile = ''; Enabled = 'Y'; HasEnabled = $true }
            [pscustomobject]@{ Line = 3; Fqdn = 'b.example.test'; Name = 'B'; Environment = 'Prod'; IniFile = ''; Enabled = 'Y'; HasEnabled = $true }
            [pscustomobject]@{ Line = 4; Fqdn = 'c.example.test'; Name = 'C'; Environment = 'Default'; IniFile = ''; Enabled = 'Y'; HasEnabled = $true })
        @((Select-UagRows -Rows $rows -Environment 'Default' -Quiet).Selected | ForEach-Object Name) | Should -Be @('A', 'C')
        @((Select-UagRows -Rows $rows -Environment 'default' -Quiet).Selected | ForEach-Object Name) | Should -Be @('A', 'C')
        @((Select-UagRows -Rows $rows -Environment 'PROD', 'Default' -Quiet).Selected | ForEach-Object Name) | Should -Be @('A', 'B', 'C')
        $s = Select-UagRows -Rows $rows -Environment 'Prod' -Quiet
        @($s.Selected | ForEach-Object Name) | Should -Be @('B')
        @($s.LeftOut | ForEach-Object Reason) | Should -Be @('Environment blank (read as Default) not in -Environment', "Environment 'Default' not in -Environment")
        $rows[0].Environment | Should -Be '' -Because 'the selection reads the cell; main sets it for the run'
        @((Select-UagRows -Rows $rows -Quiet).Selected).Count | Should -Be 3 -Because 'without -Environment nothing is filtered'
    }
    It 'a run with -Environment Default selects the row whose cell is blank' {
        [IO.File]::WriteAllText((Join-Path $script:Work 'blank-env.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,,9443,newA.ini,Y`nuag6.example.test,UAG6,Prod,9443,newQ.ini,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/blank-env.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g4' -VCenterCredential `$vc -Environment Default" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $f = Flat $r.Lines
        $f | Should -Match "row 3 \[UAG6\]: Environment 'Prod' not in -Environment"
        $f | Should -Match 'Validation passed for 1 INI file\(s\)'
        $f | Should -Match 'UAGANEW'
    }
}

Describe 'The notes of -NoVCenterCheck with a vCenter credential' {
    It 'Deploy and Cycle: the credential still serves the launch copy, unless -OvfToolPrompts; Verify keeps its note' {
        foreach ($m in 'Deploy', 'Cycle') {
            $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode $m -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g6' -NoVCenterCheck -VCenterCredential `$vc -Only NOPE" -WorkingDirectory $script:Work
            $r.ExitCode | Should -Be 2 -Because "$m`n$($r.Output)"
            $f = Flat $r.Lines
            $f | Should -Match '\[note\] -VCenterCredential with -NoVCenterCheck: the script makes no vCenter call \(no VM-name lookup, no placement, no check 1\); the credential serves only the children still to run, through the launch copy of each INI whose target carries no vCenter password\.' -Because "$m`n$($r.Output)"
            $f | Should -Not -Match 'the credential still gives ovftool its vCenter password' -Because 'no use is claimed for a resume with nothing left to launch'
            $f | Should -Not -Match 'skips the lookup and check 1'
            $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode $m -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g6' -NoVCenterCheck -OvfToolPrompts -VCenterCredential `$vc -Only NOPE" -WorkingDirectory $script:Work
            $f2 = Flat $r2.Lines
            $f2 | Should -Match '\[ignored\] -VCenterCredential: -NoVCenterCheck makes no vCenter call, and -OvfToolPrompts leaves the vCenter password to ovftool\.'
            $f2 | Should -Not -Match '\[note\] -VCenterCredential with -NoVCenterCheck'
        }
        $rv = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Verify -Workbook '$($script:Work)/complete.csv' -OutputRoot '$($script:Work)/out-g6' -NoVCenterCheck -VCenterCredential `$vc -Credential `$global:Cred -ThrottleLimit 1 -Only NOPE" -WorkingDirectory $script:Work
        (Flat $rv.Lines) | Should -Match '\[ignored\] -VCenterCredential: -NoVCenterCheck skips check 1, the one vCenter call of Verify\.'
    }
    It 'pins what the note says: the launch copy takes the credential under -NoVCenterCheck, and none with -OvfToolPrompts' {
        $c = [pscredential]::new('administrator@vsphere.local', (Sec 'VcPw1234!'))
        $plan = [pscustomobject]@{ TargetInfo = [pscustomobject]@{ HostName = 'vcenter.example.test'; Port = 443; HasPassword = $false; User = 'administrator%40vsphere.local' } }
        (Get-UagLaunchCredential -Plan $plan -Context @{ NoVCenterCheck = $true; VcCred = $c }).UserName | Should -Be 'administrator@vsphere.local'
        Get-UagLaunchCredential -Plan $plan -Context @{ NoVCenterCheck = $true; OvfToolPrompts = $true; VcCred = $c } | Should -BeNullOrEmpty
        (Get-UagCheckVCenter -Plan $plan -Context @{ NoVCenterCheck = $true; VcCred = $c }) | Should -BeNullOrEmpty -Because 'no check 1 with -NoVCenterCheck'
    }
}

Describe 'The Credentials section of an apply with -OvfToolPrompts' {
    It 'names the credential for the script''s own vCenter calls and no launch copy; the child gets a target with no password' {
        $out = Join-Path $script:Work 'out-g6b'; $pkg = New-E2EPkg 'pkg-g6b'
        $r = Invoke-ScriptOnConsole -Prelude (Get-E2EPrelude $pkg) -Arguments "-Mode Deploy -Workbook '$($script:Work)/deploy-d.csv' $(Get-DArgs $pkg) -OutputRoot '$out' -VCenterCredential `$vc -OvfToolPrompts -RootPassword `$root -AdminPassword `$admin -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -Apply" `
                -Answers @('DEPLOY 1') -WorkingDirectory $script:Work
        $r.Flat | Should -Match "Type 'DEPLOY 1' to continue" -Because $r.Output
        $r.Flat | Should -Match 'vCenter credential captured once, for the script''s own vCenter calls; ovftool asks for the vCenter password in this console \(-OvfToolPrompts\)\.' -Because $r.Output
        $r.Flat | Should -Not -Match 'vCenter password captured once; it reaches ovftool through a launch copy'
        $r.Flat | Should -Match 'FAKE uagdeploy: targetHasPassword=False' -Because 'no launch copy carries the vCenter password'
        $r.Output | Should -Not -Match 'VcPw1234'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
}

Describe 'The plan of a Deploy with -StayQuiesced and -CutoverWaitSeconds' {
    It 'no row boots quiesced: the switch changes nothing and says so; the window is ignored with the reason' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g10' -VCenterCredential `$vc -StayQuiesced -CutoverWaitSeconds 60" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $f = Flat $r.Lines
        $f | Should -Match '-StayQuiesced: no row boots quiesced \(no quiesceMode=true in the INIs, the override columns included\), so the switch changes nothing: each appliance is in service from its first boot\.'
        $f | Should -Match '\[ignored\] -CutoverWaitSeconds: -StayQuiesced puts no appliance into service\.'
        $f | Should -Not -Match 'quiesceMode=true rows boot quiesced'
    }
    It 'some rows boot quiesced: the plan names the rows in service from the first boot' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/quiet.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g10b' -VCenterCredential `$vc -StayQuiesced" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $f = Flat $r.Lines
        $f | Should -Match 'then each stays quiesced, out of service \(-StayQuiesced\)'
        $f | Should -Match '-StayQuiesced keeps quiesced only the rows which boot quiesced\. In service from the first boot \(no quiesceMode=true in the INI, the override columns included\): UAG5\.'
        $f | Should -Not -Match '\[ignored\] -CutoverWaitSeconds' -Because 'the window was not given'
    }
    It 'with -IntoService the window is used and nothing is noted; with neither switch and no console the plan says the window is unused' {
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/quiet.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g16' -VCenterCredential `$vc -CutoverWaitSeconds 60 -IntoService" -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        (Flat $r.Lines) | Should -Not -Match '\[ignored\] -CutoverWaitSeconds'
        (Flat $r.Lines) | Should -Not -Match '-StayQuiesced: no row boots|-StayQuiesced keeps quiesced only'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/quiet.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-g16' -VCenterCredential `$vc -CutoverWaitSeconds 60" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f2 = Flat $r2.Lines
        $f2 | Should -Match '\[ignored\] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run \(this session has no console to ask at, so the one question of an apply is not asked\)\.'
        $f2 | Should -Not -Match '-StayQuiesced: no row boots|-StayQuiesced keeps quiesced only'
        ([regex]::Matches($f2, '\[ignored\] -CutoverWaitSeconds')).Count | Should -Be 1
    }
}

Describe 'The resume record of 0.11.6' {
    It 'takes back the six by the table, each in its modes, never one given again or a name whose secret is given' {
        $rec = [pscustomobject]@{ WorksheetName = 'Fleet'; OutputRoot = $script:Work; AllowNewest = $true; SecretName = 'uag-admin'; RootSecretName = 'uag-root'; AdminSecretName = 'uag-newadmin' }
        $names = { param([string]$m, [string[]]$b = @()) @(Get-UagResumeRestore -Mode $m -Recorded $rec -Bound $b -Current @{ WorksheetName = 'UAGs' } | ForEach-Object Name) }
        & $names 'Import' | Should -Be @('WorksheetName', 'AllowNewest', 'SecretName')
        & $names 'Export' | Should -Be @('WorksheetName', 'SecretName')
        & $names 'Verify' | Should -Be @('WorksheetName', 'SecretName')
        & $names 'Deploy' | Should -Be @('WorksheetName', 'OutputRoot', 'RootSecretName', 'AdminSecretName') -Because 'Deploy ignores -SecretName'
        & $names 'Cycle' | Should -Be @('WorksheetName', 'OutputRoot', 'SecretName', 'RootSecretName', 'AdminSecretName')
        & $names 'Cycle' @('Credential', 'RootPassword', 'AdminPassword') | Should -Be @('WorksheetName', 'OutputRoot') -Because 'a credential or a password given again wins over the vault name of the run'
        & $names 'Cycle' @('-WorksheetName', 'OutputRoot') | Should -Be @('SecretName', 'RootSecretName', 'AdminSecretName')
        $sn = @(Get-UagResumeRestore -Mode 'Cycle' -Recorded $rec) | Where-Object Name -eq 'SecretName'
        $sn.Shown | Should -Be '-SecretName (name hidden)'
        $sn.Value | Should -Be 'uag-admin'
        (@(Get-UagResumeRestore -Mode 'Import' -Recorded $rec) | Where-Object Name -eq 'AllowNewest').Value | Should -BeOfType [switch]
    }
    It 'leaves out an output folder not on this machine, the default sheet, and everything of a run folder written before 0.11.6' {
        $gone = Join-Path $script:Work 'no-such-root'
        @(Get-UagResumeRestore -Mode 'Deploy' -Recorded ([pscustomobject]@{ OutputRoot = $gone; WorksheetName = 'UAGs' }) -Current @{ WorksheetName = 'UAGs' }).Count | Should -Be 0
        @(Get-UagResumeRestore -Mode 'Cycle' -Recorded ([pscustomobject]@{ InPlace = $false; TimeoutSec = 120 }) -Current @{ TimeoutSec = 120 }).Count | Should -Be 0 -Because 'a manifest of 0.11.5 holds none of the six'
        @(Get-UagResumeRestore -Mode 'Export' -Recorded ([pscustomobject]@{ WorksheetName = ''; SecretName = ''; OutputRoot = '' })).Count | Should -Be 0 -Because 'an empty text is no value'
    }
    It 'never lists -Apply, -Force, -NoGuide or a credential in the table' {
        $n = @($script:UagResumeParameters | ForEach-Object { [string]$_.N })
        foreach ($x in 'Apply', 'Force', 'NoGuide', 'Guide', 'Credential', 'RootPassword', 'AdminPassword', 'UemPassword', 'VCenterCredential', 'VCenterCredentialByHost') { $n | Should -Not -Contain $x }
        foreach ($x in 'WorksheetName', 'OutputRoot', 'AllowNewest', 'SecretName', 'RootSecretName', 'AdminSecretName') { $n | Should -Contain $x }
    }
    It 'an Export records the six; its resume reads the vault named for a row still to do, with no console and no credential given, and nothing when every row is done' {
        $out = Join-Path $script:Work 'out-g12'
        if (Test-Path $script:VaultReads) { Remove-Item -LiteralPath $script:VaultReads -Force }
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/complete.csv' -OutputRoot '$out' -SecretName vault-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $raw = Get-Content (Join-Path $run 'manifest.json') -Raw
        $m = $raw | ConvertFrom-Json
        $m.parameters.SecretName | Should -Be 'vault-admin'
        $m.parameters.WorksheetName | Should -Be '' -Because 'a .csv has no sheet'
        $m.parameters.OutputRoot | Should -Be ([IO.Path]::GetFullPath($out))
        $m.parameters.AllowNewest | Should -BeFalse
        $m.parameters.RootSecretName | Should -Be ''; $m.parameters.AdminSecretName | Should -Be ''
        $raw | Should -Not -Match 'Sup3rSecretPw' -Because 'a vault name is recorded, never the secret'
        # The export of the row set back: the resume has a row to do, which needs the credential.
        Set-RowState $run 'UAG5' 'failed' 'export' 'failed'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
        (Flat $r2.Lines) | Should -Not -Match '-OutputRoot' -Because 'an Export resume writes into its own run folder and reads no other'
        (Flat $r2.Lines) | Should -Not -Match 'No credential: pass -Credential or -SecretName'
        @(Get-Content -LiteralPath $script:VaultReads) | Should -Be @('vault-admin', 'vault-admin') -Because 'the run and its resume each read the secret once'
        # Every row done (credentials by need in Export, Verify and Import): no secret is read.
        $r2b = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $script:Work
        $r2b.ExitCode | Should -Be 0 -Because $r2b.Output
        (Flat $r2b.Lines) | Should -Match '\[resume\] UAG5: exported earlier in this run, files present; skipped'
        @(Get-Content -LiteralPath $script:VaultReads).Count | Should -Be 2 -Because 'no row of the resume needs the credential'
        Set-RowState $run 'UAG5' 'failed' 'export' 'failed'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -NoGuide -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        (Flat $r3.Lines) | Should -Not -Match '-SecretName (vault-admin|\(name hidden\))' -Because 'a credential given wins over the vault name of the run'
        @(Get-Content -LiteralPath $script:VaultReads).Count | Should -Be 2 -Because 'the vault is not read when a credential is given'
        # A computer whose vault does not hold the secret, and nobody to ask: an error naming -SecretName and the console.
        Set-RowState $run 'UAG5' 'failed' 'export' 'failed'
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:NoVaultPrelude -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 1 -Because $r4.Output
        (Flat $r4.Lines) | Should -Match "the secret \(name hidden\) named in the manifest of the run being resumed \(-SecretName\) cannot be read on this computer \(no such secret in the vault\), and nobody can be asked for the credential here \(no console, or -NoGuide\)\. Give -SecretName again with a secret this computer can read, or run the resume on a console without -NoGuide, where the credential is asked for \(a script passes -Credential\)\."
        # A vault name a credential given beside it won over is not in effect, so it is not recorded.
        $out2 = Join-Path $script:Work 'out-g12c'
        $r5 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/complete.csv' -OutputRoot '$out2' -Credential `$global:Cred -SecretName vault-other -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r5.ExitCode | Should -Be 0 -Because $r5.Output
        (Flat $r5.Lines) | Should -Match '\[ignored\] -SecretName: -Credential was given and wins\.'
        $run2 = (Get-ChildItem (Join-Path $out2 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run2 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be ''
    }
    It 'the resume on a computer whose vault lacks the secret: on a console one note and the question of 0.11.5; with -NoGuide the error, nothing asked' {
        # An Export run of its own, its vault name in the manifest (the test read the
        # run folder the test above left, so it failed with it, and when run alone).
        $out = Join-Path $script:Work 'out-g12n'
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/complete.csv' -OutputRoot '$out' -SecretName vault-admin -ThrottleLimit 1 -NoGuide" -WorkingDirectory $script:Work
        $r0.ExitCode | Should -Be 0 -Because $r0.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'vault-admin'
        Set-RowState $run 'UAG5' 'failed' 'export' 'failed'
        $c = Invoke-ScriptOnConsole -Prelude $script:NoVaultPrelude -Arguments "-Resume '$run' -ThrottleLimit 1" -Answers @('admin', 'SECURE:Sup3rSecretPw!') -WorkingDirectory $script:Work
        $c.ExitCode | Should -Be 0 -Because $c.Output
        $c.Flat | Should -Match "\[note\] the secret \(name hidden\) named in the manifest of the run being resumed \(-SecretName\) cannot be read on this computer \(no such secret in the vault\); the credential is asked for instead\."
        $c.Flat | Should -Match 'UAG local admin \(used for every selected appliance\)'
        $c.Flat.IndexOf('cannot be read on this computer') | Should -BeLessThan $c.Flat.IndexOf('UAG local admin (used for every selected appliance)')
        $c.Output | Should -Match 'ANSWERS-LEFT: 0'
        $c.Output | Should -Not -Match 'Sup3rSecretPw'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'exported'
        Set-RowState $run 'UAG5' 'failed' 'export' 'failed'
        $c2 = Invoke-ScriptOnConsole -Prelude $script:NoVaultPrelude -Arguments "-Resume '$run' -ThrottleLimit 1 -NoGuide" -Answers @('admin', 'SECURE:Sup3rSecretPw!') -WorkingDirectory $script:Work
        $c2.ExitCode | Should -Be 1 -Because $c2.Output
        $c2.Flat | Should -Match 'nobody can be asked for the credential here \(no console, or -NoGuide\)\. Give -SecretName again with a secret this computer can read, or run the resume on a console without -NoGuide'
        $c2.Output | Should -Match 'ANSWERS-LEFT: 2' -Because 'nothing is asked under -NoGuide'
        foreach ($f in (Get-ChildItem $run -Recurse -File)) { (Select-String -Path $f.FullName -Pattern 'Sup3rSecretPw' -SimpleMatch -Quiet) | Should -BeFalse -Because $f.FullName }
    }
    It 'a Deploy records the vault names and the output folder; its resume takes them back and reads no vault for a row already verified' {
        $out = Join-Path $script:Work 'out-g12d'; $pkg = New-E2EPkg 'pkg-g12d'
        if (Test-Path $script:VaultReads) { Remove-Item -LiteralPath $script:VaultReads -Force }
        $a = "-Mode Deploy -Workbook '$($script:Work)/deploy-d.csv' $(Get-DArgs $pkg) -OutputRoot '$out' -VCenterCredential `$vc -RootSecretName vault-root -AdminSecretName vault-admin -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments $a -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        @(Get-Content -LiteralPath $script:VaultReads) | Should -Be @('vault-root', 'vault-admin') -Because 'a fresh run reads both secrets of its deployment'
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $raw = Get-Content (Join-Path $run 'manifest.json') -Raw
        $m = $raw | ConvertFrom-Json
        $m.parameters.RootSecretName | Should -Be 'vault-root'; $m.parameters.AdminSecretName | Should -Be 'vault-admin'
        $m.parameters.OutputRoot | Should -Be ([IO.Path]::GetFullPath($out))
        $raw | Should -Not -Match 'Sup3rSecretPw|Root1234' -Because 'the names are recorded, never the secrets'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "-Resume '$run' -Apply -Force" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        # The path is printed whole, in quotes when it holds a blank: the pattern allows both.
        $f | Should -Match ('\[resume\] from the run, not given again: .*-OutputRoot .*?out-g12d''?, -RootSecretName \(name hidden\), -AdminSecretName \(name hidden\)')
        $f | Should -Match 'No deployment is left in this run: no root, admin or UEM password was asked for\.'
        @(Get-Content -LiteralPath $script:VaultReads).Count | Should -Be 2 -Because 'no row of the resume needs a secret: a vault name taken back creates no need'
        $r2.Output | Should -Not -Match 'Sup3rSecretPw|Root1234'
    }
    It 'a resume reads the sheet of its run; another sheet given is refused before anything is done, the same in another letter case is not' -Skip:(-not (Get-Module -ListAvailable ImportExcel)) {
        $x = Join-Path $script:Work 'two-sheets.xlsx'
        Import-Module ImportExcel
        [pscustomobject]@{ Fqdn = 'uag1-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' } | Export-Excel -Path $x -WorksheetName 'Fleet'
        @([pscustomobject]@{ Fqdn = 'uag1-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' }
          [pscustomobject]@{ Fqdn = 'uag2-adm.example.test'; Name = 'UAG6'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' }) | Export-Excel -Path $x -WorksheetName 'UAGs'
        $out = Join-Path $script:Work 'out-g12x'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$x' -WorksheetName Fleet -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.WorksheetName | Should -Be 'Fleet'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-WorksheetName Fleet'
        (Flat $r2.Lines) | Should -Not -Match 'UAG6' -Because 'the sheet UAGs, with its second row, is not read'
        # Another sheet given on the resume had its rows join the run.
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -WorksheetName UAGs -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 1 -Because $r3.Output
        (Flat $r3.Lines) | Should -Match "-WorksheetName 'UAGs' is not the sheet of the run being resumed \('Fleet'\)\. A resume reads the rows of its own sheet: leave -WorksheetName out, or start a new run\. Nothing was done\."
        (Flat $r3.Lines) | Should -Not -Match '\[1/1\] UAG6|\[note\] -WorksheetName'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json') -Because 'no state file is written for a row of another sheet'
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -WorksheetName fleet -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r4.ExitCode | Should -Be 0 -Because $r4.Output
        (Flat $r4.Lines) | Should -Not -Match 'is not the sheet of the run being resumed' -Because 'a sheet name compares without regard to letter case, as Excel names sheets'
    }
    It 'a .csv workbook has no sheet to compare: -WorksheetName on its resume is ignored with the note of 0.10.1, never refused' {
        $out = Join-Path $script:Work 'out-g12csv'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$($script:Work)/complete.csv' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -WorksheetName Other -Credential `$global:Cred" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[ignored\] -WorksheetName: a \.csv workbook has no sheets\.'
        (Flat $r2.Lines) | Should -Not -Match 'is not the sheet of the run being resumed'
    }
}

Describe 'A resume continues the rows of its own run and no other' {
    It 'a blank Environment cell read as Default on the resume of a run its row was not part of: left out with one note, and no state file is written for it' {
        $wd = Join-Path $script:Work 'd1a'; $null = New-Item -ItemType Directory -Path $wd -Force
        $wb = Join-Path $wd 'fleet.csv'
        # -Environment Default leaves the row of UAG1 out (a blank cell was left out the same way before 0.11.6).
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Default,9443,,Y`nuag1-adm.example.test,UAG1,Lab,9443,,Y`n")
        $out = Join-Path $wd 'out'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -Environment Default -NoGuide" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        @((Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).appliances | ForEach-Object name) | Should -Be @('UAG5')
        # The cell of UAG1 blank before the resume: a blank cell reads Default, so the filter of the run selects it.
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Default,9443,,Y`nuag1-adm.example.test,UAG1,,9443,,Y`n")
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match '\[resume\] from the run, not given again: -Environment Default'
        $f | Should -Match '\[note\] row 3 \[UAG1\] is not part of the run being resumed and is left out: a resume continues the rows its run started with \(UAG5\)\. Start a new run for it\.'
        $f | Should -Match '\[resume\] UAG5: exported earlier in this run, files present; skipped'
        $f | Should -Not -Match '\[\d/\d\] UAG1' -Because 'the row is not exported'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json') -Because 'no state file is written for a row the run never had'
    }
    It 'rows added to the workbook before a resume are left out in one note; a row the run holds a state file for stays a row of the run' {
        $wd = Join-Path $script:Work 'd1b'; $null = New-Item -ItemType Directory -Path $wd -Force
        $wb = Join-Path $wd 'fleet.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $out = Join-Path $wd 'out'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`nuag1-adm.example.test,UAG1,Prod,9443,,Y`nuag6-adm.example.test,UAG6,Prod,9443,,Y`n")
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match '\[note\] the workbook changed since the run started'
        $f | Should -Match '\[note\] row 3 \[UAG1\], row 4 \[UAG6\] are not part of the run being resumed and are left out: a resume continues the rows its run started with \(UAG5\)\. Start a new run for them\.'
        ([regex]::Matches($f, 'not part of the run being resumed')).Count | Should -Be 1 -Because 'one note names every such row'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json')
        # A state file of UAG6, as a resume before 0.11.6 wrote it when it took the row in: the run has records of it, so it continues.
        $null = Write-UagState -RunDir $run -Row ([pscustomobject]@{ Name = 'UAG6'; Fqdn = 'uag6-adm.example.test'; Environment = 'Prod'; Port = '9443' }) -State 'pending' -Mode 'Export'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        $f3 = Flat $r3.Lines
        $f3 | Should -Match '\[note\] row 3 \[UAG1\] is not part of the run being resumed and is left out'
        $f3 | Should -Match '\[1/1\] UAG6'
        (Get-Content (Join-Path $run 'state' 'UAG6.json') -Raw | ConvertFrom-Json).state | Should -Be 'exported'
        Test-Path -LiteralPath (Join-Path $run 'state' 'UAG1.json') | Should -BeFalse
        # -Only on the resume follows the same rule: a row with a state file is one of the run, a row without is not.
        $r4 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Only UAG6 -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r4.ExitCode | Should -Be 0 -Because $r4.Output
        (Flat $r4.Lines) | Should -Not -Match 'names no row of the run being resumed'
        $r5 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Only UAG1 -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r5.ExitCode | Should -Be 1 -Because $r5.Output
        (Flat $r5.Lines) | Should -Match '-Only UAG1: names no row of the run being resumed'
    }
    It 'a resume whose selection holds only rows the run never had does nothing and exits 2' {
        $wd = Join-Path $script:Work 'd1c'; $null = New-Item -ItemType Directory -Path $wd -Force
        $wb = Join-Path $wd 'fleet.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`nuag1-adm.example.test,UAG1,Lab,9443,,Y`n")
        $out = Join-Path $wd 'out'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -Environment Prod -NoGuide" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Environment Lab -Credential `$global:Cred -NoGuide" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 2 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[note\] row 3 \[UAG1\] is not part of the run being resumed and is left out'
        (Flat $r2.Lines) | Should -Match 'No row selected\. Nothing to do\.'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json')
    }
}

Describe 'A resume with -NoVCenterCheck and no child left asks for no vCenter credential' {
    It 'deploys with the credential for the launch copy, then resumes the verification with none and no console' {
        $out = Join-Path $script:Work 'out-d4'; $pkg = New-E2EPkg 'pkg-d4'
        $a = "-Mode Deploy -Workbook '$($script:Work)/deploy-d.csv' $(Get-DArgs $pkg) -OutputRoot '$out' -NoVCenterCheck -VCenterCredential `$vc -RootPassword `$root -AdminPassword `$admin -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments $a -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $f1 = Flat $r1.Lines
        $f1 | Should -Match '\[note\] -VCenterCredential with -NoVCenterCheck: .*the credential serves only the children still to run'
        $f1 | Should -Match 'FAKE uagdeploy: targetHasPassword=True' -Because 'the launch copy of the child carries the vCenter password'
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        # The verification set back: the row is deployed and open, and no child is left to run.
        Set-RowState $run 'UAG5' 'deployed' '' ''
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "-Resume '$run' -Apply -Force -AdminPassword `$admin" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f2 = Flat $r2.Lines
        $f2 | Should -Match '\[resume\] from the run, not given again: .*-NoVCenterCheck'
        $f2 | Should -Not -Match 'The vCenter password is needed for ovftool' -Because 'before the fix the resume stopped here'
        $f2 | Should -Not -Match 'vCenter credential: taken once|vCenter credential captured once' -Because 'no VM is checked with -NoVCenterCheck'
        $f2 | Should -Match 'No deployment is left in this run'
        $f2 | Should -Match '\[verified\] UAG3DEPLOY'
        $f2 | Should -Not -Match 'FAKE uagdeploy' -Because 'nothing is deployed again'
        $r2.Output | Should -Not -Match 'VcPw1234|Sup3rSecretPw|Root1234'
    }
}

Describe 'The window of -CutoverWaitSeconds when no question will be asked' {
    BeforeAll { $script:M4Args = "-Mode Deploy -Workbook '$($script:Work)/quiet.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-m4' -VCenterCredential `$vc -CutoverWaitSeconds 60" }
    It 'a dry run on a console with a row booting quiesced says nothing, since its apply asks; with -NoGuide, or with no row booting quiesced, the plan says the window is unused' {
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments $script:M4Args -Answers @() -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Not -Match '\[ignored\] -CutoverWaitSeconds' -Because 'an apply of this command line on a console asks the one question'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
        $r2 = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "$($script:M4Args) -NoGuide" -Answers @() -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $r2.Flat | Should -Match '\[ignored\] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run \(-NoGuide asks nothing, so the one question of an apply is not asked\)\.'
        $r3 = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "-Mode Deploy -Workbook '$($script:Work)/complete.csv' $($script:DArgs) -OutputRoot '$($script:Work)/out-m4' -VCenterCredential `$vc -CutoverWaitSeconds 60" -Answers @() -WorkingDirectory $script:Work
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        $r3.Flat | Should -Match '\[ignored\] -CutoverWaitSeconds: without -IntoService no appliance is put into service in this run \(no selected row boots quiesced and is still out of service, so the one question of an apply is not asked\)\.'
    }
    It 'an apply on a console asks the one question and says nothing of the window; no leaves the appliances quiesced' {
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments "$($script:M4Args) -Apply" -Answers @('no', 'x') -WorkingDirectory $script:Work
        $r.ExitCode | Should -Be 2 -Because $r.Output
        $r.Flat | Should -Match 'Put each new appliance into service once it is verified\? \(yes/no\): <<no>>'
        $r.Flat | Should -Not -Match '\[ignored\] -CutoverWaitSeconds'
        $r.Flat | Should -Match 'Canceled\. Nothing was deployed\.'
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
}

Describe 'A vault name taken back is read by need (credentials by need)' {
    BeforeAll {
        $script:CredPkg = Join-Path $script:Work 'pkg-cred'
        Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:CredPkg -Recurse
        [IO.File]::WriteAllText((Join-Path $script:CredPkg 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
        $script:CredIni = Join-Path $script:Work 'ini-cred'; $null = New-Item -ItemType Directory -Path $script:CredIni -Force
        $good = Get-Content (Get-FixturePath 'ini/good-twonic.ini') -Raw
        [IO.File]::WriteAllText((Join-Path $script:CredIni 'local.ini'), $good)
        [IO.File]::WriteAllText((Join-Path $script:CredIni 'saml.ini'), $good + "`n[adminSAMLSettings]`nenable=true`nentityId=https://idp.example.test`n")
        function New-CredPlan([string]$Name, [string]$Ini) {
            $row = [pscustomobject]@{ Line = 2; Fqdn = "$($Name.ToLower())-adm.example.test"; Name = $Name; Environment = 'Prod'; Port = 9443; IniFile = $Ini; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
            return (Get-UagDeployPlan -Row $row -IniPath (Join-Path $script:CredIni $Ini) -DeployDir $script:CredPkg)
        }
        $script:PLocal = New-CredPlan 'UAG1' 'local.ini'; $script:PSaml = New-CredPlan 'UAG2' 'saml.ini'
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        $script:Interactive = $true
        function Test-UiInteractive { return $script:Interactive }
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly) $script:Asked.Add("$(if ($AsSecureString) { 'secret' } else { 'text' }): $Prompt"); $script:UiInputEnded = $true; if ($AsSecureString) { return $null }; return '' }
        function Test-UagSecretManagement { return $true }
        $script:VaultNames = [System.Collections.Generic.List[string]]::new()
        $script:VaultFails = $false
        function Get-Secret { param([string]$Name, $ErrorAction) $script:VaultNames.Add($Name); if ($script:VaultFails) { throw 'the vault is locked' }; return (Sec 'Sup3rSecretPw!') }
    }
    BeforeEach {
        $script:Asked.Clear(); $script:VaultNames.Clear(); $script:VaultFails = $false; $script:Interactive = $true
        $script:UagNewAdminCredential = $null; $script:UagNewAdminDeclined = $false; $script:UagNoGuide = $false; $script:UagNewAdminSecretName = ''; $script:UagNewAdminSecretFailed = ''
    }
    AfterAll { $script:UagNewAdminSecretName = ''; $script:UagNewAdminCredential = $null; $script:UagNewAdminSecretFailed = ''; $script:UagNoGuide = $false }
    It 'Get-UagDeployCredentials: a name taken back is read for a row which needs the admin password, never because it is there' {
        $c = Get-UagDeployCredentials -Plans @($script:PSaml) -ChildPlans @() -AdminPlans @() -OpenPlans @() -AdminSecretName 'vault-admin' -AdminSecretFromManifest
        $script:VaultNames.Count | Should -Be 0 -Because 'no row needs the admin password'
        $c.AdminSecure | Should -BeNullOrEmpty
        $c2 = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @() -AdminPlans @($script:PLocal) -OpenPlans @() -AdminSecretName 'vault-admin' -AdminSecretFromManifest
        @($script:VaultNames) | Should -Be @('vault-admin') -Because 'a deployed appliance is signed in to with its local admin'
        $c2.AdminPlain | Should -Be 'Sup3rSecretPw!'
        $script:VaultNames.Clear()
        $null = Get-UagDeployCredentials -Plans @($script:PSaml) -ChildPlans @() -AdminPlans @() -OpenPlans @() -AdminSecretName 'vault-admin'
        @($script:VaultNames) | Should -Be @('vault-admin') -Because 'a vault name given on the command line is read as in 0.10.4'
        $script:Asked.Count | Should -Be 0
    }
    It 'Get-UagNewAdminCredential: the late sign-in reads the name the resume took back before it asks, once' {
        $script:UagNewAdminSecretName = 'vault-admin'
        $c1 = Get-UagNewAdminCredential -Target 'uag2-adm.example.test'
        $c2 = Get-UagNewAdminCredential -Target 'uag3-adm.example.test'
        $c1.UserName | Should -Be 'admin'
        $c1.GetNetworkCredential().Password | Should -Be 'Sup3rSecretPw!'
        [object]::ReferenceEquals($c1, $c2) | Should -BeTrue -Because 'kept for the run'
        @($script:VaultNames) | Should -Be @('vault-admin')
        $script:Asked.Count | Should -Be 0 -Because 'nothing is asked when the vault answers'
        (Protect-Text 'x Sup3rSecretPw! y') | Should -Not -Match 'Sup3rSecretPw' -Because 'the password is registered for the mask'
    }
    It 'Get-UagNewAdminCredential: a vault read which fails is one note, then the question of 0.10.4; with nobody to ask, nothing' {
        $script:UagNewAdminSecretName = 'vault-admin'; $script:VaultFails = $true
        $out = @(. { $script:C = Get-UagNewAdminCredential -Target 'uag2-adm.example.test' } 6>&1 3>&1 | ForEach-Object { "$_" })
        (Flat $out) | Should -Match "\[note\] the admin password of the new appliances could not be read from the vault secret \(name hidden\) of the run: -AdminSecretName: the vault is locked"
        @($script:Asked) | Should -Be @('secret: admin password of the NEW appliances, as set at their deployment') -Because 'the console is asked once, as before'
        $script:C | Should -BeNullOrEmpty -Because 'the answer was empty'
        $script:UagNewAdminSecretName | Should -Be '' -Because 'the name is read once'
        $script:Asked.Clear(); $script:VaultNames.Clear(); $script:UagNewAdminDeclined = $false
        $script:UagNewAdminSecretName = 'vault-admin'; $script:VaultFails = $false; $script:Interactive = $false
        (Get-UagNewAdminCredential -Target 'uag2-adm.example.test').GetNetworkCredential().Password | Should -Be 'Sup3rSecretPw!' -Because 'a vault needs no console'
        $script:Asked.Count | Should -Be 0
    }
    It 'a vault name taken back which this computer cannot read, with nobody to ask: an error naming the vault parameter and the console; a name given keeps the error of the vault' {
        $script:VaultFails = $true; $script:Interactive = $false
        { Resolve-UagSecret -SecretName 'vault-root' -Label 'root' -FromManifest } | Should -Throw "the root secret (name hidden) named in the manifest of the run being resumed (-RootSecretName) cannot be read on this computer (the vault is locked), and nobody can be asked for the password here (no console, or -NoGuide). Give -RootSecretName again with a secret this computer can read, or run the resume on a console without -NoGuide, where the password is asked for (a script passes -RootPassword)."
        { Resolve-UagSecret -SecretName 'vault-admin' -Label 'admin' -Existing -FromManifest } | Should -Throw "*(-AdminSecretName) cannot be read on this computer (the vault is locked), and nobody can be asked*Give -AdminSecretName again with a secret this computer can read*(a script passes -AdminPassword).*"
        { Resolve-UagSecret -SecretName 'vault-root' -Label 'root' } | Should -Throw '-RootSecretName: the vault is locked' -Because 'a name given on the command line keeps the error of 0.10.4'
        { Get-UagCredential -SecretName 'vault-local' -FromManifest } | Should -Throw "the secret (name hidden) named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (the vault is locked), and nobody can be asked for the credential here (no console, or -NoGuide). Give -SecretName again with a secret this computer can read, or run the resume on a console without -NoGuide, where the credential is asked for (a script passes -Credential)."
        { Get-UagCredential -SecretName 'vault-local' } | Should -Throw '-SecretName: the vault is locked'
        { Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @($script:PLocal) -AdminPlans @($script:PLocal) -OpenPlans @() -RootSecretName 'vault-root' -AdminSecretName 'vault-admin' -RootSecretFromManifest -AdminSecretFromManifest } |
            Should -Throw "*the root secret (name hidden) named in the manifest of the run being resumed (-RootSecretName)*"
        # -NoGuide on a console: nobody may be asked either.
        $script:Interactive = $true; $script:UagNoGuide = $true
        { Get-UagCredential -SecretName 'vault-local' -FromManifest } | Should -Throw '*nobody can be asked for the credential here (no console, or -NoGuide)*'
        { Resolve-UagSecret -SecretName 'vault-root' -Label 'root' -FromManifest } | Should -Throw '*nobody can be asked for the password here (no console, or -NoGuide)*'
        $script:UagNoGuide = $false; $script:Interactive = $false
        function Test-UagSecretManagement { return $false }
        { Get-UagCredential -SecretName 'vault-local' -FromManifest } | Should -Throw '*named in the manifest of the run being resumed (-SecretName) cannot be read on this computer (-SecretName needs the Microsoft.PowerShell.SecretManagement module*'
        $script:Asked.Count | Should -Be 0 -Because 'nothing is asked with nobody to ask'
    }
    It 'a vault name taken back which this computer cannot read, on a console: one note naming the secret and the manifest, then the question of 0.11.5' {
        $script:VaultFails = $true
        function Read-UiInput { param([string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly) $script:Asked.Add("$(if ($AsSecureString) { 'secret' } else { 'text' }): $Prompt"); $script:UiInputEnded = $false; if ($AsSecureString) { return (Sec 'Root1234!') }; return '' }
        function Read-UiCredential { param([string]$Message, [string]$UserName) $script:Asked.Add("credential: $Message"); return [pscredential]::new('admin', (Sec 'Sup3rSecretPw!')) }
        $out = @(. { $script:R = Resolve-UagSecret -SecretName 'vault-root' -Label 'root' -FromManifest } 6>&1 3>&1 | ForEach-Object { "$_" })
        (Flat $out) | Should -Match "\[note\] the root secret \(name hidden\) named in the manifest of the run being resumed \(-RootSecretName\) cannot be read on this computer \(the vault is locked\); the password is asked for instead\."
        @($script:Asked) | Should -Be @('secret: root password for NEW appliances (used for every appliance in this run)', 'secret: Confirm root password for NEW appliances (used for every appliance in this run)')
        (ConvertFrom-UagSecureString $script:R) | Should -Be 'Root1234!'
        $script:Asked.Clear()
        $out = @(. { $script:R = Resolve-UagSecret -SecretName 'vault-admin' -Label 'admin' -Existing -FromManifest } 6>&1 3>&1 | ForEach-Object { "$_" })
        (Flat $out) | Should -Match "\[note\] the admin secret \(name hidden\) named in the manifest of the run being resumed \(-AdminSecretName\) cannot be read on this computer"
        @($script:Asked) | Should -Be @('secret: admin password of the NEW appliances, as set at their deployment (used to sign in to them)') -Because 'the password of an earlier deployment is typed once'
        $script:Asked.Clear()
        $out = @(. { $script:C = Get-UagCredential -SecretName 'vault-local' -FromManifest -Message 'UAG local admin (used for every selected appliance)' } 6>&1 3>&1 | ForEach-Object { "$_" })
        (Flat $out) | Should -Match "\[note\] the secret \(name hidden\) named in the manifest of the run being resumed \(-SecretName\) cannot be read on this computer \(the vault is locked\); the credential is asked for instead\."
        @($script:Asked) | Should -Be @('credential: UAG local admin (used for every selected appliance)')
        $script:C.UserName | Should -Be 'admin'
        $script:Asked.Clear()
        $out = @(. { $script:D = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @($script:PLocal) -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal) -RootSecretName 'vault-root' -AdminSecretName 'vault-admin' -RootSecretFromManifest -AdminSecretFromManifest -VCenterCredential ([pscredential]::new('administrator@vsphere.local', (Sec 'VcPw1234!'))) } 6>&1 3>&1 | ForEach-Object { "$_" })
        $script:D.Launch | Should -BeTrue
        $script:D.RootPlain | Should -Be 'Root1234!'
        @($script:Asked | Where-Object { $_ -like 'secret:*' }).Count | Should -Be 4 -Because 'root and admin are typed twice each, as in 0.11.5'
        ([regex]::Matches((Flat $out), '\[note\] the (root|admin) secret')).Count | Should -Be 2
    }
    It 'Get-UagNewAdminMissingText names the vault secret of the run which failed, never the same parameter to give unchanged' {
        (Get-UagNewAdminMissingText -Target 'h.example.test') | Should -Match 'Run -Resume on a console \(the password is asked for there\), or give -AdminPassword or -AdminSecretName' -Because 'with no vault secret of the run the text of 0.10.4 stands'
        $script:UagNewAdminSecretName = 'vault-admin'; $script:VaultFails = $true; $script:Interactive = $false
        $null = @(. { $script:C = Get-UagNewAdminCredential -Target 'uag2-adm.example.test' } 6>&1 3>&1)
        $script:C | Should -BeNullOrEmpty
        $t = Get-UagNewAdminMissingText -Target 'uag2-adm.example.test'
        $t | Should -Be "the admin password of the new appliances is needed to sign in to uag2-adm.example.test, and the vault secret (name hidden) the run named (-AdminSecretName) cannot be read on this computer. Run -Resume on a console without -NoGuide (the password is asked for there), or give -AdminSecretName with a secret this computer can read (a script passes -AdminPassword)"
        $t | Should -Not -Match 'or give -AdminPassword or -AdminSecretName'
    }
    It 'Get-UagDeployCredentials with -NoVCenterCheck: the vCenter credential only for a child still to run, none when no child is left' {
        function Read-UiCredential { param([string]$Message, [string]$UserName) $script:Asked.Add("credential: $Message"); return [pscredential]::new('administrator@vsphere.local', (Sec 'VcPw1234!')) }
        # Every child done, the row open (not verified yet).
        foreach ($i in $false, $true) {
            $script:Asked.Clear(); $script:Interactive = $i
            $c = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:PLocal) -NoVCenterCheck
            $c.NeedsVc | Should -BeFalse -Because "console: $i"
            $c.VcCred | Should -BeNullOrEmpty
            $script:Asked.Count | Should -Be 0 -Because 'with -NoVCenterCheck no VM is checked, so nothing is asked'
        }
        # Without the switch the open row needs it for the checks of its VM, as before.
        $script:Asked.Clear(); $script:Interactive = $true
        $null = Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @() -AdminPlans @() -OpenPlans @($script:PLocal)
        @($script:Asked) | Should -Be @('credential: vCenter vcenter.example.test (for the checks of the VMs; no deployment is left, so nothing is handed to ovftool)')
        # A child still to run: the launch copy needs the vCenter password with the switch too.
        $script:Interactive = $false
        { Get-UagDeployCredentials -Plans @($script:PLocal) -ChildPlans @($script:PLocal) -AdminPlans @($script:PLocal) -OpenPlans @($script:PLocal) -RootPassword (Sec 'Root1234!') -AdminPassword (Sec 'Sup3rSecretPw!') -NoVCenterCheck } |
            Should -Throw '*The vCenter password is needed for ovftool*'
        # A child still to run with the credential given: it is kept for the launch copy of the child.
        $c2 = Get-UagDeployCredentials -Plans @($script:PLocal, $script:PSaml) -ChildPlans @($script:PSaml) -AdminPlans @($script:PSaml) -OpenPlans @($script:PLocal, $script:PSaml) -RootPassword (Sec 'Root1234!') -AdminPassword (Sec 'Sup3rSecretPw!') -VCenterCredential ([pscredential]::new('administrator@vsphere.local', (Sec 'VcPw1234!'))) -NoVCenterCheck
        $c2.NeedsVc | Should -BeTrue
        $c2.Launch | Should -BeTrue
        $c2.VcCred.UserName | Should -Be 'administrator@vsphere.local'
    }
    It 'the switches of a name taken back are called -FromManifest, apart from the Import parameter -FromRun' {
        (Get-Command Get-UagCredential).Parameters.Keys | Should -Contain 'FromManifest'
        (Get-Command Get-UagCredential).Parameters.Keys | Should -Not -Contain 'FromRun'
        (Get-Command Resolve-UagSecret).Parameters.Keys | Should -Contain 'FromManifest'
        (Get-Command Resolve-UagSecret).Parameters.Keys | Should -Not -Contain 'FromRun'
        $k = @((Get-Command Get-UagDeployCredentials).Parameters.Keys)
        foreach ($n in 'AdminSecretFromManifest', 'RootSecretFromManifest', 'NoVCenterCheck') { $k | Should -Contain $n }
        foreach ($n in 'AdminSecretFromRun', 'RootSecretFromRun') { $k | Should -Not -Contain $n }
        $text = [IO.File]::ReadAllText($script:ScriptPath)
        $text | Should -Not -Match '-FromRun:\(' -Because 'no call passes a switch named like the Import parameter'
        $text | Should -Not -Match '\$vaultFromRun'
    }
}

Describe 'A guided Export keeps the baseline on the whole word yes' {
    It 'asks after the output folder, writes the baselines and puts -SaveBaseline in the command line on yes' {
        $wd = Join-Path $script:Work 'walk15'; $null = New-Item -ItemType Directory -Path $wd -Force
        Copy-Item -LiteralPath (Join-Path $script:Work 'complete.csv') -Destination (Join-Path $wd 'uags.csv')
        $out = Join-Path $wd 'out'
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments '-Guide -Credential $global:Cred -ThrottleLimit 1' -Answers @('Export', '', $out, 'yes') -WorkingDirectory $wd -CopyDir $wd
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Keep this export as the baseline of each appliance\? \(yes/no\): <<yes>>'
        $r.Flat | Should -Match ([regex]::Escape("It is kept under $(Join-Path $wd 'baseline'), one folder per appliance"))
        $r.Flat.IndexOf('Output folder of the run folders') | Should -BeLessThan $r.Flat.IndexOf('Keep this export as the baseline')
        $r.Flat | Should -Match '-OutputRoot .+?out''?( `)? -SaveBaseline' -Because 'the path may hold a blank, and is then printed in quotes'
        Test-Path -LiteralPath (Join-Path $wd 'baseline' 'UAG5' 'baseline.json') | Should -BeTrue
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
    It 'no keeps no baseline and puts no -SaveBaseline in the command line' {
        $wd = Join-Path $script:Work 'walk15b'; $null = New-Item -ItemType Directory -Path $wd -Force
        Copy-Item -LiteralPath (Join-Path $script:Work 'complete.csv') -Destination (Join-Path $wd 'uags.csv')
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments '-Guide -Credential $global:Cred -ThrottleLimit 1' -Answers @('Export', '', (Join-Path $wd 'out'), 'no') -WorkingDirectory $wd -CopyDir $wd
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Keep this export as the baseline of each appliance\? \(yes/no\): <<no>>'
        $r.Flat | Should -Not -Match '-SaveBaseline'
        Test-Path -LiteralPath (Join-Path $wd 'baseline') | Should -BeFalse
        $r.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
    It 'a single letter y saves nothing: the whole word is asked for, and an input which ends with no answer reads no' {
        $wd = Join-Path $script:Work 'walk15c'; $null = New-Item -ItemType Directory -Path $wd -Force
        Copy-Item -LiteralPath (Join-Path $script:Work 'complete.csv') -Destination (Join-Path $wd 'uags.csv')
        $r = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments '-Guide -Credential $global:Cred -ThrottleLimit 1' -Answers @('Export', '', (Join-Path $wd 'out'), 'y') -WorkingDirectory $wd -CopyDir $wd
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Flat | Should -Match 'Keep this export as the baseline of each appliance\? \(yes/no\): <<y>> Type the whole word: yes or no\.'
        $r.Flat | Should -Match 'No answer to this question \(the input ended before an answer arrived \(no console to ask at\)\); it is taken as no\.'
        $r.Flat | Should -Not -Match '-SaveBaseline'
        Test-Path -LiteralPath (Join-Path $wd 'baseline') | Should -BeFalse -Because 'one letter confirms nothing'
        # Enter alone is asked again too: only yes and no are answers.
        $wd2 = Join-Path $script:Work 'walk15d'; $null = New-Item -ItemType Directory -Path $wd2 -Force
        Copy-Item -LiteralPath (Join-Path $script:Work 'complete.csv') -Destination (Join-Path $wd2 'uags.csv')
        $r2 = Invoke-ScriptOnConsole -Prelude $script:Prelude -Arguments '-Guide -Credential $global:Cred -ThrottleLimit 1' -Answers @('Export', '', (Join-Path $wd2 'out'), '', 'yes') -WorkingDirectory $wd2 -CopyDir $wd2
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $r2.Flat | Should -Match 'Keep this export as the baseline of each appliance\? \(yes/no\): <<>> Type the whole word: yes or no\. .*Keep this export as the baseline of each appliance\? \(yes/no\): <<yes>>'
        Test-Path -LiteralPath (Join-Path $wd2 'baseline' 'UAG5' 'baseline.json') | Should -BeTrue
        $r2.Output | Should -Match 'ANSWERS-LEFT: 0'
    }
}

Describe 'the local admin of a resumed run is read by need' {
    # The tests above show the rule for Export and for the passwords of a Deploy. A cycle has a line of
    # its own in main (a vault name taken back from the manifest counts only where a row needs it), and
    # Verify and Import share the line of Export; neither was run, so each could read the vault for a
    # resume with nothing to do. Every read of the stand-in vault is noted in a file, by the name of the
    # secret alone.
    BeforeAll {
        function Get-VaultReads { if (Test-Path -LiteralPath $script:VaultReads) { return @(Get-Content -LiteralPath $script:VaultReads) }; return @() }
        function Clear-VaultReads { if (Test-Path -LiteralPath $script:VaultReads) { Remove-Item -LiteralPath $script:VaultReads -Force } }
    }
    It 'a resumed cycle reads the vault secret of its run for a row whose old appliance it still signs in to, and not when every row is done' {
        $wd = Join-Path $script:Work 'fin-cycle'; $null = New-Item -ItemType Directory -Path $wd -Force
        # The old appliance at uag2-adm answers a redirect: the apply stops at its export, nothing is deployed.
        [IO.File]::WriteAllText((Join-Path $wd 'cycle.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag2-adm.example.test,UAG5,Prod,9443,newA.ini,Y`n")
        $out = Join-Path $wd 'out'
        $given = "-VCenterCredential `$vc -RootPassword `$root -AdminPassword `$admin -Apply -Force"
        Clear-VaultReads
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Cycle -Workbook '$wd/cycle.csv' $($script:DArgs) -OutputRoot '$out' -SecretName vault-admin $given" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 1 -Because $r1.Output
        Get-VaultReads | Should -Be @('vault-admin') -Because 'a fresh cycle signs in to the old appliance of its JWT row'
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.SecretName | Should -Be 'vault-admin'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).steps.export.result | Should -Be 'failed'
        # The export of the row is still ahead: the resume reads the secret its run named, once.
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' $given" -WorkingDirectory $wd
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)' -Because $r2.Output
        (Flat $r2.Lines) | Should -Not -Match 'UAG local admin of the appliances being replaced' -Because 'the vault answers: nothing is asked'
        @(Get-VaultReads).Count | Should -Be 2 -Because 'the row has its export ahead'
        # Every row done: the name taken back creates no need, so no secret is read.
        Set-RowState $run 'UAG5' 'done' '' ''
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' $given" -WorkingDirectory $wd
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        (Flat $r3.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
        @(Get-VaultReads).Count | Should -Be 2 -Because 'no row of the resume signs in to an old appliance'
        $r3.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234'
    }
    It 'a Verify resume reads the vault secret of its run for a row still to verify, and not when every row is verified' {
        $wd = Join-Path $script:Work 'fin-verify'; $null = New-Item -ItemType Directory -Path $wd -Force
        [IO.File]::WriteAllText((Join-Path $wd 'verify.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag1-adm.example.test,UAG5,Prod,9443,,Y`n")
        $out = Join-Path $wd 'out'
        Clear-VaultReads
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Verify -Workbook '$wd/verify.csv' -OutputRoot '$out' -NoVCenterCheck -SecretName vault-admin -ThrottleLimit 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0 -NoGuide" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        Get-VaultReads | Should -Be @('vault-admin')
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'verified'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
        @(Get-VaultReads).Count | Should -Be 1 -Because 'every row is verified: no row of the resume needs the credential'
        Set-RowState $run 'UAG5' 'failed' 'verify' 'failed'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -NoGuide" -WorkingDirectory $wd
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        @(Get-VaultReads).Count | Should -Be 2 -Because 'the row is verified again, with the secret its run named'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'verified'
    }
    It 'an Import resume reads the vault secret of its run for a row still to import, and not when every row is imported' {
        $wd = Join-Path $script:Work 'fin-import'; $null = New-Item -ItemType Directory -Path $wd -Force
        $jq = Join-Path $wd 'json'; $null = New-Item -ItemType Directory -Path $jq -Force
        # The file is the aggregate the stand-in appliance holds: the same appliance, nothing to change.
        [IO.File]::WriteAllText((Join-Path $jq 'UAG5.json'), (Get-FixtureText 'json/settings-uag3-full.json'))
        $out = Join-Path $wd 'out'
        Clear-VaultReads
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Import -Workbook '$($script:Work)/complete.csv' -JsonFolder '$jq' -OutputRoot '$out' -SecretName vault-admin -SettleTimeoutMinutes 0 -Apply -Force" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        Get-VaultReads | Should -Be @('vault-admin')
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Apply -Force" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Match '\[resume\] from the run, not given again: .*-SecretName \(name hidden\)'
        @(Get-VaultReads).Count | Should -Be 1 -Because 'every row is imported: no row of the resume needs the credential'
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r3 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Apply -Force" -WorkingDirectory $wd
        $r3.ExitCode | Should -Be 0 -Because $r3.Output
        @(Get-VaultReads).Count | Should -Be 2 -Because 'the row is imported again, with the secret its run named'
    }
}

Describe 'what a run records for its resume, shown by runs (-AllowNewest; a vault name beside its password)' {
    It 'an Import with -AllowNewest: its resume takes the newest of two files again, with no switch given and no refusal' {
        $wd = Join-Path $script:Work 'fin-newest'; $null = New-Item -ItemType Directory -Path $wd -Force
        $jq = Join-Path $wd 'json'
        foreach ($d in 'older', 'newer') { $null = New-Item -ItemType Directory -Path (Join-Path $jq $d) -Force; [IO.File]::WriteAllText((Join-Path $jq $d 'UAG5.json'), (Get-FixtureText 'json/settings-uag3-full.json')) }
        (Get-Item -LiteralPath (Join-Path $jq 'older' 'UAG5.json')).LastWriteTime = (Get-Date).AddHours(-2)
        $out = Join-Path $wd 'out'
        $a = "-Mode Import -Workbook '$($script:Work)/complete.csv' -JsonFolder '$jq' -OutputRoot '$out' -Credential `$global:Cred -SettleTimeoutMinutes 0"
        # Without the switch two files of one name stop the run, and nothing is written.
        $r0 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$a -Apply -Force" -WorkingDirectory $wd
        $r0.ExitCode | Should -Be 1 -Because $r0.Output
        (Flat $r0.Lines) | Should -Match "2 files named 'UAG5\.json' under .*Point -JsonFolder at one run folder, or pass -AllowNewest\."
        Test-Path -LiteralPath (Join-Path $out 'runs') | Should -BeFalse
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "$a -AllowNewest -Apply -Force" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        (Flat $r1.Lines) | Should -Match '-AllowNewest takes the newest'
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        (Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json).parameters.AllowNewest | Should -BeTrue
        # The resume has the row to do again, and is given neither -JsonFolder nor -AllowNewest.
        Set-RowState $run 'UAG5' 'failed' 'import' 'failed'
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -Apply -Force" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match '\[resume\] from the run, not given again: .*-AllowNewest'
        $f | Should -Match '-AllowNewest takes the newest' -Because 'the resume finds the two files again and takes the newest, as its run did'
        $f | Should -Not -Match 'or pass -AllowNewest'
        (Get-Content (Join-Path $run 'state' 'UAG5.json') -Raw | ConvertFrom-Json).state | Should -Be 'imported'
    }
    It 'a Deploy given the passwords beside the vault names records neither name: its resume has no vault to read' {
        $out = Join-Path $script:Work 'out-fin-names'; $pkg = New-E2EPkg 'pkg-fin-names'
        if (Test-Path -LiteralPath $script:VaultReads) { Remove-Item -LiteralPath $script:VaultReads -Force }
        $a = "-Mode Deploy -Workbook '$($script:Work)/deploy-d.csv' $(Get-DArgs $pkg) -OutputRoot '$out' -VCenterCredential `$vc -RootSecretName vault-root -AdminSecretName vault-admin -RootPassword `$root -AdminPassword `$admin -Apply -Force -BootTimeoutMinutes 1 -VerifyPollSeconds 1 -ServiceWaitMinutes 0"
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments $a -WorkingDirectory $script:Work
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        Test-Path -LiteralPath $script:VaultReads | Should -BeFalse -Because 'a password given wins over the vault name beside it: no secret is read'
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        $m = Get-Content (Join-Path $run 'manifest.json') -Raw | ConvertFrom-Json
        $m.parameters.RootSecretName | Should -Be '' -Because 'a name not in effect is not recorded: a resume would read a vault its run never read'
        $m.parameters.AdminSecretName | Should -Be ''
        # The row set back to deployed: the resume signs in to the new appliance, and takes no vault name from the run.
        Set-RowState $run 'UAG5' 'deployed' '' ''
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude (Get-E2EPrelude $pkg) -Arguments "-Resume '$run' -VCenterCredential `$vc -AdminPassword `$admin -Apply -Force" -WorkingDirectory $script:Work
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        (Flat $r2.Lines) | Should -Not -Match 'SecretName'
        Test-Path -LiteralPath $script:VaultReads | Should -BeFalse
        $r2.Output | Should -Not -Match 'Sup3rSecretPw|Root1234|VcPw1234'
    }
}

Describe 'the rows and the sheet of a resume (a row with no Name, a run folder recording no sheet)' {
    It 'a row with an Fqdn and no Name added before a resume is left out with the one note, and no state file is written for it' {
        $wd = Join-Path $script:Work 'fin-noname'; $null = New-Item -ItemType Directory -Path $wd -Force
        $wb = Join-Path $wd 'fleet.csv'
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`n")
        $out = Join-Path $wd 'out'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$wb' -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1 -NoGuide" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        [IO.File]::WriteAllText($wb, "Fqdn,Name,Environment,Port,IniFile,Enabled`nuag5-adm.example.test,UAG5,Prod,9443,,Y`nuag1-adm.example.test,,Prod,9443,,Y`n")
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -Credential `$global:Cred -NoGuide; `$global:Calls | Out-File '$wd/calls.txt'" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Match '\[note\] row 3 \[uag1-adm\.example\.test\] is not part of the run being resumed and is left out: a resume continues the rows its run started with \(UAG5\)\. Start a new run for it\.'
        ([regex]::Matches($f, 'not part of the run being resumed')).Count | Should -Be 1
        $f | Should -Match '\[resume\] UAG5: exported earlier in this run, files present; skipped'
        $f | Should -Not -Match 'Validation failed' -Because 'a row the run never had is left out before its cells are judged'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json')
        @(Get-Content -LiteralPath (Join-Path $wd 'calls.txt') | Where-Object { $_ -match 'uag1-adm' }).Count | Should -Be 0 -Because 'nothing is sent to the appliance of the row left out'
    }
    It 'a run folder recording no sheet (written before 0.11.6): -WorksheetName on its resume is not refused, and a row the run never had is left out' -Skip:(-not (Get-Module -ListAvailable ImportExcel)) {
        $wd = Join-Path $script:Work 'fin-sheet'; $null = New-Item -ItemType Directory -Path $wd -Force
        $x = Join-Path $wd 'two-sheets.xlsx'
        Import-Module ImportExcel
        [pscustomobject]@{ Fqdn = 'uag1-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' } | Export-Excel -Path $x -WorksheetName 'Fleet'
        @([pscustomobject]@{ Fqdn = 'uag1-adm.example.test'; Name = 'UAG5'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' }
          [pscustomobject]@{ Fqdn = 'uag2-adm.example.test'; Name = 'UAG6'; Environment = 'Prod'; Port = '9443'; IniFile = ''; Enabled = 'Y' }) | Export-Excel -Path $x -WorksheetName 'UAGs'
        $out = Join-Path $wd 'out'
        $r1 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Mode Export -Workbook '$x' -WorksheetName Fleet -OutputRoot '$out' -Credential `$global:Cred -ThrottleLimit 1" -WorkingDirectory $wd
        $r1.ExitCode | Should -Be 0 -Because $r1.Output
        $run = (Get-ChildItem (Join-Path $out 'runs') -Directory)[0].FullName
        # The manifest as a version before 0.11.6 wrote it: no sheet on record.
        $mp = Join-Path $run 'manifest.json'
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
        $m.parameters.WorksheetName | Should -Be 'Fleet'
        $m.parameters.PSObject.Properties.Remove('WorksheetName')
        [IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Prelude -Arguments "-Resume '$run' -WorksheetName UAGs -Credential `$global:Cred" -WorkingDirectory $wd
        $r2.ExitCode | Should -Be 0 -Because $r2.Output
        $f = Flat $r2.Lines
        $f | Should -Not -Match 'is not the sheet of the run being resumed' -Because 'with no sheet on record nothing is compared'
        $f | Should -Match '\[note\] row 3 \[UAG6\] is not part of the run being resumed and is left out' -Because 'the rows the run never had are left out all the same'
        $f | Should -Match '\[resume\] UAG5: exported earlier in this run, files present; skipped'
        @(Get-ChildItem (Join-Path $run 'state') -File | ForEach-Object Name) | Should -Be @('UAG5.json')
    }
}
