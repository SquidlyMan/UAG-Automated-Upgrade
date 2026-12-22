# Test support for the UAG Automation offline suite. Nothing here reaches a
# network: every web cmdlet the script calls is replaced by a stub.
Set-StrictMode -Version 3.0

# The suite reads the console text the script prints. On a real terminal the
# script colors every line (ANSI codes inside the text the assertions match),
# so the tests run with OMNISSA_UI_COLOR=0, which turns the colors off
# (Initialize-UiStyle; NO_COLOR is not read since 0.8.16) and which every
# child process inherits.
$env:OMNISSA_UI_COLOR = '0'

$script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..' '..')).ProviderPath
$script:FixtureRoot = Join-Path $script:RepoRoot 'tests' 'fixtures'

# The network probe (0.11.7). A test path which
# reaches a web cmdlet no stub replaced is a defect of the test: the request
# would leave the computer, and the test may pass only because the request
# fails. With UAG_TEST_NET_PROBE naming a file, a run of a test file defines
# the two web cmdlets as global functions: PowerShell finds a function of a
# test first and these two only where a test defined none, so they stand
# exactly where the real cmdlets would be called. Each call is written to the
# file (the cmdlet, the address, the line of the test file) and fails; nothing
# is sent. Since 0.11.22 the scripts a test starts in a process of their own
# (Invoke-ScriptInChild, Invoke-ScriptOnConsole) get the same two functions,
# below the stubs of their prelude. What the probe does not see: a parallel
# runspace of such a script, which starts without them (hence -ThrottleLimit 1
# in the tests), and a call which ends at the offline default below, which
# fails the call and counts it. Not for the tests which call a loopback
# stand-in with the real cmdlets on purpose (tests/UAD.Fix0104.*.Tests.ps1):
# their calls would be listed and fail.
# The offline default of a test file (0.11.7):
# dot-sourced in the BeforeAll of a file, right after the functions of the
# script (. $script:OfflineDefault), it defines the two web cmdlets as stubs
# which fail, so a path of the script no test of the file answers with a stub
# of its own ends there and never at a real web cmdlet. A Describe or a test
# which needs answers defines its own stub over it. OfflineWebCalls counts the
# calls which ended at the default.
$script:OfflineWebCalls = 0
$script:OfflineDefault = {
    function Invoke-WebRequest { $script:OfflineWebCalls++; throw 'STUB: no network in this test' }
    function Invoke-RestMethod { $script:OfflineWebCalls++; throw 'STUB: no network in this test' }
}

$script:NetProbeText = ''
if ($env:UAG_TEST_NET_PROBE) {
    $script:NetProbeText = @'
function global:Write-UagNetProbe {
    param([string]$Cmdlet, $Uri)
    $at = @(Get-PSCallStack | Where-Object { [string]$_.ScriptName -like '*.Tests.ps1' } | Select-Object -First 1 | ForEach-Object { "$(Split-Path -Leaf $_.ScriptName):$($_.ScriptLineNumber)" })
    if ($at.Count -eq 0) { $at = @("a script of $($env:UAG_TEST_NET_PROBE_AT)") }
    [IO.File]::AppendAllText($env:UAG_TEST_NET_PROBE, "$Cmdlet $Uri at $($at -join '')`n")
    throw 'PROBE: no network in this test (UAG_TEST_NET_PROBE)'
}
function global:Invoke-WebRequest { param($Uri) Write-UagNetProbe -Cmdlet 'Invoke-WebRequest' -Uri $Uri }
function global:Invoke-RestMethod { param($Uri) Write-UagNetProbe -Cmdlet 'Invoke-RestMethod' -Uri $Uri }

'@
    . ([scriptblock]::Create($script:NetProbeText))
}

function Set-NetProbeSource {
    # The test file which starts a script, for the lines the probe writes in the script's process.
    if (-not $env:UAG_TEST_NET_PROBE) { return }
    $env:UAG_TEST_NET_PROBE_AT = (@(Get-PSCallStack | Where-Object { [string]$_.ScriptName -like '*.Tests.ps1' } | Select-Object -First 1 | ForEach-Object { "$(Split-Path -Leaf $_.ScriptName):$($_.ScriptLineNumber)" }) -join '')
}

# The scripts of the suite are started where they lie, and a settings file next
# to the script changes the defaults of every run: the tests would then judge
# the settings of the computer.
if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'uad-settings.json')) {
    throw "the offline tests need a folder without uad-settings.json next to UAG-Automated-Deploy.ps1: move $(Join-Path $script:RepoRoot 'uad-settings.json') away, or run the tests in another copy"
}

function Get-ScriptFunctionText {
    # The text of every function definition plus every top-level $script:
    # assignment of a script file, so the functions can be loaded into a test
    # scope without running the script's main body.
    param([Parameter(Mandatory)][string]$Path)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "parse errors in ${Path}: $($errors[0].Message)" }
    # Everything before the main entry point (Initialize-UiStyle is its first
    # statement): the function definitions and the $script: tables.
    $mainLine = [int]::MaxValue
    foreach ($st in $ast.EndBlock.Statements) {
        if ($st.Extent.Text -match '^\s*Initialize-UiStyle\b') { $mainLine = $st.Extent.StartLineNumber; break }
    }
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($st in $ast.EndBlock.Statements) {
        if ($st.Extent.StartLineNumber -ge $mainLine) { break }
        if ($st -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $parts.Add($st.Extent.Text); continue }
        if ($st -is [System.Management.Automation.Language.AssignmentStatementAst] -and $st.Left.Extent.Text -like '$script:*') { $parts.Add($st.Extent.Text) }
    }
    return ($parts -join "`n`n")
}

function Get-ScriptFunctionScriptBlock {
    param([Parameter(Mandatory)][string]$Path)
    return [scriptblock]::Create((Get-ScriptFunctionText -Path $Path))
}

function Get-SharedBlockText {
    # The text between the shared-block markers of a script.
    param([Parameter(Mandatory)][string]$Path)
    $text = [IO.File]::ReadAllText($Path)
    $start = $text.IndexOf('# region Shared block')
    $end = $text.IndexOf('# endregion Shared block')
    if ($start -lt 0 -or $end -lt 0) { throw "no shared block markers in $Path" }
    return $text.Substring($start, $end - $start)
}

function Get-PsmFunctionScriptBlock {
    # One function of Omnissa's uagdeploy.psm1 as a script block (the module
    # itself is never imported).
    param([Parameter(Mandatory)][string]$Name)
    $path = Join-Path $script:RepoRoot 'Reference' 'uagdeploy-2609' 'uagdeploy.psm1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $Name }, $false)
    if (-not $fn) { throw "function $Name not found in $path" }
    return [scriptblock]::Create($fn.Extent.Text)
}

function New-StubResponse {
    param([int]$StatusCode = 200, [string]$ContentType = 'application/json', [string]$Content = '')
    return [pscustomobject]@{ StatusCode = $StatusCode; Headers = @{ 'Content-Type' = @($ContentType) }; Content = $Content }
}

function New-StubHttpError {
    # The exception Invoke-WebRequest throws for a non-2xx answer in
    # PowerShell 7 (HttpResponseException with the response attached).
    param([int]$StatusCode, [string]$Location = '', [string]$Body = '')
    $msg = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$StatusCode)
    if ($Location) { $msg.Headers.Location = [uri]$Location }
    $ex = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $StatusCode", $msg)
    $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
    if ($Body) { $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body) }
    return $rec
}

function Get-FixturePath { param([string]$Relative) return (Join-Path $script:FixtureRoot $Relative) }

function Get-FixtureText { param([string]$Relative) return [IO.File]::ReadAllText((Get-FixturePath $Relative)) }

function Resolve-TestRealPath {
    # 0.11.20: a folder with every link on its way followed. On macOS the
    # temporary folder (/var/folders/...) sits behind the link /var, so a
    # child process started there sees /private/var/folders/..., and the
    # script prints the paths it derives from its location in this form.
    # Resolve-Path keeps the link. On Windows the path of Resolve-Path.
    param([Parameter(Mandatory)][string]$Path)
    if ($IsWindows) { return (Resolve-Path -LiteralPath $Path).ProviderPath }
    Push-Location -LiteralPath $Path
    try { return [string](& /bin/pwd -P) } finally { Pop-Location }
}

function Protect-TestRunFolder {
    # A copied run folder closed to every other account, as the script leaves
    # one of its own (Protect-RunFolder): a resume takes the values naming a
    # program or a host back from such a folder alone (0.11.22).
    param([Parameter(Mandatory)][string]$Path)
    if (-not $IsWindows) { & chmod 700 $Path; return }
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new([System.Security.Principal.WindowsIdentity]::GetCurrent().User,
            [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
            [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow))
    [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]::new($Path), $acl)
}

function Invoke-ScriptInChild {
    # Runs a script in a fresh pwsh with a stub prelude (global functions
    # shadow the web cmdlets). Returns Output, ExitCode.
    param([Parameter(Mandatory)][string]$Script, [string]$Prelude = '', [string]$Arguments = '', [string]$WorkingDirectory)
    $scriptPath = Join-Path $script:RepoRoot $Script
    Set-NetProbeSource
    $cmd = "$($script:NetProbeText)$Prelude`n& '$scriptPath' $Arguments; exit `$LASTEXITCODE"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("uagtest-" + [guid]::NewGuid().ToString('n') + '.ps1')
    [IO.File]::WriteAllText($tmp, $cmd, [Text.UTF8Encoding]::new($false))
    try {
        $wd = if ($WorkingDirectory) { $WorkingDirectory } else { $script:RepoRoot }
        Push-Location -LiteralPath $wd
        try {
            # An empty pipeline input redirects the child's stdin: the script then
            # sees no console (Test-UiInteractive) and refuses instead of prompting,
            # as it does under a scheduler. On a real terminal the child would
            # otherwise inherit the keyboard and wait at Read-Host for ever.
            $out = '' | & pwsh -NoLogo -NoProfile -File $tmp 2>&1 | ForEach-Object { "$_" }
            $code = $LASTEXITCODE
        } finally { Pop-Location }
        if ($env:UAG_TEST_DEBUG_DIR) {
            # Debugging aid: every child's console output, numbered, in the
            # folder named by UAG_TEST_DEBUG_DIR (never a secret: the stubs
            # mask as the script does; check before sharing a file).
            $null = New-Item -ItemType Directory -Path $env:UAG_TEST_DEBUG_DIR -Force
            $script:ChildRunCount = 1 + $(if (Test-Path variable:script:ChildRunCount) { $script:ChildRunCount } else { 0 })
            [IO.File]::WriteAllText((Join-Path $env:UAG_TEST_DEBUG_DIR ("child-{0:d3}-{1}.txt" -f $script:ChildRunCount, ($Script -replace '\.ps1$', ''))), "exit $code`nargs: $Arguments`n`n" + ($out -join "`n"))
        }
        return [pscustomobject]@{ Output = ($out -join "`n"); Lines = @($out); ExitCode = $code }
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

# The three functions a copy of the script gets right before its main entry
# (Invoke-ScriptOnConsole): a console is present, the keyboard is a queue of
# answers, the Browse window answers nothing.
$script:ConsoleInject = @'
function Test-UiInteractive { return $true }
function Read-Host {
    param([switch]$AsSecureString)
    if ($global:Answers.Count -eq 0) {
        # The end of the input. A script asking on and on would hang the suite: after 40 empty reads the keyboard throws.
        $global:AnswerEnds = 1 + [int]$global:AnswerEnds
        if ($global:AnswerEnds -gt 40) { throw 'TEST KEYBOARD: the answers ran out and the script keeps asking' }
        Write-Host '<<END>>'; return $null
    }
    $a = $global:Answers.Dequeue()
    if ($a -is [securestring]) { Write-Host '<<secret>>' } else { Write-Host "<<$a>>" }
    return $a
}
function Show-UiBrowseDialog { param($Kind, $Title, $Filter, $StartDir) Write-Host '<<browse>>'; return $null }
'@

function Invoke-ScriptOnConsole {
    # UAG-Automated-Deploy.ps1 with a person at the keyboard (0.10.0, guided
    # input). The script asks only when Test-UiInteractive says a console is
    # there, and a child pwsh of the suite has none; the script defines the
    # function itself, so a stub of the prelude cannot stand in for it. A copy
    # of the assembled script therefore gets three functions right before its
    # main entry: Test-UiInteractive answering yes, Read-Host taking the
    # answers of the test from a queue (an answer 'SECURE:x' is typed as a
    # SecureString; an empty queue is the end of the input) and the Browse
    # window answering nothing. Every answer is echoed as <<answer>> (a
    # password as <<secret>>), so the output reads as the console did; the
    # last line, ANSWERS-LEFT: n, says how many answers were never asked for.
    # The copy keeps the script's file name; -CopyDir is its folder (a new
    # temporary folder when not given). Returns Output, Lines, Flat (the
    # output on one line, every whitespace run one blank) and ExitCode.
    param([string]$Prelude = '', [string]$Arguments = '', [object[]]$Answers = @(), [Parameter(Mandatory)][string]$WorkingDirectory, [string]$CopyDir = '')
    $text = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'UAG-Automated-Deploy.ps1'))
    $marker = 'Initialize-UiStyle -Off:$NoColor'
    $i = $text.LastIndexOf($marker)
    if ($i -lt 0) { throw 'the main entry of UAG-Automated-Deploy.ps1 was not found' }
    $ownDir = (-not $CopyDir)
    if ($ownDir) { $CopyDir = Join-Path ([IO.Path]::GetTempPath()) ("uagtest-console-" + [guid]::NewGuid().ToString('n')) }
    $null = New-Item -ItemType Directory -Path $CopyDir -Force
    $copy = Join-Path $CopyDir 'UAG-Automated-Deploy.ps1'
    [IO.File]::WriteAllText($copy, $text.Substring(0, $i) + $script:ConsoleInject + "`n" + $text.Substring($i), [Text.UTF8Encoding]::new($true))
    $q = "`$global:Answers = [System.Collections.Generic.Queue[object]]::new()`n`$global:AnswerEnds = 0`n"
    foreach ($a in $Answers) {
        if ([string]$a -like 'SECURE:*') { $q += "`$global:Answers.Enqueue((ConvertTo-SecureString '$(([string]$a).Substring(7).Replace("'", "''"))' -AsPlainText -Force))`n" }
        else { $q += "`$global:Answers.Enqueue('$(([string]$a).Replace("'", "''"))')`n" }
    }
    Set-NetProbeSource
    $cmd = "$($script:NetProbeText)$Prelude`n$q`n& '$copy' $Arguments; `$code = `$LASTEXITCODE; Write-Host `"ANSWERS-LEFT: `$(`$global:Answers.Count)`"; exit `$code"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("uagtest-" + [guid]::NewGuid().ToString('n') + '.ps1')
    [IO.File]::WriteAllText($tmp, $cmd, [Text.UTF8Encoding]::new($false))
    try {
        Push-Location -LiteralPath $WorkingDirectory
        try { $out = '' | & pwsh -NoLogo -NoProfile -File $tmp 2>&1 | ForEach-Object { "$_" }; $code = $LASTEXITCODE } finally { Pop-Location }
        if ($env:UAG_TEST_DEBUG_DIR) {
            $null = New-Item -ItemType Directory -Path $env:UAG_TEST_DEBUG_DIR -Force
            $script:ChildRunCount = 1 + $(if (Test-Path variable:script:ChildRunCount) { $script:ChildRunCount } else { 0 })
            [IO.File]::WriteAllText((Join-Path $env:UAG_TEST_DEBUG_DIR ("child-{0:d3}-console.txt" -f $script:ChildRunCount)), "exit $code`nargs: $Arguments`n`n" + ($out -join "`n"))
        }
        return [pscustomobject]@{ Output = ($out -join "`n"); Lines = @($out); ExitCode = $code; Flat = ((($out -join ' ') -replace '\s+', ' ').Trim()) }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        if ($ownDir) { Remove-Item -LiteralPath $CopyDir -Recurse -Force -ErrorAction SilentlyContinue } else { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
    }
}
