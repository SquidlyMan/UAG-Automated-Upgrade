# =============================================================================
#  SECTION A - Standards: presentation, help, disclaimer, logs, secrets
# =============================================================================
# ---- 1. Presentation (color degrades to plain text when redirected) ---------
$script:UiWidth = 78
# $true after a Read-UiInput whose Read-Host returned nothing at all: the
# input is closed, or redirected and at its end (no one can answer).
$script:UiInputEnded = $false
# The layout of the run output (the console of a run; the help pages keep
# their own). $script:UiHang: a wrapped item continues under its own text
# (Get-UiHang) and the blanks a text starts with are its indent; Show-Help
# turns it off for its pages. $script:UiPendingSection: the title of a
# section announced and not yet printed (Write-UiRunSection -Lazy): the
# first line written under it prints the heading, so a section with nothing
# to say prints nothing. $script:UiTableWidth: the width a table may take;
# 0 reads the console window (Get-UiTableWidth), the tests pass a width in.
# $script:UiRowWarnings: the validation warnings of the rows, held back so a
# warning equal for several rows is said once (Add-RowWarning).
$script:UiHang = $true
$script:UiPendingSection = ''
# $true while nothing stands under the heading printed last (and right after
# the launch notice, which ends with a blank line of its own): a blank line
# asked for there is left out, so no heading is followed by an empty line
# and no two blank lines stand together.
$script:UiSectionEmpty = $false
$script:UiTableWidth = 0
# 0.10.6, the preview of a question (Show-UiPromptPreview): a width and a sink the tests pass in.
$script:UiPreviewWidth = 0
$script:UiPreviewSink = $null
$script:UiRowWarnings = $null
# The width of the longest row lead of the run ('[12/12] uag12-prod'), so the
# step names of the sub-headings of an apply stand in one column
# (Write-UiStepHead); 0 pads nothing.
$script:UiLeadWidth = 0
# The run folder, once the run has one: the file lines of the apply phase
# give their paths relative to it (Format-UiRunPath).
$script:UiRunDir = ''

function Initialize-UiStyle {
    # The console colors are on whenever the output is a console (0.8.16):
    # NO_COLOR is not read. -NoColor (the -Off switch here) or
    # OMNISSA_UI_COLOR=0 turns them off; OMNISSA_UI_COLOR=1 forces them on
    # even when the output is redirected (the prompt tests do). The fleet
    # workers take the parent's state. 0.10.1: TERM=dumb (an Emacs shell, a
    # plain serial console, some CI runners) shows the escape sequences as
    # text, so the colors are off there too; OMNISSA_UI_COLOR=1 still forces
    # them on.
    param([switch]$Off)
    $useColor = $true
    try { if ([Console]::IsOutputRedirected) { $useColor = $false } } catch { $useColor = $false }
    if ($env:TERM -eq 'dumb') { $useColor = $false }
    if ($env:OMNISSA_UI_COLOR -eq '0') { $useColor = $false } elseif ($env:OMNISSA_UI_COLOR) { $useColor = $true }
    if ($Off) { $useColor = $false }
    $e = [char]27
    if ($useColor) {
        $script:ui = @{
            Reset   = "$e[0m"
            Banner  = "$e[1;97;44m"
            Section = "$e[1;96;100m"
            Legal   = "$e[1;97;41m"
            Rule    = "$e[38;5;240m"
            Cmd     = "$e[92m"
            Flag    = "$e[1;93m"
            Text    = "$e[38;5;250m"
            Warn    = "$e[1;91m"
            Notice  = "$e[1;93m"
            Ok      = "$e[92m"
            Info    = "$e[96m"
            Url     = "$e[4;94m"
            Dim     = "$e[38;5;244m"
            Prompt  = "$e[1;35m"
            Entry   = "$e[92m"
            Head    = "$e[1;96m"
        }
    } else {
        $script:ui = @{}
        foreach ($k in 'Reset', 'Banner', 'Section', 'Legal', 'Rule', 'Cmd', 'Flag',
                       'Text', 'Warn', 'Notice', 'Ok', 'Info', 'Url', 'Dim', 'Prompt', 'Entry', 'Head') { $script:ui[$k] = '' }
    }
}

function Get-WrappedLines {
    # The words of a text wrapped at -Width, every line behind -Indent. With
    # -Hang the lines after the first sit this many columns deeper (the
    # hanging indent of the run output), and a word too long for any line (a
    # path) stays on the first line when only the head of the item (its tag,
    # bullet or label) stands there: moved down it would start at the same
    # column and still run past the width. -Hang 0 wraps with no hanging
    # indent.
    param([string]$Text, [int]$Width = 78, [string]$Indent = '', [int]$Hang = 0)
    $out = [System.Collections.Generic.List[string]]::new(); $cur = ''
    $lead = $Indent
    $next = if ($Hang -gt 0) { $Indent + (' ' * $Hang) } else { $Indent }
    foreach ($w in ($Text -split '\s+' | Where-Object { $_ })) {
        $cand = if ($cur) { "$cur $w" } else { "$lead$w" }
        if ($cand.Length -le $Width) { $cur = $cand; continue }
        if ($Hang -gt 0 -and $cur -and $out.Count -eq 0 -and $cur.Length -le $next.Length -and ($next.Length + $w.Length) -gt $Width) { $cur = $cand; continue }
        if ($cur) { $out.Add($cur) }
        $lead = $next; $cur = "$lead$w"
    }
    if ($cur) { $out.Add($cur) }
    return $out
}

function Get-UiHang {
    # The hanging indent of one item of the run output: how many columns its
    # continuation lines sit deeper than its first line, so the first line of
    # every item stands out. A leading tag ('[warn] ', '[1/4] ',
    # '[12:00:00] '), a leading bullet ('- ', '1. ') or a leading label
    # ('Run folder: ', 'row 3 [UAG6]: ', '-Only: '; 24 characters at most
    # with its colon, no sentence inside) sets it to the column of the text
    # behind it. A plain paragraph has none (0), or -Default when the caller
    # says the text is one item of a list.
    param([AllowEmptyString()][string]$Text, [int]$Default = 0)
    $t = ([string]$Text).TrimStart()
    if ($t -match '^(\[[^\]\r\n]{1,24}\])\s+\S') { return ($Matches[1].Length + 1) }
    if ($t -match '^(-|\d{1,2}[.)])\s+\S') { return ($Matches[1].Length + 1) }
    if ($t -match '^(-?[A-Za-z](?:[A-Za-z0-9 _''\[\]/-]|\.(?=\S)){0,22}:)\s+\S') { return ($Matches[1].Length + 1) }
    return $Default
}

function Get-UiItemLines {
    # The wrapped lines of one item of the run output. The indent is -Indent
    # when the caller gave one (-IndentGiven), else the blanks the text itself
    # starts with, else -Indent (two blanks); the continuation lines hang
    # under the text behind a leading tag, bullet or label (Get-UiHang), by
    # two columns for a plain -Item, and not at all for a plain paragraph.
    # With $script:UiHang off (the help pages) the text is wrapped as before
    # the layout of the run output: behind -Indent, no hanging indent.
    param([AllowEmptyString()][string]$Text, [string]$Indent = '  ', [switch]$IndentGiven, [switch]$Item, [int]$Width = 0)
    if ($Width -le 0) { $Width = $script:UiWidth }
    if (-not $script:UiHang) { return @(Get-WrappedLines -Text $Text -Width $Width -Indent $Indent) }
    $ind = $Indent
    if (-not $IndentGiven -and $Text -match '^( +)\S') { $ind = $Matches[1] }
    # A line indented under another one (four blanks or more) is an item of the line above it.
    $hang = Get-UiHang -Text $Text -Default $(if ($Item -or $ind.Length -ge 4) { 2 } else { 0 })
    return @(Get-WrappedLines -Text $Text -Width $Width -Indent $ind -Hang $hang)
}

function Get-UiStepLines {
    # A numbered list with the name of each step in a left column and its
    # remark beside it, one step per line; a long remark wraps under itself.
    # -Steps: objects with Name and Remark. -Start: the number of the first
    # step (a list given in two parts counts on). -NameWidth and -Count: the
    # width of the name column and the count of all steps, when the list is
    # one part of a longer one (so both parts line up). Returns the lines.
    param([AllowEmptyCollection()][object[]]$Steps = @(), [int]$Start = 1, [int]$NameWidth = 0, [int]$Count = 0, [string]$Indent = '    ', [int]$Width = 0)
    if ($Width -le 0) { $Width = $script:UiWidth }
    $list = @($Steps)
    foreach ($st in $list) { if (([string]$st.Name).Length -gt $NameWidth) { $NameWidth = ([string]$st.Name).Length } }
    $last = [math]::Max($Count, $Start + $list.Count - 1)
    $numWidth = ([string]$last).Length + 1
    $out = [System.Collections.Generic.List[string]]::new()
    $n = $Start
    foreach ($st in $list) {
        $head = $Indent + ("$n.").PadRight($numWidth) + ' ' + ([string]$st.Name).PadRight($NameWidth)
        $n++
        $remark = [string]$st.Remark
        if (-not $remark) { $out.Add($head.TrimEnd()); continue }
        $pad = ' ' * ($head.Length + 2)
        $wrapped = @(Get-WrappedLines -Text $remark -Width $Width -Indent $pad)
        for ($i = 0; $i -lt $wrapped.Count; $i++) { if ($i -eq 0) { $out.Add($head + '  ' + $wrapped[0].Substring($pad.Length)) } else { $out.Add($wrapped[$i]) } }
    }
    return @($out)
}

function Format-UiRunPath {
    # A console line with every path under the run folder given relative to
    # it ('export/UAG5/x.json'): the run names its folder once, and the file
    # lines of a row no longer repeat it. -RunDir: the run folder (default:
    # $script:UiRunDir, set by the run once its folder exists). The folder
    # itself, without a path behind it, stays as it is. Only the console
    # line is shortened: what goes to a log or a state file is not read here.
    param([AllowEmptyString()][string]$Text, [AllowEmptyString()][string]$RunDir = $script:UiRunDir)
    if (-not $Text -or -not $RunDir) { return [string]$Text }
    $root = $RunDir.TrimEnd('/', '\')
    if (-not $root) { return [string]$Text }
    $t = $Text.Replace($root + [IO.Path]::DirectorySeparatorChar, '')
    if ([IO.Path]::AltDirectorySeparatorChar -ne [IO.Path]::DirectorySeparatorChar) { $t = $t.Replace($root + [IO.Path]::AltDirectorySeparatorChar, '') }
    return $t
}

function Write-UiRule { Write-Host ($script:ui.Rule + ('-' * $script:UiWidth) + $script:ui.Reset) }

function Write-UiSection {
    param([string]$Text, [switch]$Legal)
    Write-Host ''
    $tag = if ($Legal) { $script:ui.Legal } else { $script:ui.Section }
    Write-Host ($tag + ' ' + $Text + ' ' + $script:ui.Reset)
    Write-UiRule
}

function Write-UiRunSection {
    # A section of the run output (the help pages keep Write-UiSection): a
    # blank line, the title, a rule across the text width. -Lazy announces
    # the section without printing it: its heading appears with the first
    # line written under it (every writer of this section and the prompts
    # call Complete-UiRunSection), and a section with nothing to say is
    # replaced by the next one without a trace.
    param([Parameter(Mandatory)][string]$Title, [switch]$Lazy)
    if ($Lazy) { $script:UiPendingSection = $Title; return }
    $script:UiPendingSection = ''
    Write-UiBlank
    Write-Host ($script:ui.Head + '  ' + $Title + $script:ui.Reset)
    Write-Host ($script:ui.Rule + '  ' + ('-' * ($script:UiWidth - 2)) + $script:ui.Reset)
    $script:UiSectionEmpty = $true
}

function Complete-UiRunSection {
    # The heading of a section announced with -Lazy, printed now (once).
    if ($script:UiPendingSection) { Write-UiRunSection -Title $script:UiPendingSection }
}

function Write-UiBlank {
    # A blank line of the run output (between the groups of a section,
    # before a sub-heading, before a heading). Nothing while a section is
    # only announced (its heading starts with a blank line of its own), and
    # nothing right under a heading or right after another blank line of
    # this function.
    if ($script:UiPendingSection -or $script:UiSectionEmpty) { return }
    Write-Host ''
    $script:UiSectionEmpty = $true
}

function ConvertTo-UiPlainText {
    # A text with nothing in it which steers a terminal (0.11.22): the escape
    # sequences and every control character but the tab and the line ends. A
    # line of a run quotes what an appliance, a vCenter Server or a file says,
    # and a value with such a sequence in it could erase a line, print a false
    # one or set the title of the window. -KeepColors leaves the color codes
    # of this script in place (a table with colored cells). Pure.
    param([AllowEmptyString()][AllowNull()][string]$Text, [switch]$KeepColors)
    if ([string]::IsNullOrEmpty($Text) -or $Text -notmatch '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]') { return $Text }
    $esc = [string][char]27
    $own = @()
    if ($KeepColors) { $own = @(@($script:ui.Values) | Where-Object { ([string]$_).StartsWith($esc, [StringComparison]::Ordinal) } | Select-Object -Unique) }
    $rx = '\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?|[\x1b\x9b]\[?[0-9;:?<=>]*[ -/]*[@-~]?|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]'
    if ($own.Count -eq 0) { return [regex]::Replace($Text, $rx, '') }
    $keep = '(?<own>' + (@($own | ForEach-Object { [regex]::Escape([string]$_) }) -join '|') + ')'
    return [regex]::Replace($Text, "$keep|$rx", { param($m) if ($m.Groups['own'].Success) { $m.Value } else { '' } })
}

function Write-UiLine {
    # One line of the run output as it is, never wrapped (a line of a list
    # laid out by its caller, a path): the heading of an announced section
    # first, then the line in -Color.
    param([AllowEmptyString()][string]$Text, [string]$Color = '')
    Complete-UiRunSection
    Write-Host ($Color + (ConvertTo-UiPlainText -Text $Text -KeepColors) + $(if ($Color) { $script:ui.Reset }))
    $script:UiSectionEmpty = $false
}

function Write-UiItem {
    # One item of the run output in one color: the heading of an announced
    # section first, then the wrapped lines of Get-UiItemLines.
    param([string]$Color, [AllowEmptyString()][string]$T, [string]$I = '  ', [bool]$IndentGiven, [bool]$Item)
    Complete-UiRunSection
    $T = ConvertTo-UiPlainText -Text $T
    foreach ($l in (Get-UiItemLines -Text $T -Indent $I -IndentGiven:$IndentGiven -Item:$Item)) { Write-Host ($Color + $l + $script:ui.Reset); $script:UiSectionEmpty = $false }
}

function Write-UiText { param([string]$T, [string]$I = '  ', [switch]$Item)
    Write-UiItem -Color $script:ui.Text -T $T -I $I -IndentGiven $PSBoundParameters.ContainsKey('I') -Item ([bool]$Item) }

function Write-UiWarn { param([string]$T, [string]$I = '  ', [switch]$Item)
    Write-UiItem -Color $script:ui.Warn -T $T -I $I -IndentGiven $PSBoundParameters.ContainsKey('I') -Item ([bool]$Item) }

function Write-UiNote { param([string]$T, [string]$I = '  ', [switch]$Item)
    Write-UiItem -Color $script:ui.Notice -T $T -I $I -IndentGiven $PSBoundParameters.ContainsKey('I') -Item ([bool]$Item) }

function Write-UiOk { param([string]$T, [string]$I = '  ', [switch]$Item)
    Write-UiItem -Color $script:ui.Ok -T $T -I $I -IndentGiven $PSBoundParameters.ContainsKey('I') -Item ([bool]$Item) }

function Write-UiInfo { param([string]$T, [string]$I = '  ', [switch]$Item)
    Write-UiItem -Color $script:ui.Info -T $T -I $I -IndentGiven $PSBoundParameters.ContainsKey('I') -Item ([bool]$Item) }

function Write-UiStepHead {
    # The sub-heading of one step of one row in the apply phase: a blank
    # line, then the lead of the row ('[1/4] UAG5', or the name alone), the
    # step in a column of its own ($script:UiLeadWidth, set by the mode for
    # the longest lead of its run, lines the steps up) and a short remark
    # behind it, on the next line when the three do not fit on one:
    #   [1/4] UAG5  export  (block 1, 1 of 2)
    # The lines of the step follow, indented under it.
    param([AllowEmptyString()][string]$Lead, [Parameter(Mandatory)][string]$Step, [AllowEmptyString()][string]$Remark = '')
    Complete-UiRunSection
    Write-UiBlank
    $script:UiSectionEmpty = $false
    $head = '  ' + $(if ($Lead) { $Lead.PadRight([math]::Max([int]$script:UiLeadWidth, $Lead.Length)) + '  ' }) + $Step
    if ($Remark -and ($head.Length + 2 + $Remark.Length) -le $script:UiWidth) { $head += '  ' + $Remark; $Remark = '' }
    Write-Host ($script:ui.Info + $head + $script:ui.Reset)
    if ($Remark) { foreach ($l in (Get-WrappedLines -Text $Remark -Width $script:UiWidth -Indent '    ' -Hang 2)) { Write-Host ($script:ui.Info + $l + $script:ui.Reset) } }
}

function Write-UiCmd { param([string]$T) Complete-UiRunSection; Write-Host ($script:ui.Cmd + '  ' + $T + $script:ui.Reset); $script:UiSectionEmpty = $false }

function Write-UiCaption { param([string]$T) Complete-UiRunSection; Write-Host ($script:ui.Dim + '  ' + $T + $script:ui.Reset); $script:UiSectionEmpty = $false }

function Write-UiParam {
    param([string]$Flag, [string]$Desc)
    $col = 22
    $lines = @(Get-WrappedLines -Text $Desc -Width ($script:UiWidth - $col))
    $pad = "  $Flag".PadRight($col)
    if (("  $Flag").Length -ge $col) {
        # No room for a separating space: the description starts on the next line.
        Write-Host ($script:ui.Flag + $pad + $script:ui.Reset)
        $pad = ' ' * $col
    }
    $first = $true
    foreach ($l in $lines) {
        if ($first) { Write-Host ($script:ui.Flag + $pad + $script:ui.Reset + $script:ui.Text + $l + $script:ui.Reset); $first = $false }
        else        { Write-Host ($script:ui.Text + (' ' * $col) + $l + $script:ui.Reset) }
    }
}

function Show-LaunchNotice {
    Write-Host ''
    Write-Host ($script:ui.Notice +
      '  UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither' + $script:ui.Reset)
    Write-Host ($script:ui.Notice +
      '  Omnissa nor the authors are liable for any damages. Full text: -Help' + $script:ui.Reset)
    Write-Host ''
    # The notice ends with a blank line: the first heading of the run adds none.
    $script:UiSectionEmpty = $true
}

function Show-Disclaimer {
    Write-UiSection 'LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK' -Legal
    Write-UiWarn ('This script is an UNSUPPORTED utility. It is NOT an Omnissa product ' +
        'or offering, and it is not covered by any Omnissa support, maintenance, or ' +
        'service-level agreement.')
    Write-UiWarn ('It is provided "AS IS" and "AS AVAILABLE", WITHOUT WARRANTY OF ANY ' +
        'KIND, express or implied, including but not limited to the implied warranties ' +
        'of merchantability, fitness for a particular purpose, title, and non-infringement.')
    Write-UiWarn ('YOU USE IT ENTIRELY AT YOUR OWN RISK. You are solely responsible for ' +
        'validating its behavior, for safeguarding the credentials you supply to it, ' +
        'and for any effect it has on your environment or data.')
    Write-UiWarn ('TO THE MAXIMUM EXTENT PERMITTED BY LAW, NEITHER OMNISSA NOR THE ' +
        'AUTHORS OR COPYRIGHT HOLDERS SHALL BE LIABLE FOR ANY CLAIM, LOSS, OR DAMAGES WHATSOEVER - direct, ' +
        'indirect, incidental, special, exemplary, or consequential (including loss of ' +
        'data, revenue, or profits) - arising from or in connection with the use of, or ' +
        'inability to use, this script.')
    Write-UiWarn ('Use of the Omnissa APIs is governed by your agreement with Omnissa; ' +
        'customers assume all responsibility for programmatic use of those APIs.')
}

function Test-UiNonInteractiveHost {
    # $true when this pwsh was started with -NonInteractive (or a prefix of
    # it, such as -noni or -nonint, which pwsh accepts): Read-Host then throws
    # 'PowerShell is in NonInteractive mode' even on a terminal (0.10.1).
    # Only the switches of pwsh itself are read: the scan stops at the first
    # argument which is not a switch (the script path) and at -File,
    # -Command, -EncodedCommand and -CommandWithArgs, whose arguments belong
    # to the script or the command (this script's own -NoIni must never read
    # as -noni); the value after a pwsh option which takes one is skipped.
    # -CommandLine stands in for the process arguments (the tests).
    param([string[]]$CommandLine)
    $args0 = @()
    if ($PSBoundParameters.ContainsKey('CommandLine')) { $args0 = @($CommandLine) }
    else { try { $args0 = @([Environment]::GetCommandLineArgs()) } catch { return $false } }
    $withValue = @('executionpolicy', 'outputformat', 'inputformat', 'workingdirectory', 'configurationname', 'configurationfile', 'custompipename', 'settingsfile', 'windowstyle')
    for ($i = 1; $i -lt $args0.Count; $i++) {
        $a = [string]$args0[$i]
        if ($a -notmatch '^(--?|/)(?<n>[A-Za-z]+)$') { return $false }
        $n = $Matches['n'].ToLowerInvariant()
        if ($n.Length -ge 4 -and 'noninteractive'.StartsWith($n)) { return $true }
        if ($n -in @('f', 'c', 'e', 'ec', 'cwa') -or 'file'.StartsWith($n) -or ($n.Length -ge 2 -and ('command'.StartsWith($n) -or 'encodedcommand'.StartsWith($n) -or 'commandwithargs'.StartsWith($n)))) { return $false }
        if ($n -in @('ep', 'ex', 'o', 'of', 'if', 'inp', 'wd', 'w', 'config', 'settings') -or ($n.Length -ge 3 -and @($withValue | Where-Object { $_.StartsWith($n) }).Count -gt 0)) { $i++ }
    }
    return $false
}

function Test-UiInteractive {
    # $true when a person can answer a prompt; $false under a scheduler or a
    # pipe, and (0.10.1) under 'pwsh -NonInteractive', where Read-Host throws
    # although the input is a terminal.
    try {
        if ([Console]::IsInputRedirected) { return $false }
    } catch { return $false }
    # The -NonInteractive switch is honored for the console host only: an
    # editor's own host (the PowerShell extension of Visual Studio Code starts
    # pwsh with -NonInteractive and answers Read-Host itself) stays a console
    # a person can answer at. Not proven on such a host: docs/NOT-YET-PROVEN.md.
    if ([string]$Host.Name -eq 'ConsoleHost' -and (Test-UiNonInteractiveHost)) { return $false }
    return [Environment]::UserInteractive
}

function Read-UiInput {
    # A prompt for the person at the keyboard (0.8.9): the text in
    # bold purple, the typed entry (the asterisks of a password) in green, so a
    # request for input never reads as a warning (yellow) or an error (red).
    # Read-Host gets no prompt of its own; the colors are written around it
    # and reset afterwards. Returns the line, or a SecureString.
    # 0.10.0: Read-Host hands back nothing at all (not an empty line) when the
    # input is closed, or redirected and at its end. The line is still returned
    # as '' (the contract of every caller), and $script:UiInputEnded says so,
    # so the guided questions of section W stop instead of asking for ever.
    # The same holds for a password: nothing at all from Read-Host
    # -AsSecureString sets the flag, and the caller gets $null.
    # 0.10.3, the console log: the question and its answer are
    # one line of the log, written here once the answer is in. The typed
    # characters never pass through Write-Host (the terminal shows them), so
    # the writers of the log are held for the time of the prompt and the
    # line is built from the answer itself: a typed answer through
    # ConvertTo-UiLoggedAnswer, a password as the word (hidden), never as
    # asterisks (their count is the length of the password).
    # 0.10.4: -LogOnly names the answers a question can have (a
    # yes or no question, the confirmation phrase). Anything else typed there
    # is not logged: a password typed ahead while the console was busy lands
    # at the next question, and such a question waits at the very moments an
    # operator types into the wrong window.
    # 0.11.5 (on Windows the typed answer showed white): the console host
    # writes the text of Write-Host with the colors of the host set around it
    # and puts them back afterwards, and the putting back undoes the green the
    # prompt ends with. On Linux it is ESC[39;49m right after the prompt (seen
    # in a pseudo-terminal); on Windows, by the reading of the console host,
    # the text attribute of the console set back (not seen here).
    # Enter-UiEntryColor sets the green again past the host, right before
    # Read-Host; Exit-UiEntryColor takes it back in the finally, before the
    # reset written as before. The prompt itself is written as before, so the
    # log and every reader of the information stream see the same text.
    param([Parameter(Mandatory)][string]$Prompt, [switch]$AsSecureString, [string[]]$LogOnly)
    Complete-UiRunSection
    $script:UiSectionEmpty = $false
    $typed = $null
    $script:UiLogHold++
    try {
        Write-Host ('  ' + $script:ui.Prompt + $Prompt + ': ' + $script:ui.Reset + $script:ui.Entry) -NoNewline
        $script:UiInputEnded = $false
        $entry = [pscustomobject]@{ HostSet = $false; Saved = $null; Raw = $false }
        try {
            Enter-UiEntryColor -State $entry
            if ($AsSecureString) {
                $secure = Read-Host -AsSecureString
                if ($null -eq $secure) { $script:UiInputEnded = $true }
                return $secure
            }
            $line = Read-Host
            if ($null -eq $line) { $script:UiInputEnded = $true }
            $typed = $line
            return [string]$line
        } finally {
            Exit-UiEntryColor -State $entry
            if ($script:ui.Reset) { Write-Host $script:ui.Reset -NoNewline }
        }
    } finally {
        $script:UiLogHold = [math]::Max(0, [int]$script:UiLogHold - 1)
        Write-UiConsoleLogPrompt -Text ('  ' + $Prompt) -Answer $typed -Secret:$AsSecureString -Ended:([bool]$script:UiInputEnded) -LogOnly $LogOnly
    }
}

function Test-UiEntryColorHost {
    # $true when the color of a typed answer is set past the host (0.11.5): the console host of PowerShell, with its output and its
    # input a console. Every other case keeps the prompt of 0.11.4: another
    # host writes its own way (not known here), a redirected output shows
    # no echo in color, a redirected input shows no echo at all, as do a host which writes no escape sequence
    # at all, since the green written past it would then be the one color
    # of the console (PowerShell takes the sequences out of every Write-Host
    # when $PSStyle.OutputRendering is PlainText, which pwsh sets by itself
    # when NO_COLOR is set) or would print as text (a console without
    # virtual terminal processing, $Host.UI.SupportsVirtualTerminal false).
    # -Facts stands in for the host in the tests (Name, OutRedirected,
    # InRedirected, Vt, Rendering).
    param([hashtable]$Facts)
    if ($null -eq $Facts) {
        try {
            $Facts = @{ Name = [string]$Host.Name; OutRedirected = [bool][Console]::IsOutputRedirected; InRedirected = [bool][Console]::IsInputRedirected
                        Vt = [bool]$Host.UI.SupportsVirtualTerminal; Rendering = [string]$PSStyle.OutputRendering }
        } catch { return $false }
    }
    if ([string]$Facts.Name -ne 'ConsoleHost') { return $false }
    if ([bool]$Facts.OutRedirected -or [bool]$Facts.InRedirected) { return $false }
    if (-not [bool]$Facts.Vt) { return $false }
    if ([string]$Facts.Rendering -eq 'PlainText') { return $false }
    return $true
}

function Switch-UiHostForeground {
    # The foreground color of the console host (0.11.5): -Color sets it and
    # returns the color it had before; -Reset gives the console its default
    # colors back ([Console]::ResetColor()) and returns nothing. Throws when
    # the host refuses; the callers catch. The one place the color of the
    # host is read and set, so a test can stand in for the host.
    param([object]$Color, [switch]$Reset)
    if ($Reset) { [Console]::ResetColor(); return }
    $raw = $Host.UI.RawUI
    $before = $raw.ForegroundColor
    # A color given as a ConsoleColor is set as it is: -1, the unknown color, has no name to cast from.
    $raw.ForegroundColor = $(if ($Color -is [ConsoleColor]) { $Color } else { [ConsoleColor]$Color })
    return $before
}

function Write-UiConsoleRaw {
    # Text straight to the console (0.11.5): past the host, so no color of
    # the host is put back after it, and past the console log, since only
    # the escape sequence of a color is written here. Throws when the
    # console cannot be written; the callers catch.
    param([AllowEmptyString()][string]$Text = '')
    if (-not $Text) { return }
    [Console]::Out.Write($Text)
    [Console]::Out.Flush()
}

function Enter-UiEntryColor {
    # The green of a typed answer, set right before Read-Host (0.11.5): the foreground of the host to Green (bright green, the
    # color of ESC[92m, the entry color of the palette), then the entry
    # sequence itself written past the host, so the echo of the console
    # (the characters typed, the asterisks of a password) takes it. Nothing
    # with the colors off ($script:ui.Entry empty: -NoColor,
    # OMNISSA_UI_COLOR=0, a redirected output) or where Test-UiEntryColorHost
    # says no. -State records what was done, step by step, so
    # Exit-UiEntryColor takes back exactly this, whatever stopped the read.
    # Never throws.
    param([Parameter(Mandatory)]$State)
    try { if (-not $script:ui.Entry -or -not (Test-UiEntryColorHost)) { return } } catch { return }
    try {
        $before = Switch-UiHostForeground -Color ([ConsoleColor]::Green)
        $State.Saved = $before
        $State.HostSet = $true
    } catch { $null = $_ }
    try {
        Write-UiConsoleRaw -Text $script:ui.Entry
        $State.Raw = $true
    } catch { $null = $_ }
}

function Exit-UiEntryColor {
    # Takes back what Enter-UiEntryColor did (0.11.5), in the finally of
    # Read-UiInput: after an answer, an input which ended, an error and
    # Ctrl+C alike. The foreground of the host goes back to the color it
    # had, the unknown color included (-1, what the host reads on Linux, and
    # by the same .NET code on macOS): set back as it was, it keeps the
    # background color of the console (a reset of
    # the console had taken a background set before the question away for
    # the rest of the run). Only a color which cannot be set back is put
    # back by [Console]::ResetColor(). Then the reset sequence, past the
    # host as the entry sequence was. The reset written by Read-UiInput
    # follows as before. Never throws; each step is done once.
    param($State)
    if ($null -eq $State) { return }
    if ($State.HostSet) {
        $State.HostSet = $false
        $back = $false
        $n = -1
        try { if ($null -ne $State.Saved) { $n = [int]$State.Saved } } catch { $n = -1 }
        if ($n -ge -1 -and $n -le 15) {
            try { $null = Switch-UiHostForeground -Color ([Enum]::ToObject([ConsoleColor], $n)); $back = $true } catch { $back = $false }
        }
        if (-not $back) { try { Switch-UiHostForeground -Reset } catch { $null = $_ } }
    }
    if ($State.Raw) {
        $State.Raw = $false
        try { if ($script:ui.Reset) { Write-UiConsoleRaw -Text $script:ui.Reset } } catch { $null = $_ }
    }
}

function Get-UiConsoleWidth {
    # The width of the console window in characters, or 0 when there is none
    # to draw on: the output goes to a file or a pipe, or the host cannot
    # tell. $script:UiPreviewWidth stands in for the window in the tests (a
    # negative number for no window at all).
    if ([int]$script:UiPreviewWidth -ne 0) { return [math]::Max(0, [int]$script:UiPreviewWidth) }
    $w = 0
    try { if (-not [Console]::IsOutputRedirected) { $w = [int]$Host.UI.RawUI.WindowSize.Width } } catch { $w = 0 }
    return $w
}

function Test-UiPromptPreview {
    # $true when the question of a prompt can be shown ahead of its answer
    # (0.10.6): a console window is there and the line fits it without a
    # wrap, since the preview is taken away again by writing blanks over it.
    param([Parameter(Mandatory)][string]$Prompt)
    $w = Get-UiConsoleWidth
    return [bool]($w -gt 0 -and ('  ' + $Prompt + ': ').Length -lt $w)
}

function Show-UiPromptPreview {
    # 0.10.6 (seen live: the question after a browser login showed
    # only once a key was pressed, so the console looked finished): writes
    # the question of a prompt as Read-UiInput will write it, with no line
    # end, while the script still waits for the first key of its answer.
    # The text goes to the console itself, past the console log: the log
    # gets the question once, with its answer, from Read-UiInput.
    # -Hide takes the line away again (a carriage return, blanks, a carriage
    # return), before anything else is printed and before the prompt itself
    # is written. Returns $true when the preview was written or taken away.
    param([Parameter(Mandatory)][string]$Prompt, [switch]$Hide)
    if (-not (Test-UiPromptPreview -Prompt $Prompt)) { return $false }
    $plain = '  ' + $Prompt + ': '
    $text = if ($Hide) { "`r" + (' ' * $plain.Length) + "`r" } else { '  ' + $script:ui.Prompt + $Prompt + ': ' + $script:ui.Reset }
    try {
        if ($null -ne $script:UiPreviewSink) { & $script:UiPreviewSink $text }
        else { [Console]::Out.Write($text); [Console]::Out.Flush() }
        return $true
    } catch { return $false }
}

function Read-UiCredential {
    # The credential prompt of this script in place of Get-Credential, whose
    # banner and colors belong to the host: the message and the two prompts in
    # the style of Read-UiInput. A user name offered in brackets is taken on
    # Enter. Returns a PSCredential, or $null when no password is entered, or
    # when the input ended before a user name arrived (0.10.0: the question
    # for the user name no longer repeats for ever on a closed input).
    param([Parameter(Mandatory)][string]$Message, [string]$UserName)
    Complete-UiRunSection
    $script:UiSectionEmpty = $false
    Write-Host ('  ' + $script:ui.Prompt + $Message + $script:ui.Reset)
    # The two questions reach the console log only once the password is a
    # registered secret, so a password typed at the question for the user name is masked there.
    Enter-UiConsoleLogDefer
    $entered = $false
    try {
        $u = ''
        if ($UserName) {
            $u = Read-UiInput -Prompt "User name [$UserName]"
            if ([string]::IsNullOrWhiteSpace($u)) { $u = $UserName }
        } else {
            while ([string]::IsNullOrWhiteSpace($u)) {
                $u = Read-UiInput -Prompt 'User name'
                if ($script:UiInputEnded) { Write-Host ''; return $null }
            }
        }
        $p = Read-UiInput -Prompt "Password for user $($u.Trim())" -AsSecureString
        if ($null -eq $p -or $p.Length -eq 0) { return $null }
        $cred = [pscredential]::new($u.Trim(), $p)
        try { Register-Secret $cred.GetNetworkCredential().Password } catch { $null = $_ }
        $entered = $true
        return $cred
    } finally {
        # A prompt given up has no password to mask a slip with: its answers are not logged.
        if ($entered) { Exit-UiConsoleLogDefer }
        else { Exit-UiConsoleLogDefer -Drop -Note '  (a credential prompt was given up before its password; its answers are not logged)' }
    }
}

function Format-UagTextTable {
    # A plain text table (the header, a rule, one line per row), every column
    # as wide as its longest value, one space between columns: no header ever
    # wraps, whatever the host's width (0.8.12; Format-Table had squeezed the
    # last column of the validation table to one letter per line). -MaxWidth
    # caps a column; a longer value ends in an ellipsis. Returns the lines.
    # The layout of the run output adds three options, none of which changes
    # a value: -Headers gives a column another heading than its property name
    # (@{ NewVm = 'New VM' }), -Gap sets the blanks between two columns (1),
    # -Indent stands before every line, -Right names the columns whose
    # values stand at the right edge of their column (figures).
    # 0.11.5, -CellColor: a color per cell of the named columns (the column
    # Name free: green for yes, red for no). Each key is a column, each value
    # a script block handed the value of the cell (whole, before -MaxWidth
    # caps it; as its first argument and as $_) and answering a code of
    # $script:ui, or nothing. The widths and the blanks are those of the line
    # without colors, and the codes stand around the text of the cell only
    # (Add-UiCellColor), so a line with its codes taken out is the line
    # without -CellColor, byte for byte. The heading and the rule are never
    # colored.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string[]]$Columns, [hashtable]$MaxWidth = @{},
          [hashtable]$Headers = @{}, [int]$Gap = 1, [string]$Indent = '', [string[]]$Right = @(), [hashtable]$CellColor = @{})
    $heads = [string[]]@($Columns | ForEach-Object { if ($Headers.ContainsKey($_)) { [string]$Headers[$_] } else { [string]$_ } })
    $between = ' ' * [math]::Max(1, $Gap)
    $lead = [string]$Indent
    $rightCols = @($Right)
    $table = [System.Collections.Generic.List[string[]]]::new()
    $tints = [System.Collections.Generic.List[string[]]]::new()
    foreach ($r in @($Rows)) {
        $line = [string[]]::new($Columns.Count)
        $tint = [string[]]::new($Columns.Count)
        for ($i = 0; $i -lt $Columns.Count; $i++) {
            $c = $Columns[$i]
            $v = [string](Get-UagProp $r $c)
            $tint[$i] = if ($CellColor.Count -gt 0 -and $CellColor.ContainsKey($c)) { Get-UiCellColorCode -Judge $CellColor[$c] -Value $v } else { '' }
            $cap = if ($MaxWidth.ContainsKey($c)) { [int]$MaxWidth[$c] } else { 0 }
            if ($cap -gt 3 -and $v.Length -gt $cap) { $v = $v.Substring(0, $cap - 3) + '...' }
            $line[$i] = $v
        }
        $table.Add($line)
        $tints.Add($tint)
    }
    $w = [int[]]::new($Columns.Count)
    for ($i = 0; $i -lt $Columns.Count; $i++) {
        $w[$i] = $heads[$i].Length
        foreach ($line in $table) { if ($line[$i].Length -gt $w[$i]) { $w[$i] = $line[$i].Length } }
    }
    $fmt = {
        param([string[]]$vals, [string[]]$codes)
        $parts = for ($i = 0; $i -lt $Columns.Count; $i++) {
            if ($null -ne $codes -and $codes[$i]) {
                # The blanks are counted on the text of the cell; the codes add none.
                $pad = ' ' * [math]::Max(0, $w[$i] - $vals[$i].Length)
                $cell = Add-UiCellColor -Text $vals[$i] -Code $codes[$i]
                if ($Columns[$i] -in $rightCols) { $pad + $cell } else { $cell + $pad }
            }
            elseif ($Columns[$i] -in $rightCols) { $vals[$i].PadLeft($w[$i]) } else { $vals[$i].PadRight($w[$i]) }
        }
        return ($lead + ($parts -join $between)).TrimEnd()
    }
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add((& $fmt $heads))
    $out.Add((& $fmt ([string[]]@($w | ForEach-Object { '-' * $_ }))))
    for ($k = 0; $k -lt $table.Count; $k++) { $out.Add((& $fmt $table[$k] $tints[$k])) }
    return @($out)
}

function Get-UiCellColorCode {
    # The color of one cell of a table (-CellColor, 0.11.5): the script
    # block of its column handed the value of the cell, as its first
    # argument and as $_, and its answer as text. '' when the block answers
    # nothing or fails, so a color never breaks a table.
    param($Judge, [AllowEmptyString()][string]$Value = '')
    if ($Judge -isnot [scriptblock]) { return '' }
    try {
        $vars = [System.Collections.Generic.List[psvariable]]::new()
        $vars.Add([psvariable]::new('_', $Value))
        return [string](@($Judge.InvokeWithContext($null, $vars, @(, $Value))) -join '')
    } catch { return '' }
}

function Add-UiCellColor {
    # The text of one cell with its color (0.11.5): the code before the
    # text, the reset of $script:ui right after its last character which is
    # not a blank, the blanks it ends with behind the reset. A table line
    # ends at its last character which is not a blank (TrimEnd), with the
    # codes in it or without, so taking the codes out of a colored line
    # gives the plain line. The text as it is for an empty code and for a
    # text of blanks only.
    param([AllowEmptyString()][string]$Text = '', [AllowEmptyString()][string]$Code = '')
    if (-not $Code) { return $Text }
    $core = $Text.TrimEnd()
    if (-not $core) { return $Text }
    return $Code + $core + [string]$script:ui.Reset + $Text.Substring($core.Length)
}

function Get-UiTableWidth {
    # The width a table of the run output may take: $script:UiTableWidth when
    # set (the tests pass a width in), else the width of the console window,
    # else 100: the output is redirected (a file, a pipe: no window to fit),
    # or the host cannot tell.
    if ([int]$script:UiTableWidth -gt 0) { return [int]$script:UiTableWidth }
    $w = 0
    try { if (-not [Console]::IsOutputRedirected) { $w = [int]$Host.UI.RawUI.WindowSize.Width } } catch { $w = 0 }
    if ($w -lt 20) { return 100 }
    return $w
}

function Get-UiTableLines {
    # The lines of one table of the run output (the per-row facts of a plan:
    # one line per row instead of one sentence per row). Aligned columns, two
    # blanks between them (one when two do not fit), behind -Indent, built by
    # Format-UagTextTable. A table still wider than -Width (0:
    # Get-UiTableWidth) is given in the stacked form instead, so a narrow window never shows a broken table: per row
    # one 'Heading : value' line per column, the headings aligned, a blank
    # line between two rows. No value is changed in either form (-MaxWidth
    # caps a column of the table form as Format-UagTextTable does; the
    # stacked form shows every value whole): only blanks are added, so wide
    # and narrow characters pass as they are.
    # 0.11.5, -CellColor (Format-UagTextTable): the form, the gap and the
    # widths are chosen on the lines without colors, as before; the colored
    # lines are then made with the same gap. In the stacked form the value
    # behind ' : ' of the column takes the color.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string[]]$Columns, [hashtable]$Headers = @{},
          [hashtable]$MaxWidth = @{}, [int]$Width = 0, [string]$Indent = '  ', [string[]]$Right = @(), [hashtable]$CellColor = @{})
    if ($Width -le 0) { $Width = Get-UiTableWidth }
    foreach ($gap in 2, 1) {
        $lines = @(Format-UagTextTable -Rows @($Rows) -Columns $Columns -MaxWidth $MaxWidth -Headers $Headers -Gap $gap -Indent $Indent -Right $Right)
        $widest = 0
        foreach ($l in $lines) { if ($l.Length -gt $widest) { $widest = $l.Length } }
        if ($widest -le $Width) {
            if ($CellColor.Count -gt 0) { return @(Format-UagTextTable -Rows @($Rows) -Columns $Columns -MaxWidth $MaxWidth -Headers $Headers -Gap $gap -Indent $Indent -Right $Right -CellColor $CellColor) }
            return $lines
        }
    }
    $heads = [string[]]@($Columns | ForEach-Object { if ($Headers.ContainsKey($_)) { [string]$Headers[$_] } else { [string]$_ } })
    $hw = 0
    foreach ($h in $heads) { if ($h.Length -gt $hw) { $hw = $h.Length } }
    $out = [System.Collections.Generic.List[string]]::new()
    $first = $true
    foreach ($r in @($Rows)) {
        if (-not $first) { $out.Add('') }
        $first = $false
        for ($i = 0; $i -lt $Columns.Count; $i++) {
            $v = [string](Get-UagProp $r $Columns[$i])
            if ($CellColor.Count -gt 0 -and $CellColor.ContainsKey($Columns[$i])) { $v = Add-UiCellColor -Text $v -Code (Get-UiCellColorCode -Judge $CellColor[$Columns[$i]] -Value $v) }
            $out.Add(($Indent + $heads[$i].PadRight($hw) + ' : ' + $v).TrimEnd())
        }
    }
    return @($out)
}

function Write-UiTable {
    # One table of the run output on the console (Get-UiTableLines), in the
    # console's own color as the tables before it. -Width is for the tests.
    # -CellColor (0.11.5): a color for the cells of named columns, as
    # Format-UagTextTable takes it; the console log keeps the lines without
    # the codes (ConvertTo-UiLogLine takes them out).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string[]]$Columns, [hashtable]$Headers = @{},
          [hashtable]$MaxWidth = @{}, [int]$Width = 0, [string]$Indent = '  ', [string[]]$Right = @(), [hashtable]$CellColor = @{})
    Complete-UiRunSection
    foreach ($l in (Get-UiTableLines -Rows @($Rows) -Columns $Columns -Headers $Headers -MaxWidth $MaxWidth -Width $Width -Indent $Indent -Right $Right -CellColor $CellColor)) { Write-Host $l }
    $script:UiSectionEmpty = $false
}

function Write-UagPlanTable {
    # The dry run's validation table (Deploy and Cycle): one line per INI,
    # within 100 columns (0.8.12). The INI as its file name, since the row
    # list above and the dry-run lines carry the full path; the vCenter target
    # once below the table instead of a column.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [int]$Width = 0)
    $rows = foreach ($p in @($Plans)) {
        $ini = [string](Get-UagProp $p 'Path'); if (-not $ini) { $ini = [string](Get-UagProp $p 'Label') }
        [pscustomobject]@{ Name = [string](Get-UagProp $p 'Name'); Ini = $(if ($ini) { Split-Path -Leaf $ini } else { '' }); VmName = [string](Get-UagProp $p 'VmName')
                           Option = [string](Get-UagProp $p 'Option'); Ip0 = [string](Get-UagProp $p 'Ip0'); VerifyAt = [string](Get-UagProp $p 'VerifyTarget') }
    }
    Write-UiTable -Rows @($rows) -Columns @('Name', 'Ini', 'VmName', 'Option', 'Ip0', 'VerifyAt') -MaxWidth @{ Ini = 40; VerifyAt = 40 } -Width $Width
    $targets = @($Plans | ForEach-Object { $ti = Get-UagProp $_ 'TargetInfo'; if ($ti) { [string](Get-UagProp $ti 'HostName') } } | Where-Object { $_ } | Sort-Object -Unique)
    if ($targets.Count -gt 0) { Write-UiBlank }
    foreach ($t in $targets) { Write-UiLine -Text "  vCenter target: $t" }
}

function Get-UiWarningGroups {
    # Say a thing once: the warnings of several rows grouped by the rows
    # holding them. Two warnings are the same when their texts are equal once
    # the label of the row is taken off (the callers hand the text without
    # it). -Items: objects with Row (the name of the row; '' for a warning of
    # no row), Message and, optionally, Kind ('warn' or 'note'). -AllRows:
    # the names of every row of the run, in their order. Returned, in the
    # order they are printed: the warnings of no row (no heading), the ones
    # every row holds ('All 4 rows (a, b, c, d)', for two rows or more), the
    # ones several rows hold ('c, d'), in the order each set first appears,
    # then the rows holding warnings of their own, in the order of the rows.
    # Each group: Heading, Rows and Messages (objects with Kind and Text, in
    # the order they first appeared).
    param([AllowEmptyCollection()][object[]]$Items = @(), [AllowEmptyCollection()][string[]]$AllRows = @())
    $order = [System.Collections.Generic.List[string]]::new()
    foreach ($n in @($AllRows)) { if ($n -and -not $order.Contains([string]$n)) { $order.Add([string]$n) } }
    foreach ($it in @($Items)) { $n = [string](Get-UagProp $it 'Row'); if ($n -and -not $order.Contains($n)) { $order.Add($n) } }
    $msgs = [System.Collections.Specialized.OrderedDictionary]::new()
    foreach ($it in @($Items)) {
        $kind = [string](Get-UagProp $it 'Kind'); if (-not $kind) { $kind = 'warn' }
        $key = "$kind`n$([string](Get-UagProp $it 'Message'))"
        if (-not $msgs.Contains($key)) { $msgs[$key] = [pscustomobject]@{ Kind = $kind; Text = [string](Get-UagProp $it 'Message'); Rows = [System.Collections.Generic.List[string]]::new() } }
        $n = [string](Get-UagProp $it 'Row')
        if (-not $msgs[$key].Rows.Contains($n)) { $msgs[$key].Rows.Add($n) }
    }
    $sets = [System.Collections.Specialized.OrderedDictionary]::new()
    foreach ($m in @($msgs.Values)) {
        # A warning some rows hold and no row holds too (a text of two origins) stays with its rows.
        $named = @($order | Where-Object { $m.Rows.Contains($_) })
        $setKey = $named -join "`n"
        if (-not $sets.Contains($setKey)) { $sets[$setKey] = [pscustomobject]@{ Heading = ''; Rows = @($named); Messages = [System.Collections.Generic.List[object]]::new() } }
        $sets[$setKey].Messages.Add([pscustomobject]@{ Kind = $m.Kind; Text = $m.Text })
    }
    $general = @($sets.Values | Where-Object { $_.Rows.Count -eq 0 })
    $all = @($sets.Values | Where-Object { $_.Rows.Count -ge 2 -and $_.Rows.Count -eq $order.Count })
    $some = @($sets.Values | Where-Object { $_.Rows.Count -ge 2 -and $_.Rows.Count -lt $order.Count })
    $single = @($sets.Values | Where-Object { $_.Rows.Count -eq 1 } | Sort-Object { $order.IndexOf($_.Rows[0]) })
    foreach ($g in $all) { $g.Heading = "All $($g.Rows.Count) rows ($($g.Rows -join ', '))" }
    foreach ($g in @($some) + @($single)) { $g.Heading = $g.Rows -join ', ' }
    return @(@($general) + @($all) + @($some) + @($single) | ForEach-Object { [pscustomobject]@{ Heading = $_.Heading; Rows = @($_.Rows); Messages = @($_.Messages) } })
}

function Write-UiWarningGroups {
    # The groups of Get-UiWarningGroups on the console: the heading of each
    # group, its warnings under it (yellow, as every warning), a blank line
    # between two groups.
    param([AllowEmptyCollection()][object[]]$Groups = @())
    foreach ($g in @($Groups)) {
        Write-UiBlank
        $ind = '  '
        if ($g.Heading) { Write-UiInfo "  $($g.Heading)" -Item; $ind = '    ' }
        foreach ($m in @($g.Messages)) { Write-UiNote "$ind[$($m.Kind)] $($m.Text)" }
    }
}

# ---- 2. Audit log, error log, secret masking --------------------------------
$script:RunStarted   = Get-Date
$script:AuditPath    = $null
$script:AuditWritten = $false
$script:ErrorPath    = $null
# 0.10.3: the error log is on by default. $script:ErrorHeld holds the lines
# of the entries raised before the run folder exists ($null: nothing is
# held); $script:ErrorPathDefault says the log is the run folder's own
# errors.log, not a file -ErrorLog named. $script:UagRunOutcome is how the
# run ended, recorded by the first Write-AuditEntry of the run.
$script:ErrorHeld        = $null
$script:ErrorPathDefault = $false
$script:UagRunOutcome    = $null
$script:SecretValues = [System.Collections.Generic.List[string]]::new()

function Register-Secret {
    # Every credential is registered the moment it is resolved; Protect-Text
    # then masks it in every console line, log line and file the script writes.
    # 0.10.1: every value of 3 characters or more is registered (it was 6:
    # a 5-character UEM console password went unmasked). A value of 1 or 2
    # characters is not: masking it would blank out letters and digits in
    # every line of the run, and no password policy of the appliance, UEM or
    # vCenter accepts one so short.
    param([string]$Value)
    # A value of asterisks only is the appliance's own mask of a stored secret
    # ('*****'), never a secret: registering it would mask every mask.
    if (-not [string]::IsNullOrWhiteSpace($Value) -and $Value.Length -ge 3 -and $Value.Trim('*').Length -gt 0 -and
        -not $script:SecretValues.Contains($Value)) { $script:SecretValues.Add($Value) }
}

# 0.11.9: the name of a vault secret is hidden by default, wherever it is
# printed or written outside the manifest: every print site passes the name
# through Format-UagSecretName, which returns the placeholder below unless
# -ShowSecretNames ($script:UagShowSecretNames, set by main and taken back by
# a resume). The global mask (Register-Secret, Protect-Text) is for secret
# VALUES alone: a name is never registered with it, so a name equal to a
# common word ('admin') blanks no other text. The vault's own error texts
# quote the name ('The secret <name> was not found.'): Hide-UagSecretNameText
# rewrites such a text before it is printed or thrown again.
# With -ShowSecretNames a name prints only
# once the vault has READ it in this process ($script:UagVaultReadNames,
# filled by Get-UagVaultSecret). A name the vault could not read, or has not
# read yet, may be a password typed by mistake into a name parameter: it
# stays the placeholder even with the switch, in the vault's own error text
# too. Values of secrets, passcodes and passwords are never printed under any
# switch.
$script:UagShowSecretNames = $false
$script:UagSecretNamePlaceholder = '(name hidden)'
$script:UagVaultReadNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

function Test-UagSecretNameShown {
    # $true when a line may print this vault name: -ShowSecretNames is in
    # effect and the vault has read the secret of this name in this process.
    param([AllowNull()][AllowEmptyString()][string]$Name)
    return [bool]($script:UagShowSecretNames -and -not [string]::IsNullOrEmpty($Name) -and $script:UagVaultReadNames.Contains($Name))
}

function Format-UagSecretName {
    # The name of a vault secret as a sentence prints it: the placeholder
    # '(name hidden)', or, with -ShowSecretNames and once the vault has read
    # the secret (Test-UagSecretNameShown), the name in single quotes. A
    # command line prints a name shown as the argument PowerShell takes
    # (ConvertTo-UagGuideArgument: quoted only where it needs it). A value of
    # a secret never passes here.
    param([AllowNull()][AllowEmptyString()][string]$Name)
    if (Test-UagSecretNameShown -Name $Name) { return "'" + [string]$Name + "'" }
    return $script:UagSecretNamePlaceholder
}

function Format-UagSecretNameTable {
    # A table of user -> vault secret name (-AdminUserSecretName) as a line
    # prints it: 'alice -> (name hidden); monitor -> (name hidden)', the user
    # names visible, each secret name through Format-UagSecretName.
    param([AllowNull()]$Table)
    if ($null -eq $Table) { return '' }
    $pairs = @(if ($Table -is [System.Collections.IDictionary]) { foreach ($k in @($Table.Keys | Sort-Object)) { "$k -> $(Format-UagSecretName -Name ([string]$Table[$k]))" } }
               else { foreach ($p in @($Table.PSObject.Properties | Sort-Object -Property Name)) { "$($p.Name) -> $(Format-UagSecretName -Name ([string]$p.Value))" } })
    return ($pairs -join '; ')
}

function Test-UagNameTokenEdge {
    # $true when the character at -Index of -Text bounds a whole token: the
    # start or the end of the text, a blank, or a punctuation mark.
    param([string]$Text, [int]$Index)
    if ($Index -lt 0 -or $Index -ge $Text.Length) { return $true }
    $c = $Text[$Index]
    return ([char]::IsWhiteSpace($c) -or [char]::IsPunctuation($c) -or [char]::IsSymbol($c))
}

function Hide-UagSecretNameText {
    # A text (the vault's own message above all) with every name of -Names
    # the line may not print (Test-UagSecretNameShown) replaced by the
    # placeholder. Literal comparisons without regard to letter case, never a
    # pattern built from a name (0.11.9), so a name
    # equal to a common word ('secret', 'The', 'a') leaves the rest of the
    # text alone, in three passes, the longest name first:
    #   1. the phrases of SecretManagement which carry the name: 'The secret
    #      <name> was not found', 'Unable to get secret <name> from vault',
    #      'secret <name> from vault', 'Secret <name> not found', 'A secret
    #      with name <name>', 'the secret <name> does not exist';
    #   2. the quoted forms, 'name' and "name";
    #   3. the name as a whole token, bounded by the start or the end of the
    #      text, a blank or a punctuation mark.
    param([AllowNull()][AllowEmptyString()][string]$Text, [AllowEmptyCollection()][string[]]$Names = @())
    if ([string]::IsNullOrEmpty($Text)) { return [string]$Text }
    $t = [string]$Text
    $ph = $script:UagSecretNamePlaceholder
    $hide = @($Names | Where-Object { -not [string]::IsNullOrEmpty($_) -and -not (Test-UagSecretNameShown -Name $_) } | Sort-Object -Unique | Sort-Object -Property Length -Descending)
    if ($hide.Count -eq 0) { return $t }
    $cmp = [StringComparison]::OrdinalIgnoreCase
    $phrases = @(
        @('The secret ', ' was not found'), @('Unable to get secret ', ' from vault'), @('secret ', ' from vault'),
        @('Secret ', ' not found'), @('A secret with name ', ''), @('the secret ', ' does not exist'), @('Secret ', ' was not found')
    )
    # Pass 1 writes a marker in place of each phrase (its words are then out
    # of reach of pass 3, a name such as 'secret' or 'was' included); the
    # markers become the phrases with the placeholder at the end.
    $done = [System.Collections.Generic.List[string]]::new()
    foreach ($n in $hide) {
        foreach ($q in @("'$n'", "`"$n`"", $n)) {
            foreach ($pp in $phrases) {
                $find = $pp[0] + $q + $pp[1]
                while ($t.IndexOf($find, $cmp) -ge 0) {
                    $k0 = $t.IndexOf($find, $cmp)
                    $orig = $t.Substring($k0, $find.Length)
                    $done.Add($orig.Substring(0, $pp[0].Length) + $ph + $orig.Substring($orig.Length - $pp[1].Length))
                    $t = $t.Substring(0, $k0) + "$([char]1)$($done.Count - 1)$([char]2)" + $t.Substring($k0 + $find.Length)
                }
            }
        }
    }
    # Pass 2: the quoted forms.
    foreach ($n in $hide) {
        foreach ($q in @("'$n'", "`"$n`"")) { $t = $t.Replace($q, $ph, $cmp) }
    }
    # Pass 3: whole tokens, never inside a placeholder or a marker written
    # already (the split keeps them, at the odd places of the list).
    $sep = '(' + [regex]::Escape($ph) + '|\x01\d+\x02)'
    foreach ($n in $hide) {
        $parts = [regex]::Split($t, $sep)
        for ($k = 0; $k -lt $parts.Count; $k += 2) {
            $seg = $parts[$k]
            $sb = [System.Text.StringBuilder]::new()
            $i = 0
            while ($i -lt $seg.Length) {
                $j = $seg.IndexOf($n, $i, $cmp)
                if ($j -lt 0) { [void]$sb.Append($seg.Substring($i)); break }
                if ((Test-UagNameTokenEdge -Text $seg -Index ($j - 1)) -and (Test-UagNameTokenEdge -Text $seg -Index ($j + $n.Length))) {
                    [void]$sb.Append($seg.Substring($i, $j - $i)); [void]$sb.Append($ph); $i = $j + $n.Length
                } else {
                    [void]$sb.Append($seg.Substring($i, $j - $i + 1)); $i = $j + 1
                }
            }
            $parts[$k] = $sb.ToString()
        }
        $t = $parts -join ''
    }
    for ($k = 0; $k -lt $done.Count; $k++) { $t = $t.Replace("$([char]1)$k$([char]2)", $done[$k]) }
    return $t
}

function Get-UagVaultSecret {
    # The one call of Get-Secret (SecretManagement) in the script. The warnings of the vault are collected (-WarningAction
    # SilentlyContinue -WarningVariable, and the warning stream of a plain
    # function) and printed through Hide-UagSecretNameText, its verbose lines
    # are off for the call, and a secret read puts its name into
    # $script:UagVaultReadNames. A failure throws the vault's text
    # with the name hidden; the caller puts the parameter in front
    # (Add-UagVaultParameterLead).
    param([Parameter(Mandatory)][string]$Name)
    $cmd = Get-Command -Name Get-Secret -ErrorAction SilentlyContinue
    $splat = @{ Name = $Name; ErrorAction = 'Stop' }
    if ($cmd -and $cmd.Parameters -and $cmd.Parameters.ContainsKey('WarningAction')) {
        $splat['WarningAction'] = 'SilentlyContinue'; $splat['WarningVariable'] = 'uagVaultWarnings'; $splat['Verbose'] = $false
    }
    $uagVaultWarnings = $null
    $out = @()
    $failure = $null
    try {
        $VerbosePreference = 'SilentlyContinue'
        $out = @(Get-Secret @splat 3>&1 4>$null)
    } catch { $failure = $_ }
    $warnTexts = @(@($uagVaultWarnings) + @($out | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) | Where-Object { $null -ne $_ } |
                   ForEach-Object { if ($_ -is [System.Management.Automation.WarningRecord]) { $_.Message } else { [string]$_ } } | Select-Object -Unique)
    foreach ($w in $warnTexts) { Write-Warning (Protect-Text (Hide-UagSecretNameText -Text ([string]$w) -Names @($Name))) }
    if ($failure) { throw (Hide-UagSecretNameText -Text ([string]$failure.Exception.Message) -Names @($Name)) }
    $s = @($out | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })
    if ($s.Count -eq 0) { throw "The secret $(Format-UagSecretName -Name $Name) was not found." }
    [void]$script:UagVaultReadNames.Add($Name)
    return $s[0]
}

function Add-UagVaultParameterLead {
    # An error of a vault secret whose name
    # is hidden says which secret failed by its parameter, and for an Admin UI
    # user by the user: '-RootSecretName: The secret (name hidden) was not
    # found.', "-AdminUserSecretName (user 'alice'): ...". A text naming the
    # parameter at its start already is returned as it is.
    param([AllowNull()][AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$Parameter, [string]$User = '')
    $p = '-' + $Parameter.TrimStart('-')
    if ([string]$Text -and ([string]$Text).StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { return [string]$Text }
    return "$p$(if ($User) { " (user '$User')" }): $Text"
}

function Protect-Text {
    # 0.10.1: the longest secret is masked first, so a secret which holds
    # another one (a vCenter password starting with the root password) is
    # masked whole instead of leaving its tail in clear.
    # 0.10.1: every occurrence of every secret is found on the
    # text as it came, the spans which overlap are joined, and each joined
    # span becomes one mask. Replacing one secret after another had left the
    # head of a secret in clear when its tail was the start of another one
    # ('K3yOne-Shared' and 'Shared-K3yTwo!' in 'K3yOne-Shared-K3yTwo!').
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    if ($null -eq $script:SecretValues -or $script:SecretValues.Count -eq 0) { return $Text }
    $spans = [System.Collections.Generic.List[int[]]]::new()
    foreach ($sv in @($script:SecretValues)) {
        if ([string]::IsNullOrEmpty($sv)) { continue }
        $i = $Text.IndexOf($sv, [StringComparison]::Ordinal)
        while ($i -ge 0) {
            $spans.Add([int[]]@($i, ($i + $sv.Length)))
            if ($i + 1 -ge $Text.Length) { break }
            $i = $Text.IndexOf($sv, $i + 1, [StringComparison]::Ordinal)
        }
    }
    if ($spans.Count -eq 0) { return $Text }
    $sb = [System.Text.StringBuilder]::new()
    $pos = 0; $curStart = -1; $curEnd = -1
    foreach ($sp in @($spans | Sort-Object -Property { $_[0] }, { - $_[1] })) {
        if ($curStart -lt 0) { $curStart = $sp[0]; $curEnd = $sp[1]; continue }
        if ($sp[0] -lt $curEnd) { if ($sp[1] -gt $curEnd) { $curEnd = $sp[1] }; continue }
        $null = $sb.Append($Text, $pos, $curStart - $pos).Append('********')
        $pos = $curEnd; $curStart = $sp[0]; $curEnd = $sp[1]
    }
    $null = $sb.Append($Text, $pos, $curStart - $pos).Append('********')
    if ($curEnd -lt $Text.Length) { $null = $sb.Append($Text, $curEnd, $Text.Length - $curEnd) }
    return $sb.ToString()
}

# The user information of a locator, as one pattern for every reader (0.10.1):
# the scheme (group 1), then either an '@' inside the authority
# ('scheme://user@host'), or a ':' inside the authority followed, anywhere
# later in the value, by an '@' ('scheme://user:pa/ss@host': a password
# holding '/', '?' or '#' ends the authority early for a URL parser and had
# read as a locator without user information). A blank or a quote ends the
# locator. An '@' in a path alone ('https://host/file@2x.ova') is no user
# information; behind a port number ('https://host:8443/a@b') it reads as
# one, the safe side. Two forms: inside a text a blank or a double quote
# ends the locator (a single quote does not: it is allowed in a password);
# for a value which is a locator as a whole nothing ends it, so a password
# holding a blank or a quote is seen too.
$script:UagUrlUserInfoRegex = '(?i)(\b[a-z][a-z0-9+.-]*://)(?<ui>[^/?#\s":]*:[^\s"]*|[^/?#\s"]*)@'
$script:UagUrlUserInfoValueRegex = '^(?i)([a-z][a-z0-9+.-]*://)(?<ui>[^/?#:]*:.*|[^/?#\s]*)@'
# The same user information read up to the '@' in front of the host: the
# first '@' followed by a host name and a '/', '?', '#' or the end. For
# 'https://u:pw@host/a/file@2x.ova' this is 'u:pw', where the pattern above
# (to the last '@' of the value) reads 'u:pw@host/a/file'. Used to register
# the password itself; the pattern above stays the judge, on the safe side.
$script:UagUrlHostUserInfoRegex = '^(?i)[a-z][a-z0-9+.-]*://(?<ui>[^/?#:]*:.*?)@[^@/?#\s]+(?:[/?#]|$)'

function Test-UagUrlUserInfo {
    # $true for a locator with a user name, and maybe a password, before its
    # host: 'scheme://user:password@host/...', or 'scheme://user@host'.
    # Surrounding blanks and quotes are not counted. Such a value may hold a
    # secret: it is never printed and never written to a file of the run
    # (0.10.0; the pattern is $script:UagUrlUserInfoValueRegex since 0.10.1:
    # the text is judged as one value, so a blank or a quote in the password
    # does not end it).
    param([AllowNull()][AllowEmptyString()][string]$Text)
    return [bool]([regex]::IsMatch(([string]$Text).Trim().Trim('"').Trim("'").Trim(), $script:UagUrlUserInfoValueRegex, [System.Text.RegularExpressions.RegexOptions]::Singleline))
}

function Hide-UagUrlUserInfo {
    # A text with the user information of every locator in it hidden, for a
    # console line, a log or a state file: 'https://user:secret@host/x.ova'
    # reads 'https://***@host/x.ova'. A value taken from the administrator's
    # INI (a source URL) is never registered as a secret before it is read,
    # so every line and record naming such a value goes through here. A text
    # without such a locator comes back as it is. 0.10.1: a password holding
    # '/', '?', '#', '@' or a single quote is hidden whole
    # ($script:UagUrlUserInfoRegex). -Value says the text is ONE value (an
    # INI's source, a parameter), never a sentence: everything up to its last
    # '@' is hidden then, a blank or a double quote in the password included.
    # Without it a blank ends a locator, so a sentence naming a locator and,
    # later, a user name with an '@' keeps its words.
    param([AllowNull()][AllowEmptyString()][string]$Text, [switch]$Value)
    if ([string]::IsNullOrEmpty($Text)) { return [string]$Text }
    if ($Value) {
        $one = $Text.Trim()
        $q = ''
        if ($one.Length -ge 2 -and $one[0] -eq $one[$one.Length - 1] -and ($one[0] -eq [char]34 -or $one[0] -eq [char]39)) { $q = [string]$one[0]; $one = $one.Substring(1, $one.Length - 2) }
        $whole = [regex]::Match($one, $script:UagUrlUserInfoValueRegex, [System.Text.RegularExpressions.RegexOptions]::Singleline)
        if ($whole.Success) { return ($q + $whole.Groups[1].Value + '***@' + $one.Substring($whole.Length) + $q) }
    }
    return [regex]::Replace($Text, $script:UagUrlUserInfoRegex, '${1}***@')
}

function Register-UagUrlSecret {
    # The password a locator carries before its host ('scheme://user:
    # password@host') registered as a secret, as written and percent-decoded,
    # so Protect-Text masks it wherever the locator travels without this
    # script's doing (the transcript of the child, the log of OVF Tool).
    # Nothing for a locator without a password. 0.10.1: two readings are
    # registered, since an '@' may sit in the password or in the path: the
    # user information up to the '@' in front of the host (the password
    # itself in 'u:pw@host/a/file@2x.ova'), and up to the last '@' of the
    # value (the whole password in 'u:p@s/s@host/x.ova').
    param([AllowNull()][AllowEmptyString()][string]$Url)
    $u = ([string]$Url).Trim().Trim('"').Trim("'")
    foreach ($rx in @($script:UagUrlHostUserInfoRegex, $script:UagUrlUserInfoValueRegex)) {
        $m = [regex]::Match($u, $rx, [System.Text.RegularExpressions.RegexOptions]::Singleline)
        if (-not $m.Success) { continue }
        $ui = [string]$m.Groups['ui'].Value
        $colon = $ui.IndexOf(':')
        if ($colon -lt 0) { continue }
        $pw = $ui.Substring($colon + 1)
        Register-Secret $pw
        try { Register-Secret ([uri]::UnescapeDataString($pw)) } catch { $null = $_ }
    }
}

function Resolve-UagUserPath {
    # The full file system path of a path the administrator typed (0.10.1):
    # '~' is the home folder, on Windows a %NAME% is the environment
    # variable, a relative path is taken from the PowerShell location (the
    # folder 'Set-Location' moved to), never from the process folder .NET
    # reads relative paths against. Nothing is globbed: brackets stay
    # characters. A text the PowerShell path reader refuses (a name before a
    # colon which is no drive) is taken by .NET from the PowerShell location.
    param([Parameter(Mandatory)][string]$Path)
    $p = $Path.Trim()
    if ($IsWindows -and $p.Contains('%')) { $p = [Environment]::ExpandEnvironmentVariables($p) }
    if ($p -eq '~') { $p = $HOME }
    elseif ($p.StartsWith('~/') -or $p.StartsWith('~\')) { $p = Join-Path $HOME $p.Substring(2) }
    if ([IO.Path]::IsPathFullyQualified($p)) { return [IO.Path]::GetFullPath($p) }
    $here = $null
    try { $here = (Get-Location -PSProvider FileSystem).ProviderPath } catch { $here = [Environment]::CurrentDirectory }
    try {
        $provider = $null; $drive = $null
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p, [ref]$provider, [ref]$drive)
        if ($null -ne $provider -and $provider.Name -eq 'FileSystem') { return [IO.Path]::GetFullPath($full) }
    } catch { $null = $_ }
    return [IO.Path]::GetFullPath($p, $here)
}

function Resolve-LogPath {
    # A path switch accepts a file or a folder; a folder gets the default name.
    # 0.10.1: the path is made full first (Resolve-UagUserPath), so the folder
    # is created where the log is then written: a relative -AuditLog had its
    # folder created against the process folder and written against the
    # PowerShell location.
    param([string]$Value, [string]$DefaultName)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $v = Resolve-UagUserPath -Path $Value
    if ((Test-Path -LiteralPath $v -PathType Container) -or
        $Value.Trim().EndsWith([IO.Path]::DirectorySeparatorChar) -or $Value.Trim().EndsWith('/') -or
        $v.EndsWith([IO.Path]::DirectorySeparatorChar) -or $v.EndsWith('/')) {
        $v = Join-Path $v $DefaultName
    }
    $dir = Split-Path -Parent $v
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        try { $null = [IO.Directory]::CreateDirectory($dir) }
        catch {
            $why = $(if ($null -ne $_.Exception.InnerException) { [string]$_.Exception.InnerException.Message } else { [string]$_.Exception.Message })
            throw "$(if ($DefaultName -like '*audit*') { '-AuditLog' } else { '-ErrorLog' }): the folder $dir cannot be created ($($why.TrimEnd('.'))). Give a path this user may write. Nothing was done."
        }
    }
    return $v
}

function Write-AuditEntry {
    # Append-only; the header comment is written once; one entry per run on
    # every exit path. key=value, secrets masked, no ANSI.
    # 0.10.3: every exit path of the run calls this function, with or without
    # -AuditLog, so the first call also records how the run ended
    # ($script:UagRunOutcome) for the summary of the run folder
    # (Complete-UagRunRecords, section K). A run left with no outcome
    # recorded was stopped before its end (Ctrl+C: no catch block runs then).
    param([Parameter(Mandatory)][ValidateSet('SUCCESS', 'FAILED', 'PARTIAL', 'NOTHING')][string]$Outcome,
          [string]$Stage, [int]$Rows = -1, [string]$Detail, [string]$User)
    if ($null -eq $script:UagRunOutcome) { $script:UagRunOutcome = [pscustomobject]@{ Outcome = $Outcome; Stage = [string]$Stage; Detail = (Protect-Text ([string]$Detail)); At = (Get-Date) } }
    if (-not $script:AuditPath -or $script:AuditWritten) { return }
    $fields = [ordered]@{
        time    = (Get-Date).ToString('o')
        user    = [Environment]::UserName
        host    = [Environment]::MachineName
        script  = $script:ScriptName
        version = $script:Version
        outcome = $Outcome
    }
    if ($Stage)      { $fields['stage'] = $Stage }
    if ($User)       { $fields['credential'] = (Protect-Text ([string]$User)) }
    if ($Rows -ge 0) { $fields['rows'] = $Rows }
    $fields['durationSec'] = [math]::Round(((Get-Date).ToUniversalTime() - $script:RunStarted.ToUniversalTime()).TotalSeconds, 1)
    if ($Detail) { $fields['detail'] = (Protect-Text (($Detail -replace '\s+', ' ').Trim())) }
    $line = ($fields.GetEnumerator() | ForEach-Object {
        $v = [string]$_.Value
        if ($v -match '[\s"]') { '{0}="{1}"' -f $_.Key, ($v -replace '"', "'") } else { '{0}={1}' -f $_.Key, $v }
    }) -join ' '
    if (-not (Test-Path -LiteralPath $script:AuditPath)) {
        Add-Content -LiteralPath $script:AuditPath -Encoding utf8 `
            -Value ('# {0} audit log - append only - created {1}' -f $script:ScriptName, (Get-Date).ToString('o'))
    }
    Add-Content -LiteralPath $script:AuditPath -Value $line -Encoding utf8
    $script:AuditWritten = $true
}

function Write-ErrorEntry {
    # Styled, actionable line on the console; the detail goes to the error
    # log. 0.10.3: the error log is on by default, errors.log in the run
    # folder (Open-UagErrorLog); -ErrorLog names another file and wins.
    # Before the run folder exists the entries are held in memory
    # ($script:ErrorHeld, a list main creates for a run without -ErrorLog;
    # $null holds nothing) and written the moment it does. A dry run has no
    # run folder: its entries are dropped with the process, as before.
    param([Parameter(Mandatory)][string]$Message, [string]$Stage,
          [System.Management.Automation.ErrorRecord]$Record, [switch]$Quiet)
    $Message = ConvertTo-UiPlainText -Text (Protect-Text $Message)
    if (-not $Quiet) { Write-UiWarn $Message }
    if (-not $script:ErrorPath -and $null -eq $script:ErrorHeld) { return }
    $stamp = (Get-Date).ToString('o')
    $lines = @("$stamp [ERROR]$(if ($Stage) { " [$Stage]" }) $Message")
    if ($Record) {
        if ($Record.InvocationInfo) {
            $lines += "$stamp [ERROR]   at line $($Record.InvocationInfo.ScriptLineNumber): $(Protect-Text $Record.InvocationInfo.Line.Trim())"
        }
        if ($Record.ScriptStackTrace) {
            $lines += ($Record.ScriptStackTrace -split "`n" | ForEach-Object { "$stamp [TRACE]   $(Protect-Text $_)" })
        }
    }
    if (-not $script:ErrorPath) { foreach ($l in $lines) { $script:ErrorHeld.Add([string]$l) }; return }
    Add-UagErrorLogLines -Lines $lines
}

function Add-UagErrorLogLines {
    # Lines appended to the error log ($script:ErrorPath), the entries held
    # before the log had its file first, the header comment first of all
    # when the file is new. -Header writes the header of a new file even
    # with no line to add (the default log of a run folder: a file holding
    # its header alone says nothing failed). A write which fails: the error
    # of the caller as before for the log -ErrorLog names; for the default
    # log one warning, then no further attempt, since a record of the run
    # must never stop the run.
    param([AllowEmptyCollection()][string[]]$Lines = @(), [switch]$Header)
    if (-not $script:ErrorPath) { return }
    $held = @()
    # An entry held from before the log had its file passes the mask again, as
    # the held lines of the console log do (a secret registered after the entry was raised).
    if ($null -ne $script:ErrorHeld -and $script:ErrorHeld.Count -gt 0) { $held = @($script:ErrorHeld | ForEach-Object { [string](Protect-Text ([string]$_)) }); $script:ErrorHeld.Clear() }
    $all = @($held) + @($Lines)
    if ($all.Count -eq 0 -and -not $Header) { return }
    try {
        if (-not (Test-Path -LiteralPath $script:ErrorPath)) {
            Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -ErrorAction Stop `
                -Value ('# {0} error log - append only - created {1}' -f $script:ScriptName, (Get-Date).ToString('o'))
        }
        if ($all.Count -gt 0) { Add-Content -LiteralPath $script:ErrorPath -Value $all -Encoding utf8 -ErrorAction Stop }
    } catch {
        if (-not $script:ErrorPathDefault) { throw }
        $lost = [string]$script:ErrorPath
        $script:ErrorPath = $null; $script:ErrorHeld = $null
        Write-UiNote "  [warn] the error log $lost cannot be written ($(Protect-Text $_.Exception.Message)); the run goes on without it"
    }
}

function Open-UagErrorLog {
    # The error log of a run from the moment its run folder exists (0.10.3):
    # errors.log in the run folder unless -ErrorLog named a file (given now,
    # or taken back from the manifest of the run being resumed). The entries
    # held so far are written; the default log gets its header at once.
    param([Parameter(Mandatory)][string]$RunDir)
    if (-not $script:ErrorPath) {
        $script:ErrorPath = Join-Path $RunDir 'errors.log'
        $script:ErrorPathDefault = $true
    }
    Add-UagErrorLogLines -Header:([bool]$script:ErrorPathDefault)
}

function Write-RowWarning {
    # A validation warning for one row: console (yellow) and the error log.
    # -Indent: the blanks before the console line (the lines of a row in the
    # apply phase stand four columns in); the log line has none.
    param([string]$Message, [string]$Indent = '  ')
    Write-UiNote ($Indent + '[warn] ' + (Protect-Text $Message))
    Write-ErrorEntry -Message ('[warn] ' + $Message) -Stage 'validation' -Quiet
}

function Add-RowWarning {
    # A validation warning of one row, held back for the grouped print of
    # Write-RowWarningGroups, so a warning equal for several rows is said
    # once. The error log gets its line now, as Write-RowWarning writes it:
    # '[warn] ' and -Prefix (the label of the row, 'row 4 [UAG7]: ') before
    # the text. -Row: the name the group heading shows ('' for a warning of
    # no row). -Note: a note, not a warning; it goes to no log, as before.
    param([AllowEmptyString()][string]$Row = '', [Parameter(Mandatory)][string]$Message, [AllowEmptyString()][string]$Prefix = '', [switch]$Note)
    if ($null -eq $script:UiRowWarnings) { $script:UiRowWarnings = [System.Collections.Generic.List[object]]::new() }
    $script:UiRowWarnings.Add([pscustomobject]@{ Row = $Row; Message = (Protect-Text $Message); Kind = $(if ($Note) { 'note' } else { 'warn' }) })
    if (-not $Note) { Write-ErrorEntry -Message ('[warn] ' + $Prefix + $Message) -Stage 'validation' -Quiet }
}

function Write-RowWarningGroups {
    # The warnings held back by Add-RowWarning, grouped and printed
    # (Get-UiWarningGroups), then forgotten. -AllRows: the names of every row
    # of the run. Nothing is printed when nothing was held back. Returns the
    # count of warnings printed.
    param([AllowEmptyCollection()][string[]]$AllRows = @())
    if ($null -eq $script:UiRowWarnings -or $script:UiRowWarnings.Count -eq 0) { return 0 }
    $items = @($script:UiRowWarnings)
    $script:UiRowWarnings = [System.Collections.Generic.List[object]]::new()
    Write-UiWarningGroups -Groups @(Get-UiWarningGroups -Items $items -AllRows $AllRows)
    return $items.Count
}

# ---- 4. The console log: what the operator saw, kept in the run folder -------
# 0.10.3 (before, the console text of a run was kept nowhere). Every line the
# script shows on the console lands in console.log in the run folder, without
# its colors and through the mask (Protect-Text once more on the way to the
# file).
#
# The mechanism. Every writer of this script (Write-Ui*, the tables, the
# relay of a child in this console) and every line of the lifted region
# reaches the console through Write-Host; two lifted lines use Write-Warning
# and two lifted prompts Read-Host. Three functions of this script therefore
# stand in front of the cmdlets of the same names. PowerShell finds a
# function before a cmdlet, in the authored parts and in the lifted region
# alike, so no caller changes: each function calls its cmdlet with the very
# arguments it was given, then hands the text to the log. The parallel
# workers of the fleet loop (section L) define only the functions named to
# them, never these three, and print nothing themselves: their lines come
# back to this process and are printed, and logged, here.
#
# $script:UiLog is $null while the log is off (-Help, -NoConsoleLog, the unit
# tests). Else a table: Path ('' while the run has no run folder: the lines
# are held in Buffer, and a run which never gets a run folder, a dry run
# above all, writes none), Pending (the text of a line not yet ended, as
# Write-Host -NoNewline leaves it), PendingRelay (the open line belongs to
# the relay of a child) and Lines (the lines taken so far).
# $script:UiLogHold above 0: what is written is not logged. It has two
# users: a block whose output is captured and printed later by its caller
# (the lifted backup functions, Save-UagApplianceBackup), and a prompt,
# whose line its reader writes once the answer is in (Read-UiInput).
# $script:UiLogRelay is $true while the relay of a child writes (section G).
$script:UiLog = $null
$script:UiLogHold = 0
$script:UiLogRelay = $false

function ConvertTo-UiLogLine {
    # One line of the console as it stood when it ended, for the log: the
    # escape sequences of the colors are left out, a carriage return puts
    # the writing position back at the start (a progress line of OVF Tool
    # written over itself is logged once, in its last state), a backspace
    # moves it one to the left, ESC[K erases from the position to the end of
    # the line, every other control character but the tab is left out, and
    # the blanks at the end are dropped. Pure.
    param([AllowEmptyString()][string]$Text = '')
    if ($Text.IndexOfAny([char[]]@([char]27, [char]13, [char]8)) -lt 0) { return $Text.TrimEnd() }
    $out = [System.Collections.Generic.List[char]]::new()
    $pos = 0; $i = 0; $n = $Text.Length
    while ($i -lt $n) {
        $c = $Text[$i]
        if ($c -eq [char]27) {
            if ($i + 1 -lt $n -and $Text[$i + 1] -eq [char]'[') {
                # A control sequence: parameter and intermediate bytes, then one final byte from @ to ~.
                $j = $i + 2
                while ($j -lt $n -and ([int]$Text[$j] -lt 0x40 -or [int]$Text[$j] -gt 0x7E)) { $j++ }
                if ($j -lt $n -and $Text[$j] -eq [char]'K') {
                    $arg = $Text.Substring($i + 2, $j - $i - 2)
                    if ($arg -eq '' -or $arg -eq '0') { if ($pos -lt $out.Count) { $out.RemoveRange($pos, $out.Count - $pos) } }
                    elseif ($arg -eq '2') { $out.Clear() }
                }
                $i = $j + 1
                continue
            }
            if ($i + 1 -lt $n -and $Text[$i + 1] -eq [char]']') {
                # An operating system command (a window title): up to BEL or ESC \.
                $j = $i + 2
                while ($j -lt $n -and $Text[$j] -ne [char]7 -and $Text[$j] -ne [char]27) { $j++ }
                $i = if ($j -lt $n -and $Text[$j] -eq [char]27) { $j + 2 } else { $j + 1 }
                continue
            }
            $i += 2
            continue
        }
        if ($c -eq [char]13) { $pos = 0; $i++; continue }
        if ($c -eq [char]8) { if ($pos -gt 0) { $pos-- }; $i++; continue }
        if ([int]$c -lt 32 -and $c -ne [char]9) { $i++; continue }
        while ($out.Count -lt $pos) { $out.Add([char]' ') }
        if ($pos -lt $out.Count) { $out[$pos] = $c } else { $out.Add($c) }
        $pos++; $i++
    }
    return ([string]::new($out.ToArray())).TrimEnd()
}

function ConvertTo-UiHostText {
    # The text Write-Host shows for its -Object: a string as it is, the
    # items of a list joined by the separator (a blank unless given),
    # anything else as its text; nothing for $null.
    param($Object, [string]$Separator = ' ')
    if ($null -eq $Object) { return '' }
    if ($Object -is [string]) { return $Object }
    if ($Object -is [System.Collections.IEnumerable]) { return (@(foreach ($o in $Object) { ConvertTo-UiHostText -Object $o -Separator $Separator }) -join $Separator) }
    return [string]$Object
}

function ConvertTo-UiLoggedAnswer {
    # A typed answer as the console log keeps it. The answer of a plain
    # question holds no secret by design (a path, a name, yes or no, a
    # number, the confirmation phrase), yet a person can type one where it
    # does not belong, so three things are done on the way to the file: a
    # locator with a user name or a password before its host reads
    # scheme://***@host (Hide-UagUrlUserInfo, as every line naming one); an
    # answer with a colon before an @ and no scheme (user:password@host at
    # the vCenter question, which the script refuses without repeating it)
    # is not logged at all; and the mask of the registered secrets is
    # applied. The colon behind a Windows drive letter does not count.
    #
    # A password may hold a blank. An answer which is
    # ONE locator, with no blank at all, has its user information hidden as a
    # value (everything up to its last @). Any other answer with a colon and,
    # anywhere behind it, an @ is not logged, a blank between the two or not:
    # 'administrator:two words@vcenter' and a sentence naming a locator with
    # such a password were written in clear before.
    param([AllowEmptyString()][string]$Answer = '')
    if ([string]::IsNullOrEmpty($Answer)) { return '' }
    if ($Answer -match '^\s*["'']?[A-Za-z][A-Za-z0-9+.-]*://\S*\s*$' -and (Test-UagUrlUserInfo -Text $Answer)) { return (Protect-Text (Hide-UagUrlUserInfo -Text $Answer -Value)) }
    $rest = ($Answer -replace '^\s*["'']?[A-Za-z]:(?=[\\/])', '') -replace '(?i)\b[a-z][a-z0-9+.-]*://', ''
    if ($rest -match ':[^@]*@') { return '(not logged: the answer has a colon before an @, as a password inside an address has)' }
    return (Protect-Text (Hide-UagUrlUserInfo -Text $Answer))
}

function Initialize-UiConsoleLog {
    # Turns the console log on. Its lines are held in memory until the run
    # has a run folder (Open-UiConsoleLogFile): nothing is written under the
    # output folder before, so a dry run writes no console log.
    $script:UiLog = @{ Path = ''; Buffer = [System.Collections.Generic.List[string]]::new(); Pending = ''; PendingRelay = $false; Lines = 0; Defer = $null }
    $script:UiLogHold = 0
}

function Open-UiConsoleLogFile {
    # The console log gets its file: a header line with the date and time
    # (a resumed run appends under a header of its own), then every line
    # held so far, in the order it was shown and through the mask once more
    # (a secret registered after a line was shown is masked in it too);
    # from here on each line is appended the moment it ends, so the file
    # holds everything up to the last ended line when the process is killed.
    # Nothing when the log is off or has its file already. A write which
    # fails turns the log off with one warning (Close-UiConsoleLog).
    param([Parameter(Mandatory)][string]$Path, [switch]$Resumed)
    $log = $script:UiLog
    if ($null -eq $log -or [string]$log.Path) { return }
    try {
        $full = ConvertTo-UagIoPath $Path
        $nl = [Environment]::NewLine
        $appends = [bool]($Resumed -or (Test-Path -LiteralPath $full -PathType Leaf))
        $sb = [System.Text.StringBuilder]::new()
        if ($appends -and (Test-Path -LiteralPath $full -PathType Leaf)) { $null = $sb.Append($nl) }
        $null = $sb.Append("# ==== $($script:ScriptName) $($script:Version): console log of $(if ($appends) { 'a resume of the run' } else { 'a new run' }), $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')), computer $([Environment]::MachineName), process $PID ====").Append($nl)
        foreach ($l in @($log.Buffer)) { $null = $sb.Append((Protect-Text ([string]$l))).Append($nl) }
        [IO.File]::AppendAllText($full, $sb.ToString(), [Text.UTF8Encoding]::new($false))
        $log.Buffer.Clear()
        $log.Path = $full
    } catch { Close-UiConsoleLog -Problem ([string]$_.Exception.Message) -Path $Path }
}

function Close-UiConsoleLog {
    # Ends the console log. A line still open is written as it stands; lines
    # still held in memory (the run never had a run folder) are dropped.
    # -Problem: the log could not be written; it is turned off first, then
    # one warning says so, and nothing is tried again: a record of the run
    # never stops the run.
    param([string]$Problem = '', [string]$Path = '')
    $log = $script:UiLog
    if ($null -eq $log) { return }
    if ($Problem) {
        $script:UiLog = $null
        $where = if ($Path) { $Path } else { [string]$log.Path }
        try { Write-UiNote "  [warn] the console log$(if ($where) { " $where" }) cannot be written ($(Protect-Text $Problem)); the run goes on without it" } catch { $null = $_ }
        return
    }
    try { if ([string]$log.Pending -and [string]$log.Path) { $script:UiLogHold = 0; Add-UiConsoleLogText -Text '' -NoNewline $false } } catch { $null = $_ }
    $script:UiLog = $null
}

function Write-UiConsoleLogLine {
    # One ended line into the log: as the console showed it at its end
    # (ConvertTo-UiLogLine), through the mask, appended to the file or held
    # in memory while the run has no run folder. -Relay: the line came from
    # a child in this console; a run of asterisks at its end behind a colon
    # is the echo of a password typed at a prompt of the child, one per
    # character, and is logged as the word (hidden).
    param([AllowEmptyString()][string]$Line = '', [bool]$Relay)
    $log = $script:UiLog
    if ($null -eq $log) { return }
    $t = ConvertTo-UiLogLine -Text $Line
    if ($Relay) { $t = [regex]::Replace($t, '(?<=:\s?)\*+$', '(hidden)') }
    $t = [string](Protect-Text $t)
    # The lines of a credential prompt wait for its password (Enter-UiConsoleLogDefer).
    if ($null -ne $log['Defer']) { $log['Defer'].Add($t); return }
    Add-UiConsoleLogEntry -Text $t
}

function Add-UiConsoleLogEntry {
    # One finished, masked line appended to the file of the log, or held in
    # memory while the run has no run folder.
    param([AllowEmptyString()][string]$Text = '')
    $log = $script:UiLog
    if ($null -eq $log) { return }
    if ([string]$log.Path) {
        # The file is opened for each line and closed again. A reader holding it for a moment (a
        # virus scanner, a viewer) is waited for twice; a third failure is the caller's (the log ends).
        for ($try = 1; ; $try++) {
            try { [IO.File]::AppendAllText([string]$log.Path, $Text + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)); break }
            catch [System.IO.IOException] { if ($try -ge 3) { throw }; [System.Threading.Thread]::Sleep(100) }
        }
    } else { $log.Buffer.Add($Text) }
    $log.Lines = [int]$log.Lines + 1
}

function Enter-UiConsoleLogDefer {
    # The lines of a credential prompt are kept back
    # until its password is registered as a secret. A person who types the
    # password at the question for the user name sees it on the screen; the
    # log must not keep it. Lines written to the file are never masked
    # again, so the two questions wait in memory and pass the mask once
    # more when the prompt is over (Exit-UiConsoleLogDefer). Nothing while
    # the log is off or lines are kept back already.
    $log = $script:UiLog
    if ($null -ne $log -and $null -eq $log['Defer']) { $log['Defer'] = [System.Collections.Generic.List[string]]::new() }
}

function Exit-UiConsoleLogDefer {
    # The lines kept back by Enter-UiConsoleLogDefer, through the mask once
    # more and into the log, in their order. Never throws: a failure turns
    # the log off with one warning.
    #
    # -Drop: the prompt was given up before its password arrived (an empty
    # entry, a closed input, Ctrl+C). No password is registered then, so
    # nothing can mask what was typed at the question for the user name: the
    # lines are not written at all, and -Note says so in one line.
    param([switch]$Drop, [string]$Note = '')
    $log = $script:UiLog
    if ($null -eq $log) { return }
    $held = $log['Defer']
    if ($null -eq $held) { return }
    $log['Defer'] = $null
    try {
        if ($Drop) { if ($Note) { Add-UiConsoleLogEntry -Text ([string](Protect-Text $Note)) } }
        else { foreach ($l in @($held)) { Add-UiConsoleLogEntry -Text ([string](Protect-Text ([string]$l))) } }
    }
    catch { Close-UiConsoleLog -Problem ([string]$_.Exception.Message) }
}

function Test-UiConsoleLogOn {
    # $true when a line shown now belongs in the console log: the log is on
    # and not held. The three functions in front of the cmdlets ask here.
    # $script: is the scope of the script file running: when one of the
    # three is reached from another script (a tool started by a test which
    # loaded the functions of this one), the variables of the log are not
    # there, and the answer is no instead of an error.
    try { return [bool]($null -ne $script:UiLog -and [int]$script:UiLogHold -le 0) } catch { return $false }
}

function Add-UiConsoleLogText {
    # Text shown on the console, handed to the log: added to the open line,
    # and every line the text ends is written (Write-UiConsoleLogLine).
    # -NoNewline: the text ends no line (Write-Host -NoNewline); the line
    # stays open for the text which follows. Nothing while the log is off or
    # held. Never throws: a failure turns the log off with one warning.
    param([AllowEmptyString()][string]$Text = '', [bool]$NoNewline)
    $log = $script:UiLog
    if ($null -eq $log -or [int]$script:UiLogHold -gt 0) { return }
    try {
        if ($script:UiLogRelay) { $log.PendingRelay = $true }
        $buf = [string]$log.Pending + $Text
        if (-not $NoNewline) { $buf += "`n" }
        $start = 0
        while ($true) {
            $i = $buf.IndexOf([char]10, $start)
            if ($i -lt 0) { break }
            Write-UiConsoleLogLine -Line $buf.Substring($start, $i - $start) -Relay ([bool]$log.PendingRelay)
            $log.PendingRelay = [bool]$script:UiLogRelay
            $start = $i + 1
        }
        $rest = $buf.Substring($start)
        # A line written over itself many times (a progress line) is kept as it stands now, not as its whole history.
        if ($rest.Length -gt 2048 -and $rest.IndexOf([char]13) -ge 0) { $rest = ConvertTo-UiLogLine -Text $rest }
        $log.Pending = $rest
        if (-not $rest) { $log.PendingRelay = $false }
    } catch { Close-UiConsoleLog -Problem ([string]$_.Exception.Message) }
}

function Write-UiConsoleLogPrompt {
    # A prompt with its answer as one line of the log: the question's text
    # (with the text of a line left open before it), a colon, then the typed
    # answer (ConvertTo-UiLoggedAnswer), or the word (hidden) for a password
    # and for every other secret entry, or a note when the input ended
    # before an answer came. Never the asterisks of a password.
    param([AllowEmptyString()][string]$Text = '', $Answer, [switch]$Secret, [switch]$Ended, [string[]]$LogOnly)
    if (-not (Test-UiConsoleLogOn)) { return }
    $shown = if ($Ended) { '(no answer: the input ended)' } elseif ($Secret) { '(hidden)' }
             elseif ($null -ne $LogOnly -and $LogOnly.Count -gt 0 -and ([string]$Answer).Trim() -cnotin $LogOnly -and ([string]$Answer).Trim().ToLowerInvariant() -cnotin $LogOnly) { '(not logged: not an answer to this question)' }
             else { ConvertTo-UiLoggedAnswer -Answer ([string]$Answer) }
    Add-UiConsoleLogText -Text $(if ($Text) { "${Text}: $shown" } else { $shown }) -NoNewline $false
}

function Write-Host {
    # Write-Host of this script (the console log, above): the cmdlet with
    # the arguments given, then the text to the log. Same parameters as the
    # cmdlet, so every caller, authored or lifted, is served unchanged.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'the console log: the one place every console line of the authored parts and of the lifted region passes; the cmdlet itself is called with the same arguments')]
    param([Parameter(Position = 0, ValueFromPipeline, ValueFromRemainingArguments)][Alias('Msg', 'Message')][object]$Object,
          [switch]$NoNewline, [object]$Separator, [ConsoleColor]$ForegroundColor, [ConsoleColor]$BackgroundColor)
    process {
        Microsoft.PowerShell.Utility\Write-Host @PSBoundParameters
        if (Test-UiConsoleLogOn) {
            $sep = if ($PSBoundParameters.ContainsKey('Separator')) { [string]$Separator } else { ' ' }
            Add-UiConsoleLogText -Text (ConvertTo-UiHostText -Object $Object -Separator $sep) -NoNewline ([bool]$NoNewline)
        }
    }
}

function Write-Warning {
    # Write-Warning of this script (the console log, above): the cmdlet,
    # then the line as the console shows it, when it shows it at all.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'the console log: the warnings of the lifted region reach the console through this cmdlet; it is called with the same arguments')]
    param([Parameter(Mandatory, Position = 0, ValueFromPipeline)][Alias('Msg')][AllowEmptyString()][string]$Message)
    process {
        Microsoft.PowerShell.Utility\Write-Warning @PSBoundParameters
        if ((Test-UiConsoleLogOn) -and "$WarningPreference" -notin @('SilentlyContinue', 'Ignore')) {
            Add-UiConsoleLogText -Text ('WARNING: ' + $Message) -NoNewline $false
        }
    }
}

function Read-Host {
    # Read-Host of this script (the console log, above): the cmdlet with the
    # arguments given, then the prompt with its answer as one line of the
    # log; a secure or masked entry as the word (hidden). Read-UiInput holds
    # the log around its own call and writes its line itself.
    [CmdletBinding(DefaultParameterSetName = 'AsString')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'the console log: the prompts of the lifted region ask through this cmdlet; it is called with the same arguments')]
    param([Parameter(Position = 0, ValueFromRemainingArguments)][AllowNull()][object]$Prompt,
          [Parameter(ParameterSetName = 'AsSecureString')][switch]$AsSecureString,
          [Parameter(ParameterSetName = 'AsString')][switch]$MaskInput)
    $answer = Microsoft.PowerShell.Utility\Read-Host @PSBoundParameters
    if (Test-UiConsoleLogOn) {
        Write-UiConsoleLogPrompt -Text (ConvertTo-UiHostText -Object $Prompt) -Answer $answer -Secret:($AsSecureString -or $MaskInput) -Ended:($null -eq $answer)
    }
    return $answer
}
