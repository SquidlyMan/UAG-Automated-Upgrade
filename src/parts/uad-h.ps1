
# =============================================================================
#  SECTION H - Verification: "Deployed" means REST says so. Seven checks:
#  check 1 the VM in vCenter, checks 2 to 6 the appliance, check 7 the applied
#  configuration against the INI's intent (a check with nothing to compare is
#  reported as not run). The readers of the quiesce state, the stats, the
#  version and the service status are the adapters and lifted blocks of
#  section E.
# =============================================================================
# Stats node per edge service identifier. The UEM nodes are the Certificate
# Manager's Get-UagAwEdgeService map (v1.06 lines 3269-3274, seen live on
# 2606 and 2609); VIEW and WEB_REVERSE_PROXY are the 2609 guide's tables
# (viewEdgeServiceStats, webReverseProxyStats). A node absent from the map is
# still found when its identifier child names the service (docs/NOT-YET-PROVEN.md).
$script:UagServiceNodeMap = @{
    VIEW              = @('viewEdgeServiceStats')
    WEB_REVERSE_PROXY = @('webReverseProxyStats', 'webReverseProxyEdgeServiceStats')
    TUNNEL_GATEWAY    = @('airwatchTunnelGatewayStats', 'tunnelEdgeServiceStats', 'airwatchTunnelEdgeServiceStats')
    SEG               = @('segEdgeServiceStats')
    CONTENT_GATEWAY   = @('contentGatewayStats', 'cgEdgeServiceStats')
}

function ConvertTo-UagIniTable {
    # The one matcher behind the two INI readers of this script (0.11.22:
    # ConvertFrom-UagDeployIni for a file, ConvertFrom-UagIniLines for a text
    # in memory), written for it from the reading rules of the deployment
    # package: the plan must show what the package reads. The rules, line by
    # line: a line whose first non-blank character is '#' is a comment; a line
    # '[name]' opens the section 'name' and replaces any section of the same
    # name read before; on every other line, and on a header line too, the
    # first run of letters, digits, '#', '_' and '-' directly followed by '='
    # and one character or more is a key, and the rest of the line, blanks at
    # both ends removed, its value (no trimming around '=': 'name = x' is no
    # key; ';source=x' is the key 'source'; double quotes stay); a later key
    # wins; a key before any header is an error. Section and key names compare
    # without regard to letter case. -Lines: the lines with no line end.
    # tests/IniParity.Tests.ps1 compares the file reader with the module's own
    # on every fixture where the module is present.
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines = @())
    $anyCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    $commentRx = [regex]::new('^\s*#')
    $headerRx = [regex]::new('^\[(.+)\]$')
    $pairRx = [regex]::new('([A-Z0-9#_-]+)=(.+)', $anyCase)
    $result = @{}
    $current = $null
    $lineNo = 0
    foreach ($line in $Lines) {
        $lineNo++
        if ($commentRx.IsMatch($line)) { continue }
        $header = $headerRx.Match($line)
        if ($header.Success) {
            $current = $header.Groups[1].Value
            $result[$current] = @{}
        }
        $pair = $pairRx.Match($line)
        if (-not $pair.Success) { continue }
        if ($null -eq $current) { throw "INI line ${lineNo}: a key before the first section header" }
        $result[$current][$pair.Groups[1].Value] = $pair.Groups[2].Value.Trim()
    }
    return $result
}

function ConvertFrom-UagDeployIni {
    # An INI file as the deployment package reads it: section -> key -> value
    # (the rules are those of ConvertTo-UagIniTable). The file is read as
    # UTF-8, a byte order mark at its start left out.
    param($file)
    $lines = [System.Collections.Generic.List[string]]::new()
    $reader = [System.IO.StreamReader]::new((Convert-Path -LiteralPath $file), [System.Text.UTF8Encoding]::new($false), $true)
    try { while ($null -ne ($line = $reader.ReadLine())) { $lines.Add($line) } } finally { $reader.Dispose() }
    return (ConvertTo-UagIniTable -Lines $lines.ToArray())
}

function Get-UagOvaRelease {
    # The release in an OVA file name (euc-unified-access-gateway-26.09.1.0-
    # ...ova): Text is YY.MM, Number is YYMM. Since 0.11.1 also Patch, the
    # third number of the name (26.09.1.0: 1; 26.09.0.0: 0), and Full,
    # YY.MM.P, the form uagVersion of the stats takes ('26.09.1'): a patch
    # release such as 26.09.1 is told from 26.09.0. Nothing for a name with
    # no such figures, and nothing for an empty source: an INI kept with no
    # source= line (the OVA comes from -OvaPath) reached Split-Path with an
    # empty string until 0.11.0, and its -Mode Verify row failed on the
    # binding error where check 3 was meant to read 'reported'.
    param([string]$Source)
    if ([string]::IsNullOrWhiteSpace($Source)) { return $null }
    $leaf = Split-Path -Leaf $Source
    if ($leaf -match '(\d{2})\.(\d{2})\.(\d+)\.\d+') {
        return [pscustomobject]@{ Text = "$($Matches[1]).$($Matches[2])"; Number = ([int]$Matches[1]) * 100 + [int]$Matches[2]
                                  Patch = [int]$Matches[3]; Full = "$($Matches[1]).$($Matches[2]).$([int]$Matches[3])" }
    }
    return $null
}

function Test-UagOvaReleaseAtLeast {
    # $true when the release read from an OVA name (Get-UagOvaRelease) is the
    # release YYMM at the patch level given, or later: 26.09.1 and 26.12.0
    # are at least 2609 patch 1, 26.09.0 is not. $false for a release which
    # cannot be read: the caller decides what an unknown release means.
    param($Release, [Parameter(Mandatory)][int]$Number, [int]$Patch = 0)
    if ($null -eq $Release) { return $false }
    if ([int]$Release.Number -ne $Number) { return ([int]$Release.Number -gt $Number) }
    return ([int]$Release.Patch -ge $Patch)
}

function Get-UagSectionValue {
    param($Ini, [string]$Section, [string]$Key)
    if ($null -eq $Ini -or -not $Ini.ContainsKey($Section)) { return '' }
    $s = $Ini[$Section]
    if ($null -eq $s -or -not $s.ContainsKey($Key)) { return '' }
    return [string]$s[$Key]
}

function Get-UagIniServices {
    # The edge services a deployment INI makes the 2609 module build, as
    # identifiers, under the module's own conditions (uagdeploy.psm1
    # GetEdgeServiceSettings, 4452-4590, and the per-service readers): a
    # section header alone builds nothing. Horizon needs proxyDestinationUrl
    # or one of the external URLs; [WebReverseProxy] and [WebReverseProxyN]
    # need proxyDestinationUrl; [Airwatch] builds the Tunnel only when
    # tunnelGatewayEnabled=true (its SEG and Content Gateway flags never reach
    # the appliance, a defect of the module); [AirwatchTunnelGateway],
    # [AirwatchSecureEmailGateway] and [AirwatchContentGateway] need
    # apiServerUsername and no combined flag for the same service.
    param($Ini)
    $ids = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Ini) { return @() }
    $g = { param([string]$s, [string]$k) Get-UagSectionValue -Ini $Ini -Section $s -Key $k }
    $horizonKeys = 'proxyDestinationUrl', 'pcoipExternalUrl', 'blastExternalUrl', 'blastInternalUrl', 'tunnelExternalUrl'
    if ($Ini.ContainsKey('Horizon') -and @($horizonKeys | Where-Object { (& $g 'Horizon' $_) }).Count -gt 0) { $ids.Add('VIEW') }
    foreach ($sec in @($Ini.Keys | Where-Object { $_ -match '^WebReverseProxy\d*$' } | Sort-Object { if ($_ -eq 'WebReverseProxy') { 0 } else { [int]($_ -replace '^WebReverseProxy', '') } })) {
        if (& $g $sec 'proxyDestinationUrl') { $ids.Add('WEB_REVERSE_PROXY') }
    }
    $tunnelCombined = ((& $g 'Airwatch' 'tunnelGatewayEnabled') -ieq 'true')
    if ($tunnelCombined) { $ids.Add('TUNNEL_GATEWAY') }
    elseif (& $g 'AirwatchTunnelGateway' 'apiServerUsername') { $ids.Add('TUNNEL_GATEWAY') }
    if (((& $g 'Airwatch' 'secureEmailGatewayEnabled') -ine 'true') -and (& $g 'AirwatchSecureEmailGateway' 'apiServerUsername')) { $ids.Add('SEG') }
    if (((& $g 'Airwatch' 'contentGatewayEnabled') -ine 'true') -and (& $g 'AirwatchContentGateway' 'apiServerUsername')) { $ids.Add('CONTENT_GATEWAY') }
    return @($ids)
}

function Get-UagSettingsServices {
    # Identifiers of the edge services the aggregate enables (an enabled
    # flag of true, or none).
    param($Settings)
    $ids = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Settings) { return @() }
    foreach ($svc in (Get-UagListItems (Get-UagProp $Settings 'edgeServiceSettingsList'))) {
        if ($null -eq $svc) { continue }
        $en = Get-UagProp $svc 'enabled'
        if ($null -ne $en -and ([string]$en) -ine 'true') { continue }
        $id = [string](Get-UagProp $svc 'identifier')
        if ($id) { $ids.Add($id) }
    }
    return @($ids)
}

function Get-UagServiceStates {
    # The status of every expected service in one stats document: the node
    # of the map, else any element whose identifier child names the service;
    # the candidates are the root's element children and every element
    # carrying an edgeServiceStatus at any depth, in document order, each
    # used once (three WEB_REVERSE_PROXY entries take three nodes). The
    # status is the node's own edgeServiceStatus/status (backendStatus/status
    # as the fallback), never the first node of the same name (0.8.7). One
    # row per expected identifier; a service the document does not carry, or
    # carries without a status while it restarts, reads 'not reported'.
    param($StatsRoot, [string[]]$Expected)
    $out = [System.Collections.Generic.List[object]]::new()
    $used = [System.Collections.Generic.HashSet[int]]::new()
    $candidates = @()
    if ($null -ne $StatsRoot) {
        $candidates = @($StatsRoot.SelectNodes('./*|.//*[edgeServiceStatus]') | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
    }
    foreach ($id in @($Expected)) {
        $status = $null; $node = ''
        $nodes = if ($script:UagServiceNodeMap.ContainsKey($id)) { @($script:UagServiceNodeMap[$id]) } else { @() }
        for ($i = 0; $i -lt $candidates.Count; $i++) {
            if ($used.Contains($i)) { continue }
            $n = $candidates[$i]
            $idc = $n.SelectSingleNode('identifier')
            $byId = ($null -ne $idc -and ([string]$idc.InnerText).Trim() -eq $id)
            if (-not ($byId -or ($nodes -contains $n.LocalName))) { continue }
            [void]$used.Add($i)
            $node = $n.LocalName
            $parent = $n.SelectSingleNode('edgeServiceStatus')
            if ($null -eq $parent) { $parent = $n.SelectSingleNode('backendStatus') }
            $stn = if ($null -ne $parent) { $parent.SelectSingleNode('status') } else { $null }
            if ($null -ne $stn) { $status = [string]$stn.InnerText.Trim() }
            break
        }
        $out.Add([pscustomobject]@{ Identifier = $id; Node = $node; Status = $(if ($null -eq $status) { 'not reported' } else { $status }); Ok = ($status -eq 'RUNNING') })
    }
    return @($out)
}

function Format-UagServiceList {
    # 'WEB_REVERSE_PROXY (3), TUNNEL_GATEWAY': the identifiers in first-seen
    # order, a repeated one once with its count (0.8.7); -Separator for the
    # check 4 detail, whose entries are joined by a space (0.8.12).
    param([string[]]$Services, [string]$Separator = ', ')
    $seen = [ordered]@{}
    foreach ($s in @($Services)) { if ($null -eq $s) { continue }; if ($seen.Contains($s)) { $seen[$s] = [int]$seen[$s] + 1 } else { $seen[$s] = 1 } }
    if ($seen.Count -eq 0) { return 'none' }
    return (@($seen.Keys | ForEach-Object { if ([int]$seen[$_] -gt 1) { "$_ ($($seen[$_]))" } else { $_ } }) -join $Separator)
}

function Get-UagHealthUri {
    # The load balancer's health check: https://<ip0>/favicon.ico (the 2609
    # guide: no other URL may be used), or systemSettings.healthCheckUrl when
    # set, as a path on ip0 or as a full URL (the live shape of
    # the setting is listed in docs/NOT-YET-PROVEN.md).
    param([string]$Ip0, [string]$HealthCheckUrl)
    if ([string]::IsNullOrWhiteSpace($Ip0)) { return '' }
    $hostPart = if ($Ip0 -match ':' -and -not $Ip0.StartsWith('[')) { "[$Ip0]" } else { $Ip0 }
    if ([string]::IsNullOrWhiteSpace($HealthCheckUrl)) { return "https://$hostPart/favicon.ico" }
    $p = $HealthCheckUrl.Trim()
    if ($p -match '^(?i)https?://') { return $p }
    if (-not $p.StartsWith('/')) { $p = "/$p" }
    return "https://$hostPart$p"
}

function Test-UagHealthUrl {
    # One GET of the health URL without credentials, through the guard: the
    # status code is the answer (200 in service, 503 quiesced, per the 2609
    # guide). A redirect or a connection failure is reported, never followed.
    # 0.11.6: the Detail of a failure is the
    # message of the guard, which names the URL; any user information of the
    # URL is hidden there (Hide-UagUrlUserInfo), since the Detail is printed
    # and recorded. The request itself is sent to the URL as given.
    param([Parameter(Mandatory)][string]$Uri, [switch]$SkipCertificateCheck)
    try {
        $r = Invoke-UagRequest -Method GET -Uri $Uri -Accept '*/*' -ExpectContentType '' -TimeoutSec 30 -SkipCertificateCheck:$SkipCertificateCheck
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Detail = "HTTP $($r.StatusCode)" }
    } catch {
        $m = Hide-UagUrlUserInfo -Text ([string]$_.Exception.Message)
        if ($m -match '^HTTP (\d{3})') { return [pscustomobject]@{ Status = [int]$Matches[1]; Detail = $m } }
        return [pscustomobject]@{ Status = 0; Detail = $m }
    }
}

# Check 7: the INI keys the module writes into the
# settings JSON, key by key, with the path each lands on. Built from
# uagdeploy.psm1 26.09 (the consumers of GetJSONSettings). Rules: string
# (ordinal), istring (case ignored), bool (true/false), int, url (a trailing
# slash and case ignored), ip (parsed addresses), option (deploymentOption, -L
# means -large), thumbprints (per item, labels and separators dropped, case
# ignored), ovf (an OVF property vSphere applies, not in the aggregate:
# listed, not compared), file (a side file the module inlines: listed, not
# compared), skip (mapped but not comparable: listed with the note), ipmode
# (0.11.22: the words of the package and of the appliance for one mode). A path
# starting with 'system.' is read from /rest/v1/config/system (the ssh* keys
# live there, never in the aggregate). A section or key ending in N matches
# its numbered forms; <N> in a path takes the number, <key> the value of
# another key of the same section, <SVC> the UEM service of the section.
# Keys absent from the map are reported as unmapped, never guessed.
$script:UagIniIntentMap = @(
    @{ Section = 'General'; Key = 'name'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'source'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'target'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'ds'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'diskMode'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'folder'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'netInternet'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'netManagementNetwork'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'netBackendNetwork'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ip0'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ip1'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ip2'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ipprefix0'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ipprefix1'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6ipprefix2'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'v6DefaultGateway'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'forwardrules'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'routes0'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'routes1'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'routes2'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'policyRouteGateway0'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'policyRouteGateway1'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'policyRouteGateway2'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'eth0CustomConfig'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'eth1CustomConfig'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'eth2CustomConfig'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'osLoginUsername'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'commandsFirstBoot'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'commandsEveryBoot'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'enabledAdvancedFeatures'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'gatewaySpec'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'configURL'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'configKey'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'configURLThumbprints'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'configURLHttpProxy'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'adminCsrSubject'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'adminCsrSAN'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'additionalDeploymentMetadata'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'passwordPolicyDifok'; Rule = 'ovf' },
    @{ Section = 'General'; Key = 'ceipEnabled'; Rule = 'ovf'; Note = 'inert in the INI; the script passes -ceipEnabled false and the verification expects systemSettings.ceipEnabled false' },
    @{ Section = 'General'; Key = 'adminPasswordPolicyMinClass'; Rule = 'skip'; Note = 'written by the export, read by nothing' },
    @{ Section = 'General'; Key = 'adminPasswordPolicyDifok'; Rule = 'skip'; Note = 'written by the export, read by nothing' },
    @{ Section = 'General'; Key = 'cookiesToBeCached'; Rule = 'skip'; Note = 'the module never reads it' },
    @{ Section = 'General'; Key = 'tlsSyslogServerSettings1'; Rule = 'skip' },
    @{ Section = 'General'; Key = 'tlsSyslogServerSettings2'; Rule = 'skip' },
    @{ Section = 'General'; Key = 'syslogServerCACertPem'; Rule = 'file' },
    @{ Section = 'General'; Key = 'syslogClientCertCertPem'; Rule = 'file' },
    @{ Section = 'General'; Key = 'syslogClientCertKeyPem'; Rule = 'file' },
    @{ Section = 'General'; Key = 'syslogClientCertPem'; Rule = 'file' },
    @{ Section = 'General'; Key = 'sshPublicKeyN'; Rule = 'file' },
    @{ Section = 'General'; Key = 'deploymentOption'; Rule = 'option'; Path = 'generalSettings.deploymentOption' },
    @{ Section = 'General'; Key = 'ip0'; Rule = 'ip'; Path = 'generalSettings.ip0' },
    @{ Section = 'General'; Key = 'ip1'; Rule = 'ip'; Path = 'generalSettings.ip1' },
    @{ Section = 'General'; Key = 'ip2'; Rule = 'ip'; Path = 'generalSettings.ip2' },
    @{ Section = 'General'; Key = 'netmask0'; Rule = 'ip'; Path = 'generalSettings.netmask0' },
    @{ Section = 'General'; Key = 'netmask1'; Rule = 'ip'; Path = 'generalSettings.netmask1' },
    @{ Section = 'General'; Key = 'netmask2'; Rule = 'ip'; Path = 'generalSettings.netmask2' },
    @{ Section = 'General'; Key = 'defaultGateway'; Rule = 'ip'; Path = 'generalSettings.defaultGateway' },
    @{ Section = 'General'; Key = 'ipModeN'; Rule = 'ipmode'; Path = 'generalSettings.ip<N>AllocationMode' },
    @{ Section = 'General'; Key = 'uagName'; Rule = 'string'; Path = 'systemSettings.uagName' },
    @{ Section = 'General'; Key = 'dns'; Rule = 'string'; Path = 'systemSettings.dns' },
    @{ Section = 'General'; Key = 'dnsSearch'; Rule = 'string'; Path = 'systemSettings.dnsSearch' },
    @{ Section = 'General'; Key = 'ssl30Enabled'; Rule = 'bool'; Path = 'systemSettings.ssl30Enabled' },
    @{ Section = 'General'; Key = 'headersToBeLogged'; Rule = 'string'; Path = 'systemSettings.headersToBeLogged' },
    @{ Section = 'General'; Key = 'cipherSuites'; Rule = 'string'; Path = 'systemSettings.cipherSuites' },
    @{ Section = 'General'; Key = 'outboundCipherSuites'; Rule = 'string'; Path = 'systemSettings.outboundCipherSuites' },
    @{ Section = 'General'; Key = 'sslProvider'; Rule = 'istring'; Path = 'systemSettings.sslProvider' },
    @{ Section = 'General'; Key = 'tlsNamedGroups'; Rule = 'string'; Path = 'systemSettings.tlsNamedGroups' },
    @{ Section = 'General'; Key = 'tlsSignatureSchemes'; Rule = 'string'; Path = 'systemSettings.tlsSignatureSchemes' },
    @{ Section = 'General'; Key = 'tls11Enabled'; Rule = 'bool'; Path = 'systemSettings.tls11Enabled' },
    @{ Section = 'General'; Key = 'tls12Enabled'; Rule = 'bool'; Path = 'systemSettings.tls12Enabled' },
    @{ Section = 'General'; Key = 'tls13Enabled'; Rule = 'bool'; Path = 'systemSettings.tls13Enabled' },
    @{ Section = 'General'; Key = 'snmpEnabled'; Rule = 'boolTrueOnly'; Path = 'systemSettings.snmpEnabled' },
    @{ Section = 'General'; Key = 'ntpServers'; Rule = 'string'; Path = 'systemSettings.ntpServers' },
    @{ Section = 'General'; Key = 'fallBackNtpServers'; Rule = 'string'; Path = 'systemSettings.fallBackNtpServers' },
    @{ Section = 'General'; Key = 'hostClockSyncEnabled'; Rule = 'bool'; Path = 'systemSettings.hostClockSyncEnabled' },
    @{ Section = 'General'; Key = 'maxSystemCPUAllowed'; Rule = 'int'; Path = 'systemSettings.maxSystemCPUAllowed' },
    @{ Section = 'General'; Key = 'requestTimeoutMsec'; Rule = 'int'; Path = 'systemSettings.requestTimeoutMsec' },
    @{ Section = 'General'; Key = 'bodyReceiveTimeoutMsec'; Rule = 'int'; Path = 'systemSettings.bodyReceiveTimeoutMsec' },
    @{ Section = 'General'; Key = 'maxConnectionsAllowedPerSession'; Rule = 'int'; Path = 'systemSettings.maxConnectionsAllowedPerSession' },
    @{ Section = 'General'; Key = 'syslogUrl'; Rule = 'url'; Path = 'systemSettings.syslogUrl' },
    @{ Section = 'General'; Key = 'syslogAuditUrl'; Rule = 'url'; Path = 'systemSettings.syslogAuditUrl' },
    @{ Section = 'General'; Key = 'syslogSystemMessagesEnabled'; Rule = 'bool'; Path = 'systemSettings.syslogSystemMessagesEnabled' },
    @{ Section = 'General'; Key = 'adminPasswordExpirationDays'; Rule = 'int'; Path = 'systemSettings.adminPasswordExpirationDays' },
    @{ Section = 'General'; Key = 'monitoringUsersPasswordExpirationDays'; Rule = 'int'; Path = 'systemSettings.monitoringUsersPasswordExpirationDays' },
    @{ Section = 'General'; Key = 'rootPasswordExpirationDays'; Rule = 'int'; Path = 'systemSettings.rootPasswordExpirationDays' },
    @{ Section = 'General'; Key = 'adminDisclaimerText'; Rule = 'string'; Path = 'systemSettings.adminDisclaimerText' },
    @{ Section = 'General'; Key = 'monitorInterval'; Rule = 'int'; Path = 'systemSettings.monitorInterval' },
    @{ Section = 'General'; Key = 'samlCertRolloverSupported'; Rule = 'bool'; Path = 'systemSettings.samlCertRolloverSupported' },
    @{ Section = 'General'; Key = 'samlEncryptionCertRolloverSupported'; Rule = 'bool'; Path = 'systemSettings.samlEncryptionCertRolloverSupported' },
    @{ Section = 'General'; Key = 'authenticationTimeout'; Rule = 'int'; Path = 'systemSettings.authenticationTimeout' },
    @{ Section = 'General'; Key = 'sessionTimeout'; Rule = 'int'; Path = 'systemSettings.sessionTimeout' },
    @{ Section = 'General'; Key = 'sysLogType'; Rule = 'istring'; Path = 'systemSettings.sysLogType' },
    @{ Section = 'General'; Key = 'healthCheckUrl'; Rule = 'string'; Path = 'systemSettings.healthCheckUrl' },
    @{ Section = 'General'; Key = 'enableHTTPHealthMonitor'; Rule = 'boolTrueOnly'; Path = 'systemSettings.enableHTTPHealthMonitor' },
    @{ Section = 'General'; Key = 'allowedHostHeaderValues'; Rule = 'string'; Path = 'systemSettings.allowedHostHeaderValues' },
    @{ Section = 'General'; Key = 'extendedServerCertValidationEnabled'; Rule = 'boolTrueOnly'; Path = 'systemSettings.extendedServerCertValidationEnabled' },
    @{ Section = 'General'; Key = 'quiesceMode'; Rule = 'bool'; Path = 'systemSettings.quiesceMode' },
    @{ Section = 'General'; Key = 'unrecognizedSessionsMonitoringEnabled'; Rule = 'bool'; Path = 'systemSettings.unrecognizedSessionsMonitoringEnabled' },
    @{ Section = 'General'; Key = 'minSHAHashSize'; Rule = 'string'; Path = 'systemSettings.minSHAHashSize' },
    @{ Section = 'General'; Key = 'passwordPolicyMinLen'; Rule = 'int'; Path = 'systemSettings.passwordPolicySettings.passwordPolicyMinLen' },
    @{ Section = 'General'; Key = 'passwordPolicyMinClass'; Rule = 'int'; Path = 'systemSettings.passwordPolicySettings.passwordPolicyMinClass' },
    @{ Section = 'General'; Key = 'passwordPolicyUnlockTime'; Rule = 'int'; Path = 'systemSettings.passwordPolicySettings.passwordPolicyUnlockTime' },
    @{ Section = 'General'; Key = 'passwordPolicyFailedLockout'; Rule = 'int'; Path = 'systemSettings.passwordPolicySettings.passwordPolicyFailedLockout' },
    @{ Section = 'General'; Key = 'adminPasswordPolicyMinLen'; Rule = 'int'; Path = 'systemSettings.adminPasswordPolicySettings.passwordPolicyMinLen' },
    @{ Section = 'General'; Key = 'adminPasswordPolicyUnlockTime'; Rule = 'int'; Path = 'systemSettings.adminPasswordPolicySettings.passwordPolicyUnlockTime' },
    @{ Section = 'General'; Key = 'adminPasswordPolicyFailedLockoutCount'; Rule = 'int'; Path = 'systemSettings.adminPasswordPolicySettings.passwordPolicyFailedLockout' },
    @{ Section = 'General'; Key = 'adminSessionIdleTimeoutMinutes'; Rule = 'int'; Path = 'systemSettings.adminSessionIdleTimeoutMinutes' },
    @{ Section = 'General'; Key = 'adminMaxConcurrentSessions'; Rule = 'int'; Path = 'systemSettings.adminMaxConcurrentSessions' },
    @{ Section = 'General'; Key = 'rootSessionIdleTimeoutSeconds'; Rule = 'int'; Path = 'systemSettings.rootSessionIdleTimeoutSeconds' },
    @{ Section = 'General'; Key = 'osMaxLoginLimit'; Rule = 'int'; Path = 'systemSettings.osMaxLoginLimit' },
    @{ Section = 'General'; Key = 'tlsPortSharingEnabled'; Rule = 'bool'; Path = 'systemSettings.tlsPortSharingEnabled' },
    @{ Section = 'General'; Key = 'secureRandomSource'; Rule = 'string'; Path = 'systemSettings.secureRandomSource' },
    @{ Section = 'General'; Key = 'sshEnabled'; Rule = 'bool'; Path = 'system.sshEnabled' },
    @{ Section = 'General'; Key = 'sshPasswordAccessEnabled'; Rule = 'bool'; Path = 'system.sshPasswordAccessEnabled' },
    @{ Section = 'General'; Key = 'sshKeyAccessEnabled'; Rule = 'bool'; Path = 'system.sshKeyAccessEnabled' },
    @{ Section = 'General'; Key = 'sshPort'; Rule = 'int'; Path = 'system.sshPort' },
    @{ Section = 'General'; Key = 'sshInterface'; Rule = 'string'; Path = 'system.sshInterface' },
    @{ Section = 'General'; Key = 'sshLoginBannerText'; Rule = 'string'; Path = 'system.sshLoginBannerText' },
    @{ Section = 'General'; Key = 'dsComplianceOS'; Rule = 'bool'; Path = 'system.dsComplianceOS' },
    @{ Section = 'Horizon'; Key = 'proxyDestinationUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].proxyDestinationUrl' },
    @{ Section = 'Horizon'; Key = 'proxyDestinationUrlThumbprints'; Rule = 'thumbprints'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].proxyDestinationUrlThumbprints' },
    @{ Section = 'Horizon'; Key = 'xmlSigningSwitch'; Rule = 'istring'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].xmlSigningSwitch' },
    @{ Section = 'Horizon'; Key = 'pcoipExternalUrl'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].pcoipExternalUrl' },
    @{ Section = 'Horizon'; Key = 'pcoipDisableLegacyCertificate'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].pcoipDisableLegacyCertificate' },
    @{ Section = 'Horizon'; Key = 'blastExternalUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastExternalUrl' },
    @{ Section = 'Horizon'; Key = 'blastInternalUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastInternalUrl' },
    @{ Section = 'Horizon'; Key = 'blastUrls'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastUrls' },
    @{ Section = 'Horizon'; Key = 'additionalBlastExternalUrls'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastUrls' },
    @{ Section = 'Horizon'; Key = 'proxyBlastPemCert'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'blastAllowedHostHeaderValues'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastAllowedHostHeaderValues' },
    @{ Section = 'Horizon'; Key = 'udpTunnelServerEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].udpTunnelServerEnabled' },
    @{ Section = 'Horizon'; Key = 'tunnelExternalUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].tunnelExternalUrl' },
    @{ Section = 'Horizon'; Key = 'proxyTunnelPemCert'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'tunnelUrls'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].tunnelUrls' },
    @{ Section = 'Horizon'; Key = 'additionalTunnelExternalUrls'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].tunnelUrls' },
    @{ Section = 'Horizon'; Key = 'trustedCertN'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'hostEntryN'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'proxyPattern'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].proxyPattern' },
    @{ Section = 'Horizon'; Key = 'canonicalizationEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].canonicalizationEnabled' },
    @{ Section = 'Horizon'; Key = 'authMethods'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].authMethods' },
    @{ Section = 'Horizon'; Key = 'samlSP'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].samlSP' },
    @{ Section = 'Horizon'; Key = 'enableAuthOnRedirectedSite'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].enableAuthOnRedirectedSite' },
    @{ Section = 'Horizon'; Key = 'windowsSSOEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].windowsSSOEnabled' },
    @{ Section = 'Horizon'; Key = 'matchWindowsUserName'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].matchWindowsUserName' },
    @{ Section = 'Horizon'; Key = 'oidcConfigurationId'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].oidcConfigurationId' },
    @{ Section = 'Horizon'; Key = 'proxyDestinationPreLoginMessageEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].proxyDestinationPreLoginMessageEnabled' },
    @{ Section = 'Horizon'; Key = 'originHeaderDetailsList'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'originCheckEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].originCheckEnabled' },
    @{ Section = 'Horizon'; Key = 'rewriteOriginHeader'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].rewriteOriginHeader' },
    @{ Section = 'Horizon'; Key = 'endpointComplianceCheckProvider'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].devicePolicyServiceProvider'; Note = 'renamed by the module' },
    @{ Section = 'Horizon'; Key = 'complianceCheckOnAuthentication'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].complianceCheckOnAuthentication' },
    @{ Section = 'Horizon'; Key = 'securityHeaders'; Rule = 'skip'; Note = 'inlined as raw JSON; X-XSS-Protection dropped by the module' },
    @{ Section = 'Horizon'; Key = 'radiusClassAttributeList'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].radiusClassAttributeList' },
    @{ Section = 'Horizon'; Key = 'disclaimerText'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].disclaimerText' },
    @{ Section = 'Horizon'; Key = 'proxyDestinationIPSupport'; Rule = 'istring'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].proxyDestinationIPSupport' },
    @{ Section = 'Horizon'; Key = 'clientEncryptionMode'; Rule = 'istring'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].clientEncryptionMode' },
    @{ Section = 'Horizon'; Key = 'redirectHostMappingList'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].redirectHostMappingList' },
    @{ Section = 'Horizon'; Key = 'redirectHostPortMappingList'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].redirectHostPortMappingList' },
    @{ Section = 'Horizon'; Key = 'idpEntityID'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].idpEntityID' },
    @{ Section = 'Horizon'; Key = 'idpBindingType'; Rule = 'skip'; Note = 'POST becomes HTTP-POST, ARTIFACT becomes HTTP-Artifact' },
    @{ Section = 'Horizon'; Key = 'allowedAudiences'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].allowedAudiences' },
    @{ Section = 'Horizon'; Key = 'radiusUsernameLabel'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].radiusUsernameLabel' },
    @{ Section = 'Horizon'; Key = 'radiusPasscodeLabel'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].radiusPasscodeLabel' },
    @{ Section = 'Horizon'; Key = 'hostRedirectionEnabled'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].hostRedirectionEnabled' },
    @{ Section = 'Horizon'; Key = 'jwtSettings'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].jwtSettings' },
    @{ Section = 'Horizon'; Key = 'jwtAudienceN'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'logoutOnCertRemoval'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].logoutOnCertRemoval' },
    @{ Section = 'Horizon'; Key = 'samlUnauthUsernameAttribute'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].samlUnauthUsernameAttribute' },
    @{ Section = 'Horizon'; Key = 'defaultUnauthUsername'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].defaultUnauthUsername' },
    @{ Section = 'Horizon'; Key = 'gatewayLocation'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].gatewayLocation' },
    @{ Section = 'Horizon'; Key = 'customExecutableN'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'foreverAppsEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].foreverAppsEnabled' },
    @{ Section = 'Horizon'; Key = 'disableWebClient'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].disableWebClient' },
    @{ Section = 'Horizon'; Key = 'disableHtmlAccess'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].disableWebClient'; Note = 'renamed by the module' },
    @{ Section = 'Horizon'; Key = 'certChainPem'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'privateKeyPem'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'pfxKeystore'; Rule = 'file' },
    @{ Section = 'Horizon'; Key = 'pfxCertAlias'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'blastReverseExternalUrlInside'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastReverseExternalUrlInside' },
    @{ Section = 'Horizon'; Key = 'blastReverseExternalUrlOutside'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].blastReverseExternalUrlOutside' },
    @{ Section = 'Horizon'; Key = 'jwtIssuerSettings'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=VIEW].jwtIssuerSettings' },
    @{ Section = 'Horizon'; Key = 'minSHAHashSize'; Rule = 'skip' },
    @{ Section = 'Horizon'; Key = 'proxyBlastSHA1Thumbprint'; Rule = 'skip'; Note = 'derived from the PEM by the appliance' },
    @{ Section = 'Horizon'; Key = 'proxyBlastSHA256Thumbprint'; Rule = 'skip'; Note = 'derived from the PEM by the appliance' },
    @{ Section = 'Horizon'; Key = 'proxyTunnelSHA1Thumbprint'; Rule = 'skip'; Note = 'derived from the PEM by the appliance' },
    @{ Section = 'Horizon'; Key = 'proxyTunnelSHA256Thumbprint'; Rule = 'skip'; Note = 'derived from the PEM by the appliance' },
    @{ Section = 'Horizon/Blast'; Key = 'standardFeatureN'; Rule = 'skip' },
    @{ Section = 'Horizon/Blast'; Key = 'customFeatureN'; Rule = 'skip' },
    @{ Section = 'WebReverseProxyN'; Key = 'instanceId'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].instanceId' },
    @{ Section = 'WebReverseProxyN'; Key = 'proxyDestinationUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].proxyDestinationUrl' },
    @{ Section = 'WebReverseProxyN'; Key = 'proxyDestinationUrlThumbprints'; Rule = 'thumbprints'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].proxyDestinationUrlThumbprints' },
    @{ Section = 'WebReverseProxyN'; Key = 'proxyPattern'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].proxyPattern' },
    @{ Section = 'WebReverseProxyN'; Key = 'canonicalizationEnabled'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].canonicalizationEnabled' },
    @{ Section = 'WebReverseProxyN'; Key = 'unSecurePattern'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].unSecurePattern' },
    @{ Section = 'WebReverseProxyN'; Key = 'authCookie'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].authCookie' },
    @{ Section = 'WebReverseProxyN'; Key = 'loginRedirectURL'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].loginRedirectURL' },
    @{ Section = 'WebReverseProxyN'; Key = 'authMethods'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].authMethods' },
    @{ Section = 'WebReverseProxyN'; Key = 'proxyHostPattern'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].proxyHostPattern' },
    @{ Section = 'WebReverseProxyN'; Key = 'keyTabPrincipalName'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].keyTabPrincipalName' },
    @{ Section = 'WebReverseProxyN'; Key = 'targetSPN'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].targetSPN' },
    @{ Section = 'WebReverseProxyN'; Key = 'landingPagePath'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].landingPagePath' },
    @{ Section = 'WebReverseProxyN'; Key = 'userNameHeader'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].userNameHeader' },
    @{ Section = 'WebReverseProxyN'; Key = 'wrpAuthConsumeType'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].wrpAuthConsumeType' },
    @{ Section = 'WebReverseProxyN'; Key = 'allowedAudiences'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].allowedAudiences' },
    @{ Section = 'WebReverseProxyN'; Key = 'healthCheckUrl'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].healthCheckUrl' },
    @{ Section = 'WebReverseProxyN'; Key = 'idpEntityID'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=WEB_REVERSE_PROXY,instanceId=<instanceId>].idpEntityID' },
    @{ Section = 'WebReverseProxyN'; Key = 'idpBindingType'; Rule = 'skip' },
    @{ Section = 'WebReverseProxyN'; Key = 'securityHeaders'; Rule = 'skip'; Note = 'inlined as raw JSON' },
    @{ Section = 'WebReverseProxyN'; Key = 'samlAttributeHeaderMap'; Rule = 'skip'; Note = 'inlined as raw JSON' },
    @{ Section = 'WebReverseProxyN'; Key = 'trustedCertN'; Rule = 'file' },
    @{ Section = 'WebReverseProxyN'; Key = 'hostEntryN'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'apiServerUrl'; Rule = 'url'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].apiServerUrl' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'apiServerUsername'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].apiServerUsername' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'organizationGroupCode'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].organizationGroupCode' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'airwatchServerHostname'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].airwatchServerHostname' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'reinitializeGatewayProcess'; Rule = 'bool'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].reinitializeGatewayProcess' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'airwatchOutboundProxy'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].airwatchOutboundProxy' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'outboundProxyPort'; Rule = 'int'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].outboundProxyPort' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'outboundProxyHost'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].outboundProxyHost' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'outboundProxyUsername'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].outboundProxyUsername' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'disableAutoConfigUpdate'; Rule = 'boolTrueOnly'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].disableAutoConfigUpdate' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'apiServerPassword'; Rule = 'skip'; Note = 'never read; the module prompts or takes -aw*Pwd' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'outboundProxyPassword'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'trustedCertN'; Rule = 'file' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'hostEntryN'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'tunnelGatewayEnabled'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'secureEmailGatewayEnabled'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'contentGatewayEnabled'; Rule = 'skip' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'tunnelConfigurationId'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].tunnelConfigurationId' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'cgConfigId'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].cgConfigurationId'; Note = 'renamed by the module' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'memConfigurationId'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].memConfigurationId' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'pfxCerts'; Rule = 'file' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'pfxCertAlias'; Rule = 'string'; Path = 'edgeServiceSettingsList.edgeServiceSettingsList[identifier=<SVC>].pfxCertAlias' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'pfxCertsThumbprint'; Rule = 'skip'; Note = 'never read; the appliance derives it' },
    @{ Section = 'adminSAMLSettings'; Key = 'enable'; Rule = 'bool'; Path = 'adminSAMLSettings.enable' },
    @{ Section = 'adminSAMLSettings'; Key = 'entityId'; Rule = 'string'; Path = 'adminSAMLSettings.entityId' },
    @{ Section = 'adminSAMLSettings'; Key = 'signAuthNRequestWithAdminCert'; Rule = 'bool'; Path = 'adminSAMLSettings.signAuthNRequestWithAdminCert' },
    @{ Section = 'adminSAMLSettings'; Key = 'spEntityId'; Rule = 'string'; Path = 'adminSAMLSettings.spEntityId' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogUrl'; Rule = 'string'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].syslogUrl' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'sysLogType'; Rule = 'istring'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].sysLogType' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogType'; Rule = 'istring'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].sysLogType' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogFormat'; Rule = 'istring'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].syslogFormat' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogCategory'; Rule = 'istring'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].syslogCategory' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogSettingName'; Rule = 'string'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].syslogSettingName' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'mqttTopic'; Rule = 'string'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].mqttTopic' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'validateServerCertificate'; Rule = 'bool'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].validateServerCertificate' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogSystemMessagesEnabledV2'; Rule = 'bool'; Path = 'syslogSettings.syslogServerSettings[syslogUrl=<syslogUrl>].syslogSystemMessagesEnabledV2' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'hostname'; Rule = 'skip' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'port'; Rule = 'skip' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'tlsSyslogServerSettings'; Rule = 'skip' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogCategoryListN'; Rule = 'skip' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogServerCACertPem'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogServerCACertPemV2'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogClientCertPemV2'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'syslogClientCertKeyPemV2'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'mqttClientCertCertPem'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'mqttClientCertKeyPem'; Rule = 'file' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'mqttServerCACertPem'; Rule = 'file' },
    @{ Section = 'auditSyslogServerSettingsN'; Key = 'syslogUrl'; Rule = 'string'; Path = 'syslogSettings.auditSyslogServerSettings[syslogUrl=<syslogUrl>].syslogUrl' },
    @{ Section = @('SSLCert', 'SSLCertAdmin'); Key = 'pemCerts'; Rule = 'file' },
    @{ Section = @('SSLCert', 'SSLCertAdmin'); Key = 'pemPrivKey'; Rule = 'file' },
    @{ Section = @('SSLCert', 'SSLCertAdmin'); Key = 'pfxCerts'; Rule = 'file' },
    @{ Section = @('SSLCert', 'SSLCertAdmin'); Key = 'pfxCertAlias'; Rule = 'skip' },
    @{ Section = 'SSLcertN'; Key = 'identifier'; Rule = 'skip'; Note = 'tlsCertificateSettings reads back null on every baseline' },
    @{ Section = 'SSLcertN'; Key = 'defaultSSL'; Rule = 'skip' },
    @{ Section = 'SSLcertN'; Key = 'pemCerts'; Rule = 'file' },
    @{ Section = 'SSLcertN'; Key = 'pemPrivKey'; Rule = 'file' },
    @{ Section = 'SSLcertN'; Key = 'pfxCerts'; Rule = 'file' },
    @{ Section = 'SSLcertN'; Key = 'pfxCertAlias'; Rule = 'skip' },
    @{ Section = 'SAMLServiceProviderMetadata'; Key = 'spNameN'; Rule = 'string'; Path = 'serviceProviderMetadataList.items[spName=<spName<N>>].spName' },
    @{ Section = 'SAMLServiceProviderMetadata'; Key = 'encryptAssertionN'; Rule = 'bool'; Path = 'serviceProviderMetadataList.items[spName=<spName<N>>].encryptAssertion' },
    @{ Section = 'SAMLServiceProviderMetadata'; Key = 'metadataXmlN'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'entityID'; Rule = 'string'; Path = 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[entityID=<entityID>].entityID' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'forceAuthN'; Rule = 'boolTrueOnly'; Path = 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[entityID=<entityID>].forceAuthN' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'allowUnencrypted'; Rule = 'boolTrueOnly'; Path = 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[entityID=<entityID>].allowUnencrypted' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'metadataXmlFile'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'supportedBindingsN'; Rule = 'skip'; Note = 'written by the exports, read by nothing' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'signingCertificateType'; Rule = 'istring'; Path = 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[entityID=<entityID>].signingCertificateType' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'encryptionCertificateType'; Rule = 'istring'; Path = 'idPExternalMetadataSettingsList.idPExternalMetadataSettingsList[entityID=<entityID>].encryptionCertificateType' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'idpUrlThumbprints'; Rule = 'skip' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'trustedCertN'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'signingPrivateKeyPem'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'signingCertChainPem'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'privateKeyPem'; Rule = 'file' },
    @{ Section = 'IDPExternalMetadataN'; Key = 'certChainPem'; Rule = 'file' },
    @{ Section = 'KerberosRealmSettingsN'; Key = 'name'; Rule = 'string'; Path = 'kerberosRealmSettingsList.kerberosRealmSettingsList[name=<name>].name' },
    @{ Section = 'KerberosRealmSettingsN'; Key = 'kdcTimeout'; Rule = 'int'; Path = 'kerberosRealmSettingsList.kerberosRealmSettingsList[name=<name>].kdcTimeout' },
    @{ Section = 'KerberosRealmSettingsN'; Key = 'kdcHostNameListN'; Rule = 'skip' },
    @{ Section = 'KerberosKeyTabSettingsN'; Key = 'keyTab'; Rule = 'file' },
    @{ Section = 'KerberosKeyTabSettingsN'; Key = 'principalName'; Rule = 'skip'; Note = 'read back by name only through /rest/v1/config/kerberos/keytab' },
    @{ Section = 'SnmpSettings'; Key = 'version'; Rule = 'istring'; Path = 'systemSettings.snmpSettings.version' },
    @{ Section = 'SnmpSettings'; Key = 'securityLevel'; Rule = 'istring'; Path = 'systemSettings.snmpSettings.securityLevel' },
    @{ Section = 'SnmpSettings'; Key = 'usmUser'; Rule = 'string'; Path = 'systemSettings.snmpSettings.usmUser' },
    @{ Section = 'SnmpSettings'; Key = 'engineID'; Rule = 'string'; Path = 'systemSettings.snmpSettings.engineID' },
    @{ Section = 'SnmpSettings'; Key = 'authAlgorithm'; Rule = 'istring'; Path = 'systemSettings.snmpSettings.authAlgorithm' },
    @{ Section = 'SnmpSettings'; Key = 'privacyAlgorithm'; Rule = 'istring'; Path = 'systemSettings.snmpSettings.privacyAlgorithm' },
    @{ Section = 'SnmpSettings'; Key = 'snmpEnabled'; Rule = 'skip'; Note = 'the module reads [General] snmpEnabled, never this key' },
    @{ Section = 'SnmpSettings'; Key = 'communityName'; Rule = 'skip'; Note = 'not read on the 2609 vSphere path; the module prompts' },
    @{ Section = 'HeapDumpSettings'; Key = 'maxHeapDumpFileCount'; Rule = 'int'; Path = 'systemSettings.heapDumpSettings.maxHeapDumpFileCount' },
    @{ Section = 'HeapDumpSettings'; Key = 'heapDumpCollectionThresholdPc'; Rule = 'int'; Path = 'systemSettings.heapDumpSettings.heapDumpCollectionThresholdPc' },
    @{ Section = 'SsoSamlIdpSetting'; Key = 'hostName'; Rule = 'string'; Path = 'ssoSamlIdpSetting.hostName' },
    @{ Section = 'SsoSamlIdpSetting'; Key = 'useHostBasedId'; Rule = 'bool'; Path = 'ssoSamlIdpSetting.useHostBasedId' },
    @{ Section = 'SAMLIdentityProviderMetadata'; Key = 'pemCerts'; Rule = 'file' },
    @{ Section = 'SAMLIdentityProviderMetadata'; Key = 'pemPrivKey'; Rule = 'file' },
    @{ Section = 'WebReverseProxyN'; Key = 'enabled'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant itself' },
    @{ Section = 'WebReverseProxyN'; Key = 'identifier'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant itself' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'enabled'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant itself' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'identifier'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant itself' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'proxyDestinationUrl'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant https://null' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'airwatchComponentsInstalled'; Rule = 'skip'; Note = 'written by the exports; the module writes the constant itself' },
    @{ Section = @('Airwatch', 'AirwatchTunnelGateway', 'AirwatchContentGateway', 'AirwatchSecureEmailGateway'); Key = 'airwatchAgentStartUpMode'; Rule = 'skip'; Note = 'written by the exports; the module writes install and the appliance rewrites it' },
    @{ Section = 'SyslogServerSettingsN'; Key = 'isSyslogSettingChanged'; Rule = 'skip'; Note = 'written by the exports, read by nothing' },
    @{ Section = 'General'; Key = 'forceNetmask0'; Rule = 'skip'; Note = 'written by the exports; uagdeploy.ps1 derives the OVF property from netmask0' },
    @{ Section = 'General'; Key = 'forceNetmask1'; Rule = 'skip'; Note = 'written by the exports; uagdeploy.ps1 derives the OVF property from netmask1' },
    @{ Section = 'General'; Key = 'forceNetmask2'; Rule = 'skip'; Note = 'written by the exports; uagdeploy.ps1 derives the OVF property from netmask2' },
    @{ Section = 'General'; Key = 'ip0AllocationMode'; Rule = 'skip'; Note = 'written by the exports; the module derives it from ip0 and v6ip0 (ipMode0)' },
    @{ Section = 'General'; Key = 'ip1AllocationMode'; Rule = 'skip'; Note = 'written by the exports; the module derives it from ip1 and v6ip1 (ipMode1)' },
    @{ Section = 'General'; Key = 'ip2AllocationMode'; Rule = 'skip'; Note = 'written by the exports; the module derives it from ip2 and v6ip2 (ipMode2)' },
    @{ Section = 'General'; Key = 'ipMode'; Rule = 'skip'; Note = 'written by the exports (a display value), read by nothing' },
    @{ Section = 'General'; Key = 'ipModeforNIC2'; Rule = 'skip'; Note = 'written by the exports (a display value), read by nothing' },
    @{ Section = 'General'; Key = 'autoAllowedHostHeaderValues'; Rule = 'skip'; Note = 'computed by the appliance' },
    @{ Section = 'General'; Key = 'adminCertRolledBack'; Rule = 'skip'; Note = 'an appliance status flag' },
    @{ Section = 'General'; Key = 'forcedRestart'; Rule = 'skip'; Note = 'an appliance status flag' },
    @{ Section = 'General'; Key = 'hostClockSyncSupported'; Rule = 'skip'; Note = 'an appliance status flag' }
)
$script:UagUemServiceBySection = @{ Airwatch = 'TUNNEL_GATEWAY'; AirwatchTunnelGateway = 'TUNNEL_GATEWAY'; AirwatchContentGateway = 'CONTENT_GATEWAY'; AirwatchSecureEmailGateway = 'SEG' }

# INI keys the deployment module still writes and the 2609 appliance no longer
# stores (seen live: the first-boot SystemSettings change list in
# admin.log carries tls12Enabled and tls13Enabled only, and the REST reference
# has neither key). Check 7 lists them instead of judging them.
$script:UagLegacyIniKeys = @{
    'General:tls11Enabled' = 'TLS 1.1 is gone from the appliance; 2609 has no such system setting (the module still writes the key, the appliance drops it)'
    'General:ssl30Enabled' = 'SSL 3.0 is gone from the appliance; 2609 has no such system setting (the module still writes the key, the appliance drops it)'
}

function Get-UagIniIntent {
    # One entry per mapped INI key with a value (Section, Key, Value, Path,
    # Rule, Note), the OVF and file keys set apart, the unmapped keys listed.
    param([Parameter(Mandatory)]$Ini)
    $entries = [System.Collections.Generic.List[object]]::new()
    $ovf = [System.Collections.Generic.List[string]]::new()
    $files = [System.Collections.Generic.List[string]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()
    $unmapped = [System.Collections.Generic.List[string]]::new()
    $legacy = [System.Collections.Generic.List[string]]::new()
    # The script's own hand-off, never in the INI: -ceipEnabled false.
    $entries.Add([pscustomobject]@{ Section = '(deploy)'; Key = '-ceipEnabled false'; Value = 'false'; Path = 'systemSettings.ceipEnabled'; Rule = 'bool'; Note = 'passed by the script to uagdeploy.ps1; the INI key ceipEnabled is inert' })
    foreach ($section in @($Ini.Keys)) {
        $tbl = $Ini[$section]
        if ($null -eq $tbl) { continue }
        # [Airwatch] builds the Tunnel only with tunnelGatewayEnabled=true.
        $gateNote = ''
        if ($section -eq 'Airwatch' -and ((Get-UagSectionValue -Ini $Ini -Section 'Airwatch' -Key 'tunnelGatewayEnabled') -ine 'true')) { $gateNote = 'no service from [Airwatch] without tunnelGatewayEnabled=true' }
        $wrpDefault = ''
        if ($section -match '^WebReverseProxy(\d*)$') { $wrpDefault = if ($Matches[1]) { $Matches[1] } else { '0' } }
        foreach ($key in @($tbl.Keys)) {
            $val = [string]$tbl[$key]
            if ($val -eq '') { continue }
            $m = $null
            foreach ($cand in $script:UagIniIntentMap) {
                $secOk = $false
                foreach ($cs in @($cand.Section)) {
                    if (($section -eq $cs) -or ($cs.EndsWith('N') -and $section -match ('^' + [regex]::Escape($cs.Substring(0, $cs.Length - 1)) + '\d*$'))) { $secOk = $true; break }
                }
                $keyOk = ($key -eq $cand.Key) -or ($cand.Key.EndsWith('N') -and $key -match ('^' + [regex]::Escape($cand.Key.Substring(0, $cand.Key.Length - 1)) + '\d+$'))
                if ($secOk -and $keyOk) { $m = $cand; break }
            }
            if ($null -eq $m) { $unmapped.Add("[$section] $key"); continue }
            if ($script:UagLegacyIniKeys.ContainsKey("${section}:$key")) { $legacy.Add("[$section] $key=$val`: $($script:UagLegacyIniKeys["${section}:$key"])"); continue }
            $rule = [string]$m['Rule']
            if ($rule -eq 'ovf') { $ovf.Add("[$section] $key"); continue }
            if ($rule -eq 'file') { $files.Add("[$section] $key"); continue }
            if ($rule -eq 'skip') { $skipped.Add("[$section] $key$(if ($m.ContainsKey('Note')) { ": $($m['Note'])" })"); continue }
            if ($gateNote) { $skipped.Add("[$section] $key`: $gateNote"); continue }
            $path = [string]$m['Path']
            if ($key -match '(\d+)$') { $path = $path.Replace('<N>', $Matches[1]) }
            if ($path.Contains('<SVC>')) { $path = $path.Replace('<SVC>', [string]$script:UagUemServiceBySection[$section]) }
            $path = [regex]::Replace($path, '<([A-Za-z0-9_]+)>', { param($mm)
                $k = $mm.Groups[1].Value
                if ($tbl.ContainsKey($k) -and ([string]$tbl[$k]) -ne '') { return [string]$tbl[$k] }
                if ($k -eq 'instanceId' -and $wrpDefault) { return $wrpDefault }
                return '' })
            $entries.Add([pscustomobject]@{ Section = $section; Key = $key; Value = $val; Path = $path; Rule = $rule; Note = $(if ($m.ContainsKey('Note')) { [string]$m['Note'] } else { '' }) })
        }
    }
    return [pscustomobject]@{ Entries = @($entries); Ovf = @($ovf); Files = @($files); Skipped = @($skipped); Unmapped = @($unmapped); Legacy = @($legacy) }
}

function Resolve-UagIntentPath {
    # The value at a dot path of the aggregate; a segment may select one list
    # item with [k=v,k2=v2] on the item's own properties. $null when absent.
    param($Object, [string]$Path, $System)
    $cur = $Object
    if ($Path.StartsWith('system.')) { $cur = $System; $Path = $Path.Substring(7) }
    # Segments split on '.', never inside a [selector] (values carry dots).
    $segs = [System.Collections.Generic.List[string]]::new()
    $sb = [System.Text.StringBuilder]::new(); $depth = 0
    foreach ($ch in $Path.ToCharArray()) {
        if ($ch -eq '[') { $depth++ } elseif ($ch -eq ']') { $depth-- }
        if ($ch -eq '.' -and $depth -eq 0) { $segs.Add($sb.ToString()); $null = $sb.Clear() } else { $null = $sb.Append($ch) }
    }
    $segs.Add($sb.ToString())
    foreach ($seg in $segs) {
        if ($null -eq $cur) { return $null }
        $name = $seg; $sel = $null
        if ($seg -match '^([^\[]+)\[(.+)\]$') { $name = $Matches[1]; $sel = $Matches[2] }
        $cur = Get-UagProp $cur $name
        if ($null -ne $sel) {
            $conds = @($sel -split ',' | ForEach-Object { $kv = $_ -split '=', 2; @{ K = $kv[0]; V = $(if ($kv.Count -gt 1) { $kv[1] } else { '' }) } })
            $hit = $null
            foreach ($item in @($cur)) {
                if ($null -eq $item) { continue }
                $miss = @($conds | Where-Object { ([string](Get-UagProp $item $_.K)) -ne $_.V })
                if ($miss.Count -eq 0) { $hit = $item; break }
            }
            $cur = $hit
        }
    }
    return $cur
}

function Test-UagIntentValue {
    # One expected INI value against one aggregate value under a rule.
    param([string]$Expected, $Actual, [string]$Rule)
    if ($null -eq $Actual) { return $false }
    $a = [string]$Actual
    switch ($Rule) {
        'bool'    { return ($a.Trim().ToLowerInvariant() -eq $Expected.Trim().ToLowerInvariant()) }
        'boolTrueOnly' { return ($a.Trim().ToLowerInvariant() -eq $Expected.Trim().ToLowerInvariant()) }
        'int'     { $x = 0; $y = 0; if ([int]::TryParse($Expected.Trim(), [ref]$x) -and [int]::TryParse($a.Trim(), [ref]$y)) { return ($x -eq $y) }; return ($a.Trim() -eq $Expected.Trim()) }
        'url'     { return ($a.Trim().TrimEnd('/') -ieq $Expected.Trim().TrimEnd('/')) }
        'istring' { return ($a.Trim() -ieq $Expected.Trim()) }
        # 0.11.22: the INI says STATICV4+STATICV6 where the API says STATICV4_STATICV6.
        'ipmode'  { $x = ConvertTo-UagIpMode -Value $Expected; $y = ConvertTo-UagIpMode -Value $a
                    if ($x -and $y) { return ($x -ceq $y) }
                    return ($a.Trim() -ieq $Expected.Trim()) }
        'ip'      { $p = $null; $q = $null
                    if ([System.Net.IPAddress]::TryParse($Expected.Trim(), [ref]$p) -and [System.Net.IPAddress]::TryParse($a.Trim(), [ref]$q)) { return ($p.Equals($q)) }
                    return ($a.Trim() -eq $Expected.Trim()) }
        'option'  { $norm = { param([string]$v) $v = $v.Trim().ToLowerInvariant(); if (-not $v) { $v = 'onenic' }; if ($v.EndsWith('-l')) { $v = $v.Substring(0, $v.Length - 2) + '-large' }; $v }
                    return ((& $norm $a) -eq (& $norm $Expected)) }
        'thumbprints' { $norm = { param([string]$v) @($v -split ',' | ForEach-Object { ($_ -replace '(?i)^\s*sha\d+\s*[=:]', '') -replace '[^0-9A-Fa-f]', '' } | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object) }
                    return ((@(& $norm $a) -join ',') -eq (@(& $norm $Expected) -join ',')) }
        default   { return ($a.Trim() -ceq $Expected.Trim()) }
    }
}

function Compare-UagIniIntent {
    # Every intent entry against the live aggregate. Returns Results
    # (Section, Key, Path, Expected, Actual, Result ok | mismatch | absent),
    # and the counts.
    param([Parameter(Mandatory)]$Intent, [Parameter(Mandatory)]$Settings, $System)
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @($Intent.Entries)) {
        $actual = Resolve-UagIntentPath -Object $Settings -Path $e.Path -System $System
        # boolTrueOnly (0.8.4): the module writes the key only when the INI says true
        # (uagdeploy.psm1: if ($settings.<section>.<key> -eq "true") { ... }), so an
        # INI 'false' is expected to be absent on the appliance (seen live on
        # airwatchOutboundProxy).
        $res = if ($null -eq $actual) { if ($e.Rule -eq 'boolTrueOnly' -and ([string]$e.Value).Trim() -ieq 'false') { 'ok' } else { 'absent' } } elseif (Test-UagIntentValue -Expected $e.Value -Actual $actual -Rule $e.Rule) { 'ok' } else { 'mismatch' }
        $shown = if ($null -eq $actual) { $(if ($res -eq 'ok') { '<absent: not stored when false>' } else { '<absent>' }) } elseif ($actual -is [array]) { "[$(@($actual) -join ', ')]" } else { [string]$actual }
        $results.Add([pscustomobject]@{ Section = $e.Section; Key = $e.Key; Path = $e.Path; Rule = $e.Rule; Expected = (Protect-Text $e.Value); Actual = (Protect-Text $shown); Result = $res; Note = $e.Note })
    }
    return [pscustomobject]@{ Results = @($results); Ok = @($results | Where-Object { $_.Result -eq 'ok' }).Count; Mismatch = @($results | Where-Object { $_.Result -eq 'mismatch' }).Count; Absent = @($results | Where-Object { $_.Result -eq 'absent' }).Count }
}

function Get-UagCheckLines {
    # The console form of Test-UagDeployed's checks.
    param([AllowEmptyCollection()][object[]]$Checks)
    foreach ($c in @($Checks)) {
        $tag = switch ($c.Result) { 'ok' { '[ok]' } 'failed' { '[FAILED]' } 'reported' { '[reported]' } default { '[not run]' } }
        "$tag $($c.Number). $($c.Name): $($c.Detail)"
    }
}

function Get-UagVerifyExpectation {
    # The intent for Test-UagDeployed from the live aggregate and the row's
    # INI: Release (the OVA named in the INI; -ExpectRelease overrides),
    # Services (the INI's sections under the module's conditions, else the
    # live enabled services), Quiesce (the INI's quiesceMode, else no
    # intent), Ip0 and the health check URL of the appliance, and the
    # key-by-key intent of check 7. Returns Expected, Intent and Line.
    # -RowIni (0.10.8): the parsed INI as the row would deploy it (the
    # NewName column and the override columns applied, Get-UagRowIni), read
    # in place of the file; -IniPath then only names the file in the line.
    param([Parameter(Mandatory)]$Settings, [string]$IniPath, [string]$ExpectRelease, $RowIni, [switch]$InService)
    $identity = Get-UagIdentity $Settings
    $expected = @{ Release = ''; Services = @(); Quiesce = $null; Ip0 = [string]$identity.Ip0
                   HealthCheckUrl = [string](Get-UagProp (Get-UagProp $Settings 'systemSettings') 'healthCheckUrl') }
    $intent = $null; $line = ''
    if ($IniPath) {
        $ini = if ($null -ne $RowIni) { $RowIni } else { ConvertFrom-UagDeployIni $IniPath }
        $expected.Services = @(Get-UagIniServices -Ini $ini)
        $rel = Get-UagOvaRelease -Source (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'source')
        # 0.11.1: YY.MM.P, so check 3 tells a patch release from the one before it.
        if ($rel) { $expected.Release = $rel.Full }
        $expected.Quiesce = ((Get-UagSectionValue -Ini $ini -Section 'General' -Key 'quiesceMode') -ieq 'true')
        $intent = Get-UagIniIntent -Ini $ini
        # 0.11.4 (before, an INI with several reverse proxy instances read 'WEB_REVERSE_PROXY' once
        # per instance): the line names each service once, with the number of its instances behind
        # it, as check 4 and the second verification of a cycle do (Format-UagServiceList). Services
        # itself keeps one entry per instance for check 4.
        $line = "intent from $(Split-Path -Leaf $IniPath): services $(Format-UagServiceList -Services $expected.Services); release $(if ($expected.Release) { $expected.Release } else { 'unknown' }); quiesceMode $($expected.Quiesce.ToString().ToLower()); $($intent.Entries.Count) key(s) to compare, $($intent.Unmapped.Count) unmapped$(if (@($intent.Legacy).Count -gt 0) { ", $(@($intent.Legacy).Count) legacy (listed, not judged)" })"
    } else {
        $expected.Services = @(Get-UagSettingsServices -Settings $Settings)
        $line = "no IniFile on the row: the enabled services of the live configuration are expected RUNNING ($(Format-UagServiceList -Services $expected.Services)); release and quiesce are reported, not judged"
    }
    if ($ExpectRelease) { $expected.Release = $ExpectRelease }
    # 0.11.2, -InService (Verify) and the into-service step of a Deploy: the
    # appliance is expected in service whatever its INI says. quiesceMode of an
    # INI is how an appliance boots, not how it is meant to stay: check 5
    # expects false, check 6 then 200, and check 7 leaves the one key out.
    if ($InService) {
        $expected.Quiesce = $false
        if ($null -ne $intent) {
            $intent = [pscustomobject]@{ Entries = @($intent.Entries | Where-Object { -not ([string]$_.Section -eq 'General' -and [string]$_.Key -eq 'quiesceMode') })
                                         Ovf = @($intent.Ovf); Files = @($intent.Files); Skipped = @($intent.Skipped); Unmapped = @($intent.Unmapped); Legacy = @($intent.Legacy) }
            $line = ($line -replace 'quiesceMode (?:true|false); \d+ key\(s\) to compare', "quiesceMode false (in service expected, whatever the INI says); $($intent.Entries.Count) key(s) to compare")
        } else {
            $line = $line -replace 'release and quiesce are reported, not judged', 'the release is reported, not judged; in service expected (quiesceMode false)'
        }
    }
    return [pscustomobject]@{ Expected = $expected; Intent = $intent; Line = $line }
}

function Find-UagDeployedVm {
    # The VM of a deployment told apart by its id (0.11.7): past the child a second
    # VM may carry the name in another folder (a VM elsewhere), so the
    # first VM vCenter lists under the name is never taken for the
    # replacement. (1) A current record newVm (-RecordId) is read by its id
    # (GET /vcenter/vm/{vm}); HTTP 404 is gone, and no name is tried in its
    # place. (2) Else the whole answer under -Name, minus the VMs of
    # -Exclude (the old VM by its id) and minus every id of -Seen.Ids not in
    # -Seen.Replaceable (the record nameSeen of the launch, when it
    # applies): an id OVF Tool was told to replace stays a candidate, since
    # --overwrite may keep it. (3) One candidate is the VM: How 'new' with a
    # record nameSeen, 'replaced' when its id is one of the replaceable ids
    # of the record (listed before the launch, the VM OVF Tool was told to
    # replace: whether --overwrite keeps the id is item 117-1 of docs/NOT-YET-PROVEN.md),
    # 'only' without a record. None: Absent. (4) Several: the folder
    # of -Scope breaks the tie when exactly one of them is listed for it
    # (Find-UagVCenterVmInFolder): How 'folder'; else Doubt, and the caller
    # decides as 0.11.6 did. It calls Find-UagVCenterVm,
    # Find-UagVCenterVmInFolder and Get-UagVCenterVmById only, so a Verify
    # worker can define it; it prints nothing. A failed request throws.
    # Returns Vm (name, vm, power_state; $null when none), How ('record',
    # 'new', 'folder', 'only' or ''), Gone, Absent, Candidates, Excluded
    # (vm, power_state, why), InFolder (the candidates the folder listed),
    # Doubt ('' or why the VM cannot be told) and RecordName (the name the
    # record gives, for the texts of a VM renamed since).
    #
    # A VM can change its id and stay (removed
    # from the inventory and registered again), so a record id answering
    # HTTP 404 is gone only when the name has no candidate either (the
    # whole answer minus the old VM and the VMs listed before the launch);
    # with candidates the answer is a doubt (RecordGone), Vm stays $null, and
    # every caller keeps its doubt rule: nothing is set back on it and no
    # VM of it is taken for the replacement. One candidate alone is Vm with
    # How 'reregistered' (the only VM of the name now, as through 0.11.6),
    # never recorded as newVm, never recorded as a VM left behind, and
    # RecordGone still set. A VM listed under the name before the launch and
    # not replaceable stays a candidate when its power state is no longer the
    # one -Seen.States recorded (OVF Tool may keep the id of a VM it
    # replaces); alone it is How 'changed', never recorded as newVm.
    param([string]$VcHost, [int]$Port, [string]$Token, [string]$Name, [string]$RecordId, [string]$RecordName,
          [AllowEmptyCollection()][string[]]$Exclude = @(), $Seen, $Scope)
    $out = [ordered]@{ Vm = $null; How = ''; Gone = $false; Absent = $false; Candidates = @(); Excluded = @(); InFolder = @(); Doubt = ''; All = @(); RecordName = $RecordName; RecordGone = $false }
    $done = { param([hashtable]$Set) foreach ($k in @($Set.Keys)) { $out[$k] = $Set[$k] }; return [pscustomobject]$out }
    $recordGone = $false
    if ($RecordId) {
        $vm = Get-UagVCenterVmById -VcHost $VcHost -Port $Port -Token $Token -VmId $RecordId
        if ($null -ne $vm) { return (& $done @{ Vm = $vm; How = 'record'; Candidates = @($vm) }) }
        $recordGone = $true
    }
    $all = @(Find-UagVCenterVm -VcHost $VcHost -Port $Port -Token $Token -Name $Name)
    $ex = @($Exclude | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $seenIds = @(); $replaceable = @(); $states = $null
    if ($null -ne $Seen) {
        $seenIds = @(@(Get-UagProp $Seen 'Ids') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $replaceable = @(@(Get-UagProp $Seen 'Replaceable') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $states = Get-UagProp $Seen 'States'
    }
    $out['All'] = @($all)
    $left = [System.Collections.Generic.List[object]]::new()
    $cand = [System.Collections.Generic.List[object]]::new()
    $changed = [System.Collections.Generic.List[string]]::new()
    foreach ($v in $all) {
        $id = [string]$v.vm
        if ($id -in $ex) { $left.Add([pscustomobject]@{ vm = $id; power_state = [string]$v.power_state; why = 'the old VM' }); continue }
        if ($id -in $seenIds -and $id -notin $replaceable) {
            $was = [string](Get-UagProp $states $id)
            if (-not $was -or -not [string]$v.power_state -or [string]$v.power_state -eq $was) { $left.Add([pscustomobject]@{ vm = $id; power_state = [string]$v.power_state; why = 'listed under the name before the launch' }); continue }
            $changed.Add($id)
        }
        $cand.Add($v)
    }
    if ($recordGone) {
        if ($cand.Count -eq 0) { return (& $done @{ Gone = $true; Absent = $true; Excluded = @($left) }) }
        if ($cand.Count -eq 1) { return (& $done @{ Vm = $cand[0]; How = 'reregistered'; Candidates = @($cand); Excluded = @($left); RecordGone = $true }) }
        return (& $done @{ Candidates = @($cand); Excluded = @($left); RecordGone = $true
                           Doubt = "the VM this run identified after its launch ($RecordId) is no longer in vCenter under its id, and $(@($cand | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ') $(if ($cand.Count -eq 1) { 'carries' } else { 'carry' }) the name now (a VM registered again gets a new id)" })
    }
    if ($cand.Count -eq 0) { return (& $done @{ Absent = $true; Excluded = @($left) }) }
    $fid = [string](Get-UagProp $Scope 'FolderId')
    if ($cand.Count -eq 1) {
        $how1 = if ($null -eq $Seen) { 'only' } elseif ([string]$cand[0].vm -in $changed) { 'changed' } elseif ([string]$cand[0].vm -in $seenIds) { 'replaced' } else { 'new' }
        # 0.11.7: a VM of the name new since the launch counts as the VM of the deployment only when the folder it went
        # to lists it, once this folder is known (How 'only', no record of a launch: -Mode Verify of a fleet, judged as
        # through 0.11.6, since the INI names where a VM goes). OVF Tool made the VM in this folder, so a VM the folder
        # does not list is not it: Absent, the VM left out with its reason and Doubt saying so (no caller takes it for
        # the replacement or records it as the VM left behind). A list which cannot be read is a doubt with the VM a
        # candidate.
        if ($how1 -eq 'new' -and $null -ne $Scope -and [bool](Get-UagProp $Scope 'Known') -and $fid) {
            $one = [string]$cand[0].vm
            $listed1 = $null
            try { $listed1 = @(Find-UagVCenterVmInFolder -VcHost $VcHost -Port $Port -Token $Token -Name $Name -FolderId $fid | ForEach-Object { [string]$_.vm }) }
            catch { return (& $done @{ Candidates = @($cand); Excluded = @($left); Doubt = "the VMs of the folder it goes to could not be listed ($(Protect-Text ([string]$_.Exception.Message)))" }) }
            # 0.11.7: a VM not listed for the folder which is powered on
            # is a doubt, never Absent: the folder may have been renamed or moved since the launch, and the path
            # resolved afresh names another folder, so a restore never powers the old VM on beside it.
            if ($one -notin @($listed1) -and [string]$cand[0].power_state -eq 'POWERED_ON') {
                return (& $done @{ Candidates = @($cand); Excluded = @($left); Doubt = "the only VM named '$Name' ($one) is powered on and not listed for the folder the new VM goes to (the folder may have been renamed or moved since the launch)" })
            }
            if ($one -notin @($listed1)) {
                $left.Add([pscustomobject]@{ vm = $one; power_state = [string]$cand[0].power_state; why = 'not in the folder the new VM goes to' })
                return (& $done @{ Absent = $true; Excluded = @($left); Doubt = "the only VM of the name ($one) is not listed for the folder the new VM goes to" })
            }
            return (& $done @{ Vm = $cand[0]; How = $how1; Candidates = @($cand); Excluded = @($left); InFolder = @($cand) })
        }
        return (& $done @{ Vm = $cand[0]; How = $how1; Candidates = @($cand); Excluded = @($left) })
    }
    if ($null -eq $Scope -or -not [bool](Get-UagProp $Scope 'Known') -or -not $fid) {
        return (& $done @{ Candidates = @($cand); Excluded = @($left); Doubt = 'the folder the VM goes to is not known' })
    }
    $listed = @(Find-UagVCenterVmInFolder -VcHost $VcHost -Port $Port -Token $Token -Name $Name -FolderId $fid | ForEach-Object { [string]$_.vm })
    $inF = @($cand | Where-Object { [string]$_.vm -in $listed })
    if ($inF.Count -eq 1) { return (& $done @{ Vm = $inF[0]; How = 'folder'; Candidates = @($cand); Excluded = @($left); InFolder = @($inF) }) }
    return (& $done @{ Candidates = @($cand); Excluded = @($left); InFolder = @($inF); Doubt = "$($inF.Count) of them are listed for this folder" })
}

function Test-UagDeployed {
    # The seven checks for one appliance, each with its
    # evidence under -Dir. -Expected holds the intent: Release (YY.MM or ''),
    # Services (identifiers), Quiesce ($true, $false, or $null = no intent,
    # reported only), Ip0 and HealthCheckUrl. -VCenter (HostName, Port,
    # Credential, VmName) enables check 1; -Intent (Get-UagIniIntent) with
    # -Settings (the live aggregate) enables check 7. Returns Ok and the
    # Checks (Number, Name, Result ok | failed | reported | notRun, Detail,
    # Evidence). The quiesce reader is the lifted Get-UagQuiesceMode, so the
    # session is handed to the lifted readers for the duration.
    # -NoIntentReason (0.10.3): why the caller gives check 7 no intent, for
    # the line and the record of the check; without it the reason is the one
    # of a row without an INI ('no IniFile on the row'). The second
    # verification of a cycle leaves the INI out on purpose and says so.
    param([Parameter(Mandatory)]$Auth, [Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][hashtable]$Expected,
          [int]$PollSeconds = 10, [int]$ServiceWaitSeconds = 600, [switch]$SkipCertificateCheck, [hashtable]$VCenter, $Intent, $Settings, [string]$NoIntentReason = '')
    $null = [IO.Directory]::CreateDirectory($Dir)
    $script:UagLiftedAuth = $Auth
    $checks = [System.Collections.Generic.List[object]]::new()
    $add = { param([int]$Number, [string]$Name, [string]$Result, [string]$Detail, [string]$Evidence)
             $checks.Add([pscustomobject]@{ Number = $Number; Name = $Name; Result = $Result; Detail = $Detail; Evidence = $Evidence }) }

    # 1. The VM in vCenter, powered on (vSphere Automation API).
    # 0.10.1: -VCenter may carry the session of the caller (Token, and the
    # API generation in Flavor), opened once per vCenter before the fleet
    # loop of Verify: the check then neither logs in nor closes it. Refused
    # (the text of a login refused once before the loop) fails the check
    # without a login, so a wrong password costs one failed login per
    # vCenter, never one per row. Two or more VMs under the name fail the
    # check as ambiguous, naming their ids (one of them powered on proved
    # nothing about the appliance verified).
    $ev0 = Join-Path $Dir 'vcenter.json'
    # 0.11.7: the VM check 1 identified (Id, Name, PowerState, How), for the record newVm of the caller.
    $vmFound = $null
    if ($null -eq $VCenter) { & $add 1 'VM in vCenter' 'notRun' 'no vCenter lookup (no vi:// target in the INI, -NoVCenterCheck, or no credential for its vCenter: -VCenterCredential or -VCenterCredentialByHost)' '' }
    elseif ($VCenter.ContainsKey('Refused') -and $VCenter.Refused) {
        & $add 1 'VM in vCenter' 'failed' "not run: the vCenter login to $($VCenter.HostName) was refused once before the checks and is not tried again for this row ($($VCenter.Refused))" ''
    }
    else {
        $tok = $null; $own = $true
        if ($VCenter.ContainsKey('Token') -and $VCenter.Token) {
            $tok = [string]$VCenter.Token; $own = $false
            if ($VCenter.ContainsKey('Flavor') -and $VCenter.Flavor) { $script:UagVcFlavor["$($VCenter.HostName):$([int]$VCenter.Port)".ToLowerInvariant()] = [string]$VCenter.Flavor }
        }
        # 0.11.7: the VM of
        # the deployment is told apart by its id (Find-UagDeployedVm): a current record
        # newVm (VmId) is read by its id, the VMs listed under the name before the
        # launch (Seen) and the old VM (Exclude) are left out, and the folder (Scope)
        # breaks a tie. Several VMs with no folder to tell them apart fail as
        # ambiguous, naming the ids, their power states and the folder to look in,
        # never advice to rename a VM. -VCenter.ScopePlan (Deploy and Cycle, in this
        # process only) lets the check resolve the folder once when it needs it; a
        # Verify worker gets the scope resolved before its loop (Scope) and never
        # walks a folder itself, so the walk is called only where it is defined.
        $hc = [string]$VCenter.HostName; $vn = [string]$VCenter.VmName
        $fd = $null; $scopeUsed = $VCenter['Scope']
        try {
            if ($own) { $tok = Get-UagVCenterSession -VcHost $hc -Port ([int]$VCenter.Port) -Credential $VCenter.Credential }
            $fdArgs = @{ VcHost = $hc; Port = [int]$VCenter.Port; Token = $tok; Name = $vn; RecordId = [string]$VCenter['VmId']; RecordName = [string]$VCenter['VmRecordName']
                         Exclude = @(@($VCenter['Exclude']) | Where-Object { $_ }); Seen = $VCenter['Seen']; Scope = $scopeUsed }
            $fd = Find-UagDeployedVm @fdArgs
            if ($null -eq $fd.Vm -and $fd.Doubt -and $null -eq $scopeUsed -and $null -ne $VCenter['ScopePlan'] -and $null -ne (Get-Command Get-UagPlanNameScope -CommandType Function -ErrorAction SilentlyContinue)) {
                $sc = Get-UagPlanNameScope -Plan $VCenter['ScopePlan'] -VcHost $hc -Port ([int]$VCenter.Port) -Token $tok -Cache @{}
                if ($sc.Known) { $scopeUsed = $sc; $fdArgs['Scope'] = $sc; $fd = Find-UagDeployedVm @fdArgs }
            }
            $scopeText = if ($null -ne $scopeUsed -and [bool](Get-UagProp $scopeUsed 'Known')) { Get-UagNameScopeText -Scope $scopeUsed } else { '' }
            if ($null -ne $fd.Vm) { $vmFound = [pscustomobject]@{ Id = [string]$fd.Vm.vm; Name = [string]$fd.Vm.name; PowerState = [string]$fd.Vm.power_state; How = [string]$fd.How } }
            $whole = @(if ($fd.How -eq 'record') { $fd.Candidates } else { $fd.All })
            Write-Utf8File -Path $ev0 -Text ([pscustomobject]@{ vcenter = $hc; name = $vn; at = (Get-Date).ToString('o')
                                                                 found = @($whole | ForEach-Object { [pscustomobject]@{ name = $_.name; vm = $_.vm; power_state = $_.power_state } })
                                                                 how = [string]$fd.How; chosen = $(if ($fd.Vm) { [string]$fd.Vm.vm } else { '' }); record = [string]$VCenter['VmId']
                                                                 excluded = @($fd.Excluded); scope = $scopeText } | ConvertTo-Json -Depth 4)
            $states = { param([object[]]$vms) return (@($vms | ForEach-Object { "$($_.vm) $($_.power_state)" }) -join ', ') }
            if ($fd.Gone) { & $add 1 'VM in vCenter' 'failed' "the VM this run identified after its launch ($($VCenter['VmId']), '$($VCenter['VmRecordName'])') is no longer in vCenter $hc" $ev0 }
            elseif ($fd.Absent -and @($fd.Excluded).Count -gt 0) { & $add 1 'VM in vCenter' 'failed' "no VM named '$vn' in vCenter $hc besides the VMs left out ($(@($fd.Excluded | ForEach-Object { "$($_.vm) $($_.power_state): $($_.why)" }) -join '; '))" $ev0 }
            elseif ($fd.Absent) { & $add 1 'VM in vCenter' 'failed' "no VM named '$vn' in vCenter $hc" $ev0 }
            elseif ($null -eq $fd.Vm -and [bool]$fd.RecordGone) {
                # 0.11.7: the recorded id answers 404 and several VMs carry the name now.
                & $add 1 'VM in vCenter' 'failed' "the VM this run identified after its launch ($($VCenter['VmId']), '$($VCenter['VmRecordName'])') is no longer in vCenter $hc under its id, and $(@($fd.Candidates).Count) VMs carry the name '$vn' now ($(& $states $fd.Candidates)): check in vCenter whether one of them is this VM registered again (vcenter.json lists them)" $ev0
            }
            elseif ($null -eq $fd.Vm -and @($fd.Candidates).Count -eq 1) {
                # 0.11.7: one VM of the name, powered on and not listed for the folder.
                & $add 1 'VM in vCenter' 'failed' "not told apart: $($fd.Doubt) in vCenter $hc ($(& $states $fd.Candidates)). Where it sits is for vCenter to show (vcenter.json lists it)" $ev0
            }
            elseif ($null -eq $fd.Vm) {
                $look = if ($scopeText) { "; the VM of this appliance goes to $scopeText, and $($fd.Doubt)" } else { "; $($fd.Doubt), so it does not tell them apart" }
                & $add 1 'VM in vCenter' 'failed' "ambiguous: $(@($fd.Candidates).Count) VMs are named '$vn' in vCenter $hc ($(& $states $fd.Candidates))$look. Where each sits is for vCenter to show (vcenter.json lists them)" $ev0
            } else {
                $v = $fd.Vm
                $tag = switch ([string]$fd.How) {
                    'record' { if ([string]$v.name -cne $vn) { ", the VM this run identified after its launch under '$vn'" } else { ', the VM this run identified after its launch' } }
                    'new'    { ', new since the launch' }
                    'replaced' { ', under the id of the VM the run let ovftool --overwrite replace' }
                    'folder' { ", the one of them in $scopeText" }
                    'reregistered' { ", the only VM of the name now: the VM this run identified after its launch ($($VCenter['VmId'])) is no longer in vCenter under its id, so this one is taken as through 0.11.6" }
                    'changed' { ', a VM listed under the name before the launch whose power state changed since' }
                    default  { '' }
                }
                if ([string]$v.power_state -ne 'POWERED_ON') { & $add 1 'VM in vCenter' 'failed' "VM '$($v.name)' ($($v.vm)$tag) is $($v.power_state) in vCenter $hc" $ev0 }
                else { & $add 1 'VM in vCenter' 'ok' "VM '$($v.name)' ($($v.vm)$tag) is POWERED_ON in vCenter $hc" $ev0 }
            }
        } catch { & $add 1 'VM in vCenter' 'failed' "vCenter lookup failed: $($_.Exception.Message)" $ev0 }
        finally { if ($tok -and $own) { Close-UagVCenterSession -VcHost $hc -Port ([int]$VCenter.Port) -Token $tok } }
    }

    # 2. /rest/v1/monitor/stats answers through the guard with the stats root.
    $st1 = $null; $ev1 = Join-Path $Dir 'stats-1.xml'
    try {
        $r = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/monitor/stats" -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec $script:RequestTimeout
        Write-Utf8File -Path $ev1 -Text $r.Content
        $st1 = ConvertFrom-UagStats -Xml $r.Content
        & $add 2 'stats answer' 'ok' "accessPointStatusAndStats answered, uagVersion $($st1.Version)" $ev1
    } catch {
        & $add 2 'stats answer' 'failed' $_.Exception.Message $ev1
    }

    # 3. uagVersion against the release expected (Get-UagVersion reads both).
    #    0.11.1: an expectation written YY.MM.P (the OVA named in the INI
    #    gives this form, and -ExpectRelease may) compares the patch level
    #    too, so 26.09.1 is told from 26.09.0; a uagVersion with no third
    #    number counts as patch 0, as the lifted reader has it. An
    #    expectation written YY.MM compares the release alone, as before.
    if ($null -eq $st1) { & $add 3 'release' 'notRun' 'no stats' '' }
    elseif ([string]::IsNullOrWhiteSpace($Expected.Release)) { & $add 3 'release' 'reported' "uagVersion $($st1.Version) (no expected release: give the row an IniFile or pass -ExpectRelease)" $ev1 }
    else {
        $live = Get-UagVersion -Stats $st1.Version
        $want = Get-UagVersion -Stats ([string]$Expected.Release)
        $patchAsked = ([string]$Expected.Release -match '^\s*\d{2}\.\d{2}\.\d+')
        $sameRelease = ($live -and $want -and $live.Release -eq $want.Release)
        if ($sameRelease -and (-not $patchAsked -or $live.Patch -eq $want.Patch)) { & $add 3 'release' 'ok' "uagVersion $($st1.Version) is release $($Expected.Release)" $ev1 }
        elseif ($sameRelease) { & $add 3 'release' 'failed' "uagVersion '$($st1.Version)' is not $($Expected.Release): the release is the one expected and its patch level is not (patch $($live.Patch), expected $($want.Patch))" $ev1 }
        else { & $add 3 'release' 'failed' "uagVersion '$($st1.Version)' is not release $($Expected.Release)" $ev1 }
    }

    # 4. Every expected edge service RUNNING on two consecutive reads
    # -PollSeconds apart, within -ServiceWaitSeconds of the first read. After
    # a first boot the stats document lags the services by a minute or more
    # (seen live: the stats named no edge service until a minute after Horizon
    # was up), and a service re-registering after an import drops out of the
    # document for a while (seen live: the Tunnel Gateway reported on the
    # first read of the second verification, missing ten seconds later, back
    # afterwards), so a read without every service resets the pair and the
    # poll goes on until the window ends.
    $ev2 = Join-Path $Dir 'stats-2.xml'
    if ($null -eq $st1) { & $add 4 'edge services' 'notRun' 'no stats' '' }
    else {
        $wanted = @($Expected.Services)
        $judge = {
            param($st)
            $states = @(Get-UagServiceStates -StatsRoot $st.Root -Expected $wanted)
            $down = @($st.Services | Where-Object { $_.Status -ne 'RUNNING' } | ForEach-Object { "$($_.Node)=$($_.Status)" } | Select-Object -Unique)
            $missing = @($states | Where-Object { -not $_.Ok } | ForEach-Object { "$($_.Identifier)=$($_.Status)" } | Select-Object -Unique)
            [pscustomobject]@{ Stats = $st; States = $states; Why = @($missing + $down); Ok = (($missing.Count + $down.Count) -eq 0) }
        }
        $waitStarted = Get-Date; $waited = 0; $shownWait = ''; $waitErr = ''; $reads = 1
        $waitDeadline = $waitStarted.ToUniversalTime().AddSeconds([math]::Max(0, $ServiceWaitSeconds))
        $prev = & $judge $st1; $last = $null; $dropped = [System.Collections.Generic.List[string]]::new()
        $confirmed = $false
        while (-not $confirmed) {
            if (-not $prev.Ok) {
                # keep polling for a first good read while the window is open
                if ((Get-Date).ToUniversalTime() -ge $waitDeadline) { break }
                $pending = ($prev.Why -join ' ')
                if ($pending -ne $shownWait -and (Get-Command Write-UiText -ErrorAction SilentlyContinue)) { Write-UiText "    [$(Get-Date -Format 'HH:mm:ss')] edge services not yet: $pending (waiting up to $ServiceWaitSeconds s)"; $shownWait = $pending }
                # (0.9.0) A cycle collects the exited uagdeploy children of its block between the polls.
                Invoke-UagBetweenPolls
                Start-Sleep -Seconds ([math]::Max(1, $PollSeconds))
                try {
                    $rA = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/monitor/stats" -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec $script:RequestTimeout
                    $reads++
                    Write-Utf8File -Path $ev1 -Text $rA.Content
                    $prev = & $judge (ConvertFrom-UagStats -Xml $rA.Content)
                } catch { $waitErr = $_.Exception.Message; break }
                $waited = [int]((Get-Date).ToUniversalTime() - $waitStarted.ToUniversalTime()).TotalSeconds
                continue
            }
            # a good read: the confirming read -PollSeconds later
            Invoke-UagBetweenPolls
            Start-Sleep -Seconds $PollSeconds
            try {
                $r2 = Invoke-UagAuthRequest -Auth $Auth -Method GET -Uri "$($Auth.BaseUri)/rest/v1/monitor/stats" -Accept 'application/xml, text/xml, */*' -ExpectContentType '' -TimeoutSec $script:RequestTimeout
                $reads++
                Write-Utf8File -Path $ev2 -Text $r2.Content
                $last = & $judge (ConvertFrom-UagStats -Xml $r2.Content)
            } catch { $waitErr = "the second stats read failed: $($_.Exception.Message)"; break }
            if ($last.Ok) { $confirmed = $true; break }
            # the pair broke: note it, and start over while the window is open
            foreach ($w in $last.Why) { if (-not $dropped.Contains($w)) { $dropped.Add($w) } }
            $waited = [int]((Get-Date).ToUniversalTime() - $waitStarted.ToUniversalTime()).TotalSeconds
            if ((Get-Date).ToUniversalTime() -ge $waitDeadline) { break }
            if (Get-Command Write-UiText -ErrorAction SilentlyContinue) { Write-UiText "    [$(Get-Date -Format 'HH:mm:ss')] edge services reported, then $($last.Why -join ' ') on the next read; the pair starts over (waiting up to $ServiceWaitSeconds s)" }
            Write-Utf8File -Path $ev1 -Text $r2.Content
            $prev = $last; $last = $null; $shownWait = ''
        }
        $waitNote = $(if ($waited -gt 0) { " (reported after $waited s)" } else { '' })
        $dropNote = $(if ($dropped.Count -gt 0) { "; dropped out once between reads and came back: $($dropped -join ' ')" } else { '' })
        if ($waitErr) { & $add 4 'edge services' 'failed' "a stats read failed while waiting for the services: $waitErr" $ev1 }
        elseif ($confirmed) {
            $text = Format-UagServiceList -Services @($last.States | ForEach-Object { "$($_.Identifier)=$($_.Status)" }) -Separator ' '
            if ($wanted.Count -eq 0) {
                $listed = ($last.Stats.Services | ForEach-Object { "$($_.Node)=$($_.Status)" }) -join ' '
                & $add 4 'edge services' 'reported' "no edge service expected; the stats list: $(if ($listed) { $listed } else { 'none' })$dropNote" $ev2
            } else { & $add 4 'edge services' 'ok' "$text (RUNNING on both reads, $PollSeconds s apart$waitNote$dropNote)" $ev2 }
        } else {
            $why = @(@($prev.Why) + @($(if ($null -ne $last) { $last.Why } else { @() })) | Select-Object -Unique)
            $after = $(if ($waited -gt 0) { " after waiting $waited s of $ServiceWaitSeconds" } else { '' })
            if ($wanted.Count -eq 0) { & $add 4 'edge services' 'failed' "no service expected, but the stats carry $($why -join ' ')$after" $(if ($null -ne $last) { $ev2 } else { $ev1 }) }
            else { & $add 4 'edge services' 'failed' "not RUNNING on both reads $PollSeconds s apart${after}: $($why -join ' ') ($reads read(s))" $(if ($null -ne $last) { $ev2 } else { $ev1 }) }
        }
    }

    # 5. quiesceMode as intended.
    $q = Get-UagQuiesceMode -Token ''
    $ev5 = Join-Path $Dir 'quiesce.txt'
    Write-Utf8File -Path $ev5 -Text "quiesceMode=$(if ($null -eq $q) { 'unreadable' } else { $q.ToString().ToLower() })`nintended=$(if ($null -eq $Expected.Quiesce) { 'none' } else { ([bool]$Expected.Quiesce).ToString().ToLower() })`n"
    if ($null -eq $q) { & $add 5 'quiesce mode' 'failed' 'quiesceMode not readable (GET /rest/v1/config/system failed)' $ev5 }
    elseif ($null -eq $Expected.Quiesce) { & $add 5 'quiesce mode' 'reported' "quiesceMode=$($q.ToString().ToLower()) (no intent given)" $ev5 }
    elseif ([bool]$q -eq [bool]$Expected.Quiesce) { & $add 5 'quiesce mode' 'ok' "quiesceMode=$($q.ToString().ToLower()) as intended" $ev5 }
    else { & $add 5 'quiesce mode' 'failed' "quiesceMode=$($q.ToString().ToLower()), intended $(([bool]$Expected.Quiesce).ToString().ToLower())" $ev5 }

    # 6. The health URL answers as the quiesce state dictates.
    $uri = Get-UagHealthUri -Ip0 ([string]$Expected.Ip0) -HealthCheckUrl ([string]$Expected.HealthCheckUrl)
    $ev6 = Join-Path $Dir 'health.txt'
    if (-not $uri) { & $add 6 'health URL' 'failed' 'no ip0 known (generalSettings.ip0 is empty in the aggregate)' '' }
    else {
        $h = Test-UagHealthUrl -Uri $uri -SkipCertificateCheck:$SkipCertificateCheck
        $want = if ($q -eq $true) { 503 } else { 200 }
        # 0.11.6: the URL is printed and recorded with any user information hidden; the request above went to the URL as the appliance holds it.
        $uriShown = Hide-UagUrlUserInfo -Text $uri -Value
        Write-Utf8File -Path $ev6 -Text "$uriShown`n$($h.Detail)`nexpected=$want`n"
        if ($h.Status -eq $want) { & $add 6 'health URL' 'ok' "$uriShown answered $($h.Status) ($(if ($q -eq $true) { 'quiesced, out of the pool' } else { 'in service' }))" $ev6 }
        else { & $add 6 'health URL' 'failed' "$uriShown answered $($h.Detail); expected $want" $ev6 }
    }
    # 7. The applied configuration against the INI's intent, key by key.
    $ev7 = Join-Path $Dir 'config-check.json'
    if ($null -eq $Intent -or $null -eq $Settings) { & $add 7 'configuration against the INI' 'notRun' $(if ($NoIntentReason) { $NoIntentReason } else { 'no IniFile on the row' }) '' }
    else {
        $sys = $null
        if (@($Intent.Entries | Where-Object { $_.Path -like 'system.*' }).Count -gt 0) { $sys = Get-UagSystemSettings -Token '' }
        # The service-provider metadata: the aggregate's list is empty on 2609
        # even when uploads exist (as seen live), so the entries of
        # [SAMLServiceProviderMetadata] are compared against the dedicated
        # GET /v1/config/sp-metadata, merged into a copy of the aggregate.
        $cmpSettings = $Settings; $spNote = ''
        if (@($Intent.Entries | Where-Object { $_.Section -eq 'SAMLServiceProviderMetadata' }).Count -gt 0) {
            try {
                $spItems = @(Get-UagSpMetadataItems -Token '' -List (Invoke-UagJsonGet -Token '' -Path 'v1/config/sp-metadata'))
                $cmpSettings = $Settings.PSObject.Copy()
                $spList = [pscustomobject]@{ items = @($spItems | ForEach-Object { [pscustomobject]@{ spName = [string]$_.spName; encryptAssertion = $_.encryptAssertion } }) }
                Add-Member -InputObject $cmpSettings -NotePropertyName 'serviceProviderMetadataList' -NotePropertyValue $spList -Force
                $spNote = "; the SP list read from /v1/config/sp-metadata ($($spItems.Count) item(s))"
            } catch { $spNote = "; the SP list could not be read from /v1/config/sp-metadata ($($_.Exception.Message)); the aggregate's list was compared" }
        }
        $cmp = Compare-UagIniIntent -Intent $Intent -Settings $cmpSettings -System $sys
        $legacy = @($(if ($Intent.PSObject.Properties['Legacy']) { $Intent.Legacy } else { @() }))
        Write-Utf8File -Path $ev7 -Text ([pscustomobject]@{ at = (Get-Date).ToString('o'); ok = $cmp.Ok; mismatch = $cmp.Mismatch; absent = $cmp.Absent; systemObjectRead = ($null -ne $sys); spListSource = $spNote.Trim('; ')
                                                             results = @($cmp.Results); ovfKeys = @($Intent.Ovf); fileKeys = @($Intent.Files); skipped = @($Intent.Skipped); unmapped = @($Intent.Unmapped); legacy = $legacy } | ConvertTo-Json -Depth 5)
        $tail = "$($Intent.Ovf.Count) OVF propert$(if ($Intent.Ovf.Count -eq 1) { 'y' } else { 'ies' }), $($Intent.Files.Count) file pointer(s) and $($Intent.Skipped.Count) transformed key(s) not compared, $($Intent.Unmapped.Count) key(s) without a mapping$(if ($legacy.Count -gt 0) { ", $($legacy.Count) legacy key(s) the appliance no longer stores ($(@($legacy | ForEach-Object { ($_ -split '=', 2)[0] }) -join ', '))" })$spNote (config-check.json)"
        if (($cmp.Mismatch + $cmp.Absent) -gt 0) {
            $bad = @($cmp.Results | Where-Object { $_.Result -ne 'ok' } | Select-Object -First 6 | ForEach-Object { "[$($_.Section)] $($_.Key): INI '$($_.Expected)', appliance $($_.Actual)" })
            $spHint = ''
            if (@($cmp.Results | Where-Object { $_.Section -eq 'SAMLServiceProviderMetadata' -and $_.Result -eq 'absent' }).Count -gt 0) { $spHint = "; the appliance stored no service-provider metadata of this name: look for 'UAGW00384: Failed to put the service provider metadata' in admin.log (the file must be SP metadata with an SPSSODescriptor)" }
            & $add 7 'configuration against the INI' 'failed' "$($cmp.Mismatch) key(s) differ, $($cmp.Absent) absent of $(@($cmp.Results).Count) compared: $($bad -join '; ')$(if (($cmp.Mismatch + $cmp.Absent) -gt 6) { '; ...' })$spHint; $tail" $ev7
        } elseif (@($cmp.Results).Count -eq 0) { & $add 7 'configuration against the INI' 'reported' "no mapped key in the INI; $tail" $ev7 }
        else { & $add 7 'configuration against the INI' 'ok' "$($cmp.Ok) key(s) read back equal to the INI; $tail" $ev7 }
    }

    $ok = (@($checks | Where-Object { $_.Result -eq 'failed' }).Count -eq 0)
    Write-Utf8File -Path (Join-Path $Dir 'checks.json') -Text ([pscustomobject]@{ ok = $ok; at = (Get-Date).ToString('o'); checks = @($checks) } | ConvertTo-Json -Depth 6)
    return [pscustomobject]@{ Ok = $ok; Checks = @($checks); Version = $(if ($st1) { $st1.Version } else { '' }); QuiesceMode = $q; Vm = $vmFound }
}

function Invoke-UagVerifyRow {
    # One appliance: login, the aggregate through the guard (identity, ip0,
    # the health check URL, the enabled services), the intent from the row's
    # INI when it has one, then Test-UagDeployed with the evidence under
    # verify/<Name>/. The certificate flag of check 1's vCenter calls comes
    # from the context (VcSkipCert, 0.10.0: the default of the run, on unless
    # -VerifyVCenterCertificate), never from -SkipCertificateCheck, which
    # governs the calls to the appliance; a context without the field leaves
    # the flag of the process as it is.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context)
    $lines = [System.Collections.Generic.List[string]]::new()
    $files = [System.Collections.Generic.List[string]]::new()
    $started = Get-Date
    $status = 'FAILED'; $detail = ''; $identity = $null; $auth = $null; $checks = @()
    $base = "https://$($Row.Fqdn):$($Row.Port)"
    $mode = if ($Row.AuthMode) { $Row.AuthMode } else { 'JWT' }
    $script:RequestTimeout = $Context.TimeoutSec
    if ($Context.ContainsKey('VcSkipCert')) { $script:VcSkipCert = [bool]$Context.VcSkipCert }
    $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new()
    try {
        $dir = Join-Path (Join-Path $Context.RunDir 'verify') (ConvertTo-UagFileToken -Value $Row.Name)
        $null = [IO.Directory]::CreateDirectory($dir)
        $auth = Open-UagRowAuth -Row $Row -Context $Context -BaseUri $base
        $lines.Add("authenticated ($mode)")
        $r = Invoke-UagAuthRequest -Auth $auth -Method GET -Uri "$base/rest/v1/config/settings" -TimeoutSec $Context.TimeoutSec
        $chk = Test-UagSettingsStructure -Json $r.Content
        if (-not $chk.Ok) { throw "the body of GET /rest/v1/config/settings is not the settings aggregate: $($chk.Problems -join '; ')" }
        $settings = $chk.Object
        $identity = Get-UagIdentity $settings
        $iniPath = [string]$Row.PSObject.Properties['IniPath']?.Value
        # 0.10.8: the INI with the edits of the row (the override columns), parsed by the main process.
        $iniRow = $Row.PSObject.Properties['IniEffective']?.Value
        $expArgs = @{ Settings = $settings; IniPath = $iniPath; ExpectRelease = [string]$Context.ExpectRelease }
        if ($null -ne $iniRow) { $expArgs['RowIni'] = $iniRow }
        # 0.11.2: -InService, the appliance expected in service whatever its INI says.
        if ($Context.ContainsKey('InService') -and $Context.InService) { $expArgs['InService'] = $true }
        $exp = Get-UagVerifyExpectation @expArgs
        $lines.Add($exp.Line)
        $vc = $null
        # Per-host credentials: Invoke-UagVerifyMode says
        # whether check 1 calls vCenter (VcCheck: a default credential, or an
        # entry of -VCenterCredentialByHost) and logs in itself, once per vCenter
        # and with the credential of each host. A row never logs in on its own,
        # in this process or in a parallel runspace: it takes the session of its
        # vCenter, the refusal of the one login, or no check 1 when the run
        # holds no credential for the host; without a session check 1 fails.
        $vcOn = if ($Context.ContainsKey('VcCheck')) { [bool]$Context['VcCheck'] } else { [bool]$Context['VCenterCredential'] }
        if ($iniPath -and -not $Context.NoVCenterCheck -and $vcOn) {
            $ini = if ($null -ne $iniRow) { $iniRow } else { ConvertFrom-UagDeployIni $iniPath }
            $ti = Get-UagTargetInfo -Target (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'target')
            # 0.10.7: the VM carries the NewName of the row when the column is filled (Deploy and
            # Cycle write it into the prepared INI), else the name of the INI.
            $vm = Get-UagRowVmName -Row $Row -IniName ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'name'))
            if ($ti -and $vm) {
                $vc = @{ HostName = $ti.HostName; Port = [int]$ti.Port; Credential = $null; VmName = $vm }
                # 0.10.1: the session Invoke-UagVerifyMode opened once for this
                # vCenter, or the refusal of its one login (Get-UagVerifyVcSession).
                $key = "$($ti.HostName):$([int]$ti.Port)".ToLowerInvariant()
                if ($Context.ContainsKey('VcSessions') -and $Context.VcSessions -and $Context.VcSessions.ContainsKey($key)) {
                    $s = $Context.VcSessions[$key]
                    if ($s['NoCredential']) { $vc = $null }
                    elseif ($s.Refused) { $vc['Refused'] = [string]$s.Refused } else { $vc['Token'] = [string]$s.Token; $vc['Flavor'] = [string]$s.Flavor }
                }
                else { $vc['Refused'] = 'no session was opened for this vCenter before the checks' }
                # 0.11.7: the VM folder of the row, resolved before the loop (Get-UagVerifyVmScopes),
                # which breaks a tie between several VMs of the name in check 1.
                if ($null -ne $vc -and $Context.ContainsKey('VmScopes') -and $Context.VmScopes -and $Context.VmScopes.ContainsKey([string]$Row.Name)) { $vc['Scope'] = $Context.VmScopes[[string]$Row.Name] }
            }
        }
        $res = Test-UagDeployed -Auth $auth -Dir $dir -Expected $exp.Expected -Intent $exp.Intent -Settings $settings -VCenter $vc -PollSeconds $Context.PollSeconds -ServiceWaitSeconds $(if ($Context.ContainsKey('ServiceWaitSeconds')) { [int]$Context.ServiceWaitSeconds } else { 600 }) -SkipCertificateCheck:$Context.SkipCertificateCheck
        $checks = @($res.Checks)
        foreach ($l in (Get-UagCheckLines -Checks $checks)) { $lines.Add($l) }
        foreach ($c in $checks) { if ($c.Evidence -and (Test-Path -LiteralPath $c.Evidence -PathType Leaf) -and -not $files.Contains($c.Evidence)) { $files.Add($c.Evidence) } }
        $files.Add((Join-Path $dir 'checks.json'))
        $status = if ($res.Ok) { 'OK' } else { 'FAILED' }
        if (-not $res.Ok) { $detail = (@($checks | Where-Object { $_.Result -eq 'failed' } | ForEach-Object { "$($c = $_; $c.Number). $($c.Name): $($c.Detail)" }) -join '; ') }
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
        Status = $status; Files = @($files); Detail = (Protect-Text $detail); Identity = $identity; Checks = $checks
        DurationSec = [math]::Round(((Get-Date).ToUniversalTime() - $started.ToUniversalTime()).TotalSeconds, 1); Lines = @($lines | ForEach-Object { Protect-Text $_ })
        Log = @($script:UagLiftedLog | ForEach-Object { Protect-Text $_ })
    }
}

function Get-UagVerifyVcSession {
    # The vCenter sessions of a Verify run (0.10.1): one login per distinct
    # vCenter (host:port, in lower case) named by the [General] target of
    # the rows' INIs, in this process, before the fleet loop. Returns a
    # table keyed by host:port; each entry holds HostName, Port, Token and
    # Flavor (the API generation the login found) of an accepted login, or
    # Refused (the error text) when the login failed: such a vCenter is not
    # asked again in this run, by this process or by a worker. A row whose
    # INI cannot be read is left to its worker, which reports the problem.
    # Per-host credentials: each login takes the
    # credential of its host, the one the table of -VCenterCredentialByHost
    # holds for it, else -Credential, the default one
    # (Resolve-UagVcCredential). A vCenter the run holds no credential for
    # gets an entry with NoCredential and no login: check 1 of its rows is
    # not run.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [pscredential]$Credential)
    $out = @{}
    foreach ($r in $Rows) {
        $iniPath = [string](Get-UagProp $r 'IniPath')
        if (-not $iniPath) { continue }
        $ti = $null
        try {
            $iniRow = Get-UagProp $r 'IniEffective'
            $ini = if ($null -ne $iniRow) { $iniRow } else { ConvertFrom-UagDeployIni $iniPath }
            $vm = Get-UagRowVmName -Row $r -IniName ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'name'))
            if ($vm) { $ti = Get-UagTargetInfo -Target (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'target') }
        } catch { continue }
        if (-not $ti) { continue }
        $key = "$($ti.HostName):$([int]$ti.Port)".ToLowerInvariant()
        if ($out.ContainsKey($key)) { continue }
        $entry = @{ HostName = [string]$ti.HostName; Port = [int]$ti.Port; Token = ''; Flavor = ''; Refused = ''; NoCredential = $false }
        $use = Resolve-UagVcCredential -VcHost ([string]$ti.HostName) -Port ([int]$ti.Port) -Default $Credential
        if (-not $use) { $entry.NoCredential = $true; $out[$key] = $entry; continue }
        try {
            $entry.Token = Get-UagVCenterSession -VcHost $ti.HostName -Port ([int]$ti.Port) -Credential $use
            $entry.Flavor = Get-UagVcFlavor -VcHost $ti.HostName -Port ([int]$ti.Port)
            Write-UagVcFlavorNote -VcHost $ti.HostName -Port ([int]$ti.Port)
        } catch {
            $entry.Refused = Protect-Text $_.Exception.Message
            Write-UiWarn "  [warn] vCenter $($ti.HostName): the login failed once and is not tried again in this run (check 1 fails for its rows): $($entry.Refused)"
        }
        $out[$key] = $entry
    }
    return $out
}

function Get-UagVerifyVmScopes {
    # The VM folder of each row of a Verify run (0.11.7), resolved in this process
    # before the fleet loop with the sessions of Get-UagVerifyVcSession, so
    # no worker walks a folder: for a row whose INI (IniEffective, the INI
    # with the edits of its row) names a vi:// target and a VM, and whose
    # vCenter has a session token, Get-UagPlanNameScope on this INI (its
    # [General] folder, else the top of the datacenter its target names),
    # with one cache per vCenter, so a folder is walked once for every row.
    # Check 1 reads a scope only to break a tie between several VMs of the
    # name (Find-UagDeployedVm), so one VM of the name is judged as through
    # 0.11.6 wherever it sits. Returns a table: row Name -> the scope (Known
    # false with its reason on a doubt). Never throws: a row whose scope
    # cannot be built is left out, and its check 1 is judged as through
    # 0.11.6.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [hashtable]$Sessions = @{})
    $out = @{}
    $caches = @{}
    foreach ($r in $Rows) {
        try {
            $iniPath = [string](Get-UagProp $r 'IniPath')
            if (-not $iniPath) { continue }
            $iniRow = Get-UagProp $r 'IniEffective'
            $ini = if ($null -ne $iniRow) { $iniRow } else { ConvertFrom-UagDeployIni $iniPath }
            $vm = Get-UagRowVmName -Row $r -IniName ([string](Get-UagSectionValue -Ini $ini -Section 'General' -Key 'name'))
            if (-not $vm) { continue }
            $ti = Get-UagTargetInfo -Target (Get-UagSectionValue -Ini $ini -Section 'General' -Key 'target')
            if (-not $ti) { continue }
            $key = "$($ti.HostName):$([int]$ti.Port)".ToLowerInvariant()
            if ($null -eq $Sessions -or -not $Sessions.ContainsKey($key)) { continue }
            $tok = [string](Get-UagProp $Sessions[$key] 'Token')
            if (-not $tok) { continue }
            if (-not $caches.ContainsKey($key)) { $caches[$key] = @{} }
            $plan = [pscustomobject]@{ Name = [string]$r.Name; VmName = $vm; TargetInfo = $ti; Ini = $ini }
            $out[[string]$r.Name] = Get-UagPlanNameScope -Plan $plan -VcHost ([string]$ti.HostName) -Port ([int]$ti.Port) -Token $tok -Cache $caches[$key]
        } catch { continue }
    }
    return $out
}

function Invoke-UagVerifyMode {
    # Verify for every selected row, in parallel when -ThrottleLimit allows
    # (reads only); the state file advances to verified or failed; -Resume
    # skips appliances already verified with their evidence present. 0.10.0:
    # the workers get the vCenter certificate flag of this process in their
    # context (VcSkipCert), and the note of the certificate default is
    # printed here, once, when check 1 will call vCenter for a row.
    param([Parameter(Mandatory)][object[]]$Rows, [Parameter(Mandatory)][string]$RunDir, [pscredential]$Cred,
          [int]$ThrottleLimit, [bool]$Resuming)
    $todo = [System.Collections.Generic.List[object]]::new()
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $Rows) {
        if ($Resuming) {
            $st = Get-UagState -RunDir $RunDir -Name $r.Name
            if ($st -and $st.state -eq 'verified' -and $st.steps.PSObject.Properties['verify'] -and $st.steps.verify.result -eq 'ok' -and
                @($st.steps.verify.files | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) }).Count -eq 0) {
                Write-UiText "  [resume] $($r.Name): verified earlier in this run, evidence present; skipped"
                $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $r.Name; Environment = $r.Environment; Fqdn = $r.Fqdn; Step = 'verify'; Result = 'skipped'; DurationSec = 0; Files = @($st.steps.verify.files); Detail = 'already verified (resume)'; Timestamp = (Get-Date -Format 's') })))
                continue
            }
        }
        $todo.Add($r)
    }
    $ctx = @{ RunDir = $RunDir; Credential = $Cred; SamlSessions = (ConvertTo-UagSamlSessionTable -Map $script:UagSamlSessions); Browser = [string]$Browser; InProcess = ($ThrottleLimit -le 1); TimeoutSec = $script:RequestTimeout; SkipCertificateCheck = [bool]$SkipCertificateCheck
              PollSeconds = [int]$VerifyPollSeconds; ServiceWaitSeconds = ([int]$ServiceWaitMinutes * 60); ExpectRelease = [string]$ExpectRelease; InService = [bool]$(if (Test-Path -LiteralPath variable:InService) { $InService } else { $false }); VCenterCredential = $VCenterCredential; NoVCenterCheck = [bool]$NoVCenterCheck
              VcSkipCert = [bool]$script:VcSkipCert }
    # Check 1 calls vCenter with a default credential, or with an entry of -VCenterCredentialByHost alone.
    $callsVc = (($VCenterCredential -or $script:UagVcCredByHost.Count -gt 0) -and -not $NoVCenterCheck -and @($todo | Where-Object { [string](Get-UagProp $_ 'IniPath') }).Count -gt 0)
    if ($callsVc -and $script:VcSkipCert) { Write-UiNote "  [note] $($script:UagVcCertNote)" }
    # 0.10.1: one vCenter login per distinct vCenter before the fleet loop
    # (every worker logged in on its own, so
    # a wrong password cost one failed login per row, and a lockout policy
    # counts each). The workers get the tokens; a refused login is recorded
    # and no worker tries it again. The sessions are closed after the loop.
    $vcSessions = @{}
    if ($callsVc) { $vcSessions = Get-UagVerifyVcSession -Rows @($todo) -Credential $VCenterCredential }
    $ctx['VcSessions'] = $vcSessions
    # 0.11.7: the VM folder of each row, walked here once per vCenter (the workers walk none).
    $ctx['VmScopes'] = $(if ($callsVc) { Get-UagVerifyVmScopes -Rows @($todo) -Sessions $vcSessions } else { @{} })
    # The workers never choose a vCenter credential: they take the sessions opened here (VcCheck says whether there are any).
    $ctx['VcCheck'] = [bool]$callsVc
    $fns = @('Initialize-UiStyle', 'Get-WrappedLines', 'Register-Secret', 'Protect-Text', 'Write-Utf8File', 'Read-Utf8File', 'ConvertTo-UagFileToken',
             'Get-UagBasicHeader', 'Get-UagHttpStatus', 'Get-UagAuth', 'Connect-UagAuth', 'Close-UagAuth', 'Invoke-UagAuthRequest', 'Invoke-UagRequest',
             'Get-UagConnectionHint', 'Test-UagSettingsStructure', 'Get-UagIdentity', 'ConvertFrom-UagStats',
             'ConvertFrom-UagDeployIni', 'ConvertTo-UagIniTable', 'Get-UagOvaRelease', 'Get-UagSectionValue', 'Get-UagIniServices', 'Get-UagSettingsServices',
             'Get-UagServiceStates', 'Get-UagHealthUri', 'Test-UagHealthUrl', 'Test-UagDeployed', 'Invoke-UagVerifyRow',
             'Get-UagIniIntent', 'Resolve-UagIntentPath', 'Test-UagIntentValue', 'Compare-UagIniIntent', 'Get-UagCheckLines', 'Get-UagVerifyExpectation',
             'Get-UagTargetInfo', 'Get-UagVCenterSession', 'Find-UagVCenterVm', 'Close-UagVCenterSession', 'Get-UagProp', 'Open-UagRowAuth',
             # 0.10.1: called by Test-UagDeployed (check 4) and Open-UagRowAuth; a
             # parallel worker lacked them and every reachable appliance failed.
             'Invoke-UagBetweenPolls', 'Format-UagServiceList', 'Get-UagSamlSessionField', 'ConvertTo-UagIoPath',
             # 0.10.7: Invoke-UagVerifyRow names the VM of check 1 through it.
             'Get-UagRowVmName',
             # 0.11.6: check 6 and Test-UagHealthUrl name a health URL through it.
             'Hide-UagUrlUserInfo',
             # 0.11.22: check 7 compares an address mode through it.
             'ConvertTo-UagIpMode',
             # 0.11.7: check 1 tells the VM apart by its id and breaks a tie by the folder
             # resolved before the loop (Get-UagVerifyVmScopes); none of them walks a folder.
             'Find-UagDeployedVm', 'Find-UagVCenterVmInFolder', 'Get-UagVCenterVmById', 'Invoke-UagVcGet', 'Get-UagVcUri', 'Get-UagVcFlavor', 'Get-UagNameScopeText') + $script:UagLiftedFunctionNames
    $limit = $ThrottleLimit
    if ($limit -gt 1) { Write-UiText "  Verifying $($todo.Count) appliance(s), up to $limit at a time (reads only)" }
    $outs = @()
    try {
        $outs = @(Invoke-UagFleet -Rows @($todo) -Worker ${function:Invoke-UagVerifyRow} -Context $ctx -ThrottleLimit $limit -FunctionNames $fns)
    } finally {
        foreach ($k in @($vcSessions.Keys)) {
            $s = $vcSessions[$k]
            if ($s.Token) { Close-UagVCenterSession -VcHost $s.HostName -Port ([int]$s.Port) -Token $s.Token }
        }
    }
    $i = 0
    # The step names of the sub-headings in one column: the longest lead of the run.
    $script:UiLeadWidth = 0
    foreach ($t in @($todo)) { $ld = "[$($todo.Count)/$($todo.Count)] $($t.Name)"; if ($ld.Length -gt $script:UiLeadWidth) { $script:UiLeadWidth = $ld.Length } }
    foreach ($o in ($outs | Sort-Object { [array]::IndexOf(@($todo | ForEach-Object { $_.Name }), $_.Name) })) {
        $i++
        $row = $todo | Where-Object { $_.Name -eq $o.Name } | Select-Object -First 1
        Write-UiStepHead -Lead "[$i/$($todo.Count)] $($o.Name)" -Step 'verification' -Remark "($($o.Fqdn):$($o.Port))"
        foreach ($l in $o.Lines) { if ($l -like '*FAILED*') { Write-UiWarn "    $l" } elseif ($l -like '[[]warn]*' -or $l -like '[[]reported]*' -or $l -like '[[]not run]*') { Write-UiNote "    $l" } else { Write-UiText "    $l" } }
        $ok = ($o.Status -eq 'OK')
        $null = Write-UagState -RunDir $RunDir -Row $row -State $(if ($ok) { 'verified' } else { 'failed' }) -Step 'verify' -Result $(if ($ok) { 'ok' } else { 'failed' }) -Detail $o.Detail -Files $o.Files -Identity $o.Identity -ErrorText $(if ($ok) { '' } else { $o.Detail })
        foreach ($l in @($o.Log)) { Write-UagRunLog -RunDir $RunDir -Text "verify $($o.Name) $l" }
        Write-UagRunLog -RunDir $RunDir -Text "verify $($o.Name) $($o.Status) $(@($o.Checks | ForEach-Object { "$($_.Number)=$($_.Result)" }) -join ' ') $($o.Detail)"
        if (-not $ok) { Write-ErrorEntry -Message "verify $($o.Name): $($o.Detail)" -Stage 'verify' -Quiet }
        $results.Add((Add-UagRunRow -Row ([pscustomobject]@{ Name = $o.Name; Environment = $o.Environment; Fqdn = $o.Fqdn; Step = 'verify'; Result = $(if ($ok) { 'ok' } else { 'failed' }); DurationSec = $o.DurationSec; Files = $o.Files; Detail = $o.Detail; Timestamp = (Get-Date -Format 's') })))
    }
    return @($results)
}
