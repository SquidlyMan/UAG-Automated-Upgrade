
# =============================================================================
#  SECTION E (adapters) - the Certificate Manager's REST readers on the guard
#  The functions keep the Certificate Manager's names and signatures, so the
#  lifted blocks call them unchanged; the request itself goes through
#  Invoke-UagAuthRequest (section C: redirects refused, Content-Type checked,
#  one re-login on 401). The -Token parameter is accepted and ignored: the
#  session is $script:UagLiftedAuth, set by the worker before a lifted block
#  runs (one appliance per runspace, or per step on a serial run). Each
#  function names its source lines; tools/Compare-LiftedBlocks.ps1 checks the
#  citation and the parameter list against the reference copy.
# =============================================================================
# The side reads which failed for another reason than HTTP 404 (0.10.1): the readers below keep the Certificate
# Manager's contract ($null on a failure, so the lifted blocks run on), and
# note here every failure which does not mean 'not configured'. The backup
# (Save-UagApplianceBackup) starts the list empty and turns each entry into a
# counted warning naming the missing part; nothing else reads it.
$script:UagSideReadFailures = $null

function Register-UagSideReadFailure {
    # One failed side read: the REST path and the error text; an HTTP 404 is
    # not recorded (the appliance has nothing there).
    param([string]$Path, [string]$Message)
    if ($Message -match '^HTTP 404\b') { return }
    if ($null -eq $script:UagSideReadFailures) { $script:UagSideReadFailures = [System.Collections.Generic.List[string]]::new() }
    $m = ($Message -replace '\s+', ' ').Trim()
    if ($m.Length -gt 200) { $m = $m.Substring(0, 200) + '...' }
    $script:UagSideReadFailures.Add("GET /rest/${Path}: $m")
}

function Get-UagLiftedAuth {
    if ($null -eq $script:UagLiftedAuth) { throw 'No appliance session is active for the lifted readers ($script:UagLiftedAuth is unset).' }
    return $script:UagLiftedAuth
}

function Invoke-UagLiftedGet {
    # GET /rest/<Path> on the active session. Returns the guarded response
    # (StatusCode, ContentType, Content) or throws as Invoke-UagRequest does.
    param([Parameter(Mandatory)][string]$Path, [string]$Accept = 'application/json', [string]$ExpectContentType = 'application/json')
    $auth = Get-UagLiftedAuth
    return Invoke-UagAuthRequest -Auth $auth -Method GET -Uri "$($auth.BaseUri)/rest/$Path" -Accept $Accept -ExpectContentType $ExpectContentType -TimeoutSec $script:RequestTimeout
}

function ConvertFrom-UagLiftedJson {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    return ($Text | ConvertFrom-Json -Depth 100)
}

# The lead of the lines the adapted blocks print (0.11.5: a Deploy with -IntoService printed the lines of
# the browser login at the first column and the lines of the settle wait at
# two blanks, among the lines of its row at four and six). The blanks before
# the lines of the browser login (Get-UagJwtViaSamlCdp, and the notes on the
# profile and the browser it prints) and of the settle wait
# (Wait-UagQuiesceSettle). '' (the default): every line as the reference
# writes it, the lines of 0.11.4 byte for byte. The caller which knows where
# the lines stand sets it for its call only and puts the lead before it back
# in a finally: Get-UagSamlSession -LiftedLead for a browser login,
# Invoke-UagCutover -LiftedLead for the settle wait. No parallel worker
# reads it: the literal '' reaches each runspace with the other literal
# tables of the script (Get-UagFunctionText) and stays unused there, since
# no function of a worker list calls Get-UagLiftedLead or prints these lines.
$script:UagLiftedLead = ''

function Get-UagLiftedLead {
    # The blanks before one line of an adapted block (0.11.5). With no lead
    # set: -Own, the blanks the reference writes before this line. With a
    # lead: the lead takes the place of the column the reference starts its
    # lines at, and -Deeper blanks more stand before a line the reference
    # sets under the line before it ('  Session cookie auth confirmed' under
    # 'Admin page detected'). An empty line is printed as it is, with no
    # blanks. With no argument: the lead in effect, '' when none is set (the
    # callers read it so before they set their own). Never throws: where the
    # variable is not there (a script which loaded a few functions of this
    # one), the line is the reference's.
    param([string]$Own = '', [int]$Deeper = 0)
    $lead = ''
    try { $lead = [string]$script:UagLiftedLead } catch { $lead = '' }
    if (-not $lead) { return $Own }
    return $lead + (' ' * [math]::Max(0, $Deeper))
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1309-1316, adapted: the request goes through the guard
function Get-CertDetails {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token, [string] $TargetEntity)
    return (ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path "v1/config/certs/ssl/details/$TargetEntity").Content)
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1318-1325, adapted: the request goes through the guard
function Get-CertRaw {
    # GET /v1/config/certs/ssl/<entity> returns the public chain as a bare
    # string (Save-RawChain's note). The Content-Type is not pinned here: a
    # JSON body is parsed (a JSON string literal yields the text), any other
    # body is returned as text. NOT-YET-PROVEN.md lists the live shape as owed.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token, [string] $TargetEntity)
    $r = Invoke-UagLiftedGet -Path "v1/config/certs/ssl/$TargetEntity" -Accept 'application/json, text/plain, */*' -ExpectContentType ''
    if ($r.ContentType -match '(?i)json') {
        try { return (ConvertFrom-UagLiftedJson $r.Content) } catch { return $r.Content }
    }
    return $r.Content
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1783-1797, adapted: the request goes through the guard
function Get-UagAllSettings {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token)
    try { return (ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path 'v1/config/settings').Content) } catch { return $null }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1799-1817, adapted: the request goes through the guard
function Get-UagSystemSettings {
    # GET /rest/v1/config/system: the SystemSettings object on its own, with
    # the ssh* keys the aggregate omits. Best-effort; $null on any failure
    # (0.10.1: a failure other than HTTP 404 is noted for the backup).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token)
    try { return (ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path 'v1/config/system').Content) } catch { Register-UagSideReadFailure -Path 'v1/config/system' -Message $_.Exception.Message; return $null }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1819-1844, adapted: the request goes through the guard
function Get-UagAuthMethodSettings {
    # GET /rest/v1/config/authmethod/<method>; $null quietly on 404 (method
    # not configured), any other failure, or an empty body. 0.10.1: only a
    # 404 means 'not configured'; any other failure is noted for the backup
    # (Register-UagSideReadFailure), which reports it as a warning.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param(
        [string] $Token,
        [ValidateSet('certificate-auth', 'securid-auth', 'radius-auth')]
        [string] $Method
    )
    try {
        $r = ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path "v1/config/authmethod/$Method").Content
        if ($null -eq $r -or $r -is [string]) { return $null }
        return $r
    } catch {
        Register-UagSideReadFailure -Path "v1/config/authmethod/$Method" -Message $_.Exception.Message
        return $null
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 4573-4590, adapted: the request goes through the guard
function Invoke-UagJsonGet {
    # GET /rest/<Path>; the object, or $null when the reply is not a JSON
    # object (404, an empty 200, a refused redirect).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    # 0.10.1: a failure other than HTTP 404 is noted for the backup.
    param([string] $Token, [string] $Path)
    try {
        $r = ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path $Path).Content
        if ($null -eq $r -or $r -is [string] -or $r -is [System.ValueType]) { return $null }
        if (-not ($r.PSObject.Properties | Select-Object -First 1)) { return $null }
        return $r
    } catch { Register-UagSideReadFailure -Path $Path -Message $_.Exception.Message; return $null }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1538-1564, adapted: the request goes through the guard
function Invoke-UagXmlGet {
    # GET /rest/<Path> expecting a SAML metadata document. The document text,
    # or $null when the call fails, is refused as a redirect, or the body is
    # not SAML 2.0 metadata. Never throws. 0.10.1: a failed call other than
    # HTTP 404 is noted for the backup.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token, [string] $Path)
    try {
        $r = Invoke-UagLiftedGet -Path $Path -Accept 'application/xml, text/xml' -ExpectContentType ''
        $text = $r.Content.TrimStart([char]0xFEFF).Trim()
        if (-not $text.StartsWith('<')) { return $null }
        if ($text -notmatch 'urn:oasis:names:tc:SAML:2\.0:metadata') { return $null }
        return $text
    } catch { Register-UagSideReadFailure -Path $Path -Message $_.Exception.Message; return $null }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2694-2706, adapted: the request goes through the guard
function Get-UagQuiesceMode {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token)
    try { return (ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path 'v1/config/system').Content).quiesceMode } catch {
        # 0.11.6: why the read failed, kept for a caller which says it (Invoke-UagCutover); the answer stays $null.
        $script:UagQuiesceReadError = [string]$_.Exception.Message
        return $null
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2708-2724, adapted: the request goes through the guard
function Set-UagQuiesceMode {
    # GET the whole system object, change quiesceMode only, PUT the whole
    # object back: a partial PUT resets allowedHostHeaderValues and breaks
    # host-name access (as the Certificate Manager found). The cut-over uses
    # it, and the drain and the restore of an in-place cycle.
    [CmdletBinding(SupportsShouldProcess)]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token, [bool] $Enable)
    $auth = Get-UagLiftedAuth
    $sys  = ConvertFrom-UagLiftedJson (Invoke-UagLiftedGet -Path 'v1/config/system').Content
    $hash = [ordered]@{}
    $sys.PSObject.Properties | ForEach-Object { $hash[$_.Name] = $_.Value }
    $hash['quiesceMode'] = $Enable
    if ($PSCmdlet.ShouldProcess("$($auth.BaseUri)/rest/v1/config/system", "PUT quiesceMode=$($Enable.ToString().ToLower())")) {
        $null = Invoke-UagAuthRequest -Auth $auth -Method PUT -Uri "$($auth.BaseUri)/rest/v1/config/system" `
                    -Body ($hash | ConvertTo-Json -Depth 10) -ExpectContentType '' -TimeoutSec $script:RequestTimeout
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2771-2787, adapted: the request goes through the guard
function Get-UagStats {
    # /rest/v1/monitor/stats as the accessPointStatusAndStats element, or
    # $null (stats are best-effort in the Certificate Manager; section H
    # reads them through ConvertFrom-UagStats and fails the check itself).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Token', Justification = 'signature parity with the Certificate Manager')]
    param([string] $Token)
    try {
        $r = Invoke-UagLiftedGet -Path 'v1/monitor/stats' -Accept 'application/xml, text/xml, */*' -ExpectContentType ''
        return ([xml]$r.Content).accessPointStatusAndStats
    } catch {
        return $null
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 2736-2769, adapted: the status is read StrictMode-safe, the stats print-out is left out, the between-polls hook of a cycle block is called before each sleep, the lines stand at the lead of the caller (0.11.5)
function Wait-UagQuiesceSettle {
    # v1.08: the overall status lags the quiesce flag (the flag flips at once,
    # the status word can take up to five minutes to follow on 2609). Poll
    # until the flag reads back as requested AND overAllStatus/status shows
    # it (RUNNING after an un-quiesce, QUIESCE after a quiesce), up to the
    # window. Returns the last stats object (or $null); the caller reads the
    # status from it and treats the flag as the result when the window ran out.
    # 0.9.0: Invoke-UagBetweenPolls before each sleep, so a cycle block
    # collects an exited sibling child during the cut-over's settle poll
    # (this block is adapted, not
    # lifted verbatim, so the call is allowed here).
    # 0.11.5: each line stands at the lead of the caller
    # (Get-UagLiftedLead; Invoke-UagCutover -LiftedLead puts it where the
    # lines of the cut-over stand); with no lead at the reference's two
    # blanks. The words are the reference's.
    param([string] $Token, [bool] $Enable, [int] $TimeoutSeconds = 300, [int] $PollSeconds = 10)
    $want     = if ($Enable) { 'QUIESCE' } else { 'RUNNING' }
    # 0.11.22: the wait is counted in UTC, so a change to or from daylight saving time moves no limit.
    $deadline = (Get-Date).ToUniversalTime().AddSeconds($TimeoutSeconds)
    $started  = (Get-Date).ToUniversalTime()
    $stats    = $null; $qMode = $null; $status = $null
    # 0.11.5: the lead of the caller in place of the two blanks.
    Write-Host "$(Get-UagLiftedLead -Own '  ')Waiting for the appliance to settle ($want, up to ${TimeoutSeconds}s)..." -ForegroundColor DarkGray
    while ($true) {
        Invoke-UagBetweenPolls
        Start-Sleep -Seconds $PollSeconds
        $stats  = Get-UagStats       -Token $Token
        $qMode  = Get-UagQuiesceMode -Token $Token
        $status = [string](Get-UagProp (Get-UagProp $stats 'overAllStatus') 'status')
        if (-not $status) { $status = 'Unknown' }
        $el     = [int]((Get-Date).ToUniversalTime() - $started).TotalSeconds   # 0.11.22: UTC
        $flagOk = ($null -ne $qMode) -and ($qMode -eq $Enable)
        $stOk   = ($status -eq $want)
        if ($flagOk -and $stOk) {
            # 0.11.5: the lead of the caller in place of the two blanks.
            Write-Host "$(Get-UagLiftedLead -Own '  ')Settled after ${el}s: status $status, quiesce $(if ($qMode) { 'ENABLED' } else { 'disabled' })." `
                -ForegroundColor $(if ($Enable) { 'Yellow' } else { 'Green' })
            Write-Log 'INFO' "Quiesce change settled after ${el}s: status $status, quiesceMode $qMode"
            break
        }
        if ((Get-Date).ToUniversalTime() -ge $deadline) {   # 0.11.22: UTC
            # 0.11.5: the lead of the caller in place of the two blanks.
            Write-Host ("$(Get-UagLiftedLead -Own '  ')Not settled after ${el}s: status $status, quiesce " +
                        "$(if ($null -eq $qMode) { 'unknown' } elseif ($qMode) { 'ENABLED' } else { 'disabled' }). " +
                        "Re-run Get mode to re-check.") -ForegroundColor Yellow
            Write-Log 'WARN' "Quiesce change not settled after ${el}s: status $status, quiesceMode $qMode"
            break
        }
        # 0.11.5: the lead of the caller in place of the two blanks.
        Write-Host "$(Get-UagLiftedLead -Own '  ')[${el}s]  status $status, quiesce $(if ($null -eq $qMode) { 'unknown' } elseif ($qMode) { 'ENABLED' } else { 'disabled' })  (polling every ${PollSeconds}s)" `
            -ForegroundColor DarkGray
    }
    return $stats
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 1768-1778, adapted: the line is buffered for run.log
function Write-Log {
    # The lifted blocks log through the tool's Write-Log. Here every line is
    # buffered per appliance ($script:UagLiftedLog) and the mode function
    # writes it to run.log from the main thread (runspaces never share the
    # file).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'the Certificate Manager name, kept so the lifted blocks call it unchanged')]
    param(
        [string] $Level   = 'INFO',
        [string] $Message
    )
    if ($null -eq $script:UagLiftedLog) { $script:UagLiftedLog = [System.Collections.Generic.List[string]]::new() }
    $script:UagLiftedLog.Add("[$Level] $Message")
}

# ---- The browser login of AuthMode SAML, two blocks adapted for the browser of the run (0.10.4) ----
# The Certificate Manager opens a browser with a profile of its own for every
# login and ends it when the login is over. A run of this script signs in to
# many appliances, so the two functions below were taken out of the lifted
# region and adapted: the dispatcher asks the run for its browser, and the CDP
# login can leave its browser and its profile open for the next login. Every
# line not marked 0.10.4, 0.10.5, 0.11.5 or 0.11.22 is the reference's.
# 0.11.5: the lines the CDP login prints stand at the lead of the caller
# (Get-UagLiftedLead), the words unchanged; the dispatcher prints none.

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 5946-6024, adapted: the browser is the one the run resolved once (Resolve-UagSamlBrowser: a name or a path, Windows, macOS and Linux)
function Get-UagJwtViaSaml {
    $adminBase = "https://${UagHost}:${AdminPort}"
    $samlUrl   = "$adminBase/saml2/authenticate?registrationId=admin"

    # ── Step 1: Locate browser before any network calls ───────────────────────
    # 0.10.4: located once per run by Resolve-UagSamlBrowser (section D), which keeps the
    # reference's discovery for Windows and macOS (Resolve-BrowserByName, Find-ChromiumBrowser,
    # the Safari rules), adds Linux, the browsers named one by one and a path, and remembers
    # the answer, so a path typed at the reference's question is asked for once.
    # No program means Safari through safaridriver (the resolver throws when nothing is found).
    $choice        = Resolve-UagSamlBrowser -Browser $Browser
    $chromeBrowser = [string]$choice.Exe

    # ── Step 2: Verify SAML is enforced on this UAG ───────────────────────────
    $probeBody = @{ username = '_probe_'; password = '_probe_'; refreshTokenExpiryInHours = 1 } | ConvertTo-Json
    $probeArgs = @{
        Method             = 'Post'
        Uri                = "$baseUrl/v1/jwt/login"
        Body               = $probeBody
        ContentType        = 'application/json'
        MaximumRedirection = 0
        ErrorAction        = 'Stop'
    }
    if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
        $probeArgs['SkipCertificateCheck'] = $true
    }
    $samlEnforced = $false
    try {
        Invoke-RestMethod @probeArgs | Out-Null
    } catch {
        $sc = $null
        try { $sc = [int]$_.Exception.Response.StatusCode } catch { $null = $_ }
        if ($sc -eq 302 -or $_ -match '302|redirect|Found') {
            $samlEnforced = $true
        } elseif ($sc -in @(401, 403) -or $_ -match '401|403|Unauthorized') {
            # Local auth active; SAML not enforced — $samlEnforced stays $false
        } elseif ($_ -match 'No such host|Unable to connect|connection refused|timed.out|NameResolution|Could not resolve') {
            throw "Cannot connect to '${UagHost}' on port ${AdminPort}. Check the hostname and network connectivity."
        } else {
            # Unexpected response (e.g. 503 when UAG is in quiesce mode) —
            # assume SAML may still be enforced and let the browser flow confirm.
            $samlEnforced = $true
        }
    }
    if (-not $samlEnforced) {
        throw ("SAML authentication is not enabled on '${UagHost}'. " +
               "Use -AdminCredential with a local admin password instead.")
    }
    Write-Log 'INFO' "SAML enforced on ${UagHost} — opening browser for authentication"

    # ── Step 3: Authenticate ──────────────────────────────────────────────────
    if ($chromeBrowser) {
        Get-UagJwtViaSamlCdp -AdminBase $adminBase -SamlUrl $samlUrl -BrowserExe $chromeBrowser
    } else {
        Get-UagJwtViaSamlWebDriver -AdminBase $adminBase -SamlUrl $samlUrl `
            -DriverExe '/usr/bin/safaridriver' -BrowserName 'safari'
    }
}

# Source: Get-UAGServerCertificate.ps1 v1.09, lines 6166-6325, adapted: the browser profile of the run (0.10.4): its folder and its debug port come from the run, a browser already open on them takes the login as a new tab, and the browser and the folder stay for the next login; the lines stand at the lead of the caller (0.11.5)
function Get-UagJwtViaSamlCdp {
    param([string] $AdminBase, [string] $SamlUrl, [string] $BrowserExe)

    # Firefox uses WebDriver BiDi on the debug port, not Chrome CDP.
    # Route it to geckodriver instead; fail fast if geckodriver is not installed.
    if ($BrowserExe -match '[/\\][Ff]irefox(\.exe)?$') {
        $geckoDriver = Find-GeckoDriver
        if (-not $geckoDriver) {
            # 0.11.5: each line at the lead of the caller (Get-UagLiftedLead), and the two lines
            # the reference sets two blanks deeper stay two blanks deeper; the empty lines as they are.
            Write-Host ""
            Write-Host "$(Get-UagLiftedLead)Firefox requires geckodriver for SAML authentication." -ForegroundColor Red
            Write-Host "$(Get-UagLiftedLead)Firefox does not support Chrome DevTools Protocol (CDP);" -ForegroundColor Yellow
            Write-Host "$(Get-UagLiftedLead)geckodriver provides the WebDriver bridge needed." -ForegroundColor Yellow
            Write-Host ""
            Write-Host "$(Get-UagLiftedLead)Install geckodriver:" -ForegroundColor Cyan
            Write-Host "$(Get-UagLiftedLead -Own '  ' -Deeper 2)macOS   : brew install geckodriver" -ForegroundColor White
            Write-Host "$(Get-UagLiftedLead -Own '  ' -Deeper 2)Windows : https://github.com/mozilla/geckodriver/releases" -ForegroundColor White
            Write-Host ""
            Write-Host "$(Get-UagLiftedLead)Then re-run, or use -Browser Chrome or -Browser Edge instead." -ForegroundColor Yellow
            Write-Host ""
            throw "geckodriver not found — see installation instructions above."
        }
        return Get-UagJwtViaSamlWebDriver -AdminBase $AdminBase -SamlUrl $SamlUrl `
            -DriverExe $geckoDriver -BrowserName 'firefox'
    }

    $browser   = $BrowserExe
    # 0.10.4: the browser profile of the run (Get-UagSamlProfileForLogin, section D). With one,
    # the folder and the debug port are the run's, a browser already open on them takes this
    # login as a new tab, and neither the browser nor the folder is touched when the login is
    # over: the session at the identity provider lives on for the next login. Without one
    # (-FreshBrowserProfile) every line below does what the reference does.
    $shared     = Get-UagSamlProfileForLogin
    $debugPort  = if ($shared) { [int]$shared.Port } else { 19843 }
    $tmpDir     = if ($shared) { [string]$shared.Dir } else { Join-Path ([IO.Path]::GetTempPath()) "uag-cdp-$([Guid]::NewGuid().ToString('N').Substring(0, 8))" }
    $adminPage  = $null
    $openBefore = @()
    $keeperUp   = $false
    if ($shared) {
        $keeperUp = Test-UagSamlBrowserUp -Port $debugPort
        # 0.10.5: the tabs open before this login. None of them is closed by it, and none is taken
        # for its admin page (a tab of this appliance left open would pass for a finished login).
        if ($keeperUp) { $openBefore = @(Get-UagSamlOpenTabIds -Port $debugPort) }
    }

    $bArgs = [Collections.Generic.List[string]]::new()
    if ($SkipCertificateCheck) { $bArgs.Add('--ignore-certificate-errors') }
    $bArgs.AddRange([string[]]@(
        "--remote-debugging-port=$debugPort",
        $(if ($tmpDir -match '\s') { "--user-data-dir=`"$tmpDir`"" } else { "--user-data-dir=$tmpDir" }),
        '--no-first-run',
        '--no-default-browser-check',
        $SamlUrl
    ))
    # 0.10.4: the first window of the run's browser also opens the page of the run, which stays
    # open, so the window outlives the tab of each login.
    if ($shared -and -not $keeperUp -and [string]$shared.HomeUrl) { $bArgs.Insert($bArgs.Count - 1, [string]$shared.HomeUrl) }

    # 0.11.5: the two lines at the lead of the caller, two blanks under the line
    # which announced the sign-in; with no lead at the first column, as the reference has them.
    Write-Host ""
    Write-Host "$(Get-UagLiftedLead)Opening browser for SAML authentication..." -ForegroundColor Cyan
    Write-Host "$(Get-UagLiftedLead)Log in, then wait — the script continues automatically once detected." -ForegroundColor Yellow

    $brwOut = [IO.Path]::GetTempFileName()
    $brwErr = [IO.Path]::GetTempFileName()
    $proc = Start-Process -FilePath $browser -ArgumentList $bArgs -PassThru `
                          -RedirectStandardOutput $brwOut `
                          -RedirectStandardError  $brwErr
    # 0.10.4: the first start is the browser of the run; a later start only hands the address
    # over to it and ends.
    # 0.10.4: a live browser of the run is never replaced in the record by a
    # later start, which is only the hand-over and ends.
    if ($shared) { $shared.Used = $true }
    if ($shared -and -not $keeperUp) {
        $live = $false
        try { $live = [bool]($null -ne $shared.Proc -and -not $shared.Proc.HasExited) } catch { $live = $false }
        if (-not $live) { $shared.Proc = $proc }
    }
    try {
        $cdpBase = "http://127.0.0.1:$debugPort"
        # 0.11.22: both waits of this function are counted in UTC (daylight saving time moves no limit).
        # 0.11.22: 60 seconds in place of the 20 of the reference: the first start of a browser on
        # a busy or freshly started computer takes longer than 20.
        $deadline = (Get-Date).ToUniversalTime().AddSeconds(60)
        $ready = $false
        while ((Get-Date).ToUniversalTime() -lt $deadline) {
            # 0.10.4: -NoProxy, so no proxy of the environment sees a call to the debug port.
            try   { Invoke-RestMethod "$cdpBase/json/version" -NoProxy -ErrorAction Stop | Out-Null; $ready = $true; break }
            catch { Start-Sleep -Milliseconds 400 }
        }
        if (-not $ready) {
            # 0.10.4: a browser of the run whose debug port never opened (a managed
            # browser with remote debugging forbidden) is ended here, as the reference ends its
            # browser: left running, it would take the next start for itself and outlive the run.
            if ($shared) {
                try { $proc.Kill($true) } catch { $null = $_ }
                if ([object]::ReferenceEquals($shared.Proc, $proc)) { $shared.Proc = $null }
            }
            throw "Browser CDP did not start within 60 s. Is port $debugPort already in use?"
        }

        # 0.10.4: a browser already open should have taken the login as a new tab. Where the
        # second start did not hand it over, the tab is opened through the debug port.
        if ($shared -and $keeperUp) { Open-UagSamlLoginTab -Port $debugPort -Url $SamlUrl -Before $openBefore }

        $deadline  = (Get-Date).ToUniversalTime().AddMinutes(5)
        $adminPage = $null
        while ((Get-Date).ToUniversalTime() -lt $deadline) {
            Start-Sleep -Milliseconds 800
            try {
                $pages = Invoke-RestMethod "$cdpBase/json/list" -NoProxy -ErrorAction Stop
                $adminPage = $pages | Where-Object {
                    $_.type -eq 'page' -and
                    $_.id -notin $openBefore -and    # 0.10.5: only a tab this login opened
                    $_.url  -match [regex]::Escape($AdminBase) -and
                    $_.url  -notmatch 'saml|authenticate|/login|workspaceone|vmware|okta|microsoftonline|adfs'
                } | Select-Object -First 1
                if ($adminPage) { break }
            } catch { $null = $_ }
        }
        if (-not $adminPage) {
            throw ("SAML authentication was not completed within 5 minutes. " +
                   "Complete the login in the browser window before the timer expires.")
        }

        # 0.11.5: at the lead of the caller, as the two lines before it.
        Write-Host "$(Get-UagLiftedLead)Admin page detected. Verifying and extracting API token..." -ForegroundColor Green
        Start-Sleep -Seconds 2

        $script:_cdpId = 0
        $script:_cdpWs = [Net.WebSockets.ClientWebSocket]::new()
        # 0.10.4: no proxy for the channel the cookies come back on, and the result
        # of the await is not left on the output (it reached the caller as part of the token).
        $script:_cdpWs.Options.Proxy = $null
        $null = $script:_cdpWs.ConnectAsync(
            [Uri]$adminPage.webSocketDebuggerUrl,
            [Threading.CancellationToken]::None
        ).GetAwaiter().GetResult()

        try {
            Invoke-CdpMethod 'Runtime.enable' | Out-Null

            # A browser error page ("This site can't be reached") keeps the
            # admin URL in the tab list, which used to pass as a completed
            # login and then crash on the missing token value. Make sure a
            # real page is loaded before reading anything from it.
            $pageInfo = [string](Get-CdpValue (Invoke-CdpMethod 'Runtime.evaluate' @{
                expression    = 'location.href + " | " + document.title'
                returnByValue = $true
            }))
            if (-not $pageInfo.StartsWith('http')) {
                throw ("The browser could not load the UAG admin UI ($pageInfo). " +
                       "This computer cannot reach ${UagHost}:${AdminPort}: check macOS " +
                       "Local Network privacy for the terminal app, routing and DNS. " +
                       "'curl -sk -o /dev/null -w %{http_code} https://${UagHost}:${AdminPort}/favicon.ico' " +
                       "should print 302 or 200.")
            }
            Write-Log 'ACTION' "SAML authentication completed via browser (CDP)"

            $tok = [string](Get-CdpValue (Invoke-CdpMethod 'Runtime.evaluate' @{
                expression    = '(function(){var s=[localStorage,sessionStorage];for(var x of s){for(var i=0;i<x.length;i++){var v=x.getItem(x.key(i));if(typeof v==="string"&&v.startsWith("ey")&&v.length>50)return v;}}return null;})()'
                returnByValue = $true
            }))
            if ($tok -and $tok.StartsWith('ey')) { return $tok }

            $tok2 = [string](Get-CdpValue (Invoke-CdpMethod 'Runtime.evaluate' @{
                expression    = '(async function(){var x=(document.cookie.match(/(?:^|;\s*)XSRF-TOKEN=([^;]+)/)||[])[1]||"";var r=await fetch("/rest/v1/jwt/login",{method:"POST",credentials:"include",redirect:"manual",headers:{"Content-Type":"application/json","X-XSRF-TOKEN":x},body:JSON.stringify({refreshTokenExpiryInHours:3})});if(r.type==="opaqueredirect")return"__SAML_REDIRECT";if(!r.ok)return"__HTTP_"+r.status;var d=await r.json();return d.accessToken||"__NO_TOKEN:"+JSON.stringify(d);})()'
                awaitPromise  = $true
                returnByValue = $true
                timeout       = 15000
            }))
            if ($tok2 -and $tok2.StartsWith('ey')) { return $tok2 }

            Invoke-CdpMethod 'Network.enable' | Out-Null
            $probe = [string](Get-CdpValue (Invoke-CdpMethod 'Runtime.evaluate' @{
                expression    = '(async function(){var x=(document.cookie.match(/(?:^|;\s*)XSRF-TOKEN=([^;]+)/)||[])[1]||"";var r=await fetch("/rest/v1/config/certs/ssl/details/admin",{credentials:"include",headers:{"X-XSRF-TOKEN":x}});return String(r.status);})()'
                awaitPromise  = $true
                returnByValue = $true
                timeout       = 10000
            }))

            if ($probe -eq '200') {
                $cookiesResp = Invoke-CdpMethod 'Network.getCookies' @{ urls = @("https://${UagHost}:${AdminPort}") }
                $allCookies  = $cookiesResp.result.cookies
                $cookieHdr   = ($allCookies | ForEach-Object { "$($_.name)=$($_.value)" }) -join '; '
                $xsrfVal     = ($allCookies | Where-Object { $_.name -eq 'XSRF-TOKEN' } | Select-Object -First 1).value
                $script:_cookieAuthHdrs = @{ 'Cookie' = $cookieHdr; 'X-XSRF-TOKEN' = $xsrfVal }
                # 0.11.5: two blanks under the lead of the caller, as the reference sets it two
                # blanks under the line before it.
                Write-Host "$(Get-UagLiftedLead -Own '  ' -Deeper 2)Session cookie auth confirmed — proceeding without JWT." -ForegroundColor DarkCyan
                Write-Log 'ACTION' "Session cookie auth established (CDP/cookie method)"
                return ''
            }

            throw ("SAML auth succeeded but token extraction failed. " +
                   "jwt/login: '$tok2'  cookie-probe: '$probe'. " +
                   "As a fallback, enable local admin password auth on the UAG and use -AdminCredential.")
        } finally {
            try {
                # 0.10.4: the result of the await stays off the output (as at the connect above).
                $null = $script:_cdpWs.CloseAsync(
                    [Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done',
                    [Threading.CancellationToken]::None
                ).GetAwaiter().GetResult()
            } catch { $null = $_ }
            $script:_cdpWs.Dispose()
            $script:_cdpWs = $null
        }
    } finally {
        if ($shared) {
            # 0.10.4: the tabs of this login are closed and the page of the run stays, so the
            # window, the browser and its folder are there for the next login.
            # 0.10.5: -Before, so a tab open before this login is left alone.
            Close-UagSamlLoginTabs -Port $debugPort -HomeUrl ([string]$shared.HomeUrl) -Before $openBefore
            $shared.Logins = [int]$shared.Logins + 1
            # The output files of this start: deleted now where the system lets go of them, and
            # at the end of the run where the browser of the run still holds them (Windows).
            if ($null -ne $shared['Temp']) { $shared['Temp'].Add($brwOut); $shared['Temp'].Add($brwErr) }
        } else {
            try { $proc.Kill() } catch { $null = $_ }
            Start-Sleep -Milliseconds 500
            Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
        }
        Remove-Item -Force $brwOut, $brwErr -ErrorAction SilentlyContinue
    }
}

# The two names of the lifted IdP metadata repair blocks (sub-section R1 of
# the lifted region; Repair-UagIdpMetadata.ps1 v1.04, lines 120 and
# 121). $script:Marker is the text the lifted Get-DefaultSubject appends to
# the CN of a re-wrapped certificate. The name is generic, and it is kept as
# the tool has it: the function is lifted byte for byte and reads this very
# variable, so another name would mean a changed block (and drift in
# tools/Compare-LiftedBlocks.ps1). The issuer is handed to the lifted
# New-LeafWrappedCertificate as a parameter (by Repair-UagIdpMetadataText,
# section F2), so its variable carries the suite's own name; the value is
# the tool's.
$script:Marker = ' (re-wrapped CA:FALSE)'
$script:UagIdpRepairIssuerDn = 'CN=throwaway signer for re-wrapped IdP key'
