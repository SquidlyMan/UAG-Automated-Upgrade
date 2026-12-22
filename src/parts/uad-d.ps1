
# =============================================================================
#  SECTION D (authored) - SAML sessions on top of the lifted browser login:
#  one browser login per IdpGroup, the cookies tried on the group's other
#  appliances and one login per appliance when they are refused; the headers travel to the fleet workers as plain tables. A
#  login which fails marks its row only (0.7.1); the rest of the fleet runs.
# =============================================================================

function Register-UagCookieSecret {
    # A cookie value registered for the mask. The session cookie and the
    # XSRF token (a name holding 'session', 'token', 'xsrf', 'csrf' or
    # 'auth') at any length Register-Secret takes; every other cookie only
    # from 8 characters on: a short cookie of a browser session ('true',
    # 'en', a number) is a common word the mask would then blank out of
    # every line of the run (Register-Secret itself takes
    # 3 characters since 0.10.1).
    param([AllowNull()][AllowEmptyString()][string]$Name, [AllowNull()][AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return }
    if ($Value.Length -ge 8 -or [string]$Name -match '(?i)session|token|xsrf|csrf|auth') { Register-Secret $Value }
}

function ConvertTo-UagSamlHeaders {
    # The request headers of a browser session: every cookie of the admin
    # host as one Cookie header and the XSRF-TOKEN cookie as X-XSRF-TOKEN
    # (the Certificate Manager's rule, Get-UagJwtViaSamlCdp). Each cookie
    # value is registered as a secret. Throws without the XSRF cookie: the
    # appliance refuses state-changing calls without it.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Cookies)
    $xsrf = $Cookies | Where-Object { $_.name -eq 'XSRF-TOKEN' } | Select-Object -First 1
    if (-not $xsrf) { throw 'no XSRF-TOKEN cookie in the browser session; the login did not complete on the appliance' }
    foreach ($c in $Cookies) { Register-UagCookieSecret -Name ([string]$c.name) -Value ([string]$c.value) }
    $cookieHdr = (@($Cookies | ForEach-Object { "$($_.name)=$($_.value)" })) -join '; '
    return @{ 'Cookie' = $cookieHdr; 'X-XSRF-TOKEN' = [string]$xsrf.value }
}

# ---- The browser of a run (0.10.4): one profile for every sign-in, the choice of the browser, the
#      bell and the question after a sign-in nobody answered ----
#
# By default every browser login opens a browser on a new, empty profile and
# ends it: a run of four appliances asks four times for the password and the
# second factor. With the browser of a run (0.10.4; opt-in since 0.10.5) the
# first login starts one browser on one profile made for the run, and every
# later login opens in it as a new tab, so the session at the identity
# provider carries the later logins.
# Three modes ($script:UagSamlProfileMode, set by main):
#   Fresh the default since 0.10.5: a new profile per login, as before
#          0.10.4, its debug port open for the seconds of the login alone.
#          -FreshBrowserProfile names it.
#   Run    -SharedBrowserProfile: one browser for the run on a temporary
#          profile in a folder restricted to the current user, deleted at
#          the end of the run with its browser.
#   Kept   -BrowserProfileDir <folder>: one browser for the run on a folder
#          of the operator's, made for this script and kept between runs.
#          Never the profile folder of an installed browser, and never a
#          folder with files this script did not make.
# The profile is never the operator's own: it holds no bookmark, no saved
# password and no session of the browsers of the computer.
#
# Why the browser stays open between logins (proven on a loopback server with
# Chrome 153): a second start on the same folder hands its address over to the
# running browser as a new tab and ends, and the tab sees the session cookie
# of the first; a browser KILLED and started again on the same folder had lost
# the session cookie. So the session is safe in the running browser, and its
# debug port, on the loopback address alone, stays open for the run
# (SECURITY.md says what follows from it). The other half: a browser asked to
# end (Browser.close) writes its session cookies into the folder, and the next
# start on the folder had them again. So a kept folder would hold the sessions
# of the run at rest: since 0.10.5 the cookies of the appliances signed in to
# are deleted from it before the close (Clear-UagSamlApplianceCookies), and
# what the identity provider keeps stays. The customer pages say both.
# 0.11.16: Chrome 158 still writes every cookie into the folder at such a
# close, one with no expiry included, and drops a cookie with no expiry at the
# next start (Chrome 153 kept it). So only a persistent cookie of the identity
# provider carries a sign-in to the next run, while the file at rest holds the
# session cookies of the appliances until the next start unless they were
# deleted: the deletion still matters.
$script:UagSamlProfileMode = 'Fresh'   # 0.10.5: one browser for the whole run is opt-in (-SharedBrowserProfile, -BrowserProfileDir)
$script:UagSamlProfileGiven = ''
$script:UagSamlProfile = $null
$script:UagSamlProfileOff = ''
$script:UagSamlBrowserChoice = $null
$script:UagNoBell = $false
$script:UagBellSink = $null
$script:UagSignInAskLimit = 10
$script:UagSignInAnswerMinutes = 10   # 0.10.5: how long the question after a sign-in waits for its first key; 0 for no limit

function Get-UagFreeLoopbackPort {
    # A TCP port free on the loopback address at this moment, for the debug
    # port of the run's browser: a port of its own per run, so two runs on one
    # computer never talk to each other's browser.
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    try { $l.Start(); return [int]$l.LocalEndpoint.Port } finally { $l.Stop() }
}

function Get-UagBrowserDefaultDataDirs {
    # The folders in which the browsers of this computer keep the profiles of
    # the person signed in, by browser. -BrowserProfileDir never takes one of
    # them, nor a folder inside one.
    $list = [System.Collections.Generic.List[object]]::new()
    $add = { param([string]$name, [string]$path) if ($path) { $list.Add([pscustomobject]@{ Name = $name; Path = $path }) } }
    if ($IsWindows) {
        $local = [string]$env:LOCALAPPDATA; $roam = [string]$env:APPDATA
        if ($local) {
            foreach ($c in 'Chrome', 'Chrome Beta', 'Chrome Dev', 'Chrome SxS', 'Chrome for Testing') { & $add 'Google Chrome' (Join-Path $local "Google\$c\User Data") }
            foreach ($c in 'Edge', 'Edge Beta', 'Edge Dev', 'Edge SxS') { & $add 'Microsoft Edge' (Join-Path $local "Microsoft\$c\User Data") }
            & $add 'Chromium' (Join-Path $local 'Chromium\User Data')
            & $add 'Brave' (Join-Path $local 'BraveSoftware\Brave-Browser\User Data')
            & $add 'Vivaldi' (Join-Path $local 'Vivaldi\User Data')
        }
        if ($roam) { & $add 'Opera' (Join-Path $roam 'Opera Software'); & $add 'Mozilla Firefox' (Join-Path $roam 'Mozilla\Firefox') }
    } elseif ($IsMacOS) {
        $base = Join-Path $HOME 'Library/Application Support'
        foreach ($c in 'Chrome', 'Chrome Beta', 'Chrome Dev', 'Chrome Canary', 'Chrome for Testing') { & $add 'Google Chrome' (Join-Path $base "Google/$c") }
        foreach ($c in 'Microsoft Edge', 'Microsoft Edge Beta', 'Microsoft Edge Dev', 'Microsoft Edge Canary') { & $add 'Microsoft Edge' (Join-Path $base $c) }
        & $add 'Chromium' (Join-Path $base 'Chromium')
        & $add 'Brave' (Join-Path $base 'BraveSoftware/Brave-Browser')
        & $add 'Vivaldi' (Join-Path $base 'Vivaldi')
        & $add 'Opera' (Join-Path $base 'com.operasoftware.Opera')
        & $add 'Arc' (Join-Path $base 'Arc')
        & $add 'Mozilla Firefox' (Join-Path $base 'Firefox')
    } else {
        # Both homes of the settings: a browser started from another shell reads ~/.config even
        # when XDG_CONFIG_HOME is set in this one.
        $homes = [System.Collections.Generic.List[string]]::new()
        $homes.Add((Join-Path $HOME '.config'))
        if ($env:XDG_CONFIG_HOME -and ([string]$env:XDG_CONFIG_HOME).TrimEnd('/') -ne $homes[0]) { $homes.Add([string]$env:XDG_CONFIG_HOME) }
        foreach ($cfg in $homes) {
            foreach ($c in 'google-chrome', 'google-chrome-beta', 'google-chrome-unstable', 'google-chrome-for-testing') { & $add 'Google Chrome' (Join-Path $cfg $c) }
            foreach ($c in 'microsoft-edge', 'microsoft-edge-beta', 'microsoft-edge-dev') { & $add 'Microsoft Edge' (Join-Path $cfg $c) }
            & $add 'Chromium' (Join-Path $cfg 'chromium')
            & $add 'Brave' (Join-Path $cfg 'BraveSoftware')
            foreach ($c in 'vivaldi', 'vivaldi-snapshot') { & $add 'Vivaldi' (Join-Path $cfg $c) }
            foreach ($c in 'opera', 'opera-beta', 'opera-developer') { & $add 'Opera' (Join-Path $cfg $c) }
        }
        & $add 'Mozilla Firefox' (Join-Path $HOME '.mozilla')
        # Packaged browsers keep their profiles under their own folder of the home.
        foreach ($c in 'chromium', 'brave', 'firefox', 'opera') { & $add "a snap browser ($c)" (Join-Path $HOME "snap/$c") }
        & $add 'a flatpak application' (Join-Path $HOME '.var/app')
    }
    return @($list)
}

function Test-UagBrowserDefaultDataDir {
    # The name of the browser whose own profile folder -Path is, or lies in;
    # '' for any other folder. Names compare without regard to letter case on
    # Windows and macOS.
    # 0.10.4: both sides are compared as written AND with every
    # link on their way followed (Resolve-UagRealPath), so a symbolic link, a
    # junction or /proc/self/root does not lead around the list.
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyCollection()][object[]]$Known = @(Get-UagBrowserDefaultDataDirs))
    $sep = [IO.Path]::DirectorySeparatorChar
    $cmp = if ($IsLinux) { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }
    $trim = { param([string]$p) return $p.TrimEnd([char]'/', [char]'\') }
    $mine = @((& $trim ([IO.Path]::GetFullPath($Path))), (& $trim (Resolve-UagRealPath -Path $Path))) | Select-Object -Unique
    foreach ($k in $Known) {
        $roots = @((& $trim ([IO.Path]::GetFullPath([string]$k.Path))), (& $trim (Resolve-UagRealPath -Path ([string]$k.Path)))) | Select-Object -Unique
        foreach ($full in $mine) {
            foreach ($root in $roots) {
                if ($full.Equals($root, $cmp) -or $full.StartsWith($root + $sep, $cmp)) { return [string]$k.Name }
            }
        }
    }
    return ''
}

function Resolve-UagRealPath {
    # A path with every link on its way followed (a symbolic link, a
    # junction), as far as the path exists; the part not there yet stays as
    # written. A path which cannot be read comes back as it was written.
    param([Parameter(Mandatory)][string]$Path, [int]$Hops = 0)
    try {
        $full = [IO.Path]::GetFullPath($Path)
        if ($Hops -gt 40) { return $full }
        $root = [IO.Path]::GetPathRoot($full)
        $parts = @($full.Substring($root.Length).Split([char[]]@('/', '\'), [StringSplitOptions]::RemoveEmptyEntries))
        $cur = $root
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $next = [IO.Path]::Combine($cur, $parts[$i])
            if (-not ([IO.Directory]::Exists($next) -or [IO.File]::Exists($next))) {
                # A link whose target is gone still names where it leads.
                $dangling = $null
                try { $dangling = [IO.Directory]::ResolveLinkTarget($next, $false) } catch { $dangling = $null }
                if ($null -eq $dangling) { return [IO.Path]::Combine([string[]](@($cur) + @($parts[$i..($parts.Count - 1)]))) }
            }
            $target = $null
            try { $t = [IO.Directory]::ResolveLinkTarget($next, $true); if ($null -ne $t) { $target = [string]$t.FullName } } catch { $target = $null }
            if ($target) {
                $rest = if ($i + 1 -lt $parts.Count) { @($parts[($i + 1)..($parts.Count - 1)]) } else { @() }
                return (Resolve-UagRealPath -Path ([IO.Path]::Combine([string[]](@($target) + $rest))) -Hops ($Hops + 1))
            }
            $cur = $next
        }
        return $cur
    } catch { return $Path }
}

function Test-UagProfileFolderForeign {
    # $true when a folder already there holds files and was not made by this
    # script: it has no page of the run (uag-signin.html) in it. Such a
    # folder may be the profile a person browses with, under whatever name
    # and through whatever link, so no list is asked (0.10.4).
    # An empty folder, and one not there yet, are not foreign.
    param([Parameter(Mandatory)][string]$Path)
    try {
        if (-not [IO.Directory]::Exists($Path)) { return $false }
        if ([IO.File]::Exists((Join-Path $Path 'uag-signin.html'))) { return $false }
        foreach ($e in [IO.Directory]::EnumerateFileSystemEntries($Path)) { $null = $e; return $true }
        return $false
    } catch { return $true }
}

function Resolve-UagBrowserProfileDir {
    # -BrowserProfileDir judged before the run does anything: an absolute path
    # of a folder (made at the first sign-in when it is not there yet), never
    # the profile folder of an installed browser. Returns the full path;
    # throws with the reason.
    param([Parameter(Mandatory)][string]$Path)
    $text = $Path.Trim()
    if (-not $text) { throw '-BrowserProfileDir needs a folder.' }
    # The folder travels on the command line of the browser, and on a resume it comes back from the
    # manifest: a double quote or a control character in it could add an option of the browser.
    if ($text -match '["\x00-\x1f]') { throw '-BrowserProfileDir holds a double quote or a control character; name a plain folder.' }
    $full = Resolve-UagUserPath -Path $text
    # A last separator would end the quoted folder on the command line of the browser on Windows
    # (a backslash before the closing quote reads as a quote character there).
    $rootLen = ([string][IO.Path]::GetPathRoot($full)).Length
    if ($full.Length -gt $rootLen) { $full = $full.TrimEnd([char]'/', [char]'\'); if ($full.Length -lt $rootLen) { $full = [IO.Path]::GetPathRoot($full) } }
    if (Test-Path -LiteralPath $full -PathType Leaf) { throw "-BrowserProfileDir '$full' is a file; it names a folder kept for the sign-ins of this script." }
    $own = Test-UagBrowserDefaultDataDir -Path $full
    if (-not $own -and (Test-UagProfileFolderForeign -Path $full)) {
        throw ("-BrowserProfileDir '$full' holds files and was not made by this script (no uag-signin.html in it). The script never drives a folder a person's browser may use, " +
               "whatever its name: every cookie in it would be open to this run. Name a new folder, an empty one, or the folder an earlier run of this script made, for example " +
               "$(Join-Path (Join-Path $HOME 'UAG-Automation') 'browser-profile').")
    }
    if ($own) {
        throw ("-BrowserProfileDir '$full' is the profile folder of $own on this computer. The script never drives the profile a person browses with: " +
               "every cookie in it would be open to this run, and current Chrome refuses the debug port on its own profile folder. Name a folder of its own, for example " +
               "$(Join-Path (Join-Path $HOME 'UAG-Automation') 'browser-profile'); the first sign-in fills it.")
    }
    return $full
}

function Remove-UagStaleSamlProfile {
    # The temporary profiles of runs which ended without their finally (a
    # console closed, a computer restarted): every uag-saml-run-* folder under
    # the temporary folder untouched for -Hours is deleted. Best effort and
    # silent: a folder a browser still holds stays for the next run.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'temporary folders this script made, named for it, older than half a day')]
    param([int]$Hours = 12)
    try {
        $limit = (Get-Date).AddHours(-$Hours)
        foreach ($d in @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'uag-saml-run-*' -ErrorAction SilentlyContinue)) {
            if ($d.LastWriteTime -ge $limit) { continue }
            # A run longer than the limit still uses its folder: the browser of the folder answers on the port
            # the folder records (the time of a folder says nothing of the files a browser writes below it).
            $port = Get-UagSamlProfilePort -Dir $d.FullName
            if ($port -gt 0 -and (Test-UagSamlProfileBrowser -Port $port -Dir $d.FullName)) { continue }
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch { $null = $_ }
}

function Get-UagSamlProfilePort {
    # The debug port a profile folder records for its browser (the file
    # uag-signin.port, written when the profile is made), or 0.
    param([Parameter(Mandatory)][string]$Dir)
    try {
        $f = Join-Path $Dir 'uag-signin.port'
        if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return 0 }
        $n = 0
        if ([int]::TryParse(([IO.File]::ReadAllText($f)).Trim(), [ref]$n) -and $n -gt 1023 -and $n -lt 65536) { return $n }
    } catch { $null = $_ }
    return 0
}

function Test-UagSamlProfileBrowser {
    # $true when the browser answering on -Port shows the page of the run of
    # THIS profile folder (uag-signin.html inside -Dir): the browser of the
    # folder, still open. Another program on the port, or a browser of
    # another folder, is not it.
    param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][string]$Dir)
    if (-not (Test-UagSamlBrowserUp -Port $Port)) { return $false }
    $page = [uri]::new((Join-Path $Dir 'uag-signin.html')).AbsoluteUri
    return [bool](@(Get-UagSamlPages -Port $Port | Where-Object { [string](Get-UagProp $_ 'url') -eq $page }).Count -gt 0)
}

function New-UagSamlProfile {
    # The profile of the run's browser, made at the first sign-in: the folder
    # (mode Run: a new one under the temporary folder, restricted to the
    # current user before anything is written; mode Kept: the operator's
    # folder, made and restricted when it is not there yet), the debug port,
    # and the page of the run, a small local page which stays open so the
    # window outlives the tab of each login. Throws when no restricted folder
    # can be made: the caller then signs in with a profile per login.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'a folder for the sign-ins of a run the operator started')]
    param()
    $kept = ($script:UagSamlProfileMode -eq 'Kept')
    if ($kept) {
        $dir = [string]$script:UagSamlProfileGiven
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            if ($IsWindows) { $null = [IO.Directory]::CreateDirectory($dir) }
            else { $null = [IO.Directory]::CreateDirectory($dir, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute') }
            $w = Protect-RunFolder -Path $dir
            # 0.11.5: with the lines of the login it belongs to (Get-UagLiftedLead).
            if ($w) { Write-UiNote "$(Get-UagLiftedLead -Own '  ')[warn] the browser profile folder is not restricted to the current user: $w" }
        }
    } else {
        Remove-UagStaleSamlProfile
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('uag-saml-run-' + [guid]::NewGuid().ToString('n'))
        if ($IsWindows) { $null = [IO.Directory]::CreateDirectory($dir) }
        else { $null = [IO.Directory]::CreateDirectory($dir, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute') }
        $w = Protect-RunFolder -Path $dir
        if ($w) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
            throw "no folder restricted to the current user for the browser profile of the run: $w"
        }
    }
    $page = Join-Path $dir 'uag-signin.html'
    $end = if ($kept) { 'The script closes this window at the end of the run and keeps the folder of this profile for the next run.' }
           else { 'The script closes this window at the end of the run and deletes this profile.' }
    $html = @(
        '<!doctype html><meta charset="utf-8"><title>UAG-Automated-Deploy: the sign-in browser of this run</title>'
        '<body style="font-family:sans-serif;margin:3em;max-width:42em;line-height:1.5">'
        '<h2>UAG-Automated-Deploy</h2>'
        '<p>This browser window belongs to a run of UAG-Automated-Deploy.ps1.</p>'
        '<p><b>Leave it open.</b> Each sign-in of the run opens here as a new tab and closes by itself. ' + $end + '</p>'
        '<p>Its profile is separate from the browsers of this computer: no bookmark, no saved password and no session of theirs is in it.</p>'
        '</body>'
    ) -join "`n"
    [IO.File]::WriteAllText($page, $html, [Text.UTF8Encoding]::new($false))
    # The port: a free one, recorded in the folder. A kept folder whose browser is still open (a run
    # which ended without its finally left it) keeps the port of this browser: a new start on the
    # folder would only hand its address over to it, and a browser can take a debug port at its
    # start alone.
    $port = 0
    if ($kept) {
        $was = Get-UagSamlProfilePort -Dir $dir
        if ($was -gt 0 -and (Test-UagSamlProfileBrowser -Port $was -Dir $dir)) { $port = $was }
    }
    if ($port -le 0) { $port = Get-UagFreeLoopbackPort }
    [IO.File]::WriteAllText((Join-Path $dir 'uag-signin.port'), [string]$port, [Text.UTF8Encoding]::new($false))
    return @{ Mode = [string]$script:UagSamlProfileMode; Kept = [bool]$kept; Dir = $dir; Port = $port
              HomeUrl = [uri]::new($page).AbsoluteUri; Proc = $null; Logins = 0; Used = $false
              Temp = [System.Collections.Generic.List[string]]::new(); Hosts = [System.Collections.Generic.List[string]]::new() }
}

function Get-UagSamlProfileForLogin {
    # The profile of the run's browser for a login about to start (the adapted
    # Get-UagJwtViaSamlCdp asks here), made at the first call; $null with
    # -FreshBrowserProfile, and for the rest of a run in which no restricted
    # folder could be made (one warning, then a profile per login as before).
    # 0.11.5: the lines stand with the lines of the login they
    # belong to, at the lead of its caller (Get-UagLiftedLead); with no lead
    # at two blanks, as before.
    if ($script:UagSamlProfileMode -eq 'Fresh' -or $script:UagSamlProfileOff) { return $null }
    if ($null -ne $script:UagSamlProfile) {
        # The folder of the run is gone and its browser with it (deleted by hand, or swept by another
        # run while the window was closed): a browser started on the name would make a folder of its
        # own, not restricted by this script and without the page of the run. A new profile is made.
        $had = $script:UagSamlProfile
        if ((Test-Path -LiteralPath (Join-Path ([string]$had.Dir) 'uag-signin.html') -PathType Leaf) -or (Test-UagSamlBrowserUp -Port ([int]$had.Port))) { return $had }
        Write-UiNote "$(Get-UagLiftedLead -Own '  ')[note] the profile folder of the browser of this run is gone; a new one is made, and the next sign-in asks for the password again"
        $script:UagSamlProfile = $null
    }
    try {
        $script:UagSamlProfile = New-UagSamlProfile
        $st = $script:UagSamlProfile
        if ($st.Kept) { Write-UiText "$(Get-UagLiftedLead -Own '  ')Browser of this run: one window for every sign-in, on the profile folder $($st.Dir) (kept after the run). Leave the window open; the script closes it at the end." }
        else { Write-UiText "$(Get-UagLiftedLead -Own '  ')Browser of this run: one window for every sign-in, on a temporary profile of its own (never a profile of this computer). Leave the window open; the script closes it and deletes the profile at the end." }
    } catch {
        $script:UagSamlProfileOff = [string]$_.Exception.Message
        Write-UiNote "$(Get-UagLiftedLead -Own '  ')[warn] no browser profile for the whole run ($(Protect-Text $script:UagSamlProfileOff)); every sign-in opens a browser of its own, as without -SharedBrowserProfile"
        return $null
    }
    return $script:UagSamlProfile
}

function Test-UagSamlBrowserUp {
    # $true when a browser answers on the debug port of the run.
    param([Parameter(Mandatory)][int]$Port)
    # 0.10.4: the answer must be the one of a browser's debug port (its name and
    # its WebSocket address), so another program listening on the port does not pass for the
    # browser; and no proxy of the environment sees a call to the loopback address.
    try {
        $v = Invoke-RestMethod "http://127.0.0.1:$Port/json/version" -TimeoutSec 2 -NoProxy -ErrorAction Stop
        return [bool]($null -ne $v -and [string](Get-UagProp $v 'Browser') -and [string](Get-UagProp $v 'webSocketDebuggerUrl'))
    } catch { return $false }
}

function Get-UagSamlPages {
    # The tabs of the run's browser (the targets of type page), or none when
    # the browser does not answer.
    param([Parameter(Mandatory)][int]$Port)
    # Invoke-RestMethod hands a JSON list over as ONE object: it is taken into a variable first,
    # so the pipeline below sees its items (found by the test with a real browser).
    try {
        $list = Invoke-RestMethod "http://127.0.0.1:$Port/json/list" -TimeoutSec 5 -NoProxy -ErrorAction Stop
        return @($list | Where-Object { $null -ne $_ -and [string](Get-UagProp $_ 'type') -eq 'page' })
    } catch { return @() }
}

function Close-UagSamlTab {
    # One tab of the run's browser closed through its debug port. Best effort.
    param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][string]$Id)
    try { $null = Invoke-RestMethod "http://127.0.0.1:$Port/json/close/$Id" -TimeoutSec 5 -NoProxy -ErrorAction Stop } catch { $null = $_ }
}

function Get-UagSamlOpenTabIds {
    # The ids of the tabs open in the run's browser right now. Asked before a
    # login: a tab open before it is not the script's (0.10.5: a tab the
    # operator opened in this window is left alone), so the login neither
    # closes it nor takes it for its own admin page.
    param([Parameter(Mandatory)][int]$Port)
    return @(Get-UagSamlPages -Port $Port | ForEach-Object { [string](Get-UagProp $_ 'id') } | Where-Object { $_ })
}

function Open-UagSamlLoginTab {
    # After a start on a browser already open: the login should be there as a
    # new tab within a few seconds (the second start hands its address over).
    # Where no new tab shows, it is opened through the debug port. Never
    # throws: a login which cannot be opened ends in the wait of the caller.
    param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][string]$Url, [AllowEmptyCollection()][string[]]$Before = @(), [int]$WaitSeconds = 5)
    $deadline = (Get-Date).ToUniversalTime().AddSeconds($WaitSeconds)
    while ((Get-Date).ToUniversalTime() -lt $deadline) {
        if (@(Get-UagSamlPages -Port $Port | Where-Object { [string](Get-UagProp $_ 'id') -notin $Before }).Count -gt 0) { return }
        Start-Sleep -Milliseconds 400
    }
    try { $null = Invoke-RestMethod -Method Put "http://127.0.0.1:$Port/json/new?$([uri]::EscapeDataString($Url))" -TimeoutSec 5 -NoProxy -ErrorAction Stop } catch { $null = $_ }
}

function Close-UagSamlLoginTabs {
    # After a login, finished or not: the tabs THIS login opened are closed
    # (every tab not open before it, -Before), so no admin interface and no
    # half-typed login of the script stays open. The page of the run stays,
    # and is opened again first when somebody closed it: the window is never
    # closed by this (a browser whose last window closes ends, and its
    # session with it). 0.10.5: a tab open before the login is left alone,
    # whoever opened it.
    param([Parameter(Mandatory)][int]$Port, [string]$HomeUrl = '', [AllowEmptyCollection()][string[]]$Before = @())
    try {
        $pages = @(Get-UagSamlPages -Port $Port)
        if ($pages.Count -eq 0) { return }
        $isHome = { param($p) $u = [string](Get-UagProp $p 'url'); return [bool]($HomeUrl -and ($u -eq $HomeUrl -or $u.EndsWith('/uag-signin.html', [StringComparison]::OrdinalIgnoreCase))) }
        $homeTab = $pages | Where-Object { & $isHome $_ } | Select-Object -First 1
        if (-not $homeTab) {
            if (-not $HomeUrl) { return }
            $null = Invoke-RestMethod -Method Put "http://127.0.0.1:$Port/json/new?$([uri]::EscapeDataString($HomeUrl))" -TimeoutSec 5 -NoProxy -ErrorAction Stop
        }
        $kept = $false
        foreach ($p in $pages) {
            $id = [string](Get-UagProp $p 'id')
            if (-not $kept -and (& $isHome $p)) { $kept = $true; continue }
            if ($id -in $Before) { continue }
            Close-UagSamlTab -Port $Port -Id $id
        }
    } catch { $null = $_ }
}

function Send-UagBrowserClose {
    # Asks the run's browser to end by itself (Browser.close on its debug
    # port), so it writes its files before the folder is deleted or kept.
    # 0.10.4: NOTHING may reach the output here. The result of
    # an await written to the output of a run being stopped (Ctrl+C) ends
    # the finally of main at this very line: the browser stayed open and the
    # records of the run were not written. Every call is assigned to $null.
    param([Parameter(Mandatory)][int]$Port)
    $ws = $null; $cts = $null
    try {
        $v = Invoke-RestMethod "http://127.0.0.1:$Port/json/version" -TimeoutSec 3 -NoProxy -ErrorAction Stop
        $cts = [Threading.CancellationTokenSource]::new(5000)
        $ws = [Net.WebSockets.ClientWebSocket]::new()
        $ws.Options.Proxy = $null
        $null = $ws.ConnectAsync([uri][string]$v.webSocketDebuggerUrl, $cts.Token).GetAwaiter().GetResult()
        $bytes = [Text.Encoding]::UTF8.GetBytes('{"id":1,"method":"Browser.close"}')
        $null = $ws.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()
    } catch { $null = $_ }
    finally {
        if ($ws) { try { $ws.Dispose() } catch { $null = $_ } }
        if ($cts) { try { $cts.Dispose() } catch { $null = $_ } }
    }
}

function Invoke-UagCdpCall {
    # One call on a debug-port WebSocket with a time limit (the token): the
    # message is sent, and answers are read until the one with this id.
    # Returns the answer, or $null. Nothing reaches the output but the
    # answer: this runs in the finally of main.
    param([Parameter(Mandatory)]$Socket, [Parameter(Mandatory)][int]$Id, [Parameter(Mandatory)][string]$Method, [hashtable]$Params = @{}, [Parameter(Mandatory)]$Token)
    $bytes = [Text.Encoding]::UTF8.GetBytes((@{ id = $Id; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 5))
    $null = $Socket.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $Token).GetAwaiter().GetResult()
    $buf = [byte[]]::new(65536)
    while ($true) {
        $ms = [IO.MemoryStream]::new()
        try {
            do {
                $r = $Socket.ReceiveAsync([ArraySegment[byte]]::new($buf), $Token).GetAwaiter().GetResult()
                if ($r.Count -gt 0) { $ms.Write($buf, 0, $r.Count) }
            } while (-not $r.EndOfMessage)
            $msg = $null
            try { $msg = [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json -ErrorAction Stop } catch { $msg = $null }
        } finally { $ms.Dispose() }
        if ($null -ne $msg -and $msg.PSObject.Properties['id'] -and [int]$msg.id -eq $Id) { return $msg }
    }
}

function Clear-UagSamlApplianceCookies {
    # Before the browser of a KEPT folder is closed (0.10.5): the cookies of
    # the appliances this run signed in to, their admin sessions and XSRF
    # tokens, are deleted from the browser, so the folder at rest holds what
    # the identity provider keeps and nothing of an appliance. The next run
    # never needs them: every sign-in to an appliance makes a session of its
    # own. Through the WebSocket of one tab (Network.getAllCookies,
    # Network.deleteCookies), 8 seconds at most. Best effort, never throws.
    # Returns Deleted (a count) and Left (the domains of the cookies still
    # there).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'cookies of the sign-in browser this run started')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'every cookie of the appliances goes')]
    param([Parameter(Mandatory)][int]$Port, [AllowEmptyCollection()][string[]]$Hosts = @())
    $deleted = 0; $left = [System.Collections.Generic.List[string]]::new()
    $names = @($Hosts | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim('[', ']').ToLowerInvariant() } | Select-Object -Unique)
    $ws = $null; $cts = $null
    try {
        $page = @(Get-UagSamlPages -Port $Port) | Select-Object -First 1
        $url = if ($null -ne $page) { [string](Get-UagProp $page 'webSocketDebuggerUrl') } else { '' }
        if ($url) {
            $cts = [Threading.CancellationTokenSource]::new(8000)
            $ws = [Net.WebSockets.ClientWebSocket]::new()
            $ws.Options.Proxy = $null
            $null = $ws.ConnectAsync([uri]$url, $cts.Token).GetAwaiter().GetResult()
            $all = Invoke-UagCdpCall -Socket $ws -Id 1 -Method 'Network.getAllCookies' -Token $cts.Token
            $id = 1
            foreach ($c in @(Get-UagProp (Get-UagProp $all 'result') 'cookies')) {
                if ($null -eq $c) { continue }
                $domain = [string](Get-UagProp $c 'domain')
                $bare = $domain.TrimStart('.').Trim('[', ']').ToLowerInvariant()
                if ($names.Count -gt 0 -and $bare -in $names) {
                    $id++
                    $null = Invoke-UagCdpCall -Socket $ws -Id $id -Method 'Network.deleteCookies' -Token $cts.Token -Params @{ name = [string](Get-UagProp $c 'name'); domain = $domain; path = [string](Get-UagProp $c 'path') }
                    $deleted++
                } elseif ($bare -and $bare -notin $left) { $left.Add($bare) }
            }
        }
    } catch { $null = $_ }
    finally {
        if ($ws) { try { $ws.Dispose() } catch { $null = $_ } }
        if ($cts) { try { $cts.Dispose() } catch { $null = $_ } }
    }
    return [pscustomobject]@{ Deleted = [int]$deleted; Left = @($left) }
}

function Close-UagSamlProfile {
    # The end of the run's browser (the finally of main, so also after an
    # error and after Ctrl+C): the browser is asked to end, waited for, and
    # stopped when it does not; the temporary profile is deleted, a kept one
    # stays. Never throws. A folder which cannot be deleted is named in one
    # warning, since it holds the sign-in session of the run.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'ends the browser and the temporary profile this run made')]
    param([switch]$Quiet)
    $st = $script:UagSamlProfile
    $script:UagSamlProfile = $null
    if ($null -eq $st) { return }
    try {
        $port = [int]$st.Port
        $cleared = 0
        if (Test-UagSamlBrowserUp -Port $port) {
            # A kept folder: the cookies of the appliances leave it before the browser writes its files.
            if ($st.Kept) { try { $cleared = [int](Clear-UagSamlApplianceCookies -Port $port -Hosts @($st['Hosts'])).Deleted } catch { $cleared = 0 } }
            $null = Send-UagBrowserClose -Port $port
            for ($i = 0; $i -lt 20 -and (Test-UagSamlBrowserUp -Port $port); $i++) { Start-Sleep -Milliseconds 400 }
        }
        $p = $st.Proc
        if ($null -ne $p) {
            try { if (-not $p.HasExited -and -not $p.WaitForExit(3000)) { $p.Kill($true) } } catch { $null = $_ }
        }
        # The files the first start of the browser wrote its output to (held by it until now on Windows).
        foreach ($f in @($st['Temp'])) { if ($f) { Remove-Item -LiteralPath ([string]$f) -Force -ErrorAction SilentlyContinue } }
        # 0.10.4: the closing line says what happened. A browser still answering on
        # the port was not closed, and its folder is not deleted under it.
        if (Test-UagSamlBrowserUp -Port $port) {
            Write-UiNote "  [warn] the browser of this run still answers on its local port after it was asked to end; close its window by hand. Its profile folder is left in place: $($st.Dir)"
            return
        }
        $used = [bool]$st.Used
        if ($st.Kept) {
            if ($used -and -not $Quiet) {
                $what = if ($cleared -gt 0) { ". The cookies of the appliances signed in to were deleted from it ($cleared); what the identity provider keeps stays." } else { '' }
                Write-UiText "  Browser of this run closed; its profile folder is kept: $($st.Dir)$what"
            }
            return
        }
        $gone = $false
        for ($i = 0; $i -lt 6 -and -not $gone; $i++) {
            try { if (Test-Path -LiteralPath $st.Dir) { Remove-Item -LiteralPath $st.Dir -Recurse -Force -ErrorAction Stop }; $gone = $true }
            catch { Start-Sleep -Milliseconds 500 }
        }
        if ($gone) { if ($used -and -not $Quiet) { Write-UiText '  Browser of this run closed; its temporary profile is deleted.' } }
        else { Write-UiNote "  [warn] the temporary browser profile of this run could not be deleted: $($st.Dir). Delete the folder by hand: it holds the sign-in session of the run." }
    } catch { try { Write-UiNote "  [warn] the browser of this run could not be closed cleanly ($(Protect-Text $_.Exception.Message)); its profile folder: $($st.Dir)" } catch { $null = $_ } }
}

# The browsers -Browser names, with the name the reference's discovery
# (Resolve-BrowserByName) knows them by. Names compare without regard to case.
$script:UagBrowserNames = [ordered]@{
    chrome = 'Chrome'; edge = 'Edge'; firefox = 'Firefox'; chromium = 'Chromium'; safari = 'Safari'
    brave = 'Brave'; vivaldi = 'Vivaldi'; opera = 'Opera'; arc = 'Arc'
}

function Test-UagBrowserPathText {
    # $true when a -Browser value is a path, not a name: it holds a path
    # separator, or ends in .exe or .app.
    param([string]$Text)
    return [bool]($Text -and ($Text.Contains('/') -or $Text.Contains('\') -or $Text -match '(?i)\.(exe|app)$'))
}

function Resolve-UagBrowserArgument {
    # -Browser judged before the run does anything: '' (the first browser
    # found), one of the names of $script:UagBrowserNames in its canonical
    # spelling, or a path as given. Throws for anything else, naming the
    # names. The path is looked at when the first sign-in needs it.
    param([string]$Browser)
    $t = ([string]$Browser).Trim().Trim('"', "'")
    if (-not $t) { return '' }
    if (Test-UagBrowserPathText -Text $t) { return $t }
    $k = $t.ToLowerInvariant()
    if ($script:UagBrowserNames.Contains($k)) { return [string]$script:UagBrowserNames[$k] }
    throw "-Browser '$t' is not a browser this script knows. Names: $(@($script:UagBrowserNames.Values) -join ', '); or the path of the browser's program."
}

function Find-UagBrowserProgram {
    # The program of one browser by its usual places, or '' when it is not
    # there. For the browsers and the platform the reference's discovery does
    # not cover: Brave, Vivaldi, Opera and Arc by name, and every browser on
    # Linux (looked for on the PATH, then in the usual folders).
    param([Parameter(Mandatory)][string]$Name)
    $places = @()
    $commands = @()
    if ($IsWindows) {
        $pf = [string]$env:ProgramFiles; $pf86 = [string]${env:ProgramFiles(x86)}; $local = [string]$env:LOCALAPPDATA
        $places = switch ($Name) {
            'Brave'   { @("$pf\BraveSoftware\Brave-Browser\Application\brave.exe", "$pf86\BraveSoftware\Brave-Browser\Application\brave.exe", "$local\BraveSoftware\Brave-Browser\Application\brave.exe") }
            'Vivaldi' { @("$pf\Vivaldi\Application\vivaldi.exe", "$local\Vivaldi\Application\vivaldi.exe") }
            'Opera'   { @("$pf\Opera\opera.exe", "$local\Programs\Opera\opera.exe") }
            default   { @() }
        }
    } elseif ($IsMacOS) {
        $app = switch ($Name) { 'Brave' { 'Brave Browser' } 'Vivaldi' { 'Vivaldi' } 'Opera' { 'Opera' } 'Arc' { 'Arc' } default { '' } }
        if ($app) { $places = @("/Applications/$app.app/Contents/MacOS/$app", "$HOME/Applications/$app.app/Contents/MacOS/$app") }
    } else {
        $commands = switch ($Name) {
            'Chrome'   { @('google-chrome', 'google-chrome-stable') }
            'Edge'     { @('microsoft-edge', 'microsoft-edge-stable') }
            'Chromium' { @('chromium', 'chromium-browser') }
            'Brave'    { @('brave-browser', 'brave') }
            'Vivaldi'  { @('vivaldi', 'vivaldi-stable') }
            'Opera'    { @('opera') }
            'Firefox'  { @('firefox') }
            default    { @() }
        }
        $places = @(foreach ($c in $commands) { "/usr/bin/$c"; "/usr/local/bin/$c"; "/snap/bin/$c"; "/opt/google/chrome/$c" })
    }
    foreach ($c in $commands) {
        $cmd = Get-Command -Name $c -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source -PathType Leaf)) { return [string]$cmd.Source }
    }
    foreach ($f in $places) { if ($f -and (Test-Path -LiteralPath $f -PathType Leaf)) { return [string]$f } }
    return ''
}

function Resolve-UagSamlBrowser {
    # The browser of the run's sign-ins, found once per run (the adapted
    # dispatcher Get-UagJwtViaSaml asks here before every login). Returns Exe
    # (the program of a browser driven through its debug port, or through
    # geckodriver for Firefox) and Safari ($true: Safari through safaridriver,
    # macOS only).
    #   -Browser a path   the program itself; on macOS a .app is opened for
    #                     its program, as the reference does for a typed path.
    #   -Browser a name   Chrome, Edge, Firefox, Chromium and Safari through
    #                     the reference's discovery on Windows and macOS
    #                     (Resolve-BrowserByName, the Safari rules of the
    #                     dispatcher); Brave, Vivaldi, Opera and Arc, and
    #                     every name on Linux, through Find-UagBrowserProgram.
    #   no -Browser       the first found: the reference's order on Windows
    #                     and macOS (Find-ChromiumBrowser: Chrome, Edge,
    #                     Firefox, Chromium, then its question for a path;
    #                     Safari where nothing else is, macOS); on Linux
    #                     Chrome, Edge, Chromium, Brave, Vivaldi, Opera, then
    #                     Firefox, which needs geckodriver.
    # Throws with the way out when nothing is found.
    param([string]$Browser)
    if ($null -ne $script:UagSamlBrowserChoice -and [string]$script:UagSamlBrowserChoice.For -eq [string]$Browser) { return $script:UagSamlBrowserChoice }
    $exe = ''; $safari = $false
    $name = [string]$Browser
    if (Test-UagBrowserPathText -Text $name) {
        $path = Resolve-UagUserPath -Path $name
        if ($IsMacOS -and $path.TrimEnd('/').EndsWith('.app', [StringComparison]::OrdinalIgnoreCase)) {
            $bundle = $path.TrimEnd('/')
            $inner = Join-Path $bundle "Contents/MacOS/$([IO.Path]::GetFileNameWithoutExtension($bundle))"
            if (-not (Test-Path -LiteralPath $inner -PathType Leaf)) {
                $inner = [string](Get-ChildItem -LiteralPath (Join-Path $bundle 'Contents/MacOS') -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch 'Helper' -and $_.Length -gt 0 } | Sort-Object Length -Descending | Select-Object -First 1 -ExpandProperty FullName)
            }
            $path = $inner
        }
        if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "-Browser: no browser program at '$name'. Give the program itself (chrome.exe, msedge.exe, the file inside a .app), or a name: $(@($script:UagBrowserNames.Values) -join ', ')." }
        $exe = $path
    } elseif ($name -eq 'Safari') {
        if (-not $IsMacOS) { throw 'Safari is only available on macOS. Use Chrome, Edge, Firefox or Chromium on Windows and Linux.' }
        if (-not (Test-Path -LiteralPath '/usr/bin/safaridriver' -PathType Leaf)) { throw 'safaridriver not found. Ensure Safari is installed on this Mac.' }
        Write-Warning 'Safari has known reliability issues with SAML authentication on macOS 26+. If it hangs, authenticate in Safari, then switch to Terminal and press ENTER. Chrome or Edge is strongly recommended for SAML.'
        $safari = $true
    } elseif ($name) {
        if ($IsLinux -or $name -in @('Brave', 'Vivaldi', 'Opera', 'Arc')) {
            $exe = Find-UagBrowserProgram -Name $name
            if (-not $exe) { throw "$name was not found on this computer. Install it, give its program as a path (-Browser <path>), or omit -Browser to take the first browser found." }
        } else { $exe = [string](Resolve-BrowserByName -Name $name) }
    } elseif ($IsLinux) {
        foreach ($n in 'Chrome', 'Edge', 'Chromium', 'Brave', 'Vivaldi', 'Opera', 'Firefox') { $exe = Find-UagBrowserProgram -Name $n; if ($exe) { break } }
        if (-not $exe) { throw 'No supported browser found for the SAML sign-in. Install Google Chrome, Microsoft Edge or Chromium, or give the program of a browser as a path (-Browser <path>).' }
    } else {
        $exe = try { [string](Find-ChromiumBrowser) } catch { '' }
        $safari = (-not $exe) -and $IsMacOS -and (Test-Path -LiteralPath '/usr/bin/safaridriver' -PathType Leaf)
        if (-not $exe -and -not $safari) { throw 'No supported browser found. Install Google Chrome or Microsoft Edge for the SAML sign-in, or give the program of a browser as a path (-Browser <path>).' }
        if ($safari) { Write-Warning 'No Chromium-based browser found: falling back to Safari WebDriver. Safari has known reliability issues with SAML on macOS 26+. Install Google Chrome for a reliable experience.' }
    }
    $script:UagSamlBrowserChoice = [pscustomobject]@{ For = [string]$Browser; Exe = [string]$exe; Safari = [bool]$safari }
    # The shared profile needs a browser driven through its debug port.
    # 0.11.5: the note stands with the lines of the login it is found for (Get-UagLiftedLead).
    if ($script:UagSamlProfileMode -ne 'Fresh' -and ($safari -or $exe -match '(?i)[/\\]firefox(\.exe)?$')) {
        Write-UiNote "$(Get-UagLiftedLead -Own '  ')[note] $(if ($safari) { 'Safari' } else { 'Firefox' }) is driven through WebDriver, which starts a session of its own for every sign-in: no shared browser profile in this run. Chrome, Edge and the Chromium family share one."
    }
    return $script:UagSamlBrowserChoice
}

function Invoke-UagSignInBell {
    # The bell of the console when a browser window is about to ask for a
    # person (0.10.4: a sign-in comes after a long upload, when
    # the operator looks elsewhere). Only on a console, never with -NoBell,
    # and never into a file: the character goes to the console itself, past
    # the console log. Returns $true when it rang.
    if ($script:UagNoBell -or -not (Test-UiInteractive)) { return $false }
    try {
        if ($null -ne $script:UagBellSink) { & $script:UagBellSink }
        else {
            # Output sent to a file or a pipe gets no bell: the character would land there.
            if ([Console]::IsOutputRedirected) { return $false }
            [Console]::Out.Write([char]7); [Console]::Out.Flush()
        }
        return $true
    } catch { return $false }
}

function Test-UagSignInAgain {
    # After a browser login which failed: $true when it is to be opened again
    # (0.10.4, seen live: the login on a new appliance
    # waited 5 minutes with nobody at the console, failed its row and stopped
    # the run). Asked only for a login nobody finished in time, only on a
    # console and not with -NoGuide, as the question before a hard power-off.
    # The question holds its row and the chains behind it in this console,
    # never the children of its block (Wait-UagAnswerKey), and since 0.10.5
    # it waits -SignInAnswerMinutes for its first key and no longer. Only the
    # whole word yes opens the login again; no, a closed input, the time
    # running out and the limit of $script:UagSignInAskLimit openings leave
    # the failure as it is.
    param([Parameter(Mandatory)][string]$Message, [Parameter(Mandatory)][string]$HostName, [int]$Attempt = 1)
    if ($Message -notmatch 'was not completed within') { return $false }
    if ($script:UagNoGuide -or -not (Test-UiInteractive)) { return $false }
    if ($Attempt -ge [int]$script:UagSignInAskLimit) { return $false }
    # On a keyboard the script waits for the first key (Wait-UagAnswerKey), so the line before the
    # question says what to type. 0.10.6 (seen live: the question showed only once a key
    # was pressed, and the console looked as if nothing were asked): the question is shown at once
    # where its line fits the window, and only at the first key where it does not.
    $question = "Open the browser login for $HostName again?"
    if (Test-UagConsoleKeys) {
        # 0.10.5 (a time limit by default, with a way to turn it off): the question waits
        # -SignInAnswerMinutes for its first key, then the failure of the sign-in stands, as before
        # 0.10.4; 0 waits with no limit.
        $limit = [int]$script:UagSignInAnswerMinutes
        $ring = if ($script:UagNoBell) { '' } else { ', and the bell rings every minute' }
        $preview = "$question (yes/no)"
        $atOnce = Test-UiPromptPreview -Prompt $preview
        $atKey = if ($atOnce) { '' } else { ' (the question shows at the first key)' }
        $until = if ($limit -gt 0) { " With no key within $limit minute(s) the sign-in is not opened again and its failure stands (-SignInAnswerMinutes; 0 waits with no limit)." } else { '' }
        Write-UiNote "    [waiting] the browser login for $HostName was not finished in time. Type yes to open it again, or no, then press Enter$atKey.$until Until then a child of the block ending meanwhile is still judged$ring."
        $null = Invoke-UagSignInBell
        if (-not (Wait-UagAnswerKey -TimeoutSeconds ($limit * 60) -Preview $(if ($atOnce) { $preview } else { '' }))) {
            Write-UiNote "    [note] no answer within $limit minute(s): the browser login for $HostName is not opened again, and the failure of the sign-in stands (-SignInAnswerMinutes 0 waits with no limit)"
            return $false
        }
    } else {
        Write-UiNote "    [waiting] the browser login for $HostName was not finished in time; this row waits for the answer below"
        $null = Invoke-UagSignInBell
    }
    return [bool](Read-UiYesNo -Prompt $question -Default $false -Explicit)
}

function Test-UagConsoleKeys {
    # $true when the console can say whether a key waits (a keyboard); $false
    # for input from a pipe or a file, and for a host with no key buffer.
    try { $null = [Console]::KeyAvailable; return $true } catch { return $false }
}

function Wait-UagAnswerKey {
    # Waits for the first key of an answer without holding the block back
    # (0.10.4): a question read with Read-Host blocks this console, and with
    # it the hook which judges a sibling's child and restores its old
    # appliance when the child failed. Somebody away from the console is the
    # very case of this question, so until a key is pressed the between-polls
    # hook runs every -HookSeconds and the bell rings every -BellSeconds.
    # Where the console cannot say whether a key waits (input from a pipe, a
    # host without a key buffer) this returns at once and the question is read
    # as any other.
    # 0.10.5: -TimeoutSeconds ends the wait. Returns $true when a key waits
    # (or the console cannot say), $false when the time ran out with none.
    # 0.10.6: -Preview is the question the answer belongs to. It stands on
    # the console while the script waits, so nobody has to press a key to
    # learn what is asked. It is taken away before the hook runs (the hook
    # may print the verdict of a sibling's child) and shown again after it,
    # and taken away before this function returns: Read-UiInput then writes
    # the question itself, on the same line, and the log gets it once.
    param([int]$HookSeconds = 10, [int]$BellSeconds = 60, [int]$TimeoutSeconds = 0, [string]$Preview = '')
    if (-not (Test-UagConsoleKeys)) { return $true }
    $ticks = 0
    # The limit is read from the clock: the hook and the bell take time of their own.
    $deadline = if ($TimeoutSeconds -gt 0) { (Get-Date).ToUniversalTime().AddSeconds($TimeoutSeconds) } else { [datetime]::MaxValue }
    $shown = $false
    if ($Preview) { $shown = [bool](Show-UiPromptPreview -Prompt $Preview) }
    try {
        while ($true) {
            try { if (Test-UagKeyWaiting) { return $true } } catch { return $true }
            if ((Get-Date).ToUniversalTime() -ge $deadline) { return $false }
            Start-Sleep -Milliseconds 500
            $ticks++
            if ($HookSeconds -gt 0 -and ($ticks % ($HookSeconds * 2)) -eq 0) {
                if ($shown) { $null = Show-UiPromptPreview -Prompt $Preview -Hide; $shown = $false }
                try { Invoke-UagBetweenPolls } catch { $null = $_ }
                if ($Preview) { $shown = [bool](Show-UiPromptPreview -Prompt $Preview) }
            }
            if ($BellSeconds -gt 0 -and ($ticks % ($BellSeconds * 2)) -eq 0) { $null = Invoke-UagSignInBell }
        }
    } finally {
        if ($shown) { $null = Show-UiPromptPreview -Prompt $Preview -Hide }
    }
}

function Test-UagKeyWaiting {
    # $true when a key waits in the console (the one read of the key buffer,
    # so a test can stand in for the keyboard). Throws where the console has
    # no key buffer, as [Console]::KeyAvailable does.
    return [bool][Console]::KeyAvailable
}

function Get-UagSamlSession {
    # One browser login for one appliance through the lifted dispatcher
    # (Get-UagJwtViaSaml): the Certificate Manager's script variables are set
    # for the call, $Browser and $SkipCertificateCheck reach it through this
    # function's parameters (PowerShell scoping), the result is the cookie
    # headers it left in $script:_cookieAuthHdrs, or a bearer token when the
    # browser flow extracted a JWT. Interactive: a browser window opens, so
    # never from a parallel worker. Returns HostName, Port, Headers, Kind, At.
    # 0.11.5: -LiftedLead is the indent of the
    # lines of the browser login ($script:UagLiftedLead, read by the adapted
    # CDP login and by the notes on the profile and the browser it prints),
    # set for this call only and put back in the finally, an error included.
    # A caller gives the column two blanks under the line it announced the
    # sign-in with (the session map, the new appliance of a row). Not given:
    # the lead in effect when an enclosing call set one (the settle wait of a
    # cut-over), else six blanks: a re-login (Connect-UagAuth) announces
    # nothing and happens inside a step of a row, whose lines stand at four.
    # The analyzer leaves the parameters of a function reading
    # $PSBoundParameters alone, so -Browser and -SkipCertificateCheck (read
    # by the adapted Get-UagJwtViaSaml through the call chain) need no
    # suppression here since 0.11.5.
    param([Parameter(Mandatory)][string]$HostName, [int]$Port = 9443, [string]$Browser, [switch]$SkipCertificateCheck, [AllowEmptyString()][string]$LiftedLead)
    if (-not (Test-UiInteractive)) { throw "the SAML login for $HostName needs a console and a browser; run the script interactively" }
    # 0.10.4: the name becomes part of an address on the command line of the browser;
    # a blank or a leading dash in it would read there as an option of the browser.
    if ($HostName -notmatch '^[A-Za-z0-9\[][A-Za-z0-9._:\[\]-]*$') { throw "the SAML login was not started: '$HostName' is not a host name or an address (the Fqdn of the row)" }
    $script:UagHost = $HostName
    $script:AdminPort = $Port
    $script:baseUrl = "https://${HostName}:${Port}/rest"
    $script:_cookieAuthHdrs = $null
    $tok = ''
    # Get-UagLiftedLead with no argument is the lead in effect ('' when none is set).
    $wasLead = Get-UagLiftedLead
    $script:UagLiftedLead = if ($PSBoundParameters.ContainsKey('LiftedLead')) { $LiftedLead } elseif ($wasLead) { $wasLead } else { '      ' }
    try {
        # 0.10.4: the bell before the window opens, and after a login nobody finished in time the
        # question whether to open it again (Test-UagSignInAgain); any other failure is the row's.
        for ($attempt = 1; ; $attempt++) {
            $null = Invoke-UagSignInBell
            try { $tok = [string](Get-UagJwtViaSaml); break }
            catch {
                if (-not (Test-UagSignInAgain -Message ([string]$_.Exception.Message) -HostName $HostName -Attempt $attempt)) { throw }
                $script:_cookieAuthHdrs = $null
            }
        }
    } finally {
        $script:UagHost = ''; $script:baseUrl = ''
        $script:UagLiftedLead = $wasLead
    }
    $hdrs = @{}
    $kind = ''
    if ($script:_cookieAuthHdrs) {
        foreach ($k in @($script:_cookieAuthHdrs.Keys)) { $hdrs[$k] = [string]$script:_cookieAuthHdrs[$k] }
        if ($hdrs.ContainsKey('X-XSRF-TOKEN') -and $hdrs['X-XSRF-TOKEN']) { Register-Secret $hdrs['X-XSRF-TOKEN'] }
        if ($hdrs.ContainsKey('Cookie') -and $hdrs['Cookie']) { foreach ($part in ($hdrs['Cookie'] -split ';\s*')) { $kv = $part -split '=', 2; if ($kv.Count -eq 2 -and $kv[1]) { Register-UagCookieSecret -Name $kv[0] -Value $kv[1] } } }
        $kind = 'Cookie'
    } elseif ($tok) {
        Register-Secret $tok
        $hdrs['Authorization'] = "Bearer $tok"
        $kind = 'Bearer'
    } else {
        throw "the browser login for $HostName produced neither a session cookie nor a token"
    }
    $script:_cookieAuthHdrs = $null
    # The appliances signed in to through the browser of the run: their cookies are deleted from a
    # kept folder at the end (Clear-UagSamlApplianceCookies).
    if ($null -ne $script:UagSamlProfile -and $null -ne $script:UagSamlProfile['Hosts'] -and $HostName -notin $script:UagSamlProfile['Hosts']) { $script:UagSamlProfile['Hosts'].Add($HostName) }
    return [pscustomobject]@{ HostName = $HostName; Port = $Port; Headers = $hdrs; Kind = $kind; At = (Get-Date).ToString('o') }
}

function Test-UagSamlSessionReuse {
    # The reuse probe: do the cookies of one appliance open another one of
    # the same IdpGroup? A GET of /rest/v1/config/system through the guard
    # with the headers copied; a 401 or a redirect to the login page means
    # no. Never a re-login here. Any other failure (the appliance unreachable,
    # a timeout) counts as no too: the prologue then opens the appliance's
    # own login, where the real error is reported against its row.
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$BaseUri, [int]$TimeoutSec = 30, [switch]$SkipCertificateCheck)
    $hdrs = @{}
    foreach ($k in @($Session.Headers.Keys)) { $hdrs[$k] = [string]$Session.Headers[$k] }
    try {
        $null = Invoke-UagRequest -Method GET -Uri "$BaseUri/rest/v1/config/system" -Headers $hdrs -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
        return $true
    } catch {
        return $false
    }
}

function Get-UagSamlSessionField {
    # One field of a session, whether it is the prologue's object or the plain
    # table a worker carries; '' when absent.
    param($Session, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Session) { return '' }
    if ($Session -is [System.Collections.IDictionary]) {
        if ($Session.Contains($Name) -and $null -ne $Session[$Name]) { return [string]$Session[$Name] }
        return ''
    }
    $p = $Session.PSObject.Properties[$Name]
    if ($p -and $null -ne $p.Value) { return [string]$p.Value }
    return ''
}

function Get-UagSamlSessionMap {
    # The serial prologue: for the rows with AuthMode
    # SAML, one browser login per IdpGroup (a row without a group is its own
    # group), the cookies tried on the group's next appliance, and one login
    # per appliance for the rest of the group when they are refused (with
    # certificate checks on only, 0.10.1: no probe at all, and one login per
    # appliance, under -SkipCertificateCheck). Returns
    # Name -> session, with the session's Headers as a plain table so a
    # parallel worker can carry it. A login which fails (the appliance
    # unreachable, the browser closed, the sign-in abandoned) fails its row
    # only: the map holds a failed entry (Kind 'failed' with the reason), the
    # row function reports it, and the rest of the group and the fleet go on;
    # the next member whose login succeeds becomes the group's lead. Before
    # 0.7.1 an unreachable appliance threw out of this function and the run
    # died before exporting the appliances already logged in.
    #
    # 0.10.3: a cycle calls this function once per block, right before the
    # exports of the block (Invoke-UagCycleSignIn), where the other modes call
    # it once before their fleet loop. -Indent stands before every line (the
    # lines of a block's sign-ins sit under their sub-heading); 0.11.5: the
    # lines of each browser login two blanks deeper, under the line naming
    # it (Get-UagSamlSession -LiftedLead). -GroupLeads
    # (IdpGroup -> the Name of the row whose login the group last got) and
    # -Held (Name -> the session the run holds) carry a group's session from
    # one block to the next: with certificate checks on, the session held
    # for the group is tried on the group's first member of this call before
    # any browser opens, and a login this call obtains becomes the group's
    # entry. Without the two tables the call is the prologue of 0.7.1.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [string]$Browser, [int]$TimeoutSec = 30, [switch]$SkipCertificateCheck,
          [string]$Indent = '  ', [hashtable]$GroupLeads, [hashtable]$Held)
    $map = @{}
    $samlRows = @($Rows | Where-Object { $_.AuthMode -eq 'SAML' })
    if ($samlRows.Count -eq 0) { return $map }
    if (-not (Test-UiInteractive)) { throw (Get-UagSamlNoConsoleText -Count $samlRows.Count) }
    $groups = [ordered]@{}
    foreach ($r in $samlRows) {
        $g = if ($r.IdpGroup) { [string]$r.IdpGroup } else { "(row $($r.Name))" }
        if (-not $groups.Contains($g)) { $groups[$g] = [System.Collections.Generic.List[object]]::new() }
        $groups[$g].Add($r)
    }
    # 0.10.1: the reuse probe sends one appliance's admin session cookies
    # and XSRF token to another host. Only with certificate checks on: under -SkipCertificateCheck
    # any host answering at the next row's name would receive them, so each appliance gets its
    # own browser login (an appliance refuses the cookies of another in any case, as seen live).
    $probe = -not $SkipCertificateCheck
    # 0.10.4: with the browser of the run only the first sign-in opens a window; the later ones are tabs in it.
    $where = if ($script:UagSamlProfileMode -eq 'Fresh') { '' } else { ' (the first starts the browser of the run; the later ones open in it as tabs)' }
    if ($probe) { Write-UiInfo "${Indent}SAML login: $($samlRows.Count) appliance(s) in $($groups.Count) IdP group(s); a browser window opens per group, then per appliance when a group's cookies are refused$where" }
    else { Write-UiInfo "${Indent}SAML login: $($samlRows.Count) appliance(s) in $($groups.Count) IdP group(s); a browser window opens per appliance$where" }
    # The headers of a session, whether it is the object of a login or the plain table the run holds.
    $headersOf = { param($x) if ($x -is [System.Collections.IDictionary]) { if ($x.Contains('Headers')) { return $x['Headers'] } return @{} } return $x.Headers }
    $failed = 0
    foreach ($g in $groups.Keys) {
        $members = @($groups[$g])
        $lead = $null; $leadName = ''; $reuse = $probe
        if (-not $probe -and $members.Count -gt 1) { Write-UiNote "${Indent}[$g] certificate checks are off (-SkipCertificateCheck): the session cookies of one appliance are never sent to another; one browser login per appliance" }
        # 0.10.3: the session the run holds for this group since an earlier block of the cycle is
        # tried first (with certificate checks on only, as every reuse); a refusal means a browser login.
        if ($probe -and $null -ne $GroupLeads -and $null -ne $Held -and $GroupLeads.ContainsKey($g)) {
            $heldName = [string]$GroupLeads[$g]
            if ($Held.ContainsKey($heldName) -and (Get-UagSamlSessionField $Held[$heldName] 'Kind') -notin @('', 'failed')) {
                $lead = $Held[$heldName]; $leadName = $heldName
                Write-UiText "${Indent}[$g] the session of $leadName, held since an earlier block, is tried first"
            }
        }
        foreach ($m in $members) {
            $base = "https://$($m.Fqdn):$($m.Port)"
            if ($null -ne $lead -and $reuse) {
                if (Test-UagSamlSessionReuse -Session $lead -BaseUri $base -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck) {
                    Write-UiText "${Indent}[$g] $($m.Name) accepts the group's session cookies"
                    $map[$m.Name] = [pscustomobject]@{ HostName = $m.Fqdn; Port = [int]$m.Port; Headers = (& $headersOf $lead); Kind = (Get-UagSamlSessionField $lead 'Kind'); At = (Get-UagSamlSessionField $lead 'At') }
                    continue
                }
                $reuse = $false
                Write-UiNote "${Indent}[$g] $($m.Name) refuses the cookies of ${leadName}: one browser login per appliance for the rest of the group"
            }
            Write-UiText "${Indent}[$g] browser login for $($m.Name) ($($m.Fqdn):$($m.Port))"
            $s = $null
            try {
                $s = Get-UagSamlSession -HostName $m.Fqdn -Port ([int]$m.Port) -Browser $Browser -SkipCertificateCheck:$SkipCertificateCheck -LiftedLead "$Indent  "
            } catch {
                $why = [string]$_.Exception.Message
                $failed++
                $map[$m.Name] = [pscustomobject]@{ HostName = $m.Fqdn; Port = [int]$m.Port; Headers = @{}; Kind = 'failed'; At = (Get-Date).ToString('o'); Error = $why }
                Write-UiWarn "${Indent}[$g] $($m.Name): the browser login failed ($why); the row will be FAILED, the rest of the fleet goes on"
                continue
            }
            $map[$m.Name] = $s
            if ($null -eq $lead) { $lead = $s; $leadName = [string]$m.Name }
            # The newest login of the group is the one a later block tries first.
            if ($null -ne $GroupLeads) { $GroupLeads[$g] = [string]$m.Name }
        }
    }
    if ($failed -gt 0) { Write-UiWarn "${Indent}SAML login: $failed of $($samlRows.Count) appliance(s) without a session; their rows will be FAILED" }
    return $map
}

function Get-UagSamlNoConsoleText {
    # The refusal of a browser login with no console to open it from, in one
    # wording for the prologue of Export, Verify and Import and for a cycle,
    # which gives it before its first block (0.10.3).
    param([int]$Count)
    return "$Count row(s) use AuthMode SAML: the browser login needs a console; run the script interactively, or set those rows to JWT with the local admin enabled"
}

function Test-UagStepDone {
    # The loops' resume rule for Export and Verify: the final state, the
    # step's result ok and every file of the step still present.
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$FinalState, [Parameter(Mandatory)][string]$Step)
    if ($State.state -ne $FinalState) { return $false }
    if (-not $State.steps.PSObject.Properties[$Step]) { return $false }
    $s = $State.steps.$Step
    if ($s.result -ne 'ok') { return $false }
    return (@($s.files | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) }).Count -eq 0)
}

function Get-UagSamlLoginSkipReason {
    # Why no browser login is opened for a row of a resumed run: '' (a login
    # is opened), 'done' (the mode's loop skips the row: exported or verified
    # with the files present, imported, verified by Deploy, a cycle row done)
    # or 'pastExport' (a cycle in place: the old appliance of the row is shut
    # down after its export and its name belongs to the replacement, which
    # has a sign-in of its own at its verification). The rules of
    # Select-UagRowsForSamlLogin, which reads this function; the reason is
    # what the [resume] line of the sign-ins names (0.10.3). -State: the
    # state object of the row, $null when it has none.
    param($State, [Parameter(Mandatory)][string]$Mode, [bool]$InPlace, [int]$DrainSeconds = 0)
    $st = $State
    if ($null -eq $st) { return '' }
    $stepOk = { param($x, [string]$n) return [bool]($x.steps.PSObject.Properties[$n] -and [string]$x.steps.$n.result -eq 'ok') }
    switch ($Mode) {
        'Export' { if (Test-UagStepDone -State $st -FinalState 'exported' -Step 'export') { return 'done' } }
        'Verify' { if (Test-UagStepDone -State $st -FinalState 'verified' -Step 'verify') { return 'done' } }
        'Deploy' { if ($st.state -eq 'verified') { return 'done' } }
        'Import' { if ($st.state -in @('imported', 'importedWithDifferences')) { return 'done' } }
        'Cycle'  {
            if ($st.state -eq 'done') { return 'done' }
            if ($InPlace -and (& $stepOk $st 'export')) {
                $restored = [bool]($st.steps.PSObject.Properties['restore'] -and [string]$st.steps.restore.result -in @('ok', 'partial'))
                # 0.10.1: an appliance a drain of this run left quiesced (oldVm.drainQuiesced) and a
                # restore powered on again needs the row's session for its un-quiesce, with or
                # without -DrainSeconds on the resume; one still off gets no login (the address
                # may answer for the replacement), and the restore's line says what to do.
                $o = $st.PSObject.Properties['oldVm']
                $drainFlag = [bool]($o -and $null -ne $o.Value -and $o.Value.PSObject.Properties['drainQuiesced'] -and $o.Value.drainQuiesced -eq $true)
                $drainAhead = (($DrainSeconds -gt 0) -and (-not (& $stepOk $st 'shutdown') -or $restored)) -or ($drainFlag -and $restored)
                if (-not $drainAhead) { return 'pastExport' }
            }
        }
    }
    return ''
}

function Select-UagRowsForSamlLogin {
    # The rows whose browser login the prologue opens: every selected row on a
    # fresh run; on a resume, not the rows the mode's loop will skip anyway
    # (the loops' own conditions: exported or verified with the files
    # present, imported, done). 0.7.1: a resume after one failed row asked
    # for every sign-in again. 0.8.5: an in-place cycle never contacts the
    # old appliance after its export (it is shut down and its name belongs to
    # the replacement), so a row past its export gets no login either. 0.9.0:
    # with -DrainSeconds the in-place shutdown quiesces the old appliance
    # first, through the row's session, so a resumed in-place row keeps its
    # login while its old appliance is still to be shut down (no shutdown ok)
    # or was powered on again by a restore (restore ok, or partial since
    # 0.10.0: it serves again under the suffixed name of -RenameOld): a block
    # exports every member before any shutdown, so this is a routine resume
    # point. 0.10.3: the rule of one row is Get-UagSamlLoginSkipReason; a
    # cycle asks it per block, at the start of the block
    # (Invoke-UagCycleSignIn).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string]$Mode, [string]$RunDir, [bool]$Resuming, [bool]$InPlace, [int]$DrainSeconds = 0)
    if (-not $Resuming -or -not $RunDir) { return @($Rows) }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $Rows) {
        $st = Get-UagState -RunDir $RunDir -Name $r.Name
        if (-not (Get-UagSamlLoginSkipReason -State $st -Mode $Mode -InPlace $InPlace -DrainSeconds $DrainSeconds)) { $out.Add($r) }
    }
    return @($out)
}

function Get-UagSamlLoginSkipLines {
    # The [resume] lines of the sign-ins: the SAML rows of a resumed run no
    # browser login is opened for, grouped by the true reason
    # (Get-UagSamlLoginSkipReason), one line per reason with the names of
    # its rows (0.10.3; one line had called every such row 'already
    # finished'). -NoDone leaves the done rows out: a cycle names each of
    # them in its block ('[resume] <Name>: done earlier in this run').
    # Returns the lines; none on a fresh run.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [Parameter(Mandatory)][string]$Mode, [string]$RunDir, [bool]$Resuming, [bool]$InPlace, [int]$DrainSeconds = 0, [switch]$NoDone)
    if (-not $Resuming -or -not $RunDir) { return @() }
    $done = [System.Collections.Generic.List[string]]::new(); $past = [System.Collections.Generic.List[string]]::new()
    foreach ($r in @($Rows | Where-Object { $_.AuthMode -eq 'SAML' })) {
        $why = Get-UagSamlLoginSkipReason -State (Get-UagState -RunDir $RunDir -Name $r.Name) -Mode $Mode -InPlace $InPlace -DrainSeconds $DrainSeconds
        if ($why -eq 'done') { $done.Add([string]$r.Name) } elseif ($why -eq 'pastExport') { $past.Add([string]$r.Name) }
    }
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($done.Count -gt 0 -and -not $NoDone) { $lines.Add("[resume] no browser login for $($done -join ', '): done earlier in this run") }
    if ($past.Count -gt 0) {
        $what = if ($past.Count -eq 1) { 'past its export in place (the old appliance is off, and its replacement has a sign-in of its own at its verification)' }
                else { 'past their export in place (the old appliances are off, and each replacement has a sign-in of its own at its verification)' }
        $lines.Add("[resume] no browser login for $($past -join ', '): $what")
    }
    return @($lines)
}

function ConvertTo-UagSamlSessionTable {
    # Sessions as plain tables (Name -> @{ HostName; Port; Headers; Kind;
    # Error }), the form a parallel runspace receives through $using:. A
    # failed login travels as Kind 'failed' with its reason in Error.
    param([hashtable]$Map)
    $out = @{}
    if ($null -eq $Map) { return $out }
    foreach ($k in @($Map.Keys)) {
        $s = $Map[$k]
        $h = @{}
        foreach ($hk in @($s.Headers.Keys)) { $h[$hk] = [string]$s.Headers[$hk] }
        $out[$k] = @{ HostName = (Get-UagSamlSessionField $s 'HostName'); Port = [int](Get-UagSamlSessionField $s 'Port'); Headers = $h; Kind = (Get-UagSamlSessionField $s 'Kind'); Error = (Get-UagSamlSessionField $s 'Error') }
    }
    return $out
}

function Open-UagRowAuth {
    # The session of one row: JWT or Basic with the run's local admin
    # credential, SAML with the session of the prologue (the browser login
    # again only in-process). Every row function opens its session here.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Context, [string]$BaseUri)
    if (-not $BaseUri) { $BaseUri = "https://$($Row.Fqdn):$($Row.Port)" }
    $mode = if ($Row.AuthMode) { [string]$Row.AuthMode } else { 'JWT' }
    if ($mode -eq 'SAML') {
        $s = $null
        if ($Context.ContainsKey('SamlSessions') -and $Context.SamlSessions -and $Context.SamlSessions.ContainsKey($Row.Name)) { $s = $Context.SamlSessions[$Row.Name] }
        if ($null -eq $s) { throw "no SAML session for $($Row.Name); the browser login happens before the fleet loop" }
        if ((Get-UagSamlSessionField $s 'Kind') -eq 'failed') {
            $why = Get-UagSamlSessionField $s 'Error'
            if (-not $why) { $why = 'the browser login failed' }
            throw "the SAML login of $($Row.Name) failed before the fleet loop: $why"
        }
        return Get-UagAuth -BaseUri $BaseUri -Mode SAML -SamlSession $s -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck `
                   -Browser ([string]$(if ($Context.ContainsKey('Browser')) { $Context.Browser } else { '' })) -CanReauth:($Context.ContainsKey('InProcess') -and [bool]$Context.InProcess)
    }
    # 0.10.3: a cycle asks for the local admin credential only when a row with AuthMode JWT or
    # Basic still has a step on its old appliance (Get-UagCycleLocalAdminRows), so a context may
    # hold none. A row reaching this line without one fails in Get-UagAuth, whose message names
    # -Credential: nothing is asked in the middle of a run.
    return Get-UagAuth -BaseUri $BaseUri -Credential $Context.Credential -Mode $mode -TimeoutSec $Context.TimeoutSec -SkipCertificateCheck:$Context.SkipCertificateCheck
}
