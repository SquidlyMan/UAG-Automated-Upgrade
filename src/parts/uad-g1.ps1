
# =============================================================================
#  SECTION G (authored) - Deploy: the plan per row, the pre-flight checks, the
#  credentials captured once, the child per appliance, the wait for the new
#  appliance's admin API and the hand-over to the verification of section H
# =============================================================================

# The environment variables the child reads its secrets from (never on a
# command line) and the module's UEM parameter per section kind.
# 0.10.1: UAG_TRANSCRIPT and UAG_WINDOW_TITLE (no secret) carry the
# transcript path and the window title, which were text of the command.
# 0.11.8: UAG_ADMINUSER_PWD carries the passwords of the [AdminUserN] users of the row's INI
# (user:password;user:password, the form of the stock -newAdminUserPwd); a secret, as the others.
$script:UagChildEnvNames = @('UAG_DEPLOY_SCRIPT', 'UAG_INI', 'UAG_ROOT_PWD', 'UAG_ADMIN_PWD', 'UAG_AW_PWD', 'UAG_AWTG_PWD', 'UAG_AWCG_PWD', 'UAG_AWSEG_PWD', 'UAG_TRANSCRIPT', 'UAG_WINDOW_TITLE', 'UAG_ADMINUSER_PWD')
$script:UagUemEnv = @{ Airwatch = 'UAG_AW_PWD'; AirwatchTunnelGateway = 'UAG_AWTG_PWD'; AirwatchContentGateway = 'UAG_AWCG_PWD'; AirwatchSecureEmailGateway = 'UAG_AWSEG_PWD' }

# The timings behind every minute figure of a cycle plan (minutes; the
# estimate simulates a block over them), measured on real runs;
# childMinutesShared is an assumption; 8 to 11 minutes were seen live since.
$script:UagCycleTimings = @{
    shutdownMinutes     = 0.7   # guest shutdown about 30 s plus the address probes
    childMinutesAlone   = 7.0   # OVF Tool and the first boot, one upload at a time
    childMinutesShared  = 7.5   # assumed with two or more uploads at once (8 to 11 seen live since)
    adminApiMinutes     = 2.6   # the admin API after the child ends
    serviceWaitMinutes  = 1.0   # the edge services after the admin API answers (within 60 s live)
    verifyMinutes       = 1.0   # the seven checks together
    importMinutes       = 1.0   # the import with its read-back
    verify2Minutes      = 1.0   # the second verification
    intoServiceMinutes  = 2.2   # the into-service step, up to the status lag seen live
}

# 0.10.0. The prompt of the child the
# plan predicts in one combination only (-VerifyVCenterCertificate together
# with -NoVCenterCheck: nothing told this script whether OVF Tool trusts the
# certificate), and the note of the certificate default every Deploy and Cycle
# run prints once (Verify prints it when check 1 calls vCenter).
$script:UagFingerprintPrompt = 'OVF Tool may ask to accept the vCenter certificate fingerprint'
$script:UagVcCertNote = 'vCenter certificate not verified (the default): the script''s vCenter calls and OVF Tool accept any certificate. -VerifyVCenterCertificate verifies both.'
# The network key of [General] per NIC of the appliance, as the questions name it.
$script:UagNetKeyLabels = @{ netInternet = 'Internet (NIC 1)'; netManagementNetwork = 'Management (NIC 2)'; netBackendNetwork = 'Backend (NIC 3)' }

function Resolve-UagIniPath {
    # A workbook IniFile to a file: rooted as given, else under -IniRoot; a
    # missing '.ini' suffix is tried. '' when the file is not there.
    param([string]$IniFile, [string]$IniRoot)
    if ([string]::IsNullOrWhiteSpace($IniFile)) { return '' }
    $p = if ([IO.Path]::IsPathRooted($IniFile)) { $IniFile } else { Join-Path $IniRoot $IniFile }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf) -and -not $IniFile.ToLowerInvariant().EndsWith('.ini') -and (Test-Path -LiteralPath "$p.ini" -PathType Leaf)) { $p = "$p.ini" }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    return (Resolve-Path -LiteralPath $p).ProviderPath
}

# -----------------------------------------------------------------------------
# 0.11.0: a row deployed from an export, with no hand-made INI. The INI of a
# Deploy or Cycle row is, in this order: the kept INI its IniFile names; else
# the deployment INI of the export of the row CloneFrom names; else the one of
# the export of the row itself. An export is read from the baseline folder
# (the export of each appliance the administrator last saved as right:
# -Mode Export -SaveBaseline), one folder per row Name, holding what
# export/<Name>/ of a run holds; with no baseline of the row, from the newest
# run folder under -OutputRoot holding an export of it. The dry run signs in
# to no appliance for it: it reads files.
# -----------------------------------------------------------------------------

function Resolve-UagBaselineRoot {
    # The folder of the baselines: -BaselineFolder, else 'baseline' next to
    # the workbook (on a share, every machine and every administrator reads
    # the same one). The folder need not exist.
    param([string]$BaselineFolder, [Parameter(Mandatory)][string]$Workbook)
    if ($BaselineFolder) { return [IO.Path]::GetFullPath($BaselineFolder, (Get-Location).ProviderPath) }
    $wb = ''
    try { $wb = (Resolve-Path -LiteralPath $Workbook -ErrorAction Stop).ProviderPath } catch { $wb = [IO.Path]::GetFullPath($Workbook, (Get-Location).ProviderPath) }
    return (Join-Path (Split-Path -Parent $wb) 'baseline')
}

function Get-UagBaselineDir {
    # The folder of one row inside the baseline folder, named after the row.
    param([Parameter(Mandatory)][string]$BaselineRoot, [Parameter(Mandatory)][string]$Name)
    return (Join-Path $BaselineRoot (ConvertTo-UagFileToken -Value $Name))
}

function Find-UagExportIni {
    # The deployment INI of an export in a folder:
    # '<host>-settings-<yyyyMMdd>-<HHmmss>.ini', the newest stamp; '' when
    # the folder holds none. The Admin UI INI ('<Name>.adminui-export.ini')
    # is a record, not deployable as it is, and is never taken.
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir -PathType Container)) { return '' }
    $rx = '-settings-(\d{8}-\d{6})\.ini$'
    $f = @(Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $rx } |
           Sort-Object { [regex]::Match($_.Name, $rx).Groups[1].Value } | Select-Object -Last 1)
    if ($f.Count -eq 0) { return '' }
    return [string]$f[0].FullName
}

function Get-UagRunExportVerdict {
    # 0.11.6: whether the export of one row in a run folder may stand
    # in for its baseline. Read from the run folder alone, nothing changed:
    # its manifest.json and the state file of the row. Passed over, each with
    # the note Why gives:
    # - an Export run made with -Redact (each secret value of the INI and of
    #   its side files reads [REDACTED]) or with -AdminUIINI (the Admin UI
    #   form of the INI under the deployment file name: empty OVF keys, values
    #   in quotes, UAG-14474): neither is fit to deploy from;
    # - a run whose state file of the row does not record the export step as
    #   ok: a failed or interrupted export can leave an INI behind, and a
    #   baseline is saved only from an export recorded ok
    #   (Save-UagRunBaselines);
    # - 0.11.22: an export with a side read which failed (Get-UagExportFailedReads):
    #   its INI lacks a part of the appliance and says nothing about it, and
    #   such an export is saved as no baseline either;
    # - 0.11.22: a run whose state file names another row: two names can give
    #   one file name (uag/1 and uag_1);
    # - fail safe, a run whose records cannot tell: no manifest.json, one
    #   which is not a JSON object or records no mode or no parameters, a mode
    #   which writes no export (only Export and Cycle write export/<Name>/),
    #   an Export manifest recording -Redact or -AdminUIINI as anything but
    #   true or false, no state file of the row, or one which cannot be read.
    # A key missing from the manifest is unknown, never false. No run folder
    # holding a deployment INI lacks either: the manifest records -Redact
    # since 0.1.0 and -AdminUIINI since 0.2.0, the version which brought the
    # switch and the deployment INI of an export (0.1.0 wrote the Admin UI
    # record alone, which Find-UagExportIni never takes). A Cycle exports with
    # neither switch, whatever its command line said (its export context in
    # Invoke-UagCycleRow, since 0.5.0), so the -Redact and -AdminUIINI its
    # manifest records say nothing about its export and are not read.
    # -Name: the row whose export it is (the Name of its state file).
    # Returns Use, Mode and Why ('' when the export is used).
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name)
    $run = Split-Path -Leaf $RunDir
    $skip = { param([string]$why, [string]$mode) return [pscustomobject]@{ Use = $false; Mode = $mode; Why = "run folder $run is passed over: $why" } }
    $unknown = 'so how its exports were made is not known'
    $p = Join-Path $RunDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return (& $skip "it holds no manifest.json, $unknown" '') }
    $m = $null
    try { $m = (Read-Utf8File -Path $p) | ConvertFrom-Json -Depth 10 } catch { $m = $null }
    if ($m -isnot [System.Management.Automation.PSCustomObject]) { return (& $skip "its manifest.json cannot be read, $unknown" '') }
    $pars = Get-UagProp $m 'parameters'
    $mode = [string](Get-UagProp $m 'mode')
    if (-not $mode -and $pars -is [System.Management.Automation.PSCustomObject]) { $mode = [string](Get-UagProp $pars 'Mode') }
    if (-not $mode -or $pars -isnot [System.Management.Automation.PSCustomObject]) { return (& $skip "its manifest.json records no mode or no parameters, $unknown" $mode) }
    if ($mode -ine 'Cycle') {
        if ($mode -ine 'Export') { return (& $skip "its manifest names the mode $mode, which writes no export" $mode) }
        $red = Get-UagProp $pars 'Redact'; $ui = Get-UagProp $pars 'AdminUIINI'
        if ($red -isnot [bool] -or $ui -isnot [bool]) { return (& $skip "its manifest.json does not record -Redact and -AdminUIINI as true or false, $unknown" 'Export') }
        if ($red -and $ui) { return (& $skip 'its exports were made with -Redact and -AdminUIINI, so its INIs are not fit to deploy from' 'Export') }
        if ($red) { return (& $skip 'its exports were made with -Redact (each secret value reads [REDACTED]), so its INIs are not fit to deploy from' 'Export') }
        if ($ui) { return (& $skip 'its exports were made with -AdminUIINI (the Admin UI form of the INI: empty OVF keys, values in quotes), so its INIs are not fit to deploy from' 'Export') }
    }
    $mode = if ($mode -ieq 'Cycle') { 'Cycle' } else { 'Export' }
    # The export of the row itself, as its state file records it.
    $sp = Get-UagStatePath -RunDir $RunDir -Name $Name
    if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { return (& $skip "it holds no state file of $Name, so whether its export completed is not known" $mode) }
    $st = $null
    try { $st = (Read-Utf8File -Path $sp) | ConvertFrom-Json -Depth 20 } catch { $st = $null }
    if ($st -isnot [System.Management.Automation.PSCustomObject]) { return (& $skip "the state file of $Name in it cannot be read, so whether its export completed is not known" $mode) }
    $owner = ([string](Get-UagProp $st 'name')).Trim()
    if ($owner -and $owner -ine $Name) { return (& $skip "the export in it is of the row '$owner', whose name gives the folder name of $Name" $mode) }
    if (-not (Test-UagStepOk -State $st -Step 'export')) { return (& $skip "the export of $Name in it did not complete" $mode) }
    $gone = @(Get-UagExportFailedReads -State $st)
    if ($gone.Count -gt 0) { return (& $skip "the export of $Name in it lacks a part of the appliance (side read(s) failed: $($gone -join '; '))" $mode) }
    return [pscustomobject]@{ Use = $true; Mode = $mode; Why = '' }
}

function Find-UagRunExportIni {
    # The fallback for a row with no baseline: the deployment INI of the
    # newest export of the row in the run folders under <OutputRoot>/runs
    # (their names start with the time stamp of the run, so they sort by
    # time). Returns Path and Run (the run folder), or nothing.
    # 0.11.6: a run folder whose export of the row is not fit to
    # deploy from, or whose records cannot tell, is passed over for the next
    # older one (Get-UagRunExportVerdict). Skipped holds the note of each run
    # folder passed over, newest first. With none left, Path and Run are ''
    # and Skipped says why; a row with no export in any run folder returns
    # nothing, as before. The records are read only for a folder holding an
    # export of the row, and the walk stops at the first one used.
    # 0.11.6:
    # -BeforeRun, the name of the run folder being resumed. A resume takes
    # back -OutputRoot, so the walk would find the run's own export
    # first: a cycle exports each old appliance before its deployment. Only
    # the run folders whose names sort before it are read, the ones its dry
    # run could read: a cycle deploys the INI its plan was made from, never
    # an INI first seen after its own export (its export stays the record,
    # the rollback and the source of the import). Not a note: the run being
    # resumed was never a source of its own plan.
    # 0.11.6: the names alone did not hold for a
    # run folder copied or renamed before its resume (every name of a time
    # stamp sorts before a name of letters), nor for one output folder used
    # from two time zones or in the hour the clocks go back (the names are
    # local times). -BeforeRunDir, the folder being resumed: this folder is
    # passed over by its path, and a run folder is before it when the start
    # its manifest records is an earlier instant than the start of the run
    # being resumed (Get-UagRunStartInstant; a copy of the run starts at the
    # same instant, so it is not before). Only where one of the two manifests
    # records no start are the names compared, as before (for a folder being
    # resumed whose name is no time stamp, with the stamp of its start).
    # Later counts the run folders holding an export of the row which were
    # left out for this reason, the folder being resumed aside; with nothing
    # left and Later above 0, Path and Run are '' and Resolve-UagRowSource
    # says so. Still no note for them.
    param([string]$OutputRoot, [Parameter(Mandatory)][string]$Name, [string]$BeforeRun = '', [string]$BeforeRunDir = '')
    if (-not $OutputRoot) { return }
    $runs = Join-Path $OutputRoot 'runs'
    if (-not (Test-Path -LiteralPath $runs -PathType Container)) { return }
    $token = ConvertTo-UagFileToken -Value $Name
    $skipped = [System.Collections.Generic.List[string]]::new()
    $none = [datetime]::MinValue
    $resumed = [bool]($BeforeRun -or $BeforeRunDir)
    $ownPath = ''; $ownStart = $none; $ownName = $BeforeRun; $later = 0
    if ($BeforeRunDir) {
        try { $ownPath = [IO.Path]::GetFullPath($BeforeRunDir, (Get-Location).ProviderPath) } catch { $ownPath = $BeforeRunDir }
        $ownPath = $ownPath.TrimEnd([char[]]'\/')
        $ownStart = Get-UagRunStartInstant -RunDir $ownPath
        if (-not $ownName) { $ownName = Split-Path -Leaf $ownPath }
        if ($ownName -notmatch '^\d{8}-\d{6}' -and $ownStart -ne $none) { $ownName = $ownStart.ToLocalTime().ToString('yyyyMMdd-HHmmss', [cultureinfo]::InvariantCulture) }
    }
    $samePath = if ($IsWindows -or $IsMacOS) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    foreach ($d in @(Get-ChildItem -LiteralPath $runs -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        if ($resumed) {
            # The folder being resumed itself: by its path, or by its name when only the name was given.
            if ($ownPath) { if ([string]::Equals(([string]$d.FullName).TrimEnd([char[]]'\/'), $ownPath, $samePath)) { continue } }
            elseif ([string]$d.Name -ceq $BeforeRun) { continue }
        }
        $ini = Find-UagExportIni -Dir (Join-Path (Join-Path $d.FullName 'export') $token)
        if (-not $ini) { continue }
        if ($resumed) {
            $start = if ($ownStart -ne $none) { Get-UagRunStartInstant -RunDir $d.FullName } else { $none }
            # The folder being resumed reached by another spelling of its path (a share and a
            # drive letter, a link): the same name and the same start. Not counted either.
            if ($ownPath -and $start -ne $none -and $start -eq $ownStart -and [string]::Equals([string]$d.Name, (Split-Path -Leaf $ownPath), $samePath)) { continue }
            $before = if ($start -ne $none) { $start -lt $ownStart } else { [string]::CompareOrdinal([string]$d.Name, $ownName) -lt 0 }
            if (-not $before) { $later++; continue }
        }
        $v = Get-UagRunExportVerdict -RunDir $d.FullName -Name $Name
        if (-not $v.Use) { $skipped.Add([string]$v.Why); continue }
        return [pscustomobject]@{ Path = $ini; Run = [string]$d.FullName; Skipped = @($skipped); Later = $later }
    }
    if ($skipped.Count -gt 0 -or $later -gt 0) { return [pscustomobject]@{ Path = ''; Run = ''; Skipped = @($skipped); Later = $later } }
}

function Get-UagRunStartInstant {
    # 0.11.6: the instant a run was started, as
    # the manifest.json of its run folder records it ('started', ISO 8601 with
    # its offset; a copied or renamed run folder keeps it), in UTC.
    # [datetime]::MinValue when the folder holds no manifest, one which cannot
    # be read, or one recording no start. Reads the file; changes nothing.
    param([string]$RunDir)
    $none = [datetime]::MinValue
    $p = if ($RunDir) { Join-Path $RunDir 'manifest.json' } else { '' }
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { return $none }
    $m = $null
    try { $m = (Read-Utf8File -Path $p) | ConvertFrom-Json -Depth 10 } catch { return $none }
    if ($m -isnot [System.Management.Automation.PSCustomObject]) { return $none }
    $t = ConvertTo-UagStateTime -Value (Get-UagProp $m 'started') -Default $none
    if ($t -eq $none) { return $none }
    return $t.ToUniversalTime()
}

function Get-UagBaselineInfo {
    # The record 'baseline.json' of a baseline folder (Save-UagBaseline): when
    # it was saved, from which run, by which version. Nothing when the folder
    # holds none or it cannot be read (a folder filled by hand is a baseline
    # too).
    param([string]$Dir)
    $p = if ($Dir) { Join-Path $Dir 'baseline.json' } else { '' }
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { return }
    try { return ((Read-Utf8File -Path $p) | ConvertFrom-Json -Depth 6) } catch { return }
}

function Get-UagBaselineOwner {
    # The Name of the row whose baseline a folder holds, as its baseline.json
    # records it (0.11.22); '' when it holds none (a folder filled by hand).
    param([string]$Dir)
    $info = Get-UagBaselineInfo -Dir $Dir
    if ($null -eq $info) { return '' }
    return ([string](Get-UagProp $info 'name')).Trim()
}

function Get-UagExportOsCompliance {
    # What the export behind a row knows of the OS compliance (STIG) mode of
    # its appliance (0.11.22): 'true', 'false', or '' when no record says.
    # -IniPath: the INI of the export. Read from the record beside it: in a
    # baseline folder baseline.json (osCompliance), in a run folder
    # (export/<Name>/) the state file of the row (exportInfo). An export of a
    # version before 0.11.22 holds neither, and its INI reads
    # dsComplianceOS=false for every appliance. Read only; never throws.
    param([Parameter(Mandatory)][string]$IniPath)
    $known = { param($v) $t = ([string]$v).Trim().ToLowerInvariant(); if ($t -in @('true', 'false')) { return $t } return '' }
    $dir = Split-Path -Parent $IniPath
    $info = Get-UagBaselineInfo -Dir $dir
    if ($null -ne $info) { return (& $known (Get-UagProp $info 'osCompliance')) }
    $export = if ($dir) { Split-Path -Parent $dir } else { '' }
    if (-not $export -or (Split-Path -Leaf $export) -cne 'export') { return '' }
    $sp = Join-Path (Join-Path (Split-Path -Parent $export) 'state') "$(Split-Path -Leaf $dir).json"
    if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { return '' }
    try { return (& $known (Get-UagProp (Get-UagProp ((Read-Utf8File -Path $sp) | ConvertFrom-Json -Depth 20) 'exportInfo') 'osCompliance')) } catch { return '' }
}

function Get-UagExportIniProblem {
    # Why the INI of an export is not deployed from, '' when it may be
    # (0.11.22): it names the vCenter target, the OVA or another key of
    # $script:UagExportOvfKeys. This script leaves them empty in every export;
    # up to 0.11.21 it wrote what the appliance reported there, and the host
    # of a target receives the vCenter credential in the dry run already. A
    # file which cannot be read is the affair of the lint. Never a value.
    # Nor is the baseline of another row deployed, by the name its own record
    # holds: two names can give one folder name (uag/1 and uag_1).
    param([Parameter(Mandatory)][string]$IniPath, [Parameter(Mandatory)][string]$Name)
    $owner = Get-UagBaselineOwner -Dir (Split-Path -Parent $IniPath)
    if ($owner -and $owner -ine $Name) { return "the folder $(Split-Path -Parent $IniPath) holds the baseline of the row '$owner', not of ${Name}: the two names give one folder name, or the row was renamed. Nothing is deployed from it: rename one of the two rows, or delete the folder when '$owner' is no longer a row; then export again (-Mode Export -SaveBaseline), or name an INI of your own in IniFile" }
    $held = @()
    try {
        $lines = Split-UagIniText -Text (Read-UagIniText -Path (ConvertTo-UagIoPath $IniPath))
        $keys = @(Get-UagIniLineMap -Lines $lines | Where-Object { $_.Kind -eq 'key' -and [string]$_.Section -ieq 'General' } | ForEach-Object { [string]$_.Key })
        $held = @($script:UagExportOvfKeys | Where-Object { $keys -contains $_ })
    } catch { $held = @() }
    if ($held.Count -eq 0) { return '' }
    return "the export of $Name names [General] $($held -join ', ') ($IniPath): this script leaves $(if ($held.Count -eq 1) { 'this key' } else { 'these keys' }) empty in an export, so the appliance reported $(if ($held.Count -eq 1) { 'it' } else { 'them' }) to a version before 0.11.22, or somebody added $(if ($held.Count -eq 1) { 'it' } else { 'them' }). Nothing is deployed from it: export the appliance again (-Mode Export -SaveBaseline -Only $Name), and set such a key in a workbook column '[General] <key>'. When the appliance is off already, name a copy of this INI you have read in IniFile"
}

function Resolve-UagRowSource {
    # Where a Deploy or Cycle row takes its INI from. Pure but for reading
    # folders. Returns Kind ('ini': the kept INI of IniFile, as before;
    # 'baseline'; 'run': the newest export of a run folder; 'none'), Path,
    # SourceName (the row whose export it is, '' for a kept INI), Notes
    # (lines for the plan) and Error ('' or why the row has no INI).
    # -RowNames: the Name of every row of the workbook, for CloneFrom.
    # -BeforeRun (0.11.6): on a resume, the name of the run folder being
    # resumed; the run-folder fallback reads only the folders before it
    # (Find-UagRunExportIni). -BeforeRunDir (0.11.6): the folder itself, so before is told by the start each
    # manifest records and not by the names alone. Missing: with Kind 'none', the short
    # reason when the source is a file not found (IniFile names a file not
    # there, or no export of the row is left), '' for an error of the
    # workbook (a wildcard, a CloneFrom naming no row, no Name); main then
    # takes the prepared INI of the run being resumed (Find-UagRunPreparedIni).
    param([Parameter(Mandatory)]$Row, [string]$IniRoot, [string]$BaselineRoot, [string]$OutputRoot, [AllowEmptyCollection()][string[]]$RowNames = @(), [string]$BeforeRun = '', [string]$BeforeRunDir = '')
    $notes = [System.Collections.Generic.List[string]]::new()
    $done = { param([string]$kind, [string]$path, [string]$source, [string]$err, [string]$missing = '')
              return [pscustomobject]@{ Kind = $kind; Path = $path; SourceName = $source; Notes = @($notes); Error = $err; Missing = $missing } }
    $iniFile = ([string](Get-UagProp $Row 'IniFile')).Trim()
    $clone = ([string](Get-UagProp $Row 'CloneFrom')).Trim()
    $name = [string](Get-UagProp $Row 'Name')
    if ($iniFile) {
        if ($clone) { $notes.Add("CloneFrom '$clone' is not used: IniFile names the INI of the row") }
        if ($iniFile -match '[*?\[\]]') { return (& $done 'none' '' '' 'IniFile holds a wildcard character; name one file') }
        $p = Resolve-UagIniPath -IniFile $iniFile -IniRoot $IniRoot
        if (-not $p) { $nf = "IniFile not found: $(if ([IO.Path]::IsPathRooted($iniFile)) { $iniFile } else { Join-Path $IniRoot $iniFile })"; return (& $done 'none' '' '' $nf $nf) }
        return (& $done 'ini' $p '' '')
    }
    $source = $name
    if ($clone -and $clone -ine $name) {
        $hit = @($RowNames | Where-Object { [string]$_ -ieq $clone })
        if ($hit.Count -eq 0) { return (& $done 'none' '' '' "CloneFrom '$clone' names no row of the workbook (the Name of a row is expected)") }
        $source = [string]$hit[0]
    }
    if (-not $source) { return (& $done 'none' '' '' 'IniFile is blank and the row has no Name to find an export by') }
    $dir = if ($BaselineRoot) { Get-UagBaselineDir -BaselineRoot $BaselineRoot -Name $source } else { '' }
    $ini = Find-UagExportIni -Dir $dir
    if ($ini) {
        $bad = Get-UagExportIniProblem -IniPath $ini -Name $source
        if ($bad) { return (& $done 'none' '' $source $bad) }
        $info = Get-UagBaselineInfo -Dir $dir
        $when = if ($info -and [string](Get-UagProp $info 'savedAt')) { " (saved $([string](Get-UagProp $info 'savedAt')))" } else { '' }
        $notes.Add("deploys from the baseline of $source${when}: $ini")
        return (& $done 'baseline' $ini $source '')
    }
    $run = Find-UagRunExportIni -OutputRoot $OutputRoot -Name $source -BeforeRun $BeforeRun -BeforeRunDir $BeforeRunDir
    # 0.11.6: one note per run folder passed over (a -Redact or -AdminUIINI export, an
    # export which did not complete, records which cannot tell), newest first, before the note
    # of the run folder used. The notes go to no log, so the error below counts them.
    $passed = @(if ($run) { @($run.Skipped) | Where-Object { $_ } })
    foreach ($n in $passed) { $notes.Add([string]$n) }
    if ($run -and [string]$run.Path) {
        $bad = Get-UagExportIniProblem -IniPath ([string]$run.Path) -Name $source
        if ($bad) { return (& $done 'none' '' $source $bad) }
        $notes.Add("no baseline of $source yet: the newest export of a run folder is used ($($run.Path)). -Mode Export -SaveBaseline makes an export the baseline")
        return (& $done 'run' ([string]$run.Path) $source '')
    }
    $where = if ($dir) { $dir } else { 'no baseline folder' }
    $runsText = if ($OutputRoot) { Join-Path $OutputRoot 'runs' } else { 'the output folder' }
    # 0.11.6: on a resume the run folders holding an export of the
    # row which started at or after the run being resumed are not read, and no note names them.
    # When nothing else is left the error counts them: it no longer claims no export exists.
    $later = if ($run) { [int](Get-UagProp $run 'Later') } else { 0 }
    if ($later -gt 0) {
        $passedText = if ($passed.Count -gt 0) { " $($passed.Count) older run folder(s) holding one were passed over (the notes of the INI checks say why)." } else { '' }
        return (& $done 'none' '' $source "IniFile is blank and no export of $source from before the run being resumed was found: no baseline ($where), and $later run folder(s) under $runsText holding an export of it started at or after the run being resumed and were not read (a resume deploys from what its dry run could read).$passedText Save one with -Mode Export -SaveBaseline -Only $source, or name a kept INI in IniFile" `
                       "no baseline, and no export of $source from before the run being resumed")
    }
    if ($passed.Count -gt 0) {
        return (& $done 'none' '' $source "IniFile is blank and no export of $source fit to deploy from was found: no baseline ($where), and the $($passed.Count) run folder(s) under $runsText holding an export of it were passed over (the notes of the INI checks say why). Save one with -Mode Export -SaveBaseline -Only $source, or name a kept INI in IniFile" `
                       "no baseline, and no export of $source fit to deploy from")
    }
    return (& $done 'none' '' $source "IniFile is blank and no export of $source was found: no baseline ($where) and no export in a run folder under $runsText. Save one with -Mode Export -SaveBaseline -Only $source, or name a kept INI in IniFile" `
                   "no baseline and no export of $source in a run folder")
}

function Find-UagRunPreparedIni {
    # The prepared INI a run folder holds for a row (deploy/<Name>/
    # *.prepared.ini, Save-UagPreparedIni), when it holds exactly one. '' for none,
    # for several (the VM name of the row changed between two preparations,
    # so which one the run deploys is not known) and for a folder which
    # cannot be read. Read only; never throws.
    param([string]$RunDir, [string]$Name)
    if (-not $RunDir -or -not $Name) { return '' }
    try {
        $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value $Name)
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return '' }
        $f = @(Get-ChildItem -LiteralPath $dir -Filter '*.prepared.ini' -File -ErrorAction Stop)
        if ($f.Count -eq 1) { return [string]$f[0].FullName }
    } catch { $null = $_ }
    return ''
}

function Get-UagRowIniPath {
    # The INI of a row for the checks which read every enabled row (two rows
    # on one name or address, the vCenter servers of a run): the path main
    # resolved for it (the property IniPath, 0.11.0), else the file its
    # IniFile names, as before. '' when the row has none.
    param($Row, [string]$IniRoot)
    $p = [string](Get-UagProp $Row 'IniPath')
    if ($p) { return $p }
    $f = [string](Get-UagProp $Row 'IniFile')
    if (-not $f -or $f -match '[*?\[\]]') { return '' }
    return [string](Resolve-UagIniPath -IniFile $f -IniRoot $IniRoot)
}

function Get-UagRowIniLabel {
    # How a message names the INI of a row: its IniFile, else the export it
    # deploys from ('the export of UAG1').
    param($Row)
    $f = [string](Get-UagProp $Row 'IniFile')
    if ($f) { return $f }
    $src = [string](Get-UagProp $Row 'SourceName')
    if ($src) { return "the export of $src" }
    return [string](Get-UagProp $Row 'Name')
}

function Resolve-UagDeployPackage {
    # Omnissa's package: uagdeploy.ps1 with uagdeploy.psm1 next to it (the
    # child runs in its folder, so the INI's relative paths resolve from
    # there) and the OVF Tool path per OS. The package looks in its own two
    # places only (uagdeploy.ps1 26.09 lines 53-54); macOS installs the tool
    # elsewhere, so a note says what to link. 0.10.0: the parameter block of the script in use is parsed
    # (never run) for -noSSLVerify, the stock switch handing --noSSLVerify to
    # OVF Tool. NoSslVerifySupported says whether the script declares it;
    # NoSslVerify is the decision for this run (declared, and no
    # -VerifyVCenterCertificate), the value of the launchers' context field of
    # the same name; a package without the switch gets a note unless the run
    # verifies the certificate anyway. Returns ScriptPath, Dir, OvfToolPath,
    # Notes, NoSslVerifySupported and NoSslVerify.
    # 0.11.8: the same parse for -newAdminUserPwd (line 19 of the 26.09
    # script): NewAdminUserPwdSupported says whether the [AdminUserN]
    # passwords can be pre-answered (else the child asks for each, as the
    # module does).
    param([string]$UagDeployScript, [string]$OvfToolPath, [switch]$VerifyOva, [switch]$VerifyVCenterCertificate)
    $notes = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($UagDeployScript)) {
        # The one rule of every guided question: asked on a console
        # without -NoGuide, the path question of the guided run; else the error.
        if (-not (Test-UagGuide)) { throw 'No deployment script: pass -UagDeployScript <path to uagdeploy.ps1>.' }
        $UagDeployScript = Read-UagGuidedDeployScript
    }
    if (-not (Test-Path -LiteralPath $UagDeployScript -PathType Leaf)) { throw "uagdeploy.ps1 not found: $UagDeployScript" }
    $scriptPath = (Resolve-Path -LiteralPath $UagDeployScript).ProviderPath
    $dir = Split-Path -Parent $scriptPath
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'uagdeploy.psm1') -PathType Leaf)) { throw "uagdeploy.psm1 is not next to $scriptPath; the package needs both files in one folder." }
    $pkgOvf = if ($IsWindows) { 'C:\Program Files\VMware\VMware OVF Tool\ovftool.exe' } else { '/usr/bin/ovftool' }
    # The path the uagdeploy.ps1 in use looks at: the stock values above (26.09
    # lines 53-54), or whatever an edited copy says (0.7.2; the macOS one-line edit).
    try {
        $varName = if ($IsWindows) { 'winOvftoolPath' } else { 'unixOvftoolPath' }
        $pat = '(?m)^\s*\$' + $varName + '\s*=\s*["'']([^"'']+)["'']'
        if ([IO.File]::ReadAllText($scriptPath) -match $pat) { $pkgOvf = $Matches[1] }
    } catch { $null = $_ }
    if (-not (Test-Path -LiteralPath $pkgOvf)) { $notes.Add("uagdeploy.ps1 looks for OVF Tool at '$pkgOvf' and exits without it. Install it there, add a symlink, or edit the path in uagdeploy.ps1 (macOS installs it elsewhere).") }
    if (-not $OvfToolPath) {
        $OvfToolPath = if (Test-Path -LiteralPath $pkgOvf -PathType Leaf) { $pkgOvf } elseif ($IsWindows) { $pkgOvf } elseif ($IsMacOS) { '/Applications/VMware OVF Tool/ovftool' } else { '/usr/bin/ovftool' }
        $inPath = Get-Command ovftool -ErrorAction SilentlyContinue
        if ($inPath -and -not (Test-Path -LiteralPath $OvfToolPath)) { $OvfToolPath = $inPath.Source }
    }
    if ($VerifyOva -and -not (Test-Path -LiteralPath $OvfToolPath)) { throw "-VerifyOva needs OVF Tool; not found at $OvfToolPath (pass -OvfToolPath)." }
    $declared = [bool](Test-UagScriptParameter -Path $scriptPath -Name 'noSSLVerify')
    if (-not $declared -and -not $VerifyVCenterCertificate) {
        $notes.Add('the uagdeploy.ps1 in use declares no -noSSLVerify parameter (the 26.09 script does), so the switch is not passed: OVF Tool checks the vCenter certificate itself and may ask to accept its fingerprint in the child.')
    }
    $nauDeclared = [bool](Test-UagScriptParameter -Path $scriptPath -Name 'newAdminUserPwd')
    return [pscustomobject]@{ ScriptPath = $scriptPath; Dir = $dir; OvfToolPath = $OvfToolPath; Notes = @($notes)
                              NoSslVerifySupported = $declared; NoSslVerify = ($declared -and -not $VerifyVCenterCertificate)
                              NewAdminUserPwdSupported = $nauDeclared }
}

# -----------------------------------------------------------------------------
#  The prepared INI (0.10.0)
# -----------------------------------------------------------------------------
# The administrator's INI is never written. Before the lint, the text of each
# selected row's INI is read once and edited line by line in memory: -OvaPath
# on 'source', the vSphere keys still missing ('target', 'ds', the network
# keys of the deploymentOption) from the placement of the appliance being
# replaced or from numbered lists, the Workspace ONE Intelligence pointer, or
# the Intelligence sections left out. The result is the prepared text. A dry
# run keeps it in memory; the apply writes it to
# deploy/<Name>/<vm>.prepared.ini in the run folder; a resumed run reads this
# file again and asks nothing. The lint, the plan, the launch copy and check 7
# read the prepared text; the plan keeps the administrator's path as its
# source (Plan.Path) and lists every fill with its origin.

function Read-UagIniText {
    # The text of an INI file for the line edits, decoded so the prepared text
    # can leave byte for byte: a UTF-8 file keeps its byte order mark as the
    # first character (Get-UagIniLineMap sets it apart, and a UTF-8 write
    # without a mark gives the three bytes back); a UTF-16 file is decoded by
    # its mark and leaves as UTF-8.
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return [IO.File]::ReadAllText($Path) }
    return [Text.UTF8Encoding]::new($false).GetString($bytes)
}

function Get-UagIniEncodingProblem {
    # '' when the file is UTF-8 text (or UTF-16 by its byte order mark), else
    # a few words naming the first line with a byte which is no UTF-8 text:
    # the sign of an INI saved in a legacy code page (Windows-1252 and the
    # like). Read-UagIniText decodes such a byte as the replacement character
    # U+FFFD, so a prepared copy would differ from its source in lines the
    # preparation never touched; Get-UagPreparedIni refuses to copy such a
    # file. PowerShell 7 reads the administrator's own file the same way, in
    # the lint and in the module, which the lint warns about.
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return '' }
    $strict = [Text.UTF8Encoding]::new($false, $true)
    try { $null = $strict.GetString($bytes); return '' } catch { $null = $_ }
    # The line: the bytes are split at each line feed and decoded one line at a time.
    $line = 1; $start = 0
    for ($i = 0; $i -le $bytes.Length; $i++) {
        if ($i -lt $bytes.Length -and $bytes[$i] -ne 0x0A) { continue }
        try { $null = $strict.GetString($bytes, $start, $i - $start) } catch { return "line $line holds a byte which is no UTF-8 text" }
        $line++; $start = $i + 1
    }
    return 'the file holds a byte which is no UTF-8 text'
}

function ConvertTo-UagVCenterAddress {
    # '-VCenter host[:port]', or the typed answer of the vCenter question, as
    # HostName and Port (443 when none is written). A scheme and a path
    # written by habit are taken off. Nothing for a text naming no host, and
    # nothing for a text with an '@': a user name, and maybe a password,
    # before the host is never taken off in silence (Resolve-UagVCenterAddress
    # refuses such a value and says why).
    param([AllowEmptyString()][string]$Text)
    $t = ([string]$Text).Trim() -replace '^(?i)(?:https?|vi)://', ''
    if ($t.Contains('@')) { return }
    $slash = $t.IndexOf('/'); if ($slash -ge 0) { $t = $t.Substring(0, $slash) }
    if ($t -notmatch '^(?<h>[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?)(?::(?<p>\d{1,5}))?$') { return }
    $port = 443
    if ($Matches['p']) { $port = [int]$Matches['p'] }
    if ($port -lt 1 -or $port -gt 65535) { return }
    return [pscustomobject]@{ HostName = [string]$Matches['h']; Port = $port }
}

function Resolve-UagVCenterAddress {
    # '-VCenter', or the typed answer of the vCenter question, judged before
    # it is used, echoed or recorded. Returns Ok, Address (the host, with
    # ':port' when the port is not 443: the one form the context, the
    # manifest and the command line of a guided run keep), HostName, Port and
    # Problem (one plain sentence when not Ok).
    # A value with an '@' carries a user name, and maybe a password, before
    # its host (a pasted vi:// locator, user:password@host): it is refused
    # and never repeated. A value naming no host is repeated in the problem
    # only when it holds neither '@' nor ':', so a 'user:password' typed by
    # mistake reaches no console line and no log.
    param([AllowNull()][AllowEmptyString()][string]$Text, [string]$What = '-VCenter')
    $t = ([string]$Text).Trim().Trim('"').Trim("'").Trim()
    $bad = { param([string]$problem) return [pscustomobject]@{ Ok = $false; Address = ''; HostName = ''; Port = 0; Problem = $problem } }
    if ($t.Contains('@')) {
        return (& $bad "$What carries a user name or a password before its host (the value is not repeated here). Give the host name alone, or host:port: the value is written to the files of the run, and the credential travels through -VCenterCredential or its prompt")
    }
    $a = ConvertTo-UagVCenterAddress -Text $t
    if (-not $a) {
        $shown = if ($t -and -not $t.Contains(':')) { " '$t'" } else { '' }
        return (& $bad "$What$shown is not a host name or host:port (for example vc.example.test or vc.example.test:443)")
    }
    $addr = if ([int]$a.Port -eq 443) { [string]$a.HostName } else { "$($a.HostName):$($a.Port)" }
    return [pscustomobject]@{ Ok = $true; Address = $addr; HostName = [string]$a.HostName; Port = [int]$a.Port; Problem = '' }
}

function Get-UagPreparationSession {
    # One vCenter session per host:port for the preparation of every row,
    # kept in the context (Sessions) and closed by
    # Close-UagPreparationSessions. A login refused once is not tried again
    # for a later row, nor by the VM-name lookup after the preparation
    # (Invoke-UagVCenterLookup -PrepareContext): every failed login counts
    # against the account. Returns VcHost, Port, Token, Error ('' when the
    # session is open) and Failed (the login itself was refused).
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$VcHost, [int]$Port = 443, [Parameter(Mandatory)][pscredential]$Credential)
    if (-not $Context.ContainsKey('Sessions') -or $null -eq $Context.Sessions) { $Context['Sessions'] = @{} }
    $key = "${VcHost}:${Port}".ToLowerInvariant()
    $s = if ($Context.Sessions.ContainsKey($key)) { $Context.Sessions[$key] } else { $null }
    # A session closed after an earlier round of rows is opened again; a refused login is not.
    if ($null -eq $s -or (-not $s.Token -and -not $s.Failed)) {
        $s = @{ VcHost = $VcHost; Port = $Port; Token = ''; Error = ''; Failed = $false }
        Write-UagVCenterHostList -Targets @("${VcHost}:${Port}") -UserName ([string]$Credential.UserName)
        try { $s.Token = [string](Get-UagVCenterSession -VcHost $VcHost -Port $Port -Credential $Credential); Write-UagVcFlavorNote -VcHost $VcHost -Port $Port }
        catch { $s.Error = Protect-Text ([string]$_.Exception.Message); $s.Failed = $true }
        if (-not $s.Token -and -not $s.Error) { $s.Error = 'no session token'; $s.Failed = $true }
        $Context.Sessions[$key] = $s
    }
    return [pscustomobject]$Context.Sessions[$key]
}

$script:UagVcHostsShown = @{}

function Write-UagVCenterHostList {
    # The vCenter servers a run's one vCenter credential is sent to (HTTP
    # Basic at each login), named before the first login to them (0.10.1): host:port and the user name of the credential
    # ('the user still to be entered' before the prompt). A host already
    # named in this process is not repeated alone; a list of several is
    # printed whole whenever it names a host not shown before. -Targets:
    # 'host:port' entries. No secret is printed.
    # Per-host credentials: each server is named with
    # the user going to it, the user of the credential the table holds for
    # the host (Get-UagVcMappedCredential: -VCenterCredentialByHost and the
    # answers of this run), else -UserName, the user of the default one.
    param([AllowEmptyCollection()][string[]]$Targets = @(), [AllowEmptyString()][string]$UserName = '')
    $list = @($Targets | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() } | Sort-Object -Unique)
    if ($list.Count -eq 0) { return }
    $new = @($list | Where-Object { -not $script:UagVcHostsShown.ContainsKey($_) })
    if ($new.Count -eq 0) { return }
    foreach ($h in $list) { $script:UagVcHostsShown[$h] = $true }
    $defaultUser = [string]$UserName
    $who = {
        param([string]$target)
        $a = ConvertTo-UagVCenterAddress -Text $target
        $m = if ($a) { Get-UagVcMappedCredential -VcHost ([string]$a.HostName) -Port ([int]$a.Port) } else { $null }
        $u = if ($m) { [string]$m.UserName } else { $defaultUser }
        if ($u) { return "user '$u'" }
        return 'the user still to be entered'
    }
    if ($list.Count -eq 1) { Write-UiText "  vCenter login: $($list[0]) ($(& $who $list[0]))" }
    else { Write-UiText "  vCenter logins: $(@($list | ForEach-Object { "$_ ($(& $who $_))" }) -join ', ')" }
}

function Close-UagPreparationSessions {
    # The vCenter sessions of the preparation, logged out (best effort). The
    # dispatch calls this once, after the last row is prepared, in a finally.
    # A refused login stays on record, so nothing tries it again.
    param([Parameter(Mandatory)][hashtable]$Context)
    if (-not $Context.ContainsKey('Sessions') -or $null -eq $Context.Sessions) { return }
    foreach ($s in @($Context.Sessions.Values)) {
        if ($s.Token) {
            Close-UagVCenterSession -VcHost ([string]$s.VcHost) -Port ([int]$s.Port) -Token ([string]$s.Token)
            $s.Token = ''
        }
    }
}

function Add-UagPreparedFill {
    # One key set in the prepared text (Set-UagIniLineValue) with its record
    # for the plan: Section, Key, Value, Origin (where the value comes from,
    # in one sentence: the run log and the state file keep it), Source,
    # SourceDetail and Detail (0.11.5: the same facts for the block of the
    # plan, Get-UagPreparedLines: the source names the group the key is
    # listed under, its detail is said once in the heading of the group, and
    # the detail of the key stands in parentheses behind the value), Action
    # and Previous. The line map of the work object follows the edit: Origin
    # of the work object holds, per line of the prepared text, the line
    # number of the administrator's INI, or 0 for a line the preparation
    # added. Returns the action.
    param([Parameter(Mandatory)][hashtable]$Work, [Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Key,
          [Parameter(Mandatory)][string]$Value, [Parameter(Mandatory)][string]$Origin,
          [AllowEmptyString()][string]$Source = '', [AllowEmptyString()][string]$SourceDetail = '', [AllowEmptyString()][string]$Detail = '')
    $r = Set-UagIniLineValue -Lines $Work.Lines -Section $Section -Key $Key -Value $Value
    switch ([string]$r.Action) {
        'inserted'      { $Work.Origin.Insert([int]$r.LineNumber - 1, 0) }
        'section-added' { while ($Work.Origin.Count -lt @($r.Lines).Count) { $Work.Origin.Add(0) } }
    }
    $Work.Lines = [string[]]$r.Lines
    # The value replaced is kept for the record with the user information of a URL hidden: a password may sit there.
    $Work.Fills.Add([pscustomobject]@{ Section = $Section; Key = $Key; Value = $Value; Origin = $Origin; Source = $Source; SourceDetail = $SourceDetail; Detail = $Detail
                                       Action = [string]$r.Action; Previous = (Hide-UagUrlUserInfo ([string]$r.Previous) -Value) })
    return [string]$r.Action
}

function Add-UagPreparedDrop {
    # One section left out of the prepared text (Remove-UagIniLineSection)
    # with its record for the plan: Section, Reason and Keys. The line map
    # follows: the lines kept are lined up, in order, with the lines before
    # the edit. Returns $true when the section was there.
    param([Parameter(Mandatory)][hashtable]$Work, [Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Reason)
    $before = [string[]]$Work.Lines
    $r = Remove-UagIniLineSection -Lines $before -Section $Section
    if (-not $r.Found) { return $false }
    $kept = [string[]]$r.Lines
    $map = [System.Collections.Generic.List[int]]::new()
    $i = 0
    for ($j = 0; $j -lt $kept.Count; $j++) {
        $want = $kept[$j].TrimStart([char]0xFEFF)
        while ($i -lt $before.Count -and $before[$i].TrimStart([char]0xFEFF) -cne $want) { $i++ }
        if ($i -lt $before.Count) { $map.Add([int]$Work.Origin[$i]); $i++ } else { $map.Add(0) }
    }
    $Work.Lines = $kept
    $Work.Origin = $map
    $Work.Dropped.Add([pscustomobject]@{ Section = $Section; Reason = $Reason; Keys = @($r.Keys) })
    return $true
}

function Get-UagPlacementSummary {
    # A placement in one line (the discovered one, or the answers of the
    # lists): 'datacenter DC1, cluster C1 (DRS off), host esx1, datastore DS1,
    # netInternet = DMZ'. Parts without a value are left out.
    param($Placement)
    if ($null -eq $Placement) { return '' }
    $parts = [System.Collections.Generic.List[string]]::new()
    $dc = [string](Get-UagProp $Placement 'Datacenter'); $cl = [string](Get-UagProp $Placement 'Cluster')
    $hn = [string](Get-UagProp $Placement 'HostName'); $ds = [string](Get-UagProp $Placement 'Datastore')
    $drs = Get-UagProp $Placement 'DrsEnabled'
    if ($dc) { $parts.Add("datacenter $dc") }
    # 0.11.3: the VM folder, when one was found or chosen.
    $vf = [string](Get-UagProp $Placement 'VmFolder')
    if ($vf) { $parts.Add("VM folder $vf") }
    if ($cl) { $parts.Add("cluster $cl$(if ($drs -eq $false) { ' (DRS off)' })") }
    if ($hn) { $parts.Add("host $hn") }
    if ($ds) { $parts.Add("datastore $ds") }
    $nets = Get-UagProp $Placement 'Networks'
    if ($nets -is [System.Collections.IDictionary]) { foreach ($k in @($nets.Keys)) { if ([string]$nets[$k]) { $parts.Add("$k = $($nets[$k])") } } }
    return ($parts -join ', ')
}

function Get-UagPlacementLines {
    # The discovered placement of the appliance being replaced, as the lines
    # a guided run prints before its question: a head line, then one aligned line per part, a network per line.
    # A part vCenter did not give reads 'not found'. The caller prints the
    # lines as they are (no wrapping, so the columns stay).
    param([Parameter(Mandatory)]$Placement, [string]$VcHost)
    $u = { param($v) if ([string]$v) { return [string]$v } return 'not found' }
    $drs = if ($Placement.DrsEnabled -eq $false) { ' (DRS off: OVF Tool needs the ESXi host)' } elseif ($Placement.DrsEnabled -eq $true) { ' (DRS on)' } else { '' }
    $nets = @(foreach ($k in @($Placement.Networks.Keys)) { if ([string]$Placement.Networks[$k]) { "$k = $($Placement.Networks[$k])" } })
    if ($nets.Count -eq 0) { $nets = @('not found') }
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add("  The appliance being replaced, VM '$($Placement.VmName)' ($($Placement.VmId), $($Placement.PowerState)), in vCenter ${VcHost}:")
    $out.Add("    datacenter : $(& $u $Placement.Datacenter)")
    # 0.11.3: the VM folder, when the placement was read with it.
    if ([bool](Get-UagProp $Placement 'VmFolderAsked')) {
        $vf = if (-not [bool](Get-UagProp $Placement 'VmFolderKnown')) { 'not read' }
              elseif ([string](Get-UagProp $Placement 'VmFolder')) { [string]$Placement.VmFolder }
              else { '(none: the top level of the datacenter)' }
        $out.Add("    VM folder  : $vf")
    }
    $out.Add("    cluster    : $(& $u $Placement.Cluster)$(if ($Placement.Cluster) { $drs })")
    $out.Add("    ESXi host  : $(& $u $Placement.HostName)")
    $out.Add("    datastore  : $(& $u $Placement.Datastore)")
    for ($i = 0; $i -lt $nets.Count; $i++) { $out.Add("    $(if ($i -eq 0) { 'networks   : ' } else { '             ' })$($nets[$i])") }
    return @($out)
}

function Get-UagDatacenterFolder {
    # The vCenter folder above a datacenter, for a built target (the API does
    # not give it): -DatacenterFolder when given; else, in a guided run, one
    # question per datacenter (Enter means the top level), remembered for the
    # following rows; else the top level, with Assumed set so the plan says
    # so. Returns Folder and Assumed.
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Datacenter, [switch]$Interactive)
    $given = if ($Context.ContainsKey('DatacenterFolder') -and $null -ne $Context.DatacenterFolder) { ([string]$Context.DatacenterFolder).Trim().Trim('/') } else { '' }
    if ($given -or ($Context.ContainsKey('DatacenterFolderGiven') -and $Context.DatacenterFolderGiven)) { return [pscustomobject]@{ Folder = $given; Assumed = $false } }
    if (-not $Context.ContainsKey('Answers') -or $null -eq $Context.Answers) { $Context['Answers'] = @{} }
    if (-not $Context.Answers.ContainsKey('DatacenterFolder')) { $Context.Answers['DatacenterFolder'] = @{} }
    $id = $Datacenter.ToLowerInvariant()
    if ($Context.Answers.DatacenterFolder.ContainsKey($id)) { return [pscustomobject]@{ Folder = [string]$Context.Answers.DatacenterFolder[$id]; Assumed = $false } }
    if ($Interactive) {
        $a = ([string](Read-UiInput -Prompt "vCenter folder above the datacenter '$Datacenter', as the vSphere Client shows it (for example Prod/Site A; Enter means the top level)")).Trim().Trim('/')
        $Context.Answers.DatacenterFolder[$id] = $a
        return [pscustomobject]@{ Folder = $a; Assumed = $false }
    }
    return [pscustomobject]@{ Folder = ''; Assumed = $true }
}

function Read-UagPlacementAnswers {
    # The numbered lists of a guided run for
    # the keys of -Keys still without a value: the datacenter (taken without
    # a question when vCenter has one), then for 'target' the cluster, the
    # ESXi host when DRS is off on it or when the datacenter has no cluster,
    # for 'ds' the datastore, and one port group per network key (a network
    # may be skipped: the stock script hands OVF Tool only the networks the
    # INI names). -Start is a placement whose values become the defaults.
    # Returns a placement in the shape of Get-UagVmPlacement (Datacenter,
    # DatacenterId, Cluster, ClusterId, DrsEnabled, HostName, Datastore,
    # Networks) with the answered parts set, and Notes. Read-UiChoice throws
    # when no answer arrives; the caller turns it into a clean stop. Source
    # of the lists: UAG-Replace.
    # 0.11.3, -WithFolder: with 'target' among the keys, the VM folders of
    # the datacenter are listed too (Get-UagVcVmFolderList), by their path;
    # entry 0 is the top level of the datacenter, which needs no folder key.
    # A list which cannot be read is one note, and no folder is set.
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string[]]$Keys, [string]$VmName, $Start, [switch]$WithFolder)
    $notes = [System.Collections.Generic.List[string]]::new()
    $p = [ordered]@{ Datacenter = ''; DatacenterId = ''; Cluster = ''; ClusterId = ''; DrsEnabled = $null; HostName = ''; Datastore = ''
                     Networks = [ordered]@{ netInternet = ''; netManagementNetwork = ''; netBackendNetwork = '' }
                     VmFolderAsked = $false; VmFolderKnown = $false; VmFolder = ''; VmFolderNote = ''; Notes = @() }
    $h = [string]$Session.VcHost; $pt = [int]$Session.Port; $tok = [string]$Session.Token
    $at = {
        param([object[]]$items, [string]$name)
        if (-not $name) { return -1 }
        for ($i = 0; $i -lt $items.Count; $i++) { if ([string]$items[$i].Name -eq $name) { return $i } }
        return -1
    }
    $from = { param([string]$n) return [string](Get-UagProp $Start $n) }
    $dcs = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind datacenter)
    if ($dcs.Count -eq 0) {
        $notes.Add("vCenter $h lists no datacenter for this account; nothing can be chosen")
        $p['Notes'] = @($notes); return [pscustomobject]$p
    }
    $dc = $null
    if ($dcs.Count -eq 1) { $dc = $dcs[0]; Write-UiText "  datacenter: $($dc.Name) (the only one in vCenter $h)" }
    else { $dc = Read-UiChoice -Title "Datacenter in vCenter $h for the new $VmName" -Items $dcs -Describe { $_.Name } -Default (& $at $dcs (& $from 'Datacenter')) }
    $p['Datacenter'] = [string]$dc.Name; $p['DatacenterId'] = [string]$dc.Id
    if ('target' -in $Keys) {
        $cls = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind cluster -DatacenterId $dc.Id)
        $pick = $null
        if ($cls.Count -gt 0) {
            $pick = Read-UiChoice -Title "Cluster in datacenter '$($dc.Name)' (the new $VmName is deployed to it)" -Items $cls -Default (& $at $cls (& $from 'Cluster')) -AllowSkip -SkipLabel 'no cluster: one standalone ESXi host of this datacenter' `
                        -Describe { "$($_.Name)   (DRS $(if ($_.DrsEnabled -eq $true) { 'on' } elseif ($_.DrsEnabled -eq $false) { 'off' } else { 'unknown' }))" }
        }
        if ($null -ne $pick -and $pick -isnot [string]) {
            $p['Cluster'] = [string]$pick.Name; $p['ClusterId'] = [string]$pick.Id; $p['DrsEnabled'] = $pick.DrsEnabled
            if ($pick.DrsEnabled -eq $false) {
                Write-UiNote "  DRS is off on cluster '$($pick.Name)': OVF Tool needs one ESXi host of it."
                $hosts = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind host -ClusterId $pick.Id)
                $hh = Read-UiChoice -Title "ESXi host in cluster '$($pick.Name)' for the new $VmName" -Items $hosts -Default (& $at $hosts (& $from 'HostName')) -Describe { "$($_.Name)   ($($_.ConnectionState), $($_.PowerState))" }
                if ($null -ne $hh) { $p['HostName'] = [string]$hh.Name; $p['HostId'] = [string]$hh.Id }
                else { $notes.Add("vCenter $h lists no ESXi host in cluster '$($pick.Name)' for this account; with DRS off the target cannot be named") }
            }
        } else {
            $hosts = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind host -DatacenterId $dc.Id)
            $hh = Read-UiChoice -Title "ESXi host in datacenter '$($dc.Name)' for the new $VmName" -Items $hosts -Default (& $at $hosts (& $from 'HostName')) -Describe { "$($_.Name)   ($($_.ConnectionState), $($_.PowerState))" }
            if ($null -ne $hh) { $p['HostName'] = [string]$hh.Name; $p['HostId'] = [string]$hh.Id }
            else { $notes.Add("vCenter $h lists no cluster and no ESXi host in datacenter '$($dc.Name)' for this account; target stays unset") }
        }
        # 0.11.3: the VM folder of the new appliance, inside the datacenter chosen.
        if ($WithFolder) {
            $p['VmFolderAsked'] = $true
            $fl = $null
            try { $fl = Get-UagVcVmFolderList -VcHost $h -Port $pt -Token $tok -DatacenterId ([string]$dc.Id) }
            catch { $p['VmFolderNote'] = "the VM folders of datacenter '$($dc.Name)' could not be read ($(Protect-Text ([string]$_.Exception.Message)))" }
            if ($null -ne $fl) {
                $list = @($fl.Folders)
                if (-not [string]$fl.RootId) { $p['VmFolderNote'] = "vCenter $h names no VM folder for datacenter '$($dc.Name)'" }
                elseif ($list.Count -eq 0) {
                    $p['VmFolderKnown'] = $true
                    Write-UiText "  VM folder: datacenter '$($dc.Name)' holds no VM folder; the new $VmName goes to its top level"
                } else {
                    if ($fl.Truncated) { Write-UiNote "  [note] datacenter '$($dc.Name)' holds more VM folders than the $($list.Count) listed here; a folder not listed is named in the INI ([General] folder) or in a workbook column of this name" }
                    # The folder of the VM being replaced is the default, when it sits in this datacenter.
                    $def = -1
                    if ([string](& $from 'Datacenter') -eq [string]$dc.Name) {
                        $was = [string](& $from 'VmFolder')
                        if ($was) { for ($i = 0; $i -lt $list.Count; $i++) { if ([string]$list[$i].Path -eq $was) { $def = $i; break } } }
                    }
                    $pf = Read-UiChoice -Title "VM folder in datacenter '$($dc.Name)' for the new $VmName" -Items $list -Default $def -AllowSkip -SkipLabel "no folder: the top level of datacenter '$($dc.Name)'" -Describe { $_.Path }
                    if ($null -ne $pf -and $pf -isnot [string]) { $p['VmFolder'] = [string]$pf.Path }
                    $p['VmFolderKnown'] = $true
                }
            }
        }
    }
    if ('ds' -in $Keys) {
        $dss = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind datastore -DatacenterId $dc.Id)
        $d = Read-UiChoice -Title "Datastore in datacenter '$($dc.Name)' for the new $VmName" -Items $dss -Default (& $at $dss (& $from 'Datastore')) `
                -Describe { "$($_.Name)   ($($_.Type)$(if ($null -ne $_.FreeSpaceGB) { ", $($_.FreeSpaceGB) GB free" }))" }
        if ($null -ne $d) { $p['Datastore'] = [string]$d.Name } else { $notes.Add("vCenter $h lists no datastore in datacenter '$($dc.Name)' for this account; ds stays unset") }
    }
    $netKeys = @($Keys | Where-Object { $script:UagNetKeyLabels.ContainsKey($_) })
    if ($netKeys.Count -gt 0) {
        $nets = @(Get-UagVCenterList -VcHost $h -Port $pt -Token $tok -Kind network -DatacenterId $dc.Id)
        $startNets = Get-UagProp $Start 'Networks'
        foreach ($k in $netKeys) {
            $was = if ($startNets -is [System.Collections.IDictionary] -and $startNets.Contains($k)) { [string]$startNets[$k] } else { '' }
            $n = Read-UiChoice -Title "Port group for the $($script:UagNetKeyLabels[$k]) network of the new $VmName" -Items $nets -Default (& $at $nets $was) -AllowSkip -SkipLabel "skip (leave $k unset)" -Describe { "$($_.Name)   ($($_.Type))" }
            if ($null -ne $n -and $n -isnot [string]) { $p['Networks'][$k] = [string]$n.Name }
        }
    }
    $p['Notes'] = @($notes)
    return [pscustomobject]$p
}

function Get-UagPreparedIniPath {
    # deploy/<Name>/<vm>.prepared.ini in a run folder: the prepared INI of a
    # row, next to its transcript and its launch copy.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$VmName)
    return (Join-Path (Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value $Name)) "$(ConvertTo-UagFileToken -Value $VmName).prepared.ini")
}

function Get-UagPreparedIni {
    # The preparation of one selected row, before its lint. Nothing is written: the administrator's INI
    # is read, and the prepared text is returned as lines. In order:
    # 1. A resumed run (Resuming, RunDir) with the row's prepared INI in its
    #    run folder reads the file and stops there: the same placement, no
    #    question, no vCenter call. 0.11.6: the
    #    edits of the workbook row (Get-UagRowIniEdits) are not applied to a
    #    reused text, so a cell added or changed since the run prepared the
    #    row would go unused without a word: one warning names each key the
    #    row sets and the reused text does not hold (the key, never a value),
    #    with the way to prepare the row again.
    # 1b. The NewName column of the workbook (0.10.7): a NewName differing
    #    from the INI's [General] name is written into the prepared text, so
    #    the workbook names the VM of the deployment and one INI no longer
    #    has to be copied for a name. This is the fourth named exception to
    #    'a key present in the INI is never changed' (see step 5). The name
    #    is compared with regard to letter case; the lint judges it as it
    #    judges a name of the INI (length, characters).
    #    The override columns of the workbook (0.10.8): a filled cell of a
    #    column headed '[Section] key' sets this key, the fifth named
    #    exception. With them one INI serves several rows, each with
    #    its own addresses and names. Both come from Get-UagRowIniEdits, the
    #    function the checks before the plan read too (Get-UagRowIni).
    # 2. 'source': -OvaPath (OvaPath) sets it for every row and the fill names
    #    a source of the INI's own it replaces; a row without a source and
    #    without -OvaPath gets one question in a guided run, the answer used
    #    for every later row without a source; with no console the lint's
    #    error stands.
    # 3. The vSphere keys still missing (Get-UagIniVSphereNeeds: 'target',
    #    'ds', the network keys of the deploymentOption), unless
    #    NoPlacementDiscovery or NoVCenterCheck: the vCenter is the host of
    #    the INI's target, else -VCenter, else asked; the reference VM is the
    #    appliance being replaced (the VmName column, else Name; by its id on
    #    a resume); its placement (Get-UagVmPlacement) fills the missing keys.
    #    A guided run prints the placement and asks 'Deploy the new <name> to
    #    the same placement?'; no, or no reference VM, means the numbered
    #    lists, whose answers are offered again for the following rows. With
    #    no console the discovered values are used and a key not discovered
    #    stays missing, so the lint refuses the row as before. A key present
    #    in the INI is never changed.
    # 4. Workspace ONE Intelligence (Get-UagIntelligenceReferences): for each
    #    settings name without a credentials file, -IntelligenceCredentials
    #    fills the pointer (the section is created when absent);
    #    -NoIntelligence leaves the dependent sections out, one warning per
    #    section; a guided run asks; with no console the lint's error stands.
    # 5. The IdP metadata repair offer (UAG-14582; Add-UagPreparedIdpRepair,
    #    section F2): when the INI turns admin SAML on, the metadata of its
    #    admin IdP carries a CA:TRUE signing certificate and the OVA is 26.06
    #    to 26.09.0 (or of a release which cannot be read), metadataXmlFile of
    #    the [IDPExternalMetadataN] section goes to a re-wrapped copy in the
    #    run folder (with -RepairIdpMetadata, or yes at the one question of
    #    the run), else the row is refused. This is the third named exception
    #    to 'a key present in the INI is never changed', next to -OvaPath on
    #    'source' (step 2) and -IntelligenceCredentials on a pointer to a
    #    missing file (step 4). The fill is recorded here with the action
    #    'pending' and applied when the apply writes the prepared INI
    #    (Save-UagPreparedIni): the path of the copy exists only once the run
    #    folder does.
    # 6. The credential-like lines (0.10.7): a prepared text holds no secret.
    #    A value of asterisks is a mask and stays (Test-UagIniMask). A real
    #    value in a line the module never reads
    #    ($script:UagIniUnreadCredentialKeys) is left empty in the prepared
    #    text and listed in Cleared; any other real value refuses the row.
    # Context (a hashtable shared by every row of the run; the function keeps
    # the vCenter sessions, the credential entered and the answers in it):
    # Interactive, DeployDir, OvaPath, VCenter, VcCred, DatacenterFolder,
    # DatacenterFolderGiven, NoPlacementDiscovery, NoVCenterCheck,
    # IntelligenceCredentials, NoIntelligence, ImportAfterDeploy, InPlace,
    # Resuming, RunDir, Answers, Sessions.
    # Returns Name, Label, SourcePath, Lines, Text, Origin (the line of the
    # administrator's INI per prepared line, 0 for an added line), Changed,
    # Reused, PreparedPath (the file of a reused preparation), Fills
    # (Section, Key, Value, Origin, Source, SourceDetail, Detail, Action,
    # Previous; the three of 0.11.5 feed Get-UagPreparedLines), Dropped (Section,
    # Reason, Keys), Cleared (Section, Key, Reason; 0.10.7), FolderFromVCenter
    # (0.11.6: [General] folder was filled in this process from a placement
    # read in vCenter, the folder of the VM being replaced or one picked from
    # the numbered list of VM folders, so the folder check of the vCenter
    # lookup, Get-UagPlanFolderCheck, does not ask about it again; $false for
    # a reused preparation), Warnings, Errors and Notes.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][string]$IniPath, [Parameter(Mandatory)][hashtable]$Context)
    $name = [string]$Row.Name
    $label = Get-UagRowIniLabel -Row $Row
    $on = { param([string]$k) return [bool]($Context.ContainsKey($k) -and $Context[$k]) }
    $text = { param([string]$k) if ($Context.ContainsKey($k) -and $null -ne $Context[$k]) { return [string]$Context[$k] } return '' }
    if (-not $Context.ContainsKey('Answers') -or $null -eq $Context.Answers) { $Context['Answers'] = @{} }
    $answers = $Context.Answers
    $interactive = [bool](& $on 'Interactive')
    $inPlace = [bool](& $on 'InPlace')
    $deployDir = [string](& $text 'DeployDir')
    $runDir = [string](& $text 'RunDir')
    $work = @{ Lines = (Split-UagIniText -Text (Read-UagIniText -Path $IniPath)); Origin = [System.Collections.Generic.List[int]]::new()
               Fills = [System.Collections.Generic.List[object]]::new(); Dropped = [System.Collections.Generic.List[object]]::new()
               Cleared = [System.Collections.Generic.List[object]]::new()
               Warnings = [System.Collections.Generic.List[string]]::new(); Errors = [System.Collections.Generic.List[string]]::new(); Notes = [System.Collections.Generic.List[string]]::new() }
    for ($i = 1; $i -le $work.Lines.Count; $i++) { $work.Origin.Add($i) }
    $done = {
        param([bool]$reused, [string]$preparedPath)
        return [pscustomobject]@{ Name = $name; Label = $label; SourcePath = $IniPath; Lines = [string[]]$work.Lines; Text = ($work.Lines -join ''); Origin = [int[]]$work.Origin.ToArray()
                                  Changed = (($work.Fills.Count + $work.Dropped.Count) -gt 0); Reused = $reused; PreparedPath = $preparedPath
                                  Fills = @($work.Fills); Dropped = @($work.Dropped); Cleared = @($work.Cleared)
                                  FolderFromVCenter = [bool]$work['FolderFromVCenter']
                                  Warnings = @($work.Warnings); Errors = @($work.Errors); Notes = @($work.Notes) }
    }
    $parse = { try { return (ConvertFrom-UagIniLines -Lines $work.Lines) } catch { return $null } }
    $ini = & $parse
    # An INI the module's reader fails on, or one without [General], is left as it is: the lint says why.
    if ($null -eq $ini -or -not $ini.ContainsKey('General')) { return (& $done $false '') }
    # 0.10.7: the VM is named by the NewName column when it is filled, else by the INI. The
    # prepared INI of a run folder is filed under this name (Save-UagPreparedIni reads the name
    # of the prepared text), so a resume looks for it there.
    $iniName = [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'name')
    $vmName = Get-UagRowVmName -Row $Row -IniName $iniName

    # 1. The prepared INI of a resumed run.
    if ((& $on 'Resuming') -and $runDir -and $vmName) {
        $pp = ''
        try { $pp = Get-UagPreparedIniPath -RunDir $runDir -Name $name -VmName $vmName } catch { $pp = '' }
        if ($pp -and (Test-Path -LiteralPath $pp -PathType Leaf)) {
            $work.Lines = Split-UagIniText -Text (Read-UagIniText -Path $pp)
            $work.Origin.Clear()
            $st = Get-UagState -RunDir $runDir -Name $name
            $rec = if ($st) { Get-UagProp $st 'prepared' } else { $null }
            foreach ($f in @(Get-UagProp $rec 'fills')) {
                if ($null -eq $f) { continue }
                # 0.11.5: source, sourceDetail and detail are recorded since this version; a fill of an
                # earlier run folder has its origin only, and the block of the plan shows the origin.
                $work.Fills.Add([pscustomobject]@{ Section = [string](Get-UagProp $f 'section'); Key = [string](Get-UagProp $f 'key'); Value = [string](Get-UagProp $f 'value')
                                                   Origin = [string](Get-UagProp $f 'origin'); Source = [string](Get-UagProp $f 'source'); SourceDetail = [string](Get-UagProp $f 'sourceDetail')
                                                   Detail = [string](Get-UagProp $f 'detail'); Action = [string](Get-UagProp $f 'action'); Previous = [string](Get-UagProp $f 'previous') })
            }
            foreach ($d in @(Get-UagProp $rec 'dropped')) {
                if ($null -eq $d) { continue }
                $work.Dropped.Add([pscustomobject]@{ Section = [string](Get-UagProp $d 'section'); Reason = [string](Get-UagProp $d 'reason'); Keys = @(Get-UagProp $d 'keys') })
            }
            foreach ($c in @(Get-UagProp $rec 'cleared')) {
                if ($null -eq $c) { continue }
                $work.Cleared.Add([pscustomobject]@{ Section = [string](Get-UagProp $c 'section'); Key = [string](Get-UagProp $c 'key'); Reason = [string](Get-UagProp $c 'reason') })
            }
            $was = [string](Get-UagProp $rec 'sourceSha256')
            # A row whose source is no longer found deploys this very file (SourceKind 'prepared'): there is no INI left
            # to compare, and none to prepare the row again from.
            if ($was -and [string](Get-UagProp $Row 'SourceKind') -ne 'prepared' -and $was -ne (Get-UagFileHash -Path $IniPath)) {
                $work.Warnings.Add("the INI changed since this run prepared it; the resume deploys the prepared INI of the run folder ($pp), as the run started. To prepare the row again from the INI as it is now, delete this file and resume")
            }
            # 0.11.6: an edit of the workbook row which is not in the reused
            # text. Left out: the cell of [General] source under -OvaPath (step 1b does not use it), and
            # a key the run set from this very cell before a later step of the preparation moved it on
            # purpose (the IdP metadata repair, an Intelligence credentials file): its recorded fill
            # holds the value of the cell. Keys only; a value is never named.
            $reusedIni = & $parse
            if ($null -ne $reusedIni) {
                $ovaOfRun = [bool](([string](& $text 'OvaPath')).Trim())
                $unused = [System.Collections.Generic.List[string]]::new()
                foreach ($ed in @(Get-UagRowIniEdits -Row $Row -Ini $reusedIni)) {
                    if ($ed.Kind -eq 'Override' -and [string]$ed.Section -ieq 'General' -and [string]$ed.Key -ieq 'source' -and $ovaOfRun) { continue }
                    if (@($work.Fills | Where-Object { [string]$_.Section -ieq [string]$ed.Section -and [string]$_.Key -ieq [string]$ed.Key -and [string]$_.Value -ceq [string]$ed.Value }).Count -gt 0) { continue }
                    $unused.Add($(if ($ed.Kind -eq 'NewName') { '[General] name (the NewName column)' } else { "[$([string]$ed.Section)] $([string]$ed.Key)" }))
                }
                if ($unused.Count -gt 0) {
                    $work.Warnings.Add("the workbook row sets $($unused -join ', '), and the prepared INI of the run folder ($pp) does not carry $(if ($unused.Count -eq 1) { 'it' } else { 'them' }): the resume deploys the prepared INI as the run prepared it. To prepare the row again from the workbook, delete this file and resume, or start a new run")
                }
            }
            return (& $done $true $pp)
        }
    }

    # 1b. The edits of the workbook row (Get-UagRowIniEdits): the NewName column as the name of
    #     the VM, in place of the INI's own (0.10.7), then the override columns, one key each
    #     (0.10.8). They come before every other fill: a key an override sets is no longer
    #     missing, so the placement is not read for it. One exception: with -OvaPath the OVA of
    #     the run wins over a cell of the column [General] source, and a note says so.
    $ovaGiven = [bool](([string](& $text 'OvaPath')).Trim())
    foreach ($ed in @(Get-UagRowIniEdits -Row $Row -Ini $ini)) {
        if ($ed.Kind -eq 'Override' -and [string]$ed.Section -ieq 'General' -and [string]$ed.Key -ieq 'source' -and $ovaGiven) {
            $work.Notes.Add("the column [General] source of the workbook is not used for this row: -OvaPath names the OVA of the run")
            continue
        }
        try {
            $null = Add-UagPreparedFill -Work $work -Section ([string]$ed.Section) -Key ([string]$ed.Key) -Value ([string]$ed.Value) -Origin ([string]$ed.Origin) `
                        -Source ([string](Get-UagProp $ed 'Source')) -Detail ([string](Get-UagProp $ed 'Detail'))
        } catch {
            if ($ed.Kind -eq 'NewName') { $work.Errors.Add("the NewName of the workbook cannot be written into the prepared INI as [General] name: $(Protect-Text ([string]$_.Exception.Message))") }
            else { $work.Errors.Add("the cell of the workbook column [$($ed.Section)] $($ed.Key) cannot be written into the prepared INI: $(Protect-Text ([string]$_.Exception.Message))") }
        }
    }
    $ini = & $parse

    # 1c. A row deployed from an export (0.11.0; SourceKind 'baseline' or 'run', set by main from
    #     Resolve-UagRowSource). The INI of an export names its side files (certificates, IdP
    #     metadata, SSH public keys) by the full path of the folder they were written to. A
    #     baseline is a copy of this folder, often read from another machine: every file pointer
    #     whose file sits next to the INI is set to this file, so a baseline is read as a whole
    #     and never through the run folder it came from. Then two things an export cannot give
    #     are said: the two interface certificates, and the settings its INI does not carry.
    $sourceKind = [string](Get-UagProp $Row 'SourceKind')
    if ($sourceKind -in @('baseline', 'run') -and $null -ne $ini) {
        $iniDir = Split-Path -Parent $IniPath
        $same = if ($IsWindows -or $IsMacOS) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        foreach ($sec in @($ini.Keys | Sort-Object)) {
            $tbl = $ini[$sec]
            if ($null -eq $tbl) { continue }
            foreach ($k in @($tbl.Keys | Sort-Object)) {
                $v = [string]$tbl[$k]
                if (-not $v) { continue }
                $isPointer = $script:UagFileKeys.ContainsKey([string]$k)
                if (-not $isPointer) { foreach ($nk in $script:UagNumberedFileKeys.Keys) { if ([string]$k -match "^$nk\d+$") { $isPointer = $true; break } } }
                if (-not $isPointer) { continue }
                # A pointer the workbook row set itself (an override column, step 1b) is the word of the
                # administrator: it is never moved, whatever file of the same name the export folder holds.
                if (@($work.Fills | Where-Object { [string]$_.Section -ieq [string]$sec -and [string]$_.Key -ieq [string]$k }).Count -gt 0) { continue }
                # The file name of a path written on any system: the part behind the last '/' or '\'.
                $leaf = @($v -split '[\\/]')[-1]
                if (-not $leaf) { continue }
                $beside = Join-Path $iniDir $leaf
                if (-not (Test-Path -LiteralPath $beside -PathType Leaf)) { continue }
                $now = $v
                try { if ([IO.Path]::IsPathRooted($v)) { $now = [IO.Path]::GetFullPath($v) } } catch { $now = $v }
                if ([string]::Equals($now, [IO.Path]::GetFullPath($beside), $same)) { continue }
                try {
                    $null = Add-UagPreparedFill -Work $work -Section ([string]$sec) -Key ([string]$k) -Value ([IO.Path]::GetFullPath($beside)) -Origin 'the side file next to the INI of the export (the export named it under the folder it was written to)' `
                                -Source 'the side files next to the INI of the export' -SourceDetail 'the export named each under the folder it was written to'
                } catch { $work.Errors.Add("the pointer [$sec] $k cannot be set to the side file next to the INI of the export: $(Protect-Text ([string]$_.Exception.Message))") }
            }
        }
        $ini = & $parse
        $src = [string](Get-UagProp $Row 'SourceName')
        $noCert = @(foreach ($cs in 'SSLCert', 'SSLCertAdmin') {
            if (-not (Get-UagSectionValue -Ini $ini -Section $cs -Key 'pemCerts') -and -not (Get-UagSectionValue -Ini $ini -Section $cs -Key 'pfxCerts')) { $cs }
        })
        if ($noCert.Count -gt 0) {
            $work.Warnings.Add("[$($noCert -join '] and [')] name$(if ($noCert.Count -eq 1) { 's' }) no certificate: an export never holds a private key, so the new appliance generates its own self-signed certificate for $(if ($noCert.Count -eq 2) { 'the Internet and the Admin interface' } elseif ($noCert[0] -eq 'SSLCert') { 'the Internet interface' } else { 'the Admin interface' }). Name the files with the workbook columns [$($noCert[0])] pfxCerts (or pemCerts and pemPrivKey), or set the certificate in the Admin UI after the deployment")
        }
        # 0.11.22: the OS compliance mode is set at the deployment alone, so a replacement built without
        # the key stays without the mode, and check 7 compares it with the same INI. Nothing to say
        # when the INI turns it on, when a record of the export knows it, or when the row sets the key.
        $osSet = @($work.Fills | Where-Object { [string]$_.Section -ieq 'General' -and [string]$_.Key -ieq 'dsComplianceOS' }).Count -gt 0
        if (-not $osSet -and [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'dsComplianceOS') -ine 'true' -and -not (Get-UagExportOsCompliance -IniPath $IniPath)) {
            $work.Warnings.Add("whether $src runs in the OS compliance (STIG) mode is not known from this export ($(if ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'dsComplianceOS')) { 'an export made before 0.11.22 writes [General] dsComplianceOS=false for every appliance' } else { 'the export could not read it, so [General] dsComplianceOS is empty' })): the new appliance comes up without the mode. If $src was deployed with it, export it again with this version, or set a workbook column '[General] dsComplianceOS' to true for this row")
        }
        $work.Warnings.Add("this INI comes from the export of ${src}: it carries the system settings, the edge services, the SAML metadata, the Kerberos realms, SNMP and syslog. It does not carry authentication methods (certificate, RADIUS, RSA SecurID), JWT, outbound proxy, endpoint compliance, Workspace ONE Intelligence and OIDC settings or Kerberos keytabs$(if (& $on 'ImportAfterDeploy') { '; the import after the deployment brings them (but for secrets and keytabs)' } else { '. A cycle with -ImportAfterDeploy brings them with its import (but for secrets and keytabs); otherwise set them in the Admin UI, or import the export with -Mode Import' })")
    }

    # 2. source: -OvaPath, or the one question of a guided run.
    $ova = ([string](& $text 'OvaPath')).Trim()
    $ovaOrigin = '-OvaPath'
    # 0.11.5: the source of the block of the plan (Get-UagPreparedLines), the same words grouped.
    $ovaSource = '-OvaPath'
    $curSource = [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'source')
    # A source of the INI's own may be a URL with a password before its host: the password is
    # registered, and every line and record naming the source hides the user information.
    Register-UagUrlSecret -Url $curSource
    if (-not $ova -and -not $curSource) {
        if ($answers.ContainsKey('OvaPath') -and $answers.OvaPath) { $ova = [string]$answers.OvaPath; $ovaOrigin = "the OVA question (answered for $($answers.OvaPathRow))"; $ovaSource = "the OVA question, as answered for $($answers.OvaPathRow)" }
        elseif ($interactive) {
            try {
                Write-UiText "  [General] source is missing in ${label}: the OVA of the new appliance, a file or an http(s) URL OVF Tool reads. The answer is used for every row without a source."
                $ova = [string](Read-UiPath -Prompt "OVA for $label" -Kind File -Filter 'OVA (*.ova)|*.ova|All files (*.*)|*.*' -MustExist -AllowUrl)
                $answers['OvaPath'] = $ova; $answers['OvaPathRow'] = $name; $ovaOrigin = 'the OVA question'; $ovaSource = 'the OVA question'
            } catch { $work.Warnings.Add("the OVA question for $label got no answer ($(Protect-Text ([string]$_.Exception.Message))); [General] source stays unset") }
        }
    }
    if ($ova) {
        if ($ova -notmatch '^(?i)https?://') { try { $ova = [IO.Path]::GetFullPath($ova, (Get-Location).ProviderPath) } catch { $null = $_ } }
        if ($curSource -cne $ova) {
            $shownSource = Hide-UagUrlUserInfo $curSource -Value
            $null = Add-UagPreparedFill -Work $work -Section 'General' -Key 'source' -Value $ova -Origin $(if ($curSource) { "$ovaOrigin, in place of the INI's own source '$shownSource'" } else { $ovaOrigin }) `
                        -Source $ovaSource -Detail $(if ($curSource) { "the INI says $shownSource" } else { '' })
            $ini = & $parse
        }
    }

    # 3. The vSphere keys still missing: the placement.
    $needs = Get-UagIniVSphereNeeds -Ini $ini
    $missing = @($needs.Missing | Where-Object { $_ -ne 'source' })
    $hard = @($missing | Where-Object { $_ -in @('target', 'ds') })
    if ($missing.Count -gt 0 -and -not (& $on 'NoPlacementDiscovery')) {
        # A reason nothing was discovered is a warning when the lint will refuse the row for it
        # (target, ds). When only a network key stays unset (0.10.1) it
        # is an error for an in-place row, whose old appliance would be down before OVF Tool met the
        # gap, and a warning otherwise.
        $say = { param([string]$m) if ($hard.Count -gt 0) { $work.Warnings.Add($m) } elseif ($inPlace) { $work.Errors.Add("$m; in place the old appliance would be shut down first: write the network keys into the INI, or answer the placement questions") } else { $work.Warnings.Add($m) } }
        do {
            if (& $on 'NoVCenterCheck') { & $say "-NoVCenterCheck: no vCenter call is made, so the placement is not discovered ([General] $($missing -join ', ') unset)"; break }
            $ti = Get-UagTargetInfo -Target ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'target'))
            $vcHost = ''; $vcPort = 443
            if ($ti) { $vcHost = [string]$ti.HostName; $vcPort = [int]$ti.Port }
            else {
                $addrText = ([string](& $text 'VCenter')).Trim()
                if (-not $addrText -and $answers.ContainsKey('VCenter')) { $addrText = [string]$answers.VCenter }
                if (-not $addrText -and $interactive) {
                    $addrText = ([string](Read-UiInput -Prompt "vCenter Server for $label, whose INI names none in target (host or host:port, no user name; used for every row without a target)")).Trim()
                    if ($addrText -and (ConvertTo-UagVCenterAddress -Text $addrText)) { $answers['VCenter'] = $addrText }
                }
                if (-not $addrText) { & $say "the INI names no vCenter in target and -VCenter was not given; the placement is not discovered ([General] $($missing -join ', ') unset)"; break }
                $addr = ConvertTo-UagVCenterAddress -Text $addrText
                if (-not $addr) {
                    # A value with an '@' or a ':' may hold a user name and a password: it is not repeated.
                    if ($addrText.Contains('@')) { $work.Errors.Add('the vCenter given carries a user name or a password before its host (the value is not repeated here): give the host name alone, or host:port (-VCenter); the placement is not discovered') }
                    elseif ($addrText.Contains(':')) { $work.Errors.Add('the vCenter given is not a host name or host:port (-VCenter); the placement is not discovered') }
                    else { $work.Errors.Add("'$addrText' is not a vCenter host name or host:port (-VCenter); the placement is not discovered") }
                    break
                }
                $vcHost = [string]$addr.HostName; $vcPort = [int]$addr.Port
            }
            # The credential of this vCenter: the one the table of -VCenterCredentialByHost holds for the host, else the default one.
            $cred = Resolve-UagVcCredential -VcHost $vcHost -Port $vcPort -Default $Context['VcCred']
            if (-not $cred) {
                if ($answers.ContainsKey('NoVcCred') -or -not (Test-UiInteractive)) { & $say "the placement is not discovered: no vCenter credential (pass -VCenterCredential); [General] $($missing -join ', ') unset"; break }
                $u = if ($ti -and $ti.User) { [uri]::UnescapeDataString([string]$ti.User) } else { '' }
                $cred = Read-UiCredential -Message "vCenter $vcHost (the placement discovery, the VM-name lookup, the launch copy and check 1)" -UserName $u
                if (-not $cred) { $answers['NoVcCred'] = $true; & $say "no vCenter credential entered; the placement is not discovered ([General] $($missing -join ', ') unset)"; break }
                Register-Secret $cred.GetNetworkCredential().Password
                $Context['VcCred'] = $cred
                # The credential just entered is the default of the run: the rule on several vCenter servers decides whether it goes to this one.
                $cred = Resolve-UagVcCredential -VcHost $vcHost -Port $vcPort -Default $cred
            }
            $sess = Get-UagPreparationSession -Context $Context -VcHost $vcHost -Port $vcPort -Credential $cred
            if ($sess.Error) { & $say "the placement is not discovered: the vCenter API login at ${vcHost}:$vcPort failed ($($sess.Error)). An ESXi host has no vCenter API: write [General] $($missing -join ', ') into the INI"; break }
            $refName = Get-UagOldVmName -Row $Row
            $refId = ''
            if ($runDir -and (& $on 'Resuming')) {
                $st2 = Get-UagState -RunDir $runDir -Name $name
                $ov = if ($st2) { Get-UagProp $st2 'oldVm' } else { $null }
                if ($ov) { $refId = [string](Get-UagProp $ov 'id') }
            }
            Write-UiText "  ${label}: [General] $($missing -join ', ') missing; reading the placement of VM '$refName' from vCenter $vcHost"
            # 0.11.3: the VM folder goes with a target taken from a placement (the same location in
            # vCenter). It is read and filled only when the target is missing and the INI names no
            # folder: an INI which names its own target keeps its own folder, and a folder the INI
            # or a workbook column names is never changed. A folder which cannot be read stops
            # nothing: the row goes on as before 0.11.3, with one note.
            $wantFolder = [bool](('target' -in $missing) -and -not ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'folder')))
            $folderInfo = @{ AtTop = $false; Note = ''; Asked = $false }
            $pl = Get-UagVmPlacement -VcHost $vcHost -Port $vcPort -Token ([string]$sess.Token) -VmName $refName -VmId $refId -WithFolder:$wantFolder
            $plFound = ($null -ne $pl -and [bool](Get-UagProp $pl 'Found'))
            $plNotes = @(@(Get-UagProp $pl 'Notes') | Where-Object { $_ })
            $user = [string]$cred.UserName
            $values = @{}
            # The values a placement gives for the keys asked for, each with its origin for the records
            # and (0.11.5) the same facts for the block of the plan: -src names the group ('VM UAG1',
            # 'the numbered lists'), the target says where it points once in the heading of the group
            # (SourceDetail: the datacenter, the cluster, the host when DRS is off, DRS off or on), a
            # network says its NIC behind the value (Detail).
            $take = {
                param($p, [string[]]$keys, [string]$how, [string]$src)
                foreach ($k in $keys) {
                    if ($values.ContainsKey($k)) { continue }
                    if ($k -eq 'ds') {
                        if ([string]$p.Datastore) { $values[$k] = @{ Value = [string]$p.Datastore; Origin = "$how (datastore $($p.Datastore))"; Source = $src; SourceDetail = ''; Detail = '' } }
                    } elseif ($k -eq 'target') {
                        if (-not [string]$p.Datacenter) { continue }
                        $folder = Get-UagDatacenterFolder -Context $Context -Datacenter ([string]$p.Datacenter) -Interactive:$interactive
                        $loc = New-UagTargetLocator -VcHost $vcHost -Port $vcPort -User $user -Datacenter ([string]$p.Datacenter) -DatacenterFolder ([string]$folder.Folder) `
                                    -Cluster ([string]$p.Cluster) -HostName ([string]$p.HostName) -DrsOff:($p.DrsEnabled -eq $false)
                        if (-not $loc) { continue }
                        $where = "datacenter $($p.Datacenter)"
                        if ($folder.Folder) { $where = "folder $($folder.Folder), $where" }
                        if ([string]$p.Cluster) { $where += ", cluster $($p.Cluster)"; if ($p.DrsEnabled -eq $false) { $where += ", host $($p.HostName) since DRS is off" } }
                        else { $where += ", host $($p.HostName)" }
                        $parts = [System.Collections.Generic.List[string]]::new()
                        $parts.Add($(if ($folder.Folder) { "$($p.Datacenter) in the vCenter folder $($folder.Folder)" } else { [string]$p.Datacenter }))
                        if ([string]$p.Cluster) {
                            $parts.Add([string]$p.Cluster)
                            if ($p.DrsEnabled -eq $false) { $parts.Add("host $($p.HostName)"); $parts.Add('DRS off') }
                            elseif ($p.DrsEnabled -eq $true) { $parts.Add('DRS on') }
                        } else { $parts.Add("host $($p.HostName)") }
                        $values[$k] = @{ Value = [string]$loc; Origin = "$how ($where)"; Source = $src; SourceDetail = ($parts -join ', '); Detail = '' }
                        if ($folder.Assumed) { $work.Notes.Add("target: the datacenter '$($p.Datacenter)' is taken at the top level of vCenter; -DatacenterFolder names a vCenter folder above it") }
                        # 0.11.3: the VM folder of the placement this target comes from.
                        if ($wantFolder -and -not $values.ContainsKey('folder') -and [bool](Get-UagProp $p 'VmFolderAsked')) {
                            $folderInfo.Asked = $true
                            $vfPath = [string](Get-UagProp $p 'VmFolder')
                            if ($vfPath) { $values['folder'] = @{ Value = $vfPath; Origin = "$how (VM folder $vfPath)"; Source = $src; SourceDetail = ''; Detail = '' } }
                            elseif ([bool](Get-UagProp $p 'VmFolderKnown')) { $folderInfo.AtTop = $true }
                            else { $folderInfo.Note = [string](Get-UagProp $p 'VmFolderNote') }
                        }
                    } else {
                        $v = [string]$p.Networks[$k]
                        $nic = if ([string]$script:UagNetKeyLabels[$k] -match '\((NIC \d+)\)') { $Matches[1] } else { [string]$script:UagNetKeyLabels[$k] }
                        if ($v) { $values[$k] = @{ Value = $v; Origin = "$how ($($script:UagNetKeyLabels[$k]), port group $v)"; Source = $src; SourceDetail = ''; Detail = $nic } }
                    }
                }
            }
            $left = { return @($missing | Where-Object { -not $values.ContainsKey($_) }) }
            if ($interactive) {
                try {
                    $same = $false
                    if ($plFound) {
                        Complete-UiRunSection
                        Write-UiBlank
                        foreach ($l in (Get-UagPlacementLines -Placement $pl -VcHost $vcHost)) { Write-UiLine -Color $script:ui.Text -Text $l }
                        foreach ($n in $plNotes) { Write-UiNote "    [note] $n" }
                        if ($wantFolder -and -not [bool](Get-UagProp $pl 'VmFolderKnown') -and [string](Get-UagProp $pl 'VmFolderNote')) { Write-UiNote "    [note] VM folder: $([string]$pl.VmFolderNote)" }
                        Write-UiText "  Missing in ${label}: [General] $($missing -join ', ').$(if ($wantFolder) { ' The INI names no VM folder either ([General] folder).' })"
                        $same = [bool](Read-UiYesNo -Prompt "Deploy the new $vmName to the same placement?" -Default $true)
                    } else {
                        Write-UiNote "  [note] no placement to copy for ${label}: $(if ($plNotes.Count -gt 0) { $plNotes -join '; ' } else { "vCenter $vcHost gave none" }). The lists follow."
                    }
                    if ($same) { & $take $pl $missing "discovered from VM '$($pl.VmName)'" "VM $($pl.VmName)" }
                    $rest = @(& $left)
                    $vcKey = "${vcHost}:$vcPort".ToLowerInvariant()
                    if (-not $answers.ContainsKey('Placement')) { $answers['Placement'] = @{} }
                    $earlier = if ($answers.Placement.ContainsKey($vcKey)) { $answers.Placement[$vcKey] } else { $null }
                    if ($rest.Count -gt 0 -and $earlier) {
                        Write-UiText "  Chosen for $($earlier.Row): $(Get-UagPlacementSummary -Placement $earlier.Placement)."
                        if (Read-UiYesNo -Prompt "Use the same answers for the new ${vmName}?" -Default $true) { & $take $earlier.Placement $rest "chosen from the lists (as for $($earlier.Row))" "the numbered lists, as answered for $($earlier.Row)" }
                        $rest = @(& $left)
                    }
                    if ($rest.Count -gt 0) {
                        $start = if ($plFound) { $pl } elseif ($earlier) { $earlier.Placement } else { $null }
                        $picked = Read-UagPlacementAnswers -Session $sess -Keys $rest -VmName $vmName -Start $start -WithFolder:$wantFolder
                        foreach ($n in @($picked.Notes)) { $work.Notes.Add([string]$n) }
                        & $take $picked $rest 'chosen from the lists' 'the numbered lists'
                        # The answers kept for the following rows: the parts not asked this time stay as answered before (same datacenter).
                        if ($earlier -and [string]$earlier.Placement.Datacenter -eq [string]$picked.Datacenter) {
                            foreach ($f in 'Cluster', 'ClusterId', 'HostName', 'Datastore') { if (-not [string]$picked.$f) { $picked.$f = [string]$earlier.Placement.$f } }
                            # 0.11.3: the VM folder answered before stays too, when it was not asked this time.
                            if (-not [bool]$picked.VmFolderAsked -and [bool](Get-UagProp $earlier.Placement 'VmFolderAsked')) {
                                foreach ($f in 'VmFolderAsked', 'VmFolderKnown', 'VmFolder', 'VmFolderNote') { $picked.$f = Get-UagProp $earlier.Placement $f }
                            }
                            if ($null -eq $picked.DrsEnabled) { $picked.DrsEnabled = $earlier.Placement.DrsEnabled }
                            foreach ($nk in @($picked.Networks.Keys)) { if (-not [string]$picked.Networks[$nk]) { $picked.Networks[$nk] = [string]$earlier.Placement.Networks[$nk] } }
                        }
                        $answers.Placement[$vcKey] = @{ Row = $name; Placement = $picked }
                    }
                } catch {
                    $work.Warnings.Add("the placement questions for $label ended without an answer ($(Protect-Text ([string]$_.Exception.Message))); the keys not answered stay unset")
                }
            } elseif ($plFound) {
                & $take $pl $missing "discovered from VM '$($pl.VmName)'" "VM $($pl.VmName)"
            }
            $fillFrom = {
                param([string]$k)
                $e = $values[$k]
                $null = Add-UagPreparedFill -Work $work -Section 'General' -Key $k -Value ([string]$e.Value) -Origin ([string]$e.Origin) `
                            -Source ([string]$e.Source) -SourceDetail ([string]$e.SourceDetail) -Detail ([string]$e.Detail)
            }
            foreach ($k in $missing) {
                if ($values.ContainsKey($k)) { & $fillFrom $k }
            }
            # 0.11.3: the VM folder, with the target of the same placement; else one note saying where the new VM goes.
            if ($values.ContainsKey('folder') -and $values.ContainsKey('target')) {
                & $fillFrom 'folder'
                # 0.11.6: read from vCenter a moment before (the folder of the VM being replaced,
                # or one picked from the list of VM folders), so the folder check does not ask about it again.
                $work['FolderFromVCenter'] = $true
            } elseif ($wantFolder -and $values.ContainsKey('target') -and $folderInfo.Asked) {
                if ($folderInfo.AtTop) { $work.Notes.Add("folder: no VM folder; the new $vmName is created at the top level of its datacenter, as the placement it copies") }
                else { $work.Notes.Add("folder: the VM folder was not read ($(if ($folderInfo.Note) { $folderInfo.Note } else { 'vCenter gave none' })); the new $vmName is created at the top level of its datacenter unless a folder is named, in the INI ([General] folder) or in a workbook column of this name") }
            }
            $rest = @(& $left)
            if ($rest.Count -gt 0) {
                $why = $plNotes -join '; '
                if (-not $why) { $why = "vCenter $vcHost gave no value for $(if ($rest.Count -eq 1) { 'it' } else { 'them' })" }
                $m = "[General] $($rest -join ', ') not discovered for the new ${vmName}: $why"
                # target and ds: the lint refuses the row; a network key alone: an error in place, else a warning (0.10.1).
                if (@($rest | Where-Object { $_ -in @('target', 'ds') }).Count -gt 0) { if (-not $interactive) { $work.Warnings.Add($m) } }
                elseif ($inPlace) { $work.Errors.Add("$m; in place the old appliance would be shut down first: write the network keys into the INI, or answer the placement questions") }
                else { $work.Warnings.Add($m) }
            }
            $ini = & $parse
        } while ($false)
    } elseif ($inPlace -and (& $on 'NoPlacementDiscovery')) {
        # In place, a network key of the INI's deploymentOption still missing is an
        # error also when the discovery is off. uagdeploy.ps1 hands OVF Tool only the networks an INI
        # names, so OVF Tool would meet the gap after the old appliance is shut down. Side by side the
        # key stays as the INI has it, as before. A missing target or ds is the lint's error.
        $net = @($missing | Where-Object { $_ -notin @('target', 'ds') })
        if ($net.Count -gt 0) { $work.Errors.Add("-NoPlacementDiscovery: the placement discovery is off, so no vSphere key is filled ([General] $($net -join ', ') unset); in place the old appliance would be shut down first: write the network keys into the INI, or leave -NoPlacementDiscovery out") }
    }

    # 4. Workspace ONE Intelligence: the pointer filled, or the sections left out.
    if ($null -ne $ini) {
        $ic = if ($Context.ContainsKey('IntelligenceCredentials') -and $Context.IntelligenceCredentials -is [System.Collections.IDictionary]) { $Context.IntelligenceCredentials } else { @{} }
        if (-not $answers.ContainsKey('Intelligence')) { $answers['Intelligence'] = @{} }
        $leftOff = $false
        foreach ($ref in @(Get-UagIntelligenceReferences -Ini $ini -DeployDir $deployDir)) {
            if ($ref.FileExists) { continue }
            $n = [string]$ref.Name; $id = $n.ToLowerInvariant()
            # $from: the origin of the records; $fromSource (0.11.5): the group of the block of the plan.
            $file = ''; $from = '-IntelligenceCredentials'; $fromSource = '-IntelligenceCredentials'; $off = ''
            foreach ($k in @($ic.Keys)) { if ([string]$k -ieq $n) { $file = ([string]$ic[$k]).Trim() } }
            if (-not $file) {
                if (& $on 'NoIntelligence') { $off = '-NoIntelligence' }
                elseif ($answers.Intelligence.ContainsKey($id)) {
                    $a = $answers.Intelligence[$id]
                    if ($a.File) { $file = [string]$a.File; $from = "the credentials question (answered for $($a.Row))"; $fromSource = "the credentials question, as answered for $($a.Row)" } else { $off = "no at the credentials question, answered for $($a.Row)" }
                } elseif ($interactive) {
                    try {
                        $deps = @($ref.DependentSections)
                        Write-UiText "  $label uses the Workspace ONE Intelligence settings '$n'$(if ($deps.Count -gt 0) { " ([$($deps -join '], [')])" }); the module needs their credentials file, the one downloaded from the Intelligence console."
                        if (Read-UiYesNo -Prompt "Do you have the Workspace ONE Intelligence credentials file for '$n'?" -Default $false) {
                            $file = [string](Read-UiPath -Prompt "Workspace ONE Intelligence credentials file for '$n'" -Kind File -MustExist)
                            $from = 'the credentials question'; $fromSource = 'the credentials question'
                        } else { $off = 'no at the credentials question' }
                        $answers.Intelligence[$id] = @{ File = $file; Row = $name; Name = $n }
                    } catch {
                        $work.Warnings.Add("the question for the Workspace ONE Intelligence credentials of '$n' got no answer ($(Protect-Text ([string]$_.Exception.Message)))")
                        continue
                    }
                } else { continue }   # no console: the dry run's error names -IntelligenceCredentials and -NoIntelligence
            }
            if ($file) {
                try { $file = [IO.Path]::GetFullPath($file, (Get-Location).ProviderPath) } catch { $null = $_ }
                $sec = if ($ref.SettingsSection) { [string]$ref.SettingsSection } else { [string]$ref.NewSection }
                if (-not $sec) { $work.Errors.Add("no free [WorkspaceOneIntelligenceSettingsN] section (1 to 99) for the Workspace ONE Intelligence settings '$n'"); continue }
                if (-not $ref.SettingsSection) { $null = Add-UagPreparedFill -Work $work -Section $sec -Key 'name' -Value $n -Origin "$from (the settings section is created)" -Source $fromSource -Detail 'the settings section is created' }
                $null = Add-UagPreparedFill -Work $work -Section $sec -Key 'encodedCredentialsFile' -Value $file `
                            -Origin $(if ($ref.CredentialsFile) { "$from, in place of the INI's pointer '$($ref.CredentialsFile)' (a file not found)" } else { $from }) `
                            -Source $fromSource -Detail $(if ($ref.CredentialsFile) { "the INI points at $($ref.CredentialsFile), a file not found" } else { '' })
            } else {
                foreach ($s in @($ref.SectionsToDrop)) {
                    # An edge service naming the compliance check provider this section defines
                    # ([Horizon] endpointComplianceCheckProvider) would name a provider the new
                    # appliance does not hold. What the appliance does then is not known (not
                    # verified in the lab, docs/NOT-YET-PROVEN.md), so the row is refused in the dry run.
                    $users = @(Get-UagComplianceProviderUsers -Ini $ini -Section ([string]$s))
                    if (Add-UagPreparedDrop -Work $work -Section ([string]$s) -Reason "no credentials file for the Workspace ONE Intelligence settings '$n' ($off)") {
                        $leftOff = $true
                        $work.Warnings.Add("[$s] is left out of the prepared INI: no credentials file for the Workspace ONE Intelligence settings '$n' ($off); configure it in the Admin UI after the deployment")
                        foreach ($u in $users) {
                            $work.Errors.Add("[$($u.Section)] $($u.Key)=$($u.Value) names the compliance check provider of [$s], a section left out of the prepared INI ($off): the edge service would name a provider the new appliance does not hold, and what the appliance does then is not known (not verified in the lab). Take this key out of the INI as well and set the provider in the Admin UI after the deployment, or name the credentials file with -IntelligenceCredentials @{ '$n' = '<file>' }")
                        }
                    }
                }
            }
        }
        if ($leftOff -and (& $on 'ImportAfterDeploy')) {
            $work.Notes.Add('-ImportAfterDeploy: the import brings the Workspace ONE Intelligence settings of the export back into the new appliance, and their credentials read back empty on a new appliance; upload the credentials file in the Admin UI afterwards')
        }
    }

    # 5. The IdP metadata repair offer (UAG-14582): the pointer of the admin IdP's section to a
    #    re-wrapped copy, as a pending fill (the third named exception to the rule of a key present;
    #    the header comment and section F2 say why), or the row error naming -RepairIdpMetadata.
    if ($null -ne $ini) { Add-UagPreparedIdpRepair -Work $work -Ini $ini -Name $name -Label $label -Context $Context }

    # The prepared INI holds no secret. A password inside target= may live in the
    # administrator's INI only (-AllowPasswordInTarget), and so may any other credential-like
    # value the lint warns about (a key ending in password, secret, passphrase or pwd; a source
    # URL with a user name or a password before its host): a prepared copy would keep it in the
    # run folder for as long as the folder exists. Such an INI is deployed as it is, or not at
    # all: when the preparation has to change it, the row is refused and the values stay hidden.
    if (($work.Fills.Count + $work.Dropped.Count) -gt 0) {
        $final = & $parse
        $changed = @(@($work.Fills | ForEach-Object { $_.Key }) + @($work.Dropped | ForEach-Object { "[$($_.Section)]" }) | Select-Object -Unique) -join ', '
        # Every other byte of the INI survives the preparation only when the file is UTF-8
        # text: a byte of a legacy code page would leave as the replacement character, in
        # lines the preparation never touched. Such an INI is not copied.
        $enc = Get-UagIniEncodingProblem -Path $IniPath
        if ($enc) {
            $work.Errors.Add("the INI is not UTF-8 text ($enc; saved in another encoding, such as Windows-1252?) and the preparation changes the INI ($changed): the prepared INI would hold the replacement character in place of each such byte, in lines the preparation does not touch. Save the INI as UTF-8, or write the keys the preparation sets into the INI by hand")
        }
        $t2 = if ($null -ne $final) { Get-UagTargetInfo -Target ([string](Get-UagSectionValue -Ini $final -Section 'General' -Key 'target')) } else { $null }
        if ($t2 -and $t2.HasPassword) {
            $work.Errors.Add("target= carries a vCenter password and the preparation changes the INI ($changed): the prepared INI of the run folder would keep the password. Remove the password from target (the script takes it once per run), or write the keys into the INI by hand")
        }
        # 0.10.7. Three cases per credential-like key:
        # a value of asterisks is the mask of an export and no secret: it is copied as it is; a real
        # value in a line the module never reads ($script:UagIniUnreadCredentialKeys) is left empty
        # in the prepared text, every line of the key, so the copy holds no secret and the
        # deployment is the same; any other real value refuses the copy, as before.
        $held = [System.Collections.Generic.List[string]]::new()
        if ($null -ne $final) {
            foreach ($sec in @($final.Keys | Sort-Object)) {
                foreach ($k in @($final[$sec].Keys | Sort-Object)) {
                    $v = [string]$final[$sec][$k]
                    if (-not (Test-UagIniCredentialKey -Key ([string]$k)) -or -not $v -or (Test-UagIniMask -Value $v)) { continue }
                    if ((Test-UagIniCredentialUnread -Key ([string]$k)) -and -not (Test-UagIniSecretRead -Section ([string]$sec) -Key ([string]$k))) {
                        Register-Secret $v
                        $c = Clear-UagIniLineKey -Lines $work.Lines -Section ([string]$sec) -Key ([string]$k)
                        $work.Lines = [string[]]$c.Lines
                        $work.Cleared.Add([pscustomobject]@{ Section = [string]$sec; Key = [string]$k
                                                             Reason = 'a credential-like value the module never reads from an INI (it takes the value from a parameter or from its own question); the prepared INI holds no secret' })
                        # The lint reads the prepared text, where the line is empty now: the warning about the
                        # administrator's INI, which still holds the value, is said here.
                        $work.Warnings.Add("[$sec] $k holds a credential-like value (hidden) in the INI; the prepared INI leaves the line empty, since the module does not read it. Remove the value from the file, and rotate it if this file was shared")
                        continue
                    }
                    $held.Add("[$sec] $k")
                }
            }
            if (Test-UagUrlUserInfo -Text ([string](Get-UagSectionValue -Ini $final -Section 'General' -Key 'source'))) { $held.Add('[General] source (a URL with a user name or a password before its host)') }
            # A line of such a key the reader passes over (an earlier line of a key written
            # twice) is emptied with the others; a value still read afterwards refuses the copy.
            if ($work.Cleared.Count -gt 0) {
                $again = & $parse
                foreach ($c in @($work.Cleared)) {
                    if ($null -ne $again -and [string](Get-UagSectionValue -Ini $again -Section ([string]$c.Section) -Key ([string]$c.Key))) { $held.Add("[$($c.Section)] $($c.Key)") }
                }
            }
        }
        if ($held.Count -gt 0) {
            $work.Errors.Add("the INI holds $(if ($held.Count -eq 1) { 'a credential-like value' } else { 'credential-like values' }) ($($held -join ', '); hidden) and the preparation changes the INI ($changed): the prepared INI of the run folder would keep $(if ($held.Count -eq 1) { 'it' } else { 'them' }). Take $(if ($held.Count -eq 1) { 'the value' } else { 'the values' }) out of the INI (the module asks for a password in the child, and the -aw*Pwd parameters pass the UEM ones), or write the keys the preparation sets into the INI by hand")
        }
    }
    return (& $done $false '')
}

function Get-UagWrappedUnits {
    # Units of a text wrapped at -Width behind -Indent, one blank between two
    # units (0.11.5, the headings of the block of the plan). A unit is a word
    # or words kept together ('host esx1.example.test,'): a line breaks only
    # between two units. A unit longer than a line is broken at its own
    # blanks, and a word longer than a line stands on a line of its own.
    # -Next: the indent of the lines after the first (default: -Indent).
    param([AllowEmptyCollection()][string[]]$Units = @(), [int]$Width = 78, [string]$Indent = '', [string]$Next = '')
    if (-not $PSBoundParameters.ContainsKey('Next')) { $Next = $Indent }
    $room = $Width - [math]::Max($Indent.Length, $Next.Length)
    $pieces = @(foreach ($u in @($Units)) {
        if ([string]::IsNullOrWhiteSpace($u)) { continue }
        if ($u.Length -le $room) { $u } else { @($u -split '\s+' | Where-Object { $_ }) }
    })
    $out = [System.Collections.Generic.List[string]]::new()
    $cur = ''
    foreach ($w in $pieces) {
        if (-not $cur) { $cur = $(if ($out.Count -eq 0) { $Indent } else { $Next }) + $w; continue }
        if (($cur.Length + 1 + $w.Length) -le $Width) { $cur += ' ' + $w; continue }
        $out.Add($cur)
        $cur = $Next + $w
    }
    if ($cur) { $out.Add($cur) }
    return @($out)
}

function Get-UagPreparedLines {
    # The block of the plan on the prepared INIs, below the validation table,
    # as the lines are printed: the
    # dispatch writes each one as it is and never wraps it again. 0.11.5 (one
    # sentence per key had wrapped into a jumble):
    #   Prepared INI for UAG1: 6 keys set
    #     (UAG1.ini is the source; it is not written)
    #
    #     From the NewName column:
    #       name                  UAG1-NEW
    #                             (the INI says UAG1)
    #     From VM UAG1 (DC1, Cluster1, host esx1.example.test, DRS off):
    #       target                vi://administrator%40vsphere.local@vc...
    #       netInternet           DMZ (NIC 1)
    # The fills of a plan are grouped by their source (Add-UagPreparedFill),
    # the groups in the order of their first fill, the fills in their order
    # inside a group. The detail of a source (where a target points) is said
    # once in the heading of its group, and a heading longer than -Width
    # wraps between the parts of this detail. The detail of a key stands in
    # parentheses behind its value, or under the value when the line would
    # pass -Width; there a short one (ten words or fewer: 'the INI says
    # <value>') stands whole, and a longer one wraps at its blanks. A value
    # is never wrapped: a long target stays on one line, the terminal may
    # wrap it. Keys and values stand in two columns across the block; a key
    # longer than 30 characters stands on a line of its own with its value
    # under it. The sections left out, the keys left empty and the notes
    # follow, each in a group of its own. A fill with no
    # source (recorded by a run folder before 0.11.5) is listed under 'the
    # record of the preparation' with its origin as its detail, so nothing
    # of it is lost. A plan with nothing prepared but notes gives its notes
    # behind its name. A blank line stands between the blocks of two plans.
    # No secret: a built target holds the user and never a password, the
    # source of an INI is named with its user information hidden, a source
    # URL as a value too, and every value, detail and note passes the mask.
    # -Width: the width of the text (0: $script:UiWidth, the width every
    # text of the run wraps at). -Indent: the blanks before the first line.
    param([AllowEmptyCollection()][object[]]$Plans, [int]$Width = 0, [string]$Indent = '  ')
    if ($Width -le 0) { $Width = [int]$script:UiWidth }
    $out = [System.Collections.Generic.List[string]]::new()
    $head = $Indent + '  '
    $keyIndent = $Indent + '    '
    $cap = 30
    $count = { param([int]$n, [string]$one, [string]$many) return "$n $(if ($n -eq 1) { $one } else { $many })" }
    $labelOf = { param($x) if ([string]$x.Section -and [string]$x.Section -ne 'General') { return "[$($x.Section)] $($x.Key)" } return [string]$x.Key }
    foreach ($p in @($Plans)) {
        $prep = Get-UagProp $p 'Prepared'
        if ($null -eq $prep) { continue }
        $f = @(@(Get-UagProp $prep 'Fills') | Where-Object { $null -ne $_ })
        $d = @(@(Get-UagProp $prep 'Dropped') | Where-Object { $null -ne $_ })
        $c = @(@(Get-UagProp $prep 'Cleared') | Where-Object { $null -ne $_ })
        $notes = @(@(Get-UagProp $prep 'Notes') | Where-Object { $_ })
        if (-not ($prep.Changed -or $prep.Reused)) {
            if ($notes.Count -eq 0) { continue }
            if ($out.Count -gt 0) { $out.Add('') }
            foreach ($n in $notes) { foreach ($l in @(Get-UiItemLines -Text "$($p.Name): $(Protect-Text ([string]$n))" -Indent $Indent -IndentGiven -Width $Width)) { $out.Add($l) } }
            continue
        }
        if ($out.Count -gt 0) { $out.Add('') }
        # The head: what the preparation did (wrapped between its counts), then the INI it started from.
        $counts = [System.Collections.Generic.List[string]]::new()
        $counts.Add("$(& $count $f.Count 'key' 'keys') set")
        if ($d.Count -gt 0) { $counts.Add("$(& $count $d.Count 'section' 'sections') left out") }
        if ($c.Count -gt 0) { $counts.Add("$(& $count $c.Count 'key' 'keys') left empty") }
        $headUnits = @(@("Prepared INI for $($p.Name):" -split ' ') + @(for ($i = 0; $i -lt $counts.Count; $i++) { $counts[$i] + $(if ($i -lt $counts.Count - 1) { ',' } else { '' }) }))
        foreach ($l in @(Get-UagWrappedUnits -Units $headUnits -Width $Width -Indent $Indent -Next $head)) { $out.Add($l) }
        $rest = 'is the source; it is not written' + $(if ($prep.Reused) { '; reused from the run folder, nothing asked again' }) + ')'
        foreach ($l in @(Get-UagWrappedUnits -Units (@("($(Split-Path -Leaf ([string]$prep.SourcePath))") + @($rest -split ' ')) -Width $Width -Indent $head)) { $out.Add($l) }
        $out.Add('')
        # The groups of the fills, by source; the detail of a source from its first fill which has one.
        $groups = [ordered]@{}
        foreach ($x in $f) {
            $src = [string](Get-UagProp $x 'Source')
            $sd = [string](Get-UagProp $x 'SourceDetail')
            $det = [string](Get-UagProp $x 'Detail')
            $legacy = $false
            if (-not $src) { $src = 'the record of the preparation'; $sd = ''; $det = [string](Get-UagProp $x 'Origin'); $legacy = $true }
            if (-not $groups.Contains($src)) { $groups[$src] = @{ Detail = ''; Items = [System.Collections.Generic.List[object]]::new() } }
            $g = $groups[$src]
            if ($sd -and -not $g.Detail) { $g.Detail = $sd }
            elseif ($sd -and $sd -cne $g.Detail) { $det = if ($det) { "$sd; $det" } else { $sd } }
            $val = Protect-Text ([string]$x.Value)
            if ([string]$x.Key -ieq 'source' -and $val -match '://') { $val = Hide-UagUrlUserInfo $val -Value }
            $g.Items.Add(@{ Label = (& $labelOf $x); Value = $val; Detail = (Protect-Text $det); Legacy = $legacy })
        }
        # One key column across the block: as wide as its longest key of 30 characters or fewer.
        $labels = @(@($f | ForEach-Object { & $labelOf $_ }) + @($d | ForEach-Object { "[$($_.Section)]" }) + @($c | ForEach-Object { "[$($_.Section)] $($_.Key)" }))
        $kw = 0
        foreach ($l in $labels) { if ($l.Length -le $cap -and $l.Length -gt $kw) { $kw = $l.Length } }
        $pad = ' ' * ($keyIndent.Length + $kw + 2)
        $entry = {
            param([string]$label, [string]$value, [string]$detail, [bool]$prose, [bool]$wrapDetail)
            $lead = $keyIndent + $label.PadRight($kw) + '  '
            if ($label.Length -gt $kw) { $out.Add(($keyIndent + $label).TrimEnd()); $lead = $pad }
            if ($prose) {
                $w = @(Get-WrappedLines -Text $value -Width $Width -Indent $pad)
                if ($w.Count -eq 0) { $out.Add($lead.TrimEnd()) }
                for ($i = 0; $i -lt $w.Count; $i++) { $out.Add($(if ($i -eq 0) { $lead + $w[0].Substring($pad.Length) } else { $w[$i] })) }
            } else { $out.Add(($lead + $value).TrimEnd()) }
            if (-not $detail) { return }
            $paren = "($detail)"
            $last = $out[$out.Count - 1]
            if (($last.Length + 1 + $paren.Length) -le $Width) { $out[$out.Count - 1] = $last + ' ' + $paren; return }
            # Under the value: a short detail ('the INI says <value>') stands whole, as a value
            # does, so the value it quotes is never cut from its words; a longer one wraps. The
            # whole origin sentence of a fill recorded before 0.11.5 is prose: it always wraps.
            if (($pad.Length + $paren.Length) -le $Width -or (-not $wrapDetail -and @($paren -split '\s+').Count -le 10)) { $out.Add($pad + $paren); return }
            foreach ($l in @(Get-WrappedLines -Text $paren -Width $Width -Indent $pad)) { $out.Add($l) }
        }
        foreach ($src in @($groups.Keys)) {
            $g = $groups[$src]
            $units = [System.Collections.Generic.List[string]]::new()
            # The mask goes over the text before it is wrapped: a secret is never cut in two by a line break.
            $words = @((Protect-Text "From $src") -split ' ' | Where-Object { $_ })
            if ($g.Detail) {
                foreach ($w in $words) { $units.Add($w) }
                $parts = @((Protect-Text ([string]$g.Detail)) -split ', ')
                for ($i = 0; $i -lt $parts.Count; $i++) { $units.Add($(if ($i -eq 0) { '(' } else { '' }) + $parts[$i] + $(if ($i -lt $parts.Count - 1) { ',' } else { '):' })) }
            } else {
                for ($i = 0; $i -lt $words.Count; $i++) { $units.Add($words[$i] + $(if ($i -eq $words.Count - 1) { ':' } else { '' })) }
            }
            foreach ($l in @(Get-UagWrappedUnits -Units @($units) -Width $Width -Indent $head)) { $out.Add($l) }
            foreach ($it in $g.Items) { & $entry ([string]$it.Label) ([string]$it.Value) ([string]$it.Detail) $false ([bool]$it.Legacy) }
        }
        if ($d.Count -gt 0) {
            $out.Add("${head}Left out:")
            foreach ($x in $d) { & $entry "[$($x.Section)]" (Protect-Text ([string]$x.Reason)) '' $true $false }
        }
        if ($c.Count -gt 0) {
            $out.Add("${head}Left empty:")
            foreach ($x in $c) { & $entry "[$($x.Section)] $($x.Key)" (Protect-Text ([string]$x.Reason)) '' $true $false }
        }
        if ($notes.Count -gt 0) {
            $out.Add("${head}Notes:")
            foreach ($n in $notes) { foreach ($l in @(Get-WrappedLines -Text "- $(Protect-Text ([string]$n))" -Width $Width -Indent $keyIndent -Hang 2)) { $out.Add($l) } }
        }
    }
    return @($out)
}

function Save-UagPreparedIni {
    # The prepared INI of one plan written to deploy/<Name>/<vm>.prepared.ini
    # in the run folder, at apply (a dry run never calls this; nothing is
    # written under the output folder before the run folder exists). The
    # state file gets the step 'prepare' and the record 'prepared': the
    # source path and its hash, the file, the fills and the sections left
    # out; no secret (a built target holds no password, and a preparation
    # with an error is not written). A plan without changes writes nothing
    # and deploys from the administrator's INI as before; a plan reusing the
    # file of a resumed run keeps it. Safe to call again: the launchers call
    # it too. A pending fill of the IdP metadata repair is done here first
    # (Complete-UagPreparedIdpRepair): the re-wrapped copy lands next to the
    # prepared INI, deploy/<Name>/<input stem>-rewrapped.xml, and the step
    # prepare lists it. Returns the path of the INI the child reads.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$RunDir)
    $prep = Get-UagProp $Plan 'Prepared'
    $have = [string](Get-UagProp $Plan 'PreparedPath')
    if ($have -and (Test-Path -LiteralPath $have -PathType Leaf)) { return $have }
    if ($null -eq $prep -or -not $prep.Changed -or $prep.Reused) { return [string]$Plan.Path }
    if (@($prep.Errors).Count -gt 0) { throw "the prepared INI of $($Plan.Name) is not written: $(@($prep.Errors) -join '; ')" }
    $path = Get-UagPreparedIniPath -RunDir $RunDir -Name ([string]$Plan.Name) -VmName ([string]$Plan.VmName)
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    # The pending fills of the IdP metadata repair (section F2): the re-wrapped copy is written
    # next to the prepared INI and the pointer of its section is set, before the text is written.
    $rewrapped = @(Complete-UagPreparedIdpRepair -Prepared $prep -Dir (Split-Path -Parent $path))
    [IO.File]::WriteAllText($path, [string]$prep.Text, [Text.UTF8Encoding]::new($false))
    $Plan | Add-Member -NotePropertyName PreparedPath -NotePropertyValue $path -Force
    # 0.11.5: the source and the details of a fill are kept with it, so the block of the plan of a
    # resume has the form of the dry run (Get-UagPreparedIni reads them back).
    $fills = @($prep.Fills | ForEach-Object { [ordered]@{ section = [string]$_.Section; key = [string]$_.Key; value = (Protect-Text ([string]$_.Value)); origin = [string]$_.Origin
                                                          source = (Protect-Text ([string](Get-UagProp $_ 'Source'))); sourceDetail = (Protect-Text ([string](Get-UagProp $_ 'SourceDetail')))
                                                          detail = (Protect-Text ([string](Get-UagProp $_ 'Detail'))); action = [string]$_.Action; previous = (Protect-Text ([string]$_.Previous)) } })
    $dropped = @($prep.Dropped | ForEach-Object { [ordered]@{ section = [string]$_.Section; reason = [string]$_.Reason; keys = @($_.Keys) } })
    # 0.10.7: the credential-like lines left empty (key names and the reason, never a value).
    $clearedIn = @(@(Get-UagProp $prep 'Cleared') | Where-Object { $null -ne $_ })
    $cleared = @($clearedIn | ForEach-Object { [ordered]@{ section = [string]$_.Section; key = [string]$_.Key; reason = [string]$_.Reason } })
    $detail = "$($fills.Count) key(s) set ($(@($prep.Fills | ForEach-Object { $_.Key }) -join ', ')), $($dropped.Count) section(s) left out$(if ($dropped.Count -gt 0) { " ($(@($prep.Dropped | ForEach-Object { $_.Section }) -join ', '))" })$(if ($cleared.Count -gt 0) { ", $($cleared.Count) credential line(s) left empty ($(@($clearedIn | ForEach-Object { "[$($_.Section)] $($_.Key)" }) -join ', '))" }); source $($prep.SourcePath)"
    $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -Step 'prepare' -Result 'ok' -Detail $detail -Files @(@($path) + $rewrapped) `
                -Extra @{ prepared = [ordered]@{ source = [string]$prep.SourcePath; sourceSha256 = (Get-UagFileHash -Path ([string]$prep.SourcePath)); file = $path; fills = $fills; dropped = $dropped; cleared = $cleared } }
    Write-UagRunLog -RunDir $RunDir -Text "prepare $($Plan.Name) OK $detail"
    foreach ($x in @($prep.Fills)) { Write-UagRunLog -RunDir $RunDir -Text "prepare $($Plan.Name) $(if ($x.Section -ne 'General') { "[$($x.Section)] " })$($x.Key): $($x.Origin)" }
    foreach ($x in @($prep.Dropped)) { Write-UagRunLog -RunDir $RunDir -Text "prepare $($Plan.Name) [$($x.Section)] left out: $($x.Reason)" }
    foreach ($x in $clearedIn) { Write-UagRunLog -RunDir $RunDir -Text "prepare $($Plan.Name) [$($x.Section)] $($x.Key) left empty: $($x.Reason)" }
    return $path
}

function Get-UagPlanIniPath {
    # The INI a plan deploys from and check 7 reads: its prepared INI once
    # the file is written (or reused on a resume), else the administrator's
    # INI. Plan.Path stays the administrator's path, the source of the plan.
    param([Parameter(Mandatory)]$Plan)
    $pp = [string](Get-UagProp $Plan 'PreparedPath')
    if ($pp -and (Test-Path -LiteralPath $pp -PathType Leaf)) { return $pp }
    return [string]$Plan.Path
}

function ConvertTo-UagSourceLineText {
    # A lint message of the prepared text with its line numbers turned back
    # into the line numbers of the administrator's INI (the fills shift every
    # line below an inserted key): 'line 14' becomes the source line; a line
    # the preparation added reads 'added line 14 of the prepared INI', and
    # every line of a reused preparation 'line 14 of the prepared INI'.
    param([AllowEmptyString()][string]$Text, $Prepared)
    if ($null -eq $Prepared -or -not ($Prepared.Changed -or $Prepared.Reused)) { return $Text }
    $origin = @($Prepared.Origin)
    $reused = [bool]$Prepared.Reused
    return [regex]::Replace([string]$Text, '\bline (\d+)\b', {
        param($m)
        $n = [int]$m.Groups[1].Value
        if ($reused -or $n -lt 1 -or $n -gt $origin.Count) { return "line $n of the prepared INI" }
        if ([int]$origin[$n - 1] -gt 0) { return "line $($origin[$n - 1])" }
        return "added line $n of the prepared INI"
    })
}

function Get-UagHorizonUrlPathWarning {
    # 0.11.15: uagdeploy.psm1 26.09 checks blastExternalUrl, blastInternalUrl,
    # tunnelExternalUrl and each entry of blastUrls (else additionalBlastExternalUrls)
    # and tunnelUrls (else additionalTunnelExternalUrls) of [Horizon] with
    # ValidateWebURIOrHostPortAndPromptForCorrection (2186-2202, 2312-2321, 7325-7371,
    # 7376-7398). It takes 'https://' off and hands the rest to ValidateHostPort (7155),
    # which splits it at ':', so a path, a query or a fragment (/?UDPPort=1443, a lone
    # trailing /) becomes part of the port and fails ValidatePort (^\d{1,5}$). The
    # module then asks for a corrected value with Read-Host. The appliance takes the
    # query (Omnissa documents /?UDPPort= for Blast); the module refuses it. A value
    # with another scheme fails the module's scheme test instead and is not reported
    # here. Keys are named, never values. A warning, never a refusal: a module with
    # the check fixed deploys such a value.
    param($Ini)
    if ($null -eq $Ini) { return '' }
    $keys = [System.Collections.Generic.List[string]]::new()
    $blastList = if (Get-UagSectionValue -Ini $Ini -Section 'Horizon' -Key 'blastUrls') { 'blastUrls' } else { 'additionalBlastExternalUrls' }
    $tunnelList = if (Get-UagSectionValue -Ini $Ini -Section 'Horizon' -Key 'tunnelUrls') { 'tunnelUrls' } else { 'additionalTunnelExternalUrls' }
    foreach ($key in @('blastExternalUrl', 'blastInternalUrl', $blastList, 'tunnelExternalUrl', $tunnelList)) {
        $value = Get-UagSectionValue -Ini $Ini -Section 'Horizon' -Key $key
        if (-not $value) { continue }
        $items = if ($key -in @('blastUrls', 'additionalBlastExternalUrls', 'tunnelUrls', 'additionalTunnelExternalUrls')) { @($value -split ',' | ForEach-Object { $_.Trim() }) } else { @($value) }
        foreach ($item in $items) {
            if (-not $item) { continue }
            $rest = $item -replace '^(https://)', ''
            if ($rest -match '^[A-Za-z]+://') { continue }
            if ($rest -match '[/?#]') { $keys.Add($key); break }
        }
    }
    if ($keys.Count -eq 0) { return '' }
    $names = $keys -join ', '
    $verb = if ($keys.Count -eq 1) { 'has' } else { 'have' }
    return ("[Horizon] $names $verb a path or a query after the host and port (/?UDPPort=<port> is one). " +
            'The deployment package of 26.09 checks these keys in ValidateWebURIOrHostPortAndPromptForCorrection, ' +
            'reads everything after the colon as the port and refuses it, so the child stops at the question of the ' +
            'module for a corrected value (with no console, until its time limit). The appliance accepts such a URL; ' +
            'only the module refuses it. Deploy without the path and the query and add them after the deployment ' +
            '(the Admin UI, or the import of a cycle with -ImportAfterDeploy), or deploy with a uagdeploy.psm1 whose ' +
            'check cuts the path and the query off before ValidateHostPort.')
}

function Get-UagAdminSamlSignWarning {
    # 0.11.14: with admin SAML on, the module writes signAuthNRequestWithAdminCert
    # as true only for the value true (uagdeploy.psm1 26.09, 6101-6118); a missing
    # key (an empty value is no line to its reader) or any other value writes false, and the appliance signs
    # its admin SAML AuthN requests with the Internet interface certificate
    # (admin.log: "Configuring Internet interface certificate for AuthNRequest
    # signing"). An explicit false is a choice and draws no warning. A key with a
    # space before '=' is skipped by the module and is reported by the line check.
    param($Ini)
    if ($null -eq $Ini -or (Get-UagSectionValue -Ini $Ini -Section 'adminSAMLSettings' -Key 'enable') -ine 'true') { return '' }
    $sec = $Ini['adminSAMLSettings']
    $has = ($null -ne $sec) -and $sec.ContainsKey('signAuthNRequestWithAdminCert')
    $val = if ($has) { [string]$sec['signAuthNRequestWithAdminCert'] } else { '' }
    if ($val -ieq 'true' -or $val -ieq 'false') { return '' }
    # The module's reader keeps no line with an empty value, so an empty key reads as missing.
    $what = if (-not $has -or $val -eq '') { 'is missing' } else { 'is neither true nor false' }
    return ("[adminSAMLSettings] signAuthNRequestWithAdminCert $what, so the module writes false and the " +
            'appliance signs its admin SAML AuthN requests with the Internet interface certificate, not the ' +
            'Admin interface certificate. Add signAuthNRequestWithAdminCert=true (no space before =) to sign ' +
            'with the Admin interface certificate, or =false to keep the Internet interface certificate and ' +
            'silence this warning.')
}

function Get-UagDeployPlan {
    # One row's INI through the first lint and plan checks, then the one-script rules: the VM is named by the
    # NewName column when it is filled, else by the INI (0.10.7: the
    # preparation writes a differing NewName into the prepared INI; before,
    # the two had to be equal), a workbook Name differing from
    # the VM name is a note in the warnings,
    # the workbook Fqdn against the management NIC, admin SAML in the INI
    # (the local admin is off at first boot, so the verification signs in
    # through a browser). The verification target is the INI's management
    # address (ip1 on two or three NICs, ip0 on one): the row's Fqdn may
    # still resolve to the appliance being replaced. Returns the plan object
    # with the row, the parsed INI, every error and every warning.
    #
    # 0.10.0. -Prepared is the row's
    # preparation (Get-UagPreparedIni); -PrepareContext makes the plan run it
    # itself. With a prepared text the lint and the plan checks read this
    # text (a dry run in memory, 0.10.1; a resumed run from the prepared INI
    # of its run folder), their line numbers are turned back
    # into the lines of the administrator's INI, and the plan carries
    # Prepared, PreparedPath ('' until the apply writes the file) and
    # SourcePath. Path stays the administrator's INI, the source of the
    # plan: Get-UagPlanIniPath gives the file the child and check 7 read.
    # The preparation's warnings and errors join the plan's. A source which
    # is an http(s) URL is not looked for on disk: OVF Tool reads it inside
    # the child. -VerifyVCenterCertificate adds the fingerprint prompt of OVF
    # Tool to the predicted child prompts of a row with a vi:// target
    # (0.10.1: OVF Tool's behavior with a
    # trusted certificate is not proven, and an unpredicted question in a
    # separate window waits until the child times out).
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][string]$IniPath, [Parameter(Mandatory)][string]$DeployDir,
          [string]$PackageRelease, [switch]$AllowPasswordInTarget, $Prepared, [hashtable]$PrepareContext,
          [switch]$VerifyVCenterCertificate)
    $label = Get-UagRowIniLabel -Row $Row
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Prepared -and $PrepareContext) { $Prepared = Get-UagPreparedIni -Row $Row -IniPath $IniPath -Context $PrepareContext }
    $usePrepared = ($null -ne $Prepared -and ($Prepared.Changed -or $Prepared.Reused))
    $lint = $null; $plan = $null
    # 0.10.1: a prepared text not yet written is linted
    # in memory (Get-UagIniLint -Text). Before, a dry run wrote it to a
    # temporary file, also when the preparation was refused because the INI
    # holds a credential-like value: the copy then held it on disk for a
    # moment. Nothing of the INI is written during a dry run now.
    if ($usePrepared -and -not ($Prepared.Reused -and $Prepared.PreparedPath)) {
        $lint = Get-UagIniLint -Text ([string]$Prepared.Text) -AllowPasswordInTarget:$AllowPasswordInTarget
    } else {
        $lintPath = if ($usePrepared) { [string]$Prepared.PreparedPath } else { $IniPath }
        $lint = Get-UagIniLint -Path $lintPath -AllowPasswordInTarget:$AllowPasswordInTarget
    }
    if ($null -ne $lint.Ini) { $plan = Test-UagIniPlan -Ini $lint.Ini -Label $label -DeployDir $DeployDir -PackageRelease $PackageRelease -Path $IniPath }
    # 0.11.0: the INI of an export always holds keys with no value (the export writes every key of
    # its sections); the one warning listing them says nothing about such a row and is left out.
    # A prepared INI deployed in place of a source no longer found came from an export when the row
    # names no IniFile.
    $kind0 = [string](Get-UagProp $Row 'SourceKind')
    $fromExport = ($kind0 -in @('baseline', 'run') -or ($kind0 -eq 'prepared' -and -not ([string](Get-UagProp $Row 'IniFile')).Trim()))
    foreach ($w in $lint.Warnings) {
        if ($fromExport -and ([string]$w) -match '^\d+ key\(s\) with an empty value, dropped by the module') { continue }
        $warns.Add((ConvertTo-UagSourceLineText -Text ([string]$w) -Prepared $Prepared))
    }
    foreach ($e in $lint.Errors) { $errors.Add((ConvertTo-UagSourceLineText -Text ([string]$e) -Prepared $Prepared)) }
    if ($null -ne $plan) {
        foreach ($w in $plan.Warnings) { $warns.Add($w) }
        # A source OVF Tool fetches itself: the check for a local file does not apply.
        $urlSource = ([string]$plan.Source -match '^(?i)https?://')
        foreach ($e in $plan.Errors) {
            if ($urlSource -and ([string]$e).StartsWith('[General] source not found:')) {
                $warns.Add("[General] source is a URL ($(Hide-UagUrlUserInfo ([string]$plan.Source) -Value)): OVF Tool reads the OVA from it inside the child; this script does not fetch it, so the file is not checked here")
                continue
            }
            $errors.Add($e)
        }
    } else {
        $plan = [pscustomobject]@{ Label = $label; Path = $IniPath; VmName = ''; Source = ''; Target = ''; TargetInfo = $null; Option = ''; Ip0 = ''; Ip1 = ''; Ip2 = ''
                                   Quiesce = $false; RootMinLen = 6; RootMinClass = 1; AdminMinLen = 8; Errors = @(); Warnings = @(); Prompts = @(); UemKinds = @(); AdminUsers = @(); AdminUserPrompts = @() }
    }
    if ($null -ne $Prepared) {
        foreach ($w in @($Prepared.Warnings)) { $warns.Add([string]$w) }
        foreach ($e in @($Prepared.Errors)) { $errors.Add([string]$e) }
    }
    if ($VerifyVCenterCertificate -and $plan.TargetInfo) { $plan.Prompts = @(@($plan.Prompts) + $script:UagFingerprintPrompt) }
    # 0.10.7: with a preparation the plan reads the prepared text, whose name is the NewName of the
    # row already. A plan made without one (no -Prepared, no -PrepareContext) has no way to carry
    # the name to the child: the VM would get the name of the INI, so the difference stays an error.
    $newName = ([string](Get-UagProp $Row 'NewName')).Trim()
    if ($plan.VmName) {
        if ($newName -and $newName -cne $plan.VmName) {
            $errors.Add("workbook NewName '$newName' differs from the INI name '$($plan.VmName)' and this plan was made without the preparation which writes the NewName into a prepared INI: uagdeploy would name the VM after the INI")
        } elseif (-not $newName -and $Row.Name -and $Row.Name -ne $plan.VmName) {
            $warns.Add("workbook Name '$($Row.Name)' differs from the INI VM name '$($plan.VmName)'; the VM takes the name of the INI. To name it in the workbook, fill the NewName column")
        }
        $addrWarn = Get-UagWorkbookAddressWarning -Fqdn ([string]$Row.Fqdn) -Plan $plan
        if ($addrWarn) { $warns.Add($addrWarn) }
    }
    if ($null -ne $lint.Ini) {
        # Two layouts on which the module exits inside the child (uagdeploy.psm1
        # 2842-2849, 3110-3113): a Web Reverse Proxy with a destination and no
        # proxyPattern, a Tunnel with neither tunnelConfigurationId nor
        # organizationGroupCode.
        foreach ($sec in @($lint.Ini.Keys | Where-Object { $_ -match '^WebReverseProxy\d*$' })) {
            if ((Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'proxyDestinationUrl') -and -not (Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'proxyPattern')) {
                $errors.Add("[$sec] proxyPattern is missing; the module exits the whole deployment on it")
            }
        }
        $tunnelSections = @()
        if ((Get-UagSectionValue -Ini $lint.Ini -Section 'Airwatch' -Key 'tunnelGatewayEnabled') -ieq 'true') { $tunnelSections += 'Airwatch' }
        if (Get-UagSectionValue -Ini $lint.Ini -Section 'AirwatchTunnelGateway' -Key 'apiServerUsername') { $tunnelSections += 'AirwatchTunnelGateway' }
        foreach ($sec in $tunnelSections) {
            if (-not (Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'tunnelConfigurationId') -and -not (Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'organizationGroupCode')) {
                $errors.Add("[$sec] needs tunnelConfigurationId or organizationGroupCode; the module exits without one")
            }
        }
        # The UEM configuration ID keys the module reads (uagdeploy.psm1 3131 and
        # 3163; Certificate Manager v1.08): cgConfigId for the
        # Content Gateway, memConfigurationId for the SEG. The REST name
        # cgConfigurationId, or memConfigId, deploys the gateway WITHOUT its
        # configuration ID, silently. Section names are read case-insensitively.
        foreach ($sec in @($lint.Ini.Keys | Where-Object { $_ -ieq 'AirwatchContentGateway' })) {
            if ((Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'cgConfigurationId') -and -not (Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'cgConfigId')) {
                $errors.Add("[$sec] cgConfigurationId is the REST name; the module reads cgConfigId only, so the Content Gateway would deploy without its configuration ID. Rename the key to cgConfigId.")
            }
        }
        foreach ($sec in @($lint.Ini.Keys | Where-Object { $_ -ieq 'AirwatchSecureEmailGateway' })) {
            if ((Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'memConfigId') -and -not (Get-UagSectionValue -Ini $lint.Ini -Section $sec -Key 'memConfigurationId')) {
                $errors.Add("[$sec] memConfigId is not read by the module (memConfigurationId is), so the Secure Email Gateway would deploy without its configuration ID. Rename the key to memConfigurationId.")
            }
        }
    }
    if ($null -ne $lint.Ini -and (Get-UagSectionValue -Ini $lint.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true') {
        $warns.Add('[adminSAMLSettings] enable=true: the local admin is off from the first boot, so the verification waits for the admin service without a login and opens one browser login on the new appliance, reused by every later step of the row (the identity provider must know the new appliance''s admin host as a service provider; run the deploy interactively)')
        $signWarn = Get-UagAdminSamlSignWarning -Ini $lint.Ini
        if ($signWarn) { $warns.Add($signWarn) }
    }
    $urlWarn = Get-UagHorizonUrlPathWarning -Ini $lint.Ini
    if ($urlWarn) { $warns.Add($urlWarn) }
    $opt = ([string]$plan.Option).ToLowerInvariant()
    $mgmt = if ($opt -like 'twonic*' -or $opt -like 'threenic*') { [string]$plan.Ip1 } else { [string]$plan.Ip0 }
    $extra = @{ Row = $Row; Name = [string]$Row.Name; Environment = [string]$Row.Environment; Fqdn = [string]$Row.Fqdn; Port = $Row.Port
                Ini = $lint.Ini; AllErrors = @($errors); AllWarnings = @($warns); ManagementAddress = $mgmt
                VerifyTarget = $(if ($mgmt) { $mgmt } else { [string]$Row.Fqdn })
                Prepared = $Prepared; SourcePath = $IniPath
                PreparedPath = $(if ($null -ne $Prepared -and $Prepared.Reused) { [string]$Prepared.PreparedPath } else { '' }) }
    foreach ($k in $extra.Keys) { $plan | Add-Member -NotePropertyName $k -NotePropertyValue $extra[$k] -Force }
    return $plan
}

function Get-UagDeployConflicts {
    # One VM name or one address named by two enabled rows. A clash between
    # two selected rows is an error; with a row outside the selection it is a
    # warning (the other row may be the appliance being replaced in a later
    # run).
    param([AllowEmptyCollection()][object[]]$EnabledRows, [string]$IniRoot, [AllowEmptyCollection()][object[]]$Plans)
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    # 0.10.8: a row is read with its own edits (Get-UagRowIni: the NewName column and the override
    # columns), so two rows deploying from one INI are judged by what each would deploy. A row is
    # in the selection by its Name (a plan built without one falls back on the path of its INI). An
    # INI used by several rows is named with its row, so a message tells the two apart.
    $selNames = @($Plans | ForEach-Object { [string](Get-UagProp $_ 'Name') } | Where-Object { $_ })
    $selPaths = @($Plans | ForEach-Object { [string](Get-UagProp $_ 'Path') })
    $isSel = { param($x) if ($selNames.Count -gt 0 -and $x.Name) { return ($x.Name -in $selNames) } return ($x.Path -in $selPaths) }
    $byVm = @{}; $byIp = @{}
    $uses = @{}
    # 0.11.0: the INI of a row is the one main resolved for it (a kept INI, or the export it deploys from).
    foreach ($r in @($EnabledRows)) { $q = Get-UagRowIniPath -Row $r -IniRoot $IniRoot; if ($q) { $uses[$q] = 1 + [int]$uses[$q] } }
    foreach ($r in @($EnabledRows)) {
        $p2 = Get-UagRowIniPath -Row $r -IniRoot $IniRoot
        if (-not $p2) { continue }
        $ini2 = $null
        try { $ini2 = Get-UagRowIni -Row $r -IniPath $p2 } catch { continue }
        $rowName = [string](Get-UagProp $r 'Name')
        $iniLabel = Get-UagRowIniLabel -Row $r
        $label = if ([int]$uses[$p2] -gt 1 -and $rowName) { "$iniLabel (row $rowName)" } else { $iniLabel }
        # 0.10.7: the name the VM of the row carries, the NewName column before the INI's own.
        $vm = Get-UagRowVmName -Row $r -IniName ([string](Get-UagSectionValue -Ini $ini2 -Section 'General' -Key 'name'))
        if ($vm) { if (-not $byVm.ContainsKey($vm)) { $byVm[$vm] = [System.Collections.Generic.List[object]]::new() }; $byVm[$vm].Add(@{ Path = $p2; Name = $rowName; Label = $label }) }
        foreach ($k in 'ip0', 'ip1', 'ip2', 'v6ip0', 'v6ip1', 'v6ip2') {
            $ip = ConvertTo-UagAddressKey (Get-UagSectionValue -Ini $ini2 -Section 'General' -Key $k)
            if ($ip) { if (-not $byIp.ContainsKey($ip)) { $byIp[$ip] = [System.Collections.Generic.List[object]]::new() }; $byIp[$ip].Add(@{ Path = $p2; Name = $rowName; Label = "$label $k" }) }
        }
    }
    foreach ($kv in $byVm.GetEnumerator()) {
        if ($kv.Value.Count -lt 2) { continue }
        $inSel = @($kv.Value | Where-Object { & $isSel $_ })
        $msg = "VM name '$($kv.Key)' is used by $(@($kv.Value | ForEach-Object { $_.Label }) -join ', ')"
        if ($inSel.Count -ge 2) { $errors.Add($msg) } elseif ($inSel.Count -eq 1) { $warns.Add("$msg (the other row is outside the selection)") }
    }
    foreach ($kv in $byIp.GetEnumerator()) {
        if ($kv.Value.Count -lt 2) { continue }
        $inSel = @($kv.Value | Where-Object { & $isSel $_ })
        $msg = "address $($kv.Key) is used by $(@($kv.Value | ForEach-Object { $_.Label }) -join ', ')"
        if ($inSel.Count -ge 2) { $errors.Add($msg) } elseif ($inSel.Count -eq 1) { $warns.Add("$msg (the other row is outside the selection)") }
    }
    return [pscustomobject]@{ Errors = @($errors); Warnings = @($warns) }
}

function Get-UagSideBySideNameProblem {
    # Side by side (-Mode Cycle without -InPlace): the VM name of the
    # replacement against the name of the VM it replaces (0.11.6).
    # uagdeploy.ps1 starts OVF Tool with --powerOffTarget --overwrite,
    # so a replacement under the name of the old VM powers the
    # old VM off and deletes it, while a cycle side by side keeps the old
    # appliance serving until its cut-over, and its plan says so. Such a row
    # is refused whatever -AllowOverwrite and -NoVCenterCheck say: the check
    # reads no vCenter, so it holds under -NoVCenterCheck and on a resume
    # too. The old VM is the VmName column, else Name (Get-UagOldVmName); the
    # replacement takes the VM name of the plan (the NewName column, else
    # name= of the INI). Names compare without regard to letter case, as the
    # vCenter lookup compares them (Find-UagVCenterVm), and without the
    # blanks at their ends. What passes: the old VM renamed in
    # vCenter first, its new name in VmName, the replacement under the
    # original name. In place the rule of the lookup stands (-AllowOverwrite
    # or -RenameOld, Invoke-UagVCenterLookup), and the main pass calls this
    # function side by side only. Pure. Returns the text of the refusal with
    # no row prefix, or ''. -Launched:
    # the VM name the run being resumed launched for the row; the advice of
    # another name then says a resume cannot take one (Get-UagLaunchedNameClause).
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)]$Plan, [string]$Launched = '')
    $new = ([string](Get-UagProp $Plan 'VmName')).Trim()
    $old = ([string](Get-UagOldVmName -Row $Row)).Trim()
    if (-not $new -or -not $old -or $new -ine $old) { return '' }
    $given = [bool](([string](Get-UagProp $Row 'VmName')).Trim())
    $whose = if ($new -ceq $old) { "($(if ($given) { 'the VmName column' } else { 'the Name of the row; VmName is blank' }))" }
             else { "('$old' in $(if ($given) { 'the VmName column' } else { 'the Name of the row, VmName being blank' }); names compare without regard to letter case)" }
    return ("the replacement would take the VM name '$new', the name of the VM it replaces $whose. Side by side the old appliance keeps serving until its cut-over, " +
            'and uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power the serving appliance off and delete it. ' +
            "This is refused with or without -AllowOverwrite and -NoVCenterCheck. Give the replacement a name of its own (the NewName column, or name= of its INI$(Get-UagLaunchedNameClause -Launched $Launched)), " +
            'or name the old VM in the VmName column by the name it carries in vCenter (renamed there first, when it carries this one), ' +
            'or replace the appliance in place with -InPlace -RenameOld (the INI then takes the addresses of the old appliance)')
}

function Get-UagSideBySideHitProblem {
    # Side by side: the VMs vCenter holds under the name of a replacement,
    # judged against the old appliances the cycle keeps serving (0.11.6). The rule of the workbook
    # (Get-UagSideBySideNameProblem, Get-UagCycleRowConflicts) compares the
    # names as the workbook writes them; the vCenter lookup backs it here,
    # since uagdeploy.ps1 starts OVF Tool with --powerOffTarget --overwrite.
    # -Kept maps '<vcenter>:<port>|<vm id>' to the old VM of a row as vCenter
    # holds it under the name the workbook gives it (Row, Name, Given: the
    # VmName column filled); Invoke-UagVCenterLookup looks every row up
    # before it judges a replacement. Such a VM is refused whatever the
    # switches. Any other VM which is not POWERED_OFF is refused as well,
    # with -AllowOverwrite or without it: the script knows the old
    # appliances only by the names of the workbook, so a running VM may be
    # one of them (this row's, when -OwnOld holds no VM found under its
    # name; another row's; a row outside -Only and -Environment), and a VM
    # powered off serves nothing. The one running VM let through is the
    # leftover of this row's earlier attempt (-Earlier: a resume after a
    # failed deploy step), and only when the old VM of the row was found
    # under its name: it then carries another id. -OwnOld: Name (the name
    # looked up), Given, and Vms (what vCenter holds under it). -Message is
    # the lookup's own sentence on the hits. Pure. Returns the refusal, or
    # '' when the rules of 0.10.0 decide (-AllowOverwrite, the earlier
    # attempt, the plain error). -Launched: the VM name the run being resumed launched for the row; the
    # advice of another name then says a resume cannot take one.
    param([string]$Message, [string]$VcHost, [string]$VcKey, [AllowEmptyCollection()][object[]]$Hits = @(), [hashtable]$Kept = @{}, $OwnOld, [string]$RowName, [switch]$Earlier, [string]$Launched = '')
    $vk = ([string]$VcKey).ToLowerInvariant()
    $ownName0 = "Give the replacement a name of its own (the NewName column, or name= of its INI$(Get-UagLaunchedNameClause -Launched $Launched))"
    foreach ($x in @($Hits)) {
        $k = $Kept["$vk|$([string]$x.vm)"]
        if ($null -eq $k) { continue }
        $kRow = [string](Get-UagProp $k 'Row')
        $whose = if ($kRow -ieq $RowName) { 'this row' } else { "row $kRow" }
        $how = if ([bool](Get-UagProp $k 'Given')) { 'its VmName column' } else { 'its Name, VmName being blank' }
        return ("$Message. It is the old VM of $whose ($([string]$x.vm), found under '$([string](Get-UagProp $k 'Name'))', $how), which a cycle side by side never powers off or deletes; OVF Tool would do both. " +
                "This is refused with or without -AllowOverwrite. $ownName0")
    }
    $running = @($Hits | Where-Object { [string]$_.power_state -ne 'POWERED_OFF' })
    if ($running.Count -eq 0) { return '' }
    $ownVms = @(if ($null -ne $OwnOld) { @(Get-UagProp $OwnOld 'Vms') | Where-Object { $null -ne $_ } })
    if ($Earlier -and $ownVms.Count -gt 0) { return '' }
    $hint = ''
    $ownName = [string](Get-UagProp $OwnOld 'Name')
    if ($ownName -and $ownVms.Count -eq 0) {
        $col = if ([bool](Get-UagProp $OwnOld 'Given')) { 'the VmName column of this row' } else { 'the Name of this row, VmName being blank' }
        $hint = " (vCenter $VcHost holds no VM named '$ownName', $col, so the script cannot tell a running VM from the appliance this row replaces: put the name vCenter gives the old VM in the VmName column, after renaming the old VM there first when it carries the name of the replacement)"
    }
    # The way out: a VM powered off is replaced with -AllowOverwrite, and the leftover of an earlier
    # attempt with no switch at all (the resume takes it for the VM of the earlier attempt).
    $way = if ($Earlier) { 'or, when the VM is no appliance of the workbook (the VM the earlier attempt of this row left, for one), power it off first: the resume then replaces it' }
           else { 'or, when the VM is no appliance of the workbook, power it off first and pass -AllowOverwrite' }
    return ("$Message. Side by side the cycle keeps every old appliance serving, and the script knows them only by the names the workbook gives them (VmName, else Name), " +
            "so no switch lets OVF Tool replace a VM which is not powered off: this one may be one of them$hint. " +
            "$ownName0; $way")
}

function Get-UagLaunchedNameClause {
    # The clause a refusal adds to its advice of another name for the
    # replacement, on a resume of a row whose child the run launched already: a resume refuses a changed VM
    # name for such a row (Get-UagLaunchedNameProblem), so the advice must
    # not send the administrator there. -Launched is the name the run
    # launched, '' for a fresh run or a row never launched: no clause. Pure.
    param([string]$Launched = '')
    if (-not [string]$Launched) { return '' }
    return "; not on this resume, since the run launched the replacement of this row as '$Launched' already: another name needs a new run"
}

function Get-UagLaunchNotStartedLead {
    # The first words of the detail of a deploy step whose child could not
    # be started.
    # The three handlers of a failed start take them from here (the cycle,
    # the serial child of Deploy, a window of Deploy), and
    # Test-UagChildNotStarted reads them from here for a child record with
    # no mark. They are the words these handlers wrote in every earlier
    # version, so a run folder of an earlier version is read the same way.
    return 'could not start'
}

function Get-UagChildNotStartedExtra {
    # The -Extra of the state write of a launch which could not start: the
    # child record the row holds, kept whole (pid, startedAt, launchIni,
    # vmName) and marked started = $false. The record is written before every
    # launch, so it is there when the launcher throws; it then describes no
    # child. The mark stays with the record until the next launch writes a new
    # one, also when a later early stop of the row (the address rule, the
    # password gap) rewrites the deploy step. $null when the row holds no
    # child record: nothing is to mark. Never throws.
    param([string]$RunDir, [string]$Name)
    try {
        if (-not $RunDir -or -not $Name) { return $null }
        $old = Get-UagProp (Get-UagState -RunDir $RunDir -Name $Name) 'child'
        if ($null -eq $old) { return $null }
        $child = @{}
        foreach ($p in $old.PSObject.Properties) { $child[[string]$p.Name] = $p.Value }
        $child['started'] = $false
        return @{ child = $child }
    } catch { return $null }
}

function Test-UagChildNotStarted {
    # Whether the child record of a state is the record of a launch which
    # could not start: marked so (started = $false,
    # Get-UagChildNotStartedExtra and Save-UagChildRecord), or, with no mark
    # on the record (a run folder of an earlier version), beside a deploy
    # step 'failed' whose detail begins with the words of the handlers
    # (Get-UagLaunchNotStartedLead). $false with no child record. Pure.
    param($State)
    $child = Get-UagProp $State 'child'
    if ($null -eq $child) { return $false }
    $mark = Get-UagProp $child 'started'
    if ($mark -is [bool]) { return (-not $mark) }
    $dep = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
    return [bool]([string](Get-UagProp $dep 'result') -eq 'failed' -and ([string](Get-UagProp $dep 'detail')).StartsWith((Get-UagLaunchNotStartedLead), [StringComparison]::Ordinal))
}

function Test-UagRowLaunchSeen {
    # Whether a run folder shows a uagdeploy child launched for a row: the child record of its
    # state (written before every launch since 0.10.1), a deploy step
    # 'running' (a child in flight) or 'ok' (a child reported success), or a
    # transcript or a launch copy of the row under deploy/<Name>/. The
    # prepared INI is no sign of a launch: an apply writes it before any
    # child. A deploy step 'failed' alone is none either: the early stops of
    # a cycle row (the address rule, the admin SAML stop, the IdP repair
    # stop, the password gap) write one with nothing launched. Read only;
    # never throws; $false with no state and no run folder.
    # A launch which could
    # not start is no launch. Its child record, written before the launch,
    # stays in the state and is not counted (Test-UagChildNotStarted); a
    # transcript or a launch copy under deploy/<Name>/, the signs of an
    # earlier real launch, still count.
    param($State, [string]$RunDir = '', [string]$Name = '')
    try {
        if ($null -ne $State) {
            if ($null -ne (Get-UagProp $State 'child') -and -not (Test-UagChildNotStarted -State $State)) { return $true }
            $dep = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
            if ($null -ne $dep -and [string](Get-UagProp $dep 'result') -in @('running', 'ok')) { return $true }
        }
        if ($RunDir -and $Name) {
            $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value $Name)
            if (Test-Path -LiteralPath $dir -PathType Container) {
                if (@(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*.transcript.txt' -or $_.Name -like '*.launch.ini' }).Count -gt 0) { return $true }
            }
        }
    } catch { $null = $_ }
    return $false
}

function Get-UagLaunchedVmName {
    # The VM name a run launched for a row, from what its run folder holds. Nothing when the folder shows
    # no launch (Test-UagRowLaunchSeen) or names no VM: such a row is not
    # judged. In this order: child.vmName, written before every launch since
    # 0.11.6 (Save-UagChildLaunchRecord); the detail of the deploy step
    # ('reported success for VM <name> after', or "the replacement '<name>'
    # was deployed" of a deploy step set back by a restore); then, as the
    # file token of the name (ConvertTo-UagFileToken, which the files of
    # deploy/<Name>/ are named by), the launch copy the child record names,
    # the newest transcript, a launch copy left behind, and the prepared INI
    # when the folder holds exactly one. Returns Name (the name, or its file
    # token), Exact ($false for a token) and Source (where it was read, for
    # the message). Read only; never throws.
    param($State, [string]$RunDir = '', [string]$Name = '')
    if (-not (Test-UagRowLaunchSeen -State $State -RunDir $RunDir -Name $Name)) { return }
    $found = { param([string]$n, [bool]$exact, [string]$source) return [pscustomobject]@{ Name = $n; Exact = $exact; Source = $source } }
    try {
        # The record of a launch which could not start names no VM a run launched.
        $child = if (Test-UagChildNotStarted -State $State) { $null } else { Get-UagProp $State 'child' }
        $cn = ([string](Get-UagProp $child 'vmName')).Trim()
        if ($cn) { return (& $found $cn $true 'the child record of its state file') }
        $detail = [string](Get-UagProp (Get-UagProp (Get-UagProp $State 'steps') 'deploy') 'detail')
        if ($detail -match '^uagdeploy\.ps1 reported success for VM (?<vm>.+?) after [\d.,]+ min \(ovftool finished\)') { return (& $found ([string]$Matches['vm']) $true 'the deploy step of its state file') }
        if ($detail -match "^set back by the restore: the replacement '(?<vm>[^']+)' was deployed") { return (& $found ([string]$Matches['vm']) $true 'the deploy step of its state file') }
        $leaf = { param([string]$p, [string]$suffix) $l = @(([string]$p) -split '[\\/]')[-1]; if ($l -and $l.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase) -and $l.Length -gt $suffix.Length) { return $l.Substring(0, $l.Length - $suffix.Length) } return '' }
        $li = & $leaf ([string](Get-UagProp $child 'launchIni')) '.launch.ini'
        if ($li) { return (& $found $li $false 'the launch copy its child record names') }
        if ($RunDir -and $Name) {
            $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value $Name)
            if (Test-Path -LiteralPath $dir -PathType Container) {
                $files = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue)
                $tr = @($files | Where-Object { $_.Name -like '*.transcript.txt' } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1)
                if ($tr.Count -gt 0) { $t = & $leaf ([string]$tr[0].Name) '.transcript.txt'; if ($t) { return (& $found $t $false "its transcript under deploy/$(Split-Path -Leaf $dir)/") } }
                $lc = @($files | Where-Object { $_.Name -like '*.launch.ini' } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1)
                if ($lc.Count -gt 0) { $t = & $leaf ([string]$lc[0].Name) '.launch.ini'; if ($t) { return (& $found $t $false "its launch copy under deploy/$(Split-Path -Leaf $dir)/") } }
                $pr = @($files | Where-Object { $_.Name -like '*.prepared.ini' })
                if ($pr.Count -eq 1) { $t = & $leaf ([string]$pr[0].Name) '.prepared.ini'; if ($t) { return (& $found $t $false "its prepared INI under deploy/$(Split-Path -Leaf $dir)/") } }
            }
        }
    } catch { $null = $_ }
    return
}

function Get-UagLaunchedNameProblem {
    # A resume of Deploy or Cycle continues the replacement its run launched
    # (0.11.6). The steps past a child find the replacement by the VM name of
    # the plan, so a name changed between a run and its resume (the NewName
    # column, or name= of the INI of a row with no prepared INI) made an
    # in-place resume miss the running replacement, call it absent and power
    # the old VM on beside it, both on the same addresses. Such a row is
    # refused before anything is done, in the words of the changed Fqdn of a
    # resume. -Launched: Get-UagLaunchedVmName ($null: no launch on record,
    # the row is not judged). The names compare as written (a change of letter
    # case is a change); a name known by its file token alone compares with
    # the file token of the plan's name. Pure. Returns the refusal with no row
    # prefix, or ''.
    param($Launched, [Parameter(Mandatory)]$Plan)
    if ($null -eq $Launched) { return '' }
    $was = ([string](Get-UagProp $Launched 'Name')).Trim()
    $now = ([string](Get-UagProp $Plan 'VmName')).Trim()
    if (-not $was -or -not $now) { return '' }
    $nowCmp = $now
    if (-not [bool](Get-UagProp $Launched 'Exact')) { try { $nowCmp = [string](ConvertTo-UagFileToken -Value $now) } catch { $nowCmp = $now } }
    if ($was -ceq $nowCmp) { return '' }
    return ("the VM name of the replacement of this row changed since the run launched it: it was '$was' ($([string](Get-UagProp $Launched 'Source'))) and is '$now' now. " +
            'A resume continues the replacement its run deployed, and finds it by this name. Put the name back (the NewName column, or name= of the INI), or start a new run')
}

function Select-UagRedeployRows {
    # -Redeploy of the vCenter lookup, kept only for the rows an earlier
    # attempt of the run can have left a VM for. A deploy step which is not ok says little: a cycle row
    # stopped before any launch has one too, and a resume took ANY VM under
    # the name of its replacement for "the VM left by the earlier attempt",
    # somebody else's VM or the new VM of another run included. A row stays
    # only when its run folder shows a launch (Test-UagRowLaunchSeen); in
    # place it also needs the record leftoverVm of a restore, so the lookup
    # lets only the VM of this id pass (a record with no id lets none
    # pass). With no run folder nothing shows a launch and no row stays.
    # Returns the table; the keys are compared without regard to letter case.
    param([hashtable]$Redeploy = @{}, [string]$RunDir = '', [switch]$InPlace)
    $out = @{}
    if ($null -eq $Redeploy -or -not $RunDir) { return $out }
    foreach ($k in @($Redeploy.Keys)) {
        $name = [string]$k
        if (-not $name) { continue }
        $st = $null
        try { $st = Get-UagState -RunDir $RunDir -Name $name } catch { $st = $null }
        if (-not (Test-UagRowLaunchSeen -State $st -RunDir $RunDir -Name $name)) { continue }
        if ($InPlace -and $null -eq (Get-UagProp $st 'leftoverVm')) { continue }
        $out[$name] = $Redeploy[$k]
    }
    return $out
}

function Get-UagGuardSparedIds {
    # In place with -AllowOverwrite: the ids of the two VMs under the name of
    # a replacement which OVF Tool may replace whatever their power state: the old VM of the row itself
    # (the same-name replacement of 0.8.0; the record oldVm of the state,
    # else the id the pre-flight put on the plan) and the VM a restore of
    # this row recorded as left by its earlier attempt (leftoverVm). Pure.
    param($Plan, $State)
    $ids = [System.Collections.Generic.List[string]]::new()
    $rec = Get-UagOldVmRecord -State $State
    foreach ($id in @($(if ($rec) { [string]$rec.Id }), [string](Get-UagProp $Plan 'OldVmId'), [string](Get-UagProp (Get-UagProp $State 'leftoverVm') 'id'))) {
        if ($id -and -not $ids.Contains($id)) { $ids.Add($id) }
    }
    return @($ids)
}

function Get-UagGuardBlockedVms {
    # The VMs under the name of a replacement which stop an in-place launch
    # (a
    # cycle never lets OVF Tool power off or delete a VM which serves or
    # which the run keeps). Without -AllowOverwrite, as since 0.10.0: every
    # VM the pre-flight did not name (-Named: OverwriteVmIds, the VM of the
    # earlier attempt). With it, where 0.10.0 let every VM pass: a VM which
    # is not POWERED_OFF, unless it is one of -Spared
    # (Get-UagGuardSparedIds). So a VM which appeared, or was powered on,
    # since the pre-flight stops the row. Pure. Returns the VMs.
    param([AllowEmptyCollection()][object[]]$Vms = @(), [bool]$AllowOverwrite, [AllowEmptyCollection()][string[]]$Named = @(), [AllowEmptyCollection()][string[]]$Spared = @())
    return @(@($Vms) | Where-Object { $null -ne $_ } | Where-Object {
        if ($AllowOverwrite) { [string]$_.power_state -ne 'POWERED_OFF' -and [string]$_.vm -notin @($Spared) } else { [string]$_.vm -notin @($Named) }
    })
}

function Get-UagInPlaceHitProblem {
    # In place: the VMs vCenter holds under the name of a replacement, the
    # old VM of the row left out (0.11.6). The cycle shuts down one VM per row, its
    # old VM; any other VM which is not POWERED_OFF may serve (the appliance
    # of a row the rule across rows does not count: not enabled, named
    # otherwise in vCenter, or of no row at all), and OVF Tool would power
    # it off and delete it. So such a VM is refused with -AllowOverwrite or
    # without it, in the words of the side-by-side refusal; -AllowOverwrite
    # replaces a VM which is powered off. The one running VM let through is
    # the VM a restore of this row recorded as left by its earlier attempt
    # (-Earlier: one hit, of the id on record). -Message is the lookup's own
    # sentence on the hits; -Launched as in Get-UagSideBySideHitProblem.
    # With -RenameOld, which excludes -AllowOverwrite, the way on names no
    # switch (Get-UagGuardRenameOldText -Lookup).
    # Pure. Returns the refusal, or '' when the rules of 0.10.0 decide.
    param([string]$Message, [AllowEmptyCollection()][object[]]$Hits = @(), [switch]$Earlier, [string]$Launched = '', [switch]$RenameOld)
    $running = @(@($Hits) | Where-Object { $null -ne $_ -and [string]$_.power_state -ne 'POWERED_OFF' })
    if ($running.Count -eq 0 -or $Earlier) { return '' }
    $way = if ($RenameOld) { Get-UagGuardRenameOldText -Lookup -Start -Launched $Launched }
           else { "Power it off first (-AllowOverwrite then replaces it), or give the replacement another name (the NewName column, or name= of its INI$(Get-UagLaunchedNameClause -Launched $Launched))" }
    return ("$Message. In place the cycle shuts down one VM for this row, its old VM, and this is another VM which is not powered off: it may serve, as the appliance of another row or of none. " +
            'So no switch lets OVF Tool replace a VM which is not powered off and is not the old VM of the row. ' + $way)
}

function Get-UagGuardNoSwitchText {
    # What the guard of an in-place launch says of a VM it stops with
    # -AllowOverwrite given: the VM is
    # not powered off and is neither the old VM of the row nor the VM of its
    # earlier attempt, so no switch replaces it. One text for the guard
    # before the launch and its early form before the shutdown.
    return ('It is not powered off, and it is neither the old VM of this row nor the VM an earlier attempt of this row left: no switch lets OVF Tool replace such a VM, -AllowOverwrite included. ' +
            'Power it off in vCenter first (-AllowOverwrite then replaces it), or rename or remove it; then -Resume')
}

function Get-UagGuardRenameOldText {
    # What the guard of an in-place launch says of a VM it stops in a run
    # with -RenameOld: -RenameOld and -AllowOverwrite exclude each other, so the advice
    # names no switch. -IsOld: the VM is the old VM of the row, found under
    # the name of the replacement (its name not freed); it is the rollback
    # of the row and is never to be removed. One text for the guard before
    # the launch and its early form before the shutdown. -Lookup: the way on
    # of the dry-run vCenter lookup in such a run, for a VM under the name of
    # the replacement, in lower case (-Start: as the start of a sentence) and
    # with no -Resume (a fresh run has none); -Launched as in
    # Get-UagSideBySideHitProblem.
    param([switch]$IsOld, [switch]$Lookup, [switch]$Start, [string]$Launched = '')
    if ($Lookup) {
        $way = "rename or remove it in vCenter, or give the replacement another name (the NewName column, or name= of its INI$(Get-UagLaunchedNameClause -Launched $Launched))"
        if ($Start) { return ('R' + $way.Substring(1)) }
        return $way
    }
    if ($IsOld) { return 'It is the VM of the appliance being replaced: its name was not freed. Give the replacement another name in the INI, or rename the old VM in vCenter; then -Resume' }
    return 'It is not a VM this run made or was told to replace: rename or remove it in vCenter; then -Resume'
}

function Get-UagKeptVmRefusal {
    # What the lookup, the guard and the early stop say of a VM under the
    # name of a new VM which the run kept for the row (0.11.7): an earlier
    # lookup or guard of this run folder found it outside the folder the new
    # VM goes to and promised to leave it alone, and a child may have changed
    # it since (OVF Tool reaching outside its --vmFolder). So no switch lets
    # OVF Tool replace it, -AllowOverwrite included, and the way on names no
    # switch (the words of Get-UagGuardRenameOldText -Lookup). -Ids: the VMs;
    # -Launched as in Get-UagSideBySideHitProblem. Pure.
    param([AllowEmptyCollection()][string[]]$Ids = @(), [string]$Launched = '')
    $which = if (@($Ids).Count -gt 0) { " ($(@($Ids) -join ', '))" } else { '' }
    return ("This run kept it for this row${which}: a lookup or guard of this run folder found it outside the folder the new VM goes to and promised to leave it alone, " +
            "so no switch lets OVF Tool replace it, -AllowOverwrite included. $(Get-UagGuardRenameOldText -Lookup -Start -Launched $Launched)")
}

function Get-UagEarlyGuardStop {
    # The rule of the guard before an in-place launch, asked once more before
    # anything of the row is drained or shut down. The order of a row stays the one of 0.10.0: export,
    # rename, shutdown, guard, child; the guard itself stands right before
    # the child, where a VM under the name of the replacement is seen last.
    # A VM the guard would stop is, as a rule, there before the shutdown
    # too, and the appliance was then shut down for a launch which never
    # took place, to be powered on again by the restore. So the shutdown
    # step, with the vCenter session it holds and one more name query, asks
    # the rule first, while its old VM is found running (-OldVmId, never a
    # VM in the way: -RenameOld frees its name, and -AllowOverwrite lets OVF
    # Tool replace it). Returns the detail of the stop ('not launched: ...',
    # the words of the guard), or '' when no VM stops the launch or the
    # query cannot be made: the guard before the launch then decides, as
    # before. Read only; never throws.
    #
    # 0.11.7: the early form follows the folder the
    # new VM goes to, as the guard before the launch does
    # (Test-UagInPlaceLaunchGuard): the VMs vCenter lists for this folder
    # (Get-UagLaunchNameScope, Split-UagNameHits) are judged by the rule of
    # 0.11.6, a VM of the name elsewhere is left alone, and a VM the dry run
    # kept outside the folder (NameSeen.kept) stops the row once the folder
    # lists it. With a doubt about the folder (no folder known, a folder id
    # other than the one the dry run judged, a list which cannot be read, the
    # per-folder rule closed for the run) the whole vCenter decides, as in
    # 0.11.6, for a plan the per-folder rule did not relax; a relaxed plan is
    # then left to the guard, which tries the lookups again.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Vc, [string]$OldVmId = '', $State)
    try {
        $vmName = [string]$Plan.VmName
        if (-not $vmName) { return '' }
        $found = @(Find-UagVCenterVm -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -Name $vmName | Where-Object { $null -ne $_ -and (-not $OldVmId -or [string]$_.vm -ne $OldVmId) })
        if ($found.Count -eq 0) { return '' }
        $scope = Get-UagLaunchNameScope -Plan $Plan -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -Cache @{}
        $split = Split-UagNameHits -Hits $found -Scope $scope -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -Name $vmName
        $judgedId = [string](Get-UagProp (Get-UagProp $Plan 'NameScope') 'FolderId')
        $doubt = ([bool]$split.Doubt -or -not [bool]$split.Asked -or ($judgedId -and [string](Get-UagProp $scope 'FolderId') -ne $judgedId))
        if ($doubt -and [bool](Get-UagProp $Plan 'NameRelaxed')) { return '' }
        $inFolder = @(if ($doubt) { $found } else { @($split.InFolder) | Where-Object { $null -ne $_ -and (-not $OldVmId -or [string]$_.vm -ne $OldVmId) } })
        if ($inFolder.Count -eq 0) { return '' }
        $all = ($Context.ContainsKey('AllowOverwrite') -and [bool]$Context.AllowOverwrite)
        $named = @(@(Get-UagProp $Plan 'OverwriteVmIds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $promised = @(@(Get-UagProp (Get-UagProp $Plan 'NameSeen') 'kept') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        # 0.11.7: the VMs earlier records of the row kept count as kept too.
        $keptEarlier = @(Get-UagKeptBeforeIds -Plan $Plan -State $State | Where-Object { $_ -notin $promised })
        $promised = @(@($promised) + @($keptEarlier))
        $spared = @(@(Get-UagGuardSparedIds -Plan $Plan -State $State) + @([string](Get-UagProp $Plan 'EarlierVmId')) | Where-Object { $_ -and $_ -notin $promised } | Select-Object -Unique)
        $byRule = @(@(Get-UagGuardBlockedVms -Vms $inFolder -AllowOverwrite $all -Named $named -Spared $spared) | ForEach-Object { [string]$_.vm })
        $blocked = @($inFolder | Where-Object { [string]$_.vm -in $promised -or [string]$_.vm -in $byRule })
        if ($blocked.Count -eq 0) { return '' }
        $on = (@($blocked | Where-Object { [string]$_.power_state -ne 'POWERED_OFF' }).Count -gt 0)
        $wasKept = (@($blocked | Where-Object { [string]$_.vm -in $promised }).Count -gt 0)
        $earlierHit = @($blocked | Where-Object { [string]$_.vm -in $keptEarlier } | ForEach-Object { [string]$_.vm })
        # -RenameOld and -AllowOverwrite exclude each other, so a run with -RenameOld is not advised the switch its
        # resume refuses (Get-UagGuardRenameOldText).
        $renamed = ($Context.ContainsKey('RenameOld') -and [bool]$Context.RenameOld)
        $launched0 = ''
        if ($earlierHit.Count -gt 0) { try { $launched0 = [string](Get-UagProp (Get-UagLaunchedVmName -State $State -RunDir ([string]$Context['RunDir']) -Name ([string]$Plan.Name)) 'Name') } catch { $launched0 = '' } }
        $who = if ($earlierHit.Count -gt 0) { Get-UagKeptVmRefusal -Ids $earlierHit -Launched $launched0 }
               elseif ($wasKept) { 'The dry run found it outside the folder the new VM goes to and kept it: it sits in this folder now (moved or renamed into the folder, or the folder renamed or moved). Check in vCenter where it sits, then -Resume' }
               elseif ($all) { Get-UagGuardNoSwitchText }
               elseif ($renamed) { Get-UagGuardRenameOldText }
               else { "It is not a VM this run made or was told to replace: rename or remove it in vCenter, or $(if ($on) { 'power it off and ' })pass -AllowOverwrite; then -Resume" }
        $at = if (-not $doubt) { " in $(Get-UagNameScopeText -Scope $scope), the folder the new VM goes to" } else { '' }
        return ("not launched: a VM named '$vmName' exists in vCenter $([string]$Vc.VcHost) ($(@($blocked | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', '))$at; uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $who. " +
                'Seen before the shutdown of the old appliance, which was not shut down and keeps serving')
    } catch { return '' }
}

function Get-UagKeptBeforeIds {
    # The ids of the VMs earlier records nameSeen of a row kept (0.11.7): the
    # keptBefore of the plan's NameSeen and every VM the record of -State
    # keeps (EverKept, when it applies to the plan). The guard and the early
    # stop add them to the VMs the dry run kept. Pure apart from reading its
    # inputs; never throws.
    param($Plan, $State)
    $ids = [System.Collections.Generic.List[string]]::new()
    try {
        foreach ($id in @(@(Get-UagProp (Get-UagProp $Plan 'NameSeen') 'keptBefore') | Where-Object { $_ } | ForEach-Object { [string]$_ })) { if (-not $ids.Contains($id)) { $ids.Add($id) } }
        $rec = if ($null -ne $State) { Get-UagNameSeenRecord -State $State -Plan $Plan } else { $null }
        if ($null -ne $rec) { foreach ($id in @(@($rec.EverKept) | Where-Object { $_ })) { if (-not $ids.Contains([string]$id)) { $ids.Add([string]$id) } } }
        # 0.11.7: never the row's own old VM.
        foreach ($own in @(Get-UagOwnOldVmIds -Plan $Plan -State $State)) { $null = $ids.Remove($own) }
    } catch { $null = $_ }
    return @($ids)
}

function Get-UagRowIniNames {
    # The name each row of a workbook gives the VM of its deployment through
    # its INI ([General] name), by the line of the row. For the rows whose NewName cell
    # is blank: a filled cell names the VM. The INI is read as the row
    # would deploy it (Get-UagRowIni), from the file main resolved for the
    # row (Get-UagRowIniPath). A row with no line, no INI or an INI which
    # cannot be read gives none, and no error of its own. Read only; never
    # throws. Returns a table: line (text) -> name.
    param([AllowEmptyCollection()][object[]]$Rows = @(), [string]$IniRoot = '')
    $out = @{}
    foreach ($r in @($Rows)) {
        if ($null -eq $r) { continue }
        $line = ([string](Get-UagProp $r 'Line')).Trim()
        if (-not $line -or $out.ContainsKey($line) -or ([string](Get-UagProp $r 'NewName')).Trim()) { continue }
        try {
            $p = Get-UagRowIniPath -Row $r -IniRoot $IniRoot
            if (-not $p) { continue }
            $n = ([string](Get-UagSectionValue -Ini (Get-UagRowIni -Row $r -IniPath $p) -Section 'General' -Key 'name')).Trim()
            if ($n) { $out[$line] = $n }
        } catch { $null = $_ }
    }
    return $out
}

function Get-UagRowTargetHosts {
    # The vCenter Server each row of a workbook names in its INI (the host
    # of [General] target), by the line of the row. The INI is read as
    # the row would deploy it (Get-UagRowIni), from the file main resolved
    # for the row (Get-UagRowIniPath). A row with no line, no INI, no
    # target or a target which does not read as a locator gives none, and
    # no error of its own. Only the host is kept, in lower case, never the
    # user or a password the locator may carry. Read only; never throws.
    # Returns a table: line (text) -> host.
    param([AllowEmptyCollection()][object[]]$Rows = @(), [string]$IniRoot = '')
    $out = @{}
    foreach ($r in @($Rows)) {
        if ($null -eq $r) { continue }
        $line = ([string](Get-UagProp $r 'Line')).Trim()
        if (-not $line -or $out.ContainsKey($line)) { continue }
        try {
            $p = Get-UagRowIniPath -Row $r -IniRoot $IniRoot
            if (-not $p) { continue }
            $t = ([string](Get-UagSectionValue -Ini (Get-UagRowIni -Row $r -IniPath $p) -Section 'General' -Key 'target')).Trim()
            $ti = if ($t) { Get-UagTargetInfo -Target $t } else { $null }
            if ($null -ne $ti -and [string]$ti.HostName) { $out[$line] = ([string]$ti.HostName).ToLowerInvariant() }
        } catch { $null = $_ }
    }
    return $out
}

function Get-UagCycleRowConflicts {
    # Cycle only: two selected rows naming one
    # appliance (the same Fqdn, case-insensitive) are an error in every cycle;
    # with -InPlace two selected rows naming one VM to shut down (the VmName
    # column, blank meaning Name) are an error, since both members of a block
    # would shut the same VM down. Pure; the rows are the selected workbook
    # rows. Returns Errors.
    # 0.11.6: -Plans, the deploy plans of the rows (Name, and VmName:
    # the name the replacement takes), adds the rule on the VM names across
    # the rows. uagdeploy.ps1 starts OVF Tool with --powerOffTarget
    # --overwrite, so a replacement under the name of the old VM of ANOTHER
    # selected row (Get-UagOldVmName: its VmName column, else its Name) would
    # power this VM off and delete it: side by side it serves until the
    # cut-over of its row, in place it serves until its own shutdown and is
    # the rollback of its row afterwards. Such a replacement is an error in
    # every cycle, and no switch lifts it. Names compare without regard to
    # letter case, as the vCenter lookup compares them, and without the
    # blanks at their ends. A replacement under the name of its OWN old VM
    # is the rule of Get-UagSideBySideNameProblem side by side and of the
    # lookup in place. A row with no plan, or a plan naming no VM, takes no
    # part; without -Plans the function does what it did in 0.9.0.
    # -OldVmRows: the rows whose old VMs a replacement
    # must not take, every enabled row of the workbook. A row left out by
    # -Only or -Environment still describes an appliance which serves, so
    # the selection never switches the rule off. The selected rows count
    # whatever this list holds. A row of this list is told apart from the
    # selected rows by its line, so one sharing its Name with a selected
    # row counts too.
    # -WorkbookRows: every row the workbook import reads (a row with
    # any filled cell), given by main under
    # -NoVCenterCheck, where no vCenter lookup backs the rule and the
    # workbook is the one guard of the VMs it names. Every row with a Name
    # then counts, enabled or not, told apart from the selected rows by its
    # line (a row sharing its Name with a selected row, of another
    # Environment for one, counts too), and with both names it gives a VM:
    # VmName, else Name, and its NewName when the cell is filled (the VM its
    # last deployment made). Without -WorkbookRows the rule is the one of
    # -OldVmRows above. The refusal for a row outside the selection no
    # longer says its VM keeps serving, which the script has not seen: it
    # says what the workbook names, and every way on (another name; the
    # VmName cell of the other row; a row describing the appliance this
    # cycle creates left not enabled; for a row not enabled, its cells
    # corrected, or the run without -NoVCenterCheck). -Launched: the Name of
    # a row -> the VM name the run being resumed launched for it; the advice
    # of another name then says a resume cannot take one.
    # -IniNames: the line of
    # a workbook row -> [General] name of its INI (Get-UagRowIniNames). A
    # row with a blank NewName cell names the VM of its deployment through
    # its INI (Get-UagRowVmName), so under -WorkbookRows this name counts
    # for a row outside the selection too, as its NewName cell does when it
    # is filled. A row the table does not hold gives no such name. Such a
    # name counts under -NoVCenterCheck alone, so its refusal names the run
    # without -NoVCenterCheck as a way on.
    # -RowHosts: the line of a workbook row -> the vCenter Server its INI
    # targets, in lower case (Get-UagRowTargetHosts). OVF Tool replaces a VM
    # in the vCenter of the target of a replacement only, so a row whose VMs
    # sit in another vCenter takes no part for this replacement: a selected
    # row by the target of its plan, a row outside the selection by this
    # table. Only when both hosts are known; an unknown host on either side
    # compares the names as before, with the lookup on and under
    # -NoVCenterCheck.
    param([AllowEmptyCollection()][object[]]$Rows, [switch]$InPlace, [AllowEmptyCollection()][object[]]$Plans = @(), [AllowEmptyCollection()][object[]]$OldVmRows = @(),
          [AllowEmptyCollection()][object[]]$WorkbookRows = @(), [hashtable]$Launched = @{}, [hashtable]$IniNames = @{}, [hashtable]$RowHosts = @{})
    $errors = [System.Collections.Generic.List[string]]::new()
    $byFqdn = @{}; $byVm = @{}
    foreach ($r in @($Rows)) {
        $f = ([string]$r.Fqdn).Trim().ToLowerInvariant()
        if ($f) {
            if ($byFqdn.ContainsKey($f)) { $errors.Add("rows $($byFqdn[$f]) and $($r.Name) name the same appliance ($(([string]$r.Fqdn).Trim()))") }
            else { $byFqdn[$f] = [string]$r.Name }
        }
        if ($InPlace) {
            $vm = Get-UagOldVmName -Row $r
            if ($vm) {
                if ($byVm.ContainsKey($vm)) { $errors.Add("rows $($byVm[$vm]) and $($r.Name) name the same VM to shut down ('$vm')") }
                else { $byVm[$vm] = [string]$r.Name }
            }
        }
    }
    # The name each replacement takes, by the Name of its row (a hashtable compares keys without regard to letter case).
    $newVm = @{}
    # The vCenter Server of each replacement, by the Name of its row ('' when its plan names none).
    $planHost = @{}
    foreach ($pl in @($Plans)) {
        if ($null -eq $pl) { continue }
        $pn = ([string](Get-UagProp $pl 'Name')).Trim(); $pv = ([string](Get-UagProp $pl 'VmName')).Trim()
        if ($pn -and $pv) { $newVm[$pn] = $pv }
        $ph = ([string](Get-UagProp (Get-UagProp $pl 'TargetInfo') 'HostName')).Trim().ToLowerInvariant()
        if ($pn -and $ph) { $planHost[$pn] = $ph }
    }
    $hostAt = @{}
    if ($null -ne $RowHosts) { foreach ($k in @($RowHosts.Keys)) { $hostAt[([string]$k).Trim()] = ([string]$RowHosts[$k]).Trim().ToLowerInvariant() } }
    if ($newVm.Count -gt 0) {
        # The rows whose VMs count: the selected rows, then the rows outside the selection. With
        # the vCenter lookup on these are the enabled rows (-OldVmRows); under -NoVCenterCheck every
        # row of the workbook with a Name (-WorkbookRows). Both by their line.
        $lineOf = { param($x) return ([string](Get-UagProp $x 'Line')).Trim() }
        $selNames = @{}; $selLines = @{}
        foreach ($r in @($Rows)) {
            if ($null -eq $r) { continue }
            $n0 = ([string]$r.Name).Trim(); if ($n0) { $selNames[$n0] = $true }
            $l0 = & $lineOf $r; if ($l0) { $selLines[$l0] = $true }
        }
        $guardAll = (@($WorkbookRows | Where-Object { $null -ne $_ }).Count -gt 0)
        $iniOf = @{}
        if ($null -ne $IniNames) { foreach ($k in @($IniNames.Keys)) { $iniOf[([string]$k).Trim()] = ([string]$IniNames[$k]).Trim() } }
        $oldRows = [System.Collections.Generic.List[object]]::new()
        foreach ($r in @($Rows)) { if ($null -ne $r) { $oldRows.Add([pscustomobject]@{ Row = $r; Outside = $false; Enabled = $true }) } }
        if ($guardAll) {
            $enabledLines = @{}
            foreach ($r in @($OldVmRows)) { if ($null -ne $r) { $l0 = & $lineOf $r; if ($l0) { $enabledLines[$l0] = $true } } }
            $seenLines = @{}
            foreach ($r in @($WorkbookRows)) {
                if ($null -eq $r -or -not ([string]$r.Name).Trim()) { continue }
                $l0 = & $lineOf $r
                # A selected row, by its line; a row with no line number (a caller outside main) by the object itself.
                if ($l0) { if ($selLines.ContainsKey($l0) -or $seenLines.ContainsKey($l0)) { continue }; $seenLines[$l0] = $true }
                elseif (@($Rows | Where-Object { [object]::ReferenceEquals($_, $r) }).Count -gt 0) { continue }
                $en = if ($l0) { $enabledLines.ContainsKey($l0) } else { @($OldVmRows | Where-Object { [object]::ReferenceEquals($_, $r) }).Count -gt 0 }
                $oldRows.Add([pscustomobject]@{ Row = $r; Outside = $true; Enabled = [bool]$en })
            }
        } else {
            # The enabled rows are told apart from the
            # selected rows by their line too, so an enabled row outside the selection sharing its Name
            # with a selected row (of another Environment, say) counts; a row with no line number (a
            # caller outside main) by its Name, as before.
            $outside = @{}; $seenLines = @{}
            foreach ($r in @($OldVmRows)) {
                if ($null -eq $r) { continue }
                $n0 = ([string]$r.Name).Trim()
                if (-not $n0 -or @($Rows | Where-Object { [object]::ReferenceEquals($_, $r) }).Count -gt 0) { continue }
                $l0 = & $lineOf $r
                if ($l0) { if ($selLines.ContainsKey($l0) -or $seenLines.ContainsKey($l0)) { continue }; $seenLines[$l0] = $true }
                else { if ($selNames.ContainsKey($n0) -or $outside.ContainsKey($n0)) { continue }; $outside[$n0] = $true }
                $oldRows.Add([pscustomobject]@{ Row = $r; Outside = $true; Enabled = $true })
            }
        }
        $ovf = 'uagdeploy starts OVF Tool with --powerOffTarget --overwrite, which would power'
        foreach ($r in @($Rows)) {
            $name = ([string]$r.Name).Trim()
            if (-not $name -or -not $newVm.ContainsKey($name)) { continue }
            $nv = [string]$newVm[$name]
            $own = "a name of its own for the replacement (the NewName column, or name= of its INI$(Get-UagLaunchedNameClause -Launched $(if ($null -ne $Launched -and $Launched.ContainsKey($name)) { [string]$Launched[$name] } else { '' })))"
            $myHost = if ($planHost.ContainsKey($name)) { [string]$planHost[$name] } else { '' }
            foreach ($e in $oldRows) {
                $o = $e.Row
                $oName = ([string]$o.Name).Trim()
                if (-not $oName) { continue }
                # The row itself: among the selected rows by its Name (listed once), outside them never (told apart above).
                if (-not $e.Outside -and $oName -ieq $name) { continue }
                # A row whose VMs sit in another vCenter Server than the target of this replacement, both known.
                $oHost = if (-not $e.Outside) { if ($planHost.ContainsKey($oName)) { [string]$planHost[$oName] } else { '' } }
                         else { $oL = & $lineOf $o; if ($oL -and $hostAt.ContainsKey($oL)) { [string]$hostAt[$oL] } else { '' } }
                if ($myHost -and $oHost -and $myHost -ne $oHost) { continue }
                # The names the other row gives a VM: its old VM and, for a row outside the selection
                # under -NoVCenterCheck, the VM of its deployment: its NewName column, else name= of its INI.
                $cands = [System.Collections.Generic.List[object]]::new()
                $old = ([string](Get-UagOldVmName -Row $o)).Trim()
                $oGiven = [bool](([string](Get-UagProp $o 'VmName')).Trim())
                if ($old) { $cands.Add([pscustomobject]@{ Vm = $old; Cell = 'Old'; Where = "'$old' in $(if ($oGiven) { 'its VmName column' } else { 'its Name, VmName being blank' })" }) }
                $oNew = ([string](Get-UagProp $o 'NewName')).Trim()
                if ($guardAll -and $e.Outside -and $oNew -and $oNew -ine $old) { $cands.Add([pscustomobject]@{ Vm = $oNew; Cell = 'NewName'; Where = "'$oNew' in its NewName column, the name it gives the VM of its deployment" }) }
                $oLine = & $lineOf $o
                $oIni = if ($guardAll -and $e.Outside -and -not $oNew -and $oLine -and $iniOf.ContainsKey($oLine)) { [string]$iniOf[$oLine] } else { '' }
                if ($oIni -and $oIni -ine $old) { $cands.Add([pscustomobject]@{ Vm = $oIni; Cell = 'Ini'; Where = "'$oIni' in name= of its INI, the name it gives the VM of its deployment" }) }
                foreach ($c in $cands) {
                    if ($nv -ine [string]$c.Vm) { continue }
                    $whose = "$($c.Where)$(if ($nv -cne [string]$c.Vm) { '; names compare without regard to letter case' })"
                    $head = "row $($r.Line) [$name]: the replacement would take the VM name '$nv', "
                    # A name of the deployment of the other row (its NewName cell, else name= of its INI) is lifted by
                    # its NewName cell, never by its VmName cell.
                    $vmCell = if ([string]$c.Cell -in @('NewName', 'Ini')) { "when the VM of the deployment of row $($o.Line) carries another name, this name in its NewName cell" }
                              else { "when the VM of row $($o.Line) carries another name in vCenter, this name in its VmName cell" }
                    if (-not $e.Outside) {
                        $serves = if ($InPlace) { "which serves until its own shutdown and then stays powered off as the rollback of $oName" } else { "which keeps serving until the cut-over of $oName" }
                        $lifts = if ($InPlace) { '-AllowOverwrite and -RenameOld' } else { '-AllowOverwrite and -NoVCenterCheck' }
                        $errors.Add("${head}the name of the old VM of row $($o.Line) [$oName] ($whose), $serves. " +
                                    "$ovf this VM off and delete it. This is refused with or without $lifts. " +
                                    "The ways on: $own; or, $vmCell")
                    } elseif ($e.Enabled) {
                        # A name of the deployment of the other row (its NewName cell, else name= of its INI) counts
                        # under -NoVCenterCheck alone, so -NoVCenterCheck does not lift it, and the run without it lets
                        # vCenter decide. The old VM of the row counts in both.
                        $deployName = ([string]$c.Cell -in @('NewName', 'Ini'))
                        $lifts = if ($deployName) { '-AllowOverwrite' } elseif ($InPlace) { '-AllowOverwrite and -RenameOld' } else { '-AllowOverwrite and -NoVCenterCheck' }
                        $third = if ($deployName) { 'or the run without -NoVCenterCheck: vCenter then decides' }
                                 elseif ($guardAll) { "or, when row $($o.Line) describes the appliance this cycle creates, the run without -NoVCenterCheck, its row left not enabled until the cycle is done: vCenter then decides" }
                                 else { "or, when row $($o.Line) describes the appliance this cycle creates, its row left not enabled until the cycle is done" }
                        $errors.Add("${head}which the workbook names as the VM of row $($o.Line) [$oName] ($whose). This row is enabled and not selected in this run, so its VM counts as an appliance in service, whatever -Only and -Environment select. " +
                                    "$ovf a VM of this name off and delete it; this is refused with or without $lifts. " +
                                    "The ways on: $own; or, $vmCell; $third")
                    } else {
                        $errors.Add("${head}which the workbook names as the VM of row $($o.Line) [$oName] ($whose). This row is not enabled, but under -NoVCenterCheck the workbook is the one guard of the VMs it names, so every row with a Name in it counts, enabled or not, by its VmName, else its Name, and by the name of its deployment (a filled NewName, else name= of its INI). " +
                                    "$ovf a VM of this name off and delete it; this is refused with or without -AllowOverwrite. " +
                                    "The ways on: $own; or the cells of row $($o.Line) corrected (Name, VmName, NewName$(if ([string]$c.Cell -eq 'Ini') { ', or name= of its INI' })) when it describes no VM any more; or the run without -NoVCenterCheck, where vCenter decides")
                    }
                }
            }
        }
    }
    return [pscustomobject]@{ Errors = @($errors) }
}

function Get-UagOldVmRecord {
    # The record 'oldVm' of a row's state as one object (0.10.0): Id, Name
    # (the name the VM had before this run touched it), RenamedTo (the
    # suffixed name -RenameOld gave it; '' when it carries its own name) and
    # PowerStateBefore. Nothing when the state holds no record with an id.
    param($State)
    $o = if ($null -ne $State) { Get-UagProp $State 'oldVm' } else { $null }
    if ($null -eq $o) { return }
    $id = [string](Get-UagProp $o 'id')
    if (-not $id) { return }
    return [pscustomobject]@{ Id = $id; Name = [string](Get-UagProp $o 'name'); RenamedTo = [string](Get-UagProp $o 'renamedTo'); PowerStateBefore = [string](Get-UagProp $o 'powerStateBefore') }
}

function Find-UagOldVm {
    # The VM of the appliance being replaced (0.10.0: every later lookup of the old VM is by id). With
    # -VmId the id alone decides which VM it is: the names the VM is known
    # under (-Names: the suffixed name of -RenameOld, the original name) are
    # asked first through the name query, a request seen live, and a hit
    # counts only when it carries the id; a VM not found under these names is
    # read by its id (GET /vcenter/vm/{vm}, Get-UagVCenterVmById), so a VM
    # renamed by this run, or by hand, is still found, and a second VM under
    # the old name is never taken for it. No VM with the id: Gone is set and
    # no name is tried in its place. Without an id (the first lookup of a run)
    # the first of -Names decides: one VM is the VM; several VMs under one
    # name are returned as Candidates and none is chosen. Returns Vm (name,
    # vm, power_state; $null when not found), Candidates and Gone. A failed
    # request throws.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [AllowEmptyCollection()][string[]]$Names = @())
    $list = @($Names | Where-Object { $_ } | Select-Object -Unique)
    if ($VmId) {
        foreach ($n in $list) {
            $hit = @(Find-UagVCenterVm -VcHost $VcHost -Port $Port -Token $Token -Name $n | Where-Object { [string]$_.vm -eq $VmId })
            if ($hit.Count -gt 0) { return [pscustomobject]@{ Vm = $hit[0]; Candidates = @(); Gone = $false } }
        }
        $vm = Get-UagVCenterVmById -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId
        return [pscustomobject]@{ Vm = $vm; Candidates = @(); Gone = ($null -eq $vm) }
    }
    if ($list.Count -gt 0) {
        $found = @(Find-UagVCenterVm -VcHost $VcHost -Port $Port -Token $Token -Name $list[0])
        if ($found.Count -eq 1) { return [pscustomobject]@{ Vm = $found[0]; Candidates = @(); Gone = $false } }
        if ($found.Count -gt 1) { return [pscustomobject]@{ Vm = $null; Candidates = @($found); Gone = $false } }
    }
    return [pscustomobject]@{ Vm = $null; Candidates = @(); Gone = $false }
}

function Get-UagPlanFolderCheck {
    # The VM folder a row names, checked in the dry run (0.11.6). OVF
    # Tool takes [General] folder as --vmFolder (the stock uagdeploy.ps1,
    # lines 146 and 440 to 441) and stops at the deployment when vCenter
    # holds no such folder; in place this comes after the old appliance is
    # shut down, and the restore powers it on again. So the folder of the INI
    # as deployed is resolved in the datacenter its target names
    # (Get-UagTargetDatacenter, Resolve-UagVcVmFolderPath), with the session
    # the vCenter lookup holds. The INI as deployed is Plan.Ini: the parse of
    # the prepared INI when the row has one, else of its INI, the edits of
    # the row (NewName, the override columns) included; the file is never
    # read again here. Nothing is checked, and nothing is asked of vCenter,
    # for a plan with no folder or no target, or whose folder the placement
    # discovery filled from vCenter in this process
    # (Prepared.FolderFromVCenter): the folder of the VM being replaced, or
    # one picked from the numbered list of VM folders, both read from vCenter
    # a moment before. A folder of a prepared INI reused on a -Resume is
    # checked: it was read in an earlier process. A folder the vCenter
    # account of the run cannot see reads as missing: OVF Tool deploys with
    # the credential of this run too. Returns nothing when nothing is
    # checked; else Error (the folder is missing: the dry run stops),
    # Warning (the check cannot tell, or the path is written in a form OVF
    # Tool may read otherwise: the row goes on), Line (the folder exists;
    # the lookup adds the rows naming it) and Result (of
    # Resolve-UagVcVmFolderPath, $null when the target names no datacenter).
    # Never throws: a failure is the warning. -OldVmOff:
    # in place, the old VM of a resumed row whose export or shutdown is done
    # earlier in this run and which is not running now ("VM '<name>', <id>,
    # is <state>"); the texts then say the appliance is out of service
    # already, and how it comes back.
    param([Parameter(Mandatory)]$Plan, [string]$VcHost, [int]$Port, [string]$Token, [hashtable]$Cache = @{}, [switch]$InPlace, [string]$OldVmOff = '')
    $ini = Get-UagProp $Plan 'Ini'
    if ($null -eq $ini) { return }
    $folder = [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'folder')
    if (-not $folder) { return }
    $prep = Get-UagProp $Plan 'Prepared'
    if ($null -ne $prep -and [bool](Get-UagProp $prep 'FolderFromVCenter')) { return }
    $ti = Get-UagProp $Plan 'TargetInfo'
    if ($null -eq $ti) { return }
    $label = [string](Get-UagProp $Plan 'Label')
    $then = if ($InPlace -and $OldVmOff) { ", and the old appliance is out of service already ($OldVmOff)" }
            elseif ($InPlace) { ', in place after the old appliance is shut down' } else { '' }
    $result = { param([string]$e, [string]$w, [string]$l, $r) return [pscustomobject]@{ Error = $e; Warning = $w; Line = $l; Result = $r } }
    $unsure = { param([string]$why, $r) return (& $result '' "[$label] [General] folder '$folder' could not be checked in vCenter ${VcHost}: $why. The row goes on; OVF Tool stops at the deployment when vCenter holds no such folder$then" '' $r) }
    try {
        $dc = Get-UagTargetDatacenter -Path ([string](Get-UagProp $ti 'Path'))
        if ($dc.Problem) { return (& $unsure ([string]$dc.Problem) $null) }
        $r = Resolve-UagVcVmFolderPath -VcHost $VcHost -Port $Port -Token $Token -Datacenter ([string]$dc.Datacenter) -FolderPath $folder -Cache $Cache
        if ($r.State -eq 'found') {
            # a path of slashes alone ('/', '//') names no folder, only the top of the datacenter.
            if ($r.Irregular -and -not [string]$r.Path) { return (& $result '' "[$label] [General] folder '$folder': the path names no folder, only the top level of datacenter '$($dc.Datacenter)' of vCenter $VcHost, and how OVF Tool reads it is not known. Leave [General] folder out to deploy at the top level of the datacenter" '' $r) }
            if ($r.Irregular) { return (& $result '' "[$label] [General] folder '$folder': the VM folder $($r.Path) exists in datacenter '$($dc.Datacenter)' of vCenter $VcHost, but the path holds an empty part (a '/' at its start or its end, or two in a row), and how OVF Tool reads it is not known. Write it as $($r.Path)" '' $r) }
            return (& $result '' '' "VM folder: '$folder' ([General] folder) exists in datacenter '$($dc.Datacenter)' of vCenter $VcHost" $r)
        }
        if ($r.State -eq 'absent') {
            $where = if ($r.Parent) { "inside '$($r.Parent)'" } else { 'at its top level' }
            $why = if ($r.Hint) { " ($($r.Hint))" } else { '' }
            # Where the folder of the row comes from, for the way out: a cell of the workbook column, or the INI.
            # A prepared INI reused on a resume is deployed as the run prepared it: it has to be prepared again.
            # A cell holding the INI's own value sets nothing (Get-UagRowIniEdits), and both name the folder:
            # correcting one of them alone leaves the other naming it.
            $fromColumn = @(@(Get-UagProp $prep 'Fills') | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'Section') -ieq 'General' -and [string](Get-UagProp $_ 'Key') -ieq 'folder' -and [string](Get-UagProp $_ 'Origin') -like 'the column *' }).Count -gt 0
            $cell = @(@(Get-UagProp (Get-UagProp $Plan 'Row') 'Overrides') | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'Section') -ieq 'General' -and [string](Get-UagProp $_ 'Key') -ieq 'folder' -and [string](Get-UagProp $_ 'Value') }).Count -gt 0
            $fix = if ($null -ne $prep -and [bool](Get-UagProp $prep 'Reused')) { "Create the folder in vCenter first; or correct the path and delete the prepared INI of this run folder ($([string](Get-UagProp $prep 'PreparedPath'))), so the resume prepares the row again" }
                   elseif ($fromColumn) { 'Create the folder in vCenter first, or correct the cell of the workbook column [General] folder of this row' }
                   elseif ($cell) { 'Create the folder in vCenter first, or correct [General] folder in both places naming it: the INI and the cell of the workbook column [General] folder of this row' }
                   else { 'Create the folder in vCenter first, or correct [General] folder of the INI' }
            if ($InPlace -and $OldVmOff) { $fix += '. Until then the old appliance stays off: -Resume deploys its replacement once the folder is right, or power the old VM on again in vCenter by hand' }
            return (& $result "[$label] [General] folder '$folder' is not in vCenter ${VcHost}: datacenter '$($dc.Datacenter)' holds no VM folder '$($r.Missing)' $where which the vCenter account of this run can see$why, so OVF Tool would stop at the deployment$then. $fix" '' '' $r)
        }
        return (& $unsure ([string]$r.Note) $r)
    } catch {
        return (& $unsure "the check stopped early ($(Protect-Text ([string]$_.Exception.Message)))" $null)
    }
}

function Get-UagPlanNameScope {
    # The VM folder a new VM goes to, the scope of its name (0.11.7): a VM
    # name is unique only inside its VM folder. OVF Tool creates the VM in the
    # folder of [General] folder (the stock uagdeploy.ps1 hands it over as
    # --vmFolder, lines 146 and 440 to 441), else at the top of the datacenter
    # its target names, and its --powerOffTarget --overwrite (lines 218 and
    # 220) concern a VM of the name in this folder: read from the stock script
    # and the OVF Tool options, not verified live (docs/NOT-YET-PROVEN.md,
    # 117-1). The INI is Plan.Ini, the INI the child receives (the parse of
    # the prepared text: the NewName cell, the override columns and the fill
    # of a placement included). The folder is resolved with the calls
    # of the folder check (Get-UagTargetDatacenter, Resolve-UagVcVmFolderPath) through -Cache,
    # the cache the folder check of the same lookup reads, so a folder is
    # walked once; an empty folder is the top of the datacenter. Every doubt
    # leaves the scope unknown, and the name is then checked in the whole
    # vCenter, as through 0.11.6: a vCenter answering under /rest (vSphere
    # 6.5 to 6.7, its filter not proven, docs/NOT-YET-PROVEN.md, 113-8), a
    # target naming no datacenter, a resolver state other than found, a found
    # path written with an empty part, two datacenters or two folders of one
    # segment whose names differ in letter case only (how OVF Tool matches a
    # name is not known; read from the cached answers, no new request), a
    # failure. Returns Known, Why (the reason of a doubt, '' when known), Kind
    # ('rest' for the generation, 'absent' for a folder the check reports
    # missing, else ''), VcKey (host:port in lower case), Datacenter,
    # DatacenterId, FolderId, Path ('' at the top), Top and Folder (as the INI
    # writes it). Never throws.
    param([Parameter(Mandatory)]$Plan, [string]$VcHost, [int]$Port, [string]$Token, [hashtable]$Cache = @{})
    $out = [ordered]@{ Known = $false; Why = ''; Kind = ''; VcKey = "${VcHost}:$Port".ToLowerInvariant(); Datacenter = ''; DatacenterId = ''; FolderId = ''; Path = ''; Top = $false; Folder = '' }
    $done = { param([hashtable]$Set) foreach ($k in @($Set.Keys)) { $out[$k] = $Set[$k] }; return [pscustomobject]$out }
    try {
        if ((Get-UagVcFlavor -VcHost $VcHost -Port $Port) -eq 'rest') {
            return (& $done @{ Kind = 'rest'; Why = "vCenter $VcHost answers under /rest (vSphere 6.5 to 6.7), where the folder filter of the VM list is not proven yet" })
        }
        $ti = Get-UagProp $Plan 'TargetInfo'
        if ($null -eq $ti) { return (& $done @{ Why = 'the INI names no vi:// target' }) }
        $ini = Get-UagProp $Plan 'Ini'
        $folder = if ($null -ne $ini) { [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'folder') } else { '' }
        $out['Folder'] = $folder
        $dc = Get-UagTargetDatacenter -Path ([string](Get-UagProp $ti 'Path'))
        if ($dc.Problem) { return (& $done @{ Why = [string]$dc.Problem }) }
        $out['Datacenter'] = [string]$dc.Datacenter
        $r = Resolve-UagVcVmFolderPath -VcHost $VcHost -Port $Port -Token $Token -Datacenter ([string]$dc.Datacenter) -FolderPath $folder -Cache $Cache
        if ([string]$r.DatacenterId) { $out['DatacenterId'] = [string]$r.DatacenterId }
        if ($r.State -eq 'absent') { return (& $done @{ Kind = 'absent'; Why = "the VM folder '$folder' is not in datacenter '$($dc.Datacenter)'" }) }
        if ($r.State -ne 'found') { return (& $done @{ Why = [string]$r.Note }) }
        if ($r.Irregular) { return (& $done @{ Why = "the folder path '$folder' holds an empty part, and how OVF Tool reads it is not known" }) }
        # Letter case: one match without regard to letter case, from the cache.
        $all = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What datacenters
        $twins = @(@($all.Value) | Where-Object { $null -ne $_ -and ([string]$_.Name) -ieq [string]$dc.Datacenter } | ForEach-Object { "'$($_.Name)'" })
        if ($twins.Count -gt 1) { return (& $done @{ Why = "the datacenters $($twins -join ' and ') differ in letter case only, and how OVF Tool matches a name is not known" }) }
        $cur = [string]$r.RootId; $path = ''
        foreach ($seg in @(([string]$folder) -split '/' | Where-Object { $_ -ne '' })) {
            $kids = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What folders -Id $cur
            $near = @(@($kids.Value) | Where-Object { $null -ne $_ -and ([string]$_.Name) -ieq $seg })
            $in = if ($path) { "inside '$path'" } else { 'at the top level' }
            if ($near.Count -gt 1) { return (& $done @{ Why = "the VM folders $(@($near | ForEach-Object { "'$($_.Name)'" }) -join ' and ') sit side by side $in of datacenter '$($dc.Datacenter)' and differ in letter case only, and how OVF Tool matches a name is not known" }) }
            $exact = @($near | Where-Object { ([string]$_.Name) -ceq $seg })
            if ($exact.Count -ne 1) { return (& $done @{ Why = "the VM folder '$seg' $in of datacenter '$($dc.Datacenter)' could not be read again from the answers of vCenter" }) }
            $cur = [string]$exact[0].Id; $path = if ($path) { "$path/$seg" } else { $seg }
        }
        return (& $done @{ Known = $true; FolderId = [string]$r.FolderId; Path = [string]$r.Path; Top = (-not [string]$r.Path) })
    } catch {
        return (& $done @{ Why = "the folder of the new VM could not be read ($(Protect-Text ([string]$_.Exception.Message)))" })
    }
}

function Get-UagLaunchNameScope {
    # The scope of a name for a decision which lets a launch go ahead: the dry run (Invoke-UagVCenterLookup) and the
    # guard before a launch (Test-UagInPlaceLaunchGuard). It is
    # Get-UagPlanNameScope, but while $script:UagNameRuleClosed holds a
    # reason (a run folder with a step untouched failed or skipped,
    # Get-UagNameRuleClosedReason) a known scope is turned into a doubt with
    # this reason, so the name is judged on the whole vCenter, as through
    # 0.11.6, and no later launch of the run rests on the reading of
    # --overwrite again. The identification past a child keeps
    # Get-UagPlanNameScope: there the folder only tells VMs apart. Never
    # throws.
    param([Parameter(Mandatory)]$Plan, [string]$VcHost, [int]$Port, [string]$Token, [hashtable]$Cache = @{})
    $s = Get-UagPlanNameScope -Plan $Plan -VcHost $VcHost -Port $Port -Token $Token -Cache $Cache
    if (-not $script:UagNameRuleClosed -or -not [bool]$s.Known) { return $s }
    $copy = [ordered]@{}
    foreach ($p in $s.PSObject.Properties) { $copy[$p.Name] = $p.Value }
    $copy['Known'] = $false; $copy['Why'] = [string]$script:UagNameRuleClosed; $copy['Kind'] = 'closed'
    return [pscustomobject]$copy
}

function Get-UagNameScopeText {
    # The scope of a name in words (0.11.7): "the folder 'Prod/UAG' of
    # datacenter 'DC 1'", or "the top level of datacenter 'DC 1'". Pure.
    param($Scope)
    $dc = [string](Get-UagProp $Scope 'Datacenter')
    $p = [string](Get-UagProp $Scope 'Path')
    if ($p) { return "the folder '$p' of datacenter '$dc'" }
    return "the top level of datacenter '$dc'"
}

function Split-UagNameHits {
    # The VMs vCenter holds under the name of a new VM, told apart by the
    # folder the new VM goes to (0.11.7). -Hits is
    # the whole-vCenter answer under -Name (Find-UagVCenterVm), asked first
    # as through 0.11.6, so a name nobody holds sends no request of its own.
    # With a known -Scope (Get-UagPlanNameScope) one more request asks
    # vCenter which VMs of the name it lists for the folder
    # (Find-UagVCenterVmInFolder): every VM it lists is in the folder, one
    # the whole answer lacks included, and every other VM of the whole
    # answer is elsewhere. A VM is called elsewhere on this ground alone,
    # never from a walk of the folder tree (a walk counts a refused control
    # as a no and can name a folder below the right one). The split is never
    # looser than vCenter's own rule while the folder id is the folder OVF
    # Tool lands in: under the reading "directly in" it is exact, under
    # "anywhere below" a VM in a folder below counts as in the folder, and a
    # vCenter which ignores the filter lists every VM of the name. With no
    # known scope, or when the folder request fails, every hit is in the
    # folder and Doubt says why: the judgment of 0.11.6. Returns InFolder,
    # Elsewhere (the summaries: name, vm, power_state), Doubt ('' when the
    # folder decided) and Asked (the folder was asked). Never throws.
    param([AllowEmptyCollection()][object[]]$Hits = @(), $Scope, [string]$VcHost, [int]$Port, [string]$Token, [string]$Name)
    $all = @(@($Hits) | Where-Object { $null -ne $_ })
    $res = { param([object[]]$in, [object[]]$else, [string]$doubt, [bool]$asked) return [pscustomobject]@{ InFolder = @($in); Elsewhere = @($else); Doubt = $doubt; Asked = $asked } }
    if ($null -eq $Scope -or -not [bool](Get-UagProp $Scope 'Known')) {
        $why = [string](Get-UagProp $Scope 'Why')
        return (& $res $all @() $(if ($why) { $why } else { 'the folder the new VM goes to is not known' }) $false)
    }
    $listed = @()
    try { $listed = @(Find-UagVCenterVmInFolder -VcHost $VcHost -Port $Port -Token $Token -Name $Name -FolderId ([string](Get-UagProp $Scope 'FolderId')) | Where-Object { $null -ne $_ }) }
    catch { return (& $res $all @() "the VMs of $(Get-UagNameScopeText -Scope $Scope) could not be listed ($(Protect-Text ([string]$_.Exception.Message)))" $true) }
    $ids = @($listed | ForEach-Object { [string]$_.vm })
    $else = @($all | Where-Object { [string]$_.vm -notin $ids })
    return (& $res $listed $else '' $true)
}

function Get-UagPlanDatacenter {
    # The datacenter a plan's target names, with its id (0.11.7), for the
    # texts saying where a VM sits: Get-UagTargetDatacenter on the target,
    # then the datacenter list of vCenter (through -Cache, Get-UagVcFolderAnswer)
    # matched by its name as written. Nothing when the target names none,
    # when no datacenter or several carry the name, or when the list cannot
    # be read. Never throws.
    param($Plan, [string]$VcHost, [int]$Port, [string]$Token, [hashtable]$Cache = @{})
    try {
        $ti = Get-UagProp $Plan 'TargetInfo'
        if ($null -eq $ti) { return $null }
        $dc = Get-UagTargetDatacenter -Path ([string](Get-UagProp $ti 'Path'))
        if ($dc.Problem) { return $null }
        $all = Get-UagVcFolderAnswer -Cache $Cache -VcHost $VcHost -Port $Port -Token $Token -What datacenters
        if (-not $all.Ok) { return $null }
        $hit = @(@($all.Value) | Where-Object { $null -ne $_ -and ([string]$_.Name) -ceq [string]$dc.Datacenter })
        if ($hit.Count -ne 1) { return $null }
        return [pscustomobject]@{ Name = [string]$dc.Datacenter; Id = [string]$hit[0].Id }
    } catch { return $null }
}

function Get-UagVmPlaceText {
    # Where one VM sits, in words, for a text only (0.11.7): "the folder
    # 'Prod/UAG' of datacenter 'DC 1'", "the top level of datacenter 'DC 1'",
    # or '' when its folder is not read (Get-UagVmFolder inside the
    # datacenter given: no datacenter, a VM in another datacenter, a walk
    # which cannot tell). Never a decision: a walk counts a refused control
    # as a no and can name a folder below the right one. Never throws.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmName, [string]$VmId, $Datacenter)
    if ($null -eq $Datacenter -or -not [string](Get-UagProp $Datacenter 'Id') -or -not $VmId -or -not $VmName) { return '' }
    try {
        $f = Get-UagVmFolder -VcHost $VcHost -Port $Port -Token $Token -VmName $VmName -VmId $VmId -DatacenterId ([string]$Datacenter.Id)
        if (-not $f.Known) { return '' }
        if ([string]$f.Path) { return "the folder '$($f.Path)' of datacenter '$($Datacenter.Name)'" }
        return "the top level of datacenter '$($Datacenter.Name)'"
    } catch { return '' }
}

function Get-UagSameNameVmsText {
    # The words after the first sentence of a refusal of several VMs under
    # the name of the old VM (0.11.7; a name is unique only inside its VM
    # folder, so the text says where the VMs sit and never tells the
    # administrator to rename the VM of the appliance). Each VM with its id,
    # its power state and its place (Get-UagVmPlaceText, '' for none: 'its
    # folder not read'), then what follows: a VM powered off may be the
    # rollback of an earlier cycle, to delete or rename once it is
    # no longer needed. The VmName column takes no
    # folder, so the name of the VmName column has to be carried by one
    # VM. -Datacenter from Get-UagPlanDatacenter; none reads no folder.
    param([AllowEmptyCollection()][object[]]$Vms = @(), [string]$VcHost, [int]$Port, [string]$Token, $Datacenter)
    $parts = @(foreach ($v in @($Vms | Where-Object { $null -ne $_ })) {
        $place = Get-UagVmPlaceText -VcHost $VcHost -Port $Port -Token $Token -VmName ([string]$v.name) -VmId ([string]$v.vm) -Datacenter $Datacenter
        "$([string]$v.vm) ($([string]$v.power_state)) $(if ($place) { "in $place" } else { 'with its folder not read' })"
    })
    return "Where they sit: $($parts -join '; '). $(Get-UagSameNameNextText -Vms @($Vms))"
}

function Get-UagSameNameNextText {
    # What follows several VMs under the name of the old VM (0.11.7): a VM
    # powered off may be the rollback of an earlier cycle, to delete or
    # rename once it is no longer needed; with none powered off the name of
    # the VmName column has to belong to one VM. Pure.
    param([AllowEmptyCollection()][object[]]$Vms = @())
    if (@($Vms | Where-Object { $null -ne $_ -and [string]$_.power_state -eq 'POWERED_OFF' }).Count -gt 0) {
        return 'The one powered off may be the rollback of an earlier cycle of this row: delete or rename it in vCenter once it is no longer needed, and the next run finds the VM of the appliance under its name'
    }
    return 'The script finds the old VM by the name in the VmName column, so this name has to belong to one VM of vCenter alone'
}

function Get-UagReplacesLine {
    # The line REPLACES of a Deploy confirmation (0.11.7): the VMs ovftool
    # --overwrite replaces, by their ids, as the pre-flight put them on the
    # plans (OverwriteVmIds: -AllowOverwrite, or the VM an earlier attempt of
    # the row left), each with the name of its new VM; '' when none, since a
    # VM of the name in another folder is never replaced. With
    # -NoVCenterCheck nothing was looked up, so -AllowOverwrite keeps the
    # line of 0.11.6. Pure.
    param([AllowEmptyCollection()][object[]]$Plans = @(), [bool]$AllowOverwrite, [bool]$NoVCenterCheck)
    if ($NoVCenterCheck) { return $(if ($AllowOverwrite) { 'REPLACES same-named ones' } else { '' }) }
    $ids = @(foreach ($p in @($Plans | Where-Object { $null -ne $_ })) { foreach ($id in @(@(Get-UagProp $p 'OverwriteVmIds') | Where-Object { $_ })) { "$id ($([string]$p.VmName))" } })
    if ($ids.Count -eq 0) { return '' }
    return "REPLACES $(if ($ids.Count -eq 1) { 'a VM' } else { "$($ids.Count) VMs" }) of the same name in the VM folder of a new VM: $($ids -join ', ')"
}

function Invoke-UagVCenterLookup {
    # One vSphere Automation API session per target, the VM name looked up; an
    # existing VM is an error unless -AllowOverwrite (uagdeploy runs ovftool
    # with --powerOffTarget --overwrite). The credential comes once
    # (-VCenterCredential or a prompt) and is returned for the launch
    # copy and for check 1 after the deploy. With -InPlace the VM of the
    # appliance being replaced (the VmName column, else Name) must exist and
    # be powered on (or already shut down by this run: -OldVmDone); its id
    # goes onto the plan. A replacement under the SAME VM name needs
    # -AllowOverwrite (ovftool's --overwrite deletes the old one after the
    # export and the shutdown, and the export is the rollback) or -RenameOld.
    # -Redeploy (0.9.0, a cycle resume): Name -> the old VM's id for every
    # row whose earlier attempt failed at its deploy; a VM under the
    # replacement's name with another id is then the half-created VM of the
    # earlier attempt, a warning instead of the error (ovftool --overwrite
    # replaces it, as the restore detail promised).
    #
    # 0.10.0. The old VM is found by its id
    # once a run recorded it (Find-UagOldVm): -OldVm maps a row's Name to its
    # record (id, name, renamedTo), and -RunDir lets the lookup read the
    # records, and the VM a restore saw under the replacement's name
    # (leftoverVm), from the state files of a resumed run. Several VMs under
    # the old VM's name stop the row, their ids listed; so do several under
    # the replacement's name. With -RenameOld (in place) the INI's name may
    # equal the old VM's name: the old VM is renamed to <name><suffix> after
    # its export, so no -AllowOverwrite is asked for; the suffixed name must
    # be free, or be this row's own old VM by its id (a resume after the
    # rename), must fit vCenter's 80 characters and must not be the name of
    # a replacement of this run. With a leftoverVm record the earlier-attempt
    # warning is given only for the VM of this id: any other VM under the
    # replacement's name is the error again. The plan gains OldVmName (the
    # name the old VM carries now), OldVmId, OldVmOriginalName, OldVmRenameTo
    # and OverwriteVmIds: the ids of the VMs under the INI's name this
    # lookup named as replaced by ovftool --overwrite (-AllowOverwrite, or
    # the VM of the earlier attempt), the only VMs the guard before an
    # in-place launch lets pass. -PrepareContext is the context of the
    # preparation: a vCenter login it saw refused is not sent again. Returns
    # Errors, Warnings, Rows, Lines and Credential.
    #
    # The layout of the run output: the facts every looked-up row has are
    # returned as Rows, one object per plan, for the table of the pre-flight
    # (Write-UagVCenterLookupReport): Row (the name of the workbook row),
    # Label (its INI), NewVm (the name of the replacement), NameFree ('yes':
    # no VM in this vCenter holds the name; else what holds it), OldVm and
    # OldVmState (in place: the VM of the appliance being replaced, with its
    # id, and its power state) and VCenter. Lines keeps what only some rows
    # have to say: the rename of -RenameOld and the state of a resumed row.
    #
    # 0.11.6: per plan, the VM folder its INI names ([General]
    # folder, of the prepared INI when there is one) is resolved in the
    # datacenter of its target with the session of the lookup
    # (Get-UagPlanFolderCheck): a folder vCenter does not hold is an error,
    # a check which cannot tell a warning, a folder found one line of Lines
    # with the rows naming it. A folder the placement discovery read from
    # vCenter in this process is not asked about again. One cache serves
    # every plan, so a folder named by several rows is asked about once.
    #
    # 0.11.6: -SideBySide (-Mode
    # Cycle without -InPlace) backs the rule of the workbook with vCenter.
    # The old VM of every row is looked up first, under the name the
    # workbook gives it (Get-UagOldVmName), in the vCenter of its row; then
    # the VMs under each replacement's name are judged by
    # Get-UagSideBySideHitProblem: an old VM of a row is refused whatever the
    # switches, and so is any VM which is not POWERED_OFF (-AllowOverwrite
    # replaces a VM powered off only), since a running one may be an old
    # appliance the workbook names otherwise than vCenter does. Nothing of
    # this changes Deploy or a cycle in place.
    #
    # 0.11.7: the name of
    # a new VM is judged in the VM folder it goes to. The whole-vCenter
    # answer comes first, as through 0.11.6, so a name nobody holds sends no
    # request of its own; it is kept unfiltered, the old VM included, for the
    # record nameSeen. With hits, or the same name in place without
    # -RenameOld, the scope of the plan (Get-UagPlanNameScope, through the
    # cache of the folder check) and the split (Split-UagNameHits) come
    # before the judgment: the VMs vCenter lists for the folder are judged
    # exactly as the hits of 0.11.6 (the error, -AllowOverwrite and the ids
    # on OverwriteVmIds, the earlier attempt of a resume), and a VM elsewhere
    # is a note, never an error, never on OverwriteVmIds. Side by side an
    # old VM of a row counts wherever it sits (this rule stays a name rule). In
    # place, a replacement under the old VM's own name whose old VM sits
    # outside the folder needs no switch: the old VM stays
    # powered off as the rollback under its own name. Every doubt is the
    # whole vCenter, one line per reason under the table. The plan gains
    # NameScope, NameSeen (ids: the whole answer; replaceable: the ids on
    # OverwriteVmIds; kept: the ids called elsewhere, the old VM of
    # such a row included), ElsewhereVms, NameRelaxed (the row passes on the per-folder
    # ground where 0.11.6 refused it: guarded right before its launch),
    # OldVmInTarget ('no' for such a row, 'yes' when the folder lists the old VM, ''
    # when not judged) and OldVmWhere (the place of the old VM in words).
    param([AllowEmptyCollection()][object[]]$Plans, [pscredential]$Credential, [switch]$AllowOverwrite, [switch]$InPlace, [string[]]$OldVmDone = @(), [hashtable]$Redeploy = @{},
          [switch]$RenameOld, [string]$OldVmSuffix = '-old', [hashtable]$OldVm = @{}, [string]$RunDir, [hashtable]$PrepareContext, [switch]$SideBySide)
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    $lines  = [System.Collections.Generic.List[string]]::new()
    $facts  = [System.Collections.Generic.List[object]]::new()
    $cred = $Credential
    # A VM under the name of a replacement is "the VM left
    # by the earlier attempt" only for a row whose run folder shows a launch, in place only by
    # the id a restore recorded (Select-UagRedeployRows); with no run folder no row qualifies.
    $Redeploy = Select-UagRedeployRows -Redeploy $Redeploy -RunDir $RunDir -InPlace:$InPlace
    # Rows sharing one INI (a template, or the export of
    # one sibling) share its label, so their messages could not be told apart and a warning was
    # filed under the last of them. For the time of the lookup such a plan is labelled
    # '<ini> (row <Name>)', as Get-UagDeployConflicts names it; the finally below puts the labels back.
    $sharedLabels = @{}
    foreach ($g0 in @($Plans | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'Label') -and [string](Get-UagProp $_ 'Name') } | Group-Object -Property { [string]$_.Label } | Where-Object { $_.Count -gt 1 })) {
        foreach ($p0 in @($g0.Group)) { $sharedLabels[[string]$p0.Name] = [string]$p0.Label; $p0.Label = "$([string]$p0.Label) (row $([string]$p0.Name))" }
    }
    $targets = @($Plans | Where-Object { $_.TargetInfo } | ForEach-Object { "$($_.TargetInfo.HostName):$($_.TargetInfo.Port)" } | Sort-Object -Unique)
    $sessions = @{}
    $ids = { param([object[]]$vms) return (@($vms | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ') }
    # 0.11.6: the answers of the folder checks, and the line of each folder found with the rows naming it.
    $folderCache = @{}
    $folderFound = [ordered]@{}
    # 0.11.7: the reasons a name was judged on the whole vCenter, with the rows; the /rest note once per vCenter.
    $nameDoubts = [ordered]@{}
    $restNoted = @{}
    if ($InPlace -and $RenameOld -and $AllowOverwrite) { $errors.Add('-RenameOld and -AllowOverwrite exclude each other: -RenameOld keeps the old VM under a suffixed name, -AllowOverwrite lets ovftool delete it') }
    # 0.10.1: the vCenter servers the one credential goes
    # to are named before the first login of the lookup.
    if ($targets.Count -gt 0) { Write-UagVCenterHostList -Targets $targets -UserName $(if ($cred) { [string]$cred.UserName } else { '' }) }
    try {
        foreach ($t in $targets) {
            $vcHost, $vcPort = $t -split ':'
            # The credential of this vCenter: the one the table of -VCenterCredentialByHost holds for the host, else the default one.
            $use = Resolve-UagVcCredential -VcHost $vcHost -Port ([int]$vcPort) -Default $cred
            if (-not $use) {
                $tiUser = ($Plans | Where-Object { $_.TargetInfo -and $_.TargetInfo.HostName -eq $vcHost } | Select-Object -First 1).TargetInfo.User
                if (-not (Test-UiInteractive)) { throw "The vCenter lookup needs a credential for ${vcHost}: pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers), or -NoVCenterCheck to skip it." }
                $cred = Read-UiCredential -Message "vCenter $vcHost (VM-name lookup, the launch copy and check 1)" -UserName ([uri]::UnescapeDataString([string]$tiUser))
                if (-not $cred) { throw 'No vCenter credential entered.' }
                Register-Secret $cred.GetNetworkCredential().Password
                $use = Resolve-UagVcCredential -VcHost $vcHost -Port ([int]$vcPort) -Default $cred
            }
            # 0.10.2: the launch copy keeps the user the INI's target names and takes only the password
            # from the credential (Write-UagLaunchIni). Two different users would send OVF Tool to
            # vCenter as the target's user with the other account's password: a failed login there.
            # A warning, since two spellings of one account also differ as written.
            if ($use) {
                foreach ($pl in @($Plans | Where-Object { $_.TargetInfo -and [string]$_.TargetInfo.HostName -eq $vcHost -and [int]$_.TargetInfo.Port -eq [int]$vcPort })) {
                    $tu = ''
                    try { $tu = [uri]::UnescapeDataString([string]$pl.TargetInfo.User) } catch { $tu = [string]$pl.TargetInfo.User }
                    if ($tu -and -not [string]::Equals($tu, [string]$use.UserName, [StringComparison]::OrdinalIgnoreCase)) {
                        $warns.Add("[$($pl.Label)] the INI's target names the user '$tu' for vCenter $vcHost, and the credential of this run for it is of '$($use.UserName)': the launch copy keeps the user of the target and takes only the password, so OVF Tool would log in as '$tu' with the password of '$($use.UserName)'. Make the two agree (the user in target=, or the credential), unless both names are one account")
                    }
                }
            }
            # A login the preparation saw refused is not sent a second time (each failed login counts against the account).
            $prepKey = "${vcHost}:$vcPort".ToLowerInvariant()
            if ($PrepareContext -and $PrepareContext.ContainsKey('Sessions') -and $PrepareContext.Sessions -and $PrepareContext.Sessions.ContainsKey($prepKey) -and $PrepareContext.Sessions[$prepKey].Failed) {
                throw "vCenter API login at ${vcHost}:$vcPort failed: $($PrepareContext.Sessions[$prepKey].Error) (seen by the placement discovery; not tried a second time). An ESXi host has no vCenter API; pass -NoVCenterCheck when the target is a host."
            }
            try { $sessions[$t] = Get-UagVCenterSession -VcHost $vcHost -Port ([int]$vcPort) -Credential $use }
            catch { throw "vCenter API login at ${vcHost}:$vcPort failed: $($_.Exception.Message). An ESXi host has no vCenter API; pass -NoVCenterCheck when the target is a host." }
            Write-UagVcFlavorNote -VcHost $vcHost -Port ([int]$vcPort)
        }
        # 0.11.6: side by side the old appliance of every row keeps
        # serving. Its VM is looked up under the name the workbook gives it, in the vCenter of its
        # row, before any replacement is judged, so a replacement is judged against every row.
        $sbs = ($SideBySide -and -not $InPlace)
        $sbsKept = @{}; $sbsOwn = @{}
        if ($sbs) {
            foreach ($p in $Plans) {
                if (-not $p.TargetInfo) { continue }
                $row0 = Get-UagProp $p 'Row'
                $n0 = if ($null -ne $row0) { ([string](Get-UagOldVmName -Row $row0)).Trim() } else { '' }
                if (-not $n0) { continue }
                $k0 = "$($p.TargetInfo.HostName):$($p.TargetInfo.Port)"
                $given0 = [bool](([string](Get-UagProp $row0 'VmName')).Trim())
                $vms0 = @(Find-UagVCenterVm -VcHost ([string]$p.TargetInfo.HostName) -Port ([int]$p.TargetInfo.Port) -Token $sessions[$k0] -Name $n0)
                $sbsOwn[[string]$p.Name] = [pscustomobject]@{ Name = $n0; Given = $given0; Vms = @($vms0) }
                foreach ($v in $vms0) { $sbsKept["$($k0.ToLowerInvariant())|$([string]$v.vm)"] = [pscustomobject]@{ Row = [string]$p.Name; Name = [string]$v.name; Given = $given0 } }
            }
        }
        foreach ($p in $Plans) {
            if (-not $p.TargetInfo) { continue }
            $key = "$($p.TargetInfo.HostName):$($p.TargetInfo.Port)"
            $h = [string]$p.TargetInfo.HostName; $pt = [int]$p.TargetInfo.Port; $tok = $sessions[$key]
            $allow = [System.Collections.Generic.List[string]]::new()
            $p | Add-Member -NotePropertyName OverwriteVmIds -NotePropertyValue @() -Force
            # 0.11.7: the VM this lookup took for the VM of the earlier attempt ('' for none), which the guard of a
            # cycle spares with -AllowOverwrite as it spares the VM a restore recorded (Test-UagInPlaceLaunchGuard).
            $p | Add-Member -NotePropertyName EarlierVmId -NotePropertyValue '' -Force
            $rowName = [string](Get-UagProp $p 'Name'); if (-not $rowName) { $rowName = [string]$p.Label }
            # The VM name the run being resumed launched for the row ('' when
            # none): a refusal advising another name then says a resume cannot take one (Get-UagLaunchedNameClause).
            $launchedAs = ''
            if ($RunDir) { try { $launchedAs = [string](Get-UagProp (Get-UagLaunchedVmName -State (Get-UagState -RunDir $RunDir -Name ([string]$p.Name)) -RunDir $RunDir -Name ([string]$p.Name)) 'Name') } catch { $launchedAs = '' } }
            $fact = [pscustomobject]@{ Row = $rowName; Label = [string]$p.Label; NewVm = [string]$p.VmName; NameFree = 'yes'; OldVm = ''; OldVmState = ''; VCenter = $h }
            $facts.Add($fact)
            # The records of a resumed run: the old VM (by id from here on) and the VM a restore saw under the replacement's name.
            $rec = $null; $leftKnown = $false; $leftId = ''; $leftDoubt = ''; $exportDone = $false
            # 0.11.7: the ids the record nameSeen of the row listed under the name before the launch of its earlier
            # attempt and did not call replaceable. Such a VM was in vCenter before the child, so it is not what the
            # child left, and the earlier-attempt rule below never lets it pass.
            $seenBefore = @()
            # 0.11.7: every VM the run kept for the row, in the record nameSeen and in the records before it (EverKept).
            # None of them is ever replaced on this run folder, with or without a switch.
            $everKept = @()
            if ($OldVm.ContainsKey([string]$p.Name) -and $null -ne $OldVm[[string]$p.Name]) { $rec = Get-UagOldVmRecord -State ([pscustomobject]@{ oldVm = $OldVm[[string]$p.Name] }) }
            if ($RunDir) {
                $st = Get-UagState -RunDir $RunDir -Name ([string]$p.Name)
                if ($null -eq $rec) { $rec = Get-UagOldVmRecord -State $st }
                $exportDone = [bool]($st -and $st.PSObject.Properties['steps'] -and $st.steps.PSObject.Properties['export'] -and [string]$st.steps.export.result -eq 'ok')
                $lv = if ($st) { Get-UagProp $st 'leftoverVm' } else { $null }
                if ($null -ne $lv) { $leftKnown = $true; $leftId = [string](Get-UagProp $lv 'id'); $leftDoubt = (@(@(Get-UagProp $lv 'doubt') | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join ', ') }
                $seenRec0 = Get-UagNameSeenRecord -State $st -Plan $p
                if ($null -ne $seenRec0) { $seenBefore = @(@($seenRec0.Ids) | Where-Object { $_ -and $_ -notin @($seenRec0.Replaceable) }); $everKept = @(@($seenRec0.EverKept) | Where-Object { $_ }) }
            }
            $oldName = ''; $origName = ''; $ov = $null; $skipOld = $false; $oldOffNow = ''
            if ($InPlace) {
                $oldName = Get-UagOldVmName -Row $p.Row
                $origName = if ($rec -and $rec.Name) { [string]$rec.Name } else { $oldName }
                $o = if ($rec) { Find-UagOldVm -VcHost $h -Port $pt -Token $tok -VmId $rec.Id -Names @($rec.RenamedTo, $rec.Name) }
                     else { Find-UagOldVm -VcHost $h -Port $pt -Token $tok -Names @($oldName) }
                if (@($o.Candidates).Count -gt 1) {
                    # 0.11.7: where each VM sits, never the advice to rename the VM of the appliance (the refusal stays).
                    $twinsDc = Get-UagPlanDatacenter -Plan $p -VcHost $h -Port $pt -Token $tok -Cache $folderCache
                    $errors.Add("[$($p.Label)] -InPlace: $(@($o.Candidates).Count) VMs are named '$oldName' in vCenter $h ($(& $ids $o.Candidates)); the script does not choose between them. $(Get-UagSameNameVmsText -Vms @($o.Candidates) -VcHost $h -Port $pt -Token $tok -Datacenter $twinsDc)")
                    $skipOld = $true
                    $fact.OldVm = "$oldName ($(@($o.Candidates).Count) VMs)"; $fact.OldVmState = 'not chosen'
                } elseif ($null -eq $o.Vm) {
                    $fact.OldVm = $(if ($rec -and $rec.RenamedTo) { [string]$rec.RenamedTo } else { $origName }); $fact.OldVmState = 'not found'
                    if ($rec -and $AllowOverwrite -and $p.VmName -eq $origName) {
                        $warns.Add("[$($p.Label)] -InPlace under the same VM name '$origName': the old VM ($($rec.Id)) recorded by this run no longer exists (ovftool --overwrite deleted it in the earlier attempt); nothing is left to shut down and the deploy runs again (-AllowOverwrite given)")
                    } elseif ($rec) {
                        $errors.Add("[$($p.Label)] -InPlace: the VM of the appliance being replaced ($($rec.Id), last known as '$(if ($rec.RenamedTo) { $rec.RenamedTo } else { $origName })') no longer exists in vCenter $h; the row cannot go on in place (the rollback is the export under export/$($p.Name)/; deploy on its addresses with -Mode Deploy)")
                    } else {
                        $errors.Add("[$($p.Label)] -InPlace: no VM named '$oldName' in vCenter $h for the appliance being replaced ($($p.Row.Fqdn)); put its vCenter name in the VmName column")
                    }
                    $skipOld = $true
                } else {
                    $ov = $o.Vm
                    # Without a record the original name is the name vCenter holds, not the
                    # workbook's spelling of it (the lookup matches without regard to letter
                    # case): the suffixed name and the rename back are built from it.
                    if (-not ($rec -and $rec.Name) -and [string]$ov.name) { $origName = [string]$ov.name }
                }
            }
            $sameName = ($InPlace -and $origName -and $p.VmName -eq $origName)
            # 0.11.7: the whole answer under the replacement's name, the old VM included (the record
            # nameSeen); the hits judged are this answer minus the old VM, as through 0.11.6.
            $allHits = @(Find-UagVCenterVm -VcHost $h -Port $pt -Token $tok -Name $p.VmName)
            $ovId = if ($null -ne $ov) { [string]$ov.vm } else { '' }
            $hits = @($allHits | Where-Object { -not $ovId -or [string]$_.vm -ne $ovId })
            # 0.11.7: the folder the new VM goes to decides, when it is known.
            # No scope for a free name (no request of its own) nor for a row whose old VM the lookup
            # could not take (refused anyway): both are judged as through 0.11.6.
            $scope = $null; $split = $null; $blk = @($hits); $elsewhere = @(); $oldIn = $true
            if (-not $skipOld -and ($hits.Count -gt 0 -or ($sameName -and -not $RenameOld))) {
                $scope = Get-UagLaunchNameScope -Plan $p -VcHost $h -Port $pt -Token $tok -Cache $folderCache
                $split = Split-UagNameHits -Hits $allHits -Scope $scope -VcHost $h -Port $pt -Token $tok -Name ([string]$p.VmName)
                $blk = @($split.InFolder | Where-Object { -not $ovId -or [string]$_.vm -ne $ovId })
                $elsewhere = @($split.Elsewhere | Where-Object { -not $ovId -or [string]$_.vm -ne $ovId })
                # The old VM is in the folder when the folder answer lists it; with a doubt, or an old
                # VM which no longer carries the name, the rule of 0.11.6 holds.
                $oldHolds = ($ovId -and @($allHits | Where-Object { [string]$_.vm -eq $ovId }).Count -gt 0)
                $oldIn = (-not $oldHolds) -or [bool]$split.Doubt -or (@($split.InFolder | Where-Object { [string]$_.vm -eq $ovId }).Count -gt 0)
                if ($split.Doubt -and [string](Get-UagProp $scope 'Kind') -eq 'rest') {
                    if (-not $restNoted.ContainsKey($key)) { $restNoted[$key] = $true; $lines.Add("Name free: vCenter $h answers under /rest (vSphere 6.5 to 6.7), where the folder filter of the VM list is not proven yet, so the name of each new VM is checked in the whole vCenter") }
                } elseif ($split.Doubt -and [string](Get-UagProp $scope 'Kind') -eq 'closed') {
                    # 0.11.7: one line for the run, not one per row.
                    if (-not $restNoted.ContainsKey('|closed')) { $restNoted['|closed'] = $true; $lines.Add("Name free: $([string]$scope.Why); the name of each new VM is checked in the whole vCenter, as through 0.11.6") }
                } elseif ($split.Doubt -and [string](Get-UagProp $scope 'Kind') -ne 'absent') {
                    # The missing folder is the error of the folder check alone: no second line for it.
                    $dw = [string]$split.Doubt
                    if (-not $nameDoubts.Contains($dw)) { $nameDoubts[$dw] = [System.Collections.Generic.List[string]]::new() }
                    $nameDoubts[$dw].Add($rowName)
                }
            }
            # A name rule: side by side an old VM of a row
            # counts wherever it sits, so it is judged with the VMs of the folder.
            if ($sbs -and $elsewhere.Count -gt 0) {
                $keptElse = @($elsewhere | Where-Object { $sbsKept.ContainsKey("$($key.ToLowerInvariant())|$([string]$_.vm)") })
                if ($keptElse.Count -gt 0) { $blk = @(@($blk) + @($keptElse)); $elsewhere = @($elsewhere | Where-Object { [string]$_.vm -notin @($keptElse | ForEach-Object { [string]$_.vm }) }) }
            }
            $s29 = ($sameName -and -not $RenameOld -and -not $skipOld -and -not $oldIn)
            $perFolder = ($null -ne $split -and -not $split.Doubt)
            if ($blk.Count -gt 0) {
                $fact.NameFree = "no: $(& $ids $blk)"
                $msg = if ($blk.Count -eq 1) { "[$($p.Label)] a VM named '$($p.VmName)' exists in vCenter $h (power state $($blk[0].power_state)); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace it" }
                       else { "[$($p.Label)] $($blk.Count) VMs named '$($p.VmName)' exist in vCenter $h ($(& $ids $blk)); uagdeploy runs ovftool with --powerOffTarget --overwrite and would replace one of them" }
                # A VM elsewhere is never taken for the VM an earlier attempt left: OVF Tool made it in the folder.
                # 0.11.7: a restore which could not tell the replacement apart records the
                # VMs it saw (leftoverVm.doubt) and no id, so none of them passes as the VM of the earlier attempt.
                # Never a VM the record nameSeen listed under the name before the launch and did not call replaceable,
                # one the run kept outside the folder above all.
                $beforeLaunch = ($blk.Count -eq 1 -and $Redeploy.ContainsKey([string]$p.Name) -and [string]$blk[0].vm -in $seenBefore)
                $keptHit = @($blk | Where-Object { [string]$_.vm -in $everKept })
                $earlier = ($keptHit.Count -eq 0 -and -not $beforeLaunch -and $blk.Count -eq 1 -and $Redeploy.ContainsKey([string]$p.Name) -and [string]$blk[0].vm -ne [string]$Redeploy[[string]$p.Name] -and (-not $leftKnown -or ($leftId -and [string]$blk[0].vm -eq $leftId)))
                # 0.11.6: side by side, an old VM of a row, or any VM not powered off.
                $sbsText = if ($sbs) { Get-UagSideBySideHitProblem -Message $msg -VcHost $h -VcKey $key -Hits $blk -Kept $sbsKept -OwnOld $sbsOwn[[string]$p.Name] -RowName ([string]$p.Name) -Earlier:$earlier -Launched $launchedAs } else { '' }
                # In place too, no switch replaces a VM which is not powered off, but for the VM a restore of this row recorded.
                if (-not $sbsText -and $InPlace) { $sbsText = Get-UagInPlaceHitProblem -Message $msg -Hits $blk -Earlier:$earlier -Launched $launchedAs -RenameOld:$RenameOld }
                if ($earlier -and -not $sbsText) { $p.EarlierVmId = [string]$blk[0].vm }
                if ($sbsText) { $errors.Add($sbsText) }
                # 0.11.7: a VM the run kept for this row is never replaced, -AllowOverwrite or not (a child may have
                # changed it: the check after a child closed the per-folder rule, and the name is judged on the whole
                # vCenter now). The way on names no switch.
                elseif ($keptHit.Count -gt 0) { $errors.Add("$msg. $(Get-UagKeptVmRefusal -Ids @($keptHit | ForEach-Object { [string]$_.vm }) -Launched $launchedAs).") }
                elseif ($AllowOverwrite) { $warns.Add("$msg (-AllowOverwrite given)"); foreach ($x in $blk) { $allow.Add([string]$x.vm) } }
                elseif ($earlier) { $warns.Add("$msg; it is the VM left by the earlier attempt of this run (the deploy step of $($p.Name) failed), so ovftool --overwrite replaces the VM of the earlier attempt"); $allow.Add([string]$blk[0].vm) }
                # -RenameOld and -AllowOverwrite exclude each other, so a run with -RenameOld is not advised the switch
                # (Get-UagGuardRenameOldText -Lookup).
                elseif ($beforeLaunch) {
                    $errors.Add("$msg. It is not the VM the earlier attempt of this run left behind: vCenter listed it under this name before the launch (the record nameSeen of this row), and nothing told OVF Tool to replace it: $(if ($RenameOld) { Get-UagGuardRenameOldText -Lookup -Launched $launchedAs } else { 'rename or remove it in vCenter, or pass -AllowOverwrite' }).")
                }
                elseif ($blk.Count -eq 1 -and $Redeploy.ContainsKey([string]$p.Name) -and $leftKnown) {
                    $leftSeen = if ($leftId) { $leftId } elseif ($leftDoubt) { "the restore saw $leftDoubt under the name and could not tell which was the replacement" } else { 'none was seen after the failed deploy' }
                    $errors.Add("$msg. It is not the VM the earlier attempt of this run left behind ($leftSeen): $(if ($RenameOld) { Get-UagGuardRenameOldText -Lookup -Launched $launchedAs } else { 'rename or remove it in vCenter, or pass -AllowOverwrite' }).")
                }
                elseif ($RenameOld) { $errors.Add("$msg. $(Get-UagGuardRenameOldText -Lookup -Start -Launched $launchedAs).") }
                else { $errors.Add("$msg. Use a new name, or pass -AllowOverwrite.") }
                # The folder judged, in words.
                # 0.11.7: from the VMs the folder answer lists alone (never an old VM of
                # a row judged from elsewhere), and the advice to move a VM only where no -AllowOverwrite or
                # earlier attempt lets ovftool --overwrite replace it.
                if ($perFolder) {
                    $inF = @($split.InFolder | Where-Object { -not $ovId -or [string]$_.vm -ne $ovId })
                    $g1Else = @($blk | Where-Object { [string]$_.vm -notin @($inF | ForEach-Object { [string]$_.vm }) })
                    if ($inF.Count -gt 0) {
                        $tail = if ($sbsText -or -not ($AllowOverwrite -or $earlier)) { '. When the VM sits in a folder below, moving it beside this folder frees the name' } else { '' }
                        $tail += if ($g1Else.Count -gt 0) { "; side by side the old VM of a row counts wherever it sits ($(& $ids $g1Else))" } elseif ($tail) { '; VMs of the name in other folders do not count' } else { '' }
                        $lines.Add("[$($p.Label)] '$($p.VmName)' is taken in $(Get-UagNameScopeText -Scope $scope), the folder the new VM goes to, or in a folder below it: vCenter lists $(& $ids $inF) for this folder$tail")
                    }
                }
            } elseif ($sameName -and -not $s29) { $fact.NameFree = $(if ($RenameOld) { 'after the rename of the old VM' } else { 'no: the old VM holds it' }) }
            $nElse = $elsewhere.Count + $(if ($s29) { 1 } else { 0 })
            # 0.11.7: 'yes (N elsewhere)' only when the name is free in the folder, never
            # over the cell of the old VM holding it (in the folder, or renamed by -RenameOld first).
            if ($blk.Count -eq 0 -and $nElse -gt 0 -and (-not $sameName -or $s29)) { $fact.NameFree = "yes ($nElse elsewhere)" }
            # 0.11.7: the VMs of the name elsewhere, one line per row; one request per row tells another
            # folder of the target's datacenter from another datacenter (it decides nothing).
            if ($elsewhere.Count -gt 0) {
                $inDc = $null
                if ([string](Get-UagProp $scope 'DatacenterId')) {
                    try { $inDc = @(Invoke-UagVcGet -VcHost $h -Port $pt -Token $tok -Path '/vcenter/vm' -Query ([ordered]@{ names = [string]$p.VmName; datacenters = [string]$scope.DatacenterId }) | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-UagProp $_ 'vm') }) } catch { $inDc = $null }
                }
                $notes = @(foreach ($x in $elsewhere) {
                    $where = if ($null -eq $inDc) { 'in another folder (where it sits was not read)' } elseif ([string]$x.vm -in $inDc) { "in another folder of datacenter '$($scope.Datacenter)'" } else { 'in another datacenter' }
                    "$([string]$x.vm) ($([string]$x.power_state)) $where"
                })
                # 0.11.7: with the old VM holding the name in the folder (same name, same folder)
                # the name is not called free there; the VMs elsewhere are named all the same. Nor when the folder answer lists a VM for the row (the line
                # 'is taken in' above), so no row gets one line calling the name taken and one calling it free.
                $takenInFolder = ($perFolder -and @($split.InFolder | Where-Object { -not $ovId -or [string]$_.vm -ne $ovId }).Count -gt 0)
                if (($sameName -and -not $s29) -or $takenInFolder) { $lines.Add("[$($p.Label)] vCenter holds the name '$($p.VmName)' outside $(Get-UagNameScopeText -Scope $scope), the folder the new VM goes to, as well, and none of these VMs is replaced: $($notes -join '; ')") }
                else { $lines.Add("[$($p.Label)] '$($p.VmName)' is free in $(Get-UagNameScopeText -Scope $scope), the folder the new VM goes to. vCenter holds the name elsewhere, and none of these VMs is replaced: $($notes -join '; ')") }
                $p | Add-Member -NotePropertyName ElsewhereVms -NotePropertyValue @($elsewhere | ForEach-Object { [pscustomobject]@{ vm = [string]$_.vm; name = [string]$_.name; power_state = [string]$_.power_state } }) -Force
            }
            if ($InPlace -and -not $skipOld) {
                $cur = [string]$ov.name
                $ps = [string]$ov.power_state
                $fact.OldVm = "$cur ($($ov.vm))"; $fact.OldVmState = $ps
                $renameTo = if ($RenameOld) { "$origName$OldVmSuffix" } else { '' }
                $p | Add-Member -NotePropertyName OldVmName -NotePropertyValue $cur -Force
                $p | Add-Member -NotePropertyName OldVmId -NotePropertyValue ([string]$ov.vm) -Force
                $p | Add-Member -NotePropertyName OldVmOriginalName -NotePropertyValue $origName -Force
                $p | Add-Member -NotePropertyName OldVmRenameTo -NotePropertyValue $renameTo -Force
                if ($RenameOld) {
                    # -RenameOld: the suffixed name must be free, or be this row's own old VM (a resume after the rename).
                    $taken = @(Find-UagVCenterVm -VcHost $h -Port $pt -Token $tok -Name $renameTo | Where-Object { [string]$_.vm -ne [string]$ov.vm })
                    if ($renameTo -ceq $origName) { $errors.Add("[$($p.Label)] -RenameOld: -OldVmSuffix is empty, so the old VM would keep its name '$origName'") }
                    elseif ($renameTo.Length -gt 80) { $errors.Add("[$($p.Label)] -RenameOld: the suffixed name '$renameTo' has $($renameTo.Length) characters; vCenter takes 80 for a VM name. Pass a shorter -OldVmSuffix") }
                    elseif ($taken.Count -gt 0) { $errors.Add("[$($p.Label)] -RenameOld: a VM named '$renameTo' exists in vCenter $h ($(& $ids $taken)). The check of the suffixed name looks at the whole vCenter, as the rename may fail on such a VM (a rename which fails stops the row before any downtime). Pass another -OldVmSuffix; or, when the replacement goes to another VM folder than the old VM '$cur', leave -RenameOld out: the replacement may then take the old VM's name, and the old VM keeps it as the rollback") }
                    elseif (@($Plans | Where-Object { [string]$_.VmName -eq $renameTo }).Count -gt 0) { $errors.Add("[$($p.Label)] -RenameOld: the suffixed name '$renameTo' is the VM name of a replacement of this run; pass another -OldVmSuffix") }
                    elseif ($cur -ceq $renameTo) { $lines.Add("[$($p.Label)] -RenameOld: the old VM ($($ov.vm)) carries the suffixed name '$renameTo' already (renamed earlier in this run; its own name is '$origName')") }
                    else { $lines.Add("[$($p.Label)] -RenameOld: the old VM '$cur' ($($ov.vm)) is renamed to '$renameTo' after its export, before its shutdown; the name '$renameTo' is free$(if ($sameName) { ", and the replacement takes the name '$origName'" })") }
                } elseif ($s29) {
                    # 0.11.7: the old VM sits outside the folder the replacement goes to, so
                    # ovftool --overwrite leaves it alone; no switch is needed and its id never reaches
                    # OverwriteVmIds. Where it sits is read for the text only (Get-UagVmPlaceText).
                    $scopeDc = if ([string]$scope.DatacenterId) { [pscustomobject]@{ Name = [string]$scope.Datacenter; Id = [string]$scope.DatacenterId } } else { $null }
                    $oldPlace = Get-UagVmPlaceText -VcHost $h -Port $pt -Token $tok -VmName $cur -VmId ([string]$ov.vm) -Datacenter $scopeDc
                    $oldWhere = if ($oldPlace) { $oldPlace } else { 'a folder this run could not read' }
                    $lines.Add("[$($p.Label)] -InPlace under the same VM name '$origName': the old VM ($($ov.vm)) sits in $oldWhere, outside the folder the replacement goes to ($(Get-UagNameScopeText -Scope $scope)), so it is neither renamed nor deleted (OVF Tool replaces a VM of the name in the folder of the new VM only: not yet proven in the lab): it stays powered off as the rollback under its own name. Once the replacement is in service two VMs carry the name '$origName'; delete or rename the old one after the soak period, before the next cycle of this row.")
                    if ($AllowOverwrite) { $lines.Add("[$($p.Label)] -AllowOverwrite: ovftool --overwrite does not delete the old VM ($($ov.vm)), which sits outside the folder the replacement goes to") }
                    $p | Add-Member -NotePropertyName OldVmInTarget -NotePropertyValue 'no' -Force
                    $p | Add-Member -NotePropertyName OldVmWhere -NotePropertyValue $oldPlace -Force
                } elseif ($sameName) {
                    $same = "[$($p.Label)] -InPlace under the same VM name '$origName': after the export and the shutdown, ovftool --overwrite DELETES the old VM and deploys the replacement under its name; the export under export/<Name>/ (with the previous OVA) is the rollback"
                    if ($AllowOverwrite) { $warns.Add("$same (-AllowOverwrite given)"); $allow.Add([string]$ov.vm) }
                    else { $errors.Add("$same. Give the replacement another name in the INI (the old VM then stays powered off as the rollback), pass -RenameOld (the old VM is renamed first and kept), let the new VM go to another VM folder ([General] folder; not yet proven in the lab), or pass -AllowOverwrite.") }
                    $p | Add-Member -NotePropertyName OldVmInTarget -NotePropertyValue $(if ($perFolder) { 'yes' } else { '' }) -Force
                }
                # A VM powered on needs no line of its own: the table of the pre-flight shows the
                # old VM with its id and its state, and says once it is shut down after its export.
                if ($ps -eq 'POWERED_ON') { $fact.OldVmState = 'POWERED_ON' }
                elseif ($p.Name -in $OldVmDone) { $lines.Add("[$($p.Label)] the appliance being replaced: VM '$cur' is $ps (its export, or its shutdown, is done earlier in this run; nothing needs it running)"); $oldOffNow = "VM '$cur', $($ov.vm), is $ps" }
                elseif ($ps -eq 'POWERED_OFF' -and $rec -and [string]$rec.Id -eq [string]$ov.vm -and $exportDone) {
                    # 0.10.1: a resumed row whose export is done
                    # and whose old VM, by the id this run recorded, is off already
                    # (a shutdown which completed behind its window, or a run stopped
                    # between the power-off and the state write): nothing needs the
                    # VM running any more; the shutdown step finds it off.
                    $lines.Add("[$($p.Label)] the appliance being replaced: VM '$cur' ($($ov.vm), the id this run recorded) is POWERED_OFF; its export is done earlier in this run, so the resume goes on without powering it on")
                    $oldOffNow = "VM '$cur', $($ov.vm), is $ps"
                }
                else { $errors.Add("[$($p.Label)] -InPlace: VM '$cur' of the appliance being replaced is $ps; the export needs it running (power it on first, or deploy on its addresses with -Mode Deploy)") }
            }
            $p.OverwriteVmIds = @($allow | Select-Object -Unique)
            # 0.11.7: what vCenter listed under the new name, for the record nameSeen of the run
            # folder (Save-UagNameSeenRecord) and the identification past the child: every id of the
            # whole answer, the ids OVF Tool was told to replace, and the ids called elsewhere (the old
            # VM of a same-name replacement included). The scope lives for this process only (never read from a state file).
            $keptIds = @(@($elsewhere | ForEach-Object { [string]$_.vm }) + @($(if ($s29) { $ovId })) | Where-Object { $_ } | Select-Object -Unique)
            # 0.11.7: the row's own old VM is never kept before.
            $keptBeforeIds = @($everKept | Where-Object { $_ -and $_ -ne $ovId -and -not ($rec -and $_ -eq [string]$rec.Id) } | Select-Object -Unique)
            $p | Add-Member -NotePropertyName NameScope -NotePropertyValue $scope -Force
            $p | Add-Member -NotePropertyName NameRelaxed -NotePropertyValue ([bool]($perFolder -and ($elsewhere.Count -gt 0 -or $s29))) -Force
            # 0.11.7: the power state of every VM of the answer, for the check after the child.
            $seenStates = [ordered]@{}; foreach ($v in $allHits) { if ([string]$v.vm -and -not $seenStates.Contains([string]$v.vm)) { $seenStates[[string]$v.vm] = [string]$v.power_state } }
            $p | Add-Member -NotePropertyName NameSeen -NotePropertyValue ([ordered]@{ name = [string]$p.VmName; vcenter = $key.ToLowerInvariant(); ids = @($allHits | ForEach-Object { [string]$_.vm } | Where-Object { $_ } | Select-Object -Unique)
                                                                                      replaceable = @($p.OverwriteVmIds); kept = @($keptIds); keptBefore = @($keptBeforeIds); states = $seenStates
                                                                                      folderId = $(if ($perFolder) { [string]$scope.FolderId } else { '' }); where = $(if ($perFolder) { Get-UagNameScopeText -Scope $scope } else { '' }) }) -Force
            if (-not $p.PSObject.Properties['ElsewhereVms']) { $p | Add-Member -NotePropertyName ElsewhereVms -NotePropertyValue @() -Force }
            # 0.11.6: the VM folder the row names, resolved with the session of this vCenter;
            # a missing folder is an error of the pre-flight, before any step of the row. A resumed
            # row whose old VM this run shut down already is told so (-OldVmOff).
            $fc = Get-UagPlanFolderCheck -Plan $p -VcHost $h -Port $pt -Token $tok -Cache $folderCache -InPlace:$InPlace -OldVmOff $oldOffNow
            if ($null -ne $fc) {
                if ([string]$fc.Error) { $errors.Add([string]$fc.Error) }
                if ([string]$fc.Warning) { $warns.Add([string]$fc.Warning) }
                if ([string]$fc.Line) {
                    if (-not $folderFound.Contains([string]$fc.Line)) { $folderFound[[string]$fc.Line] = [System.Collections.Generic.List[string]]::new() }
                    $folderFound[[string]$fc.Line].Add($rowName)
                }
            }
        }
        foreach ($k in @($folderFound.Keys)) { $who = @($folderFound[$k]); $lines.Add("$k ($(if ($who.Count -eq 1) { 'row' } else { 'rows' }) $($who -join ', '))") }
        # 0.11.7: a name judged on the whole vCenter says why, once per reason with its rows.
        foreach ($k in @($nameDoubts.Keys)) { $who = @($nameDoubts[$k]); $lines.Add("Name free of $(if ($who.Count -eq 1) { 'row' } else { 'rows' }) $($who -join ', '): checked in the whole vCenter, since $k") }
    } finally {
        foreach ($kv in $sessions.GetEnumerator()) { $h2, $pt2 = $kv.Key -split ':'; Close-UagVCenterSession -VcHost $h2 -Port ([int]$pt2) -Token $kv.Value }
        foreach ($p0 in @($Plans | Where-Object { $null -ne $_ -and $sharedLabels.ContainsKey([string](Get-UagProp $_ 'Name')) })) { $p0.Label = $sharedLabels[[string]$p0.Name] }
    }
    return [pscustomobject]@{ Errors = @($errors); Warnings = @($warns); Rows = @($facts); Lines = @($lines); Credential = $cred }
}

function Write-UagVCenterLookupReport {
    # The vCenter lookup of the pre-flight on the console: the facts of every
    # row as one table (Name, New VM, Name free and, in place, Old VM and its
    # state; a vCenter column only when the rows name several), what holds
    # for every row once under the table, then the lines only some rows have
    # (Invoke-UagVCenterLookup's Lines). The warnings and the errors stay
    # the caller's. -Width is for the tests. 0.10.3: the first column holds
    # the Name of the row and is headed Name, as in the Rows, Validation and
    # Cycle plan tables (it was headed Row; the property keeps its name).
    # 0.11.5: the cells of Name free in green for yes and in red for a no
    # ('no: <ids>', 'no: the old VM holds it'); any other value ('after the
    # rename of the old VM') in the console's own color. The colors come from
    # $script:ui, so -NoColor and a redirected output print the table as
    # before, and the console log keeps it plain.
    param([Parameter(Mandatory)]$Look, [switch]$InPlace, [int]$Width = 0)
    $rows = @(Get-UagProp $Look 'Rows' | Where-Object { $null -ne $_ })
    if ($rows.Count -gt 0) {
        $hosts = @($rows | ForEach-Object { [string]$_.VCenter } | Where-Object { $_ } | Sort-Object -Unique)
        $cols = [System.Collections.Generic.List[string]]::new()
        foreach ($c in 'Row', 'NewVm', 'NameFree') { $cols.Add($c) }
        if ($InPlace) { $cols.Add('OldVm'); $cols.Add('OldVmState') }
        if ($hosts.Count -gt 1) { $cols.Add('VCenter') }
        # 0.11.7: 'yes (N elsewhere)' in green too: the name is free in the folder the new VM goes to.
        $nameFree = @{ NameFree = { param([string]$v) if ($v -ceq 'yes' -or $v -clike 'yes (*') { $script:ui.Ok } elseif ($v -cmatch '^no(?::|$)') { $script:ui.Warn } else { '' } } }
        Write-UiTable -Rows $rows -Columns @($cols) -Headers @{ Row = 'Name'; NewVm = 'New VM'; NameFree = 'Name free'; OldVm = 'Old VM'; OldVmState = 'Old VM state'; VCenter = 'vCenter' } -Width $Width -CellColor $nameFree
        Write-UiBlank
        if ($hosts.Count -eq 1) { Write-UiText "  vCenter: $($hosts[0])" }
        # 0.11.7: the name is checked in the VM folder the new VM goes to.
        $elsewhereShown = (@($rows | Where-Object { [string]$_.NameFree -clike 'yes (*' }).Count -gt 0)
        # 0.11.7: what leaves the VMs elsewhere alone is a reading of OVF Tool, and the line says so.
        Write-UiText "  Name free: yes when no VM in the folder the new VM goes to holds its name$(if ($elsewhereShown) { '; (N elsewhere): VMs of the name in other folders, named below, none of them replaced (OVF Tool replaces a VM of the name in the folder of the new VM only, the top level of the datacenter for an INI naming no folder: read from the stock script and the OVF Tool options, not yet proven in the lab; the check after each child reads these VMs by their ids)' })."
        if ($InPlace -and @($rows | Where-Object { $_.OldVmState -eq 'POWERED_ON' }).Count -gt 0) { Write-UiText '  Old VM: the VM of the appliance being replaced; one powered on is shut down after its export.' }
    }
    $remarks = @(Get-UagProp $Look 'Lines' | Where-Object { $_ })
    if ($remarks.Count -gt 0 -and $rows.Count -gt 0) { Write-UiBlank }
    foreach ($l in $remarks) { Write-UiText "  $l" }
}

function Invoke-UagAddressProbe {
    # Every INI address answered by ICMP, TCP 443 or TCP 9443 is alive; a new
    # appliance on it conflicts with the running one unless
    # -AllowAddressInUse. With -InPlace the appliance being replaced is
    # expected to answer until its shutdown: a warning, and the addresses are
    # probed again after the power-off. Returns Errors, Warnings, Rows, Notes.
    # The layout of the run output: Rows holds one object per address for the
    # table of the pre-flight (Write-UagAddressProbeReport): Row (the name of
    # the workbook row), Label (its INI), Address, InUse and Answers (what
    # answered: 'answers ICMP, TCP 443 open'; or 'no answer (ICMP, TCP 443,
    # TCP 9443)'). Notes says once what an address in use means in this run,
    # where a warning says it per address (the warnings go to the error log).
    param([AllowEmptyCollection()][object[]]$Plans, [switch]$AllowAddressInUse, [switch]$InPlace)
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    $facts  = [System.Collections.Generic.List[object]]::new()
    $notes  = [System.Collections.Generic.List[string]]::new()
    foreach ($p in $Plans) {
        $rowName = [string](Get-UagProp $p 'Name'); if (-not $rowName) { $rowName = [string]$p.Label }
        foreach ($ip in @($p.Ip0, $p.Ip1, $p.Ip2 | Where-Object { $_ })) {
            $ev = @(Test-UagAddressInUse -Address $ip)
            if ($ev.Count -gt 0) {
                $facts.Add([pscustomobject]@{ Row = $rowName; Label = [string]$p.Label; Address = [string]$ip; InUse = $true; Answers = ($ev -join ', ') })
                $msg = "[$($p.Label)] address $ip is in use ($($ev -join ', ')); a new appliance on it conflicts with the running one"
                if ($AllowAddressInUse) { $warns.Add("$msg (-AllowAddressInUse given)") }
                elseif ($InPlace) { $warns.Add("[$($p.Label)] address $ip is in use ($($ev -join ', ')); expected with -InPlace: the appliance being replaced holds it until its shutdown, after which the addresses are probed again") }
                else { $errors.Add("$msg. Power the old appliance off first, or pass -AllowAddressInUse.") }
            } else { $facts.Add([pscustomobject]@{ Row = $rowName; Label = [string]$p.Label; Address = [string]$ip; InUse = $false; Answers = 'no answer (ICMP, TCP 443, TCP 9443)' }) }
        }
    }
    if ($warns.Count -gt 0) {
        if ($AllowAddressInUse) { $notes.Add('an address in use: a new appliance on it conflicts with the running one (-AllowAddressInUse given)') }
        else { $notes.Add('an address in use is expected with -InPlace: the appliance being replaced holds it until its shutdown, after which the addresses are probed again') }
    }
    return [pscustomobject]@{ Errors = @($errors); Warnings = @($warns); Rows = @($facts); Notes = @($notes) }
}

function Write-UagAddressProbeReport {
    # The address probe of the pre-flight on the console: one line per
    # address in a table (Name, Address, Answers), then, once and in the
    # color of a warning, what an address in use means in this run
    # (Invoke-UagAddressProbe's Notes). The errors stay the caller's.
    # -Width is for the tests. 0.10.3: the first column is headed Name.
    param([Parameter(Mandatory)]$Probe, [int]$Width = 0)
    $rows = @(Get-UagProp $Probe 'Rows' | Where-Object { $null -ne $_ })
    if ($rows.Count -eq 0) { return }
    Write-UiTable -Rows $rows -Columns @('Row', 'Address', 'Answers') -Headers @{ Row = 'Name' } -Width $Width
    $notes = @(Get-UagProp $Probe 'Notes' | Where-Object { $_ })
    if ($notes.Count -gt 0) { Write-UiBlank }
    foreach ($n in $notes) { Write-UiNote "  [warn] $n" }
}

function Test-UagDeployParallel {
    # Several children at
    # once only on Windows (separate windows), only above -ThrottleLimit 1
    # (in a cycle only when the limit is given: -LimitNotGiven), and only
    # when no prompt is left for the child unless -AllowChildPrompts: root,
    # admin, UEM and vCenter are captured before launch in any case, but the
    # SNMP, PFX, RADIUS, OIDC and outbound proxy prompts of the module happen
    # inside the child, and -OvfToolPrompts asks in this console. Every
    # applicable reason is returned, joined with '; ', in this order: the
    # limit not given, -ThrottleLimit 1, the platform, -OvfToolPrompts, the
    # child prompts. Returns Parallel, Reason (the reasons when serial) and
    # Prompts (the predicted child prompts, sorted and unique; with
    # -AllowChildPrompts they are a note for the plan instead of a reason).
    param([AllowEmptyCollection()][object[]]$Plans, [int]$ThrottleLimit, [switch]$OvfToolPrompts, [switch]$AllowChildPrompts, [switch]$LimitNotGiven)
    $why = [System.Collections.Generic.List[string]]::new()
    if ($LimitNotGiven) { $why.Add('-ThrottleLimit not given (the default keeps a cycle in this console)') }
    elseif ($ThrottleLimit -le 1) { $why.Add('-ThrottleLimit 1') }
    if (-not $IsWindows) { $why.Add('separate windows need Windows') }
    if ($OvfToolPrompts) { $why.Add('-OvfToolPrompts asks in this console') }
    $prompts = @($Plans | ForEach-Object { $_.Prompts } | Sort-Object -Unique)
    if ($prompts.Count -gt 0 -and -not $AllowChildPrompts) { $why.Add("the child would prompt ($($prompts -join '; ')); -AllowChildPrompts puts the prompts in the windows") }
    return [pscustomobject]@{ Parallel = ($why.Count -eq 0); Reason = ($why -join '; '); Prompts = $prompts }
}

function Get-UagChildPromptNotes {
    # The dry-run notes on the module's own prompts shared by Deploy and Cycle. Pure.
    # -Prompts: the predicted child prompts (Test-UagDeployParallel);
    # -LimitAboveOne: -ThrottleLimit given above 1 on Windows; -Windows: the
    # windows path is taken; -Cycle and -InPlace: the mode and its option;
    # -ChildTimeoutMinutes: the value in effect; -TimeoutGiven: the parameter
    # was given on the command line. Returns the note lines.
    param([AllowEmptyCollection()][string[]]$Prompts = @(), [switch]$AllowChildPrompts, [switch]$LimitAboveOne, [switch]$Windows,
          [switch]$Cycle, [switch]$InPlace, [int]$ChildTimeoutMinutes = 120, [switch]$TimeoutGiven)
    $notes = [System.Collections.Generic.List[string]]::new()
    $list = @($Prompts | Where-Object { $_ })
    if ($list.Count -gt 0 -and $LimitAboveOne -and -not $AllowChildPrompts) {
        $notes.Add("[note] the INIs predict a child prompt ($($list -join '; ')); without -AllowChildPrompts the children run one after the other in this console")
    }
    if ($AllowChildPrompts -and $list.Count -eq 0) {
        $notes.Add('[note] -AllowChildPrompts: no child prompt is predicted; the switch changes nothing in this run')
    }
    if ($AllowChildPrompts -and $list.Count -gt 0 -and $Windows -and $Cycle) {
        if (-not $TimeoutGiven) { $notes.Add("[note] -ChildTimeoutMinutes $ChildTimeoutMinutes in effect: child prompts are predicted; give the parameter to change it") }
        if ($InPlace) { $notes.Add("[note] -AllowChildPrompts with -InPlace: an appliance is powered off while its window waits on the keyboard; -ChildTimeoutMinutes $ChildTimeoutMinutes bounds the wait") }
    }
    return @($notes)
}

function Test-UagAddressText {
    # $true when a text is an IP address (IPv4 or IPv6, brackets allowed),
    # $false for a host name or nothing.
    param([string]$Text)
    $t = ([string]$Text).Trim().Trim('[', ']')
    if (-not $t) { return $false }
    $a = $null
    return [bool]([System.Net.IPAddress]::TryParse($t, [ref]$a) -and ($t -match '^\d{1,3}(\.\d{1,3}){3}$' -or $t.Contains(':')))
}

function Get-UagDeployNameTarget {
    # 0.10.6: -Mode Deploy opened the browser
    # login of a new appliance at the management address of its INI. The
    # appliance builds its SAML identity from the host it is called by
    # (issuer https://<host>:<port>/admin), and an identity provider which
    # knows the appliance by its name refuses a request made by its address:
    # Omnissa Access answered 'An error occurred while launching the
    # application', and the row failed at its verification. The in-place
    # cycle reaches its replacement at the row's Fqdn since 0.8.2 for the
    # same reason.
    # The rule: a Deploy row whose INI turns admin SAML on and whose Fqdn is
    # a host name is signed in to and verified at the Fqdn. Returns the name,
    # or '' when nothing changes: admin SAML off (the local admin answers at
    # the address), an Fqdn which is an address or the management address
    # itself, no Fqdn, or an INI with no management address (the Fqdn is the
    # target already). Nothing is looked up here: the appliance behind the
    # name proves itself after the sign-in (Get-UagNameProof).
    param($Plan, [string]$Fqdn)
    $name = ([string]$Fqdn).Trim()
    if (-not $name -or -not (Test-UagPlanAdminSaml -Plan $Plan)) { return '' }
    $mgmt = [string](Get-UagProp $Plan 'ManagementAddress')
    if (-not $mgmt -or $name -ieq $mgmt -or (Test-UagAddressText -Text $name)) { return '' }
    return $name
}

function Get-UagNameProof {
    # The proof for a new appliance reached by its name (0.10.6): the
    # appliance signed in to must report the management address of the INI
    # (generalSettings.ip1 with two or three NICs, ip0 with one), read from
    # its own aggregate. A name leading to another appliance would otherwise
    # have this row verified on a machine it did not deploy.
    # Returns Result and Text. Result: 'same' (the address is the INI's),
    # 'other' (another address: the caller fails the row before any check
    # counts), 'unknown' (the appliance reports no address there: nothing is
    # proven, the caller says so and goes on, as a row with no management
    # address in its INI always did).
    param($Plan, $Identity)
    $name = [string](Get-UagProp $Plan 'VerifyTarget')
    $mgmt = [string](Get-UagProp $Plan 'ManagementAddress')
    $opt = ([string](Get-UagProp $Plan 'Option')).ToLowerInvariant()
    $key = if ($opt -like 'twonic*' -or $opt -like 'threenic*') { 'ip1' } else { 'ip0' }
    $live = if ($null -eq $Identity) { '' } elseif ($key -eq 'ip1') { [string]$Identity.Ip1 } else { [string]$Identity.Ip0 }
    $live = $live.Trim()
    if (-not $live) { return [pscustomobject]@{ Result = 'unknown'; Text = "the appliance at $name reports no $key in its settings, so it cannot be tied to the management address of the INI ($mgmt); check by hand whether $name leads to the new appliance" } }
    $same = $false
    $a = $null; $b = $null
    if ([System.Net.IPAddress]::TryParse($live, [ref]$a) -and [System.Net.IPAddress]::TryParse($mgmt.Trim(), [ref]$b)) { $same = $a.Equals($b) } else { $same = ($live -ieq $mgmt.Trim()) }
    if ($same) { return [pscustomobject]@{ Result = 'same'; Text = "$name is the new appliance: it reports $key=$live, the management address of the INI" } }
    return [pscustomobject]@{ Result = 'other'; Text = "$name leads to another appliance: it reports $key=$live, and the INI deployed $key=$mgmt. Nothing was checked on it. Correct the name record of $name or the Fqdn of the row, then run -Resume" }
}

function Test-UagPlanAdminSaml {
    # $true when the INI of a plan turns admin SAML on: its new appliance is
    # signed in to through a browser, the local admin off from the first boot.
    param($Plan)
    return [bool](($null -ne $Plan) -and ($null -ne $Plan.Ini) -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true'))
}

function Get-UagCycleSignInStop {
    # 0.11.6: where the first browser
    # sign-in on the replacement of a cycle row comes in a run, from the
    # standing of the row (Get-UagCycleRowStanding: the step a resume
    # continues at; a fresh row starts at its export). A session on a
    # replacement lives in its process only ($script:UagNewSamlSessions), so
    # the first step of the row on its replacement signs in: its verification
    # after its deployment, or on a resume the verification, the import, the
    # second verification or the cut-over (in place: the way into service) it
    # continues at. A sign-in nobody finishes fails the row there, and in
    # place at its verification the restore finds the replacement running
    # and leaves both VMs to the operator (Invoke-UagInPlaceRestore): the row
    # reads action needed, which stops the run at the end of its block even
    # with -ContinueOnError (Invoke-UagCycleMode); a failed row stops it
    # there unless -ContinueOnError. $null when no step of the row signs in
    # to its replacement: done, or only a cut-over left to the operator
    # (-ManualCutover). Returns Next (deploy, verify, import, verify2 or
    # cutover), At (the step in words), One and Many (the stop as the verb
    # phrase of one row and of several) and ActionNeeded. Pure.
    param($State, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover)
    $sd = Get-UagCycleRowStanding -State $State -InPlace $InPlace -ImportAfterDeploy $ImportAfterDeploy -ManualCutover $ManualCutover
    $mk = { param([string]$next, [string]$at, [string]$one, [string]$many, [bool]$an) return [pscustomobject]@{ Next = $next; At = $at; One = $one; Many = $many; ActionNeeded = $an } }
    switch ([string]$sd.Next) {
        'none' { return $null }
        'verify' { return (& $mk 'verify' 'its verification, deployed earlier in this run' 'stops at its verification, deployed earlier in this run' 'stop at their verification, deployed earlier in this run' $InPlace) }
        'import' { return (& $mk 'import' 'its import' 'stops at its import' 'stop at their import' $false) }
        'verify2' { return (& $mk 'verify2' 'its second verification' 'stops at its second verification' 'stop at their second verification' $false) }
        'cutover' {
            if ($InPlace) { return (& $mk 'cutover' 'its way into service' 'stops at its way into service' 'stop at their way into service' $false) }
            if ($ManualCutover) { return $null }
            return (& $mk 'cutover' 'its cut-over' 'stops at its cut-over' 'stop at their cut-over' $false)
        }
        default { return (& $mk 'deploy' 'its verification, after its deployment' 'stops after its deployment, at its verification' 'stop after their deployment, at their verification' $InPlace) }
    }
}

function Get-UagCycleBlockKey {
    # 0.11.6: the key of the block a plan of a
    # cycle belongs to, by the rule of Get-UagCycleBlocks ('pair <Pair>',
    # trimmed, else 'row <Name>'), for a reader which must not number the
    # plans (Get-UagCycleBlocks writes Block, Seq and Pos onto them). Pure.
    param($Plan)
    $pair = ([string](Get-UagProp (Get-UagProp $Plan 'Row') 'Pair')).Trim()
    if ($pair) { return "pair $pair" }
    return "row $([string](Get-UagProp $Plan 'Name'))"
}

function Get-UagCycleReplacementSamlPlans {
    # 0.11.6: the rows of a cycle whose old appliance signs in with JWT or
    # Basic (AuthMode blank, JWT or Basic) while the INI of its replacement
    # turns admin SAML on (Test-UagPlanAdminSaml), and which have
    # a step left on the replacement (Get-UagCycleSignInStop of the state
    # file on a resume: not done, and more than a cut-over left to the
    # operator). Each such replacement is signed in to through a browser.
    # The refusal of a cycle with no console (Get-UagSamlNoConsoleText,
    # before its first block) concerns the sign-ins on the old appliances of
    # the rows with AuthMode SAML only, and stays as it is. -RunDir: the run
    # folder of a resume ('' for a fresh run). Reads the state files only.
    # Returns one object per row: Name, Plan and Stop.
    # A row with AuthMode SAML is left out only
    # while the refusal covers it: on a fresh run, and on a resume while a
    # sign-in on its old appliance is still ahead (the rule of
    # Select-UagRowsForSamlLogin: Get-UagSamlLoginSkipReason answers ''). In
    # place a resumed SAML row past its export has no such sign-in left
    # ('pastExport'), is not refused, and is shut down and deployed before
    # it stops at the sign-in on its replacement: it is warned like a JWT
    # row. -DrainSeconds: the drain of an in-place run, which keeps the
    # sign-in on the old appliance ahead (0 side by side). Each object also has State (the state object read, or $null)
    # and Later ($true for a row of a block after the first block holding
    # such a row, by the order of -Plans and the keys of Get-UagCycleBlocks:
    # a row stopped at its sign-in stops the run at the end of its block,
    # so a later block is reached only when the run goes on).
    param([AllowEmptyCollection()][object[]]$Plans = @(), [string]$RunDir, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover, [int]$DrainSeconds = 0)
    $out = [System.Collections.Generic.List[object]]::new()
    $valid = @($Plans | Where-Object { $null -ne $_ })
    # The blocks in the order the run takes them: the rows by Order, then by sheet line
    # (Get-UagOrderedRows, as main orders them before Get-UagCycleBlocks), a block ranked at the
    # first of its rows. The keys compared as Get-UagCycleBlocks compares them: by case. -Plans
    # may come in sheet order (the plan of the dry run), and the rows are returned in this order.
    $rank = [System.Collections.Generic.Dictionary[string, int]]::new()
    $runOrder = $valid
    try {
        $byRow = [System.Collections.Generic.Dictionary[string, object]]::new()
        foreach ($p in $valid) { $byRow[[string]$p.Name] = $p }
        $runOrder = @(Get-UagOrderedRows -Rows @($valid | ForEach-Object { $_.Row }) | ForEach-Object { $byRow[[string]$_.Name] })
    } catch { $runOrder = $valid }
    foreach ($p in $runOrder) { $key = Get-UagCycleBlockKey -Plan $p; if (-not $rank.ContainsKey($key)) { $rank[$key] = $rank.Count } }
    foreach ($p in $valid) {
        $key = Get-UagCycleBlockKey -Plan $p
        if (-not (Test-UagPlanAdminSaml -Plan $p)) { continue }
        $st = $null
        if ($RunDir) { try { $st = Get-UagState -RunDir $RunDir -Name ([string]$p.Name) } catch { $st = $null } }
        if ([string](Get-UagProp (Get-UagProp $p 'Row') 'AuthMode') -eq 'SAML') {
            # Covered by the refusal: a fresh run, or a sign-in on the old appliance still ahead.
            if (-not $RunDir -or -not (Get-UagSamlLoginSkipReason -State $st -Mode 'Cycle' -InPlace $InPlace -DrainSeconds $DrainSeconds)) { continue }
        }
        $stop = Get-UagCycleSignInStop -State $st -InPlace $InPlace -ImportAfterDeploy $ImportAfterDeploy -ManualCutover $ManualCutover
        if ($null -eq $stop) { continue }
        $out.Add([pscustomobject]@{ Name = [string]$p.Name; Plan = $p; Stop = $stop; State = $st; Later = $false; BlockRank = [int]$rank[$key] })
    }
    if ($out.Count -gt 0) {
        $first = [int](@($out | ForEach-Object { [int]$_.BlockRank } | Measure-Object -Minimum).Minimum)
        foreach ($o in $out) { $o.Later = ([int]$o.BlockRank -gt $first) }
    }
    return @($out)
}

function Get-UagCycleSignInStopRunText {
    # 0.11.6: what rows stopped at a
    # sign-in make of the run, from the stops of Get-UagCycleSignInStop: the
    # end of the block, with or without -ContinueOnError. Pure.
    param([AllowEmptyCollection()][object[]]$Stops = @(), [switch]$One)
    $an = @($Stops | Where-Object { $null -ne $_ -and [bool]$_.ActionNeeded }).Count
    $fl = @($Stops | Where-Object { $null -ne $_ -and -not [bool]$_.ActionNeeded }).Count
    if ($an -gt 0 -and $fl -gt 0) { return 'a row stopped at its verification reads action needed in place, which stops the run at the end of its block even with -ContinueOnError, and a row stopped later stops it there unless -ContinueOnError' }
    if ($an -gt 0) { return "$(if ($One) { 'the row' } else { 'each' }) then reads action needed, which stops the run at the end of its block even with -ContinueOnError" }
    return 'a row stopped so stops the run at the end of its block unless -ContinueOnError'
}

function Get-UagCycleReplacementSamlLine {
    # 0.11.6: the warning of an apply of a cycle with no console, said
    # once more before its first block (main prints it, on the console, in
    # console.log and in errors.log): the rows of
    # Get-UagCycleReplacementSamlPlans by name, grouped by where each stops
    # (Get-UagCycleSignInStop; 0.11.6: a resumed
    # row stops at the step it continues at, not after a deployment it had
    # long ago), and what the stops make of the run. No refusal, no switch. ''
    # when no row is such a row.
    # The line names the rows of the first block
    # holding such a row: a row stopped at its sign-in stops the run at the
    # end of its block, so the rows of later blocks are neither deployed nor
    # shut down in this run while it does. They are named in one closing
    # sentence. -DrainSeconds: the drain of an in-place run.
    param([AllowEmptyCollection()][object[]]$Plans = @(), [string]$RunDir, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover, [int]$DrainSeconds = 0)
    $all = @(Get-UagCycleReplacementSamlPlans -Plans $Plans -RunDir $RunDir -InPlace $InPlace -ImportAfterDeploy $ImportAfterDeploy -ManualCutover $ManualCutover -DrainSeconds $DrainSeconds)
    if ($all.Count -eq 0) { return '' }
    $rows = @($all | Where-Object { -not [bool]$_.Later })
    $later = @($all | Where-Object { [bool]$_.Later } | ForEach-Object { [string]$_.Name })
    $groups = [ordered]@{}
    foreach ($r in $rows) { $k = [string]$r.Stop.Next; if (-not $groups.Contains($k)) { $groups[$k] = [System.Collections.Generic.List[object]]::new() }; $groups[$k].Add($r) }
    $parts = @(foreach ($k in @($groups.Keys)) {
        $g = @($groups[$k])
        if ($g.Count -eq 1) { "the replacement of $($g[0].Name) $($g[0].Stop.One)" } else { "the replacements of $(@($g | ForEach-Object { [string]$_.Name }) -join ', ') $($g[0].Stop.Many)" }
    })
    $one = ($rows.Count -eq 1)
    $why = if ($one) { 'its INI turns admin SAML on, so the run signs in to it through a browser, at a console' } else { 'each INI turns admin SAML on, so the run signs in to each replacement through a browser, at a console' }
    $where = if (-not $InPlace) { '' } elseif ($one) { '; in place its old VM is shut down by then' } else { '; in place their old VMs are shut down by then' }
    $run = Get-UagCycleSignInStopRunText -Stops @($rows | ForEach-Object { $_.Stop }) -One:$one
    $rest = if ($later.Count -eq 0) { '' }
            elseif ($later.Count -eq 1) { ". The same sign-in waits for $($later[0]) in a later block, which the run does not reach while a row before it stops the run" }
            else { ". The same sign-in waits for $($later -join ', ') in later blocks, which the run does not reach while a row before them stops the run" }
    return "with no console $($parts -join '; '): $why$where. A -Resume of the run at a console signs in and finishes $(if ($one) { 'it' } else { 'them' }). The run is not refused: $run$rest"
}

function ConvertTo-UagCycleQuiesceNote {
    # 0.11.6: the quiesceMode line of the
    # INI lint (Get-UagIniLint: 'quiesceMode=true: the 26.09 package honors
    # it and the appliance boots quiesced; un-quiesce it after
    # verification', behind its line) as a cycle says it. The advice is the
    # one of a Deploy, whose appliance stays quiesced unless -IntoService; a
    # cycle un-quiesces its replacement itself after its checks (the
    # cut-over, in place the way into service), and the warning of a replacement booting in service tells
    # the administrator to boot it quiesced. So in a cycle the line is a note
    # naming what the cycle does. With -ManualCutover (side by side) the
    # operator un-quiesces it, and the warning stays as it is. '' for any
    # other line, and for this one with -ManualCutover side by side; main
    # takes '' as the warning unchanged. Pure.
    param([AllowEmptyString()][string]$Text, [bool]$InPlace, [bool]$ManualCutover)
    $m = [regex]::Match([string]$Text, '^(?<at>.+?): quiesceMode=true: the 26\.09 package honors it and the appliance boots quiesced; un-quiesce it after verification$')
    if (-not $m.Success -or ($ManualCutover -and -not $InPlace)) { return '' }
    $does = if ($InPlace) { 'the cycle puts it into service after its checks' } else { 'the cut-over un-quiesces it after its checks' }
    return "$($m.Groups['at'].Value): quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; $does"
}

function Get-UagSelfSignedWarnings {
    # 0.11.22: a Deploy or a Cycle without -SkipCertificateCheck, and an INI
    # which gives the new appliance no certificate for its Admin interface:
    # the appliance makes a self-signed one, every call to it is refused as
    # not trusted, and the row waits for its admin service until
    # -BootTimeoutMinutes and stops there; in place the old appliance is off
    # by then. A warning, since a certificate in the INI may be left to a
    # later step. One object per row (Row, Prefix, Message), as
    # Get-UagRunPlanWarnings gives them. On a resume (-RunDir) a row which is
    # done, or verified with nothing left to do, is left out.
    param([AllowEmptyCollection()][object[]]$Plans = @(), [bool]$SkipCertificateCheck, [string]$RunDir = '', [bool]$IntoService)
    if ($SkipCertificateCheck) { return @() }
    return @(foreach ($p in @($Plans | Where-Object { $null -ne $_ })) {
        $ini = Get-UagProp $p 'Ini'
        if ($null -eq $ini) { continue }
        if ($RunDir) {
            $s = try { [string](Get-UagProp (Get-UagState -RunDir $RunDir -Name ([string](Get-UagProp $p 'Name'))) 'state') } catch { '' }
            if ($s -eq 'done' -or ($s -eq 'verified' -and -not $IntoService)) { continue }
        }
        if ((Get-UagSectionValue -Ini $ini -Section 'SSLCertAdmin' -Key 'pemCerts') -or (Get-UagSectionValue -Ini $ini -Section 'SSLCertAdmin' -Key 'pfxCerts')) { continue }
        $label = [string](Get-UagProp $p 'Name')
        [pscustomobject]@{ Row = $label; Prefix = "row $([string](Get-UagProp (Get-UagProp $p 'Row') 'Line')) [$label]: "
                           Message = 'no -SkipCertificateCheck, and [SSLCertAdmin] of the INI names no certificate: the new appliance comes up with a self-signed one, its admin service is then never accepted, and the row stops at its verification. Add -SkipCertificateCheck, or name a certificate this computer trusts' }
    })
}

function Get-UagRunPlanWarnings {
    # 0.11.6: the warnings of a Deploy or a Cycle as planned which no
    # lint of an INI gives, since they come from the run around the INI: who
    # can sign in to a new appliance, and when a replacement serves. Returns
    # one object per row and warning (Row, Prefix, Message); main hands each
    # to Add-RowWarning after the warnings of the INIs, so a text several rows
    # hold is said once under their names (0.10.3), in the dry run and in the
    # plan of an apply alike. Warnings only, never a refusal: the
    # administrator decides by how the run is started.
    # Deploy: a row whose INI turns admin SAML on
    # (Test-UagPlanAdminSaml) is verified through a browser sign-in on its new
    # appliance. With no console the sign-in cannot open (Get-UagSamlSession)
    # and the row stops after its deployment; with -NoGuide a sign-in nobody
    # finishes stops it there, as it is not offered again
    # (Test-UagSignInAgain). A -Resume of the run on a console finishes it.
    # Said only when nobody can be asked; a row done on a resume is left out
    # (Get-UagDeployRowStanding), one verified earlier stops at its way into
    # service. 0.11.6: no time is named, since
    # the wait of a sign-in is not one figure (Firefox and Safari wait at a
    # prompt, -SignInAnswerMinutes 0 waits with no limit).
    # Cycle: the same sign-in for a row whose old appliance signs in with
    # JWT or Basic (Get-UagCycleReplacementSamlPlans), whenever the row has a
    # step left on its replacement: a warning of the stop when nobody can be
    # asked, the same warning as a reminder with a console. The step it stops
    # at and what the stop makes of the run come from the standing of the row
    # (Get-UagCycleSignInStop, Get-UagCycleSignInStopRunText). In place the old VM is shut down before the
    # child, so the addresses wait for the sign-in.
    # Cycle: a row whose INI as the row deploys it (the prepared text, the
    # override columns applied: the Quiesce of the plan) sets no
    # quiesceMode=true boots its replacement in service, before its checks
    # and its import; only the column Quiesced of the plan said so. A row
    # whose deploy step is done is left out on a resume, as the warnings of
    # its INI are (0.10.5): its replacement has booted already.
    # Pure but for the state files of a resume (-RunDir). -Console and
    # -NoGuide stand for the session (Test-UiInteractive, $script:UagNoGuide);
    # the tests set them.
    # The sign-in warning holds for a resumed row with
    # AuthMode SAML too once no sign-in on its old appliance is ahead
    # (Get-UagCycleReplacementSamlPlans; -DrainSeconds is the drain of an
    # in-place run). A side-by-side row continuing at its cut-over
    # whose record says the old appliance was quiesced (quiesce.oldQuiesced)
    # is not called 'still serving'; with no console a row of a later block
    # is said not to be reached while a row before it stops the run. On a resume, the warning of a replacement booting in service of a row whose prepared INI is
    # reused (Prepared.Reused of the plan) ends with what works there: the
    # prepared INI of the run folder is deployed as the run prepared it.
    param([Parameter(Mandatory)][string]$Mode, [AllowEmptyCollection()][object[]]$Plans = @(), [bool]$InPlace, [bool]$ImportAfterDeploy,
          [bool]$ManualCutover, [bool]$IntoService, [string]$RunDir,
          [bool]$Console = [bool](Test-UiInteractive), [bool]$NoGuide = [bool]$script:UagNoGuide, [int]$DrainSeconds = 0)
    $out = [System.Collections.Generic.List[object]]::new()
    $add = {
        param($p, [string]$text)
        $label = [string](Get-UagProp $p 'Name'); if (-not $label) { $label = [string](Get-UagProp $p 'Fqdn') }
        $out.Add([pscustomobject]@{ Row = $label; Prefix = "row $([string](Get-UagProp (Get-UagProp $p 'Row') 'Line')) [$label]: "; Message = $text })
    }
    $stateOf = { param($p) if (-not $RunDir) { return $null }; try { return (Get-UagState -RunDir $RunDir -Name ([string]$p.Name)) } catch { return $null } }
    $all = @($Plans | Where-Object { $null -ne $_ })
    $nobody = (-not $Console) -or $NoGuide
    if ($Mode -eq 'Deploy' -and $nobody) {
        $who = if (-not $Console) { 'and this session has no console' } else { 'with -NoGuide' }
        # 0.11.6: with -NoGuide the row stops only when nobody finishes the sign-in.
        $how = if (-not $Console) { 'needs a browser sign-in at a console, so the row stops there' } else { 'opens a browser sign-in here, and a sign-in nobody finishes stops the row there (with -NoGuide it is not offered again)' }
        foreach ($p in $all) {
            if (-not (Test-UagPlanAdminSaml -Plan $p)) { continue }
            $sd = Get-UagDeployRowStanding -State (& $stateOf $p) -IntoService $IntoService
            if ($sd.Done) { continue }
            $what = if ($sd.Verified) { 'the way into service of the appliance verified earlier in this run' }
                    elseif ($sd.Deployed) { 'the verification of the appliance deployed earlier in this run' }
                    else { 'the appliance is deployed, then its verification' }
            & $add $p "admin SAML on, ${who}: $what $how. A -Resume of the run on a console signs in and finishes it$(if (-not $sd.Deployed) { '; nothing is deployed again' })"
        }
    }
    if ($Mode -eq 'Cycle') {
        # 0.11.6: the step the row stops at and what the stop makes of
        # the run, from the standing of the row; the stop as it comes in each kind of session.
        $how17 = if (-not $Console) { '; with no console the sign-in cannot open, so the row stops there' }
                 elseif ($NoGuide) { '; with -NoGuide a sign-in nobody finishes stops the row there (it is not offered again)' }
                 else { ', and somebody has to sit at the console then; a sign-in nobody finishes, the question to open it again left unanswered, stops the row there' }
        foreach ($e in @(Get-UagCycleReplacementSamlPlans -Plans $all -RunDir $RunDir -InPlace $InPlace -ImportAfterDeploy $ImportAfterDeploy -ManualCutover $ManualCutover -DrainSeconds $DrainSeconds)) {
            $p = $e.Plan; $s = $e.Stop
            # A cut-over which quiesced the old appliance and then failed is on record.
            $oldQuiesced = (-not $InPlace -and $s.Next -eq 'cutover' -and (Get-UagProp (Get-UagProp $e.State 'quiesce') 'oldQuiesced') -eq $true)
            $tail = if ($oldQuiesced) { ', the old appliance quiesced already (earlier in this run; its 503 was not confirmed)' }
                    elseif (-not $InPlace) { ', the old appliance still serving' }
                    elseif ([bool](Get-UagProp $p 'Quiesce')) { ', its old VM shut down by then and its addresses out of service' }
                    elseif ($s.Next -in @('deploy', 'verify')) { ', its old VM shut down by then and its addresses served by the replacement, unverified (it boots in service)' }
                    else { ', its old VM shut down by then and its addresses served by the replacement (it boots in service)' }
            $run = Get-UagCycleSignInStopRunText -Stops @($s) -One
            $run = if ($nobody) { "The run is not refused: $run" } else { $run.Substring(0, 1).ToUpperInvariant() + $run.Substring(1) }
            # With no console a row of a later block is not reached while a row before it stops the run.
            $reach = if (-not $Console -and [bool]$e.Later) { '. A row of a later block: the run does not reach it while a row before it stops the run' } else { '' }
            & $add $p "the replacement's INI turns admin SAML on, so the run signs in to it through a browser at $($s.At)$how17$tail, until a -Resume of the run at a console signs in. $run$reach"
        }
        $imp = if ($ImportAfterDeploy) { ' and before the import of the configuration of the old appliance' } else { '' }
        $fix = 'add a workbook column headed [General] quiesceMode with true in the cell of the row, or set quiesceMode=true in [General] of a kept INI'
        $head9 = 'the replacement boots in service (no quiesceMode=true in its INI, the override columns included)'
        $text9 = if ($InPlace) { "$head9, and in place it takes the addresses of the appliance being replaced, so their traffic reaches it from its first boot, before its seven checks$imp. To keep it out of service until then, ${fix}: the cycle then puts it into service after its checks" }
                 elseif ($ManualCutover) { "$head9, so a load balancer whose pool holds its address already sends it traffic from its first boot, before its seven checks$imp. To keep it out of service, ${fix}: with -ManualCutover it then stays quiesced until the operator un-quiesces it" }
                 else { "$head9, so a load balancer whose pool holds its address already, as the cut-over by quiesce expects, sends it traffic from its first boot, before its seven checks$imp. To keep it out of service until then, ${fix}: the cut-over then puts it into service after its checks" }
        # On a resume a row whose prepared INI is reused deploys this file
        # as the run prepared it, so the advice ends with what works there.
        $text9r = $text9.Replace($head9, 'the replacement boots in service (no quiesceMode=true in the prepared INI of its run folder)') +
                  '. This resume deploys the prepared INI of the run folder as the run prepared it, so a column or a line added now is not in it: delete this one file of the row (its .prepared.ini under deploy/ in the run folder) and resume to prepare the row again from the workbook, or start a new run'
        foreach ($p in $all) {
            if ([bool](Get-UagProp $p 'Quiesce')) { continue }
            if (Test-UagStepOk -State (& $stateOf $p) -Step 'deploy') { continue }
            $reused = ($RunDir -and [bool](Get-UagProp (Get-UagProp $p 'Prepared') 'Reused'))
            & $add $p $(if ($reused) { $text9r } else { $text9 })
        }
    }
    return @($out)
}

function Get-UagCredentialNeeds {
    # Which rows still need which credential (0.10.4: a resume with
    # every appliance deployed had asked
    # for the root, the admin and the UEM password again). A fresh run needs
    # everything for every row. A resume reads the standing of each row
    # (Get-UagCycleRowStanding, Get-UagDeployRowStanding): Open, the rows not
    # done; Child, the open rows whose child is still to run (CreateLeft: the
    # only rows a child is launched for in this process, since a row judged
    # or set back fails for the process and is deployed by the next resume);
    # Admin, the open rows signed in to with the admin of the deployment (a
    # child to run, or an INI which does not turn admin SAML on). A row with
    # no standing counts for everything.
    param([AllowEmptyCollection()][object[]]$Plans, $Standing)
    $all = @($Plans | Where-Object { $null -ne $_ })
    if ($null -eq $Standing) { return @{ Open = $all; Child = $all; Admin = $all } }
    $open = [System.Collections.Generic.List[object]]::new(); $child = [System.Collections.Generic.List[object]]::new(); $admin = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $all) {
        $s = $Standing[[string]$p.Name]
        if ($null -ne $s -and [bool]$s.Done) { continue }
        $open.Add($p)
        $create = ($null -eq $s) -or [bool]$s.CreateLeft
        if ($create) { $child.Add($p) }
        if ($create -or -not (Test-UagPlanAdminSaml -Plan $p)) { $admin.Add($p) }
    }
    return @{ Open = @($open); Child = @($child); Admin = @($admin) }
}

function Get-UagNewAdminCredential {
    # The admin of the deployment for a sign-in to a new appliance: the one
    # given, else the one of the run, else, when the run did not ask for it
    # (0.10.4: no deployment was left when it started, and every open row
    # turns admin SAML on) and a new appliance answers with its local admin
    # all the same, the vault secret the resumed run named (0.11.6), else
    # ONE question on a console, kept for the run. $null with
    # no console, with -NoGuide and after an empty answer: the caller fails
    # its row with the two parameters named. Never from a parallel worker.
    param([pscredential]$Given, [string]$Target)
    if ($Given) { return $Given }
    if ($script:UagNewAdminCredential) { return $script:UagNewAdminCredential }
    # 0.11.6: the admin vault name a resume took back and left unread (no row needed
    # it when the run started) is read here once, before any question; a read which fails is
    # one note, and the rules below follow. The name of a secret which failed is kept for the
    # text of a row with nobody to ask (Get-UagNewAdminMissingText).
    if ($script:UagNewAdminSecretName) {
        $vaultSecretName = [string]$script:UagNewAdminSecretName; $script:UagNewAdminSecretName = ''
        try {
            $ss0 = Resolve-UagSecret -SecretName $vaultSecretName -Label 'admin' -Existing
            $plain0 = ConvertFrom-UagSecureString $ss0
            if (-not $plain0) { throw "the secret $(Format-UagSecretName -Name $vaultSecretName) holds an empty password" }
            Register-Secret $plain0; $script:UagNewAdminCredential = [pscredential]::new('admin', $ss0); return $script:UagNewAdminCredential
        } catch {
            $script:UagNewAdminSecretFailed = $vaultSecretName
            Write-UiNote "    [note] the admin password of the new appliances could not be read from the vault secret $(Format-UagSecretName -Name $vaultSecretName) of the run: $(Protect-Text (Hide-UagSecretNameText -Text ([string]$_.Exception.Message) -Names @($vaultSecretName)))"
        }
    }
    if ($script:UagNewAdminDeclined -or $script:UagNoGuide -or -not (Test-UiInteractive)) { return $null }
    Write-UiNote "    [note] the admin password of the new appliances is needed to sign in to $Target, and this run has not asked for it (no deployment was left when it started)"
    $ss = Read-UiInput -Prompt 'admin password of the NEW appliances, as set at their deployment' -AsSecureString
    $plain = if ($null -ne $ss) { ConvertFrom-UagSecureString $ss } else { '' }
    if (-not $plain) { $script:UagNewAdminDeclined = $true; return $null }
    Register-Secret $plain
    $script:UagNewAdminCredential = [pscredential]::new('admin', $ss)
    return $script:UagNewAdminCredential
}

function Get-UagNewAdminMissingText {
    # What a row says when the admin of the deployment is needed and nobody
    # can be asked for it. 0.11.6: when the vault secret
    # the resumed run named could not be read on this computer
    # (Get-UagNewAdminCredential), the text names it and asks for another
    # secret under -AdminSecretName or the console, never the same name again.
    param([string]$Target)
    $failedSecretName = [string]$script:UagNewAdminSecretFailed
    if ($failedSecretName) { return "the admin password of the new appliances is needed to sign in to $Target, and the vault secret $(Format-UagSecretName -Name $failedSecretName) the run named (-AdminSecretName) cannot be read on this computer. Run -Resume on a console without -NoGuide (the password is asked for there), or give -AdminSecretName with a secret this computer can read (a script passes -AdminPassword)" }
    return "the admin password of the new appliances is needed to sign in to $Target, and this run did not ask for it (no deployment was left when it started, and the INI turns admin SAML on). Run -Resume on a console (the password is asked for there), or give -AdminPassword or -AdminSecretName"
}

function Get-UagAdminUserPlain {
    # 0.11.8: the password of one [AdminUserN] user from the context, by its
    # name without regard to letter case (the module keeps the passwords in a
    # hashtable, uagdeploy.psm1 5967-5985). '' when the context holds none.
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$User)
    $m = $Context['AdminUserPlain']
    if ($null -eq $m) { return '' }
    foreach ($k in @($m.Keys)) { if ([string]$k -ieq $User) { return [string]$m[$k] } }
    return ''
}

function Get-UagAdminUserPwdValue {
    # 0.11.8: the value of UAG_ADMINUSER_PWD for one child: the users of the
    # plan's INI with their passwords, as user:password;user:password, the
    # form ReadPwdToHash of the module splits (uagdeploy.psm1 5967-5985). The
    # caller registers it with the mask; it is never printed.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $parts = foreach ($un in @(Get-UagProp $Plan 'AdminUsers' | Where-Object { $_ })) { "$($un):$(Get-UagAdminUserPlain -Context $Context -User ([string]$un))" }
    return (@($parts) -join ';')
}

function Get-UagAdminUserPasswordProblem {
    # 0.11.8: '' or why a password cannot go to the module for an [AdminUserN]
    # user. ReadPwdToHash splits the value of -newAdminUserPwd on ';' between
    # users and on ':' between the name and the password, so neither may be
    # part of a password; the module's own policy follows (CheckStrongPwd,
    # 5988-6015, the strictest adminPasswordPolicyMinLen of the INIs naming
    # the user), with the characters Test-UagPasswordPolicy refuses for
    # -adminPwd. The password is never part of the text.
    param([AllowEmptyString()][string]$Plain, [AllowEmptyCollection()][object[]]$Plans = @())
    $p = [System.Collections.Generic.List[string]]::new()
    if ($Plain -match '[;:]') { $p.Add("contains ';' or ':', which the module reads as the separators of -newAdminUserPwd (user:password;user:password)") }
    foreach ($x in @(Test-UagPasswordPolicy -Plain $Plain -Kind admin -Plans $Plans)) { $p.Add($x) }
    return ($p -join '; ')
}

$script:UagAdminUserVaultRead = $false

function Resolve-UagAdminUserSecret {
    # 0.11.8: the password of one [AdminUserN] user for -newAdminUserPwd, as
    # a SecureString: the vault secret -AdminUserSecretName names for the
    # user (SecretManagement, a SecureString or a PSCredential, as
    # -AdminSecretName reads), else, where a person may be asked
    # (Test-UagGuide), the password typed twice, else an error naming the
    # parameter. -FromManifest: the table came back from the manifest of the
    # run being resumed; a secret this computer cannot read is then one note
    # and the question on a console, as Resolve-UagSecret does. -Vms names
    # the VMs whose INI names the user, for the question.
    # 0.11.8: -FromManifest also for a table of the settings
    # file (Get-UagVaultNameOrigin names the file), and
    # $script:UagAdminUserVaultRead says whether the password came from the
    # vault (only such an entry is recorded in the manifest).
    param([Parameter(Mandatory)][string]$User, [string]$SecretName, [string]$Vms, [switch]$FromManifest)
    $script:UagAdminUserVaultRead = $false
    if ($SecretName) {
        try {
            if (-not (Test-UagSecretManagement)) { throw "-AdminUserSecretName names a secret for '$User' but the SecretManagement module is not installed." }
            $s = Get-UagVaultSecret -Name $SecretName
            if ($s -is [securestring]) { $script:UagAdminUserVaultRead = $true; return $s }
            if ($s -is [pscredential]) { $script:UagAdminUserVaultRead = $true; return $s.Password }
            throw "Secret $(Format-UagSecretName -Name $SecretName) is neither a SecureString nor a PSCredential."
        } catch {
            # 0.11.9: the text of the vault with the name replaced by the placeholder; the user stays visible.
            $why = Hide-UagSecretNameText -Text ([string]$_.Exception.Message) -Names @($SecretName)
            # The error names the parameter and the user.
            if (-not $FromManifest) { throw (Add-UagVaultParameterLead -Text $why -Parameter 'AdminUserSecretName' -User $User) }
            $origin = Get-UagVaultNameOrigin -Parameter 'AdminUserSecretName'
            $what = "the secret $(Format-UagSecretName -Name $SecretName) of the Admin UI user '$User' named in $($origin.Text) (-AdminUserSecretName) cannot be read on this computer ($(Protect-Text ($why.TrimEnd('.'))))"
            if (-not (Test-UagGuide)) { throw "$what, and nobody can be asked for the password here (no console, or -NoGuide). Give -AdminUserSecretName $($origin.Again) with a secret this computer can read, or run $(if ($origin.File) { 'on a console' } else { 'the resume on a console' }) without -NoGuide." }
            Write-UiNote "  [note] $what; the password is asked for instead."
        }
    }
    if (-not (Test-UagGuide)) { throw "No password for the Admin UI user '$User' ([AdminUserN] of $Vms): pass -AdminUserSecretName @{ '$User' = '<vault secret name>' } when nobody can be asked (no console, or -NoGuide)." }
    return Read-UagNewPassword -Label "password of the Admin UI user '$User' ([AdminUserN] of $Vms)"
}

function Get-UagChildSecretGap {
    # '' when the context holds what a child of this plan is given (root,
    # admin, the UEM console password of each kind its INI uses), else the
    # reason. The safety net behind Get-UagCredentialNeeds: a child is never
    # launched with an empty password, and in place the test runs before the
    # old appliance is shut down.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $gap = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrEmpty([string]$Context['RootPlain'])) { $gap.Add('root') }
    if ([string]::IsNullOrEmpty([string]$Context['AdminPlain'])) { $gap.Add('admin') }
    foreach ($k in @(Get-UagProp $Plan 'UemKinds' | Where-Object { $_ })) {
        $u = $Context['UemPlain']
        if ($null -eq $u -or -not $u.ContainsKey($k) -or [string]::IsNullOrEmpty([string]$u[$k])) { $gap.Add("UEM [$k]") }
    }
    # 0.11.8: a child passed -newAdminUserPwd needs the password of every [AdminUserN] user of its INI.
    if ([bool]$Context['AdminUserPreAnswer']) {
        foreach ($un in @(Get-UagProp $Plan 'AdminUsers' | Where-Object { $_ })) {
            if ([string]::IsNullOrEmpty((Get-UagAdminUserPlain -Context $Context -User ([string]$un)))) { $gap.Add("Admin UI user '$un'") }
        }
    }
    if ($gap.Count -eq 0) { return '' }
    return "this process holds no $($gap -join ', ') password for a deployment (it asked for none: no deployment was left when it started); nothing was shut down and nothing was deployed. Run -Resume again: it asks for the passwords of a deployment"
}

function Get-UagDeployCredentials {
    # One prompt per credential, before any child starts: root and admin against the strictest policy of
    # the selected INIs (the module's own rules, applied here so no child
    # stops on them), the UEM console password once per section kind (the
    # module's -aw*Pwd parameters), the vCenter credential for the launch
    # copy unless -OvfToolPrompts. Plain values are registered for masking;
    # the caller clears them at the end of the run.
    # 0.10.4, credentials by need (Get-UagCredentialNeeds): -ChildPlans are
    # the rows a child is still to run for, -AdminPlans the rows signed in to
    # with the admin of the deployment, -OpenPlans the rows not done. Without
    # the three, every plan counts for everything, as before. With no child
    # left: no root and no UEM password; the admin password only for
    # -AdminPlans (or when given), asked once with no confirmation and no
    # policy, since it is not set by this run; the vCenter credential for the
    # open rows, for the script's own checks. Launch says whether a child may
    # be launched with what was captured.
    # -AdminSecretFromManifest and -RootSecretFromManifest (0.11.6):
    # the vault name came back from the manifest of the run being resumed,
    # not from this command line. It is read where a child or -AdminPlans
    # needs the password, never because it is there (a vault name taken back
    # creates no need); a secret this computer cannot read is the prompt of
    # 0.11.5 after one note where a person may be asked, else an error
    # naming the vault parameter (Resolve-UagSecret -FromManifest).
    # -NoVCenterCheck (0.11.6): the script makes no vCenter
    # call, so the vCenter credential serves the launch copy of a child alone:
    # it is needed for the rows a child is still to run for, and for none
    # when no child is left.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [securestring]$RootPassword, [securestring]$AdminPassword,
          [string]$RootSecretName, [string]$AdminSecretName, [hashtable]$UemPassword, [pscredential]$VCenterCredential, [switch]$OvfToolPrompts,
          [AllowEmptyCollection()][object[]]$ChildPlans, [AllowEmptyCollection()][object[]]$AdminPlans, [AllowEmptyCollection()][object[]]$OpenPlans,
          [switch]$AdminSecretFromManifest, [switch]$RootSecretFromManifest, [switch]$NoVCenterCheck,
          [hashtable]$ExtraAdminSecretName, [switch]$ExtraAdminPreAnswer, [switch]$ExtraAdminFromManifest)
    if (-not $PSBoundParameters.ContainsKey('ChildPlans')) { $ChildPlans = $Plans }
    if (-not $PSBoundParameters.ContainsKey('AdminPlans')) { $AdminPlans = $Plans }
    if (-not $PSBoundParameters.ContainsKey('OpenPlans')) { $OpenPlans = $Plans }
    $ChildPlans = @($ChildPlans | Where-Object { $null -ne $_ }); $AdminPlans = @($AdminPlans | Where-Object { $null -ne $_ }); $OpenPlans = @($OpenPlans | Where-Object { $null -ne $_ })
    $launch = ($ChildPlans.Count -gt 0)
    $rootPlain = ''; $adminPlain = ''; $adminSec = $null
    if ($launch) {
        $rootSec  = Resolve-UagSecret -Value $RootPassword  -SecretName $RootSecretName  -Label 'root' -FromManifest:$RootSecretFromManifest
        $adminSec = Resolve-UagSecret -Value $AdminPassword -SecretName $AdminSecretName -Label 'admin' -FromManifest:$AdminSecretFromManifest
        $rootPlain = ConvertFrom-UagSecureString $rootSec; Register-Secret $rootPlain
        $adminPlain = ConvertFrom-UagSecureString $adminSec; Register-Secret $adminPlain
        $pp = @(Test-UagPasswordPolicy -Plain $rootPlain -Kind root -Plans $ChildPlans)
        if ($pp.Count -gt 0) { throw "The root password does not meet the policy of the selected INIs: $($pp -join '; '). Nothing was deployed." }
        $pp = @(Test-UagPasswordPolicy -Plain $adminPlain -Kind admin -Plans $ChildPlans)
        if ($pp.Count -gt 0) { throw "The admin password does not meet the policy of the selected INIs: $($pp -join '; '). Nothing was deployed." }
    } elseif ($AdminPlans.Count -gt 0 -or $AdminPassword -or ($AdminSecretName -and -not $AdminSecretFromManifest)) {
        # No child is left: the password was set at the deployment and only signs in now.
        $adminSec = Resolve-UagSecret -Value $AdminPassword -SecretName $AdminSecretName -Label 'admin' -Existing -FromManifest:$AdminSecretFromManifest
        $adminPlain = ConvertFrom-UagSecureString $adminSec; Register-Secret $adminPlain
    }
    # 0.11.8: the [AdminUserN] users of the rows a child is still to run for, one password per
    # distinct name (without regard to letter case, as the module keys them), only when the
    # stock script takes them through -newAdminUserPwd (-ExtraAdminPreAnswer, the value of -AdminUserSecretName in -ExtraAdminSecretName); else each child
    # asks for its users itself, as predicted.
    $adminUserPlain = [ordered]@{}
    $adminUserRead = [ordered]@{}
    if ($ExtraAdminPreAnswer) {
        $userPlans = [ordered]@{}
        foreach ($cp in $ChildPlans) {
            foreach ($un in @(Get-UagProp $cp 'AdminUsers' | Where-Object { $_ })) {
                $key = $userPlans.Keys | Where-Object { [string]$_ -ieq [string]$un } | Select-Object -First 1
                if (-not $key) { $key = [string]$un; $userPlans[$key] = [System.Collections.Generic.List[object]]::new() }
                $userPlans[$key].Add($cp)
            }
        }
        foreach ($un in @($userPlans.Keys)) {
            $sn = ''
            if ($ExtraAdminSecretName) { foreach ($k in @($ExtraAdminSecretName.Keys)) { if ([string]$k -ieq [string]$un) { $sn = [string]$ExtraAdminSecretName[$k] } } }
            $vms = (@($userPlans[$un] | ForEach-Object { [string]$_.VmName }) -join ', ')
            $ss = Resolve-UagAdminUserSecret -User ([string]$un) -SecretName $sn -Vms $vms -FromManifest:$ExtraAdminFromManifest
            $plain = ConvertFrom-UagSecureString $ss
            Register-Secret $plain
            $why = Get-UagAdminUserPasswordProblem -Plain $plain -Plans @($userPlans[$un])
            if ($why) { throw "The password of the Admin UI user '$un' cannot be used: $why. Nothing was deployed." }
            $adminUserPlain[[string]$un] = $plain
            # The entries whose secret was read, for the manifest.
            if ($sn -and [bool]$script:UagAdminUserVaultRead) { $adminUserRead[[string]$un] = $sn }
        }
    }
    # 0.11.8 masked an entry whose secret was not read (it may be a
    # password typed as a name). 0.11.9: no name is registered
    # with the mask of the secret values; every name is hidden where it is printed
    # (Format-UagSecretName), and an entry never read is not recorded in the manifest.
    $uemKinds = @($ChildPlans | ForEach-Object { $_.UemKinds } | Sort-Object -Unique)
    $uemPlain = @{}
    foreach ($k in $uemKinds) {
        $ss = $null
        if ($UemPassword -and $UemPassword.ContainsKey($k)) { $ss = $UemPassword[$k] }
        if ($ss -and $ss -isnot [securestring]) { throw "-UemPassword['$k'] must be a SecureString." }
        if (-not $ss) {
            if (-not (Test-UiInteractive)) { throw "No UEM console password for [$k]: pass -UemPassword @{ $k = <SecureString> } when the session cannot prompt." }
            $ss = Read-UiInput -Prompt "UEM console password for the [$k] sections (one value for every selected INI)" -AsSecureString
        }
        $plain = ConvertFrom-UagSecureString $ss
        if (-not $plain) { throw "Empty UEM console password for [$k]. Nothing was deployed." }
        Register-Secret $plain
        $uemPlain[$k] = $plain
    }
    # The vCenter credential: for the launch copy of each child, and for the script's own calls
    # on the rows not done (the VM lookup, the power state, the checks of a verification).
    # 0.11.6: with -NoVCenterCheck there are no such calls, so only the launch copies of
    # the children still to run need it, and a resume with no child left asks for nothing.
    $vcPlans = if ($NoVCenterCheck) { $ChildPlans } else { $OpenPlans }
    $needsVc = @($vcPlans | Where-Object { $_.TargetInfo -and -not $_.TargetInfo.HasPassword })
    $vcWhy = if ($launch) { 'handed to ovftool at launch, never written to the INI' } else { 'for the checks of the VMs; no deployment is left, so nothing is handed to ovftool' }
    $vcCred = $VCenterCredential
    # Per-host credentials: a plan whose vCenter the table of -VCenterCredentialByHost
    # holds needs no default credential. The rule on several vCenter servers is applied to the others once
    # more, before any prompt and any child (a run with -NoVCenterCheck meets it here for the first time).
    $noCred = { @($needsVc | Where-Object { -not (Resolve-UagVcCredential -VcHost ([string]$_.TargetInfo.HostName) -Port ([int]$_.TargetInfo.Port)) }) }
    $needsDefault = @(& $noCred)
    if ($needsDefault.Count -gt 0 -and -not $OvfToolPrompts) {
        Invoke-UagVcCredentialRule -Targets @($needsDefault | ForEach-Object { "$($_.TargetInfo.HostName):$($_.TargetInfo.Port)" }) -Default $vcCred
        $needsDefault = @(& $noCred)
    }
    if ($needsDefault.Count -gt 0 -and -not $OvfToolPrompts -and -not $vcCred) {
        # 0.11.6: the two errors below say the true reason. A child is still to run for a row
        # lacking the credential: the password is for ovftool, as before. No such row (no deployment
        # left, or the children have their credential): the credential is for the script's own
        # checks of the VMs, ovftool gets nothing and nothing was to be deployed, so the text names
        # neither ovftool nor -OvfToolPrompts (a switch about the question of ovftool, which lifts
        # this rule as before but is no answer for a resume with no deployment left).
        $childNames = @($ChildPlans | ForEach-Object { [string]$_.Name })
        $vcForChild = (@($needsDefault | Where-Object { [string]$_.Name -in $childNames }).Count -gt 0)
        if (Test-UiInteractive) {
            $u = [uri]::UnescapeDataString([string]$needsDefault[0].TargetInfo.User)
            # 0.10.1: every vCenter the one credential goes to is named first.
            $vcTargets = @($needsDefault | ForEach-Object { "$($_.TargetInfo.HostName):$($_.TargetInfo.Port)" } | Sort-Object -Unique)
            Write-UagVCenterHostList -Targets $vcTargets -UserName $u
            $vcNames = @($needsDefault | ForEach-Object { [string]$_.TargetInfo.HostName } | Sort-Object -Unique)
            $vcCred = Read-UiCredential -Message "vCenter $($vcNames -join ', ') ($vcWhy)" -UserName $u
            if (-not $vcCred) { throw "No vCenter credential entered. $(if ($vcForChild) { 'Nothing was deployed.' } else { 'Nothing was done.' })" }
        } elseif ($vcForChild) { throw 'The vCenter password is needed for ovftool: pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers), or -OvfToolPrompts to let ovftool ask in the console. Nothing was deployed.' }
        else {
            $vcNames = @($needsDefault | ForEach-Object { [string]$_.TargetInfo.HostName } | Sort-Object -Unique)
            # Worded as the rule, not as a need. A
            # resume takes the credential while a row is not done; whether a step left makes a
            # vCenter call depends on the row (a side-by-side cycle with only its cut-over left
            # makes none), so the text claims no check the run may not have.
            throw "A resume takes a vCenter credential while a row is not done, for the script's own checks of the VMs where a step left has one (vCenter $($vcNames -join ', '); rows not done: $(@($needsDefault | ForEach-Object { [string]$_.Name }) -join ', '); no deployment is left for these rows). Pass -VCenterCredential (or -VCenterCredentialByHost for a run naming several vCenter servers). Nothing was done."
        }
    }
    if ($vcCred) { Register-Secret $vcCred.GetNetworkCredential().Password }
    return @{ RootPlain = $rootPlain; AdminPlain = $adminPlain; AdminSecure = $adminSec; UemPlain = $uemPlain; UemKinds = $uemKinds; VcCred = $vcCred; NeedsVc = ($needsVc.Count -gt 0)
              VcByHost = ($needsVc.Count -gt $needsDefault.Count); Launch = [bool]$launch
              AdminUserPlain = $adminUserPlain; AdminUsers = @($adminUserPlain.Keys); AdminUserSecretRead = $adminUserRead }
}

function Get-UagResultRow {
    # One result row of Deploy and Cycle. 0.10.3: the row is noted the
    # moment it is made (Add-UagRunRow, section K), so a run stopped before
    # its mode returns its rows still writes them with their durations.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][string]$Result,
          [double]$DurationSec = 0, [AllowEmptyCollection()][string[]]$Files = @(), [string]$Detail = '')
    return (Add-UagRunRow -Row ([pscustomobject]@{ Name = $Plan.Name; Environment = $Plan.Environment; Fqdn = $Plan.Fqdn; Step = $Step; Result = $Result
                                                    DurationSec = $DurationSec; Files = @($Files | Where-Object { $_ }); Detail = $Detail; Timestamp = (Get-Date -Format 's') }))
}

function Set-UagChildEnvironment {
    # The child's environment: the package script, the INI (the launch copy
    # when there is one), root and admin, the UEM console password per kind
    # the plan uses. Cleared by Clear-UagChildEnvironment on every path.
    # 0.10.1: the transcript path (UAG_TRANSCRIPT) and the window title of a
    # child in its own window (UAG_WINDOW_TITLE) too: the child command reads
    # them from there (Get-UagChildCommand), so no value of the run is text
    # of the command.
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [string]$IniPath, [string]$TranscriptPath, [string]$WindowTitle)
    if (-not $PSCmdlet.ShouldProcess('process environment', 'set the child variables')) { return }
    # 0.10.4: never a child with an empty password (Get-UagChildSecretGap).
    $gap = Get-UagChildSecretGap -Plan $Plan -Context $Context
    if ($gap) { throw $gap }
    $env:UAG_DEPLOY_SCRIPT = $Context.DeployScriptPath
    $env:UAG_INI = $IniPath
    $env:UAG_TRANSCRIPT = $TranscriptPath
    $env:UAG_WINDOW_TITLE = $WindowTitle
    $env:UAG_ROOT_PWD = $Context.RootPlain
    $env:UAG_ADMIN_PWD = $Context.AdminPlain
    foreach ($k in @($Plan.UemKinds)) { Set-Item -Path "Env:\$($script:UagUemEnv[$k])" -Value $Context.UemPlain[$k] }
    # 0.11.8: the [AdminUserN] passwords of this row's INI, only when the child is passed -newAdminUserPwd.
    if ((Get-UagChildSwitches -Plan $Plan -Context $Context).NewAdminUserPwd) {
        $v = Get-UagAdminUserPwdValue -Plan $Plan -Context $Context
        Register-Secret $v
        $env:UAG_ADMINUSER_PWD = $v
    }
}

function Clear-UagChildEnvironment {
    foreach ($v in $script:UagChildEnvNames) { Remove-Item -Path "Env:\$v" -ErrorAction SilentlyContinue }
}

function Get-UagChildArguments {
    # pwsh arguments for one child: the command of Get-UagChildCommand,
    # encoded (no secret in it; the child reads the environment). -Titled
    # names a child's own window (0.9.0) from UAG_WINDOW_TITLE (0.10.1: the
    # title and the transcript path travel in the environment, never in the
    # command). -NoSslVerify (0.10.0) ends the call with the stock script's
    # own -noSSLVerify; the launchers pass it from their context (NoSslVerify,
    # the decision of Resolve-UagDeployPackage).
    # 0.11.8: -NewAdminUserPwd as Get-UagChildCommand takes it;
    # Get-UagChildSwitches reads it from the plan and the context.
    param([string[]]$UemKinds, [switch]$Titled, [switch]$NoSslVerify, [switch]$NewAdminUserPwd)
    $cmd = Get-UagChildCommand -UemKinds $UemKinds -Titled:$Titled -NoSslVerify:$NoSslVerify -NewAdminUserPwd:$NewAdminUserPwd
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
    return @('-NoProfile', '-OutputFormat', 'Text', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc)
}

function Get-UagChildSwitches {
    # 0.11.8: the switches of one child call, from the context of the run and
    # the plan of the row. NoSslVerify as before (0.10.0); NewAdminUserPwd
    # when the INI of the row names [AdminUserN] users and the context
    # pre-answers their passwords (the stock script declares -newAdminUserPwd
    # and the parent holds a password for each user: Get-UagDeployCredentials).
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $users = @(Get-UagProp $Plan 'AdminUsers' | Where-Object { $_ })
    return [pscustomobject]@{
        NoSslVerify = ($Context.ContainsKey('NoSslVerify') -and [bool]$Context.NoSslVerify)
        NewAdminUserPwd = ($users.Count -gt 0 -and $Context.ContainsKey('AdminUserPreAnswer') -and [bool]$Context.AdminUserPreAnswer)
    }
}

function Write-UagChildOutput {
    # The serial child's console lines, relayed to the host (0.8.9): OVF Tool
    # rewrites its "Disk progress: N%" and "Task progress: N%" lines in place
    # with a carriage return, and the child, whose output is a pipe, hands
    # every rewrite over as a line of its own, so a run scrolled a hundred
    # progress lines where uagdeploy.ps1 by hand shows one. A progress line
    # is written over the previous one; a progress run ends on its own line
    # (the last percentage stays readable, 0.8.11) and the next line follows
    # below it. Everything else is written as it comes. Nothing is dropped
    # from the transcript, which the child writes itself. 0.10.0: every line
    # passes through Protect-Text first, so a registered secret a package
    # echoes (the vCenter password of the launch copy inside a target, plain
    # or percent-encoded) reads ******** on this console, as it does in the
    # scrubbed transcript.
    # 0.10.1: the work of one line is Write-UagChildRelayText, shared with
    # the character relay of Invoke-UagChildProcess.
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)]$Line)
    begin { $state = New-UagChildRelayState }
    process { Write-UagChildRelayText -State $state -Text (Protect-Text ([string]$Line)) }
    end { Complete-UagChildRelay -State $state }
}

function New-UagChildRelayState {
    # The state of one child's relay (0.10.1): InProgress (a progress line
    # stands on the console without its line end), Shown (the masked text of
    # the current unfinished line already on the console, or $null), Pending
    # (the raw characters of the unfinished line) and SkipLf (the last chunk
    # ended in a CR, so a LF at the start of the next one ends nothing more).
    # Vt (0.10.1): the console takes the escape sequence
    # ESC[K (erase to the end of the line), so a line written again from its
    # start clears what the earlier, longer text left behind; without it the
    # rest is overwritten with blanks (Get-UagChildRelayClear).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new hashtable; nothing is changed')]
    param()
    $vt = $false
    try { $vt = (-not [Console]::IsOutputRedirected) -and [bool]$Host.UI.SupportsVirtualTerminal -and $env:TERM -ne 'dumb' } catch { $vt = $false }
    return @{ InProgress = $false; Shown = $null; Pending = ''; SkipLf = $false; Vt = $vt }
}

function Get-UagChildRelayHoldStart {
    # Where the part of an unfinished line held back from the console starts
    # (0.10.1): the relay writes an unfinished
    # line after a pause, and the child's output may pause in the middle of a
    # registered secret (OVF Tool's output reaches the pipe in blocks cut
    # anywhere). Held back is the longest tail of the raw text which is the
    # start of a registered secret (the rest of it may still come), and any
    # whole secret which runs across the cut, until nothing moves the cut
    # further. The part before the cut holds no start of a secret which could
    # still be completed, so its masked text is the start of the masked line
    # once the line ends. Returns the index of the cut (the text's length:
    # nothing held back).
    param([AllowEmptyString()][string]$Text)
    $cut = $Text.Length
    $secrets = @($script:SecretValues | Where-Object { $_ })
    if ($cut -eq 0 -or $secrets.Count -eq 0) { return $cut }
    $moved = $true
    while ($moved) {
        $moved = $false
        foreach ($sv in $secrets) {
            # A tail which is a proper start of this secret: the longest one first.
            for ($len = [math]::Min($sv.Length - 1, $Text.Length); $len -ge 1; $len--) {
                $at = $Text.Length - $len
                if ($at -ge $cut) { break }
                if ([string]::CompareOrdinal($Text, $at, $sv, 0, $len) -eq 0) { $cut = $at; $moved = $true; break }
            }
            # A whole secret which starts before the cut and ends behind it.
            $i = $Text.IndexOf($sv, [StringComparison]::Ordinal)
            while ($i -ge 0 -and $i -lt $cut) {
                if ($i + $sv.Length -gt $cut) { $cut = $i; $moved = $true; break }
                $i = $Text.IndexOf($sv, $i + 1, [StringComparison]::Ordinal)
            }
        }
    }
    return $cut
}

function Get-UagChildRelayClear {
    # What follows a line written again from its start after a carriage
    # return (0.10.1): the earlier text of the
    # line may be longer than the new one, and its tail would stay on the
    # console. ESC[K when the console takes it (the state's Vt); else as many
    # blanks as the earlier text was longer, and, when the cursor has to stay
    # at the end of the new text (-Partial: the rest of the line is added
    # behind it later), as many backspaces.
    param([Parameter(Mandatory)][hashtable]$State, [AllowEmptyString()][string]$Shown, [AllowEmptyString()][string]$Text, [switch]$Partial)
    if ($State.ContainsKey('Vt') -and $State.Vt) { return ([string][char]27 + '[K') }
    $d = $Shown.Length - $Text.Length
    if ($d -le 0) { return '' }
    $pad = ' ' * $d
    if ($Partial) { $pad += ([string][char]8) * $d }
    return $pad
}

function Write-UagChildRelayText {
    # One line of the child, masked by the caller, on the console (0.8.9 and
    # 0.8.11): a progress line of OVF Tool is written over the previous one
    # and a progress run ends on its own line. -Partial (0.10.1): the text is
    # the start of a line still unfinished (a prompt of the module waits on
    # the keyboard with no line end); it is written without a line end and
    # remembered, so the rest of the line is added behind it, never printed
    # twice. When the masked full line no longer starts with the text shown
    # (a secret registered while the line was open), the line is written
    # again from its start after a carriage return, and the rest of the
    # earlier text is cleared (Get-UagChildRelayClear, 0.10.1: a shorter
    # masked line had left the tail of the earlier text on the console).
    # 0.10.3: the console log (section A) is told the text comes from a child
    # ($script:UiLogRelay, set for the time of the writes): a line written
    # over itself is logged once, as it stood when it ended, and the echo of
    # a password typed at a prompt of the child is logged as (hidden).
    param([Parameter(Mandatory)][hashtable]$State, [AllowEmptyString()][string]$Text, [switch]$Partial)
    $cr = [string][char]13
    $isProgress = ($Text -match '^(Disk|Task) progress: \d+%')
    $relayWas = [bool]$script:UiLogRelay
    $script:UiLogRelay = $true
    try {
        if ($null -ne $State.Shown) {
            $shown = [string]$State.Shown
            if ($Text.StartsWith($shown, [StringComparison]::Ordinal)) {
                $add = $Text.Substring($shown.Length)
                if ($add) { Write-Host $add -NoNewline }
            } else { Write-Host ($cr + $Text + (Get-UagChildRelayClear -State $State -Shown $shown -Text $Text -Partial:($Partial -or $isProgress))) -NoNewline }
            if ($Partial) { $State.Shown = $Text; return }
            $State.Shown = $null
            if ($isProgress) { $State.InProgress = $true } else { Write-Host ''; $State.InProgress = $false }
            return
        }
        if ($isProgress) {
            Write-Host ($cr + $Text) -NoNewline
            $State.InProgress = $true
            if ($Partial) { $State.Shown = $Text }
            return
        }
        if ($State.InProgress) { Write-Host ''; $State.InProgress = $false }
        if ($Partial) { Write-Host $Text -NoNewline; $State.Shown = $Text; return }
        Write-Host $Text
    } finally { $script:UiLogRelay = $relayWas }
}

function Add-UagChildRelayChunk {
    # Characters read from the child's output, cut into lines the way the
    # line relay saw them (StreamReader.ReadLine: CR LF, LF or CR ends a
    # line; a CR LF split across two chunks ends one line). Each complete
    # line is masked and written; the rest waits in Pending.
    param([Parameter(Mandatory)][hashtable]$State, [AllowEmptyString()][string]$Chunk)
    $buf = [string]$State.Pending + $Chunk
    if ($State.SkipLf -and $buf.Length -gt 0) {
        if ($buf[0] -eq [char]10) { $buf = $buf.Substring(1) }
        $State.SkipLf = $false
    }
    $ends = [char[]]@([char]13, [char]10)
    while ($true) {
        $i = $buf.IndexOfAny($ends)
        if ($i -lt 0) { break }
        $line = $buf.Substring(0, $i)
        $take = 1
        if ($buf[$i] -eq [char]13) {
            if ($i + 1 -lt $buf.Length) { if ($buf[$i + 1] -eq [char]10) { $take = 2 } }
            else { $State.SkipLf = $true }
        }
        $buf = $buf.Substring($i + $take)
        Write-UagChildRelayText -State $State -Text (Protect-Text $line)
    }
    $State.Pending = $buf
}

function Write-UagChildRelayPending {
    # The unfinished line written as it stands (masked), when the child has
    # written nothing more for a while: a prompt of the module waiting on the
    # keyboard reaches the console before the answer is typed. 0.10.1: only the part before the cut of
    # Get-UagChildRelayHoldStart is written; a tail which may be the start
    # of a registered secret waits for the rest of the line, so no start of
    # a secret reaches the console. A prompt ('...: ') has no such tail and
    # is written whole, as before.
    param([Parameter(Mandatory)][hashtable]$State)
    if (-not $State.Pending) { return }
    $raw = [string]$State.Pending
    $cut = Get-UagChildRelayHoldStart -Text $raw
    if ($cut -le 0) { return }
    $show = Protect-Text $raw.Substring(0, $cut)
    if ($null -ne $State.Shown) {
        $shown = [string]$State.Shown
        # Nothing new, or a text which is no longer the start of the shown one: wait for the line end.
        if ($shown -ceq $show -or -not $show.StartsWith($shown, [StringComparison]::Ordinal)) { return }
    }
    Write-UagChildRelayText -State $State -Text $show -Partial
}

function Complete-UagChildRelay {
    # The end of a child's output: an unfinished line is written as a line,
    # and a progress run or a partial line ends on its own line. 0.10.1:
    # a tail of 4 characters or more which is the start of a registered
    # secret (a child stopped in the middle of writing one) reads ********.
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State.Pending) {
        $raw = [string]$State.Pending
        $cut = Get-UagChildRelayHoldStart -Text $raw
        $tail = $raw.Substring($cut)
        $last = (Protect-Text $raw.Substring(0, $cut)) + $(if ($tail.Length -ge 4) { '********' } else { Protect-Text $tail })
        Write-UagChildRelayText -State $State -Text $last
        $State.Pending = ''
    }
    if ($null -ne $State.Shown) { Write-Host ''; $State.Shown = $null; $State.InProgress = $false }
    elseif ($State.InProgress) { Write-Host ''; $State.InProgress = $false }
}

function Invoke-UagChildProcess {
    # The serial child, started as a process of its own (0.10.1). Before, the child ran as '& pwsh ... | Write-UagChildOutput':
    # PowerShell hands such output over in whole lines, and a prompt of the
    # module (the SNMP community name, a PFX password, an OIDC secret) ends
    # with no line end while it waits on the keyboard, so the operator saw
    # the question only after typing the answer blind. Here only the output
    # is redirected: the standard input stays the operator's keyboard and
    # the error output goes to this console as it is, as before. The output
    # is read in chunks: complete lines go through the relay of 0.8.9
    # (progress lines rewritten, every line masked); an unfinished line is
    # written as it stands once nothing more came for -IdleMilliseconds,
    # and the rest of it is added behind it later. The environment is this
    # process's (the UAG_* variables set by Set-UagChildEnvironment); the
    # output is decoded with the console's output encoding, as PowerShell
    # decodes a native command. Returns the exit code.
    param([Parameter(Mandatory)][string]$FilePath, [Parameter(Mandatory)][string[]]$ArgumentList, [Parameter(Mandatory)][string]$WorkingDirectory,
          [int]$IdleMilliseconds = 250)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    foreach ($a in $ArgumentList) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $false
    $psi.RedirectStandardInput = $false
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.StandardOutputEncoding = [Console]::OutputEncoding
    $proc = [System.Diagnostics.Process]::Start($psi)
    $state = New-UagChildRelayState
    try {
        $reader = $proc.StandardOutput
        $buf = [char[]]::new(4096)
        $task = $reader.ReadAsync($buf, 0, $buf.Length)
        while ($true) {
            if ($task.Wait($IdleMilliseconds)) {
                $n = $task.Result
                if ($n -le 0) { break }
                Add-UagChildRelayChunk -State $state -Chunk ([string]::new($buf, 0, $n))
                $task = $reader.ReadAsync($buf, 0, $buf.Length)
            } else { Write-UagChildRelayPending -State $state }
        }
        Complete-UagChildRelay -State $state
        $proc.WaitForExit()
        return [int]$proc.ExitCode
    } finally {
        # 0.10.1: a child still running when
        # this function is left early (an exception in the relay, Ctrl+C) is
        # ended with its whole tree (the package script and OVF Tool), before
        # the caller clears the environment and deletes the launch copy; the
        # old pipeline call ended the native command the same way.
        try {
            if (-not $proc.HasExited) {
                $proc.Kill($true)
                $null = $proc.WaitForExit(5000)
            }
        } catch { $null = $_ }
        $proc.Dispose()
    }
}

function Get-UagLaunchSource {
    # The INI one child deploys from (0.10.0): the plan's prepared INI,
    # written to the run folder here when the apply has not written it yet
    # (Save-UagPreparedIni; -Dir is the row's deploy/<Name>/ folder, two
    # levels below the run folder), else the administrator's INI. The launch
    # copy with the vCenter password is made from this file.
    #
    # 0.11.7: OVF Tool never
    # receives a VM name or a VM folder no check of the run judged. A plan
    # with a preparation (changed, or reused on a resume) whose prepared
    # file is gone throws (Get-UagPlanIniPath would fall back on the
    # administrator's INI); so does a source whose [General] name or
    # [General] folder, read with the module's reader, differ from Plan.Ini,
    # the INI the checks of the run judged. Every launch path handles the
    # throw: nothing starts, and in place the restore puts the old VM back.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [string]$Dir)
    $prep = Get-UagProp $Plan 'Prepared'
    if ($null -ne $prep -and $prep.Changed -and -not $prep.Reused -and -not [string](Get-UagProp $Plan 'PreparedPath')) {
        $runDir = if ($Context.ContainsKey('RunDir') -and $Context.RunDir) { [string]$Context.RunDir } elseif ($Dir) { Split-Path -Parent (Split-Path -Parent $Dir) } else { '' }
        if (-not $runDir) { throw "the prepared INI of $($Plan.Name) has no run folder to be written to" }
        $null = Save-UagPreparedIni -Plan $Plan -RunDir $runDir
    }
    if ($null -ne $prep -and ($prep.Changed -or $prep.Reused)) {
        $pp = [string](Get-UagProp $Plan 'PreparedPath')
        if (-not $pp) { $pp = [string](Get-UagProp $prep 'PreparedPath') }
        if (-not $pp -or -not (Test-Path -LiteralPath $pp -PathType Leaf)) {
            throw "the prepared INI of $($Plan.Name) is missing$(if ($pp) { " ($pp)" }): the child would deploy from another INI than the one the checks of this run judged, so nothing is launched. -Resume prepares the row again"
        }
    }
    $path = Get-UagPlanIniPath -Plan $Plan
    $planIni = Get-UagProp $Plan 'Ini'
    if ($null -ne $planIni) {
        $src = ConvertFrom-UagDeployIni $path
        foreach ($k in 'name', 'folder') {
            $want = [string](Get-UagSectionValue -Ini $planIni -Section 'General' -Key $k)
            $have = [string](Get-UagSectionValue -Ini $src -Section 'General' -Key $k)
            if ($want -cne $have) {
                $show = { param([string]$v) if ($v) { "'$v'" } else { 'none' } }
                throw "the INI the child would deploy from ($path) names [General] $k $(& $show $have), and the checks of this run judged $(& $show $want): it changed after the plan was made, so nothing is launched. Run the dry run again, or -Resume"
            }
        }
        # 0.11.7: the folder OVF Tool lands in is [General] folder under the
        # datacenter of [General] target, so the vCenter and the datacenter of the target are compared
        # too (host and port, the datacenter and the folders above it; never the user or a password,
        # and the values of the target are never printed).
        $tw = [string](Get-UagSectionValue -Ini $planIni -Section 'General' -Key 'target')
        $th = [string](Get-UagSectionValue -Ini $src -Section 'General' -Key 'target')
        if ($tw -cne $th) {
            $where = {
                param([string]$t)
                $ti = Get-UagTargetInfo -Target $t
                if ($null -eq $ti) { return "?$t" }
                $dc = Get-UagTargetDatacenter -Path ([string]$ti.Path)
                return "$(([string]$ti.HostName).ToLowerInvariant()):$([int]$ti.Port)|$(@(@($dc.Folders) + @([string]$dc.Datacenter)) -join '/')|$([string]$dc.Problem)"
            }
            $a = & $where $tw; $b = & $where $th
            if ($a -cne $b) {
                $wi = Get-UagTargetInfo -Target $tw
                $judged = if ($null -ne $wi) { $wd = Get-UagTargetDatacenter -Path ([string]$wi.Path); "vCenter $($wi.HostName):$($wi.Port)$(if ($wd.Datacenter) { ", datacenter '$($wd.Datacenter)'" })" } else { 'another target' }
                throw "the INI the child would deploy from ($path) names another vCenter or datacenter in [General] target than the checks of this run judged ($judged): it changed after the plan was made, so nothing is launched. Run the dry run again, or -Resume"
            }
        }
    }
    return $path
}

function Save-UagChildLaunchRecord {
    # The row's child record before and around a launch (0.10.1): pid, startedAt, timedOut and launchIni, the path of
    # the launch copy. Write-UagLaunchIni puts the copy into a private folder
    # under the system's temporary folder when the run folder cannot be
    # restricted (every UNC -OutputRoot), where the copy of an interrupted run
    # was found by nothing; with its path in the state, Clear-UagStaleLaunchCopy
    # (Deploy) and Resolve-UagInterruptedChild (Cycle) delete it on a resume.
    # 0.11.6: the record also holds vmName, the
    # VM name of the plan being launched, so a resume knows which VM its run
    # launched for the row and refuses a name changed since
    # (Get-UagLaunchedVmName, Get-UagLaunchedNameProblem).
    # -New starts the record of a new launch (pid 0, startedAt now); else the
    # record the row holds is kept and only the values given change (the
    # cycle writes its own record before calling the launcher). Nothing
    # without a run folder or a row (a test calling a launcher alone). A
    # failed write is a warning: the launch goes on, the copy is deleted when
    # the child ends.
    param([string]$RunDir, [Parameter(Mandatory)]$Plan, [string]$LaunchIni, [int]$ProcessId = -1, [switch]$New)
    $row = Get-UagProp $Plan 'Row'
    if (-not $RunDir -or $null -eq $row) { return }
    try {
        $child = @{ pid = 0; startedAt = (Get-Date).ToString('o'); timedOut = $false; launchIni = ''; vmName = [string]$Plan.VmName }
        if (-not $New) {
            $st = Get-UagState -RunDir $RunDir -Name $Plan.Name
            $old = if ($st) { Get-UagProp $st 'child' } else { $null }
            if ($null -ne $old) { foreach ($k in 'pid', 'startedAt', 'timedOut', 'launchIni') { if ($old.PSObject.Properties[$k] -and $null -ne $old.$k) { $child[$k] = $old.$k } } }
        }
        if ($PSBoundParameters.ContainsKey('LaunchIni')) { $child.launchIni = $LaunchIni }
        if ($ProcessId -ge 0) { $child.pid = $ProcessId }
        $null = Write-UagState -RunDir $RunDir -Row $row -Extra @{ child = $child }
    } catch { Write-RowWarning "$($Plan.Name): the child record could not be written to the state ($($_.Exception.Message)); a launch copy of this launch is deleted when its child ends" }
}

function Clear-UagStoppedChildFiles {
    # What a child ended with its run leaves behind (0.11.22: Ctrl+C, or an
    # exception, while the child runs in this console). The verdict of the
    # child is never reached then, and it is the verdict which scrubs the
    # transcript and the package log and deletes the <name>.cfg with the
    # settings and their passwords. Called in the finally of
    # Invoke-UagDeployChild: it returns nothing, since an object written to
    # the output of a run being stopped would end the finally there. The
    # files which could not be cleaned are named (paths only).
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [string]$Dir, [string]$Transcript, [string]$SafeVm)
    try {
        $v = Get-UagChildVerdict -ExitCode 1 -TranscriptPath $Transcript -VmName $Plan.VmName -DeployDir $Context.DeployDir -RunDir $Dir -SafeVm $SafeVm
        $cfgLeft = [string]$v.CfgNote -like 'COULD NOT DELETE*'
        Write-UiBlank
        Write-UiWarn "    [stopped] $($Plan.VmName): its child was ended with the run; look for a half-made VM of this name in vCenter"
        if ($cfgLeft) { Write-UiWarn "    $($v.CfgNote)" }
        else { Write-UiNote "    its transcript and the package log are scrubbed of passwords$(if ($v.CfgNote) { ', and the .cfg of the package is deleted' })" }
    } catch {
        try {
            $cfg = Join-Path (Get-UagOmnissaDir) "$($Plan.VmName).cfg"
            Write-UiWarn "    [stopped] $($Plan.VmName): its child was ended with the run, and its files could not be cleaned: $($_.Exception.Message). By hand: scrub $Transcript and $(Join-Path $Context.DeployDir "log-$($Plan.VmName).txt") of passwords, delete $cfg"
        } catch { $null = $_ }
    }
}

function Invoke-UagDeployChild {
    # The serial child of one plan: a launch copy with the vCenter password
    # inside target= when the credential is in hand (deleted the moment the
    # child ends), every secret through an environment variable (the
    # module's -rootPwd, -adminPwd and -aw*Pwd parameters; -ceipEnabled false
    # named), pwsh in the package folder under a transcript, the
    # anchored verdict, the ovftool log copied and scrubbed,
    # <name>.cfg deleted. 0.10.0: the child reads the plan's
    # prepared INI when the preparation changed the administrator's
    # (Get-UagLaunchSource; the file is written here when the apply has not
    # written it yet), and the call ends with -noSSLVerify when the context
    # says so (NoSslVerify). Returns Ok, Why, Transcript, OvfToolLog,
    # CfgNote, ExitCode and Minutes.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Dir)
    # 0.10.4: never a child with an empty password, and no launch copy written for one (Get-UagChildSecretGap).
    $gap = Get-UagChildSecretGap -Plan $Plan -Context $Context
    if ($gap) { throw $gap }
    $null = [IO.Directory]::CreateDirectory($Dir)
    $safeVm = ConvertTo-UagFileToken -Value $Plan.VmName
    $transcript = Join-Path $Dir "$safeVm.transcript.txt"
    $started = Get-Date
    $launchIni = $null; $code = 1
    $begun = $false; $ended = $false
    Write-UagOmnissaDirWarning
    try {
        $iniPath = Get-UagLaunchSource -Plan $Plan -Context $Context -Dir $Dir
        # The vCenter password of the launch copy is the one of the host in this plan's target (Get-UagLaunchCredential).
        $launchCred = Get-UagLaunchCredential -Plan $Plan -Context $Context
        if ($launchCred) {
            $launchIni = Write-UagLaunchIni -Path $iniPath -Credential $launchCred -OutDir $Dir -SafeVm $safeVm
            # 0.10.1: the copy's path in the row's state before the launch (Save-UagChildLaunchRecord).
            Save-UagChildLaunchRecord -RunDir $(if ($Context.ContainsKey('RunDir')) { [string]$Context.RunDir } else { '' }) -Plan $Plan -LaunchIni $launchIni
        }
        Set-UagChildEnvironment -Plan $Plan -Context $Context -IniPath $(if ($launchIni) { $launchIni } else { $iniPath }) -TranscriptPath $transcript
        $sw = Get-UagChildSwitches -Plan $Plan -Context $Context
        $argList = Get-UagChildArguments -UemKinds @($Plan.UemKinds) -NoSslVerify:$sw.NoSslVerify -NewAdminUserPwd:$sw.NewAdminUserPwd
        # The child's console lines go to the host through the relay, never
        # into this function's output (the verdict object is the only output).
        # 0.10.1: a process of its own in the package folder, its output
        # relayed by character so a prompt shows before its answer is typed.
        $begun = $true
        $code = Invoke-UagChildProcess -FilePath $Context.PwshExe -ArgumentList $argList -WorkingDirectory $Context.DeployDir
        $ended = $true
    } finally {
        Clear-UagChildEnvironment
        if ($launchIni) { Remove-UagLaunchIni -Path $launchIni }
        # 0.11.22: stopped while the child ran; the verdict below is not reached.
        if ($begun -and -not $ended) { Clear-UagStoppedChildFiles -Plan $Plan -Context $Context -Dir $Dir -Transcript $transcript -SafeVm $safeVm }
    }
    $verdict = Get-UagChildVerdict -ExitCode $code -TranscriptPath $transcript -VmName $Plan.VmName -DeployDir $Context.DeployDir -RunDir $Dir -SafeVm $safeVm
    return [pscustomobject]@{ Ok = $verdict.Ok; Why = $verdict.Why; Transcript = $transcript; OvfToolLog = $verdict.OvfToolLog; CfgNote = $verdict.CfgNote
                              ExitCode = $code; Minutes = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalMinutes, 1) }
}

function Get-UagChildWindowTitle {
    # The title of a child's own window: the VM and the INI, and where the
    # module's prompts are answered. Never a secret.
    param([Parameter(Mandatory)]$Plan)
    return "uagdeploy $($Plan.VmName) ($($Plan.Label)): answer this window's prompts here"
}

function Start-UagChildWindow {
    # One uagdeploy child in its own window (Windows; 0.9.0, shared by Deploy
    # and the cycle's block loop): the launch copy with the vCenter password
    # inside target= when the credential is in hand and ovftool is not left
    # to ask (never under -OvfToolPrompts, as Invoke-UagDeployChild does), the
    # eight UAG_* variables set around Start-Process only and cleared in the
    # same finally (the child inherits a snapshot), the window named by
    # -WindowTitle. The caller prints the console line. Returns the job
    # record: Plan, Proc, Transcript, SafeVm, Dir, Started, TimedOut,
    # LaunchIni. Throws when the child could not start (or the launch was not
    # confirmed); the launch copy is deleted on the way out.
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [string]$WindowTitle)
    if (-not $PSCmdlet.ShouldProcess("VM '$($Plan.VmName)' from $($Plan.Label)", 'start uagdeploy.ps1 in its own window')) { throw 'launch not confirmed' }
    # 0.10.4: never a child with an empty password, and no launch copy written for one (Get-UagChildSecretGap).
    $gap = Get-UagChildSecretGap -Plan $Plan -Context $Context
    if ($gap) { throw $gap }
    $dir = Join-Path (Join-Path $Context.RunDir 'deploy') (ConvertTo-UagFileToken -Value $Plan.Name)
    $null = [IO.Directory]::CreateDirectory($dir)
    $safeVm = ConvertTo-UagFileToken -Value $Plan.VmName
    $transcript = Join-Path $dir "$safeVm.transcript.txt"
    $started = Get-Date; $launchIni = $null; $proc = $null
    try {
        # 0.10.0: the plan's prepared INI when there is one, and -noSSLVerify from the context.
        $iniPath = Get-UagLaunchSource -Plan $Plan -Context $Context -Dir $dir
        # The vCenter password of the launch copy is the one of the host in this plan's target (Get-UagLaunchCredential).
        $launchCred = Get-UagLaunchCredential -Plan $Plan -Context $Context
        if ($launchCred) {
            $launchIni = Write-UagLaunchIni -Path $iniPath -Credential $launchCred -OutDir $dir -SafeVm $safeVm
            # 0.10.1: the copy's path in the row's state before the launch (Save-UagChildLaunchRecord).
            Save-UagChildLaunchRecord -RunDir ([string]$Context.RunDir) -Plan $Plan -LaunchIni $launchIni
        }
        # 0.10.1: the transcript path and the title travel in the environment, never in the command.
        Set-UagChildEnvironment -Plan $Plan -Context $Context -IniPath $(if ($launchIni) { $launchIni } else { $iniPath }) -TranscriptPath $transcript -WindowTitle $WindowTitle
        $sw = Get-UagChildSwitches -Plan $Plan -Context $Context
        $argList = Get-UagChildArguments -UemKinds @($Plan.UemKinds) -Titled:([bool]$WindowTitle) -NoSslVerify:$sw.NoSslVerify -NewAdminUserPwd:$sw.NewAdminUserPwd
        $proc = Start-Process -FilePath $Context.PwshExe -ArgumentList $argList -WorkingDirectory $Context.DeployDir -PassThru
        $null = $proc.Handle   # the handle keeps ExitCode and ExitTime readable after the exit
    } catch {
        if ($launchIni) { Remove-UagLaunchIni -Path $launchIni }
        throw
    } finally { Clear-UagChildEnvironment }
    return [pscustomobject]@{ Plan = $Plan; Proc = $proc; Transcript = $transcript; SafeVm = $safeVm; Dir = $dir; Started = $started; TimedOut = $false; LaunchIni = $launchIni }
}

function Receive-UagChildJob {
    # An exited child (HasExited true): the launch copy deleted at once, the
    # anchored verdict, the minutes from the process's exit time
    # (readable because the parent holds the handle). Returns the record
    # Save-UagChildRecord reads: Plan, Ok, Why, Transcript, OvfToolLog,
    # CfgNote, Minutes, TimedOut ($false), ExitCode.
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][hashtable]$Context)
    if ($Job.LaunchIni) { Remove-UagLaunchIni -Path $Job.LaunchIni; $Job.LaunchIni = $null }
    $code = [int]$Job.Proc.ExitCode
    $ended = Get-Date
    try { $ended = [datetime]$Job.Proc.ExitTime } catch { $null = $_ }
    $verdict = Get-UagChildVerdict -ExitCode $code -TranscriptPath $Job.Transcript -VmName $Job.Plan.VmName -DeployDir $Context.DeployDir -RunDir $Job.Dir -SafeVm $Job.SafeVm
    return [pscustomobject]@{ Plan = $Job.Plan; Ok = $verdict.Ok; Why = $verdict.Why; Transcript = $Job.Transcript; OvfToolLog = $verdict.OvfToolLog; CfgNote = $verdict.CfgNote
                              Minutes = [math]::Round(($ended.ToUniversalTime() - $Job.Started.ToUniversalTime()).TotalMinutes, 1); TimedOut = $false; ExitCode = $code }
}

function Test-UagChildTimedOut {
    # Whether a running child is older than -ChildTimeoutMinutes.
    param([Parameter(Mandatory)]$Job, [int]$TimeoutMinutes)
    return [bool](((Get-Date).ToUniversalTime() - $Job.Started.ToUniversalTime()).TotalMinutes -gt $TimeoutMinutes)
}

function Get-UagChildTimedOutRecord {
    # The record of a child left running after -ChildTimeoutMinutes, in the
    # shape Save-UagChildRecord reads (TimedOut $true, no exit code).
    param([Parameter(Mandatory)]$Job, [int]$TimeoutMinutes)
    return [pscustomobject]@{ Plan = $Job.Plan; Ok = $false; Why = "still running after $TimeoutMinutes min (pid $($Job.Proc.Id)); left running"; Transcript = $Job.Transcript
                              OvfToolLog = ''; CfgNote = ''; Minutes = [math]::Round(((Get-Date).ToUniversalTime() - $Job.Started.ToUniversalTime()).TotalMinutes, 1); TimedOut = $true; ExitCode = $null }
}

function Get-UagLiveChildWarning {
    # The warning for a child still running when its loop ends: the files to
    # scrub by hand when it has ended (its transcript, the package log, the
    # .cfg) and, when a launch copy exists, where the vCenter password still
    # sits until the child ends (never the password itself). One line, for
    # the error log; the console shows the same warning as a block
    # (Get-UagLiveChildLines, Write-UagLiveChildWarning). -ResumeJudges (a
    # cycle): the line says what a resume does with these files before the
    # list for a run never resumed.
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][hashtable]$Context, [switch]$ResumeJudges)
    $pkgLog = Join-Path $Context.DeployDir "log-$($Job.Plan.VmName).txt"
    $cfg = Join-Path (Get-UagOmnissaDir) "$($Job.Plan.VmName).cfg"
    $launch = [string](Get-UagProp $Job 'LaunchIni')
    # 0.10.1: the text names what a resume does in both modes (Clear-UagStaleLaunchCopy in Deploy, Resolve-UagInterruptedChild in Cycle) and the way out without one.
    # 0.10.1: the sentence holds for a copy in a private temporary folder too, since both read the
    # copy's path from the row's state (Save-UagChildLaunchRecord); the resume runs on the computer of the copy and the child.
    $hasCopy = [bool]($launch -and (Test-Path -LiteralPath $launch -PathType Leaf))
    if ($ResumeJudges) {
        # 0.10.3: the line of a cycle had read as work for the operator before a resume ('when it
        # ends, scrub ... and delete ...; then -Resume judges the row'). It says first what the
        # resume does, as the code does it (Resolve-UagInterruptedChild deletes the launch copy;
        # Get-UagChildVerdict -ExitUnknown scrubs the transcript and the package log and deletes the
        # .cfg), then the list for a run nobody resumes, as the console block does
        # (Get-UagLiveChildLines). Each file is named once.
        return "$($Job.Plan.VmName) (pid $($Job.Proc.Id)) is still running in its own window. A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript $($Job.Transcript) and the package log $pkgLog of passwords and deletes the .cfg $cfg$(if ($hasCopy) { " and the launch copy $launch, which holds the vCenter password until the child ends" }). Without a resume, by hand, once the window has ended: scrub the transcript and the package log of passwords, delete the .cfg$(if ($hasCopy) { ' and the launch copy' })."
    }
    $copy = if ($hasCopy) { "; its launch copy $launch holds the vCenter password until the child ends (a -Resume of this run on this computer deletes it once the child has ended; without a resume, delete it by hand)" } else { '' }
    return "$($Job.Plan.VmName) (pid $($Job.Proc.Id)) is still running: when it ends, scrub $($Job.Transcript) and $pkgLog of passwords and delete $cfg$copy"
}

function Get-UagLiveChildLines {
    # The warning of Get-UagLiveChildWarning as a block for the console: one
    # heading line, what a -Resume of this run does with the child, then one
    # bullet per file to see to by hand, the verb in a left column, each
    # path on a line of its own, never wrapped. Returns the lines as laid
    # out (no color, no secret: paths only).
    #
    # What a resume does is said as the code does it. Cycle (-ResumeJudges):
    # once the window has ended, Resolve-UagInterruptedChild deletes the
    # launch copy and judges the row from its transcript with
    # Get-UagChildVerdict -ExitUnknown, which scrubs the transcript and the
    # package log of passwords and deletes the .cfg, on the computer of the
    # child only; the list is for a run never resumed. Deploy: a resume
    # deletes the launch copy once the child has ended
    # (Clear-UagStaleLaunchCopy) and judges no child, so the scrub of the
    # transcript and the package log and the .cfg stay with the operator.
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][hashtable]$Context, [switch]$ResumeJudges, [int]$Width = 0)
    if ($Width -le 0) { $Width = $script:UiWidth }
    $pkgLog = Join-Path $Context.DeployDir "log-$($Job.Plan.VmName).txt"
    $cfg = Join-Path (Get-UagOmnissaDir) "$($Job.Plan.VmName).cfg"
    $launch = [string](Get-UagProp $Job 'LaunchIni')
    $hasCopy = [bool]($launch -and (Test-Path -LiteralPath $launch -PathType Leaf))
    $items = [System.Collections.Generic.List[object]]::new()
    $items.Add([pscustomobject]@{ Verb = 'scrub of passwords'; What = 'the transcript'; Path = [string]$Job.Transcript })
    $items.Add([pscustomobject]@{ Verb = 'scrub of passwords'; What = 'the package log'; Path = $pkgLog })
    $items.Add([pscustomobject]@{ Verb = 'delete'; What = 'the .cfg (it holds the settings JSON with secrets)'; Path = $cfg })
    if ($hasCopy) { $items.Add([pscustomobject]@{ Verb = 'delete'; What = 'the launch copy (it holds the vCenter password until the child ends)'; Path = $launch }) }
    if ($ResumeJudges) {
        $resume = "A -Resume of this run on this computer, once the window has ended, judges the row, scrubs the transcript and the package log of passwords and deletes the .cfg$(if ($hasCopy) { ' and the launch copy' })."
        $byHand = 'Without a resume, by hand, once the window has ended:'
    } else {
        $resume = if ($hasCopy) { 'A -Resume of this run on this computer deletes the launch copy once the child has ended. It judges no child and scrubs none of these files.' }
                  else { 'A -Resume of this run judges no child and scrubs none of these files.' }
        $byHand = 'By hand, once the window has ended:'
    }
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add("  [warn] $($Job.Plan.VmName) (pid $($Job.Proc.Id)) is still running in its own window")
    foreach ($l in (Get-WrappedLines -Text $resume -Width $Width -Indent '    ')) { $out.Add($l) }
    $out.Add("    $byHand")
    $verbWidth = 0
    foreach ($it in $items) { if ($it.Verb.Length -gt $verbWidth) { $verbWidth = $it.Verb.Length } }
    foreach ($it in $items) {
        $head = '    - ' + $it.Verb.PadRight($verbWidth) + '  '
        $pad = ' ' * $head.Length
        $what = @(Get-WrappedLines -Text $it.What -Width $Width -Indent $pad)
        for ($i = 0; $i -lt $what.Count; $i++) { if ($i -eq 0) { $out.Add($head + $what[0].Substring($pad.Length)) } else { $out.Add($what[$i]) } }
        $out.Add('        ' + $it.Path)
    }
    return @($out)
}

function Write-UagLiveChildWarning {
    # The warning for a child still running when its loop ends, written as
    # Write-RowWarning writes a warning: the one line of
    # Get-UagLiveChildWarning to the error log, and on the console, in
    # yellow, the block of Get-UagLiveChildLines (every line through the
    # mask, as before).
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][hashtable]$Context, [switch]$ResumeJudges)
    Write-UiBlank
    foreach ($l in (Get-UagLiveChildLines -Job $Job -Context $Context -ResumeJudges:$ResumeJudges)) { Write-UiLine -Color $script:ui.Notice -Text (Protect-Text $l) }
    Write-ErrorEntry -Message ('[warn] ' + (Get-UagLiveChildWarning -Job $Job -Context $Context -ResumeJudges:$ResumeJudges)) -Stage 'validation' -Quiet
}

function Invoke-UagDeployResumeKeptCheck {
    # 0.11.7: a resume of -Mode Deploy takes a row whose child belonged to a
    # stopped process for a row not started, and main rewrites its record
    # nameSeen before its launch, so the check after the earlier child
    # (Test-UagKeptVms) would never run. So, before the rewrite, each such row
    # whose child record shows a launch (a record, not the record of a launch
    # which could not start) and whose step untouched is not newer than the
    # start of this child has its kept VMs read by their ids, as the cycle
    # does in Resolve-UagInterruptedChild. A kept VM gone, changed or not
    # readable writes the step untouched failed and sets
    # $script:UagLaunchStop: no launch of this process takes place, and
    # every later process judges each name on the whole vCenter. Returns the
    # result rows (the step untouched of each row read).
    #
    # 0.11.7: the earlier child
    # may still run (Test-UagEarlierChildRuns: its pid, else its transcript
    # still being written). Then its kept VMs are not read
    # (Test-UagKeptVms -ChildRunning: the step untouched skipped, so the
    # per-folder rule closes for the run folder), and the row is named in
    # $script:UagEarlierChildRuns with the line to print: main writes no
    # record nameSeen for it and Invoke-UagDeployMode launches nothing for it
    # in this process, kept VMs or not (a second child under the name would
    # meet the first one's VM with --overwrite). This test comes first, so a
    # step untouched written by an earlier resume never hides a live child.
    # -Plans is every row of the run (main), a row whose deploy step reads ok
    # included, since a kill between the record of its child and the check
    # after it leaves the check undone.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [pscredential]$VcCred)
    $rows = [System.Collections.Generic.List[object]]::new()
    $script:UagEarlierChildRuns = @{}
    foreach ($p in @($Plans | Where-Object { $null -ne $_ })) {
        $st = Get-UagState -RunDir $RunDir -Name ([string]$p.Name)
        if ($null -eq $st) { continue }
        $child = Get-UagProp $st 'child'
        if ($null -eq $child -or (Test-UagChildNotStarted -State $st)) { continue }
        $seen = Get-UagNameSeenRecord -State $st -Plan $p
        # 0.11.7: a row whose deploy step reads ok is read too, when
        # no step untouched is newer than its child (a kill between Save-UagChildRecord and Test-UagKeptVms); its
        # child has ended, so only a row still to deploy is asked whether its earlier child runs.
        $runs = if (Test-UagStepOk -State $st -Step 'deploy') { '' } else { Test-UagEarlierChildRuns -Plan $p -State $st -RunDir $RunDir }
        if ($runs) {
            $script:UagEarlierChildRuns[[string]$p.Name] = Get-UagEarlierChildLine -Plan $p -Runs $runs
            $kr = Test-UagKeptVms -Plan $p -Context @{ RunDir = $RunDir; VcCred = $VcCred } -State $st -ChildRunning -RunningWhy "the child an earlier process started for this row $runs"
            if ($null -ne $kr) { $rows.Add($kr) }
            continue
        }
        if ($null -eq $seen -or @(@($seen.Kept) | Where-Object { $_ }).Count -eq 0) { continue }
        $un = Get-UagProp (Get-UagProp $st 'steps') 'untouched'
        $startedAt = ConvertTo-UagStateTime -Value (Get-UagProp $child 'startedAt')
        $readAt = ConvertTo-UagStateTime -Value (Get-UagProp $un 'at')
        if ($startedAt -ne [datetime]::MinValue -and $readAt -ne [datetime]::MinValue -and $readAt.ToUniversalTime() -ge $startedAt.ToUniversalTime()) { continue }
        $kr = Test-UagKeptVms -Plan $p -Context @{ RunDir = $RunDir; VcCred = $VcCred } -State $st
        if ($null -ne $kr) { $rows.Add($kr) }
    }
    return @($rows)
}

# The rows of a resumed Deploy whose earlier child may still run (Invoke-UagDeployResumeKeptCheck): name -> line.
$script:UagEarlierChildRuns = @{}

function Get-UagEarlierChildLine {
    # The line of a row whose earlier child may still run, for $script:UagEarlierChildRuns.
    # -Runs: the words of Test-UagEarlierChildRuns. Pure.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Runs)
    return "$($Plan.VmName): the child an earlier process started for this row $Runs, so nothing is launched for this row in this process; -Resume again once it has ended"
}

function Register-UagEarlierChildRuns {
    # A resume of -Mode Deploy under -NoVCenterCheck: Invoke-UagDeployResumeKeptCheck is
    # not called there (it reads VMs in vCenter), so an earlier child still
    # running was not seen and a second child under its name was launched.
    # The same test of the earlier child with no vCenter call: each row still
    # to deploy whose child record shows a launch (not the record of a launch
    # which could not start) and whose child still runs, or may (its pid,
    # else its transcript still being written: Test-UagEarlierChildRuns), is
    # named in $script:UagEarlierChildRuns with the line of
    # Invoke-UagDeployResumeKeptCheck, so Invoke-UagDeployMode launches
    # nothing for it in this process. Returns nothing.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir)
    $script:UagEarlierChildRuns = @{}
    foreach ($p in @($Plans | Where-Object { $null -ne $_ })) {
        $st = Get-UagState -RunDir $RunDir -Name ([string]$p.Name)
        if ($null -eq $st -or $null -eq (Get-UagProp $st 'child') -or (Test-UagChildNotStarted -State $st)) { continue }
        if (Test-UagStepOk -State $st -Step 'deploy') { continue }
        $runs = Test-UagEarlierChildRuns -Plan $p -State $st -RunDir $RunDir
        if ($runs) { $script:UagEarlierChildRuns[[string]$p.Name] = Get-UagEarlierChildLine -Plan $p -Runs $runs }
    }
}

function Test-UagEarlierChildRuns {
    # Whether the child an earlier process of the run folder launched for a
    # row may still run,
    # by the evidence rules of Clear-UagStaleLaunchCopy: the pid of the child
    # record with its start (Test-UagChildProcessAlive), else, with no pid,
    # its transcript still being written (Test-UagTranscriptOpen) under the
    # VM name the launch recorded. Returns '' when it has ended, else the
    # words for a line ('still runs (pid N)' or 'may still run (its
    # transcript is still being written)').
    param([Parameter(Mandatory)]$Plan, $State, [Parameter(Mandatory)][string]$RunDir)
    $child = Get-UagProp $State 'child'
    if ($null -eq $child) { return '' }
    $procId = 0
    try { $procId = [int](Get-UagProp $child 'pid') } catch { $procId = 0 }
    if (Test-UagChildProcessAlive -ProcessId $procId -StartedAt (Get-UagProp $child 'startedAt')) { return "still runs (pid $procId)" }
    if ($procId -gt 0) { return '' }
    $vm = [string](Get-UagProp $child 'vmName'); if (-not $vm) { $vm = [string]$Plan.VmName }
    $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value ([string]$Plan.Name))
    $tr = Join-Path $dir "$(ConvertTo-UagFileToken -Value $vm).transcript.txt"
    if ((Test-UagTranscriptOpen -Path $tr).Open) { return 'may still run (its transcript is still being written)' }
    return ''
}

function Clear-UagStaleLaunchCopy {
    # The launch copies an earlier, interrupted run of this run folder left
    # behind (0.10.1), deleted at the start of a Deploy
    # run: deploy/<Name>/<vm>.launch.ini of each plan holds the vCenter
    # password until its child ends. The evidence rules of the cycle
    # (Resolve-UagInterruptedChild): a copy whose child may still run is
    # kept, a child judged by its pid (the state's child record, else the
    # last 'START window pid=' line of the row in run.log, started within
    # 60 s of the copy's write) and, without a live pid, by its transcript
    # (still being written: no end marker and a write within the last
    # $script:UagTranscriptOpenMinutes). Every other copy is deleted. 0.10.1: the copy the state's child record names
    # (launchIni: a private folder under the system's temporary folder when
    # the run folder could not be restricted) is judged the same way; such a
    # copy on another computer is not seen. Returns one line per copy found
    # (no secret: paths only).
    param([Parameter(Mandatory)][string]$RunDir, [AllowEmptyCollection()][object[]]$Plans = @())
    $out = [System.Collections.Generic.List[string]]::new()
    $logPath = Join-Path $RunDir 'run.log'
    $log = ''
    if (Test-Path -LiteralPath $logPath -PathType Leaf) { try { $log = [IO.File]::ReadAllText($logPath) } catch { $log = '' } }
    foreach ($p in @($Plans)) {
        if ($null -eq $p -or -not [string]$p.VmName) { continue }
        $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value ([string]$p.Name))
        $safeVm = ConvertTo-UagFileToken -Value ([string]$p.VmName)
        $st = Get-UagState -RunDir $RunDir -Name ([string]$p.Name)
        $child = if ($st) { Get-UagProp $st 'child' } else { $null }
        $copies = [System.Collections.Generic.List[string]]::new()
        $copies.Add((Join-Path $dir "$safeVm.launch.ini"))
        $recorded = if ($child) { [string](Get-UagProp $child 'launchIni') } else { '' }
        if ($recorded -and -not $copies.Contains($recorded)) { $copies.Add($recorded) }
        $copies = @($copies | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
        if ($copies.Count -eq 0) { continue }
        $procId = 0; $startedAt = $null
        if ($child) { $procId = [int](Get-UagProp $child 'pid'); $startedAt = Get-UagProp $child 'startedAt' }
        if ($procId -le 0 -and $log) {
            $ms = [regex]::Matches($log, "deploy $([regex]::Escape([string]$p.Name)) START window pid=(\d+)")
            if ($ms.Count -gt 0) { $procId = [int]$ms[$ms.Count - 1].Groups[1].Value; $startedAt = (Get-Item -LiteralPath $copies[0]).LastWriteTime.ToString('o') }
        }
        $transcript = Join-Path $dir "$safeVm.transcript.txt"
        $alive = Test-UagChildProcessAlive -ProcessId $procId -StartedAt $startedAt
        $open = (-not $alive) -and $procId -le 0 -and (Test-UagTranscriptOpen -Path $transcript).Open
        foreach ($copy in $copies) {
            if ($alive) { $out.Add("$($p.Name): launch copy $copy kept: its child (pid $procId) still runs; resume again once it has ended"); continue }
            if ($open) { $out.Add("$($p.Name): launch copy $copy kept: its child may still run (its transcript is still being written); resume again once it has ended"); continue }
            Remove-UagLaunchIni -Path $copy
            $out.Add("$($p.Name): launch copy $copy of an interrupted run deleted (its child has ended)")
        }
    }
    return @($out)
}

function Complete-UagChildJobs {
    # The finally work after a window loop: the environment cleared; every
    # timed-out job whose process has ended by now judged again (its launch
    # copy deleted, its transcript and ovftool log scrubbed, the .cfg deleted;
    # its row keeps the timeout verdict, since a success line found this late
    # is judged by -Resume, not here); a still-running one named for the
    # scrubbing by hand (no scrub of a log the running package rewrites).
    # -Running: the jobs still in the running list when the loop ended early
    # (an exception, Ctrl+C): each is named the same way, with its launch copy,
    # which stays on disk while the pid is alive (the child may not have read
    # the INI yet; -Resume deletes it once the child has ended). Returns one note
    # per timed-out job: Plan, Exited, Ok and Text, the sentence the caller
    # appends to the row's detail.
    param([AllowEmptyCollection()][object[]]$TimedOut, [Parameter(Mandatory)][hashtable]$Context, [AllowEmptyCollection()][object[]]$Running = @())
    Clear-UagChildEnvironment
    $notes = [System.Collections.Generic.List[object]]::new()
    foreach ($job in @($Running)) {
        if ($null -eq $job) { continue }
        Write-UagLiveChildWarning -Job $job -Context $Context
        if ($Context.ContainsKey('RunDir') -and $Context.RunDir) { Write-UagRunLog -RunDir $Context.RunDir -Text "deploy $($job.Plan.Name) still running pid=$($job.Proc.Id) when the loop ended$(if ($job.LaunchIni) { "; launch copy kept: $($job.LaunchIni)" })" }
    }
    foreach ($job in @($TimedOut)) {
        if ($job.LaunchIni) { Remove-UagLaunchIni -Path $job.LaunchIni; $job.LaunchIni = $null }
        if ($job.Proc.HasExited) {
            $v = Get-UagChildVerdict -ExitCode ([int]$job.Proc.ExitCode) -TranscriptPath $job.Transcript -VmName $job.Plan.VmName -DeployDir $Context.DeployDir -RunDir $job.Dir -SafeVm $job.SafeVm
            $text = "Ended after the timeout: $(if ($v.Ok) { 'success line present (the row keeps its timeout verdict; -Mode Verify checks the appliance)' } else { $v.Why }); transcript and ovftool log scrubbed$(if ($v.CfgNote) { '; ' + $v.CfgNote })."
            $notes.Add([pscustomobject]@{ Plan = $job.Plan; Exited = $true; Ok = $v.Ok; Text = $text })
        } else {
            $pkgLog = Join-Path $Context.DeployDir "log-$($job.Plan.VmName).txt"
            $cfg = Join-Path (Get-UagOmnissaDir) "$($job.Plan.VmName).cfg"
            Write-UagLiveChildWarning -Job $job -Context $Context
            $notes.Add([pscustomobject]@{ Plan = $job.Plan; Exited = $false; Ok = $false; Text = "Still running (pid $($job.Proc.Id)) when the run ended; scrub $($job.Transcript) and $pkgLog by hand and delete $cfg." })
        }
    }
    return @($notes)
}

function Invoke-UagDeployWindows {
    # Windows only: up to -ThrottleLimit children in
    # separate windows, every prompt the parent captures answered before
    # launch; the module's own prompts, when predicted, are answered in each
    # window (-AllowChildPrompts) and named on the launch line. Built on
    # Start-UagChildWindow, Receive-UagChildJob and Complete-UagChildJobs
    # (0.9.0; the cycle's block loop runs the same three), so it honors
    # -OvfToolPrompts as the serial child does. Each child gets its own
    # launch copy and transcript under deploy/<Name>/; a child which outlives
    # -ChildTimeoutMinutes is left running and named; exited children are
    # collected in launch order. Returns one record per plan: Plan, Ok, Why,
    # Transcript, OvfToolLog, CfgNote, Minutes, TimedOut, ExitCode. Offline
    # proof: the Windows-only end-to-end test and the dot-sourced launcher
    # test with the stand-in package.
    param([Parameter(Mandatory)][object[]]$Plans, [Parameter(Mandatory)][hashtable]$Context, [int]$ThrottleLimit)
    $records = [System.Collections.Generic.List[object]]::new()
    $queue = [System.Collections.Generic.Queue[object]]::new(); foreach ($p in $Plans) { $queue.Enqueue($p) }
    $running = [System.Collections.Generic.List[object]]::new()
    $timedOut = [System.Collections.Generic.List[object]]::new()
    $limit = if ($ThrottleLimit -gt 0) { $ThrottleLimit } else { $Plans.Count }
    $total = $Plans.Count; $n = 0; $lastStatus = Get-Date
    # 0.11.7: a child timed out whose record nameSeen keeps VMs outside its folder
    # may still reach OVF Tool's --overwrite, so no further row the per-folder rule let through is
    # launched in this loop; a row which met no VM of its name elsewhere is not at stake and goes on.
    $relaxedHeld = ''
    $runDirW = if ($Context.ContainsKey('RunDir') -and $Context.RunDir) { [string]$Context.RunDir } else { '' }
    try {
        while ($queue.Count -gt 0 -or $running.Count -gt 0) {
            while ($queue.Count -gt 0 -and $running.Count -lt $limit) {
                $p = $queue.Dequeue(); $n++
                # 0.11.7: a VM kept outside its folder by an earlier child is gone: no further launch.
                if ($script:UagLaunchStop) {
                    $records.Add([pscustomobject]@{ Plan = $p; Ok = $false; Why = [string]$script:UagLaunchStop; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 0; TimedOut = $false; ExitCode = $null; NotLaunched = $true })
                    continue
                }
                if ($relaxedHeld -and [bool](Get-UagProp $p 'NameRelaxed')) {
                    $records.Add([pscustomobject]@{ Plan = $p; Ok = $false; Why = $relaxedHeld; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 0; TimedOut = $false; ExitCode = $null; NotLaunched = $true; HeldBy = $relaxedHeld })
                    continue
                }
                # 0.11.7: a row the per-folder rule let through is looked up again right before its
                # launch (Invoke-UagLaunchGuard); a stop is a record of its own, nothing is started.
                if ([bool](Get-UagProp $p 'NameRelaxed')) {
                    $gd = Invoke-UagLaunchGuard -Plan $p -Context $Context
                    if (-not $gd.Ok) {
                        $records.Add([pscustomobject]@{ Plan = $p; Ok = $false; Why = [string]$gd.Detail; Transcript = ''; OvfToolLog = ''; CfgNote = ''; Minutes = 0; TimedOut = $false; ExitCode = $null; GuardStop = $true; GuardRows = @($gd.Rows) })
                        continue
                    }
                }
                try {
                    # 0.10.1: the child record of this launch, its launch copy added by the launcher and its pid here.
                    Save-UagChildLaunchRecord -RunDir ([string]$Context.RunDir) -Plan $p -New
                    $job = Start-UagChildWindow -Plan $p -Context $Context -WindowTitle (Get-UagChildWindowTitle -Plan $p)
                    Save-UagChildLaunchRecord -RunDir ([string]$Context.RunDir) -Plan $p -ProcessId ([int]$job.Proc.Id)
                    $running.Add($job)
                    $promptNote = if (@($p.Prompts).Count -gt 0) { "; answer its prompts there: $(@($p.Prompts) -join '; ')" } else { '' }
                    Write-UiInfo "  [$n/$total] $($p.VmName) ($($p.Label)) started in its own window (pid $($job.Proc.Id))$promptNote"
                    Write-UagRunLog -RunDir $Context.RunDir -Text "deploy $($p.Name) START window pid=$($job.Proc.Id)"
                } catch {
                    $transcript = Join-Path (Join-Path (Join-Path $Context.RunDir 'deploy') (ConvertTo-UagFileToken -Value $p.Name)) "$(ConvertTo-UagFileToken -Value $p.VmName).transcript.txt"
                    $records.Add([pscustomobject]@{ Plan = $p; Ok = $false; Why = "$(Get-UagLaunchNotStartedLead): $($_.Exception.Message)"; Transcript = $transcript; OvfToolLog = ''; CfgNote = ''; Minutes = 0; TimedOut = $false; ExitCode = $null; NotStarted = $true })
                    Write-ErrorEntry -Message "  [FAILED] could not start $($p.VmName): $($_.Exception.Message)" -Stage 'launch' -Record $_
                }
            }
            foreach ($job in @($running)) {
                if (-not $job.Proc.HasExited) {
                    if (Test-UagChildTimedOut -Job $job -TimeoutMinutes $Context.ChildTimeoutMinutes) {
                        $job.TimedOut = $true
                        $timedOut.Add($job); $null = $running.Remove($job)
                        $records.Add((Get-UagChildTimedOutRecord -Job $job -TimeoutMinutes $Context.ChildTimeoutMinutes))
                        Write-ErrorEntry -Message "  [TimedOut] $($job.Plan.VmName) still running after $($Context.ChildTimeoutMinutes) min (pid $($job.Proc.Id)); left running" -Stage 'child'
                        $seenT = if ($runDirW) { Get-UagNameSeenRecord -State (Get-UagState -RunDir $runDirW -Name $job.Plan.Name) -Plan $job.Plan } else { $null }
                        if (-not $relaxedHeld -and $null -ne $seenT -and @(@($seenT.Kept) | Where-Object { $_ }).Count -gt 0) {
                            $relaxedHeld = "the child of $($job.Plan.Name) timed out while VMs of its name kept outside its folder may still be replaced by its OVF Tool, so no row whose name a VM in another folder holds is launched after it in this run"
                        }
                    }
                    continue
                }
                $rec = Receive-UagChildJob -Job $job -Context $Context
                $records.Add($rec)
                if ($rec.Ok) { Write-UiOk "  [OvfDeployed] $($job.Plan.VmName) ($($rec.Minutes) min)" }
                else {
                    Write-ErrorEntry -Message "  [FAILED] $($job.Plan.VmName): $($rec.Why)" -Stage 'child'
                    # 0.10.3: the window is gone; what its transcript says about the failure.
                    Write-UagTranscriptExcerpt -Path ([string](Get-UagProp $rec 'Transcript')) -RunDir $Context.RunDir
                }
                # 0.11.7: the record of the child and the check after it here, right
                # after the verdict and before the next launch of this loop, so a VM kept outside the
                # folder found gone (Test-UagKeptVms sets $script:UagLaunchStop) stops the next launch.
                # The rows go back with the record (SavedRows); the caller writes nothing twice.
                if ($runDirW) {
                    $saved = [System.Collections.Generic.List[object]]::new()
                    $null = Save-UagChildRecord -Plan $job.Plan -Record $rec -RunDir $runDirW -Rows $saved
                    $kr = Test-UagKeptVms -Plan $job.Plan -Context $Context -State (Get-UagState -RunDir $runDirW -Name $job.Plan.Name)
                    if ($null -ne $kr) { $saved.Add($kr) }
                    $rec | Add-Member -NotePropertyName SavedRows -NotePropertyValue @($saved) -Force
                }
                $null = $running.Remove($job)
            }
            if ($running.Count -gt 0) {
                if (((Get-Date).ToUniversalTime() - $lastStatus.ToUniversalTime()).TotalSeconds -ge 60) {
                    $lastStatus = Get-Date
                    $waiting = if (@($running | Where-Object { @($_.Plan.Prompts).Count -gt 0 }).Count -gt 0) { '; a window waiting on a prompt shows no progress' } else { '' }
                    Write-UiText "  [$(Get-Date -Format 'HH:mm:ss')] running: $(@($running | ForEach-Object { "$($_.Plan.VmName) ($([math]::Round(((Get-Date).ToUniversalTime() - $_.Started.ToUniversalTime()).TotalMinutes, 1)) min)" }) -join ', ')$waiting"
                }
                Start-Sleep -Seconds 5
            }
        }
    } finally {
        foreach ($note in @(Complete-UagChildJobs -TimedOut @($timedOut) -Context $Context -Running @($running))) {
            $rec = $records | Where-Object { $_.TimedOut -and $_.Plan.Name -eq $note.Plan.Name } | Select-Object -First 1
            if ($rec) {
                $rec.Why += " $($note.Text)"
                # 0.11.7: the caller reads the kept VMs of a child which has ended by now.
                $rec | Add-Member -NotePropertyName EndedAfterTimeout -NotePropertyValue ([bool]$note.Exited) -Force
            }
        }
    }
    return @($records)
}

function Wait-UagAdminApi {
    # After the deploy: the new appliance's admin API, up to -TimeoutMinutes.
    # A round is a JWT login with the admin password the deploy just set and
    # GET /rest/v1/monitor/stats through the guard, accepted only with the
    # stats root (a followed 302 is never success). Connection failures, 401
    # and 5xx answers count as "still booting" until the timeout; a redirect
    # means the INI enabled admin SAML and the local admin is off (stop at
    # once). With -AdminSaml (the INI turns admin SAML on, 0.7.2) a round
    # starts with an unauthenticated GET through the guard: a redirect to the
    # SAML login means the admin service is up and the local admin off (Ok
    # without a session; the browser login follows); a 401 or 403 means the
    # local admin still answers, so the JWT round runs and, when it succeeds,
    # LocalAdminActive says so (the first boot still applying the
    # INI, or admin SAML not enabled, UAG-14582). Returns Ok, Auth (an open
    # session when Ok and the local admin answered), Seconds, Last (the last
    # message) and LocalAdminActive.
    # 0.10.4: no credential (a resume with no deployment left asks for none
    # when every open row turns admin SAML on) is asked for only when a login
    # with the local admin is about to be sent (Get-UagNewAdminCredential);
    # with nobody to ask the wait ends at once with the reason.
    param([Parameter(Mandatory)][string]$BaseUri, [pscredential]$Credential, [string]$Mode = 'JWT',
          [int]$TimeoutMinutes = 20, [int]$PollSeconds = 15, [int]$TimeoutSec = 30, [switch]$SkipCertificateCheck, [switch]$AdminSaml)
    $deadline = (Get-Date).ToUniversalTime().AddMinutes($TimeoutMinutes); $started = Get-Date; $last = ''; $shown = ''
    while ($true) {
        $auth = $null
        $localAdmin = $false
        try {
            if ($AdminSaml) {
                $probe = ''
                try {
                    $null = Invoke-UagRequest -Method GET -Uri "$BaseUri/rest/v1/config/system" -Headers @{} -ExpectContentType '' -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
                    $probe = 'answered without a challenge'
                } catch {
                    $pm = $_.Exception.Message
                    if ($pm -match 'REDIRECT:') { $probe = 'redirects to the SAML login' }
                    elseif ($pm -match '^HTTP (401|403)') { $localAdmin = $true }
                    else { throw }
                }
                if (-not $localAdmin) {
                    return [pscustomobject]@{ Ok = $true; Auth = $null; Seconds = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); LocalAdminActive = $false
                                              Last = "admin service up, $probe (admin SAML from the INI, the local admin off); a browser login follows" }
                }
            }
            if ($null -eq $Credential) {
                $target = ([uri]$BaseUri).Host
                $Credential = Get-UagNewAdminCredential -Target $target
                if ($null -eq $Credential) {
                    return [pscustomobject]@{ Ok = $false; Auth = $null; Seconds = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); LocalAdminActive = $localAdmin
                                              Last = (Get-UagNewAdminMissingText -Target $target) }
                }
            }
            $auth = Get-UagAuth -BaseUri $BaseUri -Credential $Credential -Mode $Mode -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
            $r = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri "$BaseUri/rest/v1/monitor/stats" -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec $TimeoutSec
            $st = ConvertFrom-UagStats -Xml $r.Content
            $lastText = "stats answered, uagVersion $($st.Version)"
            if ($localAdmin) { $lastText += '; the local admin answers although the INI turns admin SAML on: the first boot may still be applying the INI, or admin SAML was not enabled (the IdP metadata, UAG-14582)' }
            return [pscustomobject]@{ Ok = $true; Auth = $auth; Seconds = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); LocalAdminActive = $localAdmin; Last = $lastText }
        } catch {
            $last = $_.Exception.Message
            Close-UagAuth -Auth $auth
            if ($last -match 'REDIRECT:') {
                return [pscustomobject]@{ Ok = $false; Auth = $null; Seconds = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); LocalAdminActive = $false
                                          Last = "redirected: the appliance does not accept the local admin (admin SAML on, not from this INI); verify it through the SAML login by hand. $last" }
            }
        }
        if ($last -ne $shown) { Write-UiText "    [$(Get-Date -Format 'HH:mm:ss')] not yet: $(Protect-Text $last)"; $shown = $last }
        if ((Get-Date).ToUniversalTime() -ge $deadline) { return [pscustomobject]@{ Ok = $false; Auth = $null; Seconds = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); LocalAdminActive = $false; Last = $last } }
        # A cycle's block loop collects an exited sibling child between two polls (0.9.0).
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
    }
}

function Invoke-UagDeployRow {
    # One appliance, in this process: the child (unless the run resumes an
    # appliance already deployed, or the windows already ran it), then the
    # new appliance's admin API, its aggregate, the intent of the INI and the
    # seven checks of Test-UagDeployed with the evidence under verify/<Name>/.
    # The state file moves to deployed, then to verified or failed. Returns
    # one result row per step.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [bool]$SkipChild, [bool]$SkipVerify)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir
    $token = ConvertTo-UagFileToken -Value $Plan.Name
    $dir = Join-Path (Join-Path $runDir 'deploy') $token
    $row = $Plan.Row
    # 0.11.2: with -IntoService the row goes on after its verification: un-quiesced, 200 on its
    # health URL, the seven checks once more (Invoke-UagDeployService). A resumed row verified
    # earlier (-SkipVerify) goes straight there.
    $intoService = [bool]($Context.ContainsKey('IntoService') -and $Context.IntoService)
    if ($SkipVerify) {
        Write-UiText '    verified earlier in this run; into service follows'
        foreach ($r in (Invoke-UagDeployService -Plan $Plan -Context $Context)) { $rows.Add($r) }
        return @($rows)
    }
    if (-not $SkipChild) {
        $child = $null; $childThrew = $false
        # 0.10.1: the child record of this launch; Invoke-UagDeployChild adds the launch copy's path.
        Save-UagChildLaunchRecord -RunDir $runDir -Plan $Plan -New
        try { $child = Invoke-UagDeployChild -Plan $Plan -Context $Context -Dir $dir }
        catch {
            $childThrew = $true
            $why = "$(Get-UagLaunchNotStartedLead) the child: $($_.Exception.Message)"
            Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $why" -Stage 'launch' -Record $_
            # The child record of this launch is marked: it describes no child.
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $why -ErrorText $why -Extra (Get-UagChildNotStartedExtra -RunDir $runDir -Name ([string]$Plan.Name))
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $why))
            return @($rows)
        } finally {
            # 0.11.22: Ctrl+C while the child ran (no catch runs then). The
            # row was started, so it reads failed at deploy, not as a row
            # the run never reached.
            if ($null -eq $child -and -not $childThrew) {
                $stopped = "the run was stopped while the child of this row ran, and the child was ended with it: look for a half-made VM '$($Plan.VmName)' in vCenter before the resume"
                try { $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $stopped -ErrorText $stopped } catch { $null = $_ }
            }
        }
        if ($child.CfgNote) { Write-UiNote "    $($child.CfgNote)" }
        if ($child.Ok) { Write-UiOk "    [OvfDeployed] $($Plan.VmName) ($($child.Minutes) min)" }
        else { Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $($child.Why). Transcript: $($child.Transcript)" -Stage 'child' }
        # The state, the result row and the run.log line in the one shape of both modes (0.9.0).
        $null = Save-UagChildRecord -Plan $Plan -Record $child -RunDir $runDir -Rows $rows
        # 0.11.7: the VMs kept outside the folder, read by their ids after the verdict, whatever it says.
        $kr = Test-UagKeptVms -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $Plan.Name)
        if ($null -ne $kr) { $rows.Add($kr) }
        if (-not $child.Ok) { return @($rows) }
    } else {
        Write-UiText '    deployed; the verification follows'
    }

    # Section H on the new appliance.
    $vStarted = Get-Date
    $vdir = Join-Path (Join-Path $runDir 'verify') $token
    $null = [IO.Directory]::CreateDirectory($vdir)
    $base = "https://$($Plan.VerifyTarget):$($Plan.Port)"
    # 0.10.6: a row reached by its name (Get-UagDeployNameTarget) is still waited for at the
    # management address of its INI, the one address known to be the new VM: nothing answered
    # there before the deployment. The sign-in and every check then use the name.
    $byName = [bool](Get-UagProp $Plan 'ByName')
    $waitBase = if ($byName -and [string](Get-UagProp $Plan 'ManagementAddress')) { "https://$($Plan.ManagementAddress):$($Plan.Port)" } else { $base }
    $vfiles = [System.Collections.Generic.List[string]]::new()
    $status = 'FAILED'; $detail = ''; $auth = $null; $checks = @(); $identity = $null; $failShown = $false
    # The INI may turn admin SAML on: the local admin is off from the first boot, so the wait
    # probes without a login and the session is a browser login on the new appliance (0.7.2).
    $iniSaml = ($null -ne $Plan.Ini) -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true')
    Write-UiText "    waiting for the admin API at $waitBase (up to $($Context.BootTimeoutMinutes) min; the first boot applies the INI$(if ($iniSaml) { ', which turns admin SAML on' }))..."
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    try {
        $w = Wait-UagAdminApi -BaseUri $waitBase -Credential $Context.Credential -Mode 'JWT' -TimeoutMinutes $Context.BootTimeoutMinutes -PollSeconds $Context.BootPollSeconds `
                -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck -AdminSaml:$iniSaml
        if (-not $w.Ok) { throw "the admin API did not answer within $($Context.BootTimeoutMinutes) min: $($w.Last)$(Get-UagConnectionHint -Message $w.Last)" }
        Write-UiText "    admin API up after $($w.Seconds) s ($($w.Last))"
        $auth = $w.Auth
        if ($null -eq $auth) { $auth = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $true }
        elseif ($w.LocalAdminActive) { Write-UiWarn '    [warn] the local admin answers although the INI turns admin SAML on; this verification uses it. A session dropped while the INI applies fails the row; -Resume then verifies through the browser login' }
        $script:UagLiftedAuth = $auth
        $live = Get-UagAggregate -Auth $auth
        $identity = Get-UagIdentity $live.Object
        # 0.10.6: a session opened at the name is tied to the INI before any check counts. A
        # session the wait itself opened (the local admin answering at the address) needs none.
        if ($byName -and $null -eq $w.Auth) {
            $proof = Get-UagNameProof -Plan $Plan -Identity $identity
            if ($proof.Result -eq 'other') { throw $proof.Text }
            elseif ($proof.Result -eq 'unknown') { Write-UiWarn "    [warn] $($proof.Text)" }
            else { Write-UiText "    $($proof.Text)" }
        }
        # Check 7 reads the INI the child deployed from: the prepared INI when the preparation changed the administrator's (0.10.0).
        $exp = Get-UagVerifyExpectation -Settings $live.Object -IniPath (Get-UagPlanIniPath -Plan $Plan) -ExpectRelease ([string]$Context.ExpectRelease)
        Write-UiText "    $($exp.Line)"
        # Check 1 logs in with the credential of the host in this plan's target (Get-UagCheckVCenter).
        $vc = Get-UagCheckVCenter -Plan $Plan -Context $Context
        $res = Test-UagDeployed -Auth $auth -Dir $vdir -Expected $exp.Expected -Intent $exp.Intent -Settings $live.Object -VCenter $vc `
                -PollSeconds $Context.VerifyPollSeconds -ServiceWaitSeconds $(if ($Context.ContainsKey('ServiceWaitSeconds')) { [int]$Context.ServiceWaitSeconds } else { 600 }) -SkipCertificateCheck:$Context.SkipCertificateCheck
        # 0.11.7: the VM check 1 identified on a proof, read by its id from here on (the record newVm).
        Save-UagNewVmRecord -RunDir $runDir -Plan $Plan -Result $res
        $checks = @($res.Checks)
        foreach ($l in (Get-UagCheckLines -Checks $checks)) {
            if ($l -like '`[FAILED`]*') { Write-UiWarn "    $l" } elseif ($l -like '`[ok`]*') { Write-UiText "    $l" } else { Write-UiNote "    $l" }
        }
        foreach ($c in $checks) { if ($c.Evidence -and (Test-Path -LiteralPath $c.Evidence -PathType Leaf) -and -not $vfiles.Contains($c.Evidence)) { $vfiles.Add($c.Evidence) } }
        $cj = Join-Path $vdir 'checks.json'
        if (Test-Path -LiteralPath $cj -PathType Leaf) { $vfiles.Add($cj) }
        if ($res.Ok) {
            $status = 'OK'
            $detail = "every check passed ($(@($checks | Where-Object { $_.Result -eq 'ok' }).Count) ok, $(@($checks | Where-Object { $_.Result -eq 'reported' }).Count) reported, $(@($checks | Where-Object { $_.Result -eq 'notRun' }).Count) not run)"
        } else {
            $detail = (@($checks | Where-Object { $_.Result -eq 'failed' } | ForEach-Object { "$($_.Number). $($_.Name): $($_.Detail)" }) -join '; ')
        }
    } catch {
        $status = 'FAILED'; $detail = $_.Exception.Message
        # 0.10.3: the error entry prints the line; the result line below is then left out (it was
        # printed twice, seen live after a browser login nobody answered).
        Write-ErrorEntry -Message "    [FAILED] verification of $($Plan.VmName): $detail" -Stage 'verify' -Record $_
        $failShown = $true
    } finally {
        Close-UagAuth -Auth $auth
        $script:UagLiftedAuth = $null
    }
    $ok = ($status -eq 'OK')
    $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($ok) { 'verified' } else { 'failed' }) -Step 'verify' -Result $(if ($ok) { 'ok' } else { 'failed' }) `
                -Detail $detail -Files $vfiles -Identity $identity -ErrorText $(if ($ok) { '' } else { $detail })
    foreach ($l in @($script:UagLiftedLog)) { Write-UagRunLog -RunDir $runDir -Text "verify $($Plan.Name) $l" }
    Write-UagRunLog -RunDir $runDir -Text "verify $($Plan.Name) $status $(@($checks | ForEach-Object { "$($_.Number)=$($_.Result)" }) -join ' ') $detail"
    if ($ok) { Write-UiOk "    [verified] $($Plan.VmName)" } elseif (-not $failShown) { Write-UiWarn "    [FAILED] verification of $($Plan.VmName): $detail" }
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'verify' -Result $(if ($ok) { 'ok' } else { 'failed' }) -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $vStarted.ToUniversalTime()).TotalSeconds, 1)) -Files $vfiles -Detail $detail))
    if ($ok -and $intoService) { foreach ($r in (Invoke-UagDeployService -Plan $Plan -Context $Context)) { $rows.Add($r) } }
    return @($rows)
}

function Invoke-UagDeployService {
    # 0.11.2. The step 'service' of a Deploy row, after its verification: the
    # appliance is un-quiesced when it is quiesced, the quiesce flag and the
    # overall status are waited for, its health URL has to answer 200 within
    # -CutoverWaitSeconds (Invoke-UagCutover with no old appliance: the step a
    # cycle in place ends with, proven live), and the seven checks run once
    # more with the appliance expected in service (check 5 false, check 6 200,
    # check 7 without the quiesceMode key). The session is the one of the row:
    # a browser login made for the verification is reused, a row resumed at
    # this step signs in once. The state stays 'verified' with the step
    # service ok, or turns 'failed' with the step service failed: a resume
    # then goes on here, nothing is deployed or verified a second time first.
    # Evidence under verify/<Name>/service/. Returns one result row.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir
    $sdir = Join-Path (Join-Path (Join-Path $runDir 'verify') (ConvertTo-UagFileToken -Value $Plan.Name)) 'service'
    $null = [IO.Directory]::CreateDirectory($sdir)
    $started = Get-Date
    $files = [System.Collections.Generic.List[string]]::new()
    $status = 'FAILED'; $detail = ''; $auth = $null; $checks = @(); $identity = $null; $failShown = $false
    $wait = if ($Context.ContainsKey('CutoverWaitSeconds') -and [int]$Context.CutoverWaitSeconds -gt 0) { [int]$Context.CutoverWaitSeconds } else { 300 }
    $iniSaml = ($null -ne $Plan.Ini) -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true')
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    try {
        $auth = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $iniSaml
        $script:UagLiftedAuth = $auth
        $live = Get-UagAggregate -Auth $auth
        $identity = Get-UagIdentity $live.Object
        # A session opened at the name is tied to the INI before anything is changed (0.10.6).
        if ([bool](Get-UagProp $Plan 'ByName')) {
            $proof = Get-UagNameProof -Plan $Plan -Identity $identity
            if ($proof.Result -eq 'other') { throw $proof.Text }
            elseif ($proof.Result -eq 'unknown') { Write-UiWarn "    [warn] $($proof.Text)" }
        }
        $uri = Get-UagHealthUri -Ip0 ([string]$identity.Ip0) -HealthCheckUrl ([string](Get-UagProp (Get-UagProp $live.Object 'systemSettings') 'healthCheckUrl'))
        if (-not $uri) { throw 'no health URL is known for this appliance (its configuration reports no ip0), so its way into service cannot be confirmed' }
        # 0.11.6: the URL is printed and recorded with any user information hidden; the probe goes to the URL as the appliance holds it.
        $uriShown = Hide-UagUrlUserInfo -Text $uri -Value
        Write-UiText "    into service: un-quiesce $($Plan.VmName) and require 200 on $uriShown within $wait s"
        # 0.11.4: each line is printed when it is made, the write before the wait it starts.
        # 0.11.5: the lines of the settle wait in the column of the lines of -OnLine.
        $co = Invoke-UagCutover -NewAuth $auth -NewHealthUri $uri -OldAuth $null -TimeoutSeconds $wait -SkipCertificateCheck:$Context.SkipCertificateCheck `
                -OnLine { param($l) Write-UiText "      $(([string]$l) -replace '^new appliance: ', '')" } -LiftedLead '      '
        $ev = Join-Path $sdir 'into-service.txt'
        Write-Utf8File -Path $ev -Text ((@("# $($Plan.Name) into service $(if ($co.Ok) { 'OK' } else { 'FAILED' }) at $((Get-Date).ToString('o'))", "health URL: $uriShown") + @($co.Lines)) -join "`n")
        $files.Add($ev)
        if (-not $co.Ok) { throw "the appliance is not in service: $(([string]$co.Detail) -replace '; the old appliance stays active', '')" }
        # The seven checks, the appliance in service. The aggregate is read again: quiesceMode changed.
        $script:UagLiftedAuth = $auth
        $live = Get-UagAggregate -Auth $auth
        $exp = Get-UagVerifyExpectation -Settings $live.Object -IniPath (Get-UagPlanIniPath -Plan $Plan) -ExpectRelease ([string]$Context.ExpectRelease) -InService
        Write-UiText "    $($exp.Line)"
        $vc = Get-UagCheckVCenter -Plan $Plan -Context $Context
        $res = Test-UagDeployed -Auth $auth -Dir $sdir -Expected $exp.Expected -Intent $exp.Intent -Settings $live.Object -VCenter $vc `
                -PollSeconds $Context.VerifyPollSeconds -ServiceWaitSeconds $(if ($Context.ContainsKey('ServiceWaitSeconds')) { [int]$Context.ServiceWaitSeconds } else { 600 }) -SkipCertificateCheck:$Context.SkipCertificateCheck
        # 0.11.7: the record newVm, as after the verification.
        Save-UagNewVmRecord -RunDir $runDir -Plan $Plan -Result $res
        $checks = @($res.Checks)
        foreach ($l in (Get-UagCheckLines -Checks $checks)) {
            if ($l -like '`[FAILED`]*') { Write-UiWarn "    $l" } elseif ($l -like '`[ok`]*') { Write-UiText "    $l" } else { Write-UiNote "    $l" }
        }
        foreach ($c in $checks) { if ($c.Evidence -and (Test-Path -LiteralPath $c.Evidence -PathType Leaf) -and -not $files.Contains($c.Evidence)) { $files.Add($c.Evidence) } }
        $cj = Join-Path $sdir 'checks.json'
        if (Test-Path -LiteralPath $cj -PathType Leaf) { $files.Add($cj) }
        if ($res.Ok) {
            $status = 'OK'
            $detail = "in service: quiesceMode false, 200 on $uriShown; every check passed ($(@($checks | Where-Object { $_.Result -eq 'ok' }).Count) ok, $(@($checks | Where-Object { $_.Result -eq 'reported' }).Count) reported, $(@($checks | Where-Object { $_.Result -eq 'notRun' }).Count) not run)"
        } else {
            $detail = 'un-quiesced, 200 on the health URL, and then: ' + (@($checks | Where-Object { $_.Result -eq 'failed' } | ForEach-Object { "$($_.Number). $($_.Name): $($_.Detail)" }) -join '; ')
        }
    } catch {
        $status = 'FAILED'; $detail = $_.Exception.Message
        Write-ErrorEntry -Message "    [FAILED] into service, $($Plan.VmName): $detail" -Stage 'service' -Record $_
        $failShown = $true
    } finally {
        Close-UagAuth -Auth $auth
        $script:UagLiftedAuth = $null
    }
    $ok = ($status -eq 'OK')
    $null = Write-UagState -RunDir $runDir -Row $Plan.Row -State $(if ($ok) { 'verified' } else { 'failed' }) -Step 'service' -Result $(if ($ok) { 'ok' } else { 'failed' }) `
                -Detail $detail -Files $files -Identity $identity -ErrorText $(if ($ok) { '' } else { $detail })
    foreach ($l in @($script:UagLiftedLog)) { Write-UagRunLog -RunDir $runDir -Text "service $($Plan.Name) $l" }
    Write-UagRunLog -RunDir $runDir -Text "service $($Plan.Name) $status $(@($checks | ForEach-Object { "$($_.Number)=$($_.Result)" }) -join ' ') $detail"
    if ($ok) { Write-UiOk "    [in service] $($Plan.VmName)" } elseif (-not $failShown) { Write-UiWarn "    [FAILED] into service, $($Plan.VmName): $detail" }
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'service' -Result $(if ($ok) { 'ok' } else { 'failed' }) -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1)) -Files $files -Detail $detail))
    return @($rows)
}

function Save-UagChildRecord {
    # One state write, one result row and one run.log line for every uagdeploy
    # child of both modes (0.9.0: Deploy serial, Deploy windows and Cycle write
    # one detail shape). -Record is the record of Invoke-UagDeployChild,
    # Receive-UagChildJob or Get-UagChildTimedOutRecord: Ok, Why, Transcript,
    # OvfToolLog, CfgNote, Minutes; TimedOut (false when absent) and ExitCode
    # (optional). Success: the state deployed, the step deploy ok, the detail
    # "uagdeploy.ps1 reported success for VM <vm> after <min> min (ovftool
    # finished); the verification decides whether the appliance is
    # deployed[. <CfgNote>]". Failure: the state failed, the step deploy
    # failed, the detail "<Why>. Transcript: <path>[. <CfgNote>]" (the exit
    # code is inside Why when known); the cycle's restore follows separately.
    # Write-UagState -Extra replaces a top-level record whole, so the row's
    # child record (pid, startedAt, written before the launch, and since
    # 0.10.1 launchIni, the path of the launch copy) is read back and kept with
    # timedOut set from the record; a state without one gets none (since
    # 0.10.1 every launch of both modes writes one, Save-UagChildLaunchRecord).
    # -Extra adds or overrides records. The result row joins -Rows when given.
    # The console lines stay the caller's. Returns the state written.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)]$Record, [Parameter(Mandatory)][string]$RunDir,
          [System.Collections.Generic.List[object]]$Rows, [hashtable]$Extra)
    $files = @(@($Record.Transcript, $Record.OvfToolLog) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
    $timedOut = [bool]($Record.PSObject.Properties['TimedOut'] -and $Record.TimedOut)
    $cfg = if ($Record.CfgNote) { ". $($Record.CfgNote)" } else { '' }
    $topRecords = @{}
    $st = Get-UagState -RunDir $RunDir -Name $Plan.Name
    if ($st -and $st.PSObject.Properties['child'] -and $null -ne $st.child) {
        $child = @{ pid = 0; startedAt = ''; timedOut = $timedOut }
        foreach ($k in 'pid', 'startedAt', 'launchIni', 'vmName') { if ($st.child.PSObject.Properties[$k]) { $child[$k] = $st.child.$k } }
        # A window which could not start (NotStarted on the record) is no launch.
        if ([bool](Get-UagProp $Record 'NotStarted')) { $child['started'] = $false }
        $topRecords['child'] = $child
    }
    if ($Extra) { foreach ($k in $Extra.Keys) { $topRecords[$k] = $Extra[$k] } }
    $extraArg = if ($topRecords.Count -gt 0) { $topRecords } else { $null }
    $minutes = [double]$(if ($Record.PSObject.Properties['Minutes'] -and $null -ne $Record.Minutes) { $Record.Minutes } else { 0 })
    if ($Record.Ok) {
        $dt = "uagdeploy.ps1 reported success for VM $($Plan.VmName) after $minutes min (ovftool finished); the verification decides whether the appliance is deployed$cfg"
        $state = Write-UagState -RunDir $RunDir -Row $Plan.Row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail $dt -Files $files -Extra $extraArg
        Write-UagRunLog -RunDir $RunDir -Text "deploy $($Plan.Name) OvfDeployed vm=$($Plan.VmName) minutes=$minutes"
        if ($null -ne $Rows) { $Rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'ok' -DurationSec ($minutes * 60) -Files $files -Detail $dt)) }
    } else {
        $why = "$($Record.Why). Transcript: $($Record.Transcript)$cfg"
        $state = Write-UagState -RunDir $RunDir -Row $Plan.Row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $why -Files $files -ErrorText $why -Extra $extraArg
        Write-UagRunLog -RunDir $RunDir -Text "deploy $($Plan.Name) FAILED $why"
        if ($null -ne $Rows) { $Rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -DurationSec ($minutes * 60) -Files $files -Detail $why)) }
    }
    return $state
}

function Get-UagDeployRowStanding {
    # Pure (0.10.3): where a row of a resumed Deploy run stands and where the
    # resume continues it, from its state object. SoFar and ContinuesAt are
    # the two texts of the plan's table; Done (verified: the loop skips the
    # row), Deployed (the child ran: the verification runs again, no VM is
    # created) and CreateLeft (the child is still to run) are the facts
    # behind them. Invoke-UagDeployMode reads Done and Deployed from here, so
    # the plan of a resume and the loop cannot disagree. No state: not
    # started.
    # 0.11.2, -IntoService: a run which puts its appliances into service is
    # done for a row only when its step 'service' is ok. Verified says the
    # verification is done (the loop then goes straight to the service
    # step), ServiceLeft says the service step is still to run.
    param($State, [bool]$IntoService)
    $word = if ($null -ne $State) { [string](Get-UagProp $State 'state') } else { '' }
    $steps = if ($null -ne $State) { Get-UagProp $State 'steps' } else { $null }
    # Verified: the state 'verified', or 'failed' with the verify step ok (a failed service step).
    if ($word -eq 'verified' -or ($word -eq 'failed' -and (Test-UagStepOk -State $State -Step 'verify'))) {
        if (-not $IntoService) { return [pscustomobject]@{ SoFar = 'verified'; ContinuesAt = 'nothing left'; Done = $true; Deployed = $true; CreateLeft = $false; Verified = $true; ServiceLeft = $false } }
        if (Test-UagStepOk -State $State -Step 'service') { return [pscustomobject]@{ SoFar = 'in service'; ContinuesAt = 'nothing left'; Done = $true; Deployed = $true; CreateLeft = $false; Verified = $true; ServiceLeft = $false } }
        $svcFailed = ($null -ne $steps -and [string](Get-UagProp (Get-UagProp $steps 'service') 'result') -eq 'failed')
        return [pscustomobject]@{ SoFar = $(if ($svcFailed) { 'verified, into service failed' } else { 'verified, not in service' }); ContinuesAt = 'into service'; Done = $false; Deployed = $true; CreateLeft = $false; Verified = $true; ServiceLeft = $true }
    }
    # Deployed but not verified: the state 'deployed', or 'failed' with the deploy step ok (a
    # failed verification, 0.7.3). The child never runs again for an appliance which exists.
    if ($word -eq 'deployed' -or (Test-UagStepOk -State $State -Step 'deploy')) {
        return [pscustomobject]@{ SoFar = $(if ($word -eq 'failed') { 'deployed, verification failed' } else { 'deployed, not verified' }); ContinuesAt = $(if ($IntoService) { 'verification, into service' } else { 'verification' })
                                  Done = $false; Deployed = $true; CreateLeft = $false; Verified = $false; ServiceLeft = [bool]$IntoService }
    }
    $failed = ($null -ne $steps -and [string](Get-UagProp (Get-UagProp $steps 'deploy') 'result') -eq 'failed')
    return [pscustomobject]@{ SoFar = $(if ($failed) { 'deploy failed' } else { 'not started' }); ContinuesAt = $(if ($IntoService) { 'deploy, verification, into service' } else { 'deploy and verification' })
                              Done = $false; Deployed = $false; CreateLeft = $true; Verified = $false; ServiceLeft = [bool]$IntoService }
}

function Get-UagResumeLeftLines {
    # The lines of the confirmation of a resumed run saying what is left
    # (0.10.3): one line per count above zero, with the names it counts; a
    # count of zero has no line. -Items: objects with Text (the sentence with
    # {0} where the count and its noun stand), One and Many (the noun for a
    # count of one and of more) and Names. Returns the lines, without their
    # bullet.
    param([AllowEmptyCollection()][object[]]$Items = @())
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($it in @($Items)) {
        $names = @(@($it.Names) | Where-Object { $_ })
        if ($names.Count -eq 0) { continue }
        $noun = if ($names.Count -eq 1) { [string]$it.One } else { [string]$it.Many }
        $out.Add((([string]$it.Text) -f "$($names.Count) $noun") + " ($($names -join ', '))")
    }
    return @($out)
}

function Get-UagRunStartText {
    # The start of a run for a line of the console: the manifest's 'started'
    # (ISO 8601; ConvertFrom-Json hands it back as a date) as yyyy-MM-dd
    # HH:mm:ss in local time, or the text as it is when it is no date.
    param($Started)
    $t = ConvertTo-UagStateTime -Value $Started -Default ([datetime]::MinValue)
    if ($t -eq [datetime]::MinValue) { return [string]$Started }
    return $t.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
}

function Get-UagResumeTableRows {
    # The rows of the table a resumed Deploy or Cycle run opens its plan
    # with (0.10.3): per plan its Name, where it stands (SoFar) and the first
    # step this resume runs for it (ContinuesAt), from the standing of each
    # row (Get-UagCycleStandings, Get-UagDeployRowStanding). Pure.
    param([AllowEmptyCollection()][object[]]$Plans, $Standing)
    return @(foreach ($p in @($Plans)) {
        $s = if ($null -ne $Standing) { $Standing[[string]$p.Name] } else { $null }
        [pscustomobject]@{ Name = [string]$p.Name; SoFar = [string](Get-UagProp $s 'SoFar'); ContinuesAt = [string](Get-UagProp $s 'ContinuesAt') }
    })
}

function Write-UagResumeTable {
    # The table of Get-UagResumeTableRows on the console, under its one
    # line. The run and its start are named once, where the resume
    # announces itself ('Resuming run ...'), and in the confirmation.
    # -Width is for the tests.
    param([AllowEmptyCollection()][object[]]$Plans, $Standing, [int]$Width = 0)
    Write-UiInfo '  Resume: where each row stands and where this resume continues it, from the state files of the run:'
    Write-UiBlank
    Write-UiTable -Rows @(Get-UagResumeTableRows -Plans @($Plans) -Standing $Standing) -Columns @('Name', 'SoFar', 'ContinuesAt') -Headers @{ SoFar = 'So far'; ContinuesAt = 'Continues at' } -Width $Width
}

function Get-UagDeployServiceRows {
    # 0.11.6: the rows the one question of a Deploy is about (Resolve-UagDeployService): the
    # selected rows whose INI boots them quiesced and which are not in service yet (on a
    # resume: their step 'service' is not ok). Main reads it for the note on
    # -CutoverWaitSeconds when no question is asked.
    param([AllowEmptyCollection()][object[]]$Plans, [bool]$Resuming, [string]$RunDir)
    return @(@($Plans) | Where-Object { $null -ne $_ -and [bool](Get-UagProp $_ 'Quiesce') } | Where-Object {
        -not ($Resuming -and $RunDir -and (Test-UagStepOk -State (Get-UagState -RunDir $RunDir -Name $_.Name) -Step 'service')) })
}

function Resolve-UagDeployService {
    # 0.11.2: whether a Deploy puts its appliances into service after their
    # verification. A switch given decides and nothing is asked. With neither
    # switch, an apply asks ONE question, and only when a person may be asked
    # (-MayAsk, by default Test-UagGuide: a console, and no -NoGuide) and a
    # selected row boots quiesced from its INI and is not in service yet (on a
    # resume: its step 'service' is not ok). The whole word yes puts them into
    # service; no leaves them quiesced. A dry run asks nothing: it changes
    # nothing, and its plan says what an apply does. Returns IntoService,
    # StayQuiesced and Asked.
    param([AllowEmptyCollection()][object[]]$Plans, [bool]$IntoService, [bool]$StayQuiesced, [bool]$Apply, [bool]$Resuming, [string]$RunDir,
          [bool]$MayAsk = [bool](Test-UagGuide))
    $same = [pscustomobject]@{ IntoService = $IntoService; StayQuiesced = $StayQuiesced; Asked = $false }
    if ($IntoService -or $StayQuiesced -or -not $Apply -or -not $MayAsk) { return $same }
    $left = @(Get-UagDeployServiceRows -Plans @($Plans) -Resuming $Resuming -RunDir $RunDir)
    if ($left.Count -eq 0) { return $same }
    Write-UiRunSection -Title 'Into service'
    Write-UiText "  $($left.Count) appliance(s) boot quiesced from their INI ($(@($left | ForEach-Object { [string]$_.Name }) -join ', ')). Verified, each stays out of service until it is un-quiesced."
    Write-UiText '  This run can finish the job for each of them: un-quiesce it once it is verified, require 200 on its health URL, and run the seven checks once more. No leaves them quiesced.'
    $yes = [bool](Read-UiYesNo -Prompt 'Put each new appliance into service once it is verified?' -Explicit)
    return [pscustomobject]@{ IntoService = $yes; StayQuiesced = (-not $yes); Asked = $true }
}

function Get-UagDeployRowsLine {
    # 0.11.2: the one line of a Deploy run saying where its rows stand, as a
    # cycle has one ('Rows: 4 of 4 in service (done)'). With -IntoService a
    # row is done when its step 'service' is ok. Without it a row is done
    # when verified, and the line says how many of those are still quiesced
    # by their INI, so out of service: 'verified' alone reads as 'finished'.
    # Reads the state files; changes nothing.
    param([AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [bool]$IntoService)
    $all = @($Plans | Where-Object { $null -ne $_ })
    $done = 0; $quiesced = 0
    foreach ($p in $all) {
        $sd = Get-UagDeployRowStanding -State (Get-UagState -RunDir $RunDir -Name $p.Name) -IntoService $IntoService
        if (-not $sd.Done) { continue }
        $done++
        if (-not $IntoService -and [bool](Get-UagProp $p 'Quiesce') -and -not (Test-UagStepOk -State (Get-UagState -RunDir $RunDir -Name $p.Name) -Step 'service')) { $quiesced++ }
    }
    $left = $all.Count - $done
    $tail = if ($left -gt 0) { "; $left not done" } else { '' }
    if ($IntoService) { return "  Rows: $done of $($all.Count) in service (done)$tail." }
    $q = if ($quiesced -gt 0) { ", $quiesced of them still quiesced (out of service)" } else { '' }
    return "  Rows: $done of $($all.Count) verified (done)$q$tail."
}

function Get-UagDeployNextLines {
    # 0.11.2: the closing lines of a Deploy run, following its result (the
    # line before was one text for every outcome, and sent the administrator
    # to -Mode Cycle or the Admin UI for an appliance left quiesced). With
    # -IntoService: what in service means. Without it, when rows are verified
    # and still quiesced by their INI: their names, and the command which
    # puts them into service, the resume of this run with -IntoService, typed
    # out. Returns objects with Kind ('text' or 'cmd') and Text. Reads the
    # state files; changes nothing.
    param([AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [bool]$IntoService, [int]$Width = 78)
    $out = [System.Collections.Generic.List[object]]::new()
    $text = { param([string]$t) $out.Add([pscustomobject]@{ Kind = 'text'; Text = $t }) }
    if ($IntoService) {
        & $text '  Next: an appliance in service answers 200 on its health URL, so the load balancer sends it traffic. -Resume continues a row not done at its first step left; a row in service is skipped.'
        return @($out)
    }
    $quiesced = @(foreach ($p in @($Plans | Where-Object { $null -ne $_ })) {
        if (-not [bool](Get-UagProp $p 'Quiesce')) { continue }
        $st = Get-UagState -RunDir $RunDir -Name $p.Name
        if ($null -eq $st -or [string](Get-UagProp $st 'state') -ne 'verified') { continue }
        if (Test-UagStepOk -State $st -Step 'service') { continue }
        [string]$p.VmName
    })
    if ($quiesced.Count -eq 0) {
        & $text '  Next: -Resume re-verifies a deployed appliance and skips a verified one.'
        return @($out)
    }
    & $text "  Next: $($quiesced.Count) appliance(s) verified and still quiesced, so out of service: $($quiesced -join ', '). To put $(if ($quiesced.Count -eq 1) { 'it' } else { 'them' }) into service (un-quiesce, 200 on the health URL, the seven checks once more):"
    $units = [System.Collections.Generic.List[string]]::new()
    foreach ($u in @((Get-UagResumeCommand -RunDir $RunDir -Mode 'Deploy').Units)) { if ($u -eq '-Apply') { $units.Add('-IntoService') }; $units.Add([string]$u) }
    foreach ($l in (Get-UagCommandLines -Units @($units) -Width $Width -Indent '    ')) { $out.Add([pscustomobject]@{ Kind = 'cmd'; Text = (Protect-Text $l) }) }
    & $text '  A row not verified yet is verified first by the same command. -Resume alone re-verifies a deployed appliance and skips a verified one.'
    return @($out)
}

function Save-UagNotLaunched {
    # A Deploy row left unlaunched by the stop of the check after a child
    # (0.11.7, Test-UagKeptVms): the step deploy skipped with the reason, so
    # the row reads 'not started' and a resume deploys it. Returns the
    # result row.
    # 0.11.7: -HeldBy, a child timed out while VMs of its
    # name kept outside its folder may still be replaced: the reason itself.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$RunDir, [string]$Why, [string]$HeldBy = '')
    if ($HeldBy) {
        $detail = "not launched: $HeldBy"
        Write-UiWarn "    [not launched] $($Plan.VmName): an earlier child whose name a VM in another folder holds timed out; -Resume launches it"
    } else {
        $detail = "not launched: no further launch in this run, since a VM kept outside the folder of an earlier new VM is gone, changed or not readable ($Why)"
        Write-UiWarn "    [not launched] $($Plan.VmName): a VM kept outside the folder of an earlier new VM is gone, changed or not readable; -Resume launches it"
    }
    $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -Step 'deploy' -Result 'skipped' -Detail $detail
    Write-UagRunLog -RunDir $RunDir -Text "deploy $($Plan.Name) not-launched $detail"
    return (Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'skipped' -Detail $detail)
}

function Invoke-UagDeployMode {
    # Deploy for every plan: serial in this process by default; the windows
    # of Invoke-UagDeployWindows when Test-UagDeployParallel allows, the
    # verifications serial afterwards. A failed appliance never stops the
    # next one. -Resume skips an appliance already
    # verified and verifies again one already deployed (the standing of each
    # row: Get-UagDeployRowStanding).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][hashtable]$Context,
          [bool]$Resuming, [bool]$Parallel, [int]$ThrottleLimit)
    $results = [System.Collections.Generic.List[object]]::new()
    $todo = [System.Collections.Generic.List[object]]::new()
    # 0.10.1: a launch copy of an interrupted run (the vCenter password inside) goes first.
    foreach ($l in @(Clear-UagStaleLaunchCopy -RunDir $RunDir -Plans @($Plans))) {
        if ($l -match ' kept: ') { Write-RowWarning $l } else { Write-UiNote "  [note] $l" }
        Write-UagRunLog -RunDir $RunDir -Text "deploy $l"
    }
    # 0.11.2: with -IntoService each row goes on after its verification (Invoke-UagDeployService).
    $intoService = [bool]($Context.ContainsKey('IntoService') -and $Context.IntoService)
    foreach ($p in @($Plans)) {
        $skipChild = $false; $skipVerify = $false
        # 0.11.7: an earlier child of the row may still run.
        if ($Resuming -and $script:UagEarlierChildRuns.ContainsKey([string]$p.Name)) {
            $why = [string]$script:UagEarlierChildRuns[[string]$p.Name]
            Write-UiWarn "  [not launched] $why"
            Write-UagRunLog -RunDir $RunDir -Text "deploy $($p.Name) not-launched $why"
            $results.Add((Get-UagResultRow -Plan $p -Step 'deploy' -Result 'skipped' -Detail "not launched: $why"))
            continue
        }
        if ($Resuming) {
            $st = Get-UagState -RunDir $RunDir -Name $p.Name
            # The standing of the row (0.10.3): the function the plan of the resume printed from.
            $sd = Get-UagDeployRowStanding -State $st -IntoService $intoService
            if ($sd.Done) {
                if ($intoService) {
                    Write-UiText "  [resume] $($p.Name): in service earlier in this run; skipped"
                    $results.Add((Get-UagResultRow -Plan $p -Step 'service' -Result 'skipped' -Files @($st.steps.service.files) -Detail 'already in service (resume)'))
                } else {
                    Write-UiText "  [resume] $($p.Name): verified earlier in this run; skipped"
                    $results.Add((Get-UagResultRow -Plan $p -Step 'verify' -Result 'skipped' -Files @($st.steps.verify.files) -Detail 'already verified (resume)'))
                }
                continue
            }
            # 0.11.2: verified earlier, and this run puts its appliances into service: the row goes
            # straight to its service step. Nothing is deployed or verified a second time first.
            if ($sd.Verified) { $skipChild = $true; $skipVerify = $true; Write-UiText "  [resume] $($p.Name): verified earlier in this run$(if ($sd.SoFar -like '*failed') { ' (its way into service failed)' }); it goes into service now" }
            # Deployed but not verified: the state 'deployed', or 'failed' with the deploy step ok (a
            # failed verification, 0.7.3). The child never runs again for an appliance which exists.
            elseif ($sd.Deployed) { $skipChild = $true; Write-UiText "  [resume] $($p.Name): deployed earlier in this run$(if ($st.state -eq 'failed') { ' (its verification failed)' }); the verification runs again" }
        }
        $todo.Add(@{ Plan = $p; SkipChild = $skipChild; SkipVerify = $skipVerify })
    }
    if ($Parallel) {
        $toDeploy = @($todo | Where-Object { -not $_.SkipChild } | ForEach-Object { $_.Plan })
        if ($toDeploy.Count -gt 0) {
            # The module's own prompts, when predicted, are answered in each window (-AllowChildPrompts, 0.9.0).
            $prompts = @($toDeploy | ForEach-Object { $_.Prompts } | Sort-Object -Unique)
            Write-UiText "  $($toDeploy.Count) child(ren) in separate windows, up to $ThrottleLimit at a time$(if ($prompts.Count -gt 0) { "; -AllowChildPrompts: each window asks: $($prompts -join '; ')" }); the verifications follow in this console"
            foreach ($rec in (Invoke-UagDeployWindows -Plans $toDeploy -Context $Context -ThrottleLimit $ThrottleLimit)) {
                $entry = $todo | Where-Object { $_.Plan.Name -eq $rec.Plan.Name } | Select-Object -First 1
                # 0.11.7: the guard stopped the launch, or a VM kept outside its folder by an earlier child
                # was gone: no child ran, so no child record is written.
                if ([bool](Get-UagProp $rec 'GuardStop')) { foreach ($r in @($rec.GuardRows)) { $results.Add($r) }; $null = $todo.Remove($entry); continue }
                if ([bool](Get-UagProp $rec 'NotLaunched')) { $results.Add((Save-UagNotLaunched -Plan $rec.Plan -RunDir $RunDir -Why ([string]$rec.Why) -HeldBy ([string](Get-UagProp $rec 'HeldBy')))); $null = $todo.Remove($entry); continue }
                # 0.11.7: the loop wrote the record and ran the check after the child
                # (SavedRows); a record without them (a child timed out, a launch which failed) is written here.
                if ($rec.PSObject.Properties['SavedRows']) { foreach ($r in @($rec.SavedRows)) { $results.Add($r) } }
                else {
                    $null = Save-UagChildRecord -Plan $rec.Plan -Record $rec -RunDir $RunDir -Rows $results
                    # A child timed out: read once it has ended; still running, not read (step untouched skipped).
                    if ([bool](Get-UagProp $rec 'TimedOut')) {
                        $kr = Test-UagKeptVms -Plan $rec.Plan -Context $Context -State (Get-UagState -RunDir $RunDir -Name $rec.Plan.Name) -ChildRunning:(-not [bool](Get-UagProp $rec 'EndedAfterTimeout'))
                        if ($null -ne $kr) { $results.Add($kr) }
                    }
                }
                if ($rec.Ok) { $entry.SkipChild = $true } else { $null = $todo.Remove($entry) }
            }
        }
    }
    $i = 0
    # The step names of the sub-headings in one column: the longest lead of the run.
    $script:UiLeadWidth = 0
    foreach ($t in $todo) { $ld = "[$($todo.Count)/$($todo.Count)] $($t.Plan.Name)"; if ($ld.Length -gt $script:UiLeadWidth) { $script:UiLeadWidth = $ld.Length } }
    foreach ($t in $todo) {
        $i++
        $stepName = if ($t.SkipVerify) { 'into service' }
                    elseif ($intoService) { $(if ($t.SkipChild) { 'verification, into service' } else { 'deploy, verification, into service' }) }
                    elseif ($t.SkipChild) { 'verification' } else { 'deploy and verification' }
        Write-UiStepHead -Lead "[$i/$($todo.Count)] $($t.Plan.Name)" -Step $stepName -Remark "$($t.Plan.Label) -> VM $($t.Plan.VmName)$(if ($t.Plan.TargetInfo) { " on $($t.Plan.TargetInfo.HostName)" })"
        # 0.11.7: a VM kept outside its folder by an earlier child is gone: no further launch.
        if (-not $t.SkipChild -and $script:UagLaunchStop) { $results.Add((Save-UagNotLaunched -Plan $t.Plan -RunDir $RunDir -Why ([string]$script:UagLaunchStop))); continue }
        # 0.11.7: a row the per-folder rule let through is looked
        # up again right before its child; a stop writes the step guard and launches nothing.
        if (-not $t.SkipChild -and [bool](Get-UagProp $t.Plan 'NameRelaxed')) {
            $gd = Invoke-UagLaunchGuard -Plan $t.Plan -Context $Context
            if (-not $gd.Ok) { foreach ($r in $gd.Rows) { $results.Add($r) }; continue }
        }
        foreach ($r in (Invoke-UagDeployRow -Plan $t.Plan -Context $Context -SkipChild $t.SkipChild -SkipVerify $t.SkipVerify)) { $results.Add($r) }
    }
    return @($results)
}
