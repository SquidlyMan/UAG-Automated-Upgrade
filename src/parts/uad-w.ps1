
# =============================================================================
#  SECTION W - Guided input: the questions
# =============================================================================
# The primitives of the guided run: a yes or no question, a numbered list, a
# path question with a Browse window, and the echo of a run as one command
# line. Every question is printed by Read-UiInput (section A), so it looks
# like every other prompt of the script, and none of them reads a password.
# The callers decide when a question may be asked (Test-UiInteractive, the
# -NoGuide switch); the primitives only ask. A primitive called with no one
# at the keyboard stops instead of asking for ever: Read-UiInput reports the
# end of the input ($script:UiInputEnded), and one question is asked at most
# $script:UiAskLimit times in a row.
# ---- W1. The questions ------------------------------------------------------
$script:UiAskLimit = 20

function Get-UiAskStop {
    # Why a question must stop asking, or '' to ask once more: the input ended
    # (Read-Host handed back nothing at all, the sign of a closed or redirected
    # input), or the same question went without a usable answer
    # $script:UiAskLimit times in a row.
    param([Parameter(Mandatory)][int]$Asked)
    if ($script:UiInputEnded) { return 'the input ended before an answer arrived (no console to ask at)' }
    if ($Asked -ge $script:UiAskLimit) { return "no usable answer after $Asked attempts" }
    return ''
}

function Read-UiYesNo {
    # A yes or no question. Returns $true or $false.
    # Default form: the hint reads (Y/n) or (y/N), the capital letter being the
    # answer Enter takes (-Default; $false when not given); y, yes, n and no
    # are read in any letter case; anything else is asked again. When no
    # usable answer arrives (the input ended, or $script:UiAskLimit attempts)
    # the function throws: a default is never taken for a person who did not
    # press Enter.
    # -Explicit: for a question which must be typed in full, the hint reads
    # (yes/no) and only the whole word counts; Enter is asked again. $true is
    # returned for the typed word yes alone: when no usable answer arrives the
    # answer is no ($false) and a note says so, since nothing was confirmed.
    # A hint the caller already wrote at the end of -Prompt is not repeated.
    param([Parameter(Mandatory)][string]$Prompt, [bool]$Default = $false, [switch]$Explicit)
    $question = ($Prompt -replace '\s*\((?:y/n|yes/no)\)\s*:?\s*$', '').TrimEnd()
    $hint = if ($Explicit) { '(yes/no)' } elseif ($Default) { '(Y/n)' } else { '(y/N)' }
    for ($asked = 1; ; $asked++) {
        # Only the answers of a yes or no question reach the console log (0.10.4, Read-UiInput).
        $a = (Read-UiInput -Prompt "$question $hint" -LogOnly @('', 'y', 'yes', 'n', 'no')).Trim()
        if ($Explicit) {
            if ($a -ieq 'yes') { return $true }
            if ($a -ieq 'no') { return $false }
        } else {
            if (-not $a -and -not $script:UiInputEnded) { return $Default }
            if ($a -match '^(?:y|yes)$') { return $true }
            if ($a -match '^(?:n|no)$') { return $false }
        }
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) {
            if ($script:UiInputEnded) { Write-Host '' }
            if ($Explicit) { Write-UiNote "[note] No answer to this question ($stop); it is taken as no."; return $false }
            throw "No answer to '$question': $stop."
        }
        if ($Explicit) { Write-UiNote 'Type the whole word: yes or no.' }
        else { Write-UiNote 'Type y or n; Enter alone takes the answer shown as a capital letter.' }
    }
}

function Get-UiChoiceLabel {
    # The text of one list entry. With -Describe: the scriptblock's answer, the
    # item handed over both as its first argument and as $_. Without: the item
    # itself when it is text or a number, else its 'name' (the vCenter lists
    # are objects with a name), else the item as text.
    param([AllowNull()][object]$Item, [scriptblock]$Describe)
    if ($Describe) {
        $vars = [System.Collections.Generic.List[psvariable]]::new()
        $vars.Add([psvariable]::new('_', $Item))
        return (@($Describe.InvokeWithContext($null, $vars, @(, $Item))) -join ' ')
    }
    if ($null -eq $Item) { return '' }
    if ($Item -is [string] -or $Item -is [ValueType]) { return [string]$Item }
    if ($Item -is [System.Collections.IDictionary]) {
        if ($Item.Contains('name')) { return [string]$Item['name'] }
        return [string]$Item
    }
    $p = $Item.PSObject.Properties['name']
    if ($p) { return [string]$p.Value }
    return [string]$Item
}

function Read-UiChoice {
    # A numbered list and one question. Returns the chosen item of -Items
    # itself (not its text), the string 'SKIP' for the entry 0 of -AllowSkip,
    # or $null (after one note) when -Items is empty.
    # -Describe gives the text of an entry (see Get-UiChoiceLabel; a text of
    # several lines keeps its lines). -Default is the index in -Items of the
    # entry Enter takes (0 for the first; -1, or an index outside the list,
    # for none); its number is shown in brackets at the end of the question.
    # A list of one item is still shown and Enter confirms it. The answer is
    # the number of an entry; the plain text of exactly one entry (its name,
    # in any letter case) is taken too. Anything else is asked again; when no
    # usable answer arrives (the input ended, or $script:UiAskLimit attempts)
    # the function throws.
    param([Parameter(Mandatory)][string]$Title,
          [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][object[]]$Items,
          [scriptblock]$Describe, [int]$Default = -1, [switch]$AllowSkip, [string]$SkipLabel = 'skip (leave unset)')
    $list = @()
    if ($null -ne $Items) { $list = @($Items) }
    if ($list.Count -eq 0) { Write-UiNote "[note] Nothing to choose from for: $Title"; return $null }
    $def = 0
    if ($Default -ge 0 -and $Default -lt $list.Count) { $def = $Default + 1 } elseif ($list.Count -eq 1) { $def = 1 }
    Complete-UiRunSection
    Write-UiBlank
    foreach ($l in (Get-WrappedLines -Text $Title -Width ($script:UiWidth - 2))) { Write-UiLine -Text ('  ' + $script:ui.Prompt + $l + $script:ui.Reset) }
    $entries = [System.Collections.Generic.List[object[]]]::new()
    for ($i = 0; $i -lt $list.Count; $i++) { $entries.Add(@(($i + 1), (Get-UiChoiceLabel -Item $list[$i] -Describe $Describe))) }
    if ($AllowSkip) { $entries.Add(@(0, $SkipLabel)) }
    $numWidth = ([string]$list.Count).Length
    foreach ($e in $entries) {
        $lead = '    ' + ([string]$e[0]).PadLeft($numWidth) + ') '
        $room = [math]::Max(20, $script:UiWidth - $lead.Length)
        foreach ($piece in (([string]$e[1]) -split '\r?\n')) {
            # A text within the width is printed as it is (columns stay
            # aligned); a longer one is wrapped under its own first line.
            $rows = @(if ($piece.Length -le $room) { $piece } else { Get-WrappedLines -Text $piece -Width $room })
            foreach ($r in $rows) { Write-Host ($script:ui.Text + $lead + $r + $script:ui.Reset); $lead = ' ' * $lead.Length }
        }
    }
    $low = if ($AllowSkip) { 0 } else { 1 }
    $ask = if ($list.Count -eq 1 -and -not $AllowSkip) { 'One choice only; press Enter to take it' }
           else { "Enter a number ($low-$($list.Count))" + $(if ($def) { " [$def]" } else { '' }) }
    for ($asked = 1; ; $asked++) {
        $a = (Read-UiInput -Prompt $ask).Trim()
        if (-not $a) {
            if ($def -and -not $script:UiInputEnded) { return , $list[$def - 1] }
        } else {
            if ($a -match '^\d{1,9}$') {
                $n = [int]$a
                if ($AllowSkip -and $n -eq 0) { return 'SKIP' }
                if ($n -ge 1 -and $n -le $list.Count) { return , $list[$n - 1] }
            }
            $named = @(for ($i = 0; $i -lt $list.Count; $i++) { if ((Get-UiChoiceLabel -Item $list[$i]) -ieq $a) { $i } })
            if ($named.Count -eq 1) { return , $list[$named[0]] }
        }
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) { if ($script:UiInputEnded) { Write-Host '' }; throw "No choice made for '$Title': $stop." }
        Write-UiNote ("Type a number from $low to $($list.Count)" + $(if ($def) { ", or press Enter for $def." } else { '.' }))
    }
}

function Get-UiFullPath {
    # The full file system path of a typed path, existing or not: '~', a
    # relative path and a PowerShell drive are resolved from the current
    # location, '..' is folded, a trailing separator is removed. Nothing is
    # globbed (brackets are literal characters). Throws, with a plain reason,
    # when the text names no file system path. On Windows a variable of the
    # cmd form (%USERPROFILE%\Downloads) is expanded first (0.10.1: a path pasted from Explorer or a batch file carries one).
    param([Parameter(Mandatory)][string]$Text)
    if ($IsWindows -and $Text.Contains('%')) { $Text = [Environment]::ExpandEnvironmentVariables($Text) }
    $provider = $null; $drive = $null; $p = ''
    try { $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Text, [ref]$provider, [ref]$drive) }
    catch { $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }; throw $ex.Message }
    if ($null -eq $provider -or $provider.Name -ne 'FileSystem') { throw "it names $(if ($drive) { "the drive '$($drive.Name)'" } else { 'a location' }) outside the file system" }
    return [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($p))
}

function Resolve-UiPathAnswer {
    # One typed (or browsed) answer of a path question, judged. Returns an
    # object: Ok (bool), Path (the full path, or the URL as typed; '' when not
    # Ok) and Problem (one plain sentence when not Ok). Nothing is created and
    # nothing is read: only the existence and the kind are looked at.
    #   -Kind       File, Folder or Any: an existing path of the other kind is
    #               refused.
    #   -MustExist  a path not found is refused.
    #   -CreateOk   a folder not found is accepted (the caller creates it), as
    #               long as nothing above it is a file; it wins over
    #               -MustExist for a folder. Not for -Kind File.
    #   -AllowUrl   an http:// or https:// URL is accepted and returned as
    #               typed (an OVA may be a URL); never checked on the network.
    #               One with a user name or a password before its host is
    #               refused (the answer is written to files of the run).
    # With neither -MustExist nor -CreateOk a path not found is accepted as it
    # is: the caller judges it.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,
          [ValidateSet('File', 'Folder', 'Any')][string]$Kind = 'File', [switch]$MustExist, [switch]$AllowUrl, [switch]$CreateOk)
    $answer = { param([bool]$ok, [string]$path, [string]$problem) [pscustomobject]@{ Ok = $ok; Path = $path; Problem = $problem } }
    $what = switch ($Kind) { 'File' { 'a file' } 'Folder' { 'a folder' } default { 'a file or a folder' } }
    if ([string]::IsNullOrWhiteSpace($Text)) { return (& $answer $false '' 'A path is needed here.') }
    if ($Text -match '^[A-Za-z][A-Za-z0-9+.-]+://') {
        if (-not $AllowUrl) { return (& $answer $false '' "A URL is not accepted here; type the path of $what.") }
        # A URL with a user name or a password before its host is refused, and
        # not repeated in the reason: the answer is written to the plan, the
        # manifest and the prepared INI, and no secret may rest there.
        if (Test-UagUrlUserInfo -Text $Text) { return (& $answer $false '' 'A URL with a user name or a password before its host is not accepted here: the value is written to the files of the run. Type a URL without one, or the path of a file.') }
        if ($Text -match '^https?://[^\s/?#]+\S*$') { return (& $answer $true $Text '') }
        return (& $answer $false '' "Not a usable URL: $Text (http:// or https:// followed by a host name is accepted).")
    }
    # The text as typed first. A path dragged into a macOS or Linux terminal
    # arrives with its spaces escaped by a backslash: there, when the text as
    # typed names nothing, it is read with the escapes taken out.
    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add($Text)
    if (-not $IsWindows -and $Text.Contains('\')) { $candidates.Add(($Text -replace '\\(.)', '$1')) }
    $full = ''; $why = ''
    foreach ($c in $candidates) {
        $p = ''
        try { $p = Get-UiFullPath -Text $c } catch { if (-not $why) { $why = $_.Exception.Message }; continue }
        $full = $p
        if ([IO.File]::Exists($p) -or [IO.Directory]::Exists($p)) { break }
    }
    if (-not $full) { return (& $answer $false '' "Not a usable path: $Text ($($why.TrimEnd('.'))).") }
    if ([IO.File]::Exists($full)) {
        if ($Kind -eq 'Folder') { return (& $answer $false '' "'$full' is a file; a folder is asked for here.") }
        return (& $answer $true $full '')
    }
    if ([IO.Directory]::Exists($full)) {
        if ($Kind -eq 'File') { return (& $answer $false '' "'$full' is a folder; a file is asked for here.") }
        return (& $answer $true $full '')
    }
    if ($CreateOk -and $Kind -ne 'File') {
        for ($up = [IO.Path]::GetDirectoryName($full); $up -and -not [IO.Directory]::Exists($up); $up = [IO.Path]::GetDirectoryName($up)) {
            if ([IO.File]::Exists($up)) { return (& $answer $false '' "'$up' is a file; no folder can be created below it.") }
        }
        return (& $answer $true $full '')
    }
    if ($MustExist) { return (& $answer $false '' "Not found: $full") }
    return (& $answer $true $full '')
}

function Read-UiPath {
    # A path question. Returns the full provider path as a string (the URL as
    # typed with -AllowUrl; '' with -AllowEmpty when Enter is pressed and there
    # is no default).
    # The answer is a typed path (surrounding quotes are removed; '~' and a
    # relative path are resolved from the current location), Enter for the
    # -Default shown in brackets, or '?' for the Browse window of
    # Show-UiBrowseDialog (-Filter is its file filter, in the Windows Forms
    # form 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv'; a typed path is not held to
    # it). Every answer, the default and a browsed path included, is judged by
    # Resolve-UiPathAnswer (-Kind, -MustExist, -AllowUrl, -CreateOk as
    # described there); an answer refused is explained in one line and the
    # question is asked again. When no usable answer arrives (the input ended,
    # or $script:UiAskLimit attempts) the function throws.
    param([Parameter(Mandatory)][string]$Prompt,
          [ValidateSet('File', 'Folder', 'Any')][string]$Kind = 'File',
          [string]$Filter = 'All files (*.*)|*.*', [string]$Default,
          [switch]$MustExist, [switch]$AllowUrl, [switch]$CreateOk, [switch]$AllowEmpty)
    $ask = $Prompt + $(if ($Default) { " [$Default]" } else { '' }) + ' (type ? for a Browse window)'
    for ($asked = 1; ; $asked++) {
        $a = ([string](Read-UiInput -Prompt $ask)).Trim().Trim('"').Trim("'").Trim()
        $problem = ''
        if ($a -eq '?') {
            # The Browse window opens in the folder of the default, when there is one.
            $start = ''
            if ($Default) {
                $d = Resolve-UiPathAnswer -Text $Default -Kind Any
                if ($d.Ok) { $start = if ([IO.Directory]::Exists($d.Path)) { $d.Path } else { [string][IO.Path]::GetDirectoryName($d.Path) } }
            }
            $a = ([string](Show-UiBrowseDialog -Kind $Kind -Title $Prompt -Filter $Filter -StartDir $start)).Trim()
            # Nothing picked: the window was closed, or it could not open (its own note said so).
        } elseif (-not $a -and -not $script:UiInputEnded) {
            if ($Default) { $a = $Default }
            elseif ($AllowEmpty) { return '' }
            else { $problem = 'A path is needed here.' }
        }
        if ($a) {
            $r = Resolve-UiPathAnswer -Text $a -Kind $Kind -MustExist:$MustExist -AllowUrl:$AllowUrl -CreateOk:$CreateOk
            if ($r.Ok) { return [string]$r.Path }
            $problem = $r.Problem
        }
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) { if ($script:UiInputEnded) { Write-Host '' }; throw "No path for '$Prompt': $stop." }
        if ($problem) { Write-UiNote $problem }
    }
}

# ---- W2. The Browse window --------------------------------------------------
function Get-UiBrowseFilterPairs {
    # A dialog filter in the Windows Forms form, 'Label|patterns|Label|...'
    # with the patterns of one label separated by ';', as a list of objects
    # with Label and Patterns. An empty list when the text is not in this form.
    param([string]$Filter)
    $parts = @(([string]$Filter) -split '\|')
    if ([string]::IsNullOrWhiteSpace($Filter) -or ($parts.Count % 2) -ne 0) { return @() }
    $pairs = for ($i = 0; $i -lt $parts.Count; $i += 2) {
        $patterns = @($parts[$i + 1] -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($patterns.Count -gt 0) { [pscustomobject]@{ Label = $parts[$i].Trim(); Patterns = $patterns } }
    }
    return @($pairs)
}

function Get-UiBrowseExtensions {
    # The file extensions of a dialog filter, without the dot, for the macOS
    # dialog ('*.xlsx;*.csv' gives xlsx and csv). An empty list, meaning every
    # file, when one pattern is not of the plain form '*.ext' ('*.*' above all).
    param([string]$Filter)
    $ext = [System.Collections.Generic.List[string]]::new()
    foreach ($pair in @(Get-UiBrowseFilterPairs -Filter $Filter)) {
        foreach ($pat in $pair.Patterns) {
            if ($pat -notmatch '^\*\.(?<e>[A-Za-z0-9]+)$') { return @() }
            if (-not $ext.Contains($Matches['e'])) { $ext.Add($Matches['e']) }
        }
    }
    return @($ext)
}

function Get-UiBrowseAppleScript {
    # The AppleScript of the macOS dialog: 'choose file' or 'choose folder',
    # the answer as a POSIX path. The title, the extensions and the start
    # folder are AppleScript text literals (a backslash and a double quote
    # escaped). Not yet proven (docs/NOT-YET-PROVEN.md: the Browse windows).
    param([Parameter(Mandatory)][ValidateSet('File', 'Folder')][string]$Kind, [string]$Title, [string[]]$Extensions = @(), [string]$StartDir)
    $q = { param([string]$s) '"' + ($s -replace '[\r\n]+', ' ').Replace('\', '\\').Replace('"', '\"') + '"' }
    $text = if ($Kind -eq 'Folder') { 'choose folder' } else { 'choose file' }
    if ($Title) { $text += ' with prompt ' + (& $q $Title) }
    if ($Kind -eq 'File' -and @($Extensions).Count -gt 0) { $text += ' of type {' + ((@($Extensions) | ForEach-Object { & $q $_ }) -join ', ') + '}' }
    if ($StartDir) { $text += ' default location (POSIX file ' + (& $q $StartDir) + ')' }
    return "POSIX path of ($text)"
}

function Get-UiBrowseZenityArguments {
    # The arguments of the Linux dialog (zenity --file-selection): the title,
    # --directory for a folder, the start folder with a trailing separator (so
    # the dialog opens inside it), one --file-filter per pair of the filter.
    param([Parameter(Mandatory)][ValidateSet('File', 'Folder')][string]$Kind, [string]$Title, [string]$Filter, [string]$StartDir)
    $a = [System.Collections.Generic.List[string]]::new()
    $a.Add('--file-selection')
    if ($Title) { $a.Add("--title=$Title") }
    if ($Kind -eq 'Folder') { $a.Add('--directory') }
    if ($StartDir) { $a.Add('--filename=' + $StartDir.TrimEnd('/') + '/') }
    if ($Kind -eq 'File') {
        foreach ($pair in @(Get-UiBrowseFilterPairs -Filter $Filter)) {
            # zenity reads '*' as every file; '*.*' would hide a name without a dot.
            $patterns = @($pair.Patterns | ForEach-Object { if ($_ -eq '*.*') { '*' } else { $_ } })
            $a.Add("--file-filter=$($pair.Label) | $($patterns -join ' ')")
        }
    }
    return @($a)
}

function Invoke-UiBrowseTool {
    # Runs the dialog tool of macOS or Linux (osascript, zenity). Returns an
    # object: Output (its first line of output, '' when none), Error (its
    # error text on one line) and ExitCode. A dialog closed without a choice
    # ends with a code other than 0; it is an answer, not an error, so the
    # preference turning such a code into an exception is off for this call.
    # A program runs as a process of its own under -TimeoutSeconds (0.10.1: a dialog nobody can see, on a Mac reached over a
    # remote session, waited for ever): when the time is up the process is
    # stopped and the call throws. A function standing in for the tool (the
    # tests) is called in this process.
    param([Parameter(Mandatory)][System.Management.Automation.CommandInfo]$Command, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 120)
    $PSNativeCommandUseErrorActionPreference = $false
    if ($Command.CommandType -eq [System.Management.Automation.CommandTypes]::Application) {
        $psi = [System.Diagnostics.ProcessStartInfo]::new([string]$Command.Source)
        foreach ($a in @($Arguments)) { $psi.ArgumentList.Add([string]$a) }
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        try {
            $proc.StandardInput.Close()
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $errTask = $proc.StandardError.ReadToEndAsync()
            if (-not $proc.WaitForExit([math]::Max(1, $TimeoutSeconds) * 1000)) {
                try { $proc.Kill($true) } catch { $null = $_ }
                throw "the Browse window got no answer within $TimeoutSeconds s and was closed"
            }
            $proc.WaitForExit()
            $out = @(([string]$outTask.Result) -split '\r?\n' | Where-Object { $_.Trim() })
            $err = @(([string]$errTask.Result) -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            return [pscustomobject]@{ Output = $(if ($out.Count -gt 0) { $out[0] } else { '' }); Error = ($err -join ' '); ExitCode = [int]$proc.ExitCode }
        } finally { $proc.Dispose() }
    }
    $all = @(& $Command @Arguments 2>&1)
    $out = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
    $err = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    return [pscustomobject]@{ Output = $(if ($out.Count -gt 0) { $out[0] } else { '' }); Error = ($err -join ' '); ExitCode = 0 }
}

function Show-UiBrowseWindows {
    # The Windows dialog: Windows Forms in a runspace of its own, since the
    # dialogs need a single-threaded apartment thread and the console's thread
    # is not one. A hidden, topmost owner form puts the dialog in front of the
    # console window in every host (the shape of UAG-Replace; not yet proven
    # on PowerShell 7: docs/NOT-YET-PROVEN.md). Returns the path, or '' when
    # the dialog is closed without a choice. Throws when the dialog cannot
    # open.
    param([Parameter(Mandatory)][ValidateSet('File', 'Folder')][string]$Kind, [string]$Title, [string]$Filter, [string]$StartDir)
    $code = {
        param($kind, $title, $filter, $start)
        $ErrorActionPreference = 'Stop'   # a missing Windows Forms ends the call at once
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.Application]::EnableVisualStyles()
        $owner = [System.Windows.Forms.Form]::new()
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
        $owner.Left = -3000; $owner.Top = -3000; $owner.Width = 1; $owner.Height = 1
        $owner.Show()
        try {
            if ($kind -eq 'Folder') {
                $d = [System.Windows.Forms.FolderBrowserDialog]::new()
                $d.Description = $title
                $d.UseDescriptionForTitle = $true
                $d.ShowNewFolderButton = $true
                if ($start) { $d.SelectedPath = $start }
                if ($d.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return [string]$d.SelectedPath }
                return ''
            }
            $d = [System.Windows.Forms.OpenFileDialog]::new()
            $d.Title = $title
            $d.CheckFileExists = $true
            $d.Multiselect = $false
            $d.RestoreDirectory = $true
            try { $d.Filter = $filter } catch { $d.Filter = 'All files (*.*)|*.*' }
            if ($start) { $d.InitialDirectory = $start }
            if ($d.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return [string]$d.FileName }
            return ''
        } finally { $owner.Close(); $owner.Dispose() }
    }
    if (-not [Environment]::UserInteractive) { throw 'this session has no desktop' }
    $rs = [runspacefactory]::CreateRunspace()
    $ps = $null
    try {
        $rs.ApartmentState = [System.Threading.ApartmentState]::STA
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript($code.ToString()).AddArgument($Kind).AddArgument($Title).AddArgument($Filter).AddArgument($StartDir)
        $r = @($ps.Invoke())
        if ($r.Count -gt 0 -and $r[0]) { return [string]$r[0] }
        if ($ps.HadErrors -and $ps.Streams.Error.Count -gt 0) { throw $ps.Streams.Error[0].Exception }
        return ''
    } finally {
        if ($ps) { $ps.Dispose() }
        $rs.Dispose()
    }
}

function Show-UiBrowseMac {
    # The macOS dialog: the system's own, through osascript. Returns the POSIX
    # path, or '' when the dialog is canceled (osascript then ends with the
    # error -128, 'User canceled'). Throws when osascript is missing or fails.
    # A session reached over SSH gets no dialog (0.10.1):
    # the window would open on the Mac's own screen, where nobody may sit,
    # and the question would wait for it.
    param([Parameter(Mandatory)][ValidateSet('File', 'Folder')][string]$Kind, [string]$Title, [string]$Filter, [string]$StartDir)
    if ($env:SSH_CONNECTION -or $env:SSH_TTY) { throw 'this session runs over SSH, and the window would open on the screen of the Mac itself' }
    $cmd = Get-Command -Name osascript -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { throw 'osascript is not on the path' }
    $text = Get-UiBrowseAppleScript -Kind $Kind -Title $Title -Extensions @(Get-UiBrowseExtensions -Filter $Filter) -StartDir $StartDir
    $run = Invoke-UiBrowseTool -Command $cmd -Arguments @('-e', $text)
    if ($run.ExitCode -ne 0) {
        if ($run.Error -match 'User cancell?ed|\(-128\)') { return '' }
        throw ("osascript ended with code $($run.ExitCode)" + $(if ($run.Error) { " ($($run.Error))" } else { '' }))
    }
    return [string]$run.Output
}

function Show-UiBrowseLinux {
    # The Linux dialog: zenity, when the session has a desktop display and
    # zenity is on the path. Returns the path, or '' when the dialog is
    # canceled (zenity ends with code 1 and prints nothing). Throws otherwise.
    param([Parameter(Mandatory)][ValidateSet('File', 'Folder')][string]$Kind, [string]$Title, [string]$Filter, [string]$StartDir)
    if (-not $env:DISPLAY -and -not $env:WAYLAND_DISPLAY) { throw 'this session has no desktop display' }
    $cmd = Get-Command -Name zenity -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { throw 'zenity is not installed' }
    $run = Invoke-UiBrowseTool -Command $cmd -Arguments @(Get-UiBrowseZenityArguments -Kind $Kind -Title $Title -Filter $Filter -StartDir $StartDir)
    if ($run.Output) { return [string]$run.Output }
    if ($run.ExitCode -in 0, 1) { return '' }
    throw ("zenity ended with code $($run.ExitCode)" + $(if ($run.Error) { " ($($run.Error))" } else { '' }))
}

function Show-UiBrowseDialog {
    # The Browse window of a path question. Returns the path picked, as a
    # string, or $null: nothing was picked, or no window can open here (one
    # plain note says why, and the path is typed instead). Never throws.
    # Windows: Windows Forms (Show-UiBrowseWindows). macOS: the system dialog
    # through osascript. Linux: zenity, when it is installed and the session
    # has a display. -Kind Any asks for a file first and, when this window is
    # closed without a choice, for a folder. -Filter is the file filter in the
    # Windows Forms form; -StartDir the folder the window opens in, when it
    # exists. The path is not judged here (Read-UiPath does).
    param([string]$Kind = 'File', [string]$Title = 'Select', [string]$Filter = 'All files (*.*)|*.*', [string]$StartDir)
    $picked = ''
    try {
        if ($Kind -notin 'File', 'Folder', 'Any') { throw "the kind '$Kind' is not File, Folder or Any" }
        $start = ''
        if ($StartDir -and [IO.Directory]::Exists($StartDir)) { $start = [IO.Path]::TrimEndingDirectorySeparator($StartDir) }
        $steps = if ($Kind -eq 'Any') { @('File', 'Folder') } else { @($Kind) }
        foreach ($step in $steps) {
            $label = $Title
            if ($Kind -eq 'Any') { $label = if ($step -eq 'File') { "$Title (a file; Cancel to pick a folder instead)" } else { "$Title (a folder)" } }
            if ($IsWindows) { $picked = Show-UiBrowseWindows -Kind $step -Title $label -Filter $Filter -StartDir $start }
            elseif ($IsMacOS) { $picked = Show-UiBrowseMac -Kind $step -Title $label -Filter $Filter -StartDir $start }
            elseif ($IsLinux) { $picked = Show-UiBrowseLinux -Kind $step -Title $label -Filter $Filter -StartDir $start }
            else { throw 'this platform has none' }
            $picked = ([string]$picked).Trim()
            if ($picked) { break }
        }
    } catch {
        $why = ([string]$_.Exception.Message).Trim().TrimEnd('.')
        try { Write-UiNote "[note] No Browse window: $why. Type the path instead." } catch { Write-Host "  [note] No Browse window: $why. Type the path instead." }
        return $null
    }
    if (-not $picked) { return $null }
    if ($picked.Length -gt 1) { $picked = [IO.Path]::TrimEndingDirectorySeparator($picked) }
    return $picked
}

# ---- W3. The run as one command line ----------------------------------------
function ConvertTo-UagGuideArgument {
    # One value as PowerShell reads it back from a command line. Bare when it
    # starts with a letter or a path character and holds only letters, digits
    # and the path characters below, or when it is a plain number whose text
    # survives the parser (26.09; not 007 or 0x10, which a list would hand over
    # as 7 and 16). In single quotes otherwise: a space, a leading dash as in
    # '-old', a comma, any character with a meaning to the parser. A single
    # quote inside is doubled, the typographic ones too (the parser reads them
    # as quotes).
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    if ($Text -match '^(?:[A-Za-z_~/\\]|\.[A-Za-z_~/\\.])[A-Za-z0-9_./\\:~+%=-]*$') { return $Text }
    if ($Text -match '^(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{0,5}[1-9])?$') { return $Text }
    return "'" + ($Text -replace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'"
}

function Get-UagGuideValueText {
    # The command-line text of one parameter value, or $null when the value is
    # never printed. Text, numbers and enumeration values are printed; a list
    # of them is joined with commas; '' stands for an empty value (the caller
    # leaves the parameter out). A hashtable, a credential, a SecureString, a
    # scriptblock and every other object are never printed, alone or in a list;
    # nor is a text which is a locator with a user name or a password before
    # its host (scheme://user:password@host), or holds one.
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [securestring] -or $Value -is [pscredential] -or $Value -is [System.Collections.IDictionary] -or $Value -is [scriptblock]) { return $null }
    if ($Value -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
        if ($Value -match $script:UagUrlUserInfoRegex -or (Test-UagUrlUserInfo -Text $Value)) { return $null }
        return (ConvertTo-UagGuideArgument -Text $Value)
    }
    if ($Value -is [enum] -or $Value -is [char]) { return (ConvertTo-UagGuideArgument -Text ([string]$Value)) }
    if ($Value -is [ValueType] -and $Value -is [IFormattable]) { return ([IFormattable]$Value).ToString($null, [cultureinfo]::InvariantCulture) }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = [System.Collections.Generic.List[string]]::new()
        foreach ($v in $Value) {
            if ($null -eq $v) { continue }
            if (($v -is [System.Collections.IEnumerable]) -and ($v -isnot [string])) { return $null }
            $t = Get-UagGuideValueText -Value $v
            if ($null -eq $t) { return $null }
            if ($t) { $items.Add($t) }
        }
        return ($items -join ',')
    }
    return $null
}

function ConvertTo-UagGuideTableLiteral {
    # A table of text keys and text values as PowerShell reads it back from
    # a command line: @{ 'key' = 'value'; ... }, every key and value in
    # single quotes (a quote inside doubled). '' when the table is empty, or
    # when a key or a value is not text or holds a locator with a user name
    # or a password before its host (such a table is never printed).
    param([AllowNull()][System.Collections.IDictionary]$Table)
    if ($null -eq $Table -or $Table.Count -eq 0) { return '' }
    $q = { param([string]$s) "'" + ($s -replace "(['‘’‚‛])", '$1$1') + "'" }
    $pairs = [System.Collections.Generic.List[string]]::new()
    foreach ($k in @($Table.Keys)) {
        $v = $Table[$k]
        if ($v -is [IO.FileSystemInfo]) { $v = $v.FullName }
        if ($k -isnot [string] -or $v -isnot [string]) { return '' }
        if ($k -match $script:UagUrlUserInfoRegex -or $v -match $script:UagUrlUserInfoRegex -or (Test-UagUrlUserInfo -Text $v)) { return '' }
        $pairs.Add("$(& $q $k) = $(& $q $v)")
    }
    return '@{ ' + ($pairs -join '; ') + ' }'
}

function Get-UagGuideCommandLine {
    # A run as one command line (the full walk prints it under 'To repeat this
    # run without questions:'). -Parameters is an ordered map of parameter
    # names (with or without the dash) and values, written in its order:
    # a switch or a boolean as the bare name when it is on and left out when
    # it is off; text bare, or in single quotes when it holds a space or a
    # character the parser reads; a list joined with commas; an empty value
    # left out. A hashtable, a credential, a SecureString and any other object
    # are never printed, nor is a text holding a locator with a user name or
    # a password before its host: the parameter is left out of the line and
    # named in the note. One table is printed (0.10.1): -IntelligenceCredentials,
    # settings names and file paths, as @{ 'name' = 'path' }
    # (ConvertTo-UagGuideTableLiteral). The line is masked by Protect-Text as
    # every console line is.
    # Returns an object:
    #   CommandLine  the whole command on one line
    #   Lines        the same command for the console, wrapped at the help
    #                width, a parameter never parted from its value, every
    #                line but the last ending in the continuation backtick
    #   Omitted      the names left out for their kind, each with its dash
    #   Note         one sentence naming them, '' when there is none
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Parameters, [string]$ScriptName = "./$($script:ScriptName)")
    $units = [System.Collections.Generic.List[string]]::new()
    $omitted = [System.Collections.Generic.List[string]]::new()
    $locators = [System.Collections.Generic.List[string]]::new()   # left out for a user name or a password before a host
    $hiddenNames = [System.Collections.Generic.List[string]]::new()   # 0.11.9: the names of vault secrets, hidden unless -ShowSecretNames
    # The script's own path as an argument: quoted when it needs it, a typographic quote doubled like the plain one.
    $quotedName = ConvertTo-UagGuideArgument -Text $ScriptName
    $units.Add($(if ($quotedName -ne $ScriptName) { "& $quotedName" } else { $ScriptName }))
    foreach ($key in @($Parameters.Keys)) {
        $name = '-' + ([string]$key).TrimStart('-')
        $v = $Parameters[$key]
        if ($v -is [switch] -or $v -is [bool]) { if ([bool]$v) { $units.Add($name) }; continue }
        # With -ShowSecretNames a name is printed only once the
        # vault has read its secret (Test-UagSecretNameShown), as the argument PowerShell takes.
        if ($name.TrimStart('-') -in $script:UagVaultNameParameters -and -not [string]::IsNullOrWhiteSpace([string]$v) -and -not (Test-UagSecretNameShown -Name ([string]$v))) { $hiddenNames.Add($name); continue }
        if ($name -ieq '-IntelligenceCredentials' -and $v -is [System.Collections.IDictionary]) {
            # The one table printed (0.10.1): settings names
            # and file paths, no secret (the files are never read). A value
            # with a user name or a password before a host leaves it out.
            $lit = ConvertTo-UagGuideTableLiteral -Table $v
            if ($lit) { $units.Add("$name $lit") } else { $omitted.Add($name); $locators.Add($name) }
            continue
        }
        $t = Get-UagGuideValueText -Value $v
        if ($null -eq $t) {
            $omitted.Add($name)
            if (@(@($v) | Where-Object { $_ -is [string] -and ($_ -match $script:UagUrlUserInfoRegex -or (Test-UagUrlUserInfo -Text $_)) }).Count -gt 0) { $locators.Add($name) }
            continue
        }
        if ($t) { $units.Add("$name $t") }
    }
    $masked = @($units | ForEach-Object { Protect-Text $_ })
    $lines = [System.Collections.Generic.List[string]]::new()
    $room = $script:UiWidth - 4   # the two columns Write-UiCmd indents by, and the ' `' of a continued line
    $cur = ''
    foreach ($u in $masked) {
        if (-not $cur) { $cur = $u; continue }
        if (("$cur $u").Length -le $room) { $cur = "$cur $u"; continue }
        $lines.Add("$cur ``")
        $cur = "    $u"
    }
    if ($cur) { $lines.Add($cur) }
    $note = ''
    if ($omitted.Count -gt 0) {
        $note = "Not in the line above, because a credential, a password or a table holding one is never printed: $($omitted -join ', '). " +
                $(if ($locators.Count -gt 0) { "A value with a user name or a password before a host counts as one ($($locators -join ', ')). " } else { '' }) +
                'Pass each again in the same way, or answer its prompt.'
    }
    if ($hiddenNames.Count -gt 0) {
        $note = (@($note, "Not in the line above, because the names of vault secrets are hidden (-ShowSecretNames prints a name once the vault has read its secret): $($hiddenNames -join ', '). Pass each again with its name.") | Where-Object { $_ }) -join ' '
    }
    return [pscustomobject]@{ CommandLine = ($masked -join ' '); Lines = @($lines); Omitted = @(@($omitted) + @($hiddenNames)); Note = $note }
}

# ---- W4. The guided run -----------------------------------------------------
# When a guided question may be asked: a
# person is at the keyboard (Test-UiInteractive) and -NoGuide was not given
# ($script:UagNoGuide, set by main). The full walk (Invoke-UagGuidedWalk)
# asks for the values of a run in a fixed order when the script is started
# with no parameter at all, or with -Guide; outside it, main asks only for a
# value the mode needs and the command line lacks. Nothing here reads a
# password or a credential, and a value given on the command line is never
# asked for again.

# The modes as the mode question lists them: one line per mode.
$script:UagGuideModes = @(
    @{ Name = 'Export'; Text = 'save the configuration of the appliances (reads only)' }
    @{ Name = 'Verify'; Text = 'check the appliances through REST (reads only)' }
    @{ Name = 'Import'; Text = 'put a saved configuration back into the appliances' }
    @{ Name = 'Deploy'; Text = 'create new appliances with Omnissa''s uagdeploy.ps1' }
    @{ Name = 'Cycle'; Text = 'replace appliances: export, deploy, verify, into service' }
)
# The two ways a cycle replaces an appliance, as their question lists them.
$script:UagGuideCycleWays = @(
    @{ Name = 'side by side'; InPlace = $false; Text = 'the new appliance gets its own VM name and addresses next to the old one; the traffic moves by quiesce' }
    @{ Name = 'in place'; InPlace = $true; Text = 'the old appliance is shut down through vCenter and the new one takes its addresses (no change of the pool or of DNS)' }
)

function Test-UagGuide {
    # $true when a guided question may be asked: a console, and no -NoGuide.
    return ((-not $script:UagNoGuide) -and (Test-UiInteractive))
}

function Read-UagGuidedMode {
    # The mode question: a numbered list, one line per mode; Enter takes
    # Export, the mode which changes nothing; the name of a mode may be typed
    # in place of its number. Returns the mode name.
    $pick = Read-UiChoice -Title 'What should this run do?' -Items $script:UagGuideModes -Default 0 -Describe { '{0,-6}  {1}' -f $_.Name, $_.Text }
    return [string]$pick.Name
}

function Read-UagGuidedWorkbook {
    # The workbook question. Enter takes uags.xlsx or uags.csv of the current
    # folder, when one is there. Returns the full path of an existing file.
    # 0.11.8: -Default, the workbook of the settings file, wins over the two.
    param([string]$Default = '')
    $default = $Default
    $here = ''
    try { $here = (Get-Location).ProviderPath } catch { $here = '' }
    if ($here -and -not $default) {
        foreach ($leaf in 'uags.xlsx', 'uags.csv') {
            $cand = Join-Path $here $leaf
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $default = $cand; break }
        }
    }
    return [string](Read-UiPath -Prompt 'Workbook listing the appliances (.xlsx or .csv)' -Kind File -MustExist -Default $default -Filter 'Workbook (*.xlsx;*.csv)|*.xlsx;*.csv|All files (*.*)|*.*')
}

function Find-UagGuideDeployScript {
    # Omnissa's uagdeploy.ps1 with uagdeploy.psm1 next to it, looked for in
    # -Folders in their order. Returns its full path, or '' when no folder
    # holds the two files. Nothing is run and nothing is read.
    param([AllowEmptyCollection()][string[]]$Folders = @())
    foreach ($dir in @($Folders | Where-Object { $_ })) {
        $ps1 = Join-Path $dir 'uagdeploy.ps1'
        if ((Test-Path -LiteralPath $ps1 -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $dir 'uagdeploy.psm1') -PathType Leaf)) { return [string]$ps1 }
    }
    return ''
}

function Read-UagGuidedDeployScript {
    # The uagdeploy.ps1 question of Deploy and Cycle. Enter takes the one
    # found next to this script or in the current folder, when one is there.
    # Returns the full path of an existing file (main checks the package).
    # 0.11.8: -Default, the uagdeploy.ps1 of the settings file, wins.
    param([string]$Default = '')
    $dirs = [System.Collections.Generic.List[string]]::new()
    if ($script:ScriptPath) { $dirs.Add([string](Split-Path -Parent $script:ScriptPath)) }
    try { $dirs.Add([string](Get-Location).ProviderPath) } catch { $null = $_ }
    $default = if ($Default) { $Default } else { Find-UagGuideDeployScript -Folders @($dirs) }
    return [string](Read-UiPath -Prompt "Omnissa's uagdeploy.ps1 (uagdeploy.psm1 sits next to it)" -Kind File -MustExist -Default $default -Filter 'uagdeploy.ps1|uagdeploy.ps1|PowerShell (*.ps1)|*.ps1')
}

$script:UagGuidedRowsPicked = @()   # 0.11.9: the rows chosen at the rows question of the walk
$script:UagGuidedRowsAll = @()      # 0.11.9: the enabled rows it offered

function Read-UagGuidedRows {
    # The rows question of the full walk: the enabled rows of the workbook as
    # a numbered list. The answer is the numbers or the names (Name or Fqdn)
    # of the rows to run, separated by commas; Enter means every enabled row.
    # Returns the names for -Only, or an empty list for every enabled row. A
    # workbook which cannot be read here is left to the run, which reads it
    # next and says why: one note, and every enabled row. When no usable
    # answer arrives (the input ended, or $script:UiAskLimit attempts) the
    # function throws.
    # 0.11.9: the rows chosen ARE the selection. -Only also matches an Fqdn,
    # an IniFile and its name, so a row sharing the INI of a chosen row ran
    # too; the rows chosen are kept in $script:UagGuidedRowsPicked (the row
    # objects; $script:UagGuidedRowsAll holds the enabled rows offered), and
    # the walk selects them as -Pick does (Get-UagGuidedRowsSelection).
    param([Parameter(Mandatory)][string]$Workbook, [string]$WorksheetName = 'UAGs')
    $script:UagGuidedRowsPicked = @(); $script:UagGuidedRowsAll = @()
    $rows = @()
    try { $rows = @((Select-UagRows -Rows @(Import-UagWorkbook -Path $Workbook -WorksheetName $WorksheetName) -Quiet).Selected) }
    catch {
        Write-UiNote "[note] The rows of the workbook cannot be listed here ($((Protect-Text ([string]$_.Exception.Message)).TrimEnd('.'))); the run reads the workbook next and reports it."
        return @()
    }
    if ($rows.Count -eq 0) { Write-UiNote '[note] The workbook has no enabled row to choose from; the run says which rows are left out and why.'; return @() }
    $script:UagGuidedRowsAll = @($rows)
    $label = { param($r) if ([string]$r.Name) { return [string]$r.Name } return [string]$r.Fqdn }
    Complete-UiRunSection
    Write-UiBlank
    Write-UiLine -Text ('  ' + $script:ui.Prompt + "The enabled rows of the workbook ($($rows.Count)):" + $script:ui.Reset)
    $numWidth = ([string]$rows.Count).Length
    $nameWidth = (@($rows | ForEach-Object { (& $label $_).Length }) | Measure-Object -Maximum).Maximum
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $r = $rows[$i]
        $extra = @($(if ([string]$r.Name) { [string]$r.Fqdn }), [string]$r.Environment, $(if ([string]$r.Pair) { "Pair $($r.Pair)" }) | Where-Object { $_ }) -join ', '
        Write-Host ($script:ui.Text + '    ' + ([string]($i + 1)).PadLeft($numWidth) + ') ' + (& $label $r).PadRight($nameWidth) + $(if ($extra) { "  $extra" } else { '' }) + $script:ui.Reset)
    }
    if ($rows.Count -eq 1) { Write-UiText "One enabled row: the run takes $(& $label $rows[0])."; return @() }
    for ($asked = 1; ; $asked++) {
        $a = ([string](Read-UiInput -Prompt "Rows to run, as numbers (1-$($rows.Count)) or names separated by commas, or pick for the picker of -Pick; Enter means every enabled row")).Trim()
        if (-not $a -and -not $script:UiInputEnded) { return @() }
        # 0.11.8: the picker of -Pick (W8), the grid when its module is installed.
        if ($a -ieq 'pick') {
            $got = @(Invoke-UagRowPicker -Rows $rows)
            if ($got.Count -gt 0) { if ($got.Count -eq $rows.Count) { return @() }; $script:UagGuidedRowsPicked = @($got); return @($got | ForEach-Object { & $label $_ }) }
            Write-UiNote 'Nothing was picked; the question is asked again.'
            continue
        }
        $picked = [System.Collections.Generic.List[string]]::new()
        $pickedRows = [System.Collections.Generic.List[object]]::new()
        $bad = ''
        foreach ($piece in @($a -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            # '1 3' is two numbers; a name may hold a space, so only digits are split on spaces.
            $tokens = if ($piece -match '^\d+(?:\s+\d+)+$') { @($piece -split '\s+') } else { @($piece) }
            foreach ($t in $tokens) {
                $hit = $null
                if ($t -match '^\d{1,9}$') {
                    $n = [int]$t
                    if ($n -ge 1 -and $n -le $rows.Count) { $hit = $rows[$n - 1] }
                } else {
                    $named = @($rows | Where-Object { [string]$_.Name -ieq $t -or [string]$_.Fqdn -ieq $t })
                    if ($named.Count -eq 1) { $hit = $named[0] }
                }
                if ($null -eq $hit) { if (-not $bad) { $bad = $t }; continue }
                $name = & $label $hit
                if (-not $picked.Contains($name)) { $picked.Add($name); $pickedRows.Add($hit) }
            }
        }
        if ($a -and -not $bad -and $picked.Count -gt 0) {
            # Every row named: the same run as Enter, with no -Only in its command line.
            if ($picked.Count -eq $rows.Count) { return @() }
            # In the order of the list, as the picker of -Pick returns them.
            $script:UagGuidedRowsPicked = @($rows | Where-Object { $pickedRows.Contains($_) })
            return @($picked)
        }
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) { if ($script:UiInputEnded) { Write-Host '' }; throw "No rows chosen: $stop." }
        if ($bad) { Write-UiNote "'$bad' is neither a number from 1 to $($rows.Count) nor the Name or Fqdn of one enabled row." }
        else { Write-UiNote "Type numbers from 1 to $($rows.Count) or row names, separated by commas, or press Enter for every enabled row." }
    }
}

function Get-UagGuidedRowsSelection {
    # 0.11.9: what the command line of the walk writes for the rows chosen at
    # its rows question. -Rows: the enabled rows offered; -Picked: the rows
    # chosen. -Only with their names when Select-UagRows -Only selects exactly
    # the same rows (by their line), else -Pick, with one note saying why:
    # -Only also matches an Fqdn, an IniFile and its name, so a row sharing
    # the INI of a chosen row would join a repeat. Returns Exact, Names, Lines
    # (the lines of the rows chosen) and Note ('' when -Only is exact). Pure.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Picked)
    $names = @($Picked | ForEach-Object { if ([string]$_.Name) { [string]$_.Name } else { [string]$_.Fqdn } })
    $lines = @($Picked | ForEach-Object { [int]$_.Line })
    $byOnly = @()
    try { $byOnly = @((Select-UagRows -Rows @($Rows) -Only $names -Quiet).Selected | ForEach-Object { [int]$_.Line }) } catch { $byOnly = @() }
    $exact = ((@($byOnly | Sort-Object) -join ',') -ceq (@($lines | Sort-Object) -join ','))
    $note = ''
    if (-not $exact) {
        $extra = @($Rows | Where-Object { [int]$_.Line -in $byOnly -and [int]$_.Line -notin $lines } | ForEach-Object { if ([string]$_.Name) { [string]$_.Name } else { [string]$_.Fqdn } })
        $note = "The line above has -Pick in place of -Only $($names -join ','): -Only matches a row by its Name, Fqdn, IniFile or the name of its IniFile, and would also select $($extra -join ', ') (a row sharing the INI of a row chosen). This run takes exactly the rows chosen; a repeat with -Pick asks for them again."
    }
    return [pscustomobject]@{ Exact = $exact; Names = @($names); Lines = @($lines); Note = $note }
}

# ---- W8. The picker of -Pick (0.11.8) ---------------------------------------
# The pick list is the terminal grid. With the module
# Microsoft.PowerShell.ConsoleGuiTools installed, Out-ConsoleGridView
# shows the selected rows and the administrator marks the ones to run; the
# module is looked for when the picker opens, imported then, and never
# installed. Without it, a numbered list in this console takes 1,3-5, all,
# or Enter to cancel. $script:UagPickHook stands in for both in a test: a
# script block given the rows and returning the picked ones, so no test
# ever opens a grid.
$script:UagPickHook = $null
$script:UagGridModule = 'Microsoft.PowerShell.ConsoleGuiTools'

function ConvertFrom-UagPickAnswer {
    # The numbers of an answer to the numbered list: '1,3-5', '2 4', 'all'
    # (any letter case), each number from 1 to -Count. Returns the indexes
    # (from 0) in the order of the list, each once; an empty list for an
    # empty answer; $null for an answer which is none of these. Pure.
    # The digits are 0 to 9 alone; \d of
    # .NET also takes the digits of other scripts, which [int] cannot read.
    param([AllowEmptyString()][string]$Answer, [Parameter(Mandatory)][int]$Count)
    $a = ([string]$Answer).Trim()
    if (-not $a) { return , @() }
    if ($a -ieq 'all') { return , @(0..($Count - 1)) }
    $set = [System.Collections.Generic.SortedSet[int]]::new()
    foreach ($piece in @($a -split '[,\s]+' | Where-Object { $_ })) {
        if ($piece -match '^([0-9]{1,6})-([0-9]{1,6})$') {
            $lo = [int]$Matches[1]; $hi = [int]$Matches[2]
            if ($lo -lt 1 -or $hi -gt $Count -or $lo -gt $hi) { return $null }
            foreach ($n in $lo..$hi) { $null = $set.Add($n - 1) }
        } elseif ($piece -match '^[0-9]{1,6}$') {
            $n = [int]$piece
            if ($n -lt 1 -or $n -gt $Count) { return $null }
            $null = $set.Add($n - 1)
        } else { return $null }
    }
    return , @($set)
}

function Select-UagPickedRows {
    # The rows of -Rows whose Name is one of
    # -Names, without regard to letter case, in the order of -Rows. A run
    # started with -Pick records the Names of the rows picked as -Only and
    # OnlyPicked; a resume of it reads its -Only back through this function,
    # so a row matching an entry only by its Fqdn, its IniFile or the name of
    # its IniFile (Select-UagRows: rows sharing one INI since 0.10.8) is not
    # pulled in. A Name is unique among the rows of a run (the row checks
    # refuse a Name listed twice). Pure.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [AllowEmptyCollection()][string[]]$Names = @())
    $set = @($Names | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    return @($Rows | Where-Object { $n = ([string]$_.Name).Trim(); $n -and @($set | Where-Object { $_ -ieq $n }).Count -gt 0 })
}

function Get-UagPickItems {
    # The rows as the picker shows them: the number of each row in the list,
    # then Name, Fqdn, Environment, Pair, Order, Enabled and IniFile.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $i = 0
    return @(foreach ($r in $Rows) {
        $i++
        [pscustomobject][ordered]@{ '#' = $i; Name = [string]$r.Name; Fqdn = [string]$r.Fqdn; Environment = $(if ([string]$r.Environment) { [string]$r.Environment } else { 'Default' })
                                    Pair = [string](Get-UagProp $r 'Pair'); Order = [string](Get-UagProp $r 'Order'); Enabled = [string](Get-UagProp $r 'Enabled'); IniFile = [string](Get-UagProp $r 'IniFile') }
    })
}

function Invoke-UagRowPicker {
    # The picker of -Pick (W8): the rows the administrator marks, in the
    # order of -Rows; an empty list when nothing is picked (the grid closed,
    # Enter at the numbered list). The test hook first, then the grid, then
    # the numbered list (with one note naming the module of the grid).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [string]$Title = 'Rows to run: mark them, then press Enter')
    if ($Rows.Count -eq 0) { return @() }
    if ($script:UagPickHook) { return @(& $script:UagPickHook $Rows) }
    $items = @(Get-UagPickItems -Rows $Rows)
    if (Get-Module -ListAvailable -Name $script:UagGridModule) {
        Import-Module $script:UagGridModule -ErrorAction Stop
        $got = @($items | Out-ConsoleGridView -OutputMode Multiple -Title $Title)
        $nums = @($got | ForEach-Object { [int]$_.'#' })
        return @(for ($i = 0; $i -lt $Rows.Count; $i++) { if (($i + 1) -in $nums) { $Rows[$i] } })
    }
    Write-UiNote "  [note] the grid of -Pick needs the module $($script:UagGridModule) (Install-Module $($script:UagGridModule) -Scope CurrentUser); the rows are listed here instead."
    Complete-UiRunSection
    Write-UiBlank
    Write-UiTable -Rows $items -Columns @('#', 'Name', 'Fqdn', 'Environment', 'Pair', 'Order', 'Enabled', 'IniFile')
    Write-UiBlank
    for ($asked = 1; ; $asked++) {
        $a = [string](Read-UiInput -Prompt "Rows to run: numbers (1-$($Rows.Count)), ranges such as 1,3-5, or all; Enter alone picks none")
        $idx = ConvertFrom-UagPickAnswer -Answer $a -Count $Rows.Count
        if ($null -ne $idx -and -not ($idx.Count -eq 0 -and $script:UiInputEnded)) { return @($idx | ForEach-Object { $Rows[$_] }) }
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) { if ($script:UiInputEnded) { Write-Host '' }; throw "No rows picked: $stop." }
        Write-UiNote "'$($a.Trim())' is not a list of numbers from 1 to $($Rows.Count), a range such as 3-5, or all."
    }
}

function Get-UagGuideGiven {
    # The value of a parameter in a map of given parameters (the bound
    # parameters of the script, or a table of a test), its name matched
    # without regard to case. Returns an object: Found and Value.
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Given, [Parameter(Mandatory)][string]$Name)
    foreach ($k in @($Given.Keys)) {
        if (([string]$k).TrimStart('-') -ieq $Name) { return [pscustomobject]@{ Found = $true; Value = $Given[$k] } }
    }
    return [pscustomobject]@{ Found = $false; Value = $null }
}

function Invoke-UagGuidedWalk {
    # The full walk: the questions of a run
    # in a fixed order, each asked only when its parameter is not in -Given
    # (the parameters of the command line: a parameter given is never asked
    # again). In order: the mode; the workbook; the output folder (Enter takes
    # -DefaultOutputRoot); for Export whether the export becomes the baseline
    # of each appliance (the whole word yes or no; 0.11.6); for Import the source (the run
    # folder of an earlier run, or a folder of <Name>.json files); for Deploy
    # and Cycle the uagdeploy.ps1 (Enter takes the one found next to the
    # script or in the current folder), the OVA (Enter keeps the source of
    # each INI) and the
    # folder of the INI files (Enter takes the workbook's folder); for Cycle:
    # in place or side by side, the rename of the old VMs (in place only),
    # the import after the deploy, the retirement checklist; then the rows to
    # run (Enter means every enabled row); for Verify last the folder of the
    # INI files, when a selected row names one. No password and no credential is
    # asked for here: they keep their own prompts, later in the run.
    # Returns an object:
    #   Answers     an ordered map of parameter name and value: what was asked
    #               and answered with a value other than the default (a
    #               switch answered with yes is $true)
    #   Parameters  an ordered map for the command line of the run: the
    #               values of the walk in the order of the questions, given
    #               or answered, then every other parameter given (-Guide
    #               left out)
    # A question without a usable answer throws (the primitives of W1).
    # 0.11.8: -Defaults, the values of the settings file (W7): each is the
    # answer Enter takes at its question (the workbook, the uagdeploy.ps1, the
    # OVA, the folder of the INI files); a value of the file is never part of
    # Given, so the question is still asked.
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Given,
          [string]$DefaultOutputRoot = (Join-Path $HOME 'UAG-Automation'), [string]$WorksheetName = 'UAGs',
          [AllowNull()][System.Collections.IDictionary]$Defaults)
    if ($null -eq $Defaults) { $Defaults = @{} }
    $fileDefault = { param([string]$n) if ($Defaults.Contains($n)) { return [string]$Defaults[$n] } return '' }
    $answers = [ordered]@{}
    $rowsSel = $null   # 0.11.9: the rows chosen at the rows question (Get-UagGuidedRowsSelection)
    $has = { param([string]$n) return [bool](Get-UagGuideGiven -Given $Given -Name $n).Found }
    $value = {
        param([string]$n)
        if ($answers.Contains($n)) { return , $answers[$n] }
        $g = Get-UagGuideGiven -Given $Given -Name $n
        if ($g.Found) { return , $g.Value }
        return $null
    }
    $full = { param([string]$p) try { return (Get-UiFullPath -Text $p) } catch { return $p } }
    Write-UiRunSection -Title 'Guided run'
    Write-UiInfo 'Guided run: one question at a time. Enter takes the value shown in brackets; a path question takes ? for a Browse window. Nothing is created or changed before the plan is shown.'

    # 1. The mode.
    if (-not (& $has 'Mode')) { $answers['Mode'] = Read-UagGuidedMode }
    $mode = [string](& $value 'Mode')
    $known = @($script:Modes.Keys | Where-Object { $_ -ieq $mode } | Select-Object -First 1)
    if ($known.Count -gt 0) { $mode = [string]$known[0] }

    # 2. The workbook.
    if (-not (& $has 'Workbook')) { $answers['Workbook'] = Read-UagGuidedWorkbook -Default (& $fileDefault 'Workbook') }
    $workbook = [string](& $value 'Workbook')

    # 3. The output folder; the default stays out of the command line.
    if (-not (& $has 'OutputRoot')) {
        $out = [string](Read-UiPath -Prompt 'Output folder of the run folders (created when missing)' -Kind Folder -CreateOk -Default $DefaultOutputRoot)
        if ($out -cne (& $full $DefaultOutputRoot)) { $answers['OutputRoot'] = $out }
    }

    # 3b. Export: the baseline (0.11.6). An export kept as the baseline is what a later
    #     Deploy or Cycle row with a blank IniFile deploys from, so keeping one is a decision of
    #     its own: only the whole word yes keeps it (Read-UiYesNo -Explicit, as "Run it now?" and
    #     the IdP repair), and an input which ends with no answer reads no. Not
    #     asked when a switch the baseline refuses was given
    #     (-NoIni, -Redact, -AdminUIINI: a yes would stop the run), nor for -BaselineFolder (the
    #     folder next to the workbook is the place shared by design; the text names the folder).
    #     Left out of the walk by design: the browser switches (one browser for the whole run is
    #     opt-in for its security side, and a question here would lead to it), and -IntoService and
    #     -StayQuiesced (an apply of a Deploy asks its own one question).
    if ($mode -eq 'Export' -and -not (& $has 'SaveBaseline') -and @('NoIni', 'Redact', 'AdminUIINI' | Where-Object { [bool](& $value $_) }).Count -eq 0) {
        $baseDir = ''
        try { $baseDir = [string](Resolve-UagBaselineRoot -BaselineFolder ([string](& $value 'BaselineFolder')) -Workbook $workbook) } catch { $baseDir = '' }
        Write-UiText "A baseline is the export of an appliance kept as right: a later Deploy or Cycle row with a blank IniFile deploys from it. It is kept under $(if ($baseDir) { $baseDir } else { 'the folder baseline next to the workbook' }), one folder per appliance; the one before is kept once as <Name>.previous."
        if (Read-UiYesNo -Prompt 'Keep this export as the baseline of each appliance?' -Explicit) { $answers['SaveBaseline'] = $true }
    }

    # Import: the source, which the mode cannot run without.
    if ($mode -eq 'Import' -and -not (& $has 'FromRun') -and -not (& $has 'JsonFolder')) {
        Write-UiText 'An import reads the configuration files an earlier Export run saved (its run folder, under <output folder>/runs/), or a folder holding one <Name>.json per appliance.'
        $src = [string](Read-UiPath -Prompt 'Source of the import: a run folder, or a folder of <Name>.json files' -Kind Folder -MustExist)
        if (Test-Path -LiteralPath (Join-Path $src 'manifest.json') -PathType Leaf) { $answers['FromRun'] = $src } else { $answers['JsonFolder'] = $src }
    }

    # Deploy and Cycle: the package, the OVA, the INI folder.
    if ($mode -in @('Deploy', 'Cycle')) {
        if (-not (& $has 'UagDeployScript')) { $answers['UagDeployScript'] = Read-UagGuidedDeployScript -Default (& $fileDefault 'UagDeployScript') }
        if (-not (& $has 'OvaPath')) {
            Write-UiText 'The OVA is the image of the new appliances. One OVA here is used for every row; Enter alone keeps the source each INI names itself.'
            $ovaDefault = & $fileDefault 'OvaPath'
            $ova = if ($ovaDefault) { [string](Read-UiPath -Prompt 'OVA of the new appliances, a file or an http(s) URL' -Kind File -MustExist -AllowUrl -Default $ovaDefault -Filter 'OVA (*.ova)|*.ova|All files (*.*)|*.*') }
                   else { [string](Read-UiPath -Prompt 'OVA of the new appliances, a file or an http(s) URL (Enter keeps the source of each INI)' -Kind File -MustExist -AllowUrl -AllowEmpty -Filter 'OVA (*.ova)|*.ova|All files (*.*)|*.*') }
            if ($ova) { $answers['OvaPath'] = $ova }
        }
        if (-not (& $has 'IniFolder')) {
            $wbDir = ''
            try { $wbDir = [string](Split-Path -Parent (& $full $workbook)) } catch { $wbDir = '' }
            $iniDefault = & $fileDefault 'IniFolder'
            $ini = [string](Read-UiPath -Prompt 'Folder of the deployment INI files the workbook names' -Kind Folder -MustExist -Default $(if ($iniDefault) { $iniDefault } else { $wbDir }))
            # Recorded when it differs from the folder the run would read without it: the one of
            # the settings file, else the workbook's.
            if ($ini -cne $(if ($iniDefault) { [string]$iniDefault } else { $wbDir })) { $answers['IniFolder'] = $ini }
        }
    }

    # Cycle: in place or side by side, the rename, the import, the checklist.
    if ($mode -eq 'Cycle') {
        if (-not (& $has 'InPlace')) {
            $way = Read-UiChoice -Title 'How are the appliances replaced?' -Items $script:UagGuideCycleWays -Default 0 -Describe { "$($_.Name): $($_.Text)" }
            if ([bool]$way.InPlace) { $answers['InPlace'] = $true }
        }
        $inPlace = [bool](& $value 'InPlace')
        if ($inPlace -and -not (& $has 'RenameOld') -and -not [bool](& $value 'AllowOverwrite')) {
            $suffix = [string](& $value 'OldVmSuffix'); if (-not $suffix) { $suffix = '-old' }
            Write-UiText "In place the old VM keeps its name, so each INI names its new VM differently. With a rename each old VM becomes <its name>$suffix before its shutdown: the new VM may then carry the old name, and the old VM stays powered off under the new one as the rollback."
            if (Read-UiYesNo -Prompt 'Rename the old VMs?' -Default $false) { $answers['RenameOld'] = $true }
        }
        if (-not (& $has 'ImportAfterDeploy')) {
            Write-UiText 'A new appliance starts with the settings of its INI. The import adds the configuration exported from the appliance it replaces.'
            if (Read-UiYesNo -Prompt 'Import the export into each new appliance after its deploy?' -Default $false) { $answers['ImportAfterDeploy'] = $true }
        }
        if (-not (& $has 'RetireOld')) {
            if (Read-UiYesNo -Prompt 'Print the retirement checklist for each old appliance at the end?' -Default $true) { $answers['RetireOld'] = $true }
        }
    }

    # The rows to run. Not with -Pick, whose
    # picker chooses the rows after the walk (an answer here became -Only,
    # which -Pick refuses).
    if ($workbook -and -not (& $has 'Only') -and -not (& $has 'Environment') -and -not [bool](& $value 'Pick')) {
        $sheet = [string](& $value 'WorksheetName'); if (-not $sheet) { $sheet = $WorksheetName }
        $names = @(Read-UagGuidedRows -Workbook $workbook -WorksheetName $sheet)
        if ($names.Count -gt 0) {
            $answers['Only'] = [string[]]$names
            # 0.11.9: the rows chosen are the selection (main keeps the rows of these lines
            # alone, as for -Pick); the command line writes -Only only when it selects the same.
            if (@($script:UagGuidedRowsPicked).Count -gt 0) { $rowsSel = Get-UagGuidedRowsSelection -Rows @($script:UagGuidedRowsAll) -Picked @($script:UagGuidedRowsPicked) }
        }
    }

    # Verify: the folder of the INI files, when a selected row names one
    # (0.10.1: check 3, 4, 5 and 7 read the row's INI, and
    # a relative IniFile resolves from this folder; Enter takes the
    # workbook's folder, the default of -IniFolder).
    if ($mode -eq 'Verify' -and $workbook -and -not (& $has 'IniFolder')) {
        $sheet = [string](& $value 'WorksheetName'); if (-not $sheet) { $sheet = $WorksheetName }
        $picked = @()
        try { $picked = @((Select-UagRows -Rows @(Import-UagWorkbook -Path $workbook -WorksheetName $sheet) -Only @(& $value 'Only') -Environment @(& $value 'Environment') -Quiet).Selected) } catch { $picked = @() }
        if ($null -ne $rowsSel) { $picked = @($picked | Where-Object { [int]$_.Line -in @($rowsSel.Lines) }) }
        if (@($picked | Where-Object { [string](Get-UagProp $_ 'IniFile') }).Count -gt 0) {
            Write-UiText 'Verify compares each appliance with the INI its row names (IniFile); a relative name resolves from the folder of the INI files.'
            $wbDir = ''
            try { $wbDir = [string](Split-Path -Parent (& $full $workbook)) } catch { $wbDir = '' }
            $iniDefault = & $fileDefault 'IniFolder'
            if (-not $iniDefault) { $iniDefault = $wbDir }
            $ini = [string](Read-UiPath -Prompt 'Folder of the INI files the workbook names' -Kind Folder -MustExist -Default $iniDefault)
            if ($ini -cne $iniDefault) { $answers['IniFolder'] = $ini }
        }
    }

    $params = [ordered]@{}
    foreach ($n in 'Mode', 'Workbook', 'OutputRoot', 'SaveBaseline', 'FromRun', 'JsonFolder', 'UagDeployScript', 'OvaPath', 'IniFolder', 'InPlace', 'RenameOld', 'ImportAfterDeploy', 'RetireOld', 'Only') {
        if ($answers.Contains($n)) { $params[$n] = $answers[$n]; continue }
        $g = Get-UagGuideGiven -Given $Given -Name $n
        if ($g.Found) { $params[$n] = $g.Value }
    }
    foreach ($k in @($Given.Keys)) {
        $n = ([string]$k).TrimStart('-')
        if ($n -in @('Guide', 'NoGuide') -or $params.Contains($n)) { continue }
        $params[$n] = $Given[$k]
    }
    # 0.11.9: rows chosen which -Only would not select exactly are -Pick in the command line.
    $pickNote = ''
    if ($null -ne $rowsSel -and -not $rowsSel.Exact) {
        $p2 = [ordered]@{}
        foreach ($k in @($params.Keys)) { if ($k -eq 'Only') { $p2['Pick'] = $true } else { $p2[$k] = $params[$k] } }
        $params = $p2; $pickNote = [string]$rowsSel.Note
    }
    return [pscustomobject]@{ Answers = $answers; Parameters = $params; PickedLines = $(if ($null -ne $rowsSel) { @($rowsSel.Lines) } else { @() }); PickNote = $pickNote }
}

function Get-UagGuideScriptName {
    # How the script is named in the command line of a guided run: ./<name>
    # when the current folder holds it, else its full path. 0.11.20: the two
    # folders are compared with every link on their way followed too, since
    # the current folder may read as /private/var/... on macOS while the
    # script was started as /var/... (letter case counts except on Windows).
    $p = [string]$script:ScriptPath
    if (-not $p) { return "./$($script:ScriptName)" }
    $here = ''
    try { $here = [IO.Path]::TrimEndingDirectorySeparator([string](Get-Location).ProviderPath) } catch { $here = '' }
    $dir = [string](Split-Path -Parent $p)
    $same = { param([string]$a, [string]$b) if ($IsWindows) { return ($a -ieq $b) } return ($a -ceq $b) }
    if ($here -and ((& $same $here $dir) -or (& $same ([IO.Path]::TrimEndingDirectorySeparator((Resolve-UagRealPath -Path $here))) ([IO.Path]::TrimEndingDirectorySeparator((Resolve-UagRealPath -Path $dir)))))) { return "./$(Split-Path -Leaf $p)" }
    return $p
}

function Get-UagGuideCommandHeading {
    # The heading over the command line of
    # a walk. A line carrying -Pick asks for the rows again, so it is no
    # repeat 'without questions'.
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Parameters)
    $pick = $false
    foreach ($k in @($Parameters.Keys)) { if (([string]$k).TrimStart('-') -ieq 'Pick' -and [bool]$Parameters[$k]) { $pick = $true } }
    if ($pick) { return 'To repeat this run (-Pick asks for the rows again):' }
    return 'To repeat this run without questions:'
}

function Write-UagGuideCommandLine {
    # The run of a full walk as one command line, under 'To repeat this run
    # without questions:' (Get-UagGuideCommandLine: no password, no
    # credential and no table in it; the note names what was left out).
    # -DryRun adds the line on -Apply for a mode which changes something;
    # -Heading replaces the heading line (the second echo after a dry run).
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Parameters, [switch]$DryRun, [string]$Heading = '',
          [string]$Section = '')
    if (-not $Heading) { $Heading = Get-UagGuideCommandHeading -Parameters $Parameters }
    $cl = Get-UagGuideCommandLine -Parameters $Parameters -ScriptName (Get-UagGuideScriptName)
    # Under the section in progress (the dry run's), else under one of its own.
    if ($Section) { Write-UiRunSection -Title $Section } else { Write-UiBlank }
    Write-UiInfo $Heading
    foreach ($l in @($cl.Lines)) { Write-UiCmd $l }
    if ($cl.Note) { Write-UiNote $cl.Note }
    if ($DryRun) { Write-UiText 'This line is the dry run: it shows the plan and changes nothing. Add -Apply to do the work.' }
}

function Get-UagGuideParametersAfterDryRun {
    # The parameters of a full walk completed with the answers given inside
    # its dry run (0.10.1): the OVA (-OvaPath),
    # the vCenter (-VCenter, kept as host[:port]) and the Workspace ONE
    # Intelligence answers. A parameter of the walk is never replaced.
    # The OVA question is asked for the rows without a source only, while
    # -OvaPath replaces the source of every row: -OvaPath
    # is added only when every row of -Plans took its source from the
    # answer; otherwise it stays out and a note says the repeat asks again.
    # The Intelligence answers: the files named become
    # -IntelligenceCredentials, a no becomes -NoIntelligence; both together
    # when the answers were mixed, since the table wins for the names it holds
    # and -NoIntelligence leaves out every other name, the same result as the
    # answers. The placement answers fill the INI and have no parameter:
    # PlacementAnswered says whether the questions were answered. A yes at
    # the re-wrap question of the IdP metadata repair offer becomes
    # -RepairIdpMetadata.
    # Returns Parameters (ordered), Added (the names added, with their dash),
    # PlacementAnswered, StillAsked (what a repeat of the line asks again, in
    # a few words each) and Notes (one sentence each).
    param([Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$Parameters, [AllowNull()][hashtable]$Context,
          [AllowEmptyCollection()][object[]]$Plans = @())
    $p = [ordered]@{}
    foreach ($k in @($Parameters.Keys)) { $p[[string]$k] = $Parameters[$k] }
    $added = [System.Collections.Generic.List[string]]::new()
    $still = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $has = { param([string]$n) foreach ($k in @($p.Keys)) { if (([string]$k).TrimStart('-') -ieq $n) { return $true } }; return $false }
    $answers = if ($null -ne $Context -and $Context.ContainsKey('Answers') -and $Context.Answers) { $Context.Answers } else { @{} }
    if ($answers.ContainsKey('OvaPath') -and [string]$answers.OvaPath -and -not (& $has 'OvaPath')) {
        $rows = @($Plans | Where-Object { $null -ne $_ })
        $fromAnswer = @($rows | Where-Object {
            $prep = Get-UagProp $_ 'Prepared'
            @(@(Get-UagProp $prep 'Fills') | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'Key') -eq 'source' -and [string](Get-UagProp $_ 'Origin') -like 'the OVA question*' }).Count -gt 0
        })
        if ($rows.Count -gt 0 -and $fromAnswer.Count -eq $rows.Count) { $p['OvaPath'] = [string]$answers.OvaPath; $added.Add('-OvaPath') }
        else {
            $still.Add('the OVA')
            $own = @($rows | Where-Object { $_ -notin $fromAnswer } | ForEach-Object { [string](Get-UagProp $_ 'Name') } | Where-Object { $_ })
            $notes.Add("-OvaPath is not in the line: the OVA answered serves only the rows without a source of their own ($(@($fromAnswer | ForEach-Object { [string](Get-UagProp $_ 'Name') }) -join ', ')), and -OvaPath would replace the source of every row$(if ($own.Count -gt 0) { ", the rows with a source of their own included ($($own -join ', '))" }). A repeat of the line asks the OVA question again.")
        }
    }
    if ($answers.ContainsKey('VCenter') -and [string]$answers.VCenter -and -not (& $has 'VCenter')) {
        $va = Resolve-UagVCenterAddress -Text ([string]$answers.VCenter)
        if ($va.Ok -and [string]$va.Address) { $p['VCenter'] = [string]$va.Address; $added.Add('-VCenter') }
    }
    if ($answers.ContainsKey('Intelligence') -and $answers.Intelligence -and $answers.Intelligence.Count -gt 0 -and -not (& $has 'IntelligenceCredentials') -and -not (& $has 'NoIntelligence')) {
        $files = Get-UagManifestIntelligence -Given $null -Context $Context
        $declined = @(foreach ($id in @($answers.Intelligence.Keys)) {
            $e = $answers.Intelligence[$id]
            $file = if ($e -is [System.Collections.IDictionary]) { [string]$e['File'] } else { [string](Get-UagProp $e 'File') }
            if (-not $file) { if ($e -is [System.Collections.IDictionary] -and $e['Name']) { [string]$e['Name'] } else { [string]$id } }
        })
        if ($files.Count -gt 0) { $p['IntelligenceCredentials'] = $files; $added.Add('-IntelligenceCredentials') }
        if ($declined.Count -gt 0) {
            $p['NoIntelligence'] = $true; $added.Add('-NoIntelligence')
            if ($files.Count -gt 0) { $notes.Add("-IntelligenceCredentials names the files answered ($(@($files.Keys) -join ', ')); -NoIntelligence leaves out the sections of the names answered no ($($declined -join ', ')), as the answers did.") }
        }
    }
    # A yes at the one re-wrap question of the run (the IdP metadata repair offer, section F2) is
    # the switch of a repeat: the line carries -RepairIdpMetadata.
    if ($answers.ContainsKey('RepairIdpMetadata') -and $answers.RepairIdpMetadata -and -not (& $has 'RepairIdpMetadata')) {
        $p['RepairIdpMetadata'] = $true; $added.Add('-RepairIdpMetadata')
    }
    $placed = [bool]($answers.ContainsKey('Placement') -and $answers.Placement -and $answers.Placement.Count -gt 0)
    if ($placed) {
        $still.Add('the placement')
        $notes.Add('The placement answers fill the prepared INI and have no parameter: a repeat of this line asks them again, unless the INI holds the keys.')
    }
    if ($answers.ContainsKey('DatacenterFolder') -and $answers.DatacenterFolder -and $answers.DatacenterFolder.Count -gt 0 -and -not (& $has 'DatacenterFolder')) {
        $still.Add('the folder above each datacenter')
    }
    return [pscustomobject]@{ Parameters = $p; Added = @($added); PlacementAnswered = $placed; StillAsked = @($still); Notes = @($notes) }
}

function Read-UagRunNow {
    # The question after the dry run of a full walk. Only the whole word yes
    # continues into the work of the same process (the confirmation phrase
    # follows as always); anything else, and no answer at all, ends the run
    # as a dry run. Returns $true or $false; never throws.
    return [bool](Read-UiYesNo -Prompt 'Run it now?' -Explicit)
}

# ---- W5. The values of 0.10.0, checked before any row is read ---------------
# The refusal of an -OvaPath URL with a user name or a password before its
# host, in one wording wherever the value is judged (main judges it before a
# guided run echoes its command line, in every mode); the value itself is
# never repeated.
$script:UagOvaUrlSecretText = '-OvaPath: the URL carries a user name or a password before its host. The value is written to the prepared INI, the manifest and the plan, so it must hold no secret: use a URL without one, or a local file.'

function Resolve-UagOvaPath {
    # -OvaPath (or the OVA answer of the walk) as the value of [General]
    # source: an http(s) URL as typed (OVF Tool reads it inside the child;
    # this script never fetches it), or the full path of an existing file,
    # resolved from the current location. A URL with a password inside is
    # refused: the value is written to the prepared INI, the manifest and the
    # plan, and no secret may rest there. Throws with a plain reason.
    param([Parameter(Mandatory)][string]$Value)
    $v = $Value.Trim().Trim('"').Trim("'").Trim()
    # A locator of any scheme with a user name or a password before its host: refused first, and never repeated.
    if (Test-UagUrlUserInfo -Text $v) { throw $script:UagOvaUrlSecretText }
    if ($v -match '^(?i)https?://') {
        if ($v -notmatch '^(?i)https?://[^\s/?#]+\S*$') { throw "-OvaPath '$v' is not a usable URL (http:// or https:// followed by a host name)." }
        return $v
    }
    if ($v -match '^[A-Za-z][A-Za-z0-9+.-]+://') { throw "-OvaPath '$v': a file or an http(s) URL is accepted, no other locator." }
    $r = Resolve-UiPathAnswer -Text $v -Kind File -MustExist
    if (-not $r.Ok) { throw "-OvaPath: $($r.Problem)" }
    return [string]$r.Path
}

function Resolve-UagIntelligenceCredentials {
    # -IntelligenceCredentials checked: every key the name of a Workspace ONE
    # Intelligence settings entry, every value the path of an existing file,
    # resolved from the current location. Only the paths travel: no file is
    # opened here. Returns an ordered table of name and full path (empty for
    # no table). Throws with a plain reason.
    param([AllowNull()][System.Collections.IDictionary]$Table)
    $out = [ordered]@{}
    if ($null -eq $Table) { return $out }
    foreach ($k in @($Table.Keys)) {
        $name = ([string]$k).Trim()
        $v = $Table[$k]
        if (-not $name) { throw '-IntelligenceCredentials: a key is empty; each key is the name of a Workspace ONE Intelligence settings entry of the INI.' }
        if ($v -is [IO.FileSystemInfo]) { $v = $v.FullName }
        if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { throw "-IntelligenceCredentials['$name'] must be the path of the credentials file, as text." }
        $r = Resolve-UiPathAnswer -Text ([string]$v).Trim() -Kind File -MustExist
        if (-not $r.Ok) { throw "-IntelligenceCredentials['$name']: $($r.Problem)" }
        $out[$name] = [string]$r.Path
    }
    return $out
}

function Get-UagManifestIntelligence {
    # The Workspace ONE Intelligence credentials files of a run, for its
    # manifest (0.10.1): the -IntelligenceCredentials
    # table, then each file answered at the credentials question of the dry
    # run under the settings name it was asked for. Name and path only: the
    # files are never opened. Returns an ordered table (empty for none).
    param([AllowNull()][System.Collections.IDictionary]$Given, [AllowNull()][hashtable]$Context)
    $out = [ordered]@{}
    if ($null -ne $Given) { foreach ($k in @($Given.Keys)) { $out[[string]$k] = [string]$Given[$k] } }
    if ($null -ne $Context -and $Context.ContainsKey('Answers') -and $Context.Answers -and $Context.Answers.ContainsKey('Intelligence')) {
        $a = $Context.Answers.Intelligence
        foreach ($id in @($a.Keys)) {
            $e = $a[$id]
            $file = if ($e -is [System.Collections.IDictionary]) { [string]$e['File'] } else { [string](Get-UagProp $e 'File') }
            $nm = if ($e -is [System.Collections.IDictionary] -and $e['Name']) { [string]$e['Name'] } else { [string]$id }
            if (-not $file) { continue }
            $known = $false
            foreach ($k in @($out.Keys)) { if ([string]$k -ieq $nm) { $known = $true } }
            if (-not $known) { $out[$nm] = $file }
        }
    }
    return $out
}

# ---- W6. The parameters a resume takes back from its run (0.10.1) -----------
# A resumed run is the run it continues: every parameter its manifest
# recorded comes back unless the resume gives it again (0.10.1; before, most switches were lost, and an Import resume without
# -ClearQuiesceMode quiesced an appliance). One table, one entry per
# parameter: N the name, K the kind (Switch: back when recorded on; Text:
# back when not empty; Int: back when a whole number at or above Min; List:
# back when it holds an item), M the modes it belongs to ('*' for every
# mode). Group: the entries of one group come back only when the resume
# gives none of them (the two sources of an import). Values: the only texts
# taken. Path: a text taken only when it names an existing file on this
# machine (a resolved path recorded on another computer is not). Three
# parameters keep their own rules in main and are not listed here: the
# Workspace ONE Intelligence table, -ThrottleLimit and -ChildTimeoutMinutes
# of Deploy and Cycle (with the flags saying whether they were given), and
# -ForcePowerOff of a run folder older than 0.10.0. Credentials, passwords,
# -Apply, -Force and -NoGuide never come back: they are given again on
# every resume (a resume on a console may answer the questions its run had
# nobody for, and each run is confirmed on its own). Folder: a text taken
# only when it names an existing folder on this machine. Unless: the names
# whose presence on the resume's command line keeps the entry from coming
# back (a password given again wins over the vault name of the run).
# 0.11.6: the sheet, the output folder, -AllowNewest and the names
# of the vault secrets come back too; a name is no secret, and the secret
# itself never enters the manifest.
$script:UagResumeParameters = @(
    @{ N = 'Only'; K = 'List'; M = '*' }
    @{ N = 'Environment'; K = 'List'; M = '*' }
    @{ N = 'TimeoutSec'; K = 'Int'; M = '*'; Min = 5 }
    @{ N = 'SkipCertificateCheck'; K = 'Switch'; M = '*' }
    @{ N = 'AuditLog'; K = 'Text'; M = '*' }
    @{ N = 'ErrorLog'; K = 'Text'; M = '*' }
    @{ N = 'NoConsoleLog'; K = 'Switch'; M = '*' }
    # 0.10.4: the browser of the SAML sign-ins and its profile; the two kinds of profile are one group.
    @{ N = 'Browser'; K = 'Text'; M = '*' }
    @{ N = 'BrowserProfileDir'; K = 'Text'; M = '*'; Group = 'BrowserProfile' }
    @{ N = 'SharedBrowserProfile'; K = 'Switch'; M = '*'; Group = 'BrowserProfile' }
    @{ N = 'FreshBrowserProfile'; K = 'Switch'; M = '*'; Group = 'BrowserProfile' }
    @{ N = 'NoBell'; K = 'Switch'; M = '*' }
    @{ N = 'SignInAnswerMinutes'; K = 'Int'; M = '*'; Min = 0 }
    @{ N = 'ThrottleLimit'; K = 'Int'; M = @('Export', 'Verify'); Min = 1 }
    @{ N = 'NoIni'; K = 'Switch'; M = @('Export') }
    @{ N = 'Redact'; K = 'Switch'; M = @('Export') }
    @{ N = 'AdminUIINI'; K = 'Switch'; M = @('Export') }
    @{ N = 'NoCertificates'; K = 'Switch'; M = @('Export') }
    @{ N = 'NoSamlMetadata'; K = 'Switch'; M = @('Export') }
    @{ N = 'SamlSpHostName'; K = 'Text'; M = @('Export') }
    @{ N = 'IniFolder'; K = 'Text'; M = @('Verify', 'Deploy', 'Cycle') }
    @{ N = 'ExpectRelease'; K = 'Text'; M = @('Verify', 'Deploy', 'Cycle') }
    @{ N = 'VerifyPollSeconds'; K = 'Int'; M = @('Verify', 'Deploy', 'Cycle'); Min = 1 }
    @{ N = 'ServiceWaitMinutes'; K = 'Int'; M = @('Verify', 'Deploy', 'Cycle'); Min = 0 }
    @{ N = 'NoVCenterCheck'; K = 'Switch'; M = @('Verify', 'Deploy', 'Cycle') }
    @{ N = 'VerifyVCenterCertificate'; K = 'Switch'; M = @('Verify', 'Deploy', 'Cycle') }
    @{ N = 'FromRun'; K = 'Text'; M = @('Import'); Group = 'ImportSource' }
    @{ N = 'JsonFolder'; K = 'Text'; M = @('Import'); Group = 'ImportSource' }
    @{ N = 'AllowCrossAppliance'; K = 'Switch'; M = @('Import') }
    @{ N = 'ClearQuiesceMode'; K = 'Switch'; M = @('Import') }
    @{ N = 'AllowAdminSamlChange'; K = 'Switch'; M = @('Import', 'Cycle') }
    @{ N = 'RepairIdpMetadata'; K = 'Switch'; M = @('Export', 'Import', 'Deploy', 'Cycle') }
    @{ N = 'NoSideObjects'; K = 'Switch'; M = @('Import', 'Cycle') }
    @{ N = 'ContinueOnError'; K = 'Switch'; M = @('Import', 'Cycle') }
    @{ N = 'SettleTimeoutMinutes'; K = 'Int'; M = @('Import', 'Cycle'); Min = 0 }
    @{ N = 'SettleStableCount'; K = 'Int'; M = @('Import', 'Cycle'); Min = 1 }
    @{ N = 'SettlePollSeconds'; K = 'Int'; M = @('Import', 'Cycle'); Min = 5 }
    @{ N = 'UagDeployScript'; K = 'Text'; M = @('Deploy', 'Cycle') }
    @{ N = 'PackageRelease'; K = 'Text'; M = @('Deploy', 'Cycle') }
    @{ N = 'OvfToolPath'; K = 'Text'; M = @('Deploy', 'Cycle'); Path = $true }
    @{ N = 'VerifyOva'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'AllowOverwrite'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'AllowAddressInUse'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'AllowPasswordInTarget'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'NoAddressProbe'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'OvfToolPrompts'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'AllowChildPrompts'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'BootTimeoutMinutes'; K = 'Int'; M = @('Deploy', 'Cycle'); Min = 1 }
    @{ N = 'OvaPath'; K = 'Text'; M = @('Deploy', 'Cycle') }
    # 0.11.0: the folder of the baselines, as resolved, and the switch which writes one.
    @{ N = 'BaselineFolder'; K = 'Text'; M = @('Export', 'Deploy', 'Cycle') }
    @{ N = 'SaveBaseline'; K = 'Switch'; M = @('Export') }
    @{ N = 'VCenter'; K = 'Text'; M = @('Deploy', 'Cycle') }
    @{ N = 'DatacenterFolder'; K = 'Text'; M = @('Deploy', 'Cycle') }
    @{ N = 'NoPlacementDiscovery'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'NoIntelligence'; K = 'Switch'; M = @('Deploy', 'Cycle') }
    @{ N = 'ImportAfterDeploy'; K = 'Switch'; M = @('Cycle') }
    @{ N = 'ManualCutover'; K = 'Switch'; M = @('Cycle') }
    # 0.11.2: whether a Deploy puts its appliances into service after their verification. One
    # group: a resume given either switch takes neither back from its run.
    @{ N = 'IntoService'; K = 'Switch'; M = @('Deploy'); Group = 'Service' }
    @{ N = 'StayQuiesced'; K = 'Switch'; M = @('Deploy'); Group = 'Service' }
    @{ N = 'InService'; K = 'Switch'; M = @('Verify') }
    @{ N = 'RetireOld'; K = 'Switch'; M = @('Cycle') }
    @{ N = 'InPlace'; K = 'Switch'; M = @('Cycle') }
    @{ N = 'RenameOld'; K = 'Switch'; M = @('Cycle') }
    @{ N = 'ForcePowerOff'; K = 'Switch'; M = @('Cycle') }
    @{ N = 'OldVmSuffix'; K = 'Text'; M = @('Cycle') }
    @{ N = 'CutoverWaitSeconds'; K = 'Int'; M = @('Cycle', 'Deploy'); Min = 30 }
    @{ N = 'ShutdownWaitSeconds'; K = 'Int'; M = @('Cycle'); Min = 30 }
    @{ N = 'DrainSeconds'; K = 'Int'; M = @('Cycle'); Min = 0 }
    @{ N = 'TailOrder'; K = 'Text'; M = @('Cycle'); Values = @('Seq', 'Finish') }
    # 0.11.6. The output folder only where a resume reads it (the newest export of a
    # row with no baseline, Resolve-UagRowSource); a resume writes into its own run folder.
    # Deploy ignores -SecretName (it signs in with the admin of the deployment).
    @{ N = 'WorksheetName'; K = 'Text'; M = '*' }
    @{ N = 'OutputRoot'; K = 'Text'; M = @('Deploy', 'Cycle'); Folder = $true }
    @{ N = 'AllowNewest'; K = 'Switch'; M = @('Import') }
    @{ N = 'SecretName'; K = 'Text'; M = @('Export', 'Verify', 'Import', 'Cycle'); Unless = @('Credential') }
    @{ N = 'RootSecretName'; K = 'Text'; M = @('Deploy', 'Cycle'); Unless = @('RootPassword') }
    @{ N = 'AdminSecretName'; K = 'Text'; M = @('Deploy', 'Cycle'); Unless = @('AdminPassword') }
    # 0.11.9: a resume shows the names of the vault secrets as its run did.
    @{ N = 'ShowSecretNames'; K = 'Switch'; M = '*' }
)
# 0.11.9: the parameters holding the name of one vault secret (a text); the
# table of -AdminUserSecretName holds one per user. Their values print through
# Format-UagSecretName.
$script:UagVaultNameParameters = @('SecretName', 'RootSecretName', 'AdminSecretName')

function Get-UagResumeRestore {
    # The values a resume takes back from the parameters its manifest
    # recorded (-Recorded, the manifest's parameters object), by the table
    # $script:UagResumeParameters: the entries of -Mode, not in -Bound (the
    # names given on the resume's command line), each value as its kind
    # reads it. -Current holds the value in effect per name (the default of
    # an unbound parameter): a recorded value equal to it changes nothing
    # and is left out. Returns one object per value coming back: Name, Value
    # (a switch as [switch], a list as [string[]]) and Shown (the parameter
    # with its value as a command line writes it, for the resume's note; a
    # URL with its user information hidden). Pure: nothing is set here.
    param([Parameter(Mandatory)][string]$Mode, [AllowNull()][object]$Recorded, [AllowEmptyCollection()][string[]]$Bound = @(), [hashtable]$Current = @{})
    $out = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Recorded) { return @() }
    $given = @{}
    foreach ($b in @($Bound)) { if ($b) { $given[([string]$b).TrimStart('-').ToLowerInvariant()] = $true } }
    $groupsGiven = @{}
    foreach ($e in $script:UagResumeParameters) { if ($e.ContainsKey('Group') -and $given.ContainsKey($e.N.ToLowerInvariant())) { $groupsGiven[$e.Group] = $true } }
    foreach ($e in $script:UagResumeParameters) {
        $n = [string]$e.N
        if ($e.M -ne '*' -and $Mode -notin @($e.M)) { continue }
        if ($given.ContainsKey($n.ToLowerInvariant())) { continue }
        if ($e.ContainsKey('Group') -and $groupsGiven.ContainsKey($e.Group)) { continue }
        if ($e.ContainsKey('Unless') -and @(@($e.Unless) | Where-Object { $given.ContainsKey(([string]$_).ToLowerInvariant()) }).Count -gt 0) { continue }
        $prop = $Recorded.PSObject.Properties[$n]
        if ($null -eq $prop) { continue }
        $v = $prop.Value
        $val = $null; $shown = ''; $same = $false
        $cur = if ($Current.ContainsKey($n)) { $Current[$n] } else { $null }
        if ($e.K -eq 'Switch') {
            if (-not [bool]$v) { continue }
            $val = [switch]$true; $shown = "-$n"; $same = [bool]$cur
        } elseif ($e.K -eq 'Text') {
            $t = [string]$v
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            if ($e.ContainsKey('Values') -and $t -notin @($e.Values)) { continue }
            if ($e.ContainsKey('Path') -and -not (Test-Path -LiteralPath $t -PathType Leaf)) { continue }
            if ($e.ContainsKey('Folder') -and -not (Test-Path -LiteralPath $t -PathType Container)) { continue }
            $val = $t; $same = ([string]$cur -ceq $t)
            # 0.11.9: the name of a vault secret is hidden in the note of the resume, always through
            # Format-UagSecretName, so a name shown is in single quotes as in every sentence, and only once the vault
            # has read its secret.
            $shown = if ($n -in $script:UagVaultNameParameters) { "-$n $(Format-UagSecretName -Name $t)" }
                     else { "-$n $(ConvertTo-UagGuideArgument -Text (Hide-UagUrlUserInfo $t -Value))" }
        } elseif ($e.K -eq 'Int') {
            if ($null -eq $v -or ([string]$v) -notmatch '^-?\d{1,9}$') { continue }
            $i = [int]$v
            if ($e.ContainsKey('Min') -and $i -lt [int]$e.Min) { continue }
            $val = $i; $shown = "-$n $i"; $same = ($null -ne $cur -and ([string]$cur) -match '^-?\d{1,9}$' -and [int]$cur -eq $i)
        } else {
            $l = @(@($v) | Where-Object { $null -ne $_ -and [string]$_ } | ForEach-Object { [string]$_ })
            if ($l.Count -eq 0) { continue }
            $val = [string[]]$l; $shown = "-$n $(($l | ForEach-Object { ConvertTo-UagGuideArgument -Text $_ }) -join ',')"
            $same = ((@($cur | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join "`n") -ceq ($l -join "`n"))
        }
        if ($same) { continue }
        $out.Add([pscustomobject]@{ Name = $n; Value = $val; Shown = $shown })
    }
    return @($out)
}

# ---- W7. The settings file (0.11.8) ------------------------------------------
# A JSON file of defaults for the parameters a fleet keeps from run to run
# (paths, numbers, plain texts and the NAMES of vault secrets only). The
# default file is uad-settings.json next to the script, read only when
# present; -SettingsFile names another, -NoSettingsFile reads none. The keys
# are the names of the parameters; one table lists every key a file may hold
# and its kind: Path (a text; a relative path resolves from the folder of the
# file, ~ is the home folder), Text, Int (a whole number; the range of the
# parameter applies when main sets it), SecretName (the name of a vault
# secret, never a secret) and SecretTable (the object of -AdminUserSecretName,
# a user name and a secret name per entry). No switch is a key, so a file
# never turns -Apply, -Force or an -Allow* switch on.
$script:UagSettingsKeys = [ordered]@{
    Workbook = 'Path'; WorksheetName = 'Text'; OutputRoot = 'Path'; IniFolder = 'Path'; UagDeployScript = 'Path'; OvaPath = 'Path'
    BaselineFolder = 'Path'; OvfToolPath = 'Path'; AuditLog = 'Path'; ErrorLog = 'Path'; Browser = 'Text'; BrowserProfileDir = 'Path'
    VCenter = 'Text'
    ThrottleLimit = 'Int'; TimeoutSec = 'Int'; ChildTimeoutMinutes = 'Int'; BootTimeoutMinutes = 'Int'; ShutdownWaitSeconds = 'Int'; DrainSeconds = 'Int'
    CutoverWaitSeconds = 'Int'; ServiceWaitMinutes = 'Int'; VerifyPollSeconds = 'Int'; SignInAnswerMinutes = 'Int'
    SettleTimeoutMinutes = 'Int'; SettleStableCount = 'Int'; SettlePollSeconds = 'Int'
    SecretName = 'SecretName'; RootSecretName = 'SecretName'; AdminSecretName = 'SecretName'; AdminUserSecretName = 'SecretTable'
}
$script:UagSettingsSecretKeyRegex = '(?i)(password|passphrase|pwd|token|secret|credential)'

function Read-UagSettingsFile {
    # One settings file read and judged (W7). Returns an ordered map of the
    # parameter names and their values (a Path resolved; an Int as [int]; the
    # SecretTable as a hashtable). Throws, naming the file and the key and
    # never a value, on: a file which is no JSON object, an unknown key, a
    # key naming a password, a secret, a token or a credential (other than
    # the keys of vault secret NAMES; its value is registered with the mask),
    # a switch-like value (true or false), a value of the wrong kind, an
    # empty text. Nothing is set here.
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $dir = Split-Path -Parent $full
    $text = ''
    try { $text = [IO.File]::ReadAllText($full, [Text.UTF8Encoding]::new($false)) } catch { throw "the settings file $full cannot be read: $($_.Exception.Message)" }
    $obj = $null
    try { $obj = $text | ConvertFrom-Json -ErrorAction Stop } catch { throw "the settings file $full is not JSON: $(([string]$_.Exception.Message).Split("`n")[0])" }
    if ($obj -isnot [pscustomobject]) { throw "the settings file $full holds no JSON object: write it as { ""Key"": value, ... }" }
    $out = [ordered]@{}
    foreach ($prop in @($obj.PSObject.Properties)) {
        $k = [string]$prop.Name; $v = $prop.Value
        $known = @($script:UagSettingsKeys.Keys | Where-Object { [string]$_ -ieq $k } | Select-Object -First 1)
        $kind = if ($known.Count -gt 0) { [string]$script:UagSettingsKeys[$known[0]] } else { '' }
        if ($kind -notin @('SecretName', 'SecretTable') -and $k -match $script:UagSettingsSecretKeyRegex) {
            if ($v -is [string] -and $v) { Register-Secret $v }
            throw "the settings file $full holds the key '$k', which names a password, a secret, a token or a credential (its value is not shown). A settings file holds no secret: only the NAMES of vault secrets (SecretName, RootSecretName, AdminSecretName, AdminUserSecretName). Remove the key; the script asks for a password, or reads it from the vault."
        }
        if (-not $kind) { throw "the settings file $full holds the unknown key '$k'. The keys it may hold: $(@($script:UagSettingsKeys.Keys) -join ', ')." }
        $name = [string]$known[0]
        $bad = "the settings file $full gives '$name' a value of the wrong kind"
        switch ($kind) {
            'Int' {
                if ($v -is [bool] -or -not ($v -is [int] -or $v -is [long]) -or [long]$v -gt [int]::MaxValue -or [long]$v -lt [int]::MinValue) { throw "${bad}: a whole number is expected." }
                $out[$name] = [int]$v
            }
            'SecretTable' {
                if ($v -isnot [pscustomobject]) { throw "${bad}: an object is expected, { ""<user>"": ""<vault secret name>"" }." }
                $t = @{}
                foreach ($e in @($v.PSObject.Properties)) {
                    if ($e.Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$e.Value) -or [string]::IsNullOrWhiteSpace([string]$e.Name)) { throw "${bad}: the entry '$($e.Name)' is not the name of a vault secret." }
                    $t[[string]$e.Name] = [string]$e.Value
                }
                $out[$name] = $t
            }
            default {
                if ($v -isnot [string]) { throw "${bad}: a text is expected$(if ($v -is [bool]) { ' (a switch is never a key of the file)' })." }
                if ([string]::IsNullOrWhiteSpace($v)) { throw "the settings file $full gives '$name' an empty value; remove the key to keep the default." }
                if ($v -match '[\x00-\x1F]') { throw "the settings file $full gives '$name' a value holding a line break or a control character." }
                $val = $v.Trim()
                if ($kind -eq 'Path' -and $val -notmatch '^(?i)https?://') {
                    if ($val -eq '~') { $val = $HOME }
                    elseif ($val.StartsWith('~/') -or $val.StartsWith('~\')) { $val = Join-Path $HOME $val.Substring(2) }
                    elseif (-not [IO.Path]::IsPathRooted($val)) { $val = [IO.Path]::GetFullPath((Join-Path $dir $val)) }
                }
                $out[$name] = $val
            }
        }
    }
    return $out
}

function Resolve-UagSettingsPath {
    # Which settings file a run reads (W7): '' for none. -Given: the path of
    # -SettingsFile (a file missing is an error); -NoSettingsFile: none;
    # -Recorded: on a resume, what its manifest records ($null when the
    # manifest records nothing, a run folder written before 0.11.8; '' when
    # the run read none); else the default, uad-settings.json next to the
    # script, when it is there. A recorded file no longer found is read as
    # none, with the reason in Note. Returns Path and Note.
    param([string]$Given, [switch]$NoSettingsFile, [AllowNull()][object]$Recorded, [string]$ScriptPath)
    if ($Given -and $NoSettingsFile) { throw '-SettingsFile and -NoSettingsFile exclude each other: read one settings file, or none.' }
    if ($NoSettingsFile) { return [pscustomobject]@{ Path = ''; Note = '' } }
    if ($Given) {
        $g = Resolve-UagUserPath -Path $Given
        if (-not (Test-Path -LiteralPath $g -PathType Leaf)) { throw "-SettingsFile: file not found: $g" }
        return [pscustomobject]@{ Path = [string]$g; Note = '' }
    }
    if ($null -ne $Recorded) {
        $r = [string]$Recorded
        if (-not $r) { return [pscustomobject]@{ Path = ''; Note = '' } }
        if (Test-Path -LiteralPath $r -PathType Leaf) { return [pscustomobject]@{ Path = $r; Note = '' } }
        return [pscustomobject]@{ Path = ''; Note = "the settings file the run being resumed read ($r) is not found; this resume reads none (give -SettingsFile to read another)" }
    }
    if ($ScriptPath) {
        $d = Join-Path (Split-Path -Parent $ScriptPath) 'uad-settings.json'
        if (Test-Path -LiteralPath $d -PathType Leaf) { return [pscustomobject]@{ Path = [string]$d; Note = '' } }
    }
    return [pscustomobject]@{ Path = ''; Note = '' }
}

function Get-UagSettingsNotTakenText {
    # The note of a resume whose run folder
    # is not restricted to the current user (Test-UagFolderOwnerOnly), so the
    # settings file its manifest records is not read again, in the words of
    # Get-UagVaultNotTakenText. The path is not repeated: such a manifest is
    # not trusted. Pure.
    return 'the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read), so the settings file its manifest records is not read again: whoever can write a run folder could point it at a file naming other secrets of this vault. Give -SettingsFile on this resume to read a settings file; else the resume reads uad-settings.json next to the script when it is there, as a fresh run does'
}

function Format-UagSettingsValue {
    # One value of the settings file as the plan shows it: a URL with its
    # user information hidden. The name of
    # a vault secret (-Key of the kind SecretName or SecretTable) is not
    # shown, since a name never read may be a password typed into the file.
    # 0.11.9: the placeholder of every vault name (Format-UagSecretName), the
    # name itself with -ShowSecretNames; the table of -AdminUserSecretName
    # shows its users and a placeholder per secret name.
    param($Value, [string]$Key = '')
    $kind = if ($Key -and $script:UagSettingsKeys.Contains($Key)) { [string]$script:UagSettingsKeys[$Key] } else { '' }
    if ($kind -eq 'SecretTable' -or $Value -is [System.Collections.IDictionary]) { return "the vault secrets of the users: $(Format-UagSecretNameTable -Table $Value)" }
    if ($kind -eq 'SecretName') { return "the vault secret $(Format-UagSecretName -Name ([string]$Value))" }
    return (Hide-UagUrlUserInfo ([string]$Value) -Value)
}

function Test-UagOldVmSuffix {
    # -OldVmSuffix judged before the run. Returns '' when it can be used, else
    # the reason in a few words. The rename is confirmed by reading the name
    # back and comparing it as written, and vCenter stores '/', '\' and '%'
    # of a name in an escaped form, so these three are refused (the escaping
    # is not yet proven: docs/NOT-YET-PROVEN.md). The length of the whole
    # name is judged per row by the vCenter lookup.
    param([AllowNull()][AllowEmptyString()][string]$Suffix)
    if ([string]::IsNullOrWhiteSpace($Suffix)) { return 'it is empty, so the old VM would keep its name' }
    if ($Suffix -match '[\x00-\x1F\x7F]') { return 'it holds a line break or a control character' }
    if ($Suffix -match '[/\\%]') { return 'it holds a slash, a backslash or a percent sign, which vCenter stores in another form, so the new name could not be read back as written' }
    if ($Suffix -cne $Suffix.Trim()) { return 'it starts or ends with a space' }
    if ($Suffix.Length -gt 40) { return "it has $($Suffix.Length) characters; 40 is the most" }
    return ''
}
