
# =============================================================================
#  SECTION B - Workbook and row selection
# =============================================================================
# ---- 3. Files, folders, workbook rows -----------------------------------------
function Write-Utf8File {
    # BOM-less UTF-8: Windows PowerShell 5.1 wrote a BOM, 7 does
    # not; the explicit encoding makes every platform write the same bytes.
    # 0.10.1: a relative path is taken from the PowerShell location, as
    # every cmdlet of the script takes it (ConvertTo-UagIoPath); .NET alone
    # reads it against the process folder, which 'Set-Location' never moves.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    [IO.File]::WriteAllText((ConvertTo-UagIoPath $Path), $Text, [Text.UTF8Encoding]::new($false))
}

function Write-UagRecordFile {
    # A record a resume depends on (a state file, the manifest): written next
    # to its place and moved over it, so a process ended in the middle of the
    # write, or a disk with no room left, leaves the record before or the new
    # one, never an empty or a cut file. A text which cannot be written next to
    # its place is an error, and the record before stays as it is. Only with
    # the new text whole on the disk and its move refused (a program holding the
    # file open, on Windows) is the record written in place; when this fails
    # too, the whole text stays in <file>.part and the error names it.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $target = ConvertTo-UagIoPath $Path
    $part = "$target.part"
    $utf8 = [Text.UTF8Encoding]::new($false)
    try { [IO.File]::WriteAllText($part, $Text, $utf8) } catch {
        $why = $_.Exception.GetBaseException().Message
        try { [IO.File]::Delete($part) } catch { $null = $_ }
        throw "the record $target was not written ($why); $(if ([IO.File]::Exists($target)) { 'the record before stays as it was' } else { 'it does not exist yet' })"
    }
    try { [IO.File]::Move($part, $target, $true) } catch {
        try { [IO.File]::WriteAllText($target, $Text, $utf8) } catch { throw "the record $target was not written ($($_.Exception.GetBaseException().Message)); what it should hold is in $part" }
        try { [IO.File]::Delete($part) } catch { $null = $_ }
    }
}

function Read-Utf8File {
    # Explicit UTF-8 read; a leading BOM is removed so the text can be parsed.
    param([Parameter(Mandatory)][string]$Path)
    $t = [IO.File]::ReadAllText((ConvertTo-UagIoPath $Path), [Text.UTF8Encoding]::new($true))
    return $t.TrimStart([char]0xFEFF)
}

function ConvertTo-UagIoPath {
    # The path a .NET file call gets (0.10.1): a fully qualified path as it
    # is; a relative one made full from the PowerShell location (nothing
    # globbed), so the .NET calls and the cmdlets name the same file.
    param([Parameter(Mandatory)][string]$Path)
    if ([IO.Path]::IsPathFullyQualified($Path)) { return $Path }
    try { return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) } catch { return [IO.Path]::GetFullPath($Path) }
}

function ConvertTo-UagFileToken {
    # One sanitizer for every file and folder name derived from a workbook
    # cell: the characters below become '_', leading/trailing dots and
    # spaces are removed, '.' and '..' are refused. (Not to be mixed up with
    # ConvertTo-SafeFileToken: the lifted Certificate Manager function of this
    # name, with its own token rule for backup file names, keeps the name
    # here so every lifted block stays byte for byte.)
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    $t = ($Value -replace '[\\/:*?"<>|\x00-\x1f]', '_').Trim().Trim('.').Trim()
    if ([string]::IsNullOrWhiteSpace($t)) { throw "The value '$Value' cannot be used as a file or folder name." }
    if ($t -eq '.' -or $t -eq '..') { throw "The value '$Value' cannot be used as a file or folder name." }
    return $t
}

function Test-UagSharePath {
    # $true for a path on a network share. On Windows: \\server\share and
    # //server/share (never \\?\C:\ or \\.\, the long form of a local
    # path), and a drive letter mapped to a share (DriveType Network; an
    # unknown drive is not a share). On macOS and Linux only the backslash
    # form, which no local path there starts with: '//x' is a local path.
    # -OnWindows is the test's handle; a mapped drive is read on Windows only.
    param([Parameter(Mandatory)][string]$Path, [bool]$OnWindows = [bool]$IsWindows)
    if (-not $OnWindows) { return [bool]($Path -match '^\\\\[^\\/?.]') }
    if ($Path -match '^(\\\\|//)[^\\/?.]') { return $true }
    if ($Path -match '^(?:\\\\\?\\)?(?<d>[A-Za-z]):') {
        try { return [bool]([IO.DriveInfo]::new($Matches['d'] + ':').DriveType -eq [IO.DriveType]::Network) } catch { return $false }
    }
    return $false
}

function Protect-RunFolder {
    # Restrict a run folder to the current user. Best effort on
    # every platform; a failure is reported, never hidden.
    # 0.10.1: a folder on a network share (a UNC path, \\server\share or
    # //server/share) is left as the share gives it, with a note: removing
    # the inherited entries there (icacls /inheritance:r) can lock out the
    # other administrators and the service accounts the share grants, and
    # the file server, not this computer, decides who reads the folder.
    param([Parameter(Mandatory)][string]$Path)
    if (Test-UagSharePath -Path $Path) {
        return "the run folder $Path is on a network share (a UNC path or a mapped drive) and is not restricted to the current user: its inherited permissions are kept, since removing them on a share can lock other administrators and the share's service accounts out; the share's own permissions decide who reads the run folder"
    }
    try {
        if ($IsWindows) {
            # 0.11.20: one access list, written whole: protected from the folder above, one entry
            # granting the current user full control. Until 0.11.19 icacls /inheritance:r
            # /grant:r did the work, and on a Windows runner of the CI the folder kept the entries
            # of the temporary folder above it (the system and the Administrators group, made
            # explicit), so Test-UagFolderOwnerOnly called every run folder not restricted and no
            # resume took a vault name back.
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $acl = [System.Security.AccessControl.DirectorySecurity]::new()
            $acl.SetAccessRuleProtection($true, $false)
            $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($me, [System.Security.AccessControl.FileSystemRights]::FullControl,
                    [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit', [System.Security.AccessControl.PropagationFlags]::None,
                    [System.Security.AccessControl.AccessControlType]::Allow))
            [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]::new($Path), $acl)
        } else {
            & chmod 700 $Path
            if ($LASTEXITCODE -ne 0) { return "chmod 700 returned $LASTEXITCODE for $Path" }
        }
        return $null
    } catch {
        return "Could not restrict $Path to the current user: $($_.Exception.Message)"
    }
}

function Test-UagFolderOwnerOnly {
    # 0.11.6: $true only when a folder is, at
    # this moment, restricted to the current user as Protect-RunFolder leaves
    # a run folder: a live check of the folder itself, never a flag stored in
    # it. A resume takes the name of a vault secret back from its manifest
    # only from such a folder: whoever can write a run folder could name
    # another secret of the operator's vault in its manifest, and an
    # unattended resume would read it and send it where the files of the
    # folder point. Never throws; whatever cannot be told is $false.
    # Not restricted: no folder; a folder on a network share
    # (Test-UagSharePath; the file server decides who writes it); a link (it
    # can be pointed elsewhere); and
    # - on macOS and Linux: a folder on a file system which is not a local
    #   one (the type of its mount: a share mounted there shows whatever
    #   owner and mode the mount invents), a folder whose owner is another
    #   user, or whose mode gives the group or others any access (700 is the
    #   mode of Protect-RunFolder). The owner is the one PowerShell reads from
    #   the Unix file status (the property User); a PowerShell which reads
    #   none leaves the folder not restricted. On macOS also a folder with
    #   an access list entry (chmod +a, or one inherited from its parent, as
    #   on a team folder): the mode bits do not show it and chmod 700
    #   (Protect-RunFolder) removes none (Test-UagMacAclEntry);
    # - on Windows: a folder still inheriting entries from its parent, one
    #   whose owner is neither the current user nor the Administrators
    #   group nor the system, or one granting access to anybody but the
    #   current user (Protect-RunFolder leaves this one entry).
    # The folders above it are not judged. -OnWindows and -OnMacOS are the
    # handles of the tests. Since 0.11.20 the Windows and the macOS branches
    # run on the runners of the CI; a resume on an administrator's computer
    # is still to be seen (docs/NOT-YET-PROVEN.md).
    param([AllowNull()][AllowEmptyString()][string]$Path, [bool]$OnWindows = [bool]$IsWindows, [bool]$OnMacOS = [bool]$IsMacOS)
    try {
        if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
        if (Test-UagSharePath -Path $Path -OnWindows $OnWindows) { return $false }
        $item = Get-Item -LiteralPath $Path -Force
        if ([string](Get-UagProp $item 'LinkType')) { return $false }
        if ($OnWindows) {
            $sid = [System.Security.Principal.SecurityIdentifier]
            $me = [string][System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $sec = [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.DirectoryInfo]::new($Path))
            if (-not $sec.AreAccessRulesProtected) { return $false }
            # The owner may rewrite the entries: the current user, the Administrators group or the system.
            if ([string]$sec.GetOwner($sid).Value -notin @($me, 'S-1-5-32-544', 'S-1-5-18')) { return $false }
            $allow = @($sec.GetAccessRules($true, $true, $sid) | Where-Object { [string]$_.AccessControlType -eq 'Allow' })
            if ($allow.Count -eq 0) { return $false }
            foreach ($rule in $allow) { if ([string]$rule.IdentityReference.Value -ne $me) { return $false } }
            return $true
        }
        if ([IO.DriveInfo]::new($Path).DriveType -notin @([IO.DriveType]::Fixed, [IO.DriveType]::Ram)) { return $false }
        $open = [IO.UnixFileMode]'GroupRead, GroupWrite, GroupExecute, OtherRead, OtherWrite, OtherExecute'
        if (([IO.File]::GetUnixFileMode($Path) -band $open) -ne 0) { return $false }
        $owner = [string](Get-UagProp $item 'User')
        if (-not ($owner -and $owner -ceq [Environment]::UserName)) { return $false }
        # The one process start of the check, last, so only a folder the other checks pass costs one.
        if ($OnMacOS -and (Test-UagMacAclEntry -Path $Path)) { return $false }
        return $true
    } catch { return $false }
}

function Invoke-UagLsLed {
    # The long listing of a folder itself with its access list, as macOS
    # prints it (/bin/ls -led -- <path>). The one place the program is started, so
    # the tests stand in for it. Returns ExitCode and Lines; throws when the
    # program cannot be started.
    param([Parameter(Mandatory)][string]$Path)
    $lines = @(& /bin/ls -led -- $Path 2>$null | ForEach-Object { [string]$_ })
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = $lines }
}

function Test-UagMacAclEntry {
    # macOS:
    # $true when a folder carries an access list entry, which another
    # account can be given access through (chmod +a, or an entry inherited
    # from the parent, common on team folders). Read from /bin/ls -led
    # (Invoke-UagLsLed): a '+' right after the mode string of the first
    # line, or an entry line (' 0: group:staff allow ...') below it, which
    # -e prints also when the mode string ends in '@' (extended attributes
    # take the place of the '+' there). Any failure of the call (the
    # program missing or not started, an exit code other than 0, no line
    # to read, a first line which is no mode string) counts as an entry:
    # the safe side. Never throws.
    param([Parameter(Mandatory)][string]$Path)
    try {
        $r = Invoke-UagLsLed -Path $Path
        $lines = @(@($r.Lines) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        if ([int]$r.ExitCode -ne 0 -or $lines.Count -eq 0) { return $true }
        $m = [regex]::Match($lines[0], '^[-bcdlps][-rwxsStT]{9}(?<mark>\S?)')
        if (-not $m.Success -or $m.Groups['mark'].Value -eq '+') { return $true }
        if (@($lines | Select-Object -Skip 1 | Where-Object { $_ -match '^\s*\d+:\s' }).Count -gt 0) { return $true }
        return $false
    } catch { return $true }
}

function Get-UagVaultNotTakenText {
    # 0.11.6: the note of a resume whose run
    # folder is not restricted to the current user (Test-UagFolderOwnerOnly),
    # so the names of the vault secrets its manifest records are not taken
    # back. -Parameters: the parameters left where they are ('-SecretName',
    # '-RootSecretName', '-AdminSecretName'); the name a manifest records is
    # not repeated, since such a manifest is not trusted. '' for none. Pure.
    param([AllowEmptyCollection()][string[]]$Parameters = @())
    $names = @($Parameters | Where-Object { $_ })
    if ($names.Count -eq 0) { return '' }
    $one = ($names.Count -eq 1)
    $what = if ($one) { 'the name of the vault secret its manifest records is not taken back' } else { 'the names of the vault secrets its manifest records are not taken back' }
    return "the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read), so ${what}: whoever can write a run folder could name another secret of this vault in it. Give $($names -join ', ') again on this resume to read $(if ($one) { 'the secret' } else { 'the secrets' }); else the resume asks on a console for what its rows need, and stops where nobody can be asked"
}

function Get-UagShowNamesNotTakenText {
    # The note of a resume whose manifest
    # records -ShowSecretNames from a run folder not restricted to the current
    # user (Test-UagFolderOwnerOnly). The switch is not taken back, and the
    # note names no secret. Pure.
    return 'the run folder is not restricted to the current user, so -ShowSecretNames of its manifest is not taken back: the names of the vault secrets stay hidden. Give -ShowSecretNames again on this resume to print them'
}

# 0.11.22: the values of a manifest which decide which programs a resume
# starts, which hosts receive its passwords, what an import sends and which
# files its logs are written to (Browser only as a path). The workbook, which
# names every appliance signed in to, is no parameter of the list a resume
# restores; main adds it.
$script:UagResumePlaces = @('Workbook', 'UagDeployScript', 'OvfToolPath', 'Browser', 'BrowserProfileDir', 'VCenter', 'SkipCertificateCheck',
                            'FromRun', 'JsonFolder', 'AuditLog', 'ErrorLog')

function Test-UagResumePlace {
    # $true for a value taken back from a manifest (Name, Value) which names
    # a program, a profile folder or a host of the resume. Pure.
    param([Parameter(Mandatory)]$Entry)
    if ([string]$Entry.Name -notin $script:UagResumePlaces) { return $false }
    if ([string]$Entry.Name -eq 'Browser') { return ([string]$Entry.Value -match '[\\/]') }
    return $true
}

function Get-UagOpenRunFolderText {
    # The warning of a resume whose run folder is not restricted to the
    # current user (Test-UagFolderOwnerOnly). Whoever can write a run folder
    # decides what a resume from it does: the manifest names the package and
    # the programs, the prepared INIs name the vCenter Server, and the
    # passwords typed on the resume go where these point. -Mode words what is
    # at stake. Pure.
    param([Parameter(Mandatory)][string]$Mode)
    $what = switch ($Mode) {
        'Deploy' { 'what this resume deploys and where its passwords go (the prepared INIs, the OVA, the vCenter Server)' }
        'Cycle'  { 'what this resume deploys and imports and where its passwords go (the prepared INIs, the OVA, the vCenter Server)' }
        'Import' { 'what this resume imports, and into which appliances' }
        default  { 'which appliances this resume signs in to' }
    }
    $cert = if ($Mode -in @('Verify', 'Deploy', 'Cycle')) { '. A run started with -VerifyVCenterCertificate is resumed with the switch given again' } else { '' }
    return "the run folder is not restricted to the current user (it is on a share or is a link, another account has access to it, or its permissions could not be read): whoever can write it decides $what. Continue only when every account with access to the folder is trusted, and keep run folders on a local disk of this computer$cert"
}

function Get-UagPlacesNotTakenText {
    # The note naming the parameters a resume did not take back from such a
    # run folder. Pure.
    param([AllowEmptyCollection()][string[]]$Parameters = @())
    $names = @($Parameters | Where-Object { $_ })
    if ($names.Count -eq 0) { return '' }
    return "$(if ($names.Count -eq 1) { 'the value' } else { 'the values' }) the manifest of this run folder records for $($names -join ', ') $(if ($names.Count -eq 1) { 'is' } else { 'are' }) not taken back. Give $($names -join ', ') again on this resume where the run needs $(if ($names.Count -eq 1) { 'it' } else { 'them' })"
}

function Initialize-RunFolder {
    # <OutputRoot>\<yyyyMMdd-HHmmss>, created and restricted; a write probe runs
    # before any credential prompt so a permissions problem fails early.
    # 0.10.1: '~' and a relative path through Resolve-UagUserPath ('~/x' had
    # created a folder literally named '~').
    param([Parameter(Mandatory)][string]$OutputRoot)
    $root = Resolve-UagUserPath -Path $OutputRoot
    $runDir = Join-Path $root (Get-Date -Format 'yyyyMMdd-HHmmss')
    $null = [IO.Directory]::CreateDirectory($runDir)   # literal: brackets in the path are not wildcards
    $probe = Join-Path $runDir '.write-test'
    Write-Utf8File -Path $probe -Text 'ok'
    Remove-Item -LiteralPath $probe -Force
    $warn = Protect-RunFolder -Path $runDir
    if ($warn) { Write-UiNote "  [note] $warn" }
    return $runDir
}

function Get-Cell {
    param($Row, [string]$Column)
    if ($null -eq $Row) { return '' }
    $p = $Row.PSObject.Properties[$Column]
    if (-not $p -or $null -eq $p.Value) { return '' }
    return ([string]$p.Value).Trim()
}

function Resolve-UagPort {
    # Port with TryParse: blank = 9443; anything else must be an
    # integer 1-65535 (an Excel cell can arrive as 9443.0).
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return 9443 }
    $t = $Text.Trim()
    if ($t -match '^\d+\.0+$') { $t = $t.Substring(0, $t.IndexOf('.')) }
    $n = 0
    if ([int]::TryParse($t, [ref]$n) -and $n -ge 1 -and $n -le 65535) { return $n }
    throw "Port '$Text' is not a whole number between 1 and 65535."
}

function Get-UagCsvDelimiter {
    # The delimiter of a workbook CSV (0.10.1): ',' unless the header line
    # holds no comma and a semicolon or a tab instead. Excel in a language
    # whose decimal mark is a comma (German, French, Dutch, ...) saves "CSV"
    # with ';' as the separator; such a file had read as one column, so
    # every row lacked Fqdn and the run selected nothing.
    param([Parameter(Mandatory)][string]$Path)
    $first = ''
    $fs = [IO.File]::Open((ConvertTo-UagIoPath $Path), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sr = [IO.StreamReader]::new($fs, [Text.UTF8Encoding]::new($false), $true)
        try { $first = [string]$sr.ReadLine() } finally { $sr.Dispose() }
    } finally { $fs.Dispose() }
    if ($first.Contains(',')) { return ',' }
    if ($first.Contains(';')) { return ';' }
    if ($first.Contains("`t")) { return "`t" }
    return ','
}

function Import-UagExcelSheet {
    # Import-Excel on one sheet (0.10.1). Import-Excel takes its -Path as a
    # wildcard pattern, so a workbook whose path holds '[' or ']' was
    # reported as not found: such a workbook is read through a copy under
    # a plain temporary name (opened with FileShare.ReadWrite, as Excel
    # holding the file allows, 0.8.15), and the copy is removed at once.
    # 0.11.22: the module is looked for here, where every reader of a sheet
    # passes. The columns are read before the rows, so a computer without the
    # module had ended with the raw error of an unknown command.
    param([Parameter(Mandatory)][string]$Path, [string]$WorksheetName = 'UAGs')
    if (-not (Get-Module -Name ImportExcel)) {
        if (-not (Get-Module -ListAvailable -Name ImportExcel)) {
            throw 'The ImportExcel module is not installed. Install it with: Install-Module ImportExcel -Scope CurrentUser (or pass a .csv with the same columns).'
        }
        Import-Module ImportExcel -ErrorAction Stop
    }
    $full = ConvertTo-UagIoPath $Path
    if ($full -notmatch '[\[\]*?]') { return @(Import-Excel -Path $full -WorksheetName $WorksheetName -ErrorAction Stop) }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("uag-workbook-$([guid]::NewGuid().ToString('n'))$([IO.Path]::GetExtension($full))")
    try {
        $src = [IO.File]::Open($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { $dst = [IO.File]::Create($tmp); try { $src.CopyTo($dst) } finally { $dst.Dispose() } } finally { $src.Dispose() }
        return @(Import-Excel -Path $tmp -WorksheetName $WorksheetName -ErrorAction Stop)
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

function ConvertFrom-UagOverrideHeader {
    # A workbook column headed '[Section] key' is an override column (0.10.8): a
    # filled cell sets this key in the prepared INI of its row. The header
    # is read as the module reads an INI: the section between brackets, the
    # key of letters, digits, '#', '_' and '-'. Blanks around the two parts
    # are ignored. Returns Section, Key and Header (the canonical form
    # '[Section] key'), or nothing for any other header.
    param([AllowEmptyString()][string]$Header)
    $m = [regex]::Match(([string]$Header), '^\s*\[\s*([^\]\r\n]+?)\s*\]\s*([A-Za-z0-9#_-]+)\s*$')
    if (-not $m.Success) { return }
    return [pscustomobject]@{ Section = $m.Groups[1].Value; Key = $m.Groups[2].Value; Header = "[$($m.Groups[1].Value)] $($m.Groups[2].Value)" }
}

function Get-UagRowOverrides {
    # The override cells of one workbook row (0.10.8): one entry per column
    # headed '[Section] key' whose cell holds a value, in the order of the
    # columns: Section, Key, Value (trimmed, as every cell) and Header. A
    # blank cell is no override: the value of the source stays.
    param($Row)
    $out = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Row) { return @() }
    foreach ($p in @($Row.PSObject.Properties)) {
        $h = ConvertFrom-UagOverrideHeader -Header ([string]$p.Name)
        if ($null -eq $h -or $null -eq $p.Value) { continue }
        $v = ([string]$p.Value).Trim()
        if ($v -eq '') { continue }
        $out.Add([pscustomobject]@{ Section = [string]$h.Section; Key = [string]$h.Key; Value = $v; Header = [string]$h.Header })
    }
    return @($out)
}

function Get-UagOverrideProblem {
    # '' or why one override cell is refused (0.10.8): a line break in the
    # cell, a credential-like key (a password or a secret never belongs in the
    # workbook), [General] name (the NewName column names the VM), a target
    # carrying a password, a source URL carrying a user name or a password.
    # The text never repeats the cell, and a cell refused as a secret is
    # registered with the mask, so no later line can show it. The row
    # contract reports the text; Get-UagRowIniEdits leaves such a cell out.
    param($Override)
    if ($null -eq $Override) { return '' }
    $h = [string]$Override.Header; $sec = [string]$Override.Section; $key = [string]$Override.Key; $val = [string]$Override.Value
    if ($val -match '[\r\n]') { return "the cell of column '$h' holds a line break; type the value as one line" }
    if (Test-UagIniCredentialKey -Key $key) {
        Register-Secret $val
        return "column '$h' names a credential-like key; a password or a secret never belongs in the workbook (the script asks for it, or reads it from a vault). Remove the column"
    }
    if ($sec -ieq 'General' -and $key -ieq 'name') { return "column '$h': the VM is named by the NewName column; remove this column" }
    if ($sec -ieq 'General' -and $key -ieq 'target') {
        # The test of the lint: the user information up to the '@' in front of the host; a ':' in it is a password.
        $ti = Get-UagTargetInfo -Target $val
        $ui = if ($val -match $script:UagTargetUserInfoRegex) { [string]$Matches['ui'] } else { '' }
        if (($val -match '(?i):PASSWORD/?@') -or ($ti -and $ti.HasPassword) -or $ui.Contains(':')) {
            Register-UagTargetSecret -Target $val
            return "the cell of column '$h' carries a vCenter password (the value is not repeated here); write the target as vi://user@host/..., the script takes the password once per run"
        }
    }
    if ($sec -ieq 'General' -and $key -ieq 'source' -and (Test-UagUrlUserInfo -Text $val)) {
        Register-UagUrlSecret -Url $val
        return "the cell of column '$h' is a URL with a user name or a password before its host (the value is not repeated here); give a URL without one, or a local file"
    }
    return ''
}

function Get-UagCsvRowLines {
    # The line of the file each row of a CSV starts on (0.11.22). Import-Csv
    # drops an empty line without a word and reads a quoted cell over several
    # lines, so a row counted from the header was named by the line of another
    # row. The records are walked as Import-Csv reads them: a quote opens a
    # quoted value only as the first character of the value, two quotes inside
    # it are one, and a record holding nothing but blanks is no row. -Count:
    # how many rows Import-Csv returned; when the walk finds another count,
    # nothing is returned and the caller counts as before.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Delimiter, [int]$Count)
    $text = ''
    $fs = [IO.File]::Open((ConvertTo-UagIoPath $Path), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sr = [IO.StreamReader]::new($fs, [Text.UTF8Encoding]::new($false), $true)
        try { $text = [string]$sr.ReadToEnd() } finally { $sr.Dispose() }
    } finally { $fs.Dispose() }
    $delim = [char]$Delimiter[0]
    $records = [System.Collections.Generic.List[object]]::new()
    $line = 1; $recLine = 1; $recAt = 0; $quoted = $false; $valueStart = $true
    for ($i = 0; $i -le $text.Length; $i++) {
        $end = ($i -eq $text.Length)
        $c = if ($end) { [char]"`n" } else { $text[$i] }
        $newLine = ($c -eq "`n" -or $c -eq "`r")
        if ($newLine -and -not $end -and $c -eq "`r" -and $i + 1 -lt $text.Length -and $text[$i + 1] -eq "`n") { $i++ }
        if ($newLine -and ($end -or -not $quoted)) {
            $raw = $text.Substring($recAt, [Math]::Min($i, $text.Length) - $recAt).Trim()
            if ($raw -ne '' -and $raw -ne '""') { $records.Add([pscustomobject]@{ Line = $recLine; Text = $raw }) }
            $line++; $recLine = $line; $recAt = $i + 1; $quoted = $false; $valueStart = $true
            continue
        }
        if ($newLine) { $line++; continue }
        if ($quoted) {
            if ($c -eq '"') { if ($i + 1 -lt $text.Length -and $text[$i + 1] -eq '"') { $i++ } else { $quoted = $false } }
            continue
        }
        if ($c -eq $delim) { $valueStart = $true }
        elseif ($c -eq '"' -and $valueStart) { $quoted = $true; $valueStart = $false }
        elseif ($c -ne ' ' -and $c -ne "`t") { $valueStart = $false }
    }
    # The lines Import-Csv takes for no header: a type line, a comment line, the separator line of Excel.
    $first = 0
    while ($first -lt $records.Count -and [string]$records[$first].Text -match '^(#|(?i:sep=))') { $first++ }
    $rows = @(for ($k = $first + 1; $k -lt $records.Count; $k++) { [int]$records[$k].Line })
    if ($rows.Count -ne $Count) { return @() }
    return $rows
}

function Read-UagWorkbookRows {
    # The rows of the sheet or of the CSV as the workbook holds them, with the
    # blanks around each column header removed (0.11.22): a header typed with a
    # blank at its end ('Fqdn ') was an unknown column, so every row read as a
    # row with no Fqdn. A header which would repeat another one stays as it is.
    # -LinesOut: a list which gets the line of each row in a CSV.
    param([Parameter(Mandatory)][string]$Path, [string]$WorksheetName = 'UAGs', [System.Collections.Generic.List[int]]$LinesOut)
    if ([IO.Path]::GetExtension($Path) -ieq '.csv') {
        $delim = Get-UagCsvDelimiter -Path $Path
        $raw = @(Import-Csv -LiteralPath $Path -Encoding utf8 -Delimiter $delim)
        if ($null -ne $LinesOut) { foreach ($l in @(Get-UagCsvRowLines -Path $Path -Delimiter $delim -Count $raw.Count)) { $LinesOut.Add([int]$l) } }
    } else { $raw = @(Import-UagExcelSheet -Path $Path -WorksheetName $WorksheetName) }
    foreach ($r in $raw) {
        if ($null -eq $r) { continue }
        $names = @($r.PSObject.Properties | ForEach-Object { [string]$_.Name })
        if (@($names | Where-Object { $_ -cne $_.Trim() }).Count -eq 0) { $r; continue }
        $o = [ordered]@{}
        foreach ($p in @($r.PSObject.Properties)) {
            $n = ([string]$p.Name).Trim()
            if ($n -cne [string]$p.Name -and ($n -in $names -or $o.Contains($n))) { $n = [string]$p.Name }
            $o[$n] = $p.Value
        }
        [pscustomobject]$o
    }
}

function Import-UagWorkbook {
    # The UAGs sheet of the workbook (ImportExcel) or a CSV with the same
    # columns. A row is skipped only when every cell the script reads is blank
    # (0.11.22). A row with a blank Fqdn and a blank IniFile was skipped before:
    # since a blank IniFile is allowed, a row whose Fqdn had been forgotten
    # left the run without a word. It now reaches the check which names it.
    # Line is the line of the file in a CSV (Get-UagCsvRowLines), the row of
    # the sheet in Excel.
    # 0.10.8: every row carries Overrides, the cells of its override columns
    # (Get-UagRowOverrides). 0.11.0: CloneFrom, the Name of the row whose
    # export a row with a blank IniFile deploys from (Resolve-UagRowSource).
    param([Parameter(Mandatory)][string]$Path, [string]$WorksheetName = 'UAGs')
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Workbook not found: $Path" }
    $csvLines = [System.Collections.Generic.List[int]]::new()
    $rows = @(Read-UagWorkbookRows -Path $Path -WorksheetName $WorksheetName -LinesOut $csvLines)
    $out = [System.Collections.Generic.List[object]]::new()
    $unreadable = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $r = $rows[$i]
        $n = if ($csvLines.Count -eq $rows.Count) { [int]$csvLines[$i] } else { $i + 2 }
        $cells = @($r.PSObject.Properties | Where-Object { [string]$_.Name -in $script:UagKnownColumns -or $null -ne (ConvertFrom-UagOverrideHeader -Header ([string]$_.Name)) })
        $filled = @($cells | Where-Object { $null -ne $_.Value -and ([string]$_.Value).Trim() -ne '' })
        if ($filled.Count -eq 0) { continue }
        foreach ($c in $filled) { if (([string]$c.Value).Contains([char]0xFFFD)) { $unreadable.Add("row $n, column $([string]$c.Name)") } }
        $out.Add([pscustomobject]@{
            Line        = $n
            Fqdn        = Get-Cell $r 'Fqdn'
            Name        = Get-Cell $r 'Name'
            Environment = Get-Cell $r 'Environment'
            Port        = Get-Cell $r 'Port'
            IniFile     = Get-Cell $r 'IniFile'
            Enabled     = Get-Cell $r 'Enabled'
            HasEnabled  = [bool]($r.PSObject.Properties['Enabled'])
            AuthMode    = Get-Cell $r 'AuthMode'
            IdpGroup    = Get-Cell $r 'IdpGroup'
            Order       = Get-Cell $r 'Order'
            Pair        = Get-Cell $r 'Pair'
            NewName     = Get-Cell $r 'NewName'
            VmName      = Get-Cell $r 'VmName'
            CloneFrom   = Get-Cell $r 'CloneFrom'
            Overrides   = @(Get-UagRowOverrides -Row $r)
        })
    }
    # 0.11.22: a CSV Excel saves as plain "CSV" on Windows is not UTF-8, and a letter with an accent
    # in it reads as the replacement character, which then names a folder. Said once per file.
    if ($unreadable.Count -gt 0 -and $script:UagWorkbookEncodingSaid -cne $Path) {
        $script:UagWorkbookEncodingSaid = $Path
        Write-RowWarning -Message "the workbook holds letters which cannot be read ($($unreadable -join '; ')): the file is not saved as UTF-8. Save it in Excel as 'CSV UTF-8 (Comma delimited)', or use an .xlsx, before the names are used"
    }
    return @($out)
}

# The workbook contract. Unknown columns are listed
# once and ignored; a column headed '[Section] key' is an override column
# (0.10.8) and is not unknown.
$script:UagWorkbookEncodingSaid = ''
$script:UagKnownColumns = @('Fqdn', 'Name', 'Environment', 'Port', 'IniFile', 'Enabled', 'AuthMode', 'IdpGroup', 'Order', 'Pair', 'NewName', 'VmName', 'CloneFrom')

function Test-UagWorkbookColumns {
    # Names the columns the workbook carries beyond the contract.
    param([Parameter(Mandatory)][string]$Path, [string]$WorksheetName = 'UAGs')
    $first = @(Read-UagWorkbookRows -Path $Path -WorksheetName $WorksheetName | Select-Object -First 1)
    $names = @(if ($first.Count -gt 0) { $first[0].PSObject.Properties.Name })
    return @($names | Where-Object { $_ -notin $script:UagKnownColumns -and $null -eq (ConvertFrom-UagOverrideHeader -Header ([string]$_)) })
}

function Get-UagWorkbookOverrideColumns {
    # The override columns a workbook carries (0.10.8), by their canonical
    # header, in the order of the sheet: the headers of its first row.
    param([Parameter(Mandatory)][string]$Path, [string]$WorksheetName = 'UAGs')
    $first = @(Read-UagWorkbookRows -Path $Path -WorksheetName $WorksheetName | Select-Object -First 1)
    $names = @(if ($first.Count -gt 0) { $first[0].PSObject.Properties.Name })
    return @($names | ForEach-Object { ConvertFrom-UagOverrideHeader -Header ([string]$_) } | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_.Header })
}

function Test-UagRowContract {
    # Per-row validation of the optional columns: AuthMode in JWT, SAML,
    # Basic (blank = JWT); Order a whole number or blank; NewName a valid
    # file token. Returns the error texts for the row.
    # 0.10.8, the override cells: two columns naming one key, a line break in
    # a cell, a credential-like key (a password or a secret never belongs in
    # the workbook), [General] name (the NewName column names the VM), a
    # target carrying a password and a source URL carrying a user name or a
    # password are refused. No message repeats a cell of a refused column.
    param([Parameter(Mandatory)]$Row)
    $e = [System.Collections.Generic.List[string]]::new()
    $label = if ($Row.Name) { $Row.Name } elseif ($Row.IniFile) { $Row.IniFile } else { $Row.Fqdn }
    if ($Row.AuthMode -and $Row.AuthMode -notin @('JWT', 'SAML', 'Basic')) { $e.Add("row $($Row.Line) [$label]: AuthMode '$($Row.AuthMode)' is not JWT, SAML or Basic") }
    if ($Row.Order) { $n = 0; if (-not [int]::TryParse($Row.Order.Trim(), [ref]$n)) { $e.Add("row $($Row.Line) [$label]: Order '$($Row.Order)' is not a whole number") } }
    if ($Row.NewName) { try { $null = ConvertTo-UagFileToken -Value $Row.NewName } catch { $e.Add("row $($Row.Line) [$label]: NewName: $($_.Exception.Message)") } }
    $seen = @{}
    foreach ($o in @(Get-UagProp $Row 'Overrides')) {
        if ($null -eq $o) { continue }
        $h = [string]$o.Header
        $id = "$($o.Section)`n$($o.Key)".ToLowerInvariant()
        if ($seen.ContainsKey($id)) { $e.Add("row $($Row.Line) [$label]: the columns '$($seen[$id])' and '$h' name the same key; keep one"); continue }
        $seen[$id] = $h
        $why = Get-UagOverrideProblem -Override $o
        if ($why) { $e.Add("row $($Row.Line) [$label]: $why") }
    }
    return @($e)
}

function Get-UagOrderedRows {
    # Ascending Order (blank = after every numbered row), ties in sheet order.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $keyed = foreach ($r in $Rows) {
        $n = [int]::MaxValue
        if ($r.Order) { $t = 0; if ([int]::TryParse($r.Order.Trim(), [ref]$t)) { $n = $t } }
        [pscustomobject]@{ Key = $n; Line = $r.Line; Row = $r }
    }
    return @($keyed | Sort-Object Key, Line | ForEach-Object { $_.Row })
}

function Select-UagRows {
    # Row selection, in this order: -Only and -Environment first,
    # then the Enabled column. Prints the rows left out and why. A blank
    # Environment cell reads Default (0.11.6), as main sets it for the run.
    #
    # Enabled: a row runs only when Enabled is Y, Yes, True or
    # 1; N, No, False, 0 and a blank cell leave it out (listed); any other
    # value and a missing column are errors and nothing runs until the
    # workbook is corrected (all case-insensitive). One column serves the
    # export, the deploy and the import.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
          [string[]]$Only, [string[]]$Environment, [switch]$Quiet)
    $selected = [System.Collections.Generic.List[object]]::new()
    $leftOut  = [System.Collections.Generic.List[object]]::new()
    $errors   = [System.Collections.Generic.List[string]]::new()
    $onlySet  = @($Only | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $envSet   = @($Environment | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    foreach ($r in $Rows) {
        $label = if ($r.Name) { $r.Name } elseif ($r.IniFile) { $r.IniFile } else { $r.Fqdn }
        # 0.11.6: a blank Environment cell reads Default, the value main gives it for
        # the run and the one the guide's column table names, so -Environment Default selects
        # it. The comparison stays without regard to letter case (-notin); the cell is not
        # written here.
        $blankEnv = [string]::IsNullOrWhiteSpace([string]$r.Environment)
        $envOf = if ($blankEnv) { 'Default' } else { [string]$r.Environment }
        if ($envSet.Count -gt 0 -and $envOf -notin $envSet) {
            $envShown = if ($blankEnv) { 'blank (read as Default)' } else { "'$($r.Environment)'" }
            $leftOut.Add([pscustomobject]@{ Row = $r.Line; Label = $label; Reason = "Environment $envShown not in -Environment" }); continue
        }
        if ($onlySet.Count -gt 0) {
            $iniStem = if ($r.IniFile) { [IO.Path]::GetFileNameWithoutExtension($r.IniFile) } else { '' }
            $hit = $false
            foreach ($o in $onlySet) {
                if ($o -eq $r.Name -or $o -eq $r.Fqdn -or $o -eq $r.IniFile -or ($iniStem -and $o -eq $iniStem)) { $hit = $true; break }
            }
            if (-not $hit) { $leftOut.Add([pscustomobject]@{ Row = $r.Line; Label = $label; Reason = 'not named in -Only' }); continue }
        }
        if (-not $r.HasEnabled) {
            $errors.Add("row $($r.Line) [$label]: the workbook has no Enabled column; add it and set Y or N per row")
            continue
        }
        $e = $r.Enabled.Trim()
        if ($e -in @('Y', 'Yes', 'True', '1')) { $selected.Add($r); continue }
        if ($e -in @('N', 'No', 'False', '0', '')) {
            $reason = if ($e -eq '') { 'Enabled is blank' } else { "Enabled is '$e'" }
            $leftOut.Add([pscustomobject]@{ Row = $r.Line; Label = $label; Reason = $reason }); continue
        }
        $errors.Add("row $($r.Line) [$label]: Enabled '$e' is not recognized; use Y, Yes, True or 1 to run the row, N, No, False, 0 or a blank cell to leave it out")
    }
    # 0.10.1: an -Only entry naming no row of the workbook (a typing error,
    # a row since renamed) is named in a warning, one per entry; it was
    # left out without a word and the run quietly did less than asked. A row
    # the entry names counts, whatever the other filters do with it.
    $unmatched = [System.Collections.Generic.List[string]]::new()
    foreach ($o in $onlySet) {
        $named = $false
        foreach ($r in $Rows) {
            $iniStem = if ($r.IniFile) { [IO.Path]::GetFileNameWithoutExtension($r.IniFile) } else { '' }
            if ($o -eq $r.Name -or $o -eq $r.Fqdn -or $o -eq $r.IniFile -or ($iniStem -and $o -eq $iniStem)) { $named = $true; break }
        }
        if (-not $named) { $unmatched.Add($o) }
    }
    if (-not $Quiet) {
        foreach ($o in $unmatched) { Write-RowWarning "-Only '$o' names no row of the workbook (compared with Name, Fqdn, IniFile and the IniFile name without its extension, case-insensitive); nothing runs for it" }
    }
    if (-not $Quiet -and $leftOut.Count -gt 0) {
        Write-UiInfo "  Rows left out by the filters ($($leftOut.Count)):"
        foreach ($l in $leftOut) { Write-UiText "    row $($l.Row) [$($l.Label)]: $($l.Reason)" }
    }
    return [pscustomobject]@{ Selected = @($selected); LeftOut = @($leftOut); Errors = @($errors); UnmatchedOnly = @($unmatched) }
}

function Test-UagSecretManagement {
    return [bool](Get-Command -Name Get-Secret -ErrorAction SilentlyContinue)
}

# 0.11.8: where a vault name read by need
# came from, by its parameter ('SecretName', 'RootSecretName',
# 'AdminSecretName', 'AdminUserSecretName'). Main sets an entry for a name
# the settings file gave; a name with no entry and the -FromManifest switch
# of its reader came back from the manifest of the run being resumed.
$script:UagVaultNameOrigin = @{}

function Get-UagVaultNameOrigin {
    # 0.11.8: the origin of a vault name read by need (-FromManifest of its
    # reader), as the texts of a secret which cannot be read name it. Returns
    # Text ('the manifest of the run being resumed', or 'the settings file
    # <path>'), File ($true for a name of the settings file) and Again (how
    # the texts ask for the parameter: 'again' on a resume, 'on the command
    # line' for a name of the file).
    param([Parameter(Mandatory)][string]$Parameter)
    if ($script:UagVaultNameOrigin.ContainsKey($Parameter) -and [string]$script:UagVaultNameOrigin[$Parameter]) {
        return [pscustomobject]@{ Text = [string]$script:UagVaultNameOrigin[$Parameter]; File = $true; Again = 'on the command line' }
    }
    return [pscustomobject]@{ Text = 'the manifest of the run being resumed'; File = $false; Again = 'again' }
}

function Get-UagCredential {
    # One credential per run: -Credential (unattended), -SecretName (a
    # SecretManagement vault, when the module is installed), else one prompt.
    # -FromManifest (0.11.6): -SecretName came back from the manifest
    # of the run being resumed, not from this command line. A secret this
    # computer cannot read (or one holding no PSCredential) is then, where a
    # person may be asked (Test-UagGuide), one note naming the secret and the
    # manifest and the prompt of 0.11.5; with nobody to ask (no console, or
    # -NoGuide) an error naming -SecretName and the console, with -Credential
    # as the way for a script. A name given on the
    # command line keeps the error of the vault, as before. 0.11.9: the name
    # is hidden in every text by default (Format-UagSecretName), and the
    # vault's own error, which quotes it ('The secret <name> was not found.'),
    # is rewritten with the placeholder before it goes on
    # (Hide-UagSecretNameText). A name is never registered with the mask of
    # the secret values (0.11.9).
    param([pscredential]$Credential, [string]$SecretName, [string]$Message, [switch]$FromManifest)
    if ($Credential) { return $Credential }
    if ($SecretName) {
        try {
            if (-not (Test-UagSecretManagement)) {
                throw "-SecretName needs the Microsoft.PowerShell.SecretManagement module and a registered vault; neither is installed."
            }
            $s = Get-UagVaultSecret -Name $SecretName
            if ($s -is [pscredential]) { return $s }
            throw "Secret $(Format-UagSecretName -Name $SecretName) is not a PSCredential (user name plus password)."
        } catch {
            # 0.11.9: the text of the vault with the name replaced by the placeholder.
            $why = Hide-UagSecretNameText -Text ([string]$_.Exception.Message) -Names @($SecretName)
            # The error names the parameter of the secret.
            if (-not $FromManifest) { throw (Add-UagVaultParameterLead -Text $why -Parameter 'SecretName') }
            # 0.11.8: a name of the settings file is read by
            # need as a name of the manifest is.
            $origin = Get-UagVaultNameOrigin -Parameter 'SecretName'
            $what = "the secret $(Format-UagSecretName -Name $SecretName) named in $($origin.Text) (-SecretName) cannot be read on this computer ($(Protect-Text ($why.TrimEnd('.'))))"
            if (-not (Test-UagGuide)) { throw "$what, and nobody can be asked for the credential here (no console, or -NoGuide). Give -SecretName $($origin.Again) with a secret this computer can read, or run $(if ($origin.File) { 'on a console' } else { 'the resume on a console' }) without -NoGuide, where the credential is asked for (a script passes -Credential)." }
            Write-UiNote "  [note] $what; the credential is asked for instead."
        }
    }
    if (-not (Test-UiInteractive)) {
        throw 'No credential: pass -Credential or -SecretName when the session cannot prompt.'
    }
    # The local admin of an appliance is 'admin' (0.8.10): offered, taken on Enter.
    $c = Read-UiCredential -Message $Message -UserName 'admin'
    if (-not $c) { throw 'No credential entered.' }
    return $c
}
