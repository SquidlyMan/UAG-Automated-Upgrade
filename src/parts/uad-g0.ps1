
# =============================================================================
#  SECTION G (groundwork) - the key tables first, then the reading and the
#  checks of an INI, the password policy, the vCenter client, the uagdeploy
#  child and its verdict
# =============================================================================

$script:UagBooleanKeys = @('sshEnabled', 'sshPasswordAccessEnabled', 'sshKeyAccessEnabled', 'tlsPortSharingEnabled', 'dsComplianceOS')

function ConvertTo-UagIpMode {
    # The address mode of a network interface in the words of the deployment
    # package (0.11.22), from any spelling this script meets: the package's own
    # (STATICV4+DHCPV6, in any letter case), the REST API's
    # (STATICV4_DHCPV6) and the API's display words for a plain static address
    # (IPv4, IPv6). '' for a blank value and for one with no known word. Pure;
    # it runs in the workers of an export and of a verification.
    param([AllowNull()][AllowEmptyString()][string]$Value)
    $v = ([string]$Value).Trim().ToUpperInvariant().Replace('_', '+')
    if ($v -ceq 'IPV4') { return 'STATICV4' }
    if ($v -ceq 'IPV6') { return 'STATICV6' }
    if ($v -cin @('DHCPV4', 'DHCPV4+DHCPV6', 'DHCPV4+AUTOV6', 'DHCPV4+STATICV6', 'DHCPV6', 'AUTOV6', 'STATICV6',
                  'STATICV4', 'STATICV4+DHCPV6', 'STATICV4+AUTOV6', 'STATICV4+STATICV6')) { return $v }
    return ''
}

function Get-UagIniNetworkProblems {
    # What stops the deployment package at the network keys of an INI, for the
    # interfaces its deploymentOption has (0.11.22), as it reads them before
    # OVF Tool starts: an ipMode<N> it does not know, an address without its
    # netmask<N> or v6ipprefix<N> (whatever the mode), and a mode with a static
    # address without ip<N> or v6ip<N>. The
    # child had stopped there after a plan shown as valid, in a replacement in
    # place with the old appliance already shut down. A blank ipMode<N> is no
    # error: the package derives it from the addresses. Returns the texts.
    param([Parameter(Mandatory)]$Ini)
    $general = @{}
    foreach ($k in @('deploymentOption') + @(foreach ($n in 0, 1, 2) { "ipMode$n", "ip$n", "netmask$n", "v6ip$n", "v6ipprefix$n", "ipv6prefix$n" })) {
        $general[$k] = ([string](Get-UagSectionValue -Ini $Ini -Section 'General' -Key $k)).Trim()
    }
    $opt = $general['deploymentOption'].ToLowerInvariant()
    $last = if ($opt -like 'threenic*') { 2 } elseif ($opt -like 'twonic*') { 1 } else { 0 }
    foreach ($n in 0..$last) {
        $mode = $general["ipMode$n"]; $v4 = $general["ip$n"]; $v6 = $general["v6ip$n"]
        $word = ConvertTo-UagIpMode -Value $mode
        if ($mode -and $word -ine $mode) {
            "[General] ipMode$n '$mode' is no address mode the deployment package knows (it stops, or hands the unknown word to OVF Tool): use $(if ($word) { $word } else { 'STATICV4, DHCPV4, STATICV6, DHCPV6, AUTOV6, or an IPv4 and an IPv6 mode joined by + (STATICV4+STATICV6)' })$(if ($word) { '. An INI exported by a version before 0.11.22 holds the word of the REST API here' }). Export the appliance again, or set the key in the INI or in a workbook column '[General] ipMode$n'"
        }
        if ($v4 -and -not $general["netmask$n"]) {
            "[General] ip$n is set and netmask$n is missing; the deployment package stops there: set netmask$n in the INI or in a workbook column '[General] netmask$n'"
        }
        if ($word -in @('STATICV4', 'STATICV4+DHCPV6', 'STATICV4+AUTOV6', 'STATICV4+STATICV6') -and -not $v4) {
            "[General] ipMode$n '$mode' needs the IPv4 address ip$n (with netmask$n); the deployment package stops without it"
        }
        if ($v6 -and -not ($general["v6ipprefix$n"])) {
            $api = [bool]($general["ipv6prefix$n"])
            "[General] v6ip$n is set and v6ipprefix$n is missing; the deployment package stops there$(if ($api) { ". The INI holds the prefix under ipv6prefix$n, the name of the REST API: an INI exported by a version before 0.11.22. Export the appliance again, or set" } else { ': set' }) v6ipprefix$n in the INI or in a workbook column '[General] v6ipprefix$n'"
        }
        if ($word -in @('STATICV6', 'DHCPV4+STATICV6', 'STATICV4+STATICV6') -and -not $v6) {
            "[General] ipMode$n '$mode' needs the IPv6 address v6ip$n (with v6ipprefix$n); the deployment package stops without it"
        }
    }
}

# 0.10.1: the characters refused in a [General] name (Test-UagIniPlan): the
# ASCII quotes, the typographic quotes (U+2018 to U+201F, the primes U+2032
# and U+2033, the guillemets), the backtick, the dollar sign and every
# control character.
$script:UagVmNameRefused = '[\p{Cc}''"`$\u2018-\u201F\u2032\u2033\u00AB\u00BB\u2039\u203A]'

# INI keys the module reads as a file path (uagdeploy.psm1 26.09; the line
# numbers are where each key is opened). Numbered keys match as <key><n>.
$script:UagFileKeys = @{
    'pemCerts'                 = 'PEM certificate chain (SSLcert, SSLcertAdmin, SSLcertN, JWT, SAMLIdentityProviderMetadata, CertificateAuth; psm1 1260, 1518, 1683, 3223)'
    'pemPrivKey'               = 'PEM private key (psm1 1260, 1530, 1695)'
    'pfxCerts'                 = 'PFX file (SSLcert, JWT, SEG; psm1 1260, 1683, 2019)'
    'proxyBlastPemCert'        = 'Horizon Blast proxy certificate (psm1 2244)'
    'proxyTunnelPemCert'       = 'Horizon Tunnel proxy certificate (psm1 2342)'
    'metadataXmlFile'          = 'IdP metadata XML (IDPExternalMetadataN; psm1 4784)'
    'serverConfigFile'         = 'RSA SecurID sdconf.rec (psm1 3401)'
    'policiesFile'             = 'EIC policies file (psm1 5376)'
    'encodedCredentialsFile'   = 'Workspace ONE Intelligence credentials (psm1 5628)'
    'keyTab'                   = 'Kerberos keytab (KerberosKeyTabSettingsN; psm1 4663)'
    'wazuhAgentCertificate'    = 'Wazuh agent certificate (psm1 5505)'
    'wazuhAgentKey'            = 'Wazuh agent key (psm1 5505)'
    'wazuhServerCACertificate' = 'Wazuh server CA certificate (psm1 5541)'
}
$script:UagNumberedFileKeys = @{
    'trustedCert'       = 'trusted certificate (psm1 841, GetTrustedCertificates)'
    'publicKey'         = 'JWT public key (psm1 1112)'
    'encryptionPublicKey' = 'JWT encryption public key (psm1 1318)'
    'sshPublicKey'      = 'SSH public key (psm1 4325)'
    'ocspSigningCert'   = 'OCSP signing certificate (psm1 6955)'
    'metadataXml'       = 'SP metadata XML (SAMLServiceProviderMetadata; psm1 1446)'
    'oidcTrustedCertificates' = 'OIDC trusted certificate (psm1 4112)'
}

function Get-UagSamlMetadataDescriptors {
    # The SSO descriptors of a SAML metadata file ('SPSSODescriptor',
    # 'IDPSSODescriptor', both or none), read with DTDs prohibited and no
    # resolver; one 'unreadable: <why>' entry when the file is not XML.
    param([Parameter(Mandatory)][string]$Path)
    $found = [System.Collections.Generic.List[string]]::new()
    try {
        $settings = [System.Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver = $null
        $reader = [System.Xml.XmlReader]::Create($Path, $settings)
        try {
            while ($reader.Read()) {
                if ($reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and $reader.LocalName -in @('SPSSODescriptor', 'IDPSSODescriptor') -and -not $found.Contains($reader.LocalName)) { $found.Add($reader.LocalName) }
            }
        } finally { $reader.Dispose() }
    } catch { return @("unreadable: $($_.Exception.Message)") }
    return @($found)
}

function Test-UagIniCredentialKey {
    # $true for an INI key whose value is a credential: its name ends in
    # password, secret, passphrase or pwd (but for 'target', judged on its
    # own, the policy and expiration keys and sshPasswordAccessEnabled), or
    # it is one of the keys the module reads as a secret under another name
    # ($script:UagIniSecretKeys: accessKey of [SecurIDAuth], communityName).
    # The lint warns about such a value in the administrator's INI; the
    # preparation refuses to copy one into a prepared INI (0.10.0).
    param([AllowEmptyString()][string]$Key)
    # 0.10.7: a numbered key reads the same (sharedSecret_2 of [RADIUSAuth]).
    if ($Key -in $script:UagIniSecretKeys) { return $true }
    return [bool]($Key -ne 'target' -and $Key -match '(?i)(password|secret|passphrase|pwd)(_\d+)?$' -and $Key -notmatch '(?i)policy|expirationdays' -and $Key -ne 'sshPasswordAccessEnabled')
}

function Test-UagIniMask {
    # $true for a value of asterisks only: the mask the appliance and an
    # Admin UI export write in place of a stored secret ('*****'), never a
    # secret itself (0.10.7; Register-Secret reads such a value the same
    # way). The lint says nothing about a mask in a line the module never
    # reads, and the preparation copies it.
    param([AllowEmptyString()][string]$Value)
    $v = ([string]$Value).Trim()
    return [bool]($v.Length -gt 0 -and $v.Trim('*').Length -eq 0)
}

function Test-UagIniSecretRead {
    # $true for a credential-like key the stock module reads from the INI
    # and sends to the appliance as written ($script:UagIniReadSecrets, by
    # section; names without regard to letter case, as the module reads).
    param([AllowEmptyString()][string]$Section, [AllowEmptyString()][string]$Key)
    foreach ($s in @($script:UagIniReadSecrets.Keys)) {
        if ([string]$s -ieq $Section -and (@($script:UagIniReadSecrets[$s]) -icontains $Key)) { return $true }
    }
    return $false
}

function Test-UagIniCredentialUnread {
    # $true for a credential-like key the stock module never reads from an
    # INI ($script:UagIniUnreadCredentialKeys): its value comes from a
    # parameter or from a question in the child.
    param([AllowEmptyString()][string]$Key)
    return [bool](@($script:UagIniUnreadCredentialKeys) -icontains $Key)
}

# 0.10.1: the user information of a
# vi:// target, as the lint reads it: everything up to the '@' in front of
# the host (a password holding '/', '@', '#' or a blank is seen whole; an
# '@' in the path behind the host is no user information).
$script:UagTargetUserInfoRegex = '^vi://(?<ui>.*?)@[^@/\s]+(?:/|$)'

function Register-UagTargetSecret {
    # The vCenter password inside target= registered as a secret, as written
    # and percent-decoded (0.10.1): the user
    # information of $script:UagTargetUserInfoRegex, split at its first ':'.
    # The shared reader of a locator (Register-UagUrlSecret) runs to the last
    # '@' of the value, so for 'vi://u:pw@host/DC/vm/f@1' it had registered
    # 'pw@host/DC/vm/f' and left the password itself in clear. A value which
    # is no vi:// locator goes to the shared reader. Nothing for a target
    # without a password.
    param([AllowNull()][AllowEmptyString()][string]$Target)
    $t = ([string]$Target).Trim().Trim('"').Trim("'")
    if ($t -notmatch '^vi://') { Register-UagUrlSecret -Url $t; return }
    $m = [regex]::Match($t, $script:UagTargetUserInfoRegex, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $m.Success) { return }
    $ui = [string]$m.Groups['ui'].Value
    $colon = $ui.IndexOf(':')
    if ($colon -lt 0) { return }
    $pw = $ui.Substring($colon + 1)
    Register-Secret $pw
    try { Register-Secret ([uri]::UnescapeDataString($pw)) } catch { $null = $_ }
}

function Test-UagIniSectionNameShown {
    # $true for a section name a lint message may repeat (0.10.1): the shape of the module's own section names, letters
    # with an optional number behind them (General, SSLCertAdmin,
    # IDPExternalMetadata1). Any other text between brackets may be a value
    # typed on a line of its own, and only its line number is named.
    param([AllowEmptyString()][string]$Name)
    return [bool]($Name -cmatch '^[A-Za-z]+[0-9]*$')
}

function Get-UagIniLint {
    # Line-by-line check of an INI against the module's reader. Returns Errors, Warnings and the parsed hashtable (null when
    # the module's reader would fail on the file).
    # 0.10.1: -Text lints a text in memory (a prepared INI of a dry run: no
    # temporary copy, which could hold the INI's own secrets, is written),
    # read with the module's reader on lines (ConvertFrom-UagIniLines). No
    # message quotes a value or a whole line: a line may hold a password, so
    # a message names the line number and the key alone. Every value of a
    # credential-like key (Test-UagIniCredentialKey), and the password inside
    # target= (with or without -AllowPasswordInTarget), is registered as a
    # secret here, so Protect-Text masks it wherever it travels later (the
    # child's transcript and console, the logs).
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param([Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
          [Parameter(Mandatory, ParameterSetName = 'Text')][AllowEmptyString()][string]$Text,
          [switch]$AllowPasswordInTarget)
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    $emptyKeys = [System.Collections.Generic.List[string]]::new()   # key=<nothing> lines, one warning for all (0.7.2)
    $notUtf8 = [System.Collections.Generic.List[int]]::new()        # lines holding U+FFFD, one warning for all (0.10.0)
    if ($PSCmdlet.ParameterSetName -eq 'Text') {
        # The lines as Get-Content gives them from a file: split on CR LF, LF
        # or CR, no line end kept, no empty line behind a final line end, the
        # byte order mark taken off.
        $t = ([string]$Text).TrimStart([char]0xFEFF)
        $lines = @(if ($t.Length -gt 0) { [regex]::Split(($t -replace '(?:\r\n|\n|\r)\z', ''), '\r\n|\n|\r') })
    } else { $lines = @(Get-Content -LiteralPath $Path) }
    $section = $null
    $seenHeaders = @{}
    $n = 0
    $fatal = $false
    foreach ($raw in $lines) {
        $n++
        if ($raw -match '^\s*#') { continue }
        if ($raw.IndexOf([char]0xFFFD) -ge 0) { $notUtf8.Add($n) }
        if ($raw -match '^\[(.+)\]$') {
            $section = $Matches[1]
            if ($seenHeaders.ContainsKey($section)) {
                # 0.10.1: the name is repeated only when it has the shape of a section name.
                $what = if (Test-UagIniSectionNameShown -Name $section) { "section [$section]" } else { 'a section header (the name is not repeated here)' }
                $errors.Add("line ${n}: $what appears again (first at line $($seenHeaders[$section])); the module resets the section and loses the earlier keys")
            } else { $seenHeaders[$section] = $n }
            continue
        }
        if ($raw -match '^\s*\[.*\]\s*$') {
            # 0.10.1: the line is not repeated.
            $errors.Add("line ${n}: the section header has surrounding whitespace (the line is not repeated here); the module does not recognize it, so the keys below land in the previous section or make the module fail")
            continue
        }
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        if ($raw -notmatch '=') {
            # 0.10.1: the line is not repeated (it may be a password typed on a line of its own).
            $warns.Add("line ${n} has no '=' and is ignored by the module (the line is not repeated here)")
            continue
        }
        $pre = $raw.Substring(0, $raw.IndexOf('='))
        # 0.10.1: a credential-like value is registered as a secret whatever
        # the module makes of the line ('key = value', ';key=value').
        $preKey = ($pre.Trim() -replace '^;+\s*', '')
        $after = $raw.Substring($raw.IndexOf('=') + 1).Trim()
        if ($after -and (Test-UagIniCredentialKey -Key $preKey)) { Register-Secret $after }
        if ($preKey -eq 'target') { Register-UagTargetSecret -Target $after }
        if ($raw -notmatch '([A-Za-z0-9#_-]+)=(.+)') {
            if ($raw -match '^\s*([A-Za-z0-9#_-]+)\s*=\s*$') { $emptyKeys.Add("$($Matches[1]) (line $n)") }
            else { $errors.Add("line ${n}: the key '$($pre.Trim())' is skipped by the module's reader: its key=value match (uagdeploy.psm1 ImportIni) allows no space before '=', so the deploy succeeds without this key. Remove the space before '=' (a space after it is fine). The value is not repeated here.") }
            continue
        }
        $mk = $Matches[1]; $mv = $Matches[2].Trim()
        if ($mv -and (Test-UagIniCredentialKey -Key $mk)) { Register-Secret $mv }
        if ($mk -eq 'target') { Register-UagTargetSecret -Target $mv }
        if ($null -eq $section) {
            $errors.Add("line ${n}: key '$mk' before any [Section] header; the module fails on this file (Index operation failed)")
            $fatal = $true
            continue
        }
        if ($pre.Trim() -ne $mk) {
            if ($raw -match '^\s*;') { $errors.Add("line ${n}: ';' is not a comment for uagdeploy; the module reads this line as '$mk=...' (use '#' for comments)") }
            else { $errors.Add("line ${n}: the module reads this line as the key '$mk' (the text before '=' is '$($pre.Trim())'; the value is not repeated here)") }
            continue
        }
        # Value checks
        if ($mv -match '^".*"$') {
            # 0.11.1: the release notes of 26.09.1 list this defect as resolved (UAG-14474). Where the fix
            # sits (the Admin UI export, the module or the first boot) is not known here, and no
            # deployment with quotes has been proven, so the refusal stays for every release.
            $errors.Add("line ${n}: [$section] $mk is wrapped in double quotes; the 26.09 module keeps them and the appliance discards the whole settings file at first boot (UAG-14474 in the release notes of Omnissa, listed as resolved in 26.09.1, not proven with this script yet). Remove the quotes.")
        }
        if ($mv -match ' #') { $warns.Add("line ${n}: [$section] $mk contains ' #'; both readers keep it as part of the value (no inline comments)") }
        if ($section -eq 'General' -and $mk -in $script:UagBooleanKeys -and $mv -notin @('true', 'false')) {
            $errors.Add("line ${n}: [General] $mk='$mv' is not true or false; uagdeploy.ps1 26.09 stops on it")
        }
        if ($section -eq 'General' -and $mk -eq 'quiesceMode' -and $mv -ieq 'true') {
            $warns.Add("line ${n}: quiesceMode=true: the 26.09 package honors it and the appliance boots quiesced; un-quiesce it after verification")
        } elseif ($section -eq 'General' -and $mk -eq 'quiesceMode' -and $mv -and $mv -ine 'false') {
            # 0.11.22: the module sends the key for the value true alone (any letter case) and says nothing about another one.
            $warns.Add("line ${n}: quiesceMode '$mv' is not true or false; the 26.09 package honors true alone, so the new appliance boots in service. Write quiesceMode=true to have it boot quiesced")
        }
        if ($section -eq 'General' -and $mk -eq 'target') {
            if ($mv -match '(?i):PASSWORD/?@') {
                $errors.Add("line ${n}: target= carries the PASSWORD placeholder; remove ':PASSWORD' entirely (vi://user@host/...): the script takes the vCenter password once per run and hands it to ovftool at launch")
            } elseif ($mv -match $script:UagTargetUserInfoRegex -and ([string]$Matches['ui']).Contains(':')) {
                # 0.10.1: the user information runs up to the '@' in front of
                # the host, so a password holding '/', '@' or '#' is seen too; a ':' in it is a password.
                # 0.10.1: a blank inside the password is seen too.
                $m = "line ${n}: target= carries a vCenter password inside the INI, a secret at rest in a plain file. Remove it (vi://user@host/...): the script takes the password once per run and hands it to ovftool at launch"
                if ($AllowPasswordInTarget) { $warns.Add("$m (-AllowPasswordInTarget given)") } else { $errors.Add("$m, or pass -AllowPasswordInTarget") }
            }
        }
        if ($section -eq 'General' -and $mk -eq 'source' -and (Test-UagUrlUserInfo -Text $mv)) {
            # 0.10.0: a password inside the URL of the OVA. The value is never printed
            # (every line and record naming a source hides the user information), and
            # the password is registered so the child's transcript is scrubbed of it.
            Register-UagUrlSecret -Url $mv
            $warns.Add("line ${n}: [General] source is a URL with a user name or a password before its host (hidden), a secret at rest in a plain file. This script hides it in its own lines and files; uagdeploy.ps1 hands the whole URL to OVF Tool. Prefer a URL without one, or a local file (-OvaPath sets one for every row)")
        }
        if ((Test-UagIniCredentialKey -Key $mk) -and $mv) {
            if (Test-UagIniMask -Value $mv) {
                # 0.10.7: asterisks are the mask of an
                # export, no secret. Nothing is said where the module never reads the line
                # (apiServerPassword=***** of every Admin UI export had drawn a false alarm);
                # where it does read the line, the mask would reach the appliance as the value.
                if (Test-UagIniSecretRead -Section $section -Key $mk) {
                    $warns.Add("line ${n}: [$section] $mk holds asterisks, the mask an export writes in place of a stored secret: the module sends them to the appliance as the value, so this setting does not work on the new appliance until the real value is entered (in the Admin UI after the deployment, or in this line before it)")
                } elseif ($mk -ieq 'communityName') {
                    $warns.Add("line ${n}: [$section] $mk holds asterisks, the mask of an export and no community name: the 26.09 package asks for the name in the child and does not read this line; a package which reads it would set the asterisks")
                }
            } else {
                $hint = if ($mk -in $script:UagIniSecretKeys) { 'a secret at rest in a plain file; rotate it if this file was shared' }
                        elseif (Test-UagIniCredentialUnread -Key $mk) { "the module does not read this line (the value comes from its own question or from the -aw*Pwd parameters): remove the value from the file, and rotate it if this file was shared; a prepared INI leaves the line empty" }
                        else { "prefer the module's prompts or the -aw*Pwd parameters, and rotate it if this file was shared" }
                $warns.Add("line ${n}: [$section] $mk holds a credential-like value (hidden); $hint")
            }
        }
    }
    if ($emptyKeys.Count -gt 0) { $warns.Add("$($emptyKeys.Count) key(s) with an empty value, dropped by the module (harmless; an Admin UI export writes them): $($emptyKeys -join ', ')") }
    if ($notUtf8.Count -gt 0) {
        # 0.10.0: a file saved in a legacy code page. PowerShell 7 decodes a file
        # without a byte order mark as UTF-8, here and in the module's reader
        # (switch -file), so each byte which is no UTF-8 text reads as U+FFFD.
        $warns.Add("line $(if ($notUtf8.Count -eq 1) { "$($notUtf8[0]) holds" } else { "$(@($notUtf8 | Select-Object -First 10) -join ', ')$(if ($notUtf8.Count -gt 10) { ' and more' }) hold" }) the replacement character U+FFFD: the file is not UTF-8 text there (saved in another encoding, such as Windows-1252). The module reads the file as UTF-8 too, so the value reaches the appliance with this character in place of the letter. Save the INI as UTF-8")
    }
    $ini = $null
    if (-not $fatal) {
        try {
            if ($PSCmdlet.ParameterSetName -eq 'Text') { $ini = ConvertFrom-UagIniLines -Lines ([string[]]$lines) }
            else { $ini = ConvertFrom-UagDeployIni -file $Path }
        } catch { $errors.Add("the module's reader fails on this file: $(Protect-Text $_.Exception.Message)") }
    }
    return [pscustomobject]@{ Errors = @($errors); Warnings = @($warns); Ini = $ini }
}

function Get-UagTargetInfo {
    # vi://user[:password]@host[:port]/path -> User, HasPassword, HostName,
    # Port, Path, RawAt. The user name is everything up to the LAST '@' of the
    # authority (a vSphere SSO user carries '@'; ovftool expects it as %40).
    param([string]$Target)
    if ($Target -notmatch '^vi://(?<auth>[^/]*)(?<path>/.*)?$') { return $null }
    $auth = $Matches['auth']; $path = $Matches['path']
    $user = $null; $pass = $null; $hostPort = $auth
    $at = $auth.LastIndexOf('@')
    if ($at -ge 0) {
        $userInfo = $auth.Substring(0, $at); $hostPort = $auth.Substring($at + 1)
        $colon = $userInfo.IndexOf(':')
        if ($colon -ge 0) { $user = $userInfo.Substring(0, $colon); $pass = $userInfo.Substring($colon + 1) } else { $user = $userInfo }
    }
    if ([string]::IsNullOrWhiteSpace($hostPort)) { return $null }
    $port = 443; $hostName = $hostPort
    if ($hostPort -match '^(?<h>[^:]+):(?<p>\d+)$') { $hostName = $Matches['h']; $port = [int]$Matches['p'] }
    elseif ($hostPort -match ':') { return $null }
    return [pscustomobject]@{
        User = $user; HasPassword = [bool]$pass; HostName = $hostName; Port = $port; Path = $path
        RawAt = [bool]($user -and $user.Contains('@'))
    }
}

function Get-UagWorkbookAddressWarning {
    # The workbook Fqdn (when it is an address) must be the management
    # interface: ip1 on twonic and threenic, ip0 on onenic (2609 guide: the
    # REST API on 9443 answers only on the management network). Returns a
    # warning text, or $null when the address is right or Fqdn is a name.
    param([string]$Fqdn, $Plan)
    if ($Fqdn -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $null }
    $opt = ([string]$Plan.Option).ToLowerInvariant()
    $multi = $opt -like 'twonic*' -or $opt -like 'threenic*'
    $expected = if ($multi) { $Plan.Ip1 } else { $Plan.Ip0 }
    $expKey = if ($multi) { 'ip1' } else { 'ip0' }
    if ($expected -and $Fqdn -eq $expected) { return $null }
    $where = if ($multi) { 'the management NIC (eth1)' } else { 'eth0, the only NIC' }
    if ($multi -and $Plan.Ip0 -and $Fqdn -eq $Plan.Ip0) { return "workbook Fqdn '$Fqdn' is the Internet-facing address (ip0); the admin API on 9443 answers on $where, $expKey=$expected" }
    if ($multi -and $Plan.Ip2 -and $Fqdn -eq $Plan.Ip2) { return "workbook Fqdn '$Fqdn' is the back-end address (ip2); the admin API on 9443 answers on $where, $expKey=$expected" }
    $ips = @($Plan.Ip0, $Plan.Ip1, $Plan.Ip2 | Where-Object { $_ })
    if ($ips.Count -eq 0) { return $null }
    return "workbook Fqdn '$Fqdn' is not one of the INI addresses ($($ips -join ', ')); the admin API on 9443 answers on $where, $expKey=$(if ($expected) { $expected } else { 'missing' })"
}

function Test-UagIniPlan {
    # Semantic checks on the parsed INI. Returns the
    # plan row with Errors, Warnings, Prompts and the UEM section kinds.
    param([Parameter(Mandatory)]$Ini, [string]$Label, [string]$DeployDir, [string]$PackageRelease, [string]$Path)
    $errors = [System.Collections.Generic.List[string]]::new()
    $warns  = [System.Collections.Generic.List[string]]::new()
    $prompts = [System.Collections.Generic.List[string]]::new()
    $uemKinds = [System.Collections.Generic.List[string]]::new()
    $g = {
        param([string]$s, [string]$k)
        Get-UagSectionValue -Ini $Ini -Section $s -Key $k
    }
    if (-not $Ini.ContainsKey('General')) { $errors.Add('no [General] section; uagdeploy.ps1 needs name, source, target and ds there') }
    $name = & $g 'General' 'name'; $source = & $g 'General' 'source'; $target = & $g 'General' 'target'; $ds = & $g 'General' 'ds'
    foreach ($k in 'name', 'source', 'target') { if (-not (& $g 'General' $k)) { $errors.Add("[General] $k is missing") } }
    if (-not $ds) { $errors.Add('[General] ds is missing (uagdeploy.ps1 exits without it)') }
    if ($name.Length -gt 32) { $errors.Add("[General] name '$name' is longer than 32 characters (uagdeploy.ps1 rejects it)") }
    # 0.10.1: the VM name travels into file names, the window title, the
    # transcript verdict and vCenter. A quote of any kind (PowerShell reads
    # the typographic quotes U+2018 to U+201B as quotes too), a backtick, a
    # '$' or a control character has no place in an appliance name and could
    # end a quoted text; such a name is refused. The name is shown with each
    # control character as '?'. The message says the rule is this script's
    # own: uagdeploy.ps1 checks the length alone.
    if ($name -and $name -match $script:UagVmNameRefused) {
        $errors.Add("[General] name '$($name -replace '\p{Cc}', '?')' holds a quote, a backtick, a '$' or a control character; this script refuses such a VM name for its own safety (uagdeploy.ps1 itself checks only the length, 1 to 32 characters): use letters, digits, '.', '-', '_' and spaces in the VM name")
    }
    if ($source) {
        $sourceFull = if ([IO.Path]::IsPathRooted($source)) { $source } else { Join-Path $DeployDir $source }
        # A source is printed with the user information of a URL hidden (0.10.0): a password may sit there.
        if (-not (Test-Path -LiteralPath $sourceFull -PathType Leaf)) { $errors.Add("[General] source not found: $(Hide-UagUrlUserInfo $source -Value) (a relative path resolves from the uagdeploy folder $DeployDir, where the child runs)") }
        $rel = Get-UagOvaRelease -Source $source
        if ($PackageRelease) {
            $pk = Get-UagOvaRelease -Source "x-$PackageRelease.0.0-x"
            if (-not $rel) { $warns.Add("cannot read a release from the OVA name '$(Split-Path -Leaf (Hide-UagUrlUserInfo $source -Value))'; -PackageRelease $PackageRelease cannot be checked") }
            elseif ($pk -and $rel.Number -lt $pk.Number) { $errors.Add("the OVA is release $($rel.Text), older than the package ($PackageRelease); use the OVA of the package's release") }
            elseif ($pk -and $rel.Number -gt $pk.Number) { $warns.Add("the OVA is release $($rel.Text), newer than the package ($PackageRelease); use the package shipped with the OVA") }
        } elseif ($rel) { $warns.Add("OVA release $($rel.Text); pass -PackageRelease to check it against the deployment package") }
    }
    $ti = $null
    if ($target) {
        $ti = Get-UagTargetInfo -Target $target
        if (-not $ti) { $errors.Add("[General] target '$(Hide-UagUrlUserInfo $target -Value)' is not a vi:// locator (vi://user@host/datacenter/host/cluster)") }
        elseif ($ti.RawAt) { $warns.Add("[General] target user '$($ti.User)' carries a raw '@'; this script's launch copy hands it to ovftool as %40, so only a run of uagdeploy.ps1 by hand needs the %40 form (administrator%40vsphere.local)") }
        if ($target -match '(?i):PASSWORD/@') { $errors.Add("[General] target has a stray '/' between the password and '@' (':PASSWORD/@'); ovftool parses it wrongly") }
    }
    # deploymentOption vs NIC keys. The names of the networks do not count (0.11.22): the module
    # hands every one of the three to OVF Tool whatever the option says, and Omnissa's guide has
    # them all set in the INI of an appliance with one NIC. An address is what a missing NIC loses.
    $opt = (& $g 'General' 'deploymentOption')
    $hasNic1 = [bool]((& $g 'General' 'ip1') -or (& $g 'General' 'netmask1') -or (& $g 'General' 'v6ip1'))
    $hasNic2 = [bool]((& $g 'General' 'ip2') -or (& $g 'General' 'netmask2') -or (& $g 'General' 'v6ip2'))
    $optNorm = $opt.ToLowerInvariant()
    if ($opt -and $optNorm -notmatch '^(onenic|twonic|threenic)(-l|-large|-xl)?$') { $errors.Add("[General] deploymentOption '$opt' is not onenic, twonic or threenic (with an optional -large or -XL suffix)") }
    if ($hasNic2 -and $optNorm -notlike 'threenic*') { $errors.Add("[General] ip2/netmask2/v6ip2 are set but deploymentOption is '$(if ($opt) { $opt } else { 'missing (defaults to onenic)' })'; the module drops the third NIC") }
    elseif ($hasNic1 -and $optNorm -notlike 'twonic*' -and $optNorm -notlike 'threenic*') { $errors.Add("[General] ip1/netmask1/v6ip1 are set but deploymentOption is '$(if ($opt) { $opt } else { 'missing (defaults to onenic)' })'; the module drops the management NIC and 9443 lands on the Internet NIC") }
    if (-not $opt) { $warns.Add('[General] deploymentOption is missing; the module deploys one NIC') }
    foreach ($np in @(Get-UagIniNetworkProblems -Ini $Ini)) { $errors.Add($np) }
    # Password policy ranges the module enforces or prompts on
    $pl = & $g 'General' 'passwordPolicyMinLen'
    if ($pl -and (-not ($pl -match '^\d+$') -or [int]$pl -lt 6 -or [int]$pl -gt 64)) { $errors.Add("[General] passwordPolicyMinLen '$pl' is outside 6-64; the module throws") }
    $pc = & $g 'General' 'passwordPolicyMinClass'
    if ($pc -and (-not ($pc -match '^\d+$') -or [int]$pc -lt 1 -or [int]$pc -gt 4)) { $errors.Add("[General] passwordPolicyMinClass '$pc' is outside 1-4; the module throws") }
    # The OS compliance mode wants these two values of the root password policy, and no other (0.11.22).
    if ((& $g 'General' 'dsComplianceOS') -ieq 'true') {
        $want = @(@{ Key = 'passwordPolicyMinLen'; Is = $pl; Need = 15 }, @{ Key = 'passwordPolicyMinClass'; Is = $pc; Need = 4 })
        foreach ($w in $want) {
            $num = 0
            if (-not ([int]::TryParse(([string]$w.Is).Trim(), [ref]$num) -and $num -eq $w.Need)) { $errors.Add("[General] $($w.Key) is $(if ($w.Is) { "'$($w.Is)'" } else { 'missing' }) with dsComplianceOS=true; the deployment package stops unless it is $($w.Need)") }
        }
    }
    $al = & $g 'General' 'adminPasswordPolicyMinLen'
    if ($al -and (-not ($al -match '^\d+$') -or [int]$al -lt 8 -or [int]$al -gt 64)) { $errors.Add("[General] adminPasswordPolicyMinLen '$al' is outside 8-64; the module prompts for a correction in the child") }
    # Combined [Airwatch] layout (a defect of the module with SEG and Content
    # Gateway)
    if ($Ini.ContainsKey('Airwatch')) {
        foreach ($flag in 'secureEmailGatewayEnabled', 'contentGatewayEnabled') {
            if ((& $g 'Airwatch' $flag) -eq 'true') {
                $errors.Add("[Airwatch] $flag=true: the module never writes the SEG from the combined section and has no Content Gateway branch (25.03, 26.06, 26.09); use [AirwatchSecureEmailGateway] / [AirwatchContentGateway] sections")
            }
        }
        if ((& $g 'Airwatch' 'tunnelGatewayEnabled') -eq 'true') { $uemKinds.Add('Airwatch') }
    }
    foreach ($sec in 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway') {
        if ($Ini.ContainsKey($sec) -and (& $g $sec 'apiServerUsername')) { $uemKinds.Add($sec) }
    }
    # Other prompts the child will raise. The SNMP prompts follow
    # the module's own conditions (uagdeploy.psm1 26.09; never invented here):
    # GetSnmpSettings runs whenever [SnmpSettings] exists (3706-3707); the
    # v1/v2c community name is asked only inside the [General] snmpEnabled=true
    # test of the V1_V2C branch (4207-4208; the INI communityName key is no
    # longer read); the v3 passwords are asked under securityLevel alone,
    # AUTH_NO_PRIV for the authentication password (4171) and AUTH_PRIV for
    # both (4184), with no snmpEnabled test.
    if ($Ini.ContainsKey('SnmpSettings')) {
        $snmpVersion = & $g 'SnmpSettings' 'version'
        if ($snmpVersion -eq 'V1_V2C' -and (& $g 'General' 'snmpEnabled') -eq 'true') { $prompts.Add('SNMP v1/v2c community name') }
        if ($snmpVersion -eq 'V3' -and (& $g 'SnmpSettings' 'securityLevel') -in @('AUTH_NO_PRIV', 'AUTH_PRIV')) { $prompts.Add('SNMP v3 passwords') }
    }
    # The module prompts for the shared secret only when the section names a host (uagdeploy.psm1 3467-3475: an empty hostName returns before any prompt).
    if ($Ini.ContainsKey('RADIUSAuth') -and (Get-UagSectionValue -Ini $Ini -Section 'RADIUSAuth' -Key 'hostName')) { $prompts.Add('RADIUS shared secret') }
    foreach ($sec in $Ini.Keys) {
        if ($sec -like 'OIDC*' -or $sec -like 'Oidc*') { $prompts.Add("OIDC client secret ([$sec])") }
        if ((& $g $sec 'outboundProxyUsername')) { $prompts.Add("outbound proxy password ([$sec])") }
        if ((& $g $sec 'pfxCerts')) { $prompts.Add("PFX password ([$sec] pfxCerts, when the file is protected)") }
    }
    # 0.11.8: the extra Admin UI users of the module (uagdeploy.psm1 26.09,
    # GetNewAdminUserSettings 5862-5896: [AdminUser], then [AdminUser1] to
    # [AdminUser99], gaps allowed; GetAdminUserSetting 5899-5945: a section
    # with an empty name is skipped, a name seen before is skipped with an
    # error line, the first one counts). ValidateMonitorUserName (5948-5963)
    # exits the deployment on a name holding anything but letters, digits,
    # marks, '_' and '\', or longer than 35 characters. A user whose
    # password the parent does not pass through -newAdminUserPwd is asked
    # for inside the child (GetUserPwd, 730-772): one prompt per user,
    # removed from Prompts in main when the parent pre-answers it.
    $adminUsers = [System.Collections.Generic.List[string]]::new()
    $adminUserPrompts = [System.Collections.Generic.List[string]]::new()
    $adminUserSeen = @{}
    for ($i = 0; $i -lt 100; $i++) {
        $sec = 'AdminUser' + $(if ($i -eq 0) { '' } else { [string]$i })
        if (-not $Ini.ContainsKey($sec)) { continue }
        $un = & $g $sec 'name'
        if ($un.Length -eq 0) { continue }
        if ($un -notmatch '^[\p{L}\p{N}\p{M}\\_]*$') { $errors.Add("[$sec] name '$($un -replace '\p{Cc}', '?')' holds a character other than a letter, a digit, '_' or a backslash; the module exits the deployment on it"); continue }
        if ($un.Length -gt 35) { $errors.Add("[$sec] name '$un' is longer than 35 characters; the module exits the deployment on it"); continue }
        if ($adminUserSeen.ContainsKey($un)) { $warns.Add("[$sec] name '$un' is the user of [$($adminUserSeen[$un])] again; the module keeps the first section and skips this one"); continue }
        $adminUserSeen[$un] = $sec
        $adminUsers.Add($un)
        $p0 = "Admin UI password of the user $un ([$sec])"
        $adminUserPrompts.Add($p0); $prompts.Add($p0)
    }
    # File pointers resolve from the child's working folder, the uagdeploy folder.
    foreach ($sec in $Ini.Keys) {
        $tbl = $Ini[$sec]
        if ($null -eq $tbl) { continue }
        foreach ($k in @($tbl.Keys)) {
            $v = [string]$tbl[$k]
            if (-not $v) { continue }
            $desc = $null
            if ($script:UagFileKeys.ContainsKey($k)) { $desc = $script:UagFileKeys[$k] }
            else { foreach ($nk in $script:UagNumberedFileKeys.Keys) { if ($k -match "^$nk\d+$") { $desc = $script:UagNumberedFileKeys[$nk]; break } } }
            if (-not $desc) { continue }
            $full = if ([IO.Path]::IsPathRooted($v)) { $v } else { Join-Path $DeployDir $v }
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
                # The Workspace ONE Intelligence pointer names its two ways out (0.10.0).
                $how = ''
                if ($k -eq 'encodedCredentialsFile') { $how = ". Name the file with -IntelligenceCredentials @{ '$(Get-UagSectionValue -Ini $Ini -Section $sec -Key 'name')' = '<file>' }, or pass -NoIntelligence to leave Workspace ONE Intelligence off" }
                $errors.Add("[$sec] $k=$v not found ($desc). The child runs in $DeployDir, so a relative path resolves from there$how")
            } elseif (($sec -eq 'SAMLServiceProviderMetadata' -and $k -match '^metadataXml\d+$') -or ($sec -match '^IDPExternalMetadata\d*$' -and $k -eq 'metadataXmlFile')) {
                # The kind of the metadata (0.7.3, seen live): the appliance refuses the
                # other kind at first boot (UAGW00384 'Failed to put the service provider
                # metadata') and stores nothing, while the deploy reports success.
                $kinds = @(Get-UagSamlMetadataDescriptors -Path $full)
                $wantSp = ($sec -eq 'SAMLServiceProviderMetadata')
                $has = $(if ($wantSp) { $kinds -contains 'SPSSODescriptor' } else { $kinds -contains 'IDPSSODescriptor' })
                if (@($kinds | Where-Object { $_ -like 'unreadable:*' }).Count -gt 0) { $errors.Add("[$sec] $k=$v is not readable XML ($($kinds[0]))") }
                elseif (-not $has) {
                    $other = $(if ($kinds.Count -gt 0) { ($kinds -join ' and ') + ', ' } else { '' })
                    if ($wantSp) { $errors.Add("[$sec] $k=$v points at identity-provider metadata (${other}no SPSSODescriptor): the appliance refuses it at first boot (UAGW00384 'Failed to put the service provider metadata') and stores nothing while the deploy reports success. The IdP's metadata belongs under [IDPExternalMetadataN]; this section takes a service provider's metadata, or goes away.") }
                    else { $errors.Add("[$sec] $k=$v is not identity-provider metadata (${other}no IDPSSODescriptor): the appliance cannot take it as an identity provider.") }
                }
            }
        }
    }
    # Workspace ONE Intelligence (0.10.0): a
    # section referring to a settings name which no
    # [WorkspaceOneIntelligenceSettingsN] serves makes the module exit inside
    # the child (uagdeploy.psm1 5038, 5363, 5830), in an in-place cycle after
    # the old appliance is shut down. A pointer to a missing file is the
    # error of the file check above; here the name has no pointer at all.
    foreach ($ref in @(Get-UagIntelligenceReferences -Ini $Ini -DeployDir $DeployDir)) {
        if ($ref.FileExists -or $ref.CredentialsFile -or @($ref.DependentSections).Count -eq 0) { continue }
        $errors.Add("[$(@($ref.DependentSections) -join '], [')] names the Workspace ONE Intelligence settings '$($ref.Name)', but no [WorkspaceOneIntelligenceSettingsN] section holds this name with an encodedCredentialsFile; the module exits the deployment on it. Name the file with -IntelligenceCredentials @{ '$($ref.Name)' = '<file>' }, or pass -NoIntelligence to leave Workspace ONE Intelligence off")
    }
    foreach ($kv in @($Ini.GetEnumerator())) {
        $tbl = $kv.Value; if ($null -eq $tbl) { continue }
        foreach ($k in @($tbl.Keys)) { if (([string]$tbl[$k]) -match '[<>]') { $errors.Add("[$($kv.Key)] $k still holds a <placeholder>") } }
    }
    return [pscustomobject]@{
        Label = $Label; Path = $Path; VmName = $name; Source = $source; Target = $target; TargetInfo = $ti; Option = $opt
        Ip0 = (& $g 'General' 'ip0'); Ip1 = (& $g 'General' 'ip1'); Ip2 = (& $g 'General' 'ip2')
        Quiesce = ((& $g 'General' 'quiesceMode') -ieq 'true')
        RootMinLen = $(if ($pl -match '^\d+$') { [int]$pl } else { 6 }); RootMinClass = $(if ($pc -match '^\d+$') { [int]$pc } else { 1 })
        AdminMinLen = $(if ($al -match '^\d+$') { [math]::Max(8, [int]$al) } else { 8 })
        Errors = @($errors); Warnings = @($warns); Prompts = @($prompts); UemKinds = @($uemKinds)
        AdminUsers = @($adminUsers); AdminUserPrompts = @($adminUserPrompts)
    }
}

function Test-UagPasswordPolicy {
    # The module's checks (GetRootPwd, CheckStrongPwd) applied before launch,
    # with the strictest policy among the selected INIs, plus the characters
    # the -rootPwd/-adminPwd path cannot carry safely.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Plain, [ValidateSet('root', 'admin')][string]$Kind, [object[]]$Plans)
    $p = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrEmpty($Plain)) { $p.Add('empty'); return @($p) }
    if ($Plain -match '[''"\\`\s]') { $p.Add('contains a quote, backslash, backtick or whitespace; the -rootPwd/-adminPwd path of uagdeploy.ps1 does not escape them') }
    if ($Kind -eq 'root') {
        $minLen = 6; $minClass = 1
        foreach ($pl in $Plans) { if ($pl.RootMinLen -gt $minLen) { $minLen = $pl.RootMinLen }; if ($pl.RootMinClass -gt $minClass) { $minClass = $pl.RootMinClass } }
        if ($Plain.Length -lt $minLen) { $p.Add("shorter than passwordPolicyMinLen $minLen") }
        $classes = 0
        if ($Plain -match '[0-9]') { $classes++ }; if ($Plain -cmatch '[A-Z]') { $classes++ }; if ($Plain -cmatch '[a-z]') { $classes++ }; if ($Plain -match '[^a-zA-Z0-9]') { $classes++ }
        if ($classes -lt $minClass) { $p.Add("fewer than passwordPolicyMinClass $minClass character classes") }
    } else {
        $minLen = 8
        foreach ($pl in $Plans) { if ($pl.AdminMinLen -gt $minLen) { $minLen = $pl.AdminMinLen } }
        if ($Plain.Length -lt $minLen) { $p.Add("shorter than adminPasswordPolicyMinLen $minLen") }
        if ($Plain -notmatch '[0-9]') { $p.Add('no digit') }
        if ($Plain -cnotmatch '[A-Z]') { $p.Add('no upper-case letter') }
        if ($Plain -cnotmatch '[a-z]') { $p.Add('no lower-case letter') }
        if ($Plain -notmatch '[!@#$%^&*()]') { $p.Add('no special character from !@#$%^&*()') }
    }
    return @($p)
}

function ConvertFrom-UagSecureString {
    param([securestring]$Value)
    if ($null -eq $Value) { return '' }
    return [pscredential]::new('x', $Value).GetNetworkCredential().Password
}

function Read-UagNewPassword {
    # A new password, typed twice, asked again while the two entries are
    # empty or differ. 0.10.0: the question does not repeat without end. It
    # stops with a plain error when the input ended (Read-UiInput reports it;
    # the confirmation is then not asked for) or after $script:UiAskLimit
    # pairs without a usable answer, as every guided question does
    # (Get-UiAskStop). Before, a closed input repeated the two prompts for
    # ever.
    param([string]$Label)
    for ($asked = 1; ; $asked++) {
        $a = Read-UiInput -Prompt $Label -AsSecureString
        $ended = [bool]$script:UiInputEnded
        $b = $null
        if (-not $ended) { $b = Read-UiInput -Prompt "Confirm $Label" -AsSecureString; $ended = [bool]$script:UiInputEnded }
        $pa = ConvertFrom-UagSecureString $a
        if ($pa -and $pa -ceq (ConvertFrom-UagSecureString $b)) { return $a }
        $script:UiInputEnded = $ended
        $stop = Get-UiAskStop -Asked $asked
        if ($stop) {
            if ($ended) { Write-Host '' }
            throw "No answer to '$Label': $stop."
        }
        Write-UiWarn '  Entries are empty or do not match. Try again.'
    }
}

function Resolve-UagSecret {
    # SecureString from a parameter, a SecretManagement secret or a prompt.
    # -Existing (0.10.4): the password is not set by this run, it was set at
    # an earlier deployment and is only used to sign in, so the prompt asks
    # once, with no confirmation.
    # -FromManifest (0.11.6): the secret name came back from the
    # manifest of the run being resumed, not from this command line. A secret
    # this computer cannot read (or one holding neither a SecureString nor a
    # PSCredential) is then, where a person may be asked (Test-UagGuide), one
    # note naming the secret and the manifest and the prompt of 0.11.5; with
    # nobody to ask (no console, or -NoGuide) an error naming the vault
    # parameter and the console, with the SecureString parameter as the way
    # for a script. The secret is named by its
    # name, never by its value. A name given on the command line keeps the
    # error of the vault, as before. 0.11.9: the name is hidden in every text
    # (Format-UagSecretName) and in the vault's own error
    # (Hide-UagSecretNameText), as Get-UagCredential does; it is never
    # registered with the mask of the secret values.
    param([securestring]$Value, [string]$SecretName, [string]$Label, [switch]$Existing, [switch]$FromManifest)
    if ($Value) { return $Value }
    if ($SecretName) {
        try {
            if (-not (Test-UagSecretManagement)) { throw "-$Label secret name given but the SecretManagement module is not installed." }
            $s = Get-UagVaultSecret -Name $SecretName
            if ($s -is [securestring]) { return $s }
            if ($s -is [pscredential]) { return $s.Password }
            throw "Secret $(Format-UagSecretName -Name $SecretName) is neither a SecureString nor a PSCredential."
        } catch {
            # 0.11.9: the text of the vault with the name replaced by the placeholder.
            $why = Hide-UagSecretNameText -Text ([string]$_.Exception.Message) -Names @($SecretName)
            $vaultParam = if ($Label -eq 'root') { '-RootSecretName' } else { '-AdminSecretName' }
            # The error names the parameter of the secret.
            if (-not $FromManifest) { throw (Add-UagVaultParameterLead -Text $why -Parameter $vaultParam) }
            # 0.11.8: a name of the settings file is read by
            # need as a name of the manifest is.
            $origin = Get-UagVaultNameOrigin -Parameter $vaultParam.TrimStart('-')
            $what = "the $Label secret $(Format-UagSecretName -Name $SecretName) named in $($origin.Text) ($vaultParam) cannot be read on this computer ($(Protect-Text ($why.TrimEnd('.'))))"
            if (-not (Test-UagGuide)) { throw "$what, and nobody can be asked for the password here (no console, or -NoGuide). Give $vaultParam $($origin.Again) with a secret this computer can read, or run $(if ($origin.File) { 'on a console' } else { 'the resume on a console' }) without -NoGuide, where the password is asked for (a script passes $(if ($Label -eq 'root') { '-RootPassword' } else { '-AdminPassword' }))." }
            Write-UiNote "  [note] $what; the password is asked for instead."
        }
    }
    if (-not (Test-UiInteractive)) { throw "No $Label password: pass it as a SecureString parameter or a secret name when the session cannot prompt." }
    if ($Existing) {
        $ss = Read-UiInput -Prompt "$Label password of the NEW appliances, as set at their deployment (used to sign in to them)" -AsSecureString
        if ($null -eq $ss -or $ss.Length -eq 0) { throw "No $Label password entered. Nothing was changed." }
        return $ss
    }
    # "for NEW appliances": the prompt names the appliances the passwords go to.
    return Read-UagNewPassword -Label "$Label password for NEW appliances (used for every appliance in this run)"
}

function Test-UagTcpPort {
    param([string]$HostName, [int]$Port, [int]$TimeoutMs = 2000)
    try {
        $tcp = [System.Net.Sockets.TcpClient]::new()
        $ar = $tcp.BeginConnect($HostName, $Port, $null, $null)
        $open = $ar.AsyncWaitHandle.WaitOne($TimeoutMs)
        if ($open) { try { $tcp.EndConnect($ar) } catch { $open = $false } }
        $tcp.Close()
        return [bool]$open
    } catch { return $false }
}

function Test-UagAddressInUse {
    # Evidence an INI address is alive (ICMP, TCP 443, TCP 9443).
    param([string]$Address)
    $ev = [System.Collections.Generic.List[string]]::new()
    try { if (Test-Connection -TargetName $Address -Count 1 -TimeoutSeconds 2 -Quiet -ErrorAction SilentlyContinue) { $ev.Add('answers ICMP') } } catch { $null = $_ }
    foreach ($port in 443, 9443) { if (Test-UagTcpPort -HostName $Address -Port $port) { $ev.Add("TCP $port open") } }
    return @($ev)
}

# ---- The vCenter client: two API generations (0.10.0) -----------------------
# The generation each vCenter answered at its
# login, per 'host:port' in lower case: 'api' (vSphere 7 and 8, the vSphere
# Automation API under /api) or 'rest' (vSphere 6.5 to 6.7, the same API
# under /rest). A vCenter never logged in to reads as 'api'. The 6.x shapes
# are taken from UAG-Replace and not yet proven (docs/NOT-YET-PROVEN.md,
# 113-8). They are: the base path /rest; every list filter with the prefix
# 'filter.'; every answer wrapped in 'value'; the hard power actions as paths
# (/power/stop, /power/start); the session at /rest/com/vmware/cis/session.
# The certificate flag every helper reads is $script:VcSkipCert.
$script:UagVcFlavor = @{}

function Get-UagVcFlavor {
    # 'rest' for a vCenter whose login fell back to the 6.x endpoint, else 'api'.
    param([string]$VcHost, [int]$Port)
    if ($script:UagVcFlavor["${VcHost}:${Port}".ToLowerInvariant()] -eq 'rest') { return 'rest' }
    return 'api'
}

$script:UagVcFlavorNoted = @{}

function Write-UagVcFlavorNote {
    # One note per vCenter and process when its login fell back to the older
    # API: the operator, and whoever tests against a vCenter 6.5 to 6.7, sees
    # which generation the run talks to. Nothing is printed for a vCenter
    # answering under /api. Called in the main console only, after
    # a login (the Verify workers print nothing of their own).
    param([string]$VcHost, [int]$Port)
    $key = "${VcHost}:${Port}".ToLowerInvariant()
    if ((Get-UagVcFlavor -VcHost $VcHost -Port $Port) -ne 'rest' -or $script:UagVcFlavorNoted[$key]) { return }
    $script:UagVcFlavorNoted[$key] = $true
    Write-UiNote "[note] vCenter ${VcHost}: the older API under /rest is in use (vSphere 6.5 to 6.7; /api/session answered 404). Its paths are not yet proven in the authors' lab: compare what the dry run prints with the vSphere Client before -Apply."
}

function Get-UagVcUri {
    # The URL of one Automation API resource on the generation of this
    # vCenter: https://<host>:<port>/api<path> or /rest<path>; each -Query
    # entry becomes name=value, with the 6.x prefix 'filter.' on the name,
    # in the order given (pass an ordered map for a fixed order). -Path
    # starts with '/' and holds no query of its own.
    param([string]$VcHost, [int]$Port, [Parameter(Mandatory)][string]$Path, [System.Collections.IDictionary]$Query)
    $rest = ((Get-UagVcFlavor -VcHost $VcHost -Port $Port) -eq 'rest')
    $uri = "https://${VcHost}:${Port}$(if ($rest) { '/rest' } else { '/api' })$Path"
    if ($Query -and $Query.Count -gt 0) {
        $pairs = foreach ($k in @($Query.Keys)) { "$(if ($rest) { 'filter.' })$k=$([uri]::EscapeDataString([string]$Query[$k]))" }
        $uri += '?' + (@($pairs) -join '&')
    }
    return $uri
}

function Invoke-UagVcGet {
    # One GET on the Automation API through the request guard, parsed, with
    # the 6.x 'value' wrapper taken off. A list comes back as its elements
    # (wrap the call in @() for a count); an empty list as nothing.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$Path, [System.Collections.IDictionary]$Query)
    $uri = Get-UagVcUri -VcHost $VcHost -Port $Port -Path $Path -Query $Query
    $r = Invoke-UagRequest -Method GET -Uri $uri -Headers @{ 'vmware-api-session-id' = $Token } -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
    $obj = $r.Content | ConvertFrom-Json
    if ((Get-UagVcFlavor -VcHost $VcHost -Port $Port) -eq 'rest' -and $obj -is [pscustomobject] -and $obj.PSObject.Properties['value']) {
        if ($null -eq $obj.value) { return }
        return $obj.value
    }
    return $obj
}

function Get-UagVCenterSession {
    # The session of the vSphere Automation API. POST /api/session with HTTP
    # Basic (vSphere 7 and 8) answers the token as a JSON string. Only when
    # this answer is HTTP 404 (a vCenter 6.5 to 6.7 has no /api) the login
    # goes to POST /rest/com/vmware/cis/session, whose answer is
    # {"value":"<token>"}. Every other failure is final, a 401 above all: a
    # wrong password is never sent a second time (each failed login counts
    # against the account). The generation is remembered per host:port in
    # $script:UagVcFlavor. The token travels in vmware-api-session-id on both
    # generations. This function, Find-UagVCenterVm and Close-UagVCenterSession
    # call nothing but the request guard and the secret registry: the parallel
    # Verify workers define them by name (Invoke-UagVerifyMode).
    param([string]$VcHost, [int]$Port, [pscredential]$Credential)
    $hdr = Get-UagBasicHeader -Credential $Credential
    $flavor = 'api'; $tok = ''
    try {
        $r = Invoke-UagRequest -Method POST -Uri "https://${VcHost}:${Port}/api/session" -Headers $hdr -Body '' -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
        $tok = [string]($r.Content | ConvertFrom-Json)
    } catch {
        if ($_.Exception.Message -notmatch '^HTTP 404:') { throw }
        $flavor = 'rest'
        try {
            $r = Invoke-UagRequest -Method POST -Uri "https://${VcHost}:${Port}/rest/com/vmware/cis/session" -Headers $hdr -Body '' -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
        } catch {
            if ($_.Exception.Message -match '^HTTP 404:') { throw "HTTP 404: ${VcHost}:${Port} has neither /api/session (vSphere 7 and 8) nor /rest/com/vmware/cis/session (vSphere 6.5 to 6.7); it is not a vCenter Server." }
            throw
        }
        $obj = $r.Content | ConvertFrom-Json
        if ($obj -is [pscustomobject] -and $obj.PSObject.Properties['value']) { $tok = [string]$obj.value }
    }
    if (-not $tok) { throw "vCenter $VcHost did not return a session token" }
    Register-Secret $tok
    $script:UagVcFlavor["${VcHost}:${Port}".ToLowerInvariant()] = $flavor
    return $tok
}

function Find-UagVCenterVm {
    # GET /api/vcenter/vm?names=<name> (6.x: /rest/vcenter/vm?filter.names=,
    # the list under 'value') -> the matching VM summaries (name, vm,
    # power_state).
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name)
    $rest = ($script:UagVcFlavor["${VcHost}:${Port}".ToLowerInvariant()] -eq 'rest')
    $uri = if ($rest) { "https://${VcHost}:${Port}/rest/vcenter/vm?filter.names=$([uri]::EscapeDataString($Name))" }
           else { "https://${VcHost}:${Port}/api/vcenter/vm?names=$([uri]::EscapeDataString($Name))" }
    $r = Invoke-UagRequest -Method GET -Uri $uri -Headers @{ 'vmware-api-session-id' = $Token } -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
    $list = $r.Content | ConvertFrom-Json
    if ($rest -and $list -is [pscustomobject] -and $list.PSObject.Properties['value']) { $list = $list.value }
    return @($list | Where-Object { $null -ne $_ -and $_.name -eq $Name })
}

function Find-UagVCenterVmInFolder {
    # 0.11.7: the VMs of one name vCenter lists for
    # one VM folder, GET /api/vcenter/vm?names=<name>&folders=<folder id>
    # (6.x: /rest/vcenter/vm?filter.names=<name>&filter.folders=<id>, the
    # list under 'value'), the matching summaries (name, vm, power_state).
    # The call of 0.11.3 (Test-UagVmInContainer -Filter folders), confirmed on
    # vSphere 8; whether 'folders=' means directly in the folder or anywhere
    # below it is open (docs/NOT-YET-PROVEN.md, 113-3). Its URI is built here,
    # as Find-UagVCenterVm builds its own, and it calls nothing but the
    # request guard, so a Verify worker can define it by name. A failed
    # request throws.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name, [Parameter(Mandatory)][string]$FolderId)
    $rest = ($script:UagVcFlavor["${VcHost}:${Port}".ToLowerInvariant()] -eq 'rest')
    $n = [uri]::EscapeDataString($Name); $f = [uri]::EscapeDataString($FolderId)
    $uri = if ($rest) { "https://${VcHost}:${Port}/rest/vcenter/vm?filter.names=$n&filter.folders=$f" }
           else { "https://${VcHost}:${Port}/api/vcenter/vm?names=$n&folders=$f" }
    $r = Invoke-UagRequest -Method GET -Uri $uri -Headers @{ 'vmware-api-session-id' = $Token } -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
    $list = $r.Content | ConvertFrom-Json
    if ($rest -and $list -is [pscustomobject] -and $list.PSObject.Properties['value']) { $list = $list.value }
    return @($list | Where-Object { $null -ne $_ -and $_.name -eq $Name })
}

function Close-UagVCenterSession {
    # DELETE /api/session, or DELETE /rest/com/vmware/cis/session on 6.x; best effort.
    param([string]$VcHost, [int]$Port, [string]$Token)
    $path = if ($script:UagVcFlavor["${VcHost}:${Port}".ToLowerInvariant()] -eq 'rest') { '/rest/com/vmware/cis/session' } else { '/api/session' }
    try { $null = Invoke-UagRequest -Method DELETE -Uri "https://${VcHost}:${Port}$path" -Headers @{ 'vmware-api-session-id' = $Token } -ExpectContentType '' -TimeoutSec 30 -SkipCertificateCheck:$script:VcSkipCert } catch { $null = $_ }
}

function Get-UagVCenterVmById {
    # The id-first lookup (0.10.0): GET
    # /vcenter/vm/{vm}, the VM detail, read for its name and its power state
    # (source: UAG-Replace; the placement discovery reads the same answer,
    # docs/NOT-YET-PROVEN.md, 113-1). Returns the shape of a list
    # summary (vm, name, power_state), so a caller treats both alike, or
    # nothing when the answer is HTTP 404: no VM holds this id any more. A VM
    # renamed by this run, or one sharing its name with another VM, is still
    # found by its id.
    param([string]$VcHost, [int]$Port, [string]$Token, [Parameter(Mandatory)][string]$VmId)
    $d = $null
    try { $d = Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path "/vcenter/vm/$([uri]::EscapeDataString($VmId))" }
    catch { if ($_.Exception.Message -match '^HTTP 404:') { return }; throw }
    if ($null -eq $d) { return }
    return [pscustomobject]@{ vm = $VmId; name = [string](Get-UagProp $d 'name'); power_state = [string](Get-UagProp $d 'power_state') }
}

function Get-UagVCenterVmPower {
    # GET /api/vcenter/vm/{vm}/power -> POWERED_ON, POWERED_OFF or SUSPENDED
    # (vSphere Automation API, the VM id the lookup returned). 6.x: GET
    # /rest/vcenter/vm/{vm}/power answers {"value":{"state":"..."}}.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId)
    $o = Invoke-UagVcGet -VcHost $VcHost -Port $Port -Token $Token -Path "/vcenter/vm/$([uri]::EscapeDataString($VmId))/power"
    return [string](Get-UagProp $o 'state')
}

function Invoke-UagVCenterVmPower {
    # One power action on a VM (-InPlace): shutdown
    # asks the guest through VMware Tools (POST /api/vcenter/vm/{vm}/guest/
    # power?action=shutdown; the appliance ships open-vm-tools), stop and
    # start are the hard actions (POST /api/vcenter/vm/{vm}/power?action=).
    # The API answers 204 without a body. Nothing here deletes a VM. On 6.x
    # the hard actions are paths (POST /rest/vcenter/vm/{vm}/power/stop and
    # /power/start) and the guest shutdown keeps its form under /rest; a 404
    # there means this vCenter has no guest shutdown, and the caller handles
    # it as a refused one.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [ValidateSet('shutdown', 'stop', 'start')][string]$Action)
    $rest = ((Get-UagVcFlavor -VcHost $VcHost -Port $Port) -eq 'rest')
    $path = if ($Action -eq 'shutdown') { 'guest/power?action=shutdown' } elseif ($rest) { "power/$Action" } else { "power?action=$Action" }
    $uri = (Get-UagVcUri -VcHost $VcHost -Port $Port -Path "/vcenter/vm/$([uri]::EscapeDataString($VmId))") + "/$path"
    $null = Invoke-UagRequest -Method POST -Uri $uri -Headers @{ 'vmware-api-session-id' = $Token } -Body '' -ExpectContentType '' -TimeoutSec 60 -SkipCertificateCheck:$script:VcSkipCert
}

function Wait-UagVCenterVmPower {
    # Poll the power state until it reads -Want or the window ends. Returns
    # Ok, State and Seconds. Between two polls the block loop of a cycle may
    # collect an exited uagdeploy child (Invoke-UagBetweenPolls, 0.9.0).
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$Want, [int]$TimeoutSeconds = 180, [int]$PollSeconds = 5)
    $started = Get-Date; $state = ''
    while ($true) {
        try { $state = Get-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId } catch { $state = "unreadable ($($_.Exception.Message))" }
        $sec = [int]((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds
        if ($state -eq $Want) { return [pscustomobject]@{ Ok = $true; State = $state; Seconds = $sec } }
        if ($sec -ge $TimeoutSeconds) { return [pscustomobject]@{ Ok = $false; State = $state; Seconds = $sec } }
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
    }
}

function Stop-UagVCenterVm {
    # The shutdown of the appliance being replaced (-InPlace): the guest
    # shutdown first; the state read again after each step. When the guest
    # has not powered off within -TimeoutSeconds, or refused the request (no
    # Tools answer, or a vCenter without a guest shutdown), a hard power-off
    # is the only way left, and since 0.10.0 it is asked for first:
    # with -ForcePowerOff the
    # hard stop follows without a question, as in 0.8 and 0.9; on a console
    # the question decides, and only the whole word yes allows the hard stop
    # (Read-UiYesNo -Explicit; the question holds a block run until it is
    # answered); with no console, or with -NoGuide ($script:UagNoGuide), and
    # no switch the answer is no and the last line names -ForcePowerOff. A no
    # leaves the VM to itself: Ok is false and Method is 'declined'.
    # Two cases of a no are told apart (GuestRequested). A guest shutdown
    # refused was never started: the VM is left powered on and serves. A
    # guest shutdown accepted and not done within the window may still
    # complete: with no question to wait at, the state is read for another
    # -GraceSeconds first (a VM off by then is a guest shutdown), and a VM
    # still on is reported as one which may power off by itself, never as
    # one left serving.
    # Returns Ok, Method (guest, hard, already-off, declined, none), Seconds,
    # Lines and GuestRequested (the guest shutdown was accepted by vCenter).
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName,
          [int]$TimeoutSeconds = 180, [int]$HardTimeoutSeconds = 90, [int]$PollSeconds = 5, [int]$GraceSeconds = 30, [switch]$ForcePowerOff)
    $lines = [System.Collections.Generic.List[string]]::new()
    $guest = $false
    $done = { param([bool]$ok, [string]$method, [int]$seconds) return [pscustomobject]@{ Ok = $ok; Method = $method; Seconds = $seconds; Lines = @($lines); GuestRequested = [bool]$guest } }
    $state = Get-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId
    if ($state -eq 'POWERED_OFF') {
        $lines.Add("${VmName}: already powered off")
        return (& $done $true 'already-off' 0)
    }
    if (-not $PSCmdlet.ShouldProcess("VM '$VmName' ($VmId) in vCenter $VcHost", 'shut down')) {
        $lines.Add("${VmName}: shutdown not confirmed")
        return (& $done $false 'none' 0)
    }
    $sec = 0; $why = ''; $question = ''
    try {
        Invoke-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Action 'shutdown'
        $guest = $true
        $lines.Add("${VmName}: guest shutdown requested (VMware Tools); waiting up to $TimeoutSeconds s")
    } catch {
        $why = "the guest shutdown was refused ($($_.Exception.Message))"
        $question = "'$VmName' is still powered on: the guest shutdown was refused. Force a hard power-off?"
    }
    if ($guest) {
        $w = Wait-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Want 'POWERED_OFF' -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds
        $sec = $w.Seconds
        if ($w.Ok) {
            $lines.Add("${VmName}: powered off after $($w.Seconds) s")
            return (& $done $true 'guest' $sec)
        }
        $why = "still $($w.State) after $($w.Seconds) s"
        $question = "'$VmName' is still powered on after $($w.Seconds) s. Force a hard power-off?"
    }
    # What a no means for the VM: left running when nothing was started, left to a guest shutdown still at work otherwise.
    $pending = { param([int]$after) return "The guest shutdown requested $after s ago was accepted and may still complete: the VM may power off by itself" }
    if ($ForcePowerOff) { $lines.Add("${VmName}: $why; hard stop") }
    else {
        $lines.Add("${VmName}: $why")
        if ($script:UagNoGuide -or -not (Test-UiInteractive)) {
            # No question may be asked: no console, or -NoGuide (the hard power-off question is a
            # guided question). The answer is no.
            $noAsk = if (Test-UiInteractive) { '-NoGuide asks no question before a hard power-off' } else { 'no console to ask for the hard power-off' }
            if (-not $guest) {
                $lines.Add("${VmName}: left powered on: $noAsk; -ForcePowerOff allows it without a question")
                return (& $done $false 'declined' $sec)
            }
            # The guest shutdown was accepted: a VM powering off right behind
            # the window must not read as an appliance left serving.
            $g = Wait-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Want 'POWERED_OFF' -TimeoutSeconds $GraceSeconds -PollSeconds $PollSeconds
            $sec += $g.Seconds
            if ($g.Ok) {
                $lines.Add("${VmName}: powered off by the guest after $sec s, behind the window of $TimeoutSeconds s")
                return (& $done $true 'guest' $sec)
            }
            $lines.Add("${VmName}: no hard power-off: $noAsk; -ForcePowerOff allows it without a question. $(& $pending $sec)")
            return (& $done $false 'declined' $sec)
        }
        $yes = [bool](Read-UiYesNo -Prompt $question -Default $false -Explicit)
        # The question may stay open for minutes, so the live state is read
        # again: a guest which finished meanwhile needs no hard stop, and a
        # no on a VM already off must not read as an appliance still serving.
        $now = ''
        try { $now = Get-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId } catch { $now = '' }
        if ($now -eq 'POWERED_OFF') {
            $lines.Add("${VmName}: powered off by the guest while the question was open")
            return (& $done $true 'guest' $sec)
        }
        if (-not $yes) {
            if ($guest) { $lines.Add("${VmName}: no hard power-off: declined at the question (-ForcePowerOff allows it without a question). $(& $pending $sec)") }
            else { $lines.Add("${VmName}: left powered on: the hard power-off was declined at the question (-ForcePowerOff allows it without a question)") }
            return (& $done $false 'declined' $sec)
        }
        $lines.Add("${VmName}: hard power-off confirmed at the question; hard stop")
    }
    # 0.10.1: after a refused stop request, or a hard wait which ran out, the
    # state is read once more. A VM off by then is off: the guest finished
    # its shutdown (vCenter refuses a stop on a VM powering off) or the stop
    # took effect behind the window. Reported as a success, with the method
    # 'guest' when a guest shutdown was accepted, else 'hard'; never as an
    # appliance left on.
    $offNow = {
        $s = ''
        try { $s = Get-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId } catch { $s = '' }
        return ($s -eq 'POWERED_OFF')
    }
    $offMethod = if ($guest) { 'guest' } else { 'hard' }
    try { Invoke-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Action 'stop' }
    catch {
        $why2 = $_.Exception.Message
        if (& $offNow) {
            $lines.Add("${VmName}: the hard stop request was refused ($why2), but the VM reads POWERED_OFF$(if ($guest) { ' (the guest shutdown completed)' })")
            return (& $done $true $offMethod $sec)
        }
        $lines.Add("${VmName}: the hard stop failed ($why2)")
        return (& $done $false 'hard' $sec)
    }
    $w2 = Wait-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Want 'POWERED_OFF' -TimeoutSeconds $HardTimeoutSeconds -PollSeconds $PollSeconds
    $sec += $w2.Seconds
    if ($w2.Ok) {
        $lines.Add("${VmName}: powered off (hard stop) after $sec s")
        return (& $done $true 'hard' $sec)
    }
    if (& $offNow) {
        $lines.Add("${VmName}: powered off right after the wait of $($w2.Seconds) s behind the hard stop (read once more)")
        return (& $done $true $offMethod $sec)
    }
    $lines.Add("${VmName}: still $($w2.State) $($w2.Seconds) s after the hard stop")
    return (& $done $false 'hard' $sec)
}

function Start-UagVCenterVm {
    # Power a VM on again (the restore of -InPlace after a failed deploy).
    # Returns Ok, State and Lines.
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$VmId, [string]$VmName, [int]$TimeoutSeconds = 90, [int]$PollSeconds = 5)
    $lines = [System.Collections.Generic.List[string]]::new()
    if (-not $PSCmdlet.ShouldProcess("VM '$VmName' ($VmId) in vCenter $VcHost", 'power on')) {
        $lines.Add("${VmName}: power-on not confirmed")
        return [pscustomobject]@{ Ok = $false; State = ''; Lines = @($lines) }
    }
    try { Invoke-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Action 'start' }
    catch {
        $lines.Add("${VmName}: the power-on failed ($($_.Exception.Message)); power it on in vCenter by hand")
        return [pscustomobject]@{ Ok = $false; State = ''; Lines = @($lines) }
    }
    $w = Wait-UagVCenterVmPower -VcHost $VcHost -Port $Port -Token $Token -VmId $VmId -Want 'POWERED_ON' -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds
    if ($w.Ok) { $lines.Add("${VmName}: powered on again after $($w.Seconds) s; the appliance boots and serves again in a few minutes") }
    else { $lines.Add("${VmName}: power state $($w.State) $($w.Seconds) s after the power-on request; check it in vCenter") }
    return [pscustomobject]@{ Ok = $w.Ok; State = $w.State; Lines = @($lines) }
}

# ---- Per-host vCenter credentials --------------------
# One vCenter credential must not reach several vCenter servers unnoticed: a
# wrong or planted host in one INI would receive the password. A run keeps a
# table of credentials per vCenter Server ($script:UagVcCredByHost: the
# entries of -VCenterCredentialByHost plus the answers of this run), and the
# one default credential (-VCenterCredential, or the one prompted for) goes
# only to a server the table does not hold. When two or more servers would
# take the default, each is asked for on a console before the first login
# (Invoke-UagVcCredentialRule); with no console, or with -NoGuide, the run
# stops there with nothing sent. Every point where a host meets a credential
# asks Resolve-UagVcCredential: the session logins of the placement
# discovery, the VM-name lookup, the power calls and check 1, the Web
# Services login of the rename and the password of the launch copy. Nothing
# of the table is recorded anywhere: a -Resume applies the rule again.
# Keys: 'host' (every port of the host) or 'host:port' (this port alone), in
# lower case; a 'host:port' entry wins over the 'host' entry of its host.
$script:UagVcCredByHost = @{}
# The servers the default credential goes to in this run ('host:port').
$script:UagVcDefaultHosts = @{}
# $true once main has started a run: Resolve-UagVcCredential then asks about,
# or refuses, a further server for the default credential. A function called
# on its own (a test, a parallel worker) resolves without the rule.
$script:UagVcRuleOn = $false

function ConvertTo-UagVcHostKey {
    # 'host:port' in lower case, the form the tables of this section and the
    # host list are keyed by (port 443 when none is given).
    param([AllowEmptyString()][string]$VcHost, [int]$Port = 443)
    if ($Port -lt 1) { $Port = 443 }
    return "$(([string]$VcHost).Trim()):$Port".ToLowerInvariant()
}

function Get-UagVcHostLabel {
    # A 'host:port' key as a console line names it: the host alone on 443.
    param([Parameter(Mandatory)][string]$Key)
    return ($Key -replace ':443$', '')
}

function ConvertTo-UagVcCredentialTable {
    # -VCenterCredentialByHost judged before anything is echoed or recorded.
    # A key is a vCenter host, as 'host' or 'host:port'; a value is a
    # credential (the same one may be given for several keys). A key holding
    # an '@' (a user name, and maybe a password, before the host), a scheme
    # or a path is refused and never repeated; a key naming no host is
    # repeated only when it holds no ':' (Resolve-UagVCenterAddress), so a
    # 'user:password' typed by mistake reaches no console line and no log.
    # Returns the table keyed in lower case; throws on the first bad entry.
    param([AllowNull()][System.Collections.IDictionary]$Table)
    $out = @{}
    if ($null -eq $Table) { return $out }
    $n = 0
    foreach ($k in @($Table.Keys)) {
        $n++
        $t = ([string]$k).Trim().Trim('"').Trim("'").Trim()
        $what = "-VCenterCredentialByHost: key $n"
        if ($t.Contains('@')) { throw "$what carries a user name or a password before its host (the value is not repeated here). Give the host name alone, or host:port; the credential is the value of the entry." }
        if ($t -match '[/\\]') { throw "$what holds a scheme or a path (the value is not repeated here). Give the host name alone, or host:port." }
        $a = Resolve-UagVCenterAddress -Text $t -What $what
        if (-not $a.Ok) { throw "$($a.Problem)." }
        $key = if ($t -match ':\d+$') { "$($a.HostName):$($a.Port)" } else { [string]$a.HostName }
        $key = $key.ToLowerInvariant()
        if ($Table[$k] -isnot [pscredential]) { throw "-VCenterCredentialByHost: the value for '$key' is not a credential (a PSCredential, as Get-Credential returns one)." }
        if ($out.ContainsKey($key)) { throw "-VCenterCredentialByHost names '$key' more than once." }
        $out[$key] = $Table[$k]
    }
    return $out
}

function Get-UagVcMappedCredential {
    # The credential the table holds for a vCenter Server, or nothing: the
    # entry of its 'host:port' first, else the entry of its 'host'. The host
    # is compared without regard to letter case. Reads only.
    param([AllowEmptyString()][string]$VcHost, [int]$Port = 443)
    $h = ([string]$VcHost).Trim().ToLowerInvariant()
    if (-not $h -or $null -eq $script:UagVcCredByHost -or $script:UagVcCredByHost.Count -eq 0) { return $null }
    if ($Port -lt 1) { $Port = 443 }
    if ($script:UagVcCredByHost.ContainsKey("${h}:$Port")) { return $script:UagVcCredByHost["${h}:$Port"] }
    if ($script:UagVcCredByHost.ContainsKey($h)) { return $script:UagVcCredByHost[$h] }
    return $null
}

function Get-UagVcSharedCredentialText {
    # The refusal of the rule on several vCenter servers, in one wording.
    # -Keys: the servers ('host:port') which would take the one default
    # credential; -UserName: its user ('' while it is still to be entered);
    # -InUse: the servers it goes to already, for a server met after the
    # first login. No secret: hosts and a user name.
    param([Parameter(Mandatory)][string[]]$Keys, [AllowEmptyString()][string]$UserName = '', [AllowEmptyCollection()][string[]]$InUse = @())
    $labels = @($Keys | ForEach-Object { Get-UagVcHostLabel -Key $_ })
    $who = if ($UserName) { "the one credential of '$UserName'" } else { 'the one vCenter credential entered at the prompt' }
    $ask = if (Test-UiInteractive) { 'leave -NoGuide out to be asked per server' } else { 'run on a console to be asked per server' }
    $how = "Name each in -VCenterCredentialByHost @{ '$($labels[0])' = `$cred; ... } (the same credential may be given for several), or $ask."
    if (@($InUse).Count -gt 0) {
        $used = @($InUse | ForEach-Object { Get-UagVcHostLabel -Key $_ }) -join ', '
        return "vCenter $($labels -join ', ') would receive $who, in use for $used already. $how Nothing was sent to vCenter $($labels -join ', ')."
    }
    return "$($labels.Count) vCenter servers ($($labels -join ', ')) would receive $who. $how Nothing was sent to any vCenter."
}

function Confirm-UagVcHostCredential {
    # The question of the rule for one vCenter Server (-Key, 'host:port'):
    # vCenter <host>: use the credential of '<user>' here? (yes/no). The
    # whole word yes maps the server to -Offer for this run. A no, and no
    # usable answer (Read-UiYesNo -Explicit: a closed input, or
    # $script:UiAskLimit attempts, are taken as no), asks for a credential
    # for this server alone and maps it; no credential entered stops the run.
    # The caller has checked a question may be asked (Test-UagGuide).
    # -OfferIsDefault: -Offer is the default credential of the run, so a yes
    # also counts the server among those the default goes to. -Late: the
    # server was met after the first login (the wording of the stop).
    # Returns the credential now mapped to the server.
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][pscredential]$Offer, [AllowEmptyString()][string]$UserHint = '', [switch]$OfferIsDefault, [switch]$Late)
    $label = Get-UagVcHostLabel -Key $Key
    if (Read-UiYesNo -Prompt "vCenter ${label}: use the credential of '$($Offer.UserName)' here?" -Explicit) {
        $script:UagVcCredByHost[$Key] = $Offer
        if ($OfferIsDefault) { $script:UagVcDefaultHosts[$Key] = $true }
        return $Offer
    }
    $own = Read-UiCredential -Message "vCenter $label (the credential of this vCenter Server alone, for this run)" -UserName $UserHint
    if (-not $own) { throw "No vCenter credential entered for $label. Nothing was sent to $(if ($Late) { "vCenter $label" } else { 'any vCenter' })." }
    Register-Secret $own.GetNetworkCredential().Password
    $script:UagVcCredByHost[$Key] = $own
    return $own
}

function Resolve-UagVcCredential {
    # The credential for one vCenter Server: the one the table holds for the
    # host (-VCenterCredentialByHost and the answers of this run), else
    # -Default (-VCenterCredential, or the one prompted for), else nothing.
    # Without -Default the function only reads the table.
    # Inside a run of main ($script:UagVcRuleOn) the default goes to a server
    # only once the rule allowed it: the first server taking it is noted, and
    # every further one is asked about on a console (Confirm-UagVcHost
    # Credential) or refused with nothing sent to it, so a vCenter no host
    # list named before the first login never receives the default
    # credential in silence.
    param([AllowEmptyString()][string]$VcHost, [int]$Port = 443, [pscredential]$Default)
    $mapped = Get-UagVcMappedCredential -VcHost $VcHost -Port $Port
    if ($mapped) { return $mapped }
    if (-not $Default) { return $null }
    if (-not $script:UagVcRuleOn -or -not ([string]$VcHost).Trim()) { return $Default }
    $key = ConvertTo-UagVcHostKey -VcHost $VcHost -Port $Port
    if ($script:UagVcDefaultHosts.ContainsKey($key)) { return $Default }
    if ($script:UagVcDefaultHosts.Count -eq 0) { $script:UagVcDefaultHosts[$key] = $true; return $Default }
    $inUse = @($script:UagVcDefaultHosts.Keys | Sort-Object)
    if (-not (Test-UagGuide)) { throw (Get-UagVcSharedCredentialText -Keys @($key) -UserName ([string]$Default.UserName) -InUse $inUse) }
    Write-UiText "  vCenter $(Get-UagVcHostLabel -Key $key) was not among the vCenter servers named before the first login; the credential of '$($Default.UserName)' is in use for $(@($inUse | ForEach-Object { Get-UagVcHostLabel -Key $_ }) -join ', ')."
    return (Confirm-UagVcHostCredential -Key $key -Offer $Default -OfferIsDefault -Late)
}

function Invoke-UagVcCredentialRule {
    # The rule on several vCenter servers, applied where the host list of a
    # run is complete and before the first login. -Targets: the servers the
    # run names ('host:port', or 'host'); -Default: the one default
    # credential, when the run has one already; -UserHints: 'host:port' ->
    # the user name the INI's target carries, offered at a credential prompt.
    # The servers the table holds are settled. Of the others:
    # - one in all: nothing is asked and nothing is refused; the server is
    #   noted as the one the default goes to (every run of one vCenter);
    # - two or more, on a console (Test-UagGuide): one question per server
    #   (Confirm-UagVcHostCredential). With no default yet, the credential of
    #   the first server is asked for and offered to the others;
    # - two or more with no console, or with -NoGuide: the run stops, naming
    #   the servers and the parameter. With no default and no console
    #   nothing can be sent, so nothing is refused here: the step needing a
    #   credential says so.
    # -DefaultOnly: no credential is asked for when the run has no default
    # (Verify never prompts for one; a run with -NoVCenterCheck needs none
    # before its apply). The dry run applies the rule as the apply does.
    param([AllowEmptyCollection()][string[]]$Targets = @(), [pscredential]$Default, [hashtable]$UserHints = @{}, [switch]$DefaultOnly)
    $keys = [System.Collections.Generic.List[string]]::new()
    $unmapped = [System.Collections.Generic.List[string]]::new()
    foreach ($t in @($Targets)) {
        $a = ConvertTo-UagVCenterAddress -Text ([string]$t)
        if (-not $a) { continue }
        $k = ConvertTo-UagVcHostKey -VcHost ([string]$a.HostName) -Port ([int]$a.Port)
        if ($keys.Contains($k)) { continue }
        $keys.Add($k)
        if (-not (Get-UagVcMappedCredential -VcHost ([string]$a.HostName) -Port ([int]$a.Port))) { $unmapped.Add($k) }
    }
    $open = @($unmapped | Where-Object { -not $script:UagVcDefaultHosts.ContainsKey($_) })
    if ($open.Count -eq 0) { return }
    $inUse = @($script:UagVcDefaultHosts.Keys | Sort-Object)
    if (($inUse.Count + $open.Count) -le 1) { $script:UagVcDefaultHosts[$open[0]] = $true; return }
    $hints = if ($UserHints) { $UserHints } else { @{} }
    $hint = { param([string]$k) if ($hints.ContainsKey($k)) { return [string]$hints[$k] }; return '' }
    $lead = "  This run names $($inUse.Count + $open.Count) vCenter servers without a credential of their own ($(@(@($inUse) + @($open) | ForEach-Object { Get-UagVcHostLabel -Key $_ }) -join ', ')): each is asked for before a login to it."
    if ($Default) {
        if (-not (Test-UagGuide)) {
            if ($inUse.Count -gt 0) { throw (Get-UagVcSharedCredentialText -Keys $open -UserName ([string]$Default.UserName) -InUse $inUse) }
            throw (Get-UagVcSharedCredentialText -Keys $open -UserName ([string]$Default.UserName))
        }
        Write-UiText $lead
        foreach ($k in $open) { $null = Confirm-UagVcHostCredential -Key $k -Offer $Default -UserHint (& $hint $k) -OfferIsDefault -Late:($inUse.Count -gt 0) }
        return
    }
    if ($DefaultOnly) { return }
    if (Test-UagGuide) {
        Write-UiText $lead
        $offer = $null
        foreach ($k in $open) {
            if ($offer) { $null = Confirm-UagVcHostCredential -Key $k -Offer $offer -UserHint (& $hint $k) -Late:($inUse.Count -gt 0); continue }
            $offer = Read-UiCredential -Message "vCenter $(Get-UagVcHostLabel -Key $k) (the credential of this vCenter Server; it is offered for the others next)" -UserName (& $hint $k)
            if (-not $offer) { throw "No vCenter credential entered for $(Get-UagVcHostLabel -Key $k). Nothing was sent to $(if ($inUse.Count -gt 0) { 'it' } else { 'any vCenter' })." }
            Register-Secret $offer.GetNetworkCredential().Password
            $script:UagVcCredByHost[$k] = $offer
        }
        return
    }
    if (Test-UiInteractive) {
        if ($inUse.Count -gt 0) { throw (Get-UagVcSharedCredentialText -Keys $open -InUse $inUse) }
        throw (Get-UagVcSharedCredentialText -Keys $open)
    }
}

function Test-UagVcCredential {
    # $true when the run holds a vCenter credential for a plan's vCenter: the
    # default (-Default), else an entry of the table for the host of the
    # plan's target. Reads only: nothing is asked and nothing is refused
    # here (Resolve-UagVcCredential does both, where the credential is used).
    param($Plan, [pscredential]$Default)
    if ($Default) { return $true }
    $ti = Get-UagProp $Plan 'TargetInfo'
    if (-not $ti) { return $false }
    return ($null -ne (Get-UagVcMappedCredential -VcHost ([string](Get-UagProp $ti 'HostName')) -Port ([int](Get-UagProp $ti 'Port'))))
}

function Get-UagVcUnusedKeys {
    # The keys of the per-host table naming none of -Targets ('host:port'),
    # for the note on a host no selected row names (a mistyped host would
    # leave its server to the default credential): a 'host' key serves every
    # port of the host, a 'host:port' key this one target.
    param([AllowEmptyCollection()][string[]]$Targets = @())
    $named = @($Targets | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() })
    return @($script:UagVcCredByHost.Keys | Sort-Object | Where-Object {
        $k = [string]$_
        $k -notin $named -and @($named | Where-Object { $_.StartsWith("${k}:") }).Count -eq 0
    })
}

function Get-UagLaunchCredential {
    # The credential whose password goes into the launch copy of a plan's INI
    # (Write-UagLaunchIni): the one of the host in the plan's target. Nothing
    # when no launch copy is written: -OvfToolPrompts leaves the password to
    # ovftool, a target carrying a password of its own needs none, a plan
    # without a vi:// target names no vCenter, or the run holds no credential
    # for this vCenter.
    param($Plan, [Parameter(Mandatory)][hashtable]$Context)
    if ($Context['OvfToolPrompts']) { return $null }
    $ti = Get-UagProp $Plan 'TargetInfo'
    if (-not $ti -or [bool](Get-UagProp $ti 'HasPassword')) { return $null }
    return (Resolve-UagVcCredential -VcHost ([string](Get-UagProp $ti 'HostName')) -Port ([int](Get-UagProp $ti 'Port')) -Default $Context['VcCred'])
}

function Get-UagCheckVCenter {
    # The -VCenter argument of Test-UagDeployed for a plan (check 1 after a
    # deploy): HostName, Port, VmName and Credential, the credential of the
    # host in the plan's target. Nothing with -NoVCenterCheck, for a plan
    # without a vi:// target, or when the run holds no credential for this
    # vCenter (check 1 then reads not run).
    #
    # 0.11.7: with the run folder in the context
    # (RunDir) the table carries what tells the VM of the deployment apart
    # (Get-UagDeployedVmInput: VmId and VmRecordName of a current record
    # newVm, Exclude, Seen) and ScopePlan, the plan whose folder check 1
    # resolves once, in this process, when several VMs carry the name. A
    # context without it gives the table of 0.11.6.
    param($Plan, [Parameter(Mandatory)][hashtable]$Context)
    if ($Context['NoVCenterCheck']) { return $null }
    $ti = Get-UagProp $Plan 'TargetInfo'
    if (-not $ti) { return $null }
    $h = [string](Get-UagProp $ti 'HostName'); $p = [int](Get-UagProp $ti 'Port')
    $cred = Resolve-UagVcCredential -VcHost $h -Port $p -Default $Context['VcCred']
    if (-not $cred) { return $null }
    $t = @{ HostName = $h; Port = $p; Credential = $cred; VmName = $Plan.VmName }
    if ($Context.ContainsKey('RunDir') -and $Context['RunDir'] -and [string](Get-UagProp $Plan 'Name')) {
        $in = Get-UagDeployedVmInput -Plan $Plan -State (Get-UagState -RunDir ([string]$Context['RunDir']) -Name ([string]$Plan.Name)) -AllowOverwrite:([bool]$Context['AllowOverwrite'])
        $t['VmId'] = [string]$in.RecordId; $t['VmRecordName'] = [string]$in.RecordName; $t['Exclude'] = @($in.Exclude); $t['Seen'] = $in.Seen; $t['ScopePlan'] = $Plan
    }
    return $t
}

function Get-UagDeployedVmInput {
    # What tells the VM of a deployment apart past its child (0.11.7), for Find-UagDeployedVm: RecordId
    # and RecordName (a current record newVm, Get-UagNewVmRecord), Exclude
    # (the old VM of the row: oldVm.id, else the id the pre-flight put on
    # the plan) and Seen (the record nameSeen when it applies,
    # Get-UagNameSeenRecord). The old VM is not left out when OVF Tool was
    # told to replace it (its id among the replaceable ids of nameSeen or
    # on OverwriteVmIds, or -AllowOverwrite with the replacement under its
    # own name and no record), since --overwrite may keep the id. Pure but
    # for the state given.
    param($Plan, $State, [switch]$AllowOverwrite)
    $nv = Get-UagNewVmRecord -State $State -Plan $Plan
    $seen = Get-UagNameSeenRecord -State $State -Plan $Plan
    $o = if ($null -ne $State) { Get-UagProp $State 'oldVm' } else { $null }
    $oldId = if ($null -ne $o) { [string](Get-UagProp $o 'id') } else { '' }
    if (-not $oldId) { $oldId = [string](Get-UagProp $Plan 'OldVmId') }
    $replaced = @(@(if ($null -ne $seen) { $seen.Replaceable }) + @(Get-UagProp $Plan 'OverwriteVmIds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $oldName = if ($null -ne $o) { [string](Get-UagProp $o 'name') } else { [string](Get-UagProp $Plan 'OldVmOriginalName') }
    $sameUnrecorded = ($AllowOverwrite -and $null -eq $seen -and $oldName -and [string](Get-UagProp $Plan 'VmName') -ieq $oldName)
    $ex = @(if ($oldId -and $oldId -notin $replaced -and -not $sameUnrecorded) { $oldId })
    return [pscustomobject]@{ RecordId = $(if ($null -ne $nv) { [string]$nv.Id } else { '' }); RecordName = $(if ($null -ne $nv) { [string]$nv.Name } else { '' }); Exclude = @($ex); Seen = $seen }
}

function Get-UagRunVcTargets {
    # The vCenter servers the selected rows of a run name, before any login:
    # the host of each INI's target= line and, for an INI naming none,
    # -VCenter (the vCenter of the placement discovery; '' when it is not
    # used). On a resume (-RunDir) the prepared INI of a row stands in for an
    # INI without a target: it holds the target the run built. Only host and
    # port are returned, never the password a target= may carry. Returns
    # Targets ('host:port', in the order of the rows, each once) and Users
    # ('host:port' in lower case -> the user name of the first target naming
    # the server, for a credential prompt).
    param([AllowEmptyCollection()][object[]]$Rows = @(), [string]$IniRoot = '', [string]$VCenter = '', [string]$RunDir = '')
    $targets = [System.Collections.Generic.List[string]]::new()
    $users = @{}
    # The target as the plan of the row reads it: [General] target through the
    # module's reader (a ';target=' line is data to the module), so the list
    # names the host the logins and the launch copy go to. An INI the reader
    # fails on is read for a line starting with 'target=' (0.10.1).
    # 0.10.8: with the edits of the row applied (-row: an override column may set target).
    $targetOf = {
        param([string]$path, $row)
        $ini0 = $null
        try { $ini0 = if ($null -ne $row) { Get-UagRowIni -Row $row -IniPath $path } else { ConvertFrom-UagDeployIni $path } } catch { $ini0 = $null }
        if ($null -ne $ini0) { return ([string](Get-UagSectionValue -Ini $ini0 -Section 'General' -Key 'target')).Trim() }
        try { foreach ($l0 in (Get-Content -LiteralPath $path -Encoding utf8)) { if ($l0 -match '^target=(.+)$') { return ([string]$Matches[1]).Trim() } } } catch { $null = $_ }
        return ''
    }
    foreach ($r0 in @($Rows)) {
        # 0.11.0: the INI main resolved for the row (a kept INI, or the export it deploys from).
        $p0 = Get-UagRowIniPath -Row $r0 -IniRoot $IniRoot
        if (-not $p0) { continue }
        $t0 = [string](& $targetOf $p0 $r0)
        if (-not $t0 -and $RunDir -and [string](Get-UagProp $r0 'Name')) {
            try {
                $dir0 = Join-Path (Join-Path $RunDir 'deploy') (ConvertTo-UagFileToken -Value ([string]$r0.Name))
                foreach ($f0 in @(Get-ChildItem -LiteralPath $dir0 -Filter '*.prepared.ini' -File -ErrorAction SilentlyContinue)) { if (-not $t0) { $t0 = [string](& $targetOf $f0.FullName $null) } }
            } catch { $null = $_ }
        }
        $ti0 = if ($t0) { Get-UagTargetInfo -Target $t0 } else { $null }
        $hp = ''
        if ($ti0) {
            $hp = "$($ti0.HostName):$($ti0.Port)"
            $key = $hp.ToLowerInvariant()
            if ($ti0.User -and -not $users.ContainsKey($key)) { try { $users[$key] = [uri]::UnescapeDataString([string]$ti0.User) } catch { $null = $_ } }
        } elseif ($VCenter) {
            $a0 = ConvertTo-UagVCenterAddress -Text $VCenter
            if ($a0) { $hp = "$($a0.HostName):$($a0.Port)" }
        }
        if ($hp -and @($targets | Where-Object { $_ -ieq $hp }).Count -eq 0) { $targets.Add($hp) }
    }
    return [pscustomobject]@{ Targets = @($targets); Users = $users }
}

function Open-UagVCenterForPlan {
    # A vCenter API session for a plan's target (the host of its target=
    # locator) with the credential of this host: the one the table of
    # -VCenterCredentialByHost holds for it, else -Credential, the default
    # credential of the run (Resolve-UagVcCredential). The caller closes it.
    # Returns VcHost, Port and Token.
    param([Parameter(Mandatory)]$Plan, [pscredential]$Credential)
    if (-not $Plan.TargetInfo) { throw "the INI of $($Plan.Name) names no vCenter in target=" }
    $h = [string]$Plan.TargetInfo.HostName; $p = [int]$Plan.TargetInfo.Port
    $use = Resolve-UagVcCredential -VcHost $h -Port $p -Default $Credential
    if (-not $use) { throw "no vCenter credential for $h in this run (-VCenterCredential, or -VCenterCredentialByHost)" }
    return [pscustomobject]@{ VcHost = $h; Port = $p; Token = (Get-UagVCenterSession -VcHost $h -Port $p -Credential $use) }
}

function Get-UagOldVmName {
    # The vCenter name of the appliance being replaced: the VmName column,
    # else the row's Name.
    param([Parameter(Mandatory)]$Row)
    $v = [string](Get-UagProp $Row 'VmName')
    if ($v) { return $v.Trim() }
    return [string]$Row.Name
}

function Get-UagRowVmName {
    # The name the VM of a row's deployment carries (0.10.7): the NewName
    # column of the workbook when it is filled, else the name of the INI
    # ([General] name). Deploy and Cycle write a differing NewName into the
    # prepared INI (Get-UagPreparedIni); Verify looks for the VM under it.
    param($Row, [AllowEmptyString()][string]$IniName = '')
    $n = ([string](Get-UagProp $Row 'NewName')).Trim()
    if ($n) { return $n }
    return [string]$IniName
}

function Get-UagRowIniEdits {
    # The keys a workbook row sets in the INI it deploys from, in the order
    # they are applied (0.10.8). Pure. First [General] name from the NewName
    # column when it differs from the name of the INI (0.10.7; compared with
    # regard to letter case). Then one entry per override cell of the row
    # (Overrides, Get-UagRowOverrides) whose value differs from the value the
    # INI holds. -Ini is the parsed INI of the administrator's file ($null:
    # every edit is returned). Returns Kind ('NewName' or 'Override'),
    # Section, Key, Value, Origin (the text of the records: the run log and
    # the state file), and Source and Detail (0.11.5: the same facts for the
    # block of the plan, the group heading and the words in parentheses behind
    # the value; see Get-UagPreparedLines). The origin of an override names
    # the value it replaces, with the user information of a URL hidden; never
    # for target, which may carry a password in the administrator's INI.
    param($Row, $Ini)
    $out = [System.Collections.Generic.List[object]]::new()
    $src = $Ini
    $have = { param([string]$s, [string]$k) if ($null -eq $src) { return '' } return [string](Get-UagSectionValue -Ini $src -Section $s -Key $k) }
    $iniName = & $have 'General' 'name'
    $newName = ([string](Get-UagProp $Row 'NewName')).Trim()
    if ($newName -and $newName -cne $iniName) {
        $out.Add([pscustomobject]@{ Kind = 'NewName'; Section = 'General'; Key = 'name'; Value = $newName
                                    Origin = $(if ($iniName) { "the NewName column of the workbook, in place of the INI's own name '$iniName'" } else { 'the NewName column of the workbook (the INI names no VM)' })
                                    Source = 'the NewName column'; Detail = $(if ($iniName) { "the INI says $iniName" } else { 'the INI names no VM' }) })
    }
    # A cell the row contract refuses (Get-UagOverrideProblem) and the second column naming a
    # key already named are left out: the contract reports them, and nothing of them travels.
    $seen = @{}
    foreach ($o in @(Get-UagProp $Row 'Overrides')) {
        if ($null -eq $o) { continue }
        $sec = [string]$o.Section; $key = [string]$o.Key; $val = [string]$o.Value
        $id = "$sec`n$key".ToLowerInvariant()
        if ($seen.ContainsKey($id) -or (Get-UagOverrideProblem -Override $o)) { continue }
        $seen[$id] = $true
        $old = & $have $sec $key
        if ($old -ceq $val) { continue }
        $where = if (-not $old) { ' (the INI holds no value)' } elseif ($key -ieq 'target') { ", in place of the INI's own value" } else { ", in place of the INI's own '$(Hide-UagUrlUserInfo $old -Value)'" }
        $said = if (-not $old) { 'the INI holds no value' } elseif ($key -ieq 'target') { 'the INI holds a value of its own, not shown here' } else { "the INI says $(Hide-UagUrlUserInfo $old -Value)" }
        $out.Add([pscustomobject]@{ Kind = 'Override'; Section = $sec; Key = $key; Value = $val; Origin = "the column $([string]$o.Header) of the workbook$where"
                                    Source = "the workbook column $([string]$o.Header)"; Detail = $said })
    }
    return @($out)
}

function Get-UagRowIni {
    # The INI a workbook row deploys from, as the module would read it, with
    # the edits of the row applied in memory (Get-UagRowIniEdits: the NewName
    # column and the override columns; 0.10.8). The checks which read an INI
    # before a plan exists use it, so they judge what the row would deploy:
    # two rows on one name or address (Get-UagDeployConflicts), the vCenter
    # servers of a run (Get-UagRunVcTargets) and -Mode Verify. No vCenter
    # call, no question, nothing written. The vSphere keys the placement
    # discovery would fill are NOT filled here: they come from vCenter at
    # deploy time. Throws as the module's reader does on an INI it cannot
    # read; an edit which cannot be applied (a line break in a value) is
    # left out, the row contract and the preparation report it.
    param($Row, [Parameter(Mandatory)][string]$IniPath)
    $lines = [string[]](Split-UagIniText -Text (Read-UagIniText -Path $IniPath))
    $ini = ConvertFrom-UagIniLines -Lines $lines
    foreach ($ed in @(Get-UagRowIniEdits -Row $Row -Ini $ini)) {
        try { $lines = [string[]](Set-UagIniLineValue -Lines $lines -Section ([string]$ed.Section) -Key ([string]$ed.Key) -Value ([string]$ed.Value)).Lines } catch { $null = $_ }
    }
    return (ConvertFrom-UagIniLines -Lines $lines)
}

function Write-UagLaunchIni {
    # The vCenter password never lives in the operator's INI. For the child,
    # a copy of the INI goes into the restricted run folder with the password
    # percent-encoded inside target= (ovftool decodes %XX in a locator; a
    # user name already in target= is kept, else the credential's). The copy
    # is deleted the moment the child ends.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][pscredential]$Credential,
          [Parameter(Mandatory)][string]$OutDir, [Parameter(Mandatory)][string]$SafeVm)
    $plain = $Credential.GetNetworkCredential().Password
    $enc = [uri]::EscapeDataString($plain)
    Register-Secret $plain
    Register-Secret $enc
    $out = foreach ($l in [IO.File]::ReadAllLines($Path)) {
        if ($l -match '^(?<lead>\s*)target=vi://(?<auth>[^/]*)(?<rest>/.*)?$') {
            $lead = [string]$Matches['lead']; $auth = $Matches['auth']; $rest = [string]$Matches['rest']
            $at = $auth.LastIndexOf('@')
            $user = if ($at -ge 0) { $auth.Substring(0, $at) } else { [uri]::EscapeDataString($Credential.UserName) }
            $hostPort = if ($at -ge 0) { $auth.Substring($at + 1) } else { $auth }
            $colon = $user.IndexOf(':'); if ($colon -ge 0) { $user = $user.Substring(0, $colon) }
            "${lead}target=vi://${user}:${enc}@${hostPort}${rest}"
        } else { $l }
    }
    # 0.10.1: the copy goes only into a folder restricted to the current user.
    # The folder of the row is restricted again here (Protect-RunFolder); when
    # this fails (a share where the access list or chmod is refused, so the run folder
    # was never restricted either), the copy goes into a private folder of its
    # own under the system's temporary folder (New-UagPrivateTempDir), never
    # into the unrestricted run folder. Remove-UagLaunchIni deletes the copy
    # and such a folder.
    $dir = $OutDir
    if (Protect-RunFolder -Path $OutDir) { $dir = New-UagPrivateTempDir }
    $dest = Join-Path $dir "$SafeVm.launch.ini"
    [IO.File]::WriteAllLines($dest, [string[]]$out, [Text.UTF8Encoding]::new($false))
    $plain = $null; $enc = $null
    return $dest
}

function New-UagPrivateTempDir {
    # A new folder under the system's temporary folder, created for the
    # current user alone (on macOS and Linux with the mode 700 at creation,
    # so no other account can open it in between; on Windows restricted by
    # Protect-RunFolder). Throws when it cannot be restricted: the launch
    # copy is then not written at all. Returns the path.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'a private folder for the launch copy, part of a launch the caller confirmed')]
    param([string]$Prefix = 'uag-launchcopy-')
    $dir = Join-Path ([IO.Path]::GetTempPath()) ($Prefix + [guid]::NewGuid().ToString('n'))
    if ($IsWindows) { $null = [IO.Directory]::CreateDirectory($dir) }
    else { $null = [IO.Directory]::CreateDirectory($dir, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute') }
    $w = Protect-RunFolder -Path $dir
    if ($w) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        throw "no folder restricted to the current user for the launch copy with the vCenter password: $w"
    }
    return $dir
}

function Remove-UagLaunchIni {
    # A launch copy deleted, and with it its private folder under the
    # system's temporary folder when Write-UagLaunchIni had to use one (a
    # folder named uag-launchcopy-*, emptied by this deletion). Best effort.
    # Never skipped by -WhatIf: the copy holds the vCenter password.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'deletes a copy holding a secret; never to be skipped')]
    param([AllowEmptyString()][string]$Path)
    if (-not $Path) { return }
    Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    $parent = Split-Path -Parent $Path
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    if ($parent -and (Split-Path -Leaf $parent) -like 'uag-launchcopy-*' -and ([IO.Path]::GetFullPath((Split-Path -Parent $parent)).TrimEnd([IO.Path]::DirectorySeparatorChar)) -eq $tempRoot) {
        if (@(Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $parent -Force -ErrorAction SilentlyContinue }
    }
}

function Protect-UagFile {
    # Rewrite a text file with every registered secret masked (transcripts
    # and ovftool logs copied into the run folder).
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    try {
        $t = [IO.File]::ReadAllText($Path)
        $m = Protect-Text $t
        if ($m -cne $t) { [IO.File]::WriteAllText($Path, $m, [Text.UTF8Encoding]::new($false)) }
    } catch { Write-RowWarning "could not scrub ${Path}: $($_.Exception.Message)" }
}

function Get-UagOmnissaDir {
    # Where uagdeploy writes <name>.cfg (psm1 SetUp, lines 7058-7070).
    if ($IsWindows) { return (Join-Path $env:APPDATA 'Omnissa') }
    return '/tmp/Omnissa'
}

function Protect-UagOmnissaDir {
    # macOS and Linux: uagdeploy.ps1 writes <name>.cfg, the settings of the
    # new appliance with their passwords in clear, into /tmp/Omnissa for as
    # long as OVF Tool runs, and makes this folder readable by every user of
    # the computer. The script makes it first, for the current user alone, or
    # closes it when it is this user's. A folder of somebody else, or a link,
    # is left as it is: the text returned says so, once per process. '' when
    # the folder is closed (and on Windows, where it lies in the profile of
    # the user). A folder of somebody else this user cannot write into is
    # another matter (Get-UagOmnissaDirProblem). Never throws.
    param([string]$Path = (Get-UagOmnissaDir), [bool]$OnWindows = [bool]$IsWindows)
    if ($OnWindows) { return '' }
    $mode = [IO.UnixFileMode]'UserRead, UserWrite, UserExecute'
    $why = ''
    try {
        if (-not (Test-Path -LiteralPath $Path)) { $null = [IO.Directory]::CreateDirectory($Path, $mode) }
        $item = Get-Item -LiteralPath $Path -Force
        if ([string](Get-UagProp $item 'LinkType')) { $why = 'it is a link' }
        elseif ([string](Get-UagProp $item 'User') -cne [Environment]::UserName) { $why = "it belongs to the user '$([string](Get-UagProp $item 'User'))'" }
        elseif ([IO.File]::GetUnixFileMode($Path) -ne $mode) { [IO.File]::SetUnixFileMode($Path, $mode) }
    } catch { $why = [string]$_.Exception.Message }
    if (-not $why) { return '' }
    return "the folder $Path is not closed to other users of this computer ($($why.TrimEnd('.'))). uagdeploy.ps1 writes <name>.cfg there while OVF Tool runs, and this file holds the settings of the new appliance with their passwords in clear. Remove the folder, or run the script on a computer nobody else signs in to"
}

function Get-UagOmnissaDirProblem {
    # macOS and Linux: '' or why uagdeploy.ps1 cannot write <name>.cfg on this
    # computer. The folder is one for every user of it, so the first user who
    # deploys owns it, and the child of another user ends at its first write;
    # in place the old appliance is shut down by then. Read before anything is
    # done, and changes nothing: a folder missing is made later. A right of
    # the group is taken as given. Never throws.
    param([string]$Path = (Get-UagOmnissaDir), [bool]$OnWindows = [bool]$IsWindows, [string]$UserName = [Environment]::UserName)
    if ($OnWindows -or $UserName -ceq 'root') { return '' }
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return '' }
        $owner = [string](Get-UagProp (Get-Item -LiteralPath $Path -Force) 'User')
        if (-not $owner -or $owner -ceq $UserName) { return '' }
        if ([int]([IO.File]::GetUnixFileMode($Path) -band [IO.UnixFileMode]'GroupWrite, OtherWrite') -ne 0) { return '' }
        return "the folder $Path belongs to the user '$owner', and '$UserName' cannot write into it: uagdeploy.ps1 writes the settings of a new appliance there while OVF Tool runs, so every deployment of this user would stop there. Have '$owner' or an administrator of this computer delete the folder, or run the script on another computer"
    } catch { return '' }
}

function Write-UagOmnissaDirWarning {
    # The text of Protect-UagOmnissaDir on the console and in the error log, once per process.
    $text = Protect-UagOmnissaDir
    if (-not $text -or $script:UagOmnissaDirSaid) { return }
    $script:UagOmnissaDirSaid = $true
    Write-UiNote "  [warn] $text."
    Write-ErrorEntry -Quiet -Stage 'deploy' -Message $text
}
$script:UagOmnissaDirSaid = $false

function Get-UagChildCommand {
    # The child's command text. Every secret is read from an environment
    # variable inside the child; -ceipEnabled false is named.
    # With -Titled (a child in its own window, 0.9.0) the command first
    # names the window after the VM and the INI, so the operator finds the
    # window asking for a prompt; the title holds no secret and nothing else
    # in the command changes. With -NoSslVerify (0.10.0) the stock script's own switch
    # -noSSLVerify ends the call: uagdeploy.ps1 26.09 declares it (line 17)
    # and hands --noSSLVerify to OVF Tool for the source check and the deploy
    # (lines 155-156 and 436-437), so OVF Tool accepts the vCenter
    # certificate without a fingerprint question. The caller decides, and
    # gives the switch only when the script in use declares the parameter
    # (Test-UagScriptParameter): a script with a plain parameter block takes
    # an undeclared -name without an error and ignores it, so the caller's
    # note is the only sign of a package without the switch.
    # 0.10.1: the transcript path and the window title are no text of the
    # command any more: the child reads them from UAG_TRANSCRIPT and
    # UAG_WINDOW_TITLE (Set-UagChildEnvironment sets them with the other
    # UAG_* variables; neither holds a secret). Before, both were written
    # into the command between single quotes with only the ASCII quote
    # doubled, and PowerShell also ends a single-quoted text at U+2018 to
    # U+201B: an INI name or a folder name holding such a quote ended the
    # text early, and the rest ran as code inside the child, where every
    # UAG_* secret is readable. Now no value of the run is part of the
    # command. -Titled: the child names its window from UAG_WINDOW_TITLE (a
    # child in its own window).
    # 0.11.8: -NewAdminUserPwd passes the stock script's -newAdminUserPwd
    # (uagdeploy.ps1 26.09 line 19) from UAG_ADMINUSER_PWD, the passwords of
    # the [AdminUserN] users of the row's INI as user:password;user:password;
    # the value never enters the command, only the name of the variable does.
    param([string[]]$UemKinds, [switch]$Titled, [switch]$NoSslVerify, [switch]$NewAdminUserPwd)
    $call = '& $env:UAG_DEPLOY_SCRIPT -iniFile $env:UAG_INI -ceipEnabled false -rootPwd $env:UAG_ROOT_PWD -adminPwd $env:UAG_ADMIN_PWD'
    $map = @{ Airwatch = @('UAG_AW_PWD', 'awAPIServerPwd'); AirwatchTunnelGateway = @('UAG_AWTG_PWD', 'awTunnelGatewayAPIServerPwd')
              AirwatchContentGateway = @('UAG_AWCG_PWD', 'awCGAPIServerPwd'); AirwatchSecureEmailGateway = @('UAG_AWSEG_PWD', 'awSEGAPIServerPwd') }
    foreach ($k in $UemKinds) { if ($map.ContainsKey($k)) { $call += " -$($map[$k][1]) `$env:$($map[$k][0])" } }
    if ($NewAdminUserPwd) { $call += ' -newAdminUserPwd $env:UAG_ADMINUSER_PWD' }
    if ($NoSslVerify) { $call += ' -noSSLVerify' }
    $title = ''
    if ($Titled) { $title = 'try { $Host.UI.RawUI.WindowTitle = [string]$env:UAG_WINDOW_TITLE } catch { }; ' }
    return ($title + "`$ErrorActionPreference = 'Continue'; " +
            "try { Start-Transcript -LiteralPath `$env:UAG_TRANSCRIPT -Force | Out-Null } catch { Write-Host ('Transcript failed: ' + `$_.Exception.Message); exit 3 }; " +
            "`$global:LASTEXITCODE = 0; try { $call; `$c = `$LASTEXITCODE } catch { Write-Error `$_; `$c = 1 }; " +
            "Stop-Transcript | Out-Null; exit `$c")
}

function Get-UagScriptParameterNames {
    # The parameter names a script file declares in its parameter block,
    # read with the PowerShell parser: the file is parsed as text, never
    # executed and never loaded (uagdeploy.ps1 stays Omnissa's). A file not
    # found, or one without a parameter block, gives an empty list.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $tokens = $null; $errors = $null; $ast = $null
    try { $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $Path).ProviderPath, [ref]$tokens, [ref]$errors) } catch { return @() }
    if ($null -eq $ast -or $null -eq $ast.ParamBlock) { return @() }
    return @($ast.ParamBlock.Parameters | ForEach-Object { [string]$_.Name.VariablePath.UserPath })
}

function Test-UagScriptParameter {
    # $true when the script file declares the parameter (the name without
    # its dash, any letter case): the test before -noSSLVerify is handed to
    # the uagdeploy.ps1 in use.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    return [bool](@(Get-UagScriptParameterNames -Path $Path) -contains $Name.TrimStart('-'))
}

function Get-UagChildVerdict {
    # Success needs exit code 0 AND the anchored success line of uagdeploy.ps1
    # (line 487) in the transcript. Copies log-<name>.txt and deletes the
    # <name>.cfg uagdeploy leaves behind on an abnormal exit. With
    # -ExitUnknown (a child judged after an interrupted run, 0.9.0: the
    # window closed before this process read its exit code) the exit code is
    # not judged and the anchored line alone decides; the detail names the
    # unknown exit code on a failure.
    param([int]$ExitCode, [string]$TranscriptPath, [string]$VmName, [string]$DeployDir, [string]$RunDir, [string]$SafeVm, [switch]$ExitUnknown)
    $ok = $false; $why = ''
    $unknown = 'exit code unknown (the window closed before the parent read it)'
    if (-not $ExitUnknown -and $ExitCode -eq 3) { $why = 'the child could not start its transcript; uagdeploy.ps1 did not run' }
    elseif (-not (Test-Path -LiteralPath $TranscriptPath)) { $why = "no transcript at $TranscriptPath$(if ($ExitUnknown) { "; $unknown" })" }
    else {
        $text = Get-Content -LiteralPath $TranscriptPath -Raw
        $pattern = '(?m)^UAG virtual appliance ' + [regex]::Escape($VmName) + ' deployed successfully\s*$'
        $linePresent = ($text -match $pattern)
        if ($ExitUnknown) {
            if ($linePresent) { $ok = $true }
            else { $why = "no `"UAG virtual appliance <name> deployed successfully`" line in the transcript; $unknown" }
        }
        elseif ($ExitCode -eq 0 -and $linePresent) { $ok = $true }
        elseif ($ExitCode -ne 0) { $why = "exit code $ExitCode" }
        else { $why = 'exit code 0 but no "UAG virtual appliance <name> deployed successfully" line (uagdeploy.ps1 exits 0 on its own validation errors)' }
    }
    Protect-UagFile -Path $TranscriptPath
    $ovfLog = ''
    $src = Join-Path $DeployDir "log-$VmName.txt"
    if (Test-Path -LiteralPath $src) {
        $ovfLog = Join-Path $RunDir "$SafeVm.ovftool-log.txt"
        try { Copy-Item -LiteralPath $src -Destination $ovfLog -Force; Protect-UagFile -Path $ovfLog } catch { $ovfLog = ''; $why += "; could not copy $src" }
        Protect-UagFile -Path $src   # the package's own log stays in its folder until the next run of the same name
    }
    $cfg = Join-Path (Get-UagOmnissaDir) "$VmName.cfg"
    $cfgNote = ''
    if (Test-Path -LiteralPath $cfg) {
        try { Remove-Item -LiteralPath $cfg -Force; $cfgNote = "deleted $cfg (left behind by uagdeploy; it holds the settings JSON with secrets)" }
        catch { $cfgNote = "COULD NOT DELETE $cfg; it holds the settings JSON with secrets, remove it by hand" }
    }
    return [pscustomobject]@{ Ok = $ok; Why = $why; OvfToolLog = $ovfLog; CfgNote = $cfgNote }
}

function Get-UagTranscriptExcerpt {
    # 0.10.3 (seen live: the child of one member failed in its
    # window with 'exit code 1' and nothing more; the reason, a datastore OVF
    # Tool refused, sat in its transcript, and the window was gone). The lines
    # of a child's transcript which say why it failed: of its last -Tail
    # lines, those naming an error, the last -Max of them, in the order of the
    # file, each cut at -Length characters, none twice.
    #
    # Read only after the verdict of the child: Get-UagChildVerdict scrubbed
    # the file of the secrets of the run. Every line passes the mask and the
    # locator rule again, so a later process reading the file shows no more
    # than the file holds. No line at all for a file which is absent or cannot
    # be read, or when no line names an error: the caller then says what it
    # said before. Nothing here is fatal.
    param([string]$Path, [int]$Tail = 60, [int]$Max = 4, [int]$Length = 240)
    if (-not $Path) { return @() }
    $lines = @()
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
        $lines = @(Get-Content -LiteralPath $Path -Tail $Tail -Encoding utf8 -ErrorAction Stop)
    } catch { return @() }
    $names = '(?i)\b(error|errors|failed|failure|fault|invalid|denied|refused|exception|cannot|could not|unable to|not found|does not exist|timed out)\b'
    $hit = [System.Collections.Generic.List[string]]::new()
    foreach ($raw in $lines) {
        # Colors and control characters of a console never reach a line of this script.
        $l = (([string]$raw -replace '\x1b\[[0-9;?]*[A-Za-z]', '') -replace '[\x00-\x1f\x7f]', ' ').Trim()
        if (-not $l -or $l -notmatch $names) { continue }
        $l = Hide-UagUrlUserInfo -Text (Protect-Text $l)
        if ($l.Length -gt $Length) { $l = $l.Substring(0, $Length).TrimEnd() + ' ...' }
        if (-not $hit.Contains($l)) { $hit.Add($l) }
    }
    return @($hit | Select-Object -Last $Max)
}

function Write-UagTranscriptExcerpt {
    # The lines of Get-UagTranscriptExcerpt on the console, under the [FAILED]
    # line of a child which ran in a window of its own: the window is gone
    # when the line is printed, and 'exit code 1' says nothing of the cause.
    # One line of run.log holds them too. Nothing is printed when the
    # transcript names no error. A child in this console needs none of it:
    # its output was relayed line by line.
    param([string]$Path, [string]$RunDir = '')
    $said = @(Get-UagTranscriptExcerpt -Path $Path)
    if ($said.Count -eq 0) { return }
    Write-UiText '    Its transcript says:'
    foreach ($l in $said) { Write-UiNote "      $l" }
    if ($RunDir) { Write-UagRunLog -RunDir $RunDir -Text "child transcript says: $($said -join ' | ')" }
}

