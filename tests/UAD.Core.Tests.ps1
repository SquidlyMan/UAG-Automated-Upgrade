# UAG-Automated-Deploy.ps1: the workbook contract, the run folder,
# the state files, the results and the fleet loop.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-core-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), @"
Fqdn,Name,Environment,Port,IniFile,Enabled,AuthMode,IdpGroup,Order,Pair,NewName,Color
uag2-adm.example.test,UAG2,Prod,9443,,Y,,,2,A,UAG2-2609,blue
uag1-adm.example.test,UAG1,Prod,9443,,Y,JWT,,1,A,,
uag3-adm.example.test,UAG3,DR,,,Y,Basic,lab,,,,
uag4-adm.example.test,UAG4,DR,9443,,Y,Kerberos,,x,,..,
"@)
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Workbook contract' {
    It 'reads the five new columns and names the unknown ones' {
        $rows = Import-UagWorkbook -Path (Join-Path $script:Work 'fleet.csv')
        $rows.Count | Should -Be 4
        $rows[0].Pair | Should -Be 'A'; $rows[0].NewName | Should -Be 'UAG2-2609'; $rows[1].AuthMode | Should -Be 'JWT'; $rows[2].IdpGroup | Should -Be 'lab'
        @(Test-UagWorkbookColumns -Path (Join-Path $script:Work 'fleet.csv')) | Should -Be @('Color')
    }
    It 'validates AuthMode, Order and NewName per row' {
        $rows = Import-UagWorkbook -Path (Join-Path $script:Work 'fleet.csv')
        @(Test-UagRowContract -Row $rows[0]).Count | Should -Be 0
        $e = @(Test-UagRowContract -Row $rows[3])
        ($e -join ';') | Should -Match "AuthMode 'Kerberos'"
        ($e -join ';') | Should -Match "Order 'x'"
        ($e -join ';') | Should -Match 'NewName'
        $saml = $rows[2].PSObject.Copy(); $saml.AuthMode = 'SAML'
        @(Test-UagRowContract -Row $saml).Count | Should -Be 0 -Because 'AuthMode SAML is accepted'
    }
    It 'sorts by Order with blank last and ties in sheet order' {
        $rows = Import-UagWorkbook -Path (Join-Path $script:Work 'fleet.csv')
        @(Get-UagOrderedRows -Rows $rows | ForEach-Object Name) | Should -Be @('UAG1', 'UAG2', 'UAG3', 'UAG4')
    }
}

Describe 'Run folder, manifest and state' {
    BeforeAll {
        $script:Rows = @(Import-UagWorkbook -Path (Join-Path $script:Work 'fleet.csv') | Select-Object -First 2)
        foreach ($r in $script:Rows) { $r.Port = 9443 }
        $script:Run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out') -Mode 'Export' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows $script:Rows -Parameters @{ ThrottleLimit = 2 }
    }
    It 'creates the stamped run folder with the manifest, the folders and one pending state per appliance' {
        $script:Run | Should -Match 'runs[\\/]\d{8}-\d{6}-export$'
        foreach ($d in 'state', 'export', 'deploy', 'import', 'verify') { Test-Path (Join-Path $script:Run $d) | Should -BeTrue }
        $m = Read-UagRunManifest -RunDir $script:Run
        $m.mode | Should -Be 'Export'; $m.version | Should -Be ([regex]::Match([IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1')), "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value); $m.workbook.sha256 | Should -Match '^[0-9a-f]{64}$'
        $m.parameters.ThrottleLimit | Should -Be 2
        @($m.appliances).Count | Should -Be 2
        (Get-UagState -RunDir $script:Run -Name 'UAG2').state | Should -Be 'pending'
    }
    It 'advances a state file with steps, files, identity and errors, masking secrets' {
        Register-Secret 'Sup3rSecretPw!'
        $st = Write-UagState -RunDir $script:Run -Row $script:Rows[0] -State 'exported' -Step 'export' -Result 'ok' -Detail 'saved Sup3rSecretPw!' -Files @('a.json') -Identity ([pscustomobject]@{ UagName = 'UAG2'; Ip0 = '192.0.2.20'; Ip1 = '' })
        $st.state | Should -Be 'exported'; $st.steps.export.result | Should -Be 'ok'; $st.steps.export.files | Should -Be @('a.json'); $st.identity.UagName | Should -Be 'UAG2'
        $st.steps.export.detail | Should -Not -Match 'Sup3rSecretPw'
        $st2 = Write-UagState -RunDir $script:Run -Row $script:Rows[0] -State 'failed' -Step 'verify' -Result 'failed' -ErrorText 'health 502'
        $st2.errors | Should -Be @('health 502'); $st2.steps.export.result | Should -Be 'ok'
        { Write-UagState -RunDir $script:Run -Row $script:Rows[0] -State 'bogus' } | Should -Throw
    }
    It 'writes results.csv and results.json' {
        Write-UagResults -RunDir $script:Run -Results @([pscustomobject]@{ Name = 'UAG1'; Environment = 'Prod'; Fqdn = 'f'; Step = 'export'; Result = 'ok'; DurationSec = 1.5; Files = @('x', 'y'); Detail = 'd'; Timestamp = 't' })
        $csv = Import-Csv (Join-Path $script:Run 'results.csv'); $csv[0].Evidence | Should -Be 'x;y'
        ((Get-Content (Join-Path $script:Run 'results.json') -Raw) | ConvertFrom-Json)[0].Result | Should -Be 'ok'
    }
}

Describe 'Fleet loop' {
    It 'runs the worker in process for ThrottleLimit 1 and in parallel runspaces above, with the script functions injected' {
        $rows = @([pscustomobject]@{ Name = 'A' }, [pscustomobject]@{ Name = 'B' }, [pscustomobject]@{ Name = 'C' })
        $worker = { param($Row, $Ctx) [pscustomobject]@{ Name = $Row.Name; Token = (ConvertTo-UagFileToken -Value "$($Row.Name):x"); Pid = [Environment]::CurrentManagedThreadId; Masked = (Protect-Text "k=$($Ctx.Secret)") } }
        Register-Secret 'Sup3rSecretPw!'
        $serial = @(Invoke-UagFleet -Rows $rows -Worker $worker -Context @{ Secret = 'Sup3rSecretPw!' } -ThrottleLimit 1 -FunctionNames @('ConvertTo-UagFileToken', 'Protect-Text', 'Register-Secret', 'Initialize-UiStyle', 'Get-WrappedLines'))
        @($serial | ForEach-Object Token) | Should -Be @('A_x', 'B_x', 'C_x')
        $parallel = @(Invoke-UagFleet -Rows $rows -Worker $worker -Context @{ Secret = 'Sup3rSecretPw!' } -ThrottleLimit 3 -FunctionNames @('ConvertTo-UagFileToken', 'Protect-Text', 'Register-Secret', 'Initialize-UiStyle', 'Get-WrappedLines'))
        @($parallel | Sort-Object Name | ForEach-Object Token) | Should -Be @('A_x', 'B_x', 'C_x')
        @($parallel | ForEach-Object Masked) | ForEach-Object { $_ | Should -Be 'k=********' }
    }
    It 'reads function text from the script by name' {
        $t = Get-UagFunctionText -Names @('Resolve-UagPort')
        $t | Should -Match 'function Resolve-UagPort'
        $t | Should -Match '\$script:UagStates'
        $t | Should -Not -Match 'function Invoke-UagExportRow'
    }
}

Describe 'Keyboard prompts (0.8.9)' {
    BeforeAll { $env:OMNISSA_UI_COLOR = '1'; Initialize-UiStyle; $script:E = [char]27 }
    AfterAll { $env:OMNISSA_UI_COLOR = '0'; Initialize-UiStyle }
    It 'writes the prompt in bold purple and the entry in green, returns the line, a SecureString with -AsSecureString' {
        function Read-Host { param([switch]$AsSecureString) if ($AsSecureString) { return (ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force) }; return 'CYCLE 2' }
        $out = . { $script:ans = Read-UiInput -Prompt "Type 'CYCLE 2' to continue" } 6>&1 | ForEach-Object { "$_" }
        $script:ans | Should -Be 'CYCLE 2'
        ($out -join '') | Should -Be "  $($script:E)[1;35mType 'CYCLE 2' to continue: $($script:E)[0m$($script:E)[92m$($script:E)[0m"
        $sec = . { $script:ss = Read-UiInput -Prompt 'root password' -AsSecureString } 6>&1
        $script:ss | Should -BeOfType [securestring]
        $script:ss.Length | Should -Be 14
    }
    It 'builds a credential from the two prompts, taking the offered user name on Enter and refusing an empty password' {
        $script:Answers = [System.Collections.Generic.Queue[object]]::new()
        function Read-Host { param([switch]$AsSecureString) return $script:Answers.Dequeue() }
        $script:Answers.Enqueue(''); $script:Answers.Enqueue((ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        $out = . { $script:c = Read-UiCredential -Message 'vCenter vc.example.test (the lookup)' -UserName 'administrator@vsphere.local' } 6>&1 | ForEach-Object { "$_" }
        $script:c | Should -BeOfType [pscredential]
        $script:c.UserName | Should -Be 'administrator@vsphere.local'
        $script:c.GetNetworkCredential().Password | Should -Be 'Sup3rSecretPw!'
        ($out -join "`n") | Should -Match 'vCenter vc\.example\.test \(the lookup\)'
        ($out -join "`n") | Should -Match 'User name \[administrator@vsphere\.local\]: '
        ($out -join "`n") | Should -Match 'Password for user administrator@vsphere\.local: '
        $script:Answers.Enqueue(' '); $script:Answers.Enqueue('admin'); $script:Answers.Enqueue([securestring]::new())
        $null = . { $script:c2 = Read-UiCredential -Message 'UAG local admin' } 6>&1
        $script:c2 | Should -BeNullOrEmpty -Because 'an empty password is refused; the caller throws'
    }
    It 'offers admin as the UAG local admin user name and takes it on Enter (0.8.10)' {
        function Test-UiInteractive { return $true }
        $script:Answers = [System.Collections.Generic.Queue[object]]::new()
        function Read-Host { param([switch]$AsSecureString) return $script:Answers.Dequeue() }
        $script:Answers.Enqueue(''); $script:Answers.Enqueue((ConvertTo-SecureString 'Sup3rSecretPw!' -AsPlainText -Force))
        $out = . { $script:c3 = Get-UagCredential -Message 'UAG local admin (used for every selected appliance)' } 6>&1 | ForEach-Object { "$_" }
        $script:c3.UserName | Should -Be 'admin'
        ($out -join "`n") | Should -Match 'User name \[admin\]: '
    }
}

Describe 'Console colors (0.8.16)' {
    BeforeAll { $script:E = [char]27; $script:Saved = $env:OMNISSA_UI_COLOR }
    AfterAll { Remove-Item Env:NO_COLOR -ErrorAction SilentlyContinue; $env:OMNISSA_UI_COLOR = '0'; Initialize-UiStyle }
    It 'does not read NO_COLOR: OMNISSA_UI_COLOR=1 colors with NO_COLOR=1 set' {
        $env:NO_COLOR = '1'; $env:OMNISSA_UI_COLOR = '1'
        Initialize-UiStyle
        $script:ui.Reset | Should -Be "$($script:E)[0m"
        $script:ui.Prompt | Should -Be "$($script:E)[1;35m"
    }
    It 'turns the colors off with OMNISSA_UI_COLOR=0 and with -Off, whatever else is set' {
        $env:OMNISSA_UI_COLOR = '0'; Initialize-UiStyle
        $script:ui.Reset | Should -Be ''; $script:ui.Warn | Should -Be ''
        $env:OMNISSA_UI_COLOR = '1'; Initialize-UiStyle -Off
        $script:ui.Reset | Should -Be ''; $script:ui.Prompt | Should -Be ''
    }
    It 'follows the console by default: colors unless the output is redirected' {
        Remove-Item Env:OMNISSA_UI_COLOR -ErrorAction SilentlyContinue; Remove-Item Env:NO_COLOR -ErrorAction SilentlyContinue
        Initialize-UiStyle
        [bool]$script:ui.Reset | Should -Be (-not [Console]::IsOutputRedirected)
    }
    It 'prints the help plain with -NoColor and colored without it when OMNISSA_UI_COLOR=1 (the child output is a pipe)' {
        $plain = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude "`$env:OMNISSA_UI_COLOR = '1'" -Arguments '-Help -NoColor'
        $plain.ExitCode | Should -Be 0
        $plain.Output | Should -Match 'Plain console output, no colors'
        $plain.Output | Should -Not -Match "$([regex]::Escape([string][char]27))\["
        $color = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude "`$env:OMNISSA_UI_COLOR = '1'" -Arguments '-Help'
        $color.ExitCode | Should -Be 0
        $color.Output | Should -Match "$([regex]::Escape([string][char]27))\[1;97;44m" -Because 'the banner of the help carries the Banner style'
    }
}

Describe 'Keyboard prompts at the end of the input (0.10.0)' {
    It 'Read-UiInput says when the input ended (Read-Host hands back nothing) and clears the flag at the next answer; the line stays a string' {
        $script:Lines = [System.Collections.Generic.Queue[object]]::new()
        function Read-Host { param([switch]$AsSecureString) return $script:Lines.Dequeue() }
        $script:Lines.Enqueue($null); $script:Lines.Enqueue(''); $script:Lines.Enqueue('typed')
        $a = . { Read-UiInput -Prompt 'q' } 6>$null
        $a | Should -BeOfType [string]; $a | Should -Be ''
        $script:UiInputEnded | Should -BeTrue -Because 'nothing at all came back: the input is closed, or redirected and at its end'
        $b = . { Read-UiInput -Prompt 'q' } 6>$null
        $b | Should -Be ''; $script:UiInputEnded | Should -BeFalse -Because 'an empty line is an answer (Enter)'
        (. { Read-UiInput -Prompt 'q' } 6>$null) | Should -Be 'typed'
        $script:UiInputEnded | Should -BeFalse
    }
    It 'Read-UiInput flags a password prompt which got nothing at all and hands the caller nothing' {
        function Read-Host { param([switch]$AsSecureString) return $null }
        $s = . { Read-UiInput -Prompt 'root password' -AsSecureString } 6>$null
        $s | Should -BeNullOrEmpty; $script:UiInputEnded | Should -BeTrue
        function Read-Host { param([switch]$AsSecureString) return (ConvertTo-SecureString 'Root1234!' -AsPlainText -Force) }
        $s2 = . { Read-UiInput -Prompt 'root password' -AsSecureString } 6>$null
        $s2 | Should -BeOfType [securestring]; $script:UiInputEnded | Should -BeFalse
    }
    It 'the new-password question takes two equal entries, asks again for a pair which is empty or differs, and never repeats without end' {
        # The keyboard: typed passwords from a queue; an empty queue is the end of the input. A question which
        # went on asking would read for ever, so the stub throws after 200 reads.
        $script:Typed = [System.Collections.Generic.Queue[string]]::new(); $script:Reads = 0
        function Read-Host { param([switch]$AsSecureString) $script:Reads++; if ($script:Reads -gt 200) { throw 'STUB: the question repeats without end' }; if ($script:Typed.Count -eq 0) { return $null }; return (ConvertTo-SecureString $script:Typed.Dequeue() -AsPlainText -Force) }
        function Set-Typed { $script:Typed.Clear(); $script:Reads = 0; foreach ($a in $args) { $script:Typed.Enqueue($a) } }
        Set-Typed 'Root1234!' 'Root1234!'
        $p = . { Read-UagNewPassword -Label 'root password' } 6>$null
        $p | Should -BeOfType [securestring]; (ConvertFrom-UagSecureString $p) | Should -Be 'Root1234!'; $script:Reads | Should -Be 2
        Set-Typed 'Root1234!' 'Root1234?' 'Root1234!' 'Root1234!'
        $out = . { $script:P2 = Read-UagNewPassword -Label 'root password' } 6>&1 | ForEach-Object { "$_" }
        (ConvertFrom-UagSecureString $script:P2) | Should -Be 'Root1234!'; $script:Reads | Should -Be 4
        @($out | Where-Object { $_ -match 'Entries are empty or do not match\. Try again\.' }).Count | Should -Be 1
        ($out -join "`n") | Should -Not -Match 'Root1234'
        # The input ended at the first prompt: one read, no confirmation, a plain error.
        Set-Typed
        { . { Read-UagNewPassword -Label 'root password' } 6>$null } | Should -Throw "No answer to 'root password': the input ended before an answer arrived (no console to ask at)."
        $script:Reads | Should -Be 1
        # The input ended at the confirmation.
        Set-Typed 'Root1234!'
        { . { Read-UagNewPassword -Label 'admin password' } 6>$null } | Should -Throw "No answer to 'admin password': the input ended*"
        $script:Reads | Should -Be 2
        # Pairs which never match: the ask limit ends the question.
        $script:UiAskLimit = 3
        try {
            Set-Typed 'a1' 'b1' 'a2' 'b2' 'a3' 'b3' 'Root1234!' 'Root1234!'
            { . { Read-UagNewPassword -Label 'root password' } 6>$null } | Should -Throw "No answer to 'root password': no usable answer after 3 attempts."
            $script:Reads | Should -Be 6
        } finally { $script:UiAskLimit = 20 }
    }
    It 'Read-UiCredential returns nothing when the input ends before a user name arrives, asking once' {
        $script:Asks = 0
        function Read-Host { param([switch]$AsSecureString) $script:Asks++; return $null }
        $script:c = 'unset'
        $null = . { $script:c = Read-UiCredential -Message 'vCenter vc.example.test' } 6>&1
        $script:c | Should -BeNullOrEmpty
        $script:Asks | Should -Be 1 -Because 'the user-name question no longer repeats for ever on a closed input'
    }
}

Describe 'State records of 0.10.0: the steps prepare, rename and guard, the restore result partial, the records prepared, oldVm and leftoverVm' {
    It 'writes and reads them back, masks a secret in a detail, and keeps the oldVm record with renamedTo' {
        $row = [pscustomobject]@{ Line = 2; Fqdn = 'uag1-adm.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'a.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = '' }
        $run = Join-Path $script:Work 'state-0100'; $null = New-Item -ItemType Directory -Path (Join-Path $run 'state') -Force
        Register-Secret 'VcPw1234!'
        $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Mode 'Cycle' -Step 'prepare' -Result 'ok' -Detail '2 key(s) set (target, ds), 0 section(s) left out; source /ini/a.ini' -Extra @{ prepared = @{ source = '/ini/a.ini'; sourceSha256 = ('a' * 64); file = 'deploy/UAG1/UAG1NEW.prepared.ini'; fills = @(@{ Section = 'General'; Key = 'ds'; Value = 'DS1'; Origin = "discovered from VM 'UAG1' (datastore DS1)"; Action = 'inserted' }); dropped = @() } }
        $null = Write-UagState -RunDir $run -Row $row -State 'exported' -Step 'rename' -Result 'ok' -Detail "'UAG1' (vm-1) renamed to 'UAG1-old'" -Extra @{ oldVm = @{ name = 'UAG1'; id = 'vm-1'; powerStateBefore = 'POWERED_ON'; renamedTo = 'UAG1-old' } }
        $null = Write-UagState -RunDir $run -Row $row -State 'failed' -Step 'guard' -Result 'failed' -Detail 'not launched: VcPw1234! must never show' -ErrorText 'not launched'
        $st = Write-UagState -RunDir $run -Row $row -Step 'restore' -Result 'partial' -Detail 'the old VM serves under its suffixed name' -Extra @{ leftoverVm = @{ id = 'vm-10'; name = 'UAG1'; powerState = 'POWERED_OFF'; at = (Get-Date).ToString('o') } }
        $st.state | Should -Be 'failed'
        foreach ($s in 'prepare', 'rename') { $st.steps.$s.result | Should -Be 'ok' }
        $st.steps.guard.result | Should -Be 'failed'; $st.steps.restore.result | Should -Be 'partial'
        $st.steps.guard.detail | Should -Not -Match 'VcPw1234'
        $back = Get-UagState -RunDir $run -Name 'UAG1'
        $back.prepared.file | Should -Be 'deploy/UAG1/UAG1NEW.prepared.ini'; @($back.prepared.fills).Count | Should -Be 1; $back.prepared.fills[0].Key | Should -Be 'ds'
        $back.oldVm.id | Should -Be 'vm-1'; $back.oldVm.name | Should -Be 'UAG1'; $back.oldVm.renamedTo | Should -Be 'UAG1-old'
        $back.leftoverVm.id | Should -Be 'vm-10'
        $rec = Get-UagOldVmRecord -State $back
        $rec.Id | Should -Be 'vm-1'; $rec.Name | Should -Be 'UAG1'; $rec.RenamedTo | Should -Be 'UAG1-old'
        Get-UagOldVmRecord -State (Get-UagState -RunDir $run -Name 'NOPE') | Should -BeNullOrEmpty
        Get-UagCycleRowOutcome -State $back | Should -Be 'actionNeeded' -Because 'a restore which left the suffix needs the operator'
    }
}

Describe 'The help of 0.10.0' {
    BeforeAll {
        $script:HelpRun = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Arguments '-Help -NoColor'
        $script:HelpLines = @($script:HelpRun.Lines)
        $script:HelpFlat = ($script:HelpRun.Output -replace '\s+', ' ')
    }
    It 'prints within 78 columns, names the version and has the three new pages' {
        $script:HelpRun.ExitCode | Should -Be 0
        @($script:HelpLines | Where-Object { $_.Length -gt 78 }) | Should -BeNullOrEmpty
        $version = [regex]::Match([IO.File]::ReadAllText($script:Script), "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value
        $version | Should -Match '^\d+\.\d+\.\d+$'
        $script:HelpRun.Output | Should -Match ('UAG-Automated-Deploy\.ps1 ' + [regex]::Escape($version) + ' ')
        foreach ($page in 'GUIDED INPUT', 'PLACEMENT AND THE PREPARED INI', 'VCENTER') { @($script:HelpLines | Where-Object { $_.Trim() -ceq $page }).Count | Should -Be 1 -Because "the page $page" }
    }
    It 'has an entry for each of the twelve new parameters' {
        $from = [array]::IndexOf(@($script:HelpLines | ForEach-Object { $_.Trim() }), 'PARAMETERS'); $to = [array]::IndexOf(@($script:HelpLines | ForEach-Object { $_.Trim() }), 'EXAMPLES')
        $from | Should -BeGreaterThan 0; $to | Should -BeGreaterThan $from
        $page = @($script:HelpLines[$from..$to])
        foreach ($p in '-OvaPath <file or URL>', '-VCenter <host[:port]>', '-DatacenterFolder <path>', '-NoPlacementDiscovery', '-RenameOld', '-OldVmSuffix <text>', '-ForcePowerOff',
                       '-VerifyVCenterCertificate', '-IntelligenceCredentials <hashtable>', '-NoIntelligence', '-Guide', '-NoGuide') {
            @($page | Where-Object { $_ -match ('^\s{2}' + [regex]::Escape($p) + '(\s|$)') }).Count | Should -Be 1 -Because "the PARAMETERS page has one entry starting with $p"
        }
    }
    It 'says the four changed defaults in plain words: the question before a hard power-off, the certificate default with its switch, the guided questions' {
        $script:HelpFlat | Should -Match 'The certificate of vCenter is NOT verified by default \(0\.10\.0\)'
        $script:HelpFlat | Should -Match '-VerifyVCenterCertificate'
        $script:HelpFlat | Should -Match 'The hard power-off question \(0\.10\.0\)'
        $script:HelpFlat | Should -Match 'With no console \(a scheduler, a pipe\) or with -NoGuide nothing is asked'
        $script:HelpFlat | Should -Match 'Virtual machine > Edit inventory > Rename' -Because 'the vCenter privilege of the rename'
    }
    It 'names the author and the three contributors on the ABOUT page, and thanks the testers' {
        $script:HelpFlat | Should -Match ([regex]::Escape('Author: Dean Flaming. Contributors: Nguyen Kim (the original scripts the suite grew from), Chad Ingram (testing, and placement discovery, -RenameOld and the vCenter 6.x support, taken from Chad''s UAG-Replace) and Graeme Gordon (the ideas behind the settings file, -Pick and the passwords of the extra Admin UI users, from Graeme''s BulkDeployUAG; ideas only, no code was copied). Thanks to everyone who tested the tool and sent feedback.'))
        $about = $script:HelpFlat.Substring($script:HelpFlat.IndexOf('Author: Dean Flaming.'), 480)
        $about | Should -Not -Match '(?i)\b(architect|engineer|manager|director|staff|employee)\b'
    }
}
