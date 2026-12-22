# UAG-Automated-Deploy.ps1 0.10.1: the vCenter client, the child process and
# the INI lint: the character relay of the serial child (a prompt shows before
# its answer is typed), no value of the run in the child command and the VM
# name refused with a quote, the lint quoting no value and registering the
# INI's secrets, the vCenter servers named before a login, no temporary copy
# of a prepared text, the stale launch copies and the private folder, the
# power state read once more after a hard stop, an old VM off on a resume, the
# SOAPAction, the network looked up by id. Nothing here reaches a network:
# every vCenter call is a stub, and the child processes are stand-ins started
# from this machine's pwsh.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:ScriptFile = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:ScriptFile)
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0101-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Pwsh = [Environment]::ProcessPath
    # The INI key names of the fake credentials are built from this word, so a
    # scan of the tree for secrets reads no literal assignment.
    $script:Pw = 'Pass' + 'word'
    [IO.File]::WriteAllText((Join-Path $script:Work 'fleet.csv'), "Fqdn,Name,Environment,Port,IniFile,Enabled`nold1.example.test,UAG1,Prod,9443,good-twonic.ini,Y`n")
    # The console text of Write-Host records (6>&1) as the console shows it: a
    # record written with -NoNewline is followed by nothing.
    function ConvertTo-ConsoleText([object[]]$Records) {
        $sb = [System.Text.StringBuilder]::new()
        foreach ($r in $Records) {
            $m = if ($r -is [System.Management.Automation.InformationRecord]) { $r.MessageData } else { $r }
            if ($m -is [System.Management.Automation.HostInformationMessage]) { [void]$sb.Append([string]$m.Message); if (-not $m.NoNewLine) { [void]$sb.Append("`n") } }
            else { [void]$sb.Append([string]$m).Append("`n") }
        }
        return $sb.ToString()
    }
    # 0.10.1: the longest start of a secret, 4 characters
    # or more, found in a text; '' when none. The value found is named by its
    # length only.
    function Get-SecretPrefixLeak([string]$Text, [string[]]$Secrets) {
        foreach ($sec in $Secrets) {
            for ($k = $sec.Length; $k -ge 4; $k--) { if ($Text.Contains($sec.Substring(0, $k))) { return "the first $k characters of a secret of $($sec.Length)" } }
        }
        return ''
    }
    # The screen a console shows for a text: CR, LF, backspace and ESC[K
    # (erase to the end of the line) honored, every other escape sequence dropped.
    function ConvertTo-ScreenText([string]$Text) {
        $lines = [System.Collections.Generic.List[System.Text.StringBuilder]]::new(); $lines.Add([System.Text.StringBuilder]::new()); $col = 0
        $i = 0
        while ($i -lt $Text.Length) {
            $ch = $Text[$i]
            if ($ch -eq [char]27) {
                $m = [regex]::Match($Text.Substring($i), '^\x1b\[[0-9;?]*([A-Za-z])')
                if ($m.Success) { if ($m.Groups[1].Value -eq 'K') { $cur = $lines[$lines.Count - 1]; if ($cur.Length -gt $col) { [void]$cur.Remove($col, $cur.Length - $col) } }; $i += $m.Length; continue }
            }
            $cur = $lines[$lines.Count - 1]
            if ($ch -eq [char]13) { $col = 0 }
            elseif ($ch -eq [char]10) { $lines.Add([System.Text.StringBuilder]::new()); $col = 0 }
            elseif ($ch -eq [char]8) { if ($col -gt 0) { $col-- } }
            else {
                while ($cur.Length -lt $col) { [void]$cur.Append(' ') }
                if ($col -lt $cur.Length) { $cur[$col] = $ch } else { [void]$cur.Append($ch) }
                $col++
            }
            $i++
        }
        return (@($lines | ForEach-Object { $_.ToString().TrimEnd() }) -join "`n")
    }
    # The relay fed chunk by chunk, with a pause (the partial flush) after each one.
    function Invoke-RelayFeed([string[]]$Chunks, [bool]$Vt) {
        $s = New-UagChildRelayState; $s.Vt = $Vt
        $rec = . { foreach ($c in $Chunks) { Add-UagChildRelayChunk -State $s -Chunk $c; Write-UagChildRelayPending -State $s; Write-UagChildRelayPending -State $s }; Complete-UagChildRelay -State $s } 6>&1
        return (ConvertTo-ConsoleText @($rec))
    }
    function New-Row([hashtable]$Over) {
        $r = [pscustomobject]@{ Line = 2; Fqdn = 'old1.example.test'; Name = 'UAG1'; Environment = 'Prod'; Port = 9443; IniFile = 'good-twonic.ini'; Enabled = 'Y'; AuthMode = ''; IdpGroup = ''; Order = $null; Pair = ''; NewName = ''; VmName = '' }
        foreach ($k in $Over.Keys) { $r.$k = $Over[$k] }
        return $r
    }
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'the serial child relayed by character (Invoke-UagChildProcess)' {
    It 'shows a prompt without a line end before the answer is typed, reads the answer from the keyboard (standard input), masks a registered secret and keeps the progress rewrite' {
        $dir = Join-Path $script:Work 'p1'; $null = New-Item -ItemType Directory -Path $dir -Force
        # The stand-in child: a progress run, a secret, then a prompt with no line end and a read of one line.
        $child = Join-Path $dir 'child.ps1'
        [IO.File]::WriteAllText($child, @'
[Console]::Out.Write("Disk progress: 10%`rDisk progress: 60%`r`n")
Write-Host 'secret line pw=VcPw1234!x end'
Write-Host 'Enter X: ' -NoNewline
$x = [Console]::In.ReadLine()
Write-Host "got $x"
exit 7
'@)
        # The driver: this script's functions, the secret registered, the child through the relay.
        $driver = Join-Path $dir 'driver.ps1'
        $helpers = Join-Path $script:RepoRoot 'tests' 'Helpers' 'UagTestSupport.ps1'
        [IO.File]::WriteAllText($driver, @"
. '$($helpers.Replace("'", "''"))'
. (Get-ScriptFunctionScriptBlock '$($script:ScriptFile.Replace("'", "''"))')
Initialize-UiStyle
Register-Secret 'VcPw1234!x'
`$code = Invoke-UagChildProcess -FilePath '$($script:Pwsh.Replace("'", "''"))' -ArgumentList @('-NoProfile', '-NonInteractive', '-File', '$($child.Replace("'", "''"))') -WorkingDirectory '$($dir.Replace("'", "''"))'
Write-Host "EXIT=`$code"
"@)
        $psi = [System.Diagnostics.ProcessStartInfo]::new($script:Pwsh)
        foreach ($a in '-NoProfile', '-NonInteractive', '-File', $driver) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardInput = $true; $psi.RedirectStandardError = $true
        $psi.Environment['OMNISSA_UI_COLOR'] = '0'
        $p = [System.Diagnostics.Process]::Start($psi)
        $out = [System.Text.StringBuilder]::new()
        $buf = [char[]]::new(1024)
        $deadline = (Get-Date).AddSeconds(90)
        $seenBeforeInput = $false
        $task = $p.StandardOutput.ReadAsync($buf, 0, $buf.Length)
        try {
            while ((Get-Date) -lt $deadline) {
                if ($task.Wait(100)) {
                    $n = $task.Result; if ($n -le 0) { break }
                    [void]$out.Append([string]::new($buf, 0, $n))
                    $task = $p.StandardOutput.ReadAsync($buf, 0, $buf.Length)
                }
                if ($out.ToString().Contains('Enter X: ')) { $seenBeforeInput = $true; break }
            }
            $before = $out.ToString()
            # The answer is typed only now, after the prompt reached the relay's output.
            $p.StandardInput.WriteLine('hello'); $p.StandardInput.Close()
            while ((Get-Date) -lt $deadline) {
                if ($task.Wait(200)) {
                    $n = $task.Result; if ($n -le 0) { break }
                    [void]$out.Append([string]::new($buf, 0, $n))
                    $task = $p.StandardOutput.ReadAsync($buf, 0, $buf.Length)
                }
            }
            $null = $p.WaitForExit(30000)
        } finally { if (-not $p.HasExited) { $p.Kill($true) } }
        $all = $out.ToString()
        $seenBeforeInput | Should -BeTrue -Because "the prompt has no line end and must show before the answer is typed; output so far: $before"
        $before | Should -Not -Match 'got hello'
        $all | Should -Match 'Enter X: got hello'
        $all.IndexOf('Enter X: ') | Should -BeLessThan $all.IndexOf('got hello')
        $all | Should -Match 'EXIT=7' -Because 'the exit code of the child is returned'
        $all | Should -Not -Match 'VcPw1234'
        $all | Should -Match 'secret line pw=\*{8} end'
        # 0.11.20: the line end of the platform (CRLF on Windows) ends the run.
        $all | Should -Match ([regex]::Escape("`rDisk progress: 10%`rDisk progress: 60%") + '\r?\n') -Because 'a progress line is written over the previous one and the run ends on its own line'
    }
}

Describe 'the line cutting and the partial line of the relay' {
    It 'cuts CR, LF and CR LF as the line relay did, also with a CR LF split across two chunks' {
        $s = New-UagChildRelayState
        $rec = . { Add-UagChildRelayChunk -State $s -Chunk "one`r"; Add-UagChildRelayChunk -State $s -Chunk "`ntwo`nthree`rfour"; Complete-UagChildRelay -State $s } 6>&1
        (ConvertTo-ConsoleText @($rec)) | Should -BeExactly "one`ntwo`nthree`nfour`n"
    }
    It 'writes an unfinished line as it stands after a pause and adds the rest behind it, never printing it twice' {
        $s = New-UagChildRelayState
        $rec = . {
            Add-UagChildRelayChunk -State $s -Chunk 'SNMP community name: '
            Write-UagChildRelayPending -State $s
            Write-UagChildRelayPending -State $s
            Add-UagChildRelayChunk -State $s -Chunk "`nnext line`n"
            Complete-UagChildRelay -State $s
        } 6>&1
        (ConvertTo-ConsoleText @($rec)) | Should -BeExactly "SNMP community name: `nnext line`n"
    }
    It 'holds back the start of a secret which straddles the pause and writes the rest masked behind the text shown' {
        # 0.10.1: before, the partial flush had printed 'value Str4ddle!' and rewritten the line;
        # the start of the secret now never reaches the console.
        Register-Secret 'Str4ddle!Secret'
        $s = New-UagChildRelayState
        $rec = . {
            Add-UagChildRelayChunk -State $s -Chunk 'value Str4ddle!'
            Write-UagChildRelayPending -State $s
            Add-UagChildRelayChunk -State $s -Chunk "Secret done`n"
            Complete-UagChildRelay -State $s
        } 6>&1
        $text = ConvertTo-ConsoleText @($rec)
        Get-SecretPrefixLeak -Text $text -Secrets @('Str4ddle!Secret') | Should -BeNullOrEmpty
        $text | Should -BeExactly "value ******** done`n"
    }
    It 'keeps the progress handling of the line relay (Write-UagChildOutput unchanged for whole lines)' {
        $rec = . { @('a', 'Disk progress: 10%', 'Disk progress: 99%', 'b') | Write-UagChildOutput } 6>&1
        (ConvertTo-ConsoleText @($rec)) | Should -BeExactly "a`n`rDisk progress: 10%`rDisk progress: 99%`nb`n"
    }
}

Describe 'no start of a registered secret reaches the console' {
    BeforeAll {
        # Fake values only; none is a credential of any system.
        $script:SecMid = 'VcPw5678!y'
        $script:SecLong = 'LongSecretValue-ABCDEFGHIJKLMNOP!'
        $script:SecEnd = 'EndS3cretValue#'
        $script:SecShort = 'Pre5ecret'; $script:SecLonger = 'Pre5ecretLonger!'
        $script:SecTwinA = 'Abcd1234!'; $script:SecTwinB = 'Abcd9876?'
        foreach ($v in $script:SecMid, $script:SecLong, $script:SecEnd, $script:SecShort, $script:SecLonger, $script:SecTwinA, $script:SecTwinB) { Register-Secret $v }
        $script:AllSec = @($script:SecMid, $script:SecLong, $script:SecEnd, $script:SecShort, $script:SecLonger, $script:SecTwinA, $script:SecTwinB)
    }
    It 'a pause at every character of a line: no start of a secret in the stream, the screen line masked, with and without ESC[K (<Case>)' -ForEach @(
        @{ Case = 'secret in the middle'; Line = 'A: pw=VcPw5678!y end' }
        @{ Case = 'secret at the end of the line'; Line = 'pw=EndS3cretValue#' }
        @{ Case = 'long secret, rest of the line behind it'; Line = 'B: token=LongSecretValue-ABCDEFGHIJKLMNOP! more text' }
        @{ Case = 'a secret which starts with another one'; Line = 'id=Pre5ecretLonger! and Pre5ecret.' }
        @{ Case = 'two secrets with the same start'; Line = 'one Abcd9876? two Abcd1234! three' }
    ) {
        $chunks = @($Line.ToCharArray() | ForEach-Object { [string]$_ }) + @("`n")
        foreach ($vt in $false, $true) {
            $text = Invoke-RelayFeed -Chunks $chunks -Vt $vt
            Get-SecretPrefixLeak -Text $text -Secrets $script:AllSec | Should -BeNullOrEmpty -Because "nothing of a secret is written before it is complete (Vt $vt)"
            (ConvertTo-ScreenText $text) | Should -BeExactly ((Protect-Text $Line) + "`n") -Because "the screen shows the masked line once (Vt $vt)"
        }
    }
    It 'a split inside the secret: the pause after its start, then the rest' {
        $text = Invoke-RelayFeed -Chunks @('A: pw=VcPw', "5678!y end`n", 'B: token=LongSecretValue-ABCDEFGHIJ', "KLMNOP!`n") -Vt $false
        Get-SecretPrefixLeak -Text $text -Secrets $script:AllSec | Should -BeNullOrEmpty
        $text | Should -BeExactly "A: pw=******** end`nB: token=********`n"
    }
    It 'a prompt without a line end is still written whole at the first pause' {
        $s = New-UagChildRelayState
        $rec = . { Add-UagChildRelayChunk -State $s -Chunk 'Enter the SNMP community name: '; Write-UagChildRelayPending -State $s } 6>&1
        (ConvertTo-ConsoleText @($rec)) | Should -BeExactly 'Enter the SNMP community name: '
    }
    It 'a child ending in the middle of a secret: its tail of 4 characters or more reads ********' {
        $text = Invoke-RelayFeed -Chunks @('last: VcPw56') -Vt $false
        $text | Should -BeExactly "last: ********`n"
        (Invoke-RelayFeed -Chunks @('tail Vc') -Vt $false) | Should -BeExactly "tail Vc`n" -Because 'a tail of 2 characters is written as it is'
    }
    It 'a line written again from its start clears the rest of the longer text shown before (blanks, or ESC[K)' {
        # A value shown before it was registered as a secret: the masked line is shorter.
        foreach ($vt in $false, $true) {
            $late = "XYZ98765$([int]$vt)Q"
            $s = New-UagChildRelayState; $s.Vt = $vt
            $rec = . {
                Add-UagChildRelayChunk -State $s -Chunk "abc token=$late"
                Write-UagChildRelayPending -State $s
                Register-Secret $late
                Add-UagChildRelayChunk -State $s -Chunk "`n"
                Complete-UagChildRelay -State $s
            } 6>&1
            $text = ConvertTo-ConsoleText @($rec)
            (ConvertTo-ScreenText $text) | Should -BeExactly "abc token=********`n" -Because "no tail of the earlier text stays on the screen (Vt $vt)"
            if ($vt) { $text | Should -Match ([regex]::Escape([string][char]27 + '[K')) } else { $text | Should -Match ([regex]::Escape("`rabc token=******** ")) }
        }
    }
    It 'a real child pausing in the middle of two secrets: the byte stream of the relay holds no start of either, the exit code comes through' {
        $dir = Join-Path $script:Work 'leak'; $null = New-Item -ItemType Directory -Path $dir -Force
        $child = Join-Path $dir 'split.ps1'
        [IO.File]::WriteAllText($child, @'
[Console]::Out.Write("A: pw=VcPw"); [Console]::Out.Flush(); Start-Sleep -Milliseconds 700
[Console]::Out.Write("5678!y end`n"); [Console]::Out.Flush()
[Console]::Out.Write("B: token=LongSecretValue-ABCDEFGHIJ"); [Console]::Out.Flush(); Start-Sleep -Milliseconds 700
[Console]::Out.Write("KLMNOP!`n"); [Console]::Out.Flush()
exit 3
'@)
        $driver = Join-Path $dir 'driver.ps1'
        $helpers = Join-Path $script:RepoRoot 'tests' 'Helpers' 'UagTestSupport.ps1'
        [IO.File]::WriteAllText($driver, @"
. '$($helpers.Replace("'", "''"))'
. (Get-ScriptFunctionScriptBlock '$($script:ScriptFile.Replace("'", "''"))')
Initialize-UiStyle
Register-Secret 'VcPw5678!y'; Register-Secret 'LongSecretValue-ABCDEFGHIJKLMNOP!'
`$code = Invoke-UagChildProcess -FilePath '$($script:Pwsh.Replace("'", "''"))' -ArgumentList @('-NoProfile', '-NonInteractive', '-File', '$($child.Replace("'", "''"))') -WorkingDirectory '$($dir.Replace("'", "''"))'
Write-Host "EXIT=`$code"
"@)
        $psi = [System.Diagnostics.ProcessStartInfo]::new($script:Pwsh)
        foreach ($a in '-NoProfile', '-NonInteractive', '-File', $driver) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.Environment['OMNISSA_UI_COLOR'] = '0'
        $p = [System.Diagnostics.Process]::Start($psi)
        $ms = [IO.MemoryStream]::new()
        $copy = $p.StandardOutput.BaseStream.CopyToAsync($ms)
        if (-not $p.WaitForExit(90000)) { $p.Kill($true) }
        $null = $copy.Wait(10000)
        $raw = [Text.Encoding]::UTF8.GetString($ms.ToArray())
        Get-SecretPrefixLeak -Text $raw -Secrets @('VcPw5678!y', 'LongSecretValue-ABCDEFGHIJKLMNOP!') | Should -BeNullOrEmpty -Because "the raw stream: $($raw -replace '[^\x20-\x7e]', '.')"
        $screen = ConvertTo-ScreenText $raw
        $screen | Should -Match '(?m)^A: pw=\*{8} end$'
        $screen | Should -Match '(?m)^B: token=\*{8}$'
        $screen | Should -Match 'EXIT=3'
    }
}

Describe 'the serial child ended with its tree when the relay is left early' {
    It 'kills a child still running (and its own child) before the function returns from an exception' {
        $dir = Join-Path $script:Work 'kill'; $null = New-Item -ItemType Directory -Path $dir -Force
        $pids = Join-Path $dir 'pids.txt'
        $child = Join-Path $dir 'child.ps1'
        [IO.File]::WriteAllText($child, @"
`$g = Start-Process -FilePath '$($script:Pwsh.Replace("'", "''"))' -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 120' -PassThru -NoNewWindow -RedirectStandardOutput '$((Join-Path $dir 'g.out').Replace("'", "''"))'
[IO.File]::WriteAllText('$($pids.Replace("'", "''"))', "`$PID `$(`$g.Id)")
[Console]::Out.WriteLine('ready'); [Console]::Out.Flush()
Start-Sleep -Seconds 120
"@)
        # The relay stops at the first chunk, as an exception or a Ctrl+C in it would.
        function Add-UagChildRelayChunk { param([hashtable]$State, [string]$Chunk) throw 'relay stopped' }
        { Invoke-UagChildProcess -FilePath $script:Pwsh -ArgumentList @('-NoProfile', '-NonInteractive', '-File', $child) -WorkingDirectory $dir } | Should -Throw '*relay stopped*'
        $ids = @((Get-Content -LiteralPath $pids -Raw).Trim() -split ' ' | ForEach-Object { [int]$_ })
        $ids.Count | Should -Be 2
        $deadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline -and @($ids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0) { Start-Sleep -Milliseconds 200 }
        $alive = @($ids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
        foreach ($i in $alive) { Stop-Process -Id $i -Force -ErrorAction SilentlyContinue }
        $alive.Count | Should -Be 0 -Because 'the child and the process it started are ended, not left running'
    }
}

Describe 'the launch copy recorded in the row''s state before the launch' {
    BeforeAll {
        $script:Cred2 = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw4321!z' -AsPlainText -Force))
        $script:Ini2 = Join-Path $script:Work 'f2.ini'
        [IO.File]::WriteAllText($script:Ini2, "[General]`nname=UAG1NEW`ntarget=vi://administrator%40vsphere.local@vc.example.test/DC/host/C`n")
    }
    It 'Deploy serial: the fallback copy in a private temporary folder is named in the state at the launch, kept by Save-UagChildRecord and deleted by a later Deploy run' -Skip:$IsWindows {
        $row = New-Row @{ Name = 'UAG1' }
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-f2') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row)
        $rowDir = Join-Path $run 'deploy' 'UAG1'; $null = New-Item -ItemType Directory -Path $rowDir -Force
        $plan = [pscustomobject]@{ Name = 'UAG1'; VmName = 'UAG1NEW'; Row = $row; Path = $script:Ini2; PreparedPath = ''; Prepared = $null; UemKinds = @(); TargetInfo = [pscustomobject]@{ HasPassword = $false } }
        $ctx = @{ RunDir = $run; VcCred = $script:Cred2; OvfToolPrompts = $false; PwshExe = $script:Pwsh; DeployDir = $script:Work; DeployScriptPath = 'x.ps1'; RootPlain = 'r'; AdminPlain = 'a'; UemPlain = @{} }
        # The row folder cannot be restricted (a share): the copy goes to a private temporary folder.
        $script:DeniedF2 = $rowDir
        function Protect-RunFolder { param([string]$Path) if ($Path -eq $script:DeniedF2) { return 'icacls returned 5' } & chmod 700 $Path; return $null }
        $script:RunF2 = $run
        function Invoke-UagChildProcess { param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [int]$IdleMilliseconds)
            $script:AtLaunch = (Get-UagState -RunDir $script:RunF2 -Name 'UAG1').child
            $script:CopyAtLaunch = $env:UAG_INI
            return 1 }
        function Get-UagChildVerdict { param([int]$ExitCode, [string]$TranscriptPath, [string]$VmName, [string]$DeployDir, [string]$RunDir, [string]$SafeVm, [switch]$ExitUnknown) return [pscustomobject]@{ Ok = $false; Why = 'exit 1'; OvfToolLog = ''; CfgNote = '' } }
        Save-UagChildLaunchRecord -RunDir $run -Plan $plan -New
        $rec = Invoke-UagDeployChild -Plan $plan -Context $ctx -Dir $rowDir
        (Split-Path -Leaf (Split-Path -Parent $script:CopyAtLaunch)) | Should -BeLike 'uag-launchcopy-*'
        [string]$script:AtLaunch.launchIni | Should -Be $script:CopyAtLaunch -Because 'the state names the copy before the child starts'
        Test-Path -LiteralPath $script:CopyAtLaunch | Should -BeFalse -Because 'the copy is deleted when the child ends'
        $st = Save-UagChildRecord -Plan $plan -Record $rec -RunDir $run
        [string]$st.child.launchIni | Should -Be $script:CopyAtLaunch -Because 'Save-UagChildRecord keeps launchIni'
        # An interrupted run left such a copy behind (its child has ended): a Deploy run deletes it and its folder.
        $tmpDir = New-UagPrivateTempDir
        $left = Join-Path $tmpDir 'UAG1NEW.launch.ini'
        [IO.File]::WriteAllText($left, "target=vi://u:VcPw4321%21z@vc/`n")
        Save-UagChildLaunchRecord -RunDir $run -Plan $plan -LaunchIni $left
        [IO.File]::WriteAllText((Join-Path $rowDir 'UAG1NEW.transcript.txt'), "x`nPowerShell transcript end`n")
        $lines = @(Clear-UagStaleLaunchCopy -RunDir $run -Plans @($plan))
        Test-Path -LiteralPath $left | Should -BeFalse
        Test-Path -LiteralPath $tmpDir | Should -BeFalse -Because 'the private folder goes with the copy'
        ($lines -join "`n") | Should -Match ([regex]::Escape("UAG1: launch copy $left of an interrupted run deleted"))
    }
    It 'Deploy windows: a fresh child record before the launch, the pid written after it' {
        $row = New-Row @{ Name = 'UAG1' }
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-f2w') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row)
        # A record of an earlier launch: its pid must not carry over.
        $null = Write-UagState -RunDir $run -Row $row -Extra @{ child = @{ pid = 99; startedAt = '2026-11-01T00:00:00'; timedOut = $true; launchIni = '/old/copy.ini' } }
        # 0.11.7: the loop writes the record of each child itself, so the plan carries the fields of a result row.
        $plan = [pscustomobject]@{ Name = 'UAG1'; VmName = 'UAG1NEW'; Label = 'f2.ini'; Row = $row; Prompts = @(); Environment = [string]$row.Environment; Fqdn = [string]$row.Fqdn }
        function Start-UagChildWindow { param($Plan, [hashtable]$Context, [string]$WindowTitle)
            $script:AtStart = (Get-UagState -RunDir $Context.RunDir -Name 'UAG1').child
            Save-UagChildLaunchRecord -RunDir $Context.RunDir -Plan $Plan -LaunchIni '/tmp/uag-launchcopy-x/UAG1NEW.launch.ini'
            return [pscustomobject]@{ Plan = $Plan; Proc = [pscustomobject]@{ Id = 4242; HasExited = $true; ExitCode = 0 }; Transcript = 't'; SafeVm = 'UAG1NEW'; Dir = 'd'; Started = (Get-Date); TimedOut = $false; LaunchIni = '' } }
        function Receive-UagChildJob { param($Job, [hashtable]$Context)
            $script:AtReceive = (Get-UagState -RunDir $Context.RunDir -Name 'UAG1').child
            return [pscustomobject]@{ Plan = $Job.Plan; Ok = $true; Why = ''; Transcript = 't'; OvfToolLog = ''; CfgNote = ''; Minutes = 1; TimedOut = $false; ExitCode = 0 } }
        $null = Invoke-UagDeployWindows -Plans @($plan) -Context @{ RunDir = $run; DeployDir = $script:Work; ChildTimeoutMinutes = 5 } -ThrottleLimit 1 6>$null
        [int]$script:AtStart.pid | Should -Be 0
        [string]$script:AtStart.launchIni | Should -BeNullOrEmpty
        [int]$script:AtReceive.pid | Should -Be 4242
        [string]$script:AtReceive.launchIni | Should -Be '/tmp/uag-launchcopy-x/UAG1NEW.launch.ini'
        [bool]$script:AtReceive.timedOut | Should -BeFalse
    }
}

Describe 'the target password and the lint messages' {
    It 'registers the password of a target whose path holds an ''@'', plain and percent-decoded' {
        Register-UagTargetSecret -Target 'vi://admin:Tg8Secret%21@vc.example.test/DC/vm/f@1'
        (Protect-Text 'Opening VI target: vi://admin:Tg8Secret%21@vc.example.test:443/DC/vm/f@1 and Tg8Secret!') | Should -BeExactly 'Opening VI target: vi://admin:********@vc.example.test:443/DC/vm/f@1 and ********'
        $r = Get-UagIniLint -Text "[General]`nname=UAG1`ntarget=vi://admin:Tg9Secret@vc.example.test/DC/vm/f@1`n" -AllowPasswordInTarget
        (Protect-Text 'vi://admin:Tg9Secret@vc.example.test/DC/vm/f@1') | Should -BeExactly 'vi://admin:********@vc.example.test/DC/vm/f@1'
        ($r.Warnings -join "`n") | Should -Match 'target= carries a vCenter password'
    }
    It 'reads a password holding a blank as a password and registers it' {
        $r = Get-UagIniLint -Text "[General]`nname=UAG1`ntarget=vi://u:Bl4nk pw@vc.example.test/DC`n"
        ($r.Errors -join "`n") | Should -Match 'line 3: target= carries a vCenter password inside the INI'
        ($r.Errors -join "`n") | Should -Not -Match 'Bl4nk'
        (Protect-Text 'x Bl4nk pw y') | Should -BeExactly 'x ******** y'
        (Get-UagTargetInfo -Target 'vi://u:Bl4nk pw@vc.example.test/DC').HasPassword | Should -BeTrue
        (Get-UagIniLint -Text "[General]`nname=UAG1`ntarget=vi://user@vc.example.test/DC/a b@c/d`n").Errors | Should -BeNullOrEmpty -Because "an '@' in the path behind the host is no password"
    }
    It 'names the line only for a header with white space, and repeats a section name only when it has the shape of one' {
        $r = Get-UagIniLint -Text "[General]`nname=UAG1`n [ BracketSecret! ]`n[Brack3t Secr3t!]`na=b`n[Brack3t Secr3t!]`n[General]`n"
        $all = (@($r.Errors) + @($r.Warnings)) -join "`n"
        $all | Should -Not -Match 'BracketSecret|Brack3t'
        $all | Should -Match 'line 3: the section header has surrounding whitespace \(the line is not repeated here\)'
        $all | Should -Match 'line 6: a section header \(the name is not repeated here\) appears again \(first at line 4\)'
        $all | Should -Match 'line 7: section \[General\] appears again \(first at line 1\)'
    }
    It 'says the VM name rule is this script''s own' {
        $p = Test-UagIniPlan -Ini @{ General = @{ name = 'UAG"9'; source = './x.ova'; target = 'vi://u@vc.example.test/DC/host/C'; ds = 'D'; deploymentOption = 'onenic' } } -Label 't.ini' -DeployDir $script:Work -Path 't.ini'
        ($p.Errors -join "`n") | Should -Match 'this script refuses such a VM name for its own safety \(uagdeploy\.ps1 itself checks only the length, 1 to 32 characters\)'
    }
}

Describe 'no value of the run in the child command; the VM name refused with a quote' {
    It 'the command names neither the transcript path nor the title; both come from the environment, set and cleared with the others' {
        $c = Get-UagChildCommand -UemKinds @() -Titled
        $c | Should -Match 'Start-Transcript -LiteralPath \$env:UAG_TRANSCRIPT'
        $c | Should -Match 'WindowTitle = \[string\]\$env:UAG_WINDOW_TITLE'
        $script:UagChildEnvNames | Should -Contain 'UAG_TRANSCRIPT'
        $script:UagChildEnvNames | Should -Contain 'UAG_WINDOW_TITLE'
        $plan = [pscustomobject]@{ UemKinds = @() }
        Set-UagChildEnvironment -Plan $plan -Context @{ DeployScriptPath = 'x.ps1'; RootPlain = 'r'; AdminPlain = 'a'; UemPlain = @{} } -IniPath 'i.ini' -TranscriptPath '/t/x.txt' -WindowTitle 'w t'
        $env:UAG_TRANSCRIPT | Should -Be '/t/x.txt'; $env:UAG_WINDOW_TITLE | Should -Be 'w t'
        Clear-UagChildEnvironment
        foreach ($v in $script:UagChildEnvNames) { [Environment]::GetEnvironmentVariable($v) | Should -BeNullOrEmpty }
    }
    It 'a folder and a title holding typographic quotes run no code in the child, and the transcript lands in the folder' {
        $q = [string][char]0x2019
        $dir = Join-Path $script:Work "Operator${q}s Folder"; $null = New-Item -ItemType Directory -Path $dir -Force
        $marker = Join-Path $script:Work 'injected.flag'
        $stand = Join-Path $dir 'uagdeploy.ps1'
        [IO.File]::WriteAllText($stand, 'param([string]$iniFile, [string]$rootPwd, [string]$adminPwd, [string]$ceipEnabled)' + "`nWrite-Host 'STAND-IN RAN'`n")
        $transcript = Join-Path $dir "vm${q}.transcript.txt"
        $title = "uagdeploy x${q}; Set-Content -LiteralPath '$marker' -Value 1; ${q}"
        $plan = [pscustomobject]@{ UemKinds = @() }
        Set-UagChildEnvironment -Plan $plan -Context @{ DeployScriptPath = $stand; RootPlain = 'Root1234!'; AdminPlain = 'Admin1234!'; UemPlain = @{} } -IniPath 'i.ini' -TranscriptPath $transcript -WindowTitle $title
        try {
            $args7 = Get-UagChildArguments -UemKinds @() -Titled
            $rec = . { $script:Code = Invoke-UagChildProcess -FilePath $script:Pwsh -ArgumentList $args7 -WorkingDirectory $dir } 6>&1
        } finally { Clear-UagChildEnvironment }
        Test-Path -LiteralPath $marker | Should -BeFalse -Because 'the title is a value read from the environment, never code'
        Test-Path -LiteralPath $transcript | Should -BeTrue
        (Get-Content -LiteralPath $transcript -Raw) | Should -Match 'STAND-IN RAN'
        $script:Code | Should -Be 0
        $cmd = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($args7[-1]))
        $cmd | Should -Not -Match ([regex]::Escape($q))
        $cmd | Should -Not -Match 'Operator'
    }
    It 'the dry run refuses a [General] name with a quote of any kind, a backtick, a dollar sign or a control character' {
        $q = [string][char]0x2019
        foreach ($bad in @("${q}+(irm h.example.test/`$env:UAG_ROOT_PWD)+${q}", "UAG'9", 'UAG"9', 'UAG`9', 'UAG$9', "UAG$([char]0x201C)9", "UAG$([char]7)9")) {
            $ini = @{ General = @{ name = $bad; source = './x.ova'; target = 'vi://u@vc.example.test/DC/host/C'; ds = 'D'; deploymentOption = 'onenic' } }
            $p = Test-UagIniPlan -Ini $ini -Label 't.ini' -DeployDir $script:Work -Path 't.ini'
            ($p.Errors -join "`n") | Should -Match "\[General\] name '.*' holds a quote, a backtick, a '\$' or a control character" -Because "name $bad"
        }
        $p2 = Test-UagIniPlan -Ini @{ General = @{ name = 'UAG-9 new_1.a'; source = './x.ova'; target = 'vi://u@vc.example.test/DC/host/C'; ds = 'D'; deploymentOption = 'onenic' } } -Label 't.ini' -DeployDir $script:Work -Path 't.ini'
        ($p2.Errors -join "`n") | Should -Not -Match 'holds a quote'
        $p3 = Test-UagIniPlan -Ini @{ General = @{ name = "UAG$([char]27)[31m"; source = './x.ova'; target = 'vi://u@vc.example.test/DC/host/C'; ds = 'D'; deploymentOption = 'onenic' } } -Label 't.ini' -DeployDir $script:Work -Path 't.ini'
        ($p3.Errors -join "`n") | Should -Not -Match ([regex]::Escape([string][char]27)) -Because 'a control character is shown as ?'
    }
}

Describe 'the lint quotes no value and registers the INI''s secrets' {
    It 'names the line and the key only, and masks every credential-like value and the password of target afterwards' {
        $ini = Join-Path $script:Work 's2.ini'
        [IO.File]::WriteAllText($ini, "[General]`nname=UAG9`nsource=/x/euc-unified-access-gateway-26.09.0.0-1_OVF10.ova`ntarget=vi://administrator%40vsphere.local:Vc%21Target99@vc.example.test/DC1/host/C1`nds=DS1`nroot$($script:Pw) = R00tPassw0rd!Secret`nadmin$($script:Pw)=Adm1nPassw0rd!Secret`n;ssh$($script:Pw)=Ssh0nlySecret!`nmonitoringUsers$($script:Pw)`t=Mon1torSecret!`nLoneSecretLine99`n")
        $r = Get-UagIniLint -Path $ini -AllowPasswordInTarget
        $all = (@($r.Errors) + @($r.Warnings)) -join "`n"
        $all | Should -Not -Match 'R00tPassw0rd|Adm1nPassw0rd|Ssh0nlySecret|Mon1torSecret|LoneSecretLine99|Target99'
        $all | Should -Match "line 6: the key 'rootPassword' is skipped by the module"
        $all | Should -Match "line 8: ';' is not a comment"
        $all | Should -Match "line 9: the key 'monitoringUsersPassword' is skipped"
        $all | Should -Match "line 10 has no '=' and is ignored by the module \(the line is not repeated here\)"
        $masked = Protect-Text 'R00tPassw0rd!Secret Adm1nPassw0rd!Secret Ssh0nlySecret! Mon1torSecret! Vc!Target99 Vc%21Target99'
        $masked | Should -Not -Match 'R00t|Adm1n|Ssh0nly|Mon1tor|Target99' -Because 'the lint registers every credential-like value, also under -AllowPasswordInTarget'
    }
    It 'lints a text in memory exactly as the file (the reader on lines, no temporary copy)' {
        $text = "[General]`r`nname=UAG1`r`nds =DS1`r`n# comment`r`n[Horizon]`r`nproxyDestinationUrl=https://cs`r`n"
        $f = Join-Path $script:Work 'mem.ini'; [IO.File]::WriteAllText($f, $text)
        $a = Get-UagIniLint -Path $f; $b = Get-UagIniLint -Text $text
        @($a.Errors).Count | Should -BeGreaterThan 0
        (@($b.Errors) -join '|') | Should -Be (@($a.Errors) -join '|'); (@($b.Warnings) -join '|') | Should -Be (@($a.Warnings) -join '|')
        ($b.Ini | ConvertTo-Json -Depth 5 -Compress) | Should -Be ($a.Ini | ConvertTo-Json -Depth 5 -Compress)
        $bom = Get-UagIniLint -Text ([string][char]0xFEFF + "[General]`nname=UAG2`n")
        $bom.Ini.General.name | Should -Be 'UAG2'
        (Get-UagIniLint -Text '').Errors | Should -BeNullOrEmpty
    }
}

Describe 'a dry run writes no temporary copy of a prepared text' {
    It 'lints the prepared text in memory, also when the preparation is refused for a credential-like value' {
        $tmp = Join-Path $script:Work 'tmpdir'; $null = New-Item -ItemType Directory -Path $tmp -Force
        $src = Join-Path $script:Work 's8.ini'
        [IO.File]::WriteAllText($src, "[General]`nname=UAG1`ndeploymentOption=onenic`nip0=192.0.2.10`nroot$($script:Pw)=Pr3paredSecret!`n")
        $text = "[General]`nname=UAG1`ndeploymentOption=onenic`nip0=192.0.2.10`nroot$($script:Pw)=Pr3paredSecret!`nds=DS1`n"
        $prep = [pscustomobject]@{ Name = 'UAG1'; Label = 's8.ini'; SourcePath = $src; Lines = @(); Text = $text; Origin = [int[]]@(1, 2, 3, 4, 5, 0); Changed = $true; Reused = $false; PreparedPath = ''
                                   Fills = @([pscustomobject]@{ Section = 'General'; Key = 'ds'; Value = 'DS1'; Origin = 'test'; Action = 'inserted'; Previous = '' }); Dropped = @(); Warnings = @()
                                   Errors = @('the INI holds a credential-like value ([General] rootPassword; hidden) and the preparation changes the INI (ds)'); Notes = @() }
        # Every folder created under the temporary folder during the plan is seen by a watcher
        # (the temporary copy of 0.10.0 was deleted again before the plan returned).
        $script:Created = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
        $watcher = [System.IO.FileSystemWatcher]::new($tmp)
        $watcher.IncludeSubdirectories = $true
        $sub = Register-ObjectEvent -InputObject $watcher -EventName Created -MessageData $script:Created -Action { $Event.MessageData.Enqueue([string]$EventArgs.FullPath) }
        $watcher.EnableRaisingEvents = $true
        $was = $env:TMPDIR
        try {
            $env:TMPDIR = $tmp
            $plan = Get-UagDeployPlan -Row (New-Row @{ IniFile = 's8.ini' }) -IniPath $src -DeployDir $script:Work -Prepared $prep
            Start-Sleep -Milliseconds 500
        } finally {
            if ($null -eq $was) { Remove-Item Env:TMPDIR -ErrorAction SilentlyContinue } else { $env:TMPDIR = $was }
            $watcher.EnableRaisingEvents = $false; Unregister-Event -SourceIdentifier $sub.Name; $watcher.Dispose()
        }
        @($script:Created).Count | Should -Be 0 -Because "nothing of the INI is written during a dry run (created: $(@($script:Created) -join ', '))"
        @(Get-ChildItem -LiteralPath $tmp -Force -Recurse).Count | Should -Be 0
        $plan.VmName | Should -Be 'UAG1'
        ($plan.AllErrors -join "`n") | Should -Match 'credential-like value'
        ($plan.AllErrors + $plan.AllWarnings) -join "`n" | Should -Not -Match 'Pr3paredSecret'
    }
}

Describe 'the launch copy in a restricted folder only, and the copies of an interrupted Deploy run' {
    It 'writes the copy into the row folder when it can be restricted, else into a private folder of its own, and never into an unrestricted one' -Skip:$IsWindows {
        $cred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        $src = Join-Path $script:Work 'l.ini'; [IO.File]::WriteAllText($src, "[General]`nname=UAG1`ntarget=vi://administrator%40vsphere.local@vc.example.test/DC/host/C`n")
        $rowDir = Join-Path $script:Work 'run-l' 'deploy' 'UAG1'; $null = New-Item -ItemType Directory -Path $rowDir -Force
        $a = Write-UagLaunchIni -Path $src -Credential $cred -OutDir $rowDir -SafeVm 'UAG1'
        $a | Should -Be (Join-Path $rowDir 'UAG1.launch.ini')
        Remove-UagLaunchIni -Path $a; Test-Path $a | Should -BeFalse; Test-Path $rowDir | Should -BeTrue -Because 'the row folder stays'
        # The row folder cannot be restricted (a share): a private folder under the temporary folder.
        $script:Denied = $rowDir
        function Protect-RunFolder { param([string]$Path) if ($Path -eq $script:Denied) { return 'icacls returned 5' } & chmod 700 $Path; return $null }
        $b = Write-UagLaunchIni -Path $src -Credential $cred -OutDir $rowDir -SafeVm 'UAG1'
        (Split-Path -Leaf (Split-Path -Parent $b)) | Should -BeLike 'uag-launchcopy-*'
        Test-Path (Join-Path $rowDir 'UAG1.launch.ini') | Should -BeFalse -Because 'never into the unrestricted run folder'
        if (-not $IsWindows) { (Get-Item -LiteralPath (Split-Path -Parent $b)).UnixMode | Should -Be 'drwx------' }
        (Get-Content -LiteralPath $b -Raw) | Should -Match 'VcPw1234%21'
        Remove-UagLaunchIni -Path $b
        Test-Path (Split-Path -Parent $b) | Should -BeFalse -Because 'the private folder goes with the copy'
        # Nothing can be restricted: no copy at all.
        function Protect-RunFolder { param([string]$Path) return 'chmod 700 returned 1' }
        { Write-UagLaunchIni -Path $src -Credential $cred -OutDir $rowDir -SafeVm 'UAG1' } | Should -Throw '*no folder restricted to the current user*'
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'uag-launchcopy-*' | Where-Object { Test-Path (Join-Path $_.FullName 'UAG1.launch.ini') }).Count | Should -Be 0
    }
    It 'deletes at the start of a Deploy run the copies whose child has ended, keeps one whose child may still run, and says which' {
        $rows = @((New-Row @{ Name = 'UAG1' }), (New-Row @{ Name = 'UAG2' }), (New-Row @{ Name = 'UAG3' }))
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-s9') -Mode 'Deploy' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows $rows
        $plans = foreach ($n in 'UAG1', 'UAG2', 'UAG3') { [pscustomobject]@{ Name = $n; VmName = "$($n)NEW"; Row = ($rows | Where-Object Name -eq $n) } }
        foreach ($n in 'UAG1', 'UAG2', 'UAG3') {
            $d = Join-Path $run 'deploy' $n; $null = New-Item -ItemType Directory -Path $d -Force
            [IO.File]::WriteAllText((Join-Path $d "$($n)NEW.launch.ini"), "target=vi://u:VcPw1234%21@vc/`n")
        }
        # UAG1: its transcript has ended. UAG2: its transcript is still being written. UAG3: its pid (this process) runs.
        [IO.File]::WriteAllText((Join-Path $run 'deploy' 'UAG1' 'UAG1NEW.transcript.txt'), "x`nPowerShell transcript end`n")
        [IO.File]::WriteAllText((Join-Path $run 'deploy' 'UAG2' 'UAG2NEW.transcript.txt'), "x`nDisk progress: 40%`n")
        $me = Get-Process -Id $PID
        $null = Write-UagState -RunDir $run -Row $rows[2] -Step 'deploy' -Result 'running' -Detail 'x' -Extra @{ child = @{ pid = $PID; startedAt = $me.StartTime.ToString('o'); timedOut = $false } }
        $lines = @(Clear-UagStaleLaunchCopy -RunDir $run -Plans $plans)
        Test-Path (Join-Path $run 'deploy' 'UAG1' 'UAG1NEW.launch.ini') | Should -BeFalse
        Test-Path (Join-Path $run 'deploy' 'UAG2' 'UAG2NEW.launch.ini') | Should -BeTrue
        Test-Path (Join-Path $run 'deploy' 'UAG3' 'UAG3NEW.launch.ini') | Should -BeTrue
        ($lines -join "`n") | Should -Match 'UAG1: launch copy .* of an interrupted run deleted'
        ($lines -join "`n") | Should -Match 'UAG2: launch copy .* kept: its child may still run \(its transcript is still being written\)'
        ($lines -join "`n") | Should -Match "UAG3: launch copy .* kept: its child \(pid $PID\) still runs"
        ($lines -join "`n") | Should -Not -Match 'VcPw1234'
        # A pid read from run.log for a window child of Deploy mode, gone by now: deleted.
        [IO.File]::AppendAllText((Join-Path $run 'run.log'), "2026-11-18T10:00:00 deploy UAG2 START window pid=999999`n")
        [IO.File]::WriteAllText((Join-Path $run 'deploy' 'UAG2' 'UAG2NEW.transcript.txt'), "x`nPowerShell transcript end`n")
        $null = @(Clear-UagStaleLaunchCopy -RunDir $run -Plans $plans)
        Test-Path (Join-Path $run 'deploy' 'UAG2' 'UAG2NEW.launch.ini') | Should -BeFalse
    }
    It 'the warning on a running child names what a resume does in both modes' {
        $job = [pscustomobject]@{ Plan = [pscustomobject]@{ VmName = 'UAG1' }; Proc = [pscustomobject]@{ Id = 77 }; Transcript = 't.txt'; LaunchIni = (Join-Path $script:Work 'fleet.csv') }
        (Get-UagLiveChildWarning -Job $job -Context @{ DeployDir = $script:Work }) | Should -Match '\(a -Resume of this run on this computer deletes it once the child has ended; without a resume, delete it by hand\)$' -Because 'the one line of the error log keeps its form'
        # The console block says what each mode's resume does, as the code does it.
        $deploy = (Get-UagLiveChildLines -Job $job -Context @{ DeployDir = $script:Work }) -join ' '
        $deploy | Should -Match 'A -Resume of this run on this computer deletes the launch copy once the\s+child has ended\. It judges no child and scrubs none of these files\.'
        $deploy | Should -Match 'By hand, once the window has ended:'
        $cycle = (Get-UagLiveChildLines -Job $job -Context @{ DeployDir = $script:Work } -ResumeJudges) -join ' '
        $cycle | Should -Match 'A -Resume of this run on this computer, once the window has ended, judges\s+the row, scrubs the transcript and the package log of passwords and\s+deletes the \.cfg and the launch copy\.'
        $cycle | Should -Match 'Without a resume, by hand, once the window has ended:'
    }
}

Describe 'the vCenter servers of the one credential are named before a login' {
    BeforeAll {
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) return @() }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) Write-Host "LOGIN ${VcHost}:$Port"; return 'tok' }
    }
    It 'lists every host:port with the user name before the first login of the lookup' {
        $script:UagVcHostsShown = @{}
        $cred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'VcPw1234!' -AsPlainText -Force))
        $plans = @(
            [pscustomobject]@{ Name = 'UAG1'; Label = 'a.ini'; VmName = 'A'; Row = (New-Row @{}); TargetInfo = [pscustomobject]@{ HostName = 'vc1.example.test'; Port = 443; User = 'u' } },
            [pscustomobject]@{ Name = 'UAG2'; Label = 'b.ini'; VmName = 'B'; Row = (New-Row @{ Name = 'UAG2' }); TargetInfo = [pscustomobject]@{ HostName = 'vc2.example.test'; Port = 8443; User = 'u' } })
        $rec = . { $script:Look = Invoke-UagVCenterLookup -Plans $plans -Credential $cred } 6>&1
        $text = (ConvertTo-ConsoleText @($rec)) -replace '\s+', ' '   # the console lines wrap at 78 columns
        # Per-host credentials: each server is named with the user going to it.
        $text | Should -Match "vCenter logins: vc1\.example\.test:443 \(user 'administrator@vsphere\.local'\), vc2\.example\.test:8443 \(user 'administrator@vsphere\.local'\)"
        $text.IndexOf('vCenter logins:') | Should -BeLessThan $text.IndexOf('LOGIN ')
        $text | Should -Not -Match 'VcPw1234'
        # A host named before is not repeated alone.
        $rec2 = . { Write-UagVCenterHostList -Targets @('vc1.example.test:443') -UserName 'x' } 6>&1
        (ConvertTo-ConsoleText @($rec2)) | Should -BeNullOrEmpty
    }
}

Describe 'the power state is read once more after a hard stop which failed or ran out' {
    BeforeAll {
        function Invoke-UagBetweenPolls { }
        function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    }
    It 'a refused stop request on a VM which is off by then is a success; the method follows the guest shutdown' {
        $script:States = [System.Collections.Generic.Queue[string]]::new()
        foreach ($s in 'POWERED_ON', 'POWERED_OFF') { $script:States.Enqueue($s) }
        function Get-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) if ($script:States.Count -gt 1) { return $script:States.Dequeue() }; return $script:States.Peek() }
        function Invoke-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Action) throw "HTTP 400: $Action refused" }
        $r = Stop-UagVCenterVm -VcHost 'vc' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -ForcePowerOff -Confirm:$false
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'hard'; $r.GuestRequested | Should -BeFalse
        ($r.Lines -join "`n") | Should -Match 'the hard stop request was refused \(HTTP 400: stop refused\), but the VM reads POWERED_OFF'
    }
    It 'a guest shutdown accepted, a hard wait which ran out and a VM off at the read after it: a success with the method guest' {
        $script:Reads = 0
        function Get-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) $script:Reads++; if ($script:Reads -eq 1) { return 'POWERED_ON' }; return 'POWERED_OFF' }
        function Invoke-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Action) }
        function Wait-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Want, [int]$TimeoutSeconds, [int]$PollSeconds) return [pscustomobject]@{ Ok = $false; State = 'POWERED_ON'; Seconds = $TimeoutSeconds } }
        $r = Stop-UagVCenterVm -VcHost 'vc' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -ForcePowerOff -TimeoutSeconds 10 -HardTimeoutSeconds 5 -Confirm:$false
        $r.Ok | Should -BeTrue; $r.Method | Should -Be 'guest'; $r.GuestRequested | Should -BeTrue
        ($r.Lines -join "`n") | Should -Match 'powered off right after the wait of 5 s behind the hard stop'
    }
    It 'a VM still on at the read after it stays a failure' {
        function Get-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) return 'POWERED_ON' }
        function Invoke-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Action) }
        function Wait-UagVCenterVmPower { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Want, [int]$TimeoutSeconds, [int]$PollSeconds) return [pscustomobject]@{ Ok = $false; State = 'POWERED_ON'; Seconds = $TimeoutSeconds } }
        $r = Stop-UagVCenterVm -VcHost 'vc' -Port 443 -Token 't' -VmId 'vm-5' -VmName 'UAG5' -ForcePowerOff -TimeoutSeconds 10 -HardTimeoutSeconds 5 -Confirm:$false
        $r.Ok | Should -BeFalse; $r.Method | Should -Be 'hard'
        ($r.Lines -join "`n") | Should -Match 'still POWERED_ON 5 s after the hard stop'
    }
}

Describe 'an old VM already off on a resume, its export done' {
    BeforeAll {
        function Get-UagVCenterSession { param([string]$VcHost, [int]$Port, [pscredential]$Credential) return 'tok' }
        function Close-UagVCenterSession { param([string]$VcHost, [int]$Port, [string]$Token) }
        function Find-UagVCenterVm { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name) if ($Name -eq 'UAG1-OLD') { return @([pscustomobject]@{ name = 'UAG1-OLD'; vm = 'vm-9'; power_state = 'POWERED_OFF' }) }; return @() }
        $script:Good = Get-FixturePath 'ini/good-twonic.ini'
        $script:PkgC7 = Join-Path $script:Work 'pkg-c7'; Copy-Item -Path (Get-FixturePath 'fakepkg') -Destination $script:PkgC7 -Recurse
        [IO.File]::WriteAllText((Join-Path $script:PkgC7 'euc-unified-access-gateway-26.09.0.0-40481840070_OVF10.ova'), '')
    }
    It 'is a line, not an error, when the run recorded the VM by its id and the export is ok; stays the error otherwise' {
        $row = New-Row @{ VmName = 'UAG1-OLD' }
        $plan = Get-UagDeployPlan -Row $row -IniPath $script:Good -DeployDir $script:PkgC7 -PackageRelease '26.09'
        $cred = [pscredential]::new('administrator@vsphere.local', (ConvertTo-SecureString 'x' -AsPlainText -Force))
        $run = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-c7') -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row)
        $null = Write-UagState -RunDir $run -Row $row -Step 'export' -Result 'ok' -Detail 'x' -Extra @{ oldVm = @{ id = 'vm-9'; name = 'UAG1-OLD'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }
        $look = Invoke-UagVCenterLookup -Plans @($plan) -Credential $cred -InPlace -RunDir $run 6>$null
        @($look.Errors) | Should -BeNullOrEmpty
        ($look.Lines -join "`n") | Should -Match "VM 'UAG1-OLD' \(vm-9, the id this run recorded\) is POWERED_OFF; its export is done earlier in this run"
        # No id recorded for the old VM: the error stands.
        $null = Write-UagState -RunDir $run -Row $row -Step 'export' -Result 'ok' -Detail 'x' -Extra @{ oldVm = @{ name = 'UAG1-OLD' } }
        $look2 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $cred -InPlace -RunDir $run 6>$null
        ($look2.Errors -join "`n") | Should -Match 'is POWERED_OFF; the export needs it running'
        # No export yet: the error stands.
        $run2 = Initialize-UagRun -OutputRoot (Join-Path $script:Work 'out-c7b') -Mode 'Cycle' -WorkbookPath (Join-Path $script:Work 'fleet.csv') -Rows @($row)
        $null = Write-UagState -RunDir $run2 -Row $row -Step 'export' -Result 'failed' -Detail 'x' -Extra @{ oldVm = @{ id = 'vm-9'; name = 'UAG1-OLD'; renamedTo = ''; powerStateBefore = 'POWERED_ON' } }
        $look3 = Invoke-UagVCenterLookup -Plans @($plan) -Credential $cred -InPlace -RunDir $run2 6>$null
        ($look3.Errors -join "`n") | Should -Match 'is POWERED_OFF; the export needs it running'
    }
}

Describe 'the SOAPAction and the network looked up by its id' {
    It 'sends SOAPAction urn:vim25/6.5' {
        $script:SoapHeaders = $null
        function Invoke-WebRequest { param($Uri, $Method, $Headers, $Body, $ContentType, $MaximumRedirection, $TimeoutSec, $ErrorAction, [switch]$UseBasicParsing, [switch]$SkipHttpErrorCheck, [switch]$SkipCertificateCheck)
            $script:SoapHeaders = $Headers
            return [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('text/xml; charset=utf-8') }; Content = '<x/>' } }
        $null = Invoke-UagSoapRequest -VcHost 'vc.example.test' -Operation 'RetrieveServiceContent' -BodyXml '<a/>'
        $script:SoapHeaders['SOAPAction'] | Should -Be 'urn:vim25/6.5'
    }
    It 'asks for a port group without a name by its id (networks=, filter.networks= on 6.x), once per id, never the whole list' {
        $script:VcPaths = [System.Collections.Generic.List[string]]::new()
        function Get-UagVCenterVmById { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId) return [pscustomobject]@{ vm = $VmId; name = 'UAG1'; power_state = 'POWERED_ON' } }
        function Get-UagVCenterVmDetail { param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId)
            return [pscustomobject]@{ Disks = @([pscustomobject]@{ Datastore = 'DS1' }); Nics = @(
                [pscustomobject]@{ NetworkName = ''; NetworkId = 'dvportgroup-12' }, [pscustomobject]@{ NetworkName = ''; NetworkId = 'dvportgroup-12' }) } }
        function Invoke-UagVcGet { param([string]$VcHost, [int]$Port, [string]$Token, [string]$Path, [System.Collections.IDictionary]$Query)
            $script:VcPaths.Add((Get-UagVcUri -VcHost $VcHost -Port $Port -Path $Path -Query $Query))
            if ($Path -eq '/vcenter/network') { return @([pscustomobject]@{ network = 'dvportgroup-12'; name = 'DMZ Mgmt'; type = 'DISTRIBUTED_PORTGROUP' }) }
            return @() }
        $script:UagVcFlavor = @{}
        $p = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5'
        $p.Networks['netInternet'] | Should -Be 'DMZ Mgmt'; $p.Networks['netManagementNetwork'] | Should -Be 'DMZ Mgmt'
        @($script:VcPaths | Where-Object { $_ -like '*/vcenter/network*' }) | Should -Be @('https://vc.example.test:443/api/vcenter/network?networks=dvportgroup-12')
        $script:VcPaths.Clear(); $script:UagVcFlavor = @{ 'vc.example.test:443' = 'rest' }
        $null = Get-UagVmPlacement -VcHost 'vc.example.test' -Port 443 -Token 't' -VmId 'vm-5'
        @($script:VcPaths | Where-Object { $_ -like '*/vcenter/network*' }) | Should -Be @('https://vc.example.test:443/rest/vcenter/network?filter.networks=dvportgroup-12')
        $script:UagVcFlavor = @{}
    }
}
