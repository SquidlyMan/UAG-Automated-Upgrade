
# =============================================================================
#  SECTION F - Import: the verified pre-change backup is the full export of
#  section E; identity match and -AllowCrossAppliance; the admin SAML lockout
#  guard with a second-session proof; the aggregate PUT, its response check,
#  the settle poll and the read-back diff; then the side objects the aggregate
#  omits, each read back: the ssh* keys through PUT /v1/config/system and the
#  auth-method objects through PUT /v1/config/authmethod/<method>. One
#  appliance at a time.
# =============================================================================
# The import helpers come first: the file search, the identity match, the
# settle poll.
function Find-UagJsonFile {
    # <Folder>\<Env>\<Name>.json, then <Folder>\<Name>.json, then a recursive
    # search which skips every 'backup' folder. More than one
    # recursive match is an error unless -AllowNewest.
    param([string]$Folder, [string]$SafeName, [string]$SafeEnv)
    foreach ($c in @((Join-Path (Join-Path $Folder $SafeEnv) "$SafeName.json"), (Join-Path $Folder "$SafeName.json"))) {
        if (Test-Path -LiteralPath $c -PathType Leaf) {
            return [pscustomobject]@{ Path = (Resolve-Path -LiteralPath $c).ProviderPath; Others = @() }
        }
    }
    $all = @(Get-ChildItem -LiteralPath $Folder -Filter '*.json' -Recurse -File -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -ieq "$SafeName.json" } |
             Where-Object { @($_.FullName -split '[\\/]') -notcontains 'backup' } |
             Sort-Object LastWriteTime -Descending)
    if ($all.Count -eq 0) { return $null }
    $others = @()
    if ($all.Count -gt 1) { $others = @($all | Select-Object -Skip 1 | ForEach-Object { $_.FullName }) }
    return [pscustomobject]@{ Path = $all[0].FullName; Others = $others }
}

function Get-UagAggregate {
    # GET the aggregate through the guard and the structure check.
    param($Auth)
    $r = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/config/settings" -TimeoutSec $script:RequestTimeout
    $chk = Test-UagSettingsStructure -Json $r.Content
    if (-not $chk.Ok) { throw "the body of GET /rest/v1/config/settings is not the settings aggregate: $($chk.Problems -join '; ')" }
    return [pscustomobject]@{ Text = $r.Content; Object = $chk.Object }
}

function Compare-UagIdentity {
    # The identity lines which differ between the file and the appliance; an
    # empty list means the same appliance. uagName, ip0 and ip1 count on
    # either side; ip2 (0.11.22) only when both hold one. When no field
    # holds a value on both sides nothing was compared (an appliance on DHCP
    # with no uagName): one line saying so, never an empty list, since equal
    # blanks prove nothing about the appliance.
    param($FileSettings, $LiveSettings)
    $f = Get-UagIdentity $FileSettings
    $l = Get-UagIdentity $LiveSettings
    $d = [System.Collections.Generic.List[string]]::new()
    foreach ($k in 'UagName', 'Ip0', 'Ip1') {
        if ($f.$k -ne $l.$k) { $d.Add("$($k.ToLowerInvariant()): file '$($f.$k)' / appliance '$($l.$k)'") }
    }
    if ($f.Ip2 -and $l.Ip2 -and $f.Ip2 -ne $l.Ip2) { $d.Add("ip2: file '$($f.Ip2)' / appliance '$($l.Ip2)'") }
    if ($d.Count -eq 0 -and @('UagName', 'Ip0', 'Ip1', 'Ip2' | Where-Object { $f.$_ -and $l.$_ }).Count -eq 0) {
        $d.Add('nothing to compare: uagName, ip0 and ip1 are blank in the file and on the appliance')
    }
    return @($d)
}

function Get-UagMaskedPaths {
    # Every path whose value is the appliance's mask '*****' (a secret the
    # file cannot carry; empty on a rebuilt appliance).
    param($Object, [string]$Prefix = '')
    $hits = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Object) { return @() }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in @($Object.PSObject.Properties)) {
            $key = if ($Prefix) { "$Prefix.$($p.Name)" } else { $p.Name }
            if (([string]$p.Value) -eq '*****') { $hits.Add($key); continue }
            foreach ($h in (Get-UagMaskedPaths -Object $p.Value -Prefix $key)) { $hits.Add($h) }
        }
    } elseif ($Object -is [array]) {
        for ($i = 0; $i -lt $Object.Count; $i++) {
            foreach ($h in (Get-UagMaskedPaths -Object $Object[$i] -Prefix "$Prefix[$i]")) { $hits.Add($h) }
        }
    }
    return @($hits)
}

function Write-UagCrossApplianceNotes {
    # A disaster-recovery import into another appliance is allowed with
    # -AllowCrossAppliance; this prints what the body carries from the source
    # so the operator knows what to fix after.
    param($FileSettings, $LiveSettings)
    $gen = $null; $gp = $FileSettings.PSObject.Properties['generalSettings']; if ($gp) { $gen = $gp.Value }
    $fileId = Get-UagIdentity $FileSettings; $liveId = Get-UagIdentity $LiveSettings
    Write-UiNote '    CROSS-APPLIANCE IMPORT: the body carries these from the source appliance:'
    $netKeys = @('name', 'deploymentOption', 'ip0', 'netmask0', 'ip1', 'netmask1', 'ip2', 'netmask2', 'defaultGateway', 'dns')
    $net = @()
    if ($gen) { foreach ($k in $netKeys) { $p = $gen.PSObject.Properties[$k]; if ($p -and $null -ne $p.Value -and ([string]$p.Value) -ne '') { $net += "$k=$($p.Value)" } } }
    if ($net.Count -gt 0) { Write-UiText "      network block (UAGW00384, kept by the appliance): $($net -join ' ')" }
    Write-UiText "      uagName: file '$($fileId.UagName)', appliance '$($liveId.UagName)'"
    $hh = $null; $sp = $FileSettings.PSObject.Properties['systemSettings']
    if ($sp -and $sp.Value) { $hp = $sp.Value.PSObject.Properties['allowedHostHeaderValues']; if ($hp) { $hh = @($hp.Value) } }
    if ($hh -and $hh.Count -gt 0) { Write-UiText "      allowedHostHeaderValues: $($hh -join ', ') (add this appliance's names before relying on them)" }
    $masked = @(Get-UagMaskedPaths -Object $FileSettings)
    if ($masked.Count -gt 0) {
        Write-UiText "      masked secrets (*****), empty on a rebuilt appliance, to enter again: $($masked.Count)"
        foreach ($m in ($masked | Select-Object -First 12)) { Write-UiText "        $m" }
        if ($masked.Count -gt 12) { Write-UiText "        ... and $($masked.Count - 12) more" }
    }
    $saml = Get-UagSettingsFlag -Settings $FileSettings -Path 'adminSAMLSettings.enable'
    $idp = 0; $ip = $FileSettings.PSObject.Properties['idPExternalMetadataSettingsList']
    if ($ip -and $ip.Value) { $lp = $ip.Value.PSObject.Properties['idPExternalMetadataSettingsList']; if ($lp -and $lp.Value) { $idp = @($lp.Value).Count } }
    Write-UiText "      admin SAML enabled in the file: $(if ($saml -eq $true) { 'yes' } else { 'no' }); IdP metadata entries: $idp (UAG-14582: a CA:TRUE signing certificate locks the admin SAML login)"
    $sshPw = Get-UagSettingsFlag -Settings $FileSettings -Path 'systemSettings.sshPasswordAccessEnabled'
    if ($sshPw -eq $true) { Write-UiText '      sshPasswordAccessEnabled=true comes along from the source' }
}

function Get-UagEnabledServiceCount {
    # Edge services the body enables (edgeServiceSettingsList items whose
    # enabled flag is true or absent). The settle poll waits for at least
    # this many service nodes, so an empty stats document never counts as
    # settled while services are expected (a restarting service is out of
    # the stats for minutes).
    param($Settings)
    $n = 0
    if ($null -eq $Settings) { return 0 }
    $lp = $Settings.PSObject.Properties['edgeServiceSettingsList']
    if (-not $lp -or $null -eq $lp.Value) { return 0 }
    $inner = $lp.Value
    $ip = $inner.PSObject.Properties['edgeServiceSettingsList']
    if ($ip) { $inner = $ip.Value }
    foreach ($svc in @($inner)) {
        if ($null -eq $svc) { continue }
        $ep = $svc.PSObject.Properties['enabled']
        if (-not $ep -or $null -eq $ep.Value -or ([string]$ep.Value) -ieq 'true') { $n++ }
    }
    return $n
}

function Wait-UagSettled {
    # Poll /rest/v1/monitor/stats until at least -ExpectedServices
    # service nodes are reported and every edgeServiceStatus reads RUNNING,
    # -SettleStableCount polls in a row. A request failure counts as "still
    # restarting" until the timeout (the admin service itself restarts after
    # some writes). A redirect means the local admin was disabled by the
    # import: stop at once and say how to recover.
    param($Auth, [int]$TimeoutMinutes, [int]$Stable, [int]$PollSeconds, [int]$ExpectedServices = 0)
    $deadline = (Get-Date).ToUniversalTime().AddMinutes($TimeoutMinutes)
    $ok = 0; $lastLine = ''
    while ($true) {
        $line = ''
        try {
            $r = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/monitor/stats" `
                    -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec 30
            $st = ConvertFrom-UagStats -Xml $r.Content
            $down = @($st.Services | Where-Object { $_.Status -ne 'RUNNING' })
            if ($st.Services.Count -eq 0) { $line = "stats answered (version $($st.Version)); no edge service reported, $ExpectedServices expected" }
            else { $line = (($st.Services | ForEach-Object { "$($_.Node)=$($_.Status)" }) -join ' ') + " ($($st.Services.Count) of $ExpectedServices expected)" }
            if ($down.Count -eq 0 -and $st.Services.Count -ge $ExpectedServices) { $ok++ } else { $ok = 0 }
        } catch {
            $m = $_.Exception.Message
            if ($m -match 'REDIRECT:') {
                throw "the stats call was redirected after the import: the appliance no longer accepts the local admin (admin SAML enabled by the import). Recovery: log in through SAML, or run 'adminreset --adminSaml' on the appliance console. $m"
            }
            # 0.10.1: a re-login the appliance refused (Connect-UagAuth after a
            # 401) stops the poll at once, as a redirect does: polling on would
            # send the refused password again every -SettlePollSeconds, and
            # each refusal counts against the account.
            if ($m -match '^login refused') {
                throw "the re-login during the settle poll was refused after the import; the poll stops here so the password is not sent again. $m"
            }
            $ok = 0
            $line = "not answering yet: $m"
        }
        if ($line -ne $lastLine) { Write-UiText "    [$(Get-Date -Format 'HH:mm:ss')] $line"; $lastLine = $line }
        if ($ok -ge $Stable) { return $true }
        if ((Get-Date).ToUniversalTime() -ge $deadline) { return $false }
        # (0.9.0) A cycle collects the exited uagdeploy children of its block between the polls.
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
    }
}

function Get-UagIdpSigningKeys {
    # The signing certificates of one IdP metadata document (base64 or XML),
    # read by the lifted Get-UagSamlMetadataCertRecords (DTDs prohibited, no
    # resolver): Keys, the SHA-256 of every signing public key (sorted, so two
    # documents compare as sets); AnyCa, whether a signing certificate carries
    # CA:TRUE (UAG-14582); Count. A re-wrapped certificate keeps the public
    # key, so the same IdP compares equal across the original and the
    # repaired metadata (0.8.17).
    param([string]$Metadata)
    $keys = [System.Collections.Generic.List[string]]::new(); $ca = $false; $n = 0
    foreach ($rec in @(Get-UagSamlMetadataCertRecords -Xml $Metadata -Location 'IdP' -Source 'metadata')) {
        if ($rec.Kind -ne 'Signing' -or -not $rec.Parsed -or -not $rec.Pem) { continue }
        $n++
        if ($rec.IsCA -eq $true) { $ca = $true }
        $x = $null
        try {
            $b64 = ($rec.Pem -replace '-----[A-Z ]+-----', '') -replace '\s', ''
            $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($b64))
            $keys.Add([BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData($x.GetPublicKey())).Replace('-', '').ToLowerInvariant())
        } catch { Write-Verbose "IdP signing certificate not readable: $($_.Exception.Message)" } finally { if ($x) { $x.Dispose() } }
    }
    return [pscustomobject]@{ Keys = @($keys | Sort-Object -Unique); AnyCa = $ca; Count = $n }
}

function Get-UagAdminSamlState {
    # adminSAMLSettings.enable, the admin IdP entityId, a SHA-256 of the
    # matching IdP metadata (idPExternalMetadataSettingsList[].metadata,
    # base64) and, since 0.8.17, its signing keys and CA flag
    # (Get-UagIdpSigningKeys), so two aggregates can be compared without
    # printing metadata.
    param($Settings)
    $enabled = Get-UagSettingsFlag -Settings $Settings -Path 'adminSAMLSettings.enable'
    $entity = ''; $hash = ''; $keys = @(); $ca = $false
    if ($null -ne $Settings) {
        $ap = $Settings.PSObject.Properties['adminSAMLSettings']
        if ($ap -and $ap.Value) { $ep = $ap.Value.PSObject.Properties['entityId']; if ($ep -and $null -ne $ep.Value) { $entity = ([string]$ep.Value).Trim() } }
        $lp = $Settings.PSObject.Properties['idPExternalMetadataSettingsList']
        if ($lp -and $lp.Value) {
            $inner = $lp.Value; $ip = $inner.PSObject.Properties['idPExternalMetadataSettingsList']; if ($ip) { $inner = $ip.Value }
            foreach ($idp in @($inner)) {
                if ($null -eq $idp) { continue }
                $idpEntity = ''; $p = $idp.PSObject.Properties['entityID']; if ($p -and $null -ne $p.Value) { $idpEntity = ([string]$p.Value).Trim() }
                if ($entity -and $idpEntity -ne $entity) { continue }
                $mp = $idp.PSObject.Properties['metadata']
                if ($mp -and $null -ne $mp.Value -and ([string]$mp.Value) -ne '') {
                    $bytes = [Text.Encoding]::UTF8.GetBytes([string]$mp.Value)
                    $hash = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '').ToLowerInvariant()
                    $sk = Get-UagIdpSigningKeys -Metadata ([string]$mp.Value)
                    $keys = @($sk.Keys); $ca = [bool]$sk.AnyCa
                }
                break
            }
        }
    }
    return [pscustomobject]@{ Enabled = ($enabled -eq $true); EntityId = $entity; MetadataHash = $hash; SigningKeys = @($keys); SigningCa = $ca }
}

function Get-UagAdminIdpMetadataPlan {
    # What an import does about the admin IdP metadata (0.8.17: an older
    # export can carry the original metadata, CA:TRUE, while a 26.09
    # replacement holds the repaired copy of the same IdP from its INI, and a
    # byte comparison would refuse the import). Reason: the refusal (a lockout
    # risk, UAG-14582), or $null. KeepLive: the file and the appliance hold
    # the same IdP (the same signing key) and the file's copy carries a
    # CA:TRUE signing certificate while the appliance's does not, so the body
    # keeps the appliance's own metadata. Note: the console line when the IdP
    # is the same but the bytes differ. Another signing key is another IdP:
    # refused.
    param($FileSettings, $LiveSettings)
    $f = Get-UagAdminSamlState $FileSettings
    $l = Get-UagAdminSamlState $LiveSettings
    # 0.10.1: Off is $true when the file turns admin SAML off on an appliance
    # which has it on. The guard had looked one way only: such an import
    # needs -AllowAdminSamlChange as well, and the run proves the local admin
    # login afterwards. Not yet proven: what the appliance does with
    # the local admin when an import turns admin SAML off (docs/NOT-YET-PROVEN.md).
    $plan = [pscustomobject]@{ Reason = $null; KeepLive = $false; Note = ''; EntityId = $f.EntityId; Off = $false }
    if (-not $f.Enabled) {
        if ($l.Enabled) {
            $plan.Off = $true
            $plan.Reason = "the file turns admin SAML off while the appliance has it on (IdP '$($l.EntityId)'): the administrators then need the local admin login, which the appliance may hold disabled since admin SAML was turned on"
        }
        return $plan
    }
    if (-not $l.Enabled) { $plan.Reason = 'the file enables admin SAML and the appliance has it off: the local admin is disabled at once, without the admin-server restart the UI toggle performs'; return $plan }
    if ($f.EntityId -ne $l.EntityId) { $plan.Reason = "the file points admin SAML at IdP '$($f.EntityId)', the appliance uses '$($l.EntityId)'"; return $plan }
    if ($f.MetadataHash -eq $l.MetadataHash) { return $plan }
    $sameKey = (@($f.SigningKeys).Count -gt 0 -and ((@($f.SigningKeys) -join ',') -eq (@($l.SigningKeys) -join ',')))
    if ($sameKey) {
        if ($f.SigningCa -and -not $l.SigningCa) {
            $plan.KeepLive = $true
            $plan.Note = "the file's metadata for the admin IdP '$($f.EntityId)' carries a CA:TRUE signing certificate (UAG-14582) and the appliance holds the same IdP (the same signing key) with a CA:FALSE copy: the body keeps the appliance's own metadata"
        } elseif ($f.SigningCa) {
            $plan.Note = "the admin IdP '$($f.EntityId)' is the same in the file and on the appliance (the same signing key; both copies carry a CA:TRUE signing certificate, UAG-14582)"
        } else {
            $plan.Note = "the admin IdP '$($f.EntityId)' is the same in the file and on the appliance (the same signing key, other bytes)"
        }
        return $plan
    }
    $plan.Reason = "the file carries different metadata for the admin IdP '$($f.EntityId)' (another signing key, or none readable; a CA:TRUE signing certificate in it locks the SAML login, UAG-14582)"
    return $plan
}

function Get-UagAdminSamlLoginKeyChanges {
    # (0.11.22) The two keys of adminSAMLSettings, next to the identity
    # provider itself, which decide what the appliance presents there:
    # spEntityId and signAuthNRequestWithAdminCert. One text per key the file
    # changes, 'key 'old' -> 'new''; nothing when admin SAML is not on in the
    # file and on the appliance, or when the file does not carry the key. A
    # missing or empty signAuthNRequestWithAdminCert counts as false.
    param($FileSettings, $LiveSettings)
    if ((Get-UagSettingsFlag -Settings $FileSettings -Path 'adminSAMLSettings.enable') -ne $true) { return }
    if ((Get-UagSettingsFlag -Settings $LiveSettings -Path 'adminSAMLSettings.enable') -ne $true) { return }
    $f = Get-UagProp $FileSettings 'adminSAMLSettings'; $l = Get-UagProp $LiveSettings 'adminSAMLSettings'
    foreach ($k in 'spEntityId', 'signAuthNRequestWithAdminCert') {
        if ($null -eq $f.PSObject.Properties[$k]) { continue }
        $a = ([string](Get-UagProp $l $k)).Trim(); $b = ([string](Get-UagProp $f $k)).Trim()
        if ($k -eq 'signAuthNRequestWithAdminCert') { if ($a -ine 'true') { $a = 'false' }; if ($b -ine 'true') { $b = 'false' }; $a = $a.ToLowerInvariant(); $b = $b.ToLowerInvariant() }
        if ($a -cne $b) { "$k '$a' -> '$b'" }
    }
}

function Get-UagAdminSamlChange {
    # Why an import would change the admin SAML login: $null when nothing
    # changes, else the reason (Get-UagAdminIdpMetadataPlan).
    param($FileSettings, $LiveSettings)
    return (Get-UagAdminIdpMetadataPlan -FileSettings $FileSettings -LiveSettings $LiveSettings).Reason
}

function Merge-UagAdminIdpMetadataFromLive {
    # Replaces, in the file's idPExternalMetadataSettingsList, the metadata of
    # the entry with the given entityID by the appliance's own (0.8.17,
    # KeepLive). Returns $true when both entries exist and the file's was
    # replaced. The object is changed in place; the caller re-serializes.
    param($FileSettings, $LiveSettings, [string]$EntityId)
    $wanted = $EntityId.Trim()
    $find = {
        param($Settings, $Id)
        $lp = $Settings.PSObject.Properties['idPExternalMetadataSettingsList']
        if (-not $lp -or -not $lp.Value) { return $null }
        $inner = $lp.Value; $ip = $inner.PSObject.Properties['idPExternalMetadataSettingsList']; if ($ip) { $inner = $ip.Value }
        foreach ($idp in @($inner)) {
            if ($null -eq $idp) { continue }
            $p = $idp.PSObject.Properties['entityID']
            if ($p -and ([string]$p.Value).Trim() -eq $Id) { return $idp }
        }
        return $null
    }
    $fileEntry = & $find $FileSettings $wanted
    $liveEntry = & $find $LiveSettings $wanted
    if ($null -eq $fileEntry -or $null -eq $liveEntry) { return $false }
    $lm = $liveEntry.PSObject.Properties['metadata']
    if (-not $lm -or [string]::IsNullOrEmpty([string]$lm.Value)) { return $false }
    if ($fileEntry.PSObject.Properties['metadata']) { $fileEntry.metadata = [string]$lm.Value } else { $fileEntry | Add-Member -NotePropertyName metadata -NotePropertyValue ([string]$lm.Value) }
    return $true
}

function Get-UagWarnMessages {
    # systemSettings.warnMessages of a PUT response as 'code: text' lines.
    param($Settings)
    $out = [System.Collections.Generic.List[string]]::new()
    $sys = $null
    if ($null -ne $Settings) { $p = $Settings.PSObject.Properties['systemSettings']; if ($p) { $sys = $p.Value } }
    if ($null -eq $sys) { return @() }
    $wp = $sys.PSObject.Properties['warnMessages']
    if (-not $wp -or $null -eq $wp.Value) { return @() }
    foreach ($w in @($wp.Value.PSObject.Properties)) { $out.Add("$($w.Name): $($w.Value)") }
    return @($out)
}

function Get-UagRunExportFiles {
    # The export files of one appliance in an earlier run (-FromRun): the
    # state file's export step first, else export/<Name>/ on disk. Returns
    # Json (the <host>-settings-<stamp>.json, the newest stamp) and
    # AuthMethods (the <host>-authmethod-<method>-<stamp>.json files of the
    # same stamp), or $null when the run holds no export of the appliance.
    # 0.11.6: -ExportOnly reads the
    # files of the export step and export/<Name>/ alone, never the
    # pre-change backup under import/<Name>/backup/. In a cycle this backup
    # is the one the import made of the replacement, so a reader of the
    # appliance being replaced would read the replacement there once the
    # export files are gone. Every reader of a cycle passes it (the health
    # URL, the two admin SAML checks, the overwrite list, the import
    # source); the Import mode alone reads the backup (-FromRun <run> of an
    # Import run is a rollback).
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [switch]$ExportOnly)
    $files = @()
    $st = Get-UagState -RunDir $RunDir -Name $Name
    if ($st -and $st.steps.PSObject.Properties['export'] -and $st.steps.export.PSObject.Properties['files']) {
        $files = @($st.steps.export.files | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
    }
    if ($files.Count -eq 0) {
        # export/<Name>/ of an Export run, else import/<Name>/backup/ of an
        # Import run (the pre-change backup: a rollback is -FromRun <run>).
        # 0.11.6: the files of backup/ itself are the FIRST backup
        # of the row, the appliance before any import of this run; a later
        # backup of the row sits in a retry-<time> folder inside it, may hold
        # the imported file already, and is never read here (no -Recurse).
        $dirs =@(Join-Path (Join-Path $RunDir 'export') (ConvertTo-UagFileToken -Value $Name))
        if (-not $ExportOnly) { $dirs += Join-Path (Join-Path (Join-Path $RunDir 'import') (ConvertTo-UagFileToken -Value $Name)) 'backup' }
        foreach ($dir in $dirs) {
            if (Test-Path -LiteralPath $dir -PathType Container) { $files = @(Get-ChildItem -LiteralPath $dir -File | ForEach-Object { $_.FullName }) }
            if ($files.Count -gt 0) { break }
        }
    }
    $json = @($files | Where-Object { $_ -match '-settings-(\d{8}-\d{6})\.json$' } | Sort-Object | Select-Object -Last 1)
    if ($json.Count -eq 0) { return $null }
    $stamp = [regex]::Match($json[0], '-settings-(\d{8}-\d{6})\.json$').Groups[1].Value
    $am = @($files | Where-Object { $_ -match "-authmethod-(certificate-auth|securid-auth|radius-auth)-$stamp\.json$" } | Sort-Object)
    return [pscustomobject]@{ Json = $json[0]; AuthMethods = $am; Stamp = $stamp }
}

function Get-UagRedactedRunText {
    # The refusal of -FromRun for an Export run made with -Redact (0.11.22),
    # '' for any other run. Its manifest says so, whatever its files hold. A
    # cycle exports without -Redact, whatever its command line said, and so
    # does the pre-change backup of an import.
    param([Parameter(Mandatory)][string]$RunDir)
    $m = Read-UagRunManifest -RunDir $RunDir
    if ([string](Get-UagProp $m 'mode') -ine 'Export' -or (Get-UagProp (Get-UagProp $m 'parameters') 'Redact') -ne $true) { return '' }
    return "-FromRun: the exports of the run folder $(Split-Path -Leaf $RunDir) were made with -Redact: the secrets in them read [REDACTED], and an import would overwrite the ones the appliance stores. Export again without -Redact. Nothing was done."
}

function Get-UagImportFileProblem {
    # Why the files of one import row must not be sent, '' when they may
    # (0.11.22): one of them was redacted, or an authentication-method file is
    # no JSON object. Read in the row checks and again before the first PUT
    # of the row: the files are sent one after the other, and a refusal at the
    # second one left the appliance changed by the first.
    # -Object: the aggregate as parsed, -Path its file.
    param($Object, [string]$Path, [AllowEmptyCollection()][AllowNull()][string[]]$AuthMethodFiles = @())
    $say = { param([string]$file, [object[]]$red) return "$file carries [REDACTED] at $($red -join ', ') (exported with -Redact); importing it would overwrite stored secrets. Export again without -Redact." }
    $red = @(Test-UagRedactedValues -Object $Object)
    if ($red.Count -gt 0) { return (& $say $Path $red) }
    foreach ($f in @($AuthMethodFiles | Where-Object { $_ })) {
        $obj = $null
        try { $obj = Read-Utf8File -Path $f | ConvertFrom-Json -Depth 50 } catch { return "cannot read ${f}: $($_.Exception.Message)" }
        if ($obj -isnot [System.Management.Automation.PSCustomObject]) { return "$f is not the JSON object of an authentication method" }
        $red = @(Test-UagRedactedValues -Object $obj)
        if ($red.Count -gt 0) { return (& $say $f $red) }
    }
    return ''
}

function Get-UagUnreadImportParts {
    # The parts an import writes which a backup or an export could not read
    # (0.11.22), one line per part with the failed read behind it; nothing
    # when every one was read. -FailedReads: the side reads which failed (the
    # result FailedReads of Save-UagApplianceBackup, or the record of a state
    # file). -Methods: the authentication methods the import writes, -Ssh: it
    # writes the ssh keys of the system settings, -SpMetadata: its aggregate
    # carries uploaded service-provider metadata.
    param([AllowEmptyCollection()][AllowNull()][string[]]$FailedReads = @(), [string[]]$Methods = @(), [switch]$Ssh, [switch]$SpMetadata)
    $parts = [ordered]@{}
    foreach ($f in @($FailedReads | Where-Object { $_ })) {
        foreach ($m in [regex]::Matches($f, '/config/(?:authmethod/(?<am>certificate-auth|securid-auth|radius-auth)|(?<sys>system)|(?<sp>sp-metadata))\b')) {
            $what = if ($m.Groups['am'].Success) { if ($m.Groups['am'].Value -in $Methods) { "the authentication method $($m.Groups['am'].Value)" } }
                    elseif ($m.Groups['sys'].Success) { if ($Ssh) { 'the ssh keys of the system settings' } }
                    elseif ($SpMetadata) { 'the uploaded service-provider metadata' }
            if ($what -and -not $parts.Contains($what)) { $parts[$what] = "$what ($($f.TrimEnd('.')))" }
        }
    }
    return @($parts.Values)
}

function Get-UagSshKeys {
    # The ssh* keys of a settings object's systemSettings (present when the
    # export merged /v1/config/system), as an ordered name -> value table.
    param($Settings)
    $out = [ordered]@{}
    if ($null -eq $Settings) { return $out }
    $sp = $Settings.PSObject.Properties['systemSettings']
    if (-not $sp -or $null -eq $sp.Value) { return $out }
    foreach ($p in @($sp.Value.PSObject.Properties)) { if ($p.Name -like 'ssh*') { $out[$p.Name] = $p.Value } }
    return $out
}

function Import-UagSystemSsh {
    # Side object 1: the ssh* keys the aggregate PUT cannot
    # carry. GET /v1/config/system, overlay the file's ssh* keys, PUT the
    # whole object back (a partial PUT resets allowedHostHeaderValues, as the
    # Certificate Manager found), GET again and compare the ssh* keys.
    # The live shape of the PUT answer is not pinned (docs/NOT-YET-PROVEN.md). Returns
    # Applied (key names), Diff (lines), Skipped (reason) and Files.
    param([Parameter(Mandatory)]$Auth, [Parameter(Mandatory)]$FileSettings, [Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$Stem)
    $keys = Get-UagSshKeys -Settings $FileSettings
    if ($keys.Count -eq 0) { return [pscustomobject]@{ Applied = @(); Diff = @(); Skipped = 'the file carries no ssh* key (an aggregate exported without the /v1/config/system merge)'; Files = @() } }
    $files = [System.Collections.Generic.List[string]]::new()
    $uri = "$($Auth.BaseUri)/rest/v1/config/system"
    $live = (Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri $uri -TimeoutSec $script:RequestTimeout).Content | ConvertFrom-Json -Depth 50
    $body = [ordered]@{}
    foreach ($p in @($live.PSObject.Properties)) { $body[$p.Name] = $p.Value }
    foreach ($k in $keys.Keys) { $body[$k] = $keys[$k] }
    $putFile = Join-Path $Dir "$Stem.system-put.json"
    Write-Utf8File -Path $putFile -Text ($body | ConvertTo-Json -Depth 50)
    $files.Add($putFile)
    $resp = Invoke-UagAuthRequest -Auth $Auth -Method PUT -Uri $uri -Body ($body | ConvertTo-Json -Depth 50) -ExpectContentType '' -TimeoutSec $script:RequestTimeout
    if ($resp.Content) { $rf = Join-Path $Dir "$Stem.system-put-response.json"; Write-Utf8File -Path $rf -Text $resp.Content; $files.Add($rf) }
    $after = (Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri $uri -TimeoutSec $script:RequestTimeout).Content
    $rb = Join-Path $Dir "$Stem.system-readback.json"
    Write-Utf8File -Path $rb -Text $after
    $files.Add($rb)
    $afterObj = $after | ConvertFrom-Json -Depth 50
    $diff = [System.Collections.Generic.List[string]]::new()
    foreach ($k in $keys.Keys) {
        $stored = $null; $ap = $afterObj.PSObject.Properties[$k]; if ($ap) { $stored = $ap.Value }
        if (([string]$stored) -ne ([string]$keys[$k])) { $diff.Add("systemSettings.$k`: sent '$($keys[$k])' -> stored '$stored'") }
    }
    return [pscustomobject]@{ Applied = @($keys.Keys); Diff = @($diff); Skipped = ''; Files = @($files) }
}

function Import-UagAuthMethod {
    # Side object 2: PUT /v1/config/authmethod/<method> with the
    # exported object, GET it back and compare. A method absent on the target
    # (404 before the PUT) is created; a masked secret (*****) in the file
    # keeps the stored value on the same appliance and is empty on a rebuilt
    # one, so the count is reported. Returns Method, Existed, Masked, Diff and
    # Files; throws on a [REDACTED] file, and (0.11.22) with nothing sent when
    # the read before the PUT failed for another reason than a 404: only a 404
    # means absent.
    param([Parameter(Mandatory)]$Auth, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$Stem)
    $text = Read-Utf8File -Path $Path
    $obj = $text | ConvertFrom-Json -Depth 50
    $red = @(Test-UagRedactedValues -Object $obj)
    if ($red.Count -gt 0) { throw "$Path carries [REDACTED] at $($red -join ', ') (exported with -Redact); importing it would overwrite stored secrets" }
    $masked = @(Get-UagMaskedPaths -Object $obj)
    $script:UagSideReadFailures = $null
    $existed = $null -ne (Get-UagAuthMethodSettings -Token '' -Method $Method)
    $unread = @($script:UagSideReadFailures); $script:UagSideReadFailures = $null
    if (-not $existed -and $unread.Count -gt 0 -and $unread[0]) { throw "whether the appliance holds the authentication method $Method could not be read ($(([string]$unread[0]).TrimEnd('.'))); nothing of it was sent" }
    $files = [System.Collections.Generic.List[string]]::new()
    $uri = "$($Auth.BaseUri)/rest/v1/config/authmethod/$Method"
    $resp = Invoke-UagAuthRequest -Auth $Auth -Method PUT -Uri $uri -Body ($obj | ConvertTo-Json -Depth 50) -ExpectContentType '' -TimeoutSec $script:RequestTimeout
    if ($resp.Content) { $rf = Join-Path $Dir "$Stem.authmethod-$Method.put-response.json"; Write-Utf8File -Path $rf -Text $resp.Content; $files.Add($rf) }
    $after = (Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri $uri -TimeoutSec $script:RequestTimeout).Content
    $rb = Join-Path $Dir "$Stem.authmethod-$Method.readback.json"
    Write-Utf8File -Path $rb -Text $after
    $files.Add($rb)
    $diff = @(Compare-UagSettings -Sent $obj -Stored ($after | ConvertFrom-Json -Depth 50))
    return [pscustomobject]@{ Method = $Method; Existed = $existed; Masked = @($masked); Diff = $diff; Files = @($files) }
}

function Get-UagReadbackAdditions {
    # (0.8.13) The paths the appliance holds after an import which the file
    # never carried, on an object the file does carry: the settings of a
    # newer release, filled with their defaults. Seen live: a 26.06 Horizon
    # export imported into 26.09 read back lbmAuthenticatedProxyPattern and
    # lbmUnauthenticatedProxyPattern on the VIEW service, keys 26.06 does not
    # have. A whole new list item or a new object the file lacks is not one of
    # them: it stays a difference.
    param($Sent, $Stored)
    $a = ConvertTo-UagFlatMap -Object $Sent -Map @{}
    $b = ConvertTo-UagFlatMap -Object $Stored -Map @{}
    $parents = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($k in $a.Keys) { $i = $k.LastIndexOf('.'); if ($i -gt 0) { [void]$parents.Add($k.Substring(0, $i)) } }
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($k in @($b.Keys | Sort-Object)) {
        if ($a.ContainsKey($k)) { continue }
        $i = $k.LastIndexOf('.')
        if ($i -le 0) { continue }
        if ($k.Substring($i + 1) -match '\[\d+\]$') { continue }
        if ($parents.Contains($k.Substring(0, $i))) { $out.Add($k) }
    }
    return @($out)
}

function Compare-UagImportReadback {
    # The read-back diff of an aggregate import with the side objects set
    # apart. systemSettings.ssh* is applied and compared through
    # /v1/config/system (Import-UagSystemSsh; the aggregate PUT does not
    # carry it), so with the side objects on those
    # lines are a note, not a difference. serviceProviderMetadataList entries
    # the export merged from /v1/config/sp-metadata are not known to be
    # stored by the aggregate PUT (a 26.09 aggregate reads the list back
    # empty): a note too, with the manual step. A key the appliance added with
    # its default, absent from the file on an object the file carries
    # (Get-UagReadbackAdditions), is a note as well (0.8.13): nothing of the
    # file was lost. 0.11.22: with -Before, the aggregate before the import, a
    # key the appliance held then with the same value is not one it added: it
    # survived the import, since the file does not carry it (set after the
    # export was made, or a default of a release newer than the export; the
    # two cannot be told apart). The two states are matched by what a list item
    # is, not by its place (ConvertTo-UagIdentityPaths): an import adding an
    # edge service moves the ones behind it. It is a counted difference, which
    # the administrator reviews as every other. -Fresh: the import into a
    # replacement just deployed (a cycle), which holds the defaults of its own
    # release and the settings of its INI, and no setting anybody made after
    # the export; such keys stay a note there, in words of their own. Returns
    # Diff (counted), Notes, Ssh, Sp, Added and Kept (the lines set apart).
    param($Sent, $Stored, [switch]$SideObjects, $Before, [switch]$Fresh)
    $all = @(Compare-UagSettings -Sent $Sent -Stored $Stored)
    $added = [System.Collections.Generic.HashSet[string]]::new([string[]]@(Get-UagReadbackAdditions -Sent $Sent -Stored $Stored))
    $diff = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $adds = [System.Collections.Generic.List[string]]::new()
    $kept = [System.Collections.Generic.List[string]]::new()
    $was = @{}; $now = @{}; $nowIds = @{}
    if ($null -ne $Before) {
        $flat = ConvertTo-UagFlatMap -Object $Before -Map @{}
        $ids = ConvertTo-UagIdentityPaths -Object $Before -Map @{}
        foreach ($k in @($flat.Keys)) { $was[[string]$ids[$k]] = $flat[$k] }
        $now = ConvertTo-UagFlatMap -Object $Stored -Map @{}
        $nowIds = ConvertTo-UagIdentityPaths -Object $Stored -Map @{}
    }
    $ssh = 0; $sp = 0
    foreach ($l in $all) {
        if ($SideObjects -and $l -match '^systemSettings\.ssh') { $ssh++; continue }
        if ($l -match '^serviceProviderMetadataList') { $sp++; continue }
        $sep = $l.IndexOf(': ')
        if ($sep -gt 0 -and $added.Contains($l.Substring(0, $sep)) -and $l.Substring($sep).StartsWith(': <absent> -> ')) {
            $path = $l.Substring(0, $sep)
            $id = [string]$nowIds[$path]
            if (-not ($was.ContainsKey($id) -and $was[$id] -ceq $now[$path])) { $adds.Add($l); continue }
            $kept.Add($l)
            if (-not $Fresh) { $diff.Add("$l (kept from before the import, absent from the file)") }
            continue
        }
        $diff.Add($l)
    }
    if ($ssh -gt 0) { $notes.Add("$ssh ssh* path(s) of the aggregate read back differently; they are applied and compared through /v1/config/system (the side object)") }
    if ($sp -gt 0) { $notes.Add("$sp serviceProviderMetadataList path(s) of the aggregate read back differently: the aggregate PUT is not known to store uploaded SP metadata (docs/NOT-YET-PROVEN.md); when the target lacks them, upload the export's SAML-SP-*.xml files in the Admin UI") }
    if ($adds.Count -gt 0) { $notes.Add("$($adds.Count) key(s) the appliance added with their defaults, absent from the file (settings of a newer release; nothing of the file was lost): $(@($adds | ForEach-Object { $_ -replace ': <absent> -> ', ' = ' }) -join '; ')") }
    if ($kept.Count -gt 0) {
        if ($Fresh) { $notes.Add("$($kept.Count) key(s) the new appliance held before the import (defaults of its release, or settings of its INI), absent from the file and kept: $(@($kept | ForEach-Object { $_ -replace ': <absent> -> ', ' = ' }) -join '; ')") }
        else { $notes.Add("$($kept.Count) of the differences are key(s) kept from before the import: the file does not carry them (a setting made after the export, or a default of a release newer than the export), and this import left them as they were. To have the state of the file, change them in the Admin UI") }
    }
    return [pscustomobject]@{ Diff = @($diff); Notes = @($notes); Ssh = $ssh; Sp = $sp; Added = @($adds); Kept = @($kept) }
}

function Test-UagSecondLogin {
    # The admin SAML lockout guard's proof: with the
    # run's own session kept, open a second session the same way and close
    # it. $true when the login still works after the PUT.
    param([Parameter(Mandatory)][string]$BaseUri, [Parameter(Mandatory)][pscredential]$Credential, [string]$Mode = 'JWT', [int]$TimeoutSec = 60, [switch]$SkipCertificateCheck)
    $second = $null
    try {
        $second = Get-UagAuth -BaseUri $BaseUri -Credential $Credential -Mode $Mode -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
        $null = Invoke-UagAuthRequest -Auth $second -Method GET -Uri "$BaseUri/rest/v1/config/system" -TimeoutSec $TimeoutSec
        return $true
    } catch {
        return $false
    } finally {
        Close-UagAuth -Auth $second
    }
}

function Get-UagStoredRealmOverlap {
    # (0.8.8) The Kerberos realms of the file the appliance already holds, by
    # name: the aggregate PUT cannot create a realm twice (seen live: UAGE00052 'Cannot create a duplicate Realm' flags the whole
    # PUT with hasErrorHappened=true, the realm section stays as it was, the
    # others apply). One record per overlap: Name, Same (every property equal;
    # kdcHostNameList compared as a set) and Differences (the property names
    # which differ). Realms the appliance lacks are not listed: they are sent.
    param($FileSettings, $LiveSettings)
    $out = [System.Collections.Generic.List[object]]::new()
    # Get-UagListItems takes the wrapper (its first list property); a one-realm
    # list read through Get-UagProp would unwrap to the realm itself.
    $fileRealms = @(Get-UagListItems (Get-UagProp $FileSettings 'kerberosRealmSettingsList'))
    $liveRealms = @(Get-UagListItems (Get-UagProp $LiveSettings 'kerberosRealmSettingsList'))
    if ($fileRealms.Count -eq 0 -or $liveRealms.Count -eq 0) { return @() }
    $norm = {
        param($v)
        if ($null -eq $v) { return '' }
        if ($v -is [string] -or $v -is [ValueType]) { return [string]$v }
        $items = @(Get-UagListItems $v)
        if ($items.Count -gt 0 -and @($items | Where-Object { $_ -is [string] -or $_ -is [ValueType] }).Count -eq $items.Count) { return (@($items | ForEach-Object { [string]$_ } | Sort-Object) -join "`n") }
        return ($v | ConvertTo-Json -Depth 20 -Compress)
    }
    foreach ($fr in $fileRealms) {
        $name = [string](Get-UagProp $fr 'name')
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $lr = $liveRealms | Where-Object { ([string](Get-UagProp $_ 'name')) -eq $name } | Select-Object -First 1
        if ($null -eq $lr) { continue }
        $keys = [System.Collections.Generic.List[string]]::new()
        foreach ($o in @($fr, $lr)) { foreach ($pn in @($o.PSObject.Properties | ForEach-Object Name)) { if (-not $keys.Contains($pn)) { $keys.Add($pn) } } }
        $diffs = @(foreach ($k in $keys) { if ((& $norm (Get-UagProp $fr $k)) -ne (& $norm (Get-UagProp $lr $k))) { $k } })
        $out.Add([pscustomobject]@{ Name = $name; Same = ($diffs.Count -eq 0); Differences = @($diffs) })
    }
    return @($out)
}

function Get-UagSettingsWithoutRealms {
    # (0.8.8) A copy of the settings without the named Kerberos realms; the
    # list element stays (empty when every realm is removed). The file object
    # is not changed: the read-back is compared with the file, so a realm
    # the appliance holds with the same settings still reads back equal.
    param($Settings, [string[]]$Names)
    $copy = $Settings | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
    $list = Get-UagProp $copy 'kerberosRealmSettingsList'
    if ($null -eq $list -or $null -eq $list.PSObject.Properties['kerberosRealmSettingsList']) { return $copy }
    $kept = @(Get-UagListItems $list | Where-Object { ([string](Get-UagProp $_ 'name')) -notin @($Names) })
    $list.kerberosRealmSettingsList = @($kept)
    return $copy
}

function Move-UagIncompleteBackup {
    # The files of a first backup which lacks a part, out of the place a
    # rollback reads: into the folder incomplete-<time> inside backup/
    # (0.11.22). Returns the folder.
    param([Parameter(Mandatory)][string]$BackupDir)
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $to = Join-Path $BackupDir "incomplete-$stamp"; $n = 1
    while (Test-Path -LiteralPath $to) { $n++; $to = Join-Path $BackupDir "incomplete-$stamp-$n" }
    $null = [IO.Directory]::CreateDirectory($to)
    foreach ($f in @(Get-ChildItem -LiteralPath $BackupDir -File)) { [IO.File]::Move($f.FullName, (Join-Path $to $f.Name)) }
    return $to
}

function Invoke-UagImportRow {
    # One appliance, serial: login, the full pre-change backup (section E)
    # under import/<Name>/backup/, identity match, admin SAML guard, the
    # aggregate PUT with its response check, the settle poll, the read-back
    # diff, then the side objects (unless -NoSideObjects): the ssh* keys and
    # the auth-method files of the export, each read back. Prints as it
    # goes (one appliance at a time). Returns the row result.
    # 0.10.1: with RecordPut in the
    # context (Import mode) the state file gets the record importPut the
    # moment the aggregate PUT answers 2xx, before the settle poll and the
    # read-back. With ResumePut (this record, handed back by -Resume) the row
    # starts at the settle poll: no new backup (it would hold the imported
    # state, not the one before), no identity match, no side object before
    # the aggregate, no second PUT; the read-back compares the file as the
    # first attempt sent it (-ClearQuiesceMode applied, the admin IdP
    # metadata kept as the appliance holds it).
    # 0.11.22: with RecordPut the state file also says 'import running' right
    # before the first PUT (an authentication method, or the aggregate), so a
    # run stopped while the PUT is under way never reads as a row not started;
    # the caller's own record of the step replaces it. RunningState is the
    # state word written with it ('pending' when not given; a cycle hands
    # 'verified'). FreshAppliance (a cycle): the appliance is a replacement
    # just deployed (Compare-UagImportReadback -Fresh).
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context)
    $resumePut = $null
    if ($Context.ContainsKey('ResumePut') -and $Context.ResumePut) { $resumePut = $Context.ResumePut }
    $samlOff = $false; $putStatus = 0; $putUnanswered = $false
    $started = Get-Date
    $status = 'FAILED'; $detail = ''; $step = 'login'; $identity = $null; $auth = $null
    $files = [System.Collections.Generic.List[string]]::new()
    $diffCount = 0; $sideDiff = 0; $settled = $true; $cross = $false; $backupJson = ''; $earlier = @()
    $base = "https://$($Row.Fqdn):$($Row.Port)"
    $mode = if ($Row.AuthMode) { $Row.AuthMode } else { 'JWT' }
    $script:RequestTimeout = $Context.TimeoutSec
    $script:_runStamp = $Context.Stamp
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    $dir = Join-Path (Join-Path $Context.RunDir 'import') (ConvertTo-UagFileToken -Value $Row.Name)
    $stem = ConvertTo-UagFileToken -Value $Row.Name
    try {
        $null = [IO.Directory]::CreateDirectory($dir)
        # 0.11.22: every file of the row before the first request (a cycle hands them unchecked).
        $bad = Get-UagImportFileProblem -Object $Row.Object -Path ([string](Get-UagProp $Row 'Json')) -AuthMethodFiles @($Row.AuthMethodFiles)
        if ($bad) { $step = 'files'; throw "$bad Appliance unchanged." }
        $auth = Open-UagRowAuth -Row $Row -Context $Context -BaseUri $base
        $script:UagLiftedAuth = $auth
        Write-UiText "    authenticated ($mode)"

        # 1. The verified pre-change backup: the full export of section E.
        $step = 'backup'
        $live = Get-UagAggregate -Auth $auth
        $identity = Get-UagIdentity $live.Object
        $hostToken = ConvertTo-UagFileToken -Value $Row.Fqdn
        $backupDir = Join-Path $dir 'backup'
        if ($resumePut) {
            $backupJson = [string](Get-UagProp $resumePut 'backup')
            if ($backupJson -and (Test-Path -LiteralPath $backupJson -PathType Leaf)) { $files.Add($backupJson) }
            Write-UiNote "    [resume] the PUT of this import was accepted earlier in this run ($(Get-UagProp $resumePut 'at'), HTTP $(Get-UagProp $resumePut 'status')): it is not sent again; the import goes on at the settle poll and the read-back. The backup of the first attempt is kept: $backupJson"
        } else {
            # 0.11.6: a backup never overwrites an earlier backup of
            # the same row in this run folder. Every backup of a run carries the stamp of the run,
            # so a second import of the row (a resume after a PUT whose answer was not read, a
            # retry of a failed import, a cycle importing again) wrote the same file names, and
            # the copy of the appliance before the first import was replaced by one which may
            # already hold the imported file. The first backup stays alone in backup/, the one a
            # rollback reads (Get-UagRunExportFiles reads the files of backup/ itself, not its
            # folders); a later one goes to a folder of its own inside it (retry-<time>), which
            # the search of -JsonFolder skips with every 'backup' folder.
            $saveDir = $backupDir
            $earlier = @(if (Test-Path -LiteralPath $backupDir -PathType Container) { Get-ChildItem -LiteralPath $backupDir -File | Where-Object { $_.Name -match '-settings-\d{8}-\d{6}\.json$' } | Sort-Object Name })
            if ($earlier.Count -gt 0) {
                $sub = "retry-$(Get-Date -Format 'yyyyMMdd-HHmmss')"; $n = 1
                while (Test-Path -LiteralPath (Join-Path $backupDir $sub)) { $n++; $sub = "retry-$(Get-Date -Format 'yyyyMMdd-HHmmss')-$n" }
                $saveDir = Join-Path $backupDir $sub
                Write-UiNote "    an earlier backup of this row in this run folder is kept as it is: it holds the appliance before the first import attempt, and a rollback reads it; this backup goes to $sub/ inside it"
            }
            $bk = Save-UagApplianceBackup -Auth $auth -Settings $live.Object -Dir $saveDir -HostToken $hostToken -Name $Row.Name -Options $Context.BackupOptions
            foreach ($f in $bk.Files) { $files.Add($f) }
            # The backup a rollback takes: the first one of the row when there is one.
            $backupJson = if ($earlier.Count -gt 0) { $earlier[0].FullName } else { $bk.JsonPath }
            Write-UiText "    backup saved: $($bk.Files.Count) file(s) under $(Format-UiRunPath -Text $saveDir -RunDir ([string]$Context.RunDir))"
            foreach ($l in @($bk.Lines | Where-Object { $_ -like '[[]warn]*' -or $_ -like '*FAILED*' })) { Write-UiNote "      $(Format-UiRunPath -Text $l -RunDir ([string]$Context.RunDir))" }
            Write-UagRowWarningEntries -Name ([string]$Row.Name) -Lines @($bk.Lines) -Stage 'backup' -What 'pre-change backup of'
            # 0.11.22: a part this import is about to overwrite and the backup could not read would be
            # held in no file afterwards. Only the backup a rollback takes counts: the first one of the
            # row. An incomplete one leaves its place, so the backup of the next attempt becomes the first.
            $side = -not [bool]$Context.NoSideObjects
            $unread = @(if ($earlier.Count -eq 0) {
                Get-UagUnreadImportParts -FailedReads @(Get-UagProp $bk 'FailedReads') `
                    -Methods @(if ($side) { foreach ($p in @($Row.AuthMethodFiles)) { [regex]::Match([string]$p, '-authmethod-(certificate-auth|securid-auth|radius-auth)-').Groups[1].Value } }) `
                    -Ssh:($side -and (Get-UagSshKeys -Settings $Row.Object).Count -gt 0) -SpMetadata:(@(Get-UagListItems (Get-UagProp $Row.Object 'serviceProviderMetadataList')).Count -gt 0)
            })
            if ($unread.Count -gt 0) {
                $aside = Move-UagIncompleteBackup -BackupDir $backupDir
                $files.Clear(); foreach ($f in @(Get-ChildItem -LiteralPath $aside -File)) { $files.Add($f.FullName) }
                $backupJson = Join-Path $aside (Split-Path -Leaf $backupJson)
                throw "the backup lacks what this import would overwrite: $($unread -join '; '). Nothing was sent; the incomplete backup is under import/$stem/backup/$(Split-Path -Leaf $aside). Resume when the appliance answers$(if (@($unread | Where-Object { $_ -notlike 'the uploaded service-provider*' }).Count) { ', or import with -NoSideObjects, which leaves the authentication methods and the ssh keys as they are' }). Appliance unchanged."
            }
        }

        # 2. Identity match (-AllowCrossAppliance).
        $step = 'identity'
        $d = @(if ($resumePut) { @() } else { Compare-UagIdentity -FileSettings $Row.Object -LiveSettings $live.Object })
        if ($resumePut) { $cross = [bool](Get-UagProp $resumePut 'cross') }
        # 0.11.22: no field held a value on both sides, so nothing says whose export the file is.
        $unmatched = ($d.Count -eq 1 -and [string]$d[0] -like 'nothing to compare*')
        if ($d.Count -gt 0) {
            if (-not $Context.AllowCrossAppliance) {
                if ($unmatched) { throw "the file cannot be matched to this appliance ($($d[0])). Pass -AllowCrossAppliance once you made sure by hand which appliance the file belongs to (read -Help, IDENTITY MATCH AND DISASTER RECOVERY). Appliance unchanged." }
                throw "the file is not an export of this appliance ($($d -join '; ')). Pass -AllowCrossAppliance for a disaster-recovery import into another appliance (read -Help, IDENTITY MATCH AND DISASTER RECOVERY). Appliance unchanged."
            }
            $cross = $true
            if ($unmatched) { Write-RowWarning -Indent '    ' -Message "$($Row.Name): importing an export which cannot be matched to this appliance ($($d[0])) with -AllowCrossAppliance" }
            else { Write-RowWarning -Indent '    ' -Message "$($Row.Name): importing another appliance's export ($($d -join '; ')) with -AllowCrossAppliance" }
            Write-UagCrossApplianceNotes -FileSettings $Row.Object -LiveSettings $live.Object
        }

        # 3. Admin SAML lockout guard (enable transition, IdP or metadata change).
        $step = 'admin-saml'
        $samlPlan = Get-UagAdminIdpMetadataPlan -FileSettings $Row.Object -LiveSettings $live.Object
        $samlWhy = $samlPlan.Reason
        $samlOff = [bool]$samlPlan.Off
        if ($resumePut) {
            # The guard ran before the first PUT; the appliance holds the file now.
            $samlWhy = [string](Get-UagProp $resumePut 'adminSamlChange')
            $samlOff = [bool](Get-UagProp $resumePut 'adminSamlOff')
        } elseif ($samlWhy) {
            if (-not $Context.AllowAdminSamlChange) {
                throw "admin SAML change: $samlWhy. This run could lose its access to the appliance (recovery: 'adminreset --adminSaml' on the console). Pass -AllowAdminSamlChange to accept it. Appliance unchanged."
            }
            Write-RowWarning -Indent '    ' -Message "$($Row.Name): admin SAML change accepted with -AllowAdminSamlChange: $samlWhy"
        }
        $idpNotes = [System.Collections.Generic.List[string]]::new()
        # 0.11.22: the two keys the guard above does not judge. A warning, never a refusal.
        $loginKeys = @(if (-not $resumePut) { Get-UagAdminSamlLoginKeyChanges -FileSettings $Row.Object -LiveSettings $live.Object })
        if ($loginKeys.Count -gt 0) {
            Write-RowWarning -Indent '    ' -Message "$($Row.Name): the import changes what the appliance presents to the identity provider of its admin login: $($loginKeys -join ', '). The identity provider must accept the new value, or the admin SAML login fails while the local admin is off: prove the login from a second browser right after the import (recovery: 'adminreset --adminSaml' on the appliance console)"
            $idpNotes.Add("admin SAML login keys changed: $($loginKeys -join ', ')")
        }
        if ($samlPlan.KeepLive) {
            # 0.8.17: the same IdP, the file's copy CA:TRUE, the appliance's CA:FALSE
            # (the repaired metadata of UAG-14582): the body keeps the appliance's own.
            if (Merge-UagAdminIdpMetadataFromLive -FileSettings $Row.Object -LiveSettings $live.Object -EntityId $samlPlan.EntityId) {
                $Row.Text = $Row.Object | ConvertTo-Json -Depth 100
                Write-UiNote "    $($samlPlan.Note)"
                $idpNotes.Add("admin IdP '$($samlPlan.EntityId)' metadata kept as the appliance holds it (the file's copy carries a CA:TRUE signing certificate, UAG-14582)")
            } else { Write-RowWarning -Indent '    ' -Message "$($Row.Name): the admin IdP metadata could not be taken from the appliance; the file's copy is sent as is" }
        } elseif ($samlPlan.Note) { Write-UiText "    $($samlPlan.Note)" }
        # 3b. The IdP metadata repair offer (UAG-14582, section F2), on the body
        #     about to be sent: a CA:TRUE signing certificate of the admin IdP is
        #     re-wrapped with consent (-RepairIdpMetadata, or yes at the one
        #     question of the run). Without it an import changing the admin SAML
        #     login is refused here, at the step admin-saml, and an import into an
        #     appliance holding the same certificate goes on with a warning. Not
        #     on a resume past the PUT: the appliance holds the body of the first
        #     attempt, and the merge above takes its re-wrapped copy.
        if (-not $resumePut) {
            $idpFix = Invoke-UagImportIdpRepair -Row $Row -Context $Context -Auth $auth -SamlPlan $samlPlan -Dir $dir -HostToken $hostToken
            foreach ($f in @($idpFix.Files)) { $files.Add($f) }
            foreach ($n in @($idpFix.Notes)) { $idpNotes.Add($n) }
        }

        # 4. The auth-method side objects, before the aggregate (an edge
        #    service may name a method the target does not have yet).
        $step = 'auth-methods'
        # 0.11.22: written once, right before the first PUT of this row (see the header).
        $running = @{ Written = $false }
        $markRunning = {
            if ($running.Written -or -not ($Context.ContainsKey('RecordPut') -and $Context.RecordPut)) { return }
            $running.Written = $true
            $null = Write-UagState -RunDir $Context.RunDir -Row $Row -State $(if ($Context.ContainsKey('RunningState') -and $Context.RunningState) { [string]$Context.RunningState } else { 'pending' }) -Step 'import' -Result 'running' `
                        -Detail "in progress when the run stopped: the appliance may have been changed; its backup is under import/$stem/backup" -Files @($backupJson)
        }
        $amNotes = [System.Collections.Generic.List[string]]::new()
        if ($resumePut) { $null = $amNotes }
        elseif (-not $Context.NoSideObjects -and @($Row.AuthMethodFiles).Count -gt 0) {
            foreach ($amPath in @($Row.AuthMethodFiles)) {
                $m = [regex]::Match((Split-Path -Leaf $amPath), '-authmethod-(certificate-auth|securid-auth|radius-auth)-').Groups[1].Value
                & $markRunning
                $res = Import-UagAuthMethod -Auth $auth -Method $m -Path $amPath -Dir $dir -Stem $stem
                foreach ($f in $res.Files) { $files.Add($f) }
                $sideDiff += $res.Diff.Count
                $amNotes.Add("$m $(if ($res.Existed) { 'updated' } else { 'created' }), diff=$($res.Diff.Count)$(if ($res.Masked.Count) { ", masked=$($res.Masked.Count)" })")
                Write-UiText "    auth method $m $(if ($res.Existed) { 'updated' } else { 'created' }) and read back: $(if ($res.Diff.Count -eq 0) { 'equal' } else { "$($res.Diff.Count) difference(s)" })$(if ($res.Masked.Count) { "; $($res.Masked.Count) masked secret(s) ($(if ($res.Existed) { 'kept by the appliance' } else { 'EMPTY on this appliance, enter them again' }))" })"
                foreach ($dl in ($res.Diff | Select-Object -First 5)) { Write-UiText "      $dl" }
            }
        } elseif ($Context.NoSideObjects) { Write-UiNote '    side objects skipped (-NoSideObjects)' }

        # 5. Body.
        $step = 'body'
        $body = $Row.Text
        $sentObj = $Row.Object
        if ($Row.QuiesceMode -eq $true) {
            if ($Context.ClearQuiesceMode) {
                $Row.Object.systemSettings.quiesceMode = $false
                $body = $Row.Object | ConvertTo-Json -Depth 100
                $sentObj = $Row.Object
                Write-UiNote '    quiesceMode set to false in the body (-ClearQuiesceMode)'
            } else {
                Write-UiNote '    WARNING: the body carries quiesceMode=true; the appliance will be quiesced after the import'
            }
        }
        # 5b. Kerberos realms the appliance already holds are left out of the
        #     body (0.8.8): the PUT refuses a duplicate realm and flags the whole
        #     response (UAGE00052); the read-back is still compared with the file,
        #     so a realm held with other settings shows as a difference.
        $realmNotes = [System.Collections.Generic.List[string]]::new()
        $overlap = @(if ($resumePut) { @() } else { Get-UagStoredRealmOverlap -FileSettings $sentObj -LiveSettings $live.Object })
        if ($overlap.Count -gt 0) {
            foreach ($ov in $overlap) {
                if ($ov.Same) {
                    Write-UiNote "    Kerberos realm '$($ov.Name)' is already on the appliance with the same settings; left out of the body (the appliance refuses a duplicate realm, UAGE00052)"
                    $realmNotes.Add("realm '$($ov.Name)' already held, left out")
                } else {
                    Write-UiWarn "    [warn] Kerberos realm '$($ov.Name)' is already on the appliance with other settings ($($ov.Differences -join ', ')); left out of the body: an import cannot change a stored realm (UAGE00052). Change it in the Admin UI (Advanced Settings, Realm Settings); the read-back lists the difference."
                    $realmNotes.Add("realm '$($ov.Name)' already held with other settings ($($ov.Differences -join ', ')), left out; change it in the Admin UI")
                }
            }
            $body = (Get-UagSettingsWithoutRealms -Settings $sentObj -Names @($overlap | ForEach-Object Name)) | ConvertTo-Json -Depth 100
        }

        # 6. PUT the aggregate.
        $step = 'import'
        $notes = [System.Collections.Generic.List[string]]::new()
        if ($resumePut) {
            $putStatus = [int](Get-UagProp $resumePut 'status')
            $putFile = [string](Get-UagProp $resumePut 'file')
            if ($putFile -and (Test-Path -LiteralPath $putFile -PathType Leaf)) { $files.Add($putFile) }
            $notes.Add("resumed after the PUT accepted at $(Get-UagProp $resumePut 'at') (not sent again)")
        } else {
            & $markRunning
            $put = Invoke-UagAuthRequest -Auth $auth -Method PUT -Uri "$base/rest/v1/config/settings" -Body $body -TimeoutSec $Context.TimeoutSec
            # 0.11.6: set the moment the appliance accepted the PUT,
            # before anything else can fail; the result hands it back as PutStatus.
            $putStatus = [int]$put.StatusCode
            $putFile = Join-Path $dir "$stem.put-response.json"
            Write-Utf8File -Path $putFile -Text $put.Content
            $files.Add($putFile)
            if ($Context.ContainsKey('RecordPut') -and $Context.RecordPut) {
                # 0.10.1: the PUT is accepted (2xx); a -Resume after a later
                # failure goes on at the settle poll instead of sending it again.
                $null = Write-UagState -RunDir $Context.RunDir -Row $Row -Extra @{ importPut = [ordered]@{ at = (Get-Date).ToString('o'); status = $putStatus; file = $putFile; backup = $backupJson; adminSamlChange = [string]$samlWhy; adminSamlOff = [bool]$samlOff; cross = [bool]$cross } }
            }
            $putChk = Test-UagSettingsStructure -Json $put.Content
            if ($putChk.Ok) {
                $err = Get-UagSettingsFlag -Settings $putChk.Object -Path 'hasErrorHappened'
                foreach ($w in (Get-UagWarnMessages $putChk.Object)) {
                    $notes.Add($w)
                    $tag = if ($w -like 'UAGW00384*') { ' (expected: the OVF network block cannot be modified by an import)' } else { '' }
                    Write-UiNote "    appliance warning: $w$tag"
                }
                if ($err -eq $true) {
                    # 0.8.6, seen live: the appliance applies the body section by section and
                    # sets the flag when one section is refused (a duplicate Kerberos realm,
                    # a uagName with an underscore), while warnMessages stays empty; only its
                    # admin.log names the section. The read-back below decides what the
                    # appliance holds now.
                    $flagged = "the appliance answered HTTP $($put.StatusCode) with hasErrorHappened=true$(if ($notes.Count) { ": $($notes -join '; ')" } else { ' and no message' }); it applies the body section by section and refused at least one section (its admin.log names it: UAGW00384 lines); the read-back decides"
                    $notes.Add('hasErrorHappened=true (a refused section; admin.log names it)')
                    Write-UiWarn "    [warn] $flagged"
                }
            } else {
                $notes.Add("PUT response is not an aggregate: $($putChk.Problems -join '; ')")
                Write-RowWarning -Indent '    ' -Message "$($Row.Name): the PUT response is not the settings aggregate ($($putChk.Problems -join '; ')); the read-back decides"
            }
            if ($putChk.Ok -and (Get-UagSettingsFlag -Settings $putChk.Object -Path 'hasErrorHappened') -eq $true) { Write-UiNote "    PUT answered HTTP $($put.StatusCode) with the error flag; settle poll and read-back follow" }
            else { Write-UiOk "    PUT accepted (HTTP $($put.StatusCode))" }
        }
        foreach ($rn in $realmNotes) { $notes.Add($rn) }
        foreach ($rn in $idpNotes) { $notes.Add($rn) }

        # 7. Settle poll.
        $step = 'settle'
        if ($Context.SettleTimeoutMinutes -gt 0) {
            Write-UiText "    waiting for every edge service to report RUNNING $($Context.SettleStableCount) time(s) in a row (up to $($Context.SettleTimeoutMinutes) min)..."
            $expected = Get-UagEnabledServiceCount -Settings $sentObj
            Write-UiText "    the body enables $expected edge service(s); all of them must report RUNNING"
            $settled = Wait-UagSettled -Auth $auth -TimeoutMinutes $Context.SettleTimeoutMinutes -Stable $Context.SettleStableCount -PollSeconds $Context.SettlePollSeconds -ExpectedServices $expected
            if ($settled) { Write-UiOk '    settled' } else { Write-UiNote "    not settled within $($Context.SettleTimeoutMinutes) min" }
        }

        # 8. The admin SAML second-session proof.
        if ($samlWhy -and $samlOff) {
            # 0.10.1: admin SAML turned off by the file. The proof is a second
            # session of the local admin (JWT, the default login) with the
            # run's credential; a row without one gets the warning only.
            $step = 'admin-saml-proof'
            $offMode = if ($mode -eq 'SAML') { 'JWT' } else { $mode }
            if ($null -eq $Context.Credential) {
                Write-UiWarn "    admin SAML is off after this import and no local admin credential was given to prove the local admin login: sign in to the Admin UI now; the appliance console holds the recovery (adminpwd, adminreset --help)."
                $notes.Add('admin SAML turned off; the local admin login is not proven (no credential)')
            } elseif (Test-UagSecondLogin -BaseUri $base -Credential $Context.Credential -Mode $offMode -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck) {
                Write-UiOk '    a local admin session opens after admin SAML was turned off'
            } else {
                Write-UiWarn "    a local admin session does not open after admin SAML was turned off: no login method may be left. This session stays open; sign in to the Admin UI now and enable the local admin, or use the appliance console (adminpwd, adminreset --help)."
                $notes.Add('local admin login not working after admin SAML was turned off')
            }
        } elseif ($samlWhy) {
            $step = 'admin-saml-proof'
            if ($mode -eq 'SAML') {
                Write-UiNote '    this row is managed through SAML already; the local admin proof does not apply'
            } elseif (Test-UagSecondLogin -BaseUri $base -Credential $Context.Credential -Mode $mode -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck) {
                Write-UiOk '    a second local admin session still opens after the admin SAML change'
            } else {
                Write-UiWarn "    a second local admin session no longer opens: the import disabled the local admin. This session stays open; verify the SAML login now, and keep the recovery at hand: 'adminreset --adminSaml' on the appliance console."
                $notes.Add('local admin login lost after the admin SAML change')
            }
        }

        # 9. Read-back and compare.
        $step = 'read-back'
        $after = Get-UagAggregate -Auth $auth
        $rbFile = Join-Path $dir "$stem.readback.json"
        Write-Utf8File -Path $rbFile -Text $after.Text
        $files.Add($rbFile)
        # 0.11.22: the appliance before the import: the first backup of the row (a second attempt and
        # a resume past the PUT find an appliance which may hold the file already), else the aggregate
        # read above. A backup which cannot be read leaves the additions unjudged, as before.
        $before = $live.Object
        if ($resumePut -or $earlier.Count -gt 0) {
            $before = $null
            if ($backupJson -and (Test-Path -LiteralPath $backupJson -PathType Leaf)) { try { $before = Read-Utf8File -Path $backupJson | ConvertFrom-Json -Depth 100 } catch { $before = $null } }
        }
        $cmp = Compare-UagImportReadback -Sent $sentObj -Stored $after.Object -SideObjects:(-not $Context.NoSideObjects) -Before $before -Fresh:([bool]($Context.ContainsKey('FreshAppliance') -and $Context.FreshAppliance))
        $diff = @($cmp.Diff)
        foreach ($n in $cmp.Notes) { $notes.Add($n); Write-UiNote "    $n" }
        $diffCount = $diff.Count
        $diffFile = Join-Path $dir "$stem.diff.txt"
        Write-Utf8File -Path $diffFile -Text ((@("# $($Row.Name): differences between the file sent and the read-back ($($diff.Count))") + @($diff) + @($cmp.Notes | ForEach-Object { "# note: $_" })) -join [Environment]::NewLine)
        $files.Add($diffFile)
        if ($diff.Count -gt 0) {
            Write-UiNote "    read-back differs from the file on $($diff.Count) path(s); see $(Format-UiRunPath -Text $diffFile -RunDir ([string]$Context.RunDir))"
            foreach ($dl in ($diff | Select-Object -First 8)) { Write-UiText "      $dl" }
        } else { Write-UiOk '    read-back equals the file' }

        # 10. The ssh* keys through /v1/config/system, read back.
        $step = 'system-ssh'
        if (-not $Context.NoSideObjects) {
            $ssh = Import-UagSystemSsh -Auth $auth -FileSettings $sentObj -Dir $dir -Stem $stem
            foreach ($f in $ssh.Files) { $files.Add($f) }
            if ($ssh.Skipped) { Write-UiNote "    ssh keys: $($ssh.Skipped)" }
            else {
                $sideDiff += $ssh.Diff.Count
                Write-UiText "    ssh keys applied through /v1/config/system ($($ssh.Applied -join ', ')) and read back: $(if ($ssh.Diff.Count -eq 0) { 'equal' } else { "$($ssh.Diff.Count) difference(s)" })"
                foreach ($dl in $ssh.Diff) { Write-UiText "      $dl" }
            }
        }

        $status = if (-not $settled) { 'ImportedNotSettled' } elseif (($diffCount + $sideDiff) -gt 0) { 'ImportedWithDifferences' } else { 'Imported' }
        $detail = "$(if ($cross) { 'cross-appliance; ' })HTTP $putStatus; diff=$diffCount; side diff=$sideDiff$(if ($amNotes.Count) { '; ' + ($amNotes -join '; ') })$(if ($notes.Count) { '; ' + ($notes -join '; ') })"
        if (-not $settled) { $detail += "; settle poll timed out after $($Context.SettleTimeoutMinutes) min: verify the appliance before the next change" }
    } catch {
        $status = 'FAILED'
        $detail = "step '$step': $($_.Exception.Message)$(if ($step -eq 'backup' -and -not $identity) { Get-UagConnectionHint -Message $_.Exception.Message })"
        # 0.11.6: a PUT whose answer the script
        # could not read. Invoke-UagRequest words a failure with no HTTP status '<Method> <Uri>
        # failed: ...' (a time limit, a lost connection, and also a connection refused before
        # anything was sent: the words do not tell them apart) and a 2xx answer with no JSON
        # 'Content-Type ... from <Method> ...'; the appliance may hold the file then, or not. A
        # refusal with a status (HTTP 4xx, 5xx, a redirect) is an answer: not accepted. The
        # caller reads PutUnanswered; the detail of the step says it and does not call the PUT sent.
        if ($step -eq 'import' -and $putStatus -eq 0 -and -not $resumePut -and [string]$_.Exception.Message -match "^(PUT \S+ failed: |Content-Type '[^']*' from PUT )") {
            $putUnanswered = $true
            $detail += ' The PUT got no answer the script could read (a time limit, a lost or refused connection): the appliance may hold the file, or not.'
        }
        Write-ErrorEntry -Message "    [FAILED] $($Row.Name) at step '$step': $($_.Exception.Message)$(if ($step -eq 'backup' -and -not $identity) { Get-UagConnectionHint -Message $_.Exception.Message })" -Stage $step -Record $_
        if ($step -in @('auth-methods', 'import', 'settle', 'admin-saml-proof', 'read-back', 'system-ssh')) { Write-UiNote "    The appliance may be changed. Backup for a rollback: $backupJson" }
    } finally {
        Close-UagAuth -Auth $auth
        $script:UagLiftedAuth = $null
    }
    return [pscustomobject]@{
        Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port
        Status = $status; Step = $step; Detail = (Protect-Text $detail); Files = @($files); Identity = $identity; Backup = $backupJson
        DiffCount = $diffCount; SideDiff = $sideDiff; Settled = $settled
        DurationSec = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1); Log = @($script:UagLiftedLog | ForEach-Object { Protect-Text $_ })
        # 0.11.6: the HTTP status of the aggregate PUT the appliance
        # accepted, in this call or, on a resume past it, in the earlier one; 0 when the import
        # ended before its PUT was accepted (the appliance holds nothing of the file's aggregate).
        PutStatus = [int]$putStatus
        # $true when the PUT of this call got no answer the script could read, sent or not (never
        # with a PutStatus above 0).
        PutUnanswered = [bool]$putUnanswered
    }
}

function Get-UagImportBackupOptions {
    # The options of the pre-change backup of an import (0.11.6): always the complete export, as the
    # cycle's own export is. Before 0.11.6 the Export switches -NoIni,
    # -NoCertificates, -NoSamlMetadata and -SamlSpHostName shaped this backup,
    # while the run printed "[ignored] ...: an Export switch." for each of them
    # and the help promised "the full backup of Export"; a backup with pieces
    # left out is a weaker rollback. -Redact and -AdminUIINI were never taken.
    param([Parameter(Mandatory)][string]$Stamp, [int]$TimeoutSec)
    return @{ Stamp = $Stamp; TimeoutSec = $TimeoutSec; Redact = $false; AdminUIINI = $false; NoCertificates = $false
              NoSamlMetadata = $false; SamlSpHostName = ''; NoIni = $false }
}

function Invoke-UagImportMode {
    # Import for every planned row, one appliance at a time; the run stops
    # at the first failure unless -ContinueOnError; -Resume skips appliances
    # already imported with an empty diff. Rows without a file are reported.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [AllowEmptyCollection()][object[]]$NoJson = @(), [Parameter(Mandatory)][string]$RunDir,
          [pscredential]$Cred, [Parameter(Mandatory)][string]$Stamp, [bool]$Resuming)
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($m in @($NoJson)) {
        $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $m.Name; Environment = $m.Environment; Fqdn = $m.Fqdn; Step = 'import'; Result = 'noJson'; DurationSec = 0; Files = @(); Detail = 'no export file for this appliance; appliance unchanged'; Timestamp = (Get-Date -Format 's') })))
    }
    $ctx = @{ RunDir = $RunDir; Credential = $Cred; SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); Browser = [string]$Browser; InProcess = $true; Stamp = $Stamp; TimeoutSec = $script:RequestTimeout; SkipCertificateCheck = [bool]$SkipCertificateCheck
              AllowCrossAppliance = [bool]$AllowCrossAppliance; AllowAdminSamlChange = [bool]$AllowAdminSamlChange; ClearQuiesceMode = [bool]$ClearQuiesceMode
              NoSideObjects = [bool]$NoSideObjects; SettleTimeoutMinutes = [int]$SettleTimeoutMinutes; SettleStableCount = [int]$SettleStableCount; SettlePollSeconds = [int]$SettlePollSeconds
              BackupOptions = (Get-UagImportBackupOptions -Stamp $Stamp -TimeoutSec $script:RequestTimeout)
              RecordPut = $true }
    $halt = $false; $i = 0
    foreach ($row in @($Rows)) {
        $i++
        if ($Resuming) {
            $st = Get-UagState -RunDir $RunDir -Name $row.Name
            if ($st -and $st.state -in @('imported', 'importedWithDifferences')) {
                # The PUT was accepted earlier in this run: a second PUT would
                # restart the services again. Differences and a settle timeout
                # are for the operator to review (the diff file, Verify).
                $why = if ($st.state -eq 'imported') { 'imported earlier in this run; skipped' } else { "imported earlier in this run ($($st.steps.import.result)); review import/$($row.Name)/ before another import; skipped" }
                Write-UiText "  [resume] $($row.Name): $why"
                $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $row.Name; Environment = $row.Environment; Fqdn = $row.Fqdn; Step = 'import'; Result = 'skipped'; DurationSec = 0; Files = @($st.steps.import.files); Detail = "already $why"; Timestamp = (Get-Date -Format 's') })))
                continue
            }
        }
        # 0.10.1: a row whose PUT was accepted in an earlier attempt of this
        # run (the record importPut) goes on at the settle poll; the PUT is
        # not sent again (Invoke-UagImportRow, ResumePut).
        $rowCtx = $ctx
        if ($Resuming) {
            $st = Get-UagState -RunDir $RunDir -Name $row.Name
            $rec = if ($st) { Get-UagProp $st 'importPut' } else { $null }
            if ($null -ne $rec -and $st.state -notin @('imported', 'importedWithDifferences')) {
                $rowCtx = $ctx.Clone(); $rowCtx['ResumePut'] = $rec
            }
        }
        if ($halt) {
            $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $row.Name; Environment = $row.Environment; Fqdn = $row.Fqdn; Step = 'import'; Result = 'notAttempted'; DurationSec = 0; Files = @(); Detail = 'stopped after an earlier failure (-ContinueOnError carries on; -Resume picks up here)'; Timestamp = (Get-Date -Format 's') })))
            continue
        }
        Write-UiStepHead -Lead "[$i/$(@($Rows).Count)] $($row.Name)" -Step 'import' -Remark "-> $($row.Fqdn):$($row.Port)"
        $o = Invoke-UagImportRow -Row $row -Context $rowCtx
        $result = switch ($o.Status) { 'Imported' { 'ok' } 'ImportedWithDifferences' { 'differences' } 'ImportedNotSettled' { 'notSettled' } default { 'failed' } }
        $state = switch ($o.Status) { 'Imported' { 'imported' } 'ImportedWithDifferences' { 'importedWithDifferences' } 'ImportedNotSettled' { 'importedWithDifferences' } default { 'failed' } }
        $null = Write-UagState -RunDir $RunDir -Row $row -State $state -Step 'import' -Result $result -Detail $o.Detail -Files $o.Files -Identity $o.Identity -ErrorText $(if ($result -eq 'failed') { $o.Detail } else { '' })
        foreach ($l in @($o.Log)) { Write-UagRunLog -RunDir $RunDir -Text "import $($row.Name) $l" }
        Write-UagRunLog -RunDir $RunDir -Text "import $($row.Name) $($o.Status) step=$($o.Step) $($o.Detail)"
        if ($result -eq 'failed' -or $result -eq 'notSettled') { if (-not $ContinueOnError) { $halt = $true } }
        $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $row.Name; Environment = $row.Environment; Fqdn = $row.Fqdn; Step = 'import'; Result = $result; DurationSec = $o.DurationSec; Files = $o.Files; Detail = $o.Detail; Timestamp = (Get-Date -Format 's') })))
    }
    return @($results)
}

# =============================================================================
#  SECTION F2 - The IdP metadata repair offer (UAG-14582)
# =============================================================================
# UAG 26.06 to 26.09.0 drop an IdP signing certificate marked Basic Constraints
# CA:TRUE in the admin SAML provider (UAG-14582, unchanged in 26.09). Since
# 0.11.17 the rule stops there: Omnissa's release notes list UAG-14582 as
# resolved in 26.09.1, and a lab appliance of 26.09.1 took the original
# metadata in place; a fresh deployment of 26.09.1 is not yet proven in the
# lab (docs/NOT-YET-PROVEN.md, 1116-1), so its dry run says so.
# The admin SAML login then fails while the local admin is off: a lockout.
# Repair-UagIdpMetadata.ps1 (a companion tool) re-wraps such a certificate as CA:FALSE
# over the SAME public key, signed by a throwaway RSA key which lives in
# memory only. Its functions are lifted by copy (sub-section R1 of the lifted
# region); the functions below offer the re-wrap inside the suite. The four
# rules:
#   1. Lifted by copy: the tool is never imported and never changed.
#   2. Offered at Export, at Import and in the dry run of Deploy and Cycle.
#   3. An unattended run refuses, where going on would cause the lockout,
#      unless -RepairIdpMetadata is given.
#   4. The re-wrapped copy goes into the run folder. The administrator's INI,
#      metadata file and export files are never written.
# Nothing secret is read or written here: a certificate is public material,
# and the private key of the identity provider is never involved.
# What triggers the offer: a certificate marked CA:TRUE, outside any XML
# Signature block, whose KeyDescriptor use is not 'encryption' (a signing
# certificate, the one the provider drops; the lifted inventory reads a
# KeyDescriptor without a use the same way). Once triggered, the re-wrap
# covers every CA:TRUE certificate outside a Signature block, as the tool
# does.

# The consent of one run: Switch is -RepairIdpMetadata (main sets it; a resumed
# run takes it back from its manifest), Answer the answer to the one question
# of the run ($null while the question was not asked), NoteShown whether the
# interim note was printed. One table, so a test puts it back in one line.
$script:UagIdpRepair = @{ Switch = $false; Answer = $null; NoteShown = $false }

function Test-UagIdpRepairRelease {
    # $true for a release whose admin SAML provider drops a CA:TRUE IdP
    # signing certificate (UAG-14582): 26.06 to 26.09.0, and a release which
    # cannot be read (the safe side). 0.11.17: 26.09.1 and later take such a
    # certificate (UAG-14582 resolved in 26.09.1), so the patch level counts:
    # -Release is uagVersion of the stats ('26.09.1'), the Full form of an OVA
    # name (YY.MM.P), YY.MM (patch 0, as check 3 reads a uagVersion with no
    # third number) or a bare YYMM: the lifted Get-UagVersion reads them.
    param([AllowNull()][AllowEmptyString()][string]$Release)
    if ([string]::IsNullOrWhiteSpace($Release)) { return $true }
    $v = Get-UagVersion -Stats ([string]$Release)
    if ($null -eq $v) { return $true }
    $n = [int]$v.Release
    if ($n -lt 2606) { return $false }
    return (-not ($n -gt 2609 -or ($n -eq 2609 -and [int]$v.Patch -ge 1)))
}

function Test-UagIdpReleaseFixed {
    # 0.11.17: $true for a release read without doubt as 26.09.1 or later,
    # where the admin SAML provider takes a CA:TRUE IdP signing certificate
    # (UAG-14582 resolved). The dry run of such an OVA deploys the metadata as
    # it is, with one warning while a fresh deployment is not yet proven.
    param([AllowNull()][AllowEmptyString()][string]$Release)
    if ([string]::IsNullOrWhiteSpace($Release)) { return $false }
    $v = Get-UagVersion -Stats ([string]$Release)
    if ($null -eq $v) { return $false }
    return ([int]$v.Release -gt 2609 -or ([int]$v.Release -eq 2609 -and [int]$v.Patch -ge 1))
}

function Get-UagIdpRepairConsent {
    # Whether this run may re-wrap a CA:TRUE IdP signing certificate: with
    # -RepairIdpMetadata always; else the answer to ONE question per run,
    # asked only when -MayAsk says a person may be asked (by default
    # Test-UagGuide: a console, and no -NoGuide), taken on the whole word yes
    # alone, and remembered for the rest of the run, a no included. With
    # nobody to ask there is no consent, and nothing is remembered. -About is
    # one sentence naming what was found, printed above the question.
    param([string]$About = '', [bool]$MayAsk = [bool](Test-UagGuide))
    $s = $script:UagIdpRepair
    if ($s['Switch']) { return $true }
    if ($null -ne $s['Answer']) { return [bool]$s['Answer'] }
    if (-not $MayAsk) { return $false }
    Write-UiBlank
    if ($About) { Write-UiText $About }
    Write-UiText ('UAG 26.06 to 26.09.0 drop an IdP signing certificate marked CA:TRUE from the admin SAML provider (UAG-14582, resolved in 26.09.1): the admin SAML login then fails while the local admin is off. ' +
        'The script can re-wrap such a certificate as CA:FALSE over the same public key, in a copy kept in the run folder; the INI, the metadata file, the export files and the identity provider stay as they are. ' +
        'The answer holds for every appliance of this run; the question is not asked again.')
    $s['Answer'] = [bool](Read-UiYesNo -Prompt 'Re-wrap the IdP signing certificate as CA:FALSE for this run?' -Explicit)
    return [bool]$s['Answer']
}

function Get-UagIdpRepairConsentOrigin {
    # Where the consent of this run comes from, for a plan line, a note and
    # the manifest: '-RepairIdpMetadata', the question answered yes, or ''
    # when there is none.
    if ($script:UagIdpRepair['Switch']) { return '-RepairIdpMetadata' }
    if ($script:UagIdpRepair['Answer'] -eq $true) { return 'yes at the re-wrap question of this run' }
    return ''
}

function Get-UagIdpRepairNote {
    # The interim note of the re-wrap, once per run: the text the first time,
    # '' afterwards.
    if ($script:UagIdpRepair['NoteShown']) { return '' }
    $script:UagIdpRepair['NoteShown'] = $true
    return 'the re-wrapped copy is an interim measure for UAG 26.06 to 26.09.0: UAG 26.09.1 and later take the metadata as the identity provider publishes it. Until the upgrade the copy has to be built again whenever the identity provider rotates its signing key (a new run with -RepairIdpMetadata)'
}

function Get-UagIdpRepairLine {
    # The facts of one re-wrap in one line: the IdP entity, the file, the
    # same public key, CA:FALSE and the expiry. -Result is the object of
    # Repair-UagIdpMetadataText (or of its file and base64 forms); -File and
    # -Output are file names, never a whole path.
    param([Parameter(Mandatory)]$Result, [string]$File = '', [string]$Output = '')
    $certs = @($Result.Certificates)
    $spki = if ($certs.Count -gt 0) { ([string]$certs[0].SpkiSha256).Substring(0, [math]::Min(16, ([string]$certs[0].SpkiSha256).Length)) + '...' } else { '' }
    $until = if ($certs.Count -gt 0 -and $certs[0].NotAfter) { ([datetime]$certs[0].NotAfter).ToUniversalTime().ToString('yyyy-MM-dd') } else { '' }
    $was = if ($certs.Count -gt 0 -and $certs[0].OriginalNotAfter) { ([datetime]$certs[0].OriginalNotAfter).ToUniversalTime().ToString('yyyy-MM-dd') } else { '' }
    $t = "IdP '$($Result.EntityId)'"
    if ($File) { $t += ", $File" }
    $t += ": $($Result.Replaced) certificate value(s) re-wrapped as CA:FALSE over the same public key"
    if ($spki) { $t += " (SPKI SHA-256 $spki)" }
    if ($until) { $t += ", valid until $until" }
    if ($was) { $t += " (the original until $was)" }
    if ($Output) { $t += "; the copy: $Output" }
    return $t
}

function Repair-UagIdpMetadataText {
    # The re-wrap of Repair-UagIdpMetadata.ps1 (its Invoke-Main) on
    # a text, with no console output, through the lifted blocks: every
    # X509Certificate site (Get-CertificateSites); a site inside an XML
    # Signature block is left alone; a certificate marked CA:TRUE gets a
    # replacement over the SAME public key (New-LeafWrappedCertificate:
    # CA:FALSE, digitalSignature, a throwaway issuer key); the values are
    # spliced in from the highest offset down, so no other character moves.
    # Before anything is returned the result is validated: well-formed XML
    # with DTDs prohibited, the entityID unchanged, the X509Certificate
    # element count unchanged, every re-wrapped site reading back CA:FALSE
    # with the same SubjectPublicKeyInfo hash, and the text equal outside
    # the certificate values. A failed validation throws; a half-made text is
    # never returned. -InspectOnly re-wraps nothing.
    # Returns Needed (a CA:TRUE certificate outside a Signature block),
    # SigningNeeded (one of them is no encryption-only certificate: the
    # trigger of the offer), Text (the repaired text; the input when nothing
    # is needed or with -InspectOnly), Replaced (the count of values
    # replaced), EntityId, HasSignature and Certificates (per certificate
    # re-wrapped, or to be: OriginalSubject, NewSubject, OriginalSha256,
    # NewSha256, SpkiSha256, NotAfter of the new certificate,
    # OriginalNotAfter and Use).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new text; nothing is written')]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [ValidateRange(1, 30)][int]$ValidityYears = 10, [switch]$InspectOnly)
    # The reason of a failure in a few words: the innermost exception (a .NET call reports its own failure wrapped).
    $why = { param($e) $x = $e.Exception; while ($x.InnerException) { $x = $x.InnerException }; return ([string]$x.Message).Trim().TrimEnd('.') }
    $inXml = $null
    try { $inXml = ConvertTo-XmlDocument -Text $Text } catch { throw "the IdP metadata is not well-formed XML ($(& $why $_))" }
    $dsNs = 'http://www.w3.org/2000/09/xmldsig#'
    $entityId = [string]$inXml.DocumentElement.GetAttribute('entityID')
    $inCount = [int]$inXml.GetElementsByTagName('X509Certificate', $dsNs).Count
    $hasSignature = [bool]($Text -match '<(?:[\w.\-]+:)?Signature\b')
    # The lifted function hands back one list; it is not wrapped in @() here.
    $sites = Get-CertificateSites -Text $Text
    $certs = [ordered]@{}   # the certificate value without blanks -> the facts of the certificate
    $held = [System.Collections.Generic.List[System.Security.Cryptography.X509Certificates.X509Certificate2]]::new()
    try {
        foreach ($s in $sites) {
            if ($s.InSignature) { continue }
            $key = [string]$s.Normalized
            if (-not $certs.Contains($key)) {
                $cert = $null
                try { $cert = ConvertTo-X509 -Der ([Convert]::FromBase64String($key)) }
                catch { throw "certificate value $($s.Site) of the IdP metadata does not decode as an X.509 certificate ($(& $why $_))" }
                $held.Add($cert)
                $state = Get-BasicConstraintState -Cert $cert
                $certs[$key] = [pscustomobject]@{ Cert = $cert; State = $state; Spki = (Get-SpkiHash -Cert $cert); Rewrap = ($state -eq 'CA:TRUE'); New = $null; NewB64 = ''
                                                  Uses = [System.Collections.Generic.List[string]]::new() }
            }
            if (-not $certs[$key].Uses.Contains([string]$s.Use)) { $certs[$key].Uses.Add([string]$s.Use) }
        }
        $todo = @($sites | Where-Object { -not $_.InSignature -and $certs[[string]$_.Normalized].Rewrap })
        $signing = @($todo | Where-Object { [string]$_.Use -ine 'encryption' })
        $out = $Text
        $replaced = 0
        if ($todo.Count -gt 0 -and -not $InspectOnly) {
            foreach ($key in @($certs.Keys)) {
                $info = $certs[$key]
                if (-not $info.Rewrap) { continue }
                $new = $null
                try { $new = New-LeafWrappedCertificate -Cert $info.Cert -SubjectDn (Get-DefaultSubject -Cert $info.Cert) -Years $ValidityYears -IssuerDn $script:UagIdpRepairIssuerDn }
                catch { throw "the re-wrapped certificate cannot be built ($(& $why $_))" }
                $held.Add($new)
                if ((Get-SpkiHash -Cert $new) -ne $info.Spki) { throw 'the public key changed during the re-wrap: the signatures of the identity provider would not verify. Nothing is returned' }
                if ((Get-BasicConstraintState -Cert $new) -ne 'CA:FALSE') { throw 'the re-wrapped certificate did not come out CA:FALSE. Nothing is returned' }
                $info.New = $new
                $info.NewB64 = [Convert]::ToBase64String($new.RawData)
            }
            # The splice, from the highest offset down: the earlier offsets stay valid.
            foreach ($s in @($todo | Sort-Object ValueIndex -Descending)) {
                $out = $out.Substring(0, [int]$s.ValueIndex) + $certs[[string]$s.Normalized].NewB64 + $out.Substring([int]$s.ValueIndex + [int]$s.ValueLength)
                $replaced++
            }
            # The validation, before anything is returned.
            $outXml = $null
            try { $outXml = ConvertTo-XmlDocument -Text $out } catch { throw "the re-wrapped document is not well-formed XML ($(& $why $_)). Nothing is returned" }
            if (-not [string]::Equals([string]$outXml.DocumentElement.GetAttribute('entityID'), $entityId, [StringComparison]::Ordinal)) { throw 'the entity ID changed during the re-wrap. Nothing is returned' }
            $outCount = [int]$outXml.GetElementsByTagName('X509Certificate', $dsNs).Count
            if ($outCount -ne $inCount) { throw "the X509Certificate element count changed during the re-wrap ($inCount to $outCount). Nothing is returned" }
            $check = Get-CertificateSites -Text $out
            if ($check.Count -ne $sites.Count) { throw "the count of certificate values changed during the re-wrap ($($sites.Count) to $($check.Count)). Nothing is returned" }
            foreach ($s in $todo) {
                $after = @($check | Where-Object { $_.Site -eq $s.Site })[0]
                $c = $null
                try {
                    $c = ConvertTo-X509 -Der ([Convert]::FromBase64String([string]$after.Normalized))
                    if ((Get-BasicConstraintState -Cert $c) -ne 'CA:FALSE' -or (Get-SpkiHash -Cert $c) -ne $certs[[string]$s.Normalized].Spki) { throw 'the CA flag or the key' }
                } catch { throw "the read-back of certificate value $($s.Site) failed after the re-wrap ($(& $why $_)). Nothing is returned" }
                finally { if ($c) { $c.Dispose() } }
            }
            $strip = '(<(?:[\w.\-]+:)?X509Certificate\b[^>]*>)[^<]*'
            if (-not [string]::Equals(($Text -replace $strip, '$1'), ($out -replace $strip, '$1'), [StringComparison]::Ordinal)) { throw 'the document changed outside the certificate values during the re-wrap. Nothing is returned' }
        }
        $facts = @(foreach ($key in @($certs.Keys)) {
            $info = $certs[$key]
            if (-not $info.Rewrap) { continue }
            [pscustomobject]@{ OriginalSubject = [string]$info.Cert.Subject; NewSubject = $(if ($info.New) { [string]$info.New.Subject } else { '' })
                               OriginalSha256 = (Get-CertSha256 -Cert $info.Cert); NewSha256 = $(if ($info.New) { Get-CertSha256 -Cert $info.New } else { '' })
                               SpkiSha256 = [string]$info.Spki; NotAfter = $(if ($info.New) { $info.New.NotAfter } else { $null }); OriginalNotAfter = $info.Cert.NotAfter
                               Use = (@($info.Uses) -join ', ') }
        })
        return [pscustomobject]@{ Needed = ($todo.Count -gt 0); SigningNeeded = ($signing.Count -gt 0); Text = $out; Replaced = $replaced
                                  EntityId = $entityId; HasSignature = $hasSignature; Certificates = $facts }
    } finally {
        foreach ($c in $held) { if ($c) { $c.Dispose() } }
    }
}

function Repair-UagIdpMetadataFile {
    # The re-wrap of one metadata file (Repair-UagIdpMetadataText) with the
    # input's encoding, byte-order mark and line endings kept (the lifted
    # Read-TextDocument: UTF-8 with or without the mark, UTF-16). The input
    # is never written: -OutputPath is another file (its folder is created),
    # and the input path itself is refused. Without -OutputPath nothing is
    # written and the bytes of the copy are handed back (Bytes), for a
    # caller writing them later. Nothing is written when nothing is needed,
    # or with -InspectOnly.
    # Returns the object of Repair-UagIdpMetadataText with SourcePath,
    # OutputPath ('' when nothing was written), Written, Bytes (the copy,
    # $null when nothing is needed) and Sha256 (of the copy, lower case; ''
    # when nothing is needed).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'writes a new file next to an export or into the run folder, never the input; part of a run the caller confirmed')]
    param([Parameter(Mandatory)][string]$Path, [string]$OutputPath = '', [ValidateRange(1, 30)][int]$ValidityYears = 10, [switch]$InspectOnly)
    $inFull = (Resolve-Path -LiteralPath $Path).ProviderPath
    $doc = $null
    try { $doc = Read-TextDocument -Path $inFull } catch { throw "the metadata file is not UTF-8 or UTF-16 text ($(([string]$_.Exception.Message).Trim().TrimEnd('.')))" }
    $r = Repair-UagIdpMetadataText -Text ([string]$doc.Text) -ValidityYears $ValidityYears -InspectOnly:$InspectOnly
    $add = @{ SourcePath = $inFull; OutputPath = ''; Written = $false; Bytes = $null; Sha256 = '' }
    if ($r.Needed -and -not $InspectOnly) {
        $pre = [byte[]]$doc.Encoding.GetPreamble()
        $body = [byte[]]$doc.Encoding.GetBytes([string]$r.Text)
        $all = [byte[]]::new($pre.Length + $body.Length)
        [Array]::Copy($pre, 0, $all, 0, $pre.Length)
        [Array]::Copy($body, 0, $all, $pre.Length, $body.Length)
        $add['Bytes'] = $all
        $add['Sha256'] = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($all)).ToLowerInvariant()
        if ($OutputPath) {
            $outFull = [IO.Path]::GetFullPath((ConvertTo-UagIoPath $OutputPath))
            if ([string]::Equals($outFull, [IO.Path]::GetFullPath($inFull), [StringComparison]::OrdinalIgnoreCase)) { throw 'the output path is the input file: the source of a re-wrap is never written' }
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $outFull))
            [IO.File]::WriteAllBytes($outFull, $all)
            $add['OutputPath'] = $outFull; $add['Written'] = $true
        }
    }
    foreach ($k in $add.Keys) { $r | Add-Member -NotePropertyName $k -NotePropertyValue $add[$k] -Force }
    return $r
}

function Repair-UagIdpMetadataBase64 {
    # The re-wrap of the metadata of one entry of
    # idPExternalMetadataSettingsList (base64 of the XML, as the aggregate
    # carries it) for an import body: decode, re-wrap, encode. A UTF-8
    # byte-order mark at the start of the document is kept, a UTF-16
    # document leaves as it came, and a value which is the XML itself (no
    # base64) leaves as XML.
    # Returns the object of Repair-UagIdpMetadataText with Metadata (the
    # value for the body: the input when nothing is needed or with
    # -InspectOnly) and Bytes (the document re-wrapped, for a file; $null
    # when nothing is needed).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'returns a new value; nothing is written')]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Metadata, [ValidateRange(1, 30)][int]$ValidityYears = 10, [switch]$InspectOnly)
    # A value which is the XML itself: a byte-order mark character in front of it is set apart and put back.
    $mark = if ($Metadata.Length -gt 0 -and $Metadata[0] -eq [char]0xFEFF) { [string][char]0xFEFF } else { '' }
    $inline = $Metadata.Substring($mark.Length).TrimStart().StartsWith('<')
    $enc = [Text.UTF8Encoding]::new($false, $true)
    $pre = [byte[]]@()
    $text = $Metadata.Substring($mark.Length)
    if (-not $inline) {
        $bytes = $null
        try { $bytes = [Convert]::FromBase64String(($Metadata -replace '\s', '')) } catch { throw 'the metadata of the IdP entry is neither XML nor base64' }
        $skip = 0
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $skip = 3 }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = [Text.UnicodeEncoding]::new($false, $true, $true); $skip = 2 }
        elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = [Text.UnicodeEncoding]::new($true, $true, $true); $skip = 2 }
        if ($skip -gt 0) { $pre = [byte[]]$bytes[0..($skip - 1)] }
        try { $text = $enc.GetString($bytes, $skip, $bytes.Length - $skip) } catch { throw 'the metadata of the IdP entry does not decode as UTF-8 or UTF-16 text' }
    }
    $r = Repair-UagIdpMetadataText -Text $text -ValidityYears $ValidityYears -InspectOnly:$InspectOnly
    $value = $Metadata; $all = $null
    if ($r.Needed -and -not $InspectOnly) {
        $body = [byte[]]$enc.GetBytes([string]$r.Text)
        $all = [byte[]]::new($pre.Length + $body.Length)
        [Array]::Copy($pre, 0, $all, 0, $pre.Length)
        [Array]::Copy($body, 0, $all, $pre.Length, $body.Length)
        $value = if ($inline) { $mark + [string]$r.Text } else { [Convert]::ToBase64String($all) }
    }
    $r | Add-Member -NotePropertyName Metadata -NotePropertyValue $value -Force
    $r | Add-Member -NotePropertyName Bytes -NotePropertyValue $all -Force
    return $r
}

# ---- F2.2 Deploy and Cycle: the INI of the replacement -----------------------

function Get-UagIniAdminIdpSection {
    # The [IDPExternalMetadataN] section of the admin IdP of a parsed
    # deployment INI (ConvertFrom-UagIniLines or ConvertFrom-UagDeployIni),
    # or $null: [adminSAMLSettings] enable=true with an entityId; then the
    # section whose entityID key equals it, else the section whose
    # metadataXmlFile carries it as the entityID of its root element. A
    # relative metadataXmlFile resolves from -DeployDir, the uagdeploy
    # folder, as the module and the lint read it. The names compare without
    # regard to letter case. Returns Section, EntityId, File (the pointer as
    # the INI has it), FullPath and KeyEntity.
    param([Parameter(Mandatory)]$Ini, [string]$DeployDir = '')
    if ((Get-UagSectionValue -Ini $Ini -Section 'adminSAMLSettings' -Key 'enable') -ine 'true') { return $null }
    $entity = ([string](Get-UagSectionValue -Ini $Ini -Section 'adminSAMLSettings' -Key 'entityId')).Trim()
    if (-not $entity) { return $null }
    # The module reads [IDPExternalMetadata1] to [IDPExternalMetadata100] (uagdeploy.psm1 26.09, 4781 to 4783).
    $cands = @(foreach ($sec in @($Ini.Keys | Where-Object { [string]$_ -match '^(?i)IDPExternalMetadata\d{1,3}$' } | Sort-Object { [int](([string]$_) -replace '\D', '') })) {
        $number = [int](([string]$sec) -replace '\D', '')
        if ($number -lt 1 -or $number -gt 100 -or ([string]$sec) -ine "IDPExternalMetadata$number") { continue }
        $file = [string](Get-UagSectionValue -Ini $Ini -Section $sec -Key 'metadataXmlFile')
        if (-not $file) { continue }
        $full = if ([IO.Path]::IsPathRooted($file) -or -not $DeployDir) { $file } else { Join-Path $DeployDir $file }
        [pscustomobject]@{ Section = [string]$sec; EntityId = $entity; File = $file; FullPath = $full; KeyEntity = ([string](Get-UagSectionValue -Ini $Ini -Section $sec -Key 'entityID')).Trim() }
    })
    foreach ($c in $cands) { if ($c.KeyEntity -and $c.KeyEntity -ieq $entity) { return $c } }
    foreach ($c in $cands) {
        if (-not (Test-Path -LiteralPath $c.FullPath -PathType Leaf)) { continue }
        $root = ''
        try { $root = [string](ConvertTo-XmlDocument -Text ([string](Read-TextDocument -Path $c.FullPath).Text)).DocumentElement.GetAttribute('entityID') } catch { $root = '' }
        if ($root -and $root.Trim() -ieq $entity) { return $c }
    }
    return $null
}

function Add-UagPreparedIdpRepair {
    # Step 5 of the preparation of one row (Get-UagPreparedIni), in the plan
    # phase: nothing is written. The condition: the INI turns admin SAML on
    # ([adminSAMLSettings] enable=true with an entityId), the section of its
    # admin IdP (Get-UagIniAdminIdpSection) points at a readable metadata
    # file, the file carries a CA:TRUE signing certificate outside any
    # Signature block, and the release of the OVA is 26.06 to 26.09.0 (or not
    # readable from its name). An OVA before 26.06: nothing, no line. 0.11.17:
    # an OVA of 26.09.1 or later takes the certificate, so nothing is
    # re-wrapped and nothing refused; one warning says a fresh deployment of
    # such a release is not yet proven in the lab.
    # With consent (-RepairIdpMetadata, or yes at the one question of the
    # run, asked when the context says Interactive): the re-wrap is computed
    # in memory, so a failure shows in the dry run, and a fill is recorded
    # for metadataXmlFile of the section with the action 'pending' and the
    # copy in its Repair record. The line itself is not changed here: the
    # copy goes to deploy/<Name>/<input stem>-rewrapped.xml in the run
    # folder, which exists only at apply (Complete-UagPreparedIdpRepair, from
    # Save-UagPreparedIni). The fill counts as a change of the INI, so the
    # rule of the prepared INI holds: an INI holding a credential-like value
    # is not copied, and the row gets the error naming the keys.
    # Without consent: a row error, so nothing is deployed.
    # A document carrying an XML Signature gets a warning either way. A yes
    # at the question is kept in the context's Answers (RepairIdpMetadata),
    # for the second command line of a guided dry run.
    param([Parameter(Mandatory)][hashtable]$Work, [Parameter(Mandatory)]$Ini, [Parameter(Mandatory)][string]$Name, [string]$Label = '', [Parameter(Mandatory)][hashtable]$Context)
    $why = { param($e) return ([string]$e.Exception.Message).Trim().TrimEnd('.') }
    $iniShown = if ($Label -and $Label -ne $Name) { "$Label (row $Name)" } else { "of $Name" }
    $deployDir = if ($Context.ContainsKey('DeployDir') -and $null -ne $Context['DeployDir']) { [string]$Context['DeployDir'] } else { '' }
    $sec = Get-UagIniAdminIdpSection -Ini $Ini -DeployDir $deployDir
    if ($null -eq $sec) { return }
    # A pointer to a missing file is the error of the lint.
    if (-not (Test-Path -LiteralPath $sec.FullPath -PathType Leaf)) { return }
    $rel = Get-UagOvaRelease -Source ([string](Get-UagSectionValue -Ini $Ini -Section 'General' -Key 'source'))
    $relFull = if ($rel) { [string]$rel.Full } else { '' }
    $leaf = Split-Path -Leaf $sec.FullPath
    $entity = [string]$sec.EntityId
    if (Test-UagIdpReleaseFixed -Release $relFull) {
        # 0.11.17: 26.09.1 and later take a CA:TRUE signing certificate. The metadata is deployed as
        # it is; one warning while a fresh deployment is not yet proven (and -RepairIdpMetadata makes
        # no copy for such a release).
        $look = $null
        try { $look = Repair-UagIdpMetadataFile -Path $sec.FullPath -InspectOnly } catch { return }
        if (-not $look.SigningNeeded) { return }
        $sw = if ($script:UagIdpRepair['Switch']) { ' -RepairIdpMetadata makes no copy for this release.' } else { '' }
        $Work.Warnings.Add("[$($sec.Section)] metadataXmlFile ($leaf): the signing certificate of the admin IdP '$entity' is marked CA:TRUE, and the OVA is release $relFull, which takes it (UAG-14582, resolved in 26.09.1), so the metadata is deployed as it is.$sw A fresh deployment of 26.09.1 with such metadata is not yet proven in the lab (docs/NOT-YET-PROVEN.md, 1116-1): after the first boot, an admin SAML sign-in is the check, and adminreset --adminSaml on the console of the appliance is the way back.")
        return
    }
    if (-not (Test-UagIdpRepairRelease -Release $relFull)) { return }
    $relText = if ($rel) { "the OVA is release $relFull" } else { 'the release of the OVA cannot be read from its name and is taken as one of 26.06 to 26.09.0' }
    $look = $null
    try { $look = Repair-UagIdpMetadataFile -Path $sec.FullPath -InspectOnly }
    catch {
        $Work.Warnings.Add("[$($sec.Section)] metadataXmlFile ($leaf): the metadata of the admin IdP '$entity' could not be inspected for a CA:TRUE signing certificate ($(& $why $_)); UAG 26.06 to 26.09.0 drop such a certificate (UAG-14582), so check the file by hand")
        return
    }
    if (-not $look.SigningNeeded) { return }
    if ($look.HasSignature) {
        $Work.Warnings.Add("[$($sec.Section)] metadataXmlFile ($leaf): the metadata carries an XML Signature. The re-wrap edits a certificate value, which invalidates the signature (a certificate inside the Signature block is left as it is); what the appliance does with a signed document after such an edit is not tested")
    }
    $mayAsk = [bool]($Context.ContainsKey('Interactive') -and $Context['Interactive'])
    $ok = Get-UagIdpRepairConsent -MayAsk $mayAsk -About "The INI $iniShown turns admin SAML on, and the metadata of its admin IdP '$entity' ($leaf) carries a signing certificate marked CA:TRUE ($relText)."
    if (-not $ok) {
        $Work.Errors.Add("[$($sec.Section)] metadataXmlFile: the signing certificate of the admin IdP '$entity' is marked CA:TRUE ($leaf); UAG 26.06 to 26.09.0 drop it (UAG-14582; $relText), so the admin SAML login of the new appliance would fail while its INI turns the local admin off. Give -RepairIdpMetadata (a copy re-wrapped as CA:FALSE over the same public key is written to the run folder and used for this deployment; the INI and the file stay as they are), or point the INI at metadata carrying a leaf signing certificate.")
        return
    }
    if (-not $script:UagIdpRepair['Switch']) {
        if (-not $Context.ContainsKey('Answers') -or $null -eq $Context['Answers']) { $Context['Answers'] = @{} }
        $Context['Answers']['RepairIdpMetadata'] = $true
    }
    $fix = $null
    try { $fix = Repair-UagIdpMetadataFile -Path $sec.FullPath }
    catch {
        $Work.Errors.Add("[$($sec.Section)] metadataXmlFile ($leaf): the signing certificate of the admin IdP '$entity' is marked CA:TRUE and its re-wrap failed ($(& $why $_)). Nothing is deployed for this row: point the INI at metadata carrying a leaf signing certificate.")
        return
    }
    $fileName = "$([IO.Path]::GetFileNameWithoutExtension($leaf))-rewrapped.xml"
    # 0.11.5: the block of the plan (Get-UagPreparedLines) groups the fill under its consent and
    # says the facts of the re-wrap behind the value.
    $consent = Get-UagIdpRepairConsentOrigin
    $Work.Fills.Add([pscustomobject]@{
        Section = [string]$sec.Section; Key = 'metadataXmlFile'
        Value = "deploy/$(ConvertTo-UagFileToken -Value $Name)/$fileName in the run folder (written at apply; the INI and $leaf stay as they are)"
        Origin = "$consent, in place of the INI's pointer to ${leaf}: $(Get-UagIdpRepairLine -Result $fix)"
        Source = $(if ($consent -eq '-RepairIdpMetadata') { '-RepairIdpMetadata' } else { 'the re-wrap question of this run' })
        SourceDetail = $(if ($consent -eq '-RepairIdpMetadata') { '' } else { 'answered yes' })
        Detail = "the INI points at ${leaf}; $(Get-UagIdpRepairLine -Result $fix)"
        Action = 'pending'; Previous = [string]$sec.File
        Repair = [pscustomobject]@{ SourcePath = [string]$fix.SourcePath; FileName = $fileName; Bytes = $fix.Bytes; Sha256 = [string]$fix.Sha256; EntityId = $entity
                                    Line = (Get-UagIdpRepairLine -Result $fix -File $leaf) }
    })
    $note = Get-UagIdpRepairNote
    if ($note) { $Work.Notes.Add($note) }
}

function Complete-UagPreparedIdpRepair {
    # The pending fills of Add-UagPreparedIdpRepair, done at apply, when the
    # run folder exists (Save-UagPreparedIni calls this before it writes the
    # prepared INI): the re-wrapped copy is written into -Dir, the row's
    # deploy/<Name>/ folder, and the pointer of the section is set to its
    # full path in the prepared lines (a line-level edit: the line of the key
    # keeps everything up to '='). The fill takes the path as its value, so
    # the state record and a resumed run name the file. The administrator's
    # INI and metadata file are not written: the copy never goes to the path
    # of its source. Returns the files written.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'writes into the run folder of an apply the operator confirmed')]
    param([Parameter(Mandatory)]$Prepared, [Parameter(Mandatory)][string]$Dir)
    $files = [System.Collections.Generic.List[string]]::new()
    foreach ($x in @($Prepared.Fills)) {
        if ($null -eq $x -or [string](Get-UagProp $x 'Action') -ne 'pending') { continue }
        $rep = Get-UagProp $x 'Repair'
        if ($null -eq $rep) { continue }
        $out = [IO.Path]::GetFullPath((Join-Path $Dir ([string]$rep.FileName)))
        if ([string]::Equals($out, [IO.Path]::GetFullPath([string]$rep.SourcePath), [StringComparison]::OrdinalIgnoreCase)) { throw "the re-wrapped copy of $($rep.FileName) would land on its own source; the source of a re-wrap is never written" }
        $r = Set-UagIniLineValue -Lines ([string[]]$Prepared.Lines) -Section ([string]$x.Section) -Key ([string]$x.Key) -Value $out
        if ([string]$r.Action -notin @('replaced', 'filled')) { throw "the pointer [$($x.Section)] $($x.Key) could not be set in the prepared INI: the key is not where the plan read it" }
        $null = [IO.Directory]::CreateDirectory($Dir)
        [IO.File]::WriteAllBytes($out, [byte[]]$rep.Bytes)
        $Prepared.Lines = [string[]]$r.Lines
        $Prepared.Text = ($r.Lines -join '')
        $x.Value = $out
        $x.Action = [string]$r.Action
        $files.Add($out)
        Write-UiOk "  re-wrapped: $([string]$rep.Line); the copy: $out"
    }
    return @($files)
}

# ---- F2.3 Import: the body about to be sent ----------------------------------

function Get-UagAdminIdpEntry {
    # The entry of the admin IdP in idPExternalMetadataSettingsList of a
    # settings aggregate: the first entry whose entityID equals
    # adminSAMLSettings.entityId (as Get-UagAdminSamlState reads the two), or
    # $null when the aggregate names no admin IdP or holds no such entry.
    param($Settings)
    if ($null -eq $Settings) { return $null }
    $entity = ''
    $ap = $Settings.PSObject.Properties['adminSAMLSettings']
    if ($ap -and $ap.Value) { $ep = $ap.Value.PSObject.Properties['entityId']; if ($ep -and $null -ne $ep.Value) { $entity = ([string]$ep.Value).Trim() } }
    if (-not $entity) { return $null }
    $lp = $Settings.PSObject.Properties['idPExternalMetadataSettingsList']
    if (-not $lp -or -not $lp.Value) { return $null }
    $inner = $lp.Value; $ip = $inner.PSObject.Properties['idPExternalMetadataSettingsList']; if ($ip) { $inner = $ip.Value }
    foreach ($idp in @($inner)) {
        if ($null -eq $idp) { continue }
        $p = $idp.PSObject.Properties['entityID']
        if ($p -and $null -ne $p.Value -and ([string]$p.Value).Trim() -eq $entity) { return $idp }
    }
    return $null
}

function Test-UagSettingsIdpRepair {
    # What a settings aggregate carries for the re-wrap: $null when it does
    # not turn admin SAML on, names no admin IdP, holds no metadata for it,
    # or the metadata holds no CA:TRUE signing certificate. Else EntityId,
    # Entry (the list entry; the import changes its metadata in place), Look
    # (the inspection of Repair-UagIdpMetadataBase64) and Error ('', or why
    # the metadata could not be inspected; Look is then $null).
    param($Settings)
    if ((Get-UagSettingsFlag -Settings $Settings -Path 'adminSAMLSettings.enable') -ne $true) { return $null }
    $entry = Get-UagAdminIdpEntry -Settings $Settings
    if ($null -eq $entry) { return $null }
    $md = [string](Get-UagProp $entry 'metadata')
    if ([string]::IsNullOrWhiteSpace($md)) { return $null }
    $entity = ([string](Get-UagProp $entry 'entityID')).Trim()
    $look = $null
    try { $look = Repair-UagIdpMetadataBase64 -Metadata $md -InspectOnly }
    catch { return [pscustomobject]@{ EntityId = $entity; Entry = $entry; Look = $null; Error = ([string]$_.Exception.Message).Trim().TrimEnd('.') } }
    if (-not $look.SigningNeeded) { return $null }
    return [pscustomobject]@{ EntityId = $entity; Entry = $entry; Look = $look; Error = '' }
}

function Get-UagApplianceRelease {
    # uagVersion of GET /rest/v1/monitor/stats on an open session; '' when
    # the stats do not answer or carry no version. The release is then
    # unknown, which the re-wrap rule reads as affected. Reads only.
    param([Parameter(Mandatory)]$Auth)
    try {
        $r = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/monitor/stats" -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec $script:RequestTimeout
        return [string](ConvertFrom-UagStats -Xml $r.Content).Version
    } catch { return '' }
}

function Get-UagImportIdpRepairFileNote {
    # What the file of one import row carries for the re-wrap, said at
    # validation, before any appliance is contacted: '' when nothing
    # applies, else one sentence (the case, (a) or (b), needs the appliance:
    # the apply, or the -TestConnection preview, names it).
    param($Settings)
    $found = Test-UagSettingsIdpRepair -Settings $Settings
    if ($null -eq $found -or $found.Error) { return '' }
    $head = "the file turns admin SAML on and its metadata for the admin IdP '$($found.EntityId)' carries a signing certificate marked CA:TRUE; UAG 26.06 to 26.09.0 drop it (UAG-14582). On an appliance of such a release"
    $origin = Get-UagIdpRepairConsentOrigin
    if ($origin) { return "${head} the body carries a copy re-wrapped as CA:FALSE over the same public key ($origin)" }
    return "${head} an import which changes the admin SAML login is refused without -RepairIdpMetadata, and an import into an appliance holding the same certificate goes on with a warning; on a console the apply asks once"
}

function Get-UagImportIdpRepairPreview {
    # The line of the -TestConnection preview of one import row: which case
    # applies on this appliance, and what the apply does about it. '' when
    # nothing applies (the body keeps the appliance's own metadata, no
    # CA:TRUE signing certificate, or a release outside 26.06 to 26.09.0).
    # Case (a): the import changes the admin SAML login of the appliance (the
    # guard's reason is set). Case (b): the appliance holds the same
    # certificate. Nothing is asked in a dry run.
    param($FileSettings, $SamlPlan, [Parameter(Mandatory)]$Auth, [bool]$AllowAdminSamlChange)
    if ($null -ne $SamlPlan -and [bool](Get-UagProp $SamlPlan 'KeepLive')) { return '' }
    $found = Test-UagSettingsIdpRepair -Settings $FileSettings
    if ($null -eq $found) { return '' }
    $release = Get-UagApplianceRelease -Auth $Auth
    if (-not (Test-UagIdpRepairRelease -Release $release)) { return '' }
    if ($found.Error) { return "IdP metadata repair (UAG-14582): the metadata of the admin IdP '$($found.EntityId)' could not be inspected for a CA:TRUE signing certificate ($($found.Error)); the apply sends it as the file has it" }
    $relText = if ($release) { "this appliance reports release $release" } else { 'the release of this appliance could not be read and is taken as one of 26.06 to 26.09.0' }
    $head = "IdP metadata repair (UAG-14582): the file's metadata for the admin IdP '$($found.EntityId)' carries a signing certificate marked CA:TRUE, and $relText"
    $has = [bool](Get-UagIdpRepairConsentOrigin)
    $changes = [bool]($null -ne $SamlPlan -and [string](Get-UagProp $SamlPlan 'Reason'))
    if ($changes) {
        if (-not $AllowAdminSamlChange) { return "$head. Case (a), the import changes the admin SAML login: refused without -AllowAdminSamlChange, and with it the import also needs -RepairIdpMetadata (on a console the apply asks once)" }
        if ($has) { return "$head. Case (a), the import changes the admin SAML login: with -RepairIdpMetadata the body carries a copy re-wrapped as CA:FALSE over the same public key" }
        return "$head. Case (a), the import changes the admin SAML login: refused without -RepairIdpMetadata (on a console the apply asks once)"
    }
    if ($has) { return "$head. Case (b), the appliance holds the same certificate: with -RepairIdpMetadata the body carries a copy re-wrapped as CA:FALSE over the same public key" }
    return "$head. Case (b), the appliance holds the same certificate: without -RepairIdpMetadata the import goes on unchanged with a warning (on a console the apply asks once)"
}

function Invoke-UagImportIdpRepair {
    # Step 3b of the import of one appliance (Invoke-UagImportRow), on the
    # body about to be sent, after the KeepLive merge. It applies when the
    # body turns admin SAML on, the metadata of its admin IdP carries a
    # CA:TRUE signing certificate, and the appliance is 26.06 to 26.09.0 (its
    # uagVersion of the stats, read only now; unknown means affected).
    # Case (a), the guard's reason is set and -AllowAdminSamlChange let it
    # pass (admin SAML turned on, another IdP, another signing key): with
    # consent the metadata of the body is replaced by the re-wrapped copy;
    # without it the function throws, and the row is refused at the step
    # admin-saml with the appliance unchanged.
    # Case (b), no reason: the appliance holds the same certificate. With
    # consent the copy is sent; without it the import goes on unchanged with
    # a warning (nothing gets worse). Never a refusal here.
    # Consent: -RepairIdpMetadata, or yes at the one question of the run on
    # a console; a context with NoIdpRepairQuestion (the import inside a
    # cycle) asks nothing. The re-wrapped XML is saved under -Dir, the row's
    # import folder, as <host>-SAML-IdP-<entity>-<stamp>-rewrapped.xml (the
    # export's naming plus the suffix); the file being imported is not
    # written. Row.Object is changed in place and Row.Text follows, so the
    # read-back compares with the body sent.
    # Returns Files and Notes (for the row result).
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Auth, $SamlPlan,
          [Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][string]$HostToken)
    $out = [pscustomobject]@{ Files = @(); Notes = @() }
    $found = Test-UagSettingsIdpRepair -Settings $Row.Object
    if ($null -eq $found) { return $out }
    $release = Get-UagApplianceRelease -Auth $Auth
    if (-not (Test-UagIdpRepairRelease -Release $release)) { return $out }
    $relText = if ($release) { "this appliance reports release $release" } else { 'the release of this appliance could not be read and is taken as one of 26.06 to 26.09.0' }
    $entity = [string]$found.EntityId
    if ($found.Error) {
        Write-RowWarning -Indent '    ' -Message "$($Row.Name): the metadata of the admin IdP '$entity' could not be inspected for a CA:TRUE signing certificate ($($found.Error)); it is sent as the file has it"
        return $out
    }
    $changes = [bool]($null -ne $SamlPlan -and [string](Get-UagProp $SamlPlan 'Reason'))
    $mayAsk = [bool]((Test-UagGuide) -and -not [bool]$Context['NoIdpRepairQuestion'])
    $ok = Get-UagIdpRepairConsent -MayAsk $mayAsk -About "The file of $($Row.Name) carries, for the admin IdP '$entity', metadata whose signing certificate is marked CA:TRUE ($relText)."
    if (-not $ok) {
        if ($changes) {
            throw "admin SAML change: the metadata of the admin IdP '$entity' in the file carries a signing certificate marked CA:TRUE, which UAG 26.06 to 26.09.0 drop (UAG-14582; $relText), so after this import the admin SAML login would fail while the local admin is off. Pass -RepairIdpMetadata to send a copy re-wrapped as CA:FALSE over the same public key (the copy is kept in the run folder; the file being imported stays as it is), or import a file whose metadata carries a leaf signing certificate. Appliance unchanged."
        }
        Write-RowWarning -Indent '    ' -Message "$($Row.Name): the admin IdP '$entity' keeps a signing certificate marked CA:TRUE. The appliance holds the same one, so this import makes nothing worse, but UAG 26.06 to 26.09.0 drop it (UAG-14582; $relText) and the admin SAML login fails with it. -RepairIdpMetadata sends a copy re-wrapped as CA:FALSE over the same public key"
        $out.Notes = @("admin IdP '$entity' metadata sent with its CA:TRUE signing certificate, as the appliance holds it (UAG-14582; no -RepairIdpMetadata)")
        return $out
    }
    $fix = Repair-UagIdpMetadataBase64 -Metadata ([string](Get-UagProp $found.Entry 'metadata'))
    $found.Entry.metadata = [string]$fix.Metadata
    $Row.Text = $Row.Object | ConvertTo-Json -Depth 100
    $file = Join-Path $Dir "$HostToken-SAML-IdP-$(ConvertTo-SafeFileToken -Text $entity)-$([string]$Context['Stamp'])-rewrapped.xml"
    [IO.File]::WriteAllBytes((ConvertTo-UagIoPath $file), [byte[]]$fix.Bytes)
    $origin = Get-UagIdpRepairConsentOrigin
    Write-UiOk "    re-wrapped ($origin): $(Get-UagIdpRepairLine -Result $fix -Output (Split-Path -Leaf $file)). The body carries the copy; the file being imported stays as it is"
    $note = Get-UagIdpRepairNote
    if ($note) { Write-UiNote "    [note] $note" }
    $out.Files = @($file)
    $out.Notes = @("admin IdP '$entity' metadata re-wrapped as CA:FALSE over the same public key ($origin; saved as $(Split-Path -Leaf $file))")
    return $out
}

# ---- F2.4 Cycle: the import of -ImportAfterDeploy, asked before anything is changed ----

function Get-UagCycleIdpRepairConflict {
    # '' or the reason the import of a cycle row would be refused for a
    # CA:TRUE signing certificate, read right after the export and before
    # the rename and the shutdown (step 1a of Invoke-UagCycleRow; the caller
    # runs it with -ImportAfterDeploy and -AllowAdminSamlChange given). The
    # export of the old appliance is not known before the apply, and no
    # question is asked in the middle of a cycle, so the row is refused here
    # when: the export has admin SAML on with CA:TRUE metadata for its admin
    # IdP, the INI of the replacement leaves admin SAML off (the import
    # would turn it on with this metadata), the release of the OVA is 26.06 to
    # 26.09.0 (or not readable), and the run has no consent: neither
    # -RepairIdpMetadata nor a yes at the question earlier in this run. An
    # export which cannot be read answers '': the import decides, as before.
    # An INI turning admin SAML on is not judged here (its own metadata is
    # judged in the plan, and the import compares the two when it runs).
    param([Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Plan)
    if ($null -ne $Plan.Ini -and ((Get-UagSectionValue -Ini $Plan.Ini -Section 'adminSAMLSettings' -Key 'enable') -ieq 'true')) { return '' }
    $rel = Get-UagOvaRelease -Source ([string]$Plan.Source)
    # 0.11.17: the release with its patch level (26.09.1 takes the certificate).
    if (-not (Test-UagIdpRepairRelease -Release $(if ($rel) { [string]$rel.Full } else { '' }))) { return '' }
    if (Get-UagIdpRepairConsent -MayAsk $false) { return '' }
    $found = $null
    try {
        $src = Get-UagRunExportFiles -RunDir $RunDir -Name $Name -ExportOnly
        if ($src -and $src.Json) { $found = Test-UagSettingsIdpRepair -Settings ((Read-Utf8File -Path $src.Json) | ConvertFrom-Json -Depth 100) }
    } catch { $found = $null }
    if ($null -eq $found -or $found.Error) { return '' }
    $relText = if ($rel) { "the OVA is release $($rel.Full)" } else { 'the release of the OVA cannot be read from its name and is taken as one of 26.06 to 26.09.0' }
    return "the export of $Name has admin SAML on, its metadata for the admin IdP '$($found.EntityId)' carries a signing certificate marked CA:TRUE, and the INI of its replacement '$($Plan.VmName)' leaves admin SAML off: the import (-ImportAfterDeploy, -AllowAdminSamlChange) would turn admin SAML on on the replacement with a certificate UAG 26.06 to 26.09.0 drop (UAG-14582; $relText), so its admin SAML login would fail while the local admin is off. Refused here, before anything is changed: nothing is renamed, shut down or deployed for this row. Give -RepairIdpMetadata on a -Resume of this run (the import then sends a copy re-wrapped as CA:FALSE over the same public key), or start a new run with it"
}

# ---- F2.5 Export: a re-wrapped copy next to each exported IdP metadata XML ----

function Invoke-UagExportIdpRepair {
    # The offer at Export, in the main process after the fleet loop, never
    # in a parallel worker. -Outputs are the row results of
    # Invoke-UagExportRow. A row counts when one of its exported IdP
    # metadata files (<host>-SAML-IdP-<name>-<stamp>.xml) holds a CA:TRUE
    # signing certificate, or when its lines carry the CA:TRUE warning of the
    # certificate inventory. With consent (-RepairIdpMetadata, or yes at the
    # one question of the run on a console) a re-wrapped copy is written next
    # to each such file as <same name>-rewrapped.xml (the original is never
    # written), one line per file. Without consent: the warning of the row
    # stands and one line names -RepairIdpMetadata. Never a refusal. A row
    # with the warning and no IdP metadata file saved (-NoSamlMetadata) gets
    # one line saying so. A file whose copy is there already (a row exported
    # earlier in this run and handed in again by a resume) is left alone.
    # Returns a table: row name -> the files written for the row.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'writes new files next to the exports of this run, never an export itself')]
    param([AllowEmptyCollection()][object[]]$Outputs = @(), [bool]$NoSamlMetadata)
    $written = @{}
    $todo = [System.Collections.Generic.List[object]]::new()      # Name, Path, Dest
    $bare = [System.Collections.Generic.List[string]]::new()      # rows warned, with no IdP metadata file to copy
    foreach ($o in @($Outputs)) {
        if ($null -eq $o -or [string]$o.Status -ne 'OK') { continue }
        $warned = (@(@($o.Lines) | Where-Object { [string]$_ -match 'signing certificate is CA:TRUE \(UAG-14582\)' }).Count -gt 0)
        $withCa = 0
        foreach ($f in @(@($o.Files) | Where-Object { $_ -and (Split-Path -Leaf ([string]$_)) -match '-SAML-IdP-.+\.xml$' -and ([string]$_) -notmatch '-rewrapped\.xml$' })) {
            if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
            $look = $null
            try { $look = Repair-UagIdpMetadataFile -Path ([string]$f) -InspectOnly }
            catch { Write-UiNote "  [note] $($o.Name): $(Split-Path -Leaf ([string]$f)) could not be inspected for a CA:TRUE signing certificate ($(([string]$_.Exception.Message).Trim().TrimEnd('.')))"; continue }
            if (-not $look.SigningNeeded) { continue }
            $withCa++
            $dest = Join-Path (Split-Path -Parent ([string]$f)) "$([IO.Path]::GetFileNameWithoutExtension((Split-Path -Leaf ([string]$f))))-rewrapped.xml"
            if (Test-Path -LiteralPath $dest -PathType Leaf) { continue }
            $todo.Add([pscustomobject]@{ Name = [string]$o.Name; Path = [string]$f; Dest = $dest })
        }
        if ($warned -and $withCa -eq 0) { $bare.Add([string]$o.Name) }
    }
    if ($todo.Count -eq 0 -and $bare.Count -eq 0) { return $written }
    Write-UiBlank
    if ($todo.Count -gt 0) {
        $rowNames = @($todo | ForEach-Object { $_.Name } | Select-Object -Unique)
        $ok = Get-UagIdpRepairConsent -About "$($todo.Count) exported IdP metadata document(s) carry a signing certificate marked CA:TRUE ($($rowNames -join ', '))."
        if ($ok) {
            foreach ($t in $todo) {
                $leaf = Split-Path -Leaf $t.Path
                try {
                    $fix = Repair-UagIdpMetadataFile -Path $t.Path -OutputPath $t.Dest
                    if (-not $written.ContainsKey($t.Name)) { $written[$t.Name] = [System.Collections.Generic.List[string]]::new() }
                    $written[$t.Name].Add([string]$fix.OutputPath)
                    Write-UiOk "  re-wrapped ($(Get-UagIdpRepairConsentOrigin)), $($t.Name): $(Get-UagIdpRepairLine -Result $fix -Output (Split-Path -Leaf $t.Dest))"
                } catch {
                    Write-RowWarning "$($t.Name): the re-wrap of $leaf failed ($(([string]$_.Exception.Message).Trim().TrimEnd('.'))); no copy was written, the export itself is complete"
                }
            }
            if ($written.Count -gt 0) {
                Write-UiText '  The exported files stay as the appliances hold them. A copy is for an upload in the Admin UI, or for metadataXmlFile of a deployment INI; a Deploy, Cycle or Import run given -RepairIdpMetadata makes its own.'
                $note = Get-UagIdpRepairNote
                if ($note) { Write-UiNote "  [note] $note" }
            }
        } else {
            Write-UiNote "  [note] $($todo.Count) exported IdP metadata document(s) carry a signing certificate marked CA:TRUE (UAG-14582; $($rowNames -join ', ')): -RepairIdpMetadata writes a copy re-wrapped as CA:FALSE over the same public key next to each (<name>-rewrapped.xml); the exported files stay as they are."
        }
    }
    if ($bare.Count -gt 0) {
        Write-UiNote "  [note] no IdP metadata XML was saved for $($bare -join ', ')$(if ($NoSamlMetadata) { ' (-NoSamlMetadata)' }), so no re-wrapped copy is written for the CA:TRUE signing certificate; export without -NoSamlMetadata and with -RepairIdpMetadata to get one."
    }
    return $written
}
