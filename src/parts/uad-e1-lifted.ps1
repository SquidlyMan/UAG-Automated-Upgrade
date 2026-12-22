
# =============================================================================
#  SECTION E (lifted) - Certificate Manager blocks and, in the last sub-section
#  (R1), IdP metadata repair blocks, copied verbatim
#  Every function below is byte-identical to its reference copy:
#  Get-UAGServerCertificate.ps1 v1.09, and for sub-section R1
#  Repair-UagIdpMetadata.ps1 v1.04 (the # Source: line of each block
#  names its file, its version and its extent); tools/Compare-LiftedBlocks.ps1
#  reports drift per reference file. The comments are the voice of the two
#  tools' author; the region markers exclude them from the documentation-voice
#  check of tools/Test-AuthoredCode.ps1.
# =============================================================================
# region Lifted from Get-UAGServerCertificate.ps1 v1.09 and Repair-UagIdpMetadata.ps1 v1.04

# ---- E1. PEM helpers, the two interface chains, the certificate inventory backup ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1379-1394
# Normalise a certificate value as the UAG REST API hands it over into real
# PEM text: real newlines, LF only, no BOM, exactly one trailing newline.
# Three shapes occur: a string with real newlines (what /config/settings
# returns for proxyBlastPemCert, verified 2026-10-23), a string with CRLF,
# and a JSON-encoded string (surrounding quotes + literal \n) — the shape the
# v1.04 backups ended up with, because the chain endpoint returns a bare
# string, both property look-ups miss, and the fallback ConvertTo-Json'd it.
# Idempotent: real PEM in, the same PEM out. Block order is never changed.
function ConvertTo-PemText {
    param([string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim()
    if ($t.Length -ge 2 -and $t[0] -eq '"' -and $t[$t.Length - 1] -eq '"') {
        # JSON string literal: let the JSON parser undo the escaping.
        try   { $t = [string](ConvertFrom-Json -InputObject $t -ErrorAction Stop) }
        catch { $t = $t.Substring(1, $t.Length - 2) }
    }
    if (-not $t.Contains("`n") -and $t.Contains('\n')) {
        # Escaped newlines without quotes (e.g. copied out of a JSON file).
        $t = $t -replace '\\r\\n', "`n" -replace '\\n', "`n"
    }
    $t = $t -replace "`r`n", "`n" -replace "`r", "`n"
    return $t.TrimEnd("`n") + "`n"
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1398-1403
# Remove any private-key block from PEM text. Backups and exports written by
# this tool only ever contain PUBLIC certificates; a key never reaches disk.
function Remove-PemPrivateKey {
    param([string] $Pem)
    if ([string]::IsNullOrEmpty($Pem)) { return '' }
    $clean = $Pem -replace '(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----\n?', ''
    return $clean
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1405-1442
function Save-RawChain {
    param($Raw, [string] $TargetEntity, [string] $DisplayName, [string] $Dir, [string] $Hostname)
    if (-not (Test-Path $Dir)) {
        try {
            New-Item -ItemType Directory -Path $Dir -ErrorAction Stop | Out-Null
        } catch {
            throw "Cannot create backup directory '$Dir': $($_.Exception.Message)"
        }
    }
    # One stamp per run (set in the main flow); standalone callers (unit
    # harnesses) fall back to the clock.
    $runStamp = Get-Variable -Name '_runStamp' -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $stamp    = if ($runStamp) { [string]$runStamp } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
    $safeName = $DisplayName -replace '\s+', '_'
    $file     = Join-Path $Dir "$Hostname-$safeName-$stamp.pem"
    # GET /v1/config/certs/ssl/<entity> returns the chain as a bare string;
    # older/other shapes wrap it in an object. Take the string as-is and only
    # fall back to the object properties (then JSON) when it is not one.
    $pemSrc = if ($Raw -is [string]) { $Raw }
              elseif ($null -ne $Raw) {
                  $Raw.PSObject.Properties['certChainPem']?.Value       ??
                  $Raw.PSObject.Properties['certificateChain']?.Value   ??
                  ($Raw | ConvertTo-Json -Depth 10)
              } else { '' }
    $pem = ConvertTo-PemText -Text ([string]$pemSrc)
    if ($pem -match 'PRIVATE KEY') {
        $pem = ConvertTo-PemText -Text (Remove-PemPrivateKey -Pem $pem)
        Write-Warning "[$DisplayName] The response carried private-key material; it was NOT written to the backup."
        Write-Log 'WARN' "[$TargetEntity] Private-key block dropped from the chain backup (never persisted)"
    }
    if ([string]::IsNullOrWhiteSpace($pem) -or $pem -notmatch '-----BEGIN ') {
        throw "The UAG returned no PEM certificate chain for '$DisplayName'; nothing was written."
    }
    # Plain PEM: LF line ends, no BOM, one trailing newline (openssl / X509 readable).
    [IO.File]::WriteAllText($file, $pem, [Text.UTF8Encoding]::new($false))
    Write-Host "  Backed up chain to $file" -ForegroundColor DarkCyan
    Write-Log 'ACTION' "[$TargetEntity] Backed up certificate chain to: $file"
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1446-1456
# File-name token: anything outside [A-Za-z0-9._-] becomes '-', runs of '-'
# or '.' collapse, leading/trailing '-'/'.' go, length is capped.
function ConvertTo-SafeFileToken {
    param([string] $Text, [int] $MaxLength = 64)
    $s = [string]$Text
    if ([string]::IsNullOrWhiteSpace($s)) { return 'unnamed' }
    $s = $s -replace '[^A-Za-z0-9._-]', '-'
    $s = $s -replace '-{2,}', '-' -replace '\.{2,}', '.'
    $s = $s.Trim([char[]]@('-', '.'))
    if ($s.Length -gt $MaxLength) { $s = $s.Substring(0, $MaxLength).TrimEnd([char[]]@('-', '.')) }
    if ([string]::IsNullOrEmpty($s)) { return 'unnamed' }
    return $s
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1464-1532
# Write every certificate of the inventory that carries a PEM to
# <Dir>/<Hostname>-<Location>-<Name>-<timestamp>.pem (public certificates
# only; thumbprint-only records are listed, private keys are never written).
# $Records: the flat list produced by the inventory reader —
#   Location, Kind, Name, Pem, Parsed, Subject, Issuer, NotBefore, NotAfter,
#   Sha1, Sha256, IsCA, Source (Pem = text with real newlines or $null).
function Save-UagCertInventory {
    param($Records, [string] $Dir, [string] $Hostname)
    if (-not (Test-Path $Dir)) {
        try {
            New-Item -ItemType Directory -Path $Dir -ErrorAction Stop | Out-Null
        } catch {
            throw "Cannot create backup directory '$Dir': $($_.Exception.Message)"
        }
    }
    # One stamp per run (set in the main flow); standalone callers (unit
    # harnesses) fall back to the clock.
    $runStamp = Get-Variable -Name '_runStamp' -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $stamp   = if ($runStamp) { [string]$runStamp } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
    $used    = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $saved   = [System.Collections.Generic.List[string]]::new()
    $thumbs  = [System.Collections.Generic.List[string]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()

    foreach ($r in @($Records)) {
        if ($null -eq $r) { continue }
        $loc  = [string]($r.PSObject.Properties['Location']?.Value)
        $kind = [string]($r.PSObject.Properties['Kind']?.Value)
        $name = [string]($r.PSObject.Properties['Name']?.Value)
        $pem  = [string]($r.PSObject.Properties['Pem']?.Value)
        $label = if ($name) { "$loc / $name" } else { "$loc / $kind" }
        if ($kind -eq 'PrivateKeyPresent') {
            $skipped.Add("$label : private key material, never written")
            continue
        }
        if ([string]::IsNullOrWhiteSpace($pem)) {
            $thumbs.Add($label)
            continue
        }
        $text = ConvertTo-PemText -Text $pem
        if ($text -match 'PRIVATE KEY') {
            $skipped.Add("$label : contains a private key, never written")
            continue
        }
        if ($text -notmatch '-----BEGIN ') {
            $skipped.Add("$label : value is not PEM, nothing to save")
            continue
        }
        $locTok  = ConvertTo-SafeFileToken -Text $loc
        $nameTok = ConvertTo-SafeFileToken -Text $(if ($name) { $name } else { $kind })
        $base    = "$Hostname-$locTok-$nameTok-$stamp"
        $file    = Join-Path $Dir "$base.pem"
        $dup     = 2
        while ($used.Contains($file) -or (Test-Path -LiteralPath $file)) {
            $file = Join-Path $Dir "$base-$dup.pem"
            $dup++
        }
        [void]$used.Add($file)
        [IO.File]::WriteAllText($file, $text, [Text.UTF8Encoding]::new($false))
        $saved.Add($file)
        Write-Host "  Backed up $label ($kind) to $file" -ForegroundColor DarkCyan
        Write-Log 'ACTION' "[$loc] Backed up certificate '$name' ($kind) to: $file"
    }

    Write-Host ("  Certificate inventory: {0} PEM file(s) written to {1}" -f $saved.Count, $Dir) -ForegroundColor DarkCyan
    foreach ($t in $thumbs)  { Write-Host "  $t : thumbprint only, nothing to save" -ForegroundColor DarkGray }
    foreach ($s in $skipped) { Write-Host "  $s" -ForegroundColor DarkYellow }
    Write-Log 'INFO' ("Certificate inventory backup: {0} file(s) written, {1} thumbprint-only, {2} skipped" -f `
                      $saved.Count, $thumbs.Count, $skipped.Count)
    return [pscustomobject]@{
        Saved          = @($saved)
        ThumbprintOnly = @($thumbs)
        Skipped        = @($skipped)
    }
}

# ---- E2. SAML metadata set and backup (v1.06) ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1566-1591
function Get-UagSpMetadataItems {
    # Normalises the uploaded service-provider metadata list (the aggregate's
    # serviceProviderMetadataList or GET /v1/config/sp-metadata; items carry
    # spName, metadataXml, encryptAssertion) into objects with those three
    # properties. An item whose metadataXml is missing is completed from
    # GET /v1/config/sp-metadata/<name> (text/xml). Returns an array.
    param([string] $Token, $List)
    $out = @()
    foreach ($sp in @(Get-UagListItems $List)) {
        if ($null -eq $sp) { continue }
        $nm  = [string](Get-UagProp $sp 'spName')
        if ([string]::IsNullOrWhiteSpace($nm)) { continue }
        $xml = [string](Get-UagProp $sp 'metadataXml')
        if ([string]::IsNullOrWhiteSpace($xml)) {
            $xml = Invoke-UagXmlGet -Token $Token -Path "v1/config/sp-metadata/$([uri]::EscapeDataString($nm))"
        }
        if ([string]::IsNullOrWhiteSpace($xml)) { continue }
        $enc = Get-UagProp $sp 'encryptAssertion'
        $out += [pscustomobject]@{
            spName           = $nm
            metadataXml      = [string]$xml
            encryptAssertion = [bool]($null -ne $enc -and ([string]$enc) -ieq 'true')
        }
    }
    return @($out)
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1593-1706
function Get-UagSamlMetadataSet {
    # Every SAML metadata document the appliance holds, as records
    # @{ Kind; Name; Xml; Bytes; Source }, for Save-UagSamlMetadata:
    #   IdP          external IdP metadata uploaded to the UAG: the
    #                aggregate's idPExternalMetadataSettingsList (base64;
    #                the decoded bytes are kept so the file re-encodes to
    #                the same value), else GET /v1/config/idp-ext-metadata
    #   SP           service-provider metadata uploaded to the UAG: the
    #                aggregate's serviceProviderMetadataList, else
    #                GET /v1/config/sp-metadata (the aggregate's list can
    #                be empty)
    #   UagIdP       the appliance's own IdP metadata (UAG as identity
    #                provider): GET /v1/config/idp-metadata, tried only when
    #                identityProviderMetaData or idpMediaType is configured
    #   SPGenerated  with -SpHostName only: the SP metadata the appliance
    #                GENERATES for an external host name, one per SAML edge
    #                service (Horizon = portal, a web reverse proxy = its
    #                instanceId) and one for admin SAML; the documents an
    #                administrator registers at the IdP. As seen on 2609:
    #                entity ID https://<host>/<instanceId>, consumer
    #                .../samlsso; admin audience
    #                https://<host>:<adminPort>/admin.
    #                A document the appliance does not return is reported
    #                as a record with Xml = $null.
    # Read-only and best-effort; never throws; returns an array.
    param([string] $Token, $Settings, [string] $SpHostName = '')
    $out = @()

    # ── external IdP metadata ──────────────────────────────────────────
    $idps = @(Get-UagListItems (Get-UagProp $Settings 'idPExternalMetadataSettingsList'))
    if ($idps.Count -eq 0) {
        $idps = @(Get-UagListItems (Invoke-UagJsonGet -Token $Token -Path 'v1/config/idp-ext-metadata'))
    }
    $i = 0
    foreach ($idp in $idps) {
        $i++
        $eid = [string](Get-UagProp $idp 'entityID')
        $raw = [string](Get-UagProp $idp 'metadata')
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $bytes = $null
        try { $bytes = [Convert]::FromBase64String($raw.Trim()) } catch { $bytes = $null }
        if (($null -eq $bytes -or $bytes.Length -eq 0) -and $raw.TrimStart().StartsWith('<')) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($raw)   # already plain XML
        }
        if ($null -eq $bytes -or $bytes.Length -eq 0) { continue }
        $out += [pscustomobject]@{
            Kind = 'IdP'; Name = $(if ($eid) { $eid } else { "idp$i" })
            Xml = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF); Bytes = $bytes
            Source = "idPExternalMetadataSettingsList[$($i - 1)].metadata"
        }
    }

    # ── uploaded SP metadata ───────────────────────────────────────────
    $sps = @(Get-UagSpMetadataItems -Token $Token -List (Get-UagProp $Settings 'serviceProviderMetadataList'))
    $spSrc = 'serviceProviderMetadataList'
    if ($sps.Count -eq 0) {
        $sps = @(Get-UagSpMetadataItems -Token $Token -List (Invoke-UagJsonGet -Token $Token -Path 'v1/config/sp-metadata'))
        $spSrc = 'GET /v1/config/sp-metadata'
    }
    foreach ($sp in $sps) {
        $out += [pscustomobject]@{
            Kind = 'SP'; Name = $sp.spName; Xml = $sp.metadataXml; Bytes = $null
            Source = "$spSrc [spName=$($sp.spName)]"
        }
    }

    # ── the UAG's own IdP metadata (UAG as identity provider) ──────────
    $ipm = Get-UagProp $Settings 'identityProviderMetaData'
    $imt = Get-UagProp (Get-UagProp $Settings 'idpMediaType') 'metadataXml'
    if ($null -ne $ipm -or -not [string]::IsNullOrWhiteSpace([string]$imt)) {
        $xml = Invoke-UagXmlGet -Token $Token -Path 'v1/config/idp-metadata'
        $out += [pscustomobject]@{
            Kind = 'UagIdP'; Name = 'idp-metadata'; Xml = $xml; Bytes = $null
            Source = 'GET /v1/config/idp-metadata'
        }
    }

    # ── generated SP metadata (opt-in) ─────────────────────────────────
    if (-not [string]::IsNullOrWhiteSpace($SpHostName)) {
        $hostTok = [uri]::EscapeDataString($SpHostName)
        foreach ($es in @(Get-UagListItems (Get-UagProp $Settings 'edgeServiceSettingsList'))) {
            $ident = [string](Get-UagProp $es 'identifier')
            $idpId = [string](Get-UagProp $es 'idpEntityID')
            if ([string]::IsNullOrWhiteSpace($idpId)) { continue }
            $inst = $null; $name = $null
            if ($ident -eq 'VIEW') { $inst = 'portal'; $name = 'Horizon' }
            elseif ($ident -eq 'WEB_REVERSE_PROXY') {
                $inst = [string](Get-UagProp $es 'instanceId')
                if ([string]::IsNullOrWhiteSpace($inst)) { continue }
                $name = "WebReverseProxy-$inst"
            } else { continue }
            $path = "v1/config/sp-ext-metadata/$hostTok/$([uri]::EscapeDataString($inst))" +
                    "?idpEntityID=$([uri]::EscapeDataString($idpId))&signAuthNRequestWithAdminCert=false"
            $out += [pscustomobject]@{
                Kind = 'SPGenerated'; Name = $name; Xml = (Invoke-UagXmlGet -Token $Token -Path $path)
                Bytes = $null; Source = "GET /$path"
            }
        }
        $adm = Get-UagProp $Settings 'adminSAMLSettings'
        $admOn = Get-UagProp $adm 'enable'
        $admId = [string](Get-UagProp $adm 'entityId')
        if ($null -ne $admOn -and ([string]$admOn) -ieq 'true' -and -not [string]::IsNullOrWhiteSpace($admId)) {
            $sign = Get-UagProp $adm 'signAuthNRequestWithAdminCert'
            $signTok = if ($null -ne $sign -and ([string]$sign) -ieq 'true') { 'true' } else { 'false' }
            $path = "v1/config/sp-ext-metadata/$hostTok" +
                    "?idpEntityID=$([uri]::EscapeDataString($admId))&signAuthNRequestWithAdminCert=$signTok"
            $out += [pscustomobject]@{
                Kind = 'SPGenerated'; Name = 'Admin'; Xml = (Invoke-UagXmlGet -Token $Token -Path $path)
                Bytes = $null; Source = "GET /$path"
            }
        }
    }
    return @($out)
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1708-1763
function Save-UagSamlMetadata {
    # One XML file per record of Get-UagSamlMetadataSet:
    # <Dir>/<Hostname>-SAML-<Kind>-<Name>-<stamp>.xml (UTF-8, no BOM; the
    # exact decoded bytes for the external IdP metadata so the file
    # re-encodes to the value the appliance holds). Never overwrites; one
    # stamp per run. Records without a document are listed, not saved.
    param($Records, [string] $Dir, [string] $Hostname)
    if (-not (Test-Path $Dir)) {
        try {
            New-Item -ItemType Directory -Path $Dir -ErrorAction Stop | Out-Null
        } catch {
            throw "Cannot create backup directory '$Dir': $($_.Exception.Message)"
        }
    }
    $runStamp = Get-Variable -Name '_runStamp' -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $stamp    = if ($runStamp) { [string]$runStamp } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
    $used     = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $saved    = [System.Collections.Generic.List[string]]::new()
    $missing  = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($Records)) {
        if ($null -eq $r) { continue }
        $kind  = [string](Get-UagProp $r 'Kind')
        $name  = [string](Get-UagProp $r 'Name')
        $xml   = [string](Get-UagProp $r 'Xml')
        $bytes = Get-UagProp $r 'Bytes'
        $label = "SAML $kind metadata '$name'"
        if ([string]::IsNullOrWhiteSpace($xml) -and ($null -eq $bytes -or $bytes.Length -eq 0)) {
            $missing.Add("$label : not returned by the appliance ($(Get-UagProp $r 'Source'))")
            continue
        }
        $base = "$Hostname-SAML-$(ConvertTo-SafeFileToken -Text $kind)-$(ConvertTo-SafeFileToken -Text $name)-$stamp"
        $file = Join-Path $Dir "$base.xml"
        $dup  = 2
        while ($used.Contains($file) -or (Test-Path -LiteralPath $file)) {
            $file = Join-Path $Dir "$base-$dup.xml"
            $dup++
        }
        [void]$used.Add($file)
        if ($null -ne $bytes -and $bytes.Length -gt 0) {
            [IO.File]::WriteAllBytes($file, [byte[]]$bytes)
        } else {
            [IO.File]::WriteAllText($file, $xml.TrimEnd() + "`n", [Text.UTF8Encoding]::new($false))
        }
        $saved.Add($file)
        Write-Host "  Backed up $label to $file" -ForegroundColor DarkCyan
        Write-Log 'ACTION' "[SAML:$kind] Backed up metadata '$name' to: $file"
    }
    if ($saved.Count -eq 0 -and $missing.Count -eq 0) {
        Write-Host '  SAML metadata: nothing configured on this appliance.' -ForegroundColor DarkGray
    } else {
        Write-Host ("  SAML metadata: {0} XML file(s) written to {1}" -f $saved.Count, $Dir) -ForegroundColor DarkCyan
    }
    foreach ($m in $missing) { Write-Host "  $m" -ForegroundColor DarkYellow }
    Write-Log 'INFO' ("SAML metadata backup: {0} file(s) written, {1} not returned" -f $saved.Count, $missing.Count)
    return [pscustomobject]@{ Saved = @($saved); Missing = @($missing) }
}

# ---- E3. The two auth-method objects (CA list, SecurID certificate) ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1846-1857
function Get-UagAuthMethodCertificates {
    # The two auth-method objects that carry certificates, for
    # Get-UagCertInventory -AuthMethods: CertificateAuth (X.509 —
    # caCertificates, a PEM list) and SecurID (certificateRest, the RSA
    # Authentication Manager server certificate). Either is $null when the
    # method is absent or the call fails.
    param([string] $Token)
    return [pscustomobject]@{
        CertificateAuth = Get-UagAuthMethodSettings -Token $Token -Method 'certificate-auth'
        SecurID         = Get-UagAuthMethodSettings -Token $Token -Method 'securid-auth'
    }
}

# ---- E4. Deployment INI builder and the export orchestrator ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1860-1868
# Scalar-to-string for INI values. Bools → lowercase; arrays → comma-joined; null → ''.
function ConvertTo-IniValue {
    param($Value)
    if ($null -eq $Value)   { return '' }
    if ($Value -is [bool])  { return $Value.ToString().ToLower() }
    if ($Value -isnot [string] -and $Value -is [System.Collections.IEnumerable]) {
        return ($Value | ForEach-Object { [string]$_ }) -join ','
    }
    return [string]$Value
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1873-1878
# SAML binding as the deploy INI expects it: the REST API returns HTTP-POST /
# HTTP-ARTIFACT, the admin-UI export writes POST / ARTIFACT and the 2606
# uagdeploy module rejects anything else (ValidateIdpBindingType).
function ConvertTo-UagIniBindingType {
    param($Value)
    $v = [string]$Value
    if ($v -match '^(?i)HTTP-(POST|ARTIFACT)$') { return $Matches[1].ToUpper() }
    return $v
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1883-1910
# Flatten a value into bare key=value lines for use *inside* an INI section.
# Keys are relative — no section name prefix.
# Nested objects use dot notation; arrays append a 1-based index to the key.
function ConvertTo-IniKeyValues {
    param($Value, [string] $Key = '')
    if ($null -eq $Value) {
        if ($Key) { return @("$Key=") } else { return @() }
    }
    if ($Value -is [bool]) { return @("$Key=$($Value.ToString().ToLower())") }
    if ($Value -is [string] -or $Value -is [int] -or $Value -is [long] -or
        $Value -is [double]  -or $Value -is [decimal]) {
        if ($Key) { return @("$Key=$Value") } else { return @() }
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $lines = @()
        foreach ($p in $Value.PSObject.Properties) {
            $child = if ($Key) { "$Key.$($p.Name)" } else { $p.Name }
            $lines += ConvertTo-IniKeyValues -Value $p.Value -Key $child
        }
        return $lines
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $lines = @(); $i = 1
        foreach ($item in $Value) {
            $lines += ConvertTo-IniKeyValues -Value $item -Key "$Key$i"
            $i++
        }
        return $lines
    }
    if ($Key) { return @("$Key=$Value") } else { return @() }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1913-1924
# Helper: unwrap a UAG list-wrapper object {someList:[...]} → flat array.
function Get-UagListItems {
    param($Wrapper)
    if ($null -eq $Wrapper) { return @() }
    # 2503 wrappers hold the list as their only property; the 2606
    # syslogSettings wrapper leads with scalar PEM/flag properties, so take
    # the first property that actually is a list.
    foreach ($p in @($Wrapper.PSObject.Properties)) {
        if ($p.Value -is [System.Collections.IEnumerable] -and
            $p.Value -isnot [string]) { return @($p.Value) }
    }
    return @()
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1928-2559
# Build a properly-sectioned INI from UAG settings, with section names matching
# those produced by the UAG admin UI export.
function ConvertTo-IniText {
    param(
        $Settings,
        # -AdminUI: produce a byte-exact match to a manual admin-UI export by
        # dropping the values the API returns but the UI omits, and sorting
        # edge-service / syslog section bodies into the UI's ordinal order.
        # Default (off) keeps every API value — a deployment-ready superset.
        [switch] $AdminUI,
        # UAG release as a YYMM integer (Get-UagVersion; 0 = unknown). Only
        # -AdminUI output changes with it: the 2606 admin-UI export adds keys
        # and quotes values that the 2503 export did not.
        [int] $Release = 0,
        # Multi-line values (PEM certificates such as the Horizon
        # proxyBlastPemCert) cannot live in an INI line and uagdeploy reads
        # those keys as FILE PATHS. The builder puts the text into $SideFiles
        # (name -> content) and writes key=<path>; Export-UagSettings saves the
        # files next to the INI. $SideFilePath is the directory + file-name
        # stem used for those names ('' = bare names, for tests).
        [hashtable] $SideFiles = $null,
        [string] $SideFilePath = ''
    )
    $ui2606 = $AdminUI -and ($Release -ge 2606)

    # Blob value -> side file; returns the INI line to emit. The admin-UI
    # export never writes blob bodies: it leaves the key EMPTY
    # (proxyBlastPemCert=, metadataXmlFile=), a pointer for the admin to
    # fill in. -AdminUI
    # mirrors that; the default export points at the file so uagdeploy can
    # read it (GetHorizonCertificatePEM, GetTrustedCertificates,
    # GetIDPExternalMetadataSettings and GetSSHPublicKeys all take paths).
    # $Value is text (PEM, SSH key) or a byte[] (decoded IdP metadata XML,
    # written verbatim so it re-encodes to the same base64). A value holding
    # a private key is never written: the key stays an empty pointer.
    function Add-SideFileLine {
        param([string] $Section, [string] $Key, $Value, [string] $Extension = 'pem')
        $name = "$Section-$Key.$Extension"
        $full = if ($SideFilePath) { "$SideFilePath-$name" } else { $name }
        if ($Value -is [string] -and $Value -match 'PRIVATE KEY') {
            Write-Warning "[$Section] $Key holds a private key; it is never exported to a side file. Supply the key file by hand."
            return "$Key="
        }
        if ($null -ne $SideFiles) { $SideFiles[$full] = $Value }
        if ($AdminUI) { return "$Key=" }
        return "$Key=$full"
    }

    # trustedCertificates [{name,data}] -> one side file per entry and the
    # trustedCertN=<file> keys uagdeploy reads from the section (2606
    # uagdeploy.psm1 GetTrustedCertificates, line 841: trustedCert1, 2, ...
    # until the first empty one; the file's basename becomes the entry
    # name). Nothing is emitted for an empty list.
    function Get-TrustedCertLines {
        param([string] $Section, $List)
        $lines = [System.Collections.Generic.List[string]]::new()
        $tn = 1
        foreach ($tc in @($List)) {
            if ($null -eq $tc) { continue }
            $data = if ($tc -is [string]) { $tc } else { [string]($tc.PSObject.Properties['data']?.Value) }
            if ([string]::IsNullOrWhiteSpace($data)) { continue }
            $lines.Add((Add-SideFileLine -Section $Section -Key "trustedCert$tn" -Value $data -Extension 'pem'))
            $tn++
        }
        return ,$lines
    }

    # Values present in the REST API but dropped by a manual admin-UI export.
    # Only suppressed when -AdminUI is set.
    $uiDropGeneral  = @('forcedRestart', 'hostClockSyncSupported',
                        'ipMode', 'ipModeforNIC2')
    $uiDropAdminPol = @('adminPasswordPolicyMinClass', 'adminPasswordPolicyDifok')
    $uiDropEdge     = @('enabled', 'identifier', 'airwatchComponentsInstalled',
                        'airwatchAgentStartUpMode', 'serviceHost', 'servicePort',
                        'serviceName', 'serviceInstallStatus', 'runningMode',
                        'serviceConfigurationFailed', 'configuredService',
                        # Horizon flags the 2606 UI export omits (uagdeploy
                        # never reads them)
                        'blastEnabled', 'blastReverseConnectionEnabled',
                        'pcoipEnabled', 'tunnelEnabled')
    $uiDropSyslog   = @('tlsSyslogServerSettings', 'tlsMqttServerSettings',
                        'syslogServerCACertPem')

    # Ordinal sort of "key=value" lines, dropping any whose key is in $Drop.
    # Used to render section bodies in admin-UI order when -AdminUI is set.
    function Format-AdminUiLines {
        param([System.Collections.Generic.List[string]] $Lines, [string[]] $Drop)
        $kept = foreach ($l in $Lines) {
            $k = ($l -split '=', 2)[0]
            if ($Drop -notcontains $k) { $l }
        }
        $arr = [string[]]@($kept)
        [System.Array]::Sort($arr, [System.StringComparer]::Ordinal)
        $arr
    }

    $out  = [System.Collections.Generic.List[string]]::new()
    $snmp = [System.Collections.Generic.List[string]]::new()
    $heap = [System.Collections.Generic.List[string]]::new()

    # ── [General]: generalSettings + systemSettings ───────────────────────
    # Assemble into a key→value map so [General] can be emitted in admin-UI /
    # uagdeploy order: OVF deployment block first, then system settings
    # (ordinal-sorted), then adminPasswordPolicy* keys last. Matching that
    # layout keeps the export drop-in compatible with PowerShell deployments.
    $genMap   = [ordered]@{}   # all scalar [General] keys
    $adminPol = [ordered]@{}   # adminPasswordPolicy* keys (emitted last)

    if ($Settings.generalSettings) {
        foreach ($p in $Settings.generalSettings.PSObject.Properties) {
            $genMap[$p.Name] = ConvertTo-IniValue $p.Value
        }
    }
    if ($Settings.systemSettings) {
        foreach ($p in $Settings.systemSettings.PSObject.Properties) {
            switch ($p.Name) {
                'snmpSettings' {
                    if ($p.Value) {
                        foreach ($sp in $p.Value.PSObject.Properties) {
                            $snmp.Add("$($sp.Name)=$(ConvertTo-IniValue $sp.Value)")
                        }
                    }
                }
                'heapDumpSettings' {
                    if ($p.Value) {
                        foreach ($hp in $p.Value.PSObject.Properties) {
                            $heap.Add("$($hp.Name)=$(ConvertTo-IniValue $hp.Value)")
                        }
                    }
                }
                'coreDumpSettings' {
                    if ($p.Value) {
                        foreach ($cp in $p.Value.PSObject.Properties) {
                            $genMap[$cp.Name] = ConvertTo-IniValue $cp.Value
                        }
                    }
                }
                'adminPasswordPolicySettings' {
                    if ($p.Value) {
                        # Map API keys (passwordPolicyXxx) to admin UI names where the UI export
                        # uses a different label. Keys not in the map are preserved with an
                        # adminPasswordPolicy<Suffix> name so no API value is lost.
                        $adminPolicyMap = @{
                            'passwordPolicyMinLen'        = 'adminPasswordPolicyMinLen'
                            'passwordPolicyUnlockTime'    = 'adminPasswordPolicyUnlockTime'
                            'passwordPolicyFailedLockout' = 'adminPasswordPolicyFailedLockoutCount'
                        }
                        foreach ($ap in $p.Value.PSObject.Properties) {
                            $mappedKey = $adminPolicyMap[$ap.Name]
                            if (-not $mappedKey) {
                                # Preserve unmapped keys: passwordPolicyMinClass -> adminPasswordPolicyMinClass
                                $suffix    = $ap.Name -replace '^passwordPolicy', ''
                                $mappedKey = "adminPasswordPolicy$suffix"
                            }
                            $adminPol[$mappedKey] = ConvertTo-IniValue $ap.Value
                        }
                    }
                }
                'passwordPolicySettings' {
                    if ($p.Value) {
                        foreach ($pp in $p.Value.PSObject.Properties) {
                            $genMap[$pp.Name] = ConvertTo-IniValue $pp.Value
                        }
                    }
                }
                'sshPublicKeys' {
                    # The API returns [{name,data}]; a deploy INI references
                    # key FILES ([General] sshPublicKeyN=path, read by the
                    # 2606 module's GetSSHPublicKeys when sshEnabled and
                    # sshKeyAccessEnabled are true; it requires "ssh-rsa" in
                    # the file). Write each key to a .pub side file and point
                    # the key at it. Skipped in -AdminUI mode (how the UI
                    # writes them is not known here).
                    if (-not $AdminUI -and $p.Value) {
                        $kn = 1
                        foreach ($k in @($p.Value)) {
                            if ($null -eq $k) { continue }
                            $kd = if ($k -is [string]) { $k } else { [string]($k.PSObject.Properties['data']?.Value) }
                            if ([string]::IsNullOrWhiteSpace($kd)) {
                                $genMap["sshPublicKey$kn"] = ''
                            } else {
                                $genMap["sshPublicKey$kn"] = ((Add-SideFileLine -Section 'General' -Key "sshPublicKey$kn" -Value $kd -Extension 'pub') -split '=', 2)[1]
                            }
                            $kn++
                        }
                    }
                }
                default {
                    if ($null -eq $p.Value) {
                        $genMap[$p.Name] = ''
                    } elseif ($p.Value -is [string] -and $p.Value.Contains("`n")) {
                        $genMap[$p.Name] = ((Add-SideFileLine -Section 'General' -Key $p.Name -Value $p.Value) -split '=', 2)[1]
                    } elseif ($p.Value -isnot [System.Management.Automation.PSCustomObject] -and
                              ($p.Value -isnot [System.Collections.IEnumerable] -or $p.Value -is [string])) {
                        $genMap[$p.Name] = ConvertTo-IniValue $p.Value
                    }
                }
            }
        }
    }

    # ── Normalise NIC mode keys for deployment ────────────────────────────
    # The REST API returns ipMode0/1/2 as display values ('IPv4'); the
    # uagdeploy tooling's GetNetOptions only understands allocation-mode values
    # ('STATICV4', 'DHCPV4', 'STATICV6', ...). An unrecognised ipMode falls
    # through to the STATICV4+STATICV6 branch and aborts deployment with
    # "Error: missing value v6ipN". The authoritative value is ip<n>AllocationMode.
    foreach ($n in 0, 1, 2) {
        $alloc = [string]$genMap["ip${n}AllocationMode"]
        if ($alloc) {
            $genMap["ipMode$n"] = $alloc
        } elseif ($genMap["ipMode$n"] -eq 'IPv4') {
            $genMap["ipMode$n"] = 'STATICV4'
        } elseif ($genMap["ipMode$n"] -eq 'IPv6') {
            $genMap["ipMode$n"] = 'STATICV6'
        }
    }
    # The REST API names a static IPv6 prefix ipv6prefix<n>; uagdeploy reads
    # v6ipprefix<n> and stops with "Error: missing value v6ipprefix<n>" when
    # v6ip<n> comes without it. Default export only: how the admin UI spells
    # the key on an appliance with a static IPv6 address is not known here.
    if (-not $AdminUI) {
        foreach ($n in 0, 1, 2) {
            if (-not $genMap.Contains("ipv6prefix$n")) { continue }
            if (-not [string]$genMap["v6ipprefix$n"]) { $genMap["v6ipprefix$n"] = $genMap["ipv6prefix$n"] }
            $genMap.Remove("ipv6prefix$n")
        }
    }

    # ── Deployment-only keys absent from /config/settings ─────────────────
    # These appear in admin-UI exports and uagdeploy INIs (the UI sources them
    # from OVF / deployment data) but the settings aggregate leaves them out.
    # Emit documented defaults so the export is a clean, deployment-ready INI.
    # API values are never overwritten — defaults apply only when the key is
    # absent: Export-UagSettings merges the real dsComplianceOS beforehand.
    $deployDefaults = [ordered]@{
        diskMode                = ''
        ds                      = ''
        name                    = ''
        netBackendNetwork       = ''
        netInternet             = ''
        netManagementNetwork    = ''
        source                  = ''
        target                  = ''
        dsComplianceOS          = 'false'
        enabledAdvancedFeatures = ''
    }
    foreach ($k in $deployDefaults.Keys) {
        if (-not $genMap.Contains($k)) { $genMap[$k] = $deployDefaults[$k] }
    }

    # ── Emit [General] in admin-UI / deployment order ─────────────────────
    # 1) OVF deployment block (fixed order), 2) system settings (ordinal sort,
    #    matching the admin-UI export which sorts uppercase before lowercase),
    # 3) adminPasswordPolicy* keys (ordinal sort) last.
    $deployOrder = @(
        'defaultGateway', 'deploymentOption', 'diskMode', 'ds',
        'forceNetmask0', 'forceNetmask1', 'ip0', 'ip0AllocationMode',
        'ip1', 'ip1AllocationMode', 'name', 'netBackendNetwork',
        'netInternet', 'netManagementNetwork', 'netmask0', 'netmask1',
        'source', 'target'
    )
    $deploySet = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]$deployOrder, [System.StringComparer]::Ordinal)

    $out.Add('[General]')
    foreach ($k in $deployOrder) {
        $v = if ($genMap.Contains($k)) { $genMap[$k] } else { '' }
        $out.Add("$k=$v")
    }
    $sysKeys = [string[]]@($genMap.Keys | Where-Object {
        -not $deploySet.Contains($_) -and -not ($AdminUI -and $uiDropGeneral -contains $_)
    })
    [System.Array]::Sort($sysKeys, [System.StringComparer]::Ordinal)
    foreach ($k in $sysKeys) { $out.Add("$k=$($genMap[$k])") }

    $polKeys = [string[]]@($adminPol.Keys | Where-Object {
        -not ($AdminUI -and $uiDropAdminPol -contains $_)
    })
    [System.Array]::Sort($polKeys, [System.StringComparer]::Ordinal)
    foreach ($k in $polKeys) { $out.Add("$k=$($adminPol[$k])") }
    $out.Add('')

    # ── Edge services + [OriginHeaderDetailsN] ────────────────────────────
    # Per-identifier counters so each type is numbered independently.
    $originQueue = [System.Collections.Generic.List[hashtable]]::new()
    $idCount     = @{}   # identifier → running count
    $svcNum      = 1
    foreach ($svc in (Get-UagListItems $Settings.edgeServiceSettingsList)) {
        $id = $svc.identifier
        $idCount[$id] = ($idCount[$id] ?? 0) + 1
        $n  = $idCount[$id]
        $svcName = switch ($id) {
            'VIEW'              { 'Horizon' }
            'WEB_REVERSE_PROXY' { "WebReverseProxy$n" }
            # UEM services use the section names the uagdeploy module reads
            # (2606 uagdeploy.psm1 4445-4541): the Tunnel from [Airwatch] with
            # tunnelGatewayEnabled=true (what the admin UI exports), SEG and
            # Content Gateway from their own [AirwatchSecureEmailGateway] /
            # [AirWatchContentGateway] sections, each with its own API server
            # settings (documented keys: memConfigurationId, cgConfigId). The
            # combined [Airwatch] layout cannot carry them: the module builds
            # the SEG into the Content Gateway variable and tests the wrong
            # one (never emitted) and has no Content Gateway branch at all, so
            # the [SecureEmailGateway] / [ContentGateway] names v1.04-v1.05
            # wrote were silently skipped on deploy.
            'TUNNEL_GATEWAY'    { if ($n -eq 1) { 'Airwatch' } else { "Airwatch$n" } }
            'TUNNEL'            { if ($n -eq 1) { 'TunnelSettings' } else { "TunnelSettings$n" } }
            'SEG'               { if ($n -eq 1) { 'AirwatchSecureEmailGateway' } else { "AirwatchSecureEmailGateway$n" } }
            # The admin UI spells it AirWatchContentGateway (capital W, as seen
            # on 2609); the module reads section names case-insensitively, so
            # both modes use the UI form.
            'CONTENT_GATEWAY'   { if ($n -eq 1) { 'AirWatchContentGateway' } else { "AirWatchContentGateway$n" } }
            default             { "EdgeService$svcNum" }
        }
        $svcLines  = [System.Collections.Generic.List[string]]::new()
        $leadLines = [System.Collections.Generic.List[string]]::new()
        $tailLines = [System.Collections.Generic.List[string]]::new()

        # The Tunnel's derived tunnelGatewayEnabled flag is NOT returned by the
        # REST API: the admin UI writes it first in [Airwatch] and uagdeploy
        # keys off it to build the Tunnel (GetEdgeServiceSettings). SEG and
        # Content Gateway carry NO flag: the UI never writes one and the
        # module reads their separate sections whenever apiServerUsername is
        # set (2609 psm1 4555 / 4577), so the flag the tool wrote before
        # v1.08 had no effect (as seen on 2609).
        $awEnabledKey = switch ($id) {
            'TUNNEL_GATEWAY'  { 'tunnelGatewayEnabled' }
            default           { $null }
        }
        if ($awEnabledKey) {
            $awEnabledVal = if ($svc.PSObject.Properties['enabled']) {
                ConvertTo-IniValue $svc.enabled
            } else { 'true' }
            $leadLines.Add("$awEnabledKey=$awEnabledVal")
            # The 2606 admin-UI export writes an empty tunnelConfigurationId=
            # right after tunnelGatewayEnabled (the API omits the key when a
            # UEM organization group code is used instead).
            if ($ui2606 -and $id -eq 'TUNNEL_GATEWAY' -and
                -not $svc.PSObject.Properties['tunnelConfigurationId']) {
                $leadLines.Add('tunnelConfigurationId=')
            }
        }
        # SEG / Content Gateway: the admin UI writes the UEM configuration ID
        # as the FIRST line of the section: memConfigurationId as the API
        # names it, and the REST cgConfigurationId renamed to cgConfigId, the
        # only key the module reads (psm1 3131: the REST name alone loses the
        # ID on deploy). Both modes, as seen on 2609. An unset ID is written
        # as an empty pointer by analogy with tunnelConfigurationId=.
        $uemIdKey = switch ($id) {
            'SEG'             { 'memConfigurationId' }
            'CONTENT_GATEWAY' { 'cgConfigurationId' }
            default           { $null }
        }
        if ($uemIdKey) {
            $uemIdIni  = if ($id -eq 'CONTENT_GATEWAY') { 'cgConfigId' } else { $uemIdKey }
            $uemIdProp = $svc.PSObject.Properties[$uemIdKey]
            $uemIdVal  = if ($uemIdProp -and $null -ne $uemIdProp.Value) {
                ConvertTo-IniValue $uemIdProp.Value
            } else { '' }
            $leadLines.Add("$uemIdIni=$uemIdVal")
        }

        foreach ($p in $svc.PSObject.Properties) {
            if ($uemIdKey -and $p.Name -eq $uemIdKey) { continue }   # the section's first line, above
            if ($p.Name -eq 'originHeaderDetailsList' -and $p.Value) {
                $items = @($p.Value)
                # The admin UI writes this summary line LAST in the section,
                # after the sorted body; the default export keeps API order.
                $olLine = "originHeaderDetailsList=$( (1..$items.Count) -join ',' )"
                if ($AdminUI) { $tailLines.Add($olLine) } else { $svcLines.Add($olLine) }
                $n = 1
                foreach ($orig in $items) {
                    $originQueue.Add(@{ Name = "OriginHeaderDetails$n"; Item = $orig })
                    $n++
                }
            } elseif ($p.Name -eq 'securityHeaders' -and
                      $p.Value -is [System.Management.Automation.PSCustomObject]) {
                # Serialize as compact JSON in the admin-UI key order so the line
                # matches a manual UI export. JSON object key order is semantically
                # irrelevant; any headers outside the canonical list are appended
                # in their original order so nothing is lost.
                $hdrOrder = @('X-Frame-Options', 'Strict-Transport-Security',
                              'X-Content-Type-Options', 'Content-Security-Policy',
                              'X-XSS-Protection')
                $ordered = [ordered]@{}
                foreach ($h in $hdrOrder) {
                    if ($p.Value.PSObject.Properties[$h]) { $ordered[$h] = $p.Value.$h }
                }
                foreach ($hp in $p.Value.PSObject.Properties) {
                    if (-not $ordered.Contains($hp.Name)) { $ordered[$hp.Name] = $hp.Value }
                }
                $svcLines.Add("securityHeaders=$([pscustomobject]$ordered | ConvertTo-Json -Compress -Depth 3)")
            } elseif ($p.Name -eq 'idpBindingType') {
                $svcLines.Add("idpBindingType=$(ConvertTo-UagIniBindingType $p.Value)")
            } elseif ($p.Name -eq 'trustedCertificates') {
                # [{name,data}] -> trustedCertN=<side file> (uagdeploy reads
                # files; the previous flattener would have spilled the PEM).
                foreach ($tl in (Get-TrustedCertLines -Section $svcName -List $p.Value)) { $svcLines.Add($tl) }
            } elseif ($p.Value -is [string] -and $p.Value.Contains("`n")) {
                # PEM text (proxyBlastPemCert / proxyTunnelPemCert, ...): the
                # 2606 module's GetHorizonCertificatePEM wants a file path.
                $svcLines.Add((Add-SideFileLine -Section $svcName -Key $p.Name -Value $p.Value))
            } elseif ($AdminUI -and $p.Value -is [string] -and
                      $p.Name -match '^proxy(Blast|Tunnel)SHA\d+Thumbprint$') {
                # The API returns these colon-separated; the admin-UI export
                # writes them space-separated (as seen on 2606). uagdeploy
                # never reads them (the appliance derives them from the PEM),
                # so the default export keeps the API form.
                $svcLines.Add("$($p.Name)=$($p.Value -replace ':', ' ')")
            } elseif ($p.Name -eq 'hostEntries' -and
                      $p.Value -is [System.Collections.IEnumerable] -and
                      $p.Value -isnot [string]) {
                # Admin UI exports host entries as hostEntry1=, hostEntry2=, ... (singular).
                $en = 1
                foreach ($he in $p.Value) { $svcLines.Add("hostEntry$en=$he"); $en++ }
            } else {
                foreach ($kv in (ConvertTo-IniKeyValues -Value $p.Value -Key $p.Name)) {
                    $svcLines.Add($kv)
                }
            }
        }
        $out.Add("[$svcName]")
        foreach ($l in $leadLines) { $out.Add($l) }
        # The 2609 UI export omits healthCheckUrl from the Content Gateway
        # section only (the Tunnel and SEG keep it).
        $svcDrop = if ($id -eq 'CONTENT_GATEWAY') { $uiDropEdge + 'healthCheckUrl' } else { $uiDropEdge }
        $bodyLines = if ($AdminUI) {
            Format-AdminUiLines -Lines $svcLines -Drop $svcDrop
        } else { $svcLines }
        foreach ($l in $bodyLines) { $out.Add($l) }
        foreach ($l in $tailLines) { $out.Add($l) }
        $out.Add('')
        $svcNum++
    }
    foreach ($sec in $originQueue) {
        $out.Add("[$($sec.Name)]")
        foreach ($p in $sec.Item.PSObject.Properties) {
            $key = if ($p.Name -eq 'originRewriteEnabled') { 'rewriteEnabled' } else { $p.Name }
            $out.Add("$key=$(ConvertTo-IniValue $p.Value)")
        }
        $out.Add('')
    }

    # ── [SSLCert] / [SSLCertAdmin] — always emitted (may be empty) ────────
    foreach ($sec in @('SSLCert', 'SSLCertAdmin')) {
        $out.Add("[$sec]")
        $out.Add('pemPrivKey=')
        $out.Add('pemCerts=')
        $out.Add('pfxCerts=')
        $out.Add('pfxCertAlias=')
        $out.Add('')
    }

    # ── [SAMLServiceProviderMetadata] (v1.06; UI position since v1.07) ───
    # Uploaded service-provider metadata (serviceProviderMetadataList.items:
    # spName, metadataXml, encryptAssertion). The 2609 module reads spNameN=,
    # metadataXmlN=<path> and encryptAssertionN= (uagdeploy.psm1
    # GetSAMLServiceProviderMetadata, 1433-1497) and inlines the file. The
    # 2609 admin-UI export writes the section HERE, between [SSLCertAdmin]
    # and [IDPExternalMetadata1], with an EMPTY metadataXmlN= pointer;
    # -AdminUI mirrors that and still writes the side file, the default
    # export points at it. Export-UagSettings fills the list from
    # /v1/config/sp-metadata when the aggregate leaves it empty (a safety net).
    $spItems = @(Get-UagListItems ($Settings.PSObject.Properties['serviceProviderMetadataList']?.Value))
    $spLines = [System.Collections.Generic.List[string]]::new()
    $spN = 0
    foreach ($sp in $spItems) {
        if ($null -eq $sp) { continue }
        $spName = [string]($sp.PSObject.Properties['spName']?.Value)
        $spXml  = [string]($sp.PSObject.Properties['metadataXml']?.Value)
        if ([string]::IsNullOrWhiteSpace($spName) -or [string]::IsNullOrWhiteSpace($spXml)) { continue }
        $spN++
        $spEnc = $sp.PSObject.Properties['encryptAssertion']?.Value
        $spLines.Add("spName$spN=$spName")
        $spLines.Add((Add-SideFileLine -Section 'SAMLServiceProviderMetadata' -Key "metadataXml$spN" -Value $spXml -Extension 'xml'))
        $spLines.Add("encryptAssertion$spN=$(if ($null -ne $spEnc -and ([string]$spEnc) -ieq 'true') { 'true' } else { 'false' })")
    }
    if ($spN -gt 0) {
        $out.Add('[SAMLServiceProviderMetadata]')
        foreach ($l in $spLines) { $out.Add($l) }
        $out.Add('')
    }

    # ── [IDPExternalMetadataN] ────────────────────────────────────────────
    $i = 1
    foreach ($idp in (Get-UagListItems $Settings.idPExternalMetadataSettingsList)) {
        $out.Add("[IDPExternalMetadata$i]")
        $out.Add("allowUnencrypted=$(ConvertTo-IniValue $idp.allowUnencrypted)")
        $out.Add("entityID=$($idp.entityID)")
        $out.Add("forceAuthN=$(ConvertTo-IniValue $idp.forceAuthN)")
        # The API holds the IdP metadata XML inline, base64-encoded
        # ('metadata'); uagdeploy reads metadataXmlFile=<path> and base64-
        # encodes the file bytes (2606 uagdeploy.psm1 GetIDPExternalMetadata-
        # Settings, lines 4737-4750). Decode to the original bytes and point
        # the key at the .xml side file; the admin UI writes the key EMPTY
        # on every release seen, which -AdminUI keeps.
        $mdLine = 'metadataXmlFile='
        $mdRaw  = [string]($idp.PSObject.Properties['metadata']?.Value)
        if (-not [string]::IsNullOrWhiteSpace($mdRaw)) {
            $mdBytes = $null
            try { $mdBytes = [Convert]::FromBase64String($mdRaw.Trim()) } catch { $mdBytes = $null }
            if (($null -eq $mdBytes -or $mdBytes.Length -eq 0) -and $mdRaw.TrimStart().StartsWith('<')) {
                $mdBytes = [Text.Encoding]::UTF8.GetBytes($mdRaw)   # already plain XML
            }
            if ($null -ne $mdBytes -and $mdBytes.Length -gt 0) {
                $mdLine = Add-SideFileLine -Section "IDPExternalMetadata$i" -Key 'metadataXmlFile' -Value $mdBytes -Extension 'xml'
            }
        }
        $out.Add($mdLine)
        # supportedBindings (API list): the 2606 UI export writes
        # supportedBindings1=HTTP-POST; the 2503 UI export omitted it.
        $sbProp = $idp.PSObject.Properties['supportedBindings']
        if ($sbProp -and $sbProp.Value -and (-not $AdminUI -or $ui2606)) {
            $bn = 1
            foreach ($b in @($sbProp.Value)) { $out.Add("supportedBindings$bn=$b"); $bn++ }
        }
        $out.Add('')
        $i++
    }

    # ── [KerberosRealmSettingsN] ──────────────────────────────────────────
    $i = 1
    foreach ($kr in (Get-UagListItems $Settings.kerberosRealmSettingsList)) {
        $out.Add("[KerberosRealmSettings$i]")
        if ($kr.kdcHostNameList) {
            $kn = 1
            foreach ($kdc in $kr.kdcHostNameList) { $out.Add("kdcHostNameList$kn=$kdc"); $kn++ }
        }
        $out.Add("kdcTimeout=$(ConvertTo-IniValue $kr.kdcTimeout)")
        $out.Add("name=$($kr.name)")
        $out.Add('')
        $i++
    }

    # ── [PackageUpdates] ──────────────────────────────────────────────────
    if ($Settings.packageUpdatesSettings) {
        $out.Add('[PackageUpdates]')
        foreach ($p in $Settings.packageUpdatesSettings.PSObject.Properties) {
            if ($p.Name -eq 'trustedCertificates') {
                # [PackageUpdates] trustedCertN=<file> (2606 uagdeploy.psm1
                # line 6032); Appliance Updates "Trusted Certificates".
                foreach ($tl in (Get-TrustedCertLines -Section 'PackageUpdates' -List $p.Value)) { $out.Add($tl) }
                continue
            }
            foreach ($kv in (ConvertTo-IniKeyValues -Value $p.Value -Key $p.Name)) {
                $out.Add($kv)
            }
        }
        $out.Add('')
    }

    # ── [SnmpSettings] ────────────────────────────────────────────────────
    if ($snmp.Count -gt 0) {
        $out.Add('[SnmpSettings]')
        foreach ($l in $snmp) { $out.Add($l) }
        if ($ui2606) {
            # The 2606 admin-UI export always writes these three after
            # version=, empty when SNMP is off (2503 wrote only version=).
            foreach ($k in 'communityName', 'usmUser', 'securityLevel') {
                if (-not ($snmp | Where-Object { $_ -like "$k=*" })) { $out.Add("$k=") }
            }
        }
        $out.Add('')
    }

    # ── [SyslogServerSettingsN] ───────────────────────────────────────────
    $i = 1
    # 2503 returned {syslogServerSettings:[...]}; 2606 leads the wrapper with
    # syslogClientCertPem/KeyPem and syslogSystemMessagesEnabled, so address
    # the list by name and fall back to the generic unwrap.
    $slList = @()
    $ssProp = $Settings.PSObject.Properties['syslogSettings']
    if ($ssProp -and $ssProp.Value) {
        $slProp = $ssProp.Value.PSObject.Properties['syslogServerSettings']
        $slList = if ($slProp -and $slProp.Value) { @($slProp.Value) }
                  else { @(Get-UagListItems $ssProp.Value) }
    }
    foreach ($sl in $slList) {
        $out.Add("[SyslogServerSettings$i]")
        # UI-derived default — not returned by the REST API.
        if (-not $sl.PSObject.Properties['isSyslogSettingChanged']) {
            $out.Add('isSyslogSettingChanged=false')
        }
        $slBody = [System.Collections.Generic.List[string]]::new()
        foreach ($p in $sl.PSObject.Properties) {
            if ($p.Value -is [string] -and $p.Value.Contains("`n")) {
                $slBody.Add((Add-SideFileLine -Section "SyslogServerSettings$i" -Key $p.Name -Value $p.Value))
                continue
            }
            foreach ($kv in (ConvertTo-IniKeyValues -Value $p.Value -Key $p.Name)) {
                $slBody.Add($kv)
            }
        }
        $slOut = if ($AdminUI) {
            Format-AdminUiLines -Lines $slBody -Drop $uiDropSyslog
        } else { $slBody }
        foreach ($l in $slOut) { $out.Add($l) }
        $out.Add('')
        $i++
    }

    # ── [adminSAMLSettings] ───────────────────────────────────────────────
    if ($Settings.adminSAMLSettings) {
        $out.Add('[adminSAMLSettings]')
        foreach ($p in $Settings.adminSAMLSettings.PSObject.Properties) {
            $out.Add("$($p.Name)=$(ConvertTo-IniValue $p.Value)")
        }
        $out.Add('')
    }

    # ── [HeapDumpSettings] ────────────────────────────────────────────────
    if ($heap.Count -gt 0) {
        $out.Add('[HeapDumpSettings]')
        foreach ($l in $heap) { $out.Add($l) }
        $out.Add('')
    }

    # ── 2606 admin-UI quoting (byte-exact mode only) ──────────────────────
    # The 2606 admin-UI export wraps any value containing a double quote or a
    # hash in double quotes and escapes inner double quotes as \" (seen on
    # securityHeaders and landingPagePath). The stock 2606 uagdeploy.psm1
    # keeps those quotes, so this is reproduced ONLY for -AdminUI parity; the
    # default export stays bare and deployable.
    if ($ui2606) {
        for ($li = 0; $li -lt $out.Count; $li++) {
            if ($out[$li] -match '^([A-Za-z0-9#_.-]+)=(.*["#].*)$') {
                $out[$li] = '{0}="{1}"' -f $Matches[1], ($Matches[2] -replace '"', '\"')
            }
        }
    }

    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2561-2689
function Export-UagSettings {
    param(
        [string] $Token,
        [string] $Dir,
        [string] $Format,   # JSON | INI | Both
        [string] $Hostname,
        [switch] $AdminUI   # byte-exact admin-UI INI (drop API-only extras)
    )
    if (-not (Test-Path $Dir)) {
        try { New-Item -ItemType Directory -Path $Dir -ErrorAction Stop | Out-Null } catch {
            throw "Cannot create backup directory '$Dir': $($_.Exception.Message)"
        }
    }

    $settings = Get-UagAllSettings -Token $Token
    if (-not $settings) {
        Write-Warning "Could not retrieve UAG settings — /rest/v1/config/settings not available on this appliance."
        return
    }

    # 2606 leaves the SSH settings out of /config/settings although the
    # admin-UI INI export carries them; /config/system still returns them,
    # and the read-only dsComplianceOS flag (OS compliance mode) with them.
    # Merge ONLY those keys and only when missing, so every other value stays
    # exactly as the aggregate export reports it. Applies to JSON and INI.
    $sysOnly = Get-UagSystemSettings -Token $Token
    $ssProp  = $settings.PSObject.Properties['systemSettings']
    if ($sysOnly -and $ssProp -and $ssProp.Value) {
        $merged = @()
        foreach ($sp in $sysOnly.PSObject.Properties) {
            if (($sp.Name -like 'ssh*' -or $sp.Name -eq 'dsComplianceOS') -and
                -not $ssProp.Value.PSObject.Properties[$sp.Name]) {
                $ssProp.Value | Add-Member -NotePropertyName $sp.Name -NotePropertyValue $sp.Value
                $merged += $sp.Name
            }
        }
        if ($merged.Count -gt 0) {
            Write-Log 'INFO' "Settings merged from /v1/config/system: $($merged -join ', ')"
        }
    } elseif (-not $sysOnly) {
        Write-Log 'WARN' "/v1/config/system unavailable — SSH settings and dsComplianceOS not merged into the export"
    }

    # v1.06: the aggregate's serviceProviderMetadataList can be empty; the
    # dedicated GET /v1/config/sp-metadata holds the uploads. Merge its items
    # into the aggregate ONLY when the aggregate's list is empty, so the JSON
    # and the INI both carry the SP metadata. Best-effort.
    try {
        $spProp = $settings.PSObject.Properties['serviceProviderMetadataList']
        if ($spProp -and @(Get-UagListItems $spProp.Value).Count -eq 0) {
            $spApi = @(Get-UagSpMetadataItems -Token $Token -List (Invoke-UagJsonGet -Token $Token -Path 'v1/config/sp-metadata'))
            if ($spApi.Count -gt 0) {
                $spProp.Value = [pscustomobject]@{ items = @($spApi) }
                Write-Log 'INFO' "SAML service-provider metadata merged from /v1/config/sp-metadata: $($spApi.Count) entry(ies)"
            }
        }
    } catch {
        Write-Log 'WARN' "SAML service-provider metadata not merged: $($_.Exception.Message)"
    }

    # Release drives the 2606-specific admin-UI parity (see ConvertTo-IniText).
    $verInfo = Get-UagVersion -Stats (Get-UagStats -Token $Token)
    $rel     = if ($verInfo) { [int]$verInfo.Release } else { 0 }

    # One stamp per run (set in the main flow); standalone callers (unit
    # harnesses) fall back to the clock.
    $runStamp = Get-Variable -Name '_runStamp' -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $stamp = if ($runStamp) { [string]$runStamp } else { Get-Date -Format 'yyyyMMdd-HHmmss' }
    $base  = Join-Path $Dir "$Hostname-settings-$stamp"

    if ($Format -in @('JSON','Both')) {
        $jsonFile = "$base.json"
        $settings | ConvertTo-Json -Depth 20 | Set-Content -Path $jsonFile -Encoding UTF8
        Write-Host ("  {0,-24} : {1}" -f 'Settings exported (JSON)', $jsonFile) -ForegroundColor DarkCyan
        Write-Log 'ACTION' "Full settings exported as JSON: $jsonFile"
    }

    if ($Format -in @('INI','Both')) {
        $iniFile = "$base.ini"
        # 2503/2606 admin-UI exports and uagdeploy master INIs are UTF-8 *with
        # BOM* and CRLF line endings; the 2609 admin-UI export has NO BOM
        # and keeps CRLF. Deploy reads both. Match the release so -AdminUIINI
        # stays byte-for-byte identical to a UI export.
        $sideFiles = @{}
        $sideStem  = [IO.Path]::GetFullPath($base)   # absolute, so uagdeploy's Test-Path finds them
        $iniLines = ConvertTo-IniText -Settings $settings -AdminUI:$AdminUI -Release $rel `
                        -SideFiles $sideFiles -SideFilePath $sideStem
        $iniText  = (($iniLines) -join "`r`n") + "`r`n"
        $iniEnc = if ($AdminUI -and $rel -ge 2609) { 'utf8NoBOM' } else { 'utf8BOM' }
        Set-Content -Path $iniFile -Value $iniText -Encoding $iniEnc -NoNewline
        foreach ($sf in @($sideFiles.Keys | Sort-Object)) {
            $sfVal = $sideFiles[$sf]
            if ($sfVal -is [byte[]]) {
                # Decoded blob (IdP metadata XML): the exact bytes the
                # appliance holds, so uagdeploy's ReadAllBytes + base64
                # round-trips to the same value.
                [IO.File]::WriteAllBytes($sf, $sfVal)
            } else {
                # Plain text (PEM, SSH public key): LF line ends, no BOM,
                # trailing newline — what the module's Get-Content |
                # Out-String readers expect.
                $sfText = ([string]$sfVal -replace "`r`n", "`n").TrimEnd("`n") + "`n"
                [IO.File]::WriteAllText($sf, $sfText, [Text.UTF8Encoding]::new($false))
            }
            $sfLabel = switch ([IO.Path]::GetExtension($sf).ToLowerInvariant()) {
                '.xml'  { if ($sf -match 'SAMLServiceProviderMetadata') { 'SP metadata (XML)' } else { 'IdP metadata (XML)' } }
                '.pub'  { 'SSH public key (.pub)' }
                default { 'Certificate (PEM)' }
            }
            # The INI carries the absolute path (uagdeploy opens the file from
            # there); the console shows it where the other export lines show
            # theirs: under -BackupPath as typed.
            $sfShow = Join-Path $Dir ([IO.Path]::GetFileName($sf))
            Write-Host ("  {0,-24} : {1}" -f $sfLabel, $sfShow) -ForegroundColor DarkCyan
            Write-Log 'ACTION' "Blob value exported to side file: $sf"
        }
        if ($AdminUI -and $sideFiles.Count -gt 0) {
            Write-Host '  Note: like the admin UI, this INI leaves the file-pointer key(s) empty;' -ForegroundColor DarkYellow
            Write-Host '        point them at the file(s) above before deploying, or use the default export.' -ForegroundColor DarkYellow
        }
        $mode = if ($AdminUI) { "admin-UI exact, release $rel" } else { 'full / deployment' }
        if ($AdminUI -and $rel -ge 2606) {
            Write-Host '  Note: 2606 admin-UI exports quote securityHeaders/landingPagePath; the' -ForegroundColor DarkYellow
            Write-Host '        stock uagdeploy.psm1 keeps the quotes. Deploy from the default export.' -ForegroundColor DarkYellow
        }
        Write-Host ("  {0,-24} : {1}  [{2}]" -f 'Settings exported (INI)', $iniFile, $mode) -ForegroundColor DarkCyan
        Write-Log 'ACTION' "Full settings exported as INI ($mode): $iniFile"
    }
}

# ---- E5. Certificate inventory (every certificate location the aggregate exposes) ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3473-3483
function Get-UagProp {
    # StrictMode-safe property read for API objects (PSCustomObject or
    # hashtable). $null when the object or the property is missing.
    param($Object, [string] $Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] } else { return $null }
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value } else { return $null }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3485-3497
function ConvertTo-UagPemText {
    # Normalise a certificate value as the UAG API (or a raw backup of it)
    # stores it into text with real newlines: drop a surrounding JSON quote
    # pair, turn literal \r\n / \n escapes into newlines, \047 into an
    # apostrophe, remove CRs. Returns '' for null/blank input.
    param([string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim()
    if ($t.Length -ge 2 -and $t[0] -eq '"' -and $t[-1] -eq '"') { $t = $t.Substring(1, $t.Length - 2) }
    if ($t -notmatch "`n") { $t = $t -replace '\\r\\n', "`n" -replace '\\n', "`n" }
    $t = $t -replace '\\047', "'" -replace "`r", ''
    return $t
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3499-3532
function New-UagCertRecord {
    # Build one inventory record with the shared contract fields, all
    # defaulted, plus the additive RawLength (length of the API value).
    # -Thumbprint accepts the formats the API uses ('ab:cd:..', 'ABCD..',
    # 'sha256=..') and files it as Sha1 or Sha256 by hex length.
    param(
        [string] $Location, [string] $Kind, [string] $Name = '', [string] $Source = '',
        [string] $Thumbprint, [int] $RawLength = 0
    )
    $rec = [pscustomobject]@{
        Location  = $Location
        Kind      = $Kind
        Name      = [string]$Name
        Pem       = $null
        Parsed    = $false
        Subject   = $null
        Issuer    = $null
        NotBefore = $null
        NotAfter  = $null
        Sha1      = $null
        Sha256    = $null
        IsCA      = $null
        Source    = $Source
        RawLength = $RawLength
    }
    if (-not [string]::IsNullOrWhiteSpace($Thumbprint)) {
        $hex = (($Thumbprint -replace '(?i)^\s*(sha-?\d+)\s*[:=]\s*', '') -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
        if ($hex.Length -eq 40)     { $rec.Sha1   = $hex }
        elseif ($hex.Length -eq 64) { $rec.Sha256 = $hex }
        else                        { $rec.Subject = "thumbprint $($Thumbprint.Trim())" }
        if ($rec.RawLength -eq 0) { $rec.RawLength = $Thumbprint.Length }
    }
    return $rec
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3534-3635
function ConvertTo-UagCertRecord {
    # Turn ONE certificate value as the API stores it into inventory records:
    # PEM with real newlines, PEM with literal \n escapes (also a quoted JSON
    # string as the raw backups hold it), bare base64 DER, or a {name,data}
    # object. A value holding several CERTIFICATE blocks yields one record per
    # block (Source gets '#n' from the second block on). Junk never throws:
    # Parsed=$false and RawLength keeps the length. Any text containing
    # "PRIVATE KEY" is NOT parsed: one record, Kind='PrivateKeyPresent',
    # Pem=$null. Always returns an array (possibly empty for a blank value).
    param(
        $Value,
        [string] $Location,
        [string] $Kind = 'Trusted',
        [string] $Name = '',
        [string] $Source = ''
    )
    $out = @()
    $raw = $Value
    if ($null -ne $raw -and -not ($raw -is [string])) {
        # {name,data} object (PublicKeyOrCert) or anything with a data/pem field
        $d = Get-UagProp $raw 'data'
        if ($null -eq $d) { $d = Get-UagProp $raw 'certChainPem' }
        if ($null -eq $d) { $d = Get-UagProp $raw 'pem' }
        $n = Get-UagProp $raw 'name'
        if (-not $Name -and $n) { $Name = [string]$n }
        $raw = $d
    }
    $rawText = if ($null -eq $raw) { '' } else { [string]$raw }
    if ([string]::IsNullOrWhiteSpace($rawText)) { return $out }

    if ($rawText -match 'PRIVATE KEY') {
        $out += New-UagCertRecord -Location $Location -Kind 'PrivateKeyPresent' -Name $Name `
                    -Source $Source -RawLength $rawText.Length
        return $out
    }

    $text   = ConvertTo-UagPemText $rawText
    $blocks = @()
    $rx = [regex]'(?s)-----BEGIN ([A-Z0-9 ]*?CERTIFICATE)-----(.*?)-----END \1-----'
    foreach ($m in $rx.Matches($text)) {
        $blocks += [pscustomobject]@{ Label = $m.Groups[1].Value; Body = $m.Groups[2].Value; Text = $m.Value }
    }
    if ($blocks.Count -eq 0) {
        if ($text -match '-----BEGIN') {
            # some other PEM object (e.g. PUBLIC KEY): keep the text, not parseable as a cert
            $blocks += [pscustomobject]@{ Label = 'OTHER'; Body = $null; Text = $text }
        } else {
            # bare base64 DER
            $blocks += [pscustomobject]@{ Label = 'DER'; Body = $text; Text = $null }
        }
    }

    $i = 0
    foreach ($b in $blocks) {
        $i++
        $src = if ($i -gt 1) { "$Source#$i" } else { $Source }
        $rec = New-UagCertRecord -Location $Location -Kind $Kind -Name $Name -Source $src `
                   -RawLength $rawText.Length
        $x = $null
        if ($null -ne $b.Body) {
            try {
                $bytes = [Convert]::FromBase64String(($b.Body -replace '\s', ''))
                $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
            } catch { $x = $null }
        }
        if ($x) {
            try {
                $rec.Parsed    = $true
                $rec.Subject   = $x.Subject
                $rec.Issuer    = $x.Issuer
                $rec.NotBefore = $x.NotBefore
                $rec.NotAfter  = $x.NotAfter
                $rec.Sha1      = $x.Thumbprint.ToUpperInvariant()
                $rec.Sha256    = $x.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256).ToUpperInvariant()
                $bc = $null
                foreach ($ext in $x.Extensions) {
                    if ($ext -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]) { $bc = $ext; break }
                }
                if ($bc) { $rec.IsCA = [bool]$bc.CertificateAuthority }
                # canonical PEM (64-char lines, trailing newline) from the parsed bytes
                $b64 = [Convert]::ToBase64String($x.RawData)
                $sb  = [System.Text.StringBuilder]::new()
                [void]$sb.Append("-----BEGIN CERTIFICATE-----`n")
                for ($p = 0; $p -lt $b64.Length; $p += 64) {
                    [void]$sb.Append($b64.Substring($p, [math]::Min(64, $b64.Length - $p))).Append("`n")
                }
                [void]$sb.Append("-----END CERTIFICATE-----`n")
                $rec.Pem = $sb.ToString()
            } catch {
                $rec.Parsed = $false
            } finally {
                try { $x.Dispose() } catch { }
            }
        }
        if (-not $rec.Parsed) {
            # keep the normalised text when it is PEM-shaped so a backup can still save it
            if ($null -ne $b.Text) { $rec.Pem = ($b.Text.Trim() + "`n") }
        }
        $out += $rec
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3637-3683
function Get-UagSamlMetadataCertRecords {
    # X509Certificate elements of a SAML metadata document (inline XML or the
    # base64-encoded XML the UAG API returns for idPExternalMetadataSettings
    # 'metadata'). Kind follows the enclosing KeyDescriptor use attribute
    # (signing -> Signing, encryption -> Encryption, none -> Signing with
    # Name 'signing+encryption'). DTDs and external resolution are disabled.
    # Never throws; returns an array.
    param([string] $Xml, [string] $Location, [string] $Source)
    $out = @()
    if ([string]::IsNullOrWhiteSpace($Xml)) { return $out }
    $text = $Xml.Trim()
    if (-not $text.StartsWith('<')) {
        try {
            $dec = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($text -replace '\s', '')))
            if ($dec.TrimStart([char]0xFEFF).Trim().StartsWith('<')) { $text = $dec.TrimStart([char]0xFEFF).Trim() }
        } catch { }
    }
    if (-not $text.StartsWith('<')) { return $out }
    $doc = $null
    try {
        $rs = [System.Xml.XmlReaderSettings]::new()
        $rs.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $rs.XmlResolver   = $null
        $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($text), $rs)
        try {
            $doc = [System.Xml.XmlDocument]::new()
            $doc.XmlResolver = $null
            $doc.Load($reader)
        } finally { $reader.Dispose() }
    } catch { return $out }
    $nodes = @($doc.SelectNodes("//*[local-name()='X509Certificate']"))
    $i = 0
    foreach ($n in $nodes) {
        $i++
        $kd  = $n.SelectSingleNode("ancestor::*[local-name()='KeyDescriptor'][1]")
        $use = if ($kd) { [string]$kd.GetAttribute('use') } else { '' }
        $kind = switch ($use.ToLowerInvariant()) {
            'signing'    { 'Signing' }
            'encryption' { 'Encryption' }
            default      { 'Signing' }
        }
        $label = if ($use) { $use.ToLowerInvariant() } else { 'signing+encryption' }
        $out += @(ConvertTo-UagCertRecord -Value ([string]$n.InnerText) -Location $Location -Kind $kind `
                      -Name $label -Source "$Source/X509Certificate[$i]")
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3685-3703
function Get-UagCertChainAndKeyRecords {
    # Records for a CertificateChainAndKeyWrapper {certChainPem, privateKeyPem}
    # (JWT issuer signing cert, the 2606 per-IdP signing/encryption wrappers,
    # the 2503 certificateChainAndKeyWrapper): the chain is parsed, the key
    # only noted as PrivateKeyPresent (never read beyond a blank check).
    param($Wrapper, [string] $Location, [string] $Kind, [string] $Source, [string] $Name = '')
    $out = @()
    if ($null -eq $Wrapper) { return $out }
    $chain = Get-UagProp $Wrapper 'certChainPem'
    if (-not [string]::IsNullOrWhiteSpace([string]$chain)) {
        $out += @(ConvertTo-UagCertRecord -Value $chain -Location $Location -Kind $Kind -Name $Name -Source "$Source.certChainPem")
    }
    $key = Get-UagProp $Wrapper 'privateKeyPem'
    if (-not [string]::IsNullOrWhiteSpace([string]$key)) {
        $out += New-UagCertRecord -Location $Location -Kind 'PrivateKeyPresent' -Name $Name -Source "$Source.privateKeyPem" `
                    -RawLength ([string]$key).Length
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3705-3773
function Get-UagSyslogCertRecords {
    # Syslog TLS material of one SyslogSettings-shaped object (the aggregate's
    # syslogSettings, or the legacy fields on SystemSettings): client cert +
    # key at the top ('Syslog'), per server the CA cert and the V2 TLS
    # sub-object ('Syslog:<host>', host from syslogUrl / hostname / name).
    param($Syslog, [string] $Source)
    $out = @()
    if ($null -eq $Syslog) { return $out }
    foreach ($f in 'syslogClientCertPem', 'syslogClientCertCertPem') {
        $v = Get-UagProp $Syslog $f
        if (-not [string]::IsNullOrWhiteSpace([string]$v)) {
            $out += @(ConvertTo-UagCertRecord -Value $v -Location 'Syslog' -Kind 'SyslogClient' -Name 'client' -Source "$Source.$f")
        }
    }
    $k = Get-UagProp $Syslog 'syslogClientCertKeyPem'
    if (-not [string]::IsNullOrWhiteSpace([string]$k)) {
        $out += New-UagCertRecord -Location 'Syslog' -Kind 'PrivateKeyPresent' -Name 'client-key' -Source "$Source.syslogClientCertKeyPem" `
                    -RawLength ([string]$k).Length
    }
    $ca = Get-UagProp $Syslog 'syslogServerCACertPem'
    if (-not [string]::IsNullOrWhiteSpace([string]$ca)) {
        $hostName = ''
        $u = [string](Get-UagProp $Syslog 'syslogUrl')
        if ($u -match '^[A-Za-z]+://([^:/\s]+)') { $hostName = $Matches[1] }
        $loc = if ($hostName) { "Syslog:$hostName" } else { 'Syslog' }
        $out += @(ConvertTo-UagCertRecord -Value $ca -Location $loc -Kind 'SyslogCA' -Name 'server-ca' -Source "$Source.syslogServerCACertPem")
    }
    foreach ($listName in 'syslogServerSettings', 'auditSyslogServerSettings', 'tlsSyslogServerSettings') {
        $list = Get-UagProp $Syslog $listName
        if ($null -eq $list -or $list -is [string]) { continue }
        if ($list -isnot [System.Collections.IEnumerable]) { $list = @($list) }
        $i = -1
        foreach ($srv in @($list)) {
            $i++
            if ($null -eq $srv) { continue }
            $hostName = ''
            $u = [string](Get-UagProp $srv 'syslogUrl')
            if ($u -match '^[A-Za-z]+://([^:/\s]+)') { $hostName = $Matches[1] }
            if (-not $hostName) { $hostName = [string](Get-UagProp $srv 'hostname') }
            $tls = Get-UagProp $srv 'tlsSyslogServerSettings'
            if (-not $hostName -and $tls) { $hostName = [string](Get-UagProp $tls 'hostname') }
            if (-not $hostName) { $hostName = [string](Get-UagProp $srv 'syslogSettingName') }
            $loc  = if ($hostName) { "Syslog:$hostName" } else { "Syslog:$i" }
            $base = "$Source.$listName[$i]"
            foreach ($pair in @(
                @{ O = $srv; F = 'syslogServerCACertPem';   K = 'SyslogCA';     P = $base },
                @{ O = $srv; F = 'syslogServerCACertPemV2'; K = 'SyslogCA';     P = $base },
                @{ O = $srv; F = 'syslogClientCertPemV2';   K = 'SyslogClient'; P = $base },
                @{ O = $tls; F = 'syslogServerCACertPemV2'; K = 'SyslogCA';     P = "$base.tlsSyslogServerSettings" },
                @{ O = $tls; F = 'syslogClientCertPemV2';   K = 'SyslogClient'; P = "$base.tlsSyslogServerSettings" })) {
                if ($null -eq $pair.O) { continue }
                $v = Get-UagProp $pair.O $pair.F
                if (-not [string]::IsNullOrWhiteSpace([string]$v)) {
                    $lbl = if ($pair.K -eq 'SyslogCA') { 'server-ca' } else { 'client' }
                    $out += @(ConvertTo-UagCertRecord -Value $v -Location $loc -Kind $pair.K -Name $lbl -Source "$($pair.P).$($pair.F)")
                }
            }
            foreach ($kp in @(@{ O = $srv; P = $base }, @{ O = $tls; P = "$base.tlsSyslogServerSettings" })) {
                if ($null -eq $kp.O) { continue }
                $kv = Get-UagProp $kp.O 'syslogClientCertKeyPemV2'
                if (-not [string]::IsNullOrWhiteSpace([string]$kv)) {
                    $out += New-UagCertRecord -Location $loc -Kind 'PrivateKeyPresent' -Name 'client-key' `
                                -Source "$($kp.P).syslogClientCertKeyPemV2" -RawLength ([string]$kv).Length
                }
            }
        }
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3775-3788
function Get-UagPublicKeyOrCertRecords {
    # Records for a PublicKeyOrCert[] list ({name,data} items) such as
    # trustedCertificates, oidcTrustedCertificates, encryptionPublicKey.
    param($List, [string] $Location, [string] $Kind, [string] $Source)
    $out = @()
    if ($null -eq $List -or $List -is [string]) { return $out }
    $i = -1
    foreach ($item in @($List)) {
        $i++
        if ($null -eq $item) { continue }
        $out += @(ConvertTo-UagCertRecord -Value $item -Location $Location -Kind $Kind -Source "$Source[$i]")
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3790-4125
function Get-UagCertInventory {
    # Read-only inventory of EVERY certificate location the aggregate
    # GET /rest/v1/config/settings exposes, as a flat array of records
    # (contract: see New-UagCertRecord). -Settings is the object Get mode
    # already fetched with Get-UagAllSettings (no second fetch).
    # -AuthMethods is the object Get-UagAuthMethodCertificates returns
    # (the X.509 CA list and the RSA SecurID server cert live under
    # /config/authmethod/..., not in the aggregate). -SystemSettings is the
    # /config/system object (legacy syslog TLS fields). -ServerCerts takes
    # pre-built records for the Internet/Admin server certificates
    # (ConvertTo-UagServerCertRecord) so they appear first; they are not
    # fetched here. A final sweep reports any PEM certificate / private key
    # string at a path no mapped walker claimed (Location 'Unmapped:<path>').
    # Best-effort; never throws; StrictMode-safe.
    param($Settings, $AuthMethods, $SystemSettings, $ServerCerts)
    $out = @()
    if ($null -ne $ServerCerts) { $out += @($ServerCerts | Where-Object { $null -ne $_ }) }

    # Objects / (object, field) pairs handled by a mapped walker, by reference.
    $claimedObj = [System.Collections.Generic.HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    $claimedFld = [System.Collections.Generic.HashSet[string]]::new()
    $idOf = { param($o) [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($o) }
    $claimObj = { param($o) if ($null -ne $o -and $o -isnot [string] -and $o -isnot [ValueType]) { [void]$claimedObj.Add($o) } }
    $claimFld = { param($o, [string] $f) if ($null -ne $o -and $o -isnot [string] -and $o -isnot [ValueType]) { [void]$claimedFld.Add("$(& $idOf $o):$f") } }

    if ($null -ne $Settings) {
        # ── Edge services ───────────────────────────────────────────────────
        $esl = Get-UagProp $Settings 'edgeServiceSettingsList'
        foreach ($svc in (Get-UagListItems $esl)) {
            $id   = [string](Get-UagProp $svc 'identifier')
            $inst = [string](Get-UagProp $svc 'instanceId')
            $loc  = switch ($id) {
                'VIEW'              { 'Horizon' }
                'WEB_REVERSE_PROXY' { "WebReverseProxy:$inst" }
                'TUNNEL_GATEWAY'    { 'Tunnel' }
                'SEG'               { 'SEG' }
                'CONTENT_GATEWAY'   { 'ContentGateway' }
                default             { if ($inst) { "${id}:$inst" } else { $id } }
            }
            $sel = if ($inst) { "identifier=$id,instanceId=$inst" } else { "identifier=$id" }
            $src = "edgeServiceSettingsList[$sel]"

            & $claimFld $svc 'trustedCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $svc 'trustedCertificates') -Location $loc `
                          -Kind 'Trusted' -Source "$src.trustedCertificates")

            if ($id -eq 'VIEW') {
                foreach ($ch in @(@{ L = 'ProxyCert:Blast';  F = 'proxyBlastPemCert';  T256 = 'proxyBlastSHA256Thumbprint';  T1 = 'proxyBlastSHA1Thumbprint' },
                                  @{ L = 'ProxyCert:Tunnel'; F = 'proxyTunnelPemCert'; T256 = 'proxyTunnelSHA256Thumbprint'; T1 = 'proxyTunnelSHA1Thumbprint' })) {
                    & $claimFld $svc $ch.F
                    $pem  = Get-UagProp $svc $ch.F
                    $t256 = [string](Get-UagProp $svc $ch.T256)
                    $t1   = [string](Get-UagProp $svc $ch.T1)
                    if (-not [string]::IsNullOrWhiteSpace([string]$pem)) {
                        $recs = @(ConvertTo-UagCertRecord -Value $pem -Location $ch.L -Kind 'Proxy' -Source "$src.$($ch.F)")
                        foreach ($r in $recs) {
                            if (-not $r.Parsed -and $r.Kind -ne 'PrivateKeyPresent') {
                                # unparseable PEM: keep the thumbprints the appliance reports
                                $hex = ($t256 -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
                                if ($hex.Length -eq 64) { $r.Sha256 = $hex }
                                $hex = ($t1 -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
                                if ($hex.Length -eq 40) { $r.Sha1 = $hex }
                            }
                        }
                        $out += $recs
                    } elseif (-not [string]::IsNullOrWhiteSpace($t256) -or -not [string]::IsNullOrWhiteSpace($t1)) {
                        $r = New-UagCertRecord -Location $ch.L -Kind 'Proxy' -Source "$src.$($ch.T256)" -Thumbprint $t256
                        if (-not [string]::IsNullOrWhiteSpace($t1)) {
                            $hex = ($t1 -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
                            if ($hex.Length -eq 40) { $r.Sha1 = $hex }
                            if ([string]::IsNullOrWhiteSpace($t256)) { $r.Source = "$src.$($ch.T1)" }
                        }
                        $out += $r
                    }
                }
            }
            if ($id -eq 'SEG') {
                # local SSL certificate: thumbprint + alias only (the PFX and
                # its password are never read)
                & $claimFld $svc 'pfxCerts'; & $claimFld $svc 'pfxCertsThumbprint'
                $thumb = [string](Get-UagProp $svc 'pfxCertsThumbprint')
                $alias = [string](Get-UagProp $svc 'pfxCertAlias')
                $pfx   = [string](Get-UagProp $svc 'pfxCerts')
                if (-not [string]::IsNullOrWhiteSpace($thumb)) {
                    $out += New-UagCertRecord -Location 'SEG:SSL' -Kind 'SegSsl' -Name $alias `
                                -Source "$src.pfxCertsThumbprint" -Thumbprint $thumb
                } elseif (-not [string]::IsNullOrWhiteSpace($pfx)) {
                    $out += New-UagCertRecord -Location 'SEG:SSL' -Kind 'SegSsl' -Name $alias `
                                -Source "$src.pfxCerts" -RawLength $pfx.Length
                }
            }
        }

        # ── Appliance Updates / outbound proxies / Workspace ONE Intelligence ──
        $pu = Get-UagProp $Settings 'packageUpdatesSettings'
        & $claimFld $pu 'trustedCertificates'
        $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $pu 'trustedCertificates') -Location 'ApplianceUpdates' `
                      -Kind 'Trusted' -Source 'packageUpdatesSettings.trustedCertificates')

        $i = -1
        foreach ($px in (Get-UagListItems (Get-UagProp $Settings 'outboundProxySettingsList'))) {
            $i++
            $nm  = [string](Get-UagProp $px 'name')
            $sel = if ($nm) { "name=$nm" } else { "$i" }
            & $claimFld $px 'trustedCertificates'
            $pxLoc = if ($nm) { "OutboundProxy:$nm" } else { 'OutboundProxy' }   # v1.08: one heading per proxy
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $px 'trustedCertificates') -Location $pxLoc `
                          -Kind 'Trusted' -Source "outboundProxySettingsList[$sel].trustedCertificates")
        }

        $i = -1
        foreach ($wi in (Get-UagListItems (Get-UagProp $Settings 'workspaceOneIntelligenceSettingsList'))) {
            $i++
            $nm  = [string](Get-UagProp $wi 'name')
            $sel = if ($nm) { "name=$nm" } else { "$i" }
            & $claimFld $wi 'trustedCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $wi 'trustedCertificates') -Location 'Intelligence' `
                          -Kind 'Trusted' -Source "workspaceOneIntelligenceSettingsList[$sel].trustedCertificates")
        }

        # ── Syslog (aggregate shape; 2503 carries the server list only) ──────
        $syslogFields = 'syslogClientCertPem', 'syslogClientCertCertPem', 'syslogClientCertKeyPem', 'syslogServerCACertPem',
                        'syslogServerCACertPemV2', 'syslogClientCertPemV2', 'syslogClientCertKeyPemV2'
        $claimSyslog = {
            param($o)
            if ($null -eq $o) { return }
            foreach ($f in $syslogFields) { & $claimFld $o $f }
            foreach ($ln in 'syslogServerSettings', 'auditSyslogServerSettings', 'tlsSyslogServerSettings') {
                $lst = Get-UagProp $o $ln
                if ($null -eq $lst -or $lst -is [string]) { continue }
                foreach ($srv in @($lst)) {
                    if ($null -eq $srv) { continue }
                    foreach ($f in $syslogFields) { & $claimFld $srv $f }
                    $tls = Get-UagProp $srv 'tlsSyslogServerSettings'
                    foreach ($f in $syslogFields) { & $claimFld $tls $f }
                }
            }
        }
        $sy = Get-UagProp $Settings 'syslogSettings'
        & $claimSyslog $sy
        $out += @(Get-UagSyslogCertRecords -Syslog $sy -Source 'syslogSettings')
        $ss = Get-UagProp $Settings 'systemSettings'
        & $claimSyslog $ss
        $out += @(Get-UagSyslogCertRecords -Syslog $ss -Source 'systemSettings')

        # ── Identity providers (external IdP metadata) ──────────────────────
        $i = -1
        foreach ($idp in (Get-UagListItems (Get-UagProp $Settings 'idPExternalMetadataSettingsList'))) {
            $i++
            $eid = [string](Get-UagProp $idp 'entityID')
            $loc = if ($eid) { "IdP:$eid" } else { "IdP:$i" }
            $sel = if ($eid) { "entityID=$eid" } else { "$i" }
            $src = "idPExternalMetadataSettingsList[$sel]"
            & $claimFld $idp 'metadata'
            $out += @(Get-UagSamlMetadataCertRecords -Xml ([string](Get-UagProp $idp 'metadata')) -Location $loc -Source "$src.metadata")
            # 2606: per-IdP signing / encryption cert+key wrappers held by the
            # UAG; 2503: certificateChainAndKeyWrapper (+ encryptionCertificateType)
            foreach ($w in @(@{ F = 'signingCertAndKeyWrapper';      K = 'Signing';    N = 'uag-signing' },
                             @{ F = 'encryptionCertAndKeyWrapper';   K = 'Encryption'; N = 'uag-encryption' },
                             @{ F = 'certificateChainAndKeyWrapper'; K = 'Encryption'; N = 'uag-encryption' })) {
                $wr = Get-UagProp $idp $w.F
                if ($null -eq $wr) { continue }
                & $claimObj $wr
                $out += @(Get-UagCertChainAndKeyRecords -Wrapper $wr -Location $loc -Kind $w.K -Name $w.N -Source "$src.$($w.F)")
            }
        }

        # ── Admin SAML settings (no cert fields 2503-2606; any PEM string is reported) ──
        $adm = Get-UagProp $Settings 'adminSAMLSettings'
        if ($adm -and -not ($adm -is [string]) -and -not ($adm -is [ValueType])) {
            foreach ($p in @($adm.PSObject.Properties)) {
                if ($p.Value -is [string] -and $p.Value -match '-----BEGIN') {
                    & $claimFld $adm $p.Name
                    $out += @(ConvertTo-UagCertRecord -Value $p.Value -Location 'AdminSAML' -Kind 'Signing' -Name $p.Name -Source "adminSAMLSettings.$($p.Name)")
                }
            }
        }

        # ── UAG as SAML IdP: identityProviderMetaData (cert+key) / idpMediaType (XML) ──
        $ipm = Get-UagProp $Settings 'identityProviderMetaData'
        if ($ipm) {
            & $claimObj $ipm
            $out += @(Get-UagCertChainAndKeyRecords -Wrapper $ipm -Location 'UagIdP' -Kind 'Signing' -Name 'uag-signing' -Source 'identityProviderMetaData')
        }
        $imtW = Get-UagProp $Settings 'idpMediaType'
        $imt  = Get-UagProp $imtW 'metadataXml'
        if (-not [string]::IsNullOrWhiteSpace([string]$imt)) {
            & $claimFld $imtW 'metadataXml'
            $out += @(Get-UagSamlMetadataCertRecords -Xml ([string]$imt) -Location 'UagIdP' -Source 'idpMediaType.metadataXml')
        }

        # ── SAML service-provider metadata uploads ──────────────────────────
        $i = -1
        foreach ($sp in (Get-UagListItems (Get-UagProp $Settings 'serviceProviderMetadataList'))) {
            $i++
            $nm  = [string](Get-UagProp $sp 'spName')
            $loc = if ($nm) { "SPMetadata:$nm" } else { "SPMetadata:$i" }
            $sel = if ($nm) { "spName=$nm" } else { "$i" }
            & $claimFld $sp 'metadataXml'
            $out += @(Get-UagSamlMetadataCertRecords -Xml ([string](Get-UagProp $sp 'metadataXml')) -Location $loc `
                          -Source "serviceProviderMetadataList[$sel].metadataXml")
        }

        # ── JWT issuer settings / JWT (consumer) settings ───────────────────
        $i = -1
        foreach ($ji in (Get-UagListItems (Get-UagProp $Settings 'jwtIssuerSettingsList'))) {
            $i++
            $nm  = [string](Get-UagProp $ji 'name')
            $loc = if ($nm) { "JwtIssuer:$nm" } else { "JwtIssuer:$i" }
            $sel = if ($nm) { "name=$nm" } else { "$i" }
            $src = "jwtIssuerSettingsList[$sel]"
            $wr = Get-UagProp $ji 'jwtSigningPemCertSettings'
            if ($wr) {
                & $claimObj $wr
                $out += @(Get-UagCertChainAndKeyRecords -Wrapper $wr -Location $loc -Kind 'Signing' -Name 'signing' -Source "$src.jwtSigningPemCertSettings")
            }
            $pfxw = Get-UagProp $ji 'jwtSigningPfxCertSettings'
            $pk   = [string](Get-UagProp $pfxw 'pfxKeystore')
            if (-not [string]::IsNullOrWhiteSpace($pk)) {
                # PKCS#12 keystore with its key: noted, never decoded
                & $claimObj $pfxw
                $out += New-UagCertRecord -Location $loc -Kind 'PrivateKeyPresent' -Name ([string](Get-UagProp $pfxw 'alias')) `
                            -Source "$src.jwtSigningPfxCertSettings.pfxKeystore" -RawLength $pk.Length
            }
            & $claimFld $ji 'encryptionPublicKey'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $ji 'encryptionPublicKey') -Location $loc -Kind 'Encryption' -Source "$src.encryptionPublicKey")
            $us = Get-UagProp $ji 'encryptionPublicKeyURLSettings'
            & $claimFld $us 'trustedCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $us 'trustedCertificates') -Location $loc -Kind 'Trusted' `
                          -Source "$src.encryptionPublicKeyURLSettings.trustedCertificates")
        }
        $i = -1
        foreach ($js in (Get-UagListItems (Get-UagProp $Settings 'jwtSettingsList'))) {
            $i++
            $nm  = [string](Get-UagProp $js 'name')
            $loc = if ($nm) { "JwtSettings:$nm" } else { "JwtSettings:$i" }
            $sel = if ($nm) { "name=$nm" } else { "$i" }
            $src = "jwtSettingsList[$sel]"
            & $claimFld $js 'publicKeys'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $js 'publicKeys') -Location $loc -Kind 'Signing' -Source "$src.publicKeys")
            $us = Get-UagProp $js 'publicKeyURLSettings'
            & $claimFld $us 'trustedCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $us 'trustedCertificates') -Location $loc -Kind 'Trusted' `
                          -Source "$src.publicKeyURLSettings.trustedCertificates")
        }

        # ── OIDC OP metadata / OCSP signing certs / custom executables ──────
        $i = -1
        foreach ($op in (Get-UagListItems (Get-UagProp $Settings 'oidcOpMetadataSettingsList'))) {
            $i++
            $cid = [string](Get-UagProp $op 'oidcConfigurationId')
            $loc = if ($cid) { "OIDC:$cid" } else { "OIDC:$i" }
            $sel = if ($cid) { "oidcConfigurationId=$cid" } else { "$i" }
            & $claimFld $op 'oidcTrustedCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $op 'oidcTrustedCertificates') -Location $loc -Kind 'Trusted' `
                          -Source "oidcOpMetadataSettingsList[$sel].oidcTrustedCertificates")
        }
        $ocl = Get-UagProp $Settings 'ocspSigningCertList'
        & $claimFld $ocl 'ocspSigningCerts'
        $i = -1
        foreach ($c in @(Get-UagProp $ocl 'ocspSigningCerts')) {
            $i++
            if ($null -eq $c) { continue }
            $out += @(ConvertTo-UagCertRecord -Value $c -Location 'OCSP' -Kind 'Signing' -Source "ocspSigningCertList.ocspSigningCerts[$i]")
        }
        $i = -1
        foreach ($ce in (Get-UagListItems (Get-UagProp $Settings 'customExecutableList'))) {
            $i++
            $nm  = [string](Get-UagProp $ce 'name')
            $loc = if ($nm) { "CustomExecutable:$nm" } else { "CustomExecutable:$i" }
            $sel = if ($nm) { "name=$nm" } else { "$i" }
            & $claimFld $ce 'trustedSigningCertificates'
            $out += @(Get-UagPublicKeyOrCertRecords -List (Get-UagProp $ce 'trustedSigningCertificates') -Location $loc -Kind 'Signing' `
                          -Source "customExecutableList[$sel].trustedSigningCertificates")
        }

        # ── Sweep: any PEM certificate / private key string at a path no
        #    walker above claimed (shapes this build does not know, e.g. the
        #    2512 multi-cert tlsCertificateSettings). Paths are dotted with
        #    wrappers and [index]es.
        $stack = [System.Collections.Generic.Stack[object]]::new()
        $stack.Push(@{ V = $Settings; P = '' })
        $guard = 0
        while ($stack.Count -gt 0 -and $guard -lt 200000) {
            $guard++
            $cur = $stack.Pop()
            $v = $cur.V; $p = $cur.P
            if ($null -eq $v -or $v -is [ValueType]) { continue }
            if ($v -is [string]) {
                if ($v.Length -lt 40) { continue }
                if ($v -match 'PRIVATE KEY') {
                    $out += New-UagCertRecord -Location "Unmapped:$p" -Kind 'PrivateKeyPresent' -Source $p -RawLength $v.Length
                } elseif ($v -match '-----BEGIN [A-Z0-9 ]*CERTIFICATE-----') {
                    $kind = if ($p -match '^tlsCertificate') { 'Server' } else { 'Unknown' }
                    $out += @(ConvertTo-UagCertRecord -Value $v -Location "Unmapped:$p" -Kind $kind -Source $p)
                }
                continue
            }
            if ($claimedObj.Contains($v)) { continue }
            if ($v -is [System.Collections.IDictionary]) {
                $h = & $idOf $v
                foreach ($k in @($v.Keys)) {
                    if ($claimedFld.Contains("${h}:$k")) { continue }
                    $stack.Push(@{ V = $v[$k]; P = ($(if ($p) { "$p.$k" } else { "$k" })) })
                }
            } elseif ($v -is [System.Collections.IEnumerable]) {
                $j = -1
                foreach ($e in @($v)) { $j++; $stack.Push(@{ V = $e; P = "$p[$j]" }) }
            } elseif ($v -is [System.Management.Automation.PSCustomObject]) {
                $h = & $idOf $v
                foreach ($pp in @($v.PSObject.Properties)) {
                    if ($claimedFld.Contains("${h}:$($pp.Name)")) { continue }
                    $stack.Push(@{ V = $pp.Value; P = ($(if ($p) { "$p.$($pp.Name)" } else { $pp.Name })) })
                }
            }
        }
    }

    # ── /config/system (legacy syslog TLS fields) when passed separately ────
    if ($null -ne $SystemSettings -and -not [object]::ReferenceEquals($SystemSettings, (Get-UagProp $Settings 'systemSettings'))) {
        $out += @(Get-UagSyslogCertRecords -Syslog $SystemSettings -Source 'system')
    }

    # ── Auth methods: X.509 CA list and RSA SecurID server certificate ──────
    if ($null -ne $AuthMethods) {
        $ca = Get-UagProp (Get-UagProp $AuthMethods 'CertificateAuth') 'caCertificates'
        if (-not [string]::IsNullOrWhiteSpace([string]$ca)) {
            $out += @(ConvertTo-UagCertRecord -Value $ca -Location 'AuthX509' -Kind 'CA' -Source 'authmethod/certificate-auth.caCertificates')
        }
        $sid = Get-UagProp (Get-UagProp $AuthMethods 'SecurID') 'certificateRest'
        if (-not [string]::IsNullOrWhiteSpace([string]$sid)) {
            $out += @(ConvertTo-UagCertRecord -Value $sid -Location 'AuthSecurID' -Kind 'Trusted' -Source 'authmethod/securid-auth.certificateRest')
        }
    }
    return $out
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 4127-4160
function ConvertTo-UagServerCertRecord {
    # Inventory record for one server certificate entity from the objects
    # Get mode already fetched: -Details (GET /certs/ssl/details/<entity>:
    # SerialNumber, Issuer, Subject, Expiry) and, when -BackupPath made the
    # tool fetch it, -Raw (GET /certs/ssl/<entity>: certChainPem). With the
    # raw chain the leaf is parsed (hashes, dates); with details only the
    # record carries Subject/Issuer/NotAfter and Parsed=$false. No fetch.
    param($Details, $Raw, [string] $Entity, [string] $DisplayName)
    $loc = switch ($Entity) { 'end_user' { 'Server:Internet' } 'admin' { 'Server:Admin' } default { "Server:$Entity" } }
    $chain = $null
    if ($null -ne $Raw) {
        $chain = Get-UagProp $Raw 'certChainPem'
        if ($null -eq $chain) { $chain = Get-UagProp $Raw 'certificateChain' }
        if ($null -eq $chain -and $Raw -is [string]) { $chain = $Raw }
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$chain)) {
        $recs = @(ConvertTo-UagCertRecord -Value $chain -Location $loc -Kind 'Server' -Name $DisplayName `
                      -Source "certs/ssl/$Entity.certChainPem")
        $leaf = @($recs | Where-Object { $_.Parsed } | Select-Object -First 1)
        if ($leaf.Count -gt 0) { return $leaf[0] }
    }
    $rec = New-UagCertRecord -Location $loc -Kind 'Server' -Name $DisplayName -Source "certs/ssl/details/$Entity"
    if ($null -ne $Details) {
        $rec.Subject = [string](Get-UagProp $Details 'Subject')
        $rec.Issuer  = [string](Get-UagProp $Details 'Issuer')
        if (-not $rec.Subject) { $rec.Subject = $null }
        if (-not $rec.Issuer)  { $rec.Issuer  = $null }
        $exp = (Get-UagProp $Details 'notAfter') ?? (Get-UagProp $Details 'validTo') ??
               (Get-UagProp $Details 'expiryDate') ?? (Get-UagProp $Details 'Expiry') ?? (Get-UagProp $Details 'validity')
        if ($exp) { try { $rec.NotAfter = [datetime]$exp } catch { } }
        $rec.RawLength = 0
    }
    return $rec
}

# ---- J1. Version and edge service status readers ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2839-2874
function Get-UagVersion {
    # Normalise the version reported by /rest/v1/monitor/stats
    # (accessPointStatusAndStats.uagVersion). That field is dotted YY.MM
    # (e.g. "25.03", "25.12.1"); the release/marketing name is YYMM (2503).
    # Accepts the stats object from Get-UagStats OR a bare version string.
    # Returns [pscustomobject]{ Raw; Release(int YYMM); Year; Month; Patch }
    # or $null when the version is unavailable / unparseable. Never throws.
    param($Stats)

    $raw = $null
    if ($Stats -is [string]) {
        $raw = $Stats
    } elseif ($Stats -and $Stats.uagVersion) {
        $raw = [string]$Stats.uagVersion
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }

    $release = $null
    $patch   = 0
    if ($raw -match '(\d{2})\.(\d{2})(?:\.(\d+))?') {
        $release = ([int]$Matches[1]) * 100 + [int]$Matches[2]
        if ($Matches[3]) { $patch = [int]$Matches[3] }
    } elseif ($raw -match '\b(2[0-9])(0[1-9]|1[0-2])\b') {   # bare YYMM e.g. 2503
        $release = [int]("$($Matches[1])$($Matches[2])")
    } else {
        return $null
    }

    [pscustomobject]@{
        Raw     = $raw
        Release = $release                 # comparable integer, e.g. 2503
        Year    = 2000 + [int][math]::Floor($release / 100)
        Month   = $release % 100
        Patch   = $patch
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 3409-3440
function Get-UagEdgeServiceStatus {
    # Status of the first stats node whose name is in $Nodes. The status is the
    # <status> child of <edgeServiceStatus> (siblings such as <reachability>
    # live next to it, so the parent's InnerText is NOT the status: the first
    # live run printed "ReachableRUNNING"); backendStatus/status is the
    # fallback, as in Format-UagStats. $null when the node is absent, which is
    # what the stats show while a service is restarting.
    # With -Detail the other children of the status element are appended for
    # display, e.g. "RUNNING (reachability: Reachable)".
    param($Stats, [string[]] $Nodes, [switch] $Detail)
    if (-not $Stats) { return $null }
    foreach ($n in @($Stats.ChildNodes)) {
        if ($n.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
        if ($Nodes -contains $n.LocalName) {
            $parent = $n.SelectSingleNode('edgeServiceStatus')
            if ($null -eq $parent) { $parent = $n.SelectSingleNode('backendStatus') }
            if ($null -eq $parent) { return $null }
            $st = $parent.SelectSingleNode('status')
            if ($null -eq $st) { return $null }
            $text = [string]$st.InnerText.Trim()
            if (-not $Detail) { return $text }
            $extra = foreach ($c in @($parent.ChildNodes)) {
                if ($c.NodeType -eq [System.Xml.XmlNodeType]::Element -and $c.LocalName -ne 'status' -and $c.InnerText.Trim()) {
                    '{0}: {1}' -f $c.LocalName, $c.InnerText.Trim()
                }
            }
            if ($extra) { return ('{0} ({1})' -f $text, ($extra -join ', ')) }
            return $text
        }
    }
    return $null
}

# ---- E4. SAML browser login: the browser discovery, the
#      CDP and WebDriver helpers and the three login paths. The dispatcher reads
#      $UagHost, $AdminPort, $Browser, $SkipCertificateCheck and $baseUrl from the
#      script scope and leaves the cookie headers in $script:_cookieAuthHdrs;
#      Get-UagSamlSession (authored) sets them per appliance. ----

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5687-5700
function Invoke-WdCommand {
    param(
        [string]    $HttpMethod = 'GET',
        [string]    $Path,
        [hashtable] $Body = $null
    )
    $uri       = "http://127.0.0.1:$($script:_wdPort)$Path"
    # SilentlyContinue prevents the error stream write that $ErrorActionPreference='Stop'
    # at script scope would otherwise intercept before our callers' try/catch can act.
    # The HttpResponseException is still thrown and caught normally by the caller.
    $irmParams = @{ Method = $HttpMethod; Uri = $uri; ContentType = 'application/json'; ErrorAction = 'SilentlyContinue'; TimeoutSec = 8 }
    if ($Body) { $irmParams['Body'] = $Body | ConvertTo-Json -Depth 8 -Compress }
    (Invoke-RestMethod @irmParams).value
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5705-5798
function Find-ChromiumBrowser {
    # Chrome and Edge are listed first — full CDP support.
    # Firefox has experimental CDP but lacks Network.getCookies; it is included
    # so it is attempted when Chrome/Edge are absent rather than failing outright.
    $candidates = if ($IsWindows) {
        @(
            "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
            "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe",
            "$env:ProgramFiles\Mozilla Firefox\firefox.exe",
            "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe",
            "$env:LOCALAPPDATA\Mozilla Firefox\firefox.exe"
        )
    } else {
        @(
            '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
            "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
            "$HOME/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
            '/Applications/Firefox.app/Contents/MacOS/firefox',
            "$HOME/Applications/Firefox.app/Contents/MacOS/firefox",
            '/Applications/Chromium.app/Contents/MacOS/Chromium',
            "$HOME/Applications/Chromium.app/Contents/MacOS/Chromium"
        )
    }

    $found = $candidates | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
    if ($found) { return $found }

    if ($IsMacOS) {
        $spotlightMap = [ordered]@{
            'com.google.Chrome'     = 'Google Chrome'
            'com.microsoft.edgemac' = 'Microsoft Edge'
            'org.mozilla.firefox'   = 'firefox'
            'org.chromium.Chromium' = 'Chromium'
        }
        foreach ($bundleId in $spotlightMap.Keys) {
            $appPath = & /usr/bin/mdfind "kMDItemCFBundleIdentifier == '$bundleId'" 2>/dev/null |
                       Select-Object -First 1
            if ($appPath) {
                $exePath = Join-Path $appPath "Contents/MacOS/$($spotlightMap[$bundleId])"
                if (Test-Path $exePath -PathType Leaf) { return $exePath }
            }
        }
    } elseif ($IsWindows) {
        $regPaths = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\firefox.exe',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\firefox.exe'
        )
        foreach ($regPath in $regPaths) {
            try {
                $exePath = (Get-ItemProperty -Path $regPath -ErrorAction Stop).'(Default)'
                if ($exePath -and (Test-Path $exePath -PathType Leaf)) { return $exePath }
            } catch { }
        }
    }

    Write-Host ""
    Write-Host "No supported browser was found automatically." -ForegroundColor Yellow
    Write-Host "Searched for: Google Chrome, Microsoft Edge, Firefox, Chromium" -ForegroundColor DarkYellow
    Write-Host "Install one of the above, or enter its full path below." -ForegroundColor DarkYellow
    Write-Host "Note: Chrome or Edge give the best results; Firefox has partial CDP support." -ForegroundColor DarkGray
    Write-Host ""
    $customPath = Read-Host "Path to chrome / msedge / firefox executable (Enter to abort)"

    if ([string]::IsNullOrWhiteSpace($customPath)) {
        throw ("No browser provided. Install Google Chrome or Microsoft Edge and re-run.")
    }

    $customPath = $customPath.Trim('"', "'", ' ')

    if ($IsMacOS -and $customPath.EndsWith('.app')) {
        $appName = [IO.Path]::GetFileNameWithoutExtension($customPath)
        $inner   = Join-Path $customPath "Contents/MacOS/$appName"
        if (Test-Path $inner -PathType Leaf) { return $inner }
        $inner = Get-ChildItem (Join-Path $customPath 'Contents/MacOS') -ErrorAction SilentlyContinue |
                 Where-Object { $_.Name -notmatch 'Helper' -and $_.Length -gt 0 } |
                 Sort-Object Length -Descending | Select-Object -First 1 -ExpandProperty FullName
        if ($inner -and (Test-Path $inner -PathType Leaf)) { return $inner }
    }

    if (-not (Test-Path $customPath -PathType Leaf)) {
        throw "Browser executable not found at '$customPath'. Verify the path and re-run."
    }

    return $customPath
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5800-5892
function Resolve-BrowserByName {
    param([string] $Name)

    if ($IsMacOS) {
        $stdPaths = switch ($Name) {
            'Chrome'   { @(
                '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
                "$HOME/Applications/Google Chrome.app/Contents/MacOS/Google Chrome") }
            'Edge'     { @(
                '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
                "$HOME/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge") }
            'Firefox'  { @(
                '/Applications/Firefox.app/Contents/MacOS/firefox',
                "$HOME/Applications/Firefox.app/Contents/MacOS/firefox") }
            'Chromium' { @(
                '/Applications/Chromium.app/Contents/MacOS/Chromium',
                "$HOME/Applications/Chromium.app/Contents/MacOS/Chromium",
                '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
                "$HOME/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
                '/Applications/Arc.app/Contents/MacOS/Arc',
                '/Applications/Vivaldi.app/Contents/MacOS/Vivaldi',
                '/Applications/Opera.app/Contents/MacOS/Opera') }
        }
        $found = $stdPaths | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
        if ($found) { return $found }

        $spotlight = switch ($Name) {
            'Chrome'   { @(@{ Id = 'com.google.Chrome';             Exe = 'Google Chrome' }) }
            'Edge'     { @(@{ Id = 'com.microsoft.edgemac';         Exe = 'Microsoft Edge' }) }
            'Firefox'  { @(@{ Id = 'org.mozilla.firefox';           Exe = 'firefox' }) }
            'Chromium' { @(
                @{ Id = 'org.chromium.Chromium';      Exe = 'Chromium' },
                @{ Id = 'com.brave.Browser';          Exe = 'Brave Browser' },
                @{ Id = 'company.thebrowser.Browser'; Exe = 'Arc' },
                @{ Id = 'com.vivaldi.Vivaldi';        Exe = 'Vivaldi' },
                @{ Id = 'com.operasoftware.Opera';    Exe = 'Opera' }) }
        }
        foreach ($entry in $spotlight) {
            $appPath = & /usr/bin/mdfind "kMDItemCFBundleIdentifier == '$($entry.Id)'" 2>/dev/null |
                       Select-Object -First 1
            if ($appPath) {
                $exePath = Join-Path $appPath "Contents/MacOS/$($entry.Exe)"
                if (Test-Path $exePath -PathType Leaf) { return $exePath }
            }
        }

    } elseif ($IsWindows) {
        $stdPaths = switch ($Name) {
            'Chrome'   { @(
                "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
                "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
                "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") }
            'Edge'     { @(
                "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
                "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe") }
            'Firefox'  { @(
                "$env:ProgramFiles\Mozilla Firefox\firefox.exe",
                "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe") }
            'Chromium' { @(
                "$env:ProgramFiles\Chromium\Application\chrome.exe",
                "$env:LOCALAPPDATA\Chromium\Application\chrome.exe",
                "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
                "${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe") }
        }
        $found = $stdPaths | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
        if ($found) { return $found }

        $regExes = switch ($Name) {
            'Chrome'   { @('chrome.exe') }
            'Edge'     { @('msedge.exe') }
            'Firefox'  { @('firefox.exe') }
            'Chromium' { @('chrome.exe', 'brave.exe') }
        }
        foreach ($exe in $regExes) {
            foreach ($hive in @('HKLM', 'HKCU')) {
                try {
                    $val = (Get-ItemProperty "$hive`:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$exe" -ErrorAction Stop).'(Default)'
                    if ($val -and (Test-Path $val -PathType Leaf)) { return $val }
                } catch { }
            }
        }
    }

    $label = switch ($Name) {
        'Chrome'   { 'Google Chrome' }
        'Edge'     { 'Microsoft Edge' }
        'Firefox'  { 'Mozilla Firefox' }
        'Chromium' { 'Chromium (or a compatible browser such as Brave, Arc, Vivaldi)' }
        default    { $Name }
    }
    throw ("$label was not found on this system. " +
           "Install it, or omit -Browser to auto-detect an available browser.")
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5897-5908
function Get-CdpValue {
    # StrictMode-safe read of result.result.value from a Runtime.evaluate
    # reply. An exception reply (e.g. localStorage on a browser error page)
    # has no .value — return $null instead of crashing.
    param($Reply)
    if ($null -eq $Reply) { return $null }
    $r1 = $Reply.PSObject.Properties['result']?.Value
    if ($null -eq $r1) { return $null }
    $r2 = $r1.PSObject.Properties['result']?.Value
    if ($null -eq $r2) { return $null }
    return $r2.PSObject.Properties['value']?.Value
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5910-5941
function Invoke-CdpMethod {
    param([string] $Method, [hashtable] $Params = @{})

    $id      = ++$script:_cdpId
    $payload = @{ id = $id; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 5
    $outBuf  = [Text.Encoding]::UTF8.GetBytes($payload)
    $script:_cdpWs.SendAsync(
        [ArraySegment[byte]]::new($outBuf),
        [Net.WebSockets.WebSocketMessageType]::Text, $true,
        [Threading.CancellationToken]::None
    ).GetAwaiter().GetResult() | Out-Null

    $recvBuf  = New-Object byte[] 65536
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline) {
        $ms = [IO.MemoryStream]::new()
        try {
            do {
                $r = $script:_cdpWs.ReceiveAsync(
                    [ArraySegment[byte]]::new($recvBuf),
                    [Threading.CancellationToken]::None
                ).GetAwaiter().GetResult()
                if ($r.Count -gt 0) { $ms.Write($recvBuf, 0, $r.Count) }
            } while (-not $r.EndOfMessage)
            $msg = [Text.Encoding]::UTF8.GetString($ms.ToArray()) |
                   ConvertFrom-Json -ErrorAction SilentlyContinue
        } finally { $ms.Dispose() }

        if ($msg -and $msg.PSObject.Properties['id'] -and $msg.id -eq $id) { return $msg }
    }
    throw "CDP command '$Method' timed out after 20 seconds."
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 6030-6049
# Finds geckodriver (the W3C WebDriver binary for Firefox).
function Find-GeckoDriver {
    # Check PATH first via Get-Command
    $inPath = Get-Command geckodriver -ErrorAction SilentlyContinue
    if ($inPath) { return $inPath.Source }

    $candidates = if ($IsWindows) {
        @(
            "$env:ProgramFiles\geckodriver\geckodriver.exe",
            "$env:LOCALAPPDATA\geckodriver\geckodriver.exe",
            'C:\WebDrivers\geckodriver.exe'
        )
    } else {
        @(
            '/usr/local/bin/geckodriver',
            '/opt/homebrew/bin/geckodriver',
            '/usr/bin/geckodriver'
        )
    }
    $candidates | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 6054-6161
# Shared WebDriver auth path — used for Safari (safaridriver) and Firefox (geckodriver).
# $DriverExe   : path to the WebDriver server binary
# $BrowserName : W3C browser name sent in the session capability ('safari' or 'firefox')
function Get-UagJwtViaSamlWebDriver {
    param(
        [string] $AdminBase,
        [string] $SamlUrl,
        [string] $DriverExe  = '/usr/bin/safaridriver',
        [string] $BrowserName = 'safari'
    )

    $script:_wdPort = 19844
    $wdBase         = "http://127.0.0.1:$($script:_wdPort)"
    $isSafari       = $BrowserName -eq 'safari'

    # Kill any stale driver process from a previous interrupted run
    $driverProcName = [IO.Path]::GetFileNameWithoutExtension($DriverExe)
    Get-Process -Name $driverProcName -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500

    Write-Host ""
    if ($isSafari) {
        Write-Host "Opening Safari for SAML authentication..." -ForegroundColor Cyan
        Write-Host "(Requires: Safari > Develop > Allow Remote Automation)" -ForegroundColor DarkYellow
    } else {
        Write-Host "Opening Firefox for SAML authentication (via geckodriver)..." -ForegroundColor Cyan
    }

    $drvOut = [IO.Path]::GetTempFileName()
    $drvErr = [IO.Path]::GetTempFileName()
    $sdProc = Start-Process -FilePath $DriverExe `
                            -ArgumentList "--port $($script:_wdPort)" `
                            -PassThru `
                            -RedirectStandardOutput $drvOut `
                            -RedirectStandardError  $drvErr
    try {
        $deadline = (Get-Date).AddSeconds(10)
        $ready    = $false
        while ((Get-Date) -lt $deadline) {
            try   { Invoke-RestMethod "$wdBase/status" -ErrorAction Stop | Out-Null; $ready = $true; break }
            catch { Start-Sleep -Milliseconds 300 }
        }
        if (-not $ready) { throw "$driverProcName did not start within 10 s." }

        $sessionVal = try {
            Invoke-WdCommand -HttpMethod Post -Path '/session' -Body @{
                capabilities = @{ alwaysMatch = @{ browserName = $BrowserName } }
            }
        } catch {
            $msg = [string]$_.Exception.Message
            if ($msg -match 'Allow remote automation') {
                throw ("Safari automation is not enabled. " +
                       "Go to Safari > Settings > Advanced > enable 'Show features for web developers', " +
                       "then Safari > Develop > Allow Remote Automation, and re-run.")
            }
            # Any other session-creation failure (e.g. safaridriver returning 'unknown error'
            # when a previous automation window is still open) gets a human-readable message.
            $browserLabel = if ($isSafari) { 'Safari' } else { 'Firefox' }
            throw ("Could not open a $browserLabel WebDriver session. " +
                   "If a previous automation window is still open, quit $browserLabel completely and re-run. " +
                   "Detail: $msg")
        }
        $sid = $sessionVal.sessionId
        try {
            Invoke-WdCommand -HttpMethod Post -Path "/session/$sid/url" -Body @{ url = $SamlUrl } | Out-Null

            Write-Host ""
            Write-Host "  ╔══════════════════════════════════════════════════════════╗" -ForegroundColor Yellow
            Write-Host "  ║  Complete authentication in the browser window.          ║" -ForegroundColor Yellow
            Write-Host "  ║  DO NOT CLOSE THE BROWSER WINDOW.                        ║" -ForegroundColor Yellow
            Write-Host "  ║  Return to Terminal and press ENTER when logged in.      ║" -ForegroundColor Yellow
            Write-Host "  ╚══════════════════════════════════════════════════════════╝" -ForegroundColor Yellow
            Write-Host ""
            $null = Read-Host "  Press ENTER when authentication is complete"
            Write-Host ""

            Write-Host "Extracting session cookies..." -ForegroundColor Green
            Start-Sleep -Seconds 2

            $newTabVal = try {
                Invoke-WdCommand -HttpMethod Post -Path "/session/$sid/window/new" -Body @{ type = 'tab' }
            } catch { $null }

            if ($newTabVal -and $newTabVal.handle) {
                Invoke-WdCommand -HttpMethod Post -Path "/session/$sid/window" -Body @{ handle = $newTabVal.handle } | Out-Null
            }

            Invoke-WdCommand -HttpMethod Post -Path "/session/$sid/url" -Body @{ url = "$AdminBase/admin" } | Out-Null
            Start-Sleep -Seconds 3

            $allCookies = Invoke-WdCommand -Path "/session/$sid/cookie"
            $xsrfCookie = $allCookies | Where-Object { $_.name -eq 'XSRF-TOKEN' } | Select-Object -First 1

            if ($xsrfCookie) {
                $cookieHdr = ($allCookies | ForEach-Object { "$($_.name)=$($_.value)" }) -join '; '
                $script:_cookieAuthHdrs = @{ 'Cookie' = $cookieHdr; 'X-XSRF-TOKEN' = $xsrfCookie.value }
                Write-Host "  Session cookie auth confirmed — proceeding without JWT." -ForegroundColor DarkCyan
                return ''
            }

            throw ("No UAG session cookies found after authentication. " +
                   "Ensure authentication was fully complete before pressing Enter.")
        } finally {
            try { Invoke-WdCommand -HttpMethod Delete -Path "/session/$sid" | Out-Null } catch { }
        }
    } finally {
        try { $sdProc.Kill() } catch { }
        Remove-Item -Force $drvOut, $drvErr -ErrorAction SilentlyContinue
    }
}

# ---- R1. IdP metadata repair (Repair-UagIdpMetadata.ps1 v1.04): the document readers, the
#      certificate facts and the CA:FALSE re-wrap over the same public key ----

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 464-482
function Read-TextDocument {
    # Reads the file as text, remembering the encoding and byte-order mark so the
    # output can be written the same way. UTF-8 (with or without BOM) and UTF-16.
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $skip = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $enc = [Text.UTF8Encoding]::new($true, $true); $skip = 3; $name = 'UTF-8 with BOM'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $enc = [Text.UnicodeEncoding]::new($false, $true, $true); $skip = 2; $name = 'UTF-16 LE'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $enc = [Text.UnicodeEncoding]::new($true, $true, $true); $skip = 2; $name = 'UTF-16 BE'
    } else {
        $enc = [Text.UTF8Encoding]::new($false, $true); $name = 'UTF-8'
    }
    $text = $enc.GetString($bytes, $skip, $bytes.Length - $skip)
    $newline = if ($text -match "`r`n") { 'CRLF line endings' } elseif ($text -match "`n") { 'LF line endings' } else { 'single line, no line endings' }
    return [pscustomobject]@{ Text = $text; Encoding = $enc; EncodingName = $name; Newline = $newline; Bytes = $bytes.Length }
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 484-496
function ConvertTo-XmlDocument {
    # Strict, DTD-free parse: proves the text is well-formed XML.
    param([string]$Text)
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($Text), $settings)
    try {
        $doc = [Xml.XmlDocument]::new()
        $doc.Load($reader)
        return $doc
    } finally { $reader.Dispose() }
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 498-534
function Get-CertificateSites {
    # Every X509Certificate element (any namespace prefix) with its position, the
    # enclosing KeyDescriptor's use attribute and whether it sits inside an XML
    # Signature block. Positions are text offsets, so the replacement can splice
    # the new value in without re-serializing the document.
    param([string]$Text)
    $rx       = [regex]'<(?:[\w.\-]+:)?X509Certificate\b[^>]*>(?<val>[^<]*)</(?:[\w.\-]+:)?X509Certificate\s*>'
    $kdOpen   = [regex]'<(?:[\w.\-]+:)?KeyDescriptor\b([^>]*)>'
    $kdClose  = [regex]'</(?:[\w.\-]+:)?KeyDescriptor\s*>'
    $sigOpen  = [regex]'<(?:[\w.\-]+:)?Signature\b[^>]*>'
    $sigClose = [regex]'</(?:[\w.\-]+:)?Signature\s*>'
    $sites = [System.Collections.Generic.List[object]]::new()
    $n = 0
    foreach ($m in $rx.Matches($Text)) {
        $n++
        $before = $Text.Substring(0, $m.Index)
        $use = 'none'
        $lastOpen  = $kdOpen.Matches($before)  | Select-Object -Last 1
        $lastClose = $kdClose.Matches($before) | Select-Object -Last 1
        if ($lastOpen -and (-not $lastClose -or $lastClose.Index -lt $lastOpen.Index)) {
            $use = if ($lastOpen.Groups[1].Value -match 'use\s*=\s*"([^"]*)"') { $Matches[1] } else { 'unspecified' }
        }
        $sOpen  = $sigOpen.Matches($before)  | Select-Object -Last 1
        $sClose = $sigClose.Matches($before) | Select-Object -Last 1
        $inSig  = [bool]($sOpen -and (-not $sClose -or $sClose.Index -lt $sOpen.Index))
        $val = $m.Groups['val']
        $sites.Add([pscustomobject]@{
            Site        = $n
            ValueIndex  = $val.Index
            ValueLength = $val.Length
            Normalized  = ($val.Value -replace '\s', '')
            Use         = $use
            InSignature = $inSig
        })
    }
    return ,$sites
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 536-541
function ConvertTo-X509 {
    param([byte[]]$Der)
    $loader = 'System.Security.Cryptography.X509Certificates.X509CertificateLoader' -as [type]
    if ($loader) { return $loader::LoadCertificate($Der) }
    return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($Der)
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 543-552
function Get-BasicConstraintState {
    # 'CA:TRUE', 'CA:FALSE' or 'absent'. Java's getBasicConstraints() returns a
    # negative value for the last two, so only 'CA:TRUE' is dropped by the UAG.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $ext = $Cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' } | Select-Object -First 1
    if ($null -eq $ext) { return 'absent' }
    $bc = if ($ext -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]) { $ext }
          else { [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($ext, $ext.Critical) }
    if ($bc.CertificateAuthority) { return 'CA:TRUE' } else { return 'CA:FALSE' }
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 554-559
function Get-SpkiHash {
    # SHA-256 of the SubjectPublicKeyInfo: the identity of the key itself.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $spki = $Cert.PublicKey.ExportSubjectPublicKeyInfo()
    return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($spki))
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 561-565
function Get-CertSha256 {
    # SHA-256 thumbprint of the whole certificate (.NET's Thumbprint property is SHA-1).
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Cert.RawData))
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 567-582
function Get-DefaultSubject {
    # The original subject with the marker appended to its CN; falls back to a
    # bare CN when the original has no CN or does not round-trip.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $orig = $Cert.Subject
    $candidate = $null
    if ($orig -match '(^|, )CN=') {
        $candidate = $orig -replace '(^|, )CN=([^,]+)', ('$1CN=$2' + $script:Marker)
    }
    if ($candidate) {
        try { $null = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($candidate); return $candidate } catch { }
    }
    $cn = $Cert.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    if ([string]::IsNullOrWhiteSpace($cn)) { $cn = 'IdP signing key' }
    return ('CN=' + ($cn -replace '[,+="<>;\\]', ' ') + $script:Marker)
}

# Source: Repair-UagIdpMetadata.ps1 v1.04, lines 584-622
function New-LeafWrappedCertificate {
    # A new certificate over the SAME public key, Basic Constraints CA:FALSE and
    # Key Usage digitalSignature (both critical), issued by a throwaway RSA key
    # which lives only inside this function.
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert,
          [string]$SubjectDn, [int]$Years, [string]$IssuerDn)
    $subject = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($SubjectDn)
    $issuer  = [System.Security.Cryptography.X509Certificates.X500DistinguishedName]::new($IssuerDn)
    $sha256  = [System.Security.Cryptography.HashAlgorithmName]::SHA256
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Cert)
    if ($rsa) {
        $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
            $subject, $rsa, $sha256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } else {
        $ec = [System.Security.Cryptography.X509Certificates.ECDsaCertificateExtensions]::GetECDsaPublicKey($Cert)
        if (-not $ec) { throw ("unsupported public key type '" + $Cert.PublicKey.Oid.FriendlyName + "' (RSA and ECDSA are supported)") }
        $req = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new($subject, $ec, $sha256)
    }
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false, $false, 0, $true))
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature, $true))
    $req.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new($req.PublicKey, $false))

    $signer = [System.Security.Cryptography.RSA]::Create(2048)
    try {
        $gen = [System.Security.Cryptography.X509Certificates.X509SignatureGenerator]::CreateForRSA(
            $signer, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $serial = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
        $serial[0] = [byte](($serial[0] -band 0x3F) -bor 0x40)   # positive, never zero
        $notBefore = [DateTimeOffset]::UtcNow.AddMinutes(-5)
        $notAfter  = $notBefore.AddYears($Years)
        return $req.Create($issuer, $gen, $notBefore, $notAfter, $serial)
    } finally {
        $signer.Dispose()   # the throwaway private key ends here
    }
}

# endregion Lifted from Get-UAGServerCertificate.ps1 v1.09 and Repair-UagIdpMetadata.ps1 v1.04
