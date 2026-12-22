# UAG-Automated-Deploy.ps1 0.10.3: what a failure says. A
# child failing in its window said 'exit code 1' and nothing
# more: the lines of its transcript naming an error are now printed under
# the [FAILED] line and in the section 'What failed' (Get-UagTranscriptExcerpt).
# And the closing 'Next:' line of a cycle follows its result
# (Get-UagCycleNextText): it spoke of a finished cycle in a run with no row
# in service. No test here starts a child or reaches a network.
BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers' 'UagTestSupport.ps1')
    $script:Script = Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'
    . (Get-ScriptFunctionScriptBlock $script:Script)
    $script:ScriptPath = $script:Script
    Initialize-UiStyle
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("uad-fix0103-failure-" + [guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path $script:Work -Force
    $script:Work = (Resolve-Path -LiteralPath $script:Work).ProviderPath
    function New-Transcript([string]$Name, [string[]]$Lines) {
        $p = Join-Path $script:Work $Name
        [IO.File]::WriteAllLines($p, $Lines, [System.Text.UTF8Encoding]::new($false))
        return $p
    }
    function St([hashtable]$h) { return ([pscustomobject]$h | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
    function Out-Lines([scriptblock]$Block) { return @(. $Block 6>&1 | ForEach-Object { "$_" }) }
    $script:Head = @('**********************', 'PowerShell transcript start', 'Start time: 20261119120000', '**********************', 'Transcript started, output file is x')
    $script:Foot = @('**********************', 'PowerShell transcript end', 'End time: 20261119120030', '**********************')
}
AfterAll { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-UagTranscriptExcerpt: the lines of a failed child''s transcript naming an error' {
    It 'gives the lines naming an error, in the order of the file, without the frame of the transcript' {
        $p = New-Transcript 'a.transcript.txt' ($script:Head + @(
            'Opening OVA source: /pkg/uag.ova', 'Opening VI target: vi://administrator%40vsphere.local@vcenter.example.test:443/DC/host/Cluster',
            'Error: Invalid target datastore specified (NoSuchDatastore).', 'Completed with errors', 'ovftool exited with code 1') + $script:Foot)
        $said = @(Get-UagTranscriptExcerpt -Path $p)
        $said | Should -Be @('Error: Invalid target datastore specified (NoSuchDatastore).', 'Completed with errors')
    }
    It 'gives the last four at most, none twice, and cuts a long line' {
        $long = 'Error: ' + ('x' * 400)
        $p = New-Transcript 'b.transcript.txt' @('Error: one', 'Error: two', 'Error: two', 'Error: three', 'Error: four', $long)
        $said = @(Get-UagTranscriptExcerpt -Path $p)
        $said.Count | Should -Be 4
        $said[0] | Should -Be 'Error: two'
        $said[1] | Should -Be 'Error: three'
        $said[3].Length | Should -BeLessOrEqual 244
        $said[3] | Should -Match ' \.\.\.$'
        @(Get-UagTranscriptExcerpt -Path $p -Max 1).Count | Should -Be 1
    }
    It 'reads the end of the file only' {
        $p = New-Transcript 'c.transcript.txt' (@('Error: an early line, far from the end') + @(1..80 | ForEach-Object { "progress $_" }) + @('Error: the last word'))
        @(Get-UagTranscriptExcerpt -Path $p) | Should -Be @('Error: the last word')
    }
    It 'shows no secret of the run, no user information of a locator, no color and no control character' {
        Register-Secret 'Tr4nscript-Pw!'
        $esc = [char]27
        $p = New-Transcript 'd.transcript.txt' @(
            "Error: login failed for vi://administrator:Tr4nscript-Pw!@vcenter.example.test/DC",
            "${esc}[31mError: the password Tr4nscript-Pw! was refused${esc}[0m",
            "Error: a tab`tand a bell$([char]7) inside")
        $said = @(Get-UagTranscriptExcerpt -Path $p)
        $said.Count | Should -Be 3
        ($said -join "`n") | Should -Not -Match 'Tr4nscript'
        $said[0] | Should -Match 'vi://\*\*\*@vcenter\.example\.test/DC'
        ($said -join "`n") | Should -Not -Match ([regex]::Escape([string]$esc))
        $said[2] | Should -Be 'Error: a tab and a bell  inside'
    }
    It 'gives nothing for a transcript naming no error, for a file not there and for no path' {
        $p = New-Transcript 'e.transcript.txt' ($script:Head + @('UAG virtual appliance UAG1 deployed successfully') + $script:Foot)
        @(Get-UagTranscriptExcerpt -Path $p).Count | Should -Be 0
        @(Get-UagTranscriptExcerpt -Path (Join-Path $script:Work 'none.transcript.txt')).Count | Should -Be 0
        @(Get-UagTranscriptExcerpt -Path '').Count | Should -Be 0
    }
}

Describe 'The lines of the transcript under the [FAILED] line of a child of a window' {
    It 'prints them under a heading, and into run.log; nothing for a transcript naming no error' {
        $run = Join-Path $script:Work 'run-a'; $null = New-Item -ItemType Directory -Path $run -Force
        $p = New-Transcript 'f.transcript.txt' @('Opening VI target', 'Error: Invalid target datastore specified (NoSuchDatastore).', 'Completed with errors')
        $out = Out-Lines { Write-UagTranscriptExcerpt -Path $p -RunDir $run }
        $text = ($out -join "`n")
        $text | Should -Match 'Its transcript says:'
        $text | Should -Match 'Error: Invalid target datastore specified \(NoSuchDatastore\)\.'
        $text | Should -Match 'Completed with errors'
        (Get-Content -LiteralPath (Join-Path $run 'run.log') -Raw) | Should -Match 'child transcript says: Error: Invalid target datastore specified \(NoSuchDatastore\)\. \| Completed with errors'
        $quiet = New-Transcript 'g.transcript.txt' @('nothing to report')
        @(Out-Lines { Write-UagTranscriptExcerpt -Path $quiet -RunDir $run }).Count | Should -Be 0
    }
}

Describe 'What failed: a failed child says why' {
    BeforeAll {
        $script:Run = Join-Path $script:Work 'run-b'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:Run 'deploy/UAG6') -Force
        $script:Tr = Join-Path $script:Run 'deploy/UAG6/UAG6NEW.transcript.txt'
        [IO.File]::WriteAllLines($script:Tr, @('Opening VI target', 'Error: Invalid target datastore specified (NoSuchDatastore).', 'Completed with errors'), [System.Text.UTF8Encoding]::new($false))
        $now = Get-Date
        $script:A = $now.AddMinutes(-30).ToString('o'); $script:B = $now.AddMinutes(-20).ToString('o'); $script:C = $now.AddMinutes(-10).ToString('o')
    }
    It 'a row failed at deploy carries the lines, and the block prints them under Open:' {
        $st = St @{ name = 'UAG6'; fqdn = 'uag6-adm.example.test'; state = 'failed'; errors = @()
                    steps = [ordered]@{ export = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }
                                         shutdown = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }
                                         deploy = @{ result = 'failed'; at = $script:B; detail = "exit code 1. Transcript: $($script:Tr)"; files = @($script:Tr) }
                                         restore = @{ result = 'ok'; at = $script:C; detail = "'UAG6' powered on again (the replacement is absent)"; files = @() } } }
        $s = Get-UagRowStanding -Mode 'Cycle' -State $st -RunDir $script:Run
        $s.Standing | Should -Be 'failed'
        $s.Step | Should -Be 'deploy'
        @($s.Says) | Should -Be @('Error: Invalid target datastore specified (NoSuchDatastore).', 'Completed with errors')
        $lines = @(Get-UagWhatFailedLines -Standings @($s) -Mode 'Cycle' -RunDir $script:Run -Width 100 | ForEach-Object { [string]$_.Text })
        $open = [array]::IndexOf($lines, ($lines | Where-Object { $_ -match '^\s+Open:' } | Select-Object -First 1))
        $open | Should -BeGreaterThan 0
        $lines[$open + 1] | Should -Match '^\s+Says:\s+Error: Invalid target datastore specified \(NoSuchDatastore\)\.$'
        $lines[$open + 2] | Should -Match '^\s+Completed with errors$'
        $lines[$open + 3] | Should -Match '^\s+Restore:'
    }
    It 'a child still in flight, or left running after its time, is never read' {
        $running = St @{ name = 'UAG6'; fqdn = 'uag6-adm.example.test'; state = 'exported'; errors = @(); child = @{ pid = 4242; startedAt = $script:B; timedOut = $false }
                         steps = [ordered]@{ export = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }
                                              deploy = @{ result = 'running'; at = $script:B; detail = 'pid 4242'; files = @($script:Tr) } } }
        $s1 = Get-UagRowStanding -Mode 'Cycle' -State $running -RunDir $script:Run
        $s1.Standing | Should -Be 'actionNeeded'
        @($s1.Says).Count | Should -Be 0
        $timedOut = St @{ name = 'UAG6'; fqdn = 'uag6-adm.example.test'; state = 'failed'; errors = @(); child = @{ pid = 4242; startedAt = $script:B; timedOut = $true }
                          steps = [ordered]@{ export = @{ result = 'ok'; at = $script:A; detail = ''; files = @() }
                                               deploy = @{ result = 'failed'; at = $script:B; detail = 'still running after 120 min'; files = @($script:Tr) } } }
        $s2 = Get-UagRowStanding -Mode 'Cycle' -State $timedOut -RunDir $script:Run
        $s2.Standing | Should -Be 'actionNeeded'
        @($s2.Says).Count | Should -Be 0
        (@(Get-UagWhatFailedLines -Standings @($s1, $s2) -Mode 'Cycle' -RunDir $script:Run -Width 100 | ForEach-Object { [string]$_.Text }) -join "`n") | Should -Not -Match 'Says:'
    }
    It 'a row failed at another step has no such lines' {
        $st = St @{ name = 'UAG6'; fqdn = 'uag6-adm.example.test'; state = 'failed'; errors = @()
                    steps = [ordered]@{ deploy = @{ result = 'ok'; at = $script:A; detail = ''; files = @($script:Tr) }
                                         verify = @{ result = 'failed'; at = $script:B; detail = 'SAML authentication was not completed within 5 minutes.'; files = @() } } }
        $s = Get-UagRowStanding -Mode 'Cycle' -State $st -RunDir $script:Run
        $s.Step | Should -Be 'verify'
        @($s.Says).Count | Should -Be 0
    }
}

Describe 'Get-UagCycleNextText: the closing line of a cycle follows its result' {
    BeforeAll { $script:Rb = 'the rollback: power the new VM off, then the old one on' }
    It 'every row in service: the words of a finished cycle, and no word of a resume' {
        $t = Get-UagCycleNextText -InPlace -RollbackText $script:Rb -RowsDone 4 -RowsNotDone 0
        $t | Should -Be "Next: the replaced appliances are powered off in vCenter ($($script:Rb)); keep them for the soak period, then delete them by hand; the export under export/<Name>/ is the rollback."
        (Get-UagCycleNextText -RowsDone 2) | Should -Be 'Next: the replaced appliances are quiesced (503) and still running; keep them for the soak period, then retire them by hand; the export under export/<Name>/ is the rollback.'
        (Get-UagCycleNextText -ManualCutover -RowsDone 2) | Should -Match '^Next: the replaced appliances are untouched; move the pool by hand, then quiesce them; '
        (Get-UagCycleNextText -InPlace -RenameOld -RollbackText 'x' -RowsDone 1) | Should -Match 'powered off in vCenter under their suffixed names \(x\)'
    }
    It 'some rows in service: only their old appliances are spoken of, then the resume' {
        $t = Get-UagCycleNextText -InPlace -RollbackText $script:Rb -RowsDone 1 -RowsNotDone 3
        $t | Should -Match '^Next: the appliances replaced by the 1 row in service are powered off in vCenter '
        $t | Should -Match "-Resume -Apply continues an unfinished row at its first step not done \('What failed' below has the rows and the command\)\.$"
        (Get-UagCycleNextText -InPlace -RollbackText $script:Rb -RowsDone 2 -RowsNotDone 2) | Should -Match 'replaced by the 2 rows in service are'
    }
    It 'no row in service: no soak period, the section What failed, the resume' {
        $t = Get-UagCycleNextText -InPlace -RollbackText $script:Rb -RowsDone 0 -RowsNotDone 4
        $t | Should -Be "Next: no row is in service, so no replaced appliance is kept for a soak period yet; 'What failed' below says where each row stands, what was put back, and what to do; -Resume -Apply continues an unfinished row at its first step not done."
        $t | Should -Not -Match 'powered off in vCenter'
    }
}
