
# =============================================================================
#  SECTION C and D - REST core (the three locks of Invoke-UagRequest, the
#  structure check, the stats parser, compare, redaction) and authentication
#  (JWT and SAML).
# =============================================================================
# ---- 4. REST: guarded requests, structure checks, stats ----------------------
# What the appliance does: the aggregate is GET /rest/v1/config/settings, PUT
# /rest/v1/config/settings is the only whole-configuration import, ?format=INI
# returns the Admin UI INI as text/plain, /rest/v1/monitor/stats is XML, HTTP
# Basic works while the local admin is enabled, and a followed 302 is never
# success.

# Top-level keys of the Settings aggregate (OpenAPI document, components.schemas
# .Settings; 33 keys). The structure check needs systemSettings and
# edgeServiceSettingsList plus a handful of the others.
$script:UagSettingsTopKeys = @(
    'adminSAMLSettings', 'adminUsersList', 'artifactMetadataList', 'authMethodSettingsList',
    'certificateWrapper', 'certificateWrapperAdmin', 'customExecutableList',
    'devicePolicySettingsList', 'edgeServiceSettingsList', 'generalSettings', 'hasErrorHappened',
    'idPExternalMetadataSettingsList', 'identityProviderMetaData', 'idpMediaType',
    'jwtIssuerSettingsList', 'jwtSettingsList', 'kerberosKeyTabSettingsList',
    'kerberosRealmSettingsList', 'loadBalancerSettings', 'ocspSigningCertList',
    'oidcOpMetadataSettingsList', 'outboundProxySettingsList', 'packageUpdatesSettings',
    'pfxCertStoreWrapper', 'pfxCertStoreWrapperAdmin', 'securityAgentSettingsList',
    'serviceProviderMetadataList', 'ssoSamlIdpSetting', 'syslogSettings', 'systemSettings',
    'topologySettings', 'workspaceOneIntelligenceDataSettings', 'workspaceOneIntelligenceSettingsList'
)

# Secret-carrying keys of the aggregate: an explicit list applied
# to the parsed JSON, never a regex over text. Names from the REST API
# of the appliance, which already masks most of them as '*****'.
$script:UagSecretKeys = @(
    'apiServerPassword', 'outboundProxyPassword', 'pfxCertsPassword', 'pfxKeystore',
    'keyTab', 'sharedSecret', 'sharedSecret_2', 'oidcClientSecret', 'client_secret',
    'password', 'communityName', 'authPassword', 'privacyPassword',
    'encodedCredentialsFileContent', 'ws1IntelligenceCredentials', 'privateKeyPem',
    'mqttClientCertKeyPem', 'syslogClientCertKeyPem', 'syslogClientCertKeyPemV2', 'accessKeyRest'
)

# Secret-carrying keys of a deployment INI whose name does not end like a
# credential (0.10.0), the INI side of the list above; an explicit list, as
# there. Test-UagIniCredentialKey reads it next to its suffix rule (password,
# secret, passphrase, pwd), so the lint warns about such a value (hidden) and
# the preparation refuses to copy it into a prepared INI. Sources:
# [SecurIDAuth] accessKey is read from the INI by uagdeploy.psm1 26.09 (line
# 3372) and sent to the appliance as accessKeyRest; communityName is the INI
# key of the SNMP v1/v2c community name: the 26.09 vSphere path no longer
# reads it (the module asks in the child, 4224 to 4249), and it is a secret
# wherever an INI still carries it.
$script:UagIniSecretKeys = @('accessKey', 'communityName')

# 0.11.22: the keys of [General] saying where and as what vSphere creates the
# VM. No appliance reports them, so a value of one in the answer of an
# appliance never reaches the INI of its export (Complete-UagExportIni), and
# an export holding one is not deployed from (Get-UagExportIniProblem).
$script:UagExportOvfKeys = @('name', 'source', 'target', 'ds', 'folder', 'diskMode', 'netInternet', 'netManagementNetwork', 'netBackendNetwork')

# 0.10.7:
# what the stock module makes of a credential-like key of an INI, read from
# uagdeploy.psm1 26.09 and not from another release.
# $script:UagIniReadSecrets: the two it reads from the INI and sends to the
# appliance as written, by section ([SecurIDAuth] accessKey, 3372 to 3375;
# [OpswatEndpointComplianceCheckSettings] clientSecret, 4995 to 4997). A
# mask of asterisks in one of them reaches the appliance as the value.
# $script:UagIniUnreadCredentialKeys: keys it never reads from an INI, since
# the value comes from a parameter or from a question in the child:
# apiServerPassword (3021 to 3025, the one occurrence of the name writes the
# parameter or the prompted value), outboundProxyPassword (3066 to 3071),
# sharedSecret and sharedSecret_2 of [RADIUSAuth] (3444 to 3462, 3486,
# 3579). An Admin UI export writes its mask of asterisks into such a line. A
# real value there is left empty in a prepared INI, so the copy holds no
# secret and the deployment is unchanged; any other credential-like key
# with a real value still refuses the copy (Get-UagPreparedIni).
$script:UagIniReadSecrets = @{ 'SecurIDAuth' = @('accessKey'); 'OpswatEndpointComplianceCheckSettings' = @('clientSecret') }
$script:UagIniUnreadCredentialKeys = @('apiServerPassword', 'outboundProxyPassword', 'sharedSecret', 'sharedSecret_2')

function Get-UagBasicHeader {
    # HTTP Basic for the local admin. The pair is registered as a secret so the
    # header can never be echoed in clear.
    param([Parameter(Mandatory)][pscredential]$Credential)
    $plain = $Credential.GetNetworkCredential().Password
    Register-Secret $plain
    $pair = '{0}:{1}' -f $Credential.UserName, $plain
    $b64  = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
    Register-Secret $b64
    $plain = $null; $pair = $null
    return @{ Authorization = "Basic $b64" }
}

function Get-UagAuth {
    # One authentication per appliance (modelled on the Certificate Manager's
    # Get-UagJwt and Invoke-UagJwtLogout, v1.06 lines 1211-1258). JWT
    # (default): POST /rest/v1/jwt/login sends the password once and every
    # later call carries a short-lived bearer token, invalidated at the end
    # with DELETE /rest/v1/jwt/invalidate (OpenAPI: JwtTokenCreationRequest,
    # JWTAuthenticationResponse). Basic: the password on every request (HTTP
    # Basic), for an appliance without the login endpoint. The Headers
    # hashtable is shared by reference, so a re-login after an admin-service
    # restart updates every caller.
    # SAML: the headers of a browser session (Get-UagSamlSession:
    # the Cookie and X-XSRF-TOKEN pair, or a bearer token the browser flow
    # extracted), copied into the object; a re-login means another browser
    # login, allowed only in-process (-CanReauth), never in a parallel worker.
    param([Parameter(Mandatory)][string]$BaseUri, [pscredential]$Credential,
          [ValidateSet('JWT', 'Basic', 'SAML')][string]$Mode = 'JWT', [int]$TimeoutSec = 120, [switch]$SkipCertificateCheck,
          $SamlSession, [string]$Browser, [switch]$CanReauth)
    # 0.10.3: the message names the way out; a cycle whose rows are all SAML asks for no local admin credential.
    if ($Mode -ne 'SAML' -and $null -eq $Credential) { throw "a credential is needed for $Mode authentication on ${BaseUri}: this run holds no UAG local admin credential (pass -Credential or -SecretName)" }
    $auth = [pscustomobject]@{
        BaseUri = $BaseUri; Mode = $Mode; User = $(if ($Credential) { $Credential.UserName } else { 'saml' }); Credential = $Credential
        Headers = @{}; Token = ''; TimeoutSec = $TimeoutSec; SkipCertificateCheck = [bool]$SkipCertificateCheck; Logins = 0
        Saml = $null
    }
    if ($Mode -eq 'Basic') { $auth.Headers = Get-UagBasicHeader -Credential $Credential; return $auth }
    if ($Mode -eq 'SAML') {
        if ($null -eq $SamlSession) { throw "no SAML session for $BaseUri; the browser login happens before the fleet loop" }
        $hdrs = @{}
        foreach ($k in @($SamlSession.Headers.Keys)) { $hdrs[$k] = [string]$SamlSession.Headers[$k] }
        $auth.Headers = $hdrs
        $u = [uri]$BaseUri
        # Session: the shared session object itself (the entry of the context's
        # SamlSessions table), so a re-login writes the renewed cookies back
        # into it and the row's next Open-UagRowAuth starts from them (0.9.0: one browser login per
        # expired session, not one per row function).
        $auth.Saml = @{ HostName = $u.Host; Port = $u.Port; Browser = $Browser; CanReauth = [bool]$CanReauth; Kind = [string]$SamlSession.Kind; Session = $SamlSession }
        $auth.Logins = 1
        return $auth
    }
    Connect-UagAuth -Auth $auth
    return $auth
}

function Connect-UagAuth {
    # JWT login, also the re-login after the admin service (9443) restarts
    # and the token dies with it. For a SAML session the re-login is another
    # browser login (Get-UagSamlSession), allowed in-process only; the
    # renewed headers go into the Auth object AND into the shared session
    # object it was opened from (Auth.Saml.Session), so every later session
    # of the row in this run starts from the fresh cookies.
    param([Parameter(Mandatory)]$Auth)
    if ($Auth.Mode -eq 'SAML') {
        if (-not $Auth.Saml.CanReauth) { throw "the SAML session of $($Auth.BaseUri) expired and a parallel worker cannot open a browser; run again, or with -ThrottleLimit 1 for the browser login in this console" }
        $s = Get-UagSamlSession -HostName $Auth.Saml.HostName -Port $Auth.Saml.Port -Browser $Auth.Saml.Browser -SkipCertificateCheck:$Auth.SkipCertificateCheck
        foreach ($k in @($Auth.Headers.Keys)) { $Auth.Headers.Remove($k) }
        foreach ($k in @($s.Headers.Keys)) { $Auth.Headers[$k] = [string]$s.Headers[$k] }
        $Auth.Saml.Kind = $s.Kind
        $Auth.Logins++
        $shared = if ($Auth.Saml.ContainsKey('Session')) { $Auth.Saml.Session } else { $null }
        if ($null -ne $shared) {
            $sh = $null
            if ($shared -is [System.Collections.IDictionary]) { if ($shared.Contains('Headers')) { $sh = $shared['Headers'] } }
            elseif ($shared.PSObject.Properties['Headers']) { $sh = $shared.Headers }
            if ($sh -is [System.Collections.IDictionary]) {
                foreach ($k in @($sh.Keys)) { $sh.Remove($k) }
                foreach ($k in @($s.Headers.Keys)) { $sh[$k] = [string]$s.Headers[$k] }
            }
            if ($shared -is [System.Collections.IDictionary]) { $shared['Kind'] = $s.Kind }
            elseif ($shared.PSObject.Properties['Kind']) { $shared.Kind = $s.Kind }
        }
        return
    }
    if ($Auth.Mode -ne 'JWT') { return }
    $plain = $Auth.Credential.GetNetworkCredential().Password
    Register-Secret $plain
    $body = @{ username = $Auth.User; password = $plain; refreshTokenExpiryInHours = 3 } | ConvertTo-Json -Compress
    $plain = $null
    $r = $null
    try {
        $r = Invoke-UagRequest -Method POST -Uri "$($Auth.BaseUri)/rest/v1/jwt/login" -Headers @{} -Body $body `
                -TimeoutSec $Auth.TimeoutSec -SkipCertificateCheck:$Auth.SkipCertificateCheck
    } catch {
        $m = $_.Exception.Message
        if ($m -match '^HTTP (401|403)') { throw "login refused for '$($Auth.User)' on $($Auth.BaseUri): wrong password, or the local admin is disabled because admin SAML is on. $m" }
        if ($m -match '^HTTP 404') { throw "no JWT login endpoint on $($Auth.BaseUri) (an older release?); pass -AuthMode Basic. $m" }
        if ($m -match 'REDIRECT:') { throw "the JWT login was redirected: the appliance sends the local admin to its SAML login page, so admin SAML is on: set AuthMode SAML for this row in the workbook. $m" }
        throw
    } finally { $body = $null }
    $obj = $null
    try { $obj = $r.Content | ConvertFrom-Json -Depth 10 } catch { throw "the JWT login answer of $($Auth.BaseUri) is not JSON" }
    $tok = ''
    if ($obj -and $obj.PSObject.Properties['accessToken']) { $tok = [string]$obj.accessToken }
    if (-not $tok) { throw "the JWT login answer of $($Auth.BaseUri) carries no accessToken" }
    Register-Secret $tok
    $Auth.Token = $tok
    $Auth.Headers['Authorization'] = "Bearer $tok"
    $Auth.Logins++
}

function Close-UagAuth {
    # DELETE /rest/v1/jwt/invalidate, best effort; nothing to do for Basic.
    param($Auth)
    if ($null -eq $Auth -or $Auth.Mode -ne 'JWT' -or -not $Auth.Token) { return }
    try {
        $null = Invoke-UagRequest -Method DELETE -Uri "$($Auth.BaseUri)/rest/v1/jwt/invalidate" -Headers $Auth.Headers `
                    -ExpectContentType '' -TimeoutSec 30 -SkipCertificateCheck:$Auth.SkipCertificateCheck
    } catch { $null = $_ }
    $Auth.Token = ''
    $Auth.Headers.Remove('Authorization')
}

function Invoke-UagAuthRequest {
    # Invoke-UagRequest with the appliance's authentication and one re-login
    # on HTTP 401 in JWT mode (a token the admin service lost in a restart;
    # the appliance rejects the request before it reads the body, so the
    # retry sends nothing twice). A SAML session answers 401 or a redirect
    # to its login page when it expired: one browser login in-process, else
    # the error names the way out.
    param([Parameter(Mandatory)]$Auth, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Uri,
          [string]$Body, [string]$Accept = 'application/json', [string]$ExpectContentType = 'application/json', [int]$TimeoutSec = 120)
    $req = @{ Method = $Method; Uri = $Uri; Headers = $Auth.Headers; Accept = $Accept; ExpectContentType = $ExpectContentType
              TimeoutSec = $TimeoutSec; SkipCertificateCheck = $Auth.SkipCertificateCheck }
    if ($PSBoundParameters.ContainsKey('Body')) { $req['Body'] = $Body }
    try { return Invoke-UagRequest @req }
    catch {
        $m = $_.Exception.Message
        if (($Auth.Mode -eq 'JWT' -and $m -match '^HTTP 401') -or ($Auth.Mode -eq 'SAML' -and ($m -match '^HTTP 401' -or $m -match 'REDIRECT:'))) {
            Connect-UagAuth -Auth $Auth
            $req['Headers'] = $Auth.Headers
            return Invoke-UagRequest @req
        }
        throw
    }
}

function Get-UagHttpStatus {
    param($ErrorRecord)
    try {
        $resp = $ErrorRecord.Exception.Response
        if ($null -ne $resp) { return [int]$resp.StatusCode }
    } catch { return $null }
    return $null
}

function Invoke-UagRequest {
    # The one place a REST request leaves the script. Redirects are never
    # followed (-MaximumRedirection 0) and any 3xx is a failure which names
    # the Location; the Content-Type must match -ExpectContentType; the body
    # is returned as text. Throws on every non-2xx. One other request site
    # exists since 0.10.0, under the same locks: Invoke-UagSoapRequest
    # (section P), the vSphere Web Services call of the VM rename, which needs
    # a text/xml body, the answer's Set-Cookie header and the whole fault
    # text, none of which this function carries.
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'PUT', 'POST', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        [string]$Body,
        [string]$Accept = 'application/json',
        [string]$ExpectContentType = 'application/json',
        [int]$TimeoutSec = 120,
        [switch]$SkipCertificateCheck
    )
    $h = @{}
    foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
    $h['Accept'] = $Accept
    $p = @{ Uri = $Uri; Method = $Method; Headers = $h; MaximumRedirection = 0
            TimeoutSec = $TimeoutSec; ErrorAction = 'Stop'; UseBasicParsing = $true }
    if ($PSBoundParameters.ContainsKey('Body') -and $null -ne $Body) {
        $p['Body'] = [Text.Encoding]::UTF8.GetBytes($Body)
        $p['ContentType'] = 'application/json; charset=utf-8'
    }
    if ($SkipCertificateCheck) { $p['SkipCertificateCheck'] = $true }
    $r = $null
    try {
        $r = Invoke-WebRequest @p
    } catch {
        $sc = Get-UagHttpStatus $_
        # A redirect from https to http comes as an error of the cmdlet itself, with no response to
        # read a status or an address from (0.11.22): its error id says what it is.
        $plain = $null -eq $sc -and [string]$_.FullyQualifiedErrorId -match '^(InsecureRedirection|MaximumRedirectExceeded)'
        if ($plain -or ($sc -ge 300 -and $sc -lt 400)) {
            $loc = ''
            try { $loc = [string]$_.Exception.Response.Headers.Location } catch { $loc = '' }
            throw "REDIRECT: $Method $Uri answered $(if ($plain) { 'a redirect to an address without encryption (http)' } else { "HTTP $sc to '$loc'" }). A redirect is never success: the admin SAML login page, a disabled local admin or a wrong port answer this way. Nothing was followed."
        }
        if ($null -ne $sc) {
            $detail = ''
            try { $detail = [string]$_.ErrorDetails.Message } catch { $detail = '' }
            if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) + '...' }
            # A 401 at a session endpoint of vCenter (either API generation) is a
            # refused vCenter login (0.10.0: the placement discovery logs in to
            # vCenter by default); every other 401 is an appliance's.
            $hint = switch ($sc) {
                401 {
                    if ($Uri -match '/(api/session|rest/com/vmware/cis/session)$') { ' (the vCenter login was refused: wrong user name or password)' }
                    else { ' (HTTP Basic refused: wrong password, or the local admin is disabled because admin SAML is enabled on the appliance)' }
                }
                403 { ' (the account lacks the privilege for this call)' }
                default { '' }
            }
            throw "HTTP ${sc}: $Method $Uri failed$hint. $(Protect-Text $detail)".TrimEnd()
        }
        throw "$Method $Uri failed: $(Protect-Text $_.Exception.Message)"
    }
    $code = [int]$r.StatusCode
    if ($code -lt 200 -or $code -ge 300) { throw "HTTP ${code}: $Method $Uri did not answer 2xx." }
    $ct = ''
    try { $ct = [string](@($r.Headers['Content-Type']) -join ';') } catch { $ct = '' }
    if ($ExpectContentType -and -not $ct.Trim().StartsWith($ExpectContentType, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Content-Type '$ct' from $Method $Uri is not '$ExpectContentType'; the body is not what the script asked for (a login page answers text/html)."
    }
    $text = if ($r.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Content) } else { [string]$r.Content }
    $text = $text.TrimStart([char]0xFEFF)
    return [pscustomobject]@{ StatusCode = $code; ContentType = $ct; Content = $text }
}

function Get-UagConnectionHint {
    # A connection failure (no HTTP answer) on the admin port usually means
    # the workbook Fqdn is not the management interface: the REST API on
    # 9443 answers only there (ip1 on two and three NICs, ip0 on one).
    param([string]$Message)
    if ($Message -match '(?i)No such host|Unable to connect|connection refused|actively refused|timed out|timeout|NameResolution|Could not resolve|connection attempt failed|network is unreachable|No route to host') {
        return ' Check the Fqdn column: it must name the MANAGEMENT interface, the NIC answering on 9443 (ip1 on a two- or three-NIC appliance, ip0 on a single NIC), never the Internet-facing name or the back-end address.'
    }
    return ''
}

function Test-UagSettingsStructure {
    # A body is an aggregate only when it parses as a JSON object carrying
    # systemSettings (an object), edgeServiceSettingsList and at least five of
    # the known top-level keys. Returns Ok, Object, Problems.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
    $problems = [System.Collections.Generic.List[string]]::new()
    $obj = $null
    if ([string]::IsNullOrWhiteSpace($Json)) { $problems.Add('the body is empty') }
    else {
        try { $obj = $Json | ConvertFrom-Json -Depth 100 -ErrorAction Stop }
        catch { $problems.Add("the body is not valid JSON: $($_.Exception.Message)") }
    }
    if ($problems.Count -eq 0) {
        if ($null -eq $obj -or $obj -is [System.ValueType] -or $obj -is [string] -or $obj -is [array]) {
            $problems.Add('the JSON is not an object')
        } else {
            $names = @($obj.PSObject.Properties | ForEach-Object { $_.Name })
            $known = @($names | Where-Object { $_ -in $script:UagSettingsTopKeys })
            if ('systemSettings' -notin $names) { $problems.Add('systemSettings is missing') }
            elseif ($null -eq $obj.systemSettings -or $obj.systemSettings -isnot [System.Management.Automation.PSCustomObject]) { $problems.Add('systemSettings is not an object') }
            if ('edgeServiceSettingsList' -notin $names) { $problems.Add('edgeServiceSettingsList is missing') }
            if ($known.Count -lt 5) { $problems.Add("only $($known.Count) of the known aggregate keys are present") }
        }
    }
    return [pscustomobject]@{ Ok = ($problems.Count -eq 0); Object = $obj; Problems = @($problems) }
}

function Get-UagIdentity {
    # uagName, ip0, ip1 and, since 0.11.22, ip2 and the IPv6 addresses of an
    # aggregate: systemSettings.uagName, generalSettings.ip0 to ip2 and
    # v6ip0 to v6ip2 per the OpenAPI document.
    param($Settings)
    $get = {
        param($o, [string]$n)
        if ($null -eq $o) { return '' }
        $p = $o.PSObject.Properties[$n]
        if (-not $p -or $null -eq $p.Value) { return '' }
        return ([string]$p.Value).Trim()
    }
    $sys = $null; $gen = $null
    if ($null -ne $Settings) {
        $sp = $Settings.PSObject.Properties['systemSettings'];  if ($sp) { $sys = $sp.Value }
        $gp = $Settings.PSObject.Properties['generalSettings']; if ($gp) { $gen = $gp.Value }
    }
    return [pscustomobject]@{
        UagName = & $get $sys 'uagName'
        Ip0     = & $get $gen 'ip0'
        Ip1     = & $get $gen 'ip1'
        Ip2     = & $get $gen 'ip2'
        V6Ip0   = & $get $gen 'v6ip0'
        V6Ip1   = & $get $gen 'v6ip1'
        V6Ip2   = & $get $gen 'v6ip2'
    }
}

function ConvertTo-UagAddressKey {
    # An address as the text two addresses are compared by (0.11.22): an IPv6
    # address has many spellings and gets the one .NET writes; anything else
    # stays as it is, without the blanks around it.
    param([AllowEmptyString()][AllowNull()][string]$Address)
    $t = ([string]$Address).Trim()
    $a = $null
    if ($t.Contains(':') -and [System.Net.IPAddress]::TryParse($t, [ref]$a)) { return $a.ToString() }
    return $t
}

function Get-UagSettingsFlag {
    # A nested boolean of the aggregate, e.g. systemSettings.quiesceMode or
    # adminSAMLSettings.enable; $null when the path is absent.
    param($Settings, [Parameter(Mandatory)][string]$Path)
    $cur = $Settings
    foreach ($seg in ($Path -split '\.')) {
        if ($null -eq $cur) { return $null }
        $p = $cur.PSObject.Properties[$seg]
        if (-not $p) { return $null }
        $cur = $p.Value
    }
    if ($null -eq $cur) { return $null }
    if ($cur -is [bool]) { return $cur }
    return (([string]$cur).Trim() -ieq 'true')
}

function ConvertTo-UagFlatMap {
    # path -> value for a parsed JSON object; lists by index. Used to compare
    # a PUT body with the read-back GET.
    param($Object, [string]$Prefix = '', [hashtable]$Map = @{})
    if ($null -eq $Object) { $Map[$Prefix] = '<null>'; return $Map }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        $props = @($Object.PSObject.Properties)
        if ($props.Count -eq 0) { $Map[$Prefix] = '{}'; return $Map }
        foreach ($p in $props) {
            $key = if ($Prefix) { "$Prefix.$($p.Name)" } else { $p.Name }
            $null = ConvertTo-UagFlatMap -Object $p.Value -Prefix $key -Map $Map
        }
        return $Map
    }
    if ($Object -is [array]) {
        if ($Object.Count -eq 0) { $Map[$Prefix] = '[]'; return $Map }
        for ($i = 0; $i -lt $Object.Count; $i++) {
            $null = ConvertTo-UagFlatMap -Object $Object[$i] -Prefix "$Prefix[$i]" -Map $Map
        }
        return $Map
    }
    $Map[$Prefix] = [string]$Object
    return $Map
}

function ConvertTo-UagIdentityPaths {
    # path -> the same path with the items of its lists named by what they are
    # and not by their place (0.11.22): an edge service by identifier and
    # instanceId, another item by name, entityID or spName; an item with none
    # of these keeps its index. For every path ConvertTo-UagFlatMap gives. An
    # import which adds or removes an item moves the ones behind it, and a
    # setting of such an item is looked up in the state before by this path.
    param($Object, [string]$Prefix = '', [string]$IdPrefix = '', [hashtable]$Map = @{})
    if ($Object -is [System.Management.Automation.PSCustomObject] -and @($Object.PSObject.Properties).Count -gt 0) {
        foreach ($p in @($Object.PSObject.Properties)) {
            $null = ConvertTo-UagIdentityPaths -Object $p.Value -Map $Map -Prefix $(if ($Prefix) { "$Prefix.$($p.Name)" } else { $p.Name }) -IdPrefix $(if ($IdPrefix) { "$IdPrefix.$($p.Name)" } else { $p.Name })
        }
        return $Map
    }
    if ($Object -is [array] -and $Object.Count -gt 0) {
        $seen = @{}
        for ($i = 0; $i -lt $Object.Count; $i++) {
            $id = ''
            if ($Object[$i] -is [System.Management.Automation.PSCustomObject]) {
                foreach ($k in 'identifier', 'name', 'entityID', 'spName') {
                    $v = [string](Get-UagProp $Object[$i] $k)
                    if (-not $v) { continue }
                    $id = "$k=$v"
                    if ($k -eq 'identifier') { $id += ",instanceId=$([string](Get-UagProp $Object[$i] 'instanceId'))" }
                    break
                }
            }
            if ($id) { $seen[$id] = 1 + [int]$seen[$id]; if ($seen[$id] -gt 1) { $id += "#$($seen[$id])" } } else { $id = "$i" }
            $null = ConvertTo-UagIdentityPaths -Object $Object[$i] -Map $Map -Prefix "$Prefix[$i]" -IdPrefix "$IdPrefix[$id]"
        }
        return $Map
    }
    $Map[$Prefix] = $IdPrefix
    return $Map
}

# Paths the appliance rewrites on every save (status flags, warnings, computed
# host headers); they never count as a difference.
$script:UagCompareIgnore = @(
    'hasErrorHappened', 'systemSettings.warnMessages', 'systemSettings.adminCertRolledBack',
    'systemSettings.autoAllowedHostHeaderValues', 'systemSettings.forcedRestart',
    'systemSettings.hostClockSyncSupported', 'systemSettings.samlCertRolloverSupported',
    'systemSettings.samlEncryptionCertRolloverSupported'
)

function Compare-UagSettings {
    # Differences between two aggregates as 'path: sent -> stored' lines, the
    # ignore list applied. An empty list means the read-back equals the body.
    # 0.10.1: the value of a path whose last name is one of
    # $script:UagSecretKeys is shown as Format-UagSecretValue gives it, on
    # both sides; the comparison itself still reads the real values. A file
    # of -JsonFolder can carry a secret in clear (an export of another tool),
    # and the line goes to the console and to <Name>.diff.txt.
    param($Sent, $Stored)
    $a = ConvertTo-UagFlatMap -Object $Sent -Map @{}
    $b = ConvertTo-UagFlatMap -Object $Stored -Map @{}
    $diff = [System.Collections.Generic.List[string]]::new()
    $keys = @($a.Keys) + @($b.Keys) | Sort-Object -Unique
    foreach ($k in $keys) {
        $skip = $false
        foreach ($ig in $script:UagCompareIgnore) { if ($k -eq $ig -or $k.StartsWith("$ig.") -or $k.StartsWith("$ig[")) { $skip = $true; break } }
        if ($skip) { continue }
        $va = if ($a.ContainsKey($k)) { $a[$k] } else { '<absent>' }
        $vb = if ($b.ContainsKey($k)) { $b[$k] } else { '<absent>' }
        if ($va -cne $vb) {
            $leaf = ($k -replace '(\[\d+\])+$', '')
            $leaf = $leaf.Substring($leaf.LastIndexOf('.') + 1)
            if ($leaf -in $script:UagSecretKeys) { $va = Format-UagSecretValue $va; $vb = Format-UagSecretValue $vb }
            $diff.Add("${k}: $(Protect-Text $va) -> $(Protect-Text $vb)")
        }
    }
    return @($diff)
}

function Format-UagSecretValue {
    # How a secret value reads in a difference line (0.10.1): the
    # appliance's mask '*****', an empty value, '<absent>' and '<null>' as
    # they are (they tell a kept secret from a lost one); any other value
    # as '[secret]'.
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ($null -eq $Value -or $Value -in @('', '*****', '<absent>', '<null>', '[REDACTED]')) { return [string]$Value }
    return '[secret]'
}

function Protect-UagUrlValue {
    # A value of a settings file for -Redact (0.11.22): the user name and the
    # password every locator in it carries before its host read ***
    # (Hide-UagUrlUserInfo). Any other value comes back as it is.
    param($Value)
    if ($Value -isnot [string] -or -not $Value.Contains('://')) { return $Value }
    return (Hide-UagUrlUserInfo -Text $Value -Value)
}

function Add-UagRedactMark {
    # The mark of a JSON file written with -Redact (0.11.22): the key
    # redactedExport at its top level, which no appliance knows. An appliance
    # with no secret in its aggregate gave a file nothing told from a complete
    # one, while the other files of its export were redacted.
    # Test-UagRedactedValues finds the mark.
    param([Parameter(Mandatory)]$Object)
    $Object | Add-Member -NotePropertyName 'redactedExport' -NotePropertyValue '[REDACTED]' -Force
}

function Protect-UagSettings {
    # -Redact: replace the value of every key in UagSecretKeys,
    # at any depth, with [REDACTED]; nothing else changes. Returns the count.
    # 0.11.22: a listed key can hold an object or a list instead of a text
    # (ws1IntelligenceCredentials does); every value below it which is not empty
    # is replaced then, whatever its own key is called (-Below, the call for
    # the inside of such a key). In every other value the user information of
    # a locator is hidden (Protect-UagUrlValue), and counted.
    param($Object, [switch]$Below)
    $count = 0
    if ($null -eq $Object) { return 0 }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in @($Object.PSObject.Properties)) {
            $listed = [bool]($Below -or $p.Name -in $script:UagSecretKeys)
            if ($p.Value -is [System.Management.Automation.PSCustomObject] -or $p.Value -is [array]) {
                $count += Protect-UagSettings -Object $p.Value -Below:$listed
            } elseif ($listed) { if ($null -ne $p.Value -and [string]$p.Value -ne '') { $p.Value = '[REDACTED]'; $count++ } }
            else { $u = Protect-UagUrlValue $p.Value; if ($u -cne $p.Value) { $p.Value = $u; $count++ } }
        }
        return $count
    }
    if ($Object -is [array]) {
        for ($i = 0; $i -lt $Object.Count; $i++) {
            $item = $Object[$i]
            if ($item -is [System.Management.Automation.PSCustomObject] -or $item -is [array]) { $count += Protect-UagSettings -Object $item -Below:$Below }
            elseif ($Below) { if ($null -ne $item -and [string]$item -ne '') { $Object[$i] = '[REDACTED]'; $count++ } }
            else { $u = Protect-UagUrlValue $item; if ($u -cne $item) { $Object[$i] = $u; $count++ } }
        }
    }
    return $count
}

function Test-UagRedactedValues {
    # The import refuses a file whose secret keys carry [REDACTED]
    # as a value (a structural check, not a text search); returns the paths.
    # 0.11.22: inside a secret key which holds an object or a list every such
    # value counts (-Below), as Protect-UagSettings replaces every one there;
    # the mark of the file itself (Add-UagRedactMark) and a locator whose user
    # information reads *** count as well.
    param($Object, [string]$Prefix = '', [switch]$Below)
    $hits = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Object) { return @() }
    $urlHit = { param($v) return ($v -is [string] -and $v.Contains('://***@')) }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in @($Object.PSObject.Properties)) {
            $key = if ($Prefix) { "$Prefix.$($p.Name)" } else { $p.Name }
            $listed = [bool]($Below -or $p.Name -in $script:UagSecretKeys -or $key -ceq 'redactedExport')
            if ($listed -and ([string]$p.Value) -eq '[REDACTED]') { $hits.Add($key); continue }
            if (& $urlHit $p.Value) { $hits.Add("$key (the user information of a URL)"); continue }
            foreach ($h in (Test-UagRedactedValues -Object $p.Value -Prefix $key -Below:$listed)) { $hits.Add($h) }
        }
    } elseif ($Object -is [array]) {
        for ($i = 0; $i -lt $Object.Count; $i++) {
            if ($Below -and ([string]$Object[$i]) -eq '[REDACTED]') { $hits.Add("$Prefix[$i]"); continue }
            if (& $urlHit $Object[$i]) { $hits.Add("$Prefix[$i] (the user information of a URL)"); continue }
            foreach ($h in (Test-UagRedactedValues -Object $Object[$i] -Prefix "$Prefix[$i]" -Below:$Below)) { $hits.Add($h) }
        }
    }
    return @($hits)
}

function ConvertFrom-UagStats {
    # /rest/v1/monitor/stats is XML rooted at accessPointStatusAndStats
    # (2609 guide, "Generic Status and Stats"). Each edge service node carries
    # edgeServiceStatus/status (RUNNING when up; the sibling elements are not
    # the status). Returns Version, Services (Node, Status) and Root; throws
    # when the body is not the stats document.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Xml)
    $doc = $null
    try { $doc = [xml]$Xml } catch { throw "the stats body is not XML: $($_.Exception.Message)" }
    $root = $doc.DocumentElement
    if ($null -eq $root -or $root.LocalName -ne 'accessPointStatusAndStats') {
        throw "the stats body is not accessPointStatusAndStats (root: '$(if ($root) { $root.LocalName } else { 'none' })')"
    }
    $version = ''
    $v = $root.SelectSingleNode('uagVersion'); if ($v) { $version = [string]$v.InnerText.Trim() }
    $services = [System.Collections.Generic.List[object]]::new()
    foreach ($st in @($root.SelectNodes('.//edgeServiceStatus'))) {
        $s = $st.SelectSingleNode('status')
        $services.Add([pscustomobject]@{
            Node   = $st.ParentNode.LocalName
            Status = if ($s) { [string]$s.InnerText.Trim() } else { '' }
        })
    }
    return [pscustomobject]@{ Version = $version; Services = @($services); Root = $root }
}
