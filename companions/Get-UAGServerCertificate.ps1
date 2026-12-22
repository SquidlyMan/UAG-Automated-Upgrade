<#
.SYNOPSIS
    Inspects, backs up, exports and updates SSL certificates on Omnissa
    Unified Access Gateway (UAG) appliances through the UAG REST API.

.DESCRIPTION
    Get-UAGServerCertificate.ps1 manages certificates and certificate-related
    settings on UAG appliances. Version 1.09: the tool never follows an HTTP
    redirect from the appliance (a certificate upload, a login or a session
    cookie cannot be passed on to another address; a redirect is reported as
    a failure), and the deployment INI carries the real dsComplianceOS value,
    the mode of the third NIC and static IPv6 prefixes under uagdeploy names.

    ── GET MODE (default) ────────────────────────────────────────────────────
    Reports the certificate on each targeted interface: serial, issuer,
    subject, expiry and days remaining. No certificate parameters are needed;
    authenticate and run. The report also shows:
      - the UAG version (from /rest/v1/monitor/stats) and version-aware notes
        on that release's certificate behaviour (2512 multi-cert/SNI on 443,
        2603 SAN-only matching, 2606 session-preserving rotation and ECC)
      - Blast / Tunnel Proxy Certificate state in the Horizon edge service
        (subject, expiry and SHA-256 when a PEM is set; "Not configured"
        means the appliance server certificate is used)
      - Secure Email Gateway SSL certificate state (thumbprint and alias;
        the PFX and its password are never shown)
      - Configuration Lock state of every Workspace ONE UEM edge service
        (Tunnel, Secure Email Gateway, Content Gateway)
      - a Certificate Inventory of every other certificate the configuration
        holds: trusted certificates per edge service, Appliance Updates,
        outbound proxies, Workspace ONE Intelligence, syslog TLS, identity
        provider metadata (signing and encryption), JWT, OIDC, OCSP, the X.509
        CA list and the RSA SecurID server certificate; private keys are only
        noted as present, never read (-NoInventory skips the block)
    Options: -BackupPath saves the PEM chain of each interface and one PEM per
    inventory certificate; -ExportSettings writes the full configuration (see
    EXPORT).

    ── UPDATE MODE ───────────────────────────────────────────────────────────
    Replaces the certificate on one or both interfaces (-Interface Internet,
    Admin or Both) and, with -Interface SEG or All, the Secure Email Gateway
    SSL certificate. Triggered by supplying PEM files or a PFX file.

      PEM mode  — -CertChainPemPath and -PrivateKeyPemPath (interfaces only)
      PFX mode  — -PfxPath (and optionally -PfxAlias); the password is
                  prompted securely at runtime. SEG rotation is PFX only:
                  add -SegPfxPath / -SegPfxAlias when the SEG certificate
                  differs from the interface certificate.

    A standalone update refuses -BackupPath and -ExportSettings: back up in a
    separate Get run first, or use -Pipeline, which does both in order. When
    -Interface SEG or All finds no Secure Email Gateway edge service the SEG
    step is reported as a notice and skipped; nothing else changes.

    ── PIPELINE MODE (-Pipeline) ─────────────────────────────────────────────
    Chains the whole rotation in one authenticated command, with a live
    H:MM elapsed timer. Up to eight steps:
      1. Read and display the current certificate state
      2. Back up chains, certificate inventory, settings (with -BackupPath)
      3. Enable quiesce mode                          (with -WithQuiesce)
      4. Poll until active sessions reach zero        (with -WithQuiesce)
      5. Apply the certificate update (PEM or PFX)
      6. Apply the SEG SSL certificate                (with -Interface SEG|All)
      7. Disable quiesce mode and wait for RUNNING    (with -WithQuiesce)
      8. Verify and display the newly installed certificate
    Without -WithQuiesce the pipeline still waits for the management REST
    service (port 9443) to return after the update before it verifies, and
    re-authenticates when the session was invalidated by the restart;
    -UnquiesceWaitMinutes sizes that window either way.

    On UAG 2606 and later a plain -Pipeline run is the recommended rotation:
    2606 replaces the certificate without dropping existing sessions, so the
    appliance never stops answering (verified on 2606: the load-balancer
    health check stayed at 200 throughout). Add -WithQuiesce only when you
    also want to drain the appliance. On 2603 and earlier keep -WithQuiesce
    for a clean cut-over; expect the listener to answer 503 while quiesced.

    ── QUIESCE AND CONFIGURATION LOCK (standalone switches) ──────────────────
    -Quiesce / -Unquiesce toggle the appliance's quiesce mode on their own,
    for a manual step-by-step rotation, then poll the stats (up to two
    minutes) and print the settled status instead of the pre-change one.

    -LockConfig / -UnlockConfig -Service <Tunnel|SEG|ContentGateway> drive
    the "Lock Configuration" toggle of a Workspace ONE UEM edge service (API
    field disableAutoConfigUpdate). While locked, the service ignores
    over-the-air configuration pushes from the UEM console, so a locally
    installed certificate is not overwritten. On 2606 ANY lock change
    restarts that gateway process about 30 seconds after the write and the
    service is down for about a minute; the tool refuses to write while the
    service is not RUNNING, waits for the restart to pass and reads the lock
    back before returning. An unlock also re-initialises the gateway so the
    console's queued changes apply (skip that with -NoReinitialize).

    ── SERVICE RESTART NOTICE (-ApproveRestart) ─────────────────────────────
    Before it asks for credentials or opens the SSO browser, the tool lists
    every service the requested change will or may restart and asks "Do you
    wish to continue? [y/N]"; Enter means No and nothing is changed. Known
    restarts: the Admin Interface certificate apply (management service on
    port 9443, about a minute), any UEM lock change and any Tunnel / SEG /
    Content Gateway trusted-certificate write (gateway process, 10-51 s
    after the write on 2606, out of service for 1-5 minutes), an unlock with
    re-initialise (2-3 minutes). Possible restarts are listed as "may": the
    Internet Interface apply on releases before 2606, the SEG SSL
    certificate, a Horizon trusted certificate and the X.509 / SecurID
    authentication methods. Measured restart-free, so no notice: the Reverse
    Proxy, Appliance Updates and Outbound Proxy trusted-certificate writes.
    -ApproveRestart answers Yes in advance, for the Pipeline and for
    unattended runs; without a console the tool stops and asks for the
    switch instead of hanging on the prompt.

    ── TRUST STORES (public certificates, one change per run) ────────────────
    -AddTrustedCert / -RemoveTrustedCert with -TrustedCertTarget add, replace
    (same name) or remove a Trusted Certificates entry on Horizon, a Reverse
    Proxy instance (-ReverseProxyInstance), Tunnel, SEG, Content Gateway or
    Appliance Updates; -X509CaCertPemPath / -RemoveX509CaCert edit the X.509
    certificate-authentication CA list; -SecurIdCertPemPath replaces the RSA
    SecurID server certificate. Each change is GET, modify one field, whole-
    object PUT as returned, re-GET and SHA-256 compare. Only public
    certificates are accepted: a file holding a private key (PEM key block
    or PFX) is refused before the browser opens. On Tunnel, SEG and Content
    Gateway the tool waits for RUNNING before writing and until the service
    has settled afterwards, then reads the entry back again. The Outbound
    Proxy write is PUT /v1/config/proxy with the whole proxy object.

    ── EXPORT (-ExportSettings, Get and Pipeline modes) ──────────────────────
    Writes the full UAG configuration into -BackupPath as JSON and/or INI
    (-ExportFormat JSON | INI | Both). The default INI is a deployment-ready
    superset for the PowerShell uagdeploy package: real [Section] headers,
    the OVF block, ipMode normalisation, the derived tunnelGatewayEnabled
    flag, every value the REST API returns, and the UEM services in the
    sections the module reads ([Airwatch] for the Tunnel, and their own
    [AirwatchSecureEmailGateway] / [AirWatchContentGateway] sections for the
    SEG and the Content Gateway, each opening with its UEM configuration ID:
    memConfigurationId, and cgConfigId as the module reads it; no enable
    flag, since the module keys the two sections off apiServerUsername).
    -AdminUIINI instead reproduces the admin UI's INI export byte for byte
    (verified against manual exports from 2503, 2606 and 2609 appliances,
    a 2609 SEG + Content Gateway appliance included). On every
    release the SSH settings are read from /rest/v1/config/system and merged
    into both
    exports, and idpBindingType is written as POST / ARTIFACT, the form the
    2606 uagdeploy module accepts. Values uagdeploy reads from FILES are
    written next to the INI and the default export puts the path on the key:
    Blast / Tunnel proxy certificates (<stem>-Horizon-proxyBlastPemCert.pem),
    trusted certificates (<stem>-<Section>-trustedCertN.pem), the IdP
    metadata XML (<stem>-IDPExternalMetadataN-metadataXmlFile.xml), SSH
    public keys (<stem>-General-sshPublicKeyN.pub) and, since v1.06, the
    uploaded SAML service-provider metadata as a [SAMLServiceProviderMetadata]
    section (spNameN, metadataXmlN, encryptAssertionN; the file is
    <stem>-SAMLServiceProviderMetadata-metadataXmlN.xml; the list is read from
    /rest/v1/config/sp-metadata when the aggregate leaves it empty).
    The section sits between [SSLCertAdmin] and [IDPExternalMetadataN], where
    the 2609 admin UI writes it. -AdminUIINI writes it too (v1.07), leaves
    every pointer key empty, as the admin UI does, still writes the files and,
    on 2609 and later, writes no BOM (the 2609 UI export has none). Private
    keys are never exported; the key stays empty with a warning.

    ── AUTHENTICATION (choose one) ───────────────────────────────────────────
    -AdminCredential
        UAG local admin username and password. No browser is required.
        Works when local password authentication is enabled on the appliance.

    -SamlAuth
        Authenticate through your organisation's SAML identity provider. A
        browser window opens; after login the session cookies are extracted
        and the browser is closed. No local UAG password is needed. When the
        management API restarts mid-run (after a certificate apply) the tool
        re-authenticates on its own, which may open the browser a second time.

    ── BROWSER SELECTION (-SamlAuth only) ────────────────────────────────────
    Without -Browser the script auto-detects in order:
      Chrome → Edge → Firefox → Chromium-family → Safari (macOS only)
    Use -Browser to pin a choice. Chrome and Edge give the most reliable
    results through the Chrome DevTools Protocol (CDP). Firefox has partial
    CDP support (experimental). Safari is a macOS last resort over WebDriver
    with known SAML limitations. If the launched browser cannot reach the
    admin UI at all (for example macOS Local Network privacy blocking the
    launched process) the tool stops with a clear error instead of hanging.

    ── SKIPPING TLS VALIDATION (-SkipCertificateCheck) ───────────────────────
    Bypasses TLS certificate validation for REST calls to the UAG and passes
    --ignore-certificate-errors to Chromium-based browsers during the SAML
    redirect chain. Not effective for Firefox or Safari WebDriver, which use
    their own trust stores. Only needed when the UAG presents a self-signed
    or private-CA certificate your machine does not trust.

    ── AUDIT LOG ─────────────────────────────────────────────────────────────
    Every run appends to UAGCertManager.log (script folder, or -LogPath): a
    session header with the script version, mode, interface and auth method,
    each certificate read, every change as an ACTION line, warnings and
    errors. Passwords, private keys and tokens are never logged.

.PARAMETER UagHost
    Hostname or FQDN of the UAG management interface. Prompted when omitted.

.PARAMETER AdminCredential
    PSCredential for a UAG local admin account (e.g. 'admin').
    Used only to obtain a short-lived JWT; it is not sent on cert-update calls.
    Requires local password authentication to be enabled on the UAG.
    Do not use together with -SamlAuth.

.PARAMETER SamlAuth
    Authenticate via SAML SSO instead of a local password.
    Opens a browser automatically; close it only after the script finishes.
    Do not use together with -AdminCredential.

.PARAMETER Browser
    Preferred browser for SAML authentication. Requires -SamlAuth.
    When omitted, the script auto-detects an available browser.

    Valid values
      Chrome    Google Chrome (CDP — recommended)
      Edge      Microsoft Edge (CDP — recommended)
      Firefox   Mozilla Firefox (CDP — experimental; partial cookie support)
      Chromium  Official Chromium or compatible (Brave, Arc, Vivaldi, Opera)
      Safari    Safari via safaridriver — macOS only; last resort

    If the chosen browser is not found the script errors immediately rather
    than falling back to another browser.

.PARAMETER CertChainPemPath
    Path to a PEM file containing the full certificate chain in order:
    leaf → intermediates → root.  Triggers Update mode.

.PARAMETER PrivateKeyPemPath
    Path to the unencrypted PEM-encoded private key for the leaf certificate.
    Required together with -CertChainPemPath.

.PARAMETER PfxPath
    Path to a PKCS#12 (.pfx / .p12) file containing the leaf, chain, and key.
    Triggers Update mode.

.PARAMETER PfxAlias
    Alias of the target entry inside the PFX. Required only when the PFX
    contains more than one certificate entry.

.PARAMETER SegPfxPath
    PFX/P12 for the Secure Email Gateway SSL certificate when it differs
    from -PfxPath. Used with -Interface SEG or All; its password is
    prompted separately. Default: the -PfxPath file and password.

.PARAMETER SegPfxAlias
    Alias of the target entry inside the SEG PFX (optional, multi-entry
    PFX only). Default: -PfxAlias when the same file is used.

.PARAMETER Pipeline
    Run the full automated rotation workflow in a single command.
    Steps: read → backup → quiesce → drain → update → SEG → unquiesce →
    verify (the optional steps appear only with their switches).
    Requires -PfxPath, or -CertChainPemPath together with -PrivateKeyPemPath.

.PARAMETER WithQuiesce
    Enable quiesce mode before applying the certificate update and disable it
    afterward. Polls until active sessions drain or the timeout is reached.
    Used with -Pipeline. Optional on 2606 and later (session-preserving
    rotation); recommended on 2603 and earlier.

.PARAMETER DrainTimeoutMinutes
    Maximum minutes to wait for active sessions to drain after quiescing.
    Default: 45. Used with -Pipeline -WithQuiesce.

.PARAMETER ForceUpdate
    Proceed with the certificate update even if -DrainTimeoutMinutes (or
    -OverallTimeoutMinutes) is reached with sessions still active.
    Used with -Pipeline -WithQuiesce.

.PARAMETER OverallTimeoutMinutes
    Hard time cap for the entire pipeline in minutes. When reached during
    drain: forces the update if -ForceUpdate is set, otherwise aborts.
    Default: 0 (no limit). Used with -Pipeline.

.PARAMETER UnquiesceWaitMinutes
    How long to keep retrying the disable-quiesce API call after the cert
    update completes. The UAG's management REST service (port 9443) briefly
    restarts when a new certificate is applied; this window gives it time to
    recover before the script declares failure.
    Default: 5. Used with -Pipeline, with or without -WithQuiesce: the same
    window covers the API restart before the verify step.

.PARAMETER Interface
    Which UAG certificate location to target.
      Internet  Client-facing port 443 (HTTPS proxy / PCoIP / Blast)
      Admin     Admin UI port 9443
      Both      Both interfaces (default)
      SEG       The Secure Email Gateway SSL certificate only (PFX updates)
      All       Both interfaces plus the SEG SSL certificate (PFX updates)
    SEG and All need a configured Secure Email Gateway edge service and a
    PFX (-PfxPath, or -SegPfxPath for a different SEG certificate); the SEG
    settings accept PFX/P12 only, so PEM updates cannot target it. When no
    SEG edge service exists the SEG step is skipped with a notice.

.PARAMETER BackupPath
    Directory for backups. In Get mode the PEM chain of each targeted
    interface is written to <BackupPath>/<UagHost>-<entity>-<timestamp>.pem
    as a plain PEM file (real line breaks, LF, openssl-readable), and every
    other public certificate of the Certificate Inventory (trusted
    certificates, proxy certificates, syslog CAs, IdP signing certificates,
    ...) is saved as <BackupPath>/<UagHost>-<location>-<name>-<timestamp>.pem.
    Entries that only expose a thumbprint (the SEG PFX) are listed, not
    saved; private keys are never written. In Pipeline mode the backup step
    saves the interface chains, prints the Certificate Inventory and saves
    its PEM files before any change; every file of one run carries the same
    timestamp. A standalone update refuses -BackupPath (back up in a
    separate Get run or use -Pipeline). Since v1.06 every SAML metadata
    document the appliance holds is saved as well, as
    <BackupPath>/<UagHost>-SAML-<kind>-<name>-<timestamp>.xml: each external
    IdP metadata upload (IdP), each uploaded service-provider metadata (SP;
    read from /rest/v1/config/sp-metadata when the aggregate leaves the list
    empty), the appliance's own IdP metadata when UAG acts as identity
    provider (UagIdP) and, with -SamlSpHostName, the SP metadata the
    appliance generates for Horizon, each SAML reverse proxy and admin SAML
    (SPGenerated). Required by -ExportSettings, which
    writes into the same directory. The directory is created when its
    parent exists. Also valid
    with -Quiesce, -Unquiesce, -LockConfig and -UnlockConfig to back up the
    interface certificates in the same run.

.PARAMETER ExportSettings
    Export the full appliance configuration into -BackupPath (required).
    Available in Get mode and as the pipeline's backup step; a standalone
    update refuses it. Files: <UagHost>-settings-<timestamp>.json and/or
    .ini, plus side files for the values uagdeploy reads from files (PEMs,
    the IdP metadata XML, SSH keys; see the EXPORT section above).

.PARAMETER ExportFormat
    JSON, INI or Both (default). JSON is the aggregate from
    /rest/v1/config/settings with the SSH settings from /rest/v1/config/system
    merged in. INI is the deployment INI, or the admin-UI INI with
    -AdminUIINI.

.PARAMETER AdminUIINI
    Produce a byte-exact match to a manual UAG admin-UI INI export, instead of
    the default full export. Requires -ExportSettings (INI format).

    By default the INI export is a deployment-ready superset: it keeps every
    value the REST API returns, even values the admin-UI export omits, so the
    file is a drop-in for PowerShell uagdeploy.

    With -AdminUIINI the export drops the API-only values the admin UI leaves
    out (edge-service enabled/identifier and AirWatch runtime status fields,
    ipMode/ipModeforNIC2, forcedRestart, hostClockSyncSupported,
    adminPasswordPolicyMinClass/Difok, null TLS syslog sub-objects) and sorts
    edge-service and syslog section bodies into the UI's order. All
    deployment-critical, UI-present values (the OVF block, ipMode0/ipMode1,
    tunnelGatewayEnabled, dsComplianceOS, etc.) are retained either way.

    On a 2606 appliance the UI export also carries the SSH settings (read
    here from /rest/v1/config/system and merged into both exports),
    supportedBindingsN, tunnelConfigurationId=, the SNMP placeholders, and
    it wraps values containing a double quote or # (securityHeaders,
    landingPagePath) in quotes the stock uagdeploy.psm1 does not strip.
    The default export writes those values bare. Both exports map
    idpBindingType HTTP-POST/HTTP-ARTIFACT to the POST/ARTIFACT form the
    2606 uagdeploy module accepts. File-pointer keys appear as the UI writes
    them: an empty proxyBlastPemCert= / proxyTunnelPemCert= (plus the
    thumbprints), metadataXmlFile= and trustedCertN=; the side files are
    still written next to the INI so the pointers can be filled in.

.PARAMETER Quiesce
    Enable quiesce mode on the appliance and exit: the UAG stops accepting
    new connections (load-balancer health checks fail) while existing
    sessions continue. For a manual, step-by-step rotation; -Pipeline
    -WithQuiesce does the same automatically. Get-mode switch; add
    -BackupPath to back up the interface certificates in the same run.
    Since v1.08 the tool polls the stats every 10 seconds (5 minutes) after
    the change and prints the settled status; the status word can lag the
    flag by minutes, so earlier versions printed the pre-change state.

.PARAMETER Unquiesce
    Disable quiesce mode and return the appliance to service, then poll
    until the overall status reads RUNNING (up to five minutes) and print
    the settled stats. Cannot be combined with -Quiesce.

.PARAMETER LockConfig
    Lock the configuration of a Workspace ONE UEM edge service (-Service
    Tunnel, SEG or ContentGateway) against over-the-air updates from the
    UEM console: the admin UI's "Lock Configuration" toggle, API field
    disableAutoConfigUpdate. Lock before a local certificate change you do
    not want the console to overwrite. On 2606 any lock change restarts the
    gateway process about 30 seconds after the write; the tool refuses to
    write while the service is not RUNNING, waits for the restart to pass
    (or for 90 seconds of RUNNING when none appears), reads the lock back
    and warns if it reverted. Get-mode switch; cannot be combined with
    -Quiesce / -Unquiesce in the same run.

.PARAMETER UnlockConfig
    Unlock the configuration of the -Service edge service and re-initialise
    its gateway process so the console's queued changes (certificates,
    authentication, networking, custom configuration) apply. The restart
    drops that service's active sessions on this appliance for a moment.
    Add -NoReinitialize to only clear the lock.

.PARAMETER Service
    The edge service -LockConfig / -UnlockConfig act on: Tunnel, SEG or
    ContentGateway.

.PARAMETER NoReinitialize
    With -UnlockConfig: clear the lock without re-initialising the service.
    Queued console changes then apply at the next re-save or restart.

.PARAMETER RestartWaitMinutes
    With -LockConfig / -UnlockConfig and the Tunnel / SEG / Content Gateway
    trusted-certificate writes: the cap on each wait for the service to
    report RUNNING, before the write (pre-check) and after it. A
    re-initialised Tunnel re-pulls its configuration from the UEM console
    and typically takes 2-3 minutes. Default: 5.

.PARAMETER ApproveRestart
    Approve in advance every service restart the requested change causes:
    the restart notice is printed but not prompted. Needed for unattended
    runs (no console) and for a scripted -Pipeline, whose Admin Interface
    apply always restarts the management service on port 9443. Without it
    the tool asks "Do you wish to continue? [y/N]" before any credential
    prompt or SSO browser; Enter means No and nothing is changed.

.PARAMETER NoInventory
    Skip the "Certificate Inventory" block in Get mode. By default Get mode
    lists every certificate the appliance configuration exposes: trusted
    certificates on each edge service, Appliance Updates, outbound proxies,
    Workspace ONE Intelligence, syslog TLS, identity-provider metadata
    (signing and encryption), JWT, OIDC, OCSP, the Blast/Tunnel proxy
    certificates, the SEG SSL thumbprint, the X.509 CA list and the RSA
    SecurID server certificate, plus the two server certificates. Private
    keys are only noted as present; they are never read or printed.

.PARAMETER SamlSpHostName
    With -BackupPath (Get mode or the Pipeline backup step): also save the
    SAML service-provider metadata the appliance GENERATES for this external
    host name, the document an administrator registers at the identity
    provider. One file per SAML-enabled service: Horizon
    (entity ID https://<host>/portal), each SAML web reverse proxy
    (https://<host>/<instanceId>) and admin SAML
    (https://<host>:<adminPort>/admin), taken from
    /rest/v1/config/sp-ext-metadata with the service's IdP entity ID. The
    stored documents (external IdP metadata, uploaded SP metadata, the
    appliance's own IdP metadata) are saved by -BackupPath alone. Host name
    or IPv4 address; the appliance refuses anything else.

.PARAMETER AddTrustedCert
    PEM or DER certificate to add to the Trusted Certificates of the
    service named by -TrustedCertTarget. An entry with the same name
    (-TrustedCertName, default: the file name) is replaced. Private keys
    and PFX files are refused. Get-mode switch; one trust-store change per
    run, not combined with -Quiesce, -LockConfig or -ExportSettings.

.PARAMETER RemoveTrustedCert
    Name of the Trusted Certificates entry to remove from the service
    named by -TrustedCertTarget.

.PARAMETER TrustedCertName
    Entry name for -AddTrustedCert. Default: the certificate file name,
    the convention the uagdeploy INI (trustedCertN=<file>) produces.

.PARAMETER TrustedCertTarget
    Horizon (VIEW), ReverseProxy (with -ReverseProxyInstance), Tunnel,
    SEG, ContentGateway (edge services, PUT /config/edgeservice/<svc>),
    ApplianceUpdates (PUT /config/packageupdates) or OutboundProxy
    (with -OutboundProxyName; PUT /config/proxy, the whole proxy object
    as returned with the name inside the body).

.PARAMETER ReverseProxyInstance
    instanceId of the Reverse Proxy instance (Instance Id in the admin
    UI, e.g. vCenter). Required with -TrustedCertTarget ReverseProxy.

.PARAMETER OutboundProxyName
    Name of the Outbound Proxy entry (-TrustedCertTarget OutboundProxy).

.PARAMETER X509CaCertPemPath
    PEM or DER file whose certificate(s) are added to the X.509
    certificate-authentication "Root and Intermediate CA Certificates"
    list. Certificates already present (same SHA-256) are skipped; a CA
    with the same Subject but a new key is added alongside (rollover),
    with a note naming the old thumbprint. Refused when certificate
    authentication is not configured.

.PARAMETER RemoveX509CaCert
    CA certificate to remove from that list, by SHA-256 or SHA-1
    thumbprint (separators ignored), full Subject or CN. Combined with
    -X509CaCertPemPath the add and the remove go in one PUT (replace).
    Removing the last CA is refused.

.PARAMETER SecurIdCertPemPath
    PEM or DER certificate of the RSA SecurID Authentication Manager
    server; replaces certificateRest of the securid-auth method.

.PARAMETER LogPath
    Directory for the audit log UAGCertManager.log (appended on every run).
    Default: the script's folder. The directory is created if missing.

.PARAMETER ExpiryWarningDays
    Highlight certificates expiring within this many days. Default: 30.
    Applies to Get mode output only.

.PARAMETER AdminPort
    UAG management port. Default: 9443.

.PARAMETER SkipCertificateCheck
    Skip TLS certificate validation for REST API calls to the UAG.
    Also passes --ignore-certificate-errors to Chromium-based browsers
    (Chrome, Edge, Chromium) when using -SamlAuth.
    Not effective for Firefox or Safari WebDriver (see description above).

.PARAMETER Help
    Display a formatted quick-reference and exit. No UAG connection is made.

.EXAMPLE
    # Get / inspect certs — SAML auth, auto-detect browser
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth

.EXAMPLE
    # Get / inspect certs — SAML auth, pin Chrome
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -Browser Chrome

.EXAMPLE
    # Get / inspect certs — local admin password
    $cred = Get-Credential admin
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com `
        -AdminCredential $cred

.EXAMPLE
    # Get and back up the interface certificates (before a planned rotation)
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -BackupPath /tmp/UAG-CertBackups

.EXAMPLE
    # Back up certificates AND export the full configuration (JSON + the
    # deployment INI for uagdeploy); multi-line values become side files
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -BackupPath ./Backups -ExportSettings -ExportFormat Both

.EXAMPLE
    # Byte-exact copy of the admin UI's own INI export (2503 and 2606),
    # INI only — compare it with a manual export or keep it as a baseline
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -BackupPath ./Backups -ExportSettings -ExportFormat INI -AdminUIINI

.EXAMPLE
    # Expiry check for monitoring: 60-day warning window, log to a shared
    # folder, non-default management port
    $cred = Get-Credential admin
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com `
        -AdminCredential $cred -ExpiryWarningDays 60 `
        -LogPath /var/log/uag-certs -AdminPort 9443

.EXAMPLE
    # Update via PFX — SAML auth (password prompted; back up first in a
    # separate Get run, a standalone update refuses -BackupPath)
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -PfxPath ./uag.pfx

.EXAMPLE
    # Update via PEM — local admin password, Internet interface only
    $cred = Get-Credential admin
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com `
        -AdminCredential $cred -Interface Internet `
        -CertChainPemPath ./fullchain.pem -PrivateKeyPemPath ./privkey.pem

.EXAMPLE
    # Update via PFX with a self-signed UAG cert (skip TLS check)
    $cred = Get-Credential admin
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com `
        -AdminCredential $cred -PfxPath ./uag.pfx -SkipCertificateCheck

.EXAMPLE
    # Replace only the Secure Email Gateway SSL certificate (PFX only; the
    # interfaces are left alone). Skipped with a notice when no SEG exists.
    .\Get-UAGServerCertificate.ps1 -UagHost seg1-adm.example.com -SamlAuth `
        -Interface SEG -PfxPath ./seg.pfx

.EXAMPLE
    # Both interfaces AND the SEG certificate in one run, with a different
    # PFX for the SEG (its password is prompted separately)
    .\Get-UAGServerCertificate.ps1 -UagHost seg1-adm.example.com -SamlAuth `
        -Interface All -PfxPath ./uag.pfx -SegPfxPath ./seg.pfx

.EXAMPLE
    # Manual step-by-step rotation: quiesce, update, verify, return to service
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com -SamlAuth `
        -Quiesce -BackupPath ./Backups
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com -SamlAuth `
        -PfxPath ./uag.pfx
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com -SamlAuth
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com -SamlAuth `
        -Unquiesce

.EXAMPLE
    # Full pipeline — SAML auth, quiesce, backup + export, update via PFX
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -Pipeline -WithQuiesce -PfxPath ./uag.pfx `
        -BackupPath /tmp/backups -ExportSettings

.EXAMPLE
    # Pipeline with hard 30-minute cap; force update if sessions remain
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -Pipeline -WithQuiesce -ForceUpdate `
        -OverallTimeoutMinutes 30 -PfxPath ./uag.pfx

.EXAMPLE
    # UAG 2606+: session-preserving rotation — pipeline WITHOUT quiesce, the
    # listener keeps answering; backup + export first, verify at the end
    $cred = Get-Credential admin
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com `
        -AdminCredential $cred -Pipeline -PfxPath ./uag.pfx `
        -BackupPath ./Backups -ExportSettings

.EXAMPLE
    # Unattended pipeline: -ApproveRestart answers the restart notice (the
    # Admin Interface apply restarts the management service on port 9443)
    .\Get-UAGServerCertificate.ps1 -UagHost uag2-adm.example.com `
        -AdminCredential $cred -Pipeline -PfxPath ./uag.pfx `
        -BackupPath ./Backups -ApproveRestart

.EXAMPLE
    # Pipeline covering both interfaces and the SEG SSL certificate
    .\Get-UAGServerCertificate.ps1 -UagHost seg1-adm.example.com -SamlAuth `
        -Pipeline -Interface All -PfxPath ./uag.pfx -BackupPath ./Backups

.EXAMPLE
    # Lock the Tunnel configuration before a local change so the UEM
    # console cannot overwrite it (2606 restarts the gateway ~30 s later;
    # the tool waits for it and reads the lock back)
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -LockConfig -Service Tunnel

.EXAMPLE
    # Unlock the Tunnel and re-initialise it so queued UEM console changes
    # apply (2-3 minutes); or clear the lock only with -NoReinitialize
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -UnlockConfig -Service Tunnel -RestartWaitMinutes 8
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -UnlockConfig -Service Tunnel -NoReinitialize

.EXAMPLE
    # Full read with backups: interface chains plus one PEM per inventory
    # certificate (trusted certs, proxy certs, IdP signing certs, ...)
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -BackupPath ./Backups

.EXAMPLE
    # Add a trusted CA to the vCenter reverse proxy, then remove it by name
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -AddTrustedCert ./corp-root-ca.pem -TrustedCertTarget ReverseProxy `
        -ReverseProxyInstance vCenter
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -RemoveTrustedCert corp-root-ca.pem -TrustedCertTarget ReverseProxy `
        -ReverseProxyInstance vCenter

.EXAMPLE
    # Add a trusted CA to the Tunnel service (waits for RUNNING, settles,
    # reads the entry back; 2606 may restart the gateway ~30 s later)
    .\Get-UAGServerCertificate.ps1 -UagHost uag3-adm.example.com -SamlAuth `
        -AddTrustedCert ./corp-root-ca.pem -TrustedCertTarget Tunnel

.EXAMPLE
    # Replace an expiring X.509 authentication CA in one PUT: add the new
    # issuing CA and remove the old one by SHA-256 thumbprint
    $cred = Get-Credential admin
    $old  = '3CA5FAD7A23552240EC2530F47513F3E76463DDB3E8F499B67355359B4981562'
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com `
        -AdminCredential $cred -X509CaCertPemPath ./issuing-ca-2026.cer `
        -RemoveX509CaCert $old

.EXAMPLE
    # Replace the RSA SecurID Authentication Manager server certificate
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -SecurIdCertPemPath ./securid-am.pem

.EXAMPLE
    # Back up every certificate and SAML metadata document, plus the SP
    # metadata the appliance generates for its external host name
    .\Get-UAGServerCertificate.ps1 -UagHost uag1-adm.example.com -SamlAuth `
        -BackupPath ./backups -SamlSpHostName uag1.example.com

.EXAMPLE
    # Show quick-reference help
    .\Get-UAGServerCertificate.ps1 -Help
#>

[CmdletBinding(DefaultParameterSetName = 'GetPassword')]
param(
    # -Help and -? both display the quick-reference and exit.
    # [Alias('?')] shadows PowerShell's built-in -? behaviour in PS 7+.
    [Parameter(Mandatory, ParameterSetName = 'ShowHelp')]
    [Alias('?')]
    [switch] $Help,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [string] $UagHost,

    # ── Authentication: local password ──────────────────────────────────────
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [pscredential] $AdminCredential,

    # ── Authentication: SAML / SSO ───────────────────────────────────────────
    [Parameter(Mandatory, ParameterSetName = 'GetSaml')]
    [Parameter(Mandatory, ParameterSetName = 'UpdateSamlPem')]
    [Parameter(Mandatory, ParameterSetName = 'UpdateSamlPfx')]
    [switch] $SamlAuth,

    [Parameter(ParameterSetName = 'GetSaml')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [ValidateSet('Chrome', 'Edge', 'Firefox', 'Chromium', 'Safari')]
    [string] $Browser,

    # ── Quiesce operations (Get parameter sets only) ────────────────────────
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $Quiesce,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $Unquiesce,

    # ── UEM configuration lock (Get parameter sets only) ────────────────────
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $LockConfig,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $UnlockConfig,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [ValidateSet('Tunnel', 'SEG', 'ContentGateway')]
    [string] $Service,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $NoReinitialize,

    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [int] $RestartWaitMinutes = 5,

    # Skip the Certificate Inventory block in Get mode (v1.05).
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [switch] $NoInventory,

    # v1.06: with -BackupPath, also save the SAML service-provider metadata
    # the appliance GENERATES for this external host name (Horizon, every
    # SAML reverse proxy, admin SAML). The stored documents (external IdP
    # metadata, uploaded SP metadata, the UAG's own IdP metadata) are saved
    # by -BackupPath alone. Host name or IPv4 address, as the appliance
    # requires (anything else is refused with HTTP 400).
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [ValidatePattern('^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$')]
    [string] $SamlSpHostName,

    # ── Public certificates / trust stores (Get parameter sets only) ────────
    # Like -LockConfig: maintenance switches that live in the Get sets, so a
    # server-certificate update can never be combined with them. One trust
    # operation per run (validated in the main flow).
    # Insert after the "[int] $RestartWaitMinutes = 5," entry and before
    # "# ── Update: PEM input". -RestartWaitMinutes is reused for the UEM
    # settle wait after a Tunnel / SEG / Content Gateway write.

    # Add or replace (same name) a Trusted Certificates entry: PEM or DER file.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $AddTrustedCert,

    # Remove the Trusted Certificates entry with this name.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $RemoveTrustedCert,

    # Entry name for -AddTrustedCert (default: the file name, as uagdeploy does).
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $TrustedCertName,

    # Where the entry lives. Edge services: Horizon (VIEW), ReverseProxy (needs
    # -ReverseProxyInstance), Tunnel, SEG, ContentGateway. Appliance-wide:
    # ApplianceUpdates (PackageUpdateSettings), OutboundProxy (needs
    # -OutboundProxyName; PUT /v1/config/proxy).
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [ValidateSet('Horizon', 'ReverseProxy', 'Tunnel', 'SEG', 'ContentGateway', 'ApplianceUpdates', 'OutboundProxy')]
    [string] $TrustedCertTarget,

    # instanceId of the Reverse Proxy (e.g. vCenter), as shown in the admin UI.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $ReverseProxyInstance,

    # Name of the Outbound Proxy entry (-TrustedCertTarget OutboundProxy).
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $OutboundProxyName,

    # X.509 certificate authentication: add the CA certificate(s) in this PEM
    # or DER file to the Root and Intermediate CA Certificates list.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $X509CaCertPemPath,

    # X.509 certificate authentication: remove the CA matching this SHA-256 /
    # SHA-1 thumbprint, Subject or CN. With -X509CaCertPemPath = one-PUT replace.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $RemoveX509CaCert,

    # RSA SecurID: replace the Authentication Manager server certificate.
    [Parameter(ParameterSetName = 'GetPassword')]
    [Parameter(ParameterSetName = 'GetSaml')]
    [string] $SecurIdCertPemPath,

    # ── Update: PEM input ────────────────────────────────────────────────────
    [Parameter(Mandatory, ParameterSetName = 'UpdatePassPem')]
    [Parameter(Mandatory, ParameterSetName = 'UpdateSamlPem')]
    [ValidateScript({ Test-Path $_ -PathType Leaf })]
    [string] $CertChainPemPath,

    [Parameter(Mandatory, ParameterSetName = 'UpdatePassPem')]
    [Parameter(Mandatory, ParameterSetName = 'UpdateSamlPem')]
    [ValidateScript({ Test-Path $_ -PathType Leaf })]
    [string] $PrivateKeyPemPath,

    # ── Update: PFX input ────────────────────────────────────────────────────
    [Parameter(Mandatory, ParameterSetName = 'UpdatePassPfx')]
    [Parameter(Mandatory, ParameterSetName = 'UpdateSamlPfx')]
    [ValidateScript({ Test-Path $_ -PathType Leaf })]
    [string] $PfxPath,

    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [string] $PfxAlias,

    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [string] $SegPfxPath,

    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [string] $SegPfxAlias,

    # ── Pipeline: automated rotation workflow ───────────────────────────────
    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [switch] $Pipeline,

    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [switch] $WithQuiesce,

    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [int] $DrainTimeoutMinutes = 45,

    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [switch] $ForceUpdate,

    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [int] $OverallTimeoutMinutes = 0,

    [Parameter(ParameterSetName = 'UpdatePassPem')]
    [Parameter(ParameterSetName = 'UpdatePassPfx')]
    [Parameter(ParameterSetName = 'UpdateSamlPem')]
    [Parameter(ParameterSetName = 'UpdateSamlPfx')]
    [int] $UnquiesceWaitMinutes = 5,

    # ── Shared options ───────────────────────────────────────────────────────
    [ValidateSet('Internet', 'Admin', 'Both', 'SEG', 'All')]
    [string] $Interface = 'Both',

    [string] $BackupPath,

    [switch] $ExportSettings,

    [ValidateSet('JSON', 'INI', 'Both')]
    [string] $ExportFormat = 'Both',

    [switch] $AdminUIINI,

    # Approve in advance every service restart the requested change causes
    # (the restart notice is printed, not prompted). Shared by every set.
    [switch] $ApproveRestart,

    [string] $LogPath,
    [int]    $ExpiryWarningDays = 30,
    [int]    $AdminPort = 9443,
    [switch] $SkipCertificateCheck
)

# Single source of truth for the version shown by -Help and the audit log.
$script:ScriptVersion = '1.09'

# ============================================================
#  Quick-reference help (-Help switch)
# ============================================================
if ($Help) {
    # Every line targets ≤ 79 chars for a standard 80-column terminal.
    #   Box top/bottom : ╔ + ═×77 + ╗                         = 79 chars
    #   Box content    : ║  + text.PadRight(73) +   ║         = 79 chars
    #   Separator      : 2 spaces + ─×75                       = 77 chars
    #   Two-column row : 2 spaces + left.PadRight(28) + space  = 31 chars prefix
    #                    right column max                       = 48 chars
    #                    total                                  ≤ 79 chars

    $sep  = '  ' + ('─' * 75)
    $titl = 'UAG Certificate Manager — Get-UAGServerCertificate.ps1'   # 54 chars
    $fill = ' ' * (73 - $titl.Length)                                  # 19 spaces

    Write-Host ""
    Write-Host ('╔' + ('═' * 77) + '╗') -ForegroundColor Cyan
    Write-Host "║  $titl$fill  ║"        -ForegroundColor Cyan
    Write-Host ('╚' + ('═' * 77) + '╝') -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Inspect, back up, export or update SSL certificates on Omnissa UAG." -ForegroundColor White
    Write-Host "  Author: Dean Flaming and Claude Code" -ForegroundColor DarkGray
    Write-Host "  Script Version: $script:ScriptVersion" -ForegroundColor DarkGray
    Write-Host "  Last Changed: 2026-12-21" -ForegroundColor DarkGray
    Write-Host "  v1.09" -ForegroundColor DarkGray
    Write-Host "    Security: HTTP redirects are never followed, so keys, passwords and" -ForegroundColor DarkGray
    Write-Host "      session cookies stay with the appliance; a redirect is a failure" -ForegroundColor DarkGray
    Write-Host "      (an expired SAML session is the usual cause)" -ForegroundColor DarkGray
    Write-Host "    Fixed deployment INI: the real dsComplianceOS value, ipMode2, and" -ForegroundColor DarkGray
    Write-Host "      static IPv6 prefixes as v6ipprefixN, the name uagdeploy reads" -ForegroundColor DarkGray
    Write-Host "  v1.08 (verified live on UAG 26.09)" -ForegroundColor DarkGray
    Write-Host "    -Quiesce / -Unquiesce poll the stats until the change shows (<= 5 min)" -ForegroundColor DarkGray
    Write-Host "      and print the settled status instead of the pre-change one" -ForegroundColor DarkGray
    Write-Host "    Certificate Inventory: one OutboundProxy:<name> heading per proxy" -ForegroundColor DarkGray
    Write-Host "    SEG / Content Gateway sections as the 2609 admin UI writes them: the" -ForegroundColor DarkGray
    Write-Host "      UEM configuration ID first (cgConfigId, the key uagdeploy reads), no" -ForegroundColor DarkGray
    Write-Host "      enable flag, [AirWatchContentGateway]; byte-exact on a 2609 export" -ForegroundColor DarkGray
    Write-Host "  v1.07 (verified live on UAG 26.09)" -ForegroundColor DarkGray
    Write-Host "    -AdminUIINI writes [SAMLServiceProviderMetadata] like the 2609 admin UI" -ForegroundColor DarkGray
    Write-Host "      (between [SSLCertAdmin] and [IDPExternalMetadataN], empty metadataXmlN=" -ForegroundColor DarkGray
    Write-Host "      pointer, side file still written); default export moved to match" -ForegroundColor DarkGray
    Write-Host "    -AdminUIINI writes no BOM on 2609 and later (the 2609 UI export has none)" -ForegroundColor DarkGray
    Write-Host "    Help text brought up to date" -ForegroundColor DarkGray
    Write-Host "  v1.06 (verified live on UAG 26.09)" -ForegroundColor DarkGray
    Write-Host "    Added SAML metadata backup with -BackupPath: external IdP metadata," -ForegroundColor DarkGray
    Write-Host "      uploaded SP metadata, the UAG's own IdP metadata and, with" -ForegroundColor DarkGray
    Write-Host "      -SamlSpHostName, the generated SP metadata per SAML service" -ForegroundColor DarkGray
    Write-Host "    Added [SAMLServiceProviderMetadata] + side files to the deploy INI;" -ForegroundColor DarkGray
    Write-Host "      the SP list comes from /v1/config/sp-metadata when the aggregate" -ForegroundColor DarkGray
    Write-Host "      leaves it empty (never needed live: the aggregate carries the list)" -ForegroundColor DarkGray
    Write-Host "  v1.05 (verified live on UAG 26.06 and 26.09)" -ForegroundColor DarkGray
    Write-Host "    Added Certificate Inventory block: every cert location (Get mode)" -ForegroundColor DarkGray
    Write-Host "    Added trust-store writes (-AddTrustedCert, X.509 CA, SecurID cert)" -ForegroundColor DarkGray
    Write-Host "      incl. Outbound Proxy (PUT /v1/config/proxy; live on 2609, no restart)" -ForegroundColor DarkGray
    Write-Host "    Added blob side files: trusted certs, IdP metadata XML, SSH keys" -ForegroundColor DarkGray
    Write-Host "    Added restart notice + prompt before any change that restarts a" -ForegroundColor DarkGray
    Write-Host "      service (Pipeline included); -ApproveRestart answers it" -ForegroundColor DarkGray
    Write-Host "    Added the Certificate Inventory + PEM backups to the Pipeline" -ForegroundColor DarkGray
    Write-Host "      backup step; one timestamp per run on every backup file" -ForegroundColor DarkGray
    Write-Host "    Fixed -BackupPath PEM files (real newlines); cert inventory backup" -ForegroundColor DarkGray
    Write-Host "    Fixed deployment INI: SEG / Content Gateway sections are now the" -ForegroundColor DarkGray
    Write-Host "      [AirwatchSecureEmailGateway] / [AirWatchContentGateway] uagdeploy" -ForegroundColor DarkGray
    Write-Host "      reads; UEM settle window 60 -> 90 s; no-op wording; export labels" -ForegroundColor DarkGray
    Write-Host "  v1.04 (verified live on UAG 25.03 and 26.06)" -ForegroundColor DarkGray
    Write-Host "    Added 2606 admin-UI INI export parity (SSH, syslog, IdP, SNMP, quotes)" -ForegroundColor DarkGray
    Write-Host "    Added INI side files for multi-line values (Blast/Tunnel proxy PEM)" -ForegroundColor DarkGray
    Write-Host "    Added SEG SSL certificate report + rotation (-Interface SEG|All)" -ForegroundColor DarkGray
    Write-Host "    Added -LockConfig/-UnlockConfig -Service (UEM configuration lock)" -ForegroundColor DarkGray
    Write-Host "    Added Configuration Lock state in Get mode; 2606 restart handling" -ForegroundColor DarkGray
    Write-Host "    Fixed -Pipeline without -WithQuiesce: waits for the 9443 API restart" -ForegroundColor DarkGray
    Write-Host "    Fixed SAML auth crash on a browser error page; audit-log version" -ForegroundColor DarkGray
    Write-Host "  v1.03" -ForegroundColor DarkGray
    Write-Host "    Added UAG version detection + version-aware certificate notes" -ForegroundColor DarkGray
    Write-Host "    Added Blast/Tunnel Proxy Certificate state reporting (Get mode)" -ForegroundColor DarkGray
    Write-Host "  Earlier" -ForegroundColor DarkGray
    Write-Host "    Added INI export with real sections, drop-in for PowerShell uagdeploy" -ForegroundColor DarkGray
    Write-Host "    Added -Pipeline automated rotation workflow with live H:MM timer" -ForegroundColor DarkGray
    Write-Host "    Added -WithQuiesce, -DrainTimeoutMinutes, -ForceUpdate, overall cap" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  PowerShell Version: 7.0 or later required" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  WARNING: This script is not officially supported and is provided" -ForegroundColor Red
    Write-Host "  without warranty or guarantee of any kind. You assume full" -ForegroundColor Red
    Write-Host "  responsibility for any damage or data loss. Use at your own risk!" -ForegroundColor Red
    Write-Host ""

    # ── AUTHENTICATION ─────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  AUTHENTICATION  (choose one — applies to every mode)" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '-SamlAuth',               'SSO/SAML via browser (no local password needed)')
    Write-Host ("  {0,-28} {1}" -f '-AdminCredential <cred>',  'UAG local admin password (no browser needed)')
    Write-Host ""

    # ── OPERATION ──────────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  OPERATION  (default = Get/Read; add cert params to Update)" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '(no cert params)',             'Cert details, days to expiry, UAG version,')
    Write-Host ("  {0,-28} {1}" -f '',                             '  proxy-cert / SEG cert / config-lock state')
    Write-Host ("  {0,-28} {1}" -f '-CertChainPemPath <path>  +',  'Update: replace cert via PEM files')
    Write-Host  "  -PrivateKeyPemPath <path>"
    Write-Host ("  {0,-28} {1}" -f '-PfxPath <path>',              'Update: replace cert via PFX/PKCS#12')
    Write-Host ("  {0,-28} {1}" -f '  [PFX password prompted]',    'Entered securely at runtime')
    Write-Host ("  {0,-28} {1}" -f '  [-PfxAlias <alias>]',        'Optional: specific entry alias in PFX')
    Write-Host ("  {0,-28} {1}" -f '-Interface SEG|All',           'Also/only the SEG SSL certificate (PFX)')
    Write-Host ("  {0,-28} {1}" -f '  [-SegPfxPath <file>]',       'Different PFX for the SEG (def: -PfxPath)')
    Write-Host ("  {0,-28} {1}" -f '  [-SegPfxAlias <alias>]',     'Entry alias inside the SEG PFX')
    Write-Host ""

    # ── BROWSER ────────────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  BROWSER  (requires -SamlAuth)" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '-Browser <name>',          'Chrome, Edge, Firefox, Chromium, or Safari')
    Write-Host ("  {0,-28} {1}" -f '  Chrome / Edge',           'Full CDP support — recommended')
    Write-Host ("  {0,-28} {1}" -f '  Firefox',                 'Experimental CDP; requires geckodriver:')
    Write-Host ("  {0,-28} {1}" -f '    macOS :',               'brew install geckodriver')
    Write-Host ("  {0,-28} {1}" -f '    Windows :',             'github.com/mozilla/geckodriver/releases')
    Write-Host ("  {0,-28} {1}" -f '  Chromium',                'Brave, Arc, Vivaldi, Opera (Chromium-family)')
    Write-Host ("  {0,-28} {1}" -f '  Safari',                  'macOS only — WebDriver; known issues')
    Write-Host ("  {0,-28} {1}" -f '  (omit -Browser)',         'auto-detects: Chrome → Edge → Firefox → Safari')
    Write-Host ""

    # ── OPTIONS ────────────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  OPTIONS" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '-UagHost <host>',              '[REQUIRED] UAG management hostname/IP')
    Write-Host ("  {0,-28} {1}" -f '-Interface <name>',            'Internet|Admin|Both|SEG|All (def: Both)')
    Write-Host ("  {0,-28} {1}" -f '-BackupPath <dir>',            'Save PEM chains + cert inventory (Get/')
    Write-Host ("  {0,-28} {1}" -f '',                             '  Pipeline; not with a standalone update)')
    Write-Host ("  {0,-28} {1}" -f '-ExportSettings',              'Export all UAG settings (needs -BackupPath)')
    Write-Host ("  {0,-28} {1}" -f '  [-ExportFormat <fmt>]',      'JSON|INI|Both — default: Both')
    Write-Host ("  {0,-28} {1}" -f '  [-AdminUIINI]',              'Byte-exact admin-UI INI (default: deploy')
    Write-Host ("  {0,-28} {1}" -f '',                             '  INI for uagdeploy; blobs -> side files)')
    Write-Host ("  {0,-28} {1}" -f '-ExpiryWarningDays <n>',       'Warn threshold in days (default: 30)')
    Write-Host ("  {0,-28} {1}" -f '-NoInventory',                 'Skip the Certificate Inventory block (Get)')
    Write-Host ("  {0,-28} {1}" -f '',                             'Default: every cert location is listed')
    Write-Host ("  {0,-28} {1}" -f '-SamlSpHostName <host>',       'With -BackupPath: also save the SP metadata')
    Write-Host ("  {0,-28} {1}" -f '',                             '  the UAG generates for this external host')
    Write-Host ("  {0,-28} {1}" -f '-AdminPort <port>',            'Management port (default: 9443)')
    Write-Host ("  {0,-28} {1}" -f '-SkipCertificateCheck',        'Skip TLS validation for UAG REST calls')
    Write-Host ("  {0,-28} {1}" -f '',                             'Also: --ignore-certificate-errors to')
    Write-Host ("  {0,-28} {1}" -f '',                             'Chrome/Edge/Chromium (not Firefox/Safari)')
    Write-Host ("  {0,-28} {1}" -f '-Quiesce',                     'Enable quiesce mode (drain new connections)')
    Write-Host ("  {0,-28} {1}" -f '-Unquiesce',                   'Disable quiesce mode (return to service)')
    Write-Host ("  {0,-28} {1}" -f '-LockConfig -Service <svc>',   'Lock Tunnel|SEG|ContentGateway config')
    Write-Host ("  {0,-28} {1}" -f '',                             '  against UEM console pushes')
    Write-Host ("  {0,-28} {1}" -f '-UnlockConfig -Service <svc>', 'Unlock + re-initialise (UEM updates apply)')
    Write-Host ("  {0,-28} {1}" -f '  [-NoReinitialize]',          'Unlock without restarting the service')
    Write-Host ("  {0,-28} {1}" -f '  [-RestartWaitMinutes <n>]',  'Cap per wait for RUNNING (default: 5)')
    Write-Host ("  {0,-28} {1}" -f '',                             '  2606: any lock change restarts the')
    Write-Host ("  {0,-28} {1}" -f '',                             '  gateway ~30 s later; the tool waits')
    Write-Host ("  {0,-28} {1}" -f '-ApproveRestart',              'Answer the restart notice Yes in advance')
    Write-Host ("  {0,-28} {1}" -f '',                             '  (unattended runs, -Pipeline); default:')
    Write-Host ("  {0,-28} {1}" -f '',                             '  prompt [y/N] before credentials / SSO')
    Write-Host ("  {0,-28} {1}" -f '-AddTrustedCert <file>',       'Add/replace a Trusted Certificate (PEM or DER)')
    Write-Host ("  {0,-28} {1}" -f '  -TrustedCertTarget <t>',     'Horizon|ReverseProxy|Tunnel|SEG|ContentGateway')
    Write-Host ("  {0,-28} {1}" -f '',                             '|ApplianceUpdates|OutboundProxy')
    Write-Host ("  {0,-28} {1}" -f '  [-TrustedCertName <n>]',     'Entry name (default: the certificate file name)')
    Write-Host ("  {0,-28} {1}" -f '  [-ReverseProxyInstance <i>]','Reverse Proxy instanceId (target ReverseProxy)')
    Write-Host ("  {0,-28} {1}" -f '  [-OutboundProxyName <n>]',   'Outbound Proxy name (target OutboundProxy)')
    Write-Host ("  {0,-28} {1}" -f '-RemoveTrustedCert <name>',    'Remove a Trusted Certificate entry by name')
    Write-Host ("  {0,-28} {1}" -f '',                             'Tunnel|SEG|ContentGateway: waits for RUNNING')
    Write-Host ("  {0,-28} {1}" -f '',                             'before and after the write (-RestartWaitMinutes)')
    Write-Host ("  {0,-28} {1}" -f '-X509CaCertPemPath <file>',    'Add CA cert(s) to the X.509 cert-auth CA list')
    Write-Host ("  {0,-28} {1}" -f '-RemoveX509CaCert <spec>',     'Remove a CA: SHA-256/SHA-1, Subject or CN')
    Write-Host ("  {0,-28} {1}" -f '',                             '(with -X509CaCertPemPath = one-PUT replace)')
    Write-Host ("  {0,-28} {1}" -f '-SecurIdCertPemPath <file>',   'Replace the RSA SecurID server certificate')
    Write-Host ("  {0,-28} {1}" -f '-LogPath <dir>',               'Log directory (default: script folder)')
    Write-Host ("  {0,-28} {1}" -f '',                             'Log file: UAGCertManager.log (appended)')
    Write-Host ("  {0,-28} {1}" -f '-Help',                        'Show this quick-reference')
    Write-Host ""

    # ── PIPELINE ───────────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  PIPELINE MODE  (up to 8 rotation steps in one command)" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '-Pipeline',                  'Automated: read → backup (chains, cert')
    Write-Host ("  {0,-28} {1}" -f '',                           '  inventory, settings) → quiesce → drain')
    Write-Host ("  {0,-28} {1}" -f '',                           '  → update → SEG → unquiesce → verify')
    Write-Host ("  {0,-28} {1}" -f '',                           '  (requires cert params: -PfxPath or PEM)')
    Write-Host ("  {0,-28} {1}" -f '-WithQuiesce',               'Quiesce before update; unquiesce after')
    Write-Host ("  {0,-28} {1}" -f '-DrainTimeoutMinutes <n>',   'Wait N min for sessions to drain (def: 45)')
    Write-Host ("  {0,-28} {1}" -f '-ForceUpdate',               'Force update after drain timeout even if')
    Write-Host ("  {0,-28} {1}" -f '',                           '  sessions remain  (requires -WithQuiesce)')
    Write-Host ("  {0,-28} {1}" -f '-OverallTimeoutMinutes <n>', 'Hard cap on entire pipeline (0 = no limit)')
    Write-Host ("  {0,-28} {1}" -f '-UnquiesceWaitMinutes <n>',  'Minutes to wait for mgmt API recovery')
    Write-Host ("  {0,-28} {1}" -f '',                           '  after cert update  (default: 5)')
    Write-Host ("  {0,-28} {1}" -f '-ApproveRestart',            'Skip the restart prompt (the 9443 restart')
    Write-Host ("  {0,-28} {1}" -f '',                           '  is part of every Admin-interface apply)')
    Write-Host ""

    # ── VERSION NOTES ──────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  UAG RELEASE NOTES  (the tool reads the version and adapts its advice)" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host ("  {0,-28} {1}" -f '2606 and later',             'Session-preserving rotation: run -Pipeline')
    Write-Host ("  {0,-28} {1}" -f '',                           '  without -WithQuiesce; listener stays up')
    Write-Host ("  {0,-28} {1}" -f '2603 and earlier',           'Keep -WithQuiesce (503 while quiesced)')
    Write-Host ("  {0,-28} {1}" -f '2512 and later',             'Multi-cert/SNI on 443 only; Blast 8443')
    Write-Host ("  {0,-28} {1}" -f '',                           '  still one cert — use a wildcard/SAN')
    Write-Host ("  {0,-28} {1}" -f 'Exports',                    'Deploy from the default INI; -AdminUIINI')
    Write-Host ("  {0,-28} {1}" -f '',                           '  matches the admin UI byte for byte')
    Write-Host ""

    # ── EXAMPLES ───────────────────────────────────────────────────────────
    Write-Host $sep
    Write-Host "  EXAMPLES" -ForegroundColor Yellow
    Write-Host $sep
    Write-Host "  # Read certs — SAML auth, auto-detect browser"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Read certs — SAML auth, prefer Chrome"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -Browser Chrome" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Read certs — local admin password"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com ``" -ForegroundColor DarkCyan
    Write-Host "      -AdminCredential (Get-Credential admin)" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Back up certs + export settings (JSON + deployment INI, side files)"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -BackupPath ./Backups -ExportSettings -ExportFormat Both" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Byte-exact admin-UI INI export only (baseline / compare)"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag3.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -BackupPath ./Backups -ExportSettings -ExportFormat INI -AdminUIINI" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Update via PFX — SAML auth (back up first in a separate Get run)"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -PfxPath ./uag.pfx" -ForegroundColor DarkCyan
    Write-Host "  (PFX password is prompted securely at runtime)" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  # Update via PEM — local admin password, Internet interface only"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com ``" -ForegroundColor DarkCyan
    Write-Host "      -AdminCredential (Get-Credential admin) -Interface Internet ``" -ForegroundColor DarkCyan
    Write-Host "      -CertChainPemPath ./fullchain.pem -PrivateKeyPemPath ./privkey.pem" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # SEG SSL certificate only / both interfaces + SEG with its own PFX"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost seg1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -Interface SEG -PfxPath ./seg.pfx" -ForegroundColor DarkCyan
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost seg1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -Interface All -PfxPath ./uag.pfx -SegPfxPath ./seg.pfx" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Full pipeline — SAML, quiesce, backup + export, PFX update, verify"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -Pipeline -WithQuiesce -PfxPath ./uag.pfx ``" -ForegroundColor DarkCyan
    Write-Host "      -BackupPath /tmp/backups -ExportSettings" -ForegroundColor DarkCyan
    Write-Host "  (PFX password is prompted securely at runtime)" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  # Pipeline — 30-min cap, force if sessions remain at timeout"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag1.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -Pipeline -WithQuiesce -ForceUpdate ``" -ForegroundColor DarkCyan
    Write-Host "      -OverallTimeoutMinutes 30 -PfxPath ./uag.pfx" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # UAG 2606+: session-preserving rotation, no quiesce, listener stays up"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag2.example.com ``" -ForegroundColor DarkCyan
    Write-Host "      -AdminCredential (Get-Credential admin) -Pipeline ``" -ForegroundColor DarkCyan
    Write-Host "      -PfxPath ./uag.pfx -BackupPath ./Backups -ExportSettings" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Lock the Tunnel config against UEM console pushes; unlock + re-init"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag3.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -LockConfig -Service Tunnel" -ForegroundColor DarkCyan
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag3.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -UnlockConfig -Service Tunnel" -ForegroundColor DarkCyan
    Write-Host ""
    Write-Host "  # Trusted Certificates: add to the vCenter reverse proxy, then remove"
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag3.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -AddTrustedCert ./corp-root-ca.pem -TrustedCertTarget ReverseProxy ``" -ForegroundColor DarkCyan
    Write-Host "      -ReverseProxyInstance vCenter" -ForegroundColor DarkCyan
    Write-Host "  .\Get-UAGServerCertificate.ps1 -UagHost uag3.example.com -SamlAuth ``" -ForegroundColor DarkCyan
    Write-Host "      -RemoveTrustedCert corp-root-ca.pem -TrustedCertTarget ReverseProxy ``" -ForegroundColor DarkCyan
    Write-Host "      -ReverseProxyInstance vCenter" -ForegroundColor DarkCyan
    Write-Host ""
    return
}

# ============================================================
#  Script setup
# ============================================================
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw ("This script requires PowerShell 7 or later. " +
           "Your version is $($PSVersionTable.PSVersion). " +
           "Download pwsh from: https://github.com/PowerShell/PowerShell")
}

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$baseUrl = "https://${UagHost}:${AdminPort}/rest"

# Redirects are never followed on a call to the appliance. PowerShell 7
# repeats a redirected PUT with its whole body (private key, PFX password)
# and a custom Cookie header on whatever host the redirect names; a 3xx is
# therefore an error here. The usual cause is an expired SAML session.
$irmCommon = @{ ContentType = 'application/json'; MaximumRedirection = 0 }
if ($SkipCertificateCheck) {
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $irmCommon['SkipCertificateCheck'] = $true
    } else {
        Add-Type -TypeDefinition @"
            using System.Net;
            using System.Security.Cryptography.X509Certificates;
            public class TrustAll : ICertificatePolicy {
                public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
            }
"@ -ErrorAction SilentlyContinue
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAll
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    }
}

# Shared state for CDP WebSocket, cookie-based auth, PFX password, and logging
$script:_cdpWs          = $null
$script:_cdpId          = 0
$script:_cookieAuthHdrs = $null   # set when SAML cookie auth is used instead of JWT
$script:_pfxPassword    = $null   # populated on first PFX update; reused for both entities
$script:_logFile        = $null   # set during main execution init
$script:_logStart       = $null   # session start time for duration calculation
$script:_certInventory     = $null   # v1.05 Get-mode certificate inventory records
$script:_serverCertRecords = @()     # v1.05 server-cert records collected in the entity loop
$script:_runStamp          = $null   # one yyyyMMdd-HHmmss stamp per run, shared by every backup file
$script:_trustWrites       = 0       # trust-store PUTs issued this run (0 = nothing was written)

# ============================================================
#  Authentication functions
# ============================================================
function Get-UagJwt {
    param([pscredential] $Credential)
    $body = @{
        username = $Credential.UserName
        password = $Credential.GetNetworkCredential().Password
        refreshTokenExpiryInHours = 3
    } | ConvertTo-Json

    $response = $null
    try {
        $response = Invoke-RestMethod -Method Post -Uri "$baseUrl/v1/jwt/login" -Body $body @irmCommon
    } catch {
        $msg = $_.Exception.Message
        $sc  = $null
        try { $sc = [int]$_.Exception.Response.StatusCode } catch { }

        if ($sc -in @(401, 403) -or $msg -match '401|403|Unauthorized|Forbidden') {
            throw "Incorrect username or password for '$($Credential.UserName)' on '${UagHost}'."
        }
        if ($sc -eq 302 -or $msg -match '302|redirect|Found' -or $_.FullyQualifiedErrorId -match 'Redirect') {
            throw ("'${UagHost}' redirected the login to SAML. " +
                   "This UAG requires SSO — use -SamlAuth instead of -AdminCredential.")
        }
        if ($msg -match 'No such host|Unable to connect|connection refused|timed.out|NameResolution|Could not resolve') {
            throw "Cannot connect to '${UagHost}' on port ${AdminPort}. Check the hostname and network connectivity."
        }
        throw "Login request to '${UagHost}' failed: $msg"
    }

    if (-not $response -or -not $response.PSObject.Properties['accessToken']) {
        throw ("'${UagHost}' did not return an auth token. " +
               "If this UAG uses SAML login, use -SamlAuth. Otherwise verify the admin credentials.")
    }
    Write-Log 'ACTION' "Authenticated via local credential — user: $($Credential.UserName)"
    $response.accessToken
}

function Invoke-UagJwtLogout {
    param([string] $Token)
    if ($script:_cookieAuthHdrs) { return }
    if ([string]::IsNullOrWhiteSpace($Token)) { return }
    try {
        Invoke-RestMethod -Method Delete -Uri "$baseUrl/v1/jwt/invalidate" `
            -Headers @{ Authorization = "Bearer $Token" } @irmCommon | Out-Null
    } catch {
        Write-Warning "JWT invalidate failed: $($_.Exception.Message)"
    }
}

function Invoke-UagReAuth {
    # Called when the UAG management API restarts after a cert push and
    # invalidates the existing session token or SAML cookie.
    # Returns a new JWT (password auth) or '' (SAML — updates $script:_cookieAuthHdrs).
    if ($isSaml) {
        $script:_cookieAuthHdrs = $null
        Get-UagJwtViaSaml   # side-effect: sets $script:_cookieAuthHdrs
    } else {
        Get-UagJwt -Credential $AdminCredential
    }
}

# ============================================================
#  GET-mode functions
# ============================================================
function Get-CertDetails {
    param([string] $Token, [string] $TargetEntity)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    Invoke-RestMethod -Method Get `
        -Uri "$baseUrl/v1/config/certs/ssl/details/$TargetEntity" `
        -Headers $hdrs @irmCommon
}

function Get-CertRaw {
    param([string] $Token, [string] $TargetEntity)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    Invoke-RestMethod -Method Get `
        -Uri "$baseUrl/v1/config/certs/ssl/$TargetEntity" `
        -Headers $hdrs @irmCommon
}

function Format-CertReport {
    param($Details, [string] $TargetEntity, [string] $DisplayName, [int] $WarnDays)

    Write-Host ""
    Write-Host ("=" * 72) -ForegroundColor DarkGray
    Write-Host "$DisplayName Certificate" -ForegroundColor Cyan
    Write-Host ("=" * 72) -ForegroundColor DarkGray

    $props = $Details.PSObject.Properties.Name
    foreach ($p in $props) {
        $val = $Details.$p
        if ($null -eq $val) { continue }
        if ($val -is [System.Collections.IEnumerable] -and -not ($val -is [string])) {
            $val = ($val | ForEach-Object { $_ }) -join ', '
        }
        $crValue = '{0}' -f $val
        $crFirst = '{0,-28} : ' -f $p
        $crCont  = ' ' * $crFirst.Length
        foreach ($wl in (Format-WrapText -Text $crValue -Width 72 `
                            -FirstPrefix $crFirst -ContinuationPrefix $crCont)) {
            Write-Host $wl
        }
    }

    $notAfterRaw =
        $Details.PSObject.Properties['notAfter']?.Value    ??
        $Details.PSObject.Properties['validTo']?.Value     ??
        $Details.PSObject.Properties['expiryDate']?.Value  ??
        $Details.PSObject.Properties['Expiry']?.Value      ??
        $Details.PSObject.Properties['validity']?.Value

    if ($notAfterRaw) {
        try {
            $notAfter = [datetime]$notAfterRaw
            $daysLeft = [int]($notAfter - (Get-Date)).TotalDays
            $color = if ($daysLeft -lt 0) { 'Red' }
                     elseif ($daysLeft -le $WarnDays) { 'Yellow' }
                     else { 'Green' }
            Write-Host ""
            Write-Host ("  -> {0} day(s) until expiry" -f $daysLeft) -ForegroundColor $color
        } catch { }
    }
}

# Normalise a certificate value as the UAG REST API hands it over into real
# PEM text: real newlines, LF only, no BOM, exactly one trailing newline.
# Three shapes occur: a string with real newlines (what /config/settings
# returns for proxyBlastPemCert), a string with CRLF,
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

# Remove any private-key block from PEM text. Backups and exports written by
# this tool only ever contain PUBLIC certificates; a key never reaches disk.
function Remove-PemPrivateKey {
    param([string] $Pem)
    if ([string]::IsNullOrEmpty($Pem)) { return '' }
    $clean = $Pem -replace '(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----\n?', ''
    return $clean
}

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

# ============================================================
#  SAML metadata backup (v1.06): every metadata document the
#  appliance holds, saved as XML files under -BackupPath
# ============================================================
function Invoke-UagXmlGet {
    # GET $baseUrl/<Path> expecting a SAML metadata document (the text/xml
    # and application/xml endpoints: /v1/config/sp-metadata/<name>,
    # /v1/config/idp-metadata, /v1/config/sp-ext-metadata/...). Returns the
    # document text, or $null when the call fails, redirects (a followed
    # 302 lands on the SAML login page, never on a document; redirects are
    # not followed) or the body is not SAML 2.0 metadata. Never throws.
    param([string] $Token, [string] $Path)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs.Clone() }
            else { @{ Authorization = "Bearer $Token" } }
    $hdrs['Accept'] = 'application/xml, text/xml'
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/$Path"; Headers = $hdrs
                      MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        $r = Invoke-WebRequest @reqArgs
        if ([int]$r.StatusCode -lt 200 -or [int]$r.StatusCode -ge 300) { return $null }
        $text = if ($r.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Content) }
                else { [string]$r.Content }
        $text = $text.TrimStart([char]0xFEFF).Trim()
        if (-not $text.StartsWith('<')) { return $null }
        if ($text -notmatch 'urn:oasis:names:tc:SAML:2\.0:metadata') { return $null }
        return $text
    } catch { return $null }
}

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

# ============================================================
#  Logging
# ============================================================
function Write-Log {
    param(
        [string] $Level   = 'INFO',
        [string] $Message
    )
    if (-not $script:_logFile) { return }
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Add-Content -LiteralPath $script:_logFile `
                -Value ("$ts  $($Level.PadRight(6))  $Message") `
                -Encoding UTF8
}

# ============================================================
#  UAG full settings export
# ============================================================
function Get-UagAllSettings {
    param([string] $Token)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/settings"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        return Invoke-RestMethod @reqArgs
    } catch {
        return $null
    }
}

function Get-UagSystemSettings {
    # GET /rest/v1/config/system — the SystemSettings object on its own. On
    # 2606 the aggregate /config/settings omits the SSH settings the admin-UI
    # INI export carries (sshEnabled, sshInterface, sshPort, ...); this call
    # is where they come from. Best-effort; $null on any failure.
    param([string] $Token)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/system"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        return Invoke-RestMethod @reqArgs
    } catch {
        return $null
    }
}

function Get-UagAuthMethodSettings {
    # GET /rest/v1/config/authmethod/<method> (certificate-auth, securid-auth,
    # radius-auth). These objects are NOT part of the /config/settings
    # aggregate (its authMethodSettingsList carries names only). Best-effort:
    # $null quietly on 404 (method not configured), any other failure, or
    # an empty body. Modelled on Get-UagSystemSettings.
    param(
        [string] $Token,
        [ValidateSet('certificate-auth', 'securid-auth', 'radius-auth')]
        [string] $Method
    )
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/authmethod/$Method"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        $r = Invoke-RestMethod @reqArgs
        if ($null -eq $r -or $r -is [string]) { return $null }
        return $r
    } catch {
        return $null
    }
}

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

# SAML binding as the deploy INI expects it: the REST API returns HTTP-POST /
# HTTP-ARTIFACT, the admin-UI export writes POST / ARTIFACT and the 2606
# uagdeploy module rejects anything else (ValidateIdpBindingType).
function ConvertTo-UagIniBindingType {
    param($Value)
    $v = [string]$Value
    if ($v -match '^(?i)HTTP-(POST|ARTIFACT)$') { return $Matches[1].ToUpper() }
    return $v
}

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

# ============================================================
#  UAG live statistics
# ============================================================
function Get-UagQuiesceMode {
    param([string] $Token)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/system"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        return (Invoke-RestMethod @reqArgs).quiesceMode
    } catch { return $null }
}

function Set-UagQuiesceMode {
    param([string] $Token, [bool] $Enable)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    $sArgs = @{ Headers = $hdrs; ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
    if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) { $sArgs['SkipCertificateCheck'] = $true }

    # GET the full config first, modify only quiesceMode, PUT the whole object back.
    # A partial PUT (sending just quiesceMode) resets fields such as
    # allowedHostHeaderValues to defaults and breaks hostname-based access.
    $sys  = Invoke-RestMethod -Method Get  -Uri "$baseUrl/v1/config/system" @sArgs
    $hash = @{}
    $sys.PSObject.Properties | ForEach-Object { $hash[$_.Name] = $_.Value }
    $hash['quiesceMode'] = $Enable
    Invoke-RestMethod -Method Put -Uri "$baseUrl/v1/config/system" @sArgs `
                      -Body ($hash | ConvertTo-Json -Depth 10) | Out-Null
}

# v1.08: a standalone -Quiesce / -Unquiesce used to print the PRE-change status
# and exit; the overall status lags the flag (the flag flips at once, the
# status word can take up to five minutes to follow, as seen on 2609), so
# a fresh appliance needed several runs before it
# showed RUNNING. Poll until the flag reads back as requested AND the overall
# status shows it (RUNNING after an un-quiesce, QUIESCE after a quiesce: the
# word a quiesced 2609 appliance reports in overAllStatus/status), then
# print the settled stats. The window matches the
# Pipeline's -UnquiesceWaitMinutes default (5 min, a Pipeline-only knob).
# Returns the last stats object (or $null) so the caller can log it.
function Wait-UagQuiesceSettle {
    param([string] $Token, [bool] $Enable, [int] $TimeoutSeconds = 300, [int] $PollSeconds = 10)
    $want     = if ($Enable) { 'QUIESCE' } else { 'RUNNING' }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $started  = Get-Date
    $stats    = $null; $qMode = $null; $status = $null
    Write-Host "  Waiting for the appliance to settle ($want, up to ${TimeoutSeconds}s)..." -ForegroundColor DarkGray
    while ($true) {
        Start-Sleep -Seconds $PollSeconds
        $stats  = Get-UagStats       -Token $Token
        $qMode  = Get-UagQuiesceMode -Token $Token
        $status = if ($stats) { [string]($stats.overAllStatus.status ?? 'Unknown') } else { 'Unknown' }
        $el     = [int]((Get-Date) - $started).TotalSeconds
        $flagOk = ($null -ne $qMode) -and ($qMode -eq $Enable)
        $stOk   = ($status -eq $want)
        if ($flagOk -and $stOk) {
            Write-Host "  Settled after ${el}s: status $status, quiesce $(if ($qMode) { 'ENABLED' } else { 'disabled' })." `
                -ForegroundColor $(if ($Enable) { 'Yellow' } else { 'Green' })
            Write-Log 'INFO' "Quiesce change settled after ${el}s: status $status, quiesceMode $qMode"
            break
        }
        if ((Get-Date) -ge $deadline) {
            Write-Host ("  Not settled after ${el}s: status $status, quiesce " +
                        "$(if ($null -eq $qMode) { 'unknown' } elseif ($qMode) { 'ENABLED' } else { 'disabled' }). " +
                        "Re-run Get mode to re-check.") -ForegroundColor Yellow
            Write-Log 'WARN' "Quiesce change not settled after ${el}s: status $status, quiesceMode $qMode"
            break
        }
        Write-Host "  [${el}s]  status $status, quiesce $(if ($null -eq $qMode) { 'unknown' } elseif ($qMode) { 'ENABLED' } else { 'disabled' })  (polling every ${PollSeconds}s)" `
            -ForegroundColor DarkGray
    }
    if ($stats) { Write-Host ''; Format-UagStats -Stats $stats -QuiesceMode $qMode }
    return $stats
}

function Get-UagStats {
    param([string] $Token)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/monitor/stats"; Headers = $hdrs
                      MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        # Response is XML — use Invoke-WebRequest then cast so Content-Type mismatch doesn't block us
        $raw = Invoke-WebRequest @reqArgs
        return ([xml]$raw.Content).accessPointStatusAndStats
    } catch {
        return $null   # Stats are best-effort; never fail cert retrieval because of them
    }
}

function Format-WrapText {
    # Word-wrap $Text so no emitted line (prefix included) exceeds $Width. The
    # first line uses $FirstPrefix, continuations use $ContinuationPrefix (for a
    # hanging indent). A single token longer than the available width is
    # hard-broken so the width limit always holds (e.g. a 64-char SHA-256).
    # Returns an array of ready-to-print lines. StrictMode-safe; never throws.
    param(
        [string] $Text,
        [int]    $Width = 72,
        [string] $FirstPrefix = '',
        [string] $ContinuationPrefix = ''
    )
    $out   = [System.Collections.Generic.List[string]]::new()
    $cur   = ''
    $first = $true   # the pending line ($cur) is still the first line

    $words = @(("$Text" -replace '\s+', ' ').Trim() -split ' ' | Where-Object { $_ -ne '' })
    foreach ($w in $words) {
        $pfx   = if ($first) { $FirstPrefix } else { $ContinuationPrefix }
        $avail = [math]::Max(1, $Width - $pfx.Length)

        if ($w.Length -gt $avail) {
            # Flush the pending line, then hard-break the over-long token.
            if ($cur -ne '') { $out.Add($pfx + $cur); $cur = ''; $first = $false }
            $rem = $w
            while ($rem.Length -gt 0) {
                $pfx2   = if ($first) { $FirstPrefix } else { $ContinuationPrefix }
                $avail2 = [math]::Max(1, $Width - $pfx2.Length)
                if ($rem.Length -le $avail2) { $out.Add($pfx2 + $rem); $rem = '' }
                else { $out.Add($pfx2 + $rem.Substring(0, $avail2)); $rem = $rem.Substring($avail2) }
                $first = $false
            }
            continue
        }

        $candidate = if ($cur -eq '') { $w } else { "$cur $w" }
        if ($candidate.Length -gt $avail -and $cur -ne '') {
            $out.Add($pfx + $cur); $first = $false; $cur = $w
        } else {
            $cur = $candidate
        }
    }
    if ($cur -ne '') {
        $pfx = if ($first) { $FirstPrefix } else { $ContinuationPrefix }
        $out.Add($pfx + $cur)
    }
    if ($out.Count -eq 0) { $out.Add($FirstPrefix) }
    return ,$out.ToArray()
}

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

function Get-UagCertVersionNotes {
    # Version-aware certificate guidance. Input: the object from Get-UagVersion
    # (or $null). Returns an array of note strings (advisory only — never
    # changes cert behaviour). Keyed off the YYMM release integer.
    param($VersionInfo)

    $notes = @()

    # Applies to every release: the Blast/Tunnel Proxy Certificate is a
    # DISTINCT, optional per-edge-service setting — not the server cert.
    $notes += ('Blast/Tunnel Proxy Certificate (Horizon Settings) is a SEPARATE, ' +
               'optional per-edge-service value (proxyBlastPemCert / ' +
               'proxyTunnelPemCert + SHA-1/SHA-256 thumbprints): the leaf PEM ' +
               'cert of a load balancer or proxy in FRONT of the UAG, added to ' +
               'the Blast/Tunnel trust store so the thumbprint relayed to the ' +
               'client matches. It is NOT the Internet-interface server cert ' +
               'this tool rotates, and is unset by default (then client-facing ' +
               'Blast on 8443 uses the appliance server cert). Manage it in ' +
               'Horizon Settings.')

    if (-not $VersionInfo) {
        $notes += ('UAG release unknown (stats endpoint unavailable) — cannot ' +
                   'tailor further guidance by version.')
        return ,$notes
    }
    $rel = [int]$VersionInfo.Release

    if ($rel -lt 2512) {
        $notes += ("Release $($VersionInfo.Raw): single Internet-interface server " +
                   'cert (multi-cert/SNI was added in 2512). blastUrls/tunnelUrls ' +
                   'deploy INI keys are ignored before 2512 (UAG-12542).')
    } else {
        $notes += ("Release $($VersionInfo.Raw): multiple TLS certs (SNI) available " +
                   'on the Internet interface for Horizon + Web Reverse Proxy 443 ' +
                   'flows ONLY — Blast 8443 still serves one (default) cert, so ' +
                   'cover every Blast External URL with a wildcard/SAN cert.')
    }
    if ($rel -ge 2603) {
        $notes += ('Release >= 2603: multi-cert selection matches on SAN only (not ' +
                   'CN) — each hostname must be in the cert SAN. Default response ' +
                   'headers dropped X-XSS-Protection.')
    }
    if ($rel -ge 2606) {
        $notes += ('Release >= 2606: TLS cert replacement is session-preserving ' +
                   '(quiesce/drain less critical); ECC/ECDSA server certs supported ' +
                   'alongside RSA; OS is AlmaLinux 9.6 — re-apply SSH/idle-timeout ' +
                   'hardening after any upgrade.')
    }
    return ,$notes
}

function Get-UagProxyCertReport {
    # Inspect the Horizon (VIEW) edge service for the OPTIONAL Blast/Tunnel
    # Proxy Certificate values (proxyBlastPemCert / proxyTunnelPemCert) — a
    # per-edge-service cert SEPARATE from the end_user/admin server certs this
    # tool rotates. Returns an array of
    # [pscustomobject]{ Name; Field; Configured; Detail } (one per channel) or
    # $null when there is no Horizon edge service on this appliance. Best-effort;
    # never throws. All property access is StrictMode-safe.
    param($Settings)

    if (-not $Settings) { return $null }

    $eslProp = $Settings.PSObject.Properties['edgeServiceSettingsList']
    $esl     = if ($eslProp) { $eslProp.Value } else { $null }

    $view = $null
    foreach ($svc in (Get-UagListItems $esl)) {
        $idProp = $svc.PSObject.Properties['identifier']
        if ($idProp -and $idProp.Value -eq 'VIEW') { $view = $svc; break }
    }
    if (-not $view) { return $null }   # no Horizon edge service here

    $channels = @(
        @{ Name = 'Blast Proxy Certificate';  Cert = 'proxyBlastPemCert'
           T256 = 'proxyBlastSHA256Thumbprint';  T1 = 'proxyBlastSHA1Thumbprint' },
        @{ Name = 'Tunnel Proxy Certificate'; Cert = 'proxyTunnelPemCert'
           T256 = 'proxyTunnelSHA256Thumbprint'; T1 = 'proxyTunnelSHA1Thumbprint' }
    )

    $out = @()
    foreach ($ch in $channels) {
        $pem  = [string]($view.PSObject.Properties[$ch.Cert]?.Value)
        $t256 = [string]($view.PSObject.Properties[$ch.T256]?.Value)
        $t1   = [string]($view.PSObject.Properties[$ch.T1]?.Value)

        $configured = $false
        $detail     = 'Not configured — the appliance server cert is used here'

        if (-not [string]::IsNullOrWhiteSpace($pem)) {
            $configured = $true
            $detail     = 'configured'
            $x = $null
            try {
                $pemText = $pem -replace '\\n', "`n" -replace '\\047', "'"
                $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($pemText)
            } catch { $x = $null }
            if ($x) {
                $fp = try {
                    $x.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256)
                } catch { $x.Thumbprint }   # .Thumbprint is SHA-1
                $detail = "configured -> Subject: $($x.Subject); Expires: " +
                          "$($x.NotAfter.ToString('yyyy-MM-dd')); SHA-256: $fp"
            } elseif (-not [string]::IsNullOrWhiteSpace($t256)) {
                $detail = "configured -> SHA-256 thumbprint: $t256"
            } elseif (-not [string]::IsNullOrWhiteSpace($t1)) {
                $detail = "configured -> SHA-1 thumbprint: $t1"
            }
        } elseif (-not [string]::IsNullOrWhiteSpace($t256)) {
            $configured = $true
            $detail     = "configured (thumbprint only) -> SHA-256: $t256"
        } elseif (-not [string]::IsNullOrWhiteSpace($t1)) {
            $configured = $true
            $detail     = "configured (thumbprint only) -> SHA-1: $t1"
        }

        $out += [pscustomobject]@{
            Name = $ch.Name; Field = $ch.Cert; Configured = $configured; Detail = $detail
        }
    }
    return ,$out
}

function Get-UagSegCertReport {
    # Inspect the Secure Email Gateway (SEG) edge service for the OPTIONAL
    # locally uploaded SSL certificate (Admin UI: Secure Email Gateway
    # Settings → Add SSL Certificate: PFX/P12 + password + alias). The REST
    # API exposes pfxCertsThumbprint / pfxCertAlias; the PFX bytes and the
    # password are never shown here. Rotation: Update-SegCertPfx. Returns [pscustomobject]{ Name;
    # Configured; Detail } or $null when no SEG edge service exists.
    # Best-effort; never throws; StrictMode-safe.
    param($Settings)

    if (-not $Settings) { return $null }
    $eslProp = $Settings.PSObject.Properties['edgeServiceSettingsList']
    $esl     = if ($eslProp) { $eslProp.Value } else { $null }

    $seg = $null
    foreach ($svc in (Get-UagListItems $esl)) {
        $idProp = $svc.PSObject.Properties['identifier']
        if ($idProp -and $idProp.Value -eq 'SEG') { $seg = $svc; break }
    }
    if (-not $seg) { return $null }

    $thumb = [string]($seg.PSObject.Properties['pfxCertsThumbprint']?.Value)
    $alias = [string]($seg.PSObject.Properties['pfxCertAlias']?.Value)
    $pfx   = [string]($seg.PSObject.Properties['pfxCerts']?.Value)

    if ($thumb -or $pfx) {
        $d = 'Configured — PFX uploaded locally in SEG settings'
        if ($thumb) { $d += "; thumbprint $thumb" }
        if ($alias) { $d += "; alias '$alias'" }
        $d += '. Rotate it with -Interface SEG or All (-PfxPath / -SegPfxPath).'
        $cfg = $true
    } else {
        $d = ('Not configured — no local PFX; SEG uses the SSL certificate ' +
              'from the UEM MEM configuration (Email Settings).')
        $cfg = $false
    }
    [pscustomobject]@{ Name = 'SEG SSL Certificate'; Configured = $cfg; Detail = $d }
}

function Format-UagStats {
    param($Stats, $QuiesceMode)
    if (-not $Stats) { return }

    Write-Host ""
    Write-Host ("=" * 72) -ForegroundColor DarkGray
    Write-Host "UAG Live Status" -ForegroundColor Cyan
    Write-Host ("=" * 72) -ForegroundColor DarkGray

    # Overall status
    $status      = $Stats.overAllStatus.status
    $statusColor = if ($status -eq 'RUNNING') { 'Green' } elseif ($status) { 'Red' } else { 'DarkGray' }
    '{0,-28} : {1}' -f 'Overall Status', ($status ?? 'Unknown') | Write-Host -ForegroundColor $statusColor

    # Version and uptime
    if ($Stats.uagVersion) {
        $vInfo = Get-UagVersion -Stats $Stats
        $vDisp = if ($vInfo) { '{0}  (release {1})' -f $Stats.uagVersion, $vInfo.Release }
                 else        { [string]$Stats.uagVersion }
        '{0,-28} : {1}' -f 'UAG Version', $vDisp | Write-Host
    }
    if ($Stats.uptimeInMins) {
        $up = [int]$Stats.uptimeInMins
        $upStr = '{0}d {1}h {2}m' -f [math]::Floor($up / 1440), [math]::Floor(($up % 1440) / 60), ($up % 60)
        '{0,-28} : {1}' -f 'Uptime', $upStr | Write-Host
    }

    # Quiesce mode
    if ($null -ne $QuiesceMode) {
        $qLabel = if ($QuiesceMode) { 'ENABLED (draining — no new connections)' } else { 'Disabled' }
        $qColor = if ($QuiesceMode) { 'Yellow' } else { 'Green' }
        '{0,-28} : {1}' -f 'Quiesce Mode', $qLabel | Write-Host -ForegroundColor $qColor
    }

    # Connected users
    $authed = [int]($Stats.authenticatedSessionCount     ?? 0)
    $view   = [int]($Stats.authenticatedViewSessionCount ?? 0)
    '{0,-28} : {1}' -f 'Connected Users (auth)', $authed | Write-Host
    if ($view -gt 0) {
        '{0,-28} : {1}' -f '  Horizon View Sessions', $view | Write-Host
    }

    # ── Dynamic edge-service discovery ──────────────────────────────────────
    # Any child element that carries edgeServiceStatus or backendStatus is a
    # service stats node.  This works regardless of which services are enabled
    # so the output always reflects the actual UAG configuration.

    # Friendly display names keyed on LocalName
    $svcLabelMap = @{
        'viewEdgeServiceStats'            = 'Horizon (View)'
        'tunnelEdgeServiceStats'          = 'Workspace ONE Tunnel'
        'airwatchTunnelGatewayStats'      = 'Workspace ONE Tunnel'
        'airwatchTunnelEdgeServiceStats'  = 'Workspace ONE Tunnel'
        'reverseProxyEdgeServiceStats'    = 'Reverse Proxy'
        'proxyEdgeServiceStats'           = 'Reverse Proxy'
        'webReverseProxyEdgeServiceStats' = 'Reverse Proxy'
        'webReverseProxy'                 = 'Reverse Proxy'
        'contentGatewayStats'             = 'Content Gateway'
        'segEdgeServiceStats'             = 'Secure Email Gateway'
    }

    # Protocol name display map (Horizon only)
    $protoNames = @{
        'pcoip'      = 'PCoIP'
        'blast'      = 'Blast'
        'Tunnel,RDP' = 'Tunnel/RDP'
        'utserver'   = 'UT Server'
    }

    # Collect service nodes
    $svcNodes = @($Stats.ChildNodes | Where-Object {
        $_.NodeType -eq [System.Xml.XmlNodeType]::Element -and
        ($_.SelectSingleNode('edgeServiceStatus') -ne $null -or
         $_.SelectSingleNode('backendStatus')      -ne $null)
    })

    if ($svcNodes.Count -gt 0) {
        Write-Host ""
        Write-Host "  Edge Services" -ForegroundColor Cyan

        # Group by LocalName — multiple nodes with the same name are named instances
        # (e.g. individual Reverse Proxy entries each carrying a 'name' attribute)
        $groups = $svcNodes | Group-Object LocalName

        foreach ($group in $groups) {
            $elemName  = $group.Name
            $grpLabel  = if ($svcLabelMap.ContainsKey($elemName)) { $svcLabelMap[$elemName] } else {
                # Fallback: strip trailing 'Stats'/'EdgeServiceStats' and insert spaces
                ($elemName -replace 'EdgeServiceStats$|Stats$','') -creplace '([A-Z])',' $1' | ForEach-Object { $_.Trim() }
            }
            $instances = @($group.Group)

            # Determine if these are named sub-instances (Reverse Proxy style)
            $hasNames = $instances | Where-Object { $_.GetAttribute('name') -ne '' }

            if ($instances.Count -gt 1 -or $hasNames) {
                # Show group header then each named instance beneath it
                Write-Host ("  {0}" -f $grpLabel) -ForegroundColor Cyan
                $instIdx = 0
                foreach ($inst in $instances) {
                    $instIdx++
                    # Try to find a meaningful name: attribute first, then known child elements
                    $instName = $inst.GetAttribute('name')
                    if (-not $instName) {
                        foreach ($xp in @('proxyPattern','identifier','proxyHostPattern','urlPattern','proxyRuleIdentifier','proxyname','proxyId')) {
                            $n = $inst.SelectSingleNode($xp)
                            if ($n -and $n.InnerText.Trim()) { $instName = $n.InnerText.Trim(); break }
                        }
                    }
                    if (-not $instName) { $instName = "Instance $instIdx" }

                    $instStatus = $inst.SelectSingleNode('edgeServiceStatus/status')
                    $instStatus = if ($instStatus) { $instStatus.InnerText } else {
                        $n = $inst.SelectSingleNode('backendStatus/status'); if ($n) { $n.InnerText } else { 'Unknown' }
                    }
                    $instReason = $inst.SelectSingleNode('backendStatus/reason')
                    $instReason = if ($instReason) { $instReason.InnerText } else { $null }
                    $instColor  = if ($instStatus -eq 'RUNNING') { 'Green' } elseif ($instStatus -eq 'STOPPED') { 'Red' } else { 'Yellow' }
                    $instDetail = if ($instReason -and $instReason -ne 'Reachable') { "  ($instReason)" } else { '' }
                    "    {0,-24} : {1}{2}" -f $instName, $instStatus, $instDetail | Write-Host -ForegroundColor $instColor
                }
            } else {
                # Single top-level service
                $svc       = $instances[0]
                $svcStatus = $svc.SelectSingleNode('edgeServiceStatus/status')
                $svcStatus = if ($svcStatus) { $svcStatus.InnerText } else {
                    $n = $svc.SelectSingleNode('backendStatus/status'); if ($n) { $n.InnerText } else { 'Unknown' }
                }
                $svcReason = $svc.SelectSingleNode('backendStatus/reason')
                $svcReason = if ($svcReason) { $svcReason.InnerText } else { $null }
                $svcColor  = if ($svcStatus -eq 'RUNNING') { 'Green' } elseif ($svcStatus -eq 'STOPPED') { 'Red' } else { 'Yellow' }
                $svcDetail = if ($svcReason -and $svcReason -ne 'Reachable') { "  ($svcReason)" } else { '' }
                "  {0,-26} : {1}{2}" -f $grpLabel, $svcStatus, $svcDetail | Write-Host -ForegroundColor $svcColor

                # Horizon-specific: per-protocol breakdown
                foreach ($proto in $svc.SelectNodes('protocol')) {
                    $rawName       = $proto.GetAttribute('name')
                    $displayName   = if ($protoNames.ContainsKey($rawName)) { $protoNames[$rawName] } else { $rawName }
                    $protoStatusN  = $proto.SelectSingleNode('status/status')
                    $protoStatus   = if ($protoStatusN) { $protoStatusN.InnerText } else { 'Unknown' }
                    $protoSessN    = $proto.SelectSingleNode('sessions')
                    $protoSessions = if ($protoSessN) { [int]$protoSessN.InnerText } else { 0 }
                    $protoColor    = if ($protoStatus -eq 'RUNNING') { 'DarkGreen' } else { 'DarkRed' }
                    $sessionStr    = if ($protoSessions -gt 0) { " | Sessions: $protoSessions" } else { '' }
                    "    {0,-24} : {1}{2}" -f $displayName, $protoStatus, $sessionStr | Write-Host -ForegroundColor $protoColor
                }
            }
        }
    }
}

# ============================================================
#  UPDATE-mode functions
# ============================================================
function Update-CertPem {
    param([string] $Token, [string] $TargetEntity, [string] $ChainPemPath, [string] $KeyPemPath)
    $body = @{
        certChainPem  = (Get-Content -Raw -Path $ChainPemPath)
        privateKeyPem = (Get-Content -Raw -Path $KeyPemPath)
    } | ConvertTo-Json
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    $uri = "$baseUrl/v1/config/certs/ssl/$TargetEntity"
    Write-Host "  Uploading PEM certificate to '$TargetEntity'..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[$TargetEntity] Uploading PEM certificate | Chain: $ChainPemPath | Key: $KeyPemPath"
    Invoke-RestMethod -Method Put -Uri $uri -Body $body -Headers $hdrs @irmCommon | Out-Null
    Write-Log 'ACTION' "[$TargetEntity] PEM certificate upload complete"
}

function Update-CertPfx {
    param(
        [string]      $Token,
        [string]      $TargetEntity,
        [string]      $PfxFilePath,
        [securestring] $Password,
        [string]      $Alias
    )
    $bytes   = [System.IO.File]::ReadAllBytes((Resolve-Path $PfxFilePath).Path)
    $bodyObj = @{ pfxKeystore = [System.Convert]::ToBase64String($bytes) }
    if ($Password) {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
        try   { $bodyObj.password = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    if ($Alias) { $bodyObj.alias = $Alias }
    $body = $bodyObj | ConvertTo-Json
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    $uri = "$baseUrl/v1/config/certs/ssl/pfx/$TargetEntity"
    Write-Host "  Uploading PFX certificate to '$TargetEntity'..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[$TargetEntity] Uploading PFX certificate | File: $PfxFilePath$(if ($Alias) { " | Alias: $Alias" })"
    Invoke-RestMethod -Method Put -Uri $uri -Body $body -Headers $hdrs @irmCommon | Out-Null
    Write-Log 'ACTION' "[$TargetEntity] PFX certificate upload complete"
}

# ============================================================
#  Secure Email Gateway SSL certificate (PFX) — report + rotate
# ============================================================
function Get-UagSegSettings {
    # GET /rest/v1/config/edgeservice/SEG — the Secure Email Gateway edge
    # service object, or $null when none is configured (404) or the reply is
    # not JSON (a 302 to the login page is not followed and counts as a failure).
    param([string] $Token)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/edgeservice/SEG"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        $r = Invoke-RestMethod @reqArgs
        if ($null -eq $r -or $r -is [string] -or -not $r.PSObject.Properties['identifier']) { return $null }
        return $r
    } catch {
        return $null
    }
}

function Get-PfxLeafThumbprints {
    # Subject, expiry and SHA-1/SHA-256 thumbprints (bare upper-case hex) of
    # the certificate a PFX carries with its private key (first entry when
    # none has a key). Used to verify what the appliance reports afterwards.
    param([byte[]] $Bytes, [securestring] $Password)
    $plain = ''
    if ($Password) {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
        try   { $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    $coll = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    try {
        $coll.Import($Bytes, $plain, [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::DefaultKeySet)
    } finally { $plain = $null }
    $leaf = $null
    foreach ($c in $coll) { if ($c.HasPrivateKey) { $leaf = $c; break } }
    if (-not $leaf -and $coll.Count -gt 0) { $leaf = $coll[0] }
    if (-not $leaf) { throw 'The PFX contains no certificate.' }
    [pscustomobject]@{
        Subject = $leaf.Subject
        Expiry  = $leaf.NotAfter
        SHA1    = $leaf.Thumbprint.ToUpper()
        SHA256  = $leaf.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256).ToUpper()
    }
}

function New-UagSegPutBody {
    # Body for PUT /rest/v1/config/edgeservice/seg, built from the object the
    # appliance returned: every property as returned (including masked
    # secrets such as apiServerPassword=*****, which the admin UI round-trips
    # the same way), plus the new PFX
    # (base64, as uagdeploy.psm1 sends it), its password and the alias. The
    # read-only pfxCertsThumbprint is dropped; the appliance derives it.
    param($Seg, [byte[]] $PfxBytes, [securestring] $Password, [string] $Alias)
    $body = [ordered]@{}
    foreach ($p in $Seg.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['identifier'] = 'SEG'
    $body['pfxCerts']   = [System.Convert]::ToBase64String($PfxBytes)
    $plain = ''
    if ($Password) {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
        try   { $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    $body['pfxCertsPassword'] = $plain
    if ($Alias) { $body['pfxCertAlias'] = $Alias } else { $body.Remove('pfxCertAlias') }
    $body.Remove('pfxCertsThumbprint')
    return $body
}

function Update-SegCertPfx {
    # Replace the Secure Email Gateway SSL certificate (PFX) and verify the
    # appliance reports the new certificate's thumbprint afterwards.
    param([string] $Token, [string] $PfxFilePath, [securestring] $Password, [string] $Alias, $Seg = $null)
    $seg = if ($Seg) { $Seg } else { Get-UagSegSettings -Token $Token }
    if (-not $seg) {
        throw ("No Secure Email Gateway edge service is configured on ${UagHost} " +
               "(GET /rest/v1/config/edgeservice/SEG returned nothing); -Interface SEG/All " +
               "needs one. Nothing was changed.")
    }
    $bytes = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $PfxFilePath).Path)
    $new   = Get-PfxLeafThumbprints -Bytes $bytes -Password $Password
    $body  = New-UagSegPutBody -Seg $seg -PfxBytes $bytes -Password $Password -Alias $Alias
    $json  = $body | ConvertTo-Json -Depth 20
    $hdrs  = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
             else { @{ Authorization = "Bearer $Token" } }
    Write-Host "  Uploading PFX certificate to the Secure Email Gateway edge service..." -ForegroundColor Cyan
    Write-Log 'ACTION' ("[SEG] Uploading PFX certificate | File: $PfxFilePath" +
                        "$(if ($Alias) { " | Alias: $Alias" }) | New cert: $($new.Subject) | SHA-256: $($new.SHA256)")
    Invoke-RestMethod -Method Put -Uri "$baseUrl/v1/config/edgeservice/seg" -Body $json -Headers $hdrs @irmCommon | Out-Null
    $json = $null; $body = $null
    Write-Log 'ACTION' "[SEG] PFX certificate upload complete"

    $after = Get-UagSegSettings -Token $Token
    $tp    = if ($after) { [string]($after.PSObject.Properties['pfxCertsThumbprint']?.Value) } else { '' }
    $norm  = ($tp -replace '[^0-9A-Fa-f]', '').ToUpper()
    if ($norm -and ($norm -eq $new.SHA1 -or $norm -eq $new.SHA256)) {
        Write-Host "  -> SEG SSL certificate verified: thumbprint $tp" -ForegroundColor Green
        Write-Log 'ACTION' "[SEG] SSL certificate verified | thumbprint $tp"
    } elseif ($tp) {
        Write-Warning ("SEG reports thumbprint '$tp', matching neither the new certificate's SHA-1 " +
                       "($($new.SHA1)) nor SHA-256 ($($new.SHA256)). Check the SEG settings in the admin UI.")
        Write-Log 'WARN' "[SEG] Thumbprint after upload ($tp) does not match the new certificate"
    } else {
        Write-Warning 'SEG reported no certificate thumbprint after the upload. Check the SEG settings in the admin UI.'
        Write-Log 'WARN' "[SEG] No pfxCertsThumbprint reported after upload"
    }
    return $after
}

function Invoke-SegCertUpdate {
    # Resolve which PFX, password and alias the SEG gets (-SegPfxPath, or the
    # -PfxPath set) and run the update. Passwords are prompted once and cached.
    param([string] $Token)
    # Confirm a SEG exists before asking for any password. No SEG is a
    # notice, not a failure: the run continues and reports it.
    $seg = Get-UagSegSettings -Token $Token
    if (-not $seg) {
        Write-Host ''
        Write-Host "  Secure Email Gateway : not configured on ${UagHost} — no SEG SSL certificate" -ForegroundColor Yellow
        Write-Host '                         to update (GET /rest/v1/config/edgeservice/SEG found none).' -ForegroundColor Yellow
        Write-Log 'WARN' "[SEG] No Secure Email Gateway edge service on ${UagHost} — SEG certificate update skipped"
        return $false
    }
    $file  = if ($SegPfxPath) { $SegPfxPath } else { $PfxPath }
    $alias = if ($SegPfxAlias) { $SegPfxAlias } elseif (-not $SegPfxPath) { $PfxAlias } else { '' }
    if ($SegPfxPath) {
        if (-not $script:_segPfxPassword) {
            $script:_segPfxPassword = Read-Host '  SEG PFX Password (press Enter if none)' -AsSecureString
        }
        $pw = $script:_segPfxPassword
    } else {
        if (-not $script:_pfxPassword) {
            $script:_pfxPassword = Read-Host '  PFX Password (press Enter if none)' -AsSecureString
        }
        $pw = $script:_pfxPassword
    }
    $null = Update-SegCertPfx -Token $Token -PfxFilePath $file -Password $pw -Alias $alias -Seg $seg
    return $true
}

# ============================================================
#  UEM configuration lock (Tunnel / SEG / Content Gateway)
# ============================================================
function Get-UagAwEdgeService {
    # GET /rest/v1/config/edgeservice/<TYPE> for an AirWatch-family service.
    # Returns Object ($null when not configured or the reply is not JSON),
    # the PUT path and the stats node names that carry its status.
    param([string] $Token, [string] $Service)
    $map = @{
        'Tunnel'         = @{ Type = 'TUNNEL_GATEWAY';  Put = 'tunnelgateway'
                              Stats = @('airwatchTunnelGatewayStats', 'tunnelEdgeServiceStats', 'airwatchTunnelEdgeServiceStats') }
        'SEG'            = @{ Type = 'SEG';             Put = 'seg';            Stats = @('segEdgeServiceStats') }
        'ContentGateway' = @{ Type = 'CONTENT_GATEWAY'; Put = 'contentgateway'; Stats = @('contentGatewayStats', 'cgEdgeServiceStats') }
    }
    $m    = $map[$Service]
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    $r = $null
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/v1/config/edgeservice/$($m.Type)"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        $r = Invoke-RestMethod @reqArgs
    } catch { $r = $null }
    if ($null -eq $r -or $r -is [string] -or -not $r.PSObject.Properties['identifier']) { $r = $null }
    [pscustomobject]@{ Object = $r; Type = $m.Type; PutPath = $m.Put; StatsNodes = $m.Stats }
}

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

function Get-UagAwLockReport {
    # Lock state of every AirWatch-family edge service in a settings object:
    # [pscustomobject]{ Name; Locked; Detail } per service (none = empty).
    param($Settings)
    $rows = @()
    if (-not $Settings) { return @($rows) }
    $esl = $Settings.PSObject.Properties['edgeServiceSettingsList']?.Value
    $names = @{ TUNNEL_GATEWAY = 'Workspace ONE Tunnel'; SEG = 'Secure Email Gateway'; CONTENT_GATEWAY = 'Content Gateway' }
    foreach ($svc in (Get-UagListItems $esl)) {
        $id = [string]($svc.PSObject.Properties['identifier']?.Value)
        if (-not $names.ContainsKey($id)) { continue }
        $lp     = $svc.PSObject.Properties['disableAutoConfigUpdate']
        $locked = if ($lp) { [bool]$lp.Value } else { $null }
        $rows += [pscustomobject]@{
            Name   = $names[$id]
            Locked = [bool]$locked
            Detail = if ($null -eq $locked) { 'lock state not reported by the appliance' }
                     elseif ($locked) {
                'LOCKED — over-the-air updates from the UEM console (certificates, authentication, networking, custom configuration) are blocked until unlocked and re-saved'
            } else { 'unlocked — over-the-air updates from the UEM console apply' }
        }
    }
    return @($rows)
}

# ============================================================
#  Certificate inventory (Get mode, read-only) — v1.05
# ============================================================
# Depends on Get-UagListItems and Format-WrapText. Every property access is StrictMode-3 safe; nothing here
# throws on junk input; private keys are never parsed, printed or copied.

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

function Format-UagCertInventory {
    # Print the Get-mode "Certificate Inventory" block: a header per
    # Location, one line per certificate (Name, subject CN, NotAfter, days
    # left, SHA-256 first 16 hex), coloured with the Format-CertReport rule
    # (red expired, yellow within -WarnDays, green otherwise), markers for
    # thumbprint-only / not parseable / private-key entries, and a summary.
    # Empty inventory: the title and one grey 'none configured' line.
    # Every line is at most 79 characters.
    param($Records, [int] $WarnDays = 30)

    $rows = @($Records | Where-Object { $null -ne $_ })
    Write-Host ""
    Write-Host ("=" * 72) -ForegroundColor DarkGray
    Write-Host "Certificate Inventory" -ForegroundColor Cyan
    Write-Host ("=" * 72) -ForegroundColor DarkGray
    if ($rows.Count -eq 0) {
        Write-Host "  none configured" -ForegroundColor DarkGray
        return
    }

    $fmt = '    {0,-12} {1,-20} {2,-10} {3,6}  {4}'
    $clip = { param([string] $s, [int] $w) if ($null -eq $s) { $s = '' }; if ($s.Length -gt $w) { $s.Substring(0, $w - 1) + '~' } else { $s } }
    Write-Host ($fmt -f 'Name', 'Subject CN', 'Expires', 'Days', 'SHA-256 (first 16)') -ForegroundColor DarkGray

    $now = Get-Date
    $nExpiring = 0; $nExpired = 0; $nBad = 0; $nKeys = 0; $nThumb = 0
    $locations = [System.Collections.Generic.List[string]]::new()
    foreach ($r in $rows) { if (-not $locations.Contains([string]$r.Location)) { $locations.Add([string]$r.Location) } }

    foreach ($loc in $locations) {
        $group = @($rows | Where-Object { [string]$_.Location -eq $loc })
        $hdr = '  {0}  ({1})' -f $loc, $group.Count
        if ($hdr.Length -gt 79) { $hdr = $hdr.Substring(0, 78) + '~' }
        Write-Host $hdr -ForegroundColor Cyan
        foreach ($r in $group) {
            $name = [string]$r.Name
            if ([string]::IsNullOrWhiteSpace($name)) { $name = '-' }
            $name = & $clip $name 12
            if ($r.Kind -eq 'PrivateKeyPresent') {
                $nKeys++
                Write-Host ('    {0,-12} private key stored here (not read)' -f $name) -ForegroundColor DarkYellow
                continue
            }
            $sha = if ($r.Sha256) { $r.Sha256.Substring(0, 16) }
                   elseif ($r.Sha1) { 'sha1:' + $r.Sha1.Substring(0, 16) }
                   else { '-' }
            if ($null -ne $r.NotAfter) {
                $days  = [int]($r.NotAfter - $now).TotalDays
                $color = if ($days -lt 0) { 'Red' } elseif ($days -le $WarnDays) { 'Yellow' } else { 'Green' }
                if ($days -lt 0) { $nExpired++ } elseif ($days -le $WarnDays) { $nExpiring++ }
                $cn = [string]$r.Subject
                if ($cn -match '(?:^|,\s*)CN=([^,]+)') { $cn = $Matches[1] }
                $line = $fmt -f $name, (& $clip $cn 20), $r.NotAfter.ToString('yyyy-MM-dd'), "${days}d", $sha
                Write-Host $line -ForegroundColor $color
            } elseif (-not $r.Parsed -and ($r.Sha256 -or $r.Sha1 -or ($r.Subject -like 'thumbprint *'))) {
                $nThumb++
                $subj = if ($r.Subject -like 'thumbprint *') { [string]$r.Subject } else { '(thumbprint only)' }
                $line = $fmt -f $name, (& $clip $subj 20), '-', '-', $sha
                Write-Host $line -ForegroundColor DarkGray
            } else {
                $nBad++
                Write-Host ('    {0,-12} not parseable ({1} chars)' -f $name, $r.RawLength) -ForegroundColor Yellow
            }
        }
    }

    $nCerts = @($rows | Where-Object { $_.Kind -ne 'PrivateKeyPresent' }).Count
    $sum = '{0} certificate(s) in {1} location(s); {2} expiring within {3} days; {4} expired' -f `
           $nCerts, $locations.Count, $nExpiring, $WarnDays, $nExpired
    if ($nThumb -gt 0) { $sum += "; $nThumb thumbprint-only" }
    if ($nBad -gt 0)   { $sum += "; $nBad not parseable" }
    if ($nKeys -gt 0)  { $sum += "; $nKeys private key(s) present" }
    $sumColor = if ($nExpired -gt 0) { 'Red' } elseif ($nExpiring -gt 0 -or $nBad -gt 0) { 'Yellow' } else { 'Green' }
    Write-Host ""
    foreach ($wl in (Format-WrapText -Text $sum -Width 79 -FirstPrefix '  -> ' -ContinuationPrefix '     ')) {
        Write-Host $wl -ForegroundColor $sumColor
    }
}

function Wait-UagAwServiceRunning {
    # Poll the stats (10 s apart, up to $WaitMinutes) until the service has
    # settled: RUNNING $Stable polls in a row when no restart was seen, or
    # RUNNING $StableAfterRestart polls in a row once the service has been
    # seen down and back. On 2606 a configuration write restarts the gateway
    # 10-51 s later (lock change ~30 s, trusted-certificate write up to 51 s),
    # so a short RUNNING streak straight after the
    # write proves nothing; the 90 s streak (9 polls) outlasts that delay.
    param([string] $Token, [string[]] $Nodes, [string] $Label, [int] $WaitMinutes = 5,
          [int] $InitialSleepSeconds = 0, [int] $Stable = 9, [int] $StableAfterRestart = 2)
    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    $okCount  = 0
    $sawDown  = $false
    if ($InitialSleepSeconds -gt 0) { Start-Sleep -Seconds $InitialSleepSeconds }
    while ((Get-Date) -lt $deadline) {
        $stats = Get-UagStats -Token $Token
        $st    = Get-UagEdgeServiceStatus -Stats $stats -Nodes $Nodes
        $stTxt = Get-UagEdgeServiceStatus -Stats $stats -Nodes $Nodes -Detail
        Write-Host ('    [{0:HH:mm:ss}]  {1}: {2}' -f (Get-Date), $Label,
                    ($stTxt ?? 'not reported (service restarting)')) -ForegroundColor DarkGray
        if ($st -eq 'RUNNING') {
            $okCount++
            $need = if ($sawDown) { $StableAfterRestart } else { $Stable }
            if ($okCount -ge $need) { return $true }
        } else {
            $okCount = 0
            $sawDown = $true
        }
        Start-Sleep -Seconds 10
    }
    return $false
}

function Set-UagAwConfigLock {
    # Lock (disableAutoConfigUpdate=true) or unlock an AirWatch-family edge
    # service's configuration against over-the-air updates from the UEM
    # console. On unlock, re-initialise the gateway process so queued console
    # changes apply (reinitializeGatewayProcess=true) unless suppressed.
    # Whole-object PUT with every other value exactly as returned — the admin
    # UI's own Save does the same, masked secrets included.
    param([string] $Token, [string] $Service, [bool] $Lock, [bool] $Reinitialize, [int] $WaitMinutes = 5)
    $labels = @{ Tunnel = 'Workspace ONE Tunnel'; SEG = 'Secure Email Gateway'; ContentGateway = 'Content Gateway' }
    $label  = $labels[$Service]
    $svc    = Get-UagAwEdgeService -Token $Token -Service $Service
    if (-not $svc.Object) {
        Write-Host ''
        Write-Host "  $label : not configured on ${UagHost} — nothing to lock or unlock." -ForegroundColor Yellow
        Write-Log 'WARN' "[$Service] Not configured on ${UagHost} — configuration lock change skipped"
        return $null
    }
    $curProp = $svc.Object.PSObject.Properties['disableAutoConfigUpdate']
    $cur     = if ($curProp) { [bool]$curProp.Value } else { $null }
    $curText = if ($null -eq $cur) { 'lock state not reported by the appliance' }
               elseif ($cur) { 'LOCKED (UEM console over-the-air updates blocked)' }
               else { 'unlocked (UEM console over-the-air updates apply)' }
    Write-Host ''
    Write-Host ('  {0,-26} : {1}' -f "$label config", $curText) -ForegroundColor $(if ($cur) { 'Yellow' } else { 'Green' })
    if ($null -ne $cur -and $cur -eq $Lock -and -not $Reinitialize) {
        Write-Host "  Already $(if ($Lock) { 'locked' } else { 'unlocked' }) — no change made." -ForegroundColor Yellow
        Write-Log 'WARN' "[$Service] Configuration already $(if ($Lock) { 'locked' } else { 'unlocked' }) on ${UagHost} — no change"
        return $svc.Object
    }

    # Never write to a service that is mid-restart: two writes racing a
    # restarting gateway left the earlier one in place on 2606.
    $pre = Get-UagEdgeServiceStatus -Stats (Get-UagStats -Token $Token) -Nodes $svc.StatsNodes
    if ($pre -ne 'RUNNING') {
        Write-Host "  $label is not RUNNING right now ($($pre ?? 'not reported')) — waiting for it before writing..." -ForegroundColor Yellow
        if (-not (Wait-UagAwServiceRunning -Token $Token -Nodes $svc.StatsNodes -Label $label -WaitMinutes $WaitMinutes -Stable 2)) {
            throw "$label did not reach RUNNING within $WaitMinutes minute(s); the configuration was not changed. Retry once the service is up."
        }
    }

    $body = [ordered]@{}
    foreach ($p in $svc.Object.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['disableAutoConfigUpdate']    = $Lock
    $body['reinitializeGatewayProcess'] = $Reinitialize
    $json = $body | ConvertTo-Json -Depth 20
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    $what = "$(if ($Lock) { 'LOCK' } else { 'UNLOCK' })$(if ($Reinitialize) { ' + re-initialise' })"
    Write-Host "  Applying $what to the $label configuration..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[$Service] Configuration $what requested on ${UagHost}"
    Invoke-RestMethod -Method Put -Uri "$baseUrl/v1/config/edgeservice/$($svc.PutPath)" `
        -Body $json -Headers $hdrs @irmCommon | Out-Null
    $json = $null; $body = $null

    $after = (Get-UagAwEdgeService -Token $Token -Service $Service).Object
    # A missing field is "unknown", never "unlocked" ([bool]$null would be $false).
    $now   = if ($after -and $after.PSObject.Properties['disableAutoConfigUpdate']) {
                 [bool]$after.disableAutoConfigUpdate } else { $null }
    if ($null -ne $now -and $now -eq $Lock) {
        Write-Host "  -> $label configuration is now $(if ($Lock) { 'LOCKED' } else { 'unlocked' })." -ForegroundColor Green
        Write-Log 'ACTION' "[$Service] Configuration $(if ($Lock) { 'LOCKED' } else { 'unlocked' }) on ${UagHost}"
    } else {
        Write-Warning "$label lock state could not be confirmed after the update (read back: '$now'). Check the admin UI."
        Write-Log 'WARN' "[$Service] Lock state after update not confirmed (read back: '$now')"
    }

    if ($Reinitialize) {
        Write-Host ("  Re-initialising the $label service. It re-pulls its configuration from the" +
                    " UEM console") -ForegroundColor Yellow
        Write-Host ("  and typically takes 2-3 minutes; waiting up to $WaitMinutes minute(s) for RUNNING" +
                    " (-RestartWaitMinutes)...") -ForegroundColor Yellow
    } else {
        # On 2606 the appliance restarts the gateway after a lock change as
        # well, about 30 s after the write. The tool
        # therefore waits until the service has been RUNNING for 90 seconds,
        # which outlasts that delay and rides through the restart.
        Write-Host ("  The appliance restarts the $label service after this change on 2606 (about 30 s" +
                    " after the write); waiting until it has been RUNNING for 90 s...") -ForegroundColor Yellow
    }
    $rStart = Get-Date
    $ok     = Wait-UagAwServiceRunning -Token $Token -Nodes $svc.StatsNodes -Label $label `
                  -WaitMinutes $WaitMinutes -InitialSleepSeconds 10
    $took   = (Get-Date) - $rStart
    $tookTxt = '{0}m {1:00}s' -f [int][math]::Floor($took.TotalMinutes), $took.Seconds
    if ($ok) {
        Write-Host "  -> $label is RUNNING ($tookTxt)." -ForegroundColor Green
        Write-Log 'ACTION' "[$Service] Service RUNNING after the configuration change ($tookTxt)"
        # Read the lock back once more now the service is settled.
        $final = (Get-UagAwEdgeService -Token $Token -Service $Service).Object
        $fp    = if ($final) { $final.PSObject.Properties['disableAutoConfigUpdate'] } else { $null }
        if ($fp -and ([bool]$fp.Value) -ne $Lock) {
            Write-Warning ("$label reports the configuration $(if ([bool]$fp.Value) { 'LOCKED' } else { 'unlocked' }) " +
                           "again after the service settled — the change did not stick. Re-run it now that the service is quiet.")
            Write-Log 'WARN' "[$Service] Lock state reverted after the service settled"
        } elseif ($fp) {
            Write-Host "  -> Lock state after settling: $(if ([bool]$fp.Value) { 'LOCKED' } else { 'unlocked' }) (as requested)." -ForegroundColor Green
        }
    } else {
        Write-Warning ("$label did not report RUNNING within $WaitMinutes minute(s). " +
                       "Check the admin UI and the UEM API credentials; raise -RestartWaitMinutes if it is just slow.")
        Write-Log 'WARN' "[$Service] Service not RUNNING within $WaitMinutes minute(s) of the configuration change"
    }
    return $after
}

# ============================================================
#  Public certificates that are NOT the server SSL certificate (v1.05)
#  - Trusted Certificates on an edge service (Horizon, a Reverse Proxy
#    instance, Tunnel, SEG, Content Gateway): trustedCertificates [{name,data}]
#  - Appliance Updates trusted certificates (PackageUpdateSettings)
#  - Outbound Proxy trusted certificates (OutboundProxySettings) — PUT /v1/config/proxy
#  - X.509 certificate-auth CA list (CertificateAuthMethodSettings.caCertificates)
#  - RSA SecurID server certificate (SecurIDIdpMethodSettings.certificateRest)
#  Every write is GET -> modify one field -> whole-object PUT exactly as
#  returned (masked secrets included; proven safe on 2606) -> re-GET -> compare
#  the stored certificate's SHA-256 with the file. UEM services (Tunnel, SEG,
#  Content Gateway) get the RUNNING pre-check and the settle wait of
#  Set-UagAwConfigLock, because a configuration write restarts the gateway
#  about 30 s later on 2606 and a write racing that restart was lost.
#  Insert this block after Set-UagAwConfigLock (before "Pipeline helpers").
# ============================================================
function Get-UagPemCertInfo {
    # Parse every "-----BEGIN CERTIFICATE-----" block in $Text (PEM text as the
    # appliance returns it: real newlines, or the literal "\n" / "\047" escapes
    # the 2606 proxy-cert fields have been seen with). Returns an array of
    # [pscustomobject]{ Subject; Issuer; NotBefore; NotAfter; SHA1; SHA256; Pem }
    # (Pem = the block normalised to LF with no surrounding junk). Blocks that
    # do not parse are skipped. Never throws; empty array when nothing parses.
    param([string] $Text)
    $out = @()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $out }
    $norm = $Text -replace '\\n', "`n" -replace '\\047', "'" -replace "`r", ''
    foreach ($m in [regex]::Matches($norm, '-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----')) {
        $block = ($m.Value -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }) -join "`n"
        $x = $null
        try { $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($block) } catch { $x = $null }
        if (-not $x) { continue }
        $out += [pscustomobject]@{
            Subject   = $x.Subject
            Issuer    = $x.Issuer
            NotBefore = $x.NotBefore
            NotAfter  = $x.NotAfter
            SHA1      = $x.Thumbprint.ToUpper()
            SHA256    = $x.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256).ToUpper()
            Pem       = $block
        }
    }
    return $out
}

function Get-UagPublicCertFile {
    # Load a certificate file for a trust-store write. Accepts PEM (one or more
    # CERTIFICATE blocks; anything outside the blocks, e.g. openssl "Bag
    # Attributes", CRLF line ends, is dropped) or a single DER certificate
    # (converted to PEM, since the API fields are PEM text). REFUSES a file
    # that carries a private key (PEM key block, or a PKCS#12/PFX) and a file
    # with no certificate in it, each with a clear message. Returns
    # [pscustomobject]{ Path; Format ('PEM'|'DER'); PemText (LF, trailing LF,
    # certificate blocks only); Certs (Get-UagPemCertInfo objects) }.
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Certificate file not found: $Path"
    }
    $full  = (Resolve-Path -LiteralPath $Path).Path
    $bytes = [System.IO.File]::ReadAllBytes($full)
    if ($bytes.Length -eq 0) { throw "Certificate file is empty: $Path" }
    $text  = [System.Text.Encoding]::UTF8.GetString($bytes)

    if ($text -match '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----') {
        throw ("'$Path' contains a PRIVATE KEY. Trusted certificates, CA certificates and the " +
               "SecurID server certificate are PUBLIC certificates only: supply the certificate " +
               "(PEM or DER), not the key or a combined file. Nothing was changed.")
    }

    $format = 'PEM'
    $certs  = @()
    if ($text -match '-----BEGIN CERTIFICATE-----') {
        $certs = @(Get-UagPemCertInfo -Text $text)
        if ($certs.Count -eq 0) {
            throw "'$Path' has a CERTIFICATE block that does not parse as an X.509 certificate. Nothing was changed."
        }
    } elseif ($text -match '-----BEGIN ') {
        $kind = ([regex]::Match($text, '-----BEGIN ([A-Z0-9 ]+)-----')).Groups[1].Value
        throw "'$Path' is a PEM '$kind' block, not a CERTIFICATE. Nothing was changed."
    } else {
        # No PEM armour: try a single DER-encoded certificate. The loader
        # accepts certificates only, so a PKCS#12/PFX (private key inside)
        # fails here rather than being imported silently.
        $x = $null
        try {
            $loaderType = 'System.Security.Cryptography.X509Certificates.X509CertificateLoader' -as [type]
            if ($loaderType) { $x = $loaderType::LoadCertificate($bytes) }
            else { $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes) }
        } catch { $x = $null }
        if (-not $x -or $x.HasPrivateKey) {
            $hint = if ($Path -match '\.(pfx|p12)$' -or ($bytes.Length -gt 1 -and $bytes[0] -eq 0x30 -and $bytes[1] -eq 0x82 -and -not $x)) {
                        ' If this is a PFX/P12, it is not accepted here: it carries a private key. Export the public certificate (PEM or DER) instead.'
                    } else { '' }
            throw "'$Path' is not a certificate (neither PEM nor DER X.509 parsed).$hint Nothing was changed."
        }
        $format = 'DER'
        $certs  = @(Get-UagPemCertInfo -Text $x.ExportCertificatePem())
    }
    $pemText = (($certs | ForEach-Object { $_.Pem }) -join "`n") + "`n"
    [pscustomobject]@{ Path = $full; Format = $format; PemText = $pemText; Certs = $certs }
}

function Get-UagEntryField {
    # Read $Name from a trustedCertificates entry whether it is the object the
    # API returned (PSCustomObject) or an ordered hashtable built here.
    param($Entry, [string] $Name)
    if ($null -eq $Entry) { return '' }
    if ($Entry -is [System.Collections.IDictionary]) {
        if ($Entry.Contains($Name)) { return [string]$Entry[$Name] } else { return '' }
    }
    return [string]($Entry.PSObject.Properties[$Name]?.Value)
}

function Get-UagEntryList {
    # The trustedCertificates value of $Object as a clean array (never $null):
    # a missing property, $null or [] all give @(). Avoids the PowerShell trap
    # where `$x = if (...) { @() }` leaves $x $null.
    param($Object)
    if ($null -eq $Object) { return @() }
    $p = $Object.PSObject.Properties['trustedCertificates']
    if (-not $p) { return @() }
    return @(@($p.Value) | Where-Object { $null -ne $_ })
}

function Format-UagCertLine {
    # One-line description of a parsed certificate for the console and the log.
    param($Cert)
    'Subject: {0}; Expires: {1}; SHA-256: {2}' -f $Cert.Subject, $Cert.NotAfter.ToString('yyyy-MM-dd'), $Cert.SHA256
}

function Test-UagCertSetEqual {
    # $true when two Get-UagPemCertInfo arrays hold the same SHA-256 set.
    param($A, $B)
    $sa = @($A | ForEach-Object { $_.SHA256 } | Sort-Object -Unique)
    $sb = @($B | ForEach-Object { $_.SHA256 } | Sort-Object -Unique)
    if ($sa.Count -ne $sb.Count) { return $false }
    for ($i = 0; $i -lt $sa.Count; $i++) { if ($sa[$i] -ne $sb[$i]) { return $false } }
    return $true
}

function Edit-UagTrustedCertList {
    # Apply Add (append, or replace the entry with the same name) or Remove to a
    # trustedCertificates list as the appliance returned it ($null, empty, or
    # [{name,data}] objects). Names match case-insensitively. Returns
    # [pscustomobject]{ List (array of ordered {name,data}); Action
    # ('added'|'replaced'|'removed'|'none'); Previous (the entry replaced or
    # removed, or $null); Reason (text when Action is 'none') }.
    param($Entries, [ValidateSet('Add', 'Remove')] [string] $Operation, [string] $Name, [string] $Data)
    $list = [System.Collections.Generic.List[object]]::new()
    $prev = $null
    $idx  = -1
    foreach ($e in @($Entries)) {
        if ($null -eq $e) { continue }
        $n = Get-UagEntryField -Entry $e -Name 'name'
        $d = Get-UagEntryField -Entry $e -Name 'data'
        if ($idx -lt 0 -and $n -ieq $Name) { $prev = [ordered]@{ name = $n; data = $d }; $idx = $list.Count }
        $list.Add([ordered]@{ name = $n; data = $d })
    }
    $action = 'none'; $reason = ''
    if ($Operation -eq 'Add') {
        $new = [ordered]@{ name = $Name; data = $Data }
        if ($idx -ge 0) {
            $same = Test-UagCertSetEqual -A (Get-UagPemCertInfo -Text $prev.data) -B (Get-UagPemCertInfo -Text $Data)
            if ($same) { $reason = "an entry named '$($prev.name)' with this same certificate is already present" }
            else { $list[$idx] = $new; $action = 'replaced' }
        } else {
            $list.Add($new); $action = 'added'
        }
    } else {
        if ($idx -ge 0) { $list.RemoveAt($idx); $action = 'removed' }
        else { $reason = "no entry named '$Name' is present" }
    }
    [pscustomobject]@{ List = [object[]]$list.ToArray(); Action = $action; Previous = $prev; Reason = $reason }
}

function Write-UagTrustedCertEntries {
    # Print a trustedCertificates list (name + parsed subject/expiry/SHA-256).
    param($Entries, [string] $Indent = '    ')
    $items = @($Entries | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) { Write-Host "${Indent}(none)" -ForegroundColor DarkGray; return }
    foreach ($e in $items) {
        $n = Get-UagEntryField -Entry $e -Name 'name'
        $certs = @(Get-UagPemCertInfo -Text (Get-UagEntryField -Entry $e -Name 'data'))
        if ($certs.Count -eq 0) {
            Write-Host "${Indent}$n : (data does not parse as a certificate)" -ForegroundColor Yellow
            continue
        }
        foreach ($c in $certs) {
            Write-Host ('{0}{1} : {2} (expires {3})' -f $Indent, $n, $c.Subject, $c.NotAfter.ToString('yyyy-MM-dd')) -ForegroundColor DarkGray
            Write-Host ('{0}  SHA-256: {1}' -f $Indent, $c.SHA256) -ForegroundColor DarkGray
        }
    }
}

function Invoke-UagJsonGet {
    # GET $baseUrl/<Path>; returns the object, or $null when the reply is not a
    # JSON object (404, empty 200, a 302 to the login page, never followed).
    param([string] $Token, [string] $Path)
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $reqArgs = @{ Method = 'Get'; Uri = "$baseUrl/$Path"; Headers = $hdrs
                      ContentType = 'application/json'; MaximumRedirection = 0; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Core' -and $SkipCertificateCheck) {
            $reqArgs['SkipCertificateCheck'] = $true
        }
        $r = Invoke-RestMethod @reqArgs
        if ($null -eq $r -or $r -is [string] -or $r -is [System.ValueType]) { return $null }
        if (-not ($r.PSObject.Properties | Select-Object -First 1)) { return $null }
        return $r
    } catch { return $null }
}

function Invoke-UagJsonPut {
    # PUT an ordered body as JSON to $baseUrl/<Path>. Errors are re-thrown with
    # the path and, for the 2503 "Invalid path in URL" rejection of a Tunnel
    # object carrying proxyDestinationUrl=https://null, a hint.
    param([string] $Token, [string] $Path, $Body, [string] $Label)
    $json = $Body | ConvertTo-Json -Depth 20
    $hdrs = if ($script:_cookieAuthHdrs) { $script:_cookieAuthHdrs }
            else { @{ Authorization = "Bearer $Token" } }
    try {
        $resp = Invoke-RestMethod -Method Put -Uri "$baseUrl/$Path" -Body $json -Headers $hdrs @irmCommon
        # Count the write so the closing line can tell a change from a no-op
        # (Get-Variable: harnesses call this function without the main flow).
        $tw = Get-Variable -Name '_trustWrites' -Scope Script -ErrorAction SilentlyContinue
        if ($tw) { $tw.Value = [int]$tw.Value + 1 }
        return $resp
    } catch {
        $msg  = $_.Exception.Message
        $hint = if ($msg -match 'Invalid path in URL') {
                    ' (On UAG 2503 a whole-object PUT of the Tunnel service was rejected this way because of ' +
                    'proxyDestinationUrl=https://null; the same PUT is accepted on 2606.)'
                } elseif ($msg -match '\b30[12378]\b' -or $_.FullyQualifiedErrorId -match 'Redirect') {
                    ' (The appliance answered with a redirect, which is never followed; an expired SAML session ' +
                    'is the usual cause.)'
                } else { '' }
        throw "PUT /rest/$Path for $Label failed: $msg$hint Check the admin UI; re-run once the cause is clear."
    } finally { $json = $null }
}

function Resolve-UagTrustTarget {
    # Map a -TrustedCertTarget edge-service value to the API type, the GET path
    # (per-instance for a Reverse Proxy), the explicit PUT path the admin UI
    # uses, and whether it is a UEM service (RUNNING pre-check + settle wait).
    param([string] $Target, [string] $InstanceId)
    switch ($Target) {
        'Horizon'        { return [pscustomobject]@{ Label = 'Horizon';  Type = 'VIEW'; GetPath = 'v1/config/edgeservice/VIEW'; PutPath = 'v1/config/edgeservice/view'; Uem = $false; Service = $null } }
        'ReverseProxy'   { return [pscustomobject]@{ Label = "Reverse Proxy '$InstanceId'"; Type = 'WEB_REVERSE_PROXY'
                                                     GetPath = "v1/config/edgeservice/WEB_REVERSE_PROXY/$([uri]::EscapeDataString($InstanceId))"
                                                     PutPath = 'v1/config/edgeservice/webreverseproxy'; Uem = $false; Service = $null } }
        'Tunnel'         { return [pscustomobject]@{ Label = 'Workspace ONE Tunnel'; Type = 'TUNNEL_GATEWAY';  GetPath = 'v1/config/edgeservice/TUNNEL_GATEWAY';  PutPath = 'v1/config/edgeservice/tunnelgateway';  Uem = $true; Service = 'Tunnel' } }
        'SEG'            { return [pscustomobject]@{ Label = 'Secure Email Gateway'; Type = 'SEG';             GetPath = 'v1/config/edgeservice/SEG';             PutPath = 'v1/config/edgeservice/seg';            Uem = $true; Service = 'SEG' } }
        'ContentGateway' { return [pscustomobject]@{ Label = 'Content Gateway';      Type = 'CONTENT_GATEWAY'; GetPath = 'v1/config/edgeservice/CONTENT_GATEWAY'; PutPath = 'v1/config/edgeservice/contentgateway'; Uem = $true; Service = 'ContentGateway' } }
        default          { throw "Unknown trusted-certificate target '$Target'." }
    }
}

function Get-UagReverseProxyInstanceIds {
    # instanceId of every WEB_REVERSE_PROXY in the aggregate settings (used for
    # the "no such instance" message). Empty when settings are unavailable.
    param([string] $Token)
    $ids = @()
    $all = Get-UagAllSettings -Token $Token
    if (-not $all) { return $ids }
    foreach ($svc in (Get-UagListItems ($all.PSObject.Properties['edgeServiceSettingsList']?.Value))) {
        if ([string]($svc.PSObject.Properties['identifier']?.Value) -eq 'WEB_REVERSE_PROXY') {
            $ids += [string]($svc.PSObject.Properties['instanceId']?.Value)
        }
    }
    return $ids
}

function Set-UagEdgeServiceTrustedCert {
    # Add / replace / remove one Trusted Certificates entry on an edge service.
    # $CertFile is a Get-UagPublicCertFile object (Add) or $null (Remove).
    # Returns the object read back after the write, or $null when nothing was
    # written (service not configured, or no change needed).
    param([string] $Token, [string] $Target, [string] $InstanceId,
          [ValidateSet('Add', 'Remove')] [string] $Operation, [string] $Name, $CertFile, [int] $WaitMinutes = 5)
    $t = Resolve-UagTrustTarget -Target $Target -InstanceId $InstanceId
    $statsNodes = $null
    if ($t.Uem) {
        $aw  = Get-UagAwEdgeService -Token $Token -Service $t.Service
        $obj = $aw.Object
        $statsNodes = $aw.StatsNodes
    } else {
        $obj = Invoke-UagJsonGet -Token $Token -Path $t.GetPath
        if ($obj -and -not $obj.PSObject.Properties['identifier']) { $obj = $null }
    }
    if (-not $obj) {
        if ($Target -eq 'ReverseProxy') {
            $ids = @(Get-UagReverseProxyInstanceIds -Token $Token)
            $avail = if ($ids.Count -gt 0) { "Configured instances: $($ids -join ', ')." } else { 'No Reverse Proxy instances are configured.' }
            throw "No Reverse Proxy instance '$InstanceId' on ${UagHost} (GET /rest/$($t.GetPath) returned nothing). $avail Nothing was changed."
        }
        Write-Host ''
        Write-Host "  $($t.Label) : not configured on ${UagHost} — no trusted certificates to change." -ForegroundColor Yellow
        Write-Log 'WARN' "[$($t.Type)] Not configured on ${UagHost} — trusted certificate $Operation skipped"
        return $null
    }

    $current = @(Get-UagEntryList -Object $obj)
    Write-Host ''
    Write-Host "  $($t.Label) — Trusted Certificates currently configured ($($current.Count)):" -ForegroundColor Cyan
    Write-UagTrustedCertEntries -Entries $current

    $data = if ($Operation -eq 'Add') { $CertFile.PemText } else { '' }
    $edit = Edit-UagTrustedCertList -Entries $current -Operation $Operation -Name $Name -Data $data
    if ($edit.Action -eq 'none') {
        Write-Host "  No change: $($edit.Reason)." -ForegroundColor Yellow
        Write-Log 'WARN' "[$($t.Type)] Trusted certificate $Operation '$Name' — no change ($($edit.Reason))"
        return $null
    }
    if ($Operation -eq 'Add') {
        $verb = if ($edit.Action -eq 'replaced') { "Replacing entry '$Name' with" } else { "Adding entry '$Name':" }
        Write-Host "  $verb $($CertFile.Format) file $($CertFile.Path)" -ForegroundColor Cyan
        foreach ($c in $CertFile.Certs) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor White }
        if ($edit.Action -eq 'replaced') {
            Write-Host '  Previous certificate in this entry:' -ForegroundColor DarkGray
            foreach ($c in (Get-UagPemCertInfo -Text $edit.Previous.data)) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor DarkGray }
        }
    } else {
        Write-Host "  Removing entry '$($edit.Previous.name)':" -ForegroundColor Cyan
        foreach ($c in (Get-UagPemCertInfo -Text $edit.Previous.data)) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor White }
    }

    # UEM services: never write while the gateway is mid-restart (a write
    # racing a restart was lost on 2606).
    if ($t.Uem) {
        $pre = Get-UagEdgeServiceStatus -Stats (Get-UagStats -Token $Token) -Nodes $statsNodes
        if ($pre -ne 'RUNNING') {
            Write-Host "  $($t.Label) is not RUNNING right now ($($pre ?? 'not reported')) — waiting for it before writing..." -ForegroundColor Yellow
            if (-not (Wait-UagAwServiceRunning -Token $Token -Nodes $statsNodes -Label $t.Label -WaitMinutes $WaitMinutes -Stable 2)) {
                throw "$($t.Label) did not reach RUNNING within $WaitMinutes minute(s); the trusted certificates were not changed. Retry once the service is up."
            }
        }
    }

    $body = [ordered]@{}
    foreach ($p in $obj.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['trustedCertificates'] = [object[]]$edit.List
    $shaTxt = if ($Operation -eq 'Add') { ($CertFile.Certs | ForEach-Object { $_.SHA256 }) -join ',' } else { '' }
    Write-Host "  Writing the $($t.Label) configuration (PUT /rest/$($t.PutPath), $($edit.List.Count) trusted certificate(s))..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[$($t.Type)] Trusted certificate $($edit.Action): '$Name'$(if ($shaTxt) { " | SHA-256: $shaTxt" }) on ${UagHost}"
    $null = Invoke-UagJsonPut -Token $Token -Path $t.PutPath -Body $body -Label "$($t.Label) trusted certificates"
    $body = $null

    $after = if ($t.Uem) { (Get-UagAwEdgeService -Token $Token -Service $t.Service).Object }
             else { Invoke-UagJsonGet -Token $Token -Path $t.GetPath }
    Confirm-UagTrustedCertEntry -Entries (Get-UagEntryList -Object $after) -Name $Name `
        -Operation $Operation -Expected $(if ($CertFile) { $CertFile.Certs } else { $null }) -Label $t.Label -LogTag $t.Type

    if ($t.Uem) {
        # A trusted-certificate write restarts the gateway on 2606 (10-51 s
        # after the write, out of the stats for 1-5 minutes): wait until it has settled, then read the
        # entry back again.
        Write-Host ("  The appliance restarts the $($t.Label) service after this change on 2606 (10-51 s" +
                    " after the write); waiting until it has been RUNNING for 90 s...") -ForegroundColor Yellow
        $rStart = Get-Date
        $ok = Wait-UagAwServiceRunning -Token $Token -Nodes $statsNodes -Label $t.Label -WaitMinutes $WaitMinutes -InitialSleepSeconds 10
        $took = (Get-Date) - $rStart
        $tookTxt = '{0}m {1:00}s' -f [int][math]::Floor($took.TotalMinutes), $took.Seconds
        if ($ok) {
            Write-Host "  -> $($t.Label) is RUNNING ($tookTxt)." -ForegroundColor Green
            Write-Log 'ACTION' "[$($t.Type)] Service RUNNING after the trusted certificate change ($tookTxt)"
            $final = (Get-UagAwEdgeService -Token $Token -Service $t.Service).Object
            Write-Host '  Trusted certificates after the service settled:' -ForegroundColor DarkGray
            Confirm-UagTrustedCertEntry -Entries (Get-UagEntryList -Object $final) -Name $Name `
                -Operation $Operation -Expected $(if ($CertFile) { $CertFile.Certs } else { $null }) -Label $t.Label -LogTag $t.Type -Settled
            $after = $final
        } else {
            Write-Warning ("$($t.Label) did not report RUNNING within $WaitMinutes minute(s). Check the admin UI; " +
                           "raise -RestartWaitMinutes if it is just slow.")
            Write-Log 'WARN' "[$($t.Type)] Service not RUNNING within $WaitMinutes minute(s) of the trusted certificate change"
        }
    }
    return $after
}

function Confirm-UagTrustedCertEntry {
    # Compare what the appliance reports for entry $Name with what was asked:
    # Add -> present with the same SHA-256 set; Remove -> absent. Prints and logs.
    param($Entries, [string] $Name, [string] $Operation, $Expected, [string] $Label, [string] $LogTag, [switch] $Settled)
    $when  = if ($Settled) { 'after settling' } else { 'read back' }
    $match = $null
    foreach ($e in @($Entries)) {
        if ($null -ne $e -and (Get-UagEntryField -Entry $e -Name 'name') -ieq $Name) { $match = $e; break }
    }
    if ($Operation -eq 'Remove') {
        if ($null -eq $match) {
            Write-Host "  -> Entry '$Name' is gone ($when)." -ForegroundColor Green
            Write-Log 'ACTION' "[$LogTag] Trusted certificate '$Name' confirmed removed ($when)"
        } else {
            Write-Warning "$Label still reports a trusted certificate named '$Name' ($when) — the removal did not stick. Check the admin UI and re-run once the service is quiet."
            Write-Log 'WARN' "[$LogTag] Trusted certificate '$Name' still present ($when)"
        }
        return
    }
    if ($null -eq $match) {
        Write-Warning "$Label reports NO trusted certificate named '$Name' ($when) — the write did not stick. Check the admin UI and re-run once the service is quiet."
        Write-Log 'WARN' "[$LogTag] Trusted certificate '$Name' missing ($when)"
        return
    }
    $stored = @(Get-UagPemCertInfo -Text (Get-UagEntryField -Entry $match -Name 'data'))
    if ($stored.Count -gt 0 -and (Test-UagCertSetEqual -A $stored -B $Expected)) {
        Write-Host "  -> Entry '$Name' verified ($when): $(Format-UagCertLine $stored[0])$(if ($stored.Count -gt 1) { " (+$($stored.Count - 1) more)" })" -ForegroundColor Green
        Write-Log 'ACTION' "[$LogTag] Trusted certificate '$Name' verified ($when) | SHA-256: $(($stored | ForEach-Object { $_.SHA256 }) -join ',')"
    } elseif ($stored.Count -gt 0) {
        Write-Warning ("$Label reports entry '$Name' with SHA-256 $(($stored | ForEach-Object { $_.SHA256 }) -join ',') ($when), " +
                       "not the certificate sent ($(($Expected | ForEach-Object { $_.SHA256 }) -join ',')). Check the admin UI.")
        Write-Log 'WARN' "[$LogTag] Trusted certificate '$Name' thumbprint mismatch ($when)"
    } else {
        Write-Warning "$Label reports entry '$Name' but its data does not parse as a certificate ($when). Check the admin UI."
        Write-Log 'WARN' "[$LogTag] Trusted certificate '$Name' data unparseable ($when)"
    }
}

# ── Appliance Updates (PackageUpdateSettings) ─────────────────────────────
function Set-UagPackageUpdateTrustedCert {
    # Add / replace / remove a trusted certificate for Appliance Updates.
    # Endpoint: GET/PUT /rest/v1/config/packageupdates, the one the admin UI
    # uses for the Appliance Updates dialog (the PUT body is the bare
    # PackageUpdateSettings object; GET returns an empty 200 while unset).
    # When nothing is configured yet an Add creates the object with
    # packageUpdatesScheme=OFF (the deploy module's default for an empty value).
    param([string] $Token, [ValidateSet('Add', 'Remove')] [string] $Operation, [string] $Name, $CertFile)
    $path = 'v1/config/packageupdates'
    $cur  = Invoke-UagJsonGet -Token $Token -Path $path
    $created = $false
    if (-not $cur) {
        if ($Operation -eq 'Remove') {
            Write-Host ''
            Write-Host "  Appliance Updates : no settings on ${UagHost} (GET /rest/$path returned nothing) — nothing to remove." -ForegroundColor Yellow
            Write-Log 'WARN' "[PackageUpdates] No settings on ${UagHost} — trusted certificate removal skipped"
            return $null
        }
        $cur = [pscustomobject]@{ packageUpdatesScheme = 'OFF' }
        $created = $true
    }
    $current = @(Get-UagEntryList -Object $cur)
    Write-Host ''
    Write-Host "  Appliance Updates — scheme: $([string]($cur.PSObject.Properties['packageUpdatesScheme']?.Value))$(if ($created) { ' (no settings yet; will be created with scheme OFF)' }); trusted certificates ($($current.Count)):" -ForegroundColor Cyan
    Write-UagTrustedCertEntries -Entries $current
    $data = if ($Operation -eq 'Add') { $CertFile.PemText } else { '' }
    $edit = Edit-UagTrustedCertList -Entries $current -Operation $Operation -Name $Name -Data $data
    if ($edit.Action -eq 'none') {
        Write-Host "  No change: $($edit.Reason)." -ForegroundColor Yellow
        Write-Log 'WARN' "[PackageUpdates] Trusted certificate $Operation '$Name' — no change ($($edit.Reason))"
        return $null
    }
    if ($Operation -eq 'Add') {
        Write-Host "  $(if ($edit.Action -eq 'replaced') { "Replacing entry '$Name' with" } else { "Adding entry '$Name':" }) $($CertFile.Format) file $($CertFile.Path)" -ForegroundColor Cyan
        foreach ($c in $CertFile.Certs) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor White }
    } else {
        Write-Host "  Removing entry '$($edit.Previous.name)':" -ForegroundColor Cyan
        foreach ($c in (Get-UagPemCertInfo -Text $edit.Previous.data)) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor White }
    }
    $body = [ordered]@{}
    foreach ($p in $cur.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['trustedCertificates'] = [object[]]$edit.List
    Write-Host "  Writing Appliance Updates settings (PUT /rest/$path)..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[PackageUpdates] Trusted certificate $($edit.Action): '$Name' on ${UagHost}$(if ($created) { ' (settings created, scheme OFF)' })"
    $null = Invoke-UagJsonPut -Token $Token -Path $path -Body $body -Label 'Appliance Updates trusted certificates'
    $after = Invoke-UagJsonGet -Token $Token -Path $path
    Confirm-UagTrustedCertEntry -Entries (Get-UagEntryList -Object $after) -Name $Name `
        -Operation $Operation -Expected $(if ($CertFile) { $CertFile.Certs } else { $null }) -Label 'Appliance Updates' -LogTag 'PackageUpdates'
    return $after
}

# ── Outbound Proxy (OutboundProxySettings) — PUT /v1/config/proxy ─────────
# As seen on 2609: GET returns all proxies, POST creates one, PUT updates one
# with the WHOLE object (the name travels in the body, there is no /{name} on
# the PUT), GET and DELETE take /{name}. The appliance keeps the stored
# password when the body carries the masked '*****' and tests connectivity
# only when testHostUrl is set. An add and a remove restarted no service. The
# whole-aggregate PUT /v1/config/settings is NOT used as a fallback: it would
# resend every section of the appliance configuration.
$script:UagOutboundProxyPutPath = 'v1/config/proxy'
function Set-UagOutboundProxyTrustedCert {
    param([string] $Token, [string] $ProxyName, [ValidateSet('Add', 'Remove')] [string] $Operation,
          [string] $Name, $CertFile, [string] $PutPath = $script:UagOutboundProxyPutPath)
    $all = Get-UagAllSettings -Token $Token
    $proxy = $null
    foreach ($p in (Get-UagListItems (${all}?.PSObject.Properties['outboundProxySettingsList']?.Value))) {
        if ([string]($p.PSObject.Properties['name']?.Value) -ieq $ProxyName) { $proxy = $p; break }
    }
    if (-not $proxy) {
        $names = @(Get-UagListItems (${all}?.PSObject.Properties['outboundProxySettingsList']?.Value) | ForEach-Object { [string]($_.PSObject.Properties['name']?.Value) })
        $avail = if ($names.Count -gt 0) { "Configured proxies: $($names -join ', ')." } else { 'No outbound proxy is configured.' }
        throw "No outbound proxy named '$ProxyName' on ${UagHost}. $avail Nothing was changed."
    }
    $current = @(Get-UagEntryList -Object $proxy)
    Write-Host ''
    Write-Host "  Outbound Proxy '$ProxyName' — trusted certificates ($($current.Count)):" -ForegroundColor Cyan
    Write-UagTrustedCertEntries -Entries $current
    $data = if ($Operation -eq 'Add') { $CertFile.PemText } else { '' }
    $edit = Edit-UagTrustedCertList -Entries $current -Operation $Operation -Name $Name -Data $data
    if ($edit.Action -eq 'none') {
        Write-Host "  No change: $($edit.Reason)." -ForegroundColor Yellow
        Write-Log 'WARN' "[OutboundProxy:$ProxyName] Trusted certificate $Operation '$Name' — no change ($($edit.Reason))"
        return $null
    }
    $body = [ordered]@{}
    foreach ($p in $proxy.PSObject.Properties) { $body[$p.Name] = $p.Value }   # password stays as returned (masked)
    $body['trustedCertificates'] = [object[]]$edit.List
    if ([string]::IsNullOrWhiteSpace($PutPath)) {
        throw ("The Outbound Proxy PUT path is not set (`$script:UagOutboundProxyPutPath), so this tool will not " +
               "write it. The body is otherwise ready ($($edit.Action) '$Name'). Nothing was changed.")
    }
    Write-Host "  Writing Outbound Proxy '$ProxyName' (PUT /rest/$PutPath)..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[OutboundProxy:$ProxyName] Trusted certificate $($edit.Action): '$Name' on ${UagHost}"
    $null = Invoke-UagJsonPut -Token $Token -Path $PutPath -Body $body -Label "Outbound Proxy '$ProxyName' trusted certificates"
    $allAfter = Get-UagAllSettings -Token $Token
    $pAfter = $null
    foreach ($p in (Get-UagListItems (${allAfter}?.PSObject.Properties['outboundProxySettingsList']?.Value))) {
        if ([string]($p.PSObject.Properties['name']?.Value) -ieq $ProxyName) { $pAfter = $p; break }
    }
    Confirm-UagTrustedCertEntry -Entries (Get-UagEntryList -Object $pAfter) -Name $Name `
        -Operation $Operation -Expected $(if ($CertFile) { $CertFile.Certs } else { $null }) -Label "Outbound Proxy '$ProxyName'" -LogTag "OutboundProxy:$ProxyName"
    return $pAfter
}

# ── X.509 certificate authentication: Root and Intermediate CA certificates ─
function Select-UagCaCertBySpec {
    # Match $Spec against parsed CA certificates: SHA-256 or SHA-1 thumbprint
    # (hex, separators/case ignored), the full Subject, or the CN value.
    param($Certs, [string] $Spec)
    $hex = ($Spec -replace '[^0-9A-Fa-f]', '').ToUpper()
    $hits = @()
    foreach ($c in @($Certs)) {
        if (($hex.Length -in @(40, 64)) -and ($c.SHA256 -eq $hex -or $c.SHA1 -eq $hex)) { $hits += $c; continue }
        if ($c.Subject -ieq $Spec) { $hits += $c; continue }
        $cn = ([regex]::Match($c.Subject, '(?:^|,\s*)CN=([^,]+)')).Groups[1].Value
        if ($cn -and $cn -ieq $Spec) { $hits += $c }
    }
    return $hits
}

function Set-UagX509CaCertificates {
    # Add the certificate(s) in $CertFile to, and/or remove the CA matching
    # $RemoveSpec from, the X.509 certificate-auth CA list (caCertificates: one
    # PEM string holding every CA). One PUT when both are given (a replace).
    # Refuses when certificate authentication is not configured (no CA list and
    # not enabled): this tool edits the CA list, it does not create the method.
    param([string] $Token, $CertFile, [string] $RemoveSpec)
    $path = 'v1/config/authmethod/certificate-auth'
    $cur  = Get-UagAuthMethodSettings -Token $Token -Method 'certificate-auth'
    $caText  = if ($cur) { [string]($cur.PSObject.Properties['caCertificates']?.Value) } else { '' }
    $enabled = if ($cur) { [bool]($cur.PSObject.Properties['enabled']?.Value) } else { $false }
    $cas     = @(Get-UagPemCertInfo -Text $caText)
    if (-not $cur -or ($cas.Count -eq 0 -and -not $enabled)) {
        throw ("X.509 certificate authentication is not configured on ${UagHost} (GET /rest/$path returned " +
               "$(if ($cur) { 'a method with no CA certificates that is not enabled' } else { 'nothing' })). " +
               "Configure it in the admin UI first; this tool only changes its CA certificate list. Nothing was changed.")
    }
    Write-Host ''
    Write-Host "  X.509 certificate authentication — $(if ($enabled) { 'ENABLED' } else { 'disabled' }); Root and Intermediate CA certificates ($($cas.Count)):" -ForegroundColor Cyan
    if ($cas.Count -eq 0) { Write-Host '    (none)' -ForegroundColor DarkGray }
    foreach ($c in $cas) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor DarkGray }

    $list = [System.Collections.Generic.List[object]]::new($cas)
    $changes = @()
    if ($RemoveSpec) {
        $hits = @(Select-UagCaCertBySpec -Certs $list -Spec $RemoveSpec)
        if ($hits.Count -gt 1) {
            throw "'$RemoveSpec' matches $($hits.Count) CA certificates ($(($hits | ForEach-Object { $_.SHA256 }) -join ', ')); remove by SHA-256 thumbprint instead. Nothing was changed."
        }
        if ($hits.Count -eq 0) {
            Write-Host "  No CA certificate matches '$RemoveSpec' (thumbprint, subject or CN) — nothing to remove." -ForegroundColor Yellow
            Write-Log 'WARN' "[certificate-auth] Remove '$RemoveSpec' matched no CA certificate"
        } else {
            $null = $list.Remove($hits[0])
            $changes += "removed $(Format-UagCertLine $hits[0])"
            Write-Host "  Removing: $(Format-UagCertLine $hits[0])" -ForegroundColor Cyan
        }
    }
    if ($CertFile) {
        foreach ($c in $CertFile.Certs) {
            $dup = @($list | Where-Object { $_.SHA256 -eq $c.SHA256 })
            if ($dup.Count -gt 0) {
                Write-Host "  Already present (same SHA-256), skipped: $(Format-UagCertLine $c)" -ForegroundColor Yellow
                continue
            }
            $sameSubject = @($list | Where-Object { $_.Subject -eq $c.Subject })
            $list.Add($c)
            $changes += "added $(Format-UagCertLine $c)"
            Write-Host "  Adding: $(Format-UagCertLine $c)" -ForegroundColor Cyan
            foreach ($s in $sameSubject) {
                Write-Host ("    NOTE: a CA with the same Subject is already present (SHA-256 $($s.SHA256), expires " +
                            "$($s.NotAfter.ToString('yyyy-MM-dd'))). Both are kept (rollover-safe); remove the old one " +
                            "later with -RemoveX509CaCert $($s.SHA256).") -ForegroundColor Yellow
            }
        }
    }
    if ($changes.Count -eq 0) {
        Write-Host '  No change to the CA certificate list.' -ForegroundColor Yellow
        Write-Log 'WARN' "[certificate-auth] CA certificate list unchanged on ${UagHost}"
        return $null
    }
    if ($list.Count -eq 0) {
        throw 'This would leave X.509 certificate authentication with NO CA certificates; refusing. Add the replacement CA in the same run (-X509CaCertPemPath) or disable the method in the admin UI. Nothing was changed.'
    }
    $body = [ordered]@{}
    foreach ($p in $cur.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['caCertificates'] = (($list | ForEach-Object { $_.Pem }) -join "`n") + "`n"
    Write-Host "  Writing the certificate-auth settings (PUT /rest/$path, $($list.Count) CA certificate(s))$(if ($enabled) { ' — the method is ENABLED; the change applies to new logons at once' })..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[certificate-auth] CA certificates: $($changes -join ' | ') on ${UagHost}"
    $null = Invoke-UagJsonPut -Token $Token -Path $path -Body $body -Label 'X.509 CA certificates'
    $after = Get-UagAuthMethodSettings -Token $Token -Method 'certificate-auth'
    $got   = @(Get-UagPemCertInfo -Text $(if ($after) { [string]($after.PSObject.Properties['caCertificates']?.Value) } else { '' }))
    if ($got.Count -gt 0 -and (Test-UagCertSetEqual -A $got -B $list)) {
        Write-Host "  -> CA certificate list verified ($($got.Count) certificate(s) read back as written)." -ForegroundColor Green
        Write-Log 'ACTION' "[certificate-auth] CA list verified | SHA-256: $(($got | ForEach-Object { $_.SHA256 }) -join ',')"
    } else {
        Write-Warning ("The certificate-auth CA list read back ($($got.Count) certificate(s): $(($got | ForEach-Object { $_.SHA256 }) -join ',')) " +
                       "does not match what was written ($(($list | ForEach-Object { $_.SHA256 }) -join ',')). Check the admin UI.")
        Write-Log 'WARN' "[certificate-auth] CA list read back does not match the write"
    }
    return $after
}

# ── RSA SecurID: Authentication Manager server certificate ───────────────
function Set-UagSecurIdServerCert {
    # Replace SecurIDIdpMethodSettings.certificateRest (the SSL certificate of
    # the RSA SecurID Authentication Manager) with the certificate in $CertFile.
    # Whole object as returned (accessKeyRest included as the API returns it).
    param([string] $Token, $CertFile)
    $path = 'v1/config/authmethod/securid-auth'
    $cur  = Get-UagAuthMethodSettings -Token $Token -Method 'securid-auth'
    $curText = if ($cur) { [string]($cur.PSObject.Properties['certificateRest']?.Value) } else { '' }
    $enabled = if ($cur) { [bool]($cur.PSObject.Properties['enabled']?.Value) } else { $false }
    $old     = @(Get-UagPemCertInfo -Text $curText)
    if (-not $cur -or ($old.Count -eq 0 -and -not $enabled)) {
        throw ("RSA SecurID authentication is not configured on ${UagHost} (GET /rest/$path returned " +
               "$(if ($cur) { 'a method with no server certificate that is not enabled' } else { 'nothing' })). " +
               "Configure it in the admin UI first; this tool only replaces its server certificate. Nothing was changed.")
    }
    Write-Host ''
    Write-Host "  RSA SecurID — $(if ($enabled) { 'ENABLED' } else { 'disabled' }); server: $([string]($cur.PSObject.Properties['serverHostnameRest']?.Value)); current server certificate:" -ForegroundColor Cyan
    if ($old.Count -eq 0) { Write-Host '    (none)' -ForegroundColor DarkGray }
    foreach ($c in $old) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor DarkGray }
    if (Test-UagCertSetEqual -A $old -B $CertFile.Certs) {
        Write-Host '  No change: the same certificate is already configured.' -ForegroundColor Yellow
        Write-Log 'WARN' "[securid-auth] Server certificate unchanged on ${UagHost}"
        return $null
    }
    if ($CertFile.Certs.Count -gt 1) {
        Write-Host "  NOTE: the file holds $($CertFile.Certs.Count) certificates; all are sent in certificateRest (the deploy module sends the file as-is)." -ForegroundColor Yellow
    }
    Write-Host "  Replacing with $($CertFile.Format) file $($CertFile.Path):" -ForegroundColor Cyan
    foreach ($c in $CertFile.Certs) { Write-Host "    $(Format-UagCertLine $c)" -ForegroundColor White }
    $body = [ordered]@{}
    foreach ($p in $cur.PSObject.Properties) { $body[$p.Name] = $p.Value }
    $body['certificateRest'] = $CertFile.PemText
    Write-Host "  Writing the securid-auth settings (PUT /rest/$path)..." -ForegroundColor Cyan
    Write-Log 'ACTION' "[securid-auth] Server certificate replaced | new SHA-256: $(($CertFile.Certs | ForEach-Object { $_.SHA256 }) -join ',') on ${UagHost}"
    $null = Invoke-UagJsonPut -Token $Token -Path $path -Body $body -Label 'SecurID server certificate'
    $after = Get-UagAuthMethodSettings -Token $Token -Method 'securid-auth'
    $got   = @(Get-UagPemCertInfo -Text $(if ($after) { [string]($after.PSObject.Properties['certificateRest']?.Value) } else { '' }))
    if ($got.Count -gt 0 -and (Test-UagCertSetEqual -A $got -B $CertFile.Certs)) {
        Write-Host "  -> SecurID server certificate verified: $(Format-UagCertLine $got[0])" -ForegroundColor Green
        Write-Log 'ACTION' "[securid-auth] Server certificate verified | SHA-256: $($got[0].SHA256)"
    } else {
        Write-Warning ("The SecurID server certificate read back ($(if ($got.Count) { ($got | ForEach-Object { $_.SHA256 }) -join ',' } else { 'none' })) " +
                       "is not the one sent ($(($CertFile.Certs | ForEach-Object { $_.SHA256 }) -join ',')). Check the admin UI.")
        Write-Log 'WARN' "[securid-auth] Server certificate read back does not match the write"
    }
    return $after
}

# ============================================================
#  Pipeline helpers
# ============================================================
# ============================================================
#  Service restart notice (before credentials / SSO)
# ============================================================
function Get-UagRestartImpacts {
    # Which services the requested change WILL restart (seen on 2606 / 2609)
    # or MAY restart (not observed, not ruled out). Evaluated from the
    # parameters alone, before any network call, so the operator can decline
    # before a credential prompt or the SSO browser. Returns a list of
    # [pscustomobject]@{ Service; Certainty = 'will' | 'may'; Detail }.
    $list = [System.Collections.Generic.List[object]]::new()
    $add  = {
        param([string] $Svc, [string] $Certainty, [string] $Detail)
        $list.Add([pscustomobject]@{ Service = $Svc; Certainty = $Certainty; Detail = $Detail })
    }
    $uemLabel = @{ Tunnel = 'Workspace ONE Tunnel'; SEG = 'Secure Email Gateway'; ContentGateway = 'Content Gateway' }
    $uemWrite = ('on 2606 every write of the gateway object restarts the gateway process 10-51 s after ' +
                 'the write; the service is out of the stats for 1-5 minutes')

    if ($isUpdate) {
        if ('admin' -in @($entities)) {
            & $add 'the Admin Interface management service (9443)' 'will' `
                ('the certificate apply restarts it; the admin UI and the REST API are unavailable ' +
                 'for about a minute (the tool waits for them to return)')
        }
        if ('end_user' -in @($entities)) {
            & $add 'the Internet Interface listeners (443/8443)' 'may' `
                ('on releases before 2606 the certificate apply can interrupt existing sessions; ' +
                 '2606 and later replace the certificate without dropping sessions')
        }
        if ($script:_doSeg) {
            & $add 'Secure Email Gateway' 'may' `
                ('the SSL certificate PUT writes the whole SEG object; a UEM gateway re-reads its ' +
                 'configuration after a write')
        }
    }
    if ($LockConfig -or $UnlockConfig) {
        $svcName = if ($Service -and $uemLabel.ContainsKey($Service)) { $uemLabel[$Service] } else { 'the UEM edge service' }
        $detail  = if ($UnlockConfig -and -not $NoReinitialize) {
                       "$uemWrite; the unlock also re-initialises the gateway, which re-pulls its " +
                       'configuration from the UEM console (2-3 minutes)'
                   } else { $uemWrite }
        & $add $svcName 'will' $detail
    }
    if ($isTrustAdd -or $isTrustRem) {
        switch ($TrustedCertTarget) {
            { $_ -in @('Tunnel', 'SEG', 'ContentGateway') } { & $add $uemLabel[$_] 'will' $uemWrite }
            'Horizon' {
                & $add 'the Horizon edge service' 'may' `
                    ('the trusted-certificate change is a whole-object PUT of the Horizon service; ' +
                     'a restart has not been observed or ruled out')
            }
            default { }   # ReverseProxy, ApplianceUpdates: no restart, as seen on 2606.
                          # OutboundProxy: no restart, as seen on 2609 (add and remove).
        }
    }
    $authDetail = ('the authentication-method PUT replaces the whole object; a restart of the ' +
                   'authentication service has not been observed or ruled out')
    if ($isX509Op)    { & $add 'the X.509 certificate authentication method' 'may' $authDetail }
    if ($isSecurIdOp) { & $add 'the RSA SecurID authentication method' 'may' $authDetail }
    return @($list)
}

function Confirm-UagRestartImpact {
    # Print the restart notice and, unless -ApproveRestart was given, ask
    # "Do you wish to continue? [y/N]" (Enter = No). Returns $true to go on,
    # $false when the operator declined. Without a console the run stops
    # with a message asking for -ApproveRestart instead of hanging.
    param($Impacts)
    $names = @($Impacts | ForEach-Object { $_.Service })
    Write-Host ''
    Write-Host ('  ' + ('─' * 75)) -ForegroundColor Yellow
    Write-Host '  SERVICE RESTART NOTICE' -ForegroundColor Yellow
    Write-Host ('  ' + ('─' * 75)) -ForegroundColor Yellow
    foreach ($i in $Impacts) {
        $verb  = if ($i.Certainty -eq 'will') { 'This will force a restart of' } else { 'This may force a restart of' }
        $color = if ($i.Certainty -eq 'will') { 'Yellow' } else { 'DarkYellow' }
        Write-Host "  $verb $($i.Service)." -ForegroundColor $color
        foreach ($wl in (Format-WrapText -Text $i.Detail -Width 76 -FirstPrefix '    ' -ContinuationPrefix '    ')) {
            Write-Host $wl -ForegroundColor DarkGray
        }
    }
    if ($ApproveRestart) {
        Write-Host '  -ApproveRestart given: continuing without a prompt.' -ForegroundColor DarkGray
        Write-Log 'ACTION' "Service restart approved in advance (-ApproveRestart): $($names -join '; ')"
        return $true
    }
    if ([Console]::IsInputRedirected -or -not [Environment]::UserInteractive) {
        Write-Log 'ERROR' "Service restart not approved: no console to answer the prompt ($($names -join '; '))"
        throw ("This run would restart $($names -join ', ') and there is no console to confirm it. " +
               "Re-run with -ApproveRestart to approve the restart (unattended and pipeline use). Nothing was changed.")
    }
    Write-Host ''
    Write-Host '  Do you wish to continue? [y/N]   (-ApproveRestart answers Yes in advance)' -ForegroundColor White
    $answer = Read-Host '  Continue'
    if ($answer -notmatch '^\s*y(es)?\s*$') {
        Write-Host '  Cancelled. Nothing was changed on the appliance.' -ForegroundColor Yellow
        Write-Log 'WARN' "Operator declined the service restart prompt ($($names -join '; ')); run cancelled before authentication, nothing changed"
        return $false
    }
    Write-Log 'ACTION' "Operator approved the service restart prompt: $($names -join '; ')"
    return $true
}

function Wait-UagApiRecovery {
    # A certificate apply restarts the UAG management REST service (9443) and
    # invalidates the session. Poll a cheap authenticated GET until it works;
    # while it fails, probe the TCP port: closed = still restarting (wait),
    # open = session gone (re-authenticate). Returns the token to use from
    # here on ('' for cookie auth). Throws when $Deadline passes.
    param([string] $Token, [datetime] $PStart, [datetime] $Deadline)

    $el = Get-PipelineElapsed $PStart
    Write-Host ("  [$el]  Waiting for management API to recover after cert update...") `
        -ForegroundColor Yellow
    while ($true) {
        try {
            $probe = Get-CertDetails -Token $Token -TargetEntity 'admin'
            # An expired session answers with a 302 to the SAML login page;
            # redirects are not followed, so the call throws. Only a details
            # object carrying a serial number counts as recovered.
            if ($probe -is [string] -or
                -not ($probe.PSObject.Properties['SerialNumber'] -or
                      $probe.PSObject.Properties['serialNumber'])) {
                throw 'Management API answered with the login page - session not authenticated.'
            }
            return $Token
        } catch {
            $portOpen = $false
            try {
                $tcp  = [System.Net.Sockets.TcpClient]::new()
                $ar   = $tcp.BeginConnect($UagHost, $AdminPort, $null, $null)
                $portOpen = $ar.AsyncWaitHandle.WaitOne(2000)
                if ($portOpen) { try { $tcp.EndConnect($ar) } catch {} }
                $tcp.Close()
            } catch {}

            if ($portOpen) {
                $el = Get-PipelineElapsed $PStart
                Write-Host ("  [$el]  API is responding — session expired; " +
                            "re-authenticating...") -ForegroundColor Yellow
                $reauthed = $false
                try {
                    $newTok = Invoke-UagReAuth
                    if ($newTok) { $Token = $newTok }
                    Write-Log 'ACTION' "Re-authenticated after API restart (cert apply)"
                    $reauthed = $true
                } catch {
                    Write-Log 'WARN' "Re-auth attempt failed: $($_.Exception.Message)"
                }
                if ($reauthed) { continue }
            }
            if ((Get-Date) -ge $Deadline) {
                throw ("Management API did not recover within the -UnquiesceWaitMinutes " +
                       "window after the certificate apply. The certificate IS applied; " +
                       "verify with a Get run once ${UagHost}:${AdminPort} answers.")
            }
            $el = Get-PipelineElapsed $PStart
            Write-Host ("  [$el]  API not yet available — retrying in 10s...") `
                -ForegroundColor DarkYellow
            Start-Sleep -Seconds 10
        }
    }
}

function Get-PipelineElapsed {
    param([datetime] $Start)
    $e = (Get-Date) - $Start
    '{0}:{1:D2}' -f [int]$e.TotalHours, $e.Minutes
}

# ============================================================
#  PIPELINE — automated certificate rotation workflow
# ============================================================
function Invoke-UagPipeline {
    param([string] $Token)

    $pStart = Get-Date

    # Pre-compute step count
    $nSteps = 3  # Read, Update, Verify always present
    if ($BackupPath)  { $nSteps++ }
    if ($script:_doSeg) { $nSteps++ }  # SEG SSL certificate
    if ($WithQuiesce) { $nSteps += 3 }  # Quiesce, Drain, Unquiesce
    $step = 0

    # ── Plan banner ────────────────────────────────────────────────────────
    $certMode = if ($isPem) { 'PEM' } else { 'PFX' }
    $authMode = if ($isSaml) { 'SAML' } else {
        if ($AdminCredential) { "Credential ($($AdminCredential.UserName))" } else { 'Credential' }
    }
    $qStatus  = if ($WithQuiesce) {
        "Yes  (drain timeout: ${DrainTimeoutMinutes}m$(if ($ForceUpdate) { '  force if timeout' }))"
    } else { 'No' }
    $bkStatus = if ($BackupPath) {
        "$BackupPath  (chains + certificate inventory$(if ($ExportSettings) { ' + full settings export' }))"
    } else { 'None (no -BackupPath supplied)' }
    $tmStatus = if ($OverallTimeoutMinutes -gt 0) { "${OverallTimeoutMinutes} min" } else { 'No limit' }

    $ptitle = 'Pipeline: Automated Certificate Rotation Workflow'
    $pfill  = ' ' * (73 - $ptitle.Length)
    Write-Host ''
    Write-Host ('╔' + ('═' * 77) + '╗') -ForegroundColor Cyan
    Write-Host "║  $ptitle$pfill  ║"     -ForegroundColor Cyan
    Write-Host ('╚' + ('═' * 77) + '╝') -ForegroundColor Cyan
    Write-Host ''
    Write-Host ('  {0,-22} : {1}' -f 'UAG Host',        $UagHost)
    Write-Host ('  {0,-22} : {1}' -f 'Interface',       $Interface)
    Write-Host ('  {0,-22} : {1}' -f 'Certificate',     $certMode)
    if ($script:_doSeg) {
        $segFile = if ($SegPfxPath) { $SegPfxPath } else { "$PfxPath (same PFX)" }
        Write-Host ('  {0,-22} : {1}' -f 'SEG SSL certificate', $segFile) -ForegroundColor Yellow
    }
    Write-Host ('  {0,-22} : {1}' -f 'Authentication',  $authMode)
    $qColor = if ($WithQuiesce) { 'Yellow' } else { 'White' }
    Write-Host ('  {0,-22} : {1}' -f 'Quiesce first',   $qStatus)  -ForegroundColor $qColor
    Write-Host ('  {0,-22} : {1}' -f 'Backup',          $bkStatus)
    Write-Host ('  {0,-22} : {1}' -f 'Overall timeout', $tmStatus)
    Write-Host ('  {0,-22} : {1}' -f 'Total steps',     $nSteps)
    Write-Host ''
    Write-Log 'INFO' ("Pipeline started | UAG: ${UagHost} | Auth: $authMode | Cert: $certMode" +
                      " | WithQuiesce: $WithQuiesce | Backup: $(if ($BackupPath) { $BackupPath } else { 'none' })")

    # Pre-flight: collect PFX password before any quiesce actions so the
    # cert upload step runs without interruption mid-pipeline.
    if (-not $isPem -and -not $script:_pfxPassword) {
        Write-Host ('  Pre-flight: PFX password required — entering it now avoids') `
            -ForegroundColor DarkGray
        Write-Host ('  a mid-run prompt once the rotation is under way.') `
            -ForegroundColor DarkGray
        $script:_pfxPassword = Read-Host '  PFX Password (press Enter if none)' -AsSecureString
        Write-Host ''
    }

    $overallDeadline = if ($OverallTimeoutMinutes -gt 0) {
        (Get-Date).AddMinutes($OverallTimeoutMinutes)
    } else { $null }

    $quiesceEnabled = $false

    try {

    # ── Step: Read current certificate state ───────────────────────────────
    $step++
    $el = Get-PipelineElapsed $pStart
    Write-Host ("[$el]  Step $step/$nSteps — Read current certificate state") -ForegroundColor Cyan
    Write-Log 'INFO' "Pipeline Step $step/$nSteps — Read"

    $readDetails = @{}   # kept for the backup step's inventory records
    foreach ($e in $entities) {
        $dName   = $entityDisplay[$e]
        $details = Get-CertDetails -Token $Token -TargetEntity $e
        $readDetails[$e] = $details
        Format-CertReport -Details $details -TargetEntity $e -DisplayName $dName -WarnDays $ExpiryWarningDays
        $serial = $details.PSObject.Properties['SerialNumber']?.Value ??
                  $details.PSObject.Properties['serialNumber']?.Value ?? 'N/A'
        $expiry = $details.PSObject.Properties['Expiry']?.Value ??
                  $details.PSObject.Properties['notAfter']?.Value ?? 'N/A'
        Write-Log 'INFO' "[$dName] Current — Serial: $serial  Expiry: $expiry"
    }

    # ── Step: Backup ────────────────────────────────────────────────────────
    if ($BackupPath) {
        $step++
        $el = Get-PipelineElapsed $pStart
        Write-Host ''
        Write-Host ("[$el]  Step $step/$nSteps — Back up certificates, inventory and settings") -ForegroundColor Cyan
        Write-Log 'INFO' "Pipeline Step $step/$nSteps — Backup"

        $rawChains = @{}
        foreach ($e in $entities) {
            $dName = $entityDisplay[$e]
            $raw   = Get-CertRaw -Token $Token -TargetEntity $e
            $rawChains[$e] = $raw
            Save-RawChain -Raw $raw -TargetEntity $e -DisplayName $dName `
                          -Dir $BackupPath -Hostname $UagHost
        }
        if ($ExportSettings) {
            Export-UagSettings -Token $Token -Dir $BackupPath `
                               -Format $ExportFormat -Hostname $UagHost `
                               -AdminUI:$AdminUIINI
        }
        # The Certificate Inventory as the before-picture of every other
        # certificate on the appliance, one PEM file each (same timestamp as
        # the chains).
        $invSettings = Get-UagAllSettings -Token $Token
        if ($null -eq $invSettings) {
            Write-Host '  Certificate inventory skipped (settings unavailable).' -ForegroundColor DarkGray
            Write-Log 'WARN' 'Pipeline backup: certificate inventory skipped (GET /config/settings failed)'
        } else {
            $invRecords = @()
            foreach ($e in $entities) {
                $invRecords += ConvertTo-UagServerCertRecord -Details $readDetails[$e] -Raw $rawChains[$e] `
                                   -Entity $e -DisplayName $entityDisplay[$e]
            }
            $invRecords += @(Get-UagCertInventory -Settings $invSettings `
                                 -AuthMethods (Get-UagAuthMethodCertificates -Token $Token) `
                                 -SystemSettings (Get-UagSystemSettings -Token $Token))
            Write-Host ''
            Format-UagCertInventory -Records $invRecords -WarnDays $ExpiryWarningDays
            $invCerts = @($invRecords | Where-Object { $_.Kind -ne 'PrivateKeyPresent' })
            $invLocs  = @($invRecords | Select-Object -ExpandProperty Location -Unique).Count
            Write-Log 'INFO' ("Pipeline backup: certificate inventory, {0} certificate(s) in {1} location(s)" -f `
                              $invCerts.Count, $invLocs)
            Write-Host ''
            $null = Save-UagCertInventory -Records @($invRecords | Where-Object { $_.Kind -ne 'Server' }) `
                        -Dir $BackupPath -Hostname $UagHost
        }
        # v1.06: every SAML metadata document, as XML files with the same stamp.
        $mdRecords = @(Get-UagSamlMetadataSet -Token $Token -Settings $invSettings -SpHostName $SamlSpHostName)
        Write-Host ''
        $null = Save-UagSamlMetadata -Records $mdRecords -Dir $BackupPath -Hostname $UagHost
    }

    # ── Step: Quiesce ────────────────────────────────────────────────────────
    if ($WithQuiesce) {
        $step++
        $el = Get-PipelineElapsed $pStart
        Write-Host ''
        Write-Host ("[$el]  Step $step/$nSteps — Enable quiesce mode") -ForegroundColor Cyan
        Write-Log 'ACTION' "Pipeline Step $step/$nSteps — Quiesce"

        Set-UagQuiesceMode -Token $Token -Enable $true
        $quiesceEnabled = $true
        Write-Host '  Quiesce mode ENABLED — UAG will refuse new connections.' -ForegroundColor Yellow
        Write-Log 'ACTION' "Quiesce enabled on ${UagHost}"

        # ── Step: Drain ──────────────────────────────────────────────────────
        $step++
        $el = Get-PipelineElapsed $pStart
        Write-Host ''
        Write-Host ("[$el]  Step $step/$nSteps — Waiting for active sessions to drain") -ForegroundColor Cyan
        Write-Log 'INFO' "Pipeline Step $step/$nSteps — Drain (timeout: ${DrainTimeoutMinutes}m)"

        $drainDeadline = (Get-Date).AddMinutes($DrainTimeoutMinutes)

        while ($true) {
            $stats  = Get-UagStats -Token $Token
            $authed = if ($stats) { [int]($stats.authenticatedSessionCount ?? 0) } else { 0 }
            $el     = Get-PipelineElapsed $pStart

            if ($authed -eq 0) {
                Write-Host "  [$el]  Sessions: 0 — drain complete." -ForegroundColor Green
                Write-Log 'INFO' "Drain complete — 0 authenticated sessions"
                break
            }

            $drainLeft   = [math]::Max(0, [int]($drainDeadline - (Get-Date)).TotalMinutes)
            $overallLeft = if ($overallDeadline) {
                "  Overall: $([math]::Max(0,[int]($overallDeadline-(Get-Date)).TotalMinutes))m"
            } else { '' }
            Write-Host ("  [$el]  Active sessions: $authed  |  Drain timeout: ${drainLeft}m remaining$overallLeft") `
                -ForegroundColor Yellow

            $drainHit   = (Get-Date) -ge $drainDeadline
            $overallHit = $overallDeadline -and ((Get-Date) -ge $overallDeadline)

            if ($drainHit -or $overallHit) {
                $reason = if ($overallHit) {
                    "Overall timeout (${OverallTimeoutMinutes}m)"
                } else {
                    "Drain timeout (${DrainTimeoutMinutes}m)"
                }
                if ($ForceUpdate) {
                    Write-Host ("  [$el]  $reason reached — -ForceUpdate set." +
                                " Proceeding with $authed session(s) still active.") -ForegroundColor Red
                    Write-Log 'WARN' "$reason reached — forcing update with $authed session(s) active"
                    break
                } else {
                    Write-Log 'ERROR' "$reason reached with $authed session(s) still active — aborting"
                    throw ("$reason reached with $authed session(s) still active. " +
                           "Use -ForceUpdate to proceed anyway, or increase -DrainTimeoutMinutes.")
                }
            }

            Start-Sleep -Seconds 30
        }
    }

    # ── Step: Update certificate(s) ─────────────────────────────────────────
    $step++
    $el = Get-PipelineElapsed $pStart
    Write-Host ''
    Write-Host ("[$el]  Step $step/$nSteps — Apply certificate update") -ForegroundColor Cyan
    Write-Log 'ACTION' "Pipeline Step $step/$nSteps — Update"

    foreach ($e in $entities) {
        $dName = $entityDisplay[$e]
        if ($isPem) {
            Update-CertPem -Token $Token -TargetEntity $e `
                -ChainPemPath $CertChainPemPath -KeyPemPath $PrivateKeyPemPath
        } else {
            if (-not $script:_pfxPassword) {
                $script:_pfxPassword = Read-Host '  PFX Password (press Enter if none)' -AsSecureString
            }
            Update-CertPfx -Token $Token -TargetEntity $e `
                -PfxFilePath $PfxPath -Password $script:_pfxPassword -Alias $PfxAlias
        }
        Write-Host "  -> '$dName' certificate updated successfully." -ForegroundColor Green
        Write-Log 'ACTION' "[$dName] Certificate updated successfully"
    }

    # ── Step: Secure Email Gateway SSL certificate (PFX) ─────────────────────
    if ($script:_doSeg) {
        $step++
        $el = Get-PipelineElapsed $pStart
        Write-Host ''
        Write-Host ("[$el]  Step $step/$nSteps — Apply SEG SSL certificate") -ForegroundColor Cyan
        Write-Log 'ACTION' "Pipeline Step $step/$nSteps — SEG certificate"
        if (@($entities).Count -gt 0) {
            # The server-cert apply restarts 9443; wait for it before the SEG PUT.
            $Token = Wait-UagApiRecovery -Token $Token -PStart $pStart `
                         -Deadline (Get-Date).AddMinutes($UnquiesceWaitMinutes)
        }
        if (-not (Invoke-SegCertUpdate -Token $Token)) {
            Write-Host '  -> SEG step skipped.' -ForegroundColor Yellow
        }
    }

    # ── Step: Unquiesce and verify service recovery ──────────────────────────
    if ($WithQuiesce) {
        $step++
        $el = Get-PipelineElapsed $pStart
        Write-Host ''
        Write-Host ("[$el]  Step $step/$nSteps — Disable quiesce and verify service recovery") -ForegroundColor Cyan
        Write-Log 'ACTION' "Pipeline Step $step/$nSteps — Unquiesce"

        # Cert update (especially admin interface) briefly restarts the UAG's
        # REST service on port 9443.  Retry until the API accepts the call.
        $el = Get-PipelineElapsed $pStart
        Write-Host ("  [$el]  Waiting for management API to recover after cert update...") `
            -ForegroundColor Yellow
        $unqDeadline = (Get-Date).AddMinutes($UnquiesceWaitMinutes)
        $unqDone     = $false
        while (-not $unqDone) {
            try {
                Set-UagQuiesceMode -Token $Token -Enable $false
                $unqDone = $true
            } catch {
                # Probe the TCP port to distinguish "still restarting" from
                # "API is up but session was invalidated by the restart".
                # The HTTP status alone does not tell them apart: an expired SAML
                # session answers with a 302 (not followed, so it lands here)
                # and an expired token with a 401/403.
                $portOpen = $false
                try {
                    $tcp  = [System.Net.Sockets.TcpClient]::new()
                    $ar   = $tcp.BeginConnect($UagHost, $AdminPort, $null, $null)
                    $portOpen = $ar.AsyncWaitHandle.WaitOne(2000)
                    if ($portOpen) { try { $tcp.EndConnect($ar) } catch {} }
                    $tcp.Close()
                } catch {}

                if ($portOpen) {
                    # Port is accepting connections — session expired; re-authenticate
                    $el = Get-PipelineElapsed $pStart
                    Write-Host ("  [$el]  API is responding — session expired; " +
                                "re-authenticating...") -ForegroundColor Yellow
                    $reauthed = $false
                    try {
                        $newTok = Invoke-UagReAuth
                        if ($newTok) { $Token = $newTok }
                        Write-Log 'ACTION' "Re-authenticated after API restart during unquiesce"
                        $reauthed = $true
                    } catch {
                        Write-Log 'WARN' "Re-auth attempt failed: $($_.Exception.Message)"
                    }
                    if ($reauthed) { continue }
                }

                if ($overallDeadline -and (Get-Date) -ge $overallDeadline) {
                    throw "Overall timeout (${OverallTimeoutMinutes}m) reached while waiting " +
                          "for management API to recover. UAG is still quiesced — " +
                          "disable quiesce manually."
                }
                if ((Get-Date) -ge $unqDeadline) {
                    throw "Unable to disable quiesce — management API did not " +
                          "recover within ${UnquiesceWaitMinutes} minutes. " +
                          "Disable quiesce manually or increase " +
                          "-UnquiesceWaitMinutes."
                }
                $el = Get-PipelineElapsed $pStart
                Write-Host ("  [$el]  API not yet available — retrying in 10s...") `
                    -ForegroundColor DarkYellow
                Start-Sleep -Seconds 10
            }
        }
        $quiesceEnabled = $false
        Write-Host '  Quiesce mode DISABLED — UAG returning to service...' -ForegroundColor Green
        Write-Log 'ACTION' "Quiesce disabled on ${UagHost}"

        $recovDeadline = (Get-Date).AddMinutes(5)
        $recovered     = $false
        Start-Sleep -Seconds 8   # brief pause before first check

        while ((Get-Date) -lt $recovDeadline) {
            $stats  = Get-UagStats      -Token $Token
            $qMode  = Get-UagQuiesceMode -Token $Token
            $status = if ($stats) { $stats.overAllStatus.status } else { $null }
            $el     = Get-PipelineElapsed $pStart

            if ($status -eq 'RUNNING' -and $qMode -eq $false) {
                Write-Host "  [$el]  UAG is RUNNING — quiesce disabled. Service recovery confirmed." `
                    -ForegroundColor Green
                Write-Log 'INFO' "Service recovery confirmed — status: RUNNING, quiesce: disabled"
                $recovered = $true
                Format-UagStats -Stats $stats -QuiesceMode $qMode
                break
            }

            $qStr    = if ($null -ne $qMode) {
                if ($qMode) { 'quiesce: ON' } else { 'quiesce: off' }
            } else { 'quiesce: unknown' }
            $recLeft = [math]::Max(0, [int]($recovDeadline - (Get-Date)).TotalSeconds)
            Write-Host ("  [$el]  Status: $($status ?? 'Unknown')  |  $qStr  |  " +
                        "Recovery check in 15s (${recLeft}s remaining)") -ForegroundColor Yellow
            Start-Sleep -Seconds 15
        }

        if (-not $recovered) {
            Write-Host '  Service recovery not confirmed within 5 min. Verify UAG status manually.' `
                -ForegroundColor DarkYellow
            Write-Log 'WARN' "Service recovery not confirmed within 5 minutes — manual verification required"
        }
    }

    # ── Step: Verify new certificate ─────────────────────────────────────────
    $step++
    $el = Get-PipelineElapsed $pStart
    Write-Host ''
    Write-Host ("[$el]  Step $step/$nSteps — Verify new certificate") -ForegroundColor Cyan
    Write-Log 'INFO' "Pipeline Step $step/$nSteps — Verify"

    # Without -WithQuiesce nothing has waited for the 9443 restart the apply
    # triggers (the unquiesce step does that on the quiesce path). Seen on
    # 2606: the verify ran into the restart and failed with "Authentication
    # failed" although the certificate was already applied.
    if (-not $WithQuiesce) {
        $Token = Wait-UagApiRecovery -Token $Token -PStart $pStart `
                     -Deadline (Get-Date).AddMinutes($UnquiesceWaitMinutes)
    }

    foreach ($e in $entities) {
        $dName   = $entityDisplay[$e]
        $details = Get-CertDetails -Token $Token -TargetEntity $e
        if ($details -is [string]) {
            throw ("Verify for '$dName' returned the login page instead of certificate " +
                   "details (session not authenticated). The certificate IS applied; " +
                   "confirm it with a Get run.")
        }
        Format-CertReport -Details $details -TargetEntity $e -DisplayName $dName -WarnDays $ExpiryWarningDays
        $serial = $details.PSObject.Properties['SerialNumber']?.Value ??
                  $details.PSObject.Properties['serialNumber']?.Value ?? 'N/A'
        $expiry = $details.PSObject.Properties['Expiry']?.Value ??
                  $details.PSObject.Properties['notAfter']?.Value ?? 'N/A'
        Write-Log 'INFO' "[$dName] New cert — Serial: $serial  Expiry: $expiry"
    }
    if ($script:_doSeg) {
        $segObj = Get-UagSegSettings -Token $Token
        if ($segObj) {
            $segNow = Get-UagSegCertReport -Settings ([pscustomobject]@{
                edgeServiceSettingsList = [pscustomobject]@{ edgeServiceSettingsList = @($segObj) } })
            if ($segNow) {
                Write-Host ''
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                Write-Host 'Secure Email Gateway SSL Certificate' -ForegroundColor Cyan
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                foreach ($wl in (Format-WrapText -Text $segNow.Detail -Width 72 `
                                    -FirstPrefix '  ' -ContinuationPrefix '  ')) { Write-Host $wl }
                Write-Log 'INFO' "[SEG] $($segNow.Detail)"
            }
        }
    }

    # ── Summary ───────────────────────────────────────────────────────────────
    $total = (Get-Date) - $pStart
    $hms   = '{0}h {1}m {2}s' -f [int]$total.TotalHours, $total.Minutes, $total.Seconds
    Write-Host ''
    Write-Host ('─' * 72) -ForegroundColor DarkGray
    Write-Host ("  Pipeline complete.  Total time: $hms") -ForegroundColor Cyan
    Write-Host ('─' * 72) -ForegroundColor DarkGray
    Write-Log 'INFO' "Pipeline complete | Duration: $hms"

    } catch {
        # Safety net: if quiesce was enabled and something failed, attempt to restore service
        if ($quiesceEnabled) {
            Write-Host ''
            Write-Host '  ERROR: Pipeline failed while quiesce was active.' -ForegroundColor Red
            Write-Host '  Attempting to re-enable UAG service (disable quiesce)...' -ForegroundColor Yellow
            Write-Log 'WARN' "Pipeline failed mid-run with quiesce active — attempting auto-unquiesce"
            try {
                # Retry in case API is mid-restart after a cert update
                $autoDeadline = (Get-Date).AddMinutes(2)
                $autoDone     = $false
                while (-not $autoDone) {
                    try {
                        Set-UagQuiesceMode -Token $Token -Enable $false
                        $autoDone = $true
                    } catch {
                        $portOpen = $false
                        try {
                            $tcp  = [System.Net.Sockets.TcpClient]::new()
                            $ar   = $tcp.BeginConnect($UagHost, $AdminPort, $null, $null)
                            $portOpen = $ar.AsyncWaitHandle.WaitOne(2000)
                            if ($portOpen) { try { $tcp.EndConnect($ar) } catch {} }
                            $tcp.Close()
                        } catch {}
                        if ($portOpen) {
                            $reauthed = $false
                            try {
                                $newTok = Invoke-UagReAuth
                                if ($newTok) { $Token = $newTok }
                                $reauthed = $true
                            } catch {}
                            if ($reauthed) { continue }
                        }
                        if ((Get-Date) -ge $autoDeadline) { throw }
                        Start-Sleep -Seconds 10
                    }
                }
                Write-Host '  Quiesce disabled — UAG returned to service.' -ForegroundColor Green
                Write-Log 'ACTION' "Auto-unquiesce successful after pipeline failure"
            } catch {
                Write-Host '  Auto-unquiesce FAILED. Manually disable quiesce on the UAG immediately.' `
                    -ForegroundColor Red
                Write-Log 'ERROR' "Auto-unquiesce failed: $($_.Exception.Message)"
            }
        }
        throw
    }
}

# ============================================================
#  SAML / browser auth — W3C WebDriver helper (Safari)
# ============================================================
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

# ============================================================
#  SAML / browser auth — browser discovery
# ============================================================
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

# ============================================================
#  SAML / browser auth — CDP WebSocket helper
# ============================================================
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

# ============================================================
#  SAML auth — dispatcher
# ============================================================
function Get-UagJwtViaSaml {
    $adminBase = "https://${UagHost}:${AdminPort}"
    $samlUrl   = "$adminBase/saml2/authenticate?registrationId=admin"

    # ── Step 1: Locate browser before any network calls ───────────────────────
    $chromeBrowser = $null
    $useSafariWd   = $false

    if ($Browser -eq 'Safari') {
        if (-not $IsMacOS) {
            throw "Safari is only available on macOS. Use Chrome, Edge, Firefox, or Chromium on Windows."
        }
        if (-not (Test-Path '/usr/bin/safaridriver')) {
            throw "safaridriver not found. Ensure Safari is installed on this Mac."
        }
        Write-Warning ("Safari has known reliability issues with SAML authentication on macOS 26+. " +
                       "If it hangs, authenticate in Safari, then switch to Terminal and press ENTER. " +
                       "Chrome or Edge is strongly recommended for SAML.")
        $useSafariWd = $true
    } elseif ($Browser) {
        $chromeBrowser = Resolve-BrowserByName -Name $Browser
    } else {
        $chromeBrowser = try { Find-ChromiumBrowser } catch { $null }
        $useSafariWd   = -not $chromeBrowser -and $IsMacOS -and (Test-Path '/usr/bin/safaridriver')
        if (-not $chromeBrowser -and -not $useSafariWd) {
            throw ("No supported browser found. Install Google Chrome or Microsoft Edge to use -SamlAuth.")
        }
        if ($useSafariWd) {
            Write-Warning ("No Chromium-based browser found — falling back to Safari WebDriver. " +
                           "Safari has known reliability issues with SAML on macOS 26+. " +
                           "Install Google Chrome for a reliable experience.")
        }
    }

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
        try { $sc = [int]$_.Exception.Response.StatusCode } catch { }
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

# ============================================================
#  SAML auth — Safari WebDriver path
# ============================================================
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

# ============================================================
#  SAML auth — Chromium CDP path
# ============================================================
function Get-UagJwtViaSamlCdp {
    param([string] $AdminBase, [string] $SamlUrl, [string] $BrowserExe)

    # Firefox uses WebDriver BiDi on the debug port, not Chrome CDP.
    # Route it to geckodriver instead; fail fast if geckodriver is not installed.
    if ($BrowserExe -match '[/\\][Ff]irefox(\.exe)?$') {
        $geckoDriver = Find-GeckoDriver
        if (-not $geckoDriver) {
            Write-Host ""
            Write-Host "Firefox requires geckodriver for SAML authentication." -ForegroundColor Red
            Write-Host "Firefox does not support Chrome DevTools Protocol (CDP);" -ForegroundColor Yellow
            Write-Host "geckodriver provides the WebDriver bridge needed." -ForegroundColor Yellow
            Write-Host ""
            Write-Host "Install geckodriver:" -ForegroundColor Cyan
            Write-Host "  macOS   : brew install geckodriver" -ForegroundColor White
            Write-Host "  Windows : https://github.com/mozilla/geckodriver/releases" -ForegroundColor White
            Write-Host ""
            Write-Host "Then re-run, or use -Browser Chrome or -Browser Edge instead." -ForegroundColor Yellow
            Write-Host ""
            throw "geckodriver not found — see installation instructions above."
        }
        return Get-UagJwtViaSamlWebDriver -AdminBase $AdminBase -SamlUrl $SamlUrl `
            -DriverExe $geckoDriver -BrowserName 'firefox'
    }

    $browser   = $BrowserExe
    $debugPort = 19843
    $tmpDir    = Join-Path ([IO.Path]::GetTempPath()) "uag-cdp-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"

    $bArgs = [Collections.Generic.List[string]]::new()
    if ($SkipCertificateCheck) { $bArgs.Add('--ignore-certificate-errors') }
    $bArgs.AddRange([string[]]@(
        "--remote-debugging-port=$debugPort",
        "--user-data-dir=$tmpDir",
        '--no-first-run',
        '--no-default-browser-check',
        $SamlUrl
    ))

    Write-Host ""
    Write-Host "Opening browser for SAML authentication..." -ForegroundColor Cyan
    Write-Host "Log in, then wait — the script continues automatically once detected." -ForegroundColor Yellow

    $brwOut = [IO.Path]::GetTempFileName()
    $brwErr = [IO.Path]::GetTempFileName()
    $proc = Start-Process -FilePath $browser -ArgumentList $bArgs -PassThru `
                          -RedirectStandardOutput $brwOut `
                          -RedirectStandardError  $brwErr
    try {
        $cdpBase = "http://127.0.0.1:$debugPort"
        $deadline = (Get-Date).AddSeconds(20)
        $ready = $false
        while ((Get-Date) -lt $deadline) {
            try   { Invoke-RestMethod "$cdpBase/json/version" -ErrorAction Stop | Out-Null; $ready = $true; break }
            catch { Start-Sleep -Milliseconds 400 }
        }
        if (-not $ready) { throw "Browser CDP did not start within 20 s. Is port $debugPort already in use?" }

        $deadline  = (Get-Date).AddMinutes(5)
        $adminPage = $null
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 800
            try {
                $pages = Invoke-RestMethod "$cdpBase/json/list" -ErrorAction Stop
                $adminPage = $pages | Where-Object {
                    $_.type -eq 'page' -and
                    $_.url  -match [regex]::Escape($AdminBase) -and
                    $_.url  -notmatch 'saml|authenticate|/login|workspaceone|vmware|okta|microsoftonline|adfs'
                } | Select-Object -First 1
                if ($adminPage) { break }
            } catch { }
        }
        if (-not $adminPage) {
            throw ("SAML authentication was not completed within 5 minutes. " +
                   "Complete the login in the browser window before the timer expires.")
        }

        Write-Host "Admin page detected. Verifying and extracting API token..." -ForegroundColor Green
        Start-Sleep -Seconds 2

        $script:_cdpId = 0
        $script:_cdpWs = [Net.WebSockets.ClientWebSocket]::new()
        $script:_cdpWs.ConnectAsync(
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
                Write-Host "  Session cookie auth confirmed — proceeding without JWT." -ForegroundColor DarkCyan
                Write-Log 'ACTION' "Session cookie auth established (CDP/cookie method)"
                return ''
            }

            throw ("SAML auth succeeded but token extraction failed. " +
                   "jwt/login: '$tok2'  cookie-probe: '$probe'. " +
                   "As a fallback, enable local admin password auth on the UAG and use -AdminCredential.")
        } finally {
            try {
                $script:_cdpWs.CloseAsync(
                    [Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done',
                    [Threading.CancellationToken]::None
                ).GetAwaiter().GetResult()
            } catch { }
            $script:_cdpWs.Dispose()
            $script:_cdpWs = $null
        }
    } finally {
        try { $proc.Kill() } catch { }
        Start-Sleep -Milliseconds 500
        Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
        Remove-Item -Force $brwOut, $brwErr -ErrorAction SilentlyContinue
    }
}

# ============================================================
#  Main execution
# ============================================================
$isUpdate = $PSCmdlet.ParameterSetName -like 'Update*'
$isSaml   = $PSCmdlet.ParameterSetName -like '*Saml*'
$isPem    = $PSCmdlet.ParameterSetName -like '*Pem'

# ── Logging initialisation ────────────────────────────────────────────────
$script:_logStart = Get-Date
# Every file this run writes (chains, inventory PEMs, exports, side files)
# carries the same timestamp, so one stamp selects one run.
$script:_runStamp = $script:_logStart.ToString('yyyyMMdd-HHmmss')
$_logBase = if ($PSBoundParameters.ContainsKey('LogPath') -and -not [string]::IsNullOrWhiteSpace($LogPath)) {
    $LogPath
} else {
    if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
}
if (-not (Test-Path $_logBase -PathType Container)) {
    New-Item -ItemType Directory -Path $_logBase -Force -ErrorAction SilentlyContinue | Out-Null
}
$script:_logFile = Join-Path $_logBase 'UAGCertManager.log'
$_bar  = '─' * 70
$_user = [System.Environment]::UserName
$_mach = [System.Environment]::MachineName
@(
    "",
    $_bar,
    "Session : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  |  User: $_user  |  Host: $_mach",
    "Script  : Get-UAGServerCertificate.ps1 v$script:ScriptVersion",
    $_bar
) | Add-Content -LiteralPath $script:_logFile -Encoding UTF8

# ── Interactive prompting when launched without arguments ─────────────────
if (-not $UagHost) {
    Write-Host ""
    Write-Host "  This script will not modify any UAG settings in its current form." -ForegroundColor DarkYellow
    Write-Host "  To see more information on how to update UAG certificates, how to" -ForegroundColor DarkYellow
    Write-Host "  use SAML authentication, and any other custom switches, launch" -ForegroundColor DarkYellow
    Write-Host "  this script with '-Help'." -ForegroundColor DarkYellow
    Write-Host ""
    $UagHost = Read-Host "  UAG Host (Management NIC)"
    if ([string]::IsNullOrWhiteSpace($UagHost)) { throw "UAG Host is required." }
    $baseUrl = "https://${UagHost}:${AdminPort}/rest"
}

# Map user-facing interface names to UAG REST API entity values
$interfaceToApi = @{ 'Internet' = 'end_user'; 'Admin' = 'admin' }
$entityDisplay  = @{ 'end_user' = 'Internet Interface'; 'admin' = 'Admin Interface' }

$entities = switch ($Interface) {
    'Both'  { 'end_user', 'admin' }
    'All'   { 'end_user', 'admin' }
    'SEG'   { ,@() }
    default { @($interfaceToApi[$Interface]) }
}
# Secure Email Gateway SSL certificate (PFX only; PUT /config/edgeservice/seg)
$script:_doSeg          = $Interface -in @('SEG', 'All')
$script:_segPfxPassword = $null
if ($script:_doSeg -and $isUpdate -and $isPem) {
    throw ("-Interface $Interface targets the Secure Email Gateway SSL certificate, which " +
           "accepts a PFX/P12 only. Use -PfxPath (and optionally -SegPfxPath).")
}
if ($SegPfxPath -and -not $script:_doSeg) {
    throw "-SegPfxPath is only used with -Interface SEG or All."
}
if ($SegPfxPath -and -not (Test-Path -LiteralPath $SegPfxPath -PathType Leaf)) {
    throw "-SegPfxPath file not found: $SegPfxPath"
}

# ── Validate the public-certificate (trust store) operations ──────────────
# Exactly one family per run: Trusted Certificates (-AddTrustedCert /
# -RemoveTrustedCert), X.509 CA list (-X509CaCertPemPath / -RemoveX509CaCert),
# SecurID server certificate (-SecurIdCertPemPath). Each is a single PUT.
$isTrustAdd  = -not [string]::IsNullOrWhiteSpace($AddTrustedCert)
$isTrustRem  = -not [string]::IsNullOrWhiteSpace($RemoveTrustedCert)
$isX509Op    = (-not [string]::IsNullOrWhiteSpace($X509CaCertPemPath)) -or (-not [string]::IsNullOrWhiteSpace($RemoveX509CaCert))
$isSecurIdOp = -not [string]::IsNullOrWhiteSpace($SecurIdCertPemPath)
$trustFamilies = @(@(($isTrustAdd -or $isTrustRem), $isX509Op, $isSecurIdOp) | Where-Object { $_ }).Count
$isTrustOp   = $trustFamilies -gt 0
if ($trustFamilies -gt 1) {
    throw ("Run one trust-store change per command: Trusted Certificates (-AddTrustedCert/-RemoveTrustedCert), " +
           "X.509 CA certificates (-X509CaCertPemPath/-RemoveX509CaCert) or the SecurID server certificate " +
           "(-SecurIdCertPemPath) — not a combination.")
}
if ($isTrustAdd -and $isTrustRem) {
    throw "Cannot specify both -AddTrustedCert and -RemoveTrustedCert. To replace an entry, run -AddTrustedCert with the same -TrustedCertName."
}
if (($isTrustAdd -or $isTrustRem) -and -not $TrustedCertTarget) {
    throw "-AddTrustedCert / -RemoveTrustedCert need -TrustedCertTarget Horizon, ReverseProxy, Tunnel, SEG, ContentGateway, ApplianceUpdates or OutboundProxy."
}
if ($TrustedCertTarget -and -not ($isTrustAdd -or $isTrustRem)) {
    throw "-TrustedCertTarget is only used with -AddTrustedCert or -RemoveTrustedCert."
}
if ($TrustedCertName -and -not $isTrustAdd) {
    throw "-TrustedCertName is only used with -AddTrustedCert (for -RemoveTrustedCert the name IS the argument)."
}
if ($ReverseProxyInstance -and $TrustedCertTarget -ne 'ReverseProxy') {
    throw "-ReverseProxyInstance is only used with -TrustedCertTarget ReverseProxy."
}
if ($TrustedCertTarget -eq 'ReverseProxy' -and [string]::IsNullOrWhiteSpace($ReverseProxyInstance)) {
    throw "-TrustedCertTarget ReverseProxy needs -ReverseProxyInstance <instanceId> (the Instance Id shown in the admin UI, e.g. vCenter)."
}
if ($OutboundProxyName -and $TrustedCertTarget -ne 'OutboundProxy') {
    throw "-OutboundProxyName is only used with -TrustedCertTarget OutboundProxy."
}
if ($TrustedCertTarget -eq 'OutboundProxy' -and [string]::IsNullOrWhiteSpace($OutboundProxyName)) {
    throw "-TrustedCertTarget OutboundProxy needs -OutboundProxyName <name>."
}
if ($isTrustOp -and ($Quiesce -or $Unquiesce -or $LockConfig -or $UnlockConfig)) {
    throw "Run the trust-store change and the quiesce / configuration-lock change as separate commands."
}
if ($isTrustOp -and $ExportSettings) {
    throw "Run -ExportSettings as a separate command before or after the trust-store change."
}
foreach ($pair in @(@('-AddTrustedCert', $AddTrustedCert), @('-X509CaCertPemPath', $X509CaCertPemPath), @('-SecurIdCertPemPath', $SecurIdCertPemPath))) {
    if ($pair[1] -and -not (Test-Path -LiteralPath $pair[1] -PathType Leaf)) {
        throw "$($pair[0]) file not found: $($pair[1])"
    }
}
# Load and vet the certificate file now (private key / junk refused with a
# clear message) — before the SAML browser opens.
$script:_trustCertFile = $null
if ($isTrustAdd)       { $script:_trustCertFile = Get-UagPublicCertFile -Path $AddTrustedCert }
elseif ($X509CaCertPemPath) { $script:_trustCertFile = Get-UagPublicCertFile -Path $X509CaCertPemPath }
elseif ($isSecurIdOp)  { $script:_trustCertFile = Get-UagPublicCertFile -Path $SecurIdCertPemPath }

# Validate ExportSettings requires BackupPath
if ($ExportSettings -and [string]::IsNullOrWhiteSpace($BackupPath)) {
    throw "-ExportSettings requires -BackupPath to specify where to save the file."
}

# Validate SamlSpHostName requires BackupPath (v1.06)
if (-not [string]::IsNullOrWhiteSpace($SamlSpHostName) -and [string]::IsNullOrWhiteSpace($BackupPath)) {
    throw "-SamlSpHostName requires -BackupPath (the generated SP metadata is saved there)."
}

# Validate incompatible switch combinations
# In pipeline mode backup-before-update is the intended workflow — skip these guards.
if ($isUpdate -and -not $Pipeline -and $BackupPath) {
    throw ("Cannot combine a certificate update (-PfxPath or -CertChainPemPath) with -BackupPath " +
           "in standalone mode. Use -Pipeline to run backup-then-update in one command, " +
           "or back up first as a separate run then update separately.")
}
if ($isUpdate -and -not $Pipeline -and $ExportSettings) {
    throw ("Cannot combine a certificate update with -ExportSettings in standalone mode. " +
           "Use -Pipeline to include settings export in the rotation workflow, " +
           "or export settings separately before or after the certificate update.")
}

# Validate BackupPath early
if ($PSBoundParameters.ContainsKey('BackupPath')) {
    if ([string]::IsNullOrWhiteSpace($BackupPath)) {
        throw "-BackupPath requires a directory path (e.g. -BackupPath /tmp/UAG-CertBackups)."
    }
    if (Test-Path $BackupPath -PathType Leaf) {
        throw "'$BackupPath' is a file. Provide a directory path for -BackupPath."
    }
    if (-not (Test-Path $BackupPath)) {
        $parentPath = Split-Path $BackupPath -Parent
        if ($parentPath -and -not (Test-Path $parentPath)) {
            throw "Cannot use '$BackupPath' — parent directory '$parentPath' does not exist."
        }
    }
}

# ── Validate quiesce/unquiesce mutual exclusion ───────────────────────────
if ($Quiesce -and $Unquiesce) {
    throw "Cannot specify both -Quiesce and -Unquiesce simultaneously."
}
$isQuiesceOp = $Quiesce -or $Unquiesce

# ── Validate the configuration-lock operation ─────────────────────────────
if ($LockConfig -and $UnlockConfig) {
    throw "Cannot specify both -LockConfig and -UnlockConfig."
}
$isLockOp = $LockConfig -or $UnlockConfig
if ($isLockOp -and -not $Service) {
    throw "-LockConfig / -UnlockConfig need -Service Tunnel, SEG or ContentGateway."
}
if ($Service -and -not $isLockOp) {
    throw "-Service is only used with -LockConfig or -UnlockConfig."
}
if ($isLockOp -and $isQuiesceOp) {
    throw "Run the configuration lock change and the quiesce change as separate commands."
}

# Log session context now that all parameters are resolved
$_mode     = if ($isUpdate) { if ($isPem) { 'Update/PEM' } else { 'Update/PFX' } } elseif ($isTrustOp) { 'TrustStore' } else { 'Get' }
$_credUser = if ($AdminCredential) { $AdminCredential.UserName } elseif ($isSaml) { '' } else { 'prompted' }
$_auth     = if ($isSaml) { 'SamlAuth' } else { "AdminCredential($_credUser)" }
Write-Log 'INFO' "UAG: ${UagHost}:${AdminPort}  |  Mode: $_mode  |  Interface: $Interface  |  Auth: $_auth"
if ($BackupPath) { Write-Log 'INFO' "Backup path: $BackupPath" }

# ── Service restart notice (before any credential prompt or SSO browser) ──
# Parameter-only: lists the services the requested change will or may
# restart and asks "Do you wish to continue? [y/N]" (Enter = No);
# -ApproveRestart answers it in advance. The Pipeline always triggers it
# when the Admin Interface is included (the apply restarts port 9443).
$restartImpacts = @(Get-UagRestartImpacts)
if ($restartImpacts.Count -gt 0 -and -not (Confirm-UagRestartImpact -Impacts $restartImpacts)) {
    Add-Content -LiteralPath $script:_logFile -Value ('─' * 70) -Encoding UTF8
    return
}

if (-not $isSaml -and -not $AdminCredential) {
    $inputUser       = Read-Host "  Admin Username (default: admin)"
    $adminUser       = if ([string]::IsNullOrWhiteSpace($inputUser)) { 'admin' } else { $inputUser.Trim() }
    $adminPass       = Read-Host "  Admin Password (obfuscated)" -AsSecureString
    $AdminCredential = [System.Management.Automation.PSCredential]::new($adminUser, $adminPass)
}

if (-not $isSaml -and $_credUser -eq 'prompted') {
    Write-Log 'INFO' "Admin user (prompted): $($AdminCredential.UserName)"
}

# Authenticate
$token = $null
try {
    $token = if ($isSaml) { Get-UagJwtViaSaml } else { Get-UagJwt -Credential $AdminCredential }
} catch {
    Write-Log 'ERROR' "Authentication failed: $($_.Exception.Message)"
    throw
}

try {
    # ── Pipeline mode — hand off to the automated rotation workflow ───────────
    if ($Pipeline) {
        Invoke-UagPipeline -Token $token
        $duration = [int]((Get-Date) - $script:_logStart).TotalSeconds
        Write-Log 'INFO' "Session completed successfully | Duration: ${duration}s"
        return
    }

    # ── Full settings export ──────────────────────────────────────────────────
    if ($ExportSettings) {
        Export-UagSettings -Token $token -Dir $BackupPath -Format $ExportFormat `
                           -Hostname $UagHost -AdminUI:$AdminUIINI
    }

    # ── Show live UAG status (Get mode and quiesce ops) ───────────────────────
    if (-not $isUpdate) {
        $uagStats    = Get-UagStats -Token $token
        $currentQMode = Get-UagQuiesceMode -Token $token
        Format-UagStats -Stats $uagStats -QuiesceMode $currentQMode
        if ($uagStats) {
            $authed = [int]($uagStats.authenticatedSessionCount ?? 0)
            $status = $uagStats.overAllStatus.status ?? 'Unknown'
            $qLog   = if ($null -ne $currentQMode) { " | Quiesce: $(if ($currentQMode) { 'ENABLED' } else { 'Disabled' })" } else { '' }
            Write-Log 'INFO' "UAG Status: $status | Connected Users (auth): $authed$qLog"
        } else {
            Write-Log 'WARN' "UAG live stats unavailable (endpoint may not be supported on this version)"
        }

        # ── Version-aware certificate guidance (advisory; Get/report only) ────
        if (-not $isQuiesceOp -and -not $isLockOp -and -not $isTrustOp) {
            $verInfo = Get-UagVersion -Stats $uagStats
            $vNotes  = Get-UagCertVersionNotes -VersionInfo $verInfo
            Write-Host ''
            Write-Host ("=" * 72) -ForegroundColor DarkGray
            Write-Host 'Version-Aware Certificate Notes' -ForegroundColor Cyan
            Write-Host ("=" * 72) -ForegroundColor DarkGray
            foreach ($n in $vNotes) {
                foreach ($wl in (Format-WrapText -Text $n -Width 72 `
                                    -FirstPrefix '  - ' -ContinuationPrefix '    ')) {
                    Write-Host $wl -ForegroundColor DarkGray
                }
            }
            if ($verInfo) {
                Write-Log 'INFO' "UAG release detected: $($verInfo.Raw) (normalised $($verInfo.Release))"
            }

            # Blast/Tunnel Proxy Certificate state (separate per-edge-service
            # cert; this tool does NOT rotate these — reported for awareness).
            $allSettings = Get-UagAllSettings -Token $token
            $proxyReport = Get-UagProxyCertReport -Settings $allSettings
            if ($null -ne $proxyReport) {
                Write-Host ''
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                Write-Host 'Blast / Tunnel Proxy Certificate (Horizon edge service)' -ForegroundColor Cyan
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                foreach ($pc in $proxyReport) {
                    $pcColor = if ($pc.Configured) { 'Yellow' } else { 'DarkGray' }
                    $pcFirst = '{0,-26} : ' -f $pc.Name
                    $pcCont  = ' ' * $pcFirst.Length
                    foreach ($wl in (Format-WrapText -Text $pc.Detail -Width 72 `
                                        -FirstPrefix $pcFirst -ContinuationPrefix $pcCont)) {
                        Write-Host $wl -ForegroundColor $pcColor
                    }
                    Write-Log 'INFO' "[$($pc.Name)] $($pc.Detail)"
                }
            }

            # Secure Email Gateway SSL Certificate (PFX uploaded in SEG
            # settings; reported only — rotation is not implemented).
            $segReport = Get-UagSegCertReport -Settings $allSettings
            if ($null -ne $segReport) {
                Write-Host ''
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                Write-Host 'Secure Email Gateway SSL Certificate (SEG edge service)' -ForegroundColor Cyan
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                $sgColor = if ($segReport.Configured) { 'Yellow' } else { 'DarkGray' }
                $sgFirst = '{0,-26} : ' -f $segReport.Name
                $sgCont  = ' ' * $sgFirst.Length
                foreach ($wl in (Format-WrapText -Text $segReport.Detail -Width 72 `
                                    -FirstPrefix $sgFirst -ContinuationPrefix $sgCont)) {
                    Write-Host $wl -ForegroundColor $sgColor
                }
                Write-Log 'INFO' "[$($segReport.Name)] $($segReport.Detail)"
            }

            # Configuration lock state of the UEM edge services (Tunnel, SEG,
            # Content Gateway): a locked service only takes local changes.
            $lockRows = @(Get-UagAwLockReport -Settings $allSettings)
            if ($lockRows.Count -gt 0) {
                Write-Host ''
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                Write-Host 'Configuration Lock (UEM console over-the-air updates)' -ForegroundColor Cyan
                Write-Host ("=" * 72) -ForegroundColor DarkGray
                foreach ($lr in $lockRows) {
                    $lrColor = if ($lr.Locked) { 'Yellow' } else { 'DarkGray' }
                    $lrFirst = '{0,-26} : ' -f $lr.Name
                    $lrCont  = ' ' * $lrFirst.Length
                    foreach ($wl in (Format-WrapText -Text $lr.Detail -Width 72 `
                                        -FirstPrefix $lrFirst -ContinuationPrefix $lrCont)) {
                        Write-Host $wl -ForegroundColor $lrColor
                    }
                    Write-Log 'INFO' "[$($lr.Name)] configuration $(if ($lr.Locked) { 'LOCKED' } else { 'unlocked' })"
                }
            }

            # Certificate inventory (v1.05): every certificate location the
            # aggregate exposes, plus the two auth-method objects it does not.
            # Printed after the server-certificate blocks (see below).
            $script:_certInventory = $null
            if (-not $NoInventory) {
                if ($null -eq $allSettings) {
                    Write-Host ''
                    Write-Host '  Certificate inventory skipped (settings unavailable).' -ForegroundColor DarkGray
                    Write-Log 'WARN' 'Certificate inventory skipped: GET /config/settings failed'
                } else {
                    $authCerts = Get-UagAuthMethodCertificates -Token $token   # certificate-auth, securid-auth
                    $sysSet    = Get-UagSystemSettings -Token $token           # legacy syslog TLS fields (optional)
                    $script:_certInventory = @(Get-UagCertInventory -Settings $allSettings `
                                                   -AuthMethods $authCerts -SystemSettings $sysSet)
                }
            }
        }
    }

    # ── Quiesce / Unquiesce operation ─────────────────────────────────────────
    if ($isQuiesceOp) {
        $enable = [bool]$Quiesce
        if ($null -ne $currentQMode -and $enable -eq $currentQMode) {
            $state = if ($enable) { 'already ENABLED' } else { 'already DISABLED' }
            Write-Host ""
            Write-Host "  Quiesce mode is $state on '${UagHost}' — no change made." -ForegroundColor Yellow
            Write-Log 'WARN' "Quiesce mode change requested but was already $(if ($enable) { 'ENABLED' } else { 'DISABLED' })"
        } else {
            Set-UagQuiesceMode -Token $token -Enable $enable
            Write-Host ""
            if ($enable) {
                Write-Host "  Quiesce mode ENABLED on '${UagHost}'." -ForegroundColor Yellow
                Write-Host "  The UAG will refuse new connections and drain existing sessions gracefully." -ForegroundColor DarkYellow
            } else {
                Write-Host "  Quiesce mode DISABLED on '${UagHost}'." -ForegroundColor Green
                Write-Host "  The UAG has been returned to service and will accept new connections." -ForegroundColor DarkGreen
            }
            Write-Log 'ACTION' "Quiesce mode set to $(if ($enable) { 'ENABLED' } else { 'DISABLED' }) on ${UagHost}"
            $null = Wait-UagQuiesceSettle -Token $token -Enable $enable   # v1.08: settle poll
        }
    }

    # ── Configuration lock operation (Tunnel / SEG / Content Gateway) ────────
    if ($isLockOp) {
        $null = Set-UagAwConfigLock -Token $token -Service $Service -Lock ([bool]$LockConfig) `
                    -Reinitialize ([bool]($UnlockConfig -and -not $NoReinitialize)) `
                    -WaitMinutes $RestartWaitMinutes
    }

    # ── Trust-store operation (trusted certs / X.509 CAs / SecurID cert) ─────
    if ($isTrustOp) {
        if ($isTrustAdd -or $isTrustRem) {
            $tOp   = if ($isTrustAdd) { 'Add' } else { 'Remove' }
            $tName = if ($isTrustAdd) {
                         if ($TrustedCertName) { $TrustedCertName } else { [System.IO.Path]::GetFileName($AddTrustedCert) }
                     } else { $RemoveTrustedCert }
            switch ($TrustedCertTarget) {
                'ApplianceUpdates' {
                    $null = Set-UagPackageUpdateTrustedCert -Token $token -Operation $tOp -Name $tName -CertFile $script:_trustCertFile
                }
                'OutboundProxy' {
                    $null = Set-UagOutboundProxyTrustedCert -Token $token -ProxyName $OutboundProxyName -Operation $tOp `
                                -Name $tName -CertFile $script:_trustCertFile
                }
                default {
                    $null = Set-UagEdgeServiceTrustedCert -Token $token -Target $TrustedCertTarget -InstanceId $ReverseProxyInstance `
                                -Operation $tOp -Name $tName -CertFile $script:_trustCertFile -WaitMinutes $RestartWaitMinutes
                }
            }
        } elseif ($isX509Op) {
            $null = Set-UagX509CaCertificates -Token $token -CertFile $script:_trustCertFile -RemoveSpec $RemoveX509CaCert
        } else {
            $null = Set-UagSecurIdServerCert -Token $token -CertFile $script:_trustCertFile
        }
        Write-Host ''
        if ($script:_trustWrites -gt 0) {
            Write-Host 'Trust-store change complete. Re-run in Get mode to review the appliance state.' -ForegroundColor Cyan
        } else {
            Write-Host 'No change was made; nothing was written to the appliance.' -ForegroundColor Yellow
        }
    }

    # Run the entity loop when:
    #  - Normal Get/Update mode (no quiesce or lock op), OR
    #  - Quiesce/lock op BUT -BackupPath was given (back up cert state before/after maintenance)
    $runEntities = (-not $isQuiesceOp -and -not $isLockOp -and -not $isTrustOp) -or $BackupPath
    foreach ($e in $(if ($runEntities) { $entities } else { @() })) {

        $dispName = $entityDisplay[$e]   # e.g. "Internet Interface" or "Admin Interface"

        if ($isUpdate) {
            # ── Backup before replacing (if requested) ───────────────────────
            if ($BackupPath) {
                Write-Host ""
                Write-Host "Backing up current '$dispName' certificate..." -ForegroundColor DarkGray
                $raw = Get-CertRaw -Token $token -TargetEntity $e
                Save-RawChain -Raw $raw -TargetEntity $e -DisplayName $dispName -Dir $BackupPath -Hostname $UagHost
            }

            # ── Push the new certificate ─────────────────────────────────────
            if ($isPem) {
                Update-CertPem -Token $token -TargetEntity $e `
                    -ChainPemPath $CertChainPemPath -KeyPemPath $PrivateKeyPemPath
            } else {
                if (-not $script:_pfxPassword) {
                    $script:_pfxPassword = Read-Host "  PFX Password (press Enter if none)" -AsSecureString
                }
                Update-CertPfx -Token $token -TargetEntity $e `
                    -PfxFilePath $PfxPath -Password $script:_pfxPassword -Alias $PfxAlias
            }
            Write-Host "  -> '$dispName' certificate updated successfully." -ForegroundColor Green
            Write-Log 'ACTION' "[$dispName] Certificate updated successfully"

        } else {
            # ── Report current certificate details ───────────────────────────
            $details = Get-CertDetails -Token $token -TargetEntity $e
            Format-CertReport -Details $details -TargetEntity $e -DisplayName $dispName -WarnDays $ExpiryWarningDays

            # Log cert details for audit
            $serial  = $details.PSObject.Properties['SerialNumber']?.Value ?? $details.PSObject.Properties['serialNumber']?.Value ?? 'N/A'
            $issuer  = $details.PSObject.Properties['Issuer']?.Value        ?? $details.PSObject.Properties['issuer']?.Value        ?? 'N/A'
            $subject = $details.PSObject.Properties['Subject']?.Value       ?? $details.PSObject.Properties['subject']?.Value       ?? 'N/A'
            $expiry  = $details.PSObject.Properties['Expiry']?.Value        ?? $details.PSObject.Properties['notAfter']?.Value      ??
                       $details.PSObject.Properties['validTo']?.Value       ?? $details.PSObject.Properties['expiryDate']?.Value    ?? 'N/A'
            Write-Log 'INFO' "[$dispName] Serial: $serial"
            Write-Log 'INFO' "[$dispName] Issuer: $issuer"
            Write-Log 'INFO' "[$dispName] Subject: $subject"
            Write-Log 'INFO' "[$dispName] Expiry: $expiry"

            if ($BackupPath) {
                $raw = Get-CertRaw -Token $token -TargetEntity $e
                Save-RawChain -Raw $raw -TargetEntity $e -DisplayName $dispName -Dir $BackupPath -Hostname $UagHost
            }

            # v1.05: feed the already-fetched details (and the raw chain when
            # -BackupPath made us fetch it) to the certificate inventory.
            if ($null -ne $script:_certInventory) {
                $rawChain = if ($BackupPath) { $raw } else { $null }
                $script:_serverCertRecords += ConvertTo-UagServerCertRecord -Details $details -Raw $rawChain `
                                                  -Entity $e -DisplayName $dispName
            }
        }
    }

    # ── Certificate Inventory (v1.05, Get mode only) ─────────────────────────
    if (-not $isUpdate -and -not $isQuiesceOp -and -not $isLockOp -and -not $isTrustOp -and
        $null -ne $script:_certInventory) {
        $invRecords = @($script:_serverCertRecords) + @($script:_certInventory)
        Format-UagCertInventory -Records $invRecords -WarnDays $ExpiryWarningDays
        $invCerts = @($invRecords | Where-Object { $_.Kind -ne 'PrivateKeyPresent' })
        $invNow   = Get-Date
        $invSoon  = @($invCerts | Where-Object { $null -ne $_.NotAfter -and $_.NotAfter -ge $invNow -and
                                                 [int]($_.NotAfter - $invNow).TotalDays -le $ExpiryWarningDays }).Count
        $invExp   = @($invCerts | Where-Object { $null -ne $_.NotAfter -and $_.NotAfter -lt $invNow }).Count
        $invLocs  = @($invRecords | Select-Object -ExpandProperty Location -Unique).Count
        Write-Log 'INFO' ("Certificate inventory: {0} certificate(s) in {1} location(s); {2} expiring within {3} days; {4} expired" -f `
                          $invCerts.Count, $invLocs, $invSoon, $ExpiryWarningDays, $invExp)
        foreach ($r in $invCerts) {
            $cn = [string]$r.Subject; if ($cn -match '(?:^|,\s*)CN=([^,]+)') { $cn = $Matches[1] }
            $exp = if ($null -ne $r.NotAfter) { $r.NotAfter.ToString('yyyy-MM-dd') } else { '-' }
            $sha = if ($r.Sha256) { $r.Sha256 } elseif ($r.Sha1) { "sha1:$($r.Sha1)" } else { '-' }
            Write-Log 'INFO' "[Inventory] $($r.Location) | $($r.Name) | $cn | expires $exp | $sha"
        }
        if ($BackupPath) {
            # One plain PEM per public certificate of the inventory; the two
            # server-certificate chains were already saved by Save-RawChain.
            Write-Host ''
            $null = Save-UagCertInventory -Records @($invRecords | Where-Object { $_.Kind -ne 'Server' }) `
                        -Dir $BackupPath -Hostname $UagHost
        }
    }

    # ── SAML metadata backup (v1.06, Get mode with -BackupPath) ─────────────
    # Every metadata document the appliance holds, as XML files with the
    # run's stamp; -SamlSpHostName adds the generated SP metadata. Runs with
    # -NoInventory too (the aggregate is fetched again when needed).
    if (-not $isUpdate -and -not $isQuiesceOp -and -not $isLockOp -and -not $isTrustOp -and $BackupPath) {
        $mdSettings = $null
        try { $mdSettings = $allSettings } catch { $mdSettings = $null }
        if ($null -eq $mdSettings) { $mdSettings = Get-UagAllSettings -Token $token }
        $mdRecords = @(Get-UagSamlMetadataSet -Token $token -Settings $mdSettings -SpHostName $SamlSpHostName)
        Write-Host ''
        $null = Save-UagSamlMetadata -Records $mdRecords -Dir $BackupPath -Hostname $UagHost
    }

    $segDone = $true
    if ($isUpdate -and $script:_doSeg) {
        $segDone = Invoke-SegCertUpdate -Token $token
    }

    if ($isUpdate -and -not $segDone -and @($entities).Count -eq 0) {
        Write-Host ""
        Write-Host "No certificate was updated." -ForegroundColor Yellow
    } elseif ($isUpdate) {
        Write-Host ""
        Write-Host "Certificate update complete. Re-run without cert parameters to verify." -ForegroundColor Cyan
    } elseif ($isQuiesceOp -and $BackupPath) {
        Write-Host ""
        Write-Host "Certificate backup complete." -ForegroundColor Cyan
    } elseif ($isQuiesceOp -and -not $BackupPath) {
        # No additional message needed — quiesce result already shown above
    }

    $duration = [int]((Get-Date) - $script:_logStart).TotalSeconds
    Write-Log 'INFO' "Session completed successfully | Duration: ${duration}s"

} catch {
    Write-Log 'ERROR' "Unhandled error: $($_.Exception.Message)"
    $httpStatus = 0
    try { $httpStatus = [int]$_.Exception.Response.StatusCode } catch { }
    # A redirect from HTTPS to HTTP carries no response object, only this ID.
    if (($httpStatus -ge 300 -and $httpStatus -lt 400) -or $_.FullyQualifiedErrorId -match 'Redirect') {
        throw ("'${UagHost}' answered with a redirect instead of a result, and the " +
               "last request was not applied. Redirects are never followed, so nothing was sent to " +
               "another address. An expired SAML session is the usual cause: run the command again " +
               "to sign in, and check the current state with a Get run first.")
    }
    throw
} finally {
    Invoke-UagJwtLogout -Token $token
    Add-Content -LiteralPath $script:_logFile -Value ('─' * 70) -Encoding UTF8
}
