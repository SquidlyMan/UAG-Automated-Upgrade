
# =============================================================================
#  SECTION K - Run folder, manifest, state files, results
# =============================================================================
$script:UagStates = @('pending', 'exported', 'deployed', 'verified', 'imported', 'importedWithDifferences', 'done', 'failed', 'skipped')

function Get-UagFileHash {
    # SHA-256 of a file opened with FileShare.ReadWrite (0.8.15): on Windows a
    # workbook open in Excel reads fine through ImportExcel, which opens it the
    # same way, but refuses the FileShare.Read of Get-FileHash, and a run
    # failed at the manifest after its plan had printed.
    param([Parameter(Mandatory)][string]$Path)
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    $fs = [IO.File]::Open($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
}

function Initialize-UagRun {
    # <OutputRoot>/runs/<yyyyMMdd-HHmmss>-<mode>/ with manifest.json, state/,
    # and the mode folders; restricted to the current user. Parameters are
    # recorded by name and value, never a secret (credentials by user name).
    param([Parameter(Mandatory)][string]$OutputRoot, [Parameter(Mandatory)][string]$Mode,
          [Parameter(Mandatory)][string]$WorkbookPath, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
          [hashtable]$Parameters = @{})
    # 0.10.1: '~' (and on Windows a %NAME%) expanded, a relative path taken
    # from the PowerShell location (Resolve-UagUserPath): '-OutputRoot ~/x'
    # had created a folder literally named '~' under the current folder.
    $root = Join-Path (Resolve-UagUserPath -Path $OutputRoot) 'runs'
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $runDir = Join-Path $root "$stamp-$($Mode.ToLowerInvariant())"
    try {
        $null = [IO.Directory]::CreateDirectory($runDir)
        $probe = Join-Path $runDir '.write-test'
        Write-Utf8File -Path $probe -Text 'ok'
        Remove-Item -LiteralPath $probe -Force
    } catch {
        $why = $(if ($null -ne $_.Exception.InnerException) { [string]$_.Exception.InnerException.Message } else { [string]$_.Exception.Message })
        throw "-OutputRoot: the run folder $runDir cannot be written ($($why.TrimEnd('.'))). Give -OutputRoot a folder this user may write. Nothing was done."
    }
    $warn = Protect-RunFolder -Path $runDir
    if ($warn) { Write-UiNote "  [note] $warn" }
    foreach ($d in 'state', 'export', 'deploy', 'import', 'verify') { $null = [IO.Directory]::CreateDirectory((Join-Path $runDir $d)) }
    $manifest = [ordered]@{
        script = $script:ScriptName; version = $script:Version; mode = $Mode; stamp = $stamp
        started = (Get-Date).ToString('o'); user = [Environment]::UserName; host = [Environment]::MachineName
        workbook = [ordered]@{ path = $WorkbookPath; sha256 = (Get-UagFileHash -Path $WorkbookPath) }
        parameters = $Parameters
        appliances = @($Rows | ForEach-Object { [ordered]@{ name = $_.Name; fqdn = $_.Fqdn; environment = $_.Environment; port = $_.Port; order = $_.Order; pair = $_.Pair; authMode = $(if ($_.AuthMode) { $_.AuthMode } else { 'JWT' }) } })
    }
    Write-UagRecordFile -Path (Join-Path $runDir 'manifest.json') -Text ($manifest | ConvertTo-Json -Depth 10)
    foreach ($r in $Rows) {
        $null = Write-UagState -RunDir $runDir -Row $r -State 'pending' -Mode $Mode
    }
    return $runDir
}

function Get-UagStatePath { param([string]$RunDir, [string]$Name) return (Join-Path (Join-Path $RunDir 'state') "$(ConvertTo-UagFileToken -Value $Name).json") }

function Get-UagState {
    # The state object of one appliance in a run, or $null when the run has
    # no state file for it. A file which is there and holds no state (empty,
    # cut short) is an error: read as no state, its row counted as not
    # started, and a resume deployed it again.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name)
    $p = Get-UagStatePath -RunDir $RunDir -Name $Name
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    $st = Read-Utf8File -Path $p | ConvertFrom-Json -Depth 20
    if ($null -eq $st) { throw "the state file '$p' is empty: the script cannot tell where '$Name' stands. Check the appliance and its VMs by hand; put the file back from a copy, or start a new run for this row" }
    return $st
}

function Test-UagStepOk {
    # The done-test of one step of a row: its result in the state object is
    # ok. One function for the loops (the steps a resumed row passes over:
    # Invoke-UagCycleRow, the members' standing of Invoke-UagCycleBlock,
    # Invoke-UagDeployMode) and for the plan of a resumed run
    # (Get-UagCycleRowStanding, Get-UagDeployRowStanding), so the plan and
    # the loop cannot disagree on what is done (0.10.3). A state without the
    # step, or no state at all, is not ok.
    #
    # A record of an earlier replacement is not ok either (Test-UagStepCurrent).
    param($State, [Parameter(Mandatory)][string]$Step)
    if ($null -eq $State) { return $false }
    $steps = Get-UagProp $State 'steps'
    if ($null -eq $steps) { return $false }
    $s = Get-UagProp $steps $Step
    if ($null -eq $s -or [string](Get-UagProp $s 'result') -ne 'ok') { return $false }
    return [bool](Test-UagStepCurrent -State $State -Step $Step)
}

function Test-UagStepCurrent {
    # 0.10.3: the steps verify, import, verify2 and cutover of a row describe
    # ONE replacement: the VM its deploy step made. In place the deploy step
    # can be set back after them (the check before an in-place verification
    # finds the replacement off or gone, or a restore powers the old VM on
    # again), and the resume deploys a new VM. A record of these four steps
    # older than the deploy step then belongs to the VM before it and counts
    # for nothing: without this test the new VM went to the second
    # verification and into service with no check and no import. The rule is
    # the one the record importPut follows since 0.10.1 (only a record newer
    # than the deploy step counts). It holds for state files of earlier
    # versions too.
    #
    # True for every other step, for a row without a deploy step (Import and
    # Verify), and when either time is missing or unreadable: a record is
    # judged stale on evidence only. Instants are compared, never wall-clock
    # times.
    param($State, [Parameter(Mandatory)][string]$Step)
    if ($Step -notin @('verify', 'import', 'verify2', 'cutover')) { return $true }
    $steps = Get-UagProp $State 'steps'
    if ($null -eq $steps) { return $true }
    $s = Get-UagProp $steps $Step
    $d = Get-UagProp $steps 'deploy'
    if ($null -eq $s -or $null -eq $d) { return $true }
    $sAt = ConvertTo-UagStateTime -Value (Get-UagProp $s 'at') -Default ([datetime]::MinValue)
    $dAt = ConvertTo-UagStateTime -Value (Get-UagProp $d 'at') -Default ([datetime]::MinValue)
    if ($sAt -eq [datetime]::MinValue -or $dAt -eq [datetime]::MinValue) { return $true }
    return [bool]($sAt.ToUniversalTime() -ge $dAt.ToUniversalTime())
}

function Close-UagReplacementRecords {
    # The rule of Test-UagStepCurrent rests
    # on two clocks agreeing, and a deploy record stamped by a clock behind
    # the earlier records made them count for the new VM. So the records are
    # also marked where the replacement changes, with no clock involved: when
    # the deploy step of a row is set back, and before every launch of a
    # child. The steps verify, import, verify2 and cutover of the row get the
    # result 'superseded' (their time, files and detail are kept, the detail
    # behind what the result was), and the record importPut is cleared: an
    # accepted PUT belongs to the VM which took it, never to the next one.
    # 0.11.6: so is the record adminSaml when it says the import turned admin
    # SAML on. Invoke-UagCycleRow reads it at the start of a row, so the next
    # replacement, deployed from an INI leaving admin SAML off and not yet
    # imported, was signed in to through a browser.
    # Test-UagStepCurrent stays as the guard for a run folder written by an
    # earlier version. Returns the names changed; nothing is written when
    # none is. A row without a state file has nothing to mark.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)]$Row, [string]$Why = '')
    $p = Get-UagStatePath -RunDir $RunDir -Name $Row.Name
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @() }
    $st = Read-Utf8File -Path $p | ConvertFrom-Json -Depth 20
    if ($null -eq $st) { return @() }
    $changed = [System.Collections.Generic.List[string]]::new()
    $steps = Get-UagProp $st 'steps'
    if ($null -ne $steps -and $steps -isnot [string]) {
        foreach ($n in 'verify', 'import', 'verify2', 'cutover') {
            if (-not $steps.PSObject.Properties[$n] -or $null -eq $steps.$n) { continue }
            $rec = $steps.$n
            $was = [string](Get-UagProp $rec 'result')
            if ($was -eq 'superseded') { continue }
            $text = Protect-Text "recorded for the replacement before this one$(if ($Why) { " ($Why)" }); not counted, the step runs again. It was ${was}: $([string](Get-UagProp $rec 'detail'))"
            if ($rec.PSObject.Properties['result']) { $rec.result = 'superseded' } else { $rec | Add-Member -NotePropertyName 'result' -NotePropertyValue 'superseded' }
            if ($rec.PSObject.Properties['detail']) { $rec.detail = $text } else { $rec | Add-Member -NotePropertyName 'detail' -NotePropertyValue $text }
            $changed.Add($n)
        }
    }
    if ($st.PSObject.Properties['importPut'] -and $null -ne $st.importPut) { $st.importPut = $null; $changed.Add('importPut') }
    if ($st.PSObject.Properties['adminSaml'] -and $null -ne $st.adminSaml -and [bool](Get-UagProp $st.adminSaml 'imported')) { $st.adminSaml = $null; $changed.Add('adminSaml') }
    # 0.11.7: the VM check 1 identified belongs to the replacement before this one. The record
    # nameSeen stays: it is what vCenter listed under the name before the launch, rewritten by
    # the guard of the next launch.
    if ($st.PSObject.Properties['newVm'] -and $null -ne $st.newVm) { $st.newVm = $null; $changed.Add('newVm') }
    if ($changed.Count -eq 0) { return @() }
    if ($st.PSObject.Properties['updated']) { $st.updated = (Get-Date).ToString('o') }
    Write-UagRecordFile -Path $p -Text ($st | ConvertTo-Json -Depth 20)
    return @($changed)
}

function Save-UagNameSeenRecord {
    # 0.11.7: the record nameSeen of a row, what vCenter listed under the name
    # of the new VM before its launch: name, vcenter (host:port in lower
    # case), at, by ('lookup' for the vCenter lookup of the process, 'guard'
    # for the guard right before a launch), ids (every id of the whole answer,
    # the old VM included), replaceable (the ids on OverwriteVmIds: OVF Tool
    # was told to replace them, and --overwrite may keep the id), kept (the
    # ids called elsewhere, the old VM of a same-name replacement included),
    # folderId and where (the folder judged, '' when the name was judged on
    # the whole vCenter). Main writes it for every plan whose child is still
    # to run once the run folder exists, before the first child; a guard
    # rewrites it before its launch. -Seen gives the record (the guard's
    # snapshot); else the plan's NameSeen of the lookup. Nothing for a plan
    # without one (-NoVCenterCheck, no target). Never a secret: names and ids.
    # 0.11.7: states keeps the power state of every id of
    # ids as vCenter listed it, so the check after the child tells a kept VM
    # whose power state changed (OVF Tool may keep the id of a VM it
    # replaces) from one left alone, and the identification keeps such a VM
    # among the candidates.
    # 0.11.7: keptBefore, the ids an earlier record of the row on the same
    # vCenter kept (its kept and its keptBefore), with the keptBefore of -Seen
    # or of the plan: a record rewritten by a later lookup or guard never
    # loses a VM the run kept for the row once, so no later lookup, guard or
    # early stop of this run folder lets OVF Tool replace it
    # (Get-UagNameSeenRecord, EverKept).
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)]$Plan, [string]$By = 'lookup', $Seen)
    $ns = if ($null -ne $Seen) { $Seen } else { Get-UagProp $Plan 'NameSeen' }
    $row = Get-UagProp $Plan 'Row'
    if ($null -eq $ns -or $null -eq $row) { return }
    $list = { param([string]$k) return @(@(Get-UagProp $ns $k) | Where-Object { $_ } | ForEach-Object { [string]$_ } | Select-Object -Unique) }
    $states = [ordered]@{}
    $sv = Get-UagProp $ns 'states'
    if ($null -ne $sv) { foreach ($id in @(& $list 'ids')) { $x = [string](Get-UagProp $sv $id); if ($x) { $states[$id] = $x } } }
    $vcNow = ([string](Get-UagProp $ns 'vcenter')).ToLowerInvariant()
    $before = [System.Collections.Generic.List[string]]::new()
    $addIds = { param($src, [string[]]$keys) foreach ($k in $keys) { foreach ($id in @(@(Get-UagProp $src $k) | Where-Object { $_ } | ForEach-Object { [string]$_ })) { if (-not $before.Contains($id)) { $before.Add($id) } } } }
    try {
        $prev = Get-UagProp (Get-UagState -RunDir $RunDir -Name ([string](Get-UagProp $row 'Name'))) 'nameSeen'
        if ($null -ne $prev -and ([string](Get-UagProp $prev 'vcenter')).ToLowerInvariant() -eq $vcNow) { & $addIds $prev @('kept', 'keptBefore') }
    } catch { $null = $_ }
    & $addIds $ns @('keptBefore')
    $pns = Get-UagProp $Plan 'NameSeen'
    if ($null -ne $pns -and ([string](Get-UagProp $pns 'vcenter')).ToLowerInvariant() -eq $vcNow) { & $addIds $pns @('keptBefore') }
    # 0.11.7: the row's own old VM is never kept before (Kept has it
    # in kept for the identification past the child); its own rule governs it (-AllowOverwrite, -RenameOld, the restore).
    try { foreach ($own in @(Get-UagOwnOldVmIds -Plan $Plan -State (Get-UagState -RunDir $RunDir -Name ([string](Get-UagProp $row 'Name'))))) { $null = $before.Remove($own) } } catch { $null = $_ }
    $rec = [ordered]@{ name = [string](Get-UagProp $ns 'name'); vcenter = $vcNow; at = (Get-Date).ToString('o'); by = $By
                       ids = @(& $list 'ids'); replaceable = @(& $list 'replaceable'); kept = @(& $list 'kept'); keptBefore = @($before); states = $states
                       folderId = [string](Get-UagProp $ns 'folderId'); where = [string](Get-UagProp $ns 'where') }
    $null = Write-UagState -RunDir $RunDir -Row $row -Extra @{ nameSeen = $rec }
}

function Get-UagOwnOldVmIds {
    # The ids of the row's own old VM: the record oldVm of -State and the OldVmId the
    # pre-flight put on -Plan. The VMs kept before (KeptBefore, EverKept)
    # leave it out: an old VM of the same name outside the folder of its replacement is
    # governed by its own rule (-AllowOverwrite, -RenameOld, the restore),
    # never by the refusal of a VM the run kept. Pure; never throws.
    param($Plan, $State)
    $ids = [System.Collections.Generic.List[string]]::new()
    try {
        foreach ($id in @([string](Get-UagProp (Get-UagProp $State 'oldVm') 'id'), [string](Get-UagProp $Plan 'OldVmId'))) { if ($id -and -not $ids.Contains($id)) { $ids.Add($id) } }
    } catch { $null = $_ }
    return @($ids)
}

function Get-UagNameSeenRecord {
    # The record nameSeen of a row's state when it applies to the plan
    # (0.11.7): the same VM name without regard to letter case (the lookup
    # compares names so) and the same vCenter (host:port in lower case).
    # Returns Name, VCenter, Ids, Replaceable, Kept, States (id -> power
    # state before the launch; $null in a record without it), FolderId,
    # Where, By and At; nothing when the record does not apply. Also
    # KeptBefore (the ids earlier records of the row kept,
    # Save-UagNameSeenRecord) and EverKept (Kept and KeptBefore: every VM the
    # run ever kept for the row).
    param($State, $Plan)
    $ns = if ($null -ne $State) { Get-UagProp $State 'nameSeen' } else { $null }
    if ($null -eq $ns) { return $null }
    $name = [string](Get-UagProp $Plan 'VmName')
    $ti = Get-UagProp $Plan 'TargetInfo'
    $vk = if ($null -ne $ti) { "$([string](Get-UagProp $ti 'HostName')):$([int](Get-UagProp $ti 'Port'))".ToLowerInvariant() } else { '' }
    if (-not $name -or [string](Get-UagProp $ns 'name') -ine $name) { return $null }
    if (-not $vk -or ([string](Get-UagProp $ns 'vcenter')).ToLowerInvariant() -ne $vk) { return $null }
    $list = { param([string]$k) return @(@(Get-UagProp $ns $k) | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
    # 0.11.7: KeptBefore and EverKept leave out the row's own old VM
    # (Get-UagOwnOldVmIds); Kept keeps it, for the identification and the check after the child.
    $own = @(Get-UagOwnOldVmIds -Plan $Plan -State $State)
    $kb = @(& $list 'keptBefore' | Where-Object { $_ -notin $own })
    return [pscustomobject]@{ Name = [string](Get-UagProp $ns 'name'); VCenter = $vk; Ids = @(& $list 'ids'); Replaceable = @(& $list 'replaceable'); Kept = @(& $list 'kept')
                              KeptBefore = @($kb); EverKept = @(@(@(& $list 'kept' | Where-Object { $_ -notin $own }) + $kb) | Select-Object -Unique)
                              States = (Get-UagProp $ns 'states')
                              FolderId = [string](Get-UagProp $ns 'folderId'); Where = [string](Get-UagProp $ns 'where'); By = [string](Get-UagProp $ns 'by'); At = (Get-UagProp $ns 'at') }
}

function Get-UagNameRuleClosedReason {
    # 0.11.7: the per-folder rule of a name rests on one
    # reading not verified live (OVF Tool's --overwrite leaves a VM of the
    # name outside its --vmFolder alone, docs/NOT-YET-PROVEN.md, 117-1), and the
    # stop of the check after a child (Test-UagKeptVms) lives in one process
    # only. So a run folder whose step untouched of any row reads failed (a
    # VM kept outside the folder of a new VM gone, changed or not readable
    # after a child) or skipped (not read: a child left running after its
    # time) keeps every later process of the run on the rule of 0.11.6: each
    # name is judged on the whole vCenter (Get-UagLaunchNameScope), so no
    # launch rests on the reading again in this run. Every state file of the
    # run folder counts, the rows not selected included. Returns the reason
    # in words, '' when none. Never throws.
    param([string]$RunDir)
    if (-not $RunDir) { return '' }
    try {
        foreach ($st in @(Get-UagRunStates -RunDir $RunDir)) {
            $u = Get-UagProp (Get-UagProp $st 'steps') 'untouched'
            $r = [string](Get-UagProp $u 'result')
            if ($r -notin @('failed', 'skipped')) { continue }
            $rn = [string](Get-UagProp $st 'name')
            if ($r -eq 'failed') { return "the step untouched of row $rn reads failed in this run folder (a VM kept outside the folder of a new VM was gone, changed or not readable after a child), so the folder of a new VM decides nothing for the rest of this run" }
            return "the step untouched of row $rn reads skipped in this run folder (the VMs kept outside the folder of its new VM were not read: its child was left running after its time, or still ran when a resume began), so the folder of a new VM decides nothing until they are read. A cycle reads them when it resumes this row alone (-Only $rn, once its child has ended); a Deploy starts a new run for the rows left"
        }
    } catch { return '' }
    return ''
}

function Get-UagDeployStepInstant {
    # The time of the deploy step of a row as an instant in UTC truncated
    # to the second, or [datetime]::MinValue when there is none (0.11.7).
    param($State)
    $d = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
    if ($null -eq $d) { return [datetime]::MinValue }
    $t = ConvertTo-UagStateTime -Value (Get-UagProp $d 'at') -Default ([datetime]::MinValue)
    if ($t -eq [datetime]::MinValue) { return $t }
    $u = $t.ToUniversalTime()
    return [datetime]::new($u.Year, $u.Month, $u.Day, $u.Hour, $u.Minute, $u.Second, [DateTimeKind]::Utc)
}

function New-UagNewVmRecord {
    # The record newVm of a row (0.11.7):
    # the VM check 1 identified on a proof (-How 'new': vCenter listed it
    # under the name and nameSeen did not; 'replaced': under an id nameSeen
    # lists as one OVF Tool was told to replace; 'folder': the folder of the
    # new VM broke a tie). id, name, vcenter (host:port in lower case), how,
    # deployAt (the time of the row's deploy step, the replacement it
    # belongs to) and at. One writer, check 1 (through its callers); it
    # counts only for the deploy step it names (Get-UagNewVmRecord), and
    # Close-UagReplacementRecords clears it. Nothing for a row without an ok
    # deploy step.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'builds a record; nothing is changed')]
    param([Parameter(Mandatory)]$Vm, [Parameter(Mandatory)]$Plan, $State, [string]$How = 'new')
    $dep = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
    if ($null -eq $dep -or [string](Get-UagProp $dep 'result') -ne 'ok') { return $null }
    $at = Get-UagDeployStepInstant -State $State
    if ($at -eq [datetime]::MinValue) { return $null }
    $ti = Get-UagProp $Plan 'TargetInfo'
    $vk = if ($null -ne $ti) { "$([string](Get-UagProp $ti 'HostName')):$([int](Get-UagProp $ti 'Port'))".ToLowerInvariant() } else { '' }
    return [ordered]@{ id = [string](Get-UagProp $Vm 'vm'); name = [string](Get-UagProp $Vm 'name'); vcenter = $vk; how = $How
                       deployAt = $at.ToString('o'); at = (Get-Date).ToString('o') }
}

function Save-UagNewVmRecord {
    # The record newVm written from the result of the seven checks (0.11.7):
    # when check 1 identified the VM on a proof (How 'new', 'replaced' or
    # 'folder'), whatever the result of the step, so every later step of the
    # row reads the VM by its id. Never for a VM taken as the only one of its
    # name (How 'only') nor for one read by its id already (How 'record').
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)]$Plan, $Result)
    $vm = Get-UagProp $Result 'Vm'
    if ($null -eq $vm -or [string](Get-UagProp $vm 'How') -notin @('new', 'replaced', 'folder')) { return }
    $st = Get-UagState -RunDir $RunDir -Name ([string]$Plan.Name)
    $rec = New-UagNewVmRecord -Vm ([pscustomobject]@{ vm = [string]$vm.Id; name = [string]$vm.Name }) -Plan $Plan -State $st -How ([string]$vm.How)
    if ($null -ne $rec) { $null = Write-UagState -RunDir $RunDir -Row $Plan.Row -Extra @{ newVm = $rec } }
}

function Get-UagNewVmRecord {
    # The record newVm when it counts (0.11.7): the deploy step of the row ok,
    # deployAt and the time of this step one instant to the second (the
    # record names the replacement of this deploy step, never one before
    # it), and the vCenter of the plan's target. Returns Id, Name, VCenter,
    # How and DeployAt; nothing otherwise.
    param($State, $Plan)
    $nv = if ($null -ne $State) { Get-UagProp $State 'newVm' } else { $null }
    if ($null -eq $nv -or -not [string](Get-UagProp $nv 'id')) { return $null }
    $dep = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
    if ($null -eq $dep -or [string](Get-UagProp $dep 'result') -ne 'ok') { return $null }
    $stepAt = Get-UagDeployStepInstant -State $State
    $recAt = ConvertTo-UagStateTime -Value (Get-UagProp $nv 'deployAt') -Default ([datetime]::MinValue)
    if ($stepAt -eq [datetime]::MinValue -or $recAt -eq [datetime]::MinValue) { return $null }
    $u = $recAt.ToUniversalTime()
    if ([datetime]::new($u.Year, $u.Month, $u.Day, $u.Hour, $u.Minute, $u.Second, [DateTimeKind]::Utc) -ne $stepAt) { return $null }
    $ti = Get-UagProp $Plan 'TargetInfo'
    $vk = if ($null -ne $ti) { "$([string](Get-UagProp $ti 'HostName')):$([int](Get-UagProp $ti 'Port'))".ToLowerInvariant() } else { '' }
    if (-not $vk -or ([string](Get-UagProp $nv 'vcenter')).ToLowerInvariant() -ne $vk) { return $null }
    return [pscustomobject]@{ Id = [string](Get-UagProp $nv 'id'); Name = [string](Get-UagProp $nv 'name'); VCenter = $vk; How = [string](Get-UagProp $nv 'how'); DeployAt = $recAt }
}

function Write-UagState {
    # Create or advance an appliance's state file. -Step records one step's
    # result (ok, failed, skipped, pending) with its detail and files; -State
    # moves the appliance; errors accumulate. Never a secret.
    #
    # Step results of the cycle in blocks (0.9.0):
    # - step deploy 'running': a child in flight, written before the launch
    #   (child.pid 0) and again after it (the pid). Every reader compares a
    #   step with 'ok', so 'running' is 'not ok' everywhere (the resume filter
    #   of main, Invoke-UagDeployMode, Invoke-UagCycleRow); Get-UagChildEvidence
    #   and Get-UagCycleRowOutcome read it as a child the run does not own.
    # - step cycle 'pending': the row was never launched (a timeout in its
    #   block, or a later block after a stop); its results row reads
    #   notAttempted and Get-UagCycleRowOutcome returns notAttempted.
    #   'attempted': the marker rewritten by Invoke-UagCycleBlock before the
    #   row's first stage, so the marker never outlives the attempt.
    # Top-level records (-Extra): release, quiesce, adminSaml, oldIdentity
    # (the export), oldVm = @{ name; id; powerStateBefore; renamedTo } (the
    # in-place rename and shutdown; every later lookup of the old VM is by
    # this id), block = @{ key; index; seq; pos } (the export, from the
    # plan's block fields) and child = @{ pid; startedAt; timedOut } (the
    # launch; Save-UagChildRecord keeps it and sets timedOut). -Extra
    # replaces a top-level record whole: a writer changing one field of a
    # record reads the row's state first and passes the record back complete.
    #
    # Steps and records of 0.10.0:
    # - step prepare 'ok' with the record prepared = @{ source; sourceSha256;
    #   file; fills; dropped }: the prepared INI of the row was written to
    #   deploy/<Name>/<vm>.prepared.ini (Save-UagPreparedIni); a resumed run
    #   reads this file again. No secret: a built target holds no password.
    # - step rename 'ok', 'skipped' (the VM carried the suffixed name
    #   already) or 'failed' (-RenameOld); oldVm.name stays the original
    #   name, oldVm.renamedTo is the suffixed name while the VM holds it.
    # - step shutdown 'failed' with 'shutdown declined' in its detail: the
    #   hard power-off was not allowed and the VM runs on.
    # - step guard 'failed': a VM under the INI's name stopped an in-place
    #   launch; no deploy step is written, since no child ran.
    # - step restore 'partial': the old VM serves again but keeps the
    #   suffixed name, or a hard power-off was declined while a guest
    #   shutdown vCenter accepted may still complete (the VM may power off by
    #   itself); Get-UagCycleRowOutcome reads it as action needed.
    # - step restore 'failed' after the step shutdown: the old VM could not
    #   be powered on again after another host answered on its addresses.
    # - leftoverVm = @{ id; name; powerState; at }: the VM a restore saw
    #   under the replacement's name after a failed child (id '' when none).
    #
    # Records and results of 0.10.1:
    # - oldVm gains drainQuiesced: this run quiesced the old appliance for
    #   -DrainSeconds. Set and written before the quiesce PUT; every writer
    #   passes the record back whole.
    # - drainRestore = @{ pending; result; detail }: an un-quiesce a restore
    #   run from the between-polls hook left for the block loop.
    # - importPut = @{ at; status; file; backup; ... }: the aggregate PUT of
    #   an import was accepted; a resume goes on at the settle poll.
    # - child gains launchIni: the path of the launch copy when it is not
    #   the row's deploy folder.
    # - step shutdown 'skipped': a launch stop of the block seen after the
    #   drain; the VM left running, the state exported.
    # - step restore 'failed' after the shutdown also covers an old VM left
    #   off with nothing deployed; 'partial' also covers a drained appliance
    #   not un-quiesced, or its un-quiesce pending.
    # - step restore 'skipped' also covers the check before an in-place
    #   verification (step 1c of the cycle row): the VMs not readable in
    #   vCenter after three tries, or the replacement and the old VM both
    #   powered on. Nothing else of the row is rewritten.
    # - child.launchIni is written before the launch (Save-UagChildLaunchRecord)
    #   and kept by Save-UagChildRecord, in Deploy and Cycle alike.
    # - 0.11.6: child gains vmName,
    #   the VM name of the plan the child was launched for; a resume refuses
    #   a row whose plan names another VM (Get-UagLaunchedNameProblem). Step
    #   guard 'failed' with step shutdown 'skipped' and no restore after it:
    #   the VM in the way was seen before the shutdown (Get-UagEarlyGuardStop).
    #   child.started = false marks the record of a launch which could not
    #   start (Get-UagChildNotStartedExtra): no child ran, and
    #   Test-UagRowLaunchSeen does not count the record.
    # - step deploy 'failed' before any shutdown also covers the admin SAML
    #   guard of the cycle import asked before anything is changed
    #   (Get-UagCycleAdminSamlConflict): no child ran.
    #
    # The IdP metadata repair offer (UAG-14582; section F2 of the script):
    # - step prepare lists, after the prepared INI, the re-wrapped copy of
    #   the admin IdP metadata (deploy/<Name>/<input stem>-rewrapped.xml), and
    #   its fill of [IDPExternalMetadataN] metadataXmlFile names the copy.
    # - step export lists a <name>-rewrapped.xml next to an exported IdP
    #   metadata XML when the run wrote one.
    # - step deploy 'failed' before any shutdown also covers the early stop
    #   for a CA:TRUE signing certificate in the export
    #   (Get-UagCycleIdpRepairConflict): no child ran.
    #
    # Records and steps of 0.11.7:
    # - nameSeen = @{ name; vcenter; at; by; ids; replaceable; kept;
    #   folderId; where }: what vCenter listed under the name of the new VM
    #   before its launch (Save-UagNameSeenRecord; by 'lookup' or 'guard').
    # - newVm = @{ id; name; vcenter; how; deployAt; at }: the VM check 1
    #   identified on a proof (New-UagNewVmRecord); it counts for the deploy
    #   step it names only (Get-UagNewVmRecord) and is cleared with importPut.
    # - oldVm gains inTarget ('no': the old VM sat outside the folder of a
    #   replacement under its own name; 'yes': inside it; '' not judged),
    #   folder (where it sat, in words) and afterChild ('present' or 'gone':
    #   the old VM read by its id past the child, step 1c of the cycle row).
    # - step guard 'failed' also covers Deploy and a cycle side by side: the
    #   name of a row let through on the per-folder ground was found taken,
    #   or the folder could not be confirmed, right before its launch.
    # - step untouched 'ok', 'failed' or 'skipped': the VMs kept outside the
    #   folder read by their ids after the child (Test-UagKeptVms).
    #
    # Records and steps of 0.11.22:
    # - step import 'running': written right before the first PUT of an import
    #   (Invoke-UagImportRow), with the state 'pending' (Import) or 'verified'
    #   (a cycle); the record of the import which ended replaces it. Read as
    #   not done everywhere: a resume imports the row again, or goes on at the
    #   settle poll when importPut says the PUT was accepted.
    # - exportInfo = @{ failedReads; osCompliance } (Get-UagExportRecord).
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)]$Row, [string]$State, [string]$Mode,
          [string]$Step, [string]$Result, [string]$Detail, [string[]]$Files, $Identity, [string]$ErrorText, [hashtable]$Extra)
    $p = Get-UagStatePath -RunDir $RunDir -Name $Row.Name
    $st = $null
    if (Test-Path -LiteralPath $p -PathType Leaf) { $st = Read-Utf8File -Path $p | ConvertFrom-Json -Depth 20 }
    if ($null -eq $st) {
        $st = [pscustomobject]@{
            name = $Row.Name; fqdn = $Row.Fqdn; environment = $Row.Environment; port = $Row.Port
            mode = $Mode; state = 'pending'; updated = ''
            steps = [pscustomobject]@{}
            identity = $null; errors = @()
        }
    }
    if ($State) {
        if ($State -notin $script:UagStates) { throw "unknown state '$State'" }
        $st.state = $State
    }
    if ($Step) {
        $rec = [pscustomobject]@{ result = $Result; at = (Get-Date).ToString('o'); detail = (Protect-Text "$Detail"); files = @($Files | Where-Object { $_ }) }
        if ($st.steps.PSObject.Properties[$Step]) { $st.steps.$Step = $rec } else { $st.steps | Add-Member -NotePropertyName $Step -NotePropertyValue $rec }
    }
    if ($null -ne $Identity) { $st.identity = $Identity }
    if ($Extra) {
        # Top-level records of the cycle:
        # release, quiesce, adminSaml, oldIdentity, oldVm, block, child; each
        # replaced whole (see the header comment).
        foreach ($k in $Extra.Keys) {
            if ($st.PSObject.Properties[$k]) { $st.$k = $Extra[$k] } else { $st | Add-Member -NotePropertyName $k -NotePropertyValue $Extra[$k] }
        }
    }
    if ($ErrorText) { $st.errors = @($st.errors) + @(Protect-Text $ErrorText) }
    $st.updated = (Get-Date).ToString('o')
    Write-UagRecordFile -Path $p -Text ($st | ConvertTo-Json -Depth 20)
    return $st
}

function Read-UagRunManifest {
    param([Parameter(Mandatory)][string]$RunDir)
    $p = Join-Path $RunDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "no manifest.json in $RunDir; not a run folder of this script" }
    return (Read-Utf8File -Path $p | ConvertFrom-Json -Depth 10)
}

function Write-UagRunManifestParameter {
    # 0.11.2: a decision taken on a resume joins the parameters of the run in
    # manifest.json, so the next resume takes it back as it takes the ones of
    # the start (the answer to the into-service question of a Deploy run
    # written by an earlier version, or a switch first given on a resume).
    # Names and values only, never a secret. A manifest which cannot be
    # written is one note: the run goes on, and the next resume asks again.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][hashtable]$Values)
    try {
        $p = Join-Path $RunDir 'manifest.json'
        $m = Read-UagRunManifest -RunDir $RunDir
        $table = [ordered]@{}
        foreach ($prop in $m.PSObject.Properties) { $table[$prop.Name] = $prop.Value }
        $pars = [ordered]@{}
        $have = Get-UagProp $m 'parameters'
        if ($null -ne $have) { foreach ($prop in $have.PSObject.Properties) { $pars[$prop.Name] = $prop.Value } }
        foreach ($k in @($Values.Keys)) { $pars[[string]$k] = $Values[$k] }
        $table['parameters'] = $pars
        Write-UagRecordFile -Path $p -Text ($table | ConvertTo-Json -Depth 10)
    } catch {
        Write-UiNote "  [note] the manifest of the run could not take the decision of this resume ($(Protect-Text ([string]$_.Exception.Message))); the next resume asks again"
    }
}

function Write-UagResults {
    # results.csv and results.json: one row per appliance and step.
    # 0.10.3: the rows are the whole run (Get-UagRunResults), so one column
    # follows the nine of before: Process, 'this' for a step of the process
    # which wrote the file and 'earlier' for a step an earlier process of the
    # run recorded in a state file. A state file keeps no duration: the
    # DurationSec of such a row is the one the earlier process wrote into
    # its own results, and empty (null in the JSON) where it wrote none:
    # unknown, never 0. A row without the property (a caller of before) reads 'this'. A run
    # with no row yet writes the header line alone, and [] as its JSON.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results)
    $rows = @($Results | ForEach-Object {
        $proc = [string](Get-UagProp $_ 'Process')
        [pscustomobject]@{ Name = $_.Name; Environment = $_.Environment; Fqdn = $_.Fqdn; Step = $_.Step; Result = $_.Result
                           DurationSec = $_.DurationSec; Evidence = (@($_.Files) -join ';'); Detail = (Protect-Text "$($_.Detail)"); Timestamp = $_.Timestamp
                           Process = $(if ($proc) { $proc } else { 'this' }) }
    })
    # 0.11.15: no -NoTypeInformation. PowerShell 6 and later write no type line by default, and 7.7
    # marks the parameter obsolete with a warning on the console of every run.
    # A cell a spreadsheet would read as a formula gets a leading apostrophe (a name of the workbook,
    # the text of a server); the JSON keeps the text as it is.
    $csvRows = @($rows | ForEach-Object {
        $o = [ordered]@{}
        foreach ($pp in $_.PSObject.Properties) { $o[$pp.Name] = $(if ($pp.Value -is [string] -and $pp.Value -match '^[=+\-@\t\r]') { "'" + $pp.Value } else { $pp.Value }) }
        [pscustomobject]$o
    })
    $csv = if ($csvRows.Count -gt 0) { ($csvRows | ConvertTo-Csv) -join [Environment]::NewLine }
           else { '"Name","Environment","Fqdn","Step","Result","DurationSec","Evidence","Detail","Timestamp","Process"' }
    # Each file is written whatever became of the other (a results.csv held
    # open by a spreadsheet no longer costs the run its results.json); the first failure is the caller's.
    $firstError = $null
    try { Write-Utf8File -Path (Join-Path $RunDir 'results.csv') -Text $csv } catch { $firstError = $_ }
    try { Write-Utf8File -Path (Join-Path $RunDir 'results.json') -Text $(if ($rows.Count -gt 0) { $rows | ConvertTo-Json -Depth 5 } else { '[]' }) } catch { if ($null -eq $firstError) { $firstError = $_ } }
    if ($null -ne $firstError) { throw $firstError }
}

function Write-UagRunLog {
    param([string]$RunDir, [string]$Text)
    if (-not $RunDir) { return }
    try { Add-Content -LiteralPath (Join-Path $RunDir 'run.log') -Value "$(Get-Date -Format s) $(ConvertTo-UiPlainText -Text (Protect-Text $Text))" -Encoding utf8 } catch { $null = $_ }
}

# ---- The records of a run (0.10.3) --------------------------
# A person reading a run folder after a failure should not have to know which
# of six files answers which question. Five things are kept, all in the run
# folder: results.csv and results.json with every step of the whole run
# (Get-UagRunResults), summary.txt (Get-UagRunSummaryLines: what ran, where
# each row stands, what failed and what to do next, which file answers which
# question), console.log (section A) and errors.log, the error log, on by
# default (Open-UagErrorLog). They are written at every end of a run and at
# every stop the script can still run code at (Complete-UagRunRecords, called
# from the finally of main): the normal end, an error once the run folder
# exists, Ctrl+C. Nothing is written before the run folder exists, so a dry
# run writes none of them.
#
# $script:UagRunRows notes every result row the moment it is made, with the
# time (Add-UagRunRow): a mode hands its rows to main only when it returns,
# so a run stopped inside one would lose the rows of the steps it finished,
# and with them the durations no state file keeps.
# $script:UagRunRecords is $null until the records of this process are open
# (Open-UagRunRecords); then a table: RunDir, Mode, Resumed (this process
# resumes the run), ResultsWritten (the normal end wrote the results) and
# Completed (Complete-UagRunRecords ran).
$script:UagRunRows = [System.Collections.Generic.List[object]]::new()
$script:UagRunRecords = $null
# The standing of a row in the words of the console and of the summary.
$script:UagStandingWords = @{ done = 'done'; failed = 'failed'; review = 'for review'; actionNeeded = 'action needed'; notAttempted = 'not attempted'; inProgress = 'in progress' }

function Add-UagRunRow {
    # One result row noted with the time it was made; the row comes back as
    # it is, so a caller wraps the row it adds to its own list.
    param([Parameter(Mandatory)]$Row)
    $script:UagRunRows.Add([pscustomobject]@{ Row = $Row; At = (Get-Date) })
    return $Row
}

function ConvertTo-UagLocalTime {
    # A time of a state file as local time. ConvertFrom-Json hands a time
    # written with an offset back as local time and one ending in Z as UTC;
    # one with neither is taken as local.
    param([datetime]$Value)
    if ($Value.Kind -eq [DateTimeKind]::Utc) { return $Value.ToLocalTime() }
    return $Value
}

function Get-UagStateSteps {
    # The step records of one state object, oldest first: Step, Result, At
    # (a [datetime]; Known is $false when the record holds no readable
    # time), Detail and Files. What a step record carries is all there is
    # here: its result, the time it was written, its detail and its files.
    # It carries no duration and no start time, and one record per step
    # name: a step run a second time replaces its record. Two records of
    # one instant come in the order of the steps of a row. Pure.
    param($State)
    $rank = @{ prepare = 0; export = 1; rename = 2; shutdown = 3; guard = 4; deploy = 5; restore = 6; verify = 7; import = 8; verify2 = 9; cutover = 10; cycle = 11 }
    $steps = Get-UagProp $State 'steps'
    if ($null -eq $steps -or $steps -is [string] -or $steps -is [System.Collections.IDictionary]) { return @() }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($p in @($steps.PSObject.Properties)) {
        $s = $p.Value
        if ($null -eq $s) { continue }
        $at = ConvertTo-UagStateTime -Value (Get-UagProp $s 'at') -Default ([datetime]::MinValue)
        $out.Add([pscustomobject]@{ Step = [string]$p.Name; Result = [string](Get-UagProp $s 'result'); At = $at; Known = ($at -ne [datetime]::MinValue)
                                     Detail = [string](Get-UagProp $s 'detail'); Files = @(@(Get-UagProp $s 'files') | Where-Object { $_ } | ForEach-Object { [string]$_ })
                                     Rank = $(if ($rank.ContainsKey([string]$p.Name)) { [int]$rank[[string]$p.Name] } else { 99 }) })
    }
    return @($out | Sort-Object -Stable -Property @{ Expression = { if ($_.Known) { $_.At.ToUniversalTime() } else { [datetime]::MinValue } } }, @{ Expression = { $_.Rank } })
}

function Get-UagRunStates {
    # The state objects of a run folder: the rows of its manifest in their
    # order, then every other state file (a row added to the workbook before
    # a resume of a version before 0.11.6, which took such a row in; since
    # 0.11.6 a resume leaves it out), by file name. A file which cannot be
    # read is left out.
    param([Parameter(Mandatory)][string]$RunDir)
    $out = [System.Collections.Generic.List[object]]::new()
    $taken = @{}
    $names = @()
    try { $names = @(@(Get-UagProp (Read-UagRunManifest -RunDir $RunDir) 'appliances') | ForEach-Object { [string](Get-UagProp $_ 'name') } | Where-Object { $_ }) } catch { $names = @() }
    foreach ($n in $names) {
        try {
            $leaf = (Split-Path -Leaf (Get-UagStatePath -RunDir $RunDir -Name $n)).ToLowerInvariant()
            if ($taken.ContainsKey($leaf)) { continue }
            $st = Get-UagState -RunDir $RunDir -Name $n
            if ($null -ne $st) { $out.Add($st); $taken[$leaf] = $true }
        } catch { $null = $_ }
    }
    $dir = Join-Path $RunDir 'state'
    if (Test-Path -LiteralPath $dir -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object Name)) {
            if ($taken.ContainsKey($f.Name.ToLowerInvariant())) { continue }
            try {
                $st = Read-Utf8File -Path $f.FullName | ConvertFrom-Json -Depth 20
                if ($null -ne $st -and [string](Get-UagProp $st 'name')) { $out.Add($st) }
            } catch { $null = $_ }
        }
    }
    return @($out)
}

function Get-UagWrittenResults {
    # The rows of results.json as a process of the run wrote them (the
    # file of one row holds one object, an empty run an empty list); none
    # when the file is missing or cannot be read.
    param([Parameter(Mandatory)][string]$RunDir)
    $p = Join-Path $RunDir 'results.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @() }
    try { return @(Read-Utf8File -Path $p | ConvertFrom-Json -Depth 5 | Where-Object { $null -ne $_ }) } catch { return @() }
}

function Get-UagRunResults {
    # The results of the whole run: the rows of this process (-Rows, as the
    # modes made them) and, from the state files of the run folder, every
    # step this process has no row for. A step record written before this
    # process started (-ProcessStarted) is a step of an earlier process of
    # the run: its row reads Process 'earlier', and every row of this
    # process reads 'this'. A record written by this process without a row
    # of its own is a row too (the prepared INI of a row; a child in flight
    # when the run was stopped: step deploy, result running). A row made
    # from a state file takes what the record holds, the result, the detail,
    # the files and the time it was written, and nothing else. A state file
    # keeps no duration, so the DurationSec of such a row is $null, with one
    # source which is on record: the results the earlier process wrote
    # itself (-Previous; not given, results.json of the run folder as it
    # stands). A duration is taken from there only for the very step the
    # state record describes: the same row, step and result, written within
    # ten seconds after the record (a row is made right after its state
    # write; a step run again later has a later record and takes nothing).
    # An earlier process which wrote no results (killed) leaves the
    # duration empty: unknown, never 0, never a guess. The step
    # 'cycle' is a marker, not a step: 'pending' on a row not done is the
    # row never launched (result notAttempted), any other value is left
    # out. Order: the earlier steps by their time, then the rows of this
    # process in the order they were made, a row made from a state file
    # among them by its time (the times of Add-UagRunRow). Returns objects
    # with Name, Environment, Fqdn, Step, Result, DurationSec, Files,
    # Detail, Timestamp and Process. A record of the replacement before the
    # one the row holds now (Test-UagStepCurrent) reads 'superseded'.
    param([Parameter(Mandatory)][string]$RunDir, [AllowEmptyCollection()][AllowNull()][object[]]$Rows = @(), [datetime]$ProcessStarted = $script:RunStarted,
          [AllowEmptyCollection()][AllowNull()][object[]]$Previous)
    $started = $ProcessStarted.ToUniversalTime()
    $prev = if ($PSBoundParameters.ContainsKey('Previous')) { @(@($Previous) | Where-Object { $null -ne $_ }) } else { @(Get-UagWrittenResults -RunDir $RunDir) }
    $mine = @(@($Rows) | Where-Object { $null -ne $_ })
    $have = @{}
    foreach ($r in $mine) { $have["$([string]$r.Name)`n$([string]$r.Step)"] = $true }
    $earlier = [System.Collections.Generic.List[object]]::new()
    $late = [System.Collections.Generic.List[object]]::new()
    foreach ($st in @(Get-UagRunStates -RunDir $RunDir)) {
        $name = [string](Get-UagProp $st 'name')
        $word = [string](Get-UagProp $st 'state')
        foreach ($s in @(Get-UagStateSteps -State $st)) {
            $result = [string]$s.Result
            if ($s.Step -eq 'cycle') {
                if ($result -ne 'pending' -or $word -eq 'done') { continue }
                $result = 'notAttempted'
            }
            $isEarlier = (-not $s.Known) -or ($s.At.ToUniversalTime() -lt $started)
            if (-not $isEarlier -and $have.ContainsKey("$name`n$($s.Step)")) { continue }
            $duration = $null
            if ($isEarlier -and $s.Known) {
                foreach ($p in $prev) {
                    if ([string](Get-UagProp $p 'Name') -ne $name -or [string](Get-UagProp $p 'Step') -ne [string]$s.Step -or [string](Get-UagProp $p 'Result') -ne $result) { continue }
                    $d = Get-UagProp $p 'DurationSec'
                    if ($null -eq $d -or "$d" -eq '') { continue }
                    $pt = ConvertTo-UagStateTime -Value (Get-UagProp $p 'Timestamp') -Default ([datetime]::MinValue)
                    if ($pt -eq [datetime]::MinValue) { continue }
                    $delta = ($pt.ToUniversalTime() - $s.At.ToUniversalTime()).TotalSeconds
                    if ($delta -ge -2 -and $delta -le 10) { try { $duration = [double]$d } catch { $duration = $null } }
                }
            }
            # 0.10.3: a record of the replacement before the one the row holds now (Test-UagStepCurrent:
            # older than the deploy step) counts for nothing in the loops; its row says so.
            $detailText = [string]$s.Detail
            if ($result -ne 'superseded' -and -not (Test-UagStepCurrent -State $st -Step ([string]$s.Step))) {
                $result = 'superseded'
                $detailText = "recorded for the replacement before the last deploy step; not counted, the step runs again: $detailText"
            }
            $row = [pscustomobject]@{ Name = $name; Environment = [string](Get-UagProp $st 'environment'); Fqdn = [string](Get-UagProp $st 'fqdn'); Step = [string]$s.Step; Result = $result
                                      DurationSec = $duration; Files = @($s.Files); Detail = $detailText
                                      Timestamp = $(if ($s.Known) { (ConvertTo-UagLocalTime -Value $s.At).ToString('s') } else { '' })
                                      Process = $(if ($isEarlier) { 'earlier' } else { 'this' }); At = $s.At }
            if ($isEarlier) { $earlier.Add($row) } else { $late.Add($row) }
        }
    }
    $out = [System.Collections.Generic.List[object]]::new()
    $emit = { param($r) $out.Add([pscustomobject]@{ Name = $r.Name; Environment = $r.Environment; Fqdn = $r.Fqdn; Step = $r.Step; Result = $r.Result; DurationSec = $r.DurationSec
                                                    Files = @($r.Files); Detail = $r.Detail; Timestamp = $r.Timestamp; Process = [string](Get-UagProp $r 'Process') }) }
    foreach ($r in @($earlier | Sort-Object -Stable -Property @{ Expression = { $_.At.ToUniversalTime() } })) { & $emit $r }
    $lateSorted = @($late | Sort-Object -Stable -Property @{ Expression = { $_.At.ToUniversalTime() } })
    $journal = @($script:UagRunRows)
    $li = 0; $jp = 0
    foreach ($r in $mine) {
        $t = $null
        for ($k = $jp; $k -lt $journal.Count; $k++) { if ([object]::ReferenceEquals($journal[$k].Row, $r)) { $t = [datetime]$journal[$k].At; $jp = $k + 1; break } }
        if ($null -eq $t) {
            $t = [datetime]::MaxValue
            try { if ([string]$r.Timestamp) { $t = [datetime]::Parse([string]$r.Timestamp, [cultureinfo]::InvariantCulture) } } catch { $t = [datetime]::MaxValue }
        }
        $tu = if ($t -eq [datetime]::MaxValue) { $t } else { $t.ToUniversalTime() }
        while ($li -lt $lateSorted.Count -and $lateSorted[$li].At.ToUniversalTime() -le $tu) { & $emit $lateSorted[$li]; $li++ }
        $out.Add([pscustomobject]@{ Name = $r.Name; Environment = $r.Environment; Fqdn = $r.Fqdn; Step = $r.Step; Result = $r.Result; DurationSec = $r.DurationSec
                                     Files = @($r.Files); Detail = $r.Detail; Timestamp = $r.Timestamp; Process = 'this' })
    }
    while ($li -lt $lateSorted.Count) { & $emit $lateSorted[$li]; $li++ }
    return @($out)
}

function Get-UagRowStanding {
    # Where one row of a run stands, from its state object alone. Pure but
    # for the look whether an evidence file is still there. Standing: done;
    # failed (a step stopped the row); review (an import read back with
    # differences, or did not settle); actionNeeded (the script cannot tell
    # the state is safe: Get-UagCycleRowOutcome names the cases);
    # notAttempted (the run stopped before the row started); inProgress (a
    # step of the row ran and the row is neither done nor failed: the run
    # was stopped inside it). The cycle takes the outcome of
    # Get-UagCycleRowOutcome; the other modes read the state word. Step is
    # the step which decides the standing (the step which failed, the
    # import for a review, the restore or the child for an action needed,
    # else the last step) with its Result; Reason is its detail; File is the
    # file to open first (the transcript of the child for a deploy, the
    # diff for an import, checks.json for a verification, cutover.txt for
    # the cut-over, when the step recorded it and it is there; else the
    # state file of the row); Restore says what the restore of an in-place
    # row did after a failed step; OldVm says the old VM of an in-place row
    # is powered off (the run stopped past its shutdown and nothing has put
    # it back); LastStep and LastResult are the newest step of the row.
    # 0.11.2, -IntoService (Deploy): the run puts its appliances into service,
    # so a row verified whose step 'service' is not ok is not done yet: in
    # progress (the run ended between the two), or failed at 'service'.
    param([Parameter(Mandatory)][string]$Mode, [Parameter(Mandatory)]$State, [string]$RunDir = '', [bool]$IntoService)
    $name = [string](Get-UagProp $State 'name')
    $word = [string](Get-UagProp $State 'state')
    $steps = @(Get-UagStateSteps -State $State)
    $real = @($steps | Where-Object { $_.Step -notin @('cycle', 'prepare') })
    $byName = @{}
    foreach ($s in $steps) { $byName[[string]$s.Step] = $s }
    $standing = 'notAttempted'
    switch ($Mode) {
        'Cycle' {
            $o = [string](Get-UagCycleRowOutcome -State $State)
            if ($o -in @('done', 'review', 'actionNeeded', 'failed', 'notAttempted')) { $standing = $o }
            elseif ($real.Count -gt 0) { $standing = 'inProgress' }
        }
        'Export' { if ($word -eq 'exported') { $standing = 'done' } elseif ($word -eq 'failed') { $standing = 'failed' } }
        'Verify' { if ($word -eq 'verified') { $standing = 'done' } elseif ($word -eq 'failed') { $standing = 'failed' } }
        'Deploy' {
            # A child left running after -ChildTimeoutMinutes may still upload
            # and still writes its transcript. The row is an action needed, as in a cycle: it is
            # never told to resume at once, and no line of its transcript is read.
            $depStep = $byName['deploy']; $childRec = Get-UagProp $State 'child'
            $svcStep = $byName['service']
            if ($word -eq 'verified') { $standing = if ($IntoService -and -not ($svcStep -and $svcStep.Result -eq 'ok')) { 'inProgress' } else { 'done' } }
            elseif ($depStep -and $depStep.Result -eq 'failed' -and $childRec -and (Get-UagProp $childRec 'timedOut') -eq $true) { $standing = 'actionNeeded' }
            elseif ($word -eq 'failed') { $standing = 'failed' }
            elseif ($real.Count -gt 0) { $standing = 'inProgress' }
        }
        'Import' {
            if ($word -eq 'imported') { $standing = 'done' } elseif ($word -eq 'importedWithDifferences') { $standing = 'review' } elseif ($word -eq 'failed') { $standing = 'failed' }
            # 0.11.22: stopped while its PUT was under way (step import 'running'); such a row read as
            # not attempted, although the appliance may have been changed.
            elseif ($null -ne (Get-UagProp $State 'importPut') -or ($byName['import'] -and [string]$byName['import'].Result -eq 'running')) { $standing = 'inProgress' }
        }
        default { if ($word -eq 'done') { $standing = 'done' } elseif ($word -eq 'failed') { $standing = 'failed' } elseif ($real.Count -gt 0) { $standing = 'inProgress' } }
    }
    # 0.11.7: the step untouched (the check after a child, Test-UagKeptVms) is
    # written after the deploy step and says nothing about where the row stands; 'What failed'
    # names it in a block of its own. It never decides the standing, nor is it the last step.
    $last = $real | Where-Object { $_.Step -ne 'untouched' } | Select-Object -Last 1
    $decisive = $null
    switch ($standing) {
        'review' { $decisive = $byName['import'] }
        'failed' {
            $decisive = $real | Where-Object { $_.Result -eq 'failed' -and $_.Step -notin @('restore', 'untouched') } | Select-Object -Last 1
            if ($null -eq $decisive) { $decisive = $real | Where-Object { $_.Result -eq 'failed' } | Select-Object -Last 1 }
        }
        'actionNeeded' {
            $dep = $byName['deploy']; $res = $byName['restore']; $child = Get-UagProp $State 'child'
            if ($dep -and $dep.Result -eq 'failed' -and $child -and (Get-UagProp $child 'timedOut') -eq $true) { $decisive = $dep }
            elseif ($res -and $res.Result -in @('skipped', 'failed', 'partial')) { $decisive = $res }
            elseif ($dep -and $dep.Result -eq 'running') { $decisive = $dep }
        }
        'notAttempted' { $c = $byName['cycle']; if ($c -and $c.Result -eq 'pending') { $decisive = $c } }
    }
    if ($null -eq $decisive -and $standing -ne 'notAttempted') { $decisive = $last }
    $reason = if ($decisive) { [string]$decisive.Detail } else { '' }
    if ($decisive -and $decisive.Step -eq 'deploy' -and $decisive.Result -eq 'running') { $reason = "the uagdeploy child of this row was running when the run stopped ($reason)" }
    if ($decisive -and $decisive.Step -eq 'import' -and $decisive.Result -eq 'running' -and $null -ne (Get-UagProp $State 'importPut')) { $reason = "$reason. The appliance accepted the aggregate PUT; the settle poll and the read-back did not end" }
    if (-not $decisive -and $standing -eq 'inProgress') {
        $put = Get-UagProp $State 'importPut'
        if ($null -ne $put) { $reason = 'the appliance accepted the aggregate PUT; the settle poll and the read-back did not run' }
    }
    if (-not $reason -and $standing -in @('failed', 'actionNeeded')) { $reason = [string](@(Get-UagProp $State 'errors') | Where-Object { $_ } | Select-Object -Last 1) }
    $restore = ''
    $res = $byName['restore']
    if ($standing -eq 'failed' -and $res -and $decisive -and $res.Step -ne $decisive.Step -and $res.At.ToUniversalTime() -ge $decisive.At.ToUniversalTime()) { $restore = "$($res.Result): $($res.Detail)" }
    # In place, a row stopped past its shutdown with no restore since: the old VM is off and its replacement not in service yet.
    $oldVm = ''
    $sd = $byName['shutdown']
    # A row FAILED past its shutdown too (a verification, the import, the step
    # into service): its old VM is off and its replacement not in service, and the block said nothing.
    if ($standing -in @('inProgress', 'actionNeeded', 'failed') -and $sd -and $sd.Result -eq 'ok' -and (-not $res -or $res.At.ToUniversalTime() -lt $sd.At.ToUniversalTime())) {
        $oldVm = "powered off by this run$(if ($sd.Known) { ' at ' + (ConvertTo-UagLocalTime -Value $sd.At).ToString('HH:mm:ss') }); the row is back in service only when its replacement is, or when a resume powers the old VM on again"
    }
    $file = ''
    if ($decisive) {
        $want = switch ([string]$decisive.Step) { 'deploy' { '*.transcript.txt' } 'import' { '*.diff.txt' } 'verify' { 'checks.json' } 'verify2' { 'checks.json' } 'cutover' { 'cutover.txt' } 'service' { 'checks.json' } default { '' } }
        if ($want) { $file = [string](@($decisive.Files) | Where-Object { $_ -and (Split-Path -Leaf $_) -like $want -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1) }
        # 0.11.2: a way into service which failed before its checks ran has the lines of the un-quiesce.
        if (-not $file -and [string]$decisive.Step -eq 'service') { $file = [string](@($decisive.Files) | Where-Object { $_ -and (Split-Path -Leaf $_) -eq 'into-service.txt' -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1) }
    }
    # 0.10.3: what the transcript of a failed child says (Get-UagTranscriptExcerpt). Only for a
    # child with a verdict: its transcript was scrubbed then. A child in flight, or one left
    # running after its time, may still write its file, and no line of it is read.
    $says = @()
    $childOfRow = Get-UagProp $State 'child'
    $leftRunning = [bool]($childOfRow -and (Get-UagProp $childOfRow 'timedOut') -eq $true)
    if ($standing -eq 'failed' -and -not $leftRunning -and $decisive -and [string]$decisive.Step -eq 'deploy' -and [string]$decisive.Result -eq 'failed' -and $file -and (Split-Path -Leaf $file) -like '*.transcript.txt') {
        $says = @(Get-UagTranscriptExcerpt -Path $file)
    }
    if (-not $file -and $RunDir -and $name) { try { $file = Get-UagStatePath -RunDir $RunDir -Name $name } catch { $file = '' } }
    return [pscustomobject]@{ Name = $name; Fqdn = [string](Get-UagProp $State 'fqdn'); Standing = $standing; State = $word; Says = @($says)
                              Step = $(if ($decisive) { [string]$decisive.Step } else { '' }); StepResult = $(if ($decisive) { [string]$decisive.Result } else { '' })
                              Reason = (($reason -replace '\s+', ' ').Trim()); File = $file; Restore = (($restore -replace '\s+', ' ').Trim()); OldVm = $oldVm
                              LastStep = $(if ($last) { [string]$last.Step } else { '' }); LastResult = $(if ($last) { [string]$last.Result } else { '' }) }
}

function Get-UagRunStandings {
    # The standing of every row of a run folder (Get-UagRowStanding), in the
    # order of the run.
    #
    # A state file which cannot be read is a row too, an
    # action needed naming the file. Left out, the section of a stopped run
    # said every row of the run was done.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Mode)
    $out = [System.Collections.Generic.List[object]]::new()
    # 0.11.2: whether a Deploy run puts its appliances into service is in its manifest (a switch
    # or the answer to the one question); a manifest which cannot be read says no.
    $intoService = $false
    if ($Mode -eq 'Deploy') { try { $intoService = [bool]((Get-UagProp (Get-UagProp (Read-UagRunManifest -RunDir $RunDir) 'parameters') 'IntoService') -eq $true) } catch { $intoService = $false } }
    foreach ($st in @(Get-UagRunStates -RunDir $RunDir)) { $out.Add((Get-UagRowStanding -Mode $Mode -State $st -RunDir $RunDir -IntoService $intoService)) }
    foreach ($f in @(Get-UagUnreadableStateFiles -RunDir $RunDir)) {
        $out.Add([pscustomobject]@{ Name = [IO.Path]::GetFileNameWithoutExtension([string]$f); Fqdn = ''; Standing = 'actionNeeded'; State = ''; Says = @()
                                    Step = ''; StepResult = ''; File = [string]$f; Restore = ''; OldVm = ''; LastStep = ''; LastResult = ''
                                    Reason = 'the state file of this row cannot be read, so the script cannot tell where the row stands, and a resume cannot either. Check the appliance and its VMs in vCenter by hand; put the file back from a copy when there is one' })
    }
    return @($out)
}

function Get-UagUnreadableStateFiles {
    # The state files of a run folder which cannot be read as a state: not
    # JSON, or JSON without a name. Full paths, by file name. Never throws.
    param([Parameter(Mandatory)][string]$RunDir)
    $bad = [System.Collections.Generic.List[string]]::new()
    try {
        $dir = Join-Path $RunDir 'state'
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return @() }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object Name)) {
            $good = $false
            try { $st = Read-Utf8File -Path $f.FullName | ConvertFrom-Json -Depth 20; $good = [bool]($null -ne $st -and [string](Get-UagProp $st 'name')) } catch { $good = $false }
            if (-not $good) { $bad.Add($f.FullName) }
        }
    } catch { $null = $_ }
    return @($bad)
}

function Get-UagResumeCommand {
    # The command which resumes a run, as it is typed: the script as the
    # command line of a guided run names it, -Resume with the run folder in
    # single quotes (a quote inside doubled) and -Apply for a mode which
    # changes something. Passwords and credentials are asked for again by
    # the resume; nothing of them is in the line. Returns Units (the parts
    # a line break may fall between) and Line.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Mode)
    $name = Get-UagGuideScriptName
    $quoted = ConvertTo-UagGuideArgument -Text $name
    $units = [System.Collections.Generic.List[string]]::new()
    $units.Add($(if ($quoted -ne $name) { "& $quoted" } else { $name }))
    $units.Add("-Resume '" + ($RunDir -replace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'")
    if ($Mode -in @('Import', 'Deploy', 'Cycle')) { $units.Add('-Apply') }
    return [pscustomobject]@{ Units = @($units); Line = ($units -join ' ') }
}

function Get-UagCommandLines {
    # A command given as units, on lines of -Width at most behind -Indent:
    # a unit is never cut, a continued line ends in the backtick and the
    # lines after the first sit four columns deeper. A unit longer than a
    # line stands on a line of its own, whole: a path cut in two would be a
    # command which no longer runs.
    param([Parameter(Mandatory)][string[]]$Units, [int]$Width = 78, [string]$Indent = '    ')
    $lines = [System.Collections.Generic.List[string]]::new()
    $cur = ''
    foreach ($u in $Units) {
        if (-not $cur) { $cur = $Indent + $u; continue }
        if (("$cur $u").Length + 2 -le $Width) { $cur = "$cur $u"; continue }
        $lines.Add("$cur ``")
        $cur = $Indent + '    ' + $u
    }
    if ($cur) { $lines.Add($cur) }
    return @($lines)
}

function Get-UagWhatFailedLines {
    # The section 'What failed' as lines laid out for -Width: one block per
    # row which is not done (failed, for review, action needed, or in
    # progress when the run was stopped): its name with its standing and
    # step, the reason, the file to open (by its path under the run
    # folder), what the restore did for a failed in-place row, and what to
    # do next. The rows not attempted are one line together. Last, unless
    # -NoResume, the command which resumes the run. Nothing at all when
    # every row is done, but for a step untouched failed in the process
    # whose launches it stopped (0.11.7). What to do next follows the
    # table 'The results of the rows' of the guide: a failed row is fixed
    # and resumed; a review
    # starts with the diff; an action needed is the by-hand steps its own
    # reason names, then the resume. Returns objects with Kind (warn or
    # note for the head line of a block, text, cmd, blank) and Text; no
    # color, no secret but what the state files hold, which is masked.
    param([AllowEmptyCollection()][object[]]$Standings = @(), [Parameter(Mandatory)][string]$Mode, [Parameter(Mandatory)][string]$RunDir, [int]$Width = 0, [switch]$NoResume)
    if ($Width -le 0) { $Width = $script:UiWidth }
    $out = [System.Collections.Generic.List[object]]::new()
    $add = { param([string]$kind, [string]$text) $out.Add([pscustomobject]@{ Kind = $kind; Text = $text }) }
    $item = {
        # One labelled item of a block: the label in a column of nine, the text wrapped under itself.
        param([string]$label, [string]$text)
        $pad = '    ' + (' ' * 9)
        $w = @(Get-WrappedLines -Text $text -Width $Width -Indent $pad)
        for ($i = 0; $i -lt $w.Count; $i++) { if ($i -eq 0) { & $add 'text' ('    ' + $label.PadRight(9) + $w[0].Substring($pad.Length)) } else { & $add 'text' $w[$i] } }
    }
    $rel = { param([string]$t) return (Format-UiRunPath -Text (Protect-Text $t) -RunDir $RunDir) }
    # A value inside a command of the Next item, as it is typed: in single quotes, a quote inside doubled.
    $quote = { param([string]$t) return ("'" + ($t -replace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'") }
    $open = @($Standings | Where-Object { $_.Standing -in @('failed', 'review', 'actionNeeded', 'inProgress') })
    $never = @($Standings | Where-Object { $_.Standing -eq 'notAttempted' })
    # 0.11.7 (Test-UagKeptVms): a row whose step untouched failed, whatever its standing: a VM kept
    # outside the folder of its new VM was gone after its child, and the run launched nothing after it.
    # 0.11.7: named while it has something to say, in the process which stopped
    # its launches ($script:UagLaunchStop) or while a row of the run is not done; a run whose rows are
    # all done later ends with nothing left to resume, and its records agree with its exit code.
    $untouched = @(foreach ($s0 in @($Standings)) {
        $st0 = $null
        try { $st0 = Get-UagState -RunDir $RunDir -Name ([string]$s0.Name) } catch { $st0 = $null }
        $u0 = Get-UagProp (Get-UagProp $st0 'steps') 'untouched'
        if ($null -ne $u0 -and [string](Get-UagProp $u0 'result') -eq 'failed') { [pscustomobject]@{ Name = [string]$s0.Name; Detail = [string](Get-UagProp $u0 'detail') } }
    })
    $rowsLeft = ($open.Count -gt 0 -or $never.Count -gt 0)
    if (-not $rowsLeft -and -not $script:UagLaunchStop) { $untouched = @() }
    if ($open.Count -eq 0 -and $never.Count -eq 0 -and $untouched.Count -eq 0) { return @() }
    $resumable = 0
    foreach ($s in $open) {
        if ($out.Count -gt 0) { & $add 'blank' '' }
        $step = if ($s.Step) { [string]$s.Step } else { [string]$s.LastStep }
        $head = switch ([string]$s.Standing) {
            'failed' { "failed$(if ($step) { " at $step" })" }
            'review' { "for review$(if ($step) { " after $step" })" }
            'actionNeeded' { "action needed$(if ($step) { " at $step" })" }
            default { "in progress$(if ($s.LastStep) { ", last step $($s.LastStep) ($($s.LastResult))" }): the run ended before the row did" }
        }
        & $add $(if ($s.Standing -in @('failed', 'actionNeeded')) { 'warn' } else { 'note' }) "  $($s.Name): $head"
        # A row in progress has no reason: the item is what its last step recorded.
        if ($s.Reason) { & $item $(if ($s.Standing -eq 'inProgress') { 'Last:' } else { 'Reason:' }) (& $rel ([string]$s.Reason)) }
        if ($s.File) { & $item 'Open:' (& $rel ([string]$s.File)) }
        # 0.10.3: the lines of the child's transcript naming an error, the label on the first.
        $said = @(Get-UagProp $s 'Says' | Where-Object { $_ })
        for ($k = 0; $k -lt $said.Count; $k++) { & $item $(if ($k -eq 0) { 'Says:' } else { '' }) (& $rel ([string]$said[$k])) }
        if ($s.Restore) { & $item 'Restore:' (& $rel ([string]$s.Restore)) }
        if ([string](Get-UagProp $s 'OldVm')) { & $item 'Old VM:' ([string](Get-UagProp $s 'OldVm')) }
        $next = ''
        switch ([string]$s.Standing) {
            'failed' {
                $resumable++
                $next = switch ($Mode) {
                    'Cycle' { 'fix the cause, then resume (the command below): the row continues at its first step not done.' }
                    'Deploy' {
                        # 0.11.2: a sign-in nobody finished is no fault to fix, and a failed way
                        # into service goes on at its own step.
                        if ([string]$s.Reason -match 'SAML authentication was not completed') { 'nothing is to be fixed: resume (the command below) and finish the browser sign-in when it opens (the bell rings first). A VM already deployed is not deployed again. -SignInAnswerMinutes 0 on the resume lets the question after a missed sign-in wait with no limit.' }
                        elseif ($step -eq 'service') { 'fix the cause, then resume (the command below): the row goes on at its way into service; nothing is deployed or verified a second time first.' }
                        else { 'fix the cause, then resume (the command below): a VM already deployed is verified again, any other row is deployed again.' }
                    }
                    'Import' { "fix the cause, then resume (the command below): the import of this row runs again, and a PUT the appliance already accepted is not sent a second time. To put the earlier configuration back: -Mode Import -FromRun $(& $quote $RunDir) -Only $(& $quote ([string]$s.Name)) -Apply." }
                    default { 'fix the cause, then resume (the command below): the row runs again.' }
                }
            }
            'review' {
                if ($Mode -eq 'Import') {
                    $next = "read the file above first$(if ($s.StepResult -eq 'notSettled') { ' and verify the appliance (-Mode Verify): its services did not settle in time' }). A resume does not import this row again (it counts as imported). To put the earlier configuration back: -Mode Import -FromRun $(& $quote $RunDir) -Only $(& $quote ([string]$s.Name)) -Apply."
                } else {
                    $resumable++
                    # An import which did not settle goes on AT the import (its settle
                    # poll and its read-back; the accepted PUT is not sent again), as the loop and the plan do.
                    if ($s.StepResult -eq 'notSettled') { $next = 'check the services of the new appliance first: they did not settle in time. Then resume (the command below): the row goes on at its import, with the settle poll and the read-back; the PUT the appliance accepted is not sent a second time.' }
                    else { $next = 'read the file above first. When the differences are acceptable, resume (the command below): the resume is the go-ahead, and the row goes on at the second verification.' }
                }
            }
            'actionNeeded' {
                $resumable++
                # A child in flight, or one left running after its time: nothing to do by hand but to let it end.
                if ($s.Step -eq 'deploy' -and $Mode -eq 'Deploy') { $next = "let the child end (its window runs on); a resume of a Deploy run does not judge it. Then look at the VM in vCenter. Deployed: check the appliance with -Mode Verify. Not deployed: delete what the child left, then resume (the command below): the row is deployed again, and a VM still under its name stops the resume unless -AllowOverwrite is given." }
                elseif ($s.Step -eq 'deploy') { $next = 'let the child end (one in a window of its own runs on; one in this console ended with the run), then resume on this computer (the command below): the resume judges the row from the transcript of the child.' }
                else { $next = 'do the by-hand steps the reason names, then resume (the command below).' }
            }
            default {
                $resumable++
                $next = 'resume (the command below): the row continues at its first step not done.'
                # 0.11.22: an import stopped at or after its PUT; the row may serve with half a configuration.
                # Its PUT is on record only once it was answered: with no such record the resume sends the file again.
                if ($Mode -eq 'Import') { $st1 = $null; try { $st1 = Get-UagState -RunDir $RunDir -Name ([string]$s.Name) } catch { $st1 = $null }
                    $put = if ($null -ne (Get-UagProp $st1 'importPut')) { 'the PUT the appliance accepted is not sent a second time' } else { 'no answer to its PUT is on record, so the file is sent again, over whatever was changed by hand since' }
                    $next = "look at the appliance (its Admin UI, or -Mode Verify): the import may have changed it. Then resume (the command below): the import of this row runs again, $put, and the first backup is kept. To put the earlier configuration back: -Mode Import -FromRun $(& $quote $RunDir) -Only $(& $quote ([string]$s.Name)) -Apply." }
            }
        }
        & $item 'Next:' $next
    }
    foreach ($u in $untouched) {
        if ($out.Count -gt 0) { & $add 'blank' '' }
        & $add 'warn' "  $($u.Name): a VM kept outside the folder of its new VM is gone, changed or not readable after the child"
        & $item 'Reason:' (& $rel $u.Detail)
        # 0.11.7: a later process of this run judges every name on the whole
        # vCenter (Get-UagNameRuleClosedReason), so the resume never rests on the reading again.
        $byHand = if ($rowsLeft) { 'Removed by hand, or not readable for a while: resume (the command below); the rows not launched go on, and the resume judges every name of this run on the whole vCenter, as through 0.11.6, so a row whose name a VM in another folder holds is refused then until it gets a name no other VM of vCenter carries.' }
                  else { 'Every row of the run is done, so nothing is left to resume.' }
        & $item 'Next:' "check in vCenter who removed or changed the VM (its tasks and events name it). $byHand Removed or changed by OVF Tool: the reading of --overwrite the folder check rests on does not hold (docs/NOT-YET-PROVEN.md, 117-1); stop, report it, and until it is settled give each new VM a name no other VM of vCenter carries."
    }
    if ($never.Count -gt 0) {
        if ($out.Count -gt 0) { & $add 'blank' '' }
        $resumable++
        $names = @($never | ForEach-Object { [string]$_.Name }) -join ', '
        $w = @(Get-WrappedLines -Text "Not attempted: $names (the run stopped before $(if ($never.Count -eq 1) { 'this row' } else { 'these rows' }) started; the resume below picks $(if ($never.Count -eq 1) { 'it' } else { 'them' }) up)" -Width $Width -Indent '  ' -Hang 15)
        for ($i = 0; $i -lt $w.Count; $i++) { & $add $(if ($i -eq 0) { 'note' } else { 'text' }) $w[$i] }
    }
    if (-not $NoResume -and $resumable -gt 0) {
        & $add 'blank' ''
        & $add 'text' '  To resume (the passwords and credentials still needed are asked for again):'
        foreach ($l in (Get-UagCommandLines -Units (Get-UagResumeCommand -RunDir $RunDir -Mode $Mode).Units -Width $Width -Indent '    ')) { & $add 'cmd' (Protect-Text $l) }
    }
    return @($out)
}

function Write-UiWhatFailed {
    # The lines of Get-UagWhatFailedLines on the console, each as it is laid
    # out (never wrapped again): the head of a block in the color of a
    # failure or of a notice, the command in the color of a command.
    param([AllowEmptyCollection()][object[]]$Lines = @())
    foreach ($l in @($Lines)) {
        switch ([string]$l.Kind) {
            'blank' { Write-UiBlank }
            'warn' { Write-UiLine -Color $script:ui.Warn -Text ([string]$l.Text) }
            'note' { Write-UiLine -Color $script:ui.Notice -Text ([string]$l.Text) }
            'cmd' { Write-UiLine -Color $script:ui.Cmd -Text ([string]$l.Text) }
            default { Write-UiLine -Color $script:ui.Text -Text ([string]$l.Text) }
        }
    }
}

function Format-UagSeconds {
    # A duration for a reader: whole seconds below a minute and a half, else
    # minutes with one decimal.
    param([double]$Seconds)
    if ($Seconds -lt 90) { return ([math]::Round($Seconds).ToString([cultureinfo]::InvariantCulture) + ' s') }
    return (([math]::Round($Seconds / 60, 1)).ToString('0.0', [cultureinfo]::InvariantCulture) + ' min')
}

function Get-UagManifestParameterLines {
    # The parameters of a run as its manifest records them, one 'name =
    # value' per line in the order of the names: a switch which is on, a
    # number, a text, a list. A switch which is off and an empty value are
    # left out. The manifest holds no secret (credentials are recorded by
    # user name, a table of credentials not at all); a locator is shown with
    # its user information hidden all the same. 0.11.9: the names of vault
    # secrets (the manifest keeps them) are shown through
    # Format-UagSecretName, hidden unless -ShowSecretNames. Returns the
    # lines, not yet wrapped.
    param($Parameters)
    $out = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Parameters) { return @() }
    $props = @(if ($Parameters -is [System.Collections.IDictionary]) { $Parameters.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $Parameters[$_] } } } else { $Parameters.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = [string]$_.Name; Value = $_.Value } } })
    foreach ($p in @($props | Where-Object { $null -ne $_ } | Sort-Object -Property Name)) {
        $v = $p.Value
        $text = ''
        if ($null -eq $v) { continue }
        if ($p.Name -in $script:UagVaultNameParameters) {
            if ([string]::IsNullOrWhiteSpace([string]$v)) { continue }
            $out.Add("$($p.Name) = $(Format-UagSecretName -Name ([string]$v))"); continue
        }
        if ($p.Name -eq 'AdminUserSecretName') {
            $tt = if ($v -is [string]) { '' } else { Format-UagSecretNameTable -Table $v }
            if ($tt) { $out.Add("$($p.Name) = $tt") }
            continue
        }
        if ($v -is [bool]) { if (-not $v) { continue }; $text = 'on' }
        elseif ($v -is [string]) { if ([string]::IsNullOrWhiteSpace($v)) { continue }; $text = Hide-UagUrlUserInfo -Text $v -Value }
        elseif ($v -is [ValueType]) { $text = ([IFormattable]$v).ToString($null, [cultureinfo]::InvariantCulture) }
        elseif ($v -is [System.Collections.IEnumerable] -and $v -isnot [System.Collections.IDictionary]) {
            $items = @(foreach ($x in $v) {
                if ($null -eq $x) { continue }
                if ($x -is [string] -or $x -is [ValueType]) { if ("$x") { Hide-UagUrlUserInfo -Text "$x" -Value } }
                elseif ($null -ne (Get-UagProp $x 'members')) { "block $(Get-UagProp $x 'index') ($(Get-UagProp $x 'key')): $(@(Get-UagProp $x 'members') -join ', ')" }
                else { ($x | ConvertTo-Json -Compress -Depth 5) }
            })
            if ($items.Count -eq 0) { continue }
            $text = $items -join '; '
        } else {
            $pairs = @(if ($v -is [System.Collections.IDictionary]) { $v.Keys | ForEach-Object { "$_ -> $(Hide-UagUrlUserInfo -Text ([string]$v[$_]) -Value)" } } else { $v.PSObject.Properties | ForEach-Object { "$($_.Name) -> $(Hide-UagUrlUserInfo -Text ([string]$_.Value) -Value)" } })
            if ($pairs.Count -eq 0) { continue }
            $text = $pairs -join '; '
        }
        $out.Add("$($p.Name) = $text")
    }
    return @($out)
}

function Get-UagRunEnd {
    # How this process left the run, from the outcome the first
    # Write-AuditEntry of the run recorded ($script:UagRunOutcome): Kind
    # (ended, error, canceled, nothing, or stopped when no outcome was
    # recorded: Ctrl+C runs no catch block), Text (one sentence for the
    # summary and the console) and ExitCode (-1 when the script does not
    # set it: after Ctrl+C the exit code is PowerShell's own).
    param([int]$ExitCode = -1)
    $o = $script:UagRunOutcome
    if ($null -eq $o) { return [pscustomobject]@{ Kind = 'stopped'; Text = 'the run was stopped before its end (Ctrl+C in its console)'; ExitCode = -1 } }
    $stage = [string]$o.Stage
    if ($stage -eq 'run') { return [pscustomobject]@{ Kind = 'error'; Text = "the run stopped on an error: $([string]$o.Detail)"; ExitCode = 1 } }
    if ($stage -eq 'confirm') { return [pscustomobject]@{ Kind = 'canceled'; Text = 'the run was canceled at the confirmation phrase; this process changed nothing'; ExitCode = 2 } }
    if ($stage -eq 'selection') { return [pscustomobject]@{ Kind = 'nothing'; Text = 'no row was selected; this process changed nothing'; ExitCode = 2 } }
    if ($stage -eq 'exit') { return [pscustomobject]@{ Kind = 'stopped'; Text = 'the run was left without a recorded outcome'; ExitCode = -1 } }
    $how = switch ([string]$o.Outcome) { 'SUCCESS' { 'every row it worked on reached its end' } 'PARTIAL' { 'some rows are not done' } 'FAILED' { 'no row reached its end' } default { 'nothing was done' } }
    return [pscustomobject]@{ Kind = 'ended'; Text = "the run ended: $how"; ExitCode = $ExitCode }
}

function Get-UagRunSummaryLines {
    # summary.txt of a run folder, as lines: plain text for a ticket or for
    # Notepad, no color, every line through the mask, wrapped at -Width (100)
    # with a path or a command never cut (so only a single path longer than
    # the room exceeds the width). In order: the script and its version; the
    # mode, the run folder, when and by whom the run was started; when this
    # file was written, on which computer, and why (-End, Get-UagRunEnd);
    # the rows, one line each (where it stands, its last step, the time its
    # steps took where a duration is known: a step of an earlier process
    # has none); what failed and what to do next (Get-UagWhatFailedLines);
    # the command which resumes the run; the parameters as the manifest
    # records them; the files of the run folder, each with the question it
    # answers. -Results are the rows of Get-UagRunResults, -Standings the
    # ones of Get-UagRunStandings. -ConsoleLog and -ErrorLog say where the
    # two logs are ('' for a console log not kept). Pure but for the look
    # which folders of the run hold files.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Mode, $Manifest, [AllowEmptyCollection()][object[]]$Standings = @(), [AllowEmptyCollection()][object[]]$Results = @(),
          [Parameter(Mandatory)]$End, [bool]$Resumed, [string]$ConsoleLog = '', [string]$ErrorLog = '', [int]$Width = 100, [datetime]$Now = (Get-Date))
    $out = [System.Collections.Generic.List[string]]::new()
    $wrap = { param([string]$text, [string]$indent = '', [int]$hang = 0) foreach ($l in (Get-WrappedLines -Text $text -Width $Width -Indent $indent -Hang $hang)) { $out.Add($l) } }
    $label = {
        # One line of the head: the label in a column of twelve, the text wrapped under itself.
        param([string]$name, [string]$text)
        $pad = ' ' * 12
        $w = @(Get-WrappedLines -Text $text -Width $Width -Indent $pad)
        for ($i = 0; $i -lt $w.Count; $i++) { if ($i -eq 0) { $out.Add(("${name}:").PadRight(12) + $w[0].Substring($pad.Length)) } else { $out.Add($w[$i]) } }
    }
    $head = { param([string]$title) $out.Add(''); $out.Add($title); $out.Add('-' * $title.Length) }
    $title = "$($script:ScriptName) $($script:Version): summary of a run"
    $out.Add($title); $out.Add('=' * $title.Length)
    & $label 'Mode' $Mode
    & $label 'Run folder' $RunDir
    $started = [string](Get-UagProp $Manifest 'started')
    $startedAt = ConvertTo-UagStateTime -Value (Get-UagProp $Manifest 'started') -Default ([datetime]::MinValue)
    if ($startedAt -ne [datetime]::MinValue) { $started = (ConvertTo-UagLocalTime -Value $startedAt).ToString('yyyy-MM-dd HH:mm:ss') }
    & $label 'Started' "$started, by $([string](Get-UagProp $Manifest 'user')) on $([string](Get-UagProp $Manifest 'host')), with version $([string](Get-UagProp $Manifest 'version'))"
    & $label 'Written' "$($Now.ToString('yyyy-MM-dd HH:mm:ss')), on $([Environment]::MachineName), by $(if ($Resumed) { 'a resume of the run' } else { 'the process which started the run' })"
    & $label 'Why' "$(([string]$End.Text).TrimEnd('.', ' '))$(if ([int]$End.ExitCode -ge 0) { "; exit code $([int]$End.ExitCode)" })."
    $counts = @(foreach ($k in 'done', 'failed', 'review', 'actionNeeded', 'inProgress', 'notAttempted') { $n = @($Standings | Where-Object { $_.Standing -eq $k }).Count; if ($n -gt 0) { "$n $($script:UagStandingWords[$k])" } })
    & $label 'Rows' "$(@($Standings).Count)$(if ($counts.Count -gt 0) { ' (' + ($counts -join ', ') + ')' })"

    & $head 'The rows'
    if (@($Standings).Count -eq 0) { $out.Add('  No row has a state file yet.') }
    else {
        $table = @(foreach ($s in $Standings) {
            $mine = @($Results | Where-Object { [string]$_.Name -eq [string]$s.Name -and [string]$_.Step -ne 'cycle' })
            $timed = @($mine | Where-Object { $null -ne $_.DurationSec -and "$($_.DurationSec)" -ne '' })
            $sum = 0.0; foreach ($t in $timed) { $sum += [double]$t.DurationSec }
            $untimed = $mine.Count - $timed.Count
            $time = if ($timed.Count -eq 0) { '' } else { (Format-UagSeconds -Seconds $sum) + $(if ($untimed -gt 0) { " ($untimed step$(if ($untimed -ne 1) { 's' }) not timed)" }) }
            [pscustomobject]@{ Name = [string]$s.Name; Result = [string]$script:UagStandingWords[[string]$s.Standing]
                               LastStep = $(if ($s.LastStep) { "$($s.LastStep) ($($s.LastResult))" } else { '' }); Time = $time }
        })
        foreach ($l in (Format-UagTextTable -Rows $table -Columns @('Name', 'Result', 'LastStep', 'Time') -Headers @{ LastStep = 'Last step' } -Gap 2 -Indent '  ')) { $out.Add($l) }
        $out.Add('')
        & $wrap 'Time: the durations of the steps of the row, added up. A step with no duration on record (an earlier process of the run ended without writing its results) is counted as not timed.' '  ' 6
    }

    & $head 'What failed, and what to do next'
    $failed = @(Get-UagWhatFailedLines -Standings $Standings -Mode $Mode -RunDir $RunDir -Width $Width -NoResume)
    if ($failed.Count -eq 0) { $out.Add('  Nothing: every row is done.') }
    else { foreach ($l in $failed) { $out.Add([string]$l.Text) } }

    & $head 'To resume'
    if (@($Standings | Where-Object { $_.Standing -ne 'done' }).Count -eq 0 -and @($Standings).Count -gt 0) { $out.Add('  Nothing to resume: every row is done.') }
    else {
        & $wrap 'Passwords and credentials are asked for again; every other parameter of the run comes back from manifest.json.' '  '
        foreach ($l in (Get-UagCommandLines -Units (Get-UagResumeCommand -RunDir $RunDir -Mode $Mode).Units -Width $Width -Indent '    ')) { $out.Add($l) }
    }

    & $head 'The parameters of the run (manifest.json; no password and no credential is recorded)'
    $wb = Get-UagProp $Manifest 'workbook'
    if ($null -ne $wb) { & $wrap "Workbook = $([string](Get-UagProp $wb 'path')) (SHA-256 $([string](Get-UagProp $wb 'sha256')))" '  ' 11 }
    foreach ($l in (Get-UagManifestParameterLines -Parameters (Get-UagProp $Manifest 'parameters'))) { & $wrap $l '  ' ($l.IndexOf(' = ') + 3) }

    & $head 'The files of the run folder, and the question each answers'
    $has = { param([string]$sub) $d = Join-Path $RunDir $sub; return [bool]((Test-Path -LiteralPath $d -PathType Container) -and @(Get-ChildItem -LiteralPath $d -Force | Select-Object -First 1).Count -gt 0) }
    $files = [System.Collections.Generic.List[object]]::new()
    $files.Add(@('summary.txt', 'What ran, where does each row stand, what failed and what is next? (this file)'))
    if ($ConsoleLog) { $files.Add(@($(Format-UiRunPath -Text $ConsoleLog -RunDir $RunDir), 'What did the console show? Every line, colors removed, secrets masked; a resume appends.')) }
    else { $files.Add(@('console.log', 'Not kept in this run (-NoConsoleLog, or the file could not be written).')) }
    if ($ErrorLog) { $files.Add(@($(Format-UiRunPath -Text $ErrorLog -RunDir $RunDir), 'Which failures and warnings were raised, at which stage, with which stack?')) }
    $files.Add(@('results.csv', 'Which steps ran for which appliance, with which result, duration, evidence and detail?'))
    $files.Add(@('results.json', 'The same rows for a program.'))
    $files.Add(@('run.log', 'What did the run do, and when? One short line per event.'))
    $files.Add(@('manifest.json', 'What was started: the mode, the workbook, the parameters, the rows (never a secret).'))
    $files.Add(@('state/<Name>.json', 'Where does one appliance stand? Every step with its result, time, detail and files.'))
    if (& $has 'export') { $files.Add(@('export/<Name>/', 'What was the configuration of the appliance? The export: the record and the rollback.')) }
    if (& $has 'deploy') { $files.Add(@('deploy/<Name>/', 'What did uagdeploy.ps1 and OVF Tool say? The transcript of the child; the prepared INI.')) }
    if (& $has 'verify') { $files.Add(@('verify/<Name>/', 'Which check passed or failed, on which evidence? checks.json, the stats, the health URL.')) }
    if (& $has 'import') { $files.Add(@('import/<Name>/', 'What did the import change? The backup before the PUT, the response, the read-back, the diff.')) }
    $nameWidth = 0
    foreach ($f in $files) { if (([string]$f[0]).Length -gt $nameWidth) { $nameWidth = ([string]$f[0]).Length } }
    $nameWidth = [math]::Min($nameWidth, 24)
    foreach ($f in $files) {
        $lead = '  ' + ([string]$f[0]).PadRight($nameWidth) + '  '
        if ($lead.Length -gt ($nameWidth + 4)) { $out.Add($lead.TrimEnd()); $lead = ' ' * ($nameWidth + 4) }
        $w = @(Get-WrappedLines -Text ([string]$f[1]) -Width $Width -Indent (' ' * $lead.Length))
        for ($i = 0; $i -lt $w.Count; $i++) { if ($i -eq 0) { $out.Add($lead + $w[0].Substring($lead.Length)) } else { $out.Add($w[$i]) } }
    }
    return @($out | ForEach-Object { ([string](Protect-Text $_)).TrimEnd() })
}

function Open-UagRunRecords {
    # The records of this process, opened the moment the run has its run
    # folder (a new run: when the folder is created; a resumed run which is
    # no dry run: when its manifest is read): the error log (errors.log in
    # the run folder unless -ErrorLog named a file) with the entries held so
    # far, and the console log (console.log) with the lines held so far.
    # Once only. Never throws: a record of the run never stops the run.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Mode, [switch]$Resumed)
    if ($null -ne $script:UagRunRecords) { return }
    $script:UagRunRecords = @{ RunDir = $RunDir; Mode = $Mode; Resumed = [bool]$Resumed; ResultsWritten = $false; Completed = $false }
    try { Open-UagErrorLog -RunDir $RunDir } catch { Write-UiNote "  [warn] the error log cannot be opened ($(Protect-Text $_.Exception.Message)); the run goes on" }
    if ($null -ne $script:UiLog) { Open-UiConsoleLogFile -Path (Join-Path $RunDir 'console.log') -Resumed:$Resumed }
}

function Get-UagRunRecordLines {
    # Where the summary, the console log and the error log of a run are, as
    # three lines for the end of the console output: each file by its path
    # under the run folder, the labels in one column.
    param([Parameter(Mandatory)][string]$RunDir)
    $console = if ($null -ne $script:UiLog -and [string]$script:UiLog.Path) { 'console.log (what this console showed)' } else { 'not kept (-NoConsoleLog, or it could not be written)' }
    $errors = if ($script:ErrorPath) { "$(Format-UiRunPath -Text ([string]$script:ErrorPath) -RunDir $RunDir)$(if ($script:ErrorPathDefault) { ' (every failure and warning, with its stage)' } else { ' (-ErrorLog)' })" } else { 'not kept (it could not be written)' }
    return @('    Summary:     summary.txt (what ran, where each row stands, what is next)', "    Console log: $console", "    Error log:   $errors")
}

function Complete-UagRunRecords {
    # The records of the run written at its end, whatever the end is: called
    # from the finally of main, which runs after the normal end, after an
    # error (the catch ran first), after an exit inside the run and after
    # Ctrl+C (PowerShell stops the pipeline: no catch block runs, nothing
    # after the try runs, every finally does). Nothing unless the records
    # are open (Open-UagRunRecords): a dry run, and a run which ended before
    # its run folder existed, write none. In order: the results of the whole
    # run, unless the normal end wrote them (-Rows are the rows main holds;
    # $null takes the rows noted by Add-UagRunRow, which a stopped mode
    # never handed over); summary.txt; for every end but the normal one, a
    # section on the console saying why the run stopped, where its rows
    # stand, how to resume and where the records are; last, the console log
    # is closed. Each part on its own: a part which fails is one warning,
    # the others still run, and nothing here throws, so the error of the
    # run itself and its exit code stay what they are.
    param([AllowNull()][object[]]$Rows, [int]$ExitCode = -1)
    $rec = $script:UagRunRecords
    if ($null -eq $rec -or $rec.Completed) { return }
    $rec.Completed = $true
    $runDir = [string]$rec.RunDir; $mode = [string]$rec.Mode
    $end = Get-UagRunEnd -ExitCode $ExitCode
    $warn = { param([string]$what, $err) try { Write-UiNote "  [warn] $what could not be written ($(Protect-Text ([string]$err.Exception.Message))); the run's own result stands" } catch { $null = $_ } }
    $all = @()
    try {
        $mine = if ($null -ne $Rows) { @($Rows) } else { @($script:UagRunRows | ForEach-Object { $_.Row }) }
        $all = @(Get-UagRunResults -RunDir $runDir -Rows $mine)
        if (-not $rec.ResultsWritten) { Write-UagResults -RunDir $runDir -Results $all; $rec.ResultsWritten = $true }
    } catch { & $warn 'the results of the run' $_ }
    $standings = @()
    try { $standings = @(Get-UagRunStandings -RunDir $runDir -Mode $mode) } catch { $standings = @() }
    try {
        $manifest = $null
        try { $manifest = Read-UagRunManifest -RunDir $runDir } catch { $manifest = $null }
        $consolePath = if ($null -ne $script:UiLog -and [string]$script:UiLog.Path) { [string]$script:UiLog.Path } else { '' }
        $lines = @(Get-UagRunSummaryLines -RunDir $runDir -Mode $mode -Manifest $manifest -Standings $standings -Results $all -End $end -Resumed ([bool]$rec.Resumed) -ConsoleLog $consolePath -ErrorLog ([string]$script:ErrorPath))
        Write-Utf8File -Path (Join-Path $runDir 'summary.txt') -Text (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
    } catch { & $warn 'summary.txt' $_ }
    if ($end.Kind -ne 'ended') {
        try {
            $script:UiPendingSection = ''
            Write-UiRunSection -Title 'Run stopped'
            $why = ([string]$end.Text).TrimEnd('.', ' ')
            Write-UiNote "  [stopped] $($why.Substring(0, 1).ToUpperInvariant() + $why.Substring(1)). What the run did so far is recorded; the rows not done:"
            $failed = @(Get-UagWhatFailedLines -Standings $standings -Mode $mode -RunDir $runDir)
            if ($failed.Count -gt 0) { Write-UiBlank; Write-UiWhatFailed -Lines $failed } else { Write-UiText '  None: every row of the run is done.' }
            Write-UiBlank
            Write-UiText "  Run folder: $runDir"
            foreach ($l in (Get-UagRunRecordLines -RunDir $runDir)) { Write-UiLine -Color $script:ui.Text -Text $l }
        } catch { $null = $_ }
    }
    Close-UiConsoleLog
}
