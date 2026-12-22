# UAG-Automated-Deploy.ps1 0.11.22, one Describe per area (the rows and records of a run, a resume
# from an open run folder, the settings file and the guided walk, the paths a
# run cannot use). Nothing here reaches a network, an appliance, a vCenter or
# OVF Tool, and every password is made up for the test.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    . $script:OfflineDefault
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:RequestTimeout = 30
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix01122-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 3>&1 | ForEach-Object { "$_" }) }
    function Flat([object[]]$Lines) { return ((@($Lines) -join ' ') -replace '\s+', ' ').Trim() }
    function New-Folder([string]$Name) { $d = Join-Path $script:Work $Name; $null = New-Item -ItemType Directory -Path $d -Force; return $d }
    $script:Head = 'Fqdn,Name,Environment,Port,IniFile,Enabled'
    $script:Pre = "function global:Invoke-RestMethod { throw 'no network in a test' }`nfunction global:Invoke-WebRequest { throw [System.Net.Http.HttpRequestException]::new('TEST: connection refused') }`n" +
                  '$cred = [pscredential]::new("admin", (ConvertTo-SecureString "Fix01122-Pw!" -AsPlainText -Force))' + "`n"
}
AfterAll { if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue } }

Describe 'The rows and the records of a run' {
    It 'two names giving one file name are refused in the plan, naming both rows' {
        $d = New-Folder 'names'
        [IO.File]::WriteAllText((Join-Path $d 'w.csv'), "$($script:Head)`na.example.test,uag/1,Prod,9443,,Y`nb.example.test,uag_1,Prod,9443,,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Mode Export -Workbook '$d/w.csv' -OutputRoot '$d/out' -Credential `$cred -ThrottleLimit 1 -NoGuide" -WorkingDirectory $d
        (Flat $r.Lines) | Should -Match "Name 'uag_1' and Name 'uag/1' \(row 2\) give one file name \('uag_1'\)" -Because $r.Output
        $r.ExitCode | Should -Be 1
        Test-Path -LiteralPath (Join-Path $d 'out/runs') | Should -BeFalse -Because 'nothing ran'
    }
    It 'an empty state file is an error naming the file, never a row not started' {
        $d = New-Folder 'state'; $null = New-Item -ItemType Directory -Path (Join-Path $d 'state') -Force
        [IO.File]::WriteAllText((Join-Path $d 'state/UAG1.json'), '')
        { Get-UagState -RunDir $d -Name 'UAG1' } | Should -Throw "*UAG1.json' is empty: the script cannot tell where 'UAG1' stands*"
        Get-UagState -RunDir $d -Name 'UAG2' | Should -BeNullOrEmpty
    }
    It 'a record is written next to its place and moved over it; nothing is left beside it' {
        $d = New-Folder 'atomic'; $p = Join-Path $d 'a.json'
        Write-UagRecordFile -Path $p -Text '{"a":1}'
        Write-UagRecordFile -Path $p -Text '{"a":2}'
        [IO.File]::ReadAllText($p) | Should -BeExactly '{"a":2}'
        @(Get-ChildItem -LiteralPath $d -Force | ForEach-Object Name) | Should -Be @('a.json')
    }
    It 'results.csv: a cell a spreadsheet reads as a formula gets an apostrophe; the JSON keeps the text' {
        $d = New-Folder 'csv'
        $row = [pscustomobject]@{ Name = '=1+1'; Environment = '@x'; Fqdn = 'a.example.test'; Step = 'export'; Result = 'ok'; DurationSec = 1.5; Files = @(); Detail = '-2 rows'; Timestamp = '2026-12-22T00:00:00Z' }
        Write-UagResults -RunDir $d -Results @($row)
        $c = @(Import-Csv -LiteralPath (Join-Path $d 'results.csv'))[0]
        $c.Name | Should -BeExactly "'=1+1"; $c.Environment | Should -BeExactly "'@x"; $c.Detail | Should -BeExactly "'-2 rows"; $c.Fqdn | Should -BeExactly 'a.example.test'
        @(Get-Content -LiteralPath (Join-Path $d 'results.json') -Raw | ConvertFrom-Json)[0].Name | Should -BeExactly '=1+1'
    }
    It 'the host header list changes by content: an address held twice does not hide a new one' {
        @(Merge-UagHostHeaderList -Old @('a', 'a') -New @('b')) | Should -Be @('a', 'b')
        Merge-UagHostHeaderList -Old @('a', 'b') -New @('B') | Should -BeNullOrEmpty
    }
    It 'no wait and no duration of the script reads two local times against each other' {
        $bad = [System.Collections.Generic.List[string]]::new()
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
        foreach ($b in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -in @('Minus', 'Ige', 'Ilt', 'Igt', 'Ile') -and $n.Left.Extent.Text -eq '(Get-Date)' }, $true)) { $bad.Add("$($b.Extent.StartLineNumber): $($b.Extent.Text)") }
        # The lifted region stays as its source has it.
        $text = [IO.File]::ReadAllText($script:Script)
        $from = ($text.Substring(0, $text.IndexOf('# region Lifted')) -split "`n").Count; $to = ($text.Substring(0, $text.IndexOf('# endregion Lifted')) -split "`n").Count
        @($bad | Where-Object { $l = [int]($_ -split ':')[0]; $l -lt $from -or $l -gt $to }) | Should -Be @()
    }
    It 'a user name which is a registered secret is masked in the audit log' {
        $d = New-Folder 'audit'; $script:AuditPath = Join-Path $d 'a.log'; $script:AuditWritten = $false; $script:RunStarted = Get-Date
        try {
            Register-Secret 'Typed-As-User-9!'
            Write-AuditEntry -Outcome 'SUCCESS' -User 'Typed-As-User-9!'
            [IO.File]::ReadAllText($script:AuditPath) | Should -Not -Match 'Typed-As-User-9'
        } finally { $script:AuditPath = $null; $script:AuditWritten = $true }
    }
    It 'two hidden names of one length are both hidden' {
        Hide-UagSecretNameText -Text 'x aaaaaa y bbbbbb' -Names @('aaaaaa', 'bbbbbb') | Should -BeExactly 'x (name hidden) y (name hidden)'
    }
}

Describe 'The folder of the package for its .cfg (macOS and Linux)' {
    It 'is made for the current user alone, and closed when it is this user''s' -Skip:$IsWindows {
        $p = Join-Path $script:Work 'Omnissa'
        Protect-UagOmnissaDir -Path $p | Should -BeExactly ''
        [string][IO.File]::GetUnixFileMode($p) | Should -Be 'UserExecute, UserWrite, UserRead'
        & chmod 755 $p
        Protect-UagOmnissaDir -Path $p | Should -BeExactly ''
        [string][IO.File]::GetUnixFileMode($p) | Should -Be 'UserExecute, UserWrite, UserRead'
    }
    It 'a link is left as it is, and the text names the file and what it holds' -Skip:$IsWindows {
        $real = New-Folder 'elsewhere'; & chmod 755 $real; $p = Join-Path $script:Work 'OmnissaLink'
        $null = New-Item -ItemType SymbolicLink -Path $p -Target $real
        $t = Protect-UagOmnissaDir -Path $p
        $t | Should -Match 'is not closed to other users of this computer \(it is a link\)'
        $t | Should -Match '<name>\.cfg there while OVF Tool runs, and this file holds the settings of the new appliance with their passwords in clear'
        [string][IO.File]::GetUnixFileMode($real) | Should -Match 'OtherRead'
    }
    It 'does nothing on Windows, where the folder lies in the profile of the user' { Protect-UagOmnissaDir -Path (Join-Path $script:Work 'none') -OnWindows $true | Should -BeExactly ''; Test-Path (Join-Path $script:Work 'none') | Should -BeFalse }
}

Describe 'A resume from a run folder others can write' {
    BeforeAll {
        # A Deploy run folder, made by a plan which never launched: the run is started by its
        # own function, so the manifest has the form of a run.
        function New-OpenRun([string]$Name, [hashtable]$Parameters, [string]$ModeText = '755') {
            $d = New-Folder $Name
            [IO.File]::WriteAllText((Join-Path $d 'w.csv'), "$($script:Head)`na.example.test,UAG1,Prod,9443,,Y`n")
            $row = @(Import-UagWorkbook -Path (Join-Path $d 'w.csv'))[0]
            $run = Initialize-UagRun -OutputRoot (Join-Path $d 'out') -Mode 'Verify' -WorkbookPath (Join-Path $d 'w.csv') -Rows @($row) -Parameters $Parameters 6>$null
            & chmod $ModeText $run
            return [pscustomobject]@{ Dir = $d; Run = $run }
        }
    }
    It 'which values name a program or a host' {
        Test-UagResumePlace ([pscustomobject]@{ Name = 'UagDeployScript'; Value = '/x/uagdeploy.ps1' }) | Should -BeTrue
        Test-UagResumePlace ([pscustomobject]@{ Name = 'Browser'; Value = 'Chrome' }) | Should -BeFalse
        Test-UagResumePlace ([pscustomobject]@{ Name = 'Browser'; Value = '/x/chrome' }) | Should -BeTrue
        Test-UagResumePlace ([pscustomobject]@{ Name = 'Only'; Value = 'UAG1' }) | Should -BeFalse
        Get-UagOpenRunFolderText -Mode 'Deploy' | Should -Match 'what this resume deploys and where its passwords go'
        Get-UagPlacesNotTakenText -Parameters @() | Should -BeExactly ''
    }
    It 'with nobody to ask: the warning, the values not taken back and named, the rest taken back' -Skip:$IsWindows {
        $o = New-OpenRun 'open1' @{ SkipCertificateCheck = $true; Browser = '/x/planted'; TimeoutSec = 7 }
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Resume '$($o.Run)' -Workbook '$($o.Dir)/w.csv' -Credential `$cred -ThrottleLimit 1 -NoVCenterCheck -NoGuide" -WorkingDirectory $o.Dir
        $f = Flat $r.Lines
        $f | Should -Match '\[warn\] the run folder is not restricted to the current user' -Because $r.Output
        $f | Should -Match '\[note\] the values the manifest of this run folder records for (-Browser, -SkipCertificateCheck|-SkipCertificateCheck, -Browser) are not taken back'
        $f | Should -Match '\[resume\] from the run, not given again: [^\[]*-TimeoutSec'
        $f | Should -Not -Match '\[resume\] from the run, not given again: [^\[]*-SkipCertificateCheck'
        $f | Should -Not -Match '/x/planted'
    }
    It 'with nobody to ask and no -Workbook the resume stops, naming what to give again; nothing is asked of any host' -Skip:$IsWindows {
        # A workbook others could have put into the manifest names the hosts the passwords go to.
        $o = New-OpenRun 'open2' @{ SkipCertificateCheck = $true; TimeoutSec = 7 }
        $m = Join-Path $o.Run 'manifest.json'
        $j = Get-Content -LiteralPath $m -Raw | ConvertFrom-Json; $j.workbook.path = (Join-Path $o.Dir 'planted.csv')
        [IO.File]::WriteAllText($m, ($j | ConvertTo-Json -Depth 20))
        [IO.File]::WriteAllText((Join-Path $o.Dir 'planted.csv'), "$($script:Head)`nplanted.example.test,UAG1,Prod,9443,,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Resume '$($o.Run)' -Credential `$cred -ThrottleLimit 1 -NoVCenterCheck -NoGuide" -WorkingDirectory $o.Dir
        $f = Flat $r.Lines
        $f | Should -Match '-Resume: the run folder is not restricted to the current user, .* -Workbook is not taken back: give it again on this resume, with -SkipCertificateCheck where the run needs it\. Nothing was done\.' -Because $r.Output
        $f | Should -Not -Match 'connection refused|planted\.example\.test'; $r.ExitCode | Should -Be 1
    }
    It 'a folder of the current user alone: every value is taken back, with no word on the folder' -Skip:$IsWindows {
        $o = New-OpenRun 'closed' @{ SkipCertificateCheck = $true; TimeoutSec = 7 } '700'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Resume '$($o.Run)' -Credential `$cred -ThrottleLimit 1 -NoVCenterCheck -NoGuide" -WorkingDirectory $o.Dir
        (Flat $r.Lines) | Should -Not -Match 'not restricted to the current user' -Because $r.Output
        (Flat $r.Lines) | Should -Match '\[resume\] from the run, not given again: [^\[]*-SkipCertificateCheck'
    }
    It 'on a console the values are shown, and only the whole word yes takes them back' -Skip:$IsWindows {
        foreach ($answer in 'yes', 'no') {
            $o = New-OpenRun "ask-$answer" @{ SkipCertificateCheck = $true; TimeoutSec = 7 }
            $r = Invoke-ScriptOnConsole -Prelude $script:Pre -Arguments "-Resume '$($o.Run)' -Workbook '$($o.Dir)/w.csv' -Credential `$cred -ThrottleLimit 1 -NoVCenterCheck" -Answers @($answer) -WorkingDirectory $o.Dir
            $r.Flat | Should -Match 'Its manifest names, for this resume: -SkipCertificateCheck True' -Because $r.Output
            $r.Flat | Should -Match 'Take these values back\?'
            if ($answer -eq 'yes') { $r.Flat | Should -Match '\[resume\] from the run, not given again: [^\[]*-SkipCertificateCheck'; $r.Flat | Should -Not -Match 'not taken back' }
            else { $r.Flat | Should -Match 'the value the manifest of this run folder records for -SkipCertificateCheck is not taken back' }
        }
    }
    It 'on a console the workbook of the manifest is shown first, and a no stops the resume' -Skip:$IsWindows {
        $o = New-OpenRun 'ask-workbook' @{ TimeoutSec = 7 }
        $r = Invoke-ScriptOnConsole -Prelude $script:Pre -Arguments "-Resume '$($o.Run)' -Credential `$cred -ThrottleLimit 1 -NoVCenterCheck" -Answers @('no') -WorkingDirectory $o.Dir
        $r.Flat | Should -Match 'Its manifest names, for this resume: -Workbook ' -Because $r.Output
        $r.Flat | Should -Match '-Workbook is not taken back: give it again on this resume'
    }
    It 'Deploy and Cycle need -SkipCertificateCheck again too, or its $false; the other modes go on with a note' {
        $main = [IO.File]::ReadAllText($script:Script)
        $main | Should -Match ([regex]::Escape("(`$_ -eq '-SkipCertificateCheck' -and `$Mode -in @('Deploy', 'Cycle'))")) -Because 'in place the old appliance went down for a replacement the run could not verify'
        $main | Should -Match ([regex]::Escape('-SkipCertificateCheck:$false verifies the certificates of the appliances instead'))
    }
}

Describe 'The settings file, the walk and the paths a run cannot use' {
    It 'a resume reads the workbook of its run, whatever the settings file names' {
        $d = New-Folder 'wb'
        [IO.File]::WriteAllText((Join-Path $d 'a.csv'), "$($script:Head)`na.example.test,UAG1,Prod,9443,,Y`n")
        [IO.File]::WriteAllText((Join-Path $d 'b.csv'), "$($script:Head)`nb.example.test,UAG2,Prod,9443,,Y`n")
        [IO.File]::WriteAllText((Join-Path $d 's.json'), '{ "Workbook": "b.csv" }')
        $common = "-Credential `$cred -ThrottleLimit 1 -NoGuide -SettingsFile '$d/s.json'"
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Mode Export -Workbook '$d/a.csv' -OutputRoot '$d/out' $common" -WorkingDirectory $d
        $run = @(Get-ChildItem -LiteralPath (Join-Path $d 'out/runs') -Directory)[0].FullName
        $r2 = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Resume '$run' $common" -WorkingDirectory $d
        $f = Flat $r2.Lines
        $f | Should -Match 'UAG1' -Because "$($r.Output)`n$($r2.Output)"
        $f | Should -Not -Match 'UAG2|No row selected|the workbook changed since|Workbook = '
    }
    It 'the folder of the INI files typed in the walk is kept when the settings file names another one' {
        $d = New-Folder 'walk'; $null = New-Item -ItemType Directory -Path (Join-Path $d 'ini-old') -Force
        [IO.File]::WriteAllText((Join-Path $d 'w.csv'), "$($script:Head)`na.example.test,UAG1,Prod,9443,a.ini,Y`n")
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        function Read-UiPath { param($Prompt, $Kind, [switch]$MustExist, [switch]$AllowUrl, [switch]$AllowEmpty, [switch]$CreateOk, $Default, $Filter) $script:Asked.Add("$Prompt|$Default"); return $script:Typed }
        $given = @{ Mode = 'Verify'; Workbook = (Join-Path $d 'w.csv'); OutputRoot = $d; Only = @('UAG1') }
        $files = [ordered]@{ IniFolder = (Join-Path $d 'ini-old') }
        $script:Typed = $d
        $w = $null; $null = Out-Lines { $script:Walk = Invoke-UagGuidedWalk -Given $given -DefaultOutputRoot $d -WorksheetName 'UAGs' -Defaults $files }
        $script:Walk.Answers['IniFolder'] | Should -BeExactly $d -Because 'the folder of the workbook is not the default in effect here'
        ($script:Asked -join "`n") | Should -Match ([regex]::Escape("|$(Join-Path $d 'ini-old')")) -Because 'the question shows the value Enter takes'
        $script:Typed = (Join-Path $d 'ini-old')
        $null = Out-Lines { $script:Walk = Invoke-UagGuidedWalk -Given $given -DefaultOutputRoot $d -WorksheetName 'UAGs' -Defaults $files }
        $script:Walk.Answers.Keys | Should -Not -Contain 'IniFolder'
        $w | Should -BeNullOrEmpty
    }
    It 'with no home folder -Help prints, and a run names -OutputRoot' -Skip:$IsWindows {
        $out = @(& env -u HOME pwsh -NoLogo -NoProfile -File $script:Script -Help -NoColor 2>&1 | ForEach-Object { "$_" })
        $LASTEXITCODE | Should -Be 0; ($out -join "`n") | Should -Match 'PARAMETERS'
        $out = @('' | & env -u HOME pwsh -NoLogo -NoProfile -File $script:Script -Mode Export -Workbook x.csv -NoGuide -NoColor -NoSettingsFile 2>&1 | ForEach-Object { "$_" })
        (Flat $out) | Should -Match 'no output folder: .* Give -OutputRoot <folder>'
    }
    It 'a log path and an output folder which cannot be made name their parameter' {
        $d = New-Folder 'paths'; [IO.File]::WriteAllText((Join-Path $d 'file'), 'x')
        [IO.File]::WriteAllText((Join-Path $d 'w.csv'), "$($script:Head)`na.example.test,UAG1,Prod,9443,,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Mode Export -Workbook '$d/w.csv' -OutputRoot '$d/out' -Credential `$cred -NoGuide -AuditLog '$d/file/sub/a.log'" -WorkingDirectory $d
        (Flat $r.Lines) | Should -Match '-AuditLog: the folder .* cannot be created'; $r.ExitCode | Should -Be 1; $r.Output | Should -Not -Match 'Exception calling|\+ CategoryInfo'
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Mode Export -Workbook '$d/w.csv' -OutputRoot '$d/file' -Credential `$cred -NoGuide -ThrottleLimit 1" -WorkingDirectory $d
        (Flat $r.Lines) | Should -Match '-OutputRoot: the run folder .* cannot be written'; $r.ExitCode | Should -Be 1
    }
    It 'an INI folder which is not there does not stop a mode which reads none' {
        $d = New-Folder 'inifolder'
        [IO.File]::WriteAllText((Join-Path $d 'w.csv'), "$($script:Head)`na.example.test,UAG1,Prod,9443,,Y`n")
        $r = Invoke-ScriptInChild -Script 'UAG-Automated-Deploy.ps1' -Prelude $script:Pre -Arguments "-Mode Export -Workbook '$d/w.csv' -OutputRoot '$d/out' -Credential `$cred -NoGuide -ThrottleLimit 1 -IniFolder '$d/nope'" -WorkingDirectory $d
        (Flat $r.Lines) | Should -Match '\[ignored\] -IniFolder'
        Test-Path -LiteralPath (Join-Path $d 'out/runs') | Should -BeTrue -Because $r.Output
    }
}
