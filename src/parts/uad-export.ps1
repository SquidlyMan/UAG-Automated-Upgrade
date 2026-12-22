
# =============================================================================
#  SECTION E (suite) - Export mode: the aggregate through the guard, then the
#  lifted Certificate Manager backup (deployable INI with side files, the two
#  interface chains, every public certificate, every SAML metadata document)
#  and the appliance's own Admin UI INI as a record. Nothing here writes to
#  an appliance; the two interface private keys are never requested.
# =============================================================================
$script:UagLiftedFunctionNames = @(
    'Get-UagLiftedAuth', 'Invoke-UagLiftedGet', 'ConvertFrom-UagLiftedJson', 'Get-CertDetails', 'Get-CertRaw',
    'Get-UagAllSettings', 'Get-UagSystemSettings', 'Get-UagAuthMethodSettings', 'Invoke-UagJsonGet', 'Invoke-UagXmlGet',
    'Get-UagQuiesceMode', 'Set-UagQuiesceMode', 'Get-UagStats', 'Write-Log',
    'ConvertTo-PemText', 'Remove-PemPrivateKey', 'Save-RawChain', 'ConvertTo-SafeFileToken', 'Save-UagCertInventory',
    'Get-UagSpMetadataItems', 'Get-UagSamlMetadataSet', 'Save-UagSamlMetadata', 'Get-UagAuthMethodCertificates',
    'ConvertTo-IniValue', 'ConvertTo-UagIniBindingType', 'ConvertTo-IniKeyValues', 'Get-UagListItems', 'ConvertTo-IniText',
    'Export-UagSettings', 'Get-UagProp', 'ConvertTo-UagPemText', 'New-UagCertRecord', 'ConvertTo-UagCertRecord',
    'Get-UagSamlMetadataCertRecords', 'Get-UagCertChainAndKeyRecords', 'Get-UagSyslogCertRecords',
    'Get-UagPublicKeyOrCertRecords', 'Get-UagCertInventory', 'ConvertTo-UagServerCertRecord',
    'Get-UagVersion', 'Get-UagEdgeServiceStatus', 'Register-UagSideReadFailure'
)
$script:UagEntityDisplay = @{ end_user = 'Internet Interface'; admin = 'Admin Interface' }

function Test-UagRedactKey {
    # $true for an INI key whose value -Redact replaces (0.10.1): a key of
    # the JSON list $script:UagSecretKeys (an explicit list;
    # an INI key carries the JSON name for most settings), or a key
    # Test-UagIniCredentialKey reads as a credential (its explicit list
    # $script:UagIniSecretKeys, accessKey and communityName, and the names
    # ending in password, secret, passphrase or pwd but for the policy and
    # expiration keys and sshPasswordAccessEnabled). Compared without regard
    # to case, as the module reads the keys.
    param([AllowEmptyString()][string]$Key)
    if ([string]::IsNullOrWhiteSpace($Key)) { return $false }
    if (@($script:UagSecretKeys | Where-Object { $_ -ieq $Key }).Count -gt 0) { return $true }
    return [bool](Test-UagIniCredentialKey -Key $Key)
}

function Protect-UagIniText {
    # INI redaction limited to real secret lines; every other
    # line, passwordPolicy* and *ExpirationDays included, stays as exported.
    # 0.10.1: the key set is Test-UagRedactKey's (the old pattern left
    # communityName, authPassword, privacyPassword, password, accessKey and
    # outboundProxyPassword in clear), and a value which is a locator with a
    # user name or a password before its host keeps only its host and path
    # (Hide-UagUrlUserInfo). The line ends stay as they are.
    param([string]$Text)
    $lines = $Text -split "(\r?\n)"
    $out = foreach ($l in $lines) {
        if ($l -match '^(?<k>[^=#\[\s][^=]*)=(?<v>.+)$') {
            $k = $Matches.k; $v = $Matches.v
            if (Test-UagRedactKey -Key $k) { "$k=[REDACTED]" } else { "$k=$(Protect-UagUrlValue $v)" }
        } else { $l }
    }
    return ($out -join '')
}

function ConvertTo-UagConsoleLines {
    # What a lifted block printed, collected with `. { ... } 6>&1 3>&1` by the
    # caller (Write-Host lands in the information stream, Write-Warning in
    # the warning stream), as plain lines for the row report; parallel
    # runspaces then never interleave on the console.
    param($Items)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($it in @($Items)) {
        if ($null -eq $it) { continue }
        if ($it -is [System.Management.Automation.InformationRecord]) { $t = ([string]$it.MessageData).Trim(); if ($t) { $out.Add($t) } }
        elseif ($it -is [System.Management.Automation.WarningRecord]) { $out.Add("[warn] $($it.Message)") }
        elseif ($it -is [string]) { $t = $it.Trim(); if ($t) { $out.Add($t) } }
    }
    return ,$out
}

function Get-UagLiftedResult {
    # The object a lifted block returned, out of the same capture (the
    # Save-* functions return Saved and the skipped or missing lists).
    param($Items, [string]$Property)
    foreach ($it in @($Items)) {
        if ($it -is [System.Management.Automation.PSCustomObject] -and $it.PSObject.Properties[$Property]) { return $it }
    }
    return $null
}

function Protect-UagExportFiles {
    # -Redact after the lifted export: the known secret keys of the JSON
    # (Protect-UagSettings, an explicit key list) and the
    # secret lines of the deployable INI (Protect-UagIniText). 0.10.1: the
    # INI keeps its encoding (a BOM only when it had one: the 2609 Admin UI
    # export has none, the deployment export has one), and every side file
    # of the INI (<stem>-<Section>-<key>.<ext>, the lifted builder's names)
    # whose key Test-UagRedactKey names is redacted too: the builder writes
    # any value spanning lines to a side file, whatever its key. 0.11.22: in
    # the other side files the user information of every locator is hidden, and
    # the JSON carries the mark of a redacted file (Add-UagRedactMark). Returns
    # the count of values replaced (the JSON's and the INI's) and the side
    # files redacted.
    param([string]$JsonPath, [string]$IniPath)
    $n = 0
    $sides = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $JsonPath -PathType Leaf) {
        $obj = (Read-Utf8File -Path $JsonPath) | ConvertFrom-Json -Depth 100
        $n = Protect-UagSettings -Object $obj
        Add-UagRedactMark -Object $obj
        Write-Utf8File -Path $JsonPath -Text ($obj | ConvertTo-Json -Depth 100)
    }
    if ($IniPath -and (Test-Path -LiteralPath $IniPath -PathType Leaf)) {
        $full = ConvertTo-UagIoPath $IniPath
        $bytes = [IO.File]::ReadAllBytes($full)
        $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $text = [Text.UTF8Encoding]::new($false).GetString($bytes, $(if ($bom) { 3 } else { 0 }), $bytes.Length - $(if ($bom) { 3 } else { 0 }))
        $redacted = Protect-UagIniText -Text $text
        $hit = '(?m)^[^=\r\n]+=(\[REDACTED\]\r?$|.*://\*\*\*@)'
        $n += [regex]::Matches($redacted, $hit).Count - [regex]::Matches($text, $hit).Count
        [IO.File]::WriteAllText($full, $redacted, [Text.UTF8Encoding]::new($bom))
        $stem = [IO.Path]::GetFileNameWithoutExtension($full)
        $dir = Split-Path -Parent $full
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name.StartsWith("$stem-") })) {
            $m = [regex]::Match($f.Name.Substring($stem.Length + 1), '^(?<sec>[^-]+)-(?<key>[^.\-]+)\.[A-Za-z0-9]+$')
            if (-not $m.Success) { continue }
            if (Test-UagRedactKey -Key $m.Groups['key'].Value) { Write-Utf8File -Path $f.FullName -Text "[REDACTED]`n"; $sides.Add($f.FullName); continue }
            $was = Read-Utf8File -Path $f.FullName
            $now = Hide-UagUrlUserInfo $was
            if ($now -cne $was) { Write-Utf8File -Path $f.FullName -Text $now; $sides.Add($f.FullName) }
        }
    }
    return [pscustomobject]@{ Count = $n; SideFiles = @($sides) }
}

function Complete-UagExportIni {
    # The deployable INI of an export finished in place (0.11.22), as edits of
    # its lines (byte order mark and line ends kept). Never called for the
    # Admin UI form of the INI. What the builder of the file leaves wrong for
    # the deployment package:
    # - [General] dsComplianceOS, the OS compliance (STIG) mode: the settings
    #   aggregate does not hold it, so the builder writes false for every
    #   appliance, and a replacement of a hardened appliance came up without
    #   the mode. GET /rest/v1/config/system has it (-System, $null when the
    #   read failed): its value is written; with no value the key is left
    #   empty, and the lines returned say so.
    # - ipMode<N>, the address mode of each network interface: written in the
    #   words of the package (ConvertTo-UagIpMode) from ip<N>AllocationMode,
    #   else from itself. A value the package has no word for stays, and the
    #   dry run of a deployment names it.
    # - v6ipprefix<N>, which the REST API calls ipv6prefix<N>: written for each
    #   interface with an IPv6 address (v6ip<N>), else the package stops.
    # - the keys which say where vSphere creates the VM ($script:UagExportOvfKeys:
    #   the vCenter target, the OVA, the VM name, ...): no appliance reports
    #   them, and the builder copies every property of the answer, so an
    #   appliance taken over could name the vCenter Server its replacement is
    #   deployed through, which receives the vCenter credential in the dry run
    #   already. A value there is left empty, with a warning naming the key.
    # - enabledAdvancedFeatures, the advanced features somebody switched on: the
    #   system settings report them, the builder writes the key empty, and which
    #   words the first boot takes there is not proven (docs/NOT-YET-PROVEN.md,
    #   1122-10). Nothing is written; a warning names them.
    # Returns OsCompliance ('true', 'false' or '' for not known), Changed (the
    # keys written) and Warning and Note, the line for each kind ('' for none),
    # Foreign, the warning on the keys of vSphere, and Features, the one on the
    # advanced features ('' for none).
    param([Parameter(Mandatory)][string]$IniPath, $System)
    $full = ConvertTo-UagIoPath $IniPath
    $bytes = [IO.File]::ReadAllBytes($full)
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $skip = if ($bom) { 3 } else { 0 }
    $lines = Split-UagIniText -Text ([Text.UTF8Encoding]::new($false).GetString($bytes, $skip, $bytes.Length - $skip))
    $general = @{}
    foreach ($m in @(Get-UagIniLineMap -Lines $lines)) { if ($m.Kind -in @('key', 'empty') -and [string]$m.Section -ieq 'General') { $general[[string]$m.Key] = [string]$m.Value } }
    $set = [ordered]@{}
    $warning = ''; $note = ''
    $osProp = if ($null -ne $System) { $System.PSObject.Properties['dsComplianceOS'] } else { $null }
    $os = if ($osProp -and $null -ne $osProp.Value) { ([string]$osProp.Value).Trim().ToLowerInvariant() } else { '' }
    if ($os -notin @('true', 'false')) { $os = '' }
    if (-not ($general.ContainsKey('dsComplianceOS') -and $general['dsComplianceOS'] -ceq $os)) { $set['dsComplianceOS'] = $os }
    if (-not $os) {
        $way = "the key [General] dsComplianceOS of the INI is left empty, and a replacement deployed from it comes up without the mode. For an appliance deployed with it, set the key to true in a workbook column '[General] dsComplianceOS'"
        if ($null -eq $System) { $warning = "whether the OS compliance (STIG) mode is on is not known (GET /rest/v1/config/system gave no settings): $way, or export the appliance again" }
        else { $note = "this release does not report the OS compliance (STIG) mode: $way" }
    }
    foreach ($n in 0, 1, 2) {
        $mode = [string]$general["ipMode$n"]
        $word = ConvertTo-UagIpMode -Value ([string]$general["ip${n}AllocationMode"])
        if (-not $word) { $word = ConvertTo-UagIpMode -Value $mode }
        if ($word -and $word -cne $mode) { $set["ipMode$n"] = $word }
        if ([string]$general["v6ip$n"] -and -not [string]$general["v6ipprefix$n"]) {
            $prefix = [string]$general["ipv6prefix$n"]
            if (-not $prefix) { $prefix = [string]$general["forceIpv6Prefix$n"] }
            if ($prefix) { $set["v6ipprefix$n"] = $prefix }
        }
    }
    $foreign = @(foreach ($k in $script:UagExportOvfKeys) {
        $c = Clear-UagIniLineKey -Lines $lines -Section 'General' -Key $k
        if ($c.Cleared -gt 0) { $lines = [string[]]@($c.Lines); $k }
    })
    $foreignText = if ($foreign.Count -gt 0) { "the appliance reported [General] $($foreign -join ', '), which no appliance should: $(if ($foreign.Count -eq 1) { 'this key says' } else { 'these keys say' }) where vSphere creates the replacement. Left empty in the INI. Find out who changed the settings of this appliance before anything is deployed from its export" } else { '' }
    $featProp = if ($null -ne $System) { $System.PSObject.Properties['enabledAdvancedFeatures'] } else { $null }
    $feat = if ($featProp) { (@($featProp.Value | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() }) -join ', ') } else { '' }
    if ($feat.Length -gt 200) { $feat = $feat.Substring(0, 200) + '...' }
    $featText = if ($feat -and -not [string]$general['enabledAdvancedFeatures']) { "the appliance has advanced features switched on ($feat), which this export does not carry: a replacement deployed from it comes up without them. Switch them on there after the deployment" } else { '' }
    if ($set.Count -gt 0 -or $foreign.Count -gt 0) {
        foreach ($k in @($set.Keys)) { $lines = [string[]]@((Set-UagIniLineValue -Lines $lines -Section 'General' -Key $k -Value ([string]$set[$k])).Lines) }
        [IO.File]::WriteAllText($full, ($lines -join ''), [Text.UTF8Encoding]::new($bom))
    }
    return [pscustomobject]@{ OsCompliance = $os; Changed = @($set.Keys); Warning = $warning; Note = $note; Foreign = $foreignText; Features = $featText }
}

function Save-UagApplianceBackup {
    # The Certificate Manager's backup layout for one appliance, into -Dir:
    # the settings JSON and the deployable INI with its side files (the
    # lifted Export-UagSettings), the two public interface chains, every
    # public certificate of the inventory, every SAML metadata document, the
    # auth-method objects the aggregate omits as JSON side files
    # (<host>-authmethod-<method>-<stamp>.json), and the appliance's own
    # Admin UI INI as <Name>.adminui-export.ini. Shared by Export
    # (export/<Name>/) and by Import's pre-change backup (import/<Name>/
    # backup/). The session is already in $script:UagLiftedAuth; -Settings
    # is the aggregate the caller fetched through the guard. Private keys and
    # PFX material are never requested, never written. Returns Lines, Files,
    # IniStatus, Warnings, Detail (the first failure of a side part), and since
    # 0.11.22 FailedReads (the side reads which failed, whose parts the backup
    # lacks) and OsCompliance (Complete-UagExportIni).
    param([Parameter(Mandatory)]$Auth, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$Dir,
          [Parameter(Mandatory)][string]$HostToken, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$Options)
    $lines = [System.Collections.Generic.List[string]]::new()
    $files = [System.Collections.Generic.List[string]]::new()
    $warnings = 0; $detail = ''
    $iniStatus = if ($Options.NoIni) { 'NotRequested' } else { 'NotAttempted' }
    $null = [IO.Directory]::CreateDirectory($Dir)
    $base = $Auth.BaseUri
    $stamp = [string]$Options.Stamp
    # 0.10.1: the side reads failing for another reason than HTTP 404 are
    # collected from here on (Register-UagSideReadFailure) and reported at
    # the end as counted warnings: such a part is missing from the backup.
    $script:UagSideReadFailures = [System.Collections.Generic.List[string]]::new()

    # 1. The lifted export: JSON, the deployable INI and its side files.
    #    0.10.3: what a lifted block prints is captured here and printed
    #    later by the caller, so the console log (section A) is held for the
    #    time of each capture ($script:UiLogHold): a line is logged when it
    #    is shown, once.
    $script:UiLogHold++; try { $cap = @(. { Export-UagSettings -Token '' -Dir $Dir -Format 'Both' -Hostname $HostToken -AdminUI:$Options.AdminUIINI } 6>&1 3>&1) } finally { $script:UiLogHold-- }
    foreach ($l in (ConvertTo-UagConsoleLines -Items $cap)) { $lines.Add($l) }
    $jsonPath = Join-Path $Dir "$HostToken-settings-$stamp.json"
    $iniPath  = Join-Path $Dir "$HostToken-settings-$stamp.ini"
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) { throw 'the settings export wrote no JSON file (the lines above say why)' }
    if (-not (Test-Path -LiteralPath $iniPath -PathType Leaf)) { throw 'the settings export wrote no INI file (the lines above say why)' }
    # 0.11.22: the deployable INI finished in the words of the deployment package, with the OS
    # compliance mode of the system settings (read once here, for the certificates of step 3 too).
    $sys = Get-UagSystemSettings -Token ''
    $osCompliance = ''
    if (-not $Options.AdminUIINI) {
        $fin = Complete-UagExportIni -IniPath $iniPath -System $sys
        $osCompliance = [string]$fin.OsCompliance
        if ($fin.Warning) { $warnings++; $lines.Add("[warn] $($fin.Warning)") }
        if ($fin.Foreign) { $warnings++; $lines.Add("[warn] $($fin.Foreign)") }
        if ($fin.Features) { $warnings++; $lines.Add("[warn] $($fin.Features)") }
        if ($fin.Note) { $lines.Add("[note] $($fin.Note)") }
    }
    if ($Options.Redact) {
        $red = Protect-UagExportFiles -JsonPath $jsonPath -IniPath $iniPath
        $lines.Add("redacted $($red.Count) secret value(s) in the JSON and the INI$(if (@($red.SideFiles).Count) { " and $(@($red.SideFiles).Count) side file(s) ($(@($red.SideFiles | ForEach-Object { Split-Path -Leaf $_ }) -join ', '))" }); these files cannot be imported")
    }
    foreach ($f in (Get-ChildItem -LiteralPath $Dir -File | Where-Object { $_.Name -like "$HostToken-settings-$stamp*" } | Sort-Object Name)) { $files.Add($f.FullName) }
    $lines.Add("settings exported: JSON, deployable INI and $($files.Count - 2) side file(s)")

    # 2. The auth-method objects the aggregate omits: one JSON
    #    side file per configured method; a 404 means not configured.
    $amCount = 0
    foreach ($m in 'certificate-auth', 'securid-auth', 'radius-auth') {
        $obj = Get-UagAuthMethodSettings -Token '' -Method $m
        if ($null -eq $obj) { continue }
        if ($Options.Redact) { $null = Protect-UagSettings -Object $obj; Add-UagRedactMark -Object $obj }
        $p = Join-Path $Dir "$HostToken-authmethod-$m-$stamp.json"
        Write-Utf8File -Path $p -Text ($obj | ConvertTo-Json -Depth 50)
        $files.Add($p); $amCount++
        $lines.Add("auth method saved: $p")
    }
    $amFailed = @($script:UagSideReadFailures | Where-Object { $_ -like 'GET /rest/v1/config/authmethod/*' })
    if ($amCount -eq 0 -and $amFailed.Count -eq 0) { $lines.Add('auth methods: none configured (certificate-auth, securid-auth, radius-auth answered 404)') }

    # 3. Certificates: the two interface chains (public), then every public
    #    certificate of the inventory. The lifted blocks refuse keys twice.
    if (-not $Options.NoCertificates) {
        $serverRecs = @()
        foreach ($e in 'end_user', 'admin') {
            $disp = $script:UagEntityDisplay[$e]
            try {
                $raw = Get-CertRaw -Token '' -TargetEntity $e
                $script:UiLogHold++; try { $cap = @(. { Save-RawChain -Raw $raw -TargetEntity $e -DisplayName $disp -Dir $Dir -Hostname $HostToken } 6>&1 3>&1) } finally { $script:UiLogHold-- }
                foreach ($l in (ConvertTo-UagConsoleLines -Items $cap)) { $lines.Add($l) }
                $files.Add((Join-Path $Dir "$HostToken-$($disp -replace '\s+', '_')-$stamp.pem"))
                $serverRecs += @(ConvertTo-UagServerCertRecord -Details $null -Raw $raw -Entity $e -DisplayName $disp)
            } catch {
                $warnings++
                $lines.Add("[warn] $disp chain not saved: $($_.Exception.Message)")
            }
        }
        $authCerts = Get-UagAuthMethodCertificates -Token ''
        $inventory = @(Get-UagCertInventory -Settings $Settings -AuthMethods $authCerts -SystemSettings $sys -ServerCerts $serverRecs)
        # 0.8.17: an IdP signing certificate marked CA:TRUE is dropped by the 2609
        # admin SAML provider (UAG-14582); the deployable INI and an import carry it.
        foreach ($caRec in @($inventory | Where-Object { $_.Location -like 'IdP:*' -and $_.Kind -eq 'Signing' -and $_.Name -notlike 'uag-*' -and $_.IsCA -eq $true })) {
            $warnings++
            $lines.Add("[warn] $($caRec.Location) signing certificate is CA:TRUE (UAG-14582): the admin SAML provider of UAG 26.06 to 26.09.0 drops it (26.09.1 takes it), so a deploy of such a release from this export's INI, or an import of this export into such an appliance with admin SAML on this IdP, locks the admin SAML login; -RepairIdpMetadata re-wraps the certificate as CA:FALSE over the same public key, in a copy")
        }
        $script:UiLogHold++; try { $cap = @(. { Save-UagCertInventory -Records @($inventory | Where-Object { $_.Kind -ne 'Server' }) -Dir $Dir -Hostname $HostToken } 6>&1 3>&1) } finally { $script:UiLogHold-- }
        foreach ($l in (ConvertTo-UagConsoleLines -Items $cap)) { $lines.Add($l) }
        $invResult = Get-UagLiftedResult -Items $cap -Property 'Saved'
        if ($invResult) { foreach ($f in @($invResult.Saved)) { $files.Add($f) } }
    } else { $lines.Add('certificates: not requested (-NoCertificates)') }

    # 4. SAML metadata: every document the appliance holds.
    if (-not $Options.NoSamlMetadata) {
        $records = @(Get-UagSamlMetadataSet -Token '' -Settings $Settings -SpHostName ([string]$Options.SamlSpHostName))
        $script:UiLogHold++; try { $cap = @(. { Save-UagSamlMetadata -Records $records -Dir $Dir -Hostname $HostToken } 6>&1 3>&1) } finally { $script:UiLogHold-- }
        foreach ($l in (ConvertTo-UagConsoleLines -Items $cap)) { $lines.Add($l) }
        $mdResult = Get-UagLiftedResult -Items $cap -Property 'Saved'
        if ($mdResult) { foreach ($f in @($mdResult.Saved)) { $files.Add($f) } }
    } else { $lines.Add('SAML metadata: not requested (-NoSamlMetadata)') }

    # 5. The appliance's own Admin UI INI, as a record.
    if (-not $Options.NoIni) {
        try {
            $ri = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$base/rest/v1/config/settings?format=INI" -Accept '*/*' -ExpectContentType '' -TimeoutSec $Options.TimeoutSec
            if ($ri.Content -notmatch '(?m)^\s*\[General\]') { throw "the body of ?format=INI does not start with [General] (Content-Type '$($ri.ContentType)'); not saved" }
            $iniText = if ($Options.Redact) { Protect-UagIniText -Text $ri.Content } else { $ri.Content }
            $uiPath = Join-Path $Dir "$(ConvertTo-UagFileToken -Value $Name).adminui-export.ini"
            Write-Utf8File -Path $uiPath -Text $iniText
            $files.Add($uiPath)
            $iniStatus = 'OK'
            $lines.Add("Admin UI INI saved: $uiPath (a record, not deployable as is, UAG-14474)")
            if (-not $ri.ContentType.Trim().StartsWith('text/plain', [StringComparison]::OrdinalIgnoreCase)) { $lines.Add("[warn] INI Content-Type was '$($ri.ContentType)', not text/plain") }
        } catch {
            $iniStatus = 'FAILED'
            $detail = "Admin UI INI: $($_.Exception.Message)"
            $lines.Add("[INI FAILED] $($_.Exception.Message)")
        }
    }
    # 0.10.1: every side read which failed (not a 404) is a counted warning
    # naming the part missing from this backup, and the detail names them.
    $sideFailed = @($script:UagSideReadFailures | Select-Object -Unique)
    foreach ($sf in $sideFailed) {
        $warnings++
        $lines.Add("[warn] side read failed, its part is missing from this backup: $sf")
    }
    if ($sideFailed.Count -gt 0) {
        $sideText = "side read(s) failed, the parts are missing from the backup: $($sideFailed -join '; ')"
        $detail = if ($detail) { "$detail; $sideText" } else { "$warnings warning(s); $sideText" }
    }
    # The service-provider metadata an appliance generates on request (-SamlSpHostName) is no setting
    # of it: a document missing here is warned about, and the export still counts as complete.
    $script:UagSideReadFailures = $null
    if ($warnings -gt 0 -and -not $detail) { $detail = "$warnings warning(s); see the row lines" }
    return [pscustomobject]@{ Lines = @($lines); Files = @($files); IniStatus = $iniStatus; Warnings = $warnings; Detail = $detail; JsonPath = $jsonPath; IniPath = $iniPath
                              FailedReads = @($sideFailed | Where-Object { $_ -notlike 'GET /rest/v1/config/sp-ext-metadata/*' }); OsCompliance = $osCompliance }
}

function Get-UagExportRecord {
    # The record 'exportInfo' of a state file (0.11.22), from the result of
    # Invoke-UagExportRow or Save-UagApplianceBackup: failedReads, the side
    # reads which failed (such an export is no baseline and no stand-in for
    # one), and osCompliance, what the export knows of the OS compliance mode
    # ('true', 'false' or ''). Handed to Write-UagState as -Extra.
    param($Result)
    return @{ exportInfo = [ordered]@{ failedReads = @(@(Get-UagProp $Result 'FailedReads') | Where-Object { $_ } | ForEach-Object { Protect-Text ([string]$_) }); osCompliance = [string](Get-UagProp $Result 'OsCompliance') } }
}

function Get-UagExportFailedReads {
    # The side reads which failed in the export a state file records, as the
    # texts to name (0.11.22). A run folder written before holds no such
    # record: the detail of its export step names them behind fixed words.
    # Nothing when none failed.
    param($State)
    if ($null -eq $State) { return }
    $rec = Get-UagProp $State 'exportInfo'
    if ($null -ne $rec -and $rec.PSObject.Properties['failedReads']) { foreach ($f in @($rec.failedReads)) { if ($f) { [string]$f } }; return }
    $steps = Get-UagProp $State 'steps'
    $detail = if ($null -ne $steps -and $steps.PSObject.Properties['export']) { [string](Get-UagProp $steps.export 'detail') } else { '' }
    $m = [regex]::Match($detail, 'side read\(s\) failed, the parts are missing from the backup: (.+)', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($m.Success) { $m.Groups[1].Value.Trim() }
}

function Invoke-UagExportRow {
    # One appliance: login, GET the aggregate (guarded, structure-checked),
    # then Save-UagApplianceBackup under export/<Name>/. Returns the row
    # result with its console lines.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context)
    $lines = [System.Collections.Generic.List[string]]::new()
    $files = @()
    $started = Get-Date
    $status = 'FAILED'; $iniStatus = if ($Context.NoIni) { 'NotRequested' } else { 'NotAttempted' }
    $detail = ''; $identity = $null; $auth = $null; $failedReads = @(); $osCompliance = ''
    $base = "https://$($Row.Fqdn):$($Row.Port)"
    $mode = if ($Row.AuthMode) { $Row.AuthMode } else { 'JWT' }
    $script:RequestTimeout = $Context.TimeoutSec
    $script:_runStamp = $Context.Stamp
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    try {
        $dir = Join-Path (Join-Path $Context.RunDir 'export') (ConvertTo-UagFileToken -Value $Row.Name)
        $null = [IO.Directory]::CreateDirectory($dir)
        $auth = Open-UagRowAuth -Row $Row -Context $Context -BaseUri $base
        $script:UagLiftedAuth = $auth
        $lines.Add("authenticated ($mode)")
        $r = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri "$base/rest/v1/config/settings" -TimeoutSec $Context.TimeoutSec
        $chk = Test-UagSettingsStructure -Json $r.Content
        if (-not $chk.Ok) { throw "the body of GET /rest/v1/config/settings is not the settings aggregate: $($chk.Problems -join '; ')" }
        $identity = Get-UagIdentity $chk.Object
        $hostToken = ConvertTo-UagFileToken -Value $Row.Fqdn
        $bk = Save-UagApplianceBackup -Auth $auth -Settings $chk.Object -Dir $dir -HostToken $hostToken -Name $Row.Name -Options $Context
        foreach ($l in $bk.Lines) { $lines.Add($l) }
        $files = @($bk.Files)
        $iniStatus = $bk.IniStatus
        $detail = $bk.Detail
        $failedReads = @($bk.FailedReads); $osCompliance = [string]$bk.OsCompliance
        $status = 'OK'
        $lines.Add("exported $($files.Count) file(s) (uagName=$($identity.UagName))")
    } catch {
        $status = 'FAILED'
        $detail = $_.Exception.Message + (Get-UagConnectionHint -Message $_.Exception.Message)
        $lines.Add("[FAILED] $detail")
    } finally {
        Close-UagAuth -Auth $auth
        $script:UagLiftedAuth = $null
    }
    return [pscustomobject]@{
        Name = $Row.Name; Environment = $Row.Environment; Fqdn = $Row.Fqdn; Port = $Row.Port
        Status = $status; IniStatus = $iniStatus; Files = @($files); Detail = (Protect-Text $detail); Identity = $identity
        DurationSec = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1); Lines = @($lines | ForEach-Object { Protect-Text $_ })
        Log = @($script:UagLiftedLog | ForEach-Object { Protect-Text $_ })
        FailedReads = @($failedReads | ForEach-Object { Protect-Text $_ }); OsCompliance = $osCompliance
    }
}

function Save-UagBaseline {
    # The export of one row made its baseline (0.11.0): every file of
    # export/<Name>/ of this run copied to <BaselineRoot>/<Name>/. The copy is
    # made in '<Name>.new' first; the baseline before is kept once, as
    # '<Name>.previous' (the one kept before it is deleted); then the new
    # folder takes the name. 'baseline.json' in the folder says when it was
    # saved, from which run and by which version. A baseline is a copy of an
    # export: it holds the configuration of the appliance and no secret (the
    # appliance masks them), and it is meant to be read by every administrator
    # of the fleet, so the folder is not restricted to the current user as a
    # run folder is. 0.11.22: baseline.json keeps osCompliance, what the
    # export knows of the OS compliance mode, from the state file of the run;
    # the key is left out when the run holds no record of it. Returns the
    # folder and the number of files; throws when the export holds no
    # deployment INI or the copy fails (the baseline before then stays as it
    # was), and when one of the three folders is the baseline of another row by
    # its own record: two names can give one folder name (uag/1 and uag_1),
    # and a row named UAG1.previous has the folder this function deletes for UAG1.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'called only for -SaveBaseline, the explicit ask of the administrator')]
    param([Parameter(Mandatory)][string]$BaselineRoot, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$RunDir)
    $src = Join-Path (Join-Path $RunDir 'export') (ConvertTo-UagFileToken -Value $Name)
    if (-not (Find-UagExportIni -Dir $src)) { throw "the export of $Name in this run holds no deployment INI (<host>-settings-<stamp>.ini): nothing to save as a baseline" }
    $dir = Get-UagBaselineDir -BaselineRoot $BaselineRoot -Name $Name
    $new = "$dir.new"; $prev = "$dir.previous"
    foreach ($d in $dir, $new, $prev) {
        $owner = Get-UagBaselineOwner -Dir $d
        if ($owner -and $owner -ine $Name) { throw "the folder $d holds the baseline of the row '$owner', and saving one for '$Name' would replace or delete it: the two names give one folder name. Rename one of the two rows, or delete the folder when '$owner' is no longer a row. Nothing was changed" }
    }
    $null = [IO.Directory]::CreateDirectory($BaselineRoot)
    if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Recurse -Force }
    $null = [IO.Directory]::CreateDirectory($new)
    $files = @(Get-ChildItem -LiteralPath $src -File)
    foreach ($f in $files) { Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $new $f.Name) -Force }
    $info = [ordered]@{ name = $Name; savedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm'); savedBy = [Environment]::UserName; machine = [Environment]::MachineName
                        fromRun = (Split-Path -Leaf $RunDir); version = [string]$script:Version; files = @($files | ForEach-Object { $_.Name } | Sort-Object) }
    $rec = if (Test-Path -LiteralPath (Get-UagStatePath -RunDir $RunDir -Name $Name) -PathType Leaf) { Get-UagProp (Get-UagState -RunDir $RunDir -Name $Name) 'exportInfo' } else { $null }
    if ($null -ne $rec -and $rec.PSObject.Properties['osCompliance']) { $info['osCompliance'] = [string]$rec.osCompliance }
    Write-Utf8File -Path (Join-Path $new 'baseline.json') -Text ($info | ConvertTo-Json -Depth 4)
    if (Test-Path -LiteralPath $dir) {
        if (Test-Path -LiteralPath $prev) { Remove-Item -LiteralPath $prev -Recurse -Force }
        Move-Item -LiteralPath $dir -Destination $prev
    }
    Move-Item -LiteralPath $new -Destination $dir
    return [pscustomobject]@{ Dir = $dir; Files = $files.Count; Previous = [bool](Test-Path -LiteralPath $prev) }
}

function Save-UagRunBaselines {
    # -SaveBaseline of an Export run: the export of every row whose state
    # reads exported becomes its baseline (Save-UagBaseline), one line per
    # row; a row which failed keeps the baseline it had, and a baseline
    # which cannot be written is one warning, never a failed row (the export
    # itself is in the run folder). 0.11.22: an export with a side read which
    # failed lacks a part of the appliance, so it never replaces a baseline;
    # one warning names the parts.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string]$RunDir, [Parameter(Mandatory)][string]$BaselineRoot)
    Write-UiBlank
    Write-UiText "  Baselines (-SaveBaseline), under ${BaselineRoot}:"
    foreach ($r in @($Rows)) {
        $st = Get-UagState -RunDir $RunDir -Name $r.Name
        $ok = ($st -and $st.steps.PSObject.Properties['export'] -and [string]$st.steps.export.result -eq 'ok')
        if (-not $ok) { Write-UiNote "    $($r.Name): not exported in this run; its baseline is left as it is"; continue }
        $gone = @(Get-UagExportFailedReads -State $st)
        if ($gone.Count -gt 0) {
            $why = "the export lacks a part of the appliance (side read(s) failed: $($gone -join '; ')), so it is not saved as the baseline; the baseline of $($r.Name) is left as it is. Export it again with -SaveBaseline when the appliance answers"
            Write-UiWarn "    [warn] $($r.Name): $(Protect-Text $why)"
            Write-ErrorEntry -Message "[warn] baseline of $($r.Name) not saved: $why" -Stage 'baseline' -Quiet
            Write-UagRunLog -RunDir $RunDir -Text "baseline $($r.Name) not saved: side read(s) failed: $(Protect-Text ($gone -join '; '))"
            continue
        }
        try {
            $b = Save-UagBaseline -BaselineRoot $BaselineRoot -Name ([string]$r.Name) -RunDir $RunDir
            Write-UiText "    $($r.Name): $($b.Files) file(s) saved as its baseline$(if ($b.Previous) { '; the baseline before is kept as ' + (Split-Path -Leaf $b.Dir) + '.previous' })"
            Write-UagRunLog -RunDir $RunDir -Text "baseline $($r.Name) saved $($b.Dir) files=$($b.Files)"
        } catch {
            Write-UiWarn "    [warn] $($r.Name): the baseline was not saved: $(Protect-Text ([string]$_.Exception.Message))"
            Write-ErrorEntry -Message "[warn] baseline of $($r.Name) not saved: $([string]$_.Exception.Message)" -Stage 'baseline' -Quiet
        }
    }
}

function Write-UagRowWarningEntries {
    # The '[warn]' lines of a row report in the error log (0.11.22): the log
    # holds every warning of a run, and the lines of an export were on the
    # console alone. The console line is the caller's. -Name: the row; -Stage:
    # the stage of each entry; -What: the words behind the stage, when the
    # lines come from another part of the row ('pre-change backup').
    param([Parameter(Mandatory)][string]$Name, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines = @(), [Parameter(Mandatory)][string]$Stage, [string]$What = '')
    foreach ($l in @($Lines)) {
        if ($l -notlike '[[]warn]*') { continue }
        Write-ErrorEntry -Message "[warn] $(if ($What) { $What } else { $Stage }) $Name`: $($l.Substring(6).Trim())" -Stage $Stage -Quiet
    }
}

function Invoke-UagExportMode {
    # Export for every selected row, in parallel when -ThrottleLimit allows
    # (reads only), with the state file advanced per appliance and -Resume
    # skipping appliances already exported with their files present.
    param([Parameter(Mandatory)][object[]]$Rows, [Parameter(Mandatory)][string]$RunDir, [pscredential]$Cred,
          [Parameter(Mandatory)][string]$Stamp, [int]$ThrottleLimit, [bool]$Resuming)
    $todo = [System.Collections.Generic.List[object]]::new()
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $Rows) {
        if ($Resuming) {
            $st = Get-UagState -RunDir $RunDir -Name $r.Name
            if ($st -and $st.state -eq 'exported' -and $st.steps.PSObject.Properties['export'] -and $st.steps.export.result -eq 'ok' -and
                @($st.steps.export.files | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) }).Count -eq 0) {
                Write-UiText "  [resume] $($r.Name): exported earlier in this run, files present; skipped"
                $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $r.Name; Environment = $r.Environment; Fqdn = $r.Fqdn; Step = 'export'; Result = 'skipped'; DurationSec = 0; Files = @($st.steps.export.files); Detail = 'already exported (resume)'; Timestamp = (Get-Date -Format 's') })))
                continue
            }
        }
        $todo.Add($r)
    }
    $ctx = @{ RunDir = $RunDir; Credential = $Cred; SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); Browser = [string]$Browser; InProcess = ($ThrottleLimit -le 1); Stamp = $Stamp; TimeoutSec = $script:RequestTimeout; SkipCertificateCheck = [bool]$SkipCertificateCheck
              NoIni = [bool]$NoIni; Redact = [bool]$Redact; AdminUIINI = [bool]$AdminUIINI; NoCertificates = [bool]$NoCertificates
              NoSamlMetadata = [bool]$NoSamlMetadata; SamlSpHostName = [string]$SamlSpHostName }
    $fns = @('Initialize-UiStyle', 'Get-WrappedLines', 'Register-Secret', 'Protect-Text', 'Write-Utf8File', 'Read-Utf8File', 'ConvertTo-UagFileToken',
             'Get-UagBasicHeader', 'Get-UagHttpStatus', 'Get-UagAuth', 'Connect-UagAuth', 'Close-UagAuth', 'Invoke-UagAuthRequest', 'Invoke-UagRequest',
             'Get-UagConnectionHint', 'Test-UagSettingsStructure', 'Get-UagIdentity', 'Protect-UagSettings', 'Protect-UagIniText',
             'ConvertTo-UagConsoleLines', 'Get-UagLiftedResult', 'Protect-UagExportFiles', 'Save-UagApplianceBackup', 'Invoke-UagExportRow', 'Open-UagRowAuth',
             'Get-UagSamlSessionField', 'Test-UagRedactKey', 'Test-UagIniCredentialKey', 'Test-UagUrlUserInfo', 'Hide-UagUrlUserInfo', 'ConvertTo-UagIoPath',
             # 0.11.22: Save-UagApplianceBackup finishes the deployable INI through these.
             'Protect-UagUrlValue', 'Add-UagRedactMark',
             'Complete-UagExportIni', 'ConvertTo-UagIpMode', 'Split-UagIniText', 'Get-UagIniLineMap', 'Set-UagIniLineValue', 'Clear-UagIniLineKey') + $script:UagLiftedFunctionNames
    $limit = $ThrottleLimit
    if ($limit -gt 1) { Write-UiText "  Exporting $($todo.Count) appliance(s), up to $limit at a time (reads only)" }
    $outs = @(Invoke-UagFleet -Rows @($todo) -Worker ${function:Invoke-UagExportRow} -Context $ctx -ThrottleLimit $limit -FunctionNames $fns)
    $i = 0
    # The step names of the sub-headings in one column: the longest lead of the run.
    $script:UiLeadWidth = 0
    foreach ($t in @($todo)) { $ld = "[$($todo.Count)/$($todo.Count)] $($t.Name)"; if ($ld.Length -gt $script:UiLeadWidth) { $script:UiLeadWidth = $ld.Length } }
    foreach ($o in ($outs | Sort-Object { [array]::IndexOf(@($todo | ForEach-Object { $_.Name }), $_.Name) })) {
        $i++
        $row = $todo | Where-Object { $_.Name -eq $o.Name } | Select-Object -First 1
        Write-UiStepHead -Lead "[$i/$($todo.Count)] $($o.Name)" -Step 'export' -Remark "($($o.Fqdn):$($o.Port))"
        # The files by their path under the run folder (the run names its folder once).
        foreach ($l0 in $o.Lines) { $l = Format-UiRunPath -Text $l0 -RunDir $RunDir; if ($l -like '*FAILED*') { Write-UiWarn "    $l" } elseif ($l -like '[[]warn]*') { Write-UiNote "    $l" } else { Write-UiText "    $l" } }
        Write-UagRowWarningEntries -Name ([string]$o.Name) -Lines @($o.Lines) -Stage 'export'
        $ok = ($o.Status -eq 'OK' -and $o.IniStatus -ne 'FAILED')
        $null = Write-UagState -RunDir $RunDir -Row $row -State $(if ($ok) { 'exported' } else { 'failed' }) -Step 'export' -Result $(if ($ok) { 'ok' } else { 'failed' }) -Detail $o.Detail -Files $o.Files -Identity $o.Identity -ErrorText $(if ($ok) { '' } else { $o.Detail }) -Extra (Get-UagExportRecord -Result $o)
        foreach ($l in @($o.Log)) { Write-UagRunLog -RunDir $RunDir -Text "export $($o.Name) $l" }
        Write-UagRunLog -RunDir $RunDir -Text "export $($o.Name) $($o.Status)/$($o.IniStatus) files=$(@($o.Files).Count) $($o.Detail)"
        if (-not $ok) { Write-ErrorEntry -Message "export $($o.Name): $($o.Detail)" -Stage 'export' -Quiet }
        $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $o.Name; Environment = $o.Environment; Fqdn = $o.Fqdn; Step = 'export'; Result = $(if ($ok) { 'ok' } else { 'failed' }); DurationSec = $o.DurationSec; Files = $o.Files; Detail = $o.Detail; Timestamp = (Get-Date -Format 's') })))
    }
    # The IdP metadata repair offer (UAG-14582, section F2), here in the main
    # process, after the fleet loop and never in a worker: a re-wrapped copy
    # next to each exported IdP metadata XML holding a CA:TRUE signing
    # certificate, with -RepairIdpMetadata or a yes at the one question of the
    # run. The copies join the files of their row, in the state file and in
    # the results. A row a resume skipped (exported earlier in this run) is
    # offered too, by its files of record, so a run stopped before its copies
    # were written gets them on the resume; a copy already there is kept.
    $offer = [System.Collections.Generic.List[object]]::new()
    foreach ($o in @($outs)) { $offer.Add($o) }
    foreach ($r in @($results | Where-Object { $_.Result -eq 'skipped' })) { $offer.Add([pscustomobject]@{ Name = $r.Name; Status = 'OK'; Files = @($r.Files); Lines = @() }) }
    $copies = Invoke-UagExportIdpRepair -Outputs @($offer) -NoSamlMetadata ([bool]$NoSamlMetadata)
    foreach ($n in @($copies.Keys)) {
        $row = $Rows | Where-Object { $_.Name -eq $n } | Select-Object -First 1
        $res = $results | Where-Object { $_.Name -eq $n -and $_.Step -eq 'export' } | Select-Object -Last 1
        $st = Get-UagState -RunDir $RunDir -Name $n
        if ($null -eq $row -or $null -eq $res -or $null -eq $st -or -not $st.steps.PSObject.Properties['export']) { continue }
        $res.Files = @(@($res.Files) + @($copies[$n]))
        $null = Write-UagState -RunDir $RunDir -Row $row -Step 'export' -Result ([string]$st.steps.export.result) -Detail ([string]$st.steps.export.detail) -Files @($res.Files)
        Write-UagRunLog -RunDir $RunDir -Text "export $n IdP metadata re-wrapped (UAG-14582): $(@($copies[$n] | ForEach-Object { Split-Path -Leaf $_ }) -join ', ')"
    }
    return @($results)
}
