
# =============================================================================
#  SECTION I (authored) - the cut-over by quiesce and the Cycle: export the old
#  appliance, deploy and verify the new one, import, verify again, move the
#  traffic.
#  Since 0.9.0 the cycle runs in blocks: the rows
#  sharing a Pair value are replaced together, blocks one after the other in
#  Order, the uagdeploy children of a block in separate windows up to
#  -ThrottleLimit (Windows, the limit given above 1), every other step per row
#  in this console.
# =============================================================================

# The between-polls hook ($script:UagBetweenPolls, $script:UagCycleBlockState,
# Invoke-UagBetweenPolls) is declared in the head of the script, next to the
# SAML session tables.

function Restore-UagDrainQuiesce {
    # 0.10.1. An old appliance this run quiesced for -DrainSeconds and a
    # restore powered on again boots quiesced, out of the load balancer's
    # pool. Once its admin API answers, quiesceMode is set back to false, so
    # the restore puts the appliance back in service. A round is an
    # unauthenticated GET of the stats through the guard: a 401, a 403 or a
    # redirect to the SAML login means the admin service is up, and the row's
    # session follows. A login refused with HTTP 401 is never sent again (each
    # failed login counts against the account); a connection failure, a
    # time-out or a 5xx is "still booting". Up to -TimeoutMinutes,
    # -PollSeconds apart, with the between-polls hook in every round. Returns
    # Ok, Seconds and Why.
    #
    # 0.10.1. The answer of the login is classed final first: a 401
    # or a 403, a redirect, the 'login refused for ...' of Connect-UagAuth,
    # a missing or failed SAML session; only then a connection refused, a
    # time-out, a reset, an unreachable host or a 5xx counts as "still
    # booting" (the earlier pattern held a bare 'refused' and sent a refused
    # login again every round). -ExpectIdentity (uagName, Ip0, Ip1: the
    # oldIdentity recorded at the export): the appliance answering at the
    # row's address must be the old one before anything is written; another
    # one ends the call with nothing changed. The lifted session the call
    # found is put back at the end, so a call from the between-polls hook
    # leaves the session of the row in progress as it was.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context, [int]$TimeoutMinutes = 10, [int]$PollSeconds = 15, $ExpectIdentity)
    $base = "https://$($Row.Fqdn):$($Row.Port)"
    $started = Get-Date; $deadline = $started.ToUniversalTime().AddMinutes([math]::Max(1, $TimeoutMinutes))
    $why = 'the admin API did not answer'
    $final = 'HTTP (401|403)|REDIRECT:|login refused|no SAML session|SAML login of'
    $retry = 'HTTP 5\d\d|connection refused|actively refused|timed out|timeout|reset|unreachable|No such host|Cannot connect'
    $done = { param([bool]$ok, [string]$w) return [pscustomobject]@{ Ok = $ok; Seconds = [int][math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds); Why = $w } }
    $skip = ($Context.ContainsKey('SkipCertificateCheck') -and [bool]$Context.SkipCertificateCheck)
    while ($true) {
        Invoke-UagBetweenPolls
        $up = $false
        try {
            $null = Invoke-UagRequest -Method GET -Uri "$base/rest/v1/monitor/stats" -Headers @{} -ExpectContentType '' -TimeoutSec 30 -SkipCertificateCheck:$skip
            $up = $true
        } catch {
            $m = [string]$_.Exception.Message
            if ($m -match '^HTTP (401|403)' -or $m -match 'REDIRECT:') { $up = $true } else { $why = "the admin API did not answer ($m)" }
        }
        if ($up) {
            $oa = $null
            $prevAuth = $script:UagLiftedAuth
            try {
                $oa = Open-UagRowAuth -Row $Row -Context $Context
                $script:UagLiftedAuth = $oa
                if ($null -ne $ExpectIdentity) {
                    $live = Get-UagIdentity (Get-UagAggregate -Auth $oa).Object
                    $diff = @(foreach ($k in 'UagName', 'Ip0', 'Ip1') {
                        $want = [string](Get-UagProp $ExpectIdentity $k)
                        if ($want -and $want -ne [string]$live.$k) { "$($k.ToLowerInvariant()) '$($live.$k)' (the export: '$want')" }
                    })
                    if ($diff.Count -gt 0) { return (& $done $false "the appliance answering at $base is not the old appliance ($($diff -join ', ')); nothing was changed on it") }
                }
                Set-UagQuiesceMode -Token '' -Enable $false
                return (& $done $true '')
            } catch {
                $why = [string]$_.Exception.Message
                if ($why -match 'no SAML session') { $why = "no SAML session for $($Row.Name) in this run (the old appliance was not up when the run signed in): $why" }
                if ($why -match $final -or $why -notmatch $retry) { return (& $done $false $why) }
            } finally { Close-UagAuth -Auth $oa; $script:UagLiftedAuth = $prevAuth }
        }
        if ((Get-Date).ToUniversalTime() -ge $deadline) { return (& $done $false "$why; waited $([math]::Max(1, $TimeoutMinutes)) min") }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Get-UagDrainRestoreMinutes {
    # The wait of Restore-UagDrainQuiesce: -BootTimeoutMinutes of the run, 10 when the context has none.
    param([hashtable]$Context)
    if ($Context -and $Context.ContainsKey('BootTimeoutMinutes') -and [int]$Context.BootTimeoutMinutes -gt 0) { return [int]$Context.BootTimeoutMinutes }
    return 10
}

function Get-UagOldVmTable {
    # The record oldVm of a row's state as a hashtable holding every field
    # the state holds (0.10.1): Write-UagState -Extra replaces a record
    # whole, so a writer changing one field starts from this copy and
    # drainQuiesced and powerStateBefore survive every rewrite. Nothing when
    # the state holds no record.
    param($State)
    $o = if ($null -ne $State) { Get-UagProp $State 'oldVm' } else { $null }
    if ($null -eq $o) { return $null }
    $t = @{}
    if ($o -is [System.Collections.IDictionary]) { foreach ($k in @($o.Keys)) { $t[[string]$k] = $o[$k] } }
    else { foreach ($p in @($o.PSObject.Properties)) { $t[$p.Name] = $p.Value } }
    return $t
}

function Test-UagDrainFlag {
    # Whether the state records a drain quiesce set by this run (oldVm.drainQuiesced, 0.10.1).
    param($State)
    $t = Get-UagOldVmTable -State $State
    return [bool]($null -ne $t -and $t.ContainsKey('drainQuiesced') -and $t['drainQuiesced'] -eq $true)
}

function Invoke-UagDrainUnquiesce {
    # The un-quiesce of an old appliance this run quiesced for the drain,
    # once a restore has powered it on again (0.10.1). The identity recorded at its export (oldIdentity) goes to
    # Restore-UagDrainQuiesce, so the login and the write reach the old
    # appliance only; without a recorded identity nothing is sent. Returns
    # Ok and Text (the line for the console and the restore detail).
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $State)
    $row = $Plan.Row
    $ident = Get-UagProp $State 'oldIdentity'
    $known = ($null -ne $ident -and @(@('UagName', 'Ip0', 'Ip1') | Where-Object { [string](Get-UagProp $ident $_) }).Count -gt 0)
    if (-not $known) {
        return [pscustomobject]@{ Ok = $false; Text = "$($row.Fqdn) is still quiesced from the drain, out of the load balancer's pool: no identity of the old appliance was recorded at its export, so the run does not log in to whatever answers at this address; un-quiesce it in the Admin UI once it is up" }
    }
    $uq = Restore-UagDrainQuiesce -Row $row -Context $Context -TimeoutMinutes (Get-UagDrainRestoreMinutes -Context $Context) -ExpectIdentity $ident
    if ($uq.Ok) { return [pscustomobject]@{ Ok = $true; Text = "$($row.Fqdn): quiesceMode set back to false after $($uq.Seconds) s (the appliance serves again)" } }
    return [pscustomobject]@{ Ok = $false; Text = "$($row.Fqdn) is still quiesced from the drain, out of the load balancer's pool ($($uq.Why)): un-quiesce it in the Admin UI once it is up" }
}

function Complete-UagDrainRestore {
    # The un-quiesce a restore left pending (0.10.1): a restore called from
    # the between-polls hook powers the old VM on and renames it back, but
    # never waits for its admin API there (the wait would hold another
    # row's chain, whose own waits go on counting). It writes the step
    # restore partial with the record drainRestore = @{ pending; result;
    # detail } (the result and detail the restore had without the
    # un-quiesce). Here, at a safe point of the block loop, the wait runs:
    # on success the step restore is written again with this result (ok, or
    # partial for a rename back left undone) and the flag cleared; else it
    # stays partial with the reason (action needed). Returns the result rows.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $runDir = $Context.RunDir; $name = $Plan.Name; $row = $Plan.Row
    $st = Get-UagState -RunDir $runDir -Name $name
    $dr = Get-UagProp $st 'drainRestore'
    if ($null -eq $dr -or (Get-UagProp $dr 'pending') -ne $true) { return @() }
    $baseResult = [string](Get-UagProp $dr 'result'); $baseDetail = [string](Get-UagProp $dr 'detail')
    $lead = Get-UagCycleLead -Plan $Plan -Context $Context
    Write-UiText "    $(if ($lead) { "${lead}: " })the un-quiesce left pending by the restore: waiting for the admin API of $($row.Fqdn)"
    $u = Invoke-UagDrainUnquiesce -Plan $Plan -Context $Context -State $st
    $t = Get-UagOldVmTable -State $st
    if ($u.Ok) {
        if ($null -ne $t) { $t['drainQuiesced'] = $false }
        $result = $baseResult; $detail = "$baseDetail; $($u.Text)"
        Write-UiText "      $($u.Text)"
    } else {
        $result = 'partial'; $detail = "$baseDetail. Action needed: $($u.Text)"
        Write-UiWarn "    [action needed] $($u.Text)"
    }
    $extra = @{ drainRestore = @{ pending = $false; result = $baseResult; detail = $baseDetail } }
    if ($null -ne $t) { $extra['oldVm'] = $t }
    $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result $result -Detail $detail -Extra $extra
    Write-UagRunLog -RunDir $runDir -Text "cycle $name restore $result (un-quiesce after the hook) $detail"
    return @(Get-UagResultRow -Plan $Plan -Step 'restore' -Result $result -Detail $detail)
}

function Invoke-UagDrainRestoreQueue {
    # The safe point of the block loop for the un-quiesces left pending by
    # restores run from the hook (State.DrainPending): each one completed
    # in turn (Complete-UagDrainRestore) with the between-polls hook set
    # while children still run, so a sibling exiting meanwhile is collected
    # (a restore it needs is queued behind); the member's outcome read again.
    param([Parameter(Mandatory)][hashtable]$State)
    if (-not $State.ContainsKey('DrainPending') -or $null -eq $State.DrainPending) { return }
    while ($State.DrainPending.Count -gt 0) {
        $p = $State.DrainPending[0]; $State.DrainPending.RemoveAt(0)
        $hooked = ($State.Running.Count -gt 0)
        try {
            if ($hooked) { $script:UagCycleBlockState = $State; $script:UagBetweenPolls = { Invoke-UagChildCollect -State $script:UagCycleBlockState -FromHook } }
            foreach ($r in @(Complete-UagDrainRestore -Plan $p -Context $State.Context)) { $State.Rows.Add($r) }
        } finally {
            $script:UagBetweenPolls = $null; $script:UagCycleBlockState = $null
        }
        $null = Resolve-UagCycleOutcome -State $State -Plan $p
    }
}

function Invoke-UagCycleMemberRestore {
    # The restore of a member inside the block loop (0.10.1): the old VM powered on and renamed back at
    # once, the un-quiesce of a drained appliance never waited for here
    # (Invoke-UagInPlaceRestore -DeferDrainRestore) but queued in
    # State.DrainPending. Every caller of the loop uses it (the collect, from
    # the hook or not, the top-up after a failed launch or a failed console
    # child or a launch stop), so when two children fail together every old
    # VM is powered on first; the waits run afterwards in
    # Invoke-UagDrainRestoreQueue, with the between-polls hook set while
    # children still run. -NotLaunched as for the restore. The result rows
    # join State.Rows.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Plan, [switch]$NotLaunched)
    if (-not $State.ContainsKey('DrainPending') -or $null -eq $State.DrainPending) { $State['DrainPending'] = [System.Collections.Generic.List[object]]::new() }
    $runDir = $State.Context.RunDir; $name = $Plan.Name
    foreach ($r in (Invoke-UagInPlaceRestore -Plan $Plan -Context $State.Context -State (Get-UagState -RunDir $runDir -Name $name) -NotLaunched:$NotLaunched -DeferDrainRestore)) { $State.Rows.Add($r) }
    $dr = Get-UagProp (Get-UagState -RunDir $runDir -Name $name) 'drainRestore'
    if ($null -ne $dr -and (Get-UagProp $dr 'pending') -eq $true -and @($State.DrainPending | Where-Object { [string]$_.Name -eq [string]$name }).Count -eq 0) { $State.DrainPending.Add($Plan) }
}

function Find-UagPlanVm {
    # The replacement of a plan past its child (0.11.7): Find-UagDeployedVm with the inputs of the plan and its
    # state (Get-UagDeployedVmInput: a current record newVm, the old VM, the
    # record nameSeen). On several candidates with no scope, the folder the
    # new VM went to is resolved once in this process (Get-UagPlanNameScope,
    # a cache of its own; never read from a state file) and the question is
    # asked again. -Vc: VcHost, Port and Token of an open session. Returns
    # the answer of Find-UagDeployedVm; a failed request throws.
    param([Parameter(Mandatory)]$Plan, $State, [Parameter(Mandatory)]$Vc, [switch]$AllowOverwrite)
    $in = Get-UagDeployedVmInput -Plan $Plan -State $State -AllowOverwrite:$AllowOverwrite
    $a = @{ VcHost = [string]$Vc.VcHost; Port = [int]$Vc.Port; Token = [string]$Vc.Token; Name = [string]$Plan.VmName; RecordId = [string]$in.RecordId; RecordName = [string]$in.RecordName
            Exclude = @($in.Exclude); Seen = $in.Seen; Scope = $null }
    $fd = Find-UagDeployedVm @a
    # A record gone with several VMs of the name stays a doubt whatever the folder says.
    # 0.11.7: one VM new since the launch is asked of the folder too.
    $single = ($null -ne $fd.Vm -and [string]$fd.How -eq 'new')
    if ((($null -eq $fd.Vm -and $fd.Doubt) -or $single) -and -not [bool]$fd.RecordGone) {
        $sc = Get-UagPlanNameScope -Plan $Plan -VcHost ([string]$Vc.VcHost) -Port ([int]$Vc.Port) -Token ([string]$Vc.Token) -Cache @{}
        if ($sc.Known) { $a['Scope'] = $sc; $fd = Find-UagDeployedVm @a }
    }
    return $fd
}

function Test-UagReplacedUnderOldId {
    # 0.11.7. In place
    # under the old VM's own name with -AllowOverwrite, OVF Tool may keep the
    # id of the VM it replaces (docs/NOT-YET-PROVEN.md, 117-1), so the VM told apart
    # past a child may carry the old VM's id. The untouched old VM reads the
    # same way: before the child it is the only VM of the name, and its id is
    # among the replaceable ids of the record nameSeen. So the VM under the
    # old id is taken for the replacement only on evidence: it is POWERED_ON
    # (the shutdown step of this run left the old VM off, and uagdeploy
    # powers the new VM on), and the record nameSeen does not say it ran
    # right before the launch as well (no change to see then). A VM under
    # the old id in any other power state is the old VM for every caller: it
    # is read by its id and, in a restore, powered on again, which is right
    # for the untouched old VM and harmless for a replacement under the same
    # id, since it is one VM either way. -Found: the answer of
    # Find-UagPlanVm; -Seen: the record nameSeen of the row (or nothing).
    # Pure. Returns $true or $false.
    param($Found, [string]$OldId, $Seen)
    $vm = Get-UagProp $Found 'Vm'
    if ($null -eq $vm -or -not $OldId -or [string]$vm.vm -ne $OldId) { return $false }
    if ([string](Get-UagProp $Found 'How') -notin @('replaced', 'record')) { return $false }
    if ([string]$vm.power_state -ne 'POWERED_ON') { return $false }
    $was = if ($null -ne $Seen) { [string](Get-UagProp (Get-UagProp $Seen 'States') $OldId) } else { '' }
    return ($was -ne 'POWERED_ON')
}

function Test-UagInPlaceFinishReady {
    # In place, before anything after the child touches the address of the
    # row (0.10.1): the verification, the import and the finish reach the
    # replacement at the old appliance's address, so the replacement (by its
    # name, an id other than the old VM's) must be powered on and the old VM
    # (by its id) powered off. An old VM powered on again by hand, or a
    # replacement off or gone, would put the old appliance where the new one
    # is expected. Read only; no check without a vCenter credential. Returns
    # Ok, Lookup (false when vCenter could not be asked) and Detail.
    #
    # 0.10.1. A lookup which throws is tried
    # again, up to three tries 5 s apart (a vCenter answering 503 for a
    # moment must not stop the row); a login vCenter refused (HTTP 401 or
    # 403 before any session) is never sent again, since each failed login
    # counts against the account. The answer also carries ReplacementOn
    # (a VM under the replacement's name, other than the old VM, is powered
    # on), ReplacementId (this VM, else the first one under the name, ''
    # when none), ReplacementState ('absent' when none), OldState (the old
    # VM's power state, '' when no record or no VM) and Tries. The detail
    # says what may answer at the address in each case, and promises the
    # ovftool --overwrite of a VM left under the replacement's name only when
    # one exists.
    #
    # 0.11.7: the replacement is the VM told apart
    # by its id (Find-UagPlanVm: a current record newVm, the record nameSeen
    # of the launch, the folder breaking a tie), so an unrelated VM of the
    # name in another folder is never taken for it; in doubt the rule of
    # 0.11.6 (any VM of the name but the old VM, powered on). The answer also
    # carries ReplacementHow (how the VM was told: record, new, folder,
    # only; 'doubt' or '' otherwise) and OldAfter (the old VM read by its id:
    # 'present', 'gone', '' when not read), for the record oldVm.afterChild.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $State)
    $answer = { param([bool]$ok, [bool]$lookup, [string]$detail, [bool]$replOn, [string]$replId, [string]$replState, [string]$oldState, [int]$tries)
        return [pscustomobject]@{ Ok = $ok; Lookup = $lookup; Detail = $detail; ReplacementOn = $replOn; ReplacementId = $replId; ReplacementState = $replState; OldState = $oldState; Tries = $tries
                                  ReplacementHow = $replHow; OldAfter = $oldAfter } }
    $replHow = ''; $oldAfter = ''
    if (-not (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) { return (& $answer $true $true '' $true '' '' '' 0) }
    $rec = Get-UagOldVmRecord -State $State
    $oldId = if ($rec) { [string]$rec.Id } else { '' }
    $repl = @(); $o = $null; $vcHost = ''; $err = ''; $tries = 0
    foreach ($try in 1..3) {
        $tries = $try; $vc = $null; $err = ''; $refused = $false
        try {
            $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context['VcCred']
            $vcHost = [string]$vc.VcHost
            $pv = Find-UagPlanVm -Plan $Plan -State $State -Vc $vc -AllowOverwrite:([bool]$Context['AllowOverwrite'])
            # 0.11.7: with -AllowOverwrite under the old VM's own name, OVF Tool may keep
            # the id of the VM it replaces; the VM told apart then carries the old VM's id, and the old VM
            # is the one replaced (gone as the rollback), never a second VM running beside it. Only on evidence (Test-UagReplacedUnderOldId: powered on, the
            # old VM having been left off). A VM under the old id in any other state is the old VM, read
            # by its id below, and the replacement reads as absent, so no text names one VM twice.
            $replacedInPlace = Test-UagReplacedUnderOldId -Found $pv -OldId $oldId -Seen (Get-UagNameSeenRecord -State $State -Plan $Plan)
            $isOldVm = ($null -ne $pv.Vm -and $oldId -and [string]$pv.Vm.vm -eq $oldId -and -not $replacedInPlace)
            $repl = @(if ($isOldVm) { } elseif ($null -ne $pv.Vm) { $pv.Vm } elseif ($pv.Doubt) { @($pv.Candidates | Where-Object { -not $oldId -or [string]$_.vm -ne $oldId }) })
            $replHow = if ($isOldVm) { '' } elseif ($null -ne $pv.Vm) { [string]$pv.How } elseif ($pv.Doubt) { 'doubt' } else { '' }
            $recGone = [bool](Get-UagProp $pv 'RecordGone')
            $o = if ($oldId -and -not $replacedInPlace) { Find-UagOldVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $oldId -Names @($rec.RenamedTo, $rec.Name) } else { $null }
            $oldAfter = if ($replacedInPlace) { 'gone' } elseif ($null -eq $o) { '' } elseif ($o.Gone) { 'gone' } elseif ($o.Vm) { 'present' } else { '' }
        } catch {
            $err = Protect-Text ([string]$_.Exception.Message)
            $refused = ($null -eq $vc -and $err -match '^HTTP 40[13]:')
        } finally { if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token } }
        if (-not $err -or $refused -or $try -eq 3) { break }
        Start-Sleep -Seconds 5
    }
    if ($err) {
        $how = if ($refused) { ': the login was refused, so it is not sent again' } else { " after $tries tries" }
        return (& $answer $false $false "the VMs could not be looked up in vCenter$how ($err)" $false '' '' '' $tries)
    }
    $on = @($repl | Where-Object { [string]$_.power_state -eq 'POWERED_ON' })
    $replOn = ($on.Count -gt 0)
    $replVm = if ($replOn) { $on[0] } elseif ($repl.Count -gt 0) { $repl[0] } else { $null }
    $replId = if ($replVm) { [string]$replVm.vm } else { '' }
    $replState = if ($replVm) { [string]$replVm.power_state } else { 'absent' }
    $oldState = if ($o -and $o.Vm) { [string]$o.Vm.power_state } else { '' }
    $oldRuns = ($oldState -and $oldState -ne 'POWERED_OFF')
    if ($replOn -and -not $oldRuns) { return (& $answer $true $true '' $true $replId $replState $oldState $tries) }
    # 0.11.7: the VM this run identified answers 404 under its id while other VMs
    # carry the name (a VM registered again gets a new id). Nothing is set back on such a reading: the
    # step 1c of the row writes restore skipped (action needed) and changes nothing.
    if ($recGone -and $repl.Count -gt 0) {
        $detail = "the VM this run identified after its launch is no longer in vCenter $vcHost under its id, and $(@($repl | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ') $(if ($repl.Count -eq 1) { 'carries' } else { 'carry' }) the name '$($Plan.VmName)' now (a VM registered again gets a new id), so the replacement is not told apart with certainty$(if ($oldRuns) { " while the old VM ($oldId) is $oldState" })"
        return (& $answer $false $false $detail $replOn $replId $replState $oldState $tries)
    }
    $at = [string]$Plan.VerifyTarget
    $oldText = if ($o -and $o.Vm) { "the old VM '$([string]$o.Vm.name)' ($oldId) is $oldState" } else { '' }
    if ($replOn) {
        # Both run: either appliance may answer at the address.
        $detail = "the replacement '$($Plan.VmName)' ($replId) is POWERED_ON and ${oldText}: either appliance may answer at $at, so nothing is verified or imported there"
        return (& $answer $false $true $detail $true $replId $replState $oldState $tries)
    }
    $replText = if ($replVm) { "the replacement '$($Plan.VmName)' ($replId) is $replState" } else { "the replacement '$($Plan.VmName)' is not in vCenter $vcHost" }
    $what = if ($oldState -eq 'POWERED_ON') { "$replText and ${oldText}: the old appliance, not the replacement, is the one at $at" }
            elseif ($oldText) { "$replText and ${oldText}: nothing of this row serves at $at" }
            else { "${replText}: the replacement does not answer at $at" }
    $detail = "$what, so nothing is verified or imported there. The deploy step is set back: -Resume runs the shutdown and the child again$(if ($replId) { " (ovftool --overwrite replaces the VM left under '$($Plan.VmName)')" })"
    return (& $answer $false $true $detail $false $replId $replState $oldState $tries)
}

function Wait-UagHealthStatus {
    # Poll a health URL until it answers the wanted status (200 in service,
    # 503 quiesced), up to -TimeoutSeconds. Returns Ok, Status, Detail and
    # Seconds.
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][int]$Want, [int]$TimeoutSeconds = 120, [int]$PollSeconds = 5, [switch]$SkipCertificateCheck)
    $started = Get-Date
    while ($true) {
        $last = Test-UagHealthUrl -Uri $Uri -SkipCertificateCheck:$SkipCertificateCheck
        $sec = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds)
        if ($last.Status -eq $Want) { return [pscustomobject]@{ Ok = $true; Status = $last.Status; Detail = $last.Detail; Seconds = $sec } }
        if ($sec -ge $TimeoutSeconds) { return [pscustomobject]@{ Ok = $false; Status = $last.Status; Detail = $last.Detail; Seconds = $sec } }
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
    }
}

function Resolve-UagCycleHealthProbe {
    # 0.11.6: the URL a cycle probes for one
    # appliance, from the healthCheckUrl it holds and its own ip0. In a cycle
    # each appliance is judged on its own address: a path stands on the ip0
    # (Get-UagHealthUri), and a setting which is a full URL gives its path
    # and query only (Get-UagHealthCheckPath), never its host. Probed as
    # written, a full URL was one URL for both appliances of a cut-over
    # after an import (the import copies the setting), so the 200 of the new
    # appliance and the 503 of the old one came from whatever the URL names:
    # the old appliance was quiesced on a 200 the new one never gave. How a
    # UAG takes a full URL in healthCheckUrl is not known (no appliance on
    # record holds one; docs/NOT-YET-PROVEN.md has the open row), so the host of such
    # a setting is never trusted to be the appliance. A value starting with
    # http:// or https:// which is no URL this script can read gives the
    # default with a reason. Check 6 and the way into service of a Deploy
    # keep Get-UagHealthUri as it is: they judge one appliance. Pure.
    # Returns Uri, FullUrl ($true when only the path and query of a full
    # URL were taken) and Why ('' or why the default is probed).
    param([AllowEmptyString()][string]$Setting, [string]$Ip0)
    $s = ([string]$Setting).Trim()
    $full = $false; $why = ''
    if ($s -match '^(?i)https?://') {
        $p = Get-UagHealthCheckPath -Setting $s
        if ($p -match '^(?i)https?://') { $s = ''; $why = 'the setting starts with http:// or https:// and is no URL this script can read' }
        else { $s = $p; $full = $true }
    }
    return [pscustomobject]@{ Uri = (Get-UagHealthUri -Ip0 $Ip0 -HealthCheckUrl $s); FullUrl = $full; Why = $why }
}

function Get-UagLiveHealthUri {
    # 0.11.6: the health URL of the new
    # appliance of a cycle from the healthCheckUrl it holds now (GET
    # /rest/v1/config/system through the session of the row), as check 6 and
    # the way into service of a Deploy take it from the live configuration
    # (Get-UagHealthUri). The load balancer probes the URL the appliance
    # holds; before 0.11.6 the in-place finish and the cut-over side by side
    # probed /favicon.ico whatever it held, and after an import the new
    # appliance holds the setting of the old one. The read uses the session
    # a moment after the second verification used it, through the guard
    # with the headers of the session (Invoke-UagRequest), and never signs
    # in again: through
    # Invoke-UagAuthRequest a session refused here opened a browser sign-in,
    # and when nobody finished it the quiesce read of Invoke-UagCutover
    # opened a second one. A refused session (HTTP 401, or a redirect, which
    # is never followed) keeps the default as any failure does, and the one
    # re-login of the step stays where 0.11.5 had it, at the quiesce read.
    # -Ip0: the address a path stands on (the INI's, as before). An absent or
    # empty setting is the default, /favicon.ico, and counts as read. A read
    # which fails keeps the default: Read is $false and Why says why, masked.
    # Never throws; writes nothing. Returns Uri, Setting, Read and Why.
    # A setting which is a full URL gives its
    # path and query on -Ip0, never its host (Resolve-UagCycleHealthProbe);
    # FullUrl says so, and Get-UagHealthFullUrlNote makes the note of it.
    param([Parameter(Mandatory)]$Auth, [string]$Ip0, [int]$TimeoutSec = 30)
    if ($TimeoutSec -le 0) { $TimeoutSec = 30 }
    $setting = ''; $why = ''
    try {
        $hdrs = Get-UagProp $Auth 'Headers'
        if ($hdrs -isnot [hashtable]) { $hdrs = @{} }
        $r = Invoke-UagRequest -Method GET -Uri "$(Get-UagProp $Auth 'BaseUri')/rest/v1/config/system" -Headers $hdrs -TimeoutSec $TimeoutSec -SkipCertificateCheck:([bool](Get-UagProp $Auth 'SkipCertificateCheck'))
        $sys = if ([string]::IsNullOrWhiteSpace([string]$r.Content)) { $null } else { [string]$r.Content | ConvertFrom-Json -Depth 20 }
        if ($sys -isnot [System.Management.Automation.PSCustomObject]) { throw 'the answer is not the system settings object' }
        $setting = ([string](Get-UagProp $sys 'healthCheckUrl')).Trim()
    } catch {
        $m = [string]$_.Exception.Message
        $why = if ($m -match '^HTTP 401\b') { 'HTTP 401, the session was refused; this read does not sign in again' }
               elseif ($m -match '^REDIRECT: .*? answered HTTP (\d{3})') { "HTTP $($Matches[1]), a redirect, never followed (the answer to a session the appliance refuses); this read does not sign in again" }
               else { [string](Protect-Text $m) }
        $setting = ''
    }
    $probe = Resolve-UagCycleHealthProbe -Setting $setting -Ip0 $Ip0
    if ($probe.Why) { $why = [string]$probe.Why; $setting = '' }
    return [pscustomobject]@{ Uri = [string]$probe.Uri; Setting = $setting; Read = (-not $why); Why = $why; FullUrl = [bool]$probe.FullUrl }
}

function Get-UagExportHealthUri {
    # 0.11.6: the health URL of the appliance being replaced from
    # the healthCheckUrl of its export in this run (systemSettings of the
    # settings JSON the step export recorded: Get-UagRunExportFiles), the
    # configuration the row read from the appliance at its start; the cycle
    # changes nothing of it before the quiesce. Nothing is sent to the old
    # appliance for the URL, so no sign-in is opened or moved: the browser
    # session of an old appliance opened at the start of its block may have
    # expired by its cut-over, and its sign-in stays where it was, after the
    # new appliance answers 200. -Ip0: the address a path stands on (the
    # export's ip0, as before). An absent or empty setting is the default,
    # /favicon.ico, and counts as read. An export which cannot be read keeps
    # the default: Read is $false and Why says why. Never throws; writes
    # nothing. Returns Uri, Setting, Read and Why.
    # 0.11.6: the export alone is read
    # (Get-UagRunExportFiles -ExportOnly), never import/<Name>/backup/, the
    # backup the import of a cycle makes of the replacement.
    # A setting which is a full URL gives its
    # path and query on -Ip0, never its host (Resolve-UagCycleHealthProbe);
    # FullUrl says so.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [string]$Ip0)
    $setting = ''; $why = ''
    try {
        $src = Get-UagRunExportFiles -RunDir $RunDir -Name $Name -ExportOnly
        if ($null -eq $src -or -not [string]$src.Json) { throw 'this run holds no settings export of the row' }
        $obj = (Read-Utf8File -Path ([string]$src.Json)) | ConvertFrom-Json -Depth 100
        if ($obj -isnot [System.Management.Automation.PSCustomObject]) { throw 'the settings export is not a JSON object' }
        $setting = ([string](Get-UagProp (Get-UagProp $obj 'systemSettings') 'healthCheckUrl')).Trim()
    } catch { $why = [string](Protect-Text ([string]$_.Exception.Message)); $setting = '' }
    $probe = Resolve-UagCycleHealthProbe -Setting $setting -Ip0 $Ip0
    if ($probe.Why) { $why = [string]$probe.Why; $setting = '' }
    return [pscustomobject]@{ Uri = [string]$probe.Uri; Setting = $setting; Read = (-not $why); Why = $why; FullUrl = [bool]$probe.FullUrl }
}

function Get-UagHealthFullUrlNote {
    # 0.11.6: the one note of a step whose
    # healthCheckUrl is a full URL (Get-UagLiveHealthUri,
    # Get-UagExportHealthUri: FullUrl), '' when none is. -Reads: as for
    # Get-UagHealthUnreadNote, where each was read from to the result of its
    # read; $null for one not read at all. The setting is named with any
    # user information hidden (Hide-UagUrlUserInfo -Value) and through the
    # mask, next to the URL probed in its place. Pure.
    param([System.Collections.Specialized.OrderedDictionary]$Reads)
    if ($null -eq $Reads) { return '' }
    $parts = @(foreach ($k in @($Reads.Keys)) {
        $v = $Reads[$k]
        if ($null -ne $v -and [bool](Get-UagProp $v 'FullUrl')) { "$k ('$(Hide-UagUrlUserInfo -Text ([string](Protect-Text ([string]$v.Setting))) -Value)', probed as $(Hide-UagUrlUserInfo -Text ([string]$v.Uri) -Value))" }
    })
    if ($parts.Count -eq 0) { return '' }
    return "healthCheckUrl read from $($parts -join ' and from ') is a full URL: a cycle judges each appliance on its own address, so only the path and query of the setting are probed, on the ip0 of the appliance; the host the setting names is not probed"
}

function Get-UagHealthUnreadNote {
    # 0.11.6: the one note of a step whose health URL could not be
    # read (Get-UagLiveHealthUri, Get-UagExportHealthUri), '' when each was
    # read. -Reads: an ordered table, where each was read from in the words
    # of the note ('the new appliance', 'the export of the old appliance') to
    # the result of its read; $null for one not read at all. Pure.
    param([System.Collections.Specialized.OrderedDictionary]$Reads)
    if ($null -eq $Reads) { return '' }
    $parts = @(foreach ($k in @($Reads.Keys)) { $v = $Reads[$k]; if ($null -ne $v -and -not [bool]$v.Read) { "$k ($([string]$v.Why))" } })
    if ($parts.Count -eq 0) { return '' }
    return "healthCheckUrl not read from $($parts -join ' or from '); /favicon.ico, the default, is probed in place of what could not be read"
}

function Get-UagHealthCheckPath {
    # 0.11.6: the path a load balancer
    # probes for one healthCheckUrl setting: /favicon.ico for none, the path
    # and query of a full URL (the host of such a URL is each appliance's
    # own), a path with its leading slash. Pure.
    param([AllowEmptyString()][string]$Setting)
    $s = ([string]$Setting).Trim()
    if (-not $s) { return '/favicon.ico' }
    if ($s -match '^(?i)https?://') {
        $u = $null
        if ([uri]::TryCreate($s, [UriKind]::Absolute, [ref]$u)) { return [string]$u.PathAndQuery }
        return $s
    }
    if (-not $s.StartsWith('/')) { $s = "/$s" }
    return $s
}

function Get-UagHealthMismatchText {
    # 0.11.6: '' or the warning of a
    # cycle whose two appliances hold different healthCheckUrl settings. A
    # load balancer probes one URL on every member of its pool, while the
    # cut-over judges each appliance on its own URL (the new one read live,
    # the old one from its export: Get-UagLiveHealthUri,
    # Get-UagExportHealthUri), and in place the monitor of the pool keeps
    # probing the addresses on the URL it knows. Compared by the path each
    # setting names (Get-UagHealthCheckPath), case kept; only when both were
    # read (a read which failed has its note, Get-UagHealthUnreadNote). A
    # warning, never a stop. -New and -Old: the results of the two reads.
    # Pure.
    param($New, $Old, [bool]$InPlace)
    if ($null -eq $New -or $null -eq $Old -or -not [bool](Get-UagProp $New 'Read') -or -not [bool](Get-UagProp $Old 'Read')) { return '' }
    $ns = [string](Get-UagProp $New 'Setting'); $os = [string](Get-UagProp $Old 'Setting')
    $np = Get-UagHealthCheckPath -Setting $ns; $op = Get-UagHealthCheckPath -Setting $os
    if ($np -ceq $op) { return '' }
    $show = { param([string]$s, [string]$p) if ([string]::IsNullOrWhiteSpace($s)) { "no setting (the default, $p)" } else { "'$(Hide-UagUrlUserInfo -Text ([string](Protect-Text $s.Trim())) -Value)'" } }
    if ($InPlace) {
        return "healthCheckUrl differs: the new appliance holds $(& $show $ns $np), the appliance it replaces held $(& $show $os $op) (its export of this run). The load balancer keeps probing these addresses on the URL its monitor names, while the way into service is judged on the URL of the new appliance: give the new appliance the setting of the old one, or check the monitor of the pool"
    }
    return "healthCheckUrl differs: the new appliance holds $(& $show $ns $np), the old appliance $(& $show $os $op) (its export of this run). A load balancer probes one URL on every member of its pool, while the cut-over judges each appliance on its own: give both the same setting, or check the monitor of the pool"
}

function Get-UagSettleLine {
    # One line for the cut-over record from the settle poll's last stats: the
    # overall status reached, or the advisory when the window ran out.
    param($Stats, [Parameter(Mandatory)][string]$Want)
    $status = [string](Get-UagProp (Get-UagProp $Stats 'overAllStatus') 'status')
    if (-not $status) { return 'overall status not read from the stats (advisory; the flag is set, the health URL decides)' }
    if ($status -eq $Want) { return "overall status $status" }
    return "overall status still $status at the end of the window (advisory; the flag is set, the health URL decides)"
}

function Invoke-UagCutover {
    # The traffic move: un-quiesce the new appliance and require 200 from its health URL, then
    # quiesce the old one and require 503 from its health URL, so the load
    # balancer's health check moves the traffic without a pool change. A
    # failure between the two leaves the old appliance active and says so;
    # the old appliance is never quiesced while the new one answers anything
    # but 200. Both quiesce states are read first, so a resumed run skips
    # what is already in place. Returns Ok, NewQuiesced, OldQuiesced, Lines
    # and Detail.
    # 0.11.4: -OnLine is called with each line
    # at the moment it is made, so a caller prints 'quiesceMode set to false'
    # when the write happens, before the live lines of the settle wait which
    # follows it. The lines came back only at the end, and a caller printing
    # them then put the write below the wait it had started. Lines still
    # holds every line, for the evidence file; a caller which gives -OnLine
    # does not print Lines a second time.
    # 0.11.5: -LiftedLead is the indent of the
    # lines the settle wait prints itself (the adapted Wait-UagQuiesceSettle:
    # 'Waiting for the appliance to settle', the polls, 'Settled after'); a
    # caller gives the indent it prints the lines of -OnLine at, so the wait
    # stands between 'quiesceMode set to false' and 'overall status RUNNING'
    # in one column. Not given: the lead in effect ('' by default, the lines
    # of 0.11.4). The lead before each wait is back after it, an error
    # included.
    # 0.11.6, When both health URLs are one URL
    # the cut-over stops before anything is changed and says why (the 200 of
    # the new appliance and the 503 of the old one could not be told apart);
    # a cycle hands over a URL on the ip0 of each appliance
    # (Resolve-UagCycleHealthProbe), so this is the last line of defense. The old half ends when its quiesce read answers nothing, as
    # the new half does: the read has tried the one re-login of the step
    # already, and the write after it opened a second browser sign-in for a
    # session nobody renewed. An exception of the old half is caught here,
    # so the lines and NewQuiesced reach the record of the caller: the new
    # appliance is in service by then, and the result says so. Every line and Detail names a health URL through Hide-UagUrlUserInfo;
    # the request keeps the URL as given.
    # 0.11.22: -OldAuthFailure says why a side-by-side caller has no session on
    # the old appliance; it read as done before, with the old appliance still
    # taking traffic. Its health URL decides then: 503, it is out of the pool
    # already (quiesced by hand) and the cut-over is done; no answer in three
    # reads, it is taken as off (the new appliance answered 200 on the same
    # network a moment before), the cut-over is done and OldSilent says the
    # caller has a warning to print; any other answer, or no health URL, and
    # the result is not Ok: a -Resume finishes the cut-over. In place no old
    # appliance is up: the caller gives neither.
    param([Parameter(Mandatory)]$NewAuth, [Parameter(Mandatory)][string]$NewHealthUri, $OldAuth, [string]$OldHealthUri, [string]$OldAuthFailure = '',
          [int]$TimeoutSeconds = 120, [switch]$SkipCertificateCheck, [scriptblock]$OnLine, [AllowEmptyString()][string]$LiftedLead, [int]$PollSeconds = 5)
    $lines = [System.Collections.Generic.List[string]]::new()
    $sink = $OnLine
    $say = { param([string]$t) $lines.Add($t); if ($null -ne $sink) { & $sink $t } }
    # Get-UagLiftedLead with no argument is the lead in effect ('' when none is set).
    $settleLead = if ($PSBoundParameters.ContainsKey('LiftedLead')) { $LiftedLead } else { Get-UagLiftedLead }
    $settle = {
        param([bool]$Enable)
        $was = Get-UagLiftedLead
        $script:UagLiftedLead = $settleLead
        try { Wait-UagQuiesceSettle -Token '' -Enable $Enable -TimeoutSeconds $TimeoutSeconds }
        finally { $script:UagLiftedLead = $was }
    }
    # The form of the two URLs in every line and record.
    $newShown = Hide-UagUrlUserInfo -Text $NewHealthUri -Value
    $oldShown = Hide-UagUrlUserInfo -Text $OldHealthUri -Value
    # One URL for both appliances proves nothing about either.
    if ($OldHealthUri) {
        $ua = $null; $ub = $null
        $sameUrl = if ([uri]::TryCreate($NewHealthUri, [UriKind]::Absolute, [ref]$ua) -and [uri]::TryCreate($OldHealthUri, [UriKind]::Absolute, [ref]$ub)) { [string]$ua.AbsoluteUri -ieq [string]$ub.AbsoluteUri } else { $NewHealthUri.Trim() -ieq $OldHealthUri.Trim() }
        if ($sameUrl) {
            & $say ("cut-over stopped: both appliances would be judged on one URL ($newShown); nothing was changed")
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $null; OldQuiesced = $null; Lines = @($lines); Detail = "both appliances would be judged on one URL ($newShown): the 200 of the new appliance and the 503 of the old one could not be told apart, so nothing was changed and the old appliance stays active. The cut-over by quiesce needs an address of its own for each appliance: check ip0 in the INI of the replacement against the ip0 the old appliance reports" }
        }
    }
    try {
        # 1. The new appliance into service.
        $script:UagLiftedAuth = $NewAuth
        $newQ = Get-UagQuiesceMode -Token ''
        if ($null -eq $newQ) {
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $null; OldQuiesced = $null; Lines = @($lines); Detail = 'the new appliance did not answer the quiesce read (GET /rest/v1/config/system); nothing was changed' }
        }
        if ($newQ -eq $true) {
            Set-UagQuiesceMode -Token '' -Enable $false
            & $say ('new appliance: quiesceMode set to false')
            # The status word lags the flag (Certificate Manager v1.08: up to five
            # minutes on 2609): wait on both; at the end of the window the flag is
            # the result, the status advisory, and the health URL below decides.
            & $say ("new appliance: $(Get-UagSettleLine -Stats (& $settle $false) -Want 'RUNNING')")
        } else { & $say ('new appliance: quiesceMode already false') }
        $h = Wait-UagHealthStatus -Uri $NewHealthUri -Want 200 -TimeoutSeconds $TimeoutSeconds -SkipCertificateCheck:$SkipCertificateCheck
        if (-not $h.Ok) {
            $hd = Hide-UagUrlUserInfo -Text ([string]$h.Detail)
            & $say ("new appliance: $newShown answered $hd after $($h.Seconds) s, 200 required; the old appliance stays active")
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $null; Lines = @($lines); Detail = "the new appliance did not answer 200 on $newShown within $TimeoutSeconds s ($hd); the old appliance was left active" }
        }
        & $say ("new appliance: $newShown answered 200 after $($h.Seconds) s (in service)")
        # 2. The old appliance out of the pool.
        if ($null -eq $OldAuth -and $OldAuthFailure) {
            $seen = $null
            if ($OldHealthUri) {
                foreach ($try in 1..3) {
                    $seen = Test-UagHealthUrl -Uri $OldHealthUri -SkipCertificateCheck:$SkipCertificateCheck
                    if ([int]$seen.Status -ne 0) { break }
                    if ($try -lt 3) { Invoke-UagBetweenPolls; Start-Sleep -Seconds $PollSeconds }
                }
            }
            $told = if ($null -ne $seen) { Hide-UagUrlUserInfo -Text ([string](Protect-Text ([string]$seen.Detail))) } else { '' }
            if ($null -ne $seen -and [int]$seen.Status -eq 503) {
                & $say ("old appliance: no session on it, and $oldShown answered 503: it is out of the pool already")
                return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $true; OldSilent = $false; Lines = @($lines); Detail = 'traffic moved: the new appliance answers 200, the old one 503 (it was quiesced already; no sign-in to it was needed)' }
            }
            # Silent means nothing answers: a redirect, a certificate the computer does not trust and
            # a sign-in refused by the appliance itself are the answers of one which runs.
            $runs = ($OldAuthFailure -match 'HTTP \d{3}|redirect') -or ($null -ne $seen -and [string]$seen.Detail -match 'REDIRECT:|\bSSL\b|\bTLS\b|certificate')
            if ($null -ne $seen -and [int]$seen.Status -eq 0 -and -not $runs) {
                & $say ("old appliance: no session on it, and no answer on $oldShown in 3 reads ($told): taken as powered off")
                return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $null; OldSilent = $true; Lines = @($lines); Detail = "the new appliance is in service (200 on $newShown); the old appliance answers neither the sign-in ($OldAuthFailure) nor its health URL $oldShown, so it is taken as powered off. Check in vCenter: one still running and out of reach of this computer is not quiesced and may take traffic" }
            }
            $both = if ($null -ne $seen -and [int]$seen.Status -eq 200) { "it was not quiesced and both appliances serve (200 on $oldShown)" }
                    elseif ($null -ne $seen -and [int]$seen.Status -eq 0) { "it was not quiesced; its health URL $oldShown gave no answer to judge by ($told) while the appliance itself answers, so whether it still takes traffic is not known" }
                    elseif ($null -ne $seen) { "it was not quiesced; its health URL $oldShown answered $told, so whether it still takes traffic is not known" }
                    else { 'it was not quiesced and both appliances serve' }
            & $say ("old appliance: no session, so $both")
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $null; OldSilent = $false; Lines = @($lines); Detail = "the new appliance is in service (200 on $newShown); the sign-in to the old appliance failed ($OldAuthFailure), so $both. A -Resume of the run signs in again and finishes the cut-over; it needs no sign-in once the old appliance is quiesced in its Admin UI or powered off" }
        }
        if ($null -eq $OldAuth) {
            return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $null; Lines = @($lines); Detail = 'new appliance in service; no session on the old appliance, quiesce it by hand' }
        }
        # From here on the new appliance serves; whatever fails at the old one is said with it.
        $served = "the new appliance is in service (200 on $newShown)"
        $again = 'A -Resume of the run reads both quiesce states and finishes the cut-over'
        $oldSet = $false; $oldStage = 'read'
        try {
            $script:UagLiftedAuth = $OldAuth
            $script:UagQuiesceReadError = ''
            $oldQ = Get-UagQuiesceMode -Token ''
            if ($null -eq $oldQ) {
                $rr = Hide-UagUrlUserInfo -Text ([string](Protect-Text ([string]$script:UagQuiesceReadError)))
                & $say ('old appliance: quiesceMode not read (GET /rest/v1/config/system); not quiesced, so both appliances serve')
                return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $null; Lines = @($lines); Detail = "$served; the old appliance did not answer the quiesce read (GET /rest/v1/config/system$(if ($rr) { ": $rr" })), so it was not quiesced and both appliances serve. $again" }
            }
            if ($oldQ -eq $true) { & $say ('old appliance: quiesceMode already true'); $oldSet = $true }
            else {
                $oldStage = 'write'
                Set-UagQuiesceMode -Token '' -Enable $true
                $oldSet = $true; $oldStage = 'wait'
                & $say ('old appliance: quiesceMode set to true')
                & $say ("old appliance: $(Get-UagSettleLine -Stats (& $settle $true) -Want 'QUIESCE')")
            }
            $oldStage = 'wait'
            if ($OldHealthUri) {
                $h2 = Wait-UagHealthStatus -Uri $OldHealthUri -Want 503 -TimeoutSeconds $TimeoutSeconds -SkipCertificateCheck:$SkipCertificateCheck
                if (-not $h2.Ok) {
                    $hd2 = Hide-UagUrlUserInfo -Text ([string]$h2.Detail)
                    & $say ("old appliance: $oldShown answered $hd2 after $($h2.Seconds) s, 503 required")
                    return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $true; Lines = @($lines); Detail = "both appliances answer: the old one did not answer 503 on $oldShown within $TimeoutSeconds s ($hd2); check its quiesce state in the Admin UI" }
                }
                & $say ("old appliance: $oldShown answered 503 after $($h2.Seconds) s (out of the pool)")
            } else { & $say ('old appliance: no health URL known (no ip0 in its export); the 503 is not confirmed') }
            return [pscustomobject]@{ Ok = $true; NewQuiesced = $false; OldQuiesced = $true; Lines = @($lines); Detail = $(if ($OldHealthUri) { 'traffic moved: the new appliance answers 200, the old one 503' } else { 'traffic moved: the new appliance answers 200, the old one is quiesced (its 503 is not confirmed: no health URL known)' }) }
        } catch {
            $why = Hide-UagUrlUserInfo -Text ([string](Protect-Text ([string]$_.Exception.Message)))
            $what = if ($oldStage -eq 'read') { "the quiesce read of the old appliance failed ($why), so it was not quiesced and both appliances serve" }
                    elseif ($oldStage -eq 'write') { "the quiesce of the old appliance failed ($why); whether it took is not known, so check its quiesce state in the Admin UI: unless it is quiesced both appliances serve" }
                    else { "the old appliance is quiesced (quiesceMode true), and the wait for its 503 failed ($why): check its quiesce state in the Admin UI" }
            & $say ("old appliance: the cut-over stopped here ($why)")
            return [pscustomobject]@{ Ok = $false; NewQuiesced = $false; OldQuiesced = $(if ($oldSet) { $true } else { $null }); Lines = @($lines); Detail = "$served; $what. $again" }
        }
    } finally {
        $script:UagLiftedAuth = $null
    }
}

function Test-UagSharedVmName {
    # Whether the old VM and its replacement both stay in vCenter under one
    # name (0.11.7): the names equal without
    # regard to letter case, the old VM read by its id past the child
    # (-OldVm, the record oldVm: afterChild 'present') or, with no such
    # reading, called outside the folder of the new VM by the dry run
    # (inTarget 'no'); never when the new VM carries the id of the old one.
    # An old VM read as gone is the case of 0.11.6, deleted by ovftool
    # --overwrite. Pure.
    param($OldVm, [string]$OldVmName, [string]$NewVmName, [string]$NewVmId = '')
    if ($null -eq $OldVm -or -not $OldVmName -or $OldVmName -ine $NewVmName) { return $false }
    if ($NewVmId -and $NewVmId -eq [string](Get-UagProp $OldVm 'id')) { return $false }
    $after = [string](Get-UagProp $OldVm 'afterChild')
    return ($after -eq 'present' -or (-not $after -and [string](Get-UagProp $OldVm 'inTarget') -eq 'no'))
}

function Get-UagRetirementChecklist {
    # -RetireOld: what to do with the replaced appliance after the cut-over,
    # or after the in-place finish (-InPlace: the old VM is powered off and
    # is the rollback). This script never deletes a VM. -OldVmName is the
    # name the old VM carries now; -RenamedFrom (0.10.0, -RenameOld) is the
    # name it had before the run renamed it, and the rollback then names the
    # rename back: when the replacement took the old name, it has to give
    # the name up first.
    #
    # 0.11.7: -OldVm is the
    # record oldVm of the row, -NewVmId the id of the replacement and
    # -NewVmWhere its folder in words. When both VMs carry one name (the old
    # VM still in vCenter past the child, oldVm.afterChild 'present', or with
    # no such record oldVm.inTarget 'no'), the lines naming
    # them give the id and the folder of both, and item 3 says the next
    # cycle of the row stops at two VMs of one name. The lines of the old VM
    # deleted by ovftool --overwrite follow afterChild 'gone', or with no
    # record the inference of 0.11.6 (the names equal).
    param([Parameter(Mandatory)]$Plan, $OldIdentity, [string]$OldFqdn, [switch]$InPlace, [string]$OldVmName, [string]$RenamedFrom, $OldVm, [string]$NewVmId = '', [string]$NewVmWhere = '')
    $oldAddr = @()
    if ($OldIdentity) { foreach ($k in 'Ip0', 'Ip1') { $v = [string](Get-UagProp $OldIdentity $k); if ($v) { $oldAddr += $v } } }
    if ($InPlace) {
        $sameName = ($OldVmName -and $OldVmName -ieq [string]$Plan.VmName)
        $twins = Test-UagSharedVmName -OldVm $OldVm -OldVmName $OldVmName -NewVmName ([string]$Plan.VmName) -NewVmId $NewVmId
        # 0.11.7: an old VM of the same name (outside the folder of its replacement, no
        # -AllowOverwrite) read as gone past the child was not deleted by the one case of -AllowOverwrite.
        $keptGone = ($sameName -and [string](Get-UagProp $OldVm 'inTarget') -eq 'no' -and ([string](Get-UagProp $OldVm 'afterChild')) -eq 'gone')
        $deleted = ($sameName -and -not $twins -and -not $keptGone -and ([string](Get-UagProp $OldVm 'afterChild')) -ne 'present')
        if ($twins) {
            $oid = [string](Get-UagProp $OldVm 'id'); $ofo = [string](Get-UagProp $OldVm 'folder')
            $oldTag = "$oid$(if ($ofo) { " in $ofo" })"
            $newTag = if ($NewVmId) { "$NewVmId$(if ($NewVmWhere) { " in $NewVmWhere" })" } elseif ($NewVmWhere) { "the one in $NewVmWhere" } else { 'the other VM of the name' }
            $newRef = if ($NewVmId) { $NewVmId } else { 'the new VM' }
            $newShort = if ($NewVmId) { $NewVmId } else { "'$($Plan.VmName)'$(if ($NewVmWhere) { " in $NewVmWhere" })" }
            return @(
                "Retirement checklist for the replaced appliance $($Plan.Name) ($OldFqdn$(if ($oldAddr.Count) { ', ' + ($oldAddr -join ', ') }); replaced in place by $($Plan.VmName)):",
                "  1. Two VMs carry the name '$($Plan.VmName)' now: the old VM, $oldTag, is powered off in vCenter with its disks and is the rollback; the new VM is $newTag. To roll back, power $newRef off, then $oid on; tell the two apart by their ids. Keep the old VM for the soak period the change process names.",
                "  2. Keep the export of the old appliance (export/$($Plan.Name)/ in this run folder) with the change record.",
                "  3. Delete the old VM ($oid) by hand after the soak period, or rename it: the next cycle of this row stops at two VMs of one name. This script never deletes a VM.",
                '  4. Where monitoring, syslog allow-lists or the UEM and Horizon consoles register the appliance by name rather than by address, replace the old name with the new one.',
                "  5. Automatic startup in vCenter: remove the old VM ($oid) from the host's VM startup list and add the new VM ($newShort) (the notice at the end of the run lists every pair).",
                (Get-UagWorkaroundChecklistLine -Number 6 -NewVm ([string]$Plan.VmName) -OvaRelease (Get-UagOvaRelease -Source ([string](Get-UagProp $Plan 'Source'))))
            )
        }
        $first = "  1. The old VM '$OldVmName' is powered off in vCenter with its disks: it is the rollback (power $($Plan.VmName) off, then '$OldVmName' on). Keep it for the soak period the change process names."
        if ($RenamedFrom -and $RenamedFrom -ne $OldVmName) {
            $first = if ($RenamedFrom -eq [string]$Plan.VmName) { "  1. The old VM is powered off in vCenter with its disks under the name '$OldVmName' (renamed from '$RenamedFrom' by -RenameOld): it is the rollback (power the new $($Plan.VmName) off, rename it or delete it, rename '$OldVmName' back to '$RenamedFrom', power it on). Keep it for the soak period the change process names." }
                     else { "  1. The old VM is powered off in vCenter with its disks under the name '$OldVmName' (renamed from '$RenamedFrom' by -RenameOld): it is the rollback (power $($Plan.VmName) off, then '$OldVmName' on; rename it back to '$RenamedFrom' when it stays). Keep it for the soak period the change process names." }
        }
        return @(
            "Retirement checklist for the replaced appliance $($Plan.Name) ($OldFqdn$(if ($oldAddr.Count) { ', ' + ($oldAddr -join ', ') }); replaced in place by $($Plan.VmName)):",
            $(if ($keptGone) { "  1. The old VM had the same name and sat outside the folder of its replacement, and it is no longer in vCenter after the child (the step untouched of this row says more): OVF Tool may replace a VM of the name outside its --vmFolder after all, or it was removed by hand. The rollback is the export below deployed with the previous OVA." }
              elseif ($deleted) { "  1. The old VM had the same name and was deleted by ovftool --overwrite after the export and the shutdown (-AllowOverwrite); the rollback is the export below deployed with the previous OVA." } else { $first }),
            "  2. Keep the export of the old appliance (export/$($Plan.Name)/ in this run folder) with the change record.",
            $(if ($keptGone) { '  3. Nothing to delete: the old VM is gone; the tasks and events of vCenter name who removed it. This script never deletes a VM.' }
              elseif ($deleted) { '  3. Nothing to delete: the old VM is gone (the one case, by -AllowOverwrite; the script itself never deletes a VM).' } else { '  3. Delete the old VM by hand after the soak period. This script never deletes a VM.' }),
            '  4. Where monitoring, syslog allow-lists or the UEM and Horizon consoles register the appliance by name rather than by address, replace the old name with the new one.',
            "  5. Automatic startup in vCenter: remove '$OldVmName' from the host's VM startup list and add $($Plan.VmName) (the notice at the end of the run lists every pair).",
            (Get-UagWorkaroundChecklistLine -Number 6 -NewVm ([string]$Plan.VmName) -OvaRelease (Get-UagOvaRelease -Source ([string](Get-UagProp $Plan 'Source'))))
        )
    }
    return @(
        "Retirement checklist for the replaced appliance $($Plan.Name) ($OldFqdn$(if ($oldAddr.Count) { ', ' + ($oldAddr -join ', ') })):",
        "  1. Leave it quiesced (503) for the soak period the change process names; watch $($Plan.VmName) in the Admin UI and on the load balancer.",
        "  2. Move any DNS name or pool entry still pointing at the old addresses to the new ones ($($Plan.Ip0)$(if ($Plan.Ip1) { ", $($Plan.Ip1)" })).",
        "  3. Keep the export of the old appliance (export/$($Plan.Name)/ in this run folder) with the change record: it is the rollback.",
        '  4. Power the old VM off in vCenter, keep it for the soak period, then delete it. This script never powers anything off.',
        '  5. Remove the old appliance from monitoring, the syslog allow-lists and the UEM or Horizon consoles it is registered in.',
        "  6. Automatic startup in vCenter: remove the old VM from the host's VM startup list and add $($Plan.VmName) (the notice at the end of the run lists every pair).",
        (Get-UagWorkaroundChecklistLine -Number 7 -NewVm ([string]$Plan.VmName) -OvaRelease (Get-UagOvaRelease -Source ([string](Get-UagProp $Plan 'Source'))))
    )
}

function Get-UagWorkaroundChecklistLine {
    # The last line of the retirement checklist (0.10.4, after Omnissa KB
    # 6001933): a workaround applied on an appliance from its console
    # lives in files of this appliance. A replacement comes up from its OVA and
    # holds none of it, so every appliance a cycle deploys needs the workaround
    # again until an OVA with the fix is used. The script cannot see such a
    # workaround through the REST API and never applies one; the line names the
    # work and the article known when this version was written.
    # 0.11.1 (the release notes of 26.09.1: "Updated security patch
    # for OpenJDK package, which addresses CVE-2026-114938"): the line follows
    # the OVA of the row (-OvaRelease, from Get-UagOvaRelease). For an OVA of
    # 26.09.1 or later it says the script of the article is for the releases
    # before it; for an older OVA, and for one whose release cannot be read, it
    # names the script as before and the release carrying the fix. The general
    # sentence stays in both: any other workaround is still not carried over.
    param([Parameter(Mandatory)][int]$Number, [Parameter(Mandatory)][string]$NewVm, $OvaRelease)
    $head = "  $Number. Security workarounds are not carried over: a new appliance holds what its OVA holds, so a workaround applied from the console of the old appliance is not in $NewVm"
    $tail = "one appliance of a load-balanced pair at a time, since such a script can restart the services, then check the appliance again (-Mode Verify)."
    if (Test-UagOvaReleaseAtLeast -Release $OvaRelease -Number 2609 -Patch 1) {
        return "$head. For CVE-2026-114938 the OVA of this row is release $($OvaRelease.Full): the release notes of 26.09.1 say its OpenJDK update addresses the issue, so the script of Omnissa KB 6001933 is for the releases before it. Apply any other workaround the old appliance carried to $NewVm, $tail"
    }
    return "$head (for example the script of Omnissa KB 6001933 for CVE-2026-114938, for every release before 26.09.1, whose release notes list the fix). Apply it to $NewVm, $tail"
}

function Merge-UagHostHeaderList {
    # systemSettings.allowedHostHeaderValues for the import into the new
    # appliance: an empty source list means any host and stays empty;
    # otherwise the union of the source list, the new appliance's own list
    # and -Add (the address this run reaches it at), so the names the run and
    # the operators use stay allowed after the import. $null when nothing
    # changes. The appliance returns a list; the module writes a
    # comma-separated string, accepted too.
    param($Old, $New, [string[]]$Add)
    $toList = {
        param($v)
        if ($null -eq $v) { return @() }
        if ($v -is [string]) { return @($v -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
        return @($v | ForEach-Object { [string]$_ } | Where-Object { $_ })
    }
    $o = @(& $toList $Old)
    if ($o.Count -eq 0) { return $null }
    $u = [System.Collections.Generic.List[string]]::new()
    foreach ($x in ($o + @(& $toList $New) + @($Add | Where-Object { $_ }))) {
        if (@($u | Where-Object { $_ -ieq $x }).Count -eq 0) { $u.Add($x) }
    }
    # By content, not by count: the list of an appliance may hold one name twice.
    if (@($u | Where-Object { $o -inotcontains $_ }).Count -eq 0) { return $null }
    return @($u)
}

function Open-UagNewApplianceAuth {
    # The session on a replacement appliance: the local admin of the deploy,
    # or a browser login when its INI turns admin SAML on or the import did
    # (the local admin is off then). One browser login per replacement, kept
    # in $script:UagNewSamlSessions and reused by every later step of the row
    # (the verification, the import, the second verification, the cut-over);
    # a dropped session is opened again in-process. In-process only.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [bool]$AdminSamlOn)
    $base = "https://$($Plan.VerifyTarget):$($Plan.Port)"
    if ($AdminSamlOn) {
        $key = [string]$Plan.Name
        $s = $null
        if ($script:UagNewSamlSessions.ContainsKey($key)) { $s = $script:UagNewSamlSessions[$key] }
        if ($null -eq $s) {
            Write-UiText "    browser login on the new appliance $($Plan.VerifyTarget):$($Plan.Port) (admin SAML on; the identity provider must know this host as a service provider)"
            # 0.11.5: the lines of the login two blanks under the line above.
            $s = Get-UagSamlSession -HostName $Plan.VerifyTarget -Port ([int]$Plan.Port) -Browser ([string]$Context.Browser) -SkipCertificateCheck:$Context.SkipCertificateCheck -LiftedLead '      '
            $script:UagNewSamlSessions[$key] = $s
        }
        return Get-UagAuth -BaseUri $base -Mode SAML -SamlSession $s -Browser ([string]$Context.Browser) -CanReauth -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck
    }
    # 0.10.4: a run which asked for no admin password (no deployment was left when it started)
    # asks here, once, when a new appliance is signed in to with its local admin after all.
    $given = if ($Context.ContainsKey('NewCredential') -and $Context.NewCredential) { $Context.NewCredential } else { $Context.Credential }
    $cred = Get-UagNewAdminCredential -Given $given -Target ([string]$Plan.VerifyTarget)
    if ($null -eq $cred) { throw (Get-UagNewAdminMissingText -Target ([string]$Plan.VerifyTarget)) }
    return Get-UagAuth -BaseUri $base -Credential $cred -Mode JWT -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck
}

function Get-UagCycleNextText {
    # The closing 'Next:' line of a cycle, following its result (0.10.3; seen live: a run with no row in service ended with the words of a
    # finished cycle, 'the replaced appliances are powered off in vCenter ...;
    # keep them for the soak period'). Rows in service: what state their old
    # appliances are in and how long to keep them; the words 'the replaced
    # appliances' only when every row is in service. No row in service: no
    # old appliance is kept for a soak period, and the section 'What failed'
    # under this line says where each row stands. Any row not done: the
    # resume. Pure; -RollbackText is the rollback in the words of
    # Get-UagInPlaceRollbackText, as a part of a sentence.
    param([switch]$InPlace, [switch]$RenameOld, [switch]$ManualCutover, [string]$RollbackText = '', [int]$RowsDone = 0, [int]$RowsNotDone = 0)
    $oldNow = if ($InPlace) { "powered off in vCenter$(if ($RenameOld) { ' under their suffixed names' }) ($RollbackText); keep them for the soak period, then delete them by hand" }
              elseif ($ManualCutover) { 'untouched; move the pool by hand, then quiesce them' }
              else { 'quiesced (503) and still running; keep them for the soak period, then retire them by hand' }
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($RowsDone -gt 0) {
        $whose = if ($RowsNotDone -gt 0) { "the appliances replaced by the $RowsDone row$(if ($RowsDone -ne 1) { 's' }) in service are" } else { 'the replaced appliances are' }
        $parts.Add("$whose $oldNow")
        $parts.Add('the export under export/<Name>/ is the rollback')
    } else {
        $parts.Add("no row is in service, so no replaced appliance is kept for a soak period yet; 'What failed' below says where each row stands, what was put back, and what to do")
    }
    if ($RowsNotDone -gt 0) { $parts.Add("-Resume -Apply continues an unfinished row at its first step not done$(if ($RowsDone -gt 0) { " ('What failed' below has the rows and the command)" })") }
    return "Next: $($parts -join '; ')."
}

function Test-UagImportReviewed {
    # (0.8.14) A resumed row whose import ended with differences is taken as
    # reviewed: the console said to review import/<Name>/ and resume, so the
    # resume is the go-ahead and the row continues at the second verification
    # instead of importing again (before 0.8.14 the import ran a second time
    # on the resume, with the same differences, and the row stopped at the
    # same place).
    # 0.10.3: only an import of the replacement the row holds now counts
    # (Test-UagStepCurrent): after the deploy step was set back and a new VM
    # deployed, the reviewed import belongs to the VM before it.
    param($State)
    if (-not ($null -ne $State -and $State.PSObject.Properties['steps'] -and $null -ne $State.steps -and $State.steps.PSObject.Properties['import'] -and [string]$State.steps.import.result -eq 'differences')) { return $false }
    return [bool](Test-UagStepCurrent -State $State -Step 'import')
}

function Get-UagOldVmDisplayName {
    # The name the VM of the appliance being replaced carries now, for the
    # console, the checklist and the startup notice: the suffixed name of
    # -RenameOld while the VM holds it (the record oldVm of the state), else
    # the recorded name, else the VmName column or the row's Name.
    param($State, [Parameter(Mandatory)]$Row)
    $rec = Get-UagOldVmRecord -State $State
    if ($rec -and $rec.RenamedTo) { return [string]$rec.RenamedTo }
    if ($rec -and $rec.Name) { return [string]$rec.Name }
    return (Get-UagOldVmName -Row $Row)
}

function Invoke-UagOldVmRenameBack {
    # The old VM back under its own name (0.10.0): after a declined or failed shutdown, and in the restore after a
    # failed child. -Record is the oldVm record (name: the original, id,
    # renamedTo). The VM is renamed back only when no other VM holds the
    # original name; when the name is taken (a half-created replacement) the
    # old VM keeps the suffixed name and Blocked says so. Never throws.
    # Returns Done (the VM carries its own name at the end), Blocked, Why,
    # Lines and Record (the record to write back: renamedTo cleared when
    # Done).
    param([Parameter(Mandatory)]$Vc, [pscredential]$Credential, [Parameter(Mandatory)][hashtable]$Record)
    $lines = [System.Collections.Generic.List[string]]::new()
    $rec = @{}
    foreach ($k in @($Record.Keys)) { $rec[$k] = $Record[$k] }
    $orig = [string]$rec['name']; $to = [string]$rec['renamedTo']; $id = [string]$rec['id']
    $out = { param([bool]$done, [bool]$blocked, [string]$why) return [pscustomobject]@{ Done = $done; Blocked = $blocked; Why = $why; Lines = @($lines); Record = $rec } }
    if (-not $to -or -not $orig -or $to -ceq $orig) { return (& $out $true $false '') }
    try {
        $o = Find-UagOldVm -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -VmId $id -Names @($to, $orig)
        if ($null -eq $o.Vm) { return (& $out $false $false "the old VM ($id) is not in vCenter $($Vc.VcHost) any more") }
        $cur = [string]$o.Vm.name
        if ($cur -ceq $orig) { $rec['renamedTo'] = ''; $lines.Add("'$orig' ($id) carries its own name again"); return (& $out $true $false '') }
        $other = @(Find-UagVCenterVm -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -Name $orig | Where-Object { [string]$_.vm -ne $id })
        if ($other.Count -gt 0) {
            # 0.11.7: this check stays whole-vCenter; the words say so.
            $why = "a VM named '$orig' ($(@($other | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')) holds the original name (the rename back looks at the whole vCenter: when this VM sits in another folder, the rename back can be done by hand in vCenter)"
            $lines.Add("'$cur' ($id) keeps its suffixed name: $why")
            return (& $out $false $true $why)
        }
        if (-not (Resolve-UagVcCredential -VcHost ([string]$Vc.VcHost) -Port ([int]$Vc.Port) -Default $Credential)) { return (& $out $false $false 'no vCenter credential for the rename back') }
        $rn = Rename-UagVCenterVm -VcHost $Vc.VcHost -Port $Vc.Port -Token $Vc.Token -Credential $Credential -VmId $id -NewName $orig
        foreach ($l in @($rn.Lines)) { $lines.Add([string]$l) }
        if ($rn.Ok) { $rec['renamedTo'] = ''; return (& $out $true $false '') }
        return (& $out $false $false "the rename back to '$orig' failed ($(@($rn.Lines)[-1]))")
    } catch {
        return (& $out $false $false "the rename back to '$orig' failed ($(Protect-Text ([string]$_.Exception.Message)))")
    }
}

function Invoke-UagInPlaceRename {
    # -RenameOld (0.10.0), between the export
    # and the shutdown: the VM of the appliance being replaced is renamed to
    # <its name><suffix> (OldVmSuffix of the context, '-old' when none), so
    # the replacement can take the original name and the old VM stays as the
    # rollback. The rename is the Web Services call Rename_Task on the VM's
    # id (Rename-UagVCenterVm), confirmed by reading the name back. The VM is
    # found by its id once a run recorded it (the state's oldVm, else the id
    # the pre-flight put on the plan), else by the VmName column or the
    # row's Name; several VMs under this name stop the row. Its original
    # name is the name vCenter holds, not the workbook's spelling of it. The
    # suffixed name must be free. A VM already under the suffixed name (a resumed
    # row) is left as it is: the step is written skipped. A rename which
    # fails stops the row before any downtime: the old appliance keeps
    # serving. The state gets the step 'rename' (ok, skipped, failed) and
    # the record oldVm with id, name (the original), renamedTo and
    # powerStateBefore (0.10.1: every other field of a recorded oldVm, the
    # drain flag drainQuiesced among them, is kept). Returns Ok, Rows and
    # OldVm.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $row = $Plan.Row; $name = $Plan.Name
    $started = Get-Date
    $lines = [System.Collections.Generic.List[string]]::new()
    $suffix = if ($Context.ContainsKey('OldVmSuffix') -and [string]$Context.OldVmSuffix) { [string]$Context.OldVmSuffix } else { '-old' }
    $rec = Get-UagOldVmRecord -State (Get-UagState -RunDir $runDir -Name $name)
    $oldName = Get-UagOldVmName -Row $row
    $result = 'failed'; $detail = ''; $vc = $null; $vmRec = $null
    try {
        if (-not (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) { throw 'no vCenter credential in this run (the rename needs the vCenter API)' }
        $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context.VcCred
        $knownId = if ($rec) { [string]$rec.Id } else { [string](Get-UagProp $Plan 'OldVmId') }
        $names = if ($rec) { @($rec.RenamedTo, $rec.Name, $oldName) } elseif ($knownId) { @([string](Get-UagProp $Plan 'OldVmName'), $oldName) } else { @($oldName) }
        $o = Find-UagOldVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $knownId -Names $names
        # 0.11.7: where each VM sits (Get-UagSameNameVmsText), never the advice to rename the VM of the appliance.
        if (@($o.Candidates).Count -gt 1) { throw "$(@($o.Candidates).Count) VMs are named '$oldName' in vCenter $($vc.VcHost) ($(@($o.Candidates | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')); the script does not choose between them. $(Get-UagSameNameVmsText -Vms @($o.Candidates) -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Datacenter (Get-UagPlanDatacenter -Plan $Plan -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token))" }
        if ($null -eq $o.Vm) { throw $(if ($knownId) { "the VM of the appliance being replaced ($knownId) no longer exists in vCenter $($vc.VcHost)" } else { "no VM named '$oldName' in vCenter $($vc.VcHost) (the VmName column names the VM of the appliance being replaced)" }) }
        $vm = $o.Vm; $id = [string]$vm.vm; $cur = [string]$vm.name
        # The original name: the one a run recorded; else the name the VM carries in vCenter
        # (never the workbook's spelling of it, which may differ in letter case); the name the
        # pre-flight saw only when the VM was renamed by other hands since.
        $planOrig = [string](Get-UagProp $Plan 'OldVmOriginalName')
        $orig = if ($rec -and $rec.Name) { [string]$rec.Name } elseif ($planOrig -and $planOrig -ine $cur) { $planOrig } else { $cur }
        $to = "$orig$suffix"
        # 0.10.1: the record is passed back whole, so the drain flag of an earlier attempt and the
        # power state the VM had before this run touched it survive the rename step.
        $vmRec = Get-UagOldVmTable -State (Get-UagState -RunDir $runDir -Name $name)
        if ($null -eq $vmRec) { $vmRec = @{} }
        $vmRec['name'] = $orig; $vmRec['id'] = $id; $vmRec['renamedTo'] = $(if ($cur -cne $orig) { $cur } else { '' })
        if (-not ($rec -and $rec.PowerStateBefore -and [string]$rec.Id -eq $id)) { $vmRec['powerStateBefore'] = [string]$vm.power_state }
        if (-not $vmRec.ContainsKey('drainQuiesced')) { $vmRec['drainQuiesced'] = $false }
        if ($to -ceq $orig) { throw "-OldVmSuffix is empty: the old VM would keep its name '$orig'" }
        if ($cur -ceq $to) {
            $result = 'skipped'; $detail = "'$to' ($id) carries the suffixed name already (renamed earlier in this run; its own name is '$orig')"
            $lines.Add($detail)
        } else {
            $taken = @(Find-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Name $to | Where-Object { [string]$_.vm -ne $id })
            if ($taken.Count -gt 0) { throw "a VM named '$to' exists in vCenter $($vc.VcHost) ($(@($taken | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')); the check of the suffixed name looks at the whole vCenter, so '$cur' is not renamed: pass another -OldVmSuffix, or leave -RenameOld out when the replacement goes to another VM folder than the old VM" }
            $rn = Rename-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Credential $Context.VcCred -VmId $id -NewName $to
            foreach ($l in @($rn.Lines)) { $lines.Add([string]$l) }
            if ([string]$rn.Name -and [string]$rn.Name -cne $orig) { $vmRec['renamedTo'] = [string]$rn.Name }
            if (-not $rn.Ok) { throw "'$cur' ($id) was not renamed to '$to' ($(@($rn.Lines)[-1])); the vCenter privilege is Virtual machine > Edit inventory > Rename" }
            $result = 'ok'; $detail = "'$cur' ($id) renamed to '$to' after $($rn.Seconds) s; the name '$orig' is free for the replacement"
        }
    } catch {
        $result = 'failed'; $detail = "$($_.Exception.Message); nothing was shut down and the old appliance keeps serving"
        Write-ErrorEntry -Message "    [FAILED] rename of '$oldName': $detail" -Stage 'rename' -Record $_
    } finally {
        if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token }
    }
    $ok = ($result -ne 'failed')
    foreach ($l in $lines) { Write-UiText "      $l" }
    $extra = if ($vmRec) { @{ oldVm = $vmRec } } else { $null }
    $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($ok) { 'exported' } else { 'failed' }) -Step 'rename' -Result $result -Detail $detail -ErrorText $(if ($ok) { '' } else { $detail }) -Extra $extra
    Write-UagRunLog -RunDir $runDir -Text "cycle $name rename $($result.ToUpperInvariant()) $detail"
    foreach ($l in $lines) { Write-UagRunLog -RunDir $runDir -Text "cycle $name rename: $l" }
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'rename' -Result $result -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1)) -Detail $detail))
    if ($result -eq 'ok') { Write-UiOk "    [renamed] $detail" } elseif (-not $ok) { Write-UiWarn "    [FAILED] rename: $detail" }
    return [pscustomobject]@{ Ok = $ok; Rows = @($rows); OldVm = $vmRec }
}

function Invoke-UagInPlaceShutdown {
    # -InPlace, between the export and the deploy: the appliance
    # being replaced is shut down through the vCenter API so its addresses
    # are free for the replacement. With -DrainSeconds it is quiesced first,
    # its 503 awaited and the drain waited out. The live power state decides
    # (a VM already off is left alone), so a resumed row shuts the old VM
    # down again when a failed deploy powered it back on. The plan's
    # addresses are probed after the power-off: one still answering belongs
    # to another host, the step fails and the old VM is powered on again,
    # unless a VM under the replacement's name with another id exists in
    # vCenter (0.9.0: the replacement of an earlier attempt may
    # hold the addresses; then the old VM stays off, the step 'restore' is
    # written skipped and the operator checks both). The drain and the probe
    # waits call the between-polls hook, so a block's exited children are
    # collected meanwhile.
    #
    # 0.10.0. The old VM is found by
    # its id once known (the state's oldVm record, else the id the pre-flight
    # put on the plan; Find-UagOldVm), so a VM renamed by -RenameOld is found
    # under its suffixed name; several VMs under the row's name stop the row.
    # The hard power-off is no longer automatic: ForcePowerOff of the context
    # goes to Stop-UagVCenterVm, which asks in this console without it. A
    # hard stop declined (the answer no, or no console) leaves the VM
    # running: the step fails with the word declined in its detail, nothing
    # is deployed for the row, the old appliance keeps serving. Whenever the
    # step fails with the old VM serving (declined, a stop which did not
    # take, the power-on after a busy address), a drain's quiesce is taken
    # back where the appliance never went down and a rename of this run is
    # taken back; a rename back left undone writes the step 'restore' as
    # partial (action needed). A hard stop declined after a guest shutdown
    # vCenter ACCEPTED is another matter: the guest may still power the VM
    # off, so nothing says the appliance serves; the take-back runs all the
    # same and the step 'restore' is written partial with both facts
    # (action needed; a resume finds a VM powered off meanwhile and goes
    # on). A power-on which fails after a busy address leaves the old VM
    # off, under its suffixed name when this run renamed it: the step
    # 'restore' is written failed (action needed). The oldVm record keeps
    # name (the original), id, powerStateBefore and renamedTo. Returns Ok,
    # Rows (the result rows of the step) and OldVm.
    #
    # 0.10.1. The record oldVm is passed back whole
    # (Get-UagOldVmTable), with drainQuiesced and the powerStateBefore first
    # recorded. The drain flag is set and written to the state BEFORE the
    # quiesce PUT, so a run stopped during a long drain keeps it, and every
    # take-back reads the recorded flag: a quiesce an earlier attempt of the
    # row set is taken back as well. After a busy address the old appliance
    # is powered on again but never un-quiesced from here: another host
    # answers on its addresses, so the step 'restore' is written partial
    # (un-quiesce once the conflict is cleared). A take-back un-quiesce which
    # fails writes 'restore' partial. A hard stop which failed behind an
    # accepted guest shutdown reads like a declined one: the VM may still
    # power off, nothing says it serves. An error of the shutdown call is
    # followed by a read of the power state: off, the old VM is left off with
    # nothing deployed; on or not readable, a guest shutdown may have been
    # requested (partial, as above). Any failed step leaving the old VM off
    # writes 'restore' failed (action needed). A launch stop of the block (a
    # sibling's child timed out) seen after the drain leaves the VM running:
    # the step is written skipped and the drain's quiesce taken back.
    # Returns Ok, Rows, OldVm and Stopped (the launch stop).
    #
    # 0.10.1. The drain flag is set only
    # when quiesceMode read false: a read which failed sends no quiesce and
    # leaves the flag as it was (the operator may have quiesced the
    # appliance; a later restore must not un-quiesce it). The record oldVm
    # is written right before the stop request in every run.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $OldIdentity)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $row = $Plan.Row; $name = $Plan.Name
    $started = Get-Date
    $lines = [System.Collections.Generic.List[string]]::new()
    $ok = $false; $detail = ''; $vc = $null; $vmRec = $null; $restoreSkipped = ''; $restorePartial = ''; $restoreFailed = ''; $guestPending = $false
    # offNow: the old VM is known to be powered off now; launchStopped: a sibling's timeout stopped the launches.
    $offNow = $false; $launchStopped = $false; $pendWhy = 'requested'
    # guardStop: the guard before the launch would stop this row, seen before the shutdown.
    $guardStop = ''
    $oldName = Get-UagOldVmName -Row $row
    $st0 = Get-UagState -RunDir $runDir -Name $name
    $rec = Get-UagOldVmRecord -State $st0
    $prevTable = Get-UagOldVmTable -State $st0
    $cur = if ($rec -and $rec.RenamedTo) { [string]$rec.RenamedTo } else { $oldName }
    $force = ($Context.ContainsKey('ForcePowerOff') -and [bool]$Context.ForcePowerOff)
    $allowOverwrite = ($Context.ContainsKey('AllowOverwrite') -and [bool]$Context.AllowOverwrite)
    # The record of the VM: the recorded one carried over whole (the drain flag of an earlier attempt among its fields).
    $newRec = {
        param([string]$orig, [string]$id, [string]$psNow, [string]$renamedTo)
        $t = if ($null -ne $prevTable -and [string]$prevTable['id'] -eq $id) { $prevTable.Clone() } else { @{} }
        $t['name'] = $orig; $t['id'] = $id; $t['renamedTo'] = $renamedTo
        if (-not [string]$t['powerStateBefore']) { $t['powerStateBefore'] = $psNow }
        $t['drainQuiesced'] = [bool]($t.ContainsKey('drainQuiesced') -and $t['drainQuiesced'] -eq $true)
        # 0.11.7: where the old VM sat against the folder of its replacement (the plan of this process;
        # a value recorded earlier is kept when the plan has none, as on a resume of a row past its lookup).
        $inT = [string](Get-UagProp $Plan 'OldVmInTarget'); if ($inT -or -not $t.ContainsKey('inTarget')) { $t['inTarget'] = $inT }
        $fo = [string](Get-UagProp $Plan 'OldVmWhere'); if ($fo -or -not $t.ContainsKey('folder')) { $t['folder'] = $fo }
        return $t
    }
    # serving: '' (the old VM is off, or its state is not known), 'up' (it never went down), 'booting' (powered on again).
    $serving = ''
    Write-UiText "    shutdown of the appliance being replaced: VM '$cur' through vCenter$(if ([int]$Context.DrainSeconds -gt 0) { " after a drain of $([int]$Context.DrainSeconds) s" })"
    try {
        try {
            if (-not (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) { throw 'no vCenter credential in this run (the shutdown needs the vCenter API)' }
            $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context.VcCred
            $knownId = if ($rec) { [string]$rec.Id } else { [string](Get-UagProp $Plan 'OldVmId') }
            $names = if ($rec) { @($rec.RenamedTo, $rec.Name, $oldName) } elseif ($knownId) { @([string](Get-UagProp $Plan 'OldVmName'), $oldName) } else { @($oldName) }
            $o = Find-UagOldVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $knownId -Names $names
            # 0.11.7: where each VM sits (Get-UagSameNameVmsText), never the advice to rename the VM of the appliance.
            if (@($o.Candidates).Count -gt 1) { throw "$(@($o.Candidates).Count) VMs are named '$oldName' in vCenter $($vc.VcHost) ($(@($o.Candidates | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')); the script does not choose between them. $(Get-UagSameNameVmsText -Vms @($o.Candidates) -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Datacenter (Get-UagPlanDatacenter -Plan $Plan -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token))" }
            $gone = ($null -eq $o.Vm)
            # 0.11.7: ovftool --overwrite deleted it only when it sat in the folder of its replacement under the same name.
            $outside = ($null -ne $prevTable -and [string]$prevTable['inTarget'] -eq 'no')
            if ($gone -and $rec -and $allowOverwrite -and [string]$Plan.VmName -eq [string]$rec.Name -and $outside) {
                throw "the VM of the appliance being replaced ($knownId, last known as '$cur') is no longer in vCenter $($vc.VcHost): it sat outside the folder of its replacement, so ovftool --overwrite did not delete it, and nothing of this run deletes a VM there; the tasks and events of vCenter name who removed it"
            }
            if ($gone -and -not ($rec -and $allowOverwrite -and [string]$Plan.VmName -eq [string]$rec.Name)) {
                if ($knownId) { throw "the VM of the appliance being replaced ($knownId, last known as '$cur') no longer exists in vCenter $($vc.VcHost)" }
                throw "no VM named '$oldName' in vCenter $($vc.VcHost) (the VmName column names the VM of the appliance being replaced)"
            }
            if ($gone) {
                # The same-name case of -AllowOverwrite on a resume: ovftool --overwrite deleted the old VM in the earlier attempt.
                $lines.Add("the old VM '$cur' ($($rec.Id)) no longer exists (deleted by ovftool --overwrite in the earlier attempt); nothing to shut down")
                $ok = $true; $detail = "the old VM '$cur' ($($rec.Id)) no longer exists; nothing to shut down"
                $vmRec = & $newRec ([string]$rec.Name) ([string]$rec.Id) ([string]$rec.PowerStateBefore) ([string]$rec.RenamedTo)
            } else {
                $vm = $o.Vm
                $cur = [string]$vm.name
                $orig = if ($rec -and $rec.Name) { [string]$rec.Name } else { $cur }
                $vmRec = & $newRec $orig ([string]$vm.vm) ([string]$vm.power_state) $(if ($cur -cne $orig) { $cur } else { '' })
                if ([string]$vm.power_state -eq 'POWERED_OFF') {
                    $lines.Add("'$cur' is already powered off (shut down earlier)")
                    $ok = $true; $detail = "'$cur' already powered off"; $offNow = $true
                } else {
                    # The VM runs: until the stop takes, the old appliance serves.
                    $serving = 'up'
                    # A VM the guard before the launch would stop is, as
                    # a rule, there now already. Asked here with the session of this step (one name query), so
                    # the appliance is not drained and shut down for a launch which will not take place: the
                    # step reads skipped, a rename of this run is taken back, and the step guard is written
                    # failed below. A query which cannot be made decides nothing (Get-UagEarlyGuardStop).
                    if (-not ($st0 -and (Test-UagStepOk -State $st0 -Step 'deploy'))) { $guardStop = Get-UagEarlyGuardStop -Plan $Plan -Context $Context -Vc $vc -OldVmId ([string]$vm.vm) -State $st0 }
                    if ($guardStop) {
                        $launchStopped = $true
                        throw "not shut down: the guard before the launch would stop '$($Plan.VmName)' (a VM holds its name), so the old appliance '$cur' keeps serving"
                    }
                    if ([int]$Context.DrainSeconds -gt 0) {
                        $oa = $null; $prevAuth = $script:UagLiftedAuth
                        try {
                            $oa = Open-UagRowAuth -Row $row -Context $Context
                            $script:UagLiftedAuth = $oa
                            # 0.10.1: the drain flag is set only when the
                            # read answered false. A read which failed ($null) says nothing about the
                            # appliance, which the operator may have quiesced before the run: no quiesce
                            # is sent, the flag stays as it was, so no restore un-quiesces it later.
                            $qNow = Get-UagQuiesceMode -Token ''
                            $quiesced = $true
                            if ($qNow -eq $true) { $lines.Add("$($row.Fqdn): quiesceMode already true$(if ($vmRec['drainQuiesced']) { ' (set by the drain of an earlier attempt of this run)' })") }
                            elseif ($qNow -eq $false) {
                                # The flag first, in the state at once: a run stopped during the PUT or
                                # the drain keeps it, and the restore of a later attempt takes it back.
                                $vmRec['drainQuiesced'] = $true
                                $null = Write-UagState -RunDir $runDir -Row $row -Extra @{ oldVm = $vmRec }
                                Set-UagQuiesceMode -Token '' -Enable $true
                                $lines.Add("$($row.Fqdn): quiesceMode set to true (drain)")
                            } else {
                                $quiesced = $false
                                $lines.Add("$($row.Fqdn): no quiesce before the shutdown (quiesceMode could not be read, so the run does not change it)")
                            }
                            # 0.11.6: the URL the old appliance holds, from its export of this run; /favicon.ico with one line when it cannot be read.
                            $oh = ''
                            $oIp0 = [string](Get-UagProp $OldIdentity 'Ip0')
                            if ($quiesced -and $oIp0) {
                                $eh = Get-UagExportHealthUri -RunDir $runDir -Name $name -Ip0 $oIp0
                                $oh = [string]$eh.Uri
                                $hn = Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the export of the old appliance' = $eh })
                                if ($hn) { $lines.Add("$($row.Fqdn): $hn") }
                                # A full URL gives its path and query on the ip0 of the old appliance, with one line.
                                $fn = Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the export of the old appliance' = $eh })
                                if ($fn) { $lines.Add("$($row.Fqdn): $fn") }
                            }
                            if ($oh) {
                                $h = Wait-UagHealthStatus -Uri $oh -Want 503 -TimeoutSeconds ([int]$Context.CutoverWaitSeconds) -SkipCertificateCheck:$Context.SkipCertificateCheck
                                # The URL and the answer in the display form.
                                $lines.Add("$($row.Fqdn): $(Hide-UagUrlUserInfo -Text $oh -Value) answered $(if ($h.Ok) { '503' } else { Hide-UagUrlUserInfo -Text ([string]$h.Detail) }) after $($h.Seconds) s$(if ($h.Ok) { ' (out of the pool)' } else { ', 503 expected; the drain goes on' })")
                            }
                        } catch { $lines.Add("$($row.Fqdn): no quiesce before the shutdown ($($_.Exception.Message))") }
                        finally { Close-UagAuth -Auth $oa; $script:UagLiftedAuth = $prevAuth }
                        $lines.Add("draining $([int]$Context.DrainSeconds) s before the shutdown")
                        # 5 s slices, the hook between them (0.9.0): a sibling's child exiting
                        # during the drain is collected at once.
                        $left = [int]$Context.DrainSeconds
                        while ($left -gt 0) { Invoke-UagBetweenPolls; $slice = [math]::Min(5, $left); Start-Sleep -Seconds $slice; $left -= $slice }
                        # 0.10.1: a sibling's child which timed out during the drain stops every further
                        # launch of the block: the old appliance is not shut down for a
                        # replacement which will not be launched.
                        $bs = $script:UagCycleBlockState
                        if ($bs -is [System.Collections.IDictionary] -and $bs.Contains('LaunchesStopped') -and [bool]$bs['LaunchesStopped']) {
                            $launchStopped = $true
                            throw "not shut down: $([string]$bs['StoppedBy'])'s child timed out during the drain of '$cur'; no further launch in this block, so the old appliance keeps serving; -Resume launches it"
                        }
                    }
                    # 0.11.7: the check after a sibling's child (Test-UagKeptVms, from
                    # the between-polls hook during the rename, the drain or its 503 wait) may have found a
                    # VM kept outside the folder of a new VM gone: no later shutdown in this run, so the
                    # old appliance keeps serving (the step reads skipped, the drain's quiesce and a
                    # rename of this run are taken back).
                    if ($script:UagLaunchStop) {
                        $launchStopped = $true
                        throw "not shut down: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child, so no further launch or shutdown takes place in this run and the old appliance '$cur' keeps serving; -Resume launches it"
                    }
                    $stop = $null
                    # 0.10.1: the record goes to the state right before
                    # the stop request in every run, not only with -DrainSeconds or -RenameOld, so a
                    # parent stopped between the power-off and the end of this step leaves the id on
                    # record and the resume accepts the VM it finds powered off.
                    $null = Write-UagState -RunDir $runDir -Row $row -Extra @{ oldVm = $vmRec }
                    try {
                        $stop = Stop-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $vmRec['id'] -VmName $cur -TimeoutSeconds ([int]$Context.ShutdownWaitSeconds) -ForcePowerOff:$force
                    } catch {
                        # 0.10.1: the call ended in an error (an expired session, vCenter unreachable):
                        # the power state is read again before anything is said about the appliance.
                        $stopErr = Protect-Text ([string]$_.Exception.Message)
                        $now = ''
                        try { $now = [string](Get-UagVCenterVmPower -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $vmRec['id']) } catch { $now = '' }
                        if ($now -eq 'POWERED_OFF') { $serving = ''; $offNow = $true; throw "the shutdown of '$cur' ended in an error ($stopErr); the VM reads POWERED_OFF now" }
                        # On, or not readable: a guest shutdown may have been requested before the error.
                        $guestPending = $true; $pendWhy = 'error'
                        throw "the shutdown of '$cur' ended in an error ($stopErr); the VM reads $(if ($now) { $now } else { 'an unknown power state' }) now. Nothing is deployed for this row"
                    }
                    foreach ($l in $stop.Lines) { $lines.Add($l) }
                    if (-not $stop.Ok) {
                        $method = [string](Get-UagProp $stop 'Method')
                        $guestAsked = [bool](Get-UagProp $stop 'GuestRequested')
                        $last = ([string]@($stop.Lines)[-1]) -replace ('^' + [regex]::Escape($cur) + ':\s*'), ''
                        if ($method -eq 'declined') {
                            if ($guestAsked) {
                                # The guest shutdown was accepted and may still complete: the appliance
                                # is not said to serve, and the row reads action needed (below).
                                $guestPending = $true
                                throw "shutdown declined: '$cur' $last. Nothing is deployed for this row"
                            }
                            throw "shutdown declined: '$cur' $last. Nothing is deployed for this row and the old appliance keeps serving"
                        }
                        if ($method -eq 'hard' -and $guestAsked) {
                            # 0.10.1: the hard stop failed behind a guest shutdown vCenter accepted: the
                            # guest may still power the VM off, so nothing says the appliance serves.
                            $guestPending = $true
                            throw "'$cur' did not power off ($last). Nothing is deployed for this row"
                        }
                        throw "'$cur' did not power off ($($stop.Lines[-1]))"
                    }
                    $serving = ''; $offNow = $true
                    $ok = $true; $detail = "'$cur' powered off ($($stop.Method)) after $($stop.Seconds) s"
                }
            }
            # The addresses must be free now: one still answering is another host's.
            if (-not ($Context.ContainsKey('NoAddressProbe') -and $Context.NoAddressProbe)) {
                $addrs = @($Plan.Ip0, $Plan.Ip1, $Plan.Ip2 | Where-Object { $_ })
                $busy = @()
                foreach ($attempt in 1..3) {
                    $busy = @()
                    foreach ($ip in $addrs) { $ev = @(Test-UagAddressInUse -Address $ip); if ($ev.Count -gt 0) { $busy += "$ip ($($ev -join ', '))" } }
                    if ($busy.Count -eq 0) { break }
                    if ($attempt -lt 3) { Invoke-UagBetweenPolls; Start-Sleep -Seconds 10 }
                }
                if ($busy.Count -gt 0) {
                    $lines.Add("address(es) still in use after the power-off: $($busy -join '; ')")
                    # A VM under the replacement's name whose id is not the old VM's is
                    # the replacement itself (an earlier attempt's child); the old VM is
                    # then left off and both are the operator's to check.
                    # 0.11.7: only a VM in the folder of the replacement, or one OVF Tool was
                    # told to replace, can be it; a VM positively elsewhere is not, and the old
                    # VM is powered on again as with no VM of the name. In doubt as 0.11.6.
                    $repl = @(Find-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Name $Plan.VmName | Where-Object { [string]$_.vm -ne $vmRec['id'] })
                    $busyDoubt = @()
                    if ($repl.Count -gt 0) {
                        $bsc = Get-UagPlanNameScope -Plan $Plan -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Cache @{}
                        $bsp = Split-UagNameHits -Hits $repl -Scope $bsc -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Name ([string]$Plan.VmName)
                        if (-not $bsp.Doubt) {
                            $told = @(@(Get-UagProp $Plan 'OverwriteVmIds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
                            $inIds = @($bsp.InFolder | ForEach-Object { [string]$_.vm })
                            # 0.11.7:
                            # a VM of the name which is powered on and not listed for the folder may be the
                            # replacement of an earlier launch whose folder was renamed or moved since, and it
                            # may hold the addresses: the old VM stays off and the row reads action needed. With
                            # no launch of the row on record no VM of the name is a replacement of this run, and
                            # the rule of 0.11.7 stands (the old VM is powered on again). With a launch on record
                            # a VM is let go only when the record nameSeen listed it before the start of the
                            # child and did not mark it replaceable: a record written after the child (main
                            # writes one again for a row still to deploy on a resume) proves nothing.
                            $stB = Get-UagState -RunDir $runDir -Name $name
                            if (Test-UagRowLaunchSeen -State $stB -RunDir $runDir -Name $name) {
                                $seenB = Get-UagNameSeenRecord -State $stB -Plan $Plan
                                $seenOut = @()
                                if ($null -ne $seenB) {
                                    $before = $false
                                    $atSeen = ConvertTo-UagStateTime -Value $seenB.At
                                    $atChild = ConvertTo-UagStateTime -Value (Get-UagProp (Get-UagProp $stB 'child') 'startedAt')
                                    if ($atSeen -ne [datetime]::MinValue -and $atChild -ne [datetime]::MinValue) { $before = ($atSeen.ToUniversalTime() -lt $atChild.ToUniversalTime()) }
                                    if ($before) { $seenOut = @($seenB.Ids | Where-Object { $_ -notin @($seenB.Replaceable) }) }
                                }
                                $busyDoubt = @($repl | Where-Object { [string]$_.vm -notin $inIds -and [string]$_.vm -notin $told -and [string]$_.power_state -eq 'POWERED_ON' -and [string]$_.vm -notin $seenOut })
                            }
                            $doubtIds = @($busyDoubt | ForEach-Object { [string]$_.vm })
                            $repl = @($repl | Where-Object { [string]$_.vm -in $inIds -or [string]$_.vm -in $told -or [string]$_.vm -in $doubtIds })
                        }
                    }
                    if ($repl.Count -gt 0 -and $busyDoubt.Count -gt 0 -and $busyDoubt.Count -eq $repl.Count) {
                        # The wording of the restore (Invoke-UagInPlaceRestore, its doubt branch).
                        $ok = $false
                        $whatOn = if ($busyDoubt.Count -eq 1) { "the only VM named '$($Plan.VmName)' ($([string]$busyDoubt[0].vm)) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch)" }
                                  else { "$($busyDoubt.Count) VMs are named '$($Plan.VmName)' ($(@($busyDoubt | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')), powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch)" }
                        $detail = "another host answers on $($busy -join '; '); the replacement cannot be told apart: $whatOn, while the old VM '$cur' ($($vmRec['id'])) is powered off. Nothing is powered by the script, so two appliances never answer on one address. Check in vCenter which VM is the replacement: to roll back, power it off, then '$cur' on; to go on, fix the cause and -Resume"
                        $restoreSkipped = $detail
                        $lines.Add("[action needed] $detail")
                    } elseif ($repl.Count -gt 0) {
                        $ok = $false
                        $detail = "another host answers on $($busy -join '; '); the replacement VM '$($Plan.VmName)' exists in vCenter ($([string]$repl[0].power_state)), so the old VM stays off: check both by hand"
                        $restoreSkipped = $detail
                        $lines.Add("[action needed] $detail")
                    } elseif ($gone) {
                        $ok = $false; $detail = "another host answers on $($busy -join '; '); the old VM no longer exists, so nothing is powered on: check the addresses by hand"
                    } else {
                        $back = Start-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $vmRec['id'] -VmName $cur
                        foreach ($l in $back.Lines) { $lines.Add($l) }
                        $ok = $false
                        if ($back.Ok) {
                            $serving = 'booting'; $offNow = $false
                            $detail = "another host answers on $($busy -join '; '); the old appliance was powered on again"
                        } else {
                            # The power-on did not take: the old VM is off, nothing serves on its addresses
                            # but the other host, and a VM renamed by this run keeps the suffixed name.
                            $kept = [string]$vmRec['renamedTo']
                            $backWhy = ([string]@($back.Lines)[-1]) -replace ('^' + [regex]::Escape($cur) + ':\s*'), ''
                            $detail = "another host answers on $($busy -join '; '); the old appliance could NOT be powered on again ($backWhy)"
                            $restoreFailed = "the old VM '$cur' ($($vmRec['id'])) is powered off and could not be powered on again ($backWhy)$(if ($kept) { "; it still carries the suffixed name '$kept' of -RenameOld (its own name is '$($vmRec['name'])')" }). Power it on in vCenter by hand; or clear the address held by the other host and -Resume (the run finds the VM by its id and goes on)"
                            $lines.Add("[action needed] $restoreFailed")
                        }
                    }
                } else { $lines.Add("the addresses of the replacement are free ($($addrs -join ', '))") }
            }
        } catch {
            $ok = $false; $detail = $_.Exception.Message
            if (-not $launchStopped) { Write-ErrorEntry -Message "    [FAILED] shutdown of '$cur': $detail" -Stage 'shutdown' -Record $_ }
        }
        # The step failed and the old appliance serves (again), or may yet go down by a guest shutdown
        # already accepted: what this step and the rename did to it is taken back.
        if (-not $ok -and $serving -and $vc -and $vmRec) {
            if ([bool]$vmRec['drainQuiesced'] -and $serving -eq 'up') {
                # The recorded flag decides (0.10.1): a quiesce set by an earlier attempt of the row is this run's too.
                $oa = $null; $prevAuth = $script:UagLiftedAuth
                try {
                    $oa = Open-UagRowAuth -Row $row -Context $Context
                    $script:UagLiftedAuth = $oa
                    Set-UagQuiesceMode -Token '' -Enable $false
                    $vmRec['drainQuiesced'] = $false
                    $lines.Add("$($row.Fqdn): quiesceMode set back to false ($(if ($guestPending) { 'the appliance serves again for as long as it stays up' } else { 'the appliance serves again' }))")
                } catch {
                    $uqText = "$($row.Fqdn) is still quiesced by the drain, out of the load balancer's pool: un-quiesce it in the Admin UI ($($_.Exception.Message))"
                    $lines.Add("[action needed] $uqText")
                    $restorePartial = if ($restorePartial) { "$restorePartial. Also: $uqText" } else { $uqText }
                } finally { Close-UagAuth -Auth $oa; $script:UagLiftedAuth = $prevAuth }
            } elseif ([bool]$vmRec['drainQuiesced']) {
                # Powered on again after a busy address (0.10.1): it boots quiesced, and another host answers
                # on its addresses, so nothing logs in there (the admin password would go to whatever answers).
                $uqText = "$($row.Fqdn) was quiesced for the drain and boots quiesced, out of the load balancer's pool; another host answers on its addresses, so the run does not log in there: once the address conflict is cleared, un-quiesce it in the Admin UI, or -Resume (the shutdown runs again)"
                $lines.Add("[action needed] $uqText")
                $restorePartial = if ($restorePartial) { "$restorePartial. Also: $uqText" } else { $uqText }
            }
            if ([string]$vmRec['renamedTo']) {
                $rb = Invoke-UagOldVmRenameBack -Vc $vc -Credential $Context.VcCred -Record $vmRec
                foreach ($l in @($rb.Lines)) { $lines.Add([string]$l) }
                $vmRec = $rb.Record
                if ($rb.Done) { $detail += "; the old VM carries its own name '$($vmRec['name'])' again" }
                else {
                    $rbText = "the old VM ($($vmRec['id'])) $(if ($guestPending) { 'keeps' } else { 'serves under' }) its suffixed name '$($vmRec['renamedTo'])': $($rb.Why). Rename it back to '$($vmRec['name'])' in vCenter, or -Resume (the rename and the shutdown run again)"
                    $lines.Add("[action needed] $rbText")
                    $restorePartial = if ($restorePartial) { "$rbText. Also: $restorePartial" } else { $rbText }
                }
            }
            if ($guestPending) {
                # A hard power-off declined, or failed, after an ACCEPTED guest shutdown (or a shutdown
                # call which ended in an error): the VM may still power off by itself, moments or minutes
                # later, with nothing deployed. The state is not known to be stable, so the row reads
                # action needed (the step restore, partial).
                $nowName = if ([string]$vmRec['renamedTo']) { [string]$vmRec['renamedTo'] } else { [string]$vmRec['name'] }
                $head = if ($pendWhy -eq 'error') { "the shutdown of the old VM '$nowName' ($($vmRec['id'])) ended in an error and a guest shutdown may have been requested" }
                        else { "a guest shutdown was requested for the old VM '$nowName' ($($vmRec['id'])) and may still complete" }
                $pend = "${head}: the VM may power off by itself, with nothing deployed for this row. Check its power state in vCenter; when it is off, power it on again by hand, or -Resume (the run finds it off and goes on with the deploy)"
                $lines.Add("[action needed] $pend")
                $restorePartial = if ($restorePartial) { "$restorePartial. Also: $pend" } else { $pend }
            }
        } elseif (-not $ok) {
            # The step failed with nothing to take back from here (the lookup or the vCenter session
            # failed, or the VM is off): a VM this run renamed keeps the suffixed name, and the line says so.
            $kept = if ($vmRec) { [string]$vmRec['renamedTo'] } elseif ($rec) { [string]$rec.RenamedTo } else { '' }
            $own = if ($vmRec) { [string]$vmRec['name'] } elseif ($rec) { [string]$rec.Name } else { '' }
            # 0.10.1: renamed by this run and its state not read is not a plain failure: action needed.
            if ($kept -and $own -and $kept -cne $own -and $vmRec) { $lines.Add("the old VM carries the suffixed name '$kept' of -RenameOld (its own name is '$own'); -Resume finds it by its vCenter id and goes on from here") }
            elseif ($kept -and $own -and $kept -cne $own) {
                $restorePartial = "the old VM carries the suffixed name '$kept' of -RenameOld (its own name is '$own') and its power state was not read: check it in vCenter, rename it back by hand to stop here; -Resume finds it by its vCenter id and goes on from here"
                $lines.Add("[action needed] $restorePartial")
            }
        }
        # 0.10.1: a failed step which leaves the old VM powered off (an error after the stop took, a
        # replacement lookup which failed after a busy address) is never a plain failure: nothing is
        # deployed and nothing serves on the addresses, so the row reads action needed.
        if (-not $ok -and -not $launchStopped -and $offNow -and $vmRec -and -not ($restoreSkipped -or $restoreFailed -or $restorePartial)) {
            $nowName = if ([string]$vmRec['renamedTo']) { [string]$vmRec['renamedTo'] } else { [string]$vmRec['name'] }
            $restoreFailed = "the old VM '$nowName' ($($vmRec['id'])) is powered off and nothing is deployed for this row ($(Protect-Text $detail))$(if ([string]$vmRec['renamedTo']) { "; it carries the suffixed name of -RenameOld (its own name is '$($vmRec['name'])')" }). Power it on in vCenter by hand, then -Resume (the shutdown runs again)"
            $lines.Add("[action needed] $restoreFailed")
        }
    } finally {
        if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token }
    }
    foreach ($l in $lines) { if ($l -like '`[action needed`]*') { Write-UiWarn "    $l" } else { Write-UiText "      $l" } }
    # The record is written only when the VM was found: a failed lookup must not wipe the id of an earlier step.
    $extra = if ($vmRec) { @{ oldVm = $vmRec } } else { $null }
    $result = if ($ok) { 'ok' } elseif ($launchStopped) { 'skipped' } else { 'failed' }
    $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($result -ne 'failed') { 'exported' } else { 'failed' }) -Step 'shutdown' -Result $result -Detail $detail -ErrorText $(if ($result -eq 'failed') { $detail } else { '' }) -Extra $extra
    Write-UagRunLog -RunDir $runDir -Text "cycle $name shutdown $($result.ToUpperInvariant()) $detail"
    foreach ($l in $lines) { Write-UagRunLog -RunDir $runDir -Text "cycle $name shutdown: $l" }
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'shutdown' -Result $result -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1)) -Detail $detail))
    if ($guardStop -and $launchStopped) {
        # The stop is the guard's, seen before the shutdown. The step guard is
        # written failed (the state failed, no deploy step: no child ran), before a restore step of the take-back above,
        # which stays the newest step of the row when a rename could not be taken back (action needed).
        $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'guard' -Result 'failed' -Detail $guardStop -ErrorText $guardStop
        Write-UagRunLog -RunDir $runDir -Text "cycle $name guard FAILED (before the shutdown) $guardStop"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'guard' -Result 'failed' -Detail $guardStop))
    }
    if ($restoreSkipped) {
        # The row reads action-needed through this step (Get-UagCycleRowOutcome).
        $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result 'skipped' -Detail $restoreSkipped
        Write-UagRunLog -RunDir $runDir -Text "cycle $name restore skipped $restoreSkipped"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'restore' -Result 'skipped' -Detail $restoreSkipped))
    } elseif ($restoreFailed) {
        # The old VM is off with nothing deployed: action needed, as a refused power-on of the restore is.
        $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result 'failed' -Detail $restoreFailed -ErrorText $restoreFailed
        Write-UagRunLog -RunDir $runDir -Text "cycle $name restore failed $restoreFailed"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'restore' -Result 'failed' -Detail $restoreFailed))
    } elseif ($restorePartial) {
        $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result 'partial' -Detail $restorePartial
        Write-UagRunLog -RunDir $runDir -Text "cycle $name restore partial $restorePartial"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'restore' -Result 'partial' -Detail $restorePartial))
    }
    if ($launchStopped) { Write-UiNote "    [not shut down] $detail" }
    elseif (-not $ok) { Write-UiWarn "    [FAILED] shutdown: $detail" }
    if ($guardStop -and $launchStopped) { Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $guardStop" -Stage 'guard' }
    return [pscustomobject]@{ Ok = $ok; Rows = @($rows); OldVm = $vmRec; Stopped = $launchStopped }
}

function Test-UagInPlaceLaunchGuard {
    # The guard before every in-place launch (0.10.0): the stock script hands ovftool --powerOffTarget
    # --overwrite, so a VM holding the INI's name at launch would be powered
    # off and deleted. The name is looked up; a VM under it stops the row
    # unless it is one the operator was told about and let pass: with
    # -AllowOverwrite (AllowOverwrite of the context) a VM which is powered
    # off, the old VM of the row and the VM a restore of this row recorded
    # (0.11.6: it was every VM under the
    # name), else only the VMs whose ids the pre-flight put on the plan
    # (OverwriteVmIds: the VM left by this row's earlier attempt). A lookup
    # which cannot be made stops the row too: without it nothing says the
    # name is free. Read only. Returns Ok, Detail (why not) and Lines.
    #
    # 0.11.7: the guard of every launch the per-folder rule let through as
    # well (NameRelaxed: Deploy and side by side too, Invoke-UagLaunchGuard),
    # and it judges like the dry run, through Get-UagPlanNameScope and
    # Split-UagNameHits, with the folder resolved again right before the
    # launch with a cache of its own: OVF Tool reads --vmFolder by its path
    # at the launch, and a folder renamed or moved since the dry run leaves
    # the path to another folder. A folder id other than the one the dry run
    # judged (NameScope.FolderId) is a doubt, and the whole vCenter decides;
    # a folder the INI names which is gone stops the launch. The lookups are
    # tried up to three times 5 s apart (a doubt of a relaxed plan too), a
    # refused login never twice. The VMs in the folder are judged as before;
    # a VM the dry run called elsewhere and promised to keep (NameSeen.kept)
    # never passes, -AllowOverwrite or not, when it may sit in the folder
    # now. The answer carries Seen, the snapshot of the record nameSeen
    # (ids, replaceable, kept, folderId, where), and Tries. -DeployRule: the
    # guard of a Deploy, where -AllowOverwrite lets the VMs in the folder
    # pass, as the lookup of a Deploy does; a cycle keeps its own rule.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $State, [switch]$DeployRule)
    $lines = [System.Collections.Generic.List[string]]::new()
    $vmName = [string]$Plan.VmName
    $relaxed = [bool](Get-UagProp $Plan 'NameRelaxed')
    $judged = Get-UagProp $Plan 'NameScope'
    $found = @(); $vc = $null; $where = ''; $vcKey = ''; $scope = $null; $split = $null; $err = ''; $refused = $false; $tries = 0
    foreach ($try in 1..3) {
        $tries = $try; $vc = $null; $err = ''; $refused = $false; $scope = $null; $split = $null; $noCred = $false
        try {
            if (-not (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) { $noCred = $true; throw 'no vCenter credential in this run' }
            $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context['VcCred']
            $where = [string]$vc.VcHost; $vcKey = "$($vc.VcHost):$($vc.Port)".ToLowerInvariant()
            $found = @(Find-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Name $vmName)
            if ($found.Count -gt 0 -or $relaxed) {
                $scope = Get-UagLaunchNameScope -Plan $Plan -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Cache @{}
                if ($found.Count -gt 0) { $split = Split-UagNameHits -Hits $found -Scope $scope -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -Name $vmName }
            }
        } catch {
            $err = Protect-Text ([string]$_.Exception.Message)
            $refused = ($null -eq $vc -and $err -match '^HTTP 40[13]:')
        } finally { if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token } }
        # A doubt which a second try cannot lift (the rule closed for the run) is not tried again.
        $unsure = ($relaxed -and -not $err -and [string](Get-UagProp $scope 'Kind') -ne 'closed' -and (($null -ne $split -and [string]$split.Doubt) -or ($null -ne $scope -and -not $scope.Known -and [string]$scope.Kind -ne 'absent')))
        if (($err -and ($refused -or $noCred)) -or (-not $err -and -not $unsure) -or $try -eq 3) { break }
        Start-Sleep -Seconds 5
    }
    if ($err) {
        return [pscustomobject]@{ Ok = $false; Lines = @($lines); Seen = $null; Tries = $tries
                                  Detail = "not launched: the name '$vmName' could not be looked up in vCenter before the launch ($err$(if ($tries -gt 1) { "; $tries tries" })); a VM holding it would be deleted by ovftool --overwrite" }
    }
    $folder = [string](Get-UagProp $scope 'Folder')
    if ($null -ne $scope -and [string]$scope.Kind -eq 'absent') {
        return [pscustomobject]@{ Ok = $false; Lines = @($lines); Seen = $null; Tries = $tries
                                  Detail = "not launched: the VM folder '$folder' the new VM goes to ([General] folder) is no longer in datacenter '$($scope.Datacenter)' of vCenter ${where}, so OVF Tool would stop at the deployment. Create the folder again or correct [General] folder, then -Resume" }
    }
    $judgedId = [string](Get-UagProp $judged 'FolderId')
    $doubt = ''
    if ($null -ne $scope -and $scope.Known -and $judgedId -and [string]$scope.FolderId -ne $judgedId) {
        $doubt = "the path of $(Get-UagNameScopeText -Scope $scope) leads to the folder $($scope.FolderId) now, not to the folder the dry run judged ($judgedId): renamed or moved since"
    } elseif ($null -ne $split -and [string]$split.Doubt) { $doubt = [string]$split.Doubt }
    elseif ($relaxed -and $null -ne $scope -and -not $scope.Known) { $doubt = [string]$scope.Why }
    $perFolder = ($null -ne $split -and -not $doubt -and [bool]$split.Asked)
    $inFolder = @(if ($perFolder) { $split.InFolder } else { $found })
    $elsewhere = @(if ($perFolder) { $split.Elsewhere })
    if ($doubt) { $lines.Add("the name '$vmName' is judged on the whole vCenter before the launch: $doubt") }
    $scopeText = if ($perFolder -or ($null -ne $scope -and $scope.Known -and -not $doubt)) { Get-UagNameScopeText -Scope $scope } else { '' }
    $all = ($Context.ContainsKey('AllowOverwrite') -and [bool]$Context.AllowOverwrite)
    $named = @(@(Get-UagProp $Plan 'OverwriteVmIds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $promised = @(@(Get-UagProp (Get-UagProp $Plan 'NameSeen') 'kept') | Where-Object { $_ } | ForEach-Object { [string]$_ })
    # 0.11.7: a VM an earlier record nameSeen of the row kept is kept for good on this run folder
    # (Get-UagKeptBeforeIds), whatever the switches; it is never spared below.
    $keptEarlier = @(Get-UagKeptBeforeIds -Plan $Plan -State $State | Where-Object { $_ -notin $promised })
    $promised = @(@($promised) + @($keptEarlier))
    # In a cycle -AllowOverwrite no longer lets every VM pass. It replaces a VM
    # which is POWERED_OFF, the old VM of the row and the VM a restore of this row recorded; any other VM which is not
    # powered off (one which appeared, or was powered on, since the pre-flight) stops the launch (Get-UagGuardBlockedVms).
    # 0.11.7: judged on the VMs in the folder the new VM goes to; side by side the VM the pre-flight took
    # for the VM of the earlier attempt (EarlierVmId) is spared too, as the lookup of 0.11.6 lets it pass there. A
    # Deploy (-DeployRule, from Invoke-UagLaunchGuard) keeps the rule of the lookup of a Deploy: -AllowOverwrite
    # replaces the VM.
    $spared = @(@(Get-UagGuardSparedIds -Plan $Plan -State $State) + @([string](Get-UagProp $Plan 'EarlierVmId')) | Where-Object { $_ } | Select-Object -Unique)
    $byRule = @(if (-not ($DeployRule -and $all)) { @(Get-UagGuardBlockedVms -Vms $inFolder -AllowOverwrite $all -Named $named -Spared $spared) | ForEach-Object { [string]$_.vm } })
    $blocked = @($inFolder | Where-Object { [string]$_.vm -in $promised -or [string]$_.vm -in $byRule })
    $text = { param([object[]]$vms) return (@($vms | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ') }
    # 0.11.7: the power state of every VM of the answer, for the check after the child.
    $seenStates = [ordered]@{}; foreach ($v in $found) { if ([string]$v.vm -and -not $seenStates.Contains([string]$v.vm)) { $seenStates[[string]$v.vm] = [string]$v.power_state } }
    $seen = [ordered]@{ name = $vmName; vcenter = $vcKey; ids = @($found | ForEach-Object { [string]$_.vm } | Select-Object -Unique); states = $seenStates
                        replaceable = @($inFolder | Where-Object { [string]$_.vm -notin @($blocked | ForEach-Object { [string]$_.vm }) } | ForEach-Object { [string]$_.vm } | Select-Object -Unique)
                        kept = @($elsewhere | ForEach-Object { [string]$_.vm } | Select-Object -Unique)
                        folderId = $(if ($scopeText) { [string]$scope.FolderId } else { '' }); where = $scopeText }
    if ($found.Count -eq 0) {
        $lines.Add("no VM named '$vmName' in vCenter ${where}: the name is free for the replacement$(if ($scopeText) { " ($scopeText, the folder it goes to, confirmed)" })")
        return [pscustomobject]@{ Ok = $true; Lines = @($lines); Detail = ''; Seen = $seen; Tries = $tries }
    }
    if ($blocked.Count -eq 0) {
        if ($inFolder.Count -gt 0) { $lines.Add("a VM named '$vmName' ($(& $text $inFolder)) exists in $(if ($scopeText) { "$scopeText of vCenter $where" } else { "vCenter $where" }) and ovftool --overwrite replaces it: $(if ($all) { '-AllowOverwrite' } else { 'the VM left by the earlier attempt of this row, named in the pre-flight' })") }
        if ($elsewhere.Count -gt 0) { $lines.Add("the name '$vmName' is free in $scopeText, the folder the new VM goes to; the VMs of the name elsewhere stay as they are: $(& $text $elsewhere)") }
        return [pscustomobject]@{ Ok = $true; Lines = @($lines); Detail = ''; Seen = $seen; Tries = $tries }
    }
    $rec = Get-UagOldVmRecord -State $State
    $oldId = if ($rec) { [string]$rec.Id } else { [string](Get-UagProp $Plan 'OldVmId') }
    $isOld = ($oldId -and @($blocked | Where-Object { [string]$_.vm -eq $oldId }).Count -gt 0)
    $wasKept = (@($blocked | Where-Object { [string]$_.vm -in $promised }).Count -gt 0)
    $earlierHit = @($blocked | Where-Object { [string]$_.vm -in $keptEarlier } | ForEach-Object { [string]$_.vm })
    $why = if ($doubt) { 'the folder could not be confirmed (see above)' } else { 'it sits in this folder now' }
    $who = if ($isOld -and $wasKept) { "It is the VM of the appliance being replaced, which the dry run found outside the folder the replacement goes to and kept as the rollback: $why. Check in vCenter where both VMs sit, then -Resume; or give the replacement another name in the INI" }
           elseif ($wasKept) { "The dry run found it outside the folder the new VM goes to and kept it: $why (moved or renamed into the folder, or the folder renamed or moved). Check in vCenter where it sits, then -Resume" }
           elseif ($isOld) { "It is the VM of the appliance being replaced: its name was not freed. Give the replacement another name in the INI, or pass -RenameOld (the old VM is renamed and kept) or -AllowOverwrite (ovftool deletes it)" }
           else { 'It is not a VM this run made or was told to replace: rename or remove it in vCenter, or pass -AllowOverwrite; then -Resume' }
    # A run with -RenameOld, which excludes -AllowOverwrite, is advised no switch. With
    # -AllowOverwrite the VMs left here are not powered off and are neither the old VM of the row
    # nor the VM of its earlier attempt. 0.11.7: a VM the dry run kept outside the folder keeps the
    # text of 0.11.7, which advises no switch either.
    if (-not $wasKept -and $Context.ContainsKey('RenameOld') -and [bool]$Context.RenameOld) { $who = Get-UagGuardRenameOldText -IsOld:$isOld }
    if ($all -and -not $wasKept) { $who = Get-UagGuardNoSwitchText }
    if ($earlierHit.Count -gt 0) {
        $launched0 = ''
        try { $launched0 = [string](Get-UagProp (Get-UagLaunchedVmName -State $State -RunDir ([string]$Context['RunDir']) -Name ([string]$Plan.Name)) 'Name') } catch { $launched0 = '' }
        $who = Get-UagKeptVmRefusal -Ids $earlierHit -Launched $launched0
    }
    $at = if ($scopeText) { " in $scopeText, the folder the new VM goes to" } else { '' }
    return [pscustomobject]@{ Ok = $false; Lines = @($lines); Seen = $null; Tries = $tries
                              Detail = "not launched: a VM named '$vmName' exists in vCenter $where ($(& $text $blocked))$at; uagdeploy runs ovftool with --powerOffTarget --overwrite and would delete it. $who" }
}

function Invoke-UagInPlaceLaunchGuard {
    # The guard as a step of the row, the last thing before its child: a
    # launch let pass writes one console line and nothing in the state; a
    # launch stopped writes the step 'guard' failed (the state failed; no
    # deploy step, so a later resume does not take the VM in the way for a
    # leftover of this run) and puts the old VM back at once
    # (Invoke-UagInPlaceRestore -NotLaunched: powered on again, renamed back
    # when its name is free). Returns Ok and Rows.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    # 0.11.7: a launch let pass rewrites the record nameSeen with what the
    # guard saw (by 'guard'), so check 1 past the child leaves out the VMs
    # listed under the name right before the launch.
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $name = $Plan.Name
    $g = Test-UagInPlaceLaunchGuard -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name)
    foreach ($l in @($g.Lines)) { Write-UiText "      $l"; Write-UagRunLog -RunDir $runDir -Text "cycle $name guard: $l" }
    if ($g.Ok) {
        $seenNow = Get-UagProp $g 'Seen'
        if ($null -ne $seenNow) { Save-UagNameSeenRecord -RunDir $runDir -Plan $Plan -By 'guard' -Seen $seenNow }
        return [pscustomobject]@{ Ok = $true; Rows = @() }
    }
    Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $($g.Detail)" -Stage 'guard'
    $null = Write-UagState -RunDir $runDir -Row $Plan.Row -State 'failed' -Step 'guard' -Result 'failed' -Detail $g.Detail -ErrorText $g.Detail
    Write-UagRunLog -RunDir $runDir -Text "cycle $name guard FAILED $($g.Detail)"
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'guard' -Result 'failed' -Detail $g.Detail))
    foreach ($r in (Invoke-UagInPlaceRestore -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name) -NotLaunched)) { $rows.Add($r) }
    return [pscustomobject]@{ Ok = $false; Rows = @($rows) }
}

function Test-UagKeptVms {
    # The check after a child (0.11.7). The per-folder rule rests on one reading not verified live:
    # OVF Tool's --overwrite leaves a VM of the name outside its --vmFolder
    # alone (docs/NOT-YET-PROVEN.md, 117-1). So after the verdict of every child
    # whose record nameSeen keeps VMs outside the folder each of them is read
    # by its id. All present and as they were: the step untouched ok, one
    # line. One gone: the step untouched failed naming it, and
    # $script:UagLaunchStop set to the detail: no later launch and no later
    # shutdown in this run, while the row's own chain goes on (in place the
    # appliance would otherwise stay down); the exit code is 1 and 'What
    # failed' names it. No kept id: no request at all, nothing written.
    # Returns the result row, or nothing.
    #
    # A kept VM whose power state, or name, is no
    # longer the one nameSeen recorded right before the launch (states) counts
    # as one gone, since OVF Tool may keep the id of a VM it replaces and
    # powers the new VM on. The reads are tried again after a failure, a
    # refused login never twice (the pattern of the guard), and reads which
    # still fail write the step failed too, with the stop: a VM which cannot
    # be read is not known to be there. -ChildRunning (a child left
    # running after its time, maybe still uploading): nothing is read; the
    # step untouched is written skipped, so a later process of the run
    # judges every name on the whole vCenter (Get-UagNameRuleClosedReason).
    #
    # A failed step untouched closes the
    # per-folder rule for the whole run folder, so a vCenter which does
    # not answer for a moment right after a child (busy after an OVF import)
    # must not cost the rest of the run: the reads get the window of the
    # other waits of a cycle, six tries 12 s apart (about a minute), before
    # they count as failed; one note says so after the first failure. A
    # refused login is still never sent again. No way reopens the rule in a
    # run folder after a read which could not be made: not built. -RunningWhy:
    # the words of -ChildRunning for a child an earlier process started.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $State, [switch]$ChildRunning, [string]$RunningWhy = '')
    $seen = Get-UagNameSeenRecord -State $State -Plan $Plan
    $kept = @(if ($null -ne $seen) { @($seen.Kept) | Where-Object { $_ } })
    if ($kept.Count -eq 0) { return }
    $runDir = $Context.RunDir; $name = $Plan.Name
    $tag = if ($Context.ContainsKey('InPlace')) { 'cycle' } else { 'deploy' }
    $where = if ([string]$seen.Where) { " ($($seen.Where))" } else { '' }
    $what = "the VMs of the name '$($Plan.VmName)' kept outside the folder the new VM went to$where"
    if ($ChildRunning) {
        $result = 'skipped'
        $runWords = if ($RunningWhy) { $RunningWhy } else { 'the child of this row was left running after its time and may still upload' }
        $detail = "$what were not read: $runWords, so every later process of this run judges each name on the whole vCenter"
        Write-UiNote "    [note] $detail"
    } else {
        $gone = [System.Collections.Generic.List[string]]::new(); $changed = [System.Collections.Generic.List[string]]::new()
        $err = ''; $tries = 0; $maxTries = 6; $gapSeconds = 12
        foreach ($try in 1..$maxTries) {
            $tries = $try; $vc = $null; $err = ''; $refused = $false; $noCred = $false
            $gone.Clear(); $changed.Clear()
            try {
                if (-not (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) { $noCred = $true; throw 'no vCenter credential in this run' }
                $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context['VcCred']
                foreach ($id in $kept) {
                    $v = Get-UagVCenterVmById -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $id
                    if ($null -eq $v) { $gone.Add([string]$id); continue }
                    $was = [string](Get-UagProp $seen.States ([string]$id))
                    if ($was -and [string]$v.power_state -and [string]$v.power_state -ne $was) { $changed.Add("$id changed ($was before the launch, $([string]$v.power_state) now)") }
                    elseif ([string]$v.name -and [string]$v.name -ine [string]$Plan.VmName) { $changed.Add("$id changed (named '$([string]$v.name)' now)") }
                }
            } catch {
                $err = Protect-Text ([string]$_.Exception.Message)
                $refused = ($null -eq $vc -and $err -match '^HTTP 40[13]:')
            } finally { if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token } }
            if (-not $err -or $refused -or $noCred -or $try -eq $maxTries) { break }
            if ($try -eq 1) { Write-UiNote "    [note] $what could not be read in vCenter after the child ($err); the read is tried again, up to $maxTries times over about a minute" }
            Start-Sleep -Seconds $gapSeconds
        }
        $stopText = 'so no later launch and no later shutdown of this run takes place'
        if ($err) {
            $result = 'failed'
            $detail = "$what could not be read in vCenter after the child ($err$(if ($tries -gt 1) { "; $tries tries" })): whether they are still there is not known, $stopText. -Resume goes on with the rows not launched"
        } elseif ($gone.Count -eq 0 -and $changed.Count -eq 0) {
            $result = 'ok'
            $detail = "$what are still in vCenter as they were before the launch ($($kept -join ', '))"
            Write-UiText "    $detail"
        } else {
            $result = 'failed'
            $parts = @(@(if ($gone.Count -gt 0) { "$($gone -join ', ') $(if ($gone.Count -eq 1) { 'is' } else { 'are' }) no longer in vCenter" }) + @($changed))
            $detail = "$what did not stay as they were after the child: $($parts -join '; '). OVF Tool may replace a VM of the name outside its --vmFolder after all, $stopText. Check in vCenter whether it was removed or changed by hand during the run (its tasks and events name who did it); -Resume goes on with the rows not launched"
        }
        if ($result -eq 'failed') {
            if (-not $script:UagLaunchStop) { $script:UagLaunchStop = $detail }
            Write-ErrorEntry -Message "    [FAILED] untouched: $detail" -Stage 'untouched'
        }
    }
    $null = Write-UagState -RunDir $runDir -Row $Plan.Row -Step 'untouched' -Result $result -Detail $detail -ErrorText $(if ($result -eq 'failed') { $detail } else { '' })
    Write-UagRunLog -RunDir $runDir -Text "$tag $name untouched $result $detail"
    return (Get-UagResultRow -Plan $Plan -Step 'untouched' -Result $result -Detail $detail)
}

function Invoke-UagLaunchGuard {
    # 0.11.7: the guard right before the
    # launch of a row the per-folder rule let through (NameRelaxed) in
    # -Mode Deploy and in a cycle side by side, where nothing is shut down
    # first: the test of the in-place guard (Test-UagInPlaceLaunchGuard). A
    # pass rewrites the record nameSeen (by 'guard'); a stop writes the step
    # guard failed and the state failed, with no restore (nothing was
    # changed): nothing is launched for the row. It closes the two ways the
    # per-folder rule opens: a VM called elsewhere moved or renamed into the
    # folder before the launch, and the folder renamed or moved while another
    # folder takes its path. Returns Ok, Rows and Detail.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $name = $Plan.Name
    $tag = if ($Context.ContainsKey('InPlace')) { 'cycle' } else { 'deploy' }
    $g = Test-UagInPlaceLaunchGuard -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name) -DeployRule:($tag -eq 'deploy')
    foreach ($l in @($g.Lines)) { Write-UiText "      $l"; Write-UagRunLog -RunDir $runDir -Text "$tag $name guard: $l" }
    if ($g.Ok) {
        $seenNow = Get-UagProp $g 'Seen'
        if ($null -ne $seenNow) { Save-UagNameSeenRecord -RunDir $runDir -Plan $Plan -By 'guard' -Seen $seenNow }
        return [pscustomobject]@{ Ok = $true; Rows = @(); Detail = '' }
    }
    Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $($g.Detail)" -Stage 'guard'
    $null = Write-UagState -RunDir $runDir -Row $Plan.Row -State 'failed' -Step 'guard' -Result 'failed' -Detail $g.Detail -ErrorText $g.Detail
    Write-UagRunLog -RunDir $runDir -Text "$tag $name guard FAILED $($g.Detail)"
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'guard' -Result 'failed' -Detail $g.Detail))
    return [pscustomobject]@{ Ok = $false; Rows = @($rows); Detail = [string]$g.Detail }
}

function Invoke-UagInPlaceRestore {
    # -InPlace after a failed deploy or verification: when the replacement VM
    # is absent or powered off, the old VM is powered on again so the
    # appliance serves while the cause is fixed (-Resume shuts it down
    # again); when the replacement is powered on, both hold the addresses
    # and the operator decides (the two by-hand steps are printed). With
    # -ChildRunning (0.9.0: the child outlived -ChildTimeoutMinutes and may
    # still upload) nothing is powered: the step is written skipped with the
    # action needed, and -Resume judges the child's transcript once its
    # window has ended.
    #
    # 0.10.0. The old VM is found by its id
    # (Find-UagOldVm), under whatever name it carries. After the power-on a
    # VM renamed by -RenameOld is renamed back to its own name when no other
    # VM holds this name; when the name is taken (a half-created
    # replacement) it keeps the suffixed name, serves again, and the step is
    # written partial: the row reads action needed with both names in the
    # detail. -NotLaunched (the guard stopped the launch): the VM under the
    # INI's name is not this run's replacement, so the old VM is put back
    # whatever state this other VM is in. The VM seen under the
    # replacement's name after a failed child is recorded (leftoverVm: id,
    # name, powerState), so a resume lets ovftool --overwrite replace this VM
    # and no other. Returns the result rows of the 'restore' step.
    #
    # 0.10.1. The un-quiesce of a drained appliance
    # goes through Invoke-UagDrainUnquiesce: the identity recorded at the
    # export must answer at the address. -DeferDrainRestore (a restore run
    # from the between-polls hook, inside another row's chain): no wait for
    # the admin API here; the step is written partial with the record
    # drainRestore pending, and the block loop completes it at its next safe
    # point (Complete-UagDrainRestore). The rename back starts from the
    # whole record (Get-UagOldVmTable), so the drain flag is never lost. A
    # restore which powers the old VM on again after a deploy step ok (the
    # verification failed) sets the deploy step back to failed, so -Resume
    # shuts the old VM down again and deploys, as the detail says, instead
    # of verifying the old appliance at the replacement's address. An old VM
    # found running already (step 1c of the cycle row: the operator powered
    # it on, the replacement is off or gone) is left as it is and the detail
    # says 'is powered on already', never 'powered on again'.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$State, [switch]$ChildRunning, [switch]$NotLaunched, [switch]$DeferDrainRestore)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $row = $Plan.Row; $name = $Plan.Name
    $rec = Get-UagOldVmRecord -State $State
    # Set by the shutdown step when this run quiesced the appliance for the drain (0.10.1).
    $drainFlag = Test-UagDrainFlag -State $State
    $baseRec = Get-UagOldVmTable -State $State
    $oldName = Get-UagOldVmDisplayName -State $State -Row $row
    $oldId = if ($rec) { [string]$rec.Id } else { '' }
    $vc = $null; $result = 'failed'; $detail = ''; $poweredBack = $false
    $extra = @{}
    $lines = [System.Collections.Generic.List[string]]::new()
    try {
        if ($ChildRunning) {
            $childPid = 0
            if ($State.PSObject.Properties['child'] -and $State.child) { $childPid = [int](Get-UagProp $State.child 'pid') }
            $result = 'skipped'
            $detail = "the child (pid $childPid) still runs; when its window has ended, -Resume judges its transcript. No power change: the old VM '$oldName' stays off while the replacement '$($Plan.VmName)' may still be uploading"
            $lines.Add("[action needed] $detail")
            throw [System.OperationCanceledException]::new('child running')
        }
        if (-not $oldId) { throw "no record of the old VM in state/$name.json (the shutdown step did not run); if the replacement is not serving, power '$oldName' on in vCenter by hand" }
        $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context.VcCred
        # 0.11.7: the replacement told apart
        # by its id (Find-UagPlanVm), never the first VM vCenter lists under its name. In doubt any
        # candidate powered on counts as the replacement running: the old VM is never powered on
        # while a VM of the replacement's name the run cannot rule out runs, and leftoverVm names
        # no VM (an id '' lets no VM of the name pass the pre-flight of the resume).
        $pv = Find-UagPlanVm -Plan $Plan -State $State -Vc $vc -AllowOverwrite:([bool]$Context['AllowOverwrite'])
        $cands = @($pv.Candidates | Where-Object { [string]$_.vm -ne $oldId })
        $doubtOn = $false
        # 0.11.7: the VM told apart carries the old VM's id (OVF Tool kept the id of the
        # VM it replaced under -AllowOverwrite): the old VM is the one replaced, and nothing is powered.
        # Only on evidence (Test-UagReplacedUnderOldId: powered on, the
        # old VM having been left off), and never with -NotLaunched, where no child ran. The untouched
        # old VM reads the same way (the only VM of the name, its id replaceable), still powered off
        # after a child which changed nothing: it takes the branch of 0.11.6 below, read by its id and
        # powered on again, the replacement reading as absent.
        $replacedInPlace = (-not $NotLaunched -and (Test-UagReplacedUnderOldId -Found $pv -OldId $oldId -Seen (Get-UagNameSeenRecord -State $State -Plan $Plan)))
        if ($replacedInPlace) { $newState = [string]$pv.Vm.power_state; $newId = [string]$pv.Vm.vm }
        elseif ($null -ne $pv.Vm -and [string]$pv.Vm.vm -ne $oldId) { $newState = [string]$pv.Vm.power_state; $newId = [string]$pv.Vm.vm }
        elseif ($pv.Doubt -and $cands.Count -gt 0) {
            $doubtOn = (@($cands | Where-Object { [string]$_.power_state -eq 'POWERED_ON' }).Count -gt 0)
            $newState = if ($doubtOn) { 'POWERED_ON' } else { [string]$cands[0].power_state }; $newId = ''
        } else { $newState = 'absent'; $newId = '' }
        # 0.11.7: a VM taken after its recorded id answered 404 is never recorded
        # as the VM left behind, and a restore which could not tell the replacement apart names the VMs
        # it saw (doubt), so the pre-flight of the resume says why none of them passes.
        # A VM listed under the name before the launch whose power state changed since (How 'changed') is not the VM the
        # child left either: a VM the run kept may be one --powerOffTarget reached. Recorded as 'reregistered' is: no
        # id, the VM named in doubt.
        $recGone = [bool](Get-UagProp $pv 'RecordGone')
        $noLeftId = ($recGone -or [string](Get-UagProp $pv 'How') -eq 'changed')
        $leftDoubt = @(if ($noLeftId -or ($pv.Doubt -and $null -eq $pv.Vm)) { $cands | ForEach-Object { [string]$_.vm } })
        $leftId = if ($noLeftId) { '' } else { $newId }
        if (-not $NotLaunched) {
            $lo = @{ id = $leftId; name = [string]$Plan.VmName; powerState = $newState; at = (Get-Date).ToString('o') }
            if ($leftDoubt.Count -gt 0) { $lo['doubt'] = @($leftDoubt) }
            $extra['leftoverVm'] = $lo
        }
        $o = if ($replacedInPlace) { [pscustomobject]@{ Vm = $null; Candidates = @(); Gone = $true } } else { Find-UagOldVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $oldId -Names @($rec.RenamedTo, $rec.Name) }
        # Two VMs under one name: each named with its id and its folder in the texts below.
        $baseOld = Get-UagProp $State 'oldVm'
        $twin = ([string]$rec.Name -and [string]$Plan.VmName -ieq [string]$rec.Name)
        # 0.11.7: what ovftool --overwrite could replace is a VM of the name the old VM
        # carried at the launch, the suffixed name of -RenameOld when this run renamed it.
        $atLaunch = if ([string]$rec.RenamedTo) { [string]$rec.RenamedTo } else { [string]$rec.Name }
        $twinAtLaunch = ($atLaunch -and [string]$Plan.VmName -ieq $atLaunch)
        $seenRec = Get-UagNameSeenRecord -State $State -Plan $Plan
        $newAt = if ($null -ne $seenRec -and [string]$seenRec.Where) { " in $($seenRec.Where)" } else { '' }
        $oldAt = if ([string](Get-UagProp $baseOld 'folder')) { " in $([string](Get-UagProp $baseOld 'folder'))" } else { '' }
        if ($null -eq $o.Vm) {
            # The same-name case with the old VM in the folder of its replacement: ovftool --overwrite deleted it
            # before the failure. Any other case: nothing of this run deletes a VM (0.11.7).
            $result = 'skipped'
            $inT = [string](Get-UagProp $baseOld 'inTarget')
            # 0.11.7: the old VM of the same name sat outside the folder of its replacement, so a
            # deletion is either OVF Tool reaching outside its --vmFolder after all or a hand in vCenter.
            $how = if ($replacedInPlace) { "no longer exists as the rollback: ovftool --overwrite replaced it under the same name and kept its id, which the replacement carries now" }
                   elseif ($twinAtLaunch -and $inT -ne 'no') { 'no longer exists (deleted by ovftool --overwrite under the same name)' }
                   elseif ($twinAtLaunch) { 'sat outside the folder of its replacement under the same name and is no longer in vCenter: OVF Tool may replace a VM of the name outside its --vmFolder after all (docs/NOT-YET-PROVEN.md, 117-1), or it was removed by hand (the tasks and events of vCenter name who removed it)' }
                   else { 'is no longer in vCenter (nothing of this run deletes a VM there; the tasks and events of vCenter name who removed it)' }
            $detail = "the old VM '$oldName' ($oldId) $how and the replacement '$($Plan.VmName)' is $newState; the rollback is the export under export/$name/ deployed with the previous OVA, or -Resume to deploy the replacement again"
            $lines.Add("[action needed] $detail")
        } elseif ($doubtOn -and -not $NotLaunched) {
            $result = 'skipped'
            # 0.11.7: one VM of the name, powered on and not listed for the folder.
            $whatOn = if ($cands.Count -eq 1) { [string]$pv.Doubt } else { "$($cands.Count) VMs are named '$($Plan.VmName)' ($(@($cands | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ')) and one of them is powered on" }
            $detail = "the replacement cannot be told apart: $whatOn, while the old VM '$oldName' ($oldId) is powered off. Nothing is powered by the script, so two appliances never answer on one address. Check in vCenter which VM is the replacement: to roll back, power it off, then '$oldName' on; to go on, fix the cause and -Resume"
            $lines.Add("[action needed] $detail")
        } elseif ($newState -eq 'POWERED_ON' -and -not $NotLaunched) {
            $result = 'skipped'
            $renamed = ($rec.RenamedTo -and $rec.Name -and [string]$o.Vm.name -cne [string]$rec.Name)
            $detail = if ($renamed -and [string]$rec.Name -eq [string]$Plan.VmName) { "both VMs exist: '$($Plan.VmName)' is powered on (its verification failed) and the old VM '$oldName' (renamed from '$($rec.Name)') is powered off. To roll back: power '$($Plan.VmName)' off, rename it or delete it, rename '$oldName' back to '$($rec.Name)' and power it on, in vCenter. To go on: fix the cause and -Resume (the verification runs again)" }
                      elseif ($twin) { "both VMs exist under the name '$($Plan.VmName)': the replacement ($newId$newAt) is powered on (its verification failed) and the old VM ($oldId$oldAt) is powered off. To roll back: power $newId off, then $oldId on, in vCenter. To go on: fix the cause and -Resume (the verification runs again)" }
                      else { "both VMs exist: '$($Plan.VmName)' is powered on (its verification failed) and '$oldName' is powered off. To roll back: power '$($Plan.VmName)' off, then '$oldName' on, in vCenter. To go on: fix the cause and -Resume (the verification runs again)" }
            $lines.Add("[action needed] $detail")
        } else {
            $cur = [string]$o.Vm.name
            $why = if ($NotLaunched) { "nothing was launched under the name '$($Plan.VmName)'" } else { "the replacement '$($Plan.VmName)' is $newState" }
            $on = $false; $wasOn = $false
            if ([string]$o.Vm.power_state -eq 'POWERED_ON') { $lines.Add("$why; '$cur' is powered on already"); $on = $true; $wasOn = $true }
            else {
                $lines.Add("$why; powering '$cur' on again")
                $back = Start-UagVCenterVm -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token -VmId $oldId -VmName $cur
                foreach ($l in $back.Lines) { $lines.Add($l) }
                $on = [bool]$back.Ok
                if (-not $on) { $detail = "'$cur' did not power on ($($back.Lines[-1]))" }
            }
            if ($on) {
                $poweredBack = -not $NotLaunched
                $note = if ($NotLaunched) { 'nothing was launched' } else { "the replacement is $newState" }
                # 0.10.1: an old VM found running (powered on by hand, seen by step 1c of the cycle row) is
                # not said to be powered on again by the run.
                $onText = if ($wasOn) { 'is powered on already' } else { 'powered on again' }
                $result = 'ok'; $detail = "'$cur' $onText ($note); -Resume shuts it down again and deploys"
                if ($rec.RenamedTo -and $cur -cne [string]$rec.Name) {
                    $rbRec = if ($null -ne $baseRec) { $baseRec.Clone() } else { @{} }
                    $rbRec['name'] = [string]$rec.Name; $rbRec['id'] = $oldId; $rbRec['powerStateBefore'] = [string]$rec.PowerStateBefore; $rbRec['renamedTo'] = $cur
                    $rbRec['drainQuiesced'] = $drainFlag
                    $rb = Invoke-UagOldVmRenameBack -Vc $vc -Credential $Context.VcCred -Record $rbRec
                    foreach ($l in @($rb.Lines)) { $lines.Add([string]$l) }
                    $extra['oldVm'] = $rb.Record
                    if ($rb.Done) { $detail = "'$($rec.Name)' $(if ($wasOn) { 'is powered on already and was renamed back' } else { 'powered on again and renamed back' }) from '$cur' ($note); -Resume renames it, shuts it down again and deploys" }
                    else {
                        $result = 'partial'
                        $detail = "the old VM ($oldId) is $(if ($wasOn) { 'powered on' } else { 'powered on again' }) and serves, but keeps its suffixed name '$cur': $($rb.Why). Its own name is '$($rec.Name)'. -Resume goes on from here$(if ($rb.Blocked -and -not $NotLaunched) { " and replaces the VM under '$($rec.Name)' through ovftool --overwrite" }); to stop here, remove the VM under '$($rec.Name)' and rename '$cur' back in vCenter"
                        $lines.Add("[action needed] $detail")
                    }
                }
                if ($drainFlag -and $DeferDrainRestore) {
                    # 0.10.1: from the between-polls hook nothing waits for the admin API (another row's
                    # chain is in progress); the block loop completes the un-quiesce at its next safe point.
                    # Every restore of the block loop defers it, so the
                    # text names both waits: the steps in progress, then the admin API.
                    $pendText = "$($row.Fqdn) boots quiesced from the drain: the un-quiesce is pending, once the steps in progress are over and its admin API answers (if the run ends first, un-quiesce it in the Admin UI once it is up)"
                    $lines.Add($pendText)
                    $extra['drainRestore'] = @{ pending = $true; result = $result; detail = $detail }
                    if (-not $extra.ContainsKey('oldVm')) { $extra['oldVm'] = $baseRec }
                    if ($result -eq 'ok') { $result = 'partial' }
                    $detail = "$detail. Un-quiesce pending: $pendText"
                } elseif ($drainFlag) {
                    # 0.10.1: this run quiesced the appliance for the drain;
                    # it boots quiesced, so quiesceMode is set back to false once its admin API answers.
                    $lines.Add("$($row.Fqdn) boots quiesced from the drain; waiting for its admin API to set quiesceMode back to false")
                    $uq = Invoke-UagDrainUnquiesce -Plan $Plan -Context $Context -State $State
                    if ($uq.Ok) {
                        $lines.Add($uq.Text)
                        $cleared = if ($extra.ContainsKey('oldVm') -and $extra['oldVm'] -is [System.Collections.IDictionary]) { $extra['oldVm'] } else { $null }
                        if ($null -eq $cleared -and $null -ne $baseRec) { $cleared = $baseRec; $extra['oldVm'] = $cleared }
                        if ($null -ne $cleared) { $cleared['drainQuiesced'] = $false }
                    } else {
                        $lines.Add("[action needed] $($uq.Text)")
                        if ($result -eq 'ok') { $result = 'partial'; $detail = "$detail. Action needed: $($uq.Text)" } else { $detail = "$detail. Also: $($uq.Text)" }
                    }
                } elseif ([int]$(if ($Context.ContainsKey('DrainSeconds')) { $Context.DrainSeconds } else { 0 }) -gt 0) { $lines.Add("$($row.Fqdn) may still be quiesced from the drain before its shutdown (503 on its health URL, out of the load balancer's pool): un-quiesce it in the Admin UI once it is up") }
            }
        }
    } catch {
        if ($_.Exception -isnot [System.OperationCanceledException]) {
            $detail = $_.Exception.Message
            Write-ErrorEntry -Message "    [FAILED] restore of '$oldName': $detail" -Stage 'restore' -Record $_
        }
    } finally { if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token } }
    foreach ($l in $lines) { if ($l -like '`[action needed`]*') { Write-UiWarn "    $l" } else { Write-UiText "      $l" } }
    if ($result -eq 'ok') { Write-UiOk "    [restored] $detail" } elseif ($result -eq 'failed') { Write-UiWarn "    [FAILED] restore: $detail" }
    # A pending un-quiesce of an earlier call (a run which ended before its safe point) is closed by this restore.
    if (-not $extra.ContainsKey('drainRestore') -and $null -ne (Get-UagProp $State 'drainRestore')) { $extra['drainRestore'] = @{ pending = $false; result = ''; detail = '' } }
    if ($poweredBack) {
        # 0.10.1: the old VM serves again after a deploy step ok (its verification failed): the deploy
        # step is set back, before the restore step, so the resume shuts the old VM down again and
        # deploys instead of verifying the old appliance at the replacement's address.
        $dep = Get-UagProp (Get-UagProp $State 'steps') 'deploy'
        if ($null -ne $dep -and [string](Get-UagProp $dep 'result') -eq 'ok') {
            $sd = "set back by the restore: the replacement '$($Plan.VmName)' was deployed, but its verification failed and the old VM is powered on again; -Resume shuts the old VM down again and deploys (ovftool --overwrite replaces the VM left under '$($Plan.VmName)')"
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $sd
            Write-UagRunLog -RunDir $runDir -Text "cycle $name deploy set back $sd"
            # 0.10.3: the resume deploys a new VM; what was recorded for this one counts for nothing.
            $null = Close-UagReplacementRecords -RunDir $runDir -Row $row -Why 'the deploy step was set back by the restore'
        }
    }
    $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result $result -Detail $detail -ErrorText $(if ($result -eq 'failed') { $detail } else { '' }) -Extra $(if ($extra.Count -gt 0) { $extra } else { $null })
    Write-UagRunLog -RunDir $runDir -Text "cycle $name restore $result $detail"
    foreach ($l in $lines) { Write-UagRunLog -RunDir $runDir -Text "cycle $name restore: $l" }
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'restore' -Result $result -Detail $detail))
    return @($rows)
}

function Get-UagStartupNotice {
    # The note for the vCenter administrators at the end of a cycle: the
    # replaced VMs should leave the hosts' automatic startup list and the new
    # ones should join it. The current setting is not shown: the vSphere
    # Automation (REST) API has no operation for the host autostart manager
    # (vim.host.AutoStartManager is SOAP only; PowerCLI Get-VMStartPolicy
    # reads it). One row per plan whose state is done: the old VM from the
    # state's oldVm record (in place; the suffixed name when -RenameOld
    # renamed it) or the VmName column, else Name; the new VM from
    # the INI. Returns the lines (an ASCII table), or nothing when no row is
    # done.
    #
    # 0.11.7: when the old VM and its replacement share a name
    # (Test-UagSharedVmName), both cells carry the id and the folder of their
    # VM (oldVm.id and oldVm.folder; the record newVm and the folder the
    # lookup judged, NameScope), so the two entries of the startup list are
    # told apart.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir)
    $rows = [System.Collections.Generic.List[object]]::new()
    $tag = { param([string]$n, [string[]]$parts) $kept = @($parts | Where-Object { $_ }); if ($kept.Count) { return "$n ($($kept -join ', '))" }; return $n }
    foreach ($p in @($Plans)) {
        $st = Get-UagState -RunDir $RunDir -Name $p.Name
        if (-not $st -or $st.state -ne 'done') { continue }
        # The name the old VM carries now: the suffixed one after -RenameOld (0.10.0).
        $old = Get-UagOldVmDisplayName -State $st -Row $p.Row
        $new = [string]$p.VmName
        $o = Get-UagProp $st 'oldVm'
        $nv = Get-UagNewVmRecord -State $st -Plan $p
        $nvId = if ($null -ne $nv) { [string]$nv.Id } else { '' }
        if (Test-UagSharedVmName -OldVm $o -OldVmName $old -NewVmName $new -NewVmId $nvId) {
            $sc = Get-UagProp $p 'NameScope'
            $nWhere = if ($null -ne $sc -and [bool](Get-UagProp $sc 'Known')) { "in $(Get-UagNameScopeText -Scope $sc)" } else { '' }
            $oWhere = [string](Get-UagProp $o 'folder')
            $old = & $tag $old @([string](Get-UagProp $o 'id'), $(if ($oWhere) { "in $oWhere" } else { '' }))
            $new = & $tag $new @($nvId, $nWhere)
        }
        $rows.Add([pscustomobject]@{ Old = $old; New = $new })
    }
    if ($rows.Count -eq 0) { return @() }
    $h1 = 'OLD VM (remove from automatic startup)'; $h2 = 'NEW VM (add to automatic startup)'
    $w1 = [math]::Max($h1.Length, (@($rows | ForEach-Object { $_.Old.Length }) | Measure-Object -Maximum).Maximum)
    $w2 = [math]::Max($h2.Length, (@($rows | ForEach-Object { $_.New.Length }) | Measure-Object -Maximum).Maximum)
    $sep = '+' + ('-' * ($w1 + 2)) + '+' + ('-' * ($w2 + 2)) + '+'
    $fmt = { param($a, $b) '| ' + $a.PadRight($w1) + ' | ' + $b.PadRight($w2) + ' |' }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('ACTION FOR THE vCENTER ADMINISTRATORS: automatic startup of VMs. Remove the replaced UAG VMs from the hosts'' automatic startup list and add the new UAG VMs to it (vSphere Client: host > Configure > VM Startup/Shutdown; PowerCLI: Get-VMStartPolicy, Set-VMStartPolicy). The script cannot read or change this setting.')
    $lines.Add($sep); $lines.Add((& $fmt $h1 $h2)); $lines.Add($sep)
    foreach ($r in $rows) { $lines.Add((& $fmt $r.Old $r.New)) }
    $lines.Add($sep)
    return @($lines)
}

function Write-UagStartupNotice {
    # Prints the notice in yellow and keeps it as vcenter-startup-notice.txt
    # in the run folder. Returns the file path, or '' when nothing is done.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir)
    $lines = @(Get-UagStartupNotice -Plans $Plans -RunDir $RunDir)
    if ($lines.Count -eq 0) { return '' }
    Write-UiBlank
    Write-UiWarn "  $($lines[0])"
    foreach ($l in ($lines | Select-Object -Skip 1)) { Write-UiLine -Color $script:ui.Warn -Text ('  ' + $l) }
    $p = Join-Path $RunDir 'vcenter-startup-notice.txt'
    Write-Utf8File -Path $p -Text (($lines + @('', "Run folder: $RunDir")) -join [Environment]::NewLine)
    Write-UiWarn "  (kept as $(Format-UiRunPath -Text $p -RunDir $RunDir) in the run folder)"
    Write-UiBlank
    return $p
}

function Get-UagCycleAdminSamlConflict {
    # '' or the reason the import of -ImportAfterDeploy would be refused by
    # the admin SAML guard, read before anything is changed (0.10.1): the export of the old appliance and the INI of its
    # replacement disagree on adminSAMLSettings.enable. The import turns
    # admin SAML on (the export has it on, the INI leaves it off) or off (the
    # export has it off, the INI turns it on), and the guard refuses both
    # without -AllowAdminSamlChange; found only at the import, the refusal
    # came after the old appliance was replaced. An export which cannot be
    # read, or carries no such flag, answers '': the import decides, as
    # before. Another IdP or another signing key is not seen here (the
    # replacement's own metadata is needed for it): the import decides.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Plan)
    $iniOn = ($null -ne $Plan.Ini -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true'))
    $exportOn = $null
    try {
        $src = Get-UagRunExportFiles -RunDir $RunDir -Name $Name -ExportOnly
        if ($src -and $src.Json) { $exportOn = Get-UagSettingsFlag -Settings ((Read-Utf8File -Path $src.Json) | ConvertFrom-Json -Depth 100) -Path 'adminSAMLSettings.enable' }
    } catch { $exportOn = $null }
    if ($null -eq $exportOn -or $exportOn -isnot [bool]) { return '' }
    if ($exportOn -eq $iniOn) { return '' }
    $what = if ($exportOn) { "the export of $Name has admin SAML on and the INI of its replacement '$($Plan.VmName)' leaves it off: the import (-ImportAfterDeploy) would turn admin SAML on on the replacement" }
            else { "the export of $Name has admin SAML off and the INI of its replacement '$($Plan.VmName)' turns it on: the import (-ImportAfterDeploy) would turn admin SAML off on the replacement" }
    return "$what, which the admin SAML guard refuses without -AllowAdminSamlChange. Refused here, before anything is changed: nothing is renamed, shut down or deployed for this row. Give -AllowAdminSamlChange on a -Resume of this run (read IMPORT in -Help first), or make the INI agree with the appliance being replaced and start a new run"
}

function Get-UagCycleImportSamlOnText {
    # 0.11.6: '' or the warning of a
    # cycle row whose import turns admin SAML on on its replacement: the
    # export of the old appliance has admin SAML on, the INI of the
    # replacement leaves it off, and -AllowAdminSamlChange lets the import of
    # -ImportAfterDeploy through (Get-UagCycleAdminSamlConflict refuses it
    # without the switch). The local admin of the replacement is off after
    # the import, so its second verification and every step after it sign in
    # to it through a browser (Open-UagNewApplianceAuth), which with no
    # console cannot open: the row stops at its second verification, a plain
    # failure (no restore runs there). The plan of a cycle cannot see this
    # (the export is made by the run), so the caller says it once, right
    # after the export, with no console. Read from the export of this run
    # alone (Get-UagRunExportFiles -ExportOnly); an export which cannot be
    # read, or carries no such flag, answers ''. Reads files only.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Plan, [bool]$InPlace)
    if ($null -ne (Get-UagProp $Plan 'Ini') -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true')) { return '' }
    $on = $null
    try {
        $src = Get-UagRunExportFiles -RunDir $RunDir -Name $Name -ExportOnly
        if ($src -and $src.Json) { $on = Get-UagSettingsFlag -Settings ((Read-Utf8File -Path $src.Json) | ConvertFrom-Json -Depth 100) -Path 'adminSAMLSettings.enable' }
    } catch { $on = $null }
    if ($on -isnot [bool] -or -not $on) { return '' }
    $tail = if (-not $InPlace) { ', the old appliance still serving' }
            elseif ([bool](Get-UagProp $Plan 'Quiesce')) { ', its old VM shut down by then and its addresses out of service' }
            else { ', its old VM shut down by then and its addresses served by the replacement (it boots in service)' }
    $run = Get-UagCycleSignInStopRunText -Stops @([pscustomobject]@{ ActionNeeded = $false }) -One
    return "the export of $Name has admin SAML on and the INI of its replacement '$($Plan.VmName)' leaves it off: the import (-ImportAfterDeploy -AllowAdminSamlChange) turns admin SAML on on the replacement, so the run signs in to it through a browser at its second verification; with no console the sign-in cannot open, so the row stops there$tail, until a -Resume of the run at a console signs in. The run is not refused: $run"
}

# 0.10.7: the paths of the
# aggregate the import of a cycle keeps for the new appliance (the import
# step of Invoke-UagCycleRow below, and step 5b of Invoke-UagImportRow): the
# network block, uagName, quiesceMode, the host header list, and a Kerberos
# realm the new appliance already holds. Every other path of the body is the
# export's, so a setting of the INI there is set back to the old value.
$script:UagCycleImportKeptPaths = @('generalSettings.', 'systemSettings.uagName', 'systemSettings.quiesceMode', 'systemSettings.allowedHostHeaderValues', 'kerberosRealmSettingsList.')

function Get-UagCycleImportOverwrite {
    # What the import of -ImportAfterDeploy changes on a replacement
    # deployed from its INI (0.10.7). There are two masters in such a
    # cycle: the INI configures the new appliance, then the import of the old
    # export sets nearly every setting outside the network block back, and
    # check 7 is not run again. Pure: the key-by-key intent of the INI
    # (Get-UagIniIntent, the map of check 7) is compared with the settings
    # of the old appliance (its export). A key reading differently there is a
    # setting the INI sets and the import then sets to the old value.
    # Left out of the comparison: the paths the import keeps for the new
    # appliance ($script:UagCycleImportKeptPaths); the ssh keys when the
    # export holds none of them (it merges /v1/config/system; without the
    # merge the keys would all read absent); [SAMLServiceProviderMetadata],
    # whose list is empty in every 26.09 aggregate (as seen live).
    # Returns Compared, Kept (entries left out as kept or not comparable),
    # Differ (Section, Key, Ini, Old, Absent) and Lines (the console form;
    # values pass the mask and are shortened). Informational: nothing is
    # refused on it.
    param([Parameter(Mandatory)]$Ini, [Parameter(Mandatory)]$OldSettings, [int]$Show = 12)
    $intent = Get-UagIniIntent -Ini $Ini
    $ssh = Get-UagSshKeys -Settings $OldSettings
    $sys = if ($ssh.Count -gt 0) { Get-UagProp $OldSettings 'systemSettings' } else { $null }
    $kept = 0
    $use = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @($intent.Entries)) {
        $path = [string]$e.Path
        $skip = ([string]$e.Section -eq 'SAMLServiceProviderMetadata') -or ($path.StartsWith('system.') -and $null -eq $sys)
        if (-not $skip) { foreach ($k in $script:UagCycleImportKeptPaths) { if ($path -eq $k -or $path.StartsWith($k)) { $skip = $true; break } } }
        if ($skip) { $kept++; continue }
        $use.Add($e)
    }
    $cmp = Compare-UagIniIntent -Intent ([pscustomobject]@{ Entries = @($use) }) -Settings $OldSettings -System $sys
    $differ = @($cmp.Results | Where-Object { $_.Result -ne 'ok' } | ForEach-Object {
        [pscustomobject]@{ Section = [string]$_.Section; Key = [string]$_.Key; Ini = [string]$_.Expected; Old = [string]$_.Actual; Absent = ($_.Result -eq 'absent') } })
    $short = { param([string]$v) if ($v.Length -gt 60) { return $v.Substring(0, 57) + '...' } return $v }
    $lines = [System.Collections.Generic.List[string]]::new()
    $n = @($cmp.Results).Count
    if ($differ.Count -eq 0) {
        $lines.Add("the import after the deployment: the INI of the replacement and the export agree on the $n setting(s) compared, so the import changes none of them")
    } else {
        $lines.Add("the import after the deployment sets $($differ.Count) of the $n setting(s) compared to the value of the old appliance, in place of the value of the INI:")
        foreach ($d in @($differ | Select-Object -First $Show)) {
            $lines.Add("  [$($d.Section)] $($d.Key): INI '$(& $short $d.Ini)', old appliance $(if ($d.Absent) { 'has no such value (the appliance decides, usually its default)' } else { "'$(& $short $d.Old)'" })")
        }
        if ($differ.Count -gt $Show) { $lines.Add("  ... and $($differ.Count - $Show) more") }
    }
    return [pscustomobject]@{ Compared = $n; Kept = $kept; Differ = @($differ); Lines = @($lines) }
}

function Write-UagCycleImportOverwrite {
    # The report of Get-UagCycleImportOverwrite for one row of a cycle with
    # -ImportAfterDeploy, right after its export and before anything is
    # changed (0.10.7): the lines on the console, one line in run.log, and
    # import/<Name>/overwrite-preview.json with every differing key. Reads
    # the export of the row from the run folder. A report which cannot be
    # made (no export, an INI not parsed) is one note and nothing else: the
    # row goes on. Returns the path of the file, or ''.
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Plan)
    try {
        if ($null -eq (Get-UagProp $Plan 'Ini')) { return '' }
        $src = Get-UagRunExportFiles -RunDir $RunDir -Name $Name -ExportOnly
        if (-not $src -or -not $src.Json) { return '' }
        $old = (Read-Utf8File -Path $src.Json) | ConvertFrom-Json -Depth 100
        $r = Get-UagCycleImportOverwrite -Ini $Plan.Ini -OldSettings $old
        $first = $true
        foreach ($l in @($r.Lines)) {
            if ($first -and @($r.Differ).Count -gt 0) { Write-UiWarn "    [note] $l" } else { Write-UiText "    $l" }
            $first = $false
        }
        $dir = Join-Path (Join-Path $RunDir 'import') (ConvertTo-UagFileToken -Value $Name)
        $null = [IO.Directory]::CreateDirectory($dir)
        $file = Join-Path $dir 'overwrite-preview.json'
        Write-Utf8File -Path $file -Text ([pscustomobject]@{ at = (Get-Date).ToString('o'); export = [string]$src.Json; ini = [string](Get-UagProp $Plan 'Path'); compared = $r.Compared; notCompared = $r.Kept
                                                             keptForTheNewAppliance = @($script:UagCycleImportKeptPaths); differ = @($r.Differ) } | ConvertTo-Json -Depth 5)
        if (@($r.Differ).Count -gt 0) { Write-UiText "    (every key: $(Format-UiRunPath -Text $file -RunDir $RunDir); to keep a value of the INI, change it on the old appliance before the cycle, or on the new one after it)" }
        Write-UagRunLog -RunDir $RunDir -Text "cycle $Name import-overwrite-preview differ=$(@($r.Differ).Count) compared=$($r.Compared) notCompared=$($r.Kept)"
        return $file
    } catch {
        Write-UiNote "    [note] what the import will overwrite could not be listed for ${Name}: $(Protect-Text ([string]$_.Exception.Message))"
        return ''
    }
}

function Get-UagCycleRowStanding {
    # Pure (0.10.3). Where a row of a resumed cycle stands and where the
    # resume continues it, from its state object alone. It reads the
    # done-tests of the loop (Test-UagStepOk, the $isDone of
    # Invoke-UagCycleRow below; Test-UagImportReviewed; the outcome of
    # Get-UagCycleRowOutcome) and sorts a row as the block loop sorts its
    # members (Invoke-UagCycleBlock, step 1): done; the child of an
    # interrupted run to judge; the export to run; the export done and no
    # replacement deployed (the shutdown stage, then the child); the chain
    # after the child at its first step not ok. So the table of the plan and
    # the loop cannot disagree.
    # -ChildEvidence: the form Get-UagChildEvidence found for the row (0:
    # none). Forms 1 and 2 are read from the state here too (the deploy step
    # running; failed with child.timedOut); form 3, a transcript newer than
    # the deploy step, only the caller can see.
    # Returns: SoFar and ContinuesAt (the two texts of the table); Next (the
    # stage the resume enters: none, judge, export, shutdown, deploy, verify,
    # import, verify2, cutover); Outcome; Done; Judge (a child to judge);
    # Deployed (the deploy step ok); OldVm (in place: on, off, 'on again'
    # after a restore, 'to check'; '' side by side) and Replacement (none,
    # deploying, deployed, 'left over' by a failed deploy, 'in service') with
    # Now, the two as one text for the In place table; and what is left for
    # the counts of the confirmation: CreateLeft (the child is still to
    # run), ShutdownLeft (in place: the old VM is still to be shut down),
    # RenameLeft (-RenameOld: the old VM does not carry the suffixed name),
    # ImportLeft and FinishLeft (the cut-over, or into service). What a
    # state file cannot tell is not guessed: a row left for the operator
    # reads 'to check in vCenter' and 'action needed'.
    param($State, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover, [bool]$RenameOld, [int]$ChildEvidence = 0)
    $steps = if ($null -ne $State) { Get-UagProp $State 'steps' } else { $null }
    $step = { param([string]$n) if ($null -ne $steps) { return (Get-UagProp $steps $n) } return $null }
    $res = { param([string]$n) $s = & $step $n; if ($null -ne $s) { return [string](Get-UagProp $s 'result') } return '' }
    $at = { param([string]$n) $s = & $step $n; if ($null -eq $s) { return [datetime]::MinValue } return (ConvertTo-UagStateTime -Value (Get-UagProp $s 'at') -Default ([datetime]::MinValue)) }
    $ok = { param([string]$n) return (Test-UagStepOk -State $State -Step $n) }
    $outcome = Get-UagCycleRowOutcome -State $State
    $done = ($outcome -eq 'done')
    $exportOk = & $ok 'export'; $deployOk = & $ok 'deploy'
    $deployRes = & $res 'deploy'
    $child = if ($null -ne $State) { Get-UagProp $State 'child' } else { $null }
    $timedOut = [bool]($null -ne $child -and (Get-UagProp $child 'timedOut') -eq $true)
    $evidence = [int]$ChildEvidence
    if ($evidence -le 0) { if ($deployRes -eq 'running') { $evidence = 1 } elseif ($deployRes -eq 'failed' -and $timedOut) { $evidence = 2 } }
    $judge = ($evidence -gt 0 -and -not $done)
    # The old VM, as the steps of the row record it (in place). A restore counts while no later
    # shutdown step superseded it: ok powered the VM on again; partial left it for the operator
    # (it serves under a suffixed name, or a guest shutdown may still complete); failed or
    # skipped left it off with nothing deployed, or, past the child, both VMs for the operator.
    $oldVm = ''
    if ($InPlace) {
        $restoreRes = & $res 'restore'
        $restoreCounts = [bool]($restoreRes -and (& $at 'restore').ToUniversalTime() -ge (& $at 'shutdown').ToUniversalTime())
        if ($done) { $oldVm = 'off' }
        elseif ($restoreCounts -and $restoreRes -eq 'ok') { $oldVm = 'on again' }
        elseif ($restoreCounts -and $restoreRes -eq 'partial') { $oldVm = 'to check' }
        elseif ($restoreCounts -and $restoreRes -in @('failed', 'skipped')) { $oldVm = $(if ($deployOk) { 'to check' } else { 'off' }) }
        elseif (& $ok 'shutdown') { $oldVm = 'off' }
        else { $oldVm = 'on' }
    }
    $oldText = switch ($oldVm) { 'on' { 'old VM on' } 'off' { 'old VM off' } 'on again' { 'old VM powered on again' } 'to check' { 'old VM to check in vCenter' } default { '' } }
    $leftover = if ($null -ne $State) { Get-UagProp $State 'leftoverVm' } else { $null }
    $replacement = if ($done) { 'in service' } elseif ($judge) { 'deploying' } elseif ($deployOk) { 'deployed' }
                   elseif ($deployRes -eq 'failed' -and $null -ne $leftover -and [string](Get-UagProp $leftover 'id')) { 'left over' } else { 'none' }
    $replText = switch ($replacement) { 'in service' { 'replacement in service' } 'deploying' { 'replacement deploying' } 'deployed' { 'replacement deployed' } 'left over' { 'a VM left by the failed deploy' } default { 'no replacement' } }
    $soFar = ''; $next = ''; $continues = ''
    if ($done) {
        $soFar = if ($InPlace) { 'in service' } elseif ($ManualCutover) { 'verified, the cut-over handed over' } else { 'cut over' }
        $next = 'none'; $continues = 'nothing left'
    } elseif ($judge) {
        $soFar = if ($InPlace) { "$oldText, replacement deploying" } else { 'exported, replacement deploying' }
        if ($timedOut) { $soFar += ' (its child timed out)' }
        $next = 'judge'; $continues = 'the judgment of its child, then the verification'
    } elseif (-not $exportOk) {
        $soFar = if ((& $res 'export') -eq 'failed') { 'export failed' } else { 'not started' }
        $next = 'export'; $continues = 'export'
    } elseif (-not $deployOk) {
        # The newest of the steps before the chain says where the row stopped.
        $last = ''; $lastAt = [datetime]::MinValue
        foreach ($n in 'rename', 'shutdown', 'guard', 'deploy') { if ($null -ne (& $step $n)) { $x = (& $at $n).ToUniversalTime(); if ($x -ge $lastAt) { $last = $n; $lastAt = $x } } }
        $where = if ($last) { "$last/$(& $res $last)" } else { '' }
        $soFar = switch ($where) {
            'deploy/failed'    { 'deploy failed' }
            'guard/failed'     { 'launch stopped by the guard' }
            'shutdown/failed'  { 'shutdown failed' }
            'shutdown/skipped' { 'exported, shutdown put off' }
            'shutdown/ok'      { 'nothing deployed' }
            'rename/failed'    { 'exported, rename failed' }
            'rename/ok'        { 'exported, old VM renamed' }
            'rename/skipped'   { 'exported, old VM renamed' }
            default            { 'exported' }
        }
        if ($InPlace -and $where -eq 'shutdown/ok') { $soFar = "$oldText, $soFar" }
        elseif ($InPlace -and $where -in @('deploy/failed', 'guard/failed', 'shutdown/failed')) { $soFar = "$soFar, $oldText" }
        if ($outcome -eq 'actionNeeded' -and $oldVm -ne 'to check') { $soFar += ' (action needed)' }
        if (-not $InPlace) { $next = 'deploy'; $continues = 'deploy' }
        elseif ($oldVm -eq 'off') { $next = 'shutdown'; $continues = 'deploy (the old VM is off)' }
        else { $next = 'shutdown'; $continues = $(if ($RenameOld) { 'rename and shutdown' } else { 'shutdown' }) }
    } else {
        $importRes = & $res 'import'
        $reviewed = [bool](Test-UagImportReviewed -State $State)
        if (-not (& $ok 'verify')) {
            $soFar = if ((& $res 'verify') -eq 'failed') { 'deployed, verification failed' } else { 'deployed, not verified' }
            $next = 'verify'; $continues = 'verification'
        } elseif ($ImportAfterDeploy -and -not ((& $ok 'import') -or $reviewed)) {
            $soFar = switch ($importRes) { 'failed' { 'verified, import failed' } 'notSettled' { 'imported, not settled' } 'running' { 'verified, import interrupted' } default { 'verified, import pending' } }
            # An accepted PUT newer than the deploy step is never sent again (the row function's rule).
            $putRec = Get-UagProp $State 'importPut'
            $putAt = if ($null -ne $putRec) { ConvertTo-UagStateTime -Value (Get-UagProp $putRec 'at') -Default ([datetime]::MinValue) } else { [datetime]::MinValue }
            $depAt = & $at 'deploy'
            $putKept = ($putAt -ne [datetime]::MinValue -and $depAt -ne [datetime]::MinValue -and $putAt.ToUniversalTime() -gt $depAt.ToUniversalTime())
            $next = 'import'; $continues = $(if ($putKept) { 'import (the settle poll and the read-back; no second PUT)' } else { 'import' })
        } elseif (-not (& $ok 'verify2')) {
            $head = if (-not $ImportAfterDeploy) { 'verified' } elseif ($reviewed) { 'imported with differences (reviewed)' } else { 'imported' }
            $soFar = "$head, second verification $(if ((& $res 'verify2') -eq 'failed') { 'failed' } else { 'pending' })"
            $next = 'verify2'; $continues = 'second verification'
        } else {
            $cutFailed = ((& $res 'cutover') -eq 'failed')
            if ($InPlace) { $soFar = "verified twice, $(if ($cutFailed) { 'into service failed' } else { 'not in service' })"; $continues = 'into service' }
            else { $soFar = "verified twice, cut-over $(if ($cutFailed) { 'failed' } else { 'pending' })"; $continues = $(if ($ManualCutover) { 'cut-over (left to the operator)' } else { 'cut-over' }) }
            $next = 'cutover'
        }
        if ($outcome -eq 'actionNeeded') {
            $soFar += ' (action needed)'
            if ($InPlace) { $continues = "the check of both VMs in vCenter, then $continues" }
        }
    }
    $createLeft = (-not $done -and -not $judge -and -not $deployOk)
    $oldRec = Get-UagOldVmTable -State $State
    $renamed = [bool]($null -ne $oldRec -and [string]$oldRec['renamedTo'])
    return [pscustomobject]@{
        SoFar = $soFar; ContinuesAt = $continues; Next = $next; Outcome = $outcome; Done = $done; Judge = $judge; Deployed = [bool]$deployOk
        OldVm = $oldVm; Replacement = $replacement; Now = $(if ($InPlace) { "$oldText, $replText" } else { '' })
        CreateLeft = [bool]$createLeft
        ShutdownLeft = [bool]($InPlace -and $createLeft -and $oldVm -ne 'off')
        RenameLeft = [bool]($InPlace -and $RenameOld -and $createLeft -and -not $renamed)
        ImportLeft = [bool]($ImportAfterDeploy -and -not $done -and -not ((& $ok 'import') -or (Test-UagImportReviewed -State $State)))
        FinishLeft = [bool](-not $done)
    }
}

function Get-UagCycleStandings {
    # The standing of every plan of a resumed cycle (Get-UagCycleRowStanding),
    # read from the state files of the run folder with the child evidence of
    # each row (Get-UagChildEvidence): Name -> standing, in the order of the
    # plans. The one reader behind the plan and the confirmation of a resume.
    param([AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover, [bool]$RenameOld)
    $out = [ordered]@{}
    foreach ($p in @($Plans)) {
        $st = Get-UagState -RunDir $RunDir -Name $p.Name
        $ev = Get-UagChildEvidence -Plan $p -State $st -RunDir $RunDir
        $out[[string]$p.Name] = Get-UagCycleRowStanding -State $st -InPlace $InPlace -ImportAfterDeploy $ImportAfterDeploy -ManualCutover $ManualCutover -RenameOld $RenameOld -ChildEvidence $(if ($ev) { [int]$ev.Form } else { 0 })
    }
    return $out
}

function Get-UagCycleResumeLeft {
    # What a resumed cycle still does, for its confirmation (0.10.3): one
    # line per count above zero, each with the names it counts (the virtual
    # machines still to create, the old VMs still to rename and to shut
    # down, the imports and the into-service or cut-over steps left); a
    # count of zero has no line. -Standing: Get-UagCycleStandings. Returns
    # the lines without their bullet; none when every row is done.
    param([AllowEmptyCollection()][object[]]$Plans, $Standing, [bool]$InPlace, [bool]$ImportAfterDeploy, [bool]$ManualCutover, [bool]$RenameOld, [string]$OldVmSuffix = '-old')
    if ($null -eq $Standing) { return @() }
    $planList = @($Plans)
    $pick = { param([string]$flag, [scriptblock]$name) return @($planList | Where-Object { $s = $Standing[[string]$_.Name]; $null -ne $s -and [bool]$s.$flag } | ForEach-Object { & $name $_ }) }
    $vm = { param($p) [string]$p.VmName }; $row = { param($p) [string]$p.Name }
    $items = [System.Collections.Generic.List[object]]::new()
    $items.Add([pscustomobject]@{ Text = 'CREATES {0}'; One = 'virtual machine'; Many = 'virtual machines'; Names = (& $pick 'CreateLeft' $vm) })
    if ($InPlace) {
        if ($RenameOld) { $items.Add([pscustomobject]@{ Text = "RENAMES {0} to <its name>$OldVmSuffix"; One = 'old VM'; Many = 'old VMs'; Names = (& $pick 'RenameLeft' $row) }) }
        $items.Add([pscustomobject]@{ Text = 'SHUTS DOWN {0} being replaced'; One = 'appliance'; Many = 'appliances'; Names = (& $pick 'ShutdownLeft' $row) })
    }
    if ($ImportAfterDeploy) { $items.Add([pscustomobject]@{ Text = 'IMPORTS the saved configuration into {0}'; One = 'new appliance'; Many = 'new appliances'; Names = (& $pick 'ImportLeft' $vm) }) }
    if ($InPlace) { $items.Add([pscustomobject]@{ Text = 'puts {0} INTO SERVICE on the old addresses'; One = 'new appliance'; Many = 'new appliances'; Names = (& $pick 'FinishLeft' $vm) }) }
    elseif ($ManualCutover) { $items.Add([pscustomobject]@{ Text = 'leaves the cut-over of {0} to the operator'; One = 'row'; Many = 'rows'; Names = (& $pick 'FinishLeft' $row) }) }
    else { $items.Add([pscustomobject]@{ Text = 'MOVES TRAFFIC by quiesce for {0}'; One = 'row'; Many = 'rows'; Names = (& $pick 'FinishLeft' $row) }) }
    return @(Get-UagResumeLeftLines -Items @($items))
}

function Test-UagCycleOldApplianceAhead {
    # Pure (0.10.3). Whether a row of a cycle can still log in to the
    # appliance being replaced with the credential of its AuthMode. The logins
    # of a cycle on an old appliance, all through Open-UagRowAuth: the export
    # and the release read behind it; side by side, the quiesce of the
    # cut-over; in place, the quiesce of -DrainSeconds in the shutdown stage
    # and the un-quiesce of an appliance this run quiesced (the take-back of a
    # failed shutdown, the restore). So: no state, or no export yet: yes.
    # Done: no. Side by side: yes until the cut-over, unless -ManualCutover
    # leaves it to the operator. In place past the export: only with
    # -DrainSeconds while the shutdown stage is still to run for the row (no
    # replacement deployed, no child of an interrupted run to judge), or while
    # the state records a drain quiesce of this run (oldVm.drainQuiesced),
    # which a restore of this process takes back. -ChildEvidence as for
    # Get-UagCycleRowStanding.
    param($State, [bool]$InPlace, [int]$DrainSeconds = 0, [bool]$ManualCutover, [int]$ChildEvidence = 0)
    if ($null -eq $State) { return $true }
    if ((Get-UagCycleRowOutcome -State $State) -eq 'done') { return $false }
    if (-not (Test-UagStepOk -State $State -Step 'export')) { return $true }
    if (-not $InPlace) { return (-not $ManualCutover) }
    $steps = Get-UagProp $State 'steps'
    $deployRes = if ($null -ne $steps) { [string](Get-UagProp (Get-UagProp $steps 'deploy') 'result') } else { '' }
    $child = Get-UagProp $State 'child'
    $evidence = ($ChildEvidence -gt 0) -or ($deployRes -eq 'running') -or ($deployRes -eq 'failed' -and $null -ne $child -and (Get-UagProp $child 'timedOut') -eq $true)
    $shutdownAhead = (-not (Test-UagStepOk -State $State -Step 'deploy')) -and -not $evidence
    if ($DrainSeconds -gt 0 -and $shutdownAhead) { return $true }
    return [bool](Test-UagDrainFlag -State $State)
}

function Get-UagCycleLocalAdminRows {
    # The selected rows of a cycle whose old appliance this run can still
    # log in to with the UAG local admin credential (0.10.3): AuthMode JWT or
    # Basic, and a step on the old appliance still ahead
    # (Test-UagCycleOldApplianceAhead). The prompt 'UAG local admin of the
    # appliances being replaced' is asked for these rows only; a SAML row
    # never reads the credential (Open-UagRowAuth takes its browser
    # session), and the replacements use the admin password of the deploy.
    # -RunDir: the run folder, whose state files say what is ahead; without
    # one every row with AuthMode JWT or Basic counts.
    param([AllowEmptyCollection()][object[]]$Plans, [string]$RunDir, [bool]$InPlace, [int]$DrainSeconds = 0, [bool]$ManualCutover)
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($p in @($Plans)) {
        if ($null -eq $p -or [string](Get-UagProp $p.Row 'AuthMode') -eq 'SAML') { continue }
        $st = $null; $form = 0
        if ($RunDir) {
            $st = Get-UagState -RunDir $RunDir -Name $p.Name
            $ev = Get-UagChildEvidence -Plan $p -State $st -RunDir $RunDir
            if ($ev) { $form = [int]$ev.Form }
        }
        if (Test-UagCycleOldApplianceAhead -State $st -InPlace $InPlace -DrainSeconds $DrainSeconds -ManualCutover $ManualCutover -ChildEvidence $form) { $out.Add($p.Row) }
    }
    return @($out)
}

function Invoke-UagCycleSignIn {
    # The browser sign-ins of one block, right before its exports (0.10.3:
    # asked for before block 1, the sessions of a later block had expired when
    # its exports started). The rules of the prologue of the other modes hold
    # per block: the selection of a resumed run (Select-UagRowsForSamlLogin),
    # one login per IdpGroup with the cookies tried on the group's next
    # appliance, no cookie sent to another host under -SkipCertificateCheck,
    # a failed login failing its row only (Get-UagSamlSessionMap). The
    # sessions join the table of the context (SamlSessions, Name -> plain
    # table), the table every row function of the cycle reads, so a session
    # dropped later is still opened again where it was before
    # (Connect-UagAuth). A session the run already holds for a row is not
    # asked for again; the session a group got in an earlier block is tried
    # on its members of this block before a browser opens (SamlGroupLeads).
    # On a resume the rows without a login are named with the true reason
    # (Get-UagSamlLoginSkipLines; a done row has its own line in the block).
    # Nothing is printed for a block without SAML rows.
    param([Parameter(Mandatory)]$Block, [Parameter(Mandatory)][hashtable]$Context, [bool]$Resuming)
    $saml = @(@($Block.Members) | ForEach-Object { $_.Row } | Where-Object { [string](Get-UagProp $_ 'AuthMode') -eq 'SAML' })
    if ($saml.Count -eq 0) { return }
    $runDir = [string]$Context['RunDir']
    $inPlace = [bool]$Context['InPlace']
    $drain = if ($inPlace) { [int]$Context['DrainSeconds'] } else { 0 }
    foreach ($l in @(Get-UagSamlLoginSkipLines -Rows $saml -Mode 'Cycle' -RunDir $runDir -Resuming $Resuming -InPlace $inPlace -DrainSeconds $drain -NoDone)) { Write-UiText "  $l" }
    if (-not $Context.ContainsKey('SamlSessions') -or $null -eq $Context['SamlSessions']) { $Context['SamlSessions'] = @{} }
    if (-not $Context.ContainsKey('SamlGroupLeads') -or $null -eq $Context['SamlGroupLeads']) { $Context['SamlGroupLeads'] = @{} }
    $held = $Context['SamlSessions']
    $need = @(Select-UagRowsForSamlLogin -Rows $saml -Mode 'Cycle' -RunDir $runDir -Resuming $Resuming -InPlace $inPlace -DrainSeconds $drain |
              Where-Object { -not ($held.ContainsKey([string]$_.Name) -and (Get-UagSamlSessionField $held[[string]$_.Name] 'Kind') -notin @('', 'failed')) })
    if ($need.Count -eq 0) { return }
    Write-UiStepHead -Lead '' -Step "Sign-ins of block $($Block.Index)" -Remark "($($need.Count) SAML row$(if ($need.Count -ne 1) { 's' }), right before the exports of the block)"
    $timeout = [int]$Context['TimeoutSec']; if ($timeout -le 0) { $timeout = 30 }
    $map = Get-UagSamlSessionMap -Rows $need -Browser ([string]$Context['Browser']) -TimeoutSec $timeout -SkipCertificateCheck:([bool]$Context['SkipCertificateCheck']) `
               -Indent '    ' -GroupLeads $Context['SamlGroupLeads'] -Held $held
    $table = ConvertTo-UagSamlSessionTable -Map $map
    foreach ($k in @($table.Keys)) { $held[$k] = $table[$k] }
    Write-UagRunLog -RunDir $runDir -Text "cycle block $($Block.Index) sign-ins rows=$(@($need | ForEach-Object { $_.Name }) -join ',') sessions=$(@($table.Keys | Where-Object { [string]$table[$_]['Kind'] -ne 'failed' }).Count)"
}

function Get-UagCycleExportGap {
    # What the export of the appliance being replaced lacks and this run
    # cannot do without, as the reason its row stops at the export, before
    # anything is renamed, shut down or deployed (0.11.22); '' when nothing
    # does. With -ImportAfterDeploy: an authentication method or the system
    # settings behind the ssh keys (unless -NoSideObjects). The import sends
    # what the export holds, so a part missing there is missing on the
    # replacement as well, and its read-back compares only what was sent.
    # The uploaded service-provider metadata is not such a part: the import
    # sends the list of the aggregate, never the one the export reads apart.
    # In place, with -AllowOverwrite and a replacement under the name of the
    # old VM: any part. OVF Tool deletes the old VM then, and the export is
    # all which is left of it. Else a failed side read stays the warning of
    # the export.
    param([AllowEmptyCollection()][AllowNull()][string[]]$FailedReads = @(), [Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    $failed = @($FailedReads | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('.') })
    if ($failed.Count -eq 0) { return '' }
    $end = 'Nothing was changed. Resume when the appliance answers: the row is exported again'
    if ([bool]$Context['InPlace'] -and [bool]$Context['AllowOverwrite'] -and [string](Get-UagProp $Plan 'VmName') -ieq (Get-UagOldVmName -Row $Plan.Row)) {
        return "the export is incomplete ($($failed -join '; ')), and with -AllowOverwrite OVF Tool deletes the old VM, so the parts missing would be lost. $end. Or start a new run with -RenameOld in place of -AllowOverwrite, which keeps the old VM"
    }
    if (-not [bool]$Context['ImportAfterDeploy'] -or [bool]$Context['NoSideObjects']) { return '' }
    $parts = @(Get-UagUnreadImportParts -FailedReads $failed -Methods @('certificate-auth', 'securid-auth', 'radius-auth') -Ssh)
    if ($parts.Count -eq 0) { return '' }
    return "the export lacks a part the import into the replacement needs: $($parts -join '; '). $end. With -NoSideObjects the import leaves these parts out, and they are set in the Admin UI of the replacement"
}

function Get-UagAddressClash {
    # The addresses of a replacement which the running appliance already has,
    # each as '<key> <address>' (ip0 192.0.2.11, v6ip0 2001:db8::11): every
    # one against every one, since an address moved to another interface (one
    # NIC replaced by two) clashes as well. 0.11.22: IPv6 too, by its value
    # and not by its spelling (ConvertTo-UagAddressKey).
    # -Identity: the record of the export (Get-UagIdentity).
    param([Parameter(Mandatory)]$Plan, $Identity)
    $running = @('Ip0', 'Ip1', 'Ip2', 'V6Ip0', 'V6Ip1', 'V6Ip2' | ForEach-Object { ConvertTo-UagAddressKey ([string](Get-UagProp $Identity $_)) } | Where-Object { $_ })
    foreach ($k in 'ip0', 'ip1', 'ip2') { $v = [string](Get-UagProp $Plan $k); if ($v -and $running -contains (ConvertTo-UagAddressKey $v)) { "$k $v" } }
    $ini = Get-UagProp $Plan 'Ini'
    if ($null -eq $ini) { return }
    foreach ($k in 'v6ip0', 'v6ip1', 'v6ip2') { $v = [string](Get-UagSectionValue -Ini $ini -Section 'General' -Key $k); if ($v -and $running -contains (ConvertTo-UagAddressKey $v)) { "$k $v" } }
}

function Invoke-UagCycleRow {
    # One row of the cycle, in this process. The row is the appliance being
    # replaced (Fqdn, AuthMode); the plan is its replacement's INI. Steps,
    # each in the state file: export (the old appliance; its release before),
    # deploy and verify (Invoke-UagDeployRow on the new appliance, quiesced
    # by design when the INI says so), import (-ImportAfterDeploy: the export
    # into the new appliance, cross-appliance by design, uagName and
    # quiesceMode set for the new one, the admin SAML guard honored), verify2
    # (the live configuration, the release of the OVA, quiesce as intended),
    # cutover (Invoke-UagCutover) unless -ManualCutover, then done. A row
    # whose replacement reuses an address of the old appliance is refused,
    # except with -InPlace: then the old appliance is shut
    # down through vCenter after its export (step shutdown), the replacement
    # takes its addresses, a deploy failing before the replacement is
    # powered on powers the old VM on again (step restore), and the finish
    # puts the new appliance into service instead of the cut-over. -Resume
    # continues at the first step not ok. Returns one result row per step.
    #
    # -Stage (0.9.0): the block loop runs
    # the row in three calls, Export (step 1 only), Shutdown (step 1b, or the
    # address rule side by side) and Finish (the verification onward, the
    # child never run here: the block ran it), each returning after its
    # range; All is the whole row in one call. The state file is read on
    # every call, so a step done moments ago in this process is
    # never repeated and the old identity and the admin SAML flag load from
    # it. The steps before a stage's entry point pass silently; a step inside
    # the range already ok prints '[resume] ...' with a skipped result row on
    # a resumed run, else '[done earlier in this run] ...' with no row (the
    # step's own row is already in this run's results). The '[pos/total]
    # Name' lead of the block's console lines comes from the plan's Pos and
    # the context's Total; without them (a plain -Stage All call) the lines
    # read as in 0.8.x.
    #
    # 0.10.0: in place, the stage
    # Shutdown is, in this order, the rename of the old VM (RenameOld of the
    # context; Invoke-UagInPlaceRename), its shutdown (the hard power-off
    # asked for, or allowed by ForcePowerOff) and the guard of the launch
    # (Invoke-UagInPlaceLaunchGuard: a VM under the INI's name stops the row
    # with nothing launched and the old VM put back). Each of the three ends
    # the row when it fails, before the child. The stage is the last thing
    # before the launch on the console path and on the windows path alike.
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, [bool]$Resuming,
          [ValidateSet('All', 'Export', 'Shutdown', 'Finish')][string]$Stage = 'All')
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $row = $Plan.Row; $name = $Plan.Name
    $inPlace = ($Context.ContainsKey('InPlace') -and [bool]$Context.InPlace)
    $st = Get-UagState -RunDir $runDir -Name $name
    # The done-test of a step: Test-UagStepOk, the function the plan of a resumed run reads too
    # (Get-UagCycleRowStanding), so the table of the plan and this row cannot disagree (0.10.3).
    $isDone = { param([string]$step) return (Test-UagStepOk -State $st -Step $step) }
    $lead = Get-UagCycleLead -Plan $Plan -Context $Context
    $runExport = ($Stage -in @('All', 'Export')); $runShutdown = ($Stage -in @('All', 'Shutdown'))
    # A step in range already ok: the resume line and row, or the in-process note.
    $skipStep = {
        param([string]$step, [string]$text, [string[]]$files, [string]$detail)
        if ($Resuming) {
            Write-UiText "    [resume] $text"
            $rows.Add((Get-UagResultRow -Plan $Plan -Step $step -Result 'skipped' -Files $files -Detail $detail))
        } else { Write-UiText "    [done earlier in this run] $text" }
    }
    $oldIdentity = $null; $adminSamlOn = $false; $putUnanswered = $false
    if ($st) {
        # The old appliance's identity has its own record: the deploy and the
        # import write the new appliance's into identity.
        if ($st.PSObject.Properties['oldIdentity'] -and $st.oldIdentity) { $oldIdentity = $st.oldIdentity }
        if ($st.PSObject.Properties['adminSaml'] -and $st.adminSaml) { $adminSamlOn = [bool](Get-UagProp $st.adminSaml 'imported') }
        # 0.11.6: the record
        # importPut is read here too. It is written the moment the PUT answers, the record
        # adminSaml only after the import returned, minutes later with a settle wait: a parent
        # stopped in between left a replacement whose local admin was off and a row which signed
        # in with it on every resume. An accepted PUT of this replacement (a record newer than
        # its deploy step, the rule of the import step below) which changed the admin login and
        # did not turn admin SAML off (adminSamlChange, adminSamlOff: the admin SAML guard of
        # Invoke-UagImportRow) left admin SAML on: the browser sign-in.
        $sinceDeploy = {
            param($at)
            $t = ConvertTo-UagStateTime -Value $at -Default ([datetime]::MinValue)
            $d = if ($st.steps.PSObject.Properties['deploy']) { ConvertTo-UagStateTime -Value (Get-UagProp $st.steps.deploy 'at') -Default ([datetime]::MinValue) } else { [datetime]::MinValue }
            return ($t -ne [datetime]::MinValue -and $d -ne [datetime]::MinValue -and $t.ToUniversalTime() -gt $d.ToUniversalTime())
        }
        $put0 = Get-UagProp $st 'importPut'
        if (-not $adminSamlOn -and $null -ne $put0 -and [string](Get-UagProp $put0 'adminSamlChange') -and -not [bool](Get-UagProp $put0 'adminSamlOff') -and (& $sinceDeploy (Get-UagProp $put0 'at'))) { $adminSamlOn = $true }
        # The PUT of an import of this replacement got no answer the script could read
        # (adminSaml.putUnanswered, the instant; written by the import step below for a file turning
        # admin SAML on). Nobody knows whether the appliance took the body: the import step tries
        # the local admin first and the browser after a refusal.
        if (-not $adminSamlOn -and $st.PSObject.Properties['adminSaml'] -and $st.adminSaml) { $putUnanswered = [bool](& $sinceDeploy (Get-UagProp $st.adminSaml 'putUnanswered')) }
    }
    $release = Get-UagOvaRelease -Source ([string]$Plan.Source)
    # 0.11.1: YY.MM.P, so the record, the console line and the second verification name the patch level.
    $releaseText = if ($release) { $release.Full } else { '' }
    # The INI itself may turn admin SAML on: the local admin is off from the first boot, so
    # every step on the new appliance uses the browser login on it (0.7.2).
    if ($null -ne $Plan.Ini -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true')) { $adminSamlOn = $true }

    # 1. Export of the appliance being replaced.
    # 0.11.22: an export a run folder of an earlier version calls done may lack a part this run needs;
    # while nothing of the row was changed yet, it is taken back and the next resume exports again.
    $oldGap = if ($runExport -and (& $isDone 'export') -and @('rename', 'shutdown', 'deploy' | Where-Object { $st.steps.PSObject.Properties[$_] }).Count -eq 0) {
                  Get-UagCycleExportGap -FailedReads @(Get-UagExportFailedReads -State $st) -Plan $Plan -Context $Context } else { '' }
    if (-not $runExport) {
        # The block ran this stage moments ago: silent.
    } elseif ($oldGap) {
        $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'export' -Result 'failed' -Detail $oldGap -Files @($st.steps.export.files) -ErrorText $oldGap
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'export' -Result 'failed' -Files @($st.steps.export.files) -Detail $oldGap))
        Write-UiWarn "    [FAILED] export of $name`: $oldGap"
        return @($rows)
    } elseif (& $isDone 'export') {
        # A resumed member with work left announces itself here (the per-step [resume] lines print
        # for such a member; a done member prints one line in the block).
        if ($lead -and $Resuming) {
            Write-UiStepHead -Lead $lead -Step 'export' -Remark (Get-UagCycleBlockTag -Plan $Plan).Trim()
            Write-UiText "    export of the appliance being replaced ($($row.Fqdn):$($row.Port))"
        }
        & $skipStep 'export' 'export done earlier in this run' @($st.steps.export.files) 'already exported (resume)'
    } else {
        $bo = $Context.BackupOptions
        $exportCtx = @{ RunDir = $runDir; Credential = $Context.Credential; SamlSessions = $Context.SamlSessions; Browser = [string]$Context.Browser; InProcess = $true
                        Stamp = $Context.Stamp; TimeoutSec = $Context.TimeoutSec; SkipCertificateCheck = [bool]$Context.SkipCertificateCheck
                        NoIni = $false; Redact = $false; AdminUIINI = $false; NoCertificates = [bool]$bo.NoCertificates; NoSamlMetadata = [bool]$bo.NoSamlMetadata; SamlSpHostName = [string]$bo.SamlSpHostName }
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'export' -Remark (Get-UagCycleBlockTag -Plan $Plan).Trim() }
        Write-UiText "    export of the appliance being replaced ($($row.Fqdn):$($row.Port))"
        $o = Invoke-UagExportRow -Row $row -Context $exportCtx
        # The files of the export by their path under the run folder (the run names its folder once).
        foreach ($l in $o.Lines) { Write-UiText "      $(Format-UiRunPath -Text $l -RunDir $runDir)" }
        Write-UagRowWarningEntries -Name $name -Lines @($o.Lines) -Stage 'export'
        $gap = if ($o.Status -eq 'OK') { Get-UagCycleExportGap -FailedReads @(Get-UagProp $o 'FailedReads') -Plan $Plan -Context $Context } else { '' }
        if ($gap) { $o.Status = 'FAILED'; $o.Detail = $gap }
        $eok = ($o.Status -eq 'OK')
        $releaseBefore = ''
        if ($eok) {
            $oa = $null
            try {
                $oa = Open-UagRowAuth -Row $row -Context $Context
                $script:UagLiftedAuth = $oa
                $stats = Get-UagStats -Token ''
                if ($stats) { $releaseBefore = [string](Get-UagProp $stats 'uagVersion') }
            } catch { $releaseBefore = '' } finally { Close-UagAuth -Auth $oa; $script:UagLiftedAuth = $null }
        }
        # The block record (0.9.0): the key, rank, in-block sequence and position of the row.
        $extra = @{ oldIdentity = $o.Identity; release = @{ before = $releaseBefore; ova = $releaseText }; quiesce = @{ intended = [bool]$Plan.Quiesce; cleared = $false; oldQuiesced = $false }; exportInfo = (Get-UagExportRecord -Result $o).exportInfo }
        if ($Plan.PSObject.Properties['Block'] -and $Plan.PSObject.Properties['Pos']) { $extra['block'] = @{ key = [string]$Plan.Block; index = [int]$Plan.BlockIndex; seq = [int]$Plan.Seq; pos = [int]$Plan.Pos } }
        $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($eok) { 'exported' } else { 'failed' }) -Step 'export' -Result $(if ($eok) { 'ok' } else { 'failed' }) -Detail $o.Detail -Files $o.Files -Identity $o.Identity -ErrorText $(if ($eok) { '' } else { $o.Detail }) -Extra $extra
        Write-UagRunLog -RunDir $runDir -Text "cycle $name export $($o.Status) releaseBefore=$releaseBefore $($o.Detail)"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'export' -Result $(if ($eok) { 'ok' } else { 'failed' }) -DurationSec $o.DurationSec -Files $o.Files -Detail $o.Detail))
        if (-not $eok) { Write-UiWarn "    [FAILED] export of $name`: $($o.Detail)"; return @($rows) }
        $oldIdentity = $o.Identity
        # 0.10.3: the line says whose release it reads (it read 'release before: X; the OVA: Y').
        if ($releaseBefore) { Write-UiText "    release of the appliance being replaced: $releaseBefore; the OVA of its replacement: $(if ($releaseText) { $releaseText } else { 'unknown' })" }
    }
    # 0.10.7: with -ImportAfterDeploy, what the
    # import will set back to the value of the old appliance, said in the export stage: the
    # comparison needs the export, and in a block every export runs before the first shutdown,
    # so the operator reads every row's list before anything is changed. Informational: nothing
    # is refused on it. Not for a row whose replacement is deployed, nor one left action needed.
    if ($runExport -and [bool]$Context['ImportAfterDeploy'] -and -not (& $isDone 'deploy') -and (Get-UagCycleRowOutcome -State $st) -ne 'actionNeeded') {
        $null = Write-UagCycleImportOverwrite -RunDir $runDir -Name $name -Plan $Plan
    }
    if ($Stage -eq 'Export') { return @($rows) }
    # 1a. The admin SAML guard of the import, asked before anything is changed (0.10.1): the export and the INI disagreeing on admin SAML is refused by the
    #     import without -AllowAdminSamlChange, which had come after the old appliance was
    #     replaced. Recorded like the address rule below (step deploy failed: a launch which
    #     never started). Not for a row whose child ran, nor for a row left action needed (its
    #     restore record stays the newest step).
    #     The two switches are read by index: a context without the key reads as off.
    if ($runShutdown -and [bool]$Context['ImportAfterDeploy'] -and -not [bool]$Context['AllowAdminSamlChange'] -and -not (& $isDone 'deploy') -and (Get-UagCycleRowOutcome -State $st) -ne 'actionNeeded') {
        $samlWhy = Get-UagCycleAdminSamlConflict -RunDir $runDir -Name $name -Plan $Plan
        if ($samlWhy) {
            Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $samlWhy" -Stage 'pre-deploy'
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $samlWhy -ErrorText $samlWhy
            Write-UagRunLog -RunDir $runDir -Text "cycle $name admin-saml-conflict $samlWhy"
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $samlWhy))
            return @($rows)
        }
    }
    #     The same early stop for the IdP metadata repair offer (UAG-14582, section F2): with
    #     -ImportAfterDeploy and -AllowAdminSamlChange the import would turn admin SAML on with the
    #     export's metadata; when its signing certificate is CA:TRUE, the OVA is 26.06 to 26.09.0 and
    #     the run has no consent (-RepairIdpMetadata, or a yes earlier in this run), the import
    #     would be refused after the old appliance was replaced, and no question is asked in the
    #     middle of a cycle. Recorded as above: step deploy failed, nothing renamed or shut down.
    if ($runShutdown -and [bool]$Context['ImportAfterDeploy'] -and [bool]$Context['AllowAdminSamlChange'] -and -not (& $isDone 'deploy') -and (Get-UagCycleRowOutcome -State $st) -ne 'actionNeeded') {
        $idpWhy = Get-UagCycleIdpRepairConflict -RunDir $runDir -Name $name -Plan $Plan
        if ($idpWhy) {
            Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $idpWhy" -Stage 'pre-deploy'
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $idpWhy -ErrorText $idpWhy
            Write-UagRunLog -RunDir $runDir -Text "cycle $name idp-metadata-conflict $idpWhy"
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $idpWhy))
            return @($rows)
        }
        # 0.11.6: with no console, the import turning admin SAML on
        # stops the row at its second verification; said once, here, with nothing refused.
        if (-not (Test-UiInteractive)) {
            $imSaml = Get-UagCycleImportSamlOnText -RunDir $runDir -Name $name -Plan $Plan -InPlace $inPlace
            if ($imSaml) {
                Write-UiNote "    [warn] $imSaml"
                try { Write-ErrorEntry -Message "[warn] $imSaml" -Stage 'pre-deploy' -Quiet } catch { $null = $_ }
                Write-UagRunLog -RunDir $runDir -Text "cycle $name import-admin-saml $imSaml"
            }
        }
    }
    if (-not $runShutdown) {
        # Finish: the shutdown or the address rule ran before the block's child.
    } elseif ($inPlace) {
        # 1b. The appliance being replaced is shut down (the live power state
        #     decides; skipped only once its replacement is deployed).
        if ((& $isDone 'shutdown') -and (& $isDone 'deploy')) {
            & $skipStep 'shutdown' 'shutdown done earlier in this run (the replacement is deployed)' @() 'already shut down (resume)'
        } else {
            $renameOld = ($Context.ContainsKey('RenameOld') -and [bool]$Context.RenameOld)
            if ($lead) { Write-UiStepHead -Lead $lead -Step "$(if ($renameOld) { 'rename and ' })shutdown" -Remark "'$(Get-UagOldVmDisplayName -State $st -Row $row)' through vCenter" }
            # 0.10.0, just in time as the shutdown is: export, rename, shutdown, child. A rename
            # which fails stops the row before any downtime: the old appliance keeps serving.
            if ($renameOld) {
                $rn = Invoke-UagInPlaceRename -Plan $Plan -Context $Context
                foreach ($r in $rn.Rows) { $rows.Add($r) }
                if (-not $rn.Ok) { return @($rows) }
            }
            $sd = Invoke-UagInPlaceShutdown -Plan $Plan -Context $Context -OldIdentity $oldIdentity
            foreach ($r in $sd.Rows) { $rows.Add($r) }
            if (-not $sd.Ok) { return @($rows) }
            # The guard right before the launch (console and windows path alike: both launch right
            # after this stage): a VM under the INI's name would be deleted by ovftool --overwrite.
            # 0.11.7: a stop of the check after a sibling's child, set while this
            # stage ran (the between-polls hook), leaves the launch to the top-up, which puts the old
            # VM back; no guard runs for a launch which will not take place.
            if ($Stage -eq 'Shutdown' -and $script:UagLaunchStop) { return @($rows) }
            if (-not (& $isDone 'deploy')) {
                $gd = Invoke-UagInPlaceLaunchGuard -Plan $Plan -Context $Context
                foreach ($r in $gd.Rows) { $rows.Add($r) }
                if (-not $gd.Ok) { return @($rows) }
            }
        }
    } elseif ($oldIdentity) {
        # The replacement needs its own addresses: the cut-over keeps both appliances up.
        $clash = @(Get-UagAddressClash -Plan $Plan -Identity $oldIdentity)
        if ($clash.Count -gt 0 -and (& $isDone 'deploy')) {
            # A replacement deployed already (a run folder of an earlier version, whose rule let
            # the address through) keeps the record of its deployment and goes on to its cut-over.
            $why = "the replacement deployed earlier in this run shares $($clash -join ' and ') with the running appliance: two hosts on one address answer in turn, so look at the network of the old appliance before the cut-over"
            Write-UiNote "    [warn] $why"
            try { Write-ErrorEntry -Message "[warn] $name`: $why" -Stage 'deploy' -Quiet } catch { $null = $_ }
        } elseif ($clash.Count -gt 0) {
            $why = "the replacement reuses $($clash -join ' and ') of the running appliance; the cycle keeps both appliances up for the quiesce cut-over, so the addresses must differ. Retire the old appliance by hand and run -Mode Deploy, or give the replacement new addresses."
            Write-UiWarn "    [FAILED] $why"
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $why -ErrorText $why
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $why))
            return @($rows)
        }
    }
    # 0.11.7: side by side, a row the per-folder rule let
    # through is looked up again right before its launch (the stage is the last thing before
    # it on both paths); a stop writes the step guard and leaves the old appliance serving.
    if ($runShutdown -and -not $inPlace -and [bool](Get-UagProp $Plan 'NameRelaxed') -and -not (& $isDone 'deploy') -and -not ($Stage -eq 'Shutdown' -and $script:UagLaunchStop)) {
        $gd = Invoke-UagLaunchGuard -Plan $Plan -Context $Context
        foreach ($r in $gd.Rows) { $rows.Add($r) }
        if (-not $gd.Ok) { return @($rows) }
    }
    if ($Stage -eq 'Shutdown') { return @($rows) }

    # 1c. In place, past the child (0.10.1): every later step reaches the replacement at the old
    #     appliance's address, so the replacement must run and the old VM be off. An old VM powered
    #     on again by hand, or a replacement off or gone, sets the deploy step back (the resume runs
    #     the shutdown and the child again); a lookup which cannot be made stops the row as it is.
    #
    #     0.10.1. No step of the row is overwritten unless the
    #     VMs were read: a lookup failing three times (Test-UagInPlaceFinishReady tries it again)
    #     writes the step restore skipped, read as action needed, and changes nothing else, so a
    #     verify or an import already ok stays ok and -Resume checks again. Both VMs running: the
    #     deploy step is kept, restore skipped names both VMs and the two ways on, and nothing is
    #     powered (the operator decides). The replacement off or gone: the deploy step is set back
    #     and the restore runs on the state read again (Invoke-UagInPlaceRestore: the old VM powered
    #     on when it is off, the VM under the replacement's name recorded as leftoverVm, so the
    #     pre-flight of the resume lets ovftool --overwrite replace it and no other).
    if ($inPlace -and $null -ne $st -and [string]$st.state -ne 'done' -and ((& $isDone 'deploy') -or $Stage -eq 'Finish')) {
        $fr = Test-UagInPlaceFinishReady -Plan $Plan -Context $Context -State $st
        # 0.11.7: whether the old VM is still in vCenter past the child (oldVm.afterChild), for the
        # retirement checklist and the startup notice; the record is passed back whole.
        $after = [string](Get-UagProp $fr 'OldAfter')
        if ($after) {
            $ot = Get-UagOldVmTable -State $st
            if ($null -ne $ot -and [string]$ot['afterChild'] -ne $after) { $ot['afterChild'] = $after; $null = Write-UagState -RunDir $runDir -Row $row -Extra @{ oldVm = $ot } }
        }
        if (-not $fr.Ok) {
            $oldShown = Get-UagOldVmDisplayName -State $st -Row $row
            $skipText = ''
            if (-not $fr.Lookup) {
                $skipText = "$($fr.Detail); nothing was changed. In place the replacement '$($Plan.VmName)' must be powered on and the old VM '$oldShown' off before anything is sent to $($Plan.VerifyTarget): check both in vCenter, then -Resume (the check runs again)"
            } elseif ($fr.ReplacementOn) {
                $skipText = "$($fr.Detail). Nothing is powered by the script. To go on with the replacement: power the old VM '$oldShown' off in vCenter, then -Resume (the row goes on with the replacement from its first step not done). To roll back: power '$($Plan.VmName)' off in vCenter, then -Resume (it finds the old appliance, sets the deploy step back and records the VM left under '$($Plan.VmName)'; the -Resume after it deploys again)"
            }
            if ($skipText) {
                Write-ErrorEntry -Message "    [action needed] $skipText" -Stage 'verify'
                $null = Write-UagState -RunDir $runDir -Row $row -Step 'restore' -Result 'skipped' -Detail $skipText
                Write-UagRunLog -RunDir $runDir -Text "cycle $name restore skipped $skipText"
                $rows.Add((Get-UagResultRow -Plan $Plan -Step 'restore' -Result 'skipped' -Detail $skipText))
                return @($rows)
            }
            Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $($fr.Detail)" -Stage 'verify'
            $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $fr.Detail -ErrorText $fr.Detail
            Write-UagRunLog -RunDir $runDir -Text "cycle $name deploy FAILED (set back) $($fr.Detail)"
            # 0.10.3: what was recorded for this replacement belongs to a VM which is off or gone.
            $null = Close-UagReplacementRecords -RunDir $runDir -Row $row -Why 'the deploy step was set back: the replacement was off or gone'
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $fr.Detail))
            foreach ($r in (Invoke-UagInPlaceRestore -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name))) { $rows.Add($r) }
            return @($rows)
        }
    }

    # 2 and 3. Deploy and verify the new appliance (its state file moves to deployed, then verified or failed).
    if (& $isDone 'verify') {
        & $skipStep 'verify' 'deployed and verified earlier in this run' @($st.steps.verify.files) 'already verified (resume)'
    } else {
        $dctx = @{}
        foreach ($k in $Context.Keys) { $dctx[$k] = $Context[$k] }
        $dctx['Credential'] = $Context.NewCredential
        # Stage Finish never runs the child: the block ran it (deploy ok by construction).
        $skipChild = (& $isDone 'deploy') -or ($Stage -eq 'Finish')
        if ($lead) {
            Write-UiStepHead -Lead $lead -Step 'verification'
            Write-UiText "    verification of $($Plan.VmName) at $($Plan.VerifyTarget):$($Plan.Port)"
        }
        # 0.10.3: the line is for a row whose deploy step was complete before this process started.
        # The block loop names these rows in the context (DeployedBefore, set at the members'
        # standing); a row this process deployed, or judged from the transcript of an interrupted
        # child, prints nothing of the kind. A context without the list (a call outside the block
        # loop) keeps the line for every resumed row past its child.
        $deployedBefore = $true
        if ($Context.ContainsKey('DeployedBefore') -and $null -ne $Context['DeployedBefore']) { $deployedBefore = (@($Context['DeployedBefore']) -contains [string]$name) }
        if ($skipChild -and $Resuming -and $deployedBefore) { Write-UiText '    [resume] deployed earlier in this run; the verification runs again' }
        foreach ($r in (Invoke-UagDeployRow -Plan $Plan -Context $dctx -SkipChild $skipChild)) { $rows.Add($r) }
        $now = Get-UagState -RunDir $runDir -Name $name
        if ($now.state -ne 'verified') {
            if ($inPlace) { foreach ($r in (Invoke-UagInPlaceRestore -Plan $Plan -Context $Context -State $now)) { $rows.Add($r) } }
            return @($rows)
        }
    }

    # 4. The export into the new appliance (-ImportAfterDeploy).
    if ($Context.ImportAfterDeploy) {
        $importReviewed = Test-UagImportReviewed -State $st
        if ((& $isDone 'import') -or $importReviewed) {
            if ($importReviewed) { & $skipStep 'import' 'import done earlier in this run with differences; the resume after the review is the go-ahead (import/<Name>/<Name>.diff.txt)' @($st.steps.import.files) 'already imported, differences reviewed (resume)' }
            else { & $skipStep 'import' 'import done earlier in this run' @($st.steps.import.files) 'already imported (resume)' }
        } else {
            $iStarted = Get-Date
            # 0.11.6: the export of the old appliance alone, never the pre-change backup this import
            # makes of the replacement (import/<Name>/backup/).
            $src = Get-UagRunExportFiles -RunDir $runDir -Name $name -ExportOnly
            $why = ''
            $importRow = $null
            if (-not $src) { $why = "no export of $name in this run folder" }
            else {
                try {
                    $text = Read-Utf8File -Path $src.Json
                    $chk = Test-UagSettingsStructure -Json $text
                    if (-not $chk.Ok) { throw "the export is not the settings aggregate: $($chk.Problems -join '; ')" }
                    $obj = $chk.Object
                    # The OVF network block is the new appliance's own (an import
                    # cannot change it, UAGW00384): taken from its live aggregate
                    # so the read-back compares equal; the host header list gains
                    # the new appliance's names and the address this run uses.
                    $na = $null; $newLive = $null; $viaBrowser = $false
                    try {
                        try { $na = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $adminSamlOn }
                        catch {
                            # 0.11.6: after a PUT with
                            # no answer the script could read the appliance may hold the file. The local admin was
                            # tried first, above; when the appliance refuses the login (HTTP 401 or
                            # 403, or a redirect to its SAML login page: the words of
                            # Connect-UagAuth) and the file turns admin SAML on, the browser sign-in
                            # is opened in its place, once, with one note. Any other failure, and a
                            # refusal with no such PUT on record, fails the import as before.
                            if (-not ($putUnanswered -and -not $adminSamlOn -and (Get-UagSettingsFlag -Settings $obj -Path 'adminSAMLSettings.enable') -eq $true -and [string]$_.Exception.Message -match '^(login refused for |the JWT login was redirected)')) { throw }
                            Write-UiNote "    [note] the local admin sign-in to $($Plan.VerifyTarget) was refused. The PUT of an earlier import of this row to this appliance got no answer the script could read (a time limit, a lost or refused connection), and the file of the import turns admin SAML on: the appliance may hold it, so the browser sign-in is opened in its place."
                            $na = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $true
                            $viaBrowser = $true
                        }
                        $newLive = (Get-UagAggregate -Auth $na).Object
                    } finally { Close-UagAuth -Auth $na }
                    if ($viaBrowser) {
                        # What worked is on record: the appliance took the file, its admin login is SAML.
                        $adminSamlOn = $true
                        $null = Write-UagState -RunDir $runDir -Row $row -Extra @{ adminSaml = @{ imported = $true } }
                    }
                    if ($newLive.PSObject.Properties['generalSettings']) {
                        if ($obj.PSObject.Properties['generalSettings']) { $obj.generalSettings = $newLive.generalSettings } else { $obj | Add-Member -NotePropertyName generalSettings -NotePropertyValue $newLive.generalSettings }
                    }
                    # uagName: the INI's when set, else the name the new appliance gave itself
                    # (0.8.6: the VM name is not a uagName; the appliance refuses one with an
                    # underscore, "must not contain any special characters or spaces").
                    $newName = Get-UagSectionValue -Ini $Plan.Ini -Section 'General' -Key 'uagName'
                    if (-not $newName) { $newName = [string](Get-UagProp (Get-UagProp $newLive 'systemSettings') 'uagName') }
                    if (-not $newName) { $newName = [string](Get-UagProp $obj.systemSettings 'uagName') }
                    $obj.systemSettings.uagName = $newName
                    $obj.systemSettings.quiesceMode = [bool]$Plan.Quiesce
                    $merged = Merge-UagHostHeaderList -Old (Get-UagProp $obj.systemSettings 'allowedHostHeaderValues') -New (Get-UagProp (Get-UagProp $newLive 'systemSettings') 'allowedHostHeaderValues') -Add @([string]$Plan.VerifyTarget)
                    $hostNote = ''
                    if ($null -ne $merged) {
                        if ($obj.systemSettings.PSObject.Properties['allowedHostHeaderValues']) { $obj.systemSettings.allowedHostHeaderValues = @($merged) } else { $obj.systemSettings | Add-Member -NotePropertyName allowedHostHeaderValues -NotePropertyValue @($merged) }
                        $hostNote = "; allowedHostHeaderValues extended to $($merged -join ', ')"
                    }
                    $text = $obj | ConvertTo-Json -Depth 100
                    $importRow = [pscustomobject]@{ Line = $row.Line; Name = $name; Environment = $row.Environment; Fqdn = $Plan.VerifyTarget; Port = $row.Port; AuthMode = $(if ($adminSamlOn) { 'SAML' } else { 'JWT' }); IniFile = $row.IniFile
                                                    Enabled = $row.Enabled; IdpGroup = ''; Order = $row.Order; Pair = $row.Pair; NewName = $row.NewName
                                                    Json = $src.Json; Text = $text; Object = $obj; AuthMethodFiles = @($src.AuthMethods); QuiesceMode = [bool]$Plan.Quiesce
                                                    AdminSaml = (Get-UagSettingsFlag -Settings $obj -Path 'adminSAMLSettings.enable'); FileIdentity = (Get-UagIdentity $obj) }
                } catch { $why = $_.Exception.Message }
            }
            if ($why) {
                Write-UiWarn "    [FAILED] import: $why"
                $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'import' -Result 'failed' -Detail $why -ErrorText $why
                $rows.Add((Get-UagResultRow -Plan $Plan -Step 'import' -Result 'failed' -Detail $why))
                return @($rows)
            }
            if ($lead) { Write-UiStepHead -Lead $lead -Step 'import' }
            Write-UiText "    import of the export into the new appliance ($($Plan.VerifyTarget)): uagName $($importRow.Object.systemSettings.uagName), quiesceMode $(([bool]$Plan.Quiesce).ToString().ToLower()) kept until the cut-over, the network block the new appliance's own$hostNote"
            # 0.10.4: the admin of the deployment for a new appliance with its local admin on; a run
            # which asked for none (no deployment left at its start) asks here, once.
            $importCred = if ($adminSamlOn) { $Context.NewCredential } else { Get-UagNewAdminCredential -Given $Context.NewCredential -Target ([string]$Plan.VerifyTarget) }
            $ictx = @{ RunDir = $runDir; Credential = $importCred; Stamp = $Context.Stamp; TimeoutSec = $Context.TimeoutSec; SkipCertificateCheck = [bool]$Context.SkipCertificateCheck
                       AllowCrossAppliance = $true; AllowAdminSamlChange = [bool]$Context.AllowAdminSamlChange; ClearQuiesceMode = $false; NoSideObjects = [bool]$Context.NoSideObjects
                       SettleTimeoutMinutes = [int]$Context.SettleTimeoutMinutes; SettleStableCount = [int]$Context.SettleStableCount; SettlePollSeconds = [int]$Context.SettlePollSeconds
                       BackupOptions = $Context.BackupOptions; SamlSessions = @{}; Browser = [string]$Context.Browser; InProcess = $true }
            if ($adminSamlOn -and $script:UagNewSamlSessions.ContainsKey($name)) { $ictx.SamlSessions = @{ $name = $script:UagNewSamlSessions[$name] } }
            # 0.10.1: the aggregate PUT is never sent twice to one
            # appliance. Invoke-UagImportRow writes the record importPut the moment the
            # PUT is accepted (RecordPut); a resumed row whose import did not end goes
            # on at the settle poll and the read-back (ResumePut). Only a record newer
            # than the deploy step counts: an appliance deployed again after the record
            # is a new appliance and takes the PUT.
            $ictx['RecordPut'] = $true
            # 0.11.22: the state word of the record 'import running', and a replacement just deployed:
            # what it held before the import are defaults and its INI, never a later setting.
            $ictx['RunningState'] = 'verified'; $ictx['FreshAppliance'] = $true
            # The IdP metadata repair offer (section F2): no question in the middle of a cycle. The
            # consent is -RepairIdpMetadata or a yes earlier in this run; step 1a refused the row early
            # where it could see the conflict.
            $ictx['NoIdpRepairQuestion'] = $true
            $stPut = Get-UagState -RunDir $runDir -Name $name
            $putRec = if ($stPut) { Get-UagProp $stPut 'importPut' } else { $null }
            if ($null -ne $putRec) {
                # 0.10.1: instants are compared, never wall-clock
                # times, so the hour the clocks go back orders the two records right. Either time
                # missing or unreadable: the PUT is sent (as before, a record is never trusted blind).
                $putAt = ConvertTo-UagStateTime -Value (Get-UagProp $putRec 'at') -Default ([datetime]::MinValue)
                $depStep = if ($stPut.steps.PSObject.Properties['deploy']) { $stPut.steps.deploy } else { $null }
                $deployAt = if ($depStep) { ConvertTo-UagStateTime -Value (Get-UagProp $depStep 'at') -Default ([datetime]::MinValue) } else { [datetime]::MinValue }
                if ($putAt -ne [datetime]::MinValue -and $deployAt -ne [datetime]::MinValue -and $putAt.ToUniversalTime() -gt $deployAt.ToUniversalTime()) { $ictx['ResumePut'] = $putRec }
            }
            $io = Invoke-UagImportRow -Row $importRow -Context $ictx
            $result = switch ($io.Status) { 'Imported' { 'ok' } 'ImportedWithDifferences' { 'differences' } 'ImportedNotSettled' { 'notSettled' } default { 'failed' } }
            $iok = ($result -eq 'ok')
            # 0.11.6: the record adminSaml says imported only when the appliance accepted the PUT of
            # this import (an import which ended, the PutStatus Invoke-UagImportRow hands back, or a
            # PUT accepted earlier for this replacement and resumed from). An import which failed
            # before its PUT (the session, the backup, the admin SAML guard, a refused body) changed
            # nothing of the admin login, so the record stays as it was: written true there, a
            # resume signed in to the replacement through a browser while its local admin was still
            # on. An accepted PUT followed by a later failure of the same import still writes it
            # (the local admin is off then).
            $putAccepted = ($result -ne 'failed') -or ([int](Get-UagProp $io 'PutStatus') -gt 0) -or ($ictx.ContainsKey('ResumePut') -and $null -ne $ictx['ResumePut'])
            $samlExtra = @{}
            if ($putAccepted) {
                $adminSamlOn = $adminSamlOn -or ($importRow.AdminSaml -eq $true)
                $samlExtra = @{ adminSaml = @{ imported = $adminSamlOn } }
            } elseif ((Get-UagProp $io 'PutUnanswered') -eq $true -and -not $adminSamlOn -and $importRow.AdminSaml -eq $true) {
                # The PUT got no answer the script could read (a time limit, a lost or refused
                # connection), and the file turns admin SAML on. The appliance may hold the file or
                # not, so nothing is decided blind: the instant goes on record with imported false,
                # and the next sign-in to this replacement finds out (the start of the row and the
                # sign-in above).
                $samlExtra = @{ adminSaml = @{ imported = $false; putUnanswered = (Get-Date).ToString('o') } }
                Write-UiNote '    [note] the PUT of this import got no answer the script could read (a time limit, a lost or refused connection), and the file turns admin SAML on: the next resume signs in to the new appliance with its local admin first and, when the appliance refuses it, through the browser.'
            }
            $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($iok) { 'imported' } elseif ($result -eq 'failed') { 'failed' } else { 'importedWithDifferences' }) -Step 'import' -Result $result -Detail $io.Detail -Files $io.Files -ErrorText $(if ($iok) { '' } else { $io.Detail }) `
                        -Extra $samlExtra
            Write-UagRunLog -RunDir $runDir -Text "cycle $name import $($io.Status) step=$($io.Step) $($io.Detail)"
            $rows.Add((Get-UagResultRow -Plan $Plan -Step 'import' -Result $result -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $iStarted.ToUniversalTime()).TotalSeconds, 1)) -Files $io.Files -Detail $io.Detail))
            if (-not $iok) {
                Write-UiWarn "    [$($io.Status)] import: $($io.Detail)"
                if ($result -ne 'failed') { Write-UiNote '    review import/<Name>/ before the cut-over; -Resume continues at the second verification once the differences are understood' }
                return @($rows)
            }
        }
    }

    # 5. The second verification: the live configuration, the OVA release, quiesce as intended.
    if (& $isDone 'verify2') {
        & $skipStep 'verify2' 'second verification done earlier in this run' @($st.steps.verify2.files) 'already verified again (resume)'
    } else {
        $v2Started = Get-Date
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'second verification' }
        $vdir = Join-Path (Join-Path (Join-Path $runDir 'verify') (ConvertTo-UagFileToken -Value $name)) 'second'
        $null = [IO.Directory]::CreateDirectory($vdir)
        $auth2 = $null; $status2 = 'FAILED'; $detail2 = ''; $checks2 = @()
        $files2 = [System.Collections.Generic.List[string]]::new()
        try {
            $auth2 = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $adminSamlOn
            $script:UagLiftedAuth = $auth2
            $live = Get-UagAggregate -Auth $auth2
            $exp = Get-UagVerifyExpectation -Settings $live.Object -IniPath '' -ExpectRelease $(if ($Context.ExpectRelease) { [string]$Context.ExpectRelease } else { $releaseText })
            $exp.Expected.Quiesce = [bool]$Plan.Quiesce
            Write-UiText "    second verification: the enabled services of the live configuration RUNNING ($(Format-UagServiceList -Services @($exp.Expected.Services))); release $(if ($exp.Expected.Release) { "$($exp.Expected.Release) from the OVA" } else { 'not judged (no release known)' }); quiesceMode $(([bool]$Plan.Quiesce).ToString().ToLower()) as intended"
            # Check 1 logs in with the credential of the host in this plan's target (Get-UagCheckVCenter).
            $vc = Get-UagCheckVCenter -Plan $Plan -Context $Context
            # 0.10.3: check 7 is left out here on purpose and says why. Its line read 'no IniFile on
            # the row' for a row which has one.
            $why7 = if ($Context.ImportAfterDeploy) { "not compared after an import (the live configuration is the export's; the import's read-back is its comparison)" }
                    else { 'not compared again (the first verification of this row compared it, and nothing was imported since)' }
            $res = Test-UagDeployed -Auth $auth2 -Dir $vdir -Expected $exp.Expected -Settings $live.Object -VCenter $vc -PollSeconds $Context.VerifyPollSeconds -ServiceWaitSeconds $(if ($Context.ContainsKey('ServiceWaitSeconds')) { [int]$Context.ServiceWaitSeconds } else { 600 }) -SkipCertificateCheck:$Context.SkipCertificateCheck -NoIntentReason $why7
            # 0.11.7: the record newVm, as after the first verification.
            Save-UagNewVmRecord -RunDir $runDir -Plan $Plan -Result $res
            $checks2 = @($res.Checks)
            foreach ($l in (Get-UagCheckLines -Checks $checks2)) { if ($l -like '`[FAILED`]*') { Write-UiWarn "    $l" } elseif ($l -like '`[ok`]*') { Write-UiText "    $l" } else { Write-UiNote "    $l" } }
            foreach ($c in $checks2) { if ($c.Evidence -and (Test-Path -LiteralPath $c.Evidence -PathType Leaf) -and -not $files2.Contains($c.Evidence)) { $files2.Add($c.Evidence) } }
            $cj = Join-Path $vdir 'checks.json'
            if (Test-Path -LiteralPath $cj -PathType Leaf) { $files2.Add($cj) }
            # The record of the step (the state file, the results) carries the reason of check 7 too.
            if ($res.Ok) { $status2 = 'OK'; $detail2 = "every check passed ($(@($checks2 | Where-Object { $_.Result -eq 'ok' }).Count) ok); check 7 (configuration against the INI) $why7" }
            else { $detail2 = (@($checks2 | Where-Object { $_.Result -eq 'failed' } | ForEach-Object { "$($_.Number). $($_.Name): $($_.Detail)" }) -join '; ') }
        } catch {
            $detail2 = $_.Exception.Message
            Write-ErrorEntry -Message "    [FAILED] second verification of $($Plan.VmName): $detail2" -Stage 'verify2' -Record $_
        } finally {
            Close-UagAuth -Auth $auth2
            $script:UagLiftedAuth = $null
        }
        $ok2 = ($status2 -eq 'OK')
        $keep = (Get-UagState -RunDir $runDir -Name $name).state
        $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($ok2) { $keep } else { 'failed' }) -Step 'verify2' -Result $(if ($ok2) { 'ok' } else { 'failed' }) -Detail $detail2 -Files $files2 -ErrorText $(if ($ok2) { '' } else { $detail2 })
        Write-UagRunLog -RunDir $runDir -Text "cycle $name verify2 $status2 $(@($checks2 | ForEach-Object { "$($_.Number)=$($_.Result)" }) -join ' ') $detail2"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'verify2' -Result $(if ($ok2) { 'ok' } else { 'failed' }) -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $v2Started.ToUniversalTime()).TotalSeconds, 1)) -Files $files2 -Detail $detail2))
        if (-not $ok2) { Write-UiWarn "    [FAILED] second verification: $detail2"; return @($rows) }
        Write-UiOk "    [verified] $($Plan.VmName) with its imported configuration"
    }

    # 6. The cut-over.
    if (& $isDone 'cutover') {
        & $skipStep 'cutover' 'cut-over done earlier in this run' @() 'already cut over (resume)'
    } elseif ($Context.ManualCutover) {
        $dt = "left to the operator (-ManualCutover): the new appliance is quiesced=$(([bool]$Plan.Quiesce).ToString().ToLower()), the old appliance untouched; move the pool by hand, then quiesce the old appliance"
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'cut-over' }
        Write-UiNote "    cut-over $dt"
        $null = Write-UagState -RunDir $runDir -Row $row -State 'done' -Step 'cutover' -Result 'ok' -Detail $dt -Extra @{ quiesce = @{ intended = [bool]$Plan.Quiesce; cleared = $false; oldQuiesced = $false } }
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'cutover' -Result 'ok' -Detail $dt))
    } elseif ($inPlace) {
        # In place: the new appliance into service on the old addresses; the
        # old VM is powered off, so nothing is quiesced on it.
        $cStarted = Get-Date
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'into service' }
        $newAuth = $null; $co = $null; $cdetail = ''
        # 0.11.6: the note and the warning on the health URL, kept in cutover.txt and run.log.
        $healthLines = [System.Collections.Generic.List[string]]::new()
        $cur = Get-UagState -RunDir $runDir -Name $name
        $oldVmName = Get-UagOldVmDisplayName -State $cur -Row $row
        try {
            $newAuth = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $adminSamlOn
            # 0.11.6: the health URL the new appliance holds, as check 6 and the way into service of a Deploy read it; /favicon.ico with one note when it cannot be read.
            $lh = Get-UagLiveHealthUri -Auth $newAuth -Ip0 ([string]$Plan.Ip0) -TimeoutSec ([int]$Context.TimeoutSec)
            $newHealth = [string]$lh.Uri
            $hn = Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $lh })
            if ($hn) { Write-UiNote "    [note] $hn"; $healthLines.Add("[note] $hn") }
            # A full URL gives its path and query on the ip0 of the new appliance, with one note; the URL is printed and recorded in the display form.
            $fn = Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = $lh })
            if ($fn) { Write-UiNote "    [note] $fn"; $healthLines.Add("[note] $fn") }
            $newShown = Hide-UagUrlUserInfo -Text $newHealth -Value
            # 0.11.6: the setting of the old appliance, from its export, against the one the new appliance holds.
            $ehOld = Get-UagExportHealthUri -RunDir $runDir -Name $name -Ip0 ([string](Get-UagProp $oldIdentity 'Ip0'))
            $hw = Get-UagHealthMismatchText -New $lh -Old $ehOld -InPlace $true
            if ($hw) { Write-UiNote "    [warn] $hw"; $healthLines.Add("[warn] $hw"); try { Write-ErrorEntry -Message "[warn] $name`: $hw" -Stage 'cutover' -Quiet } catch { $null = $_ } }
            Write-UiText "    into service: un-quiesce $($Plan.VmName) and require 200 on $newShown (in place: the old VM '$oldVmName' stays powered off)"
            # 0.11.5: the lines of the settle wait in the column of the lines of -OnLine.
            $co = Invoke-UagCutover -NewAuth $newAuth -NewHealthUri $newHealth -OldAuth $null -OldHealthUri '' -TimeoutSeconds $Context.CutoverWaitSeconds -SkipCertificateCheck:$Context.SkipCertificateCheck `
                        -OnLine { param($l) Write-UiText "      $l" } -LiftedLead '      '
            $cdetail = if ($co.Ok) { "in service: $($Plan.VmName) answers 200 on $newShown; the old VM '$oldVmName' stays powered off as the rollback" } else { $co.Detail }
        } catch {
            $cdetail = $_.Exception.Message
            Write-ErrorEntry -Message "    [FAILED] into service, $name`: $cdetail" -Stage 'cutover' -Record $_
        } finally {
            Close-UagAuth -Auth $newAuth
            $script:UagLiftedAuth = $null
        }
        $cok = ($null -ne $co -and $co.Ok)
        $ev = Join-Path (Join-Path (Join-Path $runDir 'verify') (ConvertTo-UagFileToken -Value $name)) 'cutover.txt'
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $ev))
        Write-Utf8File -Path $ev -Text ((@("# $name into service (in place) $(if ($cok) { 'OK' } else { 'FAILED' }) at $((Get-Date).ToString('o'))") + @($healthLines) + @($(if ($co) { $co.Lines } else { @() })) + @($cdetail)) -join [Environment]::NewLine)
        $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($cok) { 'done' } else { 'failed' }) -Step 'cutover' -Result $(if ($cok) { 'ok' } else { 'failed' }) -Detail $cdetail -Files @($ev) -ErrorText $(if ($cok) { '' } else { $cdetail }) `
                    -Extra @{ quiesce = @{ intended = [bool]$Plan.Quiesce; cleared = $(if ($co) { ($co.NewQuiesced -eq $false) } else { $false }); oldQuiesced = $false } }
        Write-UagRunLog -RunDir $runDir -Text "cycle $name into-service $(if ($cok) { 'OK' } else { 'FAILED' }) $cdetail"
        foreach ($l in $healthLines) { Write-UagRunLog -RunDir $runDir -Text "cycle $name into-service: $l" }
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'cutover' -Result $(if ($cok) { 'ok' } else { 'failed' }) -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $cStarted.ToUniversalTime()).TotalSeconds, 1)) -Files @($ev) -Detail $cdetail))
        if (-not $cok) { Write-UiWarn "    [FAILED] into service: $cdetail"; return @($rows) }
        Write-UiOk "    [done] $name`: $cdetail"
    } else {
        $cStarted = Get-Date
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'cut-over' }
        $newAuth = $null; $oldAuth = $null; $co = $null; $cdetail = ''
        # 0.11.6: the note and the warning on the health URLs, kept in cutover.txt and run.log.
        $healthLines = [System.Collections.Generic.List[string]]::new()
        try {
            $newAuth = Open-UagNewApplianceAuth -Plan $Plan -Context $Context -AdminSamlOn $adminSamlOn
            $oldAuth = $null; $oldAuthWhy = 'no session was opened'
            try { $oldAuth = Open-UagRowAuth -Row $row -Context $Context } catch {
                $oldAuthWhy = Hide-UagUrlUserInfo -Text ([string](Protect-Text ([string]$_.Exception.Message)))
                Write-UiNote "    no session on the old appliance ($oldAuthWhy); it will not be quiesced"
            }
            # 0.11.6: the health URL the new appliance holds, read through its session, and the one the old appliance holds, from its export of this run (no request to it, so its sign-in stays where it was); /favicon.ico with one note for a URL which cannot be read.
            $lhNew = Get-UagLiveHealthUri -Auth $newAuth -Ip0 ([string]$Plan.Ip0) -TimeoutSec ([int]$Context.TimeoutSec)
            $newHealth = [string]$lhNew.Uri
            $oldIp0 = [string](Get-UagProp $oldIdentity 'Ip0')
            $ehOld = if ($oldIp0) { Get-UagExportHealthUri -RunDir $runDir -Name $name -Ip0 $oldIp0 } else { $null }
            $oldHealth = if ($null -ne $ehOld) { [string]$ehOld.Uri } else { '' }
            $hn = Get-UagHealthUnreadNote -Reads ([ordered]@{ 'the new appliance' = $lhNew; 'the export of the old appliance' = $ehOld })
            if ($hn) { Write-UiNote "    [note] $hn"; $healthLines.Add("[note] $hn") }
            # Each appliance is judged on its own ip0; a full URL gives its path and query there, with one note. The
            # URLs are printed and recorded in the display form.
            $fn = Get-UagHealthFullUrlNote -Reads ([ordered]@{ 'the new appliance' = $lhNew; 'the export of the old appliance' = $ehOld })
            if ($fn) { Write-UiNote "    [note] $fn"; $healthLines.Add("[note] $fn") }
            # 0.11.6: the two settings compared before the un-quiesce; a warning, no stop.
            $hw = Get-UagHealthMismatchText -New $lhNew -Old $ehOld -InPlace $false
            if ($hw) { Write-UiNote "    [warn] $hw"; $healthLines.Add("[warn] $hw"); try { Write-ErrorEntry -Message "[warn] $name`: $hw" -Stage 'cutover' -Quiet } catch { $null = $_ } }
            Write-UiText "    cut-over: un-quiesce $($Plan.VmName) and require 200 on $(Hide-UagUrlUserInfo -Text $newHealth -Value), then quiesce $($row.Fqdn) and require 503$(if ($oldHealth) { " on $(Hide-UagUrlUserInfo -Text $oldHealth -Value)" })"
            # 0.11.5: the lines of both settle waits in the column of the lines of -OnLine.
            $co = Invoke-UagCutover -NewAuth $newAuth -NewHealthUri $newHealth -OldAuth $oldAuth -OldHealthUri $oldHealth -OldAuthFailure $(if ($null -eq $oldAuth) { $oldAuthWhy } else { '' }) -TimeoutSeconds $Context.CutoverWaitSeconds -SkipCertificateCheck:$Context.SkipCertificateCheck `
                        -OnLine { param($l) Write-UiText "      $l" } -LiftedLead '      '
            $cdetail = $co.Detail
        } catch {
            $cdetail = $_.Exception.Message
            Write-ErrorEntry -Message "    [FAILED] cut-over of $name`: $cdetail" -Stage 'cutover' -Record $_
        } finally {
            Close-UagAuth -Auth $newAuth; Close-UagAuth -Auth $oldAuth
            $script:UagLiftedAuth = $null
        }
        $cok = ($null -ne $co -and $co.Ok)
        $ev = Join-Path (Join-Path (Join-Path $runDir 'verify') (ConvertTo-UagFileToken -Value $name)) 'cutover.txt'
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $ev))
        Write-Utf8File -Path $ev -Text ((@("# $name cut-over $(if ($cok) { 'OK' } else { 'FAILED' }) at $((Get-Date).ToString('o'))") + @($healthLines) + @($(if ($co) { $co.Lines } else { @() })) + @($cdetail)) -join [Environment]::NewLine)
        $null = Write-UagState -RunDir $runDir -Row $row -State $(if ($cok) { 'done' } else { 'failed' }) -Step 'cutover' -Result $(if ($cok) { 'ok' } else { 'failed' }) -Detail $cdetail -Files @($ev) -ErrorText $(if ($cok) { '' } else { $cdetail }) `
                    -Extra @{ quiesce = @{ intended = [bool]$Plan.Quiesce; cleared = $(if ($co) { ($co.NewQuiesced -eq $false) } else { $false }); oldQuiesced = $(if ($co) { ($co.OldQuiesced -eq $true) } else { $false }) } }
        Write-UagRunLog -RunDir $runDir -Text "cycle $name cutover $(if ($cok) { 'OK' } else { 'FAILED' }) $cdetail"
        foreach ($l in $healthLines) { Write-UagRunLog -RunDir $runDir -Text "cycle $name cutover: $l" }
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'cutover' -Result $(if ($cok) { 'ok' } else { 'failed' }) -DurationSec ([math]::Round(((Get-Date).ToUniversalTime() - $cStarted.ToUniversalTime()).TotalSeconds, 1)) -Files @($ev) -Detail $cdetail))
        if (-not $cok) { Write-UiWarn "    [FAILED] cut-over: $cdetail"; return @($rows) }
        if ([bool](Get-UagProp $co 'OldSilent')) {
            # Done, with one thing to look at: said in the color of a warning and kept in errors.log.
            Write-UiNote "    [warn] $cdetail"
            try { Write-ErrorEntry -Message "[warn] $name`: $cdetail" -Stage 'cutover' -Quiet } catch { $null = $_ }
            Write-UiOk "    [done] $name`: the new appliance is in service, the old one does not answer"
        } else { Write-UiOk "    [done] $name`: $cdetail" }
    }
    if ($Context.RetireOld) {
        $oldVm = ''; $renamedFrom = ''; $oldTable = $null; $nvId = ''; $nvWhere = ''
        if ($inPlace) {
            $cur = Get-UagState -RunDir $runDir -Name $name
            $oldVm = Get-UagOldVmDisplayName -State $cur -Row $row
            $orec = Get-UagOldVmRecord -State $cur
            if ($orec -and $orec.RenamedTo -and $orec.Name) { $renamedFrom = [string]$orec.Name }
            # 0.11.7: both VMs by id and folder when they share a name.
            $oldTable = Get-UagProp $cur 'oldVm'
            $nv = Get-UagNewVmRecord -State $cur -Plan $Plan
            if ($null -ne $nv) { $nvId = [string]$nv.Id }
            $sc = Get-UagProp $Plan 'NameScope'
            if ($null -ne $sc -and [bool](Get-UagProp $sc 'Known')) { $nvWhere = Get-UagNameScopeText -Scope $sc }
        }
        if ($lead) { Write-UiStepHead -Lead $lead -Step 'retirement checklist' }
        foreach ($l in (Get-UagRetirementChecklist -Plan $Plan -OldIdentity $oldIdentity -OldFqdn ([string]$row.Fqdn) -InPlace:$inPlace -OldVmName $oldVm -RenamedFrom $renamedFrom -OldVm $oldTable -NewVmId $nvId -NewVmWhere $nvWhere)) { Write-UiText "    $l" }
    }
    return @($rows)
}

# -----------------------------------------------------------------------------
#  The cycle in blocks (0.9.0)
# -----------------------------------------------------------------------------

function Get-UagCycleLead {
    # The '[pos/total] Name' lead of a block's console lines, or '' when the
    # plan carries no position (a plain -Stage All call, the unit tests).
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context)
    if ($Plan.PSObject.Properties['Pos'] -and $Context.ContainsKey('Total') -and [int]$Context.Total -gt 0) { return "[$($Plan.Pos)/$($Context.Total)] $($Plan.Name)" }
    return ''
}

function Get-UagCycleBlockTag {
    # ' (block k, s of n)' for the export line, or '' without a block.
    param([Parameter(Mandatory)]$Plan)
    if ($Plan.PSObject.Properties['BlockIndex'] -and $Plan.PSObject.Properties['BlockSize']) { return " (block $($Plan.BlockIndex), $($Plan.Seq) of $($Plan.BlockSize))" }
    return ''
}

function Get-UagCycleBlocks {
    # Pure. The plans come in the order of Get-UagOrderedRows
    # (Order ascending, blank last, ties by sheet line); a block is created at
    # the first plan of its key, so the block rank is the smallest Order of
    # its rows with ties by the smallest sheet line, and the members keep the
    # sorted order (Seq). The key is 'pair <Pair>' (trimmed, case-sensitive)
    # or 'row <Name>'; the label equals the key. Every plan gains Block (the
    # key), BlockIndex, BlockSize, Seq and Pos (its 1-based position over the
    # whole run). Returns the ordered blocks: Index, Key, Label,
    # Pair, Rank, Line, Members, Size.
    param([AllowEmptyCollection()][object[]]$Plans)
    $blocks = [System.Collections.Generic.List[object]]::new()
    $byKey = [System.Collections.Generic.Dictionary[string, object]]::new()
    foreach ($p in @($Plans)) {
        $pair = ([string](Get-UagProp $p.Row 'Pair')).Trim()
        $key = if ($pair) { "pair $pair" } else { "row $($p.Name)" }
        if (-not $byKey.ContainsKey($key)) {
            $rank = [int]::MaxValue; $o = [string](Get-UagProp $p.Row 'Order'); $t = 0
            if ($o -and [int]::TryParse($o.Trim(), [ref]$t)) { $rank = $t }
            $b = [pscustomobject]@{ Index = $blocks.Count + 1; Key = $key; Label = $key; Pair = $pair; Rank = $rank; Line = [int](Get-UagProp $p.Row 'Line')
                                    Members = [System.Collections.Generic.List[object]]::new(); Size = 0 }
            $blocks.Add($b); $byKey[$key] = $b
        }
        $byKey[$key].Members.Add($p)
    }
    $pos = 0
    foreach ($b in $blocks) {
        $b.Size = $b.Members.Count
        $seq = 0
        foreach ($m in $b.Members) {
            $seq++; $pos++
            foreach ($kv in @(@('Block', $b.Key), @('BlockIndex', $b.Index), @('BlockSize', $b.Size), @('Seq', $seq), @('Pos', $pos))) {
                $m | Add-Member -NotePropertyName $kv[0] -NotePropertyValue $kv[1] -Force
            }
        }
        $b.Members = @($b.Members)
    }
    return @($blocks)
}

function Get-UagCycleTimings {
    # The timings behind every minute figure of the dry run:
    # $script:UagCycleTimings when the script defines it, else the figures
    # here. serviceWaitMinutes is the minute the edge services take after the
    # admin API answers ('services within 60 s'); a table without it gets 1.0,
    # so a tail started on a cold appliance is 2.6 + 1.0 + 1.0 + 1.0 + 1.0 +
    # 2.2 = 8.8 min with the import.
    $t = @{ shutdownMinutes = 0.7; childMinutesAlone = 7.0; childMinutesShared = 7.5; adminApiMinutes = 2.6; serviceWaitMinutes = 1.0
            verifyMinutes = 1.0; importMinutes = 1.0; verify2Minutes = 1.0; intoServiceMinutes = 2.2 }
    $v = Get-Variable -Name UagCycleTimings -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($v -is [hashtable]) { foreach ($k in $v.Keys) { $t[$k] = [double]$v[$k] } }
    return $t
}

function Get-UagCycleBlockEstimate {
    # Pure: a deterministic walk of the block loop (Invoke-UagCycleBlock) over
    # the timings. Launches in Seq, each after its shutdown (0 side by
    # side), as long as a slot is free (the windows path up to -Limit, the
    # console path one); a child takes childMinutesAlone when it runs alone in
    # the block, childMinutesShared otherwise; a tail starts when its child has
    # exited and, in Seq order, every smaller Seq is final (or, with -TailOrder
    # Finish, in the order the children exited); its appliance boots meanwhile
    # (adminApi + serviceWait after the child), then the checks, the import,
    # the second verification and the into-service wait; a slot freed by an
    # exited child is filled at the next pass, after the running tail. Minutes
    # are rounded to whole minutes with MidpointRounding.ToEven, pinned here so
    # 16.5 reads 'about 16'. Returns Minutes (the block),
    # PerRow (one row alone: shutdown, child, cold tail), WaitFor (when the
    # block exceeds the slots: the minute the first waiting row is shut down)
    # and Members (Seq, Launch, ChildEnd, TailStart, TailEnd, Down).
    param([Parameter(Mandatory)][int]$Size, [int]$Limit = 1, [bool]$Windows, [bool]$InPlace, [bool]$Import,
          [ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq', [hashtable]$Timings)
    if (-not $Timings) { $Timings = Get-UagCycleTimings }
    $g = { param([string]$k, [double]$d) if ($Timings.ContainsKey($k)) { return [double]$Timings[$k] } return $d }
    $round = { param([double]$x) return [int][math]::Round($x, 0, [System.MidpointRounding]::ToEven) }
    $slots = if ($Windows) { [math]::Max(1, [math]::Min($Limit, $Size)) } else { 1 }
    $shutdown = if ($InPlace) { & $g 'shutdownMinutes' 0.7 } else { 0.0 }
    $child = if ($slots -le 1 -or $Size -le 1) { & $g 'childMinutesAlone' 7.0 } else { & $g 'childMinutesShared' 7.5 }
    $boot = (& $g 'adminApiMinutes' 2.6) + (& $g 'serviceWaitMinutes' 1.0)
    $chain = (& $g 'verifyMinutes' 1.0) + $(if ($Import) { & $g 'importMinutes' 1.0 } else { 0.0 }) + (& $g 'verify2Minutes' 1.0) + (& $g 'intoServiceMinutes' 2.2)
    $perRow = $shutdown + (& $g 'childMinutesAlone' 7.0) + $boot + $chain
    $members = @(1..[math]::Max(1, $Size) | ForEach-Object { [pscustomobject]@{ Seq = $_; Launch = 0.0; ChildEnd = 0.0; TailStart = 0.0; TailEnd = 0.0; Down = 0.0; Final = $false } })
    if ($Size -le 0) { return [pscustomobject]@{ Minutes = 0; PerRow = (& $round $perRow); WaitFor = 0; Members = @() } }
    $queue = [System.Collections.Generic.List[object]]::new(); foreach ($m in $members) { $queue.Add($m) }
    $running = [System.Collections.Generic.List[object]]::new(); $ready = [System.Collections.Generic.List[object]]::new()
    $t = 0.0; $waitFor = 0.0; $guard = 0
    $collect = { foreach ($m in @($running)) { if ($m.ChildEnd -le $t) { $null = $running.Remove($m); $ready.Add($m) } } }
    $afterTail = $false
    while (($queue.Count + $running.Count + $ready.Count) -gt 0 -and $guard -lt 10000) {
        $guard++
        # After a tail the hook has collected the children exited meanwhile, so their
        # slots are free at this top-up; after a sleep the top-up runs before the collect.
        if ($afterTail) { & $collect }
        $afterTail = $false
        while ($queue.Count -gt 0 -and $running.Count -lt $slots) {
            $m = $queue[0]; $queue.RemoveAt(0)
            if ($m.Seq -eq ($slots + 1)) { $waitFor = $t }
            $m.Launch = $t; $t += $shutdown; $m.ChildEnd = $t + $child; $running.Add($m)
        }
        & $collect
        $tail = $null
        if ($ready.Count -gt 0) {
            if ($TailOrder -eq 'Finish') { $tail = @($ready | Sort-Object ChildEnd, Seq)[0] }
            else {
                $first = @($ready | Sort-Object Seq)[0]
                if (@($members | Where-Object { $_.Seq -lt $first.Seq -and -not $_.Final }).Count -eq 0) { $tail = $first }
            }
        }
        if ($tail) {
            $null = $ready.Remove($tail)
            $tail.TailStart = $t
            $tail.TailEnd = [math]::Max($t, $tail.ChildEnd + $boot) + $chain
            $t = $tail.TailEnd; $tail.Final = $true
            # Down counts from the power-off (the shutdown ends at Launch + shutdown), so member 1 of a
            # pair reads about 16 and member 2 about 21, not 17 and 22.
            $tail.Down = $(if ($InPlace) { $tail.TailEnd - ($tail.Launch + $shutdown) } else { 0.0 })
            $afterTail = $true
            continue
        }
        if ($running.Count -gt 0) { $t = ($running | Measure-Object -Property ChildEnd -Minimum).Minimum; continue }
        if ($ready.Count -gt 0) { $ready[0].Final = $true; $ready.RemoveAt(0) }
    }
    return [pscustomobject]@{ Minutes = (& $round $t); PerRow = (& $round $perRow); WaitFor = (& $round $waitFor)
                              Members = @($members | ForEach-Object { [pscustomobject]@{ Seq = $_.Seq; Launch = [math]::Round($_.Launch, 1); ChildEnd = [math]::Round($_.ChildEnd, 1); TailStart = [math]::Round($_.TailStart, 1); TailEnd = [math]::Round($_.TailEnd, 1); Down = (& $round $_.Down) } }) }
}

function Test-UagCycleBlockPlan {
    # Pure: the per-block lines, the warnings and the notes of
    # the dry run and the apply plan. Lines: one per block, by path and mode,
    # with the minute figures of Get-UagCycleBlockEstimate; the tail order in
    # effect. Warnings: the whole-selection warning (in
    # place, the windows path, one block holding every selected row of two or
    # more). Notes: a block larger than the limit, interleaved Order values,
    # rows without Pair, the limit above 1 off Windows, the child prompts with
    # and without -AllowChildPrompts and the timeout in effect (the three prompt notes come from Get-UagChildPromptNotes, shared with
    # Deploy mode, so both modes print one wording), -OvfToolPrompts with
    # -InPlace. -ChildTimeoutMinutes is the EFFECTIVE value (30 when prompts
    # are predicted and the parameter was not given; main computes it).
    # -FleetCount (the enabled rows of the workbook) scopes the wording of the
    # whole-selection warning: the whole fleet when the selection is the
    # fleet, every selected appliance when -Only or -Environment narrowed it.
    # 0.10.0, in place only: -HardStop
    # says what follows a guest shutdown refused or run out of its window
    # ('ask': the question in this console; 'force': -ForcePowerOff;
    # 'decline': no console and no switch; 'noguide': a console, but -NoGuide
    # asks no question; '' adds no note), and -RenameOld adds the note on the
    # rename and its rollback.
    # Returns Table, Remarks, TailOrder, Warnings, Notes.
    #
    # The layout of the run output: the per-block facts are one row each for
    # the block table of the plan (Write-UagCycleBlockTable), where a
    # sentence per block stood: Block (the index), Pair (the Pair value; '-'
    # for a row without one, a block of its own), Rows (the names),
    # OutOfService (how many of the selected appliances are out of service
    # together while the block runs: '1 of 4', '2 of 4', 'up to 2 of 4 at a
    # time', 'one at a time'; 'none' side by side) and About (the minutes of
    # Get-UagCycleBlockEstimate: '22 min', '16 min each'; '' side by side).
    # Remarks holds what is said under the table: side by side, once, why
    # nothing is out of service; once, when a row is SAML, where the browser
    # sign-ins are asked for. TailOrder is the sentence on the order of the
    # chains.
    #
    # 0.10.3. The browser sign-ins of a block are asked for at its start
    # (Invoke-UagCycleSignIn), so one remark says so for the whole plan,
    # where a remark per later block had warned of a second login for an
    # expired session. -SignInNames (a resume): the names of the rows a
    # sign-in is still opened for; not given, every SAML row counts.
    # -Standing (a resume; Get-UagCycleStandings): a block is described by
    # what is left of it. Its rows all done: 'done', no minutes. Otherwise
    # the figures count the rows not done; and when none of them still has
    # its child to run (every replacement left is deployed, or the child of
    # an interrupted run is to be judged), the old VMs are off already and
    # the minutes are the chains alone, without the shutdown and the upload.
    param([AllowEmptyCollection()][object[]]$Blocks, [int]$Total, [int]$Limit = 1, [bool]$Windows, [bool]$InPlace, [bool]$ImportAfterDeploy,
          [AllowEmptyCollection()][string[]]$Prompts = @(), [bool]$AllowChildPrompts, [bool]$OvfToolPrompts, [bool]$LimitBound, [bool]$ChildTimeoutGiven,
          [ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq', [int]$FleetCount = 0, [hashtable]$Timings, [int]$ChildTimeoutMinutes = 30,
          [ValidateSet('', 'ask', 'force', 'decline', 'noguide')][string]$HardStop = '', [bool]$RenameOld, [string]$OldVmSuffix = '-old',
          $Standing, [AllowEmptyCollection()][string[]]$SignInNames = @())
    $table = [System.Collections.Generic.List[object]]::new(); $remarks = [System.Collections.Generic.List[string]]::new()
    $warns = [System.Collections.Generic.List[string]]::new(); $notes = [System.Collections.Generic.List[string]]::new()
    $blist = @($Blocks)
    $promptList = @($Prompts | Where-Object { $_ } | Sort-Object -Unique)
    $signInGiven = $PSBoundParameters.ContainsKey('SignInNames')
    $tm = if ($Timings) { $Timings } else { Get-UagCycleTimings }
    $minutesOf = { param([string]$k, [double]$d) if ($tm.ContainsKey($k)) { return [double]$tm[$k] } return $d }
    if (-not $InPlace -and $blist.Count -gt 0) { $remarks.Add('Side by side: every row of a block is replaced in its block; the old appliances keep serving until each row''s cut-over.') }
    foreach ($b in $blist) {
        $names = @($b.Members | ForEach-Object { $_.Name }) -join ', '
        # A resume: the rows of the block not done yet, and whether a child is still to run for one of them.
        $size = [int]$b.Size; $allDone = $false; $noUpload = $false
        if ($null -ne $Standing) {
            $leftRows = @($b.Members | Where-Object { $s = $Standing[[string]$_.Name]; $null -eq $s -or -not [bool]$s.Done })
            $size = $leftRows.Count
            $allDone = ($size -eq 0)
            $noUpload = ($size -gt 0 -and @($leftRows | Where-Object { $s = $Standing[[string]$_.Name]; $null -eq $s -or [bool]$s.CreateLeft }).Count -eq 0)
        }
        $est = Get-UagCycleBlockEstimate -Size $size -Limit $Limit -Windows $Windows -InPlace $InPlace -Import $ImportAfterDeploy -TailOrder $TailOrder -Timings $Timings
        $out = 'none'; $about = ''
        if ($allDone) { $out = 'done' }
        elseif ($InPlace -and $noUpload) {
            $chain = (& $minutesOf 'verifyMinutes' 1.0) + $(if ($ImportAfterDeploy) { & $minutesOf 'importMinutes' 1.0 } else { 0.0 }) + (& $minutesOf 'verify2Minutes' 1.0) + (& $minutesOf 'intoServiceMinutes' 2.2)
            $out = "$size of $Total"
            $about = "$([int][math]::Round($size * $chain, 0, [System.MidpointRounding]::ToEven)) min (no upload left)"
        }
        elseif ($InPlace) {
            if ($size -le 1) { $out = "1 of $Total"; $about = "$($est.PerRow) min" }
            elseif ($Windows -and $Limit -ge 2) {
                $down = [math]::Min($Limit, $size)
                $out = if ($size -gt $Limit) { "up to $down of $Total at a time" } else { "$down of $Total" }
                $about = "$($est.Minutes) min"
            } else { $out = 'one at a time'; $about = "$($est.PerRow) min each" }
        }
        $table.Add([pscustomobject]@{ Block = [string]$b.Index; Pair = $(if ([string]$b.Pair) { [string]$b.Pair } else { '-' }); Rows = $names; OutOfService = $out; About = $about })
        if ($Windows -and $size -gt $Limit -and $Limit -ge 1 -and -not $noUpload) {
            $from = $Limit + 1
            $which = if ($from -eq $size) { "row $from" } elseif ($from + 1 -eq $size) { "rows $from and $size" } else { "rows $from to $size" }
            $notes.Add("block $($b.Index) has $size rows and -ThrottleLimit ${Limit}: $which wait, still serving, until a window is free and the running row's chain has ended (about $($est.WaitFor) min after the block starts); the block takes about $($est.Minutes) min")
        }
    }
    # The sign-ins, said once for the plan: the blocks holding a SAML row a sign-in is opened for.
    $signBlocks = @($blist | Where-Object { @($_.Members | Where-Object { [string](Get-UagProp $_.Row 'AuthMode') -eq 'SAML' -and (-not $signInGiven -or @($SignInNames) -contains [string]$_.Name) }).Count -gt 0 })
    if ($signBlocks.Count -gt 0) {
        if ($blist.Count -eq 1) { $remarks.Add('SAML rows: the browser sign-ins are asked for at the start of the block, right before its exports.') }
        else {
            $idx = @($signBlocks | ForEach-Object { [string]$_.Index })
            $which = if ($signBlocks.Count -eq $blist.Count) { 'every block' } elseif ($idx.Count -eq 1) { "block $($idx[0])" } else { "blocks $(($idx | Select-Object -SkipLast 1) -join ', ') and $($idx[-1])" }
            $remarks.Add("SAML rows: the browser sign-ins of a block are asked for at its start, right before its exports, so somebody must be at the console at the start of $which.")
        }
    }
    $tailText = if ($TailOrder -eq 'Finish') { 'After its child, each row''s chain runs in the order the children finish (-TailOrder Finish).' } else { 'After its child, each row''s chain runs in Seq (the sheet order inside the block; -TailOrder Finish takes the order the children finish).' }
    if ($InPlace -and $Windows -and $blist.Count -eq 1 -and $Total -ge 2 -and $Limit -ge 2) {
        $b = $blist[0]
        $scope = if ($FleetCount -gt $Total) { 'every selected appliance is' } else { 'the whole fleet is' }
        if ($Limit -ge $b.Size) { $warns.Add("block $($b.Index) ($($b.Label)) holds every selected row ($Total of $Total): $scope out of service until its first replacement is in service; split the rows over two Pair values unless this is intended") }
        else { $warns.Add("block $($b.Index) ($($b.Label)) holds every selected row ($Total of $Total): $Limit of $Total appliances are out of service together from the first shutdown on and nothing else is selected to take their place; split the rows over two Pair values unless this is intended") }
    }
    for ($i = 0; $i -lt $blist.Count; $i++) {
        for ($j = $i + 1; $j -lt $blist.Count; $j++) {
            $maxI = @($blist[$i].Members | ForEach-Object { Get-UagCycleOrderValue -Row $_.Row } | Where-Object { $_ -lt [int]::MaxValue } | Measure-Object -Maximum).Maximum
            $minJ = @($blist[$j].Members | ForEach-Object { Get-UagCycleOrderValue -Row $_.Row } | Where-Object { $_ -lt [int]::MaxValue } | Measure-Object -Minimum).Minimum
            if ($null -ne $maxI -and $null -ne $minJ -and $minJ -lt $maxI) { $notes.Add("the Order values of blocks $($blist[$i].Index) and $($blist[$j].Index) interleave; blocks run by their smallest Order") }
        }
    }
    $singles = @($blist | Where-Object { -not $_.Pair })
    if ($Windows -and $singles.Count -ge 2) {
        $one = Get-UagCycleBlockEstimate -Size 1 -Limit $Limit -Windows $Windows -InPlace $InPlace -Import $ImportAfterDeploy -Timings $Timings
        $notes.Add("rows without Pair run one at a time$(if ($InPlace) { " (about $($one.PerRow) min each)" }); give rows allowed to go down together one Pair value")
    }
    if ($LimitBound -and $Limit -gt 1 -and -not $IsWindows) { $notes.Add('-ThrottleLimit above 1 needs Windows (separate windows); on this platform the children run one after the other') }
    # The prompt notes, one wording for both modes (main prints them with its
    # own '[note] ' prefix, so the prefix of the shared helper is taken off).
    foreach ($n in @(Get-UagChildPromptNotes -Prompts $promptList -AllowChildPrompts:$AllowChildPrompts -LimitAboveOne:($LimitBound -and $Limit -gt 1 -and $IsWindows) `
                        -Windows:$Windows -Cycle -InPlace:$InPlace -ChildTimeoutMinutes $ChildTimeoutMinutes -TimeoutGiven:$ChildTimeoutGiven)) {
        $plain = ([string]$n) -replace '^\[note\]\s*', ''
        $notes.Add($plain)
    }
    if ($OvfToolPrompts -and $InPlace) { $notes.Add('-OvfToolPrompts with -InPlace: ovftool asks for the vCenter password in this console after the old appliance is powered off; answer at once, or pass -VCenterCredential') }
    if ($InPlace) {
        switch ($HardStop) {
            'ask'     { $notes.Add('a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a question in this console before any hard power-off (the whole word yes allows it); the question holds the block until it is answered; -ForcePowerOff powers off without a question') }
            'force'   { $notes.Add('-ForcePowerOff: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is followed by a hard power-off without a question') }
            'decline' { $notes.Add('no console to ask at: a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off; the row then fails at its shutdown. A VM whose guest shutdown was refused keeps serving; one whose guest shutdown was accepted may still power off by itself, and its row then reads action needed. -ForcePowerOff allows the hard power-off') }
            'noguide' { $notes.Add('-NoGuide: no question is asked, so a guest shutdown refused, or not done within -ShutdownWaitSeconds, is not followed by a hard power-off; the row then fails at its shutdown. A VM whose guest shutdown was refused keeps serving; one whose guest shutdown was accepted may still power off by itself, and its row then reads action needed. -ForcePowerOff allows the hard power-off') }
        }
        if ($RenameOld) { $notes.Add("-RenameOld: each old VM is renamed to <its name>$OldVmSuffix after its export and stays powered off under this name as the rollback (vCenter privilege: Virtual machine > Edit inventory > Rename); a failed rename stops its row before any downtime; a failed deploy powers the old VM on again and renames it back when its name is free. $(Get-UagInPlaceRollbackText -RenameOld)") }
    }
    return [pscustomobject]@{ Table = @($table); Remarks = @($remarks); TailOrder = $tailText; Warnings = @($warns); Notes = @($notes) }
}

function Write-UagCycleBlockTable {
    # The block table of the plan on the console (Test-UagCycleBlockPlan):
    # one line per block, the About column only when a block has minutes (in
    # place), then the remarks and the order of the chains under it. -Width
    # is for the tests.
    param([Parameter(Mandatory)]$BlockPlan, [int]$Width = 0)
    $rows = @(Get-UagProp $BlockPlan 'Table' | Where-Object { $null -ne $_ })
    $cols = @('Block', 'Pair', 'Rows', 'OutOfService')
    if (@($rows | Where-Object { [string]$_.About }).Count -gt 0) { $cols += 'About' }
    Write-UiTable -Rows $rows -Columns $cols -Headers @{ OutOfService = 'Out of service together' } -Width $Width
    $under = @(@(Get-UagProp $BlockPlan 'Remarks') + @([string](Get-UagProp $BlockPlan 'TailOrder')) | Where-Object { $_ })
    if ($under.Count -gt 0) { Write-UiBlank }
    foreach ($l in $under) { Write-UiText "  $l" }
}

function Get-UagInPlaceRollbackText {
    # The rollback of an in-place replacement in one sentence, for the plan,
    # the run's closing line and the guide: with -RenameOld the replacement
    # may hold the old VM's own name, so it gives the name up first.
    param([switch]$RenameOld)
    if ($RenameOld) { return 'The rollback: power the new VM off, rename it or delete it, rename the old VM back to its own name, power it on.' }
    return 'The rollback: power the new VM off, then the old one on.'
}

function Get-UagCycleOrderValue {
    # The numeric Order of a row, [int]::MaxValue when blank or not a number.
    param([Parameter(Mandatory)]$Row)
    $o = [string](Get-UagProp $Row 'Order'); $t = 0
    if ($o -and [int]::TryParse($o.Trim(), [ref]$t)) { return $t }
    return [int]::MaxValue
}

function Get-UagCycleStepPlan {
    # What happens in every block, for the plan, by path and
    # mode: the steps in their order, the gate between two blocks and what
    # never happens in the run. Pure. Returned as lists, where three
    # sentences stood, so the plan prints one step and one promise per line
    # (Write-UagCycleStepPlan): Steps (objects with Name, Remark and PerRow:
    # $false for the steps of the block, $true for the chain of each row
    # after its child), PerRowLead (how the chains run: 'per row in this
    # console, in Seq', or 'in the order the children finish'), Gate (one
    # sentence) and Never (one text per promise).
    # 0.10.0: with -RenameOld (in place) the steps name the rename between
    # the export and the shutdown, and the never list the guard of the
    # launch, worded as the guard works: a VM the pre-flight named (the VM
    # left by an earlier attempt of the row) is let pass. -Overwrite (in
    # place): the pre-flight named a VM which ovftool --overwrite replaces
    # (-AllowOverwrite, or the VM of an earlier attempt), so the never list
    # promises no deletion but for these.
    # 0.11.7: the guard judges the name in the VM
    # folder the replacement goes to, so its promise names this folder; the
    # VMs replaced are those of the name in the folder of a new VM.
    # -Relaxed (a plan the per-folder rule let through, NameRelaxed): the
    # never list promises the stop after a VM kept outside the folder is
    # found gone (Test-UagKeptVms).
    param([bool]$InPlace, [bool]$Windows, [int]$DrainSeconds, [bool]$ImportAfterDeploy, [int]$CutoverWaitSeconds, [bool]$RetireOld, [bool]$ManualCutover,
          [ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq', [bool]$RenameOld, [string]$OldVmSuffix = '-old', [bool]$Overwrite, [bool]$Relaxed)
    $where = if ($Windows) { 'in its own window' } else { 'in this console' }
    $slot = if ($Windows) { 'a window slot is free' } else { 'the console is free' }
    $order = if ($TailOrder -eq 'Finish') { 'in the order the children finish' } else { 'in Seq' }
    $steps = [System.Collections.Generic.List[object]]::new()
    $add = { param([string]$n, [string]$r, [bool]$perRow) $steps.Add([pscustomobject]@{ Name = $n; Remark = $r; PerRow = $perRow }) }
    $gate = 'Next block only when every row of the block is done; a row stopped for review or needing action stops the run; a failed row stops it unless -ContinueOnError.'
    & $add 'export' 'old, each row' $false
    if ($InPlace) {
        if ($RenameOld) { & $add 'rename' "the old VM to <its name>$OldVmSuffix, through vCenter" $false }
        if ($DrainSeconds -gt 0) { & $add 'quiesce and drain' "$DrainSeconds s" $false }
        & $add 'shutdown' "old, through vCenter, only when $slot for its replacement" $false
        & $add 'uagdeploy child' $where $false
    } else {
        & $add 'uagdeploy child' "$where; the old appliances keep serving until each row's cut-over" $false
    }
    & $add 'verify' '' $true
    if ($ImportAfterDeploy) { & $add 'import' 'the export into the new appliance' $true }
    & $add 'second verification' '' $true
    if ($InPlace) { & $add 'into service' "un-quiesce new, 200 within $CutoverWaitSeconds s" $true }
    elseif ($ManualCutover) { & $add 'cut-over' 'left to the operator (-ManualCutover)' $true }
    else { & $add 'cut-over by quiesce' "new 200, then old 503, $CutoverWaitSeconds s each" $true }
    if ($RetireOld) { & $add 'retirement checklist' '' $true }
    $never = [System.Collections.Generic.List[string]]::new()
    if ($InPlace) {
        $never.Add($(if ($Overwrite) { 'a VM deleted, but for each VM the pre-flight above names as replaced by ovftool --overwrite (a VM of the name in another VM folder is left alone: read from the stock script and the OVF Tool options, not yet proven in the lab)' } else { 'a VM deleted' }))
        $never.Add("an appliance shut down before its export completed or $(if ($Windows) { 'without a window slot' } else { 'before the console is free' }) for its replacement")
        $never.Add('the old VM powered on again while its replacement is powered on or while its child may still run')
        if ($RenameOld) { $never.Add('a child launched while a VM the pre-flight did not name holds the name of its replacement in the VM folder it goes to') }
    } else {
        $never.Add('the old VM powered off or deleted')
        $never.Add('the old appliance quiesced before the new one answers 200')
    }
    if ($Relaxed) { $never.Add('a further launch or shutdown once a VM of the name kept outside the folder of a new VM is found gone, changed or not readable after a child') }
    return [pscustomobject]@{ Steps = @($steps); PerRowLead = "per row in this console, $order"; Gate = $gate; Never = @($never) }
}

function Write-UagCycleStepPlan {
    # The steps, the gate and the never list of the plan on the console
    # (Get-UagCycleStepPlan): the steps numbered, one per line, the name in a
    # left column and its remark beside it; the gate; the never list as
    # bullets.
    param([Parameter(Mandatory)]$StepPlan)
    $steps = @($StepPlan.Steps)
    $block = @($steps | Where-Object { -not $_.PerRow }); $perRow = @($steps | Where-Object { $_.PerRow })
    $nameWidth = 0
    foreach ($st in $steps) { if (([string]$st.Name).Length -gt $nameWidth) { $nameWidth = ([string]$st.Name).Length } }
    Write-UiInfo '  Steps per block:'
    foreach ($l in (Get-UiStepLines -Steps $block -Start 1 -NameWidth $nameWidth -Count $steps.Count)) { Write-UiLine -Color $script:ui.Text -Text $l }
    if ($perRow.Count -gt 0) {
        Write-UiInfo "  Then $($StepPlan.PerRowLead):"
        foreach ($l in (Get-UiStepLines -Steps $perRow -Start ($block.Count + 1) -NameWidth $nameWidth -Count $steps.Count)) { Write-UiLine -Color $script:ui.Text -Text $l }
    }
    Write-UiBlank
    Write-UiText "  $($StepPlan.Gate)"
    Write-UiBlank
    Write-UiInfo '  Never in this run:'
    foreach ($n in @($StepPlan.Never)) { Write-UiText "    - $n" }
}

function Get-UagCycleRowOutcome {
    # Pure: the outcome of a row from its state
    # object, first matching rule wins. done: state done. review: state
    # importedWithDifferences (the resume after the review is the go-ahead).
    # actionNeeded: step deploy failed with child.timedOut; step restore
    # skipped, failed or partial when it is the newest step (a restore left
    # undone: both VMs on, the same-name case, the child still running, a
    # refused power-on, 0.10.1: the VMs of an in-place row not readable in
    # vCenter past its child; partial, 0.10.0: the old VM serves again but keeps
    # the suffixed name of -RenameOld, or a hard power-off was declined while
    # a guest shutdown already accepted may still complete; 0.10.1: an appliance quiesced by the
    # drain and not un-quiesced, or its un-quiesce still pending; failed after the shutdown, 0.10.1:
    # the old VM left off with nothing deployed; an older restore belongs to an earlier
    # attempt the pre-launch 'deploy running' write or a later step
    # superseded); step deploy running (a child in flight the run does not
    # own). failed: state failed otherwise (a restore ok is a plain failure:
    # the old appliance serves again and the resume redeploys; so are a
    # failed rename, a declined hard power-off at the step shutdown and a
    # launch stopped by the guard). notAttempted: step cycle result pending (never
    # launched). open: anything else (pending, exported, deployed, verified,
    # imported). Final outcomes are every outcome but open.
    param($State)
    if ($null -eq $State) { return 'open' }
    $word = [string](Get-UagProp $State 'state')
    if ($word -eq 'done') { return 'done' }
    if ($word -eq 'importedWithDifferences') { return 'review' }
    $steps = Get-UagProp $State 'steps'
    $step = { param([string]$n) if ($null -ne $steps -and $steps.PSObject.Properties[$n]) { return $steps.$n } return $null }
    $at = { param($s) if ($null -eq $s) { return [datetime]::MinValue } return (ConvertTo-UagStateTime -Value (Get-UagProp $s 'at') -Default ([datetime]::MaxValue)) }
    $deploy = & $step 'deploy'
    $child = Get-UagProp $State 'child'
    if ($deploy -and [string](Get-UagProp $deploy 'result') -eq 'failed' -and $child -and (Get-UagProp $child 'timedOut') -eq $true) { return 'actionNeeded' }
    $restore = & $step 'restore'
    if ($restore -and [string](Get-UagProp $restore 'result') -in @('skipped', 'failed', 'partial')) {
        $newest = [datetime]::MinValue
        # 0.10.0: the steps before the child count too, so a restore record of an earlier attempt
        # does not outlive a later rename, shutdown or guard (each writes its own restore after itself).
        # Instants are compared (the hour the clocks go back orders two records right).
        foreach ($n in 'rename', 'shutdown', 'guard', 'deploy', 'verify', 'import', 'verify2', 'cutover') { $s = & $step $n; if ($s) { $x = (& $at $s).ToUniversalTime(); if ($x -gt $newest) { $newest = $x } } }
        if ((& $at $restore).ToUniversalTime() -ge $newest) { return 'actionNeeded' }
    }
    if ($deploy -and [string](Get-UagProp $deploy 'result') -eq 'running') { return 'actionNeeded' }
    if ($word -eq 'failed') { return 'failed' }
    $cycle = & $step 'cycle'
    if ($cycle -and [string](Get-UagProp $cycle 'result') -eq 'pending') { return 'notAttempted' }
    return 'open'
}

function ConvertTo-UagStateTime {
    # A time of a state file as [datetime]: ConvertFrom-Json hands an ISO 8601
    # text back as a DateTime already, a value kept as text is parsed as the
    # round-trip form Write-UagState writes; anything else is -Default.
    param($Value, [datetime]$Default = [datetime]::MinValue)
    if ($Value -is [datetime]) { return $Value }
    $s = [string]$Value
    if (-not $s) { return $Default }
    try { return [datetime]::Parse($s, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind) } catch { return $Default }
}

function Get-UagChildEvidence {
    # Whether a row carries a child in flight or one never judged, in three
    # forms: 1 step deploy 'running' (pid 0 or N); 2 step deploy failed with
    # child.timedOut; 3 a transcript newer than the deploy step, or present
    # with no deploy step (a parent killed before any deploy write). Returns
    # $null, or Form, ProcessId, StartedAt, Dir, SafeVm, Transcript and
    # LaunchIni.
    param([Parameter(Mandatory)]$Plan, $State, [Parameter(Mandatory)][string]$RunDir)
    $dir = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value $Plan.Name)
    $safeVm = ConvertTo-UagFileToken -Value $Plan.VmName
    $transcript = Join-Path $dir "$safeVm.transcript.txt"
    $deploy = $null; $child = $null
    if ($null -ne $State) {
        $steps = Get-UagProp $State 'steps'
        if ($null -ne $steps -and $steps.PSObject.Properties['deploy']) { $deploy = $steps.deploy }
        $child = Get-UagProp $State 'child'
    }
    $form = 0
    $result = if ($deploy) { [string](Get-UagProp $deploy 'result') } else { '' }
    if ($result -eq 'running') { $form = 1 }
    elseif ($result -eq 'failed' -and $child -and (Get-UagProp $child 'timedOut') -eq $true) { $form = 2 }
    elseif (Test-Path -LiteralPath $transcript -PathType Leaf) {
        if (-not $deploy) { $form = 3 }
        elseif ($result -ne 'ok') {
            # Never for a deploy step holding the verdict ok. A
            # launch writes 'deploy running' first (form 1), so a child after an ok verdict cannot
            # exist; a transcript only touched later (saved from an editor, a run folder copied
            # without its file times, a file server whose clock is ahead) had the row judged again,
            # its deploy record rewritten, and its verification and its import run a second time.
            $at = ConvertTo-UagStateTime -Value (Get-UagProp $deploy 'at') -Default ([datetime]::MinValue)
            if ((Get-Item -LiteralPath $transcript).LastWriteTimeUtc -gt $at.ToUniversalTime()) { $form = 3 }
        }
    }
    if ($form -eq 0) { return $null }
    $procId = 0; $startedAt = $null
    # The launch copy: the path the launch recorded (0.10.1: a private folder under the system's
    # temporary folder when the run folder could not be restricted), else the row's deploy folder.
    $launchIni = Join-Path $dir "$safeVm.launch.ini"
    if ($child) {
        $procId = [int](Get-UagProp $child 'pid'); $startedAt = Get-UagProp $child 'startedAt'
        if ([string](Get-UagProp $child 'launchIni')) { $launchIni = [string](Get-UagProp $child 'launchIni') }
    }
    return [pscustomobject]@{ Form = $form; ProcessId = $procId; StartedAt = $startedAt; Dir = $dir; SafeVm = $safeVm; Transcript = $transcript; LaunchIni = $launchIni }
}

function Test-UagChildProcessAlive {
    # Whether the pid of a child record is still the child: a pwsh process
    # whose start time lies within 60 s of the recorded start (pid 0 counts as
    # gone; a start time this process may not read counts as alive, the
    # cautious reading).
    param([int]$ProcessId, $StartedAt)
    if ($ProcessId -le 0) { return $false }
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if ([string]$p.ProcessName -notlike 'pwsh*') { return $false }
    $s = ConvertTo-UagStateTime -Value $StartedAt -Default ([datetime]::MinValue)
    if ($s -ne [datetime]::MinValue) {
        try { if ([math]::Abs(($p.StartTime - $s).TotalSeconds) -gt 60) { return $false } } catch { return $true }
    }
    return $true
}

function Test-UagTranscriptOpen {
    # Whether a child's transcript is still being written: present, without
    # the transcript end marker Stop-Transcript writes ('PowerShell transcript
    # end' on a line of its own) and written within the last
    # $script:UagTranscriptOpenMinutes (a killed child never writes the marker,
    # so age ends the wait). Returns Open and AgeSeconds.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [pscustomobject]@{ Open = $false; AgeSeconds = -1 } }
    $item = Get-Item -LiteralPath $Path
    $age = [int][math]::Max(0, ((Get-Date).ToUniversalTime() - $item.LastWriteTime.ToUniversalTime()).TotalSeconds)
    $text = ''
    try { $text = [IO.File]::ReadAllText($Path) } catch { $text = '' }
    $ended = ($text -match '(?m)^(Windows )?PowerShell transcript end\s*$')
    return [pscustomobject]@{ Open = (-not $ended -and $age -lt ($script:UagTranscriptOpenMinutes * 60)); AgeSeconds = $age }
}

function Resolve-UagInterruptedChild {
    # A resumed row with child evidence (Get-UagChildEvidence) before any
    # other work of its block. 1. Another machine (the manifest host differs
    # from this one, all three forms): the row is left alone, no power change,
    # no state write; a pid means something on its own machine only, and a
    # wrong 'pid gone' would power the old VM on against a replacement still
    # uploading. 2. The pid alive: left alone the same way.
    # 3. The pid gone: the launch copy deleted, the transcript judged with
    # Get-UagChildVerdict -ExitUnknown (the anchored success line
    # alone decides), then the VM half: with a vCenter session the hits under
    # Plan.VmName are filtered by id (the old VM's own id is the
    # same-name case, not the replacement) and the row is deployed only when
    # the line is present and the replacement is POWERED_ON; otherwise failed,
    # and in place the restore runs (the replacement absent or off powers the
    # old VM on again; on without the line leaves both to the operator).
    # Without a session (side by side, -NoVCenterCheck) the transcript alone
    # decides and nothing is restored. A row judged failed here stays failed
    # for this run: the failure predates the run and the operator reads the
    # transcript before another shutdown; the next -Resume redeploys it.
    # Returns Outcome (ready, failed or actionNeeded) and Rows.
    #
    # 0.10.1: -DeferDrainRestore goes to the
    # restore, so the block loop powers every interrupted member's old VM on
    # before it waits for any admin API (its queue, after the members'
    # standing).
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][hashtable]$Context, $State, [Parameter(Mandatory)]$Evidence, [switch]$DeferDrainRestore)
    $rows = [System.Collections.Generic.List[object]]::new()
    $runDir = $Context.RunDir; $row = $Plan.Row; $name = $Plan.Name
    $lead = Get-UagCycleLead -Plan $Plan -Context $Context
    if (-not $lead) { $lead = $name }
    $inPlace = ($Context.ContainsKey('InPlace') -and [bool]$Context.InPlace)
    $here = [Environment]::MachineName
    $there = if ($Context.ContainsKey('ManifestHost')) { [string]$Context.ManifestHost } else { '' }
    if ($there -and $there -ne $here) {
        $why = "its child was started on $there; this machine cannot see whether it still runs; resume on $there once its window has ended"
        Write-UiWarn "  ${lead}: [action needed] $why"
        Write-UagRunLog -RunDir $runDir -Text "cycle $name interrupted-child action-needed $why"
        return [pscustomobject]@{ Outcome = 'actionNeeded'; Rows = @() }
    }
    if (Test-UagChildProcessAlive -ProcessId $Evidence.ProcessId -StartedAt $Evidence.StartedAt) {
        $why = "the child (pid $($Evidence.ProcessId)) still runs; resume when its window has ended"
        Write-UiWarn "  ${lead}: [action needed] $why"
        Write-UagRunLog -RunDir $runDir -Text "cycle $name interrupted-child action-needed $why"
        return [pscustomobject]@{ Outcome = 'actionNeeded'; Rows = @() }
    }
    # pid 0 (the parent was stopped between the launch and the pid write, or a
    # console child): no process to ask, so the transcript answers. One still
    # being written (no transcript end marker, written within the last
    # $script:UagTranscriptOpenMinutes) belongs to a child which may still run:
    # left alone, no power change, the launch copy kept (the child may not have
    # read the INI yet). Older, or ended by the marker, it is judged below.
    if ($Evidence.ProcessId -le 0) {
        $open = Test-UagTranscriptOpen -Path $Evidence.Transcript
        if ($open.Open) {
            $why = "a child may still run (pid unknown: the run was stopped before it recorded the pid); its transcript was written $($open.AgeSeconds) s ago and has no end marker; resume once its window has ended (after $script:UagTranscriptOpenMinutes min without a write the transcript is judged)"
            Write-UiWarn "  ${lead}: [action needed] $why"
            Write-UagRunLog -RunDir $runDir -Text "cycle $name interrupted-child action-needed $why"
            return [pscustomobject]@{ Outcome = 'actionNeeded'; Rows = @() }
        }
    }
    # The pid is gone: the launch copy goes first (the vCenter password's time on disk ends here).
    Remove-UagLaunchIni -Path ([string]$Evidence.LaunchIni)
    Remove-UagLaunchIni -Path (Join-Path $Evidence.Dir "$($Evidence.SafeVm).launch.ini")
    Write-UiText "  ${lead}: the child (pid $($Evidence.ProcessId)) of an interrupted run has ended; judging its transcript"
    $v = Get-UagChildVerdict -ExitUnknown -TranscriptPath $Evidence.Transcript -VmName $Plan.VmName -DeployDir $Context.DeployDir -RunDir $Evidence.Dir -SafeVm $Evidence.SafeVm
    $files = @(@($Evidence.Transcript, $v.OvfToolLog) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
    $cfg = if ($v.CfgNote) { ". $($v.CfgNote)" } else { '' }
    $replState = 'not checked (no vCenter session)'; $ok = [bool]$v.Ok; $why = [string]$v.Why; $replWhere = ''
    # 0.11.6: with -NoVCenterCheck the script makes no vCenter call
    # of its own, whatever credential the process holds (one given for the launch copies of the
    # children still to run): the transcript alone decides, as the header above says. Before,
    # one state file was judged two ways, by whether a credential happened to be there, and a
    # vCenter not reachable from this computer failed a row whose child had deployed.
    $noVcCalls = [bool]$Context['NoVCenterCheck']
    if ($noVcCalls) { $replState = 'not checked (-NoVCenterCheck)' }
    if (-not $noVcCalls -and (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) {
        $vc = $null
        try {
            $vc = Open-UagVCenterForPlan -Plan $Plan -Credential $Context['VcCred']
            $oldId = ''
            if ($null -ne $State -and $State.PSObject.Properties['oldVm'] -and $State.oldVm) { $oldId = [string](Get-UagProp $State.oldVm 'id') }
            # 0.11.7: the replacement told apart by its id (Find-UagPlanVm, the
            # record nameSeen of the launch); in doubt the rule of 0.11.6 (the first VM of the name).
            $pv = Find-UagPlanVm -Plan $Plan -State $State -Vc $vc -AllowOverwrite:([bool]$Context['AllowOverwrite'])
            $repl = @(if ($null -ne $pv.Vm) { $pv.Vm } elseif ($pv.Doubt) { @($pv.Candidates | Where-Object { -not $oldId -or [string]$_.vm -ne $oldId }) })
            $replState = if ($repl.Count -gt 0) { [string]$repl[0].power_state } else { 'absent' }
            $seenAt = Get-UagNameSeenRecord -State $State -Plan $Plan
            if ($null -ne $seenAt -and [string]$seenAt.Where) { $replWhere = " (it goes to $($seenAt.Where))" }
        } catch {
            $replState = "unknown ($($_.Exception.Message))"
        } finally { if ($vc) { Close-UagVCenterSession -VcHost $vc.VcHost -Port $vc.Port -Token $vc.Token } }
        if ($ok -and $replState -ne 'POWERED_ON') { $ok = $false; $why = "the success line is present but the replacement '$($Plan.VmName)'$replWhere is $replState in vCenter" }
    }
    # The judged child record: pid and start kept, timedOut cleared, so the row reads deployed or
    # plain failed afterwards (a kept timedOut would read action-needed and be judged again on
    # every resume, never redeployed).
    $judged = @{ child = @{ pid = [int]$Evidence.ProcessId; startedAt = [string]$Evidence.StartedAt; timedOut = $false } }
    # 0.11.6: the VM name the launch recorded is kept; a record of an earlier version has none.
    $launchedVm = [string](Get-UagProp (Get-UagProp $State 'child') 'vmName')
    if ($launchedVm) { $judged.child['vmName'] = $launchedVm }
    if ($ok) {
        $dt = "judged from the transcript after an interrupted run; exit code unknown (the window closed before the parent read it); the replacement is $replState$cfg"
        $null = Write-UagState -RunDir $runDir -Row $row -State 'deployed' -Step 'deploy' -Result 'ok' -Detail $dt -Files $files -Extra $judged
        Write-UagRunLog -RunDir $runDir -Text "deploy $name OvfDeployed vm=$($Plan.VmName) judged after an interrupted run"
        $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'ok' -Files $files -Detail $dt))
        Write-UiOk "  ${lead}: [OvfDeployed] $($Plan.VmName) (judged from the transcript after an interrupted run)"
        # 0.11.7: the VMs kept outside the folder, read by their ids once the child has ended.
        $kr = Test-UagKeptVms -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name)
        if ($null -ne $kr) { $rows.Add($kr) }
        return [pscustomobject]@{ Outcome = 'ready'; Rows = @($rows) }
    }
    $why2 = "$why (judged after an interrupted run). Transcript: $($Evidence.Transcript)$cfg"
    Write-ErrorEntry -Message "  ${lead}: [FAILED] $($Plan.VmName): $why2" -Stage 'child'
    $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $why2 -Files $files -ErrorText $why2 -Extra $judged
    Write-UagRunLog -RunDir $runDir -Text "deploy $name FAILED $why2"
    $rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Files $files -Detail $why2))
    # 0.11.7: the VMs kept outside the folder, read by their ids once the child has ended.
    $kr = Test-UagKeptVms -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name)
    if ($null -ne $kr) { $rows.Add($kr) }
    if ($inPlace -and (Test-UagVcCredential -Plan $Plan -Default $Context['VcCred'])) {
        foreach ($r in (Invoke-UagInPlaceRestore -Plan $Plan -Context $Context -State (Get-UagState -RunDir $runDir -Name $name) -DeferDrainRestore:$DeferDrainRestore)) { $rows.Add($r) }
    }
    return [pscustomobject]@{ Outcome = (Get-UagCycleRowOutcome -State (Get-UagState -RunDir $runDir -Name $name)); Rows = @($rows) }
}

function Add-UagCycleReady {
    # A member joins the ready list: by Seq (the default tail order), or at the
    # end in the order the children were collected (-TailOrder Finish).
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Plan)
    $State.Ready.Add($Plan)
    if ($State.TailOrder -ne 'Finish') {
        $sorted = @($State.Ready | Sort-Object { [int]$_.Seq })
        $State.Ready.Clear(); foreach ($p in $sorted) { $State.Ready.Add($p) }
    }
}

function Get-UagCycleEligibleTail {
    # The ready member whose chain may run now: in Seq, the smallest Seq in
    # ready when every member of the block with a smaller Seq is final; with
    # -TailOrder Finish, the first collected. $null when none.
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State.Ready.Count -eq 0) { return $null }
    if ($State.TailOrder -eq 'Finish') { return $State.Ready[0] }
    $first = $State.Ready[0]
    foreach ($m in $State.Block.Members) {
        if ([int]$m.Seq -lt [int]$first.Seq -and $State.Outcomes[[string]$m.Name] -eq 'open') { return $null }
    }
    return $first
}

function Resolve-UagCycleOutcome {
    # A member's outcome from its state file at the end of a stage; 'open'
    # cannot stand once the member has left the lists, so it reads failed.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Plan)
    $o = Get-UagCycleRowOutcome -State (Get-UagState -RunDir $State.Context.RunDir -Name $Plan.Name)
    if ($o -eq 'open') { $o = 'failed' }
    $State.Outcomes[[string]$Plan.Name] = $o
    return $o
}

function Invoke-UagCycleStage {
    # One blocking stage of a member with the between-polls hook set while
    # children of the block run in separate windows, cleared in
    # a finally.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$Stage)
    $hooked = ($State.Running.Count -gt 0)
    try {
        if ($hooked) { $script:UagCycleBlockState = $State; $script:UagBetweenPolls = { Invoke-UagChildCollect -State $script:UagCycleBlockState -FromHook } }
        foreach ($r in @(Invoke-UagCycleRow -Plan $Plan -Context $State.Context -Resuming $State.Resuming -Stage $Stage)) { $State.Rows.Add($r) }
    } finally {
        $script:UagBetweenPolls = $null; $script:UagCycleBlockState = $null
    }
}

function Invoke-UagCycleTopUp {
    # The top-up of one queued member: the shutdown stage (in place: the old
    # appliance through vCenter, only now, when a slot is free for its
    # replacement; side by side: the address rule), then the child. Windows
    # path: the pre-launch 'deploy running' write with pid 0 (a parent killed
    # around the launch leaves a row the resume recognizes),
    # Start-UagChildWindow, the write with the pid, the job in the running
    # list. Console path: the same write, Invoke-UagDeployChild blocking with
    # the output relay, Save-UagChildRecord, the verdict line and, failed in
    # place, the restore at once. A launch failure fails the row and restores
    # in place.
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Plan)
    $ctx = $State.Context; $runDir = $ctx.RunDir; $name = $Plan.Name; $row = $Plan.Row
    $lead = Get-UagCycleLead -Plan $Plan -Context $ctx
    # The stage's own rows judge it: a failed shutdown (in place) or a failed
    # address rule (side by side) ends the member here. The side-by-side rule
    # writes nothing when it passes, so a member failed in an earlier run (its
    # state still 'failed') goes on to the launch, whose pre-launch write sets
    # the state to exported again. Only this member's rows count: the hook
    # may add a sibling's verdict and restore rows during the stage.
    # 0.10.4: the passwords of a deployment first, BEFORE anything is shut down. A process which
    # asked for none (no deployment was left when it started, Get-UagCredentialNeeds) never
    # launches a child: the row fails with nothing changed, and the next resume asks for them.
    $gap = Get-UagChildSecretGap -Plan $Plan -Context $ctx
    if ($gap) {
        Write-ErrorEntry -Message "    [FAILED] $($Plan.VmName): $gap" -Stage 'deploy'
        $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $gap -ErrorText $gap
        Write-UagRunLog -RunDir $runDir -Text "cycle $name deploy FAILED (no passwords in this process) $gap"
        $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $gap))
        $null = Resolve-UagCycleOutcome -State $State -Plan $Plan
        return
    }
    # 0.11.7: a VM kept outside the folder of an earlier
    # new VM is gone after its child: no later launch and no later shutdown in this run. The member is
    # marked not attempted before its Shutdown stage, so nothing of it is shut down.
    if ($script:UagLaunchStop) {
        $dt = "not launched: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child, so no further launch or shutdown takes place in this run; the appliance keeps serving; -Resume launches it"
        $null = Write-UagState -RunDir $runDir -Row $row -Step 'cycle' -Result 'pending' -Detail $dt
        Write-UagRunLog -RunDir $runDir -Text "cycle $name not-attempted $dt"
        $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step 'cycle' -Result 'notAttempted' -Detail $dt))
        Write-UiNote "  ${lead}: $dt"
        $null = Resolve-UagCycleOutcome -State $State -Plan $Plan
        return
    }
    $before = $State.Rows.Count
    Invoke-UagCycleStage -State $State -Plan $Plan -Stage 'Shutdown'
    $failedNow = @($State.Rows | Select-Object -Skip $before | Where-Object { [string]$_.Name -eq $name -and [string]$_.Result -eq 'failed' }).Count -gt 0
    $st = Get-UagState -RunDir $runDir -Name $name
    $shutdownOk = (-not $State.InPlace) -or ($st.steps.PSObject.Properties['shutdown'] -and [string]$st.steps.shutdown.result -eq 'ok')
    if ($failedNow) { $null = Resolve-UagCycleOutcome -State $State -Plan $Plan; return }
    # 0.11.7: the stop of the check after a child, set by the hook while this
    # member's Shutdown stage ran (a sibling's child collected during the drain, the guest shutdown
    # wait or the address probes), is honored like a sibling's timeout: nothing is launched, and an
    # old VM this stage shut down is powered on again.
    if ($State.LaunchesStopped -or $script:UagLaunchStop) {
        # A sibling's child timed out while this member's shutdown stage ran (the hook collected
        # it during the drain, the guest shutdown wait or the address probes): no further launch
        # in this block, so the appliance just shut down is powered on again (in
        # place; the replacement is absent; -NotLaunched, 0.10.1) and the member is marked not
        # attempted. A stop seen at the end of the drain (0.10.1) left the VM running: the step
        # shutdown reads skipped and nothing is powered.
        $oldName = Get-UagOldVmName -Row $row
        $wasOff = $State.InPlace -and $shutdownOk
        # 0.10.1: the un-quiesce of a drained appliance waits in the queue of the block loop.
        if ($wasOff) { Invoke-UagCycleMemberRestore -State $State -Plan $Plan -NotLaunched }
        # 0.11.7: the text follows what the restore did.
        # The step restore reads ok or partial when the old VM runs again; any other result left it
        # off, and the step restore of the row says why.
        $restored = [string](Get-UagProp (Get-UagProp (Get-UagProp (Get-UagState -RunDir $runDir -Name $name) 'steps') 'restore') 'result')
        $back = if ($wasOff -and $restored -in @('ok', 'partial')) { 'the old VM is powered on again' }
                elseif ($wasOff) { 'the old VM was NOT powered on again (the step restore of this row says why)' }
                elseif ($State.InPlace) { 'the old VM was not shut down' } else { 'the appliance keeps serving' }
        $dt = if ($State.LaunchesStopped) { "not launched: $($State.StoppedBy)'s child timed out during the shutdown of '$oldName'; $back; -Resume launches it" }
              else { "not launched: a VM kept outside the folder of an earlier new VM is gone, changed or not readable after its child (found during the shutdown of '$oldName'), so no further launch or shutdown takes place in this run; $back; -Resume launches it" }
        $null = Write-UagState -RunDir $runDir -Row $row -Step 'cycle' -Result 'pending' -Detail $dt
        Write-UagRunLog -RunDir $runDir -Text "cycle $name not-attempted $dt"
        $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step 'cycle' -Result 'notAttempted' -Detail $dt))
        Write-UiNote "  ${lead}: $dt"
        $null = Resolve-UagCycleOutcome -State $State -Plan $Plan
        return
    }
    if (-not $shutdownOk) { $null = Resolve-UagCycleOutcome -State $State -Plan $Plan; return }
    $dir = Join-Path (Join-Path $runDir 'deploy') (ConvertTo-UagFileToken -Value $name)
    $null = [IO.Directory]::CreateDirectory($dir)
    $startedAt = (Get-Date).ToString('o')
    $prompts = @($Plan.Prompts | Where-Object { $_ })
    $promptNote = if ($prompts.Count -gt 0) { "; answer its prompts there: $($prompts -join '; ')" } else { '' }
    # 0.10.3: a child about to run makes a new VM; the records of the VM before it are marked first,
    # with no clock involved (Close-UagReplacementRecords).
    $null = Close-UagReplacementRecords -RunDir $runDir -Row $row -Why 'a child was launched again'
    $launchFailed = {
        param($err)
        $why = "$(Get-UagLaunchNotStartedLead): $($err.Exception.Message)"
        Write-ErrorEntry -Message "  ${lead}: [FAILED] could not start $($Plan.VmName): $($err.Exception.Message)" -Stage 'launch' -Record $err
        # The child record written before this launch is marked: it describes no child.
        $null = Write-UagState -RunDir $runDir -Row $row -State 'failed' -Step 'deploy' -Result 'failed' -Detail $why -ErrorText $why -Extra (Get-UagChildNotStartedExtra -RunDir $runDir -Name ([string]$name))
        Write-UagRunLog -RunDir $runDir -Text "deploy $name FAILED $why"
        $State.Rows.Add((Get-UagResultRow -Plan $Plan -Step 'deploy' -Result 'failed' -Detail $why))
        if ($State.InPlace) { Invoke-UagCycleMemberRestore -State $State -Plan $Plan }
        $null = Resolve-UagCycleOutcome -State $State -Plan $Plan
    }
    if ($State.Windows) {
        $null = Write-UagState -RunDir $runDir -Row $row -State 'exported' -Step 'deploy' -Result 'running' -Detail 'launch pending' -Extra @{ child = @{ pid = 0; startedAt = $startedAt; timedOut = $false; vmName = [string]$Plan.VmName } }
        $job = $null
        try {
            $title = Get-UagChildWindowTitle -Plan $Plan
            $job = Start-UagChildWindow -Plan $Plan -Context $ctx -WindowTitle $title
        } catch { & $launchFailed $_; return }
        $procId = [int]$job.Proc.Id
        $null = Write-UagState -RunDir $runDir -Row $row -State 'exported' -Step 'deploy' -Result 'running' -Detail "pid $procId started $(Get-Date -Format s)" -Extra @{ child = @{ pid = $procId; startedAt = $startedAt; timedOut = $false; launchIni = [string](Get-UagProp $job 'LaunchIni'); vmName = [string]$Plan.VmName } }
        $State.Running.Add($job)
        Write-UiStepHead -Lead $lead -Step 'deploy'
        Write-UiText "    $($Plan.VmName) started in its own window (pid $procId)$promptNote"
        Write-UagRunLog -RunDir $runDir -Text "deploy $name START window pid=$procId"
        return
    }
    $null = Write-UagState -RunDir $runDir -Row $row -State 'exported' -Step 'deploy' -Result 'running' -Detail "console child started $(Get-Date -Format s)" -Extra @{ child = @{ pid = 0; startedAt = $startedAt; timedOut = $false; vmName = [string]$Plan.VmName } }
    Write-UiStepHead -Lead $lead -Step 'deploy'
    Write-UiText "    $($Plan.VmName) in this console (uagdeploy.ps1 from $($ctx.DeployDir))$(if ($prompts.Count -gt 0) { "; answer its prompts here: $($prompts -join '; ')" })"
    Write-UagRunLog -RunDir $runDir -Text "deploy $name START console"
    $rec = $null
    try { $rec = Invoke-UagDeployChild -Plan $Plan -Context $ctx -Dir $dir } catch { & $launchFailed $_; return }
    $null = Save-UagChildRecord -Plan $Plan -Record $rec -RunDir $runDir -Rows $State.Rows -Extra @{}
    if ($rec.CfgNote) { Write-UiNote "    $($rec.CfgNote)" }
    # 0.11.7: the VMs kept outside the folder, read by their ids after the verdict, whatever it says,
    # and before the restore. 0.11.7: under the verdict line of its row.
    if ($rec.Ok) { Write-UiOk "  ${lead}: [OvfDeployed] $($Plan.VmName) ($($rec.Minutes) min)" }
    else { Write-ErrorEntry -Message "  ${lead}: [FAILED] $($Plan.VmName): $($rec.Why)" -Stage 'child' }
    $kr = Test-UagKeptVms -Plan $Plan -Context $ctx -State (Get-UagState -RunDir $runDir -Name $name)
    if ($null -ne $kr) { $State.Rows.Add($kr) }
    if ($rec.Ok) {
        Add-UagCycleReady -State $State -Plan $Plan
        return
    }
    # The console path: the block loop runs the queue right after this top-up (one slot, one row).
    if ($State.InPlace) { Invoke-UagCycleMemberRestore -State $State -Plan $Plan }
    $null = Resolve-UagCycleOutcome -State $State -Plan $Plan
}

function Invoke-UagChildCollect {
    # The collect of the block loop and the body of the between-polls hook:
    # the running list walked in Seq order; every job whose process has exited
    # at this walk is received (launch copy deleted, verdict, Minutes from the
    # exit time), saved (state, result row, run.log), announced with the
    # '[pos/total] Name' lead and, ok, joins the ready list; failed in place,
    # its old VM is restored at once (the process has exited). A job older
    # than -ChildTimeoutMinutes is marked timed out: state failed with
    # child.timedOut, the restore skipped (the child may still upload), the
    # process left running and named, no further launch in this block and
    # every queued member marked not attempted at once, so the tails of the
    # running members still run and the block ends. Never a launch, never a
    # shutdown, never the current tail. Re-entrancy safe: the hook is cleared
    # for its own duration and restored. -FromHook (0.10.1: the call of the
    # between-polls hook, inside another row's chain): a restore needing the
    # un-quiesce of a drained appliance leaves it pending
    # (Invoke-UagInPlaceRestore -DeferDrainRestore) and the member joins
    # State.DrainPending, completed by the block loop at its next safe point
    # (Invoke-UagDrainRestoreQueue). The call of the block loop defers the
    # same way (Invoke-UagCycleMemberRestore) and runs the queue itself at the
    # end of its pass: two children failing together have both old VMs powered
    # on before any wait for an admin API.
    param([Parameter(Mandatory)][hashtable]$State, [switch]$FromHook)
    if (-not $State.ContainsKey('DrainPending') -or $null -eq $State.DrainPending) { $State['DrainPending'] = [System.Collections.Generic.List[object]]::new() }
    $saved = $script:UagBetweenPolls
    $script:UagBetweenPolls = $null
    try {
        $ctx = $State.Context; $runDir = $ctx.RunDir
        $tmo = [int]$ctx.ChildTimeoutMinutes
        foreach ($job in @($State.Running)) {
            $plan = $job.Plan; $name = $plan.Name
            $lead = Get-UagCycleLead -Plan $plan -Context $ctx
            if (-not $job.Proc.HasExited) {
                $to = Test-UagChildTimedOut -Job $job -TimeoutMinutes $tmo
                if (-not $to) { continue }
                $job.TimedOut = $true
                $null = $State.Running.Remove($job); $State.TimedOut.Add($job)
                $minutes = [math]::Round(((Get-Date).ToUniversalTime() - $job.Started.ToUniversalTime()).TotalMinutes, 1)
                $rec = [pscustomobject]@{ Plan = $plan; Ok = $false; Why = "still running after $tmo min (pid $($job.Proc.Id)); left running. Transcript: $($job.Transcript)"; Transcript = $job.Transcript
                                          OvfToolLog = ''; CfgNote = ''; Minutes = $minutes; TimedOut = $true; ExitCode = $null }
                $null = Save-UagChildRecord -Plan $plan -Record $rec -RunDir $runDir -Rows $State.Rows -Extra @{}
                Write-ErrorEntry -Message "  ${lead}: [TimedOut] $($plan.VmName) still running after $tmo min (pid $($job.Proc.Id)); left running; no further launch in this block" -Stage 'child'
                if ($State.InPlace) { foreach ($r in (Invoke-UagInPlaceRestore -Plan $plan -Context $ctx -State (Get-UagState -RunDir $runDir -Name $name) -ChildRunning)) { $State.Rows.Add($r) } }
                $null = Resolve-UagCycleOutcome -State $State -Plan $plan
                $State.LaunchesStopped = $true; $State.StoppedBy = [string]$name
                foreach ($q in @($State.Queue)) {
                    $dt = "not launched: $name's child timed out; the appliance keeps serving; -Resume launches it"
                    $null = Write-UagState -RunDir $runDir -Row $q.Row -Step 'cycle' -Result 'pending' -Detail $dt
                    Write-UagRunLog -RunDir $runDir -Text "cycle $($q.Name) not-attempted $dt"
                    $State.Rows.Add((Get-UagResultRow -Plan $q -Step 'cycle' -Result 'notAttempted' -Detail $dt))
                    Write-UiNote "  $(Get-UagCycleLead -Plan $q -Context $ctx): $dt"
                    $State.Outcomes[[string]$q.Name] = 'notAttempted'
                }
                $State.Queue.Clear()
                continue
            }
            $rec = Receive-UagChildJob -Job $job -Context $ctx
            $null = $State.Running.Remove($job)
            $null = Save-UagChildRecord -Plan $plan -Record $rec -RunDir $runDir -Rows $State.Rows -Extra @{}
            if ($rec.CfgNote) { Write-UiNote "    $($rec.CfgNote)" }
            if ($rec.Ok) { Write-UiOk "  ${lead}: [OvfDeployed] $($plan.VmName) ($($rec.Minutes) min)" }
            else {
                Write-ErrorEntry -Message "  ${lead}: [FAILED] $($plan.VmName): $($rec.Why)" -Stage 'child'
                # 0.10.3: the window is gone; what its transcript says about the failure.
                Write-UagTranscriptExcerpt -Path ([string](Get-UagProp $rec 'Transcript')) -RunDir $runDir
            }
            # 0.11.7: the VMs kept outside the folder, read by their ids after the verdict, whatever it says,
            # and before the restore. 0.11.7: under the verdict lines of its row.
            $kr = Test-UagKeptVms -Plan $plan -Context $ctx -State (Get-UagState -RunDir $runDir -Name $name)
            if ($null -ne $kr) { $State.Rows.Add($kr) }
            if ($rec.Ok) {
                Add-UagCycleReady -State $State -Plan $plan
                continue
            }
            if ($State.InPlace) { Invoke-UagCycleMemberRestore -State $State -Plan $plan }
            $null = Resolve-UagCycleOutcome -State $State -Plan $plan
        }
    } finally {
        $script:UagBetweenPolls = $saved
    }
    # 0.10.1: the call of the block loop runs the queue right after
    # the pass, once every old VM of the pass is powered on; the hook's call leaves it to the loop.
    if (-not $FromHook) { Invoke-UagDrainRestoreQueue -State $State }
}

function Complete-UagCycleChildren {
    # The finally of the block loop: the child environment cleared; a
    # timed-out child whose process has ended by now is judged again (its
    # transcript and package log scrubbed, the .cfg deleted) and its deploy
    # step's detail extended, the row staying action-needed (a success line
    # found here is not a deployment: -Resume judges the transcript with the
    # VM's power state); a child still running is named with the files to
    # scrub by hand (no scrub of a log the running package still rewrites). A
    # child still in the running list (the loop ended through an exception or
    # Ctrl+C) is named the same way, its launch copy kept while the pid is
    # alive (the child may not have read the INI yet; -Resume deletes it once
    # the pid is gone) and its row left as 'deploy running', which the resume
    # judges.
    param([Parameter(Mandatory)][hashtable]$State)
    Clear-UagChildEnvironment
    $ctx = $State.Context; $runDir = $ctx.RunDir
    foreach ($job in @($State.Running)) {
        Write-UagLiveChildWarning -Job $job -Context $ctx -ResumeJudges
        Write-UagRunLog -RunDir $runDir -Text "deploy $($job.Plan.Name) still running pid=$($job.Proc.Id) when the block loop ended$(if ($job.LaunchIni) { "; launch copy kept: $($job.LaunchIni)" })"
    }
    foreach ($job in @($State.TimedOut)) {
        $plan = $job.Plan
        $launchIni = [string](Get-UagProp $job 'LaunchIni')
        if ($launchIni -and (Test-Path -LiteralPath $launchIni -PathType Leaf)) { Remove-Item -LiteralPath $launchIni -Force -ErrorAction SilentlyContinue }
        if ($job.Proc.HasExited) {
            $v = Get-UagChildVerdict -ExitCode ([int]$job.Proc.ExitCode) -TranscriptPath $job.Transcript -VmName $plan.VmName -DeployDir $ctx.DeployDir -RunDir $job.Dir -SafeVm $job.SafeVm
            $st = Get-UagState -RunDir $runDir -Name $plan.Name
            $old = if ($st -and $st.steps.PSObject.Properties['deploy']) { [string]$st.steps.deploy.detail } else { '' }
            $ext = "$old. Ended after the timeout: $(if ($v.Ok) { 'success line present' } else { $v.Why }); transcript and ovftool log scrubbed$(if ($v.CfgNote) { '; ' + $v.CfgNote }). The row stays action-needed: -Resume judges the transcript with the VM's power state"
            $null = Write-UagState -RunDir $runDir -Row $plan.Row -Step 'deploy' -Result 'failed' -Detail $ext -Files @(@($job.Transcript, $v.OvfToolLog) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
            Write-UagRunLog -RunDir $runDir -Text "deploy $($plan.Name) ended after the timeout: $(if ($v.Ok) { 'success line present' } else { $v.Why })"
            Write-UiNote "  $(Get-UagCycleLead -Plan $plan -Context $ctx): the timed-out child has ended ($(if ($v.Ok) { 'success line present' } else { $v.Why })); its files are scrubbed; -Resume judges the row"
            # 0.11.7: its process has ended, so the VMs kept outside its folder are read now.
            $kr = Test-UagKeptVms -Plan $plan -Context $ctx -State (Get-UagState -RunDir $runDir -Name $plan.Name)
            if ($null -ne $kr) { $State.Rows.Add($kr) }
        } else {
            Write-UagLiveChildWarning -Job $job -Context $ctx -ResumeJudges
            # 0.11.7: still running, it may still upload: its kept VMs are not read,
            # and the step untouched skipped keeps every later process of the run on the whole vCenter.
            $kr = Test-UagKeptVms -Plan $plan -Context $ctx -State (Get-UagState -RunDir $runDir -Name $plan.Name) -ChildRunning
            if ($null -ne $kr) { $State.Rows.Add($kr) }
        }
    }
}

function Invoke-UagCycleBlock {
    # One block, one code path for both children (the console path is the same loop with one slot and the in-console child
    # in place of the window). 1. Header; each member's outcome from its state
    # file: done members print one line and leave with a 'cycle skipped' row
    # (a block of done members only prints one line and is skipped; one whose
    # members were all left action-needed or judged failed still prints its
    # summary and END line, which the gate reads); a 'cycle pending' marker
    # is rewritten to 'attempted'; members with child
    # evidence go through Resolve-UagInterruptedChild; the others enter the
    # exports, the queue (export ok) or the ready list (deploy ok) by their
    # step results, so a row whose earlier verification failed, stopped for
    # review or failed is worked on again. 2. Phase A: the exports in Seq in
    # this console (an export costs seconds and a runspace cannot renew a SAML
    # cookie). 3. Phase B: top-up (shutdown just in time, then the child),
    # collect, one tail at a time in strict Seq (or -TailOrder Finish) with
    # the hook set, the status line and a 5 s sleep otherwise; a timeout stops
    # further launches. 4. The summary and the outcomes. Returns Rows,
    # Outcomes (Name -> outcome) and Minutes.
    param([Parameter(Mandatory)]$Block, [int]$BlockCount = 1, [Parameter(Mandatory)][hashtable]$Context, [bool]$Resuming,
          [int]$Limit = 1, [bool]$Windows, [ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq')
    $runDir = $Context.RunDir
    $members = @($Block.Members)
    $slots = [math]::Max(1, [math]::Min($(if ($Windows) { $Limit } else { 1 }), $members.Count))
    $state = @{ Block = $Block; Context = $Context; Resuming = $Resuming; Windows = $Windows; Limit = $slots; TailOrder = $TailOrder
                InPlace = ($Context.ContainsKey('InPlace') -and [bool]$Context.InPlace)
                Rows = [System.Collections.Generic.List[object]]::new(); Outcomes = [ordered]@{}
                Queue = [System.Collections.Generic.List[object]]::new(); Running = [System.Collections.Generic.List[object]]::new()
                Ready = [System.Collections.Generic.List[object]]::new(); TimedOut = [System.Collections.Generic.List[object]]::new()
                LaunchesStopped = $false; StoppedBy = ''; Started = (Get-Date); DrainPending = [System.Collections.Generic.List[object]]::new() }
    $k = [int]$Block.Index; $names = @($members | ForEach-Object { $_.Name }) -join ', '
    $how = if ($Windows -and $slots -gt 1) { "up to $slots at a time in separate windows" } elseif ($Windows) { 'the child in its own window' } else { 'one after the other in this console' }
    # One section per block: its heading, then how its children run.
    Write-UiRunSection -Title "Block $k of $BlockCount ($($Block.Label)): $names"
    # 0.11.4: a resumed block whose members are all deployed launches no child, and
    # says nothing about children.
    $childLeft = (-not $Resuming) -or (@($members | Where-Object { -not (Test-UagStepOk -State (Get-UagState -RunDir $runDir -Name $_.Name) -Step 'deploy') }).Count -gt 0)
    if ($childLeft) { Write-UiText "  Children: $how" }
    Write-UagRunLog -RunDir $runDir -Text "cycle block $k START key=`"$($Block.Key)`" rows=$(@($members | ForEach-Object { $_.Name }) -join ',') limit=$slots windows=$($Windows.ToString().ToLower())"
    # 0.10.3: the browser sign-ins of the block, right before its own exports (they were asked
    # for all blocks before the first one, and the sessions of a later block had expired by its
    # turn). Before the members' standing, whose restores may need the session of a row.
    Invoke-UagCycleSignIn -Block $Block -Context $Context -Resuming $Resuming
    # The rows whose deploy step was complete before this process started: the only rows the
    # line '[resume] deployed earlier in this run' is for (Invoke-UagCycleRow reads the list).
    if (-not $Context.ContainsKey('DeployedBefore') -or $null -eq $Context['DeployedBefore']) { $Context['DeployedBefore'] = [System.Collections.Generic.List[string]]::new() }
    # 1. The members' standing.
    $exports = [System.Collections.Generic.List[object]]::new()
    foreach ($m in $members) {
        $name = [string]$m.Name
        $st = Get-UagState -RunDir $runDir -Name $name
        $outcome = Get-UagCycleRowOutcome -State $st
        if ($outcome -eq 'done') {
            Write-UiText "  [resume] ${name}: done earlier in this run"
            $state.Rows.Add((Get-UagResultRow -Plan $m -Step 'cycle' -Result 'skipped' -Detail 'done earlier in this run (resume)'))
            $state.Outcomes[$name] = 'done'
            # A stale 'pending' marker on a done row (a block change moved it behind a stop) is closed.
            if ($st.steps.PSObject.Properties['cycle'] -and [string]$st.steps.cycle.result -eq 'pending') {
                $null = Write-UagState -RunDir $runDir -Row $m.Row -Step 'cycle' -Result 'attempted' -Detail "done earlier in this run; marker closed by block $k, $(Get-Date -Format s)"
            }
            continue
        }
        $state.Outcomes[$name] = 'open'
        if ($st -and $st.steps.PSObject.Properties['cycle'] -and [string]$st.steps.cycle.result -eq 'pending') {
            $null = Write-UagState -RunDir $runDir -Row $m.Row -Step 'cycle' -Result 'attempted' -Detail "block $k, $(Get-Date -Format s)"
        }
        $ev = Get-UagChildEvidence -Plan $m -State $st -RunDir $runDir
        if ($ev) {
            $res = Resolve-UagInterruptedChild -Plan $m -Context $Context -State $st -Evidence $ev -DeferDrainRestore
            foreach ($r in @($res.Rows)) { $state.Rows.Add($r) }
            if ($res.Outcome -eq 'ready') { Add-UagCycleReady -State $state -Plan $m } else { $state.Outcomes[$name] = [string]$res.Outcome }
            $dr = Get-UagProp (Get-UagState -RunDir $runDir -Name $name) 'drainRestore'
            if ($null -ne $dr -and (Get-UagProp $dr 'pending') -eq $true) { $state.DrainPending.Add($m) }
            continue
        }
        # The done-tests of the plan of a resume (Test-UagStepOk; Get-UagCycleRowStanding sorts a row as these lines do).
        $exportOk = Test-UagStepOk -State $st -Step 'export'
        $deployOk = Test-UagStepOk -State $st -Step 'deploy'
        # A resumed member with its export ok and work left before its deploy goes through
        # the Export stage too: the stage skips the export with the [resume] line and the skipped
        # row, then the member joins the queue.
        if (-not $exportOk -or ($Resuming -and -not $deployOk)) { $exports.Add($m) }
        elseif ($deployOk) {
            if (-not $Context['DeployedBefore'].Contains($name)) { $Context['DeployedBefore'].Add($name) }
            Add-UagCycleReady -State $state -Plan $m
        }
        else { $state.Queue.Add($m) }
    }
    # 0.10.1: the un-quiesces the judged members' restores left pending, once every old VM is powered on.
    Invoke-UagDrainRestoreQueue -State $state
    $left = $exports.Count + $state.Queue.Count + $state.Ready.Count
    if ($left -eq 0 -and @($state.Outcomes.Values | Where-Object { $_ -ne 'done' }).Count -eq 0) {
        Write-UiText "  [resume] block ${k}: nothing left to do"
        Write-UagRunLog -RunDir $runDir -Text "cycle block $k END nothing-left"
        return [pscustomobject]@{ Rows = @($state.Rows); Outcomes = $state.Outcomes; Minutes = 0 }
    }
    # A block whose members were all left action-needed or judged failed by Resolve-UagInterruptedChild
    # has no work left either, yet its summary and END line are owed (the gate reads the outcomes).
    if ($left -gt 0) {
        try {
            # 2. Phase A: the exports, in Seq, in this console.
            foreach ($m in $exports) {
                Invoke-UagCycleStage -State $state -Plan $m -Stage 'Export'
                $st = Get-UagState -RunDir $runDir -Name $m.Name
                # The export step decides, not the state word: a resumed member whose earlier
                # attempt failed at its deploy reads 'failed' and still has its export.
                $eok = ($st -and $st.steps.PSObject.Properties['export'] -and [string]$st.steps.export.result -eq 'ok')
                if ($eok) { $state.Queue.Add($m) } else { $null = Resolve-UagCycleOutcome -State $state -Plan $m }
            }
            # 3. Phase B: the loop.
            $lastStatus = Get-Date
            while (($state.Queue.Count + $state.Running.Count + $state.Ready.Count) -gt 0) {
                while ($state.Queue.Count -gt 0 -and $state.Running.Count -lt $slots -and -not $state.LaunchesStopped) {
                    $m = $state.Queue[0]; $state.Queue.RemoveAt(0)
                    Invoke-UagCycleTopUp -State $state -Plan $m
                    # The console child blocks until it ends: its member's chain comes before the next shutdown.
                    if (-not $state.Windows) { break }
                }
                # A safe point (0.10.1): the un-quiesces the hook left pending during the top-up.
                Invoke-UagDrainRestoreQueue -State $state
                Invoke-UagChildCollect -State $state
                $tail = Get-UagCycleEligibleTail -State $state
                if ($null -eq $tail -and $state.Running.Count -eq 0 -and $state.Queue.Count -eq 0 -and $state.Ready.Count -gt 0) {
                    # Nothing can free the smaller Seq any more: the chain runs rather than the loop waiting for ever.
                    $tail = $state.Ready[0]
                    Write-UagRunLog -RunDir $runDir -Text "cycle block $k tail $($tail.Name) out of Seq (no member left ahead of it)"
                }
                if ($null -ne $tail) {
                    $null = $state.Ready.Remove($tail)
                    Invoke-UagCycleStage -State $state -Plan $tail -Stage 'Finish'
                    $null = Resolve-UagCycleOutcome -State $state -Plan $tail
                    # A safe point (0.10.1): the un-quiesces the hook left pending during this chain.
                    Invoke-UagDrainRestoreQueue -State $state
                    continue
                }
                if ($state.Running.Count -gt 0) {
                    if (((Get-Date).ToUniversalTime() - $lastStatus.ToUniversalTime()).TotalSeconds -ge 60) {
                        $lastStatus = Get-Date
                        $prompting = @($state.Running | Where-Object { @($_.Plan.Prompts | Where-Object { $_ }).Count -gt 0 }).Count -gt 0
                        Write-UiText "  [$(Get-Date -Format 'HH:mm:ss')] running: $(@($state.Running | ForEach-Object { "$($_.Plan.VmName) ($([math]::Round(((Get-Date).ToUniversalTime() - $_.Started.ToUniversalTime()).TotalMinutes, 1)) min)" }) -join ', ')$(if ($prompting) { '; a window waiting on a prompt shows no progress' })"
                    }
                    Start-Sleep -Seconds 5
                }
            }
            # The last safe point before the gate (0.10.1).
            Invoke-UagDrainRestoreQueue -State $state
        } finally {
            $script:UagBetweenPolls = $null; $script:UagCycleBlockState = $null
            Complete-UagCycleChildren -State $state
        }
    }
    # 4. The summary: every member final (open cannot remain once the lists are empty).
    foreach ($m in $members) { if ($state.Outcomes[[string]$m.Name] -eq 'open') { $null = Resolve-UagCycleOutcome -State $state -Plan $m } }
    $count = { param([string]$o) return @($state.Outcomes.Values | Where-Object { $_ -eq $o }).Count }
    $minutes = [math]::Round(((Get-Date).ToUniversalTime() - $state.Started.ToUniversalTime()).TotalMinutes, 1)
    $summary = "$(& $count 'done') in service, $(& $count 'failed') failed, $(& $count 'review') for review, $(& $count 'actionNeeded') needing action, $(& $count 'notAttempted') not attempted"
    Write-UiBlank
    Write-UiInfo "  Block $k done: $summary ($minutes min)"
    Write-UagRunLog -RunDir $runDir -Text "cycle block $k END done=$(& $count 'done') failed=$(& $count 'failed') review=$(& $count 'review') action=$(& $count 'actionNeeded') notAttempted=$(& $count 'notAttempted') minutes=$minutes"
    return [pscustomobject]@{ Rows = @($state.Rows); Outcomes = $state.Outcomes; Minutes = $minutes }
}

function Compare-UagCycleBlockComposition {
    # The recomputed blocks against the manifest's:
    # a selected row in another block than the manifest's, a row new to the
    # run, a manifest block member no longer selected. Returns the detail
    # text, '' when equal.
    param([AllowEmptyCollection()][object[]]$Blocks, [AllowEmptyCollection()][object[]]$Manifest)
    $parts = [System.Collections.Generic.List[string]]::new()
    $now = @{}
    foreach ($b in @($Blocks)) { foreach ($m in @($b.Members)) { $now[[string]$m.Name] = $b } }
    $then = @{}
    foreach ($mb in @($Manifest)) { foreach ($n in @(Get-UagProp $mb 'members')) { if ($n) { $then[[string]$n] = $mb } } }
    foreach ($n in @($now.Keys | Sort-Object)) {
        if (-not $then.ContainsKey($n)) { $parts.Add("$n is new to the run"); continue }
        $mk = [string](Get-UagProp $then[$n] 'key'); $mi = [string](Get-UagProp $then[$n] 'index')
        if ($mk -ne [string]$now[$n].Key) { $parts.Add("$n moved from block $mi to block $($now[$n].Index)") }
    }
    foreach ($mb in @($Manifest)) {
        $selected = @(@(Get-UagProp $mb 'members') | Where-Object { $_ -and $now.ContainsKey([string]$_) })
        if ($selected.Count -eq 0) { continue }
        foreach ($n in @(Get-UagProp $mb 'members')) { if ($n -and -not $now.ContainsKey([string]$n)) { $parts.Add("block $(Get-UagProp $mb 'index') lost $n") } }
    }
    return ($parts -join '; ')
}

function Invoke-UagCycleMode {
    # The cycle in blocks (0.9.0): the rows sharing a Pair value are replaced
    # together, blocks one after the other by their smallest Order
    # (Get-UagCycleBlocks), each through Invoke-UagCycleBlock. The gate:
    # the next block runs when every row of the block is done;
    # a row stopped for review or needing action stops the run; a failed row
    # stops it unless -ContinueOnError. On a stop every row of every later
    # selected block gets the 'cycle pending' marker (its results row reads
    # notAttempted) and -Resume picks up there. -ThrottleLimit is the
    # effective cycle limit (1 unless given above 1 on Windows), -Windows the
    # path taken. -Resume re-reads the state files; the blocks are recomputed
    # from the selected rows and compared with the manifest's when the context
    # carries them. Returns Rows (one per step) and Outcomes (Name ->
    # outcome) for the exit rule of main.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plans, [Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][hashtable]$Context, [bool]$Resuming,
          [int]$ThrottleLimit = 1, [bool]$ContinueOnError, [bool]$Windows, [ValidateSet('Seq', 'Finish')][string]$TailOrder = 'Seq')
    $results = [System.Collections.Generic.List[object]]::new()
    $outcomes = [ordered]@{}
    if (-not $Context.ContainsKey('Total') -or [int]$Context.Total -le 0) { $Context['Total'] = @($Plans).Count }
    if (-not $Context.ContainsKey('RunDir')) { $Context['RunDir'] = $RunDir }
    $blocks = @(Get-UagCycleBlocks -Plans $Plans)
    # The step names of the sub-headings in one column: the longest lead of the run.
    $script:UiLeadWidth = 0
    foreach ($p in @($Plans)) { $ld = Get-UagCycleLead -Plan $p -Context $Context; if ($ld.Length -gt $script:UiLeadWidth) { $script:UiLeadWidth = $ld.Length } }
    if ($Context.ContainsKey('ManifestBlocks') -and $Context.ManifestBlocks) {
        $diff = Compare-UagCycleBlockComposition -Blocks $blocks -Manifest @($Context.ManifestBlocks)
        if ($diff) { Write-UiWarn "  [warn] the block composition differs from the run's manifest ($diff); the recomputed blocks run" }
    }
    $words = @{ failed = 'failed'; review = 'stopped for review'; actionNeeded = 'needs action'; notAttempted = 'needs action' }
    $stop = $null
    foreach ($blk in $blocks) {
        if ($null -ne $stop) {
            Write-UiBlank
            foreach ($m in @($blk.Members)) {
                # A member already done (a -ContinueOnError run resumed without it, a widened -Only, a
                # Pair or Order change moved it behind the stop) keeps its state: no marker, no
                # notAttempted row; it counts as done for the exit rule.
                if ((Get-UagCycleRowOutcome -State (Get-UagState -RunDir $RunDir -Name $m.Name)) -eq 'done') {
                    Write-UiText "  $(Get-UagCycleLead -Plan $m -Context $Context): done earlier in this run"
                    $results.Add((Get-UagResultRow -Plan $m -Step 'cycle' -Result 'skipped' -Detail 'done earlier in this run (resume)'))
                    $outcomes[[string]$m.Name] = 'done'
                    continue
                }
                $dt = "block $($blk.Index) not attempted: block $($stop.Index) stopped the run at $($stop.Name) ($($stop.Word)); -Resume picks up here"
                Write-UiNote "  $(Get-UagCycleLead -Plan $m -Context $Context): not attempted; $dt"
                $null = Write-UagState -RunDir $RunDir -Row $m.Row -Step 'cycle' -Result 'pending' -Detail $dt
                $results.Add((Get-UagResultRow -Plan $m -Step 'cycle' -Result 'notAttempted' -Detail $dt))
                $outcomes[[string]$m.Name] = 'notAttempted'
            }
            Write-UagRunLog -RunDir $RunDir -Text "cycle block $($blk.Index) NOT-ATTEMPTED after block $($stop.Index) ($($stop.Name) $($stop.Word))"
            continue
        }
        $r = Invoke-UagCycleBlock -Block $blk -BlockCount $blocks.Count -Context $Context -Resuming $Resuming -Limit $ThrottleLimit -Windows $Windows -TailOrder $TailOrder
        foreach ($row in @($r.Rows)) { $results.Add($row) }
        foreach ($n in @($r.Outcomes.Keys)) { $outcomes[[string]$n] = [string]$r.Outcomes[$n] }
        # 0.11.7: a VM kept outside the folder of a new VM
        # was gone after its child: no later block runs.
        if ($script:UagLaunchStop -and $null -eq $stop -and $blk.Index -lt $blocks.Count) {
            $culprit = @($blk.Members | Where-Object { [string](Get-UagProp (Get-UagProp (Get-UagProp (Get-UagState -RunDir $RunDir -Name $_.Name) 'steps') 'untouched') 'result') -eq 'failed' } | Select-Object -First 1)
            $stop = @{ Index = $blk.Index; Name = $(if ($culprit.Count -gt 0) { [string]$culprit[0].Name } else { [string]$blk.Members[0].Name }); Word = 'a VM kept outside the folder is gone, changed or not readable' }
            Write-UiWarn "  block $($blk.Index) stops the run at $($stop.Name) ($($stop.Word)); the later blocks are not attempted"
            continue
        }
        $notDone = @($blk.Members | Where-Object { $outcomes[[string]$_.Name] -ne 'done' })
        if ($notDone.Count -eq 0) { continue }
        $severe = @($notDone | Where-Object { $outcomes[[string]$_.Name] -in @('actionNeeded', 'review', 'notAttempted') })
        if ($severe.Count -gt 0 -or -not $ContinueOnError) {
            $m = if ($severe.Count -gt 0) { $severe[0] } else { $notDone[0] }
            $o = [string]$outcomes[[string]$m.Name]
            $stop = @{ Index = $blk.Index; Name = [string]$m.Name; Word = $(if ($words.ContainsKey($o)) { $words[$o] } else { $o }) }
            if ($blk.Index -lt $blocks.Count) { Write-UiWarn "  block $($blk.Index) stops the run at $($m.Name) ($($stop.Word)); the later blocks are not attempted$(if (-not $ContinueOnError -and $severe.Count -eq 0) { ' (-ContinueOnError would go on after a failed row)' })" }
            continue
        }
        Write-UiNote "  -ContinueOnError: block $($blk.Index) had a failed row ($(@($notDone | ForEach-Object { $_.Name }) -join ', ')); the next block runs"
    }
    return [pscustomobject]@{ Rows = @($results); Outcomes = $outcomes }
}
